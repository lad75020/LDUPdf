import AppKit
import CoreGraphics
import CoreText
import CryptoKit
import PDFKit
import Darwin
import Foundation
import XCTest

// No app-module import. Exercise actual native roles, public values and panels;
// an early failure leaves all later workflow assertions unexecuted.
@MainActor
final class EditingWorkflowTests: XCTestCase {
    func testSelectedFitOracleRejectsAmbiguousKeys() throws {
        let action = "/A << /S /GoTo /D [4 0 R /Fit] >>"
        let direct = try EditingOwnedFixtures.fitOracleFixture("/Dest [4 0 R /Fit]", destType: .array, hasAction: false)
        let viaAction = try EditingOwnedFixtures.fitOracleFixture(action, destType: nil, hasAction: true)
        XCTAssertNoThrow(try EditingOwnedFixtures.checkSelectedFit(direct))
        XCTAssertNoThrow(try EditingOwnedFixtures.checkSelectedFit(viaAction))
        let namedConflict = try EditingOwnedFixtures.fitOracleFixture("/Dest /NamedDestination " + action, destType: .name, hasAction: true)
        let arrayConflict = try EditingOwnedFixtures.fitOracleFixture("/Dest [4 0 R /Fit] " + action, destType: .array, hasAction: true)
        let namedOnly = try EditingOwnedFixtures.fitOracleFixture("/Dest /NamedDestination", destType: .name, hasAction: false)
        let wrongMode = try EditingOwnedFixtures.fitOracleFixture("/Dest [4 0 R /XYZ 72 700 null]", destType: .array, hasAction: false)
        XCTAssertThrowsError(try EditingOwnedFixtures.checkSelectedFit(namedConflict), "Present non-array Dest plus action must refuse")
        XCTAssertThrowsError(try EditingOwnedFixtures.checkSelectedFit(arrayConflict))
        XCTAssertThrowsError(try EditingOwnedFixtures.checkSelectedFit(namedOnly))
        XCTAssertThrowsError(try EditingOwnedFixtures.checkSelectedFit(wrongMode))
    }
    func testNativeOpenThenEditTextUndoRedoAndSaveAsNewCopy() async throws {
        let files = try await EditingOwnedFixtures.make(includeUIFont: true, includeEditableUIText: true)
        addTeardownBlock { try await files.finish() }
        guard let app = launch() else { return }; defer { app.terminate() }
        guard await open(files.url("ui-editable-text.pdf"), app), await opened(app, pages: "2"),
              await click(app.buttons["Edit Text"], "Native text editor entry", app),
              await hit(app, x: "100", y: "705"),
              await waitForValue(app.textFields["Text Content"], "editable phrase to change"),
              await edit(app, "Text Content", "replaced editing phrase"),
              await click(app.buttons["Choose TrueType Font…"], "Explicit font resource", app) else { return }
        guard let fontPanel = panel(app), await choose(files.url("editor-font.ttf"), fontPanel, app),
              await waitForValue(app.staticTexts["editor.status"], "Selected AndaleMono") else { return }
        // Actual user-entered frame, inside the 612×792 page, with room for the
        // selected replacement font. Never inflate the producer's ink tolerance.
        guard await fields(app, [("X", "72"), ("Y", "640"), ("Width", "300"), ("Height", "90")]),
              await click(app.buttons["Preview Text Edit"], "Actual Core Text preview", app),
              await click(app.buttons["Cancel"], "Cancel exact preview without a commit", app),
              await waitForValue(app.staticTexts["editor.status"], "Review cancelled. No edit was committed."),
              await waitForValue(app.staticTexts["editor.dirty"], "Unchanged"),
              await click(app.buttons["Preview Text Edit"], "Fresh actual Core Text preview", app),
              await click(app.buttons["Accept Text Preview"], "Explicit exact-preview acceptance", app),
              await committed(app) else { return }
        guard require(app.buttons["Undo"], "Document undo"), require(app.buttons["Redo"], "Document redo") else { return }
        // The app must restore document focus after commit. Do not click the
        // canvas here: Cmd-Z must reach immutable revision history itself.
        app.typeKey("z", modifierFlags: .command)
        guard await waitForValue(app.staticTexts["editor.dirty"], "Unchanged") else { return }
        app.typeKey("z", modifierFlags: [.command, .shift])
        guard await waitForValue(app.staticTexts["editor.dirty"], "Edited"),
              await saveAs(files.url("text-edited-copy.pdf"), app) else { return }
        try await files.checkCopy("text-edited-copy.pdf"); try await files.checkOriginals()
        guard await saveAs(files.url("collision.pdf"), app, expectCollision: true) else { return }
        XCTAssertFalse(app.buttons["Replace"].exists); try await files.checkOriginals()
    }

    func testNativeCoreTextSourceRefusesTextMutationWithoutCommit() async throws {
        // Keep the original CTLine-authored source as an explicit negative.
        // Its real clipPaths=-1 refusal must not become a positive fixture.
        let files = try await EditingOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        guard let app = launch() else { return }; defer { app.terminate() }
        guard await open(files.url("edit-text.pdf"), app), await opened(app, pages: "2"),
              await click(app.buttons["Edit Text"], "Native text editor entry", app),
              await fields(app, [("Hit X", "100"), ("Hit Y", "705")]),
              await click(app.buttons["Select at Coordinates"], "Inspect unsupported source", app),
              await waitForValue(app.staticTexts["editor.status"], "clipPaths=-1 transparent=0 alpha=255 renderMode=0 marks=0"),
              await edit(app, "Text Content", "must not commit"),
              await click(app.buttons["Preview Text Edit"], "Unsupported-source mutation refusal", app) else { return }
        guard require(app.staticTexts["editor.error"], "Honest unsupported selection error"),
              await waitForValue(app.staticTexts["editor.dirty"], "Unchanged") else { return }
        XCTAssertFalse(app.buttons["Accept Text Preview"].exists)
        XCTAssertFalse((app.staticTexts["editor.error"].value as? String)?.isEmpty ?? true)
        try await files.checkOriginals()
    }

    func testNativeImageReplaceWorkflowOnSharedOccurrenceFixture() async throws {
        let files = try await EditingOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        guard let app = launch() else { return }; defer { app.terminate() }
        guard await open(files.url("images.pdf"), app), await opened(app, pages: "1"),
              await click(app.buttons["Edit Text"], "Native inspector entry", app),
              await choice(app, "Tool", "Image"), await hit(app, x: "125", y: "125"),
              await click(app.buttons["Choose Image…"], "Explicit selected image resource", app) else { return }
        guard let imagePanel = panel(app), await choose(files.url("replacement.png"), imagePanel, app),
              await waitForValue(app.staticTexts["editor.status"], "Selected replacement.png"),
              await apply(app), await saveAs(files.url("image-edited-copy.pdf"), app) else { return }
        try await files.checkCopy("image-edited-copy.pdf"); try await files.checkOriginals()
        // Re-hit the CURRENT revision after replacement/save. Extraction uses
        // its actual occurrence and native selected output; no edit delta.
        guard await hit(app, x: "125", y: "125"), await choice(app, "Extraction Format", "PNG"),
              await click(app.buttons["Extract Image…"], "Explicit selected extraction output", app),
              let extractionPanel = panel(app),
              await confirmOutput(files.url("extracted-image.png"), extractionPanel, app),
              await waitForValue(app.staticTexts["editor.status"], "Image extracted to the selected new file. The PDF revision is unchanged."),
              await waitForValue(app.staticTexts["editor.dirty"], "Unchanged") else { return }
        try await files.checkExtractedImage(); try await files.checkOriginals()
    }

    func testNativeLinkAddEditAndAttachmentControls() async throws {
        let files = try await EditingOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        guard let app = launch() else { return }; defer { app.terminate() }
        guard await open(files.url("links.pdf"), app), await opened(app, pages: "2"),
              await click(app.buttons["Edit Text"], "Native inspector entry", app),
              await choice(app, "Tool", "Link"), await choice(app, "Action", "Add"),
              await fields(app, [("X", "350"), ("Y", "600"), ("Width", "150"), ("Height", "30")]),
              await edit(app, "Link URL", "javascript:alert(1)"),
              await click(app.buttons["Apply Edit"], "Unsafe URI refusal", app),
              require(app.staticTexts["editor.error"], "Unsafe URI refusal") else { return }
        XCTAssertFalse((app.staticTexts["editor.error"].value as? String)?.isEmpty ?? true)
        guard await waitForValue(app.staticTexts["editor.dirty"], "Unchanged"),
              await edit(app, "Link URL", "https://example.com/added"), await apply(app),
              await hit(app, x: "360", y: "610"),
              await edit(app, "Link URL", "https://example.com/edited"), await apply(app),
              await hit(app, x: "110", y: "510"),
              let internalDestination = await nativeToggle(app, "Internal Destination"),
              await waitForValue(internalDestination, "1"),
              await edit(app, "Destination Page", "2"),
              await setToggle(app, "Fit Page", on: true), await apply(app),
              await choice(app, "Tool", "Attachment"), await choice(app, "Action", "Add"),
              await click(app.buttons["Choose Attachment…"], "Explicit attachment resource", app) else { return }
        guard let attachmentPanel = panel(app), await choose(files.url("meta.pdf"), attachmentPanel, app),
              await waitForValue(app.staticTexts["editor.status"], "Selected meta.pdf"),
              await apply(app), await saveAs(files.url("links-edited-copy.pdf"), app) else { return }
        let actualSaved = XCTAttachment(data: try await files.read("links-edited-copy.pdf"), uniformTypeIdentifier: "com.adobe.pdf")
        actualSaved.name = "actual-ui-links-saved-copy"; actualSaved.lifetime = .keepAlways; add(actualSaved)
        // DISPLAY-only fallback must not add AP to the saved attachment. The
        // independent reader also verifies exact payload and retained links.
        try await files.checkCopy("links-edited-copy.pdf"); try await files.checkOriginals()
    }

    func testNativeWatermarkBatesAndMetadataEditWithPageRange() async throws {
        let files = try await EditingOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        guard let app = launch() else { return }; defer { app.terminate() }
        guard await open(files.url("presentation.pdf"), app), await opened(app, pages: "3"),
              await click(app.buttons["Edit Text"], "Native inspector entry", app),
              await choice(app, "Tool", "Presentation"), await choice(app, "Action", "Add"),
              await choice(app, "Kind", "Watermark"),
              await fields(app, [("Page Range", "2-3"), ("Presentation Text", "T031 WATERMARK")]),
              await apply(app), await choice(app, "Kind", "Bates"), await choice(app, "Action", "Add"),
              await fields(app, [("Page Range", "2-3"), ("Bates Prefix", "DOC-"), ("Bates Padding", "4"), ("Bates Start", "1")]),
              await apply(app), await choice(app, "Tool", "Metadata"),
              await waitForValue(app.staticTexts["editor.status"], "Current revision metadata. Select the fields to change; empty is an explicit empty value.") else { return }
        for name in ["Change Title", "Change Author", "Change Subject", "Change Keywords"] {
            guard await setToggle(app, name, on: true) else { return }
        }
        guard await fields(app, [("Document Title", "Edited title"), ("Document Author", "Edited author"),
                                 ("Document Subject", "Edited subject"), ("Keywords (comma separated)", "edited, metadata")]),
              await apply(app), await choice(app, "Tool", "Page Geometry"),
              await setToggle(app, "Change Page Size", on: true),
              await fields(app, [("Page Range", "2"), ("Page Width", "600"), ("Page Height", "780"),
                                 ("X", "10"), ("Y", "20"), ("Width", "580"), ("Height", "740")]),
              await apply(app), await saveAs(files.url("presentation-edited-copy.pdf"), app) else { return }
        try await files.checkCopy("presentation-edited-copy.pdf"); try await files.checkOriginals()
    }

    func testNativeBackgroundAddChangeAndSaveKeepsRangeColorAndOmitsTextBaseline() async throws {
        let files = try await EditingOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        guard let app = launch() else { return }; defer { app.terminate() }
        guard await open(files.url("background-editable.pdf"), app), await opened(app, pages: "3"),
              await click(app.buttons["Edit Text"], "Native inspector entry", app),
              await choice(app, "Tool", "Presentation"), await choice(app, "Action", "Add"),
              await choice(app, "Kind", "Background") else { return }
        XCTAssertFalse(app.textFields["Baseline X"].exists); XCTAssertFalse(app.textFields["Baseline Y"].exists)
        XCTAssertFalse(app.textFields["Presentation Text"].exists); XCTAssertFalse(app.textFields["Font Name"].exists)
        guard await edit(app, "Page Range", "2-3"),

              await fields(app, [("Red", "1"), ("Green", "0"), ("Blue", "0")]), await apply(app),
              await click(app.buttons["Edit background: "], "Current tagged background", app),
              await fields(app, [("Red", "0"), ("Blue", "1")]), await apply(app),
              await saveAs(files.url("background-copy.pdf"), app) else { return }
        let bytes = try Data(contentsOf: files.url("background-copy.pdf"))
        let pdf = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: bytes as CFData)!))
        for number in [2, 3] {
            let page = try XCTUnwrap(pdf.page(at: number))
            let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 400, bitsPerComponent: 8,
                bytesPerRow: 1200, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(.init(x: 0, y: 0, width: 300, height: 400))
            context.concatenate(page.getDrawingTransform(.cropBox, rect: .init(x: 0, y: 0, width: 300, height: 400), rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
            let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let index = (390 * 300 + 290) * 4
            XCTAssertEqual(Array(UnsafeBufferPointer(start: data + index, count: 4)), [0, 0, 255, 255])
        }
        try await files.checkOriginals()
    }

    func testNativeImportedPresentationExplicitRowEditUndoRemoveAndSaveCopy() async throws {
        let files = try await EditingOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        guard let app = launch() else { return }; defer { app.terminate() }
        guard await open(files.url("imported-presentation.pdf"), app), await opened(app, pages: "2"),
              await click(app.buttons["Edit Text"], "Native inspector entry", app),
              await choice(app, "Tool", "Presentation"), await choice(app, "Select", "Presentation"),
              await fields(app, [("Hit X", "40"), ("Hit Y", "35")]),
              await click(app.buttons["Select at Coordinates"], "Inspect actual imported primitive", app) else { return }
        // Identifier is the worker's observed token in this owned literal PDF;
        // the app never derives an ordinal from a test expectation.
        let row = app.buttons["editor.imported.pdfium:page-object:0"]
        guard require(row, "Actual worker-observed imported primitive row") else { return }
        XCTAssertEqual(row.value as? String, "Unselected")
        guard await click(row, "Explicit actual imported occurrence", app),
              await waitForValue(row, "Selected"),
              await choice(app, "Kind", "Watermark"), await choice(app, "Action", "Change"),
              await fields(app, [("Presentation Text", "USER_CHOSEN_IMPORTED"), ("Baseline X", "20"), ("Baseline Y", "100")]),
              await apply(app), await saveAs(files.url("imported-edited-copy.pdf"), app) else { return }
        try await files.checkCopy("imported-edited-copy.pdf")
        guard await click(app.buttons["Undo"], "Document revision undo", app),
              await waitForValue(app.staticTexts["editor.dirty"], "Edited"),
              await fields(app, [("Hit X", "40"), ("Hit Y", "35")]),
              await click(app.buttons["Select at Coordinates"], "Fresh current-revision inspection", app),
              require(row, "Fresh actual row after history change") else { return }
        XCTAssertEqual(row.value as? String, "Unselected")
        guard await click(row, "Fresh explicit imported occurrence", app), await waitForValue(row, "Selected"),
              await choice(app, "Kind", "Background"), await choice(app, "Action", "Remove"),
              await apply(app), await saveAs(files.url("imported-removed-copy.pdf"), app) else { return }
        try await files.checkCopy("imported-removed-copy.pdf"); try await files.checkOriginals()
    }

    private func opened(_ app: XCUIApplication, pages: String) async -> Bool {
        guard require(app.staticTexts["reader.pageCount"], "Reader-admitted fixture count"),
              await waitForValue(app.staticTexts["reader.pageCount"], pages) else { return false }
        return await waitForValue(app.staticTexts["reader.status"], "Page displayed")
    }
    private func choice(_ app: XCUIApplication, _ label: String, _ value: String) async -> Bool {
        let picker = app.popUpButtons[label]
        guard await click(picker, "Native picker " + label, app),
              await click(app.menuItems[value].firstMatch, "Explicit option " + value, app) else { return false }
        return await waitForValue(picker, value)
    }
    private func hit(_ app: XCUIApplication, x: String, y: String) async -> Bool {
        guard await fields(app, [("Hit X", x), ("Hit Y", y)]),
              await click(app.buttons["Select at Coordinates"], "Actual current-revision hit test", app) else { return false }
        return await waitForValue(app.staticTexts["editor.status"], "Selected " + (app.popUpButtons["Select"].value as? String ?? "text").lowercased())
    }
    private func apply(_ app: XCUIApplication) async -> Bool {
        guard await click(app.buttons["Apply Edit"], "Typed editor action", app) else { return false }
        return await committed(app)
    }
    private func committed(_ app: XCUIApplication) async -> Bool {
        guard await waitForValue(app.staticTexts["editor.status"], "Edit committed. Save creates a new copy."),
              await waitForValue(app.staticTexts["editor.dirty"], "Edited"),
              await ready(app.buttons["editor.apply"], "Completed editor operation", app) else { return false }
        XCTAssertFalse(app.staticTexts["editor.error"].exists, "A successful prior dirty state cannot hide the current operation's refusal")
        return !app.staticTexts["editor.error"].exists
    }
    private func fields(_ app: XCUIApplication, _ values: [(String, String)]) async -> Bool {
        for (label, value) in values { if !(await edit(app, label, value)) { return false } }
        return true
    }

    private func edit(_ app: XCUIApplication, _ label: String, _ value: String) async -> Bool {
        let field = app.textFields[label]
        guard await ready(field, "Native field " + label, app) else { return false }
        replace(field, value)
        // End the native edit before leaving the field (numeric formatters and
        // the draft's preview invalidation must consume the actual new value).
        field.typeKey(.tab, modifierFlags: [])
        return await waitForValue(field, value)
    }
    private func setToggle(_ app: XCUIApplication, _ label: String, on: Bool) async -> Bool {
        guard let toggle = await nativeToggle(app, label),
              await ready(toggle, "Native toggle " + label, app) else { return false }
        let expected = on ? "1" : "0"
        if publicValue(toggle) != expected { toggle.click() }
        return await waitForValue(toggle, expected)
    }
    private func nativeToggle(_ app: XCUIApplication, _ label: String) async -> XCUIElement? {
        let checkbox = app.checkBoxes[label]
        if checkbox.exists { return checkbox }
        let namedSwitch = app.switches[label]
        if namedSwitch.exists { return namedSwitch }
        // The captured macOS grouped Form exposes a separate row label and an
        // unlabeled Switch, not a CheckBox. Bind only the unique same-row native
        // switch inside this inspector; never pick an arbitrary control/index.
        let form = app.scrollViews["editor.form"]
        let labels = form.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", label, label))
        let row = labels.firstMatch
        guard await ready(row, "Native toggle row " + label, app) else { return nil }
        guard labels.count == 1 else { XCTFail("Ambiguous native toggle label: " + label); return nil }
        let frame = row.frame
        let matches = form.switches.allElementsBoundByIndex.filter {
            $0.exists && $0.frame.minY < frame.maxY && $0.frame.maxY > frame.minY
        }
        guard matches.count == 1 else { XCTFail("Missing or ambiguous same-row native switch: " + label); return nil }
        return matches[0]
    }
    private func click(_ control: XCUIElement, _ description: String, _ app: XCUIApplication) async -> Bool {
        guard await ready(control, description, app) else { return false }
        control.click(); return true
    }
    private func ready(_ control: XCUIElement, _ description: String, _ app: XCUIApplication) async -> Bool {
        let form = app.scrollViews["editor.form"]
        // Native grouped Form lazily materializes expanded children below its
        // viewport. Search only this declared inspector, never the PDF canvas.
        if !control.exists, form.exists, !app.sheets.firstMatch.exists {
            for _ in 0..<8 {
                if control.exists { break }
                form.scroll(byDeltaX: 0, deltaY: -240)
            }
        }
        guard require(control, description) else { return false }
        // The observed native Form is a ScrollView containing the Tool popup.
        // Scroll only that form, using actual frames; footer/toolbar/sheet/menu
        // controls remain outside it. No guessed screen coordinates or sleeps.

        // Native popup menus are AX descendants of their originating control,
        // but their actionable windows legitimately extend beyond the form.
        let inForm = control.elementType != .menuItem && form.exists && form.descendants(matching: control.elementType).matching(
            NSPredicate(format: "identifier == %@ AND label == %@", control.identifier, control.label)).count > 0
        func fullyVisible() -> Bool {
            control.isHittable && (!inForm || form.frame.insetBy(dx: 0, dy: 4).contains(control.frame))
        }
        for _ in 0..<12 {
            if fullyVisible() { break }
            guard inForm, !app.sheets.firstMatch.exists, control.elementType != .menuItem else { break }
            let viewport = form.frame, target = control.frame
            guard !viewport.isEmpty, !target.isEmpty else { break }
            if target.minY < viewport.minY + 4 { form.scroll(byDeltaX: 0, deltaY: 240) }
            else if target.maxY > viewport.maxY - 4 { form.scroll(byDeltaX: 0, deltaY: -240) }
            else { break }
        }
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            control.exists && control.isEnabled && fullyVisible()
        }, object: control)
        let result = await XCTWaiter.fulfillment(of: [condition], timeout: 2)
        if result != .completed {
            let attachment = XCTAttachment(string: description + "\n" + control.debugDescription + "\n" + form.debugDescription)
            attachment.name = "scoped-control-not-actionable"; attachment.lifetime = .keepAlways; add(attachment)
        }
        XCTAssertEqual(result, .completed, "Required native control not actionable: " + description)
        return result == .completed
    }
    private func launch() -> XCUIApplication? {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        app.activate()
        guard app.wait(for: .runningForeground, timeout: 5) else {
            XCTFail("App did not reach foreground after launch"); app.terminate(); return nil
        }
        return app
    }
    private func require(_ control: XCUIElement, _ description: String) -> Bool {
        guard control.waitForExistence(timeout: 2) else {
            XCTFail("Missing required control: " + description); return false
        }
        return true
    }
    private func panel(_ app: XCUIApplication) -> XCUIElement? {
        let sheet = app.sheets.firstMatch
        if sheet.waitForExistence(timeout: 2) { return sheet }
        let dialog = app.dialogs.firstMatch
        if dialog.waitForExistence(timeout: 1) { return dialog }
        XCTFail("Missing native NSOpenPanel/NSSavePanel after document command")
        return nil
    }
    private func open(_ url: URL, _ app: XCUIApplication) async -> Bool {
        app.typeKey("o", modifierFlags: .command)
        guard let panel = panel(app) else { return false }
        return await choose(url, panel, app)
    }
    private func goTo(_ url: URL, _ app: XCUIApplication) async -> Bool {
        app.typeKey("g", modifierFlags: [.command, .shift])
        // Native macOS 27 Go to Folder AX hierarchy, observed in the signed UI
        // receipt: GoToWindow sheet -> PathTextField (not the older combo role).
        // Resolve the stable field from the current app tree. A query rooted
        // in the transient GoToWindow can throw a missing-ancestor snapshot
        // failure while that native sheet is already disappearing.
        let path = app.descendants(matching: .textField).matching(identifier: "PathTextField").firstMatch
        guard require(path, "Native Go to Folder path entry") else { return false }
        path.click(); path.typeKey("a", modifierFlags: .command)
        path.typeKey(.delete, modifierFlags: [])
        guard await waitForValue(path, "", timeout: 5) else { return false }
        // Owner-approved, test-owned paths only. Never read or restore existing
        // clipboard contents. Preserve a newer user copy rather than clearing it.
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(url.path, forType: .string) else {
            XCTFail("Could not write the owned fixture path for native paste")
            return false
        }
        let ownedChange = pasteboard.changeCount
        defer { if pasteboard.changeCount == ownedChange { pasteboard.clearContents() } }
        path.typeKey("v", modifierFlags: .command)
        // Native paste still uses the ordinary panel and exact public value.
        // Never confirm an unrelated path or change the worker deadline.
        guard await waitForValue(path, url.path, timeout: 10) else { return false }
        path.typeKey(.return, modifierFlags: [])
        // Native panel transition only, not the worker/first-readable deadline.
        // Keep querying the live app tree rather than a retired sheet handle.
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            app.descendants(matching: .textField).matching(identifier: "PathTextField").count == 0
        }, object: app)
        let result = await XCTWaiter.fulfillment(of: [dismissed], timeout: 10)
        XCTAssertEqual(result, .completed, "Native Go to Folder must dismiss after exact-path confirmation")
        return result == .completed
    }
    private func choose(_ url: URL, _ panel: XCUIElement, _ app: XCUIApplication) async -> Bool {
        guard await goTo(url, app) else { return false }
        guard require(panel.buttons["Open"], "Native Open confirmation") else { return false }
        panel.buttons["Open"].click()
        return true
    }
    private func saveAs(_ url: URL, _ app: XCUIApplication, expectCollision: Bool = false) async -> Bool {
        app.typeKey("s", modifierFlags: [.command, .shift])
        guard let panel = panel(app) else { return false }
        guard await confirmOutput(url, panel, app, expectCollision: expectCollision) else { return false }
        if expectCollision {
            guard require(app.staticTexts["reader.error"], "Existing filename refusal; choose a new filename") else { return false }
            XCTAssertFalse(app.buttons["Replace"].exists)
        } else {
            guard await waitForValue(app.staticTexts["reader.saveStatus"], "Saved copy"),
                  await waitForValue(app.staticTexts["editor.dirty"], "Unchanged") else { return false }
        }
        return true
    }
    private func confirmOutput(_ url: URL, _ panel: XCUIElement, _ app: XCUIApplication, expectCollision: Bool = false) async -> Bool {
        guard await goTo(url.deletingLastPathComponent(), app) else { return false }
        let name = panel.textFields["saveAsNameTextField"]
        guard await ready(name, "Native Save As filename", app) else { return false }
        replace(name, url.lastPathComponent)
        guard await waitForValue(name, url.lastPathComponent) else { return false }
        // Wait for the actual selected filename's asynchronous preflight. The
        // app's ordinary no-overwrite delegate stays the publication front end.
        let refusal = expectCollision ? "A file already uses that name. Choose another name for the new copy." : ""
        guard await waitForValue(panel.staticTexts["reader.error"], refusal),
              await click(panel.buttons["Save"], "Native Save new-copy confirmation", app) else { return false }
        if !expectCollision { return await waitForAbsence(panel) }
        return true
    }
    @discardableResult private func waitForValue(_ control: XCUIElement, _ expected: String, timeout: TimeInterval = 2) async -> Bool {
        // The real worker completes asynchronously. Await the required public
        // value, not an arbitrary sleep or an assertion on the prior result.
        if publicValue(control) == expected { return true }
        let predicate = NSPredicate { _, _ in self.publicValue(control) == expected }
        let condition = XCTNSPredicateExpectation(predicate: predicate, object: control)
        let result = await XCTWaiter.fulfillment(of: [condition], timeout: timeout)
        if result != .completed {
            let diagnostic = XCTAttachment(string: "Expected owned-test value: \(expected)\nActual control value: \(String(describing: control.value))\n\(control.debugDescription)")
            diagnostic.name = "scoped-control-value-mismatch"; diagnostic.lifetime = .keepAlways
            add(diagnostic)
        }
        XCTAssertEqual(result, .completed, "Required public control value was not reached")
        return result == .completed
    }
    private func publicValue(_ control: XCUIElement) -> String? {
        guard control.exists else { return nil }
        if let text = control.value as? String { return text }
        // Native macOS switches expose NSNumber Boolean values. Admit only
        // exact 0/1 on toggle roles; text/status expectations stay byte-exact.
        if control.elementType == .switch || control.elementType == .checkBox,
           let number = control.value as? NSNumber,
           number.doubleValue == 0 || number.doubleValue == 1 {
            return number.doubleValue == 1 ? "1" : "0"
        }
        return nil
    }
    @discardableResult private func waitForAbsence(_ control: XCUIElement) async -> Bool {
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: control)
        let result = await XCTWaiter.fulfillment(of: [condition], timeout: 2)
        XCTAssertEqual(result, .completed)
        return result == .completed
    }
    private func replace(_ field: XCUIElement, _ text: String) {
        field.click(); field.typeKey("a", modifierFlags: .command); field.typeText(text)
    }
    private func actionableFailure(_ app: XCUIApplication) -> Bool {
        guard require(app.staticTexts["reader.error"], "Actionable selected-file error") else { return false }
        let message = app.staticTexts["reader.error"].value as? String
        XCTAssertFalse(message?.isEmpty ?? true)
        return require(app.buttons["Choose Another File"], "Explicit reselection action")
    }
}

// UI-target owned fixtures; never app or worker. The original constructors stay
// intact; only the supported text positive opts into an additive literal PDF.
nonisolated struct EditingOwnedFixtures: Sendable {
    let root: URL
    let originals: [String: Data]
    enum Failure: Error { case fixture, changedOriginal, invalidOutput, missingFont, internationalFixture, imageFixture, linkFixture, linkCountFixture, linkURLFixture, linkDestinationFixture, metadataFixture }
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }

    @concurrent static func make(includeUIFont: Bool = false, includeEditableUIText: Bool = false) async throws -> Self {
        guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw Failure.fixture }
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("T031-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            var files = [String: Data]()
            files["edit-text.pdf"] = try pdf(["editable phrase to change", "unrelated page text stays"])
            if includeEditableUIText { files["ui-editable-text.pdf"] = editableUITextPDF() }
            files["intl.pdf"] = try pdf([""]) { context, _ in
                try draw("שלום עולם", font: "Arial Hebrew", at: CGPoint(x: 72, y: 700), context)
                try draw("日本語のテキスト", font: "Hiragino Sans", at: CGPoint(x: 72, y: 650), context)
            }
            let image = try bitmap(red: 0.85, green: 0.1, blue: 0.2)
            files["images.pdf"] = try pdf([""]) { context, _ in
                context.draw(image, in: CGRect(x: 100, y: 100, width: 50, height: 50))
                context.draw(image, in: CGRect(x: 400, y: 100, width: 50, height: 50))
            }
            files["links.pdf"] = try linksPDF()
            files["imported-presentation.pdf"] = Self.importedPresentationPDF()
            files["background-editable.pdf"] = Self.backgroundPresentationPDF()
            files["presentation.pdf"] = try pdf(["presentation page one", "presentation page two", "presentation page three"])
            guard let metadata = PDFDocument(data: try pdf(["metadata page"])) else { throw Failure.fixture }
            metadata.documentAttributes = [PDFDocumentAttribute.titleAttribute: "Original title", PDFDocumentAttribute.authorAttribute: "Synthetic author",
                PDFDocumentAttribute.subjectAttribute: "Synthetic subject", PDFDocumentAttribute.keywordsAttribute: ["synthetic", "editing"]]
            files["meta.pdf"] = try requiredData(metadata)
            files["collision.pdf"] = try pdf(["existing destination stays"])
            let replacement = NSBitmapImageRep(cgImage: try bitmap(red: 0.1, green: 0.2, blue: 0.85))
            guard let png = replacement.representation(using: .png, properties: [:]) else { throw Failure.fixture }
            files["replacement.png"] = png
            if includeUIFont {
                let selectedFont = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf")
                let fontBytes = try Data(contentsOf: selectedFont)
                guard fontBytes.count <= 262_144, fontBytes.prefix(4) == Data([0, 1, 0, 0]) else { throw Failure.missingFont }
                files["editor-font.ttf"] = fontBytes
            }
            for (name, data) in files { try data.write(to: root.appendingPathComponent(name), options: .withoutOverwriting) }
            let result = Self(root: root, originals: files)
            try result.checkInputs()
            return result
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
    @concurrent func read(_ name: String) async throws -> Data { try Data(contentsOf: url(name)) }
    @concurrent func checkCopy(_ name: String) async throws { try checkOutput(name) }
    @concurrent func checkExtractedImage() async throws {
        try checkExtractedImageOutput()
    }
    @concurrent func checkUntouchedImage(_ output: Data) async throws {
        let before = try Self.render(originals["images.pdf"]!), after = try Self.render(output)
        for y in 100..<150 { for x in 400..<450 {
            guard Self.pixel(before, x, y) == Self.pixel(after, x, y) else { throw Failure.imageFixture }
        } }
    }
    @concurrent func checkOriginals() async throws {
        for (name, expected) in originals {
            let actual = try Data(contentsOf: url(name))
            guard Self.hash(actual) == Self.hash(expected), actual == expected else { throw Failure.changedOriginal }
        }
    }
    /// LIFO teardown checks all original bytes and any produced copies before cleanup,
    /// including early assertion/throw paths. Only this unique root is removed.
    @concurrent func finish() async throws {
        var failure: (any Error)?
        if chmod(root.path, 0o700) != 0 { failure = Failure.fixture }
        for (name, expected) in originals {
            do {
                guard chmod(url(name).path, 0o600) == 0 else { throw Failure.fixture }
                let actual = try Data(contentsOf: url(name))
                guard Self.hash(actual) == Self.hash(expected), actual == expected else { throw Failure.changedOriginal }
            } catch { failure = error }
        }
        for name in ["edited-copy.pdf", "text-edited-copy.pdf", "image-edited-copy.pdf", "links-edited-copy.pdf", "presentation-edited-copy.pdf", "imported-edited-copy.pdf", "imported-removed-copy.pdf"] {
            if FileManager.default.fileExists(atPath: url(name).path) {
                do { try checkOutput(name) } catch { failure = error }
            }
        }
        if FileManager.default.fileExists(atPath: url("extracted-image.png").path) {
            do { try checkExtractedImageOutput() } catch { failure = error }
        }
        do { try FileManager.default.removeItem(at: root) } catch { failure = error }
        if let failure { throw failure }
    }
    private func checkInputs() throws {
        try Self.checkText(originals["edit-text.pdf"]!, ["editable phrase to change", "unrelated page text stays"])
        if let text = originals["ui-editable-text.pdf"] {
            try Self.checkText(text, ["editable phrase to change", "unrelated page text stays"])
        }
        do { try Self.checkText(originals["intl.pdf"]!, ["שלום עולם"]) }
        catch { throw Failure.internationalFixture }
        guard let international = PDFDocument(data: originals["intl.pdf"]!),
              international.page(at: 0)?.string?.contains("日本語のテキスト") == true else { throw Failure.internationalFixture }
        try Self.checkText(originals["presentation.pdf"]!, ["presentation page one", "presentation page two", "presentation page three"])
        let pixels = try Self.render(originals["images.pdf"]!)
        for x in [125, 425] {
            let color = Self.pixel(pixels, x, 125)
            guard color[0] > 150, color[1] < 100, color[2] < 100 else { throw Failure.imageFixture }
        }
        guard let links = PDFDocument(data: originals["links.pdf"]!), links.pageCount == 2,
              let annotations = links.page(at: 0)?.annotations else { throw Failure.linkFixture }
        guard annotations.count == 2 else { throw Failure.linkCountFixture }
        guard annotations.contains(where: { $0.url?.absoluteString == "https://example.com/path" }) else { throw Failure.linkURLFixture }
        guard annotations.contains(where: { annotation in
            guard let page = (annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination)?.page else { return false }
            return links.index(for: page) == 1
        }) else { throw Failure.linkDestinationFixture }
        guard let metadata = PDFDocument(data: originals["meta.pdf"]!), let attributes = metadata.documentAttributes,
              attributes[PDFDocumentAttribute.titleAttribute] as? String == "Original title",
              attributes[PDFDocumentAttribute.authorAttribute] as? String == "Synthetic author",
              attributes[PDFDocumentAttribute.subjectAttribute] as? String == "Synthetic subject",
              attributes[PDFDocumentAttribute.keywordsAttribute] as? [String] == ["synthetic", "editing"] else { throw Failure.metadataFixture }
    }
    private func checkOutput(_ name: String) throws {
        let bytes = try Data(contentsOf: url(name))
        switch name {
        case "edited-copy.pdf", "text-edited-copy.pdf":
            try Self.checkText(bytes, ["replaced editing phrase", "unrelated page text stays"])
            guard PDFDocument(data: bytes)?.page(at: 0)?.string?.contains("editable phrase to change") == false else { throw Failure.invalidOutput }
            let source = originals["ui-editable-text.pdf"] ?? originals["edit-text.pdf"]!
            guard let original = PDFDocument(data: source), let saved = PDFDocument(data: bytes),
                  saved.page(at: 1)?.string == original.page(at: 1)?.string,
                  try Self.render(bytes, page: 2) == Self.render(source, page: 2),
                  try Self.pageContent(bytes, page: 2) == Self.pageContent(source, page: 2) else { throw Failure.invalidOutput }
        case "image-edited-copy.pdf":
            guard PDFDocument(data: bytes)?.pageCount == 1 else { throw Failure.invalidOutput }
            let before = try Self.render(originals["images.pdf"]!), after = try Self.render(bytes)
            // Independent pixel comparison over BOTH complete occurrence rectangles.
            for y in 100..<150 { for x in 400..<450 {
                guard Self.pixel(before, x, y) == Self.pixel(after, x, y) else { throw Failure.invalidOutput }
            } }
            let changed = Self.pixel(after, 125, 125)
            guard changed[2] > 150, changed[0] < 100 else { throw Failure.invalidOutput }
        case "links-edited-copy.pdf":
            guard let document = PDFDocument(data: bytes), document.pageCount == 2,
                  let annotations = document.page(at: 0)?.annotations,
                  annotations.contains(where: { $0.url?.absoluteString == "https://example.com/edited" }),
                  !annotations.contains(where: { $0.url?.scheme == "javascript" }),
                  annotations.contains(where: { $0.type == "FileAttachment" }),
                  annotations.contains(where: { a in (a.destination ?? (a.action as? PDFActionGoTo)?.destination)?.page.map { document.index(for: $0) == 1 } ?? false }) else {
                throw Failure.invalidOutput
            }
            guard let provider = CGDataProvider(data: bytes as CFData), let saved = CGPDFDocument(provider),
                  let page = saved.page(at: 1)?.dictionary else { throw Failure.invalidOutput }
            var annots: CGPDFArrayRef?; guard CGPDFDictionaryGetArray(page, "Annots", &annots), let annots else { throw Failure.invalidOutput }
            var observedPayloads = [Data]()
            for i in 0..<CGPDFArrayGetCount(annots) {
                var annotation: CGPDFDictionaryRef?, kind: UnsafePointer<CChar>?
                guard CGPDFArrayGetDictionary(annots, i, &annotation), let annotation,
                      CGPDFDictionaryGetName(annotation, "Subtype", &kind), let kind else { throw Failure.invalidOutput }
                if String(cString: kind) != "FileAttachment" { continue }
                var fs: CGPDFDictionaryRef?, ef: CGPDFDictionaryRef?, stream: CGPDFStreamRef?, ap: CGPDFObjectRef?
                guard !CGPDFDictionaryGetObject(annotation, "AP", &ap), CGPDFDictionaryGetDictionary(annotation, "FS", &fs), let fs,
                      CGPDFDictionaryGetDictionary(fs, "EF", &ef), let ef, CGPDFDictionaryGetStream(ef, "F", &stream), let stream else { throw Failure.invalidOutput }
                var format = CGPDFDataFormat.raw
                guard let payload = CGPDFStreamCopyData(stream, &format), format == .raw else { throw Failure.invalidOutput }
                observedPayloads.append(payload as Data)
            }
            guard observedPayloads == [originals["meta.pdf"]!],
                  PDFDocument(data: bytes)?.page(at: 0)?.annotations.contains(where: { $0.url?.absoluteString == "https://example.com/path" }) == true else { throw Failure.invalidOutput }
            // The explicitly edited internal link retains page 2 and the real
            // user-selected Fit destination, independently of model values.
            try Self.checkSelectedFit(bytes)
            guard try Self.pageContent(bytes, page: 2) == Self.pageContent(originals["links.pdf"]!, page: 2),
                  try Self.render(bytes, page: 2) == Self.render(originals["links.pdf"]!, page: 2) else { throw Failure.invalidOutput }
        case "imported-edited-copy.pdf", "imported-removed-copy.pdf":
            guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider), document.numberOfPages == 2,
                  let source = originals["imported-presentation.pdf"], let sourceProvider = CGDataProvider(data: source as CFData),
                  let original = CGPDFDocument(sourceProvider) else { throw Failure.invalidOutput }
            func content(_ document: CGPDFDocument, _ index: Int) throws -> Data {
                guard let dictionary = document.page(at: index)?.dictionary else { throw Failure.invalidOutput }
                var value: CGPDFStreamRef?, format = CGPDFDataFormat.raw
                guard CGPDFDictionaryGetStream(dictionary, "Contents", &value), let value,
                      let data = CGPDFStreamCopyData(value, &format) else { throw Failure.invalidOutput }; return data as Data
            }
            guard try content(document, 2) == content(original, 2) else { throw Failure.invalidOutput }
            if name == "imported-edited-copy.pdf" {
                guard PDFDocument(data: bytes)?.page(at: 0)?.string?.contains("USER_CHOSEN_IMPORTED") == true else { throw Failure.invalidOutput }
            } else {
                guard try Self.render(bytes) == [UInt8](repeating: 255, count: 612 * 792 * 4) else { throw Failure.invalidOutput }
            }
        case "presentation-edited-copy.pdf":
            guard let document = PDFDocument(data: bytes), document.pageCount == 3,
                  document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Edited title",
                  document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == "Edited author",
                  document.documentAttributes?[PDFDocumentAttribute.subjectAttribute] as? String == "Edited subject",
                  document.documentAttributes?[PDFDocumentAttribute.keywordsAttribute] as? [String] == ["edited", "metadata"],
                  document.page(at: 0)?.string?.contains("T031 WATERMARK") == false,
                  document.page(at: 0)?.string?.contains("DOC-") == false else { throw Failure.invalidOutput }
            for (page, number) in [(1, "DOC-0001"), (2, "DOC-0002")] {
                guard let text = document.page(at: page)?.string, text.contains("T031 WATERMARK"), text.contains(number) else {
                    throw Failure.invalidOutput
                }
            }
            guard document.page(at: 1)?.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 600, height: 780),
                  document.page(at: 1)?.bounds(for: .cropBox) == CGRect(x: 10, y: 20, width: 580, height: 740),
                  let original = PDFDocument(data: originals["presentation.pdf"]!) else { throw Failure.invalidOutput }
            for page in [0, 2] {
                guard document.page(at: page)?.bounds(for: .mediaBox) == original.page(at: page)?.bounds(for: .mediaBox),
                      document.page(at: page)?.bounds(for: .cropBox) == original.page(at: page)?.bounds(for: .cropBox),
                      document.page(at: page)?.rotation == original.page(at: page)?.rotation else { throw Failure.invalidOutput }
            }
            guard try Self.pageContent(bytes, page: 1) == Self.pageContent(originals["presentation.pdf"]!, page: 1),
                  try Self.render(bytes) == Self.render(originals["presentation.pdf"]!) else { throw Failure.invalidOutput }
        default: throw Failure.invalidOutput
        }
    }
    private static func requiredData(_ document: PDFDocument) throws -> Data {
        guard let data = document.dataRepresentation() else { throw Failure.fixture }
        return data
    }
    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private func checkExtractedImageOutput() throws {
        let bytes = try Data(contentsOf: url("extracted-image.png"))
        guard bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              let actual = NSBitmapImageRep(data: bytes), let expected = NSBitmapImageRep(data: originals["replacement.png"]!),
              actual.pixelsWide == 50, actual.pixelsHigh == 50 else { throw Failure.invalidOutput }
        for y in 0..<50 { for x in 0..<50 {
            guard let a = actual.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                  let b = expected.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                  a.redComponent == b.redComponent,
                  a.greenComponent == b.greenComponent,
                  a.blueComponent == b.blueComponent,
                  a.alphaComponent == 1 else { throw Failure.invalidOutput }
        } }
    }
    private static func pageContent(_ bytes: Data, page index: Int) throws -> Data {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: index)?.dictionary else { throw Failure.invalidOutput }
        var stream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(page, "Contents", &stream), let stream,
              let data = CGPDFStreamCopyData(stream, &format) else { throw Failure.invalidOutput }
        return data as Data
    }
    /// Minimal ordinary Type1/Helvetica text, with the same unrotated matrix
    /// shape as the qualified T033 fixture. No CTLine output, synthetic font,
    /// clipping, transparency, annotations, appearance generation or repair.
    /// Parent must prove BOTH reader paint and T033 edit on these actual bytes.
    private static func editableUITextPDF() -> Data {
        let texts = ["editable phrase to change", "unrelated page text stays"]
        let bodies = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"] + texts.map { text in
                let ink = "BT /F1 18 Tf 1 0 0 1 72 700 Tm (\(text)) Tj ET\n"
                return "<< /Length \(ink.utf8.count) >>\nstream\n" + ink + "endstream"
            }
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (i, body) in bodies.enumerated() {
            offsets.append(data.count); data.append(Data("\(i + 1) 0 obj\n\(body)\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 8\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size 8 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
    /// PDFKit-authored link annotations serialize a degenerate zero-area /AP
    /// and a /DA key; the shipped read-only display profile correctly refuses
    /// that unprovable appearance form. Hand-author classic-xref bytes instead so
    /// every annotation key is owned and stays inside the static-border link
    /// admission profile: no /AP, only /A URI and /A GoTo actions. Independent
    /// PDFKit readback still verifies both links before any port/UI call.
    private static func backgroundPresentationPDF() -> Data {
        // Literal counterpart of the qualified native presentation fixture.
        // Keep the Core Graphics-produced source as a separate refusal input.
        var bodies = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 3 /Kids [3 0 R 4 0 R 5 0 R] >>"]
        for index in 0..<3 {
            bodies.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [0 0 300 400] /Resources << >> /Contents \(6 + index) 0 R >>")
        }
        for index in 0..<3 {
            let paint = "q \(index == 1 ? "0 0 1" : "1 0 0") rg \(20 + index * 10) 20 40 30 re f Q\n"
            bodies.append("<< /Length \(paint.utf8.count) >>\nstream\n" + paint + "endstream")
        }
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, body) in bodies.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n\(body)\nendobj\n".utf8))
        }
        let xref = data.count
        var tail = "xref\n0 \(bodies.count + 1)\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size \(bodies.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        data.append(Data(tail.utf8)); return data
    }
    private static func importedPresentationPDF() -> Data {
        let paints = ["q 1 0 0 rg 20 20 40 30 re f Q\n", "q 0 0 1 rg 30 20 40 30 re f Q\n"]
        let bodies = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> /Contents 5 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << >> /Contents 6 0 R >>"] +
            paints.map { "<< /Length \($0.utf8.count) >>\nstream\n" + $0 + "endstream" }
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (i, body) in bodies.enumerated() { offsets.append(data.count); data.append(Data("\(i+1) 0 obj\n\(body)\nendobj\n".utf8)) }
        let xref = data.count; var tail = "xref\n0 7\n0000000000 65535 f \n"
        for offset in offsets.dropFirst() { tail += String(format: "%010d 00000 n \n", offset) }
        tail += "trailer\n<< /Size 7 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        data.append(Data(tail.utf8)); return data
    }

    static func checkSelectedFit(_ bytes: Data) throws {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider), document.numberOfPages == 2,
              let page = document.page(at: 1)?.dictionary else { throw Failure.invalidOutput }
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(page, "Annots", &array), let annots = array else { throw Failure.invalidOutput }
    var sawFit = 0
    for i in 0..<CGPDFArrayGetCount(annots) {
        var annotation: CGPDFDictionaryRef?, action: CGPDFDictionaryRef?, destination: CGPDFArrayRef?
        guard CGPDFArrayGetDictionary(annots, i, &annotation), let annotation else { throw Failure.invalidOutput }
        var rect: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(annotation, "Rect", &rect), let rect, CGPDFArrayGetCount(rect) == 4 else { throw Failure.invalidOutput }
        var bounds = [CGFloat](repeating: 0, count: 4)
        for j in bounds.indices { guard CGPDFArrayGetNumber(rect, j, &bounds[j]) else { throw Failure.invalidOutput } }
        guard bounds == [100, 500, 250, 530] else { continue }
        // Both existing admitted representations are explicit local
        // destinations. The typed Fit writer uses /Dest, not /A /D.
        if CGPDFDictionaryGetArray(annotation, "Dest", &destination) {
            var other: CGPDFObjectRef?
            guard !CGPDFDictionaryGetObject(annotation, "A", &other) else { throw Failure.invalidOutput }
        } else {
            var conflictingDestination: CGPDFObjectRef?
            guard !CGPDFDictionaryGetObject(annotation, "Dest", &conflictingDestination) else { throw Failure.invalidOutput }
            var kind: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetDictionary(annotation, "A", &action), let action,
                  CGPDFDictionaryGetName(action, "S", &kind), let kind, String(cString: kind) == "GoTo",
                  CGPDFDictionaryGetArray(action, "D", &destination) else { throw Failure.invalidOutput }
        }
        guard let destination, CGPDFArrayGetCount(destination) == 2 else { throw Failure.invalidOutput }
        var mode: UnsafePointer<CChar>?
        guard CGPDFArrayGetName(destination, 1, &mode), let mode, String(cString: mode) == "Fit" else { throw Failure.invalidOutput }
        sawFit += 1
    }
    guard sawFit == 1 else { throw Failure.invalidOutput }
    }
    static func fitOracleFixture(_ target: String, destType: CGPDFObjectType?, hasAction: Bool) throws -> Data {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << >> /Contents 6 0 R /Annots [5 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << >> /Contents 6 0 R >>",
            "<< /Type /Annot /Subtype /Link /Rect [100 500 250 530] /Border [0 0 1] " + target + " >>",
            "<< /Length 0 >>\nstream\nendstream"
        ]
        var data = Data("%PDF-1.4\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(data.count)
            data.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 7\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size 7 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        // Construction/parsing/property checks occur OUTSIDE the refusal assertion.
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider), document.numberOfPages == 2,
              let page = document.page(at: 1)?.dictionary else { throw Failure.invalidOutput }
        var annots: CGPDFArrayRef?, annotation: CGPDFDictionaryRef?, dest: CGPDFObjectRef?, action: CGPDFObjectRef?
        guard CGPDFDictionaryGetArray(page, "Annots", &annots), let annots, CGPDFArrayGetCount(annots) == 1,
              CGPDFArrayGetDictionary(annots, 0, &annotation), let annotation else { throw Failure.invalidOutput }
        let present = CGPDFDictionaryGetObject(annotation, "Dest", &dest)
        guard present == (destType != nil), CGPDFDictionaryGetObject(annotation, "A", &action) == hasAction else { throw Failure.invalidOutput }
        if let destType { guard let dest, CGPDFObjectGetType(dest) == destType else { throw Failure.invalidOutput } }
        return data
    }
    private static func linksPDF() throws -> Data {
        var objects = [Int: String](), order: [Int] = []
        func object(_ id: Int, _ body: String) { objects[id] = body; order.append(id) }
        func stream(_ text: String) -> String {
            let content = "BT\n/F1 14 Tf\n72 700 Td\n(\(text)) Tj\nET\n"
            return "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"
        }
        object(1, "<< /Type /Catalog /Pages 2 0 R >>")
        object(2, "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>")
        object(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R /Annots [7 0 R 8 0 R] >>")
        object(4, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 9 0 R >>")
        object(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        object(6, stream("links page"))
        object(7, "<< /Type /Annot /Subtype /Link /Rect [100 600 250 630] /F 4 /Border [0 0 1] /A 10 0 R >>")
        object(8, "<< /Type /Annot /Subtype /Link /Rect [100 500 250 530] /F 4 /Border [0 0 1] /A 11 0 R >>")
        object(9, stream("internal destination"))
        object(10, "<< /S /URI /URI (https://example.com/path) >>")
        object(11, "<< /S /GoTo /D [4 0 R /XYZ 72 700 null] >>")
        var bytes = Data("%PDF-1.4\n".utf8)
        var offsets = [Int: Int]()
        for id in order {
            offsets[id] = bytes.count
            bytes.append(Data("\(id) 0 obj\n\(objects[id]!)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(order.count + 1)\n0000000000 65535 f \n".utf8))
        for id in order {
            bytes.append(Data(String(format: "%010d 00000 n \n", offsets[id]!).utf8))
        }
        bytes.append(Data("trailer\n<< /Size \(order.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    private static func checkText(_ data: Data, _ expected: [String]) throws {
        guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount == expected.count else { throw Failure.fixture }
        for (index, text) in expected.enumerated() {
            guard let page = document.page(at: index), page.string?.contains(text) == true,
                  page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 612, height: 792) else { throw Failure.fixture }
        }
    }
    private static func draw(_ text: String, font name: String, at point: CGPoint, _ context: CGContext) throws {
        let font = CTFontCreateWithName(name as CFString, 14, nil)
        // Core Text substitutes missing fonts instead of returning nil. Verify the
        // resolved family and glyph coverage explicitly, rather than accepting fallback.
        let family = CTFontCopyFamilyName(font) as String
        guard family.caseInsensitiveCompare(name) == .orderedSame else { throw Failure.missingFont }
        var characters = Array(text.utf16), glyphs = [CGGlyph](repeating: 0, count: text.utf16.count)
        guard CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count) else { throw Failure.missingFont }
        context.textPosition = point
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]) as CFAttributedString)
        CTLineDraw(line, context)
    }
    private static func pdf(_ pages: [String], extra: ((CGContext, Int) throws -> Void)? = nil) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data) else { throw Failure.fixture }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw Failure.fixture }
        for (index, text) in pages.enumerated() {
            context.beginPDFPage(nil)
            try draw(text, font: "Helvetica", at: CGPoint(x: 72, y: 700), context)
            try extra?(context, index)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
    private static func bitmap(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CGImage {
        guard let context = CGContext(data: nil, width: 50, height: 50, bitsPerComponent: 8, bytesPerRow: 200,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.fixture }
        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        guard let image = context.makeImage() else { throw Failure.fixture }
        return image
    }
    private static func render(_ data: Data, page index: Int = 1) throws -> [UInt8] {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider), let page = document.page(at: index),
              let context = CGContext(data: nil, width: 612, height: 792, bitsPerComponent: 8, bytesPerRow: 612 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.fixture }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 612, height: 792))
        context.drawPDFPage(page)
        guard let pixels = context.data else { throw Failure.fixture }
        return Array(UnsafeBufferPointer(start: pixels.assumingMemoryBound(to: UInt8.self), count: 612 * 792 * 4))
    }
    private static func pixel(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        // Bitmap rows are stored top-down; fixture rectangles use PDF lower-left coordinates.
        let offset = ((791 - y) * 612 + x) * 4
        return Array(bytes[offset..<(offset + 4)])
    }
}
