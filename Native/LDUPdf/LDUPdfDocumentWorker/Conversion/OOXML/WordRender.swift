import CoreGraphics
import CoreText
import Foundation
import ImageIO
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

/// Native values remain on the caller's synchronous worker lane, including preflight.
nonisolated enum WordRender {
    enum Paint { case text(NSAttributedString, CGRect), image(CGImage, CGRect) }
    struct Page { let size: CGSize; var paints: [Paint] = [] }

    static func plan(_ document: WordDocument, check: () throws -> Void) throws -> [Page] {
        typealias F = WordAdapter.Failure
        var pages = [Page(size: document.size)], y = document.top, pixels = 0, paintCount = 0
        let width = document.size.width - document.left - document.right
        let height = document.size.height - document.top - document.bottom
        func newPage() throws {
            try check(); guard pages.count < 64 else { throw F.resourceLimit }
            pages.append(Page(size: document.size)); y = document.top
        }
        func reserve(_ needed: CGFloat) throws {
            guard needed.isFinite, needed > 0, needed <= height else { throw F.overflow }
            if y + needed > document.size.height - document.bottom { try newPage() }
        }
        func add(_ paint: Paint) throws {
            paintCount += 1; guard paintCount <= 2048 else { throw F.resourceLimit }
            pages[pages.count - 1].paints.append(paint)
        }
        func box(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
            CGRect(x: x, y: document.size.height - y - height, width: width, height: height)
        }
        for block in document.blocks {
            try check()
            switch block {
            case .paragraph(let runs, let pageBreak):
                if pageBreak { try newPage() }
                let text = try attributed(runs, check: check)
                let needed = try textHeight(text, width: width) + 6
                try reserve(needed)
                let rect = box(x: document.left, y: y, width: width, height: needed - 6)
                try validate(text, rect: CGRect(origin: .zero, size: rect.size), check: check)
                try add(.text(text, rect)); y += needed
            case .table(let widths, let rows):
                for row in rows {
                    try check()
                    let texts = try row.map { try attributed($0, check: check) }
                    let heights = try zip(texts, widths).map { try textHeight($0.0, width: $0.1 - 8) + 8 }
                    let needed = max(20, heights.max() ?? 20)
                    try reserve(needed)
                    var x = document.left
                    for (text, cellWidth) in zip(texts, widths) {
                        let rect = box(x: x + 4, y: y + 4, width: cellWidth - 8, height: needed - 8)
                        try validate(text, rect: CGRect(origin: .zero, size: rect.size), check: check)
                        try add(.text(text, rect)); x += cellWidth
                    }
                    y += needed
                }
            case .image(let bytes, let size):
                guard size.width <= width else { throw F.overflow }
                try reserve(size.height + 6)
                try check()
                guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                      CGImageSourceGetCount(source) == 1,
                      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                      let imageWidth = properties[kCGImagePropertyPixelWidth as String] as? Int,
                      let imageHeight = properties[kCGImagePropertyPixelHeight as String] as? Int,
                      imageWidth > 0, imageHeight > 0, imageWidth <= 4096, imageHeight <= 4096,
                      (properties[kCGImagePropertyOrientation as String] as? Int ?? 1) == 1 else { throw F.unsupportedLayout }
                let count = imageWidth * imageHeight
                guard count <= 4_194_304, count <= 16_000_000 - pixels else { throw F.resourceLimit }
                pixels += count
                guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { throw F.unsupportedLayout }
                try check()
                try add(.image(image, box(x: document.left, y: y, width: size.width, height: size.height)))
                y += size.height + 6
            }
        }
        try check()
        return pages
    }

    private static func attributed(_ runs: [WordDocument.Run], check: () throws -> Void) throws -> NSAttributedString {
        let text = NSMutableAttributedString(string: "")
        for run in runs {
            try check()
            let font = CTFontCreateWithName(run.postScript as CFString, run.size, nil)
            guard CTFontCopyPostScriptName(font) as String == run.postScript else { throw WordAdapter.Failure.unsupportedFont }
            text.append(NSAttributedString(string: run.text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)
            ]))
        }
        return text
    }
    private static func textHeight(_ text: NSAttributedString, width: CGFloat) throws -> CGFloat {
        guard width > 0 else { throw WordAdapter.Failure.overflow }
        if text.length == 0 { return 14 }
        let setter = CTFramesetterCreateWithAttributedString(text)
        var fit = CFRange()
        let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: text.length), nil,
                                                               CGSize(width: width, height: 2048), &fit)
        guard fit.length == text.length, size.height.isFinite else { throw WordAdapter.Failure.overflow }
        return max(14, ceil(size.height) + 2)
    }
    /// Requires full source range, supported shaped fonts/glyphs, LTR order and
    /// all measured/painted ink within the requested box. No clipping as success.
    private static func validate(_ text: NSAttributedString, rect: CGRect, check: () throws -> Void) throws {
        if text.length == 0 { return }
        let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: text.length), CGPath(rect: rect, transform: nil), nil)
        let visible = CTFrameGetVisibleStringRange(frame)
        guard visible.location == 0, visible.length == text.length else { throw WordAdapter.Failure.overflow }
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        if !lines.isEmpty { CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins) }
        var glyphCount = 0
        for (index, line) in lines.enumerated() {
            try check()
            let ink = CTLineGetImageBounds(line, nil).offsetBy(dx: origins[index].x, dy: origins[index].y)
            if !ink.isNull && !ink.isEmpty {
                guard rect.contains(ink) else { throw WordAdapter.Failure.overflow }
            }
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                try check()
                let range = CTRunGetStringRange(run)
                guard range.location >= 0, range.length >= 0, range.location + range.length <= text.length,
                      !CTRunGetStatus(run).contains(.rightToLeft) else { throw WordAdapter.Failure.unsupportedLayout }
                if range.length == 0 {
                    guard CTRunGetGlyphCount(run) == 0 else { throw WordAdapter.Failure.unsupportedLayout }
                    continue
                }
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard let rawFont = attributes[kCTFontAttributeName] else { throw WordAdapter.Failure.unsupportedFont }
                let font = rawFont as! CTFont
                guard !CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) else { throw WordAdapter.Failure.unsupportedFont }
                // Match the shaped font to the exact requested attribute for every
                // source subrange; fallback cannot masquerade as supported text.
                let expected = text.attribute(NSAttributedString.Key(kCTFontAttributeName as String), at: range.location, effectiveRange: nil) as! CTFont
                guard CTFontCopyPostScriptName(font) as String == CTFontCopyPostScriptName(expected) as String else { throw WordAdapter.Failure.unsupportedFont }
                let count = CTRunGetGlyphCount(run)
                guard count >= 0, count <= 160_000 - glyphCount else { throw WordAdapter.Failure.resourceLimit }
                glyphCount += count
                var glyphs = [CGGlyph](repeating: 0, count: count), indices = [CFIndex](repeating: 0, count: count)
                if count > 0 {
                    CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                    CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
                }
                for offset in glyphs.indices {
                    try check()
                    let index = indices[offset]
                    guard index >= 0, index < text.length else { throw WordAdapter.Failure.unsupportedLayout }
                    let value = (text.string as NSString).character(at: index)
                    let separator = UnicodeScalar(value).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
                    if !separator {
                        guard glyphs[offset] != 0, let path = CTFontCreatePathForGlyph(font, glyphs[offset], nil), !path.isEmpty else { throw WordAdapter.Failure.unsupportedFont }
                    }
                }
            }
        }
    }

    static func pdf(_ pages: [Page], check: () throws -> Void) throws -> Data {
        try check()
        guard let first = pages.first else { throw WordAdapter.Failure.unsupportedLayout }
        let bytes = NSMutableData()
        var media = CGRect(origin: .zero, size: first.size)
        guard let consumer = CGDataConsumer(data: bytes), let context = CGContext(consumer: consumer, mediaBox: &media, nil) else { throw WordAdapter.Failure.resourceLimit }
        var closed = false, pageOpen = false
        defer {
            if pageOpen { context.endPDFPage() }
            if !closed { context.closePDF() }
        }
        for page in pages {
            try check()
            context.beginPDFPage(nil); pageOpen = true
            for paint in page.paints {
                try check()
                context.saveGState()
                switch paint {
                case .text(let text, let rect):
                    context.textMatrix = .identity
                    let frame = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(text), CFRange(location: 0, length: text.length), CGPath(rect: rect, transform: nil), nil)
                    CTFrameDraw(frame, context)
                case .image(let image, let rect): context.draw(image, in: rect)
                }
                context.restoreGState()
            }
            context.endPDFPage(); pageOpen = false
            guard bytes.length <= 16 * 1024 * 1024 else { throw WordAdapter.Failure.resourceLimit }
        }
        context.closePDF(); closed = true
        guard bytes.length > 0, bytes.length <= 16 * 1024 * 1024 else { throw WordAdapter.Failure.resourceLimit }
        try check()
        return bytes as Data
    }
}
