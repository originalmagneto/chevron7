// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation
@preconcurrency import QuickLookUI
import UniformTypeIdentifiers

/// Finder's Quick Look for ASiC-E containers: a summary page (files, what each signature says
/// about itself, "Neoverené") followed by the pages of the PDFs inside. Data-based and
/// sandboxed: it reads only the file Quick Look hands it and reaches no network, so it never
/// validates; the app does that.
@objc(Chevron7QuickLookPreview)
final class Chevron7QuickLookPreview: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        let url = request.fileURL
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let preview = ContainerPreview(container: data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let pdf = preview.renderedPDF(containerName: url.lastPathComponent)
        return QLPreviewReply(dataOfContentType: .pdf, contentSize: CGSize(width: 595, height: 842)) { _ in pdf }
    }
}

// The appex entry point lives in Foundation but is not surfaced to Swift (see the Safari
// extension handler).
@_silgen_name("NSExtensionMain")
func NSExtensionMain() -> Int32

exit(NSExtensionMain())
