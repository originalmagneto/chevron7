// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import Chevron7Kit
@testable import Chevron7App

final class PageReviewCountsTests: XCTestCase {
    private func element(page: Int, _ state: SecurityElementReviewState) -> SecurityElement {
        SecurityElement(kind: .handwrittenSignature, pageIndex: page,
                        boundingBox: NormalizedRect(x: 0.1, y: 0.1, width: 0.1, height: 0.05),
                        confidence: 0.8, reviewState: state)
    }

    /// The card names the page's own findings, so an empty page never reads
    /// "9 čaká" above "Žiadne prvky".
    func testCountsArePerPageWithTheDocumentApart() {
        let elements = [element(page: 7, .confirmed), element(page: 7, .pending), element(page: 7, .rejected),
                        element(page: 2, .pending), element(page: 3, .rejected)]
        let empty = PageReviewCounts(elements: elements, pageIndex: 1)
        XCTAssertEqual(empty.pageLine, "Na strane: 0 potvrdené · 0 čaká · 0 odmietnuté")
        XCTAssertEqual(empty.documentLine, "Celý dokument: 1 potvrdené · 2 čaká · 2 odmietnuté")

        let last = PageReviewCounts(elements: elements, pageIndex: 7)
        XCTAssertEqual(last.pageLine, "Na strane: 1 potvrdené · 1 čaká · 1 odmietnuté")
    }

    func testDocumentLineIsHiddenWhenThePageHoldsEverything() {
        let elements = [element(page: 0, .confirmed), element(page: 0, .pending)]
        XCTAssertNil(PageReviewCounts(elements: elements, pageIndex: 0).documentLine)
    }
}
