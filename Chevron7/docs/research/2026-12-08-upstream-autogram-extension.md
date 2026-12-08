# slovensko-digital/autogram-extension: findings for Chevron7 comparison

Upstream commit read: `61f4526fdb2ad0b56368ef429199fd144d8bd91c` (2026-11-19, "ci: release autogram-sdk with release-please...", shallow clone, depth 200, master). Extension version 4.1.0 (CHANGELOG, 2026-11-06). Read from a shallow clone; nothing from it was executed. All paths below are relative to `autogram-extension/` in that repo unless stated.

## 1. Hosts upstream covers

Single source of truth: `src/supported-sites.ts` (the manifest generator `manifest/manifest.ts` reads `enabledUrls` from it for `content_scripts.matches`, `web_accessible_resources.matches` (mv3) and `permissions` + `web_accessible_resources` (mv2)). There is no separate options-page allow-list; README "Podporované weby" (README.md:15-19) is stale (lists only slovensko.sk, financnasprava.sk, pfseform, eform.esluzbykosice.sk).

| Host pattern (all `https://…/*`) | Where declared | Injection strategy | Conflict resolution | Special handling |
|---|---|---|---|---|
| www.slovensko.sk | supported-sites.ts `basicUrls` (l.~125) | on-document-load | replace-original | none in JS; mobile CSS fix (`static/upvs-fix-sksk.css`, content script on `*://*.slovensko.sk/*`, `*://slovensko.sk/*`, all_frames, document_start); `workdeskIframe` handling in content.ts |
| nove.slovensko.sk | basicUrls | on-document-load | replace-original | none (composer is a different host, below) |
| prihlasenie.slovensko.sk | basicUrls | on-document-load | replace-original | `upvs-fixes.ts:12` mobile-only login-page enhancement (last-used login card, info box), not signing related |
| schranka.slovensko.sk | basicUrls | on-document-load | replace-original | mobile CSS (`upvs-fix-schranka-sksk.css`, the manifest pattern is `*://*.schranka.slovensko.sk/*`, odd) and mobile JS fixes (hamburger menu, empty attachment cells; `upvs-fixes.ts:19-30`) |
| schranka.upvsfixnew.gov.sk | basicUrls | on-document-load | replace-original | none |
| schranka3.slovensko.sk | basicUrls | on-document-load | replace-original | none |
| pfseform.financnasprava.sk | basicUrls | on-document-load | replace-original | `_ready = true` on adapters (see section 5) |
| www.financnasprava.sk | basicUrls | on-document-load | replace-original | same |
| cep.financnasprava.sk | basicUrls | on-document-load | replace-original | same |
| www.cep.financnasprava.sk | basicUrls | on-document-load | replace-original | same (issue #77) |
| eformulare.socpoist.sk | basicUrls | on-document-load | replace-original | none |
| eform.esluzbykosice.sk | basicUrls | on-document-load | replace-original | none |
| sluzby.orsr.sk | basicUrls | on-document-load | replace-original | none (issues #93 / #113 history) |
| obcan.justice.sk | supported-sites.ts ~l.158 | **direct** (as early as possible) | **immutable-proxy** (`wrapWithProxy(ditecX)`, all `set` ignored) | portal inlines D.Bridge in `<body>` and runs it there, so the replacement must exist before; issue #101 |
| www.esluzbykosice.sk | supported-sites.ts ~l.165 (commit 3dbd35c, "feat: support kosice", 2026-10-07) | **interval** (poll `ditec.dSigXadesBpJs` every 300 ms, 30 s / 60 s timeouts, then inject) | replace-original | `ditec.utils.generateGuid` added (widget builds `signature_`+guid); `XadesBpXmlStrategy.identifier` falls back to `objectFormatIdentifier` when `xdcIdentifier`/`xdcVersion` are empty (`filetype-strategy/xml-bp-strategy.ts:36-52`) |
| message-constructor-web.slovensko.sk | supported-sites.ts ~l.175 | on-document-load | replace-original | feature `fixPickerNoveSlovenskoSk` (see section 6); NOTE upstream matches the composer host, not `nove.slovensko.sk` for this feature |
| city-account-next.dev.bratislava.sk, city-account-next.staging.bratislava.sk, konto.bratislava.sk | supported-sites.ts ~l.190 | **interval** | replace-original | issue #145 (invisible DIV over modal, closed); SDK fix #164 "prevent host page's modal from making autogram-root inert" |
| Debug only (stripped in prod builds): localhost:3000, localhost:49675, localhost, 127.0.0.1, 127.0.0.1:49675 (http) | supported-sites.ts `debugUrls`, gated by `__IS_PRODUCTION__` / `AE_INCLUDE_DEBUG_URLS` | on-document-load | replace-original | |

Site matching is by glob (`*` -> `.*`) on full `location.href`; unmatched URL throws "Site … is not supported".

Manifests (generated, `manifest/manifest.ts`):
- MV3 (Chrome/Edge): `permissions: [storage, alarms]` only, no host_permissions. `content_scripts`: (a) `matches: enabledUrls, js: entries.content, all_frames: true, run_at: document_start`; (b) CSS for `*://*.slovensko.sk/*` and `*://slovensko.sk/*`; (c) CSS for `*://*.schranka.slovensko.sk/*`. `web_accessible_resources`: all built bundles (+`.map`) and `static/logo-64.png`, `matches: enabledUrls`. Background `service_worker` type module.
- MV2 (Firefox AND Safari: `scripts/release-safari.sh:53-55` requires an mv2 build, DEVELOPERS.md: "mv3 background.service_worker does not work in Safari"): `permissions: [storage, alarms, ...enabledUrls]`, `page_action` with `show_matches`, `background.scripts` persistent false, content script `matches: enabledUrls` with **no** `run_at`/`all_frames` (so document_idle, top frame only; the same two CSS content scripts do have document_start + all_frames), `web_accessible_resources` flat list including the URL patterns.
- No `world: "MAIN"`, no `scripting` permission, no `registerContentScripts`.

## 2. Hosts they cover that we do not

- `www.slovensko.sk` is covered by our `*.slovensko.sk`; for the rest of this list compare literally:
- `message-constructor-web.slovensko.sk`: covered by our `*.slovensko.sk`, but only if our matcher also fires in the composer; upstream treats it as its own entry with the picker fix.
- `www.cep.financnasprava.sk`, `cep.financnasprava.sk`: covered by `*.financnasprava.sk`.
- `city-account-next.dev.bratislava.sk`, `city-account-next.staging.bratislava.sk`: we list "konto.bratislava.sk (+ dev/staging)"; same.
- `schranka3.slovensko.sk`, `schranka.upvsfixnew.gov.sk`: same as ours.
- Net result: **no upstream host is missing from our list**. Open requests upstream (not implemented there either): `esluzby.socpoist.sk/moj-portal` (#272, new Socialna poistovna portal uses D.Bridge 2 / "D.Launcher 2 web extension not found", DB206, `dLauncher2` platform), `jiscd.sk` (#98, D.Launcher 1), `mef.statistics.sk` (#95, D.Launcher 1 over websocket), `portal.minv.sk` (#66, XZEP, on hold), `www.cep.financnasprava.sk` VAT refund (#193, different signing path), Urad prace (#100, older D.Bridge).

## 3. Hosts we cover that they do not

- `rpvs.gov.sk` (we have it, they do not).
- `pfseform`/`eformulare.socpoist.sk`/`sluzby.orsr.sk`/`obcan.justice.sk`/`www.esluzbykosice.sk`: they have them.
- Our wildcard `*.slovensko.sk` is broader (they enumerate www, nove, prihlasenie, schranka, schranka3, message-constructor-web). They have no `*.financnasprava.sk` wildcard (only www, pfseform, cep, www.cep).
- `esluzby.socpoist.sk` (new portal): neither has it. Worth a look on our side (issue #272 suggests the old D.Signer path, D.Bridge 2 / dLauncher2, so replacing `window.ditec` may not be enough; they only hypothesise).

## 4. Injection and CSP approach

- Flow: content script (isolated world) -> creates `<script src=chrome-extension://…/autogram-inject.bundle.js>` (`BaseInjector.createScript`, `src/entrypoint/content.ts:~140`) and appends it to `doc.head` -> page-world script builds the ditec replacement and assigns `window.ditec`. Same family as ours (script-src from isolated content script), but upstream appends to `head` at the strategy's time, not necessarily document_start.
- Strategies: `DIRECT` (append immediately; only justice), `ON_DOCUMENT_LOAD` (wait for `window load`, then append; default for state portals), `INTERVAL` (inject a tiny detector bundle `autogram-injectIntervalDetectDitec.bundle.js` that polls `ditec.dSigXadesBpJs` every 300 ms, then dispatches `autogram-ditec-loaded` and the content script appends the main bundle; used by esluzbykosice and bratislava where D.Bridge is loaded late/dynamically).
- Conflict resolution: `replace-original` (assign `window.ditec = ditecX` **only if a ditec exists already**; otherwise logs "No original ditec to replace" and does nothing, i.e. they replace after the portal's D.Bridge loaded, which is why the on-load strategy exists), `immutable-proxy` (justice: `wrapWithProxy`, set returns false), `proxy-original` (unused). Code `src/dbridge_js/inject-ditec.ts`, `src/dbridge_js/proxy.ts`. Comment on failure: "A silent failure here leaves the portal's own D.Bridge in charge and signing falls back to D.Launcher (issue #101)".
- Because they replace after the fact, original component scripts that evaluate later touch `ditec.AbstractJsCore`, `DginaJava`, `DViewerDotNet`; `ditecx.ts` ships inert Proxy dummies (`makeDummy`) for those ("absorbed instead of throwing", `then`/`toJSON`/`Symbol.toPrimitive` return undefined). Our approach (document_start + non-writable `window.ditec`) is stronger in ordering; their dummies are a complement for the case where the portal's scripts overwrite members later.
- Options are handed to the page via `window.dispatchEvent(new CustomEvent("autogram-extension-options", {detail: JSON}))` "to avoid CSP issues with inline scripts" (`content.ts` createScript.onload); `inject.ts` races that event against a 200 ms default.
- Page CSP: no declarative handling. They rely on `web_accessible_resources` + `<script src>` of the extension origin (extension-origin scripts are exempt from page script-src in Chrome/Firefox; not touched in Safari), no nonce, no inline script, no `scripting`/MAIN world. Content-script bundle loads the module through `import(chrome.runtime.getURL("autogram-contentModule.bundle.js"))` (`src/entrypoint/content-loader.ts`) and the inject loader uses `import(data-autogram-inject-url)` (`inject-loader.ts`): MV3 content scripts are classic scripts, so ESM is loaded dynamically. No mention of konto.bratislava's report-only `strict-dynamic` CSP.
- Frames: content.ts has `window.autogramContentScriptLock` guard (throws "Autogram content script already loaded" on second run; this exact message is open issue #275 for Safari 27.2) and a special case for `iframe#workdeskIframe` (injects into its `contentDocument`; TODO says "probably this should be conditional, based on the website").
- Safari-specific: release via the same mv2 build wrapped by Xcode (`safari/autogram-extension/…`); native handler `SafariWebExtensionHandler.swift` is the Xcode template echo stub (no real native messaging; signing goes over HTTP to localhost Autogram). Changelog notes "use http even in safari", "fix safari?", KeepAlive for the service worker. Dev doc: "Safari requires clicking on the extension to ask about permissions" (#64, open). iOS Safari app added (CHANGELOG 3.1.0). Safari-specific `autogram-content.bundle.js` double-load error (#275) is open.

## 5. Implemented D.Signer surface (`src/dbridge_js/ditecx/`)

`window.ditec` object (`ditecx.ts:buildDitecX`):
- `isAutogram: true`, `config.downloadPage {url:"", title:""}`, `versions: {}`.
- `utils`: `ERROR_*` codes (`DitecErrorCodes`: ERROR_CANCELLED, ERROR_GENERAL, ERROR_NOT_INSTALLED, ERROR_LAUNCH_FAILED, ERROR_LAUNCH_FORBIDDEN), `isDitecError` (checks `name === "DitecError"`), `extendClass` (no-op), `generateGuid` (added for Kosice).
- Components: **`dSigXadesJs`** and **`dSigXadesBpJs`** only. `DViewerDotNet`, `DginaJava`, `AbstractJsCore` are inert dummies. **No** `dViewerJs`, `dGinaJs`, `dSigXadesExtenderJs`, no `dLauncher`/Java detection implementation. Compare ours: we ship locked stubs for dViewerJs/dGinaJs/dSigXadesExtenderJs that answer a DitecError on deploy.
- Common (`dsig-base-adapter.ts`): `_ready = true` ("Load-bearing for financnasprava.sk: their `Podanie.Sign` checks `ditec.dSig*Js._ready` and skips `detectSupportedPlatforms()` + `deploy()` entirely when truthy"), constants (SHA1/256/384/512, LANG_*, XML_VISUAL_TRANSFORM_*, PDF_CONFORMANCE_LEVEL_*, ERROR_SIGNING_CANCELLED=1), `initialize` (launch is lazy no-op), `deploy`/`deployCancel` (immediate onSuccess), `sign`, `setLanguage`, `setCertificateFilter` (ignored), `checkPDFACompliance`/`convertToPDFA` (onSuccess stub), `getConvertedPDFA` (returns original object), `getVersion` (returns `DSIGNER_VERSION_JSON`, a D.Signer/XAdES BP Java 2.0.0.23 plugin list; schranka's `checkExistsAddXmlObject2` requires `XmlBpPlugin >= 2.0.0.13`), `getSignerIdentification` (CN of last signer from the real signature, else `CN=(Používateľ Autogramu #n)`; asserts a signed request first), `detectSupportedPlatforms` -> `onSuccess(["java"])` (the "autogram" value is commented out).
- `dSigXadesBpJs` (`dsig-xades-bp-adapter.ts`): `addXmlObject` (full 15-arg form), `addXmlObject2` (finished base64 XDC; `XadesBp2Xml`), `addTxtObject`, `addPngObject`, `addPdfObject`, `getSignatureWithASiCEnvelopeBase64` (hard-coded `container: ASiC_E, packaging ENVELOPING, level XAdES_BASELINE_B`), `setWindowSize` (no-op), `setRevocationChecking`/`disableMobileSigning` (ack), plus BP constants (`XML_MEDIA_DESTINATION_TYPE_DESC_*`, `XML_XDC_NAMESPACE_URI_V1_0/V1_1`). Fail via DitecError ("Funkcia X nie je podporovaná"): `getSigningTime`, `getSigningCertificate`, `loadConfiguration`, `getSignatureAndTimeStampWithASiCEnvelopeBase64`, all `getSignatureTimeStamp*`, `getTSAIdentification`, `createXAdESZepBpT`, `getIndividualDataObjectsTimeStampRequestBase64`, `submitIndividualDataObjectsTimeStampResponse`. (Our adapter does the same for the content-timestamp pair.)
- `dSigXadesJs` (`dsig-xades-adapter.ts`): `addXmlObject`, `addXmlObject2`, `addPdfObject`, `addTxtObject`, `addPngObject`, `sign11`/`sign20` (**unsupported**, error "XAdES_ZEP v1.1/v2.0 data envelopes are not supported"), `setSigningTimeProcessing` (ack), `getSignedXmlWithEnvelope` (XAdES_BASELINE_B ENVELOPING, base64 decoded), `getSignedXmlWithEnvelopeBase64` (`ASiC_E`, `ENVELOPED`), plus unsupported GZip/timestamp variants.
- Signing variants: **XAdES and ASiC-E only**, level default `XAdES_BASELINE_B` (`sign-request.ts`: `level: getProperty(params,"form","XAdES_BASELINE_B")`, container default ASICE, packaging ENVELOPING, digest SHA256, inclusive c14n, `embedUsedSchemas: !includeRefs`, `containerXmlns` XDC 1.1 for XML types, `checkPDFACompliance: true`). **No PAdES** anywhere (PDF goes into an ASiC-E / XAdES envelope through `XadesPdfStrategy`, mime `application/pdf;base64`). No Baseline T/LT handling.
- Single document only: `SignRequest.addObject` throws a DitecError "nepodporuje podpísanie viacerých dokumentov naraz" if a second object is added before the first is signed (`sign-request.ts:~35`). Our extension supports multi-doc ASiC-E; upstream does not.
- D.Bridge 1 vs 2: only D.Bridge JS v1.0 (`dbridge_js/v1.0`) is emulated. No `dLauncher2`/DB206 handling (issue #272 open).
- Error contract: every error leaving the adapters is a `DitecError` (`name`, `code`); `resolve()` maps rejections via `toDitecError` and invokes `onError`.

## 6. Per-portal workarounds worth porting (upstream commit 61f4526fdb2a)

1. **nove.slovensko.sk composer: pin signer type and hide the picker** (`src/dbridge_js/autogram/fixed-signer.ts`, wiring `src/entrypoint/content.ts:~85-100`, flag `fixPickerNoveSlovenskoSk` in `src/supported-sites.ts` for `https://message-constructor-web.slovensko.sk/*`). Writes `localStorage["signer-type"] = "Dsigner"` before the Vue app boots (we already pin `signer-type` to `Dsigner`, per our CLAUDE.md), and a `MutationObserver` replaces the `.idsk-dropdown button[aria-haspopup=menu]` whose `aria-label` starts with "Predvolené podpisovanie:" / "Default signing:" with a label "Podpisovanie: Autogram (cez rozšírenie)". Possibly port only the label/switcher hiding (UX), which we lack.
2. **native-autogram-intercept** (`src/dbridge_js/autogram/native-autogram-intercept.ts`, flag `interceptNativeAutogram`, currently NOT set on any site): patches `fetch`/`XMLHttpRequest` to catch calls to `http://localhost:37200/{info,sign,batch}` made by the composer's own Autogram client and route them to their signing UI ("stays as a fallback"). Not useful for Chevron7 (no localhost API), but it confirms the composer's native route.
3. **`_ready = true` on adapters** (`dsig-base-adapter.ts:~28`) for financnasprava: PFS skips `detectSupportedPlatforms`/`deploy`. Check we have the same (PFS contract test in our scripts suggests yes).
4. **`getVersion` JSON gate for schranka** (`src/dbridge_js/ditecx/dsigner-version.ts`, whole file): `XmlBpPlugin >= 2.0.0.13` must parse or `addXmlObject2` is never called. We list this already in CLAUDE.md.
5. **esluzbykosice.sk**: empty `xdcIdentifier`/`xdcVersion`, versioned identifier only in `objectFormatIdentifier` (`xml-bp-strategy.ts:~36-52`, commit 3dbd35c, test in `sign-request.test.ts`), and `ditec.utils.generateGuid` (`ditecx.ts:~108-130`; our notes say Kosice is unverified and widget calls generateGuid via D.Bridge's `ditec.utils`, so cross-check our own implementation covers the identifier fallback in `XDCBuilder`).
6. **justice: immutable proxy + direct injection** (`inject-ditec.ts:ProxyConflictResolver`, `proxy.ts`). Ours (non-writable `window.ditec`) is equivalent in effect. Their open issue #101: "first signature works, second signature / adding a signature / removing and re-signing falls back to D.Launcher". They added `resetSignRequest()` on failures (`autogram-implementation.ts:~225`) so the multiple-documents guard does not trap a retry. Relevant to eŽaloby, which we already target.
7. **`ditec.AbstractJsCore`, `DginaJava`, `DViewerDotNet` dummies** (`ditecx.ts:~15-55`): absorb late evaluation of original component scripts (`ditec.AbstractJsCore.call(this,…)`, `spiMap[ditec.AbstractJsCore.PLATFORM_JAVA] = …`). Possible hardening for portals whose D.Bridge loads after our injection (our lock-down may throw there).
8. **Interval injection** for late-loaded D.Bridge (`inject-interval-detect-ditec.ts`): poll for `ditec.dSigXadesBpJs`. Not needed if we run at document_start, but it hints that konto.bratislava.sk and esluzbykosice load D.Bridge dynamically.
9. **workdeskIframe** (content.ts): inject the page script into `iframe#workdeskIframe`'s `contentDocument` (www.slovensko.sk workdesk). With all_frames we should be covered; verify our matches include the iframe origin.
10. **Portal-drift tooling**: `scripts/check-portal-drift.sh`, `scripts/fetch-portal-fixtures.sh`, `scripts/fetch-justice-driver.mjs` and `tests/fixtures/portals/checksums.txt` list the exact live script URLs they track (useful URL list for our own `scripts/portal-checksums.txt`): schranka `Content/jscript/DSignerMulti.js?v=20250601`, `message-constructor-web.slovensko.sk/dSigner/scripts/{DSignerMulti.js, zep/config.js, zep/dCommon.min.js, zep/dSigXades.min.js, zep/dSigXadesBp.min.js}`, `www.slovensko.sk/static/zep/dbridge_js/v1.0/{config,dCommon.min,dGina.min,dSigXades.min,dSigXadesBp.min,dSigXadesExtender.min,dViewer.min}.js`, `obcan.justice.sk/zep/{config,dCommon.min,dGina.min,dSigXadesBp.min,dSigXadesExtender.min,dViewer.min}.js` and the justice inline driver extracted from the upload POST of `/podpisovanie-dokumentov` (portlet `eZalobySignForm_WAR_ressezaloby`). Notably upstream tracks `dSigXadesExtender` and `dViewer`/`dGina` on slovensko.sk and justice.

## 7. Recent changes (git log --since=2025-06-01, extension scope)

- 2025-10-10 v3.0.0: Conflict Resolvers and Injectors (+SDK) (#116) (the current injection architecture).
- 2025-10-16..23: UPVS mobile CSS/JS fixes (#121), restore points / resume signing after reload (#122), iOS Safari extension (#124), "decrease pl and pr" (#130).
- 2025-11-03/04: mobile onboarding (#133), push last used card for login (#138), iOS app updates (#134).
- 2026-03-28: monorepo (#139), accessibility batch, "prevent host page's modal from making autogram-root inert" (#164), desktop signing error handling (#173), AVM integration example.
- 2026-07-04: SDK batch signing (#188), SDK desktop client (#187).
- 2026-10-03 v4.0.0 (#204): Vite + Turborepo, redesigned SDK API 0.7.0, phone pairing, "portal fixes" (the contract tests and the justice/nove work: portal-*.test.ts, fixed-signer, native intercept, `_ready`, versions JSON, unsupported-method stubs).
- 2026-10-04 v4.0.1: defaults for device notifications and signed-document restore on.
- 2026-10-07: `feat: support kosice, add generateGuid utility and enhance XadesBpXml identifier handling` (3dbd35c).
- 2026-11-05/06 v4.1.0: register AVM integration only when pairing, refresh paired devices (#263).
- 2026-11-19: Apple build script (#276), SDK publishing (#277/#278).
- Net: portals added since mid-2025 are only **www.esluzbykosice.sk** and the **nove.slovensko.sk composer** (message-constructor-web) plus justice (proxy) and konto.bratislava (interval, earlier). RPVS, new socpoist, MV SR, ESKN, insolvency, UVO are not touched.

## 8. Open issues about portals (gh, read-only, 2026-12 snapshot)

- #272 OPEN (2026-11-06): `esluzby.socpoist.sk/moj-portal`, signing fails with DB206 "D.Launcher 2 web extension not found" (portal tries D.Bridge 2 / `dLauncher2`; reporter hypothesises missing host `esluzby.socpoist.sk`).
- #275 OPEN (2026-11-17): Safari 27.2 "Autogram content script already loaded" (`autogramContentScriptLock` throws on double content-script run; bg/channel errors).
- #235 OPEN: nove.slovensko.sk support (composer's own localhost:37200 client; MV2 could block requests, MV3 cannot; decision: pin D.Signer path, fixes in section 6; also note original slovensko.sk forms redirect into the composer UI).
- #206 OPEN: eformulare.socpoist.sk broken display.
- #193 OPEN: PFS VAT refund filing stalls at "initializing" (likely a different signing path, unconfirmed).
- #149 OPEN: signing does not work during a slovensko.sk outage.
- #101 OPEN: obcan.justice.sk (repeat-signature falls back to D.Launcher).
- #100 OPEN: Urad prace "Ziadost o evidenciu" maybe an older D.Bridge not replaced.
- #98 OPEN: jiscd.sk (D.Launcher 1). #95 OPEN: mef.statistics.sk (D.Launcher 1 over websocket; embedding of schemas question). #77 OPEN: www.cep.financnasprava.sk. #68 OPEN: customs declaration low-value consignment. #66 OPEN: portal.minv.sk (XZEP, on hold). #64 OPEN: Safari requires clicking the extension for permission. #76 OPEN: slow start on slovensko.sk. #117 OPEN: "failed to launch JVM".
- Closed: #145 konto.bratislava invisible DIV overlay, #113 orsr desktop Autogram stopped working, #93 new ORSR forms not activated, #119 mobile slovensko.sk, #60/#59/#58/#57 XDC identifier/mime bugs for XadesBp(2)Xml (1-level XDC handling regressions that our engine path should also avoid).

## Follow-up in Chevron7 (2026-12-08)

- Ported: the Košice `xasic` identifier fallback (workaround 5). `ditec.js` takes `objectFormatIdentifier` when `xdcIdentifier` is empty; `scripts/portal-contract.mjs` replays the widget's own `dSigXadesBpJs.addXmlObject` call, which before the fix reached the app with an empty form identifier.
- Already covered: the composer's `signer-type` pin, the `getVersion` gate, `generateGuid`, document_start injection in every frame (which makes the interval strategy and the workdesk iframe special case unnecessary), and the read-only `window.ditec` (equivalent to their justice proxy).
- Not ported: hiding the composer's signing method picker (cosmetic), the localhost:37200 intercept (no local API in Chevron7).
- Different on purpose: Chevron7 runs `ditec.js` as a `world: "MAIN"` content script, with the `<script src>` upstream uses only as a fallback.
- Candidates: `esluzby.socpoist.sk/moj-portal` (D.Bridge 2 / D.Launcher 2, upstream issue #272), and `jiscd.sk`, `mef.statistics.sk`, `portal.minv.sk` (D.Launcher 1 or XZEP, issues #98, #95, #66) need a look at their signing pages before anything is added.

## Upstream Autogram desktop app (slovensko-digital/autogram, commit 5f1cce0)

It holds no portal or website knowledge: CORS is `*`, there is no host list and no per-form special case. Its form knowledge is the three registries the engine already uses (the slovensko.sk eForm dataset, the FS S3 mirror `forms.xml`, the ORSR prefixes). Its eForm fixes of 2026-07 to 2026-10 were taken into the engine on 2026-12-08 with two deliberate differences:

- Encoding (ab54f4f9): upstream reads every XML by its declaration. The engine keeps reading valid UTF-8 as UTF-8, because the Safari extension sends a form's XML as UTF-8 text that may keep a stale declaration, and only reads by the declaration what is not valid UTF-8 (which failed before).
- XMLData (4875a6d0): upstream skips every non-element node before the form. The engine skips comments and processing instructions but still refuses non-whitespace text, because `xmldatacontainer.xsd` declares XMLData mixed and such text would be signed without being validated or shown.

Not taken: the proxy-aware loader (41eb44a4, apart from its null-cause guard), the `/api/v1` HTTP server, batch GUI changes, MSIX and single-instance code.
