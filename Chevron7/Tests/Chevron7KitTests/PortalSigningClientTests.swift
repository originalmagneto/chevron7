// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import XCTest
@testable import Chevron7Kit

final class PortalSigningClientTests: XCTestCase {
    private let jsonURL = URL(string: "https://agp.test/api/v1/chevron7/abc")!

    private func link() throws -> PortalSigningLink {
        let url = URL(string: "chevron7://sign?linkUrl=https%3A%2F%2Fagp.test%2Fapi%2Fv1%2Fchevron7%2Fabc")!
        return try PortalSigningLink.parse(url, allowedHosts: ["agp.test"])
    }

    private func response(_ status: Int, _ body: String, url: URL? = nil) -> ScriptedPortalTransport.Response {
        .success((Data(body.utf8),
                  HTTPURLResponse(url: url ?? jsonURL, statusCode: status, httpVersion: nil, headerFields: nil)!))
    }

    private func json(version: Int = 1,
                      source: String = "https://agp.test/blobs/doc.pdf",
                      destination: String = "https://agp.test/api/v1/chevron7/abc/upload",
                      format: String = "PAdES",
                      level: String = "BASELINE_T") -> String {
        """
        {"version":\(version),"portal":"Autogram Portal","sender":"Jana Nováková",
         "document":{"filename":"zmluva.pdf","contentType":"application/pdf","sourceUrl":"\(source)"},
         "destinationUrl":"\(destination)","callbackUrl":"https://agp.test/done",
         "signatureParameters":{"format":"\(format)","level":"\(level)","container":null}}
        """
    }

    private func expectError(_ expected: PortalSigningError, _ transport: ScriptedPortalTransport,
                             maximum: Int = 50_000_000, file: StaticString = #filePath, line: UInt = #line) async throws {
        let client = PortalSigningClient(transport: transport, maximumDocumentBytes: maximum)
        do {
            _ = try await client.fetchJob(try link())
            XCTFail("expected throw", file: file, line: line)
        } catch let error as PortalSigningError {
            XCTAssertEqual(error, expected, file: file, line: line)
        }
    }

    func testFetchesTheJobAndTheDocument() async throws {
        let transport = ScriptedPortalTransport([response(200, json()),
                                                 response(200, "%PDF-1", url: URL(string: "https://agp.test/blobs/doc.pdf"))])
        let job = try await PortalSigningClient(transport: transport).fetchJob(try link())
        XCTAssertEqual(job.engineSignatureLevel, "PAdES_BASELINE_T")
        XCTAssertEqual(job.host, "agp.test")
        XCTAssertEqual(job.sender, "Jana Nováková")
        XCTAssertEqual(job.filename, "zmluva.pdf")
        XCTAssertEqual(job.contentType, "application/pdf")
        XCTAssertEqual(job.document, Data("%PDF-1".utf8))
        XCTAssertEqual(job.destinationURL.absoluteString, "https://agp.test/api/v1/chevron7/abc/upload")
        XCTAssertEqual(job.callbackURL?.absoluteString, "https://agp.test/done")
        XCTAssertNil(job.container)
        XCTAssertEqual(transport.requests.map { $0.url?.absoluteString },
                       [jsonURL.absoluteString, "https://agp.test/blobs/doc.pdf"])
        XCTAssertTrue(transport.requests.allSatisfy { $0.httpMethod == "GET" })
        XCTAssertTrue(transport.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        XCTAssertTrue(transport.requests.allSatisfy { $0.httpShouldHandleCookies == false })
    }

    func testForeignSourceHostIsRefusedBeforeDownloading() async throws {
        let transport = ScriptedPortalTransport([response(200, json(source: "https://other.example/doc.pdf"))])
        try await expectError(.foreignHost("other.example"), transport)
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testForeignDestinationHostIsRefused() async throws {
        let transport = ScriptedPortalTransport([response(200, json(destination: "https://other.example/up"))])
        try await expectError(.foreignHost("other.example"), transport)
    }

    func testPlainHTTPDestinationIsRefused() async throws {
        let transport = ScriptedPortalTransport([response(200, json(destination: "http://agp.test/up"))])
        try await expectError(.foreignHost("agp.test"), transport)
    }

    func testOtherPortAndUserinfoAreRefused() async throws {
        try await expectError(.foreignHost("agp.test"), ScriptedPortalTransport(
            [response(200, json(source: "https://agp.test:8443/doc.pdf"))]))
        try await expectError(.foreignHost("agp.test"), ScriptedPortalTransport(
            [response(200, json(destination: "https://user:pw@agp.test/up"))]))
        try await expectError(.foreignHost("agp.test"), ScriptedPortalTransport(
            [response(200, json(source: "https://user@agp.test/doc.pdf"))]))
    }

    func testForeignSourceWithDecodedTextNamesNoHost() async throws {
        let probe = "https://V%C3%A1%C5%A1%20%C3%BA%C4%8Det%20bol%20zablokovan%C3%BD.%20Zavolajte%20112.example/x"
        for source in [probe, probe.replacingOccurrences(of: "https", with: "http")] {
            let client = PortalSigningClient(transport: ScriptedPortalTransport([response(200, json(source: source))]))
            do {
                _ = try await client.fetchJob(try link())
                XCTFail("expected throw")
            } catch let error as PortalSigningError {
                let text = error.localizedDescription
                XCTAssertFalse(text.contains("Váš"))
                XCTAssertFalse(text.contains("Zavolajte"))
            }
        }
    }

    func testDefaultSessionRefusesRedirectsAndTimesOut() {
        let session = PortalSigningClient.makeDefaultSession()
        XCTAssertTrue(session.delegate is PortalSigningClient.RedirectRefusingDelegate)
        XCTAssertEqual(session.configuration.timeoutIntervalForRequest, 30)
        XCTAssertEqual(session.configuration.timeoutIntervalForResource, 120)
    }

    func testDefaultPortAndHostCaseAreAccepted() async throws {
        let transport = ScriptedPortalTransport([
            response(200, json(source: "https://AGP.test:443/doc.pdf")), response(200, "x")])
        let job = try await PortalSigningClient(transport: transport).fetchJob(try link())
        XCTAssertEqual(job.document, Data("x".utf8))
        XCTAssertEqual(transport.requests.last?.url?.absoluteString, "https://AGP.test:443/doc.pdf")
    }

    func testUnparseableOrHostlessUrlsAreInvalidResponses() async throws {
        try await expectError(.invalidResponse, ScriptedPortalTransport(
            [response(200, json(source: "/relative/doc.pdf"))]))
        try await expectError(.invalidResponse, ScriptedPortalTransport(
            [response(200, json(destination: "not a url"))]))
    }

    func testRedirectOnTheJSONIsInvalidResponse() async throws {
        try await expectError(.invalidResponse, ScriptedPortalTransport([response(302, "")]))
    }

    func testRedirectOnTheUploadIsRefused() async throws {
        let transport = ScriptedPortalTransport([response(307, "")])
        do {
            try await PortalSigningClient(transport: transport).upload(signedBase64: "x", to: URL(string: "https://agp.test/up")!)
            XCTFail("expected throw")
        } catch let error as PortalSigningError {
            XCTAssertEqual(error, .uploadRefused(307, nil))
        }
    }

    func testJSONOverTheCapIsInvalidResponse() async throws {
        let transport = ScriptedPortalTransport([response(200, json())])
        let client = PortalSigningClient(transport: transport, maximumJSONBytes: 10)
        do {
            _ = try await client.fetchJob(try link())
            XCTFail("expected throw")
        } catch let error as PortalSigningError {
            XCTAssertEqual(error, .invalidResponse)
        }
    }

    func testDefaultTransportDelegateRefusesRedirects() async throws {
        let delegate = PortalSigningClient.RedirectRefusingDelegate()
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URL(string: "https://agp.test/a")!)
        let redirect = HTTPURLResponse(url: URL(string: "https://agp.test/a")!, statusCode: 307,
                                       httpVersion: nil, headerFields: ["Location": "https://evil.example/"])!
        let next = await delegate.urlSession(session, task: task, willPerformHTTPRedirection: redirect,
                                             newRequest: URLRequest(url: URL(string: "https://evil.example/")!))
        XCTAssertNil(next)
        session.invalidateAndCancel()
    }

    func testExpiredLinkOn403And404() async throws {
        try await expectError(.linkExpired, ScriptedPortalTransport([response(401, "{}")]))
        try await expectError(.linkExpired, ScriptedPortalTransport([response(403, "{}")]))
        try await expectError(.linkExpired, ScriptedPortalTransport([response(404, "{}")]))
    }

    func testExpiredDocumentDownload() async throws {
        try await expectError(.linkExpired, ScriptedPortalTransport([response(200, json()), response(404, "")]))
    }

    func testUnsupportedVersion() async throws {
        try await expectError(.unsupportedVersion(2), ScriptedPortalTransport([response(200, json(version: 2))]))
        try await expectError(.unsupportedVersion(2), ScriptedPortalTransport([response(200, #"{"version":2}"#)]))
    }

    func testUnsupportedFormat() async throws {
        try await expectError(.unsupportedFormat("JAdES"), ScriptedPortalTransport([response(200, json(format: "JAdES"))]))
    }

    func testMalformedJSONIsInvalidResponse() async throws {
        try await expectError(.invalidResponse, ScriptedPortalTransport([response(200, "not json")]))
    }

    func testDocumentOverTheCapIsTooLarge() async throws {
        try await expectError(.tooLarge, ScriptedPortalTransport([response(200, json()), response(200, "12345")]), maximum: 4)
    }

    func testTransportFailureIsReported() async throws {
        let transport = ScriptedPortalTransport([.failure(URLError(.notConnectedToInternet))])
        let client = PortalSigningClient(transport: transport)
        do {
            _ = try await client.fetchJob(try link())
            XCTFail("expected throw")
        } catch let error as PortalSigningError {
            guard case .transport = error else { return XCTFail("\(error)") }
        }
    }

    func testUploadSendsOneMultipartPart() async throws {
        let transport = ScriptedPortalTransport([response(200, "{}")])
        let destination = URL(string: "https://agp.test/up")!
        try await PortalSigningClient(transport: transport).upload(signedBase64: "U0lHTkVE", to: destination)
        let request = try XCTUnwrap(transport.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url, destination)
        let type = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
        XCTAssertTrue(type.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(type.dropFirst("multipart/form-data; boundary=".count))
        let body = String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
        XCTAssertEqual(body.components(separatedBy: "--\(boundary)\r\n").count - 1, 1)
        XCTAssertEqual(body.components(separatedBy: "Content-Disposition").count - 1, 1)
        XCTAssertTrue(body.contains("Content-Disposition: form-data; name=\"signed_document\"\r\n\r\nU0lHTkVE\r\n"))
        XCTAssertTrue(body.hasSuffix("--\(boundary)--\r\n"))
    }

    func testUploadRefusalCarriesThePortalMessage() async throws {
        let transport = ScriptedPortalTransport([response(422, #"{"error":"Neplatný podpis"}"#)])
        do {
            try await PortalSigningClient(transport: transport).upload(signedBase64: "x", to: URL(string: "https://agp.test/up")!)
            XCTFail("expected throw")
        } catch let error as PortalSigningError {
            XCTAssertEqual(error, .uploadRefused(422, "Neplatný podpis"))
            XCTAssertEqual(error.errorDescription, "Portál podpísaný dokument neprijal: Neplatný podpis.")
        }
    }

    func testSlovakMessages() {
        XCTAssertEqual(PortalSigningError.linkExpired.errorDescription, "Odkaz na podpis už neplatí. Otvorte ho znova na portáli.")
        XCTAssertEqual(PortalSigningError.uploadRefused(500, nil).errorDescription, "Portál podpísaný dokument neprijal.")
        XCTAssertEqual(PortalSigningError.transport("x").errorDescription, "Portál je nedostupný (x).")
    }
}

/// Answers requests in order and records them.
final class ScriptedPortalTransport: AVMHTTPTransport, @unchecked Sendable {
    typealias Response = Result<(Data, HTTPURLResponse), Error>
    private let lock = NSLock()
    private var responses: [Response]
    private var recorded: [URLRequest] = []
    var requests: [URLRequest] { lock.withLock { recorded } }

    init(_ responses: [Response]) { self.responses = responses }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let next: Response? = lock.withLock {
            recorded.append(request)
            return responses.isEmpty ? nil : responses.removeFirst()
        }
        guard let next else { throw URLError(.badServerResponse) }
        return try next.get()
    }
}
