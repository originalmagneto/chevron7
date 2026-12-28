# Signing and notarizing Chevron7

Chevron7 is distributed outside the Mac App Store, so a release must be signed with a Developer ID Application certificate, use the hardened runtime and carry Apple's notarization ticket. Without that, Gatekeeper blocks the download and Safari loads the web extension only with "Allow Unsigned Extensions" turned on.

## Team and certificate

- Team since 1.40.0: Human in the Loop, s. r. o., Team ID `W6478B8RSC`. The signature reads `Developer ID Application: Human in the Loop, s. r. o. (W6478B8RSC)`. Releases up to 1.39.6 were signed by the Software s.r.o. (`Q7AU96CW7H`); that certificate must stay valid, revoking it could block copies people have not updated.
- Installed copies accept a new Developer ID as long as the Sparkle EdDSA key stays the same. Never change both in one release.
- Only the team's Account Holder can create a Developer ID Application certificate; the portal disables that option for Admins. A cloud-managed certificate does not help here: it signs only through Xcode's archive and export, while this SwiftPM build signs with `codesign`.
- The private key is generated on the signing Mac and only the certificate signing request (CSR) goes to the Account Holder. Keep an encrypted `.p12` backup of certificate and key: a lost key means revoking the certificate and creating a new one (at most five per team).

## One-time setup on a signing Mac

1. Import the certificate and its private key into the login keychain, then check that `security find-identity -v -p codesigning` lists the `Developer ID Application` identity.
2. Save notarization credentials in the keychain. An Admin can notarize with their own Apple ID and an app-specific password (appleid.apple.com, Sign-In and Security, App-Specific Passwords):

   ```bash
   xcrun notarytool store-credentials chevron7 --apple-id <apple id> --team-id W6478B8RSC
   ```

## Release build, signature and notarization

```bash
cd Chevron7
AUTOGRAM_JAVA_HOME=<Zulu FX 25> scripts/build-engine.sh
iOS/PDF/prepare.sh sources
CHEVRON7_NEARBY=1 CHEVRON7_VERSION=X.Y.Z ./build_app.sh --release package
app="$(swift build -c release --show-bin-path)/Chevron7.app"
scripts/sign-release.sh "$app"
NOTARY_KEYCHAIN_PROFILE=chevron7 scripts/notarize-release.sh "$app"
scripts/package-release.sh X.Y.Z
codesign --force --timestamp --sign "Developer ID Application: Human in the Loop, s. r. o. (W6478B8RSC)" .build/release-dist/Chevron7-vX.Y.Z.dmg
NOTARY_KEYCHAIN_PROFILE=chevron7 scripts/notarize-release.sh .build/release-dist/Chevron7-vX.Y.Z.dmg
scripts/check-release-team.sh W6478B8RSC "$app" .build/release-dist/Chevron7-vX.Y.Z.dmg
(cd .build/release-dist && shasum -a 256 Chevron7-vX.Y.Z.dmg > SHA256SUMS.txt)
```

`sign-release.sh` signs inside out and never uses `codesign --deep`, which would replace the entitlements below:

| Code | Entitlements | Why |
|---|---|---|
| Native libraries inside JARs (JNA, JavaFX) | none | The notary service opens JARs and rejects unsigned Mach-O inside. The script extracts each library, signs it and writes it back; it refuses a signed JAR (`META-INF/*.SF`) with native code instead of breaking it. |
| `Contents/runtime/bin/java` | `Config/Chevron7Java.entitlements`: `allow-jit`, `allow-unsigned-executable-memory`, `disable-library-validation` | The JVM compiles at run time, and SunPKCS11 loads card drivers (eID client, I.CA, Disig) signed by other teams. `AutogramCLI-arm64` only `execv`s this binary, so the launcher needs nothing. |
| `Contents/MacOS/pkcs11-helper` | `Config/Chevron7PKCS11Helper.entitlements`: `disable-library-validation` | It `dlopen`s the same card drivers. |
| `Chevron7WebExtension.appex` | `Config/Chevron7WebExtension.entitlements`: sandbox and the Mach lookup exception for `app.slovensko.chevron7.webbridge` | Safari requires a sandboxed extension; the exception lets it reach the web bridge agent. |
| `Contents/Helpers/chevron7-browser-host` | none, identifier `chevron7-browser-host` | The Chromium native messaging host. The agent and the app admit it by this identifier and the team. |
| Every other Mach-O, then the app bundle | none | Hardened runtime and a secure timestamp. |

`build_app.sh --release` needs Node.js for the Chrome extension in `Contents/Resources/ChromeExtension`; the release workflow sets up Node 22. `package-release.sh` refuses a build whose host has another identifier or whose extension has another ID, another version than the app, or the developer origin.

Missing library validation entitlements do not fail notarization; they fail at run time as "no card found". Before publishing a newly signed build, sign once with an eID card and once with an I.CA card, through the main window, the Safari extension and the Finder Quick Action.

When Apple refuses a submission, `notarize-release.sh` prints the notary log, which names every rejected file and the reason.

### Debug symbols and DMG size

A release build strips debug and local symbols from the bundled Swift executables (the app, `pkcs11-helper`, the helpers and both appexes) before signing; they were about 25 MB of the installed app. `build_app.sh` first writes one dSYM per build product to `$(swift build -c release --show-bin-path)/Chevron7-dSYMs`, named after the product (`chevron7-cli.dSYM` for `Helpers/chevron7`), with the same UUID as the shipped binary. The release workflow keeps that folder as the `Chevron7-vX.Y.Z-dSYMs` artifact for 90 days. To symbolicate a crash report, download it and run `xcrun atos -o <name>.dSYM/Contents/Resources/DWARF/<name> -arch arm64 -l <load address> <addresses>`, or put the dSYMs next to the report in Console. Sparkle and the Java runtime are not stripped.

The DMG is LZMA compressed (`ULMO` in `Assets/DMG/dmgbuild-settings.py`), about 11 MB smaller than zlib. `build-engine.sh` links the Java runtime with `--compress=zip-0`: LZMA packs the plain module image much better than jlink's zip, so the DMG is about 70 MB instead of 82 MB, while the installed app grows from 128 MB to about 158 MB. Most of what remains is the Java signing engine, whose JARs are already compressed.

## Chrome extension key

The app bundles the unpacked Chrome extension with the public key of the Chrome Web Store item `pkfefeodmhkepdibpjncbgndiacbhgob` in `WebExtension/chromium/key.json`, so the bundled copy and the store copy share one ID and one `allowed_origins` entry, and Chrome holds only one of them. The host manifest admits only `ProductIdentity.chromiumExtensionIDs`. `ProductIdentityTests.testTheChromeExtensionKeyGivesTheAdmittedID` fails if `key.json` and that ID disagree, and `package-release.sh` checks the bundled manifest against the same ID.

The store key replaced an interim one on 2026-12-15, before any release shipped the extension, so no installed copy carries the old ID `cgiicmpglpgfkfajfgekfmojomkaajch`. Should the key ever change again, copy the item's public key from the developer dashboard (Package, View public key) without the PEM header and footer lines into `key` in `key.json`, and put the item ID first in `ProductIdentity.chromiumExtensionIDs`, in one commit.

Store uploads:

- Build with `node scripts/build-chromium-extension.mjs --store --version X.Y.Z`, which leaves `key` out, and zip the contents of the output folder. The store accepted such an upload without `key` (first upload, 2026-12-15).
- The first upload was version 0.9.0, an unpublished draft. Every later upload needs a higher version; the app's version (1.27.0 and up) works and keeps the store copy and the bundled copy on the same number.
- The store's summary is the manifest `description`, which Chromium builds take from `WebExtension/chromium/description.txt` (at most 132 characters); Safari keeps the text in `WebExtension/dist/manifest.json`. The dashboard cannot edit the summary, so a change ships with the next upload.
- `ProductIdentity.chromeWebStoreURL` points at the item (set once it was approved). Settings offers **Pridať do Chrome**, which writes the host manifest if needed and opens the store page; the manual steps stay as **Pridať ručne…**.

## Releases from GitHub Actions

`.github/workflows/release.yml` signs and notarizes the app and the DMG with the five Actions secrets below, and publishing also needs `SPARKLE_PRIVATE_ED_KEY`. It fails before building when a secret is missing or when the certificate belongs to another team than `TEAM_ID` in the workflow. Before publishing, `scripts/check-release-team.sh` checks the team of every binary and of the DMG, and that the verifier for signing on the iPhone (`CHEVRON7_NEARBY=1`) is inside. It also stops the release when the signed lists for time stamps from the iPhone end within 60 days:

| Secret | Content |
|---|---|
| `DEVELOPER_ID_APPLICATION_P12` | base64 of the `.p12` with the Developer ID Application certificate and its private key (`base64 -i developer-id.p12 \| pbcopy`) |
| `DEVELOPER_ID_APPLICATION_P12_PASSWORD` | the `.p12` password |
| `APPLE_API_KEY_P8` | base64 of an App Store Connect API key (`AuthKey_XXXX.p8`) |
| `APPLE_API_KEY_ID` | that key's ID |
| `APPLE_API_ISSUER_ID` | the team's issuer ID |

An Admin can create the API key without the Account Holder: App Store Connect, Users and Access, Integrations, App Store Connect API, Team Keys, access "Developer". Apple offers the `.p8` for download only once. The workflow imports the identity into a temporary keychain and deletes it, the `.p12` and the `.p8` at the end of the job.

### Runner

Releases run on a self-hosted runner on the owner's Mac Studio, registered on this repository as `mac-studio` with the label `chevron7-release`. GitHub's `xcode-27` image often had no free machine, and a job then fails with "The job was not acquired by Runner of type hosted". Engine tests stay on `xcode-27`, so pull requests never run on the Studio, and the repository requires approval for workflows from every outside contributor.

- The runner lives in `~/actions-runner` and runs as the owner's login user through the launch agent `actions.runner.originalmagneto-chevron7.mac-studio`. It needs that user logged in and the Mac awake. Manage it with `./svc.sh status`, `./svc.sh stop` and `./svc.sh start` in that folder.
- `~/actions-runner/.env` sets `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`, because `xcode-select` on the Studio points to the Command Line Tools. `~/actions-runner/.path` holds a plain Homebrew and system `PATH`.
- Because the job runs as the owner, it signs with the SHA-1 hash of the imported identity, so another Developer ID identity in the owner's keychains is never used, and it restores the owner's keychain search list at the end.
- When the Studio is off, dispatch the workflow with `-f runner=xcode-27`.

### Signed test build before merging

Dispatch the workflow from the candidate branch with `publish=false` to build and notarize the same app and DMG without creating a GitHub release, tag or Sparkle appcast:

```bash
gh workflow run release.yml -R originalmagneto/chevron7 --ref codex/cli-mcp -f publish=false -f version=1.19.0
```

The run uploads `Chevron7-v1.19.0-test-<run ID>` as an Actions artifact, containing the signed `Chevron7-v1.19.0.dmg`, for seven days. Download it from that run's Artifacts section or with `gh run download <run ID> -R originalmagneto/chevron7`. This mode requires all five signing and notarization secrets and fails if they are absent. The version is optional: it uses the next version derived from commits, or the latest release version when no release-worthy commits exist; an existing tag does not prevent a test build. `publish` defaults to `true`, and pushes to `main` retain the normal publishing behavior.

## Sparkle updates

Chevron7 checks for updates with Sparkle 2 (`AppUpdater`, menu "Skontrolovať aktualizácie…"). Release builds carry `SUFeedURL` (`https://github.com/originalmagneto/chevron7/releases/latest/download/appcast.xml`), the Ed25519 public key `SUPublicEDKey`  and `SUEnableAutomaticChecks`, and `SUAllowsAutomaticUpdates` false so a stored silent-install preference cannot download or install before the person chooses Install; debug builds carry none of them, so they never offer to replace themselves. A launch for a portal request starts the updater only once the app becomes regular, so a signing panel never meets an update prompt. Every start of the updater checks the feed right away (`AppUpdater`, `UpdatePromptGate`), and the scheduled check runs every four hours (`SUScheduledCheckInterval` 14400) for an app left open. The app shows an update found in the background itself, at once while Chevron7 is active and nothing signs, authorizes a conversion, answers a browser request or talks to EZZK, else as soon as that holds; a skipped version stays skipped for these checks, as in Sparkle. Nothing is downloaded before the person chooses to install: `SUAutomaticallyUpdate` would install silently at quit.

- The key pair was made with Sparkle's `generate_keys --account chevron7` on the signing Mac; the private key lives in that login keychain and, exported with `-x`, in the Actions secret `SPARKLE_PRIVATE_ED_KEY`. The public key is in `build_app.sh`. Losing the private key means installed apps can no longer verify updates: keep an offline copy.
- `scripts/sign-release.sh` signs Sparkle's Installer and Downloader XPC services (the Downloader keeps its entitlements), Autoupdate, Updater.app and the framework one by one before the rest.
- `scripts/generate-appcast.sh` writes `appcast.xml` for the notarized DMG with the release notes embedded and the Ed25519 signature; the workflow uploads it with every release.
- Verified locally on 2026-10-01: a signed 1.0.0 reading a local feed offered 1.0.1, installed it, relaunched, and kept its Developer ID signature and the Safari bridge agent.

## Download link and version

- Every release also uploads the DMG as `Chevron7.dmg`, so https://github.com/originalmagneto/chevron7/releases/latest/download/Chevron7.dmg always serves the newest release. The website and the README link there.
- The version comes from the Conventional Commits since the last tag (`scripts/next-version.sh`). A `Release-As: X.Y.Z` footer in any of those commits sets it outright, for a milestone the rules would not reach from 0.x (1.0.0) or a number the owner picks (1.50.0 after 1.45.0). It must be higher than the last release: numbers compare part by part, so 1.5.0 is older than 1.45.0, already exists as a tag, and Sparkle would never offer it. A hand-written `docs/releases/vX.Y.Z.md` replaces the generated notes.

## Effects of the Developer ID signature

- The Safari bridge agent (`chevron7-webbridge-agent`, which owns the Mach service `app.slovensko.chevron7.webbridge`) is registered by the app itself: `build_app.sh` puts `Contents/Library/LaunchAgents/app.slovensko.chevron7.webbridge.plist` (`BundleProgram`, `MachServices`) into the bundle and `WebBridgeAgentService` calls `SMAppService.agent(plistName:).register()` on a regular launch of a Developer ID build. The DMG ships no script: a `.command` cannot be notarized and Gatekeeper refuses it. A plist the old installer left in `~/Library/LaunchAgents` (label ours, program `.../Contents/Helpers/chevron7-webbridge-agent`) is booted out first and moved to the Trash only after the new registration succeeded; a refused registration bootstraps the old job again. A quarantined app run from the DMG or from a copy Finder did not move runs translocated (`/AppTranslocation/`), where `SMAppService` answers "Operation not permitted"; the app then leaves everything as it is and Settings ask to move Chevron7 into Applications. A launch for a portal request (`--web-signing`) never touches the registration, because the agent is waiting for that app. Settings show the state in "Podpisovanie z prehliadača".
- Ad hoc builds cannot use `SMAppService`; `scripts/install-webbridge-agent.sh` stays for them and for development.
- The Safari bridge checks every peer by code signing requirement (`WebBridgeCodeRequirement`). A Developer ID build admits only processes of the same team with the expected identifier: the app `app.slovensko.chevron7`, the extension `app.slovensko.chevron7.WebExtension`, the agent `chevron7-webbridge-agent` (`sign-release.sh` passes it with `--identifier`) and the developer tool `webbridge-probe`. So the probe works against a signed build only when it is signed by the same team: `scripts/webbridge-probe.sh` does that with the Developer ID Application identity in the keychain (or `CODE_SIGN_IDENTITY`). An ad hoc build checks only identifiers, which any local process can claim; it is a developer convenience, not a boundary, and never ships.
- The app's designated requirement changes from the ad hoc hash to the team. Keychain items saved by an ad hoc build (the EZZK SOAP password, the eIdentita portal key) ask once for access on the first run of the signed build; "Always Allow" settles it.
