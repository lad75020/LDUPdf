import CryptoKit
import Dispatch
import Darwin
import Foundation

/// Process-local inspection reference; never persisted authority.
nonisolated struct SessionSelectionHandle: Sendable, Equatable {
    fileprivate let nonce: UUID
}

nonisolated struct SessionPersistenceCheckpoint: Sendable, Equatable {
    let sessionID: SessionID
    let revisionID: RevisionID
    let phase: SessionPersistencePhase
}

nonisolated enum SessionPersistencePhase: Sendable, Equatable {
    case snapshotDurableBeforeJournal
}

/// Only the host's verified stages enter this boundary; values do not grant access.
nonisolated struct SessionRevisionMutation: Sendable {
    let expectedSession: DocumentSession
    let revision: DocumentRevision
    let delta: EditDelta
    let snapshotFile: PrivateRelativePath
}

nonisolated struct SessionPairCommit: Sendable {
    let sessions: [DocumentSession]
    /// The private commit is authoritative even if obsolete private staging could
    /// not be removed. No rollback or external-output replay is implied.
    let cleanupFailure: OperationError?
}

/// The application supplies one process-wide owner per private workspace. Independent
/// stores support sequential restart, not concurrent writers to the same directory.
/// T010 supplies admitted ingress; T012/T015 must bind inspections to authenticated
/// worker provenance and enforce permissions. Neither JSON nor a handle grants access.
actor SessionStore {
    nonisolated static let journalSchemaVersion = 1

    private let io: SessionStoreIO
    private let checkpoint: (@Sendable (SessionPersistenceCheckpoint) async throws -> Void)?
    private var records: [SessionID: SessionStoreJournal] = [:]
    private var generations: [SessionID: UUID] = [:]
    private var inspections: [UUID: SessionStoreInspection] = [:]
    private var mutationBusy = false
    private var mutationWaiters: [CheckedContinuation<Void, Never>] = []
    #if DEBUG
    private var nextSnapshotObserver: (@Sendable (FileHandle) async -> Void)?
    /// One-shot pause after the real IO actor returned its owned duplicate.
    /// The observer never supplies admission, bytes or a replacement descriptor.
    func observeNextCommittedSnapshotForQualification(_ observer: @escaping @Sendable (FileHandle) async -> Void) {
        nextSnapshotObserver = observer
    }
    #endif

    init(
        rootURL: URL,
        checkpoint: (@Sendable (SessionPersistenceCheckpoint) async throws -> Void)? = nil
    ) {
        io = SessionStoreIO(rootURL: rootURL)
        self.checkpoint = checkpoint
    }

    func importSnapshot(
        session: DocumentSession, snapshotFile: PrivateRelativePath,
        closedReaderSessions: Set<SessionID> = []
    ) async throws(OperationError) -> DocumentSession {
        try SessionStoreJournal.checkBounds(session)
        try session.validate()
        try snapshotFile.validate()
        guard session.revisions.count == 1, let root = session.revisions.first,
              root.parentRevisionID == nil, session.currentRevisionID == root.revisionID,
              session.savedOutputRevisionID == nil, session.recoveryState == .none else {
            throw OperationError(code: .revisionConflict)
        }
        try SessionStoreJournal.checkRevision(root)
        try await acquireMutation()
        defer { releaseMutation() }

        // Discover durable identities before making any directory. A failed/future
        // journal is never made writable by importing the same or a different ID.
        let catalog = try await io.catalog()
        try SessionStoreFailure.checkCancellation()
        var resources: [Data: SessionStoreJournal] = [:]
        for record in catalog {
            if let prior = records[record.session.sessionID], prior != record {
                forget(record.session.sessionID)
                throw OperationError(code: .recoveryRequired)
            }
            // Explicitly closed reader sessions retain their immutable audit
            // history, but cannot supply working state to a fresh selected open.
            // All catalog integrity checks still apply, including to closed IDs.
            if !closedReaderSessions.contains(record.session.sessionID), let identity = record.session.sourceIdentity {
                guard resources.updateValue(record, forKey: identity.resourceIdentifier) == nil else {
                    throw OperationError(code: .recoveryRequired)
                }
            }
        }
        if let id = records.keys.first(where: { id in !catalog.contains(where: { $0.session.sessionID == id }) }) {
            forget(id)
            throw OperationError(code: .recoveryRequired)
        }
        let sameID = catalog.first { $0.session.sessionID == session.sessionID }
        guard sameID == nil || !closedReaderSessions.contains(session.sessionID) else {
            throw OperationError(code: .revisionConflict)
        }
        let sameResource = session.sourceIdentity.flatMap { resources[$0.resourceIdentifier] }
        if let existing = sameID ?? sameResource {
            guard existing.session.sourceIdentity == session.sourceIdentity else {
                throw OperationError(code: .sourceChanged)
            }
            if sameID != nil {
                guard existing.session.importedRevisionID == session.importedRevisionID,
                      existing.session.revisions.first(where: { $0.revisionID == root.revisionID }) == root else {
                    throw OperationError(code: .revisionConflict)
                }
            }
            try await io.verifyIngress(snapshotFile, revision: root)
            try SessionStoreFailure.checkCancellation()
            for record in catalog where records[record.session.sessionID] == nil { admit(record) }
            return existing.session
        }
        for record in catalog where records[record.session.sessionID] == nil { admit(record) }
        let journal = SessionStoreJournal(session: session, undoRevisionIDs: [], redoRevisionIDs: [])
        try journal.validate()
        try checkWorkspaceBudget(journal)
        let ticket = try await prepare(journal, previous: nil, ingress: snapshotFile, revision: root)
        return try await persist(ticket, journal: journal, candidate: root.revisionID)
    }

    func reopen(sessionID: SessionID) async throws(OperationError) -> DocumentSession {
        try await acquireMutation()
        defer { releaseMutation() }
        // Failed reopening must not leave the earlier admitted state usable.
        forget(sessionID)
        let record = try await io.load(sessionID)
        try SessionStoreFailure.checkCancellation()
        try checkWorkspaceBudget(record)
        if let resource = record.session.sourceIdentity?.resourceIdentifier {
            guard !records.values.contains(where: {
                $0.session.sessionID != sessionID && $0.session.sourceIdentity?.resourceIdentifier == resource
            }) else { throw OperationError(code: .recoveryRequired) }
        }
        admit(record)
        return record.session
    }

    func snapshot(sessionID: SessionID) async throws(OperationError) -> DocumentSession {
        try SessionStoreFailure.checkCancellation()
        return try admitted(sessionID).session
    }

    /// Returns one read-only owner for the exact current immutable revision.
    /// Caller closes it after worker transfer/readback, including failure paths.
    func openCommittedSnapshot(sessionID: SessionID, expectedBase: RevisionID, operationID: UUID)
        async throws(OperationError) -> CommittedWorkerSnapshot {
        let prior = try admitted(sessionID)
        guard prior.session.currentRevisionID == expectedBase,
              let revision = prior.session.revisions.first(where: { $0.revisionID == expectedBase }) else {
            throw OperationError(code: .revisionConflict)
        }
        let result = try await io.openCommittedSnapshot(prior, revision: revision, operationID: operationID)
        #if DEBUG
        if let observer = nextSnapshotObserver {
            nextSnapshotObserver = nil
            await observer(result.handle)
        }
        #endif
        do {
            guard try admitted(sessionID) == prior else { throw OperationError(code: .revisionConflict) }
            return result
        } catch {
            // The IO actor returned one owner. Every post-await failure,
            // including admitted() throwing, must relinquish it exactly once.
            let failure = SessionStoreFailure.map(error)
            do { try result.handle.close() } catch { throw OperationError(code: .verificationFailed) }
            throw failure
        }
    }

    func commit(
        sessionID: SessionID, expectedBase: RevisionID, revision: DocumentRevision,
        delta: EditDelta, snapshotFile: PrivateRelativePath
    ) async throws(OperationError) -> DocumentSession {
        try await acquireMutation()
        defer { releaseMutation() }
        let prior = try admitted(sessionID)
        guard prior.session.currentRevisionID == expectedBase,
              revision.parentRevisionID == expectedBase else {
            throw OperationError(code: .revisionConflict)
        }
        try SessionStoreJournal.checkRevision(revision)
        try snapshotFile.validate()
        guard delta.affectedPageIDs.count <= 100_000, delta.affectedResourceIDs.count <= 100_000,
              delta.warnings.count <= 1_024 else { throw OperationError(code: .resourceLimit) }
        try delta.validate(in: prior.session, producing: revision)
        let session = Self.moving(prior.session, to: revision, catalog: prior.session.revisions + [revision])
        let next = SessionStoreJournal(session: session,
            undoRevisionIDs: prior.undoRevisionIDs + [expectedBase], redoRevisionIDs: [])
        try next.validate()
        try checkWorkspaceBudget(next)
        let ticket = try await prepare(next, previous: prior, ingress: snapshotFile, revision: revision)
        return try await persist(ticket, journal: next, candidate: revision.revisionID)
    }

    /// One durable namespace exchange chooses both journals. The existing
    /// per-session schema and immutable snapshots remain the authoritative data.
    /// No sequential commit, compensation record or recovery journal is used.
    func commitMove(_ transaction: MultiDocumentRevisionTransaction,
                    mutations: [SessionRevisionMutation],
                    validateSources: @MainActor @Sendable () async throws -> Void) async throws(OperationError) -> SessionPairCommit {
        try transaction.validate()
        guard transaction.outcome == .committed, mutations.count == 2,
              transaction.documents.count == 2 else { throw OperationError(code: .revisionConflict) }
        try await acquireMutation()
        defer { releaseMutation() }
        var prior: [SessionStoreJournal] = [], next: [SessionStoreJournal] = []
        for (mutation, document) in zip(mutations, transaction.documents) {
            let old = try admitted(document.sessionID)
            guard old.session == mutation.expectedSession,
                  old.session.currentRevisionID == document.baseRevisionID,
                  old.session.sourceIdentity == document.sourceIdentity,
                  old.session.pageIDs == document.beforePageIDs,
                  mutation.revision.revisionID == document.newRevisionID,
                  mutation.revision.pageManifest.pageIDs == document.afterPageIDs,
                  mutation.revision.triggeringOperationID == transaction.transactionID,
                  mutation.delta == document.delta else { throw OperationError(code: .revisionConflict) }
            try SessionStoreJournal.checkRevision(mutation.revision)
            try mutation.snapshotFile.validate()
            try mutation.delta.validate(in: old.session, producing: mutation.revision)
            let updated = SessionStoreJournal(session: Self.moving(old.session, to: mutation.revision,
                catalog: old.session.revisions + [mutation.revision]),
                undoRevisionIDs: old.undoRevisionIDs + [document.baseRevisionID], redoRevisionIDs: [])
            try updated.validate()
            prior.append(old); next.append(updated)
        }
        var total: Int64 = 0
        let replaced = Set(next.map { $0.session.sessionID })
        for record in records.values.filter({ !replaced.contains($0.session.sessionID) }) + next {
            for revision in record.session.revisions {
                guard total <= 8_589_934_592 - revision.byteCount else { throw OperationError(code: .resourceLimit) }
                total += revision.byteCount
            }
        }
        let ticket = try await io.preparePair(previous: prior, next: next, mutations: mutations)
        do {
            // Both complete private revisions are durable but neither is chosen.
            // Existing fault/checkpoint hooks observe this real boundary.
            if let checkpoint {
                for mutation in mutations {
                    try await checkpoint(.init(sessionID: mutation.expectedSession.sessionID,
                        revisionID: mutation.revision.revisionID, phase: .snapshotDurableBeforeJournal))
                }
            }
            try await io.validatePair(ticket)
            // Grants and selected originals remain host-owned. Revalidate them
            // after staging/checkpoint awaits, before the authority exchange.
            try await validateSources()
            try SessionStoreFailure.checkCancellation()
            let cleanupFailure = try await io.finishPair(ticket)
            // No cancellation check or await between the two in-memory admissions.
            // The namespace exchange changes private inode bindings, including
            // unchanged sessions. Retire all cached inspection capabilities.
            for id in Array(records.keys) { invalidate(id); generations[id] = UUID() }
            for record in next { admit(record) }
            return SessionPairCommit(sessions: next.map(\.session), cleanupFailure: cleanupFailure)
        } catch {
            let failure = SessionStoreFailure.map(error)
            do { try await io.abortPair(ticket) }
            catch {
                // An uncertain exchange invalidates every admitted record: the
                // namespace contains all sessions, even though only two changed.
                for id in Array(records.keys) { forget(id) }
                throw OperationError(code: .recoveryRequired)
            }
            if failure.code == .recoveryRequired {
                for id in Array(records.keys) { forget(id) }
            }
            throw failure
        }
    }

    /// Only a certain, independently read-back publication receipt for this exact
    /// committed revision may establish a new clean baseline. No output URL or
    /// publication journal is persisted; a failed CAS leaves the prior state.
    func recordSavedOutput(sessionID: SessionID, expectedBase: RevisionBinding,
                           transactionID: UUID, receipt: OutputPublicationReceipt)
        async throws(OperationError) -> DocumentSession {
        try await acquireMutation()
        defer { releaseMutation() }
        let prior = try admitted(sessionID)
        guard prior.session.currentRevisionID == expectedBase.revisionID,
              let revision = prior.session.revisions.first(where: { $0.revisionID == expectedBase.revisionID }),
              revision.verificationState == .verified, revision.contentHash == expectedBase.contentHash,
              receipt.transactionID == transactionID, receipt.outputSHA256 == revision.contentHash,
              receipt.byteCount == revision.byteCount, receipt.backupURL == nil else {
            throw OperationError(code: .revisionConflict)
        }
        let old = prior.session
        let saved = DocumentSession(schemaVersion: old.schemaVersion, sessionID: old.sessionID,
            sourceState: old.sourceState, sourceGrantID: old.sourceGrantID, sourceIdentity: old.sourceIdentity,
            importedRevisionID: old.importedRevisionID, currentRevisionID: old.currentRevisionID,
            savedOutputRevisionID: revision.revisionID, revisions: old.revisions, pageIDs: old.pageIDs,
            titleForUI: old.titleForUI, dirty: false, lockState: old.lockState,
            permissionSnapshot: old.permissionSnapshot, recoveryState: old.recoveryState)
        let next = SessionStoreJournal(session: saved, undoRevisionIDs: prior.undoRevisionIDs, redoRevisionIDs: prior.redoRevisionIDs)
        try next.validate()
        let ticket = try await prepare(next, previous: prior, ingress: nil, revision: nil)
        return try await persist(ticket, journal: next, candidate: nil)
    }

    func undo(sessionID: SessionID, expectedBase: RevisionID)
        async throws(OperationError) -> DocumentSession {
        try await moveHistory(sessionID, expectedBase: expectedBase, undo: true)
    }

    func redo(sessionID: SessionID, expectedBase: RevisionID)
        async throws(OperationError) -> DocumentSession {
        try await moveHistory(sessionID, expectedBase: expectedBase, undo: false)
    }

    func cacheInspection(_ context: SelectionContext, revision: RevisionBinding)
        async throws(OperationError) -> SessionSelectionHandle {
        try SessionStoreFailure.checkCancellation()
        let record = try admitted(context.sessionID)
        try revision.validate()
        guard record.session.currentRevisionID == revision.revisionID,
              context.revisionID == revision.revisionID,
              let current = record.session.revisions.first(where: { $0.revisionID == revision.revisionID }),
              current.contentHash == revision.contentHash,
              let generation = generations[context.sessionID] else {
            throw OperationError(code: .revisionConflict)
        }
        guard inspections.count < 128, context.pages.count <= 100_000 else {
            throw OperationError(code: .resourceLimit)
        }
        let members = Set(current.pageManifest.pageIDs)
        var seen = Set<PageID>()
        var bytes = 0
        for page in context.pages {
            guard members.contains(page.pageID), seen.insert(page.pageID).inserted else {
                throw OperationError(code: .revisionConflict)
            }
            let count = page.contentFingerprint.utf8.prefix(65_537).count
            guard count <= 65_536, bytes <= 8_388_608 - count else {
                throw OperationError(code: .resourceLimit)
            }
            bytes += count
        }
        let cachedBytes = inspections.values.reduce(0) { $0 + $1.byteCount }
        guard bytes <= 16_777_216 - cachedBytes else { throw OperationError(code: .resourceLimit) }
        let nonce = UUID()
        inspections[nonce] = SessionStoreInspection(context: context, binding: revision,
                                                    generation: generation, byteCount: bytes)
        return SessionSelectionHandle(nonce: nonce)
    }

    func validateSelection(_ token: SelectionToken, handle: SessionSelectionHandle)
        async throws(OperationError) {
        try SessionStoreFailure.checkCancellation()
        guard let cached = inspections[handle.nonce],
              let record = records[cached.context.sessionID],
              generations[cached.context.sessionID] == cached.generation,
              record.session.currentRevisionID == cached.binding.revisionID,
              record.session.revisions.contains(where: {
                  $0.revisionID == cached.binding.revisionID && $0.contentHash == cached.binding.contentHash
              }), record.session.pageIDs.contains(token.pageID) else {
            throw OperationError(code: .revisionConflict)
        }
        try token.validate(in: cached.context)
    }

    private func moveHistory(_ id: SessionID, expectedBase: RevisionID, undo: Bool)
        async throws(OperationError) -> DocumentSession {
        try await acquireMutation()
        defer { releaseMutation() }
        let prior = try admitted(id)
        guard prior.session.currentRevisionID == expectedBase,
              let targetID = (undo ? prior.undoRevisionIDs : prior.redoRevisionIDs).last,
              let target = prior.session.revisions.first(where: { $0.revisionID == targetID }) else {
            throw OperationError(code: .revisionConflict)
        }
        let next = SessionStoreJournal(session: Self.moving(prior.session, to: target,
            catalog: prior.session.revisions),
            undoRevisionIDs: undo ? Array(prior.undoRevisionIDs.dropLast()) : prior.undoRevisionIDs + [expectedBase],
            redoRevisionIDs: undo ? prior.redoRevisionIDs + [expectedBase] : Array(prior.redoRevisionIDs.dropLast()))
        try next.validate()
        let ticket = try await prepare(next, previous: prior, ingress: nil, revision: nil)
        return try await persist(ticket, journal: next, candidate: nil)
    }

    private func prepare(_ next: SessionStoreJournal, previous: SessionStoreJournal?,
                         ingress: PrivateRelativePath?, revision: DocumentRevision?)
        async throws(OperationError) -> UUID {
        do { return try await io.prepare(next, previous: previous, ingress: ingress, revision: revision) }
        catch {
            if error.code == .recoveryRequired || error.code == .unsupportedFormat {
                forget(next.session.sessionID)
            }
            throw error
        }
    }

    private func persist(_ ticket: UUID, journal: SessionStoreJournal, candidate: RevisionID?)
        async throws(OperationError) -> DocumentSession {
        do {
            if let candidate, let checkpoint {
                try await checkpoint(SessionPersistenceCheckpoint(sessionID: journal.session.sessionID,
                    revisionID: candidate, phase: .snapshotDurableBeforeJournal))
            }
            try SessionStoreFailure.checkCancellation()
            let committed = try await io.finish(ticket)
            // No cancellation check after rename, fsync and exact readback: this
            // operation has committed even if its task was subsequently cancelled.
            admit(committed)
            return committed.session
        } catch {
            let failure = SessionStoreFailure.map(error)
            do { try await io.abort(ticket) }
            catch {
                forget(journal.session.sessionID)
                throw OperationError(code: .recoveryRequired)
            }
            if failure.code == .recoveryRequired { forget(journal.session.sessionID) }
            throw failure
        }
    }

    private func admitted(_ id: SessionID) throws(OperationError) -> SessionStoreJournal {
        guard let record = records[id] else { throw OperationError(code: .recoveryRequired) }
        return record
    }

    private func checkWorkspaceBudget(_ next: SessionStoreJournal) throws(OperationError) {
        guard records[next.session.sessionID] != nil || records.count < 256 else {
            throw OperationError(code: .resourceLimit)
        }
        var bytes: Int64 = 0
        for record in Array(records.values.filter { $0.session.sessionID != next.session.sessionID }) + [next] {
            for revision in record.session.revisions {
                guard bytes <= 8_589_934_592 - revision.byteCount else {
                    throw OperationError(code: .resourceLimit)
                }
                bytes += revision.byteCount
            }
        }
    }

    private func admit(_ record: SessionStoreJournal) {
        let id = record.session.sessionID
        invalidate(id)
        records[id] = record
        generations[id] = UUID()
    }

    private func invalidate(_ id: SessionID) {
        inspections = inspections.filter { $0.value.context.sessionID != id }
        generations.removeValue(forKey: id)
    }

    private func forget(_ id: SessionID) {
        invalidate(id)
        records.removeValue(forKey: id)
    }

    // A bounded FIFO reservation survives every actor await, including diagnostic
    // checkpoints. Bases are checked only after acquisition, so two same-base
    // submissions cannot both prepare or publish. Read APIs still see the old commit.
    private func acquireMutation() async throws(OperationError) {
        if mutationBusy {
            guard mutationWaiters.count < 64 else { throw OperationError(code: .resourceLimit) }
            await withCheckedContinuation { mutationWaiters.append($0) }
        } else { mutationBusy = true }
        if Task.isCancelled {
            releaseMutation()
            throw OperationError(code: .cancelled)
        }
    }

    private func releaseMutation() {
        if mutationWaiters.isEmpty { mutationBusy = false }
        else { mutationWaiters.removeFirst().resume() }
    }

    private static func moving(_ session: DocumentSession, to revision: DocumentRevision,
                               catalog: [DocumentRevision]) -> DocumentSession {
        let cleanID = session.savedOutputRevisionID ?? session.importedRevisionID
        let dirty = session.sourceState == .newBlank && session.savedOutputRevisionID == nil
            ? true : revision.revisionID != cleanID
        return DocumentSession(schemaVersion: session.schemaVersion, sessionID: session.sessionID,
            sourceState: session.sourceState, sourceGrantID: session.sourceGrantID,
            sourceIdentity: session.sourceIdentity, importedRevisionID: session.importedRevisionID,
            currentRevisionID: revision.revisionID, savedOutputRevisionID: session.savedOutputRevisionID,
            revisions: catalog, pageIDs: revision.pageManifest.pageIDs, titleForUI: session.titleForUI,
            dirty: dirty, lockState: session.lockState, permissionSnapshot: session.permissionSnapshot,
            recoveryState: session.recoveryState)
    }
}

private nonisolated struct SessionStoreInspection: Sendable {
    let context: SelectionContext
    let binding: RevisionBinding
    let generation: UUID
    let byteCount: Int
}

private nonisolated enum SessionStoreFailure {
    static func checkCancellation() throws(OperationError) {
        if Task.isCancelled { throw OperationError(code: .cancelled) }
    }

    static func map(_ error: any Error) -> OperationError {
        if let error = error as? OperationError { return error }
        if error is CancellationError { return OperationError(code: .cancelled) }
        return OperationError(code: .destinationUnavailable)
    }

    static func posix(_ value: Int32, missing: OperationErrorCode = .destinationUnavailable) -> OperationError {
        switch value {
        case ELOOP, ENOTDIR: OperationError(code: .unsupportedContent)
        case ENOSPC, EDQUOT: OperationError(code: .diskFull)
        case EACCES, EPERM: OperationError(code: .permissionDenied)
        case ENOENT: OperationError(code: missing)
        case EEXIST: OperationError(code: .recoveryRequired)
        default: OperationError(code: .destinationUnavailable)
        }
    }
}

/// One bounded schema, no inspection context, SDK handle, source URL or PDF bytes.
private nonisolated struct SessionStoreJournal: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let session: DocumentSession
    let undoRevisionIDs: [RevisionID]
    let redoRevisionIDs: [RevisionID]

    init(session: DocumentSession, undoRevisionIDs: [RevisionID], redoRevisionIDs: [RevisionID]) {
        schemaVersion = SessionStore.journalSchemaVersion
        self.session = session
        self.undoRevisionIDs = undoRevisionIDs
        self.redoRevisionIDs = redoRevisionIDs
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: FoundationValueKey.self)
        schemaVersion = try c.value(Int.self, "schemaVersion")
        guard schemaVersion == SessionStore.journalSchemaVersion else {
            throw OperationError(code: .unsupportedFormat)
        }
        try FoundationValueAdmission.refuseUnknownKeys(c,
            allowed: ["schemaVersion", "session", "undoRevisionIDs", "redoRevisionIDs"])
        session = try c.value(DocumentSession.self, "session")
        undoRevisionIDs = try c.value([FoundationUUIDPayload].self, "undoRevisionIDs")
            .map { RevisionID(rawValue: $0.rawValue) }
        redoRevisionIDs = try c.value([FoundationUUIDPayload].self, "redoRevisionIDs")
            .map { RevisionID(rawValue: $0.rawValue) }
        try validate()
    }

    static func checkBounds(_ session: DocumentSession) throws(OperationError) {
        guard session.revisions.count <= 1_024, session.pageIDs.count <= 100_000,
              session.titleForUI.utf8.prefix(65_537).count <= 65_536,
              (session.sourceIdentity?.resourceIdentifier.count ?? 0) <= 65_536 else {
            throw OperationError(code: .resourceLimit)
        }
        var bytes: Int64 = 0
        var pages = 0
        for revision in session.revisions {
            guard revision.byteCount > 0, revision.byteCount <= 536_870_912,
                  bytes <= 2_147_483_648 - revision.byteCount,
                  revision.pageManifest.pageIDs.count <= 100_000,
                  pages <= 1_000_000 - revision.pageManifest.pageIDs.count else {
                throw OperationError(code: .resourceLimit)
            }
            bytes += revision.byteCount
            pages += revision.pageManifest.pageIDs.count
        }
    }

    static func snapshotName(_ id: RevisionID) -> String { id.rawValue.uuidString.lowercased() + ".pdf" }

    static func checkRevision(_ revision: DocumentRevision) throws(OperationError) {
        guard revision.verificationState == .verified else { throw OperationError(code: .verificationFailed) }
        try revision.validate()
        guard revision.byteCount <= 536_870_912 else { throw OperationError(code: .resourceLimit) }
        guard revision.privateRelativePath.rawValue == "snapshots/" + snapshotName(revision.revisionID) else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    func validate() throws(OperationError) {
        try Self.checkBounds(session)
        guard undoRevisionIDs.count <= session.revisions.count,
              redoRevisionIDs.count <= session.revisions.count else {
            throw OperationError(code: .recoveryRequired)
        }
        try session.validate()
        let catalog = Dictionary(uniqueKeysWithValues: session.revisions.map { ($0.revisionID, $0) })
        for revision in session.revisions { try Self.checkRevision(revision) }
        guard let current = session.currentRevisionID, let active = catalog[current] else {
            throw OperationError(code: .recoveryRequired)
        }
        // Undo is exactly the current root-to-parent chain. Redo is a forward
        // contiguous chain in reverse stack order. No dangling or cycling IDs.
        var ancestry: [RevisionID] = []
        var cursor = active.parentRevisionID
        while let id = cursor {
            guard let revision = catalog[id], ancestry.count < catalog.count else {
                throw OperationError(code: .recoveryRequired)
            }
            ancestry.append(id)
            cursor = revision.parentRevisionID
        }
        guard undoRevisionIDs == Array(ancestry.reversed()) else {
            throw OperationError(code: .recoveryRequired)
        }
        var parent = current
        var seen = Set(undoRevisionIDs + [current])
        for id in redoRevisionIDs.reversed() {
            guard seen.insert(id).inserted, let revision = catalog[id], revision.parentRevisionID == parent else {
                throw OperationError(code: .recoveryRequired)
            }
            parent = id
        }
    }
}

/// Dispatch confines blocking I/O to one dedicated serial executor per owner. There
/// are no detached tasks, SDK objects or unchecked Sendable conformances. Only value
/// receipts cross actors; all OS descriptor lifetimes stay inside SessionStoreIO.
private nonisolated final class SessionStoreExecutor: SerialExecutor {
    private let queue = DispatchQueue(label: "LDUPdf.SessionStore.IO", qos: .utility)

    func enqueue(_ job: consuming ExecutorJob) {
        let unownedJob = UnownedJob(job)
        let executor = asUnownedSerialExecutor()
        queue.async { unownedJob.runSynchronously(on: executor) }
    }
}

private actor SessionStoreIO {
    nonisolated private let executor = SessionStoreExecutor()
    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }
    private let rootURL: URL
    private var pending: [UUID: SessionStorePrepared] = [:]
    private var pair: (UUID, SessionStorePairPrepared)?

    init(rootURL: URL) { self.rootURL = rootURL }

    func catalog() throws(OperationError) -> [SessionStoreJournal] {
        let root = try openRoot()
        guard let sessions = try SessionStoreFD.optionalDirectory(root, "sessions") else { return [] }
        let names = try sessions.names(limit: 256)
        var catalog: [SessionStoreJournal] = []
        var total: Int64 = 0
        var metadata: Int64 = 0
        for name in names.sorted() {
            try SessionStoreFailure.checkCancellation()
            guard let uuid = UUID(uuidString: name), uuid.uuidString.lowercased() == name else {
                throw OperationError(code: .recoveryRequired)
            }
            let directory = try SessionStoreFD.directory(sessions, name, missing: .recoveryRequired)
            let file = try SessionStoreFD.regularFile(directory, "journal.json", missing: .recoveryRequired)
            let size = try file.status().st_size
            guard size > 0 else { throw OperationError(code: .recoveryRequired) }
            guard size <= SessionStoreCodec.byteLimit,
                  metadata <= 67_108_864 - size else { throw OperationError(code: .resourceLimit) }
            metadata += size
            let record = try readRecord(SessionID(rawValue: uuid), directory: directory).record
            for revision in record.session.revisions {
                guard total <= 8_589_934_592 - revision.byteCount else {
                    throw OperationError(code: .resourceLimit)
                }
                total += revision.byteCount
            }
            catalog.append(record)
            try sessions.requireIdentity(name, file: directory)
        }
        try root.requireIdentity("sessions", file: sessions)
        return catalog
    }

    func load(_ id: SessionID) throws(OperationError) -> SessionStoreJournal {
        let root = try openRoot()
        let sessions = try SessionStoreFD.directory(root, "sessions", missing: .recoveryRequired)
        let record = try load(id, sessions: sessions)
        try root.requireIdentity("sessions", file: sessions)
        return record
    }

    func openCommittedSnapshot(_ prior: SessionStoreJournal, revision: DocumentRevision, operationID: UUID)
        throws(OperationError) -> CommittedWorkerSnapshot {
        let root = try openRoot()
        let sessions = try SessionStoreFD.directory(root, "sessions", missing: .verificationFailed)
        let name = prior.session.sessionID.rawValue.uuidString.lowercased()
        let directory = try SessionStoreFD.directory(sessions, name, missing: .verificationFailed)
        guard try readRecord(prior.session.sessionID, directory: directory).record == prior else {
            throw OperationError(code: .revisionConflict)
        }
        let snapshots = try SessionStoreFD.directory(directory, "snapshots", missing: .verificationFailed)
        let file = try SessionStoreFD.regularFile(snapshots, SessionStoreJournal.snapshotName(revision.revisionID), missing: .verificationFailed)
        try file.verify(revision, cancellable: true)
        let info = try file.status()
        let duplicate = fcntl(file.raw, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0 else { throw OperationError(code: .accessRevoked) }
        let identity = Data([UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino)].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
        return CommittedWorkerSnapshot(handle: FileHandle(fileDescriptor: duplicate, closeOnDealloc: false), revision: revision,
            source: WorkerSourceDescriptor(operationID: operationID, sessionID: prior.session.sessionID,
                revision: RevisionBinding(revisionID: revision.revisionID, contentHash: revision.contentHash),
                identity: SourceIdentity(resourceIdentifier: identity, contentHash: revision.contentHash), byteCount: revision.byteCount))
    }

    func verifyIngress(_ path: PrivateRelativePath, revision: DocumentRevision) throws(OperationError) {
        let root = try openRoot()
        let file = try ingress(path, root: root)
        try file.verify(revision, cancellable: true)
    }

    func prepare(_ next: SessionStoreJournal, previous: SessionStoreJournal?,
                 ingress path: PrivateRelativePath?, revision: DocumentRevision?)
        throws(OperationError) -> UUID {
        guard pending.isEmpty, pair == nil else { throw OperationError(code: .revisionConflict) }
        try SessionStoreFailure.checkCancellation()
        try next.validate()
        let data = try SessionStoreCodec.encode(next)
        let root = try openRoot()
        // Open and validate ingress before creating any private candidate artifacts.
        let input: SessionStoreFD?
        if let path { input = try ingress(path, root: root) } else { input = nil }
        if let revision, let input { try input.verify(revision, cancellable: true) }
        let transaction = SessionStorePrepared(root: root, journal: next, bytes: data, previous: previous)
        do {
            if let previous {
                let sessions = try SessionStoreFD.directory(root, "sessions", missing: .recoveryRequired)
                transaction.sessions = sessions
                let directory = try SessionStoreFD.directory(sessions, next.session.sessionID.rawValue.uuidString.lowercased(),
                    missing: .recoveryRequired)
                transaction.directory = directory
                let observed = try readRecord(next.session.sessionID, directory: directory)
                guard observed.record == previous else { throw OperationError(code: .recoveryRequired) }
                transaction.previousBytes = observed.bytes
                transaction.snapshots = try SessionStoreFD.directory(directory, "snapshots", missing: .verificationFailed)
            } else {
                if let sessions = try SessionStoreFD.optionalDirectory(root, "sessions") {
                    transaction.sessions = sessions
                } else {
                    transaction.sessions = try SessionStoreFD.createDirectory(root, "sessions")
                    transaction.createdSessions = true
                }
                guard let sessions = transaction.sessions else { throw OperationError(code: .recoveryRequired) }
                transaction.directory = try SessionStoreFD.createDirectory(sessions,
                    next.session.sessionID.rawValue.uuidString.lowercased())
                transaction.createdSession = true
                guard let directory = transaction.directory else { throw OperationError(code: .recoveryRequired) }
                transaction.snapshots = try SessionStoreFD.createDirectory(directory, "snapshots")
                transaction.createdSnapshots = true
            }
            if let revision, let input, let snapshots = transaction.snapshots {
                let name = SessionStoreJournal.snapshotName(revision.revisionID)
                let output = try SessionStoreFD.createFile(snapshots, name)
                transaction.candidate = (name, output)
                try input.copy(to: output, revision: revision)
                try output.synchronize()
                try snapshots.synchronize()
                try output.verify(revision, cancellable: true)
            }
            guard let directory = transaction.directory, let sessions = transaction.sessions else {
                throw OperationError(code: .recoveryRequired)
            }
            try directory.synchronize()
            try sessions.synchronize()
            try root.synchronize()
            try SessionStoreFailure.checkCancellation()
            let ticket = UUID()
            pending[ticket] = transaction
            return ticket
        } catch {
            do { try cleanup(transaction) }
            catch { throw OperationError(code: .recoveryRequired) }
            throw SessionStoreFailure.map(error)
        }
    }

    func finish(_ ticket: UUID) throws(OperationError) -> SessionStoreJournal {
        guard let transaction = pending[ticket], let directory = transaction.directory,
              let snapshots = transaction.snapshots else { throw OperationError(code: .recoveryRequired) }
        do {
            try SessionStoreFailure.checkCancellation()
            try verifyNamespace(transaction)
            let extras = Set(transaction.candidate.map { [$0.0] } ?? [])
            if let previous = transaction.previous {
                let observed = try readRecord(previous.session.sessionID, directory: directory, extraSnapshots: extras)
                guard observed.record == previous, observed.bytes == transaction.previousBytes else {
                    throw OperationError(code: .recoveryRequired)
                }
            } else {
                guard try !directory.exists("journal.json"),
                      Set(try directory.names(limit: 4)) == ["snapshots"] else {
                    throw OperationError(code: .recoveryRequired)
                }
            }
            if let candidate = transaction.candidate,
               let revision = transaction.journal.session.revisions.first(where: {
                   SessionStoreJournal.snapshotName($0.revisionID) == candidate.0
               }) {
                try snapshots.requireIdentity(candidate.0, file: candidate.1)
                try candidate.1.verify(revision, cancellable: true)
            }
            let name = ".journal-" + UUID().uuidString.lowercased()
            let file = try SessionStoreFD.createFile(directory, name)
            transaction.temporaryJournal = (name, file)
            try file.writeAll(transaction.bytes)
            try file.synchronize()
            guard try file.readBounded(limit: SessionStoreCodec.byteLimit, missing: .recoveryRequired,
                                       cancellable: true) == transaction.bytes else {
                throw OperationError(code: .verificationFailed)
            }
            try verifyNamespace(transaction)
            try directory.requireIdentity(name, file: file)
            if let previousBytes = transaction.previousBytes {
                let existing = try SessionStoreFD.regularFile(directory, "journal.json", missing: .recoveryRequired)
                guard try existing.readBounded(limit: SessionStoreCodec.byteLimit, missing: .recoveryRequired,
                                               cancellable: true) == previousBytes else {
                    throw OperationError(code: .recoveryRequired)
                }
                try directory.requireIdentity("journal.json", file: existing)
            } else if try directory.exists("journal.json") {
                throw OperationError(code: .recoveryRequired)
            }
            try SessionStoreFailure.checkCancellation()
            let result: Int32
            if transaction.previous == nil {
                result = Darwin.renameatx_np(directory.raw, name, directory.raw, "journal.json", UInt32(RENAME_EXCL))
            } else {
                result = Darwin.renameat(directory.raw, name, directory.raw, "journal.json")
            }
            if result != 0 {
                let failure = SessionStoreFailure.posix(errno)
                // A failed syscall is not proof that rename had no effect. Resolve
                // by our temp inode and exact old/new bytes before any cleanup.
                do {
                    try directory.requireIdentity("journal.json", file: file)
                } catch {
                    do {
                        try directory.requireIdentity(name, file: file)
                        if let old = transaction.previousBytes {
                            let prior = try SessionStoreFD.regularFile(directory, "journal.json", missing: .recoveryRequired)
                            guard try prior.readBounded(limit: SessionStoreCodec.byteLimit,
                                missing: .recoveryRequired, cancellable: false) == old else {
                                throw OperationError(code: .recoveryRequired)
                            }
                            try directory.requireIdentity("journal.json", file: prior)
                        } else if try directory.exists("journal.json") {
                            throw OperationError(code: .recoveryRequired)
                        }
                    } catch {
                        transaction.renamed = true // Ambiguous: retain every artifact.
                        throw OperationError(code: .recoveryRequired)
                    }
                    throw failure
                }
            }
            transaction.renamed = true
            // No cancellable call from here through durability and readback.
            try directory.synchronize()
            let observed = try readRecord(transaction.journal.session.sessionID, directory: directory,
                                          cancellable: false)
            guard observed.bytes == transaction.bytes, observed.record == transaction.journal else {
                throw OperationError(code: .recoveryRequired)
            }
            try verifyNamespace(transaction)
            pending.removeValue(forKey: ticket)
            return observed.record
        } catch {
            if transaction.renamed { throw OperationError(code: .recoveryRequired) }
            throw SessionStoreFailure.map(error)
        }
    }

    func abort(_ ticket: UUID) throws(OperationError) {
        guard let transaction = pending.removeValue(forKey: ticket) else {
            throw OperationError(code: .recoveryRequired)
        }
        // Retain snapshots and journal if rename happened, even when fsync or
        // readback failed. No caller can mistake this for a pre-commit cancellation.
        guard !transaction.renamed else { throw OperationError(code: .recoveryRequired) }
        try cleanup(transaction)
    }

    /// Stage a complete replacement of the existing authoritative namespace.
    /// Copying immutable files (rather than linking them) retains nlink == 1 and
    /// keeps the current ingress/descriptor and per-session schema rules intact.
    func preparePair(previous: [SessionStoreJournal], next: [SessionStoreJournal],
                     mutations: [SessionRevisionMutation]) throws(OperationError) -> UUID {
        guard pending.isEmpty, pair == nil else { throw OperationError(code: .revisionConflict) }
        let originals = try catalog()
        for old in previous {
            guard originals.contains(old) else { throw OperationError(code: .revisionConflict) }
        }
        var total: Int64 = 0
        for old in originals {
            let updated = next.first { $0.session.sessionID == old.session.sessionID } ?? old
            for revision in updated.session.revisions {
                guard total <= 8_589_934_592 - revision.byteCount else { throw OperationError(code: .resourceLimit) }
                total += revision.byteCount
            }
        }
        let root = try openRoot()
        let sessions = try SessionStoreFD.directory(root, "sessions", missing: .recoveryRequired)
        let name = ".move-stage-" + UUID().uuidString.lowercased()
        let staged = try SessionStoreFD.createDirectory(root, name)
        let prepared = SessionStorePairPrepared(root: root, original: sessions, staged: staged,
            name: name, originals: originals, next: next)
        do {
            try prepared.own([name], file: staged, directory: true)
            var metadata = 0
            for old in originals {
                try SessionStoreFailure.checkCancellation()
                let id = old.session.sessionID, leaf = id.rawValue.uuidString.lowercased()
                let original = try SessionStoreFD.directory(sessions, leaf, missing: .recoveryRequired)
                let observed = try readRecord(id, directory: original)
                guard observed.record == old else { throw OperationError(code: .revisionConflict) }
                let updated = next.first { $0.session.sessionID == id } ?? old
                let data: Data
                if updated == old { data = observed.bytes }
                else { data = try SessionStoreCodec.encode(updated) }
                guard metadata <= 67_108_864 - data.count else { throw OperationError(code: .resourceLimit) }
                metadata += data.count
                let destination = try SessionStoreFD.createDirectory(staged, leaf)
                try prepared.own([name, leaf], file: destination, directory: true)
                let snapshots = try SessionStoreFD.createDirectory(destination, "snapshots")
                try prepared.own([name, leaf, "snapshots"], file: snapshots, directory: true)
                let oldSnapshots = try SessionStoreFD.directory(original, "snapshots", missing: .verificationFailed)
                for revision in updated.session.revisions {
                    let snapshotName = SessionStoreJournal.snapshotName(revision.revisionID)
                    let output: SessionStoreFD
                    if let change = mutations.first(where: { $0.expectedSession.sessionID == id && $0.revision == revision }) {
                        let input = try ingress(change.snapshotFile, root: root)
                        output = try SessionStoreFD.createFile(snapshots, snapshotName)
                        try prepared.own([name, leaf, "snapshots", snapshotName], file: output, directory: false)
                        try input.copy(to: output, revision: revision)
                    } else {
                        let input = try SessionStoreFD.regularFile(oldSnapshots, snapshotName, missing: .verificationFailed)
                        // Clone immutable history with independent inodes. Never fall back
                        // to rewriting the entire catalog on a non-cloning filesystem.
                        guard Darwin.fclonefileat(input.raw, snapshots.raw, snapshotName, 0) == 0 else {
                            throw SessionStoreFailure.posix(errno)
                        }
                        output = try SessionStoreFD.regularFile(snapshots, snapshotName, missing: .recoveryRequired)
                        try prepared.own([name, leaf, "snapshots", snapshotName], file: output, directory: false)
                    }
                    try output.synchronize()
                    try output.verify(revision, cancellable: true)
                }
                try snapshots.synchronize()
                let journal = try SessionStoreFD.createFile(destination, "journal.json")
                try prepared.own([name, leaf, "journal.json"], file: journal, directory: false)
                try journal.writeAll(data)
                try journal.synchronize()
                try destination.synchronize()
                let readback = try readRecord(id, directory: destination)
                guard readback.record == updated, readback.bytes == data else { throw OperationError(code: .verificationFailed) }
                try sessions.requireIdentity(leaf, file: original)
            }
            try staged.synchronize()
            try root.synchronize()
            let ticket = UUID()
            pair = (ticket, prepared)
            return ticket
        } catch {
            do { try cleanupPairStage(prepared) }
            catch { throw OperationError(code: .recoveryRequired) }
            throw SessionStoreFailure.map(error)
        }
    }

    func validatePair(_ ticket: UUID) throws(OperationError) {
        guard let (id, prepared) = pair, id == ticket else { throw OperationError(code: .recoveryRequired) }
        try SessionStoreFailure.checkCancellation()
        let root = try openRoot()
        try root.requireSame(as: prepared.root)
        try root.requireIdentity("sessions", file: prepared.original)
        try root.requireIdentity(prepared.name, file: prepared.staged)
        // Exact old catalog and exact staged catalog are checked immediately
        // before the sole authority mutation, including all immutable bytes.
        guard try catalog() == prepared.originals else { throw OperationError(code: .revisionConflict) }
        let expectedNames = Set(prepared.originals.map { $0.session.sessionID.rawValue.uuidString.lowercased() })
        guard Set(try prepared.staged.names(limit: 256)) == expectedNames else { throw OperationError(code: .recoveryRequired) }
        for old in prepared.originals {
            let expected = prepared.next.first { $0.session.sessionID == old.session.sessionID } ?? old
            guard try load(old.session.sessionID, sessions: prepared.staged) == expected else {
                throw OperationError(code: .verificationFailed)
            }
        }
    }

    func finishPair(_ ticket: UUID) throws(OperationError) -> OperationError? {
        guard let (id, prepared) = pair, id == ticket else { throw OperationError(code: .recoveryRequired) }
        let root = try openRoot()
        try root.requireSame(as: prepared.root)
        try root.requireIdentity("sessions", file: prepared.original)
        try root.requireIdentity(prepared.name, file: prepared.staged)
        try SessionStoreFailure.checkCancellation()
        let result = Darwin.renameatx_np(root.raw, prepared.name, root.raw, "sessions", UInt32(RENAME_SWAP))
        if result != 0 {
            let failure = SessionStoreFailure.posix(errno)
            do { try root.requireIdentity("sessions", file: prepared.staged) }
            catch {
                do {
                    try root.requireIdentity("sessions", file: prepared.original)
                    try root.requireIdentity(prepared.name, file: prepared.staged)
                } catch {
                    prepared.exchanged = true // uncertain: never delete or compensate
                    throw OperationError(code: .recoveryRequired)
                }
                throw failure
            }
        }
        prepared.exchanged = true
        // No cancellation checks after the authority exchange.
        try root.synchronize()
        try root.requireIdentity("sessions", file: prepared.staged)
        for old in prepared.originals {
            let expected = prepared.next.first { $0.session.sessionID == old.session.sessionID } ?? old
            let directory = try SessionStoreFD.directory(prepared.staged,
                old.session.sessionID.rawValue.uuidString.lowercased(), missing: .recoveryRequired)
            guard try readRecord(old.session.sessionID, directory: directory, cancellable: false).record == expected else {
                throw OperationError(code: .recoveryRequired)
            }
        }
        try openRoot().requireSame(as: prepared.root)
        try root.requireIdentity("sessions", file: prepared.staged)
        pair = nil
        // The exchanged-out namespace is obsolete PRIVATE staging. A cleanup
        // fault cannot undo the already durable, independently read-back commit.
        do { try removeObsoletePair(prepared); return nil }
        catch { return OperationError(code: .recoveryRequired) }
    }

    func abortPair(_ ticket: UUID) throws(OperationError) {
        guard let (id, prepared) = pair, id == ticket else { throw OperationError(code: .recoveryRequired) }
        pair = nil
        guard !prepared.exchanged else { throw OperationError(code: .recoveryRequired) }
        try cleanupPairStage(prepared)
    }

    private func cleanupPairStage(_ prepared: SessionStorePairPrepared) throws(OperationError) {
        try prepared.root.requireIdentity(prepared.name, file: prepared.staged)
        for owned in prepared.owned.reversed() {
            var parent = prepared.root
            for component in owned.path.dropLast() { parent = try SessionStoreFD.directory(parent, component) }
            guard let name = owned.path.last else { throw OperationError(code: .recoveryRequired) }
            let file: SessionStoreFD
            if owned.directory { file = try SessionStoreFD.directory(parent, name) }
            else { file = try SessionStoreFD.regularFile(parent, name, missing: .recoveryRequired) }
            let status = try file.status()
            guard status.st_dev == owned.device, status.st_ino == owned.inode else { throw OperationError(code: .recoveryRequired) }
            try parent.removeOwned(name, file: file, directory: owned.directory)
        }
    }

    private func removeObsoletePair(_ prepared: SessionStorePairPrepared) throws(OperationError) {
        try prepared.root.requireIdentity(prepared.name, file: prepared.original)
        for record in prepared.originals {
            let name = record.session.sessionID.rawValue.uuidString.lowercased()
            let directory = try SessionStoreFD.directory(prepared.original, name)
            guard try readRecord(record.session.sessionID, directory: directory, cancellable: false).record == record else {
                throw OperationError(code: .recoveryRequired)
            }
            let snapshots = try SessionStoreFD.directory(directory, "snapshots")
            for revision in record.session.revisions {
                let leaf = SessionStoreJournal.snapshotName(revision.revisionID)
                let file = try SessionStoreFD.regularFile(snapshots, leaf, missing: .recoveryRequired)
                try snapshots.removeOwned(leaf, file: file)
            }
            try directory.removeOwned("snapshots", file: snapshots, directory: true)
            let journal = try SessionStoreFD.regularFile(directory, "journal.json", missing: .recoveryRequired)
            try directory.removeOwned("journal.json", file: journal)
            try prepared.original.removeOwned(name, file: directory, directory: true)
        }
        try prepared.root.removeOwned(prepared.name, file: prepared.original, directory: true)
    }

    private func openRoot() throws(OperationError) -> SessionStoreFD {
        guard rootURL.isFileURL, rootURL.host == nil || rootURL.host == "" || rootURL.host == "localhost" else {
            throw OperationError(code: .unsupportedContent)
        }
        let path = rootURL.path
        guard path.hasPrefix("/"), path.utf8.count <= 4_096, !path.contains("\u{0000}") else {
            throw OperationError(code: .unsupportedContent)
        }
        let components = path.split(separator: "/").map(String.init)
        guard !components.isEmpty, components.count <= 128,
              components.allSatisfy({ $0 != "." && $0 != ".." && $0.utf8.count <= 255 }) else {
            throw OperationError(code: .unsupportedContent)
        }
        let raw = Darwin.open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard raw >= 0 else { throw SessionStoreFailure.posix(errno) }
        var current = SessionStoreFD(raw)
        for component in components {
            current = try SessionStoreFD.directory(current, component, privateMode: false)
        }
        try current.requirePrivate(directory: true)
        return current
    }

    private func ingress(_ path: PrivateRelativePath, root: SessionStoreFD) throws(OperationError) -> SessionStoreFD {
        try path.validate()
        let components = path.rawValue.split(separator: "/").map(String.init)
        guard components.count <= 32, path.rawValue.utf8.count <= 4_096,
              components.allSatisfy({ $0.utf8.count <= 255 }), let name = components.last else {
            throw OperationError(code: .unsupportedContent)
        }
        // Parent provenance admits this read-only staged file. Its relative path
        // alone is not evidence of a worker result or selected-source authority.
        var parent = root
        for component in components.dropLast() { parent = try SessionStoreFD.directory(parent, component) }
        return try SessionStoreFD.regularFile(parent, name, missing: .verificationFailed)
    }

    private func load(_ id: SessionID, sessions: SessionStoreFD) throws(OperationError) -> SessionStoreJournal {
        let name = id.rawValue.uuidString.lowercased()
        let directory = try SessionStoreFD.directory(sessions, name, missing: .recoveryRequired)
        let record = try readRecord(id, directory: directory).record
        try sessions.requireIdentity(name, file: directory)
        return record
    }

    private func readRecord(_ id: SessionID, directory: SessionStoreFD,
                            extraSnapshots: Set<String> = [], cancellable: Bool = true)
        throws(OperationError) -> (record: SessionStoreJournal, bytes: Data) {
        let file = try SessionStoreFD.regularFile(directory, "journal.json", missing: .recoveryRequired)
        let bytes = try file.readBounded(limit: SessionStoreCodec.byteLimit, missing: .recoveryRequired,
                                        cancellable: cancellable)
        let record = try SessionStoreCodec.decode(bytes)
        guard record.session.sessionID == id,
              Set(try directory.names(limit: 4)) == ["journal.json", "snapshots"] else {
            throw OperationError(code: .recoveryRequired)
        }
        let snapshots = try SessionStoreFD.directory(directory, "snapshots", missing: .verificationFailed)
        let expected = Set(record.session.revisions.map { SessionStoreJournal.snapshotName($0.revisionID) })
        let actual = Set(try snapshots.names(limit: 1_025))
        // Missing committed bytes are a verification failure; unrecognized extra
        // artifacts are recovery evidence and are never swept on reopen/import.
        guard expected.isSubset(of: actual) else { throw OperationError(code: .verificationFailed) }
        guard actual == expected.union(extraSnapshots) else { throw OperationError(code: .recoveryRequired) }
        for revision in record.session.revisions {
            let snapshot = try SessionStoreFD.regularFile(snapshots, SessionStoreJournal.snapshotName(revision.revisionID),
                                                          missing: .verificationFailed)
            try snapshot.verify(revision, cancellable: cancellable)
            try snapshots.requireIdentity(SessionStoreJournal.snapshotName(revision.revisionID), file: snapshot)
        }
        try directory.requireIdentity("snapshots", file: snapshots)
        try directory.requireIdentity("journal.json", file: file)
        return (record, bytes)
    }

    private func verifyNamespace(_ transaction: SessionStorePrepared) throws(OperationError) {
        let root = try openRoot()
        try root.requireSame(as: transaction.root)
        let sessions = try SessionStoreFD.directory(root, "sessions", missing: .recoveryRequired)
        let directory = try SessionStoreFD.directory(sessions,
            transaction.journal.session.sessionID.rawValue.uuidString.lowercased(), missing: .recoveryRequired)
        let snapshots = try SessionStoreFD.directory(directory, "snapshots", missing: .verificationFailed)
        guard let ownedDirectory = transaction.directory, let ownedSnapshots = transaction.snapshots else {
            throw OperationError(code: .recoveryRequired)
        }
        try directory.requireSame(as: ownedDirectory)
        try snapshots.requireSame(as: ownedSnapshots)
    }

    private func cleanup(_ transaction: SessionStorePrepared) throws(OperationError) {
        if let temporary = transaction.temporaryJournal, let directory = transaction.directory {
            try directory.removeOwned(temporary.0, file: temporary.1)
        }
        if let candidate = transaction.candidate, let snapshots = transaction.snapshots {
            try snapshots.removeOwned(candidate.0, file: candidate.1)
        }
        if transaction.createdSnapshots, let directory = transaction.directory, let snapshots = transaction.snapshots {
            try directory.removeOwned("snapshots", file: snapshots, directory: true)
        }
        if transaction.createdSession, let sessions = transaction.sessions, let directory = transaction.directory {
            try sessions.removeOwned(transaction.journal.session.sessionID.rawValue.uuidString.lowercased(),
                                     file: directory, directory: true)
        }
        if transaction.createdSessions, let sessions = transaction.sessions {
            try transaction.root.removeOwned("sessions", file: sessions, directory: true)
        }
    }
}

/// Never Sendable: these references and descriptors are confined to the I/O actor.
private nonisolated final class SessionStorePrepared {
    let root: SessionStoreFD
    let journal: SessionStoreJournal
    let bytes: Data
    let previous: SessionStoreJournal?
    var previousBytes: Data?
    var sessions: SessionStoreFD?
    var directory: SessionStoreFD?
    var snapshots: SessionStoreFD?
    var candidate: (String, SessionStoreFD)?
    var temporaryJournal: (String, SessionStoreFD)?
    var createdSessions = false
    var createdSession = false
    var createdSnapshots = false
    var renamed = false

    init(root: SessionStoreFD, journal: SessionStoreJournal, bytes: Data, previous: SessionStoreJournal?) {
        self.root = root
        self.journal = journal
        self.bytes = bytes
        self.previous = previous
    }
}

/// Confined to SessionStoreIO. Inode witnesses bound pre-commit cleanup without
/// retaining a descriptor for every snapshot in the bounded workspace catalog.
private nonisolated final class SessionStorePairPrepared {
    struct Owned {
        let path: [String]
        let device: dev_t
        let inode: ino_t
        let directory: Bool
    }
    let root: SessionStoreFD
    let original: SessionStoreFD
    let staged: SessionStoreFD
    let name: String
    let originals: [SessionStoreJournal]
    let next: [SessionStoreJournal]
    var owned: [Owned] = []
    var exchanged = false
    init(root: SessionStoreFD, original: SessionStoreFD, staged: SessionStoreFD, name: String,
         originals: [SessionStoreJournal], next: [SessionStoreJournal]) {
        self.root = root; self.original = original; self.staged = staged; self.name = name
        self.originals = originals; self.next = next
    }
    func own(_ path: [String], file: SessionStoreFD, directory: Bool) throws(OperationError) {
        let status = try file.status()
        owned.append(.init(path: path, device: status.st_dev, inode: status.st_ino, directory: directory))
    }
}

private nonisolated final class SessionStoreFD {
    let raw: Int32
    init(_ raw: Int32) { self.raw = raw }
    deinit { Darwin.close(raw) } // close is never retried: an EINTR may already have closed it.

    func status() throws(OperationError) -> stat {
        var value = stat()
        guard Darwin.fstat(raw, &value) == 0 else { throw SessionStoreFailure.posix(errno) }
        return value
    }

    func requirePrivate(directory: Bool) throws(OperationError) {
        let value = try status()
        let kind = value.st_mode & mode_t(S_IFMT)
        guard kind == mode_t(directory ? S_IFDIR : S_IFREG), value.st_uid == geteuid(),
              value.st_mode & 0o077 == 0, directory || value.st_nlink == 1 else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    func requireSame(as other: SessionStoreFD) throws(OperationError) {
        let a = try status(), b = try other.status()
        guard a.st_dev == b.st_dev, a.st_ino == b.st_ino else {
            throw OperationError(code: .recoveryRequired)
        }
    }

    func exists(_ name: String) throws(OperationError) -> Bool {
        var value = stat()
        if Darwin.fstatat(raw, name, &value, AT_SYMLINK_NOFOLLOW) == 0 {
            guard value.st_mode & mode_t(S_IFMT) != mode_t(S_IFLNK) else {
                throw OperationError(code: .unsupportedContent)
            }
            return true
        }
        let code = errno
        if code == ENOENT { return false }
        throw SessionStoreFailure.posix(code)
    }

    static func optionalDirectory(_ parent: SessionStoreFD, _ name: String)
        throws(OperationError) -> SessionStoreFD? {
        guard try parent.exists(name) else { return nil }
        return try directory(parent, name)
    }

    static func directory(_ parent: SessionStoreFD, _ name: String,
                          missing: OperationErrorCode = .destinationUnavailable, privateMode: Bool = true)
        throws(OperationError) -> SessionStoreFD {
        _ = try parent.exists(name)
        let raw = Darwin.openat(parent.raw, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard raw >= 0 else { throw SessionStoreFailure.posix(errno, missing: missing) }
        let result = SessionStoreFD(raw)
        if privateMode { try result.requirePrivate(directory: true) }
        return result
    }

    static func regularFile(_ parent: SessionStoreFD, _ name: String,
                            missing: OperationErrorCode) throws(OperationError) -> SessionStoreFD {
        _ = try parent.exists(name)
        let raw = Darwin.openat(parent.raw, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard raw >= 0 else { throw SessionStoreFailure.posix(errno, missing: missing) }
        let result = SessionStoreFD(raw)
        try result.requirePrivate(directory: false)
        return result
    }

    static func createDirectory(_ parent: SessionStoreFD, _ name: String)
        throws(OperationError) -> SessionStoreFD {
        guard try !parent.exists(name) else { throw OperationError(code: .recoveryRequired) }
        guard Darwin.mkdirat(parent.raw, name, 0o700) == 0 else { throw SessionStoreFailure.posix(errno) }
        // If the just-created namespace cannot be opened, ownership cannot be
        // proven for cleanup. Preserve it and require recovery instead of claiming
        // a clean rollback after an fd exhaustion, permission change or path race.
        let descriptor = Darwin.openat(parent.raw, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw OperationError(code: .recoveryRequired) }
        let result = SessionStoreFD(descriptor)
        do { try result.requirePrivate(directory: true) }
        catch {
            do { try parent.removeOwned(name, file: result, directory: true) }
            catch { throw OperationError(code: .recoveryRequired) }
            throw error
        }
        return result
    }

    static func createFile(_ parent: SessionStoreFD, _ name: String) throws(OperationError) -> SessionStoreFD {
        _ = try parent.exists(name)
        let raw = Darwin.openat(parent.raw, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard raw >= 0 else { throw SessionStoreFailure.posix(errno) }
        let result = SessionStoreFD(raw)
        do { try result.requirePrivate(directory: false) }
        catch {
            do { try parent.removeOwned(name, file: result) }
            catch { throw OperationError(code: .recoveryRequired) }
            throw error
        }
        return result
    }

    func requireIdentity(_ name: String, file: SessionStoreFD) throws(OperationError) {
        var named = stat()
        guard Darwin.fstatat(raw, name, &named, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw SessionStoreFailure.posix(errno, missing: .recoveryRequired)
        }
        guard named.st_mode & mode_t(S_IFMT) != mode_t(S_IFLNK) else {
            throw OperationError(code: .unsupportedContent)
        }
        let owned = try file.status()
        guard named.st_dev == owned.st_dev, named.st_ino == owned.st_ino else {
            throw OperationError(code: .recoveryRequired)
        }
    }

    func removeOwned(_ name: String, file: SessionStoreFD, directory: Bool = false) throws(OperationError) {
        try requireIdentity(name, file: file)
        guard Darwin.unlinkat(raw, name, directory ? AT_REMOVEDIR : 0) == 0 else {
            throw SessionStoreFailure.posix(errno)
        }
        try synchronize()
    }

    func synchronize() throws(OperationError) {
        while Darwin.fsync(raw) != 0 {
            let code = errno
            if code == EINTR { continue }
            throw SessionStoreFailure.posix(code)
        }
    }

    func names(limit: Int) throws(OperationError) -> [String] {
        // A new open file description avoids sharing a directory offset with an
        // earlier listing. fdopendir owns its descriptor after a successful call.
        let duplicate = Darwin.openat(raw, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard duplicate >= 0 else { throw SessionStoreFailure.posix(errno) }
        guard let directory = Darwin.fdopendir(duplicate) else {
            let code = errno
            Darwin.close(duplicate)
            throw SessionStoreFailure.posix(code)
        }
        defer { Darwin.closedir(directory) }
        var result: [String] = []
        while true {
            errno = 0
            guard let entry = Darwin.readdir(directory) else {
                let code = errno
                if code == EINTR { continue }
                guard code == 0 else { throw SessionStoreFailure.posix(code) }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(validatingUTF8: $0)
                }
            }
            guard let name else { throw OperationError(code: .unsupportedContent) }
            if name == "." || name == ".." { continue }
            guard result.count < limit else { throw OperationError(code: .resourceLimit) }
            result.append(name)
        }
        return result
    }

    private func unchanged(_ before: stat) throws(OperationError) {
        let after = try status()
        guard before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw OperationError(code: .verificationFailed)
        }
    }

    private func readChunk(_ buffer: inout [UInt8], count: Int, offset: Int64) throws(OperationError) -> Int {
        while true {
            let read = buffer.withUnsafeMutableBytes {
                Darwin.pread(raw, $0.baseAddress, count, off_t(offset))
            }
            if read >= 0 { return read }
            let code = errno
            if code == EINTR { continue }
            throw SessionStoreFailure.posix(code, missing: .verificationFailed)
        }
    }

    func readBounded(limit: Int, missing: OperationErrorCode, cancellable: Bool) throws(OperationError) -> Data {
        let before = try status()
        guard before.st_size > 0, before.st_size <= limit else { throw OperationError(code: missing) }
        var bytes = Data()
        bytes.reserveCapacity(Int(before.st_size))
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var offset: Int64 = 0
        while offset < before.st_size {
            if cancellable { try SessionStoreFailure.checkCancellation() }
            let requested = min(buffer.count, Int(before.st_size - offset))
            let count = try readChunk(&buffer, count: requested, offset: offset)
            guard count > 0 else { throw OperationError(code: missing) }
            bytes.append(contentsOf: buffer.prefix(count))
            offset += Int64(count)
        }
        guard try readChunk(&buffer, count: 1, offset: offset) == 0 else { throw OperationError(code: missing) }
        try unchanged(before)
        return bytes
    }

    func verify(_ revision: DocumentRevision, cancellable: Bool) throws(OperationError) {
        try stream(revision, output: nil, cancellable: cancellable)
    }

    func copy(to output: SessionStoreFD, revision: DocumentRevision) throws(OperationError) {
        try stream(revision, output: output, cancellable: true)
    }

    private func stream(_ revision: DocumentRevision, output: SessionStoreFD?, cancellable: Bool)
        throws(OperationError) {
        let before = try status()
        guard before.st_size == revision.byteCount, before.st_size > 0, before.st_size <= 536_870_912 else {
            throw OperationError(code: .verificationFailed)
        }
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var offset: Int64 = 0
        while offset < before.st_size {
            if cancellable { try SessionStoreFailure.checkCancellation() }
            let requested = min(buffer.count, Int(before.st_size - offset))
            let count = try readChunk(&buffer, count: requested, offset: offset)
            guard count > 0 else { throw OperationError(code: .verificationFailed) }
            let bytes = Data(buffer.prefix(count))
            hasher.update(data: bytes)
            if let output { try output.writeAll(bytes, offset: offset) }
            offset += Int64(count)
        }
        guard try readChunk(&buffer, count: 1, offset: offset) == 0 else {
            throw OperationError(code: .verificationFailed)
        }
        try unchanged(before)
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard hash == revision.contentHash.lowercased() else { throw OperationError(code: .verificationFailed) }
    }

    func writeAll(_ bytes: Data, offset: Int64 = 0) throws(OperationError) {
        var completed = 0
        while completed < bytes.count {
            try SessionStoreFailure.checkCancellation()
            let written = bytes.withUnsafeBytes { buffer in
                Darwin.pwrite(raw, buffer.baseAddress!.advanced(by: completed),
                              min(65_536, bytes.count - completed), off_t(offset + Int64(completed)))
            }
            if written < 0 {
                let code = errno
                if code == EINTR { continue }
                throw SessionStoreFailure.posix(code)
            }
            guard written > 0 else { throw OperationError(code: .destinationUnavailable) }
            completed += written
        }
    }
}

private nonisolated enum SessionStoreCodec {
    static let byteLimit = 16_777_216

    static func encode(_ record: SessionStoreJournal) throws(OperationError) -> Data {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            encoder.dateEncodingStrategy = .custom { date, encoder in
                var value = encoder.singleValueContainer()
                try value.encode(try dateString(date))
            }
            let bytes = try encoder.encode(record)
            guard bytes.count <= byteLimit else { throw OperationError(code: .resourceLimit) }
            // Admission precedes any filesystem mutation. This also ensures that
            // every timestamp and T009 optional field round-trips without loss.
            guard try decode(bytes) == record else { throw OperationError(code: .unsupportedContent) }
            return bytes
        } catch let error as OperationError { throw error }
        catch { throw OperationError(code: .unsupportedContent) }
    }

    static func decode(_ bytes: Data) throws(OperationError) -> SessionStoreJournal {
        do {
            guard !bytes.isEmpty, bytes.count <= byteLimit else {
                throw OperationError(code: .recoveryRequired)
            }
            var gate = SessionStoreJSONGate(bytes: Array(bytes))
            try gate.validate()
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .custom { decoder in
                let value = try decoder.singleValueContainer().decode(String.self)
                return try date(value)
            }
            return try decoder.decode(SessionStoreJournal.self, from: bytes)
        } catch let error as OperationError {
            switch error.code {
            case .unsupportedFormat, .verificationFailed, .resourceLimit: throw error
            default: throw OperationError(code: .recoveryRequired)
            }
        } catch { throw OperationError(code: .recoveryRequired) }
    }

    private static func formatter() -> ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }

    // JSONEncoder.iso8601 truncates fractional seconds. Preserve the Date's exact
    // reference interval with a bounded ISO-8601 decimal fraction instead. Integral
    // dates keep the standard T009 ISO-8601 spelling used by existing readbacks.
    private static func dateString(_ date: Date) throws(OperationError) -> String {
        let interval = date.timeIntervalSinceReferenceDate
        guard interval.isFinite, interval >= -63_113_904_000, interval < 252_423_993_600 else {
            throw OperationError(code: .unsupportedContent)
        }
        let integral = floor(interval)
        let base = formatter().string(from: Date(timeIntervalSinceReferenceDate: integral))
        guard base.utf8.count == 20, base.hasSuffix("Z") else {
            throw OperationError(code: .unsupportedContent)
        }
        let fraction = interval - integral
        if fraction == 0 { return base }
        var digits = String(format: "%.17f", locale: Locale(identifier: "en_US_POSIX"), fraction)
        digits.removeFirst() // The leading zero; keep the decimal point.
        while digits.last == "0" { digits.removeLast() }
        return String(base.dropLast()) + digits + "Z"
    }

    private static func date(_ string: String) throws(OperationError) -> Date {
        let bytes = Array(string.utf8)
        guard bytes.count >= 20, bytes.count <= 38, bytes.last == 90 else {
            throw OperationError(code: .recoveryRequired)
        }
        let base: String
        let fraction: Double
        if bytes.count == 20 {
            base = string
            fraction = 0
        } else {
            guard bytes[19] == 46, bytes.count > 21,
                  bytes[20..<(bytes.count - 1)].allSatisfy({ (48...57).contains($0) }),
                  let value = Double("0" + String(decoding: bytes[19..<(bytes.count - 1)], as: UTF8.self)) else {
                throw OperationError(code: .recoveryRequired)
            }
            base = String(decoding: bytes[0..<19], as: UTF8.self) + "Z"
            fraction = value
        }
        let format = formatter()
        guard let whole = format.date(from: base), format.string(from: whole) == base else {
            throw OperationError(code: .recoveryRequired)
        }
        return Date(timeIntervalSinceReferenceDate: whole.timeIntervalSinceReferenceDate + fraction)
    }
}

/// Syntax preflight rejects duplicate object keys (including escaped equivalents),
/// excessive nesting and token counts before Codable reads the strict T009 schema.
/// It does not reinterpret document metadata or confer authority on JSON values.
private nonisolated struct SessionStoreJSONGate {
    let bytes: [UInt8]
    private var index = 0
    private var tokens = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func validate() throws(OperationError) {
        skipSpace()
        guard index < bytes.count, bytes[index] == 123 else { throw invalid() }
        try value(depth: 0)
        skipSpace()
        guard index == bytes.count else { throw invalid() }
    }

    private func invalid() -> OperationError { OperationError(code: .recoveryRequired) }

    private mutating func skipSpace() {
        while index < bytes.count, [UInt8(32), 9, 10, 13].contains(bytes[index]) { index += 1 }
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        skipSpace()
        guard index < bytes.count, bytes[index] == byte else { return false }
        index += 1
        return true
    }

    private mutating func value(depth: Int) throws(OperationError) {
        tokens += 1
        guard depth <= 32, tokens <= 2_000_000 else { throw invalid() }
        skipSpace()
        guard index < bytes.count else { throw invalid() }
        switch bytes[index] {
        case 123:
            index += 1
            var keys = Set<String>()
            if consume(125) { return }
            repeat {
                skipSpace()
                let start = index
                try string()
                guard index - start <= 256 else { throw invalid() }
                let key: String
                do { key = try JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) }
                catch { throw invalid() }
                guard keys.insert(key).inserted, keys.count <= 64, consume(58) else { throw invalid() }
                try value(depth: depth + 1)
                if consume(125) { return }
                guard consume(44) else { throw invalid() }
            } while true
        case 91:
            index += 1
            if consume(93) { return }
            repeat {
                try value(depth: depth + 1)
                if consume(93) { return }
                guard consume(44) else { throw invalid() }
            } while true
        case 34: try string()
        case 116: try literal([116, 114, 117, 101])
        case 102: try literal([102, 97, 108, 115, 101])
        case 110: try literal([110, 117, 108, 108])
        default:
            let start = index
            while index < bytes.count, (48...57).contains(bytes[index]) || [UInt8(45), 43, 46, 101, 69].contains(bytes[index]) {
                index += 1
            }
            guard index > start, index - start <= 128 else { throw invalid() }
            // JSONDecoder remains responsible for the precise number grammar.
        }
    }

    private mutating func literal(_ expected: [UInt8]) throws(OperationError) {
        guard index + expected.count <= bytes.count,
              bytes[index..<(index + expected.count)].elementsEqual(expected) else { throw invalid() }
        index += expected.count
    }

    private mutating func string() throws(OperationError) {
        guard index < bytes.count, bytes[index] == 34 else { throw invalid() }
        index += 1
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == 34 { return }
            guard byte >= 32 else { throw invalid() }
            if byte == 92 {
                guard index < bytes.count else { throw invalid() }
                let escaped = bytes[index]
                index += 1
                if escaped == 117 {
                    guard index + 4 <= bytes.count,
                          bytes[index..<(index + 4)].allSatisfy({
                              (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                          }) else { throw invalid() }
                    index += 4
                } else if ![UInt8(34), 92, 47, 98, 102, 110, 114, 116].contains(escaped) {
                    throw invalid()
                }
            }
        }
        throw invalid()
    }
}
