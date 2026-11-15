import AppKit
import SwiftUI
import XCTest
@testable import LDUPdf

/// These use the SAME real service/store/worker as production. No fake success actions.
@MainActor final class ReaderViewTests: XCTestCase {
    func testSnapshotAPIUsesExactCurrentPrivateRevisionAndRefusesStaleClosed() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("t028-store")
        let store = SessionStore(rootURL: root)
        let reader = try ReaderDocumentService(store: store, workspaceURL: root, client: DocumentWorkerClient())
        let session = try await reader.open(.init(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        let revision = try XCTUnwrap(session.currentRevisionID)
        let value = try await reader.presentationSnapshot(session: session.sessionID, revision: revision)
        XCTAssertEqual(value.readOnlyData, files.originals["a.pdf"])
        XCTAssertEqual(value.pageManifest.pageIDs, session.pageIDs)
        XCTAssertEqual(value.contentHash, session.revisions.first?.contentHash)
        XCTAssertTrue(value.measurements.contains { $0.phase == .privateReadHash && !$0.onMainActor && !$0.onMainThread })
        do {
            _ = try await reader.presentationSnapshot(session: session.sessionID, revision: RevisionID(rawValue: UUID()))
            XCTFail("Stale presentation accepted")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        try await reader.close(session: session.sessionID, operationID: UUID())
        do {
            _ = try await reader.presentationSnapshot(session: session.sessionID, revision: revision)
            XCTFail("Closed presentation accepted")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        try await reader.finish()
    }

    func testInvalidControlsAndDisplayRoutesNeverDirtyCanonicalRevision() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("t028-controls")
        let store = SessionStore(rootURL: root)
        let reader = try ReaderDocumentService(store: store, workspaceURL: root, client: DocumentWorkerClient())
        let session = try await reader.open(.init(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        let state = ReaderDocumentState(snapshot: session, service: reader)
        await state.loadPresentation()
        XCTAssertEqual(state.loadState, .rendering)
        let selected = state.selectedPageID
        for page in ["0", "4", "not a page"] {
            await state.jump(to: page)
            XCTAssertEqual(state.selectedPageID, selected)
            XCTAssertTrue(state.errorMessage?.contains("page") == true)
        }
        for zoom in ["0%", "-1%", "nan", "inf"] {
            await state.setZoom(zoom)
            XCTAssertEqual(state.model.viewState.zoom, 1)
        }
        for display in ReaderDisplayMode.allCases {
            await state.setView(display: display, fit: .width, appearance: .dark)
            XCTAssertEqual(state.model.viewState.display, display)
        }
        let after = try await store.snapshot(sessionID: session.sessionID)
        XCTAssertEqual(after, session)
        XCTAssertEqual(state.displayPayload?.readOnlyData, Data())
        XCTAssertEqual(state.displayPayload?.contentHash, session.revisions.first?.contentHash)
        let second = ReaderDocumentState(snapshot: session, service: reader)
        XCTAssertNil(second.displayPayload)
        XCTAssertEqual(second.model.viewState.appearance, .system)
        state.cancelPresentation()
        XCTAssertNil(state.displayPayload)
        try await reader.finish()
    }

    func testTwoWindowsKeepDisplaySettingsWhenSharingTheSameServiceSession() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("t028-windows")
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient())
        let session = try await reader.open(.init(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        let first = ReaderDocumentState(snapshot: session, service: reader)
        let second = ReaderDocumentState(snapshot: session, service: reader)
        await first.loadPresentation(); await second.loadPresentation()
        await first.setView(display: .twoUp, appearance: .dark)
        await second.setView(display: .continuous, appearance: .light)
        await first.search("ordinary literal phrase")
        XCTAssertEqual(first.model.viewState.appearance, .dark)
        XCTAssertEqual(first.model.viewState.display, .twoUp)
        XCTAssertEqual(first.searchPosition, "1 of 2")
        await second.search("ordinary literal phrase")
        XCTAssertEqual(second.model.viewState.appearance, .light)
        XCTAssertEqual(second.model.viewState.display, .continuous)
        XCTAssertEqual(second.searchPosition, "1 of 2")
        XCTAssertEqual(first.model.snapshot.currentRevisionID, second.model.snapshot.currentRevisionID)
        try await reader.finish()
    }

    func testCancelledPresentationDoesNotAdoptLatePrivateRead() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("t028-cancel")
        let store = SessionStore(rootURL: root)
        let reader = try ReaderDocumentService(store: store, workspaceURL: root, client: DocumentWorkerClient())
        let session = try await reader.open(.init(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        let arrived = expectation(description: "actual committed descriptor opened")
        let gate = T028ReadGate(arrived)
        await store.observeNextCommittedSnapshotForQualification { _ in await gate.pause() }
        let state = ReaderDocumentState(snapshot: session, service: reader)
        let pending = Task { await state.loadPresentation() }
        await fulfillment(of: [arrived], timeout: 10)
        state.cancelPresentation()
        await gate.release()
        await pending.value
        XCTAssertNil(state.displayPayload)
        XCTAssertEqual(state.loadState, .cancelled)
        XCTAssertFalse(state.canRead)
        await state.loadPresentation()
        XCTAssertEqual(state.loadState, .rendering)
        try await reader.finish()
    }

    func testRevisionChangeInvalidatesOldDisplayAndClosedModelCannotLoad() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("t028-revision")
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient())
        let session = try await reader.open(.init(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        let state = ReaderDocumentState(snapshot: session, service: reader)
        await state.loadPresentation()
        let before = try XCTUnwrap(state.displayPayload)
        try await state.model.route(.addBookmark(id: UUID(), title: "Fixture bookmark",
            anchor: ReaderAnchor(pageID: session.pageIDs[0], point: PDFPoint(x: 72, y: 700))))
        XCTAssertFalse(state.canRead)
        await state.refreshAfterRevisionChange()
        XCTAssertNotEqual(state.displayPayload?.revisionID, before.revisionID)
        XCTAssertEqual(state.displayPayload?.revisionID, state.model.snapshot.currentRevisionID)
        XCTAssertEqual(state.displayPayload?.contentHash, state.model.snapshot.revisions.last?.contentHash)
        let request = try state.model.requestClose()
        try await state.model.resolveClose(.discard, for: request)
        await state.loadPresentation()
        XCTAssertNil(state.displayPayload)
        XCTAssertFalse(state.canRead)
        try await reader.finish()
    }

    func testSearchLiteralAndResultSteppingUsesActualWorkerAndRevisionQuads() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("t028-search")
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient())
        let session = try await reader.open(.init(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        let state = ReaderDocumentState(snapshot: session, service: reader)
        await state.loadPresentation()
        await state.search("ordinary literal phrase")
        XCTAssertEqual(state.searchPosition, "1 of 2")
        XCTAssertEqual(state.selectedMatch?.pageID, session.pageIDs[0])
        await state.stepSearch(1)
        XCTAssertEqual(state.searchPosition, "2 of 2")
        XCTAssertEqual(state.selectedMatch?.pageID, session.pageIDs[2])
        await state.stepSearch(-1)
        XCTAssertEqual(state.searchPosition, "1 of 2")
        XCTAssertFalse(state.model.snapshot.dirty)
        try await reader.finish()
    }
}

private actor T028ReadGate {
    let arrived: XCTestExpectation
    var continuation: CheckedContinuation<Void, Never>?
    init(_ arrived: XCTestExpectation) { self.arrived = arrived }
    func pause() async {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            arrived.fulfill()
        }
    }
    func release() { continuation?.resume(); continuation = nil }
}
