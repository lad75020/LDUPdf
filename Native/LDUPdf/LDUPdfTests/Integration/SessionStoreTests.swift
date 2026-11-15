import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import Testing
@testable import LDUPdf

/// Executable persistence contracts, authored without compilation or execution.
/// Core Graphics creates owned synthetic inputs; it is not a fidelity oracle.
/// Worker authenticity, PDF inspection, process death and signed privacy are downstream.
@Suite("T011 private immutable session persistence")
nonisolated struct SessionStoreTests {
    #if DEBUG
    @Test func committedSnapshotClosesDescriptorWhenPostAwaitAdmissionThrows() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let gate = T015SnapshotGate()
        await store.observeNextCommittedSnapshotForQualification { await gate.pause($0) }
        let open = Task {
            do {
                let value = try await store.openCommittedSnapshot(sessionID: f.seed.sessionID,
                    expectedBase: f.root.revisionID, operationID: UUID())
                try value.handle.close()
                await gate.finished()
                return Optional<OperationErrorCode>.none
            } catch {
                await gate.finished()
                return (error as? OperationError)?.code
            }
        }
        let arrival = try await gate.arrival()
        let handle = try #require(arrival)
        let fd = handle.fileDescriptor
        #expect(fcntl(fd, F_GETFD) >= 0) // The actual returned duplicate is alive at the await.
        let journal: Data
        do {
            journal = try Data(contentsOf: f.journalURL)
            try FileManager.default.removeItem(at: f.journalURL)
            do { _ = try await store.reopen(sessionID: f.seed.sessionID); Issue.record("Missing journal reopened") }
            catch { /* reopen forgets admission before its real load fails */ }
        } catch { await gate.release(); _ = await open.value; throw error }
        await gate.release()
        let result = await open.value
        #expect(result == .recoveryRequired)
        var stillOpen = false
        do { _ = try handle.offset(); stillOpen = true } catch {}
        #expect(!stillOpen)
        if stillOpen { try handle.close() } // Test-owned leaked owner only, after RED assertion.
        try f.write(journal, to: f.journalURL)
        #expect(try Data(contentsOf: f.sourceURL) == f.sourceBytes)
    }

    @Test func committedSnapshotClosesDescriptorWhenPostAwaitRevisionChanges() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let gate = T015SnapshotGate()
        await store.observeNextCommittedSnapshotForQualification { await gate.pause($0) }
        let open = Task {
            do {
                let value = try await store.openCommittedSnapshot(sessionID: f.seed.sessionID,
                    expectedBase: f.root.revisionID, operationID: UUID())
                try value.handle.close(); await gate.finished()
                return Optional<OperationErrorCode>.none
            } catch { await gate.finished(); return (error as? OperationError)?.code }
        }
        let arrival = try await gate.arrival()
        let handle = try #require(arrival)
        let fd = handle.fileDescriptor
        do {
            let next = try f.prepare(base: f.root, variant: 8)
            _ = try await f.commit(next, in: store)
        } catch { await gate.release(); _ = await open.value; throw error }
        await gate.release()
        #expect(await open.value == .revisionConflict)
        #expect(fd >= 0)
        var stillOpen = false
        do { _ = try handle.offset(); stillOpen = true } catch {}
        #expect(!stillOpen)
        if stillOpen { try handle.close() }
    }
    #endif

    @Test func importPersistsExactPrivateBytesAndFreshStoreReopensJournal() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        let imported = try await f.open(in: store)
        #expect(imported == f.seed)
        try imported.validate()
        try t011AssertSnapshot(f, session: imported, revision: f.root, bytes: f.sourceBytes)
        #expect(try f.journalSession() == imported)
        let journal = try f.journalObject()
        #expect(journal["schemaVersion"] as? Int == SessionStore.journalSchemaVersion)
        #expect(Set(journal.keys) == ["schemaVersion", "session", "undoRevisionIDs", "redoRevisionIDs"])
        let raw = try Data(contentsOf: f.journalURL)
        for forbidden in ["%PDF-", f.sourceBytes.base64EncodedString(), f.envelopeURL.path,
                          "SYNTHETIC_DOCUMENT_CONTENT_CANARY", "password", "engineObjectLocator"] {
            #expect(raw.range(of: Data(forbidden.utf8)) == nil)
        }
        let entries = try t011Tree(f.rootURL)
        for entry in entries.values { #expect(entry.permissions & 0o077 == 0) }
        let freshStore = SessionStore(rootURL: f.rootURL)
        let reopened = try await freshStore.reopen(sessionID: imported.sessionID)
        #expect(reopened == imported)
        #expect(try t011Tree(f.rootURL) == entries)
        #expect(try Data(contentsOf: f.sourceURL) == f.sourceBytes)
    }

    @Test func commitWritesDistinctSnapshotAndPreservesSourceImportAndIngress() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let candidate = try f.prepare(base: f.root, variant: 1)
        let committed = try await f.commit(candidate, in: store)
        #expect(committed.currentRevisionID == candidate.revision.revisionID)
        #expect(committed.importedRevisionID == f.root.revisionID)
        #expect(committed.revisions == [f.root, candidate.revision])
        #expect(committed.dirty)
        #expect(committed.savedOutputRevisionID == nil)
        try committed.validate()
        try t011AssertSnapshot(f, session: committed, revision: f.root, bytes: f.sourceBytes)
        try t011AssertSnapshot(f, session: committed, revision: candidate.revision, bytes: candidate.bytes)
        #expect(try f.journalSession() == committed)
        let durable = try t011Tree(f.sessionURL)
        // Changing a caller-owned ingress after admission must not change the snapshot.
        try f.write(Data("replaced ingress".utf8), to: f.ingressURL(candidate.snapshotFile))
        try f.write(Data("replaced import ingress".utf8), to: f.ingressURL(f.importFile))
        #expect(try t011Tree(f.sessionURL) == durable)
        #expect(try Data(contentsOf: f.sourceURL) == f.sourceBytes)
        let fresh = SessionStore(rootURL: f.rootURL)
        #expect(try await fresh.reopen(sessionID: f.seed.sessionID) == committed)
    }

    @Test func staleExpectedBasePreservesExactJournalAndCommittedCatalog() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let first = try f.prepare(base: f.root, variant: 1)
        let winner = try await f.commit(first, in: store)
        let stale = try f.prepare(base: f.root, variant: 2)
        let before = try t011Tree(f.rootURL)
        await #expect(throws: OperationError(code: .revisionConflict)) {
            try await f.commit(stale, in: store)
        }
        #expect(try await store.snapshot(sessionID: f.seed.sessionID) == winner)
        #expect(try f.journalSession() == winner)
        #expect(try t011Tree(f.rootURL) == before)
        #expect(!FileManager.default.fileExists(atPath: f.snapshotURL(stale.revision).path))
    }

    @Test func concurrentSameBaseCommitsHaveOneWinnerAndNoLostUpdate() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let left = try f.prepare(base: f.root, variant: 1)
        let right = try f.prepare(base: f.root, variant: 2)
        let start = T011StartBarrier(participants: 2)
        async let a = t011RaceCommit(f, candidate: left, store: store, start: start)
        async let b = t011RaceCommit(f, candidate: right, store: store, start: start)
        let outcomes = await [a, b]
        let winners = outcomes.compactMap(\.session)
        #expect(winners.count == 1)
        #expect(outcomes.compactMap(\.errorCode) == [.revisionConflict])
        let winner = try #require(winners.first)
        #expect(winner.revisions.count == 2)
        let winningID = try #require(winner.currentRevisionID)
        let won = winningID == left.revision.revisionID ? left : right
        let lost = winningID == left.revision.revisionID ? right : left
        #expect(try await store.snapshot(sessionID: f.seed.sessionID) == winner)
        #expect(try f.journalSession() == winner)
        try t011AssertSnapshot(f, session: winner, revision: won.revision, bytes: won.bytes)
        #expect(!FileManager.default.fileExists(atPath: f.snapshotURL(lost.revision).path))
        let fresh = SessionStore(rootURL: f.rootURL)
        #expect(try await fresh.reopen(sessionID: f.seed.sessionID) == winner)
        #expect(try Data(contentsOf: f.sourceURL) == f.sourceBytes)
    }

    @Test func unverifiedOrMismatchedBytesNeverEnterCommittedCatalog() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        let imported = try await f.open(in: store)
        let invalid = try [
            f.prepare(base: f.root, variant: 1, verification: .pending),
            f.prepare(base: f.root, variant: 2, verification: .failed),
            f.prepare(base: f.root, variant: 3, declaredHash: String(repeating: "0", count: 64)),
            f.prepare(base: f.root, variant: 4, declaredByteCount: 1)
        ]
        let before = try t011Tree(f.rootURL)
        for candidate in invalid {
            await #expect(throws: OperationError(code: .verificationFailed)) {
                try await f.commit(candidate, in: store)
            }
            #expect(!FileManager.default.fileExists(atPath: f.snapshotURL(candidate.revision).path))
            #expect(try await store.snapshot(sessionID: f.seed.sessionID) == imported)
            #expect(try f.journalSession() == imported)
            #expect(try t011Tree(f.rootURL) == before)
        }
    }

    @Test func diskFullFaultAfterSnapshotSyncRetainsPriorJournalAndCleansArtifacts() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let candidate = try f.prepare(base: f.root, variant: 1)
        let store = SessionStore(rootURL: f.rootURL, checkpoint: { point in
            guard point.revisionID == candidate.revision.revisionID else { return }
            #expect(point.sessionID == f.seed.sessionID)
            #expect(point.phase == .snapshotDurableBeforeJournal)
            // Observe the real filesystem at the boundary; do not supply store state.
            #expect(try Data(contentsOf: f.snapshotURL(candidate.revision)) == candidate.bytes)
            #expect(try f.journalSession() == f.seed)
            throw OperationError(code: .diskFull)
        })
        _ = try await f.open(in: store)
        let before = try t011Tree(f.rootURL)
        await #expect(throws: OperationError(code: .diskFull)) { try await f.commit(candidate, in: store) }
        #expect(try t011Tree(f.rootURL) == before)
        #expect(try await store.snapshot(sessionID: f.seed.sessionID) == f.seed)
        let fresh = SessionStore(rootURL: f.rootURL)
        #expect(try await fresh.reopen(sessionID: f.seed.sessionID) == f.seed)
    }

    @Test func taskCancellationAtDurableSnapshotBoundaryPreservesPriorCommit() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let candidate = try f.prepare(base: f.root, variant: 1)
        let gate = T011PersistenceGate()
        let store = SessionStore(rootURL: f.rootURL, checkpoint: { point in
            if point.revisionID == candidate.revision.revisionID { await gate.pause(at: point) }
        })
        _ = try await f.open(in: store)
        let before = try t011Tree(f.rootURL)
        let operation = Task {
            let result = await t011Commit(f, candidate: candidate, store: store)
            await gate.operationFinished()
            return result
        }
        // Completion also wakes this waiter if an implementation fails before the hook.
        let point = await gate.arrivalOrCompletion()
        let pausedSnapshot = Result { try Data(contentsOf: f.snapshotURL(candidate.revision)) }
        let pausedJournal = Result { try f.journalSession() }
        operation.cancel()
        await gate.release()
        let outcome = await operation.value
        #expect(point?.phase == .snapshotDurableBeforeJournal)
        #expect(point?.revisionID == candidate.revision.revisionID)
        #expect(try pausedSnapshot.get() == candidate.bytes)
        #expect(try pausedJournal.get() == f.seed)
        #expect(outcome.errorCode == .cancelled)
        #expect(outcome.session == nil)
        #expect(try t011Tree(f.rootURL) == before)
        #expect(try await store.snapshot(sessionID: f.seed.sessionID) == f.seed)
        let fresh = SessionStore(rootURL: f.rootURL)
        #expect(try await fresh.reopen(sessionID: f.seed.sessionID) == f.seed)
    }

    @Test func duplicateSelectedResourceCoordinatesOneSessionIncludingAfterReopen() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let candidate = try f.prepare(base: f.root, variant: 1)
        let first = try await f.commit(candidate, in: store)
        let alias = f.envelopeURL.appendingPathComponent("selected-alias.pdf")
        try FileManager.default.linkItem(at: f.sourceURL, to: alias)
        #expect(try t011ResourceIdentity(alias) == t011ResourceIdentity(f.sourceURL))
        let duplicate = try f.anotherImport(bytes: f.sourceBytes, resource: t011ResourceIdentity(alias))
        let before = try t011Tree(f.rootURL)
        #expect(try await store.importSnapshot(session: duplicate.session, snapshotFile: duplicate.file) == first)
        #expect(try t011Tree(f.rootURL) == before)
        let fresh = SessionStore(rootURL: f.rootURL)
        _ = try await fresh.reopen(sessionID: first.sessionID)
        #expect(try await fresh.importSnapshot(session: duplicate.session, snapshotFile: duplicate.file) == first)
        #expect(try t011Tree(f.rootURL) == before)
        #expect(!FileManager.default.fileExists(atPath: f.sessionURL(duplicate.session.sessionID).path))
    }

    @Test func duplicateResourceWithChangedContentRefusesSilentOverwrite() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        let first = try await f.open(in: store)
        let changed = try t011PDF(pageCount: 2, variant: 2)
        // The selected file really changes while its device/inode identity is retained.
        try f.write(changed, to: f.sourceURL)
        let duplicate = try f.anotherImport(bytes: changed, resource: t011ResourceIdentity(f.sourceURL))
        #expect(duplicate.session.sourceIdentity?.resourceIdentifier == first.sourceIdentity?.resourceIdentifier)
        let before = try t011Tree(f.rootURL)
        await #expect(throws: OperationError(code: .sourceChanged)) {
            try await store.importSnapshot(session: duplicate.session, snapshotFile: duplicate.file)
        }
        #expect(try t011Tree(f.rootURL) == before)
        #expect(try await store.snapshot(sessionID: first.sessionID) == first)
        #expect(try Data(contentsOf: f.sourceURL) == changed)
        try t011AssertSnapshot(f, session: first, revision: f.root, bytes: f.sourceBytes)
    }

    @Test func reorderAndInsertionRetainStableIDsAndRejectDuplicateManifest() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let original = f.root.pageManifest
        let reversed = try original.reordered(to: Array(original.pageIDs.reversed()))
        let reorder = try f.prepare(base: f.root, pages: reversed.pageIDs, variant: 1)
        let reordered = try await f.commit(reorder, in: store)
        #expect(reordered.pageIDs == reversed.pageIDs)
        #expect(Set(reordered.pageIDs) == Set(original.pageIDs))
        let insertion = try reversed.insertingCopies(of: OrderedPageRange(pageIDs: [original.pageIDs[0], original.pageIDs[0]]), at: 1)
        #expect(Set(insertion.copies.map(\.insertedPageID)).count == 2)
        #expect(Set(insertion.copies.map(\.insertedPageID)).isDisjoint(with: original.pageIDs))
        let inserted = try f.prepare(base: reorder.revision, pages: insertion.manifest.pageIDs, variant: 2)
        let committed = try await f.commit(inserted, in: store)
        #expect(committed.pageIDs == insertion.manifest.pageIDs)
        let duplicate = try f.prepare(base: inserted.revision, pages: [original.pageIDs[0], original.pageIDs[0]], variant: 3)
        let before = try t011Tree(f.rootURL)
        await #expect(throws: OperationError(code: .unsupportedContent)) { try await f.commit(duplicate, in: store) }
        #expect(try t011Tree(f.rootURL) == before)
        let fresh = SessionStore(rootURL: f.rootURL)
        #expect(try await fresh.reopen(sessionID: f.seed.sessionID).pageIDs == committed.pageIDs)
    }

    @Test func detachedRootCannotReplaceFixedImportedAncestry() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let candidate = try f.prepare(base: f.root, variant: 1)
        let detached = candidate.withParent(nil)
        let before = try t011Tree(f.rootURL)
        await #expect(throws: OperationError(code: .revisionConflict)) { try await f.commit(detached, in: store) }
        #expect(try await store.snapshot(sessionID: f.seed.sessionID) == f.seed)
        #expect(try t011Tree(f.rootURL) == before)
    }

    @Test func inverseRevisionUndoRedoSurviveFreshStoreWithoutRewritingSnapshots() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let first = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: first)
        let candidate = try f.prepare(base: f.root, variant: 1)
        let edited = try await f.commit(candidate, in: first)
        let immutableBefore = try t011Tree(f.sessionURL.appendingPathComponent("snapshots"))
        let second = SessionStore(rootURL: f.rootURL)
        _ = try await second.reopen(sessionID: f.seed.sessionID)
        let undone = try await second.undo(sessionID: f.seed.sessionID, expectedBase: candidate.revision.revisionID)
        #expect(undone.currentRevisionID == f.root.revisionID)
        #expect(undone.revisions == edited.revisions)
        #expect(!undone.dirty)
        #expect(try f.journalSession() == undone)
        let third = SessionStore(rootURL: f.rootURL)
        #expect(try await third.reopen(sessionID: f.seed.sessionID) == undone)
        let redone = try await third.redo(sessionID: f.seed.sessionID, expectedBase: f.root.revisionID)
        #expect(redone == edited)
        #expect(try f.journalSession() == redone)
        #expect(try t011Tree(f.sessionURL.appendingPathComponent("snapshots")) == immutableBefore)
        #expect(try Data(contentsOf: f.sourceURL) == f.sourceBytes)
    }

    @Test func commitAfterUndoClearsPersistedRedoAndKeepsOldBranchImmutable() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let old = try f.prepare(base: f.root, variant: 1)
        _ = try await f.commit(old, in: store)
        _ = try await store.undo(sessionID: f.seed.sessionID, expectedBase: old.revision.revisionID)
        let branch = try f.prepare(base: f.root, variant: 2)
        let committed = try await f.commit(branch, in: store)
        #expect(Set(committed.revisions.map(\.revisionID)) == [f.root.revisionID, old.revision.revisionID, branch.revision.revisionID])
        let fresh = SessionStore(rootURL: f.rootURL)
        _ = try await fresh.reopen(sessionID: f.seed.sessionID)
        let before = try t011Tree(f.rootURL)
        await #expect(throws: OperationError(code: .revisionConflict)) {
            try await fresh.redo(sessionID: f.seed.sessionID, expectedBase: branch.revision.revisionID)
        }
        #expect(try t011Tree(f.rootURL) == before)
        try t011AssertSnapshot(f, session: committed, revision: old.revision, bytes: old.bytes)
        #expect(try await fresh.snapshot(sessionID: f.seed.sessionID) == committed)
    }

    @Test func futureJournalSchemaIsRefusedWithoutMigrationOrOverwrite() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        var object = try f.journalObject()
        object["schemaVersion"] = SessionStore.journalSchemaVersion + 1
        try f.write(try JSONSerialization.data(withJSONObject: object), to: f.journalURL)
        let before = try t011Tree(f.rootURL)
        let fresh = SessionStore(rootURL: f.rootURL)
        await #expect(throws: OperationError(code: .unsupportedFormat)) { try await fresh.reopen(sessionID: f.seed.sessionID) }
        #expect(try t011Tree(f.rootURL) == before)
        await #expect(throws: OperationError(code: .unsupportedFormat)) { try await f.open(in: fresh) }
        #expect(try t011Tree(f.rootURL) == before)
        await #expect(throws: OperationError(code: .recoveryRequired)) { try await fresh.snapshot(sessionID: f.seed.sessionID) }
        #expect(try t011Tree(f.rootURL) == before)
    }

    @Test func malformedAndUnknownJournalRecordsAreRefusedInPlace() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let good = try f.journalObject()
        var extra = good
        extra["unrecognizedFutureAuthority"] = true
        var missing = good
        missing.removeValue(forKey: "session")
        var dangling = good
        dangling["undoRevisionIDs"] = [["rawValue": UUID().uuidString]]
        let malformed = try [Data("{".utf8), Data("null".utf8),
            JSONSerialization.data(withJSONObject: extra), JSONSerialization.data(withJSONObject: missing),
            JSONSerialization.data(withJSONObject: dangling)]
        for bytes in malformed {
            try f.write(bytes, to: f.journalURL)
            let before = try t011Tree(f.rootURL)
            let fresh = SessionStore(rootURL: f.rootURL)
            await #expect(throws: OperationError(code: .recoveryRequired)) { try await fresh.reopen(sessionID: f.seed.sessionID) }
            #expect(try t011Tree(f.rootURL) == before)
            await #expect(throws: OperationError(code: .recoveryRequired)) { try await f.open(in: fresh) }
            #expect(try t011Tree(f.rootURL) == before)
            await #expect(throws: OperationError(code: .recoveryRequired)) { try await fresh.snapshot(sessionID: f.seed.sessionID) }
            #expect(try t011Tree(f.rootURL) == before)
        }
    }

    @Test func missingOrTamperedSnapshotPreventsReopenWithoutRewritingEvidence() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let url = f.snapshotURL(f.root)
        var changed = f.sourceBytes
        changed[changed.startIndex] ^= 1 // Same count, different SHA-256.
        try f.write(changed, to: url)
        let tampered = try t011Tree(f.rootURL)
        let fresh = SessionStore(rootURL: f.rootURL)
        await #expect(throws: OperationError(code: .verificationFailed)) { try await fresh.reopen(sessionID: f.seed.sessionID) }
        #expect(try t011Tree(f.rootURL) == tampered)
        try FileManager.default.removeItem(at: url)
        let missing = try t011Tree(f.rootURL)
        let another = SessionStore(rootURL: f.rootURL)
        await #expect(throws: OperationError(code: .verificationFailed)) { try await another.reopen(sessionID: f.seed.sessionID) }
        #expect(try t011Tree(f.rootURL) == missing)
    }

    @Test func lexicalAndPhysicalIngressTraversalNeverReadOrWriteOutsideRoot() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let candidate = try f.prepare(base: f.root, variant: 1)
        let outside = f.envelopeURL.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let victim = outside.appendingPathComponent("victim.pdf")
        try f.write(candidate.bytes, to: victim)
        let parentLink = f.rootURL.appendingPathComponent("ingress/parent-link")
        let leafLink = f.rootURL.appendingPathComponent("ingress/leaf-link.pdf")
        try FileManager.default.createSymbolicLink(at: parentLink, withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: leafLink, withDestinationURL: victim)
        let before = try t011Tree(f.rootURL)
        for path in ["../outside/victim.pdf", victim.path, "ingress/../ingress/file.pdf",
                     "ingress/parent-link/victim.pdf", "ingress/leaf-link.pdf"] {
            await #expect(throws: OperationError(code: .unsupportedContent)) {
                try await store.commit(sessionID: f.seed.sessionID, expectedBase: f.root.revisionID,
                    revision: candidate.revision, delta: candidate.delta, snapshotFile: PrivateRelativePath(rawValue: path))
            }
            #expect(try t011Tree(f.rootURL) == before)
            #expect(try Data(contentsOf: victim) == candidate.bytes)
        }
        let escapedMetadata = try f.prepare(base: f.root, variant: 2, privatePath: "../outside/claimed.pdf")
        let metadataBefore = try t011Tree(f.rootURL)
        await #expect(throws: OperationError(code: .unsupportedContent)) { try await f.commit(escapedMetadata, in: store) }
        #expect(try t011Tree(f.rootURL) == metadataBefore)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["victim.pdf"])
    }

    @Test func symlinkedSnapshotNamespaceAndJournalAreRefusedInPlace() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let snapshots = f.sessionURL.appendingPathComponent("snapshots")
        let moved = f.envelopeURL.appendingPathComponent("relocated-snapshots")
        try FileManager.default.moveItem(at: snapshots, to: moved)
        try FileManager.default.createSymbolicLink(at: snapshots, withDestinationURL: moved)
        let evidence = try t011Tree(f.rootURL)
        let outside = try t011Tree(moved)
        let fresh = SessionStore(rootURL: f.rootURL)
        await #expect(throws: OperationError(code: .unsupportedContent)) { try await fresh.reopen(sessionID: f.seed.sessionID) }
        #expect(try t011Tree(f.rootURL) == evidence)
        #expect(try t011Tree(moved) == outside)
        try FileManager.default.removeItem(at: snapshots)
        try FileManager.default.moveItem(at: moved, to: snapshots)
        let outsideJournal = f.envelopeURL.appendingPathComponent("relocated-journal.json")
        try FileManager.default.moveItem(at: f.journalURL, to: outsideJournal)
        try FileManager.default.createSymbolicLink(at: f.journalURL, withDestinationURL: outsideJournal)
        let journalBytes = try Data(contentsOf: outsideJournal)
        let linked = try t011Tree(f.rootURL)
        let another = SessionStore(rootURL: f.rootURL)
        await #expect(throws: OperationError(code: .unsupportedContent)) { try await another.reopen(sessionID: f.seed.sessionID) }
        #expect(try t011Tree(f.rootURL) == linked)
        #expect(try Data(contentsOf: outsideJournal) == journalBytes)
    }

    @Test func selectionRequiresExactLiveBindingMembershipAndCachedFingerprint() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let before = try t011Tree(f.rootURL)
        let context = f.context(for: f.root)
        let binding = RevisionBinding(revisionID: f.root.revisionID, contentHash: f.root.contentHash)
        let handle = try await store.cacheInspection(context, revision: binding)
        let token = f.token(in: context)
        try await store.validateSelection(token, handle: handle)
        let wrongHash = RevisionBinding(revisionID: f.root.revisionID, contentHash: String(repeating: "0", count: 64))
        await #expect(throws: OperationError(code: .revisionConflict)) { try await store.cacheInspection(context, revision: wrongHash) }
        let foreign = SelectionContext(sessionID: context.sessionID, revisionID: context.revisionID,
            pages: [PageContentIdentity(pageID: PageID(rawValue: UUID()), contentFingerprint: "synthetic")])
        await #expect(throws: OperationError(code: .revisionConflict)) { try await store.cacheInspection(foreign, revision: binding) }
        let forged = SelectionToken(sessionID: token.sessionID, revisionID: token.revisionID, pageID: token.pageID,
            engineObjectLocator: token.engineObjectLocator, boundingQuads: token.boundingQuads, contentFingerprint: "forged")
        await #expect(throws: OperationError(code: .revisionConflict)) { try await store.validateSelection(forged, handle: handle) }
        #expect(try f.journalSession() == f.seed)
        #expect(try t011Tree(f.rootURL) == before)
    }

    @Test func commitUndoRedoAndReopenInvalidateExactOldSelectionHandles() async throws {
        let f = try T011Fixture()
        defer { f.remove() }
        let store = SessionStore(rootURL: f.rootURL)
        _ = try await f.open(in: store)
        let rootContext = f.context(for: f.root)
        let rootToken = f.token(in: rootContext)
        let rootHandle = try await store.cacheInspection(rootContext,
            revision: RevisionBinding(revisionID: f.root.revisionID, contentHash: f.root.contentHash))
        try await store.validateSelection(rootToken, handle: rootHandle)
        // This commit removes the selected first page while retaining the other stable ID.
        let candidate = try f.prepare(base: f.root, pages: [f.root.pageManifest.pageIDs[1]], variant: 1)
        _ = try await f.commit(candidate, in: store)
        await #expect(throws: OperationError(code: .revisionConflict)) { try await store.validateSelection(rootToken, handle: rootHandle) }
        let editContext = f.context(for: candidate.revision)
        let editToken = f.token(in: editContext)
        let editHandle = try await store.cacheInspection(editContext,
            revision: RevisionBinding(revisionID: candidate.revision.revisionID, contentHash: candidate.revision.contentHash))
        try await store.validateSelection(editToken, handle: editHandle)
        _ = try await store.undo(sessionID: f.seed.sessionID, expectedBase: candidate.revision.revisionID)
        // The root revision is current again; its old generation is still invalid.
        await #expect(throws: OperationError(code: .revisionConflict)) { try await store.validateSelection(rootToken, handle: rootHandle) }
        await #expect(throws: OperationError(code: .revisionConflict)) { try await store.validateSelection(editToken, handle: editHandle) }
        let afterUndoHandle = try await store.cacheInspection(rootContext,
            revision: RevisionBinding(revisionID: f.root.revisionID, contentHash: f.root.contentHash))
        try await store.validateSelection(rootToken, handle: afterUndoHandle)
        _ = try await store.redo(sessionID: f.seed.sessionID, expectedBase: f.root.revisionID)
        await #expect(throws: OperationError(code: .revisionConflict)) { try await store.validateSelection(rootToken, handle: afterUndoHandle) }
        await #expect(throws: OperationError(code: .revisionConflict)) { try await store.validateSelection(editToken, handle: editHandle) }
        let newHandle = try await store.cacheInspection(editContext,
            revision: RevisionBinding(revisionID: candidate.revision.revisionID, contentHash: candidate.revision.contentHash))
        _ = try await store.reopen(sessionID: f.seed.sessionID)
        await #expect(throws: OperationError(code: .revisionConflict)) { try await store.validateSelection(editToken, handle: newHandle) }
        let fresh = SessionStore(rootURL: f.rootURL)
        _ = try await fresh.reopen(sessionID: f.seed.sessionID)
        await #expect(throws: OperationError(code: .revisionConflict)) { try await fresh.validateSelection(editToken, handle: newHandle) }
        let freshHandle = try await fresh.cacheInspection(editContext,
            revision: RevisionBinding(revisionID: candidate.revision.revisionID, contentHash: candidate.revision.contentHash))
        try await fresh.validateSelection(editToken, handle: freshHandle)
    }
}

private nonisolated struct T011PreparedRevision: Sendable {
    let revision: DocumentRevision
    let delta: EditDelta
    let snapshotFile: PrivateRelativePath
    let bytes: Data

    func withParent(_ parent: RevisionID?) -> Self {
        let r = revision
        return Self(revision: DocumentRevision(schemaVersion: r.schemaVersion, revisionID: r.revisionID,
            parentRevisionID: parent, contentHash: r.contentHash, privateRelativePath: r.privateRelativePath,
            byteCount: r.byteCount, pageManifest: r.pageManifest, createdAt: r.createdAt,
            triggeringOperationID: r.triggeringOperationID, verificationState: r.verificationState),
            delta: delta, snapshotFile: snapshotFile, bytes: bytes)
    }
}

private nonisolated struct T011Fixture: Sendable {
    let envelopeURL: URL
    let rootURL: URL
    let sourceURL: URL
    let sourceBytes: Data
    let seed: DocumentSession
    let importFile: PrivateRelativePath

    var root: DocumentRevision { seed.revisions[0] }
    var sessionURL: URL { sessionURL(seed.sessionID) }
    var journalURL: URL { sessionURL.appendingPathComponent("journal.json") }

    init() throws {
        let envelope = try physicalTestTemporaryDirectory()
            .appendingPathComponent("T011-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: envelope, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            let rootURL = envelope.appendingPathComponent("private-store", isDirectory: true)
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
            try FileManager.default.createDirectory(at: rootURL.appendingPathComponent("ingress"),
                withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let source = envelope.appendingPathComponent("selected-source.pdf")
            let bytes = try t011PDF(pageCount: 2, variant: 0)
            try t011Write(bytes, to: source)
            let revision = t011Revision(bytes: bytes, parent: nil,
                pages: [PageID(rawValue: UUID()), PageID(rawValue: UUID())])
            let file = PrivateRelativePath(rawValue: "ingress/\(revision.revisionID.rawValue.uuidString.lowercased()).pdf")
            try t011Write(bytes, to: rootURL.appendingPathComponent(file.rawValue))
            self.envelopeURL = envelope
            self.rootURL = rootURL
            self.sourceURL = source
            self.sourceBytes = bytes
            self.importFile = file
            self.seed = t011Session(revision: revision, resource: try t011ResourceIdentity(source))
        } catch {
            try? FileManager.default.removeItem(at: envelope)
            throw error
        }
    }

    func remove() { try? FileManager.default.removeItem(at: envelopeURL) }
    func write(_ bytes: Data, to url: URL) throws { try t011Write(bytes, to: url) }
    func ingressURL(_ file: PrivateRelativePath) -> URL { rootURL.appendingPathComponent(file.rawValue) }
    func sessionURL(_ id: SessionID) -> URL {
        rootURL.appendingPathComponent("sessions/\(id.rawValue.uuidString.lowercased())", isDirectory: true)
    }
    func snapshotURL(_ revision: DocumentRevision) -> URL {
        sessionURL.appendingPathComponent(revision.privateRelativePath.rawValue)
    }
    func open(in store: SessionStore) async throws(OperationError) -> DocumentSession {
        try await store.importSnapshot(session: seed, snapshotFile: importFile)
    }
    func commit(_ candidate: T011PreparedRevision, in store: SessionStore) async throws(OperationError) -> DocumentSession {
        try await store.commit(sessionID: seed.sessionID, expectedBase: candidate.delta.baseRevisionID,
            revision: candidate.revision, delta: candidate.delta, snapshotFile: candidate.snapshotFile)
    }

    func prepare(
        base: DocumentRevision, pages: [PageID]? = nil, variant: Int,
        verification: VerificationState = .verified, declaredHash: String? = nil,
        declaredByteCount: Int64? = nil, privatePath: String? = nil
    ) throws -> T011PreparedRevision {
        let pageIDs = pages ?? base.pageManifest.pageIDs
        let bytes = try t011PDF(pageCount: pageIDs.count, variant: variant)
        let revision = t011Revision(bytes: bytes, parent: base.revisionID, pages: pageIDs,
            verification: verification, declaredHash: declaredHash, declaredByteCount: declaredByteCount,
            privatePath: privatePath)
        let file = PrivateRelativePath(rawValue: "ingress/\(revision.revisionID.rawValue.uuidString.lowercased()).pdf")
        try write(bytes, to: ingressURL(file))
        let affected = Set(base.pageManifest.pageIDs).union(pageIDs).sorted { $0.rawValue.uuidString < $1.rawValue.uuidString }
        let delta = EditDelta(schemaVersion: 1, baseRevisionID: base.revisionID, newRevisionID: revision.revisionID,
            affectedPageIDs: affected, affectedResourceIDs: [], undoRevisionID: base.revisionID,
            preservationReport: PreservationReport(preserved: [], lost: []), warnings: [])
        return T011PreparedRevision(revision: revision, delta: delta, snapshotFile: file, bytes: bytes)
    }

    func anotherImport(bytes: Data, resource: Data) throws -> (session: DocumentSession, file: PrivateRelativePath) {
        let revision = t011Revision(bytes: bytes, parent: nil,
            pages: [PageID(rawValue: UUID()), PageID(rawValue: UUID())])
        let file = PrivateRelativePath(rawValue: "ingress/\(revision.revisionID.rawValue.uuidString.lowercased()).pdf")
        try write(bytes, to: ingressURL(file))
        return (t011Session(revision: revision, resource: resource), file)
    }

    func journalObject() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: journalURL)) as? [String: Any])
    }
    func journalSession() throws -> DocumentSession {
        let object = try journalObject()
        let session = try #require(object["session"] as? [String: Any])
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(DocumentSession.self, from: JSONSerialization.data(withJSONObject: session))
    }
    func context(for revision: DocumentRevision) -> SelectionContext {
        SelectionContext(sessionID: seed.sessionID, revisionID: revision.revisionID,
            pages: revision.pageManifest.pageIDs.map {
                PageContentIdentity(pageID: $0, contentFingerprint: "synthetic-\($0.rawValue.uuidString)-\(revision.contentHash)")
            })
    }
    func token(in context: SelectionContext) -> SelectionToken {
        let page = context.pages[0]
        return SelectionToken(sessionID: context.sessionID, revisionID: context.revisionID, pageID: page.pageID,
            engineObjectLocator: "synthetic-local-object-1", boundingQuads: [], contentFingerprint: page.contentFingerprint)
    }
}

private nonisolated func t011Session(revision: DocumentRevision, resource: Data) -> DocumentSession {
    DocumentSession(schemaVersion: 1, sessionID: SessionID(rawValue: UUID()), sourceState: .source,
        sourceGrantID: UUID(), sourceIdentity: SourceIdentity(resourceIdentifier: resource, contentHash: revision.contentHash),
        importedRevisionID: revision.revisionID, currentRevisionID: revision.revisionID, savedOutputRevisionID: nil,
        revisions: [revision], pageIDs: revision.pageManifest.pageIDs, titleForUI: "Synthetic fixture",
        dirty: false, lockState: .unlocked,
        permissionSnapshot: PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none,
            canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true), recoveryState: .none)
}

private nonisolated func t011Revision(
    bytes: Data, parent: RevisionID?, pages: [PageID], verification: VerificationState = .verified,
    declaredHash: String? = nil, declaredByteCount: Int64? = nil, privatePath: String? = nil
) -> DocumentRevision {
    let id = RevisionID(rawValue: UUID())
    return DocumentRevision(schemaVersion: 1, revisionID: id, parentRevisionID: parent,
        contentHash: declaredHash ?? t011Hash(bytes),
        privateRelativePath: PrivateRelativePath(rawValue: privatePath ?? "snapshots/\(id.rawValue.uuidString.lowercased()).pdf"),
        byteCount: declaredByteCount ?? Int64(bytes.count), pageManifest: PageManifest(pageIDs: pages),
        createdAt: Date(timeIntervalSince1970: 1_767_225_600), triggeringOperationID: UUID(), verificationState: verification)
}

private nonisolated func t011Hash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

private nonisolated func t011Write(_ bytes: Data, to url: URL) throws {
    try bytes.write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

private nonisolated func t011ResourceIdentity(_ url: URL) throws -> Data {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    let device = try #require(attributes[.systemNumber] as? NSNumber)
    let inode = try #require(attributes[.systemFileNumber] as? NSNumber)
    return Data("\(device.uint64Value):\(inode.uint64Value)".utf8)
}

private nonisolated func t011PDF(pageCount: Int, variant: Int) throws -> Data {
    #expect((1...4).contains(pageCount))
    let buffer = NSMutableData()
    let consumer = try #require(CGDataConsumer(data: buffer))
    var media = CGRect(x: 0, y: 0, width: 200, height: 240)
    let metadata = [kCGPDFContextTitle as String: "SYNTHETIC_DOCUMENT_CONTENT_CANARY"] as CFDictionary
    let context = try #require(CGContext(consumer: consumer, mediaBox: &media, metadata))
    for page in 0..<pageCount {
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: CGFloat(variant + 1) / 10, alpha: 1))
        context.fill(CGRect(x: CGFloat(10 + variant), y: CGFloat(10 + page), width: 20, height: 20))
        context.endPDFPage()
    }
    context.closePDF()
    return buffer as Data
}

private nonisolated func t011AssertSnapshot(
    _ fixture: T011Fixture, session: DocumentSession, revision: DocumentRevision, bytes: Data
) throws {
    #expect(session.revisions.contains(revision))
    #expect(revision.verificationState == .verified)
    let actual = try Data(contentsOf: fixture.snapshotURL(revision))
    #expect(actual == bytes)
    #expect(Int64(actual.count) == revision.byteCount)
    #expect(t011Hash(actual) == revision.contentHash)
}

private nonisolated struct T011DiskEntry: Equatable {
    let kind: String
    let permissions: Int
    let bytes: Data?
    let link: String?
}

/// Read only the owned fixture, including modes and symlink targets, without following
/// directory symlinks. The small cap catches accidental unbounded fixture enumeration.
private nonisolated func t011Tree(_ root: URL) throws -> [String: T011DiskEntry] {
    let manager = FileManager.default
    let enumerator = try #require(manager.enumerator(at: root, includingPropertiesForKeys: nil))
    var urls = [root]
    while let url = enumerator.nextObject() as? URL {
        urls.append(url)
        try #require(urls.count <= 128)
        let attributes = try manager.attributesOfItem(atPath: url.path)
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink { enumerator.skipDescendants() }
    }
    var result: [String: T011DiskEntry] = [:]
    for url in urls {
        let attributes = try manager.attributesOfItem(atPath: url.path)
        let type = try #require(attributes[.type] as? FileAttributeType)
        let permissions = try #require(attributes[.posixPermissions] as? NSNumber).intValue
        let relative = url == root ? "." : String(url.path.dropFirst(root.path.count + 1))
        switch type {
        case .typeDirectory:
            result[relative] = T011DiskEntry(kind: "directory", permissions: permissions, bytes: nil, link: nil)
        case .typeSymbolicLink:
            result[relative] = T011DiskEntry(kind: "symlink", permissions: permissions, bytes: nil,
                link: try manager.destinationOfSymbolicLink(atPath: url.path))
        default:
            try #require(type == .typeRegular)
            let size = try #require(attributes[.size] as? NSNumber).intValue
            try #require(size <= 1_048_576)
            result[relative] = T011DiskEntry(kind: "file", permissions: permissions, bytes: try Data(contentsOf: url), link: nil)
        }
    }
    return result
}

private nonisolated enum T011CommitOutcome: Sendable {
    case committed(DocumentSession)
    case failed(OperationErrorCode)

    var session: DocumentSession? { if case .committed(let value) = self { value } else { nil } }
    var errorCode: OperationErrorCode? { if case .failed(let code) = self { code } else { nil } }
}

private nonisolated func t011Commit(
    _ fixture: T011Fixture, candidate: T011PreparedRevision, store: SessionStore
) async -> T011CommitOutcome {
    do { return .committed(try await fixture.commit(candidate, in: store)) }
    catch { return .failed(error.code) }
}

private nonisolated func t011RaceCommit(
    _ fixture: T011Fixture, candidate: T011PreparedRevision, store: SessionStore, start: T011StartBarrier
) async -> T011CommitOutcome {
    await start.arriveAndWait()
    return await t011Commit(fixture, candidate: candidate, store: store)
}

private actor T011StartBarrier {
    let participants: Int
    private var arrivals = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(participants: Int) { self.participants = participants }

    func arriveAndWait() async {
        arrivals += 1
        if arrivals == participants {
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        } else {
            await withCheckedContinuation { waiters.append($0) }
        }
    }
}

#if DEBUG
private actor T015SnapshotGate {
    private var descriptor: FileHandle?
    private var done = false, released = false
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    func pause(_ fd: FileHandle) async {
        descriptor = fd
        if released { return }
        await withCheckedContinuation { releaseWaiter = $0 }
    }
    func finished() { done = true }
    func arrival() async throws -> FileHandle? {
        for _ in 0..<300 {
            if let descriptor { return descriptor }
            if done { return nil }
            try await Task.sleep(for: .milliseconds(10))
        }
        release(); throw OperationError(code: .resourceLimit)
    }
    func release() { released = true; releaseWaiter?.resume(); releaseWaiter = nil }
}
#endif

private actor T011PersistenceGate {
    private var point: SessionPersistenceCheckpoint?
    private var finished = false
    private var arrivalWaiter: CheckedContinuation<SessionPersistenceCheckpoint?, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func pause(at point: SessionPersistenceCheckpoint) async {
        self.point = point
        await withCheckedContinuation { continuation in
            releaseWaiter = continuation
            arrivalWaiter?.resume(returning: point)
            arrivalWaiter = nil
        }
    }

    func arrivalOrCompletion() async -> SessionPersistenceCheckpoint? {
        if let point { return point }
        if finished { return nil }
        return await withCheckedContinuation { arrivalWaiter = $0 }
    }

    func operationFinished() {
        finished = true
        arrivalWaiter?.resume(returning: nil)
        arrivalWaiter = nil
    }

    func release() {
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}
