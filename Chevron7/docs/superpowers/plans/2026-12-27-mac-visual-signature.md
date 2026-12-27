# Mac visual signature: implementation plan

**Goal:** Nothing gets into a signed PDF that the preview did not show, nothing visible gets lost, and the mark is easy to find.

**Spec:** [design, approved 27 December 2026](../specs/2026-12-27-mac-visual-signature-design.md). Implemented in this session on `feat/mac-visual-signature`, one reviewer at the end. No push, merge or release.

## Decisions the spec left open

- **Redraw, not annotations.** A spike on synthetic PDFs compared two ways. PDFKit lost a custom stamp annotation on save and wrote streams without `/Length`. Drawing the whole page with `PDFPage.draw` kept filled fields, a checkbox and notes, also with `/Rotate 90` and a crop box, and passes `qpdf --check`. The values stay visible on the page, they are not form fields any more.
- **What a redraw cannot carry.** Text hidden behind a note icon or in a comment, and attached files. Such a PDF is refused before the card, with two ways out: PAdES by card or no mark. Web links are written again. Bookmarks, links inside the document and accessibility tags are not carried over, as today.
- **One value decides.** `VisualMarkArtwork` is a picture or `nameAndTime`. `SigningSessionStore.takesVisualMark` needs the switch, the artwork and a place. Every path reads it: one document, batch, phone, Finder, PIN and certificate reading.
- **One geometry.** `NormalizedRect` of a mark is relative to the crop box as displayed, from the top left. `PDFCoordinateConverter` converts both ways for 0, 90, 180 and 270 degrees. The baked mark, the batch and PDF/A use it.
- **A signed PDF.** The spec says that a mark goes in only before the first signature. A card signature as PAdES can already draw its own mark as an incremental update, with tests, and two people signing one contract need it. It stays. The sentence is shown only where it is true: ASiC-E and the phone.

## Tasks

1. **Safe stamping** (own commit and `fix-` note): `VisualMarkArtwork`, geometry, `VisibleSignatureStamper.stamped(_:stamp:includeTimestamp:)` that throws, `VisualMarkObstacle`, comparison of the rendered pages, store and batch, name and time in the picker and the preview. Tests: `VisibleSignatureStamperTests`, `VisibleStampGeometryTests`, `VisualMarkSafetyTests`, `SigningBatchTests`.
2. **Blank space** (`BlankSpaceFinder` in Kit): last page, about 220 points, lower right as the fallback. Tests for text, a scan, a full page, rotation and a small page.
3. **Row and insertion**: `VisualSignatureRow`, `VisualSignatureSheet`, `SignatureDrawingPad`, `PaperRemover`, change popover, scrolling to the mark.
4. **Reason, result, hint**: `SigningReadiness`, result sentence, `VisualSignatureHint`, Help command, sentence in the iPhone sheet.
5. **One name**: interface, errors, VoiceOver, manual, `feat-` note, snapshots.
6. **Checks**: whole suite, isolated copy on screen, review.

## Review focus

- A PDF whose notes hold text: refused before the certificate is read, never after.
- A picture deleted in Settings while its document is open: no mark, and the row says so.
- Another document opened from the queue: the place of the previous one is not used.
- A page full of text: the row warns that the mark covers something.
- A phone signature with a mark: the person is told before sending.
