// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Chevron7TestSupport
import Foundation
import XCTest
@testable import Chevron7App

/// Avoid even an initial Keychain scan while creating a test store. Tests that
/// need certificates install their specific provider before presenting a view.
private struct OfflineTestProvider: QualifiedSigningProviding {
    func availableIdentities() async -> [SigningIdentityInfo] { [] }
    func sign(_ request: SigningRequest) async throws -> SignedConversionResult {
        throw CocoaError(.featureUnsupported)
    }
}

extension XCTestCase {
    /// An `AppSettingsStore` whose evidence register, vision bank, output, templates and
    /// signature images live in a temporary folder removed when the test ends, never in
    /// the user's real `~/Library/Application Support/Chevron7`.
    ///
    /// When no `ezzkAccountController` is given, this builds one in Demo mode with an
    /// in-memory credential store and a transport that never touches the network: whatever
    /// EZZK mode and Keychain credentials the developer's real, saved `AppSettings` carry
    /// (`AppSettingsStore.init` otherwise defaults to `EZZKAccountController(mode:
    /// loaded.ezzkMode)`, which reads the real Keychain) must never reach a test. Its
    /// production policy is `.refused`, never the developer's real owner switch.
    ///
    /// Settings load from and save to a fresh `MemoryUserDefaults`, never `.standard`: under
    /// XCTest that is `com.apple.dt.xctest.tool` in `~/Library/Preferences`, so every
    /// `settings` change a test made would persist and be what the next test loads.
    @MainActor
    func makeSettingsStore(ezzkAccountController: EZZKAccountController? = nil) -> AppSettingsStore {
        let controller = ezzkAccountController ?? EZZKAccountController(
            mode: .demo,
            credentialStore: MemoryCredentialStore(),
            transportFactory: { _ in ScriptedTransport([]) }, productionPolicy: .refused)
        return AppSettingsStore(ezzkAccountController: controller,
                                 storageRoot: makeTemporaryDirectory("app-storage"),
                                 defaults: MemoryUserDefaults(), signingProvider: OfflineTestProvider())
    }

    /// A second `AppSettingsStore` on the same temporary root and EZZK controller as `store`,
    /// as after an app restart: whatever `store` wrote to disk is read again.
    @MainActor
    func makeRestartedSettingsStore(from store: AppSettingsStore) -> AppSettingsStore {
        AppSettingsStore(ezzkAccountController: store.ezzkAccountController,
                         storageRoot: store.storageRoot, defaults: MemoryUserDefaults(), signingProvider: OfflineTestProvider())
    }

    /// An `AppSettingsStore` whose register.json is unreadable from the start (a temporary
    /// folder, never the real register), so `evidenceStore.loadError` is already set when
    /// the store returns. Used to prove code that must refuse to touch the register or the
    /// evidence number pool while it cannot be trusted.
    @MainActor
    func makeSettingsStoreWithUnreadableRegister(ezzkAccountController: EZZKAccountController? = nil) throws -> AppSettingsStore {
        let storageRoot = makeTemporaryDirectory("app-storage")
        let evidence = storageRoot.appendingPathComponent("Evidence", isDirectory: true)
        try FileManager.default.createDirectory(at: evidence, withIntermediateDirectories: true)
        try Data(#"{"not":"an array"}"#.utf8).write(to: evidence.appendingPathComponent("register.json"))
        let controller = ezzkAccountController ?? EZZKAccountController(
            mode: .demo,
            credentialStore: MemoryCredentialStore(),
            transportFactory: { _ in ScriptedTransport([]) }, productionPolicy: .refused)
        return AppSettingsStore(ezzkAccountController: controller, storageRoot: storageRoot,
                                 defaults: MemoryUserDefaults(), signingProvider: OfflineTestProvider())
    }
}

/// In-memory `EZZKSOAPCredentialStoring` double: never the real Keychain.
final class MemoryCredentialStore: EZZKSOAPCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [EZZKEnvironment: EZZKSOAPCredentials] = [:]
    private var failureOnDelete: Error?

    var deleteFailure: Error? {
        get { lock.withLock { failureOnDelete } }
        set { lock.withLock { failureOnDelete = newValue } }
    }

    /// Thrown by `load`, as the Keychain does when it refuses to hand an item over.
    var loadFailure: Error? {
        get { lock.withLock { failureOnLoad } }
        set { lock.withLock { failureOnLoad = newValue } }
    }
    private var failureOnLoad: Error?

    func load(environment: EZZKEnvironment) throws -> EZZKSOAPCredentials? {
        try lock.withLock {
            if let failureOnLoad { throw failureOnLoad }
            return items[environment]
        }
    }

    func save(_ credentials: EZZKSOAPCredentials, environment: EZZKEnvironment) throws {
        lock.withLock { items[environment] = credentials }
    }

    func delete(environment: EZZKEnvironment) throws {
        try lock.withLock {
            if let failureOnDelete { throw failureOnDelete }
            items[environment] = nil
        }
    }
}

/// Scripted `EZZKHTTPTransport` double: never a real network request.
final class ScriptedTransport: EZZKHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [String]
    private var recorded: [URLRequest] = []

    private let serverDate: Date?

    init(_ replies: [String], serverDate: Date? = nil) {
        self.replies = replies
        self.serverDate = serverDate
    }

    var requestCount: Int {
        lock.withLock { recorded.count }
    }

    /// SOAP operation of each request, read from the action in its Content-Type.
    var operations: [String] {
        lock.withLock { recorded }.compactMap { request in
            request.value(forHTTPHeaderField: "Content-Type")?
                .components(separatedBy: "/").last?
                .replacingOccurrences(of: "\"", with: "")
        }
    }

    /// Request bodies as text, in order.
    var bodies: [String] {
        lock.withLock { recorded }.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let body: String? = lock.withLock {
            recorded.append(request)
            return replies.isEmpty ? nil : replies.removeFirst()
        }
        guard let body else { throw URLError(.badServerResponse) }
        // A real "Date" header on every reply, so `EZZKSOAPClient.serverTime()` (which reads
        // it, not the body) works against a script the same way it does against EZZK.
        return (Data(body.utf8),
               HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                               headerFields: ["Date": Self.httpDateFormatter.string(from: serverDate ?? Date())])!)
    }

    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter
    }()
}

/// `EZZKHTTPTransport` double that holds every request until the test releases it, so a
/// test can act while a sign-in is still `.verifying`. Never a real network request.
final class GatedTransport: EZZKHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let reply: String
    private var released = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var count = 0

    init(reply: String) {
        self.reply = reply
    }

    var requestCount: Int {
        lock.withLock { count }
    }

    func release() {
        let resumed: [CheckedContinuation<Void, Never>] = lock.withLock {
            released = true
            defer { waiting = [] }
            return waiting
        }
        resumed.forEach { $0.resume() }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeNow: Bool = lock.withLock {
                count += 1
                if released { return true }
                waiting.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
        return (Data(reply.utf8),
                HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
    }
}
