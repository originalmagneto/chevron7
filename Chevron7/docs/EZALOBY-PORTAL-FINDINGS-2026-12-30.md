# New eŽaloby Portal Findings, 2026-12-30

Status: record of one working session on Safari signing at `obcan.justice.sk`. The fixes are in [originalmagneto/chevron7#259](https://github.com/originalmagneto/chevron7/pull/259), not merged when this was written.
Scope: what changed on the portal, what broke, the evidence for each cause, the fixes, what was checked, and what is still open.

## Background

- The Ministry of Justice put a new version of eŽaloby live on 28 December 2026. The session started from a [forum thread](https://platforma.slovensko.digital/t/nefungujuce-podpisovanie-na-ezaloby-macos-d-launcher-2-java/9565/8) about signing there on macOS.
- The portal takes the D.Bridge `config.js` from `qes.ditec.sk/test`, which starts an expired D.Signer Java 3.0.0.0. Chevron7 replaces `window.ditec`, so that failure does not affect it.
- The portal is now a React single-page app at `https://obcan.justice.sk/ezaloby/`. Its signing page `/ezaloby/elektronicky-podpis` opens without a login. The old `/zep/*.min.js` files redirect to the landing page.
- The signer hook calls `deploy`, `initialize`, one `add*Object`, `sign`, then `getSignatureWithASiCEnvelopeBase64`.

## Findings

### 1. The portal could not recover from a failed or cancelled signature

- Symptom: after a cancel, an app error or a missing app, "Podpísať" kept spinning until the page was reloaded.
- Evidence: the portal's live bundle, replayed in Chromium with a simulated API and app.
- Cause: the portal releases the button only from the error callbacks of `deploy`, `add*Object` and `sign`. It only logs errors from `initialize` and the getter. D.Signer signs inside `sign()`, while Chevron7 signed in the getter.
- Fix (`94c59eff`): on this host only, `ditec.js` checks the app in `deploy()`, signs inside `sign()` and hands the stored result over in the getter. Signing requests stayed byte-identical for the form, PDF, TXT and PNG.
- Trap: the portal renders the error value of `deploy` and `add*Object` directly. An `Error` object there blanks the whole page (React error 31), so `deploy()` passes plain text.

### 2. A finished signature was lost on its way to Safari

- Symptom: the owner signed a PDF with 1.50.2 on the live portal. Chevron7 announced success, but the button kept spinning and the console showed `DitecError(-200) Požiadavka na podpis sa v aplikácii Chevron7 nenašla`.
- Evidence: the system log shows two result reads, at 16:50:33.127 and 16:50:33.812. The page waits 1.5 s between reads, so it had given up on the first reply before that read reached the app.
- Cause: `WebSignJobStore.take` removed a finished job on the first read, so one lost reply lost the signature. Why the first reply was lost is an inference: Safari ending the extension's background fits the timing and [finding 5 of 16 September](WEB-SIGNING-FINDINGS-2026-09-16.md), but no log line states it.
- Fix (`git log --grep "keep a finished signature"`): `state(of:)` leaves a finished job readable for 15 minutes from its completion, then it is removed. Reading again needs the random job ID and never signs again. This covers every portal and the Chromium host.
- Follow-up: the page only polls again when the whole reply is missing. If just the native leg failed (a thrown error, an empty reply or "not available"), `background.js` turned it into a final error and the page dropped a signature the app still had. It now asks for `sign-result` up to four times, as it does for `status`. An answer marked `done` is passed on at once, and `sign-begin` is never repeated. This gap was found in review and reproduced in `background-harness`, not seen in the live log.
- Finding 1 made this visible as an endless spinner: the getter's error was only logged.

### 3. The drift check watched files that no longer exist

- `check-portal-drift.sh` and `fetch-portal-fixtures.sh` pointed at six dead `/zep/*` files.
- They now find the signer hook in the portal's hashed bundle and normalise its minified names (`portal-bundle-function.mjs`), so a new build of the portal alone does not raise an alarm.

## Checks

| Check | Result |
| --- | --- |
| Job store test for a lost reply | failed before the fix, passes after it |
| Swift tests | all 2,571 pass |
| `ditec-harness`, `background-harness`, `portal-contract.test` | pass |
| `portal-contract` | eŽaloby passes; partial overall, because the Košice fixture cannot be downloaded (TLS certificate error) |
| Replay of the live bundle in Chromium | passes for finding 1; run before the fix for finding 2 |

## Open

- A real signature in Safari with the fixed build, with the PIN prompt left open for at least 40 seconds.
- Whether the portal accepts the signed file, and a retry after a cancel.
- Signing the form in a logged-in draft. The form values in the contract test mirror the old portal, not a real response of the new API.
- An accepted filing. The D.Signer container layout from v1.23.4 has no confirmed submission in the sources read here.
- PDFs that are not PDF/A. The portal calls `checkPDFACompliance(content, "", 0, callback)`, level 0 being PDF/A-1a. On an error it calls `convertToPDFA`, then `getConvertedPDFA`, and signs the converted file; if either fails it shows "Súbor nie je typu PDF alebo je chybný." and does not sign. Chevron7 reports every PDF as compliant, so the original is signed. Answering the check honestly is not enough: `convertToPDFA` is a no-op and `getConvertedPDFA` returns the original bytes, so the same file would be signed. A real fix needs a check and a conversion in the app behind a new bridge message. The bundle does not show whether the court side refuses such a file.
- An unexplained page error, "reading 'length'", in the replay. The live signing page loaded with real API responses logged no error, and its own component guards the signature list it reads. The logged-in attachment page does read `zoznamPodpisov.length` unguarded, so an incomplete API response there would raise exactly this error. That fits the empty simulated responses, but the error was not reproduced.

## Trap: the success message on the signing page

After signing, `/ezaloby/elektronicky-podpis` uploads the container and shows its success toast and enables the signed download in `finally`, so both appear even when the upload was refused. Only the table with the signer's name, filled from the server's reply, shows that the portal read the signature.

## Not a defect

Three console errors, `Attempted to assign to readonly property` from `dCommon`, `dSigXadesBp` and `dSigXades`, are expected. The portal loads its own D.Signer scripts and Chevron7 keeps its `window.ditec`.
