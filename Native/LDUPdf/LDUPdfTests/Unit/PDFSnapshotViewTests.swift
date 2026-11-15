import AppKit
import XCTest
@testable import LDUPdf

/// SOURCE ONLY / UNRUN. Replaces T028's SDK graph-identity tests: the old
/// PDFView.draw(page:to:) override crashed on PDFTilePool's background queue.
/// Tests now exercise real signed raster pixels and public presentation effects.
@MainActor final class PDFSnapshotViewTests: XCTestCase {
    func testCanvasTabTraversesNativeKeyViewLoop() async throws {
        try await assertCanvasTabTraversal(backward: false)
    }

    func testCanvasShiftTabTraversesNativeKeyViewLoop() async throws {
        try await assertCanvasTabTraversal(backward: true)
    }

    func testCanvasNativeKeyboardScrollControlsKeepRenderingAndSourceIntact() async throws {
        let f = try await T030KeyboardTestSupport.fixture()
        addTeardownBlock { try await f.finish() }
        let (view, window, _) = try await attached(f)
        defer { view.dismantle(); window.orderOut(nil); window.contentView = nil }
        let canvas = try XCTUnwrap(view.documentView)
        try view.apply(.init(display: .continuous, zoom: 3, fit: .none, appearance: .light))
        try await requireCurrentKeyboardViewport(view)
        XCTAssertGreaterThan(canvas.bounds.width, view.contentView.bounds.width)
        XCTAssertGreaterThan(canvas.bounds.height, 2 * view.contentView.bounds.height)
        XCTAssertTrue(window.makeFirstResponder(canvas))
        XCTAssertTrue(window.firstResponder === canvas)

        // Right/Left, Down/Up, Page Down/Up and Space/Shift-Space must keep
        // operating on the actual attached scroll view after focus forwarding.
        let pairs: [(String, UInt16, String, UInt16, NSEvent.ModifierFlags, Bool)] = [
            ("\u{f703}", 124, "\u{f702}", 123, [], true),
            ("\u{f701}", 125, "\u{f700}", 126, [], false),
            ("\u{f72d}", 121, "\u{f72c}", 116, [], false),
            (" ", 49, " ", 49, .shift, false)
        ]
        for (forward, forwardCode, reverse, reverseCode, reverseFlags, horizontal) in pairs {
            view.contentView.scroll(to: .zero)
            view.reflectScrolledClipView(view.contentView)
            let initial = view.contentView.bounds.origin
            try T030KeyboardTestSupport.sendKey(forward, keyCode: forwardCode, to: window)
            let advanced = view.contentView.bounds.origin
            XCTAssertGreaterThan(horizontal ? advanced.x : advanced.y, horizontal ? initial.x : initial.y,
                "Native key code \(forwardCode) must scroll the real canvas")
            try T030KeyboardTestSupport.sendKey(reverse, keyCode: reverseCode, modifiers: reverseFlags, to: window)
            let restored = view.contentView.bounds.origin
            XCTAssertEqual(restored.x, initial.x, accuracy: 0.5)
            XCTAssertEqual(restored.y, initial.y, accuracy: 0.5)
            XCTAssertTrue(window.firstResponder === canvas)
        }
        try await requireCurrentKeyboardViewport(view)
        XCTAssertEqual(view.scaleFactor, 3)
        XCTAssertFalse(view.copyAuthorized)
        XCTAssertEqual(view.snapshot?.contentHash, f.payload.contentHash)
        let canonical = try await f.store.snapshot(sessionID: f.session.sessionID)
        XCTAssertEqual(canonical, f.session)
        let source = try await f.files.read("keyboard.pdf")
        XCTAssertEqual(source, f.bytes)
    }

    func testPublicValueQuadCentersAlignWithActualSignedCropRotatedRasterAtDisplayAspect() async throws {
        let fixture = try await T028TileFixture.makeCompleteness()
        addTeardownBlock { try await fixture.finish() }
        for ordinal in 0..<4 {
            let quarterTurn = ordinal % 2 != 0
            let width = quarterTurn ? 400 : 300, height = quarterTurn ? 300 : 400
            let tile = try await fixture.render(ordinal, width: width, height: height)
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            for (center, color) in [(PDFPoint(x: 100, y: 130), [UInt8(255), 0, 255, 255]),
                                     (PDFPoint(x: 280, y: 380), [UInt8(0), 255, 255, 255])] {
                let point = try ReaderPageTransform.point(center, geometry: tile.result.geometry, in: frame)
                let offset = (Int(point.y) * width + Int(point.x)) * 4
                XCTAssertEqual(Array(tile.rgba[offset..<offset + 4]), color,
                    "Public value overlay must align with signed source pixels, quarter turn \(ordinal)")
            }
        }
    }
    func testRealTilesDisplayControlsPreserveCanonicalRevisionAndExactSource() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        let (view, window, _) = try await attached(f)
        defer { view.dismantle(); window.orderOut(nil); window.contentView = nil }
        for display in ReaderDisplayMode.allCases {
            for appearance in [ReaderAppearance.light, .dark] {
                let drawn = expectation(description: "actual viewport state drawn")
                var complete = false
                view.onMeasurement = { m in
                    if m.phase == .renderCompletion && !complete { complete = true; drawn.fulfill() }
                }
                try view.apply(.init(display: display, zoom: 1.5, fit: .none, appearance: appearance))
                view.requestVisibleTiles()
                await fulfillment(of: [drawn], timeout: 10)
                XCTAssertEqual(view.snapshot?.contentHash, f.payload.contentHash)
                XCTAssertEqual(view.snapshot?.readOnlyData, Data())
                let visible = try XCTUnwrap(view.documentView).visibleRect
                let visibleCount = view.displayedPageRects.values.filter { $0.intersects(visible) }.count
                XCTAssertGreaterThan(visibleCount, 0)
                XCTAssertEqual(view.cachedPageCount, visibleCount)
                XCTAssertGreaterThan(view.cachedRasterByteCount, 0)
                XCTAssertLessThanOrEqual(view.cachedRasterByteCount, 16_000_000)
                XCTAssertEqual(view.scaleFactor, 1.5)
            }
        }
        let canonical = try await f.store.snapshot(sessionID: f.session.sessionID)
        XCTAssertEqual(canonical, f.session)
        let bytes = try await f.files.read("tiles.pdf")
        XCTAssertEqual(bytes, f.bytes)
    }

    func testNativeLightDarkChangesSurroundingsAndKeepsActualPagePixels() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        let (view, window, measurements) = try await attached(f)
        defer { view.dismantle(); window.orderOut(nil); window.contentView = nil }
        XCTAssertTrue(measurements.contains { $0.phase == .firstReadable })
        func capture(_ appearance: ReaderAppearance) async throws -> NSBitmapImageRep {
            let readable = expectation(description: "actual \(appearance) page draw")
            var completed = false
            view.onMeasurement = { m in if m.phase == .renderCompletion && !completed { completed = true; readable.fulfill() } }
            try view.apply(.init(display: .singlePage, zoom: 0.8, fit: .none, appearance: appearance))
            view.requestVisibleTiles()
            await fulfillment(of: [readable], timeout: 10)
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            return bitmap
        }
        let light = try await capture(.light), dark = try await capture(.dark)
        let rect = try XCTUnwrap(view.displayedPageRects[f.session.pageIDs[0]])
        // Point well inside the blue fixture quadrant, in flipped canvas space.
        let point = try ReaderPageTransform.point(PDFPoint(x: 115, y: 360), geometry: f.payload.pages[0].geometry, in: rect)
        let scrollPoint = view.convert(point, from: view.documentView)

        for (name, bitmap) in [("tile-light", light), ("tile-dark", dark)] {
            let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
            attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        }
        func colour(_ bitmap: NSBitmapImageRep, _ p: CGPoint) throws -> NSColor {
            let x = Int(p.x / view.bounds.width * CGFloat(bitmap.pixelsWide))
            let y = Int((view.isFlipped ? p.y : view.bounds.height - p.y) / view.bounds.height * CGFloat(bitmap.pixelsHigh))
            return try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
        }
        let pageLight = try colour(light, scrollPoint), pageDark = try colour(dark, scrollPoint)
        XCTAssertEqual(pageLight, pageDark)
        XCTAssertGreaterThan(pageLight.blueComponent, 0.9)
        XCTAssertLessThan(pageLight.redComponent, 0.1)
        XCTAssertNotEqual(try colour(light, CGPoint(x: 2, y: 2)), try colour(dark, CGPoint(x: 2, y: 2)))
    }

    func testUnknownPageStaleSelectionAndInvalidZoomRefuseWithoutChangingDisplay() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        let view = ReaderTileScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        defer { view.dismantle() }
        try view.install(f.payload)
        let scale = view.scaleFactor
        for zoom in [0, -1, Double.nan, Double.infinity] {
            XCTAssertThrowsError(try view.apply(.init(display: .continuous, zoom: zoom, fit: .none, appearance: .light)))
            XCTAssertEqual(view.scaleFactor, scale)
        }
        XCTAssertThrowsError(try view.show(pageID: PageID(rawValue: UUID())))
        let token = SelectionToken(sessionID: f.payload.sessionID, revisionID: RevisionID(rawValue: UUID()),
            pageID: f.session.pageIDs[0], engineObjectLocator: "fixture", boundingQuads: [], contentFingerprint: "fixture")
        XCTAssertThrowsError(try view.highlight(token))
        XCTAssertNil(view.requestedMatch)
    }

    func testAttachedNativeDrawEmitsCompletionOnlyAfterActualTileDrawAndReleasesBytes() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        let (view, window, measured) = try await attached(f)
        defer { window.orderOut(nil); window.contentView = nil }
        let phases = measured.map(\.phase)
        XCTAssertLessThan(try XCTUnwrap(phases.firstIndex(of: .pageDraw)), try XCTUnwrap(phases.firstIndex(of: .firstReadable)))
        XCTAssertTrue(phases.contains(.renderCompletion))
        let visible = try XCTUnwrap(view.documentView).visibleRect
        XCTAssertEqual(view.cachedPageCount, view.displayedPageRects.values.filter { $0.intersects(visible) }.count)
        XCTAssertGreaterThan(view.cachedPageCount, 0)
        XCTAssertLessThanOrEqual(view.cachedRasterByteCount, 16_000_000)
        view.dismantle()
        XCTAssertEqual(view.cachedPageCount, 0); XCTAssertNil(view.snapshot)
        XCTAssertNil(view.renderPage)
    }

    /// Strict production gate: no fake reporter, epsilon allowance, assignment
    /// receipt or primitive-only SDK timing can satisfy the actual first draw.
    func testParsingDoesNotRunOnMainActor() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        XCTAssertTrue(f.payload.readOnlyData.isEmpty)
        let (view, window, measured) = try await attached(f)
        defer { view.dismantle(); window.orderOut(nil); window.contentView = nil }
        let decode = measured.filter { $0.phase == .decode }
        let io = measured.filter { $0.phase == .privateReadHash }
        XCTAssertFalse(decode.isEmpty); XCTAssertFalse(io.isEmpty)
        XCTAssertTrue(decode.allSatisfy { !$0.onMainActor && !$0.onMainThread && $0.duration > .zero })
        XCTAssertTrue(io.allSatisfy { !$0.onMainActor && !$0.onMainThread })
        XCTAssertTrue(measured.contains { $0.phase == .layout && $0.onMainActor && $0.onMainThread })
        XCTAssertTrue(measured.contains { $0.phase == .pageDraw && $0.onMainActor && $0.onMainThread })
        XCTAssertTrue(measured.contains { $0.phase == .firstReadable })
        XCTAssertTrue(view.snapshot?.readOnlyData.isEmpty == true)
    }

    func testTileCoverageDoesNotReportUndrawnHolesAsReadable() {
        let full = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertFalse(ReaderDrawCoverage.covers(full, with: [CGRect(x: 0, y: 0, width: 40, height: 100),
            CGRect(x: 60, y: 0, width: 40, height: 100)]))
        XCTAssertTrue(ReaderDrawCoverage.covers(full, with: [CGRect(x: 0, y: 0, width: 50, height: 100),
            CGRect(x: 50, y: 0, width: 50, height: 100)]))
    }

    func testCopyUnavailableAndNativeActionAnnotationsCreateNoActionableChildren() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        let (view, window, _) = try await attached(f)
        defer { view.dismantle(); window.orderOut(nil); window.contentView = nil }
        XCTAssertFalse(view.copyAuthorized)
        let canvas = try XCTUnwrap(view.documentView)
        XCTAssertEqual(canvas.accessibilityRole(), .group)
        XCTAssertEqual(canvas.accessibilityLabel(), "PDF pages")
        XCTAssertTrue(canvas.accessibilityChildren()?.isEmpty ?? true)
        let before = NSPasteboard.general.changeCount
        _ = canvas.tryToPerform(NSSelectorFromString("copy:"), with: nil)
        XCTAssertEqual(NSPasteboard.general.changeCount, before)
        XCTAssertFalse(canvas.responds(to: NSSelectorFromString("performAction:")))
        XCTAssertNil(canvas.menu(for: NSEvent()))
    }

    func testPublicQuadMappingHandlesCropOriginAndAllQuarterTurns() throws {
        let media = PDFRect(x: 10, y: 20, width: 400, height: 500)
        let crop = PDFRect(x: 40, y: 60, width: 300, height: 400)
        let target = CGRect(x: 12, y: 24, width: 600, height: 800)
        // Lower-left corner in each clockwise-rotated flipped display.
        let expected = [CGPoint(x: 12, y: 824), CGPoint(x: 12, y: 24), CGPoint(x: 612, y: 24), CGPoint(x: 612, y: 824)]
        for quarter in 0..<4 {
            let g = PageGeometry(mediaBox: media, cropBox: crop, rotationDegrees: quarter * 90)
            XCTAssertEqual(try ReaderPageTransform.point(PDFPoint(x: 40, y: 60), geometry: g, in: target), expected[quarter])
            XCTAssertEqual(try ReaderPageTransform.point(PDFPoint(x: 190, y: 260), geometry: g, in: target), CGPoint(x: 312, y: 424))
            XCTAssertThrowsError(try ReaderPageTransform.point(PDFPoint(x: 39, y: 60), geometry: g, in: target))
        }
    }

    func testRealWorkerLateTileCannotAdoptAfterViewportChangeOrDismantle() async throws {
        let f = try await T028TileFixture.make()
        addTeardownBlock { try await f.finish() }
        let reached = expectation(description: "real render obtained before UI adoption")
        let gate = T028TileGate(reached)
        let view = ReaderTileScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        defer { view.dismantle() }
        view.renderPage = { request in
            let real = try await f.reader.renderPage(session: f.session.sessionID,
                revision: XCTUnwrap(f.session.currentRevisionID), viewport: request)
            await gate.pauseOnce()
            return real
        }
        try view.install(f.payload); view.layoutSubtreeIfNeeded(); view.requestVisibleTiles()
        await fulfillment(of: [reached], timeout: 10)
        try view.apply(.init(display: .twoUp, zoom: 2, fit: .none, appearance: .dark))
        view.dismantle()
        await gate.release()
        await Task.yield()
        XCTAssertEqual(view.cachedPageCount, 0); XCTAssertNil(view.snapshot)
    }

    func testEightLowZoomPagesAllPaintAndCompleteWithinOneViewBudgetOnSameClient() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 8)
        addTeardownBlock { try await f.finish() }
        let view = ReaderTileScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        defer { view.dismantle(); window.orderOut(nil); window.contentView = nil }
        var active = 0, peak = 0, requested = Set<PageID>()
        view.renderPage = { request in
            active += 1; peak = max(peak, active)
            defer { active -= 1 }
            XCTAssertLessThanOrEqual(request.byteCount, 8_000_000)
            let value = try await f.reader.renderPage(session: f.session.sessionID,
                revision: XCTUnwrap(f.session.currentRevisionID), viewport: request)
            requested.insert(request.pageID)
            return value
        }
        view.onError = { _ in XCTFail("Signed visible-page rendering failed") }
        try view.install(f.payload)
        try view.apply(.init(display: .continuous, zoom: 0.01, fit: .none, appearance: .light))
        window.contentView = view
        // Reuse the same view, service and signed client for low-zoom, single-
        // and two-page controls, then low-zoom again. No teardown between states.
        for (index, control) in [
            ReaderViewState(display: .continuous, zoom: 0.01, fit: .none, appearance: .light),
            .init(display: .singlePage, zoom: 1, fit: .page, appearance: .light),
            .init(display: .twoUp, zoom: 1, fit: .page, appearance: .dark),
            .init(display: .continuous, zoom: 0.01, fit: .none, appearance: .dark)
        ].enumerated() {
            let drawn = expectation(description: "all actual visible tiles painted \(index)")
            var complete = false, phases: [ReaderPresentationPhase] = []
            requested = []
            view.onMeasurement = { measurement in
                phases.append(measurement.phase)
                if measurement.phase == .renderCompletion && !complete { complete = true; drawn.fulfill() }
            }
            try view.apply(control)
            if index == 0 {
                XCTAssertEqual(view.cachedRasterByteCount, 0)
                XCTAssertFalse(phases.contains(.firstReadable))
                XCTAssertFalse(phases.contains(.renderCompletion))
                window.orderFront(nil)
            }
            view.layoutSubtreeIfNeeded(); view.requestVisibleTiles(); view.displayIfNeeded()
            await fulfillment(of: [drawn], timeout: 20)
            let visible = try XCTUnwrap(view.documentView).visibleRect
            let visibleIDs = Set(view.displayedPageRects.filter { $0.value.intersects(visible) }.map(\.key))
            XCTAssertEqual(visibleIDs.count, control.display == .continuous ? 8 : (control.display == .twoUp ? 2 : 1))
            XCTAssertEqual(view.cachedPageCount, visibleIDs.count)
            XCTAssertEqual(requested, visibleIDs)
            XCTAssertGreaterThan(view.cachedRasterByteCount, 0)
            XCTAssertLessThanOrEqual(view.cachedRasterByteCount, 16_000_000)
            XCTAssertGreaterThanOrEqual(phases.filter { $0 == .pageDraw }.count, visibleIDs.count)
            XCTAssertLessThan(try XCTUnwrap(phases.firstIndex(of: .pageDraw)),
                try XCTUnwrap(phases.firstIndex(of: .renderCompletion)))
            let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: image)
            let attachment = XCTAttachment(data: try XCTUnwrap(image.representation(using: .png, properties: [:])),
                uniformTypeIdentifier: "public.png")
            attachment.name = "eight-page-coverage-\(index)"; attachment.lifetime = .keepAlways; add(attachment)
            XCTAssertTrue(view.snapshot?.readOnlyData.isEmpty == true)
        }
        XCTAssertEqual(peak, 1)
        let canonical = try await f.store.snapshot(sessionID: f.session.sessionID)
        XCTAssertEqual(canonical, f.session)
        let bytes = try await f.files.read("completeness.pdf")
        XCTAssertEqual(bytes, f.bytes)
        view.dismantle()
        XCTAssertEqual(view.cachedPageCount, 0)
        XCTAssertEqual(view.cachedRasterByteCount, 0)
    }

    func testTwoLargeVisiblePagesShareTotalPixelBudget() async throws {
        let f = try await T028TileFixture.makeCompleteness(pageCount: 8)
        addTeardownBlock { try await f.finish() }
        // A large owned window makes the 2M/page and 4M/view limits active,
        // independently of whether the parent runs on a 1x or 2x display.
        let view = ReaderTileScrollView(frame: NSRect(x: 0, y: 0, width: 3600, height: 2800))
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        defer { view.dismantle(); window.orderOut(nil); window.contentView = nil }
        var active = 0, pixels = 0
        let drawn = expectation(description: "large two-page viewport actually painted")
        var complete = false
        view.renderPage = { request in
            active += 1; XCTAssertEqual(active, 1)
            defer { active -= 1 }
            XCTAssertLessThanOrEqual(request.pixelWidth, 4096)
            XCTAssertLessThanOrEqual(request.pixelHeight, 4096)
            XCTAssertLessThanOrEqual(request.byteCount, 8_000_000)
            pixels += request.byteCount / 4
            return try await f.reader.renderPage(session: f.session.sessionID,
                revision: XCTUnwrap(f.session.currentRevisionID), viewport: request)
        }
        view.onError = { _ in XCTFail("Budgeted two-page rendering failed") }
        view.onMeasurement = { m in
            if m.phase == .renderCompletion && !complete { complete = true; drawn.fulfill() }
        }
        try view.install(f.payload)
        try view.apply(.init(display: .twoUp, zoom: 1, fit: .page, appearance: .light))
        window.contentView = view; window.orderFront(nil)
        view.layoutSubtreeIfNeeded(); view.requestVisibleTiles(); view.displayIfNeeded()
        await fulfillment(of: [drawn], timeout: 20)
        let visible = try XCTUnwrap(view.documentView).visibleRect
        XCTAssertEqual(view.displayedPageRects.values.filter { $0.intersects(visible) }.count, 2)
        XCTAssertEqual(view.cachedPageCount, 2)
        XCTAssertLessThanOrEqual(view.cachedRasterByteCount, 16_000_000)
        XCTAssertGreaterThan(view.cachedRasterByteCount, 8_000_000)
        XCTAssertLessThanOrEqual(pixels, 4_000_000)
    }

    private func assertCanvasTabTraversal(backward: Bool) async throws {
        let f = try await T030KeyboardTestSupport.fixture()
        addTeardownBlock { try await f.finish() }
        let (view, window, _) = try await attached(f)
        defer { view.dismantle(); window.orderOut(nil); window.contentView = nil }
        let canvas = try XCTUnwrap(view.documentView)
        let container = NSView(frame: view.frame)
        let before = NSTextField(string: "Before PDF")
        let after = NSTextField(string: "After PDF")
        before.frame = NSRect(x: 20, y: 566, width: 240, height: 24)
        after.frame = NSRect(x: 20, y: 8, width: 240, height: 24)
        window.autorecalculatesKeyViewLoop = false
        window.contentView = nil
        view.frame = NSRect(x: 0, y: 40, width: 800, height: 520)
        container.addSubview(before); container.addSubview(view); container.addSubview(after)
        window.contentView = container
        window.makeKeyAndOrderFront(nil)
        container.layoutSubtreeIfNeeded()
        try await requireCurrentKeyboardViewport(view)

        // Exercise the private production canvas through NSScrollView's public
        // documentView, with a real native key loop and editable focus targets.
        before.nextKeyView = canvas; canvas.nextKeyView = after; after.nextKeyView = before
        XCTAssertTrue(canvas.nextValidKeyView === after)
        XCTAssertTrue(canvas.previousValidKeyView === before)
        XCTAssertTrue(window.makeFirstResponder(canvas))
        XCTAssertTrue(window.firstResponder === canvas)
        let origin = view.contentView.bounds.origin
        try T030KeyboardTestSupport.sendKey(backward ? "\u{19}" : "\t", keyCode: 48,
            modifiers: backward ? .shift : [], to: window)
        let expected = backward ? before : after
        let editor = try XCTUnwrap(expected.currentEditor(),
            "\(backward ? "Shift-Tab" : "Tab") must focus the adjacent native text control")
        XCTAssertTrue(editor === window.firstResponder,
            "\(backward ? "Shift-Tab" : "Tab") must leave the actual canvas through the native key view loop")
        XCTAssertFalse(window.firstResponder === canvas)
        XCTAssertEqual(view.contentView.bounds.origin, origin)
        try await requireCurrentKeyboardViewport(view)
        XCTAssertEqual(view.snapshot?.contentHash, f.payload.contentHash)
        let canonical = try await f.store.snapshot(sessionID: f.session.sessionID)
        XCTAssertEqual(canonical, f.session)
        let source = try await f.files.read("keyboard.pdf")
        XCTAssertEqual(source, f.bytes)
    }

    private func requireCurrentKeyboardViewport(_ view: ReaderTileScrollView) async throws {
        let rendered = try await T030KeyboardTestSupport.waitUntil {
            view.layoutSubtreeIfNeeded(); view.requestVisibleTiles()
            view.documentView?.displayIfNeeded()
            return view.window?.isVisible == true && view.isCurrentViewportRendered
        }
        XCTAssertTrue(rendered, "Keyboard assertions require real signed tiles painted in the current attached viewport")
        XCTAssertGreaterThan(view.cachedPageCount, 0)
        XCTAssertGreaterThan(view.cachedRasterByteCount, 0)
    }

    private func attached(_ f: T028TileFixture) async throws -> (ReaderTileScrollView, NSWindow, [ReaderPresentationMeasurement]) {
        let drawn = expectation(description: "real signed tile drawn in attached visible window")
        let view = ReaderTileScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        var measured: [ReaderPresentationMeasurement] = [], complete = false
        view.renderPage = { try await f.reader.renderPage(session: f.session.sessionID,
            revision: XCTUnwrap(f.session.currentRevisionID), viewport: $0) }
        view.onMeasurement = { m in
            measured.append(m)
            if m.phase == .renderCompletion && !complete { complete = true; drawn.fulfill() }
        }
        view.onError = { XCTFail("Actual render failed: \($0)") }
        try view.install(f.payload)
        XCTAssertFalse(measured.contains { $0.phase == .firstReadable })
        let window = NSWindow(contentRect: view.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = view; window.orderFront(nil)
        view.layoutSubtreeIfNeeded(); view.requestVisibleTiles(); view.displayIfNeeded()
        await fulfillment(of: [drawn], timeout: 10)
        return (view, window, measured)
    }
}

private actor T028TileGate {
    let reached: XCTestExpectation
    var first = true
    var continuation: CheckedContinuation<Void, Never>?
    init(_ reached: XCTestExpectation) { self.reached = reached }
    func pauseOnce() async {
        guard first else { return }; first = false
        await withCheckedContinuation { continuation in self.continuation = continuation; reached.fulfill() }
    }
    func release() { continuation?.resume(); continuation = nil }
}

/// Shared only by the two T030 keyboard XCTest files. Reuse the existing raw
/// synthetic PDF writer and signed service/store; create no new corpus input.
@MainActor enum T030KeyboardTestSupport {
    static func fixture() async throws -> T028TileFixture {
        let (files, bytes) = try await makeFiles()
        do {
            let root = files.url("keyboard-store")
            let store = SessionStore(rootURL: root), client = DocumentWorkerClient()
            let reader = try ReaderDocumentService(store: store, workspaceURL: root, client: client)
            do {
                let session = try await reader.open(.init(id: UUID(), selectedURL: files.url("keyboard.pdf"), role: .sourceRead))
                let payload = try await reader.presentationSnapshot(session: session.sessionID,
                    revision: XCTUnwrap(session.currentRevisionID), includePDFBytes: false)
                return T028TileFixture(files: files, bytes: bytes, store: store, client: client,
                    reader: reader, session: session, payload: payload)
            } catch { try? await reader.finish(); throw error }
        } catch { try await files.finish(); throw error }
    }

    @concurrent private static func makeFiles() async throws -> (ReaderOwnedFixtures, Data) {
        // Parent owns native execution and access to this existing scratch base.
        // Never fall back to FileManager.temporaryDirectory or /private/tmp.
        let root = URL(fileURLWithPath: "/Volumes/WDBlack4TB/.hermes/cache/scratch", isDirectory: true)
            .appendingPathComponent("T030-keyboard-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        do {
            let bytes = try await T028TileFixture.writeAdapterSquareFixture(root.appendingPathComponent("keyboard.pdf"))
            // The existing owned-fixture teardown checks/restores this sentinel.
            try Data().write(to: root.appendingPathComponent("denied.pdf"), options: .withoutOverwriting)
            return (ReaderOwnedFixtures(root: root, originals: ["keyboard.pdf": bytes, "denied.pdf": Data()]), bytes)
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }

    static func sendKey(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags = [],
                        to window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero,
            modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: characters,
            charactersIgnoringModifiers: keyCode == 48 ? "\t" : characters, isARepeat: false, keyCode: keyCode))
        window.sendEvent(event)
    }

    static func waitUntil(_ condition: @MainActor () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}
