import Foundation

nonisolated struct ReviewCommitResult: Sendable {
    let session: DocumentSession
    let delta: EditDelta
    /// Added identity, or the first selected OLD identity for erasing. An erased
    /// identity need not exist in the newly committed annotation inventory.
    let annotationID: UUID
    let visualSignature: VisualSignatureValue?
}

/// Uses the existing contentEdit stage/RPC, with the already closed .review
/// command. No new phase, dictionary payload, inventory side map or authority.
nonisolated enum ReviewStageAdmission {
    static func selection(_ command: ReviewCommand) throws -> (page: PageID, id: UUID) {
        try command.validate()
        switch command {
        case .addMarkup(let p, let id, _, _, _, _), .addComment(let p, let id, _, _, _, _, _),
             .addInk(let p, let id, _, _, _, _), .addShape(let p, let id, _, _, _, _),
             .measure(let p, let id, _, _, _), .placeAsset(let p, let id, _, _, _),
             .placeVisualSignature(let p, let id, _, _), .addAttachment(let p, let id, _, _, _): return (p,id)
        case .eraseInk(let p,let ids,_,_):return(p,ids[0])
        default: throw OperationError(code: .unsupportedContent)
        }
    }
    static func validate(_ request: FoundationStageRequest, command: ReviewCommand) throws {
        guard request.phase == .contentEdit, request.consent == nil, request.readerBookmarks == nil, request.readerRender == nil,
              request.textEditing == nil, request.imageResources == nil, request.imageExtractionDestinationID == nil,
              request.presentation == nil, request.transport.sources.count == 1,
              !request.manifest.pageIDs.isEmpty, request.manifest.pageIDs.count <= 1000,
              (request.transport.operation.additionalSources ?? []).isEmpty, request.transport.operation.consentReceipt == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        #if DEBUG
        guard request.redaction == nil else { throw OperationError(code: .unsupportedContent) }
        #endif
        let selected = try selection(command)
        guard request.manifest.pageIDs.contains(selected.page) else { throw OperationError(code: .revisionConflict) }
        let resources = request.linkAttachmentResources ?? []
        switch command {
        case .addAttachment(_, _, _, let resourceID, let name):
            guard resources.count == 1, let resource = resources.first, resource.descriptor.resourceID == resourceID,
                  Array(resource.descriptor.fileName.utf16) == Array(name.utf16),
                  resource.bytes.count <= LinkAttachmentWireAdmission.maximumInlineResourceBytes else { throw OperationError(code: .permissionDenied) }
            _ = try SelectedAttachmentResource(descriptor: resource.descriptor, bytes: resource.bytes)
        default:
            guard request.linkAttachmentResources == nil else { throw OperationError(code: .unsupportedContent) }
        }
        if let output = request.transport.operation.outputIntent {
            guard output.intent == .newCopy, output.input == request.transport.sources[0].revision else { throw OperationError(code: .permissionDenied) }
        }
    }
}
