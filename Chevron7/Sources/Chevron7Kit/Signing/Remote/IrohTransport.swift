// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation

/// The relay both apps meet at. It is part of the app, never of an invitation, so a link cannot
/// send anybody to another server. Both sides must run a build with the same relay.
public struct RemoteRelay: Sendable, Equatable, RemoteRedacted {
    public let url: String
    /// Admits our apps to a private relay. Anybody can extract it from an app, so no document may
    /// depend on it. It only keeps strangers from using the relay as their own.
    let token: String?
    /// The service that admits only the invitations of a paying office. The Mac announces to it, the
    /// iPhone never calls it. Such a relay takes no token. See RemoteLink/access/README.md.
    public let access: String?

    public init(url: String, token: String? = nil, access: String? = nil) {
        self.url = url
        self.token = token
        self.access = access
    }

    /// The free public relay of the iroh authors in the EU. For development with samples only: no
    /// availability guarantee, and its operator advises against confidential data.
    public static let development = RemoteRelay(url: "https://euc1-1.relay.n0.iroh.link.")

    /// What a private build put into its Info.plist, see RemoteLink/relay/README.md. Without the entry
    /// the public relay. An unusable entry is nil, so a mistake never falls back to the public one.
    public init?(info: [String: Any]) {
        guard let entry = info["Chevron7RemoteRelay"] else {
            self = .development
            return
        }
        // Either a shared token or an access service, never both and never neither.
        guard let entry = entry as? [String: String], entry.count == 2,
              let address = entry["url"], Self.isPlainServer(address) else { return nil }
        if let access = entry["access"], Self.isPlainServer(access) {
            self.init(url: address, access: access)
        } else if let token = entry["token"], (32...256).contains(token.utf8.count),
                  token.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) {
            self.init(url: address, token: token)
        } else {
            return nil
        }
    }

    private static func isPlainServer(_ address: String) -> Bool {
        guard let parts = URLComponents(string: address), parts.scheme == "https", let host = parts.host else { return false }
        return !host.isEmpty && address == "https://\(host)" && !host.hasSuffix(".")
    }

    /// Follows "cez" in both apps, so each person knows where the encrypted document goes.
    public var serverName: String {
        if self == .development { return "verejný skúšobný server spoločnosti n0 v EÚ" }
        return "server \(URLComponents(string: url)?.host ?? url)"
    }
}

/// One side's transport key and the other side's public key, both derived from the invitation. The
/// relay sees the two public keys. They are new for every invitation and prove nobody's identity.
public struct RemoteEndpoint: Sendable, RemoteRedacted {
    let listens: Bool
    let secret: Data
    let peer: Data
    /// Both public keys as the relay writes them, the sender's first. An access service admits by them.
    public let relayNames: [String]

    init(_ role: RemoteChannel.Role, room: Data) throws {
        func key(_ label: String) throws -> Curve25519.Signing.PrivateKey {
            let seed = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: room),
                                              info: Data("Chevron7 remote endpoint v1/\(label)".utf8), outputByteCount: 32)
            return try .init(rawRepresentation: seed.withUnsafeBytes { Data($0) })
        }
        let sender = try key("sender"), signer = try key("signer")
        listens = role == .sender
        secret = (listens ? sender : signer).rawRepresentation
        peer = (listens ? signer : sender).publicKey.rawRepresentation
        relayNames = [sender, signer].map { $0.publicKey.rawRepresentation.map { String(format: "%02x", $0) }.joined() }
    }
}

/// The C interface in RemoteLink/include/chevron7_remote.h. Regular builds do not contain the
/// library, so nothing here refers to its symbols directly.
public struct RemoteLinkLibrary: Sendable {
    public typealias Event = @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafePointer<UInt8>?, Int) -> Void
    public typealias Start = @convention(c) (Int32, UnsafePointer<UInt8>?, UnsafePointer<UInt8>?, UnsafePointer<CChar>?,
                                             UnsafePointer<CChar>?, Event?, UnsafeMutableRawPointer?) -> OpaquePointer?
    public typealias Send = @convention(c) (OpaquePointer?, UnsafePointer<UInt8>?, Int) -> Int32
    public typealias Stop = @convention(c) (OpaquePointer?) -> Void

    let start: Start
    let send: Send
    let stop: Stop

    public init(start: @escaping Start, send: @escaping Send, stop: @escaping Stop) {
        self.start = start
        self.send = send
        self.stop = stop
    }

    #if os(macOS)
    /// Nil when this build has no remote signing. The library stays loaded, its threads may outlive a session.
    public init?(contentsOf file: URL) {
        guard let image = dlopen(file.path, RTLD_NOW | RTLD_LOCAL), let start = dlsym(image, "c7_remote_start"),
              let send = dlsym(image, "c7_remote_send"), let stop = dlsym(image, "c7_remote_stop") else { return nil }
        self.init(start: unsafeBitCast(start, to: Start.self), send: unsafeBitCast(send, to: Send.self),
                  stop: unsafeBitCast(stop, to: Stop.self))
    }
    #endif
}

/// Carries the sealed frames of one session through the relay. The relay sees IP addresses, times
/// and sizes. The two people never learn each other's IP address, because there is no direct path.
@MainActor
public final class IrohTransport: RemoteTransport {
    public var onOpen: (() -> Void)?
    public var onFrame: ((Data) -> Void)?
    public var onClose: (() -> Void)?
    /// The reason number from RemoteLink for diagnostics. It holds no address or name.
    public private(set) var closeReason: Int?

    private let endpoint: RemoteEndpoint
    private let relay: RemoteRelay
    private let library: RemoteLinkLibrary
    private var sent: (@MainActor () -> Void)?
    private var finished = false
    nonisolated(unsafe) private var link: OpaquePointer?

    public init(_ endpoint: RemoteEndpoint, relay: RemoteRelay, library: RemoteLinkLibrary) {
        self.endpoint = endpoint
        self.relay = relay
        self.library = library
    }

    deinit { if let link { library.stop(link) } }

    public func start() {
        guard link == nil, !finished else { return }
        // Released by the last event. The library may still call after this object is gone.
        let sink = Unmanaged.passRetained(Sink(self))
        link = endpoint.secret.withUnsafeBytes { own in
            endpoint.peer.withUnsafeBytes { peer in
                library.start(endpoint.listens ? 1 : 0, own.bindMemory(to: UInt8.self).baseAddress,
                              peer.bindMemory(to: UInt8.self).baseAddress, relay.url, relay.token, Self.event, sink.toOpaque())
            }
        }
        guard link == nil else { return }
        sink.release()
        // The caller is still inside its own start.
        Task { self.close() }
    }

    public func send(_ frame: Data, completion: @escaping @MainActor () -> Void) {
        guard let link, sent == nil else { return close() }
        sent = completion
        let status = frame.withUnsafeBytes { library.send(link, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        if status != 0 { close() }
    }

    public func stop() {
        finished = true
        sent = nil
        onOpen = nil
        onFrame = nil
        onClose = nil
        if let link { library.stop(link) }
        link = nil
    }

    private func close() {
        guard !finished else { return }
        let report = onClose
        stop()
        report?()
    }

    private final class Sink: @unchecked Sendable {
        // Read on the main thread only.
        weak var owner: IrohTransport?
        init(_ owner: IrohTransport) { self.owner = owner }
    }

    private static let event: RemoteLinkLibrary.Event = { context, event, bytes, count in
        guard let context else { return }
        let sink = Unmanaged<Sink>.fromOpaque(context)
        let target = sink.takeUnretainedValue()
        let frame = event == 2 ? bytes.map { Data(bytes: $0, count: count) } : nil
        // Wait for the main thread, so frames keep their order and a busy app slows the peer down
        // instead of filling memory. The library's stop never waits, so this cannot deadlock.
        DispatchQueue.main.sync {
            MainActor.assumeIsolated { target.owner?.receive(event, frame, count) }
        }
        if event == 4 { sink.release() }
    }

    private func receive(_ event: Int32, _ frame: Data?, _ count: Int) {
        guard !finished else { return }
        switch event {
        case 1: onOpen?()
        case 2: if let frame { onFrame?(frame) }
        case 3:
            let done = sent
            sent = nil
            done?()
        default:
            closeReason = count
            close()
        }
    }
}
