// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

// Three columns for the mailbox at schranka3.slovensko.sk: folders, the list and the opened message.
//
// The portal opens a message by going to /message/<id>. In the three columns the same address opens in a
// frame beside the list, and only after the person's own click on a row. Nothing is opened ahead, no
// button of the portal is pressed and no message is read by this script or sent anywhere.
(() => {
  // Safari injects scripts again into open pages when the extension is reloaded.
  if (globalThis.__chevron7Mailbox) return;
  globalThis.__chevron7Mailbox = true;

  const PANE = "chevron7-mailbox-message";
  const KEY = "mailboxColumns";
  const MESSAGE = /^\/message\/[^/]+(\/importId\/[^/]+)?\/?$/;
  const root = document.documentElement;

  if (window.top !== window) {
    // Other frames of the portal, for instance the one that renews the sign-in, stay as they are.
    if (window.name === PANE) root.dataset.c7Mailbox = "message";
    return;
  }

  // Folders, the list and a readable message need this much.
  const wide = window.matchMedia("(min-width: 1180px)");
  let on = false;
  let pane = null;
  let opened = null;

  function build() {
    const element = document.createElement("section");
    element.className = "c7-mailbox-pane";
    element.setAttribute("aria-label", "Otvorená správa");
    const bar = document.createElement("div");
    bar.className = "c7-mailbox-pane__bar";
    const credit = document.createElement("span");
    credit.textContent = "Tri stĺpce pridal Chevron7";
    const full = document.createElement("button");
    full.type = "button";
    full.textContent = "Otvoriť na celú šírku";
    full.hidden = true;
    full.addEventListener("click", () => { if (opened) location.assign(opened); });
    bar.append(credit, full);
    const empty = document.createElement("p");
    empty.className = "c7-mailbox-pane__empty";
    empty.textContent = "Vyberte správu zo zoznamu.";
    element.append(bar, empty);
    return { element, full, empty, frame: null };
  }

  function show(address) {
    opened = address;
    pane.frame?.remove();
    // A new frame each time keeps the browser's Back button on the list.
    const frame = document.createElement("iframe");
    frame.name = PANE;
    frame.title = "Otvorená správa";
    frame.src = address;
    pane.frame = frame;
    pane.element.append(frame);
    pane.empty.hidden = true;
    pane.full.hidden = false;
    mark();
  }

  function clear() {
    opened = null;
    pane?.element.remove();
    pane = null;
  }

  function mark() {
    for (const row of document.querySelectorAll("#messages .idsk-table__row")) {
      const link = row.querySelector("a.edesk-message-list-row-link");
      row.toggleAttribute("data-c7-open", opened !== null && link?.href === opened);
    }
  }

  // The portal changes pages inside the frame without loading, so its address is checked here.
  function follow() {
    let path;
    try {
      const at = pane?.frame?.contentWindow?.location;
      if (!at || at.href === "about:blank" || MESSAGE.test(at.pathname)) return;
      path = { pathname: at.pathname, href: at.href };
    } catch {
      return; // Another site of the portal. It stays in the frame.
    }
    clear();
    // Back in a folder: the message was deleted or moved, so the list beside is out of date.
    if (path.pathname === "/" || path.pathname.startsWith("/folder/") || path.pathname === "/search") location.reload();
    // Everything else, for instance a reply, gets the whole window.
    else location.assign(path.href);
  }

  function sync() {
    const list = document.querySelector("#messages .idsk-table");
    const content = document.querySelector(".idsk-layout__content");
    const usable = Boolean(list && content && wide.matches && document.querySelector("aside.idsk-sidemenu__container"));
    offer(usable);
    if (!usable || !on) {
      if (root.dataset.c7Mailbox) delete root.dataset.c7Mailbox;
      if (pane) clear();
      return;
    }
    if (root.dataset.c7Mailbox !== "columns") root.dataset.c7Mailbox = "columns";
    if (!pane) pane = build();
    if (pane.element.parentElement !== content) content.append(pane.element);
    mark();
  }

  function offer(usable) {
    const place = document.querySelector(".edesk-message-list-header > .flex > .flex");
    let button = document.querySelector(".c7-mailbox-switch");
    if (!usable || !place) return button?.remove();
    if (!button) {
      button = document.createElement("button");
      button.type = "button";
      button.className = "c7-mailbox-switch";
      button.textContent = "Tri stĺpce";
      button.title = "Zoznam a otvorená správa vedľa seba. Funkcia Chevron7.";
      button.addEventListener("click", () => {
        on = !on;
        browser.storage.local.set({ [KEY]: on }).catch((error) => console.warn("[Chevron7] nastavenie schránky sa neuložilo", error));
        sync();
      });
    }
    if (button.parentElement !== place) place.append(button);
    if (button.getAttribute("aria-pressed") !== String(on)) button.setAttribute("aria-pressed", String(on));
  }

  // Before the portal's own handler, which would replace the list with the message.
  document.addEventListener("click", (event) => {
    if (root.dataset.c7Mailbox !== "columns" || !event.isTrusted) return;
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    const row = event.target.closest?.("#messages .idsk-table__row--clickable");
    if (!row || event.target.closest("input, button, label, .idsk-table__cell--checkbox")) return;
    const link = row.querySelector("a.edesk-message-list-row-link");
    if (!link || link.origin !== location.origin || !MESSAGE.test(link.pathname)) return;
    event.preventDefault();
    event.stopImmediatePropagation();
    show(link.href);
  }, true);

  let queued = false;
  function queue() {
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => { queued = false; sync(); });
  }

  async function start() {
    try {
      on = (await browser.storage.local.get(KEY))[KEY] === true;
    } catch (error) {
      console.warn("[Chevron7] nastavenie schránky sa nepodarilo načítať", error);
    }
    new MutationObserver(queue).observe(document.body, { childList: true, subtree: true });
    wide.addEventListener("change", queue);
    setInterval(follow, 500);
    sync();
  }
  start();
})();
