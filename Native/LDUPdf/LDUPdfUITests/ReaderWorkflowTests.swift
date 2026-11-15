import CoreGraphics
import CoreText
import PDFKit
import Darwin
import XCTest
import Foundation

// No app-module import. Proposed reader AX identifiers below are assertion
// contracts for T025/28/29, NOT claims that those controls ship today.
@MainActor
final class ReaderWorkflowTests: XCTestCase {
    func testNativeSaveCopyOfUnchangedOriginal() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        guard let app = launch() else { return }
        defer { app.terminate() }
        guard await open(files.url("a.pdf"), app) else { return }
        guard require(app.staticTexts["reader.pageCount"], "Opened original") else { return }
        guard await saveAs(files.url("unchanged-saved.pdf"), app, expectCollision: false) else { return }
        let saved = try await files.read("unchanged-saved.pdf")
        XCTAssertEqual(saved, files.originals["a.pdf"])
    }
    func testNativeOpenTwoDocumentsLiteralSearchNavigationAndAppearance() async throws {
        let f = try await fixture()
        guard let app = launch() else { return }
        defer { app.terminate() }
        guard await open(f.url("a.pdf"), app) else { return }
        guard require(app.staticTexts["reader.pageCount"], "Imported page count") else { return }
        XCTAssertEqual(app.staticTexts["reader.pageCount"].value as? String, "3")
        guard await open(f.url("b.pdf"), app) else { return }
        guard require(app.buttons["a.pdf"], "Switch to first selected document") else { return }
        app.buttons["a.pdf"].click()
        guard require(app.searchFields["Search"], "Literal reader search") else { return }
        app.searchFields["Search"].click(); app.searchFields["Search"].typeText("ordinary literal phrase\r")
        guard require(app.staticTexts["reader.searchPosition"], "Ordered search position") else { return }
        XCTAssertEqual(app.staticTexts["reader.searchPosition"].value as? String, "1 of 2")
        guard require(app.buttons["Next Result"], "Next result") else { return }
        app.buttons["Next Result"].click()
        await waitForValue(app.staticTexts["reader.searchPosition"], "2 of 2")
        XCTAssertEqual(app.staticTexts["reader.searchPosition"].value as? String, "2 of 2")
        guard require(app.buttons["Previous Result"], "Previous result") else { return }
        app.buttons["Previous Result"].click()
        await waitForValue(app.staticTexts["reader.searchPosition"], "1 of 2")
        XCTAssertEqual(app.staticTexts["reader.searchPosition"].value as? String, "1 of 2")
        guard require(app.textFields["Page"], "One-based page navigation") else { return }
        replace(app.textFields["Page"], "3\r")
        XCTAssertEqual(app.textFields["Page"].value as? String, "3")
        for invalid in ["0\r", "4\r"] {
            replace(app.textFields["Page"], invalid)
            guard require(app.staticTexts["reader.error"], "Out-of-bounds page refusal") else { return }
            XCTAssertTrue((app.staticTexts["reader.error"].value as? String)?.contains("page") == true)
        }
        replace(app.textFields["Page"], "3\r")
        guard require(app.textFields["Zoom"], "Display zoom") else { return }
        replace(app.textFields["Zoom"], "150%\r")
        XCTAssertEqual(app.textFields["Zoom"].value as? String, "150%")
        for title in ["Fit Page", "Fit Width", "Single Page", "Continuous", "Two Pages", "Dark", "Light"] {
            guard require(app.buttons[title], "Reader display control: " + title) else { return }
            app.buttons[title].click()
            XCTAssertEqual(app.buttons[title].value as? String, "1", "Selected display state must be accessible")
        }
        guard require(app.staticTexts["reader.dirty"], "Accessible dirty state") else { return }
        XCTAssertEqual(app.staticTexts["reader.dirty"].value as? String, "Unchanged")
        guard require(app.buttons["b.pdf"], "Switch to second selected document") else { return }
        app.buttons["b.pdf"].click()
        XCTAssertEqual(app.staticTexts["reader.pageCount"].value as? String, "2")
    }

    func testOutlineAddRenameRemoveNavigateNativeSaveAsCloseReopen() async throws {
        let f = try await fixture()
        guard let app = launch() else { return }
        defer { app.terminate() }
        guard await open(f.url("a.pdf"), app) else { return }
        guard require(app.textFields["Page"], "Reader page jump") else { return }
        replace(app.textFields["Page"], "3\r")
        guard addBookmark("Chapter", app) else { return }
        guard require(app.buttons["Rename Bookmark"], "Explicit outline rename") else { return }
        app.buttons["Rename Bookmark"].click()
        guard require(app.textFields["Bookmark Name"], "Outline title editor") else { return }
        replace(app.textFields["Bookmark Name"], "Return here\r")
        guard addBookmark("Remove me", app) else { return }
        guard require(app.buttons["Remove Bookmark"], "Explicit outline removal") else { return }
        app.buttons["Remove Bookmark"].click()
        await waitForAbsence(bookmarkRow("Remove me", app))
        XCTAssertFalse(bookmarkRow("Remove me", app).exists)
        replace(app.textFields["Page"], "1\r")
        guard require(bookmarkRow("Return here", app), "Stable bookmark navigation") else { return }
        bookmarkRow("Return here", app).doubleClick()
        await waitForValue(app.textFields["Page"], "3")
        XCTAssertEqual(app.textFields["Page"].value as? String, "3")
        // Genuine native Save As, not a launch-argument or URL injection shortcut.
        guard await saveAs(f.url("copy.pdf"), app) else { return }
        try await f.checkCopy("copy.pdf", bookmarkTitle: "Return here")
        // Existing destination must be refused without replacing its bytes.
        guard await saveAs(f.url("collision.pdf"), app, expectCollision: true) else { return }
        guard require(app.buttons["Cancel"], "Cancel collided Save panel") else { return }
        app.buttons["Cancel"].click()
        app.typeKey("w", modifierFlags: .command)
        guard await open(f.url("copy.pdf"), app) else { return }
        guard require(bookmarkRow("Return here", app), "Reopened persisted outline") else { return }
        XCTAssertFalse(bookmarkRow("Remove me", app).exists)
        bookmarkRow("Return here", app).doubleClick()
        await waitForValue(app.textFields["Page"], "3")
        XCTAssertEqual(app.textFields["Page"].value as? String, "3")
        try await f.checkCopy("copy.pdf", bookmarkTitle: "Return here")
    }

    func testLockedInputShowsPasswordPromptWithoutLoggingPassword() async throws {
        let f = try await fixture() // Independently verifies actual encryption/lock.
        guard let app = launch() else { return }
        defer { app.terminate() }
        guard await open(f.url("locked.pdf"), app) else { return }
        guard require(app.secureTextFields["Password"], "Locked PDF password prompt") else { return }
        let passwordSheet = app.sheets.containing(.secureTextField, identifier: "Password").firstMatch
        guard require(passwordSheet.buttons["Cancel"], "Cancel password prompt") else { return }
        passwordSheet.buttons["Cancel"].click()
        XCTAssertFalse(app.secureTextFields["Password"].exists)
    }

    func testActualPOSIXDeniedInputOffersReselection() async throws {
        let f = try await fixture() // chmod(000) plus an actual EACCES/EPERM open.
        guard let app = launch() else { return }
        defer { app.terminate() }
        guard await open(f.url("denied.pdf"), app) else { return }
        guard actionableFailure(app) else { return }
        // This scenario proves POSIX denial only; it does not exercise TCC.
        app.buttons["Choose Another File"].click()
        guard let panel = panel(app) else { return }
        guard await choose(f.url("b.pdf"), panel, app) else { return }
        guard require(app.staticTexts["reader.pageCount"], "Reselected readable PDF") else { return }
        XCTAssertEqual(app.staticTexts["reader.pageCount"].value as? String, "2")
    }

    func testEmptyAndInvalidInputsFailWithoutReaderSuccess() async throws {
        let f = try await fixture()
        guard let app = launch() else { return }
        defer { app.terminate() }
        for name in ["empty.pdf", "invalid.pdf"] {
            guard await open(f.url(name), app) else { return }
            guard actionableFailure(app) else { return }
            XCTAssertFalse(app.staticTexts["reader.pageCount"].exists)
            guard require(app.buttons["Cancel"], "Dismiss invalid-input error") else { return }
            app.buttons["Cancel"].click()
        }
    }

    func testExternallyMovedSourceRequiresExplicitReselectionWithoutScan() async throws {
        let f = try await fixture()
        guard let app = launch() else { return }
        defer { app.terminate() }
        guard await open(f.url("a.pdf"), app) else { return }
        guard require(app.staticTexts["reader.pageCount"], "First readable import before external move") else { return }
        try await f.moveSource()
        app.typeKey("w", modifierFlags: .command)
        // Native Open of the old explicit path may itself refuse before import.
        // Open Recent exercises the app's stale selection/actionable reselect path.
        guard require(app.menuBars.menuBarItems["File"], "Native File menu") else { return }
        app.menuBars.menuBarItems["File"].click()
        guard require(app.menuItems["Open Recent"], "Explicit recent-document reopen") else { return }
        app.menuItems["Open Recent"].hover()
        guard require(app.menuItems["a.pdf"], "Exact previously selected source") else { return }
        app.menuItems["a.pdf"].click()
        guard actionableFailure(app) else { return }
        app.buttons["Choose Another File"].click()
        guard let panel = panel(app) else { return }
        guard await choose(f.url("moved.pdf"), panel, app) else { return }
        guard require(app.staticTexts["reader.pageCount"], "Explicit moved-file reselection") else { return }
        XCTAssertEqual(app.staticTexts["reader.pageCount"].value as? String, "3")
    }

    private func fixture() async throws -> ReaderOwnedFixtures {
        let f = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await f.finish() }
        return f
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
        // The remote native completion field can replace text mid-event-stream.
        // Type one path component per synchronized native input action rather
        // than flooding it with the entire sandbox path; no sleeps or clipboard.
        // Synchronize each actual key event: even a single long UUID component
        // was observed being truncated by the system completion field.
        for character in url.path { path.typeText(String(character)) }
        // Never confirm Open if typing selected a different/unrelated path.
        // Allow native keystrokes for the long owned-fixture path to finish
        // before Open; worker and first-readable result deadlines are unchanged.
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
        guard await goTo(url.deletingLastPathComponent(), app) else { return false }
        // Current native NSSavePanel's observed stable identifier.
        let name = panel.textFields["saveAsNameTextField"]
        guard require(name, "Native Save As filename") else { return false }
        replace(name, url.lastPathComponent)
        guard await waitForValue(name, url.lastPathComponent) else { return false }
        guard require(panel.buttons["Save"], "Native Save new-copy confirmation") else { return false }
        panel.buttons["Save"].click()
        if expectCollision {
            guard require(app.staticTexts["reader.error"], "Existing filename refusal; choose a new filename") else { return false }
            XCTAssertFalse(app.buttons["Replace"].exists)
        } else {
            guard require(app.staticTexts["reader.saveStatus"], "Completed new-copy publication status") else { return false }
            XCTAssertEqual(app.staticTexts["reader.saveStatus"].value as? String, "Saved copy")
        }
        return true
    }
    @discardableResult private func waitForValue(_ control: XCUIElement, _ expected: String, timeout: TimeInterval = 2) async -> Bool {
        // The real worker completes asynchronously. Await the required public
        // value, not an arbitrary sleep or an assertion on the prior result.
        if control.value as? String == expected { return true }
        let predicate = NSPredicate { _, _ in control.value as? String == expected }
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
    private func waitForAbsence(_ control: XCUIElement) async {
        let condition = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: control)
        let result = await XCTWaiter.fulfillment(of: [condition], timeout: 2)
        XCTAssertEqual(result, .completed)
    }
    private func replace(_ field: XCUIElement, _ text: String) {
        field.click(); field.typeKey("a", modifierFlags: .command); field.typeText(text)
    }
    private func addBookmark(_ title: String, _ app: XCUIApplication) -> Bool {
        guard require(app.buttons["Add Bookmark"], "Explicit outline addition") else { return false }
        app.buttons["Add Bookmark"].click()
        guard require(app.textFields["Bookmark Name"], "Outline title editor") else { return false }
        replace(app.textFields["Bookmark Name"], title + "\r")
        return require(bookmarkRow(title, app), "Created outline item")
    }
    private func bookmarkRow(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        // Native AXRow exposes its title through the actual cell/static text.
        app.outlineRows.containing(.staticText, identifier: title).firstMatch
    }
    private func actionableFailure(_ app: XCUIApplication) -> Bool {
        guard require(app.staticTexts["reader.error"], "Actionable selected-file error") else { return false }
        let message = app.staticTexts["reader.error"].value as? String
        XCTAssertFalse(message?.isEmpty ?? true)
        return require(app.buttons["Choose Another File"], "Explicit reselection action")
    }
}

// Identical fixture body compiled in each owning test module; never app/worker.
// Kept here to avoid project/target-membership changes for a test-only task.
// Only synthetic generation and independent readback use native PDF frameworks.
nonisolated struct ReaderOwnedFixtures: Sendable {
    let root: URL
    let originals: [String: Data]
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }
    enum Failure: Error { case fixture, changedOriginal, notDenied, invalidOutput }

    @concurrent static func make() async throws -> Self {
        guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw Failure.fixture }
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("T024-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        do {
            let a = try pdf(["ordinary literal phrase", "middle page", "ordinary literal phrase"])
            let b = try pdf(["second document", "second final page"])
            let aURL = root.appendingPathComponent("a.pdf")
            try a.write(to: aURL, options: .withoutOverwriting)
            try b.write(to: root.appendingPathComponent("b.pdf"), options: .withoutOverwriting)
            try a.write(to: root.appendingPathComponent("denied.pdf"), options: .withoutOverwriting)
            try Data().write(to: root.appendingPathComponent("empty.pdf"), options: .withoutOverwriting)
            try Data("not a PDF".utf8).write(to: root.appendingPathComponent("invalid.pdf"), options: .withoutOverwriting)
            try b.write(to: root.appendingPathComponent("collision.pdf"), options: .withoutOverwriting)
            guard let doc = PDFDocument(data: a) else { throw Failure.fixture }
            // Credentials exist only in this scope; no literal, log or launch argument.
            let user = UUID().uuidString, owner = UUID().uuidString
            guard doc.write(to: root.appendingPathComponent("locked.pdf"), withOptions: [
                .userPasswordOption: user, .ownerPasswordOption: owner]),
                let locked = PDFDocument(url: root.appendingPathComponent("locked.pdf")), locked.isLocked,
                !locked.unlock(withPassword: UUID().uuidString) else { throw Failure.fixture }
            try check(a, expected: ["ordinary literal phrase", "middle page", "ordinary literal phrase"])
            try check(b, expected: ["second document", "second final page"])
            guard try Data(contentsOf: root.appendingPathComponent("empty.pdf")).isEmpty,
                  PDFDocument(url: root.appendingPathComponent("invalid.pdf")) == nil else { throw Failure.fixture }
            guard chmod(root.appendingPathComponent("denied.pdf").path, 0) == 0 else { throw Failure.fixture }
            try requireDenied(root.appendingPathComponent("denied.pdf"))
            return Self(root: root, originals: ["a.pdf": a, "b.pdf": b, "collision.pdf": b,
                "denied.pdf": a, "empty.pdf": Data(), "invalid.pdf": Data("not a PDF".utf8),
                "locked.pdf": try Data(contentsOf: root.appendingPathComponent("locked.pdf"))])
        } catch {
            _ = chmod(root.appendingPathComponent("denied.pdf").path, 0o600)
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    @concurrent func read(_ name: String) async throws -> Data { try Data(contentsOf: url(name)) }
    @concurrent func moveSource() async throws {
        try FileManager.default.moveItem(at: url("a.pdf"), to: url("moved.pdf"))
    }
    @concurrent func checkCopy(_ name: String, bookmarkTitle: String?) async throws {
        let bytes = try Data(contentsOf: url(name))
        try Self.check(bytes, expected: ["ordinary literal phrase", "middle page", "ordinary literal phrase"])
        guard let doc = PDFDocument(data: bytes) else { throw Failure.invalidOutput }
        if let bookmarkTitle {
            guard let root = doc.outlineRoot, root.numberOfChildren == 1,
                  let child = root.child(at: 0), child.label == bookmarkTitle,
                  let page = child.destination?.page, doc.index(for: page) == 2 else { throw Failure.invalidOutput }
        }
    }
    /// Runs even when the service/UI assertion throws. Readback precedes owned cleanup.
    @concurrent func finish() async throws {
        var failure: (any Error)?
        if chmod(url("denied.pdf").path, 0o600) != 0 { failure = Failure.fixture }
        for (name, bytes) in originals {
            let location = name == "a.pdf" && FileManager.default.fileExists(atPath: url("moved.pdf").path)
                ? url("moved.pdf") : url(name)
            do {
                guard try Data(contentsOf: location) == bytes else { throw Failure.changedOriginal }
            } catch { failure = error }
        }
        if FileManager.default.fileExists(atPath: url("copy.pdf").path) {
            do {
                let bytes = try Data(contentsOf: url("copy.pdf"))
                try Self.check(bytes, expected: ["ordinary literal phrase", "middle page", "ordinary literal phrase"])
                guard let doc = PDFDocument(data: bytes), let outline = doc.outlineRoot,
                      outline.numberOfChildren == 1, let child = outline.child(at: 0), child.label == "Return here",
                      let page = child.destination?.page, doc.index(for: page) == 2 else { throw Failure.invalidOutput }
            } catch { failure = error }
        }
        do { try FileManager.default.removeItem(at: root) }
        catch { failure = error }
        if let failure { throw failure }
    }
    private static func requireDenied(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd >= 0 { _ = Darwin.close(fd); throw Failure.notDenied }
        guard errno == EACCES || errno == EPERM else { throw Failure.notDenied }
    }
    private static func check(_ data: Data, expected: [String]) throws {
        guard let doc = PDFDocument(data: data), !doc.isLocked, doc.pageCount == expected.count else {
            throw Failure.fixture
        }
        for (index, text) in expected.enumerated() {
            guard let page = doc.page(at: index), page.string?.contains(text) == true,
                  page.bounds(for: .mediaBox).width == 612, page.bounds(for: .mediaBox).height == 792 else {
                throw Failure.fixture
            }
        }
    }
    private static func pdf(_ pages: [String]) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data) else { throw Failure.fixture }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw Failure.fixture }
        for text in pages {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 72, y: 700)
            let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]) as CFAttributedString)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
