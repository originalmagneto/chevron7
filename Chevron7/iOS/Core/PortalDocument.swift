import Foundation

/// The documents or the electronic form a page asked to sign, exactly as they go into the container. Whatever the phone
/// cannot sign the way the page wants is refused, never changed.
struct PortalDocument: Sendable {
    enum Refusal: Error, Equatable, Sendable {
        case form, several, type, profile, name, content

        var message: String {
            switch self {
            case .form: "Tento formulár sa na iPhone nedá spoľahlivo zobraziť, preto ho tu nepodpíšete. Použite Chevron7 na Macu."
            case .several: "Tieto dokumenty naraz na iPhone nepodpíšete. Podpíšte ich po jednom alebo na Macu."
            case .type: "Tento druh dokumentu na iPhone nepodpíšete. Použite Chevron7 na Macu."
            case .profile: "Stránka žiada druh podpisu, ktorý iPhone zatiaľ nevie."
            case .name: "Názov dokumentu obsahuje znak, s ktorým ho iPhone nepodpíše."
            case .content: "Dokument zo stránky sa nedá prečítať."
            }
        }
    }

    /// The container of D.Signer, the only one eŽaloby accepts with a form. The page's host decides about it, never the request.
    struct DSigner: Equatable, Sendable {
        let description, identifier: String?
        static let hosts: Set = ["obcan.justice.sk"]
    }

    struct File: Equatable, Sendable {
        let name, type: String
        let content: Data
    }

    static let maxFiles = 20
    let requestID: String
    /// In the order of the signature. The first one is what the page calls the document.
    let files: [File]
    let isForm: Bool
    let dsigner: DSigner?

    var name: String { files[0].name }
    var content: Data { files[0].content }
    var bytes: Int { files.reduce(0) { $0 + $1.content.count } }
    /// The only kind that also travels between an iPad or a Mac and an iPhone.
    var isPDF: Bool { files.count == 1 && files[0].type == "application/pdf" }

    /// In the app. The rules of the extension hold here again. A form comes with `form`, its finished container,
    /// because a page can send only the XML and the rest is somewhere else.
    init(request: Data, form: Data? = nil, host: String = "") throws {
        guard let fields = try? JSONSerialization.jsonObject(with: request) as? [String: Any] else { throw Refusal.content }
        if let refusal = Self.refusal(fields) { throw refusal }
        if let attributes = fields["eform"] as? [String: Any] {
            let isDSigner = DSigner.hosts.contains(host.lowercased())
            guard let name = Self.formName(fields["filename"], isDSigner: isDSigner) else { throw Refusal.name }
            guard let form, !form.isEmpty, form.count <= DocumentInput.maxBytes else { throw Refusal.form }
            func text(_ key: String) -> String? {
                (attributes[key] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            }
            files = [File(name: name, type: Self.formType + "; charset=UTF-8", content: form)]
            (requestID, isForm) = (fields["requestID"] as? String ?? "", true)
            dsigner = isDSigner ? DSigner(description: text("objectDescription"), identifier: text("objectIdentifier")) : nil
            return
        }
        guard form == nil else { throw Refusal.form }
        let more = fields["attachments"] as? [[String: Any]] ?? []
        var taken = Set<String>(), files: [File] = []
        for (index, item) in ([fields] + more).enumerated() {
            guard let (kind, name) = Self.plain(item, main: index == 0) else { throw Refusal.name }
            guard let content = (item["content"] as? String).flatMap({ Data(base64Encoded: $0) }), content.starts(with: kind.start),
                  !content.isEmpty, files.reduce(content.count, { $0 + $1.content.count }) <= DocumentInput.maxBytes else { throw Refusal.content }
            // Two documents of one name would be one file. The Mac numbers them the same way.
            var unique = name, number = 2
            let parts = name as NSString
            while !taken.insert(unique.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                unique = "\(parts.deletingPathExtension)-\(number).\(parts.pathExtension)"
                number += 1
            }
            guard unique.utf8.count <= 255 else { throw Refusal.name }
            // Alone a text says its encoding, beside a PDF it does not. So does the Mac.
            files.append(File(name: unique, type: kind.type + (more.isEmpty && kind.type == "text/plain" ? "; charset=UTF-8" : ""), content: content))
        }
        (isForm, dsigner, self.files) = (false, nil, files)
        requestID = fields["requestID"] as? String ?? ""
    }

    private struct Kind {
        let sent, type, ending: String
        /// The first bytes, and the first characters of their base64.
        let start: Data
        let encoded: String
    }
    private static let kinds = [
        Kind(sent: "application/pdf;base64", type: "application/pdf", ending: "pdf", start: Data("%PDF-".utf8), encoded: "JVBERi0"),
        Kind(sent: "text/plain;base64", type: "text/plain", ending: "txt", start: Data(), encoded: ""),
        Kind(sent: "image/png;base64", type: "image/png", ending: "png", start: Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), encoded: "iVBORw0KGg"),
        Kind(sent: formType + ";base64", type: formType, ending: "xdcf", start: Data(), encoded: ""),
    ]

    /// What a document beside others is, and its name. A finished form can only be one of the others.
    private static func plain(_ item: [String: Any], main: Bool) -> (Kind, String)? {
        guard let kind = kinds.first(where: { $0.sent == item["payloadMimeType"] as? String }), !(main && kind.type == formType),
              let name = name(item["filename"], [kind.ending]) else { return nil }
        return (kind, name)
    }

    /// In the extension, which has little memory, so the content is not decoded.
    static func refusal(_ fields: [String: Any]) -> Refusal? {
        let type = fields["payloadMimeType"] as? String
        var more: [[String: Any]] = []
        if let value = fields["attachments"], (value as? [Any])?.isEmpty != true {
            // Only a PDF carries others, as on the Mac.
            guard let items = value as? [[String: Any]], items.count < maxFiles, fields["eform"] == nil, type == kinds[0].sent else { return .several }
            more = items
        }
        if let value = fields["eform"] {
            guard let form = value as? [String: Any], type.map(formTypes.contains) == true else { return .type }
            guard fields["signatureLevel"] as? String == "XAdES_BASELINE_B", fields["container"] as? String == "ASiC_E",
                  form["containerXmlns"] as? String == "http://data.gov.sk/def/container/xmldatacontainer+xml/1.1" else { return .profile }
            guard formName(fields["filename"], isDSigner: false) != nil else { return .name }
            guard let content = fields["content"] as? String, !content.isEmpty else { return .content }
            return nil
        }
        // Without its attributes nobody knows which schema the page used.
        if type == formTypes[1] { return .form }
        let items = [fields] + more
        guard items.allSatisfy({ item in kinds.contains { $0.sent == item["payloadMimeType"] as? String } }) else { return .type }
        guard fields["signatureLevel"] as? String == "XAdES_BASELINE_B", fields["container"] as? String == "ASiC_E" else { return .profile }
        for (index, item) in items.enumerated() {
            // A field that the phone does not know could change what gets signed.
            guard index == 0 || Set(item.keys).isSubset(of: ["filename", "content", "payloadMimeType"]) else { return .several }
            guard let (kind, _) = plain(item, main: index == 0) else { return .name }
            guard let content = item["content"] as? String, !content.isEmpty, content.utf8.starts(with: kind.encoded.utf8) else { return .content }
        }
        return nil
    }

    private static let formType = "application/vnd.gov.sk.xmldatacontainer+xml"
    private static let formTypes = ["application/xml;base64", formType + ";base64"]

    /// True when the app has to prepare the container of a form first.
    static func isForm(_ request: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: request)) as? [String: Any])?["eform"] is [String: Any]
    }

    /// "podanie.xml" becomes "podanie.xdcf", as on the Mac. D.Signer keeps ".xml", and eŽaloby looks for it.
    private static func formName(_ value: Any?, isDSigner: Bool) -> String? {
        guard var name = name(value, ["xml", "xdcf"]) else { return nil }
        guard isDSigner else {
            name = name.hasSuffix(".xml") ? name.replacingOccurrences(of: ".xml", with: ".xdcf") : name.contains(".xdcf") ? name : name + ".xdcf"
            return name.utf8.count <= 255 ? name : nil
        }
        let lower = name.lowercased()
        name.removeLast(lower.hasSuffix(".xml.xdcf") ? 9 : lower.hasSuffix(".xdcf") ? 5 : 4)
        return name.isEmpty ? nil : name + ".xml"
    }

    /// The name the Mac would give the file. Nil when the container or its XML could not carry it.
    private static func name(_ value: Any?, _ extensions: [String]) -> String? {
        // Scalars and bytes, because a combining mark hides a character from a search by characters.
        guard let last = (value as? String)?.unicodeScalars.split(separator: "/", omittingEmptySubsequences: false).last else { return nil }
        let name = String(last)
        if extensions.contains(where: { name.lowercased() == "." + $0 }) { return "document" + name.lowercased() }
        guard name.utf8.count <= 255, extensions.contains((name as NSString).pathExtension.lowercased()), Set(name.utf8).isDisjoint(with: "\\%".utf8),
              !name.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format || $0 == "\u{fffe}" || $0 == "\u{ffff}"
              }),
              // With a mark on it the container would leave such a character unescaped in its XML.
              !name.contains(where: { $0.unicodeScalars.count > 1 && !Set($0.unicodeScalars).isDisjoint(with: "<&\"".unicodeScalars) })
        else { return nil }
        return name
    }
}

/// The pages this build signs for. The manifest of the extension has its own list, and a mistake there
/// alone must not be enough.
enum PortalHosts {
    /// The app and the extension each read their own Info.plist.
    static var allowed: [String] { Bundle.main.object(forInfoDictionaryKey: "C7PortalHosts") as? [String] ?? [] }

    /// "*.slovensko.sk" stands for every subdomain, not for slovensko.sk itself.
    static func allows(_ host: String, in list: [String]) -> Bool {
        let host = host.lowercased()
        return list.contains { item in
            let item = item.lowercased()
            guard item.hasPrefix("*.") else { return host == item }
            return host.hasSuffix(item.dropFirst()) && host.count >= item.count
        }
    }
}
