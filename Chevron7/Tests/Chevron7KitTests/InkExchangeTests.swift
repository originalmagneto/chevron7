// SPDX-License-Identifier: EUPL-1.2
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Chevron7Kit

final class InkExchangeTests: XCTestCase {
    private typealias Item = InkExchange.Item

    private func isolated(_ test: (URL, Data) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Grafické podpisy", isDirectory: true)
        try test(folder, PhoneOutputFolder.bookmark(root))
    }

    private func item(id: UUID = UUID(), width: Int = 16, coverage: UInt8 = 65) throws -> Item {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 16, bitsPerComponent: 8,
            bytesPerRow: width * 2, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(gray: 0, alpha: 0.75)
        context.fill(CGRect(x: 3, y: 7, width: 9, height: 3))
        let png = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return Item(id: id, png: png as Data, red: 12, green: 5, blue: 230, coverage: coverage)
    }

    func testMergeReplaysAndRestoresAnAbsentFile() throws {
        try isolated { folder, token in
            let a = try item(), b = try item()
            XCTAssertEqual(try InkExchange.sync([a], deleted: [], in: token), [a])
            let record = folder.appendingPathComponent(a.id.uuidString + ".c7ink")
            let bytes = try Data(contentsOf: record)
            XCTAssertEqual(try InkExchange.sync([b], deleted: [], in: token), [b, a])
            XCTAssertEqual(try InkExchange.sync([a, b], deleted: [], in: token), [a, b])
            XCTAssertEqual(try Data(contentsOf: record), bytes)
            XCTAssertEqual((try JSONSerialization.jsonObject(with: bytes) as? [String: Any])?["version"] as? Int, 1)
            XCTAssertThrowsError(try InkExchange.sync([item(id: a.id, coverage: 30)], deleted: [], in: token))
            XCTAssertEqual(try InkExchange.syncKeepingRecords([item(id: a.id, coverage: 30), b], deleted: [], in: token), [a, b])
            XCTAssertEqual(try Data(contentsOf: record), bytes)
            try FileManager.default.removeItem(at: record)
            XCTAssertEqual(try InkExchange.sync([a], deleted: [], in: token), [a, b])
            XCTAssertTrue(FileManager.default.fileExists(atPath: record.path))
        }
    }

    func testTombstonesDefeatStaleDevicesAndLateCopies() throws {
        try isolated { folder, token in
            let a = try item(), b = try item(), c = try item()
            _ = try InkExchange.sync([a, b], deleted: [], in: token)
            let other = folder.appendingPathComponent("Notes.pdf")
            try Data([1]).write(to: other)
            let record = folder.appendingPathComponent(a.id.uuidString + ".c7ink")
            let bytes = try Data(contentsOf: record)
            XCTAssertEqual(try InkExchange.sync([a, b], deleted: [a.id, c.id], in: token), [b])
            XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
            try bytes.write(to: record)
            XCTAssertEqual(try InkExchange.sync([a, b, c], deleted: [], in: token), [b])
            XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
            XCTAssertEqual(try InkExchange.sync([], deleted: [a.id], in: token), [b])
            XCTAssertEqual(try Data(contentsOf: other), Data([1]))
        }
    }

    func testSymlinksAndUnrelatedContentAreUntouched() throws {
        try isolated { folder, token in
            let manager = FileManager.default
            let root = folder.deletingLastPathComponent()
            let other = root.appendingPathComponent("Unrelated")
            try manager.createDirectory(at: other, withIntermediateDirectories: false)
            try manager.createSymbolicLink(at: folder, withDestinationURL: other)
            let a = try item()
            XCTAssertThrowsError(try InkExchange.sync([a], deleted: [], in: token))
            XCTAssertEqual(try manager.contentsOfDirectory(atPath: other.path), [])
            try manager.removeItem(at: folder)
            _ = try InkExchange.sync([], deleted: [], in: token)
            let file = other.appendingPathComponent("other.txt")
            let record = folder.appendingPathComponent(a.id.uuidString + ".c7ink")
            let bytes = Data("unrelated contents".utf8)
            try bytes.write(to: file)
            try manager.createSymbolicLink(at: record, withDestinationURL: file)
            XCTAssertThrowsError(try InkExchange.sync([], deleted: [a.id], in: token))
            XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: record.path), file.path)
            XCTAssertEqual(try Data(contentsOf: file), bytes)
            try manager.removeItem(at: record)
            try bytes.write(to: record)
            XCTAssertThrowsError(try InkExchange.sync([], deleted: [a.id], in: token))
            XCTAssertEqual(try Data(contentsOf: record), bytes)
        }
    }

    func testMalformedRecordsUnknownVersionsAndPlaceholdersFailClosed() throws {
        try isolated { folder, token in
            let a = try item(), b = try item()
            let bad = Item(id: UUID(), png: Data([2, 1]), red: 0, green: 0, blue: 0, coverage: 80)
            for record in [bad, try item(width: 1), try item(width: 1025), try item(coverage: 0), try item(coverage: 101)] {
                XCTAssertThrowsError(try InkExchange.sync([record], deleted: [], in: token))
            }
            XCTAssertThrowsError(try InkExchange.sync([a], deleted: [], in: Data()))
            _ = try InkExchange.sync([a], deleted: [], in: token)
            let url = folder.appendingPathComponent(a.id.uuidString + ".c7ink")
            let data = try Data(contentsOf: url)
            var properties = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            properties["version"] = 2
            try JSONSerialization.data(withJSONObject: properties).write(to: url)
            XCTAssertThrowsError(try InkExchange.sync([a], deleted: [], in: token))
            try data.write(to: url)
            let unrelated = folder.appendingPathComponent(b.id.uuidString + ".c7ink")
            try data.write(to: unrelated)
            XCTAssertThrowsError(try InkExchange.sync([], deleted: [b.id], in: token))
            XCTAssertEqual(try Data(contentsOf: unrelated), data)
            try FileManager.default.removeItem(at: unrelated)
            let placeholder = folder.appendingPathComponent(".\(a.id.uuidString).c7deleted.icloud")
            try Data().write(to: placeholder)
            XCTAssertThrowsError(try InkExchange.sync([a], deleted: [], in: token)) {
                XCTAssertEqual($0 as? InkExchange.Problem, .downloading)
            }
            XCTAssertEqual(try Data(contentsOf: url), data)
        }
    }
}
