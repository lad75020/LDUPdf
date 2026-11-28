import AppKit
import Foundation
import Observation

@MainActor enum ReaderPresentationLoadState: Equatable {
    case idle, loading, rendering, readable, cancelled, failed
}

/// One display payload per tab/window; the existing model/store remain canonical.
/// No SDK graph, filesystem authority or document edits live here.
@MainActor @Observable final class ReaderDocumentState {
    let model: DocumentSessionViewModel
    let editor = EditorViewModel()
    let review = ReviewViewModel()
    let forms = FormsViewModel()
    private let service: ReaderDocumentService
    private(set) var displayPayload: ReaderPresentationSnapshot?
    private(set) var loadState: ReaderPresentationLoadState = .idle
    private(set) var selectedPageID: PageID? {
        didSet { if oldValue != selectedPageID { editor.invalidateSelection(); review.invalidateSelection() } }
    }
    private(set) var selectedMatch: SelectionToken?
    private(set) var errorMessage: String?
    private(set) var measurements: [ReaderPresentationMeasurement] = []
    private var generation = UUID()
    private var searchResult: ReaderQueryResult?
    private var routedQuery: ReaderQueryResult?
    private var searchIndex = 0
    let admission: ReaderCommandAdmission?
    var searchText = ""
    var selectedBookmarkID: UUID?
    private(set) var bookmarks: [ReaderBookmark] = []
    private(set) var searchFocusRequest = 0
    private(set) var documentFocusRequest = 0
    private var redoTargets: [RevisionID] = []
    private var lastAnnouncement: String?
    private(set) var requiresWorkerRecovery = false

    init(snapshot: DocumentSession, service: ReaderDocumentService, admission: ReaderCommandAdmission? = nil) {
        self.service = service
        self.admission = admission
        model = DocumentSessionViewModel(snapshot: snapshot, actions: service.actions(session: snapshot.sessionID))
    }

    var commandsBlocked: Bool { admission?.isBusy == true || model.presentation.isBusy || loadState == .loading || requiresWorkerRecovery }
    var canEditBookmarks: Bool { canRead && !commandsBlocked && (try? model.snapshot.permissionSnapshot.authorize(.edit)) != nil }
    var canUndo: Bool {
        canRead && !commandsBlocked && model.snapshot.revisions.first(where: { $0.revisionID == model.snapshot.currentRevisionID })?.parentRevisionID != nil
    }
    var canRedo: Bool {
        guard canRead, !commandsBlocked, let target = redoTargets.last else { return false }
        return model.snapshot.revisions.contains { $0.revisionID == target && $0.parentRevisionID == model.snapshot.currentRevisionID }
    }
    func requestSearchFocus() { model.reportFocus(.search); searchFocusRequest += 1 }
    func restoreDocumentFocus() { model.reportFocus(.document); documentFocusRequest += 1 }
    func announce(_ message: String) {
        guard lastAnnouncement != message else { return }
        lastAnnouncement = message
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }

    var title: String { model.snapshot.titleForUI.isEmpty ? "Untitled PDF" : model.snapshot.titleForUI }
    var pageCountString: String { String(model.snapshot.pageIDs.count) }
    var pageString: String {
        selectedPageID.flatMap { model.snapshot.pageIDs.firstIndex(of: $0) }.map { String($0 + 1) } ?? ""
    }
    var zoomString: String { String(format: "%.0f%%", model.viewState.zoom * 100) }
    var searchPosition: String {
        guard let searchResult, !searchResult.matches.isEmpty else { return "0 of 0" }
        return "\(searchIndex + 1) of \(searchResult.matches.count)"
    }
    var presentationID: UUID { generation }
    var canRead: Bool {
        guard let displayPayload else { return false }
        return !model.presentation.isClosed && !model.presentation.isLocked && !model.presentation.requiresRecovery && !requiresWorkerRecovery
            && displayPayload.sessionID == model.snapshot.sessionID
            && displayPayload.revisionID == model.snapshot.currentRevisionID
    }
    var canSearch: Bool { canRead && (try? model.snapshot.permissionSnapshot.authorize(.copy)) != nil }
    var canStepPrevious: Bool { canSearch && searchIndex > 0 }
    var canStepNext: Bool { canSearch && searchIndex + 1 < (searchResult?.matches.count ?? 0) }
    var status: String {
        if model.presentation.isClosed { return "Closed" }
        if model.presentation.isLocked { return "Locked — reopen with the required password." }
        if model.presentation.requiresRecovery || requiresWorkerRecovery { return "Recovery required" }
        if model.presentation.isBusy { return "Working…" }
        switch loadState {
        case .idle: return "No page displayed"
        case .loading: return "Loading display…"
        case .rendering: return "Rendering page…"
        case .readable: return "Page displayed"
        case .cancelled: return "Display cancelled"
        case .failed: return "Display unavailable"
        }
    }

    /// Also the T029 refresh hook after a committed revision/undo/redo changes.
    /// The task caller owns cancellation; every suspension is followed by fences.
    func loadPresentation() async {
        admission?.beginDisplayLoad()
        defer { admission?.endDisplayLoad() }
        let priorPage = selectedPageID
        let ticket = UUID(), session = model.snapshot.sessionID, revision = model.snapshot.currentRevisionID
        generation = ticket
        editor.invalidateSelection(); review.invalidateSelection()
        displayPayload = nil; selectedMatch = nil; searchResult = nil; routedQuery = nil; measurements = []
        selectedPageID = nil; errorMessage = nil
        guard let revision, !model.presentation.isClosed else { loadState = .idle; return }
        guard !model.presentation.isLocked else {
            fail(OperationError(code: .passwordRequired)); return
        }
        loadState = .loading
        do {
            let value = try await service.presentationSnapshot(session: session, revision: revision, includePDFBytes: false)
            try Task.checkCancellation()
            guard accepts(ticket, session: session, revision: revision), value.sessionID == session,
                  value.revisionID == revision else { return }
            try value.validate()
            let outline = try await service.bookmarks(session: session, revision: revision)
            try Task.checkCancellation()
            guard accepts(ticket, session: session, revision: revision) else { return }
            bookmarks = outline
            if !outline.contains(where: { $0.id == selectedBookmarkID }) { selectedBookmarkID = nil }
            displayPayload = value
            measurements = value.measurements
            selectedPageID = priorPage.flatMap { value.pageManifest.pageIDs.contains($0) ? $0 : nil } ?? value.pageManifest.pageIDs.first
            loadState = .rendering // Actual page draw is the only path to readable.
            model.reportFocus(.document)
        } catch {
            guard accepts(ticket, session: session, revision: revision) else { return }
            if error is CancellationError || (error as? OperationError)?.code == .cancelled {
                cancelPresentation()
            } else { fail(error) }
        }
    }

    func renderPage(_ viewport: ReaderRenderRequest) async throws -> ReaderRenderPage {
        guard canRead, let payload = displayPayload else { throw OperationError(code: .revisionConflict) }
        let ticket = generation
        let value = try await service.renderPage(session: payload.sessionID, revision: payload.revisionID, viewport: viewport)
        try Task.checkCancellation()
        guard accepts(ticket, session: payload.sessionID, revision: payload.revisionID), canRead else {
            throw OperationError(code: .revisionConflict)
        }
        try value.validate(snapshot: payload, viewport: viewport)
        return value
    }

    /// The shared page service has already committed and the model refreshed.
    func refreshAfterPagesCommit() async {
        redoTargets = []
        await loadPresentation()
        restoreDocumentFocus()
    }

    func refreshAfterRevisionChange() async { await loadPresentation() }
    func workerRecovered() { requiresWorkerRecovery = false }

    func cancelPresentation() {
        editor.invalidateSelection(); review.invalidateSelection()
        generation = UUID()
        displayPayload = nil; selectedMatch = nil; searchResult = nil; routedQuery = nil; selectedPageID = nil
        loadState = .cancelled; errorMessage = nil
        model.reportFocus(.document)
    }

    func record(_ measurement: ReaderPresentationMeasurement, session: SessionID, revision: RevisionID) {
        guard canRead, displayPayload?.sessionID == session, displayPayload?.revisionID == revision else { return }
        // Bounded per-display observations; parent can stream raw callback values
        // for profiling without retaining document payloads or paths in diagnostics.
        if measurements.count < 256 { measurements.append(measurement) }
        if measurement.phase == .firstReadable, loadState != .readable {
            loadState = .readable
            announce("Page displayed")
        }
    }

    func displayFailed(_ error: any Error, session: SessionID, revision: RevisionID) {
        guard displayPayload?.sessionID == session, displayPayload?.revisionID == revision else { return }
        displayPayload = nil
        fail(error)
    }

    func observedPage(_ pageID: PageID) {
        guard canRead, model.snapshot.pageIDs.contains(pageID) else { return }
        if selectedPageID != pageID { editor.invalidateSelection(); review.invalidateSelection() }
        selectedPageID = pageID
    }

    func jump(to string: String) async {
        guard canRead, let number = Int(string), number > 0, number <= model.snapshot.pageIDs.count,
              let payload = displayPayload else {
            errorMessage = "Enter a page number from 1 to \(pageCountString)."; return
        }
        let page = payload.pages[number - 1]
        let crop = page.geometry.cropBox
        let anchor = ReaderAnchor(pageID: page.pageID, point: PDFPoint(x: crop.x, y: crop.y + crop.height))
        if await route(.jump(anchor: anchor)) { selectedPageID = page.pageID; selectedMatch = nil }
    }

    func setZoom(_ string: String) async {
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = text.hasSuffix("%") ? String(text.dropLast()) : text
        guard let percent = Double(number), percent.isFinite, percent > 0,
              percent / 100 >= 0.01, percent / 100 <= 64 else {
            errorMessage = "Enter a zoom from 1% to 6400%."; return
        }
        let old = model.viewState
        _ = await route(.view(state: .init(display: old.display, zoom: percent / 100, fit: .none, appearance: old.appearance)))
    }

    func setView(display: ReaderDisplayMode? = nil, fit: ReaderFit? = nil, appearance: ReaderAppearance? = nil) async {
        let old = model.viewState
        _ = await route(.view(state: .init(display: display ?? old.display, zoom: old.zoom,
            fit: fit ?? old.fit, appearance: appearance ?? old.appearance)))
    }

    func search(_ phrase: String) async {
        guard canSearch else { fail(OperationError(code: .permissionDenied)); return }
        if await route(.search(phrase: phrase)), let result = routedQuery {
            searchResult = result; searchIndex = 0
            selectedMatch = result.matches.first
            if let match = selectedMatch { selectedPageID = match.pageID }
            model.reportFocus(.search)
        }
    }

    func stepSearch(_ delta: Int) async {
        guard let result = searchResult, delta == -1 || delta == 1,
              result.matches.indices.contains(searchIndex + delta), canSearch else { return }
        let next = searchIndex + delta
        if await route(.step(resultSetID: result.resultSetID, fromIndex: searchIndex, delta: delta)) {
            searchIndex = next; selectedMatch = result.matches[next]
            selectedPageID = result.matches[next].pageID
            model.reportFocus(.search)
        }
    }

    private func route(_ command: ReaderCommand) async -> Bool {
        guard canRead, !model.presentation.isBusy else { return false }
        guard admission?.begin() ?? true else { return false }
        defer { admission?.end() }
        let session = model.snapshot.sessionID, revision = model.snapshot.currentRevisionID, ticket = generation
        let localView = model.viewState
        do {
            try await model.route(command)
            guard accepts(ticket, session: session, revision: revision), canRead else { return false }
            routedQuery = model.queryResult
            // The service's existing query context is session-scoped. A second
            // window of the same session must not replace this window's display
            // settings when its search/jump result returns. Restore through the
            // actual model pipeline, never write its readonly viewState directly.
            if case .view = command { /* explicit local display change */ }
            else if model.viewState != localView {
                try await model.route(.view(state: localView))
                guard accepts(ticket, session: session, revision: revision), canRead else { return false }
            }
            errorMessage = nil; return true
        } catch {
            if accepts(ticket, session: session, revision: revision) { fail(error, clearsDisplay: false) }
            return false
        }
    }

    func performEditor(_ input: EditorServiceInput) async throws -> EditorServiceResult {
        guard canRead, !commandsBlocked, admission?.begin() ?? true else { throw OperationError(code: .resourceLimit) }
        defer { admission?.end() }
        do {
            let before = model.snapshot
            let removedAttachment: EditorAttachmentRemoval?
            if case .apply(let command, _) = input {
                removedAttachment = try await service.attachmentRemovalIdentity(command)
                guard model.snapshot == before, canRead else { throw OperationError(code: .revisionConflict) }
            } else { removedAttachment = nil }
            let value = try await model.editor(input)
            if case .committed(let after, let delta) = value {
                // A verified web-link addition changes the annotation inventory
                // but preserves each existing annotation. Selected attachment
                // removal carries its exact source identity separately; other
                // content edits still need an explicit preservation receipt.
                let addedWebLink: Bool
                if case .apply(let command, _) = input,
                   case .some(.addLink(_, _, .web(_))) = command.command,
                   command.binding.sessionID == before.sessionID,
                   command.binding.revisionID == before.currentRevisionID {
                    addedWebLink = true
                } else {
                    addedWebLink = false
                }
                guard model.snapshot == after, !model.presentation.isClosed else { throw OperationError(code: .revisionConflict) }
                try? review.annotationsPreserved(from: before, to: after, delta: delta,
                    addedWebLink: addedWebLink, removedAttachment: removedAttachment)
                redoTargets = []
                await loadPresentation()
                restoreDocumentFocus()
            }
            return value
        } catch {
            fail(error, clearsDisplay: false)
            throw error
        }
    }

    func cancelCurrentAction() {
        guard let operation = forms.cancellationTicket(currentOperation: model.presentation.operationID) else { return }
        Task { @MainActor in
            guard model.presentation.operationID == operation else { return }
            await model.cancelCurrentOperation()
        }
    }

    func performForms(_ action: FormsAction, revision: RevisionID) async throws -> FormsResult {
        try await runForms(revision: revision) { session, current, operation in
            let applying: Bool
            if case .setValue = action { applying = self.forms.applyInProgress } else { applying = false }
            if applying {
                try self.forms.checkApplyCancellation()
                self.forms.activeApplyOperation = operation
            }
            defer { if applying { self.forms.activeApplyOperation = nil } }
            let result = try await self.service.forms(session: session, revision: current, action: action, operationID: operation)
            if case .committed(let committed) = result { return (result, committed) }
            return (result, nil)
        }
    }

    func placeFormsSignature(revision: RevisionID, page: PageID, bounds: PDFRect, mark: ReviewVisualMark) async throws -> RevisionID {
        try await runForms(revision: revision) { session, current, operation in
            guard self.selectedPageID == page, self.displayPayload?.revisionID == current else {
                throw OperationError(code: .revisionConflict)
            }
            guard self.forms.snapshot?.inspection.source.sessionID == session,
                  self.forms.restriction([.annotate], revision: current) == nil else {
                throw OperationError(code: .permissionDenied)
            }
            let coordinator = VisualSignatureCoordinator(service: self.service)
            switch mark {
            case .typed(let text, let font): try coordinator.createTyped(name: text, fontName: font)
            case .drawn(let strokes): try coordinator.createDrawn(strokes: strokes)
            }
            let placement = try coordinator.preparePlacement(sessionID: session, revisionID: current,
                destination: .page(pageID: page, bounds: bounds), operationID: operation)
            guard case .review(let command) = placement.request.command else { throw OperationError(code: .unsupportedContent) }
            let result = try await self.service.review(session: session, revision: current, command: command, operationID: operation)
            guard let revision = result.session.currentRevisionID else { throw OperationError(code: .verificationFailed) }
            return (revision, result.session)
        }
    }

    private func runForms<Value>(revision: RevisionID,
        execute: @MainActor (SessionID, RevisionID, UUID) async throws -> (Value, DocumentSession?)) async throws -> Value {
        guard model.snapshot.currentRevisionID == revision else { throw OperationError(code: .revisionConflict) }
        guard canRead, !commandsBlocked, admission?.begin() ?? true else { throw OperationError(code: .resourceLimit) }
        defer { admission?.end() }
        do {
            let result = try await model.formsOperation(expected: revision, execute: execute)
            if model.snapshot.currentRevisionID != revision {
                redoTargets = []
                await loadPresentation()
            }
            return result
        } catch {
            if let failure = error as? OperationError, [.workerCrashed, .recoveryRequired].contains(failure.code) {
                fail(error, clearsDisplay: false)
            }
            throw error
        }
    }

    func performReview(_ command: ReviewCommand, resources: [SelectedAttachmentResource] = []) async throws -> ReviewCommitResult {
        guard canRead, !commandsBlocked, admission?.begin() ?? true else { throw OperationError(code: .resourceLimit) }
        defer { admission?.end() }
        do {
            let result = try await model.review(command) { session, revision, operation in
                try await self.service.review(session: session, revision: revision, command: command,
                    resources: resources, operationID: operation)
            }
            redoTargets = []
            await loadPresentation()
            restoreDocumentFocus()
            return result
        } catch { fail(error, clearsDisplay: false); throw error }
    }

    func listReviewComments(_ filter: ReviewFilter) async throws -> ReviewCommentListResult {
        guard canRead, !commandsBlocked, admission?.begin() ?? true else { throw OperationError(code: .resourceLimit) }
        defer { admission?.end() }
        do {
            return try await model.reviewComments { session, revision, operation in
                try await self.service.listComments(session: session, revision: revision, filter: filter,
                    sort: .pageThenPositionThenID, operationID: operation)
            }
        } catch {
            if let code = (error as? OperationError)?.code, code == .workerCrashed || code == .recoveryRequired {
                requiresWorkerRecovery = true
            }
            throw error
        }
    }

    func exportReviewComments(_ format: ReviewExportFormat, includeHidden: Bool,
                              destination: FileAccessSelection) async throws -> OutputPublicationReceipt {
        guard canRead, !commandsBlocked, admission?.begin() ?? true else { throw OperationError(code: .resourceLimit) }
        defer { admission?.end() }
        do {
            return try await model.reviewExport { session, revision, operation in
                try await self.service.exportComments(session: session, revision: revision, format: format,
                    includeHidden: includeHidden, sort: .pageThenPositionThenID, selection: destination, operationID: operation)
            }
        } catch { fail(error, clearsDisplay: false); throw error }
    }

    /// Only successful canonical mutations create UI history readiness. Undo
    /// reads the current snapshot's parent; redo remembers actually undone IDs.
    func moveHistory(redo: Bool) async {
        guard (redo ? canRedo : canUndo), admission?.begin() ?? true else { return }
        defer { admission?.end() }
        let previous = model.snapshot.currentRevisionID
        do {
            if redo { try await model.redo(); _ = redoTargets.popLast() }
            else { try await model.undo(); if let previous { redoTargets.append(previous) } }
            await loadPresentation()
            restoreDocumentFocus()
        } catch { fail(error, clearsDisplay: false) }
    }

    func commitBookmark(title: String, renaming id: UUID? = nil) async {
        guard canEditBookmarks, admission?.begin() ?? true else { return }
        defer { admission?.end() }
        do {
            let command: ReaderCommand
            let bookmarkID: UUID
            if let id { bookmarkID = id; command = .renameBookmark(id: id, title: title) }
            else {
                guard let pageID = selectedPageID,
                      let page = displayPayload?.pages.first(where: { $0.pageID == pageID }) else { return }
                bookmarkID = UUID()
                let crop = page.geometry.cropBox
                command = .addBookmark(id: bookmarkID, title: title,
                    anchor: ReaderAnchor(pageID: pageID, point: PDFPoint(x: crop.x, y: crop.y + crop.height)))
            }
            let before = model.snapshot
            try await model.route(command)
            try review.annotationsPreserved(from: before, to: model.snapshot)
            try editor.bookmarkCommitted(from: before, to: model.snapshot)
            redoTargets = []
            await loadPresentation()
            selectedBookmarkID = bookmarks.contains { $0.id == bookmarkID } ? bookmarkID : nil
            restoreDocumentFocus()
            announce("Bookmark saved")
        } catch { fail(error, clearsDisplay: false) }
    }
    func removeSelectedBookmark() async {
        guard canEditBookmarks, let id = selectedBookmarkID, admission?.begin() ?? true else { return }
        defer { admission?.end() }
        do {
            let before = model.snapshot
            try await model.route(.removeBookmark(id: id))
            try review.annotationsPreserved(from: before, to: model.snapshot)
            try editor.bookmarkCommitted(from: before, to: model.snapshot)
            redoTargets = []
            await loadPresentation()
            restoreDocumentFocus()
            announce("Bookmark removed")
        } catch { fail(error, clearsDisplay: false) }
    }
    func navigateBookmark(_ id: UUID) async {
        guard let bookmark = bookmarks.first(where: { $0.id == id }), model.snapshot.pageIDs.contains(bookmark.anchor.pageID) else { return }
        if await route(.navigateBookmark(id: id)) {
            selectedPageID = bookmark.anchor.pageID; selectedMatch = nil
            restoreDocumentFocus()
        }
    }

    private func accepts(_ ticket: UUID, session: SessionID, revision: RevisionID?) -> Bool {
        generation == ticket && !model.presentation.isClosed && model.snapshot.sessionID == session
            && model.snapshot.currentRevisionID == revision
    }
    private func fail(_ error: any Error, clearsDisplay: Bool = true) {
        let code = (error as? OperationError)?.code ?? .verificationFailed
        if code == .workerCrashed || code == .recoveryRequired { requiresWorkerRecovery = true }
        if clearsDisplay { loadState = .failed }
        switch code {
        case .passwordRequired: errorMessage = "This PDF is locked. Reopen with the required password."
        case .unsupportedContent: errorMessage = "This PDF cannot be displayed by the current read-only profile."
        case .permissionDenied: errorMessage = "Document permissions do not allow this action."
        case .revisionConflict: errorMessage = "The document changed. Reload its current revision."
        case .workerCrashed, .recoveryRequired: errorMessage = "The document worker stopped. Recover Worker explicitly; the failed action will not be replayed."
        case .sourceChanged, .accessRevoked: errorMessage = "The selected source moved, changed or is no longer accessible. Choose the file again."
        case .nameCollision: errorMessage = "A file already uses that name. Choose another name for the new copy."
        case .cancelled: errorMessage = "The action was cancelled."
        default: errorMessage = "The reader could not finish this action. Reload or reopen the selected PDF."
        }
        model.reportFocus(.document)
        if let errorMessage { announce(errorMessage) }
    }
}
