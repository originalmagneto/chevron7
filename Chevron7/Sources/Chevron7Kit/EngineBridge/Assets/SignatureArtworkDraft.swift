// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CoreGraphics
import Foundation
import ImageIO
import PDFKit

/// A picture on its way to the library: shown to the person first, saved only after that.
public struct SignatureArtworkDraft: Sendable {
    /// Upright, without empty margins.
    public let original: CGImage
    /// Without the paper. Nil for a picture that is already transparent or has no paper.
    public let withoutPaper: CGImage?

    public static func pageCount(of data: Data) -> Int {
        data.starts(with: Data("%PDF".utf8)) ? PDFDocument(data: data)?.pageCount ?? 0 : 1
    }

    public init(data: Data, pageIndex: Int = 0) throws {
        let image = data.starts(with: Data("%PDF".utf8))
            ? try Self.page(pageIndex, of: data) : try Self.picture(data)
        guard let pixels = RGBAPicture(image, longestSide: 2400) else { throw SignatureAssetStoreError.unreadableArtwork }
        var left = pixels.width, right = -1, top = pixels.height, bottom = -1
        for y in 0..<pixels.height {
            for x in 0..<pixels.width where pixels.bytes[(y * pixels.width + x) * 4 + 3] > 8 {
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
        }
        guard right >= left, bottom >= top else { throw SignatureAssetStoreError.emptyArtwork }
        var clear = 0
        for y in top...bottom { for x in left...right where pixels.bytes[(y * pixels.width + x) * 4 + 3] < 128 { clear += 1 } }
        let area = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
        guard let cropped = pixels.image()?.cropping(to: area) else { throw SignatureAssetStoreError.unreadableArtwork }
        original = cropped
        withoutPaper = Double(clear) > Double(area.width * area.height) * 0.03 ? nil : PaperRemover.ink(from: cropped)
    }

    private static func picture(_ data: Data) throws -> CGImage {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2400,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw SignatureAssetStoreError.unreadableArtwork
        }
        return image
    }

    private static func page(_ index: Int, of data: Data) throws -> CGImage {
        guard let document = PDFDocument(data: data), let page = document.page(at: index) else {
            throw SignatureAssetStoreError.unavailablePDFPage
        }
        let size = PDFCoordinateConverter().displayedSize(of: page.bounds(for: .cropBox), pageRotation: page.rotation)
        guard size.width > 0, size.height > 0 else { throw SignatureAssetStoreError.emptyArtwork }
        let scale = min(4, 2400 / max(size.width, size.height))
        guard let context = CGContext(
            data: nil, width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SignatureAssetStoreError.unreadableArtwork
        }
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: context)
        guard let image = context.makeImage() else { throw SignatureAssetStoreError.unreadableArtwork }
        return image
    }
}

/// A signature drawn with the mouse or on the trackpad.
public struct SignatureInk: Equatable, Sendable {
    public static let color = CGColor(srgbRed: 0.05, green: 0.09, blue: 0.3, alpha: 1)
    public static let lineWidth: CGFloat = 3
    public private(set) var strokes: [[CGPoint]] = []

    public init() {}

    public var isEmpty: Bool { strokes.isEmpty }
    /// One dot is a slip of the finger, not a signature.
    public var isUsable: Bool {
        strokes.reduce(0) { total, stroke in
            total + zip(stroke, stroke.dropFirst()).reduce(0) { $0 + hypot($1.0.x - $1.1.x, $1.0.y - $1.1.y) }
        } > 40
    }

    public mutating func begin(at point: CGPoint) { strokes.append([point]) }
    public mutating func move(to point: CGPoint) {
        guard let last = strokes.last?.last else { return begin(at: point) }
        // Smaller steps are only the shaking of the hand.
        if hypot(point.x - last.x, point.y - last.y) >= 1.5 { strokes[strokes.count - 1].append(point) }
    }
    public mutating func undo() { _ = strokes.popLast() }
    public mutating func clear() { strokes = [] }

    /// Curves through the middles of the points, so a mouse does not leave corners.
    public var path: CGPath {
        let path = CGMutablePath()
        for stroke in strokes {
            guard let first = stroke.first, let last = stroke.last else { continue }
            path.move(to: first)
            for (from, to) in zip(stroke, stroke.dropFirst()) {
                path.addQuadCurve(to: CGPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2), control: from)
            }
            path.addLine(to: last)
        }
        return path
    }

    /// Transparent, cut to the ink. Points are measured from the top left.
    public func image(scale: CGFloat = 4) -> CGImage? {
        let area = path.boundingBox.insetBy(dx: -Self.lineWidth * 2, dy: -Self.lineWidth * 2)
        guard !isEmpty, !area.isNull, let context = CGContext(
            data: nil, width: Int((area.width * scale).rounded(.up)), height: Int((area.height * scale).rounded(.up)),
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -area.minX, y: -area.maxY)
        context.addPath(path)
        context.setStrokeColor(Self.color)
        context.setLineWidth(Self.lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.strokePath()
        return context.makeImage()
    }
}
