import CryptoKit
import Foundation

/// Why a container must stay as it is: a sentence of this phone, and the reason for a Mac that asks for the signature.
struct Restriction: Sendable {
    /// The raw value is the exit status of the verifier on the Mac.
    enum Reason: Int32, Sendable { case other = 10, mismatch, hidden }
    let reason: Reason
    let text: String

    init(_ reason: Reason, _ text: String) { (self.reason, self.text) = (reason, text) }
}

/// A parallel XAdES signature over every file of an existing ASiC-E container, or the first one in a new
/// container around a PDF. Every byte written by earlier signers stays where it was. The profile matches
/// the Mac: RSA with SHA-256, XAdES BASELINE-B until a time stamp makes it BASELINE-T.
struct ContainerSignature: Sendable {
    let files: [SignedContainer.File]
    /// Canonical SignedInfo, exactly what the card signs.
    let signingInput: Data
    /// Canonical SignedProperties named by the last reference of the signing input.
    let properties: Data

    private let source: Data
    private let entry: String
    private let id: String
    private let info: String
    private let claims: String
    private let certificates: [Data]
    private let written: Int

    fileprivate static let ds = "http://www.w3.org/2000/09/xmldsig#"
    fileprivate static let xades = "http://uri.etsi.org/01903/v1.3.2#"
    fileprivate static let exclusive = "http://www.w3.org/2001/10/xml-exc-c14n#"
    fileprivate static let sha256 = "http://www.w3.org/2001/04/xmlenc#sha256"
    fileprivate static let rsa = "http://www.w3.org/2001/04/xmldsig-more#rsa-sha256"
    fileprivate static let plain = SignedXML.Method.exclusive(comments: false, prefixes: [])
    private static let container = "application/vnd.etsi.asic-e+zip"
    private static let start = Data([0x50, 0x4b, 5, 6])

    /// Why this container must stay as it is. Nil when a further signature can join it.
    static func restriction(_ container: SignedContainer) -> Restriction? {
        let entries = container.signatures.map(\.entry)
        if entries.isEmpty { return Restriction(.other, "V súbore .asice nie je podpis. Prvý podpis doň pridáte v Chevron7 na Macu.") }
        if entries.contains(where: { $0.integrity == .mismatch }) {
            return Restriction(.mismatch, "Podpis v súbore .asice nesedí s dokumentmi. Môžete ho iba prezerať.")
        }
        if entries.contains(where: { $0.integrity != .intact }) {
            return Restriction(.other, "Všetky podpisy v súbore .asice sa nepodarilo skontrolovať. Môžete ho iba prezerať.")
        }
        if entries.contains(where: { $0.documentStamp || $0.format != "XAdES" }) {
            return Restriction(.other, "Do tohto druhu súboru pridáte podpis v Chevron7 na Macu.")
        }
        if container.files.contains(where: isForm) {
            return Restriction(.hidden, "Súbor .asice obsahuje elektronický formulár alebo XML. Podpíšte ho v Chevron7 na Macu, kde uvidíte jeho podobu.")
        }
        if container.files.contains(where: { $0.name.contains("%") }) {
            return Restriction(.other, "Názov dokumentu v súbore .asice obsahuje znak %. Podpis doň pridáte v Chevron7 na Macu.")
        }
        if entries.count >= 32 { return Restriction(.other, "Súbor .asice má priveľa podpisov. Ďalší v iPhone nepridáte.") }
        return nil
    }

    /// A form is more than its text, and the phone cannot draw it.
    private static func isForm(_ file: SignedContainer.File) -> Bool {
        let type = (file.name as NSString).pathExtension.lowercased()
        return ["xdcf", "xdc", "xml", "xsd", "xsl", "xslt"].contains(type)
            || file.data.prefix(256).first { ![0xef, 0xbb, 0xbf, 0x20, 0x09, 0x0a, 0x0d].contains($0) } == UInt8(ascii: "<")
    }

    /// `written` is the clock in the archive entry. The phone uses its own, a device that rebuilds the file reads it there.
    init(_ source: Data, leaf: Data, issuer: Data, time: Date, written: Int? = nil) throws {
        let source = Data(source)
        let container = try SignedContainer(source)
        guard Self.restriction(container) == nil, source.count <= 32 * 1024 * 1024 else { throw SignedContainer.Failure.unsupported }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        try self.init(source, container, leaf: leaf, issuer: issuer, time: time, written: written ?? Self.moment(time, in: .current)) {
            $0.addingPercentEncoding(withAllowedCharacters: allowed)
        }
    }

    /// A file of a new container. The type is the one the Mac writes.
    struct NewFile: Sendable {
        let name, type: String
        let data: Data
        /// Set for a form on eŽaloby, which accepts only the layout of D.Signer: another name of the signature,
        /// and what the page says about the form.
        var dsigner: DSigner?
    }
    struct DSigner: Sendable {
        let description, identifier: String?

        fileprivate var claims: String {
            (description.map { "<xades:Description>\(ContainerSignature.escaped($0))</xades:Description>" } ?? "")
                + (identifier.map { "<xades:ObjectIdentifier><xades:Identifier>\(ContainerSignature.escaped($0))</xades:Identifier></xades:ObjectIdentifier>" } ?? "")
        }
    }
    /// The endings each type may have, and the bytes it starts with.
    private static let kinds: [String: (endings: Set<String>, start: Data)] = [
        "application/pdf": (["pdf"], Data("%PDF-".utf8)), "text/plain": (["txt"], Data()), "text/plain; charset=UTF-8": (["txt"], Data()),
        "image/png": (["png"], Data([0x89, 0x50, 0x4e, 0x47])), "application/vnd.gov.sk.xmldatacontainer+xml": (["xdcf"], Data()),
        "application/vnd.gov.sk.xmldatacontainer+xml; charset=UTF-8": (["xdcf"], Data("<".utf8)),
    ]

    init(document: Data, named name: String, leaf: Data, issuer: Data, time: Date) throws {
        try self.init(files: [NewFile(name: name, type: "application/pdf", data: document)], leaf: leaf, issuer: issuer, time: time)
    }

    /// A new container around a page's documents. The same arguments give the same bytes in any process and time zone,
    /// so a signature made before a restart still fits.
    init(files: [NewFile], leaf: Data, issuer: Data, time: Date) throws {
        guard !files.isEmpty, files.reduce(0, { $0 + $1.data.count }) <= 32 * 1024 * 1024,
              files.count == 1 || files.allSatisfy({ $0.dsigner == nil }),
              Set(files.map { $0.name.precomposedStringWithCanonicalMapping.lowercased() }).count == files.count,
              files.allSatisfy({ file in
                  guard let kind = Self.kinds[file.type] else { return false }
                  // Bytes, because a combining mark hides a character from a search by characters.
                  return Set(file.name.utf8).isDisjoint(with: "/\\%".utf8) && file.data.starts(with: kind.start)
                      && (file.dsigner == nil ? kind.endings : ["xml"]).contains((file.name as NSString).pathExtension.lowercased())
              }) else { throw SignedContainer.Failure.unsupported }
        let rows = files.map { file in
            let title = Self.escaped(file.name).replacingOccurrences(of: "\"", with: "&#34;")
            return "<manifest:file-entry manifest:full-path=\"\(title)\" manifest:media-type=\"\(file.type)\"/>"
        }.joined()
        let manifest = Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?><manifest:manifest xmlns:manifest=\"urn:oasis:names:tc:opendocument:xmlns:manifest:1.0\" manifest:version=\"1.2\">"
            + "<manifest:file-entry manifest:full-path=\"/\" manifest:media-type=\"\(Self.container)\"/>\(rows)</manifest:manifest>").utf8)
        _ = try SignedXML(manifest)
        let written = Self.moment(time, in: .gmt), empty = Trailer.encoded(count: 0, size: 0, directory: 0) + Trailer.bytes(0, 2)
        let source = try ([("mimetype", Data(Self.container.utf8))] + files.map { ($0.name, $0.data) } + [("META-INF/manifest.xml", manifest)])
            .reduce(empty) { try Self.appending($1.0, $1.1, written: written, to: $0) }
        try self.init(source, SignedContainer(source), leaf: leaf, issuer: issuer, time: time, written: written, new: files, reference: Self.reference)
    }

    private init(_ source: Data, _ container: SignedContainer, leaf: Data, issuer: Data, time: Date, written: Int,
                 new: [NewFile] = [], reference: (String) -> String?) throws {
        let archive = try ZipArchive(source)
        let taken = Set(archive.entries.map { $0.name.lowercased() })
        guard let entry = new.first?.dsigner != nil ? "META-INF/signatures.xml" : (1...999).lazy
            .map({ String(format: "META-INF/signatures%03d.xml", $0) }).first(where: { !taken.contains($0.lowercased()) }) else { throw SignedContainer.Failure.tooLarge }
        let id = "c7-" + SHA256.hash(data: source + leaf + Data(time.ISO8601Format().utf8)).prefix(16)
            .map { String(format: "%02x", $0) }.joined()
        let named = try CertificateIdentity(leaf)

        // A reference must name the same file for every reader, before and after percent decoding.
        let content = Dictionary(uniqueKeysWithValues: archive.entries.map { ($0.name, $0.data) })
        let names = try container.files.map { file in
            guard !file.name.contains("%"), let uri = reference(file.name),
                  SignedContainer.resolve(uri, in: content) == file.name else { throw SignedContainer.Failure.unsupported }
            return uri
        }

        func digest(_ data: Data) -> String {
            "<ds:DigestMethod Algorithm=\"\(Self.sha256)\"></ds:DigestMethod><ds:DigestValue>\(Data(SHA256.hash(data: data)).base64EncodedString())</ds:DigestValue>"
        }
        let formats = container.files.enumerated().map { index, file in
            "<xades:DataObjectFormat ObjectReference=\"#\(id)-r\(index)\">\(new.first?.dsigner?.claims ?? "")<xades:MimeType>\(new.isEmpty ? Self.mimeType(file.name) : new[index].type)</xades:MimeType></xades:DataObjectFormat>"
        }.joined()
        let claims = "<xades:SignedProperties Id=\"\(id)-p\"><xades:SignedSignatureProperties><xades:SigningTime>\(time.ISO8601Format())</xades:SigningTime>"
            + "<xades:SigningCertificate><xades:Cert><xades:CertDigest>\(digest(leaf))</xades:CertDigest>"
            + "<xades:IssuerSerial><ds:X509IssuerName>\(Self.escaped(named.issuer))</ds:X509IssuerName><ds:X509SerialNumber>\(named.serial)</ds:X509SerialNumber></xades:IssuerSerial>"
            + "</xades:Cert></xades:SigningCertificate></xades:SignedSignatureProperties>"
            + "<xades:SignedDataObjectProperties>\(formats)</xades:SignedDataObjectProperties></xades:SignedProperties>"
        // The canonical bytes come from the XML library, never from trust in the strings here.
        func canonical(_ text: String) throws -> Data {
            let xml = try SignedXML(Data("<x xmlns:ds=\"\(Self.ds)\" xmlns:xades=\"\(Self.xades)\">\(text)</x>".utf8))
            let nodes = SignedXML.children(xml.root)
            guard nodes.count == 1 else { throw SignedContainer.Failure.invalid }
            return try xml.canonical(nodes[0], Self.plain)
        }
        properties = try canonical(claims)
        let references = zip(names, container.files).enumerated().map { index, pair in
            "<ds:Reference Id=\"\(id)-r\(index)\" URI=\"\(Self.escaped(pair.0))\">\(digest(pair.1.data))</ds:Reference>"
        }.joined()
        info = "<ds:SignedInfo><ds:CanonicalizationMethod Algorithm=\"\(Self.exclusive)\"></ds:CanonicalizationMethod>"
            + "<ds:SignatureMethod Algorithm=\"\(Self.rsa)\"></ds:SignatureMethod>\(references)"
            + "<ds:Reference Type=\"http://uri.etsi.org/01903#SignedProperties\" URI=\"#\(id)-p\"><ds:Transforms><ds:Transform Algorithm=\"\(Self.exclusive)\"></ds:Transform></ds:Transforms>\(digest(properties))</ds:Reference></ds:SignedInfo>"
        signingInput = try canonical(info)
        (self.source, self.entry, self.id, self.claims, self.written) = (source, entry, id, claims, written)
        (files, certificates) = (container.files, [leaf, issuer])

        // The whole file is built once before the card is asked. Only the signature value is wrong in it.
        _ = try assembled(Data(repeating: 1, count: 512), expecting: .mismatch)
    }

    /// The container with the card's signature, still without its time stamp.
    func signed(_ signature: Data) throws -> Data { try assembled(signature, expecting: .intact) }

    private func assembled(_ signature: Data, expecting state: SignatureInspection.Integrity) throws -> Data {
        let xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?><asic:XAdESSignatures xmlns:asic=\"http://uri.etsi.org/02918/v1.2.1#\">"
            + "<ds:Signature xmlns:ds=\"\(Self.ds)\" Id=\"\(id)\">\(info)<ds:SignatureValue Id=\"\(id)-v\">\(signature.base64EncodedString())</ds:SignatureValue>"
            + "<ds:KeyInfo><ds:X509Data>" + certificates.map { "<ds:X509Certificate>\($0.base64EncodedString())</ds:X509Certificate>" }.joined()
            + "</ds:X509Data></ds:KeyInfo><ds:Object><xades:QualifyingProperties xmlns:xades=\"\(Self.xades)\" Target=\"#\(id)\">\(claims)</xades:QualifyingProperties></ds:Object></ds:Signature></asic:XAdESSignatures>"
        let result = try Self.appending(entry, Data(xml.utf8), written: written, to: source)
        let checked = try SignedContainer(result), before = try SignedContainer(source)
        guard checked.signatures.count == before.signatures.count + 1,
              checked.signatures.dropLast().allSatisfy({ $0.entry.integrity == .intact }),
              let added = checked.signatures.last, added.entry.integrity == state, added.entry.stamps.isEmpty,
              added.files == Set(files.map(\.name)),
              checked.files.map(\.name) == files.map(\.name), checked.files.map(\.data) == files.map(\.data)
        else { throw SignedContainer.Failure.invalid }
        return result
    }

    // MARK: Time stamp

    /// The digest a time stamp of this signature must carry. Works on a recovered file as well.
    static func imprint(_ signed: Data, leaf: Data, signature: Data) throws -> Data {
        let xml = try SignedXML(try last(signed, leaf: leaf, signature: signature).xml)
        guard let node = SignedXML.child(xml.root, "Signature", ds).flatMap({ SignedXML.child($0, "SignatureValue", ds) })
        else { throw SignedContainer.Failure.invalid }
        return Data(SHA256.hash(data: try xml.canonical(node, plain)))
    }

    /// Adds an already verified token beside the signature. Nothing the card signed changes.
    static func stamped(_ signed: Data, leaf: Data, signature: Data, token: Data) throws -> Data {
        let (base, name, bytes, written) = try last(signed, leaf: leaf, signature: signature)
        let text = String(decoding: bytes, as: UTF8.self), end = "</xades:QualifyingProperties>"
        let parts = text.components(separatedBy: end)
        guard parts.count == 2 else { throw SignedContainer.Failure.invalid }
        let stamp = "<xades:UnsignedProperties><xades:UnsignedSignatureProperties><xades:SignatureTimeStamp>"
            + "<ds:CanonicalizationMethod Algorithm=\"\(exclusive)\"></ds:CanonicalizationMethod>"
            + "<xades:EncapsulatedTimeStamp>\(token.base64EncodedString())</xades:EncapsulatedTimeStamp>"
            + "</xades:SignatureTimeStamp></xades:UnsignedSignatureProperties></xades:UnsignedProperties>"
        let result = try appending(name, Data((parts[0] + stamp + end + parts[1]).utf8), written: written, to: base)
        let before = try SignedContainer(signed), after = try SignedContainer(result)
        guard after.signatures.count == before.signatures.count, after.signatures.allSatisfy({ $0.entry.integrity == .intact }),
              after.signatures.map(\.files) == before.signatures.map(\.files), after.signatures.last?.entry.stamps.count == 1,
              after.files.map(\.name) == before.files.map(\.name), after.files.map(\.data) == before.files.map(\.data)
        else { throw SignedContainer.Failure.invalid }
        return result
    }

    /// The signature added last, and the container as it was before it.
    private static func last(_ signed: Data, leaf: Data, signature: Data) throws -> (base: Data, name: String, xml: Data, written: Int) {
        let signed = Data(signed)
        guard let last = try ZipArchive(signed).entries.last, let added = try SignedContainer(signed).signatures.last,
              added.entry.integrity == .intact, added.entry.stamps.isEmpty else { throw SignedContainer.Failure.invalid }
        let xml = try SignedXML(last.data)
        guard let node = SignedXML.child(xml.root, "Signature", ds),
              let value = SignedXML.child(node, "SignatureValue", ds), SignedXML.text(value) == signature.base64EncodedString(),
              let holder = SignedXML.child(node, "KeyInfo", ds).flatMap({ SignedXML.child($0, "X509Data", ds) }),
              let first = SignedXML.children(holder, "X509Certificate", ds).first, SignedXML.text(first) == leaf.base64EncodedString()
        else { throw SignedContainer.Failure.invalid }
        // The last record and its content were appended by this app, directly before the directory.
        let trailer = try Trailer(signed)
        let size = 46 + last.name.utf8.count, record = trailer.offset - size
        guard record >= trailer.directory, signed[record..<(record + 4)] == Data([0x50, 0x4b, 1, 2]),
              Data(signed[(record + 46)..<trailer.offset]) == Data(last.name.utf8) else { throw SignedContainer.Failure.invalid }
        let local = Trailer.number(signed, record + 42, 4)
        guard local + 30 + last.name.utf8.count + last.data.count == trailer.directory else { throw SignedContainer.Failure.invalid }
        let base = signed.prefix(local) + signed[trailer.directory..<record]
            + Trailer.encoded(count: trailer.count - 1, size: record - trailer.directory, directory: local) + signed.suffix(from: trailer.offset + 20)
        let written = Trailer.number(signed, record + 12, 4)
        guard try appending(last.name, last.data, written: written, to: base) == signed else { throw SignedContainer.Failure.invalid }
        return (base, last.name, last.data, written)
    }

    // MARK: Return

    /// What a file from the phone adds to the original. Not yet trusted: the certificate and the stamp need their own checks.
    struct Returned {
        let plan: ContainerSignature
        let leaf, issuer, signature, token, imprint: Data
        let time: Date
    }

    /// The same for a portal's PDF, which gets a new container and no time stamp.
    struct PortalReturned {
        let plan: ContainerSignature
        let leaf, issuer, signature: Data
        let time: Date
    }

    /// Reads only what nobody else can know and builds the whole file again from the original.
    /// Equal bytes prove one more signature over every file, and nothing else added, changed or left out.
    static func returned(_ stamped: Data, for original: Data) throws -> Returned {
        let stamped = Data(stamped), claim = try Claim(stamped)
        guard let token = claim.token else { throw SignedContainer.Failure.invalid }
        let record = try Trailer(stamped).offset - 46 - claim.entry.utf8.count
        guard record >= 0 else { throw SignedContainer.Failure.invalid }

        let plan = try ContainerSignature(original, leaf: claim.leaf, issuer: claim.issuer, time: claim.time, written: Trailer.number(stamped, record + 12, 4))
        let signed = try plan.signed(claim.signature)
        guard try Self.stamped(signed, leaf: claim.leaf, signature: claim.signature, token: token) == stamped else { throw SignedContainer.Failure.invalid }
        return Returned(plan: plan, leaf: claim.leaf, issuer: claim.issuer, signature: claim.signature, token: token,
                        imprint: try imprint(signed, leaf: claim.leaf, signature: claim.signature), time: claim.time)
    }

    /// Equal bytes prove one signature over these documents under these names, no time stamp and nothing else in the container.
    static func returned(_ signed: Data, forPortal document: Data, named name: String) throws -> PortalReturned {
        try returned(signed, forPortal: [NewFile(name: name, type: "application/pdf", data: document)])
    }

    static func returned(_ signed: Data, forPortal files: [NewFile]) throws -> PortalReturned {
        let signed = Data(signed), claim = try Claim(signed)
        guard claim.token == nil else { throw SignedContainer.Failure.invalid }
        let plan = try ContainerSignature(files: files, leaf: claim.leaf, issuer: claim.issuer, time: claim.time)
        guard try plan.signed(claim.signature) == signed else { throw SignedContainer.Failure.invalid }
        return PortalReturned(plan: plan, leaf: claim.leaf, issuer: claim.issuer, signature: claim.signature, time: claim.time)
    }

    /// The untrusted values of the signature in the last entry.
    private struct Claim {
        let entry: String
        let leaf, issuer, signature: Data
        let token: Data?
        let time: Date

        init(_ source: Data) throws {
            guard let last = try ZipArchive(source).entries.last else { throw SignedContainer.Failure.invalid }
            let xml = try SignedXML(last.data)
            func node(_ from: SignedXML.Node?, _ path: String...) throws -> SignedXML.Node {
                var found = from
                for name in path { found = found.flatMap { SignedXML.child($0, name, ds) ?? SignedXML.child($0, name, xades) } }
                guard let found else { throw SignedContainer.Failure.invalid }
                return found
            }
            func bytes(_ node: SignedXML.Node) throws -> Data {
                guard let data = Data(base64Encoded: SignedXML.text(node)) else { throw SignedContainer.Failure.invalid }
                return data
            }
            let added = try node(xml.root, "Signature"), claims = try node(added, "Object", "QualifyingProperties")
            let certificates = SignedXML.children(try node(added, "KeyInfo", "X509Data"), "X509Certificate", ds)
            guard certificates.count == 2,
                  let time = try ISO8601DateFormatter().date(from: SignedXML.text(node(claims, "SignedProperties", "SignedSignatureProperties", "SigningTime")))
            else { throw SignedContainer.Failure.invalid }
            (entry, self.time) = (last.name, time)
            (leaf, issuer, signature) = try (bytes(certificates[0]), bytes(certificates[1]), bytes(node(added, "SignatureValue")))
            token = SignedXML.child(claims, "UnsignedProperties", xades) == nil ? nil
                : try bytes(node(claims, "UnsignedProperties", "UnsignedSignatureProperties", "SignatureTimeStamp", "EncapsulatedTimeStamp"))
        }
    }

    // MARK: Archive

    private struct Trailer {
        let offset, count, directory: Int

        init(_ source: Data) throws {
            guard let found = source.lastRange(of: start)?.lowerBound, found + 22 <= source.count else { throw SignedContainer.Failure.invalid }
            (offset, count, directory) = (found, Self.number(source, found + 10, 2), Self.number(source, found + 16, 4))
            guard directory <= offset else { throw SignedContainer.Failure.invalid }
        }

        static func number(_ source: Data, _ offset: Int, _ size: Int) -> Int {
            (0..<size).reduce(0) { $0 | Int(source[offset + $1]) << (8 * $1) }
        }
        static func bytes(_ value: Int, _ size: Int) -> Data { Data((0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }
        /// Everything before the archive comment, which is kept.
        static func encoded(count: Int, size: Int, directory: Int) -> Data {
            start + bytes(0, 4) + bytes(count, 2) + bytes(count, 2) + bytes(size, 4) + bytes(directory, 4)
        }
    }

    /// The time of an archive entry: two-second steps in the low half, the date in the high half.
    private static func moment(_ time: Date, in zone: TimeZone) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let part = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: time)
        let year = min(max((part.year ?? 1980) - 1980, 0), 127)
        return (year << 9 | (part.month ?? 1) << 5 | (part.day ?? 1)) << 16
            | (part.hour ?? 0) << 11 | (part.minute ?? 0) << 5 | (part.second ?? 0) / 2
    }

    /// Old local entries and central records are copied as they are. Only the trailer is new.
    private static func appending(_ name: String, _ data: Data, written: Int, to source: Data) throws -> Data {
        let trailer = try Trailer(source), bytes = Trailer.bytes, title = Data(name.utf8)
        guard trailer.count < ZipArchive.maxEntries else { throw SignedContainer.Failure.tooLarge }
        let common = bytes(20, 2) + bytes(0x800, 2) + bytes(0, 2) + bytes(written, 4)
            + bytes(ZipArchive.checksum(data), 4) + bytes(data.count, 4) + bytes(data.count, 4) + bytes(title.count, 2) + bytes(0, 2)
        let local = Data([0x50, 0x4b, 3, 4]) + common + title + data
        let record = Data([0x50, 0x4b, 1, 2]) + bytes(20, 2) + common + bytes(0, 2) + bytes(0, 2) + bytes(0, 2) + bytes(0, 4)
            + bytes(trailer.directory, 4) + title
        let records = source[trailer.directory..<trailer.offset] + record
        return source.prefix(trailer.directory) + local + records
            + Trailer.encoded(count: trailer.count + 1, size: records.count, directory: trailer.directory + local.count)
            + source.suffix(from: trailer.offset + 20)
    }

    /// A file name as the Mac writes it in a reference: letters such as č stay readable. The Mac also leaves
    /// a colon, # and ?, but then a reader takes a part of the name for something else, so they are encoded here.
    private static func reference(_ name: String) -> String {
        name.unicodeScalars.map { scalar in
            let kept = scalar.isASCII ? scalar.properties.isAlphabetic || "0123456789-._~!$&'()*+,;=@".unicodeScalars.contains(scalar)
                : !scalar.properties.isWhitespace
            return kept ? String(scalar) : scalar.utf8.map { String(format: "%%%02X", $0) }.joined()
        }.joined()
    }

    fileprivate static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func mimeType(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "pdf": "application/pdf"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        case "tif", "tiff": "image/tiff"
        case "heic": "image/heic"
        case "txt": "text/plain"
        default: "application/octet-stream"
        }
    }
}

/// The last check before the card. It reads the bytes to be signed again, without the code that wrote them.
enum ContainerGate {
    enum Failure: Error { case input }

    static func check(_ input: Data, properties: Data, files: [SignedContainer.File], leaf: Data, now: Date = Date()) throws {
        let ds = ContainerSignature.ds, xades = ContainerSignature.xades
        func require(_ condition: Bool) throws { guard condition else { throw Failure.input } }
        func attributes(_ node: SignedXML.Node, _ names: [String]) throws -> [String] {
            var count = 0, next = node.pointee.properties
            while let current = next { count += 1; next = current.pointee.next }
            try require(count == names.count)
            return try names.map {
                guard let value = SignedXML.attribute(node, $0) else { throw Failure.input }
                return value
            }
        }
        /// Exactly these children in this order, and no text between them.
        func children(_ node: SignedXML.Node, _ names: [String], _ space: String) throws -> [SignedXML.Node] {
            var found: [SignedXML.Node] = [], next = node.pointee.children
            while let current = next {
                found.append(current)
                next = current.pointee.next
            }
            try require(found.count == names.count && zip(found, names).allSatisfy { SignedXML.matches($0, $1, space) })
            return found
        }
        func digest(_ nodes: ArraySlice<SignedXML.Node>, of bytes: Data) throws {
            guard nodes.count == 2, let method = nodes.first, let value = nodes.last else { throw Failure.input }
            try require(attributes(method, ["Algorithm"]) == [ContainerSignature.sha256])
            try require(attributes(value, []).isEmpty && SignedXML.text(value) == Data(SHA256.hash(data: bytes)).base64EncodedString())
        }

        try require(!files.isEmpty && files.count <= ZipArchive.maxEntries && input.count <= 1_048_576)
        let xml = try SignedXML(input), root = xml.root
        try require(SignedXML.matches(root, "SignedInfo", ds) && xml.canonical(root, ContainerSignature.plain) == input)
        let nodes = try children(root, ["CanonicalizationMethod", "SignatureMethod"] + Array(repeating: "Reference", count: files.count + 1), ds)
        try require(attributes(nodes[0], ["Algorithm"]) == [ContainerSignature.exclusive] && nodes[0].pointee.children == nil)
        try require(attributes(nodes[1], ["Algorithm"]) == [ContainerSignature.rsa] && nodes[1].pointee.children == nil)

        let content = Dictionary(files.map { ($0.name, $0.data) }, uniquingKeysWith: { first, _ in first })
        var left = Set(content.keys), ids: [String] = []
        try require(left.count == files.count)
        for reference in nodes[2..<(nodes.count - 1)] {
            let values = try attributes(reference, ["Id", "URI"])
            guard let name = SignedContainer.resolve(values[1], in: content), let bytes = content[name],
                  left.remove(name) != nil else { throw Failure.input }
            try digest(children(reference, ["DigestMethod", "DigestValue"], ds)[...], of: bytes)
            ids.append(values[0])
        }
        try require(left.isEmpty && Set(ids).count == files.count)

        let last = nodes[nodes.count - 1], target = try attributes(last, ["Type", "URI"])
        try require(target[0] == "http://uri.etsi.org/01903#SignedProperties")
        let parts = try children(last, ["Transforms", "DigestMethod", "DigestValue"], ds)
        let transform = try children(parts[0], ["Transform"], ds)[0]
        try require(attributes(transform, ["Algorithm"]) == [ContainerSignature.exclusive] && transform.pointee.children == nil)
        try digest(parts[1...], of: properties)

        let claims = try SignedXML(properties)
        try require(SignedXML.matches(claims.root, "SignedProperties", xades) && claims.canonical(claims.root, ContainerSignature.plain) == properties)
        try require(attributes(claims.root, ["Id"]).map { "#" + $0 } == [target[1]])
        let groups = try children(claims.root, ["SignedSignatureProperties", "SignedDataObjectProperties"], xades)
        let signer = try children(groups[0], ["SigningTime", "SigningCertificate"], xades)
        guard let time = ISO8601DateFormatter().date(from: SignedXML.text(signer[0])) else { throw Failure.input }
        try require(abs(now.timeIntervalSince(time)) < 600)
        let certificate = try children(children(signer[1], ["Cert"], xades)[0], ["CertDigest", "IssuerSerial"], xades)
        try digest(children(certificate[0], ["DigestMethod", "DigestValue"], ds)[...], of: leaf)
        let formats = try children(groups[1], Array(repeating: "DataObjectFormat", count: files.count), xades)
        try require(formats.map { try attributes($0, ["ObjectReference"])[0] } == ids.map { "#" + $0 })
        for format in formats {
            // Beside the type only what D.Signer writes about a form.
            let found = SignedXML.children(format).map { String(cString: $0.pointee.name) }
            try require(found.last == "MimeType" && ["Description", "ObjectIdentifier", "MimeType"].filter(found.contains) == found)
            _ = try children(format, found, xades)
        }
    }
}

#if !DESK_VERIFIER // The Mac only checks the result and never asks a card.
extension QualifiedSelection {
    /// The digest for the card, only after an independent reading of the reviewed container.
    func input(_ plan: ContainerSignature) throws -> String {
        do { try ContainerGate.check(plan.signingInput, properties: plan.properties, files: plan.files, leaf: leaf) }
        catch { throw Failure.attributes }
        return method.input(for: plan.signingInput).base64EncodedString()
    }
}
#endif

/// Issuer name and serial number as XML signatures write them (RFC 2253 and a decimal number).
struct CertificateIdentity {
    let issuer: String
    let serial: String

    init(_ certificate: Data) throws {
        var envelope = DER(try DER.single(0x30, certificate))
        var fields = DER(try envelope.take(0x30))
        _ = try fields.take(0xa0)
        let number = try fields.take(2)
        guard (1...20).contains(number.count), number.first! < 128 else { throw SignedContainer.Failure.invalid }
        _ = try fields.take(0x30)
        serial = Self.decimal(number)
        issuer = try Self.name(fields.take(0x30))
    }

    private static func decimal(_ number: Data) -> String {
        var digits = [0]
        for byte in number {
            var carry = Int(byte)
            for index in digits.indices {
                let value = digits[index] * 256 + carry
                (digits[index], carry) = (value % 10, value / 10)
            }
            while carry > 0 { digits.append(carry % 10); carry /= 10 }
        }
        return digits.reversed().map(String.init).joined()
    }

    private static let keywords: [Data: String] = [
        Data([0x55, 4, 3]): "CN", Data([0x55, 4, 6]): "C", Data([0x55, 4, 7]): "L", Data([0x55, 4, 8]): "ST",
        Data([0x55, 4, 9]): "STREET", Data([0x55, 4, 10]): "O", Data([0x55, 4, 11]): "OU",
    ]

    private static func name(_ encoded: Data) throws -> String {
        var sets = DER(encoded), parts: [String] = []
        while !sets.bytes.isEmpty {
            var set = DER(try sets.take(0x31)), values: [String] = []
            while !set.bytes.isEmpty {
                var pair = DER(try set.take(0x30))
                let type = Data(try pair.take(6)), value = Data(pair.bytes)
                if let keyword = keywords[type], let text = try string(value) { values.append("\(keyword)=\(escaped(text))") }
                else { values.append("\(dotted(type))=#" + value.map { String(format: "%02x", $0) }.joined()) }
            }
            parts.insert(values.joined(separator: "+"), at: 0)
        }
        guard !parts.isEmpty else { throw SignedContainer.Failure.invalid }
        return parts.joined(separator: ",")
    }

    private static func string(_ value: Data) throws -> String? {
        guard let tag = value.first, [0x0c, 0x13, 0x16].contains(tag) else { return nil }
        return String(data: try DER.single(tag, value), encoding: .utf8)
    }

    private static func dotted(_ type: Data) -> String {
        var numbers: [Int] = [], value = 0
        for byte in type {
            value = value << 7 | Int(byte & 0x7f)
            if byte < 128 { numbers.append(value); value = 0 }
        }
        let first = numbers.first ?? 0, top = min(first / 40, 2)
        return ([top, first - top * 40] + numbers.dropFirst()).map(String.init).joined(separator: ".")
    }

    private static func escaped(_ text: String) -> String {
        var result = ""
        for (index, character) in text.enumerated() {
            let edge = character == " " && (index == 0 || index == text.count - 1)
            if edge || ",+\"\\<>;".contains(character) || index == 0 && character == "#" { result += "\\" }
            result.append(character)
        }
        return result
    }
}
