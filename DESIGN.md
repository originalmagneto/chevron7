---
name: Chevron7 website
description: The public homepage of Chevron7 (qualified electronic signatures, native on the Mac), a sister product of LAWOSS: the family's ground, type, cards and buttons, lit by one amber light.
colors:
  bg: "#0a0e14"
  bg-2: "#0c1118"
  surface: "#10171f"
  surface-2: "#141c26"
  surface-3: "#19222e"
  ink: "#e9e4da"
  ink-2: "#a8b0ba"
  ink-3: "#75808c"
  line: "rgba(233, 228, 218, 0.08)"
  line-2: "rgba(233, 228, 218, 0.14)"
  amber: "#ffb23e"
  amber-hot: "#ffd27a"
  rule-grey: "#777c94"
typography:
  display:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "clamp(34px, 5vw, 58px)"
    fontWeight: 600
    lineHeight: 1.05
    letterSpacing: "-0.035em"
  headline:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "clamp(36px, 5.2vw, 64px)"
    fontWeight: 600
    lineHeight: 1.04
    letterSpacing: "-0.04em"
  lead:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "clamp(17px, 1.5vw, 19px)"
    fontWeight: 400
    lineHeight: 1.5
  title:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "clamp(19px, 1.7vw, 22px)"
    fontWeight: 600
    lineHeight: 1.2
    letterSpacing: "-0.02em"
  body:
    fontFamily: "'Mona Sans', ui-sans-serif, -apple-system, BlinkMacSystemFont, 'Segoe UI', sans-serif"
    fontSize: "15.5px"
    fontWeight: 400
    lineHeight: 1.55
  label:
    fontFamily: "'Geist Mono', ui-monospace, 'SF Mono', Menlo, monospace"
    fontSize: "13px"
    fontWeight: 500
    letterSpacing: "0.04em"
rounded:
  card: "16px"
  frame: "14px"
  stage: "22px"
  button: "12px"
  gallery-stage: "28px"
  pill: "999px"
  focus: "6px"
spacing:
  gutter: "clamp(16px, 4vw, 56px)"
  section: "clamp(96px, 12vw, 160px)"
  container: "1240px"
components:
  button-primary:
    backgroundColor: "linear-gradient(180deg, #fbf8f2, #d9d2c4)"
    textColor: "{colors.bg}"
    rounded: "{rounded.button}"
    padding: "0 22px"
    height: "46px"
  button-ghost:
    backgroundColor: "rgb(233 228 218 / 0.03)"
    textColor: "{colors.ink}"
    rounded: "{rounded.button}"
    padding: "0 22px"
    height: "46px"
  floating-card:
    backgroundColor: "linear-gradient(180deg, #1b2431, #121921)"
    textColor: "{colors.ink-2}"
    rounded: "{rounded.card}"
    padding: "16px 18px 18px"
  nav-link:
    textColor: "{colors.ink-2}"
  nav-link-hover:
    textColor: "{colors.ink}"
---

# Design System: Chevron7 website

Scope: this file describes the visual system of the public website only (the Astro site in `website/`, Slovak homepage and its English mirror). The macOS app's own SwiftUI interface (Liquid Glass, `DesignSystem.swift`) is documented in `CLAUDE.md` / `AGENTS.md`, not here. The stylesheet (`website/src/styles/global.css`) and the components are the source of the values below; where this file and the code disagree, the code is what ships.

## Overview

**Creative North Star: "The Moment the Seventh Chevron Locks", in the LAWOSS family**

Chevron7 is a sister product of LAWOSS (the open-source app for advocates that signs through Chevron7), executed at the same craft level. A visitor who knows one site recognises the other at once: the same ground, the same two typefaces, the same neutrals, radii, buttons, floating cards, header, footer and section grammar. What is Chevron7's own is the mark and the light: seven chevrons that lock one by one, one amber light that belongs to the seventh, and pictures that are real captures of the shipped app. Nothing is copied that would make the page a LAWOSS template with another logo.

The page is a dark room with one lit point. A near-black blue-grey ground carries warm white type; the cards, windows and stages are lifted a step by gradient, hairline and shadow; amber appears only as light. The product is shown as itself: real captures and recordings from the app (DEMO mode, labelled), never an illustrated interface.

Density is moderate and the pace is calm: one idea per section, a numbered label, a headline, a short lead, then a real screen. Sections alternate between the page ground and a lifted chapter ground.

Motion tells one story. On load seven chevrons on an arc over the glass icon engage one by one, alternating sides from the outside in: each slides in, lands with a small overshoot, flashes amber and settles to warm white; the seventh locks at the top and keeps the amber, then the icon ignites and its light lands on the window. Scrolling reveals headlines, slides galleries in and fills the relay's time track; the flow diagrams send packets along their chains. The default state is always the final, fully visible one, and every motion is added only when reduced motion is not requested.

**Key Characteristics:**
- Family ground (`#0a0e14`), warm white ink in three steps, Mona Sans for text and Geist Mono for labels.
- Seven chevrons as the one recurring mark; the seventh is always the lit one, in amber.
- Cards, floating cards and window frames with a hairline border, deep shadow and a 1px amber-hot rim along the top edge.
- Real app captures and recordings as the product imagery, in frames and in media stages.
- Buttons built as in LAWOSS: a warm white metal primary and a hairline ghost.
- Numbered section labels in mono amber, hairline-separated sections, a lifted chapter ground for alternation.
- Motion that lands on the locked state and is skipped entirely under reduced motion.

## Colors

A cool, nearly monochrome ground shared with LAWOSS, a warm white ink, and a single warm accent that behaves like light rather than paint.

### Ground and surfaces
- **Ground** (bg, `#0a0e14`): page ground, `theme-color`, the footer, the header's glass base and the ink of text on a light fill.
- **Ground 2** (bg-2, `#0c1118`): the second ground step, one below the surfaces.
- **Surface** (`#10171f`), **Surface 2** (`#141c26`), **Surface 3** (`#19222e`): lifted fills. Surface 2 is the chapter ground (`.chapter`: privacy and download) and the base of the media stage.
- **Card gradient** (`#1b2431` to `#121921`): the floating card and the window frame, used for nothing else.

### Ink
- **Ink** (`#e9e4da`, warm white): headlines, titles, the six settled chevrons, emphasised text, the active language.
- **Ink 2** (`#a8b0ba`): leads, body copy under titles, nav links, secondary labels.
- **Ink 3** (`#75808c`): notes, captions, the hero caption, quiet labels.
- **Line** (`rgba(233,228,218,0.08)`) and **Line 2** (`0.14`): section hairlines, card borders, ghost button border, DEMO tag border.
- **Rule Grey** (`#777c94`): the short 40 by 3px bar above ruled column titles.

### Amber (the one light)
- **Amber** (`#ffb23e`): the lit seventh chevron, the focus ring, text selection, the numbered labels (`.num`: 01 to 06), the border of the family signing line, and the tint (as a glow or a 0.05 to 0.42 alpha wash) of rims, hover borders and shadows.
- **Amber Hot** (`#ffd27a`): the filament dot above the seventh chevron and the 1px rim highlight along the top edge of cards and windows.

### Named Rules
**The One Light Rule.** Amber is light, not a brand fill, and it plays small roles only: the seventh chevron and its glow, focus, selection, numbered labels, rims and hover borders. It never fills a button, a card or a section; the primary button is warm white metal. Amber and the family's gold never share a screen: gold does not appear on this site. A second accent hue breaks the world.

**The Quiet Steps Rule.** Hierarchy among text is carried by the three ink steps (ink, ink 2, ink 3), never by colour.

**The Warm White Primary Rule.** The primary action is warm white, so the seventh chevron and the icon stay the only lit point in the hero.

## Typography

**Text and display:** Mona Sans (variable, weights 200 to 900), self-hosted woff2 with a Latin Extended subset for Slovak diacritics, then `ui-sans-serif`, `-apple-system`, `BlinkMacSystemFont`, Segoe UI.
**Labels and data:** Geist Mono (variable), self-hosted the same way, then `ui-monospace`, SF Mono, Menlo. Used for numbered labels, language switch, the DEMO tag, the "Napojené na" names, section eyebrows, the Homebrew command and evidence-like strings.

Both families are SIL OFL 1.1; their licences ship in `/fonts`.

**Character:** one grotesque family at every size, semibold and tightly tracked at display sizes, plain at reading sizes, with a monospace voice for anything that is a label, a name or a number.

### Hierarchy
- **Page title** (600, clamp(34px, 5vw, 58px), -0.035em): the base h1. The hero headline is its own, smaller instance (620, clamp(38px, 3.9vw, 52px), 1.05, -0.04em).
- **Section headline** (600, clamp(36px, 5.2vw, 64px), 1.04, -0.04em): `.sec-title`, max about 16ch, balanced wrap. Component headlines step down to clamp(32px, 4.4vw, 52px) and clamp(26px, 3vw, 38px).
- **Lead** (400, clamp(17px, 1.5vw, 19px), 1.5, Ink 2): one short paragraph under a headline, max about 40ch.
- **Title** (600, clamp(19px, 1.7vw, 22px), 1.2, -0.02em; up to 24px in cards): feature, step and card titles.
- **Body** (400, 15 to 17px, 1.5 to 1.55, Ink 2): copy under titles, max 34 to 36em.
- **Label** (Geist Mono, 500, 12 to 13px, 0.04em; eyebrows 12px, uppercase, 0.08em): numbered labels and small mono text.
- **Note** (400, 14px, 1.45, Ink 3): notes and captions.

Weights in use: 400, 500 (mono labels), 560 (brand wordmark, buttons), 600 (headings), 620 (hero headline).

### Named Rules
**The Size Not Style Rule.** Emphasis is size, weight and ink step. Tracking tightens with size, from -0.02em at titles to -0.04em at display; body, leads and labels stay in sentence case (only the small mono eyebrow is uppercase).

## Layout

One gutter (clamp(16px, 4vw, 56px)) and one rhythm for every section. Sections take vertical padding clamp(96px, 12vw, 160px) (`.section`) or clamp(80px, 9vw, 136px) (`.sec`), and their content sits in a centered container, 1240px for the page's sections (1360px for `.sec-inner`). Splits and grids collapse to one column on narrow screens: features and the privacy cards go from three or two columns to one, the confirmation pair from two to one.

Chapters change the ground: privacy and download sit on Surface 2 (`.chapter`), the rest on the page ground, with a hairline between neighbours. Text blocks align left; the hero is two columns from 1100px (copy 0.85 : art 1.15) and a single column below.

The page, in order: header, hero (copy left, layered composition right), video, "Funkcie" numbered grid (01 to 06), "Napojené na" strip, confirmation pair ("Vy potvrdíte."), privacy with three signing paths, advocates (ZaKo), the LAWOSS family band, download, footer.

## Elevation & Depth

Depth is gradient, hairline and shadow, as in LAWOSS. Cards and windows are lifted off the ground by a deep shadow and a 1px amber-hot rim along the top edge; nothing lifts without a real picture or a real container to lift.

### Shadow Vocabulary
- **Floating card** (`.fc`): `0 40px 70px -30px rgb(0 0 0 / 0.95), 0 0 0 1px rgb(0 0 0 / 0.35), inset 0 1px 0 rgb(255 255 255 / 0.05)` on the card gradient with a 1px `rgb(233 228 218 / 0.16)` border and a 16px radius.
- **Window frame** (`.window`): `0 0 0 1px rgb(0 0 0 / 0.5), 0 60px 120px -40px rgb(0 0 0 / 0.95), 0 -30px 100px -50px rgb(255 178 62 / 0.18)`, 14px radius, Line 2 border; the amber term is the light landing on the window.
- **Top rim** (`.fc::before`, `.window::before`): a 1px line fading in from both sides, `rgb(255 210 122 / 0.5)` at the middle.
- **Primary button**: inset 0 1px highlight, inset 0 -1px shade and a soft drop; a diagonal sheen sweeps across on hover.
- **Pip halo** (`drop-shadow(0 0 14px rgb(255 178 62 / 0.85))`): the lit seventh chevron only.
- **Header glass** (`rgb(10 14 20 / 0.72)`, `backdrop-filter: saturate(1.4) blur(18px)`, 1px Line bottom border): the fixed header once the page scrolls or the mobile menu is open.

### Named Rules
**The Card Rule.** Cards are allowed and carry meaning: a floating card holds a real crop of the app, a statement or a requirement; a window frame holds a real capture. Cards use one construction (`.fc`), one radius (16px) and one rim. Buttons and text on plain ground stay uncarded, and a card never holds another card.

**The Light Not Lift Rule.** Only real captures, cards and the lit chevron cast shadow or light. Body text and layout blocks stay flat on the ground.

## Shapes

Radii: 12px for buttons, 14px for the window frame, 16px for floating cards, 22px as the family's large radius (a token, not used by a rule yet), and 28px for the gallery's media stage (20px on phones). Chips, the control pill, language links and DEMO tags are pills (999px, or 8 to 10px for the language links and menu button). The focus ring has a 6px radius. Lines are 1px hairlines; the short column rule is 40 by 3px. The chevron (an open "^" with round caps and joins) is the signature silhouette, drawn at stroke 12 on an 834 by 1112 box in the hero.

## Components

### Buttons
Built as in LAWOSS: a metal primary and a hairline ghost.
- **Shape:** 12px radius, 46px tall (38px small), 22px side padding (16px small), 15px text at weight 560, 10px gap to an icon.
- **Primary:** vertical gradient `#fbf8f2` to `#d9d2c4`, Ground text, inset highlight and shade, soft drop shadow. Hover lifts 1px, deepens the shadow and sweeps a diagonal sheen across; the arrow glyph moves 3px. Active scales to 0.97.
- **Ghost:** `rgb(233 228 218 / 0.03)` fill, 1px Line 2 border, Ink text, Ink 2 icon. Hover turns the border amber at 0.42 alpha and washes the fill amber at 0.05.
- **Focus:** the global 2px amber ring at 3px offset.
- Under reduced motion all button transitions, lifts and sheens are off.

### Header
Fixed, 72px, transparent over the hero and Header glass once scrolled. Brand is the icon plus the wordmark at weight 560. Anchors in Ink 2, brightening to Ink (250ms). Language switch in Geist Mono (12.5px), the current language on a faint warm white fill. Below 860px the anchors and the language switch fold into a menu button (a 40px bordered square, burger to cross) opening a sheet; the CTA stays beside it. A skip link appears as a warm white button on focus.

### Hero composition
Left, the copy: headline, lead, the primary "Stiahnuť pre Mac" and the ghost "Pozrieť video", then a caption in Ink 3. The hero offers only the download and the video; the source code is never a hero button. Right, a stage whose every length is a share of its own width (container query units): the chevron dial and the glass icon on top, the real main-window capture in a window frame below, and four floating cards (signatures, Safari panel, phone, ZaKo) on its edges, each holding a real crop of the app with a numbered caption and a DEMO tag. Without JavaScript the cards form a fixed stack with the first in front; with it, numbered chips under the stage choose which card leads (the rest dim). On phones the stage shows the window and at most two cards, and a chip shows only the card it names.

### Chevron dial (signature)
Seven chevrons on an arc at 0 and plus or minus 25, 50 and 75 degrees from the top. They engage in the order 75, -75, 50, -50, 25, -25, 0 at 420ms intervals after a 350ms start: slide in 46px, overshoot 5px, flash amber with a halo, settle. Six settle to Ink (warm white); the seventh keeps Amber with an Amber Hot dot and a glow. Then the icon ignites (1.4s) and its light lands on the window. A one-line caption under the stage reads the lock. No ring, no glyphs, no other gate imagery.

### Numbered grid (Funkcie)
Six items in one, two or three columns. Each is a real crop or short loop in a 1400 by 912 frame, a mono amber number, a title and a line of body in Ink 2. A DEMO tag sits on every picture.

### Floating card (`.fc`) and window frame (`.window`)
See Elevation. Floating cards hold real crops (a cropped, scaled capture in an 8px-radius inset) with a numbered caption; the window frame holds a whole capture. Both carry the DEMO tag on the picture itself, so it travels with it.

### "Napojené na" strip
A hairline-bordered band of plain-text names in Geist Mono (slovensko.sk and the other services the shipped build really works with), centered and wrapped. No logos. With a fine pointer and motion it becomes a slow marquee that pauses on hover and focus.

### Confirmation pair
Two real captures in floating cards (the Safari confirmation panel, ZaKo's mandatory review), each with a title and a short line underneath: nothing signs without the person's confirmation.

### Privacy paths
Three signing paths (card, phone, Safari) as three cards, each a mono number, a title and a vertical list of five steps with a 24px line icon (1.6 stroke). Exceptions (the phone relay, timestamp, trust lists, external AI) follow as small icon items; the relay's life is shown on a 3px time track whose fill empties from the left as it scrolls into view.

### Advocates (ZaKo)
A heading and lead, then an on-device promise in a floating card beside a conversion figure (a hairline Mac with a paper original, a scan passing down it, corner brackets closing around each security element, a dashed line to a cloud that stops at a cross; plays once in view, replays on hover, stands finished without motion; monochrome), then a media gallery of the learning steps. The promise itself is the card's title and a line.

### Family band
A floating card with a headline naming the LAWOSS family, one line of body, the signing line (set off by a 2px amber left border, its closing sentence kept on one line) and a ghost button to lawoss.app. No team grid, no company names, no logos.

### Media stage and gallery
A gallery tile is a Surface 2 stage (28px radius, 20px on phones, a faint warm white lift at the top, 1px hairline ring) holding one real recording or capture, whole and edge to edge. A row of stages snaps horizontally (76% of the viewport up to 1040px, 86% on phones) with the next stage peeking at the right; non-current stages sit at 0.45 opacity and 0.94 scale. The current stage plays: a recording runs to its end, a still holds for 6 to 7 seconds, then the gallery advances. One control pill (progress dots plus pause) rides in the current stage; circular arrows sit beside the captions. Captions sit under the stage in Ink 3. Nothing moves when the gallery is off screen, paused or under reduced motion. The video section uses the same stage, with the page's only recording that is not part of a gallery.

### Download
A chapter on Surface 2: the glass icon that lights once on arrival, the headline, the primary download button and a quiet repository link, then two cards (Homebrew command, requirements) and the Buy Me a Coffee button, shown unchanged as a third-party mark.

### Footer
Page ground with a 1px Line top border: brand, tagline, language and licence and source and contact links, and one neutral independence line with the copyright.

## Media

Every picture of the app is a real capture or recording of the shipped build (Demo mode, synthetic documents, names blurred, dark appearance, the app window never resized), labelled DEMO where a signature appears. Captures come as 1x and 2x WebP with a provenance sidecar; recordings are muted, play only on screen and only when motion is allowed, and show their locked final frame as the poster otherwise. Illustrated or invented interfaces are not used, and generated video is never used for the interface.

## Motion

The final, fully visible state is the default. Motion is added by one class (`.motion`, set before first paint and never under reduced motion) and is tied to the scroll or to the person: reveals rise and unblur headlines and leads as they enter the view; galleries glide in from the right; buttons lift and sweep; diagrams play once in view and replay on hover. Page navigation uses native view transitions and is switched off under reduced motion. Nothing loops except the marquee (fine pointer only, paused on hover and focus) and the muted recordings, which pause off screen.

## Do's and Don'ts

### Do:
- **Do** keep amber for the lit seventh chevron, its glow, focus, selection, numbered labels and rims (The One Light Rule).
- **Do** show the product through real captures from DEMO mode, in window frames and floating cards.
- **Do** build buttons as a warm white metal primary and a hairline ghost, primary first.
- **Do** keep one construction for cards (`.fc`) and one for windows (`.window`), shared with LAWOSS.
- **Do** set labels, numbers, names and evidence-like strings in Geist Mono and everything else in Mona Sans.
- **Do** make the final, locked state the default and add motion only under `.motion`, so reduced motion shows the finished page.
- **Do** use the three ink steps for hierarchy: Ink titles, Ink 2 leads and body, Ink 3 notes.

### Don't:
- **Don't** add a second accent colour, use the family's gold, or fill buttons, cards or sections with amber. The one exception is Buy Me a Coffee's own yellow button in the download chapter, shown unchanged as a third-party mark.
- **Don't** replace real captures with illustrated or invented app interfaces (LAWOSS may mock its alpha; Chevron7 shows itself).
- **Don't** put a card inside a card, or card plain text and buttons that belong on the ground.
- **Don't** use more or fewer than seven chevrons, or light any chevron other than the seventh.
- **Don't** copy LAWOSS wholesale: the chevrons, the amber and the real captures must carry the page.
- **Don't** use a motion library or heavy script where CSS does the job, or any motion that ignores reduced motion.
