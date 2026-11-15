#if DEBUG
import AppKit
import CryptoKit
import Darwin
import Dispatch
import Foundation
import Synchronization

/// Explicit debugger entry only. Nothing calls this on launch or installs a menu.
/// Return YES means admitted, not qualified. Poll latestReceiptJSON for completion.
@objc(LDUPdfT010GrantQualificationEntry)
nonisolated final class T010GrantQualificationEntry: NSObject {
    private static let gate = Mutex(T010Gate())

    @objc(prepareFixtureAtPath:expectedSHA256:)
    static func prepareFixture(atPath path: String, expectedSHA256 hash: String) -> Bool {
        submit(.prepare(path, hash))
    }

    @objc(showSelectionPanel)
    static func showSelectionPanel() -> Bool { submit(.select) }

    @objc(reopenRetained)
    static func reopenRetained() -> Bool { submit(.reopen) }

    /// Exact strings: readable | stale | posixDenied. Expectations never supply results.
    @objc(probeRetainedExpecting:)
    static func probeRetained(expecting expectation: String) -> Bool { submit(.probe(expectation)) }

    @objc(renewRetainedAtExactPath:)
    static func renewRetained(atExactPath path: String) -> Bool { submit(.renew(path)) }

    /// Explicit retained-authority/FD diagnostic; no panel, source selection or launch hook.
    @objc(qualifyRetainedDescriptor)
    static func qualifyRetainedDescriptor() -> Bool { submit(.qualifyRetainedDescriptor) }

    @objc(latestReceiptJSON)
    static func latestReceiptJSON() -> String { gate.withLock { $0.receipt } }

    /// Explicit debugger diagnostic ONLY; never the retained-authority filename/data.
    @objc(privateReceiptPathForDebugger)
    static func privateReceiptPathForDebugger() -> String? { gate.withLock { $0.receiptPath } }

    private static func submit(_ command: T010Command) -> Bool {
        let accepted = gate.withLock { state in
            guard !state.busy else { return false }
            state.busy = true
            state.receiptPath = nil
            state.receipt = "{\"schemaVersion\":1,\"phase\":\"" + command.phase
                + "\",\"status\":\"RUNNING\",\"pid\":" + String(getpid()) + "}"
            return true
        }
        guard accepted else { return false }
        // Exactly one admitted task, with no detached work or accumulating queue.
        Task {
            let completed = await T010Runner.shared.execute(command)
            gate.withLock { state in
                state.receipt = completed.json
                state.receiptPath = completed.receiptPath
                state.busy = false
            }
        }
        return true
    }
}

private nonisolated struct T010Gate: Sendable {
    var busy = false
    var receipt = "{\"schemaVersion\":1,\"phase\":\"idle\",\"status\":\"UNRUN\"}"
    var receiptPath: String?
}

private nonisolated enum T010Command: Sendable {
    case prepare(String, String), select, reopen, probe(String), renew(String)
    case qualifyRetainedDescriptor
    var phase: String {
        switch self {
        case .prepare: return "baseline"
        case .select: return "manualSelection"
        case .reopen: return "freshProcessReopen"
        case .probe: return "retainedProbe"
        case .renew: return "manualRenewal"
        case .qualifyRetainedDescriptor: return "retainedDescriptorQualification"
        }
    }
}

/// Same public executor-job pattern as FileGrantStore; no SDK handle is sent here.
private nonisolated final class T010Executor: SerialExecutor {
    static let shared = T010Executor()
    private let queue = DispatchQueue(label: "LDUPdf.T010Qualification", qos: .utility)
    func enqueue(_ job: consuming ExecutorJob) {
        let pending = UnownedJob(job)
        let executor = asUnownedSerialExecutor()
        queue.async { pending.runSynchronously(on: executor) }
    }
}

private nonisolated struct T010TraceValues: Codable, Sendable {
    var bookmarkCalls = 0
    var readOnlyBookmarkOptions = true
    var resolveCalls = 0
    var lastResolvedIsStale: Bool?
    var startCalls = 0
    var startTrue = 0
    var startFalse = 0
    var stopCalls = 0
    var coordinateCalls = 0
    var coordinatedReadCalls = 0
    var coordinationOffMain = true
    var coordinatedFDReadOnly = true
    var coordinatedFDCloseOnExec = true
}

/// Observation only: the exact Foundation return values and URLs are forwarded.
/// No fake scope authority, supplied bytes, flag edits, alternate URLs or oracle.
private nonisolated final class T010Trace: FileAccessBookmarkProvider, FileAccessCoordinationObserver {
    private let foundation = FoundationFileAccessScopeProvider()
    private let values = Mutex(T010TraceValues())

    func snapshot() -> T010TraceValues { values.withLock { $0 } }
    func makeBookmark(for url: URL, options: URL.BookmarkCreationOptions) async throws -> Data {
        values.withLock {
            $0.bookmarkCalls += 1
            $0.readOnlyBookmarkOptions = $0.readOnlyBookmarkOptions
                && options.contains(.withSecurityScope) && options.contains(.securityScopeAllowOnlyReadAccess)
        }
        return try await foundation.makeBookmark(for: url, options: options)
    }
    func resolve(_ selection: FileAccessSelection) async throws -> FileAccessResolvedSelection {
        values.withLock { $0.resolveCalls += 1 }
        let result = try await foundation.resolve(selection)
        values.withLock { $0.lastResolvedIsStale = result.isStale }
        return result
    }
    func startAccessing(_ selection: FileAccessResolvedSelection) async throws -> Bool {
        values.withLock { $0.startCalls += 1 }
        let acquired = try await foundation.startAccessing(selection)
        values.withLock { if acquired { $0.startTrue += 1 } else { $0.startFalse += 1 } }
        return acquired
    }
    func stopAccessing(_ selection: FileAccessResolvedSelection) async {
        await foundation.stopAccessing(selection)
        values.withLock { $0.stopCalls += 1 }
    }
    func willCoordinateSource(operationID: UUID) {
        values.withLock {
            $0.coordinateCalls += 1
            $0.coordinationOffMain = $0.coordinationOffMain && !Thread.isMainThread
        }
    }
    func willReadCoordinatedSource(operationID: UUID, fileDescriptor fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL), descriptorFlags = fcntl(fd, F_GETFD)
        values.withLock {
            $0.coordinatedReadCalls += 1
            $0.coordinationOffMain = $0.coordinationOffMain && !Thread.isMainThread
            $0.coordinatedFDReadOnly = $0.coordinatedFDReadOnly && flags >= 0 && flags & O_ACCMODE == O_RDONLY
            $0.coordinatedFDCloseOnExec = $0.coordinatedFDCloseOnExec
                && descriptorFlags >= 0 && descriptorFlags & FD_CLOEXEC != 0
        }
        try T010IO.requireBackground()
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw T010IO.posix() }
        guard info.st_size >= 0, info.st_size <= T010IO.maximumFixtureBytes else {
            throw OperationError(code: .resourceLimit)
        }
        // Observation hook can refuse oversized/non-read-only input; it supplies no result.
        guard flags >= 0, descriptorFlags >= 0, flags & O_ACCMODE == O_RDONLY,
              descriptorFlags & FD_CLOEXEC != 0 else { throw OperationError(code: .verificationFailed) }
    }
}

/// Only this closed receipt type is ever returned. Never encode T010Retained here.
private nonisolated struct T010Receipt: Codable, Sendable {
    let schemaVersion = 1
    let phase: String
    let pid = getpid()
    var status = "UNQUALIFIED"
    var error: OperationErrorCode?
    var persistenceError: OperationErrorCode?
    var checks: [String: Bool] = [:]
    var baselineErrno: Int32?
    var baselineCloseErrno: Int32?
    var scopedOpenErrno: Int32?
    var resolvedIsStale: Bool?
    var readError: OperationErrorCode?
    var freshProcess: Bool?
    var retainedWriterPID: Int32?
    var observedSHA256: String?
    var observedByteCount: Int64?
    var trace: T010TraceValues?
    var cleanupAccountedBefore: Int?
    var cleanupAccountedAfter: Int?
    var cleanupFailedCloseCount: Int?
    var cleanupFirstCloseErrno: Int32?
    var rawCloseFailureCount = 0
    var rawFirstCloseErrno: Int32?
    var descriptorQualification: T010DescriptorReceipt?
}

/// Sanitized observations only; never encode grants, paths, FD numbers or source text.
private nonisolated struct T010DescriptorReceipt: Codable, Sendable {
    let proofScope = "nonPDFdescriptorconsumerrefusal"
    let bindingProvenance = "uncommittedSyntheticCorrelationOnly"
    var workerPID: Int32?
    var workerError: OperationErrorCode?
    var workerSourceObservationCount: Int?
    var workerSourceSHA256: String?
    var workerSourceByteCount: Int64?
    var receivedHandleCount: Int?
    var closedHandleCount: Int?
    var closePassCount: Int?
    var rollbackAttemptCount: Int?
    var nativeEntryCount: Int?
    var nativeCheckpointReached: Bool?
    var nativeLifecycleBalanced: Bool?
    var workerIsMainThread: Bool?
    var clientIdleBefore: Bool?
    var client: T010ClientReceipt?
    var parentStageReadbackEmpty: Bool?
    var stageRemoved: Bool?
}
private nonisolated struct T010ClientReceipt: Codable, Sendable {
    let submittedJobs: Int
    let terminalResumptions: Int
    let ignoredLateReplies: Int
    let ownedHandleCount: Int
    let duplicatedHandleCount: Int
    let closedHandleCount: Int
    let closeFailureCount: Int
    let activeConnectionCount: Int
    let activeWorkerProcessCount: Int
    let pendingJobCount: Int

    init(_ value: DocumentWorkerClientObservation) {
        submittedJobs = value.submittedJobs; terminalResumptions = value.terminalResumptions
        ignoredLateReplies = value.ignoredLateReplies; ownedHandleCount = value.ownedHandleCount
        duplicatedHandleCount = value.duplicatedHandleCount; closedHandleCount = value.closedHandleCount
        closeFailureCount = value.closeFailureCount; activeConnectionCount = value.activeConnectionCount
        activeWorkerProcessCount = value.activeWorkerProcessIDs.count; pendingJobCount = value.pendingJobCount
    }
    var drained: Bool {
        ownedHandleCount == 0 && activeConnectionCount == 0 && activeWorkerProcessCount == 0 && pendingJobCount == 0
    }
    var exactTransfer: Bool {
        drained && submittedJobs == 1 && terminalResumptions == 1 && ignoredLateReplies == 0
            && duplicatedHandleCount == 2 && closedHandleCount == 2 && closeFailureCount == 0
    }
}
private nonisolated struct T010DescriptorExchange: Sendable {
    var reply: DescriptorQualificationReply?
    var error: OperationErrorCode?
    var idleBefore = false
    var counters: T010ClientReceipt?
}
private nonisolated struct T010DescriptorStage: Sendable {
    let directoryFD: Int32
    let name: String
    var handle: FileHandle?
    var identity: Data?
}

private nonisolated struct T010Completed: Sendable { let json: String; let receiptPath: String? }
private nonisolated struct T010Fixture: Codable, Sendable {
    let exactPath: String
    let expectedSHA256: String
}
/// Private authority, deliberately retained with panel disclosure; never exported.
private nonisolated struct T010Retained: Codable, Sendable {
    let schemaVersion: Int
    let grant: FileGrant
    let fixture: T010Fixture
    let writerPID: Int32
    let baselineDenied: Bool
}

private actor T010Runner {
    static let shared = T010Runner()
    nonisolated var unownedExecutor: UnownedSerialExecutor { T010Executor.shared.asUnownedSerialExecutor() }
    private var prepared: T010Fixture?

    func execute(_ command: T010Command) async -> T010Completed {
        var receipt = T010Receipt(phase: command.phase)
        let trace = T010Trace()
        let broker = FileGrantStore(scopeProvider: trace, coordinationObserver: trace)
        let operation = UUID()
        let before = await FileAccessReadDescriptor.finishPendingReleases()
        receipt.cleanupAccountedBefore = before.accountedDescriptorCount
        do {
            try T010IO.requireBackground()
            receipt.checks["harnessIOOffMain"] = true
            switch command {
            case .prepare(let path, let hash):
                prepared = nil
                let fixture = try T010IO.fixture(path, hash)
                let baseline = try T010IO.openOnly(URL(fileURLWithPath: fixture.exactPath))
                receipt.baselineErrno = baseline.openErrno
                receipt.baselineCloseErrno = baseline.closeErrno
                let denied = baseline.openErrno == EACCES || baseline.openErrno == EPERM
                receipt.checks["prePanelReadOnlyOpenDenied"] = denied
                receipt.checks["baselineNoContentRead"] = true
                receipt.checks["unexpectedBaselineFDClosed"] = baseline.closeErrno == nil
                guard denied, baseline.closeErrno == nil else { throw OperationError(code: .providerUnqualified) }
                prepared = fixture
                receipt.status = "READY_FOR_MANUAL_PANEL"
            case .select:
                guard let fixture = prepared else { throw OperationError(code: .providerUnqualified) }
                // Consume the prepared phase even on wrong selection/cancellation.
                prepared = nil
                // Recheck immediately before the explicit panel: preparation may be old.
                let baseline = try T010IO.openOnly(URL(fileURLWithPath: fixture.exactPath))
                receipt.baselineErrno = baseline.openErrno
                receipt.baselineCloseErrno = baseline.closeErrno
                let denied = baseline.openErrno == EACCES || baseline.openErrno == EPERM
                receipt.checks["prePanelReadOnlyOpenDenied"] = denied
                receipt.checks["baselineNoContentRead"] = true
                guard denied, baseline.closeErrno == nil else { throw OperationError(code: .providerUnqualified) }
                guard let selected = await Self.panel(for: fixture, renewal: false) else {
                    throw OperationError(code: .cancelled)
                }
                try T010IO.requireExactSelection(selected, fixture: fixture)
                receipt.checks["exactPanelSelection"] = true
                let grant = try await broker.createGrant(for: selected, role: .sourceRead,
                    bookmarkPolicy: .deliberateReopen, expiryPolicy: .session, operationID: operation)
                try Self.requireRetained(grant)
                try await exercise(grant, broker: broker, operation: operation, fixture: fixture, receipt: &receipt)
                try persist(grant, fixture: fixture, baselineDenied: denied, receipt: &receipt)
                receipt.status = "OBSERVED"
            case .reopen:
                let retained = try loadRetained()
                receipt.retainedWriterPID = retained.writerPID
                receipt.freshProcess = retained.writerPID != getpid()
                guard retained.writerPID != getpid(), retained.baselineDenied else {
                    throw OperationError(code: .providerUnqualified)
                }
                try await exercise(retained.grant, broker: broker, operation: operation,
                    fixture: retained.fixture, receipt: &receipt)
                receipt.status = "OBSERVED"
            case .probe(let expectation):
                guard ["readable", "stale", "posixDenied"].contains(expectation) else {
                    throw OperationError(code: .unsupportedContent)
                }
                let retained = try loadRetained()
                receipt.retainedWriterPID = retained.writerPID
                receipt.freshProcess = retained.writerPID != getpid()
                guard let bookmark = retained.grant.bookmarkData else {
                    throw OperationError(code: .accessRevoked)
                }
                let selection = FileAccessSelection(id: retained.grant.grantID,
                    bookmark: bookmark, role: .sourceRead)
                let resolved = try await trace.resolve(selection)
                receipt.resolvedIsStale = resolved.isStale
                // POSIX-only probe uses the actual resolved URL and real scope, never a fallback.
                // If stale, the broker must refuse before acquiring any scope.
                if expectation == "posixDenied", !resolved.isStale {
                    let acquired = try await trace.startAccessing(resolved)
                    if acquired {
                        do {
                            let opened = try T010IO.openOnly(resolved.url)
                            receipt.scopedOpenErrno = opened.openErrno
                            receipt.checks["scopedOpenSucceeded"] = opened.openErrno == nil
                            if let closeError = opened.closeErrno {
                                receipt.rawCloseFailureCount += 1
                                receipt.rawFirstCloseErrno = closeError
                            }
                        } catch {
                            await trace.stopAccessing(resolved)
                            throw error
                        }
                        await trace.stopAccessing(resolved)
                    }
                }
                do {
                    try await exercise(retained.grant, broker: broker, operation: operation,
                        fixture: retained.fixture, receipt: &receipt)
                } catch { receipt.readError = T010IO.code(error) }
                let matches: Bool
                switch expectation {
                case "readable": matches = !resolved.isStale && receipt.readError == nil
                case "stale": matches = resolved.isStale && receipt.readError == .accessRevoked
                default:
                    matches = !resolved.isStale && receipt.readError == .accessRevoked
                        && (receipt.scopedOpenErrno == EACCES || receipt.scopedOpenErrno == EPERM)
                }
                receipt.checks["requestedObservationMatched"] = matches
                guard matches else { throw OperationError(code: .providerUnqualified) }
                receipt.status = "OBSERVED"
            case .qualifyRetainedDescriptor:
                receipt.descriptorQualification = T010DescriptorReceipt()
                let retained = try loadRetained() // Existing private IO alone loads opaque authority.
                receipt.retainedWriterPID = retained.writerPID
                receipt.freshProcess = retained.writerPID != getpid()
                guard retained.writerPID != getpid(), before.failedCloseCount == 0,
                      before.accountedDescriptorCount == 0 else { throw OperationError(code: .providerUnqualified) }
                // Scope this diagnostic to the approved, unchanged non-PDF fixture.
                try T010IO.requireDescriptorFixture(retained)
                // Preserve the existing snapshot/original/duplicate evidence and common terminal gate.
                try await exercise(retained.grant, broker: broker, operation: operation,
                    fixture: retained.fixture, receipt: &receipt)
                try await qualifyDescriptor(retained, broker: broker, operation: operation, receipt: &receipt)
                receipt.status = "OBSERVED"
            case .renew(let path):
                let retained = try loadRetained()
                let fixture = try T010IO.fixture(path, retained.fixture.expectedSHA256)
                guard let selected = await Self.panel(for: fixture, renewal: true) else {
                    throw OperationError(code: .cancelled)
                }
                try T010IO.requireExactSelection(selected, fixture: fixture)
                receipt.checks["exactPanelSelection"] = true
                let renewed = try await broker.renew(retained.grant, explicitlyReselectedURL: selected,
                    operationID: operation)
                let old = retained.grant
                let identityKept = renewed.grantID == old.grantID
                    && renewed.selectedResourceIdentity == old.selectedResourceIdentity
                    && renewed.role == old.role && renewed.expiryPolicy == old.expiryPolicy
                    && renewed.schemaVersion == old.schemaVersion && renewed.acquisitionCount == old.acquisitionCount
                receipt.checks["renewalMetadataIdentityPreserved"] = identityKept
                guard identityKept else { throw OperationError(code: .sourceChanged) }
                try Self.requireRetained(renewed)
                try await exercise(renewed, broker: broker, operation: operation, fixture: fixture, receipt: &receipt)
                try persist(renewed, fixture: fixture, baselineDenied: retained.baselineDenied, receipt: &receipt)
                receipt.status = "OBSERVED"
            }
        } catch {
            receipt.error = T010IO.code(error)
            receipt.status = receipt.error == .cancelled ? "CANCELLED" : "UNQUALIFIED"
        }
        // Entire phase terminal, including baseline, invalid input, cancel and error.
        _ = await broker.retireOperation(operation)
        await broker.retireSession()
        receipt.checks["brokerRetired"] = true
        let after = await FileAccessReadDescriptor.finishPendingReleases()
        receipt.cleanupAccountedAfter = after.accountedDescriptorCount
        receipt.cleanupFailedCloseCount = after.failedCloseCount
        receipt.cleanupFirstCloseErrno = after.firstCloseErrno
        let observed = trace.snapshot()
        receipt.trace = observed
        receipt.checks["scopeStartsBalanced"] = observed.startTrue == observed.stopCalls
        receipt.checks["descriptorAccountingReturnedToBaseline"] = after.accountedDescriptorCount == before.accountedDescriptorCount
        if observed.coordinatedReadCalls > 0 {
            receipt.checks["nativeCoordinatedReadOffMain"] = observed.coordinationOffMain
            receipt.checks["nativeCoordinatedFDReadOnly"] = observed.coordinatedFDReadOnly
            receipt.checks["nativeCoordinatedFDCloseOnExec"] = observed.coordinatedFDCloseOnExec
        }
        if receipt.status == "OBSERVED", receipt.readError == nil {
            let completeReadEvidence = observed.startTrue >= 2 && observed.coordinateCalls >= 2
                && observed.coordinatedReadCalls >= 2
                && receipt.checks["snapshotHashAndIdentityMatch"] == true
                && receipt.checks["originalAndDuplicateFDVerified"] == true
                && receipt.checks["independentDescriptorDuplicated"] == true
            receipt.checks["completeReadEvidence"] = completeReadEvidence
            if !completeReadEvidence { receipt.status = "UNQUALIFIED"; receipt.error = .verificationFailed }
        }
        if observed.startTrue != observed.stopCalls || after.failedCloseCount != 0
            || after.accountedDescriptorCount != before.accountedDescriptorCount || receipt.rawCloseFailureCount != 0
            || !observed.coordinationOffMain || !observed.coordinatedFDReadOnly || !observed.coordinatedFDCloseOnExec
            || !observed.readOnlyBookmarkOptions {
            receipt.status = "UNQUALIFIED"
            receipt.error = .verificationFailed
        }
        var receiptPath: String?
        do {
            let encoded = try JSONEncoder().encode(receipt)
            let directory = try T010IO.privateDirectory()
            try T010IO.writePrivate(encoded, name: "latest-receipt.json", directory: directory)
            let readback = try T010IO.readPrivate("latest-receipt.json", directory: directory)
            guard readback == encoded else { throw OperationError(code: .verificationFailed) }
            receipt.checks["privateReceiptWriteReadback"] = true
            // Persist the observation of the first completed, verified persistence cycle.
            try T010IO.writePrivate(JSONEncoder().encode(receipt), name: "latest-receipt.json", directory: directory)
            receiptPath = directory.appendingPathComponent("latest-receipt.json").path
        } catch {
            receipt.status = "UNQUALIFIED"
            receipt.persistenceError = T010IO.code(error)
        }
        let data = try? JSONEncoder().encode(receipt)
        let json = data.flatMap { String(data: $0, encoding: .utf8) }
            ?? "{\"schemaVersion\":1,\"status\":\"UNQUALIFIED\",\"error\":\"verificationFailed\"}"
        return T010Completed(json: json, receiptPath: receiptPath)
    }

    /// The panel stays on MainActor. User operates every visible step.
    @MainActor private static func panel(for fixture: T010Fixture, renewal: Bool) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.canCreateDirectories = false
        panel.directoryURL = URL(fileURLWithPath: fixture.exactPath).deletingLastPathComponent()
        panel.title = renewal ? "Renew synthetic T010 fixture only" : "Select synthetic T010 fixture only"
        panel.message = "Select ONLY the parent-created synthetic fixture. No personal files. "
            + "A private security-scoped bookmark will be retained in this app for explicit fresh-process reopen. "
            + "Cancel if this is not the intended synthetic file."
        return await withCheckedContinuation { continuation in
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
        }
    }

    nonisolated private static func requireRetained(_ grant: FileGrant) throws {
        try grant.validate(at: Date())
        guard grant.role == .sourceRead, grant.expiryPolicy == .session,
              let bookmark = grant.bookmarkData, !bookmark.isEmpty else {
            throw OperationError(code: .verificationFailed)
        }
    }

    private func exercise(_ grant: FileGrant, broker: FileGrantStore, operation: UUID,
                          fixture: T010Fixture, receipt: inout T010Receipt) async throws {
        var owners: [FileAccessReadDescriptor] = []
        var failure: (any Error)?
        do {
            let snapshot = try await broker.readSnapshot(for: grant, operationID: operation)
            let computed = T010IO.hash(snapshot.bytes)
            receipt.observedSHA256 = computed
            receipt.observedByteCount = Int64(snapshot.bytes.count)
            let identity = try snapshot.sourceIdentity
            let snapshotMatches = computed == fixture.expectedSHA256 && snapshot.fingerprint.sha256 == computed
                && snapshot.fingerprint.byteCount == Int64(snapshot.bytes.count)
                && identity.resourceIdentifier == grant.selectedResourceIdentity
                && identity.contentHash == computed
            receipt.checks["snapshotHashAndIdentityMatch"] = snapshotMatches
            guard snapshotMatches else { throw OperationError(code: .verificationFailed) }
            let prepared = try await broker.prepareReadDescriptor(for: grant, operationID: operation)
            owners.append(prepared.descriptor)
            guard prepared.fingerprint == snapshot.fingerprint, prepared.sourceIdentity == identity else {
                throw OperationError(code: .sourceChanged)
            }
            let copy = try await prepared.descriptor.duplicate()
            owners.append(copy)
            for owner in owners {
                let observed = try await owner.withUnsafeFileDescriptor { fd in
                    try T010IO.inspectAndHash(fd)
                }
                let matches = observed.fingerprint == snapshot.fingerprint
                    && observed.identity == grant.selectedResourceIdentity && observed.offMain
                    && observed.readOnly && observed.closeOnExec
                receipt.checks["originalAndDuplicateFDVerified"] = matches
                guard matches else { throw OperationError(code: .verificationFailed) }
            }
            receipt.checks["independentDescriptorDuplicated"] = owners.count == 2
        } catch { failure = error }
        // Independent close obligation for every owner, on every throwing path.
        for owner in owners {
            do { try await owner.close() }
            catch { if failure == nil { failure = error } }
        }
        if let failure { throw failure }
    }

    /// Retained scope resolution remains inside the broker. Only an owned CLOEXEC
    /// duplicate escapes the actor's serialized borrow; its original owner stays live.
    private func qualifyDescriptor(_ retained: T010Retained, broker: FileGrantStore, operation: UUID,
                                   receipt: inout T010Receipt) async throws {
        var detail = T010DescriptorReceipt()
        defer { receipt.descriptorQualification = detail }
        var owner: FileAccessReadDescriptor?, borrowed: FileHandle?, stage: T010DescriptorStage?
        var expected: FileAccessFingerprint?
        var failure: (any Error)?
        do {
            let prepared = try await broker.prepareReadDescriptor(for: retained.grant, operationID: operation)
            owner = prepared.descriptor
            expected = prepared.fingerprint
            guard prepared.sourceIdentity.resourceIdentifier == retained.grant.selectedResourceIdentity,
                  prepared.sourceIdentity.contentHash == retained.fixture.expectedSHA256 else {
                throw OperationError(code: .sourceChanged)
            }
            let fingerprint = prepared.fingerprint
            let raw = try await prepared.descriptor.withUnsafeFileDescriptor { fd in
                let actual = try T010IO.inspectAndHash(fd)
                try T010IO.requireDescriptorSource(fd, actual: actual, expected: fingerprint)
                let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
                guard copy >= 0 else { throw T010IO.posix() }
                return copy // Owned duplicate only, never the borrowed actor FD.
            }
            borrowed = FileHandle(fileDescriptor: raw, closeOnDealloc: false)
            try T010IO.createDescriptorStage(&stage)
            guard let source = borrowed, let output = stage?.handle, let stageIdentity = stage?.identity else {
                throw OperationError(code: .verificationFailed)
            }
            // New uncommitted metadata only: no persisted DocumentSession,
            // revision or real PDF page is asserted by these correlation UUIDs.
            let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
            let request = OperationRequest(operationID: operation, sessionID: session, expectedRevisionID: revision,
                command: .extractPages(range: OrderedPageRange(pageIDs: [PageID(rawValue: UUID())])),
                idempotencyKey: UUID())
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: request,
                sources: [WorkerSourceDescriptor(operationID: operation, sessionID: session,
                    revision: RevisionBinding(revisionID: revision, contentHash: prepared.sourceIdentity.contentHash),
                    identity: prepared.sourceIdentity, byteCount: fingerprint.byteCount)],
                stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: stageIdentity, byteLimit: 4096))
            try WorkerTransportCodec.validate(transport)
            receipt.checks["diagnosticBindingHasNoPublicationIntent"] = request.outputIntent == nil && request.consentReceipt == nil
            let exchange = await Self.descriptorExchange(DescriptorQualificationRequest(transport: transport, checkpoint: .none),
                source: source, stage: output)
            detail.clientIdleBefore = exchange.idleBefore
            detail.client = exchange.counters
            receipt.checks["clientTransferDuplicatesClosedExactlyOnce"] = exchange.counters?.exactTransfer == true
            if let reply = exchange.reply {
                detail.workerError = reply.error?.code
                if let observed = reply.observation {
                    detail.workerPID = observed.processID
                    detail.workerSourceObservationCount = observed.sources.count
                    detail.receivedHandleCount = observed.receivedHandleCount
                    detail.closedHandleCount = observed.closedHandleCount
                    detail.closePassCount = observed.closePassCount
                    detail.rollbackAttemptCount = observed.rollbackAttemptCount
                    detail.nativeEntryCount = observed.nativeEntryCount
                    detail.nativeCheckpointReached = observed.nativeCheckpointReached
                    detail.nativeLifecycleBalanced = observed.nativeLifecycleBalanced
                    detail.workerIsMainThread = observed.isMainThread
                    if observed.sources.count == 1 {
                        detail.workerSourceSHA256 = observed.sources[0].after.contentHash
                        detail.workerSourceByteCount = observed.sources[0].byteCount
                    }
                }
            }
            if let error = exchange.error { throw OperationError(code: error) }
            guard exchange.idleBefore, exchange.counters?.exactTransfer == true,
                  let reply = exchange.reply, let observed = reply.observation else {
                throw OperationError(code: .verificationFailed)
            }
            // DocumentWorkerClient already bound this PID to the connection's
            // exact signed helper requirement. Decoder PID metadata is no authority.
            let peer = observed.processID > 0 && observed.processID != getpid() && reply.operationID == operation
            let bytes = observed.sources.count == 1 && observed.sources[0].before == prepared.sourceIdentity
                && observed.sources[0].after == prepared.sourceIdentity && observed.sources[0].byteCount == fingerprint.byteCount
            let refusal = reply.error?.code == .invalidPDF && observed.phase == .finished
                && observed.terminalOutcomeClaimed && !observed.isMainThread
                && observed.receivedHandleCount == 2 && observed.closedHandleCount == 2 && observed.closePassCount == 1
                && observed.stage == nil && observed.writtenStage == nil && observed.rollbackAttemptCount == 0
                && observed.nativeEntryCount == 0 && observed.nativeLifecycleBalanced == nil && !observed.nativeCheckpointReached
                && observed.activeNativeJobs == 0 && observed.pendingJobs == 0
            receipt.checks["clientBoundSignedHelperPID"] = peer
            receipt.checks["workerActualSourceIdentityHashAndByteCountMatch"] = bytes
            receipt.checks["safeNonPDFRefusalBeforeNativeProducer"] = refusal
            // O_RDONLY was enforced at actual receiver admission; no pwrite probe
            // or successful canary/native parse/render is claimed for this input.
            receipt.checks["receiverReadOnlySourceAdmission"] = bytes && refusal
            guard peer, bytes, refusal else { throw OperationError(code: .verificationFailed) }
        } catch { failure = error }
        // These borrowed wrappers have exactly one explicit close attempt, even
        // after RPC error/cancellation. Transfer duplicates belong to the client.
        if let borrowed {
            receipt.checks["borrowedSourceClosedOnce"] = T010IO.closeDescriptorHandle(borrowed, receipt: &receipt)
        }
        if let owner {
            do {
                if let expected {
                    let actual = try await owner.withUnsafeFileDescriptor { fd in try T010IO.inspectAndHash(fd) }
                    receipt.checks["originalSourceUnchangedAfterClientAndBorrowClose"] = actual.fingerprint == expected
                    guard actual.fingerprint == expected else { throw OperationError(code: .sourceChanged) }
                }
            } catch { if failure == nil { failure = error } }
            do { try await owner.close() } catch { if failure == nil { failure = error } }
        }
        if let stage {
            do { try T010IO.finishDescriptorStage(stage, detail: &detail, receipt: &receipt) }
            catch { if failure == nil { failure = error } }
        }
        if let failure { throw failure }
        guard detail.parentStageReadbackEmpty == true, detail.stageRemoved == true,
              receipt.checks["borrowedSourceClosedOnce"] == true else { throw OperationError(code: .verificationFailed) }
    }

    /// Only the existing real client touches XPC. No panel/UI or mocked transport.
    @MainActor private static func descriptorExchange(_ request: DescriptorQualificationRequest,
                                                      source: FileHandle, stage: FileHandle) async -> T010DescriptorExchange {
        let client = DocumentWorkerClient()
        var result = T010DescriptorExchange()
        do {
            let before = T010ClientReceipt(try client.qualificationSnapshot())
            result.idleBefore = before.drained
            guard before.drained else { throw OperationError(code: .resourceLimit) }
            result.reply = try await client.qualify(request, sources: [source], stages: [stage])
        } catch { result.error = T010IO.code(error) }
        client.close()
        // Normal replies already disposed all duplicates. On cancellation allow
        // a bounded invalidation drain; delay ignores caller cancellation, not cleanup.
        do {
            for attempt in 0...100 {
                let counters = T010ClientReceipt(try client.qualificationSnapshot())
                result.counters = counters
                if counters.drained || attempt == 100 { break }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { continuation.resume() }
                }
            }
        } catch { result.error = T010IO.code(error) }
        if result.counters?.drained != true { result.error = .verificationFailed }
        return result
    }

    private func persist(_ grant: FileGrant, fixture: T010Fixture, baselineDenied: Bool,
                         receipt: inout T010Receipt) throws {
        let stored = T010Retained(schemaVersion: 1, grant: grant, fixture: fixture,
            writerPID: getpid(), baselineDenied: baselineDenied)
        let directory = try T010IO.privateDirectory()
        let encoded = try JSONEncoder().encode(stored)
        try T010IO.writePrivate(encoded, name: "retained-authority.json", directory: directory)
        let decoded = try JSONDecoder().decode(T010Retained.self,
            from: T010IO.readPrivate("retained-authority.json", directory: directory))
        guard decoded.grant == grant, decoded.fixture.exactPath == fixture.exactPath,
              decoded.fixture.expectedSHA256 == fixture.expectedSHA256,
              decoded.writerPID == getpid(), decoded.baselineDenied == baselineDenied else {
            throw OperationError(code: .verificationFailed)
        }
        receipt.checks["privateRetainedGrantWriteReadback"] = true
    }

    private func loadRetained() throws -> T010Retained {
        let stored = try JSONDecoder().decode(T010Retained.self,
            from: T010IO.readPrivate("retained-authority.json", directory: T010IO.privateDirectory()))
        guard stored.schemaVersion == 1, stored.baselineDenied else { throw OperationError(code: .providerUnqualified) }
        try Self.requireRetained(stored.grant)
        _ = try T010IO.fixture(stored.fixture.exactPath, stored.fixture.expectedSHA256)
        return stored
    }
}

private nonisolated struct T010OpenObservation: Sendable {
    let openErrno: Int32?
    let closeErrno: Int32?
}
private nonisolated struct T010FDObservation: Sendable {
    let fingerprint: FileAccessFingerprint
    let identity: Data
    let offMain: Bool
    let readOnly: Bool
    let closeOnExec: Bool
}

/// Synchronous only; invoked on the serial harness/native lanes, never MainActor.
private nonisolated enum T010IO {
    static let maximumFixtureBytes: Int64 = 1_048_576
    private static let maximumPrivateBytes = 131_072
    static func requireBackground() throws {
        guard !Thread.isMainThread else { throw OperationError(code: .verificationFailed) }
    }
    static func posix() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    static func code(_ error: any Error) -> OperationErrorCode {
        if let operation = error as? OperationError { return operation.code }
        if error is CancellationError { return .cancelled }
        let ns = error as NSError
        // No free-form description, arbitrary domain, userInfo or underlying error export.
        if ns.domain == NSPOSIXErrorDomain {
            switch Int32(ns.code) {
            case EACCES, EPERM, EBADF, ENOENT, ESTALE: return .accessRevoked
            case ELOOP, ENOTDIR: return .permissionDenied
            case ENOMEM, EMFILE, ENFILE, EFBIG, EOVERFLOW: return .resourceLimit
            case ENOSPC: return .diskFull
            default: return .providerUnavailable
            }
        }
        if ns.domain == NSCocoaErrorDomain {
            if ns.code == NSUserCancelledError { return .cancelled }
            if ns.code == NSFileReadNoPermissionError || ns.code == NSFileReadNoSuchFileError { return .accessRevoked }
        }
        return .providerUnavailable
    }
    static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    static func fixture(_ path: String, _ hash: String) throws -> T010Fixture {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasPrefix("/"), path.utf8.count <= 4096, !path.contains("\u{0000}"),
              components.count > 1, !components.dropFirst().contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              path != NSHomeDirectory(), !path.hasPrefix(NSHomeDirectory() + "/"),
              hash.utf8.count == 64, hash.utf8.allSatisfy({
                  (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
              }) else { throw OperationError(code: .unsupportedContent) }
        return T010Fixture(exactPath: path, expectedSHA256: hash.lowercased())
    }
    static func requireExactSelection(_ url: URL, fixture: T010Fixture) throws {
        guard url.isFileURL, url.baseURL == nil, url.host == nil || url.host == "" || url.host == "localhost",
              url.query == nil, url.fragment == nil, url.path == fixture.exactPath else {
            throw OperationError(code: .permissionDenied)
        }
        // Preserve this very URL through the provider acquisition; do not rebuild it.
    }

    /// No content read, even if baseline or revocation open unexpectedly succeeds.
    static func openOnly(_ url: URL) throws -> T010OpenObservation {
        try localOnly(url) {
            let fd = url.withUnsafeFileSystemRepresentation { pointer in
                pointer.map { Darwin.open($0, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK) } ?? -1
            }
            guard fd >= 0 else { return T010OpenObservation(openErrno: errno, closeErrno: nil) }
            let closeError: Int32? = Darwin.close(fd) == 0 ? nil : errno
            return T010OpenObservation(openErrno: nil, closeErrno: closeError)
        }
    }

    static func inspectAndHash(_ fd: Int32) throws -> T010FDObservation {
        try requireBackground()
        let flags = fcntl(fd, F_GETFL), descriptorFlags = fcntl(fd, F_GETFD)
        guard flags >= 0, descriptorFlags >= 0, flags & O_ACCMODE == O_RDONLY,
              descriptorFlags & FD_CLOEXEC != 0 else { throw OperationError(code: .verificationFailed) }
        var before = stat()
        guard fstat(fd, &before) == 0 else { throw posix() }
        guard before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), before.st_size >= 0,
              before.st_size <= maximumFixtureBytes else { throw OperationError(code: .resourceLimit) }
        var digest = SHA256(), offset: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while offset < before.st_size {
            try Task.checkCancellation()
            let amount = min(buffer.count, Int(before.st_size - offset))
            let count = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, amount, off_t(offset)) }
            if count < 0 { if errno == EINTR { continue }; throw posix() }
            guard count > 0 else { throw OperationError(code: .sourceChanged) }
            digest.update(data: Data(buffer.prefix(count)))
            offset += Int64(count)
        }
        var after = stat()
        guard fstat(fd, &after) == 0 else { throw posix() }
        guard before.st_dev == after.st_dev, before.st_ino == after.st_ino, before.st_size == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw OperationError(code: .sourceChanged) }
        let resource = FileAccessResourceIdentity(volumeID: UInt64(UInt32(bitPattern: before.st_dev)),
                                                 fileID: UInt64(before.st_ino))
        let identity = Data([resource.volumeID, resource.fileID].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
        return T010FDObservation(fingerprint: FileAccessFingerprint(identity: resource,
            sha256: digest.finalize().map { String(format: "%02x", $0) }.joined(), byteCount: offset),
            identity: identity, offMain: !Thread.isMainThread, readOnly: flags & O_ACCMODE == O_RDONLY,
            closeOnExec: descriptorFlags & FD_CLOEXEC != 0)
    }

    /// Mirror the default provider's restrictive local-only posture for extra probes.
    /// Cached mount metadata first; never materialize dataless files or resolve automounts.
    private static func localOnly<Value>(_ url: URL, _ body: () throws -> Value) throws -> Value {
        try requireBackground()
        guard url.isFileURL, url.path.hasPrefix("/"), !url.path.contains("\u{0000}"),
              !url.pathComponents.contains(".."), !url.pathComponents.contains("."),
              getiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS) >= 0,
              setiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS, IOPOL_VFS_TRIGGER_RESOLVE_OFF) == 0,
              getiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS) == IOPOL_VFS_TRIGGER_RESOLVE_OFF else {
            throw OperationError(code: .providerUnavailable)
        }
        let required = getfsstat(nil, 0, MNT_NOWAIT)
        guard required > 0, required <= 1024 else { throw OperationError(code: .providerUnavailable) }
        var mounts = [Darwin.statfs](repeating: Darwin.statfs(), count: Int(required) + 16)
        let count = mounts.withUnsafeMutableBufferPointer {
            getfsstat($0.baseAddress, Int32($0.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        }
        guard count > 0, Int(count) < mounts.count else { throw OperationError(code: .providerUnavailable) }
        var longest = -1, local = false
        for mount in mounts.prefix(Int(count)) {
            let root = withUnsafeBytes(of: mount.f_mntonname) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            if !root.isEmpty, root == "/" || url.path == root || url.path.hasPrefix(root + "/"), root.utf8.count > longest {
                longest = root.utf8.count
                local = mount.f_flags & UInt32(MNT_LOCAL) != 0
            }
        }
        guard longest >= 0, local else { throw OperationError(code: .providerUnavailable) }
        let previous = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        guard previous >= 0, setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD,
            IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else { throw OperationError(code: .providerUnavailable) }
        defer { _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, previous) }
        return try body()
    }

    /// Approved fixture constants constrain this new diagnostic only. Stored
    /// authority/path remain private; these constants cannot supply read results.
    static func requireDescriptorFixture(_ retained: T010Retained) throws {
        let identity = descriptorIdentity(device: 16777248, inode: 168974873)
        guard retained.fixture.expectedSHA256 == "5b764d11544ab791ca8a18b96eb629ee7d3237ea2ce59e757b6c47f00e284784",
              retained.grant.selectedResourceIdentity == identity else { throw OperationError(code: .sourceChanged) }
    }
    private static func descriptorIdentity(device: UInt64, inode: UInt64) -> Data {
        Data([device, inode].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }
    private static func descriptorIdentity(_ info: stat) -> Data {
        descriptorIdentity(device: UInt64(UInt32(bitPattern: info.st_dev)), inode: UInt64(info.st_ino))
    }
    static func requireDescriptorSource(_ fd: Int32, actual: T010FDObservation, expected: FileAccessFingerprint) throws {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posix() }
        guard actual.fingerprint == expected, actual.identity == descriptorIdentity(device: 16777248, inode: 168974873),
              actual.fingerprint.byteCount == 2239, actual.offMain, actual.readOnly, actual.closeOnExec,
              info.st_mode & 0o7777 == 0o600, info.st_nlink == 1 else { throw OperationError(code: .sourceChanged) }
    }
    static func closeDescriptorHandle(_ handle: FileHandle, receipt: inout T010Receipt) -> Bool {
        do { try handle.close(); return true }
        catch {
            let value = error as NSError
            receipt.rawCloseFailureCount += 1
            if receipt.rawFirstCloseErrno == nil {
                receipt.rawFirstCloseErrno = value.domain == NSPOSIXErrorDomain ? Int32(value.code) : EIO
            }
            return false // closeOnDealloc is false: never retry a possibly reused FD number.
        }
    }
    private static func closeDescriptorRaw(_ fd: Int32, receipt: inout T010Receipt) -> Bool {
        guard Darwin.close(fd) == 0 else {
            let value = errno
            receipt.rawCloseFailureCount += 1
            if receipt.rawFirstCloseErrno == nil { receipt.rawFirstCloseErrno = value }
            return false
        }
        return true
    }
    /// Incremental ownership reaches the caller before any subsequent throw, so
    /// even partial creation has one terminal cleanup path on the harness executor.
    static func createDescriptorStage(_ owned: inout T010DescriptorStage?) throws {
        let directory = try privateDirectory()
        try localOnly(directory) {
            let dir = try openDirectory(directory)
            let name = ".descriptor-stage-" + UUID().uuidString
            owned = T010DescriptorStage(directoryFD: dir, name: name)
            let fd = openat(dir, name, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK, 0o600)
            guard fd >= 0 else { throw posix() }
            owned?.handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw posix() }
            owned?.identity = descriptorIdentity(info)
            guard try validatePrivate(fd) == 0 else { throw OperationError(code: .verificationFailed) }
            let flags = fcntl(fd, F_GETFL), descriptorFlags = fcntl(fd, F_GETFD)
            guard flags >= 0, flags & O_ACCMODE == O_RDWR, flags & O_APPEND == 0,
                  descriptorFlags >= 0, descriptorFlags & FD_CLOEXEC != 0 else { throw OperationError(code: .verificationFailed) }
        }
    }
    static func finishDescriptorStage(_ stage: T010DescriptorStage, detail: inout T010DescriptorReceipt,
                                      receipt: inout T010Receipt) throws {
        try requireBackground()
        var failure: (any Error)?
        if let handle = stage.handle {
            do {
                let fd = handle.fileDescriptor
                var before = stat(), after = stat(), byte: UInt8 = 0
                guard fstat(fd, &before) == 0 else { throw posix() }
                _ = try validatePrivate(fd)
                guard descriptorIdentity(before) == stage.identity else { throw OperationError(code: .sourceChanged) }
                var count: Int
                repeat { count = pread(fd, &byte, 1, 0) } while count < 0 && errno == EINTR
                guard count >= 0, fstat(fd, &after) == 0 else { throw posix() }
                detail.parentStageReadbackEmpty = before.st_size == 0 && after.st_size == 0 && count == 0
                    && descriptorIdentity(after) == stage.identity && after.st_nlink == 1
                guard detail.parentStageReadbackEmpty == true else { throw OperationError(code: .verificationFailed) }
            } catch { failure = error }
            do {
                var owner = stat(), named = stat()
                guard fstat(handle.fileDescriptor, &owner) == 0,
                      fstatat(stage.directoryFD, stage.name, &named, AT_SYMLINK_NOFOLLOW) == 0 else { throw posix() }
                guard let identity = stage.identity, descriptorIdentity(owner) == identity, descriptorIdentity(named) == identity,
                      owner.st_uid == geteuid(), named.st_uid == geteuid(), owner.st_nlink == 1, named.st_nlink == 1,
                      owner.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), named.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                      owner.st_mode & 0o7777 == 0o600, named.st_mode & 0o7777 == 0o600 else {
                    throw OperationError(code: .permissionDenied)
                }
                guard unlinkat(stage.directoryFD, stage.name, 0) == 0 else { throw posix() }
                let absent = fstatat(stage.directoryFD, stage.name, &named, AT_SYMLINK_NOFOLLOW)
                detail.stageRemoved = absent == -1 && errno == ENOENT
                guard detail.stageRemoved == true else { throw OperationError(code: .verificationFailed) }
            } catch { if failure == nil { failure = error } }
            _ = closeDescriptorHandle(handle, receipt: &receipt)
        }
        _ = closeDescriptorRaw(stage.directoryFD, receipt: &receipt)
        if let failure { throw failure }
    }

    static func privateDirectory() throws -> URL {
        try requireBackground()
        // Foundation supplies the app's private Application Support location.
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = support.appendingPathComponent("T010GrantQualification", isDirectory: true)
        try localOnly(directory) {
            if mkdir(directory.path, 0o700) != 0, errno != EEXIST { throw posix() }
            let fd = try openDirectory(directory)
            try checkedClose(fd)
        }
        return directory
    }
    private static func openDirectory(_ directory: URL) throws -> Int32 {
        let fd = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw posix() }
        do {
            var info = stat(), volume = statfs()
            guard fstat(fd, &info) == 0, fstatfs(fd, &volume) == 0 else { throw posix() }
            guard info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o700,
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                  volume.f_flags & UInt32(MNT_LOCAL) != 0 else { throw OperationError(code: .permissionDenied) }
            return fd
        } catch { try checkedClose(fd); throw error }
    }
    private static func checkedClose(_ fd: Int32) throws {
        guard Darwin.close(fd) == 0 else { throw posix() } // never retry close
    }
    private static func validatePrivate(_ fd: Int32) throws -> Int {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw posix() }
        guard info.st_uid == geteuid(), info.st_mode & 0o7777 == 0o600, info.st_nlink == 1,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_size >= 0,
              info.st_size <= maximumPrivateBytes else { throw OperationError(code: .permissionDenied) }
        return Int(info.st_size)
    }
    static func writePrivate(_ data: Data, name: String, directory: URL) throws {
        try requireBackground()
        guard data.count <= maximumPrivateBytes else { throw OperationError(code: .resourceLimit) }
        try localOnly(directory) {
            let dir = try openDirectory(directory)
            var fd: Int32 = -1
            let temporary = ".pending-" + UUID().uuidString
            do {
                fd = openat(dir, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw posix() }
                _ = try validatePrivate(fd)
                try data.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let written = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                        if written < 0 { if errno == EINTR { continue }; throw posix() }
                        guard written > 0 else { throw OperationError(code: .diskFull) }
                        offset += written
                    }
                }
                guard fsync(fd) == 0 else { throw posix() }
                let closing = fd; fd = -1; try checkedClose(closing)
                guard renameat(dir, temporary, dir, name) == 0 else { throw posix() }
                guard fsync(dir) == 0 else { throw posix() }
            } catch {
                let original = error
                var closeError: (any Error)?
                if fd >= 0 { do { try checkedClose(fd) } catch { closeError = error }; fd = -1 }
                _ = unlinkat(dir, temporary, 0)
                do { try checkedClose(dir) } catch { closeError = error }
                throw closeError ?? original
            }
            try checkedClose(dir)
        }
    }
    static func readPrivate(_ name: String, directory: URL) throws -> Data {
        try requireBackground()
        return try localOnly(directory) {
            let dir = try openDirectory(directory)
            let fd = openat(dir, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard fd >= 0 else { let error = posix(); try checkedClose(dir); throw error }
            var data = Data()
            var failure: (any Error)?
            do {
                let count = try validatePrivate(fd)
                data = Data(count: count)
                try data.withUnsafeMutableBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let got = pread(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset, off_t(offset))
                        if got < 0 { if errno == EINTR { continue }; throw posix() }
                        guard got > 0 else { throw OperationError(code: .sourceChanged) }
                        offset += got
                    }
                }
                guard try validatePrivate(fd) == count else { throw OperationError(code: .sourceChanged) }
            } catch { failure = error }
            do { try checkedClose(fd) } catch { failure = error }
            do { try checkedClose(dir) } catch { failure = error }
            if let failure { throw failure }
            return data
        }
    }
}
#endif
