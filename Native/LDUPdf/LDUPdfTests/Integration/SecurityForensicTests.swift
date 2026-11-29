#if DEBUG
import Darwin
import Foundation
import XCTest
@testable import LDUPdf

@MainActor final class SecurityForensicTests: XCTestCase {
    private static let compoundHash = "fd9dcbbca57f79017c65000cd02d523f63c929d46b2522a6d4bed663186da418"
    private let region = PDFRect(x: 4, y: 4, width: 116, height: 112)

    func testT081CaptureFrozenCompoundThroughProductionRedaction() async throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let source = try Data(contentsOf: root.appendingPathComponent("Tests/Corpus/redaction-independent-t021/source.pdf"))
        try require(T021Fixture.hex(source) == Self.compoundHash, "Frozen T021 source hash")
        try await capture(source, pageCount: 2, label: "T081-compound", mayRefuse: false)
    }

    func testT081CaptureSimpleProductionCalibration() async throws {
        try await capture(Self.simpleSource(), pageCount: 1, label: "T081-calibration", mayRefuse: false)
    }

    func testT081StaleReviewConsentRefusesBeforeApplyDispatch() async throws {
        try await withSimpleReview { fixture, manifest in
            let prior = try await prepare(fixture, region: .init(x: 4, y: 4, width: 115, height: 112))
            let staleDigest = try prior.manifestSHA256()
            XCTAssertNotEqual(staleDigest, try manifest.manifestSHA256())
            // A coherent request for the prior review must refuse against the current manifest.
            let request = try applyRequest(fixture, prior)
            let submitted = try fixture.reader.client.qualificationSnapshot().submittedJobs
            await fixture.observer.arm(request.operationID)
            try await assertRefusal(.fidelityRequiresReview, fixture, request, manifest)
            XCTAssertEqual(try fixture.reader.client.qualificationSnapshot().submittedJobs, submitted)
            let reached = await fixture.observer.checkpoints
            XCTAssertEqual(reached, [.beforeSourceRead])
        }
    }

    func testT081SelectedSourceAccessRevocationRefusesBeforeApplyDispatch() async throws {
        try await withSimpleReview { fixture, manifest in
            let request = try applyRequest(fixture, manifest)
            let submitted = try fixture.reader.client.qualificationSnapshot().submittedJobs
            await fixture.observer.arm(request.operationID, fault: .sourceAccessRevoked)
            try await assertRefusal(.accessRevoked, fixture, request, manifest)
            XCTAssertEqual(try fixture.reader.client.qualificationSnapshot().submittedJobs, submitted)
            let reached = await fixture.observer.checkpoints
            XCTAssertEqual(reached, [.beforeSourceRead])
        }
    }

    func testT081WrongDestinationRoleRefusesBeforeSelectedIOOrApplyDispatch() async throws {
        try await withSimpleReview { fixture, manifest in
            let request = try applyRequest(fixture, manifest)
            let wrongRole = FileAccessSelection(id: UUID(), selectedURL: fixture.destination, role: .sourceRead)
            let submitted = try fixture.reader.client.qualificationSnapshot().submittedJobs
            await fixture.observer.arm(request.operationID)
            try await assertRefusal(.permissionDenied, fixture, request, manifest, destination: wrongRole)
            XCTAssertEqual(try fixture.reader.client.qualificationSnapshot().submittedJobs, submitted)
            let reached = await fixture.observer.checkpoints
            XCTAssertTrue(reached.isEmpty)
        }
    }

    func testT081CancellationAtProductionPublicationBoundaryLeavesNoCopy() async throws {
        try await assertPublisherFault(.cancelBeforePublication, expected: .cancelled,
                                       lastCheckpoint: .beforeAtomicPublish)
    }

    func testT081InjectedLowDiskAtProductionPublisherLeavesNoCopy() async throws {
        try await assertPublisherFault(.diskFull, expected: .diskFull, lastCheckpoint: .beforeStageWrite)
    }

    func testT081InjectedWorkerTransportLossAfterRealApplyReplyLeavesNoCopy() async throws {
        try await withSimpleReview { fixture, manifest in
            let request = try applyRequest(fixture, manifest)
            let client = fixture.reader.client
            let submitted = try client.qualificationSnapshot().submittedJobs
            await fixture.observer.arm(request.operationID)
            var expired = false
            client.alterNextFoundationReplyForQualification { data in
                let reply = try WorkerTransportCodec.decode(FoundationStageReply.self, data)
                try self.require(reply.operationID == request.operationID && reply.error == nil &&
                    reply.cleanup != nil && reply.stage != nil && reply.redactionEvidence != nil,
                    "Signed production Apply must return its verified stage before injecting transport loss")
                let token = try XCTUnwrap(client.deadlineTokenForQualification(request.operationID))
                expired = client.expireHostDeadlineForQualification(request.operationID, token: token)
                return data
            }
            try await assertRefusal(.workerCrashed, fixture, request, manifest, shouldDrain: false)
            XCTAssertTrue(expired)
            XCTAssertFalse(client.foundationDrained)
            let reached = await fixture.observer.checkpoints
            XCTAssertEqual(reached, [.beforeSourceRead])
            try await fixture.reader.recover(operationID: UUID())
            XCTAssertTrue(client.foundationDrained)
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, submitted + 1)
            try await assertUnpublished(fixture)
        }
    }

    private func capture(_ source: Data, pageCount: Int, label: String, mayRefuse: Bool) async throws {
        var provenance: [String: Any] = [
            "sourceSHA256": T021Fixture.hex(source), "sourceByteCount": source.count,
            "openAttempted": false, "openAdmitted": false, "openWorkerSubmitted": false,
            "prepareAttempted": false, "prepareAdmitted": false, "prepareSubmitted": false,
            "applyAttempted": false, "applySubmitted": false, "publisherEntered": false, "published": false,
            "profileRefused": false, "captureCompleted": false
        ]
        defer {
            do {
                let json = try JSONSerialization.data(withJSONObject: provenance, options: [.prettyPrinted, .sortedKeys])
                attach(json, name: label + ".json", type: "public.json")
            } catch {
                XCTFail("T081 provenance encoding failed")
            }
        }
        let captured: Data? = try await withFixture(source) { host in
            let fixture: Opened
            provenance["openAttempted"] = true
            do {
                fixture = try await open(host)
            } catch let error as OperationError {
                provenance["openWorkerSubmitted"] = try host.reader.client.qualificationSnapshot().submittedJobs == 1
                guard mayRefuse, isProfileRefusal(error.code) else { throw error }
                try confirmNoCopy(host)
                return nil
            }
            provenance["openAdmitted"] = true
            provenance["openWorkerSubmitted"] = true
            try require(fixture.session.pageIDs.count == pageCount, "Opened source page count")
            let beforePrepare = try host.reader.client.qualificationSnapshot().submittedJobs
            let manifest: SanitizedRasterManifest
            provenance["prepareAttempted"] = true
            do {
                manifest = try await prepare(fixture, region: region)
            } catch let error as OperationError {
                provenance["prepareSubmitted"] = try host.reader.client.qualificationSnapshot().submittedJobs > beforePrepare
                guard mayRefuse, isProfileRefusal(error.code) else { throw error }
                try await assertUnpublished(fixture)
                return nil
            }
            provenance["prepareSubmitted"] = true
            try require(try host.reader.client.qualificationSnapshot().submittedJobs == beforePrepare + 1,
                        "One signed production Prepare submission")
            try validateLiteralReview(manifest, fixture: fixture)
            try await assertUnpublished(fixture)
            provenance["prepareAdmitted"] = true
            provenance["pageCount"] = pageCount
            provenance["maskCount"] = 1
            let request = try applyRequest(fixture, manifest)
            await host.observer.arm(request.operationID)
            let beforeApply = try host.reader.client.qualificationSnapshot().submittedJobs
            let receipt: OutputPublicationReceipt
            provenance["applyAttempted"] = true
            do {
                receipt = try await apply(fixture, request, manifest)
            } catch let error as OperationError {
                provenance["applySubmitted"] = try host.reader.client.qualificationSnapshot().submittedJobs > beforeApply
                provenance["publisherEntered"] = await host.observer.checkpoints.contains(.beforeStageWrite)
                guard mayRefuse, isProfileRefusal(error.code) else { throw error }
                try await assertUnpublished(fixture)
                return nil
            }
            provenance["applySubmitted"] = true
            try require(try host.reader.client.qualificationSnapshot().submittedJobs == beforeApply + 1,
                        "One signed production Apply submission")
            let checkpoints = await host.observer.checkpoints
            provenance["publisherEntered"] = checkpoints.contains(.beforeStageWrite)
            provenance["published"] = checkpoints.contains(.afterAtomicPublishBeforeReceipt)
            try require(checkpoints.contains(.beforeAtomicPublish) && checkpoints.contains(.beforeDestinationReadback),
                        "Exclusive publication and destination readback reached")
            let bytes = try Data(contentsOf: host.destination)
            try require(receipt.transactionID == request.operationID && receipt.outputSHA256 == T021Fixture.hex(bytes) &&
                        receipt.byteCount == Int64(bytes.count) && !bytes.isEmpty && receipt.backupURL == nil &&
                        receipt.cleanupWarning == nil, "Published bytes must match the verified new-copy receipt")
            try require(try names(host.outputDirectory) == [host.destination.lastPathComponent], "Exactly one published copy")
            try await confirmUnchanged(fixture)
            try require(host.reader.client.foundationDrained, "Signed worker drained")
            provenance["sourceUnchanged"] = true
            provenance["workerDrained"] = true
            provenance["outputSHA256"] = receipt.outputSHA256
            provenance["outputByteCount"] = receipt.byteCount
            return bytes
        }
        if let captured {
            attach(captured, name: label + ".pdf", type: "com.adobe.pdf")
        } else {
            provenance["profileRefused"] = true
            provenance["sourceUnchanged"] = true
            provenance["workerDrained"] = true
        }
        provenance["captureCompleted"] = true
    }

    private func validateLiteralReview(_ manifest: SanitizedRasterManifest, fixture: Opened) throws {
        let box = PDFRect(x: 0, y: 0, width: 128, height: 128)
        let geometry = PageGeometry(mediaBox: box, cropBox: box, rotationDegrees: 0)
        let mask = SanitizedRasterPixelMask(x: 2, y: 2, width: 120, height: 116, edgeMarginPixels: 2, fill: .black)
        try require(manifest.baseRevision == .init(revisionID: fixture.revision,
                                                   contentHash: T021Fixture.hex(fixture.host.bytes)) &&
                    manifest.pages.map(\.pageID) == fixture.session.pageIDs &&
                    manifest.render == .init(dpi: 72, edgeMarginPixels: 2) &&
                    Set(manifest.disclosedLosses) == Set(RedactionLoss.allCases) &&
                    manifest.originalsAndBackupsRemainUnsanitized, "Review must bind exact source, order, and losses")
        for (index, page) in manifest.pages.enumerated() {
            try require(page.sourceGeometry == geometry && page.outputWidthPoints == 128 && page.outputHeightPoints == 128 &&
                        page.pixelWidth == 128 && page.pixelHeight == 128 && page.masks == (index == 0 ? [mask] : []),
                        "Literal page geometry and mask must match independent expectations")
        }
    }

    private func assertPublisherFault(_ fault: PublicationObserver.Fault, expected: OperationErrorCode,
                                      lastCheckpoint: FileAccessIOCheckpoint) async throws {
        try await withSimpleReview { fixture, manifest in
            let request = try applyRequest(fixture, manifest)
            let submitted = try fixture.reader.client.qualificationSnapshot().submittedJobs
            await fixture.observer.arm(request.operationID, fault: fault, reader: fixture.reader)
            try await assertRefusal(expected, fixture, request, manifest)
            XCTAssertEqual(try fixture.reader.client.qualificationSnapshot().submittedJobs, submitted + 1)
            let reached = await fixture.observer.checkpoints
            XCTAssertTrue(reached.contains(.beforeStageWrite), "Verified Apply reached the publisher")
            XCTAssertEqual(reached.last, lastCheckpoint)
            XCTAssertFalse(reached.contains(.afterAtomicPublishBeforeReceipt))
        }
    }

    private func assertRefusal(_ expected: OperationErrorCode, _ fixture: Opened,
                               _ request: OperationRequest, _ manifest: SanitizedRasterManifest,
                               destination: FileAccessSelection? = nil, shouldDrain: Bool = true) async throws {
        do {
            _ = try await apply(fixture, request, manifest, destination: destination)
            XCTFail("Production Apply unexpectedly published")
        } catch let error as OperationError {
            XCTAssertEqual(error.code, expected)
        }
        try await assertUnpublished(fixture, shouldDrain: shouldDrain)
    }

    private func assertUnpublished(_ fixture: Opened, shouldDrain: Bool = true) async throws {
        try await confirmUnchanged(fixture)
        try require(try names(fixture.host.outputDirectory).isEmpty, "Destination directory must stay empty")
        if shouldDrain { try require(fixture.reader.client.foundationDrained, "Signed worker must drain") }
    }

    private func confirmNoCopy(_ fixture: Host) throws {
        try require(try Data(contentsOf: fixture.source) == fixture.bytes, "Selected source bytes must be unchanged")
        try require(try names(fixture.outputDirectory).isEmpty, "Destination directory must stay empty")
        try require(fixture.reader.client.foundationDrained, "Failed Open must drain")
    }

    private func confirmUnchanged(_ fixture: Opened) async throws {
        let current = try await fixture.reader.snapshot(session: fixture.session.sessionID)
        try require(current == fixture.session, "Canonical session must be unchanged")
        try require(try Data(contentsOf: fixture.host.source) == fixture.host.bytes, "Selected source bytes must be unchanged")
        try require(try names(fixture.reader.workspaceURL) == fixture.privateNames, "Private workspace inventory must be unchanged")
        try require(fixture.reader.publicationRequiringInspection == nil, "Publication must have a definite outcome")
    }

    private func open(_ host: Host) async throws -> Opened {
        let session = try await host.reader.open(.init(id: UUID(), selectedURL: host.source, role: .sourceRead))
        let revision = try XCTUnwrap(session.currentRevisionID)
        let snapshot = try await host.reader.presentationSnapshot(session: session.sessionID, revision: revision)
        try require(snapshot.readOnlyData == host.bytes && snapshot.contentHash == T021Fixture.hex(host.bytes),
                    "Reader must admit the exact selected source")
        return .init(host: host, session: session, revision: revision, privateNames: try names(host.reader.workspaceURL))
    }

    private func prepare(_ fixture: Opened, region: PDFRect) async throws -> SanitizedRasterManifest {
        let page = try XCTUnwrap(fixture.session.pageIDs.first)
        let command = RedactionPrepareCommand(revisionID: fixture.revision,
            marks: [.init(markID: UUID(), pageID: page, target: .region(region))],
            render: .init(dpi: 72, edgeMarginPixels: 2))
        let request = OperationRequest(operationID: UUID(), sessionID: fixture.session.sessionID,
            expectedRevisionID: fixture.revision, command: .redact(command: .prepare(command)), idempotencyKey: UUID())
        let manifest = try await fixture.reader.prepareRedaction(request)
        try require(manifest.operationID == request.operationID && manifest.marks == command.marks,
                    "Production Prepare review must match its operation and marks")
        return manifest
    }

    private func applyRequest(_ fixture: Opened, _ manifest: SanitizedRasterManifest) throws -> OperationRequest {
        let digest = try manifest.manifestSHA256()
        let consent = RedactionLossConsent(manifestSHA256: digest, acknowledgedLosses: RedactionLoss.allCases,
                                           originalsAndBackupsRemainUnsanitized: true)
        return .init(operationID: UUID(), sessionID: fixture.session.sessionID, expectedRevisionID: fixture.revision,
            command: .redact(command: .apply(.init(revisionID: fixture.revision, manifestSHA256: digest,
                                                   consent: consent))), idempotencyKey: UUID())
    }

    private func apply(_ fixture: Opened, _ request: OperationRequest, _ manifest: SanitizedRasterManifest,
                       destination: FileAccessSelection? = nil) async throws -> OutputPublicationReceipt {
        try await fixture.reader.applyRedactionAndSaveCopy(request, manifest: manifest,
            destination: destination ?? .init(id: UUID(), selectedURL: fixture.destination, role: .outputWrite))
    }

    private func withSimpleReview(_ body: (Opened, SanitizedRasterManifest) async throws -> Void) async throws {
        try await withFixture(Self.simpleSource()) { host in
            let fixture = try await open(host)
            let manifest = try await prepare(fixture, region: region)
            try validateLiteralReview(manifest, fixture: fixture)
            try await assertUnpublished(fixture)
            try await body(fixture, manifest)
        }
    }

    private func withFixture<Value>(_ bytes: Data, _ body: (Host) async throws -> Value) async throws -> Value {
        let files = FileManager.default
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T081-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var mayRemove = true
        defer {
            if mayRemove {
                do { try files.removeItem(at: root) }
                catch { XCTFail("T081 owned fixture cleanup failed") }
            }
        }
        let source = root.appendingPathComponent("source.pdf")
        let outputDirectory = root.appendingPathComponent("selected", isDirectory: true)
        let workspace = root.appendingPathComponent("private", isDirectory: true)
        try bytes.write(to: source, options: .withoutOverwriting)
        try files.createDirectory(at: outputDirectory, withIntermediateDirectories: false)
        let observer = PublicationObserver()
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace), workspaceURL: workspace,
            client: DocumentWorkerClient(), grants: FileGrantStore(ioObserver: observer), ioObserver: observer)
        let host = Host(reader: reader, observer: observer, bytes: bytes, source: source, outputDirectory: outputDirectory)
        mayRemove = false
        let result: Result<Value, any Error>
        do { result = .success(try await body(host)) }
        catch { result = .failure(error) }
        try await reader.finish()
        mayRemove = true
        return try result.get()
    }

    private struct Host {
        let reader: ReaderDocumentService
        let observer: PublicationObserver
        let bytes: Data
        let source: URL
        let outputDirectory: URL
        var destination: URL { outputDirectory.appendingPathComponent("redacted.pdf") }
    }

    private struct Opened {
        let host: Host
        let session: DocumentSession
        let revision: RevisionID
        let privateNames: [String]
        var reader: ReaderDocumentService { host.reader }
        var observer: PublicationObserver { host.observer }
        var destination: URL { host.destination }
    }

    private actor PublicationObserver: FileAccessIOObserver {
        nonisolated enum Fault: Sendable { case none, sourceAccessRevoked, cancelBeforePublication, diskFull }

        private var operationID: UUID?
        private var fault: Fault = .none
        private weak var reader: ReaderDocumentService?
        private(set) var checkpoints: [FileAccessIOCheckpoint] = []

        func arm(_ operationID: UUID, fault: Fault = .none, reader: ReaderDocumentService? = nil) {
            self.operationID = operationID
            self.fault = fault
            self.reader = reader
            checkpoints = []
        }

        func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
            guard operationID == self.operationID else { return }
            checkpoints.append(checkpoint)
            switch (fault, checkpoint) {
            case (.sourceAccessRevoked, .beforeSourceRead): throw POSIXError(.EACCES)
            case (.diskFull, .beforeStageWrite): throw POSIXError(.ENOSPC)
            case (.cancelBeforePublication, .beforeAtomicPublish):
                guard let reader else { throw OperationError(code: .verificationFailed) }
                await reader.cancel(operationID)
            default: break
            }
        }
    }

    private func names(_ folder: URL) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
    }

    private func require(_ passed: Bool, _ message: String) throws {
        _ = try XCTUnwrap(passed ? true : nil, message)
    }

    private func attach(_ bytes: Data, name: String, type: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func isProfileRefusal(_ code: OperationErrorCode) -> Bool {
        code == .unsupportedContent || code == .fidelityRequiresReview
    }

    private static func simpleSource() -> Data {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 128 128] /CropBox [0 0 128 128] " +
                "/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"
        ].map { Data($0.utf8) } + [
            T021Fixture.stream(Data("BT /F1 10 Tf 16 88 Td (T081 MASKED) Tj ET\n1 0 0 rg 16 64 8 8 re f\n0 0 1 rg 124 8 4 8 re f".utf8)),
            Data("<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>".utf8),
            Data("<< /Title (T081 calibration) >>".utf8)
        ]
        return T021Fixture.write(objects: objects, info: 6).0
    }
}
#endif
