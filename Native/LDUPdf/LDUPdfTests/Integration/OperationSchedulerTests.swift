import Foundation
import XCTest
@testable import LDUPdf

/// Source candidate, native compile/RED/GREEN execution UNRUN.
/// Pure scheduling witnesses and actor-controlled gates; no PDF producer or publication claim.
@MainActor final class OperationSchedulerTests: XCTestCase {
    func testFIFOAcrossSuspensionsAndMainActorRemainsResponsive() async throws {
        let a = request(), b = request(), c = request()
        let (lane, runner, starts) = try fixture([a, b, c])
        try await lane.submit(a); try await checkpoint(starts[0])
        try await lane.submit(b); try await lane.submit(c)
        let held = await runner.trace(); XCTAssertEqual(held.ids, [a.operationID])
        let heartbeat = expectation(description: "main actor heartbeat while work suspended")
        Task { @MainActor in heartbeat.fulfill() }
        try await checkpoint(heartbeat)
        await runner.finish(a); try await checkpoint(starts[1])
        await runner.finish(b); try await checkpoint(starts[2]); await runner.finish(c)
        let result = try await terminal(lane, c); XCTAssertEqual(result, .success(witness(c)))
        let trace = await runner.trace()
        XCTAssertEqual(trace.ids, [a.operationID, b.operationID, c.operationID]); XCTAssertEqual(trace.maximum, 1)
    }

    func testAdmissionDedupeAndRetentionRefuseWithoutEvictingResults() async throws {
        let a = request(), b = request(), c = request(), d = request()
        let (lane, runner, starts) = try fixture([a, b, c, d], inFlight: 2, retained: 3)
        try await lane.submit(a); try await checkpoint(starts[0]); try await lane.submit(b)
        await refuses(.revisionConflict) { try await lane.submit(a) }
        let duplicateKey = request(key: a.idempotencyKey)
        await refuses(.revisionConflict) { try await lane.submit(duplicateKey) }
        await refuses(.resourceLimit) { try await lane.submit(c) }
        let rejected = await lane.snapshot(for: c.operationID); XCTAssertNil(rejected)
        await runner.finish(a); try await checkpoint(starts[1]); await runner.finish(b)
        _ = try await terminal(lane, b)
        try await lane.submit(c); try await checkpoint(starts[2]); await runner.finish(c)
        _ = try await terminal(lane, c)
        await refuses(.resourceLimit) { try await lane.submit(d) }
        await refuses(.revisionConflict) { try await lane.submit(a) }
        let retained = await lane.snapshot(for: a.operationID)
        XCTAssertEqual(retained?.result, .success(witness(a)))
        let trace = await runner.trace(); XCTAssertEqual(trace.ids.count, 3)
    }

    func testEphemeralReaderConsumptionWaitsForDrainAndPreservesRetainedHistory() async throws {
        let retained = request(), ephemeral = readerRequest()
        let fresh = request(key: ephemeral.idempotencyKey)
        let cancellation = expectation(description: "ephemeral caller cancellation delivered")
        let (lane, runner, starts) = try fixture([retained, ephemeral, fresh], inFlight: 1, retained: 2,
            cancellation: [ephemeral.operationID: cancellation])
        try await lane.submit(retained); try await checkpoint(starts[0])
        await runner.finish(retained); _ = try await terminal(lane, retained)
        let before = await lane.snapshot(for: retained.operationID)
        await refuses(.unsupportedContent) { _ = try await lane.takeEphemeralReaderValue(for: retained.operationID) }

        try await lane.submit(ephemeral); try await checkpoint(starts[1])
        let consumer = Task { try await lane.takeEphemeralReaderValue(for: ephemeral.operationID) }
        consumer.cancel(); try await checkpoint(cancellation)
        let held = await lane.snapshot(for: ephemeral.operationID)
        XCTAssertNotNil(held); XCTAssertNil(held?.result, "Consumption must wait for actual execution drain")
        await refuses(.revisionConflict) { try await lane.submit(fresh) }
        await refuses(.resourceLimit) { try await lane.submit(self.request()) }
        // Cancellation cannot erase a success actually reported after cleanup.
        await runner.finish(ephemeral)
        let result = try await bounded { try await consumer.value }
        XCTAssertEqual(result, .success(witness(ephemeral)))
        let consumed = await lane.snapshot(for: ephemeral.operationID)
        XCTAssertNil(consumed)
        let reporterValue = await runner.reporter(ephemeral)
        let reporter = try XCTUnwrap(reporterValue)
        let late = await reporter.report(.phaseStarted(.publication)); XCTAssertFalse(late)

        let after = await lane.snapshot(for: retained.operationID)
        XCTAssertEqual(after?.result, before?.result)
        XCTAssertEqual(after?.events.map(\.sequence), before?.events.map(\.sequence))
        XCTAssertEqual(after.map { terminals($0) }, 1)
        await refuses(.revisionConflict) { try await lane.submit(retained) }
        await refuses(.revisionConflict) { try await lane.submit(self.request(key: retained.idempotencyKey)) }
        // Only the explicitly consumed value/key released capacity.
        try await lane.submit(fresh); try await checkpoint(starts[2])
        await runner.finish(fresh); _ = try await terminal(lane, fresh)
        await refuses(.resourceLimit) { try await lane.submit(self.request()) }
    }

    func testEphemeralReaderFailureIsConsumedWithoutClearingRecoveryLatch() async throws {
        let ephemeral = readerRequest(), fresh = request()
        let (lane, runner, starts) = try fixture([ephemeral, fresh], inFlight: 1, retained: 1)
        try await lane.submit(ephemeral); try await checkpoint(starts[0])
        await runner.finish(ephemeral, result: failure(.workerCrashed), drain: .recoveryRequired)
        let result = try await lane.takeEphemeralReaderValue(for: ephemeral.operationID)
        XCTAssertEqual(result, failure(.workerCrashed))
        let consumed = await lane.snapshot(for: ephemeral.operationID); XCTAssertNil(consumed)
        let blocked = await lane.state(); XCTAssertEqual(blocked, .recoveryRequired)
        await refuses(.recoveryRequired) { try await lane.submit(fresh) }
        try await lane.recoverAfterUserAction {}
        try await lane.submit(fresh); try await checkpoint(starts[1])
        await runner.finish(fresh); _ = try await terminal(lane, fresh)
    }

    func testTypedProgressRejectsRegressionsAndBoundsEventsAndLateCallbacks() async throws {
        let a = request(), b = request()
        let (lane, runner, starts) = try fixture([a, b], events: 8)
        try await lane.submit(a); try await checkpoint(starts[0]); try await lane.submit(b)
        let reporterValue = await runner.reporter(a)
        let report = try XCTUnwrap(reporterValue)
        let beforePhase = await report.report(.progress(phase: .worker, completed: 1, total: nil))
        XCTAssertFalse(beforePhase)
        let began = await report.report(.phaseStarted(.worker)); XCTAssertTrue(began)
        let unknown = await report.report(.progress(phase: .worker, completed: 1, total: nil))
        XCTAssertTrue(unknown)
        let unknownSnapshot = await lane.snapshot(for: a.operationID)
        if let last = unknownSnapshot?.events.last, case .progress(.worker, 1, nil) = last.kind {}
        else { XCTFail("Unknown work must retain an unknown total") }
        let duplicate = await report.report(.progress(phase: .worker, completed: 1, total: nil))
        let coalesced = await lane.snapshot(for: a.operationID)
        XCTAssertTrue(duplicate); XCTAssertEqual(coalesced?.events.count, unknownSnapshot?.events.count)
        let warning = await report.report(.warning(.fidelityRequiresReview)); XCTAssertTrue(warning)
        let bad: [SchedulerUpdate] = [
            .phaseStarted(.preflight), .phaseStarted(.worker),
            .progress(phase: .worker, completed: -1, total: nil),
            .progress(phase: .worker, completed: 0, total: nil),
            .progress(phase: .worker, completed: 2, total: -1),
            .progress(phase: .worker, completed: 3, total: 2),
            .progress(phase: .validation, completed: 1, total: nil)
        ]
        for update in bad { let accepted = await report.report(update); XCTAssertFalse(accepted) }
        for n in 2...24 {
            let accepted = await report.report(.progress(phase: .worker, completed: Int64(n), total: 24))
            XCTAssertTrue(accepted)
        }
        let lostTotal = await report.report(.progress(phase: .worker, completed: 24, total: nil))
        let changedTotal = await report.report(.progress(phase: .worker, completed: 24, total: 25))
        XCTAssertFalse(lostTotal); XCTAssertFalse(changedTotal)
        let validation = await report.report(.phaseStarted(.validation)); XCTAssertTrue(validation)
        let oldPhase = await report.report(.progress(phase: .worker, completed: 24, total: 24)); XCTAssertFalse(oldPhase)
        await runner.finish(a); try await checkpoint(starts[1])
        let staleJob = await report.report(.phaseStarted(.publication)); XCTAssertFalse(staleJob)
        let snapshotValue = await lane.snapshot(for: a.operationID)
        let snapshot = try XCTUnwrap(snapshotValue)
        XCTAssertEqual(snapshot.events.count, 8); XCTAssertGreaterThan(snapshot.droppedEvents, 0)
        XCTAssertTrue(snapshot.events.allSatisfy { $0.operationID == a.operationID })
        XCTAssertEqual(snapshot.events.map(\.sequence), snapshot.events.map(\.sequence).sorted())
        XCTAssertEqual(Set(snapshot.events.map(\.sequence)).count, snapshot.events.count)
        XCTAssertEqual(terminals(snapshot), 1)
        if let last = snapshot.events.last, case .terminal(.success(let value)) = last.kind { XCTAssertEqual(value, witness(a)) }
        else { XCTFail("Terminal truth must be the final retained event") }
        await runner.finish(b); _ = try await terminal(lane, b)
    }

    func testQueuedCancellationNeverExecutesAndTerminatesExactlyOnce() async throws {
        let a = request(), b = request()
        let (lane, runner, starts) = try fixture([a, b])
        try await lane.submit(a); try await checkpoint(starts[0]); try await lane.submit(b)
        await lane.cancel(b.operationID); await lane.cancel(b.operationID)
        let result = try await terminal(lane, b); XCTAssertEqual(result, failure(.cancelled))
        await runner.finish(a); _ = try await terminal(lane, a)
        let trace = await runner.trace(); XCTAssertEqual(trace.ids, [a.operationID])
        let snapshotValue = await lane.snapshot(for: b.operationID)
        let snapshot = try XCTUnwrap(snapshotValue)
        XCTAssertEqual(terminals(snapshot), 1); XCTAssertTrue(snapshot.cancellationRequested)
        XCTAssertEqual(snapshot.events.count, 3)
        if case .queued = snapshot.events[0].kind {} else { XCTFail("Missing admission event") }
        if case .cancellationRequested = snapshot.events[1].kind {} else { XCTFail("Missing cancellation event") }
    }

    func testActiveCancelHoldsFIFOReservationUntilActualDrain() async throws {
        let a = request(), b = request()
        let cancellation = expectation(description: "executor task cancellation delivered")
        let (lane, runner, starts) = try fixture([a, b], cancellation: [a.operationID: cancellation])
        try await lane.submit(a); try await checkpoint(starts[0]); try await lane.submit(b)
        await lane.cancel(a.operationID); try await checkpoint(cancellation)
        await lane.cancel(a.operationID)
        let held = await lane.snapshot(for: a.operationID); XCTAssertNil(held?.result)
        let trace = await runner.trace(); XCTAssertEqual(trace.ids, [a.operationID])
        await runner.finish(a, result: failure(.cancelled)); try await checkpoint(starts[1])
        let result = try await terminal(lane, a); XCTAssertEqual(result, failure(.cancelled))
        await runner.finish(b); _ = try await terminal(lane, b)
        let snapshotValue = await lane.snapshot(for: a.operationID)
        let snapshot = try XCTUnwrap(snapshotValue); XCTAssertEqual(terminals(snapshot), 1)
    }

    func testCallerTaskCancellationPropagatesAndWaiterWaitsForDrain() async throws {
        let a = request(), cancellation = expectation(description: "caller cancellation delivered")
        let (lane, runner, starts) = try fixture([a], cancellation: [a.operationID: cancellation])
        let caller = Task { try await lane.perform(a) }
        try await checkpoint(starts[0]); caller.cancel(); try await checkpoint(cancellation)
        let held = await lane.snapshot(for: a.operationID); XCTAssertNil(held?.result)
        await runner.finish(a, result: failure(.cancelled))
        let result = try await bounded { try await caller.value }; XCTAssertEqual(result, failure(.cancelled))
    }

    func testEarlyCancelReturnLatchesUntilExplicitRecoveryAndRequiresFreshRequests() async throws {
        let a = request(), b = request(), c = request(), fresh = request()
        let cancellation = expectation(description: "active cancellation delivered")
        let (lane, runner, starts) = try fixture([a, b, c, fresh], cancellation: [a.operationID: cancellation])
        try await lane.submit(a); try await checkpoint(starts[0])
        try await lane.submit(b); try await lane.submit(c)
        await lane.cancel(a.operationID); try await checkpoint(cancellation)
        // Models an RPC return while native cleanup is still unknown, NOT fake native work.
        await runner.finish(a, result: failure(.cancelled), drain: .recoveryRequired)
        _ = try await terminal(lane, a)
        let blocked = await lane.state(); XCTAssertEqual(blocked, .recoveryRequired)
        let trace = await runner.trace(); XCTAssertEqual(trace.ids, [a.operationID])
        await refuses(.recoveryRequired) { try await lane.submit(fresh) }
        await refuses(.resourceLimit) {
            try await lane.recoverAfterUserAction { throw OperationError(code: .resourceLimit) }
        }
        let stillBlocked = await lane.state(); XCTAssertEqual(stillBlocked, .recoveryRequired)
        await lane.cancel(b.operationID)
        let cancelled = try await terminal(lane, b); XCTAssertEqual(cancelled, failure(.cancelled))
        try await lane.recoverAfterUserAction { await runner.recordRecovery() }
        let retired = try await terminal(lane, c); XCTAssertEqual(retired, failure(.recoveryRequired))
        await refuses(.revisionConflict) { try await lane.submit(a) }
        await refuses(.revisionConflict) { try await lane.submit(request(key: a.idempotencyKey)) }
        try await lane.submit(fresh); try await checkpoint(starts[3]); await runner.finish(fresh)
        _ = try await terminal(lane, fresh)
        let final = await runner.trace(); XCTAssertEqual(final.ids, [a.operationID, fresh.operationID])
        XCTAssertEqual(final.recoveries, 1)
    }

    func testWorkerFailureAndUnknownThrowLatchWithStableRedactedErrors() async throws {
        for unknown in [false, true] {
            let a = request(), b = request()
            let (lane, runner, starts) = try fixture([a, b])
            try await lane.submit(a); try await checkpoint(starts[0]); try await lane.submit(b)
            if unknown { await runner.throwUnknown(a) }
            else { await runner.finish(a, result: failure(.workerCrashed), drain: .drained) }
            let result = try await terminal(lane, a)
            XCTAssertEqual(result, failure(unknown ? .verificationFailed : .workerCrashed))
            let state = await lane.state(); XCTAssertEqual(state, .recoveryRequired)
            let trace = await runner.trace(); XCTAssertEqual(trace.ids, [a.operationID])
            await lane.cancel(b.operationID)
            let closed = await lane.close(); XCTAssertFalse(closed)
        }
    }

    func testLateCancellationPreservesReportedSuccessEvenWhenRecoveryIsNeeded() async throws {
        let a = request(), cancellation = expectation(description: "late cancellation delivered")
        let (lane, runner, starts) = try fixture([a], cancellation: [a.operationID: cancellation])
        try await lane.submit(a); try await checkpoint(starts[0])
        await lane.cancel(a.operationID); try await checkpoint(cancellation)
        // Opaque scheduling witness exercises result precedence; this is not a publisher receipt test.
        await runner.finish(a, drain: .recoveryRequired)
        let result = try await terminal(lane, a); XCTAssertEqual(result, .success(witness(a)))
        await lane.cancel(a.operationID)
        let snapshotValue = await lane.snapshot(for: a.operationID)
        let snapshot = try XCTUnwrap(snapshotValue); XCTAssertEqual(terminals(snapshot), 1)
        let state = await lane.state(); XCTAssertEqual(state, .recoveryRequired)
    }

    func testSuspendedRecoveryRefusesConcurrentRecoveryAndCloseCannotReopen() async throws {
        let a = request(), b = request()
        let (lane, runner, starts) = try fixture([a, b])
        try await lane.submit(a); try await checkpoint(starts[0]); try await lane.submit(b)
        await runner.finish(a, result: failure(.recoveryRequired)); _ = try await terminal(lane, a)
        let entered = expectation(description: "explicit recovery suspended")
        let recovery = SchedulerRecoveryGate(entered)
        addTeardownBlock { await recovery.release() }
        let recovering = Task { try await lane.recoverAfterUserAction { await recovery.wait() } }
        try await checkpoint(entered)
        let state = await lane.state(); XCTAssertEqual(state, .recovering)
        await refuses(.resourceLimit) { try await lane.recoverAfterUserAction {} }
        recovering.cancel(); await recovery.release()
        await refuses(.cancelled) { try await bounded { try await recovering.value } }
        let blocked = await lane.state(); XCTAssertEqual(blocked, .recoveryRequired)
        await lane.cancel(b.operationID)
        let secondEntered = expectation(description: "second explicit recovery suspended")
        let secondGate = SchedulerRecoveryGate(secondEntered)
        addTeardownBlock { await secondGate.release() }
        let secondRecovery = Task { try await lane.recoverAfterUserAction { await secondGate.wait() } }
        try await checkpoint(secondEntered)
        let closed = await lane.close(); XCTAssertFalse(closed)
        await secondGate.release()
        await refuses(.cancelled) { try await bounded { try await secondRecovery.value } }
        let final = await lane.state(); XCTAssertEqual(final, .closed)
        await refuses(.cancelled) { try await lane.submit(request()) }
    }

    func testCloseCancelsAndDrainsIdempotentlyWithoutStartingQueuedWork() async throws {
        let a = request(), b = request(), cancellation = expectation(description: "close cancellation delivered")
        let (lane, runner, starts) = try fixture([a, b], cancellation: [a.operationID: cancellation])
        try await lane.submit(a); try await checkpoint(starts[0]); try await lane.submit(b)
        let closing = Task { await lane.close() }
        try await checkpoint(cancellation)
        let pending = try await terminal(lane, b); XCTAssertEqual(pending, failure(.cancelled))
        let held = await lane.snapshot(for: a.operationID); XCTAssertNil(held?.result)
        await runner.finish(a, result: failure(.cancelled))
        let drained = try await bounded { await closing.value }; XCTAssertTrue(drained)
        let again = await lane.close(); XCTAssertTrue(again)
        await refuses(.cancelled) { try await lane.submit(request()) }
        let trace = await runner.trace(); XCTAssertEqual(trace.ids, [a.operationID])
    }

    private func fixture(_ requests: [OperationRequest], inFlight: Int = 8, retained: Int = 128,
                         events: Int = 32, cancellation: [UUID: XCTestExpectation] = [:]) throws
        -> (OperationScheduler<SchedulerWitness>, SchedulerRunner, [XCTestExpectation]) {
        // Some requests must never start (refused/cancelled/retired). Register
        // only explicit waits, not an XCTestCase obligation to start every job.
        let starts = requests.map { XCTestExpectation(description: "start \($0.operationID)") }
        let runner = SchedulerRunner(starts: Dictionary(uniqueKeysWithValues: zip(requests.map(\.operationID), starts)),
                                     cancellation: cancellation)
        let lane = try OperationScheduler<SchedulerWitness>(maximumInFlight: inFlight, maximumRetained: retained,
                                                            maximumEvents: events) { request, reporter in
            try await runner.run(request, reporter)
        }
        addTeardownBlock { await runner.releaseAll(); _ = await lane.close() }
        return (lane, runner, starts)
    }

    private func request(key: UUID = UUID()) -> OperationRequest {
        OperationRequest(operationID: UUID(), sessionID: SessionID(rawValue: UUID()),
                         expectedRevisionID: RevisionID(rawValue: UUID()),
                         command: .extractPages(range: OrderedPageRange(pageIDs: [PageID(rawValue: UUID())])),
                         idempotencyKey: key)
    }
    private func readerRequest() -> OperationRequest {
        OperationRequest(operationID: UUID(), sessionID: SessionID(rawValue: UUID()),
            expectedRevisionID: RevisionID(rawValue: UUID()), command: .reader(command: .describe), idempotencyKey: UUID())
    }
    private func witness(_ request: OperationRequest) -> SchedulerWitness { SchedulerWitness(id: request.operationID) }
    private func failure(_ code: OperationErrorCode) -> Result<SchedulerWitness, OperationError> {
        .failure(OperationError(code: code))
    }
    private func terminals(_ snapshot: SchedulerSnapshot<SchedulerWitness>) -> Int {
        snapshot.events.filter { if case .terminal = $0.kind { return true }; return false }.count
    }
    private func terminal(_ lane: OperationScheduler<SchedulerWitness>, _ request: OperationRequest) async throws
        -> Result<SchedulerWitness, OperationError> {
        try await bounded { try await lane.value(for: request.operationID) }
    }
    private func checkpoint(_ expectation: XCTestExpectation) async throws {
        let status = await XCTWaiter.fulfillment(of: [expectation], timeout: 3)
        guard status == .completed else { XCTFail("Controlled checkpoint did not arrive"); throw SchedulerTestTimeout() }
    }
    private func bounded<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let finished = XCTestExpectation(description: "bounded result")
        let task = Task { defer { finished.fulfill() }; return try await body() }
        do { try await checkpoint(finished) }
        catch { task.cancel(); throw error }
        return try await task.value
    }
    private func refuses(_ code: OperationErrorCode, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("Expected stable refusal \(code)") }
        catch { XCTAssertEqual((error as? OperationError)?.code, code) }
    }
}

private nonisolated struct SchedulerWitness: Sendable, Equatable { let id: UUID }
private nonisolated struct SchedulerTestTimeout: Error {}
private nonisolated struct SchedulerPrivateFailure: Error { let detail = "synthetic private diagnostic" }

private actor SchedulerRunner {
    private let starts: [UUID: XCTestExpectation], cancellation: [UUID: XCTestExpectation]
    private var pending: [UUID: CheckedContinuation<SchedulerCompletion<SchedulerWitness>, any Error>] = [:]
    private var reporters: [UUID: SchedulerReporter] = [:]
    private var ids: [UUID] = [], active: Set<UUID> = []
    private var maximum = 0, recoveries = 0
    private var stopping = false
    init(starts: [UUID: XCTestExpectation], cancellation: [UUID: XCTestExpectation]) {
        self.starts = starts; self.cancellation = cancellation
    }
    func run(_ request: OperationRequest, _ reporter: SchedulerReporter) async throws -> SchedulerCompletion<SchedulerWitness> {
        if stopping { return SchedulerCompletion(result: .failure(OperationError(code: .cancelled)), drain: .drained) }
        let id = request.operationID, signal = cancellation[request.operationID]
        ids.append(id); active.insert(id); maximum = max(maximum, active.count); reporters[id] = reporter
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending[id] = continuation; starts[id]?.fulfill()
            }
        } onCancel: { signal?.fulfill() } // Deliberately hold cleanup until finish/releaseAll.
    }
    func reporter(_ request: OperationRequest) -> SchedulerReporter? { reporters[request.operationID] }
    func finish(_ request: OperationRequest, result: Result<SchedulerWitness, OperationError>? = nil,
                drain: SchedulerDrain = .drained) {
        let id = request.operationID
        let continuation = pending.removeValue(forKey: id); active.remove(id)
        continuation?.resume(returning: SchedulerCompletion(result: result ?? .success(SchedulerWitness(id: id)), drain: drain))
    }
    func throwUnknown(_ request: OperationRequest) {
        let continuation = pending.removeValue(forKey: request.operationID); active.remove(request.operationID)
        continuation?.resume(throwing: SchedulerPrivateFailure())
    }
    func recordRecovery() { recoveries += 1 }
    func trace() -> (ids: [UUID], maximum: Int, recoveries: Int) { (ids, maximum, recoveries) }
    func releaseAll() {
        stopping = true
        let values = Array(pending.values); pending.removeAll(); active.removeAll()
        for value in values { value.resume(returning: SchedulerCompletion(result: .failure(OperationError(code: .cancelled)), drain: .drained)) }
    }
}

private actor SchedulerRecoveryGate {
    private let entered: XCTestExpectation
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    init(_ entered: XCTestExpectation) { self.entered = entered }
    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation in self.continuation = continuation; entered.fulfill() }
    }
    func release() { released = true; let value = continuation; continuation = nil; value?.resume() }
}
