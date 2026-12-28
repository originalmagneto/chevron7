// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Kit
import Foundation
@preconcurrency import QuickLookUI

/// Finder's preview of signed files. In the narrow column beside a selected file it is a
/// rundown (type, each signature with what it says about itself, the files); in the Quick Look
/// window it is the summary page followed by the pages of the PDFs. Sandboxed: it reads only
/// the file Quick Look hands it and reaches no network, so it never validates and says so; the
/// app does that.
@objc(Chevron7QuickLookPreview)
final class Chevron7QuickLookPreview: NSViewController, @preconcurrency QLPreviewingController {
    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: PreviewSummaryRenderer.pageSize))
        preferredContentSize = PreviewSummaryRenderer.pageSize
    }

    func preparePreviewOfFile(at url: URL) async throws {
        let name = url.lastPathComponent
        let preview = try await Task.detached(priority: .userInitiated) {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard let preview = ContainerPreview(container: data) ?? ContainerPreview(pdf: data, name: name) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return preview
        }.value
        view.subviews.forEach { $0.removeFromSuperview() }
        let content = ContainerPreviewView(preview: preview, name: name, frame: view.bounds)
        content.autoresizingMask = [.width, .height]
        view.addSubview(content)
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
