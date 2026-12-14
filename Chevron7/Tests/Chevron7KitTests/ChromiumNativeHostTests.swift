// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import Chevron7Identity
@testable import Chevron7Kit
@testable import Chevron7WebBridge

final class ChromiumNativeHostTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private let host = URL(fileURLWithPath: "/Applications/Chevron7.app/Contents/Helpers/chevron7-browser-host")

    func testHostNameIsValidForChromium() {
        let name = ProductIdentity.chromiumNativeHostName
        XCTAssertTrue(name.allSatisfy { $0.isLowercase || $0.isNumber || $0 == "." || $0 == "_" })
        XCTAssertFalse(name.hasPrefix(".") || name.hasSuffix(".") || name.contains(".."))
    }

    func testManifestNamesTheHostAndOnlyTheListedExtensions() throws {
        let data = try ChromiumNativeHostInstaller.manifest(hostPath: host.path, extensionIDs: ["abc"])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["name"] as? String, "app.slovensko.chevron7.chromium")
        XCTAssertEqual(object["path"] as? String, host.path)
        XCTAssertEqual(object["type"] as? String, "stdio")
        XCTAssertEqual(object["allowed_origins"] as? [String], ["chrome-extension://abc/"])
    }

    func testWritesOnlyForBrowsersThatExistAndLeavesAnUnchangedFile() throws {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Google/Chrome"), withIntermediateDirectories: true)
        let installer = ChromiumNativeHostInstaller(applicationSupport: root)

        let first = try installer.install(hostExecutable: host, browsers: [.chrome, .brave])
        let chromeManifest = installer.manifestURL(for: .chrome)
        XCTAssertEqual(first, [.written(chromeManifest), .browserAbsent(.brave)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("BraveSoftware").path))

        let second = try installer.install(hostExecutable: host, browsers: [.chrome])
        XCTAssertEqual(second, [.unchanged(chromeManifest)])

        let moved = URL(fileURLWithPath: "/Users/someone/Apps/Chevron7.app/Contents/Helpers/chevron7-browser-host")
        let third = try installer.install(hostExecutable: moved, browsers: [.chrome])
        XCTAssertEqual(third, [.written(chromeManifest)])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: chromeManifest)) as? [String: Any])
        XCTAssertEqual(object["path"] as? String, moved.path)
    }

    func testRefusesABundleThatWillNotStay() {
        let installer = ChromiumNativeHostInstaller(applicationSupport: root)
        let translocated = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/Chevron7.app/Contents/Helpers/chevron7-browser-host")
        XCTAssertThrowsError(try installer.install(hostExecutable: translocated)) { error in
            XCTAssertEqual(error as? ChromiumNativeHostInstaller.InstallError, .transientHostPath(translocated.path))
        }
    }

    // MARK: framing

    func testSmallReplyIsOneFrameWithALittleEndianLength() throws {
        let frames = try NativeMessagingFrame.frames(for: ["ok": true])
        XCTAssertEqual(frames.count, 1)
        let frame = frames[0]
        let length = try NativeMessagingFrame.length(fromHeader: frame.prefix(4))
        XCTAssertEqual(length, frame.count - 4)
        XCTAssertEqual(try NativeMessagingFrame.decode(frame.dropFirst(4)) as NSDictionary, ["ok": true] as NSDictionary)
    }

    func testLargeReplyIsChunkedUnderChromesLimitAndJoinsBack() throws {
        let content = String(repeating: "QUJD", count: 800_000) + "žš\u{0001}\"/"
        let reply: [String: Any] = ["ok": true, "done": true, "response": content]
        let frames = try NativeMessagingFrame.frames(for: reply)
        XCTAssertGreaterThan(frames.count, 1)
        var joined = ""
        for (index, frame) in frames.enumerated() {
            XCTAssertLessThanOrEqual(frame.count - 4, NativeMessagingFrame.maximumOutgoingBytes)
            let chunk = try NativeMessagingFrame.decode(frame.dropFirst(4))
            XCTAssertEqual(chunk["index"] as? Int, index)
            XCTAssertEqual(chunk["count"] as? Int, frames.count)
            joined += try XCTUnwrap(chunk["chunk"] as? String)
        }
        let decoded = try NativeMessagingFrame.decode(Data(joined.utf8))
        XCTAssertEqual(decoded["response"] as? String, content)
    }

    func testRefusesAnOversizedOrBrokenRequest() {
        let oversized = NativeMessagingFrame.header(count: NativeMessagingFrame.maximumIncomingBytes + 1)
        XCTAssertThrowsError(try NativeMessagingFrame.length(fromHeader: oversized))
        XCTAssertThrowsError(try NativeMessagingFrame.length(fromHeader: Data([1, 2])))
        XCTAssertThrowsError(try NativeMessagingFrame.decode(Data("[1]".utf8)))
    }
}
