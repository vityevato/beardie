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
