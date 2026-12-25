// SPDX-License-Identifier: EUPL-1.2
import Chevron7Identity
import Chevron7Kit
import Foundation
import Observation

/// Where the access key of the office is kept. Tests keep it in memory.
protocol RemoteAccessKeyStoring {
    func load() throws -> String?
    func save(_ key: String) throws
}

struct RemoteAccessKeychain: RemoteAccessKeyStoring {
    private static let service = "\(ProductIdentity.bundleIdentifier).remote-access"
    private let adapter = SystemEZZKKeychainAdapter()

    func load() throws -> String? {
        try adapter.read(service: Self.service, account: "office").map { String(decoding: $0, as: UTF8.self) }
    }

    func save(_ key: String) throws { try adapter.write(Data(key.utf8), service: Self.service, account: "office") }
}

/// Asks the access service to admit one invitation to the relay. The service learns the office and two
/// one-time public keys. It never gets the document, its name, the client or a link.
@MainActor @Observable
final class RemoteAccess {
    typealias Load = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private(set) var hasKey = false
    private(set) var problem: String?
    @ObservationIgnored private var key: String?
    @ObservationIgnored private let service: URL
    @ObservationIgnored private let store: any RemoteAccessKeyStoring
    @ObservationIgnored private let send: Load

    init(service: URL, store: any RemoteAccessKeyStoring = RemoteAccessKeychain(), send: @escaping Load = RemoteAccess.network) {
        self.service = service
        self.store = store
        self.send = send
    }

    func load() {
        guard key == nil else { return }
        do {
            key = try store.load()
            hasKey = key != nil
            problem = nil
        } catch {
            problem = "Kľúč sa nepodarilo prečítať z Kľúčenky. Zadajte ho znova."
        }
    }

    /// The format of `chevron7-access issue`. Only the service knows whether the key is valid.
    func save(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.wholeMatch(of: /c7_[A-Za-z0-9_-]{43}/) != nil else {
            problem = "Toto nie je celý prístupový kľúč. Začína sa na c7_ a má 46 znakov."
            return false
        }
        do {
            try store.save(text)
        } catch {
            problem = "Kľúč sa nepodarilo uložiť do Kľúčenky."
            return false
        }
        key = text
        hasKey = true
        problem = nil
        return true
    }

    func announce(_ endpoint: RemoteEndpoint) async throws {
        load()
        guard let key else { throw PhoneSigningError(message: "Zadajte prístupový kľúč kancelárie.") }
        var request = URLRequest(url: service.appendingPathComponent("v1/invitations"), timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["keys": endpoint.relayNames])
        let answer: (Data, URLResponse)
        do {
            answer = try await send(request)
        } catch {
            try Task.checkCancellation()
            // The first answer may only have been lost. The service counts the same pair once.
            guard let second = try? await send(request) else { throw Self.unavailable }
            answer = second
        }
        let result = (try? JSONDecoder().decode([String: String].self, from: answer.0))?["result"]
        switch ((answer.1 as? HTTPURLResponse)?.statusCode, result) {
        case (200, "ok"): return
        case (401, "unknown"):
            throw PhoneSigningError(message: "Služba nepozná prístupový kľúč kancelárie. Skontrolujte ho a zadajte znova.")
        case (402, "expired"):
            throw PhoneSigningError(message: "Prístup kancelárie k podpisu na diaľku nie je aktívny. Ostatné podpisovanie funguje ďalej.")
        case (429, "limit"):
            throw PhoneSigningError(message: "Kancelária vyčerpala mesačný počet žiadostí o podpis na diaľku.")
        case (429, "busy"):
            throw PhoneSigningError(message: "Kancelária má naraz priveľa otvorených žiadostí. Skúste to neskôr.")
        default: throw Self.unavailable
        }
    }

    private static let unavailable = PhoneSigningError(
        message: "Služba pre podpis na diaľku teraz neodpovedá. Pozvánka nevznikla. Skúste to neskôr.")

    nonisolated static let network: Load = { request in
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }
}

/// The key goes to the one server named in the app. The revocation list comes from the one named there.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}
