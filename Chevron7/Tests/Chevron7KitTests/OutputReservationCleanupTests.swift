// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7Kit

/// Signing used to leave zero-byte hidden files such as
/// `.dokument_signed.pdf.<UUID>.<random>` next to the user's document: every
/// input signature check reserved an output it never finalized nor removed.
/// Each test runs a fake signing helper in a temporary directory and checks
/// that nothing but the source (and a finalized output) is left there.
final class OutputReservationCleanupTests: XCTestCase {
    private var directory: URL!
    private var engines: [AutogramCLIEngine] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "OutputReservationCleanupTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for engine in engines { await engine.cancel() }
        engines = []
        try? FileManager.default.removeItem(at: directory)
    }

    func testInspectLeavesNothingNextToTheSource() async throws {
        let source = try makeSource()
        let engine = try makeEngine(script: """
            IFS= read -r line
            id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
            printf '{"protocolVersion":1,"type":"inspection.completed","sessionId":"%s","emittedAt":"2026-09-24T10:00:00Z","fileId":"inspect-0","payload":{}}\\n' "$id"
            printf '{"protocolVersion":1,"type":"session.completed","sessionId":"%s","emittedAt":"2026-09-24T10:00:00Z","payload":{}}\\n' "$id"
            """)

        let inspections = try await engine.inspect(files: [PDFItemDescriptor(id: "inspect-0", sourceURL: source)])

        XCTAssertEqual(inspections.flatMap(\.files).map(\.isSignable), [true])
        XCTAssertEqual(try directoryContents(), ["dokument.pdf"])
    }

    func testFailedInspectLeavesNothingNextToTheSource() async throws {
        let source = try makeSource()
        let engine = try makeEngine(script: "exit 1")

        do {
            _ = try await engine.inspect(files: [PDFItemDescriptor(id: "inspect-0", sourceURL: source)])
            XCTFail("A helper that exits without a response must fail the inspection.")
        } catch {}

        XCTAssertEqual(try directoryContents(), ["dokument.pdf"])
    }

    func testValidateLeavesNothingNextToTheSource() async throws {
        let source = try makeSource()
        let engine = try makeEngine(script: """
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
              printf '{"protocolVersion":2,"requestId":"%s","type":"validation.completed","emittedAt":"2026-09-24T10:00:00Z","fileId":"validate-0","payload":{}}\\n' "$id"
              printf '{"protocolVersion":2,"requestId":"%s","type":"request.completed","emittedAt":"2026-09-24T10:00:00Z","payload":{}}\\n' "$id"
            done
            """)

        let inspections = try await engine.validate(files: [PDFItemDescriptor(id: "validate-0", sourceURL: source)])

        XCTAssertEqual(inspections.flatMap(\.files).map(\.id), ["validate-0"])
        XCTAssertEqual(try directoryContents(), ["dokument.pdf"])
    }

    /// The helper reports the file as signed but writes something that is not a
    /// PDF, so finalizing refuses it. The rejected temporary output must go.
    func testSignWhoseOutputIsRejectedLeavesNothingBehind() async throws {
        let source = try makeSource()
        let engine = try makeEngine(script: """
            IFS= read -r line
            id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
            target=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"target":"([^"]+)".*/\\1/')
            printf 'not a pdf' > "$target"
            printf '{"protocolVersion":1,"type":"file.completed","sessionId":"%s","emittedAt":"2026-09-24T10:00:00Z","fileId":"document","payload":{}}\\n' "$id"
            printf '{"protocolVersion":1,"type":"session.completed","sessionId":"%s","emittedAt":"2026-09-24T10:00:00Z","payload":{}}\\n' "$id"
            """)

        let events = try await collect(engine.sign(request: signRequest(source: source)))

        XCTAssertTrue(events.contains { if case .failed("document", _) = $0 { true } else { false } })
        XCTAssertEqual(try directoryContents(), ["dokument.pdf"])
    }

    func testSignThatFinalizesKeepsOnlyTheSignedOutput() async throws {
        let source = try makeSource()
        let engine = try makeEngine(script: """
            IFS= read -r line
            id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
            target=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"target":"([^"]+)".*/\\1/')
            printf '%%PDF-1.7\\n%%%%EOF\\n' > "$target"
            printf '{"protocolVersion":1,"type":"file.completed","sessionId":"%s","emittedAt":"2026-09-24T10:00:00Z","fileId":"document","payload":{}}\\n' "$id"
            printf '{"protocolVersion":1,"type":"session.completed","sessionId":"%s","emittedAt":"2026-09-24T10:00:00Z","payload":{}}\\n' "$id"
            """)

        let events = try await collect(engine.sign(request: signRequest(source: source)))

        XCTAssertTrue(events.contains { if case .completed("document", _, _) = $0 { true } else { false } })
        XCTAssertEqual(try directoryContents(), ["dokument.pdf", "dokument_signed.pdf"])
    }

    func testSignThatFailsLeavesNothingBehind() async throws {
        let source = try makeSource()
        let engine = try makeEngine(script: """
            IFS= read -r line
            id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"requestId":"([^"]+)".*/\\1/')
            target=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"target":"([^"]+)".*/\\1/')
            printf 'partial' > "$target"
            printf '{"protocolVersion":1,"type":"session.failed","sessionId":"%s","emittedAt":"2026-09-24T10:00:00Z","payload":{"code":"SIGNING_FAILED"}}\\n' "$id"
            """)

        do {
            _ = try await collect(engine.sign(request: signRequest(source: source)))
            XCTFail("A failed session must fail the signing stream.")
        } catch {}

        XCTAssertEqual(try directoryContents(), ["dokument.pdf"])
    }

    func testBatchPreviewsShareNamesWithoutReservingFilesAndRecheckDisk() throws {
        let source = try makeSource()
        let service = OutputService()
        var batch = OutputService.PreviewBatch()
        let first = try service.previewUniqueSibling(for: source, batch: &batch)
        XCTAssertEqual(first.lastPathComponent, "dokument_podpisane.pdf")
        XCTAssertEqual(try directoryContents(), ["dokument.pdf"])

        let collision = directory.appending(path: "dokument_podpisane (2).pdf")
        try Data("keep".utf8).write(to: collision)
        let second = try service.previewUniqueSibling(for: source, batch: &batch)
        XCTAssertEqual(second.lastPathComponent, "dokument_podpisane (3).pdf")
        let alias = directory.appendingPathComponent("sub/../dokument_podpisane.pdf", isDirectory: false)
        XCTAssertEqual(try service.previewUniqueSibling(for: source, occupiedURLs: [alias]), second)

        var nextPass = OutputService.PreviewBatch()
        XCTAssertEqual(try service.previewUniqueSibling(for: source, batch: &nextPass), first)
        try Data("arrived".utf8).write(to: first)
        let reservation = try service.reserveUniqueSibling(for: source)
        defer { service.discard(reservation) }
        XCTAssertEqual(reservation.finalURL, second)
        XCTAssertEqual(try Data(contentsOf: first), Data("arrived".utf8))
        XCTAssertEqual(try Data(contentsOf: collision), Data("keep".utf8))
    }

    func testRepeatedPreviewReusesReleasedDiskNamesButNeverEarlierPreviews() throws {
        let source = try makeSource()
        let service = OutputService()
        var batch = OutputService.PreviewBatch()
        func next() throws -> String {
            try service.previewUniqueSibling(for: source, batch: &batch).lastPathComponent
        }

        let first = directory.appending(path: "dokument_podpisane.pdf")
        let fourth = directory.appending(path: "dokument_podpisane (4).pdf")
        try Data("existing".utf8).write(to: first)
        XCTAssertEqual(try next(), "dokument_podpisane (2).pdf")
        XCTAssertEqual(try next(), "dokument_podpisane (3).pdf")
        try Data("arrived".utf8).write(to: fourth)
        XCTAssertEqual(try next(), "dokument_podpisane (5).pdf")
        try FileManager.default.removeItem(at: first)
        XCTAssertEqual(try next(), "dokument_podpisane.pdf")
        try FileManager.default.removeItem(at: fourth)
        XCTAssertEqual(try next(), "dokument_podpisane (4).pdf")
        XCTAssertEqual(try next(), "dokument_podpisane (6).pdf")
    }

    func testRepeatedPreviewKeepsRelatedStemsAndDestinationsSeparate() throws {
        let source = try makeSource()
        let service = OutputService()
        let alt = directory.appending(path: "Output", directoryHint: .isDirectory)
        var batch = OutputService.PreviewBatch()
        func next(_ stem: String, _ ext: String = "pdf", in folder: URL? = nil) throws -> String {
            try service.previewUniqueSibling(for: source, in: folder, stem: stem, stemSuffix: "",
                                             outputExtension: ext, batch: &batch).lastPathComponent
        }
        XCTAssertEqual(try next("A"), "A.pdf")
        XCTAssertEqual(try next("A (2)"), "A (2).pdf")
        XCTAssertEqual(try next("A"), "A (3).pdf")
        XCTAssertEqual(try next("A"), "A (4).pdf")
        XCTAssertEqual(try next("A", "asice"), "A.asice")
        XCTAssertEqual(try next("A", in: alt), "A.pdf")
        XCTAssertEqual(try next("A", in: alt), "A (2).pdf")
        XCTAssertFalse(FileManager.default.fileExists(atPath: alt.path))
    }

    func testBatchPreviewMatchesPublishedNamesWhenFallbackFolderDoesNotExistYet() throws {
        let source = try makeSource()
        let service = OutputService()
        let folder = directory.appending(path: "Output", directoryHint: .isDirectory)
        let stems = ["Žiadosť", "žiadosť", "Žiadost\u{30C}", "Žiadosť", "Žiadosť", "žiadosť"]
        var batch = OutputService.PreviewBatch()
        let planned = try stems.map {
            try service.previewUniqueSibling(for: source, in: folder, stem: $0, batch: &batch)
        }
        let alternate = try service.previewUniqueSibling(
            for: source, in: folder, stem: stems[1], occupiedURLs: [planned[0]])
        XCTAssertEqual(alternate, planned[1])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for (index, stem) in stems.enumerated() {
            let reservation = try service.reserveUniqueSibling(for: source, in: folder, stem: stem)
            defer { service.discard(reservation) }
            try Data(contentsOf: source).write(to: reservation.temporaryURL)
            try service.finalize(reservation)
            XCTAssertEqual(reservation.finalURL.lastPathComponent, planned[index].lastPathComponent)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, stems.count)
    }

    func testPreviewOnlyFoldsCaseForVolumesKnownToIgnoreIt() {
        let first = directory.appending(path: "Údaje.pdf")
        let variant = directory.appending(path: "u\u{301}daje.PDF")
        for sensitive in [true, false, nil] as [Bool?] {
            var batch = OutputService.PreviewBatch()
            var checks = 0
            let lookup: (URL) -> Bool? = { _ in
                checks += 1
                return sensitive
            }
            XCTAssertTrue(batch.insert(first, caseSensitive: lookup))
            XCTAssertFalse(batch.insert(first, caseSensitive: lookup))
            XCTAssertTrue(batch.insert(directory.appending(path: "Údaje.asice"), caseSensitive: lookup))
            XCTAssertTrue(batch.insert(directory.appending(path: "other/údaje.pdf"), caseSensitive: lookup))
            XCTAssertEqual(checks, 0)
            XCTAssertEqual(batch.insert(variant, caseSensitive: lookup), sensitive != false)
            XCTAssertEqual(checks, 1)
        }
    }

    func testBatchPreviewsRefuseLinkedSourcesAndFoldersAndSkipDanglingTargets() throws {
        let source = try makeSource()
        let service = OutputService()
        var batch = OutputService.PreviewBatch()
        let sourceLink = directory.appending(path: "link.pdf")
        let folderLink = directory.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: sourceLink, withDestinationURL: source)
        try FileManager.default.createSymbolicLink(at: folderLink, withDestinationURL: directory)
        XCTAssertThrowsError(try service.previewUniqueSibling(for: sourceLink, batch: &batch)) {
            XCTAssertEqual($0 as? OutputServiceError, .unsafeSource)
        }
        XCTAssertThrowsError(try service.previewUniqueSibling(for: source, in: folderLink, batch: &batch)) {
            XCTAssertEqual($0 as? OutputServiceError, .unsafeTarget)
        }

        let dangling = directory.appending(path: "dokument_podpisane.pdf")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: directory.appending(path: "missing"))
        let planned = try service.previewUniqueSibling(for: source, batch: &batch)
        XCTAssertEqual(planned.lastPathComponent, "dokument_podpisane (2).pdf")
    }

    func testDiscardRemovesOnlyTheReservedTemporaryFile() throws {
        let source = try makeSource()
        let service = OutputService()
        let reservation = try service.reserve(for: source)
        let neighbour = directory.appending(path: "dokument_signed.pdf.keep")
        try Data("keep".utf8).write(to: neighbour)

        XCTAssertTrue(FileManager.default.fileExists(atPath: reservation.temporaryURL.path))
        service.discard(reservation)
        service.discard(reservation)

        XCTAssertEqual(try directoryContents(), ["dokument.pdf", "dokument_signed.pdf.keep"])
    }

    /// A reservation whose temporary path was replaced by a symbolic link must
    /// not delete anything: the link is not a file this app created.
    func testDiscardLeavesASymbolicLinkAlone() throws {
        let source = try makeSource()
        let service = OutputService()
        let reservation = try service.reserve(for: source)
        try FileManager.default.removeItem(at: reservation.temporaryURL)
        try FileManager.default.createSymbolicLink(at: reservation.temporaryURL, withDestinationURL: source)

        service.discard(reservation)

        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: reservation.temporaryURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    // MARK: - Helpers

    private func makeSource() throws -> URL {
        let url = directory.appending(path: "dokument.pdf")
        try Data("%PDF-1.7\n%%EOF\n".utf8).write(to: url)
        return url
    }

    private func makeEngine(script body: String) throws -> AutogramCLIEngine {
        let helper = directory.deletingLastPathComponent()
            .appending(path: "fake-helper-\(UUID().uuidString).sh")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: helper) }
        let engine = AutogramCLIEngine(configuration: ProcessConfiguration(executableURL: helper, timeout: .seconds(20)))
        engines.append(engine)
        return engine
    }

    /// Baseline B needs no timestamp, so the app's timestamp preferences are never read.
    private func signRequest(source: URL) -> EngineSigningRequest {
        EngineSigningRequest(sessionID: UUID(), driverID: "secure_store", certificateSerial: "1",
                             pin: Secret("1234"), files: [SigningFile(id: "document", sourceURL: source)],
                             outputFormat: .pades, signatureLevelOverride: "PAdES_BASELINE_B")
    }

    private func collect(_ stream: AsyncThrowingStream<SigningEvent, Error>) async throws -> [SigningEvent] {
        var events: [SigningEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    /// Everything in the directory, hidden files included.
    private func directoryContents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
    }
}
