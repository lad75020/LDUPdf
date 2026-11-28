import CoreGraphics
import Foundation
import PDFKit
import Vision
import XCTest

/// Public controls exercised by the native Forms workflow:
/// `Forms…`, `Apply Form Values`, `forms.status`, `forms.field.<qualifiedName>`,
/// `forms.option.<qualifiedName>.<exportValue>`, `Visual Signature…`,
/// `forms.signature.disclosure`, `forms.signature.mode`, `forms.signature.signer`,
/// `forms.signature.canvas`, `Place Visual Signature`, `Flatten Selected…`,
/// `forms.select.<fieldName-or-annotationID>`, `forms.flatten.disclosure`, `forms.flatten.confirmation`,
/// `Cancel`, `Flatten`, `forms.unavailableReason`. No field designer or authoring controls.
@MainActor
final class FormsWorkflowTests: XCTestCase {
    func testFillExistingFieldsAndVerifySavedCopyAfterNativeReopen() async throws {
        let files = try fixture(), app = try launch()
        defer { app.terminate() }
        try await enter(files.url("T068-plain.pdf"), app)
        try await field(app.textFields["forms.field.person.name"], "After")
        let readOnly = app.textFields["forms.field.office.name"]
        try await value(readOnly, "Read Only")
        try gate(!readOnly.isEnabled, "Read-only field must not be editable")
        try gate(!app.buttons["Add Field"].exists && !app.buttons["Add Radio Group"].exists &&
                 !app.buttons["Add Signature Field"].exists && !app.buttons["Edit Field Structure"].exists,
                 "Structural authoring is deferred")
        for control in [app.checkBoxes["forms.field.accepted"], app.radioButtons["forms.option.contact.Phone"],
                        app.checkBoxes["forms.option.topics.qa"]] {
            try revealFormControl(control, app)
            try await click(control)
        }
        let region = app.popUpButtons["forms.field.region"]
        try revealFormControl(region, app)
        try await choose(region, "South", app)
        try await click(app.buttons["Apply Form Values"])
        try await value(app.staticTexts["forms.status"], "Form values applied")
        let output = files.url("T068-filled-copy.pdf")
        let original = try files.input("T068-plain.pdf")
        try await saveAndReopen(output, app) {
            for (name, bytes) in [("T074-fill-source", original), ("T074-fill-saved", try Data(contentsOf: output))] {
                let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
                attachment.name = name
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
        try T068UIOracle.filled(output, original: original)
    }

    func testTypedVisualSignatureIsNotCertifiedAfterNativeReopen() async throws {
        let files = try fixture([.visualSignature])
        let first = try await visualSignature(.typed("ALPHA RIVER"), copy: "typed-first", files: files)
        let second = try await visualSignature(.typed("DELTA MAPLE"), copy: "typed-second", files: files)
        XCTAssertNotEqual(first, second, "Two different typed inputs must render differently")
    }

    func testDrawnVisualSignatureIsNotCertifiedAfterNativeReopen() async throws {
        let files = try fixture([.visualSignature])
        let first = try await visualSignature(.drawn(mirrored: false), copy: "drawn-first", files: files)
        let second = try await visualSignature(.drawn(mirrored: true), copy: "drawn-second", files: files)
        XCTAssertNotEqual(first, second, "Mirroring the actual strokes must change the rendered mark")
    }

    func testSelectedFlattenCancelsThenReusesStoredAppearanceAndLeavesWidgetsInteractive() async throws {
        let files = try fixture([.plain, .storedReference]), app = try launch()
        defer { app.terminate() }
        try await enter(files.url("T068-plain.pdf"), app)
        for field in ["region", "topics", "initials"] {
            try gate(!app.checkBoxes["forms.select.\(field)"].exists, "Unsupported flatten target: \(field)")
        }
        let selected = [app.checkBoxes["forms.select.person.name"], app.checkBoxes["forms.select.\(T068UIFixture.squareID)"]]
        for control in selected {
            try revealFormControl(control, app)
            try await click(control)
            try await value(control, "1")
        }
        let output = files.url("T068-flattened-copy.pdf")
        try await flattenReview(app, output)
        let confirmation = flattenSheet(app)
        app.typeKey(.escape, modifierFlags: [])
        try await wait("Escape must dismiss flatten consent") { !confirmation.exists }
        try await value(app.staticTexts["reader.dirty"], "Unchanged")
        try gate(!FileManager.default.fileExists(atPath: output.path), "Cancel must not publish a file")
        for control in selected { try await value(control, "1") }
        try await flattenReview(app, output)
        try await wait("Consent must list exactly the two selected items in order") {
            confirmation.staticTexts["1. person.name (widget 1), Page 1, x 30, y 292, 140 × 24 pt"].exists &&
                confirmation.staticTexts["2. Square 2, Page 1, x 215, y 260, 32 × 32 pt"].exists &&
                !confirmation.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "3. ")).firstMatch.exists
        }
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "T073 ordered flatten consent"
        capture.lifetime = .keepAlways
        add(capture)
        try await click(confirmation.buttons["Flatten"])
        try await value(app.staticTexts["forms.status"], "Selection flattened")
        try await saveAndReopen(output, app)
        try T068UIOracle.flattened(output, original: try files.input("T068-plain.pdf"),
                                   reference: try files.input("T068-storedReference.pdf"))
        try await forms(app)
        try await value(app.checkBoxes["forms.field.accepted"], "0")
        try await click(app.checkBoxes["forms.field.accepted"])
        try await click(app.buttons["Apply Form Values"])
        try await value(app.staticTexts["forms.status"], "Form values applied")
        let edited = files.url("T068-survivor-copy.pdf")
        try await saveAndReopen(edited, app)
        try T068UIOracle.checkbox(edited, expected: "Approved")
        try T068UIOracle.checkbox(output, expected: "Off")
        try T068UIOracle.checkboxEdit(edited, from: output, excludingFlattenedItems: true)
    }

    func testFlattenResolvesSquareWithNonUUIDName() async throws {
        let files = try fixture([.namedSquare]), app = try launch()
        defer { app.terminate() }
        let input = files.url("T068-namedSquare.pdf")
        let original = try files.input(input.lastPathComponent)
        try await enter(input, app)
        let label = "Square 2, Page 1, x 215, y 260, 32 × 32 pt"
        let square = app.checkBoxes.matching(NSPredicate(format: "label == %@", label)).firstMatch
        try revealFormControl(square, app)
        try await click(square)
        try await value(square, "1")
        let output = files.url("T068-named-square-copy.pdf")
        try await flattenReview(app, output)
        let confirmation = flattenSheet(app)
        try require(confirmation.staticTexts["1. \(label)"], "Fallback target must identify the selected square")
        try await click(confirmation.buttons["Flatten"])
        try await value(app.staticTexts["forms.status"], "Selection flattened")
        try await saveAndReopen(output, app)
        try T068UIOracle.namedSquareFlattened(output, original: original)
        XCTAssertEqual(try Data(contentsOf: input), original)
    }

    func testXFAShowsExplicitRefusal() async throws {
        try await refused(.xfa)
    }

    func testJavaScriptShowsExplicitRefusalWithoutExecutionOrSilentDrop() async throws {
        try await refused(.script)
    }

    func testAutomaticActionShowsExplicitRefusalWithoutExecutionOrSilentDrop() async throws {
        try await refused(.action)
    }

    func testFlattenRefusesMissingStoredAppearance() async throws {
        try await refusesFlatten(.missing)
    }

    func testFlattenRefusesStaleStoredAppearance() async throws {
        try await refusesFlatten(.stale)
    }

    func testFlattenRefusesMalformedStoredAppearance() async throws {
        try await refusesFlatten(.malformed)
    }

    func testFlattenRefusesUnregisteredWidget() async throws {
        try await refusesFlatten(.unregistered)
    }

    func testFlattenRefusesNeedAppearances() async throws {
        try await refusesFlatten(.needsAppearances)
    }

    func testFlattenRefusesTextAppearanceWithBackgroundFill() async throws {
        try await refusesFlatten(.backgroundText)
    }

    func testReaderRefusesMissingStoredAppearanceBeforeForms() async throws {
        try await refusesUnsafeVisibleAppearanceBeforeForms(.missing)
    }

    func testReaderRefusesMalformedStoredAppearanceBeforeForms() async throws {
        try await refusesUnsafeVisibleAppearanceBeforeForms(.malformed)
    }

    func testReaderRefusesNeedAppearancesBeforeForms() async throws {
        try await refusesUnsafeVisibleAppearanceBeforeForms(.needsAppearances)
    }

    func testApplyRefusesOverLengthValueThenAcceptsValidValue() async throws {
        let files = try fixture([.boundedValue]), app = try launch()
        defer { app.terminate() }
        let input = files.url("T068-boundedValue.pdf")
        let original = try files.input(input.lastPathComponent)
        try T068UIOracle.checkFixture(original, kind: .boundedValue)
        try await enter(input, app)
        let text = app.textFields["forms.field.person.name"]
        let refusal = app.staticTexts["forms.unavailableReason"].firstMatch
        let flatten = app.buttons["Flatten Selected…"]
        let selected = app.checkBoxes["forms.select.person.name"]
        try revealFormControl(selected, app)
        try await click(selected)
        try await wait("Flatten must be enabled before drafting") { flatten.isEnabled }
        try revealFormControl(text, app)
        try await value(text, "Before")
        try await field(text, "TooLong!!")
        try gate(!refusal.exists, "Input must reach Apply before the refusal")
        try await click(app.buttons["Apply Form Values"])
        try await value(refusal, "Could not apply person.name. The PDF may restrict the value length, format, or appearance.")
        try await assertUnchanged(input, files: files, app: app)
        try gate(!app.staticTexts.matching(identifier: "forms.status").matching(NSPredicate(format: "value == %@", "Form values applied")).firstMatch.exists,
                 "Rejected form values must not report a successful transaction")
        try await value(app.checkBoxes["forms.field.accepted"], "0")
        try await value(text, "TooLong!!")
        try gate(!flatten.isEnabled, "Flatten must not use stored values underneath pending drafts")
        try await click(app.buttons["forms.discardDrafts"])
        try await value(text, "Before")
        try await wait("Discard must restore flatten eligibility") { flatten.isEnabled }
        try await field(text, "After")
        try await click(app.buttons["Apply Form Values"])
        try await value(app.staticTexts["forms.status"], "Form values applied")
        let output = files.url("T068-bounded-value-copy.pdf")
        try await saveAndReopen(output, app)
        try T068UIOracle.textEdit(output, original: original)
    }

    func testPartialApplyRetainsRejectedDraftAfterRefresh() async throws {
        let files = try fixture([.partialBoundedValue]), app = try launch()
        defer { app.terminate() }
        let input = files.url("T068-partialBoundedValue.pdf")
        let original = try files.input(input.lastPathComponent)
        try T068UIOracle.checkFixture(original, kind: .partialBoundedValue)
        try await enter(input, app)
        let accepted = app.checkBoxes["forms.field.accepted"]
        let text = app.textFields["forms.field.person.name"]
        try revealFormControl(accepted, app)
        try await click(accepted)
        try revealFormControl(text, app)
        try await field(text, "TooLong!!")
        try await click(app.buttons["Apply Form Values"])
        try await value(app.staticTexts["forms.unavailableReason"].firstMatch,
                        "Applied 1 field change before stopping. Could not apply person.name. The PDF may restrict the value length, format, or appearance.")
        try await value(accepted, "1")
        try await value(text, "TooLong!!")
        try await click(app.buttons["forms.discardDrafts"])
        try await value(text, "Before")
        let output = files.url("T068-partial-bounded-value-copy.pdf")
        try await saveAndReopen(output, app)
        try T068UIOracle.checkbox(output, expected: "Approved")
        try T068UIOracle.checkboxEdit(output, from: input, excludingFlattenedItems: false)
        try await forms(app)
        try await value(text, "Before")
        XCTAssertEqual(try Data(contentsOf: input), original)
    }

    private func refusesUnsafeVisibleAppearanceBeforeForms(_ kind: T068UIFixture.Kind) async throws {
        continueAfterFailure = false
        let files = try fixture([.plain, kind]), app = try launch()
        defer { app.terminate() }
        try await open(files.url("T068-plain.pdf"), app)
        app.terminate()
        app.launch(); app.activate()
        let input = files.url("T068-\(kind.rawValue).pdf")
        try T068UIOracle.checkFixturePair(files.input(input.lastPathComponent), kind: kind)
        let disposition = try await openUnsafeFixture(input, app)
        try gate(disposition == .readerRefused, "Expected a document-level display refusal for \(input.lastPathComponent)")
        try await assertReaderRefusal(input, files: files, app: app)
    }

    private func visualSignature(_ input: T068MarkInput, copy: String, files: T068UIFiles) async throws -> Data {
        let app = try launch()
        defer { app.terminate() }
        let source = "T068-\(T068UIFixture.Kind.visualSignature.rawValue).pdf"
        try await enter(files.url(source), app)
        try require(app.staticTexts["forms.field.initials"], "Existing certificate signature field stays read-only")
        try await click(app.buttons["Visual Signature…"])
        try await value(app.staticTexts["forms.signature.disclosure"], "Visual signature — not a certified digital signature")
        let place = app.buttons["Place Visual Signature"]
        let preview = app.descendants(matching: .any)["forms.signature.pagePreview"].firstMatch
        let expectedBounds: CGRect
        switch input {
        case let .typed(text):
            try await choose(app.popUpButtons["forms.signature.mode"], "Typed", app)
            try await field(app.textFields["forms.signature.signer"], text)
            try await value(preview, "No position selected")
            try gate(!place.isEnabled, "A mark alone must not choose a destination")
            app.typeKey("1", modifierFlags: [.command, .option])
            try await value(preview, "Selected: 0 percent from left, 100 percent from top")
            expectedBounds = CGRect(x: 0, y: 0, width: 180, height: 46)
        case let .drawn(mirrored):
            try await choose(app.popUpButtons["forms.signature.mode"], "Drawn", app)
            let canvas = app.descendants(matching: .any)["forms.signature.canvas"].firstMatch
            try require(canvas, "Drawn signature canvas")
            try gate(canvas.isHittable, "Drawn signature canvas must accept the stroke")
            func point(_ horizontal: CGFloat, _ vertical: CGFloat) -> XCUICoordinate {
                canvas.coordinate(withNormalizedOffset: CGVector(dx: mirrored ? 1 - horizontal : horizontal, dy: vertical))
            }
            point(0.18, 0.22).press(forDuration: 0.1, thenDragTo: point(0.82, 0.22))
            point(0.18, 0.22).press(forDuration: 0.1, thenDragTo: point(0.18, 0.78))
            point(0.58, 0.78).press(forDuration: 0.1, thenDragTo: point(0.82, 0.78))
            try await value(preview, "No position selected")
            preview.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.97)).click()
            try await value(preview, "Selected: 100 percent from left, 100 percent from top")
            expectedBounds = CGRect(x: 140, y: 0, width: 180, height: 46)
        }
        try await click(place)
        try await value(app.staticTexts["forms.status"], "Visual signature placed")
        let output = files.url("T068-\(copy)-copy.pdf")
        try await saveAndReopen(output, app)
        return try T068UIOracle.visual(output, original: try files.input(source), input: input, bounds: expectedBounds)
    }

    private func refused(_ kind: T068UIFixture.Kind) async throws {
        continueAfterFailure = false
        let files = try fixture([.plain, kind]), app = try launch()
        defer { app.terminate() }
        try await open(files.url("T068-plain.pdf"), app)
        app.terminate()
        app.launch(); app.activate()
        let input = files.url("T068-\(kind.rawValue).pdf")
        let original = try files.input(input.lastPathComponent)
        try T068UIOracle.checkFixturePair(original, kind: kind)
        let tab = app.buttons[input.lastPathComponent]
        let error = app.staticTexts["reader.error"].firstMatch
        let status = app.staticTexts["reader.status"].firstMatch
        let message = "Existing fields are unavailable. The PDF may contain unsupported forms, XFA, or embedded actions."
        let sentinel = app.staticTexts["T068_SCRIPT_SENTINEL"].firstMatch
        let pageInput = app.textFields["Page"].firstMatch
        var observed = false
        func canaryObserved() -> Bool {
            observed = observed || sentinel.exists || (tab.exists && displayedValue(pageInput) == "2")
            return observed
        }
        try gate(!tab.exists && !error.exists && !sentinel.exists, "Prohibited Open must start in a clean reader")
        try await chooseInput(input, app, observing: canaryObserved)
        try await wait("Native Open did not settle for \(input.lastPathComponent)") {
            canaryObserved() || (displayedValue(tab) == "1" && (displayedValue(status) == "Page displayed" || error.exists)) ||
                (!tab.exists && error.exists)
        }
        try gate(!canaryObserved(), "Observed the script alert or automatic page turn before Open settled")
        let admitted = tab.exists && displayedValue(status) == "Page displayed"
        if admitted {
            try await readerOnFirstPage(input, app)
            let entry = app.buttons["Forms…"]
            let reason = app.staticTexts["forms.unavailableReason"].firstMatch
            try await wait("Expected Forms refusal ‘\(message)’ or a Forms entry for \(input.lastPathComponent)") {
                canaryObserved() || displayedValue(reason) == message || (entry.exists && entry.isEnabled)
            }
            try gate(!canaryObserved(), "Observed the script alert or automatic page turn before Forms refusal")
            if displayedValue(reason) != message { try await click(entry) }
            try await wait("Expected Forms refusal ‘\(message)’ after admitting \(input.lastPathComponent)") {
                canaryObserved() || displayedValue(reason) == message
            }
            try gate(!canaryObserved(), "Observed the script alert or automatic page turn during Forms refusal")
            try await assertUnchanged(input, files: files, app: app)
        } else if tab.exists {
            try await assertReaderRefusal(input, files: files, app: app)
        } else {
            try gate(displayedValue(error)?.contains(input.lastPathComponent) == true,
                     "Expected an explicit Open refusal for \(input.lastPathComponent)")
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while clock.now < deadline && !canaryObserved() {
            try await Task.sleep(for: .milliseconds(75))
        }
        try gate(!canaryObserved(), "Observed the script alert or automatic page turn")
        if admitted {
            try await readerOnFirstPage(input, app)
        } else if !tab.exists {
            try gate(!tab.exists && !pageInput.exists && !app.staticTexts["reader.pageCount"].exists,
                     "Rejected input must not become a readable document")
        }
        try gate(!app.buttons["Apply Form Values"].exists, "Prohibited inputs must not expose a fill transaction")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.root.path).sorted(), files.originals.keys.sorted())
        XCTAssertEqual(try Data(contentsOf: input), original, "Prohibited Open must not change the source")
    }

    private func refusesFlatten(_ kind: T068UIFixture.Kind) async throws {
        continueAfterFailure = false
        let files = try fixture([kind]), app = try launch()
        defer { app.terminate() }
        let input = files.url("T068-\(kind.rawValue).pdf"), output = files.url("T068-refused-copy.pdf")
        try T068UIOracle.checkFixturePair(files.input(input.lastPathComponent), kind: kind)
        if T068UIFixture.readerRefusalKinds.contains(kind) || kind == .unregistered {
            if try await openUnsafeFixture(input, app) == .readerRefused {
                try await assertReaderRefusal(input, files: files, app: app)
                try gate(!FileManager.default.fileExists(atPath: output.path), "Reader refusal must not publish a file")
                return
            }
        } else {
            try await chooseInput(input, app)
        }
        try await readerOnFirstPage(input, app)
        if kind == .unregistered {
            try await click(app.buttons["Forms…"])
            try await value(app.staticTexts["forms.unavailableReason"],
                            "Existing fields are unavailable. The PDF may contain unsupported forms, XFA, or embedded actions.")
            try gate(!app.buttons["Flatten Selected…"].exists && !app.buttons["Apply Form Values"].exists,
                     "Unregistered widgets must not admit a Forms transaction")
            try await assertUnchanged(input, files: files, app: app)
            return
        }
        try await forms(app)
        let selection = [app.checkBoxes["forms.select.person.name"], app.checkBoxes["forms.select.\(T068UIFixture.squareID)"]]
        for item in selection {
            try revealFormControl(item, app)
            try await click(item)
            try await value(item, "1")
        }
        let confirmation = flattenSheet(app)
        let refusal = app.staticTexts["forms.unavailableReason"].firstMatch
        try await click(app.buttons["Flatten Selected…"])
        try await verifyFlattenConsent(confirmation, output)
        try gate(!refusal.exists, "A preflight banner is not a submitted flatten refusal")
        try await click(confirmation.buttons["Flatten"])
        try await value(refusal, "Could not flatten the selection. Stored appearances or form structure could not be verified and preserved.")
        try await wait("Flatten must close without committing") { !confirmation.exists }
        try await assertUnchanged(input, files: files, app: app)
        for item in selection { try await value(item, "1") }
        try gate(!app.staticTexts.matching(identifier: "forms.status").matching(NSPredicate(format: "value == %@", "Selection flattened")).firstMatch.exists,
                 "Unsafe mixed selection must not commit, even for its valid square")
    }

    private enum UnsafeOpenDisposition { case admitted, readerRefused }

    private func openUnsafeFixture(_ input: URL, _ app: XCUIApplication) async throws -> UnsafeOpenDisposition {
        let tab = app.buttons[input.lastPathComponent]
        let status = app.staticTexts["reader.status"].firstMatch
        let error = app.staticTexts["reader.error"].firstMatch
        try gate(!tab.exists && !error.exists, "Unsafe Open must start with a clean reader")
        try await chooseInput(input, app)
        try await wait("Native Open did not settle on the named tab for \(input.lastPathComponent)") {
            displayedValue(tab) == "1" && (displayedValue(status) == "Page displayed" ||
                (displayedValue(status) == "Display unavailable" && error.exists))
        }
        return displayedValue(status) == "Display unavailable" ? .readerRefused : .admitted
    }

    private func assertReaderRefusal(_ input: URL, files: T068UIFiles, app: XCUIApplication) async throws {
        try await value(app.buttons[input.lastPathComponent], "1")
        try await value(app.staticTexts["reader.status"].firstMatch, "Display unavailable")
        try await value(app.staticTexts["reader.error"].firstMatch, "This PDF cannot be displayed by the current read-only profile.")
        try require(app.buttons["Choose Another File"], "Native reader failure view")
        try gate(!app.staticTexts["reader.pageCount"].exists && !app.textFields["Page"].exists &&
                 !app.buttons["Apply Form Values"].exists && !flattenSheet(app).exists,
                 "A reader refusal must not expose a readable page or a Forms transaction")
        let names = try FileManager.default.contentsOfDirectory(atPath: files.root.path).sorted()
        let actual = try Data(contentsOf: input), original = try files.input(input.lastPathComponent)
        try gate(names == files.originals.keys.sorted(), "Reader refusal must not publish a file")
        try gate(actual == original, "Reader refusal must not change the source")
    }

    private func flattenReview(_ app: XCUIApplication, _ output: URL) async throws {
        try await click(app.buttons["Flatten Selected…"])
        try await verifyFlattenConsent(flattenSheet(app), output)
    }

    private func flattenSheet(_ app: XCUIApplication) -> XCUIElement {
        app.sheets.containing(.staticText, identifier: "forms.flatten.disclosure").firstMatch
    }

    private func verifyFlattenConsent(_ confirmation: XCUIElement, _ output: URL) async throws {
        try require(confirmation, "Explicit flatten consent sheet")
        try await value(confirmation.staticTexts["forms.flatten.disclosure"],
            "Selected items will no longer be editable. Their stored appearances may differ from the live view.")
        try gate(!FileManager.default.fileExists(atPath: output.path), "No publication before explicit consent")
    }

    private func wait(_ message: String, until predicate: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while !predicate() {
            try gate(clock.now < deadline, message)
            try await Task.sleep(for: .milliseconds(75))
        }
    }

    private func readerOnFirstPage(_ url: URL, _ app: XCUIApplication) async throws {
        try await value(app.buttons[url.lastPathComponent], "1")
        try await value(app.staticTexts["reader.pageCount"], "2")
        try await value(app.staticTexts["reader.status"], "Page displayed")
        try await value(app.textFields["Page"], "1")
    }

    private func assertUnchanged(_ url: URL, files: T068UIFiles, app: XCUIApplication) async throws {
        try await readerOnFirstPage(url, app)
        try await value(app.staticTexts["reader.dirty"], "Unchanged")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: files.root.path).sorted(), files.originals.keys.sorted())
        XCTAssertEqual(try Data(contentsOf: url), try files.input(url.lastPathComponent))
    }

    private enum T068Gate: Error { case unmet(String) }

    private func gate(_ condition: Bool, _ message: String) throws {
        XCTAssertTrue(condition, message)
        guard condition else { throw T068Gate.unmet(message) }
    }

    private func fixture(_ kinds: [T068UIFixture.Kind] = [.plain]) throws -> T068UIFiles {
        let files = try T068UIFiles(kinds)
        addTeardownBlock { try files.finish() }
        return files
    }

    private func launch() throws -> XCUIApplication {
        let app = XCUIApplication(); app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch(); app.activate()
        guard app.wait(for: .runningForeground, timeout: 5) else {
            app.terminate(); XCTFail("Ordinary native app did not launch"); throw T068Gate.unmet("launch")
        }
        return app
    }

    private func require(_ element: XCUIElement, _ message: String) throws {
        try gate(element.exists || element.waitForExistence(timeout: 4), message)
    }

    private func revealFormControl(_ element: XCUIElement, _ app: XCUIApplication) throws {
        let form = app.scrollViews["forms.panel.scroll"].firstMatch
        try require(form, "Native Forms scroll area")
        try require(element, "Native Forms control")
        for _ in 0..<12 {
            let viewport = form.frame.insetBy(dx: 0, dy: 4)
            if element.isHittable && viewport.contains(element.frame) { return }
            form.scroll(byDeltaX: 0, deltaY: element.frame.midY < viewport.midY ? 160 : -160)
        }
        try gate(element.isHittable, "Forms control must be reachable by scrolling")
    }

    private func click(_ element: XCUIElement, _ message: String = "Required native T068 control") async throws {
        try require(element, message)
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: element)
        let result = await XCTWaiter.fulfillment(of: [expectation], timeout: 4)
        try gate(result == .completed, message); element.click()
    }

    private func value(_ element: XCUIElement, _ expected: String) async throws {
        try require(element, "Required value: \(expected)")
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard element.exists else { return false }
            if let number = element.value as? NSNumber { return number.stringValue == expected }
            return element.value as? String == expected
        }, object: element)
        let result = await XCTWaiter.fulfillment(of: [expectation], timeout: 12)
        try gate(result == .completed, "Expected \(expected); observed \(displayedValue(element) ?? "<not present>")")
    }

    private func displayedValue(_ element: XCUIElement) -> String? {
        guard element.exists else { return nil }
        let value = element.value
        return (value as? NSNumber)?.stringValue ?? (value as? String)
    }

    private func field(_ element: XCUIElement, _ text: String) async throws {
        try await click(element)
        element.typeKey("a", modifierFlags: .command); element.typeKey(.delete, modifierFlags: [])
        element.typeText(text); element.typeKey(.tab, modifierFlags: [])
        try await value(element, text)
    }

    private func choose(_ picker: XCUIElement, _ item: String, _ app: XCUIApplication) async throws {
        try await click(picker)
        let matches = picker.descendants(matching: .menuItem).matching(NSPredicate(format: "title == %@ OR label == %@", item, item))
        try await click(matches.firstMatch, "Required native pop-up option \(item)")
        try await value(picker, item)
    }

    private func goTo(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("g", modifierFlags: [.command, .shift])
        let sheets = app.descendants(matching: .sheet).matching(identifier: "GoToWindow")
        try require(sheets.firstMatch, "Native Go to Folder")
        let path = app.descendants(matching: .textField)["PathTextField"].firstMatch
        try require(path, "Native path field")
        path.typeKey("a", modifierFlags: .command); path.typeKey(.delete, modifierFlags: [])
        // Long sandbox container paths can lose keystrokes in a single XCUI event batch.
        // Keep the exact-path assertion before confirming the system sheet.
        var remaining = url.path[...]
        while !remaining.isEmpty {
            let chunk = remaining.prefix(32)
            path.typeText(String(chunk))
            remaining = remaining.dropFirst(chunk.count)
        }
        try await value(path, url.path)
        path.typeKey(.return, modifierFlags: [])
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in sheets.count == 0 }, object: app)
        let result = await XCTWaiter.fulfillment(of: [expectation], timeout: 10)
        try gate(result == .completed, "Go to Folder did not resolve the selected path")
    }

    private func panel(_ app: XCUIApplication) throws -> XCUIElement {
        if app.sheets.firstMatch.waitForExistence(timeout: 3) { return app.sheets.firstMatch }
        let dialog = app.dialogs.firstMatch
        try require(dialog, "Real native Open/Save panel")
        return dialog
    }

    private func chooseInput(_ url: URL, _ app: XCUIApplication, observing canary: (() -> Bool)? = nil) async throws {
        app.typeKey("o", modifierFlags: .command)
        let nativePanel = try panel(app)
        try await goTo(url, app)
        // Match the existing reader/conversion harness: the system panel's
        // confirmation can exist before XCTest reports it as hittable.
        let open = nativePanel.buttons["Open"]
        try require(open, "Native Open confirmation")
        open.click()
        try await wait("Native Open panel did not close for \(url.lastPathComponent)") {
            canary?() == true ||
                (!app.sheets.containing(.button, identifier: "Open").firstMatch.exists &&
                 !app.dialogs.containing(.button, identifier: "Open").firstMatch.exists && !open.exists)
        }
        try gate(canary?() != true, "Observed the script alert or automatic page turn while closing Open")
        try gate(!open.exists, "Native Open must close before checking the disposition")
    }

    private func open(_ url: URL, _ app: XCUIApplication) async throws {
        try await chooseInput(url, app)
        try await readerOnFirstPage(url, app)
    }

    private func forms(_ app: XCUIApplication) async throws {
        try await click(app.buttons["Forms…"], "Missing T068 public Forms… entry after successful Native Open")
        try await value(app.staticTexts["forms.status"], "Existing fields ready")
    }

    private func enter(_ url: URL, _ app: XCUIApplication) async throws {
        try await open(url, app); try await forms(app)
    }

    private func saveAndReopen(_ url: URL, _ app: XCUIApplication, afterSave: () throws -> Void = {}) async throws {
        try gate(!FileManager.default.fileExists(atPath: url.path), "Save As destination must be unused")
        app.typeKey("s", modifierFlags: [.command, .shift])
        let nativePanel = try panel(app)
        try await goTo(url.deletingLastPathComponent(), app)
        try await field(nativePanel.textFields["saveAsNameTextField"], url.lastPathComponent)
        try await click(nativePanel.buttons["Save"], "Native Save confirmation")
        try await value(app.staticTexts["reader.saveStatus"], "Saved copy")
        try gate(FileManager.default.fileExists(atPath: url.path), "Saved copy must exist at the selected destination")
        try afterSave()
        app.terminate()
        app.launch(); app.activate()
        try await open(url, app)
    }
}

private enum T068MarkInput {
    case typed(String)
    case drawn(mirrored: Bool)
}

@MainActor
final class T068UIFixtureEvidenceTests: XCTestCase {
    func testNativeInputsMatchPairedReadableControlsWithoutLaunchingApp() throws {
        for kind in [.xfa, .script, .action, .missing, .stale, .malformed, .unregistered, .needsAppearances, .boundedValue] as [T068UIFixture.Kind] {
            try T068UIOracle.checkFixturePair(T068UIFixture.make(kind), kind: kind)
        }
    }

    func testStoredReferencePaintsBothSelectedItemsAndNothingElseWithoutLaunchingApp() throws {
        try T068UIOracle.checkStoredReference()
    }

    func testSelectedFlattenOracleRequiresInvokedAppearancesWithoutLaunchingApp() throws {
        try T068UIOracle.checkSelectedInvocations()
    }
}

private nonisolated struct T068UIFiles {
    let root: URL
    let originals: [String: Data]

    init(_ kinds: [T068UIFixture.Kind]) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "T068-\(UUID().uuidString)", directoryHint: .isDirectory)
        originals = Dictionary(uniqueKeysWithValues: kinds.map { ("T068-\($0.rawValue).pdf", T068UIFixture.make($0)) })
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        for (name, bytes) in originals { try bytes.write(to: url(name), options: [.withoutOverwriting]) }
    }

    func url(_ name: String) -> URL { root.appending(path: name) }
    func input(_ name: String) throws -> Data { try XCTUnwrap(originals[name]) }

    func finish() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, bytes) in originals {
            XCTAssertEqual(try Data(contentsOf: url(name)), bytes, "Original \(name) changed")
        }
    }
}

private nonisolated enum T068UIFixture {
    enum Kind: String, Sendable {
        case plain, xfa, script, action, storedReference, missing, stale, malformed, unregistered, needsAppearances, boundedValue, backgroundText
        case visualSignature, partialBoundedValue, namedSquare
    }

    static let readerRefusalKinds: [Kind] = [.missing, .malformed, .needsAppearances]

    static let widgets: [(id: String, page: Int, rect: CGRect)] = [
        ("T068-person", 1, CGRect(x: 30, y: 292, width: 140, height: 24)),
        ("T068-accepted", 1, CGRect(x: 30, y: 250, width: 18, height: 18)),
        ("T068-email", 1, CGRect(x: 30, y: 214, width: 18, height: 18)),
        ("T068-phone", 1, CGRect(x: 65, y: 214, width: 18, height: 18)),
        ("T068-topics", 1, CGRect(x: 30, y: 150, width: 110, height: 48)),
        ("T068-region", 1, CGRect(x: 30, y: 110, width: 110, height: 24)),
        ("T068-initials", 1, CGRect(x: 30, y: 70, width: 120, height: 24)),
        ("T068-office", 2, CGRect(x: 30, y: 292, width: 140, height: 24))
    ]
    static let squareID = "68000000-0000-0000-0000-000000000014"
    static let namedSquareID = "Author square"
    static let squareRect = CGRect(x: 215, y: 260, width: 32, height: 32)

    static func make(_ kind: Kind, unusedStoredSquare: Bool = false) -> Data {
        let reference = kind == .storedReference
        let action = switch kind {
        case .action: " /OpenAction << /S /Named /N /NextPage >>"
        case .script: #" /OpenAction << /S /JavaScript /JS (app.alert\("T068_SCRIPT_SENTINEL"\);) >>"#
        default: ""
        }
        let font = "/Font << /Helv 7 0 R >>"
        let fields = kind == .partialBoundedValue ? "12 0 R 8 0 R 10 0 R 13 0 R 16 0 R 17 0 R 18 0 R"
            : (reference || kind == .unregistered ? "" : "8 0 R ") + "10 0 R 12 0 R 13 0 R 16 0 R 17 0 R 18 0 R"
        let selected = reference ? "" : "9 0 R 19 0 R "
        let stored = switch kind {
        case .missing: ""
        case .malformed: " /AP << /N << /WrongShape 20 0 R >> >>"
        default: " /AP << /N 20 0 R >>"
        }
        let maxLength = kind == .boundedValue || kind == .partialBoundedValue ? " /MaxLen 8" : ""
        let needsAppearances = kind == .needsAppearances ? "true" : "false"
        let xfa = kind == .xfa ? " /XFA 27 0 R" : ""
        func stream(_ payload: String, _ attributes: String = "") -> String {
            "<< /Length \(payload.utf8.count) \(attributes) >>\nstream\n\(payload)\nendstream"
        }
        func appearance(_ width: Int, _ height: Int, _ payload: String, _ resources: String = "") -> String {
            stream(payload, "/Type /XObject /Subtype /Form /BBox [0 0 \(width) \(height)] /Matrix [1 0 0 1 0 0] /Resources << \(resources) >>")
        }
        func textAppearance(_ value: String, _ width: Int, background: Bool = true) -> String {
            let paint = background ? "0.91 0.96 0.99 rg 0 0 \(width) 24 re f\n" : ""
            return appearance(width, 24, "\(paint)0 g BT /Helv 12 Tf 4 7 Td (\(value)) Tj ET", font)
        }
        func widget(_ id: String, _ page: Int, _ rect: String, _ fields: String) -> String {
            "<< /Type /Annot /Subtype /Widget /NM (\(id)) /P \(page) 0 R /Rect [\(rect)] /F 4 \(fields) >>"
        }
        let decoy = reference && unusedStoredSquare
        let squarePaint = "0.2 0.55 0.35 rg 2 2 28 28 re f"
        let referenceBindings = reference ? "/XObject << /StoredWidget 20 0 R /StoredSquare 26 0 R\(decoy ? " /AlternateSquare 29 0 R" : "") >>" : ""
        let widgetDraw = "q 1 0 0 1 30 292 cm /StoredWidget Do Q"
        let squareDraw = "q 1 0 0 1 215 260 cm /StoredSquare Do Q"
        let decoyDraw = "q 1 0 0 1 215 260 cm /AlternateSquare Do Q\n% /StoredSquare Do\nBT /Helv 12 Tf 0 -1000 Td ((/StoredSquare Do)) Tj ET"
        let extraObjects = kind == .visualSignature ? [] : [
            stream("<xdp:xdp xmlns:xdp=\"http://ns.adobe.com/xdp/\"/>"),
            decoy ? stream(decoyDraw) : "null",
            decoy ? appearance(32, 32, "\(squarePaint)\n% Alternate payload") : "null"
        ]
        let secondPageContent = 27 + extraObjects.count
        let readOnlyAppearance = secondPageContent + 1
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm 5 0 R\(action) >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 320 360] /Resources << \(font) \(referenceBindings) >> /Contents \(decoy ? "[6 0 R 28 0 R]" : "6 0 R") /Annots [\(selected)12 0 R 14 0 R 15 0 R 16 0 R 17 0 R 18 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 320 360] /Resources << \(font) >> /Contents \(secondPageContent) 0 R /Annots [11 0 R] >>",
            "<< /Fields [\(fields)] /DR << \(font) >> /DA (/Helv 12 Tf 0 g) /NeedAppearances \(needsAppearances)\(xfa) >>",
            stream("BT /Helv 12 Tf 26 334 Td (T068 PAGE ONE) Tj ET" + (reference ? "\n\(widgetDraw)" : "") + (reference && !decoy ? "\n\(squareDraw)" : "")),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /T (person) /Kids [9 0 R] >>",
            widget("T068-person", 3, "30 292 170 316", "/Parent 8 0 R /FT /Tx /T (name) /Ff 2 /V (Before)\(stored)\(maxLength)"),
            "<< /T (office) /Kids [11 0 R] >>",
            widget("T068-office", 4, "30 292 170 316", "/Parent 10 0 R /FT /Tx /T (name) /Ff 1 /V (Read Only) /AP << /N \(readOnlyAppearance) 0 R >>"),
            widget("T068-accepted", 3, "30 250 48 268", "/FT /Btn /T (accepted) /V /Off /AS /Off /AP << /N << /Off 21 0 R /Approved 22 0 R >> >>"),
            "<< /FT /Btn /T (contact) /Ff 32768 /V /Email /Kids [14 0 R 15 0 R] >>",
            widget("T068-email", 3, "30 214 48 232", "/Parent 13 0 R /AS /Email /AP << /N << /Off 21 0 R /Email 22 0 R >> >>"),
            widget("T068-phone", 3, "65 214 83 232", "/Parent 13 0 R /AS /Off /AP << /N << /Off 21 0 R /Phone 22 0 R >> >>"),
            widget("T068-topics", 3, "30 150 140 198", "/FT /Ch /T (topics) /Ff 2097152 /Opt [[(design)(Design)] [(qa)(Quality)]] /V [(design)] /I [0] /AP << /N 23 0 R >>"),
            widget("T068-region", 3, "30 110 140 134", "/FT /Ch /T (region) /Ff 131072 /Opt [[(north)(North)] [(south)(South)]] /V (north) /AP << /N 24 0 R >>"),
            widget("T068-initials", 3, "30 70 150 94", "/FT /Sig /T (initials) /AP << /N 25 0 R >>"),
            "<< /Type /Annot /Subtype /Square /P 3 0 R /NM (\(kind == .namedSquare ? namedSquareID : squareID)) /Rect [215 260 247 292] /F 4 /AP << /N 26 0 R >> >>",
            textAppearance(kind == .stale ? "Outdated" : "Before", 140, background: kind == .backgroundText),
            appearance(18, 18, "1 g 0 0 18 18 re f 0 G 1 1 16 16 re S"),
            appearance(18, 18, "1 g 0 0 18 18 re f 0 G 1 1 16 16 re S 0.2 0.4 0.7 rg 4 4 10 10 re f"),
            appearance(110, 48, "0.8 0.9 1 rg 0 25 110 21 re f 0 g BT /Helv 12 Tf 4 32 Td (Design) Tj 0 -20 Td (Quality) Tj ET", font),
            textAppearance("North", 110), appearance(120, 24, "0.4 G 1 1 118 22 re S"),
            appearance(32, 32, squarePaint)
        ]
        objects += extraObjects
        objects.append(stream("BT /Helv 12 Tf 26 334 Td (T068 PAGE TWO) Tj ET"))
        objects.append(textAppearance("Read Only", 140))
        var pdf = "%PDF-1.7\n"
        var entries = ["0000000000 65535 f \n"]
        for (index, object) in objects.enumerated() {
            entries.append(String(format: "%010d 00000 n \n", pdf.utf8.count))
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(entries.count)\n" + entries.joined()
        pdf += "trailer\n<< /Size \(entries.count) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}

private nonisolated struct T068UIRaw {
    enum Invalid: Error { case structure }
    struct Appearance: Equatable {
        let program: Data
        let box: [CGFloat]
        let matrix: [CGFloat]
        let helveticaBinding: [String]
    }

    let document: CGPDFDocument

    init(_ data: Data) throws {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider) else { throw Invalid.structure }
        document = pdf
    }

    func fields() throws -> [String: CGPDFDictionaryRef] {
        guard let catalog = document.catalog, let form = Self.dictionary(catalog, "AcroForm"),
              let roots = Self.array(form, "Fields") else { throw Invalid.structure }
        var result: [String: CGPDFDictionaryRef] = [:]
        func visit(_ node: CGPDFDictionaryRef, _ parents: [String], depth: Int) throws {
            guard depth < 16, let component = Self.text(node, "T"), !component.isEmpty else { throw Invalid.structure }
            let path = parents + [component]
            if Self.name(node, "FT") != nil {
                let name = path.joined(separator: ".")
                guard result.updateValue(node, forKey: name) == nil else { throw Invalid.structure }
            } else if let kids = Self.array(node, "Kids") {
                for child in try Self.dictionaries(kids) { try visit(child, path, depth: depth + 1) }
            } else { throw Invalid.structure }
        }
        for root in try Self.dictionaries(roots) { try visit(root, [], depth: 0) }
        return result
    }

    func annotations(_ page: Int) throws -> [CGPDFDictionaryRef] {
        guard let dictionary = document.page(at: page)?.dictionary else { throw Invalid.structure }
        guard let annots = Self.array(dictionary, "Annots") else { return [] }
        return try Self.dictionaries(annots)
    }

    static func dictionary(_ node: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?; return CGPDFDictionaryGetDictionary(node, key, &value) ? value : nil
    }
    static func object(_ node: CGPDFDictionaryRef, _ key: String) -> CGPDFObjectRef? {
        var value: CGPDFObjectRef?; return CGPDFDictionaryGetObject(node, key, &value) ? value : nil
    }
    static func keys(_ node: CGPDFDictionaryRef, limit: Int) throws -> Set<String> {
        guard CGPDFDictionaryGetCount(node) <= limit else { throw Invalid.structure }
        var keys = Set<String>()
        withUnsafeMutablePointer(to: &keys) { pointer in
            CGPDFDictionaryApplyFunction(node, { key, _, context in
                guard let context, let name = String(validatingUTF8: key) else { return }
                context.assumingMemoryBound(to: Set<String>.self).pointee.insert(name)
            }, pointer)
        }
        guard keys.count == CGPDFDictionaryGetCount(node) else { throw Invalid.structure }
        return keys
    }
    static func array(_ node: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
        var value: CGPDFArrayRef?; return CGPDFDictionaryGetArray(node, key, &value) ? value : nil
    }
    static func stream(_ node: CGPDFDictionaryRef, _ key: String) -> CGPDFStreamRef? {
        var value: CGPDFStreamRef?; return CGPDFDictionaryGetStream(node, key, &value) ? value : nil
    }
    static func name(_ node: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?; guard CGPDFDictionaryGetName(node, key, &value), let value else { return nil }
        return String(cString: value)
    }
    static func text(_ node: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: CGPDFStringRef?; guard CGPDFDictionaryGetString(node, key, &value), let value else { return nil }
        return CGPDFStringCopyTextString(value) as String?
    }
    static func integer(_ node: CGPDFDictionaryRef, _ key: String) -> Int? {
        var value: CGPDFInteger = 0; return CGPDFDictionaryGetInteger(node, key, &value) ? value : nil
    }
    static func dictionaries(_ array: CGPDFArrayRef) throws -> [CGPDFDictionaryRef] {
        try (0..<CGPDFArrayGetCount(array)).map { index in
            var value: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(array, index, &value), let value else { throw Invalid.structure }; return value
        }
    }
    static func numbers(_ node: CGPDFDictionaryRef, _ key: String) throws -> [CGFloat] {
        guard let array = array(node, key) else { throw Invalid.structure }
        return try (0..<CGPDFArrayGetCount(array)).map { index in
            var value: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, index, &value), value.isFinite else { throw Invalid.structure }; return value
        }
    }
    static func strings(_ array: CGPDFArrayRef) throws -> [String] {
        try (0..<CGPDFArrayGetCount(array)).map { index in
            var value: CGPDFStringRef?
            guard CGPDFArrayGetString(array, index, &value), let value,
                  let string = CGPDFStringCopyTextString(value) else { throw Invalid.structure }
            return string as String
        }
    }
    static func options(_ node: CGPDFDictionaryRef) throws -> [[String]] {
        guard let options = array(node, "Opt") else { throw Invalid.structure }
        return try (0..<CGPDFArrayGetCount(options)).map { index in
            var pair: CGPDFArrayRef?
            guard CGPDFArrayGetArray(options, index, &pair), let pair else { throw Invalid.structure }
            return try strings(pair)
        }
    }
    static func rectangle(_ node: CGPDFDictionaryRef) throws -> CGRect {
        let coords = try numbers(node, "Rect")
        guard coords.count == 4 else { throw Invalid.structure }
        return CGRect(x: coords[0], y: coords[1], width: coords[2] - coords[0], height: coords[3] - coords[1])
    }
    static func normal(_ node: CGPDFDictionaryRef) -> CGPDFStreamRef? {
        guard let appearance = dictionary(node, "AP") else { return nil }
        if let states = dictionary(appearance, "N"), let selected = name(node, "AS") { return stream(states, selected) }
        return stream(appearance, "N")
    }
    static func decoded(_ stream: CGPDFStreamRef) throws -> Data {
        var format = CGPDFDataFormat.raw
        guard let bytes = CGPDFStreamCopyData(stream, &format), format == .raw else { throw Invalid.structure }
        return bytes as Data
    }
    static func appearance(_ node: CGPDFDictionaryRef) throws -> Data? {
        try normal(node).map { try decoded($0) }
    }

    static func formAppearance(_ stream: CGPDFStreamRef) throws -> Appearance {
        let allowed: Set<String> = ["Type", "Subtype", "BBox", "Matrix", "Resources", "FormType", "Length", "Filter", "DecodeParms"]
        guard let form = CGPDFStreamGetDictionary(stream), try keys(form, limit: allowed.count).isSubset(of: allowed),
              name(form, "Type") == "XObject", name(form, "Subtype") == "Form",
              object(form, "FormType") == nil || integer(form, "FormType") == 1,
              let bounds = array(form, "BBox"), CGPDFArrayGetCount(bounds) == 4,
              let transform = array(form, "Matrix"), CGPDFArrayGetCount(transform) == 6,
              let resources = dictionary(form, "Resources") else { throw Invalid.structure }
        let box = try numbers(form, "BBox"), matrix = try numbers(form, "Matrix")
        let determinant = matrix[0] * matrix[3] - matrix[1] * matrix[2]
        let program = try decoded(stream)
        guard box[0] < box[2], box[1] < box[3], determinant.isFinite, determinant != 0,
              !program.isEmpty, program.count <= 64 * 1024 else { throw Invalid.structure }
        let resourceKeys = try keys(resources, limit: 1)
        let binding: [String]
        if resourceKeys.isEmpty {
            binding = []
        } else {
            let fontKeys = ["Type", "Subtype", "BaseFont", "Encoding"]
            guard resourceKeys == ["Font"], let fonts = dictionary(resources, "Font"),
                  try keys(fonts, limit: 1) == ["Helv"], let font = dictionary(fonts, "Helv"),
                  try keys(font, limit: fontKeys.count) == Set(fontKeys) else { throw Invalid.structure }
            binding = try fontKeys.map { key in
                guard let value = name(font, key) else { throw Invalid.structure }
                return value
            }
            guard binding == ["Font", "Type1", "Helvetica", "WinAnsiEncoding"] else { throw Invalid.structure }
        }
        return Appearance(program: program, box: box, matrix: matrix, helveticaBinding: binding)
    }

    private struct ButtonPaint {
        var hasPath = false
        var painted = false
    }

    static func requireButtonPaint(_ stream: CGPDFStreamRef, on page: CGPDFPage) throws {
        guard let form = CGPDFStreamGetDictionary(stream), let resources = dictionary(form, "Resources") else {
            throw Invalid.structure
        }
        let parent = CGPDFContentStreamCreateWithPage(page)
        defer { withExtendedLifetime(page) { CGPDFContentStreamRelease(parent) } }
        let content = CGPDFContentStreamCreateWithStream(stream, resources, parent)
        defer { CGPDFContentStreamRelease(content) }
        let table = try XCTUnwrap(CGPDFOperatorTableCreate())
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "re") { scanner, context in
            var height: CGPDFReal = 0, width: CGPDFReal = 0, origin: CGPDFReal = 0
            guard let context, CGPDFScannerPopNumber(scanner, &height), height.isFinite, height != 0,
                  CGPDFScannerPopNumber(scanner, &width), width.isFinite, width != 0,
                  CGPDFScannerPopNumber(scanner, &origin), origin.isFinite,
                  CGPDFScannerPopNumber(scanner, &origin), origin.isFinite,
                  !CGPDFScannerPopObject(scanner, nil) else { return }
            context.assumingMemoryBound(to: ButtonPaint.self).pointee.hasPath = true
        }
        CGPDFOperatorTableSetCallback(table, "n") { _, context in
            context?.assumingMemoryBound(to: ButtonPaint.self).pointee.hasPath = false
        }
        for paint in ["S", "s", "f", "F", "f*", "B", "B*", "b", "b*"] {
            CGPDFOperatorTableSetCallback(table, paint) { scanner, context in
                guard let context else { return }
                let state = context.assumingMemoryBound(to: ButtonPaint.self)
                if state.pointee.hasPath, !CGPDFScannerPopObject(scanner, nil) { state.pointee.painted = true }
                state.pointee.hasPath = false
            }
        }
        var state = ButtonPaint()
        let scanned = withUnsafeMutablePointer(to: &state) { pointer in
            let scanner = CGPDFScannerCreate(content, table, pointer)
            defer { CGPDFScannerRelease(scanner) }
            return CGPDFScannerScan(scanner)
        }
        guard scanned, state.painted else { throw Invalid.structure }
    }
}

private nonisolated final class T068UIPageInvocations {
    private typealias Raw = T068UIRaw
    struct Invocation {
        let name: String
        let appearance: T068UIRaw.Appearance
    }

    private var draws: [Invocation] = []
    private var depth = 0
    private var inText = false
    private var failure: (any Error)?

    static func read(_ page: CGPDFPage) throws -> [Invocation] {
        guard let dictionary = page.dictionary, let resources = Raw.dictionary(dictionary, "Resources"),
              let bindings = Raw.dictionary(resources, "XObject"),
              (1...16).contains(CGPDFDictionaryGetCount(bindings)) else { throw Raw.Invalid.structure }
        var remaining = 64 * 1024
        func accountFor(_ stream: CGPDFStreamRef) throws {
            let size = try Raw.decoded(stream).count
            guard size <= remaining else { throw Raw.Invalid.structure }
            remaining -= size
        }
        if let stream = Raw.stream(dictionary, "Contents") {
            try accountFor(stream)
        } else if let contents = Raw.array(dictionary, "Contents"), (1...16).contains(CGPDFArrayGetCount(contents)) {
            for index in 0..<CGPDFArrayGetCount(contents) {
                var stream: CGPDFStreamRef?
                guard CGPDFArrayGetStream(contents, index, &stream), let stream else { throw Raw.Invalid.structure }
                try accountFor(stream)
            }
        } else { throw Raw.Invalid.structure }

        let observer = T068UIPageInvocations()
        let content = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(content) }
        let table = try XCTUnwrap(CGPDFOperatorTableCreate())
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { scanner, info in T068UIPageInvocations.receive(scanner, info, "q") }
        CGPDFOperatorTableSetCallback(table, "Q") { scanner, info in T068UIPageInvocations.receive(scanner, info, "Q") }
        CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in T068UIPageInvocations.receive(scanner, info, "cm") }
        CGPDFOperatorTableSetCallback(table, "BT") { scanner, info in T068UIPageInvocations.receive(scanner, info, "BT") }
        CGPDFOperatorTableSetCallback(table, "ET") { scanner, info in T068UIPageInvocations.receive(scanner, info, "ET") }
        CGPDFOperatorTableSetCallback(table, "Tf") { scanner, info in T068UIPageInvocations.receive(scanner, info, "Tf") }
        CGPDFOperatorTableSetCallback(table, "Td") { scanner, info in T068UIPageInvocations.receive(scanner, info, "Td") }
        CGPDFOperatorTableSetCallback(table, "Tj") { scanner, info in T068UIPageInvocations.receive(scanner, info, "Tj") }
        CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in T068UIPageInvocations.receive(scanner, info, "Do") }
        for unsupported in ["w", "J", "j", "M", "d", "ri", "i", "gs", "m", "l", "c", "v", "y", "h", "re",
                            "S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n", "W", "W*", "Tc", "Tw", "Tz",
                            "TL", "Tr", "Ts", "TD", "Tm", "T*", "TJ", "'", "\"", "d0", "d1", "CS", "cs", "SC",
                            "SCN", "sc", "scn", "G", "g", "RG", "rg", "K", "k", "sh", "BI", "ID", "EI", "MP",
                            "DP", "BMC", "BDC", "EMC", "BX", "EX"] {
            CGPDFOperatorTableSetCallback(table, unsupported) { scanner, info in T068UIPageInvocations.receive(scanner, info, "unsupported") }
        }
        let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(observer).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        let success = CGPDFScannerScan(scanner)
        if let failure = observer.failure { throw failure }
        guard success, observer.depth == 0, !observer.inText else { throw Raw.Invalid.structure }
        return observer.draws
    }

    private static func receive(_ scanner: CGPDFScannerRef, _ info: UnsafeMutableRawPointer?, _ op: String) {
        guard let info else { CGPDFScannerStop(scanner); return }
        let observer = Unmanaged<T068UIPageInvocations>.fromOpaque(info).takeUnretainedValue()
        do { try observer.apply(scanner, op) }
        catch { observer.failure = error; CGPDFScannerStop(scanner) }
    }

    private func apply(_ scanner: CGPDFScannerRef, _ op: String) throws {
        var number: CGPDFReal = 0
        var name: UnsafePointer<CChar>?
        switch op {
        case "q":
            guard !inText, depth < 16 else { throw Raw.Invalid.structure }; depth += 1
        case "Q":
            guard !inText, depth > 0 else { throw Raw.Invalid.structure }; depth -= 1
        case "cm":
            guard !inText else { throw Raw.Invalid.structure }
            for _ in 0..<6 {
                guard CGPDFScannerPopNumber(scanner, &number), number.isFinite else { throw Raw.Invalid.structure }
            }
        case "BT", "ET":
            guard inText == (op == "ET") else { throw Raw.Invalid.structure }; inText.toggle()
        case "Tf":
            guard inText, CGPDFScannerPopNumber(scanner, &number), number.isFinite,
                  CGPDFScannerPopName(scanner, &name), name != nil else { throw Raw.Invalid.structure }
        case "Td":
            guard inText, CGPDFScannerPopNumber(scanner, &number), number.isFinite,
                  CGPDFScannerPopNumber(scanner, &number), number.isFinite else { throw Raw.Invalid.structure }
        case "Tj":
            var literal: CGPDFStringRef?
            guard inText, CGPDFScannerPopString(scanner, &literal), literal != nil else { throw Raw.Invalid.structure }
        case "Do":
            var stream: CGPDFStreamRef?
            guard !inText, depth > 0, draws.count < 2, CGPDFScannerPopName(scanner, &name), let name,
                  let binding = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "XObject", name),
                  CGPDFObjectGetValue(binding, .stream, &stream), let stream else { throw Raw.Invalid.structure }
            draws.append(Invocation(name: String(cString: name), appearance: try Raw.formAppearance(stream)))
        default: throw Raw.Invalid.structure
        }
        var extra: CGPDFObjectRef?
        guard !CGPDFScannerPopObject(scanner, &extra) else { throw Raw.Invalid.structure }
    }
}

@MainActor
private enum T068UIOracle {
    private typealias Raw = T068UIRaw
    private static let flattenSelection = ["T068-person", T068UIFixture.squareID]
    private static let flattenedWidgets = Set(flattenSelection)
    private static let buttonOnStates = ["T068-accepted": "Approved", "T068-email": "Email", "T068-phone": "Phone"]
    private enum InvocationMismatch: Error, Equatable { case ambiguousSelection, missingExactDraw(String) }

    static func checkFixturePair(_ bytes: Data, kind: T068UIFixture.Kind) throws {
        try checkFixture(bytes, kind: kind)
        let raw = try Raw(bytes), plain = try Raw(T068UIFixture.make(.plain))
        XCTAssertEqual(raw.document.numberOfPages, 2, kind.rawValue)
        XCTAssertEqual(plain.document.numberOfPages, 2)
        let fields = try raw.fields(), plainFields = try plain.fields()
        let excluded = kind == .unregistered ? Set(["person.name"]) : Set<String>()
        XCTAssertEqual(Set(fields.keys), Set(plainFields.keys).subtracting(excluded))
        let person = try annotation(raw, "T068-person")
        if kind == .unregistered {
            let parent = try XCTUnwrap(Raw.dictionary(person, "Parent"))
            XCTAssertEqual(Raw.text(parent, "T"), "person")
            XCTAssertEqual(try Raw.dictionaries(XCTUnwrap(Raw.array(parent, "Kids"))), [person])
        } else {
            XCTAssertEqual(fields["person.name"], person)
        }
        for number in 1...2 {
            let nodes = try raw.annotations(number)
            let page = try XCTUnwrap(raw.document.page(at: number))
            let pageDictionary = try XCTUnwrap(page.dictionary)
            let baselinePage = try XCTUnwrap(plain.document.page(at: number))
            XCTAssertEqual(try pagePixels(raw, number), try pagePixels(plain, number), "Unchanged page-content raster: \(number)")
            XCTAssertEqual(nodes.compactMap { Raw.text($0, "NM") }, try plain.annotations(number).compactMap { Raw.text($0, "NM") })
            for node in nodes {
                let id = try XCTUnwrap(Raw.text(node, "NM"))
                let baseline = try annotation(plain, id)
                XCTAssertEqual(Raw.dictionary(node, "P"), pageDictionary, id)
                XCTAssertEqual(Raw.name(node, "Subtype"), Raw.name(baseline, "Subtype"), id)
                XCTAssertEqual(try Raw.rectangle(node), try Raw.rectangle(baseline), id)
                if id == "T068-person" && [.missing, .stale, .malformed, .backgroundText].contains(kind) { continue }
                if let onState = buttonOnStates[id] {
                    XCTAssertEqual(try buttonAppearances(node, onState: onState, page: page),
                                   try buttonAppearances(baseline, onState: onState, page: baselinePage),
                                   "Unchanged stored button appearances: \(id)")
                } else {
                    XCTAssertEqual(try directAppearance(node), try directAppearance(baseline), "Unchanged stored appearance: \(id)")
                }
            }
        }
    }

    static func checkStoredReference() throws {
        let plain = try Raw(T068UIFixture.make(.plain)), reference = try Raw(T068UIFixture.make(.storedReference))
        let original = try pagePixels(plain, 1), composed = try pagePixels(reference, 1)
        XCTAssertEqual(try pagePixels(plain, 2), try pagePixels(reference, 2))
        let person = try XCTUnwrap(T068UIFixture.widgets.first { $0.id == "T068-person" })
        let masks = try [person.rect, T068UIFixture.squareRect].map { rect in
            try bitmap { context in
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(rect)
            }
        }
        var touched = Set<Int>(), outside = 0
        for pixel in stride(from: 0, to: original.count, by: 4) where original[pixel..<pixel + 4] != composed[pixel..<pixel + 4] {
            if let footprint = masks.firstIndex(where: { $0[pixel] == 0 }) { touched.insert(footprint) }
            else { outside += 1 }
        }
        XCTAssertEqual(touched, Set([0, 1]), "The reference must paint both selected stored appearances")
        XCTAssertEqual(outside, 0, "The reference must not paint beyond the selection")
    }

    static func checkSelectedInvocations() throws {
        let original = try Raw(T068UIFixture.make(.plain))
        let reference = try Raw(T068UIFixture.make(.storedReference))
        let decoy = try Raw(T068UIFixture.make(.storedReference, unusedStoredSquare: true))
        let intended = try T068UIPageInvocations.read(XCTUnwrap(reference.document.page(at: 1)))
        XCTAssertEqual(intended.map(\.name), ["StoredWidget", "StoredSquare"])
        try requireSelectedInvocations(intended, from: original)

        let decoyPage = try XCTUnwrap(decoy.document.page(at: 1))
        let decoyResources = try XCTUnwrap(Raw.dictionary(XCTUnwrap(decoyPage.dictionary), "Resources"))
        let decoyBindings = try XCTUnwrap(Raw.dictionary(decoyResources, "XObject"))
        let unused = try XCTUnwrap(Raw.stream(decoyBindings, "StoredSquare"))
        XCTAssertEqual(try Raw.formAppearance(unused), try directAppearance(annotation(original, T068UIFixture.squareID)))
        XCTAssertEqual(try pagePixels(decoy, 1), try pagePixels(reference, 1), "A raster-identical substitute is not exact reuse")
        let substituted = try T068UIPageInvocations.read(decoyPage)
        XCTAssertEqual(substituted.map(\.name), ["StoredWidget", "AlternateSquare"])
        XCTAssertThrowsError(try requireSelectedInvocations(substituted, from: original)) { error in
            XCTAssertEqual(error as? InvocationMismatch, .missingExactDraw(T068UIFixture.squareID))
        }
    }

    static func checkFixture(_ bytes: Data, kind: T068UIFixture.Kind) throws {
        let raw = try Raw(bytes)
        let catalog = try XCTUnwrap(raw.document.catalog)
        let form = try XCTUnwrap(Raw.dictionary(catalog, "AcroForm"))
        switch kind {
        case .xfa:
            _ = try XCTUnwrap(Raw.stream(form, "XFA"))
            XCTAssertNil(Raw.object(catalog, "OpenAction"))
        case .script, .action:
            let action = try XCTUnwrap(Raw.dictionary(catalog, "OpenAction"))
            XCTAssertNil(Raw.object(action, "Next"))
            XCTAssertNil(Raw.object(form, "XFA"))
            if kind == .script {
                XCTAssertEqual(Raw.name(action, "S"), "JavaScript")
                XCTAssertEqual(Raw.text(action, "JS"), "app.alert(\"T068_SCRIPT_SENTINEL\");")
            } else {
                XCTAssertEqual(Raw.name(action, "S"), "Named")
                XCTAssertEqual(Raw.name(action, "N"), "NextPage")
            }
        case .missing, .stale, .malformed, .unregistered, .needsAppearances, .boundedValue, .partialBoundedValue, .backgroundText:
            let widget = try annotation(raw, "T068-person")
            let square = try annotation(raw, T068UIFixture.squareID)
            _ = try XCTUnwrap(Raw.normal(square), "Paired square must have a supported stored appearance")
            XCTAssertEqual(Raw.text(widget, "V"), "Before")
            switch kind {
            case .missing: XCTAssertNil(Raw.object(widget, "AP"))
            case .stale:
                let appearance = try payload(raw, "T068-person")
                XCTAssertTrue(String(decoding: appearance, as: UTF8.self).contains("(Outdated)"))
            case .malformed:
                let appearance = try XCTUnwrap(Raw.dictionary(widget, "AP"))
                let states = try XCTUnwrap(Raw.dictionary(appearance, "N"))
                _ = try XCTUnwrap(Raw.stream(states, "WrongShape"))
                XCTAssertNil(Raw.object(widget, "AS"))
                XCTAssertNil(Raw.normal(widget))
            case .unregistered:
                XCTAssertNil(try raw.fields()["person.name"])
                XCTAssertNotNil(Raw.dictionary(widget, "Parent"))
            case .needsAppearances:
                var flag = false
                XCTAssertTrue(CGPDFDictionaryGetBoolean(form, "NeedAppearances", &flag) && flag)
            case .boundedValue, .partialBoundedValue: XCTAssertEqual(Raw.integer(widget, "MaxLen"), 8)
            case .backgroundText:
                let appearance = try payload(raw, "T068-person")
                XCTAssertTrue(String(decoding: appearance, as: UTF8.self).contains("0 0 140 24 re f"))
            default: break
            }
        case .plain, .storedReference, .visualSignature, .namedSquare: break
        }
    }

    private struct FormGraph {
        let roots: [String]
        let nodes: [String: CGPDFDictionaryRef]
        let kids: [String: [String]]
        let pages: [Int: Set<String>]
    }

    private static func graph(_ raw: Raw, excludingFlattenedItems: Bool, pageMark: String? = nil) throws -> FormGraph {
        let catalog = try XCTUnwrap(raw.document.catalog)
        let form = try XCTUnwrap(Raw.dictionary(catalog, "AcroForm"))
        let roots = try Raw.dictionaries(try XCTUnwrap(Raw.array(form, "Fields")))
        var registrations: [String: CGPDFDictionaryRef] = [:]
        var pages: [Int: Set<String>] = [:]
        XCTAssertEqual(raw.document.numberOfPages, 2)
        for number in 1...2 {
            let page = try XCTUnwrap(raw.document.page(at: number)?.dictionary)
            var ids: Set<String> = []
            for node in try raw.annotations(number) {
                let id = try XCTUnwrap(Raw.text(node, "NM"))
                if number == 1, id == pageMark { continue }
                XCTAssertNil(registrations.updateValue(node, forKey: id), "Duplicate registration: \(id)")
                XCTAssertEqual(Raw.dictionary(node, "P"), page, "Wrong /P alias for \(id)")
                ids.insert(id)
            }
            let expected = Set(T068UIFixture.widgets.filter { $0.page == number }.map(\.id) +
                (number == 1 ? [T068UIFixture.squareID] : []))
            XCTAssertEqual(ids, excludingFlattenedItems ? expected.subtracting(flattenedWidgets) : expected)
            pages[number] = ids
        }

        var nodes: [String: CGPDFDictionaryRef] = [:]
        var kids: [String: [String]] = [:]
        var visited: Set<CGPDFDictionaryRef> = []
        var linkedWidgets: Set<String> = []
        func visit(_ node: CGPDFDictionaryRef, path: String, parent: CGPDFDictionaryRef?, depth: Int) throws -> String {
            guard depth < 16, visited.insert(node).inserted else { throw Raw.Invalid.structure }
            if let parent {
                XCTAssertEqual(Raw.dictionary(node, "Parent"), parent, "Wrong /Parent alias for \(path)")
            } else {
                XCTAssertNil(Raw.object(node, "Parent"), "Root unexpectedly has /Parent")
            }
            let component = Raw.text(node, "T")
            let key: String
            if let component, !component.isEmpty {
                key = path.isEmpty ? component : "\(path).\(component)"
            } else {
                let id = try XCTUnwrap(Raw.text(node, "NM"))
                XCTAssertNotNil(parent, "Unnamed field root")
                XCTAssertNil(Raw.object(node, "T"), "Radio widget must inherit the field name")
                key = "\(path)#\(id)"
            }
            guard nodes.updateValue(node, forKey: key) == nil else { throw Raw.Invalid.structure }
            if Raw.name(node, "Subtype") == "Widget" {
                let id = try XCTUnwrap(Raw.text(node, "NM"))
                XCTAssertEqual(registrations[id], node, "Field and page must resolve to the same widget: \(key)")
                XCTAssertTrue(linkedWidgets.insert(id).inserted)
            }
            if Raw.object(node, "Kids") != nil {
                let children = try Raw.dictionaries(try XCTUnwrap(Raw.array(node, "Kids")))
                let childKeys = try children.map { try visit($0, path: key, parent: node, depth: depth + 1) }
                kids[key] = childKeys
            }
            return key
        }
        let rootNames = try roots.map { try visit($0, path: "", parent: nil, depth: 0) }
        let expectedRoots = ["office", "accepted", "contact", "topics", "region", "initials"]
        XCTAssertEqual(Set(rootNames), Set(excludingFlattenedItems ? expectedRoots : ["person"] + expectedRoots))
        var expectedKids = ["office": ["office.name"], "contact": ["contact#T068-email", "contact#T068-phone"]]
        if !excludingFlattenedItems { expectedKids["person"] = ["person.name"] }
        XCTAssertEqual(kids, expectedKids)
        XCTAssertEqual(linkedWidgets, Set(registrations.keys).subtracting([T068UIFixture.squareID]))
        var aliases = ["office.name": "T068-office", "accepted": "T068-accepted", "contact#T068-email": "T068-email",
                       "contact#T068-phone": "T068-phone", "topics": "T068-topics", "region": "T068-region", "initials": "T068-initials"]
        if !excludingFlattenedItems { aliases["person.name"] = "T068-person" }
        for (key, id) in aliases {
            let node = try XCTUnwrap(nodes[key], key)
            let registered = try XCTUnwrap(registrations[id], id)
            XCTAssertEqual(node, registered, "Wrong registration for \(key)")
        }
        if let square = registrations[T068UIFixture.squareID] { nodes["#square"] = square }
        return FormGraph(roots: rootNames, nodes: nodes, kids: kids, pages: pages)
    }

    private enum Entry: Equatable {
        case name(String), text(String), integer(Int), strings([String]), integers([Int]), numbers([CGFloat]), options([[String]])
    }

    private static func entry(_ node: CGPDFDictionaryRef, _ key: String) throws -> Entry? {
        guard let object = Raw.object(node, key) else { return nil }
        switch (key, CGPDFObjectGetType(object)) {
        case ("FT", .name), ("AS", .name), ("V", .name), ("Type", .name), ("Subtype", .name):
            return .name(try XCTUnwrap(Raw.name(node, key)))
        case ("V", .string), ("T", .string), ("NM", .string): return .text(try XCTUnwrap(Raw.text(node, key)))
        case ("Ff", .integer), ("F", .integer), ("MaxLen", .integer): return .integer(try XCTUnwrap(Raw.integer(node, key)))
        case ("V", .array): return .strings(try Raw.strings(try XCTUnwrap(Raw.array(node, key))))
        case ("Opt", .array): return .options(try Raw.options(node))
        case ("Rect", .array): return .numbers(try Raw.numbers(node, key))
        case ("I", .array):
            let array = try XCTUnwrap(Raw.array(node, key))
            return .integers(try (0..<CGPDFArrayGetCount(array)).map { index in
                var value: CGPDFInteger = 0
                guard CGPDFArrayGetInteger(array, index, &value) else { throw Raw.Invalid.structure }
                return value
            })
        default: XCTFail("Unexpected PDF type for /\(key)"); throw Raw.Invalid.structure
        }
    }

    private static func preserveGraph(_ before: Raw, _ after: Raw, beforeFlattened: Bool = false,
                                      afterFlattened: Bool = false, changing: [String: Set<String>] = [:],
                                      pageMark: String? = nil) throws {
        let old = try graph(before, excludingFlattenedItems: beforeFlattened)
        let saved = try graph(after, excludingFlattenedItems: afterFlattened, pageMark: pageMark)
        let removes = afterFlattened && !beforeFlattened
        let removed: Set<String> = removes ? ["person", "person.name", "#square"] : []
        XCTAssertEqual(saved.roots, old.roots.filter { !removed.contains($0) })
        XCTAssertEqual(saved.kids, old.kids.filter { !removed.contains($0.key) })
        XCTAssertEqual(saved.pages, old.pages.mapValues { removes ? $0.subtracting(flattenedWidgets) : $0 })
        XCTAssertEqual(Set(saved.nodes.keys), Set(old.nodes.keys).subtracting(removed))
        for (id, previous) in old.nodes where !removed.contains(id) {
            let current = try XCTUnwrap(saved.nodes[id], id)
            for key in ["FT", "Ff", "Opt", "Type", "Subtype", "F", "T", "NM", "Rect", "MaxLen", "V", "AS", "I"]
                where changing[id]?.contains(key) != true {
                XCTAssertEqual(try entry(current, key), try entry(previous, key), "\(id) /\(key)")
            }
            if let widgetID = Raw.text(previous, "NM"), let onState = buttonOnStates[widgetID] {
                let previousPageNumber = try XCTUnwrap(old.pages.first { $0.value.contains(widgetID) }?.key, widgetID)
                let currentPageNumber = try XCTUnwrap(saved.pages.first { $0.value.contains(widgetID) }?.key, widgetID)
                let previousPage = try XCTUnwrap(before.document.page(at: previousPageNumber), widgetID)
                let currentPage = try XCTUnwrap(after.document.page(at: currentPageNumber), widgetID)
                let previousStates = try buttonAppearances(previous, onState: onState, page: previousPage)
                let currentStates = try buttonAppearances(current, onState: onState, page: currentPage)
                if changing[id]?.contains("AS") != true {
                    XCTAssertEqual(currentStates, previousStates, "Retained normal appearance states: \(widgetID)")
                }
            }
        }
    }

    static func filled(_ url: URL, original: Data) throws {
        let bytes = try Data(contentsOf: url)
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        let before = try Raw(original), after = try Raw(bytes)
        try preserveGraph(before, after, changing: ["person.name": ["V"], "accepted": ["V", "AS"], "contact": ["V"],
            "contact#T068-email": ["AS"], "contact#T068-phone": ["AS"], "topics": ["V", "I"], "region": ["V"]])
        let fields = try after.fields(), oldFields = try before.fields()
        XCTAssertEqual(Set(fields.keys), Set(oldFields.keys))
        try pdfKitInventory(pdf, excluding: [])
        XCTAssertEqual(try pdfKitWidget(pdf, "T068-person").widgetStringValue, "After")
        XCTAssertEqual(try pdfKitWidget(pdf, "T068-office").widgetStringValue, "Read Only")
        let comboValue = try XCTUnwrap(try pdfKitWidget(pdf, "T068-region").widgetStringValue)
        XCTAssertTrue(["south", "South"].contains(comboValue), "PDFKit must read the selected combo item")

        let text = try XCTUnwrap(fields["person.name"]), office = try XCTUnwrap(fields["office.name"])
        XCTAssertEqual(Raw.text(text, "V"), "After")
        XCTAssertEqual(Raw.integer(text, "Ff"), 2)
        XCTAssertEqual(Raw.text(office, "V"), "Read Only")
        XCTAssertEqual(Raw.integer(office, "Ff"), 1)
        try checkbox(after, expected: "Approved")
        let group = try XCTUnwrap(fields["contact"])
        XCTAssertEqual(Raw.name(group, "V"), "Phone")
        let kids = try Raw.dictionaries(try XCTUnwrap(Raw.array(group, "Kids")))
        XCTAssertEqual(kids.compactMap { Raw.text($0, "NM") }, ["T068-email", "T068-phone"])
        XCTAssertEqual(kids.compactMap { Raw.name($0, "AS") }, ["Off", "Phone"])
        let list = try XCTUnwrap(fields["topics"]), combo = try XCTUnwrap(fields["region"])
        XCTAssertEqual(try Raw.strings(try XCTUnwrap(Raw.array(list, "V"))), ["design", "qa"])
        XCTAssertEqual(try Raw.numbers(list, "I"), [0, 1])
        XCTAssertEqual(try entry(list, "I"), .integers([0, 1]))
        XCTAssertEqual(Raw.text(combo, "V"), "south")
        XCTAssertEqual(try Raw.options(list), [["design", "Design"], ["qa", "Quality"]])
        XCTAssertEqual(try Raw.options(combo), [["north", "North"], ["south", "South"]])

        let sourcePDF = try XCTUnwrap(PDFDocument(data: original))
        for id in ["T068-person", "T068-accepted", "T068-email", "T068-phone", "T068-topics", "T068-region"] {
            let oldPayload = try payload(before, id), newPayload = try payload(after, id)
            XCTAssertFalse(newPayload.isEmpty, id)
            XCTAssertNotEqual(oldPayload, newPayload, "Selected appearance must change: \(id)")
            XCTAssertNotEqual(try widgetPixels(sourcePDF, id), try widgetPixels(pdf, id), "Displayed value must change: \(id)")
        }
        for id in ["T068-office", "T068-initials", T068UIFixture.squareID] {
            XCTAssertEqual(try payload(before, id), try payload(after, id), "Unedited appearance: \(id)")
        }
    }

    static func visual(_ url: URL, original: Data, input: T068MarkInput, bounds: CGRect) throws -> Data {
        let bytes = try Data(contentsOf: url)
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        let before = try Raw(original), after = try Raw(bytes)
        let namesBefore = Set(try before.annotations(1).compactMap { Raw.text($0, "NM") })
        let added = try after.annotations(1).filter { node in
            guard let name = Raw.text(node, "NM") else { return true }
            return !namesBefore.contains(name)
        }
        XCTAssertEqual(added.count, 1)
        let mark = try XCTUnwrap(added.first)
        let markID = try XCTUnwrap(Raw.text(mark, "NM"))
        XCTAssertNotNil(UUID(uuidString: markID))
        let subtype: String
        switch input {
        case .typed: subtype = "FreeText"
        case .drawn: subtype = "Ink"
        }
        XCTAssertEqual(Raw.name(mark, "Subtype"), subtype)
        XCTAssertEqual(try Raw.rectangle(mark), bounds)
        XCTAssertFalse(try XCTUnwrap(Raw.appearance(mark)).isEmpty)
        try preserveGraph(before, after, pageMark: markID)
        try pdfKitInventory(pdf, excluding: [])
        let fields = try after.fields(), oldFields = try before.fields()
        XCTAssertEqual(Set(fields.keys), Set(oldFields.keys))
        let signature = try XCTUnwrap(fields["initials"]), catalog = try XCTUnwrap(after.document.catalog)
        XCTAssertEqual(Raw.name(signature, "FT"), "Sig")
        XCTAssertEqual(try Raw.rectangle(annotation(after, "T068-initials")), T068UIFixture.widgets[6].rect)
        var object: CGPDFObjectRef?
        XCTAssertFalse(CGPDFDictionaryGetObject(signature, "V", &object), "Visible mark must not create a signature value")
        XCTAssertFalse(CGPDFDictionaryGetObject(catalog, "Perms", &object), "Visible mark must not create a certification policy")
        for item in T068UIFixture.widgets {
            XCTAssertEqual(try payload(before, item.id), try payload(after, item.id), item.id)
        }
        XCTAssertEqual(try payload(before, T068UIFixture.squareID), try payload(after, T068UIFixture.squareID))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let visualMark = try XCTUnwrap(page.annotations.first { $0.bounds == bounds && $0.type == subtype })
        let rendered = try markRaster(visualMark, bounds: bounds)
        let baseline = try markRaster(nil, bounds: bounds)
        XCTAssertGreaterThan(darkPixels(rendered.pixels), darkPixels(baseline.pixels) + 8, "Mark must add visible ink")
        switch input {
        case let .typed(text):
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.recognitionLanguages = ["en-US"]
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(cgImage: rendered.image, options: [:]).perform([request])
            let recognized = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ")
            XCTAssertEqual(recognized, text, "The independently rendered mark must show the actual input")
        case let .drawn(mirrored):
            try drawnMark(rendered, baseline: baseline, mirrored: mirrored)
        }
        return rendered.pixels
    }

    static func textEdit(_ url: URL, original: Data) throws {
        let bytes = try Data(contentsOf: url)
        let before = try Raw(original), after = try Raw(bytes)
        try preserveGraph(before, after, changing: ["person.name": ["V"]])
        let field = try XCTUnwrap(try after.fields()["person.name"])
        XCTAssertEqual(Raw.text(field, "V"), "After")
        let pdf = try XCTUnwrap(PDFDocument(data: bytes)), source = try XCTUnwrap(PDFDocument(data: original))
        XCTAssertEqual(try pdfKitWidget(pdf, "T068-person").widgetStringValue, "After")
        XCTAssertNotEqual(try widgetPixels(source, "T068-person"), try widgetPixels(pdf, "T068-person"))
        for id in T068UIFixture.widgets.map(\.id) + [T068UIFixture.squareID] where id != "T068-person" {
            XCTAssertEqual(try payload(before, id), try payload(after, id), id)
        }
    }

    static func checkboxEdit(_ url: URL, from source: URL, excludingFlattenedItems: Bool) throws {
        let before = try Raw(Data(contentsOf: source)), after = try Raw(Data(contentsOf: url))
        try preserveGraph(before, after, beforeFlattened: excludingFlattenedItems,
                          afterFlattened: excludingFlattenedItems, changing: ["accepted": ["V", "AS"]])
    }

    static func checkbox(_ url: URL, expected: String) throws {
        try checkbox(Raw(Data(contentsOf: url)), expected: expected)
    }

    static func namedSquareFlattened(_ url: URL, original: Data) throws {
        let before = try Raw(original), after = try Raw(Data(contentsOf: url))
        let name = T068UIFixture.namedSquareID
        let square = try XCTUnwrap(try before.annotations(1).first { Raw.text($0, "NM") == name })
        XCTAssertEqual(try Raw.rectangle(square), T068UIFixture.squareRect)
        for page in 1...2 {
            let originalNames = try before.annotations(page).map { try XCTUnwrap(Raw.text($0, "NM")) }
            let savedNames = try after.annotations(page).map { try XCTUnwrap(Raw.text($0, "NM")) }
            XCTAssertEqual(savedNames, originalNames.filter { $0 != name })
        }
        XCTAssertEqual(Set(try after.fields().keys), Set(try before.fields().keys))
        let first = try XCTUnwrap(after.document.page(at: 1))
        let draws = try T068UIPageInvocations.read(first)
        XCTAssertEqual(draws.map(\.appearance), [try directAppearance(square)])
        XCTAssertEqual(try pagePixels(after, 2), try pagePixels(before, 2))
    }

    private static func checkbox(_ raw: Raw, expected: String) throws {
        let fields = try raw.fields(), check = try annotation(raw, "T068-accepted")
        XCTAssertEqual(Raw.name(try XCTUnwrap(fields["accepted"]), "V"), expected)
        XCTAssertEqual(Raw.name(check, "AS"), expected)
    }

    static func flattened(_ url: URL, original: Data, reference: Data) throws {
        let bytes = try Data(contentsOf: url)
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        let before = try Raw(original), after = try Raw(bytes), expected = try Raw(reference)
        try preserveGraph(before, after, afterFlattened: true)
        let fields = try after.fields(), oldFields = try before.fields()
        XCTAssertEqual(Set(fields.keys), Set(oldFields.keys).subtracting(["person.name"]))
        let selected = flattenedWidgets
        for page in 1...2 {
            let originalIDs = try before.annotations(page).compactMap { Raw.text($0, "NM") }
            let saved = try after.annotations(page)
            let savedIDs = saved.compactMap { Raw.text($0, "NM") }
            XCTAssertEqual(saved.count, savedIDs.count)
            XCTAssertEqual(Set(savedIDs), Set(originalIDs).subtracting(selected))
        }
        try pdfKitInventory(pdf, excluding: selected)
        try checkbox(after, expected: "Off")
        for item in T068UIFixture.widgets where !selected.contains(item.id) {
            XCTAssertEqual(try Raw.rectangle(annotation(after, item.id)), item.rect)
            if buttonOnStates[item.id] == nil {
                XCTAssertEqual(try directAppearance(annotation(before, item.id)),
                               try directAppearance(annotation(after, item.id)), "Retained normal appearance: \(item.id)")
            }
        }

        let first = try XCTUnwrap(after.document.page(at: 1))
        try requireSelectedInvocations(T068UIPageInvocations.read(first), from: before)
        let originalPixels = try pagePixels(before, 1), referencePixels = try pagePixels(expected, 1)
        XCTAssertNotEqual(originalPixels, referencePixels, "Reference must actually add the selected appearances")
        XCTAssertEqual(try pagePixels(after, 1), referencePixels, "Page content must paint the exact stored appearances")
        XCTAssertEqual(try pagePixels(after, 2), try pagePixels(before, 2), "Unselected page content must not change")
    }

    private static func directAppearance(_ node: CGPDFDictionaryRef) throws -> Raw.Appearance {
        guard let appearance = Raw.dictionary(node, "AP"), let normal = Raw.stream(appearance, "N") else {
            throw Raw.Invalid.structure
        }
        return try Raw.formAppearance(normal)
    }

    private static func buttonAppearances(_ node: CGPDFDictionaryRef, onState: String,
                                          page: CGPDFPage) throws -> [String: Raw.Appearance] {
        let required: Set<String> = ["Off", onState]
        guard let appearance = Raw.dictionary(node, "AP"), let states = Raw.dictionary(appearance, "N"),
              try Raw.keys(states, limit: required.count) == required,
              let active = Raw.name(node, "AS"), required.contains(active) else { throw Raw.Invalid.structure }
        var appearances: [String: Raw.Appearance] = [:]
        for state in required.sorted() {
            let stream = try XCTUnwrap(Raw.stream(states, state), "Missing normal Form stream: /\(state)")
            appearances[state] = try Raw.formAppearance(stream)
            try Raw.requireButtonPaint(stream, on: page)
        }
        return appearances
    }

    private static func requireSelectedInvocations(_ draws: [T068UIPageInvocations.Invocation], from original: Raw) throws {
        let expected = try flattenSelection.map { try directAppearance(annotation(original, $0)) }
        guard expected.count == draws.count, expected[0] != expected[1] else { throw InvocationMismatch.ambiguousSelection }
        for (id, stored) in zip(flattenSelection, expected) {
            guard draws.filter({ $0.appearance == stored }).count == 1 else { throw InvocationMismatch.missingExactDraw(id) }
        }
    }

    private static func widgetPixels(_ document: PDFDocument, _ id: String, inset: CGFloat = 0) throws -> Data {
        let widget = try pdfKitWidget(document, id)
        return try bitmap { context in
            if inset > 0 { context.clip(to: widget.bounds.insetBy(dx: inset, dy: inset)) }
            widget.draw(with: .mediaBox, in: context)
        }
    }

    private struct MarkRaster {
        let image: CGImage
        let pixels: Data
        let width: Int
        let height: Int

        func dark(_ column: Int, _ row: Int) -> Bool {
            let index = (row * width + column) * 4
            return pixels[index] < 128 && pixels[index + 1] < 128 && pixels[index + 2] < 128
        }
    }

    private static func markRaster(_ annotation: PDFAnnotation?, bounds: CGRect) throws -> MarkRaster {
        let scale: CGFloat = 5
        let width = Int(bounds.width * scale) + 1, height = Int(bounds.height * scale)
        let rowBytes = width * 4
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: rowBytes, space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: width - 1, y: height - 1, width: 1, height: 1))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        context.clip(to: bounds)
        annotation?.draw(with: .mediaBox, in: context)
        let image = try XCTUnwrap(context.makeImage()?.cropping(to: CGRect(x: 0, y: 0, width: width - 1, height: height)))
        let pixels = Data(bytes: try XCTUnwrap(context.data), count: rowBytes * height)
        return MarkRaster(image: image, pixels: pixels, width: width, height: height)
    }

    private static func drawnMark(_ rendered: MarkRaster, baseline: MarkRaster, mirrored: Bool) throws {
        let topIsFirst = rendered.dark(rendered.width - 1, 0)
        XCTAssertNotEqual(topIsFirst, rendered.dark(rendered.width - 1, rendered.height - 1), "Raster orientation marker")
        var ink: [CGPoint] = []
        for row in 0..<rendered.height {
            for column in 0..<(rendered.width - 1) where rendered.dark(column, row) && !baseline.dark(column, row) {
                ink.append(CGPoint(x: column, y: topIsFirst ? row : rendered.height - 1 - row))
            }
        }
        let minX = try XCTUnwrap(ink.map(\.x).min()), maxX = try XCTUnwrap(ink.map(\.x).max())
        let minY = try XCTUnwrap(ink.map(\.y).min()), maxY = try XCTUnwrap(ink.map(\.y).max())
        let width = maxX - minX, height = maxY - minY
        XCTAssertGreaterThan(width, 8, "Mark spans the annotation horizontally")
        XCTAssertGreaterThan(height, 8, "Mark spans the annotation vertically")
        guard width > 0, height > 0 else { throw Raw.Invalid.structure }
        let normalized = ink.map { point in
            let horizontal = (point.x - minX) / width
            return CGPoint(x: mirrored ? 1 - horizontal : horizontal, y: (point.y - minY) / height)
        }
        func count(_ columns: ClosedRange<CGFloat>, _ rows: ClosedRange<CGFloat>) -> Int {
            normalized.reduce(into: 0) { count, point in
                if columns.contains(point.x) && rows.contains(point.y) { count += 1 }
            }
        }
        XCTAssertGreaterThan(count(0.25...0.75, 0...0.18), 4, "Top bar")
        XCTAssertGreaterThan(count(0...0.18, 0.25...0.65), 4, "Spine on the input side")
        XCTAssertGreaterThan(count(0.65...0.96, 0.82...1), 4, "Offset lower segment")
        XCTAssertEqual(count(0.67...0.95, 0.25...0.65), 0, "No opposite spine")
        XCTAssertEqual(count(0.28...0.50, 0.82...1), 0, "Lower segment is separate from the spine")
    }

    private static func darkPixels(_ data: Data) -> Int {
        stride(from: 0, to: data.count, by: 4).reduce(into: 0) { count, index in
            if data[index] < 128 && data[index + 1] < 128 && data[index + 2] < 128 { count += 1 }
        }
    }

    private static func pagePixels(_ raw: Raw, _ number: Int) throws -> Data {
        let page = try XCTUnwrap(raw.document.page(at: number))
        return try bitmap { $0.drawPDFPage(page) }
    }

    private static func bitmap(_ draw: (CGContext) -> Void) throws -> Data {
        let rowBytes = 320 * 4, rows = 360
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 320, height: rows, bitsPerComponent: 8,
                                             bytesPerRow: rowBytes, space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 360))
        draw(context)
        return Data(bytes: try XCTUnwrap(context.data), count: rowBytes * rows)
    }

    private static func pdfKitInventory(_ document: PDFDocument, excluding: Set<String>) throws {
        XCTAssertEqual(document.pageCount, 2)
        for number in 1...2 {
            let page = try XCTUnwrap(document.page(at: number - 1))
            let expected = T068UIFixture.widgets.filter { $0.page == number && !excluding.contains($0.id) }
            XCTAssertEqual(page.annotations.filter { $0.type == "Widget" }.count, expected.count)
            for item in expected { XCTAssertTrue(try pdfKitWidget(document, item.id).hasAppearanceStream, item.id) }
        }
    }

    private static func pdfKitWidget(_ document: PDFDocument, _ id: String) throws -> PDFAnnotation {
        let item = try XCTUnwrap(T068UIFixture.widgets.first { $0.id == id })
        let page = try XCTUnwrap(document.page(at: item.page - 1))
        let widget = try XCTUnwrap(page.annotations.first { $0.bounds == item.rect && $0.type == "Widget" }, id)
        switch id {
        case "T068-person", "T068-office": XCTAssertEqual(widget.widgetFieldType, .text, id)
        case "T068-accepted", "T068-email", "T068-phone": XCTAssertEqual(widget.widgetFieldType, .button, id)
        case "T068-topics", "T068-region": XCTAssertEqual(widget.widgetFieldType, .choice, id)
        case "T068-initials": XCTAssertEqual(widget.widgetFieldType, .signature, id)
        default: XCTFail("Unknown fixture widget: \(id)")
        }
        return widget
    }

    private static func annotation(_ raw: Raw, _ id: String) throws -> CGPDFDictionaryRef {
        let page = id == T068UIFixture.squareID ? 1 : try XCTUnwrap(T068UIFixture.widgets.first { $0.id == id }?.page, id)
        return try XCTUnwrap(try raw.annotations(page).first { Raw.text($0, "NM") == id }, id)
    }

    private static func payload(_ raw: Raw, _ id: String) throws -> Data {
        try XCTUnwrap(Raw.appearance(annotation(raw, id)), "Missing stored normal appearance: \(id)")
    }
}
