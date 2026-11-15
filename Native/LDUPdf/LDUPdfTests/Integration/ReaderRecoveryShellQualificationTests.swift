import Foundation
import XCTest
@testable import LDUPdf

@MainActor final class ReaderRecoveryShellQualificationTests: XCTestCase {
    func testOneExplicitRecoveryClearsBothReaderGatesAfterActualWorkerFailure() async throws {
        let files = try await ReaderOwnedFixtures.make()
        let root = files.url("single-recovery-store")
        let client = DocumentWorkerClient()
        let service = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: client)
        let application = ReaderApplicationState(service: service)
        let window = ReaderWindowState(application: application)
        application.register(window)
        addTeardownBlock { try await service.finish(); try await files.finish() }
        await window.openSelected(files.url("a.pdf"))
        let state = try XCTUnwrap(window.active)
        XCTAssertTrue(state.canRead)
        let original = state.model.snapshot
        client.armFoundationForQualification(.nativeEntered)
        let search = Task { await state.search("ordinary literal phrase") }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while state.model.presentation.operationID == nil, clock.now < deadline { await Task.yield() }
        let id = try XCTUnwrap(state.model.presentation.operationID)
        addTeardownBlock { _ = try? await client.controlFoundationForQualification(id, action: "release") }
        var held = false
        while clock.now < deadline {
            do {
                if let phase = try await client.controlFoundationForQualification(id, action: "observe"), phase.phase == .nativeHeld {
                    held = true; break
                }
            } catch let error as OperationError where error.code == .resourceLimit { }
            await Task.yield()
        }
        XCTAssertTrue(held, "Must interrupt an actual held signed worker request")
        let token = try XCTUnwrap(client.deadlineTokenForQualification(id))
        XCTAssertTrue(client.expireHostDeadlineForQualification(id, token: token))
        await search.value
        XCTAssertTrue(state.model.presentation.requiresRecovery)
        XCTAssertTrue(state.requiresWorkerRecovery)
        XCTAssertTrue(application.requiresRecovery)
        XCTAssertFalse(state.canRead)

        window.recover() // Exactly one explicit UI-command entry point; no automatic replay.
        let recoveredDeadline = clock.now.advanced(by: .seconds(8))
        while application.admission.isBusy, clock.now < recoveredDeadline { await Task.yield() }
        XCTAssertFalse(application.admission.isBusy)
        XCTAssertFalse(state.model.presentation.requiresRecovery)
        XCTAssertFalse(state.requiresWorkerRecovery)
        XCTAssertFalse(application.requiresRecovery)
        XCTAssertTrue(state.canRead)
        XCTAssertFalse(state.commandsBlocked)
        XCTAssertTrue(state.canSearch)
        XCTAssertEqual(state.model.snapshot, original)
        XCTAssertEqual(state.searchPosition, "0 of 0", "Failed search must not be replayed")
        await state.search("ordinary literal phrase")
        XCTAssertEqual(state.searchPosition, "1 of 2")
        XCTAssertTrue(client.foundationDrained)
        application.unregister(window)
    }
}
