import CryptoKit
import Darwin
import Dispatch
import Foundation
import Synchronization
import XCTest
@testable import LDUPdf

// T010 RED preparation. Execution UNRUN. These tests use only newly owned files.
// Scope probes substitute OS authority, never snapshot bytes, identities or FDs.
nonisolated final class FileGrantStoreTests: XCTestCase {
    func testExplicitSourceSelectionCreatesReadOnlySecurityScopedReopenBookmark() async throws {
        try await withT010Files { files in
            let scopes = T010Scopes(bookmarkURLs: [files.source])
            let store = FileGrantStore(scopeProvider: scopes)
            let grant = try await store.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .deliberateReopen, expiryPolicy: .session, operationID: UUID())
            let identity = try await files.identity(at: files.source)
            XCTAssertEqual(grant.schemaVersion, FileGrant.currentSchemaVersion)
            XCTAssertEqual(grant.role, .sourceRead)
            XCTAssertEqual(grant.selectedResourceIdentity, identity)
            XCTAssertFalse(try XCTUnwrap(grant.bookmarkData).isEmpty)
            XCTAssertFalse(grant.stale)
            XCTAssertEqual(grant.acquisitionCount, 0)
            let trace = await scopes.trace()
            XCTAssertEqual(trace.created.count, 1)
            XCTAssertEqual(trace.created.first?.url, files.source)
            XCTAssertTrue(trace.created.first?.options.contains(.withSecurityScope) == true)
            XCTAssertTrue(trace.created.first?.options.contains(.securityScopeAllowOnlyReadAccess) == true)
            try await files.assertOriginals()
            await t010Balanced(scopes)
        }
    }

    func testOutputAndFolderBookmarksDoNotRequestReadOnlySourceAuthority() async throws {
        for role in [FileGrantRole.outputWrite, .folderWrite] {
            try await withT010Files { files in
                let selected = role == .folderWrite ? files.selectedDirectory : files.source
                let scopes = T010Scopes(bookmarkURLs: [selected])
                let store = FileGrantStore(scopeProvider: scopes)
                let grant = try await store.createGrant(for: selected, role: role,
                    bookmarkPolicy: .deliberateReopen, expiryPolicy: .session, operationID: UUID())
                XCTAssertEqual(grant.role, role)
                let trace = await scopes.trace()
                XCTAssertEqual(trace.created.map(\.url), [selected])
                XCTAssertTrue(trace.created.first?.options.contains(.withSecurityScope) == true)
                XCTAssertFalse(trace.created.first?.options.contains(.securityScopeAllowOnlyReadAccess) == true)
                try await files.assertOriginals()
                await t010Balanced(scopes)
            }
        }
    }

    func testOperationOnlyGrantKeepsBookmarkOutOfPersistableValue() async throws {
        try await withT010Files { files in
            let scopes = T010Scopes(bookmarkURLs: [files.source])
            let store = FileGrantStore(scopeProvider: scopes)
            let operationID = UUID()
            let grant = try await store.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .operationOnly, expiryPolicy: .operation, operationID: operationID)
            XCTAssertNil(grant.bookmarkData)
            let snapshot = try await store.readSnapshot(for: grant, operationID: operationID)
            XCTAssertEqual(snapshot.bytes, files.original)
            let restarted = FileGrantStore(scopeProvider: scopes)
            let result = await t010Result { try await restarted.readSnapshot(for: grant, operationID: operationID) }
            t010Error(result, .accessRevoked)
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testDeliberateReopenGrantResolvesInFreshStore() async throws {
        try await withT010Files { files in
            let scopes = T010Scopes(bookmarkURLs: [files.source])
            let creator = FileGrantStore(scopeProvider: scopes)
            let grant = try await creator.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .deliberateReopen, expiryPolicy: .session, operationID: UUID())
            let reopened = FileGrantStore(scopeProvider: scopes)
            let snapshot = try await reopened.readSnapshot(for: grant, operationID: UUID())
            XCTAssertEqual(snapshot.bytes, files.original)
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testDomainSnapshotBindsActualHashAndResourceIdentity() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes()
            let native = T010NativeProbe(leaseState: scopes.leaseState, selectedID: grant.grantID)
            let store = FileGrantStore(scopeProvider: scopes, coordinationObserver: native)
            let snapshot = try await store.readSnapshot(for: grant, operationID: UUID())
            let expected = try await files.fingerprint(at: files.source)
            let identity = try snapshot.sourceIdentity
            XCTAssertEqual(snapshot.bytes, files.original)
            XCTAssertEqual(snapshot.fingerprint, expected)
            XCTAssertEqual(identity.resourceIdentifier, grant.selectedResourceIdentity)
            XCTAssertEqual(identity.contentHash, t010Hash(snapshot.bytes))
            let calls = native.observations()
            XCTAssertEqual(calls.count, 1)
            XCTAssertTrue(calls.allSatisfy { !$0.onMainThread && $0.flags & O_ACCMODE == O_RDONLY })
            XCTAssertTrue(calls.allSatisfy { ($0.activeScopeCount ?? 0) > 0 })
            for call in calls {
                let flagsAfterRead = fcntl(call.fd, F_GETFD)
                let readError = errno
                XCTAssertEqual(flagsAfterRead, -1, "Snapshot must close its temporary read descriptor")
                XCTAssertEqual(readError, EBADF)
            }
            try await files.assertOriginals()
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testSourceReadUsesSupportedRestrictivePolicies() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let native = T010NativeProbe()
            let store = FileGrantStore(scopeProvider: T010Scopes(), coordinationObserver: native)
            let snapshot = try await store.readSnapshot(for: grant, operationID: UUID())
            XCTAssertEqual(snapshot.bytes, files.original)
            let observations = native.observations()
            XCTAssertEqual(observations.count, 1)
            XCTAssertTrue(observations.allSatisfy {
                $0.automountPolicy == IOPOL_VFS_TRIGGER_RESOLVE_OFF &&
                $0.materializePolicy == IOPOL_MATERIALIZE_DATALESS_FILES_OFF
            })
            // Automount resolution is a process policy, not a supported thread policy.
            XCTAssertEqual(getiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS),
                IOPOL_VFS_TRIGGER_RESOLVE_OFF)
        }
    }

    func testEqualBytesInDistinctFilesHaveDifferentResourceIdentity() async throws {
        try await withT010Files { files in
            let scopes = T010Scopes()
            let store = FileGrantStore(scopeProvider: scopes)
            let firstGrant = try await files.grant()
            let secondGrant = try await files.grant(at: files.replica)
            let first = try await store.readSnapshot(for: firstGrant, operationID: UUID())
            let second = try await store.readSnapshot(for: secondGrant, operationID: UUID())
            let firstIdentity = try first.sourceIdentity
            let secondIdentity = try second.sourceIdentity
            XCTAssertEqual(firstIdentity.contentHash, secondIdentity.contentHash)
            XCTAssertNotEqual(firstIdentity.resourceIdentifier, secondIdentity.resourceIdentifier)
            await t010Balanced(scopes, required: [firstGrant.grantID, secondGrant.grantID])
        }
    }

    func testResolvedSelectionIDMismatchIsRefusedBeforeStart() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes(resolvedID: UUID())
            let io = T010IOProbe(scopes: scopes, selectedID: grant.grantID)
            let store = FileGrantStore(scopeProvider: scopes, ioObserver: io)
            let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
            t010Error(result, .permissionDenied)
            let trace = await scopes.trace()
            let events = await io.events()
            XCTAssertEqual(trace.resolved, [grant.grantID])
            XCTAssertTrue(trace.attempted.isEmpty)
            XCTAssertTrue(events.isEmpty)
            await t010Balanced(scopes)
        }
    }

    func testBookmarkResolvingToDifferentResourceDoesNotReadOrWidenGrant() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes(resolvedURL: files.other)
            let native = T010NativeProbe()
            let store = FileGrantStore(scopeProvider: scopes, coordinationObserver: native)
            let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
            t010Error(result, .sourceChanged)
            XCTAssertTrue(native.observations().isEmpty)
            let trace = await scopes.trace()
            XCTAssertEqual(trace.resolved, [grant.grantID])
            XCTAssertTrue(trace.startedURLs.allSatisfy { $0 == files.other })
            try await files.assertOriginals()
            await t010Balanced(scopes)
        }
    }

    func testIdenticalBytesAtReplacedPathDoNotSatisfySelectedIdentity() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            try await files.replaceSourceWithSameBytes()
            let scopes = T010Scopes()
            let store = FileGrantStore(scopeProvider: scopes)
            let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
            t010Error(result, .sourceChanged)
            let current = try await files.identity(at: files.source)
            XCTAssertNotEqual(current, grant.selectedResourceIdentity)
            await t010Balanced(scopes)
        }
    }

    func testSourceReplacedAfterAcquisitionCannotUseEarlierPathIdentity() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes()
            let io = T010IOProbe(scopes: scopes, selectedID: grant.grantID,
                beforeRead: { try await files.replaceSourceWithSameBytes() })
            let store = FileGrantStore(scopeProvider: scopes, ioObserver: io)
            let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
            t010Error(result, .sourceChanged)
            let events = await io.events()
            XCTAssertEqual(events.map(\.checkpoint), [.beforeSourceRead])
            XCTAssertTrue(events.allSatisfy { $0.active > 0 })
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testOutputAndFolderRolesCannotBeUsedAsSourceRead() async throws {
        for role in [FileGrantRole.outputWrite, .folderWrite] {
            try await withT010Files { files in
                let grant = try await files.grant(role: role)
                let scopes = T010Scopes()
                let store = FileGrantStore(scopeProvider: scopes)
                let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
                t010Error(result, .permissionDenied)
                let trace = await scopes.trace()
                XCTAssertTrue(trace.resolved.isEmpty)
                XCTAssertTrue(trace.attempted.isEmpty)
                await t010Balanced(scopes)
            }
        }
    }

    func testDeniedScopeNeverReadsOrStopsUnacquiredAuthority() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes(denied: true)
            let io = T010IOProbe(scopes: scopes, selectedID: grant.grantID)
            let store = FileGrantStore(scopeProvider: scopes, ioObserver: io)
            let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
            t010Error(result, .permissionDenied)
            let trace = await scopes.trace()
            let events = await io.events()
            XCTAssertEqual(trace.attempted, [grant.grantID])
            XCTAssertTrue(trace.started.isEmpty)
            XCTAssertTrue(trace.stopped.isEmpty)
            XCTAssertTrue(events.isEmpty)
        }
    }

    func testStaleResolutionRequiresExplicitRenewalBeforeStart() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes(stale: true)
            let store = FileGrantStore(scopeProvider: scopes)
            let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
            t010Error(result, .accessRevoked)
            let trace = await scopes.trace()
            XCTAssertEqual(trace.resolved, [grant.grantID])
            XCTAssertTrue(trace.attempted.isEmpty)
            XCTAssertTrue(trace.created.isEmpty, "Reading may not silently renew a stale bookmark")
            await t010Balanced(scopes)
        }
    }

    func testPersistedStaleAndExpiredGrantsAreRejectedBeforeResolution() async throws {
        for stale in [false, true] {
            try await withT010Files { files in
                let grant = try await files.grant(stale: stale,
                    expiry: stale ? .session : .until(Date(timeIntervalSince1970: 1)))
                let scopes = T010Scopes()
                let store = FileGrantStore(scopeProvider: scopes)
                let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
                t010Error(result, .accessRevoked)
                let trace = await scopes.trace()
                XCTAssertTrue(trace.resolved.isEmpty)
                XCTAssertTrue(trace.attempted.isEmpty)
            }
        }
    }

    func testExplicitReselectionRenewsSameIdentityAndPreservesGrantRole() async throws {
        try await withT010Files { files in
            let grant = try await files.grant(stale: true)
            let scopes = T010Scopes(bookmarkURLs: [files.source])
            let store = FileGrantStore(scopeProvider: scopes)
            let renewed = try await store.renew(grant, explicitlyReselectedURL: files.source, operationID: UUID())
            XCTAssertEqual(renewed.grantID, grant.grantID)
            XCTAssertEqual(renewed.role, grant.role)
            XCTAssertEqual(renewed.selectedResourceIdentity, grant.selectedResourceIdentity)
            XCTAssertEqual(renewed.expiryPolicy, grant.expiryPolicy)
            XCTAssertFalse(renewed.stale)
            XCTAssertNotNil(renewed.bookmarkData)
            XCTAssertEqual(renewed.acquisitionCount, 0)
            let snapshot = try await store.readSnapshot(for: renewed, operationID: UUID())
            XCTAssertEqual(snapshot.bytes, files.original)
            let trace = await scopes.trace()
            XCTAssertEqual(trace.created.map(\.url), [files.source])
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testRenewalCannotSubstituteDifferentFileOrParentDirectory() async throws {
        for useParent in [false, true] {
            try await withT010Files { files in
                let grant = try await files.grant(stale: true)
                let scopes = T010Scopes()
                let store = FileGrantStore(scopeProvider: scopes)
                let selected = useParent ? files.selectedDirectory : files.replica
                let result = await t010Result {
                    try await store.renew(grant, explicitlyReselectedURL: selected, operationID: UUID())
                }
                t010Error(result, .sourceChanged)
                let trace = await scopes.trace()
                XCTAssertTrue(trace.created.isEmpty)
                try await files.assertOriginals()
                await t010Balanced(scopes)
            }
        }
    }

    func testResolvePermissionErrorDoesNotStartFallbackScope() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes(resolveError: .EACCES)
            let store = FileGrantStore(scopeProvider: scopes)
            let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
            t010Error(result, .accessRevoked)
            let trace = await scopes.trace()
            XCTAssertEqual(trace.resolved, [grant.grantID])
            XCTAssertTrue(trace.attempted.isEmpty)
            await t010Balanced(scopes)
        }
    }

    func testLeafSymlinkIsRefusedEvenWhenTargetMatchesSelectedIdentity() async throws {
        try await t010AssertUnsafeResolvedPath(.leafSymlink)
    }

    func testSymlinkDirectoryTraversalIsRefused() async throws {
        try await t010AssertUnsafeResolvedPath(.directorySymlink)
    }

    func testDotDotTraversalIsRefusedWithoutStandardizingIntoAuthority() async throws {
        try await t010AssertUnsafeResolvedPath(.dotDot)
    }

    func testDirectoryCannotBeImportedAsSourceFile() async throws {
        try await withT010Files { files in
            let grant = try await files.grant(at: files.selectedDirectory)
            let scopes = T010Scopes()
            let store = FileGrantStore(scopeProvider: scopes)
            let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
            t010Error(result, .unsupportedContent)
            await t010Balanced(scopes)
        }
    }

    func testNativeReadFailureClosesOpenedDescriptorAndReleasesScope() async throws {
        try await t010AssertNativeFailure(.denied, expected: .accessRevoked)
    }

    func testNativeCancellationClosesOpenedDescriptorAndReleasesScope() async throws {
        try await t010AssertNativeFailure(.cancelled, expected: .cancelled)
    }

    func testReadCheckpointRunsWithActiveLeaseAndOriginalOperationID() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes()
            let io = T010IOProbe(scopes: scopes, selectedID: grant.grantID)
            let store = FileGrantStore(scopeProvider: scopes, ioObserver: io)
            let operationID = UUID()
            _ = try await store.readSnapshot(for: grant, operationID: operationID)
            let events = await io.events()
            XCTAssertEqual(events.map(\.checkpoint), [.beforeSourceRead])
            XCTAssertEqual(events.map(\.operationID), [operationID])
            XCTAssertTrue(events.allSatisfy { $0.active > 0 })
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testCoordinatedReadWaitsForActualConflictingFileCoordinatorWriter() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes()
            let barrier = T010WriterBarrier()
            let native = T010NativeProbe(writer: barrier)
            let store = FileGrantStore(scopeProvider: scopes, coordinationObserver: native)
            try await barrier.begin(at: files.source)
            let read = Task { await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) } }
            // Give an uncoordinated reader an opportunity to expose itself. This is
            // a bounded contention smoke check; native source review remains required.
            try? await Task.sleep(for: .milliseconds(150))
            barrier.release()
            let result = await read.value
            if let snapshot = t010Success(result) { XCTAssertEqual(snapshot.bytes, files.original) }
            let observations = native.observations()
            XCTAssertEqual(observations.count, 1)
            XCTAssertTrue(observations.allSatisfy { !$0.writerActive && !$0.onMainThread })
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testPreparedDescriptorIsReadOnlyAndReadsActualSelectedBytes() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes()
            let native = T010NativeProbe(leaseState: scopes.leaseState, selectedID: grant.grantID)
            let store = FileGrantStore(scopeProvider: scopes, coordinationObserver: native)
            let prepared = try await store.prepareReadDescriptor(for: grant, operationID: UUID())
            let result = await t010Result {
                try await prepared.descriptor.withUnsafeFileDescriptor { fd in
                    let flags = fcntl(fd, F_GETFL)
                    XCTAssertGreaterThanOrEqual(flags, 0)
                    XCTAssertEqual(flags & O_ACCMODE, O_RDONLY)
                    XCTAssertNotEqual(fcntl(fd, F_GETFD) & FD_CLOEXEC, 0)
                    var byte: UInt8 = 42
                    let written = Darwin.write(fd, &byte, 1)
                    let writeError = errno
                    XCTAssertEqual(written, -1)
                    XCTAssertEqual(writeError, EBADF)
                    return try t010Pread(fd, count: files.original.count)
                }
            }
            try await prepared.descriptor.close()
            if let bytes = t010Success(result) { XCTAssertEqual(bytes, files.original) }
            let expected = try await files.fingerprint(at: files.source)
            XCTAssertEqual(prepared.fingerprint, expected)
            XCTAssertEqual(prepared.sourceIdentity.resourceIdentifier, grant.selectedResourceIdentity)
            XCTAssertEqual(prepared.sourceIdentity.contentHash, t010Hash(files.original))
            let calls = native.observations()
            XCTAssertEqual(calls.count, 1)
            XCTAssertTrue(calls.allSatisfy { ($0.activeScopeCount ?? 0) > 0 && !$0.onMainThread })
            try await files.assertOriginals()
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testDuplicateDescriptorSurvivesOriginalCloseAndOwnsIndependentLifetime() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes()
            let store = FileGrantStore(scopeProvider: scopes)
            let prepared = try await store.prepareReadDescriptor(for: grant, operationID: UUID())
            let duplicateResult = await t010Result { try await prepared.descriptor.duplicate() }
            try await prepared.descriptor.close()
            guard let duplicate = t010Success(duplicateResult) else { return }
            let raw = try await duplicate.withUnsafeFileDescriptor { $0 }
            let bytes = await t010Result {
                try await duplicate.withUnsafeFileDescriptor { fd in
                    XCTAssertEqual(fcntl(fd, F_GETFL) & O_ACCMODE, O_RDONLY)
                    XCTAssertNotEqual(fcntl(fd, F_GETFD) & FD_CLOEXEC, 0)
                    return try t010Pread(fd, count: files.original.count)
                }
            }
            try await duplicate.close()
            try await duplicate.close() // Idempotent close may not close a recycled fd.
            let flagsAfterClose = fcntl(raw, F_GETFD)
            let closeError = errno
            XCTAssertEqual(flagsAfterClose, -1)
            XCTAssertEqual(closeError, EBADF)
            if let actual = t010Success(bytes) { XCTAssertEqual(actual, files.original) }
            let closed = await t010Result { try await prepared.descriptor.duplicate() }
            t010Error(closed, .accessRevoked)
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testClosedDescriptorCannotBeBorrowedAgain() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes()
            let store = FileGrantStore(scopeProvider: scopes)
            let prepared = try await store.prepareReadDescriptor(for: grant, operationID: UUID())
            try await prepared.descriptor.close()
            let result = await t010Result {
                try await prepared.descriptor.withUnsafeFileDescriptor { _ in true }
            }
            t010Error(result, .accessRevoked)
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testDescriptorPreparationCancellationClosesUnreturnedDescriptor() async throws {
        try await t010AssertNativeFailure(.cancelled, expected: .cancelled, prepareDescriptor: true)
    }

    func testDescriptorPreparationPermissionFailureClosesUnreturnedDescriptor() async throws {
        try await t010AssertNativeFailure(.denied, expected: .accessRevoked, prepareDescriptor: true)
    }

    func testDescriptorPreparationRejectsWriteRoleBeforeResolution() async throws {
        try await withT010Files { files in
            let grant = try await files.grant(role: .outputWrite)
            let scopes = T010Scopes()
            let store = FileGrantStore(scopeProvider: scopes)
            let result = await t010Result { try await store.prepareReadDescriptor(for: grant, operationID: UUID()) }
            t010Error(result, .permissionDenied)
            let trace = await scopes.trace()
            XCTAssertTrue(trace.resolved.isEmpty)
            XCTAssertTrue(trace.attempted.isEmpty)
        }
    }

    func testDescriptorPreparationEnforcesDeniedStaleIdentityAndTraversalPolicies() async throws {
        for refusal in T010DescriptorRefusal.allCases {
            try await withT010Files { files in
                let grant = try await files.grant(stale: refusal == .persistedStale)
                let resolvedURL: URL?
                switch refusal {
                case .identity: resolvedURL = files.replica
                case .traversal: resolvedURL = try await files.unsafePath(.directorySymlink)
                default: resolvedURL = nil
                }
                let scopes = T010Scopes(resolvedURL: resolvedURL, denied: refusal == .denied,
                    stale: refusal == .resolvedStale)
                let native = T010NativeProbe()
                let store = FileGrantStore(scopeProvider: scopes, coordinationObserver: native)
                let result = await t010Result { try await store.prepareReadDescriptor(for: grant, operationID: UUID()) }
                let expected: OperationErrorCode
                switch refusal {
                case .denied, .traversal: expected = .permissionDenied
                case .persistedStale, .resolvedStale: expected = .accessRevoked
                case .identity: expected = .sourceChanged
                }
                t010Error(result, expected)
                XCTAssertTrue(native.observations().isEmpty)
                try await files.assertOriginals()
                await t010Balanced(scopes)
            }
        }
    }

    func testBorrowErrorDoesNotLoseDescriptorOwnership() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes()
            let store = FileGrantStore(scopeProvider: scopes)
            let prepared = try await store.prepareReadDescriptor(for: grant, operationID: UUID())
            let failure: Result<Bool, any Error> = await t010Result {
                try await prepared.descriptor.withUnsafeFileDescriptor { _ -> Bool in throw POSIXError(.EIO) }
            }
            switch failure {
            case .success: XCTFail("Expected callback error")
            case .failure(let error): XCTAssertEqual((error as? POSIXError)?.code, .EIO)
            }
            let read = await t010Result {
                try await prepared.descriptor.withUnsafeFileDescriptor { try t010Pread($0, count: files.original.count) }
            }
            try await prepared.descriptor.close()
            if let bytes = t010Success(read) { XCTAssertEqual(bytes, files.original) }
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testDescriptorOwnerDestructionClosesUntransferredCapability() async throws {
        try await withT010Files { files in
            let grant = try await files.grant()
            let scopes = T010Scopes()
            let store = FileGrantStore(scopeProvider: scopes)
            let raw = try await t010PrepareThenDrop(store: store, grant: grant)
            await FileAccessReadDescriptor.finishPendingReleases()
            let flagsAfterDrop = fcntl(raw, F_GETFD)
            let dropError = errno
            XCTAssertEqual(flagsAfterDrop, -1)
            XCTAssertEqual(dropError, EBADF)
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    // Independent review regressions. Expected RED against the unchanged broker
    // and synchronous destructor; the new production lifecycle methods are stubs.
    func testOperationOnlyGrantRejectsOtherOperationForEveryExpiryBeforeProvider() async throws {
        for expiry in [FileGrantExpiryPolicy.operation, .session, .until(Date(timeIntervalSinceNow: 3600))] {
            try await withT010Files { files in
                let baseline = try await t010OriginalFingerprints(files)
                let scopes = T010Scopes(bookmarkURLs: [files.source])
                let store = FileGrantStore(scopeProvider: scopes)
                let owner = UUID(), stranger = UUID()
                let grant = try await store.createGrant(for: files.source, role: .sourceRead,
                    bookmarkPolicy: .operationOnly, expiryPolicy: expiry, operationID: owner)
                XCTAssertNil(grant.bookmarkData)
                await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: grant, operationID: stranger,
                    reselecting: files.source)
                // A refusal for B must not consume A's authority or retries.
                for _ in 0..<2 {
                    let snapshot = try await store.readSnapshot(for: grant, operationID: owner)
                    XCTAssertEqual(snapshot.bytes, files.original)
                    XCTAssertEqual(snapshot.fingerprint, baseline[0])
                }
                let prepared = try await store.prepareReadDescriptor(for: grant, operationID: owner)
                let bytes = try await prepared.descriptor.withUnsafeFileDescriptor {
                    try t010Pread($0, count: files.original.count)
                }
                try await prepared.descriptor.close()
                XCTAssertEqual(bytes, files.original)
                XCTAssertEqual(prepared.fingerprint, baseline[0])
                let renewed = try await store.renew(grant, explicitlyReselectedURL: files.source, operationID: owner)
                XCTAssertEqual(renewed.grantID, grant.grantID)
                XCTAssertNil(renewed.bookmarkData)
                let retry = try await store.readSnapshot(for: renewed, operationID: owner)
                XCTAssertEqual(retry.bytes, files.original)
                try await t010AssertOriginalFingerprints(files, baseline)
                await t010Balanced(scopes, required: [grant.grantID])
            }
        }
    }

    func testOperationRetirementRemovesOnlyOwnedBookmarksAndRejectsReuse() async throws {
        try await withT010Files { files in
            let baseline = try await t010OriginalFingerprints(files)
            let scopes = T010Scopes(bookmarkURLs: [files.source, files.replica])
            let store = FileGrantStore(scopeProvider: scopes)
            let owner = UUID(), otherOwner = UUID(), newOwner = UUID()
            let grant = try await store.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .operationOnly, expiryPolicy: .operation, operationID: owner)
            let other = try await store.createGrant(for: files.replica, role: .sourceRead,
                bookmarkPolicy: .operationOnly, expiryPolicy: .session, operationID: otherOwner)
            let removed = await store.retireOperation(owner)
            let repeated = await store.retireOperation(owner)
            XCTAssertEqual(removed, 1)
            XCTAssertEqual(repeated, 0)
            await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: grant,
                operationID: owner, reselecting: files.source)
            await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: grant,
                operationID: newOwner, reselecting: files.source)
            await t010AssertDeniedBeforeProvider(scopes) {
                _ = try await store.createGrant(for: files.source, role: .sourceRead,
                    bookmarkPolicy: .operationOnly, expiryPolicy: .operation, operationID: owner)
            }
            let surviving = try await store.readSnapshot(for: other, operationID: otherOwner)
            XCTAssertEqual(surviving.bytes, files.original)
            XCTAssertEqual(surviving.fingerprint, baseline[1])
            // Explicit new selection with a NEW operation may mint fresh authority.
            let fresh = try await store.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .operationOnly, expiryPolicy: .operation, operationID: newOwner)
            XCTAssertNotEqual(fresh.grantID, grant.grantID)
            let snapshot = try await store.readSnapshot(for: fresh, operationID: newOwner)
            XCTAssertEqual(snapshot.bytes, files.original)
            let removedOther = await store.retireOperation(otherOwner)
            let removedFresh = await store.retireOperation(newOwner)
            XCTAssertEqual(removedOther, 1)
            XCTAssertEqual(removedFresh, 1)
            try await t010AssertOriginalFingerprints(files, baseline)
            await t010Balanced(scopes, required: [grant.grantID, other.grantID, fresh.grantID])
        }
    }

    func testSuccessfulOperationTerminalCleanupRetiresBookmark() async throws {
        try await t010AssertTerminalRetirement(.success)
    }

    func testFailedOperationTerminalCleanupRetiresBookmark() async throws {
        try await t010AssertTerminalRetirement(.failure)
    }

    func testCancelledOperationTerminalCleanupRetiresBookmark() async throws {
        try await t010AssertTerminalRetirement(.cancelled)
    }

    func testSessionRetirementStopsAllAdmissionAndFreshDeliberateReopenStillWorks() async throws {
        try await withT010Files { files in
            let baseline = try await t010OriginalFingerprints(files)
            let scopes = T010Scopes(bookmarkURLs: [files.source])
            let store = FileGrantStore(scopeProvider: scopes)
            let retainedOperation = UUID(), ephemeralOperation = UUID()
            let retained = try await store.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .deliberateReopen, expiryPolicy: .session, operationID: retainedOperation)
            let ephemeral = try await store.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .operationOnly, expiryPolicy: .operation, operationID: ephemeralOperation)
            let legacy = FileAccessSelection(id: retained.grantID,
                bookmark: try XCTUnwrap(retained.bookmarkData), role: .sourceRead)
            let beforeRetirement = await scopes.trace()
            await store.retireSession()
            await store.retireSession()
            t010SameProviderTrace(beforeRetirement, await scopes.trace())
            for (grant, operation) in [(retained, retainedOperation), (ephemeral, ephemeralOperation)] {
                await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: grant,
                    operationID: operation, reselecting: files.source)
            }
            await t010AssertDeniedBeforeProvider(scopes) {
                _ = try await store.readSnapshot(for: legacy, operationID: UUID())
            }
            for policy in [FileAccessBookmarkPolicy.operationOnly, .deliberateReopen] {
                for role in [FileGrantRole.sourceRead, .outputWrite, .folderWrite] {
                    await t010AssertDeniedBeforeProvider(scopes) {
                        _ = try await store.createGrant(for: role == .folderWrite ? files.selectedDirectory : files.source,
                            role: role, bookmarkPolicy: policy, expiryPolicy: .session, operationID: UUID())
                    }
                }
            }
            let afterClose = await store.retireOperation(ephemeralOperation)
            XCTAssertEqual(afterClose, 0, "Session close must have removed private bookmarks")
            // The broker is one live document/session, never a process singleton.
            let reopened = FileGrantStore(scopeProvider: scopes)
            let snapshot = try await reopened.readSnapshot(for: retained, operationID: UUID())
            XCTAssertEqual(snapshot.bytes, files.original)
            XCTAssertEqual(snapshot.fingerprint, baseline[0])
            await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: retained,
                operationID: UUID(), reselecting: files.source)
            try await t010AssertOriginalFingerprints(files, baseline)
            await t010Balanced(scopes, required: [retained.grantID, ephemeral.grantID])
        }
    }

    func testDeliberateReopenWithOperationExpiryIsRejectedBeforeProviderStart() async throws {
        try await withT010Files { files in
            let baseline = try await t010OriginalFingerprints(files)
            let scopes = T010Scopes(bookmarkURLs: [files.source, files.selectedDirectory])
            let store = FileGrantStore(scopeProvider: scopes)
            for role in [FileGrantRole.sourceRead, .outputWrite, .folderWrite] {
                await t010AssertDeniedBeforeProvider(scopes, expected: .permissionDenied) {
                    _ = try await store.createGrant(for: role == .folderWrite ? files.selectedDirectory : files.source,
                        role: role, bookmarkPolicy: .deliberateReopen, expiryPolicy: .operation, operationID: UUID())
                }
            }
            try await t010AssertOriginalFingerprints(files, baseline)
            await t010Balanced(scopes)
        }
    }

    func testUnregisteredRawOperationBookmarkCannotAcquireAuthorityInAnyBroker() async throws {
        try await withT010Files { files in
            let baseline = try await t010OriginalFingerprints(files)
            let scopes = T010Scopes(bookmarkURLs: [files.source])
            let owner = UUID()
            let creator = FileGrantStore(scopeProvider: scopes)
            _ = try await creator.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .operationOnly, expiryPolicy: .operation, operationID: owner)
            let forged = try await files.grant(expiry: .operation) // Real raw bookmark, unregistered grantID.
            XCTAssertNotNil(forged.bookmarkData)
            for broker in [creator, FileGrantStore(scopeProvider: scopes)] {
                await t010AssertGrantDeniedBeforeProvider(broker, scopes: scopes, grant: forged,
                    operationID: owner, reselecting: files.source)
            }
            try await t010AssertOriginalFingerprints(files, baseline)
            await t010Balanced(scopes)
        }
    }

    func testDateExpiredPrivateBookmarkIsPrunedBeforeRetirementReceipt() async throws {
        try await withT010Files { files in
            let baseline = try await t010OriginalFingerprints(files)
            let scopes = T010Scopes(bookmarkURLs: [files.source])
            let store = FileGrantStore(scopeProvider: scopes)
            let operation = UUID()
            let deadline = Date(timeIntervalSinceNow: 5)
            let expiring = try await store.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .operationOnly, expiryPolicy: .until(deadline), operationID: operation)
            let live = try await store.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .operationOnly, expiryPolicy: .session, operationID: operation)
            await t010WaitPast(deadline) // Real clock; no injected expiry/result oracle.
            XCTAssertGreaterThanOrEqual(Date(), deadline)
            await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: expiring,
                operationID: operation, reselecting: files.source)
            let snapshot = try await store.readSnapshot(for: live, operationID: operation)
            XCTAssertEqual(snapshot.bytes, files.original)
            let remaining = await store.retireOperation(operation)
            XCTAssertEqual(remaining, 1, "Only the unexpired bookmark remains; the expired one was pruned")
            let again = await store.retireOperation(operation)
            XCTAssertEqual(again, 0)
            await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: live,
                operationID: operation, reselecting: files.source)
            try await t010AssertOriginalFingerprints(files, baseline)
            await t010Balanced(scopes, required: [expiring.grantID, live.grantID])
        }
    }

    func testOperationRetirementDuringBookmarkCreationCannotReturnOrReinsertAuthority() async throws {
        try await t010AssertRetirementDuringCreation(.operation)
    }

    func testSessionRetirementDuringBookmarkCreationCannotReturnOrReinsertAuthority() async throws {
        try await t010AssertRetirementDuringCreation(.session)
    }

    func testOperationRetirementDuringReadCannotReturnSnapshotOrDescriptor() async throws {
        try await t010AssertRetirementDuringRead(.operation)
    }

    func testSessionRetirementDuringReadCannotReturnSnapshotOrDescriptor() async throws {
        try await t010AssertRetirementDuringRead(.session)
    }

    func testRetirementLeavesPreviouslyPreparedAndDuplicatedDescriptorsIndependentlyOwned() async throws {
        try await withT010Files { files in
            let baseline = try await t010OriginalFingerprints(files)
            let scopes = T010Scopes(bookmarkURLs: [files.source])
            let store = FileGrantStore(scopeProvider: scopes)
            let operation = UUID()
            let grant = try await store.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .operationOnly, expiryPolicy: .operation, operationID: operation)
            let prepared = try await store.prepareReadDescriptor(for: grant, operationID: operation)
            let duplicate = try await prepared.descriptor.duplicate()
            let removed = await store.retireOperation(operation)
            XCTAssertEqual(removed, 1)
            await store.retireSession()
            let first = await t010Result {
                try await prepared.descriptor.withUnsafeFileDescriptor { try t010Pread($0, count: files.original.count) }
            }
            try await prepared.descriptor.close()
            let second = await t010Result {
                try await duplicate.withUnsafeFileDescriptor { try t010Pread($0, count: files.original.count) }
            }
            try await duplicate.close()
            if let bytes = t010Success(first) { XCTAssertEqual(bytes, files.original) }
            if let bytes = t010Success(second) { XCTAssertEqual(bytes, files.original) }
            await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: grant,
                operationID: operation, reselecting: files.source)
            try await t010AssertOriginalFingerprints(files, baseline)
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }

    func testLastDescriptorReleaseOnMainActorDoesNotWaitForUnrelatedCoordinatedRead() async throws {
        try await withT010Files { files in
            let baseline = try await t010OriginalFingerprints(files)
            let grantA = try await files.grant()
            let grantB = try await files.grant(at: files.replica)
            let scopesA = T010Scopes(), scopesB = T010Scopes()
            let storeA = FileGrantStore(scopeProvider: scopesA)
            // Helper has returned: only the Mutex box strongly owns descriptor A.
            let owned = try await t010PrepareSoleOwner(store: storeA, grant: grantA)
            let writer = T010WriterBarrier()
            let admission = XCTestExpectation(description: "B entered native job immediately before real coordination")
            let native = T010NativeProbe(writer: writer, admissionExpectation: admission)
            let storeB = FileGrantStore(scopeProvider: scopesB, coordinationObserver: native)
            let operationB = UUID()
            do { try await writer.begin(at: files.replica) }
            catch {
                writer.release()
                await writer.waitUntilFinished()
                await MainActor.run { owned.box.dropLastOwner() }
                await FileAccessReadDescriptor.finishPendingReleases()
                throw error
            }
            // From here every path drains the writer, read and MainActor drop.
            // XCTest timeouts record failures; they never throw past cleanup.
            let readB = Task { await t010Result { try await storeB.readSnapshot(for: grantB, operationID: operationB) } }
            let admitted = await XCTWaiter.fulfillment(of: [admission], timeout: 2)
            XCTAssertEqual(admitted, .completed)
            let admissions = native.admissionObservations()
            XCTAssertEqual(admissions.map(\.operationID), [operationB])
            XCTAssertTrue(admissions.allSatisfy { $0.writerActive && !$0.onMainThread })
            XCTAssertTrue(writer.isActive())
            XCTAssertTrue(native.observations().isEmpty, "B must still be blocked outside its read accessor")

            let heartbeat = XCTestExpectation(description: "MainActor heartbeat before releasing B's writer")
            let heartbeatObserved = T010Signal()
            let beat = T010HeartbeatProbe()
            let drop = Task { @MainActor in
                XCTAssertTrue(Thread.isMainThread)
                owned.box.dropLastOwner()
                DispatchQueue.main.async {
                    beat.record(writerActive: writer.isActive())
                    heartbeat.fulfill()
                    heartbeatObserved.signal()
                }
            }
            let heartbeats = await XCTWaiter.fulfillment(of: [heartbeat], timeout: 1)
            let beforeRelease = beat.snapshot()
            // Capture these BEFORE teardown can unblock the old synchronous deinit.
            XCTAssertEqual(heartbeats, .completed, "Last-owner release must not block MainActor behind read B")
            XCTAssertTrue(beforeRelease.ran)
            XCTAssertTrue(beforeRelease.writerActive)
            XCTAssertTrue(writer.isActive())
            // A queue.async onto the occupied native queue would fix the heartbeat
            // but still strand cleanup. Fence and observe A while B stays blocked.
            let cleanupCompleted = XCTestExpectation(description: "Independent destruction cleanup while B is blocked")
            let cleanupFence = Task {
                await FileAccessReadDescriptor.finishPendingReleases()
                cleanupCompleted.fulfill()
            }
            let cleanups = await XCTWaiter.fulfillment(of: [cleanupCompleted], timeout: 1)
            XCTAssertEqual(cleanups, .completed, "Cleanup fence must be independent of B's coordinator queue")
            let releaseCheck = await t010Result {
                try await t010AssertCapabilityReleased(owned.witness)
                return true
            }
            _ = t010Success(releaseCheck)
            XCTAssertTrue(writer.isActive())
            writer.release() // Unconditional even when the expected RED deadline failed.
            await writer.waitUntilFinished()
            let readResult = await readB.value
            await drop.value
            await cleanupFence.value
            await heartbeatObserved.wait()
            await FileAccessReadDescriptor.finishPendingReleases()
            XCTAssertFalse(writer.didTimeOut(), "The writer deadline is a failsafe, never the ordering mechanism")
            if let snapshot = t010Success(readResult) {
                XCTAssertEqual(snapshot.bytes, files.original)
                XCTAssertEqual(snapshot.fingerprint, baseline[1])
            }
            let observations = native.observations()
            XCTAssertEqual(observations.count, 1)
            XCTAssertTrue(observations.allSatisfy { !$0.writerActive && !$0.onMainThread })
            try await t010AssertCapabilityReleased(owned.witness)
            try await t010AssertOriginalFingerprints(files, baseline)
            await t010Balanced(scopesA, required: [grantA.grantID])
            await t010Balanced(scopesB, required: [grantB.grantID])
        }
    }
}

private nonisolated func t010SameProviderTrace(
    _ before: T010ScopeTrace, _ after: T010ScopeTrace,
    file: StaticString = #filePath, line: UInt = #line
) {
    XCTAssertEqual(after.created.map(\.url), before.created.map(\.url), file: file, line: line)
    XCTAssertEqual(after.created.map { $0.options.rawValue }, before.created.map { $0.options.rawValue }, file: file, line: line)
    XCTAssertEqual(after.resolved, before.resolved, file: file, line: line)
    XCTAssertEqual(after.attempted, before.attempted, file: file, line: line)
    XCTAssertEqual(after.started, before.started, file: file, line: line)
    XCTAssertEqual(after.stopped, before.stopped, file: file, line: line)
    XCTAssertEqual(after.startedURLs, before.startedURLs, file: file, line: line)
    XCTAssertEqual(after.active, before.active, file: file, line: line)
    XCTAssertEqual(after.invalidStops, before.invalidStops, file: file, line: line)
}

private nonisolated func t010AssertDeniedBeforeProvider(
    _ scopes: T010Scopes, expected: OperationErrorCode = .accessRevoked,
    file: StaticString = #filePath, line: UInt = #line,
    _ body: @escaping @Sendable () async throws -> Void
) async {
    let before = await scopes.trace()
    let result = await t010Result { try await body(); return true }
    t010Error(result, expected, file: file, line: line)
    t010SameProviderTrace(before, await scopes.trace(), file: file, line: line)
}

private nonisolated func t010AssertGrantDeniedBeforeProvider(
    _ store: FileGrantStore, scopes: T010Scopes, grant: FileGrant,
    operationID: UUID, reselecting url: URL,
    file: StaticString = #filePath, line: UInt = #line
) async {
    await t010AssertDeniedBeforeProvider(scopes, file: file, line: line) {
        _ = try await store.readSnapshot(for: grant, operationID: operationID)
    }
    await t010AssertDeniedBeforeProvider(scopes, file: file, line: line) {
        let unexpected = try await store.prepareReadDescriptor(for: grant, operationID: operationID)
        try await unexpected.descriptor.close() // Drain an unexpectedly returned capability on RED.
    }
    await t010AssertDeniedBeforeProvider(scopes, file: file, line: line) {
        _ = try await store.renew(grant, explicitlyReselectedURL: url, operationID: operationID)
    }
}

private nonisolated func t010OriginalFingerprints(_ files: T010Files) async throws -> [FileAccessFingerprint] {
    [try await files.fingerprint(at: files.source), try await files.fingerprint(at: files.replica),
     try await files.fingerprint(at: files.other)]
}

private nonisolated func t010AssertOriginalFingerprints(
    _ files: T010Files, _ before: [FileAccessFingerprint],
    file: StaticString = #filePath, line: UInt = #line
) async throws {
    let after = try await t010OriginalFingerprints(files)
    XCTAssertEqual(after, before, "Bytes AND device/inode identities must be unchanged", file: file, line: line)
    try await files.assertOriginals()
}

private nonisolated enum T010TerminalContext: Sendable { case success, failure, cancelled }

private nonisolated func t010AssertTerminalRetirement(_ context: T010TerminalContext) async throws {
    try await withT010Files { files in
        let baseline = try await t010OriginalFingerprints(files)
        let scopes = T010Scopes(bookmarkURLs: [files.source])
        let operation = UUID()
        let fault: T010NativeFault
        switch context {
        case .success: fault = .none
        case .failure: fault = .denied
        case .cancelled: fault = .cancelled
        }
        let native = T010NativeProbe(fault: fault)
        let store = FileGrantStore(scopeProvider: scopes, coordinationObserver: native)
        let grant = try await store.createGrant(for: files.source, role: .sourceRead,
            bookmarkPolicy: .operationOnly, expiryPolicy: .operation, operationID: operation)
        let result = await t010Result { try await store.readSnapshot(for: grant, operationID: operation) }
        switch context {
        case .success:
            if let snapshot = t010Success(result) {
                XCTAssertEqual(snapshot.bytes, files.original)
                XCTAssertEqual(snapshot.fingerprint, baseline[0])
            }
        case .failure: t010Error(result, .accessRevoked)
        case .cancelled: t010Error(result, .cancelled)
        }
        XCTAssertEqual(native.observations().count, 1, "Exercise actual native work before terminal cleanup")
        await t010Balanced(scopes, required: [grant.grantID])
        // Caller cleanup runs for every terminal outcome, outside the cancelled task.
        let before = await scopes.trace()
        let removed = await store.retireOperation(operation)
        let repeated = await store.retireOperation(operation)
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(repeated, 0)
        t010SameProviderTrace(before, await scopes.trace())
        await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: grant,
            operationID: operation, reselecting: files.source)
        try await t010AssertOriginalFingerprints(files, baseline)
        await t010Balanced(scopes, required: [grant.grantID])
    }
}

private nonisolated enum T010RetirementTarget: Sendable { case operation, session }

private nonisolated func t010AssertRetirementDuringCreation(_ target: T010RetirementTarget) async throws {
    let policies: [FileAccessBookmarkPolicy]
    switch target {
    case .operation: policies = [.operationOnly]
    case .session: policies = [.operationOnly, .deliberateReopen]
    }
    for policy in policies {
        try await withT010Files { files in
            let baseline = try await t010OriginalFingerprints(files)
            let entered = XCTestExpectation(description: "Real fixture bookmark created while selected scope held")
            let gate = T010AsyncGate(entered: entered)
            let scopes = T010Scopes(bookmarkURLs: [files.source], bookmarkGate: gate)
            let store = FileGrantStore(scopeProvider: scopes)
            let operation = UUID()
            let expiry: FileGrantExpiryPolicy
            let retained: Bool
            switch policy {
            case .operationOnly: expiry = .operation; retained = false
            case .deliberateReopen: expiry = .session; retained = true
            }
            let creation = Task { await t010Result {
                try await store.createGrant(for: files.source, role: .sourceRead,
                    bookmarkPolicy: policy, expiryPolicy: expiry, operationID: operation)
            } }
            let admission = await XCTWaiter.fulfillment(of: [entered], timeout: 2)
            XCTAssertEqual(admission, .completed)
            let pending = await scopes.trace()
            XCTAssertEqual(pending.active, 1)
            XCTAssertEqual(pending.created.map(\.url), [files.source])
            switch target {
            case .operation:
                let removed = await store.retireOperation(operation)
                XCTAssertEqual(removed, 0, "The pending bookmark has not yet entered the private map")
            case .session: await store.retireSession()
            }
            t010SameProviderTrace(pending, await scopes.trace())
            await gate.release() // Always release before observing a RED result.
            let result = await creation.value
            t010Error(result, .accessRevoked)
            await t010Balanced(scopes)
            let raw = try await files.grant(expiry: expiry)
            let attemptedID = try XCTUnwrap(pending.started.first)
            let candidate: FileGrant
            switch result {
            case .success(let leaked): candidate = leaked
            case .failure:
                candidate = FileGrant(schemaVersion: FileGrant.currentSchemaVersion, grantID: attemptedID,
                    role: .sourceRead, bookmarkData: retained ? raw.bookmarkData : nil,
                    selectedResourceIdentity: raw.selectedResourceIdentity, lastResolvedAt: nil,
                    stale: false, acquisitionCount: 0, expiryPolicy: expiry)
            }
            await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: candidate,
                operationID: operation, reselecting: files.source)
            let leftover = await store.retireOperation(operation)
            XCTAssertEqual(leftover, 0, "Resumption must not reinsert a retired operation's bookmark")
            await t010AssertDeniedBeforeProvider(scopes) {
                _ = try await store.createGrant(for: files.source, role: .sourceRead,
                    bookmarkPolicy: policy, expiryPolicy: expiry, operationID: operation)
            }
            try await t010AssertOriginalFingerprints(files, baseline)
            await t010Balanced(scopes, required: [attemptedID])
        }
    }
}

private nonisolated func t010AssertRetirementDuringRead(_ target: T010RetirementTarget) async throws {
    for keepDescriptor in [false, true] {
        try await withT010Files { files in
            let baseline = try await t010OriginalFingerprints(files)
            let scopes = T010Scopes(bookmarkURLs: [files.source])
            let operation = UUID()
            // Create in this broker, then suspend inside its real leased read path.
            let entered = XCTestExpectation(description: "Read suspended at beforeSourceRead with active scope")
            let gate = T010AsyncGate(entered: entered)
            let io = T010GatedReadProbe(gate: gate)
            let native = T010NativeProbe()
            let store = FileGrantStore(scopeProvider: scopes, ioObserver: io, coordinationObserver: native)
            let grant = try await store.createGrant(for: files.source, role: .sourceRead,
                bookmarkPolicy: .operationOnly, expiryPolicy: .operation, operationID: operation)
            let reading = Task { await t010Result {
                if keepDescriptor {
                    let unexpected = try await store.prepareReadDescriptor(for: grant, operationID: operation)
                    try await unexpected.descriptor.close()
                } else {
                    let snapshot = try await store.readSnapshot(for: grant, operationID: operation)
                    XCTAssertEqual(snapshot.bytes, files.original)
                    XCTAssertEqual(snapshot.fingerprint, baseline[0])
                }
                return true
            } }
            let admission = await XCTWaiter.fulfillment(of: [entered], timeout: 2)
            XCTAssertEqual(admission, .completed)
            let pending = await scopes.trace()
            XCTAssertEqual(pending.active, 1)
            XCTAssertTrue(native.observations().isEmpty)
            let observedOperations = await io.operations()
            XCTAssertEqual(observedOperations, [operation])
            switch target {
            case .operation:
                let removed = await store.retireOperation(operation)
                XCTAssertEqual(removed, 1)
            case .session: await store.retireSession()
            }
            t010SameProviderTrace(pending, await scopes.trace())
            await gate.release()
            let result = await reading.value
            t010Error(result, .accessRevoked)
            await t010Balanced(scopes, required: [grant.grantID])
            await t010AssertGrantDeniedBeforeProvider(store, scopes: scopes, grant: grant,
                operationID: operation, reselecting: files.source)
            let leftover = await store.retireOperation(operation)
            XCTAssertEqual(leftover, 0)
            try await t010AssertOriginalFingerprints(files, baseline)
            await t010Balanced(scopes, required: [grant.grantID])
        }
    }
}

// Only pauses an actual OS-authority/I/O checkpoint. Never supplies bytes,
// identity, hash, file descriptors or a production success/failure result.
private actor T010AsyncGate {
    private let entered: XCTestExpectation
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?
    init(entered: XCTestExpectation) { self.entered = entered }
    func pause() async {
        if released { return }
        entered.fulfill()
        await withCheckedContinuation { continuation in
            if released { continuation.resume() }
            else { waiter = continuation }
        }
    }
    func release() {
        released = true
        let pending = waiter
        waiter = nil
        pending?.resume()
    }
}

private actor T010GatedReadProbe: FileAccessIOObserver {
    private let gate: T010AsyncGate
    private var history: [UUID] = []
    init(gate: T010AsyncGate) { self.gate = gate }
    func operations() -> [UUID] { history }
    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        if checkpoint == .beforeSourceRead {
            history.append(operationID)
            await gate.pause()
        }
    }
}

private nonisolated func t010WaitPast(_ deadline: Date) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        DispatchQueue.global(qos: .utility).asyncAfter(
            wallDeadline: .now() + max(0, deadline.timeIntervalSinceNow) + 0.05
        ) { continuation.resume() }
    }
}

private nonisolated final class T010Signal: Sendable {
    private let state = Mutex<(signalled: Bool, waiters: [CheckedContinuation<Void, Never>])>((false, []))
    func signal() {
        let pending: [CheckedContinuation<Void, Never>] = state.withLock {
            $0.signalled = true
            let pending = $0.waiters
            $0.waiters.removeAll()
            return pending
        }
        for continuation in pending { continuation.resume() }
    }
    func wait() async {
        await withCheckedContinuation { continuation in
            let ready = state.withLock {
                if $0.signalled { return true }
                $0.waiters.append(continuation)
                return false
            }
            if ready { continuation.resume() }
        }
    }
}

private nonisolated final class T010HeartbeatProbe: Sendable {
    private let state = Mutex<(ran: Bool, writerActive: Bool)>((false, false))
    func record(writerActive: Bool) { state.withLock { $0 = (true, writerActive) } }
    func snapshot() -> (ran: Bool, writerActive: Bool) { state.withLock { $0 } }
}

private nonisolated final class T010DescriptorOwnerBox: Sendable {
    private let descriptor: Mutex<FileAccessReadDescriptor?>
    init(_ owner: FileAccessReadDescriptor) { descriptor = Mutex(owner) }
    @MainActor func dropLastOwner() { descriptor.withLock { $0 = nil } }
}

private nonisolated struct T010DescriptorWitness: Sendable {
    let fd: Int32
    let identity: FileAccessResourceIdentity
}

private nonisolated struct T010SoleOwner: Sendable {
    let box: T010DescriptorOwnerBox
    let witness: T010DescriptorWitness
}

private nonisolated func t010PrepareSoleOwner(store: FileGrantStore, grant: FileGrant) async throws -> T010SoleOwner {
    let prepared = try await store.prepareReadDescriptor(for: grant, operationID: UUID())
    let witness = try await prepared.descriptor.withUnsafeFileDescriptor { fd in
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw POSIXError(.EBADF) }
        return T010DescriptorWitness(fd: fd, identity: FileAccessResourceIdentity(
            volumeID: UInt64(UInt32(bitPattern: info.st_dev)), fileID: UInt64(info.st_ino)))
    }
    return T010SoleOwner(box: T010DescriptorOwnerBox(prepared.descriptor), witness: witness)
}

private nonisolated func t010AssertCapabilityReleased(_ witness: T010DescriptorWitness) async throws {
    try await t010IO {
        var info = stat()
        if fstat(witness.fd, &info) == -1 {
            XCTAssertEqual(errno, EBADF)
        } else {
            let current = FileAccessResourceIdentity(volumeID: UInt64(UInt32(bitPattern: info.st_dev)),
                fileID: UInt64(info.st_ino))
            XCTAssertNotEqual(current, witness.identity, "Original capability still occupies this FD slot")
        }
    }
}

private nonisolated enum T010DescriptorRefusal: Sendable, CaseIterable {
    case denied, persistedStale, resolvedStale, identity, traversal
}

// Only a numeric liveness witness escapes this test helper, never read authority.
private nonisolated func t010PrepareThenDrop(store: FileGrantStore, grant: FileGrant) async throws -> Int32 {
    let prepared = try await store.prepareReadDescriptor(for: grant, operationID: UUID())
    return try await prepared.descriptor.withUnsafeFileDescriptor { $0 }
}

private nonisolated func t010AssertUnsafeResolvedPath(_ kind: T010UnsafePath) async throws {
    try await withT010Files { files in
        let grant = try await files.grant()
        let url = try await files.unsafePath(kind)
        let scopes = T010Scopes(resolvedURL: url)
        let native = T010NativeProbe()
        let store = FileGrantStore(scopeProvider: scopes, coordinationObserver: native)
        let result = await t010Result { try await store.readSnapshot(for: grant, operationID: UUID()) }
        t010Error(result, .permissionDenied)
        XCTAssertTrue(native.observations().isEmpty)
        let trace = await scopes.trace()
        XCTAssertEqual(trace.resolved, [grant.grantID])
        XCTAssertTrue(trace.startedURLs.allSatisfy { $0 == url })
        try await files.assertOriginals()
        await t010Balanced(scopes)
    }
}

private nonisolated func t010AssertNativeFailure(
    _ fault: T010NativeFault, expected: OperationErrorCode, prepareDescriptor: Bool = false
) async throws {
    try await withT010Files { files in
        let grant = try await files.grant()
        let scopes = T010Scopes()
        let native = T010NativeProbe(fault: fault, leaseState: scopes.leaseState, selectedID: grant.grantID)
        let store = FileGrantStore(scopeProvider: scopes, coordinationObserver: native)
        let result = await t010Result { () -> Bool in
            if prepareDescriptor {
                let prepared = try await store.prepareReadDescriptor(for: grant, operationID: UUID())
                try await prepared.descriptor.close()
            } else {
                _ = try await store.readSnapshot(for: grant, operationID: UUID())
            }
            return true
        }
        t010Error(result, expected)
        let calls = native.observations()
        XCTAssertEqual(calls.count, 1, "Failure must occur after a real descriptor was opened")
        for call in calls {
            let flagsAfterFailure = fcntl(call.fd, F_GETFD)
            let failureError = errno
            XCTAssertEqual(flagsAfterFailure, -1)
            XCTAssertEqual(failureError, EBADF)
            XCTAssertFalse(call.onMainThread)
            XCTAssertGreaterThan(call.activeScopeCount ?? 0, 0)
        }
        try await files.assertOriginals()
        await t010Balanced(scopes, required: [grant.grantID])
    }
}

private nonisolated func t010Result<Value: Sendable>(
    _ body: @escaping @Sendable () async throws -> Value
) async -> Result<Value, any Error> {
    // Injected cancellation remains in the operation task, preserving fixture cleanup.
    await Task.detached {
        do { return Result<Value, any Error>.success(try await body()) }
        catch { return .failure(error) }
    }.value
}

private nonisolated func t010Error<Value: Sendable>(
    _ result: Result<Value, any Error>, _ expected: OperationErrorCode,
    file: StaticString = #filePath, line: UInt = #line
) {
    switch result {
    case .success: XCTFail("Expected structured \(expected.rawValue) error", file: file, line: line)
    case .failure(let error): XCTAssertEqual((error as? OperationError)?.code, expected, file: file, line: line)
    }
}

private nonisolated func t010Success<Value: Sendable>(
    _ result: Result<Value, any Error>, file: StaticString = #filePath, line: UInt = #line
) -> Value? {
    switch result {
    case .success(let value): return value
    case .failure(let error):
        XCTFail("Expected production result; received \(error)", file: file, line: line)
        return nil
    }
}

private nonisolated func t010Balanced(_ scopes: T010Scopes, required: Set<UUID> = []) async {
    let trace = await scopes.trace()
    XCTAssertEqual(trace.started, trace.stopped)
    XCTAssertEqual(trace.active, 0)
    XCTAssertEqual(trace.invalidStops, 0)
    XCTAssertTrue(required.isSubset(of: Set(trace.started)))
}

private nonisolated struct T010BookmarkRequest: Sendable {
    let url: URL
    let options: URL.BookmarkCreationOptions
}

private nonisolated struct T010ScopeTrace: Sendable {
    var created: [T010BookmarkRequest] = []
    var resolved: [UUID] = []
    var attempted: [UUID] = []
    var started: [UUID] = []
    var stopped: [UUID] = []
    var startedURLs: [URL] = []
    var active = 0
    var invalidStops = 0
}

private nonisolated final class T010LeaseState: Sendable {
    private let counts = Mutex<[UUID: Int]>([:])
    func acquire(_ id: UUID) { counts.withLock { $0[id, default: 0] += 1 } }
    func release(_ id: UUID) { counts.withLock { $0[id, default: 0] -= 1 } }
    func count(_ id: UUID) -> Int { counts.withLock { $0[id, default: 0] } }
}

private actor T010Scopes: FileAccessBookmarkProvider {
    nonisolated let leaseState = T010LeaseState()
    private let resolvedID: UUID?
    private let resolvedURL: URL?
    private let denied: Bool
    private let stale: Bool
    private let resolveError: POSIXErrorCode?
    private let bookmarkURLs: Set<URL>
    private let bookmarkGate: T010AsyncGate?
    private var history = T010ScopeTrace()

    init(resolvedID: UUID? = nil, resolvedURL: URL? = nil, denied: Bool = false,
         stale: Bool = false, resolveError: POSIXErrorCode? = nil, bookmarkURLs: Set<URL> = [],
         bookmarkGate: T010AsyncGate? = nil) {
        self.resolvedID = resolvedID
        self.resolvedURL = resolvedURL
        self.denied = denied
        self.stale = stale
        self.resolveError = resolveError
        self.bookmarkURLs = bookmarkURLs
        self.bookmarkGate = bookmarkGate
    }

    func trace() -> T010ScopeTrace { history }

    func makeBookmark(for explicitlySelectedURL: URL, options: URL.BookmarkCreationOptions) async throws -> Data {
        history.created.append(T010BookmarkRequest(url: explicitlySelectedURL, options: options))
        guard bookmarkURLs.contains(explicitlySelectedURL) else { throw POSIXError(.EACCES) }
        // Record requested platform flags but create only a raw bookmark to our
        // own fixture. This is not sandbox extension or signed-app evidence.
        let bookmark = try await t010IO { try explicitlySelectedURL.bookmarkData(options: [.withoutImplicitSecurityScope],
            includingResourceValuesForKeys: nil, relativeTo: nil) }
        await bookmarkGate?.pause()
        return bookmark
    }

    func resolve(_ selection: FileAccessSelection) async throws -> FileAccessResolvedSelection {
        history.resolved.append(selection.id)
        if let resolveError { throw POSIXError(resolveError) }
        let overridden = resolvedURL
        let url = try await t010IO {
            if let overridden { return overridden }
            var stale = false
            return try URL(resolvingBookmarkData: selection.bookmark,
                options: [.withoutUI, .withoutMounting, .withoutImplicitStartAccessing],
                relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        return FileAccessResolvedSelection(selectionID: resolvedID ?? selection.id, url: url, isStale: stale)
    }

    func startAccessing(_ selection: FileAccessResolvedSelection) async throws -> Bool {
        history.attempted.append(selection.selectionID)
        if denied { return false }
        history.started.append(selection.selectionID)
        history.startedURLs.append(selection.url)
        history.active += 1
        leaseState.acquire(selection.selectionID)
        return true
    }

    func stopAccessing(_ selection: FileAccessResolvedSelection) async {
        if history.active <= 0 { history.invalidStops += 1 }
        history.active -= 1
        leaseState.release(selection.selectionID)
        history.stopped.append(selection.selectionID)
    }
}

private nonisolated struct T010IOEvent: Sendable {
    let checkpoint: FileAccessIOCheckpoint
    let operationID: UUID
    let active: Int
}

private actor T010IOProbe: FileAccessIOObserver {
    private let scopes: T010Scopes
    private let selectedID: UUID
    private let beforeRead: (@Sendable () async throws -> Void)?
    private var history: [T010IOEvent] = []
    init(scopes: T010Scopes, selectedID: UUID, beforeRead: (@Sendable () async throws -> Void)? = nil) {
        self.scopes = scopes; self.selectedID = selectedID; self.beforeRead = beforeRead
    }
    func events() -> [T010IOEvent] { history }
    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        let trace = await scopes.trace()
        XCTAssertTrue(trace.started.contains(selectedID))
        XCTAssertGreaterThan(trace.active, 0)
        history.append(T010IOEvent(checkpoint: checkpoint, operationID: operationID, active: trace.active))
        if checkpoint == .beforeSourceRead { try await beforeRead?() }
    }
}

private nonisolated enum T010NativeFault: Sendable { case none, denied, cancelled }

private nonisolated struct T010NativeObservation: Sendable {
    let fd: Int32
    let flags: Int32
    let onMainThread: Bool
    let writerActive: Bool
    let activeScopeCount: Int?
    let automountPolicy: Int32
    let materializePolicy: Int32
}

private nonisolated struct T010CoordinationAdmission: Sendable {
    let operationID: UUID
    let onMainThread: Bool
    let writerActive: Bool
}

// A synchronous observer is needed inside NSFileCoordinator's synchronous accessor.
// Mutex protects observations only; no engine or native object is made Sendable.
private nonisolated final class T010NativeProbe: FileAccessCoordinationObserver, Sendable {
    private let history = Mutex<[T010NativeObservation]>([])
    private let admissions = Mutex<[T010CoordinationAdmission]>([])
    private let fault: T010NativeFault
    private let writer: T010WriterBarrier?
    private let leaseState: T010LeaseState?
    private let selectedID: UUID?
    private let admissionExpectation: XCTestExpectation?
    init(fault: T010NativeFault = .none, writer: T010WriterBarrier? = nil,
         leaseState: T010LeaseState? = nil, selectedID: UUID? = nil,
         admissionExpectation: XCTestExpectation? = nil) {
        self.fault = fault; self.writer = writer; self.leaseState = leaseState; self.selectedID = selectedID
        self.admissionExpectation = admissionExpectation
    }
    func observations() -> [T010NativeObservation] { history.withLock { $0 } }
    func admissionObservations() -> [T010CoordinationAdmission] { admissions.withLock { $0 } }
    func willCoordinateSource(operationID: UUID) {
        let event = T010CoordinationAdmission(operationID: operationID,
            onMainThread: Thread.isMainThread, writerActive: writer?.isActive() ?? false)
        admissions.withLock { $0.append(event) }
        admissionExpectation?.fulfill()
    }
    func willReadCoordinatedSource(operationID: UUID, fileDescriptor: Int32) throws {
        let event = T010NativeObservation(fd: fileDescriptor, flags: fcntl(fileDescriptor, F_GETFL),
            onMainThread: Thread.isMainThread, writerActive: writer?.isActive() ?? false,
            activeScopeCount: selectedID.flatMap { leaseState?.count($0) },
            automountPolicy: getiopolicy_np(IOPOL_TYPE_VFS_TRIGGER_RESOLVE, IOPOL_SCOPE_PROCESS),
            materializePolicy: getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD))
        history.withLock { $0.append(event) }
        switch fault {
        case .none: break
        case .denied: throw POSIXError(.EACCES)
        case .cancelled:
            withUnsafeCurrentTask { $0?.cancel() }
            throw CancellationError()
        }
    }
}

private nonisolated final class T010WriterBarrier: Sendable {
    private let active = Mutex(false)
    private let timedOut = Mutex(false)
    private let gate = DispatchSemaphore(value: 0)
    private let finished = T010Signal()
    func isActive() -> Bool { active.withLock { $0 } }
    func didTimeOut() -> Bool { timedOut.withLock { $0 } }
    func release() { gate.signal() }
    func waitUntilFinished() async { await finished.wait() }
    func begin(at url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue(label: "LDUPdf.T010.conflicting-writer").async { [self] in
                defer { finished.signal() }
                let coordinator = NSFileCoordinator(filePresenter: nil)
                var error: NSError?
                var entered = false
                coordinator.coordinate(writingItemAt: url, options: [], error: &error) { _ in
                    entered = true
                    active.withLock { $0 = true }
                    continuation.resume()
                    if gate.wait(timeout: .now() + 5) == .timedOut {
                        timedOut.withLock { $0 = true }
                    }
                    active.withLock { $0 = false }
                }
                if !entered {
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(throwing: OperationError(code: .accessRevoked)) }
                }
            }
        }
    }
}

private nonisolated enum T010UnsafePath: Sendable { case leafSymlink, directorySymlink, dotDot }

private nonisolated enum T010FixtureLane {
    static let queue = DispatchQueue(label: "LDUPdf.T010.owned-fixture-io")
}

private nonisolated func t010IO<Value: Sendable>(
    _ body: @escaping @Sendable () throws -> Value
) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
        T010FixtureLane.queue.async {
            do { continuation.resume(returning: try body()) }
            catch { continuation.resume(throwing: error) }
        }
    }
}

private nonisolated struct T010Files: Sendable {
    let root: URL
    let original = Data("T010 owned synthetic source bytes\n".utf8) + Data(0...255)
    let otherBytes = Data("T010 separately selected other resource\n".utf8)
    var selectedDirectory: URL { root.appendingPathComponent("selected", isDirectory: true) }
    var source: URL { selectedDirectory.appendingPathComponent("source.bin") }
    var replica: URL { root.appendingPathComponent("replica.bin") }
    var other: URL { root.appendingPathComponent("other.bin") }

    func prepare() async throws {
        try await t010IO { [self] in
            let manager = FileManager.default
            try manager.createDirectory(at: root, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            try manager.createDirectory(at: selectedDirectory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            try original.write(to: source)
            try original.write(to: replica)
            try otherBytes.write(to: other)
        }
    }

    func grant(at url: URL? = nil, role: FileGrantRole = .sourceRead,
               stale: Bool = false, expiry: FileGrantExpiryPolicy = .session) async throws -> FileGrant {
        let selected = url ?? source
        return try await t010IO { [self] in
            try requireOwned(selected)
            let bookmark = try selected.bookmarkData(options: [.withoutImplicitSecurityScope],
                includingResourceValuesForKeys: nil, relativeTo: nil)
            return FileGrant(schemaVersion: FileGrant.currentSchemaVersion, grantID: UUID(), role: role,
                bookmarkData: bookmark, selectedResourceIdentity: try t010IdentityBytes(selected),
                lastResolvedAt: nil, stale: stale, acquisitionCount: 0, expiryPolicy: expiry)
        }
    }

    func identity(at url: URL) async throws -> Data {
        try await t010IO { [self] in try requireOwned(url); return try t010IdentityBytes(url) }
    }

    func fingerprint(at url: URL) async throws -> FileAccessFingerprint {
        try await t010IO { [self] in
            try requireOwned(url)
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let volume = try XCTUnwrap(attributes[.systemNumber] as? NSNumber)
            let inode = try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber)
            let bytes = try Data(contentsOf: url)
            return FileAccessFingerprint(identity: FileAccessResourceIdentity(volumeID: volume.uint64Value,
                fileID: inode.uint64Value), sha256: t010Hash(bytes), byteCount: Int64(bytes.count))
        }
    }

    func unsafePath(_ kind: T010UnsafePath) async throws -> URL {
        try await t010IO { [self] in
            switch kind {
            case .leafSymlink:
                let alias = root.appendingPathComponent("leaf-link.bin")
                try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)
                return alias
            case .directorySymlink:
                let alias = root.appendingPathComponent("linked-directory", isDirectory: true)
                try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: selectedDirectory)
                return alias.appendingPathComponent("source.bin")
            case .dotDot:
                // NSURL preserves the lexical path until standardizedFileURL is asked for.
                let url = try XCTUnwrap(URL(string: selectedDirectory.absoluteString + "../selected/source.bin"))
                XCTAssertTrue(url.pathComponents.contains(".."), "Fixture must preserve lexical traversal")
                return url
            }
        }
    }

    func replaceSourceWithSameBytes() async throws {
        try await t010IO { [self] in
            // Retain the old inode to prevent immediate inode reuse.
            try FileManager.default.moveItem(at: source, to: root.appendingPathComponent("displaced.bin"))
            try original.write(to: source)
        }
    }

    func assertOriginals() async throws {
        try await t010IO { [self] in
            XCTAssertEqual(try Data(contentsOf: source), original)
            XCTAssertEqual(try Data(contentsOf: replica), original)
            XCTAssertEqual(try Data(contentsOf: other), otherBytes)
        }
    }

    func cleanup() async throws {
        try await t010IO { [self] in
            if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        }
    }

    private func requireOwned(_ url: URL) throws {
        let prefix = root.standardizedFileURL.path + "/"
        guard url.standardizedFileURL.path.hasPrefix(prefix),
              url.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(prefix) else {
            throw POSIXError(.EACCES)
        }
    }
}

private nonisolated func withT010Files(_ body: @Sendable (T010Files) async throws -> Void) async throws {
    let root = try physicalTestTemporaryDirectory()
        .appendingPathComponent("LDUPdf-T010-\(UUID())", isDirectory: true)
    let files = T010Files(root: root)
    do {
        try await files.prepare()
        try await body(files)
        try await files.cleanup()
    } catch {
        try? await files.cleanup()
        throw error
    }
}

private nonisolated func t010Hash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

private nonisolated func t010IdentityBytes(_ url: URL) throws -> Data {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    let volume = try XCTUnwrap(attributes[.systemNumber] as? NSNumber).uint64Value
    let inode = try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber).uint64Value
    // Fixed-width, path-free device/inode encoding. Same contract must be derived
    // from fstat on the descriptor being read, not merely stat of an earlier path.
    return Data([volume, inode].flatMap { value in
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    })
}

private nonisolated func t010Pread(_ fd: Int32, count: Int) throws -> Data {
    var bytes = Data(count: count)
    let actual = bytes.withUnsafeMutableBytes { buffer in
        Darwin.pread(fd, buffer.baseAddress, count, 0)
    }
    guard actual >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    guard actual == count else { throw OperationError(code: .sourceChanged) }
    return bytes
}
