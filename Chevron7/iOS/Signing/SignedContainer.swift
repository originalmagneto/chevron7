import CryptoKit
import Foundation
import Security

/// Local, read-only view of an ASiC-E container. It says whether each signature matches the files
/// it names. It never decides trust, revocation or qualification, and never changes the container.
struct SignedContainer: Sendable {
    enum Failure: LocalizedError {
        case invalid, notContainer, unsupported, tooLarge

        var errorDescription: String? {
            switch self {
            case .invalid: "Súbor .asice je poškodený alebo má nejednoznačnú štruktúru."
            case .notContainer: "Tento súbor nie je kontajner ASiC-E."
            case .unsupported: "Tento druh podpísaného súboru iPhone nevie otvoriť. Skúste ho v Chevron7 na Macu."
            case .tooLarge: "Súbor .asice je príliš veľký alebo má priveľa dokumentov."
            }
        }
    }

    enum Coverage: Sendable { case signed(Int), unknown, unsigned }
    struct File: Sendable, Identifiable {
        let name: String
        let data: Data
        let coverage: Coverage
        var id: String { name }
        /// A name from a container is never used as a path.
        var title: String { name.split(separator: "/").last.map(String.init) ?? name }
    }
    struct Signature: Sendable {
        let entry: SignatureInspection.Entry
        /// Files whose digest in the signature agrees. Meaningful only with an intact signature.
        let files: Set<String>
    }

    let files: [File]
    let signatures: [Signature]
    var count: Int { signatures.filter { !$0.entry.documentStamp }.count }

    static let extensions = ["asice", "sce"]
    static func recognizes(_ name: String) -> Bool {
        extensions.contains((name as NSString).pathExtension.lowercased())
    }

    init(_ data: Data) throws {
        let archive: ZipArchive
        do { archive = try ZipArchive(data) } catch ZipArchive.Failure.tooLarge { throw Failure.tooLarge }
        catch ZipArchive.Failure.unsupported { throw Failure.unsupported } catch { throw Failure.invalid }
        var entries: [String: Data] = [:]
        for entry in archive.entries { entries[entry.name] = entry.data }
        if let type = entries["mimetype"] {
            guard String(decoding: type, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                == "application/vnd.etsi.asic-e+zip" else { throw Failure.notContainer }
        }
        let content = archive.entries.filter { $0.name != "mimetype" && !Self.isMeta($0.name) }
        guard !content.isEmpty else { throw Failure.notContainer }

        let named = Set(content.map(\.name))
        var found: [Signature] = []
        let manifests = archive.entries.filter { Self.isMeta($0.name) && $0.name.lowercased().hasSuffix(".xml")
            && $0.name.lowercased().contains("manifest") && $0.name.lowercased() != "meta-inf/manifest.xml" }
        for entry in archive.entries where Self.isMeta(entry.name) {
            let name = entry.name.lowercased()
            if name.hasSuffix(".xml"), name.contains("signature") {
                found += XAdESReader.read(entry.data, entries: entries, files: named)
            } else if name.hasSuffix(".p7s") || name.hasSuffix(".tst") {
                found.append(Self.detached(entry, manifests: manifests, entries: entries, files: named))
            }
            guard found.count <= 32 else { throw Failure.tooLarge }
        }
        signatures = found
        let doubtful = found.contains { $0.entry.integrity == .unknown }
        files = content.map { entry in
            let covering = found.filter {
                $0.entry.integrity == .intact && !$0.entry.documentStamp && $0.files.contains(entry.name)
            }.count
            return File(name: entry.name, data: entry.data,
                        coverage: covering > 0 ? .signed(covering) : doubtful ? .unknown : .unsigned)
        }
    }

    private static func isMeta(_ name: String) -> Bool { name.lowercased().hasPrefix("meta-inf/") }

    /// A CMS signature or time stamp covers its manifest, and the manifest names the files.
    private static func detached(_ signature: ZipArchive.Entry, manifests: [ZipArchive.Entry],
                                 entries: [String: Data], files: Set<String>) -> Signature {
        let stamp = signature.name.lowercased().hasSuffix(".tst")
        let asic = "http://uri.etsi.org/02918/v1.2.1#"
        var owners: [(Data, [Bool?], Set<String>)] = []
        for manifest in manifests {
            guard let xml = try? SignedXML(manifest.data), SignedXML.matches(xml.root, "ASiCManifest", asic),
                  let owner = SignedXML.child(xml.root, "SigReference", asic).flatMap({ SignedXML.attribute($0, "URI") }),
                  resolve(owner, in: entries) == signature.name else { continue }
            var results: [Bool?] = [], covered = Set<String>()
            for reference in SignedXML.children(xml.root, "DataObjectReference", asic) {
                guard let uri = SignedXML.attribute(reference, "URI"), let name = resolve(uri, in: entries),
                      let bytes = entries[name] else { results.append(nil); continue }
                let equal = XAdESReader.digest(reference, of: bytes)
                results.append(equal)
                if equal == true, files.contains(name) { covered.insert(name) }
            }
            owners.append((manifest.data, results, covered))
        }
        guard owners.count == 1, let (manifest, results, covered) = owners.first else {
            var entry = SignatureInspection.detached(signature.data, over: Data(), stamp: stamp)
            entry.integrity = .unknown
            return Signature(entry: entry, files: [])
        }
        var entry = SignatureInspection.detached(signature.data, over: manifest, stamp: stamp)
        entry.integrity = XAdESReader.combined(results, signature: entry.integrity)
        return Signature(entry: entry, files: covered)
    }

    /// The stored name first, then its percent-decoded form.
    static func resolve(_ uri: String, in entries: [String: Data]) -> String? {
        if entries[uri] != nil { return uri }
        guard let decoded = uri.removingPercentEncoding, entries[decoded] != nil else { return nil }
        return decoded
    }
}

/// Reads the XAdES profiles used in Slovakia. Anything outside them stays unknown, never intact.
private enum XAdESReader {
    private static let ds = "http://www.w3.org/2000/09/xmldsig#"
    private static let xades = "http://uri.etsi.org/01903/v1.3.2#"
    private static let more = "http://www.w3.org/2001/04/xmldsig-more#"
    private static let encryption = "http://www.w3.org/2001/04/xmlenc#"

    static func read(_ data: Data, entries: [String: Data], files: Set<String>) -> [SignedContainer.Signature] {
        let unread = SignedContainer.Signature(entry: .init(documentStamp: false, format: "XAdES"), files: [])
        guard let xml = try? SignedXML(data) else { return [unread] }
        let found = SignedXML.matches(xml.root, "Signature", ds) ? [xml.root] : SignedXML.children(xml.root, "Signature", ds)
        guard !found.isEmpty, found.count <= 32 else { return [unread] }
        return found.map { signature(xml, $0, entries: entries, files: files) }
    }

    /// One failed check is a mismatch. A check that could not be made leaves the whole unknown.
    static func combined(_ results: [Bool?], signature: SignatureInspection.Integrity) -> SignatureInspection.Integrity {
        if signature == .mismatch || results.contains(false) { return .mismatch }
        return signature == .intact && !results.isEmpty && !results.contains(nil) ? .intact : .unknown
    }

    static func digest(_ node: SignedXML.Node, of bytes: Data) -> Bool? {
        guard let method = SignedXML.child(node, "DigestMethod", ds).flatMap({ SignedXML.attribute($0, "Algorithm") }),
              let expected = SignedXML.child(node, "DigestValue", ds).flatMap(base64) else { return nil }
        switch method {
        case encryption + "sha256": return Data(SHA256.hash(data: bytes)) == expected
        case more + "sha384": return Data(SHA384.hash(data: bytes)) == expected
        case encryption + "sha512": return Data(SHA512.hash(data: bytes)) == expected
        default: return nil
        }
    }

    private static func base64(_ node: SignedXML.Node) -> Data? {
        Data(base64Encoded: SignedXML.text(node).filter { !$0.isWhitespace })
    }

    private static func method(_ node: SignedXML.Node) -> SignedXML.Method? {
        guard let name = SignedXML.attribute(node, "Algorithm") else { return nil }
        let exclusive = "http://www.w3.org/2001/10/xml-exc-c14n#"
        switch name {
        case "http://www.w3.org/TR/2001/REC-xml-c14n-20010315": return .inclusive(comments: false)
        case "http://www.w3.org/TR/2001/REC-xml-c14n-20010315#WithComments": return .inclusive(comments: true)
        case "http://www.w3.org/2006/12/xml-c14n11": return .inclusive11(comments: false)
        case "http://www.w3.org/2006/12/xml-c14n11#WithComments": return .inclusive11(comments: true)
        case exclusive, exclusive + "WithComments":
            let list = SignedXML.children(node, "InclusiveNamespaces", exclusive).first
                .flatMap { SignedXML.attribute($0, "PrefixList") } ?? ""
            return .exclusive(comments: name != exclusive, prefixes: list.split(whereSeparator: \.isWhitespace).map(String.init))
        default: return nil
        }
    }

    private struct References {
        var results: [Bool?] = []
        var files = Set<String>()
        var properties = false
    }

    private static func check(_ references: [SignedXML.Node], _ xml: SignedXML, _ signature: SignedXML.Node,
                              properties: SignedXML.Node?, entries: [String: Data], files: Set<String>,
                              nested: Bool = false) -> References {
        var state = References()
        guard references.count <= 512 else { return References(results: [nil]) }
        for reference in references {
            guard let uri = SignedXML.attribute(reference, "URI"), !uri.isEmpty else { state.results.append(nil); continue }
            let holder = SignedXML.children(reference, "Transforms", ds)
            let transforms = holder.flatMap { SignedXML.children($0) }
            let chosen = transforms.first.flatMap(method)
            guard holder.count <= 1, transforms.isEmpty || transforms.count == 1 && chosen != nil else {
                state.results.append(nil)
                continue
            }
            if uri.hasPrefix("#") {
                // Only a unique element inside this very signature. A moved or repeated Id proves nothing.
                guard let node = xml.element(id: String(uri.dropFirst())), SignedXML.contains(signature, node),
                      let bytes = try? xml.canonical(node, chosen ?? .inclusive(comments: false)) else {
                    state.results.append(nil)
                    continue
                }
                let equal = digest(reference, of: bytes)
                state.results.append(equal)
                if equal == true, node == properties { state.properties = true }
                if equal == true, !nested, SignedXML.matches(node, "Manifest", ds) {
                    let inner = check(SignedXML.children(node, "Reference", ds), xml, signature, properties: properties,
                                      entries: entries, files: files, nested: true)
                    state.results += inner.results
                    state.files.formUnion(inner.files)
                }
            } else {
                guard let name = SignedContainer.resolve(uri, in: entries), var bytes = entries[name] else {
                    state.results.append(nil)
                    continue
                }
                if let chosen {
                    guard let other = try? SignedXML(bytes), let form = try? other.canonical(nil, chosen) else {
                        state.results.append(nil)
                        continue
                    }
                    bytes = form
                }
                let equal = digest(reference, of: bytes)
                state.results.append(equal)
                if equal == true, files.contains(name) { state.files.insert(name) }
            }
        }
        return state
    }

    private static func signature(_ xml: SignedXML, _ node: SignedXML.Node, entries: [String: Data],
                                  files: Set<String>) -> SignedContainer.Signature {
        var entry = SignatureInspection.Entry(documentStamp: false, format: "XAdES")
        let qualifying = SignedXML.children(node, "Object", ds).flatMap { SignedXML.children($0, "QualifyingProperties", xades) }
        let properties = qualifying.count == 1 ? SignedXML.child(qualifying[0], "SignedProperties", xades) : nil
        let claims = properties.flatMap { SignedXML.child($0, "SignedSignatureProperties", xades) }
        entry.claimedTime = claims.flatMap { SignedXML.child($0, "SigningTime", xades) }.flatMap { date(SignedXML.text($0)) }
        entry.stamps = qualifying.flatMap { SignedXML.children($0, "UnsignedProperties", xades) }
            .flatMap { SignedXML.children($0, "UnsignedSignatureProperties", xades) }
            .flatMap { SignedXML.children($0, "SignatureTimeStamp", xades) }.prefix(8)
            .map { SignedXML.child($0, "EncapsulatedTimeStamp", xades).flatMap(base64).map(SignatureInspection.stamp) ?? .init() }

        guard let info = SignedXML.child(node, "SignedInfo", ds),
              let value = SignedXML.child(node, "SignatureValue", ds).flatMap(base64) else { return .init(entry: entry, files: []) }
        let state = check(SignedXML.children(info, "Reference", ds), xml, node, properties: properties,
                          entries: entries, files: files)
        let certificate = claims.flatMap { signer($0, node) }
        entry.signer = certificate.flatMap(SignatureInspection.name)
        entry.parsed = certificate != nil
        var valid = SignatureInspection.Integrity.unknown
        // The certificate counts only when the signature itself protects the properties naming it.
        if let certificate, let key = SecCertificateCopyKey(certificate),
           let form = SignedXML.child(info, "CanonicalizationMethod", ds).flatMap(method),
           let algorithm = SignedXML.child(info, "SignatureMethod", ds).flatMap(algorithm),
           SecKeyIsAlgorithmSupported(key, .verify, algorithm), let bytes = try? xml.canonical(info, form) {
            valid = SecKeyVerifySignature(key, algorithm, bytes as CFData, value as CFData, nil) ? .intact : .mismatch
        }
        entry.integrity = combined(state.results + [state.properties ? true : nil, state.files.isEmpty ? nil : true], signature: valid)
        return .init(entry: entry, files: state.files)
    }

    private static func signer(_ claims: SignedXML.Node, _ signature: SignedXML.Node) -> SecCertificate? {
        let named = ["SigningCertificateV2", "SigningCertificate"].flatMap { SignedXML.children(claims, $0, xades) }
        guard named.count == 1, let first = SignedXML.children(named[0], "Cert", xades).first,
              let expected = SignedXML.child(first, "CertDigest", xades) else { return nil }
        return SignedXML.children(signature, "KeyInfo", ds).flatMap { SignedXML.children($0, "X509Data", ds) }
            .flatMap { SignedXML.children($0, "X509Certificate", ds) }.prefix(16).compactMap(base64)
            .first { digest(expected, of: $0) == true }
            .flatMap { SecCertificateCreateWithData(nil, $0 as CFData) }
    }

    private static func algorithm(_ node: SignedXML.Node) -> SecKeyAlgorithm? {
        switch SignedXML.attribute(node, "Algorithm") {
        case more + "rsa-sha256": .rsaSignatureMessagePKCS1v15SHA256
        case more + "rsa-sha384": .rsaSignatureMessagePKCS1v15SHA384
        case more + "rsa-sha512": .rsaSignatureMessagePKCS1v15SHA512
        case "http://www.w3.org/2007/05/xmldsig-more#sha256-rsa-MGF1": .rsaSignatureMessagePSSSHA256
        case "http://www.w3.org/2007/05/xmldsig-more#sha384-rsa-MGF1": .rsaSignatureMessagePSSSHA384
        case "http://www.w3.org/2007/05/xmldsig-more#sha512-rsa-MGF1": .rsaSignatureMessagePSSSHA512
        case more + "ecdsa-sha256": .ecdsaSignatureMessageRFC4754SHA256
        case more + "ecdsa-sha384": .ecdsaSignatureMessageRFC4754SHA384
        case more + "ecdsa-sha512": .ecdsaSignatureMessageRFC4754SHA512
        default: nil
        }
    }

    private static func date(_ text: String) -> Date? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let reader = ISO8601DateFormatter()
        if let date = reader.date(from: value) { return date }
        reader.formatOptions.insert(.withFractionalSeconds)
        return reader.date(from: value)
    }
}
