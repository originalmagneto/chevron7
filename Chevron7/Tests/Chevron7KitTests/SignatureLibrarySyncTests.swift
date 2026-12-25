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

    // MARK: - Libraries written by released versions

    /// A Mac with the signature that 1.42.0 received from the phone, and a new shared folder.
    private struct Released {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store: SignatureAssetStore
        let sync: SignatureLibrarySync
        let bookmark: Data
        let ink: URL
        let png: URL

        init() throws {
            let folder = root.appendingPathComponent("Shared")
            ink = folder.appendingPathComponent("Grafické podpisy")
            try FileManager.default.createDirectory(at: ink, withIntermediateDirectories: true)
            bookmark = try PhoneOutputFolder.bookmark(folder)
            let local = root.appendingPathComponent("Local")
            store = SignatureAssetStore(applicationSupportRoot: local)
            sync = SignatureLibrarySync(applicationSupportRoot: local)
            try FileManager.default.createDirectory(at: store.removedDirectory, withIntermediateDirectories: true)
            png = store.assetsDirectory.appendingPathComponent(ReleasedInk.phoneID.uuidString + ".png")
            try ReleasedInk.macPNG.write(to: png)
        }

        func cleanup() { try? FileManager.default.removeItem(at: root) }

        func index(_ data: Data, for key: String) throws {
            let folder = store.assetsDirectory.deletingLastPathComponent().appendingPathComponent(".ArtworkSync")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent(key + ".plist"))
        }

        var record: URL { ink.appendingPathComponent(ReleasedInk.phoneID.uuidString + ".c7ink") }
        var marker: URL { ink.appendingPathComponent(ReleasedInk.phoneID.uuidString + ".c7deleted") }

        func removed() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: store.removedDirectory.path).sorted()
        }
    }

    /// The exact item build 56 holds. It accepts a folder only when the bytes are equal.
    static func phoneItem() throws -> InkExchange.Item {
        struct Record: Decodable { let item: InkExchange.Item }
        return try JSONDecoder().decode(Record.self, from: ReleasedInk.phoneRecord).item
    }

    func testPhoneSignatureKeepsItsBytesWhenThePhoneReachesTheNewFolderFirst() async throws {
        let f = try Released()
        defer { f.cleanup() }
        try f.index(ReleasedInk.macIndex, for: "earlier")
        try ReleasedInk.phoneRecord.write(to: f.record)
        for _ in 0..<2 {
            let report = try await f.sync.synchronize(in: f.bookmark, protecting: [])
            XCTAssertEqual(report.count, 1)
            XCTAssertFalse(report.changed)
            XCTAssertEqual(try Data(contentsOf: f.record), ReleasedInk.phoneRecord)
            XCTAssertEqual(try Data(contentsOf: f.png), ReleasedInk.macPNG)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.marker.path))
    }

    func testPhoneSignatureKeepsItsBytesWhenTheMacReachesTheNewFolderFirst() async throws {
        let f = try Released()
        defer { f.cleanup() }
        // The later index holds the image as this Mac encoded it again. The received bytes win.
        try f.index(ReleasedInk.reencodedIndex, for: "a later folder")
        try f.index(ReleasedInk.macIndex, for: "b earlier folder")
        _ = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        let phone = try Self.phoneItem()
        XCTAssertEqual(try InkExchange.sync([phone], deleted: [], in: f.bookmark), [phone])
        XCTAssertEqual(try Data(contentsOf: f.png), ReleasedInk.macPNG)
    }

    func testMacThatIsAlreadyBlockedGetsOut() async throws {
        let f = try Released()
        defer { f.cleanup() }
        try f.index(ReleasedInk.reencodedIndex, for: SignatureLibrarySync.key(for: f.bookmark))
        try ReleasedInk.phoneRecord.write(to: f.record)
        for _ in 0..<2 {
            let report = try await f.sync.synchronize(in: f.bookmark, protecting: [])
            XCTAssertEqual(report.count, 1)
        }
        XCTAssertEqual(try Data(contentsOf: f.record), ReleasedInk.phoneRecord)
        XCTAssertEqual(try Data(contentsOf: f.png), ReleasedInk.macPNG)
        // Still one signature for both sides: a deletion on the phone reaches the Mac.
        _ = try InkExchange.sync([], deleted: [ReleasedInk.phoneID], in: f.bookmark)
        _ = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        XCTAssertTrue(try f.store.listAssets().isEmpty)
        XCTAssertEqual(try f.removed(), [f.png.lastPathComponent])
    }

    func testMacRestoredWithoutItsIndexTakesTheRecordFromTheFolder() async throws {
        let f = try Released()
        defer { f.cleanup() }
        try ReleasedInk.phoneRecord.write(to: f.record)
        let report = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        XCTAssertEqual(report.count, 1)
        XCTAssertEqual(try f.store.listAssets().map(\.id), [ReleasedInk.phoneID])
        XCTAssertEqual(try Data(contentsOf: f.record), ReleasedInk.phoneRecord)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.marker.path))
    }

    /// The Mac cannot encode an image without any transparent pixel, but it already has this one.
    func testSignatureTheMacCannotEncodeDoesNotBlockTheOthers() async throws {
        let f = try Released()
        defer { f.cleanup() }
        let context = try XCTUnwrap(CGContext(data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 40,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        let mask = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(mask, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let block = InkExchange.Item(id: UUID(), png: mask as Data, red: 0, green: 0, blue: 0, coverage: 100)
        XCTAssertThrowsError(try InkCodec.fromMac(id: block.id, png: InkCodec.renderedPNG(block)))
        try InkCodec.renderedPNG(block).write(
            to: f.store.assetsDirectory.appendingPathComponent(block.id.uuidString + ".png"))
        _ = try InkExchange.sync([block, Self.phoneItem()], deleted: [], in: f.bookmark)
        let report = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        XCTAssertEqual(report.count, 2)
        XCTAssertEqual(report.skipped, 0)
    }

    func testSecondDeletionOfTheSameSignatureSucceedsAndReachesThePhone() async throws {
        let f = try Released()
        defer { f.cleanup() }
        // 1.42.0 brought the signature back after the first deletion.
        let earlier = Data("the copy from the first deletion".utf8)
        try earlier.write(to: f.store.removedDirectory.appendingPathComponent(f.png.lastPathComponent))
        try f.index(ReleasedInk.macIndex, for: SignatureLibrarySync.key(for: f.bookmark))
        try ReleasedInk.phoneRecord.write(to: f.record)
        let asset = try XCTUnwrap(f.store.listAssets().first)
        try f.store.retire(asset)
        XCTAssertTrue(try f.store.listAssets().isEmpty)
        let copies = try f.removed().map { try Data(contentsOf: f.store.removedDirectory.appendingPathComponent($0)) }
        XCTAssertEqual(copies.count, 2)
        XCTAssertTrue(copies.contains(earlier) && copies.contains(ReleasedInk.macPNG))
        for _ in 0..<2 {
            _ = try await f.sync.synchronize(in: f.bookmark, protecting: [])
            XCTAssertTrue(try f.store.listAssets().isEmpty)
            XCTAssertTrue(try InkExchange.sync([Self.phoneItem()], deleted: [], in: f.bookmark).isEmpty)
        }
        // A third one, by the phone's marker this time.
        try ReleasedInk.macPNG.write(to: f.png)
        try f.store.retire(asset)
        XCTAssertEqual(try f.removed().count, 3)
    }

    func testSignatureDeletedWhileDisconnectedDoesNotReturnFromTheFolder() async throws {
        for name in ["", " 2"] {
            let f = try Released()
            defer { f.cleanup() }
            try FileManager.default.moveItem(at: f.png, to: f.store.removedDirectory
                .appendingPathComponent(ReleasedInk.phoneID.uuidString + name + ".png"))
            try ReleasedInk.phoneRecord.write(to: f.record)
            for _ in 0..<2 {
                let report = try await f.sync.synchronize(in: f.bookmark, protecting: [])
                XCTAssertFalse(report.changed)
                XCTAssertTrue(try f.store.listAssets().isEmpty)
                // Connecting a folder is not an order to delete on the other devices.
                XCTAssertEqual(try Data(contentsOf: f.record), ReleasedInk.phoneRecord)
                XCTAssertFalse(FileManager.default.fileExists(atPath: f.marker.path))
            }
        }
    }

    /// The person was told that the image leaves only this Mac. On the phone a deletion cannot be undone.
    func testDeletionWhileTheExchangeIsOffNeverReachesTheOtherDevices() async throws {
        for anotherFolder in [false, true] {
            let f = try Fixture()
            defer { f.cleanup() }
            _ = try await f.sync.synchronize(in: f.bookmark, protecting: [])
            let item = try XCTUnwrap(f.remote().first)
            var bookmark = f.bookmark
            if anotherFolder {
                let other = f.root.appendingPathComponent("Other folder")
                try FileManager.default.copyItem(at: f.root.appendingPathComponent("Shared"), to: other)
                bookmark = try PhoneOutputFolder.bookmark(other)
            }
            // Off, deleted, also for good in Finder, and on again.
            try f.store.retire(f.asset)
            try FileManager.default.removeItem(at: f.store.removedDirectory)
            try await f.sync.keepEarlierDeletionsHere(before: bookmark)
            for sync in [f.sync, SignatureLibrarySync(applicationSupportRoot: f.root.appendingPathComponent("Local"))] {
                let report = try await sync.synchronize(in: bookmark, protecting: [])
                XCTAssertEqual(report.kept, 1)
                XCTAssertEqual(report.count, 0)
                XCTAssertEqual(try InkExchange.sync([], deleted: [], in: bookmark), [item])
                XCTAssertTrue(try f.store.listAssets().isEmpty)
            }
        }
    }

    func testDeletionWithTheExchangeOnStillReachesTheOtherDevices() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        try await f.sync.keepEarlierDeletionsHere(before: f.bookmark)
        _ = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        try await f.sync.keepEarlierDeletionsHere(before: f.bookmark)
        try f.store.retire(f.asset)
        let report = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        XCTAssertEqual(report.kept, 0)
        XCTAssertTrue(try f.remote().isEmpty)
    }

    /// A lost library is not a pile of deletions. A newly connected folder brings the images back.
    func testMissingLibraryIsNotTakenForDeletionsWhenAnotherFolderIsConnected() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        _ = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        let other = f.root.appendingPathComponent("Other folder")
        try FileManager.default.copyItem(at: f.root.appendingPathComponent("Shared"), to: other)
        let bookmark = try PhoneOutputFolder.bookmark(other)
        try FileManager.default.removeItem(at: f.store.assetsDirectory)
        try await f.sync.keepEarlierDeletionsHere(before: bookmark)
        let report = try await f.sync.synchronize(in: bookmark, protecting: [])
        XCTAssertEqual(report.kept, 0)
        XCTAssertEqual(try f.store.listAssets().map(\.id), [f.asset.id])
    }

    func testMarkerFromTheReleasedPhoneIsUnderstood() async throws {
        let f = try Released()
        defer { f.cleanup() }
        try ReleasedInk.deletionMarker.write(
            to: f.ink.appendingPathComponent(ReleasedInk.deletedID.uuidString + ".c7deleted"))
        try f.index(ReleasedInk.macIndex, for: SignatureLibrarySync.key(for: f.bookmark))
        let report = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        XCTAssertEqual(report.count, 1)
        XCTAssertEqual(try f.store.listAssets().map(\.id), [ReleasedInk.phoneID])
    }

    // MARK: - Names

    func testNumbersFollowTheOrderOfAdding() throws {
        let f = try Fixture()
        defer { f.cleanup() }
        var added = [f.asset]
        for number in 1...5 {
            let asset = try f.store.importPNG(f.root.appendingPathComponent("Sample.png"))
            try FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(Double(number) * 60)],
                                                  ofItemAtPath: f.store.fileURL(for: asset).path)
            added.append(asset)
        }
        XCTAssertEqual(try f.store.listAssets(), added)
        XCTAssertEqual(try added.map { try f.store.titles(for: f.store.listAssets())[$0.id] }, (1...6).map { "Podpis \($0)" })
    }

    func testNamesStayOnThisMacAndSurviveTheExchange() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        XCTAssertEqual(f.store.titles(for: [f.asset]), [f.asset.id: "Podpis 1"])
        try f.store.rename(f.asset, to: "  Parafa na zmluvy  ")
        XCTAssertEqual(f.store.titles(for: [f.asset]), [f.asset.id: "Parafa na zmluvy"])
        XCTAssertEqual(try f.store.listAssets(), [f.asset], "The file with names is not a signature")
        let report = try await f.sync.synchronize(in: f.bookmark, protecting: [])
        XCTAssertEqual(report.count, 1)
        let folder = f.root.appendingPathComponent("Shared/Grafické podpisy")
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            let bytes = try Data(contentsOf: folder.appendingPathComponent(name))
            XCTAssertNil(bytes.range(of: Data("Parafa".utf8)))
        }
        XCTAssertEqual(f.store.titles(for: [f.asset]), [f.asset.id: "Parafa na zmluvy"])
        for text in ["", "Podpis 1"] {
            try f.store.rename(f.asset, to: "Iný")
            try f.store.rename(f.asset, to: text)
            XCTAssertEqual(f.store.titles(for: [f.asset]), [f.asset.id: "Podpis 1"])
        }
        try f.store.retire(f.asset)
        XCTAssertThrowsError(try f.store.rename(f.asset, to: "Odstránený"))
    }
}
