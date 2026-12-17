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

## Limits in the shipped preview

- At most 30 pages of the inner PDFs, and the summary says how many it left out.
- CAdES signatures (`META-INF/*.p7s`) are read like PAdES ones (see the redesign below); one
  whose structure is unknown is still counted, so a CAdES container is never called unsigned.
- The app re-registers the extension when pluginkit shows its own path with another version,
  because an update replaces the bundle at the same path.
- The question about the default app is a sheet on the main window. It waits while a
  signature, an authorization, a browser request or an EZZK submission is under way, when the
  launch opened documents, and while another sheet is up. The version counts as asked only once
  the person answered.

## Size

The release binary is 10 MB, because it links all of Chevron7Kit. The app also carries a Java runtime,
which is far larger, so this is a small addition. A target with only the ZIP reader and
`ContainerPreview` would make it smaller.

## Not established

- Thumbnails, `.sce`/`.asics`/`.p7m`, and a Developer ID signed and notarized build inside the
  real app bundle, including the first launch question and the registration after a Sparkle
  update. Only that build is proof for users (see the Safari extension findings).
- The default-app switch made by Chevron7 itself. A command-line probe on macOS 27.3
  (2026-12-14) found: setting `/Applications/Podpisuj.app` for both `.asice` types failed with
  NSCocoaErrorDomain 256 over userCanceledErr (-128) and changed nothing; setting
  `/Applications/Chevron7.app` returned no error, but it already was the handler. So a process
  may not hand a type to another app, and whether Chevron7 may take it from Podpisuj is open
  until a release build asks. The app treats -128 as declined, not failed, and its failure text
  points to Finder's Get Info.
- The spike left sandbox containers `app.slovensko.chevron7.qlspike.Preview` and
  `app.slovensko.chevron7.qlxspike.Preview` in `~/Library/Containers`; they hold nothing and
  can be removed by hand.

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

## Redesign (2026-12-17)

The summary page became a designed overview, drawn by `PreviewSummaryRenderer` from the blocks
`ContainerPreview.summary(name:pages:)` returns (header with type badges and a calm grey
"Neoverené" pill, a grey note, one card per signature, the files with their icons, a footer).
Everything is still structural and offline:

- XAdES: signer, organisation and issuer from the first `X509Certificate` (`X509Inspector`,
  `SecCertificateCopySubjectSummary`), the mandate per `MandateCertificate`, the claimed
  `SigningTime`, the `EncapsulatedTimeStamp` of the `SignatureTimeStamp` (genTime and TSA name),
  and a baseline level from the elements present (`SignatureTimeStamp` T,
  `CertificateValues`/`RevocationValues`/`TimeStampValidationData` LT, `ArchiveTimeStamp` LTA).
- CAdES (`.p7s`) and PAdES (`/Contents`): `CMSSignatureSummary` walks the CMS with `DERNode`:
  the signer certificate by issuer and serial, `signingTime`, the signature timestamp token, and
  LT/LTA attributes. CAdES covers come from the `ASiCManifest` that names the `.p7s`.
- PDFs: `PDFSignatureScan` finds each `/ByteRange`, reads its dictionary (`/SubFilter`, `/M`,
  `/Contents`, `/Type /DocTimeStamp`) and suggests B, T, LT (a later `/DSS`) or LTA (and a later
  document timestamp). PDFs inside a container get their own cards.
- `DERNode.firstTLV` now refuses lengths of more than four bytes, which could overflow on hostile
  input; `ContainerPreviewTests.testHostileBytesNeverTrap` feeds it noise.

The page stays light in both appearances, like the document pages after it, so it uses fixed
sRGB colours. SF Symbols must be drawn with a hierarchical colour configuration: a palette
configuration or the plain template fills the whole image rectangle in a PDF context (macOS 27.3).

Checked on 2026-12-17 with synthetic files in a scratch app that embeds `QLPreviewView`, which
loads preview extensions like Finder does (`qlmanage` still aborts). An installed Chevron7 wins
the `.asice` type over a second host, so its extension was set to `ignore` with `pluginkit -e`
for the capture and back to `default` afterwards.

PDFs: an ad hoc signed scratch host that also listed `com.adobe.pdf` in
`QLSupportedContentTypes` did not get a signed PDF in that `QLPreviewView`; macOS showed its own
PDF preview. Finder itself was not tried (it was unresponsive at the time), nor a Developer ID
build. Until one of those shows otherwise, the release build does not claim PDFs and a plain PDF
gets no summary. `ContainerPreview(pdf:)` serves PDFs inside containers and a later use.
