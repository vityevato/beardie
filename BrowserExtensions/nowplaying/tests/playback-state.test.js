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

const AUDIO_COMMAND_EVENT = "beardie-nowplaying-audio-command";
const AUDIO_RESULT_EVENT = "beardie-nowplaying-audio-result";
const AUDIO_HELLO_EVENT = "beardie-nowplaying-audio-hello";

class FakeEvent {
  constructor(type, init) {
    this.type = type;
    this.detail = init && init.detail;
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
    dispatchEvent(event) {
      for (const listener of listeners.get(event && event.type) || []) {
        listener(event);
      }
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

  return {
    messages,
    postBridgedMetadata,
    documentRoot,
    mediaSession,
    commandListeners
  };
}

function waitForState() {
  return new Promise((resolve) => setTimeout(resolve, 260));
}

function installMainAudioShim(documentRoot, { nonce = "test-nonce" } = {}) {
  const helloRequests = [];
  const commands = [];

  documentRoot.addEventListener(AUDIO_HELLO_EVENT, (event) => {
    helloRequests.push(event.detail);
    documentRoot.dispatchEvent(new FakeEvent(AUDIO_RESULT_EVENT, {
      detail: {
        requestId: event.detail.requestId,
        nonce: nonce,
        type: "hello"
      }
    }));
  });

  documentRoot.addEventListener(AUDIO_COMMAND_EVENT, (event) => {
    commands.push(event.detail);
    documentRoot.dispatchEvent(new FakeEvent(AUDIO_RESULT_EVENT, {
      detail: {
        requestId: event.detail.requestId,
        nonce: nonce + "-" + commands.length,
        command: event.detail.command,
        success: true,
        reason: event.detail.command === "toggle" ? "paused" : "playing",
        before: { playing: true, mediaCount: 1, webAudioCount: 0 },
        after: { playing: false, mediaCount: 0, webAudioCount: 0 }
      }
    }));
  });

  return { helloRequests, commands };
}

test("empty bridged metadata with zero audio activity does not create a player", async () => {
  const content = loadContent({
    title: "Certificates, Identifiers & Profiles - Apple Developer",
  });
  assert.equal(content.messages.at(-1)?.state, null);

  content.postBridgedMetadata({
    title: null,
    artist: null,
    album: null,
    artworkURLs: [],
    playbackState: null,
    audioActivity: { playing: false, mediaCount: 0, webAudioCount: 0 },
  });
  await waitForState();

  assert.equal(content.messages.at(-1)?.state, null);
});

test("clearing bridged metadata removes the page player", async () => {
  const content = loadContent();
  content.postBridgedMetadata({
    title: "Certificates, Identifiers & Profiles - Apple Developer",
    artist: null,
    album: null,
    artworkURLs: [],
    playbackState: "paused",
    audioActivity: { playing: false, mediaCount: 0, webAudioCount: 0 },
  });
  await waitForState();
  assert.equal(content.messages.at(-1)?.state?.title, "Certificates, Identifiers & Profiles - Apple Developer");

  content.postBridgedMetadata({
    title: null,
    artist: null,
    album: null,
    artworkURLs: [],
    playbackState: null,
    audioActivity: { playing: false, mediaCount: 0, webAudioCount: 0 },
  });
  await waitForState();

  assert.equal(content.messages.at(-1)?.state, null);
});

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

test("runtime toggle command uses the MAIN audio channel", async () => {
  const element = makeElement({ paused: false, currentTime: 30, duration: 200 });
  element.pauseCalls = 0;
  element.pause = () => {
    element.pauseCalls += 1;
    element.paused = true;
  };

  const content = loadContent({ media: [element] });
  const shim = installMainAudioShim(content.documentRoot);
  const listener = content.commandListeners[0];
  assert.ok(listener);

  const response = await new Promise((resolve) => {
    const keepAlive = listener(
      { type: "command", command: "toggle" },
      {},
      resolve
    );
    assert.equal(keepAlive, true);
  });

  assert.equal(shim.helloRequests.length, 1);
  assert.match(shim.helloRequests[0].requestId, /^beardie-/);
  assert.equal(shim.commands.length, 1);
  assert.equal(shim.commands[0].command, "toggle");
  assert.equal(shim.commands[0].nonce, "test-nonce");
  assert.equal(response.success, true);
  assert.equal(response.transport, "main-audio");
  assert.equal(response.reason, "paused");
  assert.equal(element.pauseCalls, 0);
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
    setTimeout,
    clearTimeout,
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
    setTimeout,
    clearTimeout,
    setInterval() {
      return 0;
    },
    ...extraGlobals.globals,
  };
  vm.createContext(sandbox);
  vm.runInContext(shimSource, sandbox);
  return { messages, sandbox, windowMock, documentRoot };
}

function waitForAudioResult(documentRoot, timeoutMs = 2000) {
  return new Promise((resolve, reject) => {
    const listener = (event) => {
      documentRoot.removeEventListener(AUDIO_RESULT_EVENT, listener);
      clearTimeout(timer);
      resolve(event.detail);
    };
    const timer = setTimeout(() => {
      documentRoot.removeEventListener(AUDIO_RESULT_EVENT, listener);
      reject(new Error("audio result timeout"));
    }, timeoutMs);
    documentRoot.addEventListener(AUDIO_RESULT_EVENT, listener);
  });
}

async function audioCommand(documentRoot, command, nonce) {
  const resultPromise = waitForAudioResult(documentRoot);
  documentRoot.dispatchEvent({
    type: AUDIO_COMMAND_EVENT,
    detail: { requestId: "command-" + Math.random(), nonce, command }
  });
  return resultPromise;
}

async function audioNonce(documentRoot) {
  const resultPromise = waitForAudioResult(documentRoot);
  documentRoot.dispatchEvent({
    type: AUDIO_HELLO_EVENT,
    detail: { requestId: "hello-" + Math.random() }
  });
  const result = await resultPromise;
  return result.nonce;
}

function makeFakeMediaClass() {
  return class FakeMedia extends EventTarget {
    constructor() {
      super();
      this.paused = true;
      this.ended = false;
      this.readyState = 0;
      this.currentTime = 0;
      this.duration = NaN;
      this.volume = 1;
      this.muted = false;
      this.currentSrc = "https://example.test/audio.mp3";
      this.id = "detached-audio";
      this.tagName = "AUDIO";
      this.isConnected = false;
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
  };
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

test("audio command channel pauses and resumes detached media with nonce rotation", async () => {
  const FakeMedia = makeFakeMediaClass();
  const { documentRoot } = loadShimGlobals({
    globals: { HTMLMediaElement: FakeMedia, EventTarget, Event },
  });
  const element = new FakeMedia();
  element.play();
  element.dispatchEvent(new Event("playing"));

  const nonce = await audioNonce(documentRoot);
  const pauseResult = await audioCommand(documentRoot, "pause", nonce);

  assert.equal(pauseResult.success, true);
  assert.equal(pauseResult.after.playing, false);
  assert.equal(pauseResult.pausedMedia.length, 1);
  assert.equal(element.paused, true);
  assert.notEqual(pauseResult.nonce, nonce);

  const playResult = await audioCommand(documentRoot, "play", pauseResult.nonce);
  assert.equal(playResult.success, true);
  assert.equal(playResult.after.playing, true);
  assert.equal(element.paused, false);
});

test("audio command channel rejects an invalid nonce", async () => {
  const FakeMedia = makeFakeMediaClass();
  const { documentRoot } = loadShimGlobals({
    globals: { HTMLMediaElement: FakeMedia, EventTarget, Event },
  });
  const element = new FakeMedia();
  element.play();
  element.dispatchEvent(new Event("playing"));

  const result = await audioCommand(documentRoot, "pause", "invalid-nonce");
  assert.equal(result.success, false);
  assert.equal(result.reason, "invalid-nonce");
  assert.equal(element.paused, false);
});

test("audio command channel suspends and resumes Web Audio sources", async () => {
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

    suspend() {
      this.state = "suspended";
      return Promise.resolve();
    }

    resume() {
      this.state = "running";
      return Promise.resolve();
    }
  }

  const { documentRoot } = loadShimGlobals({
    globals: { AudioContext: FakeAudioContext, EventTarget, Event },
    window: { AudioContext: FakeAudioContext },
  });
  const context = new FakeAudioContext();
  const source = context.createBufferSource();
  source.start();

  const nonce = await audioNonce(documentRoot);
  const pauseResult = await audioCommand(documentRoot, "pause", nonce);
  assert.equal(pauseResult.success, true);
  assert.equal(pauseResult.after.playing, false);
  assert.equal(context.state, "suspended");

  const playResult = await audioCommand(documentRoot, "play", pauseResult.nonce);
  assert.equal(playResult.success, true);
  assert.equal(playResult.after.playing, true);
  assert.equal(context.state, "running");
});
