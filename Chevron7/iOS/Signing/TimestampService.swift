import Foundation

/// The two services whose time stamps Chevron7 checks. A Mac 1.42.0 and an iPad with build 56 know
/// only BOSA, so a PDF that returns to them still gets that one.
enum TimestampService {
    case sectigo, bosa

    enum Failure: Error { case unknown }

    /// Only a hint from the policy in the token. `verify` decides.
    init?(token: Data) {
        switch try? Self.policy(token) {
        case SectigoTimestamp.policy: self = .sectigo
        case PeerTimestamp.policy: self = .bosa
        default: return nil
        }
    }

    private static func policy(_ token: Data) throws -> Data {
        var content = DER(try DER.single(0x30, token))
        _ = try content.take(6)
        var body = DER(try DER.single(0x30, DER.single(0xa0, content.bytes)))
        for tag: UInt8 in [2, 0x31] { _ = try body.take(tag) }
        var inner = DER(try body.take(0x30))
        _ = try inner.take(6)
        var info = DER(try DER.single(0x30, DER.single(4, DER.single(0xa0, inner.bytes))))
        _ = try info.take(2)
        return try info.take(6)
    }

    /// Loads the public revocation lists that `verify` needs.
    func prepare() async throws {
        switch self {
        case .sectigo: try await SectigoTimestamp.prepare()
        case .bosa: try await LocalTimestampTrust.prepare()
        }
    }

    /// For a device that may not have asked for the stamp itself.
    static func verify(_ token: Data, imprint: Data, now: Date = Date()) throws -> Date {
        switch TimestampService(token: token) {
        case .sectigo:
            guard let evidence = SectigoTimestamp.current(at: now) else { throw SectigoTimestamp.Failure.evidence }
            return try SectigoTimestamp.verify(token, imprint: imprint, now: now, evidence: evidence)
        case .bosa: return try PeerTimestamp.verify(token, imprint: imprint, now: now)
        case nil: throw Failure.unknown
        }
    }

    /// Only an update of the app helps then.
    static func isOutdated(_ error: Error) -> Bool {
        error as? SectigoTimestamp.Failure == .expiredLists || error as? LocalTimestampTrust.Failure == .expiredLists
    }
}
