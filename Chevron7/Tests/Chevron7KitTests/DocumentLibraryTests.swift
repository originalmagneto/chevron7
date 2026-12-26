// SPDX-License-Identifier: EUPL-1.2
import XCTest
@testable import Chevron7Kit

/// Temporary folders and synthetic bytes only.
final class DocumentLibraryTests: XCTestCase {
    private var root: URL!
    private var grant: Data!
    private let manager = FileManager.default
    private let plain = Data("%PDF-1.7 synthetic".utf8)
    private let signed = Data("%PDF-1.7 synthetic /ByteRange [0 1 2 3]".utf8)

    /// The parts of a ZIP file that the list looks at: a local header and the directory.
    private func container(_ names: String...) -> Data {
        names.reduce(Data([0x50, 0x4b, 3, 4])) { data, name in
            data + [0x50, 0x4b, 1, 2] + Data(count: 24) + [UInt8(name.utf8.count), 0] + Data(count: 16) + Data(name.utf8) + Data("tail".utf8)
        }
    }

    override func setUpWithError() throws {
        root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        grant = try PhoneOutputFolder.bookmark(root)
    }
    override func tearDownWithError() throws { try? manager.removeItem(at: root) }

    private func names() throws -> [String] { try DocumentLibrary.list(grant).map(\.name).sorted() }

    func testKeepsBothDocumentsWithOneNameAndTheSameBytesOnce() throws {
        XCTAssertEqual(try DocumentLibrary.add(plain, filename: "../Žiadosť.pdf", to: grant), "Žiadosť.pdf")
        XCTAssertEqual(try DocumentLibrary.add(plain, filename: "Žiadosť.pdf", to: grant), "Žiadosť.pdf")
        XCTAssertEqual(try DocumentLibrary.add(signed, filename: "Žiadosť.pdf", to: grant), "Žiadosť 2.pdf")
        XCTAssertEqual(try names(), ["Žiadosť 2.pdf", "Žiadosť.pdf"])
        XCTAssertEqual(try DocumentLibrary.read("Žiadosť.pdf", from: grant), plain)
        XCTAssertEqual(try DocumentLibrary.read("Žiadosť 2.pdf", from: grant), signed)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: root.path).count, 2, "staging files left")
    }

    func testListTellsSignedFromUnsignedAndIgnoresEverythingElse() throws {
        try DocumentLibrary.add(plain, filename: "a.pdf", to: grant)
        try DocumentLibrary.add(signed, filename: "b.pdf", to: grant)
        let old = "Chevron7-iOS-\(UUID().uuidString)-Splnomocnenie.pdf"
        try signed.write(to: root.appendingPathComponent(old))
        try plain.write(to: root.appendingPathComponent(".hidden.pdf"))
        try plain.write(to: root.appendingPathComponent("note.txt"))
        try manager.createDirectory(at: root.appendingPathComponent("folder.pdf"), withIntermediateDirectories: false)
        try manager.createSymbolicLink(at: root.appendingPathComponent("link.pdf"), withDestinationURL: root.appendingPathComponent("a.pdf"))
        try Data([0]).write(to: root.appendingPathComponent(".cloud.pdf.icloud"))
        let items = Dictionary(uniqueKeysWithValues: try DocumentLibrary.list(grant).map { ($0.title, $0) })
        XCTAssertEqual(Set(items.keys), ["a", "b", "Splnomocnenie", "cloud"])
        XCTAssertEqual(items["a"]?.isSigned, false)
        XCTAssertEqual(items["b"]?.isSigned, true)
        XCTAssertEqual(items["cloud"]?.isLocal, false)
        XCTAssertNil(items["cloud"]?.isSigned)
        XCTAssertThrowsError(try DocumentLibrary.read("link.pdf", from: grant))
        XCTAssertEqual(try DocumentLibrary.add(plain, filename: "cloud.pdf", to: grant), "cloud 2.pdf", "covered a file in iCloud")
        try signed.write(to: root.appendingPathComponent("a.pdf"))
        XCTAssertEqual(try DocumentLibrary.list(grant).first { $0.title == "a" }?.isSigned, true, "stale look")
    }

    func testMixedFolderChecksMetadataAndDownloadsOnlyForEligibleDocuments() throws {
        for name in ["notes.txt", "a.pdf.bak", ".hidden.pdf", ".notes.txt.icloud"] {
            try plain.write(to: root.appendingPathComponent(name))
        }
        try manager.createDirectory(at: root.appendingPathComponent("folder.asice"), withIntermediateDirectories: false)
        let local = root.appendingPathComponent("Žiadosť.PDF")
        try signed.write(to: local)
        try manager.createSymbolicLink(at: root.appendingPathComponent("alias.pdf"), withDestinationURL: local)
        let placeholder = root.appendingPathComponent(".Návrh.pdf.icloud")
        try plain.write(to: placeholder)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try manager.setAttributes([.modificationDate: date], ofItemAtPath: local.path)
        try manager.setAttributes([.modificationDate: date.addingTimeInterval(10)], ofItemAtPath: placeholder.path)

        var candidates: [String] = []
        let listed = try DocumentLibrary.list(grant) { item in
            candidates.append(item.name)
            return false
        }
        XCTAssertEqual(listed.map(\.name), ["Návrh.pdf", "Žiadosť.PDF"])
        XCTAssertEqual(listed.map(\.isLocal), [false, true])
        XCTAssertEqual(listed.map(\.isSigned), [nil, true])
        XCTAssertEqual(listed.map(\.size), [plain.count, signed.count])
        XCTAssertEqual(listed.map(\.modified), [date.addingTimeInterval(10), date])
        XCTAssertEqual(candidates, ["Návrh.pdf"])
    }

    func testPlaceholderDownloadsStopAtTwentyAcceptedFilesWithoutTruncatingTheList() throws {
        for index in 0..<50 {
            let placeholder = root.appendingPathComponent(".file-\(index).pdf.icloud")
            try plain.write(to: placeholder)
        }
        let local = root.appendingPathComponent("local.pdf")
        try signed.write(to: local)
        try manager.createSymbolicLink(at: root.appendingPathComponent(".link.pdf.icloud"), withDestinationURL: local)
        try manager.createDirectory(at: root.appendingPathComponent(".folder.pdf.icloud"), withIntermediateDirectories: false)
        var considered: [String] = []
        let listed = try DocumentLibrary.list(grant) { item in
            considered.append(item.name)
            return considered.count.isMultiple(of: 2)
        }
        XCTAssertEqual(listed.count, 51)
        let remote = listed.filter { !$0.isLocal }
        XCTAssertEqual(remote.count, 50)
        XCTAssertTrue(remote.allSatisfy { $0.isSigned == nil && $0.size == plain.count })
        XCTAssertEqual(considered, Array(remote.prefix(40).map(\.name)))
        XCTAssertEqual(listed.first { $0.name == "local.pdf" }?.isSigned, true)
        XCTAssertTrue(manager.fileExists(atPath: local.path))
    }

    func testContainersKeepTheirKindAndShowTheirSignatures() throws {
        let xades = container("mimetype", "Zmluva.pdf", "META-INF/manifest.xml", "META-INF/signatures001.xml")
        let cades = container("a.txt", "META-INF/signature1.p7s")
        let unsigned = container("signatures.xml", "META-INF/manifest.xml") + Data("META-INF/signatures001.xml".utf8)
        try DocumentLibrary.add(plain, filename: "Zmluva.pdf", to: grant)
        XCTAssertEqual(try DocumentLibrary.add(xades, filename: "Zmluva.ASICE", to: grant), "Zmluva.asice")
        XCTAssertEqual(try DocumentLibrary.add(xades, filename: "Zmluva.asice", to: grant), "Zmluva.asice")
        XCTAssertEqual(try DocumentLibrary.add(cades, filename: "Zmluva.asice", to: grant), "Zmluva 2.asice")
        XCTAssertEqual(try DocumentLibrary.add(unsigned, filename: "Balík.sce", to: grant), "Balík.sce")
        let items = Dictionary(uniqueKeysWithValues: try DocumentLibrary.list(grant).map { ($0.name, $0) })
        XCTAssertEqual(items["Zmluva.pdf"]?.label, "Zmluva")
        XCTAssertEqual(items["Zmluva.asice"]?.title, "Zmluva")
        XCTAssertEqual(items["Zmluva.asice"]?.label, "Zmluva.asice")
        XCTAssertEqual(items["Zmluva.asice"]?.isSigned, true)
        XCTAssertEqual(items["Zmluva 2.asice"]?.isSigned, true)
        XCTAssertNotNil(items["Balík.sce"])
        XCTAssertNil(items["Balík.sce"]?.isSigned, "a container without a signature is not offered for signing")
        XCTAssertEqual(try DocumentLibrary.rename("Zmluva.asice", to: "Dohoda", in: grant), "Dohoda.asice")
        XCTAssertEqual(try DocumentLibrary.read("Dohoda.asice", from: grant), xades)
        XCTAssertThrowsError(try DocumentLibrary.rename("Dohoda.asice", to: "Zmluva 2", in: grant))
        XCTAssertThrowsError(try DocumentLibrary.add(xades, filename: "x.pdf", to: grant))
        try DocumentLibrary.remove("Dohoda.asice", from: grant) { try manager.removeItem(at: $0) }
        XCTAssertEqual(try names(), ["Balík.sce", "Zmluva 2.asice", "Zmluva.pdf"])
    }

    func testRenameNeverReplacesAnotherDocument() throws {
        try DocumentLibrary.add(plain, filename: "a.pdf", to: grant)
        try DocumentLibrary.add(signed, filename: "b.pdf", to: grant)
        XCTAssertThrowsError(try DocumentLibrary.rename("a.pdf", to: "b", in: grant))
        XCTAssertThrowsError(try DocumentLibrary.rename("a.pdf", to: "  ", in: grant))
        XCTAssertThrowsError(try DocumentLibrary.rename("missing.pdf", to: "c", in: grant))
        XCTAssertEqual(try DocumentLibrary.rename("a.pdf", to: "A", in: grant), "A.pdf")
        XCTAssertEqual(try DocumentLibrary.rename("A.pdf", to: "Zmluva 1.2", in: grant), "Zmluva 1.2.pdf")
        XCTAssertEqual(try names(), ["Zmluva 1.2.pdf", "b.pdf"])
        XCTAssertEqual(try DocumentLibrary.read("b.pdf", from: grant), signed)
    }

    /// The replacement for the Trash coordinates its own access, as the system does on iPhone.
    func testRemoveDoesNotWaitForItselfAndFallsBackWithoutATrash() throws {
        try DocumentLibrary.add(plain, filename: "a.pdf", to: grant)
        try DocumentLibrary.add(signed, filename: "b.pdf", to: grant)
        let grant = grant!, done = expectation(description: "removed")
        Thread.detachNewThread {
            try? DocumentLibrary.remove("a.pdf", from: grant) { url in
                var problem: NSError?
                NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &problem) {
                    try? FileManager.default.removeItem(at: $0)
                }
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertEqual(try names(), ["b.pdf"])
        try DocumentLibrary.remove("b.pdf", from: grant) { _ in throw CocoaError(.featureUnsupported) }
        XCTAssertTrue(try names().isEmpty)
    }

    func testOperationsStayInsideTheFolder() throws {
        let outside = root.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).pdf")
        try plain.write(to: outside)
        defer { try? manager.removeItem(at: outside) }
        let path = "../" + outside.lastPathComponent
        XCTAssertThrowsError(try DocumentLibrary.read(path, from: grant))
        XCTAssertThrowsError(try DocumentLibrary.remove(path, from: grant))
        XCTAssertThrowsError(try DocumentLibrary.rename(path, to: "x", in: grant))
        XCTAssertTrue(manager.fileExists(atPath: outside.path))
        XCTAssertThrowsError(try DocumentLibrary.add(Data(), filename: "x.pdf", to: grant))
        XCTAssertThrowsError(try DocumentLibrary.add(plain, filename: "x.asice", to: grant))
        XCTAssertThrowsError(try DocumentLibrary.add(Data(count: DocumentLibrary.maxBytes + 1), filename: "x.pdf", to: grant))
        XCTAssertThrowsError(try DocumentLibrary.remove("missing.pdf", from: grant))
        XCTAssertThrowsError(try DocumentLibrary.list(Data()))
        XCTAssertTrue(try names().isEmpty)
    }

    @MainActor func testShelfShowsTheFolderAndReportsProblems() async throws {
        let shelf = DocumentShelf()
        let source = root.appendingPathComponent("source.bin"), pdf = root.appendingPathComponent("Sken.PDF")
        try Data("not a document".utf8).write(to: source)
        try DocumentLibrary.add(signed, filename: "Zmluva.pdf", to: grant)
        let following = Task { await shelf.follow(grant) }
        defer { following.cancel() }
        for _ in 0..<100 where shelf.items == nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(shelf.found.map(\.title), ["Zmluva"])
        await shelf.add([source])
        XCTAssertEqual(shelf.problem, DocumentLibrary.Failure.kind.errorDescription)
        try plain.write(to: pdf)
        await shelf.refresh()
        shelf.search = "sken"
        XCTAssertEqual(shelf.found.map(\.isSigned), [false])
        await shelf.rename(try XCTUnwrap(shelf.found.first), to: "Zmluva")
        XCTAssertEqual(shelf.problem, DocumentLibrary.Failure.taken.errorDescription)
        shelf.search = ""
        await shelf.rename(try XCTUnwrap(shelf.items?.first { $0.title == "Sken" }), to: "Dohoda")
        XCTAssertNil(shelf.problem)
        XCTAssertEqual(Set(shelf.found.map(\.title)), ["Zmluva", "Dohoda"])
        try manager.removeItem(at: root)
        await shelf.refresh()
        XCTAssertTrue(shelf.unavailable)
    }

    /// A folder of its own, as the apps use for a file they send.
    private func outbox() throws -> URL {
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testCopyLeavesTheDocumentAsItIsAndHasNoSizeLimit() throws {
        let outbox = try outbox(), sent = outbox.appendingPathComponent("Žiadosť 2026-12-25 14.05.pdf")
        try DocumentLibrary.add(signed, filename: "Žiadosť.pdf", to: grant)
        try DocumentLibrary.copy("Žiadosť.pdf", to: sent, from: grant)
        XCTAssertEqual(try Data(contentsOf: sent), signed)
        XCTAssertEqual(try DocumentLibrary.read("Žiadosť.pdf", from: grant), signed)
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: root.path).count, 1)

        let large = plain + Data(count: DocumentLibrary.maxBytes + 1 - plain.count), copy = outbox.appendingPathComponent("large.pdf")
        try large.write(to: root.appendingPathComponent("large.pdf"))
        XCTAssertThrowsError(try DocumentLibrary.read("large.pdf", from: grant)) {
            guard case DocumentLibrary.Failure.size = $0 else { return XCTFail("\($0)") }
        }
        try DocumentLibrary.copy("large.pdf", to: copy, from: grant)
        XCTAssertTrue(try Data(contentsOf: copy) == large)
    }

    func testCopyRefusesWhatIsNoDocumentOfTheFolderAndLeavesNothing() throws {
        let outbox = try outbox(), target = outbox.appendingPathComponent("x.pdf")
        let outside = outbox.appendingPathComponent("outside.pdf")
        try plain.write(to: outside)
        try DocumentLibrary.add(signed, filename: "a.pdf", to: grant)
        try manager.createSymbolicLink(at: root.appendingPathComponent("link.pdf"), withDestinationURL: outside)
        try manager.createDirectory(at: root.appendingPathComponent("folder.pdf"), withIntermediateDirectories: false)
        for name in ["link.pdf", "folder.pdf", "missing.pdf", "../\(outbox.lastPathComponent)/outside.pdf"] {
            XCTAssertThrowsError(try DocumentLibrary.copy(name, to: target, from: grant), name)
        }
        XCTAssertThrowsError(try DocumentLibrary.copy("a.pdf", to: outbox.appendingPathComponent("none/x.pdf"), from: grant))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: outbox.path), ["outside.pdf"])
        XCTAssertThrowsError(try DocumentLibrary.copy("a.pdf", to: outside, from: grant))
        XCTAssertEqual(try Data(contentsOf: outside), plain, "replaced or removed a file that was there")
    }

    @MainActor func testShelfSaysWhetherAddingAndCopyingSucceeded() async throws {
        let shelf = DocumentShelf(), outbox = try outbox()
        let pdf = outbox.appendingPathComponent("Zmluva.pdf"), other = outbox.appendingPathComponent("source.bin")
        try plain.write(to: pdf)
        try Data("not a document".utf8).write(to: other)
        var added = await shelf.add([pdf])
        XCTAssertFalse(added, "no folder is connected")
        let following = Task { await shelf.follow(grant) }
        defer { following.cancel() }
        for _ in 0..<100 where shelf.items == nil { try await Task.sleep(for: .milliseconds(20)) }
        added = await shelf.add([other])
        XCTAssertFalse(added)
        added = await shelf.add([pdf])
        XCTAssertTrue(added)
        XCTAssertNil(shelf.problem)

        let item = try XCTUnwrap(shelf.items?.first), sent = outbox.appendingPathComponent("sent.pdf")
        var copied = await shelf.copy(item, to: sent)
        XCTAssertTrue(copied)
        XCTAssertNil(shelf.problem)
        XCTAssertEqual(try Data(contentsOf: sent), plain)
        copied = await shelf.copy(item, to: outbox.appendingPathComponent("none/x.pdf"))
        XCTAssertFalse(copied)
        XCTAssertEqual(shelf.problem, "Dokument sa nepodarilo pripraviť na poslanie.")
        try manager.removeItem(at: item.url)
        copied = await shelf.copy(item, to: outbox.appendingPathComponent("gone.pdf"))
        XCTAssertFalse(copied)
        XCTAssertEqual(shelf.problem, DocumentLibrary.Failure.missing.errorDescription)
        XCTAssertFalse(manager.fileExists(atPath: outbox.appendingPathComponent("gone.pdf").path))
    }

    func testFindsThePhoneFolderOnlyWhenItExists() throws {
        XCTAssertNil(PhoneOutputFolder.phoneDocuments(home: root))
        let folder = root.appendingPathComponent("Library/Mobile Documents/iCloud~sk~humanintheloop~chevron7/Documents")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let found = try XCTUnwrap(PhoneOutputFolder.phoneDocuments(home: root))
        let own = try PhoneOutputFolder.bookmark(found)
        XCTAssertFalse(PhoneOutputFolder.isAutomatic(own))
        XCTAssertEqual(PhoneOutputFolder.displayName(for: try PhoneOutputFolder.resolve(own)), "iCloud Drive › Chevron7 PDF")
        XCTAssertEqual(try PhoneOutputFolder.inkRoot(own).lastPathComponent, "iCloud~sk~humanintheloop~chevron7", "ink next to PDFs")
        XCTAssertEqual(try PhoneOutputFolder.inkRoot(grant).lastPathComponent, root.lastPathComponent)
        try DocumentLibrary.add(plain, filename: "a.pdf", to: own)
        XCTAssertEqual(try DocumentLibrary.list(own).map(\.title), ["a"])

        // The trial app has its own home with a link to the folder. The system panel must get the folder itself.
        let trial = root.appendingPathComponent("trial", isDirectory: true)
        let mobile = "Library/Mobile Documents"
        try FileManager.default.createDirectory(at: trial.appendingPathComponent(mobile), withIntermediateDirectories: true)
        let container = found.deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(
            at: trial.appendingPathComponent(mobile).appendingPathComponent(container.lastPathComponent), withDestinationURL: container)
        XCTAssertEqual(PhoneOutputFolder.phoneDocuments(home: trial)?.path, found.path)
    }
}
