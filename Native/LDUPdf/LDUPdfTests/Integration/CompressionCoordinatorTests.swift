import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

@MainActor final class CompressionCoordinatorTests: XCTestCase {
    func testCompressionTransportRequiresDedicatedPhaseAndBoundSourceBeforeExecution() throws {
        let wire = try compressionWire()
        let bytes = try JSONEncoder().encode(wire)
        XCTAssertEqual(try WorkerTransportCodec.decode(FoundationStageRequest.self, bytes), wire)
        XCTAssertTrue(wire.usesT101Cancellation)
        XCTAssertEqual(wire.productionOperationKind.workerSeconds, 12)
        XCTAssertThrowsError(try WorkerTransportCodec.validate(wire.transport))
        XCTAssertThrowsError(try WorkerTransportCodec.decodeRequest(JSONEncoder().encode(wire.transport)))
        XCTAssertThrowsError(try wire.validateForWorkerExecution(hasCredential: true))
        let otherPhase = FoundationStageRequest(transport: wire.transport, manifest: wire.manifest, phase: .roundTrip)
        XCTAssertThrowsError(try otherPhase.validate())
        let withSideband = FoundationStageRequest(transport: wire.transport, manifest: wire.manifest,
            phase: .compression, readerBookmarks: [])
        XCTAssertThrowsError(try withSideband.validate())
        XCTAssertThrowsError(try compressionWire(sourceBytes: Int64(CompressionPreview.maximumPDFBytes) + 1).validate())
    }

    func testStrictCompressionReplyBindsMeasurementsAndRejectsOtherPayloads() throws {
        let wire = try compressionWire()
        let source = try XCTUnwrap(wire.transport.sources.first)
        guard case .compress(let request) = wire.transport.operation.command else {
            return XCTFail("Missing compression command")
        }
        let permissions = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none,
            canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
        let inspection = FoundationStageInspection(source: source, permissions: permissions,
            securityRevision: -1, authoredPermissions: 0, signatureCount: 0, certificationPermissions: [], pageCount: 1)
        let receipt = WorkerStageReceipt(contentHash: String(repeating: "b", count: 64), byteCount: 96)
        let stageID = wire.transport.stage.stageID
        let cleanup = FoundationStageCleanup(operationID: source.operationID, stageID: stageID, received: 2, closed: 2)
        let sourceSize = CompressionPreview.PixelSize(width: 2, height: 2)
        let candidateSize = CompressionPreview.PixelSize(width: 1, height: 1)
        var reply = FoundationStageReply(operationID: source.operationID, sessionID: source.sessionID,
            revision: source.revision, stageID: stageID, inspection: inspection, stage: receipt, error: nil, cleanup: cleanup)
        reply.compressionPreview = CompressionPreview(request: request, sourceSHA256: source.revision.contentHash,
            candidateSHA256: receipt.contentHash, sourceBytes: Int(source.byteCount), candidateBytes: Int(receipt.byteCount),
            pageCount: 1, objectCount: 5, losslesslyReencodedStreams: 0, image: .init(
                sourceSize: sourceSize, candidateSize: candidateSize, channels: 1,
                source: .init(size: sourceSize, samples: Data(repeating: 0, count: 4)),
                candidate: .init(size: candidateSize, samples: Data([0])),
                meanAbsoluteSampleError: 0, maximumAbsoluteSampleError: 0, changedSampleCount: 0))
        let encoded = try JSONEncoder().encode(reply)
        XCTAssertEqual(try FoundationStageReply.decode(encoded, for: wire), reply)

        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let preview = try XCTUnwrap(envelope["compressionPreview"] as? [String: Any])
        let image = try XCTUnwrap(preview["image"] as? [String: Any])
        for (key, value) in [("channels", 4), ("changedSampleCount", 5), ("meanAbsoluteSampleError", 256)] {
            var invalidImage = image
            invalidImage[key] = value
            var invalidPreview = preview
            invalidPreview["image"] = invalidImage
            var invalid = envelope
            invalid["compressionPreview"] = invalidPreview
            XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: invalid), for: wire), key)
        }
        var invalid = envelope
        var invalidPreview = preview
        var invalidImage = image
        var thumbnail = try XCTUnwrap(image["source"] as? [String: Any])
        thumbnail["unrelated"] = 1
        invalidImage["source"] = thumbnail
        invalidPreview["image"] = invalidImage
        invalid["compressionPreview"] = invalidPreview
        XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: invalid), for: wire))

        invalid = envelope
        invalidPreview = preview
        invalidPreview["candidateBytes"] = 95
        invalid["compressionPreview"] = invalidPreview
        XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: invalid), for: wire))
        invalid = envelope
        invalid["error"] = ["code": OperationErrorCode.cancelled.rawValue]
        XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: invalid), for: wire))
        invalid = envelope
        invalid.removeValue(forKey: "cleanup")
        XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: invalid), for: wire))
    }

    func testSignedPreviewBindsMeasuredBytesAndLeavesCurrentRevisionAndFilesUnchanged() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let coordinator = CompressionCoordinator(reader: fixture.reader)
        let entries = try workspaceEntries(fixture)
        let prepared = try await coordinator.preview(fixture.session.sessionID, revision: fixture.revision,
            settings: .lossless)

        XCTAssertEqual(prepared.preview.request, .init(revisionID: fixture.revision, settings: .lossless))
        XCTAssertEqual(prepared.preview.sourceBytes, fixture.bytes.count)
        XCTAssertEqual(prepared.preview.sourceSHA256, FoundationStageHostIO.hash(fixture.bytes))
        XCTAssertEqual(prepared.preview.candidateBytes, prepared.pdfBytes.count)
        XCTAssertEqual(prepared.preview.candidateSHA256, FoundationStageHostIO.hash(prepared.pdfBytes))
        XCTAssertEqual(prepared.preview.pageCount, fixture.session.pageIDs.count)
        XCTAssertEqual(PDFDocument(data: prepared.pdfBytes)?.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "First")
        XCTAssertNil(prepared.preview.image)
        XCTAssertTrue(fixture.reader.client.foundationDrained)
        XCTAssertEqual(try workspaceEntries(fixture), entries)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
        let current = try await fixture.reader.snapshot(session: fixture.session.sessionID)
        XCTAssertEqual(current.currentRevisionID, fixture.revision)
    }

    func testSignedLossyPreviewCarriesMeasuredSamplesForExactSettings() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let pixels = Data([16, 48, 176, 208, 16, 48, 176, 208, 16, 48, 176, 208, 16, 48, 176, 208])
        let source = CompressionServiceTests.imagePDF(width: 4, height: 4, samples: pixels)
        let selected = fixture.root.appendingPathComponent("image.pdf")
        try source.write(to: selected)
        let session = try await fixture.reader.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead))
        let revision = try XCTUnwrap(session.currentRevisionID)
        let entries = try workspaceEntries(fixture)
        let coordinator = CompressionCoordinator(reader: fixture.reader)
        let fine = CompressionSettings.lossy(try .init(imageQuality: 1, maximumImageDPI: 36))
        let coarse = CompressionSettings.lossy(try .init(imageQuality: 0, maximumImageDPI: 36))
        let first = try await coordinator.preview(session.sessionID, revision: revision, settings: fine)
        let second = try await coordinator.preview(session.sessionID, revision: revision, settings: coarse)

        XCTAssertEqual(first.preview.request.settings, fine)
        XCTAssertEqual(second.preview.request.settings, coarse)
        XCTAssertEqual(first.preview.image?.source.samples, pixels)
        XCTAssertEqual(first.preview.image?.candidate.samples, Data([32, 192, 32, 192]))
        XCTAssertEqual(second.preview.image?.candidate.samples, Data([0, 255, 0, 255]))
        XCTAssertEqual(first.preview.image?.meanAbsoluteSampleError, 16)
        XCTAssertEqual(second.preview.image?.maximumAbsoluteSampleError, 79)
        XCTAssertEqual(first.preview.candidateSHA256, FoundationStageHostIO.hash(first.pdfBytes))
        XCTAssertEqual(second.preview.candidateSHA256, FoundationStageHostIO.hash(second.pdfBytes))
        XCTAssertNotEqual(first.pdfBytes, second.pdfBytes)
        XCTAssertEqual(try workspaceEntries(fixture), entries)
        XCTAssertEqual(try Data(contentsOf: selected), source)
        XCTAssertTrue(fixture.reader.client.foundationDrained)
    }

    #if DEBUG
    func testSignedCancellationBeforeWriteAfterWriteAndAtDrainDiscardsPrivateStage() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let client = fixture.reader.client
        let coordinator = CompressionCoordinator(reader: fixture.reader)
        let entries = try workspaceEntries(fixture)
        let checkpoints: [(FoundationQualificationMode, FoundationQualificationPhase, Bool, Int)] = [
            (.nativeEntered, .nativeHeld, false, 0), (.afterWrite, .writeHeld, true, 1),
            // The shared DEBUG beforeClose seam forces a putative failure and
            // rolls back the written stage before holding descriptor closure.
            (.beforeClose, .closeHeld, true, 1)
        ]
        for (mode, phase, shouldHaveWritten, rollbacks) in checkpoints {
            client.armFoundationForQualification(mode)
            let work = Task {
                try await coordinator.preview(fixture.session.sessionID, revision: fixture.revision, settings: .lossless)
            }
            do {
                let held = try await waitFor(client) { $0.phase == phase }
                XCTAssertEqual(held.wrote, shouldHaveWritten)
                XCTAssertEqual(held.watchdogKind, .standard)
                XCTAssertFalse(client.foundationDrained)

                work.cancel()
                if phase == .closeHeld {
                    _ = try await waitFor(client) { $0.phase == phase && $0.cancellationRequested == true }
                    _ = try await client.controlFoundationForQualification(held.operationID, action: "release")
                }
                do {
                    _ = try await work.value
                    XCTFail("Cancelled compression returned a preview at \(phase)")
                } catch let error as OperationError {
                    XCTAssertEqual(error.code, .cancelled)
                }
                let terminal = try XCTUnwrap(client.lastFoundationObservationForQualification)
                XCTAssertEqual(terminal.operationID, held.operationID)
                XCTAssertEqual(terminal.rollbackAttempts, rollbacks, "Rollback at \(phase)")
                XCTAssertEqual(terminal.closedHandles, 2)
                XCTAssertTrue(client.foundationDrained)
                XCTAssertEqual(try workspaceEntries(fixture), entries)
                XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
            } catch {
                work.cancel()
                if let id = client.activeT101OperationForQualification {
                    _ = try? await client.controlFoundationForQualification(id, action: "release")
                }
                _ = await work.result
                throw error
            }
        }
    }

    private func waitFor(_ client: DocumentWorkerClient,
                         matching: (FoundationQualificationObservation) -> Bool) async throws -> FoundationQualificationObservation {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if let id = client.activeT101OperationForQualification {
                do {
                    if let value = try await client.controlFoundationForQualification(id, action: "observe"), matching(value) {
                        return value
                    }
                } catch let error as OperationError where error.code == .resourceLimit { }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw OperationError(code: .verificationFailed)
    }
    #endif

    private func workspaceEntries(_ fixture: T101HostedFixture) throws -> [String] {
        let store = fixture.root.appendingPathComponent("store", isDirectory: true)
        return try FileManager.default.contentsOfDirectory(atPath: store.path).sorted()
    }

    private func compressionWire(sourceBytes: Int64 = 128) throws -> FoundationStageRequest {
        let session = SessionID(rawValue: UUID())
        let revision = RevisionBinding(revisionID: RevisionID(rawValue: UUID()), contentHash: String(repeating: "a", count: 64))
        let settings = try LossyCompressionSettings(imageQuality: 1, maximumImageDPI: 72)
        let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision.revisionID,
            command: .compress(.init(revisionID: revision.revisionID, settings: .lossy(settings))), idempotencyKey: UUID())
        let identity = SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: revision.contentHash)
        let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
            revision: revision, identity: identity, byteCount: sourceBytes)
        return FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: [source],
            stage: .init(stageID: UUID(), resourceIdentifier: Data(repeating: 2, count: 16), byteLimit: 1024)),
            manifest: .init(pageIDs: [.init(rawValue: UUID())]), phase: .compression)
    }
}
