import Foundation
import libxml2

/// Checks a form with its schema before anybody sees it. Nothing is loaded: a schema that needs another file is refused, as on the Mac.
enum FormSchema {
    enum Failure: Error, Equatable { case schema, form }

    private static func dropLocations(_ node: SignedXML.Node) {
        for name in ["schemaLocation", "noNamespaceSchemaLocation"] {
            if let found = xmlHasNsProp(node, name, "http://www.w3.org/2001/XMLSchema-instance") { xmlRemoveProp(found) }
        }
        SignedXML.children(node).forEach(dropLocations)
    }

    static func check(form: Data, schema: Data) throws {
        let space = "http://www.w3.org/2001/XMLSchema"
        guard let rules = try? SignedXML(schema, encoding: "UTF-8"), SignedXML.matches(rules.root, "schema", space),
              !SignedXML.children(rules.root).contains(where: { node in
                  ["include", "import", "redefine", "override"].contains { SignedXML.matches(node, $0, space) }
                      && SignedXML.attribute(node, "schemaLocation") != nil
              }) else { throw Failure.schema }
        guard let xml = try? SignedXML(form, encoding: "UTF-8") else { throw Failure.form }
        // The form may name a schema of its own, and the library would go and read it.
        dropLocations(xml.root)
        // The library reads the two documents and leaves them to their owners.
        try withExtendedLifetime((rules, xml)) {
            guard let parser = xmlSchemaNewDocParserCtxt(rules.root.pointee.doc) else { throw Failure.schema }
            defer { xmlSchemaFreeParserCtxt(parser) }
            xmlSchemaSetParserStructuredErrors(parser, { _, _ in }, nil)
            guard let compiled = xmlSchemaParse(parser) else { throw Failure.schema }
            defer { xmlSchemaFree(compiled) }
            guard let context = xmlSchemaNewValidCtxt(compiled) else { throw Failure.schema }
            defer { xmlSchemaFreeValidCtxt(context) }
            xmlSchemaSetValidStructuredErrors(context, { _, _ in }, nil)
            guard xmlSchemaValidateDoc(context, xml.root.pointee.doc) == 0 else { throw Failure.form }
        }
    }
}
