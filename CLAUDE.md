# Chevron7 for macOS

Make signing and guaranteed conversion dependable in everyday work on a Mac. People need to see the document, confirm the action themselves, find the output and know what still needs attention. Keep ordinary work local. Name the destination when a chosen service handles documents remotely.

## Working here

- Use Swift 6, SwiftUI and the release Xcode 27 toolchain at `/Applications/Xcode.app`. Follow Apple's macOS interaction conventions. Check narrow windows, the inspector, keyboard access and both appearances.
- Write identifiers, comments and engineering documentation in English. Use Slovak in the interface, legal text and release notes. Do not use em dashes.
- Keep this file and `CLAUDE.md` identical. Put implementation history in Git, findings or focused guides. Check current code and tests before relying on a dated finding.
- The [manual](docs/PRIRUCKA.md) describes the user workflows. [Development](Chevron7/docs/DEVELOPMENT.md) covers prerequisites, builds, tests and probes. Run commands below from `Chevron7/`.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
# For an app with the signing engine, build the engine once and after engine changes.
scripts/build-engine.sh
./build_app.sh
```

The engine needs an arm64 JDK 25 with JavaFX jmods. Without the bundle the app can fall back to Keychain or Demo. An ad hoc build does not prove Developer ID, Safari, the Finder Quick Action or a real card works.

## Keep tests away from real records

- Never write to the user's Chevron7 Application Support, Caches, preferences, Keychain, evidence register or learning bank. Keep `RealStorageGuard` enabled. Use `makeSettingsStore()`, `MemoryUserDefaults()`, `MemoryCredentialStore` and temporary roots in Kit tests. Do not use named or standard defaults in tests.
- Use synthetic files for UI captures. Keep private documents, credentials, datasets, live portal fixtures and signing material out of Git. Mobile probes transmit documents. EZZK probes can consume a number or send a record. Use fakes by default and distinguish Demo, Test and Production in results.
- Report skipped checks. A local signature, an informative validation, a portal submission and its acceptance are different results.

## Where decisions belong

**Document signing.** Start at `SigningSessionStore`, `SigningFlowView` and `ExistingSignatureGuard`. Use the same selection for Open, Finder and drops. Preserve the source name and folder when available. Start provider loads inside the drop callback and keep promised files before the callback ends. Review the selected files before signing. Existing signatures must survive. Never rebuild a signed PDF for stamping or PDF/A, or replace a container with its extracted preview. Extend containers only on a capable card path. Keep signature inspection separate from validation and preserve uncertain results. The person's format, QTS, PDF/A, stamp and hand-picked certificate persist in `AppSettings.signingPreferences`; a choice the source forces goes through `applySourceConstraint` and is never stored, nor is the PIN.

**Cards and phones.** The eID client owns BOK entry through `EIDKeyboardHandoff`. Never collect it as an app PIN. Respect protected authentication, cancellation, card changes and the mandate check. Keep secrets out of logs, preferences and automation. AVM and eIdentita have different capabilities and data destinations. Check the actual environment and the signed result before claiming a timestamp or issuer.

**Conversion.** Start at `ZakoSessionStore`, `ZakoMandateCardFlow`, `ZakoRegime` and `FormPackRepository`. Keep electronic originals intact. Require human review of scans and physical elements. Separate reviewed pages from proposals. Keep signed client outputs distinct from the evidence record. Verify schema versions, effective dates, mandate requirements and timestamp policy before changing them. See [form references](Chevron7/docs/reference/) and [conversion findings](Chevron7/docs/ZAKO-2027-FINDINGS-2026-10-16.md).

**Evidence.** [EZZK integration](Chevron7/docs/EZZK-INTEGRATION.md) covers SOAP and credentials. `LocalEvidenceStore` owns the JSON register. Respect the allocating mode, server date, number pool and production policy. Never use a Demo signature outside Demo. Look up an uncertain submission before resending. Preserve pending work across restarts and require explicit confirmation to finish. Test cancellation, duplicate prevention, old records and multiple pending conversions. Accessory launches must not start background submission.

**Detection.** Use [training and evaluation](Chevron7/docs/security-element-training.md). Measure on held-out documents with an isolated bank. Report misses and false suggestions by kind, including whole stamps, overlapping signatures, cords and margin initials. Keep physical observations out of crop training. Recall and training results are distinct from detection on a new document.

**Safari and integrations.** Preserve native messaging, signed peer checks, per-request confirmation, cancellation and single delivery. Never automatically repeat a signing request. Check the portal's requested format, timestamp and attachments. Use `scripts/ditec-harness.mjs`, `scripts/background-harness.mjs` and the portal contract checks as applicable. A replay does not establish live acceptance. See [browser findings](Chevron7/docs/WEB-SIGNING-FINDINGS-2026-09-16.md), [CLI and MCP](Chevron7/docs/INTEGRATIONS.md) and [verification](Chevron7/docs/INTEGRATION-VERIFICATION.md). Preserve scoped roots, opt-in grants, no PIN over the protocol and no silent overwrite.

**Engine.** The Java helper in `engine/` is an EUPL fork of Autogram. Preserve attribution, machine protocol compatibility and the disabled HTTP server. Check `scripts/check-rename-boundary.sh` before renaming protocol or legacy identifiers. Run Maven tests after engine changes, with `AUTOGRAM_REQUIRE_QPDF=1` for PDF writers. Keep the signing and validation sessions independent.

**Release.** Follow [Releasing](Chevron7/docs/RELEASING.md) and the [change note format](docs/releases/changes/README.md). Add one Slovak user-facing note for each feature, fix or performance change. Avoid notarization details in user copy. A push to main can publish a release. Manual candidates require `publish=false`. Check signing entitlements, notarization, update behavior and a real card before release. Never interrupt a signing or EZZK operation with an update.

**Website.** `website/` is a separate repository. [PRODUCT.md](PRODUCT.md) and [DESIGN.md](DESIGN.md) describe it. Keep Slovak and English claims consistent with the shipped build. Do not assume a website change ships with this repository.
