// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CoreGraphics
import Foundation

/// Attach a widget to this page only. An indirect annotations array can be shared by pages.
enum PAdESPageAnnotations {
    private static let unreadable = PAdESError.signingFailed(
        "Zoznam poznámok na strane PDF sa nedá bezpečne upraviť. Použite podpisový modul Chevron7.")

    static func adding(_ widget: Int, to dictionary: String, pageIndex: Int, in data: Data) throws -> String {
        let insertion = "\(widget) 0 R "
        let key = #"/Annots(?=[\s\[\]<>/()%]|$)"#
        guard let match = dictionary.range(of: key, options: .regularExpression) else {
            // Escaped PDF names can spell Annots without a literal /Annots key.
            if dictionary.contains("#"), try annotationCount(on: pageIndex, in: data) != nil { throw unreadable }
            return PDFObjectScanner.augmentDictionary(dictionary, appending: "/Annots [\(widget) 0 R]")
        }
        let rest = dictionary[match.upperBound...]
        guard rest.range(of: key, options: .regularExpression) == nil,
              let count = try annotationCount(on: pageIndex, in: data) else { throw unreadable }

        var page = dictionary
        let value = rest.drop(while: { $0.isWhitespace })
        if value.first == "[" {
            page.insert(contentsOf: insertion, at: value.index(after: value.startIndex))
            return page
        }

        // Copy only the active list's references onto this page. Never search ahead for
        // another '[' or change the shared indirect object in an incremental revision.
        guard let reference = value.range(of: #"^[0-9]+\s+0\s+R(?=[\s<>/()%]|$)"#, options: .regularExpression),
              let number = Int(value[reference].prefix(while: { $0.isNumber })),
              let header = PDFObjectScanner.lastObjectHeader(number: number, in: data),
              // Do not guess which definition is active when a revision redefines the array.
              PDFObjectScanner.lastObjectHeader(number: number, in: data[..<header.lowerBound]) == nil,
              let end = data.range(of: Data("endobj".utf8), in: header.upperBound..<data.endIndex),
              let body = String(data: data[header.upperBound..<end.lowerBound], encoding: .ascii)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              body.first == "[", body.last == "]" else { throw unreadable }
        let entries = body.dropFirst().dropLast()
        let tokens = entries.split(whereSeparator: { $0.isWhitespace })
        guard tokens.count.isMultiple(of: 3), tokens.count / 3 == count else { throw unreadable }
        for index in stride(from: 0, to: tokens.count, by: 3) {
            guard let object = UInt32(tokens[index]), object > 0,
                  UInt16(tokens[index + 1]) != nil, tokens[index + 2] == "R" else { throw unreadable }
        }
        page.replaceSubrange(reference, with: "[\(insertion)\(entries)]")
        return page
    }

    private static let invalidPlacement = PAdESError.signingFailed(
        "Zobrazenie podpisu na vybranej strane PDF sa nepodarilo overiť. Použite podpisový modul Chevron7.")

    /// Resolve inherited boxes on the actual source page. PDFKit presents their intersection.
    static func widgetRect(for stamp: VisualStampSpec, in data: Data) throws -> CGRect {
        guard let source = CGDataProvider(data: data as CFData), let document = CGPDFDocument(source),
              (0..<document.numberOfPages).contains(stamp.pageIndex),
              let page = document.page(at: stamp.pageIndex + 1) else { throw invalidPlacement }
        return try requestedRect(for: stamp, in: page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox)),
                                 pageRotation: Int(page.rotationAngle))
    }

    private static func requestedRect(for stamp: VisualStampSpec, in box: CGRect, pageRotation: Int) throws -> CGRect {
        // Page rotation applies to the widget too. This writer cannot rotate the stamp independently.
        guard stamp.rotationDegrees.truncatingRemainder(dividingBy: 360) == 0,
              !box.isEmpty, !box.isInfinite else { throw invalidPlacement }
        let rect: CGRect
        if let explicit = stamp.pdfPageRect {
            // A hand-picked placement is crop-local. Never resize it or substitute the relative one.
            let minimum = PDFCoordinateConverter.minimumPlacementSize
            guard explicit.size.width >= minimum.width, explicit.size.height >= minimum.height else {
                throw invalidPlacement
            }
            rect = PDFCoordinateConverter().pageRect(explicit, in: box)
        } else {
            // Batches and conversion use a relative position on the target page.
            let r = stamp.normalizedRect
            guard r.x >= 0, r.y >= 0, r.width > 0, r.height > 0,
                  r.x + r.width <= 1, r.y + r.height <= 1 else { throw invalidPlacement }
            let converter = PDFCoordinateConverter()
            var local = converter.cropBoxLocalRect(displayed: r, cropBox: box, pageRotation: pageRotation)
            let sideways = pageRotation % 180 != 0
            local.size.width = max(local.width, sideways ? 30 : 90)
            local.size.height = max(local.height, sideways ? 90 : 30)
            rect = converter.pageRect(local, in: box)
        }
        guard rect.minX.isFinite, rect.minY.isFinite, rect.maxX.isFinite, rect.maxY.isFinite,
              box.contains(rect) else { throw invalidPlacement }
        return rect
    }

    /// Resolve the new signature from the draft PDF before invoking the signer.
    /// The scanner can fall back to another page or identify an unrelated annotations key.
    static func checkPlacement(of stamp: VisualStampSpec, byteRange: [Int], in draft: Data) throws {
        let index = stamp.pageIndex
        guard let source = CGDataProvider(data: draft as CFData), let document = CGPDFDocument(source),
              (0..<document.numberOfPages).contains(index), let page = document.page(at: index + 1),
              let dictionary = page.dictionary, let catalog = document.catalog else { throw invalidPlacement }
        try withExtendedLifetime((document, page)) {
            let visible = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
            let expected = try requestedRect(for: stamp, in: visible, pageRotation: Int(page.rotationAngle))
            var form: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
                  hasNewWidget(in: form, key: "Fields", byteRange: byteRange, visible: visible, expected: expected),
                  hasNewWidget(in: dictionary, key: "Annots", byteRange: byteRange, visible: visible, expected: expected) else {
                throw invalidPlacement
            }
        }
    }

    /// The writer inserts the same widget first in both arrays. Inspect only that entry.
    private static func hasNewWidget(in dictionary: CGPDFDictionaryRef, key: String,
                                     byteRange: [Int], visible: CGRect, expected: CGRect) -> Bool {
        var entries, ranges: CGPDFArrayRef?
        var widget, signature, appearance: CGPDFDictionaryRef?
        var subtype, fieldType: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetArray(dictionary, key, &entries), let entries, CGPDFArrayGetCount(entries) > 0,
              CGPDFArrayGetDictionary(entries, 0, &widget), let widget,
              CGPDFDictionaryGetName(widget, "Subtype", &subtype), let subtype, String(cString: subtype) == "Widget",
              CGPDFDictionaryGetName(widget, "FT", &fieldType), let fieldType, String(cString: fieldType) == "Sig",
              CGPDFDictionaryGetDictionary(widget, "AP", &appearance), let appearance,
              CGPDFDictionaryGetStream(appearance, "N", nil), matches(widget, expected: expected, within: visible),
              CGPDFDictionaryGetDictionary(widget, "V", &signature), let signature,
              CGPDFDictionaryGetArray(signature, "ByteRange", &ranges), let ranges,
              CGPDFArrayGetCount(ranges) == byteRange.count else { return false }
        return byteRange.enumerated().allSatisfy { position, expected in
            var value: CGPDFInteger = 0
            return CGPDFArrayGetInteger(ranges, position, &value) && value == expected
        }
    }

    private static func matches(_ widget: CGPDFDictionaryRef, expected: CGRect, within box: CGRect) -> Bool {
        var rect: CGPDFArrayRef?
        guard !box.isEmpty, CGPDFDictionaryGetArray(widget, "Rect", &rect), let rect,
              CGPDFArrayGetCount(rect) == 4 else { return false }
        var values = [CGPDFReal](repeating: 0, count: 4)
        for index in values.indices {
            guard CGPDFArrayGetNumber(rect, index, &values[index]) else { return false }
        }
        let bounds = CGRect(x: values[0], y: values[1], width: values[2] - values[0], height: values[3] - values[1])
        // The widget and appearance use the same hundredth-of-a-point precision.
        let tolerance = 0.01
        guard bounds.size.width > 0, bounds.size.height > 0,
              box.insetBy(dx: -tolerance, dy: -tolerance).contains(bounds) else { return false }
        let edges = [expected.minX, expected.minY, expected.maxX, expected.maxY]
        return zip(values, edges).allSatisfy { abs($0 - $1) <= tolerance }
    }

    /// Check the resolved array in the active revision before touching the page dictionary.
    private static func annotationCount(on index: Int, in data: Data) throws -> Int? {
        guard let source = CGDataProvider(data: data as CFData), let document = CGPDFDocument(source),
              (0..<document.numberOfPages).contains(index), let page = document.page(at: index + 1),
              let dictionary = page.dictionary else { throw unreadable }
        return try withExtendedLifetime((document, page)) {
            guard CGPDFDictionaryGetObject(dictionary, "Annots", nil) else { return nil }
            var array: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(dictionary, "Annots", &array), let array else { throw unreadable }
            let count = CGPDFArrayGetCount(array)
            for position in 0..<count {
                guard CGPDFArrayGetDictionary(array, position, nil) else { throw unreadable }
            }
            return count
        }
    }
}
