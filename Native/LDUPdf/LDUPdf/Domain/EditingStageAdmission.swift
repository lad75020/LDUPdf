import CryptoKit
import Foundation

// Closed v2 authoring families. These values grant no file or native authority;
// each production service still observes the exact captured descriptor bytes.
extension FoundationStagePhase {
    nonisolated var isTextStage: Bool { self == .textInspect || self == .textPreview || self == .textEdit }
    nonisolated var isImageStage: Bool { self == .imageInspect || self == .imageEdit || self == .imageExtract }
    nonisolated var isLinkAttachmentStage: Bool { self == .contentInspect || self == .contentEdit }
    nonisolated var isEditingStage: Bool {
        isTextStage || isImageStage || isLinkAttachmentStage || self == .presentationInspect || self == .presentationEdit
    }
}

extension FoundationStageRequest {
    /// Check presence, including empty side maps, before any family dispatch.
    nonisolated func validateEditingSidebands() throws {
        guard phase.isTextStage || textEditing == nil,
              phase.isImageStage || (imageResources == nil && imageExtractionDestinationID == nil),
              phase.isLinkAttachmentStage || linkAttachmentResources == nil,
              phase == .presentationEdit || presentation == nil,
              phase == .pageTransform || pageTransform == nil else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    nonisolated func validateEditing() throws {
        if case .review(let command) = transport.operation.command {
            try ReviewStageAdmission.validate(self, command: command)
            return
        }
        guard phase.isEditingStage, readerBookmarks == nil, readerRender == nil,
              !manifest.pageIDs.isEmpty, manifest.pageIDs.count <= 1_000,
              transport.sources.count == 1, (transport.operation.additionalSources ?? []).isEmpty,
              transport.operation.consentReceipt == nil,
              case .content(let command) = transport.operation.command else {
            throw OperationError(code: .unsupportedContent)
        }
        #if DEBUG
        guard redaction == nil else { throw OperationError(code: .unsupportedContent) }
        #endif
        if let output = transport.operation.outputIntent {
            guard phase.requiresStage, output.intent == .newCopy, output.input == transport.sources[0].revision else {
                throw OperationError(code: .permissionDenied)
            }
        }
        if let consent {
            let action: PermissionAction = phase == .imageExtract ? .extract : .edit
            guard phase.requiresStage, consent.request == transport.operation,
                  consent.input == transport.sources[0].revision, consent.action == action else {
                throw OperationError(code: .permissionDenied)
            }
        }
        if phase.isTextStage { try validateText(command); return }
        if phase.isImageStage { try validateImage(command); return }
        if phase.isLinkAttachmentStage {
            if case .addAttachment = command {
                guard phase == .contentEdit else { throw OperationError(code: .unsupportedContent) }
            } else if !(linkAttachmentResources ?? []).isEmpty { throw OperationError(code: .unsupportedContent) }
            try LinkAttachmentWireAdmission.validate(operation: transport.operation, manifest: manifest,
                resources: linkAttachmentResources ?? [], mutation: phase == .contentEdit)
            switch command {
            case .changeLink(let token, _), .removeElement(let token): try validateEditingSelection(token)
            default: break
            }
            return
        }
        if phase == .presentationInspect {
            guard presentation == nil, consent == nil, transport.operation.outputIntent == nil,
                  case .hitTest(let page, _) = command else { throw OperationError(code: .unsupportedContent) }
            try validateEditingPage(page)
            return
        }
        try validatePresentation()
        if let previous = presentation?.previous {
            guard previous.binding.sessionID == transport.operation.sessionID,
                  previous.binding.revisionID == transport.operation.expectedRevisionID else {
                throw OperationError(code: .revisionConflict)
            }
            if case .imported(let selectors) = previous.origin {
                for selector in selectors { try validateEditingSelection(selector.token) }
            }
        }
    }

    nonisolated private func validateText(_ command: EditingCommand) throws {
        guard let options = textEditing, transport.operation.outputIntent == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        switch command {
        case .hitTest(let page, _):
            guard phase == .textInspect, options == T033TextOptions(), consent == nil else {
                throw OperationError(code: .unsupportedContent)
            }
            try validateEditingPage(page)
            return
        case .addText(let page, _, _, let style):
            guard style != nil, options.font != nil, options.frame != nil else {
                throw OperationError(code: .unsupportedContent)
            }
            try validateEditingPage(page)
        case .changeText(let token, _), .formatText(let token, _):
            guard options.frame != nil else { throw OperationError(code: .unsupportedContent) }
            try validateEditingSelection(token)
        case .removeElement(let token):
            guard phase == .textEdit, options == T033TextOptions() else { throw OperationError(code: .unsupportedContent) }
            try validateEditingSelection(token)
            return
        default: throw OperationError(code: .unsupportedContent)
        }
        guard phase == (options.previewOnly ? .textPreview : .textEdit) else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    nonisolated private func validateImage(_ command: EditingCommand) throws {
        let resourceID: UUID?
        switch (phase, command) {
        case (.imageInspect, .hitTest(let page, _)):
            try validateEditingPage(page); resourceID = nil
        case (.imageEdit, .addImage(let page, _, let id)):
            try validateEditingPage(page); resourceID = id
        case (.imageEdit, .replaceImage(let token, let id)):
            try validateEditingSelection(token); resourceID = id
        case (.imageEdit, .cropImage(let token, _)), (.imageEdit, .rotateImage(let token, _)),
             (.imageEdit, .moveImage(let token, _)), (.imageEdit, .removeElement(let token)),
             (.imageExtract, .extractImage(let token)):
            try validateEditingSelection(token); resourceID = nil
        default: throw OperationError(code: .unsupportedContent)
        }
        if let resourceID {
            guard let resources = imageResources, resources.count == 1, resources[0].resourceID == resourceID else {
                throw OperationError(code: .permissionDenied)
            }
        } else if imageResources != nil { throw OperationError(code: .unsupportedContent) }
        if phase == .imageExtract {
            guard imageExtractionDestinationID != nil else { throw OperationError(code: .permissionDenied) }
        } else if imageExtractionDestinationID != nil { throw OperationError(code: .unsupportedContent) }
    }

    nonisolated private func validateEditingPage(_ page: PageID) throws {
        guard manifest.pageIDs.contains(page) else { throw OperationError(code: .revisionConflict) }
    }
    nonisolated private func validateEditingSelection(_ token: SelectionToken) throws {
        _ = try ContentSelector(token: token)
        guard token.sessionID == transport.operation.sessionID,
              token.revisionID == transport.operation.expectedRevisionID else {
            throw OperationError(code: .revisionConflict)
        }
        try validateEditingPage(token.pageID)
        // The service first checks actual bytes against the descriptor, then
        // recomputes the fingerprint/locator/geometry from the live source.
    }
    nonisolated var editingContext: SelectionContext {
        let operation = transport.operation
        return SelectionContext(sessionID: operation.sessionID, revisionID: operation.expectedRevisionID,
            pages: manifest.pageIDs.map { page in
                let binding = transport.sources[0].revision.contentHash + ":" + operation.sessionID.rawValue.uuidString
                    + ":" + operation.expectedRevisionID.rawValue.uuidString + ":" + page.rawValue.uuidString
                let hash = SHA256.hash(data: Data(binding.utf8)).map { String(format: "%02x", $0) }.joined()
                return PageContentIdentity(pageID: page, contentFingerprint: hash)
            })
    }
}

extension FoundationStageReply {
    /// Shared with the kernel AFTER it has the actual bounded write receipt.
    /// Full validate(for:) separately requires real descriptor-close/drain proof.
    nonisolated func validateEditingPayload(for request: FoundationStageRequest) throws {
        guard reviewComments == nil, pageTransform == nil, comparison == nil, (request.phase == .presentationInspect || importedPresentations == nil),
              request.phase.isEditingStage, readerQuery == nil, readerBookmarks == nil,
              readerDescription == nil, readerRender == nil else { throw OperationError(code: .verificationFailed) }
        #if DEBUG
        guard redactionReview == nil, redactionVerification == nil else { throw OperationError(code: .verificationFailed) }
        #endif
        if error != nil {
            guard inspection == nil, stage == nil, textEditing == nil, imageElement == nil,
                  imageExtraction == nil, contentElements == nil, importedPresentations == nil else { throw OperationError(code: .verificationFailed) }
            return
        }
        guard let inspection else { throw OperationError(code: .verificationFailed) }
        try inspection.validate(for: request)
        if request.phase.requiresStage {
            guard let stage, stage.byteCount > 0, stage.byteCount <= request.transport.stage.byteLimit,
                  stage.byteCount <= WorkerTransportCodec.maximumStageBytes else {
                throw OperationError(code: .verificationFailed)
            }
            try FoundationValueAdmission.hash(stage.contentHash)
        } else if stage != nil { throw OperationError(code: .verificationFailed) }

        if request.phase == .presentationInspect {
            guard textEditing == nil, imageElement == nil, imageExtraction == nil, contentElements == nil,
                  let importedPresentations, importedPresentations.count <= 64,
                  Set(importedPresentations.map { $0.selector.token.engineObjectLocator }).count == importedPresentations.count else {
                throw OperationError(code: .verificationFailed)
            }
            for row in importedPresentations { try row.validate(for: request) }
            return
        }
        if request.phase.isTextStage {
            guard let textEditing, imageElement == nil, imageExtraction == nil, contentElements == nil else {
                throw OperationError(code: .verificationFailed)
            }
            switch request.phase {
            case .textInspect:
                guard textEditing.preview == nil, textEditing.elements.count <= 1,
                      case .content(.hitTest(let page, _)) = request.transport.operation.command else {
                    throw OperationError(code: .verificationFailed)
                }
                for element in textEditing.elements { try validateEditingElement(element, kind: .text, page: page, request: request) }
            case .textPreview:
                guard textEditing.elements.isEmpty, textEditing.preview != nil else { throw OperationError(code: .verificationFailed) }
            case .textEdit:
                guard textEditing.elements.isEmpty, textEditing.preview == nil else { throw OperationError(code: .verificationFailed) }
            default: throw OperationError(code: .verificationFailed)
            }
            return
        }
        guard textEditing == nil else { throw OperationError(code: .verificationFailed) }
        if request.phase == .imageInspect {
            guard let imageElement, imageExtraction == nil, contentElements == nil,
                  case .content(.hitTest(let page, _)) = request.transport.operation.command else {
                throw OperationError(code: .verificationFailed)
            }
            try validateEditingElement(imageElement, kind: .image, page: page, request: request)
            return
        }
        guard imageElement == nil else { throw OperationError(code: .verificationFailed) }
        if request.phase == .imageExtract {
            guard let imageExtraction, let stage, contentElements == nil,
                  imageExtraction.destinationSelectionID == request.imageExtractionDestinationID,
                  Int64(imageExtraction.byteCount) == stage.byteCount, imageExtraction.sha256 == stage.contentHash else {
                throw OperationError(code: .verificationFailed)
            }
            return
        }
        guard imageExtraction == nil else { throw OperationError(code: .verificationFailed) }
        if request.phase == .contentInspect {
            guard let contentElements else { throw OperationError(code: .verificationFailed) }
            try LinkAttachmentWireAdmission.validateInspection(contentElements,
                sourceHash: request.transport.sources[0].revision.contentHash,
                operation: request.transport.operation, manifest: request.manifest)
        } else if contentElements != nil { throw OperationError(code: .verificationFailed) }
    }

    nonisolated private func validateEditingElement(_ element: ContentElement, kind: EditingElementKind,
                                                   page: PageID, request: FoundationStageRequest) throws {
        guard element.kind == kind, element.token.pageID == page else { throw OperationError(code: .verificationFailed) }
        try element.validate(in: request.editingContext)
    }
}
