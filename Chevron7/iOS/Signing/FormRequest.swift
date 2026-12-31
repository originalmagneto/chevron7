import Foundation

/// A page's request to sign one electronic form, in the two shapes `ditec.js` sends. A field that the phone does not
/// know is refused, never ignored: it could change what the person signs.
struct FormRequest: Sendable {
    enum Payload: Sendable {
        /// A finished container. The page's schema and stylesheet serve only when nobody else has them.
        case finished(Data, schema: Data?, stylesheet: Data?)
        case xml(FormContainer.Parts)
    }
    enum Failure: Error, Equatable { case several, profile, content, field(String) }

    let requestID, filename: String
    let payload: Payload
    /// The layout of D.Signer writes both next to the form.
    let objectDescription, objectIdentifier: String?

    private static let fields: Set = ["requestID", "filename", "content", "payloadMimeType", "signatureLevel", "container", "attachments", "eform"]
    private static let formFields: Set = [
        "containerXmlns", "schema", "transformation", "identifier", "schemaIdentifier", "transformationIdentifier", "transformationLanguage",
        "transformationMediaDestinationTypeDescription", "transformationTargetEnvironment", "embedUsedSchemas", "autoLoadEform", "fsFormID",
        "packaging", "objectDescription", "objectIdentifier"]

    init(request: Data) throws {
        guard let fields = try? JSONSerialization.jsonObject(with: request) as? [String: Any], let form = fields["eform"] as? [String: Any]
        else { throw Failure.content }
        if let unknown = Set(fields.keys).subtracting(Self.fields).union(Set(form.keys).subtracting(Self.formFields)).min() { throw Failure.field(unknown) }
        if let more = fields["attachments"], !(more is NSNull), (more as? [Any])?.isEmpty != true { throw Failure.several }
        guard fields["signatureLevel"] as? String == "XAdES_BASELINE_B", fields["container"] as? String == "ASiC_E",
              form["packaging"] as? String == "ENVELOPING", form["containerXmlns"] as? String == FormContainer.space else { throw Failure.profile }
        /// Nil when the page left it out, sent null or an empty text.
        func text(_ name: String) throws -> String? {
            guard let value = form[name], !(value is NSNull) else { return nil }
            guard let text = value as? String else { throw Failure.field(name) }
            return text.isEmpty ? nil : text
        }
        func flag(_ name: String) throws -> Bool {
            guard let value = form[name], !(value is NSNull) else { return false }
            guard let flag = value as? Bool else { throw Failure.field(name) }
            return flag
        }
        // The Mac would look the form up by itself or in a list of tax forms. No page of the extension asks for it.
        if try flag("autoLoadEform") { throw Failure.field("autoLoadEform") }
        if try text("fsFormID") != nil { throw Failure.field("fsFormID") }
        guard let content = (fields["content"] as? String).flatMap({ Data(base64Encoded: $0) }), !content.isEmpty,
              content.count <= DocumentInput.maxBytes else { throw Failure.content }
        let schema = try text("schema").map { Data($0.utf8) }, stylesheet = try text("transformation").map { Data($0.utf8) }

        switch fields["payloadMimeType"] as? String {
        case "application/vnd.gov.sk.xmldatacontainer+xml;base64":
            payload = .finished(content, schema: schema, stylesheet: stylesheet)
        case "application/xml;base64":
            guard let schema, let stylesheet, let identifier = try text("identifier") else { throw Failure.content }
            payload = .xml(FormContainer.Parts(
                xml: content, schema: schema, stylesheet: stylesheet, identifier: identifier, schemaIdentifier: try text("schemaIdentifier"),
                stylesheetIdentifier: try text("transformationIdentifier"), language: try text("transformationLanguage"),
                destination: try text("transformationMediaDestinationTypeDescription"), target: try text("transformationTargetEnvironment"),
                embedded: try flag("embedUsedSchemas")))
        default: throw Failure.profile
        }
        requestID = fields["requestID"] as? String ?? ""
        filename = fields["filename"] as? String ?? ""
        objectDescription = try text("objectDescription")
        objectIdentifier = try text("objectIdentifier")
    }
}
