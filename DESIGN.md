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
  sheet-display:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "clamp(30px, 4.9vw, 80px)"
    fontWeight: 640
    lineHeight: 1
    letterSpacing: "-0.04em"
  headline:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "clamp(34px, 5vw, 66px)"
    fontWeight: 620
    lineHeight: 1.03
    letterSpacing: "-0.038em"
  title:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "clamp(22px, 2.3vw, 30px)"
    fontWeight: 600
    lineHeight: 1.15
    letterSpacing: "-0.025em"
  lead:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "clamp(17px, 1.45vw, 20px)"
    fontWeight: 400
    lineHeight: 1.5
  body:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "17px"
    fontWeight: 400
    lineHeight: 1.55
  fine:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.5
  chrome:
    fontFamily: "-apple-system, BlinkMacSystemFont, 'SF Pro Text', 'Segoe UI', system-ui, sans-serif"
    fontSize: "14px"
    fontWeight: 500
  evidence:
    fontFamily: "'Geist Mono', ui-monospace, 'SF Mono', Menlo, monospace"
    fontSize: "13px"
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
  section: "clamp(104px, 13vw, 184px)"
  menubar: "44px"
  container: "1280px"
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
- **Seventh Chevron Amber** (`amber`): light, never fill. The last of the seven chevrons above the hero window (with a soft amber drop shadow), the 2px focus outline, text selection, `accent-color` and `caret-color`, and the hover edge and tint of ghost buttons. `amber-hot` is its brighter core where a glow needs a centre.

### Secondary
- **Signed Green** (`signed`): only where the app itself reports a valid signature: the signed banner over the hero sheet, the checkmark on the file icon, the confirmed state in the ZaKo review. Never a decorative or success colour for web parts.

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
- **Sheet Display** (640, clamp(30px, 4.9vw, 80px), line-height 1, -0.04em): the h1 printed on the hero's document sheet, max 13.5ch, balanced.
- **Headline** (620, clamp(34px, 5vw, 66px), 1.03, -0.038em): section titles on the desktop, max 17ch (22ch for the wide variant), balanced.
- **Title** (600, clamp(22px, 2.3vw, 30px), 1.15, -0.025em): sub-titles within a section.
- **Lead** (400, clamp(17px, 1.45vw, 20px), 1.5): the paragraph under a section title, max 38em, in `ink-2`.
- **Body** (400, 17px, 1.55): running copy, max 36em, in `ink-2`.
- **Fine** (400, 14px, 1.5): notes and requirements, max 62em, in `ink-3`.
- **Chrome** (500, 13 to 14px): menu bar, tabs, window labels, file names.
- **Evidence** (Geist Mono, 11 to 13px, tabular figures): the stamp's time, step numbers, counters.

### Named Rules
**The Three Voices Rule.** Copy is Mona Sans, chrome is the system face, numbers that are evidence are Geist Mono. A face never takes another's job: no system face for a headline, no mono for prose.

## Layout

Sections stack down one continuous desktop, each padded `section` at the top and `gutter` at the sides, with content in a 1280px container. The hero is the exception: below the fixed 44px menu bar, a desktop row (a file icon at left, seven chevrons centred) sits over one frontal window at min(92vw, 1440px); the document sheet is positioned exactly over the capture's document area by percentages, so it scales with the capture. Below 1100px the hero's sheet stacks below the window instead of covering it.

Content sections pair copy with a window at 900px and up: a two-column grid of `0.8fr` copy and `1.2fr` window, gap clamp(36px, 6vw, 96px), copy vertically centred. A window may hang off the right edge of the screen (128% width with the section clipping horizontally), as windows do. Under 900px everything is one column, copy first. The download section is centred: title, the install window at up to 620px, then the action. Nothing scrolls sideways on phones (sections clip on x).

## Elevation & Depth

Depth is the macOS window model and nothing else. Windows carry a layered shadow plus a 1px black outline and an inner top highlight; everything on the desktop that is not a window is flat. Windows not in view sit back like inactive windows: a smaller shadow and slightly lower saturation and brightness, eased over 0.7s.

### Shadow Vocabulary
- **Active window** (`0 0 0 1px rgb(0 0 0 / 0.55), 0 2px 6px rgb(4 8 24 / 0.35), 0 28px 48px -12px rgb(4 8 24 / 0.55), 0 70px 120px -30px rgb(4 8 24 / 0.7)`): every window and the install window.
- **Idle window** (`0 0 0 1px rgb(0 0 0 / 0.5), 0 14px 30px -10px rgb(4 8 24 / 0.5)`): a window out of focus, with `saturate(0.75) brightness(0.86)`.
- **Window edge** (`inset 0 0 0 1px rgb(255 255 255 / 0.1), inset 0 1px 0 rgb(255 255 255 / 0.16)`): drawn over the capture as an overlay, never into it.
- **Menu bar** (`inset 0 -1px 0 rgb(214 224 255 / 0.12), 0 10px 30px -18px rgb(4 8 24 / 0.9)` over `blur(22px) saturate(1.6)`): the only glass.

### Named Rules
**The Window-Only Shadow Rule.** Only windows, menus and the buttons that sit on them cast shadows. Copy, tags and section blocks on the desktop stay flat.

## Shapes

Corners follow macOS: windows 14px (the hero window scales clamp(10px, 1.1vw, 16px)), buttons 11px, small buttons and tabs 8px, in-window step cards 12px, the "Mac" band in the privacy route 20px, menu items 6px. Tags are full pills with a 1px currentColor border. The seven chevrons are open strokes (2.4 width, round caps and joins), never filled. Outside steps (what leaves the Mac) are drawn with a dashed 1px border; inside steps are solid window panels.

## Components

### Buttons
- **Shape:** gently rounded (11px), 46px tall, 22px side padding, 16px Mona Sans at 560.
- **Ink (on the sheet):** `sheet-ink` fill with ivory text, inner top highlight and a soft dark drop; hover lifts 1px to #1d2440 with a deeper drop.
- **Line (on the sheet):** transparent with a `sheet-line` border; hover darkens the border to `sheet-ink`.
- **Light (on the desktop):** warm white gradient (#fbf8f2 to #dcd5c8) with dark ink, inner highlight and a long dark drop; hover lifts 1px. The primary action on the desktop (menu-bar "Stiahnuť", the download button at 54px).
- **Ghost (on the desktop):** faint blue tint with a `line-2` border; hover turns the border and tint amber.
- **All:** press scales to 0.97; easing `cubic-bezier(0.22, 1, 0.36, 1)` over 0.25s.

### Tags ("ukážka")
- **Style:** 20px pill, 1px currentColor border, 11.5px Mona Sans at 500. Floating variant sits top right of a window on a dark translucent fill; sheet variant uses `sheet-ink-2`.
- **Use:** on every part the website draws itself. It is a disclosure, not a label.

### Windows
- **Style:** `win` fill, 14px corners, active window shadow, edge overlay; holds a real capture at full width. Overlays drawn by the site (QR code, cover over a capture's banner) are positioned by percentage over the capture.

### Navigation (menu bar)
- **Style:** fixed 44px bar of dark glass, system face at 14px: app icon and bold name, section links as menu items (6px radius, hover tint), SK/EN switch, a live clock in tabular figures, and the light download button.
- **Mobile:** links collapse into a details menu that drops as a menu-bar menu does (12px radius, dark glass, 1px ring).

### Tabs
- **Style:** a segmented strip on a dark inset (11px outer, 3px padding), 34px tabs in the system face; the selected tab takes a light tint and inner highlight. Without JavaScript every panel is shown in order.

### Document sheet and stamp (signature)
The hero sheet is white with `sheet-ink` type, the h1, lead, the ink and line buttons, and a signature line at bottom right. The draggable stamp rests on that line: a 1.5px stamp-blue (#2443a3) outline at 9px radius, tilted -2deg, bold "Podpísané" with the time in Geist Mono; held, it straightens and lifts; released away from the line, it returns home over 0.45s. On landing, the green signed banner appears over the window.

### Install window
A light grey window (#e9ebf2 to #d8dbe6) in the system face showing the drag of the app icon onto the Applications folder, with an animated dashed arrow. Its lightness marks it as a different kind of window (Finder, not Chevron7).

## Do's and Don'ts

### Do:
- **Do** put the product in real captures inside window frames, and draw web-made parts over them only where marked "ukážka".
- **Do** keep every window darker than the desktop and give it the active window shadow.
- **Do** use amber only as light: the seventh chevron, focus (2px outline, 3px offset), selection, a ghost button's hover edge.
- **Do** set window chrome, menu items and file names in the system UI face, and times and evidence numbers in Geist Mono with tabular figures.
- **Do** pair copy and window as 0.8fr and 1.2fr at 900px and up, one column below.
- **Do** keep headings present from the first frame: a reveal only settles them (opacity 0.4 to 1, 14px lift), it never hides them.

### Don't:
- **Don't** split the hero into copy left and product right, put a headline over a window, scatter floating crop cards, or build a numbered feature grid.
- **Don't** add glass anywhere but the menu bar and its menu.
- **Don't** use green for anything but the app's signed state, or amber as a fill.
- **Don't** add a second large light surface on the desktop beyond the document sheet and the install window.
- **Don't** restyle, recolour or crop the inside of a capture; the frame rounds and lifts it only.
- **Don't** use em dashes in any copy.
