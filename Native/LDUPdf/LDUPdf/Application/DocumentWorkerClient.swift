import Darwin
import Foundation

/// One operation-owned connection app-wide. Borrowed inputs are duplicated;
/// stage validation/publication and workflow retirement remain T013/T014.
@MainActor final class DocumentWorkerClient {
    struct UnconfirmedProtectionApplyDrain: Error {}
    typealias ProtectionApplyCleanup = @MainActor () async -> Bool

    private enum Lifecycle { case idle, running, recovering, recoveryRequired }
    private static var lifecycle = Lifecycle.idle
    private static var currentOwner: DocumentWorkerClient?
    private static var currentToken: UUID?
    private static var failedOperationID: UUID?
    private let timeout: Duration
    private var stopped = false, preparing = false, recoverySafe = false
    private var recoveryBlocked = false
    private var retainedProtectionApplyCleanup: ProtectionApplyCleanup?
    private var active: ClientTransfer?
    private var submitted = 0, resumptions = 0, lateReplies = 0
    private var duplicated = 0, closedHandles = 0, closeFailures = 0
    // Never retry a failed close or allow its possibly reused FD to be released.
    private var quarantine: [FileHandle] = []

    init(timeout: Duration = .seconds(20)) { self.timeout = timeout }

    /// Explicit user action only. Query the signed sole service once if cleanup
    /// left native state unknown; never replay the failed operation.
    func recover() async throws {
        guard !stopped else { throw OperationError(code: .workerCrashed) }
        if Self.lifecycle == .idle { return }
        guard Self.lifecycle == .recoveryRequired else { throw OperationError(code: .resourceLimit) }
        guard let owner = Self.currentOwner, let token = Self.currentToken, !owner.preparing,
              owner.active == nil, owner.quarantine.isEmpty, !owner.recoveryBlocked else { throw OperationError(code: .recoveryRequired) }
        Self.lifecycle = .recovering
        defer {
            if Self.currentOwner === owner, Self.currentToken == token, Self.lifecycle == .recovering {
                Self.lifecycle = .recoveryRequired
            }
        }
        var idle = owner.recoverySafe && owner.retainedProtectionApplyCleanup == nil
        if !idle { idle = await owner.serviceIsIdle() }
        guard !stopped else { throw OperationError(code: .workerCrashed) }
        guard idle, !Task.isCancelled, Self.currentOwner === owner, Self.currentToken == token,
              Self.lifecycle == .recovering, !owner.preparing, owner.active == nil,
              owner.quarantine.isEmpty, !owner.recoveryBlocked else { throw OperationError(code: .recoveryRequired) }
        if let cleanup = owner.retainedProtectionApplyCleanup {
            // Hold the app-wide latch through local retirement. Once started,
            // finish cleanup even if the explicit recovery action is cancelled.
            let cleaned = await cleanup()
            owner.retainedProtectionApplyCleanup = nil
            owner.recoveryBlocked = !cleaned
            guard cleaned, !Task.isCancelled, !stopped else { throw OperationError(code: .recoveryRequired) }
        }
        Self.currentOwner = nil; Self.currentToken = nil; Self.lifecycle = .idle
    }

    /// One capability-free control RPC, bounded at 3s independently of operation
    /// budgets. Errors/malformed/busy all retain the latch.
    private func serviceIsIdle() async -> Bool {
        let connection = NSXPCConnection(serviceName: "com.lad75020.LDUPdfDocumentWorker")
        connection.remoteObjectInterface = DocumentWorkerXPCInterfaces.make()
        connection.setCodeSigningRequirement("anchor apple generic and certificate leaf[subject.OU] = \"RJYVGK9S3F\" and identifier \"com.lad75020.LDUPdfDocumentWorker\"")
        defer { connection.invalidate() }
        let data: Data? = try? await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
            let gate = ClientControlGate(continuation)
            let deadline = Task { @MainActor in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                gate.finish(.failure(OperationError(code: .recoveryRequired)))
            }
            let failure: @Sendable () -> Void = {
                Task { @MainActor in deadline.cancel(); gate.finish(.failure(OperationError(code: .recoveryRequired))) }
            }
            connection.invalidationHandler = failure; connection.interruptionHandler = failure
            connection.activate()
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ @Sendable _ in failure() }) as? any DocumentWorkerXPC else {
                failure(); return
            }
            #if DEBUG
            recoveryQueries += 1
            #endif
            proxy.recoveryStatus { data in
                Task { @MainActor in deadline.cancel(); gate.finish(.success(data)) }
            }
        }
        guard let data, let status = try? WorkerTransportCodec.decode(WorkerRecoveryStatus.self, data) else { return false }
        return status.idle
    }

    func execute(_ request: WorkerTransportRequest, sources: [FileHandle], stages: [FileHandle])
        async throws -> WorkerTransportReply {
        try WorkerTransportCodec.validate(request)
        let bytes = try JSONEncoder().encode(request)
        let response = try await transfer(request, bytes: bytes, sources: sources, stages: stages, qualification: false)
        return try WorkerTransportCodec.decodeReply(response, for: request)
    }

    func execute(_ request: FoundationStageRequest, credential: EphemeralPDFCredential?,
                 sources: [FileHandle], stages: [FileHandle], compressionCleanup: ProtectionApplyCleanup? = nil,
                 ocrProgress: OCRCoordinator.Report? = nil) async throws -> FoundationStageReply {
        try request.validateForWorkerExecution(hasCredential: credential != nil)
        guard compressionCleanup == nil || request.phase == .compression else { throw OperationError(code: .unsupportedContent) }
        let response = try await transfer(request.transport, bytes: foundationBytes(request), sources: sources,
            stages: stages, qualification: false, foundation: request, credentialBytes: credential?.withBytes { $0 },
            ocrProgress: ocrProgress, protectionApplyCleanup: compressionCleanup)
        let reply = try FoundationStageReply.decode(response, for: request)
        // Transfer has drained. Check the caller's cancellation here rather than
        // relying on the asynchronous cancellation notification during cleanup.
        if request.phase == .compression {
            guard foundationDrained else { throw OperationError(code: .recoveryRequired) }
            try Task.checkCancellation()
        } else if request.phase == .formSigningPreparation, reply.error == nil, Task.isCancelled {
            throw OperationError(code: .cancelled)
        }
        return reply
    }

    func executeProtectionApply(_ request: FoundationStageRequest, user: EphemeralPDFCredential,
                                owner: EphemeralPDFCredential, source: FileHandle, stage: FileHandle,
                                retireAfterRecovery: @escaping ProtectionApplyCleanup) async throws -> FoundationStageReply {
        let restrictions = try request.protectionApplyRestrictions()
        try restrictions.requireRepresentableApplyRights()
        let credentialBytes = try user.withBytes { userBytes in
            try owner.withBytes { ownerBytes in
                guard (1...32).contains(userBytes.count), (1...32).contains(ownerBytes.count),
                      userBytes != ownerBytes else { throw OperationError(code: .unsupportedContent) }
                // The single-password credential type already checks UTF-8 and NUL.
                var frame = Data([0x00, 0x41, 0x01, UInt8(userBytes.count), UInt8(ownerBytes.count)])
                frame.append(userBytes)
                frame.append(ownerBytes)
                return frame
            }
        }
        let response = try await transfer(request.transport, bytes: foundationBytes(request), sources: [source],
            stages: [stage], qualification: false, foundation: request, credentialBytes: credentialBytes,
            protectionApplyCleanup: retireAfterRecovery)
        let reply = try FoundationStageReply.decode(response, for: request)
        guard foundationDrained else { throw OperationError(code: .recoveryRequired) }
        return reply
    }

    func executeRasterRedaction(_ request: FoundationStageRequest, source: FileHandle, stage: FileHandle?,
                                retireAfterRecovery: @escaping ProtectionApplyCleanup) async throws -> FoundationStageReply {
        try request.validateRasterRedaction()
        let response = try await transfer(request.transport, bytes: foundationBytes(request), sources: [source],
            stages: stage.map { [$0] } ?? [], qualification: false, foundation: request,
            protectionApplyCleanup: retireAfterRecovery)
        let reply = try FoundationStageReply.decode(response, for: request)
        guard foundationDrained else { throw OperationError(code: .recoveryRequired) }
        return reply
    }

    func executeMetadataSanitization(_ request: FoundationStageRequest, source: FileHandle, stage: FileHandle,
                                     retireAfterRecovery: @escaping ProtectionApplyCleanup) async throws -> FoundationStageReply {
        try request.validateMetadataSanitization()
        let response = try await transfer(request.transport, bytes: foundationBytes(request), sources: [source],
            stages: [stage], qualification: false, foundation: request, protectionApplyCleanup: retireAfterRecovery)
        let reply = try FoundationStageReply.decode(response, for: request)
        guard foundationDrained else { throw OperationError(code: .recoveryRequired) }
        try Task.checkCancellation()
        return reply
    }

    private func foundationBytes(_ request: FoundationStageRequest) throws -> Data {
        #if DEBUG
        if request.redaction != nil { return try FoundationRedactionWire.bounded(request) }
        #endif
        return try JSONEncoder().encode(request)
    }

    /// Whole client ownership, including recovery latch, must be clear before scheduler drain.
    var foundationDrained: Bool { active == nil && !preparing && quarantine.isEmpty && Self.lifecycle == .idle }

    func close() {
        guard !stopped else { return }
        stopped = true
        if let job = active { invalidate(job.request.operation.operationID, token: job.token) }
        releaseClosedOwner()
    }
    private func releaseClosedOwner() {
        // Explicit close ends this facade permanently. A new facade may own a
        // new session only when this closed owner's resources are known clean.
        // Unknown native execution keeps app-wide dispatch blocked.
        if stopped, !preparing, active == nil, quarantine.isEmpty, recoverySafe,
           Self.currentOwner === self {
            Self.currentOwner = nil; Self.currentToken = nil; Self.lifecycle = .idle
        }
    }

    #if DEBUG
    private var nextFoundationMode: FoundationQualificationMode?
    private var nextFoundationArmCheckpoint: (@MainActor () async -> Void)?
    private var nextSigningPreparationCleanupCheckpoint: (@MainActor () async -> Void)?

    func pauseNextSigningPreparationCleanupForQualification(_ checkpoint: @escaping @MainActor () async -> Void) {
        nextSigningPreparationCleanupCheckpoint = checkpoint
    }

    /// Test scheduling witness only; no authority or timing-policy change.
    func pauseNextFoundationArmForQualification(_ checkpoint: @escaping @MainActor () async -> Void) {
        nextFoundationArmCheckpoint = checkpoint
    }
    private(set) var lastFoundationObservationForQualification: FoundationQualificationObservation?
    func armFoundationForQualification(_ mode: FoundationQualificationMode) { nextFoundationMode = mode }
    var activeT101OperationForQualification: UUID? {
        guard let active, active.foundation?.usesT101Cancellation == true else { return nil }
        return active.request.operation.operationID
    }

    /// Bounded sideband on the same signed, operation-owned DEBUG control
    /// selector. Observations never certify production drain/admission.
    func controlFoundationForQualification(_ id: UUID, action: String) async throws -> FoundationQualificationObservation? {
        guard ["observe", "cancel", "release", "expire-watchdog", "expire-stale-watchdog"].contains(action) else {
            throw OperationError(code: .unsupportedContent)
        }
        guard let job = active, job.request.operation.operationID == id else { return nil }
        // Arm owns the DEBUG control slot until acknowledged. Polling must not
        // turn local contention into a healthy transfer's invalidation.
        guard !job.foundationArmPending else { throw OperationError(code: .resourceLimit) }
        let data = try await foundationControlBytes(job, action: "foundation-" + action)
        guard data.count <= 65_536 else { throw OperationError(code: .resourceLimit) }
        let observation = try JSONDecoder().decode(FoundationQualificationObservation?.self, from: data)
        try observation?.validate(operationID: id, processID: job.controlReplyProcessID ?? 0)
        return observation
    }
    private func foundationControlBytes(_ job: ClientTransfer, action: String) async throws -> Data {
        guard !job.controlInFlight else { throw OperationError(code: .resourceLimit) }
        job.controlInFlight = true
        defer { job.controlInFlight = false; releaseIfDrained(job) }
        let id = job.request.operation.operationID
        return try await withCheckedThrowingContinuation { continuation in
            let gate = ClientControlGate(continuation)
            let deadline = Task { @MainActor [self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                invalidate(id, token: job.token); gate.finish(.failure(OperationError(code: .workerCrashed)))
            }
            let failed: @Sendable (any Error) -> Void = { [self] _ in
                Task { @MainActor in
                    deadline.cancel(); invalidate(id, token: job.token)
                    gate.finish(.failure(OperationError(code: .workerCrashed)))
                }
            }
            guard let proxy = job.connection.remoteObjectProxyWithErrorHandler(failed) as? any DocumentWorkerXPC else {
                deadline.cancel(); gate.finish(.failure(OperationError(code: .workerCrashed))); return
            }
            proxy.controlDescriptorQualification(id.uuidString, action: action) { [self] data in
                Task { @MainActor [self] in
                    deadline.cancel(); job.controlReplyProcessID = job.connection.processIdentifier
                    if nextControlHoldToken == job.token {
                        nextControlHoldToken = nil; heldControlReply = (job.token, data, gate)
                    } else { gate.finish(.success(data)) }
                }
            }
        }
    }
    private func captureFoundationReplyForQualification(_ data: Data, id: UUID, token: UUID) async {
        // Polling tests can have a control in flight when the real reply arrives.
        // Wait boundedly for that control before obtaining the terminal snapshot.
        for _ in 0..<300 {
            guard let job = current(id, token) else { return }
            if !job.controlInFlight { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        if let observation = try? await controlFoundationForQualification(id, action: "observe") {
            lastFoundationObservationForQualification = observation
        }
        await received(data, id: id, token: token) // Only the unchanged v2 receipt governs drain.
    }
    private var nextControlHoldToken: UUID?
    func deadlineTokenForQualification(_ id: UUID) -> UUID? {
        guard let job = active, job.request.operation.operationID == id else { return nil }
        return job.token
    }
    @discardableResult
    func expireHostDeadlineForQualification(_ id: UUID, token: UUID) -> Bool {
        hostDeadlineReached(id, token: token)
    }
    private var heldControlReply: (token: UUID, data: Data, gate: ClientControlGate)?
    private var nextFoundationReplyTransform: (@MainActor (Data) throws -> Data)?
    func alterNextFoundationReplyForQualification(_ transform: @escaping @MainActor (Data) throws -> Data) {
        nextFoundationReplyTransform = transform
    }
    private var recoveryQueries = 0
    func recoveryQueryCountForQualification() -> Int { recoveryQueries }
    func holdNextControlReplyForQualification(_ id: UUID) throws {
        guard let job = active, job.request.operation.operationID == id, !job.controlInFlight,
              nextControlHoldToken == nil, heldControlReply == nil else { throw OperationError(code: .resourceLimit) }
        nextControlHoldToken = job.token
    }
    func heldControlReplyForQualification(_ id: UUID) -> Data? {
        guard let job = active, job.request.operation.operationID == id,
              let held = heldControlReply, held.token == job.token else { return nil }
        return held.data
    }
    func releaseControlReplyForQualification(_ id: UUID) {
        guard let job = active, job.request.operation.operationID == id else { return }
        if nextControlHoldToken == job.token { nextControlHoldToken = nil }
        guard let held = heldControlReply, held.token == job.token else { return }
        heldControlReply = nil; held.gate.finish(.success(held.data))
    }
    func qualify(_ request: DescriptorQualificationRequest, sources: [FileHandle], stages: [FileHandle])
        async throws -> DescriptorQualificationReply {
        try WorkerTransportCodec.validate(request.transport)
        let bytes = try JSONEncoder().encode(request)
        let id = request.transport.operation.operationID
        let response = try await transfer(request.transport, bytes: bytes, sources: sources, stages: stages, qualification: true)
        let value = try WorkerTransportCodec.decode(DescriptorQualificationReply.self, response)
        guard value.operationID == id, value.error != nil || value.observation != nil else { throw OperationError(code: .verificationFailed) }
        return value
    }

    func control(_ operationID: UUID, action: DescriptorQualificationAction)
        async throws -> DescriptorQualificationReply {
        guard let job = active, job.request.operation.operationID == operationID else {
            return DescriptorQualificationReply(schemaVersion: 1, operationID: operationID, error: nil, observation: nil)
        }
        guard !job.controlInFlight else { throw OperationError(code: .resourceLimit) }
        job.controlInFlight = true
        defer { job.controlInFlight = false; releaseIfDrained(job) }
        let response: Data = try await withCheckedThrowingContinuation { continuation in
            let gate = ClientControlGate(continuation)
            let deadline = Task { @MainActor [self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                invalidate(operationID, token: job.token)
                gate.finish(.failure(OperationError(code: .workerCrashed)))
            }
            let failure: @Sendable (any Error) -> Void = { [self] _ in
                Task { @MainActor in
                    deadline.cancel(); invalidate(operationID, token: job.token)
                    gate.finish(.failure(OperationError(code: .workerCrashed)))
                }
            }
            guard let proxy = job.connection.remoteObjectProxyWithErrorHandler(failure) as? any DocumentWorkerXPC else {
                deadline.cancel(); invalidate(operationID, token: job.token)
                gate.finish(.failure(OperationError(code: .workerCrashed))); return
            }
            proxy.controlDescriptorQualification(operationID.uuidString, action: action.rawValue) { [self] data in
                Task { @MainActor [self] in
                    // Capture the actual signed channel PID before a later local invalidation.
                    deadline.cancel(); job.controlReplyProcessID = job.connection.processIdentifier
                    if nextControlHoldToken == job.token {
                        nextControlHoldToken = nil; heldControlReply = (job.token, data, gate)
                    } else { gate.finish(.success(data)) }
                }
            }
        }
        do {
            let result = try WorkerTransportCodec.decode(DescriptorQualificationReply.self, response)
            guard result.operationID == operationID else { throw OperationError(code: .verificationFailed) }
            if let observation = result.observation {
                try verifyPeer(observation, job, peerID: job.controlReplyProcessID)
                if receiverClean(observation), result.error?.code != .verificationFailed { job.receiverClean = true }
            }
            return result
        } catch { invalidate(operationID, token: job.token); throw error }
    }

    func qualificationSnapshot() throws -> DocumentWorkerClientObservation {
        let owner = Self.currentOwner
        let job = owner?.active
        let pid = job?.connection.processIdentifier ?? 0
        return DocumentWorkerClientObservation(submittedJobs: submitted, terminalResumptions: resumptions,
            ignoredLateReplies: lateReplies, ownedHandleCount: (active?.handles.count ?? 0) + quarantine.count,
            duplicatedHandleCount: duplicated, closedHandleCount: closedHandles, closeFailureCount: closeFailures,
            activeConnectionCount: job == nil ? 0 : 1, activeWorkerProcessIDs: pid > 0 ? [pid] : [],
            pendingJobCount: Self.lifecycle == .running ? 1 : 0)
    }
    private func verifyPeer(_ observation: DescriptorQualificationObservation, _ job: ClientTransfer, peerID: Int32? = nil) throws {
        guard observation.processID == (peerID ?? job.connection.processIdentifier),
              observation.processID != getpid() else { throw OperationError(code: .verificationFailed) }
    }
    private func receiverClean(_ observation: DescriptorQualificationObservation) -> Bool {
        (observation.phase == .replyHeld || observation.phase == .finished) && observation.terminalOutcomeClaimed
            && observation.activeNativeJobs == 0 && observation.closePassCount == 1
            && observation.receivedHandleCount > 0 && observation.receivedHandleCount == observation.closedHandleCount
            && (observation.nativeEntryCount == 0 || observation.nativeLifecycleBalanced == true)
    }
    #endif

    private func transfer(_ request: WorkerTransportRequest, bytes: Data, sources: [FileHandle], stages: [FileHandle], qualification: Bool,
                          foundation: FoundationStageRequest? = nil, credentialBytes: Data? = nil,
                          ocrProgress: OCRCoordinator.Report? = nil, protectionApplyCleanup: ProtectionApplyCleanup? = nil)
        async throws -> Data {
        let id = request.operation.operationID
        guard !stopped else { throw OperationError(code: .workerCrashed) }
        guard Self.lifecycle != .recoveryRequired, id != Self.failedOperationID else { throw OperationError(code: .recoveryRequired) }
        guard Self.lifecycle == .idle else { throw OperationError(code: .resourceLimit) }
        guard bytes.count <= WorkerTransportCodec.maximumWireBytes,
              sources.count <= WorkerTransportCodec.maximumSources, stages.count <= 1 else { throw OperationError(code: .resourceLimit) }
        guard sources.count == request.sources.count, stages.count == (foundation.map { $0.requiresStage } == false ? 0 : 1) else { throw OperationError(code: .verificationFailed) }
        if Task.isCancelled { throw OperationError(code: .cancelled) }
        let token = UUID()
        Self.currentOwner = self; Self.currentToken = token; Self.lifecycle = .running
        preparing = true; recoverySafe = false
        // Duplicating/closing capabilities performs no file-content I/O on MainActor.
        let borrowed = sources + stages
        let copied = await Task.detached { () -> (handles: [FileHandle], error: OperationError?) in
            var handles: [FileHandle] = []
            for handle in borrowed {
                let fd = fcntl(handle.fileDescriptor, F_DUPFD_CLOEXEC, 0)
                guard fd >= 0 else { return (handles, OperationError(code: .accessRevoked)) }
                handles.append(FileHandle(fileDescriptor: fd, closeOnDealloc: false))
            }
            return (handles, nil)
        }.value
        duplicated += copied.handles.count
        let preparationError = copied.error ?? (stopped ? OperationError(code: .workerCrashed) :
            (Task.isCancelled ? OperationError(code: .cancelled) : nil))
        if let error = preparationError {
            let failed = await dispose(copied.handles)
            preparing = false
            if failed { Self.lifecycle = .recoveryRequired; Self.failedOperationID = id }
            else { Self.currentOwner = nil; Self.currentToken = nil; Self.lifecycle = .idle }
            throw error
        }
        let connection = NSXPCConnection(serviceName: "com.lad75020.LDUPdfDocumentWorker")
        connection.remoteObjectInterface = DocumentWorkerXPCInterfaces.make()
        connection.setCodeSigningRequirement("anchor apple generic and certificate leaf[subject.OU] = \"RJYVGK9S3F\" and identifier \"com.lad75020.LDUPdfDocumentWorker\"")
        let productionKind = foundation?.productionOperationKind ?? .standard
        #if DEBUG
        let foundationMode = foundation == nil ? nil : nextFoundationMode
        let kind = foundationMode?.operationKind(phase: foundation?.phase ?? .inspect) ?? productionKind
        if foundation != nil {
            nextFoundationMode = nil
        }
        #else
        let kind = productionKind
        #endif
        let job = ClientTransfer(token: token, connection: connection, handles: copied.handles, request: request,
            qualification: qualification, foundation: foundation)
        job.protectionApplyCleanup = protectionApplyCleanup
        #if DEBUG
        job.foundationArmPending = foundationMode != nil
        #endif
        let wait = kind.hostWait(standard: timeout)
        #if DEBUG
        if qualification {
            let probe = try? WorkerTransportCodec.decode(DescriptorQualificationRequest.self, bytes)
            job.isOOXMLQualification = probe?.checkpoint.rawValue.hasPrefix("ooxml") == true
        }
        #endif
        active = job; preparing = false
        connection.invalidationHandler = { [self] in Task { @MainActor in await invalidated(id, token: token) } }
        connection.interruptionHandler = { [self] in Task { @MainActor in invalidate(id, token: token) } }
        connection.activate()
        submitted += 1
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                job.continuation = continuation
                job.deadline = Task { @MainActor [self] in
                    do { try await Task.sleep(for: wait) } catch { return }
                    hostDeadlineReached(id, token: token)
                }
                let failed: @Sendable (any Error) -> Void = { [self] _ in
                    Task { @MainActor in invalidate(id, token: token) }
                }
                guard let proxy = connection.remoteObjectProxyWithErrorHandler(failed) as? any DocumentWorkerXPC else {
                    invalidate(id, token: token); return
                }
                let reply: @Sendable (Data) -> Void = { [self] data in
                    Task { @MainActor in
                        #if DEBUG
                        if foundation != nil { await captureFoundationReplyForQualification(data, id: id, token: token); return }
                        #endif
                        await received(data, id: id, token: token)
                    }
                }
                if foundation != nil {
                    #if DEBUG
                    lastFoundationObservationForQualification = nil
                    if let mode = foundationMode {
                        let armCheckpoint = nextFoundationArmCheckpoint
                        nextFoundationArmCheckpoint = nil
                        Task { @MainActor [self] in
                            do {
                                await armCheckpoint?()
                                let armed = try await foundationControlBytes(job, action: "foundation-arm-" + mode.rawValue)
                                guard armed == Data("true".utf8), current(id, token) === job, job.failureRequested == nil else {
                                    invalidate(id, token: token); return
                                }
                                job.foundationArmPending = false
                                proxy.executeFoundationStage(bytes, credential: credentialBytes,
                                    sourceHandles: Array(job.handles.prefix(sources.count)),
                                    stageHandles: Array(job.handles.dropFirst(sources.count)), withReply: reply)
                                if job.t101CancellationRequested { sendT101Cancellation(job, id: id) }
                            } catch { invalidate(id, token: token) }
                        }
                    } else {
                        proxy.executeFoundationStage(bytes, credential: credentialBytes,
                            sourceHandles: Array(job.handles.prefix(sources.count)),
                            stageHandles: Array(job.handles.dropFirst(sources.count)), withReply: reply)
                    }
                    #else
                    proxy.executeFoundationStage(bytes, credential: credentialBytes,
                        sourceHandles: Array(job.handles.prefix(sources.count)),
                        stageHandles: Array(job.handles.dropFirst(sources.count)), withReply: reply)
                    #endif
                } else if qualification {
                    #if DEBUG
                    proxy.qualifyDescriptors(bytes, sourceHandles: Array(job.handles.prefix(sources.count)),
                        stageHandles: Array(job.handles.dropFirst(sources.count)), withReply: reply)
                    #else
                    invalidate(id, token: token)
                    #endif
                } else {
                    proxy.executeDocument(bytes, sourceHandles: Array(job.handles.prefix(sources.count)),
                        stageHandles: Array(job.handles.dropFirst(sources.count)), withReply: reply)
                }
                if foundation?.phase == .ocrApply, let ocrProgress {
                    job.progressPoll = Task { @MainActor [weak self] in
                        while !Task.isCancelled {
                            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                            guard let self, let job = self.current(id, token), !job.cleanupStarted,
                                  !job.t101CancellationRequested else { return }
                            self.pollT101OCRProgress(job, id: id, report: ocrProgress)
                        }
                    }
                }
                if Task.isCancelled { cancelled(id, token: token) }
            }
        } onCancel: { [self] in Task { @MainActor in cancelled(id, token: token) } }
    }

    private func current(_ id: UUID, _ token: UUID) -> ClientTransfer? {
        guard Self.currentOwner === self, Self.currentToken == token, let job = active,
              job.token == token, job.request.operation.operationID == id else { return nil }
        return job
    }
    @discardableResult
    private func hostDeadlineReached(_ id: UUID, token: UUID) -> Bool {
        guard let job = current(id, token), !job.cleanupStarted, !job.transferCompleted,
              job.continuation != nil, job.failureRequested == nil else { return false }
        invalidate(id, token: token)
        return true
    }
    private func cancelled(_ id: UUID, token: UUID) {
        guard let job = current(id, token), job.continuation != nil,
              !job.cleanupStarted, job.failureRequested == nil else { return }
        if job.foundation?.usesT101Cancellation == true {
            guard !job.t101CancellationRequested else { return }
            job.t101CancellationRequested = true
            job.cancellationDeadline = Task { @MainActor [self] in
                do { try await Task.sleep(for: FoundationOperationKind.cancellationHostWait) } catch { return }
                hostDeadlineReached(id, token: token)
            }
            #if DEBUG
            if job.foundationArmPending { return }
            #endif
            sendT101Cancellation(job, id: id)
            return
        }
        // Creation owns a writable workspace slot until the worker's verified
        // drain. Its coordinator observes cancellation before review/publication.
        if job.foundation?.phase == .pdfCreation { return }
        resume(job, .failure(OperationError(code: .cancelled)))
        #if DEBUG
        if job.qualification {
            let failure: @Sendable (any Error) -> Void = { [self] _ in Task { @MainActor in invalidate(id, token: token) } }
            let proxy = job.connection.remoteObjectProxyWithErrorHandler(failure) as? any DocumentWorkerXPC
            guard let proxy else { invalidate(id, token: token); return }
            proxy.controlDescriptorQualification(id.uuidString, action: DescriptorQualificationAction.cancel.rawValue) { _ in }
            return // Real reply still owns the connection and duplicates.
        }
        #endif
        invalidate(id, token: token)
    }
    private func sendT101Cancellation(_ job: ClientTransfer, id: UUID) {
        let proxy = job.connection.remoteObjectProxyWithErrorHandler({ @Sendable _ in }) as? any DocumentWorkerXPC
        proxy?.cancelT101Stage(id.uuidString) { _ in }
    }
    private func invalidate(_ id: UUID, token: UUID) {
        guard let job = current(id, token), !job.transferCompleted else { return }
        Self.lifecycle = .recoveryRequired; Self.failedOperationID = id
        job.failureRequested = OperationError(code: .workerCrashed)
        job.connection.invalidate()
    }
    private func invalidated(_ id: UUID, token: UUID) async {
        guard let job = current(id, token), !job.cleanupStarted else { return }
        Self.lifecycle = .recoveryRequired; Self.failedOperationID = id
        job.failureRequested = OperationError(code: .workerCrashed)
        await cleanup(job)
        resume(job, .failure(OperationError(code: job.t101CancellationRequested ? .recoveryRequired : .workerCrashed)))
    }
    private func received(_ data: Data, id: UUID, token: UUID) async {
        guard let job = current(id, token), !job.cleanupStarted else { return }
        let alreadyTerminal = job.continuation == nil
        let result: Result<Data, any Error>
        var admittedBytes = data
        do {
            if let foundation = job.foundation {
                #if DEBUG
                if let transform = nextFoundationReplyTransform {
                    nextFoundationReplyTransform = nil
                    admittedBytes = try transform(data)
                }
                #endif
                let reply = try FoundationStageReply.decode(admittedBytes, for: foundation)
                job.receiverClean = reply.cleanup != nil
                job.remoteCloseFailed = false
            } else if job.qualification {
                #if DEBUG
                let reply = try WorkerTransportCodec.decode(DescriptorQualificationReply.self, data)
                guard reply.operationID == id, let observation = reply.observation else { throw OperationError(code: .verificationFailed) }
                try verifyPeer(observation, job)
                job.remoteCloseFailed = observation.closedHandleCount != observation.receivedHandleCount
                job.receiverClean = receiverClean(observation) && reply.error?.code != .verificationFailed
                if reply.error == nil {
                    guard observation.phase == .finished, observation.sources.count == job.request.sources.count,
                          observation.receivedHandleCount == job.handles.count, job.receiverClean,
                          observation.nativeEntryCount == (job.isOOXMLQualification ? 0 : 1),
                          (job.isOOXMLQualification ? observation.nativeLifecycleBalanced == nil : observation.nativeLifecycleBalanced == true),
                          !observation.isMainThread, observation.stage != nil else { throw OperationError(code: .verificationFailed) }
                    for (observed, expected) in zip(observation.sources, job.request.sources) {
                        guard observed.before == expected.identity, observed.after == expected.identity,
                              observed.byteCount == expected.byteCount else { throw OperationError(code: .verificationFailed) }
                    }
                    guard observation.stage!.byteCount <= job.request.stage.byteLimit else { throw OperationError(code: .resourceLimit) }
                } else if observation.stage != nil { throw OperationError(code: .unsupportedContent) }
                if reply.error?.code == .verificationFailed {
                    Self.lifecycle = .recoveryRequired; Self.failedOperationID = id
                }
                #endif
            } else {
                let reply = try WorkerTransportCodec.decodeReply(data, for: job.request)
                job.remoteCloseFailed = reply.error?.code == .verificationFailed
                // Legacy v1 remains a refusal-only path. Production foundation
                // stages use v2 and require the explicit cleanup acknowledgement.
                job.receiverClean = reply.error?.code == .providerUnavailable
            }
            result = .success(admittedBytes)
        } catch {
            Self.lifecycle = .recoveryRequired; Self.failedOperationID = id
            job.receiverClean = false; result = .failure(error)
        }
        await cleanup(job)
        if alreadyTerminal { lateReplies += 1 }
        else if job.t101CancellationRequested {
            let drained = job.receiverClean && !job.closeFailed && job.failureRequested == nil
            resume(job, .failure(OperationError(code: drained ? .cancelled : .recoveryRequired)))
        }
        else if let requested = job.failureRequested { lateReplies += 1; resume(job, .failure(requested)) }
        else { resume(job, job.closeFailed ? .failure(OperationError(code: .verificationFailed)) : result) }
    }
    private func resume(_ job: ClientTransfer, _ result: Result<Data, any Error>) {
        guard let continuation = job.continuation else { return }
        job.continuation = nil; resumptions += 1
        if job.protectionApplyCleanup != nil, !job.receiverClean {
            continuation.resume(throwing: UnconfirmedProtectionApplyDrain())
        } else {
            continuation.resume(with: result)
        }
    }
    private func pollT101OCRProgress(_ job: ClientTransfer, id: UUID, report: @escaping OCRCoordinator.Report) {
        guard !job.progressPending,
              let proxy = job.connection.remoteObjectProxyWithErrorHandler({ _ in }) as? any DocumentWorkerXPC else { return }
        job.progressPending = true
        let token = job.token
        proxy.readT101OCRProgress(id.uuidString) { [weak self] data in
            Task { @MainActor in
                guard let job = self?.current(id, token), !job.cleanupStarted else { return }
                job.progressPending = false
                guard !job.t101CancellationRequested, data.count <= 512, data != job.lastProgress,
                      let progress = try? JSONDecoder().decode(T101OCRProgress.self, from: data) else { return }
                job.lastProgress = data
                report(progress)
            }
        }
    }

    private func cleanup(_ job: ClientTransfer) async {
        job.cleanupStarted = true
        job.progressPoll?.cancel(); job.progressPoll = nil
        job.deadline?.cancel(); job.deadline = nil
        job.cancellationDeadline?.cancel(); job.cancellationDeadline = nil
        #if DEBUG
        if job.foundation?.phase == .formSigningPreparation, job.receiverClean,
           let checkpoint = nextSigningPreparationCleanupCheckpoint {
            nextSigningPreparationCleanupCheckpoint = nil
            await checkpoint()
        }
        #endif
        job.closeFailed = await dispose(job.handles)
        job.handles.removeAll(); job.transferCompleted = true
        if !job.receiverClean, let cleanup = job.protectionApplyCleanup {
            retainedProtectionApplyCleanup = cleanup
        }
        if job.closeFailed || job.remoteCloseFailed || (job.foundation != nil && !job.receiverClean) {
            Self.lifecycle = .recoveryRequired; Self.failedOperationID = job.request.operation.operationID
        }
        releaseIfDrained(job)
    }
    private func releaseIfDrained(_ job: ClientTransfer) {
        guard job.transferCompleted, !job.controlInFlight, active === job,
              Self.currentOwner === self, Self.currentToken == job.token else { return }
        recoveryBlocked = job.closeFailed || job.remoteCloseFailed || !quarantine.isEmpty
        recoverySafe = job.receiverClean && !recoveryBlocked
        active = nil
        job.connection.invalidate()
        if Self.currentOwner === self, Self.currentToken == job.token, Self.lifecycle == .running {
            Self.currentOwner = nil; Self.currentToken = nil; Self.lifecycle = .idle
        }
        releaseClosedOwner()
    }
    private func dispose(_ handles: [FileHandle]) async -> Bool {
        let result = await Task.detached { () -> (closed: Int, failed: [FileHandle]) in
            var closed = 0, failed: [FileHandle] = []
            for handle in handles {
                do { try handle.close(); closed += 1 } catch { failed.append(handle) }
            }
            return (closed, failed)
        }.value
        closedHandles += result.closed; closeFailures += result.failed.count
        quarantine.append(contentsOf: result.failed)
        return !result.failed.isEmpty
    }
}

@MainActor private final class ClientTransfer {
    let token: UUID, connection: NSXPCConnection
    var handles: [FileHandle]
    var continuation: CheckedContinuation<Data, any Error>?
    var deadline: Task<Void, Never>?
    var cancellationDeadline: Task<Void, Never>?
    var progressPoll: Task<Void, Never>?
    var progressPending = false
    var lastProgress: Data?
    var t101CancellationRequested = false
    var controlInFlight = false, cleanupStarted = false, transferCompleted = false
    var closeFailed = false, remoteCloseFailed = false, receiverClean = false
    var protectionApplyCleanup: DocumentWorkerClient.ProtectionApplyCleanup?
    #if DEBUG
    var controlReplyProcessID: Int32 = 0
    var foundationArmPending = false
    #endif
    var failureRequested: OperationError?
    let request: WorkerTransportRequest
    let qualification: Bool
    #if DEBUG
    var isOOXMLQualification = false
    #endif
    let foundation: FoundationStageRequest?
    init(token: UUID, connection: NSXPCConnection, handles: [FileHandle], request: WorkerTransportRequest, qualification: Bool, foundation: FoundationStageRequest? = nil) {
        self.token = token; self.connection = connection; self.handles = handles
        self.request = request; self.qualification = qualification; self.foundation = foundation
    }
}

@MainActor private final class ClientControlGate {
    private var continuation: CheckedContinuation<Data, any Error>?
    init(_ continuation: CheckedContinuation<Data, any Error>) { self.continuation = continuation }
    func finish(_ result: Result<Data, any Error>) {
        let value = continuation; continuation = nil; value?.resume(with: result)
    }
}
#if DEBUG
nonisolated struct DocumentWorkerClientObservation: Sendable {
    let submittedJobs: Int
    let terminalResumptions: Int
    let ignoredLateReplies: Int
    let ownedHandleCount: Int
    let duplicatedHandleCount: Int
    let closedHandleCount: Int
    let closeFailureCount: Int
    let activeConnectionCount: Int
    let activeWorkerProcessIDs: [Int32]
    let pendingJobCount: Int
}
#endif
