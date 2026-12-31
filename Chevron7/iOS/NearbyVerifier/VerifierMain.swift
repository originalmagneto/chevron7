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
        /// host, a page's whole request with a form or several documents. Writes the finished container of the form, or
        /// nothing. Exit 20 and above says why the iPhone would refuse it, see `prepared`. The only mode that uses the network.
        case portalPrepare = "--portal-prepare"
        /// host, the same request, what `--portal-prepare` wrote, signed container without a time stamp.
        case portalRequest = "--portal-request"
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
            case .portalPrepare:
                let host = try frame(255)
                try FileHandle.standardOutput.write(contentsOf: await prepared(rest(NearbyVerification.maxOriginal), host: host))
            case .portalRequest:
                let host = try frame(255), request = try frame(NearbyVerification.maxOriginal)
                let form = try frame(NearbyVerification.maxOriginal, mayBeEmpty: true)
                let document = try PortalDocument(request: request, form: form.isEmpty ? nil : form, host: String(decoding: host, as: UTF8.self))
                try NearbyVerification.verify(portal: document.containerFiles, signed: rest(NearbyVerification.maxSigned))
            case .access:
                let issuer = try frame(65_535), message = try frame(4_096), signature = try frame(512)
                try PCAVerifier.verify(signature: signature, message: message, leaf: rest(65_535), issuer: issuer)
            }
        } catch NearbyVerification.Failure.otherPerson { exit(3)
        } catch NearbyVerification.Failure.evidence { exit(4)
        } catch FormSources.Failure.unavailable { exit(20)
        } catch FormSources.Failure.mismatch { exit(21)
        } catch FormSchema.Failure.form { exit(22)
        } catch { exit(1) }
    }

    /// What the iPhone will put into its container, made here by the same code before the request leaves. Blank schemas
    /// and stylesheets may come from the state's servers, as on the iPhone. How a form looks is not tried.
    private static func prepared(_ request: Data, host: Data) async throws -> Data {
        let sources = FormSources(load: FormDownload.load)
        func checked(_ payload: FormRequest.Payload) async throws -> Data {
            let ready = try await sources.prepare(payload)
            try FormSchema.check(form: ready.container.form, schema: ready.schema)
            return ready.container.data
        }
        let form = PortalDocument.isForm(request) ? try await checked(FormRequest(request: request).payload) : nil
        let document = try PortalDocument(request: request, form: form, host: String(decoding: host, as: UTF8.self))
        for file in document.files where !document.isForm {
            if file.type == "application/pdf" { try NearbyVerification.portalPreflight(file.content) }
            if file.type.contains("xmldatacontainer") { _ = try await checked(.finished(file.content, schema: nil, stylesheet: nil)) }
        }
        return form ?? Data()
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

private extension PortalDocument {
    /// As `newFiles` in the app, which signs exactly these.
    var containerFiles: [ContainerSignature.NewFile] {
        let claims = dsigner.map { ContainerSignature.DSigner(description: $0.description, identifier: $0.identifier) }
        return files.map { .init(name: $0.name, type: $0.type, data: $0.content, dsigner: claims) }
    }
}
