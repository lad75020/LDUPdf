import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import PDFKit
import XCTest

/// T082 drives ordinary app controls. Future control labels/IDs are proposed
/// accessibility contracts. Reader-based cases first verify a real reader Open.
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
        try await selectBatchCompressionPreset("Lossless", in: batch, app: app)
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
        try await selectBatchCompressionPreset("Lossy", in: batch, app: app)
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
        try await click(batch.buttons["Choose Destination…"], "Choose the exact new merge copy")
        try await saveCopy(files.url("output/merged.pdf"), in: app)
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

    func testBatchInsertChainsExplicitTargetAndSavesExactNewCopies() async throws {
        let target = "insert-target.pdf"
        let first = "insert-source-first.pdf"
        let second = "insert-source-second.pdf"
        let files = try fixture {
            [target: T046PageFixtures.pdf([T046PageFixtures.b1, T046PageFixtures.b2]),
             first: T046PageFixtures.pdf([T046PageFixtures.a1, T046PageFixtures.a2]),
             second: T046PageFixtures.pdf([T046PageFixtures.a3, T046PageFixtures.a4])]
        }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url(target), pages: 2, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Insert", in: batch, app: app)
        XCTAssertFalse(batch.staticTexts["batch.insert.target"].exists)
        try await click(batch.buttons["Use Current Reader as Target"], "Bind the displayed target revision")
        try await value(batch.staticTexts["batch.insert.target"], target)
        try await fill(batch.textFields["batch.insert.position"], with: "1")
        try await addBatchInputs([first, second], files: files, batch: batch, app: app)
        try await value(batch.staticTexts["batch.insert.target"], target)

        let firstCopy = files.url("output/z-first-insert.pdf")
        let secondCopy = files.url("output/a-second-insert.pdf")
        for (input, pages, destination) in [(first, "2", firstCopy), (second, "2,1", secondCopy)] {
            let range = batch.textFields["batch.insert.range." + input]
            try await clickBatchScrollControl(range, in: batch, "Reach Source Pages for " + input)
            try await fill(range, with: pages)
            let button = batch.buttons["batch.destination." + input]
            try await clickBatchScrollControl(button, in: batch, "Choose the precise new copy for " + input)
            try await saveCopy(destination, in: app)
            try await value(batch.staticTexts["batch.destinationPath." + input], destination.path)
        }
        XCTAssertEqual(try files.outputNames(), [])
        try await click(batch.buttons["Start Batch"], "Insert the selected pages in the displayed row order")
        try await value(batch.staticTexts["batch.summary"], "Completed", timeout: 45)
        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows([first, second], in: ledger)
        for (input, destination) in [(first, firstCopy), (second, secondCopy)] {
            let result = row(input, in: ledger)
            try await value(result.staticTexts["batch.outcome"], "Completed")
            try await value(result.staticTexts["batch.output"], destination.lastPathComponent)
            let attachment = XCTAttachment(data: try Data(contentsOf: destination), uniformTypeIdentifier: "com.adobe.pdf")
            attachment.name = destination.lastPathComponent
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertEqual(try files.outputNames(), [firstCopy.lastPathComponent, secondCopy.lastPathComponent])
        let expected = [
            [T046PageFixtures.b1, T046PageFixtures.a2, T046PageFixtures.b2],
            [T046PageFixtures.b1, T046PageFixtures.a4, T046PageFixtures.a3, T046PageFixtures.a2, T046PageFixtures.b2]
        ]
        for (destination, pages) in zip([firstCopy, secondCopy], expected) {
            let reopened = try XCTUnwrap(PDFDocument(url: destination))
            XCTAssertEqual(reopened.pageCount, pages.count)
            for (index, page) in pages.enumerated() {
                let actual = try XCTUnwrap(reopened.page(at: index))
                XCTAssertEqual(actual.string?.trimmingCharacters(in: .whitespacesAndNewlines), page.label)
                XCTAssertEqual(actual.bounds(for: .mediaBox).size,
                               CGSize(width: CGFloat(page.width), height: CGFloat(page.height)))
                XCTAssertEqual(actual.bounds(for: .cropBox),
                               CGRect(x: CGFloat(page.crop[0]), y: CGFloat(page.crop[1]),
                                      width: CGFloat(page.crop[2] - page.crop[0]),
                                      height: CGFloat(page.crop[3] - page.crop[1])))
                XCTAssertEqual(actual.rotation, page.rotation)
            }
        }
        try files.checkOriginals()
    }

    func testBatchMoveSavesExactRemainingSourceAndUpdatedTargetCopies() async throws {
        let source = "move-source.pdf"
        let target = "move-target.pdf"
        let files = try fixture {
            [source: T046PageFixtures.pdf(T046PageFixtures.sourceA),
             target: T046PageFixtures.pdf(T046PageFixtures.sourceB)]
        }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url(target), pages: 2, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Move", in: batch, app: app)
        try await mustExist(batch.staticTexts["batch.move.disclosure"], "Disclose the paired edit and independent saves")
        try await click(batch.buttons["Use Current Reader as Target"], "Bind the distinct target revision")
        try await value(batch.staticTexts["batch.insert.target"], target)
        try await fill(batch.textFields["batch.insert.position"], with: "1")
        try await addBatchInputs([source], files: files, batch: batch, app: app)

        let range = batch.textFields["batch.insert.range." + source]
        try await clickBatchScrollControl(range, in: batch, "Reach Source Pages for Move")
        try await fill(range, with: "3,2")
        let remaining = files.url("output/remaining-source.pdf")
        let updated = files.url("output/updated-target.pdf")
        let start = batch.buttons["Start Batch"]
        for (role, destination) in [("source", remaining), ("target", updated)] {
            XCTAssertFalse(start.isEnabled, "Both new copy paths are required")
            let button = batch.buttons["batch.move." + role + "Output." + source]
            try await clickBatchScrollControl(button, in: batch, "Choose explicit Move output " + role)
            try await saveCopy(destination, in: app)
            try await value(batch.staticTexts["batch.move." + role + "Path." + source], destination.path)
        }

        XCTAssertEqual(try files.outputNames(), [])
        try await click(start, "Move the selected pages and save both new copies")
        try await value(batch.staticTexts["batch.summary"], "Completed", timeout: 45)
        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows([source], in: ledger)
        let result = row(source, in: ledger)
        try await value(result.staticTexts["batch.outcome"], "Completed")
        try await mustExist(result.staticTexts["batch.move.commit"], "Show the paired private commit evidence")
        try await value(result.staticTexts["batch.move.sourceReceipt"], remaining.lastPathComponent)
        try await value(result.staticTexts["batch.move.targetReceipt"], updated.lastPathComponent)

        let savedCopies = try [remaining, updated].map { url in
            let bytes = try Data(contentsOf: url)
            let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
            attachment.name = url.lastPathComponent
            attachment.lifetime = .keepAlways
            add(attachment)
            return bytes
        }
        XCTAssertEqual(try files.outputNames(), [remaining.lastPathComponent, updated.lastPathComponent])
        let expected = [
            [T046PageFixtures.a1, T046PageFixtures.a4],
            [T046PageFixtures.b1, T046PageFixtures.a3, T046PageFixtures.a2, T046PageFixtures.b2]
        ]
        for (bytes, pages) in zip(savedCopies, expected) {
            let reopened = try XCTUnwrap(PDFDocument(data: bytes))
            XCTAssertEqual(reopened.pageCount, pages.count)
            for (index, page) in pages.enumerated() {
                let actual = try XCTUnwrap(reopened.page(at: index))
                XCTAssertEqual(actual.string?.trimmingCharacters(in: .whitespacesAndNewlines), page.label)
                XCTAssertEqual(actual.bounds(for: .mediaBox).size,
                               CGSize(width: CGFloat(page.width), height: CGFloat(page.height)))
                XCTAssertEqual(actual.bounds(for: .cropBox),
                               CGRect(x: CGFloat(page.crop[0]), y: CGFloat(page.crop[1]),
                                      width: CGFloat(page.crop[2] - page.crop[0]),
                                      height: CGFloat(page.crop[3] - page.crop[1])))
                XCTAssertEqual(actual.rotation, page.rotation)
            }
        }
        try files.checkOriginals()

        try await click(batch.buttons["Close Batch"], "Return to the refreshed target reader")
        try await wait("Batch results dismissed") { !batch.exists }
        try await value(app.staticTexts["reader.pageCount"], String(expected[1].count))
        try await value(app.staticTexts["reader.status"], "Page displayed")
        try await click(app.buttons[source], "Select the refreshed source reader")
        try await value(app.staticTexts["reader.pageCount"], String(expected[0].count))
        try await value(app.staticTexts["reader.status"], "Page displayed")
        try files.checkOriginals()
    }

    func testBatchEncryptSavesExactProtectedCopyAndPreservesOriginal() async throws {
        let input = "protection-source.pdf"
        let files = try fixture { [input: protectionPDF()] }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url(input), pages: 1, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Encrypt", in: batch, app: app)
        try await addBatchInputs([input], files: files, batch: batch, app: app)

        let destination = files.url("output/verified-protected.pdf")
        try await clickBatchScrollControl(batch.buttons["batch.destination." + input], in: batch,
                                          "Select the exact new PDF for encryption")
        try await saveCopy(destination, in: app)
        try await value(batch.staticTexts["batch.destinationPath." + input], destination.path)
        XCTAssertEqual(try files.outputNames(), [])

        let start = batch.buttons["Start Batch"]
        XCTAssertFalse(start.isEnabled)
        let opening = "T088-open-" + String(UUID().uuidString.prefix(8))
        let owner = "T088-owner-" + String(UUID().uuidString.prefix(8))
        for (id, password) in [("batch.encrypt.openingPassword", opening), ("batch.encrypt.ownerPassword", owner)] {
            let field = batch.secureTextFields[id]
            try await clickBatchScrollControl(field, in: batch, "Focus the secure password field")
            field.typeText(password)
        }
        try await clickBatchScrollControl(batch.checkBoxes["batch.encrypt.printing"], in: batch,
                                          "Allow printing for the opening-password role")
        try await click(start, "Encrypt the selected PDF")
        try await checkCompletedBatch(batch, input: input, output: destination.lastPathComponent)

        XCTAssertEqual(try files.outputNames(), [destination.lastPathComponent])
        let bytes = try Data(contentsOf: destination)
        let userDocument = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertTrue(userDocument.isEncrypted)
        XCTAssertTrue(userDocument.isLocked)
        XCTAssertFalse(userDocument.unlock(withPassword: "wrong-synthetic-password"))
        XCTAssertTrue(userDocument.unlock(withPassword: opening))
        XCTAssertEqual(userDocument.permissionsStatus, .user)
        XCTAssertTrue(userDocument.allowsPrinting)
        XCTAssertFalse(userDocument.allowsCopying)
        XCTAssertFalse(userDocument.allowsDocumentChanges)
        let ownerDocument = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertTrue(ownerDocument.unlock(withPassword: owner))
        XCTAssertEqual(ownerDocument.permissionsStatus, .owner)
        XCTAssertEqual(ownerDocument.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String,
                       "T080_PRIVATE_TITLE")
        XCTAssertEqual(ownerDocument.pageCount, 1)
        let outputPDF = try XCTUnwrap(CGPDFDocument(destination as CFURL))
        let opened = owner.withCString { outputPDF.unlockWithPassword($0) }
        XCTAssertTrue(opened)
        let outputPage = try XCTUnwrap(outputPDF.page(at: 1))
        let sourcePDF = try XCTUnwrap(CGPDFDocument(files.url(input) as CFURL))
        let sourcePage = try XCTUnwrap(sourcePDF.page(at: 1))
        XCTAssertEqual(outputPage.getBoxRect(.cropBox), sourcePage.getBoxRect(.cropBox))
        XCTAssertEqual(try backgroundSample(outputPage, x: 30, y: 25),
                       try backgroundSample(sourcePage, x: 30, y: 25))
        try files.checkOriginals()
    }

    private func protectionPDF() -> Data {
        // Match the qualified standalone SecurityWorkflowTests metadata fixture.
        let content = "q 0.2 0.4 0.8 rg 22 20 31 12 re f Q\nBT /F1 14 Tf 0 g 20 58 Td (T080 visible text) Tj ET"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /CropBox [4 6 196 94] "
                + "/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Title (T080_PRIVATE_TITLE) /Producer (T080_PRIVATE_PRODUCER) >>"
        ]
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = pdf.count
        let size = offsets.count + 1
        pdf.append(Data("xref\n0 \(size)\n0000000000 65535 f \n".utf8))
        for offset in offsets { pdf.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        pdf.append(Data("trailer\n<< /Size \(size) /Root 1 0 R /Info 6 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return pdf
    }

    func testBatchBackgroundSavesExactNewCopyAndPreservesSource() async throws {
        let editorFiles = try await EditingOwnedFixtures.make()
        addTeardownBlock { try await editorFiles.finish() }
        let input = "background-editable.pdf"
        let original = try XCTUnwrap(editorFiles.originals[input])
        let files = try fixture { [input: original] }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url(input), pages: 3, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Add Presentation", in: batch, app: app)
        try await select("Background", from: batch.descendants(matching: .any)["batch.presentation.kind"], in: app)
        try await fill(batch.textFields["Red"], with: "0")
        try await fill(batch.textFields["Green"], with: "1")
        try await fill(batch.textFields["Blue"], with: "0")
        try await addBatchInputs([input], files: files, batch: batch, app: app)
        try await fill(batch.textFields["batch.presentation.range." + input], with: "1-3")

        let destination = files.url("output/green-background.pdf")
        try await click(batch.buttons["batch.destination." + input], "Select a new PDF for this row")
        try await saveCopy(destination, in: app)
        try await value(batch.staticTexts["batch.destinationPath." + input], destination.path)
        XCTAssertEqual(try files.outputNames(), [])
        try await click(batch.buttons["Start Batch"], "Add the background to all three selected pages")
        try await checkCompletedBatch(batch, input: input, output: destination.lastPathComponent)

        let saved = try Data(contentsOf: destination)
        let attachment = XCTAttachment(data: saved, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = destination.lastPathComponent
        attachment.lifetime = .keepAlways
        add(attachment)

        XCTAssertEqual(try files.outputNames(), [destination.lastPathComponent])
        let publishedPDF = try XCTUnwrap(CGPDFDocument(destination as CFURL))
        let sourcePDF = try XCTUnwrap(CGPDFDocument(files.url(input) as CFURL))
        XCTAssertEqual(publishedPDF.numberOfPages, 3)
        XCTAssertEqual(sourcePDF.numberOfPages, 3)
        for number in 1...3 {
            let source = try XCTUnwrap(sourcePDF.page(at: number))
            let copy = try XCTUnwrap(publishedPDF.page(at: number))
            XCTAssertEqual(copy.getBoxRect(.cropBox), source.getBoxRect(.cropBox))
            XCTAssertEqual(try backgroundSample(source, x: 290, y: 390), [255, 255, 255, 255])
            XCTAssertEqual(try backgroundSample(copy, x: 290, y: 390), [0, 255, 0, 255])
            let retainedPaint: [UInt8] = number == 2 ? [0, 0, 255, 255] : [255, 0, 0, 255]
            XCTAssertEqual(try backgroundSample(source, x: 45, y: 30), retainedPaint)
            XCTAssertEqual(try backgroundSample(copy, x: 45, y: 30), retainedPaint)
        }
        try files.checkOriginals()
    }

    func testBatchRemovesExplicitImportedPresentationAndSavesExactNewCopy() async throws {
        let editorFiles = try await EditingOwnedFixtures.make()
        addTeardownBlock { try await editorFiles.finish() }
        let input = "imported-presentation.pdf"
        let original = try XCTUnwrap(editorFiles.originals[input])
        let files = try fixture { [input: original] }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url(input), pages: 2, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Remove Presentation", in: batch, app: app)
        try await select("Background", from: batch.descendants(matching: .any)["batch.removal.kind"], in: app)
        try await addBatchInputs([input], files: files, batch: batch, app: app)
        try await fill(batch.textFields["batch.removal.x." + input], with: "40")
        try await fill(batch.textFields["batch.removal.y." + input], with: "35")
        try await click(batch.buttons["batch.removal.inspect." + input], "Inspect the actual imported primitive")

        let hit = batch.buttons["batch.removal.hit." + input + ".pdfium:page-object:0"]
        let chooseDestination = batch.buttons["batch.destination." + input]
        try await value(hit, "Unselected")
        XCTAssertFalse(chooseDestination.isEnabled)
        try await click(hit, "Select the exact worker-observed occurrence")
        try await value(hit, "Selected")

        let destination = files.url("output/removed-background.pdf")
        try await click(chooseDestination, "Select the exact new-copy destination")
        try await saveCopy(destination, in: app)
        try await value(batch.staticTexts["batch.destinationPath." + input], destination.path)
        XCTAssertEqual(try files.outputNames(), [])
        try await click(batch.buttons["Start Batch"], "Remove the explicit imported occurrence")
        try await checkCompletedBatch(batch, input: input, output: destination.lastPathComponent)

        XCTAssertEqual(try files.outputNames(), [destination.lastPathComponent])
        let source = try XCTUnwrap(CGPDFDocument(files.url(input) as CFURL))
        let copy = try XCTUnwrap(CGPDFDocument(destination as CFURL))
        XCTAssertEqual(copy.numberOfPages, 2)
        let selectedSource = try XCTUnwrap(source.page(at: 1))
        let selectedCopy = try XCTUnwrap(copy.page(at: 1))
        XCTAssertEqual(selectedCopy.getBoxRect(.mediaBox), selectedSource.getBoxRect(.mediaBox))
        XCTAssertEqual(try backgroundSample(selectedSource, x: 40, y: 35), [255, 0, 0, 255])
        XCTAssertEqual(try backgroundSample(selectedCopy, x: 40, y: 35), [255, 255, 255, 255])
        let retainedSource = try XCTUnwrap(source.page(at: 2))
        let retainedCopy = try XCTUnwrap(copy.page(at: 2))
        XCTAssertEqual(retainedCopy.getBoxRect(.mediaBox), retainedSource.getBoxRect(.mediaBox))
        XCTAssertEqual(try backgroundSample(retainedSource, x: 40, y: 35), [0, 0, 255, 255])
        XCTAssertEqual(try backgroundSample(retainedCopy, x: 40, y: 35), [0, 0, 255, 255])
        try files.checkOriginals()
    }

    private func backgroundSample(_ page: CGPDFPage, x: CGFloat, y: CGFloat) throws -> [UInt8] {
        let pixel = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        pixel.setFillColor(gray: 1, alpha: 1)
        pixel.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        pixel.translateBy(x: -x, y: -y)
        pixel.drawPDFPage(page)
        let bytes = try XCTUnwrap(pixel.data).assumingMemoryBound(to: UInt8.self)
        return Array(UnsafeBufferPointer(start: bytes, count: 4))
    }

    func testBatchSplitSavesSelectedPagesToExactNewCopy() async throws {
        let files = try fixture { ["a.pdf": T046PageFixtures.pdf(T046PageFixtures.sourceA)] }
        let app = try launch()
        defer { app.terminate() }
        let batch = try await prepareBatchSplit(files, in: app)
        let destination = files.url("output/selected-pages.pdf")
        try await saveCopy(destination, in: app)
        XCTAssertEqual(try files.outputNames(), [])
        try await click(batch.buttons["Start Batch"], "Split the selected range")
        try await checkCompletedBatch(batch, input: "a.pdf", output: destination.lastPathComponent)

        XCTAssertEqual(try files.outputNames(), ["selected-pages.pdf"])
        let saved = try Data(contentsOf: destination)
        let pdf = try XCTUnwrap(PDFDocument(data: saved))
        let expected = [T046PageFixtures.a2, T046PageFixtures.a3]
        XCTAssertEqual(pdf.pageCount, expected.count)
        for (index, page) in expected.enumerated() {
            let actual = try XCTUnwrap(pdf.page(at: index))
            XCTAssertEqual(actual.string?.trimmingCharacters(in: .whitespacesAndNewlines), page.label)
            XCTAssertEqual(actual.bounds(for: .mediaBox).size,
                           CGSize(width: CGFloat(page.width), height: CGFloat(page.height)))
            XCTAssertEqual(actual.rotation, page.rotation)
        }
        try files.checkOriginals()
    }

    func testEditingBatchSplitRangeClearsSelectedDestination() async throws {
        let files = try fixture { ["a.pdf": T046PageFixtures.pdf(T046PageFixtures.sourceA)] }
        let app = try launch()
        defer { app.terminate() }
        let batch = try await prepareBatchSplit(files, in: app)
        let first = files.url("output/z-first-range.pdf")

        try await saveCopy(first, in: app)
        let firstPath = batch.staticTexts["batch.destinationPath.a.pdf"]
        try await value(firstPath, first.path)

        let firstRange = batch.textFields["batch.range.a.pdf"]
        try await fill(firstRange, with: "4,2")
        let start = batch.buttons["Start Batch"]
        try await wait("Editing the first range clears its previous destination") {
            !firstPath.exists && start.exists && !start.isEnabled
        }
        XCTAssertEqual(try files.outputNames(), [])
        try files.checkOriginals()
    }

    func testBatchSplitSavesOrderedRangesToTwoExactNewCopies() async throws {
        let files = try fixture { ["a.pdf": T046PageFixtures.pdf(T046PageFixtures.sourceA)] }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url("a.pdf"), pages: 4, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Split", in: batch, app: app)
        try await addBatchInputs(["a.pdf"], files: files, batch: batch, app: app)
        let first = files.url("output/z-first-range.pdf")
        let second = files.url("output/a-second-range.pdf")
        let start = batch.buttons["Start Batch"]
        try await fill(batch.textFields["batch.range.a.pdf"], with: "4,2")
        try await clickBatchScrollControl(batch.buttons["batch.addRange.a.pdf"], in: batch, "Add a second Split range")
        let secondRange = batch.textFields["batch.range.a.pdf.2"]
        try await clickBatchScrollControl(secondRange, in: batch, "Reach the second range field")
        try await fill(secondRange, with: "1")

        for (suffix, destination) in [("", first), (".2", second)] {
            let button = batch.buttons["batch.destination.a.pdf" + suffix]
            try await clickBatchScrollControl(button, in: batch, "Choose the exact Save As destination for this range")
            try await saveCopy(destination, in: app)
            try await value(batch.staticTexts["batch.destinationPath.a.pdf" + suffix], destination.path)
        }
        XCTAssertEqual(try files.outputNames(), [])
        try await click(start, "Split both ranges in the displayed order")
        try await value(batch.staticTexts["batch.summary"], "Completed", timeout: 45)
        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows(["a.pdf"], in: ledger)
        let result = row("a.pdf", in: ledger)
        try await value(result.staticTexts["batch.outcome"], "Completed")
        let receipts = result.staticTexts.matching(identifier: "batch.output")
        try await wait("Both verified copy receipts are visible") { receipts.count == 2 }
        XCTAssertEqual(receipts.allElementsBoundByIndex.map { elementText($0) },
                       [first.lastPathComponent, second.lastPathComponent])
        XCTAssertEqual(try files.outputNames(), [first.lastPathComponent, second.lastPathComponent])
        for url in [files.url("a.pdf"), first, second] {
            let attachment = XCTAttachment(data: try Data(contentsOf: url), uniformTypeIdentifier: "com.adobe.pdf")
            attachment.name = url.lastPathComponent
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let expected = [[T046PageFixtures.a4, T046PageFixtures.a2], [T046PageFixtures.a1]]
        for (destination, pages) in zip([first, second], expected) {
            let reopened = try XCTUnwrap(PDFDocument(url: destination))
            XCTAssertEqual(reopened.pageCount, pages.count)
            for (index, page) in pages.enumerated() {
                let actual = try XCTUnwrap(reopened.page(at: index))
                XCTAssertEqual(actual.string?.trimmingCharacters(in: .whitespacesAndNewlines), page.label)
                XCTAssertEqual(actual.bounds(for: .mediaBox).size,
                               CGSize(width: CGFloat(page.width), height: CGFloat(page.height)))
                XCTAssertEqual(actual.rotation, page.rotation)
            }
        }
        try files.checkOriginals()
    }

    func testBatchLosslessCompressSavesExactNewCopyWithMatchingPixels() async throws {
        let pages = [T046PageFixtures.a1, T046PageFixtures.b1]
        let files = try fixture { ["vector.pdf": T046PageFixtures.pdf(pages)] }
        let source = try XCTUnwrap(files.originals["vector.pdf"])
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url("vector.pdf"), pages: 2, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Compress", in: batch, app: app)
        try await addBatchInputs(["vector.pdf"], files: files, batch: batch, app: app)
        try await click(batch.buttons["batch.destination.vector.pdf"], "Choose the exact lossless copy")
        let destination = files.url("output/lossless-copy.pdf")
        try await saveCopy(destination, in: app)
        XCTAssertEqual(try files.outputNames(), [])
        try await click(batch.buttons["Start Batch"], "Compress the selected PDF losslessly")
        try await checkCompletedBatch(batch, input: "vector.pdf", output: destination.lastPathComponent)

        XCTAssertEqual(try files.outputNames(), ["lossless-copy.pdf"])
        let saved = try Data(contentsOf: destination)
        let originalPDF = try XCTUnwrap(PDFDocument(data: source))
        let outputPDF = try XCTUnwrap(PDFDocument(data: saved))
        XCTAssertEqual(outputPDF.pageCount, pages.count)
        for (index, page) in pages.enumerated() {
            let originalPage = try XCTUnwrap(originalPDF.page(at: index))
            let outputPage = try XCTUnwrap(outputPDF.page(at: index))
            XCTAssertEqual(outputPage.string?.trimmingCharacters(in: .whitespacesAndNewlines), page.label)
            XCTAssertEqual(outputPage.bounds(for: .mediaBox), originalPage.bounds(for: .mediaBox))
            // Both fixtures' painted marks lie inside the existing renderer's 252-point square.
            XCTAssertEqual(try renderedPixels(saved, page: index + 1), try renderedPixels(source, page: index + 1))
        }
        try files.checkOriginals()
    }

    func testBatchCreatePublishesOrderedBlankAndSelectedTextCopies() async throws {
        let marker = "Selected batch text"
        let sourceName = "selected.txt"
        let blankName = "Blank page 1"
        let files = try fixture { [sourceName: Data(marker.utf8)] }
        let app = try launch()
        defer { app.terminate() }
        let blankOutput = files.url("output/blank-copy.pdf")
        let textOutput = files.url("output/text-copy.pdf")

        try await click(app.buttons["Batch…"], "Open Batch Create from an empty reader")
        let batch = app.descendants(matching: .any)["batch.panel"]
        try await addBatchInputs([sourceName], files: files, batch: batch, app: app)
        try await click(batch.buttons["Add Blank Page"], "Add an explicit blank page")
        try await clickBatchScrollControl(batch.buttons["Move \(blankName) earlier"], in: batch,
                                          "Move the blank page before the selected file")
        let inputs = batch.descendants(matching: .any)["batch.inputs"]
        let ordered = inputs.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "batch.input."))
        try await wait("Blank page then selected text") {
            ordered.allElementsBoundByIndex.map(\.identifier) == ["batch.input." + blankName, "batch.input." + sourceName]
        }
        try await fill(batch.textFields["Page Width (pt)"], with: "144")
        try await fill(batch.textFields["Page Height (pt)"], with: "216")
        for (name, destination) in [(blankName, blankOutput), (sourceName, textOutput)] {
            try await clickBatchScrollControl(batch.buttons["batch.destination." + name], in: batch,
                                              "Choose the exact new copy for \(name)")
            try await saveCopy(destination, in: app)
            try await value(batch.staticTexts["batch.destinationPath." + name], destination.path)
        }

        try await click(batch.buttons["Start Batch"], "Compose the selected inputs in order")
        let consent = app.buttons["Save Created Copy"].firstMatch
        func reviewLine(_ text: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
        }
        try await wait("Create candidate review", timeout: 45) {
            app.staticTexts["Review Batch Create Copy"].exists
        }
        try await mustExist(reviewLine("Input: " + blankName), "Blank candidate is reviewed first")
        try await mustExist(reviewLine("New Copy: " + blankOutput.path), "Review the exact blank destination")
        XCTAssertEqual(try files.outputNames(), [])
        try await click(consent, "Accept the blank copy")

        try await wait("Selected text candidate review", timeout: 45) {
            reviewLine("Input: " + sourceName).exists
        }
        try await mustExist(reviewLine("New Copy: " + textOutput.path), "Review the exact text destination")
        let layoutReason = "Text reflows on 612 × 792 point pages"
        let layoutDisclosure = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", layoutReason, layoutReason)).firstMatch
        try await mustExist(layoutDisclosure, "Standalone text-layout fidelity disclosure")
        XCTAssertEqual(try files.outputNames(), [blankOutput.lastPathComponent])
        let blankBytes = try attachCreatedCopy(blankOutput)
        let blank = try XCTUnwrap(PDFDocument(data: blankBytes))
        XCTAssertEqual(blank.pageCount, 1)
        let blankPage = try XCTUnwrap(blank.page(at: 0))
        XCTAssertEqual(blankPage.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 144, height: 216))
        XCTAssertTrue(blankPage.string?.isEmpty != false)
        try files.checkOriginals()

        try await click(consent, "Accept the selected text copy")
        try await value(batch.staticTexts["batch.summary"], "Completed", timeout: 45)
        let textBytes = try attachCreatedCopy(textOutput)
        let textPDF = try XCTUnwrap(PDFDocument(data: textBytes))
        XCTAssertEqual(textPDF.pageCount, 1)
        let textPage = try XCTUnwrap(textPDF.page(at: 0))
        XCTAssertEqual(textPage.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 612, height: 792))
        let text = try XCTUnwrap(textPage.string)
        XCTAssertEqual(text.trimmingCharacters(in: .whitespacesAndNewlines), marker)
        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows([blankName, sourceName], in: ledger)
        for (name, destination) in [(blankName, blankOutput), (sourceName, textOutput)] {
            let result = row(name, in: ledger)
            try await value(result.staticTexts["batch.outcome"], "Completed")
            try await value(result.staticTexts["batch.output"], destination.lastPathComponent)
        }
        XCTAssertEqual(try files.outputNames(), [blankOutput.lastPathComponent, textOutput.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: blankOutput), blankBytes)
        try files.checkOriginals()
    }

    private func attachCreatedCopy(_ url: URL) throws -> Data {
        let bytes = try Data(contentsOf: url)
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = url.lastPathComponent
        attachment.lifetime = .keepAlways
        add(attachment)
        return bytes
    }

    func testBatchConvertSavesOneSelectedPageAsExactPNGCopy() async throws {
        // Use the source from the standalone PNG workflow in ConversionWorkflowTests.
        let pages = ["T053_FIRST", "T053_EXCLUDED", "T053_THIRD"].map {
            T046PageFixtures.Page(label: $0, width: 612, height: 792,
                                  crop: [0, 0, 612, 792], rotation: 0, canaryWidth: 20)
        }
        let input = "source.pdf"
        let files = try fixture { [input: T046PageFixtures.pdf(pages)] }
        let app = try launch()
        defer { app.terminate() }
        try await open(files.url(input), pages: 3, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Convert", in: batch, app: app)
        try await value(batch.descendants(matching: .any)["batch.convert.format"], "PNG")
        try await addBatchInputs([input], files: files, batch: batch, app: app)
        try await fill(batch.textFields["batch.convert.range." + input], with: "3")
        let destination = files.url("output/third.png")
        try await clickBatchScrollControl(batch.buttons["batch.destination." + input], in: batch,
                                          "Choose the exact PNG destination")
        try await saveCopy(destination, in: app)
        try await value(batch.staticTexts["batch.destinationPath." + input], destination.path)
        XCTAssertEqual(try files.outputNames(), [])

        try await click(batch.buttons["Start Batch"], "Convert only page 3")
        let accept = app.sheets.buttons["Save Converted Copy"].firstMatch
        try await wait("Batch conversion requests fidelity consent", timeout: 30) { accept.isHittable }
        XCTAssertTrue(app.sheets.staticTexts["Review Batch Conversion Fidelity"].exists)
        XCTAssertEqual(try files.outputNames(), [], "Publication must wait for fidelity consent")
        try await click(accept, "Accept the selected page's conversion fidelity")
        try await checkCompletedBatch(batch, input: input, output: destination.lastPathComponent)

        let saved = try Data(contentsOf: destination)
        let attachment = XCTAttachment(data: saved, uniformTypeIdentifier: "public.png")
        attachment.name = destination.lastPathComponent
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertEqual(try files.outputNames(), [destination.lastPathComponent])
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(saved as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(decoded).map { $0 as String }, "public.png")
        XCTAssertEqual(CGImageSourceGetCount(decoded), 1)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoded, 0, nil))
        XCTAssertEqual(image.width, 1224)
        XCTAssertEqual(image.height, 1584)

        let original = try XCTUnwrap(files.originals[input])
        let provider = try XCTUnwrap(CGDataProvider(data: original as CFData))
        let pdf = try XCTUnwrap(CGPDFDocument(provider))
        let selected = try XCTUnwrap(pdf.page(at: 3))
        let context = try pngInspectionContext()
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
        context.scaleBy(x: 2, y: 2)
        context.drawPDFPage(selected)
        let expected = try XCTUnwrap(context.makeImage())
        XCTAssertEqual(try pngInspectionPixels(image), try pngInspectionPixels(expected),
                       "The saved PNG must match the independently rendered third page")
        try files.checkOriginals()
    }

    private func pngInspectionContext() throws -> CGContext {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        return try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8,
                                       bytesPerRow: 4896, space: space,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    }

    private func pngInspectionPixels(_ image: CGImage) throws -> Data {
        let context = try pngInspectionContext()
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1224, height: 1584))
        return Data(bytes: try XCTUnwrap(context.data), count: 1224 * 1584 * 4)
    }

    func testBatchSearchableOCRSavesSelectedScanToExactNewCopy() async throws {
        let files = try fixture { ["scan.pdf": try ocrScanPDF()] }
        let app = try launch()
        defer { app.terminate() }
        let batch = try await prepareBatchOCR(files, in: app)
        try await select("Searchable", from: batch.descendants(matching: .any)["batch.ocr.mode"], in: app)
        let languageStatus = batch.staticTexts["batch.ocr.languageStatus"]
        if try await text(languageStatus) == "The selected OCR language is not certified for this mode." {
            throw XCTSkip("Searchable en-US requires trusted Vision revision 3 certification on this runtime.")
        }
        try await value(languageStatus, "Language certified for this mode.")

        let destination = files.url("output/selected-searchable.pdf")
        try await clickBatchScrollControl(batch.buttons["batch.destination.scan.pdf"], in: batch,
                                          "Choose the exact OCR copy")
        try await saveCopy(destination, in: app)
        try await value(batch.staticTexts["batch.destinationPath.scan.pdf"], destination.path)
        XCTAssertEqual(try files.outputNames(), [])
        try files.checkOriginals()

        try await click(batch.buttons["Start Batch"], "Run searchable OCR on the selected scan page")
        try await value(batch.staticTexts["batch.summary"], "Completed", timeout: 105)
        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows(["scan.pdf"], in: ledger)
        let result = row("scan.pdf", in: ledger)
        try await value(result.staticTexts["batch.outcome"], "Completed")
        try await value(result.staticTexts["batch.output"], destination.lastPathComponent)

        let originalBytes = try XCTUnwrap(files.originals["scan.pdf"])
        let savedBytes = try Data(contentsOf: destination)
        let original = try XCTUnwrap(PDFDocument(data: originalBytes))
        let saved = try XCTUnwrap(PDFDocument(data: savedBytes))
        XCTAssertEqual(saved.pageCount, 2)
        let recognized = try XCTUnwrap(saved.page(at: 0))
        let lines = try XCTUnwrap(recognized.string).components(separatedBy: .newlines)
        XCTAssertEqual(lines.filter { Array($0.utf16) == Array("Amber marker 00".utf16) }.count, 1)
        XCTAssertEqual(saved.findString("Amber marker 00", withOptions: []).count, 1)
        XCTAssertTrue(try XCTUnwrap(saved.page(at: 1)).string?.isEmpty != false)
        XCTAssertTrue(saved.findString("Unselected scan 271828", withOptions: []).isEmpty)
        for index in 0..<2 {
            let source = try XCTUnwrap(original.page(at: index))
            let copy = try XCTUnwrap(saved.page(at: index))
            XCTAssertEqual(copy.bounds(for: .mediaBox), source.bounds(for: .mediaBox))
            XCTAssertEqual(copy.rotation, source.rotation)
        }
        XCTAssertEqual(try files.outputNames(), ["selected-searchable.pdf"])
        try files.checkOriginals()
    }

    func testBatchEditableOCRRefusesUncertifiedLanguage() async throws {
        let files = try fixture { ["scan.pdf": try ocrScanPDF()] }
        let app = try launch()
        defer { app.terminate() }
        let batch = try await prepareBatchOCR(files, in: app)
        try await select("Editable", from: batch.descendants(matching: .any)["batch.ocr.mode"], in: app)
        let languageStatus = batch.staticTexts["batch.ocr.languageStatus"]
        if try await text(languageStatus) == "Language certified for this mode." {
            throw XCTSkip("This runtime certifies Editable en-US.")
        }
        try await value(languageStatus, "The selected OCR language is not certified for this mode.")
        let destination = files.url("output/uncertified-editable.pdf")
        try await clickBatchScrollControl(batch.buttons["batch.destination.scan.pdf"], in: batch,
                                          "Choose a PDF destination so certification is the remaining gate")
        try await saveCopy(destination, in: app)
        try await value(batch.staticTexts["batch.destinationPath.scan.pdf"], destination.path)
        let start = batch.buttons["Start Batch"]
        try await mustExist(start, "Start stays visible for an uncertified OCR selection")
        XCTAssertFalse(start.isEnabled)
        XCTAssertEqual(try files.outputNames(), [])
        try files.checkOriginals()
    }

    private func prepareBatchOCR(_ files: T082OwnedFiles, in app: XCUIApplication) async throws -> XCUIElement {
        try await open(files.url("scan.pdf"), pages: 2, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("OCR", in: batch, app: app)
        try await addBatchInputs(["scan.pdf"], files: files, batch: batch, app: app)
        let check = batch.buttons["Check OCR Languages"]
        try await clickBatchScrollControl(check, in: batch, "Check the selected worker's OCR capabilities")
        let status = batch.staticTexts["batch.ocr.languageStatus"]
        try await mustExist(status, "Worker reports the language admission result")
        try await select("English (United States)", from: batch.descendants(matching: .any)["batch.ocr.language"], in: app)
        let range = batch.textFields["batch.ocr.range.scan.pdf"]
        try await clickBatchScrollControl(range, in: batch, "Reveal the selected row's OCR page range")
        try await fill(range, with: "1")
        return batch
    }

    func testBatchOffersExplicitSplitRetryAfterPreflightCollision() async throws {
        let files = try fixture { ["a.pdf": T046PageFixtures.pdf(T046PageFixtures.sourceA)] }
        let app = try launch()
        defer { app.terminate() }
        let batch = try await prepareBatchSplit(files, in: app)
        let occupied = files.url("output/occupied.pdf")
        try await saveCopy(occupied, in: app)
        let start = batch.buttons["Start Batch"]
        try await wait("Batch accepted the exact Save As selection") { start.isEnabled && start.isHittable }
        XCTAssertEqual(try files.outputNames(), [])

        // A separate writer takes the selected name before the user submits.
        // The coordinator sees an occupied destination at preflight.
        let sentinel = T046PageFixtures.pdf([T046PageFixtures.b1])
        try sentinel.write(to: occupied, options: .withoutOverwriting)
        try await click(start, "Submit after the destination becomes occupied")
        try await value(batch.staticTexts["batch.summary"], "Failed", timeout: 45)
        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows(["a.pdf"], in: ledger)
        let result = row("a.pdf", in: ledger)
        try await value(result.staticTexts["batch.outcome"], "Failed")
        try await value(result.staticTexts["batch.reason"], "Destination already exists")
        XCTAssertFalse(result.staticTexts["batch.output"].exists)
        XCTAssertEqual(try files.outputNames(), ["occupied.pdf"])
        XCTAssertEqual(try Data(contentsOf: occupied), sentinel)
        try files.checkOriginals()

        // Proposed accessibility label for the row-scoped T087 retry.
        let retry = result.buttons["Retry a.pdf…"]
        try await wait("Eligible Split row offers explicit retry with a fresh Save As selection") {
            retry.exists && retry.isEnabled && retry.isHittable
        }

        retry.click()
        XCTAssertEqual(try files.outputNames(), ["occupied.pdf"])
        let destination = files.url("output/retried-pages.pdf")
        try await saveCopy(destination, in: app)
        let followUps = batch.descendants(matching: .any)["batch.followUps"]
        let successor = followUps.descendants(matching: .any)["batch.followUp.a.pdf"]
        try await value(successor.staticTexts["batch.outcome"], "Completed", timeout: 45)
        try await value(successor.staticTexts["batch.output"], destination.lastPathComponent)

        try await value(batch.staticTexts["batch.summary"], "Failed")
        try checkRows(["a.pdf"], in: ledger)
        try await value(result.staticTexts["batch.outcome"], "Failed")
        try await value(result.staticTexts["batch.reason"], "Destination already exists")
        XCTAssertFalse(result.staticTexts["batch.output"].exists)
        XCTAssertFalse(retry.exists)
        XCTAssertEqual(try files.outputNames(), ["occupied.pdf", "retried-pages.pdf"])
        let reopened = try XCTUnwrap(PDFDocument(url: destination))
        let expected = [T046PageFixtures.a2, T046PageFixtures.a3]
        XCTAssertEqual(reopened.pageCount, expected.count)
        for (index, page) in expected.enumerated() {
            let actual = try XCTUnwrap(reopened.page(at: index))
            XCTAssertEqual(actual.string?.trimmingCharacters(in: .whitespacesAndNewlines), page.label)
            XCTAssertEqual(actual.bounds(for: .mediaBox).size,
                           CGSize(width: CGFloat(page.width), height: CGFloat(page.height)))
            XCTAssertEqual(actual.rotation, page.rotation)
        }
        try await click(batch.buttons["Close Batch"], "Close the batch results before reopening the retry copy")
        try await wait("Batch results dismissed") { !batch.exists }
        try await open(destination, pages: expected.count, in: app)
        XCTAssertEqual(try Data(contentsOf: occupied), sentinel)
        try files.checkOriginals()
    }

    private func prepareBatchSplit(_ files: T082OwnedFiles, in app: XCUIApplication) async throws -> XCUIElement {
        try await open(files.url("a.pdf"), pages: 4, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Split", in: batch, app: app)
        try await addBatchInputs(["a.pdf"], files: files, batch: batch, app: app)
        try await fill(batch.textFields["batch.range.a.pdf"], with: "2-3")
        try await click(batch.buttons["batch.destination.a.pdf"], "Choose the exact Split copy")
        return batch
    }

    private func checkCompletedBatch(_ batch: XCUIElement, input: String, output: String) async throws {
        try await value(batch.staticTexts["batch.summary"], "Completed", timeout: 45)
        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows([input], in: ledger)
        let result = row(input, in: ledger)
        try await value(result.staticTexts["batch.outcome"], "Completed")
        try await value(result.staticTexts["batch.output"], output)
    }

    func testBatchLossyReviewDeclinesFirstAndSavesOnlyAcceptedCopy() async throws {
        let names = ["decline.pdf", "accept.pdf"]
        let files = try lossyBatchFiles(names)
        let app = try launch()
        defer { app.terminate() }
        let batch = try await startLossyBatch(names, files: files, app: app)
        let review = batch.descendants(matching: .any)["batch.compression.review"]
        _ = try await checkLossyBatchReview(names[0], in: batch, review: review, files: files)
        try await clickBatchScrollControl(review.buttons["Decline Copy"], in: batch, "Decline the first reviewed copy")

        let measured = try await checkLossyBatchReview(names[1], in: batch, review: review, files: files)
        try await clickBatchScrollControl(review.buttons["Save Compressed Copy"], in: batch, "Accept the second reviewed copy")
        try await value(batch.staticTexts["batch.summary"], "Partial", timeout: 45)
        XCTAssertFalse(review.exists)
        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows(names, in: ledger)
        let declined = row(names[0], in: ledger)
        try await value(declined.staticTexts["batch.outcome"], "Failed")
        try await value(declined.staticTexts["batch.reason"], "Fidelity review was not accepted.")
        XCTAssertFalse(declined.staticTexts["batch.output"].exists)
        let accepted = row(names[1], in: ledger)
        try await value(accepted.staticTexts["batch.outcome"], "Completed")
        try await value(accepted.staticTexts["batch.output"], "copy-accept.pdf")

        XCTAssertEqual(try files.outputNames(), ["copy-accept.pdf"])
        let saved = try Data(contentsOf: files.url("output/copy-accept.pdf"))
        XCTAssertEqual(saved.count, measured)
        let pdf = try XCTUnwrap(PDFDocument(data: saved))
        XCTAssertEqual(pdf.pageCount, 1)
        XCTAssertEqual(pdf.page(at: 0)?.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 4, height: 4))
        let source = try XCTUnwrap(files.originals[names[1]])
        XCTAssertNotEqual(try renderedPixels(saved, page: 1), try renderedPixels(source, page: 1))
        try files.checkOriginals()
    }

    func testBatchLossyCancelAtReviewLeavesLaterInputNotStarted() async throws {
        let names = ["cancel.pdf", "later.pdf"]
        let files = try lossyBatchFiles(names)
        let app = try launch()
        defer { app.terminate() }
        let batch = try await startLossyBatch(names, files: files, app: app)
        let review = batch.descendants(matching: .any)["batch.compression.review"]
        _ = try await checkLossyBatchReview(names[0], in: batch, review: review, files: files)
        try await click(batch.buttons["Cancel Batch"], "Cancel while the first row is awaiting a review decision")
        try await value(batch.staticTexts["batch.summary"], "Cancelled", timeout: 45)
        try await wait("Batch cancellation finished") {
            !review.exists && !batch.buttons["Cancel Batch"].exists && !batch.staticTexts["batch.activeInput"].exists
        }

        let ledger = batch.descendants(matching: .any)["batch.ledger"]
        try checkRows(names, in: ledger)
        try await value(row(names[0], in: ledger).staticTexts["batch.outcome"], "Cancelled")
        let later = row(names[1], in: ledger)
        try await value(later.staticTexts["batch.outcome"], "Skipped")
        try await value(later.staticTexts["batch.reason"], "Not started")
        for name in names {
            XCTAssertFalse(row(name, in: ledger).staticTexts["batch.output"].exists)
        }
        XCTAssertEqual(try files.outputNames(), [])
        try files.checkOriginals()
    }

    private func startLossyBatch(_ names: [String], files: T082OwnedFiles,
                                 app: XCUIApplication) async throws -> XCUIElement {
        let first = try XCTUnwrap(names.first)
        try await open(files.url(first), pages: 1, in: app)
        let batch = try await enterBatch(app)
        try await selectBatchOperation("Compress", in: batch, app: app)
        try await selectBatchCompressionPreset("Lossy", in: batch, app: app)
        let quality = batch.textFields["Image Quality (%)"]
        let dpi = batch.textFields["Maximum Image DPI"]
        try await fill(quality, with: "100")
        try await fill(dpi, with: "36")
        try await value(quality, "100")
        try await value(dpi, "36")
        try await addBatchInputs(names, files: files, batch: batch, app: app)
        for name in names {
            try await clickBatchScrollControl(batch.buttons["batch.destination." + name], in: batch,
                                              "Choose the exact new copy for " + name)
            try await saveCopy(files.url("output/copy-" + name), in: app)
        }
        XCTAssertEqual(try files.outputNames(), [])
        try await click(batch.buttons["Start Batch"], "Start the explicitly configured lossy batch")
        return batch
    }

    private func checkLossyBatchReview(_ name: String, in batch: XCUIElement, review: XCUIElement,
                                       files: T082OwnedFiles) async throws -> Int {
        try await value(batch.staticTexts["batch.state"], "Awaiting fidelity review", timeout: 45)
        try await value(review.staticTexts["batch.compression.input"], name)
        try await value(batch.staticTexts["batch.activeInput"], "Active input: " + name)
        let source = try XCTUnwrap(files.originals[name])
        try await value(review.staticTexts["batch.compression.originalBytes"], String(source.count))
        let candidate = try await text(review.staticTexts["batch.compression.candidateBytes"])
        let measured = try XCTUnwrap(Int(candidate))
        XCTAssertGreaterThan(measured, 0)
        try await mustExist(review.staticTexts["Image resampling may reduce quality."], "Lossy fidelity disclosure")
        try await mustExist(review.staticTexts["4 × 4 pixels"], "Measured original sample dimensions")
        try await mustExist(review.staticTexts["2 × 2 pixels"], "Measured downsampled candidate dimensions")
        XCTAssertEqual(try files.outputNames(), [], "Neither destination is published before acceptance")
        try files.checkOriginals()
        return measured
    }

    private func clickBatchScrollControl(_ control: XCUIElement, in batch: XCUIElement,
                                         _ message: String) async throws {
        try await mustExist(control, message)
        if !control.isHittable {
            let scroll = batch.scrollViews.firstMatch
            try await mustExist(scroll, "Batch scroll view")
            for _ in 0..<8 {
                if control.isHittable { break }
                scroll.scroll(byDeltaX: 0, deltaY: control.frame.midY < scroll.frame.midY ? 240 : -240)
            }
        }
        try await click(control, message)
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
        try await select("A4", from: preview.descendants(matching: .any)["print.paper"], in: app)
        try await select("Landscape", from: preview.descendants(matching: .any)["print.orientation"], in: app)
        try await select("2", from: preview.descendants(matching: .any)["print.pagesPerSheet"], in: app)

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
        try await select(name, from: panel.descendants(matching: .any)["batch.operation"], in: app)
    }

    private func selectBatchCompressionPreset(_ name: String, in panel: XCUIElement, app: XCUIApplication) async throws {
        try await select(name, from: panel.descendants(matching: .any)["batch.compression.preset"], in: app)
    }

    private func addBatchInputs(_ names: [String], files: T082OwnedFiles,
                                batch: XCUIElement, app: XCUIApplication) async throws {
        for name in names {
            try await click(batch.buttons["Add Files…"], "Explicit input selection: \(name)")
            try await chooseInput(files.url(name), in: app)
        }
        let inputs = batch.descendants(matching: .any)["batch.inputs"]
        let rows = inputs.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "batch.input."))
        try await wait("All selected inputs appear") { rows.count == names.count }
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
            try await Task.sleep(for: .milliseconds(50))
        } while clock.now < deadline
        XCTFail(message)
        throw Gate.observation
    }

    private func fixture(_ make: () throws -> [String: Data]) throws -> T082OwnedFiles {
        let files = try T082OwnedFiles.make(try make())
        addTeardownBlock { try files.finish() }
        return files
    }

    private func lossyBatchFiles(_ names: [String]) throws -> T082OwnedFiles {
        // Match the hosted BatchCoordinatorTests fixture: one full-page opaque
        // DeviceGray image, raw 8-bit samples and a classic xref.
        let samples = Data([16, 48, 176, 208, 16, 48, 176, 208, 16, 48, 176, 208, 16, 48, 176, 208])
        let program = Data("q 4 0 0 4 0 0 cm /Im0 Do Q\n".utf8)
        let objects = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Count 1 /Kids [3 0 R] >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 4 4] /Resources << /XObject << /Im0 5 0 R >> >> /Contents 4 0 R >>".utf8),
            Data("<< /Length \(program.count)  >>\nstream\n".utf8) + program + Data("\nendstream".utf8),
            Data("<< /Length \(samples.count) /Type /XObject /Subtype /Image /Width 4 /Height 4 /ColorSpace /DeviceGray /BitsPerComponent 8 >>\nstream\n".utf8)
                + samples + Data("\nendstream".utf8),
            Data("<< /Title (Image title) >>".utf8)
        ]
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(Data("\(index + 1) 0 obj\n".utf8))
            pdf.append(object)
            pdf.append(Data("\nendobj\n".utf8))
        }
        let xref = pdf.count
        pdf.append(Data("xref\n0 7\n0000000000 65535 f \n".utf8))
        for offset in offsets {
            pdf.append(Data(String(format: "%010d 00000 n \n", offset).utf8))
        }
        pdf.append(Data("trailer\n<< /Size 7 /Root 1 0 R /Info 6 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return try fixture { Dictionary(uniqueKeysWithValues: names.map { ($0, pdf) }) }
    }

    private func ocrScanPDF() throws -> Data {
        // Same raster size, font, and controlled en-US page as the native conversion OCR fixture.
        let bytes = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: bytes as CFMutableData))
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
        let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let attributes = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 16, nil),
                          kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
        let phrases = (0..<20).map { String(format: "Amber marker %02d", $0) }
        for lines in [phrases, ["Unselected scan 271828"]] {
            let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8,
                bytesPerRow: 4896, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            bitmap.setFillColor(gray: 1, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
            bitmap.scaleBy(x: 2, y: 2)
            for (index, phrase) in lines.enumerated() {
                bitmap.textPosition = CGPoint(x: 100, y: 700 - index * 24)
                let text = try XCTUnwrap(CFAttributedStringCreate(nil, phrase as CFString, attributes))
                CTLineDraw(CTLineCreateWithAttributedString(text), bitmap)
            }
            pdf.beginPDFPage(nil)
            pdf.draw(try XCTUnwrap(bitmap.makeImage()), in: media)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let data = bytes as Data
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(document.pageCount, 2)
        for index in 0..<2 {
            XCTAssertTrue(try XCTUnwrap(document.page(at: index)).string?.isEmpty != false)
        }
        return data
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
