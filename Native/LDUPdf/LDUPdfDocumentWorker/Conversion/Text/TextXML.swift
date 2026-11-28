import CoreGraphics
import CryptoKit
import Foundation
import libxml2.parser
import libxml2.tree
import libxml2.xmlschemas

nonisolated enum TextXML {
    private static let byteLimit = 16 * 1024 * 1024
    private static let schemaSHA256 = "e0e4e03247742061ca3b140de99cafc79da53fe9e731d3027ed77ab56060089f"

    static func requireShippedSchema(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 16 * 1024,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == schemaSHA256 else {
            throw TextAdapter.Failure.invalidSchema
        }
    }

    static func encode(_ extraction: DocumentLayout.Extraction, check: () throws -> Void) throws -> Data {
        var result = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><document schemaVersion=\"1\"><pages>".utf8)
        for (occurrence, page) in extraction.pages.enumerated() {
            try check()
            result.append(contentsOf: "<page occurrence=\"\(occurrence)\" sourceOrdinal=\"\(page.sourceOrdinal)\">".utf8)
            result.append(contentsOf: try quad(page.mediaBox, element: "mediaQuad").utf8)
            result.append(contentsOf: try quad(page.cropBox, element: "cropQuad").utf8)
            result.append(contentsOf: "<nativeText>\(escape(page.nativeText))</nativeText>".utf8)
            for block in page.blocks {
                try check()
                let box = try quad(block.bounds)
                result.append(contentsOf: "<block>\(box)<line>\(box)".utf8)
                try appendSpans(block, to: &result, check: check)
                result.append(contentsOf: "</line></block>".utf8)
                guard result.count <= byteLimit else { throw TextAdapter.Failure.resourceLimit }
            }
            result.append(contentsOf: "</page>".utf8)
        }
        result.append(contentsOf: "</pages></document>".utf8)
        guard result.count <= byteLimit else { throw TextAdapter.Failure.resourceLimit }
        try check()
        return result
    }

    private static func appendSpans(_ block: DocumentLayout.Block, to bytes: inout Data,
                                    check: () throws -> Void) throws {
        let range = try TextAdapter.blockRange(block)
        let text = block.text as NSString
        var offset = range.location, glyphIndex = 0
        for span in block.spans {
            try check()
            let count = span.text.utf16.count
            guard count > 0, count <= NSMaxRange(range) - offset,
                  text.substring(with: NSRange(location: offset - range.location, length: count)).utf16.elementsEqual(span.text.utf16),
                  TextAdapter.supportsText(span.fontName) else { throw TextAdapter.Failure.invalidXML }
            let end = offset + count
            var bounds = CGRect.null
            while glyphIndex < block.glyphs.count, block.glyphs[glyphIndex].sourceIndex < end {
                bounds = bounds.union(block.glyphs[glyphIndex].bounds)
                glyphIndex += 1
            }
            bytes.append(contentsOf: "<span><text>\(escape(span.text))</text>".utf8)
            if !bounds.isNull { bytes.append(contentsOf: try quad(bounds).utf8) }
            let style = "<style font=\"\(escape(span.fontName))\" size=\"\(try decimal(span.fontSize))\" bold=\"\(span.bold)\" italic=\"\(span.italic)\"/>"
            bytes.append(contentsOf: "\(style)</span>".utf8)
            guard bytes.count <= byteLimit else { throw TextAdapter.Failure.resourceLimit }
            offset = end
        }
        guard offset == NSMaxRange(range), glyphIndex == block.glyphs.count else { throw TextAdapter.Failure.invalidXML }
    }

    private static func quad(_ bounds: CGRect, element: String = "quad") throws -> String {
        let left = try decimal(bounds.minX), right = try decimal(bounds.maxX)
        let lower = try decimal(bounds.minY), upper = try decimal(bounds.maxY)
        guard bounds.width > 0, bounds.height > 0, left != right, lower != upper else {
            throw TextAdapter.Failure.invalidXML
        }
        return "<\(element) x1=\"\(left)\" y1=\"\(lower)\" x2=\"\(right)\" y2=\"\(lower)\" x3=\"\(right)\" y3=\"\(upper)\" x4=\"\(left)\" y4=\"\(upper)\"/>"
    }

    private static func decimal(_ value: CGFloat) throws -> String {
        guard value.isFinite, abs(value) <= 1_000_000_000 else { throw TextAdapter.Failure.invalidXML }
        let text = String(format: "%.10f", locale: Locale(identifier: "en_US_POSIX"), Double(value))
        let digits = text.reversed().drop(while: { $0 == "0" }).reversed()
        return digits.last == "." ? String(digits.dropLast()) : String(digits)
    }

    private static func escape(_ text: String) -> String {
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 38: result += "&amp;"
            case 60: result += "&lt;"
            case 62: result += "&gt;"
            case 34: result += "&quot;"
            case 9: result += "&#9;"
            case 10: result += "&#10;"
            case 13: result += "&#13;"
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    static func validate(_ data: Data, schema: Data, check: () throws -> Void) throws {
        try check()
        try requireShippedSchema(schema)
        // This profile uses UTF-8, prohibits all declarations other than the
        // XML declaration, and needs no custom entity or resource loader.
        guard !data.isEmpty, data.count <= byteLimit, !data.contains(0),
              let utf8 = String(data: data, encoding: .utf8), !utf8.contains("<!") else {
            throw TextAdapter.Failure.invalidXML
        }
        try check()
        let options = Int32(XML_PARSE_NONET.rawValue | XML_PARSE_NOERROR.rawValue | XML_PARSE_NOWARNING.rawValue)
        let parsed = data.withUnsafeBytes { storage in
            xmlReadMemory(storage.bindMemory(to: CChar.self).baseAddress, Int32(data.count), nil, "UTF-8", options)
        }
        guard let parsed else { throw TextAdapter.Failure.invalidXML }
        defer { xmlFreeDoc(parsed) }
        // Reject namespaces and processing instructions ahead of validation,
        // including instance-provided schema location hints.
        guard let root = xmlDocGetRootElement(parsed), parsed.pointee.children == root else {
            throw TextAdapter.Failure.invalidXML
        }
        try checkTree(root, check: check)
        try check()
        let compiled = schema.withUnsafeBytes { storage in
            guard let parser = xmlSchemaNewMemParserCtxt(storage.bindMemory(to: CChar.self).baseAddress, Int32(schema.count)) else {
                return nil as xmlSchemaPtr?
            }
            defer { xmlSchemaFreeParserCtxt(parser) }
            xmlSchemaSetParserStructuredErrors(parser, { _, _ in }, nil)
            return xmlSchemaParse(parser)
        }
        guard let compiled else { throw TextAdapter.Failure.invalidSchema }
        defer { xmlSchemaFree(compiled) }
        guard let validator = xmlSchemaNewValidCtxt(compiled) else { throw TextAdapter.Failure.invalidSchema }
        defer { xmlSchemaFreeValidCtxt(validator) }
        xmlSchemaSetValidStructuredErrors(validator, { _, _ in }, nil)
        try check()
        guard xmlSchemaValidateDoc(validator, parsed) == 0 else { throw TextAdapter.Failure.invalidXML }
        // Schema checks shape and scalar types. Check the cross-field rules of
        // this export profile as well.
        guard let pages = firstElement(root.pointee.children) else { throw TextAdapter.Failure.invalidXML }
        var page = firstElement(pages.pointee.children), index = 0
        while let node = page {
            try check()
            guard attribute(node, "occurrence").flatMap({ Int($0) }) == index,
                  let ordinal = attribute(node, "sourceOrdinal").flatMap({ Int($0) }),
                  (0..<100).contains(ordinal) else { throw TextAdapter.Failure.invalidXML }
            page = firstElement(node.pointee.next)
            index += 1
        }
        try check()
    }

    private static func checkTree(_ first: xmlNodePtr, check: () throws -> Void) throws {
        var next: xmlNodePtr? = first
        while let node = next {
            try check()
            switch node.pointee.type {
            case XML_ELEMENT_NODE:
                guard node.pointee.ns == nil, node.pointee.nsDef == nil else { throw TextAdapter.Failure.invalidXML }
                var attribute = node.pointee.properties
                while let current = attribute {
                    guard current.pointee.ns == nil else { throw TextAdapter.Failure.invalidXML }
                    attribute = current.pointee.next
                }
                if let name = string(node.pointee.name), ["quad", "mediaQuad", "cropQuad"].contains(name) {
                    try checkQuad(node)
                }
                if let child = node.pointee.children { try checkTree(child, check: check) }
            case XML_TEXT_NODE:
                break
            default:
                throw TextAdapter.Failure.invalidXML
            }
            next = node.pointee.next
        }
    }

    private static func checkQuad(_ node: xmlNodePtr) throws {
        let coordinates = ["x1", "y1", "x2", "y2", "x3", "y3", "x4", "y4"].compactMap { name in
            attribute(node, name).flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        guard coordinates.count == 8, coordinates.allSatisfy(\.isFinite),
              coordinates[0] < coordinates[2], coordinates[1] < coordinates[5],
              coordinates[1] == coordinates[3], coordinates[2] == coordinates[4],
              coordinates[5] == coordinates[7], coordinates[0] == coordinates[6] else {
            throw TextAdapter.Failure.invalidXML
        }
    }

    private static func firstElement(_ start: xmlNodePtr?) -> xmlNodePtr? {
        var next = start
        while let node = next {
            if node.pointee.type == XML_ELEMENT_NODE { return node }
            next = node.pointee.next
        }
        return nil
    }

    private static func attribute(_ node: xmlNodePtr, _ name: String) -> String? {
        var next = node.pointee.properties
        while let attr = next {
            if attr.pointee.ns == nil, string(attr.pointee.name) == name,
               let literal = attr.pointee.children, literal.pointee.type == XML_TEXT_NODE,
               literal.pointee.next == nil {
                return string(literal.pointee.content)
            }
            next = attr.pointee.next
        }
        return nil
    }

    private static func string(_ bytes: UnsafePointer<xmlChar>?) -> String? {
        guard let bytes else { return nil }
        return String(cString: UnsafeRawPointer(bytes).assumingMemoryBound(to: CChar.self))
    }
}
