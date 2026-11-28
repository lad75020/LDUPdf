import Foundation
import XCTest

/// Tests-first Q7 UI contracts. Button titles are proposed accessible names,
/// not claims that the security UI ships. Reader readiness precedes each gate.
@MainActor
final class SecurityWorkflowTests: XCTestCase {
    func testProtectOpensPasswordAndPermissionsReviewWithoutPublishing() async throws {
        try await withReadablePDF { app, files in
            try await verifyCancel(app, files, action: "Protect PDF…", review: "Protect PDF") { sheet in
                try require(sheet.secureTextFields.firstMatch, "Opening password entry")
                try require(sheet.descendants(matching: .any)["Printing permission"].firstMatch,
                            "Explicit printing permission")
            }
        }
    }

    func testRedactionReviewDisclosesRasterLossAndCancelPublishesNothing() async throws {
        try await withReadablePDF { app, files in
            let mark = app.buttons["Mark Redaction…"]
            try require(mark, "T075 reversible redaction marking entry")
            mark.click()
            let pages = app.groups["PDF pages"]
            try require(pages, "Readable page to mark")
            pages.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.3))
                .click(forDuration: 0.1, thenDragTo: pages.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.4)))
            try await verifyCancel(app, files, action: "Review Redactions…", review: "Review Redactions") { sheet in
                try require(sheet.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "image-only")).firstMatch,
                            "Whole-document raster loss disclosure")
            }
        }
    }

    func testSanitizationReviewShowsScopeAndCancelPublishesNothing() async throws {
        try await withReadablePDF { app, files in
            try await verifyCancel(app, files, action: "Sanitize PDF…", review: "Sanitize PDF") { sheet in
                try require(sheet.checkBoxes["Metadata"], "Explicit sanitization scope")
                try require(sheet.staticTexts.containing(NSPredicate(format: "label CONTAINS[c] %@", "original")).firstMatch,
                            "Original and backup retention disclosure")
            }
        }
    }

    private func withReadablePDF(_ body: (XCUIApplication, ReaderOwnedFixtures) async throws -> Void) async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        app.typeKey("o", modifierFlags: .command)
        let sheet = app.sheets.firstMatch
        let panel = sheet.waitForExistence(timeout: 3) ? sheet : app.dialogs.firstMatch
        try require(panel, "Native Open panel")
        app.typeKey("g", modifierFlags: [.command, .shift])
        let goTo = app.descendants(matching: .sheet).matching(identifier: "GoToWindow")
        try require(goTo.firstMatch, "Live Go to Folder sheet")
        let field = app.descendants(matching: .textField).matching(identifier: "PathTextField").firstMatch
        try require(field, "Native path field")
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])
        try await wait("Empty path field") { field.exists && (field.value as? String) == "" }
        let path = files.url("a.pdf").path
        field.typeText(path)
        try await wait("Exact owned path") { field.exists && (field.value as? String) == path }
        field.typeKey(.return, modifierFlags: [])
        try await wait("Go to Folder dismissal") { goTo.count == 0 }
        let open = panel.buttons["Open"]
        try require(open, "Native Open confirmation")
        open.click()
        let status = app.staticTexts["reader.status"]
        try await wait("Reader displays the owned fixture") {
            status.exists && (status.value as? String) == "Page displayed"
        }
        XCTAssertEqual(app.staticTexts["reader.pageCount"].value as? String, "3")
        try await body(app, files)
    }

    private func verifyCancel(_ app: XCUIApplication, _ files: ReaderOwnedFixtures, action: String, review: String,
                              inspect: (XCUIElement) throws -> Void) async throws {
        let inventory = try Set(FileManager.default.contentsOfDirectory(atPath: files.root.path))
        let button = app.buttons[action]
        try require(button, "T075 public entry: " + action)
        button.click()
        let sheet = app.sheets.containing(.staticText, identifier: review).firstMatch
        try require(sheet, "Explicit security review: " + review)
        try inspect(sheet)
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: files.root.path)), inventory)
        let cancel = sheet.buttons["Cancel"]
        try require(cancel, "Non-consenting cancel action")
        cancel.click()
        try await wait("Security review dismissal") { !sheet.exists }
        XCTAssertFalse(app.sheets.buttons["Save"].firstMatch.exists, "Cancel must not offer publication")
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: files.root.path)), inventory)
    }

    private func require(_ element: XCUIElement, _ message: String) throws {
        _ = try XCTUnwrap(element.waitForExistence(timeout: 4) ? element : nil, message)
    }

    private func wait(_ message: String, predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !predicate() {
            _ = try XCTUnwrap(ContinuousClock.now < deadline ? true : nil, message)
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
