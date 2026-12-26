// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
import Foundation
@testable import Chevron7Kit

final class TimestampClientTests: XCTestCase {
    struct StaticTransport: LLMTransport {
        var response: Data

        func post(url: URL, headers: [String: String], body: Data) async throws -> Data {
            response
        }
    }

    func testRequestEncodingMatchesGoldenVector() {
        let request = RFC3161TimestampClient.buildRequest(
            for: Data("abc".utf8),
            nonce: 0x01020304050607)
        XCTAssertEqual(request.hexString,
                       "3040020101302f300b06096086480165030402010420ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad0207010203040506070101ff")
    }

    func testParseResponseGoldenVector() throws {
        let data = Data(hexEncoded: "3081823003020100307b06092a864886f70d010702a06e306c02010131003065060b2a864886f70d0109100204a0560454305202010106082b06010505070103302f300b06096086480165030402010420ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad02014d180f32303236303832333132303030305a")
        let reply = try RFC3161TimestampClient.parseResponse(data)

        let expected = ISO8601DateFormatter().date(from: "2026-08-23T12:00:00Z")
        XCTAssertEqual(reply.genTime, expected)
        XCTAssertTrue(reply.token.starts(with: Data([0x30])))
        XCTAssertGreaterThan(reply.token.count, 16)
    }

    func testRejectedStatusThrows() {
        let rejected = DER.sequence([DER.sequence([DER.integer(2)])])
        XCTAssertThrowsError(try RFC3161TimestampClient.parseResponse(rejected)) { error in
            XCTAssertEqual(error as? TimestampError, .rejected(status: 2))
        }

        let grantedWithMods = DER.sequence([DER.sequence([DER.integer(1)])])
        let reply = try? RFC3161TimestampClient.parseResponse(grantedWithMods)
        XCTAssertNotNil(reply)
        XCTAssertTrue(reply?.token.isEmpty ?? false)
    }

    func testAStatusWithoutATokenCannotPassTheServerCheck() async throws {
        let url = try XCTUnwrap(URL(string: "https://selected.invalid/tsa"))
        let fallback = try XCTUnwrap(URL(string: "https://second.invalid/tsa"))
        for status in [0, 1] {
            let response = DER.sequence([DER.sequence([DER.integer(UInt64(status))])])
            let transport = URLRecordingTransport(response: response)
            let client = RFC3161TimestampClient(transport: transport)
            for fallbacks in [[], [fallback]] {
                do {
                    _ = try await client.requestToken(for: Data([1]), tsaURL: url, fallbacks: fallbacks)
                    XCTFail("The server supplied no token")
                } catch TimestampError.malformedResponse {}
            }
            let asked = await transport.asked()
            XCTAssertEqual(asked, [url, url, fallback])
        }
    }

    func testMalformedResponseThrows() {
        XCTAssertThrowsError(try RFC3161TimestampClient.parseResponse(Data([0x04, 0x00])))
        XCTAssertThrowsError(try RFC3161TimestampClient.parseResponse(Data()))
    }

    func testDemoProviderRequestsAndAttachesTimestamp() async throws {
        let goldenResponse = Data(hexEncoded: "3081823003020100307b06092a864886f70d010702a06e306c02010131003065060b2a864886f70d0109100204a0560454305202010106082b06010505070103302f300b06096086480165030402010420ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad02014d180f32303236303832333132303030305a")

        final class StubbedProvider: QualifiedSigningProviding, @unchecked Sendable {
            let demo = DemoSigningProvider()
            let transport: LLMTransport
            init(transport: LLMTransport) { self.transport = transport }
            func availableIdentities() async -> [SigningIdentityInfo] {
                await demo.availableIdentities()
            }
            func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
                let client = RFC3161TimestampClient(transport: transport)
                guard let tsaURL = URL(string: request.tsaURL ?? "") else {
                    throw SigningError.timestampFailed
                }
                let reply = try await client.requestToken(for: request.pdfData, tsaURL: tsaURL)
                return SignedConversionResult(pdfData: request.pdfData,
                                              asicData: nil,
                                              signedAt: Date(),
                                              signatureLabel: "stub",
                                              isLegallyBinding: false,
                                              timestampGenTime: reply.genTime,
                                              timestampToken: reply.token)
            }
        }

        let provider = StubbedProvider(transport: StaticTransport(response: goldenResponse))
        let result = try await provider.sign(SigningRequest(pdfData: Data("d".utf8),
                                                            identityID: "demo",
                                                            includeTimestamp: true,
                                                            tsaURL: "http://tsa.test/qts"))
        XCTAssertEqual(result.timestampGenTime,
                       ISO8601DateFormatter().date(from: "2026-08-23T12:00:00Z"))
        XCTAssertNotNil(result.timestampToken)
    }

    func testDemoProviderWithoutTSAThrowsWhenTimestampRequested() async {
        let provider = DemoSigningProvider()
        do {
            _ = try await provider.sign(SigningRequest(pdfData: Data("d".utf8),
                                                       identityID: "demo",
                                                       includeTimestamp: true,
                                                       tsaURL: nil))
            XCTFail("Chýbajúca TSA musí vyhodiť chybu.")
        } catch {
            XCTAssertEqual(error as? SigningError, .timestampFailed)
        }
    }

    func testAppSettingsTSASelectionAndMigration() throws {
        let legacyJSON = Data("{\"tsaURL\":\"http://moja-tsa.kancelaria.sk/tsp\",\"ezzkICO\":\"\"}".utf8)
        let migrated = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
        XCTAssertTrue(migrated.customTSAServers.contains("http://moja-tsa.kancelaria.sk/tsp"))
        XCTAssertEqual(migrated.selectedTSAURL, "http://moja-tsa.kancelaria.sk/tsp")

        let fresh = AppSettings()
        XCTAssertEqual(fresh.selectedTSAURL, TimestampAuthority.defaultURL)
        XCTAssertTrue(fresh.availableTSAServers.contains { $0.url == "http://tsa.belgium.be/connect" })
        XCTAssertTrue(fresh.availableTSAServers.contains { $0.url == "http://tsa.disig.sk/qts" })
        XCTAssertEqual(fresh.activeTSA.url, TimestampAuthority.defaultURL)

        var custom = AppSettings(customTSAServers: ["https://internal.tsa/x"],
                                 selectedTSAURL: "https://internal.tsa/x")
        XCTAssertEqual(custom.activeTSA.url, "https://internal.tsa/x")
        XCTAssertEqual(custom.availableTSAServers.count, TimestampAuthority.builtIn.count + 1)

        let reencoded = try JSONEncoder().encode(custom)
        let roundTrip = try JSONDecoder().decode(AppSettings.self, from: reencoded)
        XCTAssertEqual(roundTrip.selectedTSAURL, custom.selectedTSAURL)
    }

    /// The pickers sit under a switch labelled "Kvalifikovaná časová pečiatka (QTS)", so the
    /// built-in list offers qualified authorities only.
    func testBuiltInAuthoritiesAreQualifiedOnly() {
        let fresh = AppSettings()
        XCTAssertTrue(TimestampAuthority.builtIn.allSatisfy(\.isQualified))
        XCTAssertTrue(fresh.availableTSAServers.allSatisfy(\.isQualified))
        for retired in TimestampAuthority.retiredUnqualified {
            XCTAssertFalse(fresh.availableTSAServers.contains { $0.url == retired.url })
        }
        XCTAssertFalse(fresh.activeTSAQualificationIsUnverified)
    }

    /// time.certum.pl is not a qualified service, so ZaKo's qualified list never sends it and a
    /// stored selection of it falls back to the default.
    func testCertumIsNotOfferedOrSentAsQualified() throws {
        XCTAssertFalse(TimestampAuthority.qualifiedURLs.map(\.absoluteString).contains("http://time.certum.pl"))
        XCTAssertTrue(TimestampAuthority.isRetiredUnqualified("http://time.certum.pl"))
        let stored = try JSONDecoder().decode(
            AppSettings.self, from: Data("{\"selectedTSAURL\":\"http://time.certum.pl\"}".utf8))
        XCTAssertEqual(stored.activeTSA.url, TimestampAuthority.defaultURL)
    }

    /// A non-qualified authority chosen before it left the list falls back to the default,
    /// whichever way it was stored, and never becomes a custom server.
    func testARetiredUnqualifiedAuthorityFallsBackToTheDefault() throws {
        let stored = try JSONDecoder().decode(
            AppSettings.self, from: Data("{\"selectedTSAURL\":\"http://timestamp.digicert.com\"}".utf8))
        XCTAssertEqual(stored.selectedTSAURL, TimestampAuthority.defaultURL)
        XCTAssertTrue(stored.customTSAServers.isEmpty)

        let legacy = try JSONDecoder().decode(
            AppSettings.self, from: Data("{\"tsaURL\":\"http://timestamp.sectigo.com\"}".utf8))
        XCTAssertEqual(legacy.selectedTSAURL, TimestampAuthority.defaultURL)
        XCTAssertTrue(legacy.customTSAServers.isEmpty)

        let typed = try JSONDecoder().decode(
            AppSettings.self,
            from: Data("{\"customTSAServers\":[\"http://timestamp.digicert.com\"],\"selectedTSAURL\":\"http://timestamp.digicert.com\"}".utf8))
        XCTAssertTrue(typed.customTSAServers.isEmpty)
        XCTAssertEqual(typed.activeTSA.url, TimestampAuthority.defaultURL)

        let inMemory = AppSettings(customTSAServers: ["http://timestamp.digicert.com"],
                                   selectedTSAURL: "http://timestamp.digicert.com")
        XCTAssertFalse(inMemory.availableTSAServers.contains { $0.url == "http://timestamp.digicert.com" })
        XCTAssertEqual(inMemory.activeTSA.url, TimestampAuthority.defaultURL)
    }

    /// A custom URL stays usable, but the app cannot know whether it is qualified.
    func testACustomAuthorityIsMarkedUnverified() {
        let custom = AppSettings(customTSAServers: ["https://tsa.kancelaria.test/tsp"],
                                 selectedTSAURL: "https://tsa.kancelaria.test/tsp")
        XCTAssertEqual(custom.activeTSA.url, "https://tsa.kancelaria.test/tsp")
        XCTAssertTrue(custom.activeTSAQualificationIsUnverified)
        XCTAssertFalse(TimestampAuthority.unverifiedQualificationWarning.contains("\u{2014}"))

        let builtIn = AppSettings(customTSAServers: ["https://tsa.kancelaria.test/tsp"],
                                  selectedTSAURL: "http://tsa.disig.sk/qts")
        XCTAssertFalse(builtIn.activeTSAQualificationIsUnverified)
    }

    /// The RFC 3161 client keeps skipping a non-qualified authority after it left the list.
    func testTimestampClientNeverAsksARetiredAuthority() async throws {
        let goldenResponse = Data(hexEncoded: "3081823003020100307b06092a864886f70d010702a06e306c02010131003065060b2a864886f70d0109100204a0560454305202010106082b06010505070103302f300b06096086480165030402010420ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad02014d180f32303236303832333132303030305a")
        let transport = URLRecordingTransport(response: goldenResponse)
        let client = RFC3161TimestampClient(transport: transport)

        _ = try await client.requestToken(for: Data("d".utf8),
                                          tsaURL: try XCTUnwrap(URL(string: "http://timestamp.digicert.com")))

        let asked = await transport.asked()
        XCTAssertEqual(asked, [try XCTUnwrap(TimestampAuthority.qualifiedURLs.first)])
    }

    /// slovensko.sk does not see a BOSA timestamp in XAdES (every BOSA unit is ECDSA), so an
    /// XAdES gets Sectigo for BOSA; PAdES, other built-ins and custom URLs keep the choice.
    func testAnXAdESNeverGetsBOSA() {
        XCTAssertEqual(TimestampAuthority.authorityURL(forSelected: TimestampAuthority.bosaURL, signsXAdES: true),
                       TimestampAuthority.sectigoQualifiedURL)
        XCTAssertEqual(TimestampAuthority.authorityURL(forSelected: " HTTP://TSA.BELGIUM.BE/CONNECT ", signsXAdES: true),
                       TimestampAuthority.sectigoQualifiedURL)
        XCTAssertEqual(TimestampAuthority.authorityURL(forSelected: TimestampAuthority.bosaURL, signsXAdES: false),
                       TimestampAuthority.bosaURL)
        XCTAssertEqual(TimestampAuthority.authorityURL(forSelected: "http://tsa.disig.sk/qts", signsXAdES: true),
                       "http://tsa.disig.sk/qts")
        XCTAssertEqual(TimestampAuthority.authorityURL(forSelected: "https://tsa.kancelaria.test/tsp", signsXAdES: true),
                       "https://tsa.kancelaria.test/tsp")
        XCTAssertEqual(TimestampAuthority.defaultURL, TimestampAuthority.sectigoQualifiedURL)
        XCTAssertFalse(TimestampAuthority.xadesSubstitutionNote.contains("\u{2014}"))
    }

    /// Sectigo asks scripts for 15 seconds between two timestamps, so a batch of PDFs takes BOSA;
    /// a batch of ASiC-E stays on Sectigo and any other choice is kept.
    func testABatchOfPDFsTakesBOSAInsteadOfSectigo() {
        let sectigo = TimestampAuthority.sectigoQualifiedURL
        XCTAssertEqual(TimestampAuthority.authorityURL(forSelected: sectigo, signsXAdES: false, inBatch: true),
                       TimestampAuthority.bosaURL)
        XCTAssertEqual(TimestampAuthority.authorityURL(forSelected: sectigo, signsXAdES: false), sectigo)
        for selected in [sectigo, TimestampAuthority.bosaURL] {
            XCTAssertEqual(TimestampAuthority.authorityURL(forSelected: selected, signsXAdES: true, inBatch: true), sectigo)
        }
        for selected in ["http://tsa.disig.sk/qts", "https://tsa.kancelaria.test/tsp"] {
            XCTAssertEqual(TimestampAuthority.authorityURL(forSelected: selected, signsXAdES: false, inBatch: true), selected)
        }
        for note in [TimestampAuthority.batchSubstitutionNote, TimestampAuthority.batchContainersNote,
                     TimestampAuthority.bosaTermsNote] {
            XCTAssertFalse(note.contains("\u{2014}"))
        }
    }

    /// Every save wrote the old default, so a stored BOSA moves to Sectigo once. A BOSA chosen
    /// after that survives the next launch, and no other stored choice is touched.
    func testAStoredBOSAMovesToTheNewDefaultOnce() throws {
        let old = Data("{\"selectedTSAURL\":\"http://tsa.belgium.be/connect\"}".utf8)
        var settings = try JSONDecoder().decode(AppSettings.self, from: old)
        XCTAssertEqual(settings.selectedTSAURL, TimestampAuthority.sectigoQualifiedURL)

        settings.selectedTSAURL = TimestampAuthority.bosaURL
        let again = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(again.selectedTSAURL, TimestampAuthority.bosaURL)

        let disig = try JSONDecoder().decode(
            AppSettings.self, from: Data("{\"selectedTSAURL\":\"http://tsa.disig.sk/qts\"}".utf8))
        XCTAssertEqual(disig.selectedTSAURL, "http://tsa.disig.sk/qts")
    }

    /// The XAdES list for the main window and the local signer: Sectigo first, never BOSA, every one qualified.
    func testTheXAdESListStartsWithSectigoAndLeavesOutBOSA() {
        let urls = TimestampAuthority.xadesQualifiedURLs.map(\.absoluteString)
        XCTAssertEqual(urls.first, TimestampAuthority.sectigoQualifiedURL)
        XCTAssertFalse(urls.contains(TimestampAuthority.bosaURL))
        XCTAssertTrue(urls.contains("http://tsa.disig.sk/qts"))
        XCTAssertTrue(Set(urls).isSubset(of: Set(TimestampAuthority.qualifiedURLs.map(\.absoluteString))))
    }

    func testSettingsNameTheAuthorityEachFormatUses() {
        let defaults = AppSettings()
        XCTAssertEqual(defaults.timestampAuthority(signsXAdES: false).url, TimestampAuthority.sectigoQualifiedURL)
        XCTAssertEqual(defaults.timestampAuthority(signsXAdES: false, inBatch: true).url, TimestampAuthority.bosaURL)
        XCTAssertEqual(defaults.timestampAuthority(signsXAdES: true).url, TimestampAuthority.sectigoQualifiedURL)
        XCTAssertTrue(defaults.timestampAuthority(signsXAdES: true).name.contains("Sectigo"))
        let custom = AppSettings(customTSAServers: ["https://tsa.kancelaria.test/tsp"],
                                 selectedTSAURL: "https://tsa.kancelaria.test/tsp")
        XCTAssertEqual(custom.timestampAuthority(signsXAdES: true).url, "https://tsa.kancelaria.test/tsp")
    }

    /// The Keychain and Demo signers ask nobody beyond an explicit list, so ZaKo has no fallback there either.
    func testAnExplicitListLeavesLocalSignersNoOtherAuthority() async throws {
        var zako = SigningRequest(pdfData: Data("d".utf8), identityID: "id", includeTimestamp: true,
                                  tsaURL: TimestampAuthority.zakoURL)
        XCTAssertEqual(zako.timestampFallbacks(signsXAdES: true), TimestampAuthority.xadesQualifiedURLs)
        XCTAssertEqual(zako.timestampFallbacks(signsXAdES: false), TimestampAuthority.qualifiedURLs)
        zako.timestampServers = [TimestampAuthority.zakoURL]
        for signsXAdES in [true, false] {
            let transport = URLRecordingTransport(response: Data())
            _ = try? await RFC3161TimestampClient(transport: transport).requestToken(
                for: zako.pdfData, tsaURL: try XCTUnwrap(URL(string: TimestampAuthority.zakoURL)),
                fallbacks: zako.timestampFallbacks(signsXAdES: signsXAdES))
            let asked = await transport.asked().map(\.absoluteString)
            XCTAssertEqual(asked, [TimestampAuthority.sectigoQualifiedURL])
        }
    }

    /// The local XAdES signer (Keychain, Demo) asks Sectigo for BOSA and never falls back to BOSA.
    func testTheTimestampClientUsesTheGivenFallbacks() async throws {
        let transport = URLRecordingTransport(response: Data())
        let client = RFC3161TimestampClient(transport: transport)
        _ = try? await client.requestToken(for: Data("d".utf8),
                                           tsaURL: try XCTUnwrap(URL(string: TimestampAuthority.sectigoQualifiedURL)),
                                           fallbacks: TimestampAuthority.xadesQualifiedURLs)
        let asked = await transport.asked().map(\.absoluteString)
        XCTAssertEqual(asked.first, TimestampAuthority.sectigoQualifiedURL)
        XCTAssertFalse(asked.contains(TimestampAuthority.bosaURL))
    }
}

private actor URLRecordingTransport: LLMTransport {
    let response: Data
    private var urls: [URL] = []

    init(response: Data) { self.response = response }

    func post(url: URL, headers: [String: String], body: Data) async throws -> Data {
        urls.append(url)
        return response
    }

    func asked() -> [URL] { urls }
}

extension Data {
    init(hexEncoded string: String) {
        let chars = Array(string.lowercased())
        var bytes: [UInt8] = []
        var index = chars.startIndex
        while index + 1 < chars.endIndex,
              let high = chars[index].hexDigitValue,
              let low = chars[index + 1].hexDigitValue {
            bytes.append(UInt8(high * 16 + low))
            index += 2
        }
        self = Data(bytes)
    }

    var hexString: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
