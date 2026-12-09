// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import CoreGraphics

/// Proposes regions of coloured ink: pen strokes, stamp impressions, seals and
/// cords, which a scanner keeps in colour while printed text is black.
///
/// It exists because the other sources lose exactly these regions. OCR reads a
/// blue signature or paraph as words (on the sample listina the reviewer's
/// signature box was 82 % OCR text, the paraph 64 %), so the text gate drops
/// every contour of it; and the built-in detector grows one coloured component
/// over a stamp, a signature and a seal that touch, so neither survives its shape
/// rules. Here the coloured pixels are split by hue family first (a red seal no
/// longer joins a violet stamp) and grouped at two bridge distances, the small one
/// keeping a stamp apart from the signature beside it and the large one joining
/// the letters of a paraph. Candidates only propose: the classifier decides.
public struct InkCandidateSource: CandidateSourcing {
    public var source: CandidateSource { .ink }

    /// Saturation and value window for coloured ink; paper tint and grey
    /// anti-aliasing around black text stay below the saturation floor.
    public var minimumSaturation = 0.25
    public var minimumValue = 0.15
    public var maximumValue = 0.96
    /// Bridge distances as a fraction of the page width: the coarse one groups an
    /// element, the fine one splits a group where one part dominates it.
    public var coarseBridgeRatio = 0.014
    public var fineBridgeRatio = 0.004
    /// A fine part is proposed on its own when it holds at least this share of its
    /// coarse group's pixels: a seal under the thin cord threaded through it, or a
    /// stamp beside a few cord twists, but not the strokes of one signature.
    public var dominantPartShare = 0.4
    /// A single-colour core counts inside a multi-colour group when it holds this
    /// share of the group's pixels; what is left outside the cores is proposed on
    /// its own when it holds `remainderShare` of them.
    public var coreShare = 0.15
    public var remainderShare = 0.1
    /// A group needs this many coloured pixels and a longer side of at least
    /// `minimumSideRatio` of the page width; smaller specks (a single cord twist)
    /// are noise that would only take a model call.
    public var minimumPixels = 40
    public var minimumSideRatio = 0.04
    /// A group whose pixels fill less than this share of the page is kept.
    public var maximumPageAreaRatio = 0.2

    public init() {}

    /// Hue families in degrees: red and pink, yellow to green, cyan to violet.
    enum HueFamily: CaseIterable { case red, green, blue }

    static func family(hue: Double) -> HueFamily {
        if hue < 30 || hue >= 320 { return .red }
        if hue < 170 { return .green }
        return .blue
    }

    public func candidates(pageImage: CGImage, pageIndex: Int) async throws -> [DetectionCandidate] {
        guard let pixels = PixelMap(cgImage: pageImage, targetWidth: pageImage.width) else { return [] }
        return candidates(pixels: pixels, pageIndex: pageIndex)
    }

    func candidates(pixels: PixelMap, pageIndex: Int) -> [DetectionCandidate] {
        let width = pixels.width, height = pixels.height
        var masks = [HueFamily: [Bool]]()
        for family in HueFamily.allCases { masks[family] = [Bool](repeating: false, count: width * height) }
        for y in 0..<height {
            for x in 0..<width {
                let (h, s, v) = pixels.hueSaturationValue(x: x, y: y)
                guard s >= minimumSaturation, v >= minimumValue, v <= maximumValue else { continue }
                masks[Self.family(hue: h)]![y * width + x] = true
            }
        }
        var anyColour = [Bool](repeating: false, count: width * height)
        for family in HueFamily.allCases {
            for (index, value) in masks[family]!.enumerated() where value { anyColour[index] = true }
        }
        let coarse = max(1, Int((Double(width) * coarseBridgeRatio).rounded()))
        let fine = max(1, Int((Double(width) * fineBridgeRatio).rounded()))
        var boxes: [GroupBox] = []
        // The tightest box of each single-colour element: the dominant fine part of a
        // family group when it has one (the seal without the cord threaded under
        // it), else the family group itself.
        var cores: [GroupBox] = []
        // Per hue family, so a red seal does not join the violet stamp over it; then
        // all colours together, because a tricolour cord is red and blue side by side.
        for family in HueFamily.allCases {
            let mask = masks[family]!
            guard mask.contains(true) else { continue }
            let groups = Self.groups(mask: mask, width: width, height: height, radius: coarse)
            boxes += groups.boxes
            var dominant = [Int: GroupBox]()
            for part in Self.groups(mask: mask, width: width, height: height, radius: fine).boxes {
                let ownerIndex = groups.labels[part.sampleIndex]
                let owner = groups.boxes[ownerIndex]
                if part != owner, Double(part.pixels) >= dominantPartShare * Double(owner.pixels) {
                    boxes.append(part)
                    if (dominant[ownerIndex]?.pixels ?? 0) < part.pixels { dominant[ownerIndex] = part }
                }
            }
            for (index, group) in groups.boxes.enumerated() { cores.append(dominant[index] ?? group) }
        }
        if anyColour.contains(true) {
            let groups = Self.groups(mask: anyColour, width: width, height: height, radius: coarse)
            boxes += groups.boxes
            boxes += Self.remainders(of: groups, mask: anyColour, width: width, cores: cores,
                                     coreShare: coreShare, remainderShare: remainderShare)
        }
        var result: [DetectionCandidate] = []
        var seen = Set<[Int]>()
        for box in boxes {
            let longer = max(box.maxX - box.minX + 1, box.maxY - box.minY + 1)
            guard box.pixels >= minimumPixels,
                  Double(longer) >= minimumSideRatio * Double(width),
                  Double(box.pixels) <= maximumPageAreaRatio * Double(width * height),
                  seen.insert([box.minX, box.minY, box.maxX, box.maxY]).inserted else { continue }
            let rect = CGRect(x: box.minX, y: box.minY,
                              width: box.maxX - box.minX + 1, height: box.maxY - box.minY + 1)
            result.append(DetectionCandidate(
                pageIndex: pageIndex,
                box: PageCrop.normalizedRect(fromPixelRect: rect, imageWidth: width, imageHeight: height),
                sources: [.ink]))
        }
        return result
    }

    /// For each multi-colour group that holds at least one substantial single-colour
    /// core, the box of its pixels outside every such core. A tricolour cord runs
    /// under a red seal and a violet stamp (sample listina): the seal and the stamp
    /// are cores, the red and blue twists above and below them are the cord.
    static func remainders(of groups: (boxes: [GroupBox], labels: [Int]), mask: [Bool], width: Int,
                           cores: [GroupBox], coreShare: Double, remainderShare: Double) -> [GroupBox] {
        var result: [GroupBox] = []
        for (index, group) in groups.boxes.enumerated() {
            let inside = cores.filter { core in
                groups.labels[core.sampleIndex] == index && core != group &&
                    Double(core.pixels) >= coreShare * Double(group.pixels)
            }
            guard !inside.isEmpty else { continue }
            var rest = GroupBox(minX: .max, minY: .max, maxX: -1, maxY: -1, pixels: 0, sampleIndex: -1)
            for y in group.minY...group.maxY {
                for x in group.minX...group.maxX {
                    let pixel = y * width + x
                    guard mask[pixel], groups.labels[pixel] == index,
                          !inside.contains(where: { x >= $0.minX && x <= $0.maxX && y >= $0.minY && y <= $0.maxY })
                    else { continue }
                    rest.pixels += 1
                    if rest.sampleIndex < 0 { rest.sampleIndex = pixel }
                    rest.minX = min(rest.minX, x); rest.maxX = max(rest.maxX, x)
                    rest.minY = min(rest.minY, y); rest.maxY = max(rest.maxY, y)
                }
            }
            if Double(rest.pixels) >= remainderShare * Double(group.pixels), rest != group { result.append(rest) }
        }
        return result
    }

    struct GroupBox: Equatable {
        var minX: Int, minY: Int, maxX: Int, maxY: Int, pixels: Int
        /// Index of one of the group's own mask pixels.
        var sampleIndex: Int
    }

    /// Groups the mask's pixels by a dilation of `radius`. Boxes hold only original
    /// mask pixels, never the bridge; `labels` maps a mask pixel to its box.
    static func groups(mask: [Bool], width: Int, height: Int,
                       radius: Int) -> (boxes: [GroupBox], labels: [Int]) {
        var bridged = mask
        for y in 0..<height {
            for x in 0..<width where mask[y * width + x] {
                for dy in -radius...radius {
                    let ny = y + dy
                    guard ny >= 0, ny < height else { continue }
                    let span = radius - abs(dy)
                    for nx in max(0, x - span)...min(width - 1, x + span) { bridged[ny * width + nx] = true }
                }
            }
        }
        var labels = [Int](repeating: -1, count: width * height)
        var boxes: [GroupBox] = []
        for component in ConnectedComponents.label(mask: bridged, width: width, height: height) {
            var box = GroupBox(minX: .max, minY: .max, maxX: -1, maxY: -1, pixels: 0, sampleIndex: -1)
            for point in component where mask[point.y * width + point.x] {
                let index = point.y * width + point.x
                labels[index] = boxes.count
                box.pixels += 1
                if box.sampleIndex < 0 { box.sampleIndex = index }
                box.minX = min(box.minX, point.x); box.maxX = max(box.maxX, point.x)
                box.minY = min(box.minY, point.y); box.maxY = max(box.maxY, point.y)
            }
            if box.pixels > 0 { boxes.append(box) }
        }
        return (boxes, labels)
    }
}
