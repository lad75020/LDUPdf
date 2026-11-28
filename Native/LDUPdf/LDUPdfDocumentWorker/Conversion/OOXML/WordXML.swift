import Foundation
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

/// A second, semantic parse after T056 has admitted the entire OPC package.
/// Expanded names prevent a foreign namespace/prefix alias from acquiring Word semantics.
nonisolated struct WordNode {
    let name: String
    let attributes: [String: String]
    var children: [WordNode] = []
    var text = ""

    func validate(_ allowedChildren: Set<String> = [], _ allowedAttributes: Set<String> = []) throws {
        guard children.allSatisfy({ allowedChildren.contains($0.name) }),
              Set(attributes.keys).isSubset(of: allowedAttributes),
              name == "w:t" || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WordAdapter.Failure.unsupportedLayout
        }
    }
    func ordered(_ names: [String]) throws {
        var previous = -1
        for child in children {
            guard let rank = names.firstIndex(of: child.name), rank >= previous else {
                throw WordAdapter.Failure.unsupportedLayout
            }
            previous = rank
        }
    }
    func one(_ name: String, required: Bool = false) throws -> WordNode? {
        let matches = children.filter { $0.name == name }
        guard matches.count <= 1, !required || matches.count == 1 else { throw WordAdapter.Failure.unsupportedLayout }
        return matches.first
    }
    func number(_ key: String) throws -> CGFloat {
        guard let value = attributes[key], !value.isEmpty, value.count <= 9,
              value.utf8.allSatisfy({ (48...57).contains($0) }), let number = Double(value), number.isFinite else {
            throw WordAdapter.Failure.unsupportedLayout
        }
        return CGFloat(number)
    }
}

private nonisolated final class WordXMLReader: NSObject, XMLParserDelegate {
    var stack: [WordNode] = []
    var root: WordNode?
    var prefixes: [String: [String]] = [:]
    var failure: (any Error)?
    var check: (() throws -> Void)?
    var count = 0
    var textBytes = 0
    var mappings = 0

    static func read(_ bytes: Data, check: () throws -> Void) throws -> WordNode {
        guard bytes.count <= 512 * 1024 else { throw WordAdapter.Failure.resourceLimit }
        let reader = WordXMLReader()
        let parser = XMLParser(data: bytes)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        let success = withoutActuallyEscaping(check) { scoped in
            reader.check = scoped
            defer { reader.check = nil }
            return parser.parse()
        }
        if let failure = reader.failure { throw failure }
        guard success, parser.parserError == nil, reader.stack.isEmpty, let root = reader.root else {
            throw WordAdapter.Failure.unsupportedLayout
        }
        try check()
        return root
    }
    private func step(_ parser: XMLParser) -> Bool {
        guard failure == nil else { return false }
        do { try check?(); return true } catch { failure = error; parser.abortParsing(); return false }
    }
    private func stop(_ parser: XMLParser, _ error: any Error = WordAdapter.Failure.unsupportedLayout) {
        if failure == nil { failure = error }
        parser.abortParsing()
    }
    private func expanded(_ local: String, uri: String) -> String? {
        let namespaces = ["w": WordAdapter.wordNS, "r": WordAdapter.officeNS,
                          "wp": WordAdapter.inlineNS, "a": WordAdapter.drawingNS,
                          "pic": WordAdapter.pictureNS, "xml": "http://www.w3.org/XML/1998/namespace"]
        guard let prefix = namespaces.first(where: { $0.value == uri })?.key else { return nil }
        return prefix + ":" + local
    }
    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        guard step(parser) else { return }
        mappings += 1
        guard mappings <= 4096 else { stop(parser, WordAdapter.Failure.resourceLimit); return }
        prefixes[prefix, default: []].append(namespaceURI)
    }
    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        guard step(parser) else { return }
        prefixes[prefix]?.removeLast()
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        guard step(parser) else { return }
        count += 1
        guard count <= 20_000, stack.count < 32, attributes.count <= 32 else { stop(parser, WordAdapter.Failure.resourceLimit); return }
        guard let name = expanded(elementName, uri: namespaceURI ?? "") else { stop(parser); return }
        var normalized: [String: String] = [:]
        for (key, value) in attributes {
            if key == "xmlns" || key.hasPrefix("xmlns:") { continue }
            guard value.utf8.count <= 256 else { stop(parser, WordAdapter.Failure.resourceLimit); return }
            let pieces = key.split(separator: ":", maxSplits: 1)
            let attribute: String
            if pieces.count == 1 { attribute = key }
            else {
                let prefix = String(pieces[0])
                let uri = prefix == "xml" ? "http://www.w3.org/XML/1998/namespace" : prefixes[prefix]?.last ?? ""
                guard let expanded = expanded(String(pieces[1]), uri: uri) else { stop(parser); return }
                attribute = expanded
            }
            guard normalized.updateValue(value, forKey: attribute) == nil else { stop(parser); return }
        }
        stack.append(.init(name: name, attributes: normalized))
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard step(parser), let node = stack.popLast() else { return }
        if stack.isEmpty {
            guard root == nil else { stop(parser); return }; root = node
        } else { stack[stack.count - 1].children.append(node) }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard step(parser), !stack.isEmpty else { return }
        textBytes += string.utf8.count
        guard textBytes <= 128 * 1024 else { stop(parser, WordAdapter.Failure.resourceLimit); return }
        stack[stack.count - 1].text += string
    }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { stop(parser) }
    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) { stop(parser) }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { stop(parser); return nil }
}

nonisolated enum WordXML {
    static func read(_ bytes: Data, check: () throws -> Void) throws -> WordNode { try WordXMLReader.read(bytes, check: check) }
    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
