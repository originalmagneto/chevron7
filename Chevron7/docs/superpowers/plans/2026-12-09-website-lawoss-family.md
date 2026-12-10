# Website as a LAWOSS sister product Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rebuild chevron7.slovensko.app in the LAWOSS family shell (type, neutrals, cards, buttons, header, footer, section grammar) while keeping Chevron7's chevrons, amber light and real captures.

**Architecture:** Same Astro 7 static site, SK at `/`, EN at `/en/`, one `Home.astro` composing section components, all copy in `src/i18n/{sk,en}.ts` typed by `types.ts`. Tokens and primitives live in `src/styles/global.css`; each section is one component. A Node check script guards copy rules, SK/EN parity and media references; visual checks run in the built-in browser.

**Tech Stack:** Astro 7, plain CSS (scroll-driven animations, View Transitions), Node 22 for `scripts/check-site.mjs`, `cwebp` for stills, `ffmpeg` for loops.

**Spec:** `Chevron7/docs/superpowers/specs/2026-12-09-website-lawoss-family-design.md` (app repo). Read it before any task.

## Global Constraints

- Website code: repository `originalmagneto/chevron7-website`, checked out at `/Users/Magneto/PROJECTS/Chevron7/website`. Work on branch `redesign/lawoss-family`. Never push to `main` (it deploys production).
- Doc changes (`DESIGN.md`, `PRODUCT.md`): app repo, this worktree's branch `claude/chevron7-lawoss-redesign-1d3580`.
- No em dashes anywhere (copy, comments, docs, commit messages).
- Copy claims only what the shipped build does; no file format names, "MCP", engines, ports, company names (PRODUCT.md Brand Commitments).
- Tokens: ground `#0a0e14`, ground-2 `#0c1118`, surfaces `#10171f` / `#141c26` / `#19222e`, ink `#e9e4da`, ink-2 `#a8b0ba`, ink-3 `#75808c`, lines `rgba(233,228,218,0.08)` / `0.14`, amber `#ffb23e`, amber-hot `#ffd27a`, radii 14 / 22 / 16 (cards) / 12 (buttons), ease `cubic-bezier(0.22,1,0.36,1)`, gutter `clamp(16px,4vw,56px)`, section padding `clamp(96px,12vw,160px)`.
- Type: Mona Sans (text, display), Geist Mono (labels, numbers); h1 `clamp(34px,5vw,58px)` 600 -0.035em; section h2 `clamp(36px,5.2vw,64px)` 600 -0.04em; lead `clamp(17px,1.5vw,19px)` ink-2. Self-hosted woff2, latin + latin-ext.
- No gold (`#c9a24a` family) anywhere. Amber only in small roles plus the seventh chevron and icon light. Primary button is warm white metal.
- Hero offers only "Stiahnuť pre Mac" and "Pozrieť video". GitHub only as a quiet link in the download section.
- Every app picture is a real capture of the latest notarized release, dark, Demo mode, synthetic documents, names blurred, Chevron7 window never resized. Stills ship as 1x and 2x webp with a `.json` provenance sidecar.
- `prefers-reduced-motion`: final visible state is the default; content readable without JS; WCAG 2.2 AA contrast.

## Review Focus

1. Narrow phones (375 px) with long Slovak words ("Zaručená", "kvalifikovaný", "elektronický"): no horizontal scroll, no clipped card text. Expect wrapping, never overflow.
2. No JavaScript: hero floating cards all visible in a fixed stack, hero chips inert, video playable with native controls.
3. Reduced motion: chevron arc shows the locked final state immediately, no sliding cards.
4. Slovak diacritics (ľ ĺ ŕ ť ď ň ô ä) render in Mona Sans and Geist Mono, not a fallback font.
5. EN copy longer than SK in buttons and nav: no wrap inside buttons at 1024 px.

Each item is pinned by a check in Task 1's script (1, 4 via font subset presence) or a browser step in Task 12 (1, 2, 3, 5).

---

### Task 1: Branch and site check script

**Files:**
- Create: `website/scripts/check-site.mjs`
- Modify: `website/package.json` (script `"check": "astro build && node scripts/check-site.mjs"`)

**Interfaces:**
- Produces: `npm run check`, used by every later task as its test. Exits 1 with one line per failure.

- [ ] **Step 1:** `cd website && git switch -c redesign/lawoss-family`
- [ ] **Step 2: Write the checks** in `check-site.mjs`, reading `dist/index.html` and `dist/en/index.html`:
  - `noEmDash`: neither file contains `\u2014` (the em dash character).
  - `noForbiddenTerms`: visible text (tags stripped) contains none of `PAdES`, `XAdES`, `PKCS`, `MCP`, `Slovensko.Digital`, `Apple Inc`, `the Software`, `Chevron Corporation`, `Atkinson`.
  - `sectionParity`: the list of `section[id]` / `[data-section]` values is identical in both files.
  - `mediaExists`: every `src`, `srcset` entry and `poster` under `/media/`, `/shots/`, `/plates/` exists in `public/`.
  - `familyLink`: both files contain an `a[href^="https://lawoss.app"]`.
  - `noGold`: no file in `dist/_astro/*.css` contains `c9a24a` or `201,162,74`.
  - `fonts`: `public/fonts/` holds Mona Sans and Geist Mono woff2 for `latin` and `latin-ext`, and no `atkinson` file.
  - `heroButtons`: inside `#hero` (or `.hero`) exactly two `a`/`button` CTAs, and no `github.com` link.
- [ ] **Step 3:** `npm run check`. Expected: FAIL on `familyLink`, `fonts`, `heroButtons` or others the current site breaks; all other checks pass.
- [ ] **Step 4:** Commit `test(site): add copy, parity and media checks`.

### Task 2: Tokens and fonts

**Files:**
- Modify: `website/src/styles/global.css` (`:root` tokens, `@font-face`, base type)
- Create: `website/public/fonts/mona-sans-{latin,latin-ext}-variable.woff2`, `geist-mono-{latin,latin-ext}-variable.woff2`
- Delete: `website/public/fonts/atkinson-*`; remove `@fontsource/atkinson-hyperlegible-next` from `package.json`
- Modify: `website/src/layouts/Base.astro` (`theme-color` `#0a0e14`, font preload of the two latin-ext files)

**Interfaces:**
- Produces CSS custom properties used by every later task: `--bg`, `--bg-2`, `--surface`, `--surface-2`, `--surface-3`, `--ink`, `--ink-2`, `--ink-3`, `--line`, `--line-2`, `--amber`, `--amber-hot`, `--radius` (14px), `--radius-lg` (22px), `--radius-card` (16px), `--radius-btn` (12px), `--ease`, `--gutter`, `--section`, `--sans`, `--mono`. Old names (`--ink-0`, `--text-*`, `--font`) are removed; later tasks rewrite components that used them.

- [ ] **Step 1:** Fetch Mona Sans and Geist Mono variable fonts from their official OFL releases (github.com/github/mona-sans, github.com/vercel/geist-font), subset with `pyftsubset` to latin and latin-ext, keep the OFL text in `public/fonts/OFL-*.txt`.
- [ ] **Step 2:** Replace tokens and `@font-face` in `global.css` with the Global Constraints values.
- [ ] **Step 3:** `npm run check`. Expected: `fonts` and `noGold` pass.
- [ ] **Step 4:** Commit `feat(style): adopt the LAWOSS family tokens and type`.

### Task 3: Primitives: buttons, cards, window frame, labels

**Files:**
- Modify: `website/src/styles/global.css`

**Interfaces:**
- Produces classes: `.btn` (46px, radius 12, padding 0 22px, 15px/560), `.btn--primary` (warm white metal: vertical gradient from `#fbf8f2` to `#d9d2c4`, inset top highlight, sheen sweep on hover, text `#0a0e14`), `.btn--ghost` (ink on `rgba(233,228,218,.03)`, border `--line-2`, hover border amber at 0.42 alpha), `.btn--sm` (38px); `.fc` floating card (radius 16, gradient `#1b2431` to `#121921`, 1px border `rgba(233,228,218,.16)`, LAWOSS deep shadow, 1px top rim in amber-hot at low alpha); `.window` (real-capture frame: radius 14, rim, shadow); `.num` (Geist Mono 13px amber label, `01`); `.section`, `.section__head` (max 760px).

- [ ] **Step 1:** Add the classes; delete the old `.cta`, `.primary`, `.secondary` rules and update the pointer-lean selector list in `Base.astro` to `.btn`.
- [ ] **Step 2:** Add a temporary `src/pages/_primitives.astro` showing each class; `npx astro dev`, screenshot it in the built-in browser and compare with lawoss.app's buttons and cards side by side. Delete the page before committing.
- [ ] **Step 3:** Commit `feat(style): family buttons, floating cards and window frame`.

### Task 4: Header and footer

**Files:**
- Modify: `website/src/components/Nav.astro`, `Footer.astro`, `src/i18n/types.ts` (`nav`, `footer`), `sk.ts`, `en.ts`

**Interfaces:**
- `nav`: `{ label; home; links: Pair[] /* [label, '#id'] */; download; skip; menu: string; langs: Pair[] }`. Links SK: Funkcie `#funkcie`, Ako to funguje `#video`, Súkromie `#sukromie`, Pre advokátov `#advokati`; EN: Features, How it works, Privacy, For advocates (same ids).
- `footer`: `{ tagline: string; credit: string; copyright; license; licenseHref; other: Pair; github: Pair; contact?: Pair }`. `credit` keeps the existing neutral line about the Autogram origin.

- [ ] **Step 1:** Rebuild Nav in LAWOSS form: logo left, anchors, SK/EN segmented switch, `.btn--sm .btn--primary` "Stiahnuť"; mobile menu as a `<details>` disclosure (works without JS).
- [ ] **Step 2:** Rebuild Footer: tagline, SK/EN, license, GitHub, the credit line.
- [ ] **Step 3:** `npm run check` (parity passes for header/footer ids); browser check at 375 and 1280 px.
- [ ] **Step 4:** Commit `feat(site): family header and footer`.

### Task 5: Hero

**Files:**
- Modify: `website/src/components/Hero.astro`, `types.ts` (`hero`), `sk.ts`, `en.ts`

**Interfaces:**
- `hero`: `{ title: [string,string]; lead: string; download: string; watch: string; caption: string; chips: { label: string; card: 'signatures'|'panel'|'mobile'|'zako' }[]; windowAlt: string; pipsLabel: string; lock: string; demoLabel: string }`.
- Consumes `.btn`, `.fc`, `.window`, `.num` (Task 3). Produces `#hero` with `data-section="hero"`.

- [ ] **Step 1:** Left column: title (keep "Kvalifikovaný podpis." / "Natívne na Macu."), lead, `.btn--primary` download to `#stiahnut`, `.btn--ghost` watch to `#video`, caption (requirements, free).
- [ ] **Step 2:** Right column: `.window` with the main capture, four `.fc` cards holding real crops, chevron arc and icon above. Keep the existing arc markup, timing and reduced-motion handling from the current Hero; restyle only colours. Until Task 10 lands, crops come from existing `public/media/{signatures,portal,settings}.webp` and the `panel`, `mobile`, `zako-review` posters. Each card carries a small "DEMO" label (`demoLabel`).
- [ ] **Step 3:** Chips 1 to 4 bring a card to the front (small island script, `aria-pressed`); without JS all cards show stacked and chips are hidden.
- [ ] **Step 4:** `npm run check` (`heroButtons` passes); browser: 375, 768, 1280 px, JS off, reduced motion.
- [ ] **Step 5:** Commit `feat(site): family hero with real captures and the seven chevrons`.

### Task 6: Video section and features 01 to 06

**Files:**
- Create: `website/src/components/Video.astro`, `Features.astro`
- Delete: `Ways.astro`, `Signing.astro` (content moves into Features)
- Modify: `Home.astro`, `types.ts` (replace `ways`, `signing` with `video`, `features`), `sk.ts`, `en.ts`

**Interfaces:**
- `video`: `{ id: 'video'; title; lead; src: string; poster: string; label: string }` (src `product-sk.mp4` / `product-en.mp4`, muted, `playsinline`, native controls).
- `features`: `{ id: 'funkcie'; title; lead; items: { title; body; media: string; alt: string; kind: 'still'|'loop' }[] }` with exactly six items in the spec's order: Kartou, Mobilom, V Safari na štátnych portáloch, Podpisy vidíte a overíte, Vo Finderi a dávkovo, Zaručená konverzia pre advokátov. Bodies reuse today's tile copy where it still fits.

- [ ] **Step 1:** Build both components; items render `.num` `01` to `06`, title, one-line body, media in a `.window` or `.fc`; loops reuse `MotionLoop.astro`.
- [ ] **Step 2:** `npm run check`; browser at 375 and 1280 px.
- [ ] **Step 3:** Commit `feat(site): video stage and numbered features`.

### Task 7: "Napojené na" and "Vy potvrdíte"

**Files:**
- Create: `website/src/components/Sources.astro`, `Confirm.astro`
- Modify: `Home.astro`, `types.ts`, `sk.ts`, `en.ts`

**Interfaces:**
- `sources`: `{ title: string; items: string[] }`. SK title "Funguje s tým, čo používate"; items: slovensko.sk, nove.slovensko.sk, Obchodný register, Finančná správa, RPVS, EZZK, Občiansky preukaz s čipom, I.CA, Autogram v mobile, Dôveryhodné zoznamy EÚ. Verify each against `CLAUDE.md` before shipping. Plain Geist Mono text, no logos, CSS marquee only under `motion`.
- `confirm`: `{ id: 'potvrdenie'; title; lead; points: Pair[]; panelAlt: string; reviewAlt: string }`. SK title "Vy potvrdíte. Nič sa nepodpíše bez vás."; points: the Safari panel (every request confirmed by card or phone), ZaKo review (AI suggests, the advocate decides).

- [ ] **Step 1:** Build both; Confirm pairs the Safari panel capture and the ZaKo review capture in `.fc` cards.
- [ ] **Step 2:** `npm run check`; browser checks.
- [ ] **Step 3:** Commit `feat(site): sources strip and the confirmation section`.

### Task 8: Privacy and advocates

**Files:**
- Create: `website/src/components/Privacy.astro` (merges `Local.astro` and `Flows.astro`, both deleted)
- Modify: `Zako.astro`, `Home.astro`, `types.ts` (`privacy` replaces `local` and `flows`; `zako.id` becomes `advokati`), `sk.ts`, `en.ts`

**Interfaces:**
- `privacy`: `{ id: 'sukromie'; title; lead; items: Pair[]; paths: { name; steps: [string,string,string][] }[]; ttl: string; track: [string,string,string] }`, copy carried over from `local` and `flows`.

- [ ] **Step 1:** Privacy: three path cards (card, phone, Safari) as `.fc`, the 24-hour relay track kept as the one animated element.
- [ ] **Step 2:** Zako: restyle into the family grammar, keep the on-device AI callout (PRODUCT.md requires it) and the learning tabs.
- [ ] **Step 3:** `npm run check`; browser checks.
- [ ] **Step 4:** Commit `feat(site): privacy and advocates in the family grammar`.

### Task 9: LAWOSS family band and download

**Files:**
- Create: `website/src/components/Family.astro`
- Modify: `Download.astro`, `Home.astro`, `types.ts`, `sk.ts`, `en.ts`

**Interfaces:**
- `family`: `{ title: string; body: string; signing: string; link: Pair }`. SK: title "Z rodiny LAWOSS.", body "Chevron7 patrí do rodiny LAWOSS, otvorených nástrojov od advokátov pre advokátov.", signing "Keď podpisujete v LAWOSS, podpis robí Chevron7. Už v alfe LAWOSS.", link ["Pozrieť LAWOSS", "https://lawoss.app/sk"]. EN: "From the LAWOSS family." / "Chevron7 is part of LAWOSS, open tools made by lawyers for lawyers." / "When you sign in LAWOSS, Chevron7 does the signing. Already in the LAWOSS alpha." / ["See LAWOSS", "https://lawoss.app/en"].
- Download keeps its fields; restyled with `.btn--primary`, requirements list, Homebrew line, quiet GitHub link, Buy Me a Coffee.

- [ ] **Step 1:** Build Family (one band, no team grid) and restyle Download.
- [ ] **Step 2:** `npm run check`. Expected: all checks pass, including `familyLink`.
- [ ] **Step 3:** Commit `feat(site): LAWOSS family band and download`.

### Task 10: New captures and recordings

**Files:**
- Create/replace: `website/public/media/*.webp` (+ `@2x`, + `.json`), loops `*.mp4` (+ poster, + `.json`) as listed in the spec's "Captures and recordings"
- Modify: `sk.ts`, `en.ts` media paths and alt texts

**Interfaces:**
- Sidecar `.json`: `{ "source": "capture", "app": "Chevron7 <version>", "mode": "DEMO", "date": "2026-12-..", "notes": "names blurred" }` (match the existing sidecars' keys if they differ).

- [ ] **Step 1:** Confirm `/Applications/Chevron7.app` is the latest notarized release (`mdls -name kMDItemVersion`, compare with the latest GitHub release); dark appearance; Demo signing provider and Skúšobný režim.
- [ ] **Step 2:** Capture stills with `screencapture -l<windowid>` at the window's current size (never resize it); Safari panel via `scripts/webbridge-probe.sh`; blur names; export 1x/2x webp with `cwebp -q 82`.
- [ ] **Step 3:** Re-record loops whose UI changed since the current files (compare frame by frame with the app); `ffmpeg` to H.264, muted, poster from the last frame.
- [ ] **Step 4:** Swap placeholders in Hero, Features, Confirm; `npm run check` (`mediaExists` passes).
- [ ] **Step 5:** Commit `feat(media): captures from the current release`.

### Task 11: DESIGN.md and PRODUCT.md

**Files (app repo worktree):**
- Modify: `DESIGN.md`, `PRODUCT.md`; mirror nothing into CLAUDE.md beyond what already holds (its website bullet stays true), and keep AGENTS.md identical to CLAUDE.md if touched.

- [ ] **Step 1:** Rewrite `DESIGN.md` from the shipped site: frontmatter tokens from Task 2/3, the amber rule (one light, small roles, warm white primary), the card rule replacing "no cards", the media rule, motion rule.
- [ ] **Step 2:** `PRODUCT.md`: replace the 2026-09-22 standing preference with "a sister product of LAWOSS, executed at the same craft level" (owner's decision of 2026-12-09), adjust the owner-named failures line, add the family positioning and the LAWOSS signing line; update the shipped version line.
- [ ] **Step 3:** `grep -c $'\u2014' DESIGN.md PRODUCT.md` returns 0; commit `docs(website): describe the LAWOSS family system [skip release]`.

### Task 12: Review gate and pull requests

- [ ] **Step 1:** `npm run check` passes. `npx astro preview`; in the built-in browser screenshot SK and EN at 375, 768, 1280, 1680 px, with JS off and with reduced motion (Review Focus 1 to 5).
- [ ] **Step 2:** Run the `impeccable:impeccable-finish-reviewer` agent against the spec; fix material findings.
- [ ] **Step 3:** Send the owner the screenshots; wait for approval. No merge before it.
- [ ] **Step 4:** Push `redesign/lawoss-family`, open the PR on `originalmagneto/chevron7-website`; push the app branch and open its PR for the docs.
