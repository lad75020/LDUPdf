#if DEBUG
import CoreGraphics
import Foundation
import PDFKit
import ZIPFoundation

/// DEBUG feasibility writer. Stages are candidates for independent review, not
/// production conversions or publication/consent receipts.
nonisolated enum OOXMLExport {
    static func inspect(_ bytes: Data, safePoint: () throws -> Void) throws -> [OOXMLPDFPage] {
        guard bytes.count <= 16 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
        try QualificationContentGate.inspect(bytes)
        guard let provider = CGDataProvider(data: bytes as CFData), let cgDocument = CGPDFDocument(provider),
              let catalog = cgDocument.catalog else { throw OperationError(code: .invalidPDF) }
        for key in ["AcroForm", "Perms", "Outlines", "Names", "Metadata", "OCProperties", "AF", "PageLabels", "StructTreeRoot"] {
            var object: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(catalog, key, &object) { throw OperationError(code: .fidelityRequiresReview) }
        }
        guard let document = PDFDocument(data: bytes), !document.isLocked, !document.isEncrypted,
              document.allowsCopying, document.pageCount > 0, document.pageCount <= 64 else { throw OperationError(code: .permissionDenied) }
        if let attrs = document.documentAttributes,
           [PDFDocumentAttribute.titleAttribute, .authorAttribute, .subjectAttribute, .keywordsAttribute].contains(where: { attrs[$0] != nil }) {
            throw OperationError(code: .fidelityRequiresReview)
        }
        var pages: [OOXMLPDFPage] = [], retainedImageBytes = 0
        for i in 0..<document.pageCount {
            try safePoint()
            guard let page = document.page(at: i), let cg = page.pageRef, let dictionary = cg.dictionary,
                  page.annotations.isEmpty, page.rotation == 0 else { throw OperationError(code: .fidelityRequiresReview) }
            let box = page.bounds(for: .mediaBox); try OOXMLImport.checkSize(box.size)
            guard box.origin == .zero, page.bounds(for: .cropBox) == box else { throw OperationError(code: .fidelityRequiresReview) }
            for key in ["AA", "PieceInfo", "Metadata", "PresSteps", "VP", "Group", "UserUnit"] {
                var value: CGPDFObjectRef?
                if CGPDFDictionaryGetObject(dictionary, key, &value) { throw OperationError(code: .fidelityRequiresReview) }
            }
            for kind in [CGPDFBox.artBox, .bleedBox, .trimBox] where cg.getBoxRect(kind) != box {
                throw OperationError(code: .fidelityRequiresReview)
            }
            let scan = try OOXMLPDFScanner.inspect(cg, safePoint: safePoint), graphics = scan.graphics
            retainedImageBytes += graphics.reduce(0) { count, graphic in
                if case .image(let image) = graphic { return count + image.png.count }; return count
            }
            guard retainedImageBytes <= OOXMLPackage.maxExpandedBytes else { throw OperationError(code: .resourceLimit) }
            let rows = try OOXMLPDFText.rows(page, actualText: scan.actualText, sourceShows: scan.textShows, safePoint: safePoint)
            guard Set(rows.flatMap { $0.flatMap { $0.runs.map(\.style.color) } }) == scan.textColors else { throw OperationError(code: .fidelityRequiresReview) }
            // Reconstructing painter-order interactions with text requires a
            // richer object model. Refuse overlaps instead of reordering layers.
            guard graphics.allSatisfy({ graphic in rows.joined().allSatisfy { !$0.bounds.intersects(graphic.bounds) } }) else {
                throw OperationError(code: .fidelityRequiresReview)
            }
            pages.append(OOXMLPDFPage(size: box.size, rows: rows, graphics: graphics, sourceOrdinal: i))
        }
        return pages
    }

    static func word(_ pages: [OOXMLPDFPage], safePoint: () throws -> Void) throws -> Data {
        try sameSize(pages)
        var body = "", links = "", media: [String: Data] = [:], imageID = 0
        for (index, page) in pages.enumerated() {
            try safePoint()
            if index > 0 { body += "<w:p><w:r><w:br w:type=\"page\"/></w:r></w:p>" }
            var tableOpen = false
            // Inline images follow the surrounding text in vertical page order.
            // Exact absolute Word layout is explicitly identified as a loss.
            let pictures = try page.graphics.map { graphic -> OOXMLPDFImage in
                guard case .image(let image) = graphic else { throw OperationError(code: .fidelityRequiresReview) }
                return image
            }.sorted { $0.bounds.maxY > $1.bounds.maxY }
            var pictureIndex = 0
            func appendPictures(above y: CGFloat) {
                while pictureIndex < pictures.count && pictures[pictureIndex].bounds.maxY > y {
                    let picture = pictures[pictureIndex]; pictureIndex += 1; imageID += 1
                    let name = "image\(imageID).png", id = "img\(imageID)"
                    media["word/media/" + name] = picture.png
                    links += relationship(id, "image", "media/" + name)
                    body += wordPicture(picture, id: id, ordinal: imageID)
                }
            }
            for row in page.rows {
                try safePoint()
                if pictureIndex < pictures.count && pictures[pictureIndex].bounds.maxY > (row.first?.bounds.maxY ?? 0), tableOpen {
                    body += "</w:tbl>"; tableOpen = false
                }
                appendPictures(above: row.first?.bounds.maxY ?? 0)
                if row.count > 1 {
                    if !tableOpen {
                        body += "<w:tbl><w:tblPr><w:tblW w:w=\"0\" w:type=\"auto\"/></w:tblPr><w:tblGrid>"
                        body += row.enumerated().map { column, cell in
                            let next = column + 1 < row.count ? row[column + 1].bounds.minX : page.size.width - 36
                            return "<w:gridCol w:w=\"\(Int(max(12, next - cell.bounds.minX) * 20))\"/>"
                        }.joined() + "</w:tblGrid>"
                        tableOpen = true
                    }
                    body += "<w:tr>" + row.map { "<w:tc>" + paragraph($0) + "</w:tc>" }.joined() + "</w:tr>"
                } else {
                    if tableOpen { body += "</w:tbl>"; tableOpen = false }
                    body += row.map(paragraph).joined()
                }
            }
            if tableOpen { body += "</w:tbl>" }
            appendPictures(above: -.infinity)
        }
        let size = pages[0].size
        body += "<w:sectPr><w:pgSz w:w=\"\(Int(size.width * 20))\" w:h=\"\(Int(size.height * 20))\"/><w:pgMar w:top=\"720\" w:bottom=\"720\" w:left=\"720\" w:right=\"720\"/></w:sectPr>"
        let xml = "<w:document xmlns:w=\"\(OOXMLNS.word)\" xmlns:r=\"\(OOXMLNS.officeRelationships)\" xmlns:wp=\"\(OOXMLNS.wordDrawing)\" xmlns:a=\"\(OOXMLNS.drawing)\" xmlns:pic=\"\(OOXMLNS.picture)\"><w:body>\(body)</w:body></w:document>"
        var parts = ["word/document.xml": xml]
        if !links.isEmpty { parts["word/_rels/document.xml.rels"] = rels(links) }
        return try package(main: "word/document.xml", type: "wordprocessingml.document.main", parts: parts, media: media,
            extraTypes: [:], pages: pages, losses: "Paragraph and table flow is reconstructed. Absolute PDF text and image positions, line spacing and font embedding are not retained; installed fonts can substitute. Images remain individual PNG resources with decoded sRGB color and alpha.", safePoint: safePoint)
    }

    static func sheet(_ pages: [OOXMLPDFPage], safePoint: () throws -> Void) throws -> Data {
        guard !pages.isEmpty, pages.allSatisfy({ $0.graphics.isEmpty }) else { throw OperationError(code: .fidelityRequiresReview) }
        var parts: [String: String] = [:], sheets = "", links = "", types: [String: String] = [:], styles: [OOXMLPDFStyle] = []
        for (index, page) in pages.enumerated() {
            try safePoint()
            let n = index + 1, path = "xl/worksheets/sheet\(n).xml"
            sheets += "<sheet name=\"Page \(n)\" sheetId=\"\(n)\" r:id=\"s\(n)\"/>"
            links += relationship("s\(n)", "worksheet", "worksheets/sheet\(n).xml")
            var rows = ""
            for (rowIndex, row) in page.rows.enumerated() {
                try safePoint()
                rows += "<row r=\"\(rowIndex + 1)\">"
                for (column, cell) in row.enumerated() {
                    guard column < 8, let style = cell.runs.first?.style else { throw OperationError(code: .resourceLimit) }
                    if !styles.contains(style) {
                        guard styles.count < 256 else { throw OperationError(code: .resourceLimit) }; styles.append(style)
                    }
                    let styleID = styles.firstIndex(of: style)!
                    let address = String(UnicodeScalar(65 + column)!) + String(rowIndex + 1)
                    let canonicalInteger = Int64(cell.text).map { String($0) == cell.text } ?? false
                    let prefix = "<c r=\"\(address)\" s=\"\(styleID)\""
                    if cell.runs.count == 1, let number = Double(cell.text), number.isFinite,
                       cell.text.count <= 15, canonicalInteger || String(number) == cell.text {
                        rows += prefix + "><v>\(escape(cell.text))</v></c>"
                    } else if cell.runs.count == 1, ["TRUE", "FALSE"].contains(cell.text) {
                        rows += prefix + " t=\"b\"><v>\(cell.text == "TRUE" ? "1" : "0")</v></c>"
                    } else {
                        let rich = cell.runs.map { run in
                            "<r><rPr><rFont val=\"\(escape(run.style.font))\"/><sz val=\"\(decimal(run.style.size))\"/>\(run.style.bold ? "<b/>" : "")\(run.style.italic ? "<i/>" : "")<color rgb=\"FF\(run.style.color)\"/></rPr><t xml:space=\"preserve\">\(spreadsheetText(run.text))</t></r>"
                        }.joined()
                        rows += prefix + " t=\"inlineStr\"><is>\(rich)</is></c>"
                    }
                }
                rows += "</row>"
            }
            // Emit the actual bounded used range for streaming Office consumers.
            // It is derived from emitted cells, never trusted from input metadata.
            let columnCount = max(1, page.rows.map(\.count).max() ?? 1)
            let lastCell = String(UnicodeScalar(64 + columnCount)!) + String(max(1, page.rows.count))
            parts[path] = "<worksheet xmlns=\"\(OOXMLNS.sheet)\"><dimension ref=\"A1:\(lastCell)\"/><sheetData>\(rows)</sheetData></worksheet>"
            types[path] = "spreadsheetml.worksheet"
        }
        let fonts = styles.map { style in
            "<font><sz val=\"\(decimal(style.size))\"/><color rgb=\"FF\(style.color)\"/><name val=\"\(escape(style.font))\"/>\(style.bold ? "<b/>" : "")\(style.italic ? "<i/>" : "")</font>"
        }.joined()
        let xfs = styles.enumerated().map { index, style in
            "<xf numFmtId=\"0\" fontId=\"\(index)\" fillId=\"0\" borderId=\"0\" xfId=\"0\" applyFont=\"1\" applyAlignment=\"1\"><alignment readingOrder=\"\(style.rtl ? 2 : 1)\"/></xf>"
        }.joined()
        parts["xl/styles.xml"] = "<styleSheet xmlns=\"\(OOXMLNS.sheet)\"><fonts count=\"\(styles.count)\">\(fonts)</fonts><fills count=\"2\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill></fills><borders count=\"1\"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count=\"1\"><xf numFmtId=\"0\" fontId=\"0\" fillId=\"0\" borderId=\"0\"/></cellStyleXfs><cellXfs count=\"\(styles.count)\">\(xfs)</cellXfs><cellStyles count=\"1\"><cellStyle name=\"Normal\" xfId=\"0\" builtinId=\"0\"/></cellStyles></styleSheet>"
        types["xl/styles.xml"] = "spreadsheetml.styles"
        links += relationship("styles", "styles", "styles.xml")
        parts["xl/workbook.xml"] = "<workbook xmlns=\"\(OOXMLNS.sheet)\" xmlns:r=\"\(OOXMLNS.officeRelationships)\"><sheets>\(sheets)</sheets></workbook>"
        parts["xl/_rels/workbook.xml.rels"] = rels(links)
        return try package(main: "xl/workbook.xml", type: "spreadsheetml.sheet.main", parts: parts, extraTypes: types, pages: pages,
            losses: "Each selected PDF page becomes a sheet of reconstructed cells. PDF coordinates, row heights, column widths, text flow and font embedding are not retained. Original formulas, merges and workbook semantics cannot be recovered from a PDF. No formulas are inferred; long/ambiguous numbers remain text.", safePoint: safePoint)
    }

    static func presentation(_ pages: [OOXMLPDFPage], safePoint: () throws -> Void) throws -> Data {
        try sameSize(pages)
        var parts = presentationSupport(), ids = "", links = relationship("master", "slideMaster", "slideMasters/slideMaster1.xml")
        var media: [String: Data] = [:], types = [
            "ppt/slideMasters/slideMaster1.xml": "presentationml.slideMaster",
            "ppt/slideLayouts/slideLayout1.xml": "presentationml.slideLayout", "ppt/theme/theme1.xml": "theme"]
        var imageID = 0
        for (index, page) in pages.enumerated() {
            try safePoint()
            let n = index + 1, path = "ppt/slides/slide\(n).xml"
            ids += "<p:sldId id=\"\(256 + index)\" r:id=\"s\(n)\"/>"
            links += relationship("s\(n)", "slide", "slides/slide\(n).xml")
            var shapes = "", identifier = 2, slideLinks = relationship("layout", "slideLayout", "../slideLayouts/slideLayout1.xml")
            for row in page.rows { try safePoint(); for cell in row {
                let bounds = cell.bounds, x = bounds.minX, y = page.size.height - bounds.maxY
                let fontSize = cell.runs.map(\.style.size).max() ?? 12
                let width = min(page.size.width - x, max(bounds.width + 8, 12)), height = min(page.size.height - y, max(bounds.height + 6, fontSize * 1.4))
                let runXML = cell.runs.map { run in
                    let style = run.style
                    return "<a:r><a:rPr sz=\"\(Int((style.size * 100).rounded()))\" b=\"\(style.bold ? 1 : 0)\" i=\"\(style.italic ? 1 : 0)\"><a:solidFill><a:srgbClr val=\"\(style.color)\"/></a:solidFill><a:latin typeface=\"\(escape(style.font))\"/><a:ea typeface=\"\(escape(style.font))\"/><a:cs typeface=\"\(escape(style.font))\"/></a:rPr><a:t>\(escape(run.text))</a:t></a:r>"
                }.joined()
                shapes += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(identifier)\" name=\"Text \(identifier)\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr><p:spPr>\(transform(CGRect(x: x, y: y, width: width, height: height)))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom><a:noFill/><a:ln><a:noFill/></a:ln></p:spPr><p:txBody><a:bodyPr wrap=\"none\" lIns=\"0\" rIns=\"0\" tIns=\"0\" bIns=\"0\"/><a:lstStyle/><a:p><a:pPr rtl=\"\(cell.runs.first?.style.rtl == true ? 1 : 0)\"/>\(runXML)</a:p></p:txBody></p:sp>"
                identifier += 1
            } }
            for graphic in page.graphics {
                try safePoint()
                let original = graphic.bounds
                let rect = CGRect(x: original.minX, y: page.size.height - original.maxY, width: original.width, height: original.height)
                switch graphic {
                case .rectangle(let shape):
                    let color = [shape.red, shape.green, shape.blue].map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined()
                    shapes += "<p:sp><p:nvSpPr><p:cNvPr id=\"\(identifier)\" name=\"Rectangle \(identifier)\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr>\(transform(rect))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom><a:solidFill><a:srgbClr val=\"\(color)\"><a:alpha val=\"\(Int((shape.alpha * 100000).rounded()))\"/></a:srgbClr></a:solidFill><a:ln><a:noFill/></a:ln></p:spPr></p:sp>"
                case .image(let picture):
                    imageID += 1
                    let name = "image\(imageID).png", id = "img\(identifier)"
                    media["ppt/media/" + name] = picture.png
                    slideLinks += relationship(id, "image", "../media/" + name)
                    shapes += "<p:pic><p:nvPicPr><p:cNvPr id=\"\(identifier)\" name=\"Image \(identifier)\"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed=\"\(id)\"/><a:stretch><a:fillRect/></a:stretch></p:blipFill><p:spPr>\(transform(rect))<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></p:spPr></p:pic>"
                }
                identifier += 1
            }
            parts[path] = "<p:sld xmlns:p=\"\(OOXMLNS.presentation)\" xmlns:a=\"\(OOXMLNS.drawing)\" xmlns:r=\"\(OOXMLNS.officeRelationships)\"><p:cSld><p:spTree>\(groupTree)\(shapes)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>"
            parts["ppt/slides/_rels/slide\(n).xml.rels"] = rels(slideLinks)
            types[path] = "presentationml.slide"
        }
        let size = pages[0].size
        parts["ppt/presentation.xml"] = "<p:presentation xmlns:p=\"\(OOXMLNS.presentation)\" xmlns:r=\"\(OOXMLNS.officeRelationships)\"><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"master\"/></p:sldMasterIdLst><p:sldIdLst>\(ids)</p:sldIdLst><p:sldSz cx=\"\(emu(size.width))\" cy=\"\(emu(size.height))\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>"
        parts["ppt/_rels/presentation.xml.rels"] = rels(links)
        return try package(main: "ppt/presentation.xml", type: "presentationml.presentation.main", parts: parts, media: media,
            extraTypes: types, pages: pages, losses: "PDF text becomes editable positioned text boxes. Individual images retain decoded color and alpha as sRGB PNG; rectangular fills retain color/opacity as editable shapes. Font embedding, exact glyph metrics and paragraph semantics are not retained; installed fonts can substitute. Only nonoverlapping text/graphics, axis-aligned images and rectangular fills are supported. No page bitmap is used.", safePoint: safePoint)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&apos;")
    }
    private static func spreadsheetText(_ text: String) -> String {
        // ST_Xstring interprets _xHHHH_ after XML decoding. Escape only the
        // introducing literal underscore, in one pass over the source, before
        // the separate XML escaping step. Do not re-escape generated _x005F_.
        let scalars = Array(text.unicodeScalars)
        var result = ""
        for index in scalars.indices {
            if scalars[index] == "_", index + 6 < scalars.count,
               scalars[index + 1] == "x", scalars[index + 6] == "_",
               scalars[(index + 2)...(index + 5)].allSatisfy({ (48...57).contains($0.value) || (65...70).contains($0.value) || (97...102).contains($0.value) }) {
                result += "_x005F_"
            } else { result.unicodeScalars.append(scalars[index]) }
        }
        return escape(result)
    }
    private static func sameSize(_ pages: [OOXMLPDFPage]) throws {
        guard let first = pages.first, pages.allSatisfy({ $0.size == first.size }) else { throw OperationError(code: .fidelityRequiresReview) }
    }
    private static func decimal(_ value: CGFloat) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(value)) }
    private static func emu(_ value: CGFloat) -> Int { Int((value * 12700).rounded()) }
    private static func transform(_ rect: CGRect) -> String {
        "<a:xfrm><a:off x=\"\(emu(rect.minX))\" y=\"\(emu(rect.minY))\"/><a:ext cx=\"\(emu(rect.width))\" cy=\"\(emu(rect.height))\"/></a:xfrm>"
    }
    private static func paragraph(_ cell: OOXMLPDFCell) -> String {
        let runs = cell.runs.map { run in
            let s = run.style
            return "<w:r><w:rPr><w:rFonts w:ascii=\"\(escape(s.font))\" w:hAnsi=\"\(escape(s.font))\" w:eastAsia=\"\(escape(s.font))\" w:cs=\"\(escape(s.font))\"/>\(s.bold ? "<w:b/><w:bCs/>" : "")\(s.italic ? "<w:i/><w:iCs/>" : "")<w:color w:val=\"\(s.color)\"/><w:sz w:val=\"\(Int((s.size * 2).rounded()))\"/><w:szCs w:val=\"\(Int((s.size * 2).rounded()))\"/><w:rtl w:val=\"\(s.rtl ? 1 : 0)\"/></w:rPr><w:t xml:space=\"preserve\">\(escape(run.text))</w:t></w:r>"
        }.joined()
        return "<w:p><w:pPr><w:bidi w:val=\"\(cell.runs.first?.style.rtl == true ? 1 : 0)\"/></w:pPr>\(runs)</w:p>"
    }
    private static func wordPicture(_ image: OOXMLPDFImage, id: String, ordinal: Int) -> String {
        let cx = emu(image.bounds.width), cy = emu(image.bounds.height)
        return "<w:p><w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(cx)\" cy=\"\(cy)\"/><wp:docPr id=\"\(ordinal)\" name=\"Image \(ordinal)\"/><wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect=\"1\"/></wp:cNvGraphicFramePr><a:graphic><a:graphicData uri=\"\(OOXMLNS.picture)\"><pic:pic><pic:nvPicPr><pic:cNvPr id=\"\(ordinal)\" name=\"image\(ordinal).png\"/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed=\"\(id)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>"
    }
    private static var groupTree: String {
        "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr>"
    }
    private static func presentationSupport() -> [String: String] {
        let ns = "xmlns:p=\"\(OOXMLNS.presentation)\" xmlns:a=\"\(OOXMLNS.drawing)\" xmlns:r=\"\(OOXMLNS.officeRelationships)\""
        let mapping = "<p:clrMap accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" bg1=\"lt1\" bg2=\"lt2\" folHlink=\"folHlink\" hlink=\"hlink\" tx1=\"dk1\" tx2=\"dk2\"/>"
        let colors = [("dk1", "000000"), ("lt1", "FFFFFF"), ("dk2", "222222"), ("lt2", "EEEEEE"), ("accent1", "4472C4"), ("accent2", "ED7D31"), ("accent3", "A5A5A5"), ("accent4", "FFC000"), ("accent5", "5B9BD5"), ("accent6", "70AD47"), ("hlink", "0563C1"), ("folHlink", "954F72")]
            .map { "<a:\($0.0)><a:srgbClr val=\"\($0.1)\"/></a:\($0.0)>" }.joined()
        let font = "<a:latin typeface=\"Helvetica\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/>"
        let fill = "<a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill>"
        let line = "<a:ln w=\"12700\" cap=\"flat\" cmpd=\"sng\" algn=\"ctr\">\(fill)<a:prstDash val=\"solid\"/><a:miter lim=\"800000\"/></a:ln>"
        let fmt = "<a:fmtScheme name=\"Explicit local geometry\"><a:fillStyleLst>\(String(repeating: fill, count: 3))</a:fillStyleLst><a:lnStyleLst>\(String(repeating: line, count: 3))</a:lnStyleLst><a:effectStyleLst>\(String(repeating: "<a:effectStyle><a:effectLst/></a:effectStyle>", count: 3))</a:effectStyleLst><a:bgFillStyleLst>\(String(repeating: fill, count: 3))</a:bgFillStyleLst></a:fmtScheme>"
        return [
            "ppt/slideMasters/slideMaster1.xml": "<p:sldMaster \(ns)><p:cSld><p:spTree>\(groupTree)</p:spTree></p:cSld>\(mapping)<p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"layout\"/></p:sldLayoutIdLst><p:txStyles><p:titleStyle/><p:bodyStyle/><p:otherStyle/></p:txStyles></p:sldMaster>",
            "ppt/slideMasters/_rels/slideMaster1.xml.rels": rels(relationship("layout", "slideLayout", "../slideLayouts/slideLayout1.xml") + relationship("theme", "theme", "../theme/theme1.xml")),
            "ppt/slideLayouts/slideLayout1.xml": "<p:sldLayout \(ns) type=\"blank\" preserve=\"1\"><p:cSld name=\"Blank\"><p:spTree>\(groupTree)</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>",
            "ppt/slideLayouts/_rels/slideLayout1.xml.rels": rels(relationship("master", "slideMaster", "../slideMasters/slideMaster1.xml")),
            "ppt/theme/theme1.xml": "<a:theme xmlns:a=\"\(OOXMLNS.drawing)\" name=\"Local reconstruction\"><a:themeElements><a:clrScheme name=\"Local\">\(colors)</a:clrScheme><a:fontScheme name=\"Installed fonts\"><a:majorFont>\(font)</a:majorFont><a:minorFont>\(font)</a:minorFont></a:fontScheme>\(fmt)</a:themeElements></a:theme>"
        ]
    }
    static func relationship(_ id: String, _ kind: String, _ target: String) -> String {
        "<Relationship Id=\"\(id)\" Type=\"\(OOXMLNS.officeRelationships)/\(kind)\" Target=\"\(escape(target))\"/>"
    }
    static func rels(_ contents: String) -> String { "<Relationships xmlns=\"\(OOXMLNS.packageRelationships)\">\(contents)</Relationships>" }
    private static func package(main: String, type: String, parts: [String: String], media: [String: Data] = [:],
                                extraTypes: [String: String], pages: [OOXMLPDFPage], losses: String, safePoint: () throws -> Void) throws -> Data {
        var files = parts.mapValues { Data($0.utf8) }
        for (name, data) in media { guard files[name] == nil else { throw OperationError(code: .verificationFailed) }; files[name] = data }
        files["_rels/.rels"] = Data(rels(relationship("main", "officeDocument", main) + relationship("review", "custom-properties", "docProps/custom.xml")).utf8)
        let order = pages.map { String($0.sourceOrdinal + 1) }.joined(separator: ",")
        let losses = losses + " Text cells and order are reconstructed from native PDF selection geometry, including nonzero character and word spacing. Exact PDF character/word spacing is not retained. Bounded ActualText spans retain their declared logical text rather than their source glyph encoding; glyph appearance and font substitution require review. Color values/profiles are converted to sRGB; original profile embedding and rendering-intent fidelity require review. This qualification candidate has not been accepted."
        let report = "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/custom-properties\" xmlns:vt=\"http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes\"><property fmtid=\"{D5CDD505-2E9C-101B-9397-08002B2CF9AE}\" pid=\"2\" name=\"LDUPdf.RequiresFidelityReview\"><vt:bool>true</vt:bool></property><property fmtid=\"{D5CDD505-2E9C-101B-9397-08002B2CF9AE}\" pid=\"3\" name=\"LDUPdf.Losses\"><vt:lpwstr>\(escape(losses))</vt:lpwstr></property><property fmtid=\"{D5CDD505-2E9C-101B-9397-08002B2CF9AE}\" pid=\"4\" name=\"LDUPdf.SourcePageOrder\"><vt:lpwstr>\(order)</vt:lpwstr></property></Properties>"
        files["docProps/custom.xml"] = Data(report.utf8)
        var types = "<Types xmlns=\"\(OOXMLNS.contentTypes)\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"png\" ContentType=\"image/png\"/><Override PartName=\"/\(main)\" ContentType=\"application/vnd.openxmlformats-officedocument.\(type)+xml\"/><Override PartName=\"/docProps/custom.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.custom-properties+xml\"/>"
        for path in extraTypes.keys.sorted() { types += "<Override PartName=\"/\(path)\" ContentType=\"application/vnd.openxmlformats-officedocument.\(extraTypes[path]!)+xml\"/>" }
        files["[Content_Types].xml"] = Data((types + "</Types>").utf8)
        guard files.count <= OOXMLPackage.maxEntries, files.values.allSatisfy({ $0.count <= OOXMLPackage.maxEntryBytes }),
              files.values.reduce(0, { $0 + $1.count }) <= OOXMLPackage.maxExpandedBytes else { throw OperationError(code: .resourceLimit) }
        let archive = try Archive(data: Data(), accessMode: .create)
        for path in files.keys.sorted() {
            try safePoint(); try OOXMLPackage.checkPath(path)
            let data = files[path]!
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .none) { position, size in
                try safePoint(); let start = Int(position); return data.subdata(in: start..<min(data.count, start + size))
            }
        }
        return try OOXMLPackage.require(archive.data)
    }
}
#endif
