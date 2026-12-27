// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CoreGraphics

public struct DSSVisibleField: Sendable, Equatable {
    public let page: Int
    public let originX: CGFloat
    public let originY: CGFloat
    public let width: CGFloat
    public let height: CGFloat
}

public struct PDFCoordinateConverter: Sendable {
    public init() {}

    public func pageRect(_ cropBoxLocalRect: CGRect, in cropBox: CGRect) -> CGRect {
        cropBoxLocalRect.offsetBy(dx: cropBox.minX, dy: cropBox.minY)
    }

    public func cropBoxLocalRect(_ pageRect: CGRect, cropBox: CGRect) -> CGRect {
        pageRect.offsetBy(dx: -cropBox.minX, dy: -cropBox.minY)
    }

    static let minimumPlacementSize = CGSize(width: 48, height: 32)

    /// A dragged stamp is stored in crop-local coordinates, including at the page edges.
    func clampedPlacement(_ pageRect: CGRect, cropBox: CGRect) -> CGRect {
        var local = cropBoxLocalRect(pageRect, cropBox: cropBox)
        local.size.width = min(max(local.width, Self.minimumPlacementSize.width), cropBox.width)
        local.size.height = min(max(local.height, Self.minimumPlacementSize.height), cropBox.height)
        local.origin.x = min(max(local.origin.x, 0), cropBox.width - local.width)
        local.origin.y = min(max(local.origin.y, 0), cropBox.height - local.height)
        return local
    }

    /// The page as the person sees it, after its `/Rotate`.
    public func displayedSize(of cropBox: CGRect, pageRotation: Int) -> CGSize {
        Self.quarterTurns(pageRotation) % 2 == 0
            ? cropBox.size : CGSize(width: cropBox.height, height: cropBox.width)
    }

    /// A crop-local rectangle as a fraction of the displayed page, measured from its top left.
    public func displayedRect(_ local: CGRect, cropBox: CGRect, pageRotation: Int) -> NormalizedRect {
        let size = displayedSize(of: cropBox, pageRotation: pageRotation)
        guard size.width > 0, size.height > 0 else { return .zero }
        let turns = Self.quarterTurns(pageRotation)
        let origin = switch turns {
        case 1: CGPoint(x: local.minY, y: local.minX)
        case 2: CGPoint(x: cropBox.width - local.maxX, y: local.minY)
        case 3: CGPoint(x: cropBox.height - local.maxY, y: cropBox.width - local.maxX)
        default: CGPoint(x: local.minX, y: cropBox.height - local.maxY)
        }
        let extent = turns % 2 == 0 ? local.size : CGSize(width: local.height, height: local.width)
        return NormalizedRect(x: origin.x / size.width, y: origin.y / size.height,
                              width: extent.width / size.width, height: extent.height / size.height)
    }

    /// The inverse of `displayedRect`.
    public func cropBoxLocalRect(displayed rect: NormalizedRect, cropBox: CGRect, pageRotation: Int) -> CGRect {
        let size = displayedSize(of: cropBox, pageRotation: pageRotation)
        let shown = CGRect(x: rect.x * size.width, y: rect.y * size.height,
                           width: rect.width * size.width, height: rect.height * size.height)
        switch Self.quarterTurns(pageRotation) {
        case 1: return CGRect(x: shown.minY, y: shown.minX, width: shown.height, height: shown.width)
        case 2: return CGRect(x: cropBox.width - shown.maxX, y: shown.minY,
                              width: shown.width, height: shown.height)
        case 3: return CGRect(x: cropBox.width - shown.maxY, y: cropBox.height - shown.maxX,
                              width: shown.height, height: shown.width)
        default: return CGRect(x: shown.minX, y: cropBox.height - shown.maxY,
                               width: shown.width, height: shown.height)
        }
    }

    /// The same place after the page was drawn again as an upright picture of its media box.
    public func displayedRect(_ rect: NormalizedRect, movedFrom cropBox: CGRect, to mediaBox: CGRect,
                              pageRotation: Int) -> NormalizedRect {
        let local = cropBoxLocalRect(displayed: rect, cropBox: cropBox, pageRotation: pageRotation)
        return displayedRect(local.offsetBy(dx: cropBox.minX - mediaBox.minX, dy: cropBox.minY - mediaBox.minY),
                             cropBox: mediaBox, pageRotation: pageRotation)
    }

    private static func quarterTurns(_ rotation: Int) -> Int { (((rotation / 90) % 4) + 4) % 4 }

    /// The field as the signing library wants it: measured from the top left of the media box and
    /// before the page rotation. It neither turns the field with the page nor knows the crop box,
    /// so the picture inside has to be turned against the page (`VisibleSignatureRenderer.render`).
    /// `rect` is crop-local. Checked against DSS 6.5.1 in `VisibleSignaturePlacementTest`.
    public func dssField(_ rect: CGRect, pageIndex: Int, cropBox: CGRect, mediaBox: CGRect) -> DSSVisibleField {
        DSSVisibleField(
            page: pageIndex + 1,
            originX: cropBox.minX - mediaBox.minX + rect.minX,
            originY: mediaBox.height - (cropBox.minY - mediaBox.minY) - rect.maxY,
            width: rect.width,
            height: rect.height)
    }
}
