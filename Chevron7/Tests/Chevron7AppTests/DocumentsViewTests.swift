// SPDX-License-Identifier: EUPL-1.2
import AppKit
@testable import Chevron7Kit
import Chevron7TestSupport
import XCTest
@testable import Chevron7App

/// The work behind Dokumenty on the Mac. Temporary folders and synthetic bytes only.
@MainActor
final class DocumentsViewTests: XCTestCase {
    private static let page: Data = {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }()

    /// Covers what the row button does. A click needs a visible window, so it is not covered here.
    func testListedFileOpensForSigning() async throws {
        let folder = makeTemporaryDirectory("documents")
        let grant = try PhoneOutputFolder.bookmark(folder)
        try DocumentLibrary.add(Self.page, filename: "Zmluva.pdf", to: grant)
        let settings = makeSettingsStore()
        let store = SigningSessionStore(
            signingProvider: DemoSigningProvider(), settingsStore: settings,
            recentDocumentStore: RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults()))
        XCTAssertTrue(store.canOpenDocuments)
        let item = try XCTUnwrap(try DocumentLibrary.list(grant).first)
        XCTAssertEqual(item.isSigned, false)
        await store.loadDocument(at: item.url)
        XCTAssertEqual(store.step, .prepare)
        XCTAssertEqual(store.document?.pageCount, 1)
    }

    /// A container signed on the Mac must reach the folder whole, not as the PDF it was previewed from.
    func testCopyUsesTheSignedBytesOfTheSavedFile() throws {
        let container = Data([0x50, 0x4b, 3, 4]), folder = URL(fileURLWithPath: "/synthetic")
        let asic = SignedConversionResult(pdfData: Self.page, asicData: container, signedAt: Date(), signatureLabel: "", isLegallyBinding: true)
        let pdf = SignedConversionResult(pdfData: Self.page, asicData: nil, signedAt: Date(), signatureLabel: "", isLegallyBinding: true)
        XCTAssertEqual(asic.savedBytes(as: folder.appendingPathComponent("a.asice")), container)
        XCTAssertNil(asic.savedBytes(as: folder.appendingPathComponent("a.pdf")))
        XCTAssertEqual(pdf.savedBytes(as: folder.appendingPathComponent("a.pdf")), Self.page)
        XCTAssertNil(pdf.savedBytes(as: folder.appendingPathComponent("a.asice")))
    }

    /// The Mac signs into .asice by default and saves next to the source, therefore into Dokumenty.
    func testListedContainerOpensForAFurtherSignature() async throws {
        let folder = makeTemporaryDirectory("documents")
        let grant = try PhoneOutputFolder.bookmark(folder)
        let samples = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../engine/src/test/resources/digital/slovensko/autogram").standardizedFileURL
        let source = samples.appendingPathComponent("sample_pdf_xades.asice")
        try DocumentLibrary.add(contentsOf: source, to: grant)
        let item = try XCTUnwrap(try DocumentLibrary.list(grant).first)
        XCTAssertEqual(item.isSigned, true)
        let settings = makeSettingsStore()
        let store = SigningSessionStore(
            signingProvider: DemoSigningProvider(), settingsStore: settings,
            recentDocumentStore: RecentDocumentStore(settingsStore: settings, defaults: MemoryUserDefaults()))
        await store.loadDocument(at: item.url)
        XCTAssertEqual(store.step, .prepare)
        XCTAssertEqual(store.sourceSignatureKind, .asicContainer)
    }

    func testShelfAddsRenamesAndRemoves() async throws {
        let folder = makeTemporaryDirectory("documents"), outside = makeTemporaryDirectory("outside")
        let source = outside.appendingPathComponent("Návrh.pdf"), text = outside.appendingPathComponent("list.pdf")
        try Self.page.write(to: source)
        try Data("text".utf8).write(to: text)
        let shelf = DocumentShelf(), grant = try PhoneOutputFolder.bookmark(folder)
        let following = Task { await shelf.follow(grant) }
        defer { following.cancel() }
        for _ in 0..<50 where shelf.items == nil { try await Task.sleep(for: .milliseconds(50)) }
        await shelf.add([text, source])
        XCTAssertNotNil(shelf.problem, "a file that is no PDF must be reported")
        XCTAssertEqual(shelf.items?.map(\.name), ["Návrh.pdf"])
        await shelf.rename(try XCTUnwrap(shelf.items?.first), to: "Zmluva")
        XCTAssertEqual(shelf.items?.map(\.name), ["Zmluva.pdf"])
        XCTAssertNil(shelf.problem)
        shelf.search = "nic"
        XCTAssertTrue(shelf.found.isEmpty)
        shelf.search = "zmlu"
        XCTAssertEqual(shelf.found.count, 1)
        try DocumentLibrary.remove("Zmluva.pdf", from: grant) { try FileManager.default.removeItem(at: $0) }
        await shelf.refresh()
        XCTAssertEqual(shelf.items, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "the original stays")
    }
}
