// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

// Chromium compatibility for the shared extension scripts (spike).
//
// The Safari extension in WebExtension/dist is written against `browser.*`.
// Chrome, Edge, Brave and Arc offer `chrome.*` and differ in three places that
// matter here, so the Chromium build loads this file first in the background
// worker, the content script's isolated world and the popup, and the shared
// scripts stay byte for byte what Safari runs:
//
// 1. `runtime.onMessage` listeners there answer through `sendResponse` and
//    `return true`; a returned Promise is not an answer.
// 2. A native host name may hold only lowercase letters, digits, dots and
//    underscores, so the Safari name "app.slovensko.chevron7.WebExtension" is
//    replaced by the Chromium host's.
// 3. One message from the native host may not exceed 1 MB. Every native request
//    therefore opens a port (`connectNative`) instead of `sendNativeMessage`, and
//    a reply that does not fit arrives as numbered chunks, joined here. A signed
//    result is consumed in the app when it is read, so it cannot be asked for again.
//
// The facade carries only what the shared scripts use. It never repeats a
// request: background.js alone decides that, and only for status.
(() => {
  const api = globalThis.chrome;
  if (!api || !api.runtime) return;

  const NATIVE_HOST = "app.slovensko.chevron7.chromium";

  function adaptListener(listener) {
    return (message, sender, sendResponse) => {
      let result;
      try {
        result = listener(message, sender);
      } catch (error) {
        console.error("[Chevron7] spracovanie správy zlyhalo", error);
        return false;
      }
      if (result && typeof result.then === "function") {
        result.then(sendResponse, (error) => {
          console.error("[Chevron7] spracovanie správy zlyhalo", error);
          sendResponse(undefined);
        });
        return true;
      }
      return false;
    };
  }

  function nativeRequest(message) {
    return new Promise((resolve, reject) => {
      let port;
      try {
        port = api.runtime.connectNative(NATIVE_HOST);
      } catch (error) {
        reject(error);
        return;
      }
      const parts = [];
      let received = 0;
      let settled = false;
      const settle = (complete, value) => {
        if (settled) return;
        settled = true;
        try { port.disconnect(); } catch (error) { /* already closed */ }
        complete(value);
      };
      port.onMessage.addListener((frame) => {
        const isChunk = frame && typeof frame.chunk === "string"
          && Number.isInteger(frame.index) && Number.isInteger(frame.count)
          && frame.index >= 0 && frame.index < frame.count;
        if (!isChunk) {
          settle(resolve, frame);
          return;
        }
        if (parts[frame.index] === undefined) {
          parts[frame.index] = frame.chunk;
          received += 1;
        }
        if (received === frame.count) {
          try {
            settle(resolve, JSON.parse(parts.join("")));
          } catch (error) {
            settle(reject, error);
          }
        }
      });
      port.onDisconnect.addListener(() => {
        const reason = api.runtime.lastError && api.runtime.lastError.message;
        settle(reject, new Error(reason || "Natívny hostiteľ Chevron7 sa odpojil bez odpovede."));
      });
      port.postMessage(message);
    });
  }

  const runtime = Object.freeze({
    get id() { return api.runtime.id; },
    getURL: (path) => api.runtime.getURL(path),
    sendMessage: (message) => api.runtime.sendMessage(message),
    // The Safari name background.js passes is ignored: there is one host here.
    sendNativeMessage: (_application, message) => nativeRequest(message),
    onMessage: Object.freeze({
      addListener: (listener) => api.runtime.onMessage.addListener(adaptListener(listener))
    })
  });

  const facade = Object.freeze({ runtime, storage: api.storage, tabs: api.tabs });
  Object.defineProperty(globalThis, "browser", { value: facade, configurable: true, writable: false });
})();
