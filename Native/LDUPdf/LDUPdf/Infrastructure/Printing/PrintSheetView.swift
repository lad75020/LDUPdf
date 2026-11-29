import AppKit
import CoreGraphics
import Foundation

@MainActor struct PrintLayout {
    static let maximumPages = 1_000
    static let maximumRasterBytes = 128 * 1024 * 1024
    static let margin: CGFloat = 36
    private static let gutter: CGFloat = 8

    let paper: NSSize
    let columns: Int
    let rows: Int
    let paperLabel: String
    var pagesPerSheet: Int { columns * rows }
    var content: NSRect { NSRect(origin: .zero, size: paper).insetBy(dx: Self.margin, dy: Self.margin) }
    private var cell: NSSize {
        NSSize(width: (content.width - CGFloat(columns - 1) * Self.gutter) / CGFloat(columns),
               height: (content.height - CGFloat(rows - 1) * Self.gutter) / CGFloat(rows))
    }

    init(settings: PrintSettings) {
        let portrait: NSSize
        let mm: CGFloat = 72 / 25.4
        switch settings.paper {
        case .a4: portrait = NSSize(width: 210 * mm, height: 297 * mm); paperLabel = "A4"
        case .a3: portrait = NSSize(width: 297 * mm, height: 420 * mm); paperLabel = "A3"
        case .letter: portrait = NSSize(width: 612, height: 792); paperLabel = "US Letter"
        case .legal: portrait = NSSize(width: 612, height: 1008); paperLabel = "US Legal"
        }
        let landscape = settings.orientation == .landscape
        paper = landscape ? NSSize(width: portrait.height, height: portrait.width) : portrait
        switch settings.pagesPerSheet {
        case .one: (columns, rows) = (1, 1)
        case .two: (columns, rows) = landscape ? (2, 1) : (1, 2)
        case .four: (columns, rows) = (2, 2)
        case .six: (columns, rows) = landscape ? (3, 2) : (2, 3)
        case .nine: (columns, rows) = (3, 3)
        case .sixteen: (columns, rows) = (4, 4)
        }
    }

    func fittedSize(for geometry: PageGeometry) throws -> NSSize {
        let crop = geometry.cropBox
        let turned = geometry.rotationDegrees % 180 != 0
        let width = CGFloat(turned ? crop.height : crop.width)
        let height = CGFloat(turned ? crop.width : crop.height)
        let largest = max(width, height)
        let w = width / largest
        let h = height / largest
        // Leave sub-point headroom for the floating-point centering of edge slots.
        let scale = min((cell.width - 0.001) / w, (cell.height - 0.001) / h)
        let fitted = NSSize(width: w * scale, height: h * scale)
        guard fitted.width.isFinite, fitted.height.isFinite, fitted.width > 0, fitted.height > 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        return fitted
    }

    func viewport(pageID: PageID, size: NSSize, pixelLimit: Int) throws -> ReaderRenderRequest {
        let resolution = min(2, sqrt(CGFloat(pixelLimit) / (size.width * size.height)))
        let width = max(1, min(pixelLimit, Int(size.width * resolution)))
        let height = max(1, min(pixelLimit / width, Int(size.height * resolution)))
        let result = ReaderRenderRequest(pageID: pageID, pixelWidth: width, pixelHeight: height)
        try result.validate()
        return result
    }

    func rect(for size: NSSize, slot: Int) -> NSRect {
        let column = slot % columns
        let row = slot / columns
        return NSRect(x: content.minX + CGFloat(column) * (cell.width + Self.gutter) + (cell.width - size.width) / 2,
                      y: content.maxY - CGFloat(row) * (cell.height + Self.gutter) - (cell.height + size.height) / 2,
                      width: size.width, height: size.height)
    }
}

/// The preview and spool operation draw the same imposed sheets. Copies are a
/// system setting, so the view paginates one complete ordered set.
@MainActor final class PrintSheetView: NSView {
    struct Page {
        let source: OperationSourceBinding
        let pageID: PageID
        let ordinal: Int
        let size: NSSize
        let image: CGImage
    }

    let request: PrintRequest
    let layout: PrintLayout
    let snapshots: [ReaderPresentationSnapshot]
    let pages: [Page]
    let sheetCount: Int
    private static let gap: CGFloat = 12

    init(request: PrintRequest, layout: PrintLayout, snapshots: [ReaderPresentationSnapshot], pages: [Page]) {
        self.request = request
        self.layout = layout
        self.snapshots = snapshots
        self.pages = pages
        sheetCount = (pages.count + layout.pagesPerSheet - 1) / layout.pagesPerSheet
        super.init(frame: NSRect(x: 0, y: 0, width: layout.paper.width,
            height: CGFloat(sheetCount) * (layout.paper.height + Self.gap) - Self.gap))
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Print preview, \(sheetCount) sheets")
    }

    required init?(coder: NSCoder) { nil }

    func sheetRect(_ sheet: Int) -> NSRect {
        NSRect(x: 0, y: bounds.height - CGFloat(sheet) * (layout.paper.height + Self.gap) + Self.gap,
               width: layout.paper.width, height: layout.paper.height)
    }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: sheetCount)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        guard (1...sheetCount).contains(page) else { return .zero }
        return layout.content.offsetBy(dx: 0, dy: sheetRect(page).minY)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for sheet in 1...sheetCount {
            let frame = sheetRect(sheet)
            guard frame.intersects(dirtyRect) else { continue }
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(frame)
            let start = (sheet - 1) * layout.pagesPerSheet
            let end = min(start + layout.pagesPerSheet, pages.count)
            for index in start..<end {
                let page = pages[index]
                let rect = layout.rect(for: page.size, slot: index - start).offsetBy(dx: 0, dy: frame.minY)
                context.draw(page.image, in: rect)
            }
        }
    }

}
