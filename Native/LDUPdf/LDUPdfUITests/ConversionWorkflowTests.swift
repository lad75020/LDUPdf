import AppKit
import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import PDFKit
import Vision
import XCTest

/// Ordinary native UI only, using the public Create PDF… / Export… / OCR… controls.
/// A missing/disabled control records a failure and throws; no skip/fallback.
@MainActor final class ConversionWorkflowTests: XCTestCase {
    func testOpenSelectedPDFThroughPublicPanel() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("source.pdf"), app, pages: 3)
        try await value(app.groups["PDF pages"], containing: "T053_FIRST")
        try files.checkOriginals()
    }

    func testOpenRasterOnlyScanThroughPublicPanel() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("scan.pdf"), app, pages: 3)
        // Reader status is the current public readiness observation. It does
        // not certify scan paint or OCR; the fixture is separately inspected.
        try files.checkOriginals()
    }

    func testCreateCombinedSelectedPDFRangeAndTextSaveAsNewCopy() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("source.pdf"), app, pages: 3)
        try await click(app.buttons["Create PDF…"], "Missing T053 public Create entry")
        try await addInput(files.url("source.pdf"), app)
        try await addInput(files.url("input.txt"), app)
        try await field(app.textFields["Input File Order"], "source.pdf,input.txt")
        try await field(app.textFields["Pages from source.pdf"], "3,1")
        try await choice("Output Mode", "Combined", app)
        try await click(app.buttons["Create PDF"])
        // T066 owner decision: destination first through the native Save panel.
        let output = files.url("combined.pdf")
        try await outputPanel(output, app)
        // Selected-PDF page copies always disclose metadata review; consent is explicit.
        try await acceptFidelityReview(app, output: output)
        try await value(app.staticTexts["conversion.status"], equal: "PDF created")
        let doc = try readPDF(output, pages: 3)
        XCTAssertEqual(doc.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "T053_THIRD")
        XCTAssertEqual(doc.page(at: 1)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "T053_FIRST")
        XCTAssertTrue(doc.page(at: 2)?.string?.contains("T053_CREATED_TEXT") == true)
        XCTAssertFalse(doc.string?.contains("T053_EXCLUDED") == true)
        try files.checkOriginals()
    }

    func testCreateSeparateInputsKeepChosenOutputOrder() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("source.pdf"), app, pages: 3)
        try await click(app.buttons["Create PDF…"], "Missing T053 public Create entry")
        try await addInput(files.url("input.txt"), app); try await addInput(files.url("source.pdf"), app)
        try await field(app.textFields["Input File Order"], "input.txt,source.pdf")
        try await field(app.textFields["Pages from source.pdf"], "3,1,3")
        try await choice("Output Mode", "Separate", app)
        try await click(app.buttons["Create PDF"])
        // T066 owner decision: one native Save panel per output, in output order, before creation.
        for name in ["text-copy.pdf", "pages-copy.pdf"] { try await outputPanel(files.url(name), app) }
        try await acceptFidelityReview(app, output: files.url("pages-copy.pdf"))
        try await value(app.staticTexts["conversion.status"], equal: "PDFs created")
        let text = try readPDF(files.url("text-copy.pdf"), pages: 1)
        XCTAssertTrue(text.string?.contains("T053_CREATED_TEXT") == true)
        let pages = try readPDF(files.url("pages-copy.pdf"), pages: 3)
        for (i, expected) in ["T053_THIRD", "T053_FIRST", "T053_THIRD"].enumerated() {
            XCTAssertEqual(pages.page(at: i)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), expected)
        }
        try files.checkOriginals()
    }

    func testCreateBlankWithExplicitSizeSaveAsNewCopy() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("source.pdf"), app, pages: 3)
        try await click(app.buttons["Create PDF…"], "Missing T053 public Create entry")
        try await choice("Create From", "Blank", app)
        try await field(app.textFields["Page Width"], "612"); try await field(app.textFields["Page Height"], "792")
        try await click(app.buttons["Create PDF"])
        let output = files.url("blank-copy.pdf"); try await outputPanel(output, app)
        try await value(app.staticTexts["conversion.status"], equal: "PDF created")
        let page = try XCTUnwrap(try readPDF(output, pages: 1).page(at: 0))
        XCTAssertEqual(page.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 612, height: 792))
        XCTAssertTrue(page.string?.isEmpty != false)
        try files.checkOriginals()
    }

    func testExportTextSelectedOrderThroughNativeSavePanel() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("source.pdf"), app, pages: 3)
        try await click(app.buttons["Export…"], "Missing T053 public Export entry")
        try await choice("Export Format", "Text", app)
        try await field(app.textFields["Page Range"], "3,1")
        try await choice("Text Encoding", "UTF-8", app)
        try await click(app.buttons["Export"])
        let output = files.url("selected.txt"); try await outputPanel(output, app)
        try await acceptFidelityReview(app, output: output)
        try await value(app.staticTexts["conversion.status"], equal: "Export complete")
        let text = try String(contentsOf: output, encoding: .utf8)
        XCTAssertEqual(text.components(separatedBy: "\u{000C}").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) },
                       ["T053_THIRD", "T053_FIRST"])
        XCTAssertFalse(text.contains("T053_EXCLUDED"))
        try await value(app.staticTexts["reader.dirty"], equal: "Unchanged")
        try files.checkOriginals()
    }

    func testExportPNGUsesExplicitDPIAndActualSelectedPagePixels() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("source.pdf"), app, pages: 3)
        try await click(app.buttons["Export…"], "Missing T053 public Export entry")
        try await choice("Export Format", "PNG", app)
        try await field(app.textFields["Page Range"], "3"); try await field(app.textFields["DPI"], "144")
        try await choice("Color Profile", "sRGB", app); try await choice("Background", "White", app)
        try await click(app.buttons["Export"])
        let output = files.url("third.png"); try await outputPanel(output, app)
        try await acceptFidelityReview(app, output: output)
        try await value(app.staticTexts["conversion.status"], equal: "Export complete")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, 1224); XCTAssertEqual(image.height, 1584)
        let actual = try T053UIReadback.rgba(image)
        let expected = try T053UIReadback.render(Data(contentsOf: files.url("source.pdf")), page: 3)
        XCTAssertEqual(actual, expected, "Actual exported page 3 pixels; input is only the reference")
        try files.checkOriginals()
    }

    func testCancelNativeExportPanelPublishesNothing() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("source.pdf"), app, pages: 3)
        try await click(app.buttons["Export…"], "Missing T053 public Export entry")
        try await choice("Export Format", "Text", app); try await field(app.textFields["Page Range"], "1")
        try await click(app.buttons["Export"])
        let sheet = try panel(app)
        try await click(sheet.buttons["Cancel"])
        try await value(app.staticTexts["conversion.status"], equal: "Export cancelled")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.root.path).sorted(), files.originals.keys.sorted())
        try await value(app.staticTexts["reader.dirty"], equal: "Unchanged")
        try files.checkOriginals()
    }

    func testEscapeDeclinesExportReviewWithoutPublishing() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("source.pdf"), app, pages: 3)
        try await click(app.buttons["Export…"])
        try await choice("Export Format", "Text", app)
        try await field(app.textFields["Page Range"], "1")
        try await click(app.buttons["Export"])
        let output = files.url("declined.txt")
        try await outputPanel(output, app)
        let accept = app.sheets.buttons["Save Anyway"].firstMatch
        guard accept.waitForExistence(timeout: 30) else {
            XCTFail("Fidelity review sheet did not open"); throw Gate.missing("Fidelity review sheet")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        app.typeKey(.escape, modifierFlags: [])
        try await value(app.staticTexts["conversion.status"], equal: "Export review declined. Nothing was saved.")
        XCTAssertFalse(accept.exists)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        try await value(app.staticTexts["reader.dirty"], equal: "Unchanged")
        try files.checkOriginals()
    }

    func testUncertifiedOCRLanguageDisablesRun() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("scan.pdf"), app, pages: 3)
        try await click(app.buttons["OCR…"])
        try await choice("OCR Mode", "Editable", app)
        try await choice("Recognition Language", "English (United States)", app)
        try await field(app.textFields["Page Range"], "1")
        try require(app.staticTexts["Certified for this mode: None"], "Empty certification is disclosed")
        try require(app.buttons["Run OCR"], "Run OCR remains visible")
        XCTAssertFalse(app.buttons["Run OCR"].isEnabled)
        try await value(app.staticTexts["reader.dirty"], equal: "Unchanged")
        try files.checkOriginals()
    }

    func testSearchableOCRSelectedScanPreservesRasterAndUnselectedPages() async throws {
        let files = try fixture(), app = try launch(); defer { app.terminate() }
        try await open(files.url("scan.pdf"), app, pages: 3)
        try await ocr("Searchable", app)
        let output = files.url("searchable-copy.pdf"); try await save(output, app)
        let doc = try readPDF(output, pages: 3), bytes = try Data(contentsOf: output)
        let found = try T053UIReadback.exactExtractedPhrases(doc)
        XCTAssertGreaterThanOrEqual(found.count, 19, "Exact 19/20 en-US controlled phrases; no language certification")
        try T053UIReadback.alignedPhrases(doc, found: found)
        XCTAssertEqual(try T053UIReadback.render(bytes, page: 1),
                       try T053UIReadback.render(files.originals["scan.pdf"]!, page: 1), "Searchable adds no visible scan changes")
        try checkUnselectedScan(files, bytes)
        try files.checkOriginals()
    }

    func testEditableOCRVisibleGlyphEditAndExtractionAreIndependentlySaved() async throws {
        let files = try fixture(needsFont: true), app = try launch(); defer { app.terminate() }
        try await open(files.url("scan.pdf"), app, pages: 3)
        try await ocr("Editable", app)
        let reconstructed = files.url("editable-copy.pdf"); try await save(reconstructed, app)
        let before = try Data(contentsOf: reconstructed)
        _ = try readPDF(reconstructed, pages: 3)
        // Prove the recognized baseline BEFORE attempting an edit. A failed OCR
        // cannot be reported as an editing/visible-glyph regression.
        let recognized = try T053UIReadback.recognizedBaseline(before)
        try checkUnselectedScan(files, before)
        app.typeKey("w", modifierFlags: .command)
        try await open(reconstructed, app, pages: 3)
        try await click(app.buttons["Edit Text"])
        try await field(app.textFields["Hit X"], "110"); try await field(app.textFields["Hit Y"], "705")
        try await click(app.buttons["Select at Coordinates"])
        try await value(app.textFields["Text Content"], equal: "Amber marker 00")
        try await field(app.textFields["Text Content"], "Amber marker 99")
        try await click(app.buttons["Choose TrueType Font…"]); try await chooseInput(files.url("font.ttf"), app)
        for (name, value) in [("X", "95"), ("Y", "694"), ("Width", "300"), ("Height", "26")] {
            try await field(app.textFields[name], value)
        }
        try await click(app.buttons["Preview Text Edit"]); try await click(app.buttons["Accept Text Preview"])
        let output = files.url("edited-copy.pdf"); try await save(output, app)
        let after = try Data(contentsOf: output)
        let extracted = try XCTUnwrap(try readPDF(output, pages: 3).page(at: 0)?.string)
        let lines = extracted.components(separatedBy: .newlines)
        XCTAssertEqual(lines.filter { T053UIReadback.exact($0, "Amber marker 99") }.count, 1)
        XCTAssertFalse(lines.contains { T053UIReadback.exact($0, "Amber marker 00") })
        for phrase in recognized where phrase != "Amber marker 00" { XCTAssertEqual(lines.filter { T053UIReadback.exact($0, phrase) }.count, 1) }
        // Independent render -> Vision reads VISIBLE GLYPHS, separately from
        // PDFKit extraction. No expectation words are passed to Vision.
        let visible = try T053UIReadback.visibleLines(after)
        XCTAssertEqual(visible.filter { T053UIReadback.exact($0, "Amber marker 99") }.count, 1)
        XCTAssertFalse(visible.contains { T053UIReadback.exact($0, "Amber marker 00") })
        try T053UIReadback.outsideEditUnchanged(before, after)
        try checkUnselectedScan(files, after)
        XCTAssertEqual(try Data(contentsOf: reconstructed), before, "Editing the reopened copy must save another new copy")
        try files.checkOriginals()
    }

    // MARK: Existing native harness conventions, with fail-and-throw fences.
    private enum Gate: Error { case missing(String), value, launch }
    private func fixture(needsFont: Bool = false) throws -> T053UIFiles {
        let files = try T053UIFiles.make(needsFont: needsFont)
        addTeardownBlock { try files.finish() } // Also checks sources after early gate failures.
        return files
    }
    private func launch() throws -> XCUIApplication {
        let app = XCUIApplication(); app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch(); app.activate()
        let ready = app.wait(for: .runningForeground, timeout: 5)
        XCTAssertTrue(ready, "Ordinary app launch")
        guard ready else { app.terminate(); throw Gate.launch }; return app
    }
    private func require(_ element: XCUIElement, _ message: String) throws {
        let found = element.exists || element.waitForExistence(timeout: 3)
        XCTAssertTrue(found, message)
        guard found else { throw Gate.missing(message) }
    }
    private func click(_ element: XCUIElement, _ message: String = "Required native T053 control") async throws {
        try require(element, message)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: element)
        let result = await XCTWaiter.fulfillment(of: [ready], timeout: 3)
        XCTAssertEqual(result, .completed, message)
        guard result == .completed else { throw Gate.missing(message) }; element.click()
    }
    private func value(_ element: XCUIElement, equal: String? = nil, containing: String? = nil, timeout: TimeInterval = 12) async throws {
        try require(element, "Required native value")
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard element.exists, let text = element.value as? String else { return false }
            return equal.map { text == $0 } ?? containing.map { text.contains($0) } ?? false
        }, object: element)
        let result = await XCTWaiter.fulfillment(of: [expectation], timeout: timeout)
        XCTAssertEqual(result, .completed, "Expected \(equal ?? containing ?? "value"), actual \(String(describing: element.value))")
        guard result == .completed else { throw Gate.value }
    }
    private func field(_ element: XCUIElement, _ text: String) async throws {
        try await click(element); element.typeKey("a", modifierFlags: .command); element.typeKey(.delete, modifierFlags: [])
        element.typeText(text); element.typeKey(.tab, modifierFlags: [])
        try await value(element, equal: text)
    }
    private func choice(_ label: String, _ item: String, _ app: XCUIApplication) async throws {
        let picker = app.popUpButtons[label]; try await click(picker)
        let nested = picker.menuItems[item].firstMatch
        let options = app.menuItems.matching(NSPredicate(format: "label == %@ AND identifier != %@", item, "makeKeyAndOrderFront:"))
        try await click(nested.exists ? nested : options.firstMatch); try await value(picker, equal: item)
    }
    private func panel(_ app: XCUIApplication) throws -> XCUIElement {
        if app.sheets.firstMatch.waitForExistence(timeout: 3) { return app.sheets.firstMatch }
        if app.dialogs.firstMatch.waitForExistence(timeout: 2) { return app.dialogs.firstMatch }
        try require(app.sheets.firstMatch, "Real native Open/Save panel"); return app.sheets.firstMatch
    }
    private func goTo(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("g", modifierFlags: [.command, .shift])
        let sheets = app.descendants(matching: .sheet).matching(identifier: "GoToWindow")
        try require(sheets.firstMatch, "Native Go to Folder")
        let path = app.descendants(matching: .textField).matching(identifier: "PathTextField").firstMatch
        try require(path, "Native path field")
        path.typeKey("a", modifierFlags: .command); path.typeKey(.delete, modifierFlags: [])
        path.typeText(url.path); try await value(path, equal: url.path)
        path.typeKey(.return, modifierFlags: [])
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in sheets.count == 0 }, object: app)
        let result = await XCTWaiter.fulfillment(of: [gone], timeout: 10)
        XCTAssertEqual(result, .completed); guard result == .completed else { throw Gate.value }
    }
    private func chooseInput(_ url: URL, _ app: XCUIApplication) async throws {
        let sheet = try panel(app); try await goTo(url, app)
        try require(sheet.buttons["Open"], "Native Open confirmation"); sheet.buttons["Open"].click()
    }
    private func open(_ url: URL, _ app: XCUIApplication, pages: Int) async throws {
        app.typeKey("o", modifierFlags: .command); try await chooseInput(url, app)
        try await value(app.staticTexts["reader.pageCount"], equal: String(pages))
        try await value(app.staticTexts["reader.status"], equal: "Page displayed")
    }
    private func addInput(_ url: URL, _ app: XCUIApplication) async throws {
        try await click(app.buttons["Add Files…"]); try await chooseInput(url, app)
    }
    private func outputPanel(_ url: URL, _ app: XCUIApplication) async throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Output must not exist before product publication")
        let sheet = try panel(app); try await goTo(url.deletingLastPathComponent(), app)
        try await field(sheet.textFields["saveAsNameTextField"], url.lastPathComponent)
        try await click(sheet.buttons["Save"])
    }
    /// T066 explicit fidelity consent: nothing is published while the review is open.
    private func acceptFidelityReview(_ app: XCUIApplication, output: URL) async throws {
        let accept = app.sheets.buttons["Save Anyway"].firstMatch
        let shown = accept.waitForExistence(timeout: 30)
        XCTAssertTrue(shown, "Fidelity review sheet"); guard shown else { throw Gate.missing("Fidelity review sheet") }
        XCTAssertTrue(app.sheets.staticTexts["Review conversion fidelity"].exists, "Review title")
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path), "No output before fidelity consent")
        try await click(accept)
    }
    private func save(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("s", modifierFlags: [.command, .shift]); try await outputPanel(url, app)
        try await value(app.staticTexts["reader.saveStatus"], equal: "Saved copy")
    }
    private func ocr(_ mode: String, _ app: XCUIApplication) async throws {
        try await click(app.buttons["OCR…"], "Missing T053 public OCR entry")
        try await choice("OCR Mode", mode, app); try await choice("Recognition Language", "English (United States)", app)
        try await field(app.textFields["Page Range"], "1")
        try await click(app.buttons["Run OCR"])
        if mode == "Editable" {
            let accept = app.sheets.buttons["Accept and Run OCR"].firstMatch
            guard accept.waitForExistence(timeout: 105) else { throw Gate.missing("Editable OCR loss disclosure") }
            try await click(accept)
        }
        try await value(app.staticTexts["ocr.status"], equal: "OCR complete", timeout: 105)
        // Finite wait includes cold recognition. No prewarm or retry. This UI
        // wait does not change/requalify the existing worker deadline policy.
    }
    private func readPDF(_ url: URL, pages: Int) throws -> PDFDocument {
        let bytes = try Data(contentsOf: url), doc = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertEqual(doc.pageCount, pages); XCTAssertFalse(doc.isLocked)
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = "T053-actual-output-" + url.lastPathComponent; attachment.lifetime = .keepAlways; add(attachment)
        guard doc.pageCount == pages else { throw Gate.value }; return doc
    }
    private func checkUnselectedScan(_ files: T053UIFiles, _ output: Data) throws {
        let source = files.originals["scan.pdf"]!, doc = try XCTUnwrap(PDFDocument(data: output))
        XCTAssertTrue(doc.page(at: 1)?.string?.isEmpty != false, "Unselected scan stays image-only")
        XCTAssertEqual(doc.page(at: 2)?.string, PDFDocument(data: source)?.page(at: 2)?.string)
        for page in [2, 3] { XCTAssertEqual(try T053UIReadback.render(output, page: page), try T053UIReadback.render(source, page: page)) }
    }
}

private nonisolated struct T053UIFiles: Sendable {
    let root: URL
    let originals: [String: Data]
    static let phrases = (0..<20).map { String(format: "Amber marker %02d", $0) }
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }
    static func make(needsFont: Bool) throws -> Self {
        let physical = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil)); defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true).appendingPathComponent("T053-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let pages = ["T053_FIRST", "T053_EXCLUDED", "T053_THIRD"].map {
                T046PageFixtures.Page(label: $0, width: 612, height: 792, crop: [0, 0, 612, 792], rotation: 0, canaryWidth: 20)
            }
            var originals = ["source.pdf": T046PageFixtures.pdf(pages), "input.txt": Data("T053_CREATED_TEXT".utf8), "scan.pdf": try scan()]
            if needsFont {
                // Explicit known system-font input, no directory scan. Font
                // prerequisites cannot block unrelated public Open/entry tests.
                let font = CTFontCreateWithName("AndaleMono" as CFString, 16, nil)
                let fontURL = try XCTUnwrap(CTFontCopyAttribute(font, kCTFontURLAttribute) as? URL)
                guard CTFontCopyPostScriptName(font) as String == "AndaleMono", fontURL.pathExtension.lowercased() == "ttf" else {
                    throw FixtureError.fontUnavailable
                }
                originals["font.ttf"] = try Data(contentsOf: fontURL)
            }
            for (name, bytes) in originals { try bytes.write(to: root.appendingPathComponent(name), options: .withoutOverwriting) }
            return Self(root: root, originals: originals)
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    func checkOriginals() throws {
        for (name, bytes) in originals {
            let actual = try Data(contentsOf: url(name))
            XCTAssertEqual(actual, bytes, "Selected source unchanged: " + name)
            guard actual == bytes else { throw FixtureError.changedSource(name) }
        }
    }
    func finish() throws { try checkOriginals(); try FileManager.default.removeItem(at: root) }
    enum FixtureError: Error { case fontUnavailable, changedSource(String) }
    private static func scan() throws -> Data {
        let data = NSMutableData(); var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        let attributes = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 16, nil),
                          kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
        for page in 0..<3 {
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8, bytesPerRow: 4896,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            bitmap.setFillColor(CGColor(gray: 1, alpha: 1)); bitmap.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584)); bitmap.scaleBy(x: 2, y: 2)
            pdf.beginPDFPage(nil)
            let context = page == 2 ? pdf : bitmap
            let lines = page == 0 ? phrases : [page == 1 ? "Unselected scan 271828" : "Already digital 314159"]
            for (index, text) in lines.enumerated() {
                context.textPosition = CGPoint(x: 100, y: 700 - index * 24)
                CTLineDraw(CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes)), context)
            }
            if page != 2 { pdf.draw(try XCTUnwrap(bitmap.makeImage()), in: media) }
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let bytes = data as Data, doc = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertEqual(doc.pageCount, 3)
        for index in [0, 1] { XCTAssertTrue(doc.page(at: index)?.string?.isEmpty != false, "Real raster-only scan input") }
        XCTAssertTrue(doc.page(at: 2)?.string?.contains("Already digital 314159") == true)
        return bytes
    }
}

/// Independent consumers of saved bytes; they never create a candidate output.
private nonisolated enum T053UIReadback {
    static func exact(_ a: String, _ b: String) -> Bool { Array(a.utf16) == Array(b.utf16) }
    static func exactExtractedPhrases(_ doc: PDFDocument) throws -> [String] {
        let lines = try XCTUnwrap(doc.page(at: 0)?.string).components(separatedBy: .newlines)
        return T053UIFiles.phrases.filter { phrase in
            lines.filter { exact($0, phrase) }.count == 1 && doc.findString(phrase, withOptions: []).count == 1
        }
    }
    static func alignedPhrases(_ doc: PDFDocument, found: [String]) throws {
        let page = try XCTUnwrap(doc.page(at: 0))
        for (index, phrase) in T053UIFiles.phrases.enumerated() where found.contains(phrase) {
            let selection = try XCTUnwrap(doc.findString(phrase, withOptions: []).first)
            let bounds = selection.bounds(for: page)
            let attributes = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 16, nil)] as CFDictionary
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, phrase as CFString, attributes))
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            XCTAssertLessThanOrEqual(abs(bounds.minX - 100), 8)
            XCTAssertLessThanOrEqual(abs(bounds.minY - CGFloat(700 - index * 24)), 8)
            XCTAssertLessThanOrEqual(abs(bounds.width - width), max(8, width * 0.10))
            XCTAssertTrue(bounds.width.isFinite && bounds.height.isFinite && bounds.height > 0)
        }
    }
    static func render(_ bytes: Data, page: Int) throws -> Data { try rgba(image(bytes, page: page)) }
    static func image(_ bytes: Data, page: Int) throws -> CGImage {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), doc = try XCTUnwrap(CGPDFDocument(provider))
        let source = try XCTUnwrap(doc.page(at: page))
        let context = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8, bytesPerRow: 4896,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
        context.scaleBy(x: 2, y: 2); context.drawPDFPage(source)
        return try XCTUnwrap(context.makeImage())
    }
    static func rgba(_ image: CGImage) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Data(bytes: try XCTUnwrap(context.data), count: image.width * image.height * 4)
    }
    static func visibleLines(_ bytes: Data) throws -> [String] {
        let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]; request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: image(bytes, page: 1), options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
    static func recognizedBaseline(_ bytes: Data) throws -> [String] {
        let doc = try XCTUnwrap(PDFDocument(data: bytes)), text = try XCTUnwrap(doc.page(at: 0)?.string)
        let hits = try exactExtractedPhrases(doc)
        XCTAssertGreaterThanOrEqual(hits.count, 19)
        let hasFirst = text.components(separatedBy: .newlines).contains { exact($0, "Amber marker 00") }
        XCTAssertTrue(hasFirst)
        let visible = try visibleLines(bytes)
        let visibleHits = T053UIFiles.phrases.filter { phrase in visible.contains { exact($0, phrase) } }.count
        XCTAssertGreaterThanOrEqual(visibleHits, 19)
        let visibleFirst = visible.contains { exact($0, "Amber marker 00") }
        XCTAssertTrue(visibleFirst)
        // XCT assertions alone do not fence downstream work: throw as well.
        guard hits.count >= 19, hasFirst, visibleFirst, visibleHits >= 19 else { throw ReadbackError.baseline }
        try alignedPhrases(doc, found: hits)
        return hits
    }
    static func outsideEditUnchanged(_ before: Data, _ after: Data) throws {
        let a = try render(before, page: 1), b = try render(after, page: 1)
        // Draw a request-derived PDF-space mask through the SAME 2x CTM as the
        // independent renderer, avoiding assumptions about bitmap row order.
        // y694...724 excludes the neighboring line01 glyphs (baseline676).
        let mask = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8,
            bytesPerRow: 1224, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        mask.setFillColor(CGColor(gray: 0, alpha: 1)); mask.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
        mask.scaleBy(x: 2, y: 2); mask.setFillColor(CGColor(gray: 1, alpha: 1))
        mask.fill(CGRect(x: 88, y: 694, width: 350, height: 30))
        let covered = try XCTUnwrap(mask.data).assumingMemoryBound(to: UInt8.self)
        var outsideDifferences = 0, insideDifferences = 0
        for y in 0..<1584 { for x in 0..<1224 {
            let offset = (y * 1224 + x) * 4
            if a[offset..<(offset + 4)] != b[offset..<(offset + 4)] {
                if covered[y * mask.bytesPerRow + x] != 0 { insideDifferences += 1 } else { outsideDifferences += 1 }
            }
        } }
        XCTAssertEqual(outsideDifferences, 0, "Unselected visible content unchanged")
        XCTAssertGreaterThan(insideDifferences, 0, "Visible glyph edit must change actual pixels")
    }
    enum ReadbackError: Error { case baseline }
}
