import CoreGraphics
import Darwin
import Foundation
import PDFKit

/// Minted only by this file's scheduler dispatch, never by a caller or wire value.
nonisolated struct ReaderMoveReservation: Sendable {
    let operationID: UUID
    fileprivate init(_ operationID: UUID) { self.operationID = operationID }
}

/// Selected immutable reader revisions and app-only new-copy publication.
/// The signed worker owns the independent outline/conservation gate.
/// One instance must be shared by all reader documents with the canonical store.
@MainActor final class ReaderDocumentService {
    nonisolated enum ResultValue: Sendable {
        case session(DocumentSession), query(ReaderQueryResult), bookmarks([ReaderBookmark]), closed
        case presentation(ReaderPresentationSnapshot), render(ReaderRenderPage), editor(EditorServiceResult)
        case reviewComments(ReviewCommentListResult), reviewExport(OutputPublicationReceipt)
        case reviewCommitted(ReviewCommitResult)
        case forms(FormsResult)
        case protectionCopy(OutputPublicationReceipt)
        case sanitizedCopy(OutputPublicationReceipt, SanitizationScopeReport)
        case redactionReview(SanitizedRasterManifest), redactionCopy(OutputPublicationReceipt)
        case moved(MultiDocumentMoveResult)
        case pages(PagesHostResult), comparison(CompareResult)
        case conversion(ConversionResult), created(CreateResult), ocr(OCRResult)
        case t101Export(ConversionCoordinator.Progress), t101Capabilities(OCRCoordinator.Capabilities), t101OCR(OCRCoordinator.Progress)
        case compressionPreview(CompressionCoordinator.Prepared)
    }
    nonisolated enum Input: Sendable {
        case open(FileAccessSelection, EphemeralPDFCredential?), query, bookmarks, bookmark
        case save(FileAccessSelection), history(Bool), close
        case presentation(Bool), render(ReaderRenderRequest), editor(EditorServiceInput)
        case review(ReviewCommand, [SelectedAttachmentResource])
        case forms(FormsAction)
        case protectionApply(ProtectionApplyInput)
        case rasterRedaction(RasterRedactionInput)
        case metadataSanitization(MetadataSanitizationInput)
        case reviewRead(ReviewCommand, FileAccessSelection?)
        case move(MultiDocumentMoveRequest)
        case pages(FileAccessSelection?), comparison
        case t101Export(ConversionCoordinator.Input), t101Capabilities, t101OCR(OCRCoordinator.Input)
        case compressionPreview(CompressionSettings)
    }
    nonisolated struct ProtectionApplyInput: Sendable {
        let request: OperationRequest
        let restrictions: ProtectionUsageRestrictions
        let user: EphemeralPDFCredential
        let owner: EphemeralPDFCredential
        let destination: FileAccessSelection

        fileprivate init(request: OperationRequest, restrictions: ProtectionUsageRestrictions,
                         user: EphemeralPDFCredential, owner: EphemeralPDFCredential, destination: FileAccessSelection) {
            self.request = request
            self.restrictions = restrictions
            self.user = user
            self.owner = owner
            self.destination = destination
        }

        var reservation: OperationRequest {
            OperationRequest(operationID: request.operationID, sessionID: request.sessionID,
                expectedRevisionID: request.expectedRevisionID, command: .reader(command: .describe),
                idempotencyKey: request.idempotencyKey)
        }
    }
    nonisolated struct RasterRedactionInput: Sendable {
        let request: OperationRequest
        let apply: Apply?

        nonisolated struct Apply: Sendable {
            let manifest: SanitizedRasterManifest
            let destination: FileAccessSelection
        }

        fileprivate init(request: OperationRequest, apply: Apply? = nil) {
            self.request = request
            self.apply = apply
        }

        var reservation: OperationRequest {
            OperationRequest(operationID: request.operationID, sessionID: request.sessionID,
                expectedRevisionID: request.expectedRevisionID, command: .reader(command: .describe),
                idempotencyKey: request.idempotencyKey)
        }
    }

    nonisolated struct MetadataSanitizationInput: Sendable {
        let request: OperationRequest
        let destination: FileAccessSelection

        fileprivate init(request: OperationRequest, destination: FileAccessSelection) {
            self.request = request
            self.destination = destination
        }

        var reservation: OperationRequest {
            OperationRequest(operationID: request.operationID, sessionID: request.sessionID,
                expectedRevisionID: request.expectedRevisionID, command: .reader(command: .describe),
                idempotencyKey: request.idempotencyKey)
        }
    }

    let store: SessionStore
    private let grants: FileGrantStore
    let client: DocumentWorkerClient
    let workspaceURL: URL
    private var scheduler: OperationScheduler<ResultValue>!
    private var inputs: [UUID: Input] = [:]
    // Only values inspected from actual bytes, indexed by exact revision/hash.
    nonisolated struct Metadata: Sendable {
        let binding: RevisionBinding
        let description: ReaderDocumentDescription
        let bookmarks: [ReaderBookmark]
    }
    var descriptions: [SessionID: [RevisionID: Metadata]] = [:]
    // Exact user selections only, process-local and released on close. No folder
    // authority, retained OS grants, credentials or persistent output journal.
    private var selections: [SessionID: (FileAccessSelection, FileAccessFingerprint)] = [:]
    private var closed: Set<SessionID> = []
    // One receipt per standalone closed session, bounded by retained metadata.
    // Preserve close-ticket idempotency without retaining scheduler payloads.
    private var completedCloseTickets: [UUID: SessionID] = [:]
    let exporter: ExportCoordinator
    let pdfCreation: PDFCreationCoordinator
    private var recovery: (UUID, Task<Void, any Error>)?
    /// At most one current-call receipt needing inspection/refresh. Never replay.
    private(set) var publicationRequiringInspection: ReaderPublishedOutput?
    private var viewStates: [SessionID: ReaderViewState] = [:]
    var cleanupUncertain = false
    private var cancelledBeforeAdmission: [UUID] = []

    #if DEBUG
    // Temporary T041 diagnosis. Fixed labels only: no path, document text,
    // exception detail or authority is recorded. Remove after parent capture.
    nonisolated enum ReviewBoundaryForQualification: String, Sendable {
        case idle, openEntered, metadataReservationEntered, metadataReservationPassed, sourceReadEntered, sourceReadPassed
        case ingressEntered, ingressPassed, workerInspectEntered, workerInspectReturned
        case bootstrapValidationEntered, bootstrapValidationPassed, storeImportEntered, storeImportPassed
        case bootstrapPassed, reviewEntered, reviewWorkerEntered, reviewWorkerReturned
    }
    private(set) var reviewBoundaryForQualification: ReviewBoundaryForQualification = .idle
    func recordReviewBoundaryForQualification(_ boundary: ReviewBoundaryForQualification) {
        reviewBoundaryForQualification = boundary
    }
    private var nextStageCleanup: (@Sendable (URL) async -> Void)?
    func observeNextStageCleanupForQualification(_ observer: @escaping @Sendable (URL) async -> Void) {
        nextStageCleanup = observer
    }
    /// Reuses the existing owned-cleanup barrier for T037 composition tests.
    /// No observer is installed by the app; normal release behavior is identical.
    func editorStageWillClean(_ url: URL) async {
        if let observer = nextStageCleanup { nextStageCleanup = nil; await observer(url) }
    }
    func operationIsQueuedForQualification(_ id: UUID) async -> Bool? {
        guard let snapshot = await scheduler.snapshot(for: id) else { return nil }
        return snapshot.result == nil && !snapshot.events.contains {
            if case .phaseStarted = $0.kind { return true }; return false
        }
    }
    #endif

    init(store: SessionStore, workspaceURL: URL, client: DocumentWorkerClient, grants: FileGrantStore = FileGrantStore(),
         ioObserver: any FileAccessIOObserver = FileAccessNoopIOObserver(),
         diagnostics: any OutputPublicationDiagnosticSink = ReaderPublicationDiagnostics()) throws {
        self.store = store; self.workspaceURL = workspaceURL; self.client = client; self.grants = grants
        let publisher = OutputPublisher(grants: grants, privateWorkspaceURL: workspaceURL,
            ioObserver: ioObserver, diagnostics: diagnostics)
        exporter = ExportCoordinator(publisher: publisher)
        pdfCreation = PDFCreationCoordinator(client: client, grants: grants, publisher: publisher,
            privateWorkspaceURL: workspaceURL, diagnostics: diagnostics)
        scheduler = try OperationScheduler { [weak self] request, reporter in
            guard let self else {
                return SchedulerCompletion(result: .failure(OperationError(code: .cancelled)), drain: .drained)
            }
            return await self.execute(request, reporter: reporter)
        }
    }

    func open(_ selection: FileAccessSelection, credential: EphemeralPDFCredential? = nil) async throws -> DocumentSession {
        #if DEBUG
        recordReviewBoundaryForQualification(.openEntered)
        #endif
        guard selection.role == .sourceRead, selection.bookmark.isEmpty else { throw OperationError(code: .permissionDenied) }
        let request = OperationRequest(operationID: UUID(), sessionID: SessionID(rawValue: UUID()),
            expectedRevisionID: RevisionID(rawValue: UUID()), command: .reader(command: .describe), idempotencyKey: UUID())
        guard case .session(let session) = try await perform(request, input: .open(selection, credential)) else {
            throw OperationError(code: .verificationFailed)
        }
        return session
    }

    func query(_ request: OperationRequest) async throws -> ReaderQueryResult {
        guard case .query(let value) = try await perform(request, input: .query) else {
            throw OperationError(code: .verificationFailed)
        }
        return value
    }

    func bookmarks(session: SessionID, revision: RevisionID) async throws -> [ReaderBookmark] {
        let request = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
            command: .reader(command: .describe), idempotencyKey: UUID())
        guard case .bookmarks(let values) = try await perform(request, input: .bookmarks) else {
            throw OperationError(code: .verificationFailed)
        }
        return values
    }

    func snapshot(session: SessionID) async throws -> DocumentSession {
        guard !closed.contains(session) else { throw OperationError(code: .revisionConflict) }
        return try await store.snapshot(sessionID: session)
    }

    /// Scheduled on this same service/store; returns bytes of the exact admitted
    /// immutable private revision, never a source URL or a second document owner.
    func presentationSnapshot(session: SessionID, revision: RevisionID, includePDFBytes: Bool = true) async throws -> ReaderPresentationSnapshot {
        let request = localRequest(session, revision, UUID())
        guard case .presentation(let value) = try await perform(request, input: .presentation(includePDFBytes)) else {
            throw OperationError(code: .verificationFailed)
        }
        // execute() has drained, but closing may have retired this tab meanwhile.
        let current = try await self.snapshot(session: session)
        guard !closed.contains(session), current.currentRevisionID == revision,
              current.revisions.contains(where: { $0.revisionID == revision && $0.contentHash == value.contentHash }) else {
            throw OperationError(code: .revisionConflict)
        }
        return value
    }

    private func loadPresentation(_ request: OperationRequest, includePDFBytes: Bool) async throws -> ReaderPresentationSnapshot {
        let session = try await current(request)
        guard session.lockState == .unlocked, !session.permissionSnapshot.locked else {
            throw OperationError(code: .passwordRequired)
        }
        guard !session.permissionSnapshot.encrypted else { throw OperationError(code: .unsupportedContent) }
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        var owner: FileHandle? = source.handle
        do {
            guard let known = metadata(session.sessionID, binding: source.source.revision),
                  known.description.manifest == source.revision.pageManifest else {
                throw OperationError(code: .recoveryRequired)
            }
            let read: ReaderRevisionIO.PresentationRead?
            if includePDFBytes { read = try await ReaderRevisionIO.presentationBytes(source) } else { read = nil }
            try Task.checkCancellation()
            guard try await current(request) == session, !closed.contains(session.sessionID) else {
                throw OperationError(code: .revisionConflict)
            }
            let pages = zip(known.description.manifest.pageIDs, known.description.geometry).enumerated().map {
                ReaderPresentationPage(pageID: $0.element.0, ordinal: $0.offset, geometry: $0.element.1)
            }
            let value = ReaderPresentationSnapshot(sessionID: session.sessionID, revisionID: request.expectedRevisionID,
                contentHash: source.source.revision.contentHash, pageManifest: source.revision.pageManifest,
                pages: pages, permissions: session.permissionSnapshot, readOnlyData: read?.bytes ?? Data(),
                measurements: read.map { [$0.measurement] } ?? [])
            try value.validate()
            owner = nil
            guard await close(source.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            // close() suspends: recheck after the last await before returning bytes.
            guard try await current(request) == session, !closed.contains(session.sessionID) else {
                throw OperationError(code: .revisionConflict)
            }
            return value
        } catch {
            if let owner, !(await close(owner)) { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            throw error
        }
    }

    /// Same scheduler and committed descriptor provider as queries/edits. Raster
    /// stage bytes never enter import/commit/publication or DocumentRevision.
    func renderPage(session: SessionID, revision: RevisionID, viewport: ReaderRenderRequest) async throws -> ReaderRenderPage {
        try viewport.validate()
        let request = localRequest(session, revision, UUID())
        return try await withTaskCancellationHandler {
            guard case .render(let value) = try await perform(request, input: .render(viewport)) else {
                throw OperationError(code: .verificationFailed)
            }
            try Task.checkCancellation()
            guard try await snapshot(session: session).currentRevisionID == revision else {
                throw OperationError(code: .revisionConflict)
            }
            return value
        } onCancel: {
            Task { @MainActor in await self.cancel(request.operationID) }
        }
    }

    private func renderCurrent(_ request: OperationRequest, render: ReaderRenderRequest,
                               reporter: SchedulerReporter) async throws -> ReaderRenderPage {
        let session = try await current(request)
        guard session.lockState == .unlocked, !session.permissionSnapshot.locked else { throw OperationError(code: .passwordRequired) }
        guard !session.permissionSnapshot.encrypted else { throw OperationError(code: .unsupportedContent) }
        guard session.pageIDs.contains(render.pageID) else { throw OperationError(code: .revisionConflict) }
        if render.includeText { try session.permissionSnapshot.authorize(.copy) }
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        var sourceOwner: FileHandle? = source.handle
        var stage: ReaderRevisionIO.Stage?
        do {
            guard let known = metadata(session.sessionID, binding: source.source.revision),
                  known.description.manifest == source.revision.pageManifest else { throw OperationError(code: .recoveryRequired) }
            try Task.checkCancellation()
            let root = workspaceURL
            let made = try await Task.detached { try ReaderRevisionIO.create(root: root) }.value
            stage = made
            try Task.checkCancellation()
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: request, sources: [source.source],
                stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: made.identity, byteLimit: Int64(render.byteCount)))
            var wire = FoundationStageRequest(transport: transport, manifest: source.revision.pageManifest, phase: .readerRender)
            wire.readerRender = render
            _ = await reporter.report(.phaseStarted(.worker))
            let reply = try await client.execute(wire, credential: nil, sources: [source.handle], stages: [made.handle])
            try reply.validate(for: wire)
            if let error = reply.error { throw error }
            guard let result = reply.readerRender, let receipt = reply.stage, let inspection = reply.inspection,
                  inspection.permissions == session.permissionSnapshot, client.foundationDrained else {
                throw OperationError(code: .verificationFailed)
            }
            _ = await reporter.report(.phaseStarted(.validation))
            let read = try await ReaderRevisionIO.rasterBytes(source, stage: made, receipt: receipt)
            try Task.checkCancellation()
            guard try await current(request) == session else { throw OperationError(code: .revisionConflict) }
            sourceOwner = nil
            guard await close(source.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            stage = nil
            guard await Task.detached(operation: { ReaderRevisionIO.cleanup(made) }).value else {
                cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
            }
            try Task.checkCancellation()
            guard try await current(request) == session else { throw OperationError(code: .revisionConflict) }
            return ReaderRenderPage(result: result, rgba: read.bytes, measurements: [read.measurement,
                ReaderPresentationMeasurement(phase: .decode, duration: .seconds(result.workerSeconds),
                    onMainActor: false, onMainThread: result.workerOnMainThread)])
        } catch {
            var clean = true
            if let sourceOwner { clean = await close(sourceOwner) && clean }
            if let stage { clean = await Task.detached { ReaderRevisionIO.cleanup(stage) }.value && clean }
            if !clean || (error as? OperationError)?.code == .recoveryRequired {
                cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
            }
            throw error
        }
    }

    func bookmark(_ request: OperationRequest) async throws -> DocumentSession {
        guard case .session(let value) = try await perform(request, input: .bookmark) else {
            throw OperationError(code: .verificationFailed)
        }
        return value
    }

    func saveCopy(session: SessionID, revision: RevisionID, selection: FileAccessSelection,
                  operationID: UUID) async throws -> DocumentSession {
        guard case .session(let value) = try await perform(localRequest(session, revision, operationID), input: .save(selection)) else {
            throw OperationError(code: .verificationFailed)
        }
        return value
    }

    func prepareRedaction(_ request: OperationRequest) async throws -> SanitizedRasterManifest {
        _ = try request.requireRedactPrepare()
        let input = RasterRedactionInput(request: request)
        guard case .redactionReview(let manifest) = try await perform(input.reservation, input: .rasterRedaction(input)) else {
            throw OperationError(code: .verificationFailed)
        }
        return manifest
    }

    func applyRedactionAndSaveCopy(_ request: OperationRequest, manifest: SanitizedRasterManifest,
                                   destination: FileAccessSelection) async throws -> OutputPublicationReceipt {
        _ = try request.requireRedactApply()
        guard destination.role == .outputWrite, destination.bookmark.isEmpty, destination.selectedURL != nil else {
            throw OperationError(code: .permissionDenied)
        }
        let input = RasterRedactionInput(request: request, apply: .init(manifest: manifest, destination: destination))
        guard case .redactionCopy(let receipt) = try await perform(input.reservation, input: .rasterRedaction(input)) else {
            throw OperationError(code: .verificationFailed)
        }
        return receipt
    }

    func sanitizeAndSaveCopy(_ request: OperationRequest,
                             destination: FileAccessSelection) async throws
        -> (receipt: OutputPublicationReceipt, scope: SanitizationScopeReport) {
        try request.requireMetadataSanitization()
        guard destination.role == .outputWrite, destination.bookmark.isEmpty, destination.selectedURL != nil else {
            throw OperationError(code: .permissionDenied)
        }
        let input = MetadataSanitizationInput(request: request, destination: destination)
        guard case .sanitizedCopy(let receipt, let scope) = try await perform(input.reservation,
            input: .metadataSanitization(input)) else {
            throw OperationError(code: .verificationFailed)
        }
        return (receipt, scope)
    }

    func applyProtectionAndSaveCopy(_ request: OperationRequest, user: EphemeralPDFCredential,
                                    owner: EphemeralPDFCredential,
                                    destination: FileAccessSelection) async throws -> OutputPublicationReceipt {
        guard request.consentReceipt == nil, request.outputIntent == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        let restrictions = try request.requireProtectionApply()
        try restrictions.requireRepresentableApplyRights()
        guard destination.role == .outputWrite, destination.bookmark.isEmpty, destination.selectedURL != nil else {
            throw OperationError(code: .permissionDenied)
        }
        let input = ProtectionApplyInput(request: request, restrictions: restrictions, user: user, owner: owner,
            destination: destination)
        // The ephemeral scheduler wait forwards caller cancellation to the
        // admitted reservation and still waits for its terminal outcome.
        guard case .protectionCopy(let receipt) = try await perform(input.reservation, input: .protectionApply(input)) else {
            throw OperationError(code: .verificationFailed)
        }
        return receipt
    }

    /// Dedicated T050 operation. Legacy page inputs remain refused. Both worker
    /// stages, the paired commit, publication and cleanup share this scheduler.
    func movePages(_ move: MultiDocumentMoveRequest) async throws -> MultiDocumentMoveResult {
        try await withTaskCancellationHandler {
            guard case .moved(let result) = try await perform(move.operation, input: .move(move)) else {
                throw OperationError(code: .verificationFailed)
            }
            return result
        } onCancel: {
            Task { @MainActor in await self.cancel(move.operationID) }
        }
    }

    #if DEBUG
    private var moveObserver: (@MainActor (MoveQualificationPoint) async throws -> Void)?
    func observeMoveForQualification(_ observer: @escaping @MainActor (MoveQualificationPoint) async throws -> Void) {
        moveObserver = observer
    }
    func observeMoveBoundary(_ point: MoveQualificationPoint) async throws { try await moveObserver?(point) }
    #endif

    func undo(session: SessionID, revision: RevisionID, redo: Bool, operationID: UUID) async throws -> DocumentSession {
        guard case .session(let value) = try await perform(localRequest(session, revision, operationID), input: .history(redo)) else {
            throw OperationError(code: .verificationFailed)
        }
        return value
    }

    func close(session: SessionID, operationID: UUID) async throws {
        guard !cancelledBeforeAdmission.contains(operationID) else { throw OperationError(code: .cancelled) }
        try Task.checkCancellation()
        let value = try await store.snapshot(sessionID: session)
        guard let revision = value.currentRevisionID else { throw OperationError(code: .revisionConflict) }
        if let completed = completedCloseTickets[operationID] {
            guard completed == session else { throw OperationError(code: .resourceLimit) }
            try Task.checkCancellation()
            return
        }
        // A stopped scheduler has no executing pipeline. Closing this document
        // releases only its host selection, never asserts native recovery.
        if await scheduler.state() == .recoveryRequired {
            try Task.checkCancellation()
            retire(session); return
        }
        if let earlier = await scheduler.snapshot(for: operationID) {
            // Save-new-copy then close is one model ticket. Its completed save
            // already drained; do not resubmit that UUID as another worker job.
            guard earlier.result != nil, earlier.request.sessionID == session else { throw OperationError(code: .resourceLimit) }
            try Task.checkCancellation()
            retire(session); return
        }
        _ = try await perform(localRequest(session, revision, operationID), input: .close)
        completedCloseTickets[operationID] = session
    }

    func cancel(_ operationID: UUID) async {
        if !cancelledBeforeAdmission.contains(operationID) {
            if cancelledBeforeAdmission.count == 128 { cancelledBeforeAdmission.removeFirst() }
            cancelledBeforeAdmission.append(operationID)
        }
        if recovery?.0 == operationID { recovery?.1.cancel() }
        await scheduler.cancel(operationID)
    }

    /// Explicit action only; retire queued requests without replay. The recovery
    /// task carries the model's exact ticket, never an ambient current UUID.
    func recover(operationID: UUID) async throws {
        guard !cleanupUncertain else { throw OperationError(code: .recoveryRequired) }
        guard recovery == nil else { throw OperationError(code: .resourceLimit) }
        guard !cancelledBeforeAdmission.contains(operationID) else { throw OperationError(code: .cancelled) }
        try Task.checkCancellation()
        let scheduler = scheduler!, client = client
        let task = Task {
            try await scheduler.recoverAfterUserAction { try await client.recover() }
        }
        recovery = (operationID, task)
        defer { recovery = nil }
        try await withTaskCancellationHandler { try await task.value }
            onCancel: { task.cancel() }
    }

    /// Owner teardown waits for actual owned jobs/cleanup before removing root.
    func finish() async throws {
        let drained = await scheduler.close()
        if let task = recovery?.1 { _ = try? await task.value }
        client.close()
        guard drained, !cleanupUncertain else { throw OperationError(code: .recoveryRequired) }
        selections.removeAll()
    }

    func localRequest(_ session: SessionID, _ revision: RevisionID, _ id: UUID) -> OperationRequest {
        OperationRequest(operationID: id, sessionID: session, expectedRevisionID: revision,
            command: .reader(command: .describe), idempotencyKey: UUID())
    }
    private func retire(_ session: SessionID) {
        selections.removeValue(forKey: session); viewStates.removeValue(forKey: session)
        if descriptions[session] != nil { closed.insert(session) }
        // Retain bounded private history for audit, never as authority for a
        // later selected-source open. Active sessions still deduplicate normally.
    }

    func perform(_ request: OperationRequest, input: Input) async throws -> ResultValue {
        let protection: ProtectCommand?
        if case .protect(let command) = request.command, case .save = input {
            protection = command
        } else {
            try request.command.requireImplementedSecurityExecution()
            protection = nil
        }
        try request.command.requireImplementedExecution()
        guard !Task.isCancelled else { throw OperationError(code: .cancelled) }
        guard !cleanupUncertain else { throw OperationError(code: .recoveryRequired) }
        guard completedCloseTickets[request.operationID] == nil else { throw OperationError(code: .revisionConflict) }
        guard inputs.count < 8, inputs[request.operationID] == nil else { throw OperationError(code: .resourceLimit) }
        guard !cancelledBeforeAdmission.contains(request.operationID) else { throw OperationError(code: .cancelled) }
        try request.command.requireImplementedFormsExecution(allowsSelectiveFlatten: true)
        if let protection {
            try await refuseLegacyProtection(request, action: protection.command)
        }
        inputs[request.operationID] = input
        defer { inputs.removeValue(forKey: request.operationID) }
        try await scheduler.submit(request)
        if cancelledBeforeAdmission.contains(request.operationID) { await scheduler.cancel(request.operationID) }
        switch input {
        case .pages, .comparison:
            return try await scheduler.takeEphemeralPagesValue(for: request).get()
        case .move:
            return try await scheduler.takeEphemeralMoveValue(for: request).get()
        case .open, .presentation, .bookmarks, .render, .close, .editor, .forms, .protectionApply, .rasterRedaction, .metadataSanitization, .review, .reviewRead,
             .t101Export, .t101Capabilities, .t101OCR, .compressionPreview:
            // These values belong to this call/session, not scheduler history.
            // Keep save results retained for close-after-save's same model ticket.
            return try await scheduler.takeEphemeralReaderValue(for: request.operationID).get()
        case .query, .bookmark, .save, .history:
            return try await scheduler.value(for: request.operationID).get()
        }
    }

    private func refuseLegacyProtection(_ request: OperationRequest, action: ProtectionAction) async throws -> Never {
        try request.validate()
        switch await scheduler.state() {
        case .closed: throw OperationError(code: .cancelled)
        case .recoveryRequired, .recovering: throw OperationError(code: .recoveryRequired)
        case .ready, .running: break
        }
        let session = try await snapshot(session: request.sessionID)
        guard !Task.isCancelled, !cancelledBeforeAdmission.contains(request.operationID) else {
            throw OperationError(code: .cancelled)
        }
        guard !cleanupUncertain else { throw OperationError(code: .recoveryRequired) }
        guard !closed.contains(request.sessionID), session.currentRevisionID == request.expectedRevisionID else {
            throw OperationError(code: .revisionConflict)
        }
        let permissions = session.permissionSnapshot
        switch action {
        case .apply:
            try permissions.authorize(.edit)
        case .remove:
            guard permissions.encrypted || permissions.locked else { throw OperationError(code: .unsupportedContent) }
            try permissions.authorize(.removeProtection)
        }
        // Legacy Save carries no operation-scoped protection credential.
        throw OperationError(code: .passwordRequired)
    }

    private func execute(_ request: OperationRequest, reporter: SchedulerReporter) async -> SchedulerCompletion<ResultValue> {
        do {
            try request.command.requireImplementedSecurityExecution()
            try request.validate()
            try request.command.requireImplementedExecution()
            guard let input = inputs[request.operationID] else { throw OperationError(code: .revisionConflict) }
            // Only the dedicated, exactly bound T050 input admits a move.
            switch request.command {
            case .pages(let command):
                if case .move = command {
                    guard case .move(let move) = input, move.operation == request else { throw OperationError(code: .unsupportedContent) }
                } else {
                    guard case .pages = input else { throw OperationError(code: .unsupportedContent) }
                }
            case .compare:
                guard case .comparison = input else { throw OperationError(code: .unsupportedContent) }
            default: break
            }
            if case .move(let move) = input, move.operation != request { throw OperationError(code: .revisionConflict) }
            _ = await reporter.report(.phaseStarted(.preflight))
            let result: ResultValue
            switch input {
            case .open(let selection, let credential): result = .session(try await importSelected(selection, request: request, credential: credential, reporter: reporter))
            case .query: result = .query(try await readCurrent(request, reporter: reporter).0)
            case .presentation(let includePDFBytes): result = .presentation(try await loadPresentation(request, includePDFBytes: includePDFBytes))
            case .render(let render): result = .render(try await renderCurrent(request, render: render, reporter: reporter))
            case .t101Export(let input): result = .t101Export(try await executeT101Export(request, input: input, reporter: reporter))
            case .t101Capabilities: result = .t101Capabilities(try await executeT101Capabilities(request, reporter: reporter))
            case .t101OCR(let input): result = .t101OCR(try await executeT101OCR(request, input: input, reporter: reporter))
            case .compressionPreview(let settings):
                result = .compressionPreview(try await prepareCompression(request, settings: settings, reporter: reporter))
            case .editor(let input): result = .editor(try await executeEditor(request, input: input, reporter: reporter))
            case .forms(let action): result = .forms(try await executeForms(request, action: action, reporter: reporter))
            case .protectionApply(let apply):
                guard apply.reservation == request else { throw OperationError(code: .revisionConflict) }
                result = .protectionCopy(try await publishProtectedCopy(request, apply: apply, reporter: reporter))
            case .rasterRedaction(let redaction):
                guard redaction.reservation == request else { throw OperationError(code: .revisionConflict) }
                result = try await executeRasterRedaction(request, input: redaction, reporter: reporter)
            case .metadataSanitization(let input):
                guard input.reservation == request else { throw OperationError(code: .revisionConflict) }
                result = try await executeMetadataSanitization(request, input: input, reporter: reporter)
            case .review(let command, let resources): result = .reviewCommitted(try await executeReview(request, command: command, resources: resources, reporter: reporter))
            case .reviewRead(let command, let selection): result = try await executeReviewRead(request, command: command, selection: selection, reporter: reporter)
            case .move(let move):
                #if DEBUG
                defer { moveObserver = nil }
                #endif
                result = .moved(try await MultiDocumentMoveCoordinator(reader: self).execute(move,
                    reservation: ReaderMoveReservation(request.operationID), reporter: reporter))
            case .pages(let selection): result = .pages(try await executePages(request, selection: selection, reporter: reporter))
            case .comparison: result = .comparison(try await executeComparison(request, reporter: reporter))
            case .bookmarks: result = .bookmarks(try await inspectCurrent(request, reporter: reporter))
            case .bookmark: result = .session(try await mutateBookmark(request, reporter: reporter))
            case .save(let selection): result = .session(try await publishCurrent(request, selection: selection, reporter: reporter))
            case .history(let redo): result = .session(try await moveHistory(request, redo: redo, reporter: reporter))
            case .close:
                _ = try await current(request)
                try Task.checkCancellation()
                retire(request.sessionID); result = .closed
            }
            let outputNeedsInspection: Bool
            switch result {
            case .t101Export(.finished(let value)): outputNeedsInspection = value.failure == .recoveryRequired
            case .pages(let value): outputNeedsInspection = value.failure?.code == .recoveryRequired
            case .moved(let value):
                outputNeedsInspection = value.postCommitFailure?.code == .recoveryRequired ||
                    value.publications.contains { $0.failure?.code == .recoveryRequired }
            default: outputNeedsInspection = false
            }
            return SchedulerCompletion(result: .success(result),
                drain: client.foundationDrained && !cleanupUncertain && !outputNeedsInspection ? .drained : .recoveryRequired)
        } catch {
            let failure = (error as? OperationError) ?? OperationError(code: error is CancellationError ? .cancelled : .verificationFailed)
            return SchedulerCompletion(result: .failure(failure), drain: client.foundationDrained && !cleanupUncertain ? .drained : .recoveryRequired)
        }
    }

    private func importSelected(_ selection: FileAccessSelection, request: OperationRequest,
                                credential: EphemeralPDFCredential?, reporter: SchedulerReporter) async throws -> DocumentSession {
        #if DEBUG
        recordReviewBoundaryForQualification(.metadataReservationEntered)
        #endif
        try reserveMetadata()
        #if DEBUG
        recordReviewBoundaryForQualification(.metadataReservationPassed)
        recordReviewBoundaryForQualification(.sourceReadEntered)
        #endif
        let selected = try await grants.readSnapshot(for: selection, operationID: request.operationID)
        #if DEBUG
        recordReviewBoundaryForQualification(.sourceReadPassed)
        #endif
        guard !selected.bytes.isEmpty else { throw OperationError(code: .invalidPDF) }
        guard selected.bytes.count <= WorkerTransportCodec.maximumInputBytes else { throw OperationError(code: .resourceLimit) }
        let root = workspaceURL
        let ingress: ReaderImportIO.Ingress
        #if DEBUG
        recordReviewBoundaryForQualification(.ingressEntered)
        #endif
        do { ingress = try await Task.detached { try ReaderImportIO.prepare(selected.bytes, root: root, request: request) }.value }
        catch { if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }; throw error }
        #if DEBUG
        recordReviewBoundaryForQualification(.ingressPassed)
        #endif
        do {
            _ = await reporter.report(.phaseStarted(.worker))
            let wire = FoundationStageRequest(transport: ingress.transport, manifest: PageManifest(pageIDs: []), phase: .readerInspect)
            #if DEBUG
            recordReviewBoundaryForQualification(.workerInspectEntered)
            #endif
            let reply = try await client.execute(wire, credential: credential, sources: [ingress.handle], stages: [])
            #if DEBUG
            recordReviewBoundaryForQualification(.workerInspectReturned)
            #endif
            if let error = reply.error { throw error }
            try reply.validate(for: wire)
            guard let description = reply.readerDescription, let inspected = reply.inspection,
                  let bookmarks = reply.readerBookmarks else { throw OperationError(code: .verificationFailed) }
            _ = await reporter.report(.phaseStarted(.validation))
            #if DEBUG
            recordReviewBoundaryForQualification(.bootstrapValidationEntered)
            #endif
            try await Task.detached { try ReaderImportIO.verify(ingress, expected: selected.bytes, description: description, bookmarks: bookmarks, credential: credential) }.value
            #if DEBUG
            recordReviewBoundaryForQualification(.bootstrapValidationPassed)
            #endif
            try Task.checkCancellation()
            let sourceNow = try await grants.readSnapshot(for: selection, operationID: request.operationID)
            guard sourceNow.fingerprint == selected.fingerprint else { throw OperationError(code: .sourceChanged) }
            try Task.checkCancellation()
            let revision = DocumentRevision(schemaVersion: 1, revisionID: request.expectedRevisionID, parentRevisionID: nil,
                contentHash: selected.fingerprint.sha256,
                privateRelativePath: PrivateRelativePath(rawValue: "snapshots/" + request.expectedRevisionID.rawValue.uuidString.lowercased() + ".pdf"),
                byteCount: Int64(selected.bytes.count), pageManifest: description.manifest, createdAt: Date(),
                triggeringOperationID: request.operationID, verificationState: .verified)
            let session = DocumentSession(schemaVersion: 1, sessionID: request.sessionID, sourceState: .source,
                sourceGrantID: selection.id, sourceIdentity: try selected.sourceIdentity, importedRevisionID: revision.revisionID,
                currentRevisionID: revision.revisionID, savedOutputRevisionID: nil, revisions: [revision],
                pageIDs: description.manifest.pageIDs, titleForUI: selection.selectedURL?.lastPathComponent ?? "PDF",
                dirty: false, lockState: .unlocked, permissionSnapshot: inspected.permissions, recoveryState: .none)
            try await Task.detached { try ingress.file.validate(ingress.handle) }.value
            #if DEBUG
            recordReviewBoundaryForQualification(.storeImportEntered)
            #endif
            let imported = try await store.importSnapshot(session: session, snapshotFile: ingress.path,
                closedReaderSessions: closed)
            #if DEBUG
            recordReviewBoundaryForQualification(.storeImportPassed)
            #endif
            try await Task.detached { try ingress.file.validate(ingress.handle) }.value
            // Duplicate-source import may return an existing session with different IDs.
            selections[imported.sessionID] = (selection, selected.fingerprint)
            if imported.sessionID == session.sessionID {
                descriptions[imported.sessionID] = [revision.revisionID: Metadata(
                    binding: RevisionBinding(revisionID: revision.revisionID, contentHash: revision.contentHash),
                    description: description, bookmarks: bookmarks)]
            }
            guard await Task.detached(operation: { ReaderImportIO.cleanup(ingress) }).value else {
                cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
            }
            #if DEBUG
            recordReviewBoundaryForQualification(.bootstrapPassed)
            #endif
            return imported
        } catch {
            // The success-cleanup failure has already consumed the sole close attempt.
            if !cleanupUncertain {
                let clean = await Task.detached { ReaderImportIO.cleanup(ingress) }.value
                if !clean { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            }
            throw error
        }
    }

    func current(_ request: OperationRequest) async throws -> DocumentSession {
        try request.command.requireImplementedSecurityExecution()
        let session = try await snapshot(session: request.sessionID)
        guard session.currentRevisionID == request.expectedRevisionID else { throw OperationError(code: .revisionConflict) }
        try request.command.requireImplementedFormsExecution(allowsSelectiveFlatten: true)
        return session
    }

    private func readCurrent(_ request: OperationRequest, reporter: SchedulerReporter) async throws -> (ReaderQueryResult, DocumentSession) {
        let session = try await current(request)
        guard case .reader(let command) = request.command else { throw OperationError(code: .unsupportedContent) }
        if case .view(let state) = command {
            try Task.checkCancellation()
            guard try await current(request) == session else { throw OperationError(code: .revisionConflict) }
            viewStates[session.sessionID] = state
            return (ReaderQueryResult(resultSetID: UUID(), sessionID: session.sessionID,
                revisionID: request.expectedRevisionID, matches: [], anchor: nil, view: state), session)
        }
        let result = try await inspectOrQuery(request, phase: .readerQuery, reporter: reporter)
        guard let query = result.readerQuery else { throw OperationError(code: .verificationFailed) }
        var view = viewStates[session.sessionID] ?? query.view
        if query.anchor?.kind == .fit {
            view = ReaderViewState(display: view.display, zoom: view.zoom, fit: .page, appearance: view.appearance)
            viewStates[session.sessionID] = view
        }
        return (ReaderQueryResult(resultSetID: query.resultSetID, sessionID: query.sessionID, revisionID: query.revisionID,
            matches: query.matches, anchor: query.anchor, view: view), session)
    }

    private func inspectCurrent(_ request: OperationRequest, reporter: SchedulerReporter) async throws -> [ReaderBookmark] {
        let reply = try await inspectOrQuery(request, phase: .readerInspect, reporter: reporter)
        guard let bookmarks = reply.readerBookmarks else { throw OperationError(code: .verificationFailed) }
        return bookmarks
    }

    private func inspectOrQuery(_ request: OperationRequest, phase: FoundationStagePhase, reporter: SchedulerReporter) async throws -> FoundationStageReply {
        let session = try await current(request)
        let snapshot = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        var owner: FileHandle? = snapshot.handle
        do {
            let binding = snapshot.source.revision
            let known = metadata(session.sessionID, binding: binding)?.bookmarks
            guard known != nil else { throw OperationError(code: .recoveryRequired) }
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: request, sources: [snapshot.source],
                stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: snapshot.source.identity.resourceIdentifier,
                    byteLimit: WorkerTransportCodec.maximumStageBytes))
            let wire = FoundationStageRequest(transport: transport, manifest: snapshot.revision.pageManifest,
                phase: phase, readerBookmarks: known)
            _ = await reporter.report(.phaseStarted(.worker))
            let reply = try await client.execute(wire, credential: nil, sources: [snapshot.handle], stages: [])
            if let error = reply.error { throw error }
            _ = await reporter.report(.phaseStarted(.validation))
            try reply.validate(for: wire)
            try await Task.detached {
                let data = try FoundationStageHostIO.read(snapshot.handle, limit: snapshot.source.byteCount)
                guard FoundationStageHostIO.hash(data) == snapshot.source.revision.contentHash else { throw OperationError(code: .sourceChanged) }
                if let description = reply.readerDescription, let bookmarks = reply.readerBookmarks {
                    try ReaderImportIO.verifyBytes(data, description: description, bookmarks: bookmarks, credential: nil)
                }
            }.value
            try Task.checkCancellation()
            guard try await current(request) == session else { throw OperationError(code: .revisionConflict) }
            if let description = reply.readerDescription, let bookmarks = reply.readerBookmarks {
                if let known, known != bookmarks { throw OperationError(code: .verificationFailed) }
                try reserveMetadata(unlessPresent: metadata(session.sessionID, binding: binding))
                descriptions[session.sessionID, default: [:]][binding.revisionID] = Metadata(
                    binding: binding, description: description, bookmarks: bookmarks)
            }
            owner = nil
            guard await close(snapshot.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            return reply
        } catch {
            if let owner, !(await close(owner)) { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            throw error
        }
    }

    func metadata(_ session: SessionID, binding: RevisionBinding) -> Metadata? {
        descriptions[session]?[binding.revisionID].flatMap { $0.binding == binding ? $0 : nil }
    }

    func reserveMetadata(unlessPresent value: Metadata? = nil, count: Int = 1) throws {
        if value != nil { return }
        let all = descriptions.values.flatMap { $0.values }
        guard (1...2).contains(count), all.count <= 1_024 - count,
              all.reduce(0, { $0 + $1.bookmarks.count }) <= 65_536 - 1_024 * count,
              all.reduce(0, { $0 + $1.description.geometry.count }) <= 100_000 - 1_000 * count,
              descriptions.count < 256 else { throw OperationError(code: .resourceLimit) }
    }

    func selectedSource(_ session: DocumentSession, operationID: UUID) async throws
        -> (FileAccessSelection, FileAccessFingerprint) {
        guard let selected = selections[session.sessionID] else { throw OperationError(code: .accessRevoked) }
        let observed = try await grants.readSnapshot(for: selected.0, operationID: operationID)
        guard observed.fingerprint == selected.1, try observed.sourceIdentity == session.sourceIdentity else {
            throw OperationError(code: .sourceChanged)
        }
        return selected
    }

    private func mutateBookmark(_ request: OperationRequest, reporter: SchedulerReporter) async throws -> DocumentSession {
        guard case .reader(let command) = request.command else { throw OperationError(code: .unsupportedContent) }
        switch command {
        case .addBookmark, .renameBookmark, .removeBookmark: break
        default: throw OperationError(code: .unsupportedContent)
        }
        let session = try await current(request)
        _ = try await selectedSource(session, operationID: request.operationID)
        try session.permissionSnapshot.authorize(.edit)
        try reserveMetadata()
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        var sourceOwner: FileHandle? = source.handle
        var stage: ReaderRevisionIO.Stage?
        do {
            guard let before = metadata(session.sessionID, binding: source.source.revision) else {
                throw OperationError(code: .recoveryRequired)
            }
            let root = workspaceURL
            let made: ReaderRevisionIO.Stage
            do { made = try await Task.detached { try ReaderRevisionIO.create(root: root) }.value }
            catch { if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }; throw error }
            stage = made
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: request, sources: [source.source],
                stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: made.identity,
                    byteLimit: WorkerTransportCodec.maximumStageBytes))
            let wire = FoundationStageRequest(transport: transport, manifest: source.revision.pageManifest,
                phase: .readerBookmark, readerBookmarks: before.bookmarks)
            _ = await reporter.report(.phaseStarted(.worker))
            // Actual edit/signature preflight and exact outline/unselected-object
            // conservation gate execute in the signed worker before this receipt.
            let reply = try await client.execute(wire, credential: nil, sources: [source.handle], stages: [made.handle])
            try reply.validate(for: wire)
            if let error = reply.error { throw error }
            guard let receipt = reply.stage, let after = reply.readerBookmarks, let inspection = reply.inspection,
                  client.foundationDrained else { throw OperationError(code: .verificationFailed) }
            try PermissionAuthorizer.authorize(.edit, request: request, source: source.source, inspection: inspection.policy)
            _ = await reporter.report(.phaseStarted(.validation))
            try await Task.detached {
                try made.file.validate(made.handle)
                let original = try FoundationStageHostIO.read(source.handle, limit: source.revision.byteCount)
                let bytes = try FoundationStageHostIO.read(made.handle, limit: receipt.byteCount)
                guard FoundationStageHostIO.hash(original) == source.revision.contentHash,
                      FoundationStageHostIO.hash(bytes) == receipt.contentHash else {
                    throw OperationError(code: .verificationFailed)
                }
                try ReaderWireAdmission.delta(request, before: before.bookmarks, after: after)
                try FoundationStageHostIO.compare(original, bytes, credential: nil, pages: source.revision.pageManifest.pageIDs.count)
                try ReaderRevisionIO.outlines(original, manifest: source.revision.pageManifest, expected: before.bookmarks)
                try ReaderRevisionIO.outlines(bytes, manifest: source.revision.pageManifest, expected: after)
                try made.file.validate(made.handle)
            }.value
            try Task.checkCancellation()
            _ = try await selectedSource(session, operationID: request.operationID)
            guard try await current(request) == session else { throw OperationError(code: .revisionConflict) }
            // No descriptor retry after close failure. The original stage stays
            // owned until store commit AND identity-checked cleanup have finished.
            sourceOwner = nil
            let sourceClosed = await close(source.handle)
            stage = made.withoutHandle()
            let stageClosed = await close(made.handle)
            guard sourceClosed, stageClosed else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            try Task.checkCancellation()
            let newID = RevisionID(rawValue: UUID())
            let revision = DocumentRevision(schemaVersion: 1, revisionID: newID, parentRevisionID: source.revision.revisionID,
                contentHash: receipt.contentHash,
                privateRelativePath: PrivateRelativePath(rawValue: "snapshots/" + newID.rawValue.uuidString.lowercased() + ".pdf"),
                byteCount: receipt.byteCount, pageManifest: source.revision.pageManifest, createdAt: Date(),
                triggeringOperationID: request.operationID, verificationState: .verified)
            // The real worker gate establishes all unselected conservation; host
            // independently binds bytes/metadata/outline delta before this commit.
            let delta = EditDelta(schemaVersion: 1, baseRevisionID: source.revision.revisionID, newRevisionID: newID,
                affectedPageIDs: [], affectedResourceIDs: [], undoRevisionID: source.revision.revisionID,
                preservationReport: PreservationReport(preserved: [.pageOrder, .text, .images, .annotations,
                    .forms, .links, .metadata, .permissions], lost: []), warnings: [])
            try await Task.detached { try made.file.validate() }.value
            let committed = try await store.commit(sessionID: session.sessionID, expectedBase: request.expectedRevisionID,
                revision: revision, delta: delta, snapshotFile: made.path)
            try await Task.detached { try made.file.validate() }.value
            descriptions[session.sessionID, default: [:]][newID] = Metadata(
                binding: RevisionBinding(revisionID: newID, contentHash: receipt.contentHash),
                description: before.description, bookmarks: after)
            #if DEBUG
            if let observer = nextStageCleanup {
                nextStageCleanup = nil
                await observer(made.url)
            }
            #endif
            let owned = stage!; stage = nil
            guard await Task.detached(operation: { ReaderRevisionIO.cleanup(owned) }).value else {
                cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
            }
            return committed
        } catch {
            let sourceOK = if let sourceOwner { await close(sourceOwner) } else { true }
            let stageOK = if let stage { await Task.detached { ReaderRevisionIO.cleanup(stage) }.value } else { true }
            if !sourceOK || !stageOK { cleanupUncertain = true }
            if cleanupUncertain { throw OperationError(code: .recoveryRequired) }
            throw error
        }
    }

    private func moveHistory(_ request: OperationRequest, redo: Bool, reporter: SchedulerReporter) async throws -> DocumentSession {
        let session = try await current(request)
        // Refuse unknown history mappings rather than silently inventing outline
        // IDs. Every revision created here has its own exact authoritative map.
        guard let history = descriptions[session.sessionID], session.revisions.allSatisfy({ history[$0.revisionID] != nil }) else {
            throw OperationError(code: .recoveryRequired)
        }
        _ = try await selectedSource(session, operationID: request.operationID)
        try Task.checkCancellation()
        if redo { return try await store.redo(sessionID: session.sessionID, expectedBase: request.expectedRevisionID) }
        return try await store.undo(sessionID: session.sessionID, expectedBase: request.expectedRevisionID)
    }

    private func publishCurrent(_ request: OperationRequest, selection: FileAccessSelection,
                                reporter: SchedulerReporter) async throws -> DocumentSession {
        try await publishMoveRevision(request, selection: selection, reporter: reporter).0
    }

    private func executeRasterRedaction(_ reservation: OperationRequest, input: RasterRedactionInput,
                                        reporter: SchedulerReporter) async throws -> ResultValue {
        let session = try await current(reservation)
        let request = input.request
        guard !session.permissionSnapshot.encrypted else { throw OperationError(code: .unsupportedContent) }
        try session.permissionSnapshot.authorize(.edit)
        try session.permissionSnapshot.authorize(.copy)
        let selected = try await selectedSource(session, operationID: request.operationID)
        let destination: URL?
        if let apply = input.apply {
            let resolved = try await PlainLocalFileAccessProvider().resolve(apply.destination)
            guard resolved.selectionID == apply.destination.id, resolved.selectionID != selected.0.id,
                  resolved.url == apply.destination.selectedURL, !resolved.isStale else {
                throw OperationError(code: .permissionDenied)
            }
            destination = resolved.url
        } else {
            destination = nil
        }
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        var stage: ReaderRevisionIO.Stage?
        var publication: OutputPublicationReceipt?
        let result: Result<ResultValue, any Error>
        do {
            guard source.revision.verificationState == .verified,
                  let known = metadata(session.sessionID, binding: source.source.revision),
                  known.description.manifest == source.revision.pageManifest,
                  known.description.geometry.count == source.revision.pageManifest.pageIDs.count else {
                throw OperationError(code: .verificationFailed)
            }
            let trusted = SanitizedRasterTrustedDocument(revision: source.source.revision,
                pages: zip(source.revision.pageManifest.pageIDs, known.description.geometry).map {
                    .init(pageID: $0.0, sourceGeometry: $0.1)
                })
            try Task.checkCancellation()
            if let apply = input.apply {
                let command = try request.requireRedactApply()
                try command.validate(against: apply.manifest, trustedDocument: trusted)
                guard [72.0, 144.0].contains(apply.manifest.render.dpi) else {
                    throw OperationError(code: .unsupportedContent)
                }
                stage = try await allocatePageStage()
            }
            let stageID = UUID()
            let descriptor = stage.map {
                WorkerStageDescriptor(stageID: stageID, resourceIdentifier: $0.identity,
                    byteLimit: WorkerTransportCodec.maximumStageBytes)
            } ?? .readOnlyCorrelation(stageID)
            var wire = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1,
                operation: request, sources: [source.source], stage: descriptor),
                manifest: source.revision.pageManifest, phase: .rasterRedaction)
            wire.redactionManifest = input.apply?.manifest
            _ = await reporter.report(.phaseStarted(.worker))
            let reply = try await client.executeRasterRedaction(wire, source: source.handle, stage: stage?.handle) {
                [handle = source.handle, stage] in
                await Self.retireProtectionApplyResources(source: handle, stage: stage)
            }
            if let error = reply.error { throw error }
            guard let inspection = reply.inspection else { throw OperationError(code: .verificationFailed) }
            try PermissionAuthorizer.authorizeRedaction(request: request, source: source.source, inspection: inspection.policy)
            _ = await reporter.report(.phaseStarted(.validation))
            if let apply = input.apply, let made = stage, let destination {
                guard let receipt = reply.stage, let evidence = reply.redactionEvidence else {
                    throw OperationError(code: .verificationFailed)
                }
                let command = try request.requireRedactApply()
                let bound = try VerifiedSanitizedRasterOutput.bind(manifest: apply.manifest, consent: command.consent,
                    trustedDocument: trusted, stageReceipt: receipt, verifierEvidence: evidence)
                let bytes = try await ReaderRevisionIO.rasterBytes(source, stage: made, receipt: bound.stageReceipt).bytes
                try await FoundationRedactionReadback.verify(bytes, manifest: bound.manifest)
                _ = await reporter.report(.phaseStarted(.publication))
                guard try await current(reservation) == session else { throw OperationError(code: .revisionConflict) }
                try Task.checkCancellation()
                let published = try await exporter.publish(OutputPublicationRequest(transactionID: request.operationID,
                    source: selected.0, expectedSource: selected.1, destination: apply.destination,
                    artifact: OutputVerifiedFileArtifact(url: made.url, sha256: receipt.contentHash,
                        byteCount: receipt.byteCount, verificationID: request.operationID), intent: .newCopy))
                publication = published
                guard published.transactionID == request.operationID, published.outputSHA256 == receipt.contentHash,
                      published.byteCount == receipt.byteCount, published.backupURL == nil, published.cleanupWarning == nil else {
                    throw OperationError(code: .recoveryRequired)
                }
                try await Task.detached {
                    try ReaderRevisionIO.verifyPublishedBytes(destination, expected: bytes, receipt: published,
                        openFlags: O_NOFOLLOW_ANY | O_NONBLOCK) { _ in }
                }.value
                result = .success(.redactionCopy(published))
            } else {
                guard input.apply == nil, let manifest = reply.redactionManifest else {
                    throw OperationError(code: .verificationFailed)
                }
                try manifest.validate(against: trusted)
                guard try await current(reservation) == session else { throw OperationError(code: .revisionConflict) }
                try Task.checkCancellation()
                result = .success(.redactionReview(manifest))
            }
        } catch is DocumentWorkerClient.UnconfirmedProtectionApplyDrain {
            throw OperationError(code: .recoveryRequired)
        } catch {
            result = .failure(error)
        }
        let cleaned = await Self.retireProtectionApplyResources(source: source.handle, stage: stage)
        if !cleaned { cleanupUncertain = true }
        do {
            guard cleaned else { throw OperationError(code: .recoveryRequired) }
            return try result.get()
        } catch {
            if let publication {
                recordEditorPublicationForInspection(session: session.sessionID,
                    revision: source.source.revision, receipt: publication)
                throw OperationError(code: .recoveryRequired)
            }
            throw error
        }
    }

    private func executeMetadataSanitization(_ reservation: OperationRequest, input: MetadataSanitizationInput,
                                             reporter: SchedulerReporter) async throws -> ResultValue {
        let session = try await current(reservation)
        let request = input.request
        guard session.sourceState == .source, session.importedRevisionID == request.expectedRevisionID,
              !session.permissionSnapshot.encrypted, !session.permissionSnapshot.locked else {
            throw OperationError(code: .unsupportedContent)
        }
        try session.permissionSnapshot.authorize(.edit)
        try session.permissionSnapshot.authorize(.copy)
        guard let selected = selections[session.sessionID] else { throw OperationError(code: .accessRevoked) }
        guard selected.1.byteCount <= FoundationMetadataResult.byteLimit else { throw OperationError(code: .resourceLimit) }
        let original = try await grants.readSnapshot(for: selected.0, operationID: request.operationID)
        guard original.fingerprint == selected.1, try original.sourceIdentity == session.sourceIdentity else {
            throw OperationError(code: .sourceChanged)
        }
        let destination = try await PlainLocalFileAccessProvider().resolve(input.destination)
        guard destination.selectionID == input.destination.id, destination.selectionID != selected.0.id,
              destination.url == input.destination.selectedURL, !destination.isStale else {
            throw OperationError(code: .permissionDenied)
        }
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        var stage: ReaderRevisionIO.Stage?
        var publication: OutputPublicationReceipt?
        let outcome: Result<ResultValue, any Error>
        do {
            guard source.revision.verificationState == .verified,
                  source.revision.pageManifest.pageIDs.count == 1,
                  metadata(session.sessionID, binding: source.source.revision)?.description.manifest == source.revision.pageManifest else {
                throw OperationError(code: .verificationFailed)
            }
            guard source.source.revision.contentHash == original.fingerprint.sha256,
                  source.source.byteCount == original.fingerprint.byteCount else {
                throw OperationError(code: .sourceChanged)
            }
            try await MetadataSanitizationReadback.admit(original.bytes)
            let made = try await allocatePageStage()
            stage = made
            let descriptor = WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: made.identity,
                byteLimit: FoundationMetadataResult.byteLimit)
            let wire = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1,
                operation: request, sources: [source.source], stage: descriptor),
                manifest: source.revision.pageManifest, phase: .metadataSanitization)
            _ = await reporter.report(.phaseStarted(.worker))
            let reply = try await client.executeMetadataSanitization(wire, source: source.handle, stage: made.handle) {
                await Self.retireProtectionApplyResources(source: source.handle, stage: made)
            }
            if let error = reply.error { throw error }
            guard let result = reply.metadataSanitization, let receipt = reply.stage else {
                throw OperationError(code: .verificationFailed)
            }
            _ = await reporter.report(.phaseStarted(.validation))
            let bytes = try await ReaderRevisionIO.metadataBytes(source, selected: original.bytes,
                stage: made, descriptor: descriptor, receipt: receipt)
            try await MetadataSanitizationReadback.verify(source: original.bytes, candidate: bytes)

            _ = await reporter.report(.phaseStarted(.publication))
            let selectedNow = try await grants.readSnapshot(for: selected.0, operationID: request.operationID)
            guard selectedNow.fingerprint == original.fingerprint, selectedNow.bytes == original.bytes else {
                throw OperationError(code: .sourceChanged)
            }
            guard try await current(reservation) == session else { throw OperationError(code: .revisionConflict) }
            try Task.checkCancellation()
            try made.file.validate(made.handle)
            let published = try await exporter.publish(OutputPublicationRequest(transactionID: request.operationID,
                source: selected.0, expectedSource: selected.1, destination: input.destination,
                artifact: OutputVerifiedFileArtifact(url: made.url, sha256: receipt.contentHash,
                    byteCount: receipt.byteCount, verificationID: request.operationID), intent: .newCopy))
            publication = published
            guard published.transactionID == request.operationID, published.outputSHA256 == receipt.contentHash,
                  published.byteCount == receipt.byteCount, published.backupURL == nil, published.cleanupWarning == nil else {
                throw OperationError(code: .recoveryRequired)
            }
            try await Task.detached { [grants] in
                try ReaderRevisionIO.verifyPublishedBytes(destination.url, expected: bytes, receipt: published,
                    openFlags: O_NOFOLLOW_ANY | O_NONBLOCK) { _ in }
                let selectedAfter = try await grants.readSnapshot(for: selected.0, operationID: request.operationID)
                guard selectedAfter.fingerprint == original.fingerprint, selectedAfter.bytes == original.bytes else {
                    throw OperationError(code: .sourceChanged)
                }
            }.value
            outcome = .success(.sanitizedCopy(published, result.scope))
        } catch is DocumentWorkerClient.UnconfirmedProtectionApplyDrain {
            throw OperationError(code: .recoveryRequired)
        } catch {
            outcome = .failure(error)
        }
        let cleaned = await Self.retireProtectionApplyResources(source: source.handle, stage: stage)
        if !cleaned { cleanupUncertain = true }
        do {
            guard cleaned else { throw OperationError(code: .recoveryRequired) }
            return try outcome.get()
        } catch {
            if let publication {
                recordEditorPublicationForInspection(session: session.sessionID,
                    revision: source.source.revision, receipt: publication)
                throw OperationError(code: .recoveryRequired)
            }
            throw error
        }
    }

    private func publishProtectedCopy(_ reservation: OperationRequest, apply: ProtectionApplyInput,
                                      reporter: SchedulerReporter) async throws -> OutputPublicationReceipt {
        let session = try await current(reservation)
        let request = apply.request
        try session.permissionSnapshot.authorize(.edit)
        guard !session.permissionSnapshot.encrypted else { throw OperationError(code: .unsupportedContent) }
        let selected = try await selectedSource(session, operationID: request.operationID)
        let destination = try await PlainLocalFileAccessProvider().resolve(apply.destination)
        guard destination.selectionID == apply.destination.id, destination.selectionID != selected.0.id,
              destination.url == apply.destination.selectedURL, !destination.isStale else {
            throw OperationError(code: .permissionDenied)
        }
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        var stage: ReaderRevisionIO.Stage?
        var publication: OutputPublicationReceipt?
        let result: Result<OutputPublicationReceipt, any Error>
        do {
            guard source.revision.verificationState == .verified,
                  let known = metadata(session.sessionID, binding: source.source.revision),
                  known.description.manifest == source.revision.pageManifest else {
                throw OperationError(code: .verificationFailed)
            }
            try Task.checkCancellation()
            let made = try await allocatePageStage()
            stage = made
            let wire = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1,
                operation: request, sources: [source.source], stage: WorkerStageDescriptor(stageID: UUID(),
                    resourceIdentifier: made.identity, byteLimit: WorkerTransportCodec.maximumStageBytes)),
                manifest: source.revision.pageManifest, phase: .protection)
            _ = await reporter.report(.phaseStarted(.worker))
            let reply = try await client.executeProtectionApply(wire, user: apply.user, owner: apply.owner,
                source: source.handle, stage: made.handle) { [handle = source.handle] in
                await Self.retireProtectionApplyResources(source: handle, stage: made)
            }
            // The client's strict decode also checks the exact bound source policy
            // and the two received/two closed descriptor acknowledgement.
            if let error = reply.error { throw error }
            guard let receipt = reply.stage, let inspection = reply.inspection else {
                throw OperationError(code: .verificationFailed)
            }
            _ = await reporter.report(.phaseStarted(.validation))
            let verified = try await ReaderRevisionIO.rasterBytes(source, stage: made, receipt: receipt).bytes
            let pages = inspection.pageCount
            try await Task.detached {
                try ReaderRevisionIO.verifyProtection(verified, user: apply.user, owner: apply.owner,
                    restrictions: apply.restrictions, pageCount: pages)
            }.value
            _ = await reporter.report(.phaseStarted(.publication))
            guard try await current(reservation) == session else { throw OperationError(code: .revisionConflict) }
            try Task.checkCancellation()
            // The publisher rebinds the selected source again and owns the exclusive rename.
            let published = try await exporter.publish(OutputPublicationRequest(transactionID: request.operationID,
                source: selected.0, expectedSource: selected.1, destination: apply.destination,
                artifact: OutputVerifiedFileArtifact(url: made.url, sha256: receipt.contentHash,
                    byteCount: receipt.byteCount, verificationID: request.operationID), intent: .newCopy))
            publication = published
            guard published.transactionID == request.operationID, published.outputSHA256 == receipt.contentHash,
                  published.byteCount == receipt.byteCount, published.backupURL == nil, published.cleanupWarning == nil else {
                throw OperationError(code: .recoveryRequired)
            }
            // Complete this readback even when cancellation arrives after the durable rename.
            try await Task.detached {
                try ReaderRevisionIO.verifyPublishedBytes(destination.url, expected: verified, receipt: published,
                    openFlags: O_NOFOLLOW_ANY | O_NONBLOCK) { bytes in
                    try ReaderRevisionIO.verifyProtection(bytes, user: apply.user, owner: apply.owner,
                        restrictions: apply.restrictions, pageCount: pages)
                }
            }.value
            result = .success(published)
        } catch is DocumentWorkerClient.UnconfirmedProtectionApplyDrain {
            // The client owns these resources until explicit signed recovery.
            throw OperationError(code: .recoveryRequired)
        } catch {
            result = .failure(error)
        }
        let cleaned = await Self.retireProtectionApplyResources(source: source.handle, stage: stage)
        if !cleaned { cleanupUncertain = true }
        do {
            guard cleaned else { throw OperationError(code: .recoveryRequired) }
            return try result.get()
        } catch {
            // A recoveryRequired publisher failure may precede any receipt.
            // Preserve it so the existing scheduler blocks further dispatch.
            if let publication {
                recordEditorPublicationForInspection(session: session.sessionID,
                    revision: source.source.revision, receipt: publication)
                throw OperationError(code: .recoveryRequired)
            }
            throw error
        }
    }

    static func retireProtectionApplyResources(source: FileHandle, stage: ReaderRevisionIO.Stage?) async -> Bool {
        await Task.detached {
            let sourceClosed = (try? source.close()) != nil
            let stageCleaned = stage.map { ReaderRevisionIO.cleanup($0) } ?? true
            return sourceClosed && stageCleaned
        }.value
    }

    /// Same existing no-overwrite publisher and independent readback, with the
    /// receipt retained for T050's per-destination ledger inside one reservation.
    func publishMoveRevision(_ request: OperationRequest, selection: FileAccessSelection,
                             reporter: SchedulerReporter) async throws -> (DocumentSession, OutputPublicationReceipt) {
        guard selection.role == .outputWrite, selection.bookmark.isEmpty, let destination = selection.selectedURL else {
            throw OperationError(code: .permissionDenied)
        }
        let session = try await current(request)
        let selected = try await selectedSource(session, operationID: request.operationID)
        let snapshot = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        var owner: FileHandle? = snapshot.handle
        var receipt: OutputPublicationReceipt?
        do {
            guard snapshot.revision.verificationState == .verified,
                  let value = metadata(session.sessionID, binding: snapshot.source.revision) else {
                throw OperationError(code: .verificationFailed)
            }
            // Fresh native policy bound to the current immutable bytes; the
            // original's imported permission flags alone do not authorize export.
            let inspectOperation = localRequest(session.sessionID, request.expectedRevisionID, request.operationID)
            let wire = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1,
                operation: inspectOperation, sources: [snapshot.source], stage: WorkerStageDescriptor(stageID: UUID(),
                    resourceIdentifier: snapshot.source.identity.resourceIdentifier, byteLimit: WorkerTransportCodec.maximumStageBytes)),
                manifest: snapshot.revision.pageManifest, phase: .readerInspect, readerBookmarks: value.bookmarks)
            _ = await reporter.report(.phaseStarted(.worker))
            let reply = try await client.execute(wire, credential: nil, sources: [snapshot.handle], stages: [])
            try reply.validate(for: wire)
            if let error = reply.error { throw error }
            guard let inspection = reply.inspection, reply.readerBookmarks == value.bookmarks,
                  reply.readerDescription == value.description, client.foundationDrained else { throw OperationError(code: .verificationFailed) }
            try PermissionAuthorizer.authorize(.copy, request: inspectOperation, source: snapshot.source, inspection: inspection.policy)
            _ = await reporter.report(.phaseStarted(.validation))
            let bytes = try await Task.detached {
                let bytes = try FoundationStageHostIO.read(snapshot.handle, limit: snapshot.revision.byteCount)
                guard FoundationStageHostIO.hash(bytes) == snapshot.revision.contentHash else { throw OperationError(code: .sourceChanged) }
                try ReaderRevisionIO.outlines(bytes, manifest: snapshot.revision.pageManifest, expected: value.bookmarks)
                return bytes
            }.value
            try Task.checkCancellation()
            guard try await current(request) == session else { throw OperationError(code: .revisionConflict) }
            // SessionStore paths are session-relative. Derive only this admitted
            // session's immutable file, never search for a candidate on disk.
            let artifactURL = workspaceURL.appendingPathComponent("sessions").appendingPathComponent(session.sessionID.rawValue.uuidString.lowercased())
                .appendingPathComponent(snapshot.revision.privateRelativePath.rawValue)
            _ = await reporter.report(.phaseStarted(.publication))
            let certain = try await exporter.publish(OutputPublicationRequest(transactionID: request.operationID,
                source: selected.0, expectedSource: selected.1, destination: selection,
                artifact: OutputVerifiedFileArtifact(url: artifactURL, sha256: snapshot.revision.contentHash,
                    byteCount: snapshot.revision.byteCount, verificationID: snapshot.revision.triggeringOperationID), intent: .newCopy))
            receipt = certain
            // Independent selected-output readback, even if the caller cancelled
            // after publication. Never delete, restore or republish that user file.
            try await Task.detached {
                try ReaderRevisionIO.published(destination, expected: bytes, receipt: certain,
                    manifest: snapshot.revision.pageManifest, bookmarks: value.bookmarks)
            }.value
            owner = nil
            guard await close(snapshot.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            #if DEBUG
            try await observeMoveBoundary(.outputReadBack(session.sessionID))
            #endif
            let saved = try await store.recordSavedOutput(sessionID: session.sessionID,
                expectedBase: snapshot.source.revision, transactionID: request.operationID, receipt: certain)
            return (saved, certain)
        } catch {
            if let receipt {
                publicationRequiringInspection = ReaderPublishedOutput(sessionID: session.sessionID,
                    revision: snapshot.source.revision, receipt: receipt)
            }
            if let owner, !(await close(owner)) { cleanupUncertain = true }
            if receipt != nil || cleanupUncertain { throw OperationError(code: .recoveryRequired) }
            throw error
        }
    }

    func recordEditorPublicationForInspection(session: SessionID, revision: RevisionBinding, receipt: OutputPublicationReceipt) {
        publicationRequiringInspection = ReaderPublishedOutput(sessionID: session, revision: revision, receipt: receipt)
    }

    func allocatePageStage() async throws -> ReaderRevisionIO.Stage {
        let root = workspaceURL
        do { return try await Task.detached { try ReaderRevisionIO.create(root: root) }.value }
        catch {
            if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }
            throw error
        }
    }

    func close(_ handle: FileHandle) async -> Bool {
        await Task.detached { do { try handle.close(); return true } catch { return false } }.value
    }
}

nonisolated enum ReaderFileIOCheckpoint: Sendable, Equatable { case rootPinned, leafCreated }

/// Flat ingress/stage ownership only; no source authority or directory scanning.
/// The store's exact physical root is pinned for this operation, including cleanup.
nonisolated struct ReaderPrivateFile: Sendable {
    let root: FileHandle
    let rootURL: URL
    let rootIdentity: Data
    let name: String
    let identity: Data

    static func status(_ fd: Int32, directory: Bool) throws -> stat {
        var value = stat()
        let observed=fstat(fd, &value)
        #if DEBUG
        // Temporary fixed-label observation of the EXISTING refusal. No
        // metadata values, document bytes, path or exception text is logged.
        if observed != 0 {NSLog("T041-private-status-fstat")}
        else if value.st_mode & mode_t(S_IFMT) != mode_t(directory ? S_IFDIR:S_IFREG) {NSLog("T041-private-status-kind")}
        else if value.st_uid != geteuid() {NSLog("T041-private-status-owner")}
        else if value.st_mode & 0o7777 != (directory ? 0o700:0o600) {NSLog("T041-private-status-mode")}
        else if directory && value.st_nlink < 2 {NSLog("T041-private-directory-link-count")}
        else if !directory && value.st_nlink != 1 {NSLog("T041-private-file-link-count")}
        #endif
        guard observed == 0,
              value.st_mode & mode_t(S_IFMT) == mode_t(directory ? S_IFDIR : S_IFREG),
              value.st_uid == geteuid(), value.st_mode & 0o7777 == (directory ? 0o700 : 0o600),
              (directory ? value.st_nlink >= 2 : value.st_nlink == 1) else {
            throw OperationError(code: .permissionDenied)
        }
        return value
    }

    private static func openOrCreateRoot(_ url: URL) throws -> Int32 {
        guard url.isFileURL, url.baseURL == nil, url.host == nil || url.host == "",
              !url.path.utf8.contains(0), url.path.hasPrefix("/"),
              !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw OperationError(code: .permissionDenied)
        }
        // Only the immediate private root may be created, beneath an existing
        // physical parent. Never mkdir through an arbitrary ancestor symlink.
        var fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        if fd < 0, errno == ENOENT {
            let parent = Darwin.open(url.deletingLastPathComponent().path,
                O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
            guard parent >= 0 else { throw OperationError(code: .permissionDenied) }
            let made = mkdirat(parent, url.lastPathComponent, 0o700)
            let failure = errno
            let closed = Darwin.close(parent) == 0
            guard closed else { throw OperationError(code: .recoveryRequired) }
            guard made == 0 || failure == EEXIST else { throw OperationError(code: .permissionDenied) }
            fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        }
        guard fd >= 0 else { throw OperationError(code: .permissionDenied) }
        return fd
    }

    static func prepareRoot(_ url: URL) throws {
        let fd = try openOrCreateRoot(url)
        let validation = Result { _ = try status(fd, directory: true) }
        guard Darwin.close(fd) == 0 else { throw OperationError(code: .recoveryRequired) }
        try validation.get()
    }

    static func create(root url: URL, name: String, flags: Int32,
                       checkpoint: ((ReaderFileIOCheckpoint, URL) throws -> Void)? = nil) throws -> (Self, FileHandle) {
        let fd = try openOrCreateRoot(url)
        let root = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var leaf: FileHandle?
        var owned: Self?
        do {
            let info = try status(fd, directory: true)
            let rootIdentity = FoundationStageHostIO.identity(info)
            // The DEBUG closure can move only fixture namespaces; it never
            // supplies bytes, identities, descriptors or a success receipt.
            #if DEBUG
            try checkpoint?(.rootPinned, url)
            #endif
            let provisional = Self(root: root, rootURL: url, rootIdentity: rootIdentity, name: name, identity: Data())
            try provisional.validateRoot()
            let raw = openat(fd, name, flags | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
            guard raw >= 0 else { throw OperationError(code: .destinationUnavailable) }
            let handle = FileHandle(fileDescriptor: raw, closeOnDealloc: false)
            leaf = handle
            var initial = stat()
            guard fstat(raw, &initial) == 0 else { throw OperationError(code: .recoveryRequired) }
            let file = Self(root: root, rootURL: url, rootIdentity: rootIdentity, name: name,
                identity: FoundationStageHostIO.identity(initial))
            owned = file
            #if DEBUG
            try checkpoint?(.leafCreated, url.appendingPathComponent(name))
            #endif
            try file.validate(handle)
            guard initial.st_size == 0 else { throw OperationError(code: .permissionDenied) }
            return (file, handle)
        } catch {
            if let owned {
                guard owned.cleanup(leaf) else { throw OperationError(code: .recoveryRequired) }
            } else {
                // No proven created inode: close everything, never unlink a URL.
                var clean = true
                if let leaf { do { try leaf.close() } catch { clean = false } }
                do { try root.close() } catch { clean = false }
                guard clean, leaf == nil else { throw OperationError(code: .recoveryRequired) }
            }
            throw error
        }
    }

    func validateRoot() throws {
        let witness = Darwin.open(rootURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard witness >= 0 else { throw OperationError(code: .recoveryRequired) }
        let observed = Result { try Self.status(witness, directory: true) }
        // Exactly one close attempt, including a failed metadata observation.
        guard Darwin.close(witness) == 0 else { throw OperationError(code: .recoveryRequired) }
        let held = try Self.status(root.fileDescriptor, directory: true)
        guard FoundationStageHostIO.identity(try observed.get()) == rootIdentity,
              FoundationStageHostIO.identity(held) == rootIdentity else { throw OperationError(code: .recoveryRequired) }
    }

    func validate(_ handle: FileHandle? = nil) throws {
        try validateRoot()
        try validateLeaf(handle)
    }

    private func validateLeaf(_ handle: FileHandle?) throws {
        let heldRoot = try Self.status(root.fileDescriptor, directory: true)
        var named = stat()
        guard FoundationStageHostIO.identity(heldRoot) == rootIdentity,
              fstatat(root.fileDescriptor, name, &named, AT_SYMLINK_NOFOLLOW) == 0,
              named.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), named.st_uid == geteuid(),
              named.st_mode & 0o7777 == 0o600, named.st_nlink == 1,
              FoundationStageHostIO.identity(named) == identity else { throw OperationError(code: .recoveryRequired) }
        if let handle {
            let held = try Self.status(handle.fileDescriptor, directory: false)
            guard FoundationStageHostIO.identity(held) == identity, held.st_size == named.st_size else {
                throw OperationError(code: .recoveryRequired)
            }
        }
    }

    func cleanup(_ handle: FileHandle?) -> Bool {
        var clean = true
        // A moved namespace still permits cleanup of this exact held root/leaf,
        // but cannot produce a successful completion receipt for the operation.
        do { try validateRoot() } catch { clean = false }
        do {
            try validateLeaf(handle)
            // Darwin has no inode-conditional unlink. Adjacent checks reject
            // prior substitution; they do not exclude every concurrent same-UID swap.
            guard unlinkat(root.fileDescriptor, name, 0) == 0 else { throw OperationError(code: .recoveryRequired) }
            var absent = stat()
            guard fstatat(root.fileDescriptor, name, &absent, AT_SYMLINK_NOFOLLOW) == -1, errno == ENOENT else {
                throw OperationError(code: .recoveryRequired)
            }
            if let handle {
                var removed = stat()
                guard fstat(handle.fileDescriptor, &removed) == 0, removed.st_nlink == 0,
                      FoundationStageHostIO.identity(removed) == identity else { throw OperationError(code: .recoveryRequired) }
            }
        } catch { clean = false }
        // Never return early before consuming both sole close obligations.
        if let handle { do { try handle.close() } catch { clean = false } }
        do { try root.close() } catch { clean = false }
        return clean
    }
}

nonisolated enum ReaderImportIO {
    struct Ingress: Sendable {
        let handle: FileHandle
        let url: URL
        let path: PrivateRelativePath
        let transport: WorkerTransportRequest
        let file: ReaderPrivateFile
    }
    static func prepare(_ bytes: Data, root: URL, request: OperationRequest,
                        checkpoint: ((ReaderFileIOCheckpoint, URL) throws -> Void)? = nil) throws -> Ingress {
        let path = PrivateRelativePath(rawValue: "reader-ingress-" + UUID().uuidString.lowercased() + ".pdf")
        let url = root.appendingPathComponent(path.rawValue)
        let (file, writer) = try ReaderPrivateFile.create(root: root, name: path.rawValue, flags: O_WRONLY,
            checkpoint: checkpoint)
        var writerOwner: FileHandle? = writer
        var readerOwner: FileHandle?
        let handle: FileHandle
        let info: stat
        do {
            try file.validate(writer) // adjacent to the first actual write
            try writer.write(contentsOf: bytes)
            guard fsync(writer.fileDescriptor) == 0 else { throw OperationError(code: .verificationFailed) }
            try file.validate(writer)
            writerOwner = nil // close failure must never retry this FD
            do { try writer.close() } catch { throw OperationError(code: .recoveryRequired) }
            try file.validate()
            let readFD = openat(file.root.fileDescriptor, path.rawValue, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard readFD >= 0 else { throw OperationError(code: .accessRevoked) }
            handle = FileHandle(fileDescriptor: readFD, closeOnDealloc: false)
            readerOwner = handle
            try file.validate(handle)
            info = try ReaderPrivateFile.status(readFD, directory: false)
            guard info.st_size == bytes.count else { throw OperationError(code: .verificationFailed) }
        } catch {
            guard file.cleanup(readerOwner ?? writerOwner) else { throw OperationError(code: .recoveryRequired) }
            throw error
        }
        let hash = FoundationStageHostIO.hash(bytes)
        let source = WorkerSourceDescriptor(operationID: request.operationID, sessionID: request.sessionID,
            revision: RevisionBinding(revisionID: request.expectedRevisionID, contentHash: hash),
            identity: SourceIdentity(resourceIdentifier: FoundationStageHostIO.identity(info), contentHash: hash), byteCount: Int64(bytes.count))
        return Ingress(handle: handle, url: url, path: path,
            transport: WorkerTransportRequest(schemaVersion: 1, operation: request, sources: [source],
                stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: source.identity.resourceIdentifier,
                    byteLimit: WorkerTransportCodec.maximumStageBytes)), file: file)
    }
    static func verify(_ ingress: Ingress, expected: Data, description: ReaderDocumentDescription,
                       bookmarks: [ReaderBookmark], credential: EphemeralPDFCredential?) throws {
        try ingress.file.validate(ingress.handle)
        let actual = try FoundationStageHostIO.read(ingress.handle, limit: Int64(expected.count))
        guard actual == expected else { throw OperationError(code: .sourceChanged) }
        try verifyBytes(actual, description: description, bookmarks: bookmarks, credential: credential)
        try ingress.file.validate(ingress.handle)
    }
    static func verifyBytes(_ actual: Data, description: ReaderDocumentDescription,
                            bookmarks: [ReaderBookmark], credential: EphemeralPDFCredential?) throws {
        try ReaderRevisionIO.outlines(actual, manifest: description.manifest, expected: bookmarks, credential: credential)
        // Independent bounded metadata read, never a mutable PDFKit host graph.
        guard let provider = CGDataProvider(data: actual as CFData), let document = CGPDFDocument(provider) else {
            throw OperationError(code: .invalidPDF)
        }
        if let credential {
            guard credential.withPassword({ password in password.withCString { document.unlockWithPassword($0) } }) else {
                throw OperationError(code: .authenticationFailed)
            }
        }
        guard document.isUnlocked, document.numberOfPages == description.manifest.pageIDs.count,
              description.geometry.count == document.numberOfPages else { throw OperationError(code: .verificationFailed) }
        for index in 0..<document.numberOfPages {
            guard let page = document.page(at: index + 1) else { throw OperationError(code: .verificationFailed) }
            func box(_ kind: CGPDFBox) -> PDFRect {
                let rect = page.getBoxRect(kind)
                return PDFRect(x: Double(rect.minX), y: Double(rect.minY), width: Double(rect.width), height: Double(rect.height))
            }
            let geometry = try PageGeometry(mediaBox: box(.mediaBox), cropBox: box(.cropBox), rotationDegrees: Int(page.rotationAngle)).validated()
            guard geometry == description.geometry[index] else { throw OperationError(code: .verificationFailed) }
        }
    }
    static func cleanup(_ ingress: Ingress) -> Bool {
        ingress.file.cleanup(ingress.handle)
    }
}

/// Safe value retained only when a real receipt could not be reconciled with the
/// canonical saved state. It contains no selected URL, credential or PDF content.
nonisolated struct ReaderPublishedOutput: Sendable, Equatable {
    let sessionID: SessionID
    let revision: RevisionBinding
    let receipt: OutputPublicationReceipt
}

nonisolated struct ReaderPublicationDiagnostics: OutputPublicationDiagnosticSink {
    func emit(_ diagnostic: RedactedDiagnostic) async {}
}

/// Operation-specific host FD/readback work only. PDFKit objects remain inside
/// synchronous calls on the off-main task and never cross actor/XPC boundaries.
nonisolated enum ReaderRevisionIO {
    struct PresentationRead: Sendable {
        let bytes: Data
        let measurement: ReaderPresentationMeasurement
    }
    @concurrent static func presentationBytes(_ source: CommittedWorkerSnapshot) async throws -> PresentationRead {
        try presentationBytesSynchronously(source)
    }
    private static func presentationBytesSynchronously(_ source: CommittedWorkerSnapshot) throws -> PresentationRead {
        let start = ContinuousClock.now
        let bytes = try FoundationStageHostIO.read(source.handle, limit: source.source.byteCount)
        try Task.checkCancellation()
        guard bytes.count == source.source.byteCount,
              FoundationStageHostIO.hash(bytes) == source.source.revision.contentHash else {
            throw OperationError(code: .sourceChanged)
        }
        return PresentationRead(bytes: bytes, measurement: ReaderPresentationMeasurement(phase: .privateReadHash,
            duration: start.duration(to: .now), onMainActor: false, onMainThread: Thread.isMainThread))
    }
    @concurrent static func rasterBytes(_ source: CommittedWorkerSnapshot, stage: Stage,
                                        receipt: WorkerStageReceipt) async throws -> PresentationRead {
        try Task.checkCancellation()
        return try rasterBytesSynchronously(source, stage: stage, receipt: receipt)
    }
    private static func rasterBytesSynchronously(_ source: CommittedWorkerSnapshot, stage: Stage,
                                                  receipt: WorkerStageReceipt) throws -> PresentationRead {
        let start = ContinuousClock.now
        try stage.file.validate(stage.handle)
        let original = try FoundationStageHostIO.read(source.handle, limit: source.source.byteCount)
        let bytes = try FoundationStageHostIO.read(stage.handle, limit: receipt.byteCount)
        guard bytes.count == receipt.byteCount, FoundationStageHostIO.hash(bytes) == receipt.contentHash,
              FoundationStageHostIO.hash(original) == source.source.revision.contentHash else {
            throw OperationError(code: .sourceChanged)
        }
        try stage.file.validate(stage.handle)
        return PresentationRead(bytes: bytes, measurement: ReaderPresentationMeasurement(phase: .privateReadHash,
            duration: start.duration(to: .now), onMainActor: false, onMainThread: Thread.isMainThread))
    }
    @concurrent static func metadataBytes(_ source: CommittedWorkerSnapshot, selected: Data, stage: Stage,
                                          descriptor: WorkerStageDescriptor, receipt: WorkerStageReceipt) async throws -> Data {
        try Task.checkCancellation()
        guard stage.identity == descriptor.resourceIdentifier, receipt.byteCount <= descriptor.byteLimit else {
            throw OperationError(code: .verificationFailed)
        }
        var info = stat()
        guard fstat(source.handle.fileDescriptor, &info) == 0,
              FoundationStageHostIO.identity(info) == source.source.identity.resourceIdentifier,
              try FoundationStageHostIO.read(source.handle, limit: source.source.byteCount) == selected else {
            throw OperationError(code: .sourceChanged)
        }
        return try rasterBytesSynchronously(source, stage: stage, receipt: receipt).bytes
    }

    struct Stage: Sendable {
        let handle: FileHandle
        let url: URL
        let path: PrivateRelativePath
        let identity: Data
        let ownsHandle: Bool
        let file: ReaderPrivateFile
        func withoutHandle() -> Self {
            Self(handle: handle, url: url, path: path, identity: identity, ownsHandle: false, file: file)
        }
    }
    static func create(root: URL, checkpoint: ((ReaderFileIOCheckpoint, URL) throws -> Void)? = nil) throws -> Stage {
        let path = PrivateRelativePath(rawValue: "reader-stage-" + UUID().uuidString.lowercased() + ".pdf")
        let (file, handle) = try ReaderPrivateFile.create(root: root, name: path.rawValue, flags: O_RDWR,
            checkpoint: checkpoint)
        return Stage(handle: handle, url: root.appendingPathComponent(path.rawValue), path: path,
            identity: file.identity, ownsHandle: true, file: file)
    }
    static func cleanup(_ stage: Stage) -> Bool {
        stage.file.cleanup(stage.ownsHandle ? stage.handle : nil)
    }
    static func outlines(_ bytes: Data, manifest: PageManifest, expected: [ReaderBookmark],
                         credential: EphemeralPDFCredential? = nil) throws {
        try ReaderWireAdmission.bookmarks(expected, manifest: manifest)
        try autoreleasepool {
            guard let document = PDFDocument(data: bytes) else { throw OperationError(code: .invalidPDF) }
            if let credential {
                guard credential.withPassword({ document.unlock(withPassword: $0) }) else { throw OperationError(code: .authenticationFailed) }
            }
            guard !document.isLocked, document.pageCount == manifest.pageIDs.count else { throw OperationError(code: .verificationFailed) }
            // Reopen/readback still observes the actual Fit array rather than
            // accepting PDFKit's point projection as a destination-kind proof.
            var rawFitNodes: [CGPDFDictionaryRef] = []
            var rawDocument: CGPDFDocument?
            if expected.contains(where: { $0.anchor.kind == .fit }) {
                guard let provider = CGDataProvider(data: bytes as CFData), let parsed = CGPDFDocument(provider),
                      !parsed.isEncrypted, let catalog = parsed.catalog else { throw OperationError(code: .verificationFailed) }
                rawDocument = parsed
                var root: CGPDFDictionaryRef?
                guard CGPDFDictionaryGetDictionary(catalog, "Outlines", &root), let root else {
                    throw OperationError(code: .verificationFailed)
                }
                var seen: [CGPDFDictionaryRef] = [root]
                func collect(_ parent: CGPDFDictionaryRef, depth: Int) throws {
                    var child: CGPDFDictionaryRef?
                    var object: CGPDFObjectRef?
                    if CGPDFDictionaryGetObject(parent, "First", &object) {
                        guard CGPDFDictionaryGetDictionary(parent, "First", &child) else { throw OperationError(code: .verificationFailed) }
                    }
                    while let current = child {
                        guard depth <= 32, rawFitNodes.count < 1_024, !seen.contains(current) else {
                            throw OperationError(code: .verificationFailed)
                        }
                        seen.append(current); rawFitNodes.append(current)
                        try collect(current, depth: depth + 1)
                        child = nil
                        if CGPDFDictionaryGetObject(current, "Next", &object) {
                            guard CGPDFDictionaryGetDictionary(current, "Next", &child) else { throw OperationError(code: .verificationFailed) }
                        }
                    }
                }
                try collect(root, depth: 0)
                guard rawFitNodes.count == expected.count else { throw OperationError(code: .verificationFailed) }
            }
            var index = 0
            var visited = Set<ObjectIdentifier>()
            func visit(_ node: PDFOutline, depth: Int) throws {
                guard depth <= 64, visited.insert(ObjectIdentifier(node)).inserted,
                      index < expected.count, let title = node.label,
                      let destination = node.destination ?? (node.action as? PDFActionGoTo)?.destination,
                      let page = destination.page else { throw OperationError(code: .verificationFailed) }
                let pageIndex = document.index(for: page)
                guard manifest.pageIDs.indices.contains(pageIndex) else { throw OperationError(code: .verificationFailed) }
                let value = expected[index]
                guard title == value.title, manifest.pageIDs[pageIndex] == value.anchor.pageID else {
                    throw OperationError(code: .verificationFailed)
                }
                if let point = value.anchor.point {
                    guard Double(destination.point.x) == point.x, Double(destination.point.y) == point.y else {
                        throw OperationError(code: .verificationFailed)
                    }
                } else {
                    guard rawFitNodes.indices.contains(index), let rawDocument else { throw OperationError(code: .verificationFailed) }
                    let raw = rawFitNodes[index]
                    var actionObject: CGPDFObjectRef?, action: CGPDFDictionaryRef?, target: CGPDFArrayRef?
                    if CGPDFDictionaryGetObject(raw, "A", &actionObject) {
                        var kind: UnsafePointer<CChar>?, other: CGPDFObjectRef?
                        guard !CGPDFDictionaryGetObject(raw, "Dest", &other),
                              CGPDFDictionaryGetDictionary(raw, "A", &action), let action,
                              !CGPDFDictionaryGetObject(action, "Next", &other),
                              CGPDFDictionaryGetName(action, "S", &kind), let kind, String(cString: kind) == "GoTo",
                              CGPDFDictionaryGetArray(action, "D", &target) else { throw OperationError(code: .verificationFailed) }
                    } else {
                        guard CGPDFDictionaryGetArray(raw, "Dest", &target) else { throw OperationError(code: .verificationFailed) }
                    }
                    var mode: UnsafePointer<CChar>?, rawPage: CGPDFDictionaryRef?
                    guard let target, CGPDFArrayGetCount(target) == 2,
                          CGPDFArrayGetName(target, 1, &mode), let mode, String(cString: mode) == "Fit",
                          CGPDFArrayGetDictionary(target, 0, &rawPage), let rawPage,
                          rawDocument.page(at: pageIndex + 1)?.dictionary == rawPage else {
                        throw OperationError(code: .verificationFailed)
                    }
                }
                index += 1
                guard node.numberOfChildren <= 1_024 else { throw OperationError(code: .resourceLimit) }
                for childIndex in 0..<node.numberOfChildren {
                    guard let child = node.child(at: childIndex) else { throw OperationError(code: .verificationFailed) }
                    try visit(child, depth: depth + 1)
                }
            }
            if let root = document.outlineRoot {
                guard root.numberOfChildren <= 1_024 else { throw OperationError(code: .resourceLimit) }
                for childIndex in 0..<root.numberOfChildren {
                    guard let child = root.child(at: childIndex) else { throw OperationError(code: .verificationFailed) }
                    try visit(child, depth: 0)
                }
            }
            guard index == expected.count else { throw OperationError(code: .verificationFailed) }
        }
    }
    static func published(_ url: URL, expected: Data, receipt: OutputPublicationReceipt,
                          manifest: PageManifest, bookmarks: [ReaderBookmark]) throws {
        try verifyPublishedBytes(url, expected: expected, receipt: receipt, openFlags: O_NOFOLLOW) { bytes in
            try outlines(bytes, manifest: manifest, expected: bookmarks)
        }
    }

    fileprivate static func verifyPublishedBytes(_ url: URL, expected: Data, receipt: OutputPublicationReceipt,
                                                 openFlags: Int32, verify: (Data) throws -> Void) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | openFlags)
        guard fd >= 0 else { throw OperationError(code: .recoveryRequired) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            let bytes = try FoundationStageHostIO.read(handle, limit: receipt.byteCount)
            guard bytes == expected, FoundationStageHostIO.hash(bytes) == receipt.outputSHA256 else {
                throw OperationError(code: .verificationFailed)
            }
            try verify(bytes)
        } catch {
            try handle.close(); throw error
        }
        try handle.close()
    }

    fileprivate static func verifyProtection(_ bytes: Data, user: EphemeralPDFCredential, owner: EphemeralPDFCredential,
                                            restrictions: ProtectionUsageRestrictions, pageCount: Int) throws {
        try autoreleasepool {
            let wrong = ["t077-host-probe-a", "t077-host-probe-b", "t077-host-probe-c"].first { probe in
                user.withBytes { $0 != Data(probe.utf8) } && owner.withBytes { $0 != Data(probe.utf8) }
            }
            guard let wrong, let locked = PDFDocument(data: bytes), locked.isEncrypted, locked.isLocked,
                  !locked.unlock(withPassword: wrong), locked.isLocked else {
                throw OperationError(code: .verificationFailed)
            }
            for (credential, role) in [(user, PDFDocumentPermissions.user), (owner, .owner)] {
                guard let reopened = PDFDocument(data: bytes), reopened.isEncrypted, reopened.isLocked,
                      credential.withPassword({ reopened.unlock(withPassword: $0) }), !reopened.isLocked,
                      reopened.permissionsStatus == role, reopened.pageCount == pageCount else {
                    throw OperationError(code: .verificationFailed)
                }
            }
            let printBits: UInt32 = restrictions.canPrint ? 0x03 : 0
            let copyBit: UInt32 = restrictions.canCopy ? 0x10 : 0
            // Check both print qualities, changes, copying, comments and form entry.
            guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
                  document.isEncrypted, !document.isUnlocked,
                  user.withPassword({ $0.withCString { document.unlockWithPassword($0) } }), document.isUnlocked,
                  document.numberOfPages == pageCount, document.accessPermissions.rawValue & 0xD7 == (printBits | copyBit) else {
                throw OperationError(code: .verificationFailed)
            }
        }
    }
}

#if DEBUG
/// Exercises only the actual operation-specific IO. No worker reply, metadata,
/// page identity, native counter or successful policy decision can be injected.
nonisolated enum ReaderFileIOQualification {
    enum Kind: Sendable { case ingress, stage }
    static func run(_ kind: Kind, bytes: Data, root: URL,
                    checkpoint: ((ReaderFileIOCheckpoint, URL) throws -> Void)? = nil) throws {
        switch kind {
        case .ingress:
            let request = OperationRequest(operationID: UUID(), sessionID: SessionID(rawValue: UUID()),
                expectedRevisionID: RevisionID(rawValue: UUID()), command: .reader(command: .describe), idempotencyKey: UUID())
            let ingress = try ReaderImportIO.prepare(bytes, root: root, request: request, checkpoint: checkpoint)
            let result = Result {
                try ingress.file.validate(ingress.handle)
                guard try FoundationStageHostIO.read(ingress.handle, limit: Int64(bytes.count)) == bytes else {
                    throw OperationError(code: .sourceChanged)
                }
            }
            guard ReaderImportIO.cleanup(ingress) else { throw OperationError(code: .recoveryRequired) }
            try result.get()
        case .stage:
            let stage = try ReaderRevisionIO.create(root: root, checkpoint: checkpoint)
            // Stage creation itself writes no PDF bytes; this probe does not
            // pretend to exercise a worker or a native write/rollback counter.
            guard ReaderRevisionIO.cleanup(stage) else { throw OperationError(code: .recoveryRequired) }
        }
    }
}
#endif
