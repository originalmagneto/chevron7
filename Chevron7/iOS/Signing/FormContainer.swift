import CryptoKit
import Foundation
import libxml2

/// An electronic form in the state's XML Data Container 1.1. The phone builds one from the form's XML as the
/// desktop engine does (`XDCBuilder`, `EFormAttributes`), or takes a finished one and keeps every byte of it.
struct FormContainer: Sendable {
    /// What a page sends with the XML of a form.
    struct Parts: Sendable {
        var xml, schema, stylesheet: Data
        var identifier: String
        var schemaIdentifier, stylesheetIdentifier, language, destination, target: String?
        /// The schemas go inside. Otherwise the container only names them and carries their digests.
        var embedded: Bool
    }

    enum Schemas: Sendable {
        case embedded(schema: Data, stylesheet: Data)
        /// SHA-256 over the canonical form, in Base64.
        case referenced(schema: String, stylesheet: String)
    }

    enum Failure: Error, Equatable { case xml, identifier, output, container }

    /// The file that is signed.
    let data: Data
    /// The form alone, canonical. This is what the schema checks and the stylesheet draws.
    let form: Data
    let identifier: String?
    let schemas: Schemas

    static let space = "http://data.gov.sk/def/container/xmldatacontainer+xml/1.1"
    private static let inclusive = "http://www.w3.org/TR/2001/REC-xml-c14n-20010315"
    private static let sha256 = "urn:oid:2.16.840.1.101.3.4.2.1"
    private static let transform = "http://www.w3.org/1999/XSL/Transform"
    private static let keep = SignedXML.Method.inclusive(comments: true)

    /// A finished container, signed as it is.
    init(finished data: Data) throws {
        let xml = try Self.parse(data)
        func one(_ node: SignedXML.Node, _ name: String) throws -> SignedXML.Node {
            guard let found = SignedXML.child(node, name, Self.space) else { throw Failure.container }
            return found
        }
        /// The only element inside. Text beside it would be signed, but neither checked nor shown.
        func content(_ node: SignedXML.Node) throws -> Data {
            let inside = SignedXML.children(node)
            guard inside.count == 1, Self.isBare(node) else { throw Failure.container }
            return try xml.canonical(inside[0], Self.keep)
        }
        guard SignedXML.matches(xml.root, "XMLDataContainer", Self.space), Self.isBare(xml.root),
              SignedXML.children(xml.root).count == 2 else { throw Failure.container }
        let body = try one(xml.root, "XMLData")
        form = try content(body)
        identifier = SignedXML.attribute(body, "Identifier").flatMap { $0.isEmpty ? nil : $0 }
        if let used = SignedXML.child(xml.root, "UsedSchemasEmbedded", Self.space) {
            schemas = .embedded(schema: try content(one(used, "UsedXSDEmbedded")), stylesheet: try content(one(used, "UsedPresentationSchemaEmbedded")))
        } else {
            let used = try one(xml.root, "UsedSchemasReferenced")
            func digest(_ name: String) throws -> String {
                guard let value = SignedXML.attribute(try one(used, name), "DigestValue"), !value.isEmpty else { throw Failure.container }
                return value
            }
            schemas = .referenced(schema: try digest("UsedXSDReference"), stylesheet: try digest("UsedPresentationSchemaReference"))
        }
        self.data = data
    }

    /// A new container around the XML of a form.
    init(_ parts: Parts) throws {
        let form = try Self.parse(parts.xml), schema = try Self.parse(parts.schema), stylesheet = try Self.parse(parts.stylesheet)
        // The Mac takes the two last parts for the addresses of the schemas, and the last one for the version.
        let path = parts.identifier.components(separatedBy: "/")
        guard path.count > 1, let version = path.last, !version.isEmpty, !path[path.count - 2].isEmpty else { throw Failure.identifier }
        let address = "http://schemas.gov.sk/form/" + path[path.count - 2] + "/" + version
        let embedded = parts.embedded || Self.isCompanyRegister(parts.identifier)
        let media = [("ContentType", "application/xslt+xml"), ("MediaDestinationTypeDescription", try parts.destination ?? Self.output(of: stylesheet)),
                     ("Language", parts.language ?? "sk")] + (parts.target.map { [("TargetEnvironment", $0)] } ?? [])

        func element(_ name: String, _ attributes: [(String, String)], _ content: String) throws -> String {
            try "<xdc:\(name)" + attributes.map { " \($0.0)=\"\(try Self.escaped($0.1))\"" }.joined() + ">" + content + "</xdc:\(name)>"
        }
        func text(_ xml: SignedXML) throws -> String { String(decoding: try xml.canonical(xml.root, Self.keep), as: UTF8.self) }
        let used: String
        if embedded {
            used = try element("UsedSchemasEmbedded", [], element("UsedXSDEmbedded", [], text(schema))
                + element("UsedPresentationSchemaEmbedded", media, text(stylesheet)))
        } else {
            func digests(_ xml: SignedXML) throws -> [(String, String)] {
                [("TransformAlgorithm", Self.inclusive), ("DigestMethod", Self.sha256), ("DigestValue", try Self.digest(xml))]
            }
            used = try element("UsedSchemasReferenced", [],
                element("UsedXSDReference", digests(schema), Self.escaped(parts.schemaIdentifier ?? address + "/form.xsd"))
                + element("UsedPresentationSchemaReference", digests(stylesheet) + media, Self.escaped(parts.stylesheetIdentifier ?? address + "/form.xslt")))
        }
        let isVersion = version.utf8.allSatisfy { "v0123456789.".utf8.contains($0) }
        let body = try element("XMLData", [("ContentType", "application/xml; charset=UTF-8"), ("Identifier", parts.identifier)]
            + (embedded ? [] : [("Version", isVersion ? version : "1.0")]), text(form))
        let result = try element("XMLDataContainer", [("xmlns:xdc", Self.space)], body + used)
        // Read back like a container of somebody else. The form in it must still be the one that came.
        try self.init(finished: Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>" + result).utf8))
        guard let again = try? Self.parse(self.form), try again.canonical(again.root, .exclusive(comments: true, prefixes: []))
                == form.canonical(form.root, .exclusive(comments: true, prefixes: [])) else { throw Failure.container }
    }

    /// Whether these are the schemas the container means. The digest is always the one the Mac computes, whatever
    /// algorithm the container claims.
    func matches(schema: Data, stylesheet: Data) throws -> Bool {
        let (schema, stylesheet) = (try Self.parse(schema), try Self.parse(stylesheet))
        switch schemas {
        case .embedded(let ownSchema, let ownStylesheet):
            return try Self.inside(schema) == ownSchema && Self.inside(stylesheet) == ownStylesheet
        case .referenced(let ownSchema, let ownStylesheet):
            return try Self.digest(schema) == ownSchema && Self.digest(stylesheet) == ownStylesheet
        }
    }

    // MARK: Parts

    private static func parse(_ data: Data) throws -> SignedXML {
        // The page's text is UTF-8 whatever the file declares, as on the Mac.
        guard String(data: data, encoding: .utf8) != nil, let xml = try? SignedXML(data, encoding: "UTF-8") else { throw Failure.xml }
        return xml
    }

    /// The digest by which a container names a schema or a stylesheet.
    static func digest(of file: Data) throws -> String { try digest(parse(file)) }

    private static func digest(_ xml: SignedXML) throws -> String {
        Data(SHA256.hash(data: try xml.canonical(nil, .inclusive(comments: false)))).base64EncodedString()
    }

    /// The canonical form a file has inside a container, where it inherits the container's namespace and nothing else.
    private static func inside(_ xml: SignedXML) throws -> Data {
        let text = String(decoding: try xml.canonical(xml.root, keep), as: UTF8.self)
        let wrapped = try parse(Data("<xdc:XMLDataContainer xmlns:xdc=\"\(space)\">\(text)</xdc:XMLDataContainer>".utf8))
        guard let node = SignedXML.children(wrapped.root).first else { throw Failure.container }
        return try wrapped.canonical(node, keep)
    }

    /// No text beside the elements, only white space.
    private static func isBare(_ node: SignedXML.Node) -> Bool {
        var next = node.pointee.children
        while let current = next {
            switch current.pointee.type {
            case XML_ELEMENT_NODE, XML_COMMENT_NODE, XML_PI_NODE: break
            case XML_TEXT_NODE, XML_CDATA_SECTION_NODE:
                guard let content = current.pointee.content,
                      String(cString: content).utf8.allSatisfy({ [0x20, 0x09, 0x0a, 0x0d].contains($0) }) else { return false }
            default: return false
            }
            next = current.pointee.next
        }
        return true
    }

    static func output(ofFile file: Data) throws -> String { try output(of: parse(file)) }

    /// The Mac looks for the first `xsl:output` anywhere in the stylesheet.
    private static func output(of stylesheet: SignedXML) throws -> String {
        guard let output = SignedXML.descendants(stylesheet.root, "output", transform).first else { throw Failure.output }
        switch SignedXML.attribute(output, "method") {
        case "html": return "HTML"
        case "text": return "TXT"
        case "xml" where SignedXML.attribute(output, "doctype-system") == "http://www.w3.org/TR/xhtml1/DTD/xhtml1-strict.dtd": return "XHTML"
        default: throw Failure.output
        }
    }

    /// The company register wants its schemas inside.
    static func isCompanyRegister(_ identifier: String) -> Bool {
        ["http://eformulare.justice.sk/", "https://eformulare.justice.sk/", "http://www.justice.gov.sk/", "https://www.justice.gov.sk/"]
            .contains { identifier.hasPrefix($0) }
    }

    private static func escaped(_ text: String) throws -> String {
        guard !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0 == "\u{fffe}" || $0 == "\u{ffff}" })
        else { throw Failure.identifier }
        // By scalars, because a combining mark hides a character from a search by characters.
        return text.unicodeScalars.reduce(into: "") { result, scalar in
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default: result.unicodeScalars.append(scalar)
            }
        }
    }
}
