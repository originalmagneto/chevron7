# Security-element training data

## Two independent records

`bank.json` contains individual crop decisions and feature vectors for local example matching. A collection of accepted and rejected crops does not prove that every object on a page was reviewed.

`reviewed-pages.json` stores complete page snapshots separately. Older banks remain readable, but their pages become eligible for detector export only after an explicit complete review. A snapshot contains document SHA-256, page index, canonical visual boxes, review time and detector version. Empty reviewed pages have an empty box list and a real rendered page image.

The caller must pass every element belonging to the page to `ExampleBankRecorder.recordReviewedPage(document:documentData:pageIndex:elements:)`. Pending decisions, elements from another page, unsupported confirmed visible kinds and invalid confirmed scan boxes prevent the snapshot from being saved. A confirmed physical-original observation also excludes the whole page: without a scan box, omitting it could mislabel a visible object as background. The recorder invalidates any previous snapshot before rejecting the page and never fabricates a positive crop. A rejected candidate is background, never an object rectangle.

Finish queued crop recording before saving a complete page. Crop additions, replacements and removals invalidate affected page snapshots. The application must also call `ExampleBank.invalidateReviewedPage(documentSHA256:pageIndex:)` on review or annotation edits, including edits without a stored crop. For a non-rejected physical observation, exclude and invalidate both its original page and its explicitly referenced output page, including references to another page. A new complete review is eligible only when every visible object has a supported scan box.

## How a review reaches the next detection

The detector renders pages at `LayeredDetectionProvider.defaultRenderTargetWidth` (760 px). `ExampleBankRecorder` embeds each crop from a render at that same width (`featureRenderWidth`), while the stored page and crop PNGs stay at 1200 px for export. The widths must match: a feature print of the same box taken from a 1200 px render lies 0.2 to 0.55 away from the 760 px one, as far as two different elements. Entries recorded before this change keep their 1200 px vectors and only vote.

`FeaturePrintClassifier.vote` treats a bank example within `exactMatchDistance` (0.05) as an earlier review of the very same crop. When every such example agrees, that decision is final (`ElementJudgement.isExactMatch`, source `kNN(exact)`), so one rejection keeps a suggestion from coming back and one correction relabels it, however few examples back it and whatever the on-device model says. Conflicting exact matches fall back to the ordinary vote, which still needs three agreeing neighbours. The bank has no distance cutoff for unknown crops: on the reviewer's bank of September 2026, crops of one kind from different documents (up to 1.16) were as far apart as crops of different kinds (5th percentile 0.95), so no threshold separated them.

Crop decisions only relabel boxes the candidate sources propose; they never add a box. Opening a document whose page has a complete snapshot in `reviewed-pages.json` (same SHA-256) replaces detection on that page with the reviewer's boxes (`ReviewedPageRecall`, source `reviewedPage`), each a pending suggestion because every conversion needs its own review; with learning off nothing is recalled. "Znova analyzovať AI" always detects afresh. Replacing the suggestions after an analysis is not a reviewer's edit: it neither removes bank entries nor invalidates stored page reviews.

## Visual labels

Supported visual training labels come from `SecurityElement.Kind.visualKind` and `trainingLabel`: `handwrittenSignature`, `officialStamp`, `embossedSeal`, `initial`, `bindingCord`, `securityTape`, `waxSeal`, `watermark`, `securityPattern`, `opticallyVariable`, `securityFoil` and `lamination`. A certified signature uses the `handwrittenSignature` image class; a round official stamp uses `officialStamp`. Certification and physical binding assessments remain human observations. `other` and `permanentBinding` have no visual training class. A confirmed unsupported visible object excludes its whole page from detector export so it cannot silently become background. Exportable labels do not imply that the current automatic detector proposes every class.

The crop recorder removes an earlier positive crop when its element becomes physical-only or unsupported. Rejected candidates with valid scan regions remain negative examples for crop matching. Because any change to an element removes its crop from the bank, the review step locks a rejected element: `ZakoSessionStore` refuses to move, resize, refine, duplicate, re-page, re-kind, re-describe or delete it, and the canvas never hit-tests it. Only returning it to review ("Vrátiť na kontrolu") forgets the negative. Deleting a pending AI suggestion rejects it instead, so a detector mistake always becomes a negative example; only hand-drawn elements and AI findings already confirmed are deleted, and a deleted element leaves no example behind. A real element with a skewed box should be moved and confirmed (a positive with corrected geometry), not rejected.

## Export

Every export creates a new `dataset-<UUID>` subfolder and returns its `annotations.json`. Only complete snapshots with readable page PNG files are copied. Annotation coordinates use pixel centres and a top-left image origin. Reviewed empty pages are included with `annotations: []`.

`splits.json` groups image names by source document SHA-256 and assigns each document to `train`, `validation` or `test`. The assignment hashes document identity into ten buckets: eight for training, one for validation and one for testing. All pages from a document keep the same assignment across exports. These proportions are approximate, and small datasets can have an empty partition. Use this manifest to construct separate training, validation and test inputs; Create ML does not automatically consume this custom manifest.

The manifest prevents identical document identities from crossing partitions. Copies with different PDF bytes, related documents and near-duplicate scans still require a human dataset audit. Review the exported images and labels before training. Exporting data neither trains a model nor establishes detection accuracy. Report evaluation results only after testing a trained model against real held-out scans.

## Original page review

A confirmed element makes its original page nonempty for review and record numbering, even if low-ink analysis classified the scan as blank. Returning or rejecting the last confirmed finding restores that automatic classification. Physical observations still exclude both referenced pages from training.

## Learned detector (step C)

Once enough complete reviews exist (40 pages from 8 documents first, 20 new
reviews later, 15 boxes per label; see the phase 0 findings in
`docs/superpowers/reviews/2026-09-25-learned-detector-phase0.md`), the
reviewer may start training from the dedicated workflow window. Training runs
once at a time at utility priority, never in `--web-signing` accessory mode,
refuses to start on serious thermal pressure and cancels on critical pressure.
Cost is fixed per page (about 16 s on the M1 Max Mac Studio); the iteration
budget (50) changes nothing measurable.

`DetectorTrainer` exports a fresh dataset, stages the `train` split
(`VisionTrainSplit`) with the pages that have boxes first, because Create ML
traps when the first page is empty, and trains with transfer learning (`objectPrint`), and
writes `models/candidate-<UUID>/Detector.mlmodel` plus its compiled form.
`DetectorPromotion` scores the candidate and the active model on the
`validation` and `test` partitions (`LearnedModelScorer`, `DetectionEvaluator`
at IoU 0.4) and promotes only on a mean recall gain of at least 0.05 with a
precision drop of at most 0.02 across trained labels. `ModelRegistry` keeps
`active/` and `previous/` under `<bank>/models/` with metadata (SHA-256 id,
date, measured gain, seconds per page); rollback swaps them back. Deleting
the bank deletes the models.

`LearnedCandidateSource` (source `learned`) runs the active compiled model
over the rendered page and proposes hinted candidates. They flow through
`CandidateMerger`, `CandidateQualityFilter` and `TwoStageClassifier` like any
other candidate, so bank rejections still apply, and every box still needs
human confirmation. `LayeredDetectionProvider.identifier` appends
`learned(<model id>)`, so `SecurityReviewStamp` records which model proposed
the boxes. Readiness, estimate and offer state live in
`models/training-state.json` (`TrainingState`); the offers switch is
`AppSettings.detectorTrainingOffersEnabled`.

## Moving a model to another Mac

Export zips only `active/Detector.mlmodel` with `metadata.json` (via `/usr/bin/ditto`). Scans and bank entries never enter the bundle. Import unzips the bundle, refuses anything without both files or with a model SHA-256 different from `metadata.id`, and stages the model as one more candidate (`models/candidate-<UUID>/`, compiled for scoring). The same promotion gate (`DetectorPromotion`) decides on local held-out documents; direct activation of an imported model does not exist. A foreign model can harm local documents, so the app warns before importing.

## Learned regions

`RegionModel` decides instead of the hints and the Apple model once the reviewed pages support it. It is a multinomial logistic regression over Vision feature prints, with one set of weights per kind and one for the background, and differs from the example vote by learning from everything on a complete page the reviewer left unmarked.

- `StrokeCandidateSource` adds strokes larger than the printed letters at three brightness levels and three joining distances. Only the model uses it: the regions include headings and other large print, and nothing else could tell them apart. Text and table filters do not apply on this path.
- `RegionModelStore` reads `reviewed-pages.json`, proposes regions on each stored page image and takes reviewed boxes and proposals overlapping them by at least 0.55 as examples of the kind, and proposals overlapping by less than 0.25 as background. It needs 10 pages with elements from 4 documents.
- A model is stored only when it finds at least half of the elements with a precision of at least 0.6 on documents left out of its training (five groups). Otherwise detection works as before. The result is in `<bank>/regions/state.json`; deleting the bank deletes it, the weights and the cached feature prints.
- Reading a page ends after 180 s (`Stalled`). Vision waits for the Neural Engine compiler without a limit; on 2026-12-30 it stopped answering on a Mac at load 170 after 58 of 63 pages (up to 55 s each), and the run held every later one until the app was closed. Pages read so far stay cached, and the next analysis goes on from there, at most twice per launch.
- Learning runs in the background after an analysis or a finished conversion when a review was added, about two seconds per new page and a few seconds for the weights. It never runs with learning switched off.
- An exact earlier decision about the same crop still comes first (`kNN(exact)`). Similar rejections do not hide a region.
- The model learns from the built-in sources only. Boxes of an active Create ML detector are judged too, but were never seen as background.
- The source string ends in `regions`, and `LayeredDetectionProvider.identifier` carries `regions(<key>)`.

A bank without enough reviewed pages gains nothing from this. In a learning curve of the prototype over random document types, held-out recall was 0.13 with one type, 0.28 with two, 0.51 with four and 0.67 with six. With an empty bank the same 63 pages gave 15 found and 35 false without the Apple model, 42 found and 80 false with it, so the Apple model stays on until a learned model takes over.

## Where elements are lost

`vision-eval <dataset> --no-fm --bank <dir> --trace` writes one JSON line per region and stage (`DetectionTraceEvent`) to standard error, so a miss can be traced to the stage that lost it. Baseline of 2026-12-29 without the Apple model, 63 reviewed pages of 18 documents with 114 elements, each document held out of the example bank, IoU 0.4: 50 found, 42 false (11 on 33 empty pages), 64 missed:

| Stage that lost the element | Count | Of them signatures |
| --- | --- | --- |
| No source proposed the region | 29 | 17 |
| Classifier discarded it | 13 | 6 |
| Text gate or text and table filter | 11 | 9 |
| Wrong kind, or its box went to another element | 6 | 2 |
| Dropped as nested, or lost in the merge | 5 | 3 |

A second run of 2026-12-29 with the learned regions below used the same pages and folds (`--learn <bank>` with the reviewed pages of the other documents only). Found / false / missed, by kind:

| Kind | Before, documents held out | Learned regions, documents held out | Learned regions, document types held out |
| --- | --- | --- | --- |
| Signature | 24 / 21 / 37 | 53 / 9 / 8 | 39 / 21 / 22 |
| Stamp | 13 / 3 / 9 | 17 / 1 / 5 | 16 / 0 / 6 |
| Embossed seal | 1 / 3 / 10 | 7 / 5 / 4 | 0 / 7 / 11 |
| Binding cord | 7 / 6 / 3 | 6 / 2 / 4 | 4 / 2 / 6 |
| Wax seal | 3 / 1 / 3 | 5 / 2 / 1 | 4 / 1 / 2 |
| Initial | 2 / 8 / 2 | 2 / 4 / 2 | 0 / 0 / 4 |
| Total | 50 / 42 / 64 | 90 / 23 / 24 | 63 / 31 / 51 |
| False on empty pages | 11 | 0 | 1 |

The sample is one person's bank, and the brightness levels, the regularisation and the 0.4 threshold were chosen while looking at these pages, so expect somewhat less on new documents. With document types held out the bank must supply the type: no embossed seal was found on a type it had not seen.

Four of the documents are of one type and hold 40 of the 114 elements, so also hold out whole document types: the same detection then finds 45 with 55 false.
