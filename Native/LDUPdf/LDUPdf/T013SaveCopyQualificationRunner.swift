#if DEBUG
import AppKit
import CryptoKit
import Darwin
import Dispatch
import Foundation
import Synchronization
/// Explicit debugger admission only. YES schedules one task; poll after continuing.
@objc(LDUPdfT013SaveCopyQualificationEntry)
nonisolated final class T013SaveCopyQualificationEntry: NSObject {
    private static let gate = Mutex((busy: false, json: "{\"schemaVersion\":2,\"status\":\"UNRUN\"}"))
    @objc(beginSaveCopy) static func beginSaveCopy() -> Bool {
        guard gate.withLock({ state in
            guard !state.busy else { return false }
            state.busy = true; state.json = "{\"schemaVersion\":2,\"status\":\"RUNNING\"}"; return true
        }) else { return false }
        Task {
            let json = await T013Runner.shared.run()
            gate.withLock { $0.json = json; $0.busy = false }
        }
        return true
    }
    @objc(latestReceiptJSON) static func latestReceiptJSON() -> NSString { gate.withLock { $0.json as NSString } }
}
private nonisolated struct T013Receipt: Codable, Sendable {
    let schemaVersion = 2, proofScope = "plainSelectedSaveAsNewCopyIO(nonPDFsynthetic)"; let appPID = getpid(), operationUUID = UUID()
    var status = "UNQUALIFIED", faultPhase = "setup", error: OperationErrorCode?
    var checks: [String: Bool] = ["publisherReturned": false, "sourceUnchanged": false,
        "publishedReceiptMatchesIndependentReadback": false, "privateWorkspaceNoResidualFiles": false,
        "noPrivatePersistentPublicationState": false]
    var counts: [String: Int] = [:]
    var sourceSHA256: String?, outputSHA256: String?; var sourceByteCount: Int64?, outputSize: Int64?
    var sourceDevice: UInt64?, stageWorkspaceDevice: UInt64?, actualOutputDevice: UInt64?, outputInode: UInt64?; var outputMode: UInt16?
    var differentDevice: Bool? // Observation only; same-volume I/O may pass.
}
private nonisolated final class T013Executor: SerialExecutor {
    static let shared = T013Executor()
    private let queue = DispatchQueue(label: "LDUPdf.T013Qualification", qos: .utility)
    func enqueue(_ job: consuming ExecutorJob) {
        let pending = UnownedJob(job), executor = asUnownedSerialExecutor()
        queue.async { pending.runSynchronously(on: executor) }
    }
}
private actor T013Runner {
    static let shared = T013Runner()
    nonisolated var unownedExecutor: UnownedSerialExecutor { T013Executor.shared.asUnownedSerialExecutor() }
    func run() async -> String {
        var r = T013Receipt()
        let trace = T013Trace(), files = FileGrantStore(scopeProvider: trace, coordinationObserver: trace)
        var root: URL?, workspace: URL?, candidate: URL?, ownedSource: URL?
        do {
            try T013IO.background()
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let directory = support.appendingPathComponent("T013SaveCopyQualification-" + r.operationUUID.uuidString, isDirectory: true)
            _ = try T013IO.directory(directory, create: true); root = directory
            r.faultPhase = "source"
            let sourceURL = directory.appendingPathComponent("source.bin"); ownedSource = sourceURL
            try T013IO.write(Data("LDUPdf T100 owned synthetic source\n".utf8), to: sourceURL)
            let source = FileAccessSelection(id: UUID(), selectedURL: sourceURL, role: .sourceRead)
            let baseline = try T013IO.read(sourceURL), expected = baseline.fingerprint
            r.sourceSHA256 = expected.sha256; r.sourceByteCount = expected.byteCount; r.sourceDevice = expected.identity.volumeID
            r.faultPhase = "savePanel"
            guard let selected = await Self.panel(r.operationUUID) else { throw OperationError(code: .cancelled) }
            let destination = FileAccessSelection(id: UUID(), selectedURL: selected, role: .outputWrite)
            r.faultPhase = "candidate"
            let stage = directory.appendingPathComponent("stage", isDirectory: true); workspace = stage
            r.stageWorkspaceDevice = try T013IO.directory(stage, create: true)
            let before = try await files.readSnapshot(for: source, operationID: r.operationUUID)
            guard before.fingerprint == expected, T013IO.hash(before.bytes) == expected.sha256 else { throw OperationError(code: .sourceChanged) }
            let payload = before.bytes + Data("\nLDUPdf T013 non-PDF Save As canary\n".utf8)
            let input = stage.appendingPathComponent("input.bin"); candidate = input
            try T013IO.write(payload, to: input)
            let staged = try T013IO.read(input)
            guard staged.bytes == payload, staged.mode == 0o600 else { throw OperationError(code: .verificationFailed) }
            let publisher = OutputPublisher(grants: files, scopeProvider: trace, privateWorkspaceURL: stage, ioObserver: trace, diagnostics: trace)
            r.faultPhase = "publish"
            let request = OutputPublicationRequest(
                transactionID: r.operationUUID, source: source, expectedSource: expected, destination: destination,
                artifact: OutputVerifiedFileArtifact(url: input, sha256: staged.fingerprint.sha256,
                    byteCount: staged.fingerprint.byteCount, verificationID: UUID()), intent: .newCopy)
            let publication = try await ExportCoordinator(publisher: publisher).publish(request)
            r.checks["publisherReturned"] = true
            r.faultPhase = "readback"
            let output = try T013IO.read(selected)
            r.outputSHA256 = output.fingerprint.sha256; r.outputSize = output.fingerprint.byteCount
            r.actualOutputDevice = output.fingerprint.identity.volumeID; r.outputInode = output.fingerprint.identity.fileID; r.outputMode = output.mode
            let after = try await files.readSnapshot(for: source, operationID: r.operationUUID)
            r.checks["sourceUnchanged"] = after.fingerprint == expected && after.bytes == before.bytes && T013IO.hash(after.bytes) == expected.sha256
            r.checks["publishedReceiptMatchesIndependentReadback"] = publication.transactionID == r.operationUUID
                && publication.outputSHA256 == output.fingerprint.sha256 && publication.byteCount == output.fingerprint.byteCount
                && publication.backupURL == nil && output.bytes == payload && output.mode == 0o600
            r.differentDevice = r.stageWorkspaceDevice != r.actualOutputDevice
            r.checks["noInplace"] = r.checks["sourceUnchanged"] == true && source.id != destination.id && expected.identity != output.fingerprint.identity
            r.faultPhase = "collisionRefusal"
            do { _ = try await publisher.publish(request); throw OperationError(code: .verificationFailed) }
            catch let error as OperationError { guard error.code == .nameCollision else { throw error } }
            let unchanged = try T013IO.read(selected), sourceAfterCollision = try T013IO.read(sourceURL)
            r.checks["noExistingOverwrite"] = unchanged.fingerprint == output.fingerprint && unchanged.bytes == payload
                && unchanged.mode == output.mode && sourceAfterCollision.fingerprint == expected
            r.faultPhase = "cleanup"
        } catch { r.error = T013IO.code(error) }
        do {
            try T013IO.background()
            if let candidate, unlink(candidate.path) != 0, errno != ENOENT { throw OperationError(code: .recoveryRequired) }
            if let workspace {
                guard try FileManager.default.contentsOfDirectory(atPath: workspace.path).isEmpty, rmdir(workspace.path) == 0 else { throw OperationError(code: .recoveryRequired) }
            }
            r.checks["privateWorkspaceNoResidualFiles"] = true
            if let ownedSource, unlink(ownedSource.path) != 0, errno != ENOENT { throw OperationError(code: .recoveryRequired) }
            if let root { r.checks["noPrivatePersistentPublicationState"] = try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty }
        } catch { r.error = T013IO.code(error) }
        let observed = trace.values.withLock { $0 }; r.counts = observed.counts
        r.checks["noSecurityScopesUsed"] = ["start", "stop", "bookmark"].allSatisfy { observed.counts[$0] == nil }
        r.checks["nativeIOOffMainReadOnlyAndCloseOnExec"] = observed.offMain && observed.readOnly && (observed.counts["sourceRead"] ?? 0) > 0
        let checkpoints: [FileAccessIOCheckpoint] = [.beforeStageWrite, .afterStageWrite, .beforeAtomicPublish, .afterAtomicPublishBeforeReceipt, .beforeDestinationReadback]
        r.checks["normalPublisherCheckpoints"] = checkpoints.allSatisfy { observed.counts[$0.rawValue] == 1 }
            && observed.counts["beforeBackupWrite"] == nil && observed.counts["afterBackupBeforeReplace"] == nil
        if r.error == nil, !r.checks.values.allSatisfy({ $0 }) { r.error = .providerUnqualified }; r.status = r.error == .cancelled ? "cancelled" : (r.error == nil ? "OBSERVED" : "UNQUALIFIED")
        if r.error == nil { r.faultPhase = "complete" }
        do {
            guard let root else { throw OperationError(code: .permissionDenied) }
            let encoded = try JSONEncoder().encode(r), url = root.appendingPathComponent("receipt.json")
            try T013IO.write(encoded, to: url)
            let readback = try T013IO.read(url)
            guard readback.bytes == encoded, readback.mode == 0o600 else { throw OperationError(code: .verificationFailed) }
            return String(decoding: readback.bytes, as: UTF8.self)
        } catch { r.error = T013IO.code(error); r.status = "UNQUALIFIED" }
        return (try? JSONEncoder().encode(r)).map { String(decoding: $0, as: UTF8.self) } ?? "{\"status\":\"UNQUALIFIED\",\"error\":\"verificationFailed\"}"
    }
    @MainActor private static func panel(_ id: UUID) async -> URL? {
        let panel = NSSavePanel()
        panel.title = "Save a new synthetic T013 copy"; panel.nameFieldStringValue = "LDUPdf-save-copy-" + id.uuidString + ".bin"
        panel.allowedFileTypes = ["bin", "txt"]; panel.allowsOtherFileTypes = false; panel.canCreateDirectories = false
        panel.message = "Manually choose a NEW file on local WDBlack4TB. Existing files are refused by the publisher. The non-PDF synthetic copy will remain for inspection."
        return await withCheckedContinuation { continuation in panel.begin { continuation.resume(returning: $0 == .OK ? panel.url : nil) } }
    }
}
/// Resolves plain URLs and rejects every scope/bookmark attempt; observes actual I/O.
private nonisolated final class T013Trace: FileAccessBookmarkProvider, FileAccessCoordinationObserver, FileAccessIOObserver, OutputPublicationDiagnosticSink {
    nonisolated struct Values: Sendable { var counts: [String: Int] = [:]; var offMain = true, readOnly = true }
    let values = Mutex(Values())
    private let plain = PlainLocalFileAccessProvider()
    var requiresSecurityScope: Bool { false }
    private func hit(_ key: String) { values.withLock { $0.counts[key, default: 0] += 1; $0.offMain = $0.offMain && !Thread.isMainThread } }
    func resolve(_ selection: FileAccessSelection) async throws -> FileAccessResolvedSelection {
        hit("resolve." + selection.role.rawValue); return try await plain.resolve(selection)
    }
    func startAccessing(_ selection: FileAccessResolvedSelection) async throws -> Bool {
        hit("start"); throw OperationError(code: .permissionDenied)
    }
    func stopAccessing(_ selection: FileAccessResolvedSelection) async { hit("stop") }
    func makeBookmark(for url: URL, options: URL.BookmarkCreationOptions) async throws -> Data {
        hit("bookmark"); throw OperationError(code: .permissionDenied)
    }
    func willCoordinateSource(operationID: UUID) { hit("coordinateSource") }
    func willReadCoordinatedSource(operationID: UUID, fileDescriptor fd: Int32) throws {
        hit("sourceRead"); let flags = fcntl(fd, F_GETFL), descriptorFlags = fcntl(fd, F_GETFD)
        let readOnly = flags >= 0 && flags & O_ACCMODE == O_RDONLY && descriptorFlags >= 0 && descriptorFlags & FD_CLOEXEC != 0
        values.withLock { $0.readOnly = $0.readOnly && readOnly }
        guard readOnly else { throw OperationError(code: .verificationFailed) }
        try T013IO.background()
    }
    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws { hit(checkpoint.rawValue); try T013IO.background() }
    func emit(_ diagnostic: RedactedDiagnostic) async { hit("publisherError." + diagnostic.code.rawValue) }
}
private nonisolated enum T013IO {
    static func background() throws { guard !Thread.isMainThread else { throw OperationError(code: .verificationFailed) } }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func descriptor<T>(_ url: URL, flags: Int32, _ body: (Int32) throws -> T) throws -> T {
        try background()
        let fd = open(url.path, flags | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK, mode_t(0o600))
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let result = Result { try body(fd) }
        guard close(fd) == 0 else { throw OperationError(code: .recoveryRequired) }; return try result.get()
    }
    static func directory(_ url: URL, create: Bool) throws -> UInt64 {
        try background()
        if create, mkdir(url.path, 0o700) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return try descriptor(url, flags: O_EVTONLY | O_DIRECTORY) { fd in
            var s = stat(); guard fstat(fd, &s) == 0, s.st_uid == geteuid(), s.st_mode & 0o7777 == 0o700 else { throw OperationError(code: .permissionDenied) }
            return UInt64(UInt32(bitPattern: s.st_dev))
        }
    }
    static func write(_ data: Data, to url: URL) throws {
        try descriptor(url, flags: O_WRONLY | O_CREAT | O_EXCL) { fd in
            let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }; if written < 0 || fsync(fd) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard written == data.count else { throw OperationError(code: .diskFull) }
        }
    }
    static func read(_ url: URL) throws -> (bytes: Data, fingerprint: FileAccessFingerprint, mode: UInt16) {
        try descriptor(url, flags: O_RDONLY) { fd in
            var s = stat(), after = stat(), volume = statfs()
            guard fstat(fd, &s) == 0, fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  s.st_flags & UInt32(SF_DATALESS) == 0, s.st_uid == geteuid(), s.st_nlink == 1,
                  s.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), s.st_size > 0, s.st_size <= 16_384 else { throw OperationError(code: .verificationFailed) }
            let bytes = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: Int(s.st_size) + 1) ?? Data()
            guard fstat(fd, &after) == 0, Int64(bytes.count) == s.st_size, s.st_dev == after.st_dev, s.st_ino == after.st_ino,
                  s.st_size == after.st_size, s.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                  s.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec, s.st_mode == after.st_mode, s.st_nlink == after.st_nlink,
                  s.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, s.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { throw OperationError(code: .sourceChanged) }
            try descriptor(url, flags: O_EVTONLY) { witness in
                var named = stat(); guard fstat(witness, &named) == 0, named.st_dev == s.st_dev, named.st_ino == s.st_ino else { throw OperationError(code: .sourceChanged) }
            }
            return (bytes, FileAccessFingerprint(identity: FileAccessResourceIdentity(volumeID: UInt64(UInt32(bitPattern: s.st_dev)), fileID: UInt64(s.st_ino)), sha256: hash(bytes), byteCount: Int64(bytes.count)), UInt16(s.st_mode & 0o7777))
        }
    }
    static func code(_ error: any Error) -> OperationErrorCode {
        if let error = error as? OperationError { return error.code }
        if error is CancellationError { return .cancelled }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain, [EACCES, EPERM, ENOENT, ESTALE].contains(Int32(ns.code)) { return .accessRevoked }
        if ns.domain == NSPOSIXErrorDomain, [ENOSPC, EDQUOT].contains(Int32(ns.code)) { return .diskFull }
        if ns.domain == NSPOSIXErrorDomain, [EXDEV, ENODEV, ENXIO, EROFS].contains(Int32(ns.code)) { return .destinationUnavailable }
        if ns.domain == NSPOSIXErrorDomain, ns.code == Int(EEXIST) { return .nameCollision }
        if ns.domain == NSCocoaErrorDomain, ns.code == NSUserCancelledError { return .cancelled }
        return .providerUnavailable // Never serialize NSError descriptions/userInfo/paths.
    }
}
#endif
