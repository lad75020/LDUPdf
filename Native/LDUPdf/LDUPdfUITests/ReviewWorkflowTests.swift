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
        let goToSheets = app.descendants(matching: .sheet).matching(identifier: "GoToWindow")
        try require(goToSheets.firstMatch, "U-PATH: live Go to Folder sheet")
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
        // A retired path-field AX node can outlive the sheet. Wait for the
        // native Go to Folder sheet itself, without a second Return press.
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            goToSheets.count == 0
        }, object: app)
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

// T044 additive qualification only. The historical name-ID/TSV/filtered-export
// contract above remains intact. Its first-candidate run stopped at Sort Comments;
// none of that selector's downstream assertions constitute execution evidence.
// Scope sanity: ordinary selected Open/Save panels, new copies, no new file authority.
// Current archived production delta is solely removal of the ancestor
// review.inspector AX identifier (not a service/export format change). Keep the
// historical first-candidate/uuid-first failures separate from corrected native
// JSONL/notes passes; new markup, cancellation and split reopen remain unverified.
@MainActor extension ReviewWorkflowTests {
    func testT044RotatedCroppedHighlightOracleCalibrationWithoutLaunchingApp() async throws {
        try await T039CorrectionOracle.calibrateT044HighlightIdentityAssay()
    }

    func testT044NativeUUIDThreadFiltersAndRepeatedJSONLExports() async throws {
        try await t044ThreadWorkflow(.jsonLines)
    }

    func testT044NativeVisibleOnlyJSONLExportKeepsReply() async throws {
        try await t044ThreadWorkflow(.visibleJSONLines)
    }

    func testT044NativeDestinationCancellationAndCollisionPreserveFiles() async throws {
        try await t044ThreadWorkflow(.panelRefusals)
    }

    func testT044NativePDFNotesExportPreservesThreadInventory() async throws {
        try await t044ThreadWorkflow(.notes)
    }

    func testT044NativeThreadVisibilityAfterReopen() async throws {
        try await t044ThreadWorkflow(.reopen)
    }

    func testT044NativeShowHiddenThreadSaveExportAndReopen() async throws {
        try await t044ThreadWorkflow(.showHidden)
    }

    // legacy-markup-candidate's actual AX hierarchy has TextField("Author"),
    // PopUpButton("Review Tool") = Highlight and Button("review.apply"). There
    // is NO Comment control for markup, nor a review.annotationCount. The
    // vertical Comment field belongs only to note/free-text tools in ReviewView;
    // its native AX type has not been qualified by that failed Highlight run.
    // One Highlight, two real Save panels, no reopen/export loop: parent must
    // measure this independent selector against the real 180 s wrapper limit.
    func testT044NativeHighlightFieldUndoDocumentUndoRedoAndSavedAppearance() async throws {
        try await T039CorrectionOracle.calibrateT044HighlightIdentityAssay()
        let f = try await T039ReviewFixture.makeT044UUIDComments()
        addTeardownBlock { try await f.finish() }
        try await f.checkT044PDF("review.pdf", hidden: false)
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        try await choice("Review Tool", "Highlight", app)
        try await fields([("Y", "180"), ("Height", "20"), ("Author", "T044 reviewer")], app)
        for (label, expected) in [("X", "40"), ("Y", "180"), ("Width", "100"), ("Height", "20"),
                                  ("Red", "1"), ("Green", "0"), ("Blue", "0"), ("Opacity", "1")] {
            try await value(app.textFields[label], expected)
        }
        XCTAssertFalse(app.textFields["Comment"].exists, "Current Highlight has no comment-text input")
        XCTAssertFalse(app.textViews["Comment"].exists, "Do not invent a multiline markup control")
        try require(app.buttons["Undo"], "Document-history footer")
        XCTAssertFalse(app.buttons["Undo"].isEnabled, "Input edits must not create document revisions")

        // Exercise DocumentCommands' native field-editor UndoManager route,
        // keeping focus in the actual Author NSTextField editor throughout.
        let author = app.textFields["Author"]
        try await click(author)
        author.typeKey(.rightArrow, modifierFlags: .command)
        author.typeText("X")
        try await value(author, "T044 reviewerX")
        author.typeKey("z", modifierFlags: .command)
        try await value(author, "T044 reviewer")
        author.typeKey("z", modifierFlags: [.command, .shift])
        try await value(author, "T044 reviewerX")
        author.typeKey("z", modifierFlags: .command)
        try await value(author, "T044 reviewer")
        author.typeKey(.tab, modifierFlags: [])
        XCTAssertFalse(app.buttons["Undo"].isEnabled, "Native text undo leaves document history empty")

        // Archived AX places Apply below the grouped Form's viewport. Scroll
        // that native inspector only, with a finite bound; keep click's normal
        // enabled/hittable assertions. No coordinate or programmatic action.
        let apply = app.buttons["review.apply"]
        let form = app.scrollViews.containing(.popUpButton, identifier: "Review Tool").firstMatch
        try require(form, "Native Review Form containing Review Tool")
        try require(apply, "Current Apply Annotation identifier")
        for _ in 0..<6 {
            if apply.isHittable && form.frame.insetBy(dx: 0, dy: 4).contains(apply.frame) { break }
            form.scroll(byDeltaX: 0, deltaY: -240)
        }
        let contained = form.frame.insetBy(dx: 0, dy: 4).contains(apply.frame)
        XCTAssertTrue(contained, "Apply is inside the native inspector viewport")
        guard contained else { throw Gate.missingControl }
        try await click(apply)
        try await value(app.staticTexts["review.status"], "Annotation committed")
        let creations = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "review.annotation."))
        try require(creations.firstMatch, "One successfully committed session creation")
        XCTAssertEqual(creations.count, 1)
        guard creations.count == 1 else { throw Gate.wrongValue }
        let id = String(creations.firstMatch.identifier.dropFirst("review.annotation.".count))
        XCTAssertNotNil(UUID(uuidString: id), "Stored creation UUID, not an assumed name or count")
        guard UUID(uuidString: id) != nil else { throw Gate.wrongValue }
        try await t044HighlightHistory(app, id: id, present: true, undo: true, redo: false)

        // Submit restores document focus. Command-Z must now move the canonical
        // revision, rather than undoing the last Author field edit.
        app.typeKey("z", modifierFlags: .command)
        try await t044HighlightHistory(app, id: id, present: false, undo: false, redo: true)
        try await t044Save(f.url("highlight-undo.pdf"), app)
        try await f.checkT044PDF("highlight-undo.pdf", hidden: false)
        try await f.t044OriginalsUnchanged()
        try await click(app.buttons["Redo"])
        try await t044HighlightHistory(app, id: id, present: true, undo: true, redo: false)
        try await value(author, "T044 reviewer")
        try await t044Save(f.url("highlight-redo.pdf"), app)
        for name in ["review.pdf", "highlight-undo.pdf", "highlight-redo.pdf"] {
            let attachment = XCTAttachment(contentsOfFile: f.url(name))
            attachment.name = "T044-highlight-\(name)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        try await f.checkT044HighlightCopy("highlight-redo.pdf", id: id)
        try await f.checkT044PDF("highlight-undo.pdf", hidden: false)
        try await f.t044OriginalsUnchanged()
    }

    private func t044HighlightHistory(_ app: XCUIApplication, id: String, present: Bool, undo: Bool, redo: Bool) async throws {
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.buttons["review.annotation." + id].exists == present &&
                app.buttons["Undo"].isEnabled == undo && app.buttons["Redo"].isEnabled == redo &&
                app.staticTexts["reader.status"].value as? String == "Page displayed"
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [settled], timeout: 12)
        XCTAssertEqual(result, .completed, "Current creation and canonical document history readiness")
        guard result == .completed else { throw Gate.wrongValue }
    }

    private enum T044ThreadCheck { case jsonLines, visibleJSONLines, panelRefusals, notes, reopen, showHidden }

    private func t044ThreadWorkflow(_ check: T044ThreadCheck) async throws {
        let f = try await T039ReviewFixture.makeT044UUIDComments(hiddenRoot: check == .showHidden)
        addTeardownBlock { try await f.finish() }
        try await f.checkT044PDF("review.pdf", hidden: check == .showHidden)
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app, source: check == .showHidden ? "hidden.pdf" : "review.pdf")
        try await click(app.buttons["Comments"])
        try await choice("Comment Visibility", "All (including hidden)", app)
        try await value(app.staticTexts["review.commentCount"], "3")
        if check == .showHidden {
            // Independent, literal hidden-input fixture opened via NSOpenPanel.
            // The other selector proves hide -> Save -> real hidden-copy reopen.
            // This split removes no assertion and does not share mutable output
            // across tests or reuse an output left by a previous native run.
            try await t044ShowHiddenThread(f, app)
            return
        }
        if check == .jsonLines {
            try await fields([("Find Comments", "retained"), ("Filter Author", "Synthetic reviewer")], app)
            try await value(app.staticTexts["review.commentCount"], "3")
            try await fields([("Filter Author", "No such owned author")], app)
            try await value(app.staticTexts["review.commentCount"], "0")
            try await fields([("Filter Author", "Synthetic reviewer")], app)
        }
        try await fields([("Find Comments", "retained root")], app)
        try await value(app.staticTexts["review.commentCount"], "1")
        try await click(app.buttons["review.annotation.00000000-0000-0000-0000-000000004410"])
        try await click(app.buttons["Hide Selected Comment"])
        try await value(app.staticTexts["review.status"], "Comment hidden")
        try await choice("Comment Visibility", "Visible only", app)
        try await value(app.staticTexts["review.commentCount"], "0")
        try await fields([("Find Comments", "retained")], app)
        try await value(app.staticTexts["review.commentCount"], "2")
        XCTAssertFalse(app.buttons["review.annotation.00000000-0000-0000-0000-000000004410"].exists)
        try require(app.buttons["review.annotation.00000000-0000-0000-0000-000000004411"], "Visible reply survives hidden parent")
        try await choice("Comment Visibility", "All (including hidden)", app)
        try await value(app.staticTexts["review.commentCount"], "3")

        // Native panel cancellation and collision refusal must publish nothing.
        // Both collision targets are owned originals checked again at teardown.
        if check == .panelRefusals {
            let beforePanels = try await f.t044FileNames()
            app.typeKey("s", modifierFlags: [.command, .shift])
            try await t044DismissOutput(f.url("cancelled-copy.pdf"), app)
            app.typeKey("s", modifierFlags: [.command, .shift])
            try await t044DismissOutput(f.url("collision.pdf"), app, collision: true)
            try await click(app.buttons["Export Comment List…"])
            try await t044DismissOutput(f.url("cancelled.jsonl"), app)
            try await click(app.buttons["Export Comment List…"])
            try await t044DismissOutput(f.url("collision.jsonl"), app, collision: true)
            let afterPanels = try await f.t044FileNames()
            XCTAssertEqual(afterPanels, beforePanels, "Cancelled/refused panels create no files in the owned directory")
            try await f.t044OriginalsUnchanged()
            return
        }
        try await t044Save(f.url("hidden.pdf"), app)
        try await f.checkT044PDF("hidden.pdf", hidden: true)
        t044ArchivePDF(f.url("hidden.pdf"))

        // Current exports cover the revision, not the sidebar filter. Keep a
        // single reply displayed while independently requiring all three records.
        if check != .reopen {
            try await fields([("Find Comments", "retained reply")], app)
            try await value(app.staticTexts["review.commentCount"], "1")
        }
        if check == .jsonLines {
            try await t044ExportHidden(true, app)
            for name in ["all-a.jsonl", "all-b.jsonl"] {
                try await t044Export("Export Comment List…", f.url(name), app)
                try await f.checkT044JSONL(name, inventory: .hiddenIncluded)
            }
            let first = try await f.read("all-a.jsonl"), repeated = try await f.read("all-b.jsonl")
            XCTAssertEqual(first, repeated, "Repeated exports of the same revision have identical bytes")
            try await f.t044OriginalsUnchanged()
            return
        }
        if check == .visibleJSONLines {
            try await t044ExportHidden(false, app)
            try await t044Export("Export Comment List…", f.url("visible.jsonl"), app)
            try await f.checkT044JSONL("visible.jsonl", inventory: .visibleOnly)
            try await f.t044OriginalsUnchanged()
            return
        }
        if check == .notes {
            try await t044ExportHidden(true, app)
            try await t044Export("Export PDF Notes…", f.url("notes.pdf"), app)
            try await f.checkT044Notes()
            t044ArchivePDF(f.url("notes.pdf"))
            try await f.t044OriginalsUnchanged()
            return
        }

        try await t044Reopen(f.url("hidden.pdf"), app)
        try await choice("Comment Visibility", "Visible only", app)
        try await value(app.staticTexts["review.commentCount"], "2")
        try await choice("Comment Visibility", "All (including hidden)", app)
        try await value(app.staticTexts["review.commentCount"], "3")
        try await f.checkT044PDF("hidden.pdf", hidden: true)
        try await f.t044OriginalsUnchanged()
    }

    private func t044ShowHiddenThread(_ f: T039ReviewFixture, _ app: XCUIApplication) async throws {
        try await choice("Comment Visibility", "Visible only", app)
        try await value(app.staticTexts["review.commentCount"], "2")
        try await choice("Comment Visibility", "All (including hidden)", app)
        try await value(app.staticTexts["review.commentCount"], "3")
        try await fields([("Find Comments", "retained root")], app)
        try await value(app.staticTexts["review.commentCount"], "1")
        try await click(app.buttons["review.annotation.00000000-0000-0000-0000-000000004410"])
        try await click(app.buttons["Show Selected Comment"])
        try await value(app.staticTexts["review.status"], "Comment shown")
        try await choice("Comment Visibility", "Visible only", app)
        try await value(app.staticTexts["review.commentCount"], "1")
        try await t044Save(f.url("shown.pdf"), app)
        try await f.checkT044PDF("shown.pdf", hidden: false)
        try await t044ExportHidden(false, app)
        try await t044Export("Export Comment List…", f.url("shown.jsonl"), app)
        try await f.checkT044JSONL("shown.jsonl", inventory: .shown)
        try await t044Reopen(f.url("shown.pdf"), app)
        try await choice("Comment Visibility", "Visible only", app)
        try await value(app.staticTexts["review.commentCount"], "3")
        try await f.checkT044PDF("hidden.pdf", hidden: true) // Later Show cannot rewrite an earlier copy.
        try await f.checkT044PDF("shown.pdf", hidden: false)
        try await f.t044OriginalsUnchanged()
    }

    private func t044Reopen(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("w", modifierFlags: .command)
        try await open(url, app)
        try await firstReadable(app)
        try await selectSecondPage(app)
        try await click(app.buttons["Review"])
        try await click(app.buttons["Comments"])
    }
    private func t044Published(_ url: URL) async throws {
        // Status can still read "Comments exported" from a prior operation.
        // Wait for this exact new output before running any independent readback.
        let written = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            FileManager.default.fileExists(atPath: url.path)
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [written], timeout: 15)
        XCTAssertEqual(result, .completed, "Publication of " + url.lastPathComponent)
        guard result == .completed else { throw Gate.wrongValue }
    }
    private func t044Save(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("s", modifierFlags: [.command, .shift])
        try await outputPanel(url, app)
        try await t044Published(url)
        try await value(app.staticTexts["reader.saveStatus"], "Saved copy")
    }
    private func t044Export(_ button: String, _ url: URL, _ app: XCUIApplication) async throws {
        try await click(app.buttons[button])
        try await outputPanel(url, app)
        try await t044Published(url)
        try await value(app.staticTexts["review.status"], "Comments exported")
    }
    private func t044ExportHidden(_ include: Bool, _ app: XCUIApplication) async throws {
        let toggle = app.checkBoxes["Include Hidden in Exports"]
        try require(toggle, "Current native export visibility toggle")
        let expected = include ? "1" : "0"
        func state() -> String? {
            let value = toggle.value
            return (value as? NSNumber)?.stringValue ?? (value as? String)
        }
        if state() != expected { try await click(toggle) }
        XCTAssertEqual(state(), expected, "Native export visibility state")
        guard state() == expected else { throw Gate.wrongValue }
    }
    private func t044DismissOutput(_ url: URL, _ app: XCUIApplication, collision: Bool = false) async throws {
        let sheet = try panel(app)
        try await goTo(url.deletingLastPathComponent(), app)
        try await field(sheet.textFields["saveAsNameTextField"], url.lastPathComponent)
        try await value(sheet.textFields["saveAsNameTextField"], url.lastPathComponent)
        if collision {
            try await value(sheet.staticTexts["reader.error"], "A file already uses that name. Choose another name for the new copy.")
            try await click(sheet.buttons["Save"])
            try require(sheet, "Collision leaves the new-copy panel open")
            XCTAssertFalse(app.buttons["Replace"].exists, "No replacement consent path")
        }
        try require(sheet.buttons["Cancel"], "Native destination panel's cancel action")
        let suggestions = app.windows["tag suggestions"]
        let nameField = app.textFields["saveAsNameTextField"]
        // The archived AX hierarchy shows the first Escape only dismissing
        // tag suggestions. Address that modal first, then confirm the Save
        // sheet still owns the intended name before cancelling it.
        if suggestions.exists {
            t044PanelDiagnostic(app, destination: url, stage: "before-Escape-tag-suggestions")
            nameField.typeKey(.escape, modifierFlags: [])
            let closed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                !suggestions.exists && nameField.exists
            }, object: nil)
            let result = await XCTWaiter.fulfillment(of: [closed], timeout: 5)
            XCTAssertEqual(result, .completed, "Tag suggestions dismissed, Save panel still open")
            guard result == .completed else { throw Gate.wrongValue }
            try await value(nameField, url.lastPathComponent)
        }
        nameField.typeKey(.escape, modifierFlags: [])
        // A generic firstMatch can rebind to a different sheet or outlive
        // its AX snapshot. Track the Save panel's unique field and app state.
        let comments = app.buttons["Refresh Comments"]
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !nameField.exists && comments.exists && comments.isEnabled
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [dismissed], timeout: 5)
        if result != .completed { t044PanelDiagnostic(app, destination: url, stage: "dismissal-timeout") }
        XCTAssertEqual(result, .completed, "Native destination panel dismissed")
        guard result == .completed else { throw Gate.wrongValue }
    }

    private func t044PanelDiagnostic(_ app: XCUIApplication, destination: URL, stage: String) {
        let attachment = XCTAttachment(string: "Owned destination: " + destination.lastPathComponent +
            "\nStage: " + stage + "\n" + app.debugDescription)
        attachment.name = "T044-native-cancel-" + stage
        attachment.lifetime = .keepAlways; add(attachment)
    }
}

nonisolated fileprivate enum T044CommentInventory: Sendable { case hiddenIncluded, visibleOnly, shown }

extension T039ReviewFixture {
    private static let t044AttachmentID = "00000000-0000-0000-0000-000000004416"
    private static let t044AttachmentFile = "t044-note.txt"
    private static let t044AttachmentPayload = "T044 owned attachment payload"

    @concurrent fileprivate static func makeT044UUIDComments(hiddenRoot: Bool = false, withAttachment: Bool = false) async throws -> Self {
        guard let physical = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw Failure.fixture }
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent("T044-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let source = try t044UUIDPDF(hiddenRoot: hiddenRoot, withAttachment: withAttachment)
            var files = ["review.pdf": source]
            if !withAttachment {
                files["collision.pdf"] = source
                files["collision.jsonl"] = Data("T044 owned collision sentinel\n".utf8)
                if hiddenRoot { files["hidden.pdf"] = source }
            }
            for (name, bytes) in files { try bytes.write(to: root.appendingPathComponent(name), options: .withoutOverwriting) }
            return Self(root: root, originals: files)
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    private static func t044UUIDPDF(hiddenRoot: Bool, withAttachment: Bool) throws -> Data {
        // Reuse the existing literal fixture writer. Transform its known names
        // and reverse Annots order to distinguish export sort from traversal,
        // then rebuild every xref offset. AP streams, /P and /IRT remain untouched.
        // Never modify offsets in place or change the historical name-ID fixture.
        let blocks = String(decoding: pdf(), as: UTF8.self).components(separatedBy: "endobj\n")
        guard blocks.count == 16 else { throw Failure.fixture }
        let names = [("markup", "00000000-0000-0000-0000-000000004408"),
                     ("ink", "00000000-0000-0000-0000-000000004409"),
                     ("thread-root", "00000000-0000-0000-0000-000000004410"),
                     ("thread-reply", "00000000-0000-0000-0000-000000004411")]
        var bytes = Data("%PDF-1.4\n".utf8), offsets = [Int]()
        func appendObject(_ body: String) {
            let number = offsets.count + 1
            offsets.append(bytes.count)
            bytes.append(Data("\(number) 0 obj\n\(body)endobj\n".utf8))
        }
        for (index, block) in blocks.dropLast().enumerated() {
            guard let header = block.range(of: "\(index + 1) 0 obj\n") else { throw Failure.fixture }
            var body = String(block[header.upperBound...])
            // Object 10 is the root, not its reply. Keep every other field/AP
            // exact and rebuild all offsets for this independent hidden input.
            if hiddenRoot && index == 9 { body = body.replacingOccurrences(of: "/F 4", with: "/F 6") }
            for (name, id) in names { body = body.replacingOccurrences(of: "/NM (\(name))", with: "/NM (\(id))") }
            body = body.replacingOccurrences(of: "/Annots [8 0 R 9 0 R 10 0 R 11 0 R]",
                                             with: "/Annots [11 0 R 10 0 R 9 0 R 8 0 R]")
            if withAttachment && index == 2 {
                guard body.hasSuffix(" >>\n") else { throw Failure.fixture }
                body = String(body.dropLast(4)) + " /Annots [16 0 R] >>\n"
            }
            appendObject(body)
        }
        if withAttachment {
            let payload = t044AttachmentPayload
            let size = payload.utf8.count
            appendObject("<< /Type /Annot /Subtype /FileAttachment /P 3 0 R /NM (\(t044AttachmentID)) /Rect [20 300 40 320] /F 4 /FS 17 0 R >>\n")
            appendObject("<< /Type /Filespec /F (\(t044AttachmentFile)) /UF (\(t044AttachmentFile)) /EF << /F 18 0 R /UF 18 0 R >> >>\n")
            appendObject("<< /Type /EmbeddedFile /Length \(size) /Params << /Size \(size) >> >>\nstream\n\(payload)\nendstream\n")
        }
        let xref = bytes.count
        let size = offsets.count + 1
        bytes.append(Data("xref\n0 \(size)\n0000000000 65535 f \n".utf8))
        for offset in offsets { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(size) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    @concurrent fileprivate func checkT044Attachment(_ name: String, present: Bool) async throws {
        let bytes = try Data(contentsOf: url(name))
        let trailerStart = try XCTUnwrap(bytes.range(of: Data("\ntrailer".utf8), options: .backwards))
        let xrefPointer = try XCTUnwrap(bytes.range(of: Data("\nstartxref\n".utf8), options: .backwards))
        guard trailerStart.upperBound < xrefPointer.lowerBound else { throw Failure.preservation }
        let trailer = String(decoding: bytes[trailerStart.upperBound..<xrefPointer.lowerBound], as: UTF8.self)
        XCTAssertFalse(trailer.contains("/Info"), "\(name) retains the no-Info trailer")
        guard trailer.contains("/Root"), !trailer.contains("/Info") else { throw Failure.preservation }

        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let pdf = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(pdf.numberOfPages, 2, "Exact page count in \(name)")
        guard pdf.numberOfPages == 2 else { throw Failure.preservation }
        let page = try XCTUnwrap(pdf.page(at: 1)?.dictionary)
        let annotations = Self.array(page, "Annots")
        let count = annotations.map { CGPDFArrayGetCount($0) } ?? 0
        XCTAssertEqual(count, present ? 1 : 0, "Exact first-page annotation count in \(name)")
        guard count == (present ? 1 : 0) else { throw Failure.preservation }
        guard present else { return }

        var annotation: CGPDFDictionaryRef?, owner: CGPDFDictionaryRef?, fileSpec: CGPDFDictionaryRef?
        var files: CGPDFDictionaryRef?, params: CGPDFDictionaryRef?, stream: CGPDFStreamRef?, unicodeStream: CGPDFStreamRef?
        var format = CGPDFDataFormat.raw, size: CGPDFInteger = 0
        let payload = Data(Self.t044AttachmentPayload.utf8)
        guard let annotations, CGPDFArrayGetDictionary(annotations, 0, &annotation), let annotation,
              Self.name(annotation, "Subtype") == "FileAttachment", Self.string(annotation, "NM") == Self.t044AttachmentID,
              try Self.numbers(Self.array(annotation, "Rect")) == "20,300,40,320",
              CGPDFDictionaryGetDictionary(annotation, "P", &owner), owner == page,
              CGPDFDictionaryGetDictionary(annotation, "FS", &fileSpec), let fileSpec,
              Self.name(fileSpec, "Type") == "Filespec",
              Self.string(fileSpec, "F") == Self.t044AttachmentFile, Self.string(fileSpec, "UF") == Self.t044AttachmentFile,
              CGPDFDictionaryGetDictionary(fileSpec, "EF", &files), let files,
              CGPDFDictionaryGetStream(files, "F", &stream), let stream,
              CGPDFDictionaryGetStream(files, "UF", &unicodeStream), unicodeStream == stream,
              let dictionary = CGPDFStreamGetDictionary(stream), Self.name(dictionary, "Type") == "EmbeddedFile",
              CGPDFDictionaryGetDictionary(dictionary, "Params", &params), let params,
              CGPDFDictionaryGetInteger(params, "Size", &size), size == payload.count,
              let readback = CGPDFStreamCopyData(stream, &format), readback as Data == payload else {
            XCTFail("Owned input must have exactly the targeted attachment, with its known payload at (30,310).")
            throw Failure.fixture
        }
    }
    @concurrent fileprivate func t044FileNames() async throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: root.path))
    }
    @concurrent fileprivate func t044OriginalsUnchanged() async throws {
        for (name, expected) in originals {
            guard try Data(contentsOf: url(name)) == expected else { throw Failure.changedOriginal }
        }
    }
    @concurrent fileprivate func checkT044EditorLinkRetainsInk(_ name: String, id: String) async throws {
        let bytes = try Data(contentsOf: url(name)), uuid = try XCTUnwrap(UUID(uuidString: id))
        guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider),
              pdf.numberOfPages == 2, let page = pdf.page(at: 2)?.dictionary,
              let annotations = Self.array(page, "Annots"), CGPDFArrayGetCount(annotations) == 6,
              let document = PDFDocument(data: bytes), document.pageCount == 2,
              document.page(at: 0)?.annotations.isEmpty == true,
              document.page(at: 1)?.annotations.count == 6 else { throw Failure.preservation }
        var links = 0, retainedInk = 0, retainedIDs = Set<String>()
        let original = try XCTUnwrap(originals["review.pdf"])
        let expected = try Self.inspect(original).filter { $0.key != "page" }
        for index in 0..<CGPDFArrayGetCount(annotations) {
            var entry: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annotations, index, &entry), let entry else { throw Failure.preservation }
            if Self.name(entry, "Subtype") == "Link" {
                var action: CGPDFDictionaryRef?
                guard CGPDFDictionaryGetDictionary(entry, "A", &action), let action,
                      Self.name(action, "S") == "URI",
                      Self.string(action, "URI") == "https://example.org/t044-retained-ink",
                      try Self.numbers(Self.array(entry, "Rect")) == "70,160,110,180" else { throw Failure.preservation }
                links += 1
            } else {
                let storedID = try XCTUnwrap(Self.string(entry, "NM"))
                guard retainedIDs.insert(storedID).inserted else { throw Failure.preservation }
                if UUID(uuidString: storedID) == uuid {
                    let strokes = try XCTUnwrap(Self.array(entry, "InkList"))
                    var stroke: CGPDFArrayRef?, appearance: CGPDFDictionaryRef?, normal: CGPDFStreamRef?
                    var format = CGPDFDataFormat.raw
                    guard Self.name(entry, "Subtype") == "Ink", Self.string(entry, "Contents") == nil,
                          CGPDFArrayGetCount(strokes) == 1, CGPDFArrayGetArray(strokes, 0, &stroke),
                          try Self.numbers(stroke) == "40,100,140,140",
                          CGPDFDictionaryGetDictionary(entry, "AP", &appearance), let appearance,
                          CGPDFDictionaryGetStream(appearance, "N", &normal), let normal,
                          let payload = CGPDFStreamCopyData(normal, &format), CFDataGetLength(payload) > 0 else { throw Failure.preservation }
                    retainedInk += 1
                } else {
                    guard let old = expected[storedID], Self.name(entry, "Subtype") == old["Subtype"],
                          Self.string(entry, "Contents") == old["Contents"], Self.string(entry, "T") == old["T"],
                          try Self.numbers(Self.array(entry, "Rect")) == old["Rect"] else { throw Failure.preservation }
                }
            }
        }
        guard links == 1, retainedInk == 1, retainedIDs.count == 5,
              Set(expected.keys).isSubset(of: retainedIDs) else { throw Failure.preservation }
    }
    @concurrent fileprivate func checkT044HighlightCopy(_ name: String, id: String) async throws {
        let bytes = try Data(contentsOf: url(name)), original = try XCTUnwrap(originals["review.pdf"])
        let before = try Self.inspect(original), after = try Self.inspect(bytes)
        // The accessibility identifier is lowercase; PDF /NM uses UUID.uuidString.
        // Resolve only the new ID by UUID value; retained keys stay byte-exact.
        let uuid = try XCTUnwrap(UUID(uuidString: id))
        let matches = after.keys.filter { UUID(uuidString: $0) == uuid }
        guard matches.count == 1, let storedID = matches.first,
              !before.keys.contains(where: { UUID(uuidString: $0) == uuid }), after.count == before.count + 1,
              after.filter({ $0.key != storedID }) == before,
              let mark = after[storedID], mark["NM"] == storedID, mark["Subtype"] == "Highlight",
              mark["Rect"] == "40,180,140,200", mark["QuadPoints"] == "40,200,140,200,40,180,140,180",
              mark["T"] == "T044 reviewer", mark["Contents"] == nil, mark["C"] == "1,0,0",
              mark["AP"]?.isEmpty == false, mark["IRT"] == nil,
              let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              let oldProvider = CGDataProvider(data: original as CFData), let old = CGPDFDocument(oldProvider),
              let document = PDFDocument(data: bytes), let oldDocument = PDFDocument(data: original),
              cg.numberOfPages == 2, document.pageCount == 2,
              document.page(at: 0)?.annotations.isEmpty == true,
              document.page(at: 1)?.annotations.count == 5,
              let page = cg.page(at: 2)?.dictionary, let annotations = Self.array(page, "Annots"),
              CGPDFArrayGetCount(annotations) == 5 else { throw Failure.preservation }
        var rootDictionary: CGPDFDictionaryRef?, replyDictionary: CGPDFDictionaryRef?
        for index in 0..<CGPDFArrayGetCount(annotations) {
            var annotation: CGPDFDictionaryRef?, owner: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                  CGPDFDictionaryGetDictionary(annotation, "P", &owner), owner == page else { throw Failure.preservation }
            switch Self.string(annotation, "NM") {
            case "00000000-0000-0000-0000-000000004410": rootDictionary = annotation
            case "00000000-0000-0000-0000-000000004411": replyDictionary = annotation
            default: break
            }
        }
        var parent: CGPDFDictionaryRef?
        guard let rootDictionary, let replyDictionary,
              CGPDFDictionaryGetDictionary(replyDictionary, "IRT", &parent), parent == rootDictionary else { throw Failure.preservation }
        for ordinal in 1...2 {
            guard let savedPage = cg.page(at: ordinal), let oldPage = old.page(at: ordinal),
                  savedPage.getBoxRect(.mediaBox) == oldPage.getBoxRect(.mediaBox),
                  savedPage.getBoxRect(.cropBox) == oldPage.getBoxRect(.cropBox),
                  savedPage.rotationAngle == oldPage.rotationAngle,
                  let savedDictionary = savedPage.dictionary, let oldDictionary = oldPage.dictionary,
                  document.page(at: ordinal - 1)?.string == oldDocument.page(at: ordinal - 1)?.string else { throw Failure.preservation }
            var savedStream: CGPDFStreamRef?, oldStream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
            guard CGPDFDictionaryGetStream(savedDictionary, "Contents", &savedStream), let savedStream,
                  CGPDFDictionaryGetStream(oldDictionary, "Contents", &oldStream), let oldStream,
                  let savedContent = CGPDFStreamCopyData(savedStream, &format), let oldContent = CGPDFStreamCopyData(oldStream, &format),
                  savedContent as Data == oldContent as Data else { throw Failure.preservation }
        }
        guard try contentPixels(bytes) == contentPixels(original) else { throw Failure.preservation }
        try T039CorrectionOracle.requireT044Highlight(bytes, baseline: original, id: storedID,
            region: CGRect(x: 40, y: 180, width: 100, height: 20))
    }
    @concurrent fileprivate func checkT044PDF(_ name: String, hidden: Bool) async throws {
        let bytes = try Data(contentsOf: url(name)), original = try XCTUnwrap(originals["review.pdf"])
        let e = try Self.inspect(bytes)
        var expected = try Self.inspect(original)
        expected["00000000-0000-0000-0000-000000004410"]?["F"] = hidden ? "6" : "4"
        guard e == expected else { throw Failure.preservation } // Includes retained AP, Ink, colors, dates and quads.
        let anchors: [(String, String, String, String?)] = [
                       ("00000000-0000-0000-0000-000000004408", "40,180,140,200", "Highlight", "retained highlight"),
                       ("00000000-0000-0000-0000-000000004409", "40,100,140,140", "Ink", nil),
                       ("00000000-0000-0000-0000-000000004410", "160,240,180,260", "Text", "retained root"),
                       ("00000000-0000-0000-0000-000000004411", "190,240,210,260", "Text", "retained reply")]
        guard e.count == 5, let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              let document = PDFDocument(data: bytes), document.pageCount == 2,
              document.page(at: 0)?.annotations.isEmpty == true, document.page(at: 1)?.annotations.count == 4,
              let page = cg.page(at: 2)?.dictionary, let annotations = Self.array(page, "Annots") else { throw Failure.preservation }
        for (id, rect, subtype, contents) in anchors {
            guard UUID(uuidString: id) != nil, e[id]?["NM"] == id, e[id]?["Rect"] == rect,
                  e[id]?["Subtype"] == subtype, e[id]?["Contents"] == contents,
                  e[id]?["T"] == "Synthetic reviewer", e[id]?["M"] == "D:20261115090000Z",
                  e[id]?["CreationDate"] == "D:20261115080000Z",
                  e[id]?["F"] == (id.hasSuffix("4410") && hidden ? "6" : "4"),
                  e[id]?["IRT"] == (id.hasSuffix("4411") ? "00000000-0000-0000-0000-000000004410" : nil),
                  e[id]?["RT"] == (id.hasSuffix("4411") ? "R" : nil) else { throw Failure.preservation }
        }
        // Bind every annotation's stored /P to the actual second page, and the
        // reply's /IRT to the actual root dictionary, not just a matching name.
        var rootDictionary: CGPDFDictionaryRef?, replyDictionary: CGPDFDictionaryRef?
        for index in 0..<CGPDFArrayGetCount(annotations) {
            var annotation: CGPDFDictionaryRef?, owner: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                  CGPDFDictionaryGetDictionary(annotation, "P", &owner), owner == page else { throw Failure.preservation }
            switch Self.string(annotation, "NM") {
            case "00000000-0000-0000-0000-000000004410": rootDictionary = annotation
            case "00000000-0000-0000-0000-000000004411": replyDictionary = annotation
            default: break
            }
        }
        var parent: CGPDFDictionaryRef?
        guard let rootDictionary, let replyDictionary,
              CGPDFDictionaryGetDictionary(replyDictionary, "IRT", &parent), parent == rootDictionary,
              let oldProvider = CGDataProvider(data: original as CFData), let old = CGPDFDocument(oldProvider) else { throw Failure.preservation }
        for ordinal in 1...2 {
            guard let savedPage = cg.page(at: ordinal), let oldPage = old.page(at: ordinal),
                  savedPage.getBoxRect(.mediaBox) == CGRect(x: 0, y: 0, width: 300, height: 400),
                  savedPage.getBoxRect(.cropBox) == (ordinal == 2 ? CGRect(x: 10, y: 20, width: 280, height: 360) : CGRect(x: 0, y: 0, width: 300, height: 400)),
                  savedPage.rotationAngle == (ordinal == 2 ? 90 : 0),
                  let savedDictionary = savedPage.dictionary, let oldDictionary = oldPage.dictionary else { throw Failure.preservation }
            var savedStream: CGPDFStreamRef?, oldStream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
            guard CGPDFDictionaryGetStream(savedDictionary, "Contents", &savedStream), let savedStream,
                  CGPDFDictionaryGetStream(oldDictionary, "Contents", &oldStream), let oldStream,
                  let savedContent = CGPDFStreamCopyData(savedStream, &format), let oldContent = CGPDFStreamCopyData(oldStream, &format),
                  savedContent as Data == oldContent as Data,
                  document.page(at: ordinal - 1)?.string?.contains(ordinal == 1 ? "T039 untouched page" : "T039 anchor text") == true else { throw Failure.preservation }
        }
        guard try contentPixels(bytes) == contentPixels(original) else { throw Failure.preservation }
    }
    @concurrent fileprivate func checkT044JSONL(_ name: String, inventory: T044CommentInventory) async throws {
        let records: [String]
        switch inventory {
        case .hiddenIncluded: records = [T044JSONL.highlight, T044JSONL.hiddenRoot, T044JSONL.reply]
        case .visibleOnly: records = [T044JSONL.highlight, T044JSONL.reply]
        case .shown: records = [T044JSONL.highlight, T044JSONL.shownRoot, T044JSONL.reply]
        }
        let expected = Data((([T044JSONL.header] + records).joined(separator: "\n") + "\n").utf8)
        guard try Data(contentsOf: url(name)) == expected else { throw Failure.preservation }
    }
    @concurrent fileprivate func checkT044Notes() async throws {
        guard let document = PDFDocument(data: try Data(contentsOf: url("notes.pdf"))), document.pageCount == 1,
              document.page(at: 0)?.annotations.isEmpty == true,
              let text = document.string else { throw Failure.preservation }
        let expected = """
        LDUPdf review notes
        Comment: 00000000-0000-0000-0000-000000004408
        Page: 2
        Author: Synthetic reviewer
        Anchor: [40, 180, 100, 20]
        retained highlight
        Comment: 00000000-0000-0000-0000-000000004410
        Page: 2
        Author: Synthetic reviewer
        Anchor: [160, 240, 20, 20]
        retained root
        Comment: 00000000-0000-0000-0000-000000004411
        Page: 2
        Author: Synthetic reviewer
        Anchor: [190, 240, 20, 20]
        Parent: 00000000-0000-0000-0000-000000004410
        retained reply
        """
        guard text.split(separator: "\n").map(String.init) == expected.components(separatedBy: "\n") else { throw Failure.preservation }
    }
}

private extension T039CorrectionOracle {
    @concurrent static func calibrateT044HighlightIdentityAssay() async throws {
        let region = CGRect(x: 40, y: 180, width: 100, height: 20)
        let baseline = t044RotatedCarrier(paint: nil)
        let paint = "q 1 0 0 rg 2 2 96 16 re f Q\n"
        let positive = t044RotatedCarrier(paint: paint)
        try requireT044Highlight(positive, baseline: baseline, id: "calibration", region: region)
        // Same two-page carrier, rotated crop, overlapping retained yellow AP
        // and off-target content in every pair. A retained mark cannot supply
        // the required NEW red ink when the selected AP is blank or missing.
        for (label, payload) in [("blank-AP", "q Q\n"),
                                 ("wrong-requested-color", paint.replacingOccurrences(of: "1 0 0", with: "0 0 1")),
                                 ("wrong-AP-placement", "q 1 0 0 1 200 0 cm\n" + paint + "Q\n")] {
            try rejects("T044-identity-assay/" + label) {
                try requireT044Highlight(t044RotatedCarrier(paint: payload), baseline: baseline,
                    id: "calibration", region: region)
            }
        }
        // Exercise the pixel gate directly: wrong Rect must fail because of
        // actual misplaced paint, not merely an earlier metadata/bounds guard.
        // The unchanged positive above must pass that exact same gate first.
        for (label, candidate) in [
            ("wrong-location-in-rotated-crop", t044RotatedCarrier(paint: paint,
                rect: CGRect(x: 40, y: 240, width: 100, height: 20))),
            ("lost-selected-mark", baseline),
            ("page-one-content-loss", t044RotatedCarrier(paint: paint, losePageOne: true)),
            ("off-target-page-two-loss", t044RotatedCarrier(paint: paint, losePageTwo: true))
        ] {
            try rejects("T044-page-differential/" + label) {
                try requireT044HighlightDelta(candidate, baseline: baseline, id: label, region: region)
            }
        }
    }

    // Scope sanity: test-only, ordinary Open/Edit + Save As NEW COPY; no new
    // file authority/recovery. T044/T045 stay open. Archived markup-paint-
    // diagnostic/pdf/manifest.json identifies the exact archived pair:
    // original 05742BBD-623F-4D98-BA46-ABA935FABA7F.pdf;
    // redo 6315ED12-6501-453F-BA82-547B753297E9.pdf. Fresh independent Poppler
    // render at 72 dpi/cropbox: page 2 = 360x280, 1642 changed pixels,
    // inclusive bounds x=162...178 y=30...129; page 1 unchanged, undo == original.
    // Standalone PDFKit whole-page draw agrees (x=162...177 y=30...129), while
    // isolated annotation.draw(.mediaBox) yields the historical 1272 pixels at
    // x=182...197 y=0...79 in the 320x240 bitmap. That API/coordinate combination
    // is not the crop-page appearance. PDFPage.draw below already applies the
    // box/rotation; adding CGPDFPage's drawing transform would rotate twice.
    // Archived sRGB whole-page delta: ink=inMask=1584, red=1570, outside=0,
    // maskArea=2756. These read-only observations diagnose this finite oracle;
    // the new calibration selectors and native test are authored, UNRUN here.
    static func requireT044Highlight(_ bytes: Data, baseline: Data, id: String, region: CGRect) throws {
        guard let doc = PDFDocument(data: bytes), let original = PDFDocument(data: baseline),
              doc.pageCount == 2, original.pageCount == 2 else { throw Failure.appearance(id) }
        let matches = (0..<2).flatMap { doc.page(at: $0)?.annotations ?? [] }.filter {
            $0.value(forAnnotationKey: PDFAnnotationKey(rawValue: "NM")) as? String == id
        }
        guard matches.count == 1, let annotation = matches.first, annotation.type == "Highlight",
              annotation.page === doc.page(at: 1),
              !(0..<2).flatMap({ original.page(at: $0)?.annotations ?? [] }).contains(where: {
                  $0.value(forAnnotationKey: PDFAnnotationKey(rawValue: "NM")) as? String == id
              }),
              region.insetBy(dx: -3, dy: -3).contains(annotation.bounds) else { throw Failure.appearance(id + "/bounds") }
        try requireT044HighlightDelta(bytes, baseline: baseline, id: id, region: region)
    }

    private static func requireT044HighlightDelta(_ bytes: Data, baseline: Data, id: String, region: CGRect) throws {
        guard region == CGRect(x: 40, y: 180, width: 100, height: 20),
              let doc = PDFDocument(data: bytes), let original = PDFDocument(data: baseline),
              doc.pageCount == 2, original.pageCount == 2 else { throw Failure.appearance(id + "/profile") }
        // Pixel coordinates here are top-left, zero-based, at exactly 72 dpi.
        // For crop [10 20 290 380], Rotate=90: (x',y')=(y-20,x-10).
        // Derive expectation from requested geometry, never the candidate AP,
        // annotation bounds, observed delta bounds or an SDK drawing transform.
        let toPixels = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: -20, ty: -10)
        let expected = region.applying(toPixels)
        let allowed = region.insetBy(dx: -3, dy: -3).applying(toPixels)
        guard expected == CGRect(x: 160, y: 30, width: 20, height: 100),
              allowed == CGRect(x: 157, y: 27, width: 26, height: 106) else {
            throw Failure.appearance(id + "/expected-transform")
        }
        // Both whole pages include content AND all annotations. Exact first-page
        // equality and all RGB deltas outside the allowed second-page mask guard
        // against collateral loss/paint. Existing structural/AP/content/Ink and
        // native readback checks remain separate mandatory conjuncts.
        for index in 0..<2 {
            guard let page = doc.page(at: index), let old = original.page(at: index) else {
                throw Failure.appearance(id + "/page")
            }
            let pixels = try t044CropPixels(page, index: index)
            let before = try t044CropPixels(old, index: index)
            if index == 0 {
                guard pixels == before else { throw Failure.appearance(id + "/off-target-page-one") }
            } else {
                try requireT044HighlightPixels(pixels, baseline: before, allowed: allowed, id: id)
            }
        }
    }

    private static func requireT044HighlightPixels(_ pixels: [UInt8], baseline: [UInt8], allowed: CGRect, id: String) throws {
        guard pixels.count == 360 * 280 * 4, baseline.count == pixels.count else {
            throw Failure.appearance(id + "/pixel-size")
        }
        var ink = 0, inMask = 0, redInk = 0, outside = 0, maskArea = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let point = CGPoint(x: CGFloat((i / 4) % 360) + 0.5, y: CGFloat((i / 4) / 360) + 0.5)
            // Preserve the former Highlight mask's 3 pt margin and thresholds.
            let expected = allowed.contains(point)
            if expected { maskArea += 1 }
            let changed = (0..<3).contains { pixels[i + $0] != baseline[i + $0] }
            // Count even faint changes or white erasure outside the mask.
            if changed && !expected { outside += 1 }
            if changed && min(pixels[i], pixels[i + 1], pixels[i + 2]) < 235 {
                ink += 1
                if expected { inMask += 1 }
                if pixels[i] > 150 && pixels[i + 1] < 130 && pixels[i + 2] < 130 { redInk += 1 }
            }
        }
        guard ink >= 8, outside <= 4, inMask * 100 >= ink * 80,
              inMask >= max(8, maskArea / 20), redInk * 100 >= ink * 65 else {
            throw Failure.appearance("\(id)/Highlight/crop-page-delta ink=\(ink) inMask=\(inMask) maskArea=\(maskArea) red=\(redInk) outside=\(outside)")
        }
    }

    private static func t044CropPixels(_ page: PDFPage, index: Int) throws -> [UInt8] {
        let crop = index == 0 ? CGRect(x: 0, y: 0, width: 300, height: 400) : CGRect(x: 10, y: 20, width: 280, height: 360)
        let width = index == 0 ? 300 : 360, height = index == 0 ? 400 : 280
        guard (0...1).contains(index), page.rotation == (index == 0 ? 0 : 90),
              page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 300, height: 400),
              page.bounds(for: .cropBox) == crop,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw Failure.appearance("T044/crop-render-profile")
        }
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        page.draw(with: .cropBox, to: c)
        guard let data = c.data else { throw Failure.appearance("T044/crop-pixels") }
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
    }

    private static func t044RotatedCarrier(paint: String?, rect: CGRect = CGRect(x: 40, y: 180, width: 100, height: 20),
                                          losePageOne: Bool = false, losePageTwo: Bool = false) -> Data {
        // Independently authored classic-xref saved-AP pairs, never PDFKit's
        // writer or production code. Every change recomputes lengths/offsets.
        func stream(_ text: String, form: Bool = false) -> String {
            let profile = form ? "/Type /XObject /Subtype /Form /BBox [0 0 100 20] /Matrix [1 0 0 1 0 0] /Resources << >> " : ""
            return "<< \(profile)/Length \(text.utf8.count) >>\nstream\n\(text)endstream"
        }
        let annots = paint == nil ? "7 0 R" : "7 0 R 9 0 R"
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> /Contents 5 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [10 20 290 380] /Rotate 90 /Resources << >> /Contents 6 0 R /Annots [\(annots)] >>",
            stream(losePageOne ? "q Q\n" : "q 0 0 1 rg 20 20 20 20 re f Q\n"),
            stream(losePageTwo ? "q Q\n" : "q 0 0 1 rg 200 80 20 20 re f Q\n"),
            "<< /Type /Annot /Subtype /Highlight /NM (retained) /P 4 0 R /Rect [40 180 140 200] /C [1 1 0] /F 4 /QuadPoints [40 200 140 200 40 180 140 180] /AP << /N 8 0 R >> >>",
            stream("q 1 1 0 rg 0 0 100 20 re f Q\n", form: true)]
        if let paint {
            let r = "\(rect.minX) \(rect.minY) \(rect.maxX) \(rect.maxY)"
            let q = "\(rect.minX) \(rect.maxY) \(rect.maxX) \(rect.maxY) \(rect.minX) \(rect.minY) \(rect.maxX) \(rect.minY)"
            objects.append("<< /Type /Annot /Subtype /Highlight /NM (calibration) /P 4 0 R /Rect [\(r)] /C [1 0 0] /F 4 /QuadPoints [\(q)] /AP << /N 10 0 R >> >>")
            objects.append(stream(paint, form: true))
        }
        var data = Data("%PDF-1.4\n".utf8), offsets = [Int]()
        for (index, body) in objects.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n\(body)\nendobj\n".utf8))
        }
        let xref = data.count, size = objects.count + 1
        data.append(Data("xref\n0 \(size)\n0000000000 65535 f \n".utf8))
        for offset in offsets { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(size) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
}

nonisolated private enum T044JSONL {
    // Independent complete records, including geometry, author, one-based page,
    // identity, parent and visibility. No production serializer/result is an oracle.
    static let header = #"{"schema":"ldupdf.review.comments","version":1}"#
    static let highlight = #"{"anchor":{"height":20,"width":100,"x":40,"y":180},"annotationID":"00000000-0000-0000-0000-000000004408","author":"Synthetic reviewer","commentID":"00000000-0000-0000-0000-000000004408","hidden":false,"page":2,"parentCommentID":null,"text":"retained highlight"}"#
    static let hiddenRoot = #"{"anchor":{"height":20,"width":20,"x":160,"y":240},"annotationID":"00000000-0000-0000-0000-000000004410","author":"Synthetic reviewer","commentID":"00000000-0000-0000-0000-000000004410","hidden":true,"page":2,"parentCommentID":null,"text":"retained root"}"#
    static let shownRoot = #"{"anchor":{"height":20,"width":20,"x":160,"y":240},"annotationID":"00000000-0000-0000-0000-000000004410","author":"Synthetic reviewer","commentID":"00000000-0000-0000-0000-000000004410","hidden":false,"page":2,"parentCommentID":null,"text":"retained root"}"#
    static let reply = #"{"anchor":{"height":20,"width":20,"x":190,"y":240},"annotationID":"00000000-0000-0000-0000-000000004411","author":"Synthetic reviewer","commentID":"00000000-0000-0000-0000-000000004411","hidden":false,"page":2,"parentCommentID":"00000000-0000-0000-0000-000000004410","text":"retained reply"}"#
}

// T044 additional native candidates, independently runnable and UNRUN here.
// Scope sanity: existing selected Open + Save As NEW COPY only. No production,
// file-access, overwrite, recovery or settings changes; no task-status changes.
// Each selector owns a fresh reviewed UUID fixture and at most one saved copy.
// These finite checks do not qualify the other drawing/asset families or T045.
@MainActor extension ReviewWorkflowTests {
    func testT044NativeSelectedHighlightDeletionUndoRedoPreservesOriginalThread() async throws {
        let f = try await t044CandidateFixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        try await click(app.buttons["Comments"])
        try await choice("Comment Visibility", "All (including hidden)", app)
        try await value(app.staticTexts["review.commentCount"], "3")
        // A known standalone leaf, not either member of the imported thread.
        let leaf = "00000000-0000-0000-0000-000000004408"
        try await click(app.buttons["review.annotation." + leaf])
        try await value(app.buttons["review.annotation." + leaf], "Selected")
        try await click(app.buttons["Delete Selected Annotation"])
        try await value(app.staticTexts["review.status"], "Annotation deleted")
        try await t044DeletionHistory(app, leaf: leaf, present: false, undo: true, redo: false)
        try await click(app.buttons["Undo"])
        try await t044DeletionHistory(app, leaf: leaf, present: true, undo: false, redo: true)
        try await click(app.buttons["Redo"])
        try await t044DeletionHistory(app, leaf: leaf, present: false, undo: true, redo: false)
        try await t044Save(f.url("selected-leaf-deleted.pdf"), app)
        t044ArchivePDF(f.url("selected-leaf-deleted.pdf"))
        try await f.checkT044SelectedLeafDeletion("selected-leaf-deleted.pdf")
        try await f.t044OriginalsUnchanged()
    }

    func testT044NativeMeasurementLengthCalibrationAndSavedGeometry() async throws {
        try await t044MeasurementCandidate(kind: "Length", points: "40,80;184,80", label: "2 in",
            rect: "36,76,188,104", ink: "40,80,184,80")
    }

    func testT044NativeMeasurementAreaCalibrationAndSavedGeometry() async throws {
        try await t044MeasurementCandidate(kind: "Area", points: "40,80;184,80;184,152;40,152", label: "2 in²",
            rect: "36,76,188,176", ink: "40,80,184,80,184,152,40,152,40,80")
    }

    func testT044NativeMeasurementPerimeterCalibrationAndSavedGeometry() async throws {
        try await t044MeasurementCandidate(kind: "Perimeter", points: "40,80;184,80;184,152;40,152", label: "6 in",
            rect: "36,76,188,176", ink: "40,80,184,80,184,152,40,152,40,80")
    }

    func testT044NativeInvalidMeasurementCalibrationCannotCommit() async throws {
        let f = try await t044CandidateFixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        try await t044InspectorChoice("Review Tool", "Measurement", app)
        try await t044InspectorChoice("Measurement Kind", "Length", app)
        try await t044InspectorChoice("Unit", "in", app)
        // Establish a valid calibration first; invalid calibration must discard
        // it, rather than leave an old valid scale available to Apply.
        try await t044InspectorField("Points Per Unit", "72", app)
        try await t044InspectorClick(app.buttons["Calibrate"], app)
        try await value(app.staticTexts["review.status"], "Calibrated: 72 pt/in.")
        for scale in ["0", "-1"] {
            try await t044InspectorField("Points Per Unit", scale, app)
            try await t044InspectorClick(app.buttons["Calibrate"], app)
            try await value(app.staticTexts["review.error"], "Calibration must be positive and finite.")
            try require(app.buttons["Undo"], "Calibration is input state, not document history")
            XCTAssertFalse(app.buttons["Undo"].isEnabled)
            XCTAssertFalse(app.buttons["Redo"].isEnabled)
        }
        // Return the draft to the former valid number WITHOUT Calibrate.
        // A stale calibration would now permit this otherwise valid geometry.
        try await t044InspectorField("Points Per Unit", "72", app)
        try await t044InspectorField("Points", "40,80;184,80", app)
        try await t044InspectorClick(app.buttons["review.apply"], app)
        try await value(app.staticTexts["review.error"],
            "The requested annotation, geometry or text is unsupported. Check the values and the supported tool profile.")
        XCTAssertFalse(app.buttons["Undo"].isEnabled)
        XCTAssertFalse(app.buttons["Redo"].isEnabled)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "review.annotation.")).count, 0)
        try await click(app.buttons["Comments"])
        try await value(app.staticTexts["review.commentCount"], "3")
        try await t044Save(f.url("invalid-calibration-unchanged.pdf"), app)
        t044ArchivePDF(f.url("invalid-calibration-unchanged.pdf"))
        try await f.checkT044PDF("invalid-calibration-unchanged.pdf", hidden: false)
        try await f.t044OriginalsUnchanged()
    }

    func testT044NativeExplicitInkEraserPreservesSurvivingStrokeAndThread() async throws {
        let f = try await t044CandidateFixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        try await t044InspectorChoice("Review Tool", "Eraser", app)
        // Imported Ink has no comment/sidebar row or session-creation button.
        // Use the actual UUID field and explicit selection action on page 2.
        let inkID = "00000000-0000-0000-0000-000000004409"
        try await t044InspectorField("Annotation UUID", inkID, app)
        try await t044InspectorClick(app.buttons["Select Annotation UUID"], app)
        try await value(app.textFields["Annotation UUID"], inkID)
        try await value(app.staticTexts["review.status"],
            "Selected UUID on the current page. The service checks its identity and supported type before editing.")
        try await t044InspectorField("Points", "40,100;80,120;140,100", app)
        try await t044InspectorField("Eraser Radius", "1", app)
        try await t044InspectorClick(app.buttons["review.apply"], app)
        try await value(app.staticTexts["review.status"], "Ink edit committed")
        try await t044HighlightHistory(app, id: inkID, present: false, undo: true, redo: false)
        // No creation button is expected for an imported identity. Comments and
        // independent stored /InkList, /P, /IRT, AP and page-content readback
        // below prove this was a partial Ink edit, not whole-annotation deletion.
        try await click(app.buttons["Comments"])
        try await value(app.staticTexts["review.commentCount"], "3")
        try await t044Save(f.url("selected-ink-erased.pdf"), app)
        t044ArchivePDF(f.url("selected-ink-erased.pdf"))
        try await f.checkT044InkSurvivor("selected-ink-erased.pdf")
        try await f.t044OriginalsUnchanged()
    }

    private func t044CandidateFixture() async throws -> T039ReviewFixture {
        let f = try await T039ReviewFixture.makeT044UUIDComments()
        addTeardownBlock { try await f.finish() }
        try await f.checkT044PDF("review.pdf", hidden: false)
        return f
    }

    private func t044MeasurementCandidate(kind: String, points: String, label: String, rect: String, ink: String) async throws {
        let f = try await t044CandidateFixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        try await t044InspectorChoice("Review Tool", "Measurement", app)
        try await t044InspectorChoice("Measurement Kind", kind, app)
        try await t044InspectorChoice("Unit", "in", app)
        try await t044InspectorField("Points Per Unit", "72", app)
        try await t044InspectorClick(app.buttons["Calibrate"], app)
        try await value(app.staticTexts["review.status"], "Calibrated: 72 pt/in.")
        try await t044InspectorField("Points", points, app)
        try await t044InspectorClick(app.buttons["review.apply"], app)
        try await value(app.staticTexts["review.status"], "Annotation committed")
        try await value(app.staticTexts["review.measurement"], label)
        let creations = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "review.annotation."))
        try require(creations.firstMatch, "One actual measurement creation")
        XCTAssertEqual(creations.count, 1)
        guard creations.count == 1 else { throw Gate.wrongValue }
        let id = String(creations.firstMatch.identifier.dropFirst("review.annotation.".count))
        XCTAssertNotNil(UUID(uuidString: id))
        guard UUID(uuidString: id) != nil else { throw Gate.wrongValue }
        try await t044HighlightHistory(app, id: id, present: true, undo: true, redo: false)
        let name = "measurement-" + kind.lowercased() + ".pdf"
        try await t044Save(f.url(name), app)
        t044ArchivePDF(f.url(name))
        // Current producer stores labelled Ink; do not reuse the historical
        // proposed /Measure/comment-author contract or claim a new pixel assay.
        try await f.checkT044MeasurementCopy(name, id: id, label: label + " (72 pt/in)", rect: rect, ink: ink)
        try await f.t044OriginalsUnchanged()
    }

    private func t044DeletionHistory(_ app: XCUIApplication, leaf: String, present: Bool, undo: Bool, redo: Bool) async throws {
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.buttons["review.annotation." + leaf].exists == present &&
                app.staticTexts["review.commentCount"].value as? String == (present ? "3" : "2") &&
                app.buttons["review.annotation.00000000-0000-0000-0000-000000004410"].exists &&
                app.buttons["review.annotation.00000000-0000-0000-0000-000000004411"].exists &&
                app.buttons["Undo"].isEnabled == undo && app.buttons["Redo"].isEnabled == redo &&
                app.staticTexts["reader.status"].value as? String == "Page displayed"
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [settled], timeout: 12)
        XCTAssertEqual(result, .completed, "Selected leaf/history changed while root and reply both survived")
        guard result == .completed else { throw Gate.wrongValue }
    }

    private func t044ArchivePDF(_ url: URL) {
        let attachment = XCTAttachment(contentsOfFile: url)
        attachment.name = "T044-candidate-" + url.lastPathComponent
        attachment.lifetime = .keepAlways; add(attachment)
    }

    private func t044InspectorChoice(_ label: String, _ item: String, _ app: XCUIApplication) async throws {
        try t044RevealInspector(app.popUpButtons[label], app)
        try await choice(label, item, app)
    }

    private func t044InspectorClick(_ element: XCUIElement, _ app: XCUIApplication) async throws {
        try t044RevealInspector(element, app)
        try await click(element)
    }

    private func t044InspectorField(_ label: String, _ text: String, _ app: XCUIApplication) async throws {
        // SwiftUI's axis:.vertical TextField can expose a native text view.
        // Resolve the actual labelled editor; missing/ambiguous controls fail.
        let fields = app.textFields.matching(identifier: label)
        let views = app.textViews.matching(identifier: label)
        let count = fields.count + views.count
        if count != 1 { t044CandidateDiagnostic(app, stage: "editor-" + label) }
        XCTAssertEqual(count, 1, "One native editor labelled " + label)
        guard count == 1 else { throw Gate.missingControl }
        let element = fields.count == 1 ? fields.firstMatch : views.firstMatch
        try t044RevealInspector(element, app)
        try await field(element, text)
        try await value(element, text)
    }

    private func t044RevealInspector(_ element: XCUIElement, _ app: XCUIApplication) throws {
        let form = app.scrollViews.containing(.popUpButton, identifier: "Review Tool").firstMatch
        try require(form, "Current native Review Form")
        try require(element, "Current native inspector control")
        for _ in 0..<8 {
            let viewport = form.frame.insetBy(dx: 0, dy: 4)
            if element.isHittable && viewport.contains(element.frame) { return }
            form.scroll(byDeltaX: 0, deltaY: element.frame.midY < viewport.midY ? 240 : -240)
        }
        t044CandidateDiagnostic(app, stage: "inspector-viewport")
        XCTFail("Native inspector control did not enter its viewport: " + element.identifier)
        throw Gate.missingControl
    }

    private func t044CandidateDiagnostic(_ app: XCUIApplication, stage: String) {
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "T044-candidate-" + stage; tree.lifetime = .keepAlways; add(tree)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "T044-candidate-" + stage; screenshot.lifetime = .keepAlways; add(screenshot)
    }
}

extension T039ReviewFixture {
    @concurrent fileprivate func checkT044SelectedLeafDeletion(_ name: String) async throws {
        let bytes = try Data(contentsOf: url(name)), original = try XCTUnwrap(originals["review.pdf"])
        var expected = try Self.inspect(original)
        guard expected.removeValue(forKey: "00000000-0000-0000-0000-000000004408") != nil,
              try Self.inspect(bytes) == expected else { throw Failure.preservation }
        try t044CandidatePageAndThread(bytes, original: original, count: 3)
    }

    @concurrent fileprivate func checkT044MeasurementCopy(_ name: String, id: String, label: String, rect: String, ink: String) async throws {
        let bytes = try Data(contentsOf: url(name)), original = try XCTUnwrap(originals["review.pdf"])
        let before = try Self.inspect(original), after = try Self.inspect(bytes)
        let uuid = try XCTUnwrap(UUID(uuidString: id))
        let matches = after.keys.filter { UUID(uuidString: $0) == uuid }
        guard matches.count == 1, let storedID = matches.first,
              !before.keys.contains(where: { UUID(uuidString: $0) == uuid }), after.count == before.count + 1,
              after.filter({ $0.key != storedID }) == before,
              let mark = after[storedID], mark["NM"] == storedID, mark["Subtype"] == "Ink",
              mark["Rect"] == rect, mark["InkList"] == ink, mark["Contents"] == label,
              // PDFKit serializes its default one-point border as /BS << >>.
              mark["C"] == "0,0,0", (mark["width"] ?? "1") == "1", mark["IRT"] == nil,
              mark["AP"]?.isEmpty == false,
              let document = PDFDocument(data: bytes), let page = document.page(at: 1),
              let annotation = page.annotations.first(where: {
                  UUID(uuidString: $0.value(forAnnotationKey: PDFAnnotationKey(rawValue: "NM")) as? String ?? "") == uuid
              }), annotation.page === page, annotation.type == "Ink", annotation.border?.lineWidth == 1,
              annotation.contents.map({ Array($0.utf16) }) == Array(label.utf16) else { throw Failure.preservation }
        try t044CandidatePageAndThread(bytes, original: original, count: 5)
    }

    @concurrent fileprivate func checkT044InkSurvivor(_ name: String) async throws {
        let bytes = try Data(contentsOf: url(name)), original = try XCTUnwrap(originals["review.pdf"])
        let id = "00000000-0000-0000-0000-000000004409"
        let before = try Self.inspect(original), after = try Self.inspect(bytes)
        guard before[id]?["InkList"] == "40,100,80,120,140,100;40,120,140,140",
              after[id]?["InkList"] == "40,120,140,140",
              after[id]?["AP"]?.isEmpty == false, after[id]?["AP"] != before[id]?["AP"],
              after.filter({ $0.key != id }) == before.filter({ $0.key != id }),
              var oldInk = before[id], var newInk = after[id] else { throw Failure.preservation }
        // Only the selected appearance closure and stroke list may differ.
        // Rect, color, width, author, dates, flags and identity stay exact.
        for key in ["InkList", "AP", "BBox", "Matrix", "Resources"] {
            oldInk.removeValue(forKey: key); newInk.removeValue(forKey: key)
        }
        guard oldInk == newInk, let document = PDFDocument(data: bytes),
              let page = document.page(at: 1),
              let annotation = page.annotations.first(where: {
                  $0.value(forAnnotationKey: PDFAnnotationKey(rawValue: "NM")) as? String == id
              }), annotation.type == "Ink", annotation.paths?.count == 1 else { throw Failure.preservation }
        try t044CandidatePageAndThread(bytes, original: original, count: 4)
    }

    private func t044CandidatePageAndThread(_ bytes: Data, original: Data, count: Int) throws {
        guard let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              let oldProvider = CGDataProvider(data: original as CFData), let old = CGPDFDocument(oldProvider),
              let document = PDFDocument(data: bytes), let oldDocument = PDFDocument(data: original),
              cg.numberOfPages == 2, document.pageCount == 2,
              document.page(at: 0)?.annotations.isEmpty == true,
              document.page(at: 1)?.annotations.count == count,
              let page = cg.page(at: 2)?.dictionary, let annotations = Self.array(page, "Annots"),
              CGPDFArrayGetCount(annotations) == count else { throw Failure.preservation }
        var rootDictionary: CGPDFDictionaryRef?, replyDictionary: CGPDFDictionaryRef?
        for index in 0..<count {
            var annotation: CGPDFDictionaryRef?, owner: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annotations, index, &annotation), let annotation,
                  CGPDFDictionaryGetDictionary(annotation, "P", &owner), owner == page else { throw Failure.preservation }
            switch Self.string(annotation, "NM") {
            case "00000000-0000-0000-0000-000000004410": rootDictionary = annotation
            case "00000000-0000-0000-0000-000000004411": replyDictionary = annotation
            default: break
            }
        }
        var parent: CGPDFDictionaryRef?
        guard let rootDictionary, let replyDictionary,
              CGPDFDictionaryGetDictionary(replyDictionary, "IRT", &parent), parent == rootDictionary else { throw Failure.preservation }
        for ordinal in 1...2 {
            guard let savedPage = cg.page(at: ordinal), let oldPage = old.page(at: ordinal),
                  savedPage.getBoxRect(.mediaBox) == oldPage.getBoxRect(.mediaBox),
                  savedPage.getBoxRect(.cropBox) == oldPage.getBoxRect(.cropBox),
                  savedPage.rotationAngle == oldPage.rotationAngle,
                  let savedDictionary = savedPage.dictionary, let oldDictionary = oldPage.dictionary,
                  document.page(at: ordinal - 1)?.string == oldDocument.page(at: ordinal - 1)?.string else { throw Failure.preservation }
            var savedStream: CGPDFStreamRef?, oldStream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
            guard CGPDFDictionaryGetStream(savedDictionary, "Contents", &savedStream), let savedStream,
                  CGPDFDictionaryGetStream(oldDictionary, "Contents", &oldStream), let oldStream,
                  let savedContent = CGPDFStreamCopyData(savedStream, &format), let oldContent = CGPDFStreamCopyData(oldStream, &format),
                  savedContent as Data == oldContent as Data else { throw Failure.preservation }
        }
        guard try contentPixels(bytes) == contentPixels(original) else { throw Failure.preservation }
    }
}

extension T039ReviewFixture {
    /// Independent saved-byte gate for the mixed Review -> Editor workflow.
    /// The original four marks/thread/page content survive, the new empty-comment
    /// Ink has the requested stroke/AP, and the distinct attachment is absent.
    @concurrent fileprivate func checkT044AttachmentRemovalRetainsInk(_ name: String, inkID: String, removedID: String) async throws {
        let bytes = try Data(contentsOf: url(name)), original = try XCTUnwrap(originals["review.pdf"])
        let inkUUID = try XCTUnwrap(UUID(uuidString: inkID)), removedUUID = try XCTUnwrap(UUID(uuidString: removedID))
        let before = try Self.inspect(original), after = try Self.inspect(bytes)
        let inkKeys = after.keys.filter { UUID(uuidString: $0) == inkUUID }
        guard inkUUID != removedUUID, inkKeys.count == 1, let storedID = inkKeys.first,
              !before.keys.contains(where: { UUID(uuidString: $0) == inkUUID }),
              !after.keys.contains(where: { UUID(uuidString: $0) == removedUUID }),
              after.count == before.count + 1, after.filter({ $0.key != storedID }) == before,
              let ink = after[storedID], ink["Subtype"] == "Ink", ink["Contents"] == nil,
              ink["InkList"] == "40,100,140,140", ink["AP"]?.isEmpty == false,
              !after.values.contains(where: { $0["Subtype"] == "FileAttachment" }),
              let document = PDFDocument(data: bytes), document.pageCount == 2,
              let page = document.page(at: 1),
              let annotation = page.annotations.first(where: {
                  ($0.value(forAnnotationKey: PDFAnnotationKey(rawValue: "NM")) as? String)
                      .flatMap { UUID(uuidString: $0) } == inkUUID
              }), annotation.type == "Ink", annotation.paths?.count == 1 else { throw Failure.preservation }
        for ordinal in 0..<document.pageCount {
            guard let current = document.page(at: ordinal),
                  !current.annotations.contains(where: {
                      $0.type == "FileAttachment" ||
                          ($0.value(forAnnotationKey: PDFAnnotationKey(rawValue: "NM")) as? String)
                              .flatMap { UUID(uuidString: $0) } == removedUUID
                  }) else { throw Failure.preservation }
        }
        try t044CandidatePageAndThread(bytes, original: original, count: 5)
    }
}

// T044 independent-review remediation, RED authoring on integrated ab4cfaa.
// Scope sanity: native selected Open / Save As NEW COPY only. No file-handling,
// authority, overwrite, recovery, worker-contract or production-hook changes.
// Archived R1/R2 setup clicked Apply without a status change; use its existing
// Command-Return action. R3 uses the Pages helper's live GoToWindow dismissal
// check. Independent review assertions and the four green R4 selectors stay intact.
// Each selector owns its fixture/app and is intended to run separately within
// the parent's 180 s deadline. These are assertions to execute, not RED results.
extension ReviewWorkflowTests {
    // T044 independent R1 regression from attachment-editor-trace.md, UNRUN.
    // Scope sanity: existing Open/Edit + Save As NEW COPY only. Ink keeps this
    // separate from the archived attachment-removal fault and its T035 control.
    func testT044RemediationCreationRowSurvivesEditorWebLinkCommit() async throws {
        let f: T039ReviewFixture
        let app: XCUIApplication
        do {
            f = try await t044CandidateFixture()
            app = try launch()
        } catch {
            XCTFail("SETUP failure creating the verified fixture or foreground app: \(error)")
            throw error
        }
        defer { app.terminate() }
        let id: String
        do {
            try await enterReview(f, app)
            id = try await t044RemediationCreateInk(app)
            try await value(app.staticTexts["reader.status"], "Page displayed")
            try await click(app.buttons["Close Review"])
            try await click(app.buttons["Edit Text"])
            try t044RemediationRevealEditor(app.popUpButtons["Tool"], app)
            try await choice("Tool", "Link", app)
            try t044RemediationRevealEditor(app.popUpButtons["Action"], app)
            try await choice("Action", "Add", app)
            // Link URL is rendered only in web mode. On macOS the unlabeled
            // AX Switch is exposed separately from its visible text label.
            try t044RemediationRevealEditor(app.textFields["Link URL"], app)
            for (label, text) in [("Link URL", "https://example.org/t044-retained-ink"),
                                  ("X", "70"), ("Y", "160"), ("Width", "40"), ("Height", "20")] {
                try t044RemediationRevealEditor(app.textFields[label], app)
                try await field(app.textFields[label], text)
                try await value(app.textFields[label], text)
            }
            try await click(app.buttons["editor.apply"])
            try await value(app.staticTexts["editor.status"], "Edit committed. Save creates a new copy.")
            try await value(app.staticTexts["reader.status"], "Page displayed")
            try await value(app.textFields["Page"], "2")
            // Dirty/Undo alone already follow Ink creation. Require independently
            // read saved URI + retained Ink before reaching the row assertion.
            try await t044Save(f.url("remediation-editor-link-retained-ink.pdf"), app)
            try await f.checkT044EditorLinkRetainsInk("remediation-editor-link-retained-ink.pdf", id: id)
            try await f.t044OriginalsUnchanged()
            try await click(app.buttons["Close Inspector"])
            try await click(app.buttons["Review"])
            try await value(app.popUpButtons["Review Tool"], "Ink")
        } catch {
            t044CandidateDiagnostic(app, stage: "editor-web-link-SETUP-failure")
            XCTFail("SETUP failure before retained-row outcome: \(error). A refused edit, unreadable copy or missing control is not the intended R1 RED.")
            throw error
        }
        // Intended RED starts here only: both edits committed, saved bytes still
        // contain this exact Ink UUID, and the native Review Tools tab is open.
        try await t044RemediationRow(app, id: id, present: true,
            reason: "R1: successful Editor web-link commit must retain the created Ink row")
        try await t044InspectorClick(app.buttons["review.annotation." + id], app)
        try await value(app.buttons["review.annotation." + id], "Selected")
        try await value(app.textFields["Annotation UUID"], id)
        try await f.t044OriginalsUnchanged()
    }

    // Archived attachment-row-red.xcresult canceled at 180 s during Hit Y setup,
    // before Remove or the Medium row assertions. Keep both native creations;
    // avoid retyping unchanged fields and paste changed setup values/paths.
    func testT044CreationRowSurvivesEditorAttachmentRemoval() async throws {
        let f = try await t044CandidateFixture()
        let app = try launch(); defer { app.terminate() }
        // Selector-local optimization only. Preserve unique native controls,
        // viewport/readiness gates, committed bindings and exact value checks.
        func setupField(_ label: String, _ text: String, review: Bool = true) async throws {
            let fields = app.textFields.matching(identifier: label)
            let views = app.textViews.matching(identifier: label)
            let fieldCount = fields.count, viewCount = views.count
            XCTAssertEqual(fieldCount + viewCount, 1, "One native setup editor labelled " + label)
            guard fieldCount + viewCount == 1 else { throw Gate.missingControl }
            let element = fieldCount == 1 ? fields.firstMatch : views.firstMatch
            let current = element.value as? String
            if current == text { XCTAssertEqual(current, text); return }
            if review { try t044RevealInspector(element, app) }
            else { try t044RemediationRevealEditor(element, app) }
            try await click(element)
            element.typeKey("a", modifierFlags: .command)
            // Same bounded native paste as goTo(); never read clipboard data.
            let pasteboard = NSPasteboard.general; pasteboard.clearContents()
            let written = pasteboard.setString(text, forType: .string)
            XCTAssertTrue(written); guard written else { throw Gate.wrongValue }
            let change = pasteboard.changeCount
            defer { if pasteboard.changeCount == change { pasteboard.clearContents() } }
            element.typeKey("v", modifierFlags: .command)
            element.typeKey(.tab, modifierFlags: [])
            try await value(element, text)
        }
        let inkID: String
        let attachmentID: String
        do {
            try await enterReview(f, app)
            try await t044InspectorChoice("Review Tool", "Ink", app)
            try await setupField("Points", t044RemediationInkPath)
            try await setupField("Stroke Width", "2")
            try await t044RemediationApply(app)
            try await value(app.staticTexts["review.status"], "Annotation committed")
            inkID = try await t044RemediationCreationID(app)
            // The existing single-creation helper deliberately requires one row.
            // Author the second, spatially distinct annotation with the same
            // public controls, then identify only the newly committed UUID.
            try await t044InspectorChoice("Review Tool", "Attachment", app)
            for (label, text) in [("X", "40"), ("Y", "40"), ("Width", "20"), ("Height", "20")] {
                try await setupField(label, text)
            }
            try await t044InspectorClick(app.buttons["Choose Attachment…"], app)
            // The existing Open helper pastes and verifies the exact owned path;
            // the archived per-character path entry consumed about 47 seconds.
            try await chooseInput(f.url("review.pdf"), app)
            try await value(app.staticTexts["review.status"], "Selected review.pdf")
            try await t044RemediationApply(app)
            try await value(app.staticTexts["review.status"], "Annotation committed")
            try await value(app.staticTexts["reader.status"], "Page displayed")
            let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "review.annotation."))
            let ids = Set(rows.allElementsBoundByIndex.map { String($0.identifier.dropFirst("review.annotation.".count)) })
            XCTAssertEqual(ids.count, 2, "SETUP: both actual Review creations must have current rows")
            XCTAssertTrue(ids.contains(inkID))
            guard ids.count == 2, ids.contains(inkID) else { throw Gate.wrongValue }
            attachmentID = try XCTUnwrap(ids.subtracting([inkID]).first)
            XCTAssertNotEqual(attachmentID, inkID)
            _ = try XCTUnwrap(UUID(uuidString: attachmentID), "Use the second committed UUID")
            try await t044InspectorClick(app.buttons["review.annotation." + attachmentID], app)
            try await value(app.textFields["Annotation UUID"], attachmentID)
            try await value(app.staticTexts["review.status"], "Selected attachment created in this session.")
            try await click(app.buttons["Close Review"])
            try await click(app.buttons["Edit Text"])
            try t044RemediationRevealEditor(app.popUpButtons["Tool"], app)
            try await choice("Tool", "Attachment", app)
            try await value(app.popUpButtons["Select"], "Link")
            for (label, text) in [("Hit X", "50"), ("Hit Y", "50")] {
                try await setupField(label, text, review: false)
            }
            try t044RemediationRevealEditor(app.buttons["Select at Coordinates"], app)
            try await click(app.buttons["Select at Coordinates"])
            try await value(app.staticTexts["editor.status"], "Selected attachment")
            try await value(app.popUpButtons["Tool"], "Attachment")
            try await value(app.popUpButtons["Action"], "Remove")
            try await click(app.buttons["editor.apply"])
            try await value(app.staticTexts["editor.status"], "Edit committed. Save creates a new copy.")
            try await value(app.staticTexts["reader.status"], "Page displayed")
            try await value(app.textFields["Page"], "2")
            // Reuse the owned fixture and existing removal-copy evidence leaf.
            // A refused Remove or missing survivor in bytes is a setup failure,
            // not evidence for this Review row-continuity finding.
            let leaf = "remediation-editor-attachment-removed.pdf"
            try await t044Save(f.url(leaf), app)
            try await f.checkT044AttachmentRemovalRetainsInk(leaf, inkID: inkID, removedID: attachmentID)
            t044ArchivePDF(f.url(leaf))
            try await f.t044OriginalsUnchanged()
            try await click(app.buttons["Close Inspector"])
            try await click(app.buttons["Review"])
            try await value(app.popUpButtons["Review Tool"], "Attachment")
        } catch {
            t044CandidateDiagnostic(app, stage: "attachment-removal-retained-ink-SETUP-failure")
            XCTFail("SETUP failure before Medium retained-row outcome: \(error). Require both creations, successful Editor removal and independently verified saved Ink with no attachment.")
            throw error
        }
        // Intended RED starts only after independent saved-byte success. Check
        // both rows together so a missing survivor cannot hide a stale removed row.
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.buttons["review.annotation." + inkID].exists &&
                !app.buttons["review.annotation." + attachmentID].exists &&
                app.staticTexts["reader.status"].value as? String == "Page displayed"
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [settled], timeout: 12)
        XCTAssertTrue(app.buttons["review.annotation." + inkID].exists,
            "Medium: Editor attachment removal must retain the surviving Review Ink creation row")
        XCTAssertFalse(app.buttons["review.annotation." + attachmentID].exists,
            "Medium: the authoritatively removed attachment must have no current Review row")
        if result != .completed { t044CandidateDiagnostic(app, stage: "attachment-removal-creation-rows-RED") }
        guard result == .completed else { throw Gate.wrongValue }
        try await t044InspectorClick(app.buttons["review.annotation." + inkID], app)
        try await value(app.buttons["review.annotation." + inkID], "Selected")
        try await value(app.textFields["Annotation UUID"], inkID)
        try await f.t044OriginalsUnchanged()
    }

    func testT044RemediationCreationRowSurvivesBookmarkOnlyRevision() async throws {
        let f = try await t044CandidateFixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        let id = try await t044RemediationCreateInk(app)
        try await click(app.buttons["Close Review"])
        try await click(app.buttons["Add Bookmark"])
        let title = "T044 retained Ink bookmark"
        try await field(app.textFields["Bookmark Name"], title, commit: .return)
        // This row comes from the adopted PDF outline, not the name draft or
        // an announcement. Do not mistake dismissing the sheet for a commit.
        let bookmark = app.outlineRows.containing(.staticText, identifier: title).firstMatch
        let committed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            bookmark.exists && app.staticTexts["reader.status"].value as? String == "Page displayed"
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [committed], timeout: 12)
        XCTAssertEqual(result, .completed, "R1 precondition: actual committed PDF bookmark and readable revision")
        guard result == .completed else { throw Gate.wrongValue }
        try await value(app.staticTexts["reader.status"], "Page displayed")
        try await click(app.buttons["Review"])
        try await value(app.popUpButtons["Review Tool"], "Ink")
        try await value(app.textFields["Page"], "2")
        // Intended first RED: the same empty-content Ink must still have its
        // session-creation row after this annotation-preserving revision.
        try await t044RemediationRow(app, id: id, present: true,
            reason: "R1: bookmark-only commit must retain the created Ink selection row")
        try await t044InspectorClick(app.buttons["review.annotation." + id], app)
        try await value(app.buttons["review.annotation." + id], "Selected")
        try await value(app.textFields["Annotation UUID"], id)
        try await f.t044OriginalsUnchanged()
    }

    func testT044RemediationCompleteSessionInkErasureRemovesCreationRow() async throws {
        let f = try await t044CandidateFixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        let id = try await t044RemediationCreateInk(app)
        try await t044InspectorChoice("Review Tool", "Eraser", app)
        try await t044InspectorClick(app.buttons["review.annotation." + id], app)
        try await value(app.buttons["review.annotation." + id], "Selected")
        try await value(app.textFields["Annotation UUID"], id)
        // Exact same path as the sole authored stroke: every segment is hit.
        // The already-green imported partial-erasure control remains separate.
        try await t044InspectorField("Points", t044RemediationInkPath, app)
        try await t044InspectorField("Eraser Radius", "1", app)
        try await t044RemediationApply(app)
        try await value(app.staticTexts["review.status"], "Ink edit committed")
        try await value(app.staticTexts["reader.status"], "Page displayed")
        // Prove actual whole-annotation removal independently before accusing
        // the UI of retaining a stale row. The original four imported marks,
        // stored APs, thread and page content must all survive this new copy.
        try await t044Save(f.url("remediation-complete-ink-erasure.pdf"), app)
        try await f.checkT044PDF("remediation-complete-ink-erasure.pdf", hidden: false)
        t044ArchivePDF(f.url("remediation-complete-ink-erasure.pdf"))
        try await f.t044OriginalsUnchanged()
        // Intended first RED: commit succeeded and saved Ink is gone, but the
        // current creation list still includes this now-absent UUID.
        try await t044RemediationRow(app, id: id, present: false,
            reason: "R2: complete Ink erasure must remove the stale creation row")
        XCTAssertFalse(app.buttons["Delete Selected Annotation"].isEnabled,
            "The removed Ink must not remain a mutation target")
        try await click(app.buttons["Undo"])
        try await t044RemediationRow(app, id: id, present: true,
            reason: "Undo must restore the real Ink and its creation row")
        try await click(app.buttons["Redo"])
        try await t044RemediationRow(app, id: id, present: false,
            reason: "Redo must remove the Ink and its creation row again")
    }

    func testT044RemediationSelectedAttachmentDisablesGenericDeletion() async throws {
        let f = try await t044CandidateFixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        let id = try await t044RemediationCreateAttachment(f, app)
        try await t044InspectorClick(app.buttons["review.annotation." + id], app)
        try await value(app.buttons["review.annotation." + id], "Selected")
        try await value(app.textFields["Annotation UUID"], id)
        try await value(app.staticTexts["review.status"], "Selected attachment created in this session.")
        let deletion = app.buttons["Delete Selected Annotation"]
        try require(deletion, "Existing generic Review deletion control")
        // Intended first RED: a real selected FileAttachment is unsupported by
        // Review's generic delete service. Do not dispatch it and assert an
        // expected refusal, or remove the editor route to make this pass.
        XCTAssertFalse(deletion.isEnabled,
            "R3: generic Review deletion must be disabled for a selected attachment")
        guard !deletion.isEnabled else { throw Gate.wrongValue }
        try await f.t044OriginalsUnchanged()
    }

    // Independent positive control: this must also be run before a fix, so a
    // failing generic-delete gate cannot conceal loss of qualified removal.
    func testT044RemediationAttachmentRetainsExistingEditorRemovalPath() async throws {
        let f = try await t044CandidateFixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        _ = try await t044RemediationCreateAttachment(f, app)
        try await click(app.buttons["Close Review"])
        try await click(app.buttons["Edit Text"])
        try t044RemediationRevealEditor(app.popUpButtons["Tool"], app)
        try await choice("Tool", "Attachment", app)
        try await value(app.popUpButtons["Select"], "Link")
        for (label, text) in [("Hit X", "50"), ("Hit Y", "50")] {
            try t044RemediationRevealEditor(app.textFields[label], app)
            try await field(app.textFields[label], text)
            try await value(app.textFields[label], text)
        }
        try t044RemediationRevealEditor(app.buttons["Select at Coordinates"], app)
        try await click(app.buttons["Select at Coordinates"])
        // The unique attachment at (50,50) is selected by the worker's real
        // hit result, which chooses Attachment/Remove with a revision token.
        try await value(app.staticTexts["editor.status"], "Selected attachment")
        try await value(app.popUpButtons["Tool"], "Attachment")
        try await value(app.popUpButtons["Action"], "Remove")
        try await click(app.buttons["editor.apply"])
        do {
            try await value(app.staticTexts["editor.status"], "Edit committed. Save creates a new copy.")
        } catch {
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = "T044 attachment editor removal AX"
            attachment.lifetime = .keepAlways
            add(attachment)
            throw error
        }
        try await value(app.staticTexts["reader.status"], "Page displayed")
        try await t044Save(f.url("remediation-editor-attachment-removed.pdf"), app)
        try await f.checkT044PDF("remediation-editor-attachment-removed.pdf", hidden: false)
        t044ArchivePDF(f.url("remediation-editor-attachment-removed.pdf"))
        try await f.t044OriginalsUnchanged()
    }

    func testT044NativePreauthoredAttachmentEditorRemovalSavesCopy() async throws {
        let f = try await T039ReviewFixture.makeT044UUIDComments(withAttachment: true)
        addTeardownBlock { try await f.finish() }
        try await f.checkT044Attachment("review.pdf", present: true)

        let app = try launch(); defer { app.terminate() }
        try await open(f.url("review.pdf"), app)
        try await firstReadable(app)
        try await value(app.textFields["Page"], "1")
        try await click(app.buttons["Edit Text"])
        try t044RemediationRevealEditor(app.popUpButtons["Tool"], app)
        try await choice("Tool", "Attachment", app)
        try await value(app.popUpButtons["Select"], "Link")
        for (label, text) in [("Hit X", "30"), ("Hit Y", "310")] {
            try t044RemediationRevealEditor(app.textFields[label], app)
            try await field(app.textFields[label], text)
            try await value(app.textFields[label], text)
        }
        try t044RemediationRevealEditor(app.buttons["Select at Coordinates"], app)
        try await click(app.buttons["Select at Coordinates"])
        try await value(app.staticTexts["editor.status"], "Selected attachment")
        try await value(app.popUpButtons["Tool"], "Attachment")
        try await value(app.popUpButtons["Action"], "Remove")
        try await click(app.buttons["editor.apply"])
        try await value(app.staticTexts["editor.status"], "Edit committed. Save creates a new copy.")
        try await value(app.staticTexts["reader.status"], "Page displayed")

        let leaf = "cut.pdf"
        try await t044Save(f.url(leaf), app)
        t044ArchivePDF(f.url(leaf))
        try await f.checkT044Attachment(leaf, present: false)
        try await f.checkT044PDF(leaf, hidden: false)
        try await f.t044OriginalsUnchanged()
    }

    func testT044RemediationLengthFrameHelperProducesCompatiblePointsOrIsAbsent() async throws {
        try await t044RemediationFrameHelper(tool: "Measurement", measurement: "Length", counts: 2...2)
    }

    func testT044RemediationLineFrameHelperProducesCompatiblePointsOrIsAbsent() async throws {
        try await t044RemediationFrameHelper(tool: "Line", counts: 2...3)
    }

    func testT044RemediationArrowFrameHelperProducesCompatiblePointsOrIsAbsent() async throws {
        try await t044RemediationFrameHelper(tool: "Arrow", counts: 2...3)
    }

    func testT044RemediationCalloutFrameHelperProducesCompatiblePointsOrIsAbsent() async throws {
        try await t044RemediationFrameHelper(tool: "Callout", counts: 2...3)
    }

    private var t044RemediationInkPath: String { "40,100;140,140" }

    private func t044RemediationCreateInk(_ app: XCUIApplication) async throws -> String {
        try await t044InspectorChoice("Review Tool", "Ink", app)
        // Match the non-degenerate stroke from the signed-worker control.
        try await t044InspectorField("Points", t044RemediationInkPath, app)
        try await t044InspectorField("Stroke Width", "2", app)
        try await t044RemediationApply(app)
        do {
            try await value(app.staticTexts["review.status"], "Annotation committed")
        } catch {
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = "T044 Ink creation setup AX"
            attachment.lifetime = .keepAlways
            add(attachment)
            throw error
        }
        return try await t044RemediationCreationID(app)
    }

    private func t044RemediationCreateAttachment(_ f: T039ReviewFixture, _ app: XCUIApplication) async throws -> String {
        try await t044InspectorChoice("Review Tool", "Attachment", app)
        for (label, text) in [("X", "40"), ("Y", "40"), ("Width", "20"), ("Height", "20")] {
            try await t044InspectorField(label, text, app)
        }
        try await t044InspectorClick(app.buttons["Choose Attachment…"], app)
        // Reuse the bounded, owned PDF as inert attachment bytes. The UUID
        // fixture has no selected-note.txt; do not invent a missing input or
        // read another fixture/root. Selection uses the ordinary Open panel.
        try await t044RemediationChooseInput(f.url("review.pdf"), app)
        try await value(app.staticTexts["review.status"], "Selected review.pdf")
        try await t044RemediationApply(app)
        try await value(app.staticTexts["review.status"], "Annotation committed")
        return try await t044RemediationCreationID(app)
    }

    private func t044RemediationApply(_ app: XCUIApplication) async throws {
        let apply = app.buttons["review.apply"]
        try t044RevealInspector(apply, app)
        // Retain click's enabled/hittable gate, then invoke the public shortcut
        // declared on this same production Button. Submit once; status and
        // committed UUID/history checks still have to prove the operation.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: apply)
        let result = await XCTWaiter.fulfillment(of: [ready], timeout: 3)
        XCTAssertEqual(result, .completed, "Required native review control")
        guard result == .completed else { throw Gate.missingControl }
        app.typeKey(.return, modifierFlags: .command)
    }

    private func t044RemediationChooseInput(_ url: URL, _ app: XCUIApplication) async throws {
        let sheet = try panel(app)
        app.typeKey("g", modifierFlags: [.command, .shift])
        let goToSheets = app.descendants(matching: .sheet).matching(identifier: "GoToWindow")
        try require(goToSheets.firstMatch, "U-PATH: current native Go to Folder sheet")
        let path = app.descendants(matching: .textField).matching(identifier: "PathTextField").firstMatch
        try require(path, "U-PATH: existing native Go to Folder field")
        // Match PagesWorkflowTests: the completion field is already focused;
        // replace it with one native input action and check the exact path.
        path.typeKey("a", modifierFlags: .command); path.typeKey(.delete, modifierFlags: [])
        try await value(path, "")
        path.typeText(url.path)
        try await value(path, url.path); path.typeKey(.return, modifierFlags: [])
        // Query the live sheet inventory, not the retired path-field handle.
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            goToSheets.count == 0
        }, object: app)
        let result = await XCTWaiter.fulfillment(of: [gone], timeout: 10)
        XCTAssertEqual(result, .completed, "Native exact path accepted")
        guard result == .completed else { throw Gate.wrongValue }
        let confirm = sheet.buttons["Open"]
        try require(confirm, "U-OPEN: native selected-file confirmation")
        confirm.click()
    }

    private func t044RemediationCreationID(_ app: XCUIApplication) async throws -> String {
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "review.annotation."))
        try require(rows.firstMatch, "Committed creation row on the Tools tab")
        XCTAssertEqual(rows.count, 1, "Exactly one actual session creation")
        guard rows.count == 1 else { throw Gate.wrongValue }
        let id = String(rows.firstMatch.identifier.dropFirst("review.annotation.".count))
        XCTAssertNotNil(UUID(uuidString: id), "Use the committed UUID, never a synthetic selection name")
        guard UUID(uuidString: id) != nil else { throw Gate.wrongValue }
        try await t044HighlightHistory(app, id: id, present: true, undo: true, redo: false)
        return id
    }

    private func t044RemediationRow(_ app: XCUIApplication, id: String, present: Bool, reason: String) async throws {
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.buttons["review.annotation." + id].exists == present &&
                app.staticTexts["reader.status"].value as? String == "Page displayed"
        }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [settled], timeout: 12)
        if result != .completed { t044CandidateDiagnostic(app, stage: present ? "missing-retained-row" : "stale-erased-row") }
        XCTAssertEqual(result, .completed, reason)
        guard result == .completed else { throw Gate.wrongValue }
    }

    private func t044RemediationFrameHelper(tool: String, measurement: String? = nil, counts: ClosedRange<Int>) async throws {
        let f = try await t044CandidateFixture()
        let app = try launch(); defer { app.terminate() }
        try await enterReview(f, app)
        try await t044InspectorChoice("Review Tool", tool, app)
        if let measurement {
            try await t044InspectorChoice("Measurement Kind", measurement, app)
            try await t044InspectorChoice("Unit", "in", app)
            try await t044InspectorField("Points Per Unit", "72", app)
            try await t044InspectorClick(app.buttons["Calibrate"], app)
            try await value(app.staticTexts["review.status"], "Calibrated: 72 pt/in.")
        }
        if tool == "Callout" { try await t044InspectorField("Comment", "T044 helper", app) }
        for (label, text) in [("X", "40"), ("Y", "80"), ("Width", "144"), ("Height", "72")] {
            try await t044InspectorField(label, text, app)
        }
        let manual = "40,80;184,80"
        try await t044InspectorField("Points", manual, app)
        let fields = app.textFields.matching(identifier: "Points")
        let views = app.textViews.matching(identifier: "Points")
        XCTAssertEqual(fields.count + views.count, 1, "One actual Points editor")
        guard fields.count + views.count == 1 else { throw Gate.missingControl }
        let editor = fields.count == 1 ? fields.firstMatch : views.firstMatch
        let helper = app.buttons["Use Frame Corners"]
        let name = measurement ?? tool
        if helper.exists {
            try await t044InspectorClick(helper, app)
            let text = try XCTUnwrap(editor.value as? String)
            let pairs = text.components(separatedBy: ";")
            // Intended first RED for each of Length/Line/Arrow/Callout: the
            // current helper emits FOUR points. Check the tool's actual point
            // contract, not an unsupported Apply/error that could mask it.
            XCTAssertTrue(counts.contains(pairs.count),
                "R4-\(name): frame helper must generate \(counts) points; got \(pairs.count): \(text)")
            guard counts.contains(pairs.count) else { throw Gate.wrongValue }
            XCTAssertFalse(text.contains("\n"), "These tools require one path")
            var points = [CGPoint]()
            for pair in pairs {
                let xy = pair.components(separatedBy: ",")
                XCTAssertEqual(xy.count, 2, "Each generated point needs x,y")
                guard xy.count == 2 else { throw Gate.wrongValue }
                let x = try XCTUnwrap(Double(xy[0].trimmingCharacters(in: .whitespaces)))
                let y = try XCTUnwrap(Double(xy[1].trimmingCharacters(in: .whitespaces)))
                XCTAssertTrue(x.isFinite && y.isFinite && (40...184).contains(x) && (80...152).contains(y),
                    "Generated geometry must be finite and inside the chosen frame")
                points.append(CGPoint(x: x, y: y))
            }
            for (a, b) in zip(points, points.dropFirst()) {
                XCTAssertNotEqual(a, b, "Generated path must have nonzero segments")
            }
        } else {
            // Removing an incompatible helper is an allowed fix, not a skip.
            // The native coordinate editor must remain available and unchanged.
            try await value(editor, manual)
        }
        XCTAssertFalse(app.buttons["Undo"].isEnabled, "A points helper edits input, not document history")
        XCTAssertFalse(app.staticTexts["review.error"].exists, "Valid coordinate assistance must not produce a refusal")
        try await f.t044OriginalsUnchanged()
    }

    private func t044RemediationRevealEditor(_ element: XCUIElement, _ app: XCUIApplication) throws {
        let form = app.scrollViews.containing(.popUpButton, identifier: "Tool").firstMatch
        try require(form, "Existing native Editor Form")
        try require(element, "Existing editor attachment control")
        for _ in 0..<8 {
            let viewport = form.frame.insetBy(dx: 0, dy: 4)
            if element.isHittable && viewport.contains(element.frame) { return }
            form.scroll(byDeltaX: 0, deltaY: element.frame.midY < viewport.midY ? 240 : -240)
        }
        t044CandidateDiagnostic(app, stage: "editor-attachment-viewport")
        XCTFail("Existing editor attachment control did not enter its viewport: " + element.identifier)
        throw Gate.missingControl
    }
}
