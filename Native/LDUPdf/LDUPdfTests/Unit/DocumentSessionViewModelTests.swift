import Foundation
import XCTest
@testable import LDUPdf

/// State/routing tests only. These dependencies do not produce or qualify PDFs.
@MainActor
final class DocumentSessionViewModelTests: XCTestCase {
    func testViewRoutingLeavesSnapshotUntouchedAndReportsFocus() async throws {
        let original = t025Session()
        let calls = T025Calls()
        let state = ReaderViewState(display: .twoUp, zoom: 1.75, fit: .width, appearance: .dark)
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            query: { request in
                await calls.record(request)
                return t025Query(original, view: state)
            }))
        model.reportFocus(.search)
        try await model.route(.view(state: state))
        let requests = await calls.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.sessionID, original.sessionID)
        XCTAssertEqual(requests.first?.expectedRevisionID, original.currentRevisionID)
        XCTAssertEqual(requests.first?.command, .reader(command: .view(state: state)))
        XCTAssertEqual(model.snapshot, original)
        XCTAssertEqual(model.viewState, state)
        XCTAssertEqual(model.presentation.focus, .search)
        XCTAssertFalse(model.presentation.isBusy)
        XCTAssertFalse(model.allowsSourceAutosave)
        XCTAssertFalse(model.allowsPDFViewDocumentWrites)
    }

    func testPendingCancelKeepsBusyUntilRealReplyAndIgnoresCancelledResult() async throws {
        let original = t025Session()
        let started = expectation(description: "query action entered")
        let gate = T025Gate<ReaderQueryResult>(started)
        let calls = T025Calls()
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            query: { request in await calls.record(request); return try await gate.wait() },
            cancel: { await calls.cancel($0) }))
        let pending = Task { try await model.route(.search(phrase: "literal")) }
        await waitForAction(started)
        XCTAssertTrue(model.presentation.isBusy)
        let operationID = model.presentation.operationID
        await model.cancelCurrentOperation()
        XCTAssertTrue(model.presentation.isBusy)
        XCTAssertTrue(model.presentation.cancellationRequested)
        let cancelled = await calls.cancelled
        XCTAssertEqual(cancelled, operationID.map { [$0] } ?? [])
        await gate.complete(.success(t025Query(original)))
        await assertCode(.cancelled) { try await pending.value }
        XCTAssertFalse(model.presentation.isBusy)
        XCTAssertNil(model.queryResult)
        XCTAssertEqual(model.snapshot, original)
    }

    func testRefreshFencesLateQueryEvenWhenRevisionIsUnchanged() async throws {
        let original = t025Session()
        let later = t025State(original, locked: true)
        let started = expectation(description: "query action entered")
        let gate = T025Gate<ReaderQueryResult>(started)
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            snapshot: { later }, query: { _ in try await gate.wait() }))
        let pending = Task { try await model.route(.search(phrase: "literal")) }
        await waitForAction(started)
        try await model.refresh()
        XCTAssertEqual(model.snapshot, later)
        XCTAssertTrue(model.presentation.isBusy)
        await gate.complete(.success(t025Query(original)))
        await assertCode(.revisionConflict) { try await pending.value }
        XCTAssertEqual(model.snapshot, later)
        XCTAssertTrue(model.presentation.isLocked)
        XCTAssertNil(model.queryResult)
        XCTAssertFalse(model.presentation.isBusy)
        XCTAssertNil(model.presentation.errorCode, "Stale callbacks must not change later presentation")
    }

    func testStaleMutationCannotReplaceNewerSnapshot() async throws {
        let original = t025Session()
        let newer = t025State(original, append: t025Revision(parent: original.currentRevisionID))
        let stale = t025State(original, append: t025Revision(parent: original.currentRevisionID))
        let started = expectation(description: "bookmark action entered")
        let gate = T025Gate<DocumentSession>(started)
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            snapshot: { newer }, bookmark: { _ in try await gate.wait() }))
        let pending = Task { try await model.route(.removeBookmark(id: UUID())) }
        await waitForAction(started)
        try await model.refresh()
        await gate.complete(.success(stale))
        await assertCode(.revisionConflict) { try await pending.value }
        XCTAssertEqual(model.snapshot, newer)
        XCTAssertNil(model.presentation.errorCode)
    }

    func testFailedAndUncertainSavePreserveDirtySnapshotAndDoNotClose() async throws {
        for code in [OperationErrorCode.nameCollision, .verificationFailed, .recoveryRequired] {
            let original = t025Session(dirty: true)
            let calls = T025Calls()
            let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
                saveCopy: { _, _, _, _ in throw OperationError(code: code) },
                close: { id, _ in await calls.close(id) }))
            let request = try model.requestClose()
            await assertCode(code) { try await model.resolveClose(.saveNewCopy(t025Selection()), for: request) }
            XCTAssertEqual(model.snapshot, original)
            XCTAssertTrue(model.presentation.isDirty)
            XCTAssertEqual(model.presentation.errorCode, code)
            XCTAssertFalse(model.presentation.isBusy)
            let closed = await calls.closed
            XCTAssertTrue(closed.isEmpty)
        }
    }

    func testBookmarkUndoRedoAndExplicitSaveUseExpectedRevision() async throws {
        let original = t025Session()
        let edited = t025State(original, append: t025Revision(parent: original.currentRevisionID))
        let saved = t025State(edited, saved: true)
        let calls = T025Calls()
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            bookmark: { request in await calls.record(request); return edited },
            saveCopy: { id, revision, selection, _ in
                await calls.save(id, revision, selection.id); return saved
            }, undo: { id, revision, redo, _ in
                await calls.history(id, revision, redo); return redo ? edited : original
            }))
        try await model.route(.renameBookmark(id: UUID(), title: "Chapter"))
        XCTAssertEqual(model.snapshot, edited)
        try await model.undo()
        XCTAssertEqual(model.snapshot, original)
        try await model.redo()
        XCTAssertEqual(model.snapshot, edited)
        let selection = t025Selection()
        try await model.saveAs(selection)
        XCTAssertEqual(model.snapshot, saved)
        let history = await calls.historyRequests
        XCTAssertEqual(history.map(\.revision), [edited.currentRevisionID, original.currentRevisionID].compactMap { $0 })
        XCTAssertEqual(history.map(\.redo), [false, true])
        let saves = await calls.saves
        XCTAssertEqual(saves.first?.session, original.sessionID)
        XCTAssertEqual(saves.first?.revision, edited.currentRevisionID)
        XCTAssertEqual(saves.first?.selection, selection.id)
    }

    func testLockedAndRecoveryStatesRefuseDispatchAndRecoveryNeverReplays() async throws {
        let locked = t025Session(locked: true)
        let model = DocumentSessionViewModel(snapshot: locked, actions: t025Actions(locked))
        await assertCode(.passwordRequired) { try await model.route(.search(phrase: "literal")) }
        XCTAssertEqual(model.snapshot, locked)
        let original = t025Session(recovery: .required)
        let recovered = t025Session(id: original.sessionID, revision: original.revisions[0])
        let calls = T025Calls()
        let recovering = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            snapshot: { recovered }, query: { request in await calls.record(request); return t025Query(recovered) },
            recover: { _ in await calls.recover() }))
        await assertCode(.recoveryRequired) { try await recovering.route(.search(phrase: "literal")) }
        let request = try recovering.requestClose()
        XCTAssertTrue(request.requiresRecovery)
        try await recovering.resolveClose(.recover, for: request)
        XCTAssertEqual(recovering.snapshot, recovered)
        let requests = await calls.requests, recoveries = await calls.recoveries
        XCTAssertTrue(requests.isEmpty)
        XCTAssertEqual(recoveries, 1)
        XCTAssertFalse(recovering.presentation.isClosed)
    }

    func testCloseCancelDiscardAndStaleDecisionAreExplicit() async throws {
        let original = t025Session(dirty: true)
        let calls = T025Calls()
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            close: { id, _ in await calls.close(id) }))
        let request = try model.requestClose()
        XCTAssertTrue(request.requiresSaveCopy)
        try await model.resolveClose(.cancel, for: request)
        XCTAssertFalse(model.presentation.isClosed)
        try await model.refresh()
        await assertCode(.revisionConflict) { try await model.resolveClose(.discard, for: request) }
        let current = try model.requestClose()
        try await model.resolveClose(.discard, for: current)
        XCTAssertTrue(model.presentation.isClosed)
        XCTAssertEqual(model.snapshot, original, "Discard does not rewrite snapshot metadata")
        let closed = await calls.closed
        XCTAssertEqual(closed, [original.sessionID])
    }

    func testForeignQueryReplyFailsWithoutChangingSnapshot() async throws {
        let original = t025Session()
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            query: { _ in t025Query(t025Session()) }))
        await assertCode(.revisionConflict) { try await model.route(.search(phrase: "literal")) }
        XCTAssertNil(model.queryResult)
        XCTAssertEqual(model.snapshot, original)
    }

    func testPendingFailureRefusesSecondCommandAndReleasesBusyAfterReply() async throws {
        let original = t025Session()
        let started = expectation(description: "query action entered")
        let gate = T025Gate<ReaderQueryResult>(started)
        let calls = T025Calls()
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            query: { request in await calls.record(request); return try await gate.wait() }))
        let pending = Task { try await model.route(.search(phrase: "literal")) }
        await waitForAction(started)
        await assertCode(.resourceLimit) { try await model.route(.search(phrase: "second")) }
        let requests = await calls.requests
        XCTAssertEqual(requests.count, 1)
        await gate.complete(.failure(OperationError(code: .workerCrashed)))
        await assertCode(.workerCrashed) { try await pending.value }
        XCTAssertEqual(model.snapshot, original)
        XCTAssertFalse(model.presentation.isBusy)
        XCTAssertTrue(model.presentation.requiresRecovery)
        XCTAssertEqual(model.presentation.errorCode, .workerCrashed)
        XCTAssertEqual(model.presentation.focus, .recovery)
    }

    func testLateFailureCannotReplaceRefreshedPresentation() async throws {
        let original = t025Session()
        let later = t025State(original, locked: true)
        let started = expectation(description: "query action entered")
        let gate = T025Gate<ReaderQueryResult>(started)
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            snapshot: { later }, query: { _ in try await gate.wait() }))
        let pending = Task { try await model.route(.search(phrase: "literal")) }
        await waitForAction(started)
        try await model.refresh()
        await gate.complete(.failure(OperationError(code: .workerCrashed)))
        await assertCode(.workerCrashed) { try await pending.value }
        XCTAssertEqual(model.snapshot, later)
        XCTAssertNil(model.presentation.errorCode)
        XCTAssertFalse(model.presentation.requiresRecovery)
        XCTAssertEqual(model.presentation.announcement, .ready)
    }

    func testTaskCancelledReplyDoesNotApplyDisplayState() async throws {
        let original = t025Session()
        let started = expectation(description: "query action entered")
        let gate = T025Gate<ReaderQueryResult>(started)
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            query: { _ in try await gate.wait() }))
        let pending = Task { try await model.route(.search(phrase: "literal")) }
        await waitForAction(started)
        pending.cancel()
        XCTAssertTrue(model.presentation.isBusy)
        await gate.complete(.success(t025Query(original)))
        await assertCode(.cancelled) { try await pending.value }
        XCTAssertEqual(model.snapshot, original)
        XCTAssertNil(model.queryResult)
        XCTAssertFalse(model.presentation.isBusy)
    }

    func testSaveNewCopyCloseWaitsForReceiptAndRejectsUnconfirmedCleanState() async throws {
        let original = t025Session(dirty: true)
        let saved = t025State(original, saved: true)
        let started = expectation(description: "save action entered")
        let gate = T025Gate<DocumentSession>(started)
        let calls = T025Calls()
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            saveCopy: { _, _, _, _ in try await gate.wait() }, close: { id, _ in await calls.close(id) }))
        let request = try model.requestClose()
        let pending = Task { try await model.resolveClose(.saveNewCopy(t025Selection()), for: request) }
        await waitForAction(started)
        XCTAssertEqual(model.snapshot, original)
        XCTAssertTrue(model.presentation.isBusy)
        let before = await calls.closed
        XCTAssertTrue(before.isEmpty)
        await gate.complete(.success(saved))
        try await pending.value
        XCTAssertEqual(model.snapshot, saved)
        XCTAssertTrue(model.presentation.isClosed)
        XCTAssertFalse(model.presentation.isBusy)
        let after = await calls.closed
        XCTAssertEqual(after, [original.sessionID])

        let uncertain = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            saveCopy: { _, _, _, _ in original }))
        await assertCode(.verificationFailed) { try await uncertain.saveAs(t025Selection()) }
        XCTAssertEqual(uncertain.snapshot, original)
        XCTAssertTrue(uncertain.presentation.isDirty)
    }

    func testExplicitSaveTicketCancellationCannotCancelLaterDriverRequest() async throws {
        let original = t025Session(dirty: true)
        let firstStarted = expectation(description: "first save driver entered")
        let secondStarted = expectation(description: "second save driver entered")
        let firstGate = T025Gate<DocumentSession>(firstStarted)
        let secondGate = T025Gate<DocumentSession>(secondStarted)
        let driver = T025CorrelatedDriver(first: firstGate, second: secondGate)
        let model = DocumentSessionViewModel(snapshot: original, actions: t025Actions(original,
            saveCopy: { _, _, _, operationID in try await driver.save(operationID) },
            cancel: { await driver.cancel($0) }))
        let first = Task { try await model.saveAs(t025Selection()) }
        await waitForAction(firstStarted)
        let firstID = try XCTUnwrap(model.presentation.operationID)
        let firstDriverID = await driver.activeID
        XCTAssertEqual(firstDriverID, firstID)
        await model.cancelCurrentOperation()
        await firstGate.complete(.failure(OperationError(code: .cancelled)))
        await assertCode(.cancelled) { try await first.value }
        let second = Task { try await model.saveAs(t025Selection()) }
        await waitForAction(secondStarted)
        let secondID = try XCTUnwrap(model.presentation.operationID)
        XCTAssertNotEqual(firstID, secondID)
        let secondDriverID = await driver.activeID
        XCTAssertEqual(secondDriverID, secondID)
        await driver.cancel(firstID) // Late cancellation of the retired model ticket.
        let cancellations = await driver.cancelled
        XCTAssertEqual(cancellations, [firstID])
        XCTAssertTrue(model.presentation.isBusy)
        await secondGate.complete(.success(t025State(original, saved: true)))
        try await second.value
        XCTAssertFalse(model.presentation.isDirty)
        XCTAssertFalse(model.presentation.isBusy)
    }

    private func waitForAction(_ expectation: XCTestExpectation) async {
        let status = await XCTWaiter.fulfillment(of: [expectation], timeout: 3)
        XCTAssertEqual(status, .completed, "Dependency must actually enter before state assertions")
    }

    private func assertCode(_ code: OperationErrorCode, operation: () async throws -> Void) async {
        do { try await operation(); XCTFail("Expected stable operation error") }
        catch let error as OperationError { XCTAssertEqual(error.code, code) }
        catch { XCTFail("Expected OperationError") }
    }
}

private actor T025Gate<Value: Sendable> {
    let started: XCTestExpectation
    var continuation: CheckedContinuation<Value, any Error>?
    var completed: Result<Value, OperationError>?
    init(_ started: XCTestExpectation) { self.started = started }
    func wait() async throws -> Value {
        started.fulfill()
        if let completed { return try completed.get() }
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func complete(_ result: Result<Value, OperationError>) {
        completed = result
        if let continuation { self.continuation = nil; continuation.resume(with: result.mapError { $0 as any Error }) }
    }
}

private actor T025Calls {
    nonisolated struct History: Sendable { let session: SessionID; let revision: RevisionID; let redo: Bool }
    nonisolated struct Save: Sendable { let session: SessionID; let revision: RevisionID; let selection: UUID }
    var requests: [OperationRequest] = []
    var cancelled: [UUID] = []
    var closed: [SessionID] = []
    var historyRequests: [History] = []
    var saves: [Save] = []
    var recoveries = 0
    func record(_ request: OperationRequest) { requests.append(request) }
    func cancel(_ id: UUID) { cancelled.append(id) }
    func close(_ id: SessionID) { closed.append(id) }
    func history(_ id: SessionID, _ revision: RevisionID, _ redo: Bool) {
        historyRequests.append(History(session: id, revision: revision, redo: redo))
    }
    func save(_ id: SessionID, _ revision: RevisionID, _ selection: UUID) {
        saves.append(Save(session: id, revision: revision, selection: selection))
    }
    func recover() { recoveries += 1 }
}

private nonisolated func t025Actions(
    _ session: DocumentSession,
    snapshot: (@Sendable () async throws -> DocumentSession)? = nil,
    query: @escaping @Sendable (OperationRequest) async throws -> ReaderQueryResult = { _ in throw OperationError(code: .providerUnavailable) },
    bookmark: @escaping @Sendable (OperationRequest) async throws -> DocumentSession = { _ in throw OperationError(code: .providerUnavailable) },
    saveCopy: @escaping @Sendable (SessionID, RevisionID, FileAccessSelection, UUID) async throws -> DocumentSession = { _, _, _, _ in throw OperationError(code: .providerUnavailable) },
    close: @escaping @Sendable (SessionID, UUID) async throws -> Void = { _, _ in throw OperationError(code: .providerUnavailable) },
    recover: @escaping @Sendable (UUID) async throws -> Void = { _ in throw OperationError(code: .providerUnavailable) },
    undo: @escaping @Sendable (SessionID, RevisionID, Bool, UUID) async throws -> DocumentSession = { _, _, _, _ in throw OperationError(code: .providerUnavailable) },
    cancel: @escaping @Sendable (UUID) async -> Void = { _ in }
) -> DocumentSessionActions {
    DocumentSessionActions(snapshot: snapshot ?? { session }, query: query, bookmark: bookmark,
        saveCopy: saveCopy, close: close, recover: recover, undo: undo, cancel: cancel)
}

private nonisolated func t025Selection() -> FileAccessSelection {
    // Opaque state-test selection, never used for filesystem access.
    FileAccessSelection(id: UUID(), bookmark: Data(), role: .outputWrite)
}

private nonisolated func t025Query(_ session: DocumentSession,
    view: ReaderViewState = ReaderViewState(display: .singlePage, zoom: 1, fit: .page, appearance: .system)
) -> ReaderQueryResult {
    ReaderQueryResult(resultSetID: UUID(), sessionID: session.sessionID,
        revisionID: session.currentRevisionID!, matches: [], anchor: nil, view: view)
}

private nonisolated func t025Revision(parent: RevisionID? = nil) -> DocumentRevision {
    DocumentRevision(schemaVersion: 1, revisionID: RevisionID(rawValue: UUID()), parentRevisionID: parent,
        contentHash: String(repeating: "a", count: 64), privateRelativePath: PrivateRelativePath(rawValue: "state-only.pdf"),
        byteCount: 1, pageManifest: PageManifest(pageIDs: [PageID(rawValue: UUID())]),
        createdAt: Date(timeIntervalSince1970: 1_767_225_600), triggeringOperationID: UUID(), verificationState: .verified)
}

private nonisolated func t025Session(id: SessionID = SessionID(rawValue: UUID()),
    revision: DocumentRevision = t025Revision(), dirty: Bool = false, saved: Bool = false,
    locked: Bool = false, recovery: DocumentRecoveryState = .none
) -> DocumentSession {
    // Values only; byteCount/hash are metadata, never a claimed produced PDF.
    DocumentSession(schemaVersion: 1, sessionID: id, sourceState: dirty || saved ? .newBlank : .source,
        sourceGrantID: dirty || saved ? nil : UUID(),
        sourceIdentity: dirty || saved ? nil : SourceIdentity(resourceIdentifier: Data([1]), contentHash: revision.contentHash),
        importedRevisionID: dirty || saved ? nil : revision.revisionID,
        currentRevisionID: revision.revisionID, savedOutputRevisionID: saved ? revision.revisionID : nil,
        revisions: [revision], pageIDs: revision.pageManifest.pageIDs, titleForUI: "State fixture", dirty: dirty,
        lockState: locked ? .locked : .unlocked,
        permissionSnapshot: PermissionSnapshot(encrypted: locked, locked: locked, authenticatedRole: .none,
            canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true),
        recoveryState: recovery)
}

/// Keep source identity/catalog ancestry intact when representing later state.
private nonisolated func t025State(_ base: DocumentSession, append: DocumentRevision? = nil,
    locked: Bool? = nil, saved: Bool = false
) -> DocumentSession {
    let revision = append?.revisionID ?? base.currentRevisionID
    let savedID = saved ? revision : base.savedOutputRevisionID
    let dirty = base.sourceState == .newBlank && savedID == nil
        || revision != (savedID ?? base.importedRevisionID)
    let isLocked = locked ?? (base.lockState == .locked)
    return DocumentSession(schemaVersion: base.schemaVersion, sessionID: base.sessionID,
        sourceState: base.sourceState, sourceGrantID: base.sourceGrantID, sourceIdentity: base.sourceIdentity,
        importedRevisionID: base.importedRevisionID, currentRevisionID: revision, savedOutputRevisionID: savedID,
        revisions: base.revisions + (append.map { [$0] } ?? []), pageIDs: append?.pageManifest.pageIDs ?? base.pageIDs,
        titleForUI: base.titleForUI, dirty: dirty, lockState: isLocked ? .locked : .unlocked,
        permissionSnapshot: PermissionSnapshot(encrypted: isLocked || base.permissionSnapshot.encrypted,
            locked: isLocked, authenticatedRole: base.permissionSnapshot.authenticatedRole,
            canCopy: base.permissionSnapshot.canCopy, canEdit: base.permissionSnapshot.canEdit,
            canAnnotate: base.permissionSnapshot.canAnnotate, canFill: base.permissionSnapshot.canFill,
            canSign: base.permissionSnapshot.canSign, canPrint: base.permissionSnapshot.canPrint),
        recoveryState: base.recoveryState)
}

/// Model correlation test only; never represents native execution/publication.
private actor T025CorrelatedDriver {
    let first: T025Gate<DocumentSession>
    let second: T025Gate<DocumentSession>
    var activeID: UUID?
    var cancelled: [UUID] = []
    var count = 0
    init(first: T025Gate<DocumentSession>, second: T025Gate<DocumentSession>) {
        self.first = first; self.second = second
    }
    func save(_ id: UUID) async throws -> DocumentSession {
        activeID = id; count += 1
        defer { if activeID == id { activeID = nil } }
        if count == 1 { return try await first.wait() }
        return try await second.wait()
    }
    func cancel(_ id: UUID) {
        guard activeID == id else { return }
        cancelled.append(id)
    }
}
