import Darwin
import Foundation

nonisolated enum PrivateWorkspaceArtifact: String, CaseIterable, Sendable {
    case candidate, thumbnail, derivedText
}

nonisolated enum PrivateWorkspaceTerminal: String, Equatable, Sendable {
    case completed, failed, cancelled
}

nonisolated struct PrivateWorkspaceCleanupReceipt: Equatable, Sendable {
    let operationID: UUID
    let terminal: PrivateWorkspaceTerminal
    let removedArtifactCount: Int
}

/// Owns only a fresh flat operation folder and files it exclusively creates.
/// Does not adopt SessionStore revisions, publisher stages, sources or outputs.
/// Native work runs on this actor, with no suspension during namespace mutations.
actor PrivateWorkspace {
    private nonisolated struct Identity: Sendable {
        let device: dev_t
        let inode: ino_t

        init(_ value: stat) { device = value.st_dev; inode = value.st_ino }
        func matches(_ value: stat) -> Bool { device == value.st_dev && inode == value.st_ino }
    }

    private nonisolated struct Entry: Sendable {
        var descriptor: Int32
        let identity: Identity
        var byteCount: Int = 0
    }

    private let operationID: UUID
    private let parentURL: URL
    private let diagnostics: any OutputPublicationDiagnosticSink
    private var parentPath = ""
    private var childName: String?
    private var childURL: URL?
    private var parentDescriptor: Int32 = -1
    private var childDescriptor: Int32 = -1
    private var pendingDescriptor: Int32 = -1
    private var parentIdentity: Identity?
    private var childIdentity: Identity?
    private var entries: [PrivateWorkspaceArtifact: Entry] = [:]
    private var receipt: PrivateWorkspaceCleanupReceipt?
    private var recoveryRequired = false
    // Bound syscall sizes, integer arithmetic and retained storage; no extra Data copy.
    private let maximumArtifactBytes = 256 * 1_024 * 1_024
    private let maximumWorkspaceBytes = 512 * 1_024 * 1_024

    private init(operationID: UUID, parent: URL, diagnostics: any OutputPublicationDiagnosticSink) {
        self.operationID = operationID
        parentURL = parent
        self.diagnostics = diagnostics
    }

    deinit {
        // Abandonment releases descriptors, never deletes by a stale URL and never
        // issues a cleanup receipt. Transfer only raw close obligations off MainActor;
        // this bounded task is private to this owner, not a shared execution service.
        let owned = [parentDescriptor, childDescriptor, pendingDescriptor]
            + entries.values.map(\.descriptor)
        let sink = diagnostics, id = operationID
        if owned.contains(where: { $0 >= 0 }) {
            Task.detached {
                var failed = false
                for descriptor in owned where descriptor >= 0 {
                    if Darwin.close(descriptor) != 0 { failed = true }
                }
                if failed { await sink.emit(RedactedDiagnostic(operationID: id, code: .recoveryRequired)) }
            }
        }
    }

    /// Parent is an explicitly authorized, private local directory. Never deleted.
    /// Constructing the actor performs no I/O on the caller's executor.
    nonisolated static func create(operationID: UUID, under parentDirectory: URL,
                       diagnostics: any OutputPublicationDiagnosticSink) async throws -> PrivateWorkspace {
        let workspace = PrivateWorkspace(operationID: operationID, parent: parentDirectory, diagnostics: diagnostics)
        try await workspace.initialize()
        return workspace
    }

    private func initialize() async throws {
        do {
            try Task.checkCancellation()
            parentPath = try Self.admittedPath(parentURL)
            parentDescriptor = Darwin.open(parentPath,
                O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
            guard parentDescriptor >= 0 else { throw Self.nativeError(errno) }
            let parent = try Self.status(parentDescriptor)
            try Self.requirePrivate(parent, directory: true)
            try Self.requireNoACL(parentDescriptor)
            var filesystem = statfs()
            guard fstatfs(parentDescriptor, &filesystem) == 0,
                  UInt64(filesystem.f_flags) & UInt64(MNT_LOCAL) != 0 else {
                throw OperationError(code: .permissionDenied)
            }
            parentIdentity = Identity(parent)
            try Task.checkCancellation()
            let name = ".ldupdf-" + UUID().uuidString
            guard mkdirat(parentDescriptor, name, 0o700) == 0 else { throw Self.nativeError(errno) }
            // POSIX has no mkdir-and-return-FD primitive. This first identity
            // observation has a same-UID race; random naming is not a proof against it.
            childName = name
            childURL = parentURL.appendingPathComponent(name, isDirectory: true)
            let named = try Self.status(at: parentDescriptor, name: name)
            childIdentity = Identity(named)
            try Self.requirePrivate(named, directory: true)
            childDescriptor = Darwin.openat(parentDescriptor, name,
                O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
            guard childDescriptor >= 0 else { throw Self.nativeError(errno) }
            try preflight()
            try Task.checkCancellation()
        } catch {
            var code = Self.errorCode(error)
            // Required rollback ignores cancellation, but never adopts an unknown
            // mkdir/open result. If ownership cannot be established, leave it intact.
            if childName != nil {
                do {
                    if childDescriptor < 0, childIdentity != nil, let childName {
                        childDescriptor = Darwin.openat(parentDescriptor, childName,
                            O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
                    }
                    _ = try removeOwnedNamespace()
                } catch { code = .recoveryRequired }
            }
            if !closeAll() { code = .recoveryRequired }
            recoveryRequired = true
            await diagnostics.emit(RedactedDiagnostic(operationID: operationID, code: code))
            throw OperationError(code: code)
        }
    }

    /// Ephemeral local location only; not persisted authority or a diagnostic value.
    func directoryURL() async throws -> URL {
        do {
            try requireActive()
            try validateDirectories()
            guard let childURL else { throw OperationError(code: .accessRevoked) }
            return childURL
        } catch {
            let code = Self.errorCode(error)
            if code == .recoveryRequired {
                recoveryRequired = true
                _ = closeAll() // already reporting uncertainty regardless of close outcome
            }
            await diagnostics.emit(RedactedDiagnostic(operationID: operationID, code: code))
            throw OperationError(code: code)
        }
    }

    /// Three fixed flat slots, exclusively created. No replacement or path input.
    func write(_ bytes: Data, as artifact: PrivateWorkspaceArtifact) async throws -> URL {
        var created = false
        do {
            try requireActive()
            try Task.checkCancellation()
            guard entries[artifact] == nil else { throw OperationError(code: .nameCollision) }
            let used = entries.values.reduce(0) { $0 + $1.byteCount }
            guard bytes.count <= maximumArtifactBytes, used <= maximumWorkspaceBytes - bytes.count else {
                throw OperationError(code: .resourceLimit)
            }
            try preflight()
            let descriptor = Darwin.openat(childDescriptor, artifact.rawValue,
                O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
            guard descriptor >= 0 else { throw Self.nativeError(errno) }
            pendingDescriptor = descriptor
            created = true
            let initial = try Self.status(descriptor)
            entries[artifact] = Entry(descriptor: descriptor, identity: Identity(initial))
            pendingDescriptor = -1 // sole obligation transferred to the registered slot
            try Self.requirePrivate(initial, directory: false)
            try Self.requireNoACL(descriptor)
            guard initial.st_size == 0 else { throw OperationError(code: .permissionDenied) }
            try bytes.withUnsafeBytes { buffer in
                var offset = 0
                while offset < buffer.count {
                    try Task.checkCancellation()
                    guard let base = buffer.baseAddress else { throw OperationError(code: .resourceLimit) }
                    let count = min(buffer.count - offset, 1_024 * 1_024)
                    let written = Darwin.write(descriptor, base.advanced(by: offset), count)
                    if written < 0 {
                        if errno == EINTR { continue }
                        throw Self.nativeError(errno)
                    }
                    guard written > 0, written <= count else { throw OperationError(code: .recoveryRequired) }
                    offset += written
                    entries[artifact]?.byteCount = offset
                }
            }
            try Task.checkCancellation()
            try preflight()
            guard let childURL else { throw OperationError(code: .accessRevoked) }
            return childURL.appendingPathComponent(artifact.rawValue)
        } catch {
            var code = Self.errorCode(error)
            if created {
                do {
                    guard pendingDescriptor < 0 else { throw OperationError(code: .recoveryRequired) }
                    try preflight()
                    try removeArtifact(artifact)
                } catch {
                    code = .recoveryRequired
                    recoveryRequired = true
                    // All close results are checked even after the first failure.
                    if !closeAll() { code = .recoveryRequired }
                }
            }
            if code == .recoveryRequired {
                recoveryRequired = true
                _ = closeAll() // never allow a later successful receipt after close uncertainty
            }
            await diagnostics.emit(RedactedDiagnostic(operationID: operationID, code: code))
            throw OperationError(code: code)
        }
    }

    /// The worker client borrows this descriptor; the workspace remains its sole host owner.
    func creationStage() async throws -> (handle: FileHandle, identity: Data) {
        _ = try await write(Data(), as: .candidate)
        try preflight()
        guard let entry = entries[.candidate], entry.byteCount == 0 else {
            throw OperationError(code: .verificationFailed)
        }
        let value = try Self.status(entry.descriptor)
        return (FileHandle(fileDescriptor: entry.descriptor, closeOnDealloc: false), FoundationStageHostIO.identity(value))
    }

    /// Call only after the worker has drained. Reconcile the owned slot with the
    /// verified receipt before it can be offered to the existing publisher.
    func verifiedCreationStage(_ receipt: WorkerStageReceipt) throws -> URL {
        try requireActive()
        try validateDirectories()
        guard let entry = entries[.candidate], entry.byteCount == 0,
              receipt.byteCount > 0, receipt.byteCount <= Int64(maximumArtifactBytes), let childURL else {
            throw OperationError(code: .verificationFailed)
        }
        let held = try Self.status(entry.descriptor)
        guard held.st_size == receipt.byteCount else { throw OperationError(code: .verificationFailed) }
        entries[.candidate]?.byteCount = Int(receipt.byteCount)
        try preflight()
        let borrowed = FileHandle(fileDescriptor: entry.descriptor, closeOnDealloc: false)
        let data = try FoundationStageHostIO.read(borrowed, limit: receipt.byteCount)
        guard data.count == Int(receipt.byteCount), FoundationStageHostIO.hash(data) == receipt.contentHash else {
            throw OperationError(code: .verificationFailed)
        }
        try preflight()
        return childURL.appendingPathComponent(PrivateWorkspaceArtifact.candidate.rawValue)
    }

    /// Cancellation never aborts required cleanup. Failed caller dispositions are
    /// preserved; a cancelled completed caller cannot receive a completed receipt.
    func finish(after terminal: PrivateWorkspaceTerminal) async throws -> PrivateWorkspaceCleanupReceipt {
        if let receipt { return receipt } // historical only; never touch a reused path
        do {
            try requireActive()
            let removed = try removeOwnedNamespace()
            guard closeAll() else { throw OperationError(code: .recoveryRequired) }
            let disposition: PrivateWorkspaceTerminal = terminal == .completed && Task.isCancelled ? .cancelled : terminal
            let result = PrivateWorkspaceCleanupReceipt(operationID: operationID, terminal: disposition,
                removedArtifactCount: removed)
            receipt = result
            return result
        } catch {
            recoveryRequired = true // retire before the diagnostic sink can suspend
            _ = closeAll() // either result remains a recovery failure; never a receipt
            await diagnostics.emit(RedactedDiagnostic(operationID: operationID, code: .recoveryRequired))
            throw OperationError(code: .recoveryRequired)
        }
    }

    private func requireActive() throws {
        guard !recoveryRequired else { throw OperationError(code: .recoveryRequired) }
        guard receipt == nil, childDescriptor >= 0 else { throw OperationError(code: .accessRevoked) }
    }

    private func validateDirectories() throws {
        guard parentDescriptor >= 0, childDescriptor >= 0,
              let parentIdentity, let childIdentity, let childName else {
            throw OperationError(code: .permissionDenied)
        }
        // Reopen the ORIGINAL physical path with kernel no-follow for ALL components.
        // A held parent FD alone would incorrectly authorize a renamed namespace.
        var witness = Darwin.open(parentPath,
            O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard witness >= 0 else { throw Self.nativeError(errno) }
        let observed: stat
        do { observed = try Self.status(witness) }
        catch {
            try Self.close(&witness)
            throw error
        }
        try Self.close(&witness)
        let heldParent = try Self.status(parentDescriptor)
        guard parentIdentity.matches(observed), parentIdentity.matches(heldParent) else {
            throw OperationError(code: .recoveryRequired)
        }
        try Self.requirePrivate(observed, directory: true)
        try Self.requirePrivate(heldParent, directory: true)
        try Self.requireNoACL(parentDescriptor)
        let held = try Self.status(childDescriptor)
        let named = try Self.status(at: parentDescriptor, name: childName)
        guard childIdentity.matches(held), childIdentity.matches(named) else {
            throw OperationError(code: .recoveryRequired)
        }
        try Self.requirePrivate(held, directory: true)
        try Self.requirePrivate(named, directory: true)
        try Self.requireNoACL(childDescriptor)
    }

    /// Validate EVERYTHING before deleting ANYTHING. Unknown entries, changed
    /// identities, aliases or permissions do not confer partial deletion authority.
    private func preflight() throws {
        try validateDirectories()
        let expected = Set(entries.keys.map(\.rawValue))
        guard try directoryNames() == expected else { throw OperationError(code: .permissionDenied) }
        for artifact in PrivateWorkspaceArtifact.allCases {
            if let entry = entries[artifact] { try validateEntry(entry, name: artifact.rawValue) }
        }
    }

    private func validateEntry(_ entry: Entry, name: String) throws {
        guard entry.descriptor >= 0 else { throw OperationError(code: .recoveryRequired) }
        let held = try Self.status(entry.descriptor)
        let named = try Self.status(at: childDescriptor, name: name)
        guard entry.identity.matches(held), entry.identity.matches(named),
              held.st_size == off_t(entry.byteCount), named.st_size == off_t(entry.byteCount) else {
            throw OperationError(code: .recoveryRequired)
        }
        try Self.requirePrivate(held, directory: false)
        try Self.requirePrivate(named, directory: false)
        try Self.requireNoACL(entry.descriptor)
    }

    private func removeArtifact(_ artifact: PrivateWorkspaceArtifact) throws {
        guard let entry = entries[artifact] else { throw OperationError(code: .recoveryRequired) }
        try validateEntry(entry, name: artifact.rawValue)
        // Darwin unlinkat has no inode-conditional form. The adjacent checks
        // detect prior replacement; they do not exclude all concurrent same-UID swaps.
        guard unlinkat(childDescriptor, artifact.rawValue, 0) == 0 else { throw Self.nativeError(errno) }
        let removed = try Self.status(entry.descriptor)
        guard entry.identity.matches(removed), removed.st_nlink == 0 else {
            throw OperationError(code: .recoveryRequired)
        }
        var descriptor = entry.descriptor
        entries[artifact]?.descriptor = -1 // never retry close, even after EINTR
        try Self.close(&descriptor)
        entries.removeValue(forKey: artifact)
    }

    private func removeOwnedNamespace() throws -> Int {
        try preflight()
        let count = entries.count
        for artifact in PrivateWorkspaceArtifact.allCases where entries[artifact] != nil {
            try preflight() // recheck all remaining entries at each destructive boundary
            try removeArtifact(artifact)
        }
        try preflight() // must be the same, now empty, directory
        guard let childName, let childIdentity,
              unlinkat(parentDescriptor, childName, AT_REMOVEDIR) == 0 else {
            throw OperationError(code: .recoveryRequired)
        }
        let removed = try Self.status(childDescriptor)
        // APFS retains the directory's link count on an open, removed directory.
        // Observe the exact parent/name after successful rmdir instead of treating
        // that retained count as evidence that deletion failed.
        var named = stat()
        errno = 0
        let namedResult = fstatat(parentDescriptor, childName, &named, AT_SYMLINK_NOFOLLOW)
        let absence = errno
        guard childIdentity.matches(removed), namedResult == -1, absence == ENOENT else {
            throw OperationError(code: .recoveryRequired)
        }
        return count
    }

    private func directoryNames() throws -> Set<String> {
        // A fresh open description avoids sharing a stale readdir offset via dup().
        var scan = Darwin.openat(childDescriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard scan >= 0 else { throw Self.nativeError(errno) }
        guard let stream = fdopendir(scan) else {
            let failure = errno
            try Self.close(&scan)
            throw Self.nativeError(failure)
        }
        let result = Result<Set<String>, Error> {
            var names = Set<String>()
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { throw Self.nativeError(errno) }
                    return names
                }
                let length = Int(entry.pointee.d_namlen)
                guard length > 0, length <= Int(NAME_MAX) else { throw OperationError(code: .permissionDenied) }
                let name: String? = withUnsafeBytes(of: entry.pointee.d_name) { nameBytes in
                    guard length < nameBytes.count, nameBytes[length] == 0 else { return nil }
                    return String(bytes: nameBytes.prefix(length), encoding: .utf8)
                }
                guard let name else { throw OperationError(code: .permissionDenied) }
                if name == "." || name == ".." { continue }
                guard PrivateWorkspaceArtifact(rawValue: name) != nil, names.insert(name).inserted,
                      names.count <= PrivateWorkspaceArtifact.allCases.count else {
                    throw OperationError(code: .permissionDenied)
                }
            }
        }
        // fdopendir owns scan; closedir is its sole close obligation.
        guard closedir(stream) == 0 else { throw OperationError(code: .recoveryRequired) }
        return try result.get()
    }

    /// Returns false if ANY checked close failed. Ownership is cleared before
    /// close: an interrupted close may have already released/reused that number.
    private func closeAll() -> Bool {
        var succeeded = true
        for artifact in PrivateWorkspaceArtifact.allCases {
            if var entry = entries[artifact] {
                entries[artifact]?.descriptor = -1
                do { try Self.close(&entry.descriptor) } catch { succeeded = false }
            }
        }
        for key in [0, 1, 2] {
            do {
                switch key {
                case 0: try Self.close(&pendingDescriptor)
                case 1: try Self.close(&childDescriptor)
                default: try Self.close(&parentDescriptor)
                }
            } catch { succeeded = false }
        }
        return succeeded
    }

    private nonisolated static func admittedPath(_ url: URL) throws -> String {
        guard url.isFileURL, url.baseURL == nil,
              let components = URLComponents(string: url.absoluteString),
              components.host == nil || components.host == "",
              components.user == nil, components.password == nil, components.port == nil,
              components.query == nil, components.fragment == nil else {
            throw OperationError(code: .permissionDenied)
        }
        let path = components.path
        guard path.hasPrefix("/"), path.utf8.count < Int(PATH_MAX), !path.utf8.contains(0),
              !path.contains("\\"), !path.contains("//"),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw OperationError(code: .permissionDenied)
        }
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    private nonisolated static func status(_ descriptor: Int32) throws -> stat {
        var value = stat()
        guard fstat(descriptor, &value) == 0 else { throw nativeError(errno) }
        return value
    }

    private nonisolated static func status(at parent: Int32, name: String) throws -> stat {
        var value = stat()
        guard fstatat(parent, name, &value, AT_SYMLINK_NOFOLLOW) == 0 else { throw nativeError(errno) }
        return value
    }

    private nonisolated static func requirePrivate(_ value: stat, directory: Bool) throws {
        let type = mode_t(directory ? S_IFDIR : S_IFREG)
        let permissions: mode_t = directory ? 0o700 : 0o600
        guard value.st_mode & mode_t(S_IFMT) == type,
              value.st_uid == geteuid(), value.st_mode & 0o7777 == permissions,
              (directory ? value.st_nlink >= 2 : value.st_nlink == 1) else {
            throw OperationError(code: .permissionDenied)
        }
    }

    private nonisolated static func requireNoACL(_ descriptor: Int32) throws {
        // POSIX mode bits alone do not exclude inherited extended ACL grants.
        // Query a successful fd metadata snapshot explicitly: acl_get_fd_np alone
        // can return NULL both for an absent ACL and for an actual retrieval error.
        guard let security = filesec_init() else { throw OperationError(code: .resourceLimit) }
        defer { filesec_free(security) } // this native free returns void
        var metadata = stat()
        guard fstatx_np(descriptor, &metadata, security) == 0 else { throw nativeError(errno) }
        var present: Int32 = 0
        guard filesec_query_property(security, FILESEC_ACL, &present) == 0 else { throw nativeError(errno) }
        if present == 0 { return }
        var copiedACL: acl_t?
        guard filesec_get_property(security, FILESEC_ACL, &copiedACL) == 0,
              let acl = copiedACL else { throw nativeError(errno) }
        let valid = acl_valid(acl) == 0
        var entry: acl_entry_t?
        errno = 0
        let found = acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry)
        let failure = errno
        guard acl_free(UnsafeMutableRawPointer(acl)) == 0 else { throw OperationError(code: .recoveryRequired) }
        // Darwin reports an empty, valid ACL as -1/EINVAL. Refuse any entry,
        // unsupported retrieval or uncertainty; never strip/repair an existing ACL.
        guard valid, found == -1, failure == EINVAL else { throw OperationError(code: .permissionDenied) }
    }

    private nonisolated static func close(_ descriptor: inout Int32) throws {
        let owned = descriptor
        descriptor = -1
        if owned >= 0, Darwin.close(owned) != 0 { throw OperationError(code: .recoveryRequired) }
    }

    private nonisolated static func nativeError(_ failure: Int32) -> OperationError {
        let code: OperationErrorCode
        switch failure {
        case EEXIST: code = .nameCollision
        case ENOSPC, EDQUOT: code = .diskFull
        case EMFILE, ENFILE, ENOMEM, EFBIG: code = .resourceLimit
        default: code = .permissionDenied
        }
        return OperationError(code: code)
    }

    private nonisolated static func errorCode(_ error: any Error) -> OperationErrorCode {
        if let closed = error as? OperationError { return closed.code }
        if error is CancellationError { return .cancelled }
        return .permissionDenied
    }
}
