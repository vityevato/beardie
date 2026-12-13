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
  let bridgedMetadata = null;

  function mediaElements() {
    return Array.from(document.querySelectorAll("audio, video"));
  }

  function primaryMediaElement() {
    const elements = mediaElements();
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
    if (!title && !artist && !album && artworkURLs.length === 0) {
      return null;
    }
    return { title: title, artist: artist, album: album, artworkURLs: artworkURLs };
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
    const playing = element
      ? (!element.paused && !element.ended)
      : (session.playbackState === "playing");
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

  ["play", "pause", "ended", "loadedmetadata", "durationchange", "seeked", "ratechange", "volumechange"].forEach(
    (eventName) => document.addEventListener(eventName, scheduleState, true)
  );
  document.addEventListener("visibilitychange", scheduleState, true);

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
      if (command === "play" || command === "pause" || command === "toggle") {
        const action = command === "toggle"
          ? ((navigator.mediaSession && navigator.mediaSession.playbackState === "playing")
            ? "pause"
            : "play")
          : command;
        commandViaMediaSession(action).then(function (result) {
          scheduleState();
          sendResponse(result);
        });
        return true;
      }
      sendResponse({ success: false, error: "no-media-element" });
      return false;
    }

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
