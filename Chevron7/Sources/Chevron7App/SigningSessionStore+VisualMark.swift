// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Foundation
import PDFKit

/// The mark belongs to the open document, not to a window: leaving the signing section and
/// coming back, or opening a second window, must not move it.
extension SigningSessionStore {
    /// The mark of the document on the screen. Right after a switch in the queue the state
    /// still belongs to the previous one.
    var currentVisualMark: SignaturePlacementState? {
        document != nil && visualMark?.document === document ? visualMark : nil
    }

    /// `make` is called only for a document that has no state yet.
    func prepareVisualMark(_ make: (PDFDocument) -> SignaturePlacementState) {
        guard let document else { return }
        if let kept = currentVisualMark {
            kept.refreshAssets()
            refreshVisualMarkContent()
            return
        }
        let state = make(document)
        visualMark = state
        refreshVisualMarkContent()
        if includeVisibleSignature { state.setEnabled(true) }
        syncVisualMark()
    }

    /// False when there is nothing saved to insert.
    func insertVisualMark() -> Bool {
        guard let mark = currentVisualMark, mark.insertLast() else { return false }
        showVisualMark()
        return true
    }

    func showVisualMark() {
        includeVisibleSignature = true
        lastError = nil
        syncVisualMark()
    }

    /// The saved signature stays, only the page loses it.
    func removeVisualMark() {
        includeVisibleSignature = false
        lastError = nil
        currentVisualMark?.setEnabled(false)
        syncVisualMark()
    }

    /// What gets signed follows the preview. The page is measured on the document itself: its
    /// analysis arrives later and may still describe the previous document.
    func syncVisualMark() {
        guard let mark = currentVisualMark else { return }
        visualMarkArtwork = mark.artwork
        visualSignatureLayout = mark.layout
        guard includeVisibleSignature, let placement = mark.placement,
              let page = document?.page(at: placement.pageIndex) else {
            visualPlacement = nil
            return
        }
        visualPlacement = placement
        visualPlacementIsAutomatic = mark.isAutomatic
        visualMarkAspect = mark.aspect
        visualPlacementPageCount = document?.pageCount
        signaturePage = placement.pageIndex
        signatureRect = PDFCoordinateConverter().displayedRect(
            placement.pageRect, cropBox: page.bounds(for: .cropBox), pageRotation: page.rotation)
    }

    /// The timestamp the card in the preview names. Without a certificate only a phone can sign,
    /// and the phone services choose their own authority.
    var previewTimestampName: String? {
        let viaMobile = selectedIdentityID == nil && isMobileSigningAvailable
        return stampTimestampAuthorityName(
            viaMobile: viaMobile, timestamped: addsQualifiedTimestamp(viaMobile: viaMobile))
    }

    func refreshVisualMarkContent() {
        guard let mark = currentVisualMark else { return }
        let identity = identities.first { $0.id == selectedIdentityID }
        if hasResolvedCertificate, let identity {
            mark.setContent(
                signerName: identity.label,
                certificateName: identity.label,
                qualification: identity.isQualified ? "Kvalifikovaný elektronický podpis" : "Nekvalifikovaný certifikát",
                timestampAuthorityName: previewTimestampName)
        } else if let error = certificateLoadError {
            mark.setContent(signerName: "Certifikát sa nenačítal", qualification: error)
        } else if isResolvingCertificate {
            mark.setContent(signerName: "Načítavam certifikát…", qualification: nil)
        } else if isMobileSigningAvailable {
            // Without a PIN the card is unknown; mobile signing never needs one, so show the
            // neutral content that both paths can honour.
            mark.setContent(
                signerName: displayName(),
                qualification: Self.qualifiedSignatureLabel,
                timestampAuthorityName: previewTimestampName)
        } else {
            mark.setContent(
                signerName: "Podpisový certifikát",
                qualification: selectedCardAsksForBOK ? "Načítajte certifikáty pre náhľad" : "Zadajte PIN pre náhľad")
        }
    }
}
