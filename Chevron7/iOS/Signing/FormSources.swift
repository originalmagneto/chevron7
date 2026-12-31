import Foundation
import libxml2

/// Whose schema and stylesheet a form is checked and drawn with. The same choice as on the Mac (`EFormResourcesBuilder`),
/// except that the phone has no store of tax forms: there the page's files have to match the digest in the container.
struct FormSources: Sendable {
    typealias Load = @Sendable (URL) async throws -> Data
    enum Failure: Error, Equatable {
        /// The state's server has no such form, or did not answer.
        case unavailable
        /// The files are not the ones the container was made for.
        case mismatch
        case missing
    }
    /// Who says how the form looks. With `page` nothing else confirms it, and the person has to know.
    enum Origin: Equatable, Sendable { case container, official, page }
    struct Ready: Sendable {
        let container: FormContainer
        let schema, stylesheet: Data
        let origin: Origin
    }

    let load: Load

    func prepare(_ payload: FormRequest.Payload) async throws -> Ready {
        switch payload {
        case .finished(let data, let schema, let stylesheet): try await finished(FormContainer(finished: data), schema, stylesheet)
        case .xml(let parts): try await built(parts)
        }
    }

    private func finished(_ container: FormContainer, _ schema: Data?, _ stylesheet: Data?) async throws -> Ready {
        switch container.schemas {
        case .embedded(let schema, let stylesheet):
            return Ready(container: container, schema: schema, stylesheet: stylesheet, origin: .container)
        case .referenced(let schemaDigest, let stylesheetDigest):
            if let address = container.identifier, let form = try Self.official(address.replacingOccurrences(of: "/form.xsd", with: "")) {
                for entry in try await entries(form) {
                    guard let file = try? await get(form, entry.path), try FormContainer.digest(of: file) == stylesheetDigest else { continue }
                    let schema = try await get(form, "schema.xsd")
                    guard try FormContainer.digest(of: schema) == schemaDigest else { throw Failure.mismatch }
                    return Ready(container: container, schema: schema, stylesheet: file, origin: .official)
                }
                throw Failure.mismatch
            }
            guard let schema, let stylesheet else { throw Failure.missing }
            guard try container.matches(schema: schema, stylesheet: stylesheet) else { throw Failure.mismatch }
            return Ready(container: container, schema: schema, stylesheet: stylesheet, origin: .page)
        }
    }

    private func built(_ page: FormContainer.Parts) async throws -> Ready {
        var parts = page
        var origin = Origin.page
        // With schemas only referenced the Mac takes the page's files, too.
        if page.embedded, let address = try Self.address(of: page.xml) {
            if FormContainer.isCompanyRegister(address) {
                // The real address follows the space in these forms.
                let file = address.replacingOccurrences(of: "http://www.justice.gov.sk/Forms ", with: "")
                parts.schema = try await load(Self.register(file))
                parts.stylesheet = try await load(Self.register(file.replacingOccurrences(of: ".xsd", with: ".xslt")))
                parts.identifier = "http://www.justice.gov.sk/Forms"
                (parts.schemaIdentifier, parts.stylesheetIdentifier, parts.language, parts.destination, parts.target) = (nil, nil, nil, nil, nil)
                origin = .official
            } else if let form = try Self.official(address) {
                guard let entry = Self.select(try await entries(form), destination: page.destination, language: page.language, target: page.target)
                else { throw Failure.unavailable }
                parts.stylesheet = try await get(form, entry.path)
                parts.schema = try await get(form, "schema.xsd")
                parts.identifier = "http://data.gov.sk/doc/eform/" + form
                (parts.language, parts.destination, parts.target) = (entry.language, entry.destination, entry.target)
                origin = .official
            }
        }
        return Ready(container: try FormContainer(parts), schema: parts.schema, stylesheet: parts.stylesheet, origin: origin)
    }

    // MARK: The state's store of forms

    struct Entry: Equatable, Sendable {
        var path: String
        var language, destination, target: String?
        var purpose: String
    }

    private static let store = "https://www.slovensko.sk/static/eform/dataset/"

    /// "App.GeneralAgenda/1.9" from the address of a form the state publishes. Nil for every other form.
    static func official(_ address: String) throws -> String? {
        guard ["http://schemas.gov.sk/form/", "http://data.gov.sk/doc/eform/", "https://data.gov.sk/id/egov/eform/"].contains(where: address.hasPrefix)
        else { return nil }
        let parts = address.components(separatedBy: "/").suffix(2)
        // It becomes a part of an address.
        guard parts.allSatisfy(isPlain) else { throw Failure.unavailable }
        return parts.joined(separator: "/")
    }

    private static func isPlain(_ part: String) -> Bool {
        !part.isEmpty && part != "." && part != ".." && part.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "._-".utf8.contains($0)
        }
    }

    private func get(_ form: String, _ path: String) async throws -> Data {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")
        guard !path.hasPrefix("/"), !path.components(separatedBy: "/").contains(".."),
              let path = path.addingPercentEncoding(withAllowedCharacters: allowed), let url = URL(string: Self.store + form + "/" + path)
        else { throw Failure.unavailable }
        return try await load(url)
    }

    private func entries(_ form: String) async throws -> [Entry] {
        guard let xml = try? SignedXML(try await get(form, "META-INF/manifest.xml")) else { throw Failure.unavailable }
        var found: [Entry] = []
        for node in SignedXML.descendants(xml.root, "file-entry", "urn:manifest:1.0") {
            guard var entry = Self.entry(node) else { continue }
            if entry.destination == nil {
                // Only the stylesheet itself says what it writes.
                guard let file = try? await get(form, entry.path), let output = try? FormContainer.output(ofFile: file) else { continue }
                entry.destination = output
            }
            found.append(entry)
        }
        return found
    }

    /// One file of the manifest, when it is a stylesheet for looking or signing.
    static func entry(_ node: SignedXML.Node) -> Entry? {
        func value(_ name: String) -> String? { SignedXML.attribute(node, name).flatMap { $0.isEmpty ? nil : $0 } }
        guard let path = value("full-path")?.replacingOccurrences(of: "\\", with: "/") else { return nil }
        let purpose: String
        if let named = value("media-destination") {
            guard let type = value("media-type"), ["sign", "x-xslt-ro", "view"].contains(where: named.contains) else { return nil }
            let isXML = ["text/xml", "application/xml"].contains(type) && (path.hasSuffix(".xsl") || path.hasSuffix(".xslt"))
            guard ["application/xslt+xml", "text/xsl"].contains(type) || isXML else { return nil }
            purpose = named
        } else {
            guard path.hasSuffix(".sb.xslt") || path.hasSuffix(".html.xslt") else { return nil }
            purpose = path.contains(".sb.xslt") ? "sign" : "view"
        }
        let described = value("media-destination-type-description").flatMap { ["HTML", "XHTML", "TXT"].contains($0) ? $0 : nil }
        let typed = value("media-destination-type").flatMap { ["text/plain": "TXT", "text/html": "HTML", "application/xhtml+xml": "XHTML"][$0] }
        return Entry(path: path, language: value("media-language"), destination: described ?? typed, target: value("target-environment"), purpose: purpose)
    }

    /// The order of `selectXslt` on the Mac. A different choice would be a different signed file.
    static func select(_ entries: [Entry], destination: String?, language: String?, target: String?) -> Entry? {
        var entries = entries
        if let destination { entries.removeAll { $0.destination != destination } }
        if let language { entries.removeAll { $0.language?.lowercased() != language.lowercased() } }
        func prefer(_ wanted: (Entry) -> Bool) {
            let kept = entries.filter(wanted)
            if !kept.isEmpty { entries = kept }
        }
        prefer { $0.purpose == "sign" }
        prefer { $0.destination == "HTML" || $0.destination == "XHTML" }
        prefer { $0.purpose == "view" }
        prefer { $0.destination == "XHTML" }
        prefer { $0.language == "sk" }
        prefer { $0.language == "en" }
        if let target { prefer { $0.target == target } }
        return entries.first
    }

    // MARK: The company register

    /// Only HTTPS, also where the form says HTTP.
    private static func register(_ address: String) throws -> URL {
        guard FormContainer.isCompanyRegister(address), !address.contains(".."),
              let url = URL(string: address.hasPrefix("http://") ? "https://" + address.dropFirst(7) : address) else { throw Failure.unavailable }
        return url
    }

    // MARK: Which form it is

    /// The address by which the XML names its form, read in the order of the Mac (`getNamespaceFromEformXml`).
    static func address(of form: Data) throws -> String? {
        guard let xml = try? SignedXML(form, encoding: "UTF-8") else { throw FormContainer.Failure.xml }
        var spaces: [String] = [], next = xml.root.pointee.nsDef
        while let space = next {
            if space.pointee.prefix == nil, let href = space.pointee.href { spaces.append(String(cString: href)) }
            next = space.pointee.next
        }
        if let href = xml.root.pointee.ns?.pointee.href { spaces.append(String(cString: href)) }
        // Never the name of the ministry, which says nothing about the form.
        if let space = spaces.first(where: { !$0.contains("justice.gov.sk") }) { return space }
        if let location = SignedXML.attribute(xml.root, "schemaLocation", "http://www.w3.org/2001/XMLSchema-instance") { return location }

        var before = xml.root.pointee.prev, instructions: [String] = []
        while let node = before {
            if node.pointee.type == XML_PI_NODE, String(cString: node.pointee.name) == "xml-stylesheet", let content = node.pointee.content {
                instructions.insert(String(cString: content), at: 0)
            }
            before = node.pointee.prev
        }
        for word in instructions.flatMap({ $0.split(whereSeparator: \.isWhitespace) }) {
            let pair = word.split(separator: "=", omittingEmptySubsequences: false)
            if pair.count == 2, pair[0] == "href" {
                return pair[1].replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: ".xslt", with: ".xsd")
            }
        }
        return nil
    }
}

/// The only network access of forms: blank schemas and stylesheets from the state's servers. The server learns the
/// address of the device and which form it is, never what is in it. Nothing is kept.
enum FormDownload {
    static let hosts: Set = ["www.slovensko.sk", "eformulare.justice.sk", "www.justice.gov.sk"]
    static let limit = 4 * 1024 * 1024

    private final class Direct: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func allows(_ url: URL) -> Bool {
        url.scheme == "https" && url.host.map(hosts.contains) == true && (url.port ?? 443) == 443 && url.user == nil && url.password == nil
    }

    static let load: FormSources.Load = { url in
        guard allows(url) else { throw FormSources.Failure.unavailable }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: Direct(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, result) = try await session.bytes(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            guard let response = result as? HTTPURLResponse, response.statusCode == 200, response.url == url,
                  response.expectedContentLength <= limit else { throw FormSources.Failure.unavailable }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw FormSources.Failure.unavailable }
                data.append(byte)
            }
            // The portal answers with a page about an outage, with status 200.
            guard data.range(of: Data("<!DOCTYPE html".utf8)) == nil, data.range(of: Data("<html>".utf8), in: 0..<min(data.count, 512)) == nil
            else { throw FormSources.Failure.unavailable }
            return data
        } catch is CancellationError { throw CancellationError() } catch { throw FormSources.Failure.unavailable }
    }
}
