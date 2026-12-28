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
    public private(set) var layout: VisibleSignatureLayout = .compact
    public var isEnabled = false
    public var placement: VisibleSignaturePlacement?
    /// The page had no empty place for the mark. Stays until the person moves it.
    public private(set) var mayCoverContent = false
    /// The app chose the place. False once the person moves the mark.
    public private(set) var isAutomatic = false
    /// Goes up when the preview should show the place, not when the person drags the mark.
    public private(set) var revealRequest = 0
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

    /// Saves a new picture and puts it on the page.
    public func add(_ image: CGImage) throws {
        let asset = try assetStore.add(image)
        refreshAssets()
        select(asset)
        NotificationCenter.default.post(name: SignatureAssetStore.libraryChanged, object: nil)
    }

    /// One click: what the person used last, or the newest picture. False when there is nothing yet.
    @discardableResult
    public func insertLast() -> Bool {
        refreshAssets()
        if let asset = selectedAsset ?? (usesName ? nil : assets.last) {
            select(asset)
        } else if usesName {
            selectName()
        }
        return isEnabled && artwork != nil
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
        if artwork == nil {
            placement = nil
        } else if kept == nil {
            placeOnBlankSpace()
            revealRequest += 1
        } else {
            placement = refittedPlacement() ?? kept
        }
        persistPreferences()
    }

    public func setEnabled(_ enabled: Bool) {
        if enabled { refreshPreview() }
        // Nothing chosen, nothing drawn: an empty place would end up in the signed PDF.
        isEnabled = enabled && artwork != nil
        if !isEnabled {
            placement = nil
        } else if placement == nil {
            placeOnBlankSpace()
        }
        persistPreferences()
    }

    public func update(placement newValue: VisibleSignaturePlacement?) {
        guard newValue != placement else { return }
        mayCoverContent = false
        isAutomatic = false
        placement = newValue
        persistPreferences()
    }

    /// Back to the place the app chose, upright and in its first size.
    public func resetPlacement() {
        guard isEnabled, artwork != nil else { return }
        placeOnBlankSpace()
        revealRequest += 1
        persistPreferences()
    }

    /// Scrolls the preview to the mark.
    public func reveal() {
        if placement != nil { revealRequest += 1 }
    }

    private func placeOnBlankSpace() {
        let found = blankPlace()
        placement = found?.placement
        mayCoverContent = found.map { !$0.isFree } ?? false
        isAutomatic = found != nil
    }

    public func selectPage(_ pageIndex: Int) {
        guard var current = placement, pageCount > 0 else { return }
        let target = min(max(pageIndex, 0), pageCount - 1)
        guard target != current.pageIndex else { return }
        guard let page = document?.page(at: target) else { return }
        // Another page has other text, so the mark looks for its place again.
        guard let found = BlankSpaceFinder().place(on: page, aspect: aspect) else { return }
        current = VisibleSignaturePlacement(pageIndex: target, pageRect: found.rect, rotationDegrees: 0)
        placement = current
        mayCoverContent = !found.isFree
        isAutomatic = true
        revealRequest += 1
        persistPreferences()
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

    /// Moves the mark on the page as displayed, in points. For people who do not drag.
    public func move(right: CGFloat = 0, down: CGFloat = 0) {
        adjust { rect, _ in rect.offsetBy(dx: right, dy: down) }
    }

    public func resize(by factor: CGFloat) {
        adjust { rect, page in
            let least = PDFCoordinateConverter.minimumPlacementSize
            let scale = min(max(factor, least.width / rect.width, least.height / rect.height),
                            page.width / rect.width, page.height / rect.height)
            return rect.insetBy(dx: rect.width * (1 - scale) / 2, dy: rect.height * (1 - scale) / 2)
        }
    }

    private func adjust(_ change: (CGRect, CGSize) -> CGRect) {
        guard var next = placement, let page = document?.page(at: next.pageIndex) else { return }
        let converter = PDFCoordinateConverter(), crop = page.bounds(for: .cropBox)
        let size = converter.displayedSize(of: crop, pageRotation: page.rotation)
        let shown = converter.displayedRect(next.pageRect, cropBox: crop, pageRotation: page.rotation)
        guard size.width > 0, size.height > 0, shown.width > 0, shown.height > 0 else { return }
        var rect = change(CGRect(x: shown.x * size.width, y: shown.y * size.height,
                                 width: shown.width * size.width, height: shown.height * size.height), size)
        rect.origin.x = min(max(rect.minX, 0), size.width - rect.width)
        rect.origin.y = min(max(rect.minY, 0), size.height - rect.height)
        next.pageRect = converter.cropBoxLocalRect(
            displayed: NormalizedRect(x: rect.minX / size.width, y: rect.minY / size.height,
                                      width: rect.width / size.width, height: rect.height / size.height),
            cropBox: crop, pageRotation: page.rotation)
        update(placement: next)
    }

    /// Keep the baseline and the centre. A larger box shrinks to the card; a smaller one stays.
    private func refittedPlacement() -> VisibleSignaturePlacement? {
        guard var current = placement,
              let page = document?.page(at: min(max(current.pageIndex, 0), max(pageCount - 1, 0))) else {
            return nil
        }
        let converter = PDFCoordinateConverter()
        let cropBox = page.bounds(for: .cropBox)
        let shown = converter.displayedSize(of: cropBox, pageRotation: page.rotation)
        guard shown.width > 0, shown.height > 0 else { return nil }
        let place = converter.displayedRect(current.pageRect, cropBox: cropBox, pageRotation: page.rotation)
        let cap = VisibleSignatureRenderer.cardSize(for: layout)
        var width = min(place.width * shown.width, shown.width, cap.width)
        var height = width / aspect
        if height > min(shown.height, cap.height) {
            height = min(shown.height, cap.height)
            width = height * aspect
        }
        let x = min(max((place.x + place.width / 2) * shown.width - width / 2, 0), shown.width - width)
        let y = min(max((place.y + place.height) * shown.height - height, 0), shown.height - height)
        current.pageRect = converter.cropBoxLocalRect(
            displayed: NormalizedRect(x: x / shown.width, y: y / shown.height,
                                      width: width / shown.width, height: height / shown.height),
            cropBox: cropBox, pageRotation: page.rotation)
        return current
    }

    public var aspect: CGFloat {
        let size = cardPreview?.size ?? VisibleSignatureRenderer.cardSize(for: layout)
        return size.width / max(size.height, 1)
    }

    public func clearComposition() {
        isEnabled = false
        placement = nil
        cardPreview = nil
        artwork = nil
        mayCoverContent = false
    }

    // MARK: - Rendering

    private func blankPlace() -> (placement: VisibleSignaturePlacement, isFree: Bool)? {
        guard pageCount > 0, let page = document?.page(at: pageCount - 1),
              let found = BlankSpaceFinder().place(on: page, aspect: aspect) else { return nil }
        return (VisibleSignaturePlacement(pageIndex: pageCount - 1, pageRect: found.rect, rotationDegrees: 0),
                found.isFree)
    }

    @discardableResult
    public func refreshPreview() -> Bool {
        artwork = nil
        cardPreview = nil
        // The signer stays known, so the first picture chosen already shows the right name.
        guard usesName || selectedAsset != nil else { return false }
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
