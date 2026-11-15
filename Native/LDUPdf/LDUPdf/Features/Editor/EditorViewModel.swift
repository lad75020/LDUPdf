import Foundation
import Observation
import CoreGraphics

nonisolated enum EditorTool: String, CaseIterable, Sendable { case text = "Text", image = "Image", link = "Link", attachment = "Attachment", presentation = "Presentation", metadata = "Metadata", geometry = "Page Geometry" }
nonisolated enum EditorAction: String, CaseIterable, Sendable { case add = "Add", change = "Change", format = "Format", remove = "Remove", replace = "Replace", crop = "Crop", rotate = "Rotate", move = "Move" }
nonisolated struct EditorDraft: Equatable, Sendable {
    var tool: EditorTool = .text
    var action: EditorAction = .change
    var text = ""
    var fontName = "Helvetica"
    var fontSize = 14.0
    var red = 0.0, green = 0.0, blue = 0.0
    var alignment: TextAlignmentValue = .left
    var x = 72.0, y = 600.0, width = 240.0, height = 120.0
    var originX = 72.0, originY = 700.0
    var degrees = 90
    var cropX = 0.0, cropY = 0.0, cropWidth = 1.0, cropHeight = 1.0
    var url = "https://example.com"
    var internalLink = false, fitDestination = true
    var targetPage = 1, targetX = 72.0, targetY = 700.0
    var range = "1"
    var presentationKind: PresentationKindValue = .watermark
    var opacity = 1.0
    var prefix = "DOC-", suffix = "", batesStart = 1, batesPadding = 4
    var title = "", author = "", subject = "", keywords = ""
    var changeTitle = false, changeAuthor = false, changeSubject = false, changeKeywords = false
    var resizeMedia = false, mediaWidth = 612.0, mediaHeight = 792.0
    var frame: PDFRect { .init(x: x, y: y, width: width, height: height) }
    var color: PDFColorValue { .init(red: red, green: green, blue: blue, alpha: 1) }
    var style: TextStyleValue { .init(fontName: fontName, fontSize: fontSize, color: color, alignment: alignment) }
}
nonisolated struct EditorPreview: Sendable, Equatable { let command: EditorCommand; let value: T033TextPreview }
nonisolated struct EditorSignatureReview: Sendable {
    let command: EditorCommand
    let destination: FileAccessSelection?
    let warning: SignatureInvalidationWarning
}

/// Owned by one ReaderDocumentState. Immutable worker values only; no SDK graph,
/// worker, scheduler, I/O, persistent resource authority or reverse-command undo.
@MainActor @Observable final class EditorViewModel {
    var visible = false
    var hitKind: EditorHitKind = .text
    var hitX = 100.0
    var hitY = 705.0
    var draft = EditorDraft() { didSet { if oldValue != draft { invalidateReview() } } }
    private(set) var elements: [ContentElement] = []
    private(set) var importedPresentations: [ImportedPresentationSelector] = []
    private(set) var selectedImportedPresentation: ImportedPresentationSelector?
    private(set) var selection: ContentElement?
    private(set) var resource: EditorResource?
    private(set) var preview: EditorPreview?
    private(set) var pendingSignature: EditorSignatureReview?
    private(set) var errorMessage: String?
    private(set) var status = "Choose an element on the page or enter PDF coordinates."
    private(set) var busy = false
    private(set) var selectedPresentationID: UUID?
    private var presentations: [RevisionID: [PresentationElement]] = [:]
    private var selectionGeneration = UUID()
    private var reviewGeneration = UUID()
    private struct ReviewBinding {
        let generation: UUID
        let source: OperationSourceBinding
        let sourceIdentity: SourceIdentity?
        let presentation: UUID
        let page: PageID?
        let draft: EditorDraft
        let resource: EditorResource?
    }
    private var previewBinding: ReviewBinding?
    private var signatureBinding: ReviewBinding?

    var actions: [EditorAction] {
        switch draft.tool {
        case .text: [.add, .change, .format, .remove]
        case .image: [.add, .replace, .crop, .rotate, .move, .remove]
        case .link: [.add, .change, .remove]
        case .attachment: [.add, .remove]
        case .presentation: [.add, .change, .remove]
        case .metadata, .geometry: [.change]
        }
    }
    func show(_ tool: EditorTool = .text) {
        visible = true; draft.tool = tool
        draft.action = tool == .text || tool == .metadata || tool == .geometry ? .change : .add
        hitKind = tool == .presentation ? .presentation : (tool == .image ? .image : (tool == .link || tool == .attachment ? .link : .text))
    }
    func invalidateReview() {
        reviewGeneration = UUID(); preview = nil; pendingSignature = nil
        previewBinding = nil; signatureBinding = nil
    }
    private func reviewBinding(_ reader: ReaderDocumentState) throws -> ReviewBinding {
        guard reader.canRead, let source = binding(reader) else { throw OperationError(code: .revisionConflict) }
        return ReviewBinding(generation: reviewGeneration, source: source, sourceIdentity: reader.model.snapshot.sourceIdentity,
            presentation: reader.presentationID, page: reader.selectedPageID, draft: draft, resource: resource)
    }
    private func validate(_ review: ReviewBinding, reader: ReaderDocumentState) throws {
        guard reader.canRead, review.generation == reviewGeneration, review.source == binding(reader),
              review.sourceIdentity == reader.model.snapshot.sourceIdentity, review.presentation == reader.presentationID,
              review.page == reader.selectedPageID, review.draft == draft, review.resource == resource else {
            throw OperationError(code: .revisionConflict)
        }
    }
    func invalidateSelection() {
        selectionGeneration = UUID(); selection = nil; elements = []; resource = nil
        selectedPresentationID = nil; importedPresentations = []; selectedImportedPresentation = nil; invalidateReview()
    }
    func hide() { visible = false; invalidateSelection() }
    func receive(_ resource: EditorResource, reader: ReaderDocumentState) {
        guard let binding = binding(reader), resource.binding == binding else { record(OperationError(code: .revisionConflict)); return }
        self.resource = resource; invalidateReview()
        if case .font = resource.payload { draft.fontName = resource.displayName }
        status = "Selected \(resource.displayName)"
    }
    func knownPresentations(reader: ReaderDocumentState) -> [PresentationElement] {
        guard let revision = reader.model.snapshot.currentRevisionID else { return [] }
        let current = OperationSourceBinding(sessionID: reader.model.snapshot.sessionID, revisionID: revision)
        return (presentations[revision] ?? []).filter { $0.binding == current }
    }
    /// Called only by the reader's successful bookmark mutation routes. Their
    /// canonical commit has independently verified presentation preservation.
    /// Keep old entries for history; never infer ownership from imported rows.
    func bookmarkCommitted(from before: DocumentSession, to after: DocumentSession) throws {
        guard before.sessionID == after.sessionID, before.sourceIdentity == after.sourceIdentity,
              before.sourceGrantID == after.sourceGrantID, before.importedRevisionID == after.importedRevisionID,
              before.pageIDs == after.pageIDs, let base = before.currentRevisionID, let next = after.currentRevisionID,
              next != base, let revision = after.revisions.first(where: { $0.revisionID == next }),
              revision.parentRevisionID == base, revision.verificationState == .verified else {
            throw OperationError(code: .revisionConflict)
        }
        let oldBinding = OperationSourceBinding(sessionID: before.sessionID, revisionID: base)
        let known = presentations[base] ?? []
        guard known.allSatisfy({ $0.binding == oldBinding }) else { throw OperationError(code: .revisionConflict) }
        presentations[next] = try known.map { try PresentationElement(spec: $0.spec,
            binding: .init(sessionID: after.sessionID, revisionID: next), origin: $0.origin) }
    }
    func choosePresentation(_ value: PresentationElement, reader: ReaderDocumentState) {
        guard knownPresentations(reader: reader).contains(value) else { return }
        invalidateReview(); selectedImportedPresentation = nil; selectedPresentationID = value.spec.elementID
        let spec = value.spec
        draft.tool = .presentation; draft.action = .change; draft.presentationKind = spec.kind; draft.text = spec.value
        draft.range = spec.pageIDs.compactMap { reader.model.snapshot.pageIDs.firstIndex(of: $0).map { String($0 + 1) } }.joined(separator: ",")
        draft.opacity = spec.opacity; draft.prefix = spec.batesPrefix ?? ""; draft.suffix = spec.batesSuffix ?? ""
        draft.batesStart = spec.batesStart ?? 1; draft.batesPadding = spec.batesPadding ?? 4
        if let position = spec.position { draft.originX = position.x; draft.originY = position.y }
        if let style = spec.style { draft.fontName = style.fontName; draft.fontSize = style.fontSize }
        if let color = spec.color ?? spec.style?.color { draft.red = color.red; draft.green = color.green; draft.blue = color.blue }
    }
    func chooseImportedPresentation(_ row: ImportedPresentationSelector, reader: ReaderDocumentState) {
        guard importedPresentations.contains(row), accepts(row.selector.token, reader: reader) else {
            record(OperationError(code: .revisionConflict)); return
        }
        invalidateReview(); selection = nil; selectedPresentationID = nil; selectedImportedPresentation = row
        draft.tool = .presentation; draft.action = .change
        let q = row.selector.token.boundingQuads[0]
        draft.x = q.lowerLeft.x; draft.y = q.lowerLeft.y
        draft.width = q.lowerRight.x - q.lowerLeft.x; draft.height = q.upperLeft.y - q.lowerLeft.y
        draft.range = String((reader.model.snapshot.pageIDs.firstIndex(of: row.selector.token.pageID) ?? 0) + 1)
        status = "Selected imported \(row.primitive.rawValue). Choose its presentation kind and intended values explicitly."
    }
    func choose(_ element: ContentElement, reader: ReaderDocumentState) {
        guard elements.contains(element), accepts(element.token, reader: reader) else { record(OperationError(code: .revisionConflict)); return }
        invalidateReview(); selectedImportedPresentation = nil; selection = element
        // ContentElement.bounds is LOCAL to its object transform. Inspector
        // frames are PAGE points, as are the worker-observed selector quads.
        // Keep the selector itself exact; only the adjustable draft is derived.
        let points = element.token.boundingQuads.flatMap { [$0.lowerLeft, $0.lowerRight, $0.upperRight, $0.upperLeft] }
        let xs = points.map(\.x), ys = points.map(\.y)
        draft.x = xs.min() ?? 0; draft.y = ys.min() ?? 0
        draft.width = (xs.max() ?? 0) - draft.x; draft.height = (ys.max() ?? 0) - draft.y
        switch element.payload {
        case .text(let descriptor):
            draft.tool = .text; draft.action = .change; draft.text = descriptor.text
            draft.fontName = descriptor.style.fontName; draft.fontSize = descriptor.style.fontSize
            draft.alignment = descriptor.style.alignment ?? .left
            if let color = descriptor.style.color { draft.red = color.red; draft.green = color.green; draft.blue = color.blue }
            // The editable layout frame is disclosed and adjustable. Selection
            // geometry itself remains the exact worker quad, without inflation.
            draft.y -= descriptor.style.fontSize; draft.height += 2 * descriptor.style.fontSize
            draft.width = max(draft.width, 240)
            if let page = reader.displayPayload?.pages.first(where: { $0.pageID == element.token.pageID }) {
                let crop = page.geometry.cropBox
                draft.x = max(crop.x, draft.x); draft.y = max(crop.y, draft.y)
                draft.width = min(draft.width, crop.x + crop.width - draft.x)
                draft.height = min(draft.height, crop.y + crop.height - draft.y)
            }
        case .image(let descriptor):
            draft.tool = .image; draft.action = .replace
            draft.cropX = descriptor.crop.x; draft.cropY = descriptor.crop.y
            draft.cropWidth = descriptor.crop.width; draft.cropHeight = descriptor.crop.height
        case .link(let descriptor):
            draft.tool = .link; draft.action = .change
            switch descriptor.target {
            case .web(let url): draft.internalLink = false; draft.url = url
            case .internal(let anchor):
                draft.internalLink = true; draft.fitDestination = anchor.kind == .fit
                draft.targetPage = (reader.model.snapshot.pageIDs.firstIndex(of: anchor.pageID) ?? 0) + 1
                if let point = anchor.point { draft.targetX = point.x; draft.targetY = point.y }
            }
        case .attachment: draft.tool = .attachment; draft.action = .remove
        }
        status = element.editability.editable ? "Selected \(element.kind.rawValue)" : (element.editability.reason ?? "Unsupported selection")
    }
    func hit(reader: ReaderDocumentState, page: PageID? = nil, point: PDFPoint? = nil) async {
        guard !busy, let page = page ?? reader.selectedPageID else { return }
        invalidateSelection()
        let point = point ?? PDFPoint(x: hitX, y: hitY)
        guard let pageValue = reader.displayPayload?.pages.first(where: { $0.pageID == page }),
              (try? ReaderPageTransform.point(point, geometry: pageValue.geometry, in: .init(x: 0, y: 0, width: 1, height: 1))) != nil else {
            record(OperationError(code: .unsupportedContent)); return
        }
        hitX = point.x; hitY = point.y; draft.originX = point.x; draft.originY = point.y
        let ticket = selectionGeneration
        await run {
            let result = try await reader.performEditor(.hit(page: page, point: point, kind: self.hitKind))
            guard ticket == self.selectionGeneration, reader.selectedPageID == page else { throw OperationError(code: .revisionConflict) }
            if case .presentations(let rows) = result {
                self.elements = []; self.selection = nil; self.selectedPresentationID = nil
                self.importedPresentations = rows; self.selectedImportedPresentation = nil
                self.status = rows.isEmpty ? "No supported imported primitive at that point." : "Choose an actual imported row, then choose its presentation kind."
                return
            }
            guard case .elements(let values) = result else { throw OperationError(code: .verificationFailed) }
            self.importedPresentations = []; self.selectedImportedPresentation = nil
            self.elements = values
            // One exact hit may be selected; overlapping candidates are an
            // explicit native button choice, never an arbitrary first object.
            if values.count == 1, let element = values.first { self.choose(element, reader: reader) }
            else { self.status = values.isEmpty ? "No supported element at that point." : "Choose the visible occurrence below." }
        }
    }
    func loadMetadata(reader: ReaderDocumentState) async {
        await run {
            let review = try self.reviewBinding(reader)
            guard case .metadata(let value) = try await reader.performEditor(.metadata) else { throw OperationError(code: .verificationFailed) }
            try self.validate(review, reader: reader)
            self.draft.title = value.title ?? ""; self.draft.author = value.author ?? ""
            self.draft.subject = value.subject ?? ""; self.draft.keywords = value.keywords?.joined(separator: ", ") ?? ""
            self.draft.changeTitle = false; self.draft.changeAuthor = false; self.draft.changeSubject = false; self.draft.changeKeywords = false
            self.status = "Current revision metadata. Select the fields to change; empty is an explicit empty value."
        }
    }
    func submit(reader: ReaderDocumentState) async {
        await run {
            let review = try self.reviewBinding(reader)
            let metadata: MetadataFieldsValue?
            if review.draft.tool == .metadata {
                // setMetadata is a full replacement, so unchecked fields must
                // come from this submission's exact current revision, not UI text.
                guard case .metadata(let current) = try await reader.performEditor(.metadata) else { throw OperationError(code: .verificationFailed) }
                try self.validate(review, reader: reader)
                metadata = current
            } else { metadata = nil }
            let command = try self.makeCommand(reader: reader, metadata: metadata)
            if review.draft.tool == .text, review.draft.action != .remove {
                guard case .preview(let value) = try await reader.performEditor(.preview(command)) else { throw OperationError(code: .verificationFailed) }
                try self.validate(review, reader: reader)
                self.previewBinding = review
                self.preview = EditorPreview(command: command, value: value)
                self.status = "Review the actual Core Text font and reflow preview."
            } else { try await self.prepareAndApply(command, review: review, reader: reader) }
        }
    }
    func acceptPreview(reader: ReaderDocumentState) async {
        guard let preview, let review = previewBinding else { return }
        self.preview = nil; previewBinding = nil
        await run {
            try self.validate(review, reader: reader)
            try await self.prepareAndApply(preview.command.acceptingPreview(preview.value.digest), review: review, reader: reader)
        }
    }
    func cancelReview() { invalidateReview(); status = "Review cancelled. No edit was committed." }
    func acceptSignature(reader: ReaderDocumentState) async {
        guard let pending = pendingSignature, let review = signatureBinding else { return }
        pendingSignature = nil; signatureBinding = nil
        await run {
            try self.validate(review, reader: reader)
            try await self.apply(pending.command, destination: pending.destination,
                consent: SignatureInvalidationConsent(acknowledging: pending.warning), reader: reader)
        }
    }
    func extract(reader: ReaderDocumentState, destination: FileAccessSelection) async {
        await run {
            let review = try self.reviewBinding(reader)
            let token = try self.selectedToken(reader: reader, kind: .image)
            let command = try self.command(.extractImage(token: token), options: .image(resource: nil), reader: reader)
            try await self.prepareAndApply(command, destination: destination, review: review, reader: reader)
        }
    }
    private func prepareAndApply(_ command: EditorCommand, destination: FileAccessSelection? = nil,
                                 review: ReviewBinding, reader: ReaderDocumentState) async throws {
        try validate(review, reader: reader)
        guard command.binding == review.source else { throw OperationError(code: .revisionConflict) }
        guard case .prepared(let warning) = try await reader.performEditor(.prepare(command)) else { throw OperationError(code: .verificationFailed) }
        try validate(review, reader: reader)
        if let warning {
            signatureBinding = review
            pendingSignature = EditorSignatureReview(command: command, destination: destination, warning: warning)
            status = SignatureInvalidationWarning.message
            return
        }
        try await apply(command, destination: destination, consent: nil, reader: reader)
    }
    private func apply(_ command: EditorCommand, destination: FileAccessSelection?, consent: SignatureInvalidationConsent?, reader: ReaderDocumentState) async throws {
        let result = try await reader.performEditor(destination.map { .extract(command, destination: $0, consent: consent) } ?? .apply(command, consent: consent))
        switch result {
        case .committed(let session, let delta):
            var known = presentations[delta.baseRevisionID] ?? []
            if case .setPresentation(let spec) = command.command {
                known.removeAll { $0.spec.elementID == spec.elementID }
                known.append(try PresentationElement(spec: spec, binding: .init(sessionID: session.sessionID, revisionID: delta.newRevisionID),
                    origin: .appCreated(tag: .init(elementID: spec.elementID, kind: spec.kind))))
            } else if case .removePresentation(let id) = command.command { known.removeAll { $0.spec.elementID == id } }
            presentations[delta.newRevisionID] = try known.map { try PresentationElement(spec: $0.spec,
                binding: .init(sessionID: session.sessionID, revisionID: delta.newRevisionID), origin: $0.origin) }
            status = "Edit committed. Save creates a new copy."
            reader.restoreDocumentFocus()
        case .extracted: status = "Image extracted to the selected new file. The PDF revision is unchanged."
        default: throw OperationError(code: .verificationFailed)
        }
    }
    private func command(_ value: EditingCommand, options: EditorOptions, reader: ReaderDocumentState) throws -> EditorCommand {
        guard let binding = binding(reader) else { throw OperationError(code: .revisionConflict) }
        return EditorCommand(request: OperationRequest(operationID: UUID(), sessionID: binding.sessionID,
            expectedRevisionID: binding.revisionID, command: .content(command: value), idempotencyKey: UUID()), options: options)
    }
    func makeCommand(reader: ReaderDocumentState) throws -> EditorCommand {
        try makeCommand(reader: reader, metadata: nil)
    }
    private func makeCommand(reader: ReaderDocumentState, metadata: MetadataFieldsValue?) throws -> EditorCommand {
        let value: EditingCommand, options: EditorOptions
        switch draft.tool {
        case .text:
            var font: T033FontResource?
            if let resource, resource.purpose == .font, case .font(let selected) = resource.payload { font = selected }
            if draft.action == .remove {
                value = .removeElement(token: try selectedToken(reader: reader, kind: .text)); options = .text(options: .init(), resource: nil)
            } else {
                if draft.action == .add { value = .addText(pageID: try page(reader), text: draft.text,
                    origin: .init(x: draft.originX, y: draft.originY), style: draft.style) }
                else if draft.action == .format { value = .formatText(token: try selectedToken(reader: reader, kind: .text), style: draft.style) }
                else { value = .changeText(token: try selectedToken(reader: reader, kind: .text), text: draft.text) }
                options = .text(options: try T033TextOptions(font: font, frame: draft.frame), resource: font == nil ? nil : resource)
            }
        case .image:
            let token: SelectionToken? = draft.action == .add ? nil : try selectedToken(reader: reader, kind: .image)
            let image: SelectedImageResource?
            if let resource, case .image(let selected) = resource.payload { image = selected } else { image = nil }
            switch draft.action {
            case .add:
                guard let image else { throw OperationError(code: .permissionDenied) }
                value = .addImage(pageID: try page(reader), bounds: quad(draft.frame), resourceID: image.resourceID)
            case .replace:
                guard let image, let token else { throw OperationError(code: .permissionDenied) }; value = .replaceImage(token: token, resourceID: image.resourceID)
            case .crop: value = .cropImage(token: token!, crop: .init(x: draft.cropX, y: draft.cropY, width: draft.cropWidth, height: draft.cropHeight))
            case .rotate: value = .rotateImage(token: token!, degrees: draft.degrees)
            case .move: value = .moveImage(token: token!, bounds: quad(draft.frame))
            case .remove: value = .removeElement(token: token!)
            default: throw OperationError(code: .unsupportedContent)
            }
            options = .image(resource: draft.action == .add || draft.action == .replace ? resource : nil)
        case .link:
            if draft.action == .remove { value = .removeElement(token: try selectedToken(reader: reader, kind: .link)) }
            else {
                let target: LinkTargetValue
                if draft.internalLink {
                    guard reader.model.snapshot.pageIDs.indices.contains(draft.targetPage - 1) else { throw OperationError(code: .revisionConflict) }
                    let page = reader.model.snapshot.pageIDs[draft.targetPage - 1]
                    target = .internal(anchor: draft.fitDestination ? ReaderAnchor(fitPageID: page) : ReaderAnchor(pageID: page, point: .init(x: draft.targetX, y: draft.targetY)))
                } else { target = .web(url: draft.url) }
                value = draft.action == .add ? .addLink(pageID: try page(reader), bounds: quad(draft.frame), target: target)
                    : .changeLink(token: try selectedToken(reader: reader, kind: .link), target: target)
            }
            options = .content(resource: nil)
        case .attachment:
            if draft.action == .remove { value = .removeElement(token: try selectedToken(reader: reader, kind: .attachment)); options = .content(resource: nil) }
            else {
                guard let resource, case .attachment(let selected) = resource.payload else { throw OperationError(code: .permissionDenied) }
                value = .addAttachment(pageID: try page(reader), fileName: selected.descriptor.fileName, resourceID: selected.descriptor.resourceID)
                options = .content(resource: resource)
            }
        case .presentation:
            var previous = draft.action == .add ? nil : knownPresentations(reader: reader).first { $0.spec.elementID == selectedPresentationID }
            if draft.action != .add, previous == nil, let selected = selectedImportedPresentation {
                guard accepts(selected.selector.token, reader: reader), let binding = binding(reader),
                      try pageRange(reader) == [selected.selector.token.pageID] else { throw OperationError(code: .revisionConflict) }
                // Semantic kind/spec is the user's explicit intent, not inferred
                // classification or an observation of an unknown old template.
                let intent = PresentationSpecValue(elementID: UUID(), kind: draft.presentationKind, pageIDs: [selected.selector.token.pageID],
                    value: draft.presentationKind == .background ? "" : draft.text, style: draft.presentationKind == .background ? nil : draft.style, color: draft.color,
                    opacity: draft.opacity, position: draft.presentationKind == .background ? nil : .init(x: draft.originX, y: draft.originY),
                    batesPrefix: draft.presentationKind == .bates ? draft.prefix : nil,
                    batesSuffix: draft.presentationKind == .bates ? draft.suffix : nil,
                    batesStart: draft.presentationKind == .bates ? draft.batesStart : nil,
                    batesPadding: draft.presentationKind == .bates ? draft.batesPadding : nil)
                previous = try PresentationElement(spec: intent, binding: binding, origin: .imported(selectors: [selected.selector]))
            }
            if draft.action == .remove {
                guard let previous else { throw OperationError(code: .unsupportedContent) }
                value = .removePresentation(elementID: previous.spec.elementID); options = .presentation(try .init(previous: previous))
            } else {
                let pages = try pageRange(reader), id = previous?.spec.elementID ?? UUID()
                let spec = PresentationSpecValue(elementID: id, kind: draft.presentationKind, pageIDs: pages,
                    value: draft.presentationKind == .background ? "" : draft.text, style: draft.presentationKind == .background ? nil : draft.style, color: draft.color,
                    opacity: draft.opacity, position: draft.presentationKind == .background ? nil : .init(x: draft.originX, y: draft.originY),
                    batesPrefix: draft.presentationKind == .bates ? draft.prefix : nil,
                    batesSuffix: draft.presentationKind == .bates ? draft.suffix : nil,
                    batesStart: draft.presentationKind == .bates ? draft.batesStart : nil,
                    batesPadding: draft.presentationKind == .bates ? draft.batesPadding : nil)
                if draft.action == .change, previous == nil {
                    throw OperationError(code: .unsupportedContent)
                }
                value = .setPresentation(spec: spec); options = .presentation(try .init(previous: previous))
            }
        case .metadata:
            guard draft.changeTitle || draft.changeAuthor || draft.changeSubject || draft.changeKeywords else { throw OperationError(code: .unsupportedContent) }
            guard let metadata else { throw OperationError(code: .revisionConflict) }
            value = .setMetadata(fields: .init(title: draft.changeTitle ? draft.title : metadata.title,
                author: draft.changeAuthor ? draft.author : metadata.author,
                subject: draft.changeSubject ? draft.subject : metadata.subject,
                keywords: draft.changeKeywords ? draft.keywords.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } : metadata.keywords))
            options = .presentation(try .init())
        case .geometry:
            guard let page = reader.displayPayload?.pages.first(where: { $0.pageID == reader.selectedPageID }) else { throw OperationError(code: .revisionConflict) }
            value = .setPageCrop(pageIDs: try pageRange(reader), cropBox: draft.frame)
            options = .presentation(try .init(mediaBox: draft.resizeMedia ? .init(x: page.geometry.mediaBox.x,
                y: page.geometry.mediaBox.y, width: draft.mediaWidth, height: draft.mediaHeight) : nil))
        }
        try value.validate()
        return try command(value, options: options, reader: reader)
    }
    private func pageRange(_ reader: ReaderDocumentState) throws -> [PageID] {
        var pages: [PageID] = []
        for component in draft.range.split(separator: ",", omittingEmptySubsequences: false) {
            let limits = component.trimmingCharacters(in: .whitespaces).split(separator: "-", omittingEmptySubsequences: false)
            guard (1...2).contains(limits.count), let first = Int(limits[0]), first > 0,
                  let last = limits.count == 2 ? Int(limits[1]) : first, last >= first,
                  last <= reader.model.snapshot.pageIDs.count, last - first < 64 else { throw OperationError(code: .unsupportedContent) }
            pages += (first...last).map { reader.model.snapshot.pageIDs[$0 - 1] }
        }
        _ = try OrderedPageRange(pageIDs: pages).validated(in: PageManifest(pageIDs: reader.model.snapshot.pageIDs))
        guard pages.count <= 64, Set(pages).count == pages.count else { throw OperationError(code: .unsupportedContent) }
        return pages
    }
    private func selectedToken(reader: ReaderDocumentState, kind: EditingElementKind) throws -> SelectionToken {
        guard let selection, selection.kind == kind, selection.editability.editable,
              accepts(selection.token, reader: reader) else { throw OperationError(code: .revisionConflict) }
        return selection.token
    }
    private func accepts(_ token: SelectionToken, reader: ReaderDocumentState) -> Bool {
        token.sessionID == reader.model.snapshot.sessionID && token.revisionID == reader.model.snapshot.currentRevisionID && token.pageID == reader.selectedPageID
    }
    private func binding(_ reader: ReaderDocumentState) -> OperationSourceBinding? {
        reader.model.snapshot.currentRevisionID.map { .init(sessionID: reader.model.snapshot.sessionID, revisionID: $0) }
    }
    private func page(_ reader: ReaderDocumentState) throws -> PageID {
        guard let page = reader.selectedPageID else { throw OperationError(code: .revisionConflict) }; return page
    }
    private func quad(_ rect: PDFRect) -> PDFQuad { .init(lowerLeft: .init(x: rect.x, y: rect.y), lowerRight: .init(x: rect.x + rect.width, y: rect.y),
        upperRight: .init(x: rect.x + rect.width, y: rect.y + rect.height), upperLeft: .init(x: rect.x, y: rect.y + rect.height)) }
    private func run(_ body: () async throws -> Void) async {
        guard !busy else { return }; busy = true; errorMessage = nil
        status = "Working…"
        defer { busy = false }
        do { try await body() } catch { record(error) }
    }
    func record(_ error: any Error) {
        status = "Action stopped. Review the error."
        let code = (error as? OperationError)?.code
        switch code {
        case .unsupportedContent, .unsupportedFormat:
            errorMessage = "This content, font, image color profile or result is outside the qualified editing/display profile. No edit was committed."
        case .resourceLimit: errorMessage = "The selected resource exceeds this profile's limit, or another document operation is running."
        case .fidelityRequiresReview: errorMessage = "The exact font/layout or signature needs review. Request a fresh preview; unsupported signed content may still be refused."
        case .revisionConflict: errorMessage = "The document or selection changed. Select the current element again."
        case .permissionDenied: errorMessage = "Document permissions, signature policy or the selected resource do not allow this action."
        default: errorMessage = ReaderWindowState.message(for: error)
        }
        invalidateReview()
    }
}
