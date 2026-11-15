import CryptoKit
import Foundation
import XCTest
@testable import LDUPdf

/// SOURCE ONLY / UNRUN. Normal signed worker, shared service/store and real
/// selected bytes. Adopt these selectors before the production lifecycle delta.
@MainActor final class ReaderCloseReopenQualificationTests: XCTestCase {
    func testSignedRepeatedOpenPresentationCloseDoesNotExhaustSharedScheduler() async throws {
        let (files, store, client, reader) = try await fixture()
        let other = try await reader.open(source(files, "b.pdf"))
        var sessions = Set<SessionID>()
        for _ in 0..<40 {
            // Four ordinary reader calls per cycle historically filled 128
            // retained slots after 32 PDFs. Reuse the SAME service/store/client.
            let opened = try await reader.open(source(files))
            XCTAssertTrue(sessions.insert(opened.sessionID).inserted)
            let display = try await reader.presentationSnapshot(session: opened.sessionID,
                revision: revision(opened), includePDFBytes: false)
            XCTAssertEqual(display.contentHash, try current(opened).contentHash)
            XCTAssertEqual(display.pageManifest.pageIDs, opened.pageIDs)
            let bookmarks = try await reader.bookmarks(session: opened.sessionID, revision: revision(opened))
            XCTAssertTrue(bookmarks.isEmpty)
            let canonical = try await store.snapshot(sessionID: opened.sessionID)
            XCTAssertEqual(canonical, opened)
            let ticket = UUID()
            try await reader.close(session: opened.sessionID, operationID: ticket)
            let consumed = await reader.operationIsQueuedForQualification(ticket)
            XCTAssertNil(consumed, "Standalone close must release its scheduler entry")
            try await reader.close(session: opened.sessionID, operationID: ticket)
            await refusesClosed { _ = try await reader.snapshot(session: opened.sessionID) }
            do {
                try await reader.close(session: other.sessionID, operationID: ticket)
                XCTFail("A close ticket cannot close another session")
            } catch { XCTAssertEqual((error as? OperationError)?.code, .resourceLimit) }
            let reused = OperationRequest(operationID: ticket, sessionID: other.sessionID,
                expectedRevisionID: try revision(other), command: .reader(command: .view(state: ReaderViewState(
                    display: .continuous, zoom: 1, fit: .page, appearance: .system))), idempotencyKey: UUID())
            do {
                _ = try await reader.query(reused)
                XCTFail("Consumed close ID must not admit another operation")
            } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
            let retained = try await store.snapshot(sessionID: opened.sessionID)
            XCTAssertEqual(retained, opened, "Scheduler consumption cannot remove canonical audit history")
            XCTAssertTrue(client.foundationDrained)
        }
        let active = try await reader.snapshot(session: other.sessionID)
        XCTAssertEqual(active, other)
        let original = try await files.read("a.pdf")
        XCTAssertEqual(original, files.originals["a.pdf"])
    }

    func testSignedRepeatedPresentationPreservesRetainedSaveAndCloseTicket() async throws {
        let (files, store, client, reader) = try await fixture()
        let opened = try await reader.open(source(files))
        let dirty = try await addBookmark(opened, reader: reader, title: "Retained save")
        let ticket = UUID()
        let saved = try await reader.saveCopy(session: dirty.sessionID, revision: revision(dirty),
            selection: FileAccessSelection(id: UUID(), selectedURL: files.url("retained-save.pdf"), role: .outputWrite),
            operationID: ticket)
        // Cross the unchanged generic retention cap while this session remains
        // open, including byte-bearing payloads and metadata-only refreshes.
        for index in 0..<129 {
            let includeBytes = index.isMultiple(of: 2)
            let display = try await reader.presentationSnapshot(session: saved.sessionID,
                revision: revision(saved), includePDFBytes: includeBytes)
            XCTAssertEqual(display.contentHash, try current(saved).contentHash)
            XCTAssertEqual(display.readOnlyData.isEmpty, !includeBytes)
            let bookmarks = try await reader.bookmarks(session: saved.sessionID, revision: revision(saved))
            XCTAssertEqual(bookmarks.map(\.title), ["Retained save"])
        }
        let canonical = try await store.snapshot(sessionID: saved.sessionID)
        XCTAssertEqual(canonical, saved)
        do {
            _ = try await reader.saveCopy(session: saved.sessionID, revision: revision(saved),
                selection: FileAccessSelection(id: UUID(), selectedURL: files.url("must-not-publish.pdf"), role: .outputWrite),
                operationID: ticket)
            XCTFail("Retained save ticket was evicted by display consumption")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        let absent = await Task.detached { !FileManager.default.fileExists(atPath: files.url("must-not-publish.pdf").path) }.value
        XCTAssertTrue(absent)
        try await files.checkCopy("retained-save.pdf", bookmarkTitle: "Retained save")
        // Save then close is still ONE model ticket, and repeat close is stable.
        try await reader.close(session: saved.sessionID, operationID: ticket)
        try await reader.close(session: saved.sessionID, operationID: ticket)
        await refusesClosed { _ = try await reader.snapshot(session: saved.sessionID) }
        let retainedSave = await reader.operationIsQueuedForQualification(ticket)
        XCTAssertEqual(retainedSave, false, "Save result/history must remain retained")
        XCTAssertTrue(client.foundationDrained)
        let original = try await files.read("a.pdf")
        XCTAssertEqual(original, files.originals["a.pdf"])
    }

    func testSignedDiscardCloseSameOriginalReopenDropsUnsavedRevisionAndFencesOldRequests() async throws {
        let (files, store, client, reader) = try await fixture()
        let imported = try await reader.open(source(files))
        let dirty = try await addBookmark(imported, reader: reader, title: "Discard me")
        XCTAssertTrue(dirty.dirty)
        let beforeClose = try await reader.bookmarks(session: dirty.sessionID, revision: revision(dirty))
        XCTAssertEqual(beforeClose.map(\.title), ["Discard me"])
        let stale = try request(dirty, .addBookmark(id: UUID(), title: "Late callback",
            anchor: ReaderAnchor(pageID: dirty.pageIDs[0], point: PDFPoint(x: 72, y: 700))))

        // Explicit discard's service boundary, after the mutation actually drained.
        // This lane deliberately does not manufacture a model or a close snapshot.
        XCTAssertTrue(client.foundationDrained)
        try await reader.close(session: dirty.sessionID, operationID: UUID())
        await refusesClosed { _ = try await reader.snapshot(session: dirty.sessionID) }
        let retained = try await store.snapshot(sessionID: dirty.sessionID)
        XCTAssertEqual(retained, dirty, "Private history remains available for audit")

        let reopened = try await reader.open(source(files))
        try reopened.validate()
        XCTAssertNotEqual(reopened.sessionID, dirty.sessionID)
        XCTAssertNotEqual(reopened.currentRevisionID, dirty.currentRevisionID)
        XCTAssertFalse(reopened.dirty)
        XCTAssertEqual(reopened.currentRevisionID, reopened.importedRevisionID)
        XCTAssertNil(reopened.savedOutputRevisionID)
        XCTAssertEqual(reopened.revisions.count, 1)
        XCTAssertEqual(try current(reopened).contentHash, Self.hash(try XCTUnwrap(files.originals["a.pdf"])))
        XCTAssertEqual(try current(reopened).pageManifest.pageIDs, reopened.pageIDs)
        XCTAssertEqual(Set(reopened.pageIDs).count, 3)
        let bookmarks = try await reader.bookmarks(session: reopened.sessionID, revision: revision(reopened))
        XCTAssertTrue(bookmarks.isEmpty)
        let query = try await reader.query(request(reopened, .search(phrase: "ordinary literal phrase")))
        XCTAssertEqual(query.matches.map(\.pageID), [reopened.pageIDs[0], reopened.pageIDs[2]])
        await refusesClosed { _ = try await reader.bookmark(stale) }
        await refusesClosed { _ = try await reader.snapshot(session: dirty.sessionID) }
        let unchanged = try await store.snapshot(sessionID: reopened.sessionID)
        XCTAssertEqual(unchanged, reopened)
        let original = try await files.read("a.pdf")
        XCTAssertEqual(original, files.originals["a.pdf"])

        // A second close/reselect also crosses multiple retained same-resource
        // journals; none may become an active import candidate again.
        try await reader.close(session: reopened.sessionID, operationID: UUID())
        let again = try await reader.open(source(files))
        XCTAssertNotEqual(again.sessionID, reopened.sessionID)
        XCTAssertFalse(again.dirty)
        XCTAssertEqual(try current(again).contentHash, try current(imported).contentHash)
        XCTAssertTrue(client.foundationDrained)
    }

    func testSignedActiveSameSourceReselectPreservesDirtyCanonicalSessionAndOtherDocument() async throws {
        let (files, store, client, reader) = try await fixture()
        let imported = try await reader.open(source(files))
        let other = try await reader.open(source(files, "b.pdf"))
        let dirty = try await addBookmark(imported, reader: reader, title: "Keep active")
        let reselected = try await reader.open(source(files))
        XCTAssertEqual(reselected, dirty)
        let bookmarks = try await reader.bookmarks(session: reselected.sessionID, revision: revision(reselected))
        XCTAssertEqual(bookmarks.map(\.title), ["Keep active"])
        let canonical = try await store.snapshot(sessionID: dirty.sessionID)
        let otherCanonical = try await store.snapshot(sessionID: other.sessionID)
        XCTAssertEqual(canonical, dirty)
        XCTAssertEqual(otherCanonical, other)
        try await reader.close(session: dirty.sessionID, operationID: UUID())
        let otherReselected = try await reader.open(source(files, "b.pdf"))
        XCTAssertEqual(otherReselected, other, "Closing one session cannot reset another open document")
        XCTAssertEqual(otherReselected.pageIDs.count, 2)
        XCTAssertTrue(client.foundationDrained)
    }

    func testSignedSaveCopyCloseReopenCopyAndOriginalThenSelectedExternalEdit() async throws {
        let (files, _, client, reader) = try await fixture()
        // Extra owned input allows a deliberate external edit without weakening
        // ReaderOwnedFixtures' independent original-byte teardown assertions.
        let selectedURL = files.url("selected.pdf")
        let originalBytes = try XCTUnwrap(files.originals["a.pdf"])
        try await Self.write(originalBytes, to: selectedURL)
        let selection = FileAccessSelection(id: UUID(), selectedURL: selectedURL, role: .sourceRead)
        let imported = try await reader.open(selection)
        let dirty = try await addBookmark(imported, reader: reader, title: "Saved chapter")
        let ticket = UUID()
        let saved = try await reader.saveCopy(session: dirty.sessionID, revision: revision(dirty),
            selection: FileAccessSelection(id: UUID(), selectedURL: files.url("saved-reopen.pdf"), role: .outputWrite),
            operationID: ticket)
        XCTAssertFalse(saved.dirty)
        try await files.checkCopy("saved-reopen.pdf", bookmarkTitle: "Saved chapter")
        try await reader.close(session: saved.sessionID, operationID: ticket)
        let copy = try await reader.open(source(files, "saved-reopen.pdf"))
        let bookmarks = try await reader.bookmarks(session: copy.sessionID, revision: revision(copy))
        XCTAssertEqual(bookmarks.map(\.title), ["Saved chapter"])
        XCTAssertEqual(bookmarks.first?.anchor.pageID, copy.pageIDs[2])
        XCTAssertEqual(try current(copy).contentHash, try current(saved).contentHash)
        let original = try await reader.open(selection)
        XCTAssertFalse(original.dirty)
        XCTAssertEqual(try current(original).contentHash, try current(imported).contentHash)
        let originalBookmarks = try await reader.bookmarks(session: original.sessionID, revision: revision(original))
        XCTAssertTrue(originalBookmarks.isEmpty)
        let unchanged = try await files.read("selected.pdf")
        XCTAssertEqual(unchanged, originalBytes)
        try await reader.close(session: original.sessionID, operationID: UUID())

        // Actual selected-location bytes change only after close. Reopening must
        // import those two-page bytes, rather than reject/revive the old journal.
        let changedBytes = try XCTUnwrap(files.originals["b.pdf"])
        try await Self.write(changedBytes, to: selectedURL)
        let changed = try await reader.open(selection)
        try changed.validate()
        XCTAssertFalse(changed.dirty)
        XCTAssertEqual(changed.pageIDs.count, 2)
        XCTAssertEqual(try current(changed).contentHash, Self.hash(changedBytes))
        XCTAssertNotEqual(try current(changed).contentHash, try current(imported).contentHash)
        let query = try await reader.query(request(changed, .search(phrase: "second document")))
        XCTAssertEqual(query.matches.map(\.pageID), [changed.pageIDs[0]])
        let afterReopen = try await files.read("selected.pdf")
        XCTAssertEqual(afterReopen, changedBytes)
        let activeCopy = try await reader.snapshot(session: copy.sessionID)
        XCTAssertEqual(activeCopy, copy)
        XCTAssertTrue(client.foundationDrained)
    }

    private func fixture() async throws -> (ReaderOwnedFixtures, SessionStore, DocumentWorkerClient, ReaderDocumentService) {
        let files = try await ReaderOwnedFixtures.make()
        let store = SessionStore(rootURL: files.url("host-store"))
        let client = DocumentWorkerClient()
        let reader = try ReaderDocumentService(store: store, workspaceURL: files.url("host-store"), client: client)
        addTeardownBlock { try await reader.finish(); try await files.finish() }
        return (files, store, client, reader)
    }
    private func source(_ files: ReaderOwnedFixtures, _ name: String = "a.pdf") -> FileAccessSelection {
        FileAccessSelection(id: UUID(), selectedURL: files.url(name), role: .sourceRead)
    }
    private func revision(_ session: DocumentSession) throws -> RevisionID { try XCTUnwrap(session.currentRevisionID) }
    private func current(_ session: DocumentSession) throws -> DocumentRevision {
        let id = try revision(session)
        return try XCTUnwrap(session.revisions.first { $0.revisionID == id })
    }
    private func request(_ session: DocumentSession, _ command: ReaderCommand) throws -> OperationRequest {
        OperationRequest(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: try revision(session),
            command: .reader(command: command), idempotencyKey: UUID())
    }
    private func addBookmark(_ session: DocumentSession, reader: ReaderDocumentService, title: String) async throws -> DocumentSession {
        try await reader.bookmark(request(session, .addBookmark(id: UUID(), title: title,
            anchor: ReaderAnchor(pageID: session.pageIDs[2], point: PDFPoint(x: 72, y: 700)))))
    }
    private func refusesClosed(_ body: () async throws -> Void) async {
        do { try await body(); XCTFail("Closed session regained authority") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
    }
    private nonisolated static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    @concurrent private static func write(_ bytes: Data, to url: URL) async throws {
        try bytes.write(to: url)
    }
}
