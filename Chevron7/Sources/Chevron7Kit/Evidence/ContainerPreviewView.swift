// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import PDFKit
import SwiftUI

/// What the Quick Look extension shows, by the room it gets: the rundown in the narrow column
/// beside a selected file, the summary page and the pages of the PDFs in the Quick Look window.
/// The column can be widened while it shows a file, so the choice follows the width.
@MainActor
public final class ContainerPreviewView: NSView {
    private let preview: ContainerPreview
    private let name: String
    private(set) var rundown: NSView?
    private(set) var pages: PDFView?

    public init(preview: ContainerPreview, name: String, frame: NSRect) {
        self.preview = preview
        self.name = name
        super.init(frame: frame)
        chooseContent()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        chooseContent()
    }

    private func chooseContent() {
        guard bounds.width > 0 else { return }
        let isColumn = bounds.width < ContainerRundownView.widestColumn
        if isColumn, rundown == nil {
            let summary = preview.summary(name: name)
            rundown = fill(with: NSHostingView(rootView: ScrollView { ContainerRundownView(summary: summary) }))
        } else if !isColumn, pages == nil {
            let pdf = PDFView()
            pdf.autoScales = true
            pdf.displayMode = .singlePageContinuous
            pdf.document = PDFDocument(data: preview.renderedPDF(containerName: name))
            pages = fill(with: pdf)
        }
        rundown?.isHidden = !isColumn
        pages?.isHidden = isColumn
    }

    private func fill<Content: NSView>(with content: Content) -> Content {
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
        return content
    }
}
