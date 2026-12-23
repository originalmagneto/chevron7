// SPDX-License-Identifier: EUPL-1.2
import CryptoKit
import Foundation
import Observation

/// The recipient's side. It learns that a request exists, proves the card and waits. Only then can a
/// document arrive, and only the one the card proof was bound to.
@MainActor @Observable
public final class RemoteSigner {
    public enum Phase: Equatable {
        case idle, connecting, identify, waitingForSender, reviewing, delivering, saved, failed(RemoteFailure)
    }

    public private(set) var phase: Phase = .idle
    /// True once a signed copy may have reached the sender. Never sign again to repeat a delivery.
    public private(set) var returned = false
    public var onDocument: ((String, Data) -> Void)?
    /// Called once when the session ends without a receipt. Not after `decline()`.
    public var onFailure: ((RemoteFailure) -> Void)?

    @ObservationIgnored private let ticket: RemoteTicket
    @ObservationIgnored private let limits: RemoteLimits
    @ObservationIgnored private var channel: RemoteChannel?
    @ObservationIgnored private var alarm: Task<Void, Never>?
    @ObservationIgnored private var challenge = Data()
    @ObservationIgnored private var sourceDigest = Data()
    @ObservationIgnored private var resultDigest = Data()

    public init(ticket: RemoteTicket, limits: RemoteLimits = .init()) {
        self.ticket = ticket
        self.limits = limits
    }

    public func endpoint() throws -> RemoteEndpoint { try RemoteEndpoint(.signer, room: ticket.room) }

    public func start(over transport: any RemoteTransport) {
        guard phase == .idle else { return }
        phase = .connecting
        arm(.seconds(max(0, ticket.expires.timeIntervalSinceNow)))
        let channel = RemoteChannel(role: .signer, room: ticket.room, transport: transport)
        self.channel = channel
        channel.expected = [.sender: 64]
        channel.onFailure = { [weak self] in self?.end($0) }
        channel.onMessage = { [weak self] kind, bytes in self?.consume(kind, bytes) }
        channel.start()
    }

    private func consume(_ kind: RemoteChannel.Kind, _ bytes: Data) {
        guard let channel else { return }
        do {
            switch (phase, kind) {
            case (_, .declined):
                end(.declined)
            case (.connecting, .sender):
                // Send nothing about this phone before the other side proves it issued the invitation.
                guard Date() < ticket.expires,
                      RemoteProtocol.validHello(.sender, id: ticket.id, binding: channel.binding, signature: bytes,
                                                key: ticket.senderPublicKey) else { throw RemoteProblem.untrusted }
                channel.expected = [.challenge: 64, .declined: 0]
                let hello = RemoteProtocol.hello(.signer, id: ticket.id, binding: channel.binding)
                channel.send(.signer, try ticket.signerKey.signature(for: hello))
            case (.connecting, .challenge):
                guard bytes.count == 64 else { throw RemoteProblem.untrusted }
                challenge = bytes
                channel.expected = [.declined: 0]
                phase = .identify
                arm(limits.proof)
            case (.waitingForSender, .document):
                guard bytes.count > 32 else { throw RemoteProblem.untrusted }
                let document = Data(bytes.dropFirst(32))
                guard RemoteProtocol.commitment(salt: Data(bytes.prefix(32)), document: document) == challenge.suffix(32)
                else { throw RemoteProblem.untrusted }
                let (name, pdf) = try NearbyPayload.unpack(document)
                sourceDigest = Data(SHA256.hash(data: pdf))
                channel.expected = [.declined: 0]
                phase = .reviewing
                arm(limits.signing)
                onDocument?(name, pdf)
            case (.delivering, .saved):
                guard bytes == resultDigest else { throw RemoteProblem.untrusted }
                stop()
                phase = .saved
            default:
                throw RemoteProblem.untrusted
            }
        } catch { end(.untrusted) }
    }

    /// The exact message for the access certificate read from the card.
    public func accessMessage(leaf: Data) throws -> Data {
        guard phase == .identify, let channel else { throw RemoteProblem.mismatch }
        return try RemoteProtocol.access(
            id: ticket.id, binding: channel.binding, sender: ticket.senderPublicKey,
            signer: ticket.signerKey.publicKey.rawRepresentation, nonce: Data(challenge.prefix(32)),
            commitment: Data(challenge.suffix(32)), leaf: leaf)
    }

    /// Discloses the certificate, including the holder's name, to the authenticated sender. Once.
    public func prove(leaf: Data, signature: Data) throws {
        guard phase == .identify, let channel else { throw RemoteProblem.mismatch }
        let proof = try RemoteProof(leaf: leaf, signature: signature).encoded()
        phase = .waitingForSender
        // The sender's time to decide starts later and the document still has to arrive.
        arm(limits.decision + limits.finish)
        channel.expected = [.document: NearbyPayload.maxOriginal + 288, .declined: 0]
        channel.send(.proof, proof)
    }

    /// Only for a finished signature after the recipient agreed to return it.
    public func returnSigned(_ pdf: Data) {
        guard phase == .reviewing, let channel, (1...NearbyPayload.maxSigned).contains(pdf.count) else { return }
        resultDigest = Data(SHA256.hash(data: pdf))
        returned = true
        phase = .delivering
        arm(limits.signing)
        channel.expected = [.saved: 32]
        channel.send(.returned, sourceDigest + pdf)
    }

    /// Refuse to identify or to sign, and tell the sender.
    public func decline() {
        guard let channel, phase == .identify || phase == .waitingForSender || phase == .reviewing else { return }
        phase = .failed(.cancelled)
        onFailure = nil
        leave(channel)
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
        default:
            stop()
            phase = .failed(reason)
            let handler = onFailure
            onFailure = nil
            handler?(reason)
        }
    }

    /// Tell the other side, but never wait long for a connection that is already gone.
    private func leave(_ channel: RemoteChannel) {
        // Keeps itself alive until then, because the app usually lets go right after a refusal.
        alarm?.cancel()
        alarm = Task {
            try? await Task.sleep(for: .seconds(5))
            stop()
        }
        channel.send(.declined) { [self] in stop() }
    }

    private func stop() {
        alarm?.cancel()
        channel?.stop()
        channel = nil
        challenge = Data()
        onDocument = nil
    }
}
