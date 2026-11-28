import Foundation
import Observation

nonisolated struct FormsFlattenDecision: Identifiable, Sendable {
    let id = UUID()
    let revision: RevisionID
    let selection: [FlattenTarget]

    func command(revision: RevisionID, selection: [FlattenTarget]) throws(OperationError) -> FlattenSelectionCommand {
        guard revision == self.revision, selection == self.selection else { throw OperationError(code: .revisionConflict) }
        let consent = try FlattenConsent(selection: selection, revisionID: revision, acknowledgedLoss: .editability)
        return try FlattenSelectionCommand(selection: selection, consent: consent)
    }
}

@MainActor @Observable final class FormsViewModel {
    static let flattenSelectionLimit = 64
    private static let reloadFieldsMessage = "Reload Existing Fields to update the panel."
    private static let workerRecoveryMessage = "The PDF worker needs recovery. Choose Recover Worker before trying again."

    var visible = false
    private(set) var snapshot: FormsSnapshot?
    private(set) var selection: [FlattenTarget] = []
    private var drafts: [String: FieldValue] = [:]
    private var draftRevision: RevisionID?
    var busy = false
    var status = "Loading existing fields…"
    var error: String?
    private(set) var applyInProgress = false
    private(set) var canCancelApply = false
    private(set) var applyCancellationRequested = false
    var activeApplyOperation: UUID?
    @ObservationIgnored private var applyRefreshTask: Task<Void, any Error>?

    var hasDrafts: Bool { !drafts.isEmpty }
    var pendingDraftCount: Int { drafts.count }

    func install(_ snapshot: FormsSnapshot) {
        if self.snapshot?.revision != snapshot.revision {
            selection = []
        }
        self.snapshot = snapshot
    }

    func draftsMatch(_ revision: RevisionID?) -> Bool { !hasDrafts || draftRevision == revision }

    func set(_ value: FieldValue, for field: FormField, revision: RevisionID) {
        guard draftsMatch(revision) else { return }
        drafts[field.fullyQualifiedName] = value == field.currentValue ? nil : value
        draftRevision = hasDrafts ? revision : nil
    }

    func set(_ value: FieldValue, for field: FormField) {
        guard let snapshot, snapshot.inventory.fields.contains(where: { $0.fieldID == field.fieldID }) else { return }
        set(value, for: field, revision: snapshot.revision)
    }

    func draft(for field: FormField, revision: RevisionID?) -> FieldValue? {
        guard draftRevision == revision else { return nil }
        return drafts[field.fullyQualifiedName]
    }

    func value(for field: FormField) -> FieldValue? {
        draft(for: field, revision: snapshot?.revision) ?? field.currentValue
    }

    func discardDrafts() { drafts.removeAll(); draftRevision = nil }

    func didCommit(field: String, revision: RevisionID) {
        drafts.removeValue(forKey: field)
        draftRevision = hasDrafts ? revision : nil
    }

    func beginApply() {
        busy = true
        applyInProgress = true
        canCancelApply = true
        applyCancellationRequested = false
    }

    func cancellationTicket(currentOperation: UUID?) -> UUID? {
        guard applyInProgress else { return currentOperation }
        guard canCancelApply, !applyCancellationRequested else { return nil }
        applyCancellationRequested = true
        if let refresh = applyRefreshTask {
            refresh.cancel()
            return nil
        }
        guard let operation = activeApplyOperation, operation == currentOperation else { return nil }
        return operation
    }

    func checkApplyCancellation() throws(OperationError) {
        if applyCancellationRequested { throw OperationError(code: .cancelled) }
    }

    func refreshAfterApply(_ inventory: @escaping @MainActor () async throws -> Void) async -> String? {
        defer {
            applyRefreshTask = nil
            canCancelApply = false
        }
        guard !applyCancellationRequested, !Task.isCancelled else { return Self.refreshFailure(CancellationError()) }
        let refresh = Task { @MainActor in
            try Task.checkCancellation()
            try await inventory()
        }
        applyRefreshTask = refresh
        do {
            try await withTaskCancellationHandler {
                try await refresh.value
            } onCancel: { refresh.cancel() }
            return nil
        } catch {
            return Self.refreshFailure(error)
        }
    }

    static func refreshFailure(_ error: any Error) -> String {
        if requiresWorkerRecovery(error) { return "Field refresh could not finish. \(workerRecoveryMessage)" }
        let cancelled = error is CancellationError || (error as? OperationError)?.code == .cancelled
        return cancelled ? "Field refresh cancelled. \(reloadFieldsMessage)" : reloadFieldsMessage
    }

    static func requiresWorkerRecovery(_ error: any Error) -> Bool {
        let code = (error as? OperationError)?.code
        return code == .recoveryRequired || code == .workerCrashed
    }

    static func appliedValuesMessage(refreshNotice: String?) -> String {
        refreshNotice.map { "Form values applied. \($0)" } ?? "Form values applied"
    }

    func finishApply() {
        activeApplyOperation = nil
        canCancelApply = false
        applyInProgress = false
        applyCancellationRequested = false
        busy = false
    }

    func select(_ target: FlattenTarget, enabled: Bool) {
        if enabled {
            guard !selection.contains(target), selection.count < Self.flattenSelectionLimit else { return }
            selection.append(target)
        } else { selection.removeAll { $0 == target } }
    }

    func restriction(_ permissions: [PermissionAction], revision: RevisionID?) -> String? {
        guard let snapshot, snapshot.revision == revision else { return "Reload the existing fields before editing." }
        switch snapshot.inspection.certificateSignatures {
        case .present: return "This PDF contains certificate-based signatures. Forms changes are unavailable; signature validity has not been verified."
        case .unknown: return "Certificate signature presence could not be verified. Forms changes are unavailable."
        case .absent: break
        }
        guard permissions.allSatisfy({ (try? snapshot.inspection.permissions.authorize($0)) != nil }) else {
            return "The PDF’s permissions do not allow this change."
        }
        return nil
    }

    static func isEmpty(_ value: FieldValue) -> Bool {
        switch value {
        case .text(let text): return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .checkbox(let checked): return !checked
        case .checkboxState(let state): return state == "Off"
        case .list(let values): return values.isEmpty
        default: return false
        }
    }

    static func failure(_ error: any Error, fallback: String) -> String {
        switch (error as? OperationError)?.code {
        case .revisionConflict: "The PDF revision changed. Reload the fields and review your selection again."
        case .permissionDenied, .passwordRequired, .authenticationFailed: "The PDF’s permissions do not allow this change."
        case .recoveryRequired, .workerCrashed: workerRecoveryMessage
        case .resourceLimit: "The PDF operation exceeded an available limit or the reader is busy."
        case .cancelled: "The action was cancelled."
        default: fallback
        }
    }
}
