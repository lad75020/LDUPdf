import Darwin
import Foundation

/// Creation entry point for already selected inputs, destinations and explicit
/// paste snapshots. PDF parsing and composition belong to the signed worker.
@MainActor
final class PDFCreationCoordinator {
    nonisolated struct Selected: Sendable {
        let selection: FileAccessSelection
        let format: ConversionFormat
        var pdf: InspectedPDF? = nil
        var range: OrderedPageRange? = nil
        var frames: [Int]? = nil
        var textLayout: ConversionTextLayout? = nil
        var sheets: [ConversionSheetSelection]? = nil
        var slides: [Int]? = nil
        var htmlImages: [String: FileAccessSelection] = [:]
    }

    nonisolated struct InspectedPDF: Sendable {
        let manifest: PageManifest
        fileprivate let selectionID: UUID
        fileprivate let identity: SourceIdentity
        fileprivate let revision: RevisionBinding

        fileprivate init(manifest: PageManifest, selectionID: UUID, source: WorkerSourceDescriptor) {
            self.manifest = manifest; self.selectionID = selectionID
            identity = source.identity; revision = source.revision
        }
    }

    nonisolated enum Input: Sendable {
        case selected(Selected)
        case blank(width: Double, height: Double)
        case paste(ConversionPasteKind, Data)
    }

    nonisolated struct Review: Sendable {
        let destinationID: UUID
        let candidate: PDFCreationStageResult
    }

    nonisolated struct Published: Sendable {
        let operationID: UUID
        let destinationID: UUID
        let receipt: OutputPublicationReceipt
        let candidate: PDFCreationStageResult
    }

    nonisolated struct Outcome: Sendable {
        let published: [Published]
        let failure: OperationError?
        let failedDestinationID: UUID?
    }

    private nonisolated struct Source: Sendable {
        let selection: FileAccessSelection
        let fingerprint: FileAccessFingerprint
        let descriptor: FileAccessReadDescriptor
        let wire: WorkerSourceDescriptor

        // The operation owns the descriptor actor until the XPC call returns.
        // DocumentWorkerClient duplicates this borrowed FD for transfer.
        func borrow() async throws -> FileHandle {
            try await descriptor.withUnsafeFileDescriptor { FileHandle(fileDescriptor: $0, closeOnDealloc: false) }
        }
    }

    private nonisolated struct Candidate: Sendable {
        let operationID: UUID
        let workspace: PrivateWorkspace
        let artifact: OutputVerifiedFileArtifact
        let verification: PDFCreationStageResult
        let destination: FileAccessSelection
        let sources: [Source]
    }

    private let client: DocumentWorkerClient
    private let grants: FileGrantStore
    private let publisher: OutputPublisher
    private let privateWorkspaceURL: URL
    private let diagnostics: any OutputPublicationDiagnosticSink
    private var active = false

    init(client: DocumentWorkerClient, grants: FileGrantStore, publisher: OutputPublisher,
         privateWorkspaceURL: URL, diagnostics: any OutputPublicationDiagnosticSink) {
        self.client = client; self.grants = grants; self.publisher = publisher
        self.privateWorkspaceURL = privateWorkspaceURL; self.diagnostics = diagnostics
    }

    func inspectPDF(_ selection: FileAccessSelection,
                    expected: (revision: RevisionBinding, identity: SourceIdentity)? = nil) async throws -> InspectedPDF {
        guard !Task.isCancelled else { throw OperationError(code: .cancelled) }
        guard !active else { throw OperationError(code: .resourceLimit) }
        active = true
        defer { active = false }
        let id = UUID()
        var owner: Source?
        let result: Result<InspectedPDF, OperationError>
        do {
            let source = try await prepareSource(selection, operationID: id, revisionID: expected?.revision.revisionID)
            owner = source
            if let expected {
                guard source.wire.revision == expected.revision, source.wire.identity == expected.identity else {
                    throw OperationError(code: .sourceChanged)
                }
            }
            let op = OperationRequest(operationID: id, sessionID: source.wire.sessionID,
                expectedRevisionID: source.wire.revision.revisionID, command: .reader(command: .describe), idempotencyKey: id)
            let request = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: op, sources: [source.wire],
                stage: .init(stageID: UUID(), resourceIdentifier: source.wire.identity.resourceIdentifier,
                    byteLimit: WorkerTransportCodec.maximumStageBytes)),
                manifest: .init(pageIDs: []), phase: .readerInspect)
            let reply = try await client.execute(request, credential: nil, sources: [try await source.borrow()], stages: [])
            if let error = reply.error { throw error }
            guard let description = reply.readerDescription, let inspection = reply.inspection,
                  client.foundationDrained else { throw OperationError(code: .verificationFailed) }
            try inspection.permissions.authorize(.copy)
            try Task.checkCancellation()
            result = .success(.init(manifest: description.manifest, selectionID: selection.id, source: source.wire))
        } catch { result = .failure(Self.mapped(error)) }
        let closed = await Self.closeSources(owner.map { [$0] } ?? [])
        _ = await grants.retireOperation(id)
        guard closed else { throw OperationError(code: .recoveryRequired) }
        return try result.get()
    }

    func create(_ inputs: [Input], combination: ConversionCombination, destinations: [FileAccessSelection],
                requireReview: Bool = false, reportCleanupWarning: Bool = false,
                review: @MainActor ([Review]) async throws -> Bool) async throws -> Outcome {
        guard !Task.isCancelled else { throw OperationError(code: .cancelled) }
        guard !active, (1...WorkerTransportCodec.maximumSources).contains(inputs.count) else {
            throw OperationError(code: .resourceLimit)
        }
        let groups = combination == .combined ? [inputs] : inputs.map { [$0] }
        guard destinations.count == groups.count,
              Set(destinations.map(\.id)).count == destinations.count,
              destinations.allSatisfy({ $0.role == .outputWrite && $0.bookmark.isEmpty && $0.selectedURL?.isFileURL == true }),
              Set(destinations.compactMap { $0.selectedURL?.standardizedFileURL }).count == destinations.count else {
            throw OperationError(code: .permissionDenied)
        }
        active = true
        defer { active = false }
        var candidates: [Candidate] = []
        var published: [Published] = []
        var failure: OperationError?
        var failedDestination: UUID?
        do {
            // Render and verify every output before the first publication.
            for (group, destination) in zip(groups, destinations) {
                candidates.append(try await prepare(group, destination: destination))
            }
            try Task.checkCancellation()
            let disclosures = candidates.map { Review(destinationID: $0.destination.id, candidate: $0.verification) }
            if requireReview || disclosures.contains(where: { $0.candidate.fidelity.joined().contains { $0.state != .observed } }) {
                let accepted = try await review(disclosures)
                try Task.checkCancellation()
                guard accepted else { throw OperationError(code: .fidelityRequiresReview) }
            }
            for candidate in candidates {
                failedDestination = candidate.destination.id
                try Task.checkCancellation()
                let receipt: OutputPublicationReceipt
                if let primary = candidate.sources.first {
                    for source in candidate.sources.dropFirst() {
                        let actual = try await grants.readSnapshot(for: source.selection, operationID: candidate.operationID)
                        guard actual.fingerprint == source.fingerprint else { throw OperationError(code: .sourceChanged) }
                    }
                    receipt = try await publisher.publish(.init(transactionID: candidate.operationID,
                        source: primary.selection, expectedSource: primary.fingerprint, destination: candidate.destination,
                        artifact: candidate.artifact, intent: .newCopy, reportCleanupWarning: reportCleanupWarning))
                } else {
                    receipt = try await publisher.publishCreated(transactionID: candidate.operationID,
                        destination: candidate.destination, artifact: candidate.artifact,
                        reportCleanupWarning: reportCleanupWarning)
                }
                published.append(.init(operationID: candidate.operationID, destinationID: candidate.destination.id,
                    receipt: receipt, candidate: candidate.verification))
                failedDestination = nil
            }
        } catch { failure = Self.mapped(error) }

        for candidate in candidates.reversed() {
            let terminal: PrivateWorkspaceTerminal = failure == nil ? .completed : (failure?.code == .cancelled ? .cancelled : .failed)
            do { _ = try await candidate.workspace.finish(after: terminal) }
            catch { failure = OperationError(code: .recoveryRequired) }
            _ = await grants.retireOperation(candidate.operationID)
        }
        if let failure, published.isEmpty, failure.code != .recoveryRequired { throw failure }
        return Outcome(published: published, failure: failure, failedDestinationID: failedDestination)
    }

    private func prepare(_ group: [Input], destination: FileAccessSelection) async throws -> Candidate {
        let id = UUID()
        let workspace = try await PrivateWorkspace.create(operationID: id, under: privateWorkspaceURL, diagnostics: diagnostics)
        var sources: [Source] = []
        var stageSubmitted = false
        do {
            var inputs: [ConversionInput] = []
            var details: [PDFCreationStageInputs.Detail] = []
            var imageSelections: [FileAccessSelection] = []
            for input in group {
                try Task.checkCancellation()
                switch input {
                case .selected(let selected):
                    let source: Source
                    if let existing = sources.first(where: { $0.selection.id == selected.selection.id }) {
                        guard selected.selection.role == .sourceRead, selected.selection.bookmark.isEmpty,
                              selected.selection.selectedURL == existing.selection.selectedURL else {
                            throw OperationError(code: .permissionDenied)
                        }
                        source = existing
                    } else {
                        source = try await prepareSource(selected.selection, operationID: id, revisionID: selected.pdf?.revision.revisionID)
                        sources.append(source)
                    }
                    let wire = source.wire
                    let binding = OperationSourceBinding(sessionID: wire.sessionID, revisionID: wire.revision.revisionID)
                    let range: ConversionSelection?
                    if selected.format == .pdf {
                        guard let pdf = selected.pdf, pdf.selectionID == selected.selection.id else {
                            throw OperationError(code: .revisionConflict)
                        }
                        guard pdf.identity == wire.identity, pdf.revision == wire.revision else { throw OperationError(code: .sourceChanged) }
                        range = .init(source: binding, range: selected.range ?? .init(pageIDs: pdf.manifest.pageIDs))
                    } else {
                        guard selected.range == nil, selected.pdf == nil else { throw OperationError(code: .unsupportedContent) }
                        range = nil
                    }
                    let text = selected.format == .txt || selected.format == .rtf
                    let oneFrame = selected.format == .png || selected.format == .jpeg
                    if (selected.format == .tiff || selected.format == .gif) && selected.frames == nil {
                        throw OperationError(code: .unsupportedContent)
                    }
                    inputs.append(.init(kind: .selectedFile, resource: .init(resourceID: selected.selection.id,
                        format: selected.format, contentHash: wire.revision.contentHash, byteCount: wire.byteCount),
                        selection: range, frames: selected.frames ?? (oneFrame ? [0] : nil),
                        layout: selected.textLayout ?? (text ? PDFCreationStageInputs.textLayout : nil),
                        sheets: selected.sheets, width: nil, height: nil, pasteKind: nil, userInitiated: nil))
                    guard selected.htmlImages.isEmpty || selected.format == .html else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    guard selected.htmlImages.count <= 128 else { throw OperationError(code: .resourceLimit) }
                    let imageBindings = selected.htmlImages.sorted { $0.key < $1.key }.map { identifier, selection in
                        imageSelections.append(selection)
                        return PDFCreationStageInputs.HTMLImage(identifier: identifier, selectionID: selection.id)
                    }
                    details.append(.init(manifest: selected.pdf?.manifest, paste: nil, slides: selected.slides,
                        htmlImages: imageBindings.isEmpty ? nil : imageBindings))
                case .blank(let width, let height):
                    inputs.append(.init(kind: .blank, resource: nil, selection: nil, frames: nil, layout: nil,
                        sheets: nil, width: width, height: height, pasteKind: nil, userInitiated: nil))
                    details.append(.init(manifest: nil, paste: nil, slides: nil))
                case .paste(let kind, let bytes):
                    guard bytes.count <= PDFCreationStageInputs.maximumPasteBytes else { throw OperationError(code: .resourceLimit) }
                    let format: ConversionFormat = switch kind {
                    case .text: .txt
                    case .image: .png
                    case .pdf: .pdf
                    }
                    inputs.append(.init(kind: .clipboard, resource: .init(resourceID: UUID(), format: format,
                        contentHash: PDFCreationStageInputs.digest(bytes), byteCount: Int64(bytes.count)),
                        selection: nil, frames: nil, layout: nil, sheets: nil,
                        width: nil, height: nil, pasteKind: kind, userInitiated: true))
                    details.append(.init(manifest: nil, paste: bytes, slides: nil))
                }
            }
            // Primary input descriptors keep their input order. Additional
            // images are bound by selection ID and transfer their own read FD.
            for selection in imageSelections {
                if let existing = sources.first(where: { $0.selection.id == selection.id }) {
                    guard selection.role == .sourceRead, selection.bookmark.isEmpty,
                          selection.selectedURL == existing.selection.selectedURL else {
                        throw OperationError(code: .permissionDenied)
                    }
                    continue
                }
                guard sources.count < WorkerTransportCodec.maximumSources else {
                    throw OperationError(code: .resourceLimit)
                }
                sources.append(try await prepareSource(selection, operationID: id))
            }
            let descriptors = sources.map(\.wire)
            let first = descriptors.first
            let stage = try await workspace.creationStage()
            let operation = OperationRequest(operationID: id, sessionID: first?.sessionID ?? .init(rawValue: id),
                expectedRevisionID: first?.revision.revisionID ?? .init(rawValue: id),
                command: .create(.init(inputs: inputs, combination: .combined, targetFormat: .pdf)), idempotencyKey: id,
                additionalSources: descriptors.dropFirst().map { .init(sessionID: $0.sessionID, revisionID: $0.revision.revisionID) })
            let request = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: descriptors,
                stage: .init(stageID: destination.id, resourceIdentifier: stage.identity, byteLimit: WorkerTransportCodec.maximumStageBytes)),
                manifest: .init(pageIDs: []), phase: .pdfCreation, pdfCreation: .init(details: details))
            var handles: [FileHandle] = []
            for source in sources {
                handles.append(try await source.borrow())
            }
            try Task.checkCancellation()
            stageSubmitted = true
            let reply = try await client.execute(request, credential: nil, sources: handles, stages: [stage.handle])
            if let error = reply.error { throw error }
            guard let verification = reply.pdfCreation, client.foundationDrained else { throw OperationError(code: .verificationFailed) }
            let artifactURL = try await workspace.verifiedCreationStage(verification.artifact)
            let closed = await Self.closeSources(sources)
            guard closed else { throw OperationError(code: .recoveryRequired) }
            return Candidate(operationID: id, workspace: workspace,
                artifact: .init(url: artifactURL, sha256: verification.artifact.contentHash,
                    byteCount: verification.artifact.byteCount, verificationID: id),
                verification: verification, destination: destination, sources: sources)
        } catch {
            var clean = await Self.closeSources(sources)

            if stageSubmitted && !client.foundationDrained {
                // No remote close proof: do not unlink a stage that may still be writable.
                clean = false
            } else {
                do { _ = try await workspace.finish(after: Self.mapped(error).code == .cancelled ? .cancelled : .failed) }
                catch { clean = false }
            }
            _ = await grants.retireOperation(id)
            throw clean ? Self.mapped(error) : OperationError(code: .recoveryRequired)
        }
    }

    private func prepareSource(_ selection: FileAccessSelection, operationID: UUID, revisionID: RevisionID? = nil) async throws -> Source {
        let prepared = try await grants.prepareReadDescriptor(for: selection, operationID: operationID)
        let wire = WorkerSourceDescriptor(operationID: operationID, sessionID: .init(rawValue: selection.id),
            revision: .init(revisionID: revisionID ?? .init(rawValue: UUID()), contentHash: prepared.sourceIdentity.contentHash),
            identity: prepared.sourceIdentity, byteCount: prepared.fingerprint.byteCount)
        return .init(selection: selection, fingerprint: prepared.fingerprint, descriptor: prepared.descriptor, wire: wire)
    }

    private static func closeSources(_ sources: [Source]) async -> Bool {
        var clean = true
        for source in sources.reversed() {
            do { try await source.descriptor.close() } catch { clean = false }
        }
        return clean
    }

    private static func mapped(_ error: any Error) -> OperationError {
        if let error = error as? OperationError { return error }
        return OperationError(code: error is CancellationError ? .cancelled : .verificationFailed)
    }


}
