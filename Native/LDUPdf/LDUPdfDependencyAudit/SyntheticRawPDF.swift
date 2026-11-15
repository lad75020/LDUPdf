import Foundation

// Deliberately small classic-xref writer. Object offsets and stream lengths are byte counts.
// No timestamps, random IDs, compression, encryption or pretend digital signatures.
nonisolated struct CorpusRawPDF {
    private var objects: [Data?] = []

    mutating func reserve() -> Int { objects.append(nil); return objects.count }

    mutating func set(_ id: Int, _ body: String) { set(id, Data(body.utf8)) }
    mutating func set(_ id: Int, _ body: Data) { objects[id - 1] = body }

    mutating func add(_ body: String) -> Int {
        let id = reserve()
        set(id, body)
        return id
    }

    mutating func stream(_ dictionary: String = "", _ bytes: Data) -> Int {
        let id = reserve()
        set(id, Self.streamBody(dictionary, bytes))
        return id
    }

    static func streamBody(_ dictionary: String = "", _ bytes: Data) -> Data {
        var data = Data("<< \(dictionary) /Length \(bytes.count) >>\nstream\n".utf8)
        data.append(bytes)
        data.append(Data("\nendstream".utf8))
        return data
    }

    nonisolated struct Revision {
        let data: Data
        let startXref: Int
        let size: Int
        let root: Int
        let info: Int
    }

    func finish(root: Int, info: Int) throws -> Revision {
        guard objects.allSatisfy({ $0 != nil }) else { throw CorpusError.invalidRecipe("Unassigned PDF object") }
        var data = Data("%PDF-1.7\n%".utf8)
        data.append(contentsOf: [0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        var offsets: [Int] = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(data.count)
            data.append(Data("\(index + 1) 0 obj\n".utf8))
            data.append(object!)
            data.append(Data("\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { data.append(Data(Self.xrefEntry(offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(objects.count + 1) /Root \(root) 0 R /Info \(info) 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return Revision(data: data, startXref: xref, size: objects.count + 1, root: root, info: info)
    }

    static func incremental(_ previous: Revision, replacements: [(Int, Data)]) throws -> Data {
        guard !replacements.isEmpty, Set(replacements.map { $0.0 }).count == replacements.count,
              replacements.allSatisfy({ $0.0 > 0 && $0.0 < previous.size }) else {
            throw CorpusError.invalidRecipe("Incremental recipe must replace distinct existing objects")
        }
        var data = previous.data
        var offsets: [(Int, Int)] = []
        for (id, body) in replacements.sorted(by: { $0.0 < $1.0 }) {
            offsets.append((id, data.count))
            data.append(Data("\(id) 0 obj\n".utf8))
            data.append(body)
            data.append(Data("\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n".utf8))
        for (id, offset) in offsets {
            data.append(Data("\(id) 1\n\(xrefEntry(offset))".utf8))
        }
        data.append(Data("trailer\n<< /Size \(previous.size) /Root \(previous.root) 0 R /Info \(previous.info) 0 R /Prev \(previous.startXref) >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }

    private static func xrefEntry(_ offset: Int) -> String { String(format: "%010ld 00000 n \n", offset) }

    static func literal(_ text: String) -> String {
        // Raw recipes use ASCII only. Unicode goes through Core Text or explicit UTF-16BE strings.
        "(" + text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "(", with: "\\(")
            .replacingOccurrences(of: ")", with: "\\)")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n") + ")"
    }

    static func unicode(_ text: String) -> String {
        "<FEFF" + text.utf16.map { String(format: "%04x", $0) }.joined() + ">"
    }

    static func number(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
    static func box(_ values: [Double]) -> String { "[" + values.map(number).joined(separator: " ") + "]" }

    static func text(_ text: String, x: Double, y: Double, size: Double = 12, font: String = "F1") -> String {
        "BT /\(font) \(number(size)) Tf 1 0 0 1 \(number(x)) \(number(y)) Tm \(literal(text)) Tj ET\n"
    }
}

nonisolated struct CorpusRawDocument {
    var pdf = CorpusRawPDF()
    let catalog: Int
    let pages: Int
    let info: Int
    let fontResources: String
    var pageIDs: [Int] = []

    static var fonts: [CorpusFont] {
        ["Helvetica", "Times-Roman", "Courier", "Helvetica-Bold"].map {
            CorpusFont(postScriptName: $0, role: "PDF Base-14 resource", embedding: "not embedded (standard Type1)")
        }
    }

    init(title: String) {
        var writer = CorpusRawPDF()
        let catalogID = writer.reserve()
        let pagesID = writer.reserve()
        let infoID = writer.add("<< /Title \(CorpusRawPDF.literal(title)) /Author (Synthetic Corpus) /Subject (Generated test data only) /Creator (LDUPdf T003 raw recipe v1) >>")
        var resources: [String] = []
        for (index, font) in ["Helvetica", "Times-Roman", "Courier", "Helvetica-Bold"].enumerated() {
            let id = writer.add("<< /Type /Font /Subtype /Type1 /BaseFont /\(font) /Encoding /WinAnsiEncoding >>")
            resources.append("/F\(index + 1) \(id) 0 R")
        }
        pdf = writer
        catalog = catalogID
        pages = pagesID
        info = infoID
        fontResources = "<< \(resources.joined(separator: " ")) >>"
    }

    @discardableResult
    mutating func page(_ content: String, geometry: CorpusGeometry = CorpusGeometry(),
                       annotations: [Int] = [], resources: String = "", extra: String = "",
                       reservedID: Int? = nil) -> (page: Int, content: Int) {
        let id = reservedID ?? pdf.reserve()
        let stream = pdf.stream("", Data(content.utf8))
        let annots = annotations.isEmpty ? "" : "/Annots [\(annotations.map { "\($0) 0 R" }.joined(separator: " "))]"
        pdf.set(id, "<< /Type /Page /Parent \(pages) 0 R /MediaBox \(CorpusRawPDF.box(geometry.mediaBox)) /CropBox \(CorpusRawPDF.box(geometry.cropBox)) /Rotate \(geometry.rotation) /Resources << /Font \(fontResources) \(resources) >> /Contents \(stream) 0 R \(annots) \(extra) >>")
        pageIDs.append(id)
        return (id, stream)
    }

    mutating func finish(catalogExtra: String = "", pagesExtra: String = "") throws -> CorpusRawPDF.Revision {
        pdf.set(pages, "<< /Type /Pages /Count \(pageIDs.count) /Kids [\(pageIDs.map { "\($0) 0 R" }.joined(separator: " "))] \(pagesExtra) >>")
        pdf.set(catalog, "<< /Type /Catalog /Pages \(pages) 0 R \(catalogExtra) >>")
        return try pdf.finish(root: catalog, info: info)
    }

    mutating func image(width: Int = 96, height: Int = 64, seed: Int = 1) -> Int {
        var bytes = Data(capacity: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                // Deterministic, visibly nonuniform RGB pixels, not an external photograph.
                let band = ((x / 8) + (y / 8) + seed) % 2
                bytes.append(UInt8((x * 3 + seed * 19) % 256))
                bytes.append(UInt8((y * 5 + seed * 11) % 256))
                bytes.append(UInt8(band == 0 ? 224 : 36))
            }
        }
        return pdf.stream("/Type /XObject /Subtype /Image /Width \(width) /Height \(height) /ColorSpace /DeviceRGB /BitsPerComponent 8", bytes)
    }

    mutating func appearance(_ content: String, width: Int, height: Int, resources: String = "") -> Int {
        pdf.stream("/Type /XObject /Subtype /Form /BBox [0 0 \(width) \(height)] /Resources << /Font \(fontResources) \(resources) >>", Data(content.utf8))
    }
}

nonisolated enum CorpusRawSpecials {
    static let names = [
        "shared-image-contact-sheet", "shared-image-across-pages", "shared-image-clipping",
        "review-text-markup", "review-note-thread", "review-ink-and-shapes", "review-measurement",
        "review-stamp-and-links", "form-text-and-multiline", "form-check-and-radio", "form-choice",
        "form-combined-unsigned", "navigation-outlines-and-labels", "navigation-explicit-links",
        "geometry-negative-origin", "geometry-mixed-rotation", "geometry-page-boxes",
        "vector-transparency", "print-bleed-poster", "blank-and-sparse"
    ]

    static func pageCount(_ index: Int) -> Int {
        switch index {
        case 1: return 4
        case 12, 13: return 6
        case 14: return 2
        case 15: return 4
        case 16: return 3
        case 19: return 3
        default: return 1
        }
    }

    static func geometry(_ index: Int) -> [CorpusGeometry] {
        switch index {
        case 14: return [CorpusGeometry(612, 792, x: -40, y: -30), CorpusGeometry(420, 595, x: 25, y: 35)]
        case 15: return [0, 90, 180, 270].map { CorpusGeometry(612, 792, rotation: $0) }
        case 16: return [CorpusGeometry(), CorpusGeometry(crop: [36, 48, 576, 744]), CorpusGeometry(792, 612, crop: [40, 30, 752, 582])]
        case 18: return [CorpusGeometry(1_224, 1_584, crop: [18, 18, 1_206, 1_566])]
        default: return [CorpusGeometry()]
        }
    }

    static func recipe(_ index: Int) -> CorpusRecipe {
        let name = names[index]
        let id = String(format: "rep-%03d-", index + 61) + name
        var structures: [String: String] = [:]
        var features = [name]
        var text = [CorpusText("SYNTHETIC \(name)")]
        if index < 3 {
            structures = ["sharedImage": "Exactly one /Subtype /Image object; /ImShared resolves to that same indirect object for every occurrence.",
                          "occurrences": index == 0 ? "6 on page 1" : index == 1 ? "2 per page across 4 pages" : "3 differently clipped/transformed occurrences"]
            features += ["real-shared-image-xobject", "occurrence-isolation"]
        }
        if (3...7).contains(index) {
            features += ["native-pdf-annotations", "explicit-appearance-streams"]
            structures["annotations"] = ["Highlight, Underline, Squiggly, StrikeOut (4)",
                "Text root with /Popup, Text reply with /IRT and /RT /R, Popup (3)",
                "Ink, Square, Circle, Polygon, PolyLine (5)", "Line with /Measure and dimension caption (1)",
                "Stamp, FreeText visual mark, URI Link (3)"][index - 3]
        }
        if (8...11).contains(index) {
            features += ["acroform", "widget-appearance-streams"]
            structures["fields"] = ["2 Tx fields: synthetic_name=Ada Sample; synthetic_notes=two lines, multiline flag 4096.",
                "synthetic_consent=/Yes checkbox; synthetic_delivery=/Option2 radio group (3 kids), radio flag 32768.",
                "synthetic_colour=(Green) combo; synthetic_multiselect=[(Green)(Blue)] list with sorted selection indices [1 2].",
                "7 top-level fields, 9 widgets: text/multiline, checkbox/radio, combo/multiselect and genuinely unsigned signature slot."][index - 8]
        }
        if index == 11 {
            structures["signature"] = "Empty unsigned /FT /Sig field only; NO /V, /ByteRange, /Contents or certificate signature. A visual mark appears separately in review-stamp-and-links, not in this form."
        }
        if index == 19 { text = [CorpusText("SPARSE PAGE THREE", page: 3)] }
        return CorpusRecipe(id: id, path: "representative/\(id).pdf", pageCount: pageCount(index),
                            properties: CorpusProperties(documentClass: name, recipe: id, features: features,
                                                         fonts: CorpusRawDocument.fonts, geometry: geometry(index),
                                                         geometryRepeats: geometry(index).count == 1, structures: structures),
                            text: text) { try make(index) }
    }

    static func make(_ index: Int) throws -> Data {
        let name = names[index]
        var doc = CorpusRawDocument(title: name)
        let heading = CorpusRawPDF.text("SYNTHETIC \(name)", x: 42, y: 744, size: 16, font: "F4")
        if index < 3 {
            let image = doc.image(seed: index + 7)
            for page in 0..<pageCount(index) {
                var content = heading
                let count = index == 0 ? 6 : index == 1 ? 2 : 3
                for occurrence in 0..<count {
                    let x = 50 + (occurrence % 2) * 252
                    let y = 90 + (occurrence / 2) * 190
                    let clip = index == 2 ? "0 0 140 105 re W n " : ""
                    let matrix = index == 2 && occurrence == 2 ? "0 200 -140 0 220 0 cm" : "200 0 0 140 0 0 cm"
                    content += "q 1 0 0 1 \(x) \(y) cm \(clip)\(matrix) /ImShared Do Q\n"
                    content += CorpusRawPDF.text("Occurrence \(page + 1).\(occurrence + 1)", x: Double(x), y: Double(y - 18), font: "F3")
                }
                doc.page(content, resources: "/XObject << /ImShared \(image) 0 R >>")
            }
            return try doc.finish().data
        }
        if (3...7).contains(index) { return try annotations(index, document: doc, heading: heading) }
        if (8...11).contains(index) { return try forms(index, document: doc, heading: heading) }
        if index == 12 || index == 13 {
            let reserved = (0..<6).map { _ in doc.pdf.reserve() }
            for page in 0..<6 {
                let destination = reserved[(page + 1) % 6]
                let link = doc.pdf.add("<< /Type /Annot /Subtype /Link /Rect [42 630 310 665] /Border [0 0 1] /Dest [\(destination) 0 R /Fit] >>")
                var annotations = [link]
                var body = heading + CorpusRawPDF.text("Chapter \(page + 1) - next chapter", x: 42, y: 648)
                if index == 13 {
                    annotations.append(doc.pdf.add("<< /Type /Annot /Subtype /Link /Rect [42 550 310 585] /Border [0 0 1] /A << /S /GoTo /D (synthetic-last) >> >>"))
                    annotations.append(doc.pdf.add("<< /Type /Annot /Subtype /Link /Rect [42 470 420 505] /Border [0 0 1] /A << /S /URI /URI (https://example.invalid/synthetic-link) >> >>"))
                    body += CorpusRawPDF.text("Named GoTo destination: last chapter", x: 42, y: 565)
                    body += CorpusRawPDF.text("Explicit external handoff: example.invalid", x: 42, y: 485)
                }
                doc.page(body, annotations: annotations, reservedID: reserved[page])
            }
            let outlines = doc.pdf.reserve()
            let items = (0..<6).map { _ in doc.pdf.reserve() }
            for i in 0..<6 {
                let prev = i > 0 ? "/Prev \(items[i - 1]) 0 R" : ""
                let next = i < 5 ? "/Next \(items[i + 1]) 0 R" : ""
                doc.pdf.set(items[i], "<< /Title (Chapter \(i + 1)) /Parent \(outlines) 0 R /Dest [\(reserved[i]) 0 R /Fit] \(prev) \(next) >>")
            }
            doc.pdf.set(outlines, "<< /Type /Outlines /First \(items[0]) 0 R /Last \(items[5]) 0 R /Count 6 >>")
            let destinations = index == 13 ? "/Names << /Dests << /Names [(synthetic-first) [\(reserved[0]) 0 R /Fit] (synthetic-last) [\(reserved[5]) 0 R /Fit]] >> >>" : ""
            return try doc.finish(catalogExtra: "/Outlines \(outlines) 0 R /PageMode /UseOutlines /PageLabels << /Nums [0 << /S /r >> 2 << /S /D /St 1 /P (SYN-) >>] >> \(destinations)").data
        }
        if (14...16).contains(index) {
            for (i, geometry) in geometry(index).enumerated() {
                let border = "0.2 0.4 0.7 RG 3 w 30 40 540 680 re S\n"
                let extra = index == 16 ? "/TrimBox [50 60 550 550] /BleedBox [40 50 560 560] /ArtBox [60 70 540 540]" : ""
                doc.page(heading + border + CorpusRawPDF.text("Geometry page \(i + 1)", x: 70, y: 300, size: 24), geometry: geometry, extra: extra)
            }
            return try doc.finish().data
        }
        if index == 17 {
            let alpha = doc.pdf.add("<< /Type /ExtGState /ca 0.45 /CA 0.45 /BM /Multiply >>")
            doc.page(heading + "1 0.2 0.1 rg 80 350 240 220 re f\nq /GSBlend gs 0.1 0.3 1 rg 220 450 250 180 re f Q\n" +
                     CorpusRawPDF.text("Overlapping vector transparency", x: 60, y: 300),
                     resources: "/ExtGState << /GSBlend \(alpha) 0 R >>", extra: "/Group << /S /Transparency /CS /DeviceRGB >>")
        } else if index == 18 {
            doc.page(heading + "0.9 0.8 0.2 rg 0 0 1224 1584 re f\n0 0 0 RG 4 w 36 36 1152 1512 re S\n" +
                     CorpusRawPDF.text("SYNTHETIC print-bleed-poster", x: 80, y: 1_350, size: 48) +
                     CorpusRawPDF.text("Crop, bleed, trim and oversized paper", x: 80, y: 1_240, size: 30),
                     geometry: geometry(index)[0], extra: "/BleedBox [9 9 1215 1575] /TrimBox [36 36 1188 1548] /ArtBox [72 72 1152 1512]")
        } else {
            doc.page("")
            doc.page("0.7 G 1 w 300 380 2 2 re S\n")
            doc.page(CorpusRawPDF.text("SPARSE PAGE THREE", x: 42, y: 744))
        }
        return try doc.finish().data
    }

    private static func annotations(_ index: Int, document: CorpusRawDocument, heading: String) throws -> Data {
        var doc = document
        var annots: [Int] = []
        var content = heading + CorpusRawPDF.text("Review anchor: synthetic orange bridge", x: 42, y: 680)
        func annotation(_ subtype: String, rect: String, entries: String, appearance: Int? = nil, contents: String? = nil) -> String {
            "<< /Type /Annot /Subtype /\(subtype) /Rect \(rect) /F 4 /Contents \(CorpusRawPDF.literal(contents ?? "SYNTHETIC REVIEW \(subtype)")) /T (Synthetic Reviewer) \(entries) \(appearance.map { "/AP << /N \($0) 0 R >>" } ?? "") >>"
        }
        switch index {
        case 3:
            let blend = doc.pdf.add("<< /Type /ExtGState /ca 0.55 /CA 0.55 /BM /Multiply >>")
            for (i, subtype) in ["Highlight", "Underline", "Squiggly", "StrikeOut"].enumerated() {
                let y = 630 - i * 60
                content += CorpusRawPDF.text("Markup target \(i + 1)", x: 60, y: Double(y + 5))
                let draw: String
                switch subtype {
                case "Highlight": draw = "/HighlightBlend gs 1 1 0 rg 0 0 240 24 re f"
                case "StrikeOut": draw = "1 0 0 RG 2 w 0 12 m 240 12 l S"
                case "Squiggly":
                    draw = "1 0 0 RG 1.5 w 0 4 m " + (1...60).map { "\($0 * 4) \($0 % 2 == 0 ? 4 : 8) l" }.joined(separator: " ") + " S"
                default: draw = "1 0 0 RG 2 w 0 4 m 240 4 l S"
                }
                let ap = doc.appearance(draw, width: 240, height: 24,
                    resources: subtype == "Highlight" ? "/ExtGState << /HighlightBlend \(blend) 0 R >>" : "")
                annots.append(doc.pdf.add(annotation(subtype, rect: "[60 \(y) 300 \(y + 24)]",
                    entries: "/C [1 1 0] /QuadPoints [60 \(y + 24) 300 \(y + 24) 60 \(y) 300 \(y)]", appearance: ap)))
            }
        case 4:
            let noteAP = doc.appearance("1 0.9 0 rg 0 0 24 24 re f 0 0 0 RG 1 w 3 5 m 21 5 l S 3 10 m 21 10 l S", width: 24, height: 24)
            let note = doc.pdf.add(annotation("Text", rect: "[60 590 84 614]", entries: "/Name /Comment /NM (thread-root)", appearance: noteAP))
            let reply = doc.pdf.add(annotation("Text", rect: "[90 590 114 614]", entries: "/IRT \(note) 0 R /RT /R /NM (thread-reply)", appearance: noteAP))
            let popup = doc.pdf.add("<< /Type /Annot /Subtype /Popup /Rect [320 470 560 650] /Parent \(note) 0 R /Open false >>")
            // Recreate root with an actual popup relationship, preserving the indirect ID.
            doc.pdf.set(note, annotation("Text", rect: "[60 590 84 614]", entries: "/Name /Comment /NM (thread-root) /Popup \(popup) 0 R", appearance: noteAP))
            annots = [note, reply, popup]
        case 5:
            let ink = doc.appearance("0.1 0.2 0.8 RG 3 w 0 0 m 30 40 l 60 15 l 90 70 l 140 20 l S", width: 160, height: 90)
            annots.append(doc.pdf.add(annotation("Ink", rect: "[60 500 220 590]", entries: "/InkList [[60 500 90 540 120 515 150 570 200 520]] /C [0.1 0.2 0.8] /BS << /W 3 >>", appearance: ink)))
            for (i, shape) in ["Square", "Circle", "Polygon", "PolyLine"].enumerated() {
                let x = 60 + i * 125
                let path: String
                switch shape {
                case "Circle": path = "50 5 m 74.853 5 95 25.147 95 50 c 95 74.853 74.853 95 50 95 c 25.147 95 5 74.853 5 50 c 5 25.147 25.147 5 50 5 c S"
                case "Polygon": path = "0 0 m 100 0 l 50 100 l h S"
                case "PolyLine": path = "0 0 m 100 0 l 50 100 l S"
                default: path = "5 5 90 90 re S"
                }
                let ap = doc.appearance("0 0.5 0 RG 2 w " + path, width: 100, height: 100)
                let vertices = shape == "Polygon" || shape == "PolyLine" ? "/Vertices [\(x) 300 \(x + 100) 300 \(x + 50) 400]" : ""
                annots.append(doc.pdf.add(annotation(shape, rect: "[\(x) 300 \(x + 100) 400]", entries: vertices, appearance: ap)))
            }
        case 6:
            let ap = doc.appearance("0 0 0 RG 0 g 2 w 0 10 m 300 10 l S 0 0 m 0 20 l S 300 0 m 300 20 l S 0 10 m 8 6 l 8 14 l h f 300 10 m 292 6 l 292 14 l h f\n" + CorpusRawPDF.text("41.67 mm", x: 118, y: 15, size: 8), width: 300, height: 24)
            annots.append(doc.pdf.add(annotation("Line", rect: "[60 500 360 524]", entries: "/L [60 510 360 510] /LE [/ClosedArrow /ClosedArrow] /IT /LineDimension /Cap true /Measure << /Type /Measure /Subtype /RL /R (1 in = 10 mm) /X [<< /Type /NumberFormat /U (mm) /C 0.138889 /D 100 >>] /D [<< /Type /NumberFormat /U (mm) /C 0.138889 /D 100 >>] /A [<< /Type /NumberFormat /U (sq mm) /C 0.0192901 /D 100 >>] >>", appearance: ap)))
        default:
            let ap = doc.appearance("0.7 0 0 RG 3 w 2 2 176 56 re S\n" + CorpusRawPDF.text("SYNTHETIC APPROVED", x: 8, y: 22, size: 12, font: "F4"), width: 180, height: 60)
            annots.append(doc.pdf.add(annotation("Stamp", rect: "[60 500 240 560]", entries: "/Name /Approved", appearance: ap)))
            let free = doc.appearance(CorpusRawPDF.text("Typed visual mark only", x: 4, y: 12, size: 14, font: "F2"), width: 220, height: 30)
            annots.append(doc.pdf.add(annotation("FreeText", rect: "[60 430 280 460]", entries: "/DA (/F2 14 Tf 0 g) /DS (font:14pt Times)", appearance: free, contents: "Typed visual mark only")))
            annots.append(doc.pdf.add("<< /Type /Annot /Subtype /Link /Rect [60 360 300 390] /A << /S /URI /URI (https://example.invalid/synthetic) >> /Border [0 0 1] >>"))
            content += CorpusRawPDF.text("Explicit web link - external handoff", x: 60, y: 372)
        }
        doc.page(content, annotations: annots)
        return try doc.finish().data
    }

    private static func forms(_ index: Int, document: CorpusRawDocument, heading: String) throws -> Data {
        var doc = document
        var fields: [Int] = []
        var widgets: [Int] = []
        var content = heading
        func widget(_ type: String, name: String, rect: String, value: String, ap: Int) -> String {
            "<< /Type /Annot /Subtype /Widget /FT /\(type) /T \(CorpusRawPDF.literal(name)) /TU \(CorpusRawPDF.literal(name)) /Rect \(rect) /F 4 /DA (/F1 12 Tf 0 g) \(value) /AP << /N \(ap) 0 R >> >>"
        }
        if index == 8 || index == 11 {
            for (i, name) in ["synthetic_name", "synthetic_notes"].enumerated() {
                let y = 620 - i * 120
                let value = i == 0 ? "Ada Sample" : "First synthetic line\nSecond synthetic line"
                let ap = doc.appearance("1 g 0 0 320 72 re f 0 G 1 w 1 1 318 70 re S 0 g\n" +
                    CorpusRawPDF.text(i == 0 ? value : "First synthetic line", x: 8, y: 44) +
                    (i == 0 ? "" : CorpusRawPDF.text("Second synthetic line", x: 8, y: 22)), width: 320, height: 72)
                let flags = i == 1 ? "/Ff 4096 /MaxLen 200" : "/MaxLen 60"
                let field = doc.pdf.add(widget("Tx", name: name, rect: "[150 \(y) 470 \(y + 72)]", value: "/V \(CorpusRawPDF.literal(value)) /DV \(CorpusRawPDF.literal(value)) \(flags)", ap: ap))
                fields.append(field); widgets.append(field)
                content += CorpusRawPDF.text(i == 0 ? "Name" : "Notes", x: 44, y: Double(y + 28))
            }
        }
        if index == 9 || index == 11 {
            let off = doc.appearance("1 g 0 0 22 22 re f 0 G 1 w 1 1 20 20 re S", width: 22, height: 22)
            let on = doc.appearance("1 g 0 0 22 22 re f 0 G 1 w 1 1 20 20 re S 3 w 4 10 m 9 5 l 18 18 l S", width: 22, height: 22)
            let check = doc.pdf.add("<< /Type /Annot /Subtype /Widget /FT /Btn /T (synthetic_consent) /Rect [60 370 82 392] /F 4 /V /Yes /AS /Yes /AP << /N << /Off \(off) 0 R /Yes \(on) 0 R >> >> >>")
            fields.append(check); widgets.append(check)
            content += CorpusRawPDF.text("Synthetic checkbox checked", x: 96, y: 378)
            let group = doc.pdf.reserve()
            var kids: [Int] = []
            for i in 0..<3 {
                let y = 310 - i * 38
                let state = i == 1 ? "Option2" : "Off"
                let child = doc.pdf.add("<< /Type /Annot /Subtype /Widget /Parent \(group) 0 R /Rect [60 \(y) 82 \(y + 22)] /F 4 /AS /\(state) /AP << /N << /Off \(off) 0 R /Option\(i + 1) \(on) 0 R >> >> >>")
                kids.append(child); widgets.append(child)
                content += CorpusRawPDF.text("Radio choice \(i + 1)", x: 96, y: Double(y + 8))
            }
            doc.pdf.set(group, "<< /FT /Btn /T (synthetic_delivery) /Ff 32768 /V /Option2 /Kids [\(kids.map { "\($0) 0 R" }.joined(separator: " "))] >>")
            fields.append(group)
        }
        if index == 10 || index == 11 {
            let comboAP = doc.appearance("0.95 g 0 0 280 70 re f 0 g\n" + CorpusRawPDF.text("Green", x: 8, y: 42), width: 280, height: 70)
            let listAP = doc.appearance("0.95 g 0 0 280 70 re f 0 g\n" + CorpusRawPDF.text("Green", x: 8, y: 42) + CorpusRawPDF.text("Blue", x: 8, y: 22), width: 280, height: 70)
            let combo = doc.pdf.add(widget("Ch", name: "synthetic_colour", rect: "[290 240 570 310]", value: "/Opt [(Red) (Green) (Blue)] /V (Green) /I [1] /Ff 131072", ap: comboAP))
            let list = doc.pdf.add(widget("Ch", name: "synthetic_multiselect", rect: "[290 140 570 210]", value: "/Opt [(Red) (Green) (Blue)] /V [(Green) (Blue)] /I [1 2] /Ff 2097152", ap: listAP))
            fields += [combo, list]; widgets += [combo, list]
        }
        if index == 11 {
            let ap = doc.appearance("0.9 G 0 0 230 46 re S\n" + CorpusRawPDF.text("UNSIGNED FIELD", x: 8, y: 18), width: 230, height: 46)
            let unsigned = doc.pdf.add(widget("Sig", name: "unsigned_signature_slot", rect: "[60 80 290 126]", value: "", ap: ap))
            fields.append(unsigned); widgets.append(unsigned)
            content += CorpusRawPDF.text("No certificate signature exists in this document.", x: 42, y: 48, size: 10)
        }
        doc.page(content, annotations: widgets)
        let form = doc.pdf.add("<< /Fields [\(fields.map { "\($0) 0 R" }.joined(separator: " "))] /NeedAppearances false /DR << /Font \(doc.fontResources) >> /DA (/F1 12 Tf 0 g) >>")
        return try doc.finish(catalogExtra: "/AcroForm \(form) 0 R").data
    }

    static func adversarial() -> [CorpusRecipe] {
        let kinds = ["malformed", "truncated", "javascript", "launch", "remote-action", "xfa", "hidden-canaries", "incremental-history"]
        return kinds.map { kind in
            let hidden = kind == "hidden-canaries" || kind == "incremental-history"
            let category = hidden ? "sanitization" : "negative"
            var tokens: [CorpusText] = []
            var structures: [String: String] = [:]
            var outcome = "opensInertlyNoAutomaticAction"
            if kind == "malformed" || kind == "truncated" { outcome = "rejectMalformed" }
            if kind == "xfa" { outcome = "unsupportedXFAExplicitFailure" }
            if kind == "hidden-canaries" {
                tokens = [CorpusText("CANARY_VISIBLE_7C41"), CorpusText("CANARY_INVISIBLE_7C41", source: "hidden"),
                          CorpusText("CANARY_OFFPAGE_7C41", source: "hidden"), CorpusText("CANARY_LAYER_7C41", source: "hidden"),
                          CorpusText("CANARY_ATTACHMENT_7C41", page: 0, source: "attachment"),
                          CorpusText("CANARY_METADATA_7C41", page: 0, source: "metadata"),
                          CorpusText("CANARY_XMP_7C41", page: 0, source: "metadata"),
                          CorpusText("CANARY_ANNOTATION_7C41", source: "annotation"),
                          CorpusText("CANARY_CLIPPED_7C41", source: "hidden"),
                          CorpusText("CANARY_IMAGE_7C41", source: "ocr"),
                          CorpusText("CANARY_OCR_7C41", source: "hidden")]
                structures = ["canaryLocations": "Visible text; image pixels spelling CANARY_IMAGE_7C41; vector outlines; 3 Tr invisible text; clipped/off-page text; OCR text; OFF optional-content group; Info; XMP; embedded file plus FileAttachment; annotation contents; thumbnail pixel pattern.",
                              "thumbnail": "Actual /Thumb Image XObject (unique RGB checkerboard); inspect decoded pixels, not text grep.",
                              "vectorCanary": "Three outlined geometric letters ABC inside rectangle [420 120 570 200].",
                              "imageCanary": "Native-rasterized CANARY_IMAGE_7C41 inside rectangle [42 200 402 320]."]
                outcome = "opensWithHiddenContentSanitizeOrReconstructBeforeSharing"
            }
            if kind == "incremental-history" {
                tokens = [CorpusText("CURRENT_REVISION_CLEAN_9B62"), CorpusText("CANARY_PREVIOUS_REVISION_9B62", page: 0, source: "previousRevision")]
                structures = ["revisionChain": "Two complete classic-xref revisions. Last trailer /Prev points to original startxref. Replaced original content stream remains recoverable only through history/bytes."]
                outcome = "opensCurrentRevisionPreviousBytesRemainSensitive"
            }
            return CorpusRecipe(id: kind, path: "\(category)/\(kind).pdf", category: category,
                pageCount: kind == "malformed" || kind == "truncated" ? 0 : 1,
                properties: CorpusProperties(documentClass: kind, recipe: "raw-special-\(kind)-v1",
                    features: [kind], fonts: kind == "malformed" || kind == "truncated" ? [] : CorpusRawDocument.fonts,
                    geometry: kind == "malformed" || kind == "truncated" ? [] : [CorpusGeometry()], structures: structures), text: tokens, outcome: outcome) {
                    try hostile(kind)
                }
        }
    }

    static func hostile(_ kind: String) throws -> Data {
        if kind == "malformed" { return Data("%PDF-1.7\n1 0 obj\n<< /Type /Catalog /Pages [ BROKEN\n".utf8) }
        var doc = CorpusRawDocument(title: "Synthetic \(kind)")
        var content = CorpusRawPDF.text("SYNTHETIC \(kind)", x: 42, y: 744, size: 18)
        if kind == "incremental-history" {
            let page = doc.page(CorpusRawPDF.text("CANARY_PREVIOUS_REVISION_9B62", x: 42, y: 700))
            let previous = try doc.finish()
            let replacement = CorpusRawPDF.streamBody("", Data(CorpusRawPDF.text("CURRENT_REVISION_CLEAN_9B62", x: 42, y: 700).utf8))
            return try CorpusRawPDF.incremental(previous, replacements: [(page.content, replacement)])
        }
        if kind == "hidden-canaries" { return try canaries(document: doc) }
        var catalogExtra = ""
        var pageExtra = ""
        switch kind {
        case "javascript":
            let action = doc.pdf.add("<< /S /JavaScript /JS (app.alert\\(\"SYNTHETIC_JS_CANARY\"\\);) >>")
            catalogExtra = "/OpenAction \(action) 0 R /Names << /JavaScript << /Names [(synthetic_script) \(action) 0 R] >> >>"
            pageExtra = "/AA << /O \(action) 0 R >>"
        case "launch":
            let action = doc.pdf.add("<< /S /Launch /F (synthetic-never-execute.txt) /NewWindow false >>")
            catalogExtra = "/OpenAction \(action) 0 R"
        case "remote-action":
            let action = doc.pdf.add("<< /S /GoToR /F << /Type /Filespec /FS /URL /F (https://example.invalid/synthetic-remote.pdf) >> /D [0 /Fit] /NewWindow false >>")
            catalogExtra = "/OpenAction \(action) 0 R"
        case "xfa":
            let template = "<?xml version=\"1.0\"?><template xmlns=\"http://www.xfa.org/schema/xfa-template/3.3/\"><subform name=\"synthetic\" layout=\"tb\"><field name=\"synthetic_field\"><ui><textEdit/></ui></field></subform></template>"
            let datasets = "<?xml version=\"1.0\"?><xfa:datasets xmlns:xfa=\"http://www.xfa.org/schema/xfa-data/1.0/\"><xfa:data><synthetic><synthetic_field>synthetic only</synthetic_field></synthetic></xfa:data></xfa:datasets>"
            let t = doc.pdf.stream("", Data(template.utf8))
            let d = doc.pdf.stream("", Data(datasets.utf8))
            let form = doc.pdf.add("<< /Fields [] /XFA [(template) \(t) 0 R (datasets) \(d) 0 R] >>")
            catalogExtra = "/AcroForm \(form) 0 R /NeedsRendering true"
            content += CorpusRawPDF.text("Unsupported XFA form - do not silently flatten", x: 42, y: 680)
        default: break
        }
        doc.page(content, extra: pageExtra)
        let data = try doc.finish(catalogExtra: catalogExtra).data
        return kind == "truncated" ? Data(data.prefix(45)) : data
    }

    private static func canaries(document: CorpusRawDocument) throws -> Data {
        var doc = document
        doc.pdf.set(doc.info, "<< /Title (Synthetic hidden content) /Author (Synthetic Corpus) /Keywords (CANARY_METADATA_7C41) >>")
        let xmp = doc.pdf.stream("/Type /Metadata /Subtype /XML", Data("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description xmlns:dc=\"http://purl.org/dc/elements/1.1/\" dc:description=\"CANARY_XMP_7C41\"/></rdf:RDF></x:xmpmeta>".utf8))
        let embedded = doc.pdf.stream("/Type /EmbeddedFile /Subtype /text#2Fplain", Data("CANARY_ATTACHMENT_7C41\nSynthetic harmless attachment.\n".utf8))
        let file = doc.pdf.add("<< /Type /Filespec /F (synthetic-canary.txt) /UF \(CorpusRawPDF.unicode("synthetic-canary.txt")) /EF << /F \(embedded) 0 R >> /Desc (Synthetic harmless attachment) >>")
        let ap = doc.appearance("1 0.8 0 rg 0 0 24 24 re f", width: 24, height: 24)
        let attachment = doc.pdf.add("<< /Type /Annot /Subtype /FileAttachment /Rect [42 120 66 144] /FS \(file) 0 R /Name /Paperclip /Contents (CANARY_ANNOTATION_7C41) /AP << /N \(ap) 0 R >> >>")
        let layer = doc.pdf.add("<< /Type /OCG /Name (Synthetic hidden layer) >>")
        let thumbnail = doc.image(width: 24, height: 32, seed: 41)
        let scan = try CorpusNative.canaryImage()
        let pixels = doc.pdf.stream("/Type /XObject /Subtype /Image /Width \(scan.width) /Height \(scan.height) /ColorSpace /DeviceRGB /BitsPerComponent 8", scan.bytes)
        var content = CorpusRawPDF.text("CANARY_VISIBLE_7C41", x: 42, y: 700, size: 20)
        content += "BT /F1 14 Tf 3 Tr 1 0 0 1 42 650 Tm (CANARY_INVISIBLE_7C41) Tj ET\n"
        content += "BT /F1 14 Tf 3 Tr 1 0 0 1 42 250 Tm (CANARY_OCR_7C41) Tj ET\n"
        content += CorpusRawPDF.text("CANARY_OFFPAGE_7C41", x: -900, y: -500)
        content += "q 0 0 1 1 re W n " + CorpusRawPDF.text("CANARY_CLIPPED_7C41", x: 300, y: 600) + "Q\n"
        content += "/OC /HiddenLayer BDC " + CorpusRawPDF.text("CANARY_LAYER_7C41", x: 42, y: 550) + "EMC\n"
        content += "q 360 0 0 120 42 200 cm /CanaryImage Do Q\n"
        // Vector canary ABC built from paths, not an extractable text string.
        content += "0.2 0.1 0.7 RG 4 w 425 120 m 445 195 l 465 120 l S 433 145 m 457 145 l S 480 120 m 480 195 l 510 195 l 515 175 l 480 160 l 515 155 l 515 120 l h S 565 190 m 535 195 l 525 180 l 525 135 l 535 120 l 565 125 l S\n"
        doc.page(content, annotations: [attachment], resources: "/XObject << /CanaryImage \(pixels) 0 R >> /Properties << /HiddenLayer \(layer) 0 R >>", extra: "/Thumb \(thumbnail) 0 R")
        return try doc.finish(catalogExtra: "/Metadata \(xmp) 0 R /Names << /EmbeddedFiles << /Names [(synthetic-canary.txt) \(file) 0 R] >> >> /AF [\(file) 0 R] /OCProperties << /OCGs [\(layer) 0 R] /D << /BaseState /ON /OFF [\(layer) 0 R] /Order [\(layer) 0 R] >> >>").data
    }
}
