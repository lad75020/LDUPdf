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

nonisolated struct OutputPublicationDirectory: Sendable {
    fileprivate let url: URL
    fileprivate let handle: FileHandle
    fileprivate let mismatch: OperationErrorCode

    fileprivate init(url: URL, handle: FileHandle, mismatch: OperationErrorCode = .recoveryRequired) {
        self.url = url
        self.handle = handle
        self.mismatch = mismatch
    }
}

nonisolated struct OutputHTMLFolder: Sendable {
    fileprivate let selectionID: UUID
    fileprivate let markup: URL
    fileprivate let parent: OutputPublicationDirectory
    fileprivate let assets: OutputPublicationDirectory
}

nonisolated struct OutputHTMLTarget: Sendable {
    let folder: OutputHTMLFolder
    let page: Int?
}

nonisolated struct OutputHTMLPreparationFailure: Error {
    let name: String
    let underlying: any Error
    let possiblyRetainedFolderName: String?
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

    func validateDestination(_ destination: URL, source: URL?, directory: OutputPublicationDirectory?) throws {
        try OutputPublicationFS.validateDestination(destination, source: source, directory: directory)
    }

    func retainDestinationParent(_ destination: URL) throws -> OutputPublicationDirectory {
        try OutputPublicationFS.validateURL(destination)
        let parent = try OutputPublicationFS.retainDirectory(destination.deletingLastPathComponent())
        return .init(url: parent.url, handle: parent.handle, mismatch: .accessRevoked)
    }

    func prepareHTMLFolder(_ markup: URL, selectionID: UUID) throws -> OutputHTMLFolder {
        let parentURL = markup.deletingLastPathComponent()
        let assetName = markup.deletingPathExtension().lastPathComponent + "_files"
        let assetURL = parentURL.appendingPathComponent(assetName, isDirectory: true)
        var installedAtDestination = false
        do {
            try OutputPublicationFS.validateURL(markup)
            try OutputPublicationFS.validateURL(assetURL)
            let parent: OutputPublicationDirectory
            do { parent = try OutputPublicationFS.retainDirectory(parentURL) }
            catch let error as POSIXError where error.code == .ELOOP || error.code == .ENOTDIR {
                throw OperationError(code: .permissionDenied)
            }
            try OutputPublicationFS.validateDestination(assetURL, source: nil, directory: parent)
            do { try OutputPublicationFS.validateDestination(markup, source: nil, directory: parent) }
            catch {
                throw OutputHTMLPreparationFailure(name: markup.lastPathComponent, underlying: error,
                    possiblyRetainedFolderName: nil)
            }
            try Task.checkCancellation()
            try OutputPublicationFS.privateDirectory(root, create: false)
            let device = try OutputPublicationFS.metadata(parent.handle.fileDescriptor).st_dev
            var staging = try OutputPublicationFS.retainDirectory(root)
            if try OutputPublicationFS.metadata(staging.handle.fileDescriptor).st_dev != device {
                let replacement = try FileManager.default.url(for: .itemReplacementDirectory,
                    in: .userDomainMask, appropriateFor: markup, create: true).resolvingSymlinksInPath()
                staging = try OutputPublicationFS.retainDirectory(replacement)
            }
            let stagingFD = staging.handle.fileDescriptor
            let stagingInfo = try OutputPublicationFS.metadata(stagingFD)
            guard stagingInfo.st_dev == device else { throw OperationError(code: .destinationUnavailable) }
            guard stagingInfo.st_uid == getuid(), stagingInfo.st_mode & 0o077 == 0 else {
                throw OperationError(code: .permissionDenied)
            }
            let temporaryName = UUID().uuidString
            try Task.checkCancellation()
            guard mkdirat(stagingFD, temporaryName, 0o700) == 0 else { throw OutputPublicationFS.posix() }
            do {
                let assets = try OutputPublicationFS.retainChildDirectory(temporaryName, in: stagingFD, as: assetURL)
                let assetInfo = try OutputPublicationFS.metadata(assets.handle.fileDescriptor)
                guard assetInfo.st_dev == device, assetInfo.st_uid == getuid(), assetInfo.st_mode & 0o077 == 0 else {
                    throw OperationError(code: .permissionDenied)
                }
                try OutputPublicationFS.destinationParent(assetURL, directory: parent) { parentFD in
                    try OutputPublicationFS.validateURL(assetURL)
                    do { try OutputPublicationFS.validateDestination(markup, source: nil, directory: parent) }
                    catch {
                        throw OutputHTMLPreparationFailure(name: markup.lastPathComponent, underlying: error,
                            possiblyRetainedFolderName: nil)
                    }
                    try Task.checkCancellation()
                    try OutputPublicationFS.requireDirectoryEntry(temporaryName, in: stagingFD, matches: assets)
                    let flags = UInt32(RENAME_NOFOLLOW_ANY) | UInt32(RENAME_EXCL)
                    guard renameatx_np(stagingFD, temporaryName, parentFD, assetName, flags) == 0 else {
                        throw OutputPublicationFS.posix()
                    }
                    installedAtDestination = true
                    try OutputPublicationFS.requireDirectoryEntry(assetName, in: parentFD, matches: assets)
                    guard fsync(parentFD) == 0, fsync(stagingFD) == 0 else {
                        throw OperationError(code: .recoveryRequired)
                    }
                }
                let folder = OutputHTMLFolder(selectionID: selectionID, markup: markup, parent: parent, assets: assets)
                try OutputPublicationFS.validateHTMLFolder(folder)
                return folder
            } catch {
                throw OperationError(code: .recoveryRequired)
            }
        } catch let failure as OutputHTMLPreparationFailure { throw failure }
        catch {
            throw OutputHTMLPreparationFailure(name: assetName, underlying: error,
                possiblyRetainedFolderName: installedAtDestination ? assetName : nil)
        }
    }

    func htmlDestination(_ target: OutputHTMLTarget, selected: URL, selectionID: UUID) throws -> (URL, OutputPublicationDirectory) {
        let folder = target.folder
        guard selected.path == folder.markup.path, selectionID == folder.selectionID else {
            throw OperationError(code: .permissionDenied)
        }
        try OutputPublicationFS.validateHTMLFolder(folder)
        guard let page = target.page else { return (selected, folder.parent) }
        guard (1...100).contains(page) else { throw OperationError(code: .permissionDenied) }
        return (folder.assets.url.appendingPathComponent("page-\(page).png"), folder.assets)
    }

    func stage(_ input: OutputVerifiedFileArtifact, destination: URL, directory: OutputPublicationDirectory?) throws -> OutputPublicationStage {
        try OutputPublicationFS.validateURL(input.url)
        guard input.url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") else {
            throw OperationError(code: .permissionDenied)
        }
        try FoundationValueAdmission.hash(input.sha256)
        guard input.byteCount > 0 else { throw OperationError(code: .verificationFailed) }
        try OutputPublicationFS.privateDirectory(root, create: true)
        let directory = try makeStageDirectory(for: destination, target: directory)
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

    private func makeStageDirectory(for destination: URL, target: OutputPublicationDirectory?) throws -> URL {
        // Directory handles only inspect metadata, rename exact names and sync.
        // O_EVTONLY avoids asking the sandbox to read a selected file's folder contents.
        let device = try OutputPublicationFS.descriptor(root, flags: O_EVTONLY | O_DIRECTORY) {
            try OutputPublicationFS.metadata($0).st_dev
        }
        let targetDevice = try OutputPublicationFS.destinationParent(destination, directory: target) {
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
                expectedSource: FileAccessFingerprint, destination: URL, directory: OutputPublicationDirectory?,
                htmlFolder: OutputHTMLFolder? = nil) throws {
        try OutputPublicationFS.coordinatedPublication(source: source, destination: destination) { sourceURL, targetURL in
            if let directory, targetURL.path != destination.path { throw OperationError(code: directory.mismatch) }
            try OutputPublicationFS.requireFingerprint(sourceURL, expectedSource)
            try OutputPublicationFS.validateDestination(targetURL, source: sourceURL, directory: directory)
            try OutputPublicationFS.requireStageFingerprint(stage)
            try OutputPublicationFS.requireFingerprint(sourceURL, expectedSource)
            try OutputPublicationFS.validateDestination(targetURL, source: sourceURL, directory: directory)
            try Task.checkCancellation()
            if let htmlFolder { try OutputPublicationFS.validateHTMLFolder(htmlFolder) }
            try OutputPublicationFS.atomicNewCopy(stage.payload, to: targetURL, directory: directory)
        }
    }

    func commitCreated(_ stage: OutputPublicationStage, destination: URL, directory: OutputPublicationDirectory? = nil) throws {
        try OutputPublicationFS.requireStageFingerprint(stage)
        try OutputPublicationFS.validateDestination(destination, source: nil, directory: directory)
        try Task.checkCancellation()
        try OutputPublicationFS.atomicNewCopy(stage.payload, to: destination, directory: directory)
    }

    func verifyPublished(_ destination: URL, expected: FileAccessFingerprint, directory: OutputPublicationDirectory?,
                         htmlFolder: OutputHTMLFolder? = nil) throws {
        // A same-call check only. It cannot repair/promote a failed durability barrier.
        let actual = try OutputPublicationFS.coordinatedRead(destination) {
            if directory != nil, $0.path != destination.path { throw OperationError(code: .recoveryRequired) }
            return try OutputPublicationFS.publishedFingerprint($0, directory: directory, expected: expected)
        }
        guard actual == expected else { throw OperationError(code: .recoveryRequired) }
        if let htmlFolder { try OutputPublicationFS.validateHTMLFolder(htmlFolder) }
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
        return try opened({ Darwin.open(url.path, flags | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK, mode_t(0o600)) }, body)
    }

    static func opened<Value>(_ openDescriptor: () -> Int32, _ body: (Int32) throws -> Value) throws -> Value {
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        guard policy >= 0, setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES,
            IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF) == 0 else {
            throw OperationError(code: .destinationUnavailable)
        }
        defer { _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy) }
        let fd = openDescriptor()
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

    static func retainDirectory(_ url: URL) throws -> OutputPublicationDirectory {
        try descriptor(url, flags: O_EVTONLY | O_DIRECTORY) { try retained($0, as: url) }
    }

    static func retainChildDirectory(_ name: String, in parent: Int32, as url: URL) throws -> OutputPublicationDirectory {
        try opened({ openat(parent, name, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC) }) { fd in
            let info = try metadata(fd)
            guard info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw OperationError(code: .recoveryRequired) }
            return try retained(fd, as: url)
        }
    }

    private static func retained(_ fd: Int32, as url: URL) throws -> OutputPublicationDirectory {
        _ = try metadata(fd)
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else { throw posix() }
        return .init(url: url, handle: FileHandle(fileDescriptor: copy, closeOnDealloc: true))
    }

    static func requireDirectoryEntry(_ name: String, in parent: Int32, matches directory: OutputPublicationDirectory) throws {
        let opened = try metadata(directory.handle.fileDescriptor)
        var entry = stat()
        guard opened.st_uid == getuid(), opened.st_mode & 0o077 == 0,
              fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0, entry.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              entry.st_uid == opened.st_uid, entry.st_mode == opened.st_mode, entry.st_flags == opened.st_flags,
              entry.st_dev == opened.st_dev, entry.st_ino == opened.st_ino, entry.st_gen == opened.st_gen else {
            throw OperationError(code: .recoveryRequired)
        }
    }

    static func validateHTMLFolder(_ folder: OutputHTMLFolder) throws {
        do {
            try validateURL(folder.assets.url)
            try destinationParent(folder.markup, directory: folder.parent) { parent in
                try requireDirectoryEntry(folder.assets.url.lastPathComponent, in: parent, matches: folder.assets)
            }
        } catch { throw OperationError(code: .recoveryRequired) }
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

    static func validateDestination(_ destination: URL, source: URL?, directory: OutputPublicationDirectory? = nil) throws {
        guard destination.standardizedFileURL != source?.standardizedFileURL else { throw OperationError(code: .nameCollision) }
        if let directory {
            try destinationParent(destination, directory: directory) { parent in
                var entry = stat()
                if fstatat(parent, destination.lastPathComponent, &entry, AT_SYMLINK_NOFOLLOW) == 0 {
                    throw OperationError(code: .nameCollision)
                }
                guard errno == ENOENT else { throw posix() }
            }
        } else if try exists(destination) { throw OperationError(code: .nameCollision) }
    }

    static func destinationParent<Value>(_ destination: URL, directory: OutputPublicationDirectory?,
                                         _ body: (Int32) throws -> Value) throws -> Value {
        let parent = destination.deletingLastPathComponent()
        guard let directory else { return try descriptor(parent, flags: O_EVTONLY | O_DIRECTORY, body) }
        let name = destination.lastPathComponent
        guard parent.standardizedFileURL == directory.url.standardizedFileURL,
              !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\u{0000}") else {
            throw OperationError(code: .permissionDenied)
        }
        return try descriptor(parent, flags: O_EVTONLY | O_DIRECTORY) { witness in
            let anchored = directory.handle.fileDescriptor
            let observed = try metadata(witness), selected = try metadata(anchored)
            guard observed.st_dev == selected.st_dev, observed.st_ino == selected.st_ino,
                  observed.st_gen == selected.st_gen else {
                throw OperationError(code: directory.mismatch)
            }
            return try body(anchored)
        }
    }

    static func publishedFingerprint(_ destination: URL, directory: OutputPublicationDirectory?,
                                     expected: FileAccessFingerprint) throws -> FileAccessFingerprint {
        guard let directory else { return try fingerprint(destination, checkCancellation: false) }
        return try destinationParent(destination, directory: directory) { parent in
            let name = destination.lastPathComponent
            return try opened({ Darwin.openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC) }) { fd in
                let baseline = try metadata(fd)
                guard baseline.st_size == expected.byteCount else { throw OperationError(code: .recoveryRequired) }
                let actual = try stream(fd, baseline: baseline, copyingTo: nil, checkCancellation: false)
                var entry = stat()
                guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0, same(baseline, entry) else {
                    throw OperationError(code: .recoveryRequired)
                }
                return actual
            }
        }
    }

    static func requireStageFingerprint(_ stage: OutputPublicationStage) throws {
        guard try fingerprint(stage.payload, privateOnly: true) == stage.fingerprint else {
            throw OperationError(code: .verificationFailed)
        }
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

    static func atomicNewCopy(_ payload: URL, to destination: URL, directory: OutputPublicationDirectory? = nil) throws {
        // Hold the EXACT rename directories through both durability barriers.
        try descriptor(payload.deletingLastPathComponent(), flags: O_EVTONLY | O_DIRECTORY) { from in
            try destinationParent(destination, directory: directory) { to in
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
