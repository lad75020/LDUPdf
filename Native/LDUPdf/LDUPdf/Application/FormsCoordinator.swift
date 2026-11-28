import Foundation

nonisolated enum FormsAction: Sendable {
    case inventory
    case setValue(FormValueChange, pages: [PageID])
    case flatten(FlattenSelectionCommand)

    var operation: (DocumentCommand, FoundationStagePhase, PermissionAction?) {
        switch self {
        case .inventory: (.forms(command: .inventory), .formInventory, nil)
        case .setValue(let change, _): (.forms(command: .setValue(change)), .formSetValue, .fill)
        case .flatten(let command): (.flatten(command), .selectiveFlatten, .edit)
        }
    }
}

nonisolated struct FormsSnapshot: Sendable {
    let inventory: FormInventory
    let inspection: PermissionInspection
    let annotations: [FormsAnnotationChoice]
    let annotationChoicesComplete: Bool

    var revision: RevisionID { inspection.source.revision.revisionID }
}

nonisolated enum FormsResult: Sendable {
    case inventory(FormsSnapshot)
    case committed(DocumentSession)
}

extension ReaderDocumentService {
    func forms(session: SessionID, revision: RevisionID, action: FormsAction, operationID: UUID) async throws -> FormsResult {
        guard case .forms(let result) = try await perform(localRequest(session, revision, operationID), input: .forms(action)) else {
            throw OperationError(code: .verificationFailed)
        }
        return result
    }

    func executeForms(_ envelope: OperationRequest, action: FormsAction, reporter: SchedulerReporter) async throws -> FormsResult {
        let session = try await current(envelope)
        _ = try await selectedSource(session, operationID: envelope.operationID)
        let (command, phase, permission) = action.operation
        let operation = OperationRequest(operationID: envelope.operationID, sessionID: session.sessionID,
            expectedRevisionID: envelope.expectedRevisionID, command: command, idempotencyKey: envelope.idempotencyKey)
        try operation.validate()
        if let permission {
            try session.permissionSnapshot.authorize(permission)
            try reserveMetadata()
        }
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: envelope.expectedRevisionID, operationID: operation.operationID)
        var owner: FileHandle? = source.handle
        var stage: ReaderRevisionIO.Stage?
        do {
            guard let before = metadata(session.sessionID, binding: source.source.revision) else {
                throw OperationError(code: .recoveryRequired)
            }
            let manifest = source.revision.pageManifest
            if permission != nil { stage = try await allocatePageStage() }
            let wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: [source.source],
                stage: .init(stageID: UUID(), resourceIdentifier: stage?.identity ?? source.source.identity.resourceIdentifier,
                    byteLimit: WorkerTransportCodec.maximumStageBytes)), manifest: manifest, phase: phase)
            let reply = try await editorReply(wire, source: source, stage: stage, reporter: reporter)
            guard let inspection = reply.inspection else { throw OperationError(code: .verificationFailed) }
            if case .inventory = action {
                guard let inventory = reply.formInventory else { throw OperationError(code: .verificationFailed) }
                let catalog = inventory.flattenAnnotations
                _ = try await selectedSource(session, operationID: envelope.operationID)
                try Task.checkCancellation()
                guard try await current(envelope) == session else { throw OperationError(code: .revisionConflict) }
                owner = nil
                guard await close(source.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
                return .inventory(.init(inventory: inventory, inspection: inspection.policy,
                    annotations: catalog?.choices ?? [], annotationChoicesComplete: catalog?.isComplete ?? false))
            }
            guard let permission, let made = stage, let receipt = reply.stage,
                  receipt.contentHash != source.revision.contentHash else { throw OperationError(code: .verificationFailed) }
            try PermissionAuthorizer.authorize(permission, request: operation, source: source.source, inspection: inspection.policy)
            let affected: Set<PageID>
            switch action {
            case .inventory: throw OperationError(code: .verificationFailed)
            case .setValue(_, let pages): affected = Set(pages)
            case .flatten(let flatten): affected = Set(flatten.selection.map(\.pageID))
            }
            let pages = manifest.pageIDs.filter { affected.contains($0) }
            guard !pages.isEmpty, pages.count == affected.count else { throw OperationError(code: .revisionConflict) }
            let bytes = try await ReaderRevisionIO.rasterBytes(source, stage: made, receipt: receipt).bytes
            let newID = RevisionID(rawValue: UUID())
            let after = try await inspectRevisionCandidate(bytes, revision: newID, session: session,
                manifest: manifest, before: before, affectedPages: pages)
            _ = try await selectedSource(session, operationID: envelope.operationID)
            guard try await current(envelope) == session else { throw OperationError(code: .revisionConflict) }
            try await Task.detached { try made.file.validate(made.handle) }.value
            stage = made.withoutHandle()
            guard await close(made.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            owner = nil
            guard await close(source.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            try Task.checkCancellation()
            let revision = DocumentRevision(schemaVersion: 1, revisionID: newID, parentRevisionID: envelope.expectedRevisionID,
                contentHash: receipt.contentHash, privateRelativePath: .init(rawValue: "snapshots/" + newID.rawValue.uuidString.lowercased() + ".pdf"),
                byteCount: receipt.byteCount, pageManifest: manifest, createdAt: Date(), triggeringOperationID: operation.operationID,
                verificationState: .verified)
            let delta = EditDelta(schemaVersion: 1, baseRevisionID: envelope.expectedRevisionID, newRevisionID: newID,
                affectedPageIDs: pages, affectedResourceIDs: [], undoRevisionID: envelope.expectedRevisionID,
                preservationReport: .init(preserved: [.pageOrder, .permissions], lost: []), warnings: [])
            let committed = try await store.commit(sessionID: session.sessionID, expectedBase: envelope.expectedRevisionID,
                revision: revision, delta: delta, snapshotFile: made.path)
            descriptions[session.sessionID, default: [:]][newID] = after
            if let stage, !(await Task.detached { ReaderRevisionIO.cleanup(stage) }.value) { cleanupUncertain = true }
            return .committed(committed)
        } catch {
            let sourceOK = if let owner { await close(owner) } else { true }
            let stageOK = if let stage { await Task.detached { ReaderRevisionIO.cleanup(stage) }.value } else { true }
            if !sourceOK || !stageOK || cleanupUncertain {
                cleanupUncertain = true
                throw OperationError(code: .recoveryRequired)
            }
            throw error
        }
    }
}
