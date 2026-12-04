import AppKit
import Foundation
import Observation

/// Supplementary UI admission; the existing scheduler owns operation/drain.
@MainActor @Observable final class ReaderCommandAdmission {
    private var commandHeld = false
    private var displayLoads = 0
    var isBusy: Bool { commandHeld || displayLoads > 0 }
    func begin() -> Bool {
        guard !isBusy else { return false }
        commandHeld = true
        return true
    }
    func end() { commandHeld = false }
    func beginDisplayLoad() { displayLoads += 1 }
    func endDisplayLoad() { displayLoads -= 1 }
}

@MainActor @Observable final class ReaderApplicationState {
    let admission = ReaderCommandAdmission()
    let service: ReaderDocumentService?
    let startupError: String?
    private(set) var recentURLs: [URL] = []
    private var windows: [UUID: WeakWindow] = [:]
    private(set) var isTerminating = false
    private(set) var needsWorkerRecovery = false
    @ObservationIgnored private var submittedBatchIDs = Set<UUID>()
    @ObservationIgnored private var submittedBatchKeys = Set<UUID>()
    @ObservationIgnored private var submittedBatchInputIDs = Set<UUID>()
    @ObservationIgnored private var batchDestinationIDs = Set<UUID>()
    static let maximumBatchDestinationIDs = 65_536
    @ObservationIgnored private var terminalBatches: [UUID: TerminalBatch] = [:]

    private struct TerminalBatch {
        let results: [FileResult]
        var continuableRows: [UUID: BatchContinuationIntent]
    }
    enum WindowRequest { case openPanel, recent(URL) }
    private var pendingWindowRequest: WindowRequest?
    private final class WeakWindow {
        weak var value: ReaderWindowState?
        init(_ value: ReaderWindowState) { self.value = value }
    }

    /// Pure construction: no directories, PDF reads, processes or XPC calls.
    /// SessionStore creates its workspace later on its own IO executor.
    init(service: ReaderDocumentService) {
        self.service = service
        startupError = nil
    }

    init() {
        // Darwin's temporary URL commonly starts /var, whose /private alias is
        // incompatible with the existing no-symlink workspace admission. This
        // lexical platform mapping performs no filesystem access.
        let temporary = NSTemporaryDirectory()
        let physicalTemporary = temporary.hasPrefix("/var/") ? "/private" + temporary : temporary
        let root = URL(fileURLWithPath: physicalTemporary, isDirectory: true)
            .appendingPathComponent("LDUPdf-" + UUID().uuidString, isDirectory: true)
        do {
            service = try ReaderDocumentService(store: SessionStore(rootURL: root),
                workspaceURL: root, client: DocumentWorkerClient())
            startupError = nil
        } catch {
            service = nil
            startupError = "The document service could not start. Quit and reopen LDUPdf."
        }
    }
    var liveWindows: [ReaderWindowState] { windows.values.compactMap(\.value) }
    var isBusy: Bool {
        isTerminating || admission.isBusy || liveWindows.contains { window in
            window.documents.contains { $0.model.presentation.isBusy || $0.loadState == .loading }
        }
    }
    func register(_ window: ReaderWindowState) { windows[window.id] = WeakWindow(window) }
    func unregister(_ window: ReaderWindowState) { windows.removeValue(forKey: window.id) }
    func requestWindow(_ request: WindowRequest) { pendingWindowRequest = request }
    func takeWindowRequest() -> WindowRequest? {
        defer { pendingWindowRequest = nil }
        return pendingWindowRequest
    }
    func remember(_ url: URL) {
        recentURLs.removeAll { $0 == url }
        recentURLs.insert(url, at: 0)
        recentURLs = Array(recentURLs.prefix(20))
    }
    func existing(session: SessionID) -> (ReaderWindowState, ReaderDocumentState)? {
        for window in liveWindows {
            if let document = window.documents.first(where: { $0.model.snapshot.sessionID == session }) {
                return (window, document)
            }
        }
        return nil
    }
    func beginCommand() -> Bool { !isBusy && admission.begin() }
    func validateBatchIDs(jobID: UUID, idempotencyKey: UUID) throws {
        guard !submittedBatchIDs.contains(jobID), !submittedBatchKeys.contains(idempotencyKey) else {
            throw OperationError(code: .revisionConflict)
        }
        guard submittedBatchIDs.count < 4096 else { throw OperationError(code: .resourceLimit) }
    }

    // Keep admitted IDs for the whole session, including calls that throw.
    // Refuse at capacity so an old request cannot regain admission by eviction.
    func reserveBatch(jobID: UUID, idempotencyKey: UUID, inputIDs: [UUID], destinationIDs: [UUID]) throws {
        try validateBatchIDs(jobID: jobID, idempotencyKey: idempotencyKey)
        guard destinationIDs.count <= Self.maximumBatchDestinationIDs else {
            throw OperationError(code: .resourceLimit)
        }
        let additions = Set(destinationIDs).subtracting(batchDestinationIDs)
        guard additions.count <= Self.maximumBatchDestinationIDs - batchDestinationIDs.count else {
            throw OperationError(code: .resourceLimit)
        }
        submittedBatchIDs.insert(jobID)
        submittedBatchKeys.insert(idempotencyKey)
        submittedBatchInputIDs.formUnion(inputIDs)
        batchDestinationIDs.formUnion(additions)
    }

    func hasBatchInput(_ id: UUID) -> Bool { submittedBatchInputIDs.contains(id) }
    func hasBatchDestination(_ id: UUID) -> Bool { batchDestinationIDs.contains(id) }

    func recordBatchResults(jobID: UUID, results: [FileResult], continuableRows: [UUID: BatchContinuationIntent] = [:]) {
        terminalBatches[jobID] = .init(results: results, continuableRows: continuableRows)
    }

    func batchResults(jobID: UUID) -> [FileResult]? { terminalBatches[jobID]?.results }

    func batchContinuationIntent(jobID: UUID, inputID: UUID) -> BatchContinuationIntent? {
        terminalBatches[jobID]?.continuableRows[inputID]
    }

    func consumeBatchContinuationIntent(jobID: UUID, inputID: UUID) {
        terminalBatches[jobID]?.continuableRows.removeValue(forKey: inputID)
    }

    var requiresRecovery: Bool {
        needsWorkerRecovery || liveWindows.contains { $0.documents.contains { $0.model.presentation.requiresRecovery || $0.requiresWorkerRecovery } }
    }
    func recordFailure(_ error: any Error) {
        if let code = (error as? OperationError)?.code, code == .workerCrashed || code == .recoveryRequired {
            needsWorkerRecovery = true
        }
    }
    func recovered() { needsWorkerRecovery = false }
    func prepareToQuit() async -> Bool {
        guard !isBusy else { return false }
        isTerminating = true
        defer { isTerminating = false }
        for window in liveWindows {
            window.nativeWindow?.makeKeyAndOrderFront(nil)
            guard await window.closeAllForTermination() else { return false }
        }
        do { try await service?.finish(); return true }
        catch { liveWindows.first?.show(error); return false }
    }
}

@MainActor final class ReaderApplicationDelegate: NSObject, NSApplicationDelegate {
    var application: ReaderApplicationState?
    private var terminationPending = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminationPending, let application, !application.isBusy else { return .terminateCancel }
        terminationPending = true
        Task {
            let ready = await application.prepareToQuit()
            terminationPending = false
            sender.reply(toApplicationShouldTerminate: ready)
        }
        return .terminateLater
    }
}
