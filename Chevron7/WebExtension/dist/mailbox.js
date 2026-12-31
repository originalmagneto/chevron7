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
  const WIDTHS = "mailboxWidths";
  const ROWS = "mailboxRows";
  const DISABLED = "siteDisabled:" + location.host; // The popup's switch, see content.js.
  // Points. The message always keeps the rest, at least MESSAGE_MIN.
  const COLUMNS = {
    folders: { label: "Šírka priečinkov", selector: "aside.idsk-sidemenu__container", min: 180, max: 480 },
    list: { label: "Šírka zoznamu správ", selector: ".idsk-layout__main-content", min: 320, max: 1000 },
  };
  const MESSAGE_MIN = 420;
  const MESSAGE = /^\/message\/[^/]+(\/importId\/[^/]+)?\/?$/;
  const root = document.documentElement;

  // An editor of a draft, a reply or the sign-in is another site of the portal, and it refuses to open in a frame.
  // Its address goes to the whole window. A submitted form, a download or a link to an app is left alone.
  function leave(event) {
    const url = new URL(event.destination.url);
    if (url.protocol !== "https:" || url.origin === location.origin) return;
    if (!event.cancelable || event.formData || event.downloadRequest != null) return;
    event.preventDefault();
    window.top.location.assign(url.href);
  }

  if (window.top !== window) {
    // Other frames of the portal, for instance the one that renews the sign-in, stay as they are.
    if (window.name !== PANE) return;
    root.dataset.c7Mailbox = "message";
    globalThis.navigation?.addEventListener("navigate", leave);
    return;
  }

  // Folders, the list and a readable message need this much.
  const wide = window.matchMedia("(min-width: 1180px)");
  let on = false;
  let pane = null;
  let opened = null;
  let widths = {};
  let rows = "100";
  let rowsSet = false;

  function save(values) {
    browser.storage.local.set(values).catch((error) => console.warn("[Chevron7] nastavenie schránky sa neuložilo", error));
  }

  // The portal starts with 10 messages after every load and keeps a change only until the next one.
  function setRows() {
    if (rowsSet) return;
    const select = document.querySelector(".idsk-table__pager-dropdown select");
    if (!select || !document.querySelector("#messages tbody tr")) return;
    rowsSet = true;
    if (select.value === rows || ![...select.options].some((option) => option.value === rows)) return;
    select.value = rows;
    select.dispatchEvent(new Event("change", { bubbles: true }));
  }

  function applyWidths() {
    for (const name of Object.keys(COLUMNS)) {
      if (Number.isFinite(widths[name])) root.style.setProperty(`--c7-${name}`, `${widths[name]}px`);
      else root.style.removeProperty(`--c7-${name}`);
    }
  }

  // A line between two columns: drag it, move it with the arrow keys, double-click for the original width.
  function divider(name) {
    const { label, selector, min, max } = COLUMNS[name];
    const width = (key) => document.querySelector(COLUMNS[key].selector)?.getBoundingClientRect().width ?? 0;
    const element = document.createElement("div");
    element.className = `c7-mailbox-divider c7-mailbox-divider--${name}`;
    element.tabIndex = 0;
    element.title = "Potiahnutím zmeníte šírku stĺpca, dvojklikom ju vrátite.";
    for (const [key, value] of Object.entries({ role: "separator", "aria-orientation": "vertical", "aria-label": label, "aria-valuemin": min, "aria-valuemax": max })) {
      element.setAttribute(key, value);
    }
    const resize = (value) => {
      const other = name === "folders" ? "list" : "folders";
      const room = window.innerWidth - width(other) - MESSAGE_MIN;
      widths = { ...widths, [name]: Math.round(Math.max(min, Math.min(max, room, value))) };
      element.setAttribute("aria-valuenow", widths[name]);
      applyWidths();
    };
    let drag = null;
    element.addEventListener("pointerdown", (event) => {
      if (event.button !== 0) return;
      event.preventDefault();
      element.focus();
      // Keeps the moves coming even over the frame with the message.
      element.setPointerCapture(event.pointerId);
      drag = { x: event.clientX, width: document.querySelector(selector).getBoundingClientRect().width };
    });
    element.addEventListener("pointermove", (event) => { if (drag) resize(drag.width + event.clientX - drag.x); });
    const end = () => { if (drag) { drag = null; save({ [WIDTHS]: widths }); } };
    element.addEventListener("pointerup", end);
    element.addEventListener("pointercancel", end);
    element.addEventListener("keydown", (event) => {
      const step = { ArrowLeft: -20, ArrowRight: 20 }[event.key];
      if (!step) return;
      event.preventDefault();
      resize(width(name) + step);
      save({ [WIDTHS]: widths });
    });
    element.addEventListener("dblclick", () => {
      widths = { ...widths };
      delete widths[name];
      applyWidths();
      save({ [WIDTHS]: widths });
    });
    return element;
  }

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
    return { element, full, empty, frame: null, dividers: Object.keys(COLUMNS).map(divider) };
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
    pane?.dividers.forEach((element) => element.remove());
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
      // Another site got into the frame, where it may refuse to show. The message opens alone and works there.
      const address = opened;
      clear();
      return location.assign(address);
    }
    clear();
    // Back in a folder: the message was deleted or moved, so the list beside is out of date.
    if (path.pathname === "/" || path.pathname.startsWith("/folder/") || path.pathname === "/search") location.reload();
    // Everything else, for instance a reply, gets the whole window.
    else location.assign(path.href);
  }

  function sync() {
    setRows();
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
    if (pane.element.parentElement !== content) content.append(...pane.dividers, pane.element);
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
        save({ [KEY]: on });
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

  // The person's own choice of the number of messages replaces the 100.
  document.addEventListener("change", (event) => {
    if (!event.isTrusted || !event.target.matches?.(".idsk-table__pager-dropdown select")) return;
    rowsSet = true;
    save({ [ROWS]: event.target.value });
  }, true);

  let queued = false;
  function queue() {
    if (queued) return;
    queued = true;
    requestAnimationFrame(() => { queued = false; sync(); });
  }

  async function start() {
    try {
      const stored = await browser.storage.local.get([KEY, WIDTHS, ROWS, DISABLED]);
      if (stored[DISABLED] === true) return;
      on = stored[KEY] === true;
      widths = stored[WIDTHS] ?? {};
      rows = stored[ROWS] ?? rows;
      applyWidths();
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
