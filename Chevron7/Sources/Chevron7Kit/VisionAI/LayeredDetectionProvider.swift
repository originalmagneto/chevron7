// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import CoreGraphics
import PDFKit
import os
import Chevron7Identity

/// A page rendered and OCRed exactly once, then shared by every detection stage.
///
/// Sending this across task boundaries is safe: `PixelMap` is a value type and
/// `CGImage` is immutable, so no task can observe another task's mutation. The
/// `@unchecked` conformance is only needed because `CGImage` predates `Sendable`.
struct PreparedPage: @unchecked Sendable {
    let pageIndex: Int
    let pixels: PixelMap
    let image: CGImage
    let exclusions: BuiltInVisionProvider.VisionExclusions
}

/// Per-run counters, useful for the evaluation harness and for surfacing
/// degraded stages in the UI.
public struct DetectionRunStats: Sendable, Equatable {
    public var foundationModelCalls: Int
    public var pagesProcessed: Int
    public var sourceFailures: [String]
    /// Calls where the on-device model timed out or threw, so its answer carried
    /// no information and the built-in hint decided instead.
    public var foundationModelUnsure: Int
    /// Of `foundationModelUnsure`, crops never sent to the model because it had
    /// already timed out `CallCountingClassifier.consecutiveTimeoutLimit` times in a row.
    public var foundationModelSkipped: Int
    /// Candidates dropped by `CandidateQualityFilter` before classification.
    public var filteredCandidates: Int
    /// Wall-clock seconds spent waiting for the on-device model.
    public var foundationModelSeconds: Double

    public init(foundationModelCalls: Int = 0, pagesProcessed: Int = 0, sourceFailures: [String] = [],
                foundationModelUnsure: Int = 0, filteredCandidates: Int = 0,
                foundationModelSeconds: Double = 0, foundationModelSkipped: Int = 0) {
        self.foundationModelSkipped = foundationModelSkipped
        self.foundationModelCalls = foundationModelCalls
        self.pagesProcessed = pagesProcessed
        self.sourceFailures = sourceFailures
        self.foundationModelUnsure = foundationModelUnsure
        self.filteredCandidates = filteredCandidates
        self.foundationModelSeconds = foundationModelSeconds
    }
}

/// Counts how often the secondary (Foundation Model) classifier was invoked
/// during one detection run. Created per run, so the count never leaks between runs.
/// After `consecutiveTimeoutLimit` timeouts in a row it stops asking the model for
/// the rest of the run: model calls are serialized, so a model that keeps timing out
/// would otherwise cost every remaining crop its full limit one after another.
final class CallCountingClassifier: ElementClassifying, @unchecked Sendable {
    static let consecutiveTimeoutLimit = 3
    private static let logger = Logger(subsystem: ProductIdentity.bundleIdentifier, category: "VisionAI")

    let wrapped: any ElementClassifying
    private let calls = OSAllocatedUnfairLock(initialState: 0)
    private let unsureCalls = OSAllocatedUnfairLock(initialState: 0)
    private let skippedCalls = OSAllocatedUnfairLock(initialState: 0)
    private let consecutiveTimeouts = OSAllocatedUnfairLock(initialState: 0)
    private let elapsed = OSAllocatedUnfairLock(initialState: 0.0)

    init(wrapping wrapped: any ElementClassifying) { self.wrapped = wrapped }

    var count: Int { calls.withLock { $0 } }
    /// Crops the model gave no usable answer for: unsure results, thrown errors,
    /// and crops skipped after the run stopped asking the model.
    var unsure: Int { unsureCalls.withLock { $0 } }
    /// Of `unsure`, crops not sent to the model after the run stopped asking it.
    var skipped: Int { skippedCalls.withLock { $0 } }
    /// Wall-clock seconds spent inside the wrapped classifier, including time a
    /// crop waited for the model while another page's crop held it.
    var seconds: Double { elapsed.withLock { $0 } }

    func classify(crop: CGImage, hint: SecurityElement.Kind?) async throws -> ElementJudgement {
        try await classify(crop: crop, hint: hint, textCoverage: nil)
    }

    func classify(crop: CGImage, hint: SecurityElement.Kind?,
                  textCoverage: Double?) async throws -> ElementJudgement {
        if consecutiveTimeouts.withLock({ $0 >= Self.consecutiveTimeoutLimit }) {
            unsureCalls.withLock { $0 += 1 }
            skippedCalls.withLock { $0 += 1 }
            return ElementJudgement(kind: nil, confidence: 0, decidedBy: .foundationModel, isUnsure: true)
        }
        calls.withLock { $0 += 1 }
        let start = Date()
        defer { let dt = Date().timeIntervalSince(start); elapsed.withLock { $0 += dt } }
        do {
            let result: ElementJudgement
            if let foundationModel = wrapped as? FoundationModelClassifier {
                result = try await foundationModel.classify(crop: crop, hint: hint, textCoverage: textCoverage)
            } else {
                result = try await wrapped.classify(crop: crop, hint: hint)
            }
            if result.isUnsure {
                unsureCalls.withLock { $0 += 1 }
                let streak = consecutiveTimeouts.withLock { $0 += 1; return $0 }
                Self.logger.notice("Foundation Model gave no answer in time (\(streak, privacy: .public) in a row)")
                if streak == Self.consecutiveTimeoutLimit {
                    Self.logger.error("Foundation Model timed out \(streak, privacy: .public) times in a row; not asked again in this run")
                }
            } else {
                consecutiveTimeouts.withLock { $0 = 0 }
            }
            return result
        } catch {
            // A throwing secondary is as uninformative as a timeout; count it,
            // then let the caller's `try?` turn it into an absent judgement. It
            // returned at once, so it does not count towards the timeout streak.
            unsureCalls.withLock { $0 += 1 }
            Self.logger.error("Foundation Model failed: \(String(describing: error), privacy: .public)")
            throw error
        }
    }
}

/// Layered on-device security element detector: built-in heuristics seed
/// candidates, contour and saliency sources add more, then a two-stage
/// classifier (kNN, optionally a Foundation Model fallback) decides the
/// final kind for each merged candidate.
public struct LayeredDetectionProvider: SecurityElementsProviding {
    public static let version = 2
    /// Page width in pixels the detector renders at. `ExampleBankRecorder` embeds
    /// review crops at the same width, so a reviewed candidate matches itself.
    public static let defaultRenderTargetWidth = 760

    public let builtIn: BuiltInCandidateSource
    public var extraSources: [any CandidateSourcing]
    public let classifier: TwoStageClassifier
    public let renderTargetWidth: Int
    public let maxConcurrentPages: Int

    /// Upper bound on candidates per page that may reach the Foundation Model.
    /// Candidates beyond it are decided by kNN with the built-in hint as fallback.
    public var foundationModelBudgetPerPage: Int = 12

    /// Called on the detection loop after each page result, with the number of
    /// pages finished and the total number of non-empty pages.
    public var progress: (@Sendable (_ processed: Int, _ total: Int) -> Void)?

    /// Learned from this person's reviewed pages. With it black handwriting and pale
    /// stamps are proposed too, and it decides instead of the hints and the Apple model.
    public var regionModel: RegionModel?

    /// Receives every stage of every region. For the evaluation tool only: with a
    /// listener each region costs one more example vote.
    public var trace: (@Sendable (DetectionTraceEvent) -> Void)?

    public init(builtIn: BuiltInCandidateSource = BuiltInCandidateSource(),
                extraSources: [any CandidateSourcing] = [ContourCandidateSource(), SaliencyCandidateSource(),
                                                          InkCandidateSource()],
                classifier: TwoStageClassifier,
                renderTargetWidth: Int = LayeredDetectionProvider.defaultRenderTargetWidth,
                maxConcurrentPages: Int = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)) {
        self.builtIn = builtIn
        self.extraSources = extraSources
        self.classifier = classifier
        self.renderTargetWidth = renderTargetWidth
        // Chunked page processing strides by this value; zero would trap.
        self.maxConcurrentPages = max(1, maxConcurrentPages)
    }

    public static func makeDefault(bank: ExampleBank, useFoundationModel: Bool,
                                   learnedSource: LearnedCandidateSource? = nil) -> LayeredDetectionProvider {
        let knn = FeaturePrintClassifier(bank: bank)
        let fm: (any ElementClassifying)? = useFoundationModel ? FoundationModelClassifier.makeIfAvailable() : nil
        var extra: [any CandidateSourcing] = [ContourCandidateSource(), SaliencyCandidateSource(), InkCandidateSource()]
        if let learnedSource { extra.append(learnedSource) }
        return LayeredDetectionProvider(extraSources: extra,
                                        classifier: TwoStageClassifier(primary: knn, secondary: fm))
    }

    /// A copy with the learned source appended (or itself when nil), for call
    /// sites that cannot rebuild the provider.
    public func withLearnedSource(_ source: LearnedCandidateSource?) -> LayeredDetectionProvider {
        guard let source else { return self }
        var copy = self
        copy.extraSources.append(source)
        return copy
    }

    /// A copy deciding with the learned regions (or itself when nil).
    public func withRegionModel(_ model: RegionModel?) -> LayeredDetectionProvider {
        guard let model else { return self }
        var copy = self
        copy.regionModel = model
        return copy
    }

    /// Versioned audit identifier listing active stages, stored in SecurityReviewStamp.
    public var identifier: String {
        var stages = ["builtIn"] + extraSources.map { $0.source.rawValue }
        stages = CandidateSource.allCases.map(\.rawValue).filter { stages.contains($0) }
        var parts = ["LayeredDetectionProvider/\(Self.version)", stages.joined(separator: "+"), "kNN"]
        if let regionModel { parts.append("regions(\(regionModel.trainedOn.prefix(12)))") }
        else if classifier.secondary != nil { parts.append("fm") }
        for learned in extraSources.compactMap({ $0 as? LearnedCandidateSource }) {
            parts.append("learned(\(learned.modelID))")
        }
        return parts.joined(separator: " ")
    }

    public var providerName: String { identifier }

    public func detect(in document: PDFDocument, pageAnalyses: [PageAnalysis]) async -> [SecurityElement] {
        await detectWithStats(in: document, pageAnalyses: pageAnalyses).elements
    }

    public func detectWithStats(in document: PDFDocument,
                                pageAnalyses: [PageAnalysis]) async -> (elements: [SecurityElement], stats: DetectionRunStats) {
        guard document.pageCount > 0 else { return ([], DetectionRunStats()) }

        let nonEmptyPageIndices = (0..<document.pageCount).filter { pageIndex in
            pageAnalyses.first(where: { $0.pageIndex == pageIndex })?.isEmpty == false
        }

        // Snapshot the example bank once per run so every page votes against the
        // same set of examples even if the user confirms elements while it runs.
        let counting = classifier.secondary.map { CallCountingClassifier(wrapping: $0) }
        let runClassifier = TwoStageClassifier(primary: await Self.snapshot(of: classifier.primary),
                                               secondary: counting,
                                               minimumSupport: classifier.minimumSupport,
                                               minimumMargin: classifier.minimumMargin)

        var elements: [SecurityElement] = []
        var sourceFailures: [String] = []
        var pagesProcessed = 0
        var filteredCandidates = 0
        var pagesFinished = 0
        let totalPages = nonEmptyPageIndices.count

        // Pages are processed in chunks of `maxConcurrentPages`. Each chunk is
        // rendered and OCRed sequentially (PDFKit is not thread safe), then
        // classified concurrently within one `TaskGroup`. Only one chunk's
        // bitmaps are resident at a time, so peak memory is bounded by the
        // window rather than growing with the page count.
        for chunkStart in stride(from: 0, to: nonEmptyPageIndices.count, by: maxConcurrentPages) {
            let chunkIndices = nonEmptyPageIndices[chunkStart..<min(chunkStart + maxConcurrentPages, nonEmptyPageIndices.count)]

            var chunk: [PreparedPage] = []
            for pageIndex in chunkIndices {
                guard let page = document.page(at: pageIndex),
                      let prepared = await Self.prepare(page: page, pageIndex: pageIndex, width: renderTargetWidth) else { continue }
                chunk.append(prepared)
            }
            pagesProcessed += chunk.count

            await withTaskGroup(of: PageResult.self) { group in
                for page in chunk {
                    group.addTask { await self.detectOnPage(page, classifier: runClassifier) }
                }
                for await pageResult in group {
                    elements.append(contentsOf: pageResult.elements)
                    sourceFailures.append(contentsOf: pageResult.sourceFailures)
                    filteredCandidates += pageResult.filteredCandidates
                    pagesFinished += 1
                    progress?(pagesFinished, totalPages)
                }
            }
        }

        let stats = DetectionRunStats(foundationModelCalls: counting?.count ?? 0,
                                      pagesProcessed: pagesProcessed,
                                      sourceFailures: sourceFailures,
                                      foundationModelUnsure: counting?.unsure ?? 0,
                                      filteredCandidates: filteredCandidates,
                                      foundationModelSeconds: counting?.seconds ?? 0,
                                      foundationModelSkipped: counting?.skipped ?? 0)
        return (elements, stats)
    }

    static func prepare(page: PDFPage, pageIndex: Int, width: Int) async -> PreparedPage? {
        guard let rendered = BuiltInVisionProvider.render(page: page, targetWidth: width) else { return nil }
        let fast = await BuiltInVisionProvider.visionExclusionBoxes(cgImage: rendered.cgImage)
        let accurate = await AccurateTextExclusions.textBoxes(in: rendered.cgImage)
        return PreparedPage(pageIndex: pageIndex, pixels: rendered.pixels, image: rendered.cgImage,
                            exclusions: AccurateTextExclusions.merged(into: fast, accurate: accurate))
    }

    private struct PageResult: Sendable {
        var elements: [SecurityElement]
        var sourceFailures: [String]
        var filteredCandidates: Int = 0
    }

    private func proposals(on page: PreparedPage) async -> (candidates: [DetectionCandidate], passthrough: [SecurityElement],
                                                            failures: [String]) {
        let builtInResult = builtIn.candidates(on: page)
        var candidates = builtInResult.candidates
        var failures: [String] = []
        for source in extraSources {
            do {
                candidates.append(contentsOf: try await source.candidates(pageImage: page.image, pageIndex: page.pageIndex))
            } catch {
                failures.append("\(source.source.rawValue): \(error.localizedDescription)")
            }
        }
        return (candidates, builtInResult.passthrough, failures)
    }

    /// The regions the learned model decides about: the joined proposals, the ones that
    /// look like text or a table included, and the larger strokes of the page.
    static func regionCandidates(on page: PreparedPage, proposed: [DetectionCandidate]) -> [DetectionCandidate] {
        var regions = CandidateMerger.merge(proposed, exclusions: page.exclusions)
        for box in StrokeCandidateSource().boxes(pixels: page.pixels)
        where !regions.contains(where: { SecurityElementMerger.iou($0.box, box) >= StrokeCandidateSource.sameRegionOverlap })
            && !page.exclusions.barcodeBoxes.contains(where: { BuiltInVisionProvider.overlapFraction(box, $0) > CandidateMerger.exclusionOverlap }) {
            regions.append(DetectionCandidate(pageIndex: page.pageIndex, box: box, sources: [.stroke]))
        }
        return regions
    }

    func regionCandidates(on page: PreparedPage) async -> [DetectionCandidate] {
        Self.regionCandidates(on: page, proposed: await proposals(on: page).candidates)
    }

    private func detectOnPage(_ page: PreparedPage, model: RegionModel, classifier runClassifier: TwoStageClassifier) async -> PageResult {
        let (candidates, passthrough, failures) = await proposals(on: page)
        let examples = runClassifier.primary as? FeaturePrintClassifier
        let prints = examples?.featurePrints ?? VisionFeaturePrintProvider()
        var suggested: [RegionSuggestion] = []
        for candidate in Self.regionCandidates(on: page, proposed: candidates) {
            trace?(Self.event(.proposed, candidate))
            trace?(Self.event(.merged, candidate))
            let suggestedBefore = suggested.count
            defer { traceDecision(on: candidate, suggested.count > suggestedBefore ? suggested.last : nil) }
            guard let crop = PageCrop.crop(page.image, to: candidate.box),
                  let vector = try? await prints.featureVector(for: crop) else { continue }
            // The person's own decision about this very crop comes first. Merely similar
            // rejections do not count: distant ones once hid every element of a scan.
            let vote = examples?.vote(for: vector) ?? .unsure
            if vote.isExactMatch {
                if let kind = vote.kind {
                    suggested.append(.init(box: candidate.box, kind: kind, confidence: 1, source: "\(candidate.sourceLabel); kNN(exact)"))
                }
                continue
            }
            guard let best = model.bestKind(of: vector), best.probability >= RegionModel.suggestionThreshold else { continue }
            suggested.append(.init(box: candidate.box, kind: best.kind, confidence: best.probability, source: "\(candidate.sourceLabel); regions"))
        }
        let found = RegionSuggestion.oneBoxPerElement(suggested).map {
            SecurityElement(kind: $0.kind, pageIndex: page.pageIndex, boundingBox: $0.box, confidence: $0.confidence,
                            detectedByAI: true, reviewState: .pending, detectionSource: $0.source)
        }
        traceReported(found)
        return PageResult(elements: passthrough + found, sourceFailures: failures)
    }

    private func traceDecision(on candidate: DetectionCandidate, _ suggestion: RegionSuggestion?) {
        guard let trace else { return }
        var event = Self.event(suggestion == nil ? .discarded : .accepted, candidate)
        event.kind = suggestion?.kind
        event.decidedBy = suggestion?.source
        trace(event)
    }

    private func detectOnPage(_ page: PreparedPage, classifier runClassifier: TwoStageClassifier) async -> PageResult {
        if let regionModel { return await detectOnPage(page, model: regionModel, classifier: runClassifier) }
        let (candidates, passthrough, sourceFailures) = await proposals(on: page)
        let allMerged = CandidateMerger.merge(candidates, exclusions: page.exclusions)
        let kept = allMerged.compactMap { CandidateQualityFilter.filter($0, page: page) }
        let filteredCandidates = allMerged.count - kept.count
        if let trace {
            for candidate in candidates {
                trace(Self.event(.proposed, candidate))
                if !CandidateMerger.passesGates(candidate, exclusions: page.exclusions) { trace(Self.event(.gated, candidate)) }
            }
            for candidate in allMerged {
                trace(Self.event(.merged, candidate))
                if CandidateQualityFilter.filter(candidate, page: page) == nil { trace(Self.event(.filtered, candidate)) }
            }
        }
        let merged = Self.prioritized(kept)

        // Candidates without a secondary classifier cannot reach the Foundation Model.
        let withoutFoundationModel = TwoStageClassifier(primary: runClassifier.primary, secondary: nil,
                                                        minimumSupport: runClassifier.minimumSupport,
                                                        minimumMargin: runClassifier.minimumMargin)

        var result = passthrough
        for (rank, candidate) in merged.enumerated() {
            guard let crop = PageCrop.crop(page.image, to: candidate.box) else { continue }
            let effective = rank < foundationModelBudgetPerPage ? runClassifier : withoutFoundationModel
            let coverage = CandidateQualityFilter.textCoverage(of: candidate.box,
                                                               textBoxes: page.exclusions.textBoxes)
            let judgement = await effective.classify(crop: crop, hint: candidate.kindHint,
                                                     hintConfidence: candidate.hintConfidence,
                                                     textCoverage: coverage)
            if let trace {
                let vote = try? await runClassifier.primary.classify(crop: crop, hint: candidate.kindHint)
                var event = Self.event(judgement?.kind == nil ? .discarded : .accepted, candidate)
                event.kind = judgement?.kind ?? candidate.kindHint
                event.decidedBy = judgement.map { String(describing: $0.decidedBy) }
                event.voteKind = vote?.kind
                event.voteSupport = vote?.supportCount
                event.voteMargin = vote?.margin
                event.voteDistance = vote?.nearestDistance
                trace(event)
            }
            guard let judgement, let kind = judgement.kind else { continue }
            // For a hint-only decision `descriptionSK` is empty on purpose: no
            // judgement produced a verbal description, and inventing one would
            // put unreviewed text in front of the notary.
            result.append(SecurityElement(
                kind: kind, pageIndex: page.pageIndex, boundingBox: candidate.box,
                confidence: judgement.confidence, verbalDescription: judgement.descriptionSK,
                detectedByAI: true, reviewState: .pending,
                detectionSource: Self.sourceString(candidate: candidate, judgement: judgement)))
        }
        let reported = Self.suppressingNested(result)
        traceReported(reported)
        return PageResult(elements: reported, sourceFailures: sourceFailures,
                          filteredCandidates: filteredCandidates)
    }

    private func traceReported(_ elements: [SecurityElement]) {
        guard let trace else { return }
        for element in elements {
            trace(DetectionTraceEvent(stage: .reported, pageIndex: element.pageIndex, box: element.boundingBox,
                                      sources: element.detectionSource ?? "", kind: element.kind))
        }
    }

    private static func event(_ stage: DetectionTraceEvent.Stage, _ candidate: DetectionCandidate) -> DetectionTraceEvent {
        DetectionTraceEvent(stage: stage, pageIndex: candidate.pageIndex, box: candidate.box,
                            sources: candidate.sourceLabel, kind: candidate.kindHint)
    }

    /// Share of a finding's box inside another at which it counts as lying in it.
    static let nestedOverlap = 0.7
    /// Below this share of the larger box's area a nested finding of the same kind
    /// is a piece of it (ring text or the star of one stamp, 0.07 to 0.14 on the
    /// sample listina); at or above it the two are boxes of one element and the
    /// tighter one stays.
    static let pieceAreaShare = 0.25
    /// At or above this share of the larger box's area a nested finding of the
    /// same kind is a tighter box of the same element and stays (the 2026-12-09
    /// signature, 0.58). Between `pieceAreaShare` and this share it is a large
    /// piece (half a signature, 2026-12-10): the larger box stays, grown to hold
    /// both, so the reviewer never gets the piece instead of the whole element.
    static let tightBoxShare = 0.5
    /// A finding holding two or more findings of at least this share of its area
    /// is a box drawn around several elements (cord, seal and stamp of the sample
    /// listina, 0.21 to 0.47) and gives way to them.
    static let clusterPartShare = 0.2

    /// Reduces AI findings to one box per element, as the reviewer of the sample
    /// listina did by hand on 2026-12-09:
    /// - pieces of a finding of the same kind are dropped (three extra "Úradná
    ///   pečiatka" on fragments of one stamp);
    /// - of two boxes of one element the tighter stays when it fills at least
    ///   `tightBoxShare` of the larger, unless the larger holds several pieces of
    ///   its kind (a signature read as two words); a smaller piece merges into the
    ///   larger box (2026-12-10);
    /// - a box around several elements gives way to them, unless it is a binding
    ///   cord, which runs under the seals and stamps that fix it.
    /// Findings of different kinds otherwise stay, as do built-in passthrough elements.
    static func suppressingNested(_ input: [SecurityElement]) -> [SecurityElement] {
        var elements = input
        func area(_ e: SecurityElement) -> Double { max(e.boundingBox.width * e.boundingBox.height, 1e-9) }
        func lies(_ inner: SecurityElement, in outer: SecurityElement) -> Bool {
            BuiltInVisionProvider.overlapFraction(inner.boundingBox, outer.boundingBox) >= nestedOverlap
        }
        let ai = elements.indices.filter { elements[$0].detectedByAI }
        var dropped = Set<Int>()
        // Boxes around several elements first, so their parts are judged on their own.
        for outer in ai where elements[outer].kind != .bindingCord {
            let parts = ai.filter { inner in
                inner != outer && area(elements[inner]) < area(elements[outer]) &&
                    area(elements[inner]) >= clusterPartShare * area(elements[outer]) &&
                    lies(elements[inner], in: elements[outer])
            }
            // Pieces of one kind only are pieces of the outer element (a signature
            // read as two words); a box around several elements holds other kinds.
            if parts.count >= 2, parts.contains(where: { elements[$0].kind != elements[outer].kind }) {
                dropped.insert(outer)
            }
        }
        func sameKindParts(of outer: Int) -> Int {
            ai.filter { inner in
                inner != outer && elements[inner].kind == elements[outer].kind &&
                    area(elements[inner]) < area(elements[outer]) && lies(elements[inner], in: elements[outer])
            }.count
        }
        for inner in ai where !dropped.contains(inner) {
            for outer in ai where outer != inner && !dropped.contains(outer) {
                let (a, b) = (elements[inner], elements[outer])
                guard a.kind == b.kind, lies(a, in: b), area(a) <= area(b) else { continue }
                if area(a) == area(b) {
                    // Two boxes of the same size: the earlier one stays.
                    if outer < inner { dropped.insert(inner) }
                } else if area(a) < pieceAreaShare * area(b) || sameKindParts(of: outer) >= 2 {
                    // A small piece, or one of several pieces: the whole element stays.
                    dropped.insert(inner)
                } else if area(a) < tightBoxShare * area(b) {
                    // A large piece: merge it into the whole element's box.
                    elements[outer].boundingBox = Self.union(a.boundingBox, b.boundingBox)
                    elements[outer].confidence = max(a.confidence, b.confidence)
                    dropped.insert(inner)
                } else {
                    dropped.insert(outer)
                }
                if dropped.contains(inner) { break }
            }
        }
        return elements.indices.filter { !dropped.contains($0) }.map { elements[$0] }
    }

    static func union(_ a: NormalizedRect, _ b: NormalizedRect) -> NormalizedRect {
        let minX = min(a.x, b.x), minY = min(a.y, b.y)
        let maxX = max(a.x + a.width, b.x + b.width), maxY = max(a.y + a.height, b.y + b.height)
        return NormalizedRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Foundation Model budget order: hinted candidates first, then the ones more
    /// sources agreed on, then coloured ink, then the larger regions. Candidates that tie on all four
    /// are ordered by box origin (y then x) so the result is deterministic
    /// regardless of input order.
    static func prioritized(_ candidates: [DetectionCandidate]) -> [DetectionCandidate] {
        candidates.sorted { lhs, rhs in
            let lhsHinted = lhs.kindHint != nil
            let rhsHinted = rhs.kindHint != nil
            if lhsHinted != rhsHinted { return lhsHinted }
            if lhs.sources.count != rhs.sources.count { return lhs.sources.count > rhs.sources.count }
            // Coloured ink before other single-signal regions: a paraph is small
            // and lost the budget to scanner contours of the same page.
            let lhsInk = lhs.sources.contains(.ink)
            let rhsInk = rhs.sources.contains(.ink)
            if lhsInk != rhsInk { return lhsInk }
            let lhsArea = lhs.box.width * lhs.box.height
            let rhsArea = rhs.box.width * rhs.box.height
            if lhsArea != rhsArea { return lhsArea > rhsArea }
            if lhs.box.y != rhs.box.y { return lhs.box.y < rhs.box.y }
            return lhs.box.x < rhs.box.x
        }
    }

    /// Returns an examples-backed copy of a kNN classifier; any other classifier
    /// is returned unchanged.
    static func snapshot(of primary: any ElementClassifying) async -> any ElementClassifying {
        guard let knn = primary as? FeaturePrintClassifier else { return primary }
        return await knn.snapshot()
    }

    static func sourceString(candidate: DetectionCandidate, judgement: ElementJudgement) -> String {
        switch judgement.decidedBy {
        case .featurePrintKNN where judgement.isExactMatch: return "\(candidate.sourceLabel); kNN(exact)"
        case .featurePrintKNN: return "\(candidate.sourceLabel); kNN(n=\(judgement.supportCount))"
        case .foundationModel: return "\(candidate.sourceLabel); fm"
        case .builtInHint: return "\(candidate.sourceLabel); builtInHint"
        }
    }
}
