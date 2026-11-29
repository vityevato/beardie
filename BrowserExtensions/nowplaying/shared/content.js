// Content script: publishes Media Session and media element state to the
// Beardie Now Playing background page.

(function () {
  const NP = self.BeardieNowPlaying;
  if (!NP || !NP.api || !NP.api.runtime) {
    return;
  }

  const api = NP.api;
  let sendTimer = null;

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

  function metadata() {
    const session = navigator.mediaSession;
    const data = session && session.metadata;
    if (!data) {
      return {
        title: document.title || null,
        artist: null,
        album: null,
        artworkURLs: []
      };
    }
    return {
      title: data.title || document.title || null,
      artist: data.artist || null,
      album: data.album || null,
      artworkURLs: (data.artwork || []).map((item) => item.src).filter(Boolean)
    };
  }

  function collectState() {
    const element = primaryMediaElement();
    const session = navigator.mediaSession;
    const sessionMetadata = session && session.metadata;
    // Some players (for example SoundCloud) expose playback only through the
    // Media Session API and keep no audio/video element in the page. Keep such
    // a player visible and controllable instead of dropping it entirely.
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

  function seekFallback(command) {
    const element = primaryMediaElement();
    if (!element || !Number.isFinite(element.currentTime)) {
      return null;
    }
    const delta = command === "next" ? 15 : -15;
    const target = element.currentTime + delta;
    const duration = Number.isFinite(element.duration) ? element.duration : null;
    element.currentTime = Math.max(0, duration === null ? target : Math.min(target, duration));
    return { success: true, fallback: "seek" };
  }

  function commandViaMediaSession(command, position) {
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
            detail: { requestId: requestId, command: command, position: position }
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
      commandViaMediaSession(action).then(function (result) {
        if (!result || !result.success) {
          // Pages such as YouTube do not register nexttrack/previoustrack.
          // Seeking in the selected tab is still better than a browser-wide
          // MediaRemote fallback, which can hit another media tab.
          result = seekFallback(command) || result;
        }
        scheduleState();
        sendResponse(result);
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

  sendState();
})();
