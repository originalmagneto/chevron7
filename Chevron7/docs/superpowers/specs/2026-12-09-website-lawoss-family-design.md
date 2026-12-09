# Website: Chevron7 as a sister product of LAWOSS

Date: 2026-12-09. Status: final draft for the owner's approval.

## Intent

The owner wants chevron7.slovensko.app to read as part of one product family with LAWOSS (https://lawoss.app), the open-source app for advocates and in-house lawyers that will integrate Chevron7 over MCP. A visitor who knows one site should recognise the other at a glance: same type, same ground, same section grammar, same buttons and cards. Chevron7 must still be unmistakably Chevron7: the seven chevrons, the moment the seventh locks, the amber light and real captures of the shipped app.

Why now: LAWOSS has launched its alpha site with a finished visual system; Chevron7's site (Astro, shipped in the autumn) predates it and follows its own system (`DESIGN.md`), which forbids cards and uses the Apple system font.

## Goals

- Shared family shell: LAWOSS typography, neutrals, radii, buttons, floating cards, header, footer and section grammar.
- Chevron7 identity kept: chevron mark and load animation, amber as the only warm light, real app captures and recordings.
- A clear family link both ways in spirit: the Chevron7 site names LAWOSS as its family and links to it.
- New captures and recordings that fit the new layout, made under the existing capture rules.
- `DESIGN.md` rewritten to describe the new system, so it stays the source of truth.

## Non-goals

- No Czech version (Chevron7 has no Czech product yet; SK and EN only).
- No change to the macOS app's UI.
- No new pages (docs, changelog, alpha signup); the site stays one home page per language.
- No changes to the LAWOSS site.

## Anti-goals (a failure even if it works)

- Looks like the LAWOSS template with the logo swapped: the chevrons and amber must carry the page.
- Illustrated or faked interface: every picture of the app is a real capture of the shipped build (Demo mode, synthetic documents). LAWOSS uses illustrative mockups because it is in alpha; Chevron7 is shipped and shows itself.
- Any claim not true of the shipped build (`PRODUCT.md`, `CLAUDE.md`).
- Heavy JavaScript or a motion library where CSS does the job; motion that ignores reduced motion.
- Gold and amber fighting on one screen.

## Constraints

- Code lives in the private repository `originalmagneto/chevron7-website` (checked out at `website/` beside the app repo). Work on a branch there and open a pull request; `main` deploys to Cloudflare on push.
- All copy in `src/i18n/{sk,en}.ts`; `types.ts` changes with the section model.
- Capture rules (owner's memory): dark appearance only, names blurred, never resize the Chevron7 window (1.4.3 crashed on resize loops), Demo mode, synthetic sample documents, website portal panel captured through the probe.
- Fonts self-hosted (Mona Sans and Geist Mono are SIL OFL; ship woff2 subsets with Latin Extended for Slovak diacritics). Remove `@fontsource/atkinson-hyperlegible-next` if no longer used.
- No em dashes in any text (owner's hard rule).
- `prefers-reduced-motion`: the final, fully visible state is the default; all motion is additive.

## Approaches considered

1. **Sister product (chosen by the owner).** Take the whole LAWOSS shell and section grammar; keep Chevron7's mark, animation, amber and real captures. Costs a rewrite of most components, `DESIGN.md` and new captures. Reads as one family.
2. **Fonts and colours only.** Keep the current layout, swap type, accent and buttons, add a family link. Cheap and needs no new captures, but the two sites still differ in structure, so they do not read as one family.
3. **One template, different logo.** Dropped: Chevron7 loses its design language, which the owner wants to keep.

## Design

### Tokens (shared with LAWOSS)

Taken from LAWOSS's stylesheet as of 2026-12-09:

- Ground `#0a0e14`, ground 2 `#0c1118`; surfaces `#10171f`, `#141c26`, `#19222e`.
- Ink `#e9e4da` (warm white), ink 2 `#a8b0ba`, ink 3 `#75808c`; lines `rgba(233,228,218,0.08)` and `0.14`.
- Fonts: Mona Sans (text and display), Geist Mono (labels, numbers, file names, evidence numbers).
- Radii: 14 px, 22 px large, 16 px floating cards, 12 px buttons.
- Ease `cubic-bezier(0.22,1,0.36,1)`; gutter `clamp(16px,4vw,56px)`; section padding `clamp(96px,12vw,160px)`.
- Type scale as LAWOSS: h1 `clamp(34px,5vw,58px)` 600, -0.035em; section h2 `clamp(36px,5.2vw,64px)` 600, -0.04em; lead `clamp(17px,1.5vw,19px)` ink 2.

### Chevron7's own layer

- **Accent: Chevron7 amber, not LAWOSS gold, and still one light.** Amber `#ffb23e` and amber-hot `#ffd27a` take gold's place in small roles (focus ring, numbered labels 01 to 06, card rim highlight, selection). The primary button copies LAWOSS's metal button construction (vertical gradient, inset highlights, sheen on hover) in warm white (ink), not amber, so the seventh chevron and the icon stay the only lit point in the hero (builder's call, see Calls made). Gold does not appear on the Chevron7 site.
- **Mark and motion:** the seven-chevron arc and the lock animation stay as today (Hero), restyled only where the new ground needs it. The seventh chevron and the icon's light remain the one lit point in the hero.
- **Pictures:** real captures only, presented in LAWOSS-style frames: the main window with the LAWOSS window treatment (rim, deep shadow), and floating cards (`.fc` construction) that hold real crops of the app instead of illustrative HTML.

### Page structure (SK and EN alike)

1. **Header** in LAWOSS form: Chevron7 logo, anchors (Funkcie, Ako to funguje, Súkromie, Pre advokátov), SK/EN switch, CTA "Stiahnuť". Mobile menu as LAWOSS.
2. **Hero**: left the headline (keep "Kvalifikovaný podpis. Natívne na Macu."), lead, primary "Stiahnuť pre Mac", secondary "Pozrieť video" (scrolls to the video section; PRODUCT.md: the hero offers only the download and the video), caption line (requirements, free). No source code link in the hero. Right a layered composition: the main signing window (real capture) with three or four floating cards (signature tree popover, Safari panel, phone QR sheet, ZaKo finding), and the chevron arc and icon above. LAWOSS's numbered hero chips (1. ... 5.) switch which floating card is in front; without JS all cards are visible in a fixed stack.
3. **Video**: the existing 50-second product recording (re-recorded if the UI changed) in a LAWOSS video stage, muted by default.
4. **Funkcie 01 to 06**, LAWOSS numbered grid, each with a real crop or short loop:
   01 Kartou (eID, I.CA, SAK, Disig; missing driver hint), 02 Mobilom (Autogram v mobile, eIDENTITA), 03 V Safari na štátnych portáloch, 04 Podpisy vidíte a overíte, 05 Vo Finderi a dávkovo, 06 Zaručená konverzia pre advokátov.
5. **Napojené na** strip: plain text names in Geist Mono, no logos (PRODUCT.md: no partner logos, nothing implying an official state product), services the shipped build really works with, e.g. slovensko.sk, nove.slovensko.sk, Obchodný register, Finančná správa, RPVS, EZZK, eID, I.CA, EU dôveryhodné zoznamy, Autogram v mobile. Each item checked against `CLAUDE.md` before shipping.
6. **"Vy potvrdíte."** Chevron7's counterpart of LAWOSS's human-in-the-loop section: the floating confirmation panel from Safari (nothing signs without confirmation by card or phone) and ZaKo's mandatory review of AI suggestions.
7. **Súkromie**: "Dokumenty ostávajú na vašom Macu." merges today's Local and Flows (three signing paths; only the phone path crosses a server, encrypted, gone within 24 hours), in LAWOSS cards.
8. **Pre advokátov**: today's ZaKo section (detection, learning, EZZK) restyled.
9. **Rodina LAWOSS**: a short band naming LAWOSS as the family and linking to lawoss.app. Copy (owner's decision of 2026-12-09): the family line plus a line that signing from LAWOSS goes through Chevron7. The owner confirmed on 2026-12-09 that the LAWOSS alpha already signs through Chevron7 and that the stable LAWOSS release will keep it, so the line ships switched on and names the alpha today (wording such as "už v alfe LAWOSS"); drop the word "alfa" once LAWOSS ships its stable version. No team grid, no company names, no "MCP" and no promise of an integration LAWOSS has not shipped. The GitHub link stays a quiet link in the download section.
10. **Stiahnuť**: download, Homebrew line, requirements, support link (Buy Me a Coffee stays).
11. **Footer** in LAWOSS form: tagline, SK/EN, GitHub, contact.

### Captures and recordings

New stills (dark, Demo mode, synthetic documents, names blurred, window never resized; 1x and 2x webp with a `.json` provenance sidecar as today):

- Hero main window: signing prepare view with a document and the inspector.
- Crops for floating cards and features: signature banner popover, Safari signing panel (via the probe), phone QR sheet, ZaKo review with findings, register, Settings EZZK pane, Finder Quick Action.

Source build: the latest notarized release installed in /Applications on the capture Mac, never a local development build (it may show unreleased UI). DEMO signatures labeled as such wherever they appear.

Recordings: reuse current loops (`loop-local`, `loop-zako`, `panel`, `mobile`, `stamp`, `zako-review`) where the app UI still matches the shipped build; re-record the rest. No generated video of the interface (Higgsfield stays for non-interface footage only, if at all).

### Documentation

- `DESIGN.md` rewritten for the new system (tokens, amber rule, card rule replacing "no cards", media rule unchanged in spirit).
- `PRODUCT.md`: the standing preference of 2026-09-22 (Apple-style, not a generic SaaS page) is replaced by "a sister product of LAWOSS, executed at the same craft level" (owner's decision of 2026-12-09); the hero and owner-named failure lines are adjusted to match, and a line on the family positioning is added.
- The website README points to the new `DESIGN.md` as today.

### Shipping

- One pull request on `originalmagneto/chevron7-website` plus one on the app repo for `DESIGN.md` and `PRODUCT.md`.
- No merge (which deploys to production) before the owner has seen the built site in a local preview with SK and EN, desktop and mobile, and reduced motion.
- LAWOSS shell rebuilt from the live site's markup and CSS and copied once; no shared package between the two repositories. Small drift later is accepted.

## Calls made (not discussed with the owner)

- Primary button in warm white metal, not amber, to keep one light.
- Hero keeps download and video only; "Pozrieť funkcie" lives in the header anchors.
- "Napojené na" as plain text, no logos.
- Captures from the latest notarized release.
- Shell copied once from the live LAWOSS site, not shared as a package.
- Local preview before merge, despite the standing ship-without-asking preference, because this is a full redesign.

## Left to the builder

- Exact crops and which floating cards go in the hero.
- Component split in Astro (reuse `Gallery`, `MotionLoop` where they fit).
- Copy edits within the claims of the shipped build; headline kept unless the owner says otherwise.
- Breakpoints and the mobile composition of the hero.
