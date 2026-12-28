// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CoreGraphics
import Foundation
import PDFKit

/// Looks for an empty place for the visual signature on the page as the person sees it, so it
/// works for a scan as well as for text.
public struct BlankSpaceFinder {
    public struct Place: Equatable, Sendable {
        /// Crop-local, see `PDFCoordinateConverter`.
        public var rect: CGRect
        /// False when the page has no room and the mark lies over something.
        public var isFree: Bool
    }

    static let width: CGFloat = 220
    private static let narrower: [CGFloat] = [220, 185, 150]
    private static let margin: CGFloat = 28
    private static let gap: CGFloat = 12
    fileprivate static let cell = 4

    public init() {}

    public func place(on page: PDFPage, aspect: CGFloat) -> Place? {
        let converter = PDFCoordinateConverter()
        let crop = page.bounds(for: .cropBox)
        let size = converter.displayedSize(of: crop, pageRotation: page.rotation)
        guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite, aspect > 0 else { return nil }
        func local(_ shown: CGRect, free: Bool) -> Place {
            Place(rect: converter.cropBoxLocalRect(
                displayed: NormalizedRect(x: shown.minX / size.width, y: shown.minY / size.height,
                                          width: shown.width / size.width, height: shown.height / size.height),
                cropBox: crop, pageRotation: page.rotation), isFree: free)
        }
        let margin = min(Self.margin, size.width * 0.05, size.height * 0.05)
        let room = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
        let widest = min(room.width, room.height * aspect)

        if let map = InkMap(page: page, crop: crop, size: size, cell: Self.cell) {
            // Under the last line, on the right: where a person signs. The footer does not count.
            let bottom = map.lastInk(above: size.height * 0.92)
            for width in Self.narrower where width <= widest {
                let mark = CGSize(width: width, height: width / aspect)
                let goal = CGPoint(x: room.maxX - mark.width,
                                   y: min(bottom.map { $0 + Self.gap } ?? size.height * 0.72, room.maxY - mark.height))
                if let found = map.freeOrigin(for: mark, closestTo: goal, in: room) {
                    return local(CGRect(origin: found, size: mark), free: true)
                }
            }
        }
        let width = min(Self.width, widest)
        let height = width / aspect
        return local(CGRect(x: room.maxX - width, y: room.maxY - height, width: width, height: height), free: false)
    }
}

extension BlankSpaceFinder {
    /// Whether a place chosen in another document is empty here. `rect` is a fraction of the
    /// displayed page. True when the page cannot be read: the caller then has nothing to say.
    public func isFree(_ rect: NormalizedRect, on page: PDFPage) -> Bool {
        let crop = page.bounds(for: .cropBox)
        let size = PDFCoordinateConverter().displayedSize(of: crop, pageRotation: page.rotation)
        guard let map = InkMap(page: page, crop: crop, size: size, cell: Self.cell) else { return true }
        return map.isEmpty(CGRect(x: rect.x * size.width, y: rect.y * size.height,
                                  width: rect.width * size.width, height: rect.height * size.height))
    }
}

/// Which small squares of the displayed page hold something. Measured from the top left.
private struct InkMap {
    let columns: Int
    let rows: Int
    let cell: CGFloat
    /// Number of used squares above and to the left, for a constant-time look at any rectangle.
    private var sums: [Int32]
    private var lastRow: [Bool]

    init?(page: PDFPage, crop: CGRect, size: CGSize, cell pixels: Int) {
        // One pixel per point is enough to see a line of text, a huge page is made smaller.
        let scale = min(1, 1400 / max(size.width, size.height))
        let width = Int(size.width * scale), height = Int(size.height * scale)
        guard width > pixels, height > pixels else { return nil }
        var gray = [UInt8](repeating: 255, count: width * height)
        let drawn = gray.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: context)
            return true
        }
        guard drawn else { return nil }
        var histogram = [Int](repeating: 0, count: 256)
        for value in gray { histogram[Int(value)] += 1 }
        // The paper of a scan is rarely white: it is the most common light tone.
        let paper = (128..<256).max { histogram[$0] < histogram[$1] } ?? 255

        let columns = width / pixels, rows = height / pixels
        var used = [Bool](repeating: false, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                var ink = 0
                for y in row * pixels..<(row + 1) * pixels {
                    for x in column * pixels..<(column + 1) * pixels
                    where abs(Int(gray[y * width + x]) - paper) > 36 { ink += 1 }
                }
                // A single speck of dust in a scan is not content.
                used[row * columns + column] = ink >= 2
            }
        }
        let cell = CGFloat(pixels) / scale
        let converter = PDFCoordinateConverter()
        for annotation in page.annotations where annotation.shouldDisplay {
            // An empty form field draws nothing and is still taken.
            let place = converter.displayedRect(converter.cropBoxLocalRect(annotation.bounds, cropBox: crop),
                                                cropBox: crop, pageRotation: page.rotation)
            let left = max(Int(place.x * size.width / cell), 0), top = max(Int(place.y * size.height / cell), 0)
            let right = min(Int((place.x + place.width) * size.width / cell), columns - 1)
            let bottom = min(Int((place.y + place.height) * size.height / cell), rows - 1)
            guard left <= right, top <= bottom else { continue }
            for row in top...bottom { for column in left...right { used[row * columns + column] = true } }
        }
        var sums = [Int32](repeating: 0, count: (columns + 1) * (rows + 1))
        var lastRow = [Bool](repeating: false, count: rows)
        for row in 0..<rows {
            var line: Int32 = 0
            for column in 0..<columns {
                if used[row * columns + column] { line += 1; lastRow[row] = true }
                sums[(row + 1) * (columns + 1) + column + 1] = sums[row * (columns + 1) + column + 1] + line
            }
        }
        self.columns = columns
        self.rows = rows
        self.cell = cell
        self.sums = sums
        self.lastRow = lastRow
    }

    func lastInk(above limit: CGFloat) -> CGFloat? {
        let end = min(Int(limit / cell), rows)
        return (0..<end).last { lastRow[$0] }.map { CGFloat($0 + 1) * cell }
    }

    private func isEmpty(_ left: Int, _ top: Int, _ right: Int, _ bottom: Int) -> Bool {
        let line = columns + 1
        return sums[bottom * line + right] - sums[top * line + right]
            - sums[bottom * line + left] + sums[top * line + left] == 0
    }

    /// The squares fully inside; a line of text that only touches the edge does not count.
    func isEmpty(_ rect: CGRect) -> Bool {
        let left = max(Int((rect.minX / cell).rounded(.up)), 0), top = max(Int((rect.minY / cell).rounded(.up)), 0)
        let right = min(Int(rect.maxX / cell), columns), bottom = min(Int(rect.maxY / cell), rows)
        return left >= right || top >= bottom || isEmpty(left, top, right, bottom)
    }

    func freeOrigin(for size: CGSize, closestTo goal: CGPoint, in room: CGRect) -> CGPoint? {
        // One square of air on each side.
        let wide = Int((size.width / cell).rounded(.up)) + 2, high = Int((size.height / cell).rounded(.up)) + 2
        guard wide <= columns, high <= rows else { return nil }
        var best: (distance: CGFloat, origin: CGPoint)?
        for top in 0...(rows - high) {
            for left in 0...(columns - wide) {
                let origin = CGPoint(x: CGFloat(left + 1) * cell, y: CGFloat(top + 1) * cell)
                guard origin.x >= room.minX, origin.y >= room.minY,
                      origin.x + size.width <= room.maxX + 0.01, origin.y + size.height <= room.maxY + 0.01 else { continue }
                // Up is worse than down: above the last line belongs to the text.
                let dy = origin.y - goal.y
                let distance = abs(origin.x - goal.x) * 0.6 + (dy < 0 ? -dy * 1.5 : dy)
                if let best, distance >= best.distance { continue }
                if isEmpty(left, top, left + wide, top + high) { best = (distance, origin) }
            }
        }
        return best?.origin
    }
}
