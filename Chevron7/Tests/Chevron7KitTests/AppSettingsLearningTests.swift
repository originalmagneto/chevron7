// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

final class AppSettingsLearningTests: XCTestCase {
    func testDefaultsAreOn() {
        let settings = AppSettings()
        XCTAssertTrue(settings.useFoundationModelClassifier)
        XCTAssertTrue(settings.learnFromReviews)
    }

    func testLegacyJSONWithoutNewKeysDecodesToDefaults() throws {
        let json = #"{"aiMode":"Interný (on-device Vision)"}"#.data(using: .utf8)!
        let settings = try JSONDecoder().decode(AppSettings.self, from: json)
        XCTAssertTrue(settings.useFoundationModelClassifier)
        XCTAssertTrue(settings.learnFromReviews)
    }

    func testTogglesRoundTrip() throws {
        var settings = AppSettings()
        settings.useFoundationModelClassifier = false
        settings.learnFromReviews = false
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(decoded.useFoundationModelClassifier)
        XCTAssertFalse(decoded.learnFromReviews)
    }

    func testMobileSigningDefaultsAndRoundTrip() throws {
        let defaults = AppSettings()
        XCTAssertTrue(defaults.mobileSigningEnabled)
        XCTAssertEqual(defaults.avmBaseURL, "https://autogram.slovensko.digital/api/v1")
        XCTAssertEqual(defaults.avmBaseURLValue, AVMClient.publicBaseURL)

        var custom = defaults
        custom.mobileSigningEnabled = false
        custom.avmBaseURL = "https://avm.test/api/v1"
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(custom))
        XCTAssertFalse(decoded.mobileSigningEnabled)
        XCTAssertEqual(decoded.avmBaseURLValue, URL(string: "https://avm.test/api/v1"))

        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertTrue(legacy.mobileSigningEnabled)

        var broken = defaults
        broken.avmBaseURL = "not a url"
        XCTAssertEqual(broken.avmBaseURLValue, AVMClient.publicBaseURL)
    }

    func testBatchASiCPackagingDefaultsToPerDocumentAndRoundTrips() throws {
        XCTAssertEqual(AppSettings().batchASiCPackaging, .perDocument)
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.batchASiCPackaging, .perDocument)

        var settings = AppSettings()
        settings.batchASiCPackaging = .combined
        let encoded = try JSONEncoder().encode(settings)
        XCTAssertTrue(String(decoding: encoded, as: UTF8.self).contains(#""batchASiCPackaging":"combined""#))
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)
        XCTAssertEqual(decoded.batchASiCPackaging, .combined)
    }

    func testSigningPreferencesRoundTripAndDecodeEachFieldOnItsOwn() throws {
        XCTAssertEqual(AppSettings().signingPreferences, AppSettings.SigningPreferences())
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.signingPreferences, AppSettings.SigningPreferences())

        var settings = AppSettings()
        settings.signingPreferences = AppSettings.SigningPreferences(
            format: .pades, qualifiedTimestamp: false, visibleSignature: true,
            convertToPDFA: true, certificateID: "engine-cert:1")
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.signingPreferences, settings.signingPreferences)

        // A format a later version may add falls back alone; the other choices stay.
        let future = try JSONDecoder().decode(AppSettings.SigningPreferences.self, from: Data(
            #"{"format":"cades","qualifiedTimestamp":false,"convertToPDFA":true}"#.utf8))
        XCTAssertEqual(future, AppSettings.SigningPreferences(
            format: .asice, qualifiedTimestamp: false, convertToPDFA: true))
        XCTAssertEqual(AppSettings.SigningPreferences.Format(.embeddedPAdES).outputFormat, .embeddedPAdES)
        XCTAssertEqual(AppSettings.SigningPreferences.Format(.attachedASIC).outputFormat, .attachedASIC)
    }
}
