// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

// Replies and submissions at message-constructor-web.slovensko.sk. Marks the portal's
// signing buttons, composer.css adds "cez Chevron7" to them. The portal's text, its handlers and the way the
// document reaches Chevron7 stay as they are, and nothing is pressed or read by this script.
(() => {
  if (globalThis.__chevron7Composer) return;
  globalThis.__chevron7Composer = true;

  const DISABLED = "siteDisabled:" + location.host; // The popup's switch, see content.js.
  // Whole labels only. A button that also sends the message keeps the portal's looks and words.
  const SIGN = {
    "Podpísať": "sk", "Podpísať označené prílohy": "sk", "Podpísať spolu s označenými prílohami": "sk",
    "Sign": "en", "Sign selected attachments": "en", "Sign together with selected attachments": "en",
  };

  function sync() {
    for (const label of document.querySelectorAll("button .idsk-button__label")) {
      const button = label.closest("button");
      const language = SIGN[label.textContent.trim()];
      if (language === undefined) button.removeAttribute("data-c7-sign");
      else if (button.getAttribute("data-c7-sign") !== language) button.setAttribute("data-c7-sign", language);
    }
  }

  let queued = false;
  function queue() {
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => { queued = false; sync(); });
  }

  async function start() {
    try {
      if ((await browser.storage.local.get(DISABLED))[DISABLED] === true) return;
    } catch (error) {
      console.warn("[Chevron7] nastavenie stránky sa nepodarilo načítať", error);
    }
    document.documentElement.dataset.c7Composer = "on";
    new MutationObserver(queue).observe(document.documentElement, { childList: true, characterData: true, subtree: true });
    sync();
  }
  start();
})();
