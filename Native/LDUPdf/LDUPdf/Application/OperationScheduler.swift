import Foundation

// Local scheduling values only. OperationRequest remains the canonical wire model.
nonisolated enum SchedulerPhase: Int, Sendable, Equatable { case preflight, worker, validation, publication }
nonisolated enum SchedulerDrain: Sendable, Equatable { case drained, recoveryRequired }
nonisolated enum SchedulerState: Sendable, Equatable { case ready, running, recoveryRequired, recovering, closed }
nonisolated enum SchedulerUpdate: Sendable {
    case phaseStarted(SchedulerPhase)
    case progress(phase: SchedulerPhase, completed: Int64, total: Int64?)
    case warning(OperationErrorCode)
}
nonisolated struct SchedulerReporter: Sendable {
    let report: @Sendable (SchedulerUpdate) async -> Bool
}
nonisolated struct SchedulerCompletion<Output: Sendable>: Sendable {
    let result: Result<Output, OperationError>
    /// .drained certifies whole-pipeline quiescence AND no existing client recovery latch.
    let drain: SchedulerDrain
}
nonisolated enum SchedulerEventKind<Output: Sendable>: Sendable {
    case queued, phaseStarted(SchedulerPhase)
    case progress(phase: SchedulerPhase, completed: Int64, total: Int64?)
    case warning(OperationErrorCode), cancellationRequested
    case terminal(Result<Output, OperationError>)
}
nonisolated struct SchedulerEvent<Output: Sendable>: Sendable {
    let operationID: UUID
    let sequence: UInt64
    let kind: SchedulerEventKind<Output>
}
nonisolated struct SchedulerSnapshot<Output: Sendable>: Sendable {
    let request: OperationRequest
    let events: [SchedulerEvent<Output>]
    let droppedEvents: UInt64
    let cancellationRequested: Bool
    let result: Result<Output, OperationError>?
}

/// One instance per current application session; no files, native handles or replay.
/// The executor must do live preflight at dispatch and own validation/publication.
actor OperationScheduler<Output: Sendable> {
    typealias Execute = @Sendable (OperationRequest, SchedulerReporter) async throws -> SchedulerCompletion<Output>
    private nonisolated struct Entry {
        let request: OperationRequest
        let token = UUID()
        var events: [SchedulerEvent<Output>] = []
        var sequence: UInt64 = 0, dropped: UInt64 = 0
        var phase: SchedulerPhase?
        var completed: Int64 = 0, total: Int64?
        var cancelling = false
        var result: Result<Output, OperationError>?
        var waiter: CheckedContinuation<Result<Output, OperationError>, Never>?
    }
    private let execute: Execute
    private let maximumInFlight: Int, maximumRetained: Int, maximumEvents: Int
    private var entries: [UUID: Entry] = [:], keys: Set<UUID> = []
    private var queue: [UUID] = []
    private var active: (id: UUID, token: UUID)?
    private var running: Task<Void, Never>?
    private var blocked = false, recovering = false, closed = false

    init(maximumInFlight: Int = 8, maximumRetained: Int = 128, maximumEvents: Int = 32,
         execute: @escaping Execute) throws(OperationError) {
        guard (1...64).contains(maximumInFlight), (maximumInFlight...4096).contains(maximumRetained),
              (8...128).contains(maximumEvents) else { throw OperationError(code: .resourceLimit) }
        self.maximumInFlight = maximumInFlight; self.maximumRetained = maximumRetained
        self.maximumEvents = maximumEvents; self.execute = execute
    }

    func state() -> SchedulerState {
        if closed { return .closed }
        if recovering { return .recovering }
        if blocked { return .recoveryRequired }
        return active == nil ? .ready : .running
    }

    func submit(_ request: OperationRequest) throws(OperationError) {
        try request.command.requireImplementedSecurityExecution()
        guard !closed else { throw OperationError(code: .cancelled) }
        guard !blocked, !recovering else { throw OperationError(code: .recoveryRequired) }
        guard !Task.isCancelled else { throw OperationError(code: .cancelled) }
        try request.validate()
        try request.command.requireImplementedFormsExecution()
        guard entries[request.operationID] == nil, !keys.contains(request.idempotencyKey) else {
            throw OperationError(code: .revisionConflict)
        }
        guard entries.count < maximumRetained, queue.count + (active == nil ? 0 : 1) < maximumInFlight else {
            throw OperationError(code: .resourceLimit)
        }
        entries[request.operationID] = Entry(request: request); keys.insert(request.idempotencyKey)
        append(.queued, to: request.operationID); queue.append(request.operationID)
        dispatchNext()
    }

    func perform(_ request: OperationRequest) async throws -> Result<Output, OperationError> {
        try submit(request)
        return try await value(for: request.operationID)
    }

    /// One waiter per admitted ID. Cancellation requests work cancellation, not an early drain claim.
    func value(for id: UUID) async throws -> Result<Output, OperationError> {
        guard let entry = entries[id] else { throw OperationError(code: .unsupportedContent) }
        if let result = entry.result { return result }
        guard entry.waiter == nil else { throw OperationError(code: .resourceLimit) }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                entries[id]?.waiter = continuation
                if Task.isCancelled { cancel(id) }
            }
        } onCancel: { Task { await self.cancel(id) } }
    }

    /// The reader owns call-local open/presentation/metadata/render/close results.
    /// Its sole waiter consumes the terminal value and events after execution
    /// ends, releasing payloads and admission capacity on success or failure.
    /// Queries, edits, saves and history keep using retained value(for:); a
    /// describe envelope alone does not make their results safe to consume.
    func takeEphemeralReaderValue(for id: UUID) async throws -> Result<Output, OperationError> {
        guard let entry = entries[id], case .reader(.describe) = entry.request.command,
              entry.request.outputIntent == nil, entry.request.consentReceipt == nil,
              (entry.request.additionalSources ?? []).isEmpty else { throw OperationError(code: .unsupportedContent) }
        return try await consumeTerminalValue(for: id)
    }

    /// The dedicated move caller consumes its own exactly bound result, never a legacy page job.
    func takeEphemeralMoveValue(for request: OperationRequest) async throws -> Result<Output, OperationError> {
        guard case .pages(.move) = request.command, entries[request.operationID]?.request == request else {
            throw OperationError(code: .unsupportedContent)
        }
        return try await consumeTerminalValue(for: request.operationID)
    }

    /// Call-local T051 results, admitted only with their exact typed request.
    func takeEphemeralPagesValue(for request: OperationRequest) async throws -> Result<Output, OperationError> {
        guard entries[request.operationID]?.request == request,
              request.outputIntent == nil, request.consentReceipt == nil else { throw OperationError(code: .unsupportedContent) }
        switch request.command {
        case .pages(.move): throw OperationError(code: .unsupportedContent)
        case .pages, .compare: return try await consumeTerminalValue(for: request.operationID)
        default: throw OperationError(code: .unsupportedContent)
        }
    }

    private func consumeTerminalValue(for id: UUID) async throws -> Result<Output, OperationError> {
        let result = try await value(for: id)
        guard active?.id != id, !queue.contains(id), let completed = entries[id], completed.result != nil,
              completed.waiter == nil else { throw OperationError(code: .verificationFailed) }
        entries.removeValue(forKey: id)
        keys.remove(completed.request.idempotencyKey)
        return result
    }

    func snapshot(for id: UUID) -> SchedulerSnapshot<Output>? {
        guard let entry = entries[id] else { return nil }
        return SchedulerSnapshot(request: entry.request, events: entry.events, droppedEvents: entry.dropped,
                                 cancellationRequested: entry.cancelling, result: entry.result)
    }

    func cancel(_ id: UUID) {
        guard let entry = entries[id], entry.result == nil, !entry.cancelling else { return }
        entries[id]?.cancelling = true; append(.cancellationRequested, to: id)
        if active?.id == id { running?.cancel() }
        else {
            queue.removeAll { $0 == id }
            terminal(id, .failure(OperationError(code: .cancelled)))
        }
    }

    /// Only an explicit user action may call this. Success retires old queued work, never resumes it.
    func recoverAfterUserAction(_ recovery: @Sendable () async throws -> Void) async throws {
        guard !closed else { throw OperationError(code: .cancelled) }
        guard blocked, active == nil, !recovering else { throw OperationError(code: .resourceLimit) }
        recovering = true
        defer { recovering = false }
        do { try await recovery(); try Task.checkCancellation() }
        catch { throw safeError(error) }
        guard !closed else { throw OperationError(code: .cancelled) }
        let pending = queue; queue.removeAll()
        for id in pending { terminal(id, .failure(OperationError(code: .recoveryRequired))) }
        blocked = false
    }

    /// Await the executor; false means native/pipeline drain still needs explicit qualified recovery.
    @discardableResult func close() async -> Bool {
        closed = true
        for id in queue { cancel(id) }
        if let id = active?.id { cancel(id) }
        let task = running
        await task?.value
        return active == nil && !blocked && !recovering
    }

    private func dispatchNext() {
        guard !closed, !blocked, !recovering, active == nil, !queue.isEmpty else { return }
        let id = queue.removeFirst()
        guard let entry = entries[id] else { return }
        active = (id, entry.token) // Reserve BEFORE creating a task or suspending.
        running = Task { await self.run(id, token: entry.token, request: entry.request) }
    }

    private func run(_ id: UUID, token: UUID, request: OperationRequest) async {
        let completion: SchedulerCompletion<Output>
        if Task.isCancelled {
            completion = SchedulerCompletion(result: .failure(OperationError(code: .cancelled)), drain: .drained)
        } else {
            let reporter = SchedulerReporter { [weak self] update in
                guard let self else { return false }
                return await self.report(update, id: id, token: token)
            }
            do { completion = try await execute(request, reporter) }
            catch { completion = SchedulerCompletion(result: .failure(safeError(error)), drain: .recoveryRequired) }
        }
        guard active?.id == id, active?.token == token else { return }
        // Never check task cancellation here: an actual durable receipt remains true.
        if completion.drain == .recoveryRequired { blocked = true }
        if case .failure(let error) = completion.result,
           error.code == .workerCrashed || error.code == .recoveryRequired { blocked = true }
        active = nil; running = nil
        terminal(id, completion.result)
        dispatchNext()
    }

    private func report(_ update: SchedulerUpdate, id: UUID, token: UUID) -> Bool {
        guard active?.id == id, active?.token == token, var entry = entries[id],
              entry.result == nil, !entry.cancelling, entry.sequence < UInt64.max - 2 else { return false }
        let kind: SchedulerEventKind<Output>
        switch update {
        case .phaseStarted(let phase):
            if let current = entry.phase, phase.rawValue <= current.rawValue { return false }
            entry.phase = phase; entry.completed = 0; entry.total = nil
            kind = .phaseStarted(phase)
        case .progress(let phase, let completed, let total):
            guard entry.phase == phase, completed >= 0, completed >= entry.completed else { return false }
            if let total { guard total >= 0, completed <= total else { return false } }
            if let previous = entry.total { guard total == previous else { return false } }
            if completed == entry.completed, total == entry.total { return true } // Coalesce duplicates.
            entry.completed = completed; entry.total = total
            kind = .progress(phase: phase, completed: completed, total: total)
        case .warning(let code): kind = .warning(code)
        }
        entries[id] = entry; append(kind, to: id)
        return true
    }

    private func append(_ kind: SchedulerEventKind<Output>, to id: UUID) {
        guard var entry = entries[id] else { return }
        entry.sequence += 1
        entry.events.append(SchedulerEvent(operationID: id, sequence: entry.sequence, kind: kind))
        if entry.events.count > maximumEvents { entry.events.removeFirst(); entry.dropped += 1 }
        entries[id] = entry
    }

    private func terminal(_ id: UUID, _ result: Result<Output, OperationError>) {
        guard let entry = entries[id], entry.result == nil else { return }
        entries[id]?.result = result; entries[id]?.waiter = nil
        append(.terminal(result), to: id)
        entry.waiter?.resume(returning: result)
    }

    private func safeError(_ error: any Error) -> OperationError {
        if let error = error as? OperationError { return error }
        return OperationError(code: error is CancellationError ? .cancelled : .verificationFailed)
    }
}
