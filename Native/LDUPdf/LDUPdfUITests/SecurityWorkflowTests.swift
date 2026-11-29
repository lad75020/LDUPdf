import CoreGraphics
import Foundation
import PDFKit
import XCTest

/// T075 entry and cancel contracts plus bounded T080 Save As controls.
@MainActor
final class SecurityWorkflowTests: XCTestCase {
    func testProtectOpensPasswordAndPermissionsReviewWithoutPublishing() async throws {
        try await withReadablePDF { app, files in
            try await verifyCancel(app, files, action: "Protect PDF…", review: "Protect PDF") { sheet in
                try require(sheet.secureTextFields["security.openingPassword"], "Opening password entry")
                try require(sheet.secureTextFields["security.ownerPassword"], "Owner password entry")
                XCTAssertFalse(sheet.buttons["Choose Save Location…"].isEnabled)
                try require(sheet.descendants(matching: .any)["Printing permission"].firstMatch,
                            "Explicit printing permission")
            }
        }
    }

    func testProtectCancelsDestinationAndClearsPasswords() async throws {
        try await withReadablePDF { app, files in
            let inventory = try Set(FileManager.default.contentsOfDirectory(atPath: files.root.path))
            let review = try await openReview(app, action: "Protect PDF…", title: "Protect PDF")
            let opening = review.secureTextFields["security.openingPassword"]
            let owner = review.secureTextFields["security.ownerPassword"]
            let next = review.buttons["Choose Save Location…"]
            let canary = "T080-" + String(UUID().uuidString.prefix(12))
            opening.click()
            opening.typeText(canary)
            owner.click()
            owner.typeText(canary)
            XCTAssertFalse(next.isEnabled, "Equal passwords are outside the supported profile")
            owner.typeKey("a", modifierFlags: .command)
            owner.typeText(canary + "-owner")
            try assertReturnDoesNotChooseDestination(app, review: review, next: next)
            next.click()
            let panel = try await nativePanel(app, confirmation: "Save")
            let cancel = panel.buttons["Cancel"]
            try require(cancel, "Cancel native Save As")
            cancel.click()
            try await waitForStatus(app, "Save cancelled.")
            XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: files.root.path)), inventory)
            let fresh = try await openReview(app, action: "Protect PDF…", title: "Protect PDF")
            XCTAssertFalse(fresh.buttons["Choose Save Location…"].isEnabled)
            XCTAssertEqual(fresh.secureTextFields["security.openingPassword"].value as? String ?? "", "")
            XCTAssertEqual(fresh.secureTextFields["security.ownerPassword"].value as? String ?? "", "")
            fresh.buttons["Cancel"].click()
        }
    }

    func testProtectSavesNewCopyWithPasswordsAndPrintingPermission() async throws {
        try await withReadablePDF(fixture: .metadata) { app, files in
            let original = try await files.read("security-source.pdf")
            let review = try await openReview(app, action: "Protect PDF…", title: "Protect PDF")
            let opening = "T080-open-" + String(UUID().uuidString.prefix(8))
            let owner = "T080-owner-" + String(UUID().uuidString.prefix(8))
            for (id, value) in [("security.openingPassword", opening), ("security.ownerPassword", owner)] {
                let field = review.secureTextFields[id]
                field.click()
                field.typeText(value)
            }
            review.checkBoxes["Printing permission"].click()
            review.buttons["Choose Save Location…"].click()
            let name = "protected-output.pdf"
            try await saveCopy(app, to: files.url(name))
            try await waitForStatus(app, "Verified protected copy saved.")
            let bytes = try await files.read(name)
            let userDocument = try XCTUnwrap(PDFDocument(data: bytes))
            XCTAssertTrue(userDocument.isLocked)
            XCTAssertFalse(userDocument.unlock(withPassword: "not-the-opening-password"))
            XCTAssertTrue(userDocument.unlock(withPassword: opening))
            XCTAssertEqual(userDocument.permissionsStatus, .user)
            XCTAssertTrue(userDocument.allowsPrinting)
            XCTAssertFalse(userDocument.allowsCopying)
            let ownerDocument = try XCTUnwrap(PDFDocument(data: bytes))
            XCTAssertTrue(ownerDocument.unlock(withPassword: owner))
            XCTAssertEqual(ownerDocument.permissionsStatus, .owner)
            XCTAssertEqual(ownerDocument.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "T080_PRIVATE_TITLE")
            XCTAssertEqual(ownerDocument.pageCount, 1)
            let after = try await files.read("security-source.pdf")
            XCTAssertEqual(after, original)
        }
    }

    func testSelectiveFlattenEntryOpensExistingFormsControls() async throws {
        try await withReadablePDF { app, files in
            let original = try await files.read("a.pdf")
            let entry = app.buttons["Selective Flatten…"]
            try require(entry, "Security entry into selective flatten")
            entry.click()
            try require(app.buttons["Flatten Selected…"], "Existing Forms action")
            XCTAssertFalse(app.buttons["Flatten Selected…"].isEnabled, "No implicit whole-document flatten")
            let after = try await files.read("a.pdf")
            XCTAssertEqual(after, original)
        }
    }

    func testRedactionReviewDisclosesRasterLossAndCancelPublishesNothing() async throws {
        try await withReadablePDF(fixture: .redaction) { app, files in
            try await markPage(app)
            try await verifyCancel(app, files, action: "Review Redactions…", review: "Review Redactions") { sheet in
                let disclosure = sheet.staticTexts["security.rasterDisclosure"]
                try require(disclosure, "Whole-document raster loss disclosure")
                XCTAssertTrue(text(of: disclosure).contains("image-only"))
            }
        }
    }

    func testSanitizationReviewShowsScopeAndCancelPublishesNothing() async throws {
        try await withReadablePDF { app, files in
            try await verifyCancel(app, files, action: "Sanitize PDF…", review: "Sanitize PDF") { sheet in
                try require(sheet.checkBoxes["Metadata"], "Explicit sanitization scope")
                let disclosure = sheet.staticTexts["security.retentionNotice"]
                try require(disclosure, "Original and backup retention disclosure")
                XCTAssertTrue(text(of: disclosure).contains("original and any existing backups"))
            }
        }
    }

    func testRemoveAndClearRedactionDraftsLeaveOriginalUntouched() async throws {
        try await withReadablePDF(fixture: .redaction) { app, files in
            let original = try await files.read("security-source.pdf")
            try await markPage(app)
            let count = app.staticTexts["security.markCount"]
            try require(count, "One reversible mark")
            let menu = app.menuButtons["Remove Mark…"].firstMatch
            let remove = menu.exists ? menu : app.buttons["Remove Mark…"]
            try require(remove, "Remove individual mark")
            remove.click()
            let item = app.menuItems["Mark 1 on page 1"].firstMatch
            let menuAction = item.exists ? item : app.buttons["Mark 1 on page 1"]
            try require(menuAction, "Page-bound mark")
            menuAction.click()
            try await wait("Removed mark disables review") { !count.exists && !app.buttons["Review Redactions…"].isEnabled }
            try await dragOnPage(app)
            try require(count, "Replacement mark")
            app.buttons["Clear Marks"].click()
            try await wait("Clear removes every mark") { !count.exists && !app.buttons["Review Redactions…"].isEnabled }
            let after = try await files.read("security-source.pdf")
            XCTAssertEqual(after, original)
            XCTAssertFalse(app.sheets.buttons["Save"].firstMatch.exists)
        }
    }

    func testChangingDocumentsInvalidatesRedactionDraft() async throws {
        try await withReadablePDF(fixture: .redaction) { app, files in
            try await markPage(app)
            try await openPDF(app, at: files.url("a.pdf"), pageCount: 3)
            try await wait("Switching sources invalidates the draft") {
                !app.staticTexts["security.markCount"].exists && !app.buttons["Review Redactions…"].isEnabled
            }
            let originalTab = app.buttons["security-source.pdf"]
            try require(originalTab, "Original document tab")
            originalTab.click()
            try await wait("Revisiting the first source requires a new draft") {
                app.buttons["Mark Redaction…"].isEnabled && !app.buttons["Review Redactions…"].isEnabled
            }
        }
    }

    func testRedactionExplicitConsentSavesImageOnlyCopy() async throws {
        try await withReadablePDF(fixture: .redaction) { app, files in
            let original = try await files.read("security-source.pdf")
            try await markPage(app)
            let review = try await openReview(app, action: "Review Redactions…", title: "Review Redactions")
            let next = review.buttons["Choose Save Location…"]
            XCTAssertFalse(next.isEnabled)
            let consent = review.checkBoxes["I accept these permanent whole-document losses in the new copy."]
            try require(consent, "Explicit whole-document redaction consent")
            consent.click()
            try assertReturnDoesNotChooseDestination(app, review: review, next: next)
            next.click()
            let name = "redacted-output.pdf"
            try await saveCopy(app, to: files.url(name))
            try await waitForStatus(app, "Verified redacted copy saved.")
            let output = try await files.read(name)
            let document = try XCTUnwrap(PDFDocument(data: output))
            XCTAssertEqual(document.pageCount, 2)
            for index in 0..<2 {
                let page = try XCTUnwrap(document.page(at: index))
                XCTAssertTrue(page.string?.isEmpty ?? true)
                XCTAssertTrue(page.annotations.isEmpty)
            }
            XCTAssertNil(document.documentAttributes?[PDFDocumentAttribute.titleAttribute])
            let after = try await files.read("security-source.pdf")
            XCTAssertEqual(after, original)
            try assertPaintWasMasked(source: original, output: output)
        }
    }

    func testSanitizationExplicitScopeSavesCopyWithMetadataRemoved() async throws {
        try await withReadablePDF(fixture: .metadata) { app, files in
            let original = try await files.read("security-source.pdf")
            let review = try await openReview(app, action: "Sanitize PDF…", title: "Sanitize PDF")
            let next = review.buttons["Choose Save Location…"]
            XCTAssertFalse(next.isEnabled)
            review.checkBoxes["Metadata"].click()
            XCTAssertFalse(next.isEnabled, "Selecting a class alone must not authorize removal")
            review.checkBoxes["I understand this removal is irreversible in the new copy."].click()
            try assertReturnDoesNotChooseDestination(app, review: review, next: next)
            next.click()
            let name = "sanitized-output.pdf"
            try await saveCopy(app, to: files.url(name))
            try await waitForStatus(app, "Verified copy saved with document-information metadata removed.")
            let bytes = try await files.read(name)
            let document = try XCTUnwrap(PDFDocument(data: bytes))
            XCTAssertEqual(document.pageCount, 1)
            XCTAssertTrue(document.page(at: 0)?.string?.contains("T080 visible text") == true)
            XCTAssertNil(try cgDocument(bytes).info)
            let before = try cgDocument(original)
            XCTAssertNotNil(before.info)
            let after = try await files.read("security-source.pdf")
            XCTAssertEqual(after, original)
        }
    }

    func testSanitizeUnsupportedMultiPageSourcePublishesNothing() async throws {
        try await withReadablePDF(fixture: .redaction) { app, files in
            let original = try await files.read("security-source.pdf")
            let inventory = try Set(FileManager.default.contentsOfDirectory(atPath: files.root.path))
            let review = try await openReview(app, action: "Sanitize PDF…", title: "Sanitize PDF")
            review.checkBoxes["Metadata"].click()
            review.checkBoxes["I understand this removal is irreversible in the new copy."].click()
            review.buttons["Choose Save Location…"].click()
            try await saveCopy(app, to: files.url("unsupported-output.pdf"))
            try await wait("Unsupported sanitization shows a local error") { app.staticTexts["security.error"].exists }
            XCTAssertFalse(app.staticTexts["security.status"].exists)
            XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: files.root.path)), inventory)
            let after = try await files.read("security-source.pdf")
            XCTAssertEqual(after, original)
        }
    }

    private func withReadablePDF(fixture: SecurityFixture? = nil,
                                 _ body: (XCUIApplication, ReaderOwnedFixtures) async throws -> Void) async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let source = files.url(fixture == nil ? "a.pdf" : "security-source.pdf")
        if let fixture { try fixture.pdf.write(to: source, options: .withoutOverwriting) }
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        try await openPDF(app, at: source, pageCount: fixture?.pageCount ?? 3)
        try await body(app, files)
    }

    private func openPDF(_ app: XCUIApplication, at source: URL, pageCount: Int) async throws {
        app.typeKey("o", modifierFlags: .command)
        let panel = try await nativePanel(app, confirmation: "Open")
        try await goTo(source, app: app)
        let open = panel.buttons["Open"]
        try require(open, "Native Open confirmation")
        open.click()
        let status = app.staticTexts["reader.status"]
        try await wait("Reader displays the owned fixture") {
            status.exists && (status.value as? String) == "Page displayed"
                && (app.staticTexts["reader.pageCount"].value as? String) == String(pageCount)
        }
    }

    private func verifyCancel(_ app: XCUIApplication, _ files: ReaderOwnedFixtures, action: String, review: String,
                              inspect: (XCUIElement) throws -> Void) async throws {
        let inventory = try Set(FileManager.default.contentsOfDirectory(atPath: files.root.path))
        let sheet = try await openReview(app, action: action, title: review)
        try inspect(sheet)
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: files.root.path)), inventory)
        let cancel = sheet.buttons["Cancel"]
        try require(cancel, "Non-consenting cancel action")
        cancel.click()
        try await wait("Security review dismissal") { !sheet.exists }
        XCTAssertFalse(app.sheets.buttons["Save"].firstMatch.exists, "Cancel must not offer publication")
        XCTAssertEqual(try Set(FileManager.default.contentsOfDirectory(atPath: files.root.path)), inventory)
    }

    private func markPage(_ app: XCUIApplication) async throws {
        let mark = app.buttons["Mark Redaction…"]
        try require(mark, "Reversible redaction marking entry")
        mark.click()
        try await dragOnPage(app)
        try await wait("A real draft enables review") { app.buttons["Review Redactions…"].isEnabled }
    }

    private func dragOnPage(_ app: XCUIApplication) async throws {
        let pages = app.groups["PDF pages"]
        try require(pages, "Readable page to mark")
        pages.coordinate(withNormalizedOffset: CGVector(dx: 0.38, dy: 0.18))
            .click(forDuration: 0.1, thenDragTo: pages.coordinate(withNormalizedOffset: CGVector(dx: 0.62, dy: 0.45)))
    }

    private func openReview(_ app: XCUIApplication, action: String, title: String) async throws -> XCUIElement {
        let button = app.buttons[action]
        try require(button, "Public entry " + action)
        button.click()
        let sheet = app.sheets.containing(.button, identifier: "Choose Save Location…").firstMatch
        let dialog = app.dialogs.containing(.button, identifier: "Choose Save Location…").firstMatch
        try await wait("Explicit security review " + title) { sheet.exists || dialog.exists }
        return sheet.exists ? sheet : dialog
    }

    private func assertReturnDoesNotChooseDestination(_ app: XCUIApplication, review: XCUIElement,
                                                      next: XCUIElement) throws {
        try require(next, "Explicit Save As action")
        XCTAssertTrue(next.isEnabled)
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(review.exists)
        XCTAssertFalse(app.sheets.buttons["Save"].firstMatch.exists)
    }

    private func nativePanel(_ app: XCUIApplication, confirmation: String) async throws -> XCUIElement {
        let sheet = app.sheets.containing(.button, identifier: confirmation).firstMatch
        let dialog = app.dialogs.containing(.button, identifier: confirmation).firstMatch
        try await wait("Native file panel with " + confirmation) { sheet.exists || dialog.exists }
        return sheet.exists ? sheet : dialog
    }

    private func goTo(_ url: URL, app: XCUIApplication) async throws {
        app.typeKey("g", modifierFlags: [.command, .shift])
        let goTo = app.descendants(matching: .sheet).matching(identifier: "GoToWindow")
        try require(goTo.firstMatch, "Live Go to Folder sheet")
        let field = app.descendants(matching: .textField).matching(identifier: "PathTextField").firstMatch
        try require(field, "Native path field")
        field.typeKey("a", modifierFlags: .command)
        field.typeKey(.delete, modifierFlags: [])
        try await wait("Empty path field") { field.exists && (field.value as? String) == "" }
        field.typeText(url.path)
        try await wait("Exact owned path") { field.exists && (field.value as? String) == url.path }
        field.typeKey(.return, modifierFlags: [])
        try await wait("Go to Folder dismissal") { goTo.count == 0 }
    }

    private func saveCopy(_ app: XCUIApplication, to url: URL) async throws {
        let panel = try await nativePanel(app, confirmation: "Save")
        try await goTo(url.deletingLastPathComponent(), app: app)
        let name = panel.textFields["saveAsNameTextField"]
        try require(name, "Native Save As filename")
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText(url.lastPathComponent)
        try await wait("Exact new filename") { (name.value as? String) == url.lastPathComponent }
        let save = panel.buttons["Save"]
        try await wait("Native filename available") { save.exists && save.isEnabled }
        save.click()
        try await wait("Native Save As dismissed") { !panel.exists }
    }

    private func waitForStatus(_ app: XCUIApplication, _ message: String) async throws {
        let status = app.staticTexts["security.status"]
        try await wait(message) { status.exists && text(of: status).contains(message) }
    }

    private func text(of element: XCUIElement) -> String {
        [element.label, element.value as? String ?? ""].joined(separator: " ")
    }

    private func cgDocument(_ bytes: Data) throws -> CGPDFDocument {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        return try XCTUnwrap(CGPDFDocument(provider))
    }

    private func assertPaintWasMasked(source: Data, output: Data) throws {
        let input = try cgDocument(source), result = try cgDocument(output)
        let originalPage = try XCTUnwrap(input.page(at: 1)), outputPage = try XCTUnwrap(result.page(at: 1))
        XCTAssertEqual(try pixel(originalPage, x: 100, y: 70), [255, 0, 0, 255])
        XCTAssertEqual(try pixel(outputPage, x: 100, y: 70), [0, 0, 0, 255])
        XCTAssertEqual(try pixel(originalPage, x: 30, y: 20), [0, 0, 255, 255])
        XCTAssertEqual(try pixel(outputPage, x: 30, y: 20), [0, 0, 255, 255])
    }

    private func pixel(_ page: CGPDFPage, x: CGFloat, y: CGFloat) throws -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { buffer in
            let rgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: rgb,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: -x, y: -y)
            context.drawPDFPage(page)
        }
        return rgba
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

private enum SecurityFixture {
    case redaction, metadata
    var pageCount: Int { self == .redaction ? 2 : 1 }

    /// Qualified leaf shapes: classic xref, direct unfiltered stream lengths,
    /// standard font, authored Info dictionary and no active content.
    var pdf: Data {
        func stream(_ content: String) -> String {
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
        }
        let catalog = "<< /Type /Catalog /Pages 2 0 R >>"
        let page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100]"
        let font = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"
        let info = "<< /Title (T080_PRIVATE_TITLE) /Producer (T080_PRIVATE_PRODUCER) >>"
        let objects: [String]
        let infoID: Int
        switch self {
        case .metadata:
            objects = [
                catalog, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
                page + " /CropBox [4 6 196 94] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
                stream("q 0.2 0.4 0.8 rg 22 20 31 12 re f Q\nBT /F1 14 Tf 0 g 20 58 Td (T080 visible text) Tj ET"),
                font, info
            ]
            infoID = 6
        case .redaction:
            let resources = " /Resources << /Font << /F1 7 0 R >> >>"
            objects = [
                catalog, "<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 >>",
                page + resources + " /Contents 4 0 R >>",
                stream("1 0 0 rg 80 60 40 20 re f\n0 0 1 rg 20 10 30 20 re f\n" +
                       "BT /F1 12 Tf 0 g 20 85 Td (T080 source text) Tj ET"),
                page + resources + " /Contents 6 0 R >>",
                stream("BT /F1 12 Tf 0 g 16 48 Td (T080 unmarked page) Tj ET"),
                "<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>", info
            ]
            infoID = 8
        }
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = pdf.count, size = offsets.count + 1
        pdf.append(Data("xref\n0 \(size)\n0000000000 65535 f \n".utf8))
        for offset in offsets { pdf.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        pdf.append(Data("trailer\n<< /Size \(size) /Root 1 0 R /Info \(infoID) 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return pdf
    }
}
