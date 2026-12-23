// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation
import Observation

/// The sender's side of one remote signature: one invitation, one document, one recipient, one
/// result. The document and its name stay here until `release()`. Nothing is retried.
@MainActor @Observable
public final class RemoteSender {
    public enum Phase: Equatable {
        case idle, waiting, proving, checkingAccess, review(RemotePerson), signing, checkingReturn, confirming, saved
        case failed(RemoteFailure)
    }

    /// Verify the card signature against the pinned issuer and return the holder's name.
    public typealias AccessCheck = @MainActor (_ message: Data, _ proof: RemoteProof) async throws -> String

    public private(set) var phase: Phase = .idle
    /// True as soon as any part of the document may have left this Mac.
    public private(set) var released = false
    public let links: RemoteLinks
    public let sourceDigest: Data
    /// The returned file is untrusted until the caller verified it. Save it before `acknowledgeSave()`.
    public var onReturn: ((Data, RemotePerson) -> Void)?
    /// Called once when the request ends in `.failed`.
    public var onFailure: ((RemoteFailure) -> Void)?

    @ObservationIgnored private let invitation: RemoteInvitation
    @ObservationIgnored private var document: Data?
    @ObservationIgnored private let salt = RemoteBytes.random(32)
    @ObservationIgnored private let nonce = RemoteBytes.random(RemoteProtocol.nonceSize)
    @ObservationIgnored private let commitment: Data
    @ObservationIgnored private let checkAccess: AccessCheck
    @ObservationIgnored private let limits: RemoteLimits
    @ObservationIgnored private var channel: RemoteChannel?
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var check: Task<Void, Never>?
    @ObservationIgnored private var recipient: RemotePerson?
    @ObservationIgnored private var resultDigest = Data()

    public init(name: String, pdf: Data, limits: RemoteLimits = .init(), checkAccess: @escaping AccessCheck) throws {
        let payload = try NearbyPayload.document(name: name, bytes: pdf)
        document = payload
        sourceDigest = Data(SHA256.hash(data: pdf))
        commitment = RemoteProtocol.commitment(salt: salt, document: payload)
        invitation = try .issue()
        links = invitation.links
        self.limits = limits
        self.checkAccess = checkAccess
    }

    /// Where a transport waits for the recipient. It reveals neither key nor link.
    public func endpoint() throws -> RemoteEndpoint { try RemoteEndpoint(.sender, room: invitation.room) }

    public func start(over transport: any RemoteTransport) {
        guard phase == .idle else { return }
        phase = .waiting
        arm(.seconds(max(0, links.expires.timeIntervalSinceNow)))
        let channel = RemoteChannel(role: .sender, room: invitation.room, transport: transport)
        self.channel = channel
        channel.onFailure = { [weak self] in self?.end($0) }
        channel.onReady = { [weak self, weak channel] in
            guard let self, let channel, self.phase == .waiting else { return }
            do {
                channel.expected = [.signer: 64, .declined: 0]
                let hello = RemoteProtocol.hello(.sender, id: self.invitation.id, binding: channel.binding)
                channel.send(.sender, try self.invitation.senderKey.signature(for: hello))
            } catch { self.end(.untrusted) }
        }
        channel.onMessage = { [weak self] kind, bytes in self?.consume(kind, bytes) }
        channel.start()
    }

    private func consume(_ kind: RemoteChannel.Kind, _ bytes: Data) {
        guard let channel else { return }
        switch (phase, kind) {
        case (_, .declined):
            end(.declined)
        case (.waiting, .signer):
            guard Date() < links.expires,
                  RemoteProtocol.validHello(.signer, id: invitation.id, binding: channel.binding, signature: bytes,
                                            key: invitation.signerPublicKey) else { return end(.untrusted) }
            phase = .proving
            arm(limits.proof)
            channel.expected = [.proof: RemoteProof.maxSize, .declined: 0]
            channel.send(.challenge, nonce + commitment)
        case (.proving, .proof):
            channel.expected = [.declined: 0]
            verify(bytes, binding: channel.binding)
        case (.signing, .returned):
            guard bytes.count > 32, bytes.prefix(32) == sourceDigest, let recipient else { return end(.untrusted) }
            let signed = Data(bytes.dropFirst(32))
            resultDigest = Data(SHA256.hash(data: signed))
            channel.expected = [:]
            phase = .checkingReturn
            arm(limits.finish)
            onReturn?(signed, recipient)
        default:
            end(.untrusted)
        }
    }

    private func verify(_ bytes: Data, binding: Data) {
        guard let proof = try? RemoteProof(decoding: bytes),
              let message = try? RemoteProtocol.access(
                id: invitation.id, binding: binding, sender: invitation.senderKey.publicKey.rawRepresentation,
                signer: invitation.signerPublicKey, nonce: nonce, commitment: commitment, leaf: proof.leaf) else {
            return end(.access)
        }
        phase = .checkingAccess
        check = Task { [weak self, checkAccess] in
            let name = try? await checkAccess(message, proof)
            guard let self, !Task.isCancelled, self.phase == .checkingAccess else { return }
            guard let name, !name.isEmpty else { return self.end(.access) }
            // A valid card only opens the sender's review. It never releases the document.
            self.phase = .review(RemotePerson(name: name, certificate: proof.leaf))
            self.arm(self.limits.decision)
        }
    }

    /// The sender confirmed that this holder is the intended recipient.
    public func release() {
        guard case .review(let person) = phase, let channel, let document else { return }
        recipient = person
        released = true
        self.document = nil
        phase = .signing
        // Outlast the recipient's own limit, so a signature made in time can still arrive.
        arm(limits.signing + limits.finish)
        channel.expected = [.returned: NearbyPayload.maxSigned + 32, .declined: 0]
        channel.send(.document, salt + document)
    }

    /// Keep the document here and tell the other side.
    public func refuse() {
        guard case .review = phase, let channel else { return }
        // Leave the review first, so a late tap cannot release the document any more.
        phase = .failed(.cancelled)
        document = nil
        leave(channel)
        report(.cancelled)
    }

    /// Only after the verified result is durably stored.
    public func acknowledgeSave() {
        guard phase == .checkingReturn, let channel else { return }
        phase = .confirming
        channel.send(.saved, resultDigest) { [weak self] in
            guard let self, self.phase == .confirming else { return }
            self.stop()
            self.phase = .saved
        }
    }

    public func cancel() { end(.cancelled) }

    private func arm(_ duration: Duration) {
        alarm?.cancel()
        alarm = Task { [weak self] in
            do { try await Task.sleep(for: duration) } catch { return }
            self?.end(.expired)
        }
    }

    private func end(_ reason: RemoteFailure) {
        switch phase {
        case .saved, .failed: return
        case .confirming:
            // The verified file is stored. Only the receipt for the other side may be lost, and that
            // side often closes the connection as soon as it has it.
            stop()
            phase = .saved
        default:
            stop()
            phase = .failed(reason)
            report(reason)
        }
    }

    private func report(_ reason: RemoteFailure) {
        let handler = onFailure
        onFailure = nil
        handler?(reason)
    }

    /// Tell the other side, but never wait long for a connection that is already gone.
    private func leave(_ channel: RemoteChannel) {
        alarm?.cancel()
        alarm = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.stop()
        }
        channel.send(.declined) { [weak self] in self?.stop() }
    }

    private func stop() {
        alarm?.cancel()
        check?.cancel()
        channel?.stop()
        channel = nil
        document = nil
        onReturn = nil
    }
}
