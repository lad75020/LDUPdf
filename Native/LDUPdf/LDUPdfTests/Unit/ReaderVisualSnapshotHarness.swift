import AppKit
import SwiftUI
import XCTest
@testable import LDUPdf

/// Native capture only. Parent pins the actual OS build, SF font and screen scale
/// in its qualification environment and visually approves candidate PNGs first.
/// No dependency, generated reference image, or implicit record-as-pass mode.
@MainActor enum ReaderVisualSnapshotHarness {
    private static var configuration: [String: String] = [:]
    static func capture(_ state: ReaderDocumentState, scheme: ColorScheme) async throws -> Data {
        try await captureRoot(ReaderView(state: state, managesDisplayLifetime: false), scheme: scheme,
                              size: CGSize(width: 1024, height: 768), requiresTile: state.canRead)
    }
    static func captureRoot<Content: View>(_ root: Content, scheme: ColorScheme,
                                          size: CGSize, requiresTile: Bool) async throws -> Data {
        let host = NSHostingView(rootView: root
            .environment(\.colorScheme, scheme)
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .environment(\.layoutDirection, .leftToRight)
            .environment(\.dynamicTypeSize, .large)
            .transaction { $0.animation = nil })
        host.frame = NSRect(origin: .zero, size: size)
        host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = host.appearance
        window.backgroundColor = .windowBackgroundColor
        window.contentView = host; window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func tileView(_ view: NSView) -> ReaderTileScrollView? {
            if let tile = view as? ReaderTileScrollView { return tile }
            return view.subviews.lazy.compactMap(tileView).first
        }
        if requiresTile {
            guard let tile = tileView(host) else { throw CaptureError.noBitmap }
            // Pin the native scroller environment for visual regression only.
            // Auto-hidden/overlay scrollers can change the fit viewport by a native
            // gutter during first-window activation; product defaults stay native.
            tile.scrollerStyle = .legacy
            tile.autohidesScrollers = false
            tile.layoutSubtreeIfNeeded()
            var drawn = false
            let callback = tile.onMeasurement
            tile.onMeasurement = { measurement in
                callback?(measurement)
                if measurement.phase == .renderCompletion { drawn = true }
            }
            tile.requestVisibleTiles(); tile.documentView?.needsDisplay = true
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            var stableFrames = 0
            var previousRects: [PageID: CGRect] = [:]
            while stableFrames < 3 && ContinuousClock.now < deadline {
                host.layoutSubtreeIfNeeded(); tile.layoutSubtreeIfNeeded()
                tile.requestVisibleTiles(); tile.documentView?.displayIfNeeded()
                let rects = tile.displayedPageRects
                if drawn && tile.isCurrentViewportRendered && rects == previousRects {
                    stableFrames += 1
                } else { stableFrames = 0 }
                previousRects = rects
                try await Task.sleep(for: .milliseconds(20))
            }
            guard drawn && stableFrames == 3 else { throw CaptureError.noActualTileDraw }
        }
        // SwiftUI state changes must reach an actual native display turn even
        // for error/cancel states, which deliberately have no raster completion.
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(20))
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw CaptureError.noBitmap }
        host.effectiveAppearance.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: rep)
        }
        // Hosting views legitimately contain transparency. Composite their
        // actual pixels over this window's actual appearance-resolved backing;
        // transparent PNGs alone otherwise misleadingly display black-on-black.
        guard let actual = rep.cgImage, let composite = CGContext(data: nil, width: rep.pixelsWide,
            height: rep.pixelsHigh, bitsPerComponent: 8, bytesPerRow: rep.pixelsWide * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw CaptureError.noBitmap
        }
        host.effectiveAppearance.performAsCurrentDrawingAppearance {
            composite.setFillColor(window.backgroundColor.cgColor)
        }
        let rasterBounds = CGRect(x: 0, y: 0, width: actual.width, height: actual.height)
        composite.fill(rasterBounds); composite.draw(actual, in: rasterBounds)
        guard let image = composite.makeImage() else { throw CaptureError.noBitmap }
        let opaque = NSBitmapImageRep(cgImage: image)
        guard let png = opaque.representation(using: .png, properties: [:]) else { throw CaptureError.noBitmap }
        return png
    }

    static func requirePinnedEnvironment(settings: String = "T028-T030/visual-settings.json") async throws {
        let path = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Documentation/Evidence/" + settings)
        let filePins = try await Task.detached { () -> [String: String] in
            guard FileManager.default.fileExists(atPath: path.path) else { return [:] }
            return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: path))
        }.value
        let env = filePins.merging(ProcessInfo.processInfo.environment) { _, explicit in explicit }
        configuration = env
        guard let os = env["T028_SNAPSHOT_OS"], let font = env["T028_SNAPSHOT_FONT"],
              let scale = env["T028_SNAPSHOT_SCALE"] else {
            throw XCTSkip("Parent must pin T028_SNAPSHOT_OS/FONT/SCALE before visual qualification")
        }
        XCTAssertEqual(ProcessInfo.processInfo.operatingSystemVersionString, os)
        XCTAssertEqual(NSFont.systemFont(ofSize: NSFont.systemFontSize).fontName, font)
        XCTAssertEqual(String(format: "%.1f", Double(NSScreen.main?.backingScaleFactor ?? 0)), scale)
        if let motion = env["T028_SNAPSHOT_REDUCE_MOTION"] {
            XCTAssertEqual(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, motion == "true")
        }
    }

    /// Record explicitly to a parent-owned candidate folder, then FAIL until a
    /// human approves/moves actual captures to the separate reference folder.
    static func compare(_ png: Data, name: String) async throws {
        let env = configuration
        if let candidate = env["T028_SNAPSHOT_RECORD"] {
            let url = URL(fileURLWithPath: candidate, isDirectory: true).appendingPathComponent(name + ".png")
            try await Task.detached { try png.write(to: url, options: .withoutOverwriting) }.value
            XCTFail("Candidate recorded; visual approval and reference comparison are still required")
            return
        }
        guard let directory = env["T028_SNAPSHOT_REFERENCES"] else {
            throw XCTSkip("No visually approved native baselines supplied by parent")
        }
        let url = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name + ".png")
        let reference = try await Task.detached { try Data(contentsOf: url) }.value
        let actual = try pixels(png), expected = try pixels(reference)
        if actual.bytes != expected.bytes {
            let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
            attachment.name = "actual-" + name; attachment.lifetime = .keepAlways
            XCTContext.runActivity(named: "Snapshot difference " + name) { $0.add(attachment) }
        }
        XCTAssertEqual(actual.width, expected.width)
        XCTAssertEqual(actual.height, expected.height)
        XCTAssertEqual(actual.bytes, expected.bytes, "Native pixel regression: " + name)
    }

    private static func pixels(_ png: Data) throws -> (width: Int, height: Int, bytes: Data) {
        guard let image = NSBitmapImageRep(data: png), let pointer = image.bitmapData else { throw CaptureError.noBitmap }
        return (image.pixelsWide, image.pixelsHigh, Data(bytes: pointer, count: image.bytesPerRow * image.pixelsHigh))
    }
    private enum CaptureError: Error { case noBitmap, noActualTileDraw }
}

@MainActor final class ReaderVisualSnapshotTests: XCTestCase {
    func testNativeReaderLightDarkLoadedCancelledAndErrorSnapshots() async throws {
        try await ReaderVisualSnapshotHarness.requirePinnedEnvironment()
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("t028-visual")
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient())
        let session = try await reader.open(.init(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        let state = ReaderDocumentState(snapshot: session, service: reader)
        await state.loadPresentation()
        for scheme in [ColorScheme.light, .dark] {
            let suffix = scheme == .light ? "light" : "dark"
            try await ReaderVisualSnapshotHarness.compare(try await ReaderVisualSnapshotHarness.capture(state, scheme: scheme), name: "reader-loaded-" + suffix)
            await state.jump(to: "0")
            try await ReaderVisualSnapshotHarness.compare(try await ReaderVisualSnapshotHarness.capture(state, scheme: scheme), name: "reader-error-" + suffix)
            state.cancelPresentation()
            try await ReaderVisualSnapshotHarness.compare(try await ReaderVisualSnapshotHarness.capture(state, scheme: scheme), name: "reader-cancelled-" + suffix)
            await state.loadPresentation()
        }
        try await reader.finish()
    }
}
