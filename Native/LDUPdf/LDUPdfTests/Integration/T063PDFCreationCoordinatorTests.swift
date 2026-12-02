import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import XCTest
@testable import LDUPdf

/// Hosted tests: the coordinator uses DocumentWorkerClient and OutputPublisher.
@MainActor
final class T063PDFCreationCoordinatorTests: XCTestCase {
    func testSignedStandaloneBlankAndEachExplicitPaste() async throws {
        try await withFixture { fixture in
            for (index, input) in try Self.standaloneInputs().enumerated() {
                let destination = fixture.destination("standalone-\(index).pdf")
                let result = try await fixture.coordinator.create([input], combination: .combined,
                    destinations: [destination], review: { _ in true })
                XCTAssertNil(result.failure)
                XCTAssertEqual(result.published.count, 1)
                let document = try fixture.readPDF(destination, receipt: XCTUnwrap(result.published.first))
                try Self.checkStandalone(document, index: index)
            }
        }
    }

    func testSignedSourceLessCombinedAndSeparate() async throws {
        try await withFixture { fixture in
            let inputs = try Self.standaloneInputs()
            let combined = fixture.destination("standalone-combined.pdf")
            let group = try await fixture.coordinator.create(inputs, combination: .combined,
                destinations: [combined], review: { _ in true })
            XCTAssertNil(group.failure)
            let receipt = try XCTUnwrap(group.published.first)
            XCTAssertEqual(receipt.candidate.pageCounts, [1, 1, 1, 2])
            let document = try fixture.readPDF(combined, receipt: receipt)
            XCTAssertEqual(document.pageCount, 5)
            XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox).width, 144)
            XCTAssertTrue(document.page(at: 1)?.string?.contains("Standalone paste") == true)
            XCTAssertEqual(document.page(at: 2)?.bounds(for: .mediaBox).width, 3)
            XCTAssertEqual(document.page(at: 3)?.bounds(for: .mediaBox).width, 120)
            XCTAssertEqual(document.page(at: 4)?.bounds(for: .mediaBox).width, 220)

            let destinations = inputs.indices.map { fixture.destination("standalone-separate-\($0).pdf") }
            let separate = try await fixture.coordinator.create(inputs, combination: .separate,
                destinations: destinations, review: { _ in true })
            XCTAssertNil(separate.failure)
            XCTAssertEqual(separate.published.map(\.destinationID), destinations.map(\.id))
            for (index, published) in separate.published.enumerated() {
                try Self.checkStandalone(fixture.readPDF(destinations[index], receipt: published), index: index)
            }
        }
    }

    func testSignedSourceLessSameDestinationRefused() async throws {
        try await withFixture { fixture in
            let destination = fixture.destination("exclusive.pdf")
            let url = try XCTUnwrap(destination.selectedURL)
            let input = PDFCreationCoordinator.Input.blank(width: 144, height: 216)
            let first = try await fixture.coordinator.create([input], combination: .combined,
                destinations: [destination], review: { _ in true })
            XCTAssertNil(first.failure)
            _ = try fixture.readPDF(destination, receipt: XCTUnwrap(first.published.first))
            let original = try Data(contentsOf: url)
            await assertRefusal(.nameCollision) {
                _ = try await fixture.coordinator.create([.paste(.text, Data("Second".utf8))],
                    combination: .combined, destinations: [fixture.destination("exclusive.pdf")], review: { _ in true })
            }
            XCTAssertEqual(try Data(contentsOf: url), original)

            let fresh = fixture.destination("prefix.pdf")
            let separate = try await fixture.coordinator.create([input, .paste(.text, Data("Second".utf8))],
                combination: .separate, destinations: [fresh, destination], review: { _ in true })
            XCTAssertEqual(separate.published.map(\.destinationID), [fresh.id])
            XCTAssertEqual(separate.failedDestinationID, destination.id)
            XCTAssertEqual(separate.failure?.code, .nameCollision)
            try Self.checkStandalone(fixture.readPDF(fresh, receipt: XCTUnwrap(separate.published.first)), index: 0)
            XCTAssertEqual(try Data(contentsOf: url), original)
        }
    }

    func testSignedHTMLUsesOnlyExactExplicitImageBinding() async throws {
        try await withFixture { fixture in
            let html = Data(#"<html><body><p>Bound image</p><img src="images/swatch.png"></body></html>"#.utf8)
            let canvas = try Self.bitmap(width: 24, height: 12)
            canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: 24, height: 12))
            let png = try Self.encodeImage(XCTUnwrap(canvas.makeImage()), type: "public.png")
            let markup = try fixture.select(html, name: "bound.html")
            let asset = try fixture.select(png, name: "chosen.png")
            // This existing sibling is not part of the selection.
            let folder = fixture.root.appendingPathComponent("images", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Self.redPNG().write(to: folder.appendingPathComponent("swatch.png"))
            let destination = fixture.destination("bound.pdf")
            let refusedBindings: [[String: FileAccessSelection]] = [[:], ["Images/swatch.png": asset]]
            for bindings in refusedBindings {
                await assertRefusal(.unsupportedContent) {
                    _ = try await fixture.coordinator.create(
                        [.selected(.init(selection: markup, format: .html, htmlImages: bindings))],
                        combination: .combined, destinations: [destination], review: { _ in true })
                }
                XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(destination.selectedURL).path))
            }
            let result = try await fixture.coordinator.create(
                [.selected(.init(selection: markup, format: .html, htmlImages: ["images/swatch.png": asset]))],
                combination: .combined, destinations: [destination], review: { _ in true })
            XCTAssertNil(result.failure)
            let document = try fixture.readPDF(destination, receipt: XCTUnwrap(result.published.first))
            XCTAssertTrue(document.string?.contains("Bound image") == true)
            try Self.assertRedPaint(in: XCTUnwrap(document.page(at: 0)))
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(markup.selectedURL)), html)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(asset.selectedURL)), png)
        }
    }

    func testSignedSelectedJPEGAndExplicitTIFFAndGIFFrames() async throws {
        try await withFixture { fixture in
            let source = try XCTUnwrap(CGImageSourceCreateWithData(Self.redPNG() as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            let formats: [(ConversionFormat, String, String)] = [
                (.jpeg, "jpg", "public.jpeg"), (.tiff, "tiff", "public.tiff"), (.gif, "gif", "com.compuserve.gif")
            ]
            for (format, suffix, type) in formats {
                let bytes = try Self.encodeImage(image, type: type)
                let selection = try fixture.select(bytes, name: "raster.\(suffix)")
                let destination = fixture.destination("raster-\(suffix).pdf")
                let result = try await fixture.coordinator.create(
                    [.selected(.init(selection: selection, format: format, frames: [0]))],
                    combination: .combined, destinations: [destination], review: { _ in true })
                XCTAssertNil(result.failure)
                let document = try fixture.readPDF(destination, receipt: XCTUnwrap(result.published.first))
                XCTAssertEqual(document.pageCount, 1)
                let page = try XCTUnwrap(document.page(at: 0))
                XCTAssertEqual(page.bounds(for: .mediaBox).size, CGSize(width: 3, height: 2))
                try Self.assertRedPaint(in: page)
                XCTAssertEqual(try Data(contentsOf: XCTUnwrap(selection.selectedURL)), bytes)
            }
        }
    }

    private static func standaloneInputs() throws -> [PDFCreationCoordinator.Input] {
        let text = Data("Standalone paste".utf8)
        let png = try redPNG()
        let pdf = orderedPDF()
        attach(text, name: "standalone-paste.txt")
        attach(png, name: "standalone-paste.png")
        attach(pdf, name: "standalone-paste.pdf")
        return [.blank(width: 144, height: 216), .paste(.text, text), .paste(.image, png), .paste(.pdf, pdf)]
    }

    private static func checkStandalone(_ document: PDFDocument, index: Int) throws {
        XCTAssertEqual(document.pageCount, index == 3 ? 2 : 1)
        let page = try XCTUnwrap(document.page(at: 0))
        switch index {
        case 0:
            XCTAssertEqual(page.bounds(for: .mediaBox).size, CGSize(width: 144, height: 216))
            XCTAssertTrue(page.string?.isEmpty ?? true)
        case 1:
            XCTAssertTrue(page.string?.contains("Standalone paste") == true)
        case 2:
            XCTAssertEqual(page.bounds(for: .mediaBox).size, CGSize(width: 3, height: 2))
            try assertRedPaint(in: page)
        case 3:
            XCTAssertEqual(page.bounds(for: .mediaBox).width, 120)
            XCTAssertEqual(document.page(at: 1)?.bounds(for: .mediaBox).width, 220)
        default: XCTFail("Unexpected fixture index")
        }
    }

    private static func redPNG() throws -> Data {
        try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAAXNSR0IArs4c6QAAABBJREFUeJxj+M/AAEEMcBYAQdIF+4fwuUgAAAAASUVORK5CYII="))
    }

    private static func encodeImage(_ image: CGImage, type: String) throws -> Data {
        let bytes = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, type as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return bytes as Data
    }

    private static func bitmap(width: Int, height: Int) throws -> CGContext {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        return try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
    }

    private static func assertRedPaint(in page: PDFPage) throws {
        let ref = try XCTUnwrap(page.pageRef)
        let box = page.bounds(for: .mediaBox)
        let width = Int(box.width.rounded(.up)), height = Int(box.height.rounded(.up))
        let canvas = try bitmap(width: width, height: height)
        canvas.drawPDFPage(ref)
        let pixels = try XCTUnwrap(canvas.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertTrue((0..<(width * height)).contains { index in
            let pixel = index * 4
            return pixels[pixel] > 200 && pixels[pixel + 1] < 50 && pixels[pixel + 2] < 50 && pixels[pixel + 3] > 200
        })
    }

    func testCancellationDuringCreationTransferDrainsBeforeReporting() async throws {
        try await withFixture { fixture in
            let destination = fixture.destination("cancelled-transfer.pdf")
            var job: Task<PDFCreationCoordinator.Outcome, any Error>?
            fixture.client.armFoundationForQualification(.readerColorTokenLoss)
            fixture.client.pauseNextFoundationArmForQualification {
                job?.cancel()
                await Task.yield()
            }
            let active = Task { @MainActor in
                try await fixture.coordinator.create([.blank(width: 144, height: 216)], combination: .combined,
                    destinations: [destination], review: { _ in XCTFail("Cancelled job reached review"); return false })
            }
            job = active
            await assertRefusal(.cancelled) { _ = try await active.value }
            XCTAssertTrue(fixture.client.foundationDrained)
            XCTAssertNotNil(fixture.client.lastFoundationObservationForQualification)
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(destination.selectedURL).path))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), [])
        }
    }

    #if DEBUG
    func testSignedInFlightCreateCancellationSignalsWorkerAndDrains() async throws {
        try await checkInFlightCreateCancellation(removeAcknowledgement: false)
    }

    func testSignedInFlightCreateCancellationWithoutAcknowledgementRetainsStage() async throws {
        try await checkInFlightCreateCancellation(removeAcknowledgement: true)
    }

    private func checkInFlightCreateCancellation(removeAcknowledgement: Bool) async throws {
        try await withFixture { fixture in
            let client = fixture.client
            let destination = fixture.destination("cancelled-in-flight.pdf")
            let output = try XCTUnwrap(destination.selectedURL)
            var realReply: FoundationStageReply?
            client.alterNextFoundationReplyForQualification { bytes in
                let reply = try JSONDecoder().decode(FoundationStageReply.self, from: bytes)
                realReply = reply
                guard removeAcknowledgement, reply.error?.code == .cancelled else { return bytes }
                var document = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                XCTAssertNotNil(document.removeValue(forKey: "cleanup"))
                return try JSONSerialization.data(withJSONObject: document)
            }
            client.armFoundationForQualification(.afterWrite)
            let job = Task {
                try await fixture.coordinator.create([.blank(width: 144, height: 216)], combination: .combined,
                    destinations: [destination], requireReview: true, review: { _ in
                        XCTFail("Cancelled in-flight Create reached review")
                        return false
                    })
            }

            let clock = ContinuousClock()
            let holdDeadline = clock.now.advanced(by: .seconds(5))
            var held: FoundationQualificationObservation?
            while clock.now < holdDeadline, held == nil, realReply == nil {
                if let id = client.activePDFCreationOperationForQualification,
                   let observation = try? await client.controlFoundationForQualification(id, action: "observe"),
                   observation.phase == .writeHeld {
                    held = observation
                } else {
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }

            if let held {
                XCTAssertEqual(client.activePDFCreationOperationForQualification, held.operationID)
                XCTAssertTrue(held.wrote)
                XCTAssertFalse(held.cleanupComplete)
                XCTAssertEqual(held.cancellationRequested, false)
                XCTAssertFalse(client.foundationDrained)
                XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            } else {
                XCTFail("Create never reached the worker afterWrite hold")
            }

            // Only the ordinary Task cancellation path may signal the held worker.
            job.cancel()
            let replyDeadline = clock.now.advanced(by: .seconds(5))
            while held != nil, realReply == nil, client.activePDFCreationOperationForQualification != nil,
                  clock.now < replyDeadline {
                try? await Task.sleep(for: .milliseconds(10))
            }
            let repliedWithoutRelease = held != nil && realReply != nil
            if !repliedWithoutRelease {
                if held != nil { XCTFail("Cancelled Create did not return its real worker reply before DEBUG release") }
                if let id = client.activePDFCreationOperationForQualification,
                   let token = client.deadlineTokenForQualification(id),
                   (try? await client.controlFoundationForQualification(id, action: "release")) == nil {
                    client.expireHostDeadlineForQualification(id, token: token)
                }
            }
            let result = await job.result
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            guard repliedWithoutRelease else {
                if held != nil, realReply?.error == nil, realReply?.cleanup != nil {
                    await assertRefusal(.cancelled) { _ = try result.get() }
                    XCTAssertTrue(client.foundationDrained)
                    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path), [])
                }
                return
            }

            let operation = try XCTUnwrap(held?.operationID)
            let reply = try XCTUnwrap(realReply)
            XCTAssertEqual(reply.operationID, operation)
            XCTAssertEqual(reply.error?.code, .cancelled)
            XCTAssertNil(reply.stage)
            let acknowledgement = try XCTUnwrap(reply.cleanup)
            XCTAssertEqual(acknowledgement.operationID, operation)
            XCTAssertEqual(acknowledgement.stageID, destination.id)
            XCTAssertEqual(acknowledgement.received, 1)
            XCTAssertEqual(acknowledgement.closed, 1)
            let end = try XCTUnwrap(client.lastFoundationObservationForQualification)
            XCTAssertEqual(end.operationID, operation)
            XCTAssertEqual(end.phase, .finished)
            XCTAssertEqual(end.rollbackAttempts, 1)
            XCTAssertEqual(end.closePasses, 1)
            XCTAssertEqual(end.closedHandles, 1)
            XCTAssertTrue(end.cleanupComplete)

            let entries = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
            if removeAcknowledgement {
                let outcome = try result.get()
                XCTAssertEqual(outcome.failure?.code, .recoveryRequired)
                XCTAssertTrue(outcome.published.isEmpty)
                XCTAssertFalse(client.foundationDrained)
                try await client.recover()
                XCTAssertTrue(client.foundationDrained)
                XCTAssertEqual(entries.count, 1)
                let workspaceName = try XCTUnwrap(entries.first)
                XCTAssertTrue(workspaceName.hasPrefix(".ldupdf-"))
                let retained = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path)
                XCTAssertEqual(retained, entries)
                let stage = fixture.root.appendingPathComponent(workspaceName, isDirectory: true)
                    .appendingPathComponent(PrivateWorkspaceArtifact.candidate.rawValue)
                XCTAssertEqual(try Data(contentsOf: stage), Data())
            } else {
                await assertRefusal(.cancelled) { _ = try result.get() }
                XCTAssertTrue(client.foundationDrained)
                XCTAssertTrue(entries.isEmpty)
            }
        }
    }
    #endif

    func testSignedRepeatedSelectionKeepsEachRange() async throws {
        try await withFixture { fixture in
            let bytes = Self.orderedPDF()
            let selection = try fixture.select(bytes, name: "repeated-source.pdf")
            let inspected = try await fixture.coordinator.inspectPDF(selection)
            let repeated: [PDFCreationCoordinator.Input] = [1, 0, 1].map { index in
                .selected(.init(selection: selection, format: .pdf, pdf: inspected,
                    range: .init(pageIDs: [inspected.manifest.pageIDs[index]])))
            }
            let destination = fixture.destination("repeated-result.pdf")
            let result = try await fixture.coordinator.create(repeated, combination: .combined,
                destinations: [destination], review: { _ in true })
            let pdf = try fixture.readPDF(destination, receipt: XCTUnwrap(result.published.first))
            XCTAssertEqual(pdf.pageCount, 3)
            XCTAssertEqual((0..<3).compactMap { pdf.page(at: $0)?.bounds(for: .mediaBox).width }, [220, 120, 220])
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(selection.selectedURL)), bytes)
        }
    }

    func testSignedCombinedBlankOrderedPDFAndExplicitPaste() async throws {
        try await withFixture { fixture in
            let original = Self.orderedPDF()
            let selected = try fixture.select(original, name: "ordered.pdf")
            let inspected = try await fixture.coordinator.inspectPDF(selected)
            let pdf = PDFCreationCoordinator.Input.selected(.init(selection: selected, format: .pdf, pdf: inspected,
                range: OrderedPageRange(pageIDs: Array(inspected.manifest.pageIDs.reversed()))))
            let destination = fixture.destination("combined.pdf")
            let pasted = Data("Explicit paste".utf8)
            Self.attach(pasted, name: "paste.txt")
            let result = try await fixture.coordinator.create(
                [.blank(width: 144, height: 216), pdf, .paste(.text, pasted)],
                combination: .combined, destinations: [destination], review: { _ in true })
            XCTAssertEqual(result.published.count, 1)
            XCTAssertNil(result.failure)
            let document = try fixture.readPDF(destination, receipt: XCTUnwrap(result.published.first))
            XCTAssertEqual(document.pageCount, 4)
            XCTAssertEqual(document.page(at: 0)?.bounds(for: .mediaBox).width, 144)
            XCTAssertEqual(document.page(at: 1)?.bounds(for: .mediaBox).width, 220)
            XCTAssertEqual(document.page(at: 2)?.bounds(for: .mediaBox).width, 120)
            XCTAssertTrue(document.page(at: 3)?.string?.contains("Explicit paste") == true)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(selected.selectedURL)), original)
        }
    }

    func testSignedSeparateTextAndStaticHTML() async throws {
        try await withFixture { fixture in
            let txt = Data("Selected text".utf8)
            let html = Data("<html><body><p>Selected HTML</p></body></html>".utf8)
            let text = try fixture.select(txt, name: "source.txt")
            let markup = try fixture.select(html, name: "source.html")
            let destinations = [fixture.destination("text.pdf"), fixture.destination("html.pdf")]
            let result = try await fixture.coordinator.create(
                [.selected(.init(selection: text, format: .txt)), .selected(.init(selection: markup, format: .html))],
                combination: .separate, destinations: destinations, review: { _ in true })
            XCTAssertNil(result.failure)
            XCTAssertEqual(result.published.count, 2)
            for (index, expected) in ["Selected text", "Selected HTML"].enumerated() {
                let receipt = try XCTUnwrap(result.published.first { $0.destinationID == destinations[index].id })
                XCTAssertTrue(try fixture.readPDF(destinations[index], receipt: receipt).string?.contains(expected) == true)
            }
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(text.selectedURL)), txt)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(markup.selectedURL)), html)
        }
    }

    func testSignedSeparateCollisionReportsPublishedPrefixAndPreservesDestination() async throws {
        try await withFixture { fixture in
            let a = try fixture.select(Data("First".utf8), name: "first.txt")
            let b = try fixture.select(Data("Second".utf8), name: "second.txt")
            let first = fixture.destination("first.pdf")
            let second = fixture.destination("existing.pdf")
            let sentinel = Data("Existing destination".utf8)
            Self.attach(sentinel, name: "existing-destination")
            try sentinel.write(to: XCTUnwrap(second.selectedURL))
            let result = try await fixture.coordinator.create(
                [.selected(.init(selection: a, format: .txt)), .selected(.init(selection: b, format: .txt))],
                combination: .separate, destinations: [first, second], review: { _ in true })
            XCTAssertEqual(result.failure?.code, .nameCollision)
            XCTAssertEqual(result.published.map(\.destinationID), [first.id])
            XCTAssertTrue(try fixture.readPDF(first, receipt: XCTUnwrap(result.published.first)).string?.contains("First") == true)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(second.selectedURL)), sentinel)
        }
    }

    func testUnsupportedOptionsFidelityAndCancellationLeaveDestinationAbsent() async throws {
        try await withFixture { fixture in
            let source = try fixture.select(Data("Review me".utf8), name: "review.txt")
            let destination = fixture.destination("absent.pdf")
            let input = PDFCreationCoordinator.Input.selected(.init(selection: source, format: .txt))

            let unsupported = PDFCreationCoordinator.Input.selected(.init(selection: source, format: .txt,
                textLayout: .init(encoding: "UTF-8", font: "Helvetica", size: 18, width: 612, height: 792)))
            await assertRefusal(.unsupportedContent) {
                _ = try await fixture.coordinator.create([unsupported], combination: .combined,
                    destinations: [destination], review: { _ in XCTFail("Unsupported option reached review"); return true })
            }
            await assertRefusal(.fidelityRequiresReview) {
                _ = try await fixture.coordinator.create([input], combination: .combined,
                    destinations: [destination], review: { _ in false })
            }
            let job = Task { @MainActor in
                try await fixture.coordinator.create([input], combination: .combined,
                    destinations: [destination], review: { _ in true })
            }
            job.cancel()
            await assertRefusal(.cancelled) { _ = try await job.value }
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(destination.selectedURL).path))
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(source.selectedURL)), Data("Review me".utf8))
        }
    }

    func testSignedCombinedOfficeImportsPreserveSheetAndSlideOrder() async throws {
        try await withFixture { fixture in
            let docx = try Self.wordFixture()
            let xlsx = try ExcelWorkbookWriter.write([[[.text("Sheet alpha")]], [[.text("Sheet beta")]]], check: {})
            let size = CGSize(width: 320, height: 240)
            let box = CGRect(x: 30, y: 30, width: 180, height: 24)
            let black = PresentationAdapter.Color(red: 0, green: 0, blue: 0)
            let pptx = try PresentationSlides.write(["Slide alpha", "Slide beta"].map {
                PresentationAdapter.Slide(size: size, objects: [.text(box, $0, 12, black)])
            }, check: {})
            let word = try fixture.select(docx, name: "source.docx")
            let book = try fixture.select(xlsx, name: "source.xlsx")
            let deck = try fixture.select(pptx, name: "source.pptx")
            let destination = fixture.destination("office.pdf")
            let result = try await fixture.coordinator.create([
                .selected(.init(selection: word, format: .docx)),
                .selected(.init(selection: book, format: .xlsx, sheets: [.init(ordinal: 1, range: "A1:A1")])),
                .selected(.init(selection: deck, format: .pptx, slides: [1, 0]))
            ], combination: .combined, destinations: [destination], review: { review in
                XCTAssertEqual(review.first?.candidate.pageCounts, [1, 1, 2])
                XCTAssertTrue(review.first?.candidate.fidelity.joined().contains { $0.state != .observed } == true)
                return true
            })
            XCTAssertNil(result.failure)
            let pdf = try fixture.readPDF(destination, receipt: XCTUnwrap(result.published.first))
            XCTAssertEqual(pdf.pageCount, 4)
            for (index, text) in ["Word fixture", "Sheet beta", "Slide beta", "Slide alpha"].enumerated() {
                XCTAssertTrue(pdf.page(at: index)?.string?.contains(text) == true)
            }
            for (selection, original) in [(word, docx), (book, xlsx), (deck, pptx)] {
                XCTAssertEqual(try Data(contentsOf: XCTUnwrap(selection.selectedURL)), original)
            }
        }
    }

    func testSignedImageAndPDFPasteWithSelectedRTF() async throws {
        try await withFixture { fixture in
            let png = try XCTUnwrap(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAAXNSR0IArs4c6QAAABBJREFUeJxj+M/AAEEMcBYAQdIF+4fwuUgAAAAASUVORK5CYII="))
            let pdf = Self.orderedPDF()
            let rtf = Data(#"{\rtf1\ansi{\fonttbl{\f0 Helvetica;}}\f0\fs24 Selected RTF}"#.utf8)
            let raster = try fixture.select(png, name: "selected.png")
            let text = try fixture.select(rtf, name: "selected.rtf")
            Self.attach(png, name: "paste.png")
            Self.attach(pdf, name: "paste.pdf")
            let destination = fixture.destination("pasted.pdf")
            let result = try await fixture.coordinator.create([
                .selected(.init(selection: text, format: .rtf)), .paste(.image, png),
                .selected(.init(selection: raster, format: .png)), .paste(.pdf, pdf)
            ], combination: .combined, destinations: [destination], review: { _ in true })
            XCTAssertNil(result.failure)
            let document = try fixture.readPDF(destination, receipt: XCTUnwrap(result.published.first))
            XCTAssertEqual(document.pageCount, 5)
            XCTAssertTrue(document.page(at: 0)?.string?.contains("Selected RTF") == true)
            XCTAssertEqual(document.page(at: 1)?.bounds(for: .mediaBox).size, CGSize(width: 3, height: 2))
            XCTAssertEqual(document.page(at: 2)?.bounds(for: .mediaBox).size, CGSize(width: 3, height: 2))
            for index in [1, 2] {
                let ref = try XCTUnwrap(document.page(at: index)?.pageRef)
                let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
                let bitmap = try XCTUnwrap(CGContext(data: nil, width: 3, height: 2, bitsPerComponent: 8,
                    bytesPerRow: 12, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
                bitmap.drawPDFPage(ref)
                let pixels = try XCTUnwrap(bitmap.data).assumingMemoryBound(to: UInt8.self)
                XCTAssertEqual(Array(UnsafeBufferPointer(start: pixels, count: 24)),
                    Array(repeating: [UInt8(255), 0, 0, 255], count: 6).flatMap { $0 })
            }
            XCTAssertEqual(document.page(at: 3)?.bounds(for: .mediaBox).width, 120)
            XCTAssertEqual(document.page(at: 4)?.bounds(for: .mediaBox).width, 220)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(text.selectedURL)), rtf)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(raster.selectedURL)), png)
        }
    }

    func testSignedCancellationAfterVerificationAndStaleRangeRefusal() async throws {
        try await withFixture { fixture in
            let bytes = Self.orderedPDF()
            let selected = try fixture.select(bytes, name: "original.pdf")
            let inspected = try await fixture.coordinator.inspectPDF(selected)
            let destination = fixture.destination("never.pdf")
            let input = PDFCreationCoordinator.Input.selected(.init(selection: selected, format: .pdf, pdf: inspected))
            let job = Task { @MainActor in
                try await fixture.coordinator.create([input], combination: .combined, destinations: [destination], review: { reports in
                    XCTAssertEqual(reports.first?.candidate.pageCounts, [2])
                    withUnsafeCurrentTask { $0?.cancel() }
                    return true
                })
            }
            await assertRefusal(.cancelled) { _ = try await job.value }
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(destination.selectedURL).path))
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(selected.selectedURL)), bytes)
            let changed = bytes + Data("\n% A subsequent revision\n".utf8)
            try changed.write(to: XCTUnwrap(selected.selectedURL))
            await assertRefusal(.sourceChanged) {
                _ = try await fixture.coordinator.create([input], combination: .combined,
                    destinations: [destination], review: { _ in XCTFail("Stale manifest reached review"); return true })
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(destination.selectedURL).path))
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(selected.selectedURL)), changed)
            XCTAssertTrue(fixture.client.foundationDrained)
            #if DEBUG
            let ownership = try fixture.client.qualificationSnapshot()
            XCTAssertEqual(ownership.ownedHandleCount, 0)
            XCTAssertEqual(ownership.duplicatedHandleCount, ownership.closedHandleCount)
            XCTAssertEqual(ownership.closeFailureCount, 0)
            #endif
        }
    }

    func testSignedSeparatePreparationRefusalPublishesNothing() async throws {
        try await withFixture { fixture in
            let firstBytes = Data("First".utf8)
            let secondBytes = Data("Second".utf8)
            let first = try fixture.select(firstBytes, name: "first.txt")
            let second = try fixture.select(secondBytes, name: "second.txt")
            let destinations = [fixture.destination("one.pdf"), fixture.destination("two.pdf")]
            await assertRefusal(.unsupportedContent) {
                _ = try await fixture.coordinator.create([
                    .selected(.init(selection: first, format: .txt)),
                    .selected(.init(selection: second, format: .txt,
                        textLayout: .init(encoding: "UTF-8", font: "Helvetica", size: 18, width: 612, height: 792)))
                ], combination: .separate, destinations: destinations,
                    review: { _ in XCTFail("Failed preparation reached review"); return true })
            }
            for destination in destinations {
                XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(destination.selectedURL).path))
            }
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(first.selectedURL)), firstBytes)
            XCTAssertEqual(try Data(contentsOf: XCTUnwrap(second.selectedURL)), secondBytes)
            XCTAssertTrue(fixture.client.foundationDrained)
        }
    }

    private static func wordFixture() throws -> Data {
        let body = "<w:p><w:r><w:t>Word fixture</w:t></w:r></w:p><w:sectPr><w:pgSz w:w='7200' w:h='8000'/><w:pgMar w:left='400' w:right='400' w:top='400' w:bottom='400'/></w:sectPr>"
        return try ConversionOOXMLPackage.write([
            "[Content_Types].xml": Data("<Types xmlns='http://schemas.openxmlformats.org/package/2006/content-types'><Default Extension='rels' ContentType='application/vnd.openxmlformats-package.relationships+xml'/><Override PartName='/word/document.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml'/></Types>".utf8),
            "_rels/.rels": Data("<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'><Relationship Id='main' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument' Target='word/document.xml'/></Relationships>".utf8),
            "word/document.xml": Data("<w:document xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'><w:body>\(body)</w:body></w:document>".utf8)
        ])
    }

    private static func attach(_ bytes: Data, name: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "public.data")
        attachment.name = name + "-" + FoundationStageHostIO.hash(bytes)
        attachment.lifetime = .keepAlways
        XCTContext.runActivity(named: name) { $0.add(attachment) }
    }

    private func assertRefusal(_ code: OperationErrorCode, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("Expected refusal") }
        catch { XCTAssertEqual((error as? OperationError)?.code, code) }
    }

    private func withFixture(_ body: (Fixture) async throws -> Void) async throws {
        let tempPath = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        // Foundation may preserve the /var spelling even though it is a symlink.
        let physicalPath = tempPath.hasPrefix("/var/") ? "/private" + tempPath : tempPath
        let root = URL(fileURLWithPath: physicalPath, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let grants = FileGrantStore()
        let client = DocumentWorkerClient()
        defer { client.close() }
        let diagnostics = ReaderPublicationDiagnostics()
        let publisher = OutputPublisher(grants: grants, privateWorkspaceURL: root,
            ioObserver: FileAccessNoopIOObserver(), diagnostics: diagnostics)
        try await body(Fixture(root: root, coordinator: PDFCreationCoordinator(client: client, grants: grants,
            publisher: publisher, privateWorkspaceURL: root, diagnostics: diagnostics), client: client))
    }

    @MainActor private struct Fixture {
        let root: URL
        let coordinator: PDFCreationCoordinator
        let client: DocumentWorkerClient

        func select(_ bytes: Data, name: String) throws -> FileAccessSelection {
            let url = root.appendingPathComponent(name)
            T063PDFCreationCoordinatorTests.attach(bytes, name: name)
            try bytes.write(to: url)
            return .init(id: UUID(), selectedURL: url, role: .sourceRead)
        }

        func destination(_ name: String) -> FileAccessSelection {
            .init(id: UUID(), selectedOutputURL: root.appendingPathComponent(name))
        }

        func readPDF(_ selection: FileAccessSelection, receipt: PDFCreationCoordinator.Published) throws -> PDFDocument {
            let url = try XCTUnwrap(selection.selectedURL)
            let bytes = try Data(contentsOf: url)
            T063PDFCreationCoordinatorTests.attach(bytes, name: url.lastPathComponent)
            XCTAssertEqual(FoundationStageHostIO.hash(bytes), receipt.receipt.outputSHA256)
            XCTAssertEqual(Int64(bytes.count), receipt.receipt.byteCount)
            return try XCTUnwrap(PDFDocument(data: bytes))
        }
    }

    private static func orderedPDF() -> Data {
        let paint = "0 0 0 rg\n10 10 20 20 re f\n"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 120 180] /Resources << >> /Contents 5 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 220 180] /Resources << >> /Contents 5 0 R >>",
            "<< /Length \(paint.utf8.count) >>\nstream\n\(paint)endstream"
        ]
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xref = pdf.count
        pdf.append(contentsOf: "xref\n0 6\n0000000000 65535 f \n".utf8)
        for offset in offsets { pdf.append(contentsOf: String(format: "%010d 00000 n \n", offset).utf8) }
        pdf.append(contentsOf: "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return pdf
    }
}
