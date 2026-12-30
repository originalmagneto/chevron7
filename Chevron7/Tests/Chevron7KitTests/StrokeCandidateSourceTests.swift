// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import CoreGraphics
@testable import Chevron7Kit

final class StrokeCandidateSourceTests: XCTestCase {
    private static let size = CGSize(width: 760, height: 600)

    /// A white page with lines of small dark marks standing in for print, top-left origin.
    /// Drawn at 0.6 of `size` to keep the debug build quick.
    private func page(_ draw: (CGContext) -> Void) throws -> PixelMap {
        let width = 456, height = 360
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 0.6, y: -0.6)
        context.setFillColor(CGColor(gray: 0.1, alpha: 1))
        for row in 0..<8 { for column in 0..<50 { context.fill(CGRect(x: 60 + column * 12, y: 40 + row * 20, width: 5, height: 8)) } }
        draw(context)
        return try XCTUnwrap(PixelMap(cgImage: XCTUnwrap(context.makeImage()), targetWidth: width))
    }

    private func overlap(_ boxes: [NormalizedRect], _ rect: CGRect) -> Double {
        let expected = PageCrop.normalizedRect(fromPixelRect: rect, imageWidth: Int(Self.size.width), imageHeight: Int(Self.size.height))
        return boxes.map { SecurityElementMerger.iou($0, expected) }.max() ?? 0
    }

    func testBlackSignatureInSeparateStrokesIsOneRegion() throws {
        let pixels = try page { context in
            context.setStrokeColor(CGColor(gray: 0.1, alpha: 1))
            context.setLineWidth(3)
            for stroke in 0..<5 {
                let x = CGFloat(300 + stroke * 30)
                context.move(to: CGPoint(x: x, y: 440)); context.addLine(to: CGPoint(x: x + 16, y: 400)); context.strokePath()
            }
        }
        XCTAssertGreaterThan(overlap(StrokeCandidateSource().boxes(pixels: pixels), CGRect(x: 299, y: 399, width: 138, height: 42)), 0.7)
    }

    func testPaleGreyStampIsProposed() throws {
        let ring = CGRect(x: 480, y: 380, width: 120, height: 120)
        let pixels = try page { context in
            context.setStrokeColor(CGColor(gray: 0.72, alpha: 1))
            context.setLineWidth(5)
            context.strokeEllipse(in: ring.insetBy(dx: 2.5, dy: 2.5))
        }
        XCTAssertGreaterThan(overlap(StrokeCandidateSource().boxes(pixels: pixels), ring), 0.8)
    }

    func testPrintAndRuledLinesAloneProposeNothing() throws {
        let pixels = try page { context in
            for y in [260, 300, 340] { context.fill(CGRect(x: 60, y: y, width: 600, height: 2)) }
            for x in [60, 660] { context.fill(CGRect(x: x, y: 260, width: 2, height: 82)) }
        }
        XCTAssertEqual(StrokeCandidateSource().boxes(pixels: pixels), [])
    }

    func testSamePageGivesTheSameRegionsWithoutRepeats() throws {
        let pixels = try page { context in
            context.setStrokeColor(CGColor(gray: 0.1, alpha: 1))
            context.setLineWidth(3)
            context.strokeEllipse(in: CGRect(x: 200, y: 400, width: 90, height: 60))
            context.strokeEllipse(in: CGRect(x: 400, y: 400, width: 90, height: 60))
        }
        let boxes = StrokeCandidateSource().boxes(pixels: pixels)
        XCTAssertGreaterThanOrEqual(boxes.count, 2)
        XCTAssertEqual(boxes, StrokeCandidateSource().boxes(pixels: pixels))
        for (index, box) in boxes.enumerated() {
            for other in boxes[..<index] { XCTAssertLessThan(SecurityElementMerger.iou(box, other), StrokeCandidateSource.sameRegionOverlap) }
        }
    }

    func testDistanceMatchesTheDirectComputation() {
        let width = 23, height = 17
        var mask = [Bool](repeating: false, count: width * height)
        for index in [5, 40, 41, 200, 389] { mask[index] = true }
        let distance = StrokeCandidateSource.squaredDistance(to: mask, width: width, height: height)
        for y in 0..<height {
            for x in 0..<width {
                let expected = mask.indices.filter { mask[$0] }.map { ($0 % width - x) * ($0 % width - x) + ($0 / width - y) * ($0 / width - y) }.min()!
                XCTAssertEqual(Int(distance[y * width + x]), expected, "\(x), \(y)")
            }
        }
    }

    func testBlankPageProposesNothing() {
        let pixels = PixelMap(width: 200, height: 200, rgba: [UInt8](repeating: 255, count: 160_000))
        XCTAssertEqual(StrokeCandidateSource().boxes(pixels: pixels), [])
    }
}
