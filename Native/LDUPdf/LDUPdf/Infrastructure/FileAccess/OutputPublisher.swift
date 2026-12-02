import Darwin
import Foundation

// App-only Save As new-copy candidate. Compilation/runtime verification UNRUN.
nonisolated struct OutputVerifiedFileArtifact: Sendable {
    let url: URL
    let sha256: String
    let byteCount: Int64
    // Legacy producer correlation; a UUID certifies no bytes or format.
    let verificationID: UUID
}

nonisolated struct OutputReplacementConsent: Sendable {
    let transactionID: UUID
    let destinationSelectionID: UUID
    let expectedSource: FileAccessFingerprint
}

nonisolated enum OutputPublicationIntent: Sendable {
    case newCopy
    // Legacy carrier only: the publisher always rejects this intent.
    case confirmedReplace(OutputReplacementConsent)
}

nonisolated struct OutputPublicationRequest: Sendable {
    // Correlation only. Reusing an ID never authorizes overwriting or replay.
    let transactionID: UUID
    let source: FileAccessSelection
    let expectedSource: FileAccessFingerprint
    let destination: FileAccessSelection
    let artifact: OutputVerifiedFileArtifact
    let intent: OutputPublicationIntent
    var reportCleanupWarning = false
    var htmlTarget: OutputHTMLTarget? = nil
}

nonisolated struct OutputPublicationReceipt: Sendable, Equatable {
    let transactionID: UUID
    let outputSHA256: String
    let byteCount: Int64
    // Legacy receipt compatibility; always nil for new-copy saves.
    let backupURL: URL?
    var cleanupWarning: OperationErrorCode? = nil
    var destinationSelectionID: UUID? = nil
    var outputResourceIdentity: FileAccessResourceIdentity? = nil
}

/// One app-side new-copy save at a time, including across every suspension.
/// No persisted publication state, replacement consent path or replay cache.
actor OutputPublisher {
    private let grants: FileGrantStore
    private let scopeProvider: any FileAccessScopeProvider
    private let files: OutputPublicationFiles
    private let ioObserver: any FileAccessIOObserver
    private let diagnostics: any OutputPublicationDiagnosticSink
    private var busy = false

    init(grants: FileGrantStore, scopeProvider: any FileAccessScopeProvider = PlainLocalFileAccessProvider(),
         privateWorkspaceURL: URL, ioObserver: any FileAccessIOObserver,
         diagnostics: any OutputPublicationDiagnosticSink) {
        self.grants = grants; self.scopeProvider = scopeProvider
        files = OutputPublicationFiles(root: privateWorkspaceURL)
        self.ioObserver = ioObserver; self.diagnostics = diagnostics
    }

    private nonisolated struct Source: Sendable {
        let selection: FileAccessSelection
        let expected: FileAccessFingerprint
    }

    func publish(_ request: OutputPublicationRequest) async throws -> OutputPublicationReceipt {
        try await publish(transactionID: request.transactionID, destination: request.destination,
            artifact: request.artifact, intent: request.intent,
            source: Source(selection: request.source, expected: request.expectedSource),
            reportCleanupWarning: request.reportCleanupWarning, htmlTarget: request.htmlTarget)
    }

    func prepareHTMLFolder(_ selection: FileAccessSelection, operationID: UUID) async throws -> OutputHTMLFolder {
        guard !busy else { throw OperationError(code: .resourceLimit) }
        busy = true
        defer { busy = false }
        var lease: FileAccessResolvedSelection?
        let result: Result<OutputHTMLFolder, any Error>
        do {
            try Self.admit(.newCopy, destination: selection, source: nil)
            let resolved = try await acquire(selection)
            if scopeProvider.requiresSecurityScope { lease = resolved }
            guard resolved.url.path == selection.selectedURL?.path, resolved.url.pathExtension.lowercased() == "html" else {
                throw OperationError(code: .permissionDenied)
            }
            result = .success(try await files.prepareHTMLFolder(resolved.url, selectionID: selection.id))
        } catch let failure as OutputHTMLPreparationFailure {
            let mapped = Self.mapped(failure.underlying)
            await emit(operationID, mapped.code)
            result = .failure(OutputHTMLPreparationFailure(name: failure.name, underlying: mapped,
                possiblyRetainedFolderName: failure.possiblyRetainedFolderName))
        } catch {
            let mapped = Self.mapped(error)
            await emit(operationID, mapped.code)
            result = .failure(mapped)
        }
        if let lease { await scopeProvider.stopAccessing(lease) }
        return try result.get()
    }

    func publishCreated(transactionID: UUID, destination: FileAccessSelection,
                        artifact: OutputVerifiedFileArtifact,
                        reportCleanupWarning: Bool = false) async throws -> OutputPublicationReceipt {
        try await publish(transactionID: transactionID, destination: destination, artifact: artifact,
            intent: .newCopy, source: nil, reportCleanupWarning: reportCleanupWarning)
    }

    private func publish(transactionID: UUID, destination: FileAccessSelection, artifact: OutputVerifiedFileArtifact,
                         intent: OutputPublicationIntent, source: Source?,
                         reportCleanupWarning: Bool = false, htmlTarget: OutputHTMLTarget? = nil) async throws -> OutputPublicationReceipt {
        guard !busy else {
            await emit(transactionID, .resourceLimit)
            throw OperationError(code: .resourceLimit)
        }
        busy = true
        defer { busy = false }
        var leases: [FileAccessResolvedSelection] = []
        let result: Result<OutputPublicationReceipt, OperationError>
        do {
            result = .success(try await perform(transactionID: transactionID, selection: destination,
                artifact: artifact, intent: intent, source: source, reportCleanupWarning: reportCleanupWarning,
                htmlTarget: htmlTarget, leases: &leases))
        } catch { result = .failure(Self.mapped(error)) }
        for lease in leases.reversed() { await scopeProvider.stopAccessing(lease) }
        if case .failure(let failure) = result { await emit(transactionID, failure.code) }
        if case .success(let receipt) = result, let warning = receipt.cleanupWarning { await emit(transactionID, warning) }
        return try result.get()
    }

    private func perform(transactionID: UUID, selection: FileAccessSelection, artifact: OutputVerifiedFileArtifact,
                         intent: OutputPublicationIntent, source: Source?, reportCleanupWarning: Bool,
                         htmlTarget: OutputHTMLTarget?, leases: inout [FileAccessResolvedSelection]) async throws -> OutputPublicationReceipt {
        try Self.admit(intent, destination: selection, source: source)
        let sourceURL: URL?
        if let source {
            // Retain the accepted selected-source admission and its 512 MiB bound.
            let observed = try await grants.readSnapshot(for: source.selection, operationID: transactionID).fingerprint
            guard observed == source.expected else { throw OperationError(code: .sourceChanged) }
            let resolved = try await acquire(source.selection)
            if scopeProvider.requiresSecurityScope { leases.append(resolved) }
            sourceURL = resolved.url
        } else {
            sourceURL = nil
        }
        let destination = try await acquire(selection)
        if scopeProvider.requiresSecurityScope { leases.append(destination) }
        let htmlDestination: (URL, OutputPublicationDirectory)?
        if let htmlTarget {
            guard source != nil else { throw OperationError(code: .permissionDenied) }
            htmlDestination = try await files.htmlDestination(htmlTarget, selected: destination.url, selectionID: selection.id)
        } else {
            htmlDestination = nil
        }
        let outputURL = htmlDestination?.0 ?? destination.url
        let directory: OutputPublicationDirectory
        if let htmlDestination {
            directory = htmlDestination.1
        } else {
            directory = try await files.retainDestinationParent(outputURL)
        }
        var stage: OutputPublicationStage?
        var committed = false
        do {
            if let source, let sourceURL {
                try await checkpoint(.beforeSourceRead, transactionID)
                try await files.validateSource(sourceURL, expected: source.expected)
            }
            try await files.validateDestination(outputURL, source: sourceURL, directory: directory)
            try await checkpoint(.beforeStageWrite, transactionID)
            let ready = try await files.stage(artifact, destination: outputURL, directory: directory)
            stage = ready
            try await checkpoint(.afterStageWrite, transactionID)
            try await checkpoint(.beforeAtomicPublish, transactionID)
            // Native lane rechecks source, candidate and collision inside coordination.
            // This returns ONLY after rename + both directory barriers + FD closes.
            if let source, let sourceURL {
                try await files.commit(ready, source: sourceURL, expectedSource: source.expected,
                                       destination: outputURL, directory: directory, htmlFolder: htmlTarget?.folder)
            } else {
                try await files.commitCreated(ready, destination: outputURL, directory: directory)
            }
            committed = true
            // Cancellation after durable publication cannot undo an actual copy.
            try await observeCommitted(.afterAtomicPublishBeforeReceipt, transactionID)
            try await observeCommitted(.beforeDestinationReadback, transactionID)
            try await files.verifyPublished(outputURL, expected: ready.fingerprint, directory: directory,
                                            htmlFolder: htmlTarget?.folder)
            var cleanupWarning: OperationErrorCode?
            do { try await files.removeStage(ready) }
            catch where reportCleanupWarning { cleanupWarning = .recoveryRequired }
            stage = nil
            return OutputPublicationReceipt(transactionID: transactionID,
                outputSHA256: ready.fingerprint.sha256, byteCount: ready.fingerprint.byteCount, backupURL: nil,
                cleanupWarning: cleanupWarning, destinationSelectionID: selection.id,
                outputResourceIdentity: ready.fingerprint.identity)
        } catch {
            // Only the current call's owned temp is removed, never the input artifact
            // or a selected user file. Cleanup and close failures remain uncertain.
            if let stage { try await files.removeStage(stage) }
            if committed { throw OperationError(code: .recoveryRequired) }
            throw error
        }
    }

    private func acquire(_ selection: FileAccessSelection) async throws -> FileAccessResolvedSelection {
        try Task.checkCancellation()
        let resolved = try await scopeProvider.resolve(selection)
        guard resolved.selectionID == selection.id else { throw OperationError(code: .permissionDenied) }
        guard !resolved.isStale else { throw OperationError(code: .accessRevoked) }
        guard resolved.url.isFileURL, resolved.url.path.hasPrefix("/"),
              !resolved.url.pathComponents.contains(".."), !resolved.url.path.contains("\u{0000}") else {
            throw OperationError(code: .permissionDenied)
        }
        try Task.checkCancellation()
        if !scopeProvider.requiresSecurityScope {
            guard selection.bookmark.isEmpty, resolved.url == selection.selectedURL else {
                throw OperationError(code: .permissionDenied)
            }
        } else {
            guard try await scopeProvider.startAccessing(resolved) else { throw OperationError(code: .permissionDenied) }
        }
        // Only a real required scope start transfers a stop obligation.
        return resolved
    }

    private func checkpoint(_ point: FileAccessIOCheckpoint, _ id: UUID) async throws {
        try Task.checkCancellation()
        try await ioObserver.reached(point, operationID: id)
        try Task.checkCancellation()
    }

    private func observeCommitted(_ point: FileAccessIOCheckpoint, _ id: UUID) async throws {
        do { try await ioObserver.reached(point, operationID: id) }
        catch is CancellationError {} // Still verify actual bytes; never rerun publication.
        catch { throw OperationError(code: .recoveryRequired) }
    }

    private static func admit(_ intent: OutputPublicationIntent, destination: FileAccessSelection, source: Source?) throws {
        guard case .newCopy = intent else { throw OperationError(code: .unsupportedContent) }
        guard destination.role == .outputWrite,
              !destination.bookmark.isEmpty || destination.selectedURL != nil else {
            throw OperationError(code: .permissionDenied)
        }
        if let source {
            guard source.selection.role == .sourceRead, source.selection.id != destination.id,
                  !source.selection.bookmark.isEmpty || source.selection.selectedURL != nil else {
                throw OperationError(code: .permissionDenied)
            }
            try FoundationValueAdmission.hash(source.expected.sha256)
            guard source.expected.byteCount >= 0 else { throw OperationError(code: .sourceChanged) }
        } else {
            guard destination.bookmark.isEmpty, destination.selectedURL != nil else {
                throw OperationError(code: .permissionDenied)
            }
        }
    }

    private func emit(_ id: UUID, _ code: OperationErrorCode) async {
        await diagnostics.emit(RedactedDiagnostic(operationID: id, code: code))
    }

    private static func mapped(_ error: any Error) -> OperationError {
        if let error = error as? OperationError { return error }
        if error is CancellationError { return OperationError(code: .cancelled) }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case EACCES, EPERM, EBADF: return OperationError(code: .accessRevoked)
            case ENOSPC, EDQUOT: return OperationError(code: .diskFull)
            case ENODEV, ENXIO, EXDEV, EROFS: return OperationError(code: .destinationUnavailable)
            case EEXIST, ENOTEMPTY, ELOOP: return OperationError(code: .nameCollision)
            case ENOENT, ESTALE: return OperationError(code: .accessRevoked)
            case ECANCELED: return OperationError(code: .cancelled)
            case EMFILE, ENFILE, ENOMEM, EFBIG, EOVERFLOW: return OperationError(code: .resourceLimit)
            default: break
            }
        }
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return OperationError(code: .accessRevoked)
            case NSFileWriteOutOfSpaceError: return OperationError(code: .diskFull)
            case NSFileWriteFileExistsError: return OperationError(code: .nameCollision)
            case NSUserCancelledError: return OperationError(code: .cancelled)
            default: break
            }
        }
        return OperationError(code: .providerUnavailable)
    }
}

