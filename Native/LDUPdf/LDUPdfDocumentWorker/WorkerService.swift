import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Per-connection ownership. Native work and FD reads/writes run on the process
/// lane; XPC controls only touch bounded mutex-protected state.
nonisolated final class WorkerService: Sendable {
    private nonisolated struct State {
        var abandoned = false
        #if DEBUG
        var jobs: [UUID: DescriptorJob] = [:]
        var tombstones: [(UUID, DescriptorQualificationReply)] = []
        #endif
    }
    private let state = Mutex(State())
    private let foundation = FoundationStageService()

    func executeFoundationStage(_ bytes: Data, credential: Data?, sources: [FileHandle], stages: [FileHandle],
                                reply: @escaping @Sendable (Data) -> Void) {
        foundation.execute(bytes, credential: credential, sources: sources, stages: stages, reply: reply)
    }

    func cancelT101Stage(_ operationID: String) -> Bool { foundation.cancelT101Stage(operationID) }
    func readT101OCRProgress(_ operationID: String) -> Data { foundation.readT101OCRProgress(operationID) }

    func execute(_ request: Data, sources: [FileHandle], stages: [FileHandle], reply: @escaping @Sendable (Data) -> Void) {
        // Legacy v1 stays refusal-only. The closed v2 foundation selector owns
        // actual inspection/preflight/staging; admission here grants none of it.
        let admitted = try? WorkerTransportCodec.decodeRequest(request)
        let token = UUID()
        let reserved = NativeExecutionLane.reserve(token)
        let result = close(sources + stages)
        if reserved { NativeExecutionLane.release(token) }
        let refusal = WorkerTransportReply(schemaVersion: 1, operationID: admitted?.operation.operationID,
            sessionID: admitted?.operation.sessionID, revision: admitted?.sources.first?.revision,
            stageID: admitted?.stage.stageID, stage: nil,
            error: OperationError(code: result.closed != result.received ? .verificationFailed : (reserved ? .providerUnavailable : .resourceLimit)))
        reply(Self.encode(refusal))
    }
    func abandon() {
        foundation.abandon()
        #if DEBUG
        let owned = state.withLock { s in s.abandoned = true; return Array(s.jobs.values) }
        for job in owned { job.abandon() }
        #else
        state.withLock { $0.abandoned = true }
        #endif
    }
    private func close(_ handles: [FileHandle]) -> (received: Int, closed: Int) {
        let result = ReceiverCapabilities.close(handles)
        return (result.received, result.closed)
    }
    private static func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data("{\"schemaVersion\":1,\"error\":{\"code\":\"verificationFailed\"}}".utf8)
    }

    #if DEBUG
    func qualify(_ bytes: Data, sources: [FileHandle], stages: [FileHandle], reply: @escaping @Sendable (Data) -> Void) {
        let request: DescriptorQualificationRequest
        do { request = try WorkerTransportCodec.decode(DescriptorQualificationRequest.self, bytes) }
        catch {
            refuse(nil, error: (error as? OperationError) ?? OperationError(code: .unsupportedContent),
                handles: sources + stages, reply: reply); return
        }
        let id = request.transport.operation.operationID
        guard sources.count == request.transport.sources.count, stages.count == 1 else {
            refuse(id, error: OperationError(code: .verificationFailed), handles: sources + stages, reply: reply); return
        }
        let job = DescriptorJob(request: request, sources: sources, stages: stages,
            close: { [self] in close($0) }, complete: { [self] token, result in
                state.withLock { s in
                    // A refused duplicate ID cannot retire the active job.
                    if s.jobs[id]?.token == token {
                        s.jobs.removeValue(forKey: id)
                        s.tombstones.append((id, result))
                    }
                }
                reply(Self.encode(result))
            })
        let admitted = state.withLock { s in
            guard !s.abandoned, s.jobs[id] == nil, !s.tombstones.contains(where: { $0.0 == id }),
                  s.jobs.isEmpty, s.jobs.count + s.tombstones.count < 16, NativeExecutionLane.reserve(job.token) else { return false }
            s.jobs[id] = job; return true
        }
        guard admitted else { job.refuseAdmission(); return }
        job.start()
    }
    func control(_ operationID: String, action: String, reply: @escaping @Sendable (Data) -> Void) {
        if foundation.control(operationID, action: action, reply: reply) { return }
        guard let id = UUID(uuidString: operationID), let command = DescriptorQualificationAction(rawValue: action) else {
            reply(Self.encode(DescriptorQualificationReply(schemaVersion: 1, operationID: nil,
                error: OperationError(code: .unsupportedContent), observation: nil))); return
        }
        let entry = state.withLock { s in (s.jobs[id], s.tombstones.last(where: { $0.0 == id })?.1) }
        if let job = entry.0 {
            if command == .cancel { job.cancel() }
            if command == .release { job.release() }
            reply(Self.encode(job.observed()))
        } else if let terminal = entry.1 { reply(Self.encode(terminal)) }
        else {
            // Not an oracle for another connection's jobs.
            reply(Self.encode(DescriptorQualificationReply(schemaVersion: 1, operationID: id, error: nil, observation: nil)))
        }
    }
    private func refuse(_ id: UUID?, error: OperationError, handles: [FileHandle], reply: @escaping @Sendable (Data) -> Void) {
        let result = close(handles)
        let lane = NativeExecutionLane.snapshot()
        let observation = DescriptorQualificationObservation(processID: getpid(), isMainThread: Thread.isMainThread,
            phase: .finished, sources: [], stage: nil, nativeEntryCount: 0, nativeCheckpointReached: false,
            nativeLifecycleBalanced: nil, activeNativeJobs: lane.active, maximumActiveNativeJobs: lane.maximumActive,
            maximumRasterPages: lane.maximumRaster, pendingJobs: lane.pending,
            receivedHandleCount: result.received, closedHandleCount: result.closed,
            terminalOutcomeClaimed: false, writtenStage: nil, rollbackAttemptCount: 0, closePassCount: 0)
        reply(Self.encode(DescriptorQualificationReply(schemaVersion: 1, operationID: id,
            error: result.closed == result.received ? error : OperationError(code: .verificationFailed), observation: observation)))
    }
    #endif
}

#if DEBUG
/// Only this narrow wrapper crosses the synchronous native call boundary.
/// PDFium pointers remain in C++; public cancel/checkpoint controls are atomic
/// or internally locked by the existing Objective-C++ implementation.
private nonisolated final class DescriptorNativeJob: @unchecked Sendable {
    private let native: LDUPdfPDFiumQualificationJob
    let checkpoint: DescriptorQualificationCheckpoint
    init(checkpoint: DescriptorQualificationCheckpoint) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        native = LDUPdfPDFiumQualificationJob(); self.checkpoint = checkpoint
        if checkpoint == .afterNativeRender || checkpoint == .uncooperativeAfterNativeRender {
            native.pauseAfterRenderForQualification()
        }
    }
    var reached: Bool { native.hasReachedQualificationCheckpoint() }
    func release() { if checkpoint != .uncooperativeAfterNativeRender { native.releaseQualificationCheckpoint() } }
    func cancel() {
        guard checkpoint != .uncooperativeAfterNativeRender else { return }
        if checkpoint == .afterNativeRender {
            // Release the real C++ checkpoint and drain this bounded run. The
            // Swift safe point after run observes cancellation; the real report
            // remains available to prove balanced native ownership/teardown.
            native.releaseQualificationCheckpoint()
        } else { native.cancel() }
    }
    func run(_ bytes: Data) throws -> (balanced: Bool, rendered: Bool) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let report = try native.run(withPDFData: bytes)
        guard let balanced = report["lifecycleBalanced"] as? Bool,
              let maximum = report["maxActiveNativeCalls"] as? Int,
              let pages = report["pageCount"] as? Int,
              report["outputPDF"] is Data, maximum == 1, pages > 0 else {
            throw OperationError(code: .verificationFailed)
        }
        // Prototype output is discarded, never routed into a document result.
        return (balanced, true)
    }
}

private nonisolated final class DescriptorJob: Sendable {
    let token = UUID()
    private let request: DescriptorQualificationRequest
    private let sources: [FileHandle]
    private let stages: [FileHandle]
    private let close: @Sendable ([FileHandle]) -> (received: Int, closed: Int)
    private let complete: @Sendable (UUID, DescriptorQualificationReply) -> Void
    private let barrier = DispatchSemaphore(value: 0)
    private let cleanupBarrier = DispatchSemaphore(value: 0)
    private nonisolated struct State {
        // finished claims the terminal outcome; cleanupComplete gates delivery.
        var started = false, cancelled = false, finished = false, delivered = false
        var cleanupComplete = false
        var cleanupPoisoned = false
        var abandoned = false, expired = false
        var watchdog: (any DispatchSourceTimer)?
        var phase = DescriptorQualificationPhase.queued
        var native: DescriptorNativeJob?
        var nativeEntries = 0
        var checkpointReached = false
        var lifecycle: Bool?
        var sourceObservations: [DescriptorSourceObservation] = []
        var stage: WorkerStageReceipt?
        var error: OperationError?
        var received = 0, closed = 0
        var isMainThread = false
        var stageTouched = false
        var admittedStageIdentity: Data?
        // DEBUG-only observability and an owner-local teardown escape.
        var cleanupReleased = false
        var writtenStage: WorkerStageReceipt?
        var rollbackAttempts = 0, closePasses = 0
    }
    private let state = Mutex(State())
    init(request: DescriptorQualificationRequest, sources: [FileHandle], stages: [FileHandle],
         close: @escaping @Sendable ([FileHandle]) -> (received: Int, closed: Int),
         complete: @escaping @Sendable (UUID, DescriptorQualificationReply) -> Void) {
        self.request = request; self.sources = sources; self.stages = stages; self.close = close; self.complete = complete
    }
    func start() { NativeExecutionLane.enqueue(token) { [self] in run() } }
    func refuseAdmission() { finish(OperationError(code: .resourceLimit)) }
    func cancel() {
        let native = state.withLock { s in s.cancelled = true; return s.native }
        native?.cancel(); barrier.signal()
        releaseCleanupPause()
    }
    func abandon() {
        state.withLock { $0.abandoned = true }
        cancel()
        let held = state.withLock { $0.finished && $0.phase == .replyHeld }
        if held { deliver() }
    }
    func release() {
        let held = state.withLock { s in (s.native, s.finished && s.phase == .replyHeld) }
        held.0?.release(); barrier.signal()
        releaseCleanupPause()
        if held.1 { state.withLock { $0.phase = .finished }; deliver() }
    }
    func observed() -> DescriptorQualificationReply {
        let native = state.withLock { $0.native }
        if native?.reached == true {
            NativeExecutionLane.rendered(token)
            state.withLock { s in s.checkpointReached = true; if !s.finished { s.phase = .nativeRendered } }
        }
        let lane = NativeExecutionLane.snapshot()
        return state.withLock { s in
            DescriptorQualificationReply(schemaVersion: 1, operationID: request.transport.operation.operationID,
                error: s.error, observation: DescriptorQualificationObservation(processID: getpid(),
                    isMainThread: s.isMainThread, phase: s.phase, sources: s.sourceObservations, stage: s.stage,
                    nativeEntryCount: s.nativeEntries, nativeCheckpointReached: s.checkpointReached,
                    nativeLifecycleBalanced: s.lifecycle, activeNativeJobs: lane.active,
                    maximumActiveNativeJobs: lane.maximumActive, maximumRasterPages: lane.maximumRaster,
                    pendingJobs: lane.pending, receivedHandleCount: s.received, closedHandleCount: s.closed,
                    terminalOutcomeClaimed: s.finished, writtenStage: s.writtenStage,
                    rollbackAttemptCount: s.rollbackAttempts, closePassCount: s.closePasses))
        }
    }
    private func releaseCleanupPause() {
        let signal = state.withLock { s in
            guard !s.cleanupReleased else { return false }
            s.cleanupReleased = true; return true
        }
        if signal { cleanupBarrier.signal() }
    }
    private func pauseCleanup(_ checkpoint: DescriptorQualificationCheckpoint, phase: DescriptorQualificationPhase) {
        guard request.checkpoint == checkpoint else { return }
        let pause = state.withLock { s in
            guard !s.cleanupReleased, !s.cancelled, !s.abandoned else { return false }
            s.phase = phase; return true
        }
        // Never hold the state mutex while waiting. XPC cancel/release and
        // connection abandonment remain able to drain this DEBUG barrier.
        if pause { cleanupBarrier.wait() }
    }
    private func safePoint() throws {
        if state.withLock({ $0.cancelled }) { throw OperationError(code: .cancelled) }
    }
    func run() {
        let start = state.withLock { s in
            guard !s.started, !s.finished else { return false }
            s.started = true; s.isMainThread = Thread.isMainThread; return true
        }
        guard start else { return }
        // This timer is independent of the occupied native lane. The DEBUG
        // uncooperative fault stays inside the actual C++ render checkpoint.
        // Arm before begin so a refused start's cleanup is also bounded.
        let watchdog = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        watchdog.schedule(deadline: .now() + 12)
        watchdog.setEventHandler { [weak self] in
            guard let self else { return }
            let expired = self.state.withLock { s in
                guard !s.cleanupComplete, !s.expired else { return false }
                s.expired = true; return true
            }
            if expired { kill(getpid(), SIGKILL) }
        }
        state.withLock { $0.watchdog = watchdog }
        watchdog.resume()
        guard NativeExecutionLane.begin(token) else { finish(OperationError(code: .verificationFailed)); return }
        do {
            try safePoint()
            let (before, stage) = try ReceiverCapabilities.admit(request.transport, sources: sources, stages: stages)
            var primary = Data()
            for (index, expected) in request.transport.sources.enumerated() {
                let (bytes, identity) = try ReceiverCapabilities.read(sources[index], expected: expected,
                    baseline: before[index], safePoint: safePoint)
                if index == 0 { primary = bytes }
                state.withLock { $0.sourceObservations.append(DescriptorSourceObservation(before: identity, after: identity, byteCount: Int64(bytes.count))) }
            }
            state.withLock { $0.phase = .sourceRead }
            if request.checkpoint == .afterSourceRead { barrier.wait() }
            try safePoint()
            // Rehash after externally held read checkpoint, not just fstat.
            try recheck(before)
            let canary: Data
            if OOXMLQualification.accepts(request.checkpoint) {
                guard request.transport.sources.count == 1 else { throw OperationError(code: .unsupportedContent) }
                // ZIP/XML/native-framework owners are drained inside this call.
                // No PDFium entry is fabricated for an Office conversion probe.
                canary = try OOXMLQualification.run(primary, checkpoint: request.checkpoint, safePoint: safePoint)
                try safePoint()
                try recheck(before)
            } else {
                try QualificationContentGate.inspect(primary)
                let native = DescriptorNativeJob(checkpoint: request.checkpoint)
                state.withLock { $0.native = native }
                try safePoint()
                state.withLock { $0.nativeEntries = 1 }
                let result = try native.run(primary)
                NativeExecutionLane.rendered(token)
                state.withLock { s in
                    s.lifecycle = result.balanced
                    s.checkpointReached = native.reached
                    s.native = nil
                }
                guard result.balanced else { throw OperationError(code: .verificationFailed) }
                try safePoint()
                try recheck(before)
                canary = Data("LDUPdf T012 descriptor transport only\n".utf8) + Data(SHA256.hash(data: primary))
            }
            state.withLock { $0.admittedStageIdentity = stage.identity }
            let receipt = try ReceiverCapabilities.write(canary, to: stages[0], baseline: stage,
                limit: request.transport.stage.byteLimit, safePoint: safePoint,
                didWrite: { self.state.withLock { $0.stageTouched = true } })
            // Mutations during native execution or stage write also refuse.
            try recheck(before)
            state.withLock { $0.writtenStage = receipt }
            if request.checkpoint == .beforeStageRollback || request.checkpoint == .beforeReceivedClose {
                // Bounded post-write fault: admission, source hashes, public
                // native run/render and actual canary pwrite have all completed.
                // Both cleanup probes must refuse even when teardown releases.
                throw OperationError(code: .verificationFailed)
            }
            state.withLock { $0.stage = receipt }
            finish(nil)
        } catch {
            let typed: OperationError
            if let error = error as? OperationError { typed = error }
            else {
                let codes: [Int: OperationErrorCode] = [1: .invalidPDF, 2: .resourceLimit, 3: .cancelled, 4: .verificationFailed, 5: .unsupportedContent]
                typed = OperationError(code: codes[(error as NSError).code] ?? .verificationFailed)
            }
            finish(typed)
        }
    }
    private func recheck(_ before: [ReceiverCapabilities.Stamp]) throws {
        for (index, expected) in request.transport.sources.enumerated() {
            _ = try ReceiverCapabilities.read(sources[index], expected: expected, baseline: before[index], safePoint: safePoint)
        }
    }
    private func finish(_ error: OperationError?) {
        let claim = state.withLock { s in
            guard !s.finished, !s.expired else { return false }
            s.finished = true
            s.error = error ?? (s.cancelled ? OperationError(code: .cancelled) : nil)
            return true
        }
        guard claim else { return }
        let failure = state.withLock { $0.error }
        // Failed work leaves no consumable canary. Handles remain receiver-owned
        // until this close sequence; cancellation cannot close an in-use FD.
        if failure != nil, let stage = stages.first {
            // Only truncate a stage this job actually wrote (never an alias or
            // externally occupied/invalid stage rejected during admission).
            let wrote = state.withLock { ($0.stageTouched, $0.admittedStageIdentity) }
            if wrote.0 { pauseCleanup(.beforeStageRollback, phase: .stageRollbackHeld) }
            if wrote.0 {
                do {
                    // A written stage requires positive rollback evidence.
                    // Never truncate a descriptor with an unsafe current alias.
                    guard let admitted = wrote.1 else { throw OperationError(code: .verificationFailed) }
                    let before = try ReceiverCapabilities.stamp(stage)
                    guard before.identity == admitted, before.links == 1 else { throw OperationError(code: .verificationFailed) }
                    state.withLock { $0.rollbackAttempts += 1 }
                    guard ftruncate(stage.fileDescriptor, 0) == 0 else { throw OperationError(code: .verificationFailed) }
                    // The capability may be O_WRONLY: fstat is the descriptor's
                    // identity/link/zero-length readback, without a path reopen.
                    let after = try ReceiverCapabilities.stamp(stage)
                    guard after.identity == admitted, after.links == 1, after.size == 0 else { throw OperationError(code: .verificationFailed) }
                } catch {
                    NativeExecutionLane.poison()
                    state.withLock { $0.error = OperationError(code: .verificationFailed); $0.cleanupPoisoned = true }
                }
            }
            state.withLock { $0.stage = nil }
        }
        pauseCleanup(.beforeReceivedClose, phase: .receivedCloseHeld)
        state.withLock { $0.closePasses += 1 }
        let counts = close(sources + stages)
        let cleaned = state.withLock { s in
            s.received = counts.received; s.closed = counts.closed
            if counts.received != counts.closed { s.error = OperationError(code: .verificationFailed); s.stage = nil; s.cleanupPoisoned = true }
            // Expiry and completed cleanup arbitrate under the same mutex.
            // Once expiry wins, only helper termination may finish this job.
            guard !s.expired else { return false }
            s.native = nil
            s.cleanupComplete = true
            s.watchdog?.cancel(); s.watchdog = nil
            return true
        }
        guard cleaned else { return }
        NativeExecutionLane.end(token)
        NativeExecutionLane.release(token)
        // A DEBUG held reply has no native/receiver resource left. The app still
        // retains its own connection/duplicates and busy state until reply drain.
        let held = state.withLock { s in
            s.phase = request.checkpoint == .beforeReply && s.error == nil && !s.abandoned ? .replyHeld : .finished
            return s.phase == .replyHeld
        }
        if state.withLock({ $0.cleanupPoisoned }) {
            // Actual cleanup failed or rollback authority became unsafe. Never
            // reuse this helper. No reverse receipt/ack is required for exit.
            NativeExecutionLane.poison()
            deliver()
            _exit(74)
        }
        if !held || state.withLock({ $0.abandoned || $0.phase == .finished }) { deliver() }
    }
    private func deliver() {
        let claim = state.withLock { s in
            guard s.finished, s.cleanupComplete, !s.expired, !s.delivered else { return false }
            s.delivered = true; s.phase = .finished; return true
        }
        guard claim else { return }
        NativeExecutionLane.release(token)
        complete(token, observed())
    }
}
#endif
