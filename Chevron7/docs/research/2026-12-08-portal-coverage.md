# Slovak portal coverage for the Chevron7 Safari extension (2026-12-08)

Research only. No code changed, nothing committed, nothing submitted or logged in anywhere.

## Method and limits

- Current host list: `Chevron7/WebExtension/dist/manifest.json` (`content_scripts.matches`, `web_accessible_resources.matches`). Reviewed signer scripts: `Chevron7/scripts/portal-checksums.txt`.
- Upstream seed: `slovensko-digital/autogram-extension` (`autogram-extension/src/supported-sites.ts`, `tests/fixtures/portals/checksums.txt`), read via `gh api` on branch `master`.
- Public pages only, plain GET with curl (no login, no forms, no credentials). Homepages and a few public sub-pages were grepped for: `static/zep`, `dbridge`, `DBridge`, `dSigXades`, `DSigner`, `DSignerMulti`, `DitecSign`, `ditec.`, `jnlp`, `37200`, `dlauncher`, `D.Launcher`, `Autogram`.
- A homepage without hits is weak evidence: signing code usually sits on a deeper form page behind a login. So "no hit" means "not seen on the public page", not "does not sign".
- Web search (standard mode) for the remaining portals returned mostly slovensko.sk integrator documents and Czech sources. Several hosts did not resolve or refused connection from the research machine (see "Needs a live check").
- Labels: **seen** = read in a fetched page or upstream file. **inferred** = deduced from documentation or a neighbouring portal, not seen on the portal itself.

## Evidence that matters for coverage

1. **D.Bridge JS is served from slovensko.sk.** The slovensko.sk integrator page (`/sk/institucie-formulare-a-ziado/aktualizacia-kniznic-d-bridge`, seen) says D.Bridge JS v1.5 is deployed at `https://www.slovensko.sk/static/zep/dbridge_js/v1.0/` (`config.js`, `dCommon.min.js`, `dSigXades.min.js`, `dSigXadesBp.min.js`, `dSigXadesExtender.min.js`, `dViewer.min.js`) and that "specialized portals" call the KEP components through it (seen). Every portal that loads these files from its own page must also be a matched page host. A portal on a host outside the manifest is therefore a gap even though the library itself is on slovensko.sk.
2. **Upstream has one host Chevron7 lacks**: `https://www.esluzbykosice.sk/*` (upstream `INTERVAL_INJECTION`, `REPLACE_ORIGINAL`, seen in `supported-sites.ts`). Chevron7 covers only `https://eform.esluzbykosice.sk/*`.
3. **Chevron7 covers more than upstream by wildcard**: `*.slovensko.sk` (which includes `nove`, `schranka3`, `prihlasenie`, `message-constructor-web`) and `*.financnasprava.sk` (which includes `cep` and `www.cep`). The upstream entries for these are therefore covered.
4. **Cadastre filings go through slovensko.sk** (inferred from the slovensko.sk page "elektronické podanie na katastri", seen in search snippets): an electronic proposal for registration can be sent through slovensko.sk via the ÚGKK general agenda. The ESKN portal's own filing route was described as unavailable on that page. So ESKN signing is probably covered by `*.slovensko.sk` if used through slovensko.sk; a direct ESKN signer on its own host is not confirmed.
5. **Public-sector signing rule**: slovensko.sk lists the client chain as D.Signer/D.Suite (Windows), D.Launcher 2 plus D.Bridge 2 browser extension (macOS, Linux), and Java variants (seen, slovensko.sk "Na stiahnutie" and notices). The Chevron7 Safari extension replaces only the page-side `window.ditec` piece, so every portal the advocate uses must load the signer through a matched host.

## Coverage table

Status key: **covered** = a host the signer runs on matches the manifest. **gap** = not matched. **unverified** = no public signing evidence, host unreachable, or behind a login.

| Portal (host) | Signer integration | Evidence | Covered now | Login behind signing | Priority for an advocate | Why |
|---|---|---|---|---|---|---|
| www.slovensko.sk, nove.slovensko.sk, prihlasenie.slovensko.sk, message-constructor-web.slovensko.sk, schranka.slovensko.sk, schranka3.slovensko.sk | D.Bridge JS v1.5 from `www.slovensko.sk/static/zep/dbridge_js/v1.0`, D.Signer via DSignerMulti | seen (`portal-checksums.txt`, slovensko.sk notice) | covered (`*.slovensko.sk`) | yes for the signing forms | high (already done) | Central portal, eDesk, ÚPVS mail; listed for regression only |
| schranka.upvsfixnew.gov.sk | Same ÚPVS D.Signer chain on the FIX test environment | seen (upstream list, slovensko.sk notice mentions `portal.upvsfixnew.gov.sk` as the FIX test host of D.Bridge) | covered (`schranka.upvsfixnew.gov.sk`) | yes | low | Test environment only |
| portal.upvsfixnew.gov.sk | D.Bridge JS test deployment named in the slovensko.sk notice of 2022 | seen (slovensko.sk notice text) | **gap** | probably no | low | Test host of the state portal, relevant only when the Chevron7 team tests a state-portal change |
| pfseform.financnasprava.sk, *.financnasprava.sk, cep.financnasprava.sk | D.Signer (PFS forms), CEP | seen upstream list | covered (`pfseform`, `*.financnasprava.sk`) | yes | high (already done) | Tax filings for clients |
| eformulare.socpoist.sk | D.Signer forms | seen upstream list | covered | yes | medium (already done) | Social insurance forms |
| esluzby.socpoist.sk | Portal of the social insurance agency; no signer keyword on the public page | seen (homepage has no signer keyword) | **gap** only if it signs (unverified) | yes | low | Probably log-in only; signing unconfirmed |
| eform.esluzbykosice.sk | Košice eForms | seen upstream list | covered | yes | medium (already done) | Košice filings |
| www.esluzbykosice.sk | Košice portal; upstream injects `window.ditec` here with interval injection (`INTERVAL_INJECTION`, `REPLACE_ORIGINAL`) | seen (upstream `supported-sites.ts`); public homepage has no signer keyword (inferred that the signer sits on a form) | **gap** | yes (forms) | medium | Upstream already supports it; Košice users are real, advocates in Košice file there |
| www.zverejnenie.esluzbykosice.sk | Publication register of Košice; redirects to a document page | seen (redirect, no signer keyword) | gap, signing unknown | unknown | low | Publication, not signing (inferred) |
| sluzby.orsr.sk | ORSR filings with D.Signer | seen upstream list | covered | partly | high (already done) | Company register filings; the advocate's daily work |
| obcan.justice.sk | eŽaloby, D.Signer-style layout (`ditec.js` dSigner layout, see checksums) | seen (`portal-checksums.txt`, memory note) | covered | yes | high (already done) | Court filings |
| replik.justice.sk (`ru-verejnost-web`, the public insolvency register front end) | Public register; no signer keyword on the public page | seen (homepage 200, no signer keyword). Insolvency filings must be electronic for advocates and insolvency administrators (e-justice, seen in search snippet; which host carries the filing is inferred) | **gap** (host not in manifest) | the filing side is login-gated (inferred) | high (if filings are signed there) | Insolvency filings by advocates; the signing side is unconfirmed, so this needs the live check first |
| iam.justice.sk | Keycloak login for justice portals | seen (redirect link on replik page) | n/a (login only) | n/a | low | Login only, no signing |
| konto.bratislava.sk, city-account-next (dev and staging) | Bratislava city account, signing via D.Bridge | seen upstream list; homepage mentions KEP (seen) | covered | yes | medium (already done) | City filings in Bratislava |
| rpvs.gov.sk | eSluzby with D.Bridge 1 and DitecSign | seen (`portal-checksums.txt`, v1.23.5) | covered | yes | high (already done) | Register of public partners, advocates file for clients |
| eforms.uvo.gov.sk (ÚVO eForms, procurement notices) | Login through `iam.uvo.gov.sk` (Keycloak); signing unknown | seen (redirect to IAM) | **gap** if it signs | yes (IAM login required before the page is visible) | medium | Public procurement notices and tender documents; signing on this host is unconfirmed |
| www.uvo.gov.sk | Public information site; links to eForms and an external ÚVO portal | seen (homepage, no signer keyword) | n/a | no | low | Information page |
| josephine.proebiz.com (JOSEPHINE e-procurement) | Support page says the signature component must be tested; the signer is not named publicly | seen (homepage 200, no signer keyword, search snippet) | **gap** (not confirmed) | yes | low | Procurement for suppliers, rarely an advocate task; signing method unknown |
| ÚVO / EKS (eks.uvo.gov.sk) | Not reachable from the research machine | curl 000, no DNS answer (seen) | unverified | unknown | low | Live check needed |
| katasterportal.sk (ESKN) | Cadastre e-services; filing routed via slovensko.sk (inferred from slovensko.sk page) | DNS resolves, curl gave 000 (seen) | unverified (inferred covered when used through slovensko.sk) | yes | high | Real-estate filings are a core advocate task; a direct ESKN signer would be a gap |
| skgeodesy.sk | Office site, redirect | seen (302) | n/a | no | low | Information |
| eskn.skgeodesy.sk / ekatasterportal.sk | Not reachable | curl 000 (seen) | unverified | unknown | medium | Possibly the direct cadastre e-service; live check |
| www.upv.sk, www.indprop.gov.sk (ÚPV SR) | Public site; no signer keyword on the homepage; `upv.gov.sk` not reachable | seen (indprop.gov.sk 200, upv.gov.sk 000) | unverified | likely login | low | Patent and trademark filings, not an everyday advocate task |
| www.notar.sk (Notárska komora) | Public site; no signer keyword | seen (homepage) | unverified | likely login | low | Notary filings are mostly not the advocate's route |
| www.sak.sk (Slovak Bar Association) | Public site returned HTTP 429 (rate limited) | seen (429) | unverified | unknown | medium | No portal signing found; an SAK-DTCA contract for electronic communication exists (secondary source, search snippet) |
| pes.minv.sk (MV SR portal) | Public page mentions "podpis" but no signer keyword | seen | unverified | likely login | low | Police and ministry services; signing unconfirmed |
| eks.sk | Public page mentions "podpis"; purpose not confirmed | seen | unverified | unknown | low | Identify the operator before a live check |
| epobocka.com/ipep-web (VšZP ePobočka) | Public login page, no signer keyword | seen | unverified | yes | low | Health insurer; signing not seen |
| poskytovatelia.dovera.sk, Dôvera ePobočka | Public pages; a KEP word appears only in general text | seen | unverified | yes | low | Health insurer; signing not seen |
| prihlaska.vszp.sk | Public enrolment page, no signer keyword | seen | unverified | yes | low | Enrolment |
| minv.sk, colnasprava.sk, socpoist.sk, justice.gov.sk, slovensko.sk electronic mailbox page | Information pages, link to slovensko.sk | seen | covered where it links to slovensko.sk | n/a | n/a | Information |
| www.kosice.sk, www.bratislava.sk | Municipal information sites | seen (no signer keyword) | n/a | n/a | low | Information |
| upv / ISU (isu.justice.sk), rpo.statistics.sk, edesk.sk, ekatasterportal.sk | Not resolved or no answer from the research machine | curl 000 or no DNS (seen) | unverified | unknown | varies | Live check needed |

Note on Štatistický úrad and ŠÚ RPO: the statistics.sk home redirects (302), and rpo.statistics.sk did not answer (000). No signing evidence.

## Recommended additions

Confirmed by the upstream list (seen), low risk:

```
https://www.esluzbykosice.sk/*
```

Probable, needs a live check before adding (the signing page must be found first; do not add by guess):

```
https://replik.justice.sk/*
https://eforms.uvo.gov.sk/*
https://portal.upvsfixnew.gov.sk/*
https://esluzby.socpoist.sk/*
```

The last host needs a check before it is added; add `https://www.zverejnenie.esluzbykosice.sk/*` only if a signing form is found there.

Not to add (no signing evidence, or login-only information pages): `iam.justice.sk`, `iam.uvo.gov.sk`, `www.uvo.gov.sk`, `www.notar.sk`, `www.indprop.gov.sk`, `poskytovatelia.dovera.sk`, `epobocka.com`, `prihlaska.vszp.sk`.

Reviewed-script checksums: no new signer scripts were downloaded in this session, so `scripts/portal-checksums.txt` is unchanged. The new hosts above would each need their signer script fetched and reviewed before a checksum line is added.

## Needs a live check

These need a logged-in test, or a host that the research machine could not reach:

1. **katasterportal.sk and ESKN** (`katasterportal.sk` resolves but curl returned 000; `eskn.skgeodesy.sk`, `ekatasterportal.sk` likewise). Check whether a Chevron7 signature works on an ESKN filing page and what host carries the signer. Highest-value item here.
2. **replik.justice.sk insolvency filing** (`ru-verejnost-web`). Find the filing page that signs (behind login) and record the signer script host. The public register page itself shows nothing.
3. **eforms.uvo.gov.sk** (behind IAM login). Check whether a procurement document is signed with D.Signer and from which host.
4. **www.esluzbykosice.sk** form pages. Confirm the signing form and that `window.ditec` is needed there, then add the host and review the signer script.
5. **isu.justice.sk** (DNS did not answer), **eks.uvo.gov.sk** (no DNS answer), **upv.gov.sk** (no DNS answer), **rpo.statistics.sk** and **edesk.sk** (no answer). Re-check from a machine with normal DNS.
6. **www.sak.sk** (HTTP 429 on the first try). Retry later; the Bar's own signing routes are not known.
7. **josephine.proebiz.com**, **pes.minv.sk**, **eks.sk**, **esluzby.socpoist.sk**: identify whether a signing form exists and which signer it loads.

## Priority summary for the owner

- **High gap, unconfirmed**: replik.justice.sk insolvency filings, and ESKN if it signs on its own host. Both are core advocate tasks and need a live check first.
- **Medium, confirmed by upstream**: www.esluzbykosice.sk (upstream supports it with interval injection; Chevron7 does not match the host).
- **Low, test only**: portal.upvsfixnew.gov.sk (the FIX test host of the state portal).
- Everything else in the table is either covered already, login-only information, or has no public signing evidence.

## Follow-up (2026-12-08)

`https://www.esluzbykosice.sk/*` was added after a look at a public e-form page (`/info/e-form/229`): D.Bridge 1 and the portal's `ui.Signer` widget share one inline script, so the frozen `ditec.utils` had stopped the widget too. `ditec.js` now lets `ditec.utils` take D.Bridge's new members on that host only, and `scripts/portal-contract.mjs` replays the inline script.

`konto.bratislava.sk` was checked the same day against its open source (`bratislava/konto.bratislava.sk`, `next/src/components/forms/signer`): it loads `config.js`, `dCommon.min.js` and `dSigXadesBp.min.js` from slovensko.sk as three separate scripts and continues on each one's load event, so D.Bridge stopping at the frozen `ditec.utils` does not take any city code with it. `detectSupportedPlatforms`, `deploy`, `addXmlObject`, `sign` and the ASiC getter all reach Chevron7; `portal-contract.mjs` now replays this with the real D.Bridge files. Risk to watch: the city sends `script-src 'self' 'nonce-...' 'strict-dynamic'` only as `Content-Security-Policy-Report-Only` today (`next/src/proxy.ts`). If it moves to the enforced header, Safari may refuse the `<script src>` the content script injects for `ditec.js`; the fix would be a main-world content script instead of an injected element. Done ahead of time on 2026-12-08: the manifest runs `ditec.js` and `inject.js` with `world: "MAIN"`, and the `<script src>` stays only as a fallback for a Safari that ignores the key. Preventive and unverified: the home page sent neither CSP header that day, so there was no violation to compare against. Upstream autogram-extension (commit 61f4526) still injects a `<script src>` from its content loader and ships an MV2 build for Safari.
