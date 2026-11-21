import Foundation
import PDFKit

extension ReaderDocumentService {
    /// Same scheduler, selected source, immutable store and Save As publisher
    /// as ordinary reader editing. No UI or file authority is introduced here.
    func review(session: SessionID, revision: RevisionID, command: ReviewCommand,
                resources: [SelectedAttachmentResource] = [], operationID: UUID) async throws -> ReviewCommitResult {
        let selected = try ReviewStageAdmission.selection(command)
        guard case .editor(.committed(let committed, let delta)) = try await perform(localRequest(session, revision, operationID), input: .review(command,resources)) else {
            throw OperationError(code: .verificationFailed)
        }
        let signature: VisualSignatureValue?
        if case .placeVisualSignature(_, _, _, let mark) = command { signature = try VisualSignatureValue(mark: mark) } else { signature = nil }
        return ReviewCommitResult(session: committed, delta: delta, annotationID: selected.id, visualSignature: signature)
    }

    func executeReview(_ envelope: OperationRequest, command: ReviewCommand, resources: [SelectedAttachmentResource],
                       reporter: SchedulerReporter) async throws -> EditorServiceResult {
        #if DEBUG
        recordReviewBoundaryForQualification(.reviewEntered)
        #endif
        let session = try await current(envelope), selected = try ReviewStageAdmission.selection(command)
        try session.permissionSnapshot.authorize(.annotate)
        _ = try await selectedSource(session, operationID: envelope.operationID)
        try reserveMetadata()
        let operation = OperationRequest(operationID: envelope.operationID, sessionID: session.sessionID,
            expectedRevisionID: envelope.expectedRevisionID, command: .review(command: command), idempotencyKey: envelope.idempotencyKey)
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID, expectedBase: envelope.expectedRevisionID, operationID: operation.operationID)
        var sourceOwner: FileHandle? = source.handle
        var stage: ReaderRevisionIO.Stage?
        do {
            guard let before = metadata(session.sessionID, binding: source.source.revision) else { throw OperationError(code: .recoveryRequired) }
            let root = workspaceURL
            let made: ReaderRevisionIO.Stage
            do { made = try await Task.detached { try ReaderRevisionIO.create(root: root) }.value }
            catch { if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }; throw error }
            stage = made
            var wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: [source.source],
                stage: .init(stageID: UUID(), resourceIdentifier: made.identity, byteLimit: WorkerTransportCodec.maximumStageBytes)),
                manifest: source.revision.pageManifest, phase: .contentEdit)
            if !resources.isEmpty { wire.linkAttachmentResources = resources }
            try wire.validate()
            _ = await reporter.report(.phaseStarted(.worker))
            #if DEBUG
            recordReviewBoundaryForQualification(.reviewWorkerEntered)
            #endif
            let reply = try await client.execute(wire, credential: nil, sources: [source.handle], stages: [made.handle])
            #if DEBUG
            recordReviewBoundaryForQualification(.reviewWorkerReturned)
            #endif
            try reply.validate(for: wire)
            if let error = reply.error { throw error }
            guard client.foundationDrained, let inspection = reply.inspection, let receipt = reply.stage,
                  receipt.contentHash != source.revision.contentHash else { throw OperationError(code: .verificationFailed) }
            try PermissionAuthorizer.authorize(.annotate, request: operation, source: source.source, inspection: inspection.policy)
            _ = await reporter.report(.phaseStarted(.validation))
            let bytes = try await ReaderRevisionIO.rasterBytes(source, stage: made, receipt: receipt).bytes
            try Task.checkCancellation()
            guard try await current(envelope) == session else { throw OperationError(code: .revisionConflict) }
            _ = try await selectedSource(session, operationID: envelope.operationID)
            let newID = RevisionID(rawValue: UUID())
            let addedID:UUID?
            if case .eraseInk=command {addedID=nil} else {addedID=selected.id}
            let after = try await inspectReviewCandidate(bytes, revision: newID, session: session, before: before,
                manifest: source.revision.pageManifest, page: selected.page, annotationID: addedID)
            try Task.checkCancellation()
            _ = try await selectedSource(session, operationID: envelope.operationID)
            guard try await current(envelope) == session else { throw OperationError(code: .revisionConflict) }
            try await Task.detached { try made.file.validate(made.handle) }.value
            stage = made.withoutHandle()
            guard await close(made.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            sourceOwner = nil
            guard await close(source.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            try Task.checkCancellation()
            let revision = DocumentRevision(schemaVersion: 1, revisionID: newID, parentRevisionID: envelope.expectedRevisionID,
                contentHash: receipt.contentHash, privateRelativePath: .init(rawValue: "snapshots/" + newID.rawValue.uuidString.lowercased() + ".pdf"),
                byteCount: receipt.byteCount, pageManifest: source.revision.pageManifest, createdAt: Date(),
                triggeringOperationID: operation.operationID, verificationState: .verified)
            let delta = EditDelta(schemaVersion: 1, baseRevisionID: envelope.expectedRevisionID, newRevisionID: newID,
                affectedPageIDs: [selected.page], affectedResourceIDs: [], undoRevisionID: envelope.expectedRevisionID,
                preservationReport: .init(preserved: [.pageOrder,.text,.images,.annotations,.forms,.links,.metadata,.permissions], lost: []), warnings: [])
            let committed = try await store.commit(sessionID: session.sessionID, expectedBase: envelope.expectedRevisionID,
                revision: revision, delta: delta, snapshotFile: made.path)
            descriptions[session.sessionID, default: [:]][newID] = after
            try await Task.detached { try made.file.validate() }.value
            stage = nil
            guard await Task.detached(operation: { ReaderRevisionIO.cleanup(made.withoutHandle()) }).value else {
                cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
            }
            // No post-commit cancellation fence can hide the actual receipt.
            return .committed(committed,delta)
        } catch {
            let sourceOK = if let sourceOwner { await close(sourceOwner) } else { true }
            let stageOK = if let stage { await Task.detached { ReaderRevisionIO.cleanup(stage) }.value } else { true }
            if !sourceOK || !stageOK { cleanupUncertain = true }
            if cleanupUncertain { throw OperationError(code: .recoveryRequired) }; throw error
        }
    }

    private func inspectReviewCandidate(_ bytes: Data, revision: RevisionID, session: DocumentSession, before: Metadata,
                                        manifest: PageManifest, page: PageID, annotationID: UUID?) async throws -> Metadata {
        let root = workspaceURL, request = localRequest(session.sessionID, revision, UUID())
        let ingress: ReaderImportIO.Ingress
        do { ingress = try await Task.detached { try ReaderImportIO.prepare(bytes, root: root, request: request) }.value }
        catch { if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }; throw error }
        var cleaned = false
        do {
            let wire = FoundationStageRequest(transport: ingress.transport, manifest: manifest, phase: .readerInspect, readerBookmarks: before.bookmarks)
            let reply = try await client.execute(wire, credential: nil, sources: [ingress.handle], stages: [])
            try reply.validate(for: wire); if let error = reply.error { throw error }
            guard client.foundationDrained, let description = reply.readerDescription, let bookmarks = reply.readerBookmarks,
                  let inspection = reply.inspection, description.manifest == manifest, description.geometry == before.description.geometry,
                  bookmarks == before.bookmarks, inspection.permissions == session.permissionSnapshot else { throw OperationError(code: .verificationFailed) }
            try await Task.detached {
                try ReaderImportIO.verify(ingress, expected: bytes, description: description, bookmarks: bookmarks, credential: nil)
                if let annotationID {
                    guard let index = manifest.pageIDs.firstIndex(of: page), let document = PDFDocument(data: bytes),
                          let selected = document.page(at: index), selected.annotations.filter({ ($0.value(forAnnotationKey: .name) as? String) == annotationID.uuidString }).count == 1 else {
                        throw OperationError(code: .verificationFailed)
                    }
                }
            }.value
            try await reviewDisplay(ingress, page: page, description: description)
            cleaned = true
            guard await Task.detached(operation: { ReaderImportIO.cleanup(ingress) }).value else {
                cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
            }
            return Metadata(binding: ingress.transport.sources[0].revision, description: description, bookmarks: bookmarks)
        } catch {
            if !cleaned, !(await Task.detached { ReaderImportIO.cleanup(ingress) }.value) { cleanupUncertain = true }
            if cleanupUncertain { throw OperationError(code: .recoveryRequired) }; throw error
        }
    }
    private func reviewDisplay(_ ingress: ReaderImportIO.Ingress, page: PageID, description: ReaderDocumentDescription) async throws {
        let root = workspaceURL
        let stage: ReaderRevisionIO.Stage
        do { stage = try await Task.detached { try ReaderRevisionIO.create(root: root) }.value }
        catch { if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }; throw error }
        let result: Result<Void, any Error>
        do {
            let source = ingress.transport.sources[0], viewport = ReaderRenderRequest(pageID: page, pixelWidth: 64, pixelHeight: 64)
            var wire = FoundationStageRequest(transport: .init(schemaVersion: 1,
                operation: localRequest(source.sessionID, source.revision.revisionID, source.operationID), sources: [source],
                stage: .init(stageID: UUID(), resourceIdentifier: stage.identity, byteLimit: Int64(viewport.byteCount))), manifest: description.manifest, phase: .readerRender)
            wire.readerRender = viewport
            let reply = try await client.execute(wire, credential: nil, sources: [ingress.handle], stages: [stage.handle])
            try reply.validate(for: wire); if let error = reply.error { throw error }
            guard client.foundationDrained, let receipt = reply.stage, let render = reply.readerRender,
                  let index = description.manifest.pageIDs.firstIndex(of: page), render.geometry == description.geometry[index] else { throw OperationError(code: .verificationFailed) }
            try await Task.detached {
                try stage.file.validate(stage.handle); try ingress.file.validate(ingress.handle)
                let pixels = try FoundationStageHostIO.read(stage.handle, limit: receipt.byteCount)
                let original = try FoundationStageHostIO.read(ingress.handle, limit: source.byteCount)
                guard pixels.count == viewport.byteCount, FoundationStageHostIO.hash(pixels) == receipt.contentHash,
                      FoundationStageHostIO.hash(original) == source.revision.contentHash else { throw OperationError(code: .verificationFailed) }
            }.value
            result = .success(())
        } catch { result = .failure(error) }
        guard await Task.detached(operation: { ReaderRevisionIO.cleanup(stage) }).value else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
        try result.get()
    }
}
