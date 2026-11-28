import Foundation
import Synchronization
#if DEBUG
import ZIPFoundation

/// Narrow foreign owner: C++ cancellation/checkpoint queries are atomic; the
/// single run and checkpoint setup stay on NativeExecutionLane. No pointers escape.
private nonisolated final class QualificationNativeJob: @unchecked Sendable {
    private let value = LDUPdfPDFiumQualificationJob()
    func cancel() { value.cancel() }
    func pauseAfterRenderForQualification() { value.pauseAfterRenderForQualification() }
    func hasReachedQualificationCheckpoint() -> Bool { value.hasReachedQualificationCheckpoint() }
    func run(withPDFData data: Data) throws -> [String: Any] { try value.run(withPDFData: data) }
}

/// The only cross-thread methods of the Objective-C job are atomic cancel and one run.
/// All PDFium pointers stay in the serialized C++ call; this wrapper never exposes them.
private nonisolated final class QualificationJobBox: @unchecked Sendable {
    let laneID = UUID()
    private nonisolated struct State {
        var cancelled = false, finished = false, started = false, armed = false
        var native: QualificationNativeJob?
    }
    private let state = Mutex(State())
    func start() -> Bool { state.withLock { s in if s.started { return false }; s.started = true; return true } }
    func cancel() -> Bool {
        let action = state.withLock { s -> (Bool, QualificationNativeJob?) in
            guard !s.finished else { return (false, nil) }
            s.cancelled = true; return (true, s.native)
        }
        action.1?.cancel()
        return action.0
    }
    func arm() -> Bool { state.withLock { s in guard !s.started else { return false }; s.armed = true; return true } }
    var reached: Bool { state.withLock { $0.native?.hasReachedQualificationCheckpoint() ?? false } }
    func run(_ data: Data) throws -> [String: Any] {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let native = QualificationNativeJob()
        state.withLock { s in
            s.native = native
            if s.armed { native.pauseAfterRenderForQualification() }
            if s.cancelled { native.cancel() }
        }
        defer { state.withLock { $0.native = nil } }
        return try native.run(withPDFData: data)
    }
    func claimExpiration() -> Bool {
        state.withLock { s in guard !s.finished else { return false }; s.cancelled = true; s.finished = true; return true }
    }
    var hasStarted: Bool { state.withLock { $0.started } }
    var isCancelled: Bool { state.withLock { $0.cancelled } }
    func finish() -> Bool {
        state.withLock { s in
            guard !s.finished else { return false }
            s.finished = true; return !s.cancelled
        }
    }
}
private struct QualificationReservation: Sendable { let owner: UUID; let job: QualificationJobBox }
#endif

// Immutable connection owner; all job state is mutex-protected or held on nativeLane.
nonisolated final class LDUPdfDocumentWorker: NSObject, LDUPdfDocumentWorkerProtocol, @unchecked Sendable {
    private let documentService = WorkerService()

    func recoveryStatus(withReply reply: @escaping @Sendable (Data) -> Void) {
        // XPC control queue only: never enqueue behind native work or touch PDF/content I/O.
        reply((try? JSONEncoder().encode(WorkerRecoveryStatus(idle: NativeExecutionLane.recoveryIdle()))) ?? Data())
    }

    func executeDocument(_ request: Data, sourceHandles: [FileHandle], stageHandles: [FileHandle],
                         withReply reply: @escaping @Sendable (Data) -> Void) {
        documentService.execute(request, sources: sourceHandles, stages: stageHandles, reply: reply)
    }

    func executeFoundationStage(_ request: Data, credential: Data?, sourceHandles: [FileHandle], stageHandles: [FileHandle],
                                withReply reply: @escaping @Sendable (Data) -> Void) {
        documentService.executeFoundationStage(request, credential: credential, sources: sourceHandles, stages: stageHandles, reply: reply)
    }

    func cancelT101Stage(_ operationID: String, withReply reply: @escaping @Sendable (Bool) -> Void) {
        reply(documentService.cancelT101Stage(operationID))
    }

    func readT101OCRProgress(_ operationID: String, withReply reply: @escaping @Sendable (Data) -> Void) {
        reply(documentService.readT101OCRProgress(operationID))
    }

    #if DEBUG
    func qualifyDescriptors(_ request: Data, sourceHandles: [FileHandle], stageHandles: [FileHandle],
                            withReply reply: @escaping @Sendable (Data) -> Void) {
        documentService.qualify(request, sources: sourceHandles, stages: stageHandles, reply: reply)
    }
    func controlDescriptorQualification(_ operationID: String, action: String,
                                        withReply reply: @escaping @Sendable (Data) -> Void) {
        documentService.control(operationID, action: action, reply: reply)
    }
    #endif

    func abandonDocumentJobs() {
        documentService.abandon()
    }

    #if DEBUG
    private let owner = UUID()
    private static let jobs = Mutex<[String: QualificationReservation]>([:])
    private static let nativeLane = NativeExecutionLane.queue

    func prepareQualification(_ jobID: String, withReply reply: @escaping @Sendable (String?) -> Void) {
        // E1 IDs are bounded opaque diagnostic correlations, not grants.
        guard !jobID.isEmpty, jobID.utf8.count <= 128,
              !jobID.unicodeScalars.contains(where: { $0.value < 32 }) else { reply("verificationFailed"); return }
        let error: String? = Self.jobs.withLock { jobs in
            guard jobs.isEmpty else { return "resourceLimit" }
            let job = QualificationJobBox()
            guard NativeExecutionLane.reserve(job.laneID) else { return "resourceLimit" }
            jobs[jobID] = QualificationReservation(owner: owner, job: job); return nil
        }
        reply(error)
    }
    func cancelQualification(_ jobID: String, withReply reply: @escaping @Sendable (Bool) -> Void) {
        let job = ownedJob(jobID)
        reply(job?.cancel() ?? false)
    }
    private func ownedJob(_ id: String) -> QualificationJobBox? {
        Self.jobs.withLock { jobs in guard let record = jobs[id], record.owner == owner else { return nil }; return record.job }
    }
    func abandonQualifications() {
        // Start/admission/abandonment share this lock: an entered reservation cannot be detached.
        Self.jobs.withLock { jobs in
            let owned = jobs.filter { $0.value.owner == owner }
            for (id, record) in owned {
                _ = record.job.cancel()
                if !record.job.hasStarted { jobs.removeValue(forKey: id); NativeExecutionLane.release(record.job.laneID) }
            }
        }
    }
    func armQualificationCheckpoint(_ id: String, withReply reply: @escaping @Sendable (Bool) -> Void) {
        let armed = Self.jobs.withLock { jobs in
            guard let record = jobs[id], record.owner == owner, !record.job.hasStarted else { return false }
            return record.job.arm()
        }
        reply(armed)
    }
    func qualificationCheckpointReached(_ id: String, withReply reply: @escaping @Sendable (Bool) -> Void) {
        let job = ownedJob(id)
        let reached = job?.reached ?? false
        if reached, let job { NativeExecutionLane.rendered(job.laneID) }
        reply(reached)
    }
    func qualificationProcessID(withReply reply: @escaping @Sendable (Int32) -> Void) { reply(getpid()) }
    func qualificationNetworkErrno(withReply reply: @escaping @Sendable (Int32) -> Void) {
        // No document data is sent: the only target is loopback discard, and no write occurs.
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { reply(errno); return }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(9).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        reply(result == 0 ? 0 : errno)
    }
    func terminateForQualification() {
        // Deliberate crash containment probe. Selector absent from Release; caller signature checked.
        kill(getpid(), SIGKILL)
    }
    func qualifyPDF(_ data: Data, jobID: String, withReply reply: @escaping @Sendable (Data?, Data?, String?) -> Void) {
        let admitted = Self.jobs.withLock { jobs -> QualificationJobBox? in
            guard let record = jobs[jobID], record.owner == owner, record.job.start() else { return nil }
            return record.job
        }
        guard let job = admitted else { reply(nil, nil, "verificationFailed"); return }
        NativeExecutionLane.enqueue(job.laneID) {
            // Bound actual execution and teardown, never app busy waiting.
            DispatchQueue.global().asyncAfter(deadline: .now() + 12) { [weak job] in
                guard let job, job.claimExpiration() else { return }
                kill(getpid(), SIGKILL)
            }
            var output: Data?, receipt: Data?, failure: String?
            let entered = NativeExecutionLane.begin(job.laneID)
            do {
                guard entered else { throw NSError(domain: "LDUPdf.Qualification", code: 4) }
                guard data.count <= 16 * 1024 * 1024 else { throw NSError(domain: "LDUPdf.Qualification", code: 2) }
                guard !job.isCancelled else { throw NSError(domain: "LDUPdf.Qualification", code: 3) }
                try QualificationContentGate.inspect(data)
                // Native init/run/teardown all occur inside this reserved scope.
                var report = try job.run(data)
                NativeExecutionLane.rendered(job.laneID)
                guard let pdf = report.removeValue(forKey: "outputPDF") as? Data else { throw CocoaError(.coderReadCorrupt) }
                report["zipRoundTrip"] = try Self.zipRoundTrip(); report["processID"] = getpid()
                receipt = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]); output = pdf
            } catch {
                let known = [1: "invalidPDF", 2: "resourceLimit", 3: "cancelled", 4: "verificationFailed", 5: "unsupportedContent"]
                failure = known[(error as NSError).code] ?? "verificationFailed"
            }
            if !job.finish() { failure = "cancelled" }
            if failure != nil { output = nil; receipt = nil }
            NativeExecutionLane.end(job.laneID)
            NativeExecutionLane.release(job.laneID)
            _ = Self.jobs.withLock { $0.removeValue(forKey: jobID) }
            reply(output, receipt, failure)
        }
    }
    private static func zipRoundTrip() throws -> Bool {
        dispatchPrecondition(condition: .onQueue(nativeLane))
        // Archive/Entry are created, used and destroyed synchronously on this lane; never Sendable.
        let payload = Data("LDUPdf ZIPFoundation qualification".utf8)
        let archive = try Archive(data: Data(), accessMode: .create)
        try archive.addEntry(with: "qualification.txt", type: .file, uncompressedSize: Int64(payload.count), compressionMethod: .deflate) { position, size in
            payload.subdata(in: Int(position)..<Int(position) + size)
        }
        guard let bytes = archive.data else { throw CocoaError(.fileReadCorruptFile) }
        let reopened = try Archive(data: bytes, accessMode: .read)
        guard let entry = reopened["qualification.txt"] else { throw CocoaError(.fileReadCorruptFile) }
        var extracted = Data()
        _ = try reopened.extract(entry) { extracted.append($0) }
        guard extracted == payload else { throw CocoaError(.fileReadCorruptFile) }
        return true
    }
    #endif
}
