// SPDX-License-Identifier: EUPL-1.2
// Based on the relay session cryptography from Experiments/PCAProbe.
import CryptoKit
import Foundation

/// Carries opaque frames between two endpoints and nothing else. An implementation cannot
/// name a signer, choose a document or ask for a signature. It sees ciphertext and its size.
@MainActor
public protocol RemoteTransport: AnyObject {
    /// Both endpoints are attached and whole frames may flow.
    var onOpen: (() -> Void)? { get set }
    var onFrame: ((Data) -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    func start()
    /// Call `completion` once the frame left local memory. The next frame waits for it.
    func send(_ frame: Data, completion: @escaping @MainActor () -> Void)
    func stop()
}

/// An ephemeral X25519 session over an untrusted transport. The peers prove who they are to
/// each other separately, by signing `binding` with the keys from the invitation.
@MainActor
final class RemoteChannel {
    enum Role: Sendable { case sender, signer }
    enum Kind: UInt8, Sendable { case sender = 1, signer, challenge, proof, document, returned, saved, declined }

    static let chunk = 64 * 1024
    static let maxFrame = chunk + 28

    var onReady: (() -> Void)?
    var onMessage: ((Kind, Data) -> Void)?
    var onFailure: ((RemoteFailure) -> Void)?
    /// The only messages the session accepts now, with the largest payload of each.
    var expected: [Kind: Int] = [:]
    private(set) var binding = Data()

    private let role: Role
    private let room: Data
    private let transport: any RemoteTransport
    private var ownKey: Curve25519.KeyAgreement.PrivateKey?
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var queue: [(bytes: Data, offset: Int, completion: (() -> Void)?)] = []
    private var writing = false
    private var incoming: (kind: Kind, count: Int, bytes: Data)?
    private var stopped = false

    init(role: Role, room: Data, transport: any RemoteTransport) {
        self.role = role
        self.room = room
        self.transport = transport
    }

    func start() {
        guard ownKey == nil, !stopped else { return }
        let key = Curve25519.KeyAgreement.PrivateKey()
        ownKey = key
        transport.onOpen = { [weak self] in
            guard let self, !self.stopped, self.binding.isEmpty else { return }
            // The other key may arrive before this one is confirmed. Nothing may overtake it.
            self.writing = true
            self.transport.send(key.publicKey.rawRepresentation) { [weak self] in
                self?.writing = false
                self?.pump()
            }
        }
        transport.onFrame = { [weak self] frame in self?.consume(frame) }
        transport.onClose = { [weak self] in self?.fail(.disconnected) }
        transport.start()
    }

    func send(_ kind: Kind, _ payload: Data = Data(), completion: (() -> Void)? = nil) {
        guard !stopped, sendKey != nil, let count = UInt32(exactly: payload.count) else { return fail(.untrusted) }
        let header = Data([kind.rawValue]) + withUnsafeBytes(of: count.bigEndian) { Data($0) }
        queue.append((header + payload, 0, completion))
        pump()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        transport.onOpen = nil
        transport.onFrame = nil
        transport.onClose = nil
        transport.stop()
        ownKey = nil
        sendKey = nil
        receiveKey = nil
        binding = Data()
        queue = []
        incoming = nil
        expected = [:]
        onReady = nil
        onMessage = nil
        onFailure = nil
    }

    // One frame in flight. A 32 MB document never sits in a second, encrypted copy.
    private func pump() {
        guard !stopped, !writing, let next = queue.first, let key = sendKey else { return }
        let end = min(next.offset + Self.chunk, next.bytes.count)
        do {
            let nonce = try ChaChaPoly.Nonce(data: Self.nonce(sent))
            let frame = try ChaChaPoly.seal(next.bytes[next.offset..<end], using: key, nonce: nonce,
                                            authenticating: binding).combined
            sent += 1
            writing = true
            transport.send(frame) { [weak self] in
                guard let self, !self.stopped, self.writing else { return }
                self.writing = false
                if end == next.bytes.count {
                    self.queue.removeFirst()
                    next.completion?()
                } else { self.queue[0].offset = end }
                self.pump()
            }
        } catch { fail(.untrusted) }
    }

    private func consume(_ frame: Data) {
        guard !stopped else { return }
        do {
            if receiveKey == nil {
                try establish(frame)
                onReady?()
                return
            }
            guard let key = receiveKey, (29...Self.maxFrame).contains(frame.count),
                  frame.prefix(12) == Self.nonce(received) else { throw RemoteProblem.untrusted }
            let plain = try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: frame), using: key, authenticating: binding)
            received += 1
            try assemble(plain)
        } catch { fail(.untrusted) }
    }

    private func assemble(_ plain: Data) throws {
        var message: (kind: Kind, count: Int, bytes: Data)
        if var partial = incoming {
            incoming = nil
            partial.bytes.append(plain)
            message = partial
        } else {
            guard plain.count >= 5, let tag = plain.first, let kind = Kind(rawValue: tag),
                  let limit = expected[kind] else { throw RemoteProblem.untrusted }
            let count = Int(RemoteBytes.number(plain.dropFirst().prefix(4)))
            // Refuse the announced length before buffering anything that follows it.
            guard count <= limit else { throw RemoteProblem.untrusted }
            message = (kind, count, Data(plain.dropFirst(5)))
        }
        guard message.bytes.count <= message.count else { throw RemoteProblem.untrusted }
        guard message.bytes.count == message.count else {
            incoming = message
            return
        }
        onMessage?(message.kind, message.bytes)
    }

    private func establish(_ remote: Data) throws {
        // Only canonical little-endian u-coordinates below 2^255 - 19.
        let prime = [UInt8(0x7f)] + Array(repeating: UInt8(0xff), count: 30) + [0xed]
        guard let own = ownKey, remote.count == 32, remote.reversed().lexicographicallyPrecedes(prime) else {
            throw RemoteProblem.untrusted
        }
        let mine = own.publicKey.rawRepresentation
        guard mine != remote else { throw RemoteProblem.untrusted }
        let shared = try own.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: remote))
        guard shared.withUnsafeBytes({ $0.reduce(UInt8.zero, |) != 0 }) else { throw RemoteProblem.untrusted }
        let salt = Data(SHA256.hash(data: Data("Chevron7 remote X25519 v1\0".utf8) + room
            + (role == .sender ? mine + remote : remote + mine)))
        func derive(_ label: String) -> SymmetricKey {
            shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                sharedInfo: Data(("Chevron7 remote v1/" + label).utf8), outputByteCount: 32)
        }
        let toSigner = derive("to-signer"), toSender = derive("to-sender")
        sendKey = role == .sender ? toSigner : toSender
        receiveKey = role == .sender ? toSender : toSigner
        binding = derive("binding").withUnsafeBytes { Data($0) }
        ownKey = nil
    }

    // Each direction has its own key, so the ordered counter is a safe nonce.
    private static func nonce(_ counter: UInt64) -> Data { Data([0x43, 0x37, 0x52, 0x01]) + RemoteBytes.word(counter) }

    private func fail(_ reason: RemoteFailure) {
        guard !stopped else { return }
        let report = onFailure
        stop()
        report?(reason)
    }
}
