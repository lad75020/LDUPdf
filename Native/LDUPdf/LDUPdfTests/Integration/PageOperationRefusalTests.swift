import Foundation
import XCTest
@testable import LDUPdf

/// T047 admits values, not execution through legacy host actions.
@MainActor final class PageOperationRefusalTests: XCTestCase {
    func testNewFamiliesRefuseLegacyInputsWithoutChangingSessionOrFiles() async throws {
        let fixture = try await T039ReviewFixture.make()
        addTeardownBlock { try await fixture.finish() }
        let root = fixture.url("t047-refusal-store")
        let store = SessionStore(rootURL: root)
        let service = try ReaderDocumentService(store: store, workspaceURL: root, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let selection = FileAccessSelection(id: UUID(), selectedURL: fixture.url("review.pdf"), role: .sourceRead)
        let session = try await service.open(selection)
        let revision = try XCTUnwrap(session.currentRevisionID)
        let binding = OperationSourceBinding(sessionID: session.sessionID, revisionID: revision)
        let commands: [DocumentCommand] = [
            .pages(command: .delete(selection: .init(source: binding, range: .init(pageIDs: [session.pageIDs[1]])))),
            .compare(left: binding, right: binding, alignment: .pageTextRenderHeuristic)
        ]
        let output = fixture.url("t047-must-not-publish.pdf")
        let inputs: [ReaderDocumentService.Input] = [
            .query, .bookmarks, .bookmark, .history(false), .history(true), .close,
            .save(.init(id: UUID(), selectedURL: output, role: .outputWrite)), .open(selection, nil),
            .presentation(true), .render(.init(pageID: session.pageIDs[1], pixelWidth: 32, pixelHeight: 32)),
            .review(.setVisibility(annotationIDs: [UUID()], visible: false), [])
        ]
        for command in commands {
            for input in inputs {
                let request = OperationRequest(operationID: UUID(), sessionID: session.sessionID,
                    expectedRevisionID: revision, command: command, idempotencyKey: UUID())
                let admitted = try JSONDecoder().decode(OperationRequest.self, from: JSONEncoder().encode(request))
                try admitted.validate()
                var refusal: OperationErrorCode?
                do { _ = try await service.perform(admitted, input: input) }
                catch { refusal = (error as? OperationError)?.code }
                XCTAssertEqual(refusal, .unsupportedContent)
                let after = try await store.snapshot(sessionID: session.sessionID)
                XCTAssertEqual(after, session)
                XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
                XCTAssertNil(service.publicationRequiringInspection)
            }
        }
        let presentation = try await service.presentationSnapshot(session: session.sessionID, revision: revision)
        XCTAssertEqual(presentation.readOnlyData, fixture.originals["review.pdf"])
        try await fixture.auditInputs()
        try await service.close(session: session.sessionID, operationID: UUID())
    }

    func testCopyPermissionAndCertificatePresenceCannotAuthorizeNewFamilies() throws {
        let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
        let binding = OperationSourceBinding(sessionID: session, revisionID: revision)
        let hash = String(repeating: "a", count: 64)
        let commands: [DocumentCommand] = [
            .pages(command: .delete(selection: .init(source: binding, range: .init(pageIDs: [.init(rawValue: UUID())])))),
            .compare(left: binding, right: binding, alignment: .pageTextRenderHeuristic)
        ]
        for command in commands {
            let request = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                command: command, idempotencyKey: UUID())
            try request.validate()
            let source = WorkerSourceDescriptor(operationID: request.operationID, sessionID: session,
                revision: .init(revisionID: revision, contentHash: hash),
                identity: .init(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash), byteCount: 1)
            let permissions = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none,
                canCopy: true, canEdit: false, canAnnotate: false, canFill: false, canSign: false, canPrint: true)
            for presence in [CertificateSignaturePresence.absent, .present] {
                let inspection = PermissionInspection(source: source, permissions: permissions, certificateSignatures: presence)
                XCTAssertThrowsError(try PermissionAuthorizer.warning(for: .copy, request: request, source: source, inspection: inspection)) {
                    XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
                }
            }
        }
    }
}
