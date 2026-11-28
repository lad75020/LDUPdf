#if DEBUG
import Foundation
import ZIPFoundation

/// Qualification-only, in-memory OPC package. Never extracts an archive to disk.
/// Archive/Entry/XMLParser owners stay on the caller's serialized native lane.
nonisolated struct OOXMLPackage {
    static let maxEntries = 128
    static let maxEntryBytes = 2 * 1024 * 1024
    static let maxExpandedBytes = 8 * 1024 * 1024
    let parts: [String: Data]
    let relationships: [String: [String: OOXMLRelationship]]
    let contentTypes: [String: String]

    init(_ bytes: Data, safePoint: () throws -> Void) throws {
        guard bytes.count <= 16 * 1024 * 1024, bytes.starts(with: [0x50, 0x4b, 0x03, 0x04]) else {
            throw OperationError(code: bytes.count > 16 * 1024 * 1024 ? .resourceLimit : .unsupportedContent)
        }
        let archive: Archive
        do { archive = try Archive(data: bytes, accessMode: .read) }
        catch { throw OperationError(code: .unsupportedContent) }
        var entries: [Entry] = [], names = Set<String>(), total: UInt64 = 0
        // Preflight the entire central directory before decompressing any entry.
        for entry in archive {
            try safePoint()
            guard entries.count < Self.maxEntries else { throw OperationError(code: .resourceLimit) }
            try Self.checkPath(entry.path)
            guard entry.type == .file, names.insert(entry.path.lowercased()).inserted else { throw OperationError(code: .unsupportedContent) }
            guard entry.uncompressedSize <= UInt64(Self.maxEntryBytes), entry.compressedSize <= UInt64(bytes.count),
                  entry.compressedSize > 0 || entry.uncompressedSize == 0,
                  entry.uncompressedSize <= max(1, entry.compressedSize) * 100 else { throw OperationError(code: .resourceLimit) }
            total += entry.uncompressedSize
            guard total <= Self.maxExpandedBytes else { throw OperationError(code: .resourceLimit) }
            entries.append(entry)
        }
        var parts: [String: Data] = [:], actualTotal = 0
        for entry in entries {
            try safePoint()
            var data = Data()
            do {
                let checksum = try archive.extract(entry, bufferSize: 16 * 1024) { chunk in
                    try safePoint()
                    guard chunk.count <= Self.maxEntryBytes - data.count,
                          chunk.count <= Self.maxExpandedBytes - actualTotal else { throw OperationError(code: .resourceLimit) }
                    data.append(chunk); actualTotal += chunk.count
                }
                guard checksum == entry.checksum, UInt64(data.count) == entry.uncompressedSize else { throw OperationError(code: .unsupportedContent) }
            } catch let error as OperationError { throw error }
            catch { throw OperationError(code: .unsupportedContent) }
            parts[entry.path] = data
        }
        guard parts["[Content_Types].xml"] != nil, parts["_rels/.rels"] != nil else { throw OperationError(code: .unsupportedContent) }
        // Inspect ALL XML, even unreferenced parts. Unknown binary resources are
        // rejected below; they never reach a parser, process, or path lookup.
        var trees: [String: OOXMLNode] = [:]
        for (name, data) in parts where name.hasSuffix(".xml") || name.hasSuffix(".rels") {
            trees[name] = try OOXMLXML.parse(data, safePoint: safePoint)
        }
        let types = try Self.contentTypes(try Self.require(trees["[Content_Types].xml"]), parts: parts)
        var relationships: [String: [String: OOXMLRelationship]] = [:]
        for (name, tree) in trees where name.hasSuffix(".rels") {
            guard tree.name == "Relationships", tree.uri == OOXMLNS.packageRelationships, tree.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OperationError(code: .unsupportedContent) }
            let owner = try Self.relationshipOwner(name)
            guard owner.isEmpty || parts[owner] != nil else { throw OperationError(code: .unsupportedContent) }
            var links: [String: OOXMLRelationship] = [:]
            for node in tree.children {
                guard node.name == "Relationship", node.uri == tree.uri,
                      let id = node.attribute("Id"), !id.isEmpty, links[id] == nil,
                      node.attribute("TargetMode") == nil || node.attribute("TargetMode") == "Internal",
                      let type = node.attribute("Type"), type.hasPrefix(OOXMLNS.officeRelationships + "/"),
                      let target = node.attribute("Target") else { throw OperationError(code: .unsupportedContent) }
                let kind = String(type.dropFirst(OOXMLNS.officeRelationships.count + 1))
                // Inherited slide/master/theme content is not implemented by
                // this compositor; accepting its relationships would drop it.
                guard ["officeDocument", "worksheet", "sharedStrings", "styles", "slide", "image"].contains(kind) else { throw OperationError(code: .unsupportedContent) }
                let resolved = try Self.resolve(target, owner: owner)
                guard parts[resolved] != nil else { throw OperationError(code: .unsupportedContent) }
                links[id] = OOXMLRelationship(kind: kind, target: resolved)
            }
            relationships[owner] = links
        }
        for name in parts.keys {
            let lower = name.lowercased()
            guard !["vba", "macro", "activex", "embeddings", "oleobject", "externallink", "connections", "querytable", "chart", "media/audio", "media/video"].contains(where: lower.contains),
                  types[name] != nil else { throw OperationError(code: .unsupportedContent) }
            if !name.hasSuffix(".xml") && !name.hasSuffix(".rels") && !["image/png", "image/jpeg"].contains(types[name]!) {
                throw OperationError(code: .unsupportedContent)
            }
        }
        // No orphan parts or uninterpreted side documents. Reachability alone
        // is not fidelity proof; each supported tree still has an allowlist.
        var reachable = Set<String>(), pending = [""]
        while let owner = pending.popLast() {
            for link in relationships[owner]?.values ?? Dictionary<String, OOXMLRelationship>().values {
                if reachable.insert(link.target).inserted { pending.append(link.target) }
            }
        }
        guard parts.keys.allSatisfy({ $0 == "[Content_Types].xml" || $0.hasSuffix(".rels") || reachable.contains($0) }) else { throw OperationError(code: .unsupportedContent) }
        self.parts = parts; self.relationships = relationships; self.contentTypes = types
    }

    func main(_ expected: String) throws -> String {
        let roots = relationships[""]?.values.filter { $0.kind == "officeDocument" } ?? []
        let family = expected.hasPrefix("word/") ? "wordprocessingml.document.main" : (expected.hasPrefix("xl/") ? "spreadsheetml.sheet.main" : "presentationml.presentation.main")
        guard roots.count == 1, let root = roots.first, root.target == expected,
              contentTypes[root.target] == "application/vnd.openxmlformats-officedocument.\(family)+xml" else { throw OperationError(code: .unsupportedFormat) }
        return root.target
    }
    func xml(_ path: String, safePoint: () throws -> Void) throws -> OOXMLNode {
        try OOXMLXML.parse(Self.require(parts[path]), safePoint: safePoint)
    }
    func target(_ id: String?, owner: String, kind: String) throws -> String {
        guard let id, let link = relationships[owner]?[id], link.kind == kind else { throw OperationError(code: .unsupportedContent) }
        return link.target
    }
    static func require<T>(_ value: T?) throws -> T {
        guard let value else { throw OperationError(code: .unsupportedContent) }; return value
    }
    static func checkPath(_ path: String) throws {
        guard !path.isEmpty, path.utf8.count <= 240, !path.hasPrefix("/"),
              !path.contains("\\"), !path.contains(":"), !path.contains("%"), !path.contains("\0"),
              !path.unicodeScalars.contains(where: { $0.value < 32 }),
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw OperationError(code: .unsupportedContent) }
    }
    static func resolve(_ target: String, owner: String) throws -> String {
        guard !target.isEmpty, !target.hasPrefix("/"), !target.contains(":"), !target.contains("\\"),
              !target.contains("%"), !target.contains("?"), !target.contains("#"), !target.contains("\0") else { throw OperationError(code: .unsupportedContent) }
        var result = owner.split(separator: "/").dropLast().map(String.init)
        for piece in target.split(separator: "/", omittingEmptySubsequences: false) {
            if piece == ".." { guard !result.isEmpty else { throw OperationError(code: .unsupportedContent) }; result.removeLast() }
            else { guard !piece.isEmpty, piece != "." else { throw OperationError(code: .unsupportedContent) }; result.append(String(piece)) }
        }
        let path = result.joined(separator: "/"); try checkPath(path); return path
    }
    private static func relationshipOwner(_ name: String) throws -> String {
        if name == "_rels/.rels" { return "" }
        guard let range = name.range(of: "/_rels/"), name.hasSuffix(".rels") else { throw OperationError(code: .unsupportedContent) }
        return String(name[..<range.lowerBound]) + "/" + String(name[range.upperBound...].dropLast(5))
    }
    private static func contentTypes(_ root: OOXMLNode, parts: [String: Data]) throws -> [String: String] {
        guard root.name == "Types", root.uri == OOXMLNS.contentTypes, root.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OperationError(code: .unsupportedContent) }
        var defaults: [String: String] = [:], overrides: [String: String] = [:]
        for node in root.children {
            guard node.uri == root.uri else { throw OperationError(code: .unsupportedContent) }
            let type = try require(node.attribute("ContentType"))
            guard !["macro", "vba", "ole", "activex", "external", "chart"].contains(where: type.lowercased().contains) else { throw OperationError(code: .unsupportedContent) }
            if node.name == "Default" {
                let ext = try require(node.attribute("Extension")); guard defaults[ext] == nil else { throw OperationError(code: .unsupportedContent) }; defaults[ext] = type
            } else if node.name == "Override" {
                let part = try require(node.attribute("PartName")); guard part.hasPrefix("/") else { throw OperationError(code: .unsupportedContent) }
                let path = String(part.dropFirst()); try checkPath(path)
                guard parts[path] != nil, overrides[path] == nil else { throw OperationError(code: .unsupportedContent) }; overrides[path] = type
            } else { throw OperationError(code: .unsupportedContent) }
        }
        var result: [String: String] = [:]
        for name in parts.keys { result[name] = overrides[name] ?? defaults[String(name.split(separator: ".").last ?? "")] }
        result["[Content_Types].xml"] = "application/xml"
        return result
    }
}

nonisolated struct OOXMLRelationship { let kind: String, target: String }
nonisolated enum OOXMLNS {
    static let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let sheet = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let presentation = "http://schemas.openxmlformats.org/presentationml/2006/main"
    static let drawing = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let officeRelationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let packageRelationships = "http://schemas.openxmlformats.org/package/2006/relationships"
    static let contentTypes = "http://schemas.openxmlformats.org/package/2006/content-types"
    static let picture = "http://schemas.openxmlformats.org/drawingml/2006/picture"
    static let wordDrawing = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
}

nonisolated final class OOXMLNode {
    private static let repeatedChildren: [String: Set<String>] = ["body": ["p", "tbl"], "p": ["r"], "tbl": ["tr"], "tblGrid": ["gridCol"],
        "tr": ["tc"], "tc": ["p"], "sheets": ["sheet"], "sst": ["si"], "fonts": ["font"], "cellXfs": ["xf"], "sheetData": ["row"],
        "row": ["c"], "mergeCells": ["mergeCell"], "sldIdLst": ["sldId"], "spTree": ["sp", "pic"], "txBody": ["p"]]
    let name: String, uri: String, attributes: [String: String]
    var children: [OOXMLNode] = [], text = ""
    init(_ name: String, _ uri: String, _ attributes: [String: String]) { self.name = name; self.uri = uri; self.attributes = attributes }
    // Relationship attributes have a canonical r: prefix; this distinguishes
    // required p:sldId id="256" from r:id="slide1" without prefix guessing.
    func attribute(_ name: String) -> String? { attributes[name] }
    func child(_ name: String) -> OOXMLNode? { children.first { $0.name == name } }
    func descendants(_ name: String) -> [OOXMLNode] { children.flatMap { ($0.name == name ? [$0] : []) + $0.descendants(name) } }
    var allText: String { text + children.map(\.allText).joined() }
    func number(_ key: String, default fallback: Double? = nil) throws -> Double {
        guard let value = attribute(key).flatMap(Double.init) ?? fallback, value.isFinite, abs(value) <= 100_000_000 else { throw OperationError(code: .unsupportedContent) }; return value
    }
    func allow(_ namespaces: [String: Set<String>]) throws {
        guard namespaces[uri]?.contains(name) == true else { throw OperationError(code: .unsupportedContent) }
        for child in children { try child.allow(namespaces) }
    }
    func allowAttributes(_ allowed: [String: Set<String>]) throws {
        let keys = attributes.keys.map { String($0.split(separator: ":").last ?? "") }
        guard keys.allSatisfy({ allowed[name, default: []].contains($0) }) else { throw OperationError(code: .unsupportedContent) }
        for child in children { try child.allowAttributes(allowed) }
    }
    func allowChildren(_ grammar: [String: Set<String>], repeating: [String: Set<String>] = [:]) throws {
        guard children.allSatisfy({ grammar[name, default: []].contains($0.name) }) else { throw OperationError(code: .unsupportedContent) }
        guard ["t", "v", "f"].contains(name) || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OperationError(code: .unsupportedContent) }
        var seen = Set<String>()
        for child in children where !Self.repeatedChildren[name, default: []].union(repeating[name, default: []]).contains(child.name) {
            guard seen.insert(child.name).inserted else { throw OperationError(code: .unsupportedContent) }
        }
        for child in children { try child.allowChildren(grammar, repeating: repeating) }
    }
}

private nonisolated final class OOXMLXML: NSObject, XMLParserDelegate {
    var stack: [OOXMLNode] = [], root: OOXMLNode?, failure: OperationError?
    var count = 0, textBytes = 0
    var prefixes: [String: String] = ["xml": "http://www.w3.org/XML/1998/namespace"]
    static func parse(_ data: Data, safePoint: () throws -> Void) throws -> OOXMLNode {
        try safePoint()
        guard data.count <= 512 * 1024 else { throw OperationError(code: .resourceLimit) }
        // UTF-8 only is a deliberate bounded prototype subset. Reject UTF-16,
        // declarations/entities BEFORE asking Foundation to parse anything.
        guard let text = String(data: data, encoding: .utf8), !text.contains("\0"),
              !text.uppercased().contains("<!DOCTYPE"), !text.uppercased().contains("<!ENTITY"),
              !text.uppercased().contains("ENCODING=\"UTF-16") else { throw OperationError(code: .unsupportedContent) }
        let owner = OOXMLXML(), parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true; parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false; parser.externalEntityResolvingPolicy = .never
        parser.delegate = owner
        guard parser.parse(), owner.failure == nil, owner.stack.isEmpty, let root = owner.root else { throw owner.failure ?? OperationError(code: .unsupportedContent) }
        try safePoint(); return root
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        count += 1
        guard count <= 20_000, stack.count < 48, attributes.count <= 32 else { failure = OperationError(code: .resourceLimit); parser.abortParsing(); return }
        var normalized: [String: String] = [:]
        for (key, value) in attributes {
            let pieces = key.split(separator: ":", omittingEmptySubsequences: false)
            if key == "xmlns" || pieces.first == "xmlns" { continue }
            let canonical: String
            if pieces.count == 1 { canonical = key }
            else if pieces.count == 2, let namespace = prefixes[String(pieces[0])] {
                if namespace == OOXMLNS.officeRelationships { canonical = "r:" + String(pieces[1]) }
                else if [OOXMLNS.word, OOXMLNS.sheet, OOXMLNS.presentation, OOXMLNS.drawing, OOXMLNS.picture, OOXMLNS.wordDrawing, "http://www.w3.org/XML/1998/namespace"].contains(namespace) { canonical = String(pieces[1]) }
                else { failure = OperationError(code: .unsupportedContent); parser.abortParsing(); return }
            } else { failure = OperationError(code: .unsupportedContent); parser.abortParsing(); return }
            guard normalized[canonical] == nil else { failure = OperationError(code: .unsupportedContent); parser.abortParsing(); return }
            normalized[canonical] = value
        }
        let node = OOXMLNode(name, namespaceURI ?? "", normalized)
        if let parent = stack.last { parent.children.append(node) }
        else if root == nil { root = node }
        else { failure = OperationError(code: .unsupportedContent); parser.abortParsing(); return }
        stack.append(node)
    }
    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        // Nested prefix rebinding is outside this bounded subset; never let a
        // relationship attribute silently change namespaces inside a tree.
        if let previous = prefixes[prefix], previous != namespaceURI { failure = OperationError(code: .unsupportedContent); parser.abortParsing(); return }
        prefixes[prefix] = namespaceURI
    }
    func parser(_ parser: XMLParser, didEndElement: String, namespaceURI: String?, qualifiedName: String?) { if !stack.isEmpty { stack.removeLast() } }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBytes += string.utf8.count
        guard textBytes <= 512 * 1024 else { failure = OperationError(code: .resourceLimit); parser.abortParsing(); return }
        stack.last?.text += string
    }
    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { failure = OperationError(code: .unsupportedContent); parser.abortParsing() }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { failure = OperationError(code: .unsupportedContent); parser.abortParsing(); return nil }
}
#endif
