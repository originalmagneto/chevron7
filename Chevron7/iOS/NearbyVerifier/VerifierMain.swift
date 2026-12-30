import Darwin
import Foundation

/// A one-operation process. No document paths, diagnostics or signer data
/// cross the process boundary. Frame contents cannot select the operation.
@main
enum VerifierMain {
    private enum Mode: String {
        /// original
        case preflight = "--preflight"
        /// Sectigo revocation list. Success means that a final check can use it now.
        case timeEvidence = "--time-evidence"
        /// original, revocation list or an empty frame, signed. Exit 4 means a Sectigo time stamp without a usable list.
        case nearby = ""
        /// original, access certificate, revocation list or an empty frame, signed. Exit 3 means a valid
        /// signature of another person, exit 4 as above.
        case remote = "--remote"
        /// container. Exit 10 and above names the reason why the iPhone would refuse it, see Restriction.
        case containerCheck = "--container-check"
        /// container, revocation list or an empty frame, signed container. Exit 4 as above.
        case container = "--container"
        /// PDF from a page. Success means that the iPhone shows it.
        case portalCheck = "--portal-check"
        /// file name, PDF from a page, signed container without a time stamp.
        case portal = "--portal"
        /// issuer, message, signature, access certificate. The issuer must match the built-in pin.
        case access = "--access"
    }

    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            guard arguments.count < 2, arguments.first != "", let mode = Mode(rawValue: arguments.first ?? "") else { exit(1) }
            switch mode {
            case .preflight:
                let original = try frame(NearbyVerification.maxOriginal)
                guard try FileHandle.standardInput.read(upToCount: 1) == nil else { exit(1) }
                try NearbyVerification.preflight(original)
            case .timeEvidence:
                try SectigoTimestamp.use(rest(SectigoTimestamp.maxReply))
            case .nearby:
                let original = try frame(NearbyVerification.maxOriginal), list = try frame(SectigoTimestamp.maxReply, mayBeEmpty: true)
                try await NearbyVerification.verify(original: original, signed: rest(NearbyVerification.maxSigned), list: list)
            case .remote:
                let original = try frame(NearbyVerification.maxOriginal), access = try frame(65_535)
                let list = try frame(SectigoTimestamp.maxReply, mayBeEmpty: true)
                try await NearbyVerification.verify(original: original, signed: rest(NearbyVerification.maxSigned), access: access, list: list)
            case .containerCheck:
                if let found = try NearbyVerification.restriction(rest(NearbyVerification.maxOriginal)) { exit(found.reason.rawValue) }
            case .container:
                let original = try frame(NearbyVerification.maxOriginal), list = try frame(SectigoTimestamp.maxReply, mayBeEmpty: true)
                _ = try await NearbyVerification.verify(container: original, signed: rest(NearbyVerification.maxSigned), list: list)
            case .portalCheck:
                try NearbyVerification.portalPreflight(rest(NearbyVerification.maxOriginal))
            case .portal:
                guard let name = String(data: try frame(255), encoding: .utf8) else { exit(1) }
                let original = try frame(NearbyVerification.maxOriginal)
                try NearbyVerification.verify(portal: original, named: name, signed: rest(NearbyVerification.maxSigned))
            case .access:
                let issuer = try frame(65_535), message = try frame(4_096), signature = try frame(512)
                try PCAVerifier.verify(signature: signature, message: message, leaf: rest(65_535), issuer: issuer)
            }
        } catch NearbyVerification.Failure.otherPerson { exit(3)
        } catch NearbyVerification.Failure.evidence { exit(4)
        } catch { exit(1) }
    }

    /// A big-endian UInt32 length and that many bytes.
    private static func frame(_ limit: Int, mayBeEmpty: Bool = false) throws -> Data {
        let count = try readExactly(4).reduce(0) { ($0 << 8) | Int($1) }
        guard ((mayBeEmpty ? 0 : 1)...limit).contains(count) else { throw NearbyVerification.Failure.input }
        return try readExactly(count)
    }

    /// Everything up to the end of input.
    private static func rest(_ limit: Int) throws -> Data {
        var result = Data()
        while let piece = try FileHandle.standardInput.read(upToCount: 64 * 1024), !piece.isEmpty {
            guard piece.count <= limit - result.count else { throw NearbyVerification.Failure.input }
            result.append(piece)
        }
        return result
    }

    private static func readExactly(_ count: Int) throws -> Data {
        var result = Data(capacity: count)
        while result.count < count {
            guard let part = try FileHandle.standardInput.read(upToCount: min(64 * 1024, count - result.count)),
                  !part.isEmpty else { throw NearbyVerification.Failure.input }
            result.append(part)
        }
        return result
    }
}
