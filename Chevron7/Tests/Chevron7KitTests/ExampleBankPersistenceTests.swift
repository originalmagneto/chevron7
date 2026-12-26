// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

final class ExampleBankPersistenceTests: XCTestCase {
    private let manager = FileManager.default
    private var directory: URL!

    override func setUp() {
        directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDown() {
        try? manager.removeItem(at: directory)
    }

    func testMissingIndicesAreCreatedOnceAndOrphanCropIsRemoved() async throws {
        let bank = ExampleBank(directory: directory)
        let id = UUID()
        try await bank.invalidateReviewedPage(documentSHA256: "new", pageIndex: 1)
        try await bank.remove(id: id)
        let files = await [bank.indexURL, bank.reviewedPagesURL]
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        for file in files {
            XCTAssertEqual(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String], [])
            try manager.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
        }
        let crop = await bank.cropsDirectory.appendingPathComponent("\(id.uuidString).png")
        try Data([1]).write(to: crop)
        try await bank.invalidateReviewedPage(documentSHA256: "new", pageIndex: 1)
        try await bank.remove(id: id)
        XCTAssertFalse(manager.fileExists(atPath: crop.path))
        for file in files {
            XCTAssertEqual(try manager.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, stamp)
        }
    }

    func testUnchangedRemovalRetriesBothFailedWrites() async throws {
        let bank = ExampleBank(directory: directory)
        let entry = BankEntry(label: .negative, documentSHA256: "fixture", pageIndex: 0,
                              box: .init(x: 0, y: 0, width: 1, height: 1),
                              featureVector: .init(values: [1, 0]), detectorVersion: "test")
        try await bank.add(entry)
        try await bank.saveReviewedPage(.init(documentSHA256: "fixture", pageIndex: 0, boxes: [],
                                              reviewedAt: Date(), detectorVersion: "test"))
        // Keep a stale file to restore after a directory at its path forces the atomic write to fail.
        let original = directory.appendingPathComponent("original")
        for file in await [bank.reviewedPagesURL, bank.indexURL] {
            try manager.moveItem(at: file, to: original)
            try manager.createDirectory(at: file, withIntermediateDirectories: false)
            try Data([1]).write(to: file.appendingPathComponent("obstruction"))
            do {
                try await bank.remove(id: entry.id)
                XCTFail("The write should fail")
            } catch {}
            try manager.removeItem(at: file)
            try manager.moveItem(at: original, to: file)
        }
        try await bank.remove(id: entry.id)
        let reloaded = ExampleBank(directory: directory)
        let entries = await reloaded.entries()
        let pages = try await reloaded.reviewedPages()
        XCTAssertTrue(entries.isEmpty)
        XCTAssertTrue(pages.isEmpty)
    }

    func testNoOpDoesNotReplaceMalformedIndicesOrHideTheirLoadError() async throws {
        let bank = ExampleBank(directory: directory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = await [bank.indexURL, bank.reviewedPagesURL]
        let malformed = Data("invalid".utf8)
        for file in files { try malformed.write(to: file) }
        try await bank.invalidateReviewedPage(documentSHA256: "new", pageIndex: 1)
        try await bank.remove(id: UUID())
        let error = await bank.loadError
        XCTAssertNotNil(error)
        for file in files { XCTAssertEqual(try Data(contentsOf: file), malformed) }
    }
}
