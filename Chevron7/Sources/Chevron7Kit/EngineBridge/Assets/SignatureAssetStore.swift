// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import AppKit
import Chevron7Identity
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public enum SignatureAssetStoreError: Error {
    case unreadableArtwork
    case emptyArtwork
    case unavailablePDFPage
    case unableToCreateManagedArtwork
    case invalidManagedArtwork
}

public struct SignatureAssetStore {
    let applicationSupportRoot: URL
    let fileManager: FileManager

    public init(
        applicationSupportRoot: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        self.applicationSupportRoot = applicationSupportRoot ?? fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        )[0]
    }

    public var assetsDirectory: URL {
        applicationSupportRoot
            .appending(path: ProductIdentity.name, directoryHint: .isDirectory)
            .appending(path: "Visual Signatures", directoryHint: .isDirectory)
    }

    public func importPNG(_ sourceURL: URL) throws -> SignatureAsset {
        let data = try Data(contentsOf: sourceURL)
        let image = try decodedImage(from: data)
        guard image.width > 0, image.height > 0 else { throw SignatureAssetStoreError.emptyArtwork }
        guard containsVisiblePixels(image) else { throw SignatureAssetStoreError.emptyArtwork }

        let id = UUID()
        let managedFilename = managedFilename(for: id)
        let destination = try prepareManagedURL(filename: managedFilename)
        try data.write(to: destination, options: .withoutOverwriting)
        return SignatureAsset(id: id, kind: .png, managedFilename: managedFilename)
    }

    /// PNG or JPEG. A JPEG (often a phone photo) is turned upright and stored as PNG,
    /// the only format the library keeps.
    public func importImage(_ sourceURL: URL) throws -> SignatureAsset {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }) else {
            throw SignatureAssetStoreError.unreadableArtwork
        }
        guard type.conforms(to: .jpeg) else { return try importPNG(sourceURL) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2400,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw SignatureAssetStoreError.unreadableArtwork
        }
        let id = UUID()
        let managedFilename = managedFilename(for: id)
        let destination = try prepareManagedURL(filename: managedFilename)
        try pngData(for: image).write(to: destination, options: .withoutOverwriting)
        return SignatureAsset(id: id, kind: .png, managedFilename: managedFilename)
    }

    public func importPDF(_ sourceURL: URL, pageIndex: Int) throws -> SignatureAsset {
        guard let document = PDFDocument(url: sourceURL),
              let page = document.page(at: pageIndex) else {
            throw SignatureAssetStoreError.unavailablePDFPage
        }
        let image = try rasterizedImage(for: page)
        let cropped = try croppedToVisiblePixels(image)
        let id = UUID()
        let managedFilename = managedFilename(for: id)
        let destination = try prepareManagedURL(filename: managedFilename)
        try pngData(for: cropped).write(to: destination, options: .withoutOverwriting)
        return SignatureAsset(id: id, kind: .png, managedFilename: managedFilename)
    }

    /// A picture the person has just drawn or approved.
    public func add(_ image: CGImage) throws -> SignatureAsset {
        let cropped = try croppedToVisiblePixels(image)
        let id = UUID()
        let managedFilename = managedFilename(for: id)
        let destination = try prepareManagedURL(filename: managedFilename)
        try pngData(for: cropped).write(to: destination, options: .withoutOverwriting)
        return SignatureAsset(id: id, kind: .png, managedFilename: managedFilename)
    }

    public func fileURL(for asset: SignatureAsset) -> URL {
        assetsDirectory.appending(path: asset.managedFilename)
    }

    public func listAssets() throws -> [SignatureAsset] {
        guard fileManager.fileExists(atPath: assetsDirectory.path) else { return [] }
        return try fileManager.contentsOfDirectory(
            at: assetsDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        )
        .compactMap { url -> (created: Date, asset: SignatureAsset)? in
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey]),
                  info.isRegularFile == true, info.isSymbolicLink != true,
                  url.pathExtension.lowercased() == "png",
                  let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else {
                return nil
            }
            return (info.creationDate ?? .distantPast,
                    SignatureAsset(id: id, kind: .png, managedFilename: url.lastPathComponent))
        }
        // A new one goes last, so the numbers of the others stay.
        .sorted { ($0.created, $0.asset.managedFilename) < ($1.created, $1.asset.managedFilename) }
        .map(\.asset)
    }

    /// Names stay on this Mac: the exchange with the phone carries only artwork.
    private var namesURL: URL { assetsDirectory.appending(path: "Names.plist") }

    private func names() throws -> [String: String] {
        do { return try PropertyListDecoder().decode([String: String].self, from: Data(contentsOf: namesURL)) }
        catch CocoaError.fileReadNoSuchFile { return [:] }
    }

    /// The person's name of each signature, or its number in the library.
    public func titles(for assets: [SignatureAsset]) -> [UUID: String] {
        let names = (try? names()) ?? [:]
        return Dictionary(assets.enumerated().map { ($1.id, names[$1.id.uuidString] ?? Self.numbered($0)) },
                          uniquingKeysWith: { first, _ in first })
    }

    private static func numbered(_ index: Int) -> String { "Podpis \(index + 1)" }

    /// An empty name, or the number it already has, leaves the signature with its number.
    public func rename(_ asset: SignatureAsset, to name: String) throws {
        let assets = try listAssets()
        guard let index = assets.firstIndex(where: { $0.id == asset.id }) else {
            throw SignatureAssetStoreError.invalidManagedArtwork
        }
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        let present = Set(assets.map(\.id.uuidString))
        var names = try names().filter { present.contains($0.key) }
        names[asset.id.uuidString] = name.isEmpty || name == Self.numbered(index) ? nil : name
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(names).write(to: namesURL, options: .atomic)
    }

    public func delete(_ asset: SignatureAsset) throws {
        let managedFilename = managedFilename(for: asset.id)
        guard asset.managedFilename == managedFilename else {
            throw SignatureAssetStoreError.invalidManagedArtwork
        }
        try fileManager.removeItem(at: assetsDirectory.appending(path: managedFilename))
    }

    private func managedFilename(for id: UUID) -> String {
        "\(id.uuidString).png"
    }

    private func prepareManagedURL(filename: String) throws -> URL {
        try fileManager.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
        return assetsDirectory.appending(path: filename)
    }

    private func decodedImage(from data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              UTType(type as String)?.conforms(to: .png) == true,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw SignatureAssetStoreError.unreadableArtwork
        }
        return image
    }

    private func rasterizedImage(for page: PDFPage) throws -> CGImage {
        let bounds = page.bounds(for: .mediaBox).integral
        guard bounds.width > 0, bounds.height > 0 else { throw SignatureAssetStoreError.emptyArtwork }
        let scale: CGFloat = 2
        let width = Int((bounds.width * scale).rounded(.up))
        let height = Int((bounds.height * scale).rounded(.up))
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw SignatureAssetStoreError.unreadableArtwork }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        page.draw(with: .mediaBox, to: context)
        guard let image = context.makeImage() else { throw SignatureAssetStoreError.unreadableArtwork }
        return image
    }

    private func croppedToVisiblePixels(_ image: CGImage) throws -> CGImage {
        guard let bounds = visiblePixelBounds(in: image) else { throw SignatureAssetStoreError.emptyArtwork }
        guard let cropped = image.cropping(to: bounds) else { throw SignatureAssetStoreError.unreadableArtwork }
        return cropped
    }

    private func containsVisiblePixels(_ image: CGImage) -> Bool {
        visiblePixelBounds(in: image) != nil
    }

    private func visiblePixelBounds(in image: CGImage) -> CGRect? {
        guard image.width > 0, image.height > 0 else { return nil }
        let alphaInfo = image.alphaInfo
        if alphaInfo == .none || alphaInfo == .noneSkipFirst || alphaInfo == .noneSkipLast {
            return CGRect(x: 0, y: 0, width: image.width, height: image.height)
        }
        guard let data = image.dataProvider?.data,
              let bytes = CFDataGetBytePtr(data),
              image.bitsPerPixel >= 32 else { return nil }

        var minimumX = image.width
        var minimumY = image.height
        var maximumX = -1
        var maximumY = -1
        let bytesPerPixel = image.bitsPerPixel / 8
        let alphaOffset = alphaInfo == .first || alphaInfo == .premultipliedFirst ? 0 : bytesPerPixel - 1
        for y in 0..<image.height {
            for x in 0..<image.width {
                let offset = y * image.bytesPerRow + x * bytesPerPixel + alphaOffset
                if bytes[offset] != 0 {
                    minimumX = min(minimumX, x)
                    minimumY = min(minimumY, y)
                    maximumX = max(maximumX, x)
                    maximumY = max(maximumY, y)
                }
            }
        }
        guard maximumX >= minimumX, maximumY >= minimumY else { return nil }
        return CGRect(
            x: minimumX,
            y: minimumY,
            width: maximumX - minimumX + 1,
            height: maximumY - minimumY + 1
        )
    }

    private func pngData(for image: CGImage) throws -> Data {
        let mutableData = CFDataCreateMutable(nil, 0)!
        guard let destination = CGImageDestinationCreateWithData(mutableData, UTType.png.identifier as CFString, 1, nil) else {
            throw SignatureAssetStoreError.unableToCreateManagedArtwork
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw SignatureAssetStoreError.unableToCreateManagedArtwork
        }
        return mutableData as Data
    }
}
