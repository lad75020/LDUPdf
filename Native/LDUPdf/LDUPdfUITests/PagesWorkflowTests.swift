import CoreGraphics
import Foundation
import PDFKit
import XCTest

/// T046 authored UI contracts. Only launch/Open/reader identifiers are observed
/// in the frozen harness. Organize/Compare and pages.*/compare.* names below
/// are DECLARED proposed T051 acceptance controls, not shipping-UI claims.
/// An early gate failure throws; all downstream interactions then stay unrun.
@MainActor final class PagesWorkflowTests: XCTestCase {
    func testFixtureAAdmissionThroughCurrentReader() async throws {
        try await admitFixtureThroughCurrentReader("a.pdf")
    }

    func testFixtureBAdmissionThroughCurrentReader() async throws {
        try await admitFixtureThroughCurrentReader("b.pdf")
    }

    func testFixtureAlignmentAdmissionThroughCurrentReader() async throws {
        try await admitFixtureThroughCurrentReader("alignment.pdf")
    }

    func testFixtureChangedAdmissionThroughCurrentReader() async throws {
        try await admitFixtureThroughCurrentReader("changed.pdf")
    }

    func testFixtureIdenticalAdmissionThroughCurrentReader() async throws {
        try await admitFixtureThroughCurrentReader("identical.pdf")
    }

    private func admitFixtureThroughCurrentReader(_ name: String) async throws {
        let files = try await fixture()
        // Separate from Organize/Compare: a refusal here is fixture/reader RED,
        // never page-transform or comparison behavioral evidence. Keep bytes.
        // One ordinary Open per selector. Parent invokes each selector in a
        // separate bounded native tool call; tile/text is not paint evidence.
        let app = try launch(); defer { app.terminate() }
        try await open(files.url(name), app)
        try await readable(name, app)
        try await selectPage(2, label: T046PageFixtures.recipes[name]![1].label, app)
        try await files.checkOriginals()
    }

    func testOrganizeEntryGateAfterRequestedNonFirstPageTileAndTextAreReady() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterOrganize(files, app)
        // Entry diagnostic only. No normal/stale/cancel/mapping claim.
    }

    func testCompareEntryGateAfterTwoExplicitNativeOpens() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterCompare(files, right: "alignment.pdf", app)
        // Entry diagnostic only. No result, read-only or alignment claim.
    }

    func testReorderThenDuplicateInsertionPreservesLiteralOrderUndoRedoAndNewCopy() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterOrganize(files, app)
        try await choice("Page Operation", "Reorder", app)
        try await field(app.textFields["Page Order"], "3,1,4,2")
        try await click(app.buttons["Preview Page Operation"])
        try await value(app.staticTexts["pages.orderPreview"], "A3,A1,A4,A2")
        try await click(app.buttons["Apply Page Operation"])
        try await value(app.staticTexts["pages.status"], "Page operation committed")
        try await save(files.url("reordered.pdf"), app)
        try await checkCopy(files.url("reordered.pdf"), [T046PageFixtures.a3, T046PageFixtures.a1, T046PageFixtures.a4, T046PageFixtures.a2])
        try await choice("Page Operation", "Insert Copies", app)
        // On CURRENT reordered pages: occurrences 3,4,3 mean A4,A2,A4.
        // Explicit ordered occurrence list, never a set or implicit ascending sort.
        try await field(app.textFields["Page Range"], "3,4,3")
        try await field(app.textFields["Insert Before Page"], "2")
        try await click(app.buttons["Preview Page Operation"])
        try await value(app.staticTexts["pages.orderPreview"], "A3,A4,A2,A4,A1,A4,A2")
        try await click(app.buttons["Apply Page Operation"])
        try await value(app.staticTexts["reader.pageCount"], "7")
        app.typeKey("z", modifierFlags: .command)
        try await value(app.staticTexts["reader.pageCount"], "4")
        app.typeKey("z", modifierFlags: [.command, .shift])
        try await value(app.staticTexts["reader.pageCount"], "7")
        try await collision(files.url("collision.pdf"), app)
        try await save(files.url("inserted.pdf"), app)
        let expected = [T046PageFixtures.a3, T046PageFixtures.a4, T046PageFixtures.a2,
                        T046PageFixtures.a4, T046PageFixtures.a1, T046PageFixtures.a4, T046PageFixtures.a2]
        try await checkCopy(files.url("inserted.pdf"), expected)
        app.typeKey("w", modifierFlags: .command)
        try await open(files.url("inserted.pdf"), app)
        try await value(app.staticTexts["reader.pageCount"], "7")
        try await value(app.staticTexts["reader.status"], "Page displayed")
        try await checkCopy(files.url("inserted.pdf"), expected)
        try await files.checkOriginals()
        // UUID freshness/lineage is a DOMAIN contract; identical visible page
        // copies alone cannot prove fresh destination PageIDs or revision maps.
    }

    func testInvalidOneBasedRangesAndAmbiguousReorderDoNotCommit() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterOrganize(files, app)
        try await choice("Page Operation", "Delete", app)
        for (index, text) in ["", "0", "-1", "3-2", "5", "1,,2", "2-", "1-2-3", "all"].enumerated() {
            // Alternate literal positives so even the valid control cannot
            // reuse the previous preview. No Apply click, commit or save.
            try await validPreview(field: "Page Range", input: index.isMultiple(of: 2) ? "2" : "3",
                                   order: index.isMultiple(of: 2) ? "A1,A3,A4" : "A1,A2,A4", app)
            try await field(app.textFields["Page Range"], text)
            try await value(app.textFields["Page Range"], text)
            try await click(app.buttons["Preview Page Operation"])
            try await value(app.staticTexts["pages.error"], "Choose a nonempty valid page range.")
            try await applyEnabled(false, app)
            try await previewDidNotCommit(app)
        }
        try await choice("Page Operation", "Reorder", app)
        for (index, order) in ["1,2,2,4", "1,2,3", "1,2,3,5"].enumerated() {
            try await validPreview(field: "Page Order", input: index.isMultiple(of: 2) ? "3,1,4,2" : "4,2,1,3",
                                   order: index.isMultiple(of: 2) ? "A3,A1,A4,A2" : "A4,A2,A1,A3", app)
            try await field(app.textFields["Page Order"], order)
            try await value(app.textFields["Page Order"], order)
            try await click(app.buttons["Preview Page Operation"])
            try await value(app.staticTexts["pages.error"], "Reorder must contain each current page exactly once.")
            try await applyEnabled(false, app)
            try await previewDidNotCommit(app)
        }
        try await files.checkOriginals()
        // Repeated INSERT occurrences above are intentional; duplicate identity
        // in a complete REORDER is ambiguous and must refuse.
    }

    func testExplicitFileAndOccurrenceOrderInMergeAndReplacement() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterOrganize(files, app)
        try await choice("Page Operation", "Merge", app)
        try await click(app.buttons["Add PDF…"]); try await chooseInput(files.url("b.pdf"), app)
        try await field(app.textFields["Input File Order"], "b.pdf,a.pdf")
        try await field(app.textFields["Pages from b.pdf"], "2,1")
        try await field(app.textFields["Pages from a.pdf"], "4,2,4")
        try await click(app.buttons["Preview Page Operation"])
        try await value(app.staticTexts["pages.orderPreview"], "B2,B1,A4,A2,A4")
        try await click(app.buttons["Apply Page Operation"])
        try await value(app.staticTexts["reader.pageCount"], "5")
        try await save(files.url("merged.pdf"), app)
        try await checkCopy(files.url("merged.pdf"), [T046PageFixtures.b2, T046PageFixtures.b1,
                           T046PageFixtures.a4, T046PageFixtures.a2, T046PageFixtures.a4])
        // Replacement is independent: start from the original, not merged output.
        app.typeKey("w", modifierFlags: .command)
        try await enterOrganize(files, app)
        try await choice("Page Operation", "Replace", app)
        try await field(app.textFields["Page Range"], "2,4")
        try await click(app.buttons["Choose Replacement PDF…"]); try await chooseInput(files.url("b.pdf"), app)
        try await field(app.textFields["Replacement Pages"], "2,2")
        try await click(app.buttons["Preview Page Operation"])
        try await click(app.buttons["Apply Page Operation"])
        try await value(app.staticTexts["pages.status"], "Page operation committed")
        try await save(files.url("replaced.pdf"), app)
        try await checkCopy(files.url("replaced.pdf"), [T046PageFixtures.a1, T046PageFixtures.b2,
                           T046PageFixtures.a3, T046PageFixtures.b2])
        try await files.checkOriginals()
    }

    func testSelectedGeometryChangesAndDeleteKeepRemainingPageOrder() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterOrganize(files, app)
        for (operation, fields) in [
            ("Rotate", [("Page Range", "2"), ("Degrees", "90")]),
            ("Crop", [("Page Range", "2"), ("X", "20"), ("Y", "30"), ("Width", "260"), ("Height", "330")]),
            ("Page Size", [("Page Range", "2"), ("Page Width", "600"), ("Page Height", "780")])
        ] {
            try await choice("Page Operation", operation, app)
            for (name, text) in fields { try await field(app.textFields[name], text) }
            try await click(app.buttons["Preview Page Operation"])
            try await click(app.buttons["Apply Page Operation"])
            try await value(app.staticTexts["pages.status"], "Page operation committed")
        }
        try await save(files.url("geometry.pdf"), app)
        let changed = T046PageFixtures.Page(label: "T046 A2 BRAVO", width: 600, height: 780,
                                            crop: [20, 30, 280, 360], rotation: 180, canaryWidth: 22)
        try await checkCopy(files.url("geometry.pdf"), [T046PageFixtures.a1, changed, T046PageFixtures.a3, T046PageFixtures.a4])
        try await choice("Page Operation", "Delete", app)
        try await field(app.textFields["Page Range"], "2,4")
        try await click(app.buttons["Preview Page Operation"])
        try await click(app.buttons["Apply Page Operation"])
        try await value(app.staticTexts["reader.pageCount"], "2")
        try await save(files.url("remaining.pdf"), app)
        try await checkCopy(files.url("remaining.pdf"), [T046PageFixtures.a1, T046PageFixtures.a3])
        try await files.checkOriginals()
    }

    func testExtractAndSplitUseExplicitOutputOrderWithoutEditingOriginal() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterOrganize(files, app)
        try await choice("Page Operation", "Extract", app)
        try await field(app.textFields["Page Range"], "4,2,4")
        try await click(app.buttons["Extract Pages…"]); try await outputPanel(files.url("extracted.pdf"), app)
        try await value(app.staticTexts["pages.status"], "Pages exported")
        try await checkCopy(files.url("extracted.pdf"), [T046PageFixtures.a4, T046PageFixtures.a2, T046PageFixtures.a4])
        try await value(app.staticTexts["reader.dirty"], "Unchanged")
        try await choice("Page Operation", "Split", app)
        try await field(app.textFields["Split Groups"], "3,1;4,2")
        try await click(app.buttons["Preview Page Operation"])
        // Each output uses its own explicit new-copy selection. No directory
        // grant, auto-publication ledger or rollback of external files assumed.
        try await click(app.buttons["Save Split Part 1…"]); try await outputPanel(files.url("part-1.pdf"), app)
        try await value(app.staticTexts["pages.status"], "Split part 1 exported")
        try await click(app.buttons["Save Split Part 2…"]); try await outputPanel(files.url("part-2.pdf"), app)
        try await value(app.staticTexts["pages.status"], "Split part 2 exported")
        try await checkCopy(files.url("part-1.pdf"), [T046PageFixtures.a3, T046PageFixtures.a1])
        try await checkCopy(files.url("part-2.pdf"), [T046PageFixtures.a4, T046PageFixtures.a2])
        try await value(app.staticTexts["reader.dirty"], "Unchanged")
        try await files.checkOriginals()
    }

    func testCancelJointPrivateMovePreviewLeavesBothDocumentsAndSourcesUnchanged() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterOrganize(files, app)
        try await choice("Page Operation", "Move to Document", app)
        try await field(app.textFields["Page Range"], "2,4")
        try await click(app.buttons["Choose Destination PDF…"]); try await chooseInput(files.url("b.pdf"), app)
        try await field(app.textFields["Insert Before Page"], "2")
        try await click(app.buttons["Preview Page Operation"])
        try await value(app.staticTexts["pages.movePreview"], "a.pdf: A1,A3; b.pdf: B1,A2,A4,B2")
        try await click(app.buttons["Cancel Page Operation"])
        try await value(app.staticTexts["pages.status"], "Cancelled. No page revision was committed.")
        try await value(app.staticTexts["reader.pageCount"], "4")
        try await value(app.staticTexts["reader.dirty"], "Unchanged")
        try await click(app.buttons["b.pdf"])
        try await value(app.staticTexts["reader.pageCount"], "2")
        try await value(app.staticTexts["reader.dirty"], "Unchanged")
        try await files.checkOriginals()
        // Preview cancellation only. Mid-stage cancellation/stale either base/
        // all-or-nothing canonical commit need the real T047/T050 binding.
    }

    func testNativeDuplicateInsertionSaveAs() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterOrganize(files, app)
        try await choice("Page Operation", "Insert Copies", app)
        try await field(app.textFields["Page Range"], "4,2,4")
        try await field(app.textFields["Insert Before Page"], "2")
        try await click(app.buttons["Preview Page Operation"])
        try await value(app.staticTexts["pages.orderPreview"], "A1,A4,A2,A4,A2,A3,A4")
        try await click(app.buttons["Apply Page Operation"])
        try await value(app.staticTexts["reader.pageCount"], "7")
        try await save(files.url("inserted.pdf"), app)
        try await checkCopy(files.url("inserted.pdf"), [T046PageFixtures.a1, T046PageFixtures.a4,
            T046PageFixtures.a2, T046PageFixtures.a4, T046PageFixtures.a2, T046PageFixtures.a3, T046PageFixtures.a4])
        try await files.checkOriginals()
    }

    func testNativeNoncontiguousReplacementSaveAs() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterOrganize(files, app)
        try await choice("Page Operation", "Replace", app)
        try await field(app.textFields["Page Range"], "2,4")
        try await click(app.buttons["Choose Replacement PDF…"]); try await chooseInput(files.url("b.pdf"), app)
        try await field(app.textFields["Replacement Pages"], "2,2")
        try await click(app.buttons["Preview Page Operation"])
        try await click(app.buttons["Apply Page Operation"])
        try await value(app.staticTexts["pages.status"], "Page operation committed")
        try await save(files.url("replaced.pdf"), app)
        try await checkCopy(files.url("replaced.pdf"), [T046PageFixtures.a1, T046PageFixtures.b2,
                          T046PageFixtures.a3, T046PageFixtures.b2])
        try await files.checkOriginals()
    }

    func testNativeMoveCommitsBothWorkingDocuments() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterOrganize(files, app)
        try await choice("Page Operation", "Move to Document", app)
        try await field(app.textFields["Page Range"], "2,4")
        let second = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Select page 2,")).firstMatch
        let third = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Select page 3,")).firstMatch
        try await value(second, "Selected")
        try await value(third, "Not selected")
        try await click(app.buttons["Choose Destination PDF…"]); try await chooseInput(files.url("b.pdf"), app)
        try await field(app.textFields["Insert Before Page"], "2")
        try await click(app.buttons["Preview Page Operation"])
        try await value(app.staticTexts["pages.movePreview"], "a.pdf: A1,A3; b.pdf: B1,A2,A4,B2")
        try await click(app.buttons["Apply Page Operation"])
        try await value(app.staticTexts["reader.pageCount"], "2")
        try await click(app.buttons["b.pdf"])
        try await value(app.staticTexts["reader.pageCount"], "4")
        try await selectPage(2, label: "T046 A2 BRAVO", app)
        try await files.checkOriginals()
    }

    func testReadOnlyComparisonRepresentsInsertDeleteAndHeuristicLimits() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        try await enterCompare(files, right: "alignment.pdf", app)
        try await click(app.buttons["Run Comparison"])
        try await value(app.staticTexts["compare.alignment"], "1 ↔ 1: unchanged\n— ↔ 2: inserted\n2 ↔ 3: unchanged\n3 ↔ —: deleted\n4 ↔ 4: unchanged")
        try await value(app.staticTexts["compare.sources"], "a.pdf ↔ alignment.pdf")
        try await value(app.staticTexts["compare.limitations"], "Heuristic page, text and rendering comparison; not semantic equivalence.")
        try await click(app.buttons["Close Comparison"])
        for (name, count) in [("a.pdf", "4"), ("alignment.pdf", "4")] {
            try await click(app.buttons[name]); try await value(app.staticTexts["reader.pageCount"], count)
            try await value(app.staticTexts["reader.dirty"], "Unchanged")
        }
        try await files.checkOriginals()
        // Byte checks are real once reached; they do not establish an absent
        // CompareResult's exact current revision/hash binding or empty history.
    }

    func testIdenticalAndChangedTextComparisonHaveIndependentLiteralAlignment() async throws {
        let files = try await fixture(), app = try launch(); defer { app.terminate() }
        for (right, alignment) in [
            ("identical.pdf", "1 ↔ 1: unchanged\n2 ↔ 2: unchanged\n3 ↔ 3: unchanged\n4 ↔ 4: unchanged"),
            ("changed.pdf", "1 ↔ 1: unchanged\n2 ↔ 2: changed\n3 ↔ 3: unchanged\n4 ↔ 4: unchanged")
        ] {
            try await enterCompare(files, right: right, app)
            try await click(app.buttons["Run Comparison"])
            try await value(app.staticTexts["compare.alignment"], alignment)
            try await click(app.buttons["Close Comparison"])
        }
        try await files.checkOriginals()
    }

    private enum Gate: Error { case unreachable(String), wrongValue, launch }
    private func fixture() async throws -> T046OwnedFiles {
        let files = try await T046OwnedFiles.make()
        addTeardownBlock { try await files.finish() }
        for (name, bytes) in files.originals.sorted(by: { $0.key < $1.key }) {
            let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
            attachment.name = "T046-input-" + name; attachment.lifetime = .keepAlways; add(attachment)
        }
        return files
    }
    private func launch() throws -> XCUIApplication {
        let app = XCUIApplication(); app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch(); app.activate()
        let ready = app.wait(for: .runningForeground, timeout: 5)
        XCTAssertTrue(ready, "U-LAUNCH: ordinary app foreground")
        guard ready else { app.terminate(); throw Gate.launch }
        return app
    }
    private func enterOrganize(_ files: T046OwnedFiles, _ app: XCUIApplication) async throws {
        try await open(files.url("a.pdf"), app); try await readable("a.pdf", app)
        try await selectPage(2, label: "T046 A2 BRAVO", app)
        try await click(app.buttons["Organize"], "U-ORGANIZE: proposed entry after requested page-2 tile/text readiness; paint unqualified")
    }
    private func enterCompare(_ files: T046OwnedFiles, right: String, _ app: XCUIApplication) async throws {
        try await open(files.url("a.pdf"), app); try await readable("a.pdf", app)
        try await open(files.url(right), app); try await readable(right, app)
        try await click(app.buttons["Compare"], "U-COMPARE: proposed entry after two selected opens")
        try await choice("Left Document", "a.pdf", app); try await choice("Right Document", right, app)
    }
    private func readable(_ name: String, _ app: XCUIApplication) async throws {
        let pages = T046PageFixtures.recipes[name]!
        try await value(app.staticTexts["reader.pageCount"], String(pages.count))
        try await value(app.staticTexts["reader.status"], "Page displayed")
        try await selectPage(1, label: pages[0].label, app)
    }
    private func selectPage(_ page: Int, label: String, _ app: XCUIApplication) async throws {
        try await field(app.textFields["Page"], String(page), commit: .return)
        let canvas = app.groups["PDF pages"]
        try require(canvas, "U-TILE-TEXT: current adopted-tile canvas value")
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let text = canvas.value as? String ?? ""
            // Frozen updateAccessibilityText joins entries with newlines:
            // "Page <one-based ordinal>. <visibleText>". These owned fixtures
            // have one text line per page. Pair ordinal AND exact canary in
            // ONE entry; text from another cached tile cannot satisfy it.
            let prefix = "Page \(page). "
            return text.components(separatedBy: .newlines).filter { entry in
                entry.hasPrefix(prefix) && String(entry.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines) == label
            }.count == 1
        }, object: canvas)
        let result = await XCTWaiter.fulfillment(of: [condition], timeout: 12)
        XCTAssertEqual(result, .completed, "U-TILE-TEXT: paired requested ordinal/canary adopted; not a draw receipt")
        guard result == .completed else { throw Gate.wrongValue }
        // adopt() publishes this value BEFORE draw()/didDraw(). Reader status
        // remains readable after the first page. Neither is a paint fence;
        // parent must obtain actual page-draw/visual evidence separately.
    }
    private func validPreview(field name: String, input: String, order: String, _ app: XCUIApplication) async throws {
        try await field(app.textFields[name], input)
        try await value(app.textFields[name], input)
        try await click(app.buttons["Preview Page Operation"])
        try await value(app.staticTexts["pages.orderPreview"], order)
        let error = app.staticTexts["pages.error"]
        let cleared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !error.exists || error.value as? String == ""
        }, object: app)
        let result = await XCTWaiter.fulfillment(of: [cleared], timeout: 3)
        XCTAssertEqual(result, .completed, "Valid preview must clear the preceding refusal")
        guard result == .completed else { throw Gate.wrongValue }
        try await applyEnabled(true, app)
        try await previewDidNotCommit(app)
    }
    private func applyEnabled(_ enabled: Bool, _ app: XCUIApplication) async throws {
        let apply = app.buttons["Apply Page Operation"]
        try require(apply, "Proposed Apply state after fresh preview evaluation")
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            apply.exists && apply.isEnabled == enabled
        }, object: apply)
        let result = await XCTWaiter.fulfillment(of: [condition], timeout: 3)
        XCTAssertEqual(result, .completed, "Apply enabled must be \(enabled) after this submitted input")
        guard result == .completed else { throw Gate.wrongValue }
    }
    private func previewDidNotCommit(_ app: XCUIApplication) async throws {
        try await value(app.staticTexts["reader.pageCount"], "4")
        try await value(app.staticTexts["reader.dirty"], "Unchanged")
        // This method starts from the imported revision and never applies or
        // saves. Count/dirty are the existing UI no-commit observations, not a
        // fabricated current-revision identifier or joint-transaction receipt.
    }
    private func require(_ element: XCUIElement, _ gate: String) throws {
        let found = element.exists || element.waitForExistence(timeout: 3)
        XCTAssertTrue(found, gate)
        guard found else { throw Gate.unreachable(gate) }
    }
    private func click(_ element: XCUIElement, _ gate: String = "Required proposed pages control") async throws {
        try require(element, gate)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: element)
        let result = await XCTWaiter.fulfillment(of: [ready], timeout: 3)
        XCTAssertEqual(result, .completed, gate)
        guard result == .completed else { throw Gate.unreachable(gate) }
        element.click()
    }
    private func value(_ element: XCUIElement, _ expected: String, timeout: TimeInterval = 12) async throws {
        try require(element, "Required value: " + expected)
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && element.value as? String == expected
        }, object: element)
        let result = await XCTWaiter.fulfillment(of: [condition], timeout: timeout)
        XCTAssertEqual(result, .completed, "Expected \(expected); actual \(String(describing: element.value))")
        guard result == .completed else { throw Gate.wrongValue }
    }
    private func field(_ element: XCUIElement, _ text: String, commit: XCUIKeyboardKey = .tab) async throws {
        try await click(element); element.typeKey("a", modifierFlags: .command)
        element.typeKey(.delete, modifierFlags: [])
        if !text.isEmpty { element.typeText(text) }
        element.typeKey(commit, modifierFlags: [])
    }
    private func choice(_ label: String, _ item: String, _ app: XCUIApplication) async throws {
        let picker = app.popUpButtons[label]
        try await click(picker)
        let nested = picker.menuItems[item].firstMatch
        // AppKit's Window menu also contains PDF titles; those are not options.
        let options = app.menuItems.matching(NSPredicate(format: "label == %@ AND identifier != %@", item, "makeKeyAndOrderFront:"))
        try await click(nested.exists ? nested : options.firstMatch, "Select \(item) from \(label)")
        try await value(picker, item)
    }
    private func panel(_ app: XCUIApplication) throws -> XCUIElement {
        if app.sheets.firstMatch.waitForExistence(timeout: 3) { return app.sheets.firstMatch }
        if app.dialogs.firstMatch.waitForExistence(timeout: 2) { return app.dialogs.firstMatch }
        try require(app.sheets.firstMatch, "U-PANEL: current native Open/Save panel")
        throw Gate.unreachable("U-PANEL")
    }
    private func goTo(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("g", modifierFlags: [.command, .shift])
        let goToSheets = app.descendants(matching: .sheet).matching(identifier: "GoToWindow")
        try require(goToSheets.firstMatch, "U-PATH: current native Go to Folder sheet")
        let path = app.descendants(matching: .textField).matching(identifier: "PathTextField").firstMatch
        // Cmd-Shift-G focuses this native field. Its completion popover can
        // report it unhittable on a second Open; send keys to the field itself.
        // The exact-value checks still fence Return and native Open.
        try require(path, "U-PATH: existing native Go to Folder field")
        path.typeKey("a", modifierFlags: .command); path.typeKey(.delete, modifierFlags: [])
        try await value(path, "", timeout: 5)
        // One standard native input action avoids one AX synchronization per
        // character. Exact value must still match before Return or Open.
        path.typeText(url.path)
        try await value(path, url.path, timeout: 10); path.typeKey(.return, modifierFlags: [])
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            goToSheets.count == 0
        }, object: app)
        let result = await XCTWaiter.fulfillment(of: [gone], timeout: 10)
        XCTAssertEqual(result, .completed, "Native exact path accepted")
        guard result == .completed else { throw Gate.wrongValue }
    }
    private func open(_ url: URL, _ app: XCUIApplication) async throws {
        app.typeKey("o", modifierFlags: .command); try await chooseInput(url, app)
    }
    private func chooseInput(_ url: URL, _ app: XCUIApplication) async throws {
        let sheet = try panel(app); try await goTo(url, app)
        let button = sheet.buttons["Open"]; try require(button, "U-OPEN: native confirmation")
        button.click() // Existing harness observes native OK can report non-hittable.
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
        XCTAssertFalse(app.buttons["Replace"].exists)
        try require(sheet.buttons["Cancel"], "Native Save As Cancel")
        let name = app.textFields["saveAsNameTextField"]
        let suggestions = app.windows["tag suggestions"]
        if suggestions.exists {
            name.typeKey(.escape, modifierFlags: [])
            let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                !suggestions.exists && name.exists
            }, object: nil)
            let result = await XCTWaiter.fulfillment(of: [hidden], timeout: 5)
            XCTAssertEqual(result, .completed, "Dismissed tag suggestions without closing Save As")
            guard result == .completed else { throw Gate.wrongValue }
            try await value(name, url.lastPathComponent)
        }
        name.typeKey(.escape, modifierFlags: [])
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !name.exists }, object: nil)
        let result = await XCTWaiter.fulfillment(of: [closed], timeout: 5)
        XCTAssertEqual(result, .completed, "Native Save As panel dismissed without replacement")
        guard result == .completed else { throw Gate.wrongValue }
    }
    private func checkCopy(_ url: URL, _ pages: [T046PageFixtures.Page]) async throws {
        let bytes = try Data(contentsOf: url)
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = "T046-actual-output-" + url.lastPathComponent; attachment.lifetime = .keepAlways; add(attachment)
        try await T046PageReadback.check(bytes, pages)
    }
}

/// Independent saved-file SDK inspection with literal input recipes. No page
/// producer output, manifest or comparison algorithm determines expectations.
private nonisolated enum T046PageReadback {
    enum Failure: Error { case pageCount, page(Int), geometry(Int), content(Int) }
    @concurrent static func check(_ bytes: Data, _ expected: [T046PageFixtures.Page]) async throws {
        guard let doc = PDFDocument(data: bytes), !doc.isLocked, doc.pageCount == expected.count,
              let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              cg.numberOfPages == expected.count else { throw Failure.pageCount }
        for (index, recipe) in expected.enumerated() {
            guard let page = doc.page(at: index), let cgPage = cg.page(at: index + 1) else { throw Failure.page(index) }
            guard page.string?.trimmingCharacters(in: .whitespacesAndNewlines) == recipe.label else { throw Failure.content(index) }
            let media = CGRect(x: 0, y: 0, width: Double(recipe.width), height: Double(recipe.height))
            let crop = CGRect(x: Double(recipe.crop[0]), y: Double(recipe.crop[1]),
                              width: Double(recipe.crop[2] - recipe.crop[0]), height: Double(recipe.crop[3] - recipe.crop[1]))
            guard page.rotation == recipe.rotation, page.bounds(for: .mediaBox) == media,
                  page.bounds(for: .cropBox) == crop, Int(cgPage.rotationAngle) == recipe.rotation,
                  cgPage.getBoxRect(.mediaBox) == media, cgPage.getBoxRect(.cropBox) == crop else { throw Failure.geometry(index) }
        }
        // Text/boxes/rotation only. Pixel/resource/outline/form/annotation mapping
        // conservation and exact result provenance remain real T048/T052 gates.
    }
}
