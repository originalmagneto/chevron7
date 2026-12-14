// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Foundation

/// Forwards one browser extension message to the running app and hands back one reply.
///
/// The same steps as the Safari appex (`Chevron7WebExtensionHandler`): ask the
/// launchd agent for the app's endpoint, check that the agent and the app carry
/// Chevron7's signature, call one method and deliver exactly one reply. The
/// Chromium native messaging host uses it; the appex keeps its own copy until a
/// Safari run can confirm that moving it there changes nothing.
///
/// Nothing here repeats a request. A missing app becomes one "unavailable" reply,
/// and the extension decides whether a status request is worth asking again.
public enum WebBridgeRelay {
    /// The reply for a message that never reached the app.
    public static var unavailableReply: [String: Any] { ["ok": false, "error": "Chevron7 nebeží alebo nie je dostupný."] }

    /// Message kinds the relay passes on. Anything else is answered without contacting the app.
    public static let kinds: Set<String> = ["status", "sign", "sign-begin", "sign-result"]

    /// Relays `message` and calls `completion` once with the reply.
    public static func forward(message: Any?, completion: @escaping @Sendable (ReplyPayload) -> Void) {
        guard let message = message as? [String: Any],
              let kind = message["kind"] as? String else {
            completion(ReplyPayload(["ok": false, "error": "Neplatná správa z rozšírenia."]))
            return
        }
        guard kinds.contains(kind) else {
            completion(ReplyPayload(["ok": false, "error": "Neznámy typ správy: \(kind)"]))
            return
        }
        let request = RelayRequest(kind: kind, request: message["request"])

        let agent = NSXPCConnection(machServiceName: WebSigningBridge.machServiceName, options: [])
        agent.remoteObjectInterface = NSXPCInterface(with: WebBridgeRendezvousProtocol.self)
        // Documents go only to Chevron7: the name must be held by our agent and
        // the endpoint it hands back must belong to the app.
        agent.setCodeSigningRequirement(WebBridgeCodeRequirement.requirement(for: [.agent]))
        agent.resume()

        let state = RelayState(agent: agent, completion: completion)
        agent.interruptionHandler = { state.finish(unavailableReply) }
        agent.invalidationHandler = { state.finish(unavailableReply) }

        guard let rendezvous = agent.remoteObjectProxyWithErrorHandler({ error in
            state.finish(["ok": false, "error": "Služba aplikácie Chevron7 nie je dostupná: \(error.localizedDescription)"])
        }) as? WebBridgeRendezvousProtocol else {
            state.finish(unavailableReply)
            return
        }

        rendezvous.appEndpoint { endpoint in
            guard let endpoint else {
                state.finish(unavailableReply)
                return
            }
            let connection = NSXPCConnection(listenerEndpoint: endpoint)
            connection.remoteObjectInterface = NSXPCInterface(with: WebSigningBridgeProtocol.self)
            connection.setCodeSigningRequirement(WebBridgeCodeRequirement.requirement(for: [.app]))
            connection.resume()
            state.attach(connection)
            connection.interruptionHandler = { state.finish(unavailableReply) }
            connection.invalidationHandler = { state.finish(unavailableReply) }

            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
                state.finish(["ok": false, "error": "Spojenie s aplikáciou Chevron7 zlyhalo: \(error.localizedDescription)"])
            }) as? WebSigningBridgeProtocol else {
                state.finish(unavailableReply)
                return
            }
            dispatch(request, proxy: proxy, finish: state.finish)
        }
    }

    private static func dispatch(_ message: RelayRequest, proxy: WebSigningBridgeProtocol,
                                 finish: @escaping @Sendable ([String: Any]) -> Void) {
        switch message.kind {
        case "status":
            proxy.status { ready, version in
                finish(["ok": true, "ready": ready, "version": version])
            }
        case "sign", "sign-begin":
            guard let requestJSON = message.request as? String,
                  let data = requestJSON.data(using: .utf8) else {
                finish(["ok": false, "error": "Požiadavka na podpis je poškodená."])
                return
            }
            if message.kind == "sign" {
                proxy.sign(request: data) { response, error in
                    if let error {
                        finish(WebSigningBridge.failureReply(error: error))
                        return
                    }
                    guard let response, let text = String(data: response, encoding: .utf8) else {
                        finish(["ok": false, "error": "Chevron7 vrátil prázdnu odpoveď."])
                        return
                    }
                    finish(["ok": true, "response": text])
                }
            } else {
                proxy.beginSign(request: data) { jobID, error in
                    guard let jobID else {
                        finish(["ok": false, "error": error ?? "Chevron7 požiadavku na podpis neprijal."])
                        return
                    }
                    finish(["ok": true, "jobID": jobID])
                }
            }
        case "sign-result":
            guard let jobID = message.request as? String, !jobID.isEmpty else {
                finish(["ok": false, "error": "Chýba identifikátor podpisovania."])
                return
            }
            proxy.signResult(jobID: jobID) { done, response, error in
                guard done else {
                    finish(["ok": true, "done": false])
                    return
                }
                if let error {
                    finish(WebSigningBridge.failureReply(error: error, done: true))
                    return
                }
                guard let response, let text = String(data: response, encoding: .utf8) else {
                    finish(["ok": false, "done": true, "error": "Chevron7 vrátil prázdnu odpoveď."])
                    return
                }
                finish(["ok": true, "done": true, "response": text])
            }
        default:
            finish(["ok": false, "error": "Neznámy typ správy: \(message.kind)"])
        }
    }

    /// A reply dictionary carried across the XPC queues. It holds only JSON values.
    public struct ReplyPayload: @unchecked Sendable {
        public let value: [String: Any]
        public init(_ value: [String: Any]) { self.value = value }
    }
}

/// The parts of the extension message the relay reads, captured before any XPC callback.
private struct RelayRequest: @unchecked Sendable {
    let kind: String
    let request: Any?
}

/// Guards the single-reply rule across the XPC handlers, which fire on different queues.
private final class RelayState: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let agent: NSXPCConnection
    private var app: NSXPCConnection?
    private let completion: @Sendable (WebBridgeRelay.ReplyPayload) -> Void

    init(agent: NSXPCConnection, completion: @escaping @Sendable (WebBridgeRelay.ReplyPayload) -> Void) {
        self.agent = agent
        self.completion = completion
    }

    func attach(_ connection: NSXPCConnection) {
        lock.lock()
        app = connection
        lock.unlock()
    }

    func finish(_ payload: [String: Any]) {
        lock.lock()
        if done {
            lock.unlock()
            return
        }
        done = true
        let app = self.app
        lock.unlock()
        app?.invalidate()
        agent.invalidate()
        completion(WebBridgeRelay.ReplyPayload(payload))
    }
}
