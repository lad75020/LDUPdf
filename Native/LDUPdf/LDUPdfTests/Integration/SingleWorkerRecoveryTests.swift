#if DEBUG
import CryptoKit
import Darwin
import Foundation
import Synchronization
import XCTest
@testable import LDUPdf

/// Source-only, UNRUN. Real signed XPC and private synthetic files only.
@MainActor final class SingleWorkerRecoveryTests: XCTestCase {
    func testSignedStatusReportsActualNativeBusyThenIdle() async throws {
        let peer = E1QualificationClient(), wire = RecoveryStatusWire()
        defer { peer.close(); wire.close() }
        let id = UUID().uuidString
        try await peer.prepare(id)
        let armed = try await peer.armCheckpoint(id); XCTAssertTrue(armed)
        let work = Task { @MainActor in try await peer.run(E1SyntheticPDF.make(), id: id) }
        do {
            try await peer.waitForCheckpoint(id)
            let busy = try await wire.status()
            XCTAssertFalse(busy.idle)
            let pid = try await peer.pid()
            XCTAssertEqual(wire.processID, pid); XCTAssertGreaterThan(pid, 0); XCTAssertNotEqual(pid, getpid())
            let cancelled = try await peer.cancel(id); XCTAssertTrue(cancelled)
            do { _ = try await bounded(work); XCTFail("Cancelled native work returned output") }
            catch { XCTAssertEqual(error as? E1Error, .cancelled); if error as? E1Error != .cancelled { throw error } }
            // run's actual terminal callback follows end/release of the reservation.
            let idle = try await wire.status()
            XCTAssertTrue(idle.idle) // RED safe-refusal selector fails here; busy alone proves no fix.
            XCTAssertEqual(wire.processID, pid)
            record("signed status busy -> native cancel/cleanup -> idle; service PID \(pid)")
        } catch {
            _ = try? await peer.cancel(id)
            _ = try? await bounded(work, seconds: 18)
            throw error
        }
    }

    func testUnknownNativeLossRefusesBusyThenExplicitlyRecoversSignedReplacementWithoutReplay() async throws {
        let f = try await fixture(), next = try await fixture()
        defer { f.remove(); next.remove() }
        let client = DocumentWorkerClient(timeout: .seconds(5)), other = DocumentWorkerClient()
        let peer = E1QualificationClient(); defer { client.close(); other.close(); peer.close() }
        let original = try await peer.pid()
        XCTAssertGreaterThan(original, 0); XCTAssertNotEqual(original, getpid())
        let work = start(client, f, .uncooperativeAfterNativeRender)
        var retired = false
        var fresh: Task<DescriptorQualificationReply, any Error>?
        do {
            let entered = try await phase(client, f.id, .nativeRendered)
            XCTAssertEqual(entered.processID, original); XCTAssertTrue(entered.nativeCheckpointReached)
            XCTAssertEqual(entered.nativeEntryCount, 1); XCTAssertEqual(entered.activeNativeJobs, 1)
            try await refusal(work, .workerCrashed, seconds: 8)
            try await drained(client, submissions: 1)
            let before = try client.qualificationSnapshot()
            try await refusal(start(other, next, .none), .recoveryRequired)
            try unchanged(client, before)
            XCTAssertEqual(client.recoveryQueryCountForQualification(), 0) // No automatic probe.
            do { try await client.recover(); XCTFail("Signed busy service permitted recovery") }
            catch { XCTAssertEqual((error as? OperationError)?.code, .recoveryRequired) }
            XCTAssertEqual(client.recoveryQueryCountForQualification(), 1)
            try unchanged(client, before)
            // The uncooperative job is still in actual C++; only its authenticated
            // DEBUG service selector terminates it. No OS PID signal or death guess.
            peer.terminate(); retired = true
            try await requireTerminatedChannel(peer, originalPID: original)
            let replacement = E1QualificationClient(); defer { replacement.close() }
            let replacementPID = try await bounded(Task { @MainActor in try await replacement.pid() }, seconds: 18)
            XCTAssertGreaterThan(replacementPID, 0); XCTAssertNotEqual(replacementPID, original)
            XCTAssertNotEqual(replacementPID, getpid())
            try await refusal(start(other, next, .none), .recoveryRequired)
            XCTAssertEqual(client.recoveryQueryCountForQualification(), 1)
            // Recovery can be requested by a live facade after the failed one closes.
            client.close()
            do { try await client.recover(); XCTFail("Stopped facade recovered") }
            catch { XCTAssertEqual((error as? OperationError)?.code, .workerCrashed) }
            try await bounded(Task { @MainActor in try await other.recover() }, seconds: 18)
            XCTAssertEqual(client.recoveryQueryCountForQualification(), 2)
            try unchanged(client, before)
            try await refusal(start(other, f, .none), .recoveryRequired) // Old ID remains fenced.
            XCTAssertEqual(try other.qualificationSnapshot().submittedJobs, 0)
            let requested = start(other, next, .afterSourceRead); fresh = requested
            let held = try await phase(other, next.id, .sourceRead)
            XCTAssertEqual(held.processID, replacementPID)
            let running = try other.qualificationSnapshot()
            let stale = try await other.control(f.id, action: .release)
            XCTAssertNil(stale.observation); try unchanged(other, running)
            _ = try await other.control(next.id, action: .release)
            try success(try await bounded(requested), next, pid: replacementPID)
            try await drained(other, submissions: 1)
            try await f.audit(stage: Data()); try await next.audit(stage: next.canary)
            record("unknown native loss; busy refused; signed service PID \(original) -> \(replacementPID); explicit recovery; new ID only")
        } catch {
            if !retired { peer.terminate(); _ = try? await bounded(Task { @MainActor in try await peer.pid() }) }
            if let fresh { await drain(fresh, other, next) }
            await drain(work, client, f)
            // No static reset: RED may retain its genuine recovery latch and
            // prevent later client cases from reaching their preconditions.
            _ = try? await other.recover()
            throw error
        }
    }

    func testLateRealCleanControlRepairsFinalDrainWithoutProbeOrSecondTerminal() async throws {
        let f = try await fixture(), next = try await fixture()
        defer { f.remove(); next.remove() }
        let client = DocumentWorkerClient(timeout: .seconds(5)), stopped = DocumentWorkerClient()
        defer { client.releaseControlReplyForQualification(f.id); client.close(); stopped.close() }
        let work = start(client, f, .beforeReply)
        var control: Task<DescriptorQualificationReply, any Error>?
        var fresh: Task<DescriptorQualificationReply, any Error>?
        do {
            let admissionUntil = ContinuousClock.now.advanced(by: .seconds(2))
            while try client.qualificationSnapshot().submittedJobs == 0, ContinuousClock.now < admissionUntil { await Task.yield() }
            guard try client.qualificationSnapshot().submittedJobs == 1 else { throw RecoveryWait.checkpoint }
            // Hold each next actual RPC reply before client decode. Release only
            // pre-clean phases; the first real clean observation stays held.
            var clean: DescriptorQualificationObservation?
            let until = ContinuousClock.now.advanced(by: .seconds(4))
            repeat {
                try client.holdNextControlReplyForQualification(f.id)
                let reply = Task { @MainActor in try await client.control(f.id, action: .observe) }; control = reply
                while client.heldControlReplyForQualification(f.id) == nil, ContinuousClock.now < until { await Task.yield() }
                guard let data = client.heldControlReplyForQualification(f.id) else { throw RecoveryWait.checkpoint }
                let real = try WorkerTransportCodec.decode(DescriptorQualificationReply.self, data)
                if let o = real.observation, o.phase == .replyHeld {
                    XCTAssertNil(real.error); XCTAssertEqual(real.operationID, f.id)
                    XCTAssertEqual(try client.qualificationSnapshot().activeWorkerProcessIDs, [o.processID])
                    clean = o; break
                }
                client.releaseControlReplyForQualification(f.id)
                _ = try await bounded(reply)
            } while ContinuousClock.now < until
            let held = try XCTUnwrap(clean), reply = try XCTUnwrap(control)
            XCTAssertEqual(held.closePassCount, 1); XCTAssertEqual(held.closedHandleCount, 2)
            XCTAssertEqual(held.activeNativeJobs, 0); XCTAssertEqual(held.nativeLifecycleBalanced, true)
            try await refusal(work, .workerCrashed, seconds: 8)
            // The operation deadline invalidated and drained local duplicates;
            // the real RPC already returned, cancelling its own 3s deadline.
            try await localDuplicatesDrained(client)
            let before = try client.qualificationSnapshot()
            XCTAssertEqual(before.terminalResumptions, 1); XCTAssertEqual(before.activeConnectionCount, 1)
            do { try await client.recover(); XCTFail("Recovered while actual control reply was held") }
            catch { XCTAssertEqual((error as? OperationError)?.code, .recoveryRequired) }
            XCTAssertEqual(client.recoveryQueryCountForQualification(), 0)
            stopped.close()
            do { try await stopped.recover(); XCTFail("Stopped facade recovered") }
            catch { XCTAssertEqual((error as? OperationError)?.code, .workerCrashed) }
            client.releaseControlReplyForQualification(f.id)
            let actual = try await bounded(reply)
            XCTAssertEqual(actual.operationID, f.id); XCTAssertEqual(actual.observation, held)
            try await drained(client, submissions: 1)
            try await bounded(Task { @MainActor in try await client.recover() }, seconds: 18)
            // A status query would hide the stale recoverySafe bug; demand the
            // known-clean fast path from the validated final control response.
            XCTAssertEqual(client.recoveryQueryCountForQualification(), 0)
            try unchanged(client, before)
            let requested = start(client, next, .afterSourceRead); fresh = requested
            let nextHeld = try await phase(client, next.id, .sourceRead)
            let running = try client.qualificationSnapshot()
            let stale = try await client.control(f.id, action: .release)
            XCTAssertNil(stale.observation); try unchanged(client, running)
            _ = try await client.control(next.id, action: .release)
            try success(try await bounded(requested), next, pid: nextHeld.processID)
            try await drained(client, submissions: 2)
            try await f.audit(stage: f.canary); try await next.audit(stage: next.canary)
        } catch {
            client.releaseControlReplyForQualification(f.id)
            if let control { _ = try? await bounded(control) }
            if let fresh { await drain(fresh, client, next) }
            await drain(work, client, f)
            _ = try? await client.recover()
            throw error
        }
    }

    /// terminate() enqueues a one-way XPC message, not a synchronous death ACK.
    /// A previously queued PID reply is legal; only actual channel failure proves
    /// termination. Never substitute elapsed time or a new PID for that witness.
    private func requireTerminatedChannel(_ peer: E1QualificationClient, originalPID: Int32) async throws {
        let until = ContinuousClock.now.advanced(by: .seconds(6))
        repeat {
            do {
                let observed = try await bounded(Task { @MainActor in try await peer.pid() })
                XCTAssertEqual(observed, originalPID)
                guard observed == originalPID else { throw RecoveryWait.unexpected }
            } catch let error as E1Error {
                guard error == .workerCrashed else { throw error }
                return
            }
            await Task.yield()
        } while ContinuousClock.now < until
        XCTFail("Signed channel never acknowledged termination within the bounded observation window")
        throw RecoveryWait.rpc
    }

    private func fixture() async throws -> RecoveryFixture { try await Task.detached { try RecoveryFixture() }.value }
    private func start(_ client: DocumentWorkerClient, _ f: RecoveryFixture,
                       _ checkpoint: DescriptorQualificationCheckpoint) -> Task<DescriptorQualificationReply, any Error> {
        Task { @MainActor in
            try Task.checkCancellation()
            return try await client.qualify(f.probe(checkpoint), sources: [f.source], stages: [f.stage])
        }
    }
    private func bounded<Value: Sendable>(_ work: Task<Value, any Error>, seconds: TimeInterval = 6) async throws -> Value {
        do {
            return try await withCheckedThrowingContinuation { continuation in
                let gate = E1ReplyGate<Value>(continuation)
                DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { gate.finish(.failure(RecoveryWait.rpc)) }
                Task { @MainActor in gate.finish(await work.result) }
            }
        } catch { work.cancel(); throw error }
    }
    private func refusal(_ work: Task<DescriptorQualificationReply, any Error>, _ code: OperationErrorCode,
                         seconds: TimeInterval = 6) async throws {
        do { _ = try await bounded(work, seconds: seconds); XCTFail("Expected client refusal \(code)"); throw RecoveryWait.unexpected }
        catch let error as OperationError { XCTAssertEqual(error.code, code); if error.code != code { throw error } }
    }
    private func phase(_ client: DocumentWorkerClient, _ id: UUID, _ expected: DescriptorQualificationPhase)
        async throws -> DescriptorQualificationObservation {
        let until = ContinuousClock.now.advanced(by: .seconds(4))
        repeat {
            let reply = try await bounded(Task { @MainActor in try await client.control(id, action: .observe) })
            if let error = reply.error { throw error }
            if let o = reply.observation, o.phase == expected {
                XCTAssertEqual(reply.operationID, id); XCTAssertGreaterThan(o.processID, 0); XCTAssertNotEqual(o.processID, getpid())
                XCTAssertEqual(try client.qualificationSnapshot().activeWorkerProcessIDs, [o.processID])
                return o
            }
            await Task.yield()
        } while ContinuousClock.now < until
        throw RecoveryWait.checkpoint
    }
    private func localDuplicatesDrained(_ client: DocumentWorkerClient) async throws {
        let until = ContinuousClock.now.advanced(by: .seconds(4))
        repeat {
            if try client.qualificationSnapshot().ownedHandleCount == 0 { return }
            await Task.yield()
        } while ContinuousClock.now < until
        throw RecoveryWait.drain
    }
    private func drained(_ client: DocumentWorkerClient, submissions: Int) async throws {
        try await localDuplicatesDrained(client)
        let o = try client.qualificationSnapshot()
        XCTAssertEqual(o.activeConnectionCount, 0); XCTAssertEqual(o.submittedJobs, submissions)
        XCTAssertEqual(o.terminalResumptions, submissions); XCTAssertEqual(o.closeFailureCount, 0)
        XCTAssertEqual(o.duplicatedHandleCount, submissions * 2); XCTAssertEqual(o.closedHandleCount, submissions * 2)
    }
    private func unchanged(_ client: DocumentWorkerClient, _ before: DocumentWorkerClientObservation) throws {
        let o = try client.qualificationSnapshot()
        XCTAssertEqual(o.submittedJobs, before.submittedJobs); XCTAssertEqual(o.terminalResumptions, before.terminalResumptions)
        XCTAssertEqual(o.duplicatedHandleCount, before.duplicatedHandleCount); XCTAssertEqual(o.closedHandleCount, before.closedHandleCount)
        XCTAssertEqual(o.ownedHandleCount, before.ownedHandleCount); XCTAssertEqual(o.closeFailureCount, before.closeFailureCount)
        XCTAssertEqual(o.ignoredLateReplies, before.ignoredLateReplies)
    }
    private func success(_ value: DescriptorQualificationReply, _ f: RecoveryFixture, pid: Int32) throws {
        XCTAssertNil(value.error); XCTAssertEqual(value.operationID, f.id)
        let o = try XCTUnwrap(value.observation)
        XCTAssertEqual(o.processID, pid); XCTAssertEqual(o.phase, .finished); XCTAssertFalse(o.isMainThread)
        XCTAssertEqual(o.nativeEntryCount, 1); XCTAssertEqual(o.nativeLifecycleBalanced, true)
        XCTAssertEqual(o.closePassCount, 1); XCTAssertEqual(o.receivedHandleCount, 2); XCTAssertEqual(o.closedHandleCount, 2)
        XCTAssertEqual(o.sources.first?.before, f.identity); XCTAssertEqual(o.sources.first?.after, f.identity)
        XCTAssertEqual(o.stage, WorkerStageReceipt(contentHash: RecoveryFixture.hash(f.canary), byteCount: Int64(f.canary.count)))
    }
    private func drain(_ work: Task<DescriptorQualificationReply, any Error>, _ client: DocumentWorkerClient, _ f: RecoveryFixture) async {
        client.releaseControlReplyForQualification(f.id)
        _ = try? await client.control(f.id, action: .cancel); _ = try? await client.control(f.id, action: .release)
        work.cancel(); _ = try? await bounded(work, seconds: 18)
        do { try await localDuplicatesDrained(client); try await f.audit() }
        catch { XCTFail("Owned task/duplicate teardown did not drain: \(error)") }
    }
    private func record(_ text: String) {
        let attachment = XCTAttachment(string: text); attachment.lifetime = .keepAlways; add(attachment)
    }
}

private nonisolated enum RecoveryWait: Error { case rpc, checkpoint, drain, unexpected }

/// Actual normal-role RPC, never a replacement/mock client transport.
@MainActor private final class RecoveryStatusWire {
    private let connection = NSXPCConnection(serviceName: "com.lad75020.LDUPdfDocumentWorker")
    var processID: Int32 { connection.processIdentifier }
    init() {
        connection.remoteObjectInterface = DocumentWorkerXPCInterfaces.make()
        connection.setCodeSigningRequirement("anchor apple generic and certificate leaf[subject.OU] = \"RJYVGK9S3F\" and identifier \"com.lad75020.LDUPdfDocumentWorker\"")
        connection.activate()
    }
    func close() { connection.invalidate() }
    func status() async throws -> WorkerRecoveryStatus {
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let gate = E1ReplyGate<Data>(continuation)
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { gate.finish(.failure(RecoveryWait.rpc)) }
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ @Sendable _ in gate.finish(.failure(E1Error.workerCrashed)) }) as? any DocumentWorkerXPC else {
                gate.finish(.failure(E1Error.invalidReply)); return
            }
            proxy.recoveryStatus { gate.finish(.success($0)) }
        }
        return try WorkerTransportCodec.decode(WorkerRecoveryStatus.self, data)
    }
}

/// Private synthetic fixture; duplicates the frozen suite's file-only pattern.
private nonisolated final class RecoveryFixture: Sendable {
    let root: URL, sourceURL: URL, stageURL: URL, finalURL: URL
    let bytes: Data, source: FileHandle, stage: FileHandle
    let identity: SourceIdentity, request: WorkerTransportRequest
    private let owned: Mutex<[FileHandle]>
    var id: UUID { request.operation.operationID }
    var canary: Data { Data("LDUPdf T012 descriptor transport only\n".utf8) + Data(SHA256.hash(data: bytes)) }
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("LDUPdf-Recovery-" + UUID().uuidString, isDirectory: true)
        sourceURL = root.appendingPathComponent("source.pdf"); stageURL = root.appendingPathComponent("stage.bin")
        finalURL = root.appendingPathComponent("never-published.pdf"); bytes = E1SyntheticPDF.make()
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
    @MainActor func audit(stage expected: Data? = nil) async throws {
        let (read, staged, published) = try await Task.detached { [self] in
            (try Data(contentsOf: sourceURL), try Data(contentsOf: stageURL), FileManager.default.fileExists(atPath: finalURL.path))
        }.value
        XCTAssertEqual(read, bytes); XCTAssertEqual(Self.hash(read), identity.contentHash); XCTAssertFalse(published)
        if let expected { XCTAssertEqual(staged, expected) }
        XCTAssertNotEqual(fcntl(source.fileDescriptor, F_GETFD), -1); XCTAssertNotEqual(fcntl(stage.fileDescriptor, F_GETFD), -1)
        XCTAssertEqual(try Self.identity(source), identity.resourceIdentifier)
    }
    func remove() {
        let handles = owned.withLock { value in let old = value; value.removeAll(); return old }
        for handle in handles { try? handle.close() }
        try? FileManager.default.removeItem(at: root)
    }
    private static func open(_ url: URL, _ flags: Int32) throws -> FileHandle {
        let fd = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, flags | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    private static func identity(_ handle: FileHandle) throws -> Data {
        var info = stat(); guard fstat(handle.fileDescriptor, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return Data([UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino)].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
}
#endif
