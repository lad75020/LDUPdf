import Foundation

nonisolated struct ExcelNode {
    let name: String
    let attributes: [String: String]
    var children: [ExcelNode] = []
    var text = ""

    func validate(_ children: Set<String> = [], _ attributes: Set<String> = [], text: Bool = false) throws {
        guard self.children.allSatisfy({ children.contains($0.name) }),
              Set(self.attributes.keys).isSubset(of: attributes),
              text || self.text.utf8.allSatisfy({ [9, 10, 13, 32].contains($0) }) else {
            throw ExcelAdapter.Failure.unsupportedWorkbook
        }
    }

    func one(_ name: String, required: Bool = false) throws -> ExcelNode? {
        let matches = children.filter { $0.name == name }
        guard matches.count <= 1, !required || !matches.isEmpty else { throw ExcelAdapter.Failure.unsupportedWorkbook }
        return matches.first
    }

    func require(_ name: String) throws -> ExcelNode {
        guard let child = try one(name, required: true) else { throw ExcelAdapter.Failure.unsupportedWorkbook }
        return child
    }

    func index(_ key: String, default fallback: Int? = nil) throws -> Int {
        if let value = attributes[key], let index = ExcelXML.unsigned(value) { return index }
        if attributes[key] == nil, let fallback { return fallback }
        throw ExcelAdapter.Failure.unsupportedWorkbook
    }

    func validateCount() throws {
        if attributes["count"] != nil, try index("count") != children.count {
            throw ExcelAdapter.Failure.unsupportedWorkbook
        }
    }
}

/// Semantic parse of parts already admitted by T056's full package check.
nonisolated final class ExcelXML: NSObject, XMLParserDelegate {
    static let namespace = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private var stack: [ExcelNode] = []
    private var root: ExcelNode?
    private var prefixes: [String: [String]] = [:]
    private var failure: (any Error)?
    private var check: (() throws -> Void)?
    private var nodes = 0
    private var textBytes = 0

    static func unsigned(_ value: String) -> Int? {
        guard (1...9).contains(value.utf8.count), value.utf8.allSatisfy({ (48...57).contains($0) }),
              value == "0" || value.first != "0" else { return nil }
        return Int(value)
    }

    static func read(_ data: Data, check: () throws -> Void) throws -> ExcelNode {
        try check()
        guard data.count <= 512 * 1024 else { throw ExcelAdapter.Failure.resourceLimit }
        let reader = ExcelXML()
        let parser = XMLParser(data: data)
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
            throw ExcelAdapter.Failure.unsupportedWorkbook
        }
        try check()
        return root
    }

    private func step(_ parser: XMLParser) -> Bool {
        guard failure == nil else { return false }
        do { try check?(); return true }
        catch { refuse(parser, error); return false }
    }

    private func refuse(_ parser: XMLParser, _ error: any Error = ExcelAdapter.Failure.unsupportedWorkbook) {
        if failure == nil { failure = error }
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        guard step(parser) else { return }
        prefixes[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        guard step(parser) else { return }
        prefixes[prefix]?.removeLast()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard step(parser) else { return }
        nodes += 1
        guard nodes <= 20_000, stack.count < 16, attributes.count <= 16 else {
            refuse(parser, ExcelAdapter.Failure.resourceLimit)
            return
        }
        guard namespaceURI == Self.namespace else { refuse(parser); return }
        var normalized: [String: String] = [:]
        for (key, value) in attributes {
            if key == "xmlns" || key.hasPrefix("xmlns:") { continue }
            guard value.utf8.count <= 256 else { refuse(parser, ExcelAdapter.Failure.resourceLimit); return }
            let keyParts = key.split(separator: ":", maxSplits: 1)
            let name: String
            if keyParts.count == 1 { name = key }
            else if key == "xml:space" { name = key }
            else if prefixes[String(keyParts[0])]?.last == Self.office, keyParts[1] == "id" { name = "r:id" }
            else { refuse(parser); return }
            guard normalized.updateValue(value, forKey: name) == nil else { refuse(parser); return }
        }
        stack.append(.init(name: elementName, attributes: normalized))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard step(parser), let node = stack.popLast() else { return }
        if stack.isEmpty { root = node }
        else { stack[stack.count - 1].children.append(node) }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard step(parser), !stack.isEmpty else { return }
        textBytes += string.utf8.count
        guard textBytes <= 256 * 1024 else { refuse(parser, ExcelAdapter.Failure.resourceLimit); return }
        stack[stack.count - 1].text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { refuse(parser) }
    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) { refuse(parser) }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        refuse(parser)
        return nil
    }
}
