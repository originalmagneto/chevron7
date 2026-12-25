// SPDX-License-Identifier: EUPL-1.2
import XCTest
@testable import Chevron7Kit

final class PhoneOutputFolderTests: XCTestCase {
    func testDefaultSelectionUsesSameInboxWhetherParentOrChildIsGranted() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("com~apple~CloudDocs")
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        let directory = root.appendingPathComponent("Chevron7", isDirectory: true)
        let phone = try PhoneOutputFolder.defaultBookmark(in: root)
        let laptop = try PhoneOutputFolder.defaultBookmark(in: directory)
        let again = try PhoneOutputFolder.defaultBookmark(in: root)
        XCTAssertThrowsError(try PhoneOutputFolder.bookmark(root))
        let custom = try PhoneOutputFolder.bookmark(base)
        XCTAssertTrue(PhoneOutputFolder.isLegacyDrive(phone))
        for token in [phone, laptop, again] {
            let path = try PhoneOutputFolder.resolve(token).resolvingSymlinksInPath().path
            XCTAssertEqual(path, directory.resolvingSymlinksInPath().path)
        }
        let bytes = Data("%PDF-1.7 synthetic finished copy".utf8)
        try DocumentLibrary.add(bytes, filename: "Skúška.pdf", to: phone)
        let listing = try DocumentLibrary.list(laptop)
        XCTAssertEqual(listing.map(\.title), ["Skúška"])
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(listing.first?.url)), bytes)
        XCTAssertThrowsError(try PhoneOutputFolder.bookmark(XCTUnwrap(listing.first?.url)))
        XCTAssertTrue(try DocumentLibrary.list(custom).isEmpty)
        XCTAssertFalse(manager.fileExists(atPath: directory.appendingPathComponent("Chevron7").path))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: root.path), ["Chevron7"])
    }

    func testRejectsWrongFoldersAndOldNestedGrantBeforeWriting() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? manager.removeItem(at: base) }
        let drive = base.appendingPathComponent("com~apple~CloudDocs")
        let root = drive.appendingPathComponent("Chevron7")
        let ink = root.appendingPathComponent("Grafické podpisy".decomposedStringWithCanonicalMapping)
        let nested = ink.appendingPathComponent("Chevron7")
        let other = drive.appendingPathComponent("Other")
        try manager.createDirectory(at: nested, withIntermediateDirectories: true)
        try manager.createDirectory(at: other, withIntermediateDirectories: false)
        XCTAssertThrowsError(try PhoneOutputFolder.defaultBookmark(in: other))
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: other.path).isEmpty)
        let custom = try PhoneOutputFolder.bookmark(other)
        XCTAssertFalse(PhoneOutputFolder.isLegacyDrive(custom))
        XCTAssertFalse(PhoneOutputFolder.isAutomatic(custom))
        for url in [ink, nested] {
            XCTAssertThrowsError(try PhoneOutputFolder.bookmark(url))
            XCTAssertThrowsError(try PhoneOutputFolder.defaultBookmark(in: url))
            let bad = try url.bookmarkData(options: [.minimalBookmark], includingResourceValuesForKeys: nil, relativeTo: nil)
            XCTAssertTrue(PhoneOutputFolder.isLegacyDrive(bad))
            XCTAssertThrowsError(try PhoneOutputFolder.resolve(bad))
            XCTAssertThrowsError(try DocumentLibrary.add(Data([1]), filename: "x.pdf", to: bad))
            XCTAssertThrowsError(try DocumentLibrary.list(bad))
        }
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: nested.path).isEmpty)
    }

    func testAccountGrantFailsClosedAndDocumentsAreSeparateFromAppData() throws {
        let first = PhoneOutputFolder.accountGrant(Data("first".utf8))
        let second = PhoneOutputFolder.accountGrant(Data("second".utf8))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, PhoneOutputFolder.accountGrant(Data("first".utf8)))
        XCTAssertTrue(PhoneOutputFolder.isAutomatic(first))
        XCTAssertThrowsError(try PhoneOutputFolder.resolve(first))
        XCTAssertThrowsError(try PhoneOutputFolder.inkRoot(second))
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let docs = try PhoneOutputFolder.documentsDirectory(in: root)
        XCTAssertEqual(docs.lastPathComponent, "Documents")
        XCTAssertEqual(try PhoneOutputFolder.documentsDirectory(in: root), docs)
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: docs.path).isEmpty)
        try manager.removeItem(at: docs)
        try manager.createSymbolicLink(at: docs, withDestinationURL: root)
        XCTAssertThrowsError(try PhoneOutputFolder.documentsDirectory(in: root))
    }

    func testDefaultRejectsExistingFileOrDirectorySymlinkAndKeepsData() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("com~apple~CloudDocs")
        let other = root.appendingPathComponent("Other", isDirectory: true)
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        let child = root.appendingPathComponent("Chevron7")
        let bytes = Data("keep this".utf8)
        try bytes.write(to: child)
        XCTAssertThrowsError(try PhoneOutputFolder.defaultBookmark(in: root))
        XCTAssertEqual(try Data(contentsOf: child), bytes)
        try manager.removeItem(at: child)
        try manager.createSymbolicLink(at: child, withDestinationURL: other)
        XCTAssertThrowsError(try PhoneOutputFolder.defaultBookmark(in: root))
        XCTAssertThrowsError(try PhoneOutputFolder.defaultBookmark(in: child))
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: other.path).isEmpty)
    }

    /// The Mac gets the documents folder of the iPhone app from the person. The signatures lie beside it.
    @MainActor func testPickedPhoneFolderExchangesSignaturesBesideTheDocuments() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let container = base.appendingPathComponent(PhoneOutputFolder.containerFolder)
        let documents = container.appendingPathComponent("Documents")
        try manager.createDirectory(at: documents, withIntermediateDirectories: true)
        defer {
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: container.path)
            try? manager.removeItem(at: base)
        }
        let picked = try PhoneOutputFolder.bookmark(documents)
        XCTAssertTrue(PhoneOutputFolder.keepsInkBeside(try PhoneOutputFolder.resolve(picked)))
        let phone = try SignatureLibrarySyncTests.phoneItem()
        _ = try InkExchange.sync([phone], deleted: [], in: picked)
        let store = SignatureAssetStore(applicationSupportRoot: base.appendingPathComponent("Mac"))
        let mac = SignatureLibrarySync(applicationSupportRoot: base.appendingPathComponent("Mac"))
        let received = try await mac.synchronize(in: picked, protecting: [])
        XCTAssertEqual(received.count, 1)
        let asset = try XCTUnwrap(store.listAssets().first)
        try store.retire(asset)
        _ = try await mac.synchronize(in: picked, protecting: [])
        XCTAssertTrue(try InkExchange.sync([phone], deleted: [], in: picked).isEmpty)
        XCTAssertTrue(try manager.contentsOfDirectory(atPath: documents.path).isEmpty)
        XCTAssertEqual(Set(try manager.contentsOfDirectory(atPath: container.path)), ["Documents", "Grafické podpisy"])

        // Dokumenty still work, but macOS refuses the place beside them.
        try manager.removeItem(at: container.appendingPathComponent("Grafické podpisy"))
        try manager.setAttributes([.posixPermissions: 0o500], ofItemAtPath: container.path)
        XCTAssertThrowsError(try InkExchange.sync([], deleted: [], in: picked)) {
            XCTAssertEqual($0 as? InkExchange.Problem, .unreachable)
        }
        XCTAssertNoThrow(try DocumentLibrary.list(picked))

        let custom = base.appendingPathComponent("Spoločný")
        try manager.createDirectory(at: custom, withIntermediateDirectories: false)
        XCTAssertFalse(PhoneOutputFolder.keepsInkBeside(custom))
        _ = try InkExchange.sync([phone], deleted: [], in: PhoneOutputFolder.bookmark(custom))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: custom.path), ["Grafické podpisy"])
    }
}
