// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import CoreGraphics

/// Proposes regions of strokes larger than the page's printed letters: black pen
/// signatures, pale grey stamps and coloured marks alike.
///
/// The other sources lose black handwriting. OCR reads it as words, so the text gate
/// drops it, and a signature broken into short strokes never forms one contour (17 of
/// the 37 signatures missed on 2026-12-29 were proposed by no source). Here ruled lines
/// are removed, pieces clearly taller or wider than a printed letter are kept, and what
/// lies close together is joined at several distances. Printed headings pass too, so
/// these regions are worth proposing only where a `RegionModel` tells them apart.
struct StrokeCandidateSource {
    /// Brightness below which a pixel is ink: a dark pen, a lighter pen, a pale stamp.
    var brightnessLevels = [0.45, 0.62, 0.8]
    /// How many times taller than the page's median piece a stroke must be.
    var heightFactors = [1.8, 2.6]
    /// A lower piece counts when it is this many median heights wide.
    var widthFactor = 5.0
    /// Distances at which strokes are joined, as a share of the page width.
    var joinRatios = [0.006, 0.014, 0.026]
    /// A straight run at least this share of the page width is a ruled line.
    var ruledLineRatio = 0.09
    /// Boxes of one page overlapping at least this much are the same region.
    static let sameRegionOverlap = 0.8
    static let maximumPerPage = 60

    func boxes(pixels: PixelMap) -> [NormalizedRect] {
        let width = pixels.width, height = pixels.height
        guard width > 20, height > 20 else { return [] }
        var brightness = [Float](repeating: 1, count: width * height)
        var coloured = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let (_, s, v) = pixels.hueSaturationValue(x: x, y: y)
                brightness[y * width + x] = Float(v)
                coloured[y * width + x] = s >= 0.25 && v >= 0.15 && v <= 0.96
            }
        }
        var found: [CGRect] = []
        for level in brightnessLevels {
            var ink = (0..<(width * height)).map { coloured[$0] || brightness[$0] < Float(level) }
            Self.removeRuledLines(&ink, width: width, height: height,
                                  minimumRun: max(2, Int(ruledLineRatio * Double(width))))
            let pieces = Blobs(mask: ink, width: width, height: height)
            let heights = pieces.stats.filter { $0.height > 3 && $0.area > 8 }.map(\.height).sorted()
            let median = heights.isEmpty ? 8 : Double(heights[(heights.count - 1) / 2] + heights[heights.count / 2]) / 2
            for factor in heightFactors {
                let kept = pieces.stats.map { piece in
                    (Double(piece.height) >= factor * median || Double(piece.width) >= widthFactor * median) &&
                        Double(piece.width) < 0.5 * Double(width) && Double(piece.height) < 0.35 * Double(height)
                }
                guard kept.contains(true) else { continue }
                let strokes = pieces.labels.map { $0 >= 0 && kept[Int($0)] }
                let distance = Self.squaredDistance(to: strokes, width: width, height: height)
                for ratio in joinRatios {
                    let radius = max(1, Int(ratio * Double(width)))
                    let near = distance.map { $0 <= Int32(radius * radius) }
                    found += Blobs(mask: near, width: width, height: height, measuring: strokes).stats
                        .map(\.rect).filter { Self.isPlausible($0, width: width, height: height) }
                }
            }
        }
        var result: [NormalizedRect] = []
        // The position breaks ties, so the same page always gives the same regions.
        found.sort { ($1.width * $1.height, $0.minY, $0.minX) < ($0.width * $0.height, $1.minY, $1.minX) }
        for rect in found where result.count < Self.maximumPerPage {
            let box = PageCrop.normalizedRect(fromPixelRect: rect, imageWidth: width, imageHeight: height)
            if !result.contains(where: { SecurityElementMerger.iou($0, box) >= Self.sameRegionOverlap }) { result.append(box) }
        }
        return result
    }

    static func isPlausible(_ rect: CGRect, width: Int, height: Int) -> Bool {
        let w = rect.width, h = rect.height, page = CGFloat(width)
        return w >= 0.035 * page && h >= 0.018 * page && w * h <= 0.12 * page * CGFloat(height) && w / h <= 12 && h / w <= 8
    }

    /// Clears straight horizontal and vertical runs, one pixel of their edge included.
    static func removeRuledLines(_ mask: inout [Bool], width: Int, height: Int, minimumRun: Int) {
        var ruled = [Bool](repeating: false, count: mask.count)
        for y in 0..<height {
            var x = 0
            while x < width {
                guard mask[y * width + x] else { x += 1; continue }
                let start = x
                while x < width, mask[y * width + x] { x += 1 }
                guard x - start >= minimumRun else { continue }
                for row in max(0, y - 1)...min(height - 1, y + 1) { for column in start..<x { ruled[row * width + column] = true } }
            }
        }
        for x in 0..<width {
            var y = 0
            while y < height {
                guard mask[y * width + x] else { y += 1; continue }
                let start = y
                while y < height, mask[y * width + x] { y += 1 }
                guard y - start >= minimumRun else { continue }
                for row in start..<y { for column in max(0, x - 1)...min(width - 1, x + 1) { ruled[row * width + column] = true } }
            }
        }
        for index in mask.indices where ruled[index] { mask[index] = false }
    }

    /// Squared distance of every pixel to the nearest set pixel (Felzenszwalb and
    /// Huttenlocher), so joining at any radius costs one comparison per pixel.
    static func squaredDistance(to mask: [Bool], width: Int, height: Int) -> [Int32] {
        let far = width + height
        var columns = [Int](repeating: far, count: mask.count)
        for x in 0..<width {
            var last = far
            for y in 0..<height { last = mask[y * width + x] ? 0 : min(far, last + 1); columns[y * width + x] = last }
            last = far
            for y in stride(from: height - 1, through: 0, by: -1) {
                last = mask[y * width + x] ? 0 : min(far, last + 1)
                columns[y * width + x] = min(columns[y * width + x], last)
            }
        }
        var result = [Int32](repeating: 0, count: mask.count)
        var centre = [Int](repeating: 0, count: width), start = [Double](repeating: 0, count: width + 1)
        for y in 0..<height {
            let row = y * width
            func cost(_ x: Int) -> Int { columns[row + x] * columns[row + x] + x * x }
            var k = 0
            centre[0] = 0; start[0] = -.infinity; start[1] = .infinity
            for x in 1..<width {
                var border = Double(cost(x) - cost(centre[k])) / Double(2 * (x - centre[k]))
                while border <= start[k] {
                    k -= 1
                    border = Double(cost(x) - cost(centre[k])) / Double(2 * (x - centre[k]))
                }
                k += 1
                centre[k] = x; start[k] = border; start[k + 1] = .infinity
            }
            k = 0
            for x in 0..<width {
                while start[k + 1] < Double(x) { k += 1 }
                let dx = x - centre[k], dy = columns[row + centre[k]]
                result[row + x] = Int32(clamping: dx * dx + dy * dy)
            }
        }
        return result
    }
}

/// Pieces of a mask joined over all eight neighbours.
struct Blobs {
    struct Stats {
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1, area = 0
        var width: Int { maxX - minX + 1 }
        var height: Int { maxY - minY + 1 }
        var rect: CGRect { CGRect(x: minX, y: minY, width: width, height: height) }
    }

    /// Index into `stats` for each pixel, -1 outside the mask.
    private(set) var labels: [Int32]
    private(set) var stats: [Stats] = []

    /// `measuring` limits the sizes to its own pixels: strokes joined by a wide
    /// bridge keep their own tight box.
    init(mask: [Bool], width: Int, height: Int, measuring: [Bool]? = nil) {
        labels = [Int32](repeating: -1, count: mask.count)
        var stack: [Int] = []
        for seed in mask.indices where mask[seed] && labels[seed] < 0 {
            let label = Int32(stats.count)
            var piece = Stats()
            labels[seed] = label
            stack.append(seed)
            while let pixel = stack.popLast() {
                let x = pixel % width, y = pixel / width
                if measuring?[pixel] ?? true {
                    piece.area += 1
                    piece.minX = min(piece.minX, x); piece.maxX = max(piece.maxX, x)
                    piece.minY = min(piece.minY, y); piece.maxY = max(piece.maxY, y)
                }
                for ny in max(0, y - 1)...min(height - 1, y + 1) {
                    for nx in max(0, x - 1)...min(width - 1, x + 1) {
                        let next = ny * width + nx
                        if mask[next], labels[next] < 0 { labels[next] = label; stack.append(next) }
                    }
                }
            }
            stats.append(piece)
        }
    }
}
