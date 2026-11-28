import AppKit
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import ImageIO
@testable import LDUPdf

@MainActor
func t067VerifyExport(_ family: ConversionFormat, urls: [URL], bytes: [Data], source: T067PDFReadback,
                      pages: [Int], review: T067ExportReview) throws -> [String] {
    let data = try t067Value(bytes.first, "No published bytes")
    let url = try t067Value(urls.first, "No published URL")
    let tokens = pages.flatMap { t067PageTokens[$0] }
    switch family {
    case .docx, .pptx, .xlsx:
        return try t067CheckPackage(family, url: url, pages: pages)
    case .csv:
        try t067CheckProvedCSV(data, review: review)
        return ["RFC4180 UTF-8 records", "ruled-grid provenance disclosed without ambiguous-table confirmation",
                "formula prefix neutralized and disclosed"]
    case .rtf:
        let document = try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil)
        try t067Ordered(tokens, in: document.string, label: "RTF")
        return ["AppKit RTF text and selected order"]
    case .txt:
        let exact = try t067Value(String(data: data, encoding: .utf8), "Invalid TXT UTF-8")
        try t067Require(Data(exact.utf8) == data && !data.starts(with: [0xEF, 0xBB, 0xBF]), "TXT has a BOM or non-exact UTF-8")
        let occurrences = data.split(separator: 0x0C, omittingEmptySubsequences: false)
        try t067Require(occurrences.count == pages.count, "Wrong number of TXT form feeds")
        for (ordinal, occurrence) in zip(pages, occurrences) {
            var rest = Data(occurrence)
            for token in t067PageTokens[ordinal] {
                let range = try t067Value(rest.range(of: Data(token.utf8)), "Missing or out-of-order exact TXT bytes for \(token)")
                try t067Require(rest[..<range.lowerBound].allSatisfy { [0x09, 0x0A, 0x0D, 0x20].contains($0) },
                                "Unexpected TXT bytes before \(token)")
                rest = Data(rest[range.upperBound...])
            }
            try t067Require(rest.allSatisfy { [0x09, 0x0A, 0x0D, 0x20].contains($0) }, "Unexpected or duplicate TXT text")
        }
        return ["exact UTF-8 without BOM, one form feed between occurrences"]
    case .png, .jpeg, .tiff, .gif:
        try t067CheckRasters(family, bytes: bytes, source: source, pages: pages)
        return ["ImageIO type, dimensions, frame count and selected order", "sampled pixels against independent Quartz render"]
    case .xml:
        let schema = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("LDUPdfDocumentWorker/Conversion/Text/ExportSchema.xsd")
        _ = try t067Tool("/usr/bin/xmllint", ["--nonet", "--noout", "--schema", schema.path, url.path])
        let document = try t067XML(data)
        let nodes = try t067Elements(document, "page")
        try t067Require(nodes.map { t067Attribute($0, "sourceOrdinal") } == pages.map { String($0) }, "Wrong XML source ordinals")
        try t067Require(nodes.map { t067Attribute($0, "occurrence") } == pages.indices.map { String($0) }, "Wrong XML occurrences")
        for (node, ordinal) in zip(nodes, pages) {
            try t067Ordered(t067PageTokens[ordinal], in: t067Texts(node, "nativeText").joined(), label: "XML page \(ordinal)")
        }
        let quads = try ["mediaQuad", "cropQuad", "quad"].flatMap { try t067Elements(document, $0) }
        try t067Require(quads.count > pages.count * 2, "No content quads")
        for quad in quads {
            for index in 1...4 {
                for axis in ["x", "y"] {
                    try t067Require(Double(t067Attribute(quad, axis + String(index)))?.isFinite == true, "Non-finite XML quad")
                }
            }
        }
        return ["well-formed XML and independent XSD validation", "occurrence order, text and finite quads"]
    case .html:
        let document = try XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        let folder = urls[1].deletingLastPathComponent()
        let references = urls.dropFirst().map { "\(folder.lastPathComponent)/\($0.lastPathComponent)" }
        let images = try t067Elements(document, "img")
        try t067Require(images.map { t067Attribute($0, "src") } == references, "Wrong HTML image references")
        try t067Require(try t067Entries(folder) == Set(urls.dropFirst().map(\.lastPathComponent)), "Unexpected HTML assets")
        let safeElements: Set<String> = ["html", "head", "meta", "title", "body", "section", "img", "details", "summary", "pre", "code"]
        for element in try document.nodes(forXPath: "//*").compactMap({ $0 as? XMLElement }) {
            let name = element.localName?.lowercased() ?? ""
            try t067Require(safeElements.contains(name), "Unexpected/active HTML element: \(name)")
            let allowedAttributes: Set<String> = switch name {
            case "html": ["lang"]
            case "meta": ["charset"]
            case "img": ["src", "width", "height", "alt"]
            default: []
            }
            try t067Require((element.attributes ?? []).allSatisfy { allowedAttributes.contains($0.name ?? "") }, "Unexpected/active HTML attribute")
        }
        let metadata = try t067Elements(document, "meta")
        try t067Require(metadata.map { t067Attribute($0, "charset").lowercased() } == ["utf-8"], "Missing HTML UTF-8 declaration")
        try t067Require(try t067Elements(document, "code").count == pages.count, "Wrong HTML transcript count")
        try t067CheckHTMLTranscripts(data, expected: pages.map { t067PageTranscripts[$0] })
        try t067CheckRasters(.png, bytes: Array(bytes.dropFirst()), source: source, pages: pages)
        return ["passive HTML only and local exclusive image references", "exact asset inventory and PNG appearance",
                "exact UTF-8 transcripts in selected occurrence order"]
    default:
        throw T067EvidenceError(message: "Unexpected export \(family)")
    }
}

@MainActor
func t067CheckProvedCSV(_ data: Data, review: T067ExportReview) throws {
    try t067Require(try t067ParseCSV(data) == [["Café", "Amount"], ["'=1+1", "73"]], "Wrong RFC4180 rows or neutralization")
    try t067Require(!review.requestedTableReview, "Proved CSV grid should not request ambiguous-table confirmation")
    try t067Require(review.fidelity.contains {
        $0.property == "tables" && $0.state == .requiresReview &&
            $0.reason == "One ruled editable-text grid per occurrence; cell bounds describe source text geometry."
    }, "Missing proved CSV ruled-grid provenance and fidelity disclosure")
    try t067Require(review.fidelity.contains {
        $0.property == "text" && $0.state == .requiresReview &&
            $0.reason.contains("leading apostrophe") && $0.reason.contains("Changed cells: 1.")
    }, "Missing formula-prefix disclosure")
}

func t067CheckHTMLTranscripts(_ data: Data, expected: [String]) throws {
    let html = try t067Value(String(data: data, encoding: .utf8), "Invalid HTML UTF-8")
    try t067Require(Data(html.utf8) == data, "Non-exact HTML UTF-8")
    try t067Require(data.range(of: Data("<!--".utf8)) == nil, "HTML comments can hide transcript delimiters")
    let opening = Data("<pre><code>".utf8)
    let closing = Data("</code></pre>".utf8)
    let xmlOpening = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><code>".utf8)
    let xmlClosing = Data("</code>".utf8)
    var cursor = data.startIndex
    for (occurrence, text) in expected.enumerated() {
        let start = try t067Value(data.range(of: opening, in: cursor..<data.endIndex), "Missing HTML transcript at occurrence \(occurrence)")
        let end = try t067Value(data.range(of: closing, in: start.upperBound..<data.endIndex), "Unclosed HTML transcript at occurrence \(occurrence)")
        let payload = data[start.upperBound..<end.lowerBound]
        try t067Require(!payload.contains(0x3C) && !payload.contains(0x0D), "Unexpected raw markup or carriage return in HTML transcript")
        let readback = try t067XML(xmlOpening + payload + xmlClosing)
        let decoded = try t067Value(readback.rootElement()?.stringValue, "Missing HTML transcript text")
        try t067Require(decoded.utf8.elementsEqual(text.utf8), "Wrong exact HTML transcript at occurrence \(occurrence)")
        cursor = end.upperBound
    }
    try t067Require(data.range(of: opening, in: cursor..<data.endIndex) == nil, "Unexpected extra HTML transcript")
}

private func t067Tool(_ executable: String, _ args: [String]) throws -> Data {
    let child = Process()
    let pipe = Pipe()
    child.executableURL = URL(fileURLWithPath: executable)
    child.arguments = args
    child.standardOutput = pipe
    child.standardError = pipe
    try child.run()
    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
    child.waitUntilExit()
    try t067Require(child.terminationStatus == 0, "\(executable) \(args): \(String(decoding: bytes, as: UTF8.self))")
    return bytes
}

private func t067XML(_ data: Data) throws -> XMLDocument {
    try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
}

private func t067Elements(_ parent: XMLNode, _ name: String) throws -> [XMLElement] {
    try parent.nodes(forXPath: ".//*[local-name()='\(name)']").compactMap { $0 as? XMLElement }
}

private func t067Texts(_ parent: XMLNode, _ name: String) throws -> [String] {
    try t067Elements(parent, name).map { $0.stringValue ?? "" }
}

private func t067Attribute(_ element: XMLElement, _ name: String) -> String {
    element.attribute(forName: name)?.stringValue ?? ""
}

private func t067OfficeRelationshipAttribute(_ element: XMLElement, _ localName: String) -> String {
    element.attribute(forLocalName: localName, uri: "http://schemas.openxmlformats.org/officeDocument/2006/relationships")?.stringValue ?? ""
}

private func t067CheckPackage(_ family: ConversionFormat, url: URL, pages: [Int]) throws -> [String] {
    let unzip = "/usr/bin/unzip"
    _ = try t067Tool(unzip, ["-t", url.path])
    let inventory = String(decoding: try t067Tool(unzip, ["-Z1", url.path]), as: UTF8.self).split(separator: "\n").map(String.init)
    let names = Set(inventory)
    try t067Require(names.count == inventory.count && !names.isEmpty && names.allSatisfy {
        !$0.hasPrefix("/") && !$0.split(separator: "/").contains("..") && !$0.contains("\\")
    }, "Invalid ZIP inventory")
    func part(_ name: String) throws -> XMLDocument {
        try t067Require(names.contains(name), "Missing ZIP part \(name)")
        return try t067XML(t067Tool(unzip, ["-p", url.path, name == "[Content_Types].xml" ? "[[]Content_Types].xml" : name]))
    }
    let types = try t067Elements(part("[Content_Types].xml"), "Override")
    func hasType(_ path: String, _ suffix: String) -> Bool {
        types.contains { t067Attribute($0, "PartName") == "/" + path &&
            t067Attribute($0, "ContentType") == "application/vnd.openxmlformats-officedocument.\(suffix)+xml" }
    }
    let main: (String, String) = switch family {
    case .docx: ("word/document.xml", "wordprocessingml.document.main")
    case .xlsx: ("xl/workbook.xml", "spreadsheetml.sheet.main")
    default: ("ppt/presentation.xml", "presentationml.presentation.main")
    }
    try t067Require(hasType(main.0, main.1), "Missing main content type")
    let roots = try t067Elements(part("_rels/.rels"), "Relationship")
    try t067Require(roots.filter { t067Attribute($0, "Type").hasSuffix("/officeDocument") }.map { t067Attribute($0, "Target") } == [main.0], "Wrong officeDocument target")
    for name in inventory where name.hasSuffix(".rels") {
        let items = try t067Elements(part(name), "Relationship")
        let identifiers = items.map { t067Attribute($0, "Id") }
        try t067Require(Set(identifiers).count == items.count && !identifiers.contains(""), "Duplicate/blank relationship ID in \(name)")
        let base = name == "_rels/.rels" ? "/" : "/" + name.split(separator: "/").dropLast(2).joined(separator: "/") + "/"
        for item in items {
            let target = t067Attribute(item, "Target")
            try t067Require(!target.isEmpty && !target.contains(":") && t067Attribute(item, "TargetMode").isEmpty, "External/empty relationship")
            let path = URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(target).standardizedFileURL.path
            try t067Require(names.contains(String(path.dropFirst())), "Relationship target absent: \(path)")
        }
    }
    let doc = try part(main.0)
    switch family {
    case .docx:
        try t067Ordered(pages.flatMap { t067PageTokens[$0] }, in: t067Texts(doc, "t").joined(separator: "\n"), label: "DOCX")
        let tables = try t067Elements(doc, "tbl")
        try t067Require(tables.count == 1, "Expected one editable DOCX table")
        let rows = try t067Elements(tables[0], "tr").map { row in
            try t067Elements(row, "tc").map { try t067Texts($0, "t").joined() }
        }
        try t067Require(rows == [["Item", "Value"], ["Code", "42"]], "Wrong DOCX table rows or cell order")
    case .pptx:
        let ids = try t067Elements(doc, "sldId").map { t067OfficeRelationshipAttribute($0, "id") }
        try t067Require(ids.count == pages.count && Set(ids).count == ids.count, "Wrong PPTX slide count or IDs")
        let links = try t067Elements(part("ppt/_rels/presentation.xml.rels"), "Relationship")
        for ((index, id), ordinal) in zip(ids.enumerated(), pages) {
            let target = "slides/slide\(index + 1).xml"
            try t067Require(links.contains { t067Attribute($0, "Id") == id && t067Attribute($0, "Target") == target && t067Attribute($0, "Type").hasSuffix("/slide") }, "Wrong PPTX slide relationship")
            try t067Require(hasType("ppt/" + target, "presentationml.slide"), "Missing slide content type")
            let slide = try part("ppt/" + target)
            try t067Ordered(t067PageTokens[ordinal], in: t067Texts(slide, "t").joined(separator: "\n"), label: "PPTX slide \(index + 1)")
            let embeddings = try t067Elements(slide, "blip").map { t067OfficeRelationshipAttribute($0, "embed") }
            let slideLinks = try t067Elements(part("ppt/slides/_rels/slide\(index + 1).xml.rels"), "Relationship")
            try t067Require(embeddings.count == 1 && slideLinks.contains {
                t067Attribute($0, "Type").hasSuffix("/image") && t067Attribute($0, "Id") == embeddings[0]
            }, "PPTX picture is not bound")
        }
    default:
        let sheets = try t067Elements(doc, "sheet")
        try t067Require(sheets.count == 1, "Wrong XLSX sheet count")
        let id = t067OfficeRelationshipAttribute(sheets[0], "id")
        let links = try t067Elements(part("xl/_rels/workbook.xml.rels"), "Relationship")
        try t067Require(links.contains { t067Attribute($0, "Id") == id && t067Attribute($0, "Target") == "worksheets/sheet1.xml" && t067Attribute($0, "Type").hasSuffix("/worksheet") }, "Wrong worksheet relationship")
        let path = "xl/worksheets/sheet1.xml"
        try t067Require(hasType(path, "spreadsheetml.worksheet"), "Missing worksheet content type")
        let sheet = try part(path)
        let cells = try t067Elements(sheet, "c")
        try t067Require(cells.map { t067Attribute($0, "r") } == ["A1", "B1", "A2", "B2"], "Wrong XLSX cell addresses")
        try t067Require(cells.map { t067Attribute($0, "t") } == ["inlineStr", "inlineStr", "inlineStr", "n"], "Wrong XLSX cell types")
        let values = try cells.map { try t067Texts($0, t067Attribute($0, "t") == "n" ? "v" : "t").joined() }
        let formulas = try t067Elements(sheet, "f")
        try t067Require(values == t067PageTokens[0] && formulas.isEmpty, "Wrong XLSX values or executable formula")
    }
    return ["ZIP integrity and safe unique parts", "content types and internal relationships", "independent content XML text/order or cell values/types"]
}

private func t067ParseCSV(_ data: Data) throws -> [[String]] {
    let bytes = Array(data)
    var rows: [[String]] = [], row: [String] = [], field: [UInt8] = []
    var quoted = false, closed = false, index = 0
    func endField() throws {
        row.append(try t067Value(String(bytes: field, encoding: .utf8), "Invalid CSV UTF-8"))
        field.removeAll(keepingCapacity: true)
        closed = false
    }
    while index < bytes.count {
        let byte = bytes[index]
        if quoted {
            if byte == 34 {
                if index + 1 < bytes.count && bytes[index + 1] == 34 { field.append(byte); index += 1 }
                else { quoted = false; closed = true }
            } else { field.append(byte) }
        } else {
            switch byte {
            case 34:
                try t067Require(field.isEmpty && !closed, "Unexpected CSV quote")
                quoted = true
            case 44: try endField()
            case 13:
                try t067Require(index + 1 < bytes.count && bytes[index + 1] == 10, "CSV record requires CRLF")
                try endField(); rows.append(row); row.removeAll(keepingCapacity: true); index += 1
            default:
                try t067Require(byte != 10 && !closed, "Unexpected CSV line feed or text after quote")
                field.append(byte)
            }
        }
        index += 1
    }
    try t067Require(!quoted, "Unclosed CSV quote")
    if !row.isEmpty || !field.isEmpty || closed { try endField(); rows.append(row) }
    return rows
}

@MainActor private func t067CheckRasters(_ family: ConversionFormat, bytes: [Data], source: T067PDFReadback, pages: [Int]) throws {
    let type: String = switch family {
    case .jpeg: "public.jpeg"
    case .tiff: "public.tiff"
    case .gif: "com.compuserve.gif"
    default: "public.png"
    }
    let multipage = family == .tiff
    try t067Require(bytes.count == (multipage ? 1 : pages.count), "Wrong raster artifact count")
    for (file, data) in bytes.enumerated() {
        let image = try t067Value(CGImageSourceCreateWithData(data as CFData, nil), "ImageIO cannot decode \(family)")
        try t067Require((CGImageSourceGetType(image) as String?) == type, "Wrong ImageIO type")
        let frames = multipage ? pages.count : 1
        try t067Require(CGImageSourceGetCount(image) == frames, "Wrong raster frame count")
        for frame in 0..<frames {
            let ordinal = pages[multipage ? frame : file]
            let actual = try T067Pixels(t067Value(CGImageSourceCreateImageAtIndex(image, frame, nil), "Missing raster frame"))
            let expected = try T067Pixels(source.image(ordinal, scale: 2))
            try t067Require(actual.width == expected.width && actual.height == expected.height, "Wrong dimensions at 144 DPI")
            let sampled = [(360, 400), (30, 30), (690, 770)]
            let tolerance = family == .jpeg ? 18 : (family == .gif ? 10 : 0)
            if ordinal != 0 {
                let center = ordinal == 1 ? [0, 0, 255] : [255, 0, 0]
                try t067Require(expected.rgb(360, 400) == center, "Reference center does not paint the expected page color")
            }
            for (column, row) in sampled {
                let deltas = zip(actual.rgb(column, row), expected.rgb(column, row)).map { abs($0.0 - $0.1) }
                try t067Require(deltas.allSatisfy { $0 <= tolerance }, "Pixel mismatch on \(family) page \(ordinal) at \(column),\(row): \(deltas)")
            }
        }
    }
}
