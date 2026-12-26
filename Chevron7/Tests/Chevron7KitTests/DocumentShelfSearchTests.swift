// SPDX-License-Identifier: EUPL-1.2
import Observation
import os
import XCTest
@testable import Chevron7Kit

@MainActor final class DocumentShelfSearchTests: XCTestCase {
    private var root: URL!
    private let shelf = DocumentShelf(downloads: .none)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        shelf.connect(try PhoneOutputFolder.bookmark(root))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    func testRepeatedSearchStillTracksTheQueryAndTheListing() async throws {
        let pdf = Data("%PDF-1.7 synthetic".utf8)
        try pdf.write(to: root.appendingPathComponent("Žiadosť.pdf"))
        try pdf.write(to: root.appendingPathComponent("Dohoda.pdf"))
        await shelf.refresh()
        shelf.search = "  ziadost\n"
        XCTAssertEqual(shelf.found.map(\.name), ["Žiadosť.pdf"])
        let queryChanged = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            XCTAssertEqual(shelf.found.map(\.name), ["Žiadosť.pdf"])
        } onChange: {
            queryChanged.withLock { $0 = true }
        }
        shelf.search = "dohoda"
        XCTAssertTrue(queryChanged.withLock { $0 })
        let item = try XCTUnwrap(shelf.found.first)
        XCTAssertEqual(item.name, "Dohoda.pdf")
        let listingChanged = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
            XCTAssertEqual(shelf.found, [item])
        } onChange: {
            listingChanged.withLock { $0 = true }
        }
        await shelf.rename(item, to: "Návrh")
        XCTAssertTrue(listingChanged.withLock { $0 })
        XCTAssertTrue(shelf.found.isEmpty)
        try pdf.write(to: root.appendingPathComponent("Dohoda 2.pdf"))
        await shelf.refresh()
        XCTAssertEqual(shelf.found.map(\.name), ["Dohoda 2.pdf"])
        shelf.search = "  "
        XCTAssertEqual(shelf.found, shelf.items)
    }

    func testRepeatedSearchFollowsLocalAvailabilityAndDisconnect() async throws {
        let placeholder = root.appendingPathComponent(".Sken.pdf.icloud")
        let local = root.appendingPathComponent("Sken.pdf")
        try Data([0]).write(to: placeholder)
        shelf.search = "sken"
        await shelf.refresh()
        XCTAssertEqual(shelf.found.map(\.isLocal), [false])
        try FileManager.default.removeItem(at: placeholder)
        try Data("%PDF-1.7 synthetic /ByteRange".utf8).write(to: local)
        await shelf.refresh()
        XCTAssertEqual(shelf.found.map(\.isLocal), [true])
        XCTAssertEqual(shelf.found.map(\.isSigned), [true])
        try FileManager.default.removeItem(at: local)
        try Data([0]).write(to: placeholder)
        await shelf.refresh()
        XCTAssertEqual(shelf.found.map(\.isLocal), [false])
        shelf.connect(nil)
        XCTAssertTrue(shelf.found.isEmpty)
    }
}
