import Darwin
import Foundation
import XCTest
@testable import LDUPdf

/// SOURCE ONLY / NOT EXECUTED. Shipping signed selector + real store/publisher.
/// These tests deliberately expose missing worker gates/fidelity; no success stub.
@MainActor final class ReaderHostQualificationTests: XCTestCase {
    func testSignedBookmarkHistoryNewCopyIndependentReadbackCloseAndReopen() async throws {
        let (files, store, client, reader) = try await fixture()
        let imported = try await reader.open(source(files))
        let query = try await reader.query(request(imported, .search(phrase: "ordinary literal phrase")))
        XCTAssertEqual(query.matches.map(\.pageID), [imported.pageIDs[0], imported.pageIDs[2]])
        let id = UUID(), removed = UUID()
        let anchor = ReaderAnchor(pageID: imported.pageIDs[2], point: PDFPoint(x: 72, y: 700))
        let added = try await reader.bookmark(request(imported, .addBookmark(id: id, title: "Chapter", anchor: anchor)))
        let renamed = try await reader.bookmark(request(added, .renameBookmark(id: id, title: "Return here")))
        let extra = try await reader.bookmark(request(renamed, .addBookmark(id: removed, title: "Remove", anchor: anchor)))
        let final = try await reader.bookmark(request(extra, .removeBookmark(id: removed)))
        XCTAssertEqual(final.pageIDs, imported.pageIDs)
        XCTAssertTrue(final.dirty)
        XCTAssertEqual(final.revisions.count, imported.revisions.count + 4)
        let outlines = try await reader.bookmarks(session: final.sessionID, revision: revision(final))
        XCTAssertEqual(outlines, [ReaderBookmark(id: id, title: "Return here", anchor: anchor)])
        let undone = try await reader.undo(session: final.sessionID, revision: revision(final), redo: false, operationID: UUID())
        XCTAssertEqual(undone.currentRevisionID, extra.currentRevisionID)
        let undoOutlines = try await reader.bookmarks(session: undone.sessionID, revision: revision(undone))
        XCTAssertEqual(undoOutlines.map(\.id), [id, removed])
        let redone = try await reader.undo(session: final.sessionID, revision: revision(undone), redo: true, operationID: UUID())
        XCTAssertEqual(redone.currentRevisionID, final.currentRevisionID)
        let redoOutlines = try await reader.bookmarks(session: final.sessionID, revision: revision(final))
        XCTAssertEqual(redoOutlines, outlines)
        let transaction = UUID()
        let saved = try await reader.saveCopy(session: final.sessionID, revision: revision(final),
            selection: output(files, "copy.pdf"), operationID: transaction)
        XCTAssertEqual(saved.savedOutputRevisionID, final.currentRevisionID)
        XCTAssertFalse(saved.dirty)
        try await files.checkCopy("copy.pdf", bookmarkTitle: "Return here")
        let canonical = try await store.snapshot(sessionID: saved.sessionID)
        XCTAssertEqual(canonical, saved)
        for name in ["a.pdf", "collision.pdf", "copy.pdf"] {
            await error(.nameCollision) {
                _ = try await reader.saveCopy(session: saved.sessionID, revision: self.revision(saved),
                    selection: self.output(files, name), operationID: UUID())
            }
        }
        // Same model ticket: successful save then close must not resubmit its ID.
        try await reader.close(session: saved.sessionID, operationID: transaction)
        let reopened = try await reader.open(source(files, "copy.pdf"))
        let readback = try await reader.bookmarks(session: reopened.sessionID, revision: revision(reopened))
        XCTAssertEqual(readback.map(\.title), ["Return here"])
        XCTAssertEqual(readback.first?.anchor.pageID, reopened.pageIDs[2])
        let original = try await files.read("a.pdf")
        let existing = try await files.read("collision.pdf")
        XCTAssertEqual(original, files.originals["a.pdf"])
        XCTAssertEqual(existing, files.originals["collision.pdf"])
        XCTAssertTrue(client.foundationDrained)
    }

    func testStaleCancelledAndMovedSelectedSourceNeverCommitOrPublish() async throws {
        let (files, store, _, reader) = try await fixture()
        let imported = try await reader.open(source(files))
        let command = ReaderCommand.addBookmark(id: UUID(), title: "Chapter",
            anchor: ReaderAnchor(pageID: imported.pageIDs[0], point: PDFPoint(x: 72, y: 700)))
        let stale = OperationRequest(operationID: UUID(), sessionID: imported.sessionID,
            expectedRevisionID: RevisionID(rawValue: UUID()), command: .reader(command: command), idempotencyKey: UUID())
        await error(.revisionConflict) { _ = try await reader.bookmark(stale) }
        let cancelled = try request(imported, command)
        await reader.cancel(cancelled.operationID)
        await error(.cancelled) { _ = try await reader.bookmark(cancelled) }
        try await files.moveSource()
        await error(.accessRevoked) { _ = try await reader.bookmark(self.request(imported, command)) }
        await error(.accessRevoked) {
            _ = try await reader.saveCopy(session: imported.sessionID, revision: self.revision(imported),
                selection: self.output(files, "unpublished.pdf"), operationID: UUID())
        }
        let unchanged = try await store.snapshot(sessionID: imported.sessionID)
        XCTAssertEqual(unchanged, imported)
        let absent = await Task.detached { !FileManager.default.fileExists(atPath: files.url("unpublished.pdf").path) }.value
        XCTAssertTrue(absent)
    }

    func testActualSelectedSourceMutationAndDenialPreserveCanonicalDirtyState() async throws {
        let (files, store, _, reader) = try await fixture()
        let url = files.url("mutable.pdf")
        let bytes = try XCTUnwrap(files.originals["a.pdf"])
        try await Task.detached { try bytes.write(to: url, options: .withoutOverwriting) }.value
        let imported = try await reader.open(FileAccessSelection(id: UUID(), selectedURL: url, role: .sourceRead))
        let edit = try request(imported, .addBookmark(id: UUID(), title: "Chapter",
            anchor: ReaderAnchor(pageID: imported.pageIDs[0], point: PDFPoint(x: 72, y: 700))))
        try await Task.detached { try (bytes + Data("\n".utf8)).write(to: url) }.value
        await error(.sourceChanged) { _ = try await reader.bookmark(edit) }
        let afterMutation = try await store.snapshot(sessionID: imported.sessionID)
        XCTAssertEqual(afterMutation, imported)
        let denied = await Task.detached { chmod(url.path, 0) == 0 }.value
        XCTAssertTrue(denied)
        await error(.accessRevoked) { _ = try await reader.bookmark(self.request(imported,
            .addBookmark(id: UUID(), title: "Denied", anchor: ReaderAnchor(pageID: imported.pageIDs[0], point: PDFPoint(x: 72, y: 700))))) }
        let afterDenial = try await store.snapshot(sessionID: imported.sessionID)
        XCTAssertEqual(afterDenial, imported)
        await error(.passwordRequired) { _ = try await reader.open(self.source(files, "locked.pdf")) }
        // Protected-positive qualification stays unresolved with the frozen
        // credential-free bookmark/query adapters; this is a real refusal only.
        _ = await Task.detached { chmod(url.path, 0o600) }.value
    }

    func testReservationSurvivesVerifiedStageCanonicalCommitAndOwnedCleanup() async throws {
        let commitEntered = expectation(description: "real child snapshot durable before journal")
        let commit = ReaderHostGate(commitEntered)
        let (files, store, client, reader) = try await fixture(checkpoint: { _ in await commit.holdIfArmed() })
        let imported = try await reader.open(source(files))
        await commit.arm()
        let mutation = try request(imported, .addBookmark(id: UUID(), title: "Chapter",
            anchor: ReaderAnchor(pageID: imported.pageIDs[0], point: PDFPoint(x: 72, y: 700))))
        let cleanupEntered = expectation(description: "actual owned stage before unlink")
        let cleanup = ReaderHostGate(cleanupEntered)
        await cleanup.arm()
        reader.observeNextStageCleanupForQualification { url in
            await cleanup.record(url)
            await cleanup.holdIfArmed()
        }
        addTeardownBlock { await commit.release(); await cleanup.release() }
        let editing = Task { try await reader.bookmark(mutation) }
        await entered(commitEntered)
        XCTAssertTrue(client.foundationDrained, "RPC drain cannot release the whole host reservation")
        let old = try await store.snapshot(sessionID: imported.sessionID)
        XCTAssertEqual(old, imported)
        let queued = try request(imported, .search(phrase: "ordinary literal phrase"))
        let query = Task { try await reader.query(queued) }
        try await queuedState(reader, queued.operationID)
        await commit.release()
        await entered(cleanupEntered)
        let committed = try await store.snapshot(sessionID: imported.sessionID)
        XCTAssertNotEqual(committed.currentRevisionID, imported.currentRevisionID)
        let stillQueued = await reader.operationIsQueuedForQualification(queued.operationID)
        XCTAssertEqual(stillQueued, true)
        let recordedURL = await cleanup.recorded()
        let stageURL = try XCTUnwrap(recordedURL)
        let exists = await Task.detached { FileManager.default.fileExists(atPath: stageURL.path) }.value
        XCTAssertTrue(exists, "Host still owns the actual stage during cleanup checkpoint")
        await cleanup.release()
        let edited = try await editing.value
        XCTAssertEqual(edited, committed)
        await error(.revisionConflict) { _ = try await query.value }
        let removed = await Task.detached { !FileManager.default.fileExists(atPath: stageURL.path) }.value
        XCTAssertTrue(removed)
        let fresh = try await reader.query(request(edited, .search(phrase: "ordinary literal phrase")))
        XCTAssertEqual(fresh.revisionID, edited.currentRevisionID)
    }

    func testPublicationReservationAndConfirmedReceiptSurviveFailedSavedStateCAS() async throws {
        let publishEntered = expectation(description: "actual publisher reached pre-atomic checkpoint")
        let gate = ReaderHostGate(publishEntered)
        let observer = ReaderHostPublicationObserver(gate: gate, checkpoint: .beforeAtomicPublish)
        let (files, store, client, reader) = try await fixture(observer: observer)
        let imported = try await reader.open(source(files))
        let edited = try await reader.bookmark(request(imported, .addBookmark(id: UUID(), title: "Return here",
            anchor: ReaderAnchor(pageID: imported.pageIDs[2], point: PDFPoint(x: 72, y: 700)))))
        await gate.arm()
        addTeardownBlock { await gate.release() }
        let transaction = UUID()
        let save = Task { try await reader.saveCopy(session: edited.sessionID, revision: self.revision(edited),
            selection: self.output(files, "copy.pdf"), operationID: transaction) }
        await entered(publishEntered)
        XCTAssertTrue(client.foundationDrained)
        let queued = try request(edited, .search(phrase: "ordinary literal phrase"))
        let query = Task { try await reader.query(queued) }
        try await queuedState(reader, queued.operationID)
        // Deliberate external CAS race through the SAME real store, not fake bytes.
        let moved = try await store.undo(sessionID: edited.sessionID, expectedBase: revision(edited))
        await gate.release()
        await error(.recoveryRequired) { _ = try await save.value }
        try await files.checkCopy("copy.pdf", bookmarkTitle: "Return here")
        let current = try await store.snapshot(sessionID: edited.sessionID)
        XCTAssertEqual(current, moved)
        XCTAssertNil(current.savedOutputRevisionID)
        let actual = try XCTUnwrap(reader.publicationRequiringInspection)
        XCTAssertEqual(actual.receipt.transactionID, transaction)
        XCTAssertEqual(actual.revision.revisionID, edited.currentRevisionID)
        let published = try await files.read("copy.pdf")
        XCTAssertEqual(actual.receipt.outputSHA256, FoundationStageHostIO.hash(published))
        let blocked = await reader.operationIsQueuedForQualification(queued.operationID)
        XCTAssertEqual(blocked, true)
        try await reader.recover(operationID: UUID())
        await error(.recoveryRequired) { _ = try await query.value }
        let fresh = try await reader.query(request(current, .search(phrase: "ordinary literal phrase")))
        XCTAssertEqual(fresh.revisionID, moved.currentRevisionID)
    }

    func testCancelBeforeActualPublishPreservesDirtyCanonicalRevisionAndNoOutput() async throws {
        let publishEntered = expectation(description: "real pre-publish checkpoint before cancellation")
        let gate = ReaderHostGate(publishEntered)
        let observer = ReaderHostPublicationObserver(gate: gate, checkpoint: .beforeAtomicPublish)
        let (files, store, client, reader) = try await fixture(observer: observer)
        let imported = try await reader.open(source(files))
        let edited = try await reader.bookmark(request(imported, .addBookmark(id: UUID(), title: "Return here",
            anchor: ReaderAnchor(pageID: imported.pageIDs[2], point: PDFPoint(x: 72, y: 700)))))
        await gate.arm()
        addTeardownBlock { await gate.release() }
        let transaction = UUID()
        let saving = Task { try await reader.saveCopy(session: edited.sessionID, revision: self.revision(edited),
            selection: self.output(files, "cancelled-copy.pdf"), operationID: transaction) }
        await entered(publishEntered)
        await reader.cancel(transaction)
        await gate.release()
        await error(.cancelled) { _ = try await saving.value }
        let unchanged = try await store.snapshot(sessionID: edited.sessionID)
        XCTAssertEqual(unchanged, edited)
        XCTAssertTrue(unchanged.dirty)
        XCTAssertNil(unchanged.savedOutputRevisionID)
        XCTAssertNil(reader.publicationRequiringInspection)
        let absent = await Task.detached { !FileManager.default.fileExists(atPath: files.url("cancelled-copy.pdf").path) }.value
        XCTAssertTrue(absent)
        XCTAssertTrue(client.foundationDrained)
        let fresh = try await reader.query(request(edited, .search(phrase: "ordinary literal phrase")))
        XCTAssertEqual(fresh.matches.count, 2)
    }

    func testActualWorkerCleanupHoldCancellationAndFreshRequestUseExactOperationID() async throws {
        let (files, store, client, reader) = try await fixture()
        let imported = try await reader.open(source(files))
        client.armFoundationForQualification(.beforeClose)
        let first = try request(imported, .search(phrase: "ordinary literal phrase"))
        addTeardownBlock { _ = try? await client.controlFoundationForQualification(first.operationID, action: "release") }
        let pending = Task { try await reader.query(first) }
        let held = try await phase(client, first.operationID, .closeHeld)
        XCTAssertTrue(held.nativeEntered)
        XCTAssertTrue(held.nativeBalanced)
        XCTAssertFalse(held.cleanupComplete)
        XCTAssertFalse(client.foundationDrained)
        let before = try client.qualificationSnapshot()
        let second = try request(imported, .search(phrase: "middle page"))
        let queued = Task { try await reader.query(second) }
        try await queuedState(reader, second.operationID)
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before.submittedJobs)
        // Public Task cancellation invalidates the channel. beforeClose is also
        // a forced verification-failure path, never a successful query fixture.
        // Channel abandonment releases its DEBUG hold; do not send a control RPC
        // through the retired connection or substitute foundation-cancel drain.
        await reader.cancel(first.operationID)
        await error(.cancelled) { _ = try await pending.value }
        try await hostClientReleased(client)
        XCTAssertFalse(client.foundationDrained)
        let stillQueued = await reader.operationIsQueuedForQualification(second.operationID)
        XCTAssertEqual(stillQueued, true)
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before.submittedJobs)
        await error(.recoveryRequired) { _ = try await reader.query(self.request(imported, .search(phrase: "blocked"))) }
        // Exactly one explicit owner recovery after actual host FD cleanup.
        // The client itself queries signed native idleness; failure remains a
        // failed qualification, rather than retries that hide an undrained job.
        try await reader.recover(operationID: UUID())
        await error(.recoveryRequired) { _ = try await queued.value }
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before.submittedJobs)
        XCTAssertTrue(client.foundationDrained)
        // Cancel the retired UUID while the fresh signed request actually owns
        // the native lane. Its exact correlation and successful value must survive.
        client.armFoundationForQualification(.nativeEntered)
        let freshRequest = try request(imported, .search(phrase: "ordinary literal phrase"))
        addTeardownBlock { _ = try? await client.controlFoundationForQualification(freshRequest.operationID, action: "release") }
        let next = Task { try await reader.query(freshRequest) }
        _ = try await phase(client, freshRequest.operationID, .nativeHeld)
        await reader.cancel(first.operationID)
        _ = try await phase(client, freshRequest.operationID, .nativeHeld)
        _ = try await client.controlFoundationForQualification(freshRequest.operationID, action: "release")
        let fresh = try await next.value
        XCTAssertEqual(fresh.sessionID, imported.sessionID)
        XCTAssertEqual(fresh.revisionID, imported.currentRevisionID)
        XCTAssertEqual(fresh.matches.count, 2)
        XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, before.submittedJobs + 1)
        let unchanged = try await store.snapshot(sessionID: imported.sessionID)
        XCTAssertEqual(unchanged, imported)
        XCTAssertTrue(client.foundationDrained)
    }

    func testActualNativeFailureStopsQueueUntilExplicitRecoveryWithNoReplay() async throws {
        let (files, store, client, reader) = try await fixture()
        let imported = try await reader.open(source(files))
        client.armFoundationForQualification(.nativeEntered)
        let failed = try request(imported, .search(phrase: "ordinary literal phrase"))
        addTeardownBlock { _ = try? await client.controlFoundationForQualification(failed.operationID, action: "release") }
        let pending = Task { try await reader.query(failed) }
        _ = try await phase(client, failed.operationID, .nativeHeld)
        let queuedRequest = try request(imported, .search(phrase: "middle page"))
        let queued = Task { try await reader.query(queuedRequest) }
        try await queuedState(reader, queuedRequest.operationID)
        let token = try XCTUnwrap(client.deadlineTokenForQualification(failed.operationID))
        XCTAssertTrue(client.expireHostDeadlineForQualification(failed.operationID, token: token))
        await error(.workerCrashed) { _ = try await pending.value }
        let stopped = await reader.operationIsQueuedForQualification(queuedRequest.operationID)
        XCTAssertEqual(stopped, true)
        await error(.recoveryRequired) { _ = try await reader.query(self.request(imported, .search(phrase: "new"))) }
        try await reader.recover(operationID: UUID())
        await error(.recoveryRequired) { _ = try await queued.value }
        let fresh = try await reader.query(request(imported, .search(phrase: "ordinary literal phrase")))
        XCTAssertEqual(fresh.matches.count, 2)
        let unchanged = try await store.snapshot(sessionID: imported.sessionID)
        XCTAssertEqual(unchanged, imported)
        XCTAssertTrue(client.foundationDrained)
    }

    func testPrivateIORejectsRenamedRootReplacedBySymlinkBeforeAnyOutsideBytes() async throws {
        try await privateRootReplacement(symlink: true)
    }

    func testPrivateIORejectsRenamedRootReplacedByPlainDirectoryBeforeAnyOutsideBytes() async throws {
        try await privateRootReplacement(symlink: false)
    }

    private func privateRootReplacement(symlink: Bool) async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let bytes = try XCTUnwrap(files.originals["a.pdf"])
        try await Task.detached {
            for (index, kind) in [ReaderFileIOQualification.Kind.ingress, .stage].enumerated() {
                for (step, boundary) in [ReaderFileIOCheckpoint.rootPinned, .leafCreated].enumerated() {
                    let root = files.url("owned-\(index)-\(step)")
                    let moved = files.url("moved-\(index)-\(step)")
                    let outside = files.url("outside-\(index)-\(step)")
                    try Self.privateDirectory(root)
                    try Self.privateDirectory(outside)
                    var reached = false
                    do {
                        try ReaderFileIOQualification.run(kind, bytes: bytes, root: root) { point, _ in
                            guard point == boundary else { return }
                            reached = true
                            guard rename(root.path, moved.path) == 0 else { throw ReaderOwnedFixtures.Failure.fixture }
                            if symlink {
                                guard Darwin.symlink(outside.path, root.path) == 0 else { throw ReaderOwnedFixtures.Failure.fixture }
                            } else { try Self.privateDirectory(root) }
                        }
                        XCTFail("Replaced root accepted")
                    } catch { XCTAssertEqual((error as? OperationError)?.code, .recoveryRequired) }
                    XCTAssertTrue(reached, "Must replace the actually pinned root at the chosen boundary")
                    // Count actual names and bytes in fixture-owned directories.
                    // Neither the new namespace nor the moved owned root retains
                    // a created leaf; no outside write or path-based cleanup.
                    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [])
                    if !symlink { XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), []) }
                    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: moved.path), [])
                    XCTAssertEqual(try Data(contentsOf: files.url("a.pdf")), bytes)
                    XCTAssertEqual(try Data(contentsOf: files.url("collision.pdf")), files.originals["collision.pdf"])
                }
            }
        }.value
    }

    func testPrivateIORejectsDirectRootAndAncestorSymlinksWithoutCreatingLeaves() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let bytes = try XCTUnwrap(files.originals["a.pdf"])
        try await Task.detached {
            let target = files.url("physical")
            let child = target.appendingPathComponent("child")
            let link = files.url("linked")
            try Self.privateDirectory(target)
            try Self.privateDirectory(child)
            guard symlink(target.path, link.path) == 0 else { throw ReaderOwnedFixtures.Failure.fixture }
            for kind in [ReaderFileIOQualification.Kind.ingress, .stage] {
                for root in [link, link.appendingPathComponent("child"), link.appendingPathComponent("missing")] {
                    do { try ReaderFileIOQualification.run(kind, bytes: bytes, root: root); XCTFail("Symlink accepted") }
                    catch { XCTAssertEqual((error as? OperationError)?.code, .permissionDenied) }
                }
            }
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: target.path), ["child"])
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: child.path), [])
            XCTAssertEqual(try Data(contentsOf: files.url("a.pdf")), bytes)
        }.value
    }

    func testPrivateIORejectsReplacedSymlinkLeafWithoutWritingOrDeletingTarget() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let bytes = try XCTUnwrap(files.originals["a.pdf"])
        try await Task.detached {
            for (index, kind) in [ReaderFileIOQualification.Kind.ingress, .stage].enumerated() {
                let root = files.url("leaf-root-\(index)")
                let retained = root.appendingPathComponent("retained-created-leaf")
                let sentinel = files.url("collision.pdf")
                try Self.privateDirectory(root)
                var reached = false
                do {
                    try ReaderFileIOQualification.run(kind, bytes: bytes, root: root) { point, leaf in
                        guard point == .leafCreated else { return }
                        reached = true
                        guard rename(leaf.path, retained.path) == 0,
                              symlink(sentinel.path, leaf.path) == 0 else { throw ReaderOwnedFixtures.Failure.fixture }
                    }
                    XCTFail("Replaced leaf accepted")
                } catch { XCTAssertEqual((error as? OperationError)?.code, .recoveryRequired) }
                XCTAssertTrue(reached)
                XCTAssertEqual(try Data(contentsOf: retained).count, 0, "Refuse before the first write")
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).count, 2,
                    "Unknown replacement and renamed inode are left for fixture-owner teardown")
                XCTAssertEqual(try Data(contentsOf: sentinel), files.originals["collision.pdf"])
                XCTAssertEqual(try Data(contentsOf: files.url("a.pdf")), bytes)
            }
        }.value
    }

    private nonisolated static func privateDirectory(_ url: URL) throws {
        guard mkdir(url.path, 0o700) == 0 else { throw ReaderOwnedFixtures.Failure.fixture }
    }

    private func hostClientReleased(_ client: DocumentWorkerClient) async throws {
        let clock = ContinuousClock(), deadline = ContinuousClock().now.advanced(by: .seconds(5))
        while clock.now < deadline {
            let observed = try client.qualificationSnapshot()
            if observed.ownedHandleCount == 0 && observed.activeConnectionCount == 0 { return }
            await Task.yield()
        }
        XCTFail("Actual cancelled host transfer did not clean up")
        throw OperationError(code: .verificationFailed)
    }

    private func fixture(observer: any FileAccessIOObserver = FileAccessNoopIOObserver(),
        checkpoint: (@Sendable (SessionPersistenceCheckpoint) async throws -> Void)? = nil)
        async throws -> (ReaderOwnedFixtures, SessionStore, DocumentWorkerClient, ReaderDocumentService) {
        let files = try await ReaderOwnedFixtures.make()
        let store = SessionStore(rootURL: files.url("host-store"), checkpoint: checkpoint)
        let client = DocumentWorkerClient()
        let reader = try ReaderDocumentService(store: store, workspaceURL: files.url("host-store"), client: client, ioObserver: observer)
        addTeardownBlock { try await reader.finish(); try await files.finish() }
        return (files, store, client, reader)
    }
    private func source(_ files: ReaderOwnedFixtures, _ name: String = "a.pdf") -> FileAccessSelection {
        FileAccessSelection(id: UUID(), selectedURL: files.url(name), role: .sourceRead)
    }
    private func output(_ files: ReaderOwnedFixtures, _ name: String) -> FileAccessSelection {
        FileAccessSelection(id: UUID(), selectedURL: files.url(name), role: .outputWrite)
    }
    private func revision(_ session: DocumentSession) throws -> RevisionID { try XCTUnwrap(session.currentRevisionID) }
    private func request(_ session: DocumentSession, _ command: ReaderCommand) throws -> OperationRequest {
        OperationRequest(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: try revision(session),
            command: .reader(command: command), idempotencyKey: UUID())
    }
    private func error(_ code: OperationErrorCode, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("Expected refusal") }
        catch { XCTAssertEqual((error as? OperationError)?.code, code) }
    }
    private func entered(_ expectation: XCTestExpectation) async {
        let status = await XCTWaiter.fulfillment(of: [expectation], timeout: 5)
        XCTAssertEqual(status, .completed, "Must observe the actual checkpoint")
    }
    private func queuedState(_ reader: ReaderDocumentService, _ id: UUID) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            if let queued = await reader.operationIsQueuedForQualification(id) {
                XCTAssertTrue(queued); return
            }
            await Task.yield()
        }
        XCTFail("No scheduler admission observed"); throw OperationError(code: .verificationFailed)
    }
    private func phase(_ client: DocumentWorkerClient, _ id: UUID, _ expected: FoundationQualificationPhase)
        async throws -> FoundationQualificationObservation {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            do {
                if let value = try await client.controlFoundationForQualification(id, action: "observe"), value.phase == expected { return value }
            } catch let error as OperationError where error.code == .resourceLimit { }
            await Task.yield()
        }
        XCTFail("Actual signed worker checkpoint missing"); throw OperationError(code: .verificationFailed)
    }
}

private actor ReaderHostGate {
    let entered: XCTestExpectation
    private var armed = false
    private var released = false
    private var continuation: CheckedContinuation<Void, Never>?
    private var url: URL?
    init(_ entered: XCTestExpectation) { self.entered = entered }
    func arm() { armed = true; released = false }
    func record(_ url: URL) { self.url = url }
    func recorded() -> URL? { url }
    func holdIfArmed() async {
        guard armed, !released else { return }
        armed = false
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            entered.fulfill()
        }
    }
    func release() { released = true; armed = false; continuation?.resume(); continuation = nil }
}
private nonisolated struct ReaderHostPublicationObserver: FileAccessIOObserver {
    let gate: ReaderHostGate
    let checkpoint: FileAccessIOCheckpoint
    func reached(_ point: FileAccessIOCheckpoint, operationID: UUID) async throws {
        if point == checkpoint { await gate.holdIfArmed() }
    }
}
