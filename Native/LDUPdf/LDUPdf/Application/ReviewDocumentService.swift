import CoreGraphics
import CoreText
import Darwin
import Foundation
import PDFKit

#if DEBUG
extension ReaderDocumentService {
    /// In-memory qualification only; forwards to the real PDF-notes artifact
    /// verifier without exposing source readback, publication or transport.
    nonisolated static func verifyPDFNotesForQualification(_ bytes: Data,
                                                          list: ReviewCommentListResult) async throws {
        try await ReviewReadback.artifact(bytes, format: .pdfNotes, list: list)
    }
}
#endif

// Read-only calls use the same scheduler and exact selected immutable revision.
// Their result is ephemeral; neither route enters executeReview or SessionStore.commit.
extension ReaderDocumentService {
    func listComments(session: SessionID, revision: RevisionID, filter: ReviewFilter,
                      sort: ReviewCommentSort, operationID: UUID) async throws -> ReviewCommentListResult {
        let command = ReviewCommand.listComments(filter: filter, sort: sort)
        try command.validate()
        guard case .reviewComments(let list) = try await perform(localRequest(session, revision, operationID), input: .reviewRead(command, nil)) else {
            throw OperationError(code: .verificationFailed)
        }
        return list
    }

    func exportComments(session: SessionID, revision: RevisionID, format: ReviewExportFormat,
                        includeHidden: Bool, sort: ReviewCommentSort, selection: FileAccessSelection,
                        operationID: UUID) async throws -> OutputPublicationReceipt {
        let command = ReviewCommand.exportComments(format: format, includeHidden: includeHidden, sort: sort)
        try command.validate()
        guard selection.role == .outputWrite, selection.bookmark.isEmpty,
              let url = selection.selectedURL, url.isFileURL else { throw OperationError(code: .permissionDenied) }
        guard case .reviewExport(let receipt) = try await perform(localRequest(session, revision, operationID), input: .reviewRead(command, selection)) else {
            throw OperationError(code: .verificationFailed)
        }
        return receipt
    }

    func executeReviewRead(_ envelope: OperationRequest, command: ReviewCommand, selection: FileAccessSelection?,
                           reporter: SchedulerReporter) async throws -> ResultValue {
        _ = try ReviewReadAdmission.options(command)
        let phase: FoundationStagePhase
        switch command {
        case .listComments: guard selection == nil else { throw OperationError(code: .permissionDenied) }; phase = .reviewList
        case .exportComments:
            guard let selection, selection.role == .outputWrite, selection.bookmark.isEmpty,
                  selection.selectedURL?.isFileURL == true else { throw OperationError(code: .permissionDenied) }
            phase = .reviewExport
        default: throw OperationError(code: .unsupportedContent)
        }
        let session = try await current(envelope)
        try session.permissionSnapshot.authorize(.copy)
        _ = try await selectedSource(session, operationID: envelope.operationID)
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: envelope.expectedRevisionID, operationID: envelope.operationID)
        var owner: FileHandle? = source.handle
        var stage: ReaderRevisionIO.Stage?
        var published: OutputPublicationReceipt?
        do {
            guard source.revision.verificationState == .verified else { throw OperationError(code: .verificationFailed) }
            if selection != nil {
                let root = workspaceURL
                do { stage = try await Task.detached { try ReaderRevisionIO.create(root: root) }.value }
                catch { if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }; throw error }
            }
            let operation = OperationRequest(operationID: envelope.operationID, sessionID: session.sessionID,
                expectedRevisionID: envelope.expectedRevisionID, command: .review(command: command), idempotencyKey: envelope.idempotencyKey)
            let wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: [source.source],
                stage: .init(stageID: UUID(), resourceIdentifier: stage?.identity ?? source.source.identity.resourceIdentifier,
                    byteLimit: ReviewReadAdmission.maximumArtifactBytes)), manifest: source.revision.pageManifest, phase: phase)
            try wire.validate()
            _ = await reporter.report(.phaseStarted(.worker))
            let reply = try await client.execute(wire, credential: nil, sources: [source.handle], stages: stage.map { [$0.handle] } ?? [])
            try reply.validate(for: wire); if let error = reply.error { throw error }
            guard client.foundationDrained, let inspection = reply.inspection, let list = reply.reviewComments,
                  inspection.permissions == session.permissionSnapshot else { throw OperationError(code: .verificationFailed) }
            try PermissionAuthorizer.authorize(.copy, request: operation, source: source.source, inspection: inspection.policy)
            _ = await reporter.report(.phaseStarted(.validation))
            try await ReviewReadback.source(source, request: wire, expected: list)
            var result = ResultValue.reviewComments(list)
            if let selection, let url = selection.selectedURL, let made = stage, let receipt = reply.stage,
               case .exportComments(let format, _, _) = command {
                let bytes = try await ReaderRevisionIO.rasterBytes(source, stage: made, receipt: receipt).bytes
                try await ReviewReadback.artifact(bytes, format: format, list: list)
                try Task.checkCancellation()
                guard try await current(envelope) == session else { throw OperationError(code: .revisionConflict) }
                let selected = try await selectedSource(session, operationID: envelope.operationID)
                _ = await reporter.report(.phaseStarted(.publication))
                try Task.checkCancellation()
                guard try await current(envelope) == session else { throw OperationError(code: .revisionConflict) }
                let receipt = try await exporter.publish(.init(transactionID: envelope.operationID, source: selected.0,
                    expectedSource: selected.1, destination: selection,
                    artifact: .init(url: made.url, sha256: receipt.contentHash, byteCount: receipt.byteCount,
                        verificationID: operation.operationID), intent: .newCopy))
                published = receipt
                // Readback after the point of publication must complete even if
                // cancellation arrived. Keep the actual receipt on any failure.
                try await Task.detached {
                    try ReviewReadback.published(url, expected: bytes, receipt: receipt)
                }.value
                result = .reviewExport(receipt)
            } else {
                guard phase == .reviewList, stage == nil, reply.stage == nil else { throw OperationError(code: .verificationFailed) }
                try Task.checkCancellation()
                guard try await current(envelope) == session else { throw OperationError(code: .revisionConflict) }
                _ = try await selectedSource(session, operationID: envelope.operationID)
            }
            owner = nil
            guard await close(source.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            if let made = stage {
                stage = nil
                guard await Task.detached(operation: { ReaderRevisionIO.cleanup(made) }).value else {
                    cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
                }
            }
            if phase == .reviewList { try Task.checkCancellation() }
            return result
        } catch {
            if let published { recordEditorPublicationForInspection(session: session.sessionID, revision: source.source.revision, receipt: published) }
            if let owner, !(await close(owner)) { cleanupUncertain = true }
            if let stage, !(await Task.detached { ReaderRevisionIO.cleanup(stage) }.value) { cleanupUncertain = true }
            if cleanupUncertain || published != nil { throw OperationError(code: .recoveryRequired) }
            throw error
        }
    }
}

extension ReaderDocumentService {
    /// Same scheduler, selected source, immutable store and Save As publisher
    /// as ordinary reader editing. No UI or file authority is introduced here.
    func review(session: SessionID, revision: RevisionID, command: ReviewCommand,
                resources: [SelectedAttachmentResource] = [], operationID: UUID) async throws -> ReviewCommitResult {
        _ = try ReviewStageAdmission.identity(command)
        guard case .reviewCommitted(let result) = try await perform(localRequest(session, revision, operationID), input: .review(command,resources)) else {
            throw OperationError(code: .verificationFailed)
        }
        return result
    }

    func executeReview(_ envelope: OperationRequest, command: ReviewCommand, resources: [SelectedAttachmentResource],
                       reporter: SchedulerReporter) async throws -> ReviewCommitResult {
        #if DEBUG
        recordReviewBoundaryForQualification(.reviewEntered)
        #endif
        let session = try await current(envelope)
        let identity = try ReviewStageAdmission.identity(command)
        let signature: VisualSignatureValue?
        switch command {
        case .placeVisualSignature(_, _, _, let mark), .placeFormsVisualSignature(_, _, _, let mark):
            signature = try VisualSignatureValue(mark: mark)
        default: signature = nil
        }
        try session.permissionSnapshot.authorize(.annotate)
        _ = try await selectedSource(session, operationID: envelope.operationID)
        try reserveMetadata()
        let operation = OperationRequest(operationID: envelope.operationID, sessionID: session.sessionID,
            expectedRevisionID: envelope.expectedRevisionID, command: .review(command: command), idempotencyKey: envelope.idempotencyKey)
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID, expectedBase: envelope.expectedRevisionID, operationID: operation.operationID)
        var sourceOwner: FileHandle? = source.handle
        var stage: ReaderRevisionIO.Stage?
        do {
            let selection: (pages: [PageID], addedID: UUID?)
            if ReviewStageAdmission.mutationIDs(command) != nil {
                let pages = try await Task.detached {
                    let bytes = try FoundationStageHostIO.read(source.handle, limit: source.source.byteCount)
                    guard Int64(bytes.count) == source.source.byteCount,
                          FoundationStageHostIO.hash(bytes) == source.revision.contentHash else { throw OperationError(code: .sourceChanged) }
                    return try Self.reviewMutationPages(bytes, command: command, manifest: source.revision.pageManifest)
                }.value
                selection = (pages, nil)
            } else {
                let selected = try ReviewStageAdmission.selection(command)
                if case .eraseInk = command { selection = ([selected.page], nil) }
                else { selection = ([selected.page], selected.id) }
            }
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
            let candidate = try await inspectReviewCandidate(bytes, revision: newID, session: session, before: before,
                manifest: source.revision.pageManifest, pages: selection.pages, annotationID: selection.addedID, command: command)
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
                affectedPageIDs: selection.pages, affectedResourceIDs: [], undoRevisionID: envelope.expectedRevisionID,
                preservationReport: .init(preserved: [.pageOrder,.text,.images,.annotations,.forms,.links,.metadata,.permissions], lost: []), warnings: [])
            let committed = try await store.commit(sessionID: session.sessionID, expectedBase: envelope.expectedRevisionID,
                revision: revision, delta: delta, snapshotFile: made.path)
            descriptions[session.sessionID, default: [:]][newID] = candidate.metadata
            try await Task.detached { try made.file.validate() }.value
            stage = nil
            guard await Task.detached(operation: { ReaderRevisionIO.cleanup(made.withoutHandle()) }).value else {
                cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
            }
            // No post-commit cancellation fence can hide the actual receipt.
            return ReviewCommitResult(session: committed, delta: delta, annotationID: identity,
                visualSignature: signature, inkErasure: candidate.inkErasure)
        } catch {
            let sourceOK = if let sourceOwner { await close(sourceOwner) } else { true }
            let stageOK = if let stage { await Task.detached { ReaderRevisionIO.cleanup(stage) }.value } else { true }
            if !sourceOK || !stageOK { cleanupUncertain = true }
            if cleanupUncertain { throw OperationError(code: .recoveryRequired) }; throw error
        }
    }

    /// Host correlation only; the worker independently admits literal/native
    /// identities and proves the complete output graph before returning bytes.
    private nonisolated static func reviewMutationPages(_ bytes: Data, command: ReviewCommand,
                                                        manifest: PageManifest) throws -> [PageID] {
        try command.validate()
        guard let ids = ReviewStageAdmission.mutationIDs(command), let document = PDFDocument(data: bytes),
              !document.isEncrypted, document.pageCount == manifest.pageIDs.count else { throw OperationError(code: .unsupportedContent) }
        let selected = Set(ids)
        var found = Set<UUID>(), affected = Set<PageID>()
        for index in 0..<document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: index) else { throw OperationError(code: .invalidPDF) }
            for annotation in page.annotations {
                guard let name = annotation.value(forAnnotationKey: .name) as? String,
                      let id = UUID(uuidString: name), selected.contains(id) else { continue }
                guard found.insert(id).inserted else { throw OperationError(code: .revisionConflict) }
                switch command {
                case .deleteAnnotations: affected.insert(manifest.pageIDs[index])
                case .setVisibility(_, let visible):
                    let flags = (annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "F")) as? NSNumber)?.intValue ?? 0
                    let expected = visible ? flags & ~(2 | 32) : flags | 2
                    if flags != expected { affected.insert(manifest.pageIDs[index]) }
                default: throw OperationError(code: .unsupportedContent)
                }
            }
        }
        guard found == selected else { throw OperationError(code: .revisionConflict) }
        guard !affected.isEmpty else { throw OperationError(code: .unsupportedContent) }
        return manifest.pageIDs.filter { affected.contains($0) }
    }

    private func inspectReviewCandidate(_ bytes: Data, revision: RevisionID, session: DocumentSession, before: Metadata,
                                        manifest: PageManifest, pages: [PageID], annotationID: UUID?, command: ReviewCommand) async throws
        -> (metadata: Metadata, inkErasure: ReviewInkErasureOutcome?) {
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
            let inkErasure = try await Task.detached { () throws -> ReviewInkErasureOutcome? in
                try ReaderImportIO.verify(ingress, expected: bytes, description: description, bookmarks: bookmarks, credential: nil)
                if let annotationID {
                    guard let page = pages.first, let index = manifest.pageIDs.firstIndex(of: page), let document = PDFDocument(data: bytes),
                          let selected = document.page(at: index), selected.annotations.filter({ ($0.value(forAnnotationKey: .name) as? String) == annotationID.uuidString }).count == 1 else {
                        throw OperationError(code: .verificationFailed)
                    }
                }
                if let ids = ReviewStageAdmission.mutationIDs(command) {
                    guard let document = PDFDocument(data: bytes), document.pageCount == manifest.pageIDs.count else {
                        throw OperationError(code: .verificationFailed)
                    }
                    var found = Set<UUID>()
                    for index in 0..<document.pageCount {
                        guard let page = document.page(at: index) else { throw OperationError(code: .verificationFailed) }
                        for annotation in page.annotations {
                            guard let name = annotation.value(forAnnotationKey: .name) as? String,
                                  let id = UUID(uuidString: name), ids.contains(id) else { continue }
                            guard found.insert(id).inserted else { throw OperationError(code: .verificationFailed) }
                            switch command {
                            case .deleteAnnotations: throw OperationError(code: .verificationFailed)
                            case .setVisibility(_, let visible):
                                let value = annotation.value(forAnnotationKey: PDFAnnotationKey(rawValue: "F"))
                                let flags = value as? NSNumber
                                // The worker independently verifies the stored key.
                                // In the SDK view, absence also means visible.
                                guard (value == nil || flags != nil),
                                      ((flags?.intValue ?? 0) & (2 | 32) == 0) == visible else { throw OperationError(code: .verificationFailed) }
                            default: throw OperationError(code: .verificationFailed)
                            }
                        }
                    }
                    if case .setVisibility = command {
                        guard found == Set(ids) else { throw OperationError(code: .verificationFailed) }
                    }
                }
                if case .eraseInk(let pageID, let ids, _, _) = command {
                    guard pages == [pageID], let selectedIndex = manifest.pageIDs.firstIndex(of: pageID),
                          let base = session.currentRevisionID,
                          before.binding.revisionID == base, before.description.manifest == manifest,
                          let document = PDFDocument(data: bytes), !document.isEncrypted,
                          document.pageCount == manifest.pageIDs.count else {
                        throw OperationError(code: .verificationFailed)
                    }
                    let selected = Set(ids)
                    var retained = Set<UUID>()
                    for index in 0..<document.pageCount {
                        try Task.checkCancellation()
                        guard let page = document.page(at: index) else { throw OperationError(code: .verificationFailed) }
                        for annotation in page.annotations {
                            guard let name = annotation.value(forAnnotationKey: .name) as? String,
                                  let id = UUID(uuidString: name), selected.contains(id) else { continue }
                            guard index == selectedIndex, annotation.type == "Ink", retained.insert(id).inserted else {
                                throw OperationError(code: .verificationFailed)
                            }
                        }
                    }
                    // Worker conservation already proves the selected original
                    // Ink and its edit. Absence here is observed from those same
                    // verified stage bytes, never inferred from the eraser path.
                    return ReviewInkErasureOutcome(source: .init(sessionID: session.sessionID, revisionID: base),
                        revisionID: revision, manifest: manifest, pageID: pageID,
                        selectedAnnotationIDs: selected, removedAnnotationIDs: selected.subtracting(retained))
                }
                return nil
            }.value
            for page in pages { try await reviewDisplay(ingress, page: page, description: description) }
            cleaned = true
            guard await Task.detached(operation: { ReaderImportIO.cleanup(ingress) }).value else {
                cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
            }
            return (Metadata(binding: ingress.transport.sources[0].revision, description: description, bookmarks: bookmarks), inkErasure)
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

/// Independent host consumers: CG/PDFKit source observation and JSON/PDF
/// artifact decoding. No worker inventory or producer success substitutes for
/// actual source fields, extracted text or visible notes ink.
private nonisolated enum ReviewReadback {
    @concurrent static func source(_ source: CommittedWorkerSnapshot, request: FoundationStageRequest,
                                   expected: ReviewCommentListResult) async throws {
        try Task.checkCancellation()
        let bytes = try FoundationStageHostIO.read(source.handle, limit: source.source.byteCount)
        guard Int64(bytes.count) == source.source.byteCount, FoundationStageHostIO.hash(bytes) == source.revision.contentHash else {
            throw OperationError(code: .sourceChanged)
        }
        try autoreleasepool {
            guard let document = PDFDocument(data: bytes), !document.isEncrypted,
                  let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
                  !cg.isEncrypted, document.pageCount == request.manifest.pageIDs.count,
                  cg.numberOfPages == document.pageCount, case .review(let command) = request.transport.operation.command else { throw failed() }
            var entries = [ReviewCommentListEntry](), totalAnnotations = 0
            for index in 0..<document.pageCount {
                try Task.checkCancellation()
                guard let page = document.page(at: index), let dictionary = cg.page(at: index + 1)?.dictionary else { throw failed() }
                var array: CGPDFArrayRef?, object: CGPDFObjectRef?
                if CGPDFDictionaryGetObject(dictionary, "Annots", &object) {
                    guard CGPDFDictionaryGetArray(dictionary, "Annots", &array) else { throw failed() }
                }
                let count = array.map { CGPDFArrayGetCount($0) } ?? 0
                totalAnnotations += count
                guard count == page.annotations.count, totalAnnotations <= 4096 else { throw failed() }
                for ordinal in 0..<count {
                    try Task.checkCancellation()
                    var raw: CGPDFDictionaryRef?
                    guard let array, CGPDFArrayGetDictionary(array, ordinal, &raw), let raw else { throw failed() }
                    guard let contents = try string(raw, "Contents") else { continue }
                    let native = page.annotations[ordinal]
                    guard let name = try string(raw, "NM"), let id = UUID(uuidString: name),
                          let type = native.type, ReviewReadAdmission.supportedTypes.contains(type),
                          exact(contents, native.contents), exact(name, native.value(forAnnotationKey: .name) as? String) else { throw failed() }
                    let author = try string(raw, "T")
                    guard exact(author, native.userName) else { throw failed() }
                    var rect: CGPDFArrayRef?
                    guard CGPDFDictionaryGetArray(raw, "Rect", &rect), let rect, CGPDFArrayGetCount(rect) == 4 else { throw failed() }
                    var values = [Double]()
                    for coordinate in 0..<4 {
                        var number: CGPDFReal = 0
                        guard CGPDFArrayGetNumber(rect, coordinate, &number), number.isFinite else { throw failed() }
                        values.append(number)
                    }
                    let bounds = PDFRect(x: values[0], y: values[1], width: values[2] - values[0], height: values[3] - values[1])
                    var flags: CGPDFInteger = 0, flagObject: CGPDFObjectRef?
                    if CGPDFDictionaryGetObject(raw, "F", &flagObject) {
                        guard CGPDFDictionaryGetInteger(raw, "F", &flags), (0...1023).contains(flags) else { throw failed() }
                    }
                    let created = try ReviewReadAdmission.date(string(raw, "CreationDate"))
                    let modified = try ReviewReadAdmission.date(string(raw, "M"))
                    guard modified == native.modificationDate else { throw failed() }
                    var parentDictionary: CGPDFDictionaryRef?, parentObject: CGPDFObjectRef?
                    let parent: UUID?
                    if CGPDFDictionaryGetObject(raw, "IRT", &parentObject) {
                        guard CGPDFDictionaryGetDictionary(raw, "IRT", &parentDictionary), let parentDictionary,
                              let name = try string(parentDictionary, "NM"), let identity = UUID(uuidString: name) else { throw failed() }
                        parent = identity
                    } else { parent = nil }
                    let comment = try ReviewComment(commentID: id, annotationID: id, sessionID: expected.sessionID,
                        revisionID: expected.revisionID, pageID: request.manifest.pageIDs[index], parentCommentID: parent,
                        text: contents, author: author, createdAt: created, modifiedAt: modified)
                    entries.append(.init(comment: comment, pageNumber: index + 1, bounds: bounds,
                        visibility: flags & (2 | 32) == 0 ? .visible : .hidden))
                }
            }
            let full = ReviewCommentListResult(sessionID: expected.sessionID, revisionID: expected.revisionID, entries: entries)
            try ReviewReadAdmission.validate(full, manifest: request.manifest, session: request.transport.operation.sessionID,
                revision: request.transport.operation.expectedRevisionID)
            let catalog = Dictionary(uniqueKeysWithValues: entries.map { ($0.comment.commentID, $0.comment) })
            for entry in entries {
                if let parent = entry.comment.parentCommentID {
                    guard catalog[parent]?.pageID == entry.comment.pageID else { throw failed() }
                }
            }
            let (filter, sort) = try ReviewReadAdmission.options(command)
            let selected = ReviewReadAdmission.select(entries, filter: filter, sort: sort)
            guard selected == expected.entries else { throw failed() }
            for (observed, row) in zip(selected, expected.entries) {
                guard exact(observed.comment.text, row.comment.text), exact(observed.comment.author, row.comment.author) else { throw failed() }
            }
        }
    }
    private static func string(_ dictionary: CGPDFDictionaryRef, _ key: String) throws -> String? {
        var object: CGPDFObjectRef?, string: CGPDFStringRef?
        guard CGPDFDictionaryGetObject(dictionary, key, &object) else { return nil }
        guard CGPDFDictionaryGetString(dictionary, key, &string), let string,
              let result = CGPDFStringCopyTextString(string) else { throw failed() }
        return result as String
    }
    private static func exact(_ a: String?, _ b: String?) -> Bool { a.map { Array($0.utf16) } == b.map { Array($0.utf16) } }
    private static func failed() -> OperationError { OperationError(code: .verificationFailed) }

    @concurrent static func artifact(_ bytes: Data, format: ReviewExportFormat, list: ReviewCommentListResult) async throws {
        try Task.checkCancellation()
        guard !bytes.isEmpty, bytes.count <= ReviewReadAdmission.maximumArtifactBytes else { throw OperationError(code: .resourceLimit) }
        switch format {
        case .list: try jsonLines(bytes, list: list)
        case .pdfNotes: try notes(bytes, list: list)
        }
    }
    /// Read only the just-published selected leaf. This is the same bounded
    /// descriptor/read/hash pattern as existing editor artifact readback.
    static func published(_ url: URL, expected: Data, receipt: OutputPublicationReceipt) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw OperationError(code: .recoveryRequired) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            let bytes = try FoundationStageHostIO.read(handle, limit: receipt.byteCount)
            guard Int64(bytes.count) == receipt.byteCount, bytes == expected,
                  FoundationStageHostIO.hash(bytes) == receipt.outputSHA256 else { throw failed() }
        } catch { try handle.close(); throw error }
        try handle.close()
    }
    private struct Header: Decodable { let schema: String; let version: Int }
    private struct JSONRow: Decodable {
        struct Anchor: Decodable { let height, width, x, y: Double }
        let anchor: Anchor
        let annotationID, commentID: String
        let author: String?
        let hidden: Bool
        let page: Int
        let parentCommentID: String?
        let text: String
    }
    private static func jsonLines(_ bytes: Data, list: ReviewCommentListResult) throws {
        guard bytes == (try ReviewReadAdmission.jsonLines(list)), bytes.last == 10,
              let text = String(data: bytes, encoding: .utf8) else { throw failed() }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count == list.entries.count + 2, let first = lines.first, lines.last?.isEmpty == true else { throw failed() }
        let decoder = JSONDecoder(), header = try decoder.decode(Header.self, from: Data(first.utf8))
        guard header.schema == "ldupdf.review.comments", header.version == 1 else { throw failed() }
        for (line, entry) in zip(lines.dropFirst().dropLast(), list.entries) {
            try Task.checkCancellation()
            let row = try decoder.decode(JSONRow.self, from: Data(line.utf8)), c = entry.comment, r = entry.bounds
            guard row.annotationID == c.annotationID.uuidString.lowercased(), row.commentID == c.commentID.uuidString.lowercased(),
                  exact(row.author, c.author), exact(row.text, c.text), row.hidden == (entry.visibility == .hidden), row.page == entry.pageNumber,
                  row.parentCommentID == c.parentCommentID?.uuidString.lowercased(),
                  row.anchor.x == r.x, row.anchor.y == r.y, row.anchor.width == r.width, row.anchor.height == r.height else { throw failed() }
        }
    }
    private static func notes(_ bytes: Data, list: ReviewCommentListResult) throws {
        try autoreleasepool {
            guard let document = PDFDocument(data: bytes), !document.isEncrypted,
                  let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider), !cg.isEncrypted,
                  (1...256).contains(document.pageCount), cg.numberOfPages == document.pageCount,
                  let catalog = cg.catalog else { throw failed() }
            for key in ["OpenAction", "AA", "Names", "AcroForm", "Outlines"] {
                var object: CGPDFObjectRef?
                guard !CGPDFDictionaryGetObject(catalog, key, &object) else { throw failed() }
            }
            var extracted = "", savedLines = [NotesLine]()
            let media = CGRect(x: 0, y: 0, width: 612, height: 792)
            for index in 0..<document.pageCount {
                try Task.checkCancellation()
                guard let page = document.page(at: index), let raw = cg.page(at: index + 1), page.annotations.isEmpty,
                      raw.getBoxRect(.mediaBox) == media, raw.getBoxRect(.cropBox) == media,
                      page.bounds(for: .cropBox) == media,
                      raw.rotationAngle == 0, let text = page.string else { throw failed() }
                guard text.utf8.prefix(ReviewReadAdmission.maximumTextBytes + 1).count <= ReviewReadAdmission.maximumTextBytes else {
                    throw OperationError(code: .resourceLimit)
                }
                let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
                guard !lines.isEmpty, lines.count <= 43 else { throw failed() }
                extracted += lines.joined()
                guard extracted.utf8.count <= 2 * ReviewReadAdmission.maximumTextBytes else { throw OperationError(code: .resourceLimit) }
                var search = NSRange(location: 0, length: (text as NSString).length)
                var previous: CGRect?
                for line in lines {
                    try Task.checkCancellation()
                    guard savedLines.count < 43 * 256 else { throw OperationError(code: .resourceLimit) }
                    let range = (text as NSString).range(of: line, options: .literal, range: search)
                    guard range.location != NSNotFound, let selection = page.selection(for: range) else { throw failed() }
                    let bounds = selection.bounds(for: page)
                    guard notesRect(bounds), bounds.integral.width <= 520, bounds.integral.height <= 64,
                          media.contains(bounds.integral), previous.map({ bounds.maxY <= $0.minY }) ?? true else { throw failed() }
                    savedLines.append(.init(page: index, length: (line as NSString).length, bounds: bounds))
                    previous = bounds
                    let end = NSMaxRange(range); search = NSRange(location: end, length: (text as NSString).length - end)
                }
            }
            // Only presentation line/page breaks are ignored; no Unicode,
            // whitespace, punctuation or author/text normalization is allowed.
            let admitted = ReviewReadAdmission.noteLines(list).joined()
            guard exact(extracted, admitted) else { throw failed() }
            // Segment ONLY the admitted content after exact extraction succeeds.
            // The saved PDF supplies line breaks/selection geometry, never the
            // reference font, glyph IDs, outlines, colors or pixels.
            let content = admitted as NSString
            var offset = 0, literals = [String]()
            for line in savedLines {
                try Task.checkCancellation()
                guard line.length <= content.length - offset else { throw failed() }
                literals.append(content.substring(with: NSRange(location: offset, length: line.length)))
                offset += line.length
            }
            guard offset == content.length else { throw failed() }
            // Shape at the admitted point size before rasterization. Scaling
            // an already serialized 11-point reference changes hinting and
            // edge coverage for a valid 12-point page.
            let sizes: [CGFloat] = savedLines.map { $0.bounds.height >= 11.5 ? 12 : 11 }
            let reference = try notesReference(literals, sizes: sizes, media: media)
            guard let referenceDocument = PDFDocument(data: reference.bytes),
                  let referenceProvider = CGDataProvider(data: reference.bytes as CFData),
                  let referencePDF = CGPDFDocument(referenceProvider),
                  referenceDocument.pageCount == (savedLines.count + 42) / 43,
                  referencePDF.numberOfPages == referenceDocument.pageCount else { throw failed() }
            var previousPaint: (page: Int, bounds: CGRect)?
            for start in stride(from: 0, to: savedLines.count, by: 43) {
                try Task.checkCancellation()
                guard let page = referenceDocument.page(at: start / 43), let text = page.string,
                      let rawReference = referencePDF.page(at: start / 43 + 1) else { throw failed() }
                let whole = text as NSString
                var search = NSRange(location: 0, length: whole.length)
                for index in start..<min(start + 43, savedLines.count) {
                    try autoreleasepool {
                        try Task.checkCancellation()
                        let range = whole.range(of: literals[index], options: .literal, range: search)
                        guard range.location != NSNotFound, let selection = page.selection(for: range),
                              let rawSaved = cg.page(at: savedLines[index].page + 1) else { throw failed() }
                        let footprint = try notesPaint(rawSaved, bounds: savedLines[index].bounds, reference: rawReference,
                            referenceBounds: selection.bounds(for: page), ink: reference.ink[index], media: media)
                        if let previousPaint, previousPaint.page == savedLines[index].page {
                            guard footprint.maxY <= previousPaint.bounds.minY else { throw failed() }
                        }
                        previousPaint = (savedLines[index].page, footprint)
                        let end = NSMaxRange(range); search = NSRange(location: end, length: whole.length - end)
                    }
                }
            }
        }
    }

    private struct NotesLine { let page: Int; let length: Int; let bounds: CGRect }
    private struct NotesReference { let bytes: Data; let ink: [CGRect] }
    private static func notesRect(_ rect: CGRect) -> Bool {
        rect.origin.x.isFinite && rect.origin.y.isFinite && rect.width.isFinite && rect.height.isFinite && !rect.isEmpty
    }

    /// Fresh Helvetica at either bounded point size, independently shaping
    /// admitted strings using the
    /// existing notes typography. No worker typesetter/line plan is consumed.
    /// An in-memory PDF round trip gives the reference its OWN PDFKit selection
    /// metrics and CG saved-font rendering, avoiding a guessed PDF baseline.
    private static func notesReference(_ literals: [String], sizes: [CGFloat], media: CGRect) throws -> NotesReference {
        let fonts = [CTFontCreateWithName("Helvetica" as CFString, 11, nil),
                     CTFontCreateWithName("Helvetica" as CFString, 12, nil)]
        let output = NSMutableData()
        var box = media, ink = [CGRect]()
        guard !literals.isEmpty, literals.count == sizes.count, literals.count <= 43 * 256,
              let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw failed() }
        for start in stride(from: 0, to: literals.count, by: 43) {
            try Task.checkCancellation(); context.beginPDFPage(nil)
            context.setFillColor(gray: 0, alpha: 1); context.textMatrix = .identity
            for index in start..<min(start + 43, literals.count) {
                try autoreleasepool {
                    try Task.checkCancellation()
                    let literal = literals[index]
                    guard !literal.contains("\r"), !literal.contains("\t") else { throw failed() }
                    let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): fonts[sizes[index] == 12 ? 1 : 0]]
                    let line = CTLineCreateWithAttributedString(NSAttributedString(string: literal, attributes: attributes))
                    let advance = CTLineGetTypographicBounds(line, nil, nil, nil)
                    guard advance.isFinite, advance > 0, advance <= 504 else { throw failed() }
                    for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                        try Task.checkCancellation()
                        let count = CTRunGetGlyphCount(run)
                        guard count > 0, count <= ReviewReadAdmission.maximumTextBytes else { throw failed() }
                        var glyphs = [CGGlyph](repeating: 0, count: min(count, 512))
                        for position in stride(from: 0, to: count, by: 512) {
                            try Task.checkCancellation()
                            let length = min(512, count - position)
                            CTRunGetGlyphs(run, CFRange(location: position, length: length), &glyphs)
                            guard !glyphs.prefix(length).contains(0) else { throw failed() }
                        }
                    }
                    let baseline = CGPoint(x: 54, y: CGFloat(738 - (index - start) * 16))
                    let paint = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                        .offsetBy(dx: baseline.x, dy: baseline.y)
                    guard notesRect(paint), media.contains(paint),
                          paint.minY >= baseline.y - 4, paint.maxY <= baseline.y + 12 else { throw failed() }
                    ink.append(paint)
                    context.textPosition = baseline; CTLineDraw(line, context)
                }
            }
            context.endPDFPage()
            guard output.length <= ReviewReadAdmission.maximumArtifactBytes else { throw OperationError(code: .resourceLimit) }
        }
        context.closePDF(); try Task.checkCancellation()
        guard output.length <= ReviewReadAdmission.maximumArtifactBytes else { throw OperationError(code: .resourceLimit) }
        return .init(bytes: output as Data, ink: ink)
    }

    /// Geometry comes from text selection, not paint. Allow bounded presentation
    /// scaling around the existing 11pt typography (including ordinary 12pt
    /// notes); the independent font's shape is never fitted to candidate pixels.
    /// Return selection plus expected ink so the caller also rejects overlapping
    /// or out-of-order paint footprints, including overhanging glyph outlines.
    private static func notesPaint(_ saved: CGPDFPage, bounds: CGRect, reference: CGPDFPage,
                                   referenceBounds: CGRect, ink: CGRect, media: CGRect) throws -> CGRect {
        guard notesRect(referenceBounds) else { throw failed() }
        let sx = bounds.width / referenceBounds.width, sy = bounds.height / referenceBounds.height
        guard (0.9...1.2).contains(sx), (0.9...1.2).contains(sy),
              abs(sx - sy) <= 0.1 * max(sx, sy) else { throw failed() }
        let transform = CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
            tx: bounds.minX - referenceBounds.minX * sx, ty: bounds.minY - referenceBounds.minY * sy)
        let expectedInk = ink.applying(transform)
        guard notesRect(expectedInk), media.contains(expectedInk) else { throw failed() }
        let region = bounds.union(expectedInk).insetBy(dx: -1, dy: -1).integral.intersection(media)
        guard notesRect(region), region.width <= 524, region.height <= 68 else { throw failed() }
        let actual = try notesRaster(saved, region: region, transform: .identity)
        let expected = try notesRaster(reference, region: region, transform: transform)
        try notesCoverage(expected, actual, width: Int(region.width) * 2, height: Int(region.height) * 2)
        try notesCoverage(actual, expected, width: Int(region.width) * 2, height: Int(region.height) * 2)
        return bounds.union(expectedInk)
    }

    private static func notesRaster(_ page: CGPDFPage, region: CGRect, transform: CGAffineTransform) throws -> Data {
        try Task.checkCancellation()
        let width = Int(region.width) * 2, height = Int(region.height) * 2
        guard width > 0, height > 0, width <= 1048, height <= 136,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failed() }
        context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: 2, y: 2); context.translateBy(x: -region.minX, y: -region.minY)
        // Compare solid glyph coverage, not renderer-specific subpixel edge
        // blending between embedded and built-in versions of the same face.
        context.setAllowsAntialiasing(false)
        context.setShouldAntialias(false)
        context.concatenate(transform); context.drawPDFPage(page)
        try Task.checkCancellation()
        guard let data = context.data else { throw failed() }
        return Data(bytes: data, count: width * height * 4)
    }

    /// Finite appearance proof, NOT font identity or universal PDF readability:
    /// at 2 pixels/point, EVERY pixel with any RGB contrast >32 from white must
    /// have a counterpart within a 2-pixel Chebyshev radius (1pt), with all RGB
    /// channels within 32. Require this in BOTH directions, with nonempty ink;
    /// there is no aggregate coverage percentage or one-pixel acceptance gate.
    /// Subthreshold paint and differences within these bounds are not proven.
    /// Only these line regions are compared, not arbitrary paint elsewhere.
    private static func notesCoverage(_ source: Data, _ target: Data, width: Int, height: Int) throws {
        guard source.count == width * height * 4, target.count == source.count else { throw failed() }
        try source.withUnsafeBytes { sourceBytes in
            try target.withUnsafeBytes { targetBytes in
                let a = sourceBytes.bindMemory(to: UInt8.self), b = targetBytes.bindMemory(to: UInt8.self)
                var hasInk = false
                for y in 0..<height {
                    try Task.checkCancellation()
                    for x in 0..<width {
                        let i = (y * width + x) * 4
                        if min(a[i], min(a[i + 1], a[i + 2])) >= 223 { continue }
                        hasInk = true
                        var matched = false
                        for row in max(0, y - 2)...min(height - 1, y + 2) {
                            for column in max(0, x - 2)...min(width - 1, x + 2) {
                                let j = (row * width + column) * 4
                                if min(b[j], min(b[j + 1], b[j + 2])) < 223,
                                   abs(Int(a[i]) - Int(b[j])) <= 32,
                                   abs(Int(a[i + 1]) - Int(b[j + 1])) <= 32,
                                   abs(Int(a[i + 2]) - Int(b[j + 2])) <= 32 { matched = true; break }
                            }
                            if matched { break }
                        }
                        guard matched else { throw failed() }
                    }
                }
                guard hasInk else { throw failed() }
            }
        }
    }
}
