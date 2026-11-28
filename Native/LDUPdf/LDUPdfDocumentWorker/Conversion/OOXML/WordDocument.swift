import CoreGraphics
import Foundation
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

nonisolated struct WordDocument {
    struct Run {
        let text: String
        var size: CGFloat = 12
        var family = "Helvetica"
        var bold = false
        var italic = false
        var postScript: String {
            switch family {
            case "Times New Roman":
                return bold ? (italic ? "TimesNewRomanPS-BoldItalicMT" : "TimesNewRomanPS-BoldMT") : (italic ? "TimesNewRomanPS-ItalicMT" : "TimesNewRomanPSMT")
            case "Courier": return bold ? (italic ? "Courier-BoldOblique" : "Courier-Bold") : (italic ? "Courier-Oblique" : "Courier")
            default: return bold ? (italic ? "Helvetica-BoldOblique" : "Helvetica-Bold") : (italic ? "Helvetica-Oblique" : "Helvetica")
            }
        }
    }
    enum Block {
        case paragraph([Run], pageBreak: Bool)
        case table(widths: [CGFloat], rows: [[[Run]]])
        case image(Data, CGSize)
    }
    let size: CGSize
    let left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat
    let blocks: [Block]

    init(root: WordNode, styles: WordNode?, package: ConversionOOXMLPackage, check: () throws -> Void) throws {
        typealias F = WordAdapter.Failure
        guard root.name == "w:document" else { throw F.unsupportedLayout }
        try root.validate(["w:body"])
        guard let body = try root.one("w:body", required: true) else { throw F.unsupportedLayout }
        try body.validate(["w:p", "w:tbl", "w:sectPr"])
        guard body.children.last?.name == "w:sectPr", let section = try body.one("w:sectPr", required: true) else { throw F.unsupportedLayout }
        try section.validate(["w:pgSz", "w:pgMar"]); try section.ordered(["w:pgSz", "w:pgMar"])
        guard let page = try section.one("w:pgSz", required: true), let margins = try section.one("w:pgMar", required: true) else { throw F.unsupportedLayout }
        try page.validate([], ["w:w", "w:h"])
        try margins.validate([], ["w:left", "w:right", "w:top", "w:bottom"])
        size = CGSize(width: try page.number("w:w") / 20, height: try page.number("w:h") / 20)
        left = try margins.number("w:left") / 20; right = try margins.number("w:right") / 20
        top = try margins.number("w:top") / 20; bottom = try margins.number("w:bottom") / 20
        guard (72...2048).contains(size.width), (72...2048).contains(size.height),
              left + right + 16 <= size.width, top + bottom + 16 <= size.height else { throw F.unsupportedLayout }
        let namedStyles = try Self.readStyles(styles, check: check)
        var result: [Block] = [], characters = 0, cells = 0, imageCount = 0
        var usedImages: Set<String> = []
        for node in body.children.dropLast() {
            try check()
            guard result.count < 1000 else { throw F.resourceLimit }
            if node.name == "w:p" {
                let parsed = try Self.paragraph(node, characters: &characters, styles: namedStyles, check: check)
                if let drawing = parsed.drawing {
                    guard !parsed.pageBreak, parsed.runs.isEmpty, imageCount < 64 else { throw F.unsupportedLayout }
                    let image = try Self.picture(drawing, package: package)
                    usedImages.insert(image.target); imageCount += 1
                    result.append(.image(image.data, image.size))
                } else { result.append(.paragraph(parsed.runs, pageBreak: parsed.pageBreak)) }
            } else {
                try node.validate(["w:tblPr", "w:tblGrid", "w:tr"]); try node.ordered(["w:tblPr", "w:tblGrid", "w:tr"])
                if let properties = try node.one("w:tblPr") { try properties.validate() }
                guard let grid = try node.one("w:tblGrid", required: true) else { throw F.unsupportedLayout }
                try grid.validate(["w:gridCol"])
                let widths = try grid.children.map { col -> CGFloat in
                    try col.validate([], ["w:w"]); let value = try col.number("w:w") / 20
                    guard value >= 16 else { throw F.unsupportedLayout }; return value
                }
                guard (1...16).contains(widths.count), widths.reduce(0, +) <= size.width - left - right else { throw F.unsupportedLayout }
                let rows = node.children.filter { $0.name == "w:tr" }
                guard (1...128).contains(rows.count) else { throw F.resourceLimit }
                var rowsValue: [[[Run]]] = []
                for row in rows {
                    try check(); try row.validate(["w:tc"])
                    guard row.children.count == widths.count else { throw F.unsupportedLayout }
                    var values: [[Run]] = []
                    for cell in row.children {
                        cells += 1; guard cells <= 1000 else { throw F.resourceLimit }
                        try cell.validate(["w:p", "w:tcPr"]); try cell.ordered(["w:tcPr", "w:p"])
                        if let properties = try cell.one("w:tcPr") { try properties.validate() }
                        guard let paragraph = try cell.one("w:p", required: true) else { throw F.unsupportedLayout }
                        let value = try Self.paragraph(paragraph, characters: &characters, styles: namedStyles, check: check)
                        guard !value.pageBreak, value.drawing == nil else { throw F.unsupportedLayout }
                        values.append(value.runs)
                    }
                    rowsValue.append(values)
                }
                result.append(.table(widths: widths, rows: rowsValue))
            }
        }
        guard !result.isEmpty, usedImages == Set((package.relationships[package.mainPart] ?? [:]).values.filter { $0.kind == "image" }.map(\.target)) else { throw F.unsupportedLayout }
        blocks = result
    }

    private static func paragraph(_ node: WordNode, characters: inout Int, styles: [String: NamedStyle], check: () throws -> Void) throws -> (runs: [Run], pageBreak: Bool, drawing: WordNode?) {
        typealias F = WordAdapter.Failure
        try node.validate(["w:pPr", "w:r"])
        var defaultRun = Run(text: "")
        if let properties = try node.one("w:pPr") {
            try properties.validate(["w:pStyle"])
            if let ref = try properties.one("w:pStyle") {
                let named = try Self.styleReference(ref, type: "paragraph", styles: styles)
                try Self.apply(named, to: &defaultRun)
            }
        }
        guard node.children.first?.name == "w:pPr" || !node.children.contains(where: { $0.name == "w:pPr" }) else { throw F.unsupportedLayout }
        var runs: [Run] = [], pageBreak = false, drawing: WordNode?, sawContent = false
        for run in node.children where run.name == "w:r" {
            try check()
            try run.validate(["w:rPr", "w:t", "w:br", "w:drawing"])
            let props = try run.one("w:rPr")
            guard run.children.first?.name == "w:rPr" || props == nil else { throw F.unsupportedLayout }
            var style = defaultRun
            if let props {
                if let ref = try props.one("w:rStyle") {
                    let named = try Self.styleReference(ref, type: "character", styles: styles)
                    try Self.apply(named, to: &style)
                }
                try Self.apply(props, to: &style, allowReference: true)
            }
            for item in run.children where item.name != "w:rPr" {
                try check()
                if item.name == "w:br" {
                    try item.validate([], ["w:type"])
                    if item.attributes["w:type"] == "page" {
                        guard !sawContent, !pageBreak, drawing == nil else { throw F.unsupportedLayout }
                        pageBreak = true
                    } else {
                        guard item.attributes["w:type"] == nil || item.attributes["w:type"] == "textWrapping", drawing == nil else { throw F.unsupportedLayout }
                        runs.append(Run(text: "\n", size: style.size, family: style.family, bold: style.bold, italic: style.italic)); sawContent = true
                        characters += 1
                    }
                } else if item.name == "w:t" {
                    try item.validate([], ["xml:space"])
                    guard item.attributes["xml:space"] == nil || item.attributes["xml:space"] == "preserve",
                          drawing == nil, item.text.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 0xfffd && $0.value != 0xfffe && $0.value != 0xffff }) else { throw F.unsupportedLayout }
                    characters += item.text.utf16.count
                    runs.append(Run(text: item.text, size: style.size, family: style.family, bold: style.bold, italic: style.italic)); sawContent = true
                } else {
                    guard drawing == nil, !sawContent, !pageBreak else { throw F.unsupportedLayout }
                    drawing = item; sawContent = true
                }
                guard characters <= 20_000 else { throw F.resourceLimit }
            }
        }
        return (runs, pageBreak, drawing)
    }
    private struct NamedStyle {
        let type: String
        let formatting: WordNode
    }

    private static func readStyles(_ root: WordNode?, check: () throws -> Void) throws -> [String: NamedStyle] {
        guard let root else { return [:] }
        guard root.name == "w:styles", root.children.count <= 128 else { throw WordAdapter.Failure.unsupportedLayout }
        try root.validate(["w:style"])
        var styles: [String: NamedStyle] = [:]
        for child in root.children {
            try check()
            try child.validate(["w:name", "w:rPr"], ["w:type", "w:styleId"])
            if let name = try child.one("w:name") { try name.validate([], ["w:val"]) }
            guard let id = child.attributes["w:styleId"], !id.isEmpty, id.utf8.count <= 128, styles[id] == nil,
                  let type = child.attributes["w:type"], ["paragraph", "character"].contains(type),
                  let formatting = try child.one("w:rPr", required: true) else { throw WordAdapter.Failure.unsupportedLayout }
            var validated = Run(text: "")
            try apply(formatting, to: &validated)
            styles[id] = NamedStyle(type: type, formatting: formatting)
        }
        return styles
    }

    private static func styleReference(_ node: WordNode, type: String, styles: [String: NamedStyle]) throws -> WordNode {
        try node.validate([], ["w:val"])
        guard let id = node.attributes["w:val"], let style = styles[id], style.type == type else { throw WordAdapter.Failure.unsupportedLayout }
        return style.formatting
    }

    private static func apply(_ props: WordNode, to style: inout Run, allowReference: Bool = false) throws {
        typealias F = WordAdapter.Failure
        try props.validate(Set(["w:b", "w:i", "w:sz", "w:rFonts", "w:color"] + (allowReference ? ["w:rStyle"] : [])))
        for name in ["w:b", "w:i", "w:sz", "w:rFonts", "w:color"] { _ = try props.one(name) }
        if let bold = try props.one("w:b") { style.bold = try on(bold) }
        if let italic = try props.one("w:i") { style.italic = try on(italic) }
        if let size = try props.one("w:sz") {
            try size.validate([], ["w:val"]); style.size = try size.number("w:val") / 2
            guard (1...144).contains(style.size) else { throw F.unsupportedLayout }
        }
        if let fonts = try props.one("w:rFonts") {
            try fonts.validate([], ["w:ascii", "w:hAnsi"])
            guard let family = fonts.attributes["w:ascii"], ["Helvetica", "Times New Roman", "Courier"].contains(family),
                  fonts.attributes["w:hAnsi"] == nil || fonts.attributes["w:hAnsi"] == family else { throw F.unsupportedFont }
            style.family = family
        }
        if let color = try props.one("w:color") {
            try color.validate([], ["w:val"])
            guard ["000000", "auto"].contains(color.attributes["w:val"] ?? "") else { throw F.unsupportedLayout }
        }
    }

    private static func on(_ node: WordNode?) throws -> Bool {
        guard let node else { return false }; try node.validate([], ["w:val"])
        guard let value = node.attributes["w:val"] else { return true }
        guard ["1", "true", "on", "0", "false", "off"].contains(value) else { throw WordAdapter.Failure.unsupportedLayout }
        return ["1", "true", "on"].contains(value)
    }
    private static func picture(_ node: WordNode, package: ConversionOOXMLPackage) throws -> (data: Data, size: CGSize, target: String) {
        typealias F = WordAdapter.Failure
        func child(_ parent: WordNode, _ name: String) throws -> WordNode {
            guard let value = try parent.one(name, required: true) else { throw F.unsupportedLayout }; return value
        }
        try node.validate(["wp:inline"])
        let inline = try child(node, "wp:inline"); try inline.validate(["wp:extent", "wp:docPr", "a:graphic"]); try inline.ordered(["wp:extent", "wp:docPr", "a:graphic"])
        let extent = try child(inline, "wp:extent"); try extent.validate([], ["cx", "cy"])
        let size = CGSize(width: try extent.number("cx") / 12700, height: try extent.number("cy") / 12700)
        guard size.width > 0, size.height > 0, size.width <= 2048, size.height <= 2048 else { throw F.resourceLimit }
        let doc = try child(inline, "wp:docPr"); try doc.validate([], ["id", "name"]); _ = try doc.number("id")
        let graphic = try child(inline, "a:graphic"); try graphic.validate(["a:graphicData"])
        let data = try child(graphic, "a:graphicData"); try data.validate(["pic:pic"], ["uri"])
        guard data.attributes["uri"] == WordAdapter.pictureNS else { throw F.unsupportedLayout }
        let pic = try child(data, "pic:pic"); try pic.validate(["pic:nvPicPr", "pic:blipFill", "pic:spPr"]); try pic.ordered(["pic:nvPicPr", "pic:blipFill", "pic:spPr"])
        let nv = try child(pic, "pic:nvPicPr"); try nv.validate(["pic:cNvPr", "pic:cNvPicPr"]); try nv.ordered(["pic:cNvPr", "pic:cNvPicPr"])
        let name = try child(nv, "pic:cNvPr"); try name.validate([], ["id", "name"]); _ = try name.number("id")
        try child(nv, "pic:cNvPicPr").validate()
        let fill = try child(pic, "pic:blipFill"); try fill.validate(["a:blip", "a:stretch"]); try fill.ordered(["a:blip", "a:stretch"])
        let blip = try child(fill, "a:blip"); try blip.validate([], ["r:embed"])
        let stretch = try child(fill, "a:stretch"); try stretch.validate(["a:fillRect"]); try child(stretch, "a:fillRect").validate()
        let shape = try child(pic, "pic:spPr"); try shape.validate(["a:prstGeom"])
        let geometry = try child(shape, "a:prstGeom"); try geometry.validate(["a:avLst"], ["prst"])
        guard geometry.attributes["prst"] == "rect" else { throw F.unsupportedLayout }
        try child(geometry, "a:avLst").validate()
        guard let id = blip.attributes["r:embed"], let link = package.relationships[package.mainPart]?[id], link.kind == "image",
              let bytes = package.parts[link.target], ["image/png", "image/jpeg"].contains(package.contentTypes[link.target] ?? "") else { throw F.unsupportedLayout }
        return (bytes, size, link.target)
    }

    static func export(_ extraction: DocumentLayout.Extraction, check: () throws -> Void) throws -> String {
        typealias F = WordAdapter.Failure
        guard let first = extraction.pages.first else { throw F.noEditableText }
        let size = first.mediaBox.size
        guard size.width >= 72, size.height >= 72, size.width <= 2048, size.height <= 2048,
              extraction.pages.count <= 64 else { throw F.unsupportedLayout }
        var body = ""
        for (index, page) in extraction.pages.enumerated() {
            try check()
            guard page.mediaBox.size == size, page.mediaBox.origin == .zero else { throw F.unsupportedLayout }
            guard page.tableCandidates.isEmpty else { throw F.ambiguousTable }
            guard !page.nativeText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw F.noEditableText }
            let native = page.nativeText as NSString
            var position = 0
            body += "<w:p>"
            if index > 0 { body += "<w:r><w:br w:type=\"page\"/></w:r>" }
            for block in page.blocks {
                try check()
                guard let start = block.glyphs.first?.sourceIndex, let last = block.glyphs.last?.sourceIndex,
                      start >= position, last < native.length, start <= last,
                      Array(native.substring(with: NSRange(location: start, length: last - start + 1)).utf16) == Array(block.text.utf16),
                      Array(block.spans.map(\.text).joined().utf16) == Array(block.text.utf16) else { throw F.incompleteSourceEvidence }
                body += try serialized(Run(text: native.substring(with: NSRange(location: position, length: start - position))))
                for span in block.spans {
                    try check()
                    // T055's names are observations, not embedded-font identity proof.
                    body += try serialized(Run(text: span.text, size: span.fontSize, bold: span.bold, italic: span.italic))
                }
                position = last + 1
            }
            guard position > 0 else { throw F.noEditableText }
            body += try serialized(Run(text: native.substring(from: position)))
            body += "</w:p>"
        }
        body += "<w:sectPr><w:pgSz w:w=\"\(Int((size.width * 20).rounded()))\" w:h=\"\(Int((size.height * 20).rounded()))\"/><w:pgMar w:left=\"360\" w:right=\"360\" w:top=\"360\" w:bottom=\"360\"/></w:sectPr>"
        return body
    }
    static func exportReconstruction(_ pages: [[WordPDFSource.Item]], extraction: DocumentLayout.Extraction,
                                     check: () throws -> Void) throws -> [String: Data] {
        guard let size = extraction.pages.first?.mediaBox.size,
              (72...2048).contains(size.width), (72...2048).contains(size.height),
              extraction.pages.allSatisfy({ $0.mediaBox.size == size }) else {
            throw WordAdapter.Failure.unsupportedLayout
        }
        var body = ""
        var images: [Data] = []
        for (index, page) in pages.enumerated() {
            try check()
            if index > 0 { body += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>" }
            for item in page {
                try check()
                switch item {
                case .text(let block):
                    body += try paragraph(block, check: check)
                case .table(let widths, let rows):
                    body += try ruledTable(widths: widths, rows: rows, check: check)
                case .image(let png, let size):
                    images.append(png)
                    body += inlineImage(id: images.count, size: size)
                }
            }
        }
        let width = Int((size.width * 20).rounded())
        let height = Int((size.height * 20).rounded())
        body += """
        <w:sectPr><w:pgSz w:w="\(width)" w:h="\(height)"/><w:pgMar w:top="360" w:right="360" w:bottom="360" w:left="360" w:header="0" w:footer="0" w:gutter="0"/></w:sectPr>
        """
        return WordAdapter.packageParts(body: body, images: images)
    }

    private static func paragraph(_ block: DocumentLayout.Block, check: () throws -> Void) throws -> String {
        guard block.spans.map(\.text).joined() == block.text else { throw WordAdapter.Failure.incompleteSourceEvidence }
        var runs = ""
        for span in block.spans {
            try check()
            runs += try serialized(Run(text: span.text, size: span.fontSize))
        }
        return "<w:p>\(runs)</w:p>"
    }

    private static func ruledTable(widths: [CGFloat], rows: [[DocumentLayout.Block]],
                                   check: () throws -> Void) throws -> String {
        let twips = widths.map { Int($0 * 20) }
        let grid = twips.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        let borders = ["top", "left", "bottom", "right", "insideH", "insideV"].map {
            "<w:\($0) w:val=\"single\" w:sz=\"8\" w:color=\"000000\"/>"
        }.joined()
        var xml = """
        <w:tbl><w:tblPr><w:tblW w:w="\(twips.reduce(0, +))" w:type="dxa"/><w:tblBorders>\(borders)</w:tblBorders><w:tblLayout w:type="fixed"/></w:tblPr><w:tblGrid>\(grid)</w:tblGrid>
        """
        for row in rows {
            xml += "<w:tr>"
            for (width, block) in zip(twips, row) {
                xml += "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/></w:tcPr>"
                xml += try paragraph(block, check: check)
                xml += "</w:tc>"
            }
            xml += "</w:tr>"
        }
        return xml + "</w:tbl>"
    }

    private static func inlineImage(id: Int, size: CGSize) -> String {
        let extent = "cx=\"\(Int(size.width * 12_700))\" cy=\"\(Int(size.height * 12_700))\""
        return """
        <w:p><w:r><w:drawing><wp:inline><wp:extent \(extent)/><wp:docPr id="\(id)" name="Image \(id)"/><a:graphic><a:graphicData uri="\(WordAdapter.pictureNS)"><pic:pic><pic:nvPicPr><pic:cNvPr id="\(id)" name="Image \(id)"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed="image\(id)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext \(extent)/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
        """
    }

    private static func serialized(_ run: Run) throws -> String {
        guard !run.text.isEmpty else { return "" }
        guard (1...144).contains(run.size), run.text.unicodeScalars.allSatisfy({ $0.value == 10 || $0.value == 13 || $0.value == 9 || ($0.value >= 32 && $0.value != 0xfffe && $0.value != 0xffff) }) else {
            throw WordAdapter.Failure.unsupportedLayout
        }
        // LF is an explicit line break. CR and tabs have no proven Word layout
        // semantics here; refuse them and non-half-point sizes instead of rounding.
        guard !run.text.contains("\t"), !run.text.contains("\r"), run.size * 2 == (run.size * 2).rounded() else { throw WordAdapter.Failure.unsupportedLayout }
        let text = run.text.components(separatedBy: "\n").map {
            "<w:t xml:space=\"preserve\">" + WordXML.escape($0) + "</w:t>"
        }.joined(separator: "<w:br/>")
        return "<w:r><w:rPr><w:rFonts w:ascii=\"Helvetica\" w:hAnsi=\"Helvetica\"/><w:sz w:val=\"\(Int(run.size * 2))\"/>" + (run.bold ? "<w:b/>" : "") + (run.italic ? "<w:i/>" : "") + "</w:rPr>" + text + "</w:r>"
    }
}
