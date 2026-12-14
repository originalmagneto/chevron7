# Quick Look for containers: spike findings (2026-12-14)

Goal: show an ASiC-E container in Finder's Quick Look (space bar) with its files, what each
signature says about itself, an explicit "Neoverené" line and the pages of the PDFs inside.
Quick Look never validates: it is sandboxed, offline and must not suggest "platné".

## What exists on this branch

- `ContainerPreview` (Kit, tested): reads entries through `ASiCEContainerVerifier.readEntries`,
  lists files, parses each `META-INF/*signatures*.xml` for the first certificate's subject,
  the claimed `xades:SigningTime`, the presence of a `SignatureTimeStamp` and the covered
  references, and renders a PDF: an A4 summary page followed by every page of the inner PDFs.
  `ContainerPreviewTests` cover a signed DSS fixture, an unsigned container and a plain PDF.
- `Chevron7QuickLook` executable target: a data-based `QLPreviewProvider` that returns that PDF.
  It builds with SwiftPM and uses the `NSExtensionMain` entry point of the Safari handler.
- `scripts/quicklook-spike.sh`: assembles the appex into a throwaway host app with its own
  bundle identifier (`app.slovensko.chevron7.qlspike`), signs it, registers it, renders with
  `qlmanage -p -o` and unregisters and deletes everything afterwards. The installed Chevron7
  is never touched.

Since then the extension ships: `build_app.sh` assembles it next to the Safari extension (dev
builds strip both), `scripts/sign-release.sh` signs it with its sandbox entitlement and
`scripts/package-release.sh` checks it. The app keeps it registered at each launch
(`QuickLookExtensionRegistration`) and asks once after installing and after each update whether
it should open `.asice` (`ContainerDefaultApp`).

## What happened (macOS 27.3, Xcode 27 release toolchain)

1. Registration works: `pluginkit -m -p com.apple.quicklook.preview` lists the extension.
2. Quick Look ignored it at first because `.asice` resolves to the type of whichever app declared
   it first. On this Mac that is Podpisuj's `com.archimetes.podpisuj.desktopapp.podpisuj.asice`,
   not `org.autogram.asice`. With both identifiers in `QLSupportedContentTypes` Quick Look picks
   the extension.
3. It then launches: launchd spawns `Chevron7QuickLook`, the App Sandbox request succeeds and
   the extension logs "Bootstrap complete. Ready for handshake from host."
4. The host `qlmanage` aborts in `-[EXConcreteExtension makeExtensionContextAndXPCConnectionForRequest:error:]`
   with `-[__NSDictionaryM setObject:forKey:]: key cannot be nil`. This is the same with an ad hoc
   signature, an Apple Development signature (Team ID present) and after adding
   `CFBundleDisplayName`, `CFBundleInfoDictionaryVersion` and `CFBundleDevelopmentRegion`.
   No preview was rendered, so the provider code itself never ran.

The first launch under a new signature also made `secinitd` ask for consent to reuse the
sandbox container; a changed signer can show the person a system prompt.

5. A minimal Xcode project made from the same parts as Xcode's "Quick Look Preview Extension"
   template (host app plus an embedded appex, Apple Development signing, a provider that only
   returns plain text, no Chevron7Kit) aborts in exactly the same place. The hand assembly is
   therefore not the cause.

6. Finder works. With the Xcode host registered, the space bar on the synthetic `.asice` showed
   the extension's text. With the hand-assembled `Chevron7QuickLook` appex (SwiftPM, all of
   Chevron7Kit, Apple Development signing, sandboxed) Finder showed the real preview: the summary
   page with the file, the signer, the claimed time, "bez časovej pečiatky", the orange
   "Neoverené" line, and the page of the inner PDF. The abort belongs only to `qlmanage`
   started from a command line, so `scripts/quicklook-spike.sh` now takes
   `CHEVRON7_QL_RENDER=0 CHEVRON7_QL_KEEP=1` for a Finder check.

The "Open with …" button in the Quick Look window names the default app for the type, which on
this Mac is Podpisuj. Quick Look does not choose it; Chevron7 can only offer to become the
default (`NSWorkspace.setDefaultApplication(at:toOpenContentType:)`, which asks the person) for
both `.asice` identifiers.

7. An ad hoc signed appex (no Team ID), as `build_app.sh install` produces, also shows the
   preview in Finder.

## Size

The release binary is 10 MB, because it links all of Chevron7Kit. The app also carries a Java runtime,
which is far larger, so this is a small addition. A target with only the ZIP reader and
`ContainerPreview` would make it smaller.

## Not established

- Thumbnails, `.sce`/`.asics`/`.p7m`, and a Developer ID signed and notarized build inside the
  real app bundle, including the first launch question and the registration after a Sparkle
  update. Only that build is proof for users (see the Safari extension findings).

## Signed PDFs (PAdES)

The same summary would help for PDFs with PAdES signatures, but Quick Look cannot validate
either kind: validation needs the DSS engine, trust lists and revocation checks over the
network, while the extension is sandboxed, offline and must answer within a second. A preview
for PDFs would also replace Apple's PDF preview for every PDF on the Mac, if macOS lets a third
party extension win for `com.adobe.pdf` at all. If it does, a thin strip above the pages
("2 podpisy · s časovou pečiatkou · neoverené") is the most that fits. "Overiť v Chevron7" in
Finder's Services menu already validates a PDF in one step.

## Decisions for a real implementation

- Types: list `org.autogram.asice` and the Podpisuj identifier, or declare the preview for
  `public.zip-archive` and decline non-containers. `.sce`, `.asics`, `.p7m` and `.p7s` resolve to
  dynamic types (`.asics` to Podpisuj's type) until Chevron7 imports a declaration for them.
- A stored result from the app ("overené v Chevron7 dňa …") needs an App Group shared between
  the app and the sandboxed extension, which needs the Developer ID team's entitlements.
- Thumbnails need a separate `com.apple.quicklook.thumbnail` extension.
