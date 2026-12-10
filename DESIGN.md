---
name: Chevron7 website
description: The public homepage of Chevron7 (qualified electronic signatures, native on the Mac), drawn as a midnight Mac desktop holding the app's own windows, with one white document sheet and one amber light.
colors:
  desk: "#131c3a"
  desk-top: "#0d1530"
  desk-low: "#16213f"
  win: "#1e1e1e"
  win-2: "#292929"
  win-line: "rgb(255 255 255 / 0.1)"
  sheet: "#fefefe"
  sheet-ink: "#111522"
  sheet-ink-2: "#454c61"
  sheet-line: "#c9cedb"
  ink: "#f1ece2"
  ink-2: "#c2cbe2"
  ink-3: "#9aa7cb"
  line: "rgb(214 224 255 / 0.12)"
  line-2: "rgb(214 224 255 / 0.22)"
  amber: "#ffb23e"
  amber-hot: "#ffd27a"
  signed: "#4cd964"
typography:
  display:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "clamp(30px, 4.5vw, 68px)"
    fontWeight: 640
    lineHeight: 1
    letterSpacing: "-0.04em"
  title:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "clamp(30px, 3.6vw, 48px)"
    fontWeight: 620
    lineHeight: 1.06
    letterSpacing: "-0.035em"
  sub:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "22px"
    fontWeight: 600
    lineHeight: 1.2
    letterSpacing: "-0.02em"
  body:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "17px"
    fontWeight: 400
    lineHeight: 1.55
  small:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.5
  micro:
    fontFamily: "'Geist Mono', ui-monospace, 'SF Mono', Menlo, monospace"
    fontSize: "12px"
    fontWeight: 400
    fontFeature: "'tnum'"
rounded:
  win: "14px"
  btn: "11px"
  btn-small: "8px"
  step: "12px"
  band: "20px"
  menu-item: "6px"
  pill: "999px"
spacing:
  gutter: "clamp(18px, 4vw, 56px)"
  section: "clamp(88px, 10vw, 136px)"
  menubar: "44px"
  container: "1200px"
  measure: "34em"
components:
  button-ink:
    backgroundColor: "{colors.sheet-ink}"
    textColor: "#fbf8f2"
    rounded: "{rounded.btn}"
    padding: "0 22px"
    height: "46px"
  button-ink-hover:
    backgroundColor: "#1d2440"
  button-line:
    backgroundColor: "transparent"
    textColor: "{colors.sheet-ink}"
    rounded: "{rounded.btn}"
    padding: "0 22px"
    height: "46px"
  button-light:
    backgroundColor: "linear-gradient(180deg, #fbf8f2, #dcd5c8)"
    textColor: "{colors.sheet-ink}"
    rounded: "{rounded.btn}"
    padding: "0 22px"
    height: "46px"
  button-ghost:
    backgroundColor: "rgb(214 224 255 / 0.05)"
    textColor: "{colors.ink}"
    rounded: "{rounded.btn}"
    padding: "0 22px"
    height: "46px"
  button-small:
    rounded: "{rounded.btn-small}"
    padding: "0 12px"
    height: "30px"
  window:
    backgroundColor: "{colors.win}"
    rounded: "{rounded.win}"
  tag:
    backgroundColor: "transparent"
    textColor: "{colors.ink-2}"
    rounded: "{rounded.pill}"
    padding: "0 8px"
    height: "20px"
  menubar:
    backgroundColor: "rgb(13 20 44 / 0.88)"
    textColor: "{colors.ink}"
    typography: "{typography.chrome}"
    height: "{spacing.menubar}"
  tab-selected:
    backgroundColor: "rgb(214 224 255 / 0.16)"
    textColor: "{colors.ink}"
    rounded: "{rounded.btn-small}"
    height: "34px"
---

# Design System: Chevron7 website

## Overview

**Creative North Star: "Plocha" (the desktop)**

The page is a Mac desktop. A midnight blue ground with fine grain holds the app's own windows, each a real capture from Chevron7, framed only by a rounded corner, a hairline and a macOS shadow. The windows are the darkest objects on the page; the desktop is visibly lighter than they are, so every window reads as standing on it. Inside the first window one white document sheet replaces the capture's document area and carries the page's message: the visitor reads the headline as the document being signed.

Light is scarce. The only large light surface is the document sheet (and the light install window at the end, which is a different kind of window on purpose). Amber is not a brand fill but light: the seventh chevron, the focus ring, the selection, the hover edge of a ghost button. Green belongs only to the app's own signed state. Glass exists only where macOS has it: the menu bar and its dropped menu.

The site never pretends web-made parts are the app. Anything drawn by the website over or beside a capture (the sheet, the signed banner, the stamp, the install window) wears a small "ukážka" tag.

**Key Characteristics:**
- Midnight desktop ground (#131c3a family) with fine overlay grain, lighter than the app's near-black windows.
- Real app captures in window frames; the frame rounds and lifts, it never restyles.
- One white sheet per window as the only large light surface; dark ink buttons live on it.
- Amber as light only; green only as the signed state.
- Three faces with fixed jobs: Mona Sans for copy, the system UI face for chrome and file names, Geist Mono for times and evidence numbers.
- Menu-bar navigation with a live clock, as a Mac menu bar.

## Colors

A cool midnight desktop, neutral grey windows, one white sheet, warm ivory ink, and a single amber light.

### Primary
- **Seventh Chevron Amber** (`amber`): light, never fill. The seventh chevron of the ring, at its top, with its dot (a soft amber drop shadow), lit only while the sheet is signed, the 2px focus outline, text selection, `accent-color` and `caret-color`, and the hover edge and tint of ghost buttons. `amber-hot` is its brighter core where a glow needs a centre.

### Secondary
- **Signed Green** (`signed`): only where the app itself reports a valid signature: the signed banner over the hero sheet, the confirmed state in the ZaKo review. Never a decorative or success colour for web parts.

### Neutral
- **Midnight Desk** (`desk`, `desk-top`, `desk-low`): the page ground, darkest under the menu bar (`desk-top`) and settling into an even midnight lower down (`desk-low`), under a fixed fractal-noise grain at 0.22 opacity in overlay blend.
- **Window Grey** (`win`, `win-2`): the app window fill, sampled from the captures; also the fill of in-window panels such as the "stays on the Mac" steps. `win-line` is the window's inner hairline.
- **Document White** (`sheet`) with **Sheet Ink** (`sheet-ink`, `sheet-ink-2`) and **Sheet Rule** (`sheet-line`): everything printed on the document sheet, including its buttons and signature line.
- **Ivory Ink** (`ink`): headings and primary text on the desktop. **Blue Mist** (`ink-2`) for leads and body, **Dusk** (`ink-3`) for fine print, counts and the inactive language link. All three are tinted toward the desktop blue.
- **Desk Hairlines** (`line`, `line-2`): separators, tab-strip outline, ghost button border, footer top edge.

### Named Rules
**The Darkest Object Rule.** A window is always darker than the desktop it stands on. Never lighten a window fill to the ground's value or darken the ground below `desk-top`.

**The One Light Rule.** Amber marks light (the seventh chevron, focus, selection, a hover edge). It never fills a button, a card or a heading.

**The Signed Green Rule.** Green appears only as the app's own signed state.

## Typography

**Display and Body Font:** Mona Sans (variable 200 to 900, self-hosted, with ui-sans-serif and -apple-system fallbacks)
**Chrome Font:** the system UI face (-apple-system, SF Pro Text)
**Mono Font:** Geist Mono (variable, self-hosted)

**Character:** Mona Sans carries everything the page says, set tight and heavy at display sizes; the system face appears only where macOS itself would speak (menu bar, tab strip, window titles, file names, the signed banner), which keeps the desktop believable; Geist Mono with tabular figures appears only for times, counts and evidence numbers.

### Hierarchy
The page uses six sizes and no others. The signed bar drawn inside the hero capture is the one exception: it scales with the capture.
- **Display** (640, clamp(30px, 4.5vw, 68px), line-height 1, -0.04em): the h1 printed on the hero's document sheet, max 13.5ch, balanced.
- **Title** (620, clamp(30px, 3.6vw, 48px), -0.035em): the one h2 of each section, max 24ch, balanced.
- **Sub** (600, 22px): h3 titles inside a section, panel titles, the LAWOSS row.
- **Body** (400, 17px, 1.55): leads and running copy, in `ink-2`, held to the one measure of 34em.
- **Small** (14px): fine notes in `ink-3`, captions under the hero, table heads, chrome, buttons' secondary text.
- **Micro** (12px): tags, the stamp's time in Geist Mono with tabular figures, the signature line's label.

### Named Rules
**The Three Voices Rule.** Copy is Mona Sans, chrome is the system face, numbers that are evidence are Geist Mono. A face never takes another's job: no system face for a headline, no mono for prose.

## Layout

Sections stack down one continuous desktop, each padded `section` at the top and `gutter` at the sides, with content in a 1200px container. Every section has one h2, and every h2 starts on the same left edge. Text is held to one measure, 34em.

The hero is the exception. Below the fixed 44px menu bar the ring of seven stands centred on the desktop with the glowing app icon in its centre; under it one frontal window, never wider than one screen can hold together with the ring. The document sheet is positioned exactly over the capture's document area by percentages, so it scales with the capture. Below 1100px the sheet stacks below the window's title bar instead of covering the capture. The hero offers one action, the download.

Content uses two layouts and no third:
- **Split:** the h2 and its lead on top, then twelve columns at 900px and up: text in columns 1 to 5, one window in columns 6 to 12, both top-aligned. One column below 900px, text first.
- **Stage:** the h2 and its lead, then one object across the container: the privacy ledger, or the pair of portal panels (the rendered form wide enough to read, the PDF request beside it at about half its width).

A capture that cannot be read at the split's 690px is replaced by a crop of the same capture that can, with a sidecar naming its source. On phones a whole window that would be unreadable is shown enlarged and cut to the part that carries the point (`win__pan`).

**Pinned sequences.** The three ways to sign and the three steps of the learning loop are sequences of three panels. In a window at least 900px wide and tall enough, with motion allowed, the block holds its place while the reader scrolls, its panels pass sideways one by one, resting on each, and the page moves on after the last; the three-segment switch above shows the place and jumps to a panel. When the block does not fit with its heading, it is held with the heading above the window's top. On phones, in short windows, under reduced motion and without JavaScript the panels stack and are fully readable. Nothing scrolls sideways at any width.

## Elevation & Depth

Depth is the macOS window model and nothing else. Windows carry a layered shadow plus a 1px black outline and an inner top highlight; everything on the desktop that is not a window is flat. Every window is an active window: none is dimmed or set back.

### Shadow Vocabulary
- **Active window** (`0 0 0 1px rgb(0 0 0 / 0.55), 0 2px 6px rgb(4 8 24 / 0.35), 0 28px 48px -12px rgb(4 8 24 / 0.55), 0 70px 120px -30px rgb(4 8 24 / 0.7)`): every window and the install window.
- **Window edge** (`inset 0 0 0 1px rgb(255 255 255 / 0.1), inset 0 1px 0 rgb(255 255 255 / 0.16)`): drawn over the capture as an overlay, never into it.
- **Menu bar** (`inset 0 -1px 0 rgb(214 224 255 / 0.12), 0 10px 30px -18px rgb(4 8 24 / 0.9)` over `blur(22px) saturate(1.6)`): the only glass.

### Named Rules
**The Window-Only Shadow Rule.** Only windows, menus and the buttons that sit on them cast shadows. Copy, tags and section blocks on the desktop stay flat.

## Shapes

Corners follow macOS: windows 14px (the hero window scales clamp(10px, 1.1vw, 16px)), buttons 11px, small buttons and tabs 8px, in-window step cards 12px, the on-device band 16px, menu items 6px. Tags are full pills with a 1px currentColor border. The seven chevrons are open strokes (2.4 width, round caps and joins), never filled. Outside steps (what leaves the Mac) are drawn with a dashed 1px border; inside steps are solid window panels.

## Components

### Buttons
- **Shape:** gently rounded (11px), 46px tall, 22px side padding, 16px Mona Sans at 560.
- **Ink (on the sheet):** `sheet-ink` fill with ivory text, inner top highlight and a soft dark drop; hover lifts 1px to #1d2440 with a deeper drop.
- **Line (on the sheet):** transparent with a `sheet-line` border; hover darkens the border to `sheet-ink`.
- **Light (on the desktop):** warm white gradient (#fbf8f2 to #dcd5c8) with dark ink, inner highlight and a long dark drop; hover lifts 1px. The primary action on the desktop (menu-bar "Stiahnuť", the download button at 54px).
- **Ghost (on the desktop):** faint blue tint with a `line-2` border; hover turns the border and tint amber.
- **All:** press scales to 0.97; easing `cubic-bezier(0.22, 1, 0.36, 1)` over 0.25s.

### Tags ("ukážka")
- **Style:** 20px pill, 1px currentColor border, 12px Mona Sans at 500. Floating variant sits top right of a window on a dark translucent fill; sheet variant uses `sheet-ink-2`.
- **Use:** on every part the website draws itself. It is a disclosure, not a label.

### Windows
- **Style:** `win` fill, 14px corners, active window shadow, edge overlay; holds a real capture at full width. Overlays drawn by the site (QR code, cover over a capture's banner) are positioned by percentage over the capture.

### Navigation (menu bar)
- **Style:** fixed 44px bar of dark glass, system face at 14px: app icon and bold name, section links as menu items (6px radius, hover tint), SK/EN switch, a live clock in tabular figures, and the light download button.
- **Mobile:** links collapse into a details menu that drops as a menu-bar menu does (12px radius, dark glass, 1px ring).

### Three-segment switch
- **Style:** a segmented strip on a dark inset (11px outer, 3px padding), at most 420px wide, three equal segments on one row down to 360px, in the system face; the selected segment takes a light tint and inner highlight.
- **Use:** always three segments. In the conversion steps it switches panels with a 200ms fade; in a pinned sequence it shows the current panel and jumps to one. Without JavaScript it is hidden and every panel is shown in order with its own heading.

### Ring of seven
Seven open chevrons on a circle, apex outward, the seventh at the top with a dot above it. Our own geometry: no track, no inner ring, no symbols, and it never turns. In the hero the looping app icon sits in its centre, screen-blended onto the desktop. Six chevrons lock clockwise as the page arrives; the seventh, the icon's light and the signed bar wait until the stamp lands, and they follow the stamp when it is dragged off the line and returned. Without JavaScript or with reduced motion the complete signed state is shown: the icon's poster and the seventh lit. The ring appears exactly twice: in the hero and, small and closed, above the download title. It is decorative and hidden from assistive technology.

### Ledger
The privacy section is one table: what it is about, what stays on the Mac, what goes out. A dark inset panel with hairline rows; the "goes out" column stands behind a dashed edge. Under 900px each row becomes a card with the two labels above their values.

### On-device band
In the advocate section, a tinted band with a line drawing (a paper original inside a Mac with its cord and seal, signature and stamp bracketed, and a dashed line toward a cloud stopped by a cross) beside the promise that the scan goes to no server and no cloud.

### Document sheet and stamp (signature)
The hero sheet is white with `sheet-ink` type, the h1, lead, one ink button, and a signature line at bottom right. The draggable stamp rests on that line: a 1.5px stamp-blue (#2443a3) outline at 9px radius, tilted -2deg, bold "Podpísané" with the time in Geist Mono; held, it straightens and lifts; released away from the line, it returns home over 0.45s. On landing, the green signed banner appears over the window.

### Install window
A light grey window (#e9ebf2 to #d8dbe6) in the system face showing the drag of the app icon onto the Applications folder, with an arrow between them; the icon can be dragged, or activated from the keyboard, to start the download, and a visible line under the window says so. Its lightness marks it as a different kind of window (Finder, not Chevron7).

## Do's and Don'ts

### Do:
- **Do** put the product in real captures inside window frames, and draw web-made parts over them only where marked "ukážka".
- **Do** keep every window darker than the desktop and give it the active window shadow.
- **Do** use amber only as light: the seventh chevron, focus (2px outline, 3px offset), selection, a ghost button's hover edge.
- **Do** set window chrome, menu items and file names in the system UI face, and times and evidence numbers in Geist Mono with tabular figures.
- **Do** use only the split and the stage layouts, six type sizes and the one 34em measure.
- **Do** keep headings present from the first frame: a reveal only settles a whole section once (opacity 0.6 to 1, 12px lift, 0.4s), it never hides text.

### Don't:
- **Don't** split the hero into copy left and product right, put a headline over a window, scatter floating crop cards, or build a numbered feature grid.
- **Don't** add glass anywhere but the menu bar and its menu.
- **Don't** use green for anything but the app's signed state, or amber as a fill.
- **Don't** add a second large light surface on the desktop beyond the document sheet and the install window.
- **Don't** restyle or recolour the inside of a capture; the frame rounds and lifts it only. A crop must come from a real capture and carry a sidecar naming it.
- **Don't** dim a window, add a second tag to one object, or add a fourth segment to a switch.
- **Don't** give the ring a track, symbols or rotation, and never explain the name.
- **Don't** use em dashes in any copy.
