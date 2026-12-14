# Chromium Extension Feasibility Findings, 2026-12-14

Status: spike on branch `spike/chromium-extension` (draft PR, not for merge).
Question: can Chevron7 offer a Chrome extension on macOS next to the Safari web extension, and what would shipping it take?
Mac Studio, macOS 27.3, Xcode 27 release toolchain, installed Chevron7 1.25.0 (Developer ID, team Q7AU96CW7H). The end-to-end check ran in Chrome for Testing 152.0.7977.42; Google Chrome 158 and Brave were only tried for loading the extension (see Verification).

Claims marked "per Chrome documentation" were not checked on this Mac.

## Answer

Yes. The Safari extension JavaScript runs in Chromium unchanged behind a small compatibility file. A native messaging host in `Contents/Helpers` relays to the existing launchd agent and app with the same signed peer checks. A status request went from a page through Chrome to the installed 1.25.0 app and back. Signing was not attempted.

Three things decide whether it ships:

1. **Distribution.** Regular users need a Chrome Web Store listing. Developer mode does not work for them (see Distribution).
2. **Reply size.** Chrome refuses any message above 1 MB from the native host. Signed containers exceed that, so the host splits large replies. The spike does this and it works in Chrome with a 3 MB reply. It has not carried a real signed result.
3. **Trust in the host.** Any process of the same user can start the host, as it can start the `chevron7` CLI. The person's confirmation in the app still holds, but the page host shown there is whatever the caller claims. Before release the host should check that a known browser started it (see Security).

## What was built

| Piece | Where | State |
| --- | --- | --- |
| Native host executable | `Sources/chevron7-browser-host/main.swift`, bundled as `Contents/Helpers/chevron7-browser-host` | Works live (status) |
| Shared relay (agent rendezvous, peer checks, single reply) | `Sources/Chevron7WebBridge/WebBridgeRelay.swift` | Used by the host; the Safari appex keeps its own copy |
| Framing and chunking | `Sources/Chevron7WebBridge/NativeMessagingFrame.swift` | Unit tests; chunk join checked in Chrome |
| New peer `WebBridgePeer.browserHost` (`chevron7-browser-host`) | `WebBridgeCodeRequirement.swift`, `WebBridgeListener.swift` | Unit tests only, not live (see Verification) |
| Chromium compatibility facade | `WebExtension/chromium/compat.js` | Live |
| Chromium build of the extension | `scripts/build-chromium-extension.mjs` (output `.build/chromium-extension`) | Live, `--dev` only |
| Host manifest writer for Chrome, Edge, Brave, Vivaldi, Arc | `Sources/Chevron7Kit/Support/ChromiumNativeHost.swift` | Unit tests; not called by the app |
| End-to-end status check | `scripts/chromium-status-check.mjs` | Passed |
| Packaging and release signing of the host | `build_app.sh`, `scripts/sign-release.sh` | Written, not run |

`WebExtension/dist` is unchanged, so the Safari appex, `ditec-harness.mjs` and `background-harness.mjs` see the same files as on `main`.

## 1. The extension JavaScript in Chromium

The same files run. `compat.js` is loaded first in the background worker (through a generated module `background-chromium.js`), in the content script's isolated world and in the popup. It defines `browser` as a small facade over `chrome` that covers exactly what the shared scripts use:

- **Listeners.** `runtime.onMessage` listeners in Chromium answer through `sendResponse` and `return true`. Safari also accepts a returned Promise, and `background.js` and `content.js` return one. The facade adapts each listener.
- **Host name.** Chromium allows only lowercase letters, digits, dots and underscores in a native host name, so `app.slovensko.chevron7.WebExtension` is invalid. The facade ignores the name `background.js` passes and uses `app.slovensko.chevron7.chromium`.
- **Transport.** `sendNativeMessage` accepts one reply. The facade opens a port with `connectNative` for each request and joins numbered `chunk` frames before resolving. Each request starts one host process, which handles one message and exits.
- **Injection.** `world: "MAIN"` works in Chromium 111 and later per Chrome documentation (`minimum_chrome_version: "111"`), so `ditec.js` and `inject.js` define `window.ditec` and `window.chevron7` before page scripts run, as in Safari. The `typeof browser` checks in those files stay correct: the page world has no `browser`.
- **Permissions.** The Chromium manifest asks for `activeTab` instead of `tabs`. The popup only reads the active tab after a toolbar click, and `tabs` adds a browsing-history warning to the install prompt.

The service worker lifetime matches Safari's problem. Chromium ends an idle worker after about 30 s, but per Chrome documentation an open native port keeps it alive. The existing `sign-begin` and `sign-result` polling already survives a restarted worker, and the facade adds no retries. `background.js` still repeats only `status`.

## 2. Native host, agent and peer check

Chrome starts the host with the caller's origin as the first argument. The host:

1. refuses an origin that is not in `ProductIdentity.chromiumExtensionIDs`, even though Chrome already checks `allowed_origins`;
2. reads one length-prefixed JSON message, capped at 36 MiB (32 MiB payload plus JSON overhead);
3. relays it through `WebBridgeRelay`: the agent must be `chevron7-webbridge-agent` and the endpoint must belong to the app, both signed by the host's own team;
4. writes one reply, in chunks when it exceeds 1 MB, and exits.

stdout carries frames only. Diagnostics go to stderr, which Chrome writes to its log when logging is on. The host never repeats a request. It carries the same JSON as the Safari appex, and nothing in that JSON is a PIN.

The installed agent and app admit a caller by code signature. For the host to be admitted under its own identity, the agent and the app must list it. This branch adds `WebBridgePeer.browserHost` to `WebBridgeCallerRole.endpointClient` and to the app listener's portal set. The installed 1.25.0 does not know it yet. So the live test signed the host binary as `webbridge-probe` with the local Developer ID Application identity, as the `WebBridgeCodeRequirement` comment documents for the probe. The new identity is covered by unit tests only.

The app's panel names the browser from the same check. The listener exports one object per connection and records `WebSignBrowser.chrome` when the peer satisfies the `browserHost` requirement, else `.safari`. The panel then reads "rozšírenie Chrome" or "rozšírenie Safari". The request JSON has no say, because the page builds it. Edge, Brave and Arc also show as Chrome until the host checks which browser started it. A host signed as `webbridge-probe`, as in the live test, still shows as Safari. The 1.25.0 panel said "rozšírenie Safari" for the Chrome request in the screenshot test (2026-12-14). The same `WebSignBrowser` places the panel and returns the keyboard. The panel centres over the front window of the Chromium browser that was frontmost when the request arrived, or of any running Chromium browser (Chrome, Chrome for Testing, Chromium, Edge, Brave, Vivaldi, Arc, by bundle identifier). When it closes, activation goes back to that browser. In 1.25.0 the panel looked only for Safari's window, so for Chrome it fell back to the screen under the mouse.

### Who installs the host manifest

Chrome looks for the host in `~/Library/Application Support/<browser>/NativeMessagingHosts/app.slovensko.chevron7.chromium.json`. The app should write this file itself at launch, as other vendors' apps do. `ChromiumNativeHostInstaller` does that:

- It writes only where the browser's user data folder exists, and leaves an identical file untouched.
- A Sparkle update replaces the bundle at the same path, so the `path` inside stays valid. A moved app rewrites the file at its next launch.
- It refuses a bundle running from App Translocation, the Trash or Sparkle's staging folder. Otherwise the manifest would point at a path that disappears.
- Deleting the app leaves a manifest pointing at a missing file. Chrome then reports that the host was not found, which is harmless.

Folders used:

| Browser | Folder | Basis |
| --- | --- | --- |
| Google Chrome | `Google/Chrome` | Present on this Mac (D.Bridge 2's host manifest is there) |
| Brave | `BraveSoftware/Brave-Browser` | Present on this Mac with other hosts |
| Microsoft Edge | `Microsoft Edge` | Other vendors write here; Edge not installed |
| Vivaldi | `Vivaldi` | Other vendors write here; not installed |
| Arc | `Arc/User Data` | Other vendors write here; not installed |
| Chromium, Chrome Beta, Canary | `Chromium`, `Google/Chrome Beta`, `Google/Chrome Canary` | Chromium's documented layout, not checked |

Chromium also reads `<user-data-dir>/NativeMessagingHosts` for a profile started with `--user-data-dir`. The status check relies on this, so it never writes into the person's own Chrome folders.

A precedent on this Mac: Ditec's D.Bridge 2 uses exactly this mechanism (`sk.ditec.dbridge2.nm`, two allowed extension IDs, the host inside its app bundle).

## 3. Distribution

On macOS, Chrome installs extensions from the Chrome Web Store, from enterprise policy on a managed Mac, or unpacked in developer mode.

- **Developer mode.** The person turns on developer mode, chooses "Load unpacked" and keeps the folder. The extension never updates by itself. It is fine for the owner and testers, but not for clients or colleagues. Branded Google Chrome 158 ignored `--load-extension` on this Mac (the page saw no `window.ditec`), so it cannot even be scripted; Chrome for Testing and Brave still accept the flag.
- **Chrome Web Store.** This is the only route for regular users. It needs a developer account with a one-time fee, a privacy policy (the extension carries documents to a local app), and review. Review will be thorough because of `nativeMessaging` and content scripts on government portals. The store assigns the extension ID, and that ID must go into `ProductIdentity.chromiumExtensionIDs` and the host manifest. Store updates arrive independently of Sparkle, so the extension and the app can be on different versions. The Safari extension, bundled inside the app, never has that problem. The message protocol must therefore stay compatible in both directions, or `status` must report a protocol version.
- **Offering the store extension from the app.** Per Chrome documentation, the "external extensions" mechanism lets a Mac app place `External Extensions/<id>.json` with the store's update URL, and Chrome then asks the person whether to enable the extension. Not tried.
- **Enterprise policy.** `ExtensionInstallForcelist` in a configuration profile suits a managed office, not individuals.
- **Other browsers.** Brave, Arc and Vivaldi install from the Chrome Web Store, so the extension ID is the same. Per Microsoft's documentation, Edge can install from the Chrome Web Store after the person allows other stores, or from its own Edge Add-ons store, which assigns a different ID. That ID would join the allowed list.

Recommendation: keep developer mode for the owner's testing and decide on a Chrome Web Store listing before more engineering. Without a listing there are no users beyond the owner.

## Security

- **Same-user callers.** The Safari appex runs only inside Safari. The Chromium host is an ordinary executable. Any process of the same user can start it, pass an allowed origin and send `sign-begin` with any `pageHost`. The live check did this from a shell for `status`. The app still asks the person to confirm every request, and the PIN never passes through. The `chevron7` CLI already offers the same path to the same processes. What is new is that the request claims to come from a portal. Before release, the host should require its parent process to be a known browser by signing team. The host logs the parent today. Verified team IDs: Google Chrome `EQHXZ8M8AV` and Brave `KL8N8XSYF4`. Edge, Arc and Vivaldi are still to be read from their binaries. Chrome for Testing is signed ad hoc, so the test setup needs an explicit developer path.
- **Extension IDs are not secrets.** Chromium derives an ID from a public key. Developer mode loads any manifest that carries that key. The origin check keeps out unrelated extensions, not a deliberate imitation.
- **Unchanged.** Per-request confirmation, cancellation in the app, single delivery (`signResult` consumes the job, and one host process delivers all its chunks), no PIN in the protocol, no automatic repeat of a signing request, and the engine's HTTP server stays disabled. The host is stdio only.

## Verification on this Mac

| Check | Result |
| --- | --- |
| `swift build --product chevron7-browser-host` | Passed |
| Host from a shell: unknown origin | Refused, one reply |
| Host from a shell: ad hoc signature against the installed Developer ID agent | Agent refused it; reply "Chevron7 nebeží alebo nie je dostupný." |
| Host from a shell: Developer ID, identifier `webbridge-probe` | `{"ok":true,"ready":true,"version":"1.25.0"}`; Chevron7 was not running and the agent launched it in the background |
| `node scripts/chromium-status-check.mjs --host <that binary>` (Chrome for Testing 152, headless, temporary profile) | PASS: `window.chevron7.status()` returned version 1.25.0 and `ditec.dSigXadesJs.initialize` called `onSuccess`; the host log shows Chrome for Testing as its parent |
| Same check with a stand-in host replying 3 MB in one frame | Failed with "Error when communicating with the native messaging host", which confirms Chrome's limit |
| Same check with the 3 MB reply as 128 Ki-character chunks | Passed; the page received the whole reply |
| Same check in branded Google Chrome 158 (temporary profile, mock keychain) | The extension did not load: `--load-extension` is ignored, and Chrome logged that `--disable-extensions-except` is not allowed |
| Same check in Brave (temporary profile, a host that exits at once) | The extension loaded and `window.ditec` existed, but Brave reported "Specified native messaging host not found": it does not read `NativeMessagingHosts` in the temporary profile. Chrome for Testing with the same host reported "Native host has exited", so it found it. Brave's own folder was not tried |
| `swift build --build-tests`; 23 tests across `ChromiumNativeHostTests` (7 of them), `WebBridgeCodeRequirementTests` and `ProductIdentityTests` | Passed |
| Full `swift test` | Passed: Kit 1,048, App 803, Integration 22, CLI 7 (1,880 tests, 21 skipped, 0 failures) |
| `ditec-harness.mjs`, `background-harness.mjs` | All green (`dist` unchanged) |
| `check-rename-boundary.sh`, plain and `--strict` | One failure, in `engine/docs/dss-upgrade-checklist.md`, which this branch does not touch (last changed in #153) |

The Developer ID-signed test binary and the temporary profiles (including their host manifests) were deleted after the checks. Nothing was written to the person's Chrome, Brave or other browser folders. The installed app, the agent registration and the Safari extension were not changed. The first status request launched the installed Chevron7 in the background, as a portal request would, and it was left running.

Not done: any signature, a real portal in Chrome, the status check in branded Chrome or Brave, `build_app.sh`, and a Developer ID build that admits the host as `chevron7-browser-host`.

### Reproducing the status check

From `Chevron7/`, with the installed Developer ID app and a Developer ID Application identity of the same team in the keychain. The binary must be signed as `webbridge-probe` because the installed agent does not know `chevron7-browser-host` yet. Delete it afterwards: a Team-signed relay can be driven by any local process.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build --product chevron7-browser-host
HOST="$(mktemp -d)/chevron7-browser-host"
cp "$(swift build --show-bin-path)/chevron7-browser-host" "$HOST"
codesign --force --sign "Developer ID Application: <team name> (Q7AU96CW7H)" --identifier webbridge-probe "$HOST"
node scripts/chromium-status-check.mjs --host "$HOST"
rm -rf "$(dirname "$HOST")"
```

### Trying it in the owner's own Chrome

Not done here, because it writes into the real Chrome folder:

1. `node scripts/build-chromium-extension.mjs --dev`, then in `chrome://extensions` turn on developer mode and choose "Load unpacked" with `.build/chromium-extension`. The ID must be `cgiicmpglpgfkfajfgekfmojomkaajch`.
2. Write `~/Library/Application Support/Google/Chrome/NativeMessagingHosts/app.slovensko.chevron7.chromium.json` pointing at a host the installed app admits (today the `webbridge-probe`-signed copy above, kept for the test).
3. Open a supported portal. Remove the manifest and the host afterwards.

## What still needs doing

Needs a Chrome Web Store (or Edge Add-ons) listing:

- developer account, privacy policy, listing text in Slovak, review;
- the store-assigned extension ID in `ProductIdentity.chromiumExtensionIDs` and in the host manifest, with the developer key removed from shipped manifests;
- a policy for version skew between store updates and Sparkle updates, such as a protocol version in `status`;
- a decision on offering the extension from the app through Chrome's external extensions file.

Needs a Developer ID build:

- `sign-release.sh` signing `Contents/Helpers/chevron7-browser-host` with its identifier, then notarization of the bundle with the extra helper;
- a live check that the agent and the app built from this branch admit `chevron7-browser-host` and still refuse an ad hoc copy;
- the first request after a Sparkle update: it meets the agent left from the old copy, which retires itself, and the extension's status retry should then reach the new one, as in Safari. Untested for the host;
- the parent-process check enforced with verified browser team IDs;
- `ChromiumNativeHostInstaller` called at launch, probably behind a setting under Prehliadač a Finder, with its own Slovak copy and a change note;
- the app's prompt placement and focus return made browser-neutral. `WebSigningPrompt` centres the panel over Safari's window and `WebSigningFocusReturn` hands focus back to `com.apple.Safari`. Under Chrome the panel falls back to the mouse position, and focus return needs checking. The eID keyboard handoff also needs a check over Chrome.

Needs a real portal test in Chrome, with a card and with the phone:

- nove.slovensko.sk PDF in ASiC-E, second signature (Asic join), schranka with attachments, eŽaloby D.Signer layout, Finančná správa and Sociálna poisťovňa forms, RPVS;
- a signed result above 1 MB returned through chunking from a real job;
- cancellation in the app, the page's reaction, and a worker restart during a long PIN entry;
- konto.bratislava.sk content security policy with `world: "MAIN"`;
- the per-site switch in the popup with `activeTab`.

Smaller follow-ups:

- move the Safari appex onto `WebBridgeRelay` once a Safari run can confirm nothing changes;
- keep one port per signing job instead of one host process per 1.5 s poll, if process starts show up in practice;
- Slovak release note under `docs/releases/changes/` once anything ships.
