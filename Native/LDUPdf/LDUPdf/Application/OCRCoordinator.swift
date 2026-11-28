import Foundation

@MainActor struct OCRCoordinator {
    nonisolated struct Capabilities: Sendable { let revisions: [T101OCRLanguages] }

    nonisolated enum Outcome: Sendable {
        case committed(DocumentSession, cleanupWarning: OperationErrorCode?), needsReview([String]), unchanged
    }

    typealias Review = @MainActor @Sendable ([String]) async -> Bool
    typealias Report = @MainActor @Sendable (T101OCRProgress) -> Void

    nonisolated enum Progress: Sendable {
        case signature(SignatureInvalidationWarning, OCRConfig)
        case editableLoss([String], String)
        case finished(Outcome)
    }

    nonisolated struct Input: Sendable {
        let operation: OperationRequest
        let pages: [Int]
        let mode: OCRMode
        let language: String
        let visionRevision: Int
        var report: Report? = nil
        var signature: T101OCRSignatureApproval? = nil
        var confirmation: String? = nil
    }

    let reader: ReaderDocumentService

    func capabilities(_ session: SessionID, revision: RevisionID) async throws -> Capabilities {
        guard case .t101Capabilities(let value) = try await reader.performT101(
            reader.localRequest(session, revision, UUID()), input: .t101Capabilities) else {
            throw OperationError(code: .verificationFailed)
        }
        return value
    }

    func apply(_ session: SessionID, revision: RevisionID, pages: [Int], mode: OCRMode, language: String,
               visionRevision: Int, progress: Report? = nil, review: @escaping Review) async throws -> Outcome {
        do {
            return try await applyWithReview(session, revision: revision, pages: pages, mode: mode,
                                             language: language, visionRevision: visionRevision, progress: progress, review: review)
        } catch is CancellationError {
            throw OperationError(code: .cancelled)
        }
    }

    private func applyWithReview(_ session: SessionID, revision: RevisionID, pages: [Int], mode: OCRMode,
                                 language: String, visionRevision: Int, progress: Report?, review: @escaping Review) async throws -> Outcome {
        let operation = reader.localRequest(session, revision, UUID())
        var input = Input(operation: operation, pages: pages, mode: mode, language: language, visionRevision: visionRevision, report: progress)
        while true {
            try Task.checkCancellation()
            guard case .t101OCR(let progress) = try await reader.performT101(
                reader.localRequest(session, revision, UUID()), input: .t101OCR(input)) else {
                throw OperationError(code: .verificationFailed)
            }
            switch progress {
            case .signature(let warning, let config):
                guard input.signature == nil, input.confirmation == nil else { throw OperationError(code: .verificationFailed) }
                try Task.checkCancellation()
                guard await review([SignatureInvalidationWarning.message]) else { throw OperationError(code: .cancelled) }
                input.signature = .init(config: config, consent: .init(.init(acknowledging: warning)))
            case .editableLoss(let lines, let token):
                guard input.confirmation == nil else { throw OperationError(code: .verificationFailed) }
                try Task.checkCancellation()
                guard await review(lines) else { throw OperationError(code: .cancelled) }
                input.confirmation = token
            case .finished(let outcome): return outcome
            }
        }
    }
}

extension ReaderDocumentService {
    func executeT101Capabilities(_ request: OperationRequest, reporter: SchedulerReporter) async throws -> OCRCoordinator.Capabilities {
        try await withT101Source(request, permissions: []) { _, source in
            let (result, artifacts) = try await t101Pass(request, source: source, phase: .ocrCapabilities,
                detail: .init(), reporter: reporter)
            guard result.kind == .capabilities, let revisions = result.revisions, artifacts.isEmpty else {
                throw OperationError(code: .verificationFailed)
            }
            return .init(revisions: revisions)
        }
    }

    func executeT101OCR(_ envelope: OperationRequest, input: OCRCoordinator.Input,
                        reporter: SchedulerReporter) async throws -> OCRCoordinator.Progress {
        let request = input.operation
        guard request.sessionID == envelope.sessionID, request.expectedRevisionID == envelope.expectedRevisionID else {
            throw OperationError(code: .revisionConflict)
        }
        let progress: OCRCoordinator.Progress = try await withT101Source(request, permissions: [.copy, .edit]) { session, source in
            guard Set(input.pages).count == input.pages.count else { throw OperationError(code: .unsupportedContent) }
            let selection = try t101Selection(source, ordinals: input.pages, limit: 32)
            let config = OCRConfig(selection: selection, sourceScan: .init(resourceID: request.operationID, format: .pdf,
                contentHash: source.revision.contentHash, byteCount: source.source.byteCount), mode: input.mode,
                languages: [input.language], recognitionRevision: input.visionRevision, recognitionLevel: .accurate, rasterDPI: 144)
            _ = try await selectedSource(session, operationID: request.operationID)
            guard let before = metadata(session.sessionID, binding: source.source.revision) else {
                throw OperationError(code: .recoveryRequired)
            }
            let read = localRequest(request.sessionID, request.expectedRevisionID, request.operationID)
            var wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: read, sources: [source.source],
                stage: .init(stageID: UUID(), resourceIdentifier: source.source.identity.resourceIdentifier,
                             byteLimit: WorkerTransportCodec.maximumStageBytes)), manifest: source.revision.pageManifest,
                phase: .readerInspect, readerBookmarks: before.bookmarks)
            wire.t101OCRReaderPass = true
            input.report?(.init(phase: .inspecting))
            let reply: FoundationStageReply
            do { reply = try await editorReply(wire, source: source, stage: nil, reporter: reporter) }
            catch {
                if !client.foundationDrained { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
                throw error
            }
            guard let inspection = reply.inspection, inspection.permissions == session.permissionSnapshot,
                  reply.readerDescription == before.description, reply.readerBookmarks == before.bookmarks else {
                throw OperationError(code: .verificationFailed)
            }
            try PermissionAuthorizer.authorize(.copy, request: request, source: source.source, inspection: inspection.policy)
            if let warning = try PermissionAuthorizer.warning(for: .edit, request: request, source: source.source,
                                                              inspection: inspection.policy), input.signature == nil {
                guard input.confirmation == nil else { throw OperationError(code: .verificationFailed) }
                input.report?(.init(phase: .inventory))
                let (capabilities, artifacts) = try await t101Pass(request, source: source, phase: .ocrCapabilities,
                    detail: .init(), reporter: reporter)
                guard capabilities.kind == .capabilities, let revisions = capabilities.revisions, artifacts.isEmpty else {
                    throw OperationError(code: .verificationFailed)
                }
                guard let entry = revisions.first(where: { $0.revision == input.visionRevision }) else {
                    throw OperationError(code: .providerUnavailable)
                }
                guard entry.runtime.contains(input.language) else { throw OperationError(code: .languageUnsupported) }
                let certified = input.mode == .editable ? entry.editable : entry.searchable
                guard certified.contains(input.language) else { throw OperationError(code: .providerUnqualified) }
                return .signature(warning, config)
            }
            if let approval = input.signature, approval.config != config { throw OperationError(code: .fidelityRequiresReview) }
            try PermissionAuthorizer.authorize(.edit, request: request, source: source.source, inspection: inspection.policy,
                                               consent: input.signature?.consent.ephemeral)
            input.report?(.init(phase: .inventory))
            let (result, artifacts) = try await t101Pass(request, source: source, phase: .ocrApply,
                detail: .init(ocr: config, confirmation: input.confirmation, ocrSignatureApproval: input.signature),
                reporter: reporter, ocrProgress: input.report)
            if result.kind == .editableLoss {
                guard input.mode == .editable, input.confirmation == nil, let lines = result.reviewLines,
                      let token = result.confirmation, artifacts.isEmpty else {
                    throw OperationError(code: .verificationFailed)
                }
                return .editableLoss(lines, token)
            }
            try Task.checkCancellation()
            switch result.kind {
            case .needsReview:
                guard let lines = result.reviewLines else { throw OperationError(code: .verificationFailed) }
                return .finished(.needsReview(lines))
            case .unchanged: return .finished(.unchanged)
            case .pdf:
                guard let bytes = artifacts.first, artifacts.count == 1, let hash = result.artifacts?.first?.sha256,
                      hash != source.revision.contentHash else { throw OperationError(code: .verificationFailed) }
                return .finished(try await commitT101OCR(request, session: session, bytes: bytes, hash: hash,
                    pages: selection.range.pageIDs, editableLoss: input.confirmation != nil, signed: input.signature != nil,
                    before: before, reporter: reporter, progress: input.report))
            default: throw OperationError(code: .verificationFailed)
            }
        }
        if case .finished(.committed(let session, let warning)) = progress {
            return .finished(.committed(session, cleanupWarning: cleanupUncertain ? .recoveryRequired : warning))
        }
        guard client.foundationDrained, !cleanupUncertain else { throw OperationError(code: .recoveryRequired) }
        return progress
    }

    private func commitT101OCR(_ request: OperationRequest, session: DocumentSession, bytes: Data, hash: String,
                               pages: [PageID], editableLoss: Bool, signed: Bool, before: Metadata,
                               reporter: SchedulerReporter, progress: OCRCoordinator.Report?) async throws -> OCRCoordinator.Outcome {
        progress?(.init(phase: .hostVerifying))
        let revisionID = RevisionID(rawValue: UUID())
        let after = try await inspectT101Candidate(bytes, revision: revisionID, session: session, before: before, pages: pages)
        guard after.binding.contentHash == hash else { throw OperationError(code: .verificationFailed) }
        try reserveMetadata()
        var stage = try await stageT101Artifact(bytes, hash: hash)
        let result: Result<DocumentSession, any Error>
        do {
            _ = try await selectedSource(session, operationID: request.operationID)
            guard try await current(request) == session else { throw OperationError(code: .revisionConflict) }
            let handle = stage.handle
            stage = stage.withoutHandle()
            guard await close(handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            let revision = DocumentRevision(schemaVersion: 1, revisionID: revisionID, parentRevisionID: request.expectedRevisionID,
                contentHash: hash, privateRelativePath: .init(rawValue: "snapshots/" + revisionID.rawValue.uuidString.lowercased() + ".pdf"),
                byteCount: Int64(bytes.count), pageManifest: after.description.manifest, createdAt: Date(),
                triggeringOperationID: request.operationID, verificationState: .verified)
            let delta = EditDelta(schemaVersion: 1, baseRevisionID: request.expectedRevisionID, newRevisionID: revisionID,
                affectedPageIDs: pages, affectedResourceIDs: [], undoRevisionID: request.expectedRevisionID,
                preservationReport: .init(preserved: [.pageOrder, .permissions], lost: editableLoss ? [.images] : []),
                warnings: (editableLoss ? [.fidelityRequiresReview] : []) + (signed ? [.signatureInvalidated] : []))
            _ = await reporter.report(.phaseStarted(.publication))
            try Task.checkCancellation()
            progress?(.init(phase: .committing))
            let committed = try await store.commit(sessionID: session.sessionID, expectedBase: request.expectedRevisionID,
                revision: revision, delta: delta, snapshotFile: stage.path)
            descriptions[session.sessionID, default: [:]][revisionID] = after
            result = .success(committed)
        } catch { result = .failure(error) }
        let cleaned = await cleanupT101Stage(stage)
        if case .failure = result, !cleaned { throw OperationError(code: .recoveryRequired) }
        return .committed(try result.get(), cleanupWarning: cleaned ? nil : .recoveryRequired)
    }

    private func inspectT101Candidate(_ bytes: Data, revision: RevisionID, session: DocumentSession,
                                      before: Metadata, pages: [PageID]) async throws -> Metadata {
        let root = workspaceURL
        let request = localRequest(session.sessionID, revision, UUID())
        let ingress: ReaderImportIO.Ingress
        do { ingress = try await Task.detached { try ReaderImportIO.prepare(bytes, root: root, request: request) }.value }
        catch {
            if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }
            throw error
        }
        let result: Result<Metadata, any Error>
        do {
            var wire = FoundationStageRequest(transport: ingress.transport, manifest: before.description.manifest,
                phase: .readerInspect, readerBookmarks: before.bookmarks)
            wire.t101OCRReaderPass = true
            let reply = try await client.execute(wire, credential: nil, sources: [ingress.handle], stages: [])
            try reply.validate(for: wire)
            if let error = reply.error { throw error }
            guard let description = reply.readerDescription, let bookmarks = reply.readerBookmarks,
                  description == before.description, bookmarks == before.bookmarks,
                  reply.inspection?.permissions == session.permissionSnapshot, client.foundationDrained else {
                throw OperationError(code: .verificationFailed)
            }
            try await Task.detached {
                try ReaderImportIO.verify(ingress, expected: bytes, description: description, bookmarks: bookmarks, credential: nil)
            }.value
            for page in pages { try await validateT101Display(ingress, page: page, description: description) }
            result = .success(.init(binding: ingress.transport.sources[0].revision, description: description, bookmarks: bookmarks))
        } catch { result = .failure(error) }
        guard client.foundationDrained, !cleanupUncertain else {
            _ = await close(ingress.handle)
            cleanupUncertain = true
            throw OperationError(code: .recoveryRequired)
        }
        guard await Task.detached(operation: { ReaderImportIO.cleanup(ingress) }).value else {
            cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
        }
        return try result.get()
    }

    private func validateT101Display(_ ingress: ReaderImportIO.Ingress, page: PageID,
                                     description: ReaderDocumentDescription) async throws {
        try Task.checkCancellation()
        let stage = try await createT101Stage()
        let result: Result<Void, any Error>
        var submitted = false
        do {
            let source = ingress.transport.sources[0]
            let request = localRequest(source.sessionID, source.revision.revisionID, source.operationID)
            let viewport = ReaderRenderRequest(pageID: page, pixelWidth: 64, pixelHeight: 64)
            var wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: request, sources: [source],
                stage: .init(stageID: UUID(), resourceIdentifier: stage.identity, byteLimit: Int64(viewport.byteCount))),
                manifest: description.manifest, phase: .readerRender)
            wire.readerRender = viewport
            wire.t101OCRReaderPass = true
            submitted = true
            let reply = try await client.execute(wire, credential: nil, sources: [ingress.handle], stages: [stage.handle])
            try reply.validate(for: wire)
            if let error = reply.error { throw error }
            guard let receipt = reply.stage, let render = reply.readerRender,
                  let ordinal = description.manifest.pageIDs.firstIndex(of: page),
                  render.geometry == description.geometry[ordinal], client.foundationDrained else { throw OperationError(code: .verificationFailed) }
            try await Task.detached {
                try stage.file.validate(stage.handle); try ingress.file.validate(ingress.handle)
                let actual = try FoundationStageHostIO.read(stage.handle, limit: receipt.byteCount)
                let sourceBytes = try FoundationStageHostIO.read(ingress.handle, limit: source.byteCount)
                guard actual.count == viewport.byteCount, FoundationStageHostIO.hash(actual) == receipt.contentHash,
                      FoundationStageHostIO.hash(sourceBytes) == source.revision.contentHash else { throw OperationError(code: .verificationFailed) }
            }.value
            result = .success(())
        } catch { result = .failure(error) }
        try await requireT101Drain(submitted: submitted, stage: stage)
        guard await cleanupT101Stage(stage) else { throw OperationError(code: .recoveryRequired) }
        try result.get()
    }
}
