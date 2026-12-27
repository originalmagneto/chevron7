# Visual signature on the Mac: safe first, then easy to find

Draft of 27 December 2026, waiting for the owner's approval. Branch `feat/mac-visual-signature`, local only. No push, merge or release belongs to this step.

## Why

The app was walked on screen in an isolated copy with synthetic files, at 1320 × 860 in the dark appearance, without a card. A person who wants their signature on the page has to find a switch called **Vizuálna pečiatka v PDF** at the bottom of the side panel. With a saved picture nothing appears until its thumbnail is clicked. Then the mark lands in the middle of the last page, across the text, while the preview stays on page 1.

Two defects change the content that gets signed. Both were reproduced on current main (`8f5a6b35`) with `SigningSessionStore`, a synthetic PDF and the Demo signer, by opening the file, signing it as ASiC-E and reading the PDF from the container. The batch uses the same function (read in code, not run). A real card was not used.

- **Hidden mark.** The switch is on and no picture is chosen. The preview shows nothing, yet an opaque white box with "Elektronicky podpísané" is written into the signed PDF. The signing view places it in the middle of the last page. Drawn with that placement, it covers the text of the sample contract. The PAdES path has the same missing preview and draws its text through the engine (read in code, not run).
- **Lost fields and notes.** Stamping for ASiC-E, or for a phone other than Chevron7, redraws each page with `drawPDFPage`, which leaves annotations out. A filled field and a note were in the input and missing from the signed PDF (2 annotations before, 0 after). PAdES with a card does not use this function.

## Approaches

| Way | Trade-off |
|---|---|
| **A row under the document (proposed)** | Where the person looks, also with the side panel hidden, and the same as on the iPhone. It takes the place of the page count and file name row. |
| Keep it in the panel, move it to the top | Smallest change. Still away from the page, and gone when the panel is hidden. |
| Ask before every signature | Cannot be missed, but delays everybody who does not need it. |

## Step 1: the two defects, on their own

1. No picture and no explicit choice of **Iba meno a čas** means no mark, for one document and for a batch, in every format. An older stored setting that is on without a picture counts as off.
2. Stamping keeps every visible field and note. The output is compared with the input before signing. If something would be lost, signing stops before the card and says so. Tests cover filled fields, notes, rotated pages and a crop box.

It is a separate commit with its own change note, so it can be released without step 2.

## Step 2: what changes on the screen

1. **Row.** Under an unsigned PDF: **Vizuálny podpis**, "Na strane ho zatiaľ nevidno.", **Vložiť podpis…**. Afterwards "Vložený na strane N", **Zmeniť…**, **Odobrať**. The page count and file name move to the window subtitle. A signed PDF only says "Dá sa vložiť iba pred prvým podpisom.". A container has no row. The section in the side panel goes away.
2. **Inserting.** With a saved signature one click inserts the last used one. Otherwise a sheet offers **Odfotiť iPhonom** (the existing Continuity Camera button), **Nakresliť** (mouse or trackpad), **Vybrať obrázok** and **Iba meno a čas**. **Mám ho v iPhone alebo iPade…** opens the existing synchronization in Settings. A photo loses its paper background and is shown before it is saved.
3. **Placement.** The last page, in blank space found from the rendered page, so scans work too. About 220 points wide. Without blank space it goes to the lower right and the row says "Skontrolujte, či neprekrýva text.". The preview scrolls to it. VoiceOver announces the page.
4. **Zmeniť…** holds the choice of signature, page, **Podrobný** or **Kompaktný**, and **Vrátiť na pôvodné miesto**, which now really does that. New people start with **Kompaktný**, a stored choice stays.
5. **Reason at the button.** Next to a disabled **Podpísať KEP**: "Vložte občiansky preukaz alebo kartu do čítačky.", a missing driver, or reading in progress. A failed signature shows its message in the same place. Today it is below the edge of the side panel. The full message stays available when it does not fit.
6. **Result.** "Vizuálny podpis je na strane N." or "Elektronický podpis je v súbore, na strane ho nevidno.". Demo says that it does not insert a mark into a PDF.
7. **One name.** **Vizuálny podpis** in the panel, batch, Finder window, Settings, guide, error messages, manual and VoiceOver. The placeholder "Certificate details pending" becomes Slovak.
8. **Hint.** One, at the first unsigned PDF, between the page and the row. It takes its own space and never covers the page: "Chcete mať podpis aj viditeľný na strane? Vložte ho teraz, pred podpísaním.". It goes after **Rozumiem** or after use. Never during a code, card reading or consent. Help gets **Ukázať nápovedy znova**.

**Podpísať na iPhone** still sends the original without the mark, and a document from a Mac cannot get one on the iPhone. Today only a sentence in the sheet says so. With an inserted mark the sheet starts with "Podpis cez iPhone bude bez vizuálneho podpisu." and offers **Podpísať bez neho** or **Zrušiť**. The row then does not claim that the mark is in the result.

Not changed: the default format, the certificate choice, codes, timestamps, how the engine writes a signature. Nothing is ever inserted into a signed PDF.

This branch belongs to the public repository. Drawing and paper removal are written here, never copied from the private iPhone source.

## Later, each with its own approval

- **Batch.** One failed document blocks the whole start, although preflight continues with the others. Removing it from the queue is disabled there, so the way out is **Iná dávka** and a new selection. Proposal: **Podpísať ostatné** and **Odstrániť** in the row. Without a card, one sentence instead of every document in red, which also hides the message of a file that is really damaged.
- **Conversion.** The arrow in the header throws away a finished conversion without a question. The certificate search has no end when there is no card (read in code).
- **Smaller.** The empty register is drawn as a band between two gray areas. Help has no link to the manual. The plugin card is prominent for people who do not use one.

## Checks

- Kit and app tests for step 1, blank space, row states, reasons, removal of paper, and snapshots in both appearances.
- On screen in an isolated copy: first PDF, drawing, a picture and name with time, a narrow window, hidden panel, keyboard only, VoiceOver labels, large and rotated pages.
- Not possible here: a real card, a photo from a real iPhone, a person. Not seen in this walk: a narrow window, the light appearance, codes, a real signature.
