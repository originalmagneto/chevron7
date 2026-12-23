// SPDX-License-Identifier: EUPL-1.2
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Chevron7Kit

@MainActor
final class SignatureLibrarySyncTests: XCTestCase {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store: SignatureAssetStore
        let sync: SignatureLibrarySync
        let bookmark: Data
        let original: Data
        let asset: SignatureAsset

        init() throws {
            let folder = root.appendingPathComponent("Shared")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            bookmark = try PhoneOutputFolder.bookmark(folder)
            let local = root.appendingPathComponent("Local")
            store = SignatureAssetStore(applicationSupportRoot: local)
            sync = SignatureLibrarySync(applicationSupportRoot: local)
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 1400, height: 70, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.clear(CGRect(x: 0, y: 0, width: 1400, height: 70))
            context.setFillColor(red: 0.1, green: 0.2, blue: 0.8, alpha: 0.6)
            context.fill(CGRect(x: 20, y: 30, width: 1360, height: 10))
            let output = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(
                output, UTType.png.identifier as CFString, 1, nil
            ))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            original = output as Data
            let input = root.appendingPathComponent("Sample.png")
            try original.write(to: input)
            asset = try store.importPNG(input)
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }

        func remote() throws -> [InkExchange.Item] {
            try InkExchange.sync([], deleted: [], in: bookmark)
        }
    }

    func testOriginalSurvivesExchangeAndActiveArtworkDefersRemoval() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        _ = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        let item = try XCTUnwrap(f.remote().first)
        XCTAssertEqual(item.id, f.asset.id)
        XCTAssertNotEqual(item.png, f.original)
        XCTAssertEqual(try Data(contentsOf: f.store.fileURL(for: f.asset)), f.original)

        let other = f.root.appendingPathComponent("Other")
        let incoming = SignatureLibrarySync(applicationSupportRoot: other)
        let store = SignatureAssetStore(applicationSupportRoot: other)
        _ = try await incoming.synchronize(in: f.bookmark, protecting: [])
        XCTAssertEqual(try Data(contentsOf: store.fileURL(for: f.asset)), try InkCodec.renderedPNG(item))
        let restarted = SignatureLibrarySync(applicationSupportRoot: other)
        _ = try await restarted.synchronize(in: f.bookmark, protecting: [])
        XCTAssertEqual(try f.remote(), [item])

        try store.retire(f.asset)
        _ = try await restarted.synchronize(in: f.bookmark, protecting: [])
        XCTAssertTrue(try f.remote().isEmpty)
        let protected = try await f.sync.synchronize(in: f.bookmark, protecting: [item.id])
        XCTAssertEqual(protected.deferred, 1)
        XCTAssertEqual(try Data(contentsOf: f.store.fileURL(for: f.asset)), f.original)
        _ = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        XCTAssertTrue(try f.store.listAssets().isEmpty)
        let recovered = f.store.removedDirectory.appendingPathComponent(f.asset.managedFilename)
        XCTAssertEqual(try Data(contentsOf: recovered), f.original)
    }

    func testMissingLocalLibraryDoesNotBroadcastDeletion() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        _ = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        try FileManager.default.moveItem(at: f.store.assetsDirectory, to: f.root.appendingPathComponent("Offline"))
        do {
            _ = try await f.sync.synchronize(in: f.bookmark, protecting: [])
            XCTFail("An unavailable library is not an empty library")
        } catch {}
        XCTAssertEqual(try f.remote().map(\.id), [f.asset.id])
    }

    func testRemoteRemovalCannotRetireUnrecognizedOrReplacedArtwork() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        _ = try InkExchange.sync([], deleted: [f.asset.id], in: f.bookmark)
        for _ in 0..<2 {
            let report = try await f.sync.synchronize(in: f.bookmark, protecting: [])
            XCTAssertEqual(report.deferred, 1)
            XCTAssertEqual(try Data(contentsOf: f.store.fileURL(for: f.asset)), f.original)
        }

        let other = f.root.appendingPathComponent("New connection")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let bookmark = try PhoneOutputFolder.bookmark(other)
        _ = try await f.sync.synchronize(in: bookmark, protecting: [])
        _ = try InkExchange.sync([], deleted: [f.asset.id], in: bookmark)
        let replacement = Data("replacement".utf8)
        try replacement.write(to: f.store.fileURL(for: f.asset), options: .atomic)
        do {
            _ = try await f.sync.synchronize(in: bookmark, protecting: [])
            XCTFail("A different local file cannot be retired on behalf of the remote record")
        } catch {}
        XCTAssertEqual(try Data(contentsOf: f.store.fileURL(for: f.asset)), replacement)
    }
}
