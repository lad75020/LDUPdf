import CoreGraphics
import CoreText
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Host-only transient values. No path authority or backend ownership.
nonisolated enum EditorHitKind: String, CaseIterable, Sendable { case text, image, link, presentation }
nonisolated enum EditorResourcePurpose: Sendable, Equatable { case font, image, attachment }
nonisolated enum EditorResourcePayload: Sendable, Equatable {
    case font(T033FontResource), image(SelectedImageResource), attachment(SelectedAttachmentResource)
}
nonisolated struct EditorResource: Sendable, Equatable {
    let binding: OperationSourceBinding
    let purpose: EditorResourcePurpose
    let payload: EditorResourcePayload
    let displayName: String

    func validate(binding: OperationSourceBinding, purpose: EditorResourcePurpose) throws {
        guard self.binding == binding, self.purpose == purpose else { throw OperationError(code: .revisionConflict) }
        switch (purpose, payload) {
        case (.font, .font), (.image, .image), (.attachment, .attachment): break
        default: throw OperationError(code: .permissionDenied)
        }
    }

    /// Exactly one explicit panel selection, bounded before read, no folder scan,
    /// registration, font lookup, normalization or resource UUID fallback.
    @concurrent static func read(_ selection: FileAccessSelection, binding: OperationSourceBinding,
                                 purpose: EditorResourcePurpose) async throws -> Self {
        guard selection.role == .sourceRead, selection.bookmark.isEmpty, let url = selection.selectedURL,
              url.isFileURL else { throw OperationError(code: .permissionDenied) }
        let limit = purpose == .attachment ? LinkAttachmentWireAdmission.maximumInlineResourceBytes : T033FontResource.maximumBytes
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw OperationError(code: .accessRevoked) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let bytes: Data
        do {
            try Task.checkCancellation()
            var before = stat(), after = stat()
            guard fstat(fd, &before) == 0, before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), before.st_size > 0 else {
                throw OperationError(code: .unsupportedContent)
            }
            guard before.st_size <= limit else { throw OperationError(code: .resourceLimit) }
            bytes = try handle.read(upToCount: limit + 1) ?? Data()
            guard bytes.count == before.st_size, fstat(fd, &after) == 0,
                  before.st_dev == after.st_dev, before.st_ino == after.st_ino, before.st_size == after.st_size,
                  before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                  before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
                  before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
                  before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw OperationError(code: .sourceChanged) }
        } catch {
            do { try handle.close() } catch { throw OperationError(code: .recoveryRequired) }
            throw error
        }
        do { try handle.close() } catch { throw OperationError(code: .recoveryRequired) }
        try Task.checkCancellation()
        let payload: EditorResourcePayload, name: String
        switch purpose {
        case .font:
            guard bytes.prefix(4) == Data([0, 1, 0, 0]), let provider = CGDataProvider(data: bytes as CFData),
                  let font = CGFont(provider), let postScriptName = font.postScriptName else {
                throw OperationError(code: .unsupportedContent)
            }
            name = postScriptName as String
            payload = .font(try T033FontResource(referenceID: UUID(), bytes: bytes))
        case .image:
            guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetCount(source) == 1, let type = CGImageSourceGetType(source),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw OperationError(code: .unsupportedContent) }
            let format: ImageArtifactFormat
            if type as String == UTType.png.identifier { format = .png }
            else if type as String == UTType.jpeg.identifier { format = .jpeg }
            else { throw OperationError(code: .unsupportedFormat) }
            payload = .image(try SelectedImageResource(resourceID: UUID(), bytes: bytes, format: format, pixelWidth: width, pixelHeight: height))
            name = url.lastPathComponent
        case .attachment:
            let descriptor = try AttachmentDescriptor(resourceID: UUID(), fileName: url.lastPathComponent, declaredBytes: Int64(bytes.count))
            payload = .attachment(try SelectedAttachmentResource(descriptor: descriptor, bytes: bytes)); name = descriptor.fileName
        }
        return Self(binding: binding, purpose: purpose, payload: payload, displayName: name)
    }
}

nonisolated enum EditorOptions: Sendable, Equatable {
    case text(options: T033TextOptions, resource: EditorResource?)
    case image(resource: EditorResource?)
    case content(resource: EditorResource?)
    case presentation(PresentationEditingOptions)

    static func forRemoval(_ token: SelectionToken) throws -> Self {
        if token.engineObjectLocator.hasPrefix("t033:") { return .text(options: .init(), resource: nil) }
        if token.engineObjectLocator.hasPrefix("t034-image-v1:") { return .image(resource: nil) }
        if token.engineObjectLocator.hasPrefix("t035:annotation:") { return .content(resource: nil) }
        throw OperationError(code: .unsupportedContent)
    }
}

nonisolated struct EditorCommand: Sendable, Equatable {
    let request: OperationRequest
    let options: EditorOptions
    var binding: OperationSourceBinding { .init(sessionID: request.sessionID, revisionID: request.expectedRevisionID) }
    var command: EditingCommand? { if case .content(let value) = request.command { value } else { nil } }

    func acceptingPreview(_ digest: String) throws -> Self {
        guard case .text(let options, let resource) = options else { throw OperationError(code: .unsupportedContent) }
        return Self(request: request, options: .text(options: try T033TextOptions(font: options.font, frame: options.frame,
            acceptedPreview: digest), resource: resource))
    }
    func wire(source: WorkerSourceDescriptor, stage: WorkerStageDescriptor, manifest: PageManifest,
              preview: Bool = false, consent: SignatureInvalidationConsent? = nil,
              extraction: UUID? = nil) throws -> FoundationStageRequest {
        try request.validate()
        guard request.outputIntent == nil, request.consentReceipt == nil, (request.additionalSources ?? []).isEmpty,
              case .content = request.command else { throw OperationError(code: .unsupportedContent) }
        let phase: FoundationStagePhase
        switch options {
        case .text: phase = preview ? .textPreview : .textEdit
        case .image: phase = extraction == nil ? .imageEdit : .imageExtract
        case .content: phase = .contentEdit
        case .presentation: phase = .presentationEdit
        }
        var wire = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1, operation: request, sources: [source], stage: stage),
            manifest: manifest, phase: phase, consent: consent.map(FoundationSignatureConsent.init))
        switch options {
        case .text(let options, let resource):
            if let resource {
                try resource.validate(binding: binding, purpose: .font)
                guard case .font(let font) = resource.payload, font == options.font else { throw OperationError(code: .permissionDenied) }
            } else if options.font != nil { throw OperationError(code: .permissionDenied) }
            wire.textEditing = preview ? try options.reviewing() : options
        case .image(let resource):
            if let resource {
                try resource.validate(binding: binding, purpose: .image)
                guard case .image(let image) = resource.payload else { throw OperationError(code: .permissionDenied) }
                wire.imageResources = [image]
            }
            wire.imageExtractionDestinationID = extraction
        case .content(let resource):
            if let resource {
                try resource.validate(binding: binding, purpose: .attachment)
                guard case .attachment(let attachment) = resource.payload else { throw OperationError(code: .permissionDenied) }
                wire.linkAttachmentResources = [attachment]
            }
        case .presentation(let options): wire.presentation = options
        }
        try wire.validate()
        return wire
    }

    var preservation: PreservationReport {
        // The signed family gate independently verifies every non-intent graph
        // and retained stream. Intentional changed aspects are not called lost
        // or unchanged. Preview/signature refusals never create this delta.
        var preserved: [PreservationAspect] = [.pageOrder, .text, .images, .annotations, .forms, .links, .metadata, .permissions]
        switch command {
        case .setMetadata: preserved.removeAll { $0 == .metadata }
        case .setPresentation, .removePresentation: preserved.removeAll { $0 == .text || $0 == .images }
        default:
            switch options {
            case .text: preserved.removeAll { $0 == .text }
            case .image: preserved.removeAll { $0 == .images }
            case .content: preserved.removeAll { $0 == .links || $0 == .annotations }
            case .presentation: break
            }
        }
        return PreservationReport(preserved: preserved, lost: [])
    }

    var affectedPages: [PageID] {
        switch command {
        case .addText(let page, _, _, _), .addImage(let page, _, _), .addLink(let page, _, _), .addAttachment(let page, _, _): [page]
        case .changeText(let token, _), .formatText(let token, _), .removeElement(let token), .replaceImage(let token, _),
             .cropImage(let token, _), .rotateImage(let token, _), .moveImage(let token, _), .changeLink(let token, _): [token.pageID]
        case .setPresentation(let spec): spec.pageIDs
        case .removePresentation:
            if case .presentation(let options) = options { options.previous?.spec.pageIDs ?? [] } else { [] }
        case .setPageCrop(let pages, _): pages
        default: []
        }
    }
}

nonisolated enum EditorServiceInput: Sendable {
    case metadata
    case hit(page: PageID, point: PDFPoint, kind: EditorHitKind)
    case prepare(EditorCommand)
    case preview(EditorCommand)
    case apply(EditorCommand, consent: SignatureInvalidationConsent?)
    case extract(EditorCommand, destination: FileAccessSelection, consent: SignatureInvalidationConsent?)
}
/// Transient host readback of the selected source occurrence, never worker wire.
nonisolated struct EditorAttachmentRemoval: Sendable {
    let source: OperationSourceBinding
    let operationID: UUID
    let pageID: PageID
    let annotationID: UUID?
}
nonisolated enum EditorServiceResult: Sendable {
    case metadata(MetadataFieldsValue)
    case elements([ContentElement])
    case presentations([ImportedPresentationSelector])
    case prepared(SignatureInvalidationWarning?)
    case preview(T033TextPreview)
    case committed(DocumentSession, EditDelta)
    case extracted(ImageExtractionArtifact, OutputPublicationReceipt)
}
