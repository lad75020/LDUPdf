import CoreGraphics
import CoreText
import Foundation
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

nonisolated final class StaticHTMLPDFComposer {
    typealias Grammar = StaticHTMLGrammar
    typealias Failure = StaticHTMLAdapter.Failure

    private struct TextStyle: Equatable {
        var bold = false
        var italic = false
    }

    /// Coalesces text across inline element boundaries before shaping.
    private struct InlineText {
        var lines = [[(String, TextStyle)]]([[]])
        var pendingSpace: TextStyle?

        mutating func append(_ text: String, style: TextStyle) {
            var word = String.UnicodeScalarView()
            for scalar in text.unicodeScalars {
                if scalar.value == 32 || scalar.value == 9 || scalar.value == 10 || scalar.value == 13 {
                    appendWord(&word, style: style)
                    if pendingSpace == nil, lines.last?.isEmpty == false { pendingSpace = style }
                } else {
                    word.append(scalar)
                }
            }
            appendWord(&word, style: style)
        }

        private mutating func appendWord(_ word: inout String.UnicodeScalarView, style: TextStyle) {
            guard !word.isEmpty else { return }
            if let pendingSpace {
                appendRun(" ", style: pendingSpace)
                self.pendingSpace = nil
            }
            appendRun(String(word), style: style)
            word.removeAll(keepingCapacity: true)
        }

        private mutating func appendRun(_ text: String, style: TextStyle) {
            let line = lines.count - 1
            if let previous = lines[line].indices.last, lines[line][previous].1 == style {
                lines[line][previous].0.append(text)
            } else {
                lines[line].append((text, style))
            }
        }

        mutating func lineBreak() {
            pendingSpace = nil
            lines.append([])
        }
    }

    private static let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
    private static let margin: CGFloat = 36
    private static let width: CGFloat = 540
    private static let height: CGFloat = 720
    private static let outputLimit = 32 * 1024 * 1024

    private let images: [String: Data]
    private let check: () throws -> Void
    private let sink = OutputSink()
    private let context: CGContext
    private var pageCount = 0
    private var cursor: CGFloat = 0
    private var occurrences = 0
    private var chargedBytes = 0
    private var pixels = 0
    private var lineCount = 0
    private var substitutedFont = false

    init(images: [String: Data], check: @escaping () throws -> Void) throws {
        self.images = images
        self.check = check
        let consumer = try sink.consumer()
        var paper = Self.paper
        guard let context = CGContext(consumer: consumer, mediaBox: &paper, nil) else {
            throw Failure.outputFailed
        }
        self.context = context
    }

    func render(_ body: [Grammar.Node]) throws -> StaticHTMLAdapter.PDFOutput {
        try flow(body, alignment: .left)
        guard pageCount > 0 else { throw Failure.emptyDocument }
        context.endPDFPage()
        context.closePDF()
        try check()
        guard !sink.exceeded else { throw Failure.resourceLimit }
        guard let provider = CGDataProvider(data: sink.bytes as CFData),
              let document = CGPDFDocument(provider), document.numberOfPages == pageCount else {
            throw Failure.outputFailed
        }
        return .init(pdf: sink.bytes, reports: [
            .init(property: .text, state: .requiresReview, reason: "Selectable text follows paint order. Untagged PDF readers may infer a different reading order for differently aligned blocks."),
            .init(property: .geometry, state: .requiresReview, reason: "Blocks reflow onto Letter pages with fixed margins and may split across pages."),
            .init(property: .styles, state: .requiresReview, reason: "Fixed native typography, heading spacing, alignment, bold and italic map to PDF layout."),
            .init(property: .fonts, state: substitutedFont ? .substituted : .observed,
                  reason: "Core Text uses local fonts and verifies drawable outlines."),
            .init(property: .graphics, state: .requiresReview, reason: "Admitted still images keep their aspect ratio and shrink to fit the printable area."),
            .init(property: .metadata, state: .unsupported, reason: "HTML tags and image alternative labels are not PDF structure metadata.")
        ])
    }

    private func flow(_ nodes: [Grammar.Node], alignment: Grammar.Alignment) throws {
        var pending = InlineText()
        for node in nodes {
            try check()
            if case let .element(tag, children) = node {
                let blockAlignment = try tag.alignment() ?? alignment
                switch tag.name {
                case "div", "p", "h1", "h2", "h3", "img":
                    try paragraph(pending, size: 12, alignment: alignment)
                    pending = InlineText()
                    switch tag.name {
                    case "div": try flow(children, alignment: blockAlignment)
                    case "img":
                        guard let key = tag.attributes["src"] else { throw Failure.unsupportedAsset }
                        try image(key, alignment: alignment)
                    default:
                        let size: CGFloat = ["h1": 24, "h2": 20, "h3": 16][tag.name] ?? 12
                        var text = InlineText()
                        let style = TextStyle(bold: tag.name != "p")
                        for child in children { inline(child, style: style, text: &text) }
                        try paragraph(text, size: size, alignment: blockAlignment)
                    }
                    continue
                default: break
                }
            }
            inline(node, style: TextStyle(), text: &pending)
        }
        try paragraph(pending, size: 12, alignment: alignment)
    }

    private func inline(_ node: Grammar.Node, style: TextStyle, text: inout InlineText) {
        switch node {
        case .text(let value): text.append(value, style: style)
        case .element(let tag, let children):
            if tag.name == "br" { text.lineBreak(); return }
            var nested = style
            if tag.name == "strong" || tag.name == "b" { nested.bold = true }
            if tag.name == "em" || tag.name == "i" { nested.italic = true }
            for child in children { inline(child, style: nested, text: &text) }
        }
    }

    private func paragraph(_ paragraph: InlineText, size: CGFloat, alignment: Grammar.Alignment) throws {
        guard paragraph.lines.count > 1 || paragraph.lines.first?.isEmpty == false else { return }
        let black = CGColor(gray: 0, alpha: 1)
        for runs in paragraph.lines {
            try check()
            if runs.isEmpty {
                let advance = ceil(size * 1.2)
                try reserve(advance)
                cursor -= advance
                continue
            }
            let attributed = NSMutableAttributedString(string: "")
            var requestedFonts = Set<String>()
            for (text, style) in runs {
                let name: String
                switch (style.bold, style.italic) {
                case (true, true): name = "Helvetica-BoldOblique"
                case (true, false): name = "Helvetica-Bold"
                case (false, true): name = "Helvetica-Oblique"
                case (false, false): name = "Helvetica"
                }
                requestedFonts.insert(name)
                let font = CTFontCreateWithName(name as CFString, size, nil)
                substitutedFont = substitutedFont || (CTFontCopyPostScriptName(font) as String) != name
                attributed.append(NSAttributedString(string: text, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): black
                ]))
            }
            try drawLines(attributed, requestedFonts: requestedFonts, alignment: alignment)
        }
        cursor -= 8
    }

    private func drawLines(_ text: NSAttributedString, requestedFonts: Set<String>,
                           alignment: Grammar.Alignment) throws {
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        let string = text.string as NSString
        var offset = 0
        while offset < text.length {
            try check()
            guard lineCount < 4096 else { throw Failure.resourceLimit }
            let length = CTTypesetterSuggestLineBreak(typesetter, offset, Double(Self.width))
            guard length > 0, length <= text.length - offset else { throw Failure.layoutOverflow }
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: length))
            try validateGlyphs(line, text: string, requestedFonts: requestedFonts)
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let advanceWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading)) -
                CGFloat(CTLineGetTrailingWhitespaceWidth(line))
            let advanceHeight = ceil(ascent + descent + max(leading, 2))
            guard [advanceWidth, ascent, descent, leading].allSatisfy(\.isFinite),
                  advanceWidth >= 0, advanceWidth <= Self.width + 0.01 else { throw Failure.layoutOverflow }
            try reserve(advanceHeight)
            let x = leftEdge(for: advanceWidth, alignment: alignment)
            let baseline = cursor - ascent
            let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).offsetBy(dx: x, dy: baseline)
            let lineBox = CGRect(x: 0, y: cursor - advanceHeight, width: Self.paper.width, height: advanceHeight)
            guard ink.isEmpty || lineBox.insetBy(dx: 0, dy: -0.1).contains(ink) else { throw Failure.layoutOverflow }
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(line, context)
            cursor -= advanceHeight
            offset += length
            lineCount += 1
        }
    }

    private func validateGlyphs(_ line: CTLine, text: NSString, requestedFonts: Set<String>) throws {
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            try check()
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let value = attributes[kCTFontAttributeName] else { throw Failure.unsupportedText }
            let font = value as! CTFont
            let name = CTFontCopyPostScriptName(font) as String
            guard name != "LastResort", name != ".LastResort",
                  !CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) else { throw Failure.unsupportedText }
            substitutedFont = substitutedFont || !requestedFonts.contains(name)
            let count = CTRunGetGlyphCount(run)
            guard (1...4096).contains(count) else { throw Failure.resourceLimit }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            for (glyph, index) in zip(glyphs, indices) {
                guard (0..<text.length).contains(index) else { throw Failure.unsupportedText }
                let whitespace = UnicodeScalar(text.character(at: index)).map(CharacterSet.whitespaces.contains) ?? false
                if !whitespace {
                    guard glyph != 0, let outline = CTFontCreatePathForGlyph(font, glyph, nil),
                          !outline.isEmpty else { throw Failure.unsupportedText }
                }
            }
        }
    }

    private func leftEdge(for width: CGFloat, alignment: Grammar.Alignment) -> CGFloat {
        let remainder = max(0, Self.width - width)
        switch alignment {
        case .left: return Self.margin
        case .center: return Self.margin + remainder / 2
        case .right: return Self.margin + remainder
        }
    }

    private func image(_ key: String, alignment: Grammar.Alignment) throws {
        guard let kind = Grammar.assetFormat(key), let bytes = images[key] else { throw Failure.unsupportedAsset }
        guard occurrences < 128, bytes.count <= 16 * 1024 * 1024 - chargedBytes else { throw Failure.resourceLimit }
        occurrences += 1
        chargedBytes += bytes.count
        try autoreleasepool {
            let source = try RasterImageSource(bytes, format: kind == .png ? .png : .jpeg, check: check)
            let frame = source.frames[0]
            guard frame.orientation == 1 else { throw Failure.unsupportedAsset }
            try RasterAdapter.chargePixels(frame.width, frame.height, total: &pixels)
            let width = CGFloat(frame.width), height = CGFloat(frame.height)
            let scale = min(0.75, min(Self.width / width, Self.height / height))
            let rectWidth = width * scale, rectHeight = height * scale
            try reserve(rectHeight)
            let decoded = try source.decode(0)
            try check()
            context.draw(decoded, in: CGRect(x: leftEdge(for: rectWidth, alignment: alignment),
                                             y: cursor - rectHeight, width: rectWidth, height: rectHeight))
            cursor -= rectHeight + 8
        }
    }

    private func reserve(_ needed: CGFloat) throws {
        guard needed.isFinite, needed > 0, needed <= Self.height else { throw Failure.layoutOverflow }
        if pageCount == 0 || cursor - needed < Self.margin - 0.0001 {
            guard pageCount < 100 else { throw Failure.resourceLimit }
            if pageCount > 0 { context.endPDFPage() }
            guard !sink.exceeded else { throw Failure.resourceLimit }
            context.beginPDFPage(nil)
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(Self.paper)
            cursor = Self.paper.maxY - Self.margin
            pageCount += 1
        }
    }

    private nonisolated final class OutputSink {
        private(set) var bytes = Data()
        private(set) var exceeded = false

        func consumer() throws -> CGDataConsumer {
            var callbacks = CGDataConsumerCallbacks(putBytes: { info, pointer, count in
                guard let info else { return 0 }
                let sink = Unmanaged<OutputSink>.fromOpaque(info).takeUnretainedValue()
                guard !sink.exceeded, count <= StaticHTMLPDFComposer.outputLimit - sink.bytes.count else {
                    sink.exceeded = true
                    return 0
                }
                sink.bytes.append(pointer.assumingMemoryBound(to: UInt8.self), count: count)
                return count
            }, releaseConsumer: { info in
                if let info { Unmanaged<OutputSink>.fromOpaque(info).release() }
            })
            let info = Unmanaged.passRetained(self)
            guard let consumer = CGDataConsumer(info: info.toOpaque(), cbks: &callbacks) else {
                info.release()
                throw Failure.outputFailed
            }
            return consumer
        }
    }
}
