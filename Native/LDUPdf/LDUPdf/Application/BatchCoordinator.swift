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
    private var submittedIDs = Set<UUID>()
    private var submittedKeys = Set<UUID>()

    init(application: ReaderApplicationState) throws {
        guard let service = application.service else { throw OperationError(code: .workerCrashed) }
        reader = service
        self.application = application
    }

    // T087 RED seam. The caller selects one prior row and supplies fresh work IDs.
    func continueBatch(jobID: UUID, inputID: UUID, newJobID: UUID, newInputID: UUID,
                       idempotencyKey: UUID, destination: FileAccessSelection?) async throws -> BatchLedger {
        throw OperationError(code: .unsupportedContent)
    }

    private func beginSubmission(jobID: UUID, idempotencyKey: UUID) throws {
        guard !application.requiresRecovery, !reader.cleanupUncertain else {
            throw OperationError(code: .recoveryRequired)
        }
        guard application.beginCommand() else { throw OperationError(code: .resourceLimit) }
        do {
            guard !submittedIDs.contains(jobID), !submittedKeys.contains(idempotencyKey) else {
                throw OperationError(code: .revisionConflict)
            }
            guard submittedIDs.count < 4096 else { throw OperationError(code: .resourceLimit) }
            submittedIDs.insert(jobID)
            submittedKeys.insert(idempotencyKey)
        } catch {
            application.admission.end()
            throw error
        }
    }

    func submitCreate(_ job: CreateJob,
                      review: @MainActor (CreateRow, PDFCreationCoordinator.Review) async throws -> Bool) async throws -> [FileResult] {
        try beginSubmission(jobID: job.jobID, idempotencyKey: job.idempotencyKey)
        defer { application.admission.end() }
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

    /// Keep one coordinator for the application command lifetime. Attempts are
    /// exact-once within that lifetime, including interrupted calls.
    func submit(_ job: BatchJob, selections: Selections) async throws -> BatchLedger {
        try beginSubmission(jobID: job.jobID, idempotencyKey: job.request.idempotencyKey)
        defer { application.admission.end() }

        var results: [FileResult] = []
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
                let attempt = await execute(input, in: job, target: target, selections: selections)
                results.append(.init(jobID: job.jobID, inputID: input.inputID,
                    outcome: attempt.outcome, moveEvidence: attempt.move, htmlFolderResidue: attempt.htmlFolderResidue))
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
        return try BatchLedger(job: job, results: results)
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
