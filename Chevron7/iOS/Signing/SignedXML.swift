import Foundation
import libxml2

/// Offline XML that keeps node identity for canonical output. Document types are refused,
/// so nothing can be expanded or fetched. Not shared between tasks.
final class SignedXML {
    typealias Node = xmlNodePtr
    enum Failure: Error { case invalid }
    enum Method {
        case inclusive(comments: Bool), inclusive11(comments: Bool)
        case exclusive(comments: Bool, prefixes: [String])
    }

    private let document: xmlDocPtr
    let root: Node

    /// `encoding` replaces the one the file declares. A page sends its XML as UTF-8 text and may keep an older declaration.
    init(_ data: Data, encoding: String? = nil) throws {
        guard (1...8 * 1024 * 1024).contains(data.count), data.range(of: Data("<!DOCTYPE".utf8)) == nil else { throw Failure.invalid }
        let options = Int32(XML_PARSE_NONET.rawValue | XML_PARSE_NOERROR.rawValue | XML_PARSE_NOWARNING.rawValue)
        let parsed = data.withUnsafeBytes {
            xmlReadMemory($0.bindMemory(to: CChar.self).baseAddress, Int32(data.count), nil, encoding, options)
        }
        guard let parsed else { throw Failure.invalid }
        guard parsed.pointee.intSubset == nil, parsed.pointee.extSubset == nil,
              let top = xmlDocGetRootElement(parsed) else {
            xmlFreeDoc(parsed)
            throw Failure.invalid
        }
        document = parsed
        root = top
    }

    deinit { xmlFreeDoc(document) }

    static func matches(_ node: Node, _ name: String, _ space: String) -> Bool {
        guard node.pointee.type == XML_ELEMENT_NODE, let ns = node.pointee.ns, let href = ns.pointee.href else { return false }
        return String(cString: node.pointee.name) == name && String(cString: href) == space
    }

    static func children(_ node: Node) -> [Node] {
        var result: [Node] = [], next = node.pointee.children
        while let current = next {
            if current.pointee.type == XML_ELEMENT_NODE { result.append(current) }
            next = current.pointee.next
        }
        return result
    }

    static func children(_ node: Node, _ name: String, _ space: String) -> [Node] {
        children(node).filter { matches($0, name, space) }
    }

    /// The only child of this name. Two are as unusable as none.
    static func child(_ node: Node, _ name: String, _ space: String) -> Node? {
        let found = children(node, name, space)
        return found.count == 1 ? found[0] : nil
    }

    static func text(_ node: Node) -> String {
        guard let buffer = xmlBufferCreate() else { return "" }
        defer { xmlBufferFree(buffer) }
        guard xmlNodeBufGetContent(buffer, node) == 0, let bytes = xmlBufferContent(buffer) else { return "" }
        return String(cString: bytes)
    }

    /// Every element of this name below the node, in the order of the document.
    static func descendants(_ node: Node, _ name: String, _ space: String) -> [Node] {
        children(node).flatMap { (matches($0, name, space) ? [$0] : []) + descendants($0, name, space) }
    }

    static func attribute(_ node: Node, _ name: String, _ space: String? = nil) -> String? {
        var next = node.pointee.properties
        while let current = next {
            if current.pointee.ns.map({ String(cString: $0.pointee.href) }) == space, String(cString: current.pointee.name) == name {
                return UnsafeMutableRawPointer(current).assumingMemoryBound(to: xmlNode.self).withMemoryRebound(to: xmlNode.self, capacity: 1, text)
            }
            next = current.pointee.next
        }
        return nil
    }

    /// Nil unless exactly one element in the whole document carries this Id.
    func element(id: String) -> Node? {
        var found: [Node] = [], pending = [root]
        while let node = pending.popLast() {
            if Self.attribute(node, "Id") == id { found.append(node) }
            pending += Self.children(node)
        }
        return found.count == 1 ? found[0] : nil
    }

    static func contains(_ ancestor: Node, _ node: Node) -> Bool {
        var next: Node? = node
        while let current = next {
            if current == ancestor { return true }
            next = current.pointee.parent
        }
        return false
    }

    /// Canonical form of one element with everything below it, or of the whole document.
    func canonical(_ node: Node?, _ method: Method) throws -> Data {
        guard let output = xmlAllocOutputBuffer(nil) else { throw Failure.invalid }
        defer { xmlOutputBufferClose(output) }
        let mode: xmlC14NMode, comments: Bool, prefixes: [String]
        switch method {
        case .inclusive(let keep): (mode, comments, prefixes) = (XML_C14N_1_0, keep, [])
        case .inclusive11(let keep): (mode, comments, prefixes) = (XML_C14N_1_1, keep, [])
        case .exclusive(let keep, let list): (mode, comments, prefixes) = (XML_C14N_EXCLUSIVE_1_0, keep, list)
        }
        var names: [UnsafeMutablePointer<xmlChar>?] = prefixes.map { xmlStrdup($0) }
        defer { names.forEach { free($0) } }
        names.append(nil)
        let visible: xmlC14NIsVisibleCallback = { root, node, parent in
            guard let root else { return 1 }
            // A namespace is no node of the tree. It belongs to the element that is being written.
            var next = node?.pointee.type == XML_NAMESPACE_DECL ? parent : node
            while let current = next {
                if UnsafeMutableRawPointer(current) == root { return 1 }
                next = current.pointee.parent
            }
            return 0
        }
        let status = names.withUnsafeMutableBufferPointer {
            xmlC14NExecute(document, visible, node.map { UnsafeMutableRawPointer($0) }, Int32(mode.rawValue),
                           prefixes.isEmpty ? nil : $0.baseAddress, comments ? 1 : 0, output)
        }
        guard status >= 0, let bytes = xmlOutputBufferGetContent(output) else { throw Failure.invalid }
        return Data(bytes: bytes, count: xmlOutputBufferGetSize(output))
    }
}
