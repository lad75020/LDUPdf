import Foundation
import XCTest
@testable import LDUPdf

/// Authored qualification selectors, UNEXECUTED. Uses the shipping signed v2
/// selector and the exact injected store; no successful mock reader binding.
@MainActor final class ReaderIntegrationQualificationTests: XCTestCase {
    func testSignedSelectedImportQuerySteppingAndCanonicalStoreRemainReadOnly() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("reader-store")
        let store = SessionStore(rootURL: root)
        let client = DocumentWorkerClient()
        let reader = try ReaderDocumentService(store: store, workspaceURL: root, client: client)
        let session = try await reader.open(FileAccessSelection(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        XCTAssertEqual(session.pageIDs.count, 3)
        let revision = try XCTUnwrap(session.currentRevisionID)
        func request(_ command: ReaderCommand) -> OperationRequest {
            OperationRequest(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: revision,
                command: .reader(command: command), idempotencyKey: UUID())
        }
        let imported = try await store.snapshot(sessionID: session.sessionID)
        XCTAssertEqual(imported, session)
        let result = try await reader.query(request(.search(phrase: "ordinary literal phrase")))
        XCTAssertEqual(result.matches.map(\.pageID), [session.pageIDs[0], session.pageIDs[2]])
        let stepped = try await reader.query(request(.step(resultSetID: result.resultSetID, fromIndex: 0, delta: 1)))
        XCTAssertEqual(stepped.anchor?.pageID, session.pageIDs[2])
        let outlines = try await reader.bookmarks(session: session.sessionID, revision: revision)
        XCTAssertTrue(outlines.isEmpty)
        let unchanged = try await store.snapshot(sessionID: session.sessionID)
        XCTAssertEqual(unchanged, session)
        let original = try await files.read("a.pdf")
        XCTAssertEqual(original, files.originals["a.pdf"])
        XCTAssertTrue(client.foundationDrained)
    }

    func testSignedReadOnlyStaleAndPrecancelledRequestsPreserveCanonicalSession() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("reader-store")
        let store = SessionStore(rootURL: root)
        let client = DocumentWorkerClient()
        let reader = try ReaderDocumentService(store: store, workspaceURL: root, client: client)
        let session = try await reader.open(FileAccessSelection(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        let revision = try XCTUnwrap(session.currentRevisionID)
        let stale = OperationRequest(operationID: UUID(), sessionID: session.sessionID,
            expectedRevisionID: RevisionID(rawValue: UUID()), command: .reader(command: .search(phrase: "phrase")), idempotencyKey: UUID())
        do { _ = try await reader.query(stale); XCTFail("Stale request accepted") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        let request = OperationRequest(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: revision,
            command: .reader(command: .search(phrase: "phrase")), idempotencyKey: UUID())
        let cancelled = Task { @MainActor () -> OperationErrorCode? in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await reader.query(request); return nil }
            catch { return (error as? OperationError)?.code }
        }
        let code = await cancelled.value
        XCTAssertEqual(code, .cancelled)
        let unchanged = try await store.snapshot(sessionID: session.sessionID)
        XCTAssertEqual(unchanged, session)
        XCTAssertTrue(client.foundationDrained)
    }

    func testReaderPhaseCommandManifestAndOutlineMapAdmissionIsClosed() throws {
        let page = PageID(rawValue: UUID())
        let manifest = PageManifest(pageIDs: [page])
        let inspect = request(.describe, phase: .readerInspect, manifest: PageManifest(pageIDs: []))
        XCTAssertNoThrow(try inspect.validate())
        XCTAssertFalse(inspect.phase.requiresStage)
        let query = request(.search(phrase: "literal"), phase: .readerQuery, manifest: manifest)
        XCTAssertNoThrow(try query.validate())
        XCTAssertFalse(query.phase.requiresStage)
        XCTAssertThrowsError(try request(.describe, phase: .readerQuery, manifest: manifest).validate())
        XCTAssertThrowsError(try request(.search(phrase: "x"), phase: .readerInspect, manifest: manifest).validate())
        XCTAssertThrowsError(try request(.view(state: .init(display: .singlePage, zoom: 1, fit: .none, appearance: .system)),
            phase: .readerQuery, manifest: manifest).validate())
        XCTAssertThrowsError(try request(.search(phrase: "x"), phase: .readerQuery, manifest: PageManifest(pageIDs: [])).validate())
        let bookmark = ReaderBookmark(id: UUID(), title: "Chapter", anchor: ReaderAnchor(pageID: page, point: PDFPoint(x: 10, y: 20)))
        let mutate = request(.renameBookmark(id: bookmark.id, title: "Renamed"), phase: .readerBookmark,
            manifest: manifest, bookmarks: [bookmark])
        XCTAssertTrue(mutate.phase.requiresStage)
        XCTAssertEqual(try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONEncoder().encode(mutate)), mutate)
        for key in ["unexpected", "readerBookmarks", "consent"] {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(query)) as? [String: Any])
            if key == "unexpected" { object[key] = true } else { object[key] = NSNull() }
            XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONSerialization.data(withJSONObject: object)))
        }
        for version in [0, 1, 3] {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(inspect)) as? [String: Any])
            object["schemaVersion"] = version
            XCTAssertThrowsError(try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONSerialization.data(withJSONObject: object)))
        }
        var legacyMap = FoundationStageRequest(transport: query.transport, manifest: manifest, phase: .inspect,
            readerBookmarks: [bookmark])
        XCTAssertThrowsError(try legacyMap.validate())
        // Preserve a closed import: an outline map cannot precede its actual pages.
        legacyMap = request(.describe, phase: .readerInspect, manifest: PageManifest(pageIDs: []), bookmarks: [])
        XCTAssertThrowsError(try legacyMap.validate())
        for json in [#"{"id":"00000000-0000-0000-0000-000000000001","title":"x","anchor":null}"#,
                     #"{"describe":{"destination":"/tmp/not-a-capability"}}"#] {
            if json.contains("describe") {
                XCTAssertThrowsError(try WorkerTransportCodec.decode(ReaderCommand.self, Data(json.utf8)))
            } else {
                XCTAssertThrowsError(try WorkerTransportCodec.decode(ReaderBookmark.self, Data(json.utf8)))
            }
        }
    }

    func testReaderReplyRejectsWrongCorrelationMissingMetadataAndMixedVariants() throws {
        let request = request(.describe, phase: .readerInspect, manifest: PageManifest(pageIDs: []))
        let source = request.transport.sources[0]
        let inspection = FoundationStageInspection(source: source,
            permissions: PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none,
                canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true),
            securityRevision: -1, authoredPermissions: 0, signatureCount: 0, certificationPermissions: [], pageCount: 1)
        let ack = FoundationStageCleanup(operationID: source.operationID, stageID: request.transport.stage.stageID, received: 1, closed: 1)
        var reply = FoundationStageReply(operationID: source.operationID, sessionID: source.sessionID,
            revision: source.revision, stageID: request.transport.stage.stageID, inspection: inspection, stage: nil, error: nil, cleanup: ack)
        XCTAssertThrowsError(try reply.validate(for: request))
        reply.readerDescription = ReaderDocumentDescription(manifest: PageManifest(pageIDs: [PageID(rawValue: UUID())]),
            geometry: [PageGeometry(mediaBox: PDFRect(x: 0, y: 0, width: 612, height: 792),
                cropBox: PDFRect(x: 0, y: 0, width: 612, height: 792), rotationDegrees: 0)])
        reply.readerBookmarks = []
        XCTAssertNoThrow(try reply.validate(for: request))
        let bytes = try JSONEncoder().encode(reply)
        XCTAssertEqual(try FoundationStageReply.decode(bytes, for: request), reply)
        for field in ["operationID", "stageID", "unknownResult", "readerQuery", "cleanup"] {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            switch field {
            case "operationID", "stageID": object[field] = UUID().uuidString
            case "readerQuery", "cleanup": object[field] = NSNull()
            default: object[field] = true
            }
            XCTAssertThrowsError(try FoundationStageReply.decode(JSONSerialization.data(withJSONObject: object), for: request))
        }
        reply.readerQuery = ReaderQueryResult(resultSetID: UUID(), sessionID: source.sessionID,
            revisionID: source.revision.revisionID, matches: [], anchor: nil,
            view: ReaderViewState(display: .singlePage, zoom: 1, fit: .none, appearance: .system))
        XCTAssertThrowsError(try reply.validate(for: request))
    }

    private func request(_ command: ReaderCommand, phase: FoundationStagePhase, manifest: PageManifest,
                         bookmarks: [ReaderBookmark]? = nil) -> FoundationStageRequest {
        let operation = OperationRequest(operationID: UUID(), sessionID: SessionID(rawValue: UUID()),
            expectedRevisionID: RevisionID(rawValue: UUID()), command: .reader(command: command), idempotencyKey: UUID())
        let hash = String(repeating: "a", count: 64)
        let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: operation.sessionID,
            revision: RevisionBinding(revisionID: operation.expectedRevisionID, contentHash: hash),
            identity: SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash), byteCount: 100)
        return FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [source],
            stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: Data(repeating: 2, count: 16), byteLimit: 1_024)),
            manifest: manifest, phase: phase, readerBookmarks: bookmarks)
    }
}
