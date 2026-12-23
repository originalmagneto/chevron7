// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Chevron7Kit

final class SignatureImageImportTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func write(_ type: UTType, orientation: Int = 1) throws -> URL {
        let context = try XCTUnwrap(CGContext(data: nil, width: 120, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.fill(CGRect(x: 10, y: 10, width: 60, height: 8))
        let url = root.appendingPathComponent("input." + (type.preferredFilenameExtension ?? "img"))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()),
                                   [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    /// The signing panel always offered JPEG, and the import refused every one of them.
    func testJPEGIsStoredUprightAsPNG() throws {
        let store = SignatureAssetStore(applicationSupportRoot: root.appendingPathComponent("library"))
        let asset = try store.importImage(try write(.jpeg, orientation: 6))
        XCTAssertEqual(try store.listAssets(), [asset])
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(store.fileURL(for: asset) as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual([image.width, image.height], [40, 120])
    }

    func testPNGIsKeptAsItIsAndOtherFilesAreRefused() throws {
        let store = SignatureAssetStore(applicationSupportRoot: root.appendingPathComponent("library"))
        let input = try write(.png)
        let asset = try store.importImage(input)
        XCTAssertEqual(try Data(contentsOf: store.fileURL(for: asset)), try Data(contentsOf: input))
        let text = root.appendingPathComponent("text.png")
        try Data("nie je obrázok".utf8).write(to: text)
        XCTAssertThrowsError(try store.importImage(text))
        XCTAssertThrowsError(try store.importImage(try write(.tiff)))
        XCTAssertEqual(try store.listAssets().count, 1)
    }
}
