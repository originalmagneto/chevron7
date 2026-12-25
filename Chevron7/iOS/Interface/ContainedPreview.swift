import Foundation
import ImageIO
import UniformTypeIdentifiers

/// PDF gets the same safety check as an opened file. Everything else is a plain picture or text.
enum ContainedPreview: Sendable {
    case pdf(Data, signatures: Int), image(CGImage), text([String])
    enum Failure: Error { case unsupported }

    init(_ file: SignedContainer.File) throws {
        let type = UTType(filenameExtension: (file.title as NSString).pathExtension) ?? .data
        if file.data.starts(with: Data("%PDF-".utf8)) {
            self = .pdf(file.data, signatures: try PDFReview.prepare(file.data).inspection.count)
        } else if [UTType.png, .jpeg, .heic, .tiff].contains(where: type.conforms) {
            let limits = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 3000,
                          kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
            guard let source = CGImageSourceCreateWithData(file.data as CFData, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, limits) else { throw Failure.unsupported }
            self = .image(image)
        } else if type.conforms(to: .plainText) || type.conforms(to: .xml) || Self.isForm(file.title),
                  file.data.count <= 512 * 1024, let text = String(data: file.data, encoding: .utf8) {
            self = .text(Self.parts(text))
        } else { throw Failure.unsupported }
    }

    /// A form can have thousands of lines. One text that tall is drawn empty and VoiceOver waits for all of it.
    private static func parts(_ text: String) -> [String] {
        var parts: [String] = [], part: [Substring] = [], size = 0
        for var line in text.split(separator: "\n", omittingEmptySubsequences: false).flatMap({ $0.split(separator: "\r\n", omittingEmptySubsequences: false) }) {
            repeat {
                let piece = line.prefix(1500)
                line = line.dropFirst(piece.count)
                if part.count == 20 || size + piece.count > 1500, !part.isEmpty {
                    parts.append(part.joined(separator: "\n"))
                    (part, size) = ([], 0)
                }
                part.append(piece)
                size += piece.count
            } while !line.isEmpty
        }
        return parts + [part.joined(separator: "\n")]
    }

    /// Nobody may sign here what this phone cannot show.
    static func restriction(_ container: SignedContainer) -> Restriction? {
        for file in container.files {
            let shown = autoreleasepool { (try? ContainedPreview(file)) != nil }
            if !shown { return Restriction(.hidden, "Súbor „\(file.title)“ sa tu nedá zobraziť. Podpis doň pridáte v Chevron7 na Macu.") }
        }
        return nil
    }

    static func isForm(_ name: String) -> Bool { ["xdcf", "xdc"].contains((name as NSString).pathExtension.lowercased()) }

    static func symbol(_ name: String) -> String {
        guard let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return "doc" }
        return type.conforms(to: .image) ? "photo" : type.conforms(to: .pdf) ? "doc.richtext" : "doc.text"
    }
}
