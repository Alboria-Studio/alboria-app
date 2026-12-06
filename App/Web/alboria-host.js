// The host object the social bundle expects (alboria-web packages/social-app/src/host.ts), built on
// the native bridge. The shell injects this script at document start, followed by a call to
// installAlboriaHost(config) with the values only the shell knows, so the object exists before any
// script of the page runs.
//
// Web to native: window.webkit.messageHandlers.alboria.postMessage({ type, id?, payload? })
// Native to web: window.alboriaReceive({ type, id?, payload? })
// A request carries an id; the shell answers with { type: "reply" | "error", id, payload }.
"use strict";

function installAlboriaHost(config) {
  const handler = window.webkit.messageHandlers.alboria;
  const pending = new Map();
  const listeners = new Set();
  let nextId = 1;

  /** Sends a message that expects no answer. */
  const post = (type, payload) => handler.postMessage({ type, payload: payload ?? null });

  /** Sends a request and resolves with the shell's reply (or rejects with its error). */
  const request = (type, payload) =>
    new Promise((resolve, reject) => {
      const id = nextId++;
      pending.set(id, { resolve, reject });
      handler.postMessage({ type, id, payload: payload ?? null });
    });

  /** Entry point for every message from the shell. */
  const receive = (message) => {
    if (!message || typeof message.type !== "string") return;
    if ((message.type === "reply" || message.type === "error") && pending.has(message.id)) {
      const { resolve, reject } = pending.get(message.id);
      pending.delete(message.id);
      if (message.type === "reply") resolve(message.payload);
      else reject(new Error(String(message.payload?.message ?? "The app refused the request")));
      return;
    }
    for (const listener of listeners) listener(message);
  };

  const host = Object.freeze({
    apiBase: config.apiBase,
    lang: config.lang,
    theme: config.theme,
    assetBase: config.assetBase,
    capabilities: Object.freeze({ ...config.capabilities }),
    route: Object.freeze({ ...config.route }),
    token: () => request("token"),
    navigate: (route) => post("navigate", route),
    openExternal: (url) => post("openExternal", { url: String(url) }),
    playSound: (name) => post("playSound", { name: String(name) }),
    gameAction: (action) => post("gameAction", action),
  });

  // Fixed once installed: page code can read these but not replace them.
  const fixed = (name, value) =>
    Object.defineProperty(window, name, { value, writable: false, configurable: false, enumerable: false });
  fixed("alboriaHost", host);
  fixed("alboriaReceive", receive);
  // Shell messages outside the social contract (readiness, diagnostics).
  fixed(
    "alboriaBridge",
    Object.freeze({
      post,
      request,
      subscribe(listener) {
        listeners.add(listener);
        return () => listeners.delete(listener);
      },
    }),
  );
}
