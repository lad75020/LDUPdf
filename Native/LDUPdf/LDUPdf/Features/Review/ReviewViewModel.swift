import Foundation
import Observation

nonisolated enum ReviewTool: String, CaseIterable, Sendable {
    case highlight = "Highlight", underline = "Underline", squiggle = "Squiggle", strikeout = "Strikeout"
    case note = "Note", freeText = "Free Text", textBox = "Text Box", callout = "Callout"
    case ink = "Ink", eraser = "Eraser", line = "Line", arrow = "Arrow", rectangle = "Rectangle"
    case ellipse = "Ellipse", polygon = "Polygon", polyline = "Polyline", measurement = "Measurement"
    case sticker = "Sticker", stamp = "Stamp", visualSignature = "Visual Signature", attachment = "Attachment"

    var usesPoints: Bool { [.ink, .eraser, .line, .arrow, .polygon, .polyline, .callout, .measurement].contains(self) }
    var usesColor: Bool { [.highlight, .underline, .squiggle, .strikeout, .ink, .line, .arrow, .rectangle, .ellipse, .polygon, .polyline].contains(self) }
    var usesComment: Bool { [.note, .freeText, .textBox, .callout].contains(self) }
}

nonisolated struct ReviewDraft: Equatable, Sendable {
    var tool: ReviewTool = .note
    var x = 40.0, y = 40.0, width = 100.0, height = 40.0
    var author = "Reviewer", comment = "", points = ""
    var red = 1.0, green = 0.0, blue = 0.0, opacity = 1.0, strokeWidth = 2.0, eraserRadius = 3.0
    var measurementKind: ReviewMeasurementKind = .length
    var pointsPerUnit = 72.0
    var unit: ReviewUnit = .inches
    var drawnSignature = false
    var signer = ""
}

/// UI intents contain only values bound to the current reader revision. The
/// shared service remains the only source of inventory, commits and exports.
@MainActor @Observable final class ReviewViewModel {
    private(set) var visible = false
    var draft = ReviewDraft()
    var query = "" { didSet { if oldValue != query { filtersChanged() } } }
    var authorFilter = "" { didSet { if oldValue != authorFilter { filtersChanged() } } }
    var includeHidden = false { didSet { if oldValue != includeHidden { filtersChanged() } } }
    var exportHidden = false
    var capturePagePoints = false
    var annotationUUID = ""
    private(set) var busy = false
    private(set) var errorMessage: String?
    private(set) var status = "Choose a review tool. Coordinates use unrotated PDF points."
    private(set) var measurementLabel = ""
    private(set) var comments: ReviewCommentListResult?
    private var commentFailure: (source: OperationSourceBinding, message: String)?
    private var commentPanelGeneration = UUID()
    private(set) var selectedID: UUID?
    private(set) var resource: EditorResource?
    private var selectionBinding: OperationSourceBinding?
    private var selectedPage: PageID?
    private var generation = UUID()
    private var calibration: ReviewCalibration?

    /// Only successfully committed creations, indexed by their actual immutable
    /// revision. This is a convenience selection list, never an imported inventory.
    struct Created: Equatable {
        let id: UUID
        let page: PageID
        let tool: ReviewTool
    }
    private var created: [OperationSourceBinding: [Created]] = [:]

    var filter: ReviewFilter {
        .init(query: query.isEmpty ? nil : query, author: authorFilter.isEmpty ? nil : authorFilter, includeHidden: includeHidden)
    }
    var filteredComments: [ReviewCommentListEntry] {
        guard let comments, (try? filter.validate()) != nil else { return [] }
        return ReviewReadAdmission.select(comments.entries, filter: filter, sort: .pageThenPositionThenID)
    }
    func currentComments(reader: ReaderDocumentState) -> [ReviewCommentListEntry] {
        guard hasCurrentComments(reader: reader) else { return [] }
        return filteredComments
    }
    func hasCurrentComments(reader: ReaderDocumentState) -> Bool {
        !reader.model.presentation.isClosed && comments?.sessionID == reader.model.snapshot.sessionID
            && comments?.revisionID == reader.model.snapshot.currentRevisionID
    }
    func currentCommentsUnavailableMessage(reader: ReaderDocumentState) -> String? {
        guard visible, !reader.model.presentation.isClosed, let commentFailure,
              commentFailure.source == binding(reader: reader) else { return nil }
        return commentFailure.message
    }
    func creations(reader: ReaderDocumentState) -> [Created] {
        guard !reader.model.presentation.isClosed, let source = binding(reader: reader) else { return [] }
        return created[source] ?? []
    }
    /// Carry rows only across a verified bookmark edit, a verified web-link
    /// addition, exact selected attachment removal, or an explicit preservation receipt.
    /// Keep each old revision's rows intact for exact undo/redo and branching.
    func annotationsPreserved(from before: DocumentSession, to after: DocumentSession,
                              delta: EditDelta? = nil, addedWebLink: Bool = false,
                              removedAttachment: EditorAttachmentRemoval? = nil) throws {
        invalidateSelection()
        if let removedAttachment {
            guard delta != nil, let revision = before.currentRevisionID,
                  removedAttachment.source == OperationSourceBinding(sessionID: before.sessionID, revisionID: revision),
                  before.pageIDs.contains(removedAttachment.pageID),
                  after.revisions.first(where: { $0.revisionID == after.currentRevisionID })?.triggeringOperationID == removedAttachment.operationID else {
                throw OperationError(code: .revisionConflict)
            }
        }
        if let delta {
            try delta.validate()
            guard addedWebLink || removedAttachment != nil || delta.preservationReport.preserved.contains(.annotations) else { return }
            guard delta.baseRevisionID == before.currentRevisionID,
                  delta.newRevisionID == after.currentRevisionID else {
                throw OperationError(code: .revisionConflict)
            }
        }
        let (base, next) = try creationBindings(from: before, to: after)
        created[next] = (created[base] ?? []).filter { row in
            guard let removedAttachment else { return true }
            return !(row.tool == .attachment && row.page == removedAttachment.pageID && row.id == removedAttachment.annotationID)
        }
    }
    private func creationBindings(from before: DocumentSession, to after: DocumentSession) throws
        -> (OperationSourceBinding, OperationSourceBinding) {
        guard before.sessionID == after.sessionID, before.sourceIdentity == after.sourceIdentity,
              before.sourceGrantID == after.sourceGrantID, before.importedRevisionID == after.importedRevisionID,
              before.pageIDs == after.pageIDs, let base = before.currentRevisionID, let next = after.currentRevisionID,
              next != base, !before.revisions.contains(where: { $0.revisionID == next }),
              let revision = after.revisions.first(where: { $0.revisionID == next }),
              revision.parentRevisionID == base, revision.verificationState == .verified,
              let original = before.revisions.first(where: { $0.revisionID == base }),
              original.verificationState == .verified,
              after.revisions.first(where: { $0.revisionID == base }) == original else {
            throw OperationError(code: .revisionConflict)
        }
        return (.init(sessionID: before.sessionID, revisionID: base),
                .init(sessionID: after.sessionID, revisionID: next))
    }
    func show() { visible = true; errorMessage = nil }
    func hide() {
        visible = false; commentPanelGeneration = UUID(); commentFailure = nil
        invalidateSelection()
    }
    func invalidateSelection() {
        generation = UUID(); selectedID = nil; selectedPage = nil; selectionBinding = nil
        annotationUUID = ""; resource = nil; capturePagePoints = false
    }
    func filtersChanged() {
        // Changing a projection must never leave a hidden row as the mutation target.
        generation = UUID(); selectedID = nil; selectedPage = nil; selectionBinding = nil; annotationUUID = ""
        do { try filter.validate(); errorMessage = nil } catch { record(error) }
    }
    func binding(reader: ReaderDocumentState) -> OperationSourceBinding? {
        reader.model.snapshot.currentRevisionID.map { .init(sessionID: reader.model.snapshot.sessionID, revisionID: $0) }
    }
    func canMutate(reader: ReaderDocumentState) -> Bool {
        selectedID != nil && UUID(uuidString: annotationUUID) == selectedID && selectionBinding == binding(reader: reader) && reader.canRead
    }
    func canDelete(reader: ReaderDocumentState) -> Bool {
        canMutate(reader: reader) && !creations(reader: reader).contains { $0.id == selectedID && $0.tool == .attachment }
    }
    func select(_ row: ReviewCommentListEntry, reader: ReaderDocumentState) {
        guard currentComments(reader: reader).contains(row), !busy, !reader.commandsBlocked else { return }
        reader.observedPage(row.comment.pageID)
        selectedID = row.comment.annotationID; selectedPage = row.comment.pageID
        selectionBinding = binding(reader: reader); annotationUUID = row.comment.annotationID.uuidString.lowercased()
        status = "Selected comment on page \(row.pageNumber)."
        reader.restoreDocumentFocus()
    }
    func select(_ value: Created, reader: ReaderDocumentState) {
        guard creations(reader: reader).contains(value), !busy, !reader.commandsBlocked else { return }
        reader.observedPage(value.page)
        selectedID = value.id; selectedPage = value.page; selectionBinding = binding(reader: reader)
        annotationUUID = value.id.uuidString.lowercased()
        status = "Selected \(value.tool.rawValue.lowercased()) created in this session."
        reader.restoreDocumentFocus()
    }
    func selectUUID(reader: ReaderDocumentState) {
        guard !busy, !reader.commandsBlocked, reader.canRead, let id = UUID(uuidString: annotationUUID),
              let page = reader.selectedPageID else { record(OperationError(code: .unsupportedContent)); return }
        selectedID = id; selectedPage = page; selectionBinding = binding(reader: reader)
        status = "Selected UUID on the current page. The service checks its identity and supported type before editing."
        reader.restoreDocumentFocus()
    }
    func receive(_ value: EditorResource, reader: ReaderDocumentState) {
        guard let binding = binding(reader: reader) else { return }
        do {
            try value.validate(binding: binding, purpose: .attachment)
            resource = value; errorMessage = nil; status = "Selected " + value.displayName
        } catch { record(error) }
    }
    func calibrate() {
        do {
            calibration = try ReviewCalibration(unit: draft.unit, pointsPerUnit: draft.pointsPerUnit)
            errorMessage = nil; status = "Calibrated: \(ReviewReadAdmission.number(draft.pointsPerUnit)) pt/\(draft.unit.rawValue)."
        } catch { calibration = nil; errorMessage = "Calibration must be positive and finite." }
    }
    func appendPagePoint(_ point: PDFPoint, page: PageID, reader: ReaderDocumentState) {
        guard capturePagePoints, !busy, !reader.commandsBlocked, reader.canRead else { return }
        guard page == reader.selectedPageID else {
            reader.observedPage(page)
            status = "Page changed. Clear Points and enable capture again to start on this page."
            return
        }
        guard draft.points.utf8.count < 131_072 else { record(OperationError(code: .resourceLimit)); return }
        let value = ReviewReadAdmission.number(point.x) + "," + ReviewReadAdmission.number(point.y)
        draft.points += (draft.points.isEmpty ? "" : ";") + value
    }
    func appendStroke(_ points: [PDFPoint]) {
        do {
            let old = draft.points.isEmpty ? [] : try Self.strokes(draft.points)
            try ReviewAdmission.strokes(old + [points])
            draft.points += (draft.points.isEmpty ? "" : "\n") + points.map {
                ReviewReadAdmission.number($0.x) + "," + ReviewReadAdmission.number($0.y)
            }.joined(separator: ";")
            errorMessage = nil
        } catch { record(error) }
    }
    func useFramePoints() {
        let d = draft
        draft.points = "\(d.x),\(d.y);\(d.x + d.width),\(d.y);\(d.x + d.width),\(d.y + d.height);\(d.x),\(d.y + d.height)"
    }
    func refresh(reader: ReaderDocumentState) async {
        guard !busy, visible, reader.canRead, !reader.commandsBlocked,
              let source = binding(reader: reader) else { return }
        busy = true
        defer { busy = false }
        let ticket = commentPanelGeneration
        func stillCurrent() -> Bool {
            source == binding(reader: reader) && ticket == commentPanelGeneration && visible
                && !reader.model.presentation.isClosed && !Task.isCancelled
        }
        do {
            // A single full, source-bound projection supports local live filters
            // without racing one worker query per keystroke. No fabricated rows.
            let result = try await reader.listReviewComments(.init(query: nil, author: nil, includeHidden: true))
            guard stillCurrent() else { return }
            guard result.sessionID == source.sessionID, result.revisionID == source.revisionID else {
                throw OperationError(code: .revisionConflict)
            }
            comments = result; commentFailure = nil
        } catch {
            guard stillCurrent() else { return }
            // A refused projection is not an edit failure or an empty list.
            comments = nil
            let message: String
            switch (error as? OperationError)?.code {
            case .unsupportedContent, .unsupportedFormat:
                message = "Comments unavailable. This document contains comment data outside the supported listing profile."
            default:
                message = "Comments unavailable. " + ReaderWindowState.message(for: error)
            }
            commentFailure = (source, message)
        }
    }
    func submit(reader: ReaderDocumentState) async {
        guard !busy, !reader.commandsBlocked, reader.canRead else { return }
        do {
            let command = try makeCommand(reader: reader)
            let resources: [SelectedAttachmentResource]
            if case .addAttachment = command, let resource, case .attachment(let attachment) = resource.payload {
                resources = [attachment]
            } else { resources = [] }
            try await commit(command, resources: resources, reader: reader,
                message: draft.tool == .eraser ? "Ink edit committed" : "Annotation committed")
        } catch { record(error) }
    }
    func setVisibility(_ visible: Bool, reader: ReaderDocumentState) async {
        guard canMutate(reader: reader), let id = selectedID else { return }
        do { try await commit(.setVisibility(annotationIDs: [id], visible: visible), reader: reader,
            message: visible ? "Comment shown" : "Comment hidden") } catch { record(error) }
    }
    func delete(reader: ReaderDocumentState) async {
        guard canDelete(reader: reader), let id = selectedID else { return }
        do { try await commit(.deleteAnnotations(annotationIDs: [id]), reader: reader, message: "Annotation deleted") }
        catch { record(error) }
    }
    private func commit(_ command: ReviewCommand, resources: [SelectedAttachmentResource] = [],
                        reader: ReaderDocumentState, message: String) async throws {
        guard !busy, !reader.commandsBlocked, reader.canRead, let base = binding(reader: reader) else {
            throw OperationError(code: .resourceLimit)
        }
        busy = true; errorMessage = nil
        let tool = draft.tool
        let before = reader.model.snapshot
        var retained = created[base] ?? []
        do {
            let result = try await reader.performReview(command, resources: resources)
            let (_, next) = try creationBindings(from: before, to: result.session)
            try result.delta.validate()
            guard result.delta.baseRevisionID == base.revisionID, result.delta.newRevisionID == next.revisionID,
                  binding(reader: reader) == next, !reader.model.presentation.isClosed else {
                throw OperationError(code: .revisionConflict)
            }
            if case .deleteAnnotations(let ids) = command { retained.removeAll { ids.contains($0.id) } }
            else if case .setVisibility = command { /* identities retained */ }
            else if case .eraseInk(let page, let ids, _, _) = command {
                guard let erasure = result.inkErasure, erasure.source == base,
                      erasure.revisionID == next.revisionID, erasure.manifest.pageIDs == before.pageIDs,
                      erasure.pageID == page, erasure.selectedAnnotationIDs == Set(ids),
                      erasure.removedAnnotationIDs.isSubset(of: erasure.selectedAnnotationIDs) else {
                    throw OperationError(code: .revisionConflict)
                }
                retained.removeAll { $0.page == page && erasure.removedAnnotationIDs.contains($0.id) }
            }
            else {
                let selected = try ReviewStageAdmission.selection(command)
                retained.append(.init(id: selected.id, page: selected.page, tool: tool))
            }
            created[next] = retained
            if case .measure(_, _, let kind, let calibration, let points) = command {
                let measurement = try ReviewMeasurement(kind: kind, calibration: calibration, points: points)
                measurementLabel = ReviewReadAdmission.number(try measurement.value) + " " + measurement.unitLabel
            }
            status = message; reader.announce(message)
            busy = false
            await refresh(reader: reader)
            // Selection is deliberately cleared by revision adoption; no stale
            // row or attachment resource is silently rebound to the new revision.
        } catch { busy = false; throw error }
    }
    func export(_ format: ReviewExportFormat, reader: ReaderDocumentState,
                selectDestination: @MainActor (ReviewExportFormat) async -> FileAccessSelection?) async {
        guard !busy, !reader.commandsBlocked, reader.canRead else { return }
        busy = true; errorMessage = nil
        defer { busy = false }
        let source = binding(reader: reader), ticket = generation, hidden = exportHidden
        guard let destination = await selectDestination(format) else { return }
        do {
            guard source == binding(reader: reader), ticket == generation, visible else { throw OperationError(code: .revisionConflict) }
            _ = try await reader.exportReviewComments(format, includeHidden: hidden, destination: destination)
            status = "Comments exported"; reader.announce(status)
        } catch { record(error) }
    }
    func record(_ error: any Error) {
        switch (error as? OperationError)?.code {
        case .unsupportedContent, .unsupportedFormat:
            errorMessage = "The requested annotation, geometry or text is unsupported. Check the values and the supported tool profile."
        case .resourceLimit: errorMessage = "The review data exceeds a supported limit, or another document action is still running."
        case .permissionDenied: errorMessage = "Document permissions do not allow this review action."
        case .revisionConflict: errorMessage = "The selection or revision changed. Select again before continuing."
        case .cancelled: errorMessage = "The review action was cancelled."
        default: errorMessage = ReaderWindowState.message(for: error)
        }
    }

    func makeCommand(reader: ReaderDocumentState) throws -> ReviewCommand {
        guard let page = reader.selectedPageID, let binding = binding(reader: reader) else { throw OperationError(code: .revisionConflict) }
        let d = draft, id = UUID()
        let bounds = PDFRect(x: d.x, y: d.y, width: d.width, height: d.height)
        let color = PDFColorValue(red: d.red, green: d.green, blue: d.blue, alpha: d.opacity)
        let command: ReviewCommand
        switch d.tool {
        case .highlight, .underline, .squiggle, .strikeout:
            let kind: ReviewMarkupKind = d.tool == .highlight ? .highlight : d.tool == .underline ? .underline : d.tool == .squiggle ? .squiggle : .strikeout
            let quad = PDFQuad(lowerLeft: .init(x: d.x, y: d.y), lowerRight: .init(x: d.x + d.width, y: d.y),
                upperRight: .init(x: d.x + d.width, y: d.y + d.height), upperLeft: .init(x: d.x, y: d.y + d.height))
            command = .addMarkup(pageID: page, annotationID: id, subtype: kind, quads: [quad], color: color, author: d.author)
        case .note, .freeText, .textBox, .callout:
            let kind: ReviewCommentKind = d.tool == .note ? .note : d.tool == .freeText ? .freeText : d.tool == .textBox ? .textBox : .callout
            command = .addComment(pageID: page, annotationID: id, subtype: kind, bounds: bounds, contents: d.comment,
                author: d.author, calloutPoints: kind == .callout ? try Self.onePath(d.points) : nil)
        case .ink:
            command = .addInk(pageID: page, annotationID: id, strokes: try Self.strokes(d.points), width: d.strokeWidth, color: color, author: d.author)
        case .eraser:
            guard canMutate(reader: reader), selectedPage == page, let selectedID else { throw OperationError(code: .revisionConflict) }
            command = .eraseInk(pageID: page, annotationIDs: [selectedID], path: try Self.onePath(d.points), radius: d.eraserRadius)
        case .line, .arrow, .rectangle, .ellipse, .polygon, .polyline:
            let kind: ReviewShapeKind = d.tool == .line ? .line : d.tool == .arrow ? .arrow : d.tool == .rectangle ? .rectangle : d.tool == .ellipse ? .ellipse : d.tool == .polygon ? .polygon : .polyline
            let points = (d.tool == .rectangle || d.tool == .ellipse)
                ? [PDFPoint(x: d.x, y: d.y), PDFPoint(x: d.x + d.width, y: d.y + d.height)] : try Self.onePath(d.points)
            command = .addShape(pageID: page, annotationID: id, kind: kind, points: points, color: color, width: d.strokeWidth)
        case .measurement:
            guard let calibration, calibration.unit == d.unit, calibration.pointsPerUnit == d.pointsPerUnit else {
                throw OperationError(code: .unsupportedContent)
            }
            command = .measure(pageID: page, annotationID: id, kind: d.measurementKind, calibration: calibration, points: try Self.onePath(d.points))
        case .sticker, .stamp:
            command = .placeAsset(pageID: page, annotationID: id, bounds: bounds, kind: d.tool == .sticker ? .sticker : .stamp,
                bundledAssetID: d.tool == .sticker ? "review.sticker.smile" : "review.stamp.check")
        case .visualSignature:
            let mark: ReviewVisualMark = d.drawnSignature ? .drawn(strokes: try Self.strokes(d.points)) : .typed(text: d.signer, fontName: "Helvetica")
            command = .placeVisualSignature(pageID: page, annotationID: id, bounds: bounds, mark: mark)
        case .attachment:
            guard let resource else { throw OperationError(code: .permissionDenied) }
            try resource.validate(binding: binding, purpose: .attachment)
            guard case .attachment(let attachment) = resource.payload else { throw OperationError(code: .permissionDenied) }
            command = .addAttachment(pageID: page, annotationID: id, bounds: bounds,
                resourceID: attachment.descriptor.resourceID, fileName: attachment.descriptor.fileName)
        }
        try command.validate()
        return command
    }
    nonisolated static func onePath(_ text: String) throws -> [PDFPoint] {
        let paths = try strokes(text)
        guard paths.count == 1 else { throw OperationError(code: .unsupportedContent) }
        return paths[0]
    }
    nonisolated static func strokes(_ text: String) throws -> [[PDFPoint]] {
        guard text.utf8.count <= 131_072 else { throw OperationError(code: .resourceLimit) }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard !lines.isEmpty, lines.count <= 128 else { throw OperationError(code: .resourceLimit) }
        let paths = try lines.map { line in
            try line.split(separator: ";", omittingEmptySubsequences: false).map { pair in
                let xy = pair.split(separator: ",", omittingEmptySubsequences: false)
                guard xy.count == 2, let x = Double(xy[0].trimmingCharacters(in: .whitespaces)),
                      let y = Double(xy[1].trimmingCharacters(in: .whitespaces)) else { throw OperationError(code: .unsupportedContent) }
                let point = PDFPoint(x: x, y: y); try ReviewAdmission.point(point); return point
            }
        }
        try ReviewAdmission.strokes(paths)
        return paths
    }
}
