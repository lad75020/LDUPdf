import CoreGraphics
import CoreText
import Foundation

nonisolated enum ExcelRender {
    private typealias Failure = ExcelAdapter.Failure
    private static let columnWidth: CGFloat = 92
    private static let rowHeight: CGFloat = 26
    private static let margin: CGFloat = 28
    private static let pageRows = 28

    static func pdf(_ grids: [ExcelSelectionGrid], styles: [ExcelStyle], check: () throws -> Void) throws -> Data {
        try check()
        let bytes = NSMutableData()
        let maxColumns = grids.map { $0.region.columns.count }.max() ?? 1
        var media = CGRect(x: 0, y: 0, width: max(360, CGFloat(maxColumns) * columnWidth + 2 * margin), height: 792)
        guard let consumer = CGDataConsumer(data: bytes),
              let context = CGContext(consumer: consumer, mediaBox: &media, nil) else { throw Failure.resourceLimit }
        var closed = false
        defer { if !closed { context.closePDF() } }
        var pageCount = 0
        for grid in grids {
            var first = grid.region.rows.lowerBound
            while first <= grid.region.rows.upperBound {
                try check()
                guard pageCount < 100 else { throw Failure.resourceLimit }
                let last = try pageEnd(grid, first: first, check: check)
                context.beginPDFPage(nil)
                do {
                    try draw(grid, rows: first...last, top: media.height - margin, styles: styles,
                             context: context, check: check)
                } catch {
                    context.endPDFPage()
                    throw error
                }
                context.endPDFPage()
                pageCount += 1
                guard bytes.length <= 16 * 1024 * 1024 else { throw Failure.resourceLimit }
                first = last + 1
            }
        }
        context.closePDF()
        closed = true
        guard pageCount > 0, (1...16 * 1024 * 1024).contains(bytes.length) else { throw Failure.resourceLimit }
        try check()
        return bytes as Data
    }

    private static func pageEnd(_ grid: ExcelSelectionGrid, first: Int, check: () throws -> Void) throws -> Int {
        let candidate = min(grid.region.rows.upperBound, first + pageRows - 1)
        for last in stride(from: candidate, through: first, by: -1) {
            try check()
            let splitsMerge = grid.region.columns.contains { column in
                let address = ExcelAddress(row: last, column: column)
                return (grid.coverage[address]?.rows.upperBound ?? last) > last
            }
            if !splitsMerge { return last }
        }
        throw Failure.layoutOverflow
    }

    private static func draw(_ grid: ExcelSelectionGrid, rows: ClosedRange<Int>, top: CGFloat,
                             styles: [ExcelStyle], context: CGContext, check: () throws -> Void) throws {
        context.setStrokeColor(CGColor(gray: 0.65, alpha: 1))
        context.setLineWidth(0.5)
        context.textMatrix = .identity
        for row in rows {
            try check()
            for column in grid.region.columns {
                try check()
                let address = ExcelAddress(row: row, column: column)
                let merge = grid.coverage[address]
                if let merge, merge.anchor != address { continue }
                let width = CGFloat(merge?.columns.count ?? 1) * columnWidth
                let height = CGFloat(merge?.rows.count ?? 1) * rowHeight
                let box = CGRect(x: margin + CGFloat(column - grid.region.columns.lowerBound) * columnWidth,
                                 y: top - CGFloat(row - rows.lowerBound) * rowHeight - height,
                                 width: width, height: height)
                let cell = grid.cells[address]
                let style = cell.map { styles[$0.style] }
                if let fill = style?.fill { context.setFillColor(fill); context.fill(box) }
                context.stroke(box)
                if let value = cell?.value, let style {
                    try drawValue(value, style: style, in: box, context: context, check: check)
                }
            }
        }
    }

    private static func drawValue(_ value: ExcelScalar, style: ExcelStyle, in box: CGRect,
                                  context: CGContext, check: () throws -> Void) throws {
        let text: String
        let alignment: ExcelStyle.Alignment
        switch value {
        case .text(let string): (text, alignment) = (string, .left)
        case .number(let number): (text, alignment) = (number, .right)
        case .boolean(let flag): (text, alignment) = (flag ? "TRUE" : "FALSE", .center)
        }
        guard !text.isEmpty else { return }
        let font = CTFontCreateWithName(style.font as CFString, style.size, nil)
        guard CTFontCopyPostScriptName(font) as String == style.font else { throw Failure.unsupportedStyle }
        let string = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): style.ink
        ])
        let line = CTLineCreateWithAttributedString(string)
        let range = CTLineGetStringRange(line)
        guard range.location == 0, range.length == string.length else { throw Failure.unsupportedCell }
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            try check()
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let value = attributes[kCTFontAttributeName] else { throw Failure.unsupportedCell }
            let resolved = value as! CTFont
            guard CTFontCopyPostScriptName(resolved) as String == style.font else { throw Failure.unsupportedCell }
            let count = CTRunGetGlyphCount(run)
            guard count > 0, count <= 512 else { throw Failure.unsupportedCell }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            guard !glyphs.contains(0) else { throw Failure.unsupportedCell }
        }
        let inside = box.insetBy(dx: 5, dy: 2)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
        guard width.isFinite, width <= inside.width, ascent + descent <= inside.height else {
            throw Failure.layoutOverflow
        }
        let x: CGFloat
        switch style.alignment == .general ? alignment : style.alignment {
        case .left, .general: x = inside.minX
        case .center: x = inside.midX - width / 2
        case .right: x = inside.maxX - width
        }
        let y = inside.midY - (ascent - descent) / 2
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).offsetBy(dx: x, dy: y)
        guard ink.isEmpty || box.insetBy(dx: 0.5, dy: 0.5).contains(ink) else { throw Failure.layoutOverflow }
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, context)
    }
}
