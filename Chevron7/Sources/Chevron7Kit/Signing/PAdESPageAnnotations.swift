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
