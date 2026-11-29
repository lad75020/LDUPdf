#if DEBUG
import CoreFoundation
import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

@MainActor final class RasterRedactionHostedTests: XCTestCase {
    private let markedRegion = PDFRect(x: 12, y: 16, width: 160, height: 22)

    func testT078FixtureOpensThroughProductionReader() async throws {
        try await withT078HostedSource { fixture in
            XCTAssertEqual(fixture.session.pageIDs.count, 2, "Reader Open page count")
            let snapshot = try await fixture.reader.presentationSnapshot(
                session: fixture.session.sessionID, revision: fixture.revision)
            XCTAssertEqual(snapshot.readOnlyData, fixture.bytes, "Reader Open committed bytes")
            XCTAssertEqual(snapshot.contentHash, t078Hash(fixture.bytes), "Reader Open committed hash")
        }
    }

    func testT078PrepareReturnsReviewManifestBoundToCurrentRevisionWithoutSideEffects() async throws {
        try await withT078HostedSource { fixture in
            let before = try workspaceInventory(fixture)
            let command = try prepareCommand(fixture, region: markedRegion)
            let manifest = try await prepare(fixture, command: command)
            XCTAssertEqual(manifest.purpose, .redaction, "Prepare purpose")
            XCTAssertEqual(manifest.baseRevision, RevisionBinding(
                revisionID: fixture.revision, contentHash: t078Hash(fixture.bytes)), "Prepare binding")
            XCTAssertEqual(manifest.pages.map(\.pageID), fixture.session.pageIDs, "Prepare page order")
            XCTAssertEqual(manifest.marks, command.marks, "Prepare marks")
            XCTAssertEqual(manifest.render, command.render, "Prepare render settings")
            let first = try XCTUnwrap(manifest.pages.first, "Prepare marked page")
            let second = try XCTUnwrap(manifest.pages.dropFirst().first, "Prepare unmarked page")
            XCTAssertEqual(first.masks, try first.expectedMasks(for: command.marks, render: command.render),
                           "Prepare mask projection")
            XCTAssertEqual(first.masks, [.init(x: 10, y: 14, width: 164, height: 26,
                                               edgeMarginPixels: 2, fill: .black)], "Prepare literal mask")
            XCTAssertTrue(second.masks.isEmpty, "Prepare unmarked page")
            XCTAssertEqual(Set(manifest.disclosedLosses), Set(RedactionLoss.allCases), "Prepare losses")
            XCTAssertTrue(manifest.originalsAndBackupsRemainUnsanitized, "Prepare original retention warning")
            XCTAssertNoThrow(try manifest.manifestSHA256(), "Prepare manifest digest")
            XCTAssertEqual(try workspaceInventory(fixture), before, "Prepare workspace inventory")
            assertNoOutput(fixture, stage: "Prepare")
            try await assertUnchanged(fixture, stage: "Prepare")
        }
    }

    func testT078ApplyWithConsentPublishesOnlyVerifiedImageOnlyNewCopy() async throws {
        try await withT078HostedSource { fixture in
            let manifest = try await prepare(fixture, command: prepareCommand(fixture, region: markedRegion))
            let request = applyRequest(fixture, digest: try manifest.manifestSHA256())
            assertNoOutput(fixture, stage: "Before Apply")
            let receipt: OutputPublicationReceipt
            do {
                receipt = try await fixture.reader.applyRedactionAndSaveCopy(
                    request, manifest: manifest, destination: fixture.selection)
            } catch let error as OperationError {
                throw T078StageFailure(stage: "Apply with matching consent", code: error.code)
            }
            let bytes = try Data(contentsOf: fixture.destination)
            XCTAssertEqual(receipt.outputSHA256, t078Hash(bytes), "Apply destination hash")
            XCTAssertEqual(receipt.byteCount, Int64(bytes.count), "Apply destination byte count")
            try await assertUnchanged(fixture, stage: "Apply")
            try assertImageOnly(bytes, fixture: fixture, manifest: manifest)
        }
    }

    func testT078ApplyRefusesConsentForAnotherManifestWithoutOutput() async throws {
        try await withT078HostedSource { fixture in
            let manifest = try await prepare(fixture, command: prepareCommand(fixture, region: markedRegion))
            let other = try await prepare(fixture, command: prepareCommand(
                fixture, region: .init(x: 12, y: 15, width: 160, height: 23)), stage: "Prepare second manifest")
            let digest = try other.manifestSHA256()
            XCTAssertNotEqual(digest, try manifest.manifestSHA256(), "Second manifest digest")
            await assertApplyRefusal(fixture, manifest: manifest, digest: digest,
                                     expected: .fidelityRequiresReview, stage: "Apply with another manifest's consent")
            assertNoOutput(fixture, stage: "Apply with another manifest's consent")
            try await assertUnchanged(fixture, stage: "Apply with another manifest's consent")
        }
    }

    // Review M1: passes every host pre-dispatch check (canonical hash, exact masks,
    // fresh digest and consent), so only the worker's regeneration can refuse it.
    func testT078WorkerRefusesTamperedManifestWithFreshDigestAndConsent() async throws {
        try await withT078HostedSource { fixture in
            let manifest = try await prepare(fixture, command: prepareCommand(fixture, region: markedRegion))
            let page = try XCTUnwrap(manifest.pages.first, "Tamper target page")
            let forgedHash = String(repeating: "c", count: 64)
            XCTAssertNotEqual(page.outputImageSHA256, forgedHash, "Tamper calibration")
            let tamperedPage = SanitizedRasterPageManifest(pageID: page.pageID, sourceGeometry: page.sourceGeometry,
                outputWidthPoints: page.outputWidthPoints, outputHeightPoints: page.outputHeightPoints,
                pixelWidth: page.pixelWidth, pixelHeight: page.pixelHeight, masks: page.masks,
                outputImageSHA256: forgedHash)
            let tampered = SanitizedRasterManifest(schemaVersion: manifest.schemaVersion, operationID: manifest.operationID,
                baseRevision: manifest.baseRevision, purpose: manifest.purpose, marks: manifest.marks,
                render: manifest.render, pages: [tamperedPage] + manifest.pages.dropFirst(),
                allowedOutputObjectClasses: manifest.allowedOutputObjectClasses, disclosedLosses: manifest.disclosedLosses,
                originalsAndBackupsRemainUnsanitized: manifest.originalsAndBackupsRemainUnsanitized)
            let digest = try tampered.manifestSHA256()
            XCTAssertNotEqual(digest, try manifest.manifestSHA256(), "Tampered digest differs")
            await assertApplyRefusal(fixture, manifest: tampered, digest: digest,
                                     expected: .fidelityRequiresReview, stage: "Apply with tampered image hash")
            assertNoOutput(fixture, stage: "Apply with tampered image hash")
            try await assertUnchanged(fixture, stage: "Apply with tampered image hash")
        }
    }

    func testT078PrepareRefusesDPI300OutsideQualifiedProfile() async throws {
        try await withT078HostedSource { fixture in
            let page = try XCTUnwrap(fixture.session.pageIDs.first, "DPI 300 target page")
            let command = RedactionPrepareCommand(revisionID: fixture.revision, marks: [
                .init(markID: UUID(), pageID: page, target: .region(markedRegion))
            ], render: .init(dpi: 300, edgeMarginPixels: 2))
            do {
                _ = try await prepare(fixture, command: command, stage: "Prepare at 300 DPI")
                XCTFail("Prepare at 300 DPI exceeded the qualified profile")
            } catch let failure as T078StageFailure {
                XCTAssertEqual(failure.code, .unsupportedContent, "Prepare at 300 DPI refusal")
            }
            assertNoOutput(fixture, stage: "Prepare at 300 DPI")
            try await assertUnchanged(fixture, stage: "Prepare at 300 DPI")
        }
    }

    func testT078ApplyRefusesForgedBaseHashBeforeDispatch() async throws {
        try await withT078HostedSource { fixture in
            let manifest = try await prepare(fixture, command: prepareCommand(fixture, region: markedRegion))
            let wrongHash = t078Hash(Data("T078 forged binding".utf8))
            XCTAssertNotEqual(wrongHash, t078Hash(fixture.bytes), "Forged binding calibration")
            let forged = SanitizedRasterManifest(schemaVersion: manifest.schemaVersion, operationID: manifest.operationID,
                baseRevision: .init(revisionID: manifest.baseRevision.revisionID, contentHash: wrongHash),
                purpose: manifest.purpose, marks: manifest.marks, render: manifest.render, pages: manifest.pages,
                allowedOutputObjectClasses: manifest.allowedOutputObjectClasses, disclosedLosses: manifest.disclosedLosses,
                originalsAndBackupsRemainUnsanitized: manifest.originalsAndBackupsRemainUnsanitized)
            await assertApplyRefusal(fixture, manifest: forged, digest: try forged.manifestSHA256(),
                                     expected: .revisionConflict, stage: "Apply with forged base hash")
            assertNoOutput(fixture, stage: "Apply with forged base hash")
            try await assertUnchanged(fixture, stage: "Apply with forged base hash")
        }
    }

    func testT078ApplyRefusesExistingDestinationAndPreservesIt() async throws {
        try await withT078HostedSource { fixture in
            let manifest = try await prepare(fixture, command: prepareCommand(fixture, region: markedRegion))
            let sentinel = Data("T078 existing destination".utf8)
            try sentinel.write(to: fixture.destination, options: .withoutOverwriting)
            let directory = fixture.destination.deletingLastPathComponent()
            let before = try FileManager.default.subpathsOfDirectory(atPath: directory.path).sorted()
            await assertApplyRefusal(fixture, manifest: manifest, digest: try manifest.manifestSHA256(),
                                     expected: .nameCollision, stage: "Apply with occupied destination")
            XCTAssertEqual(try Data(contentsOf: fixture.destination), sentinel, "Apply collision destination bytes")
            XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: directory.path).sorted(),
                           before, "Apply collision left extra files")
            try await assertUnchanged(fixture, stage: "Apply collision")
        }
    }

    func testT078LegacyDispatchStillRefusesRedactCommands() async throws {
        try await withT078HostedSource { fixture in
            let before = try workspaceInventory(fixture)
            // A well-formed digest and consent exercise the legacy command gate
            // without depending on either hosted redaction entry point.
            let request = applyRequest(fixture, digest: t078Hash(fixture.bytes))
            do {
                _ = try await fixture.reader.perform(request, input: .save(fixture.selection))
                XCTFail("Legacy Redact.apply accepted the save input")
            } catch let error as OperationError {
                XCTAssertEqual(error.code, .unsupportedContent, "Legacy Redact.apply refusal")
            }
            assertNoOutput(fixture, stage: "Legacy Redact.apply")
            XCTAssertEqual(try workspaceInventory(fixture), before, "Legacy Redact.apply workspace inventory")
            try await assertUnchanged(fixture, stage: "Legacy Redact.apply")
        }
    }

    private struct T078HostedSource {
        let reader: ReaderDocumentService
        let session: DocumentSession
        let revision: RevisionID
        let source: URL
        let bytes: Data
        let destination: URL
        let selection: FileAccessSelection
    }

    private nonisolated struct T078StageFailure: Error, CustomStringConvertible {
        let stage: String
        let code: OperationErrorCode

        var description: String { "\(stage) refused with \(code)" }
    }

    private func withT078HostedSource(
        _ operation: @MainActor (T078HostedSource) async throws -> Void
    ) async throws {
        let root = try physicalTestTemporaryDirectory()
            .appendingPathComponent("T078-hosted-raster-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        var safeToRemove = true
        defer {
            if safeToRemove { try? FileManager.default.removeItem(at: root) }
        }
        let workspace = root.appendingPathComponent("private", isDirectory: true)
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace), workspaceURL: workspace,
                                               client: DocumentWorkerClient())
        safeToRemove = false
        do {
            let source = root.appendingPathComponent("source.pdf")
            let destination = root.appendingPathComponent("redacted.pdf")
            let bytes = t078SourcePDF()
            try bytes.write(to: source, options: .withoutOverwriting)
            let session: DocumentSession
            do {
                session = try await reader.open(.init(id: UUID(), selectedURL: source, role: .sourceRead))
            } catch let error as OperationError {
                throw T078StageFailure(stage: "Reader Open", code: error.code)
            }
            let revision = try XCTUnwrap(session.currentRevisionID, "Reader Open current revision")
            try await operation(.init(reader: reader, session: session, revision: revision, source: source,
                                      bytes: bytes, destination: destination,
                                      selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite)))
        } catch {
            do {
                try await reader.finish()
                safeToRemove = true
            } catch {
                XCTFail("Hosted fixture teardown failed: \(error)")
            }
            throw error
        }
        try await reader.finish()
        safeToRemove = true
    }

    private func prepareCommand(_ fixture: T078HostedSource, region: PDFRect) throws -> RedactionPrepareCommand {
        let page = try XCTUnwrap(fixture.session.pageIDs.first, "Prepare requires an opened first page")
        return .init(revisionID: fixture.revision, marks: [
            .init(markID: UUID(), pageID: page, target: .region(region))
        ], render: .init(dpi: 72, edgeMarginPixels: 2))
    }

    private func prepare(_ fixture: T078HostedSource, command: RedactionPrepareCommand,
                         stage: String = "Prepare") async throws -> SanitizedRasterManifest {
        let request = OperationRequest(operationID: UUID(), sessionID: fixture.session.sessionID,
            expectedRevisionID: fixture.revision, command: .redact(command: .prepare(command)), idempotencyKey: UUID())
        do {
            return try await fixture.reader.prepareRedaction(request)
        } catch let error as OperationError {
            throw T078StageFailure(stage: stage, code: error.code)
        }
    }

    private func applyRequest(_ fixture: T078HostedSource, digest: String) -> OperationRequest {
        let consent = RedactionLossConsent(manifestSHA256: digest, acknowledgedLosses: RedactionLoss.allCases,
                                           originalsAndBackupsRemainUnsanitized: true)
        return .init(operationID: UUID(), sessionID: fixture.session.sessionID, expectedRevisionID: fixture.revision,
            command: .redact(command: .apply(.init(revisionID: fixture.revision, manifestSHA256: digest,
                                                   consent: consent))), idempotencyKey: UUID())
    }

    private func assertApplyRefusal(_ fixture: T078HostedSource, manifest: SanitizedRasterManifest,
                                    digest: String, expected: OperationErrorCode, stage: String) async {
        do {
            _ = try await fixture.reader.applyRedactionAndSaveCopy(
                applyRequest(fixture, digest: digest), manifest: manifest, destination: fixture.selection)
            XCTFail("\(stage) unexpectedly published")
        } catch let error as OperationError {
            XCTAssertEqual(error.code, expected, "\(stage) refusal")
        } catch {
            XCTFail("\(stage) failed with unexpected error \(error)")
        }
    }

    private func workspaceInventory(_ fixture: T078HostedSource) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: fixture.reader.workspaceURL.path).sorted()
    }

    private func assertNoOutput(_ fixture: T078HostedSource, stage: String) {
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.destination.path), "\(stage) destination exists")
    }

    private func assertUnchanged(_ fixture: T078HostedSource, stage: String) async throws {
        let current = try await fixture.reader.snapshot(session: fixture.session.sessionID)
        XCTAssertEqual(current, fixture.session, "\(stage) changed the session")
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes, "\(stage) changed the source")
        XCTAssertNil(fixture.reader.publicationRequiringInspection, "\(stage) left uncertain publication")
    }

    private func assertImageOnly(_ bytes: Data, fixture: T078HostedSource,
                                 manifest: SanitizedRasterManifest) throws {
        let platform = try XCTUnwrap(PDFDocument(data: bytes), "Apply PDFKit readback")
        let document = try t078CGDocument(bytes)
        XCTAssertEqual(platform.pageCount, fixture.session.pageIDs.count, "Apply PDFKit page count")
        XCTAssertEqual(document.numberOfPages, fixture.session.pageIDs.count, "Apply CoreGraphics page count")
        for canary in [t078InsideCanary, t078OutsideCanary, t078SecondPageCanary] {
            XCTAssertFalse((platform.string ?? "").contains(canary), "Apply extracted \(canary)")
            XCTAssertNil(bytes.range(of: Data(canary.utf8)), "Apply retained raw \(canary)")
        }
        let catalog = try XCTUnwrap(document.catalog, "Apply catalog")
        XCTAssertTrue(document.info == nil, "Apply retained trailer /Info")
        for key in ["Info", "AcroForm", "Outlines", "Names", "OCProperties", "Metadata"] {
            var value: CGPDFObjectRef?
            XCTAssertFalse(CGPDFDictionaryGetObject(catalog, key, &value), "Apply retained catalog /\(key)")
        }
        for index in 1...fixture.session.pageIDs.count {
            let page = try XCTUnwrap(document.page(at: index), "Apply readback page \(index)")
            try assertSingleImage(page, index: index)
        }

        let page = try XCTUnwrap(document.page(at: 1), "Apply masked page")
        let raster = try t078Raster(page, dpi: manifest.render.dpi)
        let background = manifest.render.background
        let fill = manifest.render.fill
        let first = try XCTUnwrap(manifest.pages.first, "Apply reviewed masks")
        XCTAssertFalse(first.masks.isEmpty, "Apply requires at least one reviewed mask")
        for mask in first.masks {
            guard mask.x >= 0, mask.y >= 0, mask.width > 0, mask.height > 0,
                  mask.x < raster.width, mask.y < raster.height,
                  mask.width <= raster.width - mask.x, mask.height <= raster.height - mask.y else {
                XCTFail("Apply reviewed mask falls outside rendered page")
                continue
            }
            let filled = (mask.y..<(mask.y + mask.height)).allSatisfy { y in
                (mask.x..<(mask.x + mask.width)).allSatisfy { x in raster.pixel(x: x, y: y) == fill }
            }
            XCTAssertTrue(filled, "Apply rendered mask at (\(mask.x), \(mask.y)) differs from reviewed fill")
        }

        let source = try t078CGDocument(fixture.bytes)
        let sourcePage = try XCTUnwrap(source.page(at: 1), "Apply source pixel calibration")
        let sourceRaster = try t078Raster(sourcePage, dpi: manifest.render.dpi)
        XCTAssertEqual(raster.width, sourceRaster.width, "Apply rendered page width")
        XCTAssertEqual(raster.height, sourceRaster.height, "Apply rendered page height")
        // These PDF-space bounds surround the first glyph of the outside canary.
        // Bitmap rows and manifest masks are indexed from the top of the page.
        let scale = manifest.render.dpi / 72
        let columns = Int(16 * scale)..<Int(28 * scale)
        let rows = Int(60 * scale)..<Int(76 * scale)
        let glyphPixel = rows.lazy.compactMap { y in
            columns.first { x in sourceRaster.pixel(x: x, y: y) == .black }.map { (x: $0, y: y) }
        }.first
        let sample = try XCTUnwrap(glyphPixel, "Apply outside-canary source glyph calibration")
        if sample.x < raster.width, sample.y < raster.height {
            XCTAssertNotEqual(raster.pixel(x: sample.x, y: sample.y), background, "Apply lost outside-canary pixel")
        }
        let second = try XCTUnwrap(document.page(at: 2), "Apply unmarked page")
        let secondRaster = try t078Raster(second, dpi: manifest.render.dpi)
        XCTAssertTrue(stride(from: 0, to: secondRaster.rgba.count, by: 4).contains { offset in
            secondRaster.rgba[offset] != background.red || secondRaster.rgba[offset + 1] != background.green ||
                secondRaster.rgba[offset + 2] != background.blue
        }, "Apply blanked the unmarked page")
    }

    private func assertSingleImage(_ page: CGPDFPage, index: Int) throws {
        let dictionary = try XCTUnwrap(page.dictionary, "Apply page \(index) dictionary")
        var annotations: CGPDFObjectRef?
        XCTAssertFalse(CGPDFDictionaryGetObject(dictionary, "Annots", &annotations), "Apply page \(index) annotations")
        var resources: CGPDFDictionaryRef?
        var xObjects: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), "Apply page \(index) resources")
        let resourceDictionary = try XCTUnwrap(resources, "Apply page \(index) resource dictionary")
        XCTAssertEqual(CGPDFDictionaryGetCount(resourceDictionary), 1, "Apply page \(index) resource count")
        XCTAssertTrue(CGPDFDictionaryGetDictionary(resourceDictionary, "XObject", &xObjects), "Apply page \(index) XObjects")
        let images = try XCTUnwrap(xObjects, "Apply page \(index) XObject dictionary")
        XCTAssertEqual(CGPDFDictionaryGetCount(images), 1, "Apply page \(index) XObject count")
        var imageCount = 0
        withUnsafeMutablePointer(to: &imageCount) { count in
            CGPDFDictionaryApplyFunction(images, { _, object, context in
                var stream: CGPDFStreamRef?
                var subtype: UnsafePointer<CChar>?
                if CGPDFObjectGetValue(object, .stream, &stream), let stream,
                   let fields = CGPDFStreamGetDictionary(stream),
                   CGPDFDictionaryGetName(fields, "Subtype", &subtype), let subtype,
                   String(cString: subtype) == "Image" {
                    context?.assumingMemoryBound(to: Int.self).pointee += 1
                }
            }, count)
        }
        XCTAssertEqual(imageCount, 1, "Apply page \(index) image stream count")
    }

    private func t078CGDocument(_ bytes: Data) throws -> CGPDFDocument {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData), "CoreGraphics PDF data provider")
        return try XCTUnwrap(CGPDFDocument(provider), "CoreGraphics PDF readback")
    }

    private struct T078Raster {
        let width: Int
        let height: Int
        let rgba: [UInt8]

        func pixel(x: Int, y: Int) -> SanitizedRasterRGB8 {
            let offset = (y * width + x) * 4
            return .init(red: rgba[offset], green: rgba[offset + 1], blue: rgba[offset + 2])
        }
    }

    private func t078Raster(_ page: CGPDFPage, dpi: Double) throws -> T078Raster {
        let crop = page.getBoxRect(.cropBox)
        // Both the fixture and the qualified derivative use integral, unrotated pages.
        let extent = CGRect(x: 0, y: 0, width: 200, height: 100)
        let scale = CGFloat(dpi / 72)
        let expectedGeometry = crop == extent && page.rotationAngle == 0 && (dpi == 72 || dpi == 144)
        _ = try XCTUnwrap(expectedGeometry ? crop : nil, "CoreGraphics raster geometry or DPI outside fixture profile")
        let width = Int(crop.width * scale)
        let height = Int(crop.height * scale)
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                "CoreGraphics RGB readback context")
            context.setAllowsAntialiasing(false)
            context.setShouldAntialias(false)
            context.interpolationQuality = .none
            context.scaleBy(x: scale, y: scale)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: extent, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
            context.flush()
        }
        return .init(width: width, height: height, rgba: rgba)
    }

    private func t078Hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private let t078InsideCanary = "T078_MASKED_TEXT"
    private let t078OutsideCanary = "H_T078_OUTSIDE"
    private let t078SecondPageCanary = "T078_UNMARKED_PAGE"

    private func t078SourcePDF() -> Data {
        // Direct stream lengths and classic xref offsets adapted from T021Fixture.
        func stream(_ content: String) -> String {
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
        }
        let page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Resources << /Font << /F1 7 0 R >> >>"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 5 0 R] /Count 2 >>",
            page + " /Contents 4 0 R >>",
            stream("BT /F1 12 Tf 1 0 0 rg 16 70 Td (\(t078InsideCanary)) Tj ET\n" +
                   "BT /F1 18 Tf 0 g 16 24 Td (\(t078OutsideCanary)) Tj ET"),
            page + " /Contents 6 0 R >>",
            stream("BT /F1 12 Tf 0 g 16 48 Td (\(t078SecondPageCanary)) Tj ET"),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>",
            "<< /Title (T078 hosted raster control) >>"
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
        for offset in offsets {
            pdf.append(Data("\(String(format: "%010d", offset)) 00000 n \n".utf8))
        }
        pdf.append(Data("trailer\n<< /Size \(size) /Root 1 0 R /Info 8 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return pdf
    }
}
#endif
