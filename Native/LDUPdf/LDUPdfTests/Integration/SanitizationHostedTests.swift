#if DEBUG
import CoreFoundation
import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

@MainActor final class SanitizationHostedTests: XCTestCase {
    private let titleCanary = "T079_PRIVATE_TITLE"
    private let producerCanary = "T079_PRIVATE_PRODUCER"
    private let visibleText = "T079 visible text"
    private let invisibleText = "T079_INVISIBLE"
    private let mediaBox = CGRect(x: 0, y: 0, width: 200, height: 100)
    private let cropBox = CGRect(x: 4, y: 6, width: 192, height: 88)

    func testT079FixtureOpensThroughProductionReader() async throws {
        try await withOpenedSource { fixture in
            XCTAssertEqual(fixture.session.pageIDs.count, 1)
            _ = try inspectSource(fixture.bytes)
            try await assertUnchanged(fixture)
        }
    }

    func testT079MetadataOnlyPublishesVerifiedFullRewriteNewCopy() async throws {
        try await withOpenedSource { fixture in
            let original = try inspectSource(fixture.bytes)
            XCTAssertEqual(try outputNames(fixture), [])
            let request = makeRequest(fixture)
            try request.validate()
            let result: (receipt: OutputPublicationReceipt, scope: SanitizationScopeReport)
            do {
                result = try await fixture.reader.sanitizeAndSaveCopy(request, destination: fixture.selection)
            } catch let error as OperationError {
                throw FixtureFailure(reason: "Dedicated Sanitize Save As refused with \(error.code)")
            }

            let output = try Data(contentsOf: fixture.destination)
            XCTAssertNotEqual(output, fixture.bytes)
            XCTAssertEqual(result.receipt.outputSHA256, hash(output))
            XCTAssertEqual(result.receipt.byteCount, Int64(output.count))
            XCTAssertNil(result.receipt.backupURL)
            XCTAssertEqual(result.scope.operationID, request.operationID)
            XCTAssertEqual(result.scope.baseRevision, .init(revisionID: fixture.revision, contentHash: hash(fixture.bytes)))
            XCTAssertEqual(result.scope.requestedClasses, [.metadata])
            XCTAssertEqual(result.scope.verifiedRemovedClasses, [.metadata])
            XCTAssertEqual(result.scope.unprovableClasses, [])
            XCTAssertEqual(result.scope.mode, .verifiedClassRemoval)
            XCTAssertTrue(result.scope.originalsAndBackupsRemainUnsanitized)
            try result.scope.validate()

            let document = try coreGraphicsDocument(output)
            XCTAssertTrue(document.info == nil, "Published trailer /Info must be absent, including SDK Producer")
            assertNoMetadata(try XCTUnwrap(document.catalog))
            let page = try XCTUnwrap(document.page(at: 1))
            assertNoMetadata(try XCTUnwrap(page.dictionary))

            // Detect common appended revisions and verbatim retained source data.
            let syntax = String(decoding: output, as: UTF8.self)
            XCTAssertEqual(syntax.components(separatedBy: "startxref").count, 2)
            XCTAssertEqual(syntax.components(separatedBy: "%%EOF").count, 2)
            XCTAssertTrue(syntax.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("%%EOF"))
            XCTAssertNil(syntax.range(of: #"/Prev\s+[0-9]+"#, options: .regularExpression))
            XCTAssertNil(output.range(of: fixture.bytes))
            for canary in [titleCanary, producerCanary] {
                XCTAssertNil(output.range(of: Data(canary.utf8)))
                XCTAssertNil(output.range(of: try XCTUnwrap(canary.data(using: .utf16BigEndian))))
            }

            let published = try visibleReadback(output, document: document)
            XCTAssertEqual(published.selectionBounds, original.selectionBounds)
            XCTAssertEqual(published.raster, original.raster, "Published page must retain source text and vector paint")
            XCTAssertEqual(try outputNames(fixture), [fixture.destination.lastPathComponent])
            try await assertUnchanged(fixture)
        }
    }

    func testT079RefusesMismatchedConsentClasses() async throws {
        try await withOpenedSource { fixture in
            try await assertRefusal(fixture, makeRequest(fixture, consentClasses: [.thumbnails]),
                                    expected: [.fidelityRequiresReview])
        }
    }

    func testT079RefusesStaleRevisionBinding() async throws {
        try await withOpenedSource { fixture in
            let stale = RevisionID(rawValue: UUID())
            XCTAssertNotEqual(stale, fixture.revision)
            let request = makeRequest(fixture, revision: stale)
            try request.validate() // Envelope, command, and consent agree with each other.
            try await assertRefusal(fixture, request, expected: [.revisionConflict])
        }
    }

    func testT079RefusesUnprovableHiddenTextWithoutRasterConsent() async throws {
        try await withOpenedSource(includeHiddenText: true) { fixture in
            try assertHiddenTextFixture(fixture.bytes)
            let request = makeRequest(fixture, classes: [.metadata, .hiddenText])
            try request.validate()
            // The bounded route may reject this class before verification.
            try await assertRefusal(fixture, request, expected: [.unsupportedContent, .verificationFailed])
        }
    }

    func testT079RefusesUnverifiedRasterFallback() async throws {
        try await withOpenedSource(includeHiddenText: true) { fixture in
            try assertHiddenTextFixture(fixture.bytes)
            let unreviewedDigest = hash(Data("T079 digest without a verified manifest".utf8))
            let fallback = SanitizationRasterFallback(manifestSHA256: unreviewedDigest,
                consent: .init(manifestSHA256: unreviewedDigest, acknowledgedLosses: RedactionLoss.allCases,
                               originalsAndBackupsRemainUnsanitized: true))
            let request = makeRequest(fixture, classes: [.metadata, .hiddenText], fallback: fallback)
            try request.validate() // Syntactically valid consent cannot supply a verified manifest.
            try await assertRefusal(fixture, request, expected: [.fidelityRequiresReview])
        }
    }

    func testT079RefusesOccupiedDestinationAndPreservesSentinel() async throws {
        try await withOpenedSource { fixture in
            let sentinel = Data("T079 occupied destination".utf8)
            try sentinel.write(to: fixture.destination, options: .withoutOverwriting)
            let request = makeRequest(fixture)
            try request.validate()
            try await assertRefusal(fixture, request, expected: [.nameCollision], existing: sentinel)
        }
    }

    func testT079GenericHostDispatchStillRefusesSanitize() async throws {
        try await withOpenedSource { fixture in
            let request = makeRequest(fixture)
            try request.validate()
            do {
                _ = try await fixture.reader.perform(request, input: .save(fixture.selection))
                XCTFail("Generic host dispatch accepted Sanitize")
            } catch let error as OperationError {
                XCTAssertEqual(error.code, .unsupportedContent)
            }
            XCTAssertEqual(try outputNames(fixture), [])
            try await assertUnchanged(fixture)
        }
    }

    func testT079RejectsStageBytesThatNoLongerMatchSignedReceipt() async throws {
        try await withOpenedSource { fixture in
            let request = makeRequest(fixture)
            let baseline = try privateNames(fixture)
            var changed = false
            fixture.reader.client.alterNextFoundationReplyForQualification { data in
                let (stage, bytes, _) = try self.verifiedStage(data, fixture: fixture, request: request)
                // Retain inode, length, PDF structure, and signed reply; change only visible text.
                var altered = bytes
                let text = try XCTUnwrap(bytes.range(of: Data(self.visibleText.utf8)))
                altered[text.lowerBound] = 0x55
                try altered.write(to: stage)
                XCTAssertEqual(try Data(contentsOf: stage), altered)
                changed = true
                return data
            }
            try await assertRefusal(fixture, request, expected: [.sourceChanged])
            XCTAssertTrue(changed)
            XCTAssertTrue(fixture.reader.client.foundationDrained)
            XCTAssertEqual(try privateNames(fixture), baseline)
        }
    }

    func testT079RetainsUnacknowledgedStageUntilSignedIdleRecovery() async throws {
        try await withOpenedSource { fixture in
            let request = makeRequest(fixture)
            let reader = fixture.reader
            let baseline = try privateNames(fixture)
            let submitted = try reader.client.qualificationSnapshot().submittedJobs
            let queries = reader.client.recoveryQueryCountForQualification()
            var retained: (URL, Data)?
            reader.client.alterNextFoundationReplyForQualification { data in
                let (stage, bytes, _) = try self.verifiedStage(data, fixture: fixture, request: request)
                var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                _ = try XCTUnwrap(json.removeValue(forKey: "cleanup"))
                retained = (stage, bytes)
                return try JSONSerialization.data(withJSONObject: json)
            }
            do {
                _ = try await reader.sanitizeAndSaveCopy(request, destination: fixture.selection)
                XCTFail("A missing cleanup acknowledgement must prevent publication")
            } catch let error as OperationError {
                XCTAssertEqual(error.code, .recoveryRequired)
            }
            let (stage, bytes) = try XCTUnwrap(retained)
            XCTAssertFalse(reader.client.foundationDrained)
            XCTAssertEqual(try Data(contentsOf: stage), bytes)
            XCTAssertEqual(try privateNames(fixture), (baseline + [stage.lastPathComponent]).sorted())
            XCTAssertEqual(try outputNames(fixture), [])
            // Prove the latch blocks a fresh operation without submitting or implicitly recovering.
            do {
                _ = try await reader.sanitizeAndSaveCopy(makeRequest(fixture), destination: fixture.selection)
                XCTFail("A fresh request must not bypass the recovery latch")
            } catch let error as OperationError {
                XCTAssertEqual(error.code, .recoveryRequired)
            }
            XCTAssertEqual(try reader.client.qualificationSnapshot().submittedJobs, submitted + 1)
            XCTAssertEqual(reader.client.recoveryQueryCountForQualification(), queries)
            XCTAssertEqual(try Data(contentsOf: stage), bytes)
            XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
            let current = try await reader.snapshot(session: fixture.session.sessionID)
            XCTAssertEqual(current, fixture.session)
            try await reader.recover(operationID: UUID())
            XCTAssertEqual(reader.client.recoveryQueryCountForQualification(), queries + 1)
            XCTAssertTrue(reader.client.foundationDrained)
            XCTAssertEqual(try privateNames(fixture), baseline)
            XCTAssertEqual(try reader.client.qualificationSnapshot().submittedJobs, submitted + 1)
            XCTAssertEqual(try outputNames(fixture), [])
            try await assertUnchanged(fixture)
        }
    }

    func testT079CancellationBeforeCommitLeavesNoCopy() async throws {
        let observer = T079PublicationCancellation()
        try await withOpenedSource(observer: observer) { fixture in
            let request = makeRequest(fixture)
            let baseline = try privateNames(fixture)
            await observer.arm(.beforeAtomicPublish, request.operationID, fixture.reader)
            try await assertRefusal(fixture, request, expected: [.cancelled])
            let hit = await observer.didCancel
            XCTAssertTrue(hit)
            XCTAssertTrue(fixture.reader.client.foundationDrained)
            XCTAssertEqual(try privateNames(fixture), baseline)
        }
    }

    func testT079CancellationAfterCommitReturnsVerifiedCopy() async throws {
        let observer = T079PublicationCancellation()
        try await withOpenedSource(observer: observer) { fixture in
            let request = makeRequest(fixture)
            let baseline = try privateNames(fixture)
            await observer.arm(.afterAtomicPublishBeforeReceipt, request.operationID, fixture.reader)
            let (receipt, scope) = try await fixture.reader.sanitizeAndSaveCopy(request, destination: fixture.selection)
            let hit = await observer.didCancel
            XCTAssertTrue(hit)
            let bytes = try Data(contentsOf: fixture.destination)
            XCTAssertEqual(receipt.transactionID, request.operationID)
            XCTAssertEqual(receipt.outputSHA256, hash(bytes))
            XCTAssertEqual(receipt.byteCount, Int64(bytes.count))
            XCTAssertEqual(scope.verifiedRemovedClasses, [.metadata])
            try await MetadataSanitizationReadback.verify(source: fixture.bytes, candidate: bytes)
            XCTAssertEqual(try outputNames(fixture), [fixture.destination.lastPathComponent])
            XCTAssertTrue(fixture.reader.client.foundationDrained)
            XCTAssertEqual(try privateNames(fixture), baseline)
            try await assertUnchanged(fixture)
        }
    }

    private func privateNames(_ fixture: OpenedSource) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: fixture.reader.workspaceURL.path).sorted()
    }

    private func verifiedStage(_ data: Data, fixture: OpenedSource, request: OperationRequest) throws
        -> (URL, Data, WorkerStageReceipt) {
        let reply = try WorkerTransportCodec.decode(FoundationStageReply.self, data)
        XCTAssertNil(reply.error)
        XCTAssertEqual(reply.operationID, request.operationID)
        XCTAssertEqual(reply.sessionID, fixture.session.sessionID)
        XCTAssertEqual(reply.revision, .init(revisionID: fixture.revision, contentHash: hash(fixture.bytes)))
        XCTAssertEqual(reply.cleanup, .init(operationID: request.operationID, stageID: reply.stageID,
                                            received: 2, closed: 2))
        _ = try XCTUnwrap(reply.metadataSanitization)
        let receipt = try XCTUnwrap(reply.stage)
        let names = try privateNames(fixture).filter { $0.hasPrefix("reader-stage-") }
        XCTAssertEqual(names.count, 1)
        let url = fixture.reader.workspaceURL.appendingPathComponent(try XCTUnwrap(names.first))
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(hash(bytes), receipt.contentHash)
        XCTAssertEqual(Int64(bytes.count), receipt.byteCount)
        return (url, bytes, receipt)
    }

    private actor T079PublicationCancellation: FileAccessIOObserver {
        private var target: (FileAccessIOCheckpoint, UUID)?
        private weak var reader: ReaderDocumentService?
        private(set) var didCancel = false

        func arm(_ checkpoint: FileAccessIOCheckpoint, _ id: UUID, _ reader: ReaderDocumentService) {
            target = (checkpoint, id)
            self.reader = reader
        }

        func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
            guard let (expected, id) = target, expected == checkpoint, id == operationID, let reader else { return }
            target = nil
            didCancel = true
            await reader.cancel(id)
        }
    }

    private struct OpenedSource {
        let reader: ReaderDocumentService
        let session: DocumentSession
        let revision: RevisionID
        let bytes: Data
        let source: URL
        let destination: URL
        let selection: FileAccessSelection
    }

    private func withOpenedSource(includeHiddenText: Bool = false,
                                  observer: any FileAccessIOObserver = FileAccessNoopIOObserver(),
                                  _ body: @MainActor (OpenedSource) async throws -> Void) async throws {
        let root = try physicalTestTemporaryDirectory()
            .appendingPathComponent("T079-hosted-" + UUID().uuidString, isDirectory: true)
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var safeToRemove = true
        defer {
            if safeToRemove { try? files.removeItem(at: root) }
        }
        let source = root.appendingPathComponent("source.pdf")
        let bytes = makeSource(includeHiddenText: includeHiddenText)
        try bytes.write(to: source, options: .withoutOverwriting)
        let outputDirectory = root.appendingPathComponent("selected", isDirectory: true)
        try files.createDirectory(at: outputDirectory, withIntermediateDirectories: false)
        let destination = outputDirectory.appendingPathComponent("sanitized.pdf")
        let workspace = root.appendingPathComponent("private", isDirectory: true)
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace), workspaceURL: workspace,
                                               client: DocumentWorkerClient(), ioObserver: observer)
        safeToRemove = false
        do {
            let session = try await reader.open(.init(id: UUID(), selectedURL: source, role: .sourceRead))
            let revision = try XCTUnwrap(session.currentRevisionID, "Production Open committed revision")
            let snapshot = try await reader.presentationSnapshot(session: session.sessionID, revision: revision)
            _ = try XCTUnwrap(snapshot.readOnlyData == bytes && snapshot.contentHash == hash(bytes) ? revision : nil,
                              "Production Open must commit the exact authored bytes before sanitization")
            try await body(.init(reader: reader, session: session, revision: revision, bytes: bytes, source: source,
                                 destination: destination,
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

    private func makeRequest(_ fixture: OpenedSource, revision: RevisionID? = nil,
                         classes: [SanitizationDataClass] = [.metadata],
                         consentClasses: [SanitizationDataClass]? = nil,
                         fallback: SanitizationRasterFallback? = nil) -> OperationRequest {
        let binding = revision ?? fixture.revision
        return .init(operationID: UUID(), sessionID: fixture.session.sessionID, expectedRevisionID: binding,
                     command: .sanitize(.init(revisionID: binding, classes: classes,
                         consent: .init(revisionID: binding, classes: consentClasses ?? classes,
                                        acknowledgesIrreversibility: true), rasterFallback: fallback)),
                     idempotencyKey: UUID())
    }

    private func assertRefusal(_ fixture: OpenedSource, _ request: OperationRequest,
                               expected: [OperationErrorCode], existing: Data? = nil,
                               file: StaticString = #filePath, line: UInt = #line) async throws {
        do {
            _ = try await fixture.reader.sanitizeAndSaveCopy(request, destination: fixture.selection)
            XCTFail("Unexpected sanitization success", file: file, line: line)
        } catch let error as OperationError {
            XCTAssertTrue(expected.contains(error.code), "Expected \(expected), got \(error.code)", file: file, line: line)
        }
        if let existing {
            XCTAssertEqual(try Data(contentsOf: fixture.destination), existing, file: file, line: line)
        }
        XCTAssertEqual(try outputNames(fixture), existing == nil ? [] : [fixture.destination.lastPathComponent],
                       file: file, line: line)
        try await assertUnchanged(fixture)
    }

    private func outputNames(_ fixture: OpenedSource) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: fixture.destination.deletingLastPathComponent().path).sorted()
    }

    private func assertUnchanged(_ fixture: OpenedSource) async throws {
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
        let session = try await fixture.reader.snapshot(session: fixture.session.sessionID)
        XCTAssertEqual(session, fixture.session)
        let snapshot = try await fixture.reader.presentationSnapshot(session: fixture.session.sessionID, revision: fixture.revision)
        XCTAssertEqual(snapshot.readOnlyData, fixture.bytes)
        XCTAssertEqual(snapshot.contentHash, hash(fixture.bytes))
        XCTAssertNil(fixture.reader.publicationRequiringInspection)
    }

    private func inspectSource(_ bytes: Data) throws -> (selectionBounds: CGRect, raster: [UInt8]) {
        let document = try coreGraphicsDocument(bytes)
        let info = try XCTUnwrap(document.info, "Authored trailer /Info dictionary")
        for (key, expected) in [("Title", titleCanary), ("Producer", producerCanary)] {
            var value: CGPDFStringRef?
            guard CGPDFDictionaryGetString(info, key, &value), let value,
                  let decoded = CGPDFStringCopyTextString(value), decoded as String == expected else {
                throw FixtureFailure(reason: "Source trailer /Info lacks authored /\(key)")
            }
        }
        let visible = try visibleReadback(bytes, document: document)
        var hasBluePaint = false
        var hasTextInk = false
        for offset in stride(from: 0, to: visible.raster.count, by: 4) {
            let red = visible.raster[offset]
            let green = visible.raster[offset + 1]
            let blue = visible.raster[offset + 2]
            if blue > green, green > red { hasBluePaint = true }
            // The blue rectangle ends at x=53. Farther right, only text can paint.
            let x = (offset / 4) % Int(cropBox.width)
            if x > 55, red < 128, red == green, green == blue { hasTextInk = true }
        }
        guard hasBluePaint, hasTextInk else {
            throw FixtureFailure(reason: "Authored page did not render both vector paint and visible text")
        }
        return visible
    }

    private func assertHiddenTextFixture(_ bytes: Data) throws {
        let document = try coreGraphicsDocument(bytes)
        let page = try XCTUnwrap(document.page(at: 1))
        let dictionary = try XCTUnwrap(page.dictionary)
        var stream: CGPDFStreamRef?
        var format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(dictionary, "Contents", &stream), let stream,
              let decoded = CGPDFStreamCopyData(stream, &format),
              (decoded as Data).range(of: Data("3 Tr (\(invisibleText)) Tj".utf8)) != nil else {
            throw FixtureFailure(reason: "Source page lacks the authored invisible text operator")
        }
    }

    private struct FixtureFailure: Error {
        let reason: String
    }

    private func visibleReadback(_ bytes: Data, document: CGPDFDocument) throws -> (selectionBounds: CGRect, raster: [UInt8]) {
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        let native = try XCTUnwrap(pdf.page(at: 0))
        let page = try XCTUnwrap(document.page(at: 1))
        guard pdf.pageCount == 1, document.numberOfPages == 1, page.rotationAngle == 0,
              page.getBoxRect(.mediaBox) == mediaBox, page.getBoxRect(.cropBox) == cropBox,
              native.string?.trimmingCharacters(in: .newlines) == visibleText,
              let selection = native.selection(for: NSRange(location: 0, length: visibleText.utf16.count)),
              selection.string == visibleText, !selection.bounds(for: native).isEmpty else {
            throw FixtureFailure(reason: "Readback lost selectable text or authored page geometry")
        }
        return (selection.bounds(for: native), try render(page))
    }

    private func assertNoMetadata(_ dictionary: CGPDFDictionaryRef) {
        var object: CGPDFObjectRef?
        XCTAssertFalse(CGPDFDictionaryGetObject(dictionary, "Metadata", &object), "Published PDF retained /Metadata")
    }

    private func coreGraphicsDocument(_ bytes: Data) throws -> CGPDFDocument {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        return try XCTUnwrap(CGPDFDocument(provider))
    }

    private func render(_ page: CGPDFPage) throws -> [UInt8] {
        let width = Int(cropBox.width)
        let height = Int(cropBox.height)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.setAllowsAntialiasing(false)
            context.setShouldAntialias(false)
            context.translateBy(x: -cropBox.minX, y: -cropBox.minY)
            context.drawPDFPage(page)
            context.flush()
        }
        return pixels
    }

    private func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func makeSource(includeHiddenText: Bool) -> Data {
        var content = """
        q 0.2 0.4 0.8 rg 22 20 31 12 re f Q
        BT /F1 14 Tf 0 g 20 58 Td (\(visibleText)) Tj ET
        """
        if includeHiddenText {
            content += "\nBT /F1 10 Tf 20 40 Td 3 Tr (\(invisibleText)) Tj ET"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /CropBox [4 6 196 94] " +
                "/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Title (\(titleCanary)) /Producer (\(producerCanary)) >>"
        ]
        var bytes = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xrefOffset = bytes.count
        let size = objects.count + 1
        bytes.append(contentsOf: "xref\n0 \(size)\n0000000000 65535 f \n".utf8)
        for offset in offsets {
            bytes.append(contentsOf: "\(String(format: "%010d", offset)) 00000 n \n".utf8)
        }
        bytes.append(contentsOf: "trailer\n<< /Size \(size) /Root 1 0 R /Info 6 0 R >>\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8)
        return bytes
    }

    // SDK calibration only. This is not product qualification.
    func testT079PDFKitMetadataSerializationCalibration() async throws {
        try await withOpenedSource { fixture in
            let before = fixture.bytes
            let prefix = "T079-calibration-"
            keepCalibrationAttachment(before, named: prefix + "before.pdf", uti: "com.adobe.pdf")
            let original = try inspectSource(before)
            XCTAssertEqual(fixture.session.pageIDs.count, 1)
            let sourceDocument = try coreGraphicsDocument(before)
            assertNoMetadata(try XCTUnwrap(sourceDocument.catalog))
            let sourcePage = try XCTUnwrap(sourceDocument.page(at: 1))
            assertNoMetadata(try XCTUnwrap(sourcePage.dictionary))
            for canary in [titleCanary, producerCanary] {
                XCTAssertNotNil(before.range(of: Data(canary.utf8)))
            }

            let variants: [(name: String, mutate: (PDFDocument) -> Void)] = [
                ("unchanged", { _ in }),
                ("attributes-nil", { $0.documentAttributes = nil }),
                ("attributes-empty", { $0.documentAttributes = [:] })
            ]
            let candidates = variants.map { variant -> (name: String, bytes: Data?, status: String) in
                guard let document = PDFDocument(data: before) else {
                    return (variant.name, nil, "PDFDocument(data:) returned nil")
                }
                variant.mutate(document)
                guard let bytes = document.dataRepresentation() else {
                    return (variant.name, nil, "dataRepresentation() returned nil")
                }
                keepCalibrationAttachment(bytes, named: prefix + variant.name + ".pdf", uti: "com.adobe.pdf")
                return (variant.name, bytes, bytes.isEmpty ? "returned empty Data" : "returned Data")
            }

            var observations: [[String: Any]] = [
                calibrationReadback(before, original: original).merging([
                    "variant": "before", "status": "authored",
                    "attachment": prefix + "before.pdf", "bytesEqualBefore": true
                ]) { _, label in label }
            ]
            for candidate in candidates {
                var observation: [String: Any] = ["variant": candidate.name, "status": candidate.status]
                if let bytes = candidate.bytes {
                    observation["attachment"] = prefix + candidate.name + ".pdf"
                    observation["bytesEqualBefore"] = bytes == before
                    observation.merge(calibrationReadback(bytes, original: original)) { _, measured in measured }
                }
                observations.append(observation)
            }
            let report: [String: Any] = [
                "scope": "SDK serialization calibration only (not product qualification)",
                "runtime": ProcessInfo.processInfo.operatingSystemVersionString,
                "observations": observations
            ]
            let json = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
            keepCalibrationAttachment(json, named: prefix + "observations.json", uti: "public.json")

            try await assertUnchanged(fixture)
            XCTAssertEqual(try outputNames(fixture), [])
            for candidate in candidates {
                XCTAssertTrue(candidate.bytes?.isEmpty == false, "\(candidate.name): \(candidate.status)")
            }
        }
    }

    private func keepCalibrationAttachment(_ bytes: Data, named name: String, uti: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: uti)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func calibrationReadback(
        _ bytes: Data, original: (selectionBounds: CGRect, raster: [UInt8])
    ) -> [String: Any] {
        var result: [String: Any] = [
            "sha256": hash(bytes),
            "byteCount": bytes.count,
            "lexicalCanaries": Dictionary(uniqueKeysWithValues: [titleCanary, producerCanary].map { canary in
                (canary, [
                    "utf8": bytes.range(of: Data(canary.utf8)) != nil,
                    "utf16BE": bytes.range(of: Data(canary.utf16.flatMap {
                        [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)]
                    })) != nil,
                    "utf16LE": bytes.range(of: Data(canary.utf16.flatMap {
                        [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)]
                    })) != nil
                ])
            })
        ]

        let pdf = PDFDocument(data: bytes)
        result["pdfKitReopened"] = pdf != nil
        if let pdf {
            result["pdfKitPageCount"] = pdf.pageCount
            if let page = pdf.page(at: 0) {
                let text = page.string
                let selection = page.selection(for: NSRange(location: 0, length: visibleText.utf16.count))
                result["text"] = text as Any? ?? NSNull()
                result["textMatchesBefore"] = text?.trimmingCharacters(in: .newlines) == visibleText
                result["selectionText"] = selection?.string as Any? ?? NSNull()
                result["selectionTextMatchesBefore"] = selection?.string == visibleText
                if let bounds = selection?.bounds(for: page) {
                    result["selectionBoundsMatchBefore"] = bounds == original.selectionBounds
                }
            }
        }

        let document = CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) }
        result["coreGraphicsReopened"] = document != nil
        guard let document else { return result }
        result["infoPresent"] = document.info != nil
        result["infoKeys"] = document.info.map { calibrationInfoKeys($0) } as Any? ?? NSNull()
        if let info = document.info {
            for key in ["Title", "Producer"] {
                var value: CGPDFStringRef?
                let decoded = CGPDFDictionaryGetString(info, key, &value)
                    ? value.flatMap { CGPDFStringCopyTextString($0) }.map { $0 as String }
                    : nil
                result["info" + key] = decoded as Any? ?? NSNull()
            }
        }
        result["catalogMetadata"] = calibrationMetadata(document.catalog)
        result["coreGraphicsPageCount"] = document.numberOfPages
        if let page = document.page(at: 1) {
            let media = page.getBoxRect(.mediaBox)
            let crop = page.getBoxRect(.cropBox)
            result["firstPageMetadata"] = calibrationMetadata(page.dictionary)
            result["mediaBox"] = [media.minX, media.minY, media.width, media.height]
            result["cropBox"] = [crop.minX, crop.minY, crop.width, crop.height]
            result["rotation"] = page.rotationAngle
            result["geometryMatchesBefore"] = document.numberOfPages == 1
                && media == mediaBox && crop == cropBox && page.rotationAngle == 0
            do {
                let pixels = try render(page)
                result["pixelsMatchBefore"] = pixels == original.raster
                result["pixelSHA256"] = hash(Data(pixels))
            } catch {
                result["renderFailure"] = String(describing: error)
            }
        }
        return result
    }

    private func calibrationInfoKeys(_ dictionary: CGPDFDictionaryRef) -> [String] {
        var keys: [String] = []
        withUnsafeMutablePointer(to: &keys) { pointer in
            CGPDFDictionaryApplyFunction(dictionary, { key, _, context in
                context?.assumingMemoryBound(to: [String].self).pointee.append(String(cString: key))
            }, pointer)
        }
        return keys.sorted()
    }

    private func calibrationMetadata(_ dictionary: CGPDFDictionaryRef?) -> String {
        guard let dictionary else { return "dictionaryUnavailable" }
        var stream: CGPDFStreamRef?
        if CGPDFDictionaryGetStream(dictionary, "Metadata", &stream), stream != nil { return "stream" }
        var object: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(dictionary, "Metadata", &object) ? "presentNonStream" : "absent"
    }
}
#endif

#if DEBUG
extension SanitizationHostedTests {
    func testT079MetadataOnlyRefusesHiddenTextCarrier() async throws {
        try await withOpenedSource(includeHiddenText: true) { fixture in
            try assertHiddenTextFixture(fixture.bytes)
            try await assertRefusal(fixture, makeRequest(fixture), expected: [.unsupportedContent, .verificationFailed])
        }
    }
}
#endif
