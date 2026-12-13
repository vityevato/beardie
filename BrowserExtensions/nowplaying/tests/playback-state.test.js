// Node tests for the browser playback-state bridge.
//
// Run with:
//   node --test BrowserExtensions/nowplaying/tests/playback-state.test.js

const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

const shared = path.join(__dirname, "..", "shared");
const contentSource = fs.readFileSync(path.join(shared, "content.js"), "utf8");
const shimSource = fs.readFileSync(path.join(shared, "mediasession-main.js"), "utf8");

class FakeEvent {
  constructor(type, detail) {
    this.type = type;
    this.detail = detail;
    this.source = null;
  }
}

function makeRoot({ media = [], elements = [] } = {}) {
  const listeners = new Map();
  return {
    listeners,
    addEventListener(type, listener) {
      if (!listeners.has(type)) {
        listeners.set(type, []);
      }
      listeners.get(type).push(listener);
    },
    removeEventListener(type, listener) {
      const current = listeners.get(type) || [];
      listeners.set(type, current.filter((item) => item !== listener));
    },
    querySelectorAll(selector) {
      if (selector === "audio, video") {
        return media;
      }
      if (selector === "*") {
        return elements;
      }
      return [];
    },
    dispatchEvent() {
      return true;
    },
  };
}

function makeElement({ paused = false, currentTime = 0, duration = 100 } = {}) {
  return {
    paused,
    ended: false,
    currentTime,
    duration,
    playbackRate: 1,
    getRootNode() {
      return this.root;
    },
  };
}

function loadContent({
  media = [],
  mediaSession = { playbackState: "none", metadata: null },
  title = "Koel",
  configureDocument = null,
} = {}) {
  const messages = [];
  const commandListeners = [];
  const documentRoot = makeRoot({ media, elements: [] });
  documentRoot.title = title;
  documentRoot.dispatchEvent = () => true;
  if (configureDocument) {
    configureDocument(documentRoot);
  }

  const windowHandlers = new Map();
  const windowMock = {
    top: null,
    addEventListener(type, listener) {
      if (!windowHandlers.has(type)) {
        windowHandlers.set(type, []);
      }
      windowHandlers.get(type).push(listener);
    },
    postMessage() {},
  };
  windowMock.top = windowMock;

  const sandbox = {
    console,
    setTimeout,
    clearTimeout,
    document: documentRoot,
    navigator: { mediaSession },
    window: windowMock,
    CustomEvent: FakeEvent,
    BeardieNowPlaying: {
      api: {
        runtime: {
          sendMessage(message) {
            messages.push(message);
          },
          onMessage: {
            addListener(listener) {
              commandListeners.push(listener);
            },
          },
        },
      },
    },
  };
  sandbox.self = sandbox;
  vm.createContext(sandbox);
  vm.runInContext(contentSource, sandbox);

  function postBridgedMetadata(metadata) {
    const event = {
      source: windowMock,
      data: {
        source: "beardie-nowplaying",
        type: "mediaSessionMetadata",
        metadata,
      },
    };
    for (const listener of windowHandlers.get("message") || []) {
      listener(event);
    }
  }

  return { messages, postBridgedMetadata, documentRoot, mediaSession };
}

function waitForState() {
  return new Promise((resolve) => setTimeout(resolve, 260));
}

test("bridged Media Session playbackState=playing wins with no media element", async () => {
  const content = loadContent();
  assert.equal(content.messages.at(-1)?.state, null);

  content.postBridgedMetadata({
    title: "Nani mo Iranai",
    artist: "Taeko Ohnuki",
    album: "Sunshower",
    artworkURLs: [],
    playbackState: "playing",
  });
  await waitForState();

  const state = content.messages.at(-1).state;
  assert.equal(state.playbackState, "playing");
  assert.equal(state.title, "Nani mo Iranai");
  assert.equal(state.position, null);
});

test("hidden unloaded audio element does not count as playing", async () => {
  const hidden = makeElement({ paused: false, currentTime: 0, duration: null });
  hidden.readyState = 0;
  hidden.volume = 0;
  hidden.className = "hidden";
  hidden.id = "audio-player";

  const content = loadContent({
    configureDocument(documentRoot) {
      documentRoot.querySelectorAll = (selector) => {
        if (selector === "audio, video") {
          return [hidden];
        }
        return [];
      };
    },
  });

  content.postBridgedMetadata({
    title: "Sargasso Sea",
    artist: "Taeko Ohnuki",
    album: "Sunshower",
    artworkURLs: [],
    playbackState: "paused",
    audioActivity: { playing: false, mediaCount: 0, webAudioCount: 0 }
  });
  await waitForState();

  const state = content.messages.at(-1).state;
  assert.equal(state.playbackState, "paused");
  assert.equal(state.position, null);
  assert.equal(state.duration, null);
});

test("page audio activity reports playing even when Media Session is paused", async () => {
  const hidden = makeElement({ paused: false, currentTime: 0, duration: null });
  hidden.readyState = 0;
  hidden.volume = 0;
  hidden.className = "hidden";
  hidden.id = "audio-player";

  const content = loadContent({
    configureDocument(documentRoot) {
      documentRoot.querySelectorAll = (selector) => {
        if (selector === "audio, video") {
          return [hidden];
        }
        return [];
      };
    },
  });

  content.postBridgedMetadata({
    title: "Sargasso Sea",
    artist: "Taeko Ohnuki",
    album: "Sunshower",
    artworkURLs: [],
    playbackState: "paused",
    audioActivity: { playing: true, mediaCount: 1, webAudioCount: 0 }
  });
  await waitForState();

  const state = content.messages.at(-1).state;
  assert.equal(state.playbackState, "playing");
});

test("open shadow-root media element is discovered and reports playing", () => {
  const audio = makeElement({ paused: false, currentTime: 42, duration: 180 });
  const shadowRoot = makeRoot({ media: [audio] });
  const host = { shadowRoot };
  audio.root = shadowRoot;

  shadowRoot.querySelectorAll = (selector) => {
    if (selector === "audio, video") {
      return [audio];
    }
    if (selector === "*") {
      return [];
    }
    return [];
  };

  const content = loadContent({
    configureDocument(documentRoot) {
      documentRoot.querySelectorAll = (selector) => {
        if (selector === "*") {
          return [host];
        }
        return [];
      };
    },
  });

  const state = content.messages.at(-1)?.state;
  assert.ok(state);
  assert.equal(state.playbackState, "playing");
  assert.equal(state.position, 42);
  assert.equal(state.duration, 180);
  assert.equal(state.playbackRate, 1);
  assert.ok(shadowRoot.listeners.has("pause"));
  assert.ok(shadowRoot.listeners.has("play"));
});

test("main-world shim publishes Media Session playbackState with metadata", () => {
  const messages = [];
  const documentRoot = makeRoot();
  const session = {
    metadata: {
      title: "Koen",
      artist: "Artist",
      album: "Album",
      artwork: [],
    },
    playbackState: "playing",
  };
  const windowMock = {
    __beardieNowPlayingMainShim: undefined,
    postMessage(message) {
      messages.push(message);
    },
    addEventListener() {},
  };
  const sandbox = {
    console,
    document: documentRoot,
    navigator: { mediaSession: session },
    window: windowMock,
    CustomEvent: FakeEvent,
    setInterval() {
      return 0;
    },
  };
  vm.createContext(sandbox);
  vm.runInContext(shimSource, sandbox);

  assert.ok(messages.length > 0);
  const payload = messages.at(-1);
  assert.equal(payload.type, "mediaSessionMetadata");
  assert.equal(payload.metadata.playbackState, "playing");
  assert.equal(payload.metadata.title, "Koen");
});

function loadShimGlobals(extraGlobals = {}) {
  const messages = [];
  const documentRoot = makeRoot();
  const windowMock = {
    __beardieNowPlayingMainShim: undefined,
    postMessage(message) {
      messages.push(message);
    },
    addEventListener() {},
    ...extraGlobals.window,
  };
  const sandbox = {
    console,
    document: documentRoot,
    navigator: {
      mediaSession: {
        metadata: {
          title: "Koen",
          artist: "Artist",
          album: "Album",
          artwork: [],
        },
        playbackState: "paused",
      },
    },
    window: windowMock,
    CustomEvent: FakeEvent,
    setInterval() {
      return 0;
    },
    ...extraGlobals.globals,
  };
  vm.createContext(sandbox);
  vm.runInContext(shimSource, sandbox);
  return { messages, sandbox, windowMock };
}

test("main-world shim tracks detached media play/pause activity", () => {
  class FakeMedia extends EventTarget {
    constructor() {
      super();
      this.paused = true;
      this.ended = false;
      this.readyState = 0;
      this.currentTime = 0;
      this.duration = NaN;
      this.volume = 1;
      this.muted = false;
    }

    play() {
      this.paused = false;
      this.ended = false;
      this.readyState = 4;
      this.currentTime = 1;
      this.duration = 100;
    }

    pause() {
      this.paused = true;
    }
  }

  const { messages } = loadShimGlobals({
    globals: { HTMLMediaElement: FakeMedia, EventTarget, Event },
  });
  const element = new FakeMedia();
  element.play();
  element.dispatchEvent(new Event("playing"));

  const playingPayload = messages.at(-1);
  assert.equal(playingPayload.metadata.audioActivity.playing, true);
  assert.equal(playingPayload.metadata.audioActivity.mediaCount, 1);

  element.pause();
  const pausedPayload = messages.at(-1);
  assert.equal(pausedPayload.metadata.audioActivity.playing, false);
});

test("main-world shim tracks Web Audio buffer sources", () => {
  class FakeSource extends EventTarget {
    start() {
      this.started = true;
    }

    stop() {
      this.stopped = true;
    }
  }

  class FakeAudioContext {
    constructor() {
      this.state = "running";
      this.sampleRate = 44100;
    }

    createBufferSource() {
      return new FakeSource();
    }
  }

  const { messages } = loadShimGlobals({
    globals: { AudioContext: FakeAudioContext, EventTarget, Event },
    window: { AudioContext: FakeAudioContext },
  });
  const context = new FakeAudioContext();
  const source = context.createBufferSource();
  source.start();

  const playingPayload = messages.at(-1);
  assert.equal(playingPayload.metadata.audioActivity.playing, true);
  assert.equal(playingPayload.metadata.audioActivity.webAudioCount, 1);

  source.stop();
  const stoppedPayload = messages.at(-1);
  assert.equal(stoppedPayload.metadata.audioActivity.playing, false);
});
