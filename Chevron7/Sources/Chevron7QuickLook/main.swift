// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation
@preconcurrency import QuickLookUI
import UniformTypeIdentifiers

/// Finder's Quick Look for signed files: a summary page (type, each signature with what it says
/// about itself, the files, a calm "Neoverené" note) followed by the pages of the PDFs.
/// Data-based and sandboxed: it reads only the file Quick Look hands it and reaches no network,
/// so it never validates; the app does that.
@objc(Chevron7QuickLookPreview)
final class Chevron7QuickLookPreview: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let name = url.lastPathComponent
        guard let preview = ContainerPreview(container: data) ?? ContainerPreview(pdf: data, name: name) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let pdf = preview.renderedPDF(containerName: name)
        return QLPreviewReply(dataOfContentType: .pdf, contentSize: PreviewSummaryRenderer.pageSize) { _ in pdf }
    }
}

// The appex entry point lives in Foundation but is not surfaced to Swift (see the Safari
// extension handler).
// It stands in for main and takes main's argc and argv. Called without them it
// reads whatever the registers hold; a test action extension declared that way
// trapped at launch.
@_silgen_name("NSExtensionMain")
func NSExtensionMain(_ argc: Int32, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> Int32

exit(NSExtensionMain(CommandLine.argc, CommandLine.unsafeArgv))
