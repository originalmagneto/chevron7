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

Nothing is wired into `build_app.sh`, the release scripts or the shipped app.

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

## Not established

- Whether the abort is a property of a hand-assembled appex (Xcode adds keys such as
  `DTPlatformName`, `DTSDKName` and `BuildMachineOSBuild`, and embeds the extension differently),
  of `qlmanage -p -o` with a data-based provider, or of this macOS build. The next experiment
  is a minimal Xcode Quick Look Preview Extension target with the same provider, tested with
  `qlmanage -p` and in Finder. Each failed run leaves a `qlmanage` crash report.
- Finder behaviour, thumbnails, and a Developer ID signed and notarized build. Only that last
  one is proof for users (see the Safari extension findings).

## Decisions for a real implementation

- Types: list `org.autogram.asice` and the Podpisuj identifier, or declare the preview for
  `public.zip-archive` and decline non-containers. `.sce`, `.asics`, `.p7m` and `.p7s` resolve to
  dynamic types (`.asics` to Podpisuj's type) until Chevron7 imports a declaration for them.
- Size: the debug binary links all of Chevron7Kit (14 MB). A small target with the ZIP reader
  and `ContainerPreview` would keep the appex lean.
- A stored result from the app ("overené v Chevron7 dňa …") needs an App Group shared between
  the app and the sandboxed extension, which needs the Developer ID team's entitlements.
- Thumbnails need a separate `com.apple.quicklook.thumbnail` extension.
- Taking over `com.adobe.pdf` to show signatures inside PDFs would replace the system PDF preview
  for every PDF; not worth it.
