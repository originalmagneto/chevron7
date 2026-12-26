// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

final class FormSchemaValidatorTests: XCTestCase {
    private let validator = FormSchemaValidator()

    override func setUpWithError() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/xmllint") else {
            throw XCTSkip("xmllint is needed for schema validation.")
        }
    }

    func testWrongRootIsReportedAsInvalid() {
        let xml = Data("<Nothing xmlns=\"\(OfficialForm.clause_1_3.namespace)\"/>".utf8)
        XCTAssertThrowsError(try validator.validate(xml, against: .clause_1_3)) { error in
            guard case FormSchemaValidator.Failure.invalid(let details) = error else {
                return XCTFail("unexpected error \(error)")
            }
            XCTAssertTrue(details.contains("Nothing"), details)
        }
    }

    func testRecordSchemaCompilesAndRejectsAWrongRoot() {
        let xml = Data("<Nothing xmlns=\"\(OfficialForm.record_1_0.namespace)\"/>".utf8)
        XCTAssertThrowsError(try validator.validate(xml, against: .record_1_0)) { error in
            guard case FormSchemaValidator.Failure.invalid(let details) = error else { return XCTFail("\(error)") }
            XCTAssertFalse(details.contains("failed to compile"), details)
            XCTAssertTrue(details.contains("Nothing"), details)
        }
    }

    func testClosedErrorPipeStillWaitsForValidatorFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let helper = directory.appendingPathComponent("validator")
        let script = """
        #!/bin/sh
        echo 'invalid document' >&2
        exec 2>&-
        /bin/sleep 0.05
        exit 3
        """
        try script.write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        let checker = FormSchemaValidator(xmllintURL: helper)
        XCTAssertThrowsError(try checker.validate(Data("<a/>".utf8), against: .clause_1_3)) { error in
            XCTAssertEqual(error as? FormSchemaValidator.Failure, .invalid(details: "invalid document"))
        }
    }

    func testMissingValidatorIsReported() {
        let missing = FormSchemaValidator(xmllintURL: URL(fileURLWithPath: "/nonexistent/xmllint"))
        XCTAssertThrowsError(try missing.validate(Data("<a/>".utf8), against: .clause_1_3)) { error in
            XCTAssertEqual(error as? FormSchemaValidator.Failure, .validatorUnavailable)
        }
    }
}
