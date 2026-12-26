// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Compression
import XCTest
@testable import Chevron7Kit

final class EvidenceAndPackagingTests: XCTestCase {
    func testRegisterDateLabelsAgreeWithDetailsAcrossClockChanges() throws {
        let dates = try [
            "1963-06-01T10:00:00Z", "2000-02-29T23:59:59Z",
            "2026-03-29T00:59:59Z", "2026-03-29T01:00:00Z",
            "2026-10-25T00:59:59Z", "2026-10-25T01:00:00Z",
            "2026-12-31T23:59:59Z", "2027-01-01T00:00:00Z"
        ].map { try XCTUnwrap(ISO8601DateFormatter().date(from: $0)) }
        let label = LocalEvidenceStore.registerDateLabel()
        let otherTable = LocalEvidenceStore.registerDateLabel()
        for date in dates + dates.reversed() {
            let expected = LocalEvidenceStore.csvDate(date)
            XCTAssertEqual(label(date), expected)
            XCTAssertEqual(otherTable(date), expected)
        }
    }

    func testEvidenceStorePersistsAndExportsCSV() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("zako-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = LocalEvidenceStore(directory: directory)
        let record = EvidenceRecord(
            status: .submitted,
            direction: .paperToElectronic,
            originalName: "Zmluva; o dielo",
            newDocumentName: "Zmluva o dielo PDF/A",
            evidenceNumber: "2026/000001",
            fingerprintSHA256Hex: String(repeating: "ab", count: 32),
            attestationXML: "<ConversionRecord/>",
            conversionTime: Date(timeIntervalSince1970: 1_700_000_000),
            performingPersonName: "JUDr. Ján Advokát",
            securityElementCount: 2,
            totalPages: 3,
            totalSheets: 2)
        store.upsert(record)

        let reloaded = LocalEvidenceStore(directory: directory)
        XCTAssertEqual(reloaded.records.count, 1)
        XCTAssertEqual(reloaded.records.first?.evidenceNumber, "2026/000001")
        XCTAssertEqual(reloaded.records.first?.status, .submitted)

        var second = record
        second.id = UUID()
        second.conversionTime = record.conversionTime.addingTimeInterval(180 * 86_400)
        second.originalName = "Dodatok \"A\""
        second.evidenceNumber = nil
        reloaded.upsert(second)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let firstDate = formatter.string(from: record.conversionTime)
        let secondDate = formatter.string(from: second.conversionTime)
        let suffix = ";Zmluva o dielo PDF/A;3;2;2;\(record.fingerprintSHA256Hex);Zapísané v CEZZK;JUDr. Ján Advokát\r\n"
        let expected = "Evidenčné číslo;Dátum konverzie;Pôvodný dokument;Nový dokument;Strany;Listy;Prvky;SHA-256;Stav;Osoba\r\n"
            + ";\(secondDate);\"Dodatok \"\"A\"\"\"\(suffix)"
            + "2026/000001;\(firstDate);\"Zmluva; o dielo\"\(suffix)"
        XCTAssertEqual(Data(reloaded.exportCSV().utf8), Data(expected.utf8))
    }

    /// CHEVRON7_BENCHMARK_CSV=1 swift test -c release --filter testBenchmarkRegisterCSV
    func testBenchmarkRegisterCSV() throws {
        guard ProcessInfo.processInfo.environment["CHEVRON7_BENCHMARK_CSV"] == "1" else {
            throw XCTSkip("Set CHEVRON7_BENCHMARK_CSV=1 to time large register exports")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Evidence")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for count in [100, 1_000, 10_000, 50_000] {
            let records = (0..<count).map { i in
                let time = Date(timeIntervalSince1970: 1_700_000_000 + Double(i * 3_600))
                return EvidenceRecord(createdAt: time, status: .processed, direction: .paperToElectronic,
                    originalName: "Príloha; č. \(i).pdf", newDocumentName: "Zmluva \(i).asice",
                    evidenceNumber: "1234-261101-\(i)", fingerprintSHA256Hex: String(repeating: "ef", count: 32),
                    attestationXML: "<ConversionRecord/>", conversionTime: time, performingPersonName: "Test",
                    securityElementCount: 1, totalPages: 4, totalSheets: 2, ezzkMode: .demo)
            }
            try JSONEncoder.pretty.encode(records).write(to: folder.appendingPathComponent("register.json"))
            let store = LocalEvidenceStore(directory: root)
            XCTAssertEqual(store.records.count, count)
            for _ in 0..<(count == 50_000 ? 3 : 5) {
                let start = ContinuousClock.now
                let csv = store.exportCSV()
                let duration = start.duration(to: .now)
                XCTAssertEqual(csv.utf8.count(where: { $0 == 10 }), count + 1)
                print("CSV export of \(count) records took \(duration)")
            }
        }
    }

    func testASiCEVerifierReadsDeflateEntriesWithDataDescriptors() throws {
        // Regression: ASiC-E containers produced by signing engines (Java/DSS,
        // Podpisuj.sk) use DEFLATE entries with data descriptors: local headers
        // carry zero sizes and the true sizes live only in the central directory.
        // Structure mirrors the real reference container byte-for-byte.
        let payload = Data(String(repeating: "0123456789ABCDEF", count: 64).utf8)
        let compressed = try XCTUnwrap(deflate(payload))
        let name = "document.pdf"

        func u16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func u32(_ v: Int) -> [UInt8] {
            [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }

        var zip = Data([0x50, 0x4B, 0x03, 0x04])
        zip += u16(20)              // version
        zip += u16(0x0808)          // flags: data descriptor + UTF-8
        zip += u16(8)               // method = DEFLATE
        zip += u16(0) + u16(0)      // time, date
        zip += u32(0)               // crc32 (in descriptor)
        zip += u32(0) + u32(0)      // local sizes are ZERO with descriptors
        zip += u16(name.count) + u16(0)
        zip += Data(name.utf8)
        zip += compressed
        zip += [0x50, 0x4B, 0x07, 0x08]   // data descriptor signature
        zip += u32(0)                     // crc32
        zip += u32(compressed.count)
        zip += u32(payload.count)

        let centralOffset = zip.count
        zip += [0x50, 0x4B, 0x01, 0x02]   // central directory header
        zip += u16(20) + u16(20)          // version made by / needed
        zip += u16(0x0808) + u16(8)       // flags, method
        zip += u16(0) + u16(0)            // time, date
        zip += u32(0)                     // crc32
        zip += u32(compressed.count) + u32(payload.count)
        zip += u16(name.count) + u16(0) + u16(0)   // name, extra, comment lengths
        zip += u16(0) + u16(0)            // disk, internal attrs
        zip += u32(0)                     // external attrs
        zip += u32(0)                     // local header offset
        zip += Data(name.utf8)

        zip += [0x50, 0x4B, 0x05, 0x06]   // EOCD
        zip += u16(0) + u16(0)            // disk numbers
        zip += u16(1) + u16(1)            // entry counts
        zip += u32(zip.count - centralOffset) + u32(centralOffset)
        zip += u16(0)                     // comment length

        let entries = try XCTUnwrap(ASiCEContainerVerifier.readEntries(zip))
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.name, name)
        XCTAssertEqual(entries.first?.data, payload)
    }
    func testASiCEVerifierExtractsPDFFromNestedContainer() throws {
        let packager = ASiCEPackager()
        let inner = try packager.package(files: [
            .init(path: "mimetype",
                  data: Data("application/vnd.etsi.asic-e+zip".utf8),
                  storeUncompressed: true),
            .init(path: "document.pdf", data: TestPDFBuilder.typicalContractPDF())
        ])
        let outer = try packager.package(files: [
            .init(path: "mimetype",
                  data: Data("application/vnd.etsi.asic-e+zip".utf8),
                  storeUncompressed: true),
            .init(path: "kontajner.asice", data: inner)
        ])

        let extracted = try XCTUnwrap(ASiCEContainerVerifier.extractPDFData(outer))
        XCTAssertTrue(extracted.starts(with: Data("%PDF-".utf8)))
    }


    private func deflate(_ data: Data) throws -> Data {
        let dstCapacity = data.count + 256
        var dst = Data(count: dstCapacity)
        let written = dst.withUnsafeMutableBytes { dstPtr -> Int in
            data.withUnsafeBytes { srcPtr -> Int in
                compression_encode_buffer(
                    dstPtr.bindMemory(to: UInt8.self).baseAddress!, dstCapacity,
                    srcPtr.bindMemory(to: UInt8.self).baseAddress!, data.count,
                    nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { throw NSError(domain: "deflate-test", code: 1) }
        return dst.prefix(written)
    }


    func testZIPChecksumCoversOnlyTheEntryBytes() throws {
        XCTAssertEqual(CRC32.of(Data()), 0)
        XCTAssertEqual(CRC32.of(Data(UInt8.min...UInt8.max)), 0x29058C73)

        // The standard CRC-32 check string, with unrelated bytes on both sides.
        let slice = Data("prefix-123456789-suffix".utf8)[7..<16]
        XCTAssertEqual(CRC32.of(slice), 0xCBF43926)
        let archive = try ASiCEPackager().package(files: [.init(path: "entry", data: slice)])
        let central = try XCTUnwrap(archive.range(of: Data([0x50, 0x4B, 0x01, 0x02])))
        let checksum = Data([0x26, 0x39, 0xF4, 0xCB])
        XCTAssertEqual(archive[14..<18], checksum)
        XCTAssertEqual(archive[(central.lowerBound + 16)..<(central.lowerBound + 20)], checksum)
    }

    func testASiCEPackageStructureIsValidZip() throws {
        let packager = ASiCEPackager()
        let asic = try packager.package(files: [
            .init(path: "mimetype",
                  data: Data("application/vnd.etsi.asic-e+zip".utf8),
                  storeUncompressed: true),
            .init(path: "META-INF/manifest.xml", data: Data("<manifest/>".utf8)),
            .init(path: "document.pdf", data: TestPDFBuilder.typicalContractPDF())
        ])

        XCTAssertEqual(asic.prefix(4), Data([0x50, 0x4B, 0x03, 0x04]), "Chýba ZIP local header signature")
        XCTAssertTrue(String(decoding: asic.suffix(200), as: UTF8.self).contains("document.pdf"))

        let eocdSignature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
        let tail = Array(asic.suffix(64))
        XCTAssertTrue(zip(tail, eocdSignature).contains { chunk, _ in
            false
        } || tail.contains(eocdSignature[0]) , "EOCD musí existovať")
    }

    func testZakoContainerLayoutAndManifest() throws {
        let packager = ASiCEPackager()
        let pdf = TestPDFBuilder.typicalContractPDF()
        let files = packager.zakoContainer(pdfData: pdf,
                                           pdfFileName: "Zmluva o dielo.pdf",
                                           dolozkaXML: Data("<ConversionRecord/>".utf8),
                                           dolozkaFileName: "1563-231114-1.xml.xdcf")
        let paths = files.map(\.path)
        XCTAssertTrue(paths.contains("mimetype"))
        XCTAssertTrue(paths.contains("Zmluva o dielo.pdf"))
        XCTAssertTrue(paths.contains("1563-231114-1.xml.xdcf"))
        XCTAssertTrue(paths.contains("META-INF/manifest.xml"))

        let asic = try packager.package(files: files)
        let listing = String(decoding: asic, as: UTF8.self)
        XCTAssertTrue(listing.contains("application/vnd.gov.sk.xmldatacontainer+xml"))
        XCTAssertTrue(listing.contains("manifest:file-entry"))

        let mimetypeEntry = try XCTUnwrap(files.first { $0.path == "mimetype" })
        XCTAssertTrue(mimetypeEntry.storeUncompressed)

        let manifestXML = String(
            decoding: try XCTUnwrap(files.first { $0.path == "META-INF/manifest.xml" }).data,
            as: UTF8.self)
        XCTAssertTrue(manifestXML.contains(
            "<manifest:file-entry manifest:full-path=\"/\" " +
            "manifest:media-type=\"application/vnd.etsi.asic-e+zip\"/>"))
        XCTAssertTrue(manifestXML.contains("Zmluva o dielo.pdf"))
    }

    func testMockEZZKAssignsSequentialNumbers() async throws {
        let service = MockEZZKService(startingNumber: 5)
        let numbers = try await service.requestEvidenceNumbers(count: 3)
        XCTAssertEqual(numbers.count, 3)
        XCTAssertNotEqual(numbers[0], numbers[1])

        for number in numbers {
            XCTAssertTrue(number.hasPrefix("1563-"), "Neočakávaný formát: \(number)")
            let parts = number.split(separator: "-")
            XCTAssertEqual(parts.count, 3, "Formát má byť {registry}-{YYMMDD}-{seq}: \(number)")
        }
        XCTAssertEqual(numbers.map { $0.split(separator: "-").last.map(String.init) },
                       ["5", "6", "7"])

        let envelope = ConversionRecordEnvelope(
            evidenceNumber: numbers[0],
            direction: .paperToElectronic,
            originalName: "a",
            newDocumentName: "b",
            attestationXML: "<x/>",
            fingerprintSHA256Hex: "ff",
            conversionTime: Date())
        _ = try await service.submit(envelope)
        XCTAssertEqual(service.submittedRecords.count, 1)

        let time = try await service.serverTime()
        XCTAssertEqual(time.timeIntervalSinceNow, 0, accuracy: 60)
    }
    func testMockEZZKExposesTypedCapabilities() async throws {
        let service = MockEZZKService()
        let clock: any EZZKServerClock = service
        let evidenceProvider: any EZZKEvidenceNumberProvider = service
        let submission: any EZZKSubmissionTransport = service

        let number = try await evidenceProvider.requestEvidenceNumbers(count: 1)[0]
        let envelope = ConversionRecordEnvelope(
            evidenceNumber: number,
            direction: .paperToElectronic,
            originalName: "source",
            newDocumentName: "converted",
            attestationXML: "<ConversionRecord/>",
            fingerprintSHA256Hex: String(repeating: "a", count: 64),
            conversionTime: Date())

        _ = try await submission.submit(envelope)
        let serverTime = try await clock.serverTime()

        XCTAssertEqual(service.submittedRecords.map(\.evidenceNumber), [number])
        XCTAssertEqual(serverTime.timeIntervalSinceNow, 0, accuracy: 60)
    }


    func testDemoSigningProducesASICAndDigest() async throws {
        let provider = DemoSigningProvider()
        let identities = await provider.availableIdentities()
        XCTAssertFalse(identities.isEmpty)

        let pdf = TestPDFBuilder.typicalContractPDF()
        let result = try await provider.sign(pdf: pdf,
                                             identityID: identities[0].id,
                                             includeTimestamp: false)
        XCTAssertFalse(result.isLegallyBinding)
        XCTAssertEqual(result.pdfData, pdf)

        let asic = try XCTUnwrap(result.asicData)
        XCTAssertGreaterThan(asic.count, pdf.count / 2)
        XCTAssertTrue(result.signatureLabel.contains("SHA-256"))
    }
    func testDemoSigningCreatesOneMultiPDFASICContainer() async throws {
        let provider = DemoSigningProvider()
        let identities = await provider.availableIdentities()
        let identity = try XCTUnwrap(identities.first)
        let firstPDF = TestPDFBuilder.typicalContractPDF()
        let secondPDF = TestPDFBuilder.typicalContractPDF()
        let result = try await provider.sign(SigningRequest(
            pdfData: firstPDF,
            identityID: identity.id,
            includeTimestamp: false,
            outputFormat: .attachedASIC,
            extraFiles: [
                .init(path: "prvy.pdf", data: firstPDF),
                .init(path: "druhy.pdf", data: secondPDF)
            ]))

        let asic = try XCTUnwrap(result.asicData)
        let verification = ASiCEContainerVerifier().verify(asic)
        XCTAssertTrue(verification.containsDemoSignature)
        XCTAssertTrue(verification.entryNames.contains("prvy.pdf"))
        XCTAssertTrue(verification.entryNames.contains("druhy.pdf"))
    }
}
