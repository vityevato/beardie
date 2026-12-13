// MAIN-world shim: lets the isolated content script invoke the page's Media
// Session action handlers (for example nexttrack/previoustrack), which the
// isolated world cannot reach directly, and publishes the page's Media Session
// metadata to the isolated world.
//
// The content script sends a DOM event with a request id; this shim calls the
// handler the page registered with navigator.mediaSession.setActionHandler and
// settles the request with a second DOM event.
//
// Safari content scripts run in an isolated world and cannot read
// navigator.mediaSession.metadata. The shim therefore reads the metadata in the
// page world and posts it to the same window. The content script listens for
// the message, asks for a snapshot on load, and uses the result before its own
// (possibly empty) Media Session view and document.title.

(function () {
  if (window.__beardieNowPlayingMainShim) {
    return;
  }
  window.__beardieNowPlayingMainShim = true;

  const REQUEST_EVENT = "beardie-nowplaying-command";
  const RESULT_EVENT = "beardie-nowplaying-command-result";
  const METADATA_REQUEST_EVENT = "beardie-nowplaying-metadata-request";
  const METADATA_SOURCE = "beardie-nowplaying";
  const METADATA_TYPE = "mediaSessionMetadata";
  const METADATA_POLL_INTERVAL = 1500;
  const AUDIO_COMMAND_EVENT = "beardie-nowplaying-audio-command";
  const AUDIO_RESULT_EVENT = "beardie-nowplaying-audio-result";
  const AUDIO_HELLO_EVENT = "beardie-nowplaying-audio-hello";
  const postWindowMessage = typeof window.postMessage === "function"
    ? window.postMessage.bind(window)
    : null;
  const handlers = Object.create(null);
  let lastMetadataSignature = null;

  // Actual audio activity is not limited to elements returned by
  // document.querySelectorAll: players create detached Audio objects and
  // Web Audio buffer sources. These hooks run at document_start in the page
  // world, before the player creates its source.
  const activeMediaElements = new Set();
  const knownMediaElements = new Set();
  const activeWebAudioSources = new Map();
  const observedMediaElements = new WeakSet();
  const observedAudioContexts = new Set();
  let lastActiveMediaElement = null;
  let mediaActivityHooksInstalled = false;
  let audioCommandNonce = randomNonce();

  function randomNonce() {
    try {
      if (window.crypto && typeof window.crypto.getRandomValues === "function") {
        const bytes = new Uint8Array(24);
        window.crypto.getRandomValues(bytes);
        return Array.from(bytes).map((byte) => byte.toString(16).padStart(2, "0")).join("");
      }
    } catch (_) {}
    return Math.random().toString(36).slice(2) + Date.now().toString(36);
  }

  function mediaElementIsActive(element) {
    if (!element || element.paused || element.ended) {
      return false;
    }
    return element.readyState >= 2 || element.currentTime > 0;
  }

  function activeWebAudioCount() {
    let count = 0;
    for (const context of activeWebAudioSources.values()) {
      if (!context || context.state !== "suspended") {
        count += 1;
      }
    }
    return count;
  }

  function audioActivitySnapshot() {
    return {
      playing: activeMediaElements.size > 0 || activeWebAudioCount() > 0,
      mediaCount: activeMediaElements.size,
      webAudioCount: activeWebAudioCount(),
      contextStates: Array.from(observedAudioContexts).map((context) => context.state)
    };
  }

  function publishActivity() {
    publishMetadata(true);
  }

  function attachMediaElement(element) {
    if (!element || observedMediaElements.has(element)) {
      return;
    }
    observedMediaElements.add(element);
    knownMediaElements.add(element);
    const update = () => {
      if (mediaElementIsActive(element)) {
        activeMediaElements.add(element);
        lastActiveMediaElement = element;
      } else {
        activeMediaElements.delete(element);
      }
      publishActivity();
    };
    ["playing", "pause", "ended", "emptied"].forEach((eventName) => {
      element.addEventListener(eventName, update);
    });
    update();
  }

  function scanMediaElements() {
    try {
      if (!document || typeof document.querySelectorAll !== "function") {
        return;
      }
      document.querySelectorAll("audio, video").forEach(attachMediaElement);
    } catch (_) {
      // A partially constructed document must not break metadata publishing.
    }
  }

  function observeAudioContext(context) {
    if (!context || observedAudioContexts.has(context)) {
      return;
    }
    observedAudioContexts.add(context);
    if (typeof context.addEventListener === "function") {
      context.addEventListener("statechange", publishActivity);
    }
    publishActivity();
  }

  function installMediaActivityHooks() {
    if (mediaActivityHooksInstalled) {
      return;
    }
    mediaActivityHooksInstalled = true;

    try {
      if (typeof HTMLMediaElement !== "undefined" && HTMLMediaElement.prototype) {
        const prototype = HTMLMediaElement.prototype;
        if (typeof prototype.play === "function") {
          const originalPlay = prototype.play;
          prototype.play = function () {
            attachMediaElement(this);
            const result = originalPlay.apply(this, arguments);
            if (result && typeof result.then === "function") {
              result.then(
                () => {
                  if (mediaElementIsActive(this)) {
                    activeMediaElements.add(this);
                    lastActiveMediaElement = this;
                    publishActivity();
                  }
                },
                () => {}
              );
            } else if (mediaElementIsActive(this)) {
              activeMediaElements.add(this);
              lastActiveMediaElement = this;
              publishActivity();
            }
            return result;
          };
        }
        if (typeof prototype.pause === "function") {
          const originalPause = prototype.pause;
          prototype.pause = function () {
            const result = originalPause.apply(this, arguments);
            activeMediaElements.delete(this);
            publishActivity();
            return result;
          };
        }
      }
    } catch (_) {
      // A locked-down HTMLMediaElement prototype is not fatal.
    }

    try {
      const Context = window.AudioContext || window.webkitAudioContext;
      if (Context && Context.prototype &&
          typeof Context.prototype.createBufferSource === "function" &&
          !Context.prototype.__beardieActivityHooked) {
        const prototype = Context.prototype;
        const originalCreateBufferSource = prototype.createBufferSource;
        prototype.createBufferSource = function () {
          const context = this;
          const source = originalCreateBufferSource.apply(this, arguments);
          observeAudioContext(context);
          if (source && typeof source.start === "function") {
            let started = false;
            const originalStart = source.start;
            const originalStop = source.stop;
            source.start = function () {
              if (!started) {
                started = true;
                activeWebAudioSources.set(source, context);
                publishActivity();
              }
              return originalStart.apply(this, arguments);
            };
            if (typeof originalStop === "function") {
              source.stop = function () {
                activeWebAudioSources.delete(source);
                publishActivity();
                return originalStop.apply(this, arguments);
              };
            }
            if (typeof source.addEventListener === "function") {
              source.addEventListener("ended", () => {
                activeWebAudioSources.delete(source);
                publishActivity();
              });
            }
          }
          return source;
        };
        prototype.__beardieActivityHooked = true;
      }
    } catch (_) {
      // Web Audio can be unavailable or locked down.
    }
  }

  function waitForActivity(expected, timeout = 700) {
    return new Promise((resolve) => {
      const started = Date.now();
      const check = () => {
        const state = audioActivitySnapshot();
        if (state.playing === expected || Date.now() - started >= timeout) {
          resolve(state);
        } else {
          setTimeout(check, 50);
        }
      };
      check();
    });
  }

  function mediaLabel(element) {
    return {
      tag: element && element.tagName,
      id: element && element.id ? element.id : null,
      src: element && element.currentSrc ? element.currentSrc.slice(0, 160) : null
    };
  }

  function visiblePlayControl() {
    try {
      const buttons = Array.from(document.querySelectorAll("button, [role=button]"));
      return buttons.find((button) => {
        const text = (button.textContent || "").trim().toLowerCase();
        if (text !== "play") {
          return false;
        }
        const rect = button.getBoundingClientRect();
        return rect.width > 0 && rect.height > 0;
      }) || null;
    } catch (_) {
      return null;
    }
  }

  function pauseTrackedAudio() {
    const before = audioActivitySnapshot();
    const pausedMedia = [];
    const errors = [];

    for (const element of knownMediaElements) {
      if (!element || element.paused) {
        continue;
      }
      try {
        element.pause();
        pausedMedia.push(mediaLabel(element));
      } catch (error) {
        errors.push("pause:" + String(error));
      }
    }

    try {
      if (typeof Howler !== "undefined" && Howler && typeof Howler.pause === "function") {
        Howler.pause();
      }
    } catch (error) {
      errors.push("howler-pause:" + String(error));
    }

    const contexts = Array.from(observedAudioContexts).filter(
      (context) => context.state === "running"
    );
    const suspendedContexts = [];
    const contextPromises = contexts.map((context) => {
      try {
        const result = context.suspend();
        if (result && typeof result.then === "function") {
          return result.then(
            () => suspendedContexts.push(context.state),
            (error) => errors.push("suspend:" + String(error))
          );
        }
        suspendedContexts.push(context.state);
      } catch (error) {
        errors.push("suspend:" + String(error));
      }
      return Promise.resolve();
    });

    return Promise.all(contextPromises)
      .then(() => waitForActivity(false))
      .then((after) => {
        const success = before.playing && !after.playing;
        return {
          command: "pause",
          success: success,
          reason: success ? "paused" : (before.playing ? "state-unchanged" : "no-active-audio"),
          before: before,
          after: after,
          pausedMedia: pausedMedia,
          suspendedContexts: contexts.length,
          errors: errors
        };
      });
  }

  function resumeTrackedAudio() {
    const before = audioActivitySnapshot();
    const errors = [];
    const resumedContexts = [];
    const playedMedia = [];
    const pending = [];

    for (const context of observedAudioContexts) {
      if (context.state !== "suspended") {
        continue;
      }
      try {
        const result = context.resume();
        if (result && typeof result.then === "function") {
          pending.push(
            result.then(
              () => resumedContexts.push(context.state),
              (error) => errors.push("resume:" + String(error))
            )
          );
        } else {
          resumedContexts.push(context.state);
        }
      } catch (error) {
        errors.push("resume:" + String(error));
      }
    }

    const media = lastActiveMediaElement ||
      Array.from(knownMediaElements).find((element) => element && element.paused);
    if (media && media.paused && typeof media.play === "function") {
      try {
        const result = media.play();
        playedMedia.push(mediaLabel(media));
        if (result && typeof result.then === "function") {
          pending.push(
            result.catch((error) => {
              errors.push("media-play:" + String(error));
            })
          );
        }
      } catch (error) {
        errors.push("media-play:" + String(error));
      }
    }

    try {
      if (typeof Howler !== "undefined" && Howler && Howler.ctx &&
          typeof Howler.ctx.resume === "function") {
        const result = Howler.ctx.resume();
        if (result && typeof result.then === "function") {
          pending.push(result.catch((error) => errors.push("howler-resume:" + String(error))));
        }
      }
    } catch (error) {
      errors.push("howler-resume:" + String(error));
    }

    let clickedPlayControl = false;
    return Promise.all(pending)
      .then(() => {
        if (!audioActivitySnapshot().playing) {
          const button = visiblePlayControl();
          if (button) {
            try {
              button.click();
              clickedPlayControl = true;
            } catch (error) {
              errors.push("play-control:" + String(error));
            }
          }
        }
        return waitForActivity(true, 900);
      })
      .then((after) => {
        const success = !before.playing && after.playing;
        let reason = success ? "playing" : "no-active-audio";
        if (!success && errors.length > 0) {
          reason = errors[0];
        } else if (!success && before.playing) {
          reason = "already-playing";
        } else if (!success) {
          reason = "state-unchanged";
        }
        return {
          command: "play",
          success: success,
          reason: reason,
          before: before,
          after: after,
          playedMedia: playedMedia,
          resumedContexts: resumedContexts.length,
          clickedPlayControl: clickedPlayControl,
          errors: errors
        };
      });
  }

  function handleAudioCommand(command) {
    const before = audioActivitySnapshot();
    if (command === "toggle") {
      return (before.playing ? pauseTrackedAudio() : resumeTrackedAudio())
        .then((result) => Object.assign({}, result, { toggle: true }));
    }
    if (command === "pause") {
      return pauseTrackedAudio();
    }
    if (command === "play") {
      return resumeTrackedAudio();
    }
    return Promise.resolve({
      success: false,
      reason: "unsupported-command",
      before: before,
      after: before,
      errors: []
    });
  }

  function dispatchAudioResult(detail) {
    try {
      document.dispatchEvent(new CustomEvent(AUDIO_RESULT_EVENT, { detail: detail }));
    } catch (_) {
      // The page may be unloading.
    }
  }

  function installAudioCommandChannel() {
    document.addEventListener(AUDIO_HELLO_EVENT, (event) => {
      const detail = event && event.detail;
      if (!detail || !detail.requestId) {
        return;
      }
      dispatchAudioResult({
        requestId: detail.requestId,
        nonce: audioCommandNonce,
        type: "hello"
      });
    });

    document.addEventListener(AUDIO_COMMAND_EVENT, (event) => {
      const detail = event && event.detail;
      if (!detail || !detail.requestId) {
        return;
      }
      if (detail.nonce !== audioCommandNonce) {
        dispatchAudioResult({
          requestId: detail.requestId,
          success: false,
          reason: "invalid-nonce",
          nonce: audioCommandNonce
        });
        return;
      }
      const command = detail.command;
      if (command !== "pause" && command !== "play" && command !== "toggle") {
        dispatchAudioResult({
          requestId: detail.requestId,
          success: false,
          reason: "unsupported-command",
          nonce: audioCommandNonce
        });
        return;
      }
      handleAudioCommand(command).then((result) => {
        audioCommandNonce = randomNonce();
        dispatchAudioResult(Object.assign({
          requestId: detail.requestId,
          nonce: audioCommandNonce
        }, result));
      }).catch((error) => {
        audioCommandNonce = randomNonce();
        dispatchAudioResult({
          requestId: detail.requestId,
          success: false,
          reason: "exception:" + String(error),
          nonce: audioCommandNonce
        });
      });
    });
  }

  function remember(action, handler) {
    if (typeof handler === "function") {
      handlers[action] = handler;
    } else {
      delete handlers[action];
    }
  }

  try {
    const session = navigator.mediaSession;
    if (session && typeof session.setActionHandler === "function") {
      const original = session.setActionHandler.bind(session);
      session.setActionHandler = function (action, handler) {
        remember(action, handler);
        try {
          return original(action, handler);
        } catch (_) {
          return undefined;
        }
      };
    }
  } catch (_) {
    // A locked-down mediaSession object is not fatal: the shim simply has no
    // handlers and the content script reports that the command is unsupported.
  }

  function readPlaybackState() {
    try {
      const session = navigator.mediaSession;
      const state = session && session.playbackState;
      if (state === "playing" || state === "paused" || state === "none") {
        return state;
      }
    } catch (_) {
      // A locked-down mediaSession object has no readable playback state.
    }
    return null;
  }

  function readMetadata() {
    let data = null;
    try {
      const session = navigator.mediaSession;
      data = session && session.metadata;
    } catch (_) {
      data = null;
    }
    const playbackState = readPlaybackState();
    if (!data) {
      return {
        title: null,
        artist: null,
        album: null,
        artworkURLs: [],
        playbackState: playbackState,
        audioActivity: audioActivitySnapshot()
      };
    }

    function cleanText(value) {
      if (typeof value !== "string") {
        return null;
      }
      const trimmed = value.trim();
      return trimmed ? trimmed : null;
    }

    const artworkURLs = [];
    try {
      (data.artwork || []).forEach(function (item) {
        if (item && item.src) {
          artworkURLs.push(String(item.src));
        }
      });
    } catch (_) {
      // A partially implemented MediaMetadata must not break state reporting.
    }

    return {
      title: cleanText(data.title),
      artist: cleanText(data.artist),
      album: cleanText(data.album),
      artworkURLs: artworkURLs,
      playbackState: playbackState,
      audioActivity: audioActivitySnapshot()
    };
  }

  function metadataSignature(metadata) {
    return JSON.stringify([
      metadata.title,
      metadata.artist,
      metadata.album,
      metadata.artworkURLs,
      metadata.playbackState,
      metadata.audioActivity
    ]);
  }

  function publishMetadata(force) {
    scanMediaElements();
    const metadata = readMetadata();
    const signature = metadataSignature(metadata);
    if (!force && signature === lastMetadataSignature) {
      return;
    }
    lastMetadataSignature = signature;
    if (!postWindowMessage) {
      return;
    }
    try {
      postWindowMessage(
        {
          source: METADATA_SOURCE,
          type: METADATA_TYPE,
          metadata: metadata
        },
        "*"
      );
    } catch (_) {
      // The page may be unloading; the next metadata change or poll retries.
    }
  }

  // Wrap the metadata setter when the MediaSession object allows it. This
  // gives the isolated world an update as soon as the page assigns a new
  // MediaMetadata object.
  function hookMetadataSetter() {
    try {
      const session = navigator.mediaSession;
      if (!session) {
        return false;
      }

      let owner = Object.getPrototypeOf(session);
      let descriptor = null;
      while (owner && !descriptor) {
        descriptor = Object.getOwnPropertyDescriptor(owner, "metadata");
        owner = Object.getPrototypeOf(owner);
      }
      if (!descriptor || typeof descriptor.set !== "function") {
        return false;
      }

      Object.defineProperty(session, "metadata", {
        configurable: true,
        enumerable: true,
        get: function () {
          try {
            return descriptor.get ? descriptor.get.call(session) : null;
          } catch (_) {
            return null;
          }
        },
        set: function (value) {
          try {
            descriptor.set.call(session, value);
          } finally {
            publishMetadata(true);
          }
        }
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  installMediaActivityHooks();
  installAudioCommandChannel();
  hookMetadataSetter();

  // A page can replace or mutate metadata without going through the setter
  // (for example when the property was locked before this shim loaded). Poll
  // at a low rate and post only when the signature changed.
  setInterval(function () {
    publishMetadata(false);
  }, METADATA_POLL_INTERVAL);

  document.addEventListener(METADATA_REQUEST_EVENT, function () {
    publishMetadata(true);
  });

  publishMetadata(true);

  function reply(detail) {
    try {
      document.dispatchEvent(new CustomEvent(RESULT_EVENT, { detail: detail }));
    } catch (_) {
      // The page may have removed the document; nothing else to do.
    }
  }

  document.addEventListener(REQUEST_EVENT, function (event) {
    const detail = event && event.detail;
    if (!detail || !detail.requestId) {
      return;
    }

    const action = detail.command;
    const handler = handlers[action];
    if (typeof handler !== "function") {
      reply({ requestId: detail.requestId, success: false, error: "no-handler" });
      return;
    }

    try {
      const result = handler({
        action: action,
        seekTime: typeof detail.position === "number" ? detail.position : undefined,
        seekOffset: typeof detail.offset === "number" ? detail.offset : undefined
      });
      if (result && typeof result.then === "function") {
        result.then(
          function () {
            reply({ requestId: detail.requestId, success: true });
          },
          function (error) {
            reply({ requestId: detail.requestId, success: false, error: String(error) });
          }
        );
      } else {
        reply({ requestId: detail.requestId, success: true });
      }
    } catch (error) {
      reply({ requestId: detail.requestId, success: false, error: String(error) });
    }
  });
})();
