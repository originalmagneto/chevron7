// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import PDFKit

/// Learns the `RegionModel` from the pages reviewed in full and keeps it beside the
/// example bank, so deleting the bank deletes it too. Nothing leaves this Mac.
///
/// A new model is used only after it proved itself on documents left out of its
/// training; otherwise detection goes on without one.
public actor RegionModelStore {
    /// Pages with an element, and documents, below which there is too little to learn from.
    public static let minimumPagesWithElements = 10
    public static let minimumDocuments = 4
    /// What a model must reach on left-out documents. The detection without a model
    /// reached 0.44 and 0.54 on the reviewed pages of 2026-12-29.
    public static let minimumRecall = 0.5
    public static let minimumPrecision = 0.6
    static let groups = 5
    /// Raise when the proposed regions or the feature prints change.
    static let version = 1

    public struct State: Codable, Sendable, Equatable {
        /// Identifies the reviewed pages this result belongs to.
        public var trainedOn: String
        public var pages: Int
        public var documents: Int
        /// Results on left-out documents; nil when there was too little to learn from.
        public var recall: Double?
        public var precision: Double?
        public var isActive: Bool
    }

    typealias PageReader = @Sendable (CGImage, [ReviewedPageBox], String) async throws -> PageRegions?

    /// macOS did not finish reading a page. What was read before stays cached.
    struct Stalled: Error {}

    private let bank: ExampleBank
    private let pageTimeout: Duration
    private let read: PageReader
    private var refreshing = false
    private var stalls = 0
    /// A stalled call cannot be cancelled and keeps its thread, so it is not repeated for ever.
    static let maximumStalls = 2

    public init(bank: ExampleBank) {
        self.init(bank: bank, pageTimeout: .seconds(180)) { try await Self.regions(on: $0, reviewed: $1, document: $2) }
    }

    init(bank: ExampleBank, pageTimeout: Duration, read: @escaping PageReader) {
        self.bank = bank
        self.pageTimeout = pageTimeout
        self.read = read
    }

    private func directory() async -> URL { await bank.directory.appendingPathComponent("regions", isDirectory: true) }

    public func state() async -> State? {
        try? JSONDecoder().decode(State.self, from: Data(contentsOf: await directory().appendingPathComponent("state.json")))
    }

    /// The last model that proved itself, or nil.
    public func active() async -> RegionModel? {
        try? PropertyListDecoder().decode(RegionModel.self, from: Data(contentsOf: await directory().appendingPathComponent("model.plist")))
    }

    /// Learns again when the reviewed pages changed since the last time.
    /// `progress` gets the pages read so far and all of them.
    @discardableResult
    public func refresh(progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> State? {
        guard !refreshing, stalls < Self.maximumStalls else { return nil }
        refreshing = true
        defer { refreshing = false }
        let pages = try await bank.reviewedPages().sorted { ($0.documentSHA256, $0.pageIndex) < ($1.documentSHA256, $1.pageIndex) }
        let key = Self.key(for: pages), folder = await directory()
        if let state = await state(), state.trainedOn == key { return state }
        var state = State(trainedOn: key, pages: pages.count, documents: Set(pages.map(\.documentSHA256)).count, isActive: false)
        var model: RegionModel?
        if Self.canLearn(from: pages) {
            var learned: [PageRegions] = []
            for (index, page) in pages.enumerated() {
                try Task.checkCancellation()
                progress?(index, pages.count)
                if let regions = try await regions(of: page, in: folder) { learned.append(regions) }
            }
            progress?(pages.count, pages.count)
            let result = Self.scoreOnLeftOutDocuments(learned)
            state.recall = result.recall
            state.precision = result.precision
            if result.recall >= Self.minimumRecall, result.precision >= Self.minimumPrecision {
                model = RegionModel.train(on: learned.flatMap(\.samples), trainedOn: key)
            }
        }
        // The bank may have been deleted meanwhile; its remains must not come back.
        guard try await !bank.reviewedPages().isEmpty else { return nil }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let modelURL = folder.appendingPathComponent("model.plist")
        if let model {
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(model).write(to: modelURL, options: .atomic)
        } else if FileManager.default.fileExists(atPath: modelURL.path) {
            try FileManager.default.removeItem(at: modelURL)
        }
        state.isActive = model != nil
        try JSONEncoder().encode(state).write(to: folder.appendingPathComponent("state.json"), options: .atomic)
        let current = Set(pages.map { Self.cacheName(for: $0) })
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "regions" && !current.contains(url.lastPathComponent) {
            try? FileManager.default.removeItem(at: url)
        }
        return state
    }

    public static func canLearn(from pages: [ReviewedBankPage]) -> Bool {
        pages.filter { !$0.boxes.isEmpty }.count >= minimumPagesWithElements
            && Set(pages.map(\.documentSHA256)).count >= minimumDocuments
    }

    static func key(for pages: [ReviewedBankPage]) -> String {
        var hash = SHA256()
        hash.update(data: Data("\(version)".utf8))
        for page in pages { hash.update(data: Data(cacheName(for: page).utf8)) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Changes with every new review of the page, so an older review is never reused.
    static func cacheName(for page: ReviewedBankPage) -> String {
        "\(page.documentSHA256)-p\(page.pageIndex)-\(Int(page.reviewedAt.timeIntervalSince1970))-v\(version).regions"
    }

    // MARK: - Regions of one reviewed page

    /// Everything the detection proposes on a reviewed page and the reviewed boxes, each
    /// with its feature print.
    struct PageRegions: Codable, Sendable {
        var document: String
        var proposed: [NormalizedRect]
        var proposedVectors: [FeatureVector]
        var reviewed: [ReviewedPageBox]
        var reviewedVectors: [FeatureVector]

        /// A proposal overlapping a reviewed box this much is an example of its kind.
        static let elementOverlap = 0.55
        /// Below this overlap it is background; what lies between teaches nothing.
        static let backgroundOverlap = 0.25

        var samples: [RegionModel.Sample] {
            var result = zip(reviewed, reviewedVectors).map { RegionModel.Sample(vector: $1.values, kind: $0.kind) }
            for (box, vector) in zip(proposed, proposedVectors) {
                let nearest = reviewed.map { (overlap: SecurityElementMerger.iou($0.box, box), kind: $0.kind) }.max { $0.overlap < $1.overlap }
                if let nearest, nearest.overlap >= Self.elementOverlap {
                    result.append(.init(vector: vector.values, kind: nearest.kind))
                } else if (nearest?.overlap ?? 0) < Self.backgroundOverlap {
                    result.append(.init(vector: vector.values, kind: nil))
                }
            }
            return result
        }
    }

    private func regions(of page: ReviewedBankPage, in folder: URL) async throws -> PageRegions? {
        let cache = folder.appendingPathComponent(Self.cacheName(for: page))
        if let data = try? Data(contentsOf: cache), let regions = try? PropertyListDecoder().decode(PageRegions.self, from: data) {
            return regions
        }
        let url = await bank.pagesDirectory.appendingPathComponent(page.pageImageFileName)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let regions = try await readInTime(image, page) else { return nil }
        // Deleted while it was being read: leave nothing of it behind.
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(regions).write(to: cache, options: .atomic)
        return regions
    }

    /// Vision waits for a system service without a limit of its own: on 2026-12-30 the
    /// Neural Engine compiler stopped answering and the learning stood still for good.
    private func readInTime(_ image: CGImage, _ page: ReviewedBankPage) async throws -> PageRegions? {
        let answer = OneShot<Result<PageRegions?, any Error>>()
        let read = read
        Task.detached(priority: .utility) {
            do { answer.resume(with: .success(.success(try await read(image, page.boxes, page.documentSHA256)))) }
            catch { answer.resume(with: .success(.failure(error))) }
        }
        guard let result = try? await answer.value(within: pageTimeout) else {
            stalls += 1
            throw Stalled()
        }
        return try result.get()
    }

    static func regions(on image: CGImage, reviewed: [ReviewedPageBox], document: String) async throws -> PageRegions? {
        let size = NSSize(width: image.width, height: image.height)
        guard let page = PDFPage(image: NSImage(cgImage: image, size: size)),
              let prepared = await LayeredDetectionProvider.prepare(page: page, pageIndex: 0,
                                                                    width: LayeredDetectionProvider.defaultRenderTargetWidth) else { return nil }
        let detection = LayeredDetectionProvider(classifier: TwoStageClassifier(primary: FeaturePrintClassifier(examples: []), secondary: nil))
        let proposed = await detection.regionCandidates(on: prepared).map(\.box)
        let prints = VisionFeaturePrintProvider()
        func vectors(_ boxes: [NormalizedRect]) async throws -> [(NormalizedRect, FeatureVector)] {
            var result: [(NormalizedRect, FeatureVector)] = []
            for box in boxes {
                guard let crop = PageCrop.crop(prepared.image, to: box) else { continue }
                result.append((box, try await prints.featureVector(for: crop)))
            }
            return result
        }
        let proposals = try await vectors(proposed), truth = try await vectors(reviewed.map(\.box))
        guard truth.count == reviewed.count else { return nil }
        return PageRegions(document: document, proposed: proposals.map(\.0), proposedVectors: proposals.map(\.1),
                           reviewed: reviewed, reviewedVectors: truth.map(\.1))
    }

    // MARK: - Proof on left-out documents

    static func scoreOnLeftOutDocuments(_ pages: [PageRegions]) -> (recall: Double, precision: Double) {
        let documents = Array(Set(pages.map(\.document))).sorted()
        var found = 0, wrong = 0
        let expected = pages.reduce(0) { $0 + $1.reviewed.count }
        for group in 0..<min(groups, documents.count) {
            let leftOut = Set(documents.enumerated().filter { $0.offset % groups == group }.map(\.element))
            guard let model = RegionModel.train(on: pages.filter { !leftOut.contains($0.document) }.flatMap(\.samples), trainedOn: "") else { continue }
            for page in pages where leftOut.contains(page.document) {
                let suggested = zip(page.proposed, page.proposedVectors).compactMap { box, vector -> RegionSuggestion? in
                    model.bestKind(of: vector).flatMap { $0.probability >= RegionModel.suggestionThreshold ? .init(box: box, kind: $0.kind, confidence: $0.probability) : nil }
                }
                var open = page.reviewed
                for suggestion in RegionSuggestion.oneBoxPerElement(suggested) {
                    if let index = open.firstIndex(where: { $0.kind == suggestion.kind && SecurityElementMerger.iou($0.box, suggestion.box) >= 0.4 }) {
                        open.remove(at: index); found += 1
                    } else { wrong += 1 }
                }
            }
        }
        return (Double(found) / Double(max(expected, 1)), Double(found) / Double(max(found + wrong, 1)))
    }
}

/// A region with its decided kind, before overlapping ones are reduced.
struct RegionSuggestion {
    var box: NormalizedRect
    var kind: SecurityElement.Kind
    var confidence: Double
    var source = ""

    /// Keeps the surest box of each element: a region has one kind, and a second box of
    /// that kind over it is the same element. A signature across a stamp stays.
    static func oneBoxPerElement(_ all: [RegionSuggestion]) -> [RegionSuggestion] {
        var kept: [RegionSuggestion] = []
        for (_, next) in all.enumerated().sorted(by: { ($1.element.confidence, $0.offset) < ($0.element.confidence, $1.offset) }) {
            let repeated = kept.contains { other in
                let overlap = SecurityElementMerger.iou(next.box, other.box)
                return overlap > 0.6 || (next.kind == other.kind && (overlap > 0.25
                    || BuiltInVisionProvider.overlapFraction(next.box, other.box) > 0.7
                    || BuiltInVisionProvider.overlapFraction(other.box, next.box) > 0.7))
            }
            if !repeated { kept.append(next) }
        }
        return kept
    }
}
