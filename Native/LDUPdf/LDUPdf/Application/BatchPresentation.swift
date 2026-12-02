import Foundation

extension BatchCoordinator {
    func editPresentation(_ input: JobInput, job: BatchJob, session: DocumentSession, selections: Selections,
                          output: FileAccessSelection, into attempt: inout Attempt) async throws {
        let operation = job.intent.operation
        let removal: (PresentationKindValue, UUID)?
        switch operation {
        case .removeWatermark(let id): removal = (.watermark, id)
        case .removeBackground(let id): removal = (.background, id)
        case .removeHeader(let id): removal = (.header, id)
        case .removeFooter(let id): removal = (.footer, id)
        case .removeBates(let id): removal = (.bates, id)
        default: removal = nil
        }
        let edit: EditingCommand
        let options: PresentationEditingOptions
        if let (kind, id) = removal {
            // UUID alone does not identify an editable native occurrence.
            guard let previous = selections.presentationRemovals[input.inputID], previous.binding == input.source,
                  previous.spec.kind == kind, previous.spec.elementID == id else {
                throw OperationError(code: .revisionConflict)
            }
            edit = .removePresentation(elementID: id)
            options = try .init(previous: previous)
        } else {
            // The batch wire omits style and placement. Use the caller's
            // explicit native spec, bound to the exact command and entire input.
            guard let spec = selections.presentationAdditions[input.inputID], spec.pageIDs == session.pageIDs,
                  matches(operation, addition: spec) else {
                throw OperationError(code: .unsupportedContent)
            }
            edit = .setPresentation(spec: spec)
            options = try .init()
        }
        try await applyEditor(edit, options: .presentation(options), input: input, job: job, output: output, into: &attempt)
    }

    private func matches(_ operation: BatchOperation, addition spec: PresentationSpecValue) -> Bool {
        switch (operation, spec.kind) {
        case (.addWatermark(let text), .watermark), (.addHeader(let text), .header), (.addFooter(let text), .footer):
            return spec.value.utf8.elementsEqual(text.utf8)
        case (.addBackground(let channels), .background):
            guard let color = spec.color else { return false }
            return channels == [color.red, color.green, color.blue] && color.alpha == 1
        case (.addBates(let prefix, let start, let digits), .bates):
            return spec.batesPrefix == prefix && spec.batesStart == start && spec.batesPadding == digits
                && spec.batesSuffix == ""
        default:
            return false
        }
    }

    func applyEditor(_ edit: EditingCommand, options: EditorOptions, input: JobInput, job: BatchJob,
                     output: FileAccessSelection, into attempt: inout Attempt) async throws {
        let request = command(.content(command: edit), on: input.source)
        let editor = EditorCommand(request: request, options: options)
        let prepared = try await reader.editor(session: input.source.sessionID, revision: input.source.revisionID,
                                                input: .prepare(editor), operationID: UUID())
        guard case .prepared(let warning) = prepared else { throw OperationError(code: .verificationFailed) }
        guard warning == nil else { throw OperationError(code: .fidelityRequiresReview) }
        try Task.checkCancellation()
        let applied = try await reader.editor(session: input.source.sessionID, revision: input.source.revisionID,
            input: .apply(editor, consent: nil), operationID: request.operationID)
        guard case .committed(let session, let delta) = applied, delta.baseRevisionID == input.source.revisionID,
              session.currentRevisionID == delta.newRevisionID else { throw OperationError(code: .verificationFailed) }
        try await publishRevision(session, selected: output, job: job, inputs: [input], into: &attempt)
    }
}
