// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import PDFKit
@testable import Chevron7Kit

final class PDFAnalysisEngineTests: XCTestCase {
    func testCountsPagesNonEmptyPagesAndSheets() throws {
        let data = TestPDFBuilder.typicalContractPDF()
        let document = try XCTUnwrap(PDFDocument(data: data))

        let engine = PDFAnalysisEngine()
        let analysis = engine.analyze(document: document)

        XCTAssertEqual(analysis.totalPages, 3)
        XCTAssertEqual(analysis.nonEmptyPages, 2)
        XCTAssertEqual(analysis.estimatedSheetsDuplex, 1)
    }

    func testBlankPageDetection() throws {
        let blankData = TestPDFBuilder.singlePageWhitePDF()
        let document = try XCTUnwrap(PDFDocument(data: blankData))
        let engine = PDFAnalysisEngine(blankInkCoverageThreshold: 0.006)

        let analysis = engine.analyze(document: document)
        XCTAssertTrue(analysis.pageAnalyses[0].isEmpty)
        XCTAssertLessThan(analysis.pageAnalyses[0].inkCoverage, 0.006)
    }

    func testCoverageAndBlankDecisionAtThePixelThreshold() throws {
        let size = CGSize(width: 480, height: 100)
        let data = TestPDFBuilder.build(pages: [49, 50, 51].map { pixels in
            (size, { context, _ in
                context.setFillColor(gray: 0, alpha: 1)
                context.fill(CGRect(x: 10, y: 10, width: pixels, height: 1))
            })
        })
        let document = try XCTUnwrap(PDFDocument(data: data))
        let analysis = PDFAnalysisEngine().analyze(document: document)
        let pixels = try (0..<3).map { index in
            PDFAnalysisEngine.inkPixelCount(of: try XCTUnwrap(document.page(at: index)))
        }
        XCTAssertEqual(pixels, [49, 50, 51])
        XCTAssertEqual(analysis.pageAnalyses.map(\.isEmpty), [true, false, false])
        XCTAssertEqual(analysis.pageAnalyses.map(\.inkCoverage), [49, 50, 51].map { Double($0) / 48_000 })
        XCTAssertEqual(analysis.nonEmptyPages, 2)
        XCTAssertEqual(analysis.estimatedSheetsDuplex, 1)
    }

    func testPageIsDrawnOnceEvenWhenRotated() throws {
        final class Page: PDFPage {
            var reads = 0
            var source: CGPDFPage?
            override var pageRef: CGPDFPage? {
                reads += 1
                return source
            }
            override var string: String? { nil }
        }
        let source = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.typicalContractPDF()))
        let page = Page()
        page.source = try XCTUnwrap(source.page(at: 0)?.pageRef)
        page.setBounds(CGRect(x: 0, y: 0, width: 595, height: 842), for: .mediaBox)
        page.rotation = 90
        let document = PDFDocument()
        document.insert(page, at: 0)
        page.reads = 0
        let result = try XCTUnwrap(PDFAnalysisEngine().analyze(document: document).pageAnalyses.first)
        XCTAssertEqual(page.reads, 1)
        XCTAssertEqual(result.sizeClass, .a4Landscape)
        XCTAssertFalse(result.isEmpty)
        XCTAssertEqual(result.inkCoverage, PDFAnalysisEngine.inkCoverage(of: page))
    }

    func testPaperSizeClassification() throws {
        let document = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.typicalContractPDF()))
        let analysis = PDFAnalysisEngine().analyze(document: document)

        XCTAssertEqual(analysis.pageAnalyses[0].sizeClass, .a4Portrait)
        XCTAssertEqual(analysis.pageAnalyses[1].sizeClass, .a4Portrait)
        XCTAssertEqual(analysis.pageAnalyses[2].sizeClass, .a3Landscape)
        XCTAssertTrue(analysis.pageAnalyses.allSatisfy { $0.sizeClass.isKnownFormat })
    }

    func testTitleSuggestion() throws {
        let document = try XCTUnwrap(PDFDocument(data: TestPDFBuilder.typicalContractPDF()))
        let analysis = PDFAnalysisEngine().analyze(document: document)
        let title = try XCTUnwrap(analysis.suggestedTitle)
        XCTAssertTrue(title.contains("ZMLUVA"))
    }

    func testSheetMethods() {
        var store = SheetMethodProbe(totalNonEmpty: 7, duplexEstimate: 4)
        store.method = .duplexEstimate
        XCTAssertEqual(store.resolved, 4)
        store.method = .oneSheetPerPage
        XCTAssertEqual(store.resolved, 7)
        store.method = .manual
        store.manual = 9
        XCTAssertEqual(store.resolved, 9)
    }
}

private struct SheetMethodProbe {
    let totalNonEmpty: Int
    let duplexEstimate: Int
    var method: SheetCountingMethod = .duplexEstimate
    var manual: Int?

    var resolved: Int {
        switch method {
        case .duplexEstimate: return duplexEstimate
        case .oneSheetPerPage: return totalNonEmpty
        case .manual: return max(manual ?? 0, 0)
        }
    }
}
