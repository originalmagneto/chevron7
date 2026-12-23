// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Darwin
import Foundation
import Security

/// One private, short-lived verifier process per check. Only stdin carries PDF bytes.
enum NearbyVerification {
    enum Failure: LocalizedError {
        case unavailable, unsupported, rejected, otherPerson, timeout

        var errorDescription: String? {
            switch self {
            case .unavailable: "Overenie PDF pre podpis cez iPhone nie je v tejto verzii dostupné."
            case .unsupported: "Toto PDF sa nedá bezpečne pripraviť na podpis cez iPhone. Použite kartu alebo inú mobilnú aplikáciu."
            case .rejected: "Nepodarilo sa overiť zhodu PDF, podpis alebo časovú pečiatku. Podpis neopakujte."
            case .otherPerson: "PDF podpísal niekto iný než držiteľ overeného preukazu. Súbor sme neuložili."
            case .timeout: "Overenie PDF nebolo dokončené včas. Ak už bol dokument podpísaný, podpis neopakujte."
            }
        }
    }

    static let maximumSourceBytes = 32 * 1024 * 1024

    private static var bundledHelper: URL { helper(in: Bundle.main.bundleURL) }

    static func helper(in app: URL) -> URL {
        app.appendingPathComponent("Contents/Helpers/chevron7-nearby-verifier")
    }

    static var isAvailable: Bool { canExecute(bundledHelper) }

    static func canExecute(_ url: URL) -> Bool {
        guard url.isFileURL,
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              info.isRegularFile == true, info.isSymbolicLink == false else { return false }
        return FileManager.default.isExecutableFile(atPath: url.path)
    }

    static func check(original: Data, signed: Data? = nil) async throws {
        try await check(original: original, signed: signed, executable: bundledHelper)
    }

    static func check(original: Data, signed: Data? = nil, executable: URL,
                      timeout: Duration = .seconds(30)) async throws {
        try checkSizes(original, signed)
        try await run(signed == nil ? ["--preflight"] : [], [framed(original), signed ?? Data()],
                      failure: signed == nil ? .unsupported : .rejected, executable: executable, timeout: timeout)
    }

    /// Everything `check` requires and the same holder name in the access and signing certificates.
    static func check(original: Data, signed: Data, access: Data, executable: URL,
                      timeout: Duration = .seconds(30)) async throws {
        try checkSizes(original, signed)
        try await run(["--remote"], [framed(original), framed(access), signed],
                      failure: .rejected, executable: executable, timeout: timeout)
    }

    /// Returns the name from the access certificate once its card signature and issuer are verified.
    /// This does not check revocation and cannot tell namesakes apart.
    static func holder(message: Data, proof: RemoteProof, issuer: Data, executable: URL,
                       timeout: Duration = .seconds(30)) async throws -> String {
        try await run(["--access"], [framed(issuer), framed(message), framed(proof.signature), proof.leaf],
                      failure: .rejected, executable: executable, timeout: timeout)
        var name: CFString?
        guard let certificate = SecCertificateCreateWithData(nil, proof.leaf as CFData),
              SecCertificateCopyCommonName(certificate, &name) == errSecSuccess,
              let text = (name as String?)?.trimmingCharacters(in: .whitespacesAndNewlines),
              (1...160).contains(text.count), !text.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
              }) else { throw Failure.rejected }
        return text
    }

    private static func checkSizes(_ original: Data, _ signed: Data?) throws {
        guard (1...maximumSourceBytes).contains(original.count) else { throw Failure.unsupported }
        if let signed {
            guard signed.count > original.count, signed.count <= 34 * 1024 * 1024 else { throw Failure.rejected }
        }
    }

    private static func framed(_ bytes: Data) -> Data {
        withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) } + bytes
    }

    private static func run(_ arguments: [String], _ input: [Data], failure: Failure, executable: URL,
                            timeout: Duration) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        try checkDeadline(deadline)
        guard canExecute(executable) else { throw Failure.unavailable }

        let process = Process()
        let pipe = Pipe()
        let writer = pipe.fileHandleForWriting
        let fd = writer.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        // A rejecting or crashing helper may close stdin partway through a frame.
        // Do not change SIGPIPE handling for unrelated work in the app.
        guard flags >= 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
              fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw Failure.unavailable }
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.unavailable }
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? writer.close()
        }

        for data in input {
            var offset = 0
            while offset < data.count {
                try checkDeadline(deadline)
                let (count, error) = data.withUnsafeBytes { bytes -> (Int, Int32) in
                    guard let base = bytes.baseAddress else { return (0, 0) }
                    let written = Darwin.write(fd, base + offset, min(128 * 1024, bytes.count - offset))
                    return (written, written < 0 ? errno : 0)
                }
                if count > 0 {
                    offset += count
                } else if error == EAGAIN {
                    try await Task.sleep(for: .milliseconds(1))
                } else if error != EINTR {
                    throw failure
                }
            }
        }
        do { try writer.close() } catch { throw failure }
        while process.isRunning {
            try checkDeadline(deadline)
            try await Task.sleep(for: .milliseconds(20))
        }
        try checkDeadline(deadline)
        guard process.terminationReason == .exit else { throw failure }
        if process.terminationStatus == 3, arguments == ["--remote"] { throw Failure.otherPerson }
        guard process.terminationStatus == 0 else { throw failure }
    }

    private static func checkDeadline(_ until: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < until else { throw Failure.timeout }
    }
}
