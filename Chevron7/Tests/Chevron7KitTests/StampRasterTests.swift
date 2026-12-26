// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7Kit

final class StampRasterTests: XCTestCase {
    func testSplitPreservesPremultipliedBytesAcrossRows() {
        let bytes = Data([91, 0, 0, 0, 0, 11, 42, 63, 64, 183, 15, 25, 255,
                          1, 2, 3, 4, 28, 29, 30, 31, 0, 57, 25, 123, 92])
        let raster = PAdESSigner.RasterImage(width: 3, height: 2, rgba: bytes.dropFirst().dropLast())
        let planes = PAdESSigner.splitAlpha(raster)
        XCTAssertEqual(planes.rgb, Data([0, 0, 0, 11, 42, 63, 183, 15, 25, 1, 2, 3, 28, 29, 30, 0, 57, 25]))
        XCTAssertEqual(planes.alpha, Data([0, 64, 255, 4, 31, 123]))
    }

    func testSplitHandlesSmallAndUnevenBuffers() {
        for count in [0, 1, 3, 15, 16, 17, 255, 256, 257, 1600] {
            var bytes = Data()
            var rgb = Data()
            var alpha = Data()
            for i in 0..<count {
                let x = UInt8(truncatingIfNeeded: i)
                let color = [x, x &+ 1, x &+ 2]
                bytes.append(contentsOf: color)
                bytes.append(x &+ 3)
                rgb.append(contentsOf: color)
                alpha.append(x &+ 3)
            }
            let planes = PAdESSigner.splitAlpha(.init(width: count, height: 1, rgba: bytes))
            XCTAssertEqual(planes.rgb, rgb)
            XCTAssertEqual(planes.alpha, alpha)
        }
    }

    func testAdlerTrailerUsesNetworkByteOrder() {
        XCTAssertEqual(PAdESSigner.adler32(Data()), Data([0, 0, 0, 1]))
        XCTAssertEqual(PAdESSigner.adler32(Data("Wikipedia".utf8)), Data([0x11, 0xe6, 0x03, 0x98]))
        let bytes = Data((0..<12_347).map { UInt8(truncatingIfNeeded: $0) })
        let trailer = Data([0xdd, 0x77, 0xf0, 0x09])
        XCTAssertEqual(PAdESSigner.adler32(bytes), trailer)
        XCTAssertEqual(PAdESSigner.zlibCompress(bytes).suffix(4), trailer)
    }
}
