import CoreGraphics
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// T050 tests-first source. Native compile/run is deliberately left to the parent.
/// Only selected owned T048 fixtures, the real worker and real SessionStore are used.
@MainActor final class MultiDocumentMoveTests: XCTestCase {
    func testRealWorkerMoveCommitsBothRevisionsAndReopensLiteralOrder() async throws {
        let f = try await fixture()
        let result = try await f.reader.movePages(f.request())
        XCTAssertEqual(result.transaction.outcome, .committed)
        try result.transaction.validate()
        XCTAssertEqual(result.transaction.committedSessionIDs, [f.a.sessionID, f.b.sessionID])
        XCTAssertEqual(result.publications.count, 2)
        XCTAssertTrue(result.publications.allSatisfy { $0.receipt == nil && $0.failure == nil })
        let source = try XCTUnwrap(result.sessions.first { $0.sessionID == f.a.sessionID })
        let destination = try XCTUnwrap(result.sessions.first { $0.sessionID == f.b.sessionID })
        XCTAssertEqual(source.pageIDs, [f.a.pageIDs[0], f.a.pageIDs[2]])
        XCTAssertEqual(destination.pageIDs.first, f.b.pageIDs[0])
        XCTAssertEqual(destination.pageIDs.last, f.b.pageIDs[1])
        let moved = result.transaction.movedOccurrences
        XCTAssertEqual(moved.map(\.sourcePageID), [f.a.pageIDs[3], f.a.pageIDs[1]])
        XCTAssertEqual(Array(destination.pageIDs[1...2]), moved.map(\.destinationPageID))
        XCTAssertTrue(Set(moved.map(\.destinationPageID)).isDisjoint(with: f.a.pageIDs + f.b.pageIDs))
        XCTAssertEqual(Set(moved.map(\.destinationPageID)).count, 2)
        let fresh = SessionStore(rootURL: f.workspace)
        let reopenedA = try await fresh.reopen(sessionID: f.a.sessionID)
        let reopenedB = try await fresh.reopen(sessionID: f.b.sessionID)
        XCTAssertEqual(reopenedA, source); XCTAssertEqual(reopenedB, destination)
        try await f.assertPDF(source, expected: [T048SyntheticPDF.a1, T048SyntheticPDF.a3])
        try await f.assertPDF(destination, expected: [T048SyntheticPDF.b1, T048SyntheticPDF.a4,
                                                    T048SyntheticPDF.a2, T048SyntheticPDF.b2])
        // Practical host continuation: reader presentation and ordinary Save As.
        let presentation = try await f.reader.presentationSnapshot(session: destination.sessionID,
            revision: XCTUnwrap(destination.currentRevisionID))
        XCTAssertEqual(presentation.pageManifest.pageIDs, destination.pageIDs)
        let saved = try await f.reader.saveCopy(session: destination.sessionID,
            revision: XCTUnwrap(destination.currentRevisionID), selection: f.output("later-save.pdf"), operationID: UUID())
        XCTAssertFalse(saved.dirty)
        XCTAssertEqual(try Data(contentsOf: f.root.appendingPathComponent("later-save.pdf")),
                       try f.bytes(destination))
        try f.assertOriginals()
    }

    func testPairedPersistenceFailureLeavesExactOldNamespaceAndNoUndo() async throws {
        let fault = T050PersistenceFault()
        let f = try await fixture(checkpoint: { point in try await fault.reached(point) })
        await fault.arm()
        let before = try f.privateBytes()
        await refusal(.destinationUnavailable) { _ = try await f.reader.movePages(f.request()) }
        let reached = await fault.count
        XCTAssertEqual(reached, 1, "Fault must reach real durable shadow snapshots, not blanket refusal")
        try await f.assertUnchanged(before)
        await refusal(.revisionConflict) {
            _ = try await f.reader.undo(session: f.a.sessionID, revision: XCTUnwrap(f.a.currentRevisionID),
                                      redo: false, operationID: UUID())
        }
    }

    func testSignedSourceFidelityRefusalLeavesBothPrivateRevisionsUnchanged() async throws {
        let f = try await fixture(signed: true)
        let before = try f.privateBytes()
        await refusal(.fidelityRequiresReview) { _ = try await f.reader.movePages(f.request()) }
        try await f.assertUnchanged(before)
    }

    func testBothDurableCandidatesRemainInvisibleUntilSingleAuthorityChoice() async throws {
        let arrival = expectation(description: "Both real private candidates are durable")
        let gate = T050CommitGate(arrival)
        let f = try await fixture(checkpoint: { point in await gate.reached(point) })
        await gate.arm()
        let move = try f.request()
        let task = Task { @MainActor in try await f.reader.movePages(move) }
        let status = await XCTWaiter.fulfillment(of: [arrival], timeout: 15)
        do {
            XCTAssertEqual(status, .completed)
            let liveA = try await f.reader.store.snapshot(sessionID: f.a.sessionID)
            let liveB = try await f.reader.store.snapshot(sessionID: f.b.sessionID)
            XCTAssertEqual(liveA, f.a); XCTAssertEqual(liveB, f.b)
            let fresh = SessionStore(rootURL: f.workspace)
            let diskA = try await fresh.reopen(sessionID: f.a.sessionID)
            let diskB = try await fresh.reopen(sessionID: f.b.sessionID)
            XCTAssertEqual(diskA, f.a); XCTAssertEqual(diskB, f.b)
        } catch {
            await gate.release(); _ = try? await task.value; throw error
        }
        await gate.release()
        let result = try await task.value
        XCTAssertEqual(result.transaction.outcome, .committed)
        XCTAssertTrue(result.sessions.allSatisfy { $0.revisions.count == 2 })
        try f.assertOriginals()
    }

    func testClosedDestinationAndWrongRevisionCannotSupplyMoveAuthority() async throws {
        let f = try await fixture()
        let before = try f.privateBytes()
        let move = try f.request()
        let stale = MultiDocumentMoveRequest(operationID: UUID(), source: move.source,
            destination: .init(sessionID: f.b.sessionID, revisionID: .init(rawValue: UUID())), at: move.at,
            sourceOutput: nil, destinationOutput: nil)
        await refusal(.revisionConflict) { _ = try await f.reader.movePages(stale) }
        try await f.reader.close(session: f.b.sessionID, operationID: UUID())
        await refusal(.revisionConflict) { _ = try await f.reader.movePages(move) }
        try await f.assertUnchanged(before)
    }

    func testMoveIntentStillRefusesLegacyInputsWithoutPublicationOrHistory() async throws {
        let f = try await fixture()
        let before = try f.privateBytes()
        let inputs: [ReaderDocumentService.Input] = [.query, .bookmarks, .bookmark, .history(false),
            .history(true), .close, .save(f.output("must-not-exist.pdf"))]
        for input in inputs {
            let move = try f.request()
            await refusal(.unsupportedContent) { _ = try await f.reader.perform(move.operation, input: input) }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("must-not-exist.pdf").path))
        try await f.assertUnchanged(before)
    }

    func testSelectedSourceRevalidationAfterDurableStagingPreventsAuthorityChange() async throws {
        let arrival = expectation(description: "Durable pair before original mutation")
        let gate = T050CommitGate(arrival)
        let f = try await fixture(checkpoint: { point in await gate.reached(point) })
        let before = try f.privateBytes()
        await gate.arm()
        let move = try f.request()
        let task = Task { @MainActor in try await f.reader.movePages(move) }
        let status = await XCTWaiter.fulfillment(of: [arrival], timeout: 15)
        XCTAssertEqual(status, .completed)
        do {
            var changed = f.originalB; changed.append(10)
            try changed.write(to: f.root.appendingPathComponent("b.pdf"))
        } catch { await gate.release(); _ = try? await task.value; throw error }
        await gate.release()
        await refusal(.sourceChanged) { _ = try await task.value }
        try f.originalB.write(to: f.root.appendingPathComponent("b.pdf"))
        try await f.assertUnchanged(before)
    }

    func testCancellationWithBothDurableCandidatesAbortsBeforeNamespaceExchange() async throws {
        let arrival = expectation(description: "Durable candidates before cancellation")
        let gate = T050CommitGate(arrival)
        let f = try await fixture(checkpoint: { point in await gate.reached(point) })
        let before = try f.privateBytes()
        await gate.arm()
        let move = try f.request()
        let task = Task { @MainActor in try await f.reader.movePages(move) }
        let status = await XCTWaiter.fulfillment(of: [arrival], timeout: 15)
        XCTAssertEqual(status, .completed)
        await f.reader.cancel(move.operationID)
        await gate.release()
        await refusal(.cancelled) { _ = try await task.value }
        XCTAssertTrue(f.reader.client.foundationDrained)
        try await f.assertUnchanged(before)
    }

    func testDuplicateSelectionAndSameDocumentRefuseBeforeMutation() async throws {
        let f = try await fixture()
        let before = try f.privateBytes()
        await refusal(.unsupportedContent) {
            _ = try await f.reader.movePages(f.request(indices: [1, 1]))
        }
        await refusal(.revisionConflict) {
            _ = try await f.reader.movePages(f.request(destination: f.a))
        }
        await refusal(.unsupportedContent) {
            _ = try await f.reader.movePages(f.request(indices: [0, 1, 2, 3]))
        }
        try await f.assertUnchanged(before)
    }

    #if DEBUG
    func testChangedSelectedSourceAfterDestinationStageRollsBackPair() async throws {
        let f = try await fixture()
        let before = try f.privateBytes()
        var reached = false
        f.reader.observeMoveForQualification { point in
            if case .destinationStaged = point {
                reached = true
                var changed = f.originalA; changed.append(10)
                try changed.write(to: f.root.appendingPathComponent("a.pdf"))
            }
        }
        await refusal(.sourceChanged) { _ = try await f.reader.movePages(f.request()) }
        XCTAssertTrue(reached)
        // Restore only the test-owned deliberately mutated original before audit.
        try f.originalA.write(to: f.root.appendingPathComponent("a.pdf"))
        try await f.assertUnchanged(before)
    }

    func testTamperedSecondStagePreventsBothCommits() async throws {
        let f = try await fixture()
        let before = try f.privateBytes()
        var reached = false
        f.reader.observeMoveForQualification { point in
            if case .bothStaged(_, let source) = point {
                reached = true
                var bytes = try Data(contentsOf: source); bytes.append(10)
                try bytes.write(to: source)
            }
        }
        await refusal(.verificationFailed) { _ = try await f.reader.movePages(f.request()) }
        XCTAssertTrue(reached)
        try await f.assertUnchanged(before)
    }

    func testEitherStaleBaseAfterStagesPreservesWinnerAndOtherDocument() async throws {
        for staleSource in [true, false] {
            let f = try await fixture()
            var winner: DocumentSession?
            f.reader.observeMoveForQualification { point in
                if case .bothStaged = point {
                    winner = try await f.advance(staleSource ? f.a : f.b)
                }
            }
            await refusal(.revisionConflict) { _ = try await f.reader.movePages(f.request()) }
            let committedWinner = try XCTUnwrap(winner)
            let fresh = SessionStore(rootURL: f.workspace)
            let a = try await fresh.reopen(sessionID: f.a.sessionID)
            let b = try await fresh.reopen(sessionID: f.b.sessionID)
            XCTAssertEqual(a, staleSource ? committedWinner : f.a)
            XCTAssertEqual(b, staleSource ? f.b : committedWinner)
            try f.assertOriginals()
            try await f.reader.finish()
        }
    }

    func testCancellationAfterBothStagesLeavesNoCommitAndDrains() async throws {
        let f = try await fixture()
        let before = try f.privateBytes()
        let id = UUID()
        var reached = false
        f.reader.observeMoveForQualification { point in
            if case .bothStaged = point { reached = true; await f.reader.cancel(id) }
        }
        await refusal(.cancelled) { _ = try await f.reader.movePages(f.request(id: id)) }
        XCTAssertTrue(reached); XCTAssertTrue(f.reader.client.foundationDrained)
        try await f.assertUnchanged(before)
    }

    func testCancellationAfterPrivateCommitStillReturnsAuthoritativeTransaction() async throws {
        let f = try await fixture()
        let move = try f.request()
        let observed = T050Counter()
        // Existing post-commit owned-stage cleanup hook; it cannot supply a
        // revision, receipt or success and cancellation occurs after admission.
        f.reader.observeNextStageCleanupForQualification { _ in
            await observed.increment()
            await f.reader.cancel(move.operationID)
        }
        let result = try await f.reader.movePages(move)
        let count = await observed.count
        XCTAssertEqual(count, 1)
        XCTAssertEqual(result.transaction.outcome, .committed)
        XCTAssertNil(result.postCommitFailure)
        let fresh = SessionStore(rootURL: f.workspace)
        for session in result.sessions {
            let reopened = try await fresh.reopen(sessionID: session.sessionID)
            XCTAssertEqual(reopened, session)
        }
        try f.assertOriginals()
    }
    #endif

    func testIndependentPartialSaveAsCollisionPreservesCommittedPairAndExactBytes() async throws {
        for collideSource in [true, false] {
            let f = try await fixture()
            let sentinel = Data("T050 OWNED COLLISION MUST REMAIN EXACT".utf8)
            let collision = collideSource ? "source-copy.pdf" : "destination-copy.pdf"
            try sentinel.write(to: f.root.appendingPathComponent(collision), options: .withoutOverwriting)
            let result = try await f.reader.movePages(f.request(sourceOutput: f.output("source-copy.pdf"),
                destinationOutput: f.output("destination-copy.pdf")))
            XCTAssertEqual(result.transaction.outcome, .committed)
            XCTAssertEqual(result.publications.count, 2)
            let failed = try XCTUnwrap(result.publications.first { $0.sessionID == (collideSource ? f.a.sessionID : f.b.sessionID) })
            let succeeded = try XCTUnwrap(result.publications.first { $0.sessionID == (collideSource ? f.b.sessionID : f.a.sessionID) })
            XCTAssertEqual(failed.failure?.code, .nameCollision); XCTAssertNil(failed.receipt)
            XCTAssertNil(succeeded.failure); XCTAssertNotNil(succeeded.receipt)
            XCTAssertEqual(try Data(contentsOf: f.root.appendingPathComponent(collision)), sentinel)
            let published = try XCTUnwrap(result.sessions.first { $0.sessionID == succeeded.sessionID })
            let name = collideSource ? "destination-copy.pdf" : "source-copy.pdf"
            XCTAssertEqual(try Data(contentsOf: f.root.appendingPathComponent(name)), try f.bytes(published))
            let fresh = SessionStore(rootURL: f.workspace)
            for session in result.sessions {
                let reopened = try await fresh.reopen(sessionID: session.sessionID)
                XCTAssertEqual(reopened.currentRevisionID, session.currentRevisionID)
                XCTAssertNotEqual(reopened.currentRevisionID, session.sessionID == f.a.sessionID ? f.a.currentRevisionID : f.b.currentRevisionID)
            }
            try f.assertOriginals()
            try await f.reader.finish()
        }
    }

    #if DEBUG
    func testFirstOutputCleanupUncertaintyBlocksSecondWithoutLosingReceipt() async throws {
        let f = try await fixture(expectRecoveryOnFinish: true)
        f.reader.observeMoveForQualification { point in
            guard case .outputReadBack(let id) = point, id == f.a.sessionID else { return }
            f.reader.cleanupUncertain = true
            throw OperationError(code: .recoveryRequired)
        }
        let result = try await f.reader.movePages(f.request(sourceOutput: f.output("first.pdf"), destinationOutput: f.output("second.pdf")))
        XCTAssertEqual(result.transaction.outcome, .committed)
        XCTAssertEqual(result.publications.map { $0.failure?.code }, [.recoveryRequired, .recoveryRequired])
        XCTAssertNotNil(result.publications.first?.receipt)
        XCTAssertNil(result.publications.last?.receipt)
        XCTAssertTrue(f.reader.cleanupUncertain)
        XCTAssertTrue(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("first.pdf").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.root.appendingPathComponent("second.pdf").path))
        try f.assertOriginals()
    }
    #endif

    func testUnrelatedOpenSessionRemainsReadableAndSaveableAfterMove() async throws {
        let f = try await fixture()
        let thirdURL = f.root.appendingPathComponent("third.pdf")
        let original = T048SyntheticPDF.pdf(T048SyntheticPDF.a)
        try original.write(to: thirdURL, options: .withoutOverwriting)
        let third = try await f.reader.open(.init(id: UUID(), selectedURL: thirdURL, role: .sourceRead))
        let revision = try XCTUnwrap(third.currentRevisionID)
        let before = try await f.reader.presentationSnapshot(session: third.sessionID, revision: revision)
        let move = try await f.reader.movePages(f.request())
        XCTAssertEqual(move.transaction.outcome, .committed)
        let observed = try await f.reader.snapshot(session: third.sessionID)
        XCTAssertEqual(observed, third)
        let after = try await f.reader.presentationSnapshot(session: third.sessionID, revision: revision)
        XCTAssertEqual(after.readOnlyData, before.readOnlyData)
        _ = try await f.reader.saveCopy(session: third.sessionID, revision: revision,
            selection: f.output("third-copy.pdf"), operationID: UUID())
        XCTAssertEqual(try Data(contentsOf: f.root.appendingPathComponent("third-copy.pdf")), original)
        XCTAssertEqual(try Data(contentsOf: thirdURL), original)
    }

    private func fixture(signed: Bool = false, expectRecoveryOnFinish: Bool = false,
        checkpoint: (@Sendable (SessionPersistenceCheckpoint) async throws -> Void)? = nil) async throws -> T050Fixture {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T050-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let a = T048SyntheticPDF.pdf(T048SyntheticPDF.a, signed: signed)
        let b = T048SyntheticPDF.pdf(T048SyntheticPDF.b)
        try a.write(to: root.appendingPathComponent("a.pdf"), options: .withoutOverwriting)
        try b.write(to: root.appendingPathComponent("b.pdf"), options: .withoutOverwriting)
        let workspace = root.appendingPathComponent("private")
        let store = SessionStore(rootURL: workspace, checkpoint: checkpoint)
        let reader = try ReaderDocumentService(store: store, workspaceURL: workspace, client: DocumentWorkerClient())
        addTeardownBlock {
            defer { try? FileManager.default.removeItem(at: root) }
            if expectRecoveryOnFinish {
                do { try await reader.finish(); XCTFail("Expected the recovery latch to survive operation completion") }
                catch { XCTAssertEqual((error as? OperationError)?.code, .recoveryRequired) }
            } else {
                try await reader.finish()
            }
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("a.pdf")), a)
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("b.pdf")), b)
        }
        let openedA = try await reader.open(.init(id: UUID(), selectedURL: root.appendingPathComponent("a.pdf"), role: .sourceRead))
        let openedB = try await reader.open(.init(id: UUID(), selectedURL: root.appendingPathComponent("b.pdf"), role: .sourceRead))
        return T050Fixture(root: root, workspace: workspace, reader: reader, a: openedA, b: openedB, originalA: a, originalB: b)
    }
    private func refusal(_ code: OperationErrorCode, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("Expected \(code)") }
        catch { XCTAssertEqual((error as? OperationError)?.code, code) }
    }
}

private actor T050PersistenceFault {
    private var armed = false
    private(set) var count = 0
    func arm() { armed = true }
    func reached(_ point: SessionPersistenceCheckpoint) throws {
        if armed { count += 1; armed = false; throw OperationError(code: .destinationUnavailable) }
    }
}

private actor T050Counter {
    private(set) var count = 0
    func increment() { count += 1 }
}

private actor T050CommitGate {
    let arrival: XCTestExpectation
    private var armed = false
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ arrival: XCTestExpectation) { self.arrival = arrival }
    func arm() { armed = true }
    func reached(_ point: SessionPersistenceCheckpoint) async {
        guard armed else { return }
        armed = false
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            arrival.fulfill()
        }
    }
    func release() { armed = false; continuation?.resume(); continuation = nil }
}

@MainActor private struct T050Fixture {
    let root: URL
    let workspace: URL
    let reader: ReaderDocumentService
    let a: DocumentSession
    let b: DocumentSession
    let originalA: Data
    let originalB: Data

    func output(_ name: String) -> FileAccessSelection {
        .init(id: UUID(), selectedURL: root.appendingPathComponent(name), role: .outputWrite)
    }
    func request(id: UUID = UUID(), indices: [Int] = [3, 1], destination: DocumentSession? = nil,
                 sourceOutput: FileAccessSelection? = nil, destinationOutput: FileAccessSelection? = nil) throws -> MultiDocumentMoveRequest {
        let to = destination ?? b
        return MultiDocumentMoveRequest(operationID: id,
            source: .init(source: .init(sessionID: a.sessionID, revisionID: try XCTUnwrap(a.currentRevisionID)),
                          range: .init(pageIDs: indices.map { a.pageIDs[$0] })),
            destination: .init(sessionID: to.sessionID, revisionID: try XCTUnwrap(to.currentRevisionID)), at: 1,
            sourceOutput: sourceOutput, destinationOutput: destinationOutput)
    }
    func bytes(_ session: DocumentSession) throws -> Data {
        let revision = try XCTUnwrap(session.revisions.first { $0.revisionID == session.currentRevisionID })
        return try Data(contentsOf: workspace.appendingPathComponent("sessions")
            .appendingPathComponent(session.sessionID.rawValue.uuidString.lowercased())
            .appendingPathComponent(revision.privateRelativePath.rawValue))
    }
    func assertOriginals() throws {
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("a.pdf")), originalA)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("b.pdf")), originalB)
    }
    func privateBytes() throws -> [String: Data] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: workspace, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey]))
        var result: [String: Data] = [:]
        for case let url as URL in enumerator {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                result[String(url.path.dropFirst(workspace.path.count))] = try Data(contentsOf: url)
            } else {
                result[String(url.path.dropFirst(workspace.path.count)) + "/"] = Data()
            }
        }
        return result
    }
    func assertUnchanged(_ before: [String: Data]) async throws {
        let fresh = SessionStore(rootURL: workspace)
        let source = try await fresh.reopen(sessionID: a.sessionID)
        let destination = try await fresh.reopen(sessionID: b.sessionID)
        XCTAssertEqual(source, a); XCTAssertEqual(destination, b)
        XCTAssertEqual(try privateBytes(), before)
        try assertOriginals()
    }
    func advance(_ session: DocumentSession) async throws -> DocumentSession {
        let base = try XCTUnwrap(session.currentRevisionID), id = RevisionID(rawValue: UUID())
        let old = try XCTUnwrap(session.revisions.first { $0.revisionID == base })
        let ingress = PrivateRelativePath(rawValue: "test-stale-" + UUID().uuidString + ".pdf")
        let url = workspace.appendingPathComponent(ingress.rawValue)
        try bytes(session).write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        defer { try? FileManager.default.removeItem(at: url) }
        let revision = DocumentRevision(schemaVersion: 1, revisionID: id, parentRevisionID: base, contentHash: old.contentHash,
            privateRelativePath: .init(rawValue: "snapshots/" + id.rawValue.uuidString.lowercased() + ".pdf"),
            byteCount: old.byteCount, pageManifest: old.pageManifest, createdAt: Date(), triggeringOperationID: UUID(), verificationState: .verified)
        let delta = EditDelta(schemaVersion: 1, baseRevisionID: base, newRevisionID: id, affectedPageIDs: [], affectedResourceIDs: [],
            undoRevisionID: base, preservationReport: .init(preserved: [.pageOrder], lost: []), warnings: [])
        return try await reader.store.commit(sessionID: session.sessionID, expectedBase: base, revision: revision, delta: delta, snapshotFile: ingress)
    }
    func assertPDF(_ session: DocumentSession, expected: [T048SyntheticPDF.Page]) async throws {
        let data = try bytes(session)
        try await Task.detached {
            let actual = try XCTUnwrap(PDFDocument(data: data))
            let reference = try XCTUnwrap(PDFDocument(data: T048SyntheticPDF.pdf(expected)))
            XCTAssertEqual(actual.pageCount, expected.count)
            for i in expected.indices {
                let page = try XCTUnwrap(actual.page(at: i)), original = try XCTUnwrap(reference.page(at: i))
                XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines), expected[i].label)
                XCTAssertEqual(page.rotation, original.rotation)
                XCTAssertEqual(page.bounds(for: .mediaBox), original.bounds(for: .mediaBox))
                XCTAssertEqual(page.bounds(for: .cropBox), original.bounds(for: .cropBox))
                XCTAssertEqual(try T050Pixels.render(page), try T050Pixels.render(original))
            }
        }.value
    }
}

private nonisolated enum T050Pixels {
    static func render(_ page: PDFPage) throws -> Data {
        var data = Data(count: 160 * 160 * 4)
        try data.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 160, height: 160, bitsPerComponent: 8,
                bytesPerRow: 640, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let pdf = try XCTUnwrap(page.pageRef)
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 160, height: 160))
            context.concatenate(pdf.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 160, height: 160), rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(pdf)
        }
        return data
    }
}
