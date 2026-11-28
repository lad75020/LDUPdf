import Foundation
import Observation

/// Parent binds these values to its single SessionStore/production host driver.
/// Closures must finish only after actual completion/drain, and keep blocking
/// SDK/file work on the existing native lane. No authority is created here.
nonisolated struct DocumentSessionActions: Sendable {
    let snapshot: @Sendable () async throws -> DocumentSession
    let query: @Sendable (OperationRequest) async throws -> ReaderQueryResult
    let bookmark: @Sendable (OperationRequest) async throws -> DocumentSession
    let saveCopy: @Sendable (SessionID, RevisionID, FileAccessSelection, UUID) async throws -> DocumentSession
    let close: @Sendable (SessionID, UUID) async throws -> Void
    let recover: @Sendable (UUID) async throws -> Void
    let undo: @Sendable (SessionID, RevisionID, Bool, UUID) async throws -> DocumentSession
    let cancel: @Sendable (UUID) async -> Void
    var editor: @Sendable (SessionID, RevisionID, EditorServiceInput, UUID) async throws -> EditorServiceResult = { _, _, _, _ in
        throw OperationError(code: .providerUnavailable)
    }
}

@MainActor enum DocumentReaderFocus: Equatable { case document, search, bookmarks, closeDecision, recovery }
@MainActor enum DocumentReaderAnnouncement: Equatable {
    case ready, working, cancellationRequested, recovered, closed
    case failed(OperationErrorCode)
}
@MainActor struct DocumentReaderPresentation: Equatable {
    let isDirty: Bool
    let isLocked: Bool
    let isBusy: Bool
    let requiresRecovery: Bool
    let isClosed: Bool
    let operationID: UUID?
    let cancellationRequested: Bool
    let focus: DocumentReaderFocus
    let announcement: DocumentReaderAnnouncement
    let errorCode: OperationErrorCode?
}

/// Ephemeral decision binding; never retain a file selection in a request.
@MainActor struct DocumentCloseRequest: Equatable {
    let sessionID: SessionID
    let revisionID: RevisionID?
    let requiresSaveCopy: Bool
    let requiresRecovery: Bool
    fileprivate let token: UUID
}
@MainActor enum DocumentCloseDecision {
    case cancel, discard, saveNewCopy(FileAccessSelection), recover
}

/// Immutable host snapshots plus display-only state. This model performs no
/// PDF/file I/O, owns no task/worker, and never retries a failed command.
@MainActor @Observable
final class DocumentSessionViewModel {
    private(set) var snapshot: DocumentSession
    private(set) var viewState = ReaderViewState(display: .singlePage, zoom: 1, fit: .page, appearance: .system)
    private(set) var queryResult: ReaderQueryResult?
    let allowsSourceAutosave = false
    let allowsPDFViewDocumentWrites = false

    private let actions: DocumentSessionActions
    private var token = UUID()
    private var active: Ticket?
    private var refreshID: UUID?
    private var cancellationRequested = false
    private var needsRecovery = false
    private var isClosed = false
    private var focus: DocumentReaderFocus = .document
    private var announcement: DocumentReaderAnnouncement = .ready
    private var errorCode: OperationErrorCode?

    private struct Ticket {
        let id: UUID
        let token: UUID
        let session: SessionID
        let revision: RevisionID?
    }
    private enum Effect {
        case unchanged, editorPublished
        case editorCommitted(DocumentSession)
        case query(ReaderQueryResult)
        case snapshot(DocumentSession)
        case closed(DocumentSession?)
        case recovered(DocumentSession)
    }

    init(snapshot: DocumentSession, actions: DocumentSessionActions) {
        self.snapshot = snapshot
        self.actions = actions
    }

    var presentation: DocumentReaderPresentation {
        let busy = active != nil || refreshID != nil
        let status: DocumentReaderAnnouncement = cancellationRequested ? .cancellationRequested
            : (announcement == .working && !busy ? .ready : announcement)
        return DocumentReaderPresentation(isDirty: snapshot.dirty,
            isLocked: snapshot.lockState == .locked || snapshot.permissionSnapshot.locked,
            isBusy: busy,
            requiresRecovery: needsRecovery || snapshot.recoveryState != .none,
            isClosed: isClosed, operationID: active?.id,
            cancellationRequested: cancellationRequested, focus: focus,
            announcement: status, errorCode: errorCode)
    }

    /// Value reporting only; T028/T029 own actual keyboard/accessibility focus.
    func reportFocus(_ focus: DocumentReaderFocus) { self.focus = focus }

    func route(_ command: ReaderCommand) async throws {
        try await perform { ticket in
            try self.requireReadable()
            let revision = try self.revision(ticket)
            let request = OperationRequest(operationID: ticket.id, sessionID: ticket.session,
                expectedRevisionID: revision, command: .reader(command: command), idempotencyKey: UUID())
            try request.validate()
            switch command {
            case .addBookmark, .renameBookmark, .removeBookmark:
                try self.snapshot.permissionSnapshot.authorize(.edit)
                return .snapshot(try await self.actions.bookmark(request))
            default:
                // Queries (including view/navigation) cannot replace a snapshot.
                return .query(try await self.actions.query(request))
            }
        }
    }

    func editor(_ input: EditorServiceInput) async throws -> EditorServiceResult {
        var output: EditorServiceResult?
        try await perform { ticket in
            try self.requireReadable()
            let result = try await self.actions.editor(ticket.session, self.revision(ticket), input, ticket.id)
            output = result
            if case .committed(let value, _) = result { return .editorCommitted(value) }
            if case .extracted = result { return .editorPublished }
            return .unchanged
        }
        guard let output else { throw OperationError(code: .verificationFailed) }
        return output
    }

    func formsOperation<Value>(expected: RevisionID,
        execute: @MainActor (SessionID, RevisionID, UUID) async throws -> (Value, DocumentSession?)) async throws -> Value {
        var output: Value?
        try await perform { ticket in
            try self.requireReadable()
            let revision = try self.revision(ticket)
            guard revision == expected else { throw OperationError(code: .revisionConflict) }
            let (value, committed) = try await execute(ticket.session, revision, ticket.id)
            output = value
            if let committed { return .editorCommitted(committed) }
            return .unchanged
        }
        guard let output else { throw OperationError(code: .verificationFailed) }
        return output
    }

    /// Review uses the same operation ticket, cancellation and canonical snapshot
    /// adoption as the editor. The reader supplies its existing shared service.
    func review(_ command: ReviewCommand,
                execute: @MainActor (SessionID, RevisionID, UUID) async throws -> ReviewCommitResult) async throws -> ReviewCommitResult {
        var output: ReviewCommitResult?
        try await perform { ticket in
            try self.requireReadable()
            try command.validate()
            let result = try await execute(ticket.session, self.revision(ticket), ticket.id)
            output = result
            return .editorCommitted(result.session)
        }
        guard let output else { throw OperationError(code: .verificationFailed) }
        return output
    }

    func reviewComments(execute: @MainActor (SessionID, RevisionID, UUID) async throws -> ReviewCommentListResult) async throws -> ReviewCommentListResult {
        var output: ReviewCommentListResult?
        try await perform { ticket in
            try self.requireReadable()
            let result = try await execute(ticket.session, self.revision(ticket), ticket.id)
            guard result.sessionID == ticket.session, result.revisionID == ticket.revision else {
                throw OperationError(code: .revisionConflict)
            }
            output = result
            return .unchanged
        }
        guard let output else { throw OperationError(code: .verificationFailed) }
        return output
    }

    func reviewExport(execute: @MainActor (SessionID, RevisionID, UUID) async throws -> OutputPublicationReceipt) async throws -> OutputPublicationReceipt {
        var output: OutputPublicationReceipt?
        try await perform { ticket in
            try self.requireReadable()
            output = try await execute(ticket.session, self.revision(ticket), ticket.id)
            // An actual publication receipt survives late cancellation, just as
            // an editor extraction does; export never marks the PDF saved.
            return .editorPublished
        }
        guard let output else { throw OperationError(code: .verificationFailed) }
        return output
    }

    /// Explicit reconciliation may supersede a pending callback, but cannot
    /// release that action's busy reservation or clear a worker-failure gate.
    /// One in-flight refresh only; the production host still owns serialization.
    func refresh() async throws {
        guard !isClosed else { throw OperationError(code: .revisionConflict) }
        guard refreshID == nil else { throw OperationError(code: .resourceLimit) }
        if Task.isCancelled { throw OperationError(code: .cancelled) }
        let id = UUID(), priorToken = token, session = snapshot.sessionID
        refreshID = id
        defer { if refreshID == id { refreshID = nil } }
        do {
            let value = try await actions.snapshot()
            try Task.checkCancellation()
            guard token == priorToken, !isClosed else { throw OperationError(code: .revisionConflict) }
            guard value.sessionID == session else { throw OperationError(code: .revisionConflict) }
            adopt(value)
            errorCode = nil
            announcement = active == nil ? .ready : .working
        } catch {
            let failure = stable(error)
            if token == priorToken, !isClosed { record(failure) }
            throw failure
        }
    }

    func undo() async throws { try await moveHistory(redo: false) }
    func redo() async throws { try await moveHistory(redo: true) }

    private func moveHistory(redo: Bool) async throws {
        try await perform { ticket in
            try self.requireReadable()
            return .snapshot(try await self.actions.undo(ticket.session, self.revision(ticket), redo, ticket.id))
        }
    }

    func saveAs(_ selection: FileAccessSelection) async throws {
        try await perform { ticket in
            .snapshot(try await self.saveCopy(selection, ticket: ticket))
        }
    }

    /// Request cancellation, then wait for the original action to actually finish.
    /// A returning cancellation request alone never releases busy/admission.
    func cancelCurrentOperation() async {
        guard let active, !cancellationRequested else { return }
        cancellationRequested = true
        announcement = .cancellationRequested
        await actions.cancel(active.id)
    }

    /// Present close options; no close/save/recovery action occurs here.
    /// A refreshed/replaced snapshot invalidates an outstanding decision.
    func requestClose() throws -> DocumentCloseRequest {
        guard !presentation.isBusy else { throw OperationError(code: .resourceLimit) }
        guard !isClosed else { throw OperationError(code: .revisionConflict) }
        focus = presentation.requiresRecovery ? .recovery : .closeDecision
        return DocumentCloseRequest(sessionID: snapshot.sessionID, revisionID: snapshot.currentRevisionID,
            requiresSaveCopy: snapshot.dirty, requiresRecovery: presentation.requiresRecovery, token: token)
    }

    /// cancel keeps the document open; discard closes without rewriting state;
    /// saveNewCopy closes only after a confirmed clean receipt; recover resumes
    /// admission after explicit worker recovery+snapshot, keeps the document open,
    /// and never replays the failed action. Recovery is not publication recovery.
    func resolveClose(_ decision: DocumentCloseDecision, for request: DocumentCloseRequest) async throws {
        guard request.token == token, request.sessionID == snapshot.sessionID,
              request.revisionID == snapshot.currentRevisionID, !isClosed else {
            throw OperationError(code: .revisionConflict)
        }
        switch decision {
        case .cancel:
            focus = .document
        case .discard:
            try await perform(allowRecovery: true) { ticket in
                try await self.actions.close(ticket.session, ticket.id)
                return .closed(nil)
            }
        case .saveNewCopy(let selection):
            try await perform { ticket in
                let saved = try await self.saveCopy(selection, ticket: ticket)
                try self.check(ticket)
                guard !saved.dirty else { throw OperationError(code: .verificationFailed) }
                try await self.actions.close(ticket.session, ticket.id)
                return .closed(saved)
            }
        case .recover:
            try await perform(allowRecovery: true) { ticket in
                try await self.actions.recover(ticket.id)
                try self.check(ticket)
                let value = try await self.actions.snapshot()
                guard value.recoveryState == .none else { throw OperationError(code: .recoveryRequired) }
                return .recovered(value)
            }
        }
    }

    private func saveCopy(_ selection: FileAccessSelection, ticket: Ticket) async throws -> DocumentSession {
        try requireReadable()
        guard selection.role == .outputWrite else { throw OperationError(code: .permissionDenied) }
        let revision = try revision(ticket)
        let saved = try await actions.saveCopy(ticket.session, revision, selection, ticket.id)
        try check(ticket)
        guard saved.sessionID == ticket.session, saved.currentRevisionID == revision,
              saved.savedOutputRevisionID == revision, !saved.dirty else {
            throw OperationError(code: .verificationFailed)
        }
        return saved
    }

    private func perform(allowRecovery: Bool = false, _ body: (Ticket) async throws -> Effect) async throws {
        guard !isClosed else { throw OperationError(code: .revisionConflict) }
        guard !presentation.isBusy else { throw OperationError(code: .resourceLimit) }
        guard allowRecovery || !presentation.requiresRecovery else { throw OperationError(code: .recoveryRequired) }
        if Task.isCancelled { throw OperationError(code: .cancelled) }
        let ticket = Ticket(id: UUID(), token: token, session: snapshot.sessionID, revision: snapshot.currentRevisionID)
        active = ticket
        cancellationRequested = false
        errorCode = nil
        announcement = .working
        defer {
            if active?.id == ticket.id { active = nil; cancellationRequested = false }
        }
        do {
            let effect = try await body(ticket)
            switch effect {
            case .editorCommitted, .editorPublished: try check(ticket, allowLateCancellation: true)
            default: try check(ticket)
            }
            try apply(effect, ticket: ticket)
            errorCode = nil
            if !isClosed, case .recovered = effect { announcement = .recovered }
            else if !isClosed { announcement = .ready }
        } catch {
            let failure = stable(error)
            // A stale callback must not even replace a later error/focus state.
            if token == ticket.token, !isClosed { record(failure) }
            throw failure
        }
    }

    private func check(_ ticket: Ticket, allowLateCancellation: Bool = false) throws {
        guard active?.id == ticket.id, ticket.token == token, !isClosed,
              snapshot.sessionID == ticket.session, snapshot.currentRevisionID == ticket.revision else {
            throw OperationError(code: .revisionConflict)
        }
        guard allowLateCancellation || (!cancellationRequested && !Task.isCancelled) else { throw OperationError(code: .cancelled) }
    }

    private func apply(_ effect: Effect, ticket: Ticket) throws {
        switch effect {
        case .unchanged, .editorPublished: break
        case .editorCommitted(let value):
            guard value.sessionID == ticket.session, value.currentRevisionID != ticket.revision,
                  value.importedRevisionID == snapshot.importedRevisionID else { throw OperationError(code: .revisionConflict) }
            adopt(value)
        case .query(let result):
            guard result.sessionID == ticket.session, result.revisionID == ticket.revision,
                  result.matches.allSatisfy({ $0.sessionID == ticket.session && $0.revisionID == ticket.revision && snapshot.pageIDs.contains($0.pageID) }),
                  result.anchor.map({ snapshot.pageIDs.contains($0.pageID) }) ?? true else {
                throw OperationError(code: .revisionConflict)
            }
            try ReaderCommand.view(state: result.view).validate()
            queryResult = result
            viewState = result.view
        case .snapshot(let value), .recovered(let value):
            guard value.sessionID == ticket.session else { throw OperationError(code: .revisionConflict) }
            adopt(value)
            if case .recovered = effect { needsRecovery = false; focus = .document }
        case .closed(let saved):
            if let saved { adopt(saved) }
            isClosed = true
            token = UUID()
            queryResult = nil
            announcement = .closed
        }
    }

    private func adopt(_ value: DocumentSession) {
        snapshot = value
        token = UUID()
        queryResult = nil
    }
    private func requireReadable() throws {
        guard snapshot.lockState == .unlocked, !snapshot.permissionSnapshot.locked else {
            throw OperationError(code: .passwordRequired)
        }
    }
    private func revision(_ ticket: Ticket) throws -> RevisionID {
        guard let revision = ticket.revision else { throw OperationError(code: .unsupportedContent) }
        return revision
    }
    private func stable(_ error: any Error) -> OperationError {
        if let error = error as? OperationError { return error }
        return OperationError(code: error is CancellationError ? .cancelled : .verificationFailed)
    }
    private func record(_ error: OperationError) {
        errorCode = error.code
        announcement = .failed(error.code)
        if error.code == .workerCrashed || error.code == .recoveryRequired {
            needsRecovery = true
            focus = .recovery
        }
    }
}
