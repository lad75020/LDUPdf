import CryptoKit
import Foundation
import XCTest
@testable import LDUPdf

@MainActor final class PageRoundTripTests: XCTestCase {
    func testQ4LowDiskAfterVerifiedStageRefusesCommitAndPreservesExactFiles() async throws {
        let fault = PageRoundTripDiskFault()
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("Q4-" + UUID().uuidString)
        let sourceURL = root.appendingPathComponent("selected.pdf")
        let workspace = root.appendingPathComponent("private")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let original = T048SyntheticPDF.pdf(T048SyntheticPDF.a)
        try original.write(to: sourceURL, options: .withoutOverwriting)
        let store = SessionStore(rootURL: workspace) { point in try await fault.check(point) }
        let reader = try ReaderDocumentService(store: store, workspaceURL: workspace, client: DocumentWorkerClient())
        addTeardownBlock {
            defer { try? FileManager.default.removeItem(at: root) }
            try await reader.finish()
        }
        let opened = try await reader.open(.init(id: UUID(), selectedURL: sourceURL, role: .sourceRead))
        let revision = try XCTUnwrap(opened.currentRevisionID)
        let baseline = try Self.inventory(workspace)
        let selection = PageSelection(source: .init(sessionID: opened.sessionID, revisionID: revision),
            range: .init(pageIDs: [opened.pageIDs[1]]))
        func request() -> OperationRequest {
            let id = UUID()
            return .init(operationID: id, sessionID: opened.sessionID, expectedRevisionID: revision,
                command: .pages(command: .delete(selection: selection)), idempotencyKey: id)
        }
        await fault.arm()
        do { _ = try await reader.pages(request()); XCTFail("Low disk must refuse the verified page mutation") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .diskFull) }
        let hits = await fault.hits
        XCTAssertEqual(hits, 1, "Must reach the durable snapshot checkpoint after the native stage")
        let after = try await reader.snapshot(session: opened.sessionID)
        let reopened = try await SessionStore(rootURL: workspace).reopen(sessionID: opened.sessionID)
        XCTAssertEqual(after, opened)
        XCTAssertEqual(reopened, opened)
        XCTAssertEqual(try Self.inventory(workspace), baseline)
        XCTAssertEqual(try Data(contentsOf: sourceURL), original)
        let retry = try await reader.pages(request())
        let changed = try XCTUnwrap(retry.session)
        XCTAssertEqual(changed.pageIDs, [opened.pageIDs[0], opened.pageIDs[2], opened.pageIDs[3]])
        XCTAssertEqual(try Data(contentsOf: sourceURL), original)
    }

    func testQ4PublishedInsertAndBothMoveSidesForIndependentReadback() async throws {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("Q4-outputs-" + UUID().uuidString)
        let workspace = root.appendingPathComponent("private")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace), workspaceURL: workspace, client: DocumentWorkerClient())
        addTeardownBlock {
            defer { try? FileManager.default.removeItem(at: root) }
            try await reader.finish()
        }
        let originalA = T048SyntheticPDF.pdf(T048SyntheticPDF.a), originalB = T048SyntheticPDF.pdf(T048SyntheticPDF.b)
        func attach(_ name: String, _ data: Data) {
            let item = XCTAttachment(data: data, uniformTypeIdentifier: "com.adobe.pdf")
            item.name = "Q4-\(name)-\(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())"
            item.lifetime = .keepAlways
            add(item)
        }
        func open(_ name: String, _ bytes: Data) async throws -> DocumentSession {
            let url = root.appendingPathComponent(name + ".pdf")
            try bytes.write(to: url, options: .withoutOverwriting)
            return try await reader.open(.init(id: UUID(), selectedURL: url, role: .sourceRead))
        }
        func binding(_ session: DocumentSession) throws -> OperationSourceBinding {
            .init(sessionID: session.sessionID, revisionID: try XCTUnwrap(session.currentRevisionID))
        }
        func output(_ name: String) -> FileAccessSelection {
            .init(id: UUID(), selectedURL: root.appendingPathComponent(name + ".pdf"), role: .outputWrite)
        }
        let a = try await open("a", originalA), b = try await open("b", originalB)
        let insertA = try await open("insert-source", originalA)
        let ib = try binding(insertA), op = UUID()
        let occurrences = PageSelection(source: ib, range: .init(pageIDs: [insertA.pageIDs[3], insertA.pageIDs[1], insertA.pageIDs[3]]))
        let insertedResult = try await reader.pages(.init(operationID: op, sessionID: ib.sessionID, expectedRevisionID: ib.revisionID,
            command: .pages(command: .insert(sources: [occurrences], at: 1)), idempotencyKey: op))
        let inserted = try XCTUnwrap(insertedResult.session)
        XCTAssertEqual(inserted.pageIDs.count, 7)
        _ = try await reader.saveCopy(session: inserted.sessionID, revision: try XCTUnwrap(inserted.currentRevisionID),
            selection: output("inserted"), operationID: UUID())
        let moved = try await reader.movePages(.init(operationID: UUID(),
            source: .init(source: try binding(a), range: .init(pageIDs: [a.pageIDs[3], a.pageIDs[1]])),
            destination: try binding(b), at: 1, sourceOutput: output("moved-left"), destinationOutput: output("moved-right")))
        XCTAssertEqual(moved.transaction.outcome, .committed)
        XCTAssertEqual(moved.publications.count, 2)
        XCTAssertTrue(moved.publications.allSatisfy { $0.receipt != nil && $0.failure == nil })
        for name in ["inserted", "moved-left", "moved-right"] {
            let url = try XCTUnwrap(output(name).selectedURL)
            let bytes = try Data(contentsOf: url)
            let reopened = try await reader.open(.init(id: UUID(), selectedURL: url, role: .sourceRead))
            XCTAssertEqual(reopened.pageIDs.count, name == "inserted" ? 7 : (name == "moved-left" ? 2 : 4))
            attach(name, bytes)
        }
        for (name, original) in [("a", originalA), ("b", originalB), ("insert-source", originalA)] {
            let after = try Data(contentsOf: root.appendingPathComponent(name + ".pdf"))
            XCTAssertEqual(after, original)
            attach(name, after)
        }
    }

    private static func inventory(_ root: URL) throws -> [String: SHA256.Digest] {
        let entries = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var files: [String: SHA256.Digest] = [:]
        for case let url as URL in entries where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            files[String(url.path.dropFirst(root.path.count))] = SHA256.hash(data: try Data(contentsOf: url))
        }
        return files
    }
}

private actor PageRoundTripDiskFault {
    private var armed = false
    private(set) var hits = 0
    func arm() { armed = true }
    func check(_ point: SessionPersistenceCheckpoint) throws {
        guard armed, case .snapshotDurableBeforeJournal = point.phase else { return }
        armed = false
        hits += 1
        throw OperationError(code: .diskFull)
    }
}
