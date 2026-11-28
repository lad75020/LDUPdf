import Darwin
import Foundation

/// Process-local intent. Selections identify two already explicitly opened
/// documents; optional outputs are the existing explicit Save As selections.
nonisolated struct MultiDocumentMoveRequest: Sendable {
    let operationID: UUID
    let source: PageSelection
    let destination: OperationSourceBinding
    let at: Int
    let sourceOutput: FileAccessSelection?
    let destinationOutput: FileAccessSelection?

    var operation: OperationRequest {
        OperationRequest(operationID: operationID, sessionID: source.source.sessionID,
            expectedRevisionID: source.source.revisionID,
            command: .pages(command: .move(source: source, destination: destination, at: at)),
            idempotencyKey: operationID, additionalSources: [destination])
    }
}

/// Exactly one entry per private result, in source/destination order. A nil
/// selectionID means Save As was not requested. A receipt plus failure means a
/// copy exists but subsequent readback/saved-state recording needs inspection.
nonisolated struct MultiDocumentMovePublication: Sendable {
    let sessionID: SessionID
    let revision: RevisionBinding
    let selectionID: UUID?
    let receipt: OutputPublicationReceipt?
    let failure: OperationError?
}

nonisolated struct MultiDocumentMoveResult: Sendable {
    let transaction: MultiDocumentRevisionTransaction
    let sessions: [DocumentSession]
    let publications: [MultiDocumentMovePublication]
    let postCommitFailure: OperationError?
}

#if DEBUG
/// Observes real boundaries only. No substituted worker reply, policy, candidate
/// or release-only bypass. Fixture mutation and cancellation remain test-owned.
nonisolated enum MoveQualificationPoint: Sendable {
    case outputReadBack(SessionID)
    case destinationStaged(URL), bothStaged(URL, URL)
}
#endif

/// Used only while ReaderDocumentService owns its existing scheduler reservation.
/// It owns no worker, grant store, backend, source URL or publication lifetime.
@MainActor final class MultiDocumentMoveCoordinator {
    private let reader: ReaderDocumentService
    init(reader: ReaderDocumentService) { self.reader = reader }

    nonisolated struct Prepared: Sendable {
        let mutation: SessionRevisionMutation
        let mapping: PageMapping
        let metadata: ReaderDocumentService.Metadata
    }

    func execute(_ move: MultiDocumentMoveRequest, reservation: ReaderMoveReservation,
                 reporter: SchedulerReporter) async throws -> MultiDocumentMoveResult {
        guard reservation.operationID == move.operationID else { throw OperationError(code: .revisionConflict) }
        try move.operation.validate()
        guard move.source.source.sessionID != move.destination.sessionID else { throw OperationError(code: .revisionConflict) }
        let selectedIDs = move.source.range.pageIDs
        guard !selectedIDs.isEmpty, Set(selectedIDs).count == selectedIDs.count else { throw OperationError(code: .unsupportedContent) }
        let source = try await reader.current(move.operation)
        let destination = try await reader.current(reader.localRequest(move.destination.sessionID, move.destination.revisionID, move.operationID))
        guard selectedIDs.count < source.pageIDs.count, (0...destination.pageIDs.count).contains(move.at) else {
            throw OperationError(code: .unsupportedContent)
        }
        guard selectedIDs.allSatisfy(source.pageIDs.contains),
              Set(source.pageIDs).isDisjoint(with: destination.pageIDs),
              source.sourceState == .source, destination.sourceState == .source,
              source.sourceGrantID != nil, destination.sourceGrantID != nil,
              source.sourceIdentity != nil, destination.sourceIdentity != nil else { throw OperationError(code: .revisionConflict) }
        for selection in [move.sourceOutput, move.destinationOutput].compactMap({ $0 }) {
            guard selection.role == .outputWrite, selection.bookmark.isEmpty, selection.selectedURL != nil else {
                throw OperationError(code: .permissionDenied)
            }
        }
        try reader.reserveMetadata(count: 2)
        _ = try await reader.selectedSource(source, operationID: move.operationID)
        _ = try await reader.selectedSource(destination, operationID: move.operationID)
        var snapshots: [CommittedWorkerSnapshot] = []
        var stages: [ReaderRevisionIO.Stage] = []

        do {
            snapshots.append(try await reader.store.openCommittedSnapshot(sessionID: source.sessionID,
                expectedBase: move.source.source.revisionID, operationID: move.operationID))
            snapshots.append(try await reader.store.openCommittedSnapshot(sessionID: destination.sessionID,
                expectedBase: move.destination.revisionID, operationID: move.operationID))
            guard reader.metadata(source.sessionID, binding: snapshots[0].source.revision) != nil,
                  reader.metadata(destination.sessionID, binding: snapshots[1].source.revision) != nil else {
                throw OperationError(code: .recoveryRequired)
            }
            _ = await reporter.report(.phaseStarted(.worker))
            let insertionStage = try await reader.allocatePageStage()
            stages.append(insertionStage)
            let inserted = try await prepare(command: .insert(sources: [move.source], at: move.at),
                session: destination, inputs: [snapshots[1], snapshots[0]], stage: insertionStage, transactionID: move.operationID)
            #if DEBUG
            try await reader.observeMoveBoundary(.destinationStaged(insertionStage.url))
            #endif
            try Task.checkCancellation()
            _ = try await reader.selectedSource(source, operationID: move.operationID)
            _ = try await reader.selectedSource(destination, operationID: move.operationID)
            let deletionStage = try await reader.allocatePageStage()
            stages.append(deletionStage)
            let deleted = try await prepare(command: .delete(selection: move.source), session: source,
                inputs: [snapshots[0]], stage: deletionStage, transactionID: move.operationID)
            #if DEBUG
            try await reader.observeMoveBoundary(.bothStaged(insertionStage.url, deletionStage.url))
            #endif
            _ = await reporter.report(.phaseStarted(.validation))
            let transaction = try self.transaction(move, source: source, destination: destination, deleted: deleted, inserted: inserted)
            try Task.checkCancellation()
            _ = try await reader.selectedSource(source, operationID: move.operationID)
            _ = try await reader.selectedSource(destination, operationID: move.operationID)
            guard try await reader.current(move.operation) == source,
                  try await reader.current(reader.localRequest(destination.sessionID, move.destination.revisionID, move.operationID)) == destination else {
                throw OperationError(code: .revisionConflict)
            }
            // Rehash BOTH exact private stages after the last test/actor boundary.
            // SessionStore repeats the proof while copying into its owned namespace.
            for (stage, prepared) in [(insertionStage, inserted), (deletionStage, deleted)] {
                try await Task.detached {
                    try stage.file.validate(stage.handle)
                    let bytes = try FoundationStageHostIO.read(stage.handle, limit: prepared.mutation.revision.byteCount)
                    guard FoundationStageHostIO.hash(bytes) == prepared.mutation.revision.contentHash else {
                        throw OperationError(code: .verificationFailed)
                    }
                }.value
            }
            // Consume each close obligation exactly once before authority changes.
            let toClose = snapshots; snapshots = []
            var closed = true
            for snapshot in toClose { if !(await reader.close(snapshot.handle)) { closed = false } }
            for index in stages.indices {
                let stage = stages[index]; stages[index] = stage.withoutHandle()
                if !(await reader.close(stage.handle)) { closed = false }
            }
            guard closed else { reader.cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            try Task.checkCancellation()
            let selectedReader = reader
            let committed = try await reader.store.commitMove(transaction, mutations: [deleted.mutation, inserted.mutation]) {
                _ = try await selectedReader.selectedSource(source, operationID: move.operationID)
                _ = try await selectedReader.selectedSource(destination, operationID: move.operationID)
            }
            // From here on all errors belong to cleanup/publication. Never throw
            // away the authoritative private transaction or try to restore it.
            reader.descriptions[source.sessionID, default: [:]][deleted.mutation.revision.revisionID] = deleted.metadata
            reader.descriptions[destination.sessionID, default: [:]][inserted.mutation.revision.revisionID] = inserted.metadata
            var postCommitFailure = committed.cleanupFailure
            let toClean = stages; stages = []
            for stage in toClean {
                #if DEBUG
                await reader.editorStageWillClean(stage.url)
                #endif
                if !(await Task.detached(operation: { ReaderRevisionIO.cleanup(stage) }).value) {
                    postCommitFailure = OperationError(code: .recoveryRequired)
                }
            }
            if postCommitFailure != nil { reader.cleanupUncertain = true }
            var sessions = committed.sessions
            var ledger: [MultiDocumentMovePublication] = []
            for (index, selection) in [move.sourceOutput, move.destinationOutput].enumerated() {
                let session = sessions[index], revision = [deleted, inserted][index].mutation.revision
                let binding = RevisionBinding(revisionID: revision.revisionID, contentHash: revision.contentHash)
                guard let selection else {
                    ledger.append(.init(sessionID: session.sessionID, revision: binding, selectionID: nil, receipt: nil, failure: nil))
                    continue
                }
                if let failure = postCommitFailure ?? (reader.cleanupUncertain ? OperationError(code: .recoveryRequired) : nil) {
                    ledger.append(.init(sessionID: session.sessionID, revision: binding, selectionID: selection.id,
                        receipt: nil, failure: failure)); continue
                }
                // Independent Save As attempts; one collision never skips the
                // other destination and never rolls back the private revisions.
                let publicationID = UUID()
                do {
                    let saved = try await reader.publishMoveRevision(reader.localRequest(session.sessionID, revision.revisionID, publicationID),
                        selection: selection, reporter: reporter)
                    sessions[index] = saved.0
                    ledger.append(.init(sessionID: session.sessionID, revision: binding, selectionID: selection.id, receipt: saved.1, failure: nil))
                } catch {
                    let uncertain = reader.publicationRequiringInspection
                    let receipt = uncertain.flatMap { $0.sessionID == session.sessionID && $0.revision == binding &&
                        $0.receipt.transactionID == publicationID ? $0.receipt : nil }
                    ledger.append(.init(sessionID: session.sessionID, revision: binding, selectionID: selection.id,
                        receipt: receipt, failure: Self.failure(error)))
                }
            }
            return .init(transaction: transaction, sessions: sessions, publications: ledger, postCommitFailure: postCommitFailure)
        } catch {
            let owners = snapshots; snapshots = []
            var clean = true
            for snapshot in owners { if !(await reader.close(snapshot.handle)) { clean = false } }
            let ownedStages = stages; stages = []
            for stage in ownedStages {
                if !(await Task.detached(operation: { ReaderRevisionIO.cleanup(stage) }).value) { clean = false }
            }
            if !clean { reader.cleanupUncertain = true }
            if reader.cleanupUncertain { throw OperationError(code: .recoveryRequired) }
            throw Self.failure(error)
        }
    }

    func prepare(command: PageCommand, session: DocumentSession, inputs: [CommittedWorkerSnapshot],
                         stage: ReaderRevisionIO.Stage, transactionID: UUID) async throws -> Prepared {
        let primary = inputs[0]
        let operation = OperationRequest(operationID: UUID(), sessionID: session.sessionID,
            expectedRevisionID: primary.revision.revisionID, command: .pages(command: command), idempotencyKey: transactionID,
            additionalSources: inputs.dropFirst().map { .init(sessionID: $0.source.sessionID, revisionID: $0.revision.revisionID) })
        let sources = inputs.map { input in
            WorkerSourceDescriptor(operationID: operation.operationID, sessionID: input.source.sessionID,
                revision: input.source.revision, identity: input.source.identity, byteCount: input.source.byteCount)
        }
        let catalog = zip(inputs, sources).map { input, descriptor in
            PageMappingSource(binding: .init(sessionID: descriptor.sessionID, revisionID: descriptor.revision.revisionID),
                identity: descriptor.identity, pageIDs: input.revision.pageManifest.pageIDs, selectedPageIDs: nil)
        }
        var wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: sources,
            stage: .init(stageID: UUID(), resourceIdentifier: stage.identity, byteLimit: WorkerTransportCodec.maximumStageBytes)),
            manifest: primary.revision.pageManifest, phase: .pageTransform)
        wire.pageTransform = .init(sources: catalog)
        let reply = try await reader.client.execute(wire, credential: nil, sources: inputs.map(\.handle), stages: [stage.handle])
        try reply.validate(for: wire)
        if let error = reply.error { throw error }
        guard reader.client.foundationDrained, let receipt = reply.stage, let transformed = reply.pageTransform,
              transformed.outputs.count == 1, let output = transformed.outputs.first, let inspection = reply.inspection else {
            throw OperationError(code: .verificationFailed)
        }
        try PageTransformAdmission.validate(transformed, for: wire)
        try await Task.detached {
            try stage.file.validate(stage.handle)
            let bytes = try FoundationStageHostIO.read(stage.handle, limit: receipt.byteCount)
            guard bytes == output.bytes, FoundationStageHostIO.hash(bytes) == receipt.contentHash else {
                throw OperationError(code: .verificationFailed)
            }
            for input in inputs {
                let original = try FoundationStageHostIO.read(input.handle, limit: input.revision.byteCount)
                guard FoundationStageHostIO.hash(original) == input.revision.contentHash else { throw OperationError(code: .sourceChanged) }
            }
        }.value
        let map = output.mapping, id = map.destination.newRevisionID
        let manifest = PageManifest(pageIDs: map.orderedDestinationPageIDs)
        let metadata = try await inspectStage(stage, session: session.sessionID, revision: id, manifest: manifest,
            hash: receipt.contentHash, byteCount: receipt.byteCount)
        guard metadata.description.manifest == manifest else { throw OperationError(code: .verificationFailed) }
        // Each stage independently authorizes current native input policy. No
        // imported permission flag or typed-pages legacy authorizer substitutes.
        guard inspection.policy.source == sources[0] else { throw OperationError(code: .revisionConflict) }
        let revision = DocumentRevision(schemaVersion: 1, revisionID: id, parentRevisionID: primary.revision.revisionID,
            contentHash: receipt.contentHash, privateRelativePath: .init(rawValue: "snapshots/" + id.rawValue.uuidString.lowercased() + ".pdf"),
            byteCount: receipt.byteCount, pageManifest: manifest, createdAt: Date(), triggeringOperationID: transactionID, verificationState: .verified)
        let removed = session.pageIDs.filter { !manifest.pageIDs.contains($0) }
        let copied = map.rows.filter { $0.kind != .retained }.map(\.destinationPageID)
        let delta = EditDelta(schemaVersion: 1, baseRevisionID: primary.revision.revisionID, newRevisionID: id,
            affectedPageIDs: removed + copied, affectedResourceIDs: [], undoRevisionID: primary.revision.revisionID,
            preservationReport: .init(preserved: [.text, .images, .annotations, .forms, .links, .metadata, .permissions], lost: []), warnings: [])
        try map.validate(sessionID: session.sessionID, delta: delta)
        return .init(mutation: .init(expectedSession: session, revision: revision, delta: delta, snapshotFile: stage.path),
                     mapping: map, metadata: metadata)
    }

    private func inspectStage(_ stage: ReaderRevisionIO.Stage, session: SessionID, revision: RevisionID,
                              manifest: PageManifest, hash: String, byteCount: Int64) async throws -> ReaderDocumentService.Metadata {
        let handle = try await Task.detached {
            try stage.file.validate(stage.handle)
            let fd = Darwin.openat(stage.file.root.fileDescriptor, stage.file.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
            let result = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            do { try stage.file.validate(result); return result }
            catch { try result.close(); throw error }
        }.value
        var owner: FileHandle? = handle
        do {
            let operation = reader.localRequest(session, revision, UUID())
            let descriptor = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                revision: .init(revisionID: revision, contentHash: hash),
                identity: .init(resourceIdentifier: stage.identity, contentHash: hash), byteCount: byteCount)
            let wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: [descriptor],
                stage: .init(stageID: UUID(), resourceIdentifier: stage.identity, byteLimit: WorkerTransportCodec.maximumStageBytes)),
                manifest: manifest, phase: .readerInspect)
            let reply = try await reader.client.execute(wire, credential: nil, sources: [handle], stages: [])
            try reply.validate(for: wire)
            if let error = reply.error { throw error }
            guard reader.client.foundationDrained, let description = reply.readerDescription, let bookmarks = reply.readerBookmarks else {
                throw OperationError(code: .verificationFailed)
            }
            try await Task.detached {
                try stage.file.validate(handle)
                let bytes = try FoundationStageHostIO.read(handle, limit: byteCount)
                guard FoundationStageHostIO.hash(bytes) == hash else { throw OperationError(code: .verificationFailed) }
                try ReaderRevisionIO.outlines(bytes, manifest: manifest, expected: bookmarks)
            }.value
            owner = nil
            guard await reader.close(handle) else { reader.cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            return .init(binding: descriptor.revision, description: description, bookmarks: bookmarks)
        } catch {
            if let owner, !(await reader.close(owner)) { reader.cleanupUncertain = true }
            throw error
        }
    }

    private func transaction(_ move: MultiDocumentMoveRequest, source: DocumentSession, destination: DocumentSession,
                             deleted: Prepared, inserted: Prepared) throws -> MultiDocumentRevisionTransaction {
        let documents = try [deleted, inserted].map { value in
            guard let identity = value.mutation.expectedSession.sourceIdentity else { throw OperationError(code: .revisionConflict) }
            return MultiDocumentRevisionChange(sessionID: value.mutation.expectedSession.sessionID,
                sourceIdentity: identity, baseRevisionID: value.mutation.delta.baseRevisionID,
                newRevisionID: value.mutation.revision.revisionID, undoRevisionID: value.mutation.delta.undoRevisionID,
                delta: value.mutation.delta, beforePageIDs: value.mutation.expectedSession.pageIDs,
                afterPageIDs: value.mutation.revision.pageManifest.pageIDs)
        }
        let occurrences = inserted.mapping.rows.filter { $0.kind == .inserted }.enumerated().map { index, row in
            MovedPageOccurrence(source: move.source.source, sourcePageID: row.sourcePageID, selectionIndex: index,
                destinationSessionID: destination.sessionID, destinationPageID: row.destinationPageID)
        }
        let transaction = MultiDocumentRevisionTransaction(transactionID: move.operationID, outcome: .committed,
            committedSessionIDs: [source.sessionID, destination.sessionID], movedOccurrences: occurrences,
            documents: documents, failureCode: nil)
        guard occurrences.map(\.sourcePageID) == move.source.range.pageIDs,
              Array(inserted.mapping.orderedDestinationPageIDs[move.at..<(move.at + occurrences.count)]) == occurrences.map(\.destinationPageID) else {
            throw OperationError(code: .verificationFailed)
        }
        try transaction.validate()
        return transaction
    }

    private static func failure(_ error: any Error) -> OperationError {
        (error as? OperationError) ?? OperationError(code: error is CancellationError ? .cancelled : .verificationFailed)
    }
}
