// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Chevron7Kit
import UniformTypeIdentifiers

/// Resolves the file a drop came from.
///
/// SwiftUI's `onDrop(of:)` hands over a provider that registers only the first
/// declared type the drag matches (`com.adobe.pdf` for a PDF from Finder), never
/// `public.file-url`, even with `.fileURL` in the list, so asking for the file URL
/// fails and reading the drop as bytes loses both the location and the name: the
/// signed output then went to a temporary directory under a generated name.
/// Asking for the document's own type in place returns the original file.
enum DroppedFileURL {
    /// Start every load before the drop handler returns. A slow provider must
    /// neither reorder the selection nor cause a partial batch.
    @MainActor
    static func loadSelection(_ providers: [NSItemProvider],
                              completion: @escaping @MainActor ([URL]?) -> Void) {
        guard !providers.isEmpty else { return completion(nil) }
        let count = providers.count
        let (results, pending) = AsyncStream<(Int, URL?)>.makeStream()
        for (index, provider) in providers.enumerated() {
            loadDocument(from: provider) { url in
                pending.yield((index, url))
            }
        }
        Task { @MainActor in
            var urls = [URL?](repeating: nil, count: count)
            for await (index, url) in results.prefix(count) {
                urls[index] = url
            }
            let loaded = urls.compactMap { $0 }
            completion(loaded.count == count ? loaded : nil)
        }
    }

    // A provider without an original file gives us a temporary source. Only
    // these copies should use the app's Output folder even when writable.
    private static let stagingDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("Chevron7-Signing", isDirectory: true)

    static func isStagedCopy(_ url: URL) -> Bool {
        url.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL
            == stagingDirectory.standardizedFileURL
    }

    static var supportedTypes: [UTType] { ContainerFileTypes.documents + ImageToPDFConverter.supportedTypes }

    @MainActor
    private static func loadDocument(from provider: NSItemProvider,
                                     completion: @escaping @Sendable (URL?) -> Void) {
        guard let type = supportedTypes.first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) })
        else { return completion(nil) }
        let name = pdfName(suggested: provider.suggestedName)
        let isImage = type.conforms(to: .image)
        let loadBytes: @MainActor @Sendable () -> Void = {
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                guard let data, !data.isEmpty else { return completion(nil) }
                let bytes = isImage ? ImageToPDFConverter.pdf(fromImageData: data) : data
                let filename = isImage || type == .pdf
                    ? name : (name as NSString).deletingPathExtension + ".asice"
                guard let bytes, let url = temporaryFile(named: filename, in: stagingDirectory) else { return completion(nil) }
                do {
                    try bytes.write(to: url)
                    completion(url)
                } catch {
                    completion(nil)
                }
            }
        }
        if isImage { return loadBytes() }
        load(from: provider, typeIdentifier: type.identifier, temporaryDirectory: stagingDirectory) { url in
            if let url { completion(url) } else { Task { @MainActor in loadBytes() } }
        }
    }

    /// Calls `completion` with the original file when the source opens it in place,
    /// with a copy under the document's own name when the source hands over a file
    /// that disappears once the callback returns (a file promise, another app's
    /// copy), or with nil when the provider carries no file of that type.
    static func load(from provider: NSItemProvider,
                     typeIdentifier: String,
                     temporaryDirectory: URL = FileManager.default.temporaryDirectory,
                     completion: @escaping @Sendable (URL?) -> Void) {
        guard provider.hasItemConformingToTypeIdentifier(typeIdentifier) else {
            completion(nil)
            return
        }
        _ = provider.loadInPlaceFileRepresentation(forTypeIdentifier: typeIdentifier) { url, isInPlace, _ in
            guard let url, url.isFileURL else {
                completion(nil)
                return
            }
            completion(isInPlace ? url : keepCopy(of: url, in: temporaryDirectory))
        }
    }

    /// A unique temporary file that carries `name`, for a drop that has no file of
    /// its own to point at.
    static func temporaryFile(named name: String,
                              in temporaryDirectory: URL = FileManager.default.temporaryDirectory) -> URL? {
        let folder = temporaryDirectory
            .appendingPathComponent("dropped-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        return folder.appendingPathComponent(name)
    }

    /// The PDF name for a drop that carries only bytes: the source's suggested
    /// name when it gives one, else "dokument".
    static func pdfName(suggested: String?) -> String {
        let stem = suggested
            .map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        return "\(stem ?? "dokument").pdf"
    }

    private static func keepCopy(of url: URL, in temporaryDirectory: URL) -> URL? {
        guard let destination = temporaryFile(named: url.lastPathComponent, in: temporaryDirectory) else {
            return nil
        }
        do {
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            return nil
        }
    }
}
