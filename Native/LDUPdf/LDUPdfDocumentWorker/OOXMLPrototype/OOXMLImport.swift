#if DEBUG
import CoreGraphics
import CoreText
import Foundation
import ImageIO

nonisolated struct OOXMLRun { let text: String; var size: Double = 12; var bold = false; var italic = false }
nonisolated enum OOXMLPaint {
    case text([OOXMLRun], CGRect)
    case image(Data, CGRect)
    case rectangle(CGRect)
}
nonisolated struct OOXMLPage { let size: CGSize; var paints: [OOXMLPaint] = [] }
nonisolated struct OOXMLSheetSelection {
    let sheetOrdinal: Int
    let first: OOXMLCell, last: OOXMLCell
    func contains(_ cell: OOXMLCell) -> Bool {
        (first.row...last.row).contains(cell.row) && (first.column...last.column).contains(cell.column)
    }
}

/// Small fixed-layout compositor. Unsupported layout/overflow is a typed refusal,
/// never a clipped "successful" document. Coordinates are top-left points here.
nonisolated enum OOXMLImport {
    static func word(_ package: OOXMLPackage, safePoint: () throws -> Void) throws -> [OOXMLPage] {
        let path = try package.main("word/document.xml"), root = try package.xml(path, safePoint: safePoint)
        try root.allow([
            OOXMLNS.word: Set("document body p pPr r rPr b i sz rFonts color t br tbl tblPr tblGrid gridCol tr tc tcPr tcW gridSpan sectPr pgSz pgMar drawing".split(separator: " ").map(String.init)),
            OOXMLNS.wordDrawing: ["inline", "extent", "docPr", "cNvGraphicFramePr"],
            OOXMLNS.drawing: ["graphic", "graphicData", "blip", "stretch", "fillRect", "xfrm", "off", "ext", "prstGeom", "avLst"],
            OOXMLNS.picture: ["pic", "nvPicPr", "cNvPr", "cNvPicPr", "blipFill", "spPr"]])
        try root.allowAttributes(["b": ["val"], "i": ["val"], "sz": ["val"], "rFonts": ["ascii", "hAnsi"], "color": ["val"], "t": ["space"],
            "br": ["type"], "gridCol": ["w"], "gridSpan": ["val"], "pgSz": ["w", "h"], "pgMar": ["top", "bottom", "left", "right"],
            "extent": ["cx", "cy"], "docPr": ["id", "name"], "cNvPr": ["id", "name"], "graphicData": ["uri"], "blip": ["embed"],
            "off": ["x", "y"], "ext": ["cx", "cy"], "prstGeom": ["prst"]])
        try root.allowChildren(["document": ["body"], "body": ["p", "tbl", "sectPr"], "p": ["pPr", "r"], "r": ["rPr", "t", "br", "drawing"],
            "rPr": ["b", "i", "sz", "rFonts", "color"], "tbl": ["tblPr", "tblGrid", "tr"], "tblGrid": ["gridCol"], "tr": ["tc"], "tc": ["tcPr", "p"],
            "tcPr": ["gridSpan"], "sectPr": ["pgSz", "pgMar"], "drawing": ["inline"], "inline": ["extent", "docPr", "cNvGraphicFramePr", "graphic"],
            "graphic": ["graphicData"], "graphicData": ["pic"], "pic": ["nvPicPr", "blipFill", "spPr"], "nvPicPr": ["cNvPr", "cNvPicPr"],
            "blipFill": ["blip", "stretch"], "stretch": ["fillRect"], "spPr": ["prstGeom"], "prstGeom": ["avLst"]],
            repeating: ["r": ["t", "br"]])
        guard root.uri == OOXMLNS.word, root.name == "document", let body = root.child("body"),
              body.children.filter({ $0.name == "sectPr" }).count == 1, body.children.last?.name == "sectPr",
              let section = body.child("sectPr"), let page = section.child("pgSz"), let margins = section.child("pgMar") else { throw OperationError(code: .unsupportedContent) }
        let size = CGSize(width: try page.number("w") / 20, height: try page.number("h") / 20)
        try checkSize(size)
        let left = try margins.number("left") / 20, right = try margins.number("right") / 20
        let top = try margins.number("top") / 20, bottom = try margins.number("bottom") / 20
        guard [left, right, top, bottom].allSatisfy({ $0 >= 0 }), left + right < size.width, top + bottom < size.height else { throw OperationError(code: .unsupportedContent) }
        let width = size.width - left - right
        var pages = [OOXMLPage(size: size)], y = top
        func newPage() { pages.append(OOXMLPage(size: size)); y = top }
        func reserve(_ height: Double) throws {
            guard height > 0, height <= size.height - top - bottom else { throw OperationError(code: .fidelityRequiresReview) }
            if y + height > size.height - bottom { newPage() }
            guard pages.count <= 64 else { throw OperationError(code: .resourceLimit) }
        }
        for node in body.children {
            try safePoint()
            if node.name == "sectPr" { continue }
            if node.name == "p" {
                // Only a leading page break is supported. Splitting arbitrary
                // interleaved runs needs real flow layout, not moving content.
                let ordered = node.children.filter { $0.name == "r" }.flatMap(\.children)
                let breaks = ordered.indices.filter { ordered[$0].name == "br" }
                if breaks.count > 1 || breaks.contains(where: { index in ordered[..<index].contains(where: { $0.name == "t" || $0.name == "drawing" }) }) {
                    throw OperationError(code: .fidelityRequiresReview)
                }
                guard node.descendants("drawing").isEmpty || node.descendants("t").isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
                for br in node.descendants("br") { guard br.attribute("type") == "page" else { throw OperationError(code: .fidelityRequiresReview) }; newPage() }
                let runs = try wordRuns(node)
                if !runs.isEmpty {
                    let height = try textHeight(runs, width: width) + 6; try reserve(height)
                    pages[pages.count - 1].paints.append(.text(runs, CGRect(x: left, y: y, width: width, height: height))); y += height
                }
                for drawing in node.descendants("drawing") {
                    guard drawing.descendants("extent").count == 1, drawing.descendants("blip").count == 1,
                          let extent = drawing.descendants("extent").first, let blip = drawing.descendants("blip").first else { throw OperationError(code: .unsupportedContent) }
                    let imageWidth = try extent.number("cx") / 12700, imageHeight = try extent.number("cy") / 12700
                    guard imageWidth > 0, imageWidth <= width else { throw OperationError(code: .fidelityRequiresReview) }
                    try reserve(imageHeight)
                    let target = try package.target(blip.attribute("r:embed"), owner: path, kind: "image")
                    let bytes = try OOXMLPackage.require(package.parts[target]); _ = try image(bytes)
                    pages[pages.count - 1].paints.append(.image(bytes, CGRect(x: left, y: y, width: imageWidth, height: imageHeight))); y += imageHeight + 6
                }
            } else if node.name == "tbl" {
                let columns = try OOXMLPackage.require(node.child("tblGrid")).children.map { try $0.number("w") / 20 }
                guard !columns.isEmpty, columns.count <= 16, columns.allSatisfy({ $0 > 8 }), columns.reduce(0, +) <= width else { throw OperationError(code: .fidelityRequiresReview) }
                let rows = node.children.filter { $0.name == "tr" }; guard rows.count <= 128 else { throw OperationError(code: .resourceLimit) }
                for row in rows {
                    var column = 0, cells: [(Double, Double, [OOXMLRun])] = [], rowHeight = 24.0
                    for cell in row.children {
                        guard cell.name == "tc", cell.descendants("drawing").isEmpty, cell.descendants("tbl").isEmpty else { throw OperationError(code: .unsupportedContent) }
                        let span = try cell.child("tcPr")?.child("gridSpan")?.number("val", default: 1) ?? 1
                        guard span.rounded() == span, span >= 1, column + Int(span) <= columns.count else { throw OperationError(code: .unsupportedContent) }
                        let cellWidth = columns[column..<(column + Int(span))].reduce(0, +)
                        guard cell.children.filter({ $0.name == "p" }).count == 1 else { throw OperationError(code: .fidelityRequiresReview) }
                        // A cell has no modeled line/page/column flow. Validate
                        // before wordRuns joins repeated t nodes, otherwise
                        // A<br/>B would silently become AB. Namespace/grammar
                        // validation above still owns structural typed errors.
                        guard cell.descendants("br").isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
                        let runs = try wordRuns(cell), x = left + columns[..<column].reduce(0, +)
                        rowHeight = max(rowHeight, try textHeight(runs, width: cellWidth - 8) + 8)
                        cells.append((x, cellWidth, runs)); column += Int(span)
                    }
                    guard column == columns.count else { throw OperationError(code: .unsupportedContent) }
                    try reserve(rowHeight)
                    for (x, cellWidth, runs) in cells {
                        pages[pages.count - 1].paints.append(.rectangle(CGRect(x: x, y: y, width: cellWidth, height: rowHeight)))
                        pages[pages.count - 1].paints.append(.text(runs, CGRect(x: x + 4, y: y + 4, width: cellWidth - 8, height: rowHeight - 8)))
                    }
                    y += rowHeight
                }
            } else { throw OperationError(code: .unsupportedContent) }
        }
        return pages
    }

    static func wordRuns(_ node: OOXMLNode) throws -> [OOXMLRun] {
        try node.descendants("r").compactMap { run in
            let strings = run.children.filter { $0.name == "t" }.map(\.allText).joined()
            guard !strings.isEmpty else { return nil }
            let props = run.child("rPr")
            if let font = props?.child("rFonts")?.attribute("ascii"), !["Arial", "Helvetica", "Calibri"].contains(font) { throw OperationError(code: .fidelityRequiresReview) }
            if let font = props?.child("rFonts")?.attribute("hAnsi"), !["Arial", "Helvetica", "Calibri"].contains(font) { throw OperationError(code: .fidelityRequiresReview) }
            if let ascii = props?.child("rFonts")?.attribute("ascii"), let ansi = props?.child("rFonts")?.attribute("hAnsi"), ascii != ansi { throw OperationError(code: .fidelityRequiresReview) }
            if let color = props?.child("color")?.attribute("val"), color != "000000", color != "auto" { throw OperationError(code: .fidelityRequiresReview) }
            let size = try props?.child("sz")?.number("val", default: 24) ?? 24
            guard size >= 12, size <= 144 else { throw OperationError(code: .fidelityRequiresReview) }
            return OOXMLRun(text: strings, size: size / 2, bold: try on(props?.child("b")), italic: try on(props?.child("i")))
        }
    }

    static func sheet(_ package: OOXMLPackage, selection: OOXMLSheetSelection? = nil, safePoint: () throws -> Void) throws -> [OOXMLPage] {
        let path = try package.main("xl/workbook.xml"), workbook = try package.xml(path, safePoint: safePoint)
        try workbook.allow([OOXMLNS.sheet: ["workbook", "sheets", "sheet", "bookViews", "workbookView", "calcPr"]])
        try workbook.allowAttributes(["sheet": ["name", "sheetId", "id", "state"]])
        try workbook.allowChildren(["workbook": ["sheets"], "sheets": ["sheet"]])
        let sheets = workbook.descendants("sheet"); guard !sheets.isEmpty, sheets.count <= 32 else { throw OperationError(code: .resourceLimit) }
        if let selection {
            guard sheets.indices.contains(selection.sheetOrdinal), selection.first.row > 0, selection.first.column > 0,
                  selection.first.row <= selection.last.row, selection.first.column <= selection.last.column,
                  selection.last.row <= 1000, selection.last.column <= 8 else { throw OperationError(code: .unsupportedContent) }
        }
        var strings: [String] = []
        if let shared = package.relationships[path]?.values.first(where: { $0.kind == "sharedStrings" }) {
            let tree = try package.xml(shared.target, safePoint: safePoint)
            try tree.allow([OOXMLNS.sheet: ["sst", "si", "t"]]); strings = tree.children.map { $0.children.filter { $0.name == "t" }.map(\.allText).joined() }
            try tree.allowAttributes(["sst": ["count", "uniqueCount"], "t": ["space"]])
            try tree.allowChildren(["sst": ["si"], "si": ["t"]])
        }
        // Basic bold/italic font style only; unsupported number formats, colors,
        // fills/borders must be reviewed, never quietly mapped to general text.
        var styles: [OOXMLRun] = [OOXMLRun(text: "")]
        if let link = package.relationships[path]?.values.first(where: { $0.kind == "styles" }) {
            let tree = try package.xml(link.target, safePoint: safePoint)
            try tree.allow([OOXMLNS.sheet: Set("styleSheet fonts font name sz b i color fills fill patternFill borders border left right top bottom diagonal cellStyleXfs cellXfs xf cellStyles cellStyle".split(separator: " ").map(String.init))])
            try tree.allowAttributes(["fonts": ["count"], "name": ["val"], "sz": ["val"], "b": ["val"], "i": ["val"], "color": ["rgb"],
                "cellXfs": ["count"], "xf": ["fontId", "numFmtId", "fillId", "borderId"]])
            try tree.allowChildren(["styleSheet": ["fonts", "cellXfs"], "fonts": ["font"], "font": ["name", "sz", "b", "i", "color"], "cellXfs": ["xf"]])
            let fonts = try OOXMLPackage.require(tree.child("fonts")).children
            styles = try OOXMLPackage.require(tree.child("cellXfs")).children.map { xf in
                let fontID = try xf.number("fontId", default: 0)
                guard fontID.rounded() == fontID, fontID >= 0, Int(fontID) < fonts.count,
                      try xf.number("numFmtId", default: 0) == 0,
                      try xf.number("fillId", default: 0) == 0,
                      try xf.number("borderId", default: 0) == 0 else { throw OperationError(code: .fidelityRequiresReview) }
                let font = fonts[Int(fontID)], size = try font.child("sz")?.number("val", default: 12) ?? 12
                guard size >= 6, size <= 36 else { throw OperationError(code: .fidelityRequiresReview) }
                if let name = font.child("name")?.attribute("val"), !["Arial", "Helvetica", "Calibri"].contains(name) { throw OperationError(code: .fidelityRequiresReview) }
                if let color = font.child("color"), color.attribute("rgb") != "FF000000" && color.attribute("rgb") != "000000" {
                    throw OperationError(code: .fidelityRequiresReview)
                }
                return OOXMLRun(text: "", size: size, bold: try on(font.child("b")), italic: try on(font.child("i")))
            }
        }
        var pages: [OOXMLPage] = []
        for (ordinal, sheet) in sheets.enumerated() {
            if let selection, selection.sheetOrdinal != ordinal { continue }
            try safePoint()
            guard sheet.attribute("state") == nil || sheet.attribute("state") == "visible" else { throw OperationError(code: .fidelityRequiresReview) }
            let target = try package.target(sheet.attribute("r:id"), owner: path, kind: "worksheet")
            let tree = try package.xml(target, safePoint: safePoint)
            try tree.allow([OOXMLNS.sheet: ["worksheet", "sheetData", "row", "c", "v", "f", "is", "t", "mergeCells", "mergeCell", "dimension"]])
            try tree.allowAttributes(["row": ["r", "hidden", "ht"], "c": ["r", "t", "s"], "t": ["space"], "mergeCells": ["count"], "mergeCell": ["ref"], "dimension": ["ref"]])
            try tree.allowChildren(["worksheet": ["sheetData", "mergeCells", "dimension"], "sheetData": ["row"], "row": ["c"], "c": ["v", "f", "is"], "is": ["t"], "mergeCells": ["mergeCell"]])
            var cells: [OOXMLCell: OOXMLRun] = [:]
            for row in tree.descendants("row") {
                guard row.attribute("hidden") == nil, row.attribute("ht") == nil else { throw OperationError(code: .fidelityRequiresReview) }
                for cell in row.children {
                    let coordinate = try OOXMLCell(OOXMLPackage.require(cell.attribute("r")))
                    guard cells[coordinate] == nil, coordinate.row <= 1000, coordinate.column <= 8 else { throw OperationError(code: .resourceLimit) }
                    let formula = cell.child("f")
                    if let formula {
                        let f = formula.allText.uppercased()
                        guard formula.attributes.isEmpty, !f.contains("["), !f.contains(":" + "/"), !f.contains("\\"), !f.contains("!"), !f.contains("HTTP"), !f.contains("WEBSERVICE"), !f.contains("DDE"), !f.contains("HYPERLINK") else { throw OperationError(code: .unsupportedContent) }
                        guard let cache = cell.child("v"), !cache.allText.isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
                    }
                    let value: String
                    switch cell.attribute("t") ?? "n" {
                    case "inlineStr":
                        guard formula == nil else { throw OperationError(code: .unsupportedContent) }
                        value = try OOXMLPackage.require(cell.child("is")).children.filter { $0.name == "t" }.map(\.allText).joined()
                    case "s":
                        guard formula == nil, let index = Int(try OOXMLPackage.require(cell.child("v")).allText), strings.indices.contains(index) else { throw OperationError(code: .unsupportedContent) }; value = strings[index]
                    case "str": value = try OOXMLPackage.require(cell.child("v")).allText
                    case "b":
                        let raw = try OOXMLPackage.require(cell.child("v")).allText
                        guard ["0", "1"].contains(raw) else { throw OperationError(code: .unsupportedContent) }; value = raw == "1" ? "TRUE" : "FALSE"
                    case "n":
                        let raw = try OOXMLPackage.require(cell.child("v")).allText
                        guard let number = Double(raw), number.isFinite else { throw OperationError(code: .unsupportedContent) }; value = raw
                    default: throw OperationError(code: .unsupportedContent)
                    }
                    let styleID = try cell.number("s", default: 0)
                    guard styleID.rounded() == styleID, styleID >= 0, Int(styleID) < styles.count else { throw OperationError(code: .unsupportedContent) }
                    let style = styles[Int(styleID)]
                    cells[coordinate] = OOXMLRun(text: value, size: style.size, bold: style.bold, italic: style.italic)
                }
            }
            var spans: [OOXMLCell: OOXMLCell] = [:], covered = Set<OOXMLCell>()
            for merge in tree.descendants("mergeCell") {
                let range = try OOXMLPackage.require(merge.attribute("ref")).split(separator: ":")
                guard range.count == 2 else { throw OperationError(code: .unsupportedContent) }
                let start = try OOXMLCell(String(range[0])), end = try OOXMLCell(String(range[1]))
                guard start.row <= end.row, start.column <= end.column, end.row <= 1000, end.column <= 8,
                      (start.row - 1) / 25 == (end.row - 1) / 25 else { throw OperationError(code: .fidelityRequiresReview) }
                for row in start.row...end.row { for column in start.column...end.column {
                    let c = OOXMLCell(row: row, column: column)
                    guard covered.insert(c).inserted, c == start || cells[c] == nil else { throw OperationError(code: .fidelityRequiresReview) }
                } }
                spans[start] = end
            }
            if let selection {
                for (start, end) in spans {
                    let intersects = start.row <= selection.last.row && end.row >= selection.first.row && start.column <= selection.last.column && end.column >= selection.first.column
                    if intersects && !(selection.contains(start) && selection.contains(end)) { throw OperationError(code: .fidelityRequiresReview) }
                }
                cells = cells.filter { selection.contains($0.key) }
            }
            let lastRow = selection?.last.row ?? max(cells.keys.map(\.row).max() ?? 1, spans.values.map(\.row).max() ?? 1)
            let firstRow = selection?.first.row ?? 1, firstColumn = selection?.first.column ?? 1
            for base in stride(from: firstRow, through: lastRow, by: 25) {
                var page = OOXMLPage(size: CGSize(width: 612, height: 792))
                for coordinate in cells.keys.sorted() where coordinate.row >= base && coordinate.row < base + 25 {
                    if covered.contains(coordinate), spans[coordinate] == nil { continue }
                    let end = spans[coordinate] ?? coordinate
                    let rect = CGRect(x: 36 + Double(coordinate.column - firstColumn) * 67, y: 36 + Double(coordinate.row - base) * 28,
                        width: Double(end.column - coordinate.column + 1) * 67, height: Double(end.row - coordinate.row + 1) * 28)
                    page.paints.append(.rectangle(rect))
                    page.paints.append(.text([cells[coordinate]!], rect.insetBy(dx: 4, dy: 4)))
                }
                pages.append(page)
                guard pages.count <= 128 else { throw OperationError(code: .resourceLimit) }
            }
        }
        return pages
    }

    static func presentation(_ package: OOXMLPackage, safePoint: () throws -> Void) throws -> [OOXMLPage] {
        let path = try package.main("ppt/presentation.xml"), root = try package.xml(path, safePoint: safePoint)
        try root.allow([OOXMLNS.presentation: ["presentation", "sldIdLst", "sldId", "sldSz", "notesSz"]])
        try root.allowAttributes(["sldId": ["id"], "sldSz": ["cx", "cy"], "notesSz": ["cx", "cy"]])
        try root.allowChildren(["presentation": ["sldIdLst", "sldSz", "notesSz"], "sldIdLst": ["sldId"]])
        let dimensions = try OOXMLPackage.require(root.child("sldSz"))
        let size = CGSize(width: try dimensions.number("cx") / 12700, height: try dimensions.number("cy") / 12700); try checkSize(size)
        let slides = root.descendants("sldId"); guard !slides.isEmpty, slides.count <= 64 else { throw OperationError(code: .resourceLimit) }
        return try slides.map { slide in
            try safePoint()
            let target = try package.target(slide.attribute("r:id"), owner: path, kind: "slide"), tree = try package.xml(target, safePoint: safePoint)
            try tree.allow([
                OOXMLNS.presentation: Set("sld cSld spTree nvGrpSpPr cNvPr cNvGrpSpPr nvPr grpSpPr sp nvSpPr cNvSpPr spPr txBody pic nvPicPr cNvPicPr blipFill clrMapOvr".split(separator: " ").map(String.init)),
                OOXMLNS.drawing: Set("xfrm off ext prstGeom avLst noFill solidFill srgbClr ln bodyPr lstStyle p pPr r rPr t endParaRPr blip stretch fillRect masterClrMapping".split(separator: " ").map(String.init))])
            try tree.allowAttributes(["cNvPr": ["id", "name"], "cNvSpPr": ["txBox"], "off": ["x", "y"], "ext": ["cx", "cy"], "prstGeom": ["prst"],
                "rPr": ["sz", "b", "i", "lang"], "bodyPr": ["lIns", "rIns", "tIns", "bIns"], "blip": ["embed"]])
            try tree.allowChildren(["sld": ["cSld"], "cSld": ["spTree"], "spTree": ["nvGrpSpPr", "grpSpPr", "sp", "pic"],
                "nvGrpSpPr": ["cNvPr", "cNvGrpSpPr", "nvPr"], "sp": ["nvSpPr", "spPr", "txBody"], "nvSpPr": ["cNvPr", "cNvSpPr", "nvPr"],
                "spPr": ["xfrm", "prstGeom", "noFill"], "xfrm": ["off", "ext"], "prstGeom": ["avLst"], "txBody": ["bodyPr", "lstStyle", "p"],
                "p": ["pPr", "r", "endParaRPr"], "r": ["rPr", "t"], "pic": ["nvPicPr", "blipFill", "spPr"], "nvPicPr": ["cNvPr", "cNvPicPr", "nvPr"],
                "blipFill": ["blip", "stretch"], "stretch": ["fillRect"]])
            guard tree.name == "sld", let spTree = tree.child("cSld")?.child("spTree") else { throw OperationError(code: .unsupportedContent) }
            guard spTree.child("grpSpPr")?.children.isEmpty != false else { throw OperationError(code: .fidelityRequiresReview) }
            var page = OOXMLPage(size: size)
            for shape in spTree.children where shape.name == "sp" || shape.name == "pic" {
                let properties = try OOXMLPackage.require(shape.child("spPr")), transform = try OOXMLPackage.require(properties.child("xfrm"))
                guard transform.attribute("rot") == nil, transform.attribute("flipH") == nil, transform.attribute("flipV") == nil else { throw OperationError(code: .fidelityRequiresReview) }
                let off = try OOXMLPackage.require(transform.child("off")), ext = try OOXMLPackage.require(transform.child("ext"))
                let rect = CGRect(x: try off.number("x") / 12700, y: try off.number("y") / 12700, width: try ext.number("cx") / 12700, height: try ext.number("cy") / 12700)
                try checkRect(rect, size: size)
                if let geometry = properties.child("prstGeom"), geometry.attribute("prst") != "rect" { throw OperationError(code: .unsupportedContent) }
                if properties.child("solidFill") != nil || properties.child("ln") != nil { throw OperationError(code: .fidelityRequiresReview) }
                if shape.name == "pic" {
                    let blip = try OOXMLPackage.require(shape.child("blipFill")?.child("blip"))
                    let imagePath = try package.target(blip.attribute("r:embed"), owner: target, kind: "image")
                    let bytes = try OOXMLPackage.require(package.parts[imagePath]); _ = try image(bytes); page.paints.append(.image(bytes, rect))
                } else if let body = shape.child("txBody") {
                    guard let bodyProperties = body.child("bodyPr"),
                          ["lIns", "rIns", "tIns", "bIns"].allSatisfy({ bodyProperties.attribute($0) == "0" }),
                          bodyProperties.attributes.keys.allSatisfy({ ["lIns", "rIns", "tIns", "bIns"].contains($0) }) else { throw OperationError(code: .fidelityRequiresReview) }
                    var runs: [OOXMLRun] = []
                    for paragraph in body.children where paragraph.name == "p" {
                        if let properties = paragraph.child("pPr"), !properties.attributes.isEmpty || !properties.children.isEmpty { throw OperationError(code: .fidelityRequiresReview) }
                        if !runs.isEmpty { runs.append(OOXMLRun(text: "\n")) }
                        for run in paragraph.children where run.name == "r" {
                            let props = run.child("rPr"), size = try props?.number("sz", default: 1200) ?? 1200
                            if let props, !props.children.isEmpty { throw OperationError(code: .fidelityRequiresReview) }
                            for key in ["b", "i"] { if let value = props?.attribute(key), !["0", "1"].contains(value) { throw OperationError(code: .fidelityRequiresReview) } }
                            guard size >= 600, size <= 7200 else { throw OperationError(code: .fidelityRequiresReview) }
                            runs.append(OOXMLRun(text: try OOXMLPackage.require(run.child("t")).allText, size: size / 100, bold: props?.attribute("b") == "1", italic: props?.attribute("i") == "1"))
                        }
                    }
                    page.paints.append(.text(runs, rect))
                } else { page.paints.append(.rectangle(rect)) }
            }
            return page
        }
    }

    static func render(_ pages: [OOXMLPage], safePoint: () throws -> Void) throws -> Data {
        guard !pages.isEmpty, pages.count <= 128 else { throw OperationError(code: .resourceLimit) }
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output) else { throw OperationError(code: .verificationFailed) }
        var box = CGRect(origin: .zero, size: pages[0].size)
        guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw OperationError(code: .verificationFailed) }
        for page in pages {
            try safePoint(); try checkSize(page.size)
            var mediaBox = CGRect(origin: .zero, size: page.size)
            let mediaData = withUnsafeBytes(of: &mediaBox) { Data($0) }
            context.beginPDFPage([kCGPDFContextMediaBox as String: mediaData] as CFDictionary)
            for paint in page.paints {
                try safePoint()
                switch paint {
                case .text(let runs, let rect):
                    try checkRect(rect, size: page.size)
                    let attributed = attributed(runs), setter = CTFramesetterCreateWithAttributedString(attributed)
                    let needed = try textHeight(runs, width: rect.width)
                    guard needed <= rect.height + 0.5 else { throw OperationError(code: .fidelityRequiresReview) }
                    let target = CGRect(x: rect.minX, y: page.size.height - rect.maxY, width: rect.width, height: rect.height)
                    let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: attributed.length), CGPath(rect: target, transform: nil), nil)
                    let visible = CTFrameGetVisibleStringRange(frame)
                    guard visible.length == attributed.length else { throw OperationError(code: .fidelityRequiresReview) }
                    context.textMatrix = .identity; CTFrameDraw(frame, context)
                case .image(let bytes, let rect):
                    try checkRect(rect, size: page.size)
                    context.draw(try image(bytes), in: CGRect(x: rect.minX, y: page.size.height - rect.maxY, width: rect.width, height: rect.height))
                case .rectangle(let rect):
                    try checkRect(rect, size: page.size); context.setStrokeColor(CGColor(gray: 0, alpha: 1)); context.setLineWidth(0.5)
                    context.stroke(CGRect(x: rect.minX, y: page.size.height - rect.maxY, width: rect.width, height: rect.height))
                }
            }
            context.endPDFPage()
            guard output.length <= 16 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
        }
        context.closePDF(); return output as Data
    }
    static func attributed(_ runs: [OOXMLRun]) -> NSAttributedString {
        let result = NSMutableAttributedString(string: "")
        for run in runs {
            let name = run.bold ? (run.italic ? "Helvetica-BoldOblique" : "Helvetica-Bold") : (run.italic ? "Helvetica-Oblique" : "Helvetica")
            let font = CTFontCreateWithName(name as CFString, run.size, nil)
            result.append(NSAttributedString(string: run.text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)]))
        }
        return result
    }
    private static func on(_ node: OOXMLNode?) throws -> Bool {
        guard let node else { return false }
        switch node.attribute("val") ?? "1" {
        case "1", "true", "on": return true
        case "0", "false", "off": return false
        default: throw OperationError(code: .unsupportedContent)
        }
    }
    static func textHeight(_ runs: [OOXMLRun], width: Double) throws -> Double {
        guard width > 0 else { throw OperationError(code: .unsupportedContent) }
        let setter = CTFramesetterCreateWithAttributedString(attributed(runs))
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil, CGSize(width: width, height: 10000), nil)
        return max(1, ceil(size.height))
    }
    static func image(_ data: Data) throws -> CGImage {
        guard data.count <= 2 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, let type = CGImageSourceGetType(source) as String?, ["public.png", "public.jpeg"].contains(type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber, let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.intValue > 0, height.intValue > 0 else { throw OperationError(code: .unsupportedContent) }
        guard width.intValue <= 4096, height.intValue <= 4096, width.intValue * height.intValue <= 16_000_000 else { throw OperationError(code: .resourceLimit) }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { throw OperationError(code: .unsupportedContent) }
        return image
    }
    static func checkSize(_ size: CGSize) throws {
        guard size.width.isFinite, size.height.isFinite, (72...2000).contains(size.width), (72...2000).contains(size.height) else { throw OperationError(code: .unsupportedContent) }
    }
    static func checkRect(_ rect: CGRect, size: CGSize) throws {
        guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite), rect.width > 0, rect.height > 0,
              rect.minX >= 0, rect.minY >= 0, rect.maxX <= size.width + 0.01, rect.maxY <= size.height + 0.01 else { throw OperationError(code: .fidelityRequiresReview) }
    }
}

nonisolated struct OOXMLCell: Hashable, Comparable {
    let row: Int, column: Int
    init(row: Int, column: Int) { self.row = row; self.column = column }
    init(_ address: String) throws {
        var column = 0, digits = "", reachedDigits = false
        for character in address.utf8 {
            if (65...90).contains(character), !reachedDigits {
                guard column < 1000 else { throw OperationError(code: .resourceLimit) }; column = column * 26 + Int(character - 64)
            } else if (48...57).contains(character) { reachedDigits = true; digits.append(Character(UnicodeScalar(character))) }
            else { throw OperationError(code: .unsupportedContent) }
        }
        guard column > 0, let row = Int(digits), row > 0 else { throw OperationError(code: .unsupportedContent) }
        self.row = row; self.column = column
    }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.row == rhs.row ? lhs.column < rhs.column : lhs.row < rhs.row }
}
#endif
