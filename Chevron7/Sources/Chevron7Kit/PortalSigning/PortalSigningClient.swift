// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

public enum PortalSigningError: Error, Equatable, LocalizedError {
    case linkExpired
    case unsupportedVersion(Int)
    case foreignHost(String)
    case unsupportedFormat(String)
    case tooLarge
    case invalidResponse
    case uploadRefused(Int, String?)
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .linkExpired:
            "Odkaz na podpis už neplatí. Otvorte ho znova na portáli."
        case .unsupportedVersion:
            "Portál poslal žiadosť v novšom formáte. Aktualizujte Chevron7."
        case .foreignHost(let host):
            "Žiadosť odkazuje na iný server" + (host.isEmpty ? "" : " (\(host))")
                + " než portál, z ktorého prišla. Chevron7 ju neotvorí."
        case .unsupportedFormat(let format):
            "Formát podpisu \(format) Chevron7 nepodporuje."
        case .tooLarge:
            "Dokument je príliš veľký na podpis cez Chevron7."
        case .invalidResponse:
            "Portál vrátil neočakávanú odpoveď."
        case .uploadRefused(_, let message):
            "Portál podpísaný dokument neprijal" + (message.map { ": \($0)" } ?? "") + "."
        case .transport(let detail):
            "Portál je nedostupný (\(detail))."
        }
    }
}

/// A signing request from Autogram Portal: the document is already downloaded and every URL was
/// checked to belong to the portal the link came from.
public struct PortalSigningJob: Equatable, Sendable {
    public var host: String
    public var sender: String?
    public var filename: String
    public var contentType: String
    public var document: Data
    public var destinationURL: URL
    public var callbackURL: URL?
    public var format: String
    public var level: String
    public var container: String?

    public init(host: String, sender: String?, filename: String, contentType: String, document: Data,
                destinationURL: URL, callbackURL: URL?, format: String, level: String, container: String?) {
        self.host = host
        self.sender = sender
        self.filename = filename
        self.contentType = contentType
        self.document = document
        self.destinationURL = destinationURL
        self.callbackURL = callbackURL
        self.format = format
        self.level = level
        self.container = container
    }

    /// The engine's signature level, for example `PAdES_BASELINE_T`.
    public var engineSignatureLevel: String { "\(format)_\(level)" }
}

/// Fetches a portal signing job (contract version 1) and uploads the signed file back.
/// The session token travels in the link's URL, so no cookie or Authorization header is sent.
public struct PortalSigningClient: Sendable {
    public static let maximumJSONBytes = 10_000_000
    private static let acceptedFormats: Set<String> = ["PAdES", "XAdES", "CAdES"]

    private let transport: any AVMHTTPTransport
    private let maximumDocumentBytes: Int
    private let maximumJSON: Int

    public init(transport: any AVMHTTPTransport = PortalSigningClient.makeDefaultTransport(),
                maximumDocumentBytes: Int = 50_000_000,
                maximumJSONBytes: Int = PortalSigningClient.maximumJSONBytes) {
        self.transport = transport
        self.maximumDocumentBytes = maximumDocumentBytes
        self.maximumJSON = maximumJSONBytes
    }

    /// Ephemeral session (nothing cached on disk) that never follows redirects: a 3xx could send the
    /// session token or the signed document to a host the same-host rule never checked.
    public static func makeDefaultTransport() -> any AVMHTTPTransport {
        URLSessionAVMTransport(session: makeDefaultSession())
    }

    /// The session behind the default transport: no redirects, and a stalled portal ends after 30 s
    /// without data or 120 s in all.
    static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration, delegate: RedirectRefusingDelegate(), delegateQueue: nil)
    }

    final class RedirectRefusingDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }

    private struct VersionProbe: Decodable { var version: Int }

    private struct Contract: Decodable {
        struct Document: Decodable {
            var filename: String
            var contentType: String
            var sourceUrl: String
        }
        struct Parameters: Decodable {
            var format: String
            var level: String
            var container: String?
        }
        var version: Int
        var sender: String?
        var document: Document
        var destinationUrl: String
        var callbackUrl: String?
        var signatureParameters: Parameters
    }

    public func fetchJob(_ link: PortalSigningLink) async throws -> PortalSigningJob {
        let jsonData = try await get(link.jsonURL, accept: "application/json")
        guard jsonData.count <= maximumJSON else { throw PortalSigningError.invalidResponse }

        let probe: VersionProbe
        do {
            probe = try JSONDecoder().decode(VersionProbe.self, from: jsonData)
        } catch {
            throw PortalSigningError.invalidResponse
        }
        guard probe.version == 1 else { throw PortalSigningError.unsupportedVersion(probe.version) }

        let contract: Contract
        do {
            contract = try JSONDecoder().decode(Contract.self, from: jsonData)
        } catch {
            throw PortalSigningError.invalidResponse
        }
        guard Self.acceptedFormats.contains(contract.signatureParameters.format) else {
            throw PortalSigningError.unsupportedFormat(contract.signatureParameters.format)
        }
        let source = try Self.portalURL(contract.document.sourceUrl, host: link.host)
        let destination = try Self.portalURL(contract.destinationUrl, host: link.host)
        let callback = contract.callbackUrl.flatMap(URL.init(string:)).flatMap {
            $0.scheme?.lowercased() == "https" ? $0 : nil
        }

        let document = try await get(source, accept: "*/*", limit: maximumDocumentBytes)
        return PortalSigningJob(host: link.host,
                                sender: contract.sender,
                                filename: contract.document.filename,
                                contentType: contract.document.contentType,
                                document: document,
                                destinationURL: destination,
                                callbackURL: callback,
                                format: contract.signatureParameters.format,
                                level: contract.signatureParameters.level,
                                container: contract.signatureParameters.container)
    }

    public func upload(signedBase64: String, to destination: URL) async throws {
        let boundary = "chevron7-" + UUID().uuidString
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"signed_document\"\r\n\r\n".utf8))
        body.append(Data(signedBase64.utf8))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: destination)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        request.httpBody = body

        let (data, response) = try await send(request)
        guard (200..<300).contains(response.statusCode) else {
            throw PortalSigningError.uploadRefused(response.statusCode, Self.errorMessage(in: data))
        }
    }

    // MARK: - Helpers

    private func get(_ url: URL, accept: String, limit: Int? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await send(request)
        switch response.statusCode {
        case 200..<300: break
        case 401, 403, 404: throw PortalSigningError.linkExpired
        default: throw PortalSigningError.invalidResponse
        }
        if let limit, data.count > limit { throw PortalSigningError.tooLarge }
        return data
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch let error as PortalSigningError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PortalSigningError.transport(error.localizedDescription)
        }
    }

    /// An https URL on the portal's own host, default port, without credentials.
    private static func portalURL(_ string: String, host: String) throws -> URL {
        guard let url = URL(string: string), url.host != nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw PortalSigningError.invalidResponse
        }
        guard let shown = PortalSigningLink.displayHost(of: url) else {
            throw PortalSigningError.foreignHost("")
        }
        guard url.scheme?.lowercased() == "https",
              shown == host,
              url.port == nil || url.port == 443,
              components.user == nil, components.password == nil,
              url.user == nil, url.password == nil else {
            throw PortalSigningError.foreignHost(shown)
        }
        return url
    }

    private static func errorMessage(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = object["error"] as? String, !message.isEmpty else { return nil }
        return message
    }
}
