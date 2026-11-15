import CryptoKit
import Darwin
import Foundation
import Synchronization
import XCTest
@testable import LDUPdf

// Source-only T100 overlay. Compile/run UNRUN. First two cases are behavior RED
// candidates on baseline + API-seams.diff; compilation failure is never RED.
nonisolated final class PlainSelectedURLTests: XCTestCase {
    func testNewCopyAcrossActualLocalVolumesPreservesSourceAndRefusesCollision() async throws {
        try await withT100Files { files in
            // Developer-owned fixture only; this is API/volume coverage, not a
            // claim that a user operated another Save panel.
            let external = URL(fileURLWithPath: "/Volumes/WDBlack4TB/.hermes/cache/scratch", isDirectory: true)
                .appendingPathComponent("LDUPdf-cross-volume-" + UUID().uuidString, isDirectory: true)
            try await t100IO {
                guard mkdir(external.path, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            let trace = T100PublicationTrace()
            do {
                let destination = external.appendingPathComponent("new-copy.bin")
                let device = try await t100IO {
                    var info = stat()
                    guard lstat(external.path, &info) == 0 else { throw POSIXError(.EIO) }
                    return UInt64(UInt32(bitPattern: info.st_dev))
                }
                XCTAssertNotEqual(device, files.sourceFingerprint.identity.volumeID, "This case requires two actual volumes")
                let publisher = OutputPublisher(grants: FileGrantStore(), privateWorkspaceURL: files.stage,
                    ioObserver: trace, diagnostics: T100Diagnostics())
                let request = files.request(destination: destination)
                let receipt = try await publisher.publish(request)
                let output = try await files.read(destination)
                XCTAssertEqual(output.bytes, files.payload)
                XCTAssertEqual(output.identity.volumeID, device)
                XCTAssertEqual(output.mode, 0o600)
                XCTAssertEqual(receipt.outputSHA256, t100Hash(output.bytes))
                XCTAssertEqual(receipt.byteCount, Int64(output.bytes.count))
                do { _ = try await publisher.publish(request); XCTFail("Existing cross-volume copy admitted") }
                catch let error as OperationError { XCTAssertEqual(error.code, .nameCollision) }
                let after = try await files.read(destination)
                XCTAssertEqual(after.identity, output.identity)
                XCTAssertEqual(after.bytes, output.bytes)
                try await files.assertOriginal()
                let inventory = try await files.stageInventory()
                XCTAssertEqual(inventory, ["candidate.bin"])
                print("CROSS_VOLUME_OBSERVED sourceDevice=\(files.sourceFingerprint.identity.volumeID) outputDevice=\(device) bytes=\(output.bytes.count)")
            } catch {
                let checkpoints = await trace.snapshot()
                let exists = await t100Exists(external.appendingPathComponent("new-copy.bin"))
                print("CROSS_VOLUME_FAILURE checkpoints=\(checkpoints) destinationExists=\(exists)")
                try? await t100IO { try FileManager.default.removeItem(at: external) }
                throw error
            }
            try await t100IO { try FileManager.default.removeItem(at: external) }
        }
    }

    func testPlainSourceSnapshotAndIndependentReadOnlyDescriptorNeedNoScopeOrBookmark() async throws {
        try await withT100Files { files in
            let probe = T100NoScopes()
            let store = FileGrantStore(scopeProvider: probe, coordinationObserver: probe)
            let source = files.sourceSelection
            XCTAssertTrue(source.bookmark.isEmpty)
            let snapshot = try await store.readSnapshot(for: source, operationID: UUID())
            XCTAssertEqual(snapshot.bytes, files.original)
            XCTAssertEqual(snapshot.fingerprint, files.sourceFingerprint)
            XCTAssertEqual(try snapshot.sourceIdentity.contentHash, t100Hash(files.original))
            let prepared = try await store.prepareReadDescriptor(for: source, operationID: UUID())
            XCTAssertEqual(prepared.fingerprint, snapshot.fingerprint)
            let duplicate = try await prepared.descriptor.duplicate()
            try await prepared.descriptor.close()
            let bytes = try await duplicate.withUnsafeFileDescriptor { fd in
                XCTAssertEqual(fcntl(fd, F_GETFL) & O_ACCMODE, O_RDONLY)
                XCTAssertNotEqual(fcntl(fd, F_GETFD) & FD_CLOEXEC, 0)
                var info = stat()
                XCTAssertEqual(fstat(fd, &info), 0)
                XCTAssertEqual(UInt64(info.st_ino), files.sourceFingerprint.identity.fileID)
                var bytes = [UInt8](repeating: 0, count: files.original.count)
                let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, $0.count, 0) }
                XCTAssertEqual(count, bytes.count)
                return Data(bytes)
            }
            XCTAssertEqual(bytes, files.original)
            try await duplicate.close()
            do { _ = try await duplicate.withUnsafeFileDescriptor { _ in true }; XCTFail("Closed owner admitted") }
            catch let error as OperationError { XCTAssertEqual(error.code, .accessRevoked) }
            let defaultRead = try await FileGrantStore().readSnapshot(for: source, operationID: UUID())
            XCTAssertEqual(defaultRead.fingerprint, files.sourceFingerprint)
            let trace = probe.values.withLock { $0 }
            XCTAssertEqual(trace.forbiddenCalls, 0)
            XCTAssertEqual(trace.nativeReads, 2)
            XCTAssertTrue(trace.offMain && trace.readOnly)
            try await files.assertOriginal()
        }
    }

    func testPlainNewCopyUsesActualBytesLeavesNoJournalAndRefusesEveryExistingDestination() async throws {
        try await withT100Files { files in
            let probe = T100NoScopes()
            let store = FileGrantStore(scopeProvider: probe)
            let publisher = files.publisher(store, provider: probe)
            let request = files.request(destination: files.output)
            let receipt = try await publisher.publish(request)
            XCTAssertEqual(receipt.outputSHA256, t100Hash(files.payload))
            XCTAssertEqual(receipt.byteCount, Int64(files.payload.count))
            XCTAssertNil(receipt.backupURL)
            let output = try await files.read(files.output)
            XCTAssertEqual(output.bytes, files.payload)
            XCTAssertEqual(output.mode, 0o600)
            XCTAssertNotEqual(output.identity, files.sourceFingerprint.identity)
            // Repeat ID, original path, ordinary existing, hard link and symlink.
            let aliases = try await files.makeAliases()
            for destination in [files.output, files.source] + aliases {
                do { _ = try await publisher.publish(files.request(destination: destination, id: request.transactionID)); XCTFail("Existing destination admitted") }
                catch let error as OperationError { XCTAssertEqual(error.code, .nameCollision) }
            }
            let inventory = try await files.stageInventory()
            XCTAssertEqual(inventory, ["candidate.bin"])
            try await files.assertOriginal()
            let after = try await files.read(files.output)
            XCTAssertEqual(after.bytes, files.payload)
            XCTAssertEqual(probe.values.withLock { $0.forbiddenCalls }, 0)
            // Exercise production default provider as well as the rejecting probe.
            let plainDefault = OutputPublisher(grants: FileGrantStore(), privateWorkspaceURL: files.stage,
                ioObserver: FileAccessNoopIOObserver(), diagnostics: T100Diagnostics())
            let second = files.root.appendingPathComponent("second.bin")
            _ = try await plainDefault.publish(files.request(destination: second))
            let secondRead = try await files.read(second)
            XCTAssertEqual(secondRead.bytes, files.payload)
        }
    }

    // Native permission refusal control, not an injected EACCES or claimed TCC proof.
    func testActualDeniedSourceAndDirectoryInputFailWithoutScope() async throws {
        if geteuid() == 0 { throw XCTSkip("Permission mode test requires an unprivileged process") }
        try await withT100Files { files in
            let probe = T100NoScopes()
            let store = FileGrantStore(scopeProvider: probe)
            try await t100IO { guard chmod(files.source.path, 0) == 0 else { throw POSIXError(.EIO) } }
            do { _ = try await store.readSnapshot(for: files.sourceSelection, operationID: UUID()); XCTFail("Unreadable source admitted") }
            catch let error as OperationError { XCTAssertEqual(error.code, .accessRevoked) }
            try await t100IO { guard chmod(files.source.path, 0o600) == 0 else { throw POSIXError(.EIO) } }
            let directory = FileAccessSelection(id: UUID(), selectedURL: files.stage, role: .sourceRead)
            do { _ = try await FileGrantStore(scopeProvider: probe).readSnapshot(for: directory, operationID: UUID()); XCTFail("Directory admitted") }
            catch let error as OperationError { XCTAssertEqual(error.code, .unsupportedContent) }
            XCTAssertEqual(probe.values.withLock { $0.forbiddenCalls }, 0)
            try await files.assertOriginal()
        }
    }

    func testCancellationAfterRealStageCleansPrivateFilesAndDoesNotPublish() async throws {
        try await withT100Files { files in
            let probe = T100NoScopes()
            let publisher = OutputPublisher(grants: FileGrantStore(scopeProvider: probe), scopeProvider: probe,
                privateWorkspaceURL: files.stage, ioObserver: T100CancelAfterStage(), diagnostics: T100Diagnostics())
            let task = Task { try await publisher.publish(files.request(destination: files.output)) }
            do { _ = try await task.value; XCTFail("Cancelled save succeeded") }
            catch let error as OperationError { XCTAssertEqual(error.code, .cancelled) }
            let inventory = try await files.stageInventory()
            XCTAssertEqual(inventory, ["candidate.bin"])
            let exists = await t100Exists(files.output)
            XCTAssertFalse(exists)
            XCTAssertEqual(probe.values.withLock { $0.forbiddenCalls }, 0)
            try await files.assertOriginal()
        }
    }
}

/// Rejects forbidden OS-boundary methods; supplies no bytes, identity or access.
private nonisolated final class T100NoScopes: FileAccessBookmarkProvider, FileAccessCoordinationObserver {
    nonisolated struct Values: Sendable { var forbiddenCalls = 0, nativeReads = 0; var offMain = true, readOnly = true }
    let values = Mutex(Values())
    var requiresSecurityScope: Bool { false }
    func resolve(_ selection: FileAccessSelection) async throws -> FileAccessResolvedSelection {
        guard selection.bookmark.isEmpty, let url = selection.selectedURL else { throw OperationError(code: .permissionDenied) }
        return FileAccessResolvedSelection(selectionID: selection.id, url: url, isStale: false)
    }
    func startAccessing(_ selection: FileAccessResolvedSelection) async throws -> Bool {
        values.withLock { $0.forbiddenCalls += 1 }; throw OperationError(code: .permissionDenied)
    }
    func stopAccessing(_ selection: FileAccessResolvedSelection) async { values.withLock { $0.forbiddenCalls += 1 } }
    func makeBookmark(for url: URL, options: URL.BookmarkCreationOptions) async throws -> Data {
        values.withLock { $0.forbiddenCalls += 1 }; throw OperationError(code: .permissionDenied)
    }
    func willReadCoordinatedSource(operationID: UUID, fileDescriptor fd: Int32) throws {
        let flags = fcntl(fd, F_GETFL), descriptorFlags = fcntl(fd, F_GETFD)
        let good = flags >= 0 && flags & O_ACCMODE == O_RDONLY && descriptorFlags >= 0 && descriptorFlags & FD_CLOEXEC != 0
        values.withLock { $0.nativeReads += 1; $0.readOnly = $0.readOnly && good; $0.offMain = $0.offMain && !Thread.isMainThread }
        guard good else { throw OperationError(code: .verificationFailed) }
    }
}
private nonisolated struct T100Diagnostics: OutputPublicationDiagnosticSink { func emit(_ value: RedactedDiagnostic) async {} }
private actor T100PublicationTrace: FileAccessIOObserver {
    private var checkpoints: [String] = []
    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws { checkpoints.append(checkpoint.rawValue) }
    func snapshot() -> [String] { checkpoints }
}
private nonisolated struct T100CancelAfterStage: FileAccessIOObserver {
    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        if checkpoint == .afterStageWrite { withUnsafeCurrentTask { $0?.cancel() }; try Task.checkCancellation() }
    }
}
private nonisolated func t100Hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
private nonisolated func t100IO<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await Task.detached(priority: .utility) { try body() }.value
}
private nonisolated func t100Exists(_ url: URL) async -> Bool { (try? await t100IO { FileManager.default.fileExists(atPath: url.path) }) ?? true }
private nonisolated struct T100Files: Sendable {
    let root: URL, source: URL, stage: URL, candidate: URL, output: URL
    let original: Data, payload: Data
    let sourceFingerprint: FileAccessFingerprint
    var sourceSelection: FileAccessSelection { FileAccessSelection(id: UUID(), selectedURL: source, role: .sourceRead) }
    func publisher(_ store: FileGrantStore, provider: any FileAccessScopeProvider) -> OutputPublisher {
        OutputPublisher(grants: store, scopeProvider: provider, privateWorkspaceURL: stage,
            ioObserver: FileAccessNoopIOObserver(), diagnostics: T100Diagnostics())
    }
    func request(destination: URL, id: UUID = UUID()) -> OutputPublicationRequest {
        OutputPublicationRequest(transactionID: id, source: sourceSelection, expectedSource: sourceFingerprint,
            destination: FileAccessSelection(id: UUID(), selectedURL: destination, role: .outputWrite),
            artifact: OutputVerifiedFileArtifact(url: candidate, sha256: t100Hash(payload), byteCount: Int64(payload.count), verificationID: UUID()), intent: .newCopy)
    }
    func read(_ url: URL) async throws -> (bytes: Data, identity: FileAccessResourceIdentity, mode: UInt16) {
        try await t100IO {
            var s = stat(); guard lstat(url.path, &s) == 0 else { throw POSIXError(.EIO) }
            return (try Data(contentsOf: url), FileAccessResourceIdentity(volumeID: UInt64(UInt32(bitPattern: s.st_dev)), fileID: UInt64(s.st_ino)), UInt16(s.st_mode & 0o7777))
        }
    }
    func assertOriginal() async throws {
        let actual = try await read(source)
        XCTAssertEqual(actual.bytes, original); XCTAssertEqual(actual.identity, sourceFingerprint.identity)
        XCTAssertEqual(t100Hash(actual.bytes), sourceFingerprint.sha256)
    }
    func stageInventory() async throws -> [String] { try await t100IO { try FileManager.default.contentsOfDirectory(atPath: stage.path).sorted() } }
    func makeAliases() async throws -> [URL] {
        try await t100IO {
            let hard = root.appendingPathComponent("hard.bin"), symbolic = root.appendingPathComponent("symbolic.bin")
            guard link(source.path, hard.path) == 0, symlink(source.path, symbolic.path) == 0 else { throw POSIXError(.EIO) }
            return [hard, symbolic]
        }
    }
    static func create() async throws -> T100Files {
        try await t100IO {
            let root = try physicalTestTemporaryDirectory().appendingPathComponent("LDUPdf-T100-" + UUID().uuidString)
            let stage = root.appendingPathComponent("private"), source = root.appendingPathComponent("source.bin")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do {
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                let original = Data("owned T100 source bytes\n".utf8), payload = Data("owned T100 new copy bytes\n".utf8)
                let candidate = stage.appendingPathComponent("candidate.bin")
                guard FileManager.default.createFile(atPath: source.path, contents: original, attributes: [.posixPermissions: 0o600]),
                      FileManager.default.createFile(atPath: candidate.path, contents: payload, attributes: [.posixPermissions: 0o600]) else { throw POSIXError(.EIO) }
                var s = stat(); guard lstat(source.path, &s) == 0 else { throw POSIXError(.EIO) }
                return T100Files(root: root, source: source, stage: stage, candidate: candidate, output: root.appendingPathComponent("output.bin"),
                    original: original, payload: payload, sourceFingerprint: FileAccessFingerprint(identity: FileAccessResourceIdentity(volumeID: UInt64(UInt32(bitPattern: s.st_dev)), fileID: UInt64(s.st_ino)), sha256: t100Hash(original), byteCount: Int64(original.count)))
            } catch { try? FileManager.default.removeItem(at: root); throw error }
        }
    }
    func cleanup() async throws { try await t100IO { _ = chmod(source.path, 0o600); try FileManager.default.removeItem(at: root) } }
}
private nonisolated func withT100Files(_ body: @Sendable (T100Files) async throws -> Void) async throws {
    let files = try await T100Files.create()
    do { try await body(files) }
    catch { try? await files.cleanup(); throw error }
    try await files.cleanup()
}
