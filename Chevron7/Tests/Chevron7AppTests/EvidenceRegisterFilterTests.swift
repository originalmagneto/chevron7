// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import Chevron7Kit
import Chevron7TestSupport
@testable import Chevron7App

/// The Register's environment filter beside the status filter and the search.
final class EvidenceRegisterFilterTests: XCTestCase {
    private let production = record(name: "Ostrá", mode: .production)
    private let test = record(name: "Testovacia", mode: .test, status: .rejected)
    private let demo = record(name: "Skúšobná", mode: .demo)
    private let old = record(name: "Stará", mode: nil)

    private var all: [EvidenceRecord] { [production, test, demo, old] }

    private func names(_ environment: EvidenceRegisterFilter.Environment,
                       status: EvidenceRecord.Status? = nil, text: String = "") -> [String] {
        EvidenceRegisterFilter.apply(all, status: status, environment: environment, text: text).map(\.originalName)
    }

    func testEachEnvironmentShowsOnlyItsRows() {
        XCTAssertEqual(names(.all), ["Ostrá", "Testovacia", "Skúšobná", "Stará"])
        XCTAssertEqual(names(.production), ["Ostrá"])
        XCTAssertEqual(names(.test), ["Testovacia"])
        XCTAssertEqual(names(.demo), ["Skúšobná"])
    }

    func testARowWithoutAStoredModeMatchesOnlyAllEnvironments() {
        for environment in EvidenceRegisterFilter.Environment.allCases where environment != .all {
            XCTAssertFalse(names(environment).contains("Stará"), "\(environment)")
        }
    }

    func testCombinesWithStatusAndSearch() {
        XCTAssertEqual(names(.test, status: .rejected), ["Testovacia"])
        XCTAssertEqual(names(.production, status: .rejected), [])
        XCTAssertEqual(names(.all, text: "skúšob"), ["Skúšobná"])
        XCTAssertEqual(names(.demo, text: "ostrá"), [])
    }

    func testEnvironmentCountsAsAnActiveFilter() {
        XCTAssertFalse(EvidenceRegisterFilter.isActive(status: nil, environment: .all, text: "  "))
        XCTAssertTrue(EvidenceRegisterFilter.isActive(status: nil, environment: .test, text: ""))
        XCTAssertTrue(EvidenceRegisterFilter.isActive(status: .processed, environment: .all, text: ""))
    }

    func testEditingAndSwitchingFiltersPreservesFullSearchResults() {
        let store = LocalEvidenceStore(directory: makeTemporaryDirectory("register-search"))
        var numbered = production
        numbered.evidenceNumber = "1234-260924-88"
        var unnamed = old
        unnamed.evidenceNumber = nil
        unnamed.newDocumentName = "Výstup 123.pdf"
        for record in [numbered, unnamed, test, demo] { store.upsert(record) }

        var rows = EvidenceRegisterFilter.Rows()
        rows.text = "1"
        rows.reload(from: store)
        for text in ["12", "123", "1234-", "1234-260924-8", "1234-260924-89", "123", "1",
                     "o", "ostra", "ostra\u{301}", "OSTRÁ", "  ", "\n", "Výstup 123", ""] {
            rows.text = text
            let expected = EvidenceRegisterFilter.apply(store.records, status: nil, environment: .all, text: text)
            XCTAssertEqual(rows.filtered.map(\.id), expected.map(\.id), text)
        }

        rows.text = "1563"
        rows.status = .processed
        XCTAssertEqual(rows.filtered.map(\.id), [demo.id])
        rows.environment = .test
        XCTAssertTrue(rows.filtered.isEmpty)
        rows.status = .rejected
        XCTAssertEqual(rows.filtered.map(\.id), [test.id])
        rows.environment = .all
        rows.status = nil
        XCTAssertEqual(Set(rows.filtered.map(\.id)), [test.id, demo.id])
    }

    func testReloadTracksEditsDeletionAndStoresWithTheSameRevision() {
        let first = LocalEvidenceStore(directory: makeTemporaryDirectory("register-one"))
        let second = LocalEvidenceStore(directory: makeTemporaryDirectory("register-two"))
        first.upsert(production)
        second.upsert(test)
        XCTAssertEqual(first.snapshot().revision, second.snapshot().revision)

        var rows = EvidenceRegisterFilter.Rows()
        rows.text = "1563"
        rows.reload(from: first)
        rows.reload(from: first)
        XCTAssertEqual(rows.filtered.map(\.id), [production.id])
        rows.reload(from: second)
        XCTAssertEqual(rows.filtered.map(\.id), [test.id])

        var edited = test
        edited.originalName = "Zmenená"
        edited.status = .processed
        second.upsert(edited)
        rows.reload(from: second)
        XCTAssertEqual(rows.filtered.first?.originalName, edited.originalName)
        XCTAssertEqual(rows.filtered.first?.status, .processed)
        edited.evidenceNumber = nil
        second.upsert(edited)
        rows.reload(from: second)
        XCTAssertTrue(rows.filtered.isEmpty)
        XCTAssertEqual(rows.records.map(\.id), [test.id])
        rows.text = "zmenená"
        XCTAssertEqual(rows.filtered.map(\.id), [test.id])
        second.delete(id: test.id)
        rows.reload(from: second)
        XCTAssertTrue(rows.filtered.isEmpty)
        XCTAssertTrue(rows.records.isEmpty)
    }

    func testLabels() {
        XCTAssertEqual(EvidenceRegisterFilter.Environment.allCases.map(\.label),
                       ["Všetky prostredia", "Ostrá evidencia", "Testovacia evidencia", "Skúšobný režim"])
    }

    private static func record(name: String, mode: AppSettings.EZZKMode?,
                               status: EvidenceRecord.Status = .processed) -> EvidenceRecord {
        EvidenceRecord(status: status, direction: .paperToElectronic,
                       originalName: name, newDocumentName: name + ".pdf", evidenceNumber: "1563-260924-1",
                       fingerprintSHA256Hex: "ab", attestationXML: "<x/>",
                       conversionTime: Date(), performingPersonName: "JUDr. Test Testovací",
                       securityElementCount: 0, totalPages: 1, totalSheets: 1, ezzkMode: mode)
    }
}
