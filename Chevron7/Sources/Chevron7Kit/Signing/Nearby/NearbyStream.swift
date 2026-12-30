// SPDX-License-Identifier: EUPL-1.2
// Based on the local TLS transport from Experiments/PCAProbe.
import Foundation
import Network
import Security

/// One local encrypted stream. Authenticate the peers separately with the channel-bound code.
@MainActor
final class NearbyStream {
    private static let maxFrame = NearbyPayload.maxSigned + 33
    // RFC 5705 §4 reserves EXPERIMENTAL for private-use exporter labels.
    private static let exporterLabel = "EXPERIMENTAL-Chevron7-Nearby-PDF-v1"
    private static let suite = UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256)
    private enum ConfigurationError: Error { case invalidKey, unsupportedSuite }
    private enum Phase { case idle, connecting, ready, stopped }

    var onReady: (() -> Void)?
    var onPacket: ((Kind, Data) -> Void)?
    enum Kind: UInt8 { case commit = 1, phone, reveal, accept, ready, document, signed, saved, portal, declined, request }
    var receiveLimit = 33
    var onFailure: ((String) -> Void)?
    private(set) var channel = Data()

    private let connection: NWConnection
    private var phase = Phase.idle
    private var payloadLength: Int?
    private var buffer = Data()

    /// The public rendezvous PSK alone does not establish peer identity.
    static func parameters(secret: Data) throws -> NWParameters {
        guard secret.count == 32, secret.contains(where: { $0 != 0 }) else {
            throw ConfigurationError.invalidKey
        }
        guard let cipher = tls_ciphersuite_t(rawValue: suite) else {
            throw ConfigurationError.unsupportedSuite
        }
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_tls_renegotiation_enabled(options, false)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_tls_false_start_enabled(options, false)
        sec_protocol_options_append_tls_ciphersuite(options, cipher)
        let key = secret.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("chevron7-nearby-pdf-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        #if targetEnvironment(simulator)
        // The simulator shares its host's network. Keep synthetic UI tests on this host.
        params.requiredInterfaceType = .loopback
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        #else
        params.includePeerToPeer = true
        params.acceptLocalOnly = true
        #endif
        params.prohibitedInterfaceTypes = [.cellular]
        params.preferNoProxies = true
        return params
    }

    init(_ connection: NWConnection) {
        self.connection = connection
    }

    func start() {
        guard phase == .idle else { return }
        phase = .connecting
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.stateChanged(state) }
        }
        // All Network callbacks run on this queue, including send and receive completions.
        connection.start(queue: .main)
    }

    func send(_ kind: Kind, _ bytes: Data = Data(), completion: (() -> Void)? = nil) {
        guard phase == .ready else { return fail("Spojenie nie je pripravené.") }
        guard bytes.count < Self.maxFrame else {
            return fail("Správu sa nepodarilo pripraviť.")
        }
        var frame = withUnsafeBytes(of: UInt32(bytes.count + 1).bigEndian) { Data($0) }
        frame.append(kind.rawValue)
        frame.append(bytes)
        let sent: @MainActor @Sendable () -> Void = { completion?() }
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, self.phase == .ready else { return }
                guard error == nil else { return self.fail("Správu sa nepodarilo odoslať.") }
                sent()
            }
        })
    }

    func stop() {
        guard phase != .stopped else { return }
        phase = .stopped
        connection.stateUpdateHandler = nil
        connection.cancel()
        channel = Data()
        buffer = Data()
        payloadLength = nil
        onPacket = nil
        onReady = nil
        onFailure = nil
    }

    private func stateChanged(_ state: NWConnection.State) {
        guard phase != .stopped else { return }
        switch state {
        case .setup, .preparing: break
        case .ready:
            guard phase == .connecting,
                  let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
                  sec_protocol_metadata_get_negotiated_tls_protocol_version(tls.securityProtocolMetadata) == .TLSv12,
                  sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata).rawValue == Self.suite,
                  let exported = sec_protocol_metadata_create_secret(tls.securityProtocolMetadata,
                      Self.exporterLabel.utf8.count, Self.exporterLabel, 32)
            else { return fail("Zabezpečenie spojenia sa nepodarilo overiť.") }
            let binding = Data(exported as DispatchData)
            guard binding.count == 32, binding.contains(where: { $0 != 0 }) else {
                return fail("Spojenie nemá platný overovací údaj.")
            }
            channel = binding
            phase = .ready
            onReady?()
            receive()
        case .failed, .waiting, .cancelled: fail("Zabezpečené spojenie nie je dostupné.")
        @unknown default: fail("Neznámy stav spojenia.")
        }
    }

    private func receive() {
        guard phase == .ready else { return }
        // Read only the outstanding bytes of the header or body, even if TCP coalesces frames.
        let remaining = (payloadLength ?? 4) - buffer.count
        connection.receive(minimumIncompleteLength: 1, maximumLength: min(remaining, 256 * 1024)) {
            [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, self.phase == .ready else { return }
                guard error == nil, let data, !data.isEmpty, data.count <= remaining else {
                    return self.fail("Spojenie sa prerušilo.")
                }
                self.buffer.append(data)
                if data.count == remaining { self.consumeBuffer() }
                if complete { self.fail("Druhé zariadenie ukončilo spojenie.") }
                else { self.receive() }
            }
        }
    }

    private func consumeBuffer() {
        let bytes = buffer
        buffer = Data()
        if payloadLength == nil {
            let count = bytes.reduce(0) { ($0 << 8) | Int($1) }
            guard (1...min(Self.maxFrame, receiveLimit)).contains(count) else { return fail("Neplatná dĺžka správy.") }
            payloadLength = count
        } else {
            payloadLength = nil
            guard let first = bytes.first, let kind = Kind(rawValue: first) else { return fail("Neplatná správa.") }
            onPacket?(kind, Data(bytes.dropFirst()))
        }
    }

    private func fail(_ message: String) {
        guard phase != .stopped else { return }
        let report = onFailure
        stop()
        report?(message)
    }
}
