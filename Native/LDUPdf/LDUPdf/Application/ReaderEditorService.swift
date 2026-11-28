import CoreGraphics
import Darwin
import Foundation
import ImageIO

extension ReaderDocumentService {
    #if DEBUG
    private static var editorCommitObserversForQualification: [UUID: @Sendable () async -> Void] = [:]

    static func observeEditorCommitForQualification(operationID: UUID, observer: (@Sendable () async -> Void)?) {
        editorCommitObserversForQualification[operationID] = observer
    }
    #endif

    /// Host-only identity evidence from the exact committed source. It grants no
    /// mutation authority; the ordinary worker must still verify and commit Remove.
    func attachmentRemovalIdentity(_ command: EditorCommand) async throws -> EditorAttachmentRemoval? {
        guard case .content = command.options, case .some(.removeElement) = command.command else { return nil }
        let snapshot = try await presentationSnapshot(session: command.binding.sessionID, revision: command.binding.revisionID)
        try Task.checkCancellation()
        let readback = Task.detached { try EditorHostReadback.attachmentRemoval(command, source: snapshot) }
        let identity = try await withTaskCancellationHandler {
            try await readback.value
        } onCancel: { readback.cancel() }
        try Task.checkCancellation()
        return identity
    }

    /// Uses the existing scheduler, including its cancellation/drain gate. The
    /// describe envelope releases transient resources/previews after each call;
    /// no reservation or SDK object is retained while the user reviews a sheet.
    func editor(session: SessionID, revision: RevisionID, input: EditorServiceInput,
                operationID: UUID) async throws -> EditorServiceResult {
        guard case .editor(let value) = try await perform(localRequest(session, revision, operationID), input: .editor(input)) else {
            throw OperationError(code: .verificationFailed)
        }
        return value
    }

    func executeEditor(_ envelope: OperationRequest, input: EditorServiceInput,
                       reporter: SchedulerReporter) async throws -> EditorServiceResult {
        let session = try await current(envelope)
        _ = try await selectedSource(session, operationID: envelope.operationID)
        let command: EditorCommand?
        switch input {
        case .hit, .metadata: command = nil
        case .prepare(let value), .preview(let value), .apply(let value, _), .extract(let value, _, _): command = value
        }
        if let command {
            guard command.binding == OperationSourceBinding(sessionID: session.sessionID, revisionID: envelope.expectedRevisionID) else {
                throw OperationError(code: .revisionConflict)
            }
        }
        let operation = command?.request ?? OperationRequest(operationID: UUID(), sessionID: session.sessionID,
            expectedRevisionID: envelope.expectedRevisionID, command: .reader(command: .describe), idempotencyKey: UUID())
        let source = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: envelope.expectedRevisionID, operationID: operation.operationID)
        var sourceOwner: FileHandle? = source.handle
        var stage: ReaderRevisionIO.Stage?
        do {
            guard let before = metadata(session.sessionID, binding: source.source.revision) else { throw OperationError(code: .recoveryRequired) }
            let result: EditorServiceResult
            switch input {
            case .metadata:
                let read = try await ReaderRevisionIO.presentationBytes(source)
                result = .metadata(try await Task.detached { try EditorHostReadback.metadata(read.bytes) }.value)
            case .hit(let page, let point, let kind):
                let hit = OperationRequest(operationID: operation.operationID, sessionID: session.sessionID,
                    expectedRevisionID: envelope.expectedRevisionID, command: .content(command: .hitTest(pageID: page, point: point)), idempotencyKey: UUID())
                let phase: FoundationStagePhase = kind == .text ? .textInspect : (kind == .image ? .imageInspect : (kind == .presentation ? .presentationInspect : .contentInspect))
                var wire = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1, operation: hit, sources: [source.source],
                    stage: .init(stageID: UUID(), resourceIdentifier: source.source.identity.resourceIdentifier, byteLimit: WorkerTransportCodec.maximumStageBytes)),
                    manifest: source.revision.pageManifest, phase: phase)
                if kind == .text { wire.textEditing = .init() }
                let reply = try await editorReply(wire, source: source, stage: nil, reporter: reporter)
                if kind == .presentation {
                    guard let observed = reply.importedPresentations else { throw OperationError(code: .verificationFailed) }
                    result = .presentations(observed)
                    break
                }
                let elements: [ContentElement]
                switch kind {
                case .text: elements = reply.textEditing?.elements ?? []
                case .image: elements = reply.imageElement.map { [$0] } ?? []
                case .link: elements = reply.contentElements ?? []
                case .presentation: throw OperationError(code: .verificationFailed)
                }
                result = .elements(elements)
            case .prepare(let command):
                // Policy is inspected from the same actual immutable descriptor.
                // The warning retains the original complete typed command.
                let read = OperationRequest(operationID: operation.operationID, sessionID: session.sessionID,
                    expectedRevisionID: envelope.expectedRevisionID, command: .reader(command: .describe), idempotencyKey: UUID())
                let wire = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1, operation: read, sources: [source.source],
                    stage: .init(stageID: UUID(), resourceIdentifier: source.source.identity.resourceIdentifier, byteLimit: WorkerTransportCodec.maximumStageBytes)),
                    manifest: source.revision.pageManifest, phase: .readerInspect, readerBookmarks: before.bookmarks)
                let reply = try await editorReply(wire, source: source, stage: nil, reporter: reporter)
                guard let inspection = reply.inspection, reply.readerDescription == before.description,
                      reply.readerBookmarks == before.bookmarks else { throw OperationError(code: .verificationFailed) }
                let action: PermissionAction = if case .extractImage = command.command { .extract } else { .edit }
                result = .prepared(try PermissionAuthorizer.warning(for: action, request: command.request, source: source.source, inspection: inspection.policy))
            case .preview(let command):
                let wire = try command.wire(source: source.source, stage: .init(stageID: UUID(),
                    resourceIdentifier: source.source.identity.resourceIdentifier, byteLimit: WorkerTransportCodec.maximumStageBytes),
                    manifest: source.revision.pageManifest, preview: true)
                let reply = try await editorReply(wire, source: source, stage: nil, reporter: reporter)
                guard let preview = reply.textEditing?.preview else { throw OperationError(code: .verificationFailed) }
                result = .preview(preview)
            case .apply(let command, let consent), .extract(let command, _, let consent):
                let extraction: FileAccessSelection?
                if case .extract(_, let destination, _) = input { extraction = destination } else { extraction = nil }
                if extraction != nil {
                    guard case .extractImage = command.command else { throw OperationError(code: .unsupportedContent) }
                    try session.permissionSnapshot.authorize(.extract)
                } else {
                    try session.permissionSnapshot.authorize(.edit)
                    try reserveMetadata()
                    if case .extractImage = command.command { throw OperationError(code: .permissionDenied) }
                }
                // Handled below after distinguishing mutation from extraction.
                result = try await executeEditorStage(envelope, session: session, source: source,
                    before: before, command: command, consent: consent, extraction: extraction,
                    sourceOwner: &sourceOwner, stage: &stage, reporter: reporter)
            }
            // Once the existing store/publisher has completed its point of
            // no return, return the real receipt after cleanup even if a late
            // cancellation arrives. Queries/previews remain cancellation-fenced.
            switch result {
            case .committed, .extracted: break
            default:
                try Task.checkCancellation()
                _ = try await selectedSource(session, operationID: envelope.operationID)
                guard try await current(envelope) == session else { throw OperationError(code: .revisionConflict) }
            }
            if let owner = sourceOwner {
                sourceOwner = nil
                guard await close(owner) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
            }
            if let owned = stage {
                #if DEBUG
                await editorStageWillClean(owned.url)
                #endif
                stage = nil
                guard await Task.detached(operation: { ReaderRevisionIO.cleanup(owned) }).value else {
                    cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
                }
            }
            return result
        } catch {
            let sourceOK = if let sourceOwner { await close(sourceOwner) } else { true }
            let stageOK = if let stage { await Task.detached { ReaderRevisionIO.cleanup(stage) }.value } else { true }
            if !sourceOK || !stageOK { cleanupUncertain = true }
            if cleanupUncertain { throw OperationError(code: .recoveryRequired) }
            throw error
        }
    }

    func editorReply(_ wire: FoundationStageRequest, source: CommittedWorkerSnapshot,
                             stage: ReaderRevisionIO.Stage?, reporter: SchedulerReporter) async throws -> FoundationStageReply {
        try wire.validate()
        _ = await reporter.report(.phaseStarted(.worker))
        let reply = try await client.execute(wire, credential: nil, sources: [source.handle], stages: stage.map { [$0.handle] } ?? [])

        try reply.validate(for: wire)
        if let error = reply.error { throw error }
        guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
        _ = await reporter.report(.phaseStarted(.validation))
        let sourceHash = source.source.revision.contentHash
        try await Task.detached {
            let bytes = try FoundationStageHostIO.read(source.handle, limit: source.source.byteCount)
            guard FoundationStageHostIO.hash(bytes) == sourceHash else { throw OperationError(code: .sourceChanged) }
        }.value
        return reply
    }

    private func executeEditorStage(_ envelope: OperationRequest, session: DocumentSession, source: CommittedWorkerSnapshot,
                                   before: Metadata, command: EditorCommand, consent: SignatureInvalidationConsent?,
                                   extraction: FileAccessSelection?, sourceOwner: inout FileHandle?, stage: inout ReaderRevisionIO.Stage?,
                                   reporter: SchedulerReporter) async throws -> EditorServiceResult {
        let root = workspaceURL
        let made: ReaderRevisionIO.Stage
        do { made = try await Task.detached { try ReaderRevisionIO.create(root: root) }.value }
        catch { if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }; throw error }
        stage = made
        let wire = try command.wire(source: source.source, stage: .init(stageID: UUID(), resourceIdentifier: made.identity,
            byteLimit: WorkerTransportCodec.maximumStageBytes), manifest: source.revision.pageManifest,
            consent: consent, extraction: extraction?.id)
        let reply = try await editorReply(wire, source: source, stage: made, reporter: reporter)
        guard let receipt = reply.stage, let inspection = reply.inspection else { throw OperationError(code: .verificationFailed) }
        try PermissionAuthorizer.authorize(extraction == nil ? .edit : .extract, request: command.request,
            source: source.source, inspection: inspection.policy, consent: consent)
        let bytes = try await ReaderRevisionIO.rasterBytes(source, stage: made, receipt: receipt).bytes
        try Task.checkCancellation()
        _ = try await selectedSource(session, operationID: envelope.operationID)
        guard try await current(envelope) == session else { throw OperationError(code: .revisionConflict) }
        if let destination = extraction {
            guard destination.role == .outputWrite, destination.bookmark.isEmpty, let url = destination.selectedURL,
                  let artifact = reply.imageExtraction, artifact.destinationSelectionID == destination.id else {
                throw OperationError(code: .permissionDenied)
            }
            let suffix = url.pathExtension.lowercased()
            guard artifact.format == .png ? suffix == "png" : ["jpg", "jpeg"].contains(suffix) else {
                throw OperationError(code: .unsupportedFormat)
            }
            try await Task.detached { try EditorHostReadback.extraction(bytes, artifact: artifact) }.value
            let selected = try await selectedSource(session, operationID: envelope.operationID)
            _ = await reporter.report(.phaseStarted(.publication))
            let published = try await exporter.publish(.init(transactionID: envelope.operationID, source: selected.0,
                expectedSource: selected.1, destination: destination,
                artifact: .init(url: made.url, sha256: receipt.contentHash, byteCount: receipt.byteCount,
                    verificationID: command.request.operationID), intent: .newCopy))
            do {
                try await Task.detached { try EditorHostReadback.publishedExtraction(url, expected: bytes, receipt: published) }.value
            } catch {
                recordEditorPublicationForInspection(session: session.sessionID, revision: source.source.revision, receipt: published)
                throw OperationError(code: .recoveryRequired)
            }
            return .extracted(artifact, published)
        }
        guard receipt.contentHash != source.revision.contentHash else { throw OperationError(code: .verificationFailed) }
        let newID = RevisionID(rawValue: UUID())
        let after = try await inspectRevisionCandidate(bytes, revision: newID, session: session,
            manifest: source.revision.pageManifest, before: before, affectedPages: command.affectedPages, editorCommand: command)
        try Task.checkCancellation()
        _ = try await selectedSource(session, operationID: envelope.operationID)
        guard try await current(envelope) == session else { throw OperationError(code: .revisionConflict) }
        try await Task.detached { try made.file.validate(made.handle) }.value
        // Close once before store adoption; keep the exact private leaf/root
        // identity until checked cleanup after commit, as in bookmark editing.
        stage = made.withoutHandle()
        guard await close(made.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
        sourceOwner = nil
        guard await close(source.handle) else { cleanupUncertain = true; throw OperationError(code: .recoveryRequired) }
        try Task.checkCancellation()
        let revision = DocumentRevision(schemaVersion: 1, revisionID: newID, parentRevisionID: envelope.expectedRevisionID,
            contentHash: receipt.contentHash,
            privateRelativePath: .init(rawValue: "snapshots/" + newID.rawValue.uuidString.lowercased() + ".pdf"),
            byteCount: receipt.byteCount, pageManifest: after.description.manifest, createdAt: Date(),
            triggeringOperationID: command.request.operationID, verificationState: .verified)
        let delta = EditDelta(schemaVersion: 1, baseRevisionID: envelope.expectedRevisionID, newRevisionID: newID,
            affectedPageIDs: command.affectedPages, affectedResourceIDs: [], undoRevisionID: envelope.expectedRevisionID,
            preservationReport: command.preservation, warnings: [])
        let committed = try await store.commit(sessionID: session.sessionID, expectedBase: envelope.expectedRevisionID,
            revision: revision, delta: delta, snapshotFile: made.path)
        #if DEBUG
        if let observer = Self.editorCommitObserversForQualification.removeValue(forKey: command.request.operationID) {
            await observer()
        }
        #endif
        descriptions[session.sessionID, default: [:]][newID] = after
        try await Task.detached { try made.file.validate() }.value
        return .committed(committed, delta)
    }

    func inspectRevisionCandidate(_ bytes: Data, revision: RevisionID, session: DocumentSession, manifest: PageManifest,
                                  before: Metadata, affectedPages: [PageID], editorCommand: EditorCommand? = nil) async throws -> Metadata {
        let root = workspaceURL
        let request = localRequest(session.sessionID, revision, UUID())
        let ingress: ReaderImportIO.Ingress
        do { ingress = try await Task.detached { try ReaderImportIO.prepare(bytes, root: root, request: request) }.value }
        catch { if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }; throw error }
        var ingressCleanupAttempted = false
        do {
            // This is the ordinary shipped reader admission, not a preview or a
            // relaxed parser. Out-of-profile candidates never enter the store.
            let wire = FoundationStageRequest(transport: ingress.transport, manifest: manifest, phase: .readerInspect, readerBookmarks: before.bookmarks)
            let reply = try await client.execute(wire, credential: nil, sources: [ingress.handle], stages: [])
            try reply.validate(for: wire)
            if let error = reply.error { throw error }
            guard let description = reply.readerDescription, let bookmarks = reply.readerBookmarks,
                  let inspection = reply.inspection, description.manifest == manifest, bookmarks == before.bookmarks,
                  inspection.permissions == session.permissionSnapshot, client.foundationDrained else { throw OperationError(code: .verificationFailed) }
            try await Task.detached {
                try ReaderImportIO.verify(ingress, expected: bytes, description: description, bookmarks: bookmarks, credential: nil)
                if let editorCommand {
                    try EditorHostReadback.geometry(editorCommand, before: before.description, after: description)
                } else if description.geometry != before.description.geometry {
                    throw OperationError(code: .verificationFailed)
                }
            }.value
            // Metadata inspection alone does not prove ordinary annotation
            // display admission. Exercise the existing real tile preparation on
            // every changed page before adopting otherwise undisplayable bytes.
            let pages = affectedPages.isEmpty ? Array(manifest.pageIDs.prefix(1)) : affectedPages
            for page in pages {
                try await validateEditorDisplay(ingress, page: page, description: description)
            }
            ingressCleanupAttempted = true
            guard await Task.detached(operation: { ReaderImportIO.cleanup(ingress) }).value else {
                cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
            }
            return Metadata(binding: ingress.transport.sources[0].revision,
                description: description, bookmarks: bookmarks)
        } catch {
            if !ingressCleanupAttempted, !(await Task.detached { ReaderImportIO.cleanup(ingress) }.value) { cleanupUncertain = true }
            if cleanupUncertain { throw OperationError(code: .recoveryRequired) }
            throw error
        }
    }
    private func validateEditorDisplay(_ ingress: ReaderImportIO.Ingress, page: PageID,
                                       description: ReaderDocumentDescription) async throws {
        let root = workspaceURL
        let stage: ReaderRevisionIO.Stage
        do { stage = try await Task.detached { try ReaderRevisionIO.create(root: root) }.value }
        catch { if (error as? OperationError)?.code == .recoveryRequired { cleanupUncertain = true }; throw error }
        let result: Result<Void, any Error>
        do {
            let source = ingress.transport.sources[0]
            let request = localRequest(source.sessionID, source.revision.revisionID, source.operationID)
            let viewport = ReaderRenderRequest(pageID: page, pixelWidth: 64, pixelHeight: 64)
            var wire = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: request, sources: [source],
                stage: .init(stageID: UUID(), resourceIdentifier: stage.identity, byteLimit: Int64(viewport.byteCount))),
                manifest: description.manifest, phase: .readerRender)
            wire.readerRender = viewport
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
        guard await Task.detached(operation: { ReaderRevisionIO.cleanup(stage) }).value else {
            cleanupUncertain = true; throw OperationError(code: .recoveryRequired)
        }
        try result.get()
    }

}

/// Independent host readback complements the existing signed family validators;
/// no comparator waivers or successful-producer counters enter this gate.
private nonisolated enum EditorHostReadback {
    static func attachmentRemoval(_ command: EditorCommand, source: ReaderPresentationSnapshot) throws -> EditorAttachmentRemoval? {
        try autoreleasepool {
            try Task.checkCancellation()
            guard case .some(.removeElement(let token)) = command.command else { return nil }
            try source.validate()
            guard command.binding == OperationSourceBinding(sessionID: source.sessionID, revisionID: source.revisionID),
                  FoundationStageHostIO.hash(source.readOnlyData) == source.contentHash else {
                throw OperationError(code: .revisionConflict)
            }
            try token.validate(in: LinkAttachmentWireAdmission.context(sourceHash: source.contentHash,
                operation: command.request, manifest: source.pageManifest))
            let parts = token.engineObjectLocator.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 4, parts[0] == "t035", parts[1] == "annotation",
                  let pageIndex = Int(parts[2]), parts[2] == String(pageIndex),
                  source.pageManifest.pageIDs.indices.contains(pageIndex), source.pageManifest.pageIDs[pageIndex] == token.pageID,
                  let index = Int(parts[3]), (0..<1000).contains(index), parts[3] == String(index),
                  let provider = CGDataProvider(data: source.readOnlyData as CFData), let document = CGPDFDocument(provider),
                  !document.isEncrypted, document.numberOfPages <= 1000,
                  document.numberOfPages == source.pageManifest.pageIDs.count,
                  let page = document.page(at: pageIndex + 1), let dictionary = page.dictionary else {
                throw OperationError(code: .revisionConflict)
            }
            var annotations: CGPDFArrayRef?, selected: CGPDFDictionaryRef?, subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetArray(dictionary, "Annots", &annotations), let annotations,
                  index < CGPDFArrayGetCount(annotations), CGPDFArrayGetDictionary(annotations, index, &selected), let selected,
                  CGPDFDictionaryGetName(selected, "Subtype", &subtype), let subtype else {
                throw OperationError(code: .verificationFailed)
            }
            guard String(cString: subtype) == "FileAttachment" else { return nil }
            var name: CGPDFStringRef?
            let id = CGPDFDictionaryGetString(selected, "NM", &name)
                ? name.flatMap { CGPDFStringCopyTextString($0) }.flatMap { UUID(uuidString: $0 as String) } : nil
            // A local creation's UUID must identify exactly one occurrence.
            // Untagged imported attachments cannot match a local creation row.
            if let id {
                var occurrences = 0, total = 0
                for ordinal in 1...document.numberOfPages {
                    try Task.checkCancellation()
                    guard let dictionary = document.page(at: ordinal)?.dictionary else { throw OperationError(code: .verificationFailed) }
                    var values: CGPDFArrayRef?
                    guard CGPDFDictionaryGetArray(dictionary, "Annots", &values), let values else { continue }
                    total += CGPDFArrayGetCount(values)
                    guard total <= 4096 else { throw OperationError(code: .resourceLimit) }
                    for offset in 0..<CGPDFArrayGetCount(values) {
                        var value: CGPDFDictionaryRef?, raw: CGPDFStringRef?
                        guard CGPDFArrayGetDictionary(values, offset, &value), let value,
                              CGPDFDictionaryGetString(value, "NM", &raw), let raw,
                              let text = CGPDFStringCopyTextString(raw) else { continue }
                        if UUID(uuidString: text as String) == id { occurrences += 1 }
                    }
                }
                guard occurrences == 1 else { return nil }
            }
            return EditorAttachmentRemoval(source: command.binding, operationID: command.request.operationID,
                pageID: token.pageID, annotationID: id)
        }
    }

    static func metadata(_ bytes: Data) throws -> MetadataFieldsValue {
        try autoreleasepool {
            guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider), document.isUnlocked else {
                throw OperationError(code: .invalidPDF)
            }
            guard let info = document.info else { return .init(title: nil, author: nil, subject: nil, keywords: nil) }
            func field(_ key: String) throws -> String? {
                var object: CGPDFObjectRef?
                guard CGPDFDictionaryGetObject(info, key, &object) else { return nil }
                var value: CGPDFStringRef?
                guard CGPDFDictionaryGetString(info, key, &value), let value,
                      let decoded = CGPDFStringCopyTextString(value) else { throw OperationError(code: .unsupportedContent) }
                return decoded as String
            }
            let keywords = try field("Keywords")
            let value = MetadataFieldsValue(title: try field("Title"), author: try field("Author"),
                subject: try field("Subject"), keywords: keywords.map { $0.isEmpty ? [] : [$0] })
            try value.validate(); return value
        }
    }
    static func geometry(_ command: EditorCommand, before: ReaderDocumentDescription, after: ReaderDocumentDescription) throws {
        guard before.manifest == after.manifest, before.geometry.count == after.geometry.count else {
            throw OperationError(code: .verificationFailed)
        }
        for (index, page) in before.manifest.pageIDs.enumerated() {
            let old = before.geometry[index], new = after.geometry[index]
            if case .setPageCrop(let pages, let crop) = command.command, pages.contains(page) {
                guard case .presentation(let options) = command.options, new.cropBox == crop,
                      new.mediaBox == (options.mediaBox ?? old.mediaBox), new.rotationDegrees == old.rotationDegrees else {
                    throw OperationError(code: .verificationFailed)
                }
            } else if old != new { throw OperationError(code: .verificationFailed) }
        }
    }
    static func extraction(_ bytes: Data, artifact: ImageExtractionArtifact) throws {
        guard bytes.count == artifact.byteCount, FoundationStageHostIO.hash(bytes) == artifact.sha256,
              let image = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(image) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == artifact.pixelWidth,
              properties[kCGImagePropertyPixelHeight] as? Int == artifact.pixelHeight else { throw OperationError(code: .verificationFailed) }
        let expected = artifact.format == .png ? "public.png" : "public.jpeg"
        guard CGImageSourceGetType(image) as String? == expected else { throw OperationError(code: .verificationFailed) }
    }
    static func publishedExtraction(_ url: URL, expected: Data, receipt: OutputPublicationReceipt) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw OperationError(code: .recoveryRequired) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        do {
            let actual = try FoundationStageHostIO.read(handle, limit: receipt.byteCount)
            guard actual == expected, FoundationStageHostIO.hash(actual) == receipt.outputSHA256 else { throw OperationError(code: .verificationFailed) }
        } catch { try handle.close(); throw error }
        try handle.close()
    }
}
