import AppKit
import CoreGraphics
import Darwin
import Foundation
import PDFKit
import XCTest

/// T039 source-only UI contracts. Review controls below are proposed T044
/// acceptance labels, not observed shipping UI. No launch-file injection.
@MainActor final class ReviewWorkflowTests: XCTestCase {
    func testSavedAppearanceAndExportOracleCalibrationWithoutLaunchingApp() async throws {
        try await T039CorrectionOracle.calibrate()
    }

    func testNativeMarkupUndoRedoCollisionSaveCopyAndReopen() async throws {
        let f = try await fixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app) // shared terminal gate U-REVIEW
        for name in ["Highlight", "Underline", "Squiggle", "Strikeout"] {
            try await choice("Review Tool", name, app)
            try await fields([("X", "40"), ("Y", "180"), ("Width", "100"), ("Height", "20"),
                              ("Author", "Synthetic reviewer"), ("Comment", "T039 " + name),
                              ("Red", "1"), ("Green", "0"), ("Blue", "0"), ("Opacity", "1")], app)
            try await click(app.buttons["Apply Annotation"])
            try await value(app.staticTexts["review.status"], "Annotation committed")
        }
        try await value(app.staticTexts["review.annotationCount"], "8")
        try await click(app.buttons["Undo"])
        try await value(app.staticTexts["review.annotationCount"], "7")
        try await click(app.buttons["Redo"])
        try await value(app.staticTexts["review.annotationCount"], "8")
        try await collision(f.url("collision.pdf"), app)
        try await save(f.url("markup-copy.pdf"), app)
        try await f.checkMarkupCopy("markup-copy.pdf")
        app.typeKey("w", modifierFlags: .command)
        try await open(f.url("markup-copy.pdf"), app)
        try await firstReadable(app)
        try await selectSecondPage(app)
        try await click(app.buttons["Review"])
        try await value(app.staticTexts["review.annotationCount"], "8")
        try await f.checkMarkupCopy("markup-copy.pdf")
    }

    func testNativeDrawingFamiliesAndInkOnlyErasingPreserveThreadAndPageContent() async throws {
        let f = try await fixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        for name in ["Note", "Free Text", "Text Box", "Callout", "Ink", "Line", "Arrow", "Rectangle", "Ellipse", "Polygon", "Polyline"] {
            try await choice("Review Tool", name, app)
            try await fields([("X", "40"), ("Y", "40"), ("Width", "100"), ("Height", "40"),
                              ("Author", "Synthetic reviewer"), ("Comment", "T039 " + name),
                              ("Red", "1"), ("Green", "0"), ("Blue", "0"), ("Stroke Width", "2")], app)
            if ["Ink", "Line", "Arrow", "Polygon", "Polyline", "Callout"].contains(name) {
                try await fields([("Points", "40,40;140,40;140,80")], app)
            }
            try await click(app.buttons["Apply Annotation"])
            try await value(app.staticTexts["review.status"], "Annotation committed")
        }
        try await save(f.url("drawing-before-erase.pdf"), app)
        try await f.checkDrawingCopy("drawing-before-erase.pdf")
        // Select the existing Ink explicitly. Erasing crosses the same page's
        // text/vector canaries; it must not become arbitrary content deletion.
        try await choice("Review Tool", "Eraser", app)
        try await click(app.buttons["review.annotation.ink"])
        try await fields([("Points", "40,100;80,120;140,100"), ("Eraser Radius", "3")], app)
        try await click(app.buttons["Erase Selected Ink"])
        try await value(app.staticTexts["review.status"], "Ink edit committed")
        try await click(app.buttons["Undo"])
        try await save(f.url("drawing-undo.pdf"), app)
        try await f.checkSameAnnotations("drawing-before-erase.pdf", "drawing-undo.pdf")
        try await click(app.buttons["Redo"])
        try await save(f.url("drawing-erased.pdf"), app)
        try await f.checkInkOnlyChange(before: "drawing-before-erase.pdf", after: "drawing-erased.pdf")
    }

    func testNativeExistingThreadFilterHideDeleteAndDeterministicExports() async throws {
        let f = try await fixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app, source: "invisible-import.pdf")
        try await click(app.buttons["Comments"])
        try await fields([("Find Comments", "retained"), ("Filter Author", "Synthetic reviewer")], app)
        // Deliberately exclude empty-content Ink and the different-author unknown
        // import. Export the complete three-entry filtered inventory, hidden included.
        try await choice("Comment Visibility", "All (including hidden)", app)
        try await choice("Sort Comments", "Page, Y ascending, X ascending, ID", app)
        try await value(app.staticTexts["review.commentCount"], "3")
        try await click(app.buttons["review.annotation.thread-root"])
        try await click(app.buttons["Hide Selected Comment"])
        try await value(app.staticTexts["review.status"], "Comment hidden")
        try await save(f.url("thread-hidden.pdf"), app)
        try await f.checkThreadVisibility("thread-hidden.pdf", hidden: true)
        try await fields([("Find Comments", "no such owned comment")], app)
        try await value(app.staticTexts["review.commentCount"], "0")
        try await fields([("Find Comments", "retained")], app)
        try await value(app.staticTexts["review.commentCount"], "3")
        XCTAssertFalse(app.buttons["Reply"].exists, "New reply authoring remains deferred")
        try await choice("Export Scope", "Filtered comments including hidden", app)
        try await choice("Comment List Format", "TSV", app)
        for (button, name) in [("Export Comment List…", "comments-a.txt"), ("Export Comment List…", "comments-b.txt"),
                               ("Export PDF Notes…", "notes.pdf")] {
            try await click(app.buttons[button]); try await outputPanel(f.url(name), app)
            try await value(app.staticTexts["review.status"], "Comments exported")
        }
        try await f.checkCommentExports()
        // The saved root and both exports above must STILL represent hidden state.
        try await click(app.buttons["review.annotation.thread-root"])
        try await click(app.buttons["Show Selected Comment"])
        try await value(app.staticTexts["review.status"], "Comment shown")
        try await save(f.url("thread-shown.pdf"), app)
        try await f.checkThreadVisibility("thread-shown.pdf", hidden: false)
        // Delete only a newly authored standalone note; imported reply anchors
        // must remain untouched. No implicit cascade or new reply creation.
        try await choice("Review Tool", "Note", app)
        try await fields([("X", "40"), ("Y", "40"), ("Width", "20"), ("Height", "20"),
                          ("Comment", "T039 delete me"), ("Author", "Synthetic reviewer")], app)
        try await click(app.buttons["Apply Annotation"])
        try await value(app.staticTexts["review.status"], "Annotation committed")
        try await fields([("Find Comments", "T039 delete me")], app)
        try await value(app.staticTexts["review.commentCount"], "1")
        try await click(app.buttons["Select Comment"])
        try await click(app.buttons["Delete Selected Annotation"])
        try await value(app.staticTexts["review.commentCount"], "0")
        try await click(app.buttons["Undo"])
        try await value(app.staticTexts["review.commentCount"], "1")
        try await click(app.buttons["Redo"])
        try await value(app.staticTexts["review.commentCount"], "0")
        try await save(f.url("thread-copy.pdf"), app)
        try await f.checkPreservedCopy("thread-copy.pdf", source: "invisible-import.pdf")
        try await f.checkAbsentContents("thread-copy.pdf", "T039 delete me")
    }

    func testNativeCalibrationStaticAssetsVisualSignatureAndExplicitAttachment() async throws {
        let f = try await fixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        try await choice("Review Tool", "Measurement", app)
        try await fields([("Points Per Unit", "0"), ("Unit", "in")], app)
        try await click(app.buttons["Calibrate"])
        try await value(app.staticTexts["review.error"], "Calibration must be positive and finite.")
        try await value(app.staticTexts["review.annotationCount"], "4")
        try await fields([("Points Per Unit", "72")], app)
        try await click(app.buttons["Calibrate"])
        for (kind, points, expected) in [
            ("Length", "40,40;184,40", "2 in"),
            ("Area", "40,40;184,40;184,112;40,112", "2 in²"),
            ("Perimeter", "40,40;184,40;184,112;40,112", "6 in")
        ] {
            try await choice("Measurement Kind", kind, app)
            try await fields([("Points", points), ("Comment", "T039 " + kind), ("Author", "Synthetic reviewer")], app)
            try await click(app.buttons["Apply Annotation"])
            try await value(app.staticTexts["review.measurement"], expected) // literal numeric oracle
        }
        for (tool, asset) in [("Sticker", "Star"), ("Stamp", "Approved")] {
            try await choice("Review Tool", tool, app)
            try await choice("Bundled Asset", asset, app)
            try await fields([("X", "40"), ("Y", "40"), ("Width", "100"), ("Height", "40"),
                              ("Comment", "T039 " + tool)], app)
            try await click(app.buttons["Apply Annotation"])
            try await value(app.staticTexts["review.status"], "Annotation committed")
        }
        try await choice("Review Tool", "Visual Signature", app)
        try await value(app.staticTexts["review.signatureDisclosure"], "Visual signature — not a certified digital signature")
        for mode in ["Typed", "Drawn"] {
            try await choice("Signature Mode", mode, app)
            if mode == "Typed" { try await fields([("Signer", "Synthetic signer")], app) }
            else { try await fields([("Points", "40,40;80,60;140,40")], app) }
            try await fields([("Comment", "T039 " + mode + " signature")], app)
            try await click(app.buttons["Apply Annotation"])
            try await value(app.staticTexts["review.status"], "Annotation committed")
        }
        try await choice("Review Tool", "Attachment", app)
        try await click(app.buttons["Choose Attachment…"])
        try await chooseInput(f.url("selected-note.txt"), app)
        try await value(app.staticTexts["review.status"], "Selected selected-note.txt")
        try await click(app.buttons["Apply Annotation"])
        try await value(app.staticTexts["review.status"], "Annotation committed")
        try await save(f.url("assets-copy.pdf"), app)
        try await f.checkMeasurementAssetsAndAttachment("assets-copy.pdf")
    }

    private enum Gate: Error { case missingControl, wrongValue, launch }
    private func fixture() async throws -> T039ReviewFixture {
        let f = try await T039ReviewFixture.make()
        addTeardownBlock { try await f.finish() }
        try await f.auditInputs()
        return f
    }
    private func launch() throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch(); app.activate()
        let ready = app.wait(for: .runningForeground, timeout: 5)
        XCTAssertTrue(ready, "U-LAUNCH: ordinary app foreground")
        guard ready else { app.terminate(); throw Gate.launch }
        return app
    }
    private func enterReview(_ f: T039ReviewFixture, _ app: XCUIApplication, source: String = "review.pdf") async throws {
        try await open(f.url(source), app)
        try await firstReadable(app)
        try await selectSecondPage(app)
        // Keep the exact fixture in xcresult even when Review is missing.
        let attachment = XCTAttachment(data: f.originals[source]!, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = "U-READABLE-" + source; attachment.lifetime = .keepAlways; add(attachment)
        try await click(app.buttons["Review"], gate: "U-REVIEW: real Review entry after selected page 2 painted")
    }
    private func firstReadable(_ app: XCUIApplication) async throws {
        try await value(app.staticTexts["reader.pageCount"], "2")
        try await value(app.staticTexts["reader.status"], "Page displayed")
    }
    private func selectSecondPage(_ app: XCUIApplication) async throws {
        try await field(app.textFields["Page"], "2", commit: .return)
        try await value(app.textFields["Page"], "2")
        try await value(app.staticTexts["reader.status"], "Page displayed")
        // Existing production canvas value is derived from the actual adopted
        // worker tile and its ordinal, not just the navigation text field.
        let canvas = app.groups["PDF pages"]
        try require(canvas, "U-PAGE2: production tile canvas")
        let rendered = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let text = canvas.value as? String ?? ""
            return text.contains("Page 2.") && text.contains("T039 anchor text")
        }, object: canvas)
        let result = await XCTWaiter.fulfillment(of: [rendered], timeout: 12)
        XCTAssertEqual(result, .completed, "U-PAGE2: actual rotated/cropped worker tile")
        guard result == .completed else { throw Gate.wrongValue }
        let paint = XCTAttachment(screenshot: app.scrollViews["reader.pdf"].screenshot())
        paint.name = "U-PAGE2-rendered-before-Review"; paint.lifetime = .keepAlways; add(paint)
    }
    private func require(_ element: XCUIElement, _ gate: String) throws {
        let exists = element.exists || element.waitForExistence(timeout: 3)
        XCTAssertTrue(exists, gate)
        guard exists else { throw Gate.missingControl }
    }
    private func click(_ element: XCUIElement, gate: String = "Required native review control") async throws {
        try require(element, gate)
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: element)
        let ready = await XCTWaiter.fulfillment(of: [condition], timeout: 3)
        XCTAssertEqual(ready, .completed, gate)
        guard ready == .completed else { throw Gate.missingControl }
        element.click()
    }
    private func value(_ element: XCUIElement, _ expected: String) async throws {
        try require(element, "Required value: " + expected)
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && element.value as? String == expected
        }, object: element)
        let result = await XCTWaiter.fulfillment(of: [condition], timeout: 12)
        XCTAssertEqual(result, .completed, "Expected: \(expected); actual: \(String(describing: element.value))")
        guard result == .completed else { throw Gate.wrongValue }
    }
    private func field(_ element: XCUIElement, _ text: String, commit: XCUIKeyboardKey = .tab) async throws {
        try await click(element); element.typeKey("a", modifierFlags: .command)
        element.typeKey(.delete, modifierFlags: []); element.typeText(text)
        element.typeKey(commit, modifierFlags: [])
    }
    private func fields(_ values: [(String, String)], _ app: XCUIApplication) async throws {
        for (label, text) in values { try await field(app.textFields[label], text) }
    }
    private func choice(_ label: String, _ item: String, _ app: XCUIApplication) async throws {
        try await click(app.popUpButtons[label]); try await click(app.menuItems[item].firstMatch)
        try await value(app.popUpButtons[label], item)
    }
    private func panel(_ app: XCUIApplication) throws -> XCUIElement {
        if app.sheets.firstMatch.waitForExistence(timeout: 2) { return app.sheets.firstMatch }
        let dialog = app.dialogs.firstMatch
        try require(dialog, "Native Open/Save panel"); return dialog
    }
    private func goTo(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("g", modifierFlags: [.command, .shift])
        let path = app.descendants(matching: .textField).matching(identifier: "PathTextField").firstMatch
        try require(path, "U-OPEN: native Go to Folder path")
        // Cmd-Shift-G focuses this native field. Select-all plus paste replaces
        // its candidate without another click/delete/empty-value round trip.
        path.typeKey("a", modifierFlags: .command)
        // Same bounded native paste as existing UI helpers. Never read the user's
        // clipboard; clear our value only if nobody has replaced it meanwhile.
        let pasteboard = NSPasteboard.general; pasteboard.clearContents()
        let written = pasteboard.setString(url.path, forType: .string)
        XCTAssertTrue(written); guard written else { throw Gate.wrongValue }
        let change = pasteboard.changeCount
        defer { if pasteboard.changeCount == change { pasteboard.clearContents() } }
        path.typeKey("v", modifierFlags: .command)
        try await value(path, url.path); path.typeKey(.return, modifierFlags: [])
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: path)
        let result = await XCTWaiter.fulfillment(of: [gone], timeout: 10)
        XCTAssertEqual(result, .completed); guard result == .completed else { throw Gate.wrongValue }
    }
    private func open(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("o", modifierFlags: .command); try await chooseInput(url, app)
    }
    private func chooseInput(_ url: URL, _ app: XCUIApplication) async throws {
        let sheet = try panel(app); try await goTo(url, app)
        let confirm = sheet.buttons["Open"]
        try require(confirm, "U-OPEN: native selected-file confirmation")
        // Match the existing reader/editor panel helper: macOS can report this
        // native OK button as non-hittable even though a real XCTest click works.
        // No private selector, programmatic panel approval or file injection.
        confirm.click()
    }
    private func outputPanel(_ url: URL, _ app: XCUIApplication) async throws {
        let sheet = try panel(app); try await goTo(url.deletingLastPathComponent(), app)
        try await field(sheet.textFields["saveAsNameTextField"], url.lastPathComponent)
        try await value(sheet.textFields["saveAsNameTextField"], url.lastPathComponent)
        try await click(sheet.buttons["Save"])
    }
    private func save(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("s", modifierFlags: [.command, .shift]); try await outputPanel(url, app)
        try await value(app.staticTexts["reader.saveStatus"], "Saved copy")
    }
    private func collision(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("s", modifierFlags: [.command, .shift])
        let sheet = try panel(app); try await goTo(url.deletingLastPathComponent(), app)
        try await field(sheet.textFields["saveAsNameTextField"], url.lastPathComponent)
        try await value(sheet.staticTexts["reader.error"], "A file already uses that name. Choose another name for the new copy.")
        try await click(sheet.buttons["Save"])
        XCTAssertFalse(app.buttons["Replace"].exists)
        try await click(sheet.buttons["Cancel"])
    }
}

// The common fixture body is copied verbatim from ReviewTests.swift below.
// Identical fixture/oracle body in unit and UI test targets; never production.
nonisolated struct T039ReviewFixture: Sendable {
    let root: URL
    let originals: [String: Data]
    enum Failure: Error { case fixture, changedOriginal, preservation }
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }

    @concurrent static func make() async throws -> Self {
        guard let physical = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw Failure.fixture }
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent("T039-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let files = ["review.pdf": pdf(), "invisible-import.pdf": pdf(importFlags: 1),
                "unsupported.pdf": pdf(importFlags: 4), "collision.pdf": pdf(),
                "selected-note.txt": Data("T039 explicitly selected inert attachment\n".utf8)]
            for (name, data) in files { try data.write(to: root.appendingPathComponent(name), options: .withoutOverwriting) }
            return Self(root: root, originals: files)
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    @concurrent func read(_ name: String) async throws -> Data { try Data(contentsOf: url(name)) }
    @concurrent func auditInputs() async throws {
        try Self.requireInput(originals["review.pdf"]!, imported: false)
        try Self.requireInput(originals["invisible-import.pdf"]!, imported: true)
        // The visible unknown/no-AP negative must remain a real imported object.
        let evidence = try Self.inspect(originals["unsupported.pdf"]!)
        guard evidence["imported"]?["Subtype"] == "T039Unknown",
              evidence["imported"]?["F"] == "4", evidence["imported"]?["AP"] == nil else { throw Failure.fixture }
    }
    @concurrent func rejectsMutation(_ old: String, _ new: String) async throws -> Bool {
        // Rebuild xref/lengths; never calibrate loss with accidentally malformed PDFs.
        let bytes = Self.pdf(replacing: (old, new))
        do { try Self.requireInput(bytes, imported: false); return false }
        catch { return true }
    }
    @concurrent func checkPreservedCopy(_ name: String, source: String) async throws {
        let bytes = try Data(contentsOf: url(name)), before = originals[source]!
        guard try Self.inspect(bytes) == Self.inspect(before) else { throw Failure.preservation }
        try Self.requireInput(bytes, imported: source == "invisible-import.pdf")
    }
    @concurrent func finish() async throws {
        var failure: (any Error)?
        for (name, expected) in originals {
            do { guard try Data(contentsOf: url(name)) == expected else { throw Failure.changedOriginal } }
            catch { failure = error }
        }
        do { try FileManager.default.removeItem(at: root) } catch { failure = error }
        if let failure { throw failure }
    }

    /// Literal classic-xref PDFs; no PDFKit writer defaults or external assets.
    static func pdf(importFlags: Int? = nil, replacing: (String, String)? = nil) -> Data {
        let yellow = "q\n1 1 0 rg\n0 0 100 20 re f\nQ\n"
        let ink = "q\n0 0 1 RG\n2 w\n0 0 m 40 20 l 100 0 l S\n0 20 m 100 40 l S\nQ\n"
        let note = "q\n0 1 1 rg\n0 0 20 20 re f\nQ\n"
        func form(_ payload: String, _ box: String) -> String {
            stream(payload, extra: "/Type /XObject /Subtype /Form /FormType 1 /BBox [\(box)] /Matrix [1 0 0 1 0 0] /Resources << >>")
        }
        let metadata = "/T (Synthetic reviewer) /M (D:20261115090000Z) /CreationDate (D:20261115080000Z) /F 4"
        var values = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [10 20 290 380] /Rotate 90 /Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R /Annots [8 0 R 9 0 R 10 0 R 11 0 R\(importFlags == nil ? "" : " 16 0 R")] >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            stream("BT /F1 14 Tf 30 330 Td (T039 untouched page) Tj ET\n"),
            stream("BT /F1 14 Tf 40 190 Td (T039 anchor text) Tj ET\n0 0 0 rg 220 60 20 20 re f\n"),
            "<< /Type /Annot /Subtype /Highlight /P 4 0 R /NM (markup) /Rect [40 180 140 200] /QuadPoints [40 200 140 200 40 180 140 180] /C [1 1 0] /Contents (retained highlight) \(metadata) /AP << /N 12 0 R >> >>",
            "<< /Type /Annot /Subtype /Ink /P 4 0 R /NM (ink) /Rect [40 100 140 140] /InkList [[40 100 80 120 140 100] [40 120 140 140]] /C [0 0 1] /BS << /W 2 /S /S >> \(metadata) /AP << /N 13 0 R >> >>",
            "<< /Type /Annot /Subtype /Text /P 4 0 R /NM (thread-root) /Rect [160 240 180 260] /Contents (retained root) \(metadata) /AP << /N 14 0 R >> >>",
            "<< /Type /Annot /Subtype /Text /P 4 0 R /NM (thread-reply) /Rect [190 240 210 260] /IRT 10 0 R /RT /R /Contents (retained reply) \(metadata) /AP << /N 15 0 R >> >>",
            form(yellow, "0 0 100 20"), form(ink, "0 0 100 40"), form(note, "0 0 20 20"), form(note, "0 0 20 20")
        ]
        if let importFlags {
            values.append("<< /Type /Annot /Subtype /T039Unknown /P 4 0 R /NM (imported) /Rect [220 280 240 300] /F \(importFlags) /Contents (unsupported canary) /T (Imported author) >>")
        }
        if let (old, new) = replacing { values = values.map { $0.replacingOccurrences(of: old, with: new) } }
        var data = Data("%PDF-1.4\n".utf8), offsets = [0]
        for (index, value) in values.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n\(value)\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 \(values.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(values.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
    private static func stream(_ payload: String, extra: String = "") -> String {
        "<< /Length \(payload.utf8.count) \(extra) >>\nstream\n\(payload)endstream"
    }

    /// Independent PDFKit geometry/text and CG object/stream inspection. Native
    /// objects remain inside the caller's concurrent helper; only values escape.
    static func requireInput(_ bytes: Data, imported: Bool) throws {
        guard let doc = PDFDocument(data: bytes), doc.pageCount == 2,
              doc.page(at: 0)?.string?.contains("T039 untouched page") == true,
              let p = doc.page(at: 1), p.rotation == 90,
              p.bounds(for: .cropBox) == CGRect(x: 10, y: 20, width: 280, height: 360),
              p.annotations.count == (imported ? 5 : 4) else { throw Failure.fixture }
        let e = try inspect(bytes)
        guard e["page"]?["crop"] == "10,20,290,380", e["page"]?["rotate"] == "90",
              e["markup"]?["QuadPoints"] == "40,200,140,200,40,180,140,180",
              e["markup"]?["AP"] == "q\n1 1 0 rg\n0 0 100 20 re f\nQ\n",
              e["markup"]?["BBox"] == "0,0,100,20",
              e["ink"]?["InkList"] == "40,100,80,120,140,100;40,120,140,140",
              e["thread-reply"]?["IRT"] == "thread-root", e["thread-root"]?["IRT"] == nil,
              e["thread-reply"]?["RT"] == "R" else { throw Failure.fixture }
        for id in ["markup", "ink", "thread-root", "thread-reply"] {
            guard e[id]?["T"] == "Synthetic reviewer", e[id]?["M"] == "D:20261115090000Z",
                  e[id]?["CreationDate"] == "D:20261115080000Z", e[id]?["Matrix"] == "1,0,0,1,0,0",
                  e[id]?["Resources"] == "0", e[id]?["AP"]?.isEmpty == false else { throw Failure.fixture }
        }
        if imported {
            guard e["imported"]?["F"] == "1", e["imported"]?["Contents"] == "unsupported canary" else { throw Failure.fixture }
        }
    }

    static func inspect(_ bytes: Data) throws -> [String: [String: String]] {
        guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider),
              pdf.numberOfPages == 2, let page = pdf.page(at: 2), let dictionary = page.dictionary,
              let annotations = array(dictionary, "Annots") else { throw Failure.fixture }
        var result = ["page": ["crop": try numbers(array(dictionary, "CropBox")), "rotate": String(page.rotationAngle),
            "media": "\(page.getBoxRect(.mediaBox))"]]
        for index in 0..<CGPDFArrayGetCount(annotations) {
            var ref: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annotations, index, &ref), let a = ref, let id = string(a, "NM"),
                  result[id] == nil else { throw Failure.fixture }
            var e = [String: String]()
            for key in ["NM", "Contents", "T", "M", "CreationDate"] { e[key] = string(a, key) }
            for key in ["Subtype", "RT"] { e[key] = name(a, key) }
            for key in ["Rect", "QuadPoints", "C", "L", "CL", "Vertices", "RD"] {
                if let value = array(a, key) { e[key] = try numbers(value) }
            }
            if let ends = array(a, "LE") {
                var names = [String]()
                for i in 0..<CGPDFArrayGetCount(ends) {
                    var value: UnsafePointer<CChar>?
                    guard CGPDFArrayGetName(ends, i, &value), let value else { throw Failure.fixture }
                    names.append(String(cString: value))
                }
                e["LE"] = names.joined(separator: ",")
            }
            var border: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(a, "BS", &border), let border {
                var width: CGPDFReal = 0
                if CGPDFDictionaryGetNumber(border, "W", &width) { e["width"] = String(format: "%.12g", Double(width)) }
                e["borderStyle"] = name(border, "S")
            }
            var flags: CGPDFInteger = 0
            if CGPDFDictionaryGetInteger(a, "F", &flags) { e["F"] = String(flags) }
            var parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(a, "IRT", &parent), let parent { e["IRT"] = string(parent, "NM") }
            if let list = array(a, "InkList") {
                var strokes = [String]()
                for i in 0..<CGPDFArrayGetCount(list) {
                    var stroke: CGPDFArrayRef?
                    guard CGPDFArrayGetArray(list, i, &stroke) else { throw Failure.fixture }
                    strokes.append(try numbers(stroke))
                }
                e["InkList"] = strokes.joined(separator: ";")
            }
            var ap: CGPDFDictionaryRef?, normal: CGPDFStreamRef?
            if CGPDFDictionaryGetDictionary(a, "AP", &ap), let ap {
                var format = CGPDFDataFormat.raw
                guard CGPDFDictionaryGetStream(ap, "N", &normal), let normal,
                      let payload = CGPDFStreamCopyData(normal, &format),
                      let d = CGPDFStreamGetDictionary(normal) else { throw Failure.fixture }
                e["AP"] = String(decoding: payload as Data, as: UTF8.self)
                e["BBox"] = try numbers(array(d, "BBox"))
                if let matrix = array(d, "Matrix") { e["Matrix"] = try numbers(matrix) }
                var resources: CGPDFDictionaryRef?
                guard CGPDFDictionaryGetDictionary(d, "Resources", &resources), let resources else { throw Failure.fixture }
                e["Resources"] = String(CGPDFDictionaryGetCount(resources))
            }
            result[id] = e
        }
        return result
    }
    static func array(_ d: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
        var value: CGPDFArrayRef?; key.withCString { _ = CGPDFDictionaryGetArray(d, $0, &value) }; return value
    }
    static func string(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: CGPDFStringRef?
        guard key.withCString({ CGPDFDictionaryGetString(d, $0, &value) }), let value else { return nil }
        return CGPDFStringCopyTextString(value) as String?
    }
    static func name(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard key.withCString({ CGPDFDictionaryGetName(d, $0, &value) }), let value else { return nil }
        return String(cString: value)
    }
    static func numbers(_ array: CGPDFArrayRef?) throws -> String {
        guard let array, CGPDFArrayGetCount(array) <= 64 else { throw Failure.fixture }
        return try (0..<CGPDFArrayGetCount(array)).map { i in
            var value: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, i, &value), value.isFinite else { throw Failure.fixture }
            return String(format: "%.12g", Double(value))
        }.joined(separator: ",")
    }
}

/// Independent saved-output assertions; invoked only after the UI gates succeed.
/// These are finite owned-fixture oracles, not production services/value models.
extension T039ReviewFixture {
    @concurrent func checkMarkupCopy(_ name: String) async throws {
        let bytes = try Data(contentsOf: url(name))
        try requireRetained(bytes)
        let doc = try document(bytes), page = doc.page(at: 1)!
        for (label, subtype) in [("Highlight", "Highlight"), ("Underline", "Underline"),
                                 ("Squiggle", "Squiggly"), ("Strikeout", "StrikeOut")] {
            let matches = page.annotations.filter { $0.contents == "T039 " + label }
            guard matches.count == 1, let a = matches.first, a.type == subtype,
                  a.userName == "Synthetic reviewer", a.bounds == CGRect(x: 40, y: 180, width: 100, height: 20),
                  let quads = a.quadrilateralPoints, quads.count == 4 else { throw Failure.preservation }
            // PDFKit returns quad points relative to annotation bounds.
            let expected = Set(["0,20", "100,20", "0,0", "100,0"])
            let actual = Set(quads.map { String(format: "%.12g,%.12g", $0.pointValue.x, $0.pointValue.y) })
            guard actual == expected else { throw Failure.preservation }
            try T039CorrectionOracle.requireSavedMark(bytes, contents: "T039 " + label,
                region: CGRect(x: 40, y: 180, width: 100, height: 20), kind: label, red: true)
        }
        let evidence = try Self.inspect(bytes)
        guard evidence.values.filter({ $0["Contents"]?.hasPrefix("T039 ") == true && $0["AP"]?.isEmpty == false }).count == 4 else {
            throw Failure.preservation
        }
    }
    @concurrent func checkDrawingCopy(_ name: String) async throws {
        let bytes = try Data(contentsOf: url(name)); try requireRetained(bytes)
        let doc = try document(bytes), page = doc.page(at: 1)!
        for (label, subtype) in [("Note", "Text"), ("Free Text", "FreeText"), ("Text Box", "FreeText"),
            ("Callout", "FreeText"), ("Ink", "Ink"), ("Line", "Line"), ("Arrow", "Line"),
            ("Rectangle", "Square"), ("Ellipse", "Circle"), ("Polygon", "Polygon"), ("Polyline", "PolyLine")] {
            let matches = page.annotations.filter { $0.contents == "T039 " + label }
            guard matches.count == 1, matches.first?.type == subtype,
                  matches.first?.userName == "Synthetic reviewer" else { throw Failure.preservation }
            try T039CorrectionOracle.requireSavedMark(bytes, contents: "T039 " + label,
                region: CGRect(x: 40, y: 40, width: 100, height: 40), kind: label, red: true)
        }
        let e = try Self.inspect(bytes)
        guard e.values.filter({ $0["Contents"]?.hasPrefix("T039 ") == true && $0["AP"]?.isEmpty == false }).count == 11 else {
            throw Failure.preservation
        }
        for (label, key, expected) in [("Callout", "CL", "40,40,140,40,140,80"),
            ("Line", "L", "40,40,140,40"), ("Arrow", "L", "40,40,140,40"),
            ("Polygon", "Vertices", "40,40,140,40,140,80"), ("Polyline", "Vertices", "40,40,140,40,140,80")] {
            guard e.values.first(where: { $0["Contents"] == "T039 " + label })?[key] == expected else { throw Failure.preservation }
        }
        guard let arrow = e.values.first(where: { $0["Contents"] == "T039 Arrow" }),
              arrow["LE"]?.contains("Arrow") == true,
              e.values.first(where: { $0["Contents"] == "T039 Ink" })?["InkList"] == "40,40,140,40,140,80" else { throw Failure.preservation }
    }
    @concurrent func checkSameAnnotations(_ a: String, _ b: String) async throws {
        let first = try Data(contentsOf: url(a)), second = try Data(contentsOf: url(b))
        guard try Self.inspect(first) == Self.inspect(second) else { throw Failure.preservation }
        try requireRetained(second)
    }
    @concurrent func checkInkOnlyChange(before: String, after: String) async throws {
        let a = try Data(contentsOf: url(before)), b = try Data(contentsOf: url(after))
        var left = try Self.inspect(a), right = try Self.inspect(b)
        guard left["ink"] != right["ink"] else { throw Failure.preservation }
        left.removeValue(forKey: "ink"); right.removeValue(forKey: "ink")
        guard left == right else { throw Failure.preservation }
        try requireRetained(b, excluding: ["ink"])
        // Core Graphics page-content rendering excludes annotations. Exact pixels
        // prove erasing did not delete or paint over underlying text/vectors.
        guard try contentPixels(a) == contentPixels(b) else { throw Failure.preservation }
    }
    @concurrent func checkCommentExports() async throws {
        let a = try Data(contentsOf: url("comments-a.txt")), b = try Data(contentsOf: url("comments-b.txt"))
        guard a == b, let list = String(data: a, encoding: .utf8) else { throw Failure.preservation }
        try T039CorrectionOracle.requireInventory(list)
        let notes = try document(Data(contentsOf: url("notes.pdf")))
        guard notes.pageCount > 0, let text = notes.string else { throw Failure.preservation }
        try T039CorrectionOracle.requireNotesInventory(text)
    }
    @concurrent func checkThreadVisibility(_ name: String, hidden: Bool) async throws {
        let bytes = try Data(contentsOf: url(name))
        var expected = try Self.inspect(originals["invisible-import.pdf"]!)
        // PDF Hidden flag is 2; retain Print=4, never use Invisible=1 or delete.
        expected["thread-root"]?["F"] = hidden ? "6" : "4"
        guard try Self.inspect(bytes) == expected else { throw Failure.preservation }
        let doc = try document(bytes)
        guard doc.page(at: 1)?.rotation == 90,
              doc.page(at: 1)?.bounds(for: .cropBox) == CGRect(x: 10, y: 20, width: 280, height: 360) else { throw Failure.preservation }
    }
    @concurrent func checkAbsentContents(_ name: String, _ contents: String) async throws {
        let doc = try document(Data(contentsOf: url(name))), page = doc.page(at: 1)!
        guard !page.annotations.contains(where: { $0.contents == contents }) else { throw Failure.preservation }
    }
    @concurrent func checkMeasurementAssetsAndAttachment(_ name: String) async throws {
        let bytes = try Data(contentsOf: url(name)); try requireRetained(bytes)
        let doc = try document(bytes), page = doc.page(at: 1)!
        let evidence = try Self.inspect(bytes)
        for (kind, expected) in [("Length", "2 in"), ("Area", "2 in²"), ("Perimeter", "6 in")] {
            // Saved measurement label and calibration survive independently of
            // the transient numeric UI label. Value text is literal ground truth.
            let matches = page.annotations.filter { ($0.contents ?? "").contains("T039 " + kind) }
            guard matches.count == 1, let a = matches.first, a.contents?.contains(expected) == true,
                  a.value(forAnnotationKey: PDFAnnotationKey(rawValue: "/Measure")) != nil else { throw Failure.preservation }
            try T039CorrectionOracle.requireSavedMark(bytes, contents: a.contents!,
                region: CGRect(x: 36, y: 36, width: 152, height: 80), kind: "Visible", red: false)
        }
        for label in ["T039 Sticker", "T039 Stamp", "T039 Typed signature", "T039 Drawn signature"] {
            guard let e = evidence.values.first(where: { $0["Contents"] == label }), e["AP"]?.isEmpty == false,
                  e["Subtype"] != "Widget" else { throw Failure.preservation }
            try T039CorrectionOracle.requireSavedMark(bytes, contents: label,
                region: CGRect(x: 40, y: 40, width: 100, height: 40), kind: "Visible", red: false)
        }
        // No certificate signature field may be invented for a visual mark.
        guard !page.annotations.contains(where: { $0.widgetFieldType == .signature }) else { throw Failure.preservation }
        let cg = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: bytes as CFData)!))
        let annots = try XCTUnwrap(Self.array(cg.page(at: 2)!.dictionary!, "Annots"))
        var attachmentCount = 0
        for i in 0..<CGPDFArrayGetCount(annots) {
            var a: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annots, i, &a), let a else { throw Failure.preservation }
            if Self.name(a, "Subtype") != "FileAttachment" { continue }
            attachmentCount += 1
            var fs: CGPDFDictionaryRef?, ef: CGPDFDictionaryRef?, payload: CGPDFStreamRef?
            var format = CGPDFDataFormat.raw
            guard CGPDFDictionaryGetDictionary(a, "FS", &fs), let fs,
                  Self.string(fs, "UF") == "selected-note.txt" || Self.string(fs, "F") == "selected-note.txt",
                  CGPDFDictionaryGetDictionary(fs, "EF", &ef), let ef,
                  CGPDFDictionaryGetStream(ef, "F", &payload), let payload,
                  let raw = CGPDFStreamCopyData(payload, &format), raw as Data == originals["selected-note.txt"] else { throw Failure.preservation }
        }
        guard attachmentCount == 1 else { throw Failure.preservation }
    }
    private func document(_ bytes: Data) throws -> PDFDocument {
        guard let doc = PDFDocument(data: bytes), !doc.isLocked else { throw Failure.preservation }
        return doc
    }
    private func requireRetained(_ bytes: Data, excluding: Set<String> = []) throws {
        let before = try Self.inspect(originals["review.pdf"]!), after = try Self.inspect(bytes)
        for (id, expected) in before where !excluding.contains(id) {
            guard after[id] == expected else { throw Failure.preservation }
        }
        let doc = try document(bytes)
        guard doc.pageCount == 2, doc.page(at: 1)?.rotation == 90,
              doc.page(at: 1)?.bounds(for: .cropBox) == CGRect(x: 10, y: 20, width: 280, height: 360),
              doc.page(at: 0)?.string?.contains("T039 untouched page") == true,
              doc.page(at: 1)?.string?.contains("T039 anchor text") == true else { throw Failure.preservation }
    }
    private func contentPixels(_ bytes: Data) throws -> Data {
        guard let provider = CGDataProvider(data: bytes as CFData), let doc = CGPDFDocument(provider), let page = doc.page(at: 2),
              let context = CGContext(data: nil, width: 360, height: 280, bitsPerComponent: 8, bytesPerRow: 1440,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.preservation }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 360, height: 280))
        context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 360, height: 280), rotate: 0, preserveAspectRatio: true))
        context.drawPDFPage(page)
        guard let data = context.data else { throw Failure.preservation }
        return Data(bytes: data, count: 1440 * 280)
    }
}

/// Finite SDK appearance assay for these owned fixtures. It draws ONLY the
/// reopened saved annotation into an empty bitmap; no page content or another
/// annotation can make a blank mark pass. No PDF operator parser or app renderer.
/// Mandatory blank/wrong-color/offset controls below must prove that the SDK
/// honors the stored AP for each subtype before this assay is qualification.
private nonisolated enum T039CorrectionOracle {
    enum Failure: Error { case appearance(String), inventory, insensitive(String) }
    static let inventory = "Page\tID\tParentID\tAuthor\tContents\tHidden\n" +
        "2\tmarkup\t\tSynthetic reviewer\tretained highlight\tfalse\n" +
        "2\tthread-root\t\tSynthetic reviewer\tretained root\ttrue\n" +
        "2\tthread-reply\tthread-root\tSynthetic reviewer\tretained reply\tfalse\n"

    @concurrent static func calibrate() async throws {
        // Literal saved-AP positives and well-formed negative PDFs, independent
        // of any future producer. No app launch, worker, Review control or asset.
        for (kind, subtype) in [("Highlight", "Highlight"), ("Underline", "Underline"),
            ("Squiggle", "Squiggly"), ("Strikeout", "StrikeOut"), ("Note", "Text"),
            ("Free Text", "FreeText"), ("Text Box", "FreeText"), ("Callout", "FreeText"),
            ("Ink", "Ink"), ("Line", "Line"), ("Arrow", "Line"), ("Rectangle", "Square"),
            ("Ellipse", "Circle"), ("Polygon", "Polygon"), ("Polyline", "PolyLine"),
            ("Length", "Line"), ("Area", "Polygon"), ("Perimeter", "Polygon"),
            ("Sticker", "Stamp"), ("Stamp", "Stamp"), ("Typed signature", "Stamp"), ("Drawn signature", "Ink")] {
            let profile = ["Length", "Area", "Perimeter", "Sticker", "Stamp", "Typed signature", "Drawn signature"].contains(kind) ? "Visible" : kind
            let region = CGRect(x: 40, y: 40, width: 100, height: 40)
            let paint = literalPaint(profile)
            let positive = carrier(subtype: subtype, paint: paint)
            try requireSavedMark(positive, contents: "calibration", region: region, kind: profile, red: true)
            try rejects(kind + "/blank-AP") {
                try requireSavedMark(carrier(subtype: subtype, paint: "q Q\n"),
                    contents: "calibration", region: region, kind: profile, red: true)
            }
            try rejects(kind + "/wrong-requested-color") {
                try requireSavedMark(carrier(subtype: subtype, paint: paint.replacingOccurrences(of: "1 0 0", with: "0 0 1")),
                    contents: "calibration", region: region, kind: profile, red: true)
            }
            try rejects(kind + "/wrong-AP-placement") {
                try requireSavedMark(carrier(subtype: subtype, paint: "q 1 0 0 1 200 0 cm\n" + paint + "Q\n"),
                    contents: "calibration", region: region, kind: profile, red: true)
            }
        }
        try requireInventory(inventory)
        let lines = inventory.components(separatedBy: "\n")
        try rejects("export/omitted-highlight") { try requireInventory(([lines[0]] + Array(lines.dropFirst(2))).joined(separator: "\n")) }
        try rejects("export/wrong-order") { try requireInventory(([lines[0], lines[2], lines[1], lines[3], ""]).joined(separator: "\n")) }
        let notes = "retained highlight\nretained root [hidden]\nretained reply\n"
        try requireNotesInventory(notes)
        try rejects("notes/omitted-highlight") { try requireNotesInventory("retained root [hidden]\nretained reply\n") }
        try rejects("notes/wrong-order") { try requireNotesInventory("retained root [hidden]\nretained highlight\nretained reply\n") }
    }
    static func rejects(_ id: String, _ body: () throws -> Void) throws {
        var rejected = false
        do { try body() } catch { rejected = true }
        guard rejected else { throw Failure.insensitive(id) }
    }
    static func requireInventory(_ text: String) throws {
        // Explicit TSV selection in UI. Entire inventory and order, including
        // parent/author/page/hidden state, must match; no substring-only pass.
        guard text.replacingOccurrences(of: "\r\n", with: "\n") == inventory else { throw Failure.inventory }
    }
    static func requireNotesInventory(_ text: String) throws {
        let expected = ["retained highlight", "retained root", "retained reply"]
        let rows = text.components(separatedBy: .newlines).filter { $0.contains("retained ") }
        guard rows.count == 3, !text.contains("unsupported canary") else { throw Failure.inventory }
        for (row, contents) in zip(rows, expected) {
            guard row.components(separatedBy: contents).count == 2 else { throw Failure.inventory }
            for other in expected where other != contents {
                guard !row.contains(other) else { throw Failure.inventory }
            }
        }
        guard rows[1].localizedCaseInsensitiveContains("hidden") else { throw Failure.inventory }
    }

    static func requireSavedMark(_ bytes: Data, contents: String, region: CGRect, kind: String, red: Bool) throws {
        guard let doc = PDFDocument(data: bytes) else { throw Failure.appearance(contents) }
        let matches = (0..<doc.pageCount).flatMap { doc.page(at: $0)?.annotations ?? [] }.filter { $0.contents == contents }
        guard matches.count == 1, let annotation = matches.first,
              region.insetBy(dx: -3, dy: -3).contains(annotation.bounds) else { throw Failure.appearance(contents + "/bounds") }
        // draw(with:in:) consumes the reopened saved annotation on this executor.
        // The calibration MUST reject blank AP even if the SDK could synthesize
        // a live subtype appearance; otherwise stop at calibration, never green.
        let pixels = try bitmap { annotation.draw(with: .mediaBox, in: $0) }
        let allowed = try bitmap { c in
            c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fill(region.insetBy(dx: -3, dy: -3))
        }
        let mask = try bitmap { c in drawMask(kind, region, c) }
        var ink = 0, inMask = 0, redInk = 0, outside = 0, maskArea = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let painted = min(pixels[i], pixels[i + 1], pixels[i + 2]) < 235
            let expected = mask[i] < 235
            if expected { maskArea += 1 }
            if painted {
                ink += 1
                if expected { inMask += 1 }
                if allowed[i] >= 235 { outside += 1 }
                if pixels[i] > 150 && pixels[i + 1] < 130 && pixels[i + 2] < 130 { redInk += 1 }
            }
        }
        // Notes/text/icons/signatures have no fixture-mandated coverage ratio:
        // native glyph/icon art can occupy a small part of its selected frame.
        // Retain nonblank, placement and all paired blank/color/offset controls.
        let shaped = ["Highlight", "Underline", "Squiggle", "Strikeout", "Rectangle", "Ellipse", "Line", "Arrow", "Ink", "Polygon", "Polyline"].contains(kind)
        let minimumMaskInk = shaped ? max(8, maskArea / 20) : 8
        guard ink >= 8, outside <= 4, inMask * 100 >= ink * 80,
              inMask >= minimumMaskInk, !red || redInk * 100 >= ink * 65 else {
            throw Failure.appearance("\(contents)/\(kind)/finite-pixels ink=\(ink) inMask=\(inMask) maskArea=\(maskArea) red=\(redInk) outside=\(outside)")
        }
    }
    private static func bitmap(_ draw: (CGContext) -> Void) throws -> [UInt8] {
        guard let c = CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8, bytesPerRow: 1280,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.appearance("bitmap") }
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        draw(c)
        guard let data = c.data else { throw Failure.appearance("pixels") }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 1280 * 240))
    }
    private static func drawMask(_ kind: String, _ r: CGRect, _ c: CGContext) {
        c.setFillColor(CGColor(gray: 0, alpha: 1)); c.setStrokeColor(CGColor(gray: 0, alpha: 1)); c.setLineWidth(7)
        switch kind {
        case "Underline", "Squiggle": c.fill(CGRect(x: r.minX - 3, y: r.minY - 3, width: r.width + 6, height: 11))
        case "Strikeout": c.fill(CGRect(x: r.minX - 3, y: r.midY - 4, width: r.width + 6, height: 8))
        case "Rectangle": c.stroke(r)
        case "Ellipse": c.strokeEllipse(in: r)
        case "Line", "Arrow", "Ink", "Polygon", "Polyline":
            c.move(to: r.origin); c.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            if kind != "Line" && kind != "Arrow" { c.addLine(to: CGPoint(x: r.maxX, y: r.maxY)) }
            if kind == "Polygon" { c.closePath() }
            c.strokePath()
            if kind == "Arrow" { c.fillEllipse(in: CGRect(x: r.maxX - 10, y: r.minY - 3, width: 13, height: 13)) }
        default: c.fill(r.insetBy(dx: -3, dy: -3)) // no exact note/icon/font/asset art imposed
        }
    }
    private static func literalPaint(_ kind: String) -> String {
        let prefix = "q 1 0 0 rg 1 0 0 RG 2 w\n"
        let body: String
        switch kind {
        case "Underline": body = "0 1 m 100 1 l S"
        case "Squiggle": body = "0 1 m 10 4 l 20 1 l 30 4 l 40 1 l 50 4 l 60 1 l 70 4 l 80 1 l 90 4 l 100 1 l S"
        case "Strikeout": body = "0 20 m 100 20 l S"
        case "Rectangle": body = "0 0 100 40 re S"
        case "Ellipse": body = "100 20 m 100 31 78 40 50 40 c 22 40 0 31 0 20 c 0 9 22 0 50 0 c 78 0 100 9 100 20 c S"
        case "Line", "Arrow": body = "0 0 m 100 0 l S"
        case "Ink", "Polyline": body = "0 0 m 100 0 l 100 40 l S"
        case "Polygon": body = "0 0 m 100 0 l 100 40 l h S"
        default: body = "10 10 80 20 re f"
        }
        return prefix + body + "\nQ\n"
    }
    private static func carrier(subtype: String, paint: String) -> Data {
        // Small literal classic-xref calibration carrier. AP stream lengths and
        // xref offsets are recomputed for every negative; no malformed-byte test.
        let values = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 320 240] /Resources << >> /Annots [4 0 R] >>",
            "<< /Type /Annot /Subtype /\(subtype) /NM (calibration) /Contents (calibration) /P 3 0 R /Rect [40 40 140 80] /C [1 0 0] /F 4 /QuadPoints [40 80 140 80 40 40 140 40] /InkList [[40 40 140 40 140 80]] /L [40 40 140 40] /Vertices [40 40 140 40 140 80] /AP << /N 5 0 R >> >>",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 100 40] /Matrix [1 0 0 1 0 0] /Resources << >> /Length \(paint.utf8.count) >>\nstream\n\(paint)endstream"]
        var data = Data("%PDF-1.4\n".utf8), offsets = [Int]()
        for (i, body) in values.enumerated() { offsets.append(data.count); data.append(Data("\(i + 1) 0 obj\n\(body)\nendobj\n".utf8)) }
        let xref = data.count
        data.append(Data("xref\n0 6\n0000000000 65535 f \n".utf8))
        for offset in offsets { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
}
