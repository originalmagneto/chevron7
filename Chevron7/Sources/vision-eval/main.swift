// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import AppKit
import PDFKit
import Chevron7Kit

// Usage: vision-eval <dataset-folder> [--builtin-only] [--no-fm] [--bank <dir>] [--iou 0.4] [--json] [--trace] [--learn <bank dir>] [--model <Detector.mlmodel>]
var args = Array(CommandLine.arguments.dropFirst())
guard let folderPath = args.first else {
    FileHandle.standardError.write("usage: vision-eval <dataset-folder> [--builtin-only] [--no-fm] [--bank <dir>] [--iou 0.4] [--json]\n".data(using: .utf8)!)
    exit(2)
}
args.removeFirst()
let builtinOnly = args.contains("--builtin-only")
let useFM = !args.contains("--no-fm")
let json = args.contains("--json")
var iou = 0.4
if let i = args.firstIndex(of: "--iou"), i + 1 < args.count, let v = Double(args[i + 1]) { iou = v }

// The example bank steers kNN, so an eval run must never silently inherit the
// user's live bank. Default to a fresh empty directory unless --bank says otherwise.
var bankDirectory = FileManager.default.temporaryDirectory
    .appendingPathComponent("vision-eval-bank-\(UUID().uuidString)", isDirectory: true)
if let i = args.firstIndex(of: "--bank"), i + 1 < args.count {
    bankDirectory = URL(fileURLWithPath: args[i + 1], isDirectory: true)
}

let folder = URL(fileURLWithPath: folderPath)
let annotationsURL = folder.appendingPathComponent("annotations.json")
let truth = try JSONDecoder().decode([CreateMLImageAnnotation].self, from: Data(contentsOf: annotationsURL))
let pageOrder = truth.map(\.image)

// Build one PDF page per image so the provider sees the same input as the app.
let document = PDFDocument()
var sizes: [String: CGSize] = [:]
for (index, name) in pageOrder.enumerated() {
    let source = folder.appendingPathComponent(name)
    guard let image = NSImage(contentsOf: source),
          let page = PDFPage(image: image) else { fatalError("cannot load \(name)") }
    guard let pixelSize = CreateMLExporter.imageSize(at: source) else { fatalError("cannot read pixel size for \(name)") }
    sizes[name] = pixelSize
    document.insert(page, at: index)
}

/// PDFDocument/PDFPage are not Sendable; wrap for the single async detect() call below.
struct UncheckedSendableBox<T>: @unchecked Sendable {
    let value: T
}

let bank = ExampleBank(directory: bankDirectory)
let bankLine = "bank: \(bankDirectory.path)"
if json {
    FileHandle.standardError.write("\(bankLine)\n".data(using: .utf8)!)
} else {
    print(bankLine)
}

let provider: any SecurityElementsProviding
if builtinOnly {
    provider = BuiltInVisionProvider()
} else {
    var learnedSource: LearnedCandidateSource?
    if let i = args.firstIndex(of: "--model"), i + 1 < args.count {
        let modelURL = URL(fileURLWithPath: args[i + 1])
        guard modelURL.pathExtension == "mlmodel" else {
            fatalError("pass Detector.mlmodel, not the compiled bundle (the audit id is the SHA-256 of the .mlmodel)")
        }
        let vnModel = try LearnedModelLoader.load(at: modelURL)
        let modelID = AttestationClauseGenerator.sha256Hex(of: try Data(contentsOf: modelURL))
        learnedSource = LearnedCandidateSource(modelID: modelID,
                                              predict: LearnedCandidateSource.coreMLPredictor(model: vnModel))
    }
    var layered = LayeredDetectionProvider.makeDefault(bank: bank, useFoundationModel: useFM,
                                                       learnedSource: learnedSource)
    // One JSON line per region and stage on standard error, to see where an element was lost.
    if args.contains("--trace") {
        layered.trace = { event in
            guard var line = try? JSONEncoder().encode(event) else { return }
            line.append(0x0A)
            FileHandle.standardError.write(line)
        }
    }
    // Learn from the reviewed pages of this folder, which must not hold the dataset's documents.
    if let i = args.firstIndex(of: "--learn"), i + 1 < args.count {
        let store = RegionModelStore(bank: ExampleBank(directory: URL(fileURLWithPath: args[i + 1], isDirectory: true)))
        let start = Date(), state = try await store.refresh()
        FileHandle.standardError.write("learned in \(Date().timeIntervalSince(start)) s: \(String(describing: state))\n".data(using: .utf8)!)
        guard let model = await store.active() else {
            FileHandle.standardError.write("no model proved itself on left-out documents\n".data(using: .utf8)!)
            exit(1)
        }
        layered = layered.withRegionModel(model)
    }
    provider = layered
}
let analyses = PDFAnalysisEngine().analyze(document: document).pageAnalyses

let documentBox = UncheckedSendableBox(value: document)
let start = Date()
var foundationModelCalls = 0
let predicted: [SecurityElement]
if let layered = provider as? LayeredDetectionProvider {
    let run = await layered.detectWithStats(in: documentBox.value, pageAnalyses: analyses)
    predicted = run.elements
    foundationModelCalls = run.stats.foundationModelCalls
} else {
    predicted = await provider.detect(in: documentBox.value, pageAnalyses: analyses)
}
let elapsed = Date().timeIntervalSince(start) * 1000

let perLabel = DetectionEvaluator.score(predicted: predicted, truth: truth, imageSizes: sizes, pageOrder: pageOrder, iouThreshold: iou)
let metrics = EvaluationMetrics(perLabel: perLabel,
                                meanMillisecondsPerPage: elapsed / Double(max(pageOrder.count, 1)),
                                pages: pageOrder.count,
                                foundationModelCalls: foundationModelCalls)

if json {
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(metrics), as: UTF8.self))
} else {
    print("provider: \(provider.providerName)")
    print(String(format: "pages: %d   mean ms/page: %.0f   fm calls: %d",
                 metrics.pages, metrics.meanMillisecondsPerPage, metrics.foundationModelCalls))
    func pad(_ s: String, _ width: Int) -> String { s.padding(toLength: max(s.count, width), withPad: " ", startingAt: 0) }
    print("\(pad("label", 22)) \(pad("TP", 5)) \(pad("FP", 5)) \(pad("FN", 5)) \(pad("P", 7)) \(pad("R", 7)) \(pad("F1", 7))")
    for (label, m) in perLabel.sorted(by: { $0.key < $1.key }) {
        let row = String(format: "%5d %5d %5d %7.2f %7.2f %7.2f", m.truePositives, m.falsePositives, m.falseNegatives, m.precision, m.recall, m.f1)
        print("\(pad(label, 22)) \(row)")
    }
}
