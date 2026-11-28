import Foundation
import XCTest
@testable import LDUPdf

@MainActor final class T101OCRCoordinatorTests: XCTestCase {
    func testOCRProgressUsesObservedPhaseAndOnlyValidMeasuredPageCounts() {
        XCTAssertEqual(T101OCRProgress(phase: .inventory).message, "Checking OCR language availability…")
        XCTAssertEqual(T101OCRProgress(phase: .recognizing, processed: 2, total: 5).message,
                       "Recognizing text… 2 of 5 pages processed.")
        XCTAssertEqual(T101OCRProgress(phase: .verifying, processed: 5, total: 5).message, "Verifying OCR output…")
        XCTAssertEqual(T101OCRProgress(phase: .hostVerifying, processed: 5, total: 5).message,
                       "Checking the OCR output in the reader…")
        XCTAssertEqual(T101OCRProgress(phase: .committing, processed: 5, total: 5).message,
                       "Committing the verified OCR revision…")
        XCTAssertEqual(T101OCRProgress(phase: .inspecting).message, "Inspecting selected pages…")
        XCTAssertEqual(T101OCRProgress(phase: .recognizing, processed: 0).message, "Recognizing text…")
    }

    func testSignedOCRReaderInspectAndRenderCancelAfterNativeEntryAndDrain() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let client = fixture.reader.client
        for phase in [FoundationStagePhase.readerInspect, .readerRender] {
            let request = fixture.reader.localRequest(fixture.session.sessionID, fixture.revision, UUID())
            let snapshot = try await fixture.reader.store.openCommittedSnapshot(sessionID: request.sessionID,
                expectedBase: request.expectedRevisionID, operationID: request.operationID)
            defer { try? snapshot.handle.close() }
            let viewport = phase == .readerRender
                ? ReaderRenderRequest(pageID: try XCTUnwrap(fixture.session.pageIDs.first), pixelWidth: 64, pixelHeight: 64)
                : nil
            let stage = viewport != nil ? try await fixture.reader.createT101Stage() : nil
            var wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: request, sources: [snapshot.source],
                stage: .init(stageID: UUID(), resourceIdentifier: stage?.identity ?? snapshot.source.identity.resourceIdentifier,
                             byteLimit: viewport.map { Int64($0.byteCount) } ?? WorkerTransportCodec.maximumStageBytes)),
                manifest: snapshot.revision.pageManifest, phase: phase)
            wire.readerRender = viewport
            XCTAssertFalse(wire.usesT101Cancellation)
            wire.t101OCRReaderPass = true
            let admitted = try JSONDecoder().decode(FoundationStageRequest.self, from: JSONEncoder().encode(wire))
            XCTAssertTrue(admitted.usesT101Cancellation)
            XCTAssertEqual(admitted.productionOperationKind, .standard)
            XCTAssertEqual(admitted.productionOperationKind.workerSeconds, 12)
            XCTAssertEqual(admitted.productionOperationKind.hostWait(standard: .seconds(20)), .seconds(20))
            client.armFoundationForQualification(.nativeEntered)
            let task = Task {
                try await client.execute(admitted, credential: nil, sources: [snapshot.handle],
                                         stages: stage.map { [$0.handle] } ?? [])
            }
            let reached = await cancelAtNativeEntry(task, client: client, operationID: request.operationID)
            XCTAssertTrue(reached, "Never reached the signed \(phase) native hold")
            await refuses(.cancelled) { _ = try await task.value }
            XCTAssertTrue(client.foundationDrained)
            if let stage, client.foundationDrained {
                let cleaned = await fixture.reader.cleanupT101Stage(stage)
                XCTAssertTrue(cleaned)
            }
        }
        let current = try await fixture.reader.snapshot(session: fixture.session.sessionID)
        XCTAssertEqual(current.currentRevisionID, fixture.revision)
    }

    func testSignedOCRInitialInspectCancellationWithoutDrainRequiresRecovery() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let client = fixture.reader.client
        let coordinator = OCRCoordinator(reader: fixture.reader)
        let capability = try await coordinator.capabilities(fixture.session.sessionID, revision: fixture.revision)
        let runtime = try XCTUnwrap(capability.revisions.first { !$0.runtime.isEmpty })
        let language = try XCTUnwrap(runtime.runtime.first)
        client.armFoundationForQualification(.nativeEntered)
        client.alterNextFoundationReplyForQualification { bytes in
            var reply = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertNotNil(reply.removeValue(forKey: "cleanup"))
            return try JSONSerialization.data(withJSONObject: reply)
        }
        let task = Task {
            try await coordinator.apply(fixture.session.sessionID, revision: fixture.revision, pages: [0],
                mode: .searchable, language: language, visionRevision: runtime.revision, review: { _ in
                    XCTFail("Cancelled OCR must not reach consent")
                    return true
                })
        }
        let reached = await cancelAtNativeEntry(task, client: client)
        XCTAssertTrue(reached)
        await refuses(.recoveryRequired) { _ = try await task.value }
        XCTAssertFalse(client.foundationDrained)
        XCTAssertTrue(fixture.reader.cleanupUncertain)
        let current = try await fixture.reader.store.snapshot(sessionID: fixture.session.sessionID)
        XCTAssertEqual(current.currentRevisionID, fixture.revision)
        try await client.recover()
    }

    func testSignedOCRRefusalsDistinguishProviderLanguageAndQualification() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let coordinator = OCRCoordinator(reader: fixture.reader)
        let capabilities = try await coordinator.capabilities(fixture.session.sessionID, revision: fixture.revision)
        let revision = try XCTUnwrap(capabilities.revisions.first { $0.revision == 3 })
        let winAnsiLocales: Set<String> = [
            "en-US", "fr-FR", "it-IT", "de-DE", "es-ES", "pt-BR", "da-DK", "nl-NL",
            "no-NO", "nn-NO", "nb-NO", "sv-SE", "fi-FI"
        ]
        XCTAssertTrue(Set(revision.runtime).isSubset(of: winAnsiLocales))
        XCTAssertTrue(revision.runtime.contains("en-US"))
        XCTAssertTrue(revision.searchable.isEmpty && revision.editable.isEmpty)
        let cases: [(language: String, revision: Int, expected: OperationErrorCode)] = [
            ("en-US", 99, .providerUnavailable), ("en-US", 3, .providerUnqualified),
            ("tr-TR", 3, .languageUnsupported), ("cs-CZ", 3, .languageUnsupported),
            ("pl-PL", 3, .languageUnsupported), ("ro-RO", 3, .languageUnsupported)
        ]
        for mode in [OCRMode.searchable, .editable] {
            for refusal in cases {
                await refuses(refusal.expected) {
                    _ = try await coordinator.apply(fixture.session.sessionID, revision: fixture.revision, pages: [0],
                        mode: mode, language: refusal.language, visionRevision: refusal.revision, review: { _ in
                            XCTFail("Refused OCR must not reach consent")
                            return false
                        })
                }
            }
        }
        let current = try await fixture.reader.snapshot(session: fixture.session.sessionID)
        XCTAssertEqual(current.currentRevisionID, fixture.revision)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testSignatureBearingOCRRefusalsPrecedeReview() async throws {
        let fixture = try await T101HostedFixture.openSignatureBearingPDF()
        defer { fixture.remove() }
        let signatures = try await fixture.signaturePresence()
        XCTAssertEqual(signatures, .present)

        let coordinator = OCRCoordinator(reader: fixture.reader)
        let cases: [(language: String, revision: Int, expected: OperationErrorCode)] = [
            ("en-US", 99, .providerUnavailable), ("tr-TR", 99, .providerUnavailable),
            ("tr-TR", 3, .languageUnsupported), ("cs-CZ", 3, .languageUnsupported),
            ("pl-PL", 3, .languageUnsupported), ("ro-RO", 3, .languageUnsupported),
            ("en-US", 3, .providerUnqualified)
        ]
        for mode in [OCRMode.searchable, .editable] {
            for refusal in cases {
                await refuses(refusal.expected) {
                    _ = try await coordinator.apply(fixture.session.sessionID, revision: fixture.revision, pages: [1],
                        mode: mode, language: refusal.language, visionRevision: refusal.revision, review: { _ in
                            XCTFail("Refused OCR must not reach signature review")
                            return false
                        })
                }
            }
        }
        let current = try await fixture.reader.snapshot(session: fixture.session.sessionID)
        XCTAssertEqual(current.currentRevisionID, fixture.revision)
        XCTAssertEqual(current.revisions, fixture.session.revisions)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testOCREligibilityReportsMissingRequiredRevisionWithoutFallingBack() {
        let otherRevision = T101OCRLanguages(revision: 2, runtime: ["en-US"], searchable: ["en-US"], editable: ["en-US"])
        let requiredRevision = T101OCRLanguages(revision: 3, runtime: ["en-US"], searchable: [], editable: [])
        let unavailable = OCRViewModel(revisions: [otherRevision])
        let unqualified = OCRViewModel(revisions: [otherRevision, requiredRevision])
        for mode in [OCRMode.searchable, .editable] {
            unavailable.mode = mode
            unavailable.language = "en-US"
            XCTAssertNil(unavailable.eligibleRevision)
            XCTAssertEqual(unavailable.eligibilityStatus, "Required Vision OCR revision 3 is unavailable.")

            unqualified.mode = mode
            unqualified.language = "en-US"
            XCTAssertNil(unqualified.eligibleRevision)
            XCTAssertEqual(unqualified.eligibilityStatus, "The selected OCR language is not certified for this mode.")
        }
    }

    func testSignedRuntimeLanguagesAndEmptyCertification() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let capability = try await OCRCoordinator(reader: fixture.reader).capabilities(fixture.session.sessionID,
                                                                                      revision: fixture.revision)
        XCTAssertFalse(capability.revisions.flatMap(\.runtime).isEmpty)
        XCTAssertTrue(capability.revisions.allSatisfy { $0.searchable.isEmpty && $0.editable.isEmpty })
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testSignedUncertifiedMalformedStaleAndCancelledNeverCommit() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let coordinator = OCRCoordinator(reader: fixture.reader)
        let capability = try await coordinator.capabilities(fixture.session.sessionID, revision: fixture.revision)
        let runtime = try XCTUnwrap(capability.revisions.first { !$0.runtime.isEmpty })
        let language = try XCTUnwrap(runtime.runtime.first)
        for mode in [OCRMode.searchable, .editable] {
            await refuses(.providerUnqualified) {
                _ = try await coordinator.apply(fixture.session.sessionID, revision: fixture.revision,
                    pages: [0], mode: mode, language: language, visionRevision: runtime.revision, review: { _ in
                        XCTFail("Uncertified OCR must not reach consent")
                        return true
                    })
            }
        }
        await refuses(.unsupportedContent) {
            _ = try await coordinator.apply(fixture.session.sessionID, revision: fixture.revision,
                pages: [-1], mode: .searchable, language: language, visionRevision: runtime.revision, review: { _ in false })
        }
        await refuses(.unsupportedContent) {
            _ = try await coordinator.apply(fixture.session.sessionID, revision: fixture.revision,
                pages: [0, 0], mode: .editable, language: language, visionRevision: runtime.revision, review: { _ in
                    XCTFail("Duplicate OCR pages must not reach consent")
                    return true
                })
        }
        let stale = RevisionID(rawValue: UUID())
        await refuses(.revisionConflict) {
            _ = try await coordinator.apply(fixture.session.sessionID, revision: stale, pages: [0],
                mode: .searchable, language: language, visionRevision: runtime.revision, review: { _ in false })
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await coordinator.apply(fixture.session.sessionID, revision: fixture.revision, pages: [0],
                mode: .searchable, language: language, visionRevision: runtime.revision, review: { _ in false })
        }
        await refuses(.cancelled) { _ = try await task.value }
        let current = try await fixture.reader.snapshot(session: fixture.session.sessionID)
        XCTAssertEqual(current.currentRevisionID, fixture.revision)
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    func testOCRWireRejectsForgedOrStaleSignatureConsent() async throws {
        let fixture = try await T101HostedFixture.open()
        defer { fixture.remove() }
        let request = fixture.reader.localRequest(fixture.session.sessionID, fixture.revision, UUID())
        let snapshot = try await fixture.reader.store.openCommittedSnapshot(sessionID: request.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        defer { try? snapshot.handle.close() }
        let source = snapshot.source
        let selection = try fixture.reader.t101Selection(snapshot, ordinals: [0], limit: 32)
        let scan = ConversionResource(resourceID: request.operationID, format: .pdf,
            contentHash: source.revision.contentHash, byteCount: source.byteCount)
        let config = OCRConfig(selection: selection, sourceScan: scan, mode: .searchable, languages: ["en-US"],
            recognitionRevision: 3, recognitionLevel: .accurate, rasterDPI: 144)
        var wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: request, sources: [source],
            stage: .init(stageID: UUID(), resourceIdentifier: source.identity.resourceIdentifier,
                         byteLimit: WorkerTransportCodec.maximumStageBytes)), manifest: snapshot.revision.pageManifest,
            phase: .ocrApply)
        let otherRequest = fixture.reader.localRequest(request.sessionID, request.expectedRevisionID, UUID())
        let staleInput = RevisionBinding(revisionID: source.revision.revisionID, contentHash: String(repeating: "0", count: 64))
        let otherConfig = OCRConfig(selection: selection, sourceScan: scan, mode: .editable, languages: ["en-US"],
            recognitionRevision: 3, recognitionLevel: .accurate, rasterDPI: 144)
        let validWarning = SignatureInvalidationWarning(request: request, input: source.revision, action: .edit)
        func detail(_ warning: SignatureInvalidationWarning, approvedConfig: OCRConfig) -> T101StageInput {
            .init(ocr: config, ocrSignatureApproval: .init(config: approvedConfig, consent: .init(.init(acknowledging: warning))))
        }
        XCTAssertEqual(wire.productionOperationKind, .standard)
        wire.conversion = detail(validWarning, approvedConfig: config)
        try wire.validate()
        XCTAssertEqual(wire.productionOperationKind, .accurateOCR)
        XCTAssertEqual(wire.productionOperationKind.workerSeconds, 90)
        XCTAssertEqual(wire.productionOperationKind.hostWait(standard: .seconds(20)), .seconds(98))
        let capabilityWire = FoundationStageRequest(transport: wire.transport, manifest: wire.manifest, phase: .ocrCapabilities)
        XCTAssertEqual(capabilityWire.productionOperationKind.workerSeconds, 12)
        XCTAssertEqual(capabilityWire.productionOperationKind.hostWait(standard: .seconds(20)), .seconds(20))
        for forged in [
            detail(.init(request: request, input: source.revision, action: .copy), approvedConfig: config),
            detail(.init(request: otherRequest, input: source.revision, action: .edit), approvedConfig: config),
            detail(.init(request: request, input: staleInput, action: .edit), approvedConfig: config),
            detail(validWarning, approvedConfig: otherConfig)
        ] {
            XCTAssertThrowsError(try forged.validate(wire)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
            }
        }
        XCTAssertEqual(try Data(contentsOf: fixture.source), fixture.bytes)
    }

    private func cancelAtNativeEntry<Output: Sendable>(_ task: Task<Output, any Error>, client: DocumentWorkerClient,
                                                       operationID: UUID? = nil) async -> Bool {
        defer { task.cancel() }
        for _ in 0..<400 {
            if let active = client.activeT101OperationForQualification, operationID == nil || operationID == active,
               let observation = try? await client.controlFoundationForQualification(active, action: "observe"),
               observation.phase == .nativeHeld { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    private func refuses(_ code: OperationErrorCode, _ action: () async throws -> Void) async {
        do { try await action(); XCTFail("Expected \(code)") }
        catch { XCTAssertEqual((error as? OperationError)?.code, code) }
    }
}

private extension T101HostedFixture {
    static func openSignatureBearingPDF() async throws -> Self {
        let tempPath = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
        let physicalPath = tempPath.hasPrefix("/var/") ? "/private" + tempPath : tempPath
        let root = URL(fileURLWithPath: physicalPath, isDirectory: true)
            .appendingPathComponent("T103-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let source = root.appendingPathComponent("selected.pdf")
            let bytes = T048SyntheticPDF.pdf(T048SyntheticPDF.a, signed: true)
            try bytes.write(to: source)
            let work = root.appendingPathComponent("store", isDirectory: true)
            let reader = try ReaderDocumentService(store: SessionStore(rootURL: work), workspaceURL: work,
                                                   client: DocumentWorkerClient(), ioObserver: FileAccessNoopIOObserver())
            let session = try await reader.open(.init(id: UUID(), selectedURL: source, role: .sourceRead))
            return Self(root: root, source: source, bytes: bytes, reader: reader, session: session,
                        revision: try XCTUnwrap(session.currentRevisionID))
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func signaturePresence() async throws -> CertificateSignaturePresence {
        let request = reader.localRequest(session.sessionID, revision, UUID())
        let snapshot = try await reader.store.openCommittedSnapshot(sessionID: request.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        defer { try? snapshot.handle.close() }
        var wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: request, sources: [snapshot.source],
            stage: .init(stageID: UUID(), resourceIdentifier: snapshot.source.identity.resourceIdentifier,
                         byteLimit: WorkerTransportCodec.maximumStageBytes)),
            manifest: snapshot.revision.pageManifest, phase: .readerInspect)
        wire.t101OCRReaderPass = true
        let reply = try await reader.client.execute(wire, credential: nil, sources: [snapshot.handle], stages: [])
        return try XCTUnwrap(reply.inspection).policy.certificateSignatures
    }
}
