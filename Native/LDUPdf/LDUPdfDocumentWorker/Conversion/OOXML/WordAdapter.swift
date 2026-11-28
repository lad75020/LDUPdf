import CoreGraphics
import CoreText
import ImageIO
import Foundation
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

/// Synchronous worker-lane primitive. Caller owns admission, native serialization,
/// deadline/cancellation/drain and selected revision/order. No file or publication authority.
/// No PDFKit/Core Text/Core Graphics object is returned or retained across calls.
nonisolated enum WordAdapter {
    enum Failure: Error, Equatable {
        case unsupportedLayout, resourceLimit, overflow, unsupportedFont
        case incompleteSourceEvidence, ambiguousTable, noEditableText
    }
    enum PDFPolicy: Sendable {
        /// Editable flow requires an explicit policy because source fidelity cannot be guaranteed.
        case requireFaithfulReconstruction
        /// Explicit partial candidate for caller review. Never complete conversion or consent.
        case observedTextWithLoss
        /// Opt in to the bounded source profile and review its editable flow.
        case boundedReconstruction
    }
    struct Output: Sendable {
        let data: Data
        let reports: [DocumentLayout.Report]
        /// Every current route requires review; this value is not publication authorization.
        let requiresReview: Bool
    }
    static let wordNS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let officeNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let inlineNS = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
    static let drawingNS = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let pictureNS = "http://schemas.openxmlformats.org/drawingml/2006/picture"

    static func docxToPDF(_ bytes: Data, checkCancellation: () throws -> Void = {}) throws -> Output {
        try checkCancellation()
        let package = try ConversionOOXMLPackage(bytes, safePoint: checkCancellation)
        guard package.family == .word, let main = package.parts[package.mainPart] else { throw Failure.unsupportedLayout }
        // Headers, themes, settings, numbering and other semantic parts are not
        // silently ignored, even when a producer leaves their effects implicit.
        let permitted = Set([ConversionOOXMLPackage.manifest, ConversionOOXMLPackage.rootRelationships,
                             package.mainPart, relationshipPart(package.mainPart)])
        let links = Array((package.relationships[package.mainPart] ?? [:]).values)
        let styleParts = links.filter { $0.kind == "styles" }
        let resources = Set(links.map(\.target))
        guard styleParts.count <= 1, package.parts.keys.allSatisfy({ permitted.contains($0) || resources.contains($0) }),
              links.allSatisfy({ $0.kind == "image" || $0.kind == "styles" }) else {
            throw Failure.unsupportedLayout
        }
        let root = try WordXML.read(main, check: checkCancellation)
        let styles = try styleParts.first.map { part -> WordNode in
            guard let data = package.parts[part.target] else { throw Failure.unsupportedLayout }
            return try WordXML.read(data, check: checkCancellation)
        }
        let model = try WordDocument(root: root, styles: styles, package: package, check: checkCancellation)
        // Complete parse, image admission, shaping, pagination and containment before
        // beginning serialization. On any failure, no candidate bytes can escape.
        let plan = try WordRender.plan(model, check: checkCancellation)
        let pdf = try WordRender.pdf(plan, check: checkCancellation)
        try checkCancellation()
        return Output(data: pdf, reports: [
            .init(property: .text, state: .observed, reason: "Bounded direct-format paragraphs/runs rendered with full UTF-16 coverage."),
            .init(property: .styles, state: .observed, reason: "Basic named and direct bold/italic/half-point sizes and black paint only; unsupported style properties refuse."),
            .init(property: .fonts, state: .requiresReview, reason: "Explicit supported base fonts; absent font/size uses this subset's Helvetica 12 default, not Word theme resolution."),
            .init(property: .tables, state: .observed, reason: "Explicit borderless rectangular grids, one paragraph per cell; no table inference."),
            .init(property: .graphics, state: .observed, reason: "Embedded bounded inline PNG/JPEG only; unsupported drawing grammar refuses."),
            .init(property: .geometry, state: .requiresReview, reason: "Explicit page size/margins and page breaks; bounded Core Text flow, not arbitrary Word pagination."),
            .init(property: .metadata, state: .unsupported, reason: "No source metadata or Office editing semantics are transferred to PDF.")
        ], requiresReview: true)
    }

    static func pdfToDOCX(_ bytes: Data, pageOrdinals: [Int], policy: PDFPolicy = .requireFaithfulReconstruction,
                          checkCancellation: () throws -> Void = {}) throws -> Output {
        try checkCancellation()
        if case .requireFaithfulReconstruction = policy { throw Failure.incompleteSourceEvidence }
        let extraction = try DocumentLayout.extract(bytes, pageOrdinals: pageOrdinals,
                                                    requireOrderedBlocks: policy != .boundedReconstruction, checkCancellation: checkCancellation)
        if case .boundedReconstruction = policy {
            let pages = try WordPDFSource.inspect(bytes, extraction: extraction, check: checkCancellation)
            let parts = try WordDocument.exportReconstruction(pages, extraction: extraction, check: checkCancellation)
            let docx = try ConversionOOXMLPackage.write(parts, safePoint: checkCancellation)
            try checkCancellation()
            let observations = extraction.pages.flatMap(\.reports).filter {
                $0.property != .tables && $0.property != .graphics
            }
            return Output(data: docx, reports: extraction.reports + observations + [
                .init(property: .tables, state: .requiresReview, reason: "Complete ruled rectangles become editable grids. Word reflows cell text and uses standard borders and row heights."),
                .init(property: .graphics, state: .requiresReview, reason: "Admitted device RGB samples become inline PNG at the observed point size. Word determines placement and device color can vary."),
                .init(property: .geometry, state: .requiresReview, reason: "Selected occurrences use explicit page breaks and top-to-bottom flow. Absolute offsets, spacing and pagination may change."),
                .init(property: .text, state: .requiresReview, reason: "Matched source labels become editable paragraphs and cells. PDFKit inter-block separators are replaced by document structure.")
            ], requiresReview: true)
        }
        let body = try WordDocument.export(extraction, check: checkCancellation)
        let docx = try ConversionOOXMLPackage.write(packageParts(body: body), safePoint: checkCancellation)
        try checkCancellation()
        return Output(data: docx, reports: extraction.reports + extraction.pages.flatMap(\.reports) + [
            .init(property: .text, state: .requiresReview, reason: "Exact native Unicode/separators and observed style ranges retained; source paragraph semantics and reading order are not proved."),
            .init(property: .geometry, state: .unsupported, reason: "Selected occurrences use explicit page breaks and observed media size; absolute placement/crop/line wrapping are lost."),
            .init(property: .graphics, state: .unsupported, reason: "T055 supplies no proven source images/vectors; graphics are omitted in this explicitly partial text candidate."),
            .init(property: .tables, state: .unsupported, reason: "Ambiguous table candidates refuse; no table structure is inferred."),
            .init(property: .styles, state: .requiresReview, reason: "Observed size and bold/italic retained; fonts mapped to supported base families, paint/color/other styles lost.")
        ], requiresReview: true)
    }

    private static func relationshipPart(_ owner: String) -> String {
        let components = owner.split(separator: "/")
        return components.dropLast().joined(separator: "/") + "/_rels/" + String(components.last ?? "") + ".rels"
    }
    /// Shared OPC envelope only; semantic parsing/rendering remains independent.
    static func packageParts(body: String, images: [Data] = []) -> [String: Data] {
        let document = "<w:document xmlns:w=\"\(wordNS)\" xmlns:r=\"\(officeNS)\" xmlns:wp=\"\(inlineNS)\" xmlns:a=\"\(drawingNS)\" xmlns:pic=\"\(pictureNS)\"><w:body>\(body)</w:body></w:document>"
        var parts = [
            "[Content_Types].xml": Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>\(images.isEmpty ? "" : "<Default Extension=\"png\" ContentType=\"image/png\"/>")<Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/></Types>".utf8),
            "_rels/.rels": Data("<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"main\" Type=\"\(officeNS)/officeDocument\" Target=\"word/document.xml\"/></Relationships>".utf8),
            "word/document.xml": Data(document.utf8)
        ]
        if !images.isEmpty {
            var relationships = "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            for (index, image) in images.enumerated() {
                let id = index + 1
                let target = "media/image\(id).png"
                parts["word/" + target] = image
                relationships += "<Relationship Id=\"image\(id)\" Type=\"\(officeNS)/image\" Target=\"\(target)\"/>"
            }
            parts["word/_rels/document.xml.rels"] = Data((relationships + "</Relationships>").utf8)
        }
        return parts
    }
}

/// Closed PDF content profile. Core Graphics resolves the selected page dictionaries
/// and streams. The grammar consumes every content line, including unknown operators
/// a CGPDFScanner table could skip. The accepted streams are small and unfiltered.
nonisolated enum WordPDFSource {
    typealias Failure = WordAdapter.Failure

    enum Item {
        case text(DocumentLayout.Block)
        case table(widths: [CGFloat], rows: [[DocumentLayout.Block]])
        case image(Data, CGSize)
    }

    private struct Rule {
        let start: CGPoint
        let end: CGPoint
    }

    private struct Positioned {
        let bounds: CGRect
        let item: Item
    }

    static func inspect(_ bytes: Data, extraction: DocumentLayout.Extraction,
                        check: () throws -> Void) throws -> [[Item]] {
        guard extraction.pages.count <= 64 else { throw Failure.resourceLimit }
        try check()
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              let catalog = document.catalog, keys(catalog).isSubset(of: ["Type", "Pages"]),
              hasName(catalog, "Type", "Catalog") else {
            throw Failure.unsupportedLayout
        }
        var pixels = 0
        return try extraction.pages.map { observed in
            try check()
            guard let page = document.page(at: observed.sourceOrdinal + 1),
                  page.rotationAngle == 0, page.getBoxRect(.mediaBox) == observed.mediaBox,
                  page.getBoxRect(.cropBox) == observed.cropBox, observed.cropBox == observed.mediaBox,
                  observed.mediaBox.origin == .zero, let dictionary = page.dictionary,
                  keys(dictionary).isSubset(of: ["Type", "Parent", "MediaBox", "CropBox", "Rotate", "Resources", "Contents"]),
                  hasName(dictionary, "Type", "Page"),
                  let resources = child(dictionary, "Resources"),
                  keys(resources).isSubset(of: ["Font", "XObject", "ProcSet"]) else {
                throw Failure.unsupportedLayout
            }
            var stream: CGPDFStreamRef?
            guard CGPDFDictionaryGetStream(dictionary, "Contents", &stream), let stream else {
                throw Failure.unsupportedLayout
            }
            let data = try raw(stream, maximum: 128 * 1024, allowed: ["Length"], check: check)
            guard data.allSatisfy({ $0 == 9 || $0 == 10 || $0 == 13 || (32...126).contains($0) }) else {
                throw Failure.unsupportedLayout
            }
            return try inspectPage(String(decoding: data, as: UTF8.self), resources: resources,
                                   observed: observed, pixels: &pixels, check: check)
        }
    }

    private struct Lines {
        private let lines: [Substring]
        private var position = 0
        init(_ content: String) {
            lines = content.utf8.split(whereSeparator: { $0 == 10 || $0 == 13 })
                .map { Substring(String(decoding: $0, as: UTF8.self)) }
        }
        mutating func next() -> [Substring]? {
            while position < lines.count {
                let words = lines[position].split(whereSeparator: \.isWhitespace)
                position += 1
                if !words.isEmpty { return words }
            }
            return nil
        }
        mutating func take(_ op: String, _ count: Int) throws -> [Substring] {
            guard let words = next(), words.count == count + 1, words.last == Substring(op) else {
                throw Failure.unsupportedLayout
            }
            return Array(words.dropLast())
        }
    }

    private static func inspectPage(_ content: String, resources: CGPDFDictionaryRef, observed: DocumentLayout.Page,
                                    pixels: inout Int, check: () throws -> Void) throws -> [Item] {
        var lines = Lines(content), rules: [Rule] = [], text: [Positioned] = []
        var matched = Set<Int>()
        var picture: Positioned?
        while let words = lines.next() {
            try check()
            switch (words[words.count - 1], words.count) {
            case ("BT", 1):
                guard text.count < observed.blocks.count else { throw Failure.incompleteSourceEvidence }
                text.append(try readText(&lines, resources: resources, blocks: observed.blocks,
                                         matched: &matched, box: observed.cropBox))
            case ("m", 3):
                guard rules.count < 34 else { throw Failure.resourceLimit }
                let start = CGPoint(x: try integer(words[0]), y: try integer(words[1]))
                let end = try lines.take("l", 2).map(integer)
                _ = try lines.take("S", 0)
                rules.append(Rule(start: start, end: CGPoint(x: end[0], y: end[1])))
            case ("q", 1):
                guard picture == nil else { throw Failure.unsupportedLayout }
                picture = try readImage(&lines, resources: resources, box: observed.cropBox,
                                        pixels: &pixels, check: check)
            default:
                throw Failure.unsupportedLayout
            }
        }
        guard text.count == observed.blocks.count else { throw Failure.incompleteSourceEvidence }
        var items = try arrange(text, rules: rules, observed: observed, check: check)
        if let picture { items.append(picture) }
        items.sort { $0.bounds.midY > $1.bounds.midY }
        for (upper, lower) in zip(items, items.dropFirst()) {
            guard upper.bounds.minY > lower.bounds.maxY else { throw Failure.unsupportedLayout }
        }
        guard !items.isEmpty else { throw Failure.noEditableText }
        return items.map(\.item)
    }

    private static func readText(_ lines: inout Lines, resources: CGPDFDictionaryRef,
                                 blocks: [DocumentLayout.Block], matched: inout Set<Int>, box: CGRect) throws -> Positioned {
        let font = try lines.take("Tf", 2)
        let size = try integer(font[1])
        guard (6...48).contains(size), let fonts = child(resources, "Font"),
              let definition = child(fonts, try name(font[0])),
              keys(definition).isSubset(of: ["Type", "Subtype", "BaseFont"]),
              hasName(definition, "Type", "Font"), hasName(definition, "Subtype", "Type1"),
              hasName(definition, "BaseFont", "Helvetica") else { throw Failure.unsupportedFont }
        let matrix = try lines.take("Tm", 6).map(integer)
        let literal = try lines.take("Tj", 1)[0]
        _ = try lines.take("ET", 0)
        guard Array(matrix.prefix(4)) == [1, 0, 0, 1],
              literal.first == "(", literal.last == ")" else { throw Failure.unsupportedLayout }
        let label = literal.dropFirst().dropLast()
        guard (1...64).contains(label.utf8.count), label.utf8.allSatisfy(isAlphanumeric) else {
            throw Failure.incompleteSourceEvidence
        }
        let nativeFont = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        guard CTFontCopyPostScriptName(nativeFont) as String == "Helvetica" else { throw Failure.unsupportedFont }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(label), attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): nativeFont
        ]))
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            .offsetBy(dx: matrix[4], dy: matrix[5])
        let candidates = blocks.indices.filter { index in
            let block = blocks[index]
            return block.text == String(label) && block.bounds.intersects(ink) &&
                block.spans.allSatisfy { $0.fontName == "Helvetica" && $0.fontSize == size && !$0.bold && !$0.italic }
        }
        guard candidates.count == 1, let index = candidates.first, matched.insert(index).inserted else {
            throw Failure.incompleteSourceEvidence
        }
        let block = blocks[index]
        let bounds = block.bounds.union(ink).insetBy(dx: -1, dy: -1)
        guard !ink.isEmpty, block.bounds.intersects(ink),
              box.contains(bounds), bounds.width <= box.width - 36 else {
            throw Failure.unsupportedLayout
        }
        return Positioned(bounds: bounds, item: .text(block))
    }

    private static func arrange(_ text: [Positioned], rules: [Rule], observed: DocumentLayout.Page,
                                check: () throws -> Void) throws -> [Positioned] {
        if rules.isEmpty {
            guard observed.tableCandidates.isEmpty else { throw Failure.ambiguousTable }
            return text
        }
        let horizontal = rules.filter { $0.start.y == $0.end.y }
        let vertical = rules.filter { $0.start.x == $0.end.x }
        let xs = Set(vertical.map(\.start.x)).sorted()
        let ys = Set(horizontal.map(\.start.y)).sorted(by: >)
        guard (3...17).contains(xs.count), (3...17).contains(ys.count),
              xs.count == vertical.count, ys.count == horizontal.count,
              rules.count == xs.count + ys.count,
              let left = xs.first, let right = xs.last, let top = ys.first, let bottom = ys.last,
              horizontal.allSatisfy({ min($0.start.x, $0.end.x) == left && max($0.start.x, $0.end.x) == right }),
              vertical.allSatisfy({ min($0.start.y, $0.end.y) == bottom && max($0.start.y, $0.end.y) == top }) else {
            throw Failure.ambiguousTable
        }
        let bounds = CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
        let strokeBounds = bounds.insetBy(dx: -0.5, dy: -0.5)
        let widths = zip(xs.dropFirst(), xs).map { $0.0 - $0.1 }
        guard observed.cropBox.contains(strokeBounds), bounds.width <= observed.mediaBox.width - 36,
              widths.allSatisfy({ $0 >= 20 }),
              zip(ys, ys.dropFirst()).allSatisfy({ $0.0 - $0.1 >= 16 }) else { throw Failure.ambiguousTable }

        var rows = [[DocumentLayout.Block]]()
        var used = Set<Int>()
        for (upper, lower) in zip(ys, ys.dropFirst()) {
            var row: [DocumentLayout.Block] = []
            for (leading, trailing) in zip(xs, xs.dropFirst()) {
                try check()
                let interior = CGRect(x: leading, y: lower, width: trailing - leading, height: upper - lower)
                    .insetBy(dx: 6, dy: 0.5)
                let matches = text.indices.filter { interior.contains(text[$0].bounds) }
                guard matches.count == 1, let index = matches.first, used.insert(index).inserted,
                      case .text(let block) = text[index].item else { throw Failure.ambiguousTable }
                row.append(block)
            }
            rows.append(row)
        }
        let outside = text.indices.filter { !used.contains($0) }.map { text[$0] }
        guard !outside.contains(where: { $0.bounds.intersects(strokeBounds) }) else { throw Failure.ambiguousTable }
        return outside + [Positioned(bounds: strokeBounds, item: .table(widths: widths, rows: rows))]
    }

    private static func readImage(_ lines: inout Lines, resources: CGPDFDictionaryRef, box: CGRect,
                                  pixels: inout Int, check: () throws -> Void) throws -> Positioned {
        let matrix = try lines.take("cm", 6).map(integer)
        let resource = try name(lines.take("Do", 1)[0])
        _ = try lines.take("Q", 0)
        let bounds = CGRect(x: matrix[4], y: matrix[5], width: matrix[0], height: matrix[3])
        guard matrix[1] == 0, matrix[2] == 0, matrix[0] > 0, matrix[3] > 0,
              box.contains(bounds), bounds.width <= box.width - 36, bounds.height <= box.height - 48,
              let objects = child(resources, "XObject") else { throw Failure.unsupportedLayout }
        var stream: CGPDFStreamRef?
        guard CGPDFDictionaryGetStream(objects, resource, &stream), let stream,
              let dictionary = CGPDFStreamGetDictionary(stream),
              hasName(dictionary, "Type", "XObject"), hasName(dictionary, "Subtype", "Image"),
              hasName(dictionary, "ColorSpace", "DeviceRGB") else { throw Failure.unsupportedLayout }
        var width = 0, height = 0, bits = 0
        guard CGPDFDictionaryGetInteger(dictionary, "Width", &width), (1...512).contains(width),
              CGPDFDictionaryGetInteger(dictionary, "Height", &height), (1...512).contains(height),
              CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bits), bits == 8 else {
            throw Failure.unsupportedLayout
        }
        guard width * height <= 4_194_304 - pixels else { throw Failure.resourceLimit }
        let allowed: Set<String> = ["Type", "Subtype", "ColorSpace", "Width", "Height", "BitsPerComponent", "Length"]
        let samples = try raw(stream, maximum: width * height * 3, allowed: allowed, check: check)
        guard samples.count == width * height * 3,
              let provider = CGDataProvider(data: samples as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                                  bytesPerRow: width * 3, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw Failure.unsupportedLayout
        }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else {
            throw Failure.unsupportedLayout
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), png.length > 0, png.length <= 1024 * 1024 else {
            throw Failure.resourceLimit
        }
        try check()
        pixels += width * height
        return Positioned(bounds: bounds, item: .image(png as Data, bounds.size))
    }

    private static func raw(_ stream: CGPDFStreamRef, maximum: Int, allowed: Set<String>,
                            check: () throws -> Void) throws -> Data {
        var length = 0
        guard let dictionary = CGPDFStreamGetDictionary(stream), keys(dictionary).isSubset(of: allowed),
              CGPDFDictionaryGetInteger(dictionary, "Length", &length), length > 0 else {
            throw Failure.unsupportedLayout
        }
        guard length <= maximum else { throw Failure.resourceLimit }
        try check()
        var format = CGPDFDataFormat.raw
        guard let bytes = CGPDFStreamCopyData(stream, &format), format == .raw, CFDataGetLength(bytes) == length else {
            throw Failure.unsupportedLayout
        }
        try check()
        return bytes as Data
    }

    private static func keys(_ dictionary: CGPDFDictionaryRef) -> Set<String> {
        var names = Set<String>()
        withUnsafeMutablePointer(to: &names) { pointer in
            CGPDFDictionaryApplyFunction(dictionary, { key, _, context in
                _ = context?.assumingMemoryBound(to: Set<String>.self).pointee.insert(String(cString: key))
            }, pointer)
        }
        return names
    }

    private static func child(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var result: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dictionary, key, &result) else { return nil }
        return result
    }

    private static func hasName(_ dictionary: CGPDFDictionaryRef, _ key: String, _ value: String) -> Bool {
        var name: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(dictionary, key, &name) && name.map { String(cString: $0) } == value
    }

    private static func integer(_ word: Substring) throws -> CGFloat {
        guard word.count <= 6, let value = Int(word), abs(value) <= 14_400 else {
            throw Failure.unsupportedLayout
        }
        return CGFloat(value)
    }

    private static func name(_ token: Substring) throws -> String {
        let name = token.dropFirst()
        guard token.first == "/", (1...32).contains(name.utf8.count), name.utf8.allSatisfy(isAlphanumeric) else {
            throw Failure.unsupportedLayout
        }
        return String(name)
    }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }
}
