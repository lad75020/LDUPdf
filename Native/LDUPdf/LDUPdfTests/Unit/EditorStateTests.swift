import CoreGraphics
import Foundation
import XCTest
@testable import LDUPdf

/// T037 source-prepared. Parent compiles and executes these selectors; no source
/// lane result is behavioral RED or a signed-engine qualification receipt.
@MainActor final class EditorStateTests: XCTestCase {
    func testCanvasPointRoundTripsCropAndEveryRotation() throws {
        let target = CGRect(x: 27, y: 19, width: 234, height: 156)
        for rotation in [0, 90, 180, 270] {
            let geometry = PageGeometry(mediaBox: .init(x: -20, y: -30, width: 400, height: 500),
                cropBox: .init(x: 10, y: 20, width: 200, height: 300), rotationDegrees: rotation)
            let original = PDFPoint(x: 73, y: 117)
            let painted = try ReaderPageTransform.point(original, geometry: geometry, in: target)
            let hit = try ReaderPageTransform.pdfPoint(painted, geometry: geometry, in: target)
            XCTAssertEqual(hit.x, original.x, accuracy: 0.000001)
            XCTAssertEqual(hit.y, original.y, accuracy: 0.000001)
            XCTAssertThrowsError(try ReaderPageTransform.pdfPoint(.init(x: -100, y: 0), geometry: geometry, in: target))
        }
    }

    func testSelectedResourceCannotCrossDocumentRevisionOrPurpose() throws {
        let binding = OperationSourceBinding(sessionID: .init(rawValue: UUID()), revisionID: .init(rawValue: UUID()))
        let resource = EditorResource(binding: binding, purpose: .font,
            payload: .font(try T033FontResource(referenceID: UUID(), bytes: Data([0, 1, 0, 0]))), displayName: "Selected font")
        try resource.validate(binding: binding, purpose: .font)
        XCTAssertThrowsError(try resource.validate(binding: binding, purpose: .image))
        XCTAssertThrowsError(try resource.validate(binding: .init(sessionID: binding.sessionID, revisionID: .init(rawValue: UUID())), purpose: .font))
    }

    func testTextReviewKeepsExactCommandAndInvalidatesOnDraftChange() throws {
        let request = OperationRequest(operationID: UUID(), sessionID: .init(rawValue: UUID()), expectedRevisionID: .init(rawValue: UUID()),
            command: .content(command: .addText(pageID: .init(rawValue: UUID()), text: "日本語", origin: .init(x: 72, y: 650),
                style: .init(fontName: "Explicit font", fontSize: 14, color: nil, alignment: .left))), idempotencyKey: UUID())
        let command = EditorCommand(request: request, options: .text(options: try T033TextOptions(font: nil,
            frame: .init(x: 72, y: 600, width: 200, height: 80)), resource: nil))
        let accepted = try command.acceptingPreview(String(repeating: "a", count: 64))
        XCTAssertEqual(accepted.request, request)
        guard case .text(let options, _) = accepted.options else { return XCTFail("Typed text options required") }
        XCTAssertEqual(options.acceptedPreview, String(repeating: "a", count: 64))
        XCTAssertFalse(options.previewOnly)
        let editor = EditorViewModel()
        editor.draft.text = "New draft"
        XCTAssertNil(editor.preview)
        XCTAssertNil(editor.pendingSignature)
    }

    func testClosedFamilyDispatchNeverGuessesRemoveTarget() throws {
        let token = SelectionToken(sessionID: .init(rawValue: UUID()), revisionID: .init(rawValue: UUID()), pageID: .init(rawValue: UUID()),
            engineObjectLocator: "unknown:object", boundingQuads: [], contentFingerprint: String(repeating: "0", count: 64))
        XCTAssertThrowsError(try EditorOptions.forRemoval(token))
    }
}

@MainActor final class EditorTicketTests: XCTestCase {
    func testCancelAndSecondActionStayBusyUntilOwnedCallbackDrains() async throws {
        let original = snapshot()
        let started = expectation(description: "editor entered")
        let gate = EditorTestGate(started)
        let model = DocumentSessionViewModel(snapshot: original, actions: DocumentSessionActions(
            snapshot: { original }, query: { _ in throw OperationError(code: .unsupportedContent) },
            bookmark: { _ in throw OperationError(code: .unsupportedContent) },
            saveCopy: { _, _, _, _ in throw OperationError(code: .unsupportedContent) },
            close: { _, _ in }, recover: { _ in }, undo: { _, _, _, _ in original },
            cancel: { await gate.cancel($0) }, editor: { _, _, _, _ in await gate.wait() }))
        let pending = Task { try await model.editor(.metadata) }
        let entered = await XCTWaiter.fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(entered, .completed)
        XCTAssertTrue(model.presentation.isBusy)
        let ticket = model.presentation.operationID
        do { _ = try await model.editor(.metadata); XCTFail("A second operation cannot enter") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .resourceLimit) }
        await model.cancelCurrentOperation()
        XCTAssertTrue(model.presentation.isBusy)
        let cancelled = await gate.cancelled
        XCTAssertEqual(cancelled, ticket)
        await gate.complete()
        do { _ = try await pending.value; XCTFail("Cancelled response cannot publish UI state") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .cancelled) }
        XCTAssertFalse(model.presentation.isBusy)
        XCTAssertEqual(model.snapshot, original)
    }
    func testPermissionSnapshotRefusesEditBeforeSignatureAcknowledgement() throws {
        let state = snapshot(), id = UUID()
        let request = OperationRequest(operationID: id, sessionID: state.sessionID, expectedRevisionID: state.currentRevisionID!,
            command: .content(command: .setMetadata(fields: .init(title: "x", author: nil, subject: nil, keywords: nil))), idempotencyKey: UUID())
        let binding = RevisionBinding(revisionID: request.expectedRevisionID, contentHash: String(repeating: "a", count: 64))
        let source = WorkerSourceDescriptor(operationID: id, sessionID: state.sessionID, revision: binding,
            identity: .init(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: binding.contentHash), byteCount: 50)
        let denied = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none, canCopy: true,
            canEdit: false, canAnnotate: false, canFill: false, canSign: false, canPrint: true)
        XCTAssertThrowsError(try PermissionAuthorizer.warning(for: .edit, request: request, source: source,
            inspection: .init(source: source, permissions: denied, certificateSignatures: .present))) {
            XCTAssertEqual(($0 as? OperationError)?.code, .permissionDenied)
        }
    }
    private func snapshot() -> DocumentSession {
        let revision = RevisionID(rawValue: UUID()), page = PageID(rawValue: UUID())
        let hash = String(repeating: "a", count: 64)
        return DocumentSession(schemaVersion: 1, sessionID: .init(rawValue: UUID()), sourceState: .source, sourceGrantID: UUID(),
            sourceIdentity: .init(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash), importedRevisionID: revision,
            currentRevisionID: revision, savedOutputRevisionID: nil, revisions: [DocumentRevision(schemaVersion: 1, revisionID: revision,
                parentRevisionID: nil, contentHash: hash, privateRelativePath: .init(rawValue: "snapshots/source.pdf"), byteCount: 50,
                pageManifest: .init(pageIDs: [page]), createdAt: Date(timeIntervalSince1970: 0), triggeringOperationID: UUID(), verificationState: .verified)],
            pageIDs: [page], titleForUI: "Owned state fixture", dirty: false, lockState: .unlocked,
            permissionSnapshot: .init(encrypted: false, locked: false, authenticatedRole: .none, canCopy: true, canEdit: true,
                canAnnotate: true, canFill: true, canSign: true, canPrint: true), recoveryState: .none)
    }
}

/// Model timing only: this gate makes no claim about native execution/drain.
private actor EditorTestGate {
    let started: XCTestExpectation
    var continuation: CheckedContinuation<EditorServiceResult, Never>?
    var cancelled: UUID?
    init(_ started: XCTestExpectation) { self.started = started }
    func wait() async -> EditorServiceResult {
        await withCheckedContinuation { continuation in self.continuation = continuation; started.fulfill() }
    }
    func cancel(_ id: UUID) { cancelled = id }
    func complete() { continuation?.resume(returning: .elements([])); continuation = nil }
}
