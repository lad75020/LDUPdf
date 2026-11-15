#if DEBUG
import CryptoKit
import Darwin
import Foundation
import Synchronization
import XCTest
@testable import LDUPdf

/// Source-only T012 RED. Calls the real client and its signed embedded worker.
/// The DEBUG native canary is transport evidence, never a PDF product result.
@MainActor final class SingleWorkerLifecycleTests: XCTestCase {
    func testSchedulerCancelledRPCDoesNotDispatchQueuedWorkBeforeExplicitNativeRecovery() async throws {
        let a = try await fixture(), b = try await fixture(), fresh = try await fixture()
        defer { a.remove(); b.remove(); fresh.remove() }
        let client = DocumentWorkerClient(); defer { client.close() }
        let lane = try OperationScheduler<DescriptorQualificationReply> { request, _ in
            let f = request.operationID == a.id ? a : (request.operationID == b.id ? b : fresh)
            do {
                let value = try await client.qualify(f.probe(f.id == a.id ? .beforeReply : .none),
                    sources: [f.source], stages: [f.stage])
                if let error = value.error { return SchedulerCompletion(result: .failure(error), drain: .recoveryRequired) }
                return SchedulerCompletion(result: .success(value), drain: .drained)
            } catch {
                return SchedulerCompletion(result: .failure((error as? OperationError) ?? OperationError(code: .verificationFailed)),
                    drain: .recoveryRequired)
            }
        }
        do {
            try await lane.submit(a.request.operation)
            _ = try await phase(client, a.id, .replyHeld)
            try await lane.submit(b.request.operation)
            await lane.cancel(a.id)
            let result = try await reply(Task { try await lane.value(for: a.id) })
            if case .failure(let error) = result { XCTAssertEqual(error.code, .cancelled) }
            else { XCTFail("Cancelled RPC became a scheduling success") }
            let state = await lane.state(); XCTAssertEqual(state, .recoveryRequired)
            let held = try client.qualificationSnapshot()
            XCTAssertEqual(held.submittedJobs, 1); XCTAssertEqual(held.ownedHandleCount, 2)
            do {
                try await lane.recoverAfterUserAction { try await client.recover() }
                XCTFail("Undrained native transfer admitted recovery")
            } catch let error as OperationError { XCTAssertEqual(error.code, .resourceLimit) }
            _ = try await control(client, a.id, .release)
            try await lateReplyDrained(client)
            try clean(client, submitted: 1)
            try await lane.recoverAfterUserAction { try await client.recover() }
            let retired = try await lane.value(for: b.id)
            if case .failure(let error) = retired { XCTAssertEqual(error.code, .recoveryRequired) }
            else { XCTFail("Pending request replayed after recovery") }
            let resultFresh = try await reply(Task { try await lane.perform(fresh.request.operation) })
            try success(try resultFresh.get(), fresh)
            try clean(client, submitted: 2)
            try await a.audit(stage: a.canary); try await b.audit(stage: Data())
            try await fresh.audit(stage: fresh.canary)
            let closed = await lane.close(); XCTAssertTrue(closed)
        } catch {
            _ = try? await control(client, a.id, .release)
            _ = try? await control(client, b.id, .release)
            _ = try? await control(client, fresh.id, .release)
            _ = await lane.close()
            throw error
        }
    }

    func testSchedulerQueuesActualSignedWorkerUntilPriorTransferDrains() async throws {
        let a = try await fixture(), b = try await fixture()
        defer { a.remove(); b.remove() }
        let client = DocumentWorkerClient(); defer { client.close() }
        // Qualification canaries prove scheduling/transport only, not a normal
        // PDF producer. Actual descriptor/native cleanup precedes .drained.
        let lane = try OperationScheduler<DescriptorQualificationReply> { request, reporter in
            let f = request.operationID == a.id ? a : b
            _ = await reporter.report(.phaseStarted(.worker))
            do {
                let value = try await client.qualify(f.probe(f.id == a.id ? .beforeReply : .none),
                    sources: [f.source], stages: [f.stage])
                if let error = value.error { return SchedulerCompletion(result: .failure(error), drain: .recoveryRequired) }
                return SchedulerCompletion(result: .success(value), drain: .drained)
            } catch {
                return SchedulerCompletion(result: .failure((error as? OperationError) ?? OperationError(code: .verificationFailed)),
                    drain: .recoveryRequired)
            }
        }
        do {
            try await lane.submit(a.request.operation)
            _ = try await phase(client, a.id, .replyHeld)
            try await lane.submit(b.request.operation)
            let held = try client.qualificationSnapshot()
            XCTAssertEqual(held.submittedJobs, 1)
            XCTAssertEqual(held.ownedHandleCount, 2)
            let queued = await lane.snapshot(for: b.id)
            XCTAssertNil(queued?.result)
            XCTAssertEqual(queued?.events.count, 1)
            _ = try await control(client, a.id, .release)
            let first = try await reply(Task { try await lane.value(for: a.id) })
            let second = try await reply(Task { try await lane.value(for: b.id) })
            try success(try first.get(), a)
            try success(try second.get(), b)
            try clean(client, submitted: 2)
            try await a.audit(stage: a.canary); try await b.audit(stage: b.canary)
            let state = await lane.state(); XCTAssertEqual(state, .ready)
            let closed = await lane.close(); XCTAssertTrue(closed)
        } catch {
            _ = try? await control(client, a.id, .release)
            _ = try? await control(client, b.id, .release)
            _ = await lane.close()
            throw error
        }
    }

    func testRoundTripKeepsOwnedDuplicatesAfterBorrowedOriginalsClose() async throws {
        let f = try await fixture(); defer { f.remove() }
        let client = DocumentWorkerClient(); defer { client.close() }
        let work = start(client, f, .afterSourceRead); defer { work.cancel() }
        do {
            let read = try await phase(client, f.id, .sourceRead)
            XCTAssertEqual(read.sources.first?.before, f.identity)
            XCTAssertEqual(read.sources.first?.byteCount, Int64(f.bytes.count))
            let held = try client.qualificationSnapshot()
            XCTAssertEqual(held.ownedHandleCount, 2)
            XCTAssertEqual(held.closedHandleCount, 0)
            try f.closeOriginals() // Only the fixture's two originals.
            _ = try await control(client, f.id, .release)
            try success(try await reply(work), f)
            try clean(client, submitted: 1)
            try await f.audit(stage: f.canary, borrowedOpen: false)
        } catch { await drain(work, client, f); throw error }
    }

    func testSecondRequestIsBusyBeforeDuplicationOrSubmission() async throws {
        let a = try await fixture(), b = try await fixture()
        defer { a.remove(); b.remove() }
        let client = DocumentWorkerClient(); defer { client.close() }
        let first = start(client, a, .afterNativeRender); defer { first.cancel() }
        var second: Task<DescriptorQualificationReply, any Error>?
        do {
            let entered = try await phase(client, a.id, .nativeRendered)
            XCTAssertTrue(entered.nativeCheckpointReached)
            XCTAssertEqual(entered.nativeEntryCount, 1)
            let before = try client.qualificationSnapshot()
            let attempt = start(client, b, .afterSourceRead); second = attempt
            do { try await refusal(attempt, .resourceLimit, seconds: 1) }
            catch { try unchanged(client, before); throw error }
            try unchanged(client, before)
            let unsubmitted = try await control(client, b.id, .observe)
            XCTAssertNil(unsubmitted.observation) // No second native entry exists.
            _ = try await control(client, a.id, .release)
            try success(try await reply(first), a)
            try clean(client, submitted: 1)
            try await a.audit(stage: a.canary); try await b.audit(stage: Data())
        } catch {
            if let second { await drain(second, client, b) }
            await drain(first, client, a); throw error
        }
    }

    func testSecondFacadeIsAlsoBusyBeforeDuplicationOrSubmission() async throws {
        let a = try await fixture(), b = try await fixture()
        defer { a.remove(); b.remove() }
        let firstClient = DocumentWorkerClient(), otherClient = DocumentWorkerClient()
        defer { firstClient.close(); otherClient.close() }
        let first = start(firstClient, a, .afterNativeRender); defer { first.cancel() }
        var second: Task<DescriptorQualificationReply, any Error>?
        do {
            let entered = try await phase(firstClient, a.id, .nativeRendered)
            XCTAssertTrue(entered.nativeCheckpointReached)
            let before = try otherClient.qualificationSnapshot()
            let attempt = start(otherClient, b, .afterSourceRead); second = attempt
            // The old two-slot candidate may queue this instead. A harness
            // deadline is a failure, never evidence of the required busy result.
            do { try await refusal(attempt, .resourceLimit, seconds: 1) }
            catch {
                // These real counters expose the old second submission even
                // when that operation queues and cannot reply before the bound.
                try unchanged(otherClient, before)
                throw error
            }
            try unchanged(otherClient, before)
            let unsubmitted = try await control(otherClient, b.id, .observe)
            XCTAssertNil(unsubmitted.observation)
            _ = try await control(firstClient, a.id, .release)
            try success(try await reply(first), a)
            try clean(firstClient, submitted: 1); try clean(otherClient, submitted: 0)
            try await a.audit(stage: a.canary); try await b.audit(stage: Data())
        } catch {
            if let second { await drain(second, otherClient, b) }
            await drain(first, firstClient, a); throw error
        }
    }

    func testCooperativeCancelBalancesNativeAndDescriptorCleanupWithoutPublication() async throws {
        let f = try await fixture(); defer { f.remove() }
        let client = DocumentWorkerClient(); defer { client.close() }
        let work = start(client, f, .afterNativeRender); defer { work.cancel() }
        do {
            let entered = try await phase(client, f.id, .nativeRendered)
            XCTAssertTrue(entered.nativeCheckpointReached)
            _ = try await control(client, f.id, .cancel)
            let cancelled = try await reply(work)
            XCTAssertEqual(cancelled.operationID, f.id)
            XCTAssertEqual(cancelled.error?.code, .cancelled)
            let o = try XCTUnwrap(cancelled.observation)
            XCTAssertEqual(o.nativeEntryCount, 1)
            XCTAssertEqual(o.nativeLifecycleBalanced, true)
            XCTAssertNil(o.stage)
            XCTAssertEqual(o.receivedHandleCount, 2); XCTAssertEqual(o.closedHandleCount, 2)
            XCTAssertEqual(o.closePassCount, 1)
            try clean(client, submitted: 1)
            try await f.audit(stage: Data())
        } catch { await drain(work, client, f); throw error }
    }

    func testWorkerInvalidationRequiresRecoveryAndRefusesFreshDispatch() async throws {
        let failed = try await fixture(), next = try await fixture()
        defer { failed.remove(); next.remove() }
        let client = DocumentWorkerClient(timeout: .seconds(5)); defer { client.close() }
        let work = start(client, failed, .beforeReply); defer { work.cancel() }
        var attempted: Task<DescriptorQualificationReply, any Error>?
        do {
            // Receiver cleanup is already complete; the real client deadline
            // invalidates its owned connection. No PID signal/elapsed-death claim.
            _ = try await phase(client, failed.id, .replyHeld)
            try await refusal(work, .workerCrashed, seconds: 8)
            try clean(client, submitted: 1)
            let before = try client.qualificationSnapshot()
            let attempt = start(client, next, .afterSourceRead); attempted = attempt
            do { try await refusal(attempt, .recoveryRequired, seconds: 1) }
            catch { try unchanged(client, before); throw error }
            try unchanged(client, before) // No implicit restart, duplication or replay.
            try await failed.audit(stage: failed.canary); try await next.audit(stage: Data())
        } catch {
            if let attempted { await drain(attempted, client, next) }
            await drain(work, client, failed); throw error
        }
    }

    func testExplicitRecoveryAllowsOnlyNewUserRequestedOperationID() async throws {
        let failed = try await fixture(), next = try await fixture()
        defer { failed.remove(); next.remove() }
        let client = DocumentWorkerClient(timeout: .seconds(5)); defer { client.close() }
        let old = start(client, failed, .beforeReply); defer { old.cancel() }
        var fresh: Task<DescriptorQualificationReply, any Error>?
        do {
            _ = try await phase(client, failed.id, .replyHeld)
            try await refusal(old, .workerCrashed, seconds: 8)
            let before = try client.qualificationSnapshot()
            // Deliberate interface-stub RED until GREEN implements user recovery.
            // The async method has no transport today; no request is replayed here.
            try await reply(Task { @MainActor in try await client.recover() })
            try unchanged(client, before)
            XCTAssertNotEqual(next.id, failed.id)
            let requested = start(client, next, .afterSourceRead); fresh = requested
            _ = try await phase(client, next.id, .sourceRead)
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before.submittedJobs + 1)
            _ = try await control(client, next.id, .release)
            try success(try await reply(requested), next)
            try clean(client, submitted: 2)
            try await failed.audit(stage: failed.canary); try await next.audit(stage: next.canary)
        } catch {
            if let fresh { await drain(fresh, client, next) }
            await drain(old, client, failed); throw error
        }
    }

    func testDelayedCancelledReplyDrainsOnceAndCannotRetireNextOperation() async throws {
        let oldFixture = try await fixture(), next = try await fixture()
        defer { oldFixture.remove(); next.remove() }
        let client = DocumentWorkerClient(); defer { client.close() }
        let old = start(client, oldFixture, .beforeReply); defer { old.cancel() }
        var current: Task<DescriptorQualificationReply, any Error>?
        do {
            let held = try await phase(client, oldFixture.id, .replyHeld)
            XCTAssertEqual(held.closePassCount, 1); XCTAssertEqual(held.closedHandleCount, 2)
            old.cancel()
            try await refusal(old, .cancelled)
            XCTAssertEqual(try client.qualificationSnapshot().ownedHandleCount, 2)
            let awaiting = try client.qualificationSnapshot()
            let premature = start(client, next, .afterSourceRead); current = premature
            do { try await refusal(premature, .resourceLimit, seconds: 1) }
            catch { try unchanged(client, awaiting); throw error }
            try unchanged(client, awaiting)
            // Actual held receiver callback, delivered after caller cancellation.
            _ = try await control(client, oldFixture.id, .release)
            try await lateReplyDrained(client)
            try clean(client, submitted: 1)
            let work = start(client, next, .afterSourceRead); current = work
            _ = try await phase(client, next.id, .sourceRead)
            let running = try client.qualificationSnapshot()
            XCTAssertEqual(running.terminalResumptions, 1)
            XCTAssertEqual(running.ownedHandleCount, 2)
            XCTAssertEqual(running.closedHandleCount, 2)
            let stale = try await control(client, oldFixture.id, .release)
            XCTAssertNil(stale.observation) // Old ID cannot release the current hold.
            let stillHeld = try await phase(client, next.id, .sourceRead)
            XCTAssertEqual(stillHeld.nativeEntryCount, 0)
            try unchanged(client, running)
            _ = try await control(client, next.id, .release)
            try success(try await reply(work), next)
            try clean(client, submitted: 2)
            XCTAssertEqual(try client.qualificationSnapshot().ignoredLateReplies, 1)
            try await oldFixture.audit(stage: oldFixture.canary); try await next.audit(stage: next.canary)
        } catch {
            if let current { await drain(current, client, next) }
            await drain(old, client, oldFixture); throw error
        }
    }

    private func fixture() async throws -> SingleWorkerFixture {
        try await Task.detached { try SingleWorkerFixture() }.value
    }
    private func start(_ client: DocumentWorkerClient, _ f: SingleWorkerFixture,
                       _ checkpoint: DescriptorQualificationCheckpoint) -> Task<DescriptorQualificationReply, any Error> {
        Task { @MainActor in
            try Task.checkCancellation()
            return try await client.qualify(f.probe(checkpoint), sources: [f.source], stages: [f.stage])
        }
    }
    // Reuse the existing mutex reply gate only to bound the test's await. It
    // supplies no observation/transport result and never waits on a child scope.
    private func reply<Value: Sendable>(_ work: Task<Value, any Error>, seconds: TimeInterval = 6)
        async throws -> Value {
        do {
            return try await withCheckedThrowingContinuation { continuation in
                let gate = E1ReplyGate<Value>(continuation)
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                    gate.finish(.failure(SingleWorkerWaitExpired.rpc))
                }
                Task { @MainActor in gate.finish(await work.result) }
            }
        } catch { work.cancel(); throw error }
    }
    private func control(_ client: DocumentWorkerClient, _ id: UUID, _ action: DescriptorQualificationAction)
        async throws -> DescriptorQualificationReply {
        try await reply(Task { @MainActor in try await client.control(id, action: action) }, seconds: 1)
    }
    private func phase(_ client: DocumentWorkerClient, _ id: UUID, _ expected: DescriptorQualificationPhase)
        async throws -> DescriptorQualificationObservation {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        repeat {
            let value = try await control(client, id, .observe)
            if let error = value.error { throw error }
            if let o = value.observation, o.phase == expected {
                XCTAssertEqual(value.operationID, id)
                XCTAssertGreaterThan(o.processID, 0); XCTAssertNotEqual(o.processID, getpid())
                XCTAssertFalse(o.isMainThread)
                return o
            }
            await Task.yield() // Ordering comes solely from the real checkpoint.
        } while ContinuousClock.now < deadline
        throw SingleWorkerWaitExpired.checkpoint
    }
    private func refusal(_ work: Task<DescriptorQualificationReply, any Error>, _ code: OperationErrorCode,
                         seconds: TimeInterval = 6) async throws {
        do {
            let value = try await reply(work, seconds: seconds)
            XCTFail("Client returned a reply instead of refusing with \(code): \(String(describing: value.error))")
            throw SingleWorkerWaitExpired.unexpectedReply
        } catch let error as OperationError {
            XCTAssertEqual(error.code, code)
            guard error.code == code else { throw error }
        } // Harness expiry is thrown, never counted as a behavioral RED result.
    }
    private func success(_ value: DescriptorQualificationReply, _ f: SingleWorkerFixture) throws {
        XCTAssertEqual(value.schemaVersion, 1); XCTAssertEqual(value.operationID, f.id)
        XCTAssertNil(value.error)
        let o = try XCTUnwrap(value.observation)
        XCTAssertEqual(o.phase, .finished); XCTAssertFalse(o.isMainThread)
        XCTAssertGreaterThan(o.processID, 0); XCTAssertNotEqual(o.processID, getpid())
        XCTAssertEqual(o.sources.first?.before, f.identity); XCTAssertEqual(o.sources.first?.after, f.identity)
        XCTAssertEqual(o.sources.first?.byteCount, Int64(f.bytes.count))
        XCTAssertEqual(o.nativeEntryCount, 1); XCTAssertEqual(o.nativeLifecycleBalanced, true)
        XCTAssertEqual(o.maximumActiveNativeJobs, 1); XCTAssertEqual(o.maximumRasterPages, 1)
        XCTAssertEqual(o.receivedHandleCount, 2); XCTAssertEqual(o.closedHandleCount, 2)
        XCTAssertEqual(o.closePassCount, 1)
        XCTAssertEqual(o.stage, WorkerStageReceipt(contentHash: SingleWorkerFixture.hash(f.canary), byteCount: Int64(f.canary.count)))
    }
    private func clean(_ client: DocumentWorkerClient, submitted: Int) throws {
        let o = try client.qualificationSnapshot()
        XCTAssertEqual(o.submittedJobs, submitted); XCTAssertEqual(o.terminalResumptions, submitted)
        XCTAssertEqual(o.ownedHandleCount, 0); XCTAssertEqual(o.closeFailureCount, 0)
        XCTAssertEqual(o.duplicatedHandleCount, submitted * 2); XCTAssertEqual(o.closedHandleCount, submitted * 2)
    }
    private func unchanged(_ client: DocumentWorkerClient, _ before: DocumentWorkerClientObservation) throws {
        let o = try client.qualificationSnapshot()
        XCTAssertEqual(o.submittedJobs, before.submittedJobs)
        XCTAssertEqual(o.terminalResumptions, before.terminalResumptions)
        XCTAssertEqual(o.duplicatedHandleCount, before.duplicatedHandleCount)
        XCTAssertEqual(o.closedHandleCount, before.closedHandleCount)
        XCTAssertEqual(o.ownedHandleCount, before.ownedHandleCount)
        XCTAssertEqual(o.ignoredLateReplies, before.ignoredLateReplies)
        XCTAssertEqual(o.closeFailureCount, before.closeFailureCount)
    }
    private func lateReplyDrained(_ client: DocumentWorkerClient) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        repeat {
            let o = try client.qualificationSnapshot()
            if o.ownedHandleCount == 0, o.ignoredLateReplies == 1 { return }
            await Task.yield()
        } while ContinuousClock.now < deadline
        throw SingleWorkerWaitExpired.drain
    }
    private func drain(_ work: Task<DescriptorQualificationReply, any Error>, _ client: DocumentWorkerClient, _ f: SingleWorkerFixture) async {
        let id = f.id
        // Controls precede caller cancellation, preserving a route to a reachable
        // old helper's cooperative holds. No test-side process termination.
        _ = try? await control(client, id, .cancel)
        _ = try? await control(client, id, .release)
        work.cancel()
        do { _ = try await reply(work, seconds: 4) }
        catch is SingleWorkerWaitExpired { XCTFail("The owned task did not reach a terminal result within the drain bound") }
        catch { /* A terminal client/transport error still drains the task. */ }
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        repeat {
            if let o = try? client.qualificationSnapshot(), o.ownedHandleCount == 0 {
                do { try await f.audit() } catch { XCTFail("Fixture readback failed during drain: \(error)") }
                return
            }
            _ = try? await control(client, id, .release)
            await Task.yield()
        } while ContinuousClock.now < deadline
        client.close()
        XCTFail("Owned client duplicates did not drain within the cleanup bound")
        do { try await f.audit() } catch { XCTFail("Fixture readback failed during drain: \(error)") }
    }
}

private nonisolated enum SingleWorkerWaitExpired: Error { case rpc, checkpoint, drain, unexpectedReply }

/// Only synthetic files and actual fstat/hash observations. No grant-store,
/// publication or broker fixture. Blocking fixture creation/readback is detached.
private nonisolated final class SingleWorkerFixture: Sendable {
    let root: URL, sourceURL: URL, stageURL: URL, finalURL: URL
    let bytes: Data, source: FileHandle, stage: FileHandle
    let identity: SourceIdentity, request: WorkerTransportRequest
    private let owned: Mutex<[FileHandle]>
    var id: UUID { request.operation.operationID }
    var canary: Data { Data("LDUPdf T012 descriptor transport only\n".utf8) + Data(SHA256.hash(data: bytes)) }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LDUPdf-SingleWorker-" + UUID().uuidString, isDirectory: true)
        sourceURL = root.appendingPathComponent("source.pdf")
        stageURL = root.appendingPathComponent("stage.bin")
        finalURL = root.appendingPathComponent("never-published.pdf")
        bytes = E1SyntheticPDF.make()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try bytes.write(to: sourceURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sourceURL.path)
            let read = try Self.open(sourceURL, O_RDONLY)
            do {
                let write = try Self.open(stageURL, O_WRONLY | O_CREAT | O_EXCL)
                do {
                    identity = SourceIdentity(resourceIdentifier: try Self.identity(read), contentHash: Self.hash(bytes))
                    request = T012Values.request(identity: identity, byteCount: Int64(bytes.count), stageIdentity: try Self.identity(write))
                    source = read; stage = write; owned = Mutex([read, write])
                } catch { try? write.close(); throw error }
            } catch { try? read.close(); throw error }
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    func probe(_ checkpoint: DescriptorQualificationCheckpoint) -> DescriptorQualificationRequest {
        DescriptorQualificationRequest(transport: request, checkpoint: checkpoint)
    }
    func closeOriginals() throws {
        // Take ownership once before close; never retry a failed/reused FD.
        let handles = owned.withLock { value in let result = value; value.removeAll(); return result }
        var firstError: (any Error)?
        for handle in handles { do { try handle.close() } catch { if firstError == nil { firstError = error } } }
        if let firstError { throw firstError }
    }
    @MainActor func audit(stage expected: Data? = nil, borrowedOpen: Bool? = nil) async throws {
        let (sourceBytes, stageBytes, published) = try await Task.detached { [self] in
            (try Data(contentsOf: sourceURL), try Data(contentsOf: stageURL),
             FileManager.default.fileExists(atPath: finalURL.path))
        }.value
        XCTAssertEqual(sourceBytes, bytes); XCTAssertEqual(Self.hash(sourceBytes), identity.contentHash)
        if let expected { XCTAssertEqual(stageBytes, expected) }
        XCTAssertFalse(published)
        if borrowedOpen ?? owned.withLock({ !$0.isEmpty }) {
            XCTAssertNotEqual(fcntl(source.fileDescriptor, F_GETFD), -1)
            XCTAssertNotEqual(fcntl(stage.fileDescriptor, F_GETFD), -1)
            XCTAssertEqual(try Self.identity(source), identity.resourceIdentifier)
        }
    }
    func remove() { try? closeOriginals(); try? FileManager.default.removeItem(at: root) }
    private static func open(_ url: URL, _ flags: Int32) throws -> FileHandle {
        let fd = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, flags | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    private static func identity(_ handle: FileHandle) throws -> Data {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return Data([UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino)].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
#endif
