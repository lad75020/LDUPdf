import CryptoKit
import Darwin
import Foundation
import Synchronization

/// No pathname lookup or shared file offset is used. Received capabilities are
/// checked independently of expected metadata and never confer PDF permission.
nonisolated enum ReceiverCapabilities {
    private static let failedOwners = Mutex<[FileHandle]>([])
    private nonisolated final class CloseAttempt: Sendable {
        let completed = Mutex(false)
    }
    nonisolated struct Stamp: Equatable, Sendable {
        let identity: Data
        let size: Int64
        let links: UInt64
        let modifiedSeconds: Int64
        let modifiedNanos: Int64
        let changedSeconds: Int64
        let changedNanos: Int64
    }
    static func stamp(_ handle: FileHandle) throws -> Stamp {
        var s = stat()
        guard fstat(handle.fileDescriptor, &s) == 0 else { throw OperationError(code: .accessRevoked) }
        guard s.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw OperationError(code: .unsupportedContent) }
        return Stamp(identity: Data([UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)].flatMap { value in
                (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
            }), size: Int64(s.st_size), links: UInt64(s.st_nlink),
            modifiedSeconds: Int64(s.st_mtimespec.tv_sec), modifiedNanos: Int64(s.st_mtimespec.tv_nsec),
            changedSeconds: Int64(s.st_ctimespec.tv_sec), changedNanos: Int64(s.st_ctimespec.tv_nsec))
    }
    static func admit(_ request: WorkerTransportRequest, sources: [FileHandle], stages: [FileHandle]) throws -> ([Stamp], Stamp) {
        guard sources.count == request.sources.count, stages.count == 1 else { throw OperationError(code: .verificationFailed) }
        let inputs = try sources.map(stamp)
        let output = try stamp(stages[0])
        let identities = inputs.map(\.identity) + [output.identity]
        guard Set(identities).count == identities.count, inputs.allSatisfy({ $0.links == 1 }), output.links == 1 else {
            throw OperationError(code: .nameCollision)
        }
        for source in sources { try mode(source, source: true) }
        try mode(stages[0], source: false)
        for (actual, expected) in zip(inputs, request.sources) {
            guard actual.identity == expected.identity.resourceIdentifier, actual.size == expected.byteCount else {
                throw OperationError(code: .sourceChanged)
            }
        }
        guard output.identity == request.stage.resourceIdentifier else { throw OperationError(code: .sourceChanged) }
        guard output.size == 0 else { throw OperationError(code: .verificationFailed) }
        return (inputs, output)
    }
    private static func mode(_ handle: FileHandle, source: Bool) throws {
        let flags = fcntl(handle.fileDescriptor, F_GETFL)
        guard flags >= 0 else { throw OperationError(code: .accessRevoked) }
        let access = flags & O_ACCMODE
        guard flags & O_APPEND == 0, (source ? access == O_RDONLY : (access == O_WRONLY || access == O_RDWR)) else {
            throw OperationError(code: .permissionDenied)
        }
    }
    static func read(_ handle: FileHandle, expected: WorkerSourceDescriptor, baseline: Stamp,
                     safePoint: () throws -> Void) throws -> (Data, SourceIdentity) {
        try safePoint()
        try mode(handle, source: true)
        guard try stamp(handle) == baseline else { throw OperationError(code: .sourceChanged) }
        var bytes = Data(count: Int(expected.byteCount))
        var offset = 0
        while offset < bytes.count {
            try safePoint()
            let length = min(64 * 1024, bytes.count - offset)
            let count = bytes.withUnsafeMutableBytes { raw in
                pread(handle.fileDescriptor, raw.baseAddress!.advanced(by: offset), length, off_t(offset))
            }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw OperationError(code: .sourceChanged) }
            offset += count
        }
        try safePoint()
        try mode(handle, source: true)
        guard try stamp(handle) == baseline else { throw OperationError(code: .sourceChanged) }
        let actual = SourceIdentity(resourceIdentifier: baseline.identity, contentHash: hash(bytes))
        guard actual == expected.identity else { throw OperationError(code: .sourceChanged) }
        return (bytes, actual)
    }
    static func unchanged(_ handle: FileHandle, baseline: Stamp) throws {
        guard try stamp(handle) == baseline else { throw OperationError(code: .sourceChanged) }
    }
    static func write(_ bytes: Data, to handle: FileHandle, baseline: Stamp, limit: Int64,
                      safePoint: () throws -> Void, didWrite: () -> Void) throws -> WorkerStageReceipt {
        guard Int64(bytes.count) <= limit else { throw OperationError(code: .resourceLimit) }
        try unchanged(handle, baseline: baseline)
        try mode(handle, source: false)
        var offset = 0
        while offset < bytes.count {
            try safePoint()
            let count = bytes.withUnsafeBytes { raw in
                pwrite(handle.fileDescriptor, raw.baseAddress!.advanced(by: offset), bytes.count - offset, off_t(offset))
            }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw OperationError(code: errno == ENOSPC ? .diskFull : .verificationFailed) }
            didWrite()
            offset += count
        }
        try safePoint()
        try mode(handle, source: false)
        let after = try stamp(handle)
        guard after.identity == baseline.identity, after.links == 1, after.size == Int64(bytes.count) else {
            throw OperationError(code: .sourceChanged)
        }
        return WorkerStageReceipt(contentHash: hash(bytes), byteCount: Int64(bytes.count))
    }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

    /// One close attempt per distinct received owner. Never retry a descriptor
    /// number, including after EINTR. Failure poisons native admission.
    static func close(_ handles: [FileHandle]) -> (received: Int, closed: Int, failures: [FileHandle]) {
        // Refusals and queued cancellation have no running native-job timer.
        // Bound their owner-close pass independently of the control/native lane.
        let attempt = CloseAttempt()
        let watchdog = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        watchdog.schedule(deadline: .now() + 12)
        watchdog.setEventHandler {
            attempt.completed.withLock { completed in
                guard !completed else { return }
                // Serialize expiry with completion; never return a reply after
                // expiry wins. This code runs only inside the worker helper.
                kill(getpid(), SIGKILL)
                _exit(74)
            }
        }
        watchdog.resume()
        var seen = Set<ObjectIdentifier>(), closed = 0, failures: [FileHandle] = []
        for handle in handles where seen.insert(ObjectIdentifier(handle)).inserted {
            do { try handle.close(); closed += 1 }
            catch {
                NativeExecutionLane.poison()
                failedOwners.withLock { owners in
                    // Never release a failed owner just because its connection
                    // disappeared. Bound quarantine for the helper lifetime.
                    guard owners.count < 18 else { _exit(74) }
                    owners.append(handle)
                }
                failures.append(handle)
            }
        }
        attempt.completed.withLock { $0 = true }
        watchdog.cancel()
        return (seen.count, closed, failures)
    }
}
