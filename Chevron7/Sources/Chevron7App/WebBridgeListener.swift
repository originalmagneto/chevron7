// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation
import Chevron7Identity
import Chevron7Kit
import Chevron7WebBridge
import Chevron7Integration
import os

/// Publishes the endpoint the Safari web extension handler and the Chromium
/// native messaging host connect to.
///
/// The handler is sandboxed and can do nothing useful on its own, so everything
/// it receives from a state portal arrives here. The anonymous endpoint is handed
/// out only by the agent, but any process of the same user could otherwise reach
/// it, so the listener admits only the extension, the Chromium host (and
/// `webbridge-probe`) by code signing requirement, and talks only to the agent it expects
/// (`WebBridgeCodeRequirement`).
final class WebBridgeListener: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    static let shared = WebBridgeListener()

    private let log = Logger(subsystem: ProductIdentity.bundleIdentifier, category: "web-bridge")
    private var listener: NSXPCListener?
    private var rendezvous: NSXPCConnection?
    private let lock = NSLock()
    private var signHandler: (@Sendable (WebSignRequest, WebSignBrowser) async throws -> WebSignResponse)?
    private let jobs = WebSignJobStore()
    private var integrationHandler: (@Sendable (Data) async -> Data)?

    func setIntegrationHandler(_ handler: @escaping @Sendable (Data) async -> Data) {
        lock.lock()
        defer { lock.unlock() }
        integrationHandler = handler
    }

    /// Installs the handler that turns a portal request into a real signature.
    /// Kept injectable so the transport can be exercised without the signing UI.
    /// The browser comes from the caller's code signature (`WebSignBrowser`).
    func setSignHandler(_ handler: @escaping @Sendable (WebSignRequest, WebSignBrowser) async throws -> WebSignResponse) {
        lock.lock()
        defer { lock.unlock() }
        signHandler = handler
    }

    /// Publishes an anonymous listener and registers it with the launchd agent.
    ///
    /// launchd owns the Mach service name and only hands it to the process it
    /// launches, so the app cannot claim it directly. It publishes an anonymous
    /// endpoint instead and leaves the name to the agent.
    func start() {
        guard listener == nil else { return }
        let listener = NSXPCListener.anonymous()
        listener.setConnectionCodeSigningRequirement(
            WebBridgeCodeRequirement.requirement(for: WebBridgeCallerRole.endpointClient.peers))
        listener.delegate = self
        listener.resume()
        self.listener = listener

        let connection = NSXPCConnection(machServiceName: WebSigningBridge.machServiceName, options: [])
        connection.remoteObjectInterface = NSXPCInterface(with: WebBridgeRendezvousProtocol.self)
        // Whoever holds the name gets our endpoint, so it must be our agent.
        connection.setCodeSigningRequirement(WebBridgeCodeRequirement.requirement(for: [.agent]))
        // The agent quits after an update to let launchd start the current one
        // (`WebBridgeAgentStaleness`), and it forgets the endpoint with its
        // process. Registering again on the same connection launches the new
        // agent; without it Safari found no app until Chevron7 was restarted.
        connection.interruptionHandler = { [weak self] in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                self?.registerAgain()
            }
        }
        connection.resume()
        self.rendezvous = connection
        register(on: connection, endpoint: listener.endpoint)
    }

    private func register(on connection: NSXPCConnection, endpoint: NSXPCListenerEndpoint) {
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ [log] error in
            log.error("Web bridge agent unreachable: \(error.localizedDescription, privacy: .public)")
        }) as? WebBridgeRendezvousProtocol else {
            log.error("Web bridge agent proxy unavailable")
            return
        }
        proxy.registerApp(endpoint: endpoint)
        log.info("Web bridge registered with \(WebSigningBridge.machServiceName, privacy: .public)")
    }

    private func registerAgain() {
        DispatchQueue.main.async { [self] in
            // stop() clears both; a stopped bridge stays stopped.
            guard let connection = rendezvous, let listener else { return }
            log.info("Web bridge agent restarted; registering again")
            register(on: connection, endpoint: listener.endpoint)
        }
    }

    func stop() {
        rendezvous?.invalidate()
        rendezvous = nil
        listener?.invalidate()
        listener = nil
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let integrationRequirement = WebBridgeCodeRequirement.requirement(for: [.integrationClient])
        if WebBridgeCodeRequirement.process(connection.processIdentifier, satisfies: integrationRequirement) {
            connection.setCodeSigningRequirement(integrationRequirement)
            lock.lock()
            let handler = integrationHandler
            lock.unlock()
            guard let handler else { return false }
            connection.exportedInterface = NSXPCInterface(with: IntegrationBridgeProtocol.self)
            let service = IntegrationConnection(handler: handler)
            connection.exportedObject = service
            connection.invalidationHandler = { service.cancelRequests() }
            connection.interruptionHandler = { service.cancelRequests() }
        } else {
            let requirement = WebBridgeCodeRequirement.requirement(for: [.webExtension, .probe, .browserHost])
            guard WebBridgeCodeRequirement.process(connection.processIdentifier, satisfies: requirement) else { return false }
            connection.setCodeSigningRequirement(requirement)
            // The pinned requirement admits all three, so whether this is the
            // Chromium host is decided here, once, from the same signature check.
            let browserHost = WebBridgeCodeRequirement.requirement(for: [.browserHost])
            let fromChromiumHost = WebBridgeCodeRequirement.process(connection.processIdentifier, satisfies: browserHost)
            connection.exportedInterface = NSXPCInterface(with: WebSigningBridgeProtocol.self)
            connection.exportedObject = WebSigningConnection(listener: self, fromChromiumHost: fromChromiumHost)
        }
        connection.resume()
        return true
    }
}

/// Carries the XPC reply closure into the signing task. NSXPC guarantees the
/// reply is invoked at most once, which this type does not itself enforce.
private final class ReplyBox: @unchecked Sendable {
    let value: (Data?, String?) -> Void

    init(_ value: @escaping (Data?, String?) -> Void) {
        self.value = value
    }
}

/// The web signing interface of one connection, which knows whether it serves the
/// Safari extension or the Chromium host.
private final class WebSigningConnection: NSObject, WebSigningBridgeProtocol, @unchecked Sendable {
    let listener: WebBridgeListener
    let fromChromiumHost: Bool

    init(listener: WebBridgeListener, fromChromiumHost: Bool) {
        self.listener = listener
        self.fromChromiumHost = fromChromiumHost
    }

    func status(reply: @escaping (Bool, String) -> Void) {
        listener.status(reply: reply)
    }

    func sign(request: Data, reply: @escaping (Data?, String?) -> Void) {
        listener.sign(request: request, fromChromiumHost: fromChromiumHost, reply: reply)
    }

    func beginSign(request: Data, reply: @escaping (String?, String?) -> Void) {
        listener.beginSign(request: request, fromChromiumHost: fromChromiumHost, reply: reply)
    }

    func signResult(jobID: String, reply: @escaping (Bool, Data?, String?) -> Void) {
        listener.signResult(jobID: jobID, reply: reply)
    }
}

extension WebBridgeListener {
    func status(reply: @escaping (Bool, String) -> Void) {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
            ?? Bundle.main.infoDictionary?["CFBundleVersion"] as? String
            ?? "dev"
        lock.lock()
        let ready = signHandler != nil
        lock.unlock()
        reply(ready, version)
    }

    func sign(request: Data, fromChromiumHost: Bool, reply: @escaping (Data?, String?) -> Void) {
        let decoded: (handler: @Sendable (WebSignRequest, WebSignBrowser) async throws -> WebSignResponse, request: WebSignRequest)
        switch accept(request) {
        case .success(let accepted): decoded = accepted
        case .failure(let message):
            reply(nil, message.text)
            return
        }

        // NSXPC hands back a plain closure; the signing work is async, so it is
        // carried across the task boundary explicitly.
        let sendableReply = ReplyBox(reply)
        Task {
            do {
                let browser = WebSignBrowser(fromChromiumHost: fromChromiumHost, named: decoded.request.browser)
                let response = try await decoded.handler(decoded.request, browser)
                sendableReply.value(try JSONEncoder().encode(response), nil)
            } catch {
                sendableReply.value(nil, error.localizedDescription)
            }
        }
    }

    func beginSign(request: Data, fromChromiumHost: Bool, reply: @escaping (String?, String?) -> Void) {
        let decoded: (handler: @Sendable (WebSignRequest, WebSignBrowser) async throws -> WebSignResponse, request: WebSignRequest)
        switch accept(request) {
        case .success(let accepted): decoded = accepted
        case .failure(let message):
            reply(nil, message.text)
            return
        }

        let jobID = jobs.begin()
        let jobs = self.jobs
        Task {
            do {
                let browser = WebSignBrowser(fromChromiumHost: fromChromiumHost, named: decoded.request.browser)
                let response = try await decoded.handler(decoded.request, browser)
                jobs.finish(jobID, response: try JSONEncoder().encode(response), error: nil)
            } catch {
                jobs.finish(jobID, response: nil, error: error.localizedDescription)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + jobs.lifetime + 1) {
                jobs.removeExpired()
            }
        }
        reply(jobID, nil)
    }

    func signResult(jobID: String, reply: @escaping (Bool, Data?, String?) -> Void) {
        switch jobs.state(of: jobID) {
        case .pending:
            reply(false, nil, nil)
        case .finished(let response, let error):
            reply(true, response, error)
        case .unknown:
            reply(true, nil, "Požiadavka na podpis sa v aplikácii Chevron7 nenašla. Skúste podpísať znova.")
        }
    }

    private struct RejectedRequest: Error {
        let text: String
    }

    /// Decodes a request from the extension and pairs it with the installed handler.
    private func accept(_ request: Data)
        -> Result<(handler: @Sendable (WebSignRequest, WebSignBrowser) async throws -> WebSignResponse, request: WebSignRequest), RejectedRequest> {
        lock.lock()
        let handler = signHandler
        lock.unlock()

        guard let handler else {
            return .failure(RejectedRequest(text: "Podpisovanie z prehliadača zatiaľ nie je v tejto zostave zapojené."))
        }

        do {
            return .success((handler, try JSONDecoder().decode(WebSignRequest.self, from: request)))
        } catch {
            // The detail goes back to the page on purpose: without it a wire
            // format mismatch looks the same as a corrupt document, and the
            // console is the only place this is ever debugged.
            let detail: String
            if let decoding = error as? DecodingError, case let .keyNotFound(key, _) = decoding {
                detail = "chýba pole \(key.stringValue)"
            } else if let decoding = error as? DecodingError, case let .typeMismatch(_, context) = decoding {
                detail = "nesprávny typ poľa \(context.codingPath.map(\.stringValue).joined(separator: "."))"
            } else {
                detail = String(describing: error)
            }
            log.error("Rejected a malformed web sign request: \(String(describing: error), privacy: .public)")
            return .failure(RejectedRequest(text: "Požiadavka na podpis je poškodená: \(detail)"))
        }
    }
}

/// The integration interface is never exported to Safari's connection.
private final class IntegrationConnection: NSObject, IntegrationBridgeProtocol, @unchecked Sendable {
    let handler: @Sendable (Data) async -> Data
    private let lock = NSLock()
    private var requests: [UUID: Task<Void, Never>] = [:]
    private var closed = false
    init(handler: @escaping @Sendable (Data) async -> Data) { self.handler = handler }
    func execute(request: Data, reply: @escaping (Data) -> Void) {
        let box = IntegrationReply(reply)
        let id = UUID()
        lock.lock()
        guard !closed else { lock.unlock(); box.reply(Data()); return }
        requests[id] = Task {
            box.reply(await handler(request))
            _ = lock.withLock { requests.removeValue(forKey: id) }
        }
        lock.unlock()
    }
    func cancelRequests() {
        let pending = lock.withLock { () -> [Task<Void, Never>] in
            closed = true
            let tasks = Array(requests.values)
            requests.removeAll()
            return tasks
        }
        pending.forEach { $0.cancel() }
    }
}

private final class IntegrationReply: @unchecked Sendable {
    let reply: (Data) -> Void
    init(_ reply: @escaping (Data) -> Void) { self.reply = reply }
}
