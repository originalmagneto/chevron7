// SPDX-License-Identifier: EUPL-1.2
import XCTest
@testable import Chevron7Kit

/// The shelf, the library and the inbox together, over temporary folders and synthetic bytes.
@MainActor final class DocumentInboxTests: XCTestCase {
    private var root: URL!
    private var grant: Data!
    private var saved: [Data?] = []
    private let plain = Data("%PDF-1.7 synthetic".utf8)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        grant = try PhoneOutputFolder.bookmark(root)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func inbox() -> DocumentInbox {
        DocumentInbox(load: { [unowned self] in saved.last ?? nil }, save: { [unowned self] in saved.append($0) })
    }

    private func shelf(_ inbox: DocumentInbox, isVisit: Bool = false) async -> DocumentShelf {
        let shelf = DocumentShelf(inbox: inbox, downloads: .none, isVisit: { isVisit })
        shelf.connect(grant)
        await shelf.refresh()
        return shelf
    }

    /// As another device would, past this app.
    private func arrive(_ name: String) throws { try plain.write(to: root.appendingPathComponent(name)) }

    private func isNew(_ name: String, _ shelf: DocumentShelf, _ inbox: DocumentInbox) throws -> Bool {
        inbox.isNew(try XCTUnwrap(shelf.items?.first { $0.name == name }))
    }

    func testAHomeCountsAndTheOpenListMarks() async throws {
        try arrive("a.pdf")
        let inbox = inbox(), home = await shelf(inbox)
        XCTAssertEqual(inbox.count, 0)
        try arrive("b.pdf")
        await home.refresh()
        XCTAssertEqual(inbox.count, 1)
        inbox.opened()
        let list = await shelf(inbox, isVisit: true)
        XCTAssertEqual(inbox.count, 0)
        XCTAssertTrue(try isNew("b.pdf", list, inbox))
        XCTAssertFalse(try isNew("a.pdf", list, inbox))
        await home.refresh()
        XCTAssertEqual(inbox.count, 0)
    }

    func testEveryWayIntoTheFolderFromThisAppIsKnown() async throws {
        let inbox = inbox(), home = await shelf(inbox)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: outside) }
        try plain.write(to: outside)
        await home.add([outside])
        XCTAssertEqual(inbox.count, 0, "the shelf")
        XCTAssertEqual(home.items?.count, 1)
        try DocumentLibrary.add(plain + Data("2".utf8), filename: "Sken.pdf", to: grant)
        await home.refresh()
        XCTAssertEqual(inbox.count, 0, "the library")
        try arrive("Panel.pdf")
        DocumentLibrary.noteOwn(root.appendingPathComponent("Panel.pdf"))
        await home.refresh()
        XCTAssertEqual(inbox.count, 0, "a save panel")
        try arrive("cudzí.pdf")
        await home.refresh()
        XCTAssertEqual(inbox.count, 1)
    }

    func testAnOwnAdditionSurvivesTheEndOfTheAppBeforeTheNextListing() async throws {
        let first = inbox()
        _ = await shelf(first)
        try DocumentLibrary.add(plain, filename: "Sken.pdf", to: grant)
        first.collectOwn(in: grant)
        let second = inbox()
        _ = await shelf(second)
        XCTAssertEqual(second.count, 0)
    }

    func testAnOwnAdditionElsewhereIsNotTakenForThisFolder() async throws {
        let inbox = inbox(), home = await shelf(inbox)
        DocumentLibrary.noteOwn(FileManager.default.temporaryDirectory.appendingPathComponent("a.pdf"))
        try arrive("a.pdf")
        await home.refresh()
        XCTAssertEqual(inbox.count, 1)
    }

    func testStoresOnlyChanges() async throws {
        for number in 1...40 { try arrive("\(number).pdf") }
        let inbox = inbox(), list = await shelf(inbox, isVisit: true)
        let writes = saved.count
        await list.refresh()
        await list.refresh()
        XCTAssertEqual(saved.count, writes)
        inbox.forget()
        XCTAssertEqual(saved.count, writes + 1)
        XCTAssertNil(try XCTUnwrap(saved.last))
        inbox.forget()
        XCTAssertEqual(saved.count, writes + 1)
    }

    func testAnUnreadableFolderChangesNothing() async throws {
        let inbox = inbox(), home = await shelf(inbox)
        try arrive("a.pdf")
        await home.refresh()
        let moved = root.appendingPathExtension("away")
        try FileManager.default.moveItem(at: root, to: moved)
        defer { try? FileManager.default.removeItem(at: moved) }
        try Data().write(to: root)
        await home.refresh()
        XCTAssertTrue(home.unavailable)
        XCTAssertEqual(inbox.count, 1)
    }
}
