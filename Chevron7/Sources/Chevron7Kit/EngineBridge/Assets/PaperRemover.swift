// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CoreGraphics
import Foundation

/// Takes the paper away from a photographed or scanned signature. The paper is measured in
/// small squares, so a shadow or a warm lamp does not count as ink, and the ink keeps its colour.
public enum PaperRemover {
    /// Nil when the picture does not look like ink on lighter paper.
    public static func ink(from image: CGImage) -> CGImage? {
        guard var picture = RGBAPicture(image, longestSide: 1600, over: .white) else { return nil }
        let width = picture.width, height = picture.height
        let paper = Paper(picture)
        var alpha = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = paper.row(y)
            for x in 0..<width {
                let index = (y * width + x) * 4
                let background = row(x)
                // Ink takes light from at least one colour.
                var share: Float = 1
                for channel in 0..<3 {
                    let value = min(Float(picture.bytes[index + channel]) / max(background[channel], 1), 1)
                    share = min(share, value)
                    picture.bytes[index + channel] = UInt8(value * 255)
                }
                let t = min(max((1 - share - 0.16) / 0.3, 0), 1)
                alpha[y * width + x] = t * t * (3 - 2 * t)
            }
        }
        keepInk(&alpha, width: width, height: height)

        var left = width, right = -1, top = height, bottom = -1, inked = 0
        for y in 0..<height {
            for x in 0..<width where alpha[y * width + x] > 0.1 {
                inked += 1
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        let share = Double(inked) / Double(width * height)
        guard right >= left, bottom >= top, share > 0.0002, share < 0.5 else { return nil }
        for index in 0..<width * height {
            let opacity = alpha[index]
            for channel in 0..<3 {
                // What is left of the pixel without the white behind it, premultiplied.
                let value = Float(picture.bytes[index * 4 + channel]) / 255 - (1 - opacity)
                picture.bytes[index * 4 + channel] = UInt8(min(max(value, 0), opacity) * 255)
            }
            picture.bytes[index * 4 + 3] = UInt8(opacity * 255)
        }
        let air = max(4, (right - left) / 50)
        return picture.image()?.cropping(to: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
            .insetBy(dx: -CGFloat(air), dy: -CGFloat(air))
            .intersection(CGRect(x: 0, y: 0, width: width, height: height)))
    }

    /// Specks and the table around the sheet are not a signature.
    private static func keepInk(_ alpha: inout [Float], width: Int, height: Int) {
        var seen = [Bool](repeating: false, count: alpha.count)
        var stack: [Int] = []
        var edges: [[Int]] = []
        var kept = 0
        for start in alpha.indices where alpha[start] > 0.1 && !seen[start] {
            var part: [Int] = []
            var left = width, right = 0, top = height, bottom = 0
            seen[start] = true
            stack.append(start)
            while let index = stack.popLast() {
                part.append(index)
                let x = index % width, y = index / width
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                for ny in max(y - 1, 0)...min(y + 1, height - 1) {
                    for nx in max(x - 1, 0)...min(x + 1, width - 1) {
                        let next = ny * width + nx
                        if !seen[next], alpha[next] > 0.1 { seen[next] = true; stack.append(next) }
                    }
                }
            }
            let touchesEdge = left == 0 || top == 0 || right == width - 1 || bottom == height - 1
            if part.count < 10 {
                for index in part { alpha[index] = 0 }
            } else if touchesEdge, (right - left) * 2 > width || (bottom - top) * 2 > height {
                edges.append(part)
            } else {
                kept += part.count
            }
        }
        // A signature cut close to its ends also touches the edge. Then it is all there is.
        guard kept > 60 else { return }
        for part in edges { for index in part { alpha[index] = 0 } }
    }

    private struct Paper {
        let columns: Int, rows: Int, side: Int
        var tones: [SIMD3<Float>]

        init(_ picture: RGBAPicture) {
            side = max(8, max(picture.width, picture.height) / 24)
            columns = (picture.width + side - 1) / side
            rows = (picture.height + side - 1) / side
            tones = []
            for row in 0..<rows {
                for column in 0..<columns {
                    var values: [[UInt8]] = [[], [], []]
                    for y in stride(from: row * side, to: min((row + 1) * side, picture.height), by: 2) {
                        for x in stride(from: column * side, to: min((column + 1) * side, picture.width), by: 2) {
                            for channel in 0..<3 { values[channel].append(picture.bytes[(y * picture.width + x) * 4 + channel]) }
                        }
                    }
                    let light = values.map { list -> Float in
                        let sorted = list.sorted()
                        return sorted.isEmpty ? 255 : Float(sorted[sorted.count * 4 / 5])
                    }
                    tones.append(SIMD3(light[0], light[1], light[2]))
                }
            }
            // A square full of ink or outside the sheet says nothing about the paper.
            let usual = tones.sorted { $0.sum() < $1.sum() }[tones.count * 3 / 5]
            for index in tones.indices where tones[index].sum() < usual.sum() * 0.62 { tones[index] = usual }
        }

        /// Between the middles of the squares the paper changes smoothly.
        func row(_ y: Int) -> (Int) -> SIMD3<Float> {
            let v = min(max((Float(y) + 0.5) / Float(side) - 0.5, 0), Float(rows - 1))
            let top = Int(v), bottom = min(top + 1, rows - 1), down = v - Float(top)
            return { x in
                let u = min(max((Float(x) + 0.5) / Float(side) - 0.5, 0), Float(columns - 1))
                let left = Int(u), right = min(left + 1, columns - 1), across = u - Float(left)
                let above = tones[top * columns + left] * (1 - across) + tones[top * columns + right] * across
                let below = tones[bottom * columns + left] * (1 - across) + tones[bottom * columns + right] * across
                return above * (1 - down) + below * down
            }
        }
    }
}

/// Premultiplied RGBA pixels from the top left.
struct RGBAPicture {
    let width: Int
    let height: Int
    var bytes: [UInt8]

    init?(_ image: CGImage, longestSide: Int, over background: CGColor? = nil) {
        let scale = min(1, CGFloat(longestSide) / CGFloat(max(image.width, image.height, 1)))
        width = max(1, Int(CGFloat(image.width) * scale))
        height = max(1, Int(CGFloat(image.height) * scale))
        bytes = [UInt8](repeating: 0, count: width * height * 4)
        let area = CGRect(x: 0, y: 0, width: width, height: height)
        let (width, height) = (width, height)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = Self.context(buffer.baseAddress, width: width, height: height) else { return false }
            if let background {
                context.setFillColor(background)
                context.fill(area)
            }
            context.interpolationQuality = .high
            context.draw(image, in: area)
            return true
        }
        guard drawn else { return nil }
    }

    func image() -> CGImage? {
        var copy = bytes
        return copy.withUnsafeMutableBytes { Self.context($0.baseAddress, width: width, height: height)?.makeImage() }
    }

    private static func context(_ data: UnsafeMutableRawPointer?, width: Int, height: Int) -> CGContext? {
        CGColorSpace(name: CGColorSpace.sRGB).flatMap {
            CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: $0, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
    }
}
