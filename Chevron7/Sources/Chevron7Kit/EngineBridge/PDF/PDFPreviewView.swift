// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import PDFKit
import SwiftUI

public struct PDFPreviewView: NSViewRepresentable {
    public var url: URL
    @Binding public var placement: VisibleSignaturePlacement?
    public var cardPreview: NSImage?
    var preloadDocument: PDFDocument?
    /// A new value scrolls to the placement once, so a mark on the last page is seen at once.
    var revealRequest = 0

    @MainActor
    public final class Coordinator: NSObject {
        var loadedURL: URL?
        var revealed = 0
        weak var overlay: PDFPlacementOverlayView?
        weak var pdfView: PDFView?
        var placementBinding: Binding<VisibleSignaturePlacement?>?

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        @objc func refreshOverlay() {
            overlay?.refresh()
        }

        func observe(_ pdfView: PDFView) {
            NotificationCenter.default.removeObserver(self)
            self.pdfView = pdfView
            let center = NotificationCenter.default
            center.addObserver(self, selector: #selector(refreshOverlay), name: .PDFViewScaleChanged, object: pdfView)
            center.addObserver(self, selector: #selector(refreshOverlay), name: .PDFViewPageChanged, object: pdfView)
            center.addObserver(self, selector: #selector(refreshOverlay), name: .PDFViewDocumentChanged, object: pdfView)
            attachScrollObservers(on: pdfView)
        }

        func attachScrollObservers(on pdfView: PDFView) {
            let center = NotificationCenter.default
            if let scroll = pdfView.subviews.compactMap({ $0 as? NSScrollView }).first {
                let clip = scroll.contentView
                clip.postsBoundsChangedNotifications = true
                center.addObserver(self, selector: #selector(refreshOverlay),
                                   name: NSView.boundsDidChangeNotification, object: clip)
                if let documentView = scroll.documentView {
                    documentView.postsFrameChangedNotifications = true
                    center.addObserver(self, selector: #selector(refreshOverlay),
                                       name: NSView.frameDidChangeNotification, object: documentView)
                }
            } else if let documentView = pdfView.documentView {
                documentView.postsBoundsChangedNotifications = true
                documentView.postsFrameChangedNotifications = true
                center.addObserver(self, selector: #selector(refreshOverlay),
                                   name: NSView.boundsDidChangeNotification, object: documentView)
                center.addObserver(self, selector: #selector(refreshOverlay),
                                   name: NSView.frameDidChangeNotification, object: documentView)
            }
        }
    }

    public init(url: URL, placement: Binding<VisibleSignaturePlacement?>, cardPreview: NSImage?) {
        self.url = url
        self._placement = placement
        self.cardPreview = cardPreview
        self.preloadDocument = nil
    }

    public init(document: PDFDocument, placement: Binding<VisibleSignaturePlacement?>, cardPreview: NSImage?,
                revealRequest: Int = 0) {
        self.revealRequest = revealRequest
        self.url = URL(fileURLWithPath: "/dev/null")
        self._placement = placement
        self.cardPreview = cardPreview
        self.preloadDocument = document
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeNSView(context: Context) -> PDFPreviewContainerView {
        let view = PDFPreviewContainerView()
        view.pdfView.autoScales = true
        view.overlay.onPlacementChange = { [weak coordinator = context.coordinator] placement in
            coordinator?.placementBinding?.wrappedValue = placement
        }
        context.coordinator.overlay = view.overlay
        context.coordinator.observe(view.pdfView)
        return view
    }

    public func updateNSView(_ nsView: PDFPreviewContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.placementBinding = _placement
        if coordinator.loadedURL != url {
            nsView.pdfView.document = preloadDocument ?? PDFDocument(url: url)
            coordinator.loadedURL = url
            coordinator.observe(nsView.pdfView)
        } else if let preloadDocument, nsView.pdfView.document !== preloadDocument {
            // Another document of the queue in the same window.
            Self.forgetPendingPageChange(in: nsView.pdfView)
            nsView.pdfView.document = preloadDocument
            coordinator.revealed = 0
            coordinator.observe(nsView.pdfView)
        }
        nsView.overlay.placement = placement
        nsView.overlay.cardPreview = cardPreview
        nsView.overlay.refresh()
        if coordinator.revealed != revealRequest {
            guard let placement, let page = nsView.pdfView.document?.page(at: placement.pageIndex) else { return }
            coordinator.revealed = revealRequest
            // After the layout pass: a document just set has no sizes to scroll by yet.
            DispatchQueue.main.async { [weak nsView] in
                guard let nsView else { return }
                nsView.reveal(placement, on: page)
            }
        }
    }

    public static func dismantleNSView(_ nsView: PDFPreviewContainerView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        forgetPendingPageChange(in: nsView.pdfView)
        nsView.pdfView.document = nil
    }

    /// After a scroll PDFKit announces the new page to VoiceOver with a delay, by its number.
    /// When the document is replaced in the meantime by a shorter one, that raises an exception.
    private static func forgetPendingPageChange(in pdfView: PDFView) {
        NSObject.cancelPreviousPerformRequests(withTarget: pdfView)
    }
}

public final class PDFPreviewContainerView: NSView {
    /// Shows the place with some of the page around it.
    func reveal(_ placement: VisibleSignaturePlacement, on page: PDFPage) {
        let crop = page.bounds(for: .cropBox)
        let place = PDFCoordinateConverter().pageRect(placement.pageRect, in: crop)
        pdfView.layoutDocumentView()
        pdfView.go(to: place.insetBy(dx: -40, dy: -120).intersection(crop), on: page)
        overlay.refresh()
    }

    public let pdfView = PDFView()
    public let overlay = PDFPlacementOverlayView()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        pdfView.frame = bounds
        pdfView.autoresizingMask = [.width, .height]
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        overlay.pdfView = pdfView
        addSubview(pdfView)
        addSubview(overlay, positioned: .above, relativeTo: pdfView)
    }

    public required init?(coder: NSCoder) {
        nil
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        let pointInOverlay = overlay.convert(point, from: self)
        if overlay.hitTest(pointInOverlay) != nil {
            return overlay
        }
        return super.hitTest(point)
    }
}
