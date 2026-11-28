import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit

/// Synchronous worker-lane primitive. The caller retains native execution,
/// deadline and cancellation ownership. No native object escapes this call.
/// These observations are not a ConversionResult, fidelity consent or Q5 proof.
nonisolated enum DocumentLayout {
    enum Failure: Error, Equatable {
        case invalidPDF, permissionDenied, invalidSelection, resourceLimit
        case unsupportedGeometry, unsupportedText, ambiguousGeometry
        case invalidLayout, layoutOverflow, cancelled
    }

    struct Limits: Sendable {
        var sourceBytes = 16 * 1024 * 1024
        var pages = 100
        var characters = 20_000
        var blocks = 1_000
        var pixels = 4_194_304

        fileprivate func validate() throws {
            guard (1...16 * 1024 * 1024).contains(sourceBytes), (1...100).contains(pages),
                  (1...20_000).contains(characters), (1...1_000).contains(blocks),
                  (1...4_194_304).contains(pixels) else { throw Failure.resourceLimit }
        }
    }

    enum Property: String, Sendable, Equatable {
        case selectedOrder, geometry, text, readingOrder, fonts, styles, tables
        case graphics, annotations, forms, links, metadata
    }
    enum Fidelity: Sendable, Equatable {
        case observed, requiresReview, substituted, unsupported, unassessed
    }
    struct Report: Sendable, Equatable {
        let property: Property
        let state: Fidelity
        /// Fixed explanation; never an exception, path or untrusted diagnostic.
        let reason: String
    }
    struct Glyph: Sendable, Equatable {
        /// PDFKit character index in the admitted one-to-one UTF-16 profile.
        let sourceIndex: Int
        let text: String
        let bounds: CGRect
    }
    struct Span: Sendable, Equatable {
        let text: String
        let fontName: String
        let fontSize: CGFloat
        let bold: Bool
        let italic: Bool
    }
    struct Block: Sendable, Equatable {
        let text: String
        let bounds: CGRect
        let glyphs: [Glyph]
        let spans: [Span]
    }
    enum CellKind: Sendable, Equatable { case text }
    struct Cell: Sendable, Equatable {
        let text: String
        let bounds: CGRect
        /// PDF text has no spreadsheet type or formula provenance. Preserve
        /// lexemes (including 007, -2, =SUM and @) as text, never infer formulas.
        let kind: CellKind
    }
    struct TableCandidate: Sendable, Equatable {
        let rows: [[Cell]]
        let requiresReview: Bool
    }
    struct Page: Sendable, Equatable {
        let sourceOrdinal: Int
        /// Unrotated PDF user space, lower-left origin, in points.
        let mediaBox: CGRect
        let cropBox: CGRect
        /// Exact native UTF-16 sequence, including separators absent from blocks.
        let nativeText: String
        let blocks: [Block]
        let tableCandidates: [TableCandidate]
        let reports: [Report]
    }
    struct Extraction: Sendable, Equatable {
        let pages: [Page]
        let reports: [Report]
        var requiresReview: Bool {
            (reports + pages.flatMap(\.reports)).contains { $0.state != .observed }
        }
    }

    /// Only already-owned bytes and ordered zero-based occurrences. The caller
    /// must bind these ordinals to its admitted revision/selection before use.
    /// Native parser calls are not preemptible; safe points surround them.
    static func extract(_ source: Data, pageOrdinals: [Int], limits: Limits = .init(),
                        requireOrderedBlocks: Bool = true, checkCancellation: () throws -> Void = {}) throws -> Extraction {
        try limits.validate()
        guard !source.isEmpty, source.count <= limits.sourceBytes else { throw Failure.resourceLimit }
        guard !pageOrdinals.isEmpty, pageOrdinals.count <= limits.pages else { throw Failure.invalidSelection }
        try checkCancellation()
        guard source.prefix(5) == Data("%PDF-".utf8), let document = PDFDocument(data: source) else { throw Failure.invalidPDF }
        try checkCancellation()
        guard !document.isLocked, !document.isEncrypted, document.allowsCopying else { throw Failure.permissionDenied }
        guard document.pageCount > 0, document.pageCount <= limits.pages else { throw Failure.resourceLimit }
        guard pageOrdinals.allSatisfy({ (0..<document.pageCount).contains($0) }) else { throw Failure.invalidSelection }
        var pages: [Page] = [], characters = 0, blocks = 0
        for ordinal in pageOrdinals {
            try checkCancellation()
            guard let page = document.page(at: ordinal) else { throw Failure.invalidPDF }
            let media = page.bounds(for: .mediaBox), crop = page.bounds(for: .cropBox)
            guard valid(media), valid(crop), media.contains(crop), page.rotation == 0,
                  media.width <= 14_400, media.height <= 14_400 else { throw Failure.unsupportedGeometry }
            let count = page.numberOfCharacters
            guard count >= 0, count <= limits.characters - characters else { throw Failure.resourceLimit }
            try checkCancellation()
            let extracted = try extractBlocks(page, count: count, box: media, limit: limits.blocks - blocks,
                                              characterLimit: limits.characters - characters, requireOrderedBlocks: requireOrderedBlocks, check: checkCancellation)
            characters += extracted.units
            blocks += extracted.blocks.count
            let tables = try tableCandidates(extracted.blocks, check: checkCancellation)
            let reports: [Report] = [
                .init(property: .geometry, state: .observed, reason: "Unrotated native media/crop boxes and selection rectangles; no source quad proof."),
                .init(property: .text, state: .requiresReview, reason: "Native Unicode and separators are retained separately; reconstructed blocks omit boundary whitespace."),
                .init(property: .readingOrder, state: .requiresReview, reason: "Native order retained and geometric contradictions refused; semantic order is not proved."),
                .init(property: .fonts, state: .requiresReview, reason: "Native font observations only; embedded/subset identity and prior substitution are not proved."),
                .init(property: .styles, state: .requiresReview, reason: "Font size/traits observed; color, transparency, clipping and text paint mode are not reconstructed."),
                .init(property: .tables, state: .requiresReview, reason: "Geometry supplies candidates only; cell types, merges, boundaries and table intent require review."),
                .init(property: .graphics, state: .unassessed, reason: "Images, vectors, masks and hidden/marked content are not reconstructed."),
                .init(property: .annotations, state: annotationState(page), reason: "Annotation appearances and semantics are not extracted."),
                .init(property: .forms, state: .unassessed, reason: "Form values, actions and structure are not extracted or executed."),
                .init(property: .links, state: .unassessed, reason: "Links and actions are not extracted or followed.")
            ]
            pages.append(Page(sourceOrdinal: ordinal, mediaBox: media, cropBox: crop, nativeText: extracted.nativeText,
                              blocks: extracted.blocks, tableCandidates: tables, reports: reports))
        }
        try checkCancellation()
        return Extraction(pages: pages, reports: [
            .init(property: .selectedOrder, state: .observed, reason: "Explicit selected occurrences retained, including duplicates."),
            .init(property: .metadata, state: .unassessed, reason: "Document metadata and nonselected content are not reconstructed.")
        ])
    }

    private static func extractBlocks(_ page: PDFPage, count: Int, box: CGRect, limit: Int,
                                      characterLimit: Int, requireOrderedBlocks: Bool, check: () throws -> Void) throws -> (blocks: [Block], units: Int, nativeText: String) {
        let nativeText = page.attributedString ?? NSAttributedString(string: "")
        guard nativeText.length <= characterLimit else { throw Failure.resourceLimit }
        guard Array(nativeText.string.utf16) == Array((page.string ?? "").utf16), supported(nativeText.string) else { throw Failure.unsupportedText }
        if count == 0 {
            guard nativeText.length == 0 else { throw Failure.unsupportedText }
            return ([], 0, nativeText.string)
        }
        // Selection.string may expand a singleton separator into neighboring text.
        // Skip separators from the native text, not the expanded selection;
        // require exact text agreement before using each remaining selection box.
        let units = Array(nativeText.string.utf16)
        guard units.count == count, !units.contains(where: { (0xD800...0xDFFF).contains($0) }) else {
            throw Failure.unsupportedText
        }
        var groups: [[Glyph]] = [], current: [Glyph] = []
        for index in 0..<count {
            try check()
            let text = String(decoding: units[index...index], as: UTF16.self)
            if content(text).isEmpty { continue }
            guard let selection = page.selection(for: NSRange(location: index, length: 1)),
                  let selected = selection.string, Array(selected.utf16) == [units[index]] else {
                throw Failure.unsupportedText
            }
            let rect = selection.bounds(for: page)

            guard valid(rect), box.insetBy(dx: -0.1, dy: -0.1).contains(rect) else { throw Failure.ambiguousGeometry }
            if let previous = current.last {
                let overlap = min(previous.bounds.maxY, rect.maxY) - max(previous.bounds.minY, rect.minY)
                let sameRow = overlap >= min(previous.bounds.height, rect.height) * 0.5
                if sameRow && rect.minX < previous.bounds.maxX - min(previous.bounds.width, rect.width) * 0.6 {

                    throw Failure.ambiguousGeometry
                }
                if !sameRow || rect.minX - previous.bounds.maxX > max(18, rect.height * 1.5) {
                    guard groups.count < limit else { throw Failure.resourceLimit }
                    groups.append(current); current = []
                }
            }
            current.append(Glyph(sourceIndex: index, text: text, bounds: rect))
        }
        if !current.isEmpty {
            guard groups.count < limit else { throw Failure.resourceLimit }
            groups.append(current)
        }

        var result: [Block] = []
        for group in groups {
            try check()
            guard let first = group.first, let last = group.last else { throw Failure.unsupportedText }
            let range = NSRange(location: first.sourceIndex, length: last.sourceIndex - first.sourceIndex + 1)
            let attributed = nativeText.attributedSubstring(from: range)
            guard content(attributed.string) == content(group.map(\.text).joined()) else { throw Failure.unsupportedText }
            let bounds = group.reduce(CGRect.null) { $0.union($1.bounds) }
            if requireOrderedBlocks, let previous = result.last {
                let overlap = min(previous.bounds.maxY, bounds.maxY) - max(previous.bounds.minY, bounds.minY)
                let sameRow = overlap >= min(previous.bounds.height, bounds.height) * 0.5
                guard (sameRow && bounds.minX >= previous.bounds.maxX) || (!sameRow && bounds.maxY <= previous.bounds.minY + 0.5) else { throw Failure.ambiguousGeometry }
            }
            let spans = try extractSpans(attributed, check: check)
            result.append(Block(text: attributed.string, bounds: bounds, glyphs: group, spans: spans))
        }
        guard content(result.map(\.text).joined()) == content(nativeText.string) else { throw Failure.unsupportedText }
        return (result, count, nativeText.string)
    }

    private static func extractSpans(_ text: NSAttributedString, check: () throws -> Void) throws -> [Span] {
        var result: [Span] = [], offset = 0
        while offset < text.length {
            try check()
            var range = NSRange()
            let attributes = text.attributes(at: offset, effectiveRange: &range)
            guard range.length > 0, let font = attributes[.font] as? NSFont,
                  font.fontName.utf8.count <= 128, font.pointSize.isFinite, (1...144).contains(font.pointSize) else { throw Failure.unsupportedText }
            let value = text.attributedSubstring(from: range)
            let line = CTLineCreateWithAttributedString(value)
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                try check()
                // RTL/mixed directional order is not reconstructed by this
                // conservative axis-aligned extraction subset.
                guard !CTRunGetStatus(run).contains(.rightToLeft) else { throw Failure.unsupportedText }
            }
            let traits = font.fontDescriptor.symbolicTraits
            result.append(Span(text: value.string, fontName: font.fontName, fontSize: font.pointSize,
                               bold: traits.contains(.bold), italic: traits.contains(.italic)))
            offset = NSMaxRange(range)
        }
        return result
    }

    private static func tableCandidates(_ blocks: [Block], check: () throws -> Void) throws -> [TableCandidate] {
        var rows: [[Cell]] = []
        for block in blocks {
            try check()
            let cell = Cell(text: block.text, bounds: block.bounds, kind: .text)
            if let last = rows.last?.first,
               min(last.bounds.maxY, cell.bounds.maxY) - max(last.bounds.minY, cell.bounds.minY) >= min(last.bounds.height, cell.bounds.height) * 0.5 {
                rows[rows.count - 1].append(cell)
            } else { rows.append([cell]) }
        }
        // Even a rectangular aligned grid can be prose columns. Ragged rows
        // remain ragged; do not pad, merge, guess headers or promote to a table.
        guard rows.contains(where: { $0.count > 1 }) else { return [] }
        return [TableCandidate(rows: rows, requiresReview: true)]
    }

    private static func content(_ text: String) -> [UInt32] {
        text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(\.value)
    }
    private static func annotationState(_ page: PDFPage) -> Fidelity {
        // Inspect presence only; do not materialize an unbounded native
        // annotation collection merely to issue an unsupported-property report.
        guard let dictionary = page.pageRef?.dictionary else { return .unassessed }
        var value: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(dictionary, "Annots", &value) ? .unsupported : .unassessed
    }
    private static func supported(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            $0.value == 9 || $0.value == 10 || $0.value == 13 ||
            ($0.value >= 32 && $0.value != 0xfffd && $0.value != 0xfffe && $0.value != 0xffff)
        }
    }
    private static func valid(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isEmpty && [rect.minX, rect.minY, rect.width, rect.height, rect.maxX, rect.maxY].allSatisfy(\.isFinite)
    }

    struct TextInput: Sendable, Equatable {
        let text: String
        let fontName: String
        let fontSize: CGFloat
    }
    struct LayoutLine: Sendable, Equatable {
        let location: Int
        let length: Int
        let baseline: CGPoint
        let width: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let leading: CGFloat
    }
    struct TextLayout: Sendable, Equatable {
        let size: CGSize
        let consumedUTF16: Int
        let lines: [LayoutLine]
        let actualFonts: [String]
        /// Opaque white, premultiplied-last RGBA, 1 pixel per point. This is a
        /// local layout preview, not a serialized document or export artifact.
        let rgba: Data
        let reports: [Report]
    }

    static func layout(_ input: TextInput, size: CGSize, limits: Limits = .init(),
                       checkCancellation: () throws -> Void = {}) throws -> TextLayout {
        try limits.validate()
        guard !input.text.isEmpty, input.text.utf16.count <= limits.characters else { throw Failure.resourceLimit }
        guard supported(input.text), !input.fontName.isEmpty, input.fontName.utf8.count <= 128,
              input.fontSize.isFinite, (1...144).contains(input.fontSize),
              size.width.isFinite, size.height.isFinite, (1...2048).contains(size.width), (1...2048).contains(size.height),
              size.width.rounded() == size.width, size.height.rounded() == size.height else { throw Failure.invalidLayout }
        let width = Int(size.width), height = Int(size.height)
        guard width * height <= limits.pixels else { throw Failure.resourceLimit }
        try checkCancellation()
        let font = CTFontCreateWithName(input.fontName as CFString, input.fontSize, nil)
        let attributed = NSAttributedString(string: input.text, attributes: [.font: font, .foregroundColor: NSColor.black])
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        let box = CGRect(origin: .zero, size: size)
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: attributed.length), CGPath(rect: box, transform: nil), nil)
        try checkCancellation()
        let consumed = CTFrameGetVisibleStringRange(frame)
        guard consumed.location == 0, consumed.length == attributed.length else { throw Failure.layoutOverflow }
        let nativeLines = CTFrameGetLines(frame) as! [CTLine]
        guard nativeLines.count <= limits.blocks else { throw Failure.resourceLimit }
        var origins = [CGPoint](repeating: .zero, count: nativeLines.count)
        if !origins.isEmpty { CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins) }
        var lines: [LayoutLine] = [], fonts = Set<String>(), glyphCount = 0
        var rgba = Data(count: width * height * 4)
        try rgba.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.resourceLimit }
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(box)
            context.textMatrix = .identity
            for (index, line) in nativeLines.enumerated() {
                try checkCancellation()
                let range = CTLineGetStringRange(line)
                var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
                let measured = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
                guard range.location >= 0, range.length >= 0, range.location <= attributed.length - range.length,
                      [measured, ascent, descent, leading].allSatisfy(\.isFinite),
                      measured - CGFloat(CTLineGetTrailingWhitespaceWidth(line)) <= size.width + 0.01 else { throw Failure.layoutOverflow }
                let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).offsetBy(dx: origins[index].x, dy: origins[index].y)
                guard ink.isEmpty || box.insetBy(dx: -0.1, dy: -0.1).contains(ink) else { throw Failure.layoutOverflow }
                for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                    try checkCancellation()
                    let attributes = CTRunGetAttributes(run) as NSDictionary
                    guard let runFont = attributes[kCTFontAttributeName] else { throw Failure.unsupportedText }
                    let nativeFont = runFont as! CTFont
                    let name = CTFontCopyPostScriptName(nativeFont) as String
                    // Path bounds cannot account for color/bitmap glyph painting.
                    guard name != "LastResort", name != ".LastResort",
                          !CTFontGetSymbolicTraits(nativeFont).contains(.traitColorGlyphs) else { throw Failure.unsupportedText }
                    fonts.insert(name)
                    let count = CTRunGetGlyphCount(run)
                    guard count >= 0, count <= limits.characters * 8 - glyphCount else { throw Failure.resourceLimit }
                    glyphCount += count
                    var glyphs = [CGGlyph](repeating: 0, count: count)
                    var indices = [CFIndex](repeating: 0, count: count)
                    if count > 0 {
                        CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                        CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
                    }
                    let sourceText = input.text as NSString
                    for offset in glyphs.indices {
                        let index = indices[offset]
                        guard index >= 0, index < sourceText.length else { throw Failure.unsupportedText }
                        let separator = UnicodeScalar(sourceText.character(at: index)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
                        if !separator {
                            guard glyphs[offset] != 0,
                                  let outline = CTFontCreatePathForGlyph(nativeFont, glyphs[offset], nil), !outline.isEmpty else {
                                throw Failure.unsupportedText
                            }
                        }
                    }
                }
                context.textPosition = origins[index]; CTLineDraw(line, context)
                lines.append(LayoutLine(location: range.location, length: range.length, baseline: origins[index],
                                        width: measured, ascent: ascent, descent: descent, leading: leading))
            }
        }
        try checkCancellation()
        let resolved = CTFontCopyPostScriptName(font) as String
        let substitution = resolved != input.fontName || fonts.contains(where: { $0 != resolved })
        return TextLayout(size: size, consumedUTF16: consumed.length, lines: lines, actualFonts: fonts.sorted(), rgba: rgba,
                          reports: [.init(property: .fonts, state: substitution ? .substituted : .observed,
                                          reason: "Requested name compared with resolved and shaped run fonts; no remote fonts loaded."),
                                    .init(property: .geometry, state: .observed, reason: "Core Text line metrics, glyph containment and local preview; no serialized fidelity claim.")])
    }
}
