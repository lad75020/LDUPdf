import CryptoKit
import Darwin
import Dispatch
import Foundation
import Synchronization

// T100 source-only candidate; compilation and execution UNRUN.
// Normal host selection uses plain URLs. T010 APIs remain explicit legacy compatibility.
nonisolated enum FileAccessSelectionRole: String, Sendable {
    case sourceRead
    case outputWrite
}

nonisolated struct FileAccessSelection: Sendable {
    let id: UUID
    let bookmark: Data
    let role: FileAccessSelectionRole
    /// Current-operation selection only; never serialized or registered as a grant.
    let selectedURL: URL?
    /// Compatibility for the earlier output-only initializer.
    var selectedOutputURL: URL? { role == .outputWrite ? selectedURL : nil }

    init(id: UUID, bookmark: Data, role: FileAccessSelectionRole) {
        self.id = id; self.bookmark = bookmark; self.role = role; selectedURL = nil
    }

    init(id: UUID, selectedURL: URL, role: FileAccessSelectionRole) {
        self.id = id; self.bookmark = Data(); self.role = role; self.selectedURL = selectedURL
    }

    init(id: UUID, selectedOutputURL: URL) {
        self.init(id: id, selectedURL: selectedOutputURL, role: .outputWrite)
    }
}

nonisolated struct FileAccessResourceIdentity: Sendable, Equatable {
    let volumeID: UInt64
    let fileID: UInt64

    var resourceIdentifier: Data { FileAccessNative.identityData(self) }
}

nonisolated struct FileAccessFingerprint: Sendable, Equatable {
    let identity: FileAccessResourceIdentity
    let sha256: String
    let byteCount: Int64
}

nonisolated struct FileAccessResolvedSelection: Sendable {
    let selectionID: UUID
    let url: URL
    let isStale: Bool
}

/// Resolve the exact selection, never widen it. Only providers that explicitly
/// require a security scope receive start/stop calls; false start remains denial.
nonisolated protocol FileAccessScopeProvider: Sendable {
    var requiresSecurityScope: Bool { get }
    func resolve(_ selection: FileAccessSelection) async throws -> FileAccessResolvedSelection
    func startAccessing(_ selection: FileAccessResolvedSelection) async throws -> Bool
    func stopAccessing(_ selection: FileAccessResolvedSelection) async
}

extension FileAccessScopeProvider {
    /// Existing explicitly injected legacy providers retain real scope semantics.
    nonisolated var requiresSecurityScope: Bool { true }
}

/// Additional OS boundary for explicitly selected bookmark creation, not file I/O.
/// A provider without this refinement can still serve existing T008 source reads.
nonisolated protocol FileAccessBookmarkProvider: FileAccessScopeProvider {
    func makeBookmark(for explicitlySelectedURL: URL, options: URL.BookmarkCreationOptions) async throws -> Data
}

nonisolated enum FileAccessBookmarkPolicy: Sendable {
    /// Keep ephemeral authority inside this store; FileGrant.bookmarkData is nil.
    case operationOnly
    /// Caller explicitly requested recent/reopen retention; bookmark may be persisted.
    case deliberateReopen
}

/// Normal unsandboxed-host selection. This resolves only the exact selected URL;
/// actual native I/O enforces permissions/TCC. It grants no OS scope or authority.
nonisolated struct PlainLocalFileAccessProvider: FileAccessScopeProvider {
    var requiresSecurityScope: Bool { false }
    func resolve(_ selection: FileAccessSelection) async throws -> FileAccessResolvedSelection {
        try Task.checkCancellation()
        guard selection.bookmark.isEmpty, let url = selection.selectedURL else {
            throw OperationError(code: .permissionDenied)
        }
        try FileAccessNative.validateURL(url)
        return FileAccessResolvedSelection(selectionID: selection.id, url: url, isStale: false)
    }
    func startAccessing(_ selection: FileAccessResolvedSelection) async throws -> Bool {
        // Calling this in plain mode is a programming error, never fake OS success.
        throw OperationError(code: .permissionDenied)
    }
    func stopAccessing(_ selection: FileAccessResolvedSelection) async {}
}

/// App-scoped bookmarks; resolution never implicitly acquires a scope. Expensive
/// Foundation calls execute on the same bounded native lane as file operations.
nonisolated struct FoundationFileAccessScopeProvider: FileAccessBookmarkProvider {
    func makeBookmark(for explicitlySelectedURL: URL, options: URL.BookmarkCreationOptions) async throws -> Data {
        try await FileAccessNativeLane.shared.makeBookmark(explicitlySelectedURL, options: options)
    }

    func resolve(_ selection: FileAccessSelection) async throws -> FileAccessResolvedSelection {
        try await FileAccessNativeLane.shared.resolve(selection)
    }

    func startAccessing(_ selection: FileAccessResolvedSelection) async throws -> Bool {
        try await FileAccessNativeLane.shared.start(selection)
    }

    func stopAccessing(_ selection: FileAccessResolvedSelection) async {
        // Cleanup intentionally ignores task cancellation.
        await FileAccessNativeLane.shared.stop(selection)
    }
}

/// Hooks surround real service I/O. Observers may throw/cancel, but cannot supply
/// bytes, identities, verification, publication receipts or recovery decisions.
nonisolated enum FileAccessIOCheckpoint: String, Sendable, Hashable, CaseIterable {
    case beforeSourceRead
    case beforeStageWrite
    case afterStageWrite
    case beforeBackupWrite
    case afterBackupBeforeReplace
    case beforeAtomicPublish
    case afterAtomicPublishBeforeReceipt
    case beforeDestinationReadback
}

nonisolated protocol FileAccessIOObserver: Sendable {
    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws
}

nonisolated struct FileAccessNoopIOObserver: FileAccessIOObserver {
    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {}
}

/// Synchronous observations on the real native job. The pre-coordination hook
/// observes admission only. The throwing read hook runs INSIDE the coordinator's
/// accessor after no-follow open/identity validation, immediately before read/hash.
/// Its FD is borrowed only for that call: do not write/close/retain it or supply
/// results. Every throwing exit must close it and balance its lease. No live
/// Foundation/native parser object crosses this boundary.
nonisolated protocol FileAccessCoordinationObserver: Sendable {
    /// Pure observation immediately before the real coordinator call, on the
    /// native executor. Must not block, change authority or supply read results.
    func willCoordinateSource(operationID: UUID)
    func willReadCoordinatedSource(operationID: UUID, fileDescriptor: Int32) throws
}

extension FileAccessCoordinationObserver {
    nonisolated func willCoordinateSource(operationID: UUID) {}
}

nonisolated struct FileAccessNoopCoordinationObserver: FileAccessCoordinationObserver {
    func willReadCoordinatedSource(operationID: UUID, fileDescriptor: Int32) throws {}
}

nonisolated struct FileAccessSourceSnapshot: Sendable {
    let bytes: Data
    let fingerprint: FileAccessFingerprint

    /// Fixed-width device/inode identity from the FD that supplied these bytes.
    /// A hash binds bytes; it does not certify PDF validity or future immutability.
    var sourceIdentity: SourceIdentity {
        get throws {
            let value = SourceIdentity(resourceIdentifier: fingerprint.identity.resourceIdentifier,
                                       contentHash: fingerprint.sha256)
            try value.validate()
            return value
        }
    }
}

/// In-process capability preparation only; actual signed XPC transfer is T012.
nonisolated struct FileAccessPreparedSource: Sendable {
    let sourceIdentity: SourceIdentity
    let fingerprint: FileAccessFingerprint
    let descriptor: FileAccessReadDescriptor
}

/// Sticky cleanup diagnostics, with no file paths or reusable descriptor numbers.
/// A failed close is never retried. Its accounting slot stays quarantined for the
/// process lifetime; orderly shutdown must inspect this report for failures.
nonisolated struct FileAccessReleaseReport: Sendable {
    let accountedDescriptorCount: Int
    let failedCloseCount: Int
    let firstCloseErrno: Int32?
}

/// Synchronous borrows never suspend while holding the FD. All owner methods run
/// as real Swift task jobs on the dedicated serial executor (including close()).
/// The unsafe callback is trusted not to close, retain, or mutate FD flags.
actor FileAccessReadDescriptor {
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        FileAccessNativeExecutor.shared.asUnownedSerialExecutor()
    }
    private var descriptor: Int32

    /// On a throwing initialization the caller still owns the raw descriptor.
    fileprivate init(owningReadOnlyDescriptor descriptor: Int32) throws {
        try FileAccessDescriptorCleanup.shared.reserve()
        self.descriptor = descriptor
    }

    private init(owningReservedReadOnlyDescriptor descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        // No actor invocation can still borrow. Transfer the sole close obligation
        // without waiting for the native executor (it may be inside coordination).
        let owned = descriptor
        descriptor = -1
        if owned >= 0 { FileAccessDescriptorCleanup.shared.enqueueRelease(owned) }
    }

    /// Fences destruction releases enqueued before this call, independently of
    /// native I/O. Does not close live owners. Failures remain visible on all
    /// later reports, including failures from explicit close/failed duplication.
    @discardableResult
    nonisolated static func finishPendingReleases() async -> FileAccessReleaseReport {
        await FileAccessDescriptorCleanup.shared.finishPendingReleases()
    }

    /// Borrow only during this synchronous callback. Do not escape/close the FD.
    func withUnsafeFileDescriptor<Value: Sendable>(
        _ body: @Sendable (Int32) throws -> Value
    ) async throws -> Value {
        guard descriptor >= 0 else { throw OperationError(code: .accessRevoked) }
        if Task.isCancelled { throw OperationError(code: .cancelled) }
        try FileAccessNative.requireReadOnly(descriptor)
        return try FileAccessNative.withoutMaterialization { try body(descriptor) }
    }

    /// F_DUPFD_CLOEXEC preserves O_RDONLY and gives an independent close obligation.
    /// Duplicates share the POSIX open-file-description offset; use pread for reads.
    func duplicate() async throws -> FileAccessReadDescriptor {
        guard descriptor >= 0 else { throw OperationError(code: .accessRevoked) }
        if Task.isCancelled { throw OperationError(code: .cancelled) }
        try FileAccessNative.requireReadOnly(descriptor)
        try FileAccessDescriptorCleanup.shared.reserve()
        let copy = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else {
            let error = FileAccessNative.posixError()
            FileAccessDescriptorCleanup.shared.completed(failure: nil)
            throw FileAccessNative.mapped(error)
        }
        do {
            try FileAccessNative.requireReadOnly(copy)
            if Task.isCancelled { throw OperationError(code: .cancelled) }
            return FileAccessReadDescriptor(owningReservedReadOnlyDescriptor: copy)
        } catch {
            let failure: Int32? = Darwin.close(copy) == 0 ? nil : errno
            FileAccessDescriptorCleanup.shared.completed(failure: failure)
            throw error
        }
    }

    /// Idempotent and cancellation-independent. Never retry close on a recycled FD.
    func close() throws {
        guard descriptor >= 0 else { return }
        let owned = descriptor
        descriptor = -1
        let failure: Int32? = Darwin.close(owned) == 0 ? nil : errno
        FileAccessDescriptorCleanup.shared.completed(failure: failure)
        if let failure { throw FileAccessNative.mapped(NSError(domain: NSPOSIXErrorDomain, code: Int(failure))) }
    }
}

/// At most 1,024 live, queued or failed actor-owned FD obligations process-wide.
/// Slots are acquired before ownership transfer, and released only after a
/// successful close. Thus asynchronous destruction cannot create an unbounded
/// backlog. This queue has no dependency on the native executor or MainActor.
private nonisolated final class FileAccessDescriptorCleanup: Sendable {
    static let shared = FileAccessDescriptorCleanup()
    private nonisolated struct State: Sendable {
        var accounted = 0
        var failures = 0
        var firstErrno: Int32?
    }
    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "LDUPdf.FileAccess.release", qos: .utility)

    private init() {}

    func reserve() throws {
        try state.withLock { value in
            guard value.accounted < 1_024 else { throw OperationError(code: .resourceLimit) }
            value.accounted += 1
        }
    }

    func completed(failure: Int32?) {
        state.withLock { value in
            if let failure {
                value.failures += 1
                if value.firstErrno == nil { value.firstErrno = failure }
            } else { value.accounted -= 1 }
        }
    }

    func enqueueRelease(_ descriptor: Int32) {
        queue.async {
            let failure: Int32? = Darwin.close(descriptor) == 0 ? nil : errno
            self.completed(failure: failure)
        }
    }

    func finishPendingReleases() async -> FileAccessReleaseReport {
        await withCheckedContinuation { continuation in
            queue.async {
                let report = self.state.withLock { value in
                    FileAccessReleaseReport(accountedDescriptorCount: value.accounted,
                        failedCloseCount: value.failures, firstCloseErrno: value.firstErrno)
                }
                continuation.resume(returning: report)
            }
        }
    }
}

/// Plain selected-URL reads bypass the legacy grant registry entirely.
/// Legacy compatibility only: one broker per live document/session. Owners call
/// retireOperation on terminal success/failure/cancel; session owners MUST call
/// retireSession on close. Explicit user reopen constructs a fresh broker with a
/// deliberately retained bookmark. This instance can never be reactivated.
/// Retirement controls admission, not already escaped FDs (T012 owns close/cancel).
actor FileGrantStore {
    private nonisolated struct OperationState: Sendable {
        var generation = UUID()
        var retired = false
        let lifetime = FileAccessLifetime()
    }
    private nonisolated struct PrivateBookmark: Sendable {
        let operationID: UUID
        let generation: UUID
        let grant: FileGrant
        let data: Data
    }
    private nonisolated struct Admission: Sendable {
        let operationID: UUID
        let operationGeneration: UUID
        let sessionGeneration: UUID
        let authority: FileAccessAuthorityTicket
        var grantID: UUID?
        var bookmarkGeneration: UUID?
    }

    private let scopeProvider: any FileAccessScopeProvider
    private let ioObserver: any FileAccessIOObserver
    private let coordinationObserver: any FileAccessCoordinationObserver
    private let lifetime = FileAccessLifetime()
    private var sessionGeneration = UUID()
    private var sessionRetired = false
    // Never evict a known operation, including retired IDs. Removing a tombstone
    // would allow reuse. A full table denies unknown IDs with resourceLimit.
    private var operations: [UUID: OperationState] = [:] // maximum 4,096
    private var operationBookmarks: [UUID: PrivateBookmark] = [:] // maximum 256
    private var bookmarkReservations: Set<UUID> = [] // shares the 256-slot bound
    private var inFlight = 0 // maximum 256 suspended requests per broker

    init(
        scopeProvider: any FileAccessScopeProvider = PlainLocalFileAccessProvider(),
        ioObserver: any FileAccessIOObserver = FileAccessNoopIOObserver(),
        coordinationObserver: any FileAccessCoordinationObserver = FileAccessNoopCoordinationObserver()
    ) {
        self.scopeProvider = scopeProvider
        self.ioObserver = ioObserver
        self.coordinationObserver = coordinationObserver
    }

    /// No scope resolution/acquisition or FD revocation. Counts only this owner's
    /// unexpired private entries; pending creation has not yet inserted an entry.
    func retireOperation(_ operationID: UUID) -> Int {
        pruneExpiredBookmarks()
        guard !sessionRetired else { return 0 }
        let owned = operationBookmarks.filter { $0.value.operationID == operationID }.map(\.key)
        for id in owned { operationBookmarks.removeValue(forKey: id) }
        if var operation = operations[operationID] {
            operation.lifetime.retire()
            operation.retired = true
            operation.generation = UUID()
            operations[operationID] = operation
        } else if operations.count < 4_096 {
            var operation = OperationState()
            operation.lifetime.retire()
            operation.retired = true
            operations[operationID] = operation
        } else {
            // No admission can exist for this unknown ID. A full operation table
            // is never pruned/reopened, so this ID (and every other unknown ID)
            // stays denied with resourceLimit for the rest of this broker's life.
            // Do not evict a tombstone or revoke another live owner's authority.
        }
        return owned.count
    }

    /// Permanent, idempotent closure. No provider call and no native queue fence.
    func retireSession() {
        guard !sessionRetired else { return }
        sessionRetired = true
        lifetime.retire()
        sessionGeneration = UUID()
        operationBookmarks.removeAll()
        bookmarkReservations.removeAll()
        operations.removeAll()
    }

    func createGrant(
        for explicitlySelectedURL: URL, role: FileGrantRole,
        bookmarkPolicy: FileAccessBookmarkPolicy, expiryPolicy: FileGrantExpiryPolicy,
        operationID: UUID
    ) async throws -> FileGrant {
        let admission = try beginOperation(operationID)
        defer { inFlight -= 1 }
        try expiryPolicy.validate()
        try requireUnexpired(expiryPolicy)
        let retained: Bool
        switch bookmarkPolicy {
        case .operationOnly: retained = false
        case .deliberateReopen: retained = true
        }
        if retained, expiryPolicy == .operation { throw OperationError(code: .permissionDenied) }
        let grant = try await selectedGrant(id: UUID(), url: explicitlySelectedURL, role: role,
            retainBookmark: retained, expiry: expiryPolicy, expectedIdentity: nil, admission: admission)
        try check(admission, expiry: expiryPolicy)
        return grant
    }

    /// Explicit same-identity reselection preserves retention, owner and deadline.
    /// Refusing a different owner never consumes the registered owner's token.
    func renew(
        _ grant: FileGrant, explicitlyReselectedURL: URL, operationID: UUID
    ) async throws -> FileGrant {
        var admission = try beginOperation(operationID)
        defer { inFlight -= 1 }
        _ = try admittedBookmark(grant, admission: &admission, reading: false)
        let renewed = try await selectedGrant(id: grant.grantID, url: explicitlyReselectedURL,
            role: grant.role, retainBookmark: grant.bookmarkData != nil,
            expiry: grant.expiryPolicy, expectedIdentity: grant.selectedResourceIdentity, admission: admission)
        // A successful renewal replaced this exact private generation. Its
        // insertion was checked after stop; check the operation/session again.
        admission.grantID = nil
        admission.bookmarkGeneration = nil
        try check(admission, expiry: grant.expiryPolicy)
        return renewed
    }

    /// Plain selected URLs use only this call and its owned native handles.
    /// Explicit legacy providers retain T008 scope/session/operation admission.
    func readSnapshot(
        for selection: FileAccessSelection, operationID: UUID
    ) async throws -> FileAccessSourceSnapshot {
        if !scopeProvider.requiresSecurityScope {
            return try await readSelected(selection, operationID: operationID, keepDescriptor: false).snapshot
        }
        var admission = try beginOperation(operationID)
        defer { inFlight -= 1 }
        guard selection.role == .sourceRead else { throw OperationError(code: .permissionDenied) }
        var identity: Data?
        var expiry: FileGrantExpiryPolicy?
        if let entry = operationBookmarks[selection.id] {
            guard entry.operationID == operationID, entry.grant.role == .sourceRead,
                  entry.data == selection.bookmark else { throw OperationError(code: .accessRevoked) }
            admission.grantID = selection.id
            admission.bookmarkGeneration = entry.generation
            identity = entry.grant.selectedResourceIdentity
            expiry = entry.grant.expiryPolicy
        }
        let result = try await read(selection, expectedIdentity: identity, expiry: expiry,
            admission: admission, keepDescriptor: false)
        try check(admission, expiry: expiry)
        return result.snapshot
    }

    func readSnapshot(
        for grant: FileGrant, operationID: UUID
    ) async throws -> FileAccessSourceSnapshot {
        var admission = try beginOperation(operationID)
        defer { inFlight -= 1 }
        let bookmark = try admittedBookmark(grant, admission: &admission, reading: true)
        let selection = FileAccessSelection(id: grant.grantID, bookmark: bookmark, role: .sourceRead)
        let result = try await read(selection, expectedIdentity: grant.selectedResourceIdentity,
            expiry: grant.expiryPolicy, admission: admission, keepDescriptor: false)
        try check(admission, expiry: grant.expiryPolicy)
        return result.snapshot
    }

    /// Normal selected source, with no registration, bookmark or scope lifetime.
    /// The returned read-only descriptor has independent explicit close ownership.
    func prepareReadDescriptor(
        for selection: FileAccessSelection, operationID: UUID
    ) async throws -> FileAccessPreparedSource {
        guard !scopeProvider.requiresSecurityScope else { throw OperationError(code: .permissionDenied) }
        let result = try await readSelected(selection, operationID: operationID, keepDescriptor: true)
        guard let descriptor = result.descriptor else { throw OperationError(code: .accessRevoked) }
        do {
            return FileAccessPreparedSource(sourceIdentity: try result.snapshot.sourceIdentity,
                fingerprint: result.snapshot.fingerprint, descriptor: descriptor)
        } catch { try? await descriptor.close(); throw error }
    }

    private func readSelected(
        _ selection: FileAccessSelection, operationID: UUID, keepDescriptor: Bool
    ) async throws -> FileAccessNativeResult {
        var result: FileAccessNativeResult?
        do {
            try Task.checkCancellation()
            guard selection.role == .sourceRead, selection.bookmark.isEmpty,
                  let selectedURL = selection.selectedURL else { throw OperationError(code: .permissionDenied) }
            let resolved = try await scopeProvider.resolve(selection)
            guard resolved.selectionID == selection.id, resolved.url == selectedURL else {
                throw OperationError(code: .permissionDenied)
            }
            guard !resolved.isStale else { throw OperationError(code: .accessRevoked) }
            try FileAccessNative.validateURL(resolved.url)
            try Task.checkCancellation()
            try await ioObserver.reached(.beforeSourceRead, operationID: operationID)
            try Task.checkCancellation()
            result = try await FileAccessNativeLane.shared.read(resolved.url,
                expectedIdentity: nil, expiry: nil, operationID: operationID,
                observer: coordinationObserver, keepDescriptor: keepDescriptor, authority: nil)
            try Task.checkCancellation()
            guard let result else { throw OperationError(code: .accessRevoked) }
            return result
        } catch {
            if let descriptor = result?.descriptor { try? await descriptor.close() }
            throw FileAccessNative.mapped(error)
        }
    }

    func prepareReadDescriptor(
        for grant: FileGrant, operationID: UUID
    ) async throws -> FileAccessPreparedSource {
        var admission = try beginOperation(operationID)
        defer { inFlight -= 1 }
        let bookmark = try admittedBookmark(grant, admission: &admission, reading: true)
        let selection = FileAccessSelection(id: grant.grantID, bookmark: bookmark, role: .sourceRead)
        let result = try await read(selection, expectedIdentity: grant.selectedResourceIdentity,
            expiry: grant.expiryPolicy, admission: admission, keepDescriptor: true)
        guard let descriptor = result.descriptor else { throw OperationError(code: .accessRevoked) }
        do {
            try check(admission, expiry: grant.expiryPolicy)
            let identity = try result.snapshot.sourceIdentity
            return FileAccessPreparedSource(sourceIdentity: identity,
                fingerprint: result.snapshot.fingerprint, descriptor: descriptor)
        } catch {
            // Only an unreturned capability is closed here. Retirement itself
            // never visits or revokes descriptors already handed to a caller.
            try? await descriptor.close()
            try check(admission, expiry: grant.expiryPolicy)
            throw FileAccessNative.mapped(error)
        }
    }

    private func requireSession() throws {
        guard !sessionRetired else { throw OperationError(code: .accessRevoked) }
    }

    private func beginOperation(_ operationID: UUID) throws -> Admission {
        pruneExpiredBookmarks()
        try requireSession()
        guard inFlight < 256 else { throw OperationError(code: .resourceLimit) }
        let operation: OperationState
        if let known = operations[operationID] {
            guard !known.retired else { throw OperationError(code: .accessRevoked) }
            operation = known
        } else {
            guard operations.count < 4_096 else { throw OperationError(code: .resourceLimit) }
            operation = OperationState()
            operations[operationID] = operation
        }
        if Task.isCancelled { throw OperationError(code: .cancelled) }
        inFlight += 1
        return Admission(operationID: operationID, operationGeneration: operation.generation,
            sessionGeneration: sessionGeneration,
            authority: FileAccessAuthorityTicket(session: lifetime, operation: operation.lifetime))
    }

    /// All actor suspensions are followed by this check before another provider
    /// call, native job, insertion or authority return. Native jobs also receive
    /// a synchronized ticket, so retirement can invalidate queued native work.
    private func check(_ admission: Admission, expiry: FileGrantExpiryPolicy?) throws {
        pruneExpiredBookmarks()
        try requireSession()
        guard admission.sessionGeneration == sessionGeneration,
              let operation = operations[admission.operationID], !operation.retired,
              operation.generation == admission.operationGeneration else {
            throw OperationError(code: .accessRevoked)
        }
        try admission.authority.check()
        if let id = admission.grantID {
            guard let entry = operationBookmarks[id], entry.operationID == admission.operationID,
                  entry.generation == admission.bookmarkGeneration else {
                throw OperationError(code: .accessRevoked)
            }
        }
        if let expiry { try requireUnexpired(expiry) }
        if Task.isCancelled { throw OperationError(code: .cancelled) }
    }

    private func requireUnexpired(_ policy: FileGrantExpiryPolicy) throws {
        if case .until(let deadline) = policy, deadline <= Date() {
            throw OperationError(code: .accessRevoked)
        }
    }

    private func pruneExpiredBookmarks() {
        let now = Date()
        operationBookmarks = operationBookmarks.filter { _, entry in
            if case .until(let deadline) = entry.grant.expiryPolicy { return deadline > now }
            return true
        }
    }

    private func admittedBookmark(
        _ grant: FileGrant, admission: inout Admission, reading: Bool
    ) throws -> Data {
        try check(admission, expiry: grant.expiryPolicy)
        if reading {
            guard grant.role == .sourceRead else { throw OperationError(code: .permissionDenied) }
            try grant.validate(at: Date())
        } else { try grant.validate() }
        if let entry = operationBookmarks[grant.grantID] {
            guard entry.operationID == admission.operationID, grant.bookmarkData == nil,
                  grant.role == entry.grant.role,
                  grant.selectedResourceIdentity == entry.grant.selectedResourceIdentity,
                  grant.expiryPolicy == entry.grant.expiryPolicy else {
                throw OperationError(code: .accessRevoked)
            }
            admission.grantID = grant.grantID
            admission.bookmarkGeneration = entry.generation
            return entry.data
        }
        // An operation grant is usable only through this broker's registration.
        // Raw bookmark bytes cannot forge it or convert it into retained access.
        guard grant.expiryPolicy != .operation,
              let data = grant.bookmarkData, !data.isEmpty else {
            throw OperationError(code: .accessRevoked)
        }
        return data
    }

    private func reserveBookmark(_ id: UUID) throws {
        guard !bookmarkReservations.contains(id) else { throw OperationError(code: .resourceLimit) }
        let occupied = Set(operationBookmarks.keys).union(bookmarkReservations)
        guard occupied.contains(id) || occupied.count < 256 else { throw OperationError(code: .resourceLimit) }
        bookmarkReservations.insert(id)
    }

    private func selectedGrant(
        id: UUID, url: URL, role: FileGrantRole, retainBookmark: Bool,
        expiry: FileGrantExpiryPolicy, expectedIdentity: Data?, admission: Admission
    ) async throws -> FileGrant {
        try check(admission, expiry: expiry)
        guard let bookmarks = scopeProvider as? any FileAccessBookmarkProvider else {
            throw OperationError(code: .providerUnavailable)
        }
        if !retainBookmark { try reserveBookmark(id) }
        defer { if !retainBookmark { bookmarkReservations.remove(id) } }
        let selected = FileAccessResolvedSelection(selectionID: id, url: url, isStale: false)
        // The explicitly selected URL is the sole initial authority. Check before
        // every new acquisition; a successful start must always reach stop.
        let acquired: Bool
        do {
            try FileAccessNative.validateURL(url)
            try check(admission, expiry: expiry)
            acquired = try await scopeProvider.startAccessing(selected)
        } catch {
            try check(admission, expiry: expiry)
            throw FileAccessNative.mapped(error, permission: .permissionDenied)
        }
        guard acquired else {
            try check(admission, expiry: expiry)
            throw OperationError(code: .permissionDenied)
        }
        let grant: FileGrant
        let data: Data
        do {
            try check(admission, expiry: expiry)
            let identity = try await FileAccessNativeLane.shared.selectedIdentity(url, authority: admission.authority)
            try check(admission, expiry: expiry)
            if let expectedIdentity, identity != expectedIdentity { throw OperationError(code: .sourceChanged) }
            var options: URL.BookmarkCreationOptions = [.withSecurityScope]
            if role == .sourceRead { options.insert(.securityScopeAllowOnlyReadAccess) }
            data = try await bookmarks.makeBookmark(for: url, options: options)
            try check(admission, expiry: expiry)
            guard !data.isEmpty else { throw OperationError(code: .accessRevoked) }
            let finalIdentity = try await FileAccessNativeLane.shared.selectedIdentity(url, authority: admission.authority)
            try check(admission, expiry: expiry)
            guard finalIdentity == identity else { throw OperationError(code: .sourceChanged) }
            grant = FileGrant(schemaVersion: FileGrant.currentSchemaVersion, grantID: id, role: role,
                bookmarkData: retainBookmark ? data : nil, selectedResourceIdentity: identity,
                lastResolvedAt: Date(), stale: false, acquisitionCount: 0, expiryPolicy: expiry)
            try grant.validate(at: Date())
        } catch {
            await scopeProvider.stopAccessing(selected)
            try check(admission, expiry: expiry)
            throw FileAccessNative.mapped(error)
        }
        await scopeProvider.stopAccessing(selected)
        try check(admission, expiry: expiry)
        // No suspension from this check through insertion/return. Expired or
        // retired pending creations can never reinsert private bookmark bytes.
        if !retainBookmark {
            operationBookmarks[id] = PrivateBookmark(operationID: admission.operationID,
                generation: UUID(), grant: grant, data: data)
        }
        return grant
    }

    private func read(
        _ selection: FileAccessSelection, expectedIdentity: Data?, expiry: FileGrantExpiryPolicy?,
        admission: Admission, keepDescriptor: Bool
    ) async throws -> FileAccessNativeResult {
        guard selection.role == .sourceRead else { throw OperationError(code: .permissionDenied) }
        let resolved: FileAccessResolvedSelection
        let acquired: Bool
        do {
            try check(admission, expiry: expiry)
            resolved = try await scopeProvider.resolve(selection)
            try check(admission, expiry: expiry)
            guard resolved.selectionID == selection.id else { throw OperationError(code: .permissionDenied) }
            guard !resolved.isStale else { throw OperationError(code: .accessRevoked) }
            try FileAccessNative.validateURL(resolved.url)
            try check(admission, expiry: expiry)
            acquired = try await scopeProvider.startAccessing(resolved)
        } catch {
            try check(admission, expiry: expiry)
            throw FileAccessNative.mapped(error)
        }
        guard acquired else {
            try check(admission, expiry: expiry)
            throw OperationError(code: .permissionDenied)
        }
        var result: FileAccessNativeResult?
        var failure: (any Error)?
        do {
            try check(admission, expiry: expiry)
            try await ioObserver.reached(.beforeSourceRead, operationID: admission.operationID)
            try check(admission, expiry: expiry)
            result = try await FileAccessNativeLane.shared.read(resolved.url,
                expectedIdentity: expectedIdentity, expiry: expiry, operationID: admission.operationID,
                observer: coordinationObserver, keepDescriptor: keepDescriptor, authority: admission.authority)
            try check(admission, expiry: expiry)
        } catch { failure = error }
        await scopeProvider.stopAccessing(resolved)
        do {
            try check(admission, expiry: expiry)
            if let failure { throw failure }
            guard let result else { throw OperationError(code: .accessRevoked) }
            return result
        } catch {
            if let descriptor = result?.descriptor { try? await descriptor.close() }
            try check(admission, expiry: expiry)
            throw FileAccessNative.mapped(error)
        }
    }
}

/// Monotone synchronized seals, with no Foundation scope/URL/FD ownership.
/// Tickets never reach escaped descriptors; those retain independent lifetimes.
private nonisolated final class FileAccessLifetime: Sendable {
    private let active = Mutex(true)
    func retire() { active.withLock { $0 = false } }
    func requireActive() throws {
        guard active.withLock({ $0 }) else { throw OperationError(code: .accessRevoked) }
    }
}

private nonisolated struct FileAccessAuthorityTicket: Sendable {
    let session: FileAccessLifetime
    let operation: FileAccessLifetime
    func check() throws {
        try session.requireActive()
        try operation.requireActive()
    }
}

/// One executor for provider I/O and live FD methods: at most one blocking native
/// job at a time. Destruction releases use the independent bounded cleanup lane.
/// Enqueue/UnownedJob/runSynchronously are public installed _Concurrency APIs.
private nonisolated final class FileAccessNativeExecutor: SerialExecutor {
    static let shared = FileAccessNativeExecutor()
    private let queue = DispatchQueue(label: "LDUPdf.FileAccess.native", qos: .utility)

    private init() {}

    func enqueue(_ job: consuming ExecutorJob) {
        let pending = UnownedJob(job)
        let executor = asUnownedSerialExecutor()
        queue.async { pending.runSynchronously(on: executor) }
    }
}

private nonisolated struct FileAccessNativeResult: Sendable {
    let snapshot: FileAccessSourceSnapshot
    let descriptor: FileAccessReadDescriptor?
}

/// No await occurs inside a native method. Thread I/O policies therefore remain
/// paired on the same OS thread, including every error/cancellation return.
private actor FileAccessNativeLane {
    static let shared = FileAccessNativeLane()
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        FileAccessNativeExecutor.shared.asUnownedSerialExecutor()
    }

    func makeBookmark(_ url: URL, options: URL.BookmarkCreationOptions) throws -> Data {
        try Task.checkCancellation()
        return try FileAccessNative.withoutMaterialization {
            try FileAccessNative.validateURL(url)
            return try url.bookmarkData(options: options, includingResourceValuesForKeys: nil, relativeTo: nil)
        }
    }

    func resolve(_ selection: FileAccessSelection) throws -> FileAccessResolvedSelection {
        try Task.checkCancellation()
        return try FileAccessNative.withoutMaterialization {
            if let url = selection.selectedOutputURL {
                guard selection.role == .outputWrite, selection.bookmark.isEmpty else {
                    throw OperationError(code: .permissionDenied)
                }
                try FileAccessNative.validateURL(url)
                return FileAccessResolvedSelection(selectionID: selection.id, url: url, isStale: false)
            }
            var stale = false
            let url = try URL(resolvingBookmarkData: selection.bookmark,
                options: [.withSecurityScope, .withoutUI, .withoutMounting, .withoutImplicitStartAccessing],
                relativeTo: nil, bookmarkDataIsStale: &stale)
            try FileAccessNative.validateURL(url)
            return FileAccessResolvedSelection(selectionID: selection.id, url: url, isStale: stale)
        }
    }

    func start(_ selected: FileAccessResolvedSelection) throws -> Bool {
        try Task.checkCancellation()
        return try FileAccessNative.withoutMaterialization {
            selected.url.startAccessingSecurityScopedResource()
        }
    }

    func stop(_ selected: FileAccessResolvedSelection) {
        selected.url.stopAccessingSecurityScopedResource()
    }

    func selectedIdentity(_ url: URL, authority: FileAccessAuthorityTicket) throws -> Data {
        try Task.checkCancellation()
        try authority.check()
        return try FileAccessNative.withoutMaterialization {
            try authority.check()
            let fd = try FileAccessNative.openLocal(url, metadataOnly: true)
            defer { _ = Darwin.close(fd) }
            return FileAccessNative.identityData(try FileAccessNative.metadata(fd).identity)
        }
    }

    func read(
        _ url: URL, expectedIdentity: Data?, expiry: FileGrantExpiryPolicy?, operationID: UUID,
        observer: any FileAccessCoordinationObserver, keepDescriptor: Bool,
        authority: FileAccessAuthorityTicket?
    ) throws -> FileAccessNativeResult {
        try FileAccessNative.withoutMaterialization {
            try authority?.check()
            try FileAccessNative.check(expiry)
            // Reject absent/offline/remote/dataless resources BEFORE coordinating.
            let preflight = try FileAccessNative.openLocal(url, metadataOnly: true)
            let admitted: FileAccessMetadata
            do { admitted = try FileAccessNative.metadata(preflight) }
            catch { _ = Darwin.close(preflight); throw error }
            _ = Darwin.close(preflight)
            try FileAccessNative.requireIdentity(admitted, expected: expectedIdentity)
            guard admitted.isRegular else { throw OperationError(code: .unsupportedContent) }

            let coordinator = NSFileCoordinator(filePresenter: nil)
            var coordinationError: NSError?
            var outcome: Result<FileAccessSourceSnapshot, any Error>?
            var keptFD: Int32 = -1
            // Retain raw ownership until coordination returns and the final
            // cancellation/expiry/error checks admit transfer to an actor.
            defer { if keptFD >= 0 { _ = Darwin.close(keptFD) } }
            // Metadata-availability mode prevents coordination itself from
            // requesting ubiquitous contents. Native reads additionally disable
            // dataless materialization and reject SF_DATALESS, including races.
            observer.willCoordinateSource(operationID: operationID)
            try authority?.check()
            coordinator.coordinate(readingItemAt: url,
                options: [.withoutChanges, .immediatelyAvailableMetadataOnly], error: &coordinationError) { _ in
                outcome = Result {
                    try authority?.check()
                    try FileAccessNative.check(expiry)
                    // Coordination may rewrite /private/var to the /var alias.
                    // Never adopt a returned path: open only the original admitted
                    // selection with no-follow flags and the preflight identity.
                    let fd = try FileAccessNative.openLocal(url, metadataOnly: false)
                    var transferred = false
                    defer { if !transferred { _ = Darwin.close(fd) } }
                    let before = try FileAccessNative.metadata(fd)
                    guard before == admitted else { throw OperationError(code: .sourceChanged) }
                    try FileAccessNative.requireIdentity(before, expected: expectedIdentity)
                    guard before.isRegular else { throw OperationError(code: .unsupportedContent) }
                    try FileAccessNative.requireReadOnly(fd)
                    try observer.willReadCoordinatedSource(operationID: operationID, fileDescriptor: fd)
                    try authority?.check()
                    try FileAccessNative.check(expiry)
                    guard try FileAccessNative.metadata(fd) == before else { throw OperationError(code: .sourceChanged) }
                    let snapshot = try FileAccessNative.snapshot(fd, baseline: before, expiry: expiry,
                        authority: authority)
                    // Reopen only the same selected path with no-follow flags,
                    // catching rename/replacement/unlink while the FD was read.
                    try authority?.check()
                    let witness = try FileAccessNative.openLocal(url, metadataOnly: true)
                    defer { _ = Darwin.close(witness) }
                    guard try FileAccessNative.metadata(witness) == before else {
                        throw OperationError(code: .sourceChanged)
                    }
                    try FileAccessNative.check(expiry)
                    if keepDescriptor {
                        keptFD = fd
                        transferred = true
                    }
                    return snapshot
                }
            }
            // Cancellation while blocked does NOT mean coordination was aborted.
            // We do not share this non-Sendable coordinator across threads. Check
            // immediately on entry and after return; retain the lease until then.
            try authority?.check()
            try FileAccessNative.check(expiry)
            if let coordinationError { throw coordinationError }
            guard let outcome else { throw OperationError(code: .accessRevoked) }
            let snapshot = try outcome.get()
            let owner: FileAccessReadDescriptor?
            if keptFD >= 0 {
                owner = try FileAccessReadDescriptor(owningReadOnlyDescriptor: keptFD)
                keptFD = -1
            } else { owner = nil }
            return FileAccessNativeResult(snapshot: snapshot, descriptor: owner)
        }
    }
}

private nonisolated struct FileAccessMetadata: Equatable {
    let identity: FileAccessResourceIdentity
    let size: Int64
    let mode: UInt16
    let links: UInt16
    let modifiedSeconds: Int64
    let modifiedNanos: Int64
    let changedSeconds: Int64
    let changedNanos: Int64
    let generation: UInt32
    let flags: UInt32
    var isRegular: Bool { mode & UInt16(S_IFMT) == UInt16(S_IFREG) }
}

private nonisolated enum FileAccessNative {
    // Darwin supports trigger resolution only at process scope. This is a
    // restrictive, process-lifetime local-only posture, not a temporary global
    // switch around one operation (which would race unrelated threads). It does
    // not change OS/user configuration or widen sandbox/file authority.
    private static let automountDisabled: Bool = {
        let current = getiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS)
        guard current >= 0 else { return false }
        if current != IOPOL_VFS_TRIGGER_RESOLVE_OFF {
            guard setiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS,
                                IOPOL_VFS_TRIGGER_RESOLVE_OFF) == 0 else { return false }
        }
        return getiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS) == IOPOL_VFS_TRIGGER_RESOLVE_OFF
    }()

    static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    static func mapped(_ error: any Error, permission: OperationErrorCode = .accessRevoked) -> OperationError {
        if let error = error as? OperationError { return error }
        if error is CancellationError { return OperationError(code: .cancelled) }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case EACCES, EPERM, EBADF: return OperationError(code: permission)
            case ELOOP, ENOTDIR: return OperationError(code: .permissionDenied)
            case ENOENT, ESTALE: return OperationError(code: .accessRevoked)
            case ECANCELED: return OperationError(code: .cancelled)
            case ENOMEM, EMFILE, ENFILE, EFBIG, EOVERFLOW: return OperationError(code: .resourceLimit)
            default: return OperationError(code: .providerUnavailable)
            }
        }
        if ns.domain == NSCocoaErrorDomain {
            if ns.code == NSUserCancelledError { return OperationError(code: .cancelled) }
            if ns.code == NSFileReadNoPermissionError { return OperationError(code: permission) }
            if ns.code == NSFileReadNoSuchFileError { return OperationError(code: .accessRevoked) }
        }
        return OperationError(code: .providerUnavailable)
    }

    static func validateURL(_ url: URL) throws {
        // Inspect lexical components BEFORE any standardization/resolution.
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.path.hasPrefix("/"), !url.path.contains("\u{0000}"),
              !url.pathComponents.contains(".."), !url.pathComponents.contains(".") else {
            throw OperationError(code: .permissionDenied)
        }
    }

    /// O_NOFOLLOW_ANY atomically refuses symlinks in EVERY path component. No
    /// realpath, resolvingSymlinksInPath, directory scan or parent scope is used.
    static func openLocal(_ url: URL, metadataOnly: Bool) throws -> Int32 {
        try validateURL(url)
        try requireLocalMount(url)
        // O_NOFOLLOW_ANY already refuses leaf and ancestor symlinks. Combining
        // it with O_NOFOLLOW is rejected by Darwin with EINVAL.
        let flags = (metadataOnly ? O_EVTONLY : O_RDONLY) | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return Darwin.open(path, flags)
        }
        guard fd >= 0 else { throw posixError() }
        do {
            let state = try metadata(fd)
            guard state.flags & UInt32(SF_DATALESS) == 0 else { throw OperationError(code: .providerUnavailable) }
            var volume = statfs()
            guard fstatfs(fd, &volume) == 0 else { throw posixError() }
            guard volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw OperationError(code: .providerUnavailable) }
            return fd
        } catch {
            _ = Darwin.close(fd)
            throw error
        }
    }

    /// Inspect the cached mount table before any path open, so a missing item
    /// on an already mounted network volume does not initiate a remote lookup.
    /// This is mount metadata only, never a search for a substitute/parent grant.
    /// Recheck the actual opened FD's filesystem as well (mounts can change).
    static func requireLocalMount(_ url: URL) throws {
        let required = getfsstat(nil, 0, MNT_NOWAIT)
        guard required > 0, required <= 1024 else { throw OperationError(code: .providerUnavailable) }
        let capacity = Int(required) + 16
        var mounts: [Darwin.statfs] = Array(repeating: Darwin.statfs(), count: capacity)
        let count = mounts.withUnsafeMutableBufferPointer { buffer in
            getfsstat(buffer.baseAddress, Int32(buffer.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        }
        guard count > 0, Int(count) < capacity else { throw OperationError(code: .providerUnavailable) }
        let path = url.path
        var longest = -1
        var local = false
        for mount in mounts.prefix(Int(count)) {
            let root = withUnsafeBytes(of: mount.f_mntonname) { raw in
                String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            guard !root.isEmpty,
                  root == "/" || path == root || path.hasPrefix(root + "/") else { continue }
            if root.utf8.count > longest {
                longest = root.utf8.count
                local = mount.f_flags & UInt32(MNT_LOCAL) != 0
            }
        }
        guard longest >= 0, local else { throw OperationError(code: .providerUnavailable) }
    }

    static func metadata(_ fd: Int32) throws -> FileAccessMetadata {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posixError() }
        return FileAccessMetadata(identity: FileAccessResourceIdentity(
                volumeID: UInt64(UInt32(bitPattern: info.st_dev)), fileID: UInt64(info.st_ino)),
            size: Int64(info.st_size), mode: UInt16(info.st_mode), links: UInt16(info.st_nlink),
            modifiedSeconds: Int64(info.st_mtimespec.tv_sec), modifiedNanos: Int64(info.st_mtimespec.tv_nsec),
            changedSeconds: Int64(info.st_ctimespec.tv_sec), changedNanos: Int64(info.st_ctimespec.tv_nsec),
            generation: info.st_gen, flags: info.st_flags)
    }

    static func identityData(_ identity: FileAccessResourceIdentity) -> Data {
        Data([identity.volumeID, identity.fileID].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }

    static func requireIdentity(_ state: FileAccessMetadata, expected: Data?) throws {
        if let expected, identityData(state.identity) != expected { throw OperationError(code: .sourceChanged) }
    }

    static func requireReadOnly(_ fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL)
        let descriptorFlags = fcntl(fd, F_GETFD)
        guard flags >= 0, descriptorFlags >= 0 else { throw OperationError(code: .accessRevoked) }
        guard flags & O_ACCMODE == O_RDONLY, descriptorFlags & FD_CLOEXEC != 0 else {
            throw OperationError(code: .permissionDenied)
        }
    }

    static func check(_ expiry: FileGrantExpiryPolicy?) throws {
        try Task.checkCancellation()
        if let expiry, case .until(let deadline) = expiry, deadline <= Date() {
            throw OperationError(code: .accessRevoked)
        }
    }

    static func snapshot(
        _ fd: Int32, baseline: FileAccessMetadata, expiry: FileGrantExpiryPolicy?,
        authority: FileAccessAuthorityTicket?
    ) throws -> FileAccessSourceSnapshot {
        guard baseline.isRegular, baseline.size >= 0 else { throw OperationError(code: .unsupportedContent) }
        // Bound snapshot memory rather than admitting an attacker-controlled size.
        // Larger imports need a separate streaming/private-revision admission API.
        let maximumBytes: Int64 = 512 * 1024 * 1024
        guard baseline.size <= maximumBytes else { throw OperationError(code: .resourceLimit) }
        var bytes = Data()
        var hash = SHA256()
        var offset: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while offset < baseline.size {
            try authority?.check()
            try check(expiry)
            guard try metadata(fd) == baseline else { throw OperationError(code: .sourceChanged) }
            let requested = min(buffer.count, Int(baseline.size - offset))
            let count = buffer.withUnsafeMutableBytes { Darwin.pread(fd, $0.baseAddress, requested, off_t(offset)) }
            if count < 0 {
                if errno == EINTR { continue }
                throw posixError()
            }
            guard count > 0 else { throw OperationError(code: .sourceChanged) }
            let chunk = Data(buffer.prefix(count))
            bytes.append(chunk)
            hash.update(data: chunk)
            offset += Int64(count)
            try authority?.check()
            try check(expiry)
            guard try metadata(fd) == baseline else { throw OperationError(code: .sourceChanged) }
        }
        try authority?.check()
        try check(expiry)
        guard try metadata(fd) == baseline else { throw OperationError(code: .sourceChanged) }
        return FileAccessSourceSnapshot(bytes: bytes, fingerprint: FileAccessFingerprint(
            identity: baseline.identity, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(),
            byteCount: offset))
    }

    /// Keep automount resolution disabled for the process, and prevent dataless
    /// materialization for this native work item. No suspension is permitted;
    /// only the thread-local materialization policy is restored on exit.
    static func withoutMaterialization<Value>(_ body: () throws -> Value) throws -> Value {
        guard automountDisabled,
              getiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS) == IOPOL_VFS_TRIGGER_RESOLVE_OFF else {
            throw OperationError(code: .providerUnavailable)
        }
        let materialize = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        guard materialize >= 0 else { throw OperationError(code: .providerUnavailable) }
        guard setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
                            IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
            throw OperationError(code: .providerUnavailable)
        }
        defer { _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, materialize) }
        return try body()
    }
}
