// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

public enum ImageToPDFConverter {
    public static let supportedTypes: [UTType] = [.jpeg, .png, .tiff, .heic]

    public static func isSupportedImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let utType = CGImageSourceGetType(source) as String? else { return false }
        return supportedTypes.contains { $0.identifier == utType }
    }

    public static func pdf(fromImageData data: Data, dpi: CGFloat = 200) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let pageCount = CGImageSourceGetCount(source)
        guard pageCount > 0 else { return nil }
        if CGImageSourceGetType(source) as String? == UTType.tiff.identifier,
           !hasTIFFDirectories(data, count: pageCount) { return nil }

        let scale = dpi / 72.0
        var pageDatas: [Data] = []

        for index in 0..<pageCount {
            guard let image = CGImageSourceCreateImageAtIndex(
                source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
            ) else { return nil }
            let widthPt = ceil(CGFloat(image.width) / max(scale, 0.01))
            let heightPt = ceil(CGFloat(image.height) / max(scale, 0.01))
            var box = CGRect(x: 0, y: 0, width: widthPt, height: heightPt)

            let pdfData = NSMutableData()
            guard let consumer = CGDataConsumer(data: pdfData as CFMutableData),
                  let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
            ctx.beginPDFPage(nil)
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fill(box)
            ctx.interpolationQuality = .high
            ctx.draw(image, in: box)
            ctx.endPDFPage()
            ctx.closePDF()
            pageDatas.append(pdfData as Data)
        }

        return PDFAConverter.mergePageDatas(pageDatas)
    }

    // ImageIO can omit a broken TIFF directory from its reported frame count.
    // Follow only the top-level page links, bounded by the number of decoded frames.
    private static func hasTIFFDirectories(_ data: Data, count: Int) -> Bool {
        guard data.count >= 8, let order = data.first, order == 0x49 || order == 0x4D,
              data[data.startIndex + 1] == order else { return false }
        func read(at offset: Int, bytes: Int) -> Int? {
            guard offset <= data.count - bytes else { return nil }
            var value: UInt64 = 0
            for index in 0..<bytes {
                let position = order == 0x49 ? bytes - 1 - index : index
                value = (value << 8) | UInt64(data[data.startIndex + offset + position])
            }
            return Int(exactly: value)
        }

        let format = read(at: 2, bytes: 2)
        let big = format == 43
        guard format == 42 || (big && read(at: 4, bytes: 2) == 8 && read(at: 6, bytes: 2) == 0) else {
            return false
        }
        let linkSize = big ? 8 : 4
        let countSize = big ? 8 : 2
        let entrySize = big ? 20 : 12
        guard var offset = read(at: linkSize, bytes: linkSize) else { return false }
        for _ in 0..<count {
            guard offset >= 2 * linkSize, let entries = read(at: offset, bytes: countSize),
                  entries <= (data.count - offset - countSize) / entrySize,
                  let next = read(at: offset + countSize + entries * entrySize, bytes: linkSize) else {
                return false
            }
            offset = next
        }
        return offset == 0
    }
}
