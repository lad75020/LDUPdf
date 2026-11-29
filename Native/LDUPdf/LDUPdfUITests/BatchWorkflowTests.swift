import CoreGraphics
import Darwin
import Foundation
import PDFKit
import XCTest

/// T082 drives ordinary app controls. Future control labels/IDs are proposed
/// accessibility contracts. Every test first verifies a real reader Open.
@MainActor final class BatchWorkflowTests: XCTestCase {
    func testBatchMixedLedgerKeepsSelectionOrderAndRefusesOverwrite() async throws {
        let files = try fixture {
            ["a.pdf": T046PageFixtures.pdf([T046PageFixtures.a1]),
             "b.pdf": T046PageFixtures.pdf([T046PageFixtures.b1]),
             "invalid.pdf": Data("T082 invalid PDF".utf8),
             "output/b.pdf": T046PageFixtures.pdf([T046PageFixtures.b2])]
        }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url("a.pdf"), pages: 1, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Compress", in: batch, app: app)
        try await select("Lossless", from: batch.popUpButtons["Compression Preset"], in: app)
        try await addBatchInputs(["a.pdf", "b.pdf", "invalid.pdf"], files: files, batch: batch, app: app)
        try await selectOutputFolder(files, batch: batch, app: app)
        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try await click(batch.buttons["Start Batch"], "Start the selected serial job")
        try await value(batch.staticTexts["batch.summary"], "Partial", timeout: 45)
        try checkRows(["a.pdf", "b.pdf", "invalid.pdf"], in: ledger)
        try await value(row("a.pdf", in: ledger).staticTexts["batch.outcome"], "Completed")
        try await value(row("b.pdf", in: ledger).staticTexts["batch.outcome"], "Failed")
        try await value(row("b.pdf", in: ledger).staticTexts["batch.reason"], "Destination already exists")
        try await value(row("invalid.pdf", in: ledger).staticTexts["batch.outcome"], "Failed")
        try await value(row("invalid.pdf", in: ledger).staticTexts["batch.reason"], "Invalid PDF")
        try await value(row("a.pdf", in: ledger).staticTexts["batch.output"], "a.pdf")
        XCTAssertFalse(row("b.pdf", in: ledger).staticTexts["batch.output"].exists)
        XCTAssertFalse(row("invalid.pdf", in: ledger).staticTexts["batch.output"].exists)
        let result = try XCTUnwrap(PDFDocument(url: files.url("output/a.pdf")))
        XCTAssertEqual(result.pageCount, 1)
        XCTAssertTrue(result.page(at: 0)?.string?.contains(T046PageFixtures.a1.label) == true)
        XCTAssertEqual(try files.outputNames(), ["a.pdf", "b.pdf"])
        try files.checkOriginals()
    }

    func testBatchCancelAccountsForEveryInputAndKeepsOnlyCommittedCopies() async throws {
        let names = (1...8).map { String(format: "cancel-%02d.pdf", $0) }
        let files = try fixture {
            let bytes = try rasterPDF(pageCount: 24)
            return Dictionary(uniqueKeysWithValues: names.map { ($0, bytes) })
        }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url(names[0]), pages: 24, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Compress", in: batch, app: app)
        try await select("Lossy", from: batch.popUpButtons["Compression Preset"], in: app)
        try await addBatchInputs(names, files: files, batch: batch, app: app)
        try await selectOutputFolder(files, batch: batch, app: app)
        try await click(batch.buttons["Start Batch"], "Start cancellable work on selected copies")
        try await value(batch.staticTexts["batch.state"], "Running")
        let active = batch.staticTexts.matching(identifier: "batch.activeInput")
        try await wait("A single selected input is shown as active") {
            active.count == 1 && names.contains(self.elementText(active.firstMatch))
        }
        try await click(batch.buttons["Cancel Batch"], "Cancel an active batch")
        try await value(batch.staticTexts["batch.summary"], "Cancelled", timeout: 45)

        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows(names, in: ledger)
        var committed: Set<String> = []
        var unfinished = 0
        for name in names {
            let entry = row(name, in: ledger)
            let status = try await text(entry.staticTexts["batch.outcome"])
            switch status {
            case "Completed":
                try await value(entry.staticTexts["batch.output"], name)
                let saved = try XCTUnwrap(PDFDocument(url: files.url("output/" + name)))
                XCTAssertEqual(saved.pageCount, 24)
                committed.insert(name)
            case "Cancelled":
                XCTAssertFalse(entry.staticTexts["batch.output"].exists)
                unfinished += 1
            case "Skipped":
                try await value(entry.staticTexts["batch.reason"], "Not started")
                XCTAssertFalse(entry.staticTexts["batch.output"].exists)
                unfinished += 1
            default: XCTFail("Unexpected terminal state for \(name): \(status)")
            }
        }
        XCTAssertGreaterThan(unfinished, 0, "Cancellation must affect at least one input")
        XCTAssertEqual(committed, Set(names.prefix(committed.count)), "Committed copies form a serial prefix")
        XCTAssertEqual(try files.outputNames(), committed)
        try files.checkOriginals()
    }

    func testBatchMergeReportsOneSharedCopyForBothInputs() async throws {
        let files = try fixture {
            ["a.pdf": T046PageFixtures.pdf([T046PageFixtures.a1]),
             "b.pdf": T046PageFixtures.pdf([T046PageFixtures.b1])]
        }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url("a.pdf"), pages: 1, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Merge", in: batch, app: app)
        try await addBatchInputs(["b.pdf", "a.pdf"], files: files, batch: batch, app: app)
        try await fill(batch.textFields["Output Name"], with: "merged.pdf")
        try await selectOutputFolder(files, batch: batch, app: app)
        try await click(batch.buttons["Start Batch"], "Merge the shown inputs in selection order")
        try await value(batch.staticTexts["batch.summary"], "Completed", timeout: 45)

        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows(["b.pdf", "a.pdf"], in: ledger)
        for name in ["b.pdf", "a.pdf"] {
            try await value(row(name, in: ledger).staticTexts["batch.outcome"], "Completed")
            try await value(row(name, in: ledger).staticTexts["batch.output"], "merged.pdf")
        }
        XCTAssertEqual(try files.outputNames(), ["merged.pdf"])
        let merged = try XCTUnwrap(PDFDocument(url: files.url("output/merged.pdf")))
        XCTAssertEqual(merged.pageCount, 2)
        XCTAssertTrue(merged.page(at: 0)?.string?.contains(T046PageFixtures.b1.label) == true)
        XCTAssertTrue(merged.page(at: 1)?.string?.contains(T046PageFixtures.a1.label) == true)
        try files.checkOriginals()
    }

    func testLosslessCompressionPreviewMeasuresExplicitNewCopy() async throws {
        try await compressionPreview(preset: "Lossless")
    }

    func testLossyCompressionPreviewDisclosesQualityAndMeasuresExplicitNewCopy() async throws {
        try await compressionPreview(preset: "Lossy")
    }

    func testPrintOnePDFShowsSettingsAndCancelsBeforeHandoff() async throws {
        try await printPreview(multiple: false)
    }

    func testPrintMultiplePDFsShowsOrderedSelectionAndCancelsBeforeHandoff() async throws {
        try await printPreview(multiple: true)
    }

    private func compressionPreview(preset: String) async throws {
        let files = try fixture { ["image.pdf": try rasterPDF(pageCount: 2)] }
        let source = try XCTUnwrap(files.originals["image.pdf"])
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url("image.pdf"), pages: 2, in: app)
        try await click(app.buttons["Compress…"], "T082 public Compress entry after readable Open")

        let panel = app.descendants(matching: .any)["compression.panel"]
        try await select(preset, from: panel.popUpButtons["Compression Preset"], in: app)
        if preset == "Lossy" {
            try await fill(panel.textFields["Image Quality (%)"], with: "60")
            try await fill(panel.textFields["Maximum Image DPI"], with: "150")
        }
        try await click(panel.buttons["Preview Compression"], "Measure the staged compression candidate")
        try await mustExist(panel.images["compression.originalPreview"], "Rendered original preview")
        try await mustExist(panel.images["compression.candidatePreview"], "Rendered candidate preview")
        try await value(panel.staticTexts["compression.originalBytes"], String(source.count))
        let candidateBytes = try await text(panel.staticTexts["compression.candidateBytes"])
        let measured = try XCTUnwrap(Int(candidateBytes), "Exact byte count exposed separately from formatted size")
        XCTAssertGreaterThan(measured, 0)
        if preset == "Lossy" {
            try await value(panel.staticTexts["compression.quality"], "60%, 150 DPI")
            try await value(panel.staticTexts["compression.fidelity"], "Image resampling may reduce quality")
        } else {
            try await value(panel.staticTexts["compression.fidelity"], "Lossless")
        }
        let sizeStatus = measured < source.count ? "Smaller" : (measured == source.count ? "Unchanged" : "Larger")
        try await value(panel.staticTexts["compression.sizeStatus"], sizeStatus)
        XCTAssertEqual(try files.outputNames(), [])
        try files.checkOriginals()

        try await click(panel.buttons["Save Compressed Copy…"], "Explicit candidate acceptance")
        try await saveCopy(files.url("output/compressed.pdf"), in: app)
        try await value(app.staticTexts["compression.status"], "Saved copy")
        let saved = try Data(contentsOf: files.url("output/compressed.pdf"))
        XCTAssertEqual(saved.count, measured, "Preview measured the actual published candidate")
        let originalPDF = try XCTUnwrap(PDFDocument(data: source))
        let outputPDF = try XCTUnwrap(PDFDocument(data: saved))
        XCTAssertEqual(outputPDF.pageCount, 2)
        for index in 0..<2 {
            let originalPage = try XCTUnwrap(originalPDF.page(at: index))
            let outputPage = try XCTUnwrap(outputPDF.page(at: index))
            XCTAssertEqual(outputPage.bounds(for: .mediaBox), originalPage.bounds(for: .mediaBox))
            let originalPixels = try renderedPixels(source, page: index + 1)
            let savedPixels = try renderedPixels(saved, page: index + 1)
            if preset == "Lossless" {
                XCTAssertEqual(originalPixels, savedPixels)
            } else {
                XCTAssertNotEqual(originalPixels, savedPixels, "The above-target-DPI detail must actually change")
            }
        }
        XCTAssertEqual(try files.outputNames(), ["compressed.pdf"])
        try files.checkOriginals()
    }

    private func printPreview(multiple: Bool) async throws {
        let files = try fixture {
            ["a.pdf": T046PageFixtures.pdf([T046PageFixtures.a1, T046PageFixtures.a2, T046PageFixtures.a3]),
             "b.pdf": T046PageFixtures.pdf([T046PageFixtures.b1, T046PageFixtures.b2])]
        }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url("a.pdf"), pages: 3, in: app)
        try await click(app.buttons["Print Preview…"], "T082 public print review entry after readable Open")

        let preview = app.descendants(matching: .any)["print.preview"]
        try await value(preview.staticTexts["print.documentCount"], "1")
        if multiple {
            try await click(preview.buttons["Add PDFs…"], "Add a second explicitly selected print source")
            try await chooseInput(files.url("b.pdf"), in: app)
            try await value(preview.staticTexts["print.documentCount"], "2")
        }

        let a = preview.descendants(matching: .any)["print.document.a.pdf"]
        try await fill(a.textFields["Page Range"], with: "2-3")
        if multiple {
            let b = preview.descendants(matching: .any)["print.document.b.pdf"]
            try await fill(b.textFields["Page Range"], with: "1")
        }
        try await fill(preview.textFields["Copies"], with: "2")
        try await select("A4", from: preview.popUpButtons["Paper Size"], in: app)
        try await select("Landscape", from: preview.popUpButtons["Orientation"], in: app)
        try await select("2", from: preview.popUpButtons["Pages per Sheet"], in: app)

        try await value(preview.staticTexts["print.previewDocuments"], multiple ? "a.pdf, b.pdf" : "a.pdf")
        try await value(preview.staticTexts["print.previewPages"], multiple ? "a.pdf: 2, 3; b.pdf: 1" : "a.pdf: 2, 3")
        try await value(preview.staticTexts["print.previewSettings"], "2 copies, A4, Landscape, 2 pages per sheet")
        try await value(app.staticTexts["print.status"], "Preview only")
        // This test never selects a destination, enters the system Print
        // command or activates a control that can submit/spool anything.
        try await click(preview.buttons["Cancel Preview"], "Cancel the app review before any external handoff")
        try await wait("Preview dismissed") { !preview.exists }
        try await value(app.staticTexts["print.status"], "Cancelled before submission")
        XCTAssertEqual(try files.outputNames(), [])
        try files.checkOriginals()
    }

    private func enterBatch(_ app: XCUIApplication) async throws -> XCUIElement {
        try await click(app.buttons["Batch…"], "T082 public Batch entry after readable Open")
        let batch = app.descendants(matching: .any)["batch.panel"]
        try await mustExist(batch, "Batch configuration")
        return batch
    }

    private func selectBatchOperation(_ name: String, in panel: XCUIElement, app: XCUIApplication) async throws {
        try await select(name, from: panel.popUpButtons["Batch Operation"], in: app)
    }

    private func addBatchInputs(_ names: [String], files: T082OwnedFiles,
                                batch: XCUIElement, app: XCUIApplication) async throws {
        for name in names {
            try await click(batch.buttons["Add Files…"], "Explicit input selection: \(name)")
            try await chooseInput(files.url(name), in: app)
        }
        let inputs = batch.descendants(matching: .any)["batch.inputs"]
        try await wait("All selected inputs appear") { inputs.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "batch.input.")).count == names.count }
        let rows = inputs.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "batch.input."))
        XCTAssertEqual(rows.allElementsBoundByIndex.map(\.identifier), names.map { "batch.input." + $0 })
    }

    private func selectOutputFolder(_ files: T082OwnedFiles, batch: XCUIElement, app: XCUIApplication) async throws {
        try await click(batch.buttons["Choose Output Folder…"], "Select the test-owned new-copy folder")
        let panel = try nativePanel(app)
        try await goTo(files.url("output"), in: app)
        try await mustExist(panel.buttons["Choose"], "Native destination confirmation")
        panel.buttons["Choose"].click()
    }

    private func row(_ name: String, in ledger: XCUIElement) -> XCUIElement {
        ledger.descendants(matching: .any)["batch.result." + name]
    }

    private func checkRows(_ names: [String], in ledger: XCUIElement) throws {
        let rows = ledger.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "batch.result."))
        let ids = rows.allElementsBoundByIndex.map(\.identifier)
        let expected = names.map { "batch.result." + $0 }
        XCTAssertEqual(ids, expected, "One terminal row for each input in submitted order")
        guard ids == expected else { throw Gate.observation }
    }

    private enum Gate: Error { case observation }

    private func launch() throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        app.activate()
        guard app.wait(for: .runningForeground, timeout: 5) else {
            XCTFail("Ordinary app launch")
            throw Gate.observation
        }
        return app
    }

    private func open(_ url: URL, pages: Int, in app: XCUIApplication) async throws {
        app.typeKey("o", modifierFlags: .command)
        try await chooseInput(url, in: app)
        try await value(app.staticTexts["reader.pageCount"], String(pages))
        try await value(app.staticTexts["reader.status"], "Page displayed")
    }

    private func nativePanel(_ app: XCUIApplication) throws -> XCUIElement {
        if app.sheets.firstMatch.waitForExistence(timeout: 3) { return app.sheets.firstMatch }
        if app.dialogs.firstMatch.waitForExistence(timeout: 2) { return app.dialogs.firstMatch }
        XCTFail("Expected native Open/Save panel")
        throw Gate.observation
    }

    private func chooseInput(_ url: URL, in app: XCUIApplication) async throws {
        let panel = try nativePanel(app)
        try await goTo(url, in: app)
        try await mustExist(panel.buttons["Open"], "Native Open confirmation")
        panel.buttons["Open"].click()
    }

    private func saveCopy(_ url: URL, in app: XCUIApplication) async throws {
        let panel = try nativePanel(app)
        try await goTo(url.deletingLastPathComponent(), in: app)
        try await fill(panel.textFields["saveAsNameTextField"], with: url.lastPathComponent)
        try await click(panel.buttons["Save"], "Publish to the selected new path")
    }

    private func goTo(_ url: URL, in app: XCUIApplication) async throws {
        app.typeKey("g", modifierFlags: [.command, .shift])
        let pathSheets = app.descendants(matching: .sheet).matching(identifier: "GoToWindow")
        try await mustExist(pathSheets.firstMatch, "Native Go to Folder")
        let field = app.descendants(matching: .textField).matching(identifier: "PathTextField").firstMatch
        try await mustExist(field, "Native Go to Folder path")
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])
        field.typeText(url.path)
        try await value(field, url.path)
        field.typeKey(.return, modifierFlags: [])
        try await wait("Native path accepted") { pathSheets.count == 0 }
    }

    private func fill(_ field: XCUIElement, with value: String) async throws {
        try await click(field, "Edit the selected field")
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])
        field.typeText(value)
        field.typeKey(.tab, modifierFlags: [])
    }

    private func select(_ label: String, from picker: XCUIElement, in app: XCUIApplication) async throws {
        try await click(picker, "Open the picker for \(label)")
        let nested = picker.menuItems[label].firstMatch
        let options = app.menuItems.matching(NSPredicate(format: "label == %@ AND identifier != %@",
                                                           label, "makeKeyAndOrderFront:"))
        try await click(nested.exists ? nested : options.firstMatch, "Select \(label)")
        try await value(picker, label)
    }

    private func mustExist(_ element: XCUIElement, _ message: String) async throws {
        try await wait(message) { element.exists }
    }

    private func click(_ element: XCUIElement, _ message: String) async throws {
        try await mustExist(element, message)
        try await wait(message) { element.isEnabled && element.isHittable }
        element.click()
    }

    private func elementText(_ element: XCUIElement) -> String {
        (element.value as? String) ?? element.label
    }

    private func text(_ element: XCUIElement) async throws -> String {
        try await wait("Element exposes a readable value") { element.exists && !self.elementText(element).isEmpty }
        return elementText(element)
    }

    private func value(_ element: XCUIElement, _ expected: String, timeout: TimeInterval = 10) async throws {
        try await wait("Expected UI value \(expected)", timeout: timeout) {
            element.exists && self.elementText(element) == expected
        }
    }

    private func wait(_ message: String, timeout: TimeInterval = 5,
                      until condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(timeout))
        repeat {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        } while clock.now < deadline
        XCTFail(message)
        throw Gate.observation
    }

    private func fixture(_ make: () throws -> [String: Data]) throws -> T082OwnedFiles {
        let files = try T082OwnedFiles.make(try make())
        addTeardownBlock { try files.finish() }
        return files
    }

    private func rasterPDF(pageCount: Int) throws -> Data {
        // Deterministic high-frequency image at 288 dpi, plus a vector marker.
        // This supplies real resampling work and avoids external test assets.
        let width = 768, height = 768
        var samples = Data(count: width * height * 4)
        samples.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            for y in 0..<height {
                for x in 0..<width {
                    let offset = (y * width + x) * 4
                    buffer[offset] = UInt8(truncatingIfNeeded: x * 37 + y * 19)
                    buffer[offset + 1] = UInt8(truncatingIfNeeded: x ^ (y * 31))
                    buffer[offset + 2] = UInt8(truncatingIfNeeded: x * y)
                    buffer[offset + 3] = 255
                }
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: samples as CFData))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let image = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let bytes = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: bytes as CFMutableData))
        var media = CGRect(x: 0, y: 0, width: 252, height: 252)
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        for page in 0..<pageCount {
            pdf.beginPDFPage(nil)
            pdf.draw(image, in: CGRect(x: 24, y: 32, width: 192, height: 192))
            pdf.setFillColor(gray: 0, alpha: 1)
            pdf.fill(CGRect(x: 24, y: 12, width: CGFloat(10 + page), height: 8))
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let data = bytes as Data
        XCTAssertEqual(PDFDocument(data: data)?.pageCount, pageCount)
        return data
    }

    private func renderedPixels(_ bytes: Data, page: Int) throws -> Data {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        let page = try XCTUnwrap(document.page(at: page))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let size = 756
        let raster = try XCTUnwrap(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        raster.setFillColor(gray: 1, alpha: 1)
        raster.fill(CGRect(x: 0, y: 0, width: CGFloat(size), height: CGFloat(size)))
        raster.scaleBy(x: 3, y: 3)
        raster.drawPDFPage(page)
        return Data(bytes: try XCTUnwrap(raster.data), count: size * size * 4)
    }
}

private nonisolated struct T082OwnedFiles: Sendable {
    let root: URL
    let originals: [String: Data]

    func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }

    static func make(_ originals: [String: Data]) throws -> Self {
        let physicalRoot = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil))
        defer { free(physicalRoot) }
        let root = URL(fileURLWithPath: String(cString: physicalRoot), isDirectory: true)
            .appendingPathComponent("T082-" + UUID().uuidString, isDirectory: true)
        let files = Self(root: root, originals: originals)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try manager.createDirectory(at: files.url("output"), withIntermediateDirectories: false)
            for (name, bytes) in originals { try bytes.write(to: files.url(name), options: .withoutOverwriting) }
            return files
        } catch {
            try? manager.removeItem(at: root)
            throw error
        }
    }

    func outputNames() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: url("output").path))
    }

    func checkOriginals() throws {
        for (name, bytes) in originals {
            XCTAssertEqual(try Data(contentsOf: url(name)), bytes, "Preserve the selected source/collision: " + name)
        }
    }

    func finish() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try checkOriginals()
    }
}
