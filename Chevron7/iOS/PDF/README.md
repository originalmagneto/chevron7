# Incremental PDF signing on iPhone

From `Chevron7/iOS`, run `PDF/prepare.sh iphoneos` for a device, or
`PDF/prepare.sh iphonesimulator` for an Apple silicon simulator. Use the
release Xcode under `/Applications/Xcode.app` and CMake. The script verifies
the SHA-256 digests of the qpdf 12.4.3 and libjpeg-turbo 3.1.3 archives,
builds the libraries for arm64 and adds the C++ bridge to the static archive.
The app bundles [Notices.txt](Notices.txt). This software is based in part on
the work of the Independent JPEG Group.

## Safety envelope

The input must be an unencrypted, static PDF of at most 32 MiB and 1,000
pages. qpdf reads the source in memory with recovery disabled. The bridge
declines active actions, links to anything but the web or an e-mail address, XFA, attachments,
optional-content structures and files requiring repair. It inspects decoded
PDF dictionaries even inside object streams. Apple and qpdf must agree on
the page count. The bridge does not sanitize PDF content or verify PDF/A
conformance.

- `LocalPDF.checkInspectionSafety` performs a read-only preflight. It can
  accept a PDF with existing signatures or restrictions for inspection.
- `LocalPDF(source:)` and ink placement require an unsigned input without a
  form.
- `LocalPDF(source:allowAdditionalSignature: true)` also accepts completed
  approval signatures and document timestamps in flat, uniquely named
  signature fields. Callers go through `PDFReview`, which also checks that
  each one matches its own revision. Each field value must refer to an
  uncompressed, indirect signature dictionary using detached CAdES or
  PKCS#7, or an RFC 3161 document timestamp. The bridge checks the CMS outer envelope, parsed Contents offset,
  ByteRange boundaries, revision endings and coverage through the latest
  revision. It rejects ambiguous, empty or non-signature fields, unsigned
  trailing revisions, signature locks, certification
  and transform restrictions. These structural checks do not authenticate
  any prior signer, signature or timestamp.

An additional approval appends one invisible field with a fresh name.
The original file remains the exact byte prefix. The latest form retains
its entries and earlier field references. The page retains all annotation
references. Recovery distinguishes this revision by its `%Chevron7-2` marker.
A nearby return must extend exactly the bytes the Mac sent. No approval changes the visible
content of a previously signed PDF.

For a local visible signature the editor first adds an incremental page revision to an accepted unsigned input. It copies inherited resources, retains previous content references and adds an RGB image with a gray soft mask carrying per-pixel opacity. Older inputs get a catalog version of 1.4 when necessary. The display transform accounts for crop and rotation. The updated PDF passes the same preflight before review. Editing rebuilds only this addition from the original snapshot. The final signature covers the visible mark.

The first signing plan appends a copy of the current catalog and first page with
the form and invisible widget references, a signature field, a detached
signature dictionary, and a cross-reference update linked by `/Prev`.
It preserves any accepted annotations and the source byte prefix. An xref
stream is followed by a stream so Core Graphics can read both revisions.
Appending an incremental revision invalidates previous fast web view hints.
The file still opens as an ordinary PDF. The reader checks the page count and
the existence of the added field. Every newly authorized signature must use
the reviewed memory snapshot, with a fresh plan for the PDF's claimed time.

Only the 32 KiB CMS slot and its angle brackets lie outside the SHA-256
ByteRange. Embedding a timestamp uses the same slot and does not create an
additional signature field. The recovery marker after the trailer is an
untrusted length and time hint. Recovery reconstructs the complete revision
from the preserved prefix, then checks every byte outside the slot and
canonical DER envelope length and zero padding inside it. The caller still
has to authenticate the exact CMS, signer, signature value and time evidence
against the recovered plan. The parser alone establishes none of them.

## Verification

The tests belong to the iPhone project, which is not published here. There, run `Tests/PDF/run.sh` with Homebrew qpdf 12.4.3, Homebrew OpenSSL, Xcode and Python 3.
The script generates private temporary fixtures, verifies rendered pixels,
prefix bytes, DER slot boundaries, cross-reference syntax, rejection cases
and recovery. Its tiny dummy DER sequence tests the slot only. Separate
approval chains use three throwaway identities. OpenSSL checks every CMS
signature against that signer's covered bytes in the final file. The
fixtures cover a classic xref, xref streams and an externally structured
signature with an indirect form, a separate widget and a detached PKCS#7
signature. For synthetic timestamped signatures, run `Tests/Signing/run.sh`.
No test needs a card, account or client document.
