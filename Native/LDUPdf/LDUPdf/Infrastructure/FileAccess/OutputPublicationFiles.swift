import CryptoKit
import Darwin
import Dispatch
import Foundation

private nonisolated final class OutputPublicationExecutor: SerialExecutor {
    static let shared = OutputPublicationExecutor()
    private let queue = DispatchQueue(label: "LDUPdf.OutputPublication.files", qos: .utility)
    func enqueue(_ job: consuming ExecutorJob) {
        let pending = UnownedJob(job)
        let executor = asUnownedSerialExecutor()
        queue.async { pending.runSynchronously(on: executor) }
    }
}

// Ephemeral ownership for ONE call, never serialized or keyed by transaction ID.
nonisolated struct OutputPublicationStage: Sendable {
    let directory: URL
    let fingerprint: FileAccessFingerprint
    var payload: URL { directory.appendingPathComponent("copy") }
}

/// All blocking Foundation/native work executes on the owned serial lane.
/// Coordinator accessors are synchronous; no async observer blocks an accessor.
actor OutputPublicationFiles {
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        OutputPublicationExecutor.shared.asUnownedSerialExecutor()
    }
    private let root: URL
    init(root: URL) { self.root = root }

    func validateSource(_ source: URL, expected: FileAccessFingerprint) throws {
        try OutputPublicationFS.coordinatedRead(source) { try OutputPublicationFS.requireFingerprint($0, expected) }
    }

    func validateDestination(_ destination: URL, source: URL) throws {
        try OutputPublicationFS.validateDestination(destination, source: source)
    }

    func stage(_ input: OutputVerifiedFileArtifact, destination: URL) throws -> OutputPublicationStage {
        try OutputPublicationFS.validateURL(input.url)
        guard input.url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") else {
            throw OperationError(code: .permissionDenied)
        }
        try FoundationValueAdmission.hash(input.sha256)
        guard input.byteCount > 0 else { throw OperationError(code: .verificationFailed) }
        try OutputPublicationFS.privateDirectory(root, create: true)
        let directory = try makeStageDirectory(for: destination)
        do {
            let payload = directory.appendingPathComponent("copy")
            // The caller owns input.url. Only our exclusive new payload is written.
            try OutputPublicationFS.coordinatedRead(input.url) {
                try OutputPublicationFS.copy($0, to: payload, hash: input.sha256, size: input.byteCount)
            }
            return OutputPublicationStage(directory: directory,
                fingerprint: try OutputPublicationFS.fingerprint(payload, privateOnly: true))
        } catch {
            try OutputPublicationFS.removeStageDirectory(directory, ownedParent: root)
            if let failure = error as? OperationError, failure.code == .sourceChanged {
                throw OperationError(code: .verificationFailed)
            }
            throw error
        }
    }

    private func makeStageDirectory(for destination: URL) throws -> URL {
        // Directory handles only inspect metadata, rename exact names and sync.
        // O_EVTONLY avoids asking the sandbox to read a selected file's folder contents.
        let device = try OutputPublicationFS.descriptor(root, flags: O_EVTONLY | O_DIRECTORY) {
            try OutputPublicationFS.metadata($0).st_dev
        }
        let targetDevice = try OutputPublicationFS.descriptor(destination.deletingLastPathComponent(), flags: O_EVTONLY | O_DIRECTORY) {
            try OutputPublicationFS.metadata($0).st_dev
        }
        let directory: URL
        if device == targetDevice {
            directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            guard mkdir(directory.path, 0o700) == 0 else { throw OutputPublicationFS.posix() }
        } else {
            // Foundation allocates a unique appropriate temporary directory on the
            // selected destination's volume. No folder grant/bookmark is requested.
            directory = try FileManager.default.url(for: .itemReplacementDirectory,
                in: .userDomainMask, appropriateFor: destination, create: true).resolvingSymlinksInPath()
        }
        do {
            try OutputPublicationFS.privateDirectory(directory, create: false)
            return directory
        } catch {
            // Never recurse into a directory or remove a preexisting user file.
            guard rmdir(directory.path) == 0 else { throw OperationError(code: .recoveryRequired) }
            throw error
        }
    }

    func commit(_ stage: OutputPublicationStage, source: URL,
                expectedSource: FileAccessFingerprint, destination: URL) throws {
        try OutputPublicationFS.coordinatedPublication(source: source, destination: destination) { sourceURL, targetURL in
            try OutputPublicationFS.requireFingerprint(sourceURL, expectedSource)
            try OutputPublicationFS.validateDestination(targetURL, source: sourceURL)
            let actual = try OutputPublicationFS.fingerprint(stage.payload, privateOnly: true)
            guard actual == stage.fingerprint else { throw OperationError(code: .verificationFailed) }
            try OutputPublicationFS.requireFingerprint(sourceURL, expectedSource)
            try OutputPublicationFS.validateDestination(targetURL, source: sourceURL)
            try Task.checkCancellation()
            try OutputPublicationFS.atomicNewCopy(stage.payload, to: targetURL)
        }
    }

    func verifyPublished(_ destination: URL, expected: FileAccessFingerprint) throws {
        // A same-call check only. It cannot repair/promote a failed durability barrier.
        let actual = try OutputPublicationFS.coordinatedRead(destination) {
            try OutputPublicationFS.fingerprint($0, checkCancellation: false)
        }
        guard actual == expected else { throw OperationError(code: .recoveryRequired) }
    }

    func removeStage(_ stage: OutputPublicationStage) throws {
        try OutputPublicationFS.removeStageDirectory(stage.directory, ownedParent: root)
    }
}

private nonisolated enum OutputPublicationFS {
    // Match the accepted source reader's restrictive local-only posture. Mount
    // metadata is inspected without contacting a volume or requesting contents.
    private static let automountDisabled: Bool = {
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS)
        guard policy >= 0 else { return false }
        if policy != IOPOL_VFS_TRIGGER_RESOLVE_OFF {
            guard setiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS,
                IOPOL_VFS_TRIGGER_RESOLVE_OFF) == 0 else { return false }
        }
        return getiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS) == IOPOL_VFS_TRIGGER_RESOLVE_OFF
    }()

    static func posix() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

    static func validateURL(_ url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.path.hasPrefix("/"), !url.path.contains("\u{0000}"),
              !url.pathComponents.contains(".."), !url.pathComponents.contains(".") else {
            throw OperationError(code: .permissionDenied)
        }
        guard automountDisabled else { throw OperationError(code: .destinationUnavailable) }
        let needed = getfsstat(nil, 0, MNT_NOWAIT)
        guard needed > 0, needed <= 1024 else { throw OperationError(code: .destinationUnavailable) }
        var mounts = Array(repeating: statfs(), count: Int(needed) + 16)
        let count = mounts.withUnsafeMutableBufferPointer {
            getfsstat($0.baseAddress, Int32($0.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        }
        guard count > 0, Int(count) < mounts.count else { throw OperationError(code: .destinationUnavailable) }
        var longest = -1, local = false
        for mount in mounts.prefix(Int(count)) {
            let prefix = withUnsafeBytes(of: mount.f_mntonname) {
                String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            if (prefix == "/" || url.path == prefix || url.path.hasPrefix(prefix + "/")), prefix.utf8.count > longest {
                longest = prefix.utf8.count
                local = mount.f_flags & UInt32(MNT_LOCAL) != 0
            }
        }
        guard longest >= 0, local else { throw OperationError(code: .destinationUnavailable) }
    }

    static func exists(_ url: URL) throws -> Bool {
        try validateURL(url)
        var info = stat()
        if lstat(url.path, &info) == 0 { return true } // includes dangling symlink collisions
        if errno == ENOENT { return false }
        throw posix()
    }

    static func descriptor<Value>(_ url: URL, flags: Int32, _ body: (Int32) throws -> Value) throws -> Value {
        try validateURL(url)
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        guard policy >= 0, setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
            IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
            throw OperationError(code: .destinationUnavailable)
        }
        defer { _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy) }
        let fd = Darwin.open(url.path, flags | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK, mode_t(0o600))
        guard fd >= 0 else { throw posix() }
        let result = Result { try body(fd) }
        // Close exactly once, including on error. Failure never becomes success.
        guard Darwin.close(fd) == 0 else { throw OperationError(code: .recoveryRequired) }
        return try result.get()
    }

    static func metadata(_ fd: Int32) throws -> stat {
        var info = stat(), volume = statfs()
        guard fstat(fd, &info) == 0, fstatfs(fd, &volume) == 0 else { throw posix() }
        guard volume.f_flags & UInt32(MNT_LOCAL) != 0, info.st_flags & UInt32(SF_DATALESS) == 0 else {
            throw OperationError(code: .destinationUnavailable)
        }
        return info
    }

    static func same(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec &&
        a.st_gen == b.st_gen && a.st_mode == b.st_mode && a.st_nlink == b.st_nlink && a.st_flags == b.st_flags
    }

    static func privateDirectory(_ url: URL, create: Bool) throws {
        var created = false
        if create, try !exists(url) {
            if mkdir(url.path, 0o700) == 0 { created = true }
            else if errno != EEXIST { throw posix() }
        }
        try descriptor(url, flags: O_EVTONLY | O_DIRECTORY) { fd in
            let info = try metadata(fd)
            guard info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
                throw OperationError(code: .permissionDenied)
            }
        }
        if created {
            try syncDirectory(url)
            try syncDirectory(url.deletingLastPathComponent())
        }
    }

    static func syncDirectory(_ url: URL) throws {
        try descriptor(url, flags: O_EVTONLY | O_DIRECTORY) { fd in
            guard fsync(fd) == 0 else { throw posix() }
        }
    }

    static func flush(_ fd: Int32) throws {
        guard fsync(fd) == 0, fcntl(fd, F_FULLFSYNC) == 0 else { throw posix() }
    }

    static func writeAll(_ fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let count = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 { if errno == EINTR { continue }; throw posix() }
                guard count > 0 else { throw POSIXError(.EIO) }
                offset += count
            }
        }
    }

    static func fingerprint(_ url: URL, checkCancellation: Bool = true, privateOnly: Bool = false) throws -> FileAccessFingerprint {
        try descriptor(url, flags: O_RDONLY) { fd in
            let baseline = try metadata(fd)
            if privateOnly {
                guard baseline.st_uid == getuid(), baseline.st_mode & 0o077 == 0, baseline.st_nlink == 1 else {
                    throw OperationError(code: .recoveryRequired)
                }
            }
            let result = try stream(fd, baseline: baseline, copyingTo: nil, checkCancellation: checkCancellation)
            try descriptor(url, flags: O_EVTONLY) { witness in
                guard try same(baseline, metadata(witness)) else { throw OperationError(code: .sourceChanged) }
            }
            return result
        }
    }

    static func stream(_ fd: Int32, baseline: stat, copyingTo output: Int32?,
                       checkCancellation: Bool) throws -> FileAccessFingerprint {
        guard baseline.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), baseline.st_size >= 0 else {
            throw OperationError(code: .verificationFailed)
        }
        var hash = SHA256(), offset: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while offset < baseline.st_size {
            if checkCancellation { try Task.checkCancellation() }
            guard try same(baseline, metadata(fd)) else { throw OperationError(code: .sourceChanged) }
            let count = buffer.withUnsafeMutableBytes {
                Darwin.pread(fd, $0.baseAddress, min($0.count, Int(baseline.st_size - offset)), off_t(offset))
            }
            if count < 0 { if errno == EINTR { continue }; throw posix() }
            guard count > 0 else { throw OperationError(code: .sourceChanged) }
            let chunk = Data(buffer.prefix(count))
            hash.update(data: chunk)
            if let output { try writeAll(output, data: chunk) }
            offset += Int64(count)
        }
        guard try same(baseline, metadata(fd)) else { throw OperationError(code: .sourceChanged) }
        return FileAccessFingerprint(identity: FileAccessResourceIdentity(
            volumeID: UInt64(UInt32(bitPattern: baseline.st_dev)), fileID: UInt64(baseline.st_ino)),
            sha256: hash.finalize().map { String(format: "%02x", $0) }.joined(), byteCount: offset)
    }

    static func requireFingerprint(_ url: URL, _ expected: FileAccessFingerprint) throws {
        guard try fingerprint(url) == expected else { throw OperationError(code: .sourceChanged) }
    }

    static func validateDestination(_ destination: URL, source: URL) throws {
        guard destination.standardizedFileURL != source.standardizedFileURL,
              try !exists(destination) else { throw OperationError(code: .nameCollision) }
    }

    static func copy(_ input: URL, to output: URL, hash: String, size: Int64) throws {
        try descriptor(input, flags: O_RDONLY) { source in
            let baseline = try metadata(source)
            try descriptor(output, flags: O_WRONLY | O_CREAT | O_EXCL) { target in
                let actual = try stream(source, baseline: baseline, copyingTo: target, checkCancellation: true)
                guard actual.sha256 == hash, actual.byteCount == size else {
                    throw OperationError(code: .verificationFailed)
                }
                try flush(target)
            }
            try descriptor(input, flags: O_EVTONLY) { witness in
                guard try same(baseline, metadata(witness)) else { throw OperationError(code: .sourceChanged) }
            }
        }
        let copied = try fingerprint(output)
        guard copied.sha256 == hash, copied.byteCount == size else { throw OperationError(code: .verificationFailed) }
        try syncDirectory(output.deletingLastPathComponent())
    }

    static func removeStageDirectory(_ directory: URL, ownedParent: URL) throws {
        // Both names were allocated by this call. Never remove any selected file.
        let payload = directory.appendingPathComponent("copy")
        guard unlink(payload.path) == 0 || errno == ENOENT else { throw OperationError(code: .recoveryRequired) }
        guard rmdir(directory.path) == 0 || errno == ENOENT else { throw OperationError(code: .recoveryRequired) }
        let parent = directory.deletingLastPathComponent()
        // Persist cleanup in our own workspace, not the system-managed parent of
        // an itemReplacementDirectory. The empty native temp directory is OS
        // managed; publication already synced BOTH exact rename directories.
        if parent.standardizedFileURL == ownedParent.standardizedFileURL {
            do { try syncDirectory(parent) }
            catch { throw OperationError(code: .recoveryRequired) }
        }
    }

    static func atomicNewCopy(_ payload: URL, to destination: URL) throws {
        // Hold the EXACT rename directories through both durability barriers.
        // Every descriptor is closed exactly once before this method can return.
        try descriptor(payload.deletingLastPathComponent(), flags: O_EVTONLY | O_DIRECTORY) { from in
            try descriptor(destination.deletingLastPathComponent(), flags: O_EVTONLY | O_DIRECTORY) { to in
                guard try metadata(from).st_dev == metadata(to).st_dev else {
                    throw OperationError(code: .destinationUnavailable)
                }
                let flags = UInt32(RENAME_NOFOLLOW_ANY) | UInt32(RENAME_EXCL)
                guard renameatx_np(from, payload.lastPathComponent, to, destination.lastPathComponent, flags) == 0 else {
                    throw posix()
                }
                // A successful rename followed by failed sync/close is uncertain.
                // No readback may upgrade that error to a successful receipt.
                guard fsync(to) == 0, fsync(from) == 0 else { throw OperationError(code: .recoveryRequired) }
            }
        }
    }

    static func coordinatedRead<Value>(_ url: URL, _ body: (URL) throws -> Value) throws -> Value {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?, result: Result<Value, any Error>?
        coordinator.coordinate(readingItemAt: url, options: [.withoutChanges, .immediatelyAvailableMetadataOnly], error: &error) { coordinatedURL in
            result = Result {
                guard coordinatedURL.standardizedFileURL == url.standardizedFileURL else { throw OperationError(code: .accessRevoked) }
                return try body(coordinatedURL)
            }
        }
        if let error { throw error }
        guard let result else { throw OperationError(code: .accessRevoked) }
        return try result.get()
    }

    static func coordinatedPublication(source: URL, destination: URL,
                                       _ body: @escaping (URL, URL) throws -> Void) throws {
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var error: NSError?, result: Result<Void, any Error>?
        coordinator.coordinate(readingItemAt: source, options: [.withoutChanges, .immediatelyAvailableMetadataOnly],
            writingItemAt: destination, options: [], error: &error) { sourceURL, targetURL in
                result = Result {
                    guard sourceURL.standardizedFileURL == source.standardizedFileURL,
                          targetURL.standardizedFileURL == destination.standardizedFileURL else {
                        throw OperationError(code: .sourceChanged)
                    }
                    try body(sourceURL, targetURL)
                }
            }
        if let error {
            if result != nil { throw OperationError(code: .recoveryRequired) }
            throw error
        }
        guard let result else { throw OperationError(code: .recoveryRequired) }
        try result.get()
    }
}
