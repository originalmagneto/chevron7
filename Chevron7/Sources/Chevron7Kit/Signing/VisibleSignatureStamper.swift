// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import PDFKit
import AppKit

/// Content of a PDF that drawing its pages again would leave out without a trace.
public enum VisualMarkObstacle: Equatable, Sendable {
    /// Text the reader sees only after opening a note or a comment.
    case comments
    case attachments

    private static let commentTypes: Set<String> = [
        "Text", "Highlight", "Underline", "StrikeOut", "Squiggly", "Caret",
        "Ink", "Square", "Circle", "Line", "Polygon", "PolyLine", "Stamp"
    ]

    public static func inspect(_ document: PDFDocument) -> VisualMarkObstacle? {
        if hasEmbeddedFiles(document) { return .attachments }
        for index in 0..<document.pageCount {
            for annotation in document.page(at: index)?.annotations ?? [] {
                let type = (annotation.type ?? "").trimmingCharacters(in: ["/"])
                if type == "FileAttachment" { return .attachments }
                let text = annotation.contents?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if commentTypes.contains(type), !text.isEmpty { return .comments }
            }
        }
        return nil
    }

    private static func hasEmbeddedFiles(_ document: PDFDocument) -> Bool {
        guard let catalog = document.documentRef?.catalog else { return false }
        var names: CGPDFDictionaryRef?
        var files: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "Names", &names), let names,
              CGPDFDictionaryGetDictionary(names, "EmbeddedFiles", &files), let files else { return false }
        var list: CGPDFArrayRef?
        for key in ["Names", "Kids"] where CGPDFDictionaryGetArray(files, key, &list) {
            if let list, CGPDFArrayGetCount(list) > 0 { return true }
        }
        return false
    }

    public var message: String {
        let loss = switch self {
        case .comments: "V PDF sú poznámky, ktorých text by sa vložením vizuálneho podpisu stratil."
        case .attachments: "V PDF sú priložené súbory, ktoré by sa vložením vizuálneho podpisu stratili."
        }
        return loss + " Podpíšte ho kartou vo formáte PAdES alebo bez vizuálneho podpisu."
    }
}

public enum VisualMarkError: LocalizedError, Equatable {
    case obstacle(VisualMarkObstacle)
    case unreadable
    case notDrawn
    case changedPage(Int)

    public var errorDescription: String? {
        switch self {
        case .obstacle(let obstacle): obstacle.message
        case .unreadable: "PDF sa nepodarilo otvoriť pre vloženie vizuálneho podpisu. Dokument nebol podpísaný."
        case .notDrawn: "Vizuálny podpis sa nepodarilo vložiť do PDF. Dokument nebol podpísaný."
        case .changedPage(let page):
            "Vložením vizuálneho podpisu by sa zmenil obsah strany \(page). Dokument nebol podpísaný. Podpíšte ho kartou vo formáte PAdES alebo bez vizuálneho podpisu."
        }
    }
}

/// Puts the visual signature into the page content of an unsigned PDF, for the formats where
/// the engine cannot draw it. The pages are drawn again together with filled fields and notes,
/// and the result must look like the source everywhere except under the mark.
public struct VisibleSignatureStamper: Sendable {
    public init() {}

    public struct StampData: Sendable {
        public var fullName: String
        public var timestamp: Date
        public var pageIndex: Int
        /// A fraction of the page as displayed, see `PDFCoordinateConverter.displayedRect`.
        public var normalizedRect: NormalizedRect
        public var artwork: VisualMarkArtwork
        public var rotationDegrees: Double
        public var certificateName: String?
        public var certificateQualification: String?
        public var timestampAuthorityName: String?
        public var layout: VisibleSignatureLayout

        public init(
            fullName: String,
            timestamp: Date,
            pageIndex: Int,
            normalizedRect: NormalizedRect,
            artwork: VisualMarkArtwork,
            rotationDegrees: Double = 0,
            certificateName: String? = nil,
            certificateQualification: String? = nil,
            timestampAuthorityName: String? = nil,
            layout: VisibleSignatureLayout = .detailed
        ) {
            self.fullName = fullName
            self.timestamp = timestamp
            self.pageIndex = pageIndex
            self.normalizedRect = normalizedRect
            self.artwork = artwork
            self.rotationDegrees = rotationDegrees
            self.certificateName = certificateName
            self.certificateQualification = certificateQualification
            self.timestampAuthorityName = timestampAuthorityName
            self.layout = layout
        }
    }

    public func stamped(_ data: Data, stamp: StampData, includeTimestamp: Bool) throws -> Data {
        guard let source = PDFDocument(data: data), !source.isLocked,
              source.page(at: stamp.pageIndex) != nil else { throw VisualMarkError.unreadable }
        if let obstacle = VisualMarkObstacle.inspect(source) { throw VisualMarkError.obstacle(obstacle) }

        let card = try card(for: stamp, includeTimestamp: includeTimestamp)
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw VisualMarkError.notDrawn }
        var markBounds = CGRect.null
        for index in 0..<source.pageCount {
            guard let page = source.page(at: index) else { throw VisualMarkError.unreadable }
            let crop = page.bounds(for: .cropBox)
            var box = CGRect(origin: .zero, size: Self.converter.displayedSize(of: crop, pageRotation: page.rotation))
            guard box.width > 0, box.height > 0 else { throw VisualMarkError.unreadable }
            context.beginPage(mediaBox: &box)
            context.saveGState()
            autoreleasepool { page.draw(with: .cropBox, to: context) }
            context.restoreGState()
            Self.copyWebLinks(of: page, crop: crop, size: box.size, to: context)
            if index == stamp.pageIndex {
                markBounds = Self.draw(card, stamp: stamp, pageSize: box.size, in: context)
            }
            context.endPage()
        }
        context.closePDF()

        let result = output as Data
        guard !markBounds.isEmpty, let written = PDFDocument(data: result),
              written.pageCount == source.pageCount else { throw VisualMarkError.notDrawn }
        for index in 0..<source.pageCount {
            guard let before = source.page(at: index), let after = written.page(at: index),
                  autoreleasepool(invoking: {
                      Self.looksTheSame(before, after, except: index == stamp.pageIndex ? markBounds : .null)
                  }) else {
                throw VisualMarkError.changedPage(index + 1)
            }
        }
        return result
    }

    private static let converter = PDFCoordinateConverter()

    private func card(for stamp: StampData, includeTimestamp: Bool) throws -> CGImage {
        let artwork = switch stamp.artwork {
        case .picture(let png): png
        case .nameAndTime:
            try VisibleSignatureRenderer.nameArtworkPNG(fullName: stamp.fullName, signingTime: stamp.timestamp)
        }
        let png = try VisibleSignatureRenderer().renderPNG(
            artworkPNG: artwork,
            content: VisibleSignatureCardContent(
                signerName: stamp.fullName,
                certificateName: stamp.certificateName,
                certificateQualification: stamp.certificateQualification,
                timestampAuthorityName: includeTimestamp ? stamp.timestampAuthorityName : nil),
            signingTime: stamp.timestamp,
            layout: stamp.layout)
        guard let image = NSBitmapImageRep(data: png)?.cgImage else { throw VisualMarkError.notDrawn }
        return image
    }

    /// Fits the card into its place and turns it around the centre, as the preview does.
    private static func draw(_ card: CGImage, stamp: StampData, pageSize: CGSize, in context: CGContext) -> CGRect {
        let place = stamp.normalizedRect
        let frame = CGRect(x: place.x * pageSize.width,
                           y: (1 - place.y - place.height) * pageSize.height,
                           width: place.width * pageSize.width, height: place.height * pageSize.height)
        guard frame.width > 0, frame.height > 0,
              frame.intersects(CGRect(origin: .zero, size: pageSize)) else { return .null }
        let fitted = VisibleSignatureRenderer.aspectFitRect(
            imageSize: CGSize(width: card.width, height: card.height), inside: frame)
        // The preview measures the angle clockwise, a PDF page counter-clockwise.
        let turn = CGAffineTransform(translationX: frame.midX, y: frame.midY)
            .rotated(by: -stamp.rotationDegrees * .pi / 180)
            .translatedBy(x: -frame.midX, y: -frame.midY)
        context.saveGState()
        context.concatenate(turn)
        context.interpolationQuality = .high
        context.draw(card, in: fitted)
        context.restoreGState()
        return fitted.applying(turn)
    }

    private static func copyWebLinks(of page: PDFPage, crop: CGRect, size: CGSize, to context: CGContext) {
        for annotation in page.annotations {
            guard let url = annotation.url ?? (annotation.action as? PDFActionURL)?.url else { continue }
            let shown = converter.displayedRect(converter.cropBoxLocalRect(annotation.bounds, cropBox: crop),
                                                cropBox: crop, pageRotation: page.rotation)
            context.setURL(url as CFURL, for: CGRect(
                x: shown.x * size.width, y: (1 - shown.y - shown.height) * size.height,
                width: shown.width * size.width, height: shown.height * size.height))
        }
    }

    /// Compares both pages as pictures, in colour because a pale highlight is hard to see in gray.
    /// The same glyph drawn twice may move by a fraction of a pixel, so a pixel counts only when
    /// its value is out of the range right around it in the other picture. A lost field or note
    /// differs in whole strokes.
    static func looksTheSame(_ before: PDFPage, _ after: PDFPage, except mark: CGRect) -> Bool {
        let crop = before.bounds(for: .cropBox)
        let size = converter.displayedSize(of: crop, pageRotation: before.rotation)
        let scale = 1000 / max(size.width, size.height)
        let width = max(Int(size.width * scale), 1), height = max(Int(size.height * scale), 1)
        guard let first = picture(before, .cropBox, scale, width, height),
              let second = picture(after, .mediaBox, scale, width, height) else { return false }
        let hidden = mark.isNull ? .null : mark.applying(.init(scaleX: scale, y: scale)).insetBy(dx: -2, dy: -2)
        return first.withUnsafeBufferPointer { first in
            second.withUnsafeBufferPointer { second in
                var changed = 0
                for y in 0..<height {
                    let row = CGFloat(height - 1 - y)
                    let covered = !hidden.isNull && row >= hidden.minY && row <= hidden.maxY
                    for x in 0..<width where !close(first, y * width + x, second, y * width + x) {
                        if covered, CGFloat(x) >= hidden.minX, CGFloat(x) <= hidden.maxX { continue }
                        if fits(first, x, y, around: second, width, height),
                           fits(second, x, y, around: first, width, height) { continue }
                        changed += 1
                        if changed > 8 { return false }
                    }
                }
                return true
            }
        }
    }

    private static func close(_ a: UnsafeBufferPointer<UInt8>, _ i: Int,
                              _ b: UnsafeBufferPointer<UInt8>, _ j: Int) -> Bool {
        abs(Int(a[i * 4]) - Int(b[j * 4])) <= 48
            && abs(Int(a[i * 4 + 1]) - Int(b[j * 4 + 1])) <= 48
            && abs(Int(a[i * 4 + 2]) - Int(b[j * 4 + 2])) <= 48
    }

    /// Between the lightest and the darkest value around the same place in the other picture.
    private static func fits(_ a: UnsafeBufferPointer<UInt8>, _ x: Int, _ y: Int,
                             around b: UnsafeBufferPointer<UInt8>, _ width: Int, _ height: Int) -> Bool {
        for channel in 0..<3 {
            var low = 255, high = 0
            for ny in max(y - 1, 0)...min(y + 1, height - 1) {
                for nx in max(x - 1, 0)...min(x + 1, width - 1) {
                    let value = Int(b[(ny * width + nx) * 4 + channel])
                    low = min(low, value)
                    high = max(high, value)
                }
            }
            let value = Int(a[(y * width + x) * 4 + channel])
            if value < low - 48 || value > high + 48 { return false }
        }
        return true
    }

    private static func picture(_ page: PDFPage, _ box: PDFDisplayBox, _ scale: CGFloat,
                                _ width: Int, _ height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.scaleBy(x: scale, y: scale)
            page.draw(with: box, to: context)
            return true
        }
        return drawn ? pixels : nil
    }
}
