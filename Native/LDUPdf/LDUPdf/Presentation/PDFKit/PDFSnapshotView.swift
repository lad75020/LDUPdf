import AppKit
import CoreGraphics
import SwiftUI

@MainActor struct PDFSnapshotView: NSViewRepresentable {
    let snapshot: ReaderPresentationSnapshot
    let viewState: ReaderViewState
    let selectedPageID: PageID?
    let selectedMatch: SelectionToken?
    let renderPage: @MainActor (ReaderRenderRequest) async throws -> ReaderRenderPage
    var onPage: (PageID) -> Void
    var onMeasurement: (ReaderPresentationMeasurement) -> Void
    var onError: (any Error) -> Void
    var editorSelection: SelectionToken? = nil
    var onEditorHit: ((PageID, PDFPoint) -> Void)? = nil
    var redactionMarks: [RedactionMark] = []
    var onRedactionMark: ((PageID, PDFRect) -> Void)? = nil

    func makeNSView(context: Context) -> ReaderTileScrollView { ReaderTileScrollView(frame: .zero) }
    func updateNSView(_ view: ReaderTileScrollView, context: Context) {
        view.renderPage = renderPage
        let markCallback: ((PageID, PDFRect) -> Void)? = onRedactionMark.map { callback in
            { page, bounds in Task { @MainActor in callback(page, bounds) } }
        }
        view.onEditorHit = onEditorHit.map { callback in { page, point in Task { @MainActor in callback(page, point) } } }
        // SwiftUI state publication happens beyond its update/draw stack. Only
        // immutable callback values cross this boundary; never a CG/PDF owner.
        view.onPage = { value in Task { @MainActor in onPage(value) } }
        view.onMeasurement = { value in Task { @MainActor in onMeasurement(value) } }
        view.onError = { error in Task { @MainActor in onError(error) } }
        do {
            if view.snapshot?.sessionID != snapshot.sessionID || view.snapshot?.revisionID != snapshot.revisionID
                || view.snapshot?.contentHash != snapshot.contentHash { try view.install(snapshot) }
            try view.apply(viewState)
            if view.requestedPageID != selectedPageID, let selectedPageID { try view.show(pageID: selectedPageID) }
            if view.requestedMatch != selectedMatch { try view.highlight(selectedMatch) }
            try view.selectEditorElement(editorSelection)
            view.showRedactionMarks(redactionMarks, onMark: markCallback)
            view.requestVisibleTiles()
        } catch { Task { @MainActor in onError(error) } }
    }
    static func dismantleNSView(_ view: ReaderTileScrollView, coordinator: ()) { view.dismantle() }
}

/// Public value transform. PDF coordinates have a lower-left origin before
/// clockwise /Rotate; the native scroll canvas has a top-left origin. Crop/media
/// intersection is the visible PDF box, independent of the CG producer transform.
nonisolated enum ReaderPageTransform {
    static func visibleBox(_ geometry: PageGeometry) -> CGRect {
        func rect(_ b: PDFRect) -> CGRect { CGRect(x: b.x, y: b.y, width: b.width, height: b.height) }
        return rect(geometry.cropBox).intersection(rect(geometry.mediaBox))
    }
    static func pdfPoint(_ point: CGPoint, geometry: PageGeometry, in target: CGRect) throws -> PDFPoint {
        let geometry = try geometry.validated(), box = visibleBox(geometry)
        guard !target.isEmpty, target.width.isFinite, target.height.isFinite,
              point.x.isFinite, point.y.isFinite, target.contains(point), !box.isEmpty, !box.isNull else {
            throw OperationError(code: .unsupportedContent)
        }
        let x = Double((point.x - target.minX) / target.width), y = Double((point.y - target.minY) / target.height)
        let u: Double, v: Double
        switch geometry.rotationDegrees {
        case 0: (u, v) = (x, 1 - y)
        case 90: (u, v) = (y, x)
        case 180: (u, v) = (1 - x, y)
        case 270: (u, v) = (1 - y, 1 - x)
        default: throw OperationError(code: .unsupportedContent)
        }
        return PDFPoint(x: box.minX + u * box.width, y: box.minY + v * box.height)
    }
    static func point(_ point: PDFPoint, geometry: PageGeometry, in target: CGRect) throws -> CGPoint {
        let geometry = try geometry.validated(), box = visibleBox(geometry)
        guard !box.isEmpty, !box.isNull, point.x.isFinite, point.y.isFinite,
              point.x >= box.minX, point.x <= box.maxX, point.y >= box.minY, point.y <= box.maxY,
              !target.isEmpty, target.minX.isFinite, target.minY.isFinite, target.maxX.isFinite, target.maxY.isFinite,
              target.width.isFinite, target.height.isFinite else {
            throw OperationError(code: .unsupportedContent)
        }
        let u = (point.x - box.minX) / box.width, v = (point.y - box.minY) / box.height
        let x: Double, y: Double
        switch geometry.rotationDegrees {
        case 0: (x, y) = (u, 1 - v)
        case 90: (x, y) = (v, u)
        case 180: (x, y) = (1 - u, v)
        case 270: (x, y) = (1 - v, 1 - u)
        default: throw OperationError(code: .unsupportedContent)
        }
        return CGPoint(x: target.minX + CGFloat(x) * target.width, y: target.minY + CGFloat(y) * target.height)
    }
}

/// Display lifetime only: all visible pages share 16 MB of raw RGBA, no prefetch; one
/// render await at a time. The service scheduler serializes across all windows.
@MainActor final class ReaderTileScrollView: NSScrollView {
    private(set) var snapshot: ReaderPresentationSnapshot?
    private(set) var requestedPageID: PageID?
    private(set) var requestedMatch: SelectionToken?
    private(set) var observedPageChanges = 0
    private(set) var scaleFactor: CGFloat = 1
    var renderPage: (@MainActor (ReaderRenderRequest) async throws -> ReaderRenderPage)?
    var onPage: ((PageID) -> Void)?
    var onMeasurement: ((ReaderPresentationMeasurement) -> Void)?
    var onError: ((any Error) -> Void)?
    var onEditorHit: ((PageID, PDFPoint) -> Void)?
    private let canvas = ReaderTileCanvas(frame: .zero)

    func showRedactionMarks(_ marks: [RedactionMark], onMark: ((PageID, PDFRect) -> Void)?) {
        canvas.setRedactionCapture(onMark)
        guard canvas.redactionMarks != marks else { return }
        canvas.redactionMarks = marks
        canvas.needsDisplay = true
    }
    private var state = ReaderViewState(display: .singlePage, zoom: 1, fit: .page, appearance: .system)
    private var generation = UUID()
    private var pending: Task<Void, Never>?
    private var desired: [Identity] = []
    private var layingOut = false
    private var began = ContinuousClock.now
    private var firstReadable = false
    private var completedViewport: CGRect?
    private var coverage: [PageID: [CGRect]] = [:]
    private var observing = false
    private struct Identity: Equatable {
        let generation: UUID
        let request: ReaderRenderRequest
        let state: ReaderViewState
        let viewport: CGRect
        let backingScale: CGFloat
    }
    private static let maximumRasterBytes = 16_000_000
    var cachedPageCount: Int { canvas.tiles.count }
    var cachedRasterByteCount: Int { canvas.tiles.values.reduce(0) { $0 + $1.result.request.byteCount } }
    var copyAuthorized: Bool { false } // No worker text-selection command yet.
    var displayedPageRects: [PageID: CGRect] { canvas.pageRects }

    override init(frame: NSRect) { super.init(frame: frame); configure() }
    required init?(coder: NSCoder) { super.init(coder: coder); configure() }
    private func configure() {
        hasVerticalScroller = true; hasHorizontalScroller = true
        drawsBackground = true; backgroundColor = .windowBackgroundColor
        documentView = canvas; canvas.owner = self
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged), name: NSView.boundsDidChangeNotification, object: contentView)
        observing = true
        setAccessibilityIdentifier("reader.pdf")
        canvas.setAccessibilityRole(.group)
        canvas.setAccessibilityLabel("PDF pages")
        canvas.setAccessibilityHelp("Read-only pages. Use the page and search controls to navigate. Copy selection is unavailable.")
        canvas.setAccessibilityElement(true)
    }
    func install(_ value: ReaderPresentationSnapshot) throws {
        try value.validate()
        invalidate()
        // Deliberately drop any legacy internal-test PDF payload. The UI never
        // retains, parses, hashes or performs I/O on admitted PDF bytes.
        snapshot = ReaderPresentationSnapshot(sessionID: value.sessionID, revisionID: value.revisionID,
            contentHash: value.contentHash, pageManifest: value.pageManifest, pages: value.pages,
            permissions: value.permissions, readOnlyData: Data(), measurements: value.measurements)
        requestedPageID = value.pageManifest.pageIDs.first; requestedMatch = nil
        began = .now; firstReadable = false
        rebuildLayout()
    }
    func apply(_ value: ReaderViewState) throws {
        try ReaderCommand.view(state: value).validate()
        guard value.zoom >= 0.01, value.zoom <= 64 else { throw OperationError(code: .unsupportedContent) }
        guard state != value else { return }
        state = value
        appearance = switch value.appearance {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        backgroundColor = value.appearance == .dark ? .darkGray : .windowBackgroundColor
        invalidate()
        rebuildLayout()
    }
    func show(pageID: PageID) throws {
        guard snapshot?.pageManifest.pageIDs.contains(pageID) == true else { throw OperationError(code: .revisionConflict) }
        requestedPageID = pageID
        if state.display != .continuous || state.fit == .page { invalidate(); rebuildLayout() }
        if let rect = canvas.pageRects[pageID] { canvas.scrollToVisible(rect) }
        requestVisibleTiles()
    }
    func highlight(_ token: SelectionToken?) throws {
        if let token {
            guard let snapshot, token.sessionID == snapshot.sessionID, token.revisionID == snapshot.revisionID,
                  let page = snapshot.pages.first(where: { $0.pageID == token.pageID }) else {
                throw OperationError(code: .revisionConflict)
            }
            try snapshot.permissions.authorize(.copy)
            try token.validatePayload()
            for quad in token.boundingQuads {
                for point in [quad.lowerLeft, quad.lowerRight, quad.upperRight, quad.upperLeft] {
                    _ = try ReaderPageTransform.point(point, geometry: page.geometry, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
            }
            try show(pageID: token.pageID)
        }
        requestedMatch = token; canvas.match = token; canvas.needsDisplay = true
    }
    func selectEditorElement(_ token: SelectionToken?) throws {
        if let token {
            guard let snapshot, token.sessionID == snapshot.sessionID, token.revisionID == snapshot.revisionID,
                  let page = snapshot.pages.first(where: { $0.pageID == token.pageID }) else { throw OperationError(code: .revisionConflict) }
            try token.validatePayload()
            for quad in token.boundingQuads {
                for point in [quad.lowerLeft, quad.lowerRight, quad.upperRight, quad.upperLeft] {
                    _ = try ReaderPageTransform.point(point, geometry: page.geometry, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                }
            }
        }
        guard canvas.editorSelection != token else { return }
        canvas.editorSelection = token; canvas.needsDisplay = true
    }
    fileprivate func clickedEditorPoint(_ point: CGPoint) {
        guard onEditorHit != nil, let snapshot,
              let page = snapshot.pages.first(where: { canvas.pageRects[$0.pageID]?.contains(point) == true }),
              let tile = canvas.tiles[page.pageID], let rect = canvas.pageRects[page.pageID],
              let pdf = try? ReaderPageTransform.pdfPoint(point, geometry: tile.result.geometry, in: rect) else { return }
        onEditorHit?(page.pageID, pdf)
    }
    override func layout() { super.layout(); rebuildLayout() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); requestVisibleTiles(); canvas.needsDisplay = true }
    private func rebuildLayout() {
        guard !layingOut, let snapshot, contentSize.width > 0, contentSize.height > 0 else { return }
        layingOut = true
        defer { layingOut = false; requestVisibleTiles() }
        let start = ContinuousClock.now
        let selected = snapshot.pages.firstIndex { $0.pageID == requestedPageID } ?? 0
        let pages: [ReaderPresentationPage]
        switch state.display {
        case .continuous: pages = snapshot.pages
        case .singlePage: pages = [snapshot.pages[selected]]
        case .twoUp:
            let first = selected / 2 * 2
            pages = Array(snapshot.pages[first..<min(first + 2, snapshot.pages.count)])
        }
        func size(_ p: ReaderPresentationPage) -> CGSize {
            let geometry = canvas.tiles[p.pageID]?.result.geometry ?? p.geometry
            let box = ReaderPageTransform.visibleBox(geometry)
            return geometry.rotationDegrees % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
        }
        let sizes = pages.map(size), rowWidth = state.display == .twoUp ? sizes.reduce(0) { $0 + $1.width } : (sizes.map(\.width).max() ?? 1)
        let maxHeight = sizes.map(\.height).max() ?? 1
        let gap: CGFloat = 12
        let room = CGSize(width: max(1, contentSize.width - gap * CGFloat(state.display == .twoUp ? 3 : 2)), height: max(1, contentSize.height - 2 * gap))
        // Fit-page destinations size the selected page, even in continuous
        // or two-up display; other pages do not determine its magnification.
        let selectedSize = size(snapshot.pages[selected])
        let fitScale = state.fit == .width ? room.width / max(1, rowWidth) :
            min(room.width / max(1, selectedSize.width), room.height / max(1, selectedSize.height))
        scaleFactor = min(64, max(0.01, state.fit == .none ? CGFloat(state.zoom) : fitScale))
        let width = max(contentSize.width, rowWidth * scaleFactor + gap * CGFloat(state.display == .twoUp ? 3 : 2))
        var rects: [PageID: CGRect] = [:], y = gap, x = gap
        for (page, size) in zip(pages, sizes) {
            let w = size.width * scaleFactor, h = size.height * scaleFactor
            rects[page.pageID] = CGRect(x: state.display == .twoUp ? x : max(gap, (width - w) / 2), y: y, width: w, height: h)
            if state.display == .twoUp { x += w + gap } else { y += h + gap }
        }
        let height = state.display == .twoUp ? maxHeight * scaleFactor + 2 * gap : y
        let changed = canvas.pageRects != rects || canvas.frame.size != CGSize(width: width, height: max(height, contentSize.height))
        canvas.pageRects = rects
        canvas.setFrameSize(CGSize(width: width, height: max(height, contentSize.height)))
        if changed {
            coverage = [:]; completedViewport = nil
            canvas.needsDisplay = true
            emit(.layout, since: start)
        }
        requestVisibleTiles()
    }
    @objc private func viewportChanged(_ notification: Notification) {
        guard !layingOut else { return }
        coverage = [:]; completedViewport = nil
        if let page = visibleIDs().first, requestedPageID != page {
            requestedPageID = page; observedPageChanges += 1; onPage?(page)
        }
        requestVisibleTiles()
    }
    private func visibleIDs() -> [PageID] {
        guard let snapshot else { return [] }
        let visible = canvas.visibleRect
        return snapshot.pages.filter { canvas.pageRects[$0.pageID]?.intersects(visible) == true }
            .sorted { a, b in
                let ar = canvas.pageRects[a.pageID]!.intersection(visible), br = canvas.pageRects[b.pageID]!.intersection(visible)
                return ar.width * ar.height > br.width * br.height
            }.map(\.pageID)
    }
    /// Readability applies only to the exact current visible raster requests,
    /// not an earlier completion delivered before native window layout settled.
    var isCurrentViewportRendered: Bool {
        let visible = canvas.visibleRect
        guard pending == nil, completedViewport == visible, !desired.isEmpty,
              desired.count == visibleIDs().count else { return false }
        return desired.allSatisfy { identity in
            identity.generation == generation && identity.state == state &&
            identity.viewport == visible && identity.backingScale == (window?.backingScaleFactor ?? 1) &&
            canvas.tiles[identity.request.pageID]?.result.request == identity.request
        }
    }
    func requestVisibleTiles() {
        guard let snapshot, renderPage != nil, !layingOut else { return }
        let screenScale = window?.backingScaleFactor ?? 1
        let viewport = canvas.visibleRect
        let next: [Identity]
        do { next = try visibleRequests(snapshot: snapshot, viewport: viewport, screenScale: screenScale) }
        catch { invalidate(); onError?(error); return }
        if next != desired {
            desired = next
            coverage = [:]; completedViewport = nil
            canvas.tiles = canvas.tiles.filter { id, tile in next.contains { $0.request.pageID == id && $0.request == tile.result.request } }
            canvas.updateAccessibilityText()
            canvas.needsDisplay = true
        }
        // Viewport supersession discards the old value after its existing worker
        // job drains. Cancelling the live XPC task would abort the connection and
        // force explicit recovery on ordinary scrolling. Never overlap requests
        // or replay that failed job; pick only the latest missing visible page.
        guard pending == nil, desired.contains(where: { canvas.tiles[$0.request.pageID] == nil }) else { return }
        pending = Task { @MainActor [weak self] in
            while let self {
                guard !Task.isCancelled,
                      let identity = self.desired.first(where: { self.canvas.tiles[$0.request.pageID] == nil }),
                      let render = self.renderPage else { self.pending = nil; return }
                do {
                    let value = try await render(identity.request)
                    try Task.checkCancellation()
                    guard self.desired.contains(identity), self.generation == identity.generation,
                          let current = self.snapshot else { continue }
                    try value.validate(snapshot: current, viewport: identity.request)
                    // Check the actual returned storage, not just the forecast.
                    // There is one <=8 MB in-flight result outside the cache.
                    guard value.rgba.count == identity.request.byteCount,
                          value.rgba.count <= Self.maximumRasterBytes - self.cachedRasterByteCount else {
                        throw OperationError(code: .resourceLimit)
                    }
                    try self.canvas.adopt(value)
                    for measurement in value.measurements { self.onMeasurement?(measurement) }
                    self.canvas.needsDisplay = true
                } catch {
                    guard self.desired.contains(identity), self.generation == identity.generation else { continue }
                    self.pending = nil; self.onError?(error); return
                }
            }
        }
    }

    /// Reserve at least one pixel for every visible page, then divide the
    /// remaining four million pixels by visible area. All arithmetic is bounded
    /// before integer conversion; rounding can only reduce the allocated budget.
    private func visibleRequests(snapshot: ReaderPresentationSnapshot, viewport: CGRect,
                                 screenScale: CGFloat) throws -> [Identity] {
        let ids = visibleIDs()
        guard ids.count <= 1_000, screenScale.isFinite, screenScale > 0 else {
            throw OperationError(code: .resourceLimit)
        }
        guard !ids.isEmpty else { return [] }
        var sizes: [CGSize] = [], areas: [CGFloat] = []
        for id in ids {
            guard let rect = canvas.pageRects[id] else { throw OperationError(code: .verificationFailed) }
            let width = rect.width * screenScale, height = rect.height * screenScale
            let intersection = rect.intersection(viewport)
            let area = intersection.width * intersection.height
            guard width.isFinite, height.isFinite, width > 0, height > 0,
                  area.isFinite, area > 0 else { throw OperationError(code: .resourceLimit) }
            // Bound dimensions before their product, including extreme aspect ratios.
            let reduction = min(1, CGFloat(ReaderRenderRequest.maximumDimension) / max(width, height))
            sizes.append(CGSize(width: max(1, width * reduction), height: max(1, height * reduction)))
            areas.append(area)
        }
        let largest = areas.max()!, weights = areas.map { $0 / largest }
        let total = weights.reduce(0, +)
        let available = Self.maximumRasterBytes / 4 - ids.count
        var next: [Identity] = []
        var remaining = Self.maximumRasterBytes / 4
        for index in ids.indices {
            let quota = min(ReaderRenderRequest.maximumPixels, remaining - (ids.count - index - 1),
                1 + Int(floor(CGFloat(available) * weights[index] / total)))
            let size = sizes[index]
            let reduction = min(1, sqrt(CGFloat(quota) / (size.width * size.height)))
            let width = min(quota, max(1, Int(floor(size.width * reduction))))
            let height = min(quota / width, max(1, Int(floor(size.height * reduction))))
            remaining -= width * height
            let request = ReaderRenderRequest(pageID: ids[index], pixelWidth: width, pixelHeight: height,
                includeText: (try? snapshot.permissions.authorize(.copy)) != nil)
            try request.validate()
            next.append(Identity(generation: generation, request: request, state: state,
                viewport: viewport, backingScale: screenScale))
        }
        return next
    }

    fileprivate func didDraw(pageID: PageID, rect: CGRect) {
        guard window?.isVisible == true, let beganRect = canvas.pageRects[pageID],
              canvas.tiles[pageID] != nil else { return }
        let visible = canvas.visibleRect
        let required = beganRect.intersection(visible)
        if coverage[pageID, default: []].count < 4096 { coverage[pageID, default: []].append(rect) }
        guard ReaderDrawCoverage.covers(required, with: coverage[pageID] ?? []) else { return }
        if !firstReadable { firstReadable = true; emit(.firstReadable, since: began) }
        let all = visibleIDs()
        if !all.isEmpty, all.allSatisfy({ id in
            guard let page = canvas.pageRects[id], canvas.tiles[id] != nil else { return false }
            return ReaderDrawCoverage.covers(page.intersection(visible), with: coverage[id] ?? [])
        }), completedViewport != visible {
            completedViewport = visible; emit(.renderCompletion, since: began)
        }
    }
    fileprivate func emit(_ phase: ReaderPresentationPhase, since start: ContinuousClock.Instant) {
        onMeasurement?(ReaderPresentationMeasurement(phase: phase, duration: start.duration(to: .now),
            onMainActor: true, onMainThread: Thread.isMainThread))
    }
    private func invalidate() {
        generation = UUID(); desired = []
        canvas.tiles = [:]; canvas.updateAccessibilityText(); coverage = [:]; completedViewport = nil
    }
    func dismantle() {
        if observing { NotificationCenter.default.removeObserver(self); observing = false }
        invalidate(); snapshot = nil; requestedPageID = nil; requestedMatch = nil
        canvas.pageRects = [:]; canvas.match = nil; canvas.editorSelection = nil
        renderPage = nil; onPage = nil; onMeasurement = nil; onError = nil; onEditorHit = nil
    }
}

@MainActor private final class ReaderTileCanvas: NSView, NSMenuItemValidation {
    struct Tile {
        let image: CGImage
        let result: ReaderRenderResult
    }
    weak var owner: ReaderTileScrollView?
    var tiles: [PageID: Tile] = [:]
    var pageRects: [PageID: CGRect] = [:]
    var match: SelectionToken?
    var editorSelection: SelectionToken?
    var redactionMarks: [RedactionMark] = []
    private var onRedactionMark: ((PageID, PDFRect) -> Void)?
    private struct Drag {
        let pageID: PageID
        let pageRect: CGRect
        let geometry: PageGeometry
        let start: CGPoint
        var bounds: PDFRect?
    }
    private var redactionDrag: Drag?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    func adopt(_ value: ReaderRenderPage) throws {
        let r = value.result, request = r.request
        try request.validate()
        guard value.rgba.count == request.byteCount, r.bytesPerRow == request.bytesPerRow,
              let provider = CGDataProvider(data: value.rgba as CFData),
              let image = CGImage(width: request.pixelWidth, height: request.pixelHeight, bitsPerComponent: 8,
                  bitsPerPixel: 32, bytesPerRow: r.bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw OperationError(code: .verificationFailed)
        }
        tiles[request.pageID] = Tile(image: image, result: r)
        updateAccessibilityText()
    }
    func updateAccessibilityText() {
        let ordered = tiles.values.sorted { $0.result.ordinal < $1.result.ordinal }
        setAccessibilityValue(ordered.map { "Page \($0.result.ordinal + 1). " + ($0.result.visibleText ?? "Text unavailable under this document's permissions.") }.joined(separator: "\n"))
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        for (id, rect) in pageRects where rect.intersects(dirtyRect) {
            NSColor.white.setFill(); rect.fill()
            guard let tile = tiles[id] else { continue }
            let start = ContinuousClock.now
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.maxY); context.scaleBy(x: 1, y: -1)
            context.draw(tile.image, in: CGRect(origin: .zero, size: rect.size))
            context.restoreGState()
            if let match, match.pageID == id {
                context.setFillColor(NSColor.selectedTextBackgroundColor.withAlphaComponent(0.35).cgColor)
                for quad in match.boundingQuads {
                    let points = [quad.lowerLeft, quad.lowerRight, quad.upperRight, quad.upperLeft]
                    let mapped = points.compactMap { try? ReaderPageTransform.point($0, geometry: tile.result.geometry, in: rect) }
                    if mapped.count == 4 {
                        context.beginPath(); context.move(to: mapped[0])
                        mapped.dropFirst().forEach { context.addLine(to: $0) }
                        context.closePath(); context.fillPath()
                    }
                }
            }
            if let selected = editorSelection, selected.pageID == id {
                context.saveGState()
                context.setStrokeColor(NSColor.controlAccentColor.cgColor); context.setLineWidth(2)
                for quad in selected.boundingQuads {
                    let mapped = [quad.lowerLeft, quad.lowerRight, quad.upperRight, quad.upperLeft].compactMap {
                        try? ReaderPageTransform.point($0, geometry: tile.result.geometry, in: rect)
                    }
                    if mapped.count == 4 {
                        context.beginPath(); context.move(to: mapped[0])
                        mapped.dropFirst().forEach { context.addLine(to: $0) }
                        context.closePath(); context.strokePath()
                    }
                }
                context.restoreGState()
            }
            drawRedactionMarks(on: id, geometry: tile.result.geometry, in: rect, context: context)
            owner?.emit(.pageDraw, since: start)
            // Count only this actual AppKit dirty/clip region, never assignment.
            let drawn = rect.intersection(dirtyRect).intersection(context.boundingBoxOfClipPath)
            owner?.didDraw(pageID: id, rect: drawn)
        }
    }
    func setRedactionCapture(_ callback: ((PageID, PDFRect) -> Void)?) {
        if (callback == nil) != (onRedactionMark == nil) {
            setAccessibilityHelp(callback == nil
                ? "Read-only pages. Use the page and search controls to navigate. Copy selection is unavailable."
                : "Drag a rectangle within a displayed PDF page to add a reversible redaction mark.")
        }
        onRedactionMark = callback
        if callback == nil, redactionDrag != nil {
            redactionDrag = nil
            needsDisplay = true
        }
    }

    private func drawRedactionMarks(on pageID: PageID, geometry: PageGeometry, in pageRect: CGRect, context: CGContext) {
        guard !redactionMarks.isEmpty || redactionDrag != nil else { return }
        context.saveGState()
        context.clip(to: pageRect)
        context.setStrokeColor(NSColor.systemRed.cgColor)
        context.setLineWidth(2)
        context.setLineDash(phase: 0, lengths: [5, 3])
        for mark in redactionMarks where mark.pageID == pageID {
            if case .region(let bounds) = mark.target {
                context.stroke(RedactionRegion.outline(bounds, geometry: geometry, displayedIn: pageRect))
            }
        }
        if let drag = redactionDrag, drag.pageID == pageID, drag.pageRect == pageRect,
           drag.geometry == geometry, let bounds = drag.bounds {
            context.stroke(RedactionRegion.outline(bounds, geometry: geometry, displayedIn: pageRect))
        }
        context.restoreGState()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard onRedactionMark != nil else { owner?.clickedEditorPoint(point); return }
        redactionDrag = nil
        if let (pageID, rect) = pageRects.first(where: { $0.value.contains(point) }), let tile = tiles[pageID],
           owner?.snapshot?.pages.first(where: { $0.pageID == pageID })?.geometry == tile.result.geometry {
            redactionDrag = Drag(pageID: pageID, pageRect: rect, geometry: tile.result.geometry, start: point, bounds: nil)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard var drag = redactionDrag else { return }
        drag.bounds = redactionBounds(for: event, drag: drag)
        redactionDrag = drag
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag = redactionDrag else { return }
        redactionDrag = nil
        needsDisplay = true
        if let bounds = redactionBounds(for: event, drag: drag) { onRedactionMark?(drag.pageID, bounds) }
    }

    private func redactionBounds(for event: NSEvent, drag: Drag) -> PDFRect? {
        guard pageRects[drag.pageID] == drag.pageRect, tiles[drag.pageID]?.result.geometry == drag.geometry else { return nil }
        return RedactionRegion.make(from: drag.start, to: convert(event.locationInWindow, from: nil),
                                    geometry: drag.geometry, displayedIn: drag.pageRect)
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 48 {
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return }
            if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(self) }
            else { window?.selectNextKeyView(self) }
            return
        }
        guard let scroll = enclosingScrollView else { return }
        var origin = scroll.contentView.bounds.origin
        let step = scroll.contentView.bounds.height
        switch event.keyCode {
        case 123: origin.x -= 40
        case 124: origin.x += 40
        case 125: origin.y += 40
        case 126: origin.y -= 40
        case 121: origin.y += step
        case 116: origin.y -= step
        case 49: origin.y += event.modifierFlags.contains(.shift) ? -step : step
        default: return
        }
        scroll.contentView.scroll(to: origin); scroll.reflectScrolledClipView(scroll.contentView)
    }
    // No PDFKit responders, actions, links, widgets or native action AX children.
    @objc func copy(_ sender: Any?) {}
    override func selectAll(_ sender: Any?) {}
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(copy(_:)) || item.action == #selector(selectAll(_:)) { return false }
        return true
    }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}
