import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor @Observable final class ReaderWindowState {
    let id = UUID()
    let application: ReaderApplicationState
    let pages = PagesViewModel()
    let security = SecurityViewModel()
    let comparison = ComparisonViewModel()
    let creation = PDFCreationViewModel()
    let conversion = ExportViewModel()
    let ocr = OCRViewModel()
    private(set) var documents: [ReaderDocumentState] = []
    private(set) var activeID: SessionID?
    private(set) var errorMessage: String?
    private(set) var opening = false
    private(set) var passwordPrompt = false
    private(set) var savedSession: SessionID?
    @ObservationIgnored weak var nativeWindow: NSWindow?
    // A failed selection masks the old page count until explicitly dismissed.
    private(set) var selectionFailed = false
    var editHistoryVersion = 0
    private var lastAnnouncedError: String?

    init(application: ReaderApplicationState) { self.application = application }
    var active: ReaderDocumentState? { documents.first { $0.model.snapshot.sessionID == activeID } }
    var canOpen: Bool { application.service != nil && !application.isBusy && !application.requiresRecovery && nativeWindow?.attachedSheet == nil }
    var canSave: Bool {
        canOpen && active?.canRead == true && active?.model.presentation.requiresRecovery == false && !selectionFailed
    }
    var savedCopy: Bool { savedSession != nil && savedSession == activeID && active?.model.snapshot.dirty == false }
    func select(_ document: ReaderDocumentState) {
        guard !application.isBusy else { return }
        if activeID != document.model.snapshot.sessionID {
            active?.editor.invalidateSelection(); active?.review.invalidateSelection()
            pages.invalidate(); pages.visible = false
        }
        activeID = document.model.snapshot.sessionID
        selectionFailed = false; errorMessage = nil
    }
    func openPanel() {
        guard canOpen, let window = nativeWindow, application.beginCommand() else { return }
        Task {
            defer { application.admission.end() }
            if let url = await ReaderPanels.open(in: window) { await openSelected(url) }
        }
    }
    func openRecent(_ url: URL) {
        guard canOpen, application.beginCommand() else { return }
        Task {
            defer { application.admission.end() }
            await openSelected(url)
        }
    }
    /// Only a native selection or an explicit exact recent entry enters.
    func openSelected(_ url: URL) async {
        guard let service = application.service else { return }
        opening = true; selectionFailed = false; errorMessage = nil; savedSession = nil
        defer { opening = false }
        application.remember(url)
        do {
            let snapshot = try await service.open(.init(id: UUID(), selectedURL: url, role: .sourceRead))
            if let (owner, document) = application.existing(session: snapshot.sessionID) {
                owner.activeID = document.model.snapshot.sessionID
                owner.selectionFailed = false; owner.errorMessage = nil
                owner.nativeWindow?.makeKeyAndOrderFront(nil)
                return
            }
            let document = ReaderDocumentState(snapshot: snapshot, service: service, admission: application.admission)
            documents.append(document); activeID = snapshot.sessionID
            await document.loadPresentation()
            if snapshot.lockState == .locked { passwordPrompt = true }
        } catch {
            selectionFailed = true
            passwordPrompt = (error as? OperationError)?.code == .passwordRequired
            show(error)
        }
    }
    func dismissFailure() { selectionFailed = false; errorMessage = nil; passwordPrompt = false }
    func cancelPassword() {
        passwordPrompt = false
        errorMessage = "This PDF is locked. Password-protected reader display is not supported by this profile. Choose another file."
        if let errorMessage { announceError(errorMessage) }
    }
    func show(_ error: any Error) {
        application.recordFailure(error)
        errorMessage = Self.message(for: error)
        if let errorMessage { announceError(errorMessage) }
    }
    private func announceError(_ message: String) {
        guard lastAnnouncedError != message else { return }
        lastAnnouncedError = message
        if let active { active.announce(message) }
        else {
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }
    func collision(_ message: String?) { errorMessage = message }
    static func message(for error: any Error) -> String {
        switch (error as? OperationError)?.code {
        case .invalidPDF: return "The selected file is empty or is not a valid PDF. Choose another file."
        case .permissionDenied, .accessRevoked: return "Access to the selected file was denied. Choose another file and check its permissions."
        case .sourceChanged: return "The selected source moved or changed. Choose the file again."
        case .passwordRequired, .authenticationFailed: return "This PDF is locked. Password-protected reader display is not supported by this profile."
        case .nameCollision: return "A file already uses that name. Choose another name for the new copy."
        case .destinationUnavailable: return "The destination is unavailable. Choose another location for the new copy."
        case .workerCrashed, .recoveryRequired: return "The document worker needs explicit recovery. Close or recover the document before another action."
        case .resourceLimit: return "Another document action is still running. Wait for it to finish."
        case .cancelled: return "The action was cancelled."
        case .unsupportedContent: return "This PDF is not supported by the current reader profile. Choose another file."
        default: return "The selected PDF could not be read or the action could not finish. Choose another file or check its permissions."
        }
    }
    var pagesDocuments: [ReaderDocumentState] {
        // Keep ownership in its original window, even for an explicitly opened
        // additional input that was already owned by another scene.
        documents + application.liveWindows.filter { $0 !== self }.flatMap(\.documents)
    }
    func showOrganizer() {
        guard !application.isBusy, let active, active.canRead else { return }
        active.editor.hide(); active.review.hide()
        active.forms.visible = false
        comparison.invalidate(); pages.show(reader: active)
    }
    func showComparison() {
        guard !application.isBusy, active?.canRead == true else { return }
        pages.visible = false; pages.comparing = true
        active?.editor.hide(); active?.review.hide()
        active?.forms.visible = false
        comparison.show(window: self)
    }
    /// Independent of the active document: creation reads only inputs chosen
    /// in its own panel and saves only new copies.
    var canCreate: Bool { application.service != nil && !application.isBusy && !application.requiresRecovery }
    func showCreation() {
        guard canCreate else { return }
        conversion.operation.visible = false; ocr.operation.visible = false
        creation.show()
    }
    var canConvert: Bool { canSave && active?.model.snapshot.currentRevisionID != nil }
    func showExport() {
        guard canConvert else { return }
        creation.visible = false; ocr.operation.visible = false
        conversion.operation.visible = true
    }
    func showOCR() {
        guard canConvert else { return }
        creation.visible = false; conversion.operation.visible = false
        ocr.operation.visible = true
    }
    func choosePagesInput() async -> ReaderDocumentState? {
        guard let service = application.service, let window = nativeWindow, application.beginCommand() else { return nil }
        defer { application.admission.end() }
        guard let url = await ReaderPanels.open(in: window) else { return nil }
        do {
            try Task.checkCancellation()
            let snapshot = try await service.open(.init(id: UUID(), selectedURL: url, role: .sourceRead))
            application.remember(url)
            if let existing = application.existing(session: snapshot.sessionID) { return existing.1 }
            let document = ReaderDocumentState(snapshot: snapshot, service: service, admission: application.admission)
            documents.append(document)
            await document.loadPresentation()
            return document
        } catch { show(error); return nil }
    }
    func choosePagesOutput(title: String, name: String? = nil, review: String? = nil) async -> FileAccessSelection? {
        guard let window = nativeWindow, application.beginCommand() else { return nil }
        defer { application.admission.end() }
        return await ReaderPanels.save(in: window, title: title, outputName: name, review: review,
            report: { [weak self] in self?.collision($0) })
    }
    func showEditor(_ tool: EditorTool = .text) {
        guard !application.isBusy, let active, active.canRead else { return }
        pages.visible = false; pages.comparing = false
        active.review.hide()
        active.forms.visible = false
        active.editor.show(tool)
    }
    func showReview() {
        guard !application.isBusy, let active, active.canRead else { return }
        pages.visible = false; pages.comparing = false
        active.editor.hide()
        active.forms.visible = false
        active.review.show()
    }
    func showForms() {
        guard !application.isBusy, let active, active.canRead, !active.commandsBlocked else { return }
        pages.visible = false; pages.comparing = false
        active.editor.hide(); active.review.hide()
        active.forms.visible = true
    }
    func chooseReviewAttachment() async {
        guard let document = active, let revision = document.model.snapshot.currentRevisionID,
              let window = nativeWindow, application.beginCommand() else { return }
        defer { application.admission.end() }
        let binding = OperationSourceBinding(sessionID: document.model.snapshot.sessionID, revisionID: revision)
        let page = document.selectedPageID
        guard let selection = await ReaderPanels.resource(in: window, purpose: .attachment) else { return }
        do {
            let resource = try await EditorResource.read(selection, binding: binding, purpose: .attachment)
            guard active === document, document.review.visible, document.selectedPageID == page,
                  document.model.snapshot.currentRevisionID == revision else { throw OperationError(code: .revisionConflict) }
            document.review.receive(resource, reader: document)
        } catch { document.review.record(error); application.recordFailure(error) }
    }
    func chooseReviewExport(_ format: ReviewExportFormat) async -> FileAccessSelection? {
        guard let document = active, let window = nativeWindow, application.beginCommand() else { return nil }
        defer { application.admission.end() }
        let revision = document.model.snapshot.currentRevisionID
        let selection = await ReaderPanels.save(in: window, title: document.title,
            contentTypes: [format == .pdfNotes ? .pdf : (UTType(filenameExtension: "jsonl") ?? .plainText)],
            outputName: format == .pdfNotes ? "Review notes.pdf" : "Review comments.jsonl",
            report: { [weak self] in self?.collision($0) })
        guard active === document, document.review.visible, document.model.snapshot.currentRevisionID == revision else { return nil }
        return selection
    }
    func chooseEditorResource(_ purpose: EditorResourcePurpose) async {
        guard let document = active, let revision = document.model.snapshot.currentRevisionID,
              let window = nativeWindow, application.beginCommand() else { return }
        defer { application.admission.end() }
        let binding = OperationSourceBinding(sessionID: document.model.snapshot.sessionID, revisionID: revision)
        guard let selection = await ReaderPanels.resource(in: window, purpose: purpose) else { return }
        do {
            let resource = try await EditorResource.read(selection, binding: binding, purpose: purpose)
            guard active === document, document.model.snapshot.currentRevisionID == revision else { throw OperationError(code: .revisionConflict) }
            document.editor.receive(resource, reader: document)
        } catch { document.editor.record(error); application.recordFailure(error) }
    }
    func chooseEditorExtraction(_ format: ImageArtifactFormat) async -> FileAccessSelection? {
        guard let document = active, let window = nativeWindow, application.beginCommand() else { return nil }
        defer { application.admission.end() }
        let revision = document.model.snapshot.currentRevisionID
        let selection = await ReaderPanels.save(in: window, title: document.title,
            contentTypes: [format == .png ? .png : .jpeg], outputName: "Extracted image." + (format == .png ? "png" : "jpg"),
            report: { [weak self] in self?.collision($0) })
        guard active === document, document.model.snapshot.currentRevisionID == revision else { return nil }
        return selection
    }
    func save() {
        guard canSave, let document = active, let window = nativeWindow, application.beginCommand() else { return }
        Task {
            defer { application.admission.end() }
            savedSession = nil; errorMessage = nil
            guard let selection = await ReaderPanels.save(in: window, title: document.title,
                report: { [weak self] in self?.collision($0) }) else { return }
            do {
                try await document.model.saveAs(selection)
                // The model verifies the actual saved-output revision/clean receipt.
                savedSession = document.model.snapshot.sessionID
                document.announce("Saved copy")
            } catch { show(error) }
        }
    }
    func closeActive() {
        guard let active, let window = nativeWindow, application.beginCommand() else { return }
        Task {
            defer { application.admission.end() }
            _ = await close(active, in: window)
        }
    }
    func closeWindow() async -> Bool {
        guard application.beginCommand() else { return false }
        defer { application.admission.end() }
        return await closeAllForTermination()
    }
    func closeAllForTermination() async -> Bool {
        guard let window = nativeWindow else { return documents.isEmpty }
        for document in documents {
            activeID = document.model.snapshot.sessionID
            guard await close(document, in: window) else { return false }
        }
        return true
    }
    private func close(_ document: ReaderDocumentState, in window: NSWindow) async -> Bool {
        do {
            let ticket = try document.model.requestClose()
            if ticket.requiresRecovery || document.requiresWorkerRecovery {
                application.recordFailure(OperationError(code: .recoveryRequired))
            }
            let decision: DocumentCloseDecision
            if ticket.requiresSaveCopy || ticket.requiresRecovery {
                let response = await ReaderPanels.closeDecision(in: window, title: document.title, recovery: ticket.requiresRecovery)
                switch response {
                case .alertFirstButtonReturn:
                    if ticket.requiresRecovery { decision = .recover }
                    else {
                        guard let selection = await ReaderPanels.save(in: window, title: document.title,
                            report: { [weak self] in self?.collision($0) }) else {
                            try await document.model.resolveClose(.cancel, for: ticket); return false
                        }
                        decision = .saveNewCopy(selection)
                    }
                case .alertSecondButtonReturn: decision = .discard
                default: decision = .cancel
                }
            } else { decision = .discard }
            try await document.model.resolveClose(decision, for: ticket)
            if case .recover = decision {
                document.workerRecovered(); application.recovered()
                await document.loadPresentation()
            }
            guard document.model.presentation.isClosed else { document.restoreDocumentFocus(); return false }
            document.announce("Document closed")
            document.cancelPresentation()
            pages.invalidate(); pages.visible = false; pages.comparing = false; comparison.invalidate()
            documents.removeAll { $0 === document }
            activeID = documents.last?.model.snapshot.sessionID
            errorMessage = nil; selectionFailed = false; savedSession = nil
            return true
        } catch { show(error); return false }
    }
    func history(redo: Bool) {
        guard !application.isBusy, let active else { return }
        Task { await active.moveHistory(redo: redo) }
    }
    func find() { active?.requestSearchFocus() }
    func recover() {
        guard application.requiresRecovery, let service = application.service, application.beginCommand() else { return }
        Task {
            defer { application.admission.end() }
            do {
                if let active, active.model.presentation.requiresRecovery {
                    let ticket = try active.model.requestClose()
                    try await active.model.resolveClose(.recover, for: ticket)
                    active.workerRecovered()
                    await active.loadPresentation()
                    active.restoreDocumentFocus()
                } else {
                    try await service.recover(operationID: UUID())
                    if let active {
                        active.workerRecovered()
                        await active.loadPresentation()
                        active.restoreDocumentFocus()
                    }
                }
                application.recovered(); errorMessage = nil
            } catch { show(error) }
        }
    }
}
