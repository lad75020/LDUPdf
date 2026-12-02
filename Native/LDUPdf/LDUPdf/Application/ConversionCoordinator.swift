import Darwin
import Foundation

@MainActor struct ConversionCoordinator {
    nonisolated struct Disclosure: Sendable {
        var table: [String]? = nil
        var fidelity: [PDFCreationFidelity] = []
    }
    typealias Review = @MainActor @Sendable (Disclosure) async -> Bool

    nonisolated struct Prepared: Sendable {
        let binding: RevisionBinding
        let artifacts: [Data]
        let fidelity: [PDFCreationFidelity]
    }

    nonisolated enum Work: Sendable {
        case prepare, confirmedTable(RevisionBinding, String)
        case publish(Prepared, captureHTMLReceipts: Bool = false)
    }

    nonisolated enum Progress: Sendable {
        case table(RevisionBinding, [String], String), prepared(Prepared), finished(Outcome)
    }

    nonisolated struct Input: Sendable {
        let operation: OperationRequest
        let pages: [Int]
        let options: ConversionOptions
        let destination: FileAccessSelection
        var work: Work = .prepare
    }

    typealias HTMLFolderResidue = FileResult.HTMLFolderResidue

    nonisolated struct Outcome: Sendable {
        var saved: [URL] = []
        var failure: OperationErrorCode? = nil
        var failedName: String? = nil
        var cleanupWarning: OperationErrorCode? = nil
        var htmlFolderResidue: HTMLFolderResidue? = nil
        var htmlPublications: [HTMLPublication] = []
    }

    nonisolated struct HTMLPublication: Sendable {
        // The folder target determines the leaf. The receipt still belongs to
        // the original markup selection that authorized that target.
        let name: String
        let operationID: UUID
        let receipt: OutputPublicationReceipt
    }

    let reader: ReaderDocumentService

    func export(_ session: SessionID, revision: RevisionID, pages: [Int], options: ConversionOptions,
                destination: FileAccessSelection, review: @escaping Review) async throws -> Outcome {
        let operation = reader.localRequest(session, revision, UUID())
        var input = Input(operation: operation, pages: pages, options: options, destination: destination)
        do {
            while true {
                try Task.checkCancellation()
                let envelope = reader.localRequest(session, revision, UUID())
                guard case .t101Export(let progress) = try await reader.performT101(envelope, input: .t101Export(input)) else {
                    throw OperationError(code: .verificationFailed)
                }
                if case .finished(let outcome) = progress { return outcome }
                try Task.checkCancellation()
                switch progress {
                case .table(let binding, let lines, let token):
                    let accepted = await review(.init(table: lines))
                    try Task.checkCancellation()
                    guard accepted else { return .init(failure: .fidelityRequiresReview) }
                    input.work = .confirmedTable(binding, token)
                case .prepared(let prepared):
                    if prepared.fidelity.contains(where: { $0.state != .observed }) {
                        let accepted = await review(.init(fidelity: prepared.fidelity))
                        try Task.checkCancellation()
                        guard accepted else { return .init(failure: .fidelityRequiresReview) }
                    }
                    input.work = .publish(prepared)
                case .finished(let outcome): return outcome
                }
            }
        } catch is CancellationError {
            return .init(failure: .cancelled)
        } catch let error as OperationError where error.code == .cancelled {
            return .init(failure: .cancelled)
        }
    }
}

extension ReaderDocumentService {
    func performT101(_ request: OperationRequest, input: Input) async throws -> ResultValue {
        try await withTaskCancellationHandler {
            try await perform(request, input: input)
        } onCancel: {
            Task { await self.cancel(request.operationID) }
        }
    }

    func withT101Source<Value: Sendable>(_ request: OperationRequest, permissions: [PermissionAction],
                               body: (DocumentSession, CommittedWorkerSnapshot) async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let session = try await current(request)
        guard !session.permissionSnapshot.locked else { throw OperationError(code: .passwordRequired) }
        guard !session.permissionSnapshot.encrypted else { throw OperationError(code: .unsupportedContent) }
        for permission in permissions { try session.permissionSnapshot.authorize(permission) }
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: request.expectedRevisionID, operationID: request.operationID)
        let result: Result<Value, any Error>
        do { result = .success(try await body(session, source)) }
        catch { result = .failure(error) }
        if !(await close(source.handle)) {
            cleanupUncertain = true
            if case .failure = result { throw OperationError(code: .recoveryRequired) }
        }
        return try result.get()
    }

    func t101Selection(_ source: CommittedWorkerSnapshot, ordinals: [Int], limit: Int) throws -> ConversionSelection {
        let pages = source.revision.pageManifest.pageIDs
        guard !ordinals.isEmpty, ordinals.allSatisfy({ pages.indices.contains($0) }) else {
            throw OperationError(code: .unsupportedContent)
        }
        guard ordinals.count <= limit else { throw OperationError(code: .resourceLimit) }
        return .init(source: .init(sessionID: source.source.sessionID, revisionID: source.source.revision.revisionID),
                     range: .init(pageIDs: ordinals.map { pages[$0] }))
    }

    func createT101Stage() async throws -> ReaderRevisionIO.Stage {
        let root = workspaceURL
        do { return try await Task.detached { try ReaderRevisionIO.create(root: root) }.value }
        catch {
            if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }
            throw error
        }
    }

    func cleanupT101Stage(_ stage: ReaderRevisionIO.Stage) async -> Bool {
        let cleaned = await Task.detached { ReaderRevisionIO.cleanup(stage) }.value
        if !cleaned { cleanupUncertain = true }
        return cleaned
    }

    func requireT101Drain(submitted: Bool, stage: ReaderRevisionIO.Stage?) async throws {
        guard submitted, !client.foundationDrained else { return }
        cleanupUncertain = true
        if let stage { _ = await close(stage.handle) }
        throw OperationError(code: .recoveryRequired)
    }

    func t101Pass(_ request: OperationRequest, source: CommittedWorkerSnapshot, phase: FoundationStagePhase,
                  detail: T101StageInput, reporter: SchedulerReporter,
                  ocrProgress: OCRCoordinator.Report? = nil) async throws -> (T101StageResult, [Data]) {
        try Task.checkCancellation()
        let stage = phase == .ocrCapabilities ? nil : try await createT101Stage()
        let result: Result<(T101StageResult, [Data]), any Error>
        var submitted = false
        do {
            var wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: request, sources: [source.source],
                stage: .init(stageID: UUID(), resourceIdentifier: stage?.identity ?? source.source.identity.resourceIdentifier,
                             byteLimit: WorkerTransportCodec.maximumStageBytes)), manifest: source.revision.pageManifest, phase: phase)
            wire.conversion = detail
            _ = await reporter.report(.phaseStarted(.worker))
            submitted = true
            let reply = try await client.execute(wire, credential: nil, sources: [source.handle],
                stages: stage.map { [$0.handle] } ?? [], ocrProgress: ocrProgress)
            _ = await reporter.report(.phaseStarted(.validation))
            try reply.validate(for: wire)
            guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
            if let error = reply.error { throw error }
            guard let value = reply.conversion else { throw OperationError(code: .verificationFailed) }
            let artifacts: [Data]
            if let receipt = reply.stage, let stage, let manifest = value.artifacts {
                let container = try await ReaderRevisionIO.rasterBytes(source, stage: stage, receipt: receipt).bytes
                artifacts = try await Task.detached { try T101Publication.split(container, manifest: manifest) }.value
            } else { artifacts = [] }
            try Task.checkCancellation()
            result = .success((value, artifacts))
        } catch { result = .failure(error) }
        try await requireT101Drain(submitted: submitted, stage: stage)
        if let stage, !(await cleanupT101Stage(stage)) { throw OperationError(code: .recoveryRequired) }
        return try result.get()
    }

    func stageT101Artifact(_ bytes: Data, hash: String) async throws -> ReaderRevisionIO.Stage {
        let stage = try await createT101Stage()
        do {
            try await Task.detached {
                try stage.handle.write(contentsOf: bytes)
                try stage.handle.synchronize()
                try stage.file.validate(stage.handle)
                let readback = try FoundationStageHostIO.read(stage.handle, limit: Int64(bytes.count))
                guard readback == bytes, FoundationStageHostIO.hash(readback) == hash else {
                    throw OperationError(code: .verificationFailed)
                }
            }.value
            return stage
        } catch {
            guard await cleanupT101Stage(stage) else { throw OperationError(code: .recoveryRequired) }
            throw error
        }
    }

    func executeT101Export(_ envelope: OperationRequest, input: ConversionCoordinator.Input,
                           reporter: SchedulerReporter) async throws -> ConversionCoordinator.Progress {
        let request = input.operation
        guard request.sessionID == envelope.sessionID, request.expectedRevisionID == envelope.expectedRevisionID else {
            throw OperationError(code: .revisionConflict)
        }
        let format = input.options.format
        guard input.destination.bookmark.isEmpty, let chosen = input.destination.selectedOutputURL, chosen.isFileURL else {
            throw OperationError(code: .permissionDenied)
        }
        let suffix = chosen.pathExtension.lowercased()
        guard suffix == format.rawValue || (format == .jpeg && suffix == "jpg") || (format == .tiff && suffix == "tif") else {
            throw OperationError(code: .unsupportedFormat)
        }
        let progress: ConversionCoordinator.Progress = try await withT101Source(request, permissions: [.convert]) { session, source in
            _ = try await selectedSource(session, operationID: request.operationID)
            if case .publish(let prepared, let captureHTMLReceipts) = input.work {
                guard prepared.binding == source.source.revision else { throw OperationError(code: .revisionConflict) }
                if captureHTMLReceipts {
                    guard format == .html, prepared.artifacts.count == input.pages.count + 1 else {
                        throw OperationError(code: .verificationFailed)
                    }
                }
                _ = await reporter.report(.phaseStarted(.publication))
                return .finished(await publishT101(prepared.artifacts, format: format, chosen: chosen, selection: input.destination,
                    request: request, session: session, binding: source.source.revision, captureHTMLReceipts: captureHTMLReceipts))
            }
            let selection = try t101Selection(source, ordinals: input.pages, limit: 100)
            let command = ConvertCommand(selection: selection, targetFormat: format, profile: ConversionRegistry.profile(format),
                                         options: input.options, lossReport: nil, fidelityConsent: nil)
            var detail = T101StageInput(export: command)
            if case .confirmedTable(let binding, let token) = input.work {
                guard binding == source.source.revision else { throw OperationError(code: .revisionConflict) }
                detail.confirmation = token
            }
            let (value, artifacts) = try await t101Pass(request, source: source, phase: .conversionExport, detail: detail, reporter: reporter)
            if value.kind == .table {
                guard detail.confirmation == nil, let token = value.confirmation, let lines = value.reviewLines,
                      !lines.isEmpty, artifacts.isEmpty else {
                    throw OperationError(code: .verificationFailed)
                }
                return .table(source.source.revision, lines, token)
            }
            guard value.kind == .artifacts, let fidelity = value.fidelity else { throw OperationError(code: .verificationFailed) }
            return .prepared(.init(binding: source.source.revision, artifacts: artifacts, fidelity: fidelity))
        }
        if case .finished(var outcome) = progress {
            if cleanupUncertain {
                if outcome.saved.isEmpty { outcome.failure = .recoveryRequired }
                else { outcome.cleanupWarning = .recoveryRequired }
            }
            return .finished(outcome)
        }
        guard client.foundationDrained, !cleanupUncertain else { throw OperationError(code: .recoveryRequired) }
        return progress
    }

    private func publishT101(_ artifacts: [Data], format: ConversionFormat, chosen: URL, selection: FileAccessSelection,
                             request: OperationRequest, session: DocumentSession, binding: RevisionBinding,
                             captureHTMLReceipts: Bool) async -> ConversionCoordinator.Outcome {
        var outcome = ConversionCoordinator.Outcome()
        let base = chosen.deletingPathExtension().lastPathComponent
        let parent = chosen.deletingLastPathComponent()
        let directory = parent.appendingPathComponent(base + "_files", isDirectory: true)
        var folder: OutputHTMLFolder?
        var failedName = chosen.lastPathComponent
        do {
            try Task.checkCancellation()
            _ = try await selectedSource(session, operationID: request.operationID)
            guard try await current(request) == session else { throw OperationError(code: .revisionConflict) }
            let items: [(URL, Data)]
            if format == .html {
                guard let html = artifacts.first else {
                    throw OperationError(code: .verificationFailed)
                }
                let localImages = artifacts.dropFirst().enumerated().map { (directory.appendingPathComponent("page-\($0.offset + 1).png"), $0.element) }
                let directoryName = directory.lastPathComponent
                let names = localImages.map { $0.0.lastPathComponent }
                let rewritten = try await Task.detached {
                    guard let markup = String(data: html, encoding: .utf8) else { throw OperationError(code: .verificationFailed) }
                    return try T101Publication.rewrite(markup, directory: directoryName, names: names)
                }.value
                failedName = directory.lastPathComponent
                try Task.checkCancellation()
                if captureHTMLReceipts, try await current(request) != session {
                    throw OperationError(code: .revisionConflict)
                }
                folder = try await exporter.prepareHTMLFolder(selection, operationID: request.operationID)
                items = [(chosen, rewritten)] + localImages
            } else if artifacts.count == 1 {
                items = [(chosen, artifacts[0])]
            } else {
                items = artifacts.enumerated().map { index, bytes in
                    (parent.appendingPathComponent("\(base)-\(index + 1).\(chosen.pathExtension)"), bytes)
                }
            }
            for (index, item) in items.enumerated() {
                let (url, bytes) = item
                failedName = url.lastPathComponent
                try Task.checkCancellation()
                let operationID = captureHTMLReceipts ? UUID() : request.operationID
                let selected = try await selectedSource(session, operationID: operationID)
                let hash = await Task.detached { FoundationStageHostIO.hash(bytes) }.value
                let stage = try await stageT101Artifact(bytes, hash: hash)
                let result: Result<Void, any Error>
                do {
                    if captureHTMLReceipts, try await current(request) != session {
                        throw OperationError(code: .revisionConflict)
                    }
                    try Task.checkCancellation()
                    let transactionID = captureHTMLReceipts ? operationID : UUID()
                    let receipt = try await exporter.publish(.init(transactionID: transactionID, source: selected.0,
                        expectedSource: selected.1, destination: folder != nil || url == chosen ? selection : .init(id: UUID(), selectedURL: url, role: .outputWrite),
                        artifact: .init(url: stage.url, sha256: hash, byteCount: Int64(bytes.count), verificationID: operationID),
                        intent: .newCopy, reportCleanupWarning: true,
                        htmlTarget: folder.map { .init(folder: $0, page: index == 0 ? nil : index) }))
                    if receipt.cleanupWarning != nil { cleanupUncertain = true }
                    do {
                        if folder != nil {
                            guard receipt.outputSHA256 == hash, receipt.byteCount == Int64(bytes.count) else {
                                throw OperationError(code: .verificationFailed)
                            }
                            if captureHTMLReceipts {
                                guard receipt.transactionID == transactionID, receipt.destinationSelectionID == selection.id,
                                      receipt.outputResourceIdentity != nil, receipt.backupURL == nil else {
                                    throw OperationError(code: .verificationFailed)
                                }
                                outcome.htmlPublications.append(.init(name: url.lastPathComponent,
                                    operationID: transactionID, receipt: receipt))
                            }
                        } else {
                            try await Task.detached { try T101Publication.readback(url, bytes: bytes, receipt: receipt) }.value
                        }
                    } catch {
                        recordEditorPublicationForInspection(session: session.sessionID, revision: binding, receipt: receipt)
                        throw OperationError(code: .recoveryRequired)
                    }
                    outcome.saved.append(url)
                    #if DEBUG
                    await editorStageWillClean(stage.url)
                    #endif
                    result = .success(())
                } catch { result = .failure(error) }
                _ = await cleanupT101Stage(stage)
                try result.get()
                if cleanupUncertain {
                    outcome.cleanupWarning = .recoveryRequired
                    if items.indices.contains(index + 1) {
                        outcome.failure = .recoveryRequired
                        outcome.failedName = items[index + 1].0.lastPathComponent
                    }
                    break
                }
            }
        } catch {
            let preparation = error as? OutputHTMLPreparationFailure
            let cause = preparation?.underlying ?? error
            outcome.failure = (cause as? OperationError)?.code ?? (cause is CancellationError ? .cancelled : .verificationFailed)
            outcome.failedName = preparation?.name ?? failedName
            if let name = preparation?.possiblyRetainedFolderName {
                outcome.htmlFolderResidue = .init(name: name, disposition: .possiblyRetained)
            }
            if format == .html && outcome.failure == .recoveryRequired {
                cleanupUncertain = true
                if folder != nil { outcome.cleanupWarning = .recoveryRequired }
            }
        }
        if let failure = outcome.failure, folder != nil {
            outcome.htmlFolderResidue = .init(name: directory.lastPathComponent,
                disposition: failure == .recoveryRequired ? .possiblyRetained : .confirmedInstalled)
        }
        return outcome
    }
}

nonisolated enum T101Publication {
    static func split(_ container: Data, manifest: [T101Artifact]) throws -> [Data] {
        guard (1...101).contains(manifest.count) else { throw OperationError(code: .verificationFailed) }
        var offset = 0
        let artifacts = try manifest.map { entry in
            guard entry.byteCount > 0, entry.byteCount <= container.count - offset else { throw OperationError(code: .verificationFailed) }
            let bytes = container.subdata(in: offset..<(offset + entry.byteCount))
            offset += entry.byteCount
            guard FoundationStageHostIO.hash(bytes) == entry.sha256 else { throw OperationError(code: .verificationFailed) }
            return bytes
        }
        guard offset == container.count else { throw OperationError(code: .verificationFailed) }
        return artifacts
    }

    static func rewrite(_ markup: String, directory: String, names: [String]) throws -> Data {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let path = directory.addingPercentEncoding(withAllowedCharacters: safe) else { throw OperationError(code: .verificationFailed) }
        var rewritten = markup
        for name in names {
            let original = "src=\"\(name)\""
            guard rewritten.components(separatedBy: original).count == 2 else { throw OperationError(code: .verificationFailed) }
            rewritten = rewritten.replacingOccurrences(of: original, with: "src=\"\(path)/\(name)\"")
        }
        return Data(rewritten.utf8)
    }

    static func readback(_ url: URL, bytes: Data, receipt: OutputPublicationReceipt) throws {
        let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw OperationError(code: .verificationFailed) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == receipt.byteCount,
              let actual = try? FoundationStageHostIO.read(handle, limit: receipt.byteCount), actual == bytes,
              FoundationStageHostIO.hash(actual) == receipt.outputSHA256 else { throw OperationError(code: .verificationFailed) }
        try handle.close()
    }

}
