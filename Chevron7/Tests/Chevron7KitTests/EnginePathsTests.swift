// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import XCTest
@testable import Chevron7Kit

final class EnginePathsTests: XCTestCase {
    /// Foundation stores the file name decomposed; the engine names the ASiC-E data
    /// object after the path, so the path must come back precomposed, byte for byte
    /// the name the clause carries as NewDocumentName.
    func testCanonicalPathKeepsAPrecomposedFileName() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("engine-paths-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let name = "ZK - Zmluva o zriadení zálož.práva č. 1.pdf".precomposedStringWithCanonicalMapping
        let url = directory.appendingPathComponent(name)
        try Data("%PDF".utf8).write(to: url, options: .atomic)

        let path = EnginePaths.canonicalPath(url)

        XCTAssertEqual(Array((path as NSString).lastPathComponent.utf8), Array(name.utf8))
        XCTAssertEqual(FileManager.default.contents(atPath: path), Data("%PDF".utf8))
    }
}

final class ConversionOutputFallbackNoticeTests: XCTestCase {
    func testFallbackOnlyWhenTheOutputLandedInTheAppsFolderInsteadOfTheOriginals() {
        let output = URL(fileURLWithPath: "/tmp/Chevron7/Output")
        let mail = URL(fileURLWithPath: "/tmp/Mail Downloads/zmluva.pdf")
        XCTAssertTrue(ConversionOutputNaming.deliveredToFallback(outputDirectory: output, fallback: output,
                                                                 sourceURL: mail))
        // Next to the original, or in a folder the advocate chose: no notice.
        XCTAssertFalse(ConversionOutputNaming.deliveredToFallback(
            outputDirectory: mail.deletingLastPathComponent(), fallback: output, sourceURL: mail))
        XCTAssertFalse(ConversionOutputNaming.deliveredToFallback(
            outputDirectory: URL(fileURLWithPath: "/tmp/Klienti"), fallback: output, sourceURL: mail))
        // An original that itself lies in the output folder.
        XCTAssertFalse(ConversionOutputNaming.deliveredToFallback(
            outputDirectory: output, fallback: output, sourceURL: output.appendingPathComponent("sken.pdf")))
        XCTAssertTrue(ConversionOutputNaming.fallbackNotice(folderName: "Output")
            .hasPrefix("Výstup sa uložil do priečinka „Output“"))
    }
}
