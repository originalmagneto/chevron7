// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-License-Identifier: EUPL-1.2

import Chevron7Kit
import Darwin
import Foundation
import Security

/// One private, short-lived verifier process per check. Only stdin carries document bytes.
enum NearbyVerification {
    enum Failure: LocalizedError {
        case unavailable, unsupported, rejected, portalReturn, otherPerson, evidence, timeout
        /// Why a page's form or documents cannot go to the iPhone. Nothing was sent.
        case portalRequest, formOffline, formMismatch, formInvalid

        var errorDescription: String? {
            switch self {
            case .unavailable: "Overenie dokumentu pre podpis cez iPhone nie je v tejto verzii dostupné."
            case .unsupported: "Toto PDF sa nedá bezpečne pripraviť na podpis cez iPhone. Použite kartu alebo inú mobilnú aplikáciu."
            case .rejected: "Nepodarilo sa overiť zhodu dokumentu, podpis alebo časovú pečiatku. Podpis neopakujte."
            case .portalReturn: "Podpis z iPhonu sa nepodarilo overiť, stránka ho nedostala. Podpis neopakujte."
            case .portalRequest: "Túto požiadavku iPhone podpísať nevie, dokument nebol odoslaný. Použite podpis kartou."
            case .formOffline: "Úradná podoba formulára sa nedá stiahnuť, dokument nebol odoslaný. Skontrolujte internet a skúste to znova."
            case .formMismatch: "Formulár zo stránky nesedí s jeho úradnou podobou, iPhone ho nepodpíše. Dokument nebol odoslaný. Použite podpis kartou."
            case .formInvalid: "Formulár nie je vyplnený podľa svojho vzoru, iPhone ho nepodpíše. Dokument nebol odoslaný. Skontrolujte ho na stránke."
            case .otherPerson: "PDF podpísal niekto iný než držiteľ overeného preukazu. Súbor sme neuložili."
            case .evidence: "Časovú pečiatku sa nepodarilo skontrolovať, súbor sme neuložili. Podpísaný súbor je v iPhone, uložte ho tam. Podpis neopakujte."
            case .timeout: "Overenie dokumentu nebolo dokončené včas. Ak už bol dokument podpísaný, podpis neopakujte."
            }
        }
    }

    /// Why the iPhone would refuse a container. The raw values are the exit statuses of the verifier.
    enum Refusal: Int32, Error {
        case other = 10, mismatch, hidden
        /// Not an answer of the verifier: it did not finish.
        case unchecked = -1

        var text: String {
            switch self {
            case .other: "Cez iPhone sa podpísať nedá: tento súbor iPhone podpísať nevie. Súbor podpíšte kartou v čítačke."
            case .mismatch: "Cez iPhone sa podpísať nedá: podpis v súbore nesedí s dokumentmi."
            case .unchecked: "Cez iPhone sa teraz podpísať nedá: súbor sa nepodarilo skontrolovať. Otvorte ho znova."
            case .hidden: "Cez iPhone sa podpísať nedá: obsahuje súbor, ktorý iPhone nevie zobraziť. Súbor podpíšte kartou v čítačke."
            }
        }
    }

    static let maximumSourceBytes = 32 * 1024 * 1024

    static var bundledHelper: URL { helper(in: Bundle.main.bundleURL) }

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

    /// The iPhone's own rules for .asice and .sce, offline. Nil when it can sign the container.
    static func refusal(of container: Data, executable: URL) async -> Refusal? {
        guard (1...maximumSourceBytes).contains(container.count) else { return .other }
        do {
            try await run(["--container-check"], [container], failure: .unsupported, executable: executable, timeout: .seconds(30))
            return nil
        } catch { return error as? Refusal ?? .unchecked }
    }

    /// `list` is the Sectigo revocation list. A signed PDF with a BOSA time stamp needs none.
    static func check(original: Data, signed: Data? = nil, list: Data = Data(), container: Bool = false, executable: URL,
                      timeout: Duration = .seconds(30)) async throws {
        try checkSizes(original, signed)
        try await run(signed == nil ? ["--preflight"] : container ? ["--container"] : [], [framed(original)] + (signed.map { [framed(list), $0] } ?? []),
                      failure: signed == nil ? .unsupported : .rejected, executable: executable, timeout: timeout)
    }

    /// Everything `check` requires and the same holder name in the access and signing certificates.
    static func check(original: Data, signed: Data, access: Data, list: Data = Data(), executable: URL,
                      timeout: Duration = .seconds(30)) async throws {
        try checkSizes(original, signed)
        try await run(["--remote"], [framed(original), framed(access), framed(list), signed],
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

    /// Whether the iPhone would show a page's PDF. Asked before the document leaves.
    static func checkPortal(_ document: Data, executable: URL, timeout: Duration = .seconds(30)) async throws {
        try checkSizes(document, nil)
        try await run(["--portal-check"], [document], failure: .unsupported, executable: executable, timeout: timeout)
    }

    /// A page's PDF comes back in a new container with one eID signature and no time stamp, as the page asked.
    /// `name` is the name the iPhone got.
    static func checkPortalReturn(_ document: Data, named name: String, signed: Data, executable: URL,
                                  timeout: Duration = .seconds(30)) async throws {
        try checkSizes(document, signed)
        try await run(["--portal"], [framed(Data(name.utf8)), framed(document), signed],
                      failure: .portalReturn, executable: executable, timeout: timeout)
    }

    /// Prepares a page's form or several documents as the iPhone will. Returns the finished form, or nothing for documents.
    /// The helper may download blank schemas of the form from the state's servers, never sends what is in it.
    static func preparePortal(request: Data, host: String, executable: URL, timeout: Duration = .seconds(90)) async throws -> Data {
        try checkSizes(request, nil)
        let form = try await run(["--portal-prepare"], [framed(Data(host.utf8)), request], failure: .portalRequest,
                                 executable: executable, timeout: timeout, readsOutput: true)
        guard form.count <= maximumSourceBytes else { throw Failure.portalRequest }
        return form
    }

    /// The same documents in a new container with one eID signature and no time stamp. `form` comes from `preparePortal`.
    static func checkPortalReturn(request: Data, host: String, form: Data, signed: Data, executable: URL,
                                  timeout: Duration = .seconds(30)) async throws {
        guard (1...34 * 1024 * 1024).contains(signed.count) else { throw Failure.portalReturn }
        try await run(["--portal-request"], [framed(Data(host.utf8)), framed(request), framed(form), signed],
                      failure: .portalReturn, executable: executable, timeout: timeout)
    }

    typealias EvidenceSource = @Sendable () async throws -> Data

    /// The Sectigo revocation list, or nil when it cannot be loaded or used. Without it this Mac reads only BOSA.
    static func timeEvidence(executable: URL, load: EvidenceSource) async throws -> Data? {
        do {
            let list = try await load()
            try await run(["--time-evidence"], [list], failure: .evidence, executable: executable, timeout: .seconds(10))
            return list
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    /// The final check. A list that no longer applies gets one fresh replacement, because the document is already signed.
    static func checkReturn(original: Data, signed: Data, access: Data? = nil, list: Data?, container: Bool = false, executable: URL,
                            load: EvidenceSource) async throws {
        func check(_ list: Data) async throws {
            if let access {
                try await self.check(original: original, signed: signed, access: access, list: list, executable: executable)
            } else { try await self.check(original: original, signed: signed, list: list, container: container, executable: executable) }
        }
        do { try await check(list ?? Data()) } catch Failure.evidence {
            guard let fresh = try? await load() else { throw Failure.evidence }
            try await check(fresh)
        }
    }

    /// Sectigo serves its lists over HTTP only. The verifier checks their signature, so this only limits the answer.
    static let revocationList: EvidenceSource = {
        let limit = 16 * 1024, config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForResource = 10
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "http://crl.sectigo.com/SectigoQualifiedTimeStampingCAR35.crl")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData)
        let (bytes, answer) = try await session.bytes(for: request)
        guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var list = Data()
        for try await byte in bytes {
            guard list.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            list.append(byte)
        }
        return list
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

    @discardableResult
    private static func run(_ arguments: [String], _ input: [Data], failure: Failure, executable: URL,
                            timeout: Duration, readsOutput: Bool = false) async throws -> Data {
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
        let output = readsOutput ? Pipe() : nil
        process.standardOutput = output ?? FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.unavailable }
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            try? writer.close()
        }

        // Read while the helper writes. Its end, also a forced one, ends the reading.
        let reading = output.map { pipe in Task.detached { try pipe.fileHandleForReading.readToEnd() ?? Data() } }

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
        if process.terminationStatus == 4, arguments != ["--preflight"], arguments != ["--access"] { throw Failure.evidence }
        if arguments == ["--container-check"], let refusal = Refusal(rawValue: process.terminationStatus) { throw refusal }
        if arguments == ["--portal-prepare"] {
            switch process.terminationStatus {
            case 20: throw Failure.formOffline
            case 21: throw Failure.formMismatch
            case 22: throw Failure.formInvalid
            default: break
            }
        }
        guard process.terminationStatus == 0 else { throw failure }
        do { return try await reading?.value ?? Data() } catch { throw failure }
    }

    private static func checkDeadline(_ until: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ContinuousClock.now < until else { throw Failure.timeout }
    }
}
