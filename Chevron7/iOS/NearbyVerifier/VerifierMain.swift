import Darwin
import Foundation

/// A one-operation process. No document paths, diagnostics or signer data
/// cross the process boundary. Frame contents cannot select the operation.
@main
enum VerifierMain {
    private enum Mode: String {
        /// original
        case preflight = "--preflight"
        /// original, signed
        case nearby = ""
        /// original, access certificate, signed. Exit 3 means a valid signature of another person.
        case remote = "--remote"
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
            case .nearby:
                let original = try frame(NearbyVerification.maxOriginal)
                try await NearbyVerification.verify(original: original, signed: rest(NearbyVerification.maxSigned))
            case .remote:
                let original = try frame(NearbyVerification.maxOriginal), access = try frame(65_535)
                try await NearbyVerification.verify(original: original, signed: rest(NearbyVerification.maxSigned), access: access)
            case .access:
                let issuer = try frame(65_535), message = try frame(4_096), signature = try frame(512)
                try PCAVerifier.verify(signature: signature, message: message, leaf: rest(65_535), issuer: issuer)
            }
        } catch NearbyVerification.Failure.otherPerson { exit(3) } catch { exit(1) }
    }

    /// A big-endian UInt32 length and that many bytes.
    private static func frame(_ limit: Int) throws -> Data {
        let count = try readExactly(4).reduce(0) { ($0 << 8) | Int($1) }
        guard (1...limit).contains(count) else { throw NearbyVerification.Failure.input }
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
