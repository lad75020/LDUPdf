import AppKit
import CryptoKit
import Foundation

/// Application-side composition of the single-document services. The job
/// supplies correlations, while these selections supply current-call authority.
@MainActor final class BatchCoordinator {
    struct CreateRow {
        let inputID: UUID
        let input: PDFCreationCoordinator.Input
        let destination: FileAccessSelection
    }

    /// Ordered, application-only Create intents with one selected destination per row.
    struct CreateJob {
        let jobID: UUID
        let idempotencyKey: UUID
        let rows: [CreateRow]

        init(jobID: UUID = UUID(), idempotencyKey: UUID = UUID(), rows: [CreateRow]) throws {
            guard !rows.isEmpty else { throw OperationError(code: .unsupportedContent) }
            guard rows.count <= BatchValueAdmission.maximumInputs else {
                throw OperationError(code: .resourceLimit)
            }
            guard Set(rows.map(\.inputID)).count == rows.count else {
                throw OperationError(code: .revisionConflict)
            }
            self.jobID = jobID
            self.idempotencyKey = idempotencyKey
            self.rows = rows
        }
    }

    struct Selections {
        var outputs: [UUID: [FileAccessSelection]] = [:]
        var mergeOutput: FileAccessSelection?
        var protection: [UUID: Protection] = [:]
        var conversionOptions: [UUID: ConversionOptions] = [:]
        var creationSources: [UUID: FileAccessSelection] = [:]
        var reviewCreation: (@MainActor (JobInput, PDFCreationCoordinator.Review) async throws -> Bool)?
        var reviewRasterConversion: (@MainActor (JobInput, [FileAccessSelection], [PDFCreationFidelity]) async throws -> Bool)?
        var reviewSingleConversion: (@MainActor (JobInput, FileAccessSelection, ConversionCoordinator.Disclosure) async throws -> Bool)?
        var presentationAdditions: [UUID: PresentationSpecValue] = [:]
        var attachmentRemovals: [UUID: ContentElement] = [:]
        var linkRemovals: [UUID: LinkRemoval] = [:]
        var presentationRemovals: [UUID: PresentationElement] = [:]
        var confirmLossyCompression: (@MainActor (JobInput, CompressionPreview) async -> Bool)?
        var reviewOCR: OCRCoordinator.Review?
        var printWindow: NSWindow?
    }

    struct LinkRemoval {
        let jobID: UUID
        let inputID: UUID
        let token: SelectionToken

        // T035 fingerprints bind the source bytes, session, revision and page.
        // The locator distinguishes individual occurrences on that page.
        // This ID is only a batch correlation. The editor validates the token.
        static func elementID(for token: SelectionToken) -> UUID {
            let key = "batch-link-v1:" + token.contentFingerprint + ":" + token.engineObjectLocator
            let digest = Array(SHA256.hash(data: Data(key.utf8)))
            return UUID(uuid: (digest[0], digest[1], digest[2], digest[3], digest[4], digest[5], digest[6], digest[7],
                               digest[8], digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]))
        }
    }

    struct Protection {
        let user: EphemeralPDFCredential
        let owner: EphemeralPDFCredential
        let restrictions: ProtectionUsageRestrictions
    }

    struct Attempt {
        var outputs: [BatchOutputReceipt] = []
        var move: BatchMoveEvidence?
        var htmlFolderResidue: FileResult.HTMLFolderResidue?
        var targetCommit: OperationSourceBinding?
        var print: BatchPrintAcceptance?
        var failure: OperationErrorCode?
        var existingDestinationBeforeDispatch = false

        var outcome: FileResult.Outcome {
            if failure == .cancelled { return .cancelled(committed: outputs, printAcceptance: print) }
            if let failure { return .failed(failure, committed: outputs, printAcceptance: print) }
            if let print { return .completed(.printAccepted(print)) }
            return .completed(.published(outputs))
        }

        mutating func record(_ code: OperationErrorCode) {
            if failure == .workerCrashed || failure == .recoveryRequired { return }
            if code == .workerCrashed || code == .recoveryRequired || code == .cancelled || failure == nil {
                failure = code
            }
        }
    }

    let reader: ReaderDocumentService
    private let application: ReaderApplicationState

    init(application: ReaderApplicationState) throws {
        guard let service = application.service else { throw OperationError(code: .workerCrashed) }
        reader = service
        self.application = application
    }

    func continueBatch(jobID: UUID, inputID: UUID, newJobID: UUID, newInputID: UUID,
                       idempotencyKey: UUID, destination: FileAccessSelection?) async throws -> BatchLedger {
        try beginSubmission()
        defer { application.admission.end() }
        guard let prior = application.batchContinuationIntent(jobID: jobID, inputID: inputID),
              !application.hasBatchInput(newInputID) else {
            throw OperationError(code: .revisionConflict)
        }
        try application.validateBatchIDs(jobID: newJobID, idempotencyKey: idempotencyKey)
        guard let destination, destination.bookmark.isEmpty,
              let url = destination.selectedOutputURL, url.isFileURL, !url.hasDirectoryPath,
              !application.hasBatchDestination(destination.id) else {
            throw OperationError(code: .permissionDenied)
        }
        let operation: BatchOperation
        let selection: BatchPageSelection?
        switch prior.action {
        case .split(let pages, let legacy):
            operation = .split(ranges: legacy ? [pages] : nil)
            selection = legacy ? nil : .ranges([pages])
        case .losslessCompression:
            operation = .compress(.lossless)
            selection = nil
        }
        let input = try JobInput(inputID: newInputID, sequence: 1, source: prior.source,
                                 outputName: url.lastPathComponent, selection: selection)
        let intent = try BatchRequest(inputs: [input], operation: operation)
        let request = OperationRequest(operationID: newJobID, sessionID: input.source.sessionID,
            expectedRevisionID: input.source.revisionID, command: .batch(intent), idempotencyKey: idempotencyKey)
        let job = try BatchJob(request: request, createdAt: Date())
        switch prior.action {
        case .split:
            let binding = reader.localRequest(input.source.sessionID, input.source.revisionID, job.jobID)
            let session = try await reader.current(binding)
            try session.permissionSnapshot.authorize(.extract)
        case .losslessCompression:
            // Authenticate the selected original before reserving IDs or advancing lineage.
            let session = try await source(input.source, operationID: job.jobID)
            try session.permissionSnapshot.authorize(.copy)
            try session.permissionSnapshot.authorize(.edit)
        }
        try requireSubmissionReady()
        try Task.checkCancellation()
        return try await dispatch(job, selections: .init(outputs: [newInputID: [destination]]),
                                  continuing: (jobID, inputID))
    }

    private func requireSubmissionReady() throws {
        guard !application.requiresRecovery, !reader.cleanupUncertain else {
            throw OperationError(code: .recoveryRequired)
        }
    }

    private func beginSubmission() throws {
        try requireSubmissionReady()
        guard application.beginCommand() else { throw OperationError(code: .resourceLimit) }
    }

    func submitCreate(_ job: CreateJob,
                      review: @MainActor (CreateRow, PDFCreationCoordinator.Review) async throws -> Bool) async throws -> [FileResult] {
        try beginSubmission()
        defer { application.admission.end() }
        try application.reserveBatch(jobID: job.jobID, idempotencyKey: job.idempotencyKey,
            inputIDs: job.rows.map(\.inputID), destinationIDs: job.rows.map(\.destination.id))
        var results: [FileResult] = []
        var stop: OperationErrorCode?
        for row in job.rows {
            if let reason = stop ?? (Task.isCancelled ? .cancelled : nil) {
                stop = reason
                results.append(.init(jobID: job.jobID, inputID: row.inputID,
                    outcome: .skipped(reason, disposition: .notStarted)))
                continue
            }
            let attempt = await executeCreate(row, jobID: job.jobID, review: review)
            results.append(.init(jobID: job.jobID, inputID: row.inputID, outcome: attempt.outcome))
            stop = stopReason(attempt.failure)
        }
        application.recordBatchResults(jobID: job.jobID, results: results)
        return results
    }

    private func executeCreate(_ row: CreateRow, jobID: UUID,
                               review: @MainActor (CreateRow, PDFCreationCoordinator.Review) async throws -> Bool) async -> Attempt {
        var attempt = Attempt()
        do {
            let output = row.destination
            try await preflight(output)
            guard output.selectedOutputURL?.pathExtension.lowercased() == "pdf" else {
                throw OperationError(code: .unsupportedFormat)
            }
            // Create can run before any reader Open has initialized this app-private root.
            let root = reader.workspaceURL
            try await Task.detached { try ReaderPrivateFile.prepareRoot(root) }.value
            var reviewedCandidate: PDFCreationStageResult?
            let result = try await reader.pdfCreation.create([row.input], combination: .combined,
                destinations: [output], requireReview: true, reportCleanupWarning: true) { disclosures in
                    guard disclosures.count == 1, let disclosure = disclosures.first,
                          disclosure.destinationID == output.id else {
                        throw OperationError(code: .verificationFailed)
                    }
                    guard try await review(row, disclosure) else { return false }
                    reviewedCandidate = disclosure.candidate
                    return true
                }
            guard result.published.count <= 1 else { throw OperationError(code: .recoveryRequired) }
            if let published = result.published.first {
                guard published.destinationID == output.id, published.candidate == reviewedCandidate,
                      published.candidate.artifact.contentHash == published.receipt.outputSHA256,
                      published.candidate.artifact.byteCount == published.receipt.byteCount else {
                    throw OperationError(code: .recoveryRequired)
                }
                try append(published.receipt, selected: output, expectedID: published.operationID,
                           jobID: jobID, inputIDs: [row.inputID], into: &attempt)
            } else if result.failure == nil {
                throw OperationError(code: .verificationFailed)
            }
            if let failure = result.failure { attempt.record(failure.code) }
        } catch {
            attempt.record(Self.failure(error))
        }
        if reader.cleanupUncertain || !reader.client.foundationDrained { attempt.record(.recoveryRequired) }
        return attempt
    }

    func submit(_ job: BatchJob, selections: Selections,
                onActiveInput: (@MainActor (UUID?) -> Void)? = nil) async throws -> BatchLedger {
        try beginSubmission()
        defer { application.admission.end() }
        return try await dispatch(job, selections: selections, onActiveInput: onActiveInput)
    }

    /// Called only with application command admission held.
    private func dispatch(_ job: BatchJob, selections: Selections,
                          continuing prior: (jobID: UUID, inputID: UUID)? = nil,
                          onActiveInput: (@MainActor (UUID?) -> Void)? = nil) async throws -> BatchLedger {
        let destinationIDs: [UUID]
        if job.intent.operation == .merge {
            destinationIDs = selections.mergeOutput.map { [$0.id] } ?? []
        } else {
            var count = 0
            for input in job.inputs {
                let selected = selections.outputs[input.inputID]?.count ?? 0
                guard selected <= PageOperationLimits.maximumPages,
                      selected <= ReaderApplicationState.maximumBatchDestinationIDs - count else {
                    throw OperationError(code: .resourceLimit)
                }
                count += selected
            }
            // A continuation needs a fresh selection even when an earlier row never started.
            destinationIDs = job.inputs.flatMap { input in
                (selections.outputs[input.inputID] ?? []).map(\.id)
            }
        }
        try application.reserveBatch(jobID: job.jobID, idempotencyKey: job.request.idempotencyKey,
            inputIDs: job.inputs.map(\.inputID), destinationIDs: destinationIDs)
        // Admission advances the lineage before the first suspension. Only
        // the successor's own proved outcome can become eligible again.
        if let prior {
            application.consumeBatchContinuationIntent(jobID: prior.jobID, inputID: prior.inputID)
        }
        var results: [FileResult] = []
        var preflightCollisions = Set<UUID>()
        if job.intent.operation == .merge {
            let attempt = await merge(job, selections: selections)
            results = job.inputs.map { .init(jobID: job.jobID, inputID: $0.inputID, outcome: attempt.outcome) }
            _ = stopReason(attempt.failure)
        } else {
            // Only a successful row can supply the next target.
            var target = job.intent.operation.destination
            var stop: OperationErrorCode?
            for input in job.inputs {
                if let reason = stop ?? (Task.isCancelled ? .cancelled : nil) {
                    stop = reason
                    results.append(.init(jobID: job.jobID, inputID: input.inputID,
                        outcome: .skipped(reason, disposition: .notStarted)))
                    continue
                }
                onActiveInput?(input.inputID)
                defer { onActiveInput?(nil) }
                let attempt = await execute(input, in: job, target: target, selections: selections)
                results.append(.init(jobID: job.jobID, inputID: input.inputID,
                    outcome: attempt.outcome, moveEvidence: attempt.move, htmlFolderResidue: attempt.htmlFolderResidue))
                if attempt.existingDestinationBeforeDispatch { preflightCollisions.insert(input.inputID) }
                stop = stopReason(attempt.failure)
                if target != nil {
                    if let failure = attempt.failure {
                        stop = stop ?? failure
                    } else {
                        target = attempt.targetCommit
                    }
                }
            }
        }
        let ledger = try BatchLedger(job: job, results: results)
        var continuableRows: [UUID: BatchContinuationIntent] = [:]
        for (input, result) in zip(job.inputs, ledger.results) {
            guard result.moveEvidence == nil, result.htmlFolderResidue == nil else { continue }
            switch result.outcome {
            case .skipped(_, .notStarted):
                break
            case .failed(.nameCollision, let committed, nil)
                where preflightCollisions.contains(input.inputID) && committed.isEmpty:
                break
            default:
                continue
            }
            let action: BatchContinuationIntent.Action
            switch (job.intent.operation, input.selection ?? job.intent.operation.legacySelection) {
            case (.split, .ranges(let ranges)) where ranges.count == 1:
                guard let pages = ranges.first else { continue }
                action = .split(pages, legacy: input.selection == nil)
            case (.compress(.lossless), nil):
                action = .losslessCompression
            default:
                continue
            }
            continuableRows[input.inputID] = .init(source: input.source, action: action)
        }
        application.recordBatchResults(jobID: job.jobID, results: ledger.results, continuableRows: continuableRows)
        return ledger
    }

    private func stopReason(_ failure: OperationErrorCode?) -> OperationErrorCode? {
        switch failure {
        case .workerCrashed, .recoveryRequired:
            application.recordFailure(OperationError(code: failure ?? .recoveryRequired))
            return .recoveryRequired
        case .cancelled: return .cancelled
        default: return nil
        }
    }

    static func failure(_ error: any Error) -> OperationErrorCode {
        if error is CancellationError { return .cancelled }
        if let error = error as? OperationError { return error.code }
        return .verificationFailed
    }

    func source(_ binding: OperationSourceBinding, operationID: UUID) async throws -> DocumentSession {
        try Task.checkCancellation()
        let request = reader.localRequest(binding.sessionID, binding.revisionID, operationID)
        let session = try await reader.current(request)
        guard session.lockState == .unlocked, !session.permissionSnapshot.locked else {
            throw OperationError(code: .passwordRequired)
        }
        guard session.sourceState == .source, !session.permissionSnapshot.encrypted else {
            throw OperationError(code: .unsupportedContent)
        }
        guard session.revisions.contains(where: { $0.revisionID == binding.revisionID && $0.verificationState == .verified }) else {
            throw OperationError(code: .verificationFailed)
        }
        _ = try await reader.selectedSource(session, operationID: operationID)
        guard try await reader.current(request) == session else { throw OperationError(code: .revisionConflict) }
        return session
    }

    func execute(_ input: JobInput, in job: BatchJob, target: OperationSourceBinding?, selections: Selections) async -> Attempt {
        var attempt = Attempt()
        do {
            // FR-030 keeps protection removal disabled, including authenticated inputs.
            if case .decrypt = job.intent.operation { throw OperationError(code: .unsupportedContent) }
            let session = try await source(input.source, operationID: job.jobID)
            let outputs = selections.outputs[input.inputID] ?? []
            try await route(input, in: job, session: session, target: target, outputs: outputs,
                            selections: selections, attempt: &attempt)
            if target != nil, attempt.failure == nil, attempt.targetCommit == nil {
                throw OperationError(code: .verificationFailed)
            }
        } catch {
            attempt.record(Self.failure(error))
        }
        if reader.cleanupUncertain || !reader.client.foundationDrained { attempt.record(.recoveryRequired) }
        return attempt
    }
}
