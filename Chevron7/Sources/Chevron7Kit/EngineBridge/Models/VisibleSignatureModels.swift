// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CoreGraphics
import Foundation

public struct SignatureAsset: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case png
        case pdf
    }

    public let id: UUID
    public let kind: Kind
    public let managedFilename: String
}

public struct VisibleSignaturePlacement: Sendable, Equatable {
    public var pageIndex: Int
    public var pageRect: CGRect
    public var rotationDegrees: Double

    public init(pageIndex: Int, pageRect: CGRect, rotationDegrees: Double) {
        self.pageIndex = pageIndex
        self.pageRect = pageRect
        self.rotationDegrees = rotationDegrees
    }
}

/// What the visual signature on the page shows. There is no silent default: without one of
/// these nothing is drawn, because the preview would not show it either.
public enum VisualMarkArtwork: Sendable, Equatable {
    /// PNG of the person's signature or stamp.
    case picture(Data)
    /// The person chose the signer's name with the time instead of a picture.
    case nameAndTime
}

/// How much of the visible stamp is the signature itself.
/// `.detailed` is the certificate card. `.compact` is the mark with QES and QTS beside it.
public enum VisibleSignatureLayout: String, Codable, Sendable, Equatable {
    case detailed
    case compact
}

public struct VisibleSignatureCardContent: Sendable, Equatable {
    public var signerName: String
    public var certificateName: String?
    public var certificateQualification: String?
    public var timestampAuthorityName: String?

    public init(
        signerName: String,
        certificateName: String? = nil,
        certificateQualification: String? = nil,
        timestampAuthorityName: String? = nil
    ) {
        self.signerName = signerName
        self.certificateName = certificateName
        self.certificateQualification = certificateQualification
        self.timestampAuthorityName = timestampAuthorityName
    }
}
