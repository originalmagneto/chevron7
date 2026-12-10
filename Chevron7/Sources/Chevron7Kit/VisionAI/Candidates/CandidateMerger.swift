// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

typealias VisionExclusions = BuiltInVisionProvider.VisionExclusions

public enum CandidateMerger {
    public static let minAreaRatio = 0.0002
    public static let maxAreaRatio = 0.25
    public static let maxAspect = 18.0
    public static let exclusionOverlap = 0.3

    static func merge(_ candidates: [DetectionCandidate],
                      exclusions: VisionExclusions,
                      iouThreshold: Double = 0.5) -> [DetectionCandidate] {
        let gated = candidates.filter { passesGates($0, exclusions: exclusions) }
        var result: [DetectionCandidate] = []
        // Strongest hints first so the union keeps them.
        for candidate in gated.sorted(by: { ($0.hintConfidence ?? 0) > ($1.hintConfidence ?? 0) }) {
            if let index = result.firstIndex(where: {
                $0.pageIndex == candidate.pageIndex &&
                SecurityElementMerger.iou($0.box, candidate.box) > iouThreshold
            }) {
                result[index] = union(result[index], candidate)
            } else {
                result.append(candidate)
            }
        }
        return result
    }

    static func passesGates(_ c: DetectionCandidate, exclusions: VisionExclusions) -> Bool {
        let area = c.box.width * c.box.height
        guard area >= minAreaRatio, area <= maxAreaRatio else { return false }
        guard c.box.width > 0, c.box.height > 0 else { return false }
        let aspect = max(c.box.width / c.box.height, c.box.height / c.box.width)
        // Long physical binding candidates need classification, not a signature-shaped gate.
        let structuralSource = c.sources.contains(.contour) || c.sources.contains(.saliency)
        guard aspect <= (structuralSource ? 60 : maxAspect) else { return false }
        guard !isEdgeSliver(c.box) else { return false }
        // Built-in candidates were already screened against OCR text by BuiltInVisionProvider.
        if c.sources == [.builtIn] { return true }
        // Coloured ink is never printed text, but OCR reads a pen stroke as words:
        // the sample listina's signature box was 82 % OCR text. Barcodes still exclude.
        if c.sources.contains(.ink) {
            return !exclusions.barcodeBoxes.contains { BuiltInVisionProvider.overlapFraction(c.box, $0) > exclusionOverlap }
        }
        return !exclusions.overlapsTextOrBarcode(c.box, threshold: exclusionOverlap)
    }

    /// A box thinner than this share of the page that touches the page border.
    public static let edgeSliverThickness = 0.01
    static let edgeMargin = 0.01

    /// Scanner shadows along the page border come out of contour detection as
    /// slivers 4 or 5 px wide; on the sample listina they took 6 of the 12 model
    /// calls. A cord or strip is far thicker, so only thinness at the border counts.
    static func isEdgeSliver(_ box: NormalizedRect) -> Bool {
        let touchesEdge = box.x < edgeMargin || box.y < edgeMargin ||
            box.x + box.width > 1 - edgeMargin || box.y + box.height > 1 - edgeMargin
        return touchesEdge && min(box.width, box.height) < edgeSliverThickness
    }

    static func union(_ a: DetectionCandidate, _ b: DetectionCandidate) -> DetectionCandidate {
        let x0 = min(a.box.x, b.box.x), y0 = min(a.box.y, b.box.y)
        let x1 = max(a.box.x + a.box.width, b.box.x + b.box.width)
        let y1 = max(a.box.y + a.box.height, b.box.y + b.box.height)
        let stronger = (a.hintConfidence ?? -1) >= (b.hintConfidence ?? -1) ? a : b
        return DetectionCandidate(pageIndex: a.pageIndex,
                                  box: .init(x: x0, y: y0, width: x1 - x0, height: y1 - y0),
                                  sources: a.sources.union(b.sources),
                                  kindHint: stronger.kindHint ?? a.kindHint ?? b.kindHint,
                                  hintConfidence: stronger.hintConfidence ?? a.hintConfidence ?? b.hintConfidence)
    }
}
