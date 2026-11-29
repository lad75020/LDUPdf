import Foundation

@MainActor struct CompressionCoordinator {
    nonisolated struct Prepared: Sendable {
        let preview: CompressionPreview
        let pdfBytes: Data

        fileprivate init(preview: CompressionPreview, pdfBytes: Data) {
            self.preview = preview
            self.pdfBytes = pdfBytes
        }
    }

    let reader: ReaderDocumentService

    func preview(_ session: SessionID, revision: RevisionID, settings: CompressionSettings) async throws -> Prepared {
        let reservation = reader.localRequest(session, revision, UUID())
        guard case .compressionPreview(let prepared) =
            try await reader.performT101(reservation, input: .compressionPreview(settings)) else {
            throw OperationError(code: .verificationFailed)
        }
        try Task.checkCancellation()
        return prepared
    }
}

extension ReaderDocumentService {
    func prepareCompression(_ reservation: OperationRequest, settings: CompressionSettings,
                            reporter: SchedulerReporter) async throws -> CompressionCoordinator.Prepared {
        try Task.checkCancellation()
        let session = try await current(reservation)
        guard !session.permissionSnapshot.encrypted, !session.permissionSnapshot.locked else {
            throw OperationError(code: .unsupportedContent)
        }
        try session.permissionSnapshot.authorize(.copy)
        try session.permissionSnapshot.authorize(.edit)
        guard let revision = session.revisions.first(where: { $0.revisionID == reservation.expectedRevisionID }),
              revision.verificationState == .verified else {
            throw OperationError(code: .verificationFailed)
        }
        let manifest = revision.pageManifest
        guard revision.byteCount <= Int64(CompressionPreview.maximumPDFBytes),
              manifest.pageIDs.count <= CompressionPreview.maximumPages else {
            throw OperationError(code: .resourceLimit)
        }
        let request = OperationRequest(operationID: reservation.operationID, sessionID: reservation.sessionID,
            expectedRevisionID: reservation.expectedRevisionID,
            command: .compress(.init(revisionID: reservation.expectedRevisionID, settings: settings)),
            idempotencyKey: reservation.idempotencyKey)
        let source = try await store.openCommittedSnapshot(sessionID: request.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        var stage: ReaderRevisionIO.Stage?
        let outcome: Result<CompressionCoordinator.Prepared, any Error>
        do {
            guard source.revision == revision else { throw OperationError(code: .revisionConflict) }
            try Task.checkCancellation()
            let made = try await createT101Stage()
            stage = made
            let descriptor = WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: made.identity,
                byteLimit: Int64(CompressionPreview.maximumPDFBytes))
            let wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: request,
                sources: [source.source], stage: descriptor), manifest: manifest, phase: .compression)
            _ = await reporter.report(.phaseStarted(.worker))
            let reply = try await client.execute(wire, credential: nil, sources: [source.handle],
                stages: [made.handle], compressionCleanup: {
                    await Self.retireProtectionApplyResources(source: source.handle, stage: made)
                })
            guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
            try Task.checkCancellation()
            if let error = reply.error { throw error }
            guard let preview = reply.compressionPreview, let receipt = reply.stage else {
                throw OperationError(code: .verificationFailed)
            }
            _ = await reporter.report(.phaseStarted(.validation))
            // The reply binds the preview to the receipt. Read the actual file
            // independently through the retained host descriptors.
            let actual = try await ReaderRevisionIO.rasterBytes(source, stage: made, receipt: receipt)
            outcome = .success(.init(preview: preview, pdfBytes: actual.bytes))
        } catch is DocumentWorkerClient.UnconfirmedProtectionApplyDrain {
            // The client owns both handles and the stage until receiver recovery.
            throw OperationError(code: .recoveryRequired)
        } catch {
            outcome = .failure(error)
        }
        guard await Self.retireProtectionApplyResources(source: source.handle, stage: stage) else {
            cleanupUncertain = true
            throw OperationError(code: .recoveryRequired)
        }
        let prepared = try outcome.get()
        _ = try await current(reservation)
        try Task.checkCancellation()
        return prepared
    }
}
