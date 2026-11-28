import Foundation

/// A completed private revision or an actual external receipt survives late
/// cancellation/cleanup failure. This value is call-local, never a replay log.
nonisolated struct PagesHostResult: Sendable {
    let session: DocumentSession?
    let mapping: PageMapping
    let publication: OutputPublicationReceipt?
    let failure: OperationError?
}

extension ReaderDocumentService {
    func pages(_ request: OperationRequest, output: FileAccessSelection? = nil) async throws -> PagesHostResult {
        guard case .pages(let command) = request.command,
              request.outputIntent == nil, request.consentReceipt == nil else { throw OperationError(code: .unsupportedContent) }
        if case .move = command { throw OperationError(code: .unsupportedContent) }
        return try await withTaskCancellationHandler {
            guard case .pages(let value) = try await perform(request, input: .pages(output)) else {
                throw OperationError(code: .verificationFailed)
            }
            return value
        } onCancel: { Task { @MainActor in await self.cancel(request.operationID) } }
    }

    func compare(_ request: OperationRequest) async throws -> CompareResult {
        guard case .compare = request.command,
              request.outputIntent == nil, request.consentReceipt == nil else { throw OperationError(code: .unsupportedContent) }
        return try await withTaskCancellationHandler {
            guard case .comparison(let value) = try await perform(request, input: .comparison) else {
                throw OperationError(code: .verificationFailed)
            }
            return value
        } onCancel: { Task { @MainActor in await self.cancel(request.operationID) } }
    }

    /// Everything here runs under the ReaderDocumentService scheduler. Reuse
    /// T050's actual T048 stage/independent inspection; no host PDF authoring.
    func executePages(_ request: OperationRequest, selection: FileAccessSelection?,
                      reporter: SchedulerReporter) async throws -> PagesHostResult {
        guard case .pages(let command) = request.command,
              request.outputIntent == nil, request.consentReceipt == nil else { throw OperationError(code: .unsupportedContent) }
        let exporting: Bool
        switch command {
        case .extract: exporting = true
        case .split(let groups):
            // Each user-selected output is independently prepared and published.
            // No unselected destination, multi-file atomicity or retained stage.
            guard groups.count == 1 else { throw OperationError(code: .unsupportedContent) }
            exporting = true
        case .move: throw OperationError(code: .unsupportedContent)
        default: exporting = false
        }
        guard exporting == (selection != nil) else { throw OperationError(code: .permissionDenied) }
        if let selection {
            guard selection.role == .outputWrite, selection.bookmark.isEmpty,
                  selection.selectedURL?.isFileURL == true else { throw OperationError(code: .permissionDenied) }
        }
        let bindings = [OperationSourceBinding(sessionID: request.sessionID, revisionID: request.expectedRevisionID)]
            + (request.additionalSources ?? [])
        try command.validate(primary: bindings[0], bindings: Set(bindings))
        guard Set(bindings.map(\.sessionID)).count == bindings.count else { throw OperationError(code: .revisionConflict) }
        var sessions: [DocumentSession] = []
        var snapshots: [CommittedWorkerSnapshot] = []
        var stage: ReaderRevisionIO.Stage?
        var completed: PagesHostResult?
        var failure: (any Error)?
        do {
            for binding in bindings {
                let session = try await current(localRequest(binding.sessionID, binding.revisionID, request.operationID))
                _ = try await selectedSource(session, operationID: request.operationID)
                sessions.append(session)
                let snapshot = try await store.openCommittedSnapshot(sessionID: binding.sessionID,
                    expectedBase: binding.revisionID, operationID: request.operationID)
                snapshots.append(snapshot)
                guard metadata(session.sessionID, binding: snapshot.source.revision) != nil else {
                    throw OperationError(code: .recoveryRequired)
                }
            }
            guard let primary = sessions.first else { throw OperationError(code: .revisionConflict) }
            if !exporting { try reserveMetadata() }
            let made = try await allocatePageStage()
            stage = made
            _ = await reporter.report(.phaseStarted(.worker))
            let prepared = try await MultiDocumentMoveCoordinator(reader: self).prepare(command: command, session: primary,
                inputs: snapshots, stage: made, transactionID: request.operationID)
            _ = await reporter.report(.phaseStarted(.validation))
            try Task.checkCancellation()
            try await pagesFence(sessions, operationID: request.operationID)
            // Rehash the inspected stage after the final cross-actor checks.
            let mutation = prepared.mutation
            try await Task.detached {
                try made.file.validate(made.handle)
                let bytes = try FoundationStageHostIO.read(made.handle, limit: mutation.revision.byteCount)
                guard FoundationStageHostIO.hash(bytes) == mutation.revision.contentHash else {
                    throw OperationError(code: .verificationFailed)
                }
            }.value
            if let selection, let url = selection.selectedURL {
                let selected = try await selectedSource(primary, operationID: request.operationID)
                try await pagesFence(sessions, operationID: request.operationID)
                try Task.checkCancellation()
                _ = await reporter.report(.phaseStarted(.publication))
                try await pagesFence(sessions, operationID: request.operationID)
                let receipt = try await exporter.publish(.init(transactionID: request.operationID,
                    source: selected.0, expectedSource: selected.1, destination: selection,
                    artifact: .init(url: made.url, sha256: mutation.revision.contentHash,
                        byteCount: mutation.revision.byteCount, verificationID: request.operationID), intent: .newCopy))
                completed = .init(session: nil, mapping: prepared.mapping, publication: receipt, failure: nil)
                // Never cancel away an already published copy's readback.
                let metadata = prepared.metadata
                try await Task.detached {
                    let bytes = try FoundationStageHostIO.read(made.handle, limit: mutation.revision.byteCount)
                    try ReaderRevisionIO.published(url, expected: bytes, receipt: receipt,
                        manifest: metadata.description.manifest, bookmarks: metadata.bookmarks)
                }.value
            } else {
                let owned = snapshots; snapshots = []
                var clean = true
                for source in owned { if !(await close(source.handle)) { clean = false } }
                stage = made.withoutHandle()
                if !(await close(made.handle)) { clean = false }
                guard clean else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
                try Task.checkCancellation()
                try await pagesFence(sessions, operationID: request.operationID)
                let committed = try await store.commit(sessionID: primary.sessionID, expectedBase: request.expectedRevisionID,
                    revision: mutation.revision, delta: mutation.delta, snapshotFile: made.path)
                descriptions[primary.sessionID, default: [:]][mutation.revision.revisionID] = prepared.metadata
                completed = .init(session: committed, mapping: prepared.mapping, publication: nil, failure: nil)
            }
        } catch { failure = error }
        let owned = snapshots; snapshots = []
        for source in owned { if !(await close(source.handle)) { cleanupUncertain = true } }
        if let stage, !(await Task.detached(operation: { ReaderRevisionIO.cleanup(stage) }).value) { cleanupUncertain = true }
        if let completed {
            let problem: OperationError?
            if cleanupUncertain || (completed.publication != nil && failure != nil) { problem = OperationError(code: .recoveryRequired) }
            else { problem = failure.map(Self.pagesFailure) }
            if let receipt = completed.publication, problem != nil {
                recordEditorPublicationForInspection(session: request.sessionID,
                    revision: RevisionBinding(revisionID: request.expectedRevisionID,
                        contentHash: completed.mapping.sources[0].identity.contentHash), receipt: receipt)
            }
            return .init(session: completed.session, mapping: completed.mapping,
                publication: completed.publication, failure: problem)
        }
        if cleanupUncertain { throw OperationError(code: .recoveryRequired) }
        throw Self.pagesFailure(failure ?? OperationError(code: .verificationFailed))
    }

    private func pagesFence(_ sessions: [DocumentSession], operationID: UUID) async throws {
        for session in sessions {
            guard let revision = session.currentRevisionID else { throw OperationError(code: .revisionConflict) }
            _ = try await selectedSource(session, operationID: operationID)
            guard try await current(localRequest(session.sessionID, revision, operationID)) == session else {
                throw OperationError(code: .revisionConflict)
            }
        }
        try Task.checkCancellation()
    }

    /// T049 comparison is a descriptor-only read. No stage is allocated, no
    /// delta is generated and no store/import/save method is called.
    func executeComparison(_ request: OperationRequest, reporter: SchedulerReporter) async throws -> CompareResult {
        guard case .compare(let left, let right, .pageTextRenderHeuristic) = request.command,
              request.outputIntent == nil, request.consentReceipt == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        let bindings = left == right ? [left] : [left, right]
        var sessions: [DocumentSession] = [], snapshots: [CommittedWorkerSnapshot] = [], expected: [CompareSource] = []
        do {
            for binding in bindings {
                let session = try await current(localRequest(binding.sessionID, binding.revisionID, request.operationID))
                try session.permissionSnapshot.authorize(.copy)
                _ = try await selectedSource(session, operationID: request.operationID)
                sessions.append(session)
                let source = try await store.openCommittedSnapshot(sessionID: binding.sessionID,
                    expectedBase: binding.revisionID, operationID: request.operationID)
                snapshots.append(source)
                guard let known = metadata(binding.sessionID, binding: source.source.revision),
                      known.description.manifest == source.revision.pageManifest,
                      known.description.geometry.count == source.revision.pageManifest.pageIDs.count else {
                    throw OperationError(code: .recoveryRequired)
                }
                expected.append(.init(binding: binding, identity: source.source.identity,
                    pages: zip(known.description.manifest.pageIDs, known.description.geometry).map {
                        ComparePage(pageID: $0.0, geometry: $0.1)
                    }))
            }
            guard let primary = snapshots.first, let expectedLeft = expected.first, let expectedRight = expected.last else {
                throw OperationError(code: .revisionConflict)
            }
            var wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: request,
                sources: snapshots.map(\.source), stage: .init(stageID: UUID(),
                    resourceIdentifier: primary.source.identity.resourceIdentifier, byteLimit: WorkerTransportCodec.maximumStageBytes)),
                manifest: primary.revision.pageManifest, phase: .compare)
            wire.comparisonManifests = snapshots.map { $0.revision.pageManifest }
            try wire.validate()
            _ = await reporter.report(.phaseStarted(.worker))
            let reply = try await client.execute(wire, credential: nil, sources: snapshots.map(\.handle), stages: [])
            try reply.validate(for: wire)
            if let error = reply.error { throw error }
            guard client.foundationDrained, reply.stage == nil, let result = reply.comparison else {
                throw OperationError(code: .verificationFailed)
            }
            try result.validate(left: expectedLeft, right: expectedRight)
            _ = await reporter.report(.phaseStarted(.validation))
            let readOnlyInputs = snapshots
            try await Task.detached {
                for source in readOnlyInputs {
                    let bytes = try FoundationStageHostIO.read(source.handle, limit: source.revision.byteCount)
                    guard FoundationStageHostIO.hash(bytes) == source.revision.contentHash else {
                        throw OperationError(code: .sourceChanged)
                    }
                }
            }.value
            try await pagesFence(sessions, operationID: request.operationID)
            let owned = snapshots; snapshots = []
            var clean = true
            for source in owned { if !(await close(source.handle)) { clean = false } }
            guard clean else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            try await pagesFence(sessions, operationID: request.operationID)
            return result
        } catch {
            for source in snapshots { if !(await close(source.handle)) { cleanupUncertain = true } }
            if cleanupUncertain { throw OperationError(code: .recoveryRequired) }
            throw Self.pagesFailure(error)
        }
    }

    private static func pagesFailure(_ error: any Error) -> OperationError {
        (error as? OperationError) ?? OperationError(code: error is CancellationError ? .cancelled : .verificationFailed)
    }
}
