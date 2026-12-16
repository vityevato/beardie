// Content script: publishes Media Session and media element state to the
// Beardie Now Playing background page.

(function () {
  const NP = self.BeardieNowPlaying;
  if (!NP || !NP.api || !NP.api.runtime) {
    return;
  }

  const api = NP.api;
  let sendTimer = null;
  const METADATA_SOURCE = "beardie-nowplaying";
  const METADATA_TYPE = "mediaSessionMetadata";
  const METADATA_REQUEST_EVENT = "beardie-nowplaying-metadata-request";
  const AUDIO_COMMAND_EVENT = "beardie-nowplaying-audio-command";
  const AUDIO_RESULT_EVENT = "beardie-nowplaying-audio-result";
  const AUDIO_HELLO_EVENT = "beardie-nowplaying-audio-hello";
  let bridgedMetadata = null;
  let bridgedPlaybackState = null;
  let bridgedAudioActivity = null;
  let audioBridgeNonce = null;
  let audioBridgeHelloPromise = null;
  let audioBridgeRequestCounter = 0;
  const audioBridgePending = new Map();
  const OBSERVED_ROOTS = new WeakSet();
  const MEDIA_EVENTS = [
    "play",
    "pause",
    "ended",
    "loadedmetadata",
    "durationchange",
    "seeked",
    "ratechange",
    "volumechange"
  ];

  function attachStateListeners(root) {
    if (!root || typeof root.addEventListener !== "function" || OBSERVED_ROOTS.has(root)) {
      return;
    }
    OBSERVED_ROOTS.add(root);
    MEDIA_EVENTS.forEach((eventName) => {
      root.addEventListener(eventName, scheduleState, true);
    });
    if (root === document) {
      document.addEventListener("visibilitychange", scheduleState, true);
    }
  }

  function mediaElementsIn(root, result) {
    if (!root || typeof root.querySelectorAll !== "function") {
      return result;
    }
    result.push(...root.querySelectorAll("audio, video"));
    if (root !== document) {
      attachStateListeners(root);
    }
    for (const host of root.querySelectorAll("*")) {
      if (host.shadowRoot) {
        mediaElementsIn(host.shadowRoot, result);
      }
    }
    return result;
  }

  function mediaElements() {
    return mediaElementsIn(document, []);
  }

  function mediaElementIsUsable(element) {
    if (!element || element.ended) {
      return false;
    }
    if (Number.isFinite(element.duration) && element.duration > 0) {
      return true;
    }
    if (Number.isFinite(element.currentTime) && element.currentTime > 0) {
      return true;
    }
    return element.readyState >= 2;
  }

  function primaryMediaElement() {
    const elements = mediaElements().filter(mediaElementIsUsable);
    if (elements.length === 0) {
      return null;
    }
    return (
      elements.find((element) => !element.paused && element.currentTime > 0) ||
      elements.find((element) => !element.paused) ||
      elements.find((element) => element.currentTime > 0) ||
      elements[0]
    );
  }

  function directSessionMetadata() {
    try {
      const session = navigator.mediaSession;
      return session && session.metadata ? session.metadata : null;
    } catch (_) {
      return null;
    }
  }

  function normalizeBridgedMetadata(value) {
    if (!value || typeof value !== "object") {
      return null;
    }
    function cleanText(candidate) {
      if (typeof candidate !== "string") {
        return null;
      }
      const trimmed = candidate.trim();
      return trimmed ? trimmed : null;
    }
    const title = cleanText(value.title);
    const artist = cleanText(value.artist);
    const album = cleanText(value.album);
    const artworkURLs = Array.isArray(value.artworkURLs)
      ? value.artworkURLs.filter((url) => typeof url === "string" && url)
      : [];
    const playbackState = value.playbackState === "playing" || value.playbackState === "paused"
      ? value.playbackState
      : null;
    const rawAudioActivity = value.audioActivity && typeof value.audioActivity === "object"
      ? {
          playing: Boolean(value.audioActivity.playing),
          mediaCount: Number(value.audioActivity.mediaCount) || 0,
          webAudioCount: Number(value.audioActivity.webAudioCount) || 0
        }
      : null;
    // The MAIN-world shim always attaches an audioActivity object, even when
    // the page has no media. Treat an all-zero snapshot as absent so it cannot
    // turn an ordinary page (via the document.title fallback) into a player.
    const audioActivity = rawAudioActivity && (
      rawAudioActivity.playing ||
      rawAudioActivity.mediaCount > 0 ||
      rawAudioActivity.webAudioCount > 0
    )
      ? rawAudioActivity
      : null;
    if (!title && !artist && !album && artworkURLs.length === 0 && !playbackState && !audioActivity) {
      return null;
    }
    return {
      title: title,
      artist: artist,
      album: album,
      artworkURLs: artworkURLs,
      playbackState: playbackState,
      audioActivity: audioActivity
    };
  }

  function metadata() {
    const bridged = bridgedMetadata;
    const data = directSessionMetadata();
    const artworkURLs = bridged && bridged.artworkURLs.length
      ? bridged.artworkURLs
      : ((data && data.artwork)
        ? data.artwork.map((item) => item.src).filter(Boolean)
        : []);
    return {
      title: (bridged && bridged.title) || (data && data.title) || document.title || null,
      artist: (bridged && bridged.artist) || (data && data.artist) || null,
      album: (bridged && bridged.album) || (data && data.album) || null,
      artworkURLs: artworkURLs
    };
  }

  function collectState() {
    const element = primaryMediaElement();
    const session = navigator.mediaSession;
    // Safari's isolated content script cannot read the page's Media Session
    // metadata; the MAIN-world shim posts it to this window instead. A page
    // with neither a media element nor Media Session metadata is not a player.
    const sessionMetadata = bridgedMetadata || (session && session.metadata);
    if (!element && !sessionMetadata) {
      return null;
    }
    const data = metadata();
    const elementPlaying = element ? (!element.paused && !element.ended) : false;
    const audioActivityPlaying = Boolean(
      bridgedAudioActivity && bridgedAudioActivity.playing
    );
    const isolatedSessionPlaying = Boolean(
      session && session.playbackState === "playing"
    );
    // The MAIN-world shim is the only reliable view of the page's Media
    // Session in Safari. Prefer an explicit bridged "playing"; when there is
    // no usable media element, use the bridged page state. Actual audio
    // activity from detached media or Web Audio is another positive signal.
    let playing;
    if (bridgedPlaybackState === "playing" || audioActivityPlaying) {
      playing = true;
    } else if (element) {
      playing = elementPlaying;
    } else if (bridgedPlaybackState === "paused") {
      playing = false;
    } else {
      playing = isolatedSessionPlaying;
    }
    return {
      title: data.title,
      artist: data.artist,
      album: data.album,
      artworkURLs: data.artworkURLs,
      playbackState: playing ? "playing" : "paused",
      position: element && Number.isFinite(element.currentTime) ? element.currentTime : null,
      duration: element && Number.isFinite(element.duration) ? element.duration : null,
      playbackRate: element && Number.isFinite(element.playbackRate) ? element.playbackRate : null
    };
  }

  function sendState() {
    const state = collectState();
    let topFrame = false;
    try {
      topFrame = window.top === window;
    } catch (_) {
      // Cross-origin frames still compare by identity; this is only a fallback.
    }
    try {
      api.runtime.sendMessage({ type: "mediaState", state: state, topFrame: topFrame });
    } catch (_) {
      // The background may be restarting; the next event or getState retries.
    }
  }

  function scheduleState() {
    if (sendTimer) {
      clearTimeout(sendTimer);
    }
    sendTimer = setTimeout(sendState, 200);
  }

  attachStateListeners(document);

  document.addEventListener(AUDIO_RESULT_EVENT, function (event) {
    const detail = event && event.detail;
    if (!detail || !detail.requestId) {
      return;
    }
    if (typeof detail.nonce === "string" && detail.nonce) {
      audioBridgeNonce = detail.nonce;
    }
    const pending = audioBridgePending.get(detail.requestId);
    if (pending) {
      audioBridgePending.delete(detail.requestId);
      pending(detail);
    }
  });

  function requestAudioBridgeEvent(eventName, command, timeoutMs) {
    return new Promise(function (resolve) {
      const requestId = "beardie-" + (++audioBridgeRequestCounter) + "-" +
        Date.now().toString(36) + "-" + Math.random().toString(36).slice(2);
      const timer = setTimeout(function () {
        audioBridgePending.delete(requestId);
        resolve({ success: false, reason: "timeout" });
      }, timeoutMs);
      audioBridgePending.set(requestId, function (detail) {
        clearTimeout(timer);
        resolve(detail);
      });
      try {
        document.dispatchEvent(new CustomEvent(eventName, {
          detail: {
            requestId: requestId,
            nonce: audioBridgeNonce,
            command: command
          }
        }));
      } catch (error) {
        clearTimeout(timer);
        audioBridgePending.delete(requestId);
        resolve({ success: false, reason: String(error) });
      }
    });
  }

  function ensureAudioBridge() {
    if (audioBridgeNonce) {
      return Promise.resolve(true);
    }
    if (!audioBridgeHelloPromise) {
      audioBridgeHelloPromise = requestAudioBridgeEvent(AUDIO_HELLO_EVENT, null, 700)
        .then(function (result) {
          if (result && typeof result.nonce === "string" && result.nonce) {
            audioBridgeNonce = result.nonce;
            return true;
          }
          audioBridgeHelloPromise = null;
          return false;
        });
    }
    return audioBridgeHelloPromise;
  }

  function requestAudioBridgeCommand(command) {
    return ensureAudioBridge().then(function (available) {
      if (!available) {
        return { success: false, reason: "no-shim" };
      }
      return requestAudioBridgeEvent(AUDIO_COMMAND_EVENT, command, 1800);
    });
  }

  function handleAudioBridgeCommand(command, element, sendResponse) {
    requestAudioBridgeCommand(command).then(function (bridgeResult) {
      if (bridgeResult && bridgeResult.success) {
        scheduleState();
        sendResponse({
          success: true,
          transport: "main-audio",
          reason: bridgeResult.reason,
          state: bridgeResult.after
        });
        return;
      }

      const bridgeReason = bridgeResult ? bridgeResult.reason : "no-shim";
      const canFallbackToPage =
        !bridgeResult ||
        bridgeReason === "no-shim" ||
        bridgeReason === "timeout" ||
        bridgeReason === "invalid-nonce" ||
        bridgeReason === "unsupported-command";

      if (!canFallbackToPage) {
        sendResponse({
          success: false,
          error: "main-audio:" + bridgeReason,
          transport: "main-audio",
          state: bridgeResult ? bridgeResult.after : null
        });
        return;
      }

      if (element) {
        try {
          switch (command) {
            case "play":
              element.play();
              break;
            case "pause":
              element.pause();
              break;
            case "toggle":
              if (element.paused) {
                element.play();
              } else {
                element.pause();
              }
              break;
          }
          scheduleState();
          sendResponse({ success: true, transport: "element" });
        } catch (error) {
          sendResponse({ success: false, error: String(error) });
        }
        return;
      }

      const action = command === "toggle"
        ? ((navigator.mediaSession && navigator.mediaSession.playbackState === "playing")
          ? "pause"
          : "play")
        : command;
      commandViaMediaSession(action).then(function (result) {
        scheduleState();
        sendResponse(result);
      });
    }).catch(function (error) {
      sendResponse({ success: false, error: "main-audio:" + String(error) });
    });
  }

  window.addEventListener("message", function (event) {
    if (!event || (event.source && event.source !== window)) {
      return;
    }
    const data = event.data;
    if (!data || data.source !== METADATA_SOURCE || data.type !== METADATA_TYPE) {
      return;
    }
    const next = normalizeBridgedMetadata(data.metadata);
    if (JSON.stringify(next) === JSON.stringify(bridgedMetadata)) {
      return;
    }
    bridgedMetadata = next;
    bridgedPlaybackState = next ? next.playbackState : null;
    bridgedAudioActivity = next ? next.audioActivity : null;
    scheduleState();
  });

  function normalizedSeekOffset(offset) {
    if (typeof offset === "number" && Number.isFinite(offset) && offset > 0) {
      return offset;
    }
    return null;
  }

  function seekFallback(command, offset) {
    const element = primaryMediaElement();
    if (!element || !Number.isFinite(element.currentTime)) {
      return null;
    }
    // The app sends the system client's preferred interval when it knows it.
    // Without one the content script keeps the existing 15-second default.
    const interval = normalizedSeekOffset(offset) || 15;
    const delta = command === "next" ? interval : -interval;
    const target = element.currentTime + delta;
    const duration = Number.isFinite(element.duration) ? element.duration : null;
    element.currentTime = Math.max(0, duration === null ? target : Math.min(target, duration));
    return { success: true, fallback: "seek" };
  }

  function commandViaMediaSession(command, position, offset) {
    return new Promise((resolve) => {
      const requestId = NP.uuid();
      const resultEvent = "beardie-nowplaying-command-result";
      let timer = setTimeout(function () {
        cleanup();
        resolve({ success: false, error: "media-session-timeout" });
      }, 1500);

      function cleanup() {
        clearTimeout(timer);
        document.removeEventListener(resultEvent, onResult, true);
      }

      function onResult(event) {
        const detail = event && event.detail;
        if (!detail || detail.requestId !== requestId) {
          return;
        }
        cleanup();
        resolve({ success: Boolean(detail.success), error: detail.error });
      }

      document.addEventListener(resultEvent, onResult, true);
      try {
        document.dispatchEvent(
          new CustomEvent("beardie-nowplaying-command", {
            detail: {
              requestId: requestId,
              command: command,
              position: position,
              offset: offset
            }
          })
        );
      } catch (error) {
        cleanup();
        resolve({ success: false, error: String(error) });
      }
    });
  }

  api.runtime.onMessage.addListener(function (message, _sender, sendResponse) {
    if (!message || !message.type) {
      return false;
    }

    if (message.type === "requestState") {
      // Publish through the normal mediaState path so the background can
      // attribute the state to this frame. The direct response only confirms
      // that a content script is present.
      sendState();
      sendResponse({ success: true });
      return false;
    }

    if (message.type !== "command") {
      return false;
    }

    const command = message.command;
    const element = primaryMediaElement();

    if (command === "play" || command === "pause" || command === "toggle") {
      handleAudioBridgeCommand(command, element, sendResponse);
      return true;
    }

    if (command === "next" || command === "previous") {
      const action = command === "next" ? "nexttrack" : "previoustrack";
      const seekAction = command === "next" ? "seekforward" : "seekbackward";
      const offset = normalizedSeekOffset(message.offset);
      commandViaMediaSession(action).then(function (result) {
        if (result && result.success) {
          scheduleState();
          sendResponse(result);
          return;
        }
        // Pages such as YouTube do not register nexttrack/previoustrack. A
        // page seek is still better than a browser-wide MediaRemote fallback,
        // which can hit another media tab. Prefer the Media Session seek
        // handler with the system client's interval, then the media element.
        commandViaMediaSession(seekAction, null, offset).then(function (seekResult) {
          if (!seekResult || !seekResult.success) {
            seekResult = seekFallback(command, offset) || seekResult || result;
          }
          scheduleState();
          sendResponse(seekResult);
        });
      });
      return true;
    }

    if (!element) {
      sendResponse({ success: false, error: "no-media-element" });
      return false;
    }

    try {
      switch (command) {
        case "seek":
          if (typeof message.position === "number") {
            element.currentTime = message.position;
          }
          break;
        default:
          sendResponse({ success: false, error: "unsupported-command" });
          return false;
      }
      sendResponse({ success: true });
    } catch (error) {
      sendResponse({ success: false, error: String(error) });
    }
    return false;
  });

  // The MAIN-world shim may have published its metadata before this content
  // script attached its listener. Ask for a snapshot; the shim replies with a
  // postMessage that the listener above consumes.
  try {
    document.dispatchEvent(new CustomEvent(METADATA_REQUEST_EVENT));
  } catch (_) {
    // The shim is optional; the next metadata change or poll retries.
  }

  sendState();
})();
