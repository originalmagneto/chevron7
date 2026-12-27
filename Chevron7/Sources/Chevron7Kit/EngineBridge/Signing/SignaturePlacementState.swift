// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Identity
import PDFKit
import Foundation
import Observation

/// Stav grafického podpisu – port logiky WorkspaceModel z Autogram macOS 2.
@MainActor
@Observable
public final class SignaturePlacementState {
    private static let sessions = NSHashTable<SignaturePlacementState>.weakObjects()
    public static var activeArtwork: Set<UUID> {
        Set(sessions.allObjects.compactMap { state in
            state.document != nil && state.isEnabled ? state.selectedAsset?.id : nil
        })
    }

    public private(set) var assets: [SignatureAsset] = []
    public private(set) var titles: [UUID: String] = [:]
    public private(set) var selectedAsset: SignatureAsset?
    /// The person chose the name with the time instead of a picture.
    public private(set) var usesName = false
    /// Exactly what the preview shows. Nil while there is nothing to draw.
    public private(set) var artwork: VisualMarkArtwork?
    public private(set) var layout: VisibleSignatureLayout = .detailed
    public var isEnabled = false
    public var placement: VisibleSignaturePlacement?
    public private(set) var pageCount = 0
    public private(set) var cardContent: VisibleSignatureCardContent?
    public private(set) var cardPreview: NSImage?
    public private(set) weak var document: PDFDocument?

    public let assetStore: SignatureAssetStore
    private let defaults: UserDefaults
    private let cacheRoot: URL?

    public init(assetStore: SignatureAssetStore = SignatureAssetStore(),
                document: PDFDocument? = nil,
                defaults: UserDefaults = .standard,
                cacheRoot: URL? = nil) {
        self.assetStore = assetStore
        self.defaults = defaults
        self.cacheRoot = cacheRoot
        self.document = document
        refreshAssets()
        restorePreferences()
        updateDocument(document)
        Self.sessions.add(self)
    }

    // MARK: - Document

    public func updateDocument(_ document: PDFDocument?) {
        self.document = document
        pageCount = document?.pageCount ?? 0
        guard var current = placement, pageCount > 0 else { return }
        let clamped = min(max(current.pageIndex, 0), pageCount - 1)
        guard current.pageIndex != clamped else { return }
        current.pageIndex = clamped
        placement = current
    }

    public var pageIndices: [Int] { Array(0..<max(pageCount, 0)) }

    public func artworkURL(for asset: SignatureAsset) -> URL {
        assetStore.fileURL(for: asset)
    }

    // MARK: - Selection & editing

    public func importArtwork(from sourceURL: URL, pdfPageIndex: Int = 0) throws {
        let asset: SignatureAsset
        if sourceURL.pathExtension.lowercased() == "pdf" {
            asset = try assetStore.importPDF(sourceURL, pageIndex: pdfPageIndex)
        } else {
            asset = try assetStore.importImage(sourceURL)
        }
        refreshAssets()
        select(asset)
        NotificationCenter.default.post(name: SignatureAssetStore.libraryChanged, object: nil)
    }

    public func select(_ asset: SignatureAsset) {
        guard assets.contains(where: { $0.id == asset.id }) else { return }
        selectedAsset = asset
        usesName = false
        show()
    }

    /// "Iba meno a čas".
    public func selectName() {
        selectedAsset = nil
        usesName = true
        show()
    }

    /// Another picture keeps the place the person already has.
    private func show() {
        let kept = isEnabled ? placement : nil
        isEnabled = true
        refreshPreview()
        placement = artwork == nil ? nil : (kept == nil ? defaultPlacement() : refittedPlacement() ?? defaultPlacement())
        persistPreferences()
    }

    /// Neither a picture nor the name: nothing is drawn.
    public func setNothing() {
        selectedAsset = nil
        usesName = false
        clearComposition()
        persistPreferences()
    }

    public func delete(_ asset: SignatureAsset) throws {
        guard !Self.sessions.allObjects.contains(where: {
            $0 !== self && $0.document != nil && $0.isEnabled && $0.selectedAsset?.id == asset.id
        }) else { throw CocoaError(.fileWriteNoPermission) }
        try assetStore.retire(asset)
        if selectedAsset?.id == asset.id {
            selectedAsset = nil
            clearComposition()
            persistPreferences()
        }
        refreshAssets()
        NotificationCenter.default.post(name: SignatureAssetStore.libraryChanged, object: nil)
    }

    public func setEnabled(_ enabled: Bool) {
        if enabled { refreshPreview() }
        // Nothing chosen, nothing drawn: an empty place would end up in the signed PDF.
        isEnabled = enabled && artwork != nil
        if !isEnabled {
            placement = nil
        } else if placement == nil {
            placement = defaultPlacement()
        }
        persistPreferences()
    }

    public func update(placement newValue: VisibleSignaturePlacement?) {
        placement = newValue
        persistPreferences()
    }

    public func selectPage(_ pageIndex: Int) {
        guard var current = placement, pageCount > 0 else { return }
        current.pageIndex = min(max(pageIndex, 0), pageCount - 1)
        update(placement: current)
    }

    public func resetRotation() {
        guard var current = placement else { return }
        current.rotationDegrees = 0
        update(placement: current)
    }

    /// Sets the signer, certificate, and timestamp content shown in the card.
    public func setContent(
        signerName: String,
        certificateName: String? = nil,
        qualification: String? = nil,
        timestampAuthorityName: String? = nil
    ) {
        cardContent = VisibleSignatureCardContent(
            signerName: signerName,
            certificateName: certificateName,
            certificateQualification: qualification,
            timestampAuthorityName: timestampAuthorityName)
        refreshPreview()
    }

    public func setLayout(_ layout: VisibleSignatureLayout) {
        guard self.layout != layout else { return }
        self.layout = layout
        refreshPreview()
        if placement != nil {
            placement = refittedPlacement() ?? placement
        }
        persistPreferences()
    }

    /// Keep the baseline and the centre. A larger box shrinks to the card; a smaller one stays.
    private func refittedPlacement() -> VisibleSignaturePlacement? {
        guard var current = placement,
              let page = document?.page(at: min(max(current.pageIndex, 0), max(pageCount - 1, 0))) else {
            return nil
        }
        let cropBox = page.bounds(for: .cropBox)
        guard cropBox.width > 0, cropBox.height > 0 else { return nil }
        let size = cardPreview?.size ?? VisibleSignatureRenderer.cardSize(for: layout)
        let aspect = size.width / max(size.height, 1)
        let cap = VisibleSignatureRenderer.cardSize(for: layout)
        var width = min(current.pageRect.width, cropBox.width, cap.width)
        var height = width / aspect
        if height > min(cropBox.height, cap.height) {
            height = min(cropBox.height, cap.height)
            width = height * aspect
        }
        var x = current.pageRect.midX - width / 2
        var y = current.pageRect.minY
        x = min(max(x, 0), cropBox.width - width)
        y = min(max(y, 0), cropBox.height - height)
        current.pageRect = CGRect(x: x, y: y, width: width, height: height)
        return current
    }


    public func clearComposition() {
        isEnabled = false
        placement = nil
        cardContent = nil
        cardPreview = nil
        artwork = nil
    }

    // MARK: - Rendering

    public func defaultPlacement() -> VisibleSignaturePlacement? {
        guard pageCount > 0, let page = document?.page(at: pageCount - 1) else { return nil }
        let cropBox = page.bounds(for: .cropBox)
        guard cropBox.width > 0, cropBox.height > 0 else { return nil }
        let aspectRatio = (cardPreview?.size ?? selectedAsset.flatMap {
            NSImage(contentsOf: assetStore.fileURL(for: $0))?.size
        }).map { max($0.width / max($0.height, 1), 1) } ?? (VisibleSignatureRenderer.cardSize(for: layout).width / VisibleSignatureRenderer.cardSize(for: layout).height)
        let card = VisibleSignatureRenderer.cardSize(for: layout)
        let maxWidth = min(cropBox.width, layout == .compact ? card.width : 420)
        let maxHeight = min(cropBox.height, layout == .compact ? card.height : 180)
        let width = min(maxWidth, maxHeight * aspectRatio)
        let height = width / aspectRatio
        return VisibleSignaturePlacement(
            pageIndex: pageCount - 1,
            pageRect: CGRect(x: (cropBox.width - width) / 2,
                             y: (cropBox.height - height) / 2,
                             width: width,
                             height: height),
            rotationDegrees: 0)
    }

    @discardableResult
    public func refreshPreview() -> Bool {
        artwork = nil
        cardPreview = nil
        guard usesName || selectedAsset != nil else {
            cardContent = nil
            return false
        }
        let content = cardContent ?? VisibleSignatureCardContent(signerName: "Podpisový certifikát")
        cardContent = content
        let picture = selectedAsset.flatMap { try? Data(contentsOf: assetStore.fileURL(for: $0)) }
        guard let drawn = usesName
                ? try? VisibleSignatureRenderer.nameArtworkPNG(fullName: content.signerName, signingTime: nil) : picture,
              let preview = try? VisibleSignatureRenderer(assetStore: assetStore, cacheRoot: cacheRoot).renderPNG(
                artworkPNG: drawn, content: content, signingTime: .now, isPreview: true, layout: layout),
              let image = NSImage(data: preview) else { return false }
        cardPreview = image
        artwork = usesName ? .nameAndTime : .picture(drawn)
        return true
    }

    // MARK: - Persistence

    public func refreshAssets() {
        guard let current = try? assetStore.listAssets() else { return }
        assets = current
        titles = assetStore.titles(for: current)
        if let selectedAsset, !isEnabled, !current.contains(where: { $0.id == selectedAsset.id }) {
            self.selectedAsset = nil
            clearComposition()
        }
    }

    func restorePreferences() {
        guard let data = defaults.data(forKey: Self.preferencesKey),
              let preferences = try? JSONDecoder().decode(StoredPreferences.self, from: data) else { return }
        layout = preferences.layout
        selectedAsset = preferences.assetID.flatMap { id in assets.first { $0.id == id } }
        usesName = selectedAsset == nil && preferences.usesName == true
        isEnabled = false
        refreshPreview()
    }

    func persistPreferences() {
        let preferences = StoredPreferences(assetID: selectedAsset?.id, layout: layout, usesName: usesName ? true : nil)
        defaults.set(try? JSONEncoder().encode(preferences), forKey: Self.preferencesKey)
    }

    struct StoredPreferences: Codable {
        var assetID: UUID?
        var layout: VisibleSignatureLayout
        var usesName: Bool?

        init(assetID: UUID?, layout: VisibleSignatureLayout, usesName: Bool? = nil) {
            self.assetID = assetID
            self.layout = layout
            self.usesName = usesName
        }

        private enum CodingKeys: String, CodingKey {
            case assetID
            case layout
            case usesName
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            assetID = try container.decodeIfPresent(UUID.self, forKey: .assetID)
            layout = try container.decodeIfPresent(VisibleSignatureLayout.self, forKey: .layout) ?? .detailed
            usesName = try container.decodeIfPresent(Bool.self, forKey: .usesName)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(assetID, forKey: .assetID)
            try container.encode(layout, forKey: .layout)
            try container.encodeIfPresent(usesName, forKey: .usesName)
        }
    }

    static let preferencesKey = "\(ProductIdentity.bundleIdentifier).visibleSignature"
}
