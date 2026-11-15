import AppKit
import Darwin
import SwiftUI
import XCTest
@testable import LDUPdf

/// SOURCE ONLY: parent runs these in the normal signed host/worker environment.
/// No fake model actions, launch-argument open bypass or replacement publisher.
@MainActor final class ReaderDocumentShellTests: XCTestCase {
    func testHostedSidebarReturnActivatesSelectedBookmarkWithoutMouse() async throws {
        try await assertSidebarKeyboardActivation(characters: "\r", keyCode: 36)
    }

    func testHostedSidebarSpaceActivatesSelectedBookmarkWithoutMouse() async throws {
        try await assertSidebarKeyboardActivation(characters: " ", keyCode: 49)
    }

    func testReaderShellLightAndDarkVisualSnapshots() async throws {
        try await ReaderVisualSnapshotHarness.requirePinnedEnvironment()
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let application = ReaderApplicationState()
        let state = ReaderWindowState(application: application)
        await state.openSelected(files.url("a.pdf"))
        XCTAssertTrue(state.active?.canRead == true)
        for scheme in [ColorScheme.light, .dark] {
            let png = try await ReaderVisualSnapshotHarness.captureRoot(ReaderWindowContent(window: state),
                scheme: scheme, size: CGSize(width: 1100, height: 760), requiresTile: true)
            try await ReaderVisualSnapshotHarness.compare(png, name: "t029-shell-" + (scheme == .dark ? "dark" : "light"))
        }
        try await application.service?.finish()
    }

    func testAdmissionRetainsReservationUntilCommandAndDisplayHaveBothDrained() {
        let gate = ReaderCommandAdmission()
        XCTAssertTrue(gate.begin())
        XCTAssertFalse(gate.begin())
        gate.beginDisplayLoad()
        gate.end()
        XCTAssertTrue(gate.isBusy)
        XCTAssertFalse(gate.begin())
        gate.endDisplayLoad()
        XCTAssertFalse(gate.isBusy)
        XCTAssertTrue(gate.begin())
        gate.end()
    }

    func testNewWindowsHaveIndependentDisplaySelectionAndShareApplicationService() {
        let application = ReaderApplicationState()
        let first = ReaderWindowState(application: application)
        let second = ReaderWindowState(application: application)
        application.register(first); application.register(second)
        XCTAssertNotEqual(first.id, second.id)
        XCTAssertTrue(first.application === second.application)
        XCTAssertTrue(first.application.service === second.application.service)
        XCTAssertNil(first.activeID); XCTAssertNil(second.activeID)
        XCTAssertFalse(first.canSave); XCTAssertFalse(second.canSave)
        XCTAssertTrue(application.beginCommand())
        XCTAssertFalse(application.beginCommand())
        XCTAssertFalse(first.canOpen); XCTAssertFalse(second.canOpen)
        application.admission.end()
        application.unregister(first); application.unregister(second)
    }

    func testDestinationPreflightRejectsExistingHardLinkAndDanglingSymlinkWithoutChangingBytes() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let checks = try await Task.detached {
            let hard = files.url("hard.pdf"), dangling = files.url("dangling.pdf")
            guard link(files.url("a.pdf").path, hard.path) == 0,
                  symlink(files.url("absent-target.pdf").path, dangling.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            return [files.url("a.pdf"), files.url("collision.pdf"), hard, dangling, files.url("brand-new.pdf")]
                .map { ReaderDestinationCheck.refusal(for: $0) }
        }.value
        XCTAssertTrue(checks.prefix(4).allSatisfy { $0?.contains("another name") == true })
        XCTAssertNil(checks.last!)
        // Fixture teardown independently checks all originals byte-for-byte.
    }

    func testSavePanelDelegateReturnsNilBeforeExistingFilenameCanReachReplace() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let panel = NSSavePanel()
        panel.directoryURL = files.root
        panel.nameFieldStringValue = "collision.pdf"
        let refused = expectation(description: "Real background destination refusal")
        var delivered = false
        let delegate = ReaderSavePanelDelegate(panel: panel) { message in
            if let message {
                XCTAssertTrue(message.contains("another name"))
                if !delivered { delivered = true; refused.fulfill() }
            }
        }
        panel.delegate = delegate
        XCTAssertNil(delegate.panel(panel, userEnteredFilename: "collision.pdf", confirmed: true))
        await fulfillment(of: [refused], timeout: 2)
        XCTAssertThrowsError(try delegate.panel(panel, validate: files.url("collision.pdf")))
        delegate.invalidate()
        panel.delegate = nil
        // This is delegate preflight evidence only; the six unchanged UI tests
        // still own the actual sheet and absence-of-Replace acceptance.
    }

    func testRealBookmarkHistoryAndCloseCancellationUseCanonicalSnapshots() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("t029-shell")
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient())
        let original = try await reader.open(.init(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        let gate = ReaderCommandAdmission()
        let state = ReaderDocumentState(snapshot: original, service: reader, admission: gate)
        await state.loadPresentation()
        XCTAssertTrue(state.canRead)
        XCTAssertFalse(state.canUndo); XCTAssertFalse(state.canRedo)
        await state.jump(to: "3")
        await state.commitBookmark(title: "Return here")
        XCTAssertTrue(state.model.snapshot.dirty)
        XCTAssertTrue(state.canUndo); XCTAssertFalse(state.canRedo)
        XCTAssertEqual(state.bookmarks.map(\.title), ["Return here"])
        XCTAssertEqual(state.pageString, "3")
        let edited = state.model.snapshot.currentRevisionID
        let ticket = try state.model.requestClose()
        XCTAssertTrue(ticket.requiresSaveCopy)
        try await state.model.resolveClose(.cancel, for: ticket)
        XCTAssertFalse(state.model.presentation.isClosed)
        let stillOpen = try await reader.snapshot(session: original.sessionID)
        XCTAssertEqual(stillOpen.currentRevisionID, edited)
        await state.moveHistory(redo: false)
        XCTAssertEqual(state.model.snapshot.currentRevisionID, original.currentRevisionID)
        XCTAssertFalse(state.canUndo); XCTAssertTrue(state.canRedo)
        XCTAssertTrue(state.bookmarks.isEmpty)
        await state.moveHistory(redo: true)
        XCTAssertEqual(state.model.snapshot.currentRevisionID, edited)
        XCTAssertTrue(state.canUndo); XCTAssertFalse(state.canRedo)
        XCTAssertEqual(state.bookmarks.map(\.title), ["Return here"])
        let discard = try state.model.requestClose()
        try await state.model.resolveClose(.discard, for: discard)
        XCTAssertTrue(state.model.presentation.isClosed)
        try await reader.finish()
    }

    private func assertSidebarKeyboardActivation(characters: String, keyCode: UInt16) async throws {
        let f = try await T030KeyboardTestSupport.fixture()
        addTeardownBlock { try await f.finish() }
        let state = ReaderDocumentState(snapshot: f.session, service: f.reader)
        await state.loadPresentation()
        XCTAssertTrue(state.canEditBookmarks)
        for (page, name) in [("2", "Second page"), ("4", "Fourth page")] {
            await state.jump(to: page)
            XCTAssertEqual(state.pageString, page)
            await state.commitBookmark(title: name)
        }
        XCTAssertEqual(state.bookmarks.map(\.title), ["Second page", "Fourth page"])
        await state.jump(to: "1")
        XCTAssertEqual(state.pageString, "1")
        state.selectedBookmarkID = nil
        let committed = state.model.snapshot

        // Host the real sidebar. Its private representable/coordinator is reached
        // solely through the native view tree, never a test-only production API.
        let host = NSHostingView(rootView: ReaderSidebar(state: state))
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 500)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host; window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        let ready = try await T030KeyboardTestSupport.waitUntil {
            host.layoutSubtreeIfNeeded()
            return self.bookmarkOutline(in: host)?.numberOfRows == 2
        }
        XCTAssertTrue(ready, "The real hosted sidebar must expose both committed bookmark rows")
        let outline = try XCTUnwrap(bookmarkOutline(in: host))
        XCTAssertEqual(outline.accessibilityLabel(), "PDF Bookmarks")
        // Each key must follow both native selections, including a nonfirst row.
        // Reset the page before selection so selection alone cannot pass activation.
        for (title, page) in [("Fourth page", "4"), ("Second page", "2")] {
            let row = try XCTUnwrap(state.bookmarks.firstIndex { $0.title == title })
            let bookmark = state.bookmarks[row]
            await state.jump(to: "1")
            XCTAssertEqual(state.pageString, "1")
            XCTAssertFalse(state.commandsBlocked)
            XCTAssertTrue(window.makeFirstResponder(outline))
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            XCTAssertEqual(outline.selectedRow, row)
            XCTAssertEqual(state.selectedBookmarkID, bookmark.id)
            XCTAssertEqual(outline.clickedRow, -1, "Setup must not supply a mouse/clickedRow activation")
            let cell = try XCTUnwrap(outline.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTextField)
            XCTAssertEqual(cell.stringValue, title)
            XCTAssertNotEqual(state.selectedPageID, bookmark.anchor.pageID)
            XCTAssertTrue(window.firstResponder === outline)
            let focusRequest = state.documentFocusRequest

            try T030KeyboardTestSupport.sendKey(characters, keyCode: keyCode, to: window)
            let navigated = try await T030KeyboardTestSupport.waitUntil {
                state.selectedPageID == bookmark.anchor.pageID && !state.commandsBlocked
            }
            XCTAssertTrue(navigated, "Native key code \(keyCode) must activate selected row \(row) without a mouse")
            XCTAssertEqual(state.selectedPageID, bookmark.anchor.pageID)
            XCTAssertEqual(state.pageString, page)
            XCTAssertGreaterThan(state.documentFocusRequest, focusRequest)
            XCTAssertEqual(outline.clickedRow, -1)
            XCTAssertEqual(state.model.snapshot, committed, "Keyboard navigation must not edit the canonical revision")
        }
        let canonical = try await f.store.snapshot(sessionID: f.session.sessionID)
        XCTAssertEqual(canonical, committed)
        let source = try await f.files.read("keyboard.pdf")
        XCTAssertEqual(source, f.bytes)
    }

    private func bookmarkOutline(in view: NSView) -> NSOutlineView? {
        if let outline = view as? NSOutlineView { return outline }
        return view.subviews.lazy.compactMap { self.bookmarkOutline(in: $0) }.first
    }

    func testRealSaveCollisionKeepsDirtyRevisionAndCancelledCloseDoesNotPublish() async throws {
        let files = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await files.finish() }
        let root = files.url("t029-collision")
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient())
        let snapshot = try await reader.open(.init(id: UUID(), selectedURL: files.url("a.pdf"), role: .sourceRead))
        let state = ReaderDocumentState(snapshot: snapshot, service: reader)
        await state.loadPresentation()
        await state.commitBookmark(title: "Keep this")
        let before = state.model.snapshot
        do {
            try await state.model.saveAs(.init(id: UUID(), selectedURL: files.url("collision.pdf"), role: .outputWrite))
            XCTFail("Existing destination accepted")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .nameCollision) }
        XCTAssertEqual(state.model.snapshot, before)
        XCTAssertTrue(state.model.snapshot.dirty)
        let ticket = try state.model.requestClose()
        try await state.model.resolveClose(.cancel, for: ticket)
        XCTAssertFalse(state.model.presentation.isClosed)
        let close = try state.model.requestClose()
        try await state.model.resolveClose(.discard, for: close)
        try await reader.finish()
    }
}
