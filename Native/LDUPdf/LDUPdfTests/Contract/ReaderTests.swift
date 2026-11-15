import CoreGraphics
import CoreText
import PDFKit
import Darwin
import Foundation
import XCTest
@testable import LDUPdf

@MainActor
final class ReaderTests: XCTestCase {
    private var boundPort: (any ReaderContractPort)?
    private var port: any ReaderContractPort { boundPort! }
    private var fixtureStore: SessionStore!
    private var service: ReaderDocumentService!

    func testSelectedMultipageImportAndTwoDocumentIsolation() async throws {
        let f = try await fixture()
        let store = fixtureStore!
        let a = try await importSelected("a.pdf", f, store)
        let b = try await importSelected("b.pdf", f, store)
        XCTAssertEqual(a.pageIDs.count, 3); XCTAssertEqual(b.pageIDs.count, 2)
        XCTAssertNotEqual(a.sessionID, b.sessionID)
        XCTAssertNotEqual(a.currentRevisionID, b.currentRevisionID)
        XCTAssertTrue(Set(a.pageIDs).isDisjoint(with: b.pageIDs))
        let aSnapshot = try await store.snapshot(sessionID: a.sessionID)
        XCTAssertEqual(aSnapshot, a)
        // Genuine missing FileAccess.open→reader binding, AFTER independent fixture
        // checks and real foundation import. Never count this as shipped Open UI.
        let opened = try await port.open(selection("a.pdf", f))
        XCTAssertEqual(opened.pageIDs.count, 3)
        let second = try await port.open(selection("b.pdf", f))
        XCTAssertNotEqual(opened.sessionID, second.sessionID)
        XCTAssertEqual(second.pageIDs.count, 2)
    }

    func testLiteralPhraseResultsAndOrderedSteppingAreRevisionBound() async throws {
        let f = try await fixture(), store = fixtureStore!
        let a = try await importSelected("a.pdf", f, store)
        let b = try await importSelected("b.pdf", f, store)
        unchangedOnTeardown(a, store); unchangedOnTeardown(b, store)
        let revision = try XCTUnwrap(a.currentRevisionID)
        let result = try await port.query(request(a, .search(phrase: "ordinary literal phrase")))
        XCTAssertEqual(result.sessionID, a.sessionID); XCTAssertEqual(result.revisionID, revision)
        XCTAssertEqual(result.matches.map(\.pageID), [a.pageIDs[0], a.pageIDs[2]])
        for hit in result.matches {
            XCTAssertEqual(hit.sessionID, a.sessionID); XCTAssertEqual(hit.revisionID, revision)
            XCTAssertFalse(hit.boundingQuads.isEmpty)
            for q in hit.boundingQuads {
                for p in [q.lowerLeft, q.lowerRight, q.upperRight, q.upperLeft] {
                    XCTAssertTrue(p.x.isFinite && p.y.isFinite)
                    XCTAssertTrue((0...612).contains(p.x) && (0...792).contains(p.y))
                }
                XCTAssertGreaterThan(q.upperRight.x, q.lowerLeft.x)
                XCTAssertGreaterThan(q.upperRight.y, q.lowerLeft.y)
            }
        }
        let next = try await port.query(request(a, .step(resultSetID: result.resultSetID, fromIndex: 0, delta: 1)))
        XCTAssertEqual(next.anchor?.pageID, a.pageIDs[2])
        let previous = try await port.query(request(a, .step(resultSetID: result.resultSetID, fromIndex: 1, delta: -1)))
        XCTAssertEqual(previous.anchor?.pageID, a.pageIDs[0])
        await error(.unsupportedContent) { _ = try await self.port.query(self.request(a,
            .step(resultSetID: result.resultSetID, fromIndex: 1, delta: 1))) }
        await error(.revisionConflict) { _ = try await self.port.query(self.request(b,
            .step(resultSetID: result.resultSetID, fromIndex: 0, delta: 1))) }
        let noMatch = try await port.query(request(a, .search(phrase: ".*")))
        XCTAssertTrue(noMatch.matches.isEmpty, "Ordinary literal search must not interpret regex")
        let unchanged = try await store.snapshot(sessionID: a.sessionID)
        XCTAssertEqual(unchanged, a)
    }

    func testPageJumpAndDisplayStateNeverMutateRevisionOrSource() async throws {
        let f = try await fixture(), store = fixtureStore!
        let a = try await importSelected("a.pdf", f, store)
        unchangedOnTeardown(a, store)
        let anchor = ReaderAnchor(pageID: a.pageIDs[2], point: PDFPoint(x: 72, y: 700))
        let jumped = try await port.query(request(a, .jump(anchor: anchor)))
        XCTAssertEqual(jumped.anchor, anchor)
        for mode in ReaderDisplayMode.allCases {
            for appearance in ReaderAppearance.allCases {
                for fit in ReaderFit.allCases {
                    let state = ReaderViewState(display: mode, zoom: 1.5, fit: fit, appearance: appearance)
                    let result = try await port.query(request(a, .view(state: state)))
                    XCTAssertEqual(result.view, state)
                    XCTAssertEqual(result.revisionID, a.currentRevisionID)
                }
            }
        }
        await error(.revisionConflict) { _ = try await self.port.query(self.request(a,
            .jump(anchor: ReaderAnchor(pageID: PageID(rawValue: UUID()), point: anchor.point)))) }
        await error(.unsupportedContent) { _ = try await self.port.query(self.request(a,
            .jump(anchor: ReaderAnchor(pageID: a.pageIDs[0], point: PDFPoint(x: 613, y: 700))))) }
        let after = try await store.snapshot(sessionID: a.sessionID)
        XCTAssertEqual(after, a); XCTAssertFalse(after.dirty)
        let bytes = try await f.read("a.pdf")
        XCTAssertEqual(bytes, f.originals["a.pdf"])
    }

    func testExplicitOutlineEditsStableAnchorsSaveCopyReopenAndCollision() async throws {
        let f = try await fixture(), store = fixtureStore!
        let a = try await importSelected("a.pdf", f, store)
        let id = UUID(), removedID = UUID()
        let anchor = ReaderAnchor(pageID: a.pageIDs[2], point: PDFPoint(x: 72, y: 700))
        let added = try await port.bookmark(request(a, .addBookmark(id: id, title: "Chapter", anchor: anchor)))
        XCTAssertTrue(added.dirty); XCTAssertNotEqual(added.currentRevisionID, a.currentRevisionID)
        XCTAssertEqual(added.pageIDs, a.pageIDs)
        await error(.revisionConflict) { _ = try await self.port.bookmark(self.request(a,
            .renameBookmark(id: id, title: "Stale"))) }
        let renamed = try await port.bookmark(request(added, .renameBookmark(id: id, title: "Return here")))
        let extra = try await port.bookmark(request(renamed, .addBookmark(id: removedID, title: "Remove", anchor: anchor)))
        let final = try await port.bookmark(request(extra, .removeBookmark(id: removedID)))
        let outlines = try await port.bookmarks(session: final.sessionID, revision: XCTUnwrap(final.currentRevisionID))
        XCTAssertEqual(outlines, [ReaderBookmark(id: id, title: "Return here", anchor: anchor)])
        let navigation = try await port.query(request(final, .navigateBookmark(id: id)))
        XCTAssertEqual(navigation.anchor, anchor)
        await error(.revisionConflict) { _ = try await self.port.query(self.request(final, .navigateBookmark(id: removedID))) }
        let saved = try await port.saveCopy(session: final.sessionID, revision: XCTUnwrap(final.currentRevisionID),
            destination: f.url("copy.pdf"))
        XCTAssertEqual(saved.currentRevisionID, final.currentRevisionID)
        try await f.checkCopy("copy.pdf", bookmarkTitle: "Return here")
        for name in ["a.pdf", "collision.pdf", "copy.pdf"] {
            await error(.nameCollision) { _ = try await self.port.saveCopy(session: final.sessionID,
                revision: XCTUnwrap(final.currentRevisionID), destination: f.url(name)) }
        }
        try await port.close(session: saved.sessionID)
        let reopened = try await port.open(selection("copy.pdf", f))
        let persisted = try await port.bookmarks(session: reopened.sessionID, revision: XCTUnwrap(reopened.currentRevisionID))
        XCTAssertEqual(persisted.map(\.title), ["Return here"])
        // Reimport may assign fresh PageIDs: compare resolved page order, not UUIDs across imports.
        XCTAssertEqual(persisted.first?.anchor.pageID, reopened.pageIDs[2])
        try await f.checkCopy("copy.pdf", bookmarkTitle: "Return here")
    }

    func testLockedEmptyInvalidDeniedAndMovedInputsHaveActionableRefusals() async throws {
        let f = try await fixture()
        for (name, code) in [("locked.pdf", OperationErrorCode.passwordRequired), ("empty.pdf", .invalidPDF),
                             ("invalid.pdf", .invalidPDF), ("denied.pdf", .accessRevoked)] {
            await error(code) { _ = try await self.port.open(self.selection(name, f)) }
        }
        try await f.moveSource()
        await error(.accessRevoked) { _ = try await self.port.open(self.selection("a.pdf", f)) }
        // Explicit reselection of the known moved fixture, never a directory scan.
        let reselected = try await port.open(selection("moved.pdf", f))
        XCTAssertEqual(reselected.pageIDs.count, 3)
    }

    func testStaleAndCancelledQueriesDoNotCommit() async throws {
        let f = try await fixture(), store = fixtureStore!
        let a = try await importSelected("a.pdf", f, store)
        unchangedOnTeardown(a, store)
        let stale = OperationRequest(operationID: UUID(), sessionID: a.sessionID,
            expectedRevisionID: RevisionID(rawValue: UUID()), command: .reader(command: .search(phrase: "phrase")),
            idempotencyKey: UUID())
        await error(.revisionConflict) { _ = try await self.port.query(stale) }
        let port = self.port, query = try request(a, .search(phrase: "phrase"))
        let cancelled = Task { () -> OperationErrorCode? in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await port.query(query); return nil }
            catch { return (error as? OperationError)?.code }
        }
        let code = await cancelled.value
        XCTAssertEqual(code, .cancelled)
        let unchanged = try await store.snapshot(sessionID: a.sessionID)
        XCTAssertEqual(unchanged, a)
    }

    /// A deliberately unavailable dependency is not the normal production port.
    /// Keep this diagnostic valid when the normal reader binding becomes available.
    func testExplicitUnavailableReaderDependencyDoesNotCommit() async throws {
        let f = try await fixture(), store = fixtureStore!
        let a = try await importSelected("a.pdf", f, store)
        unchangedOnTeardown(a, store)
        let unavailable: any ReaderContractPort = T024UnavailableReaderPortBinding()
        let query = try request(a, .search(phrase: "phrase"))
        await error(.providerUnavailable) { _ = try await unavailable.query(query) }
        let unchanged = try await store.snapshot(sessionID: a.sessionID)
        XCTAssertEqual(unchanged, a)
    }

    func testClosedReaderWireAdmissionAndMalformedPayloads() throws {
        let anchor = ReaderAnchor(pageID: PageID(rawValue: UUID()), point: PDFPoint(x: 72, y: 700))
        let commands: [ReaderCommand] = [.search(phrase: "ordinary literal phrase"), .jump(anchor: anchor),
            .step(resultSetID: UUID(), fromIndex: 0, delta: 1),
            .view(state: ReaderViewState(display: .continuous, zoom: 1, fit: .page, appearance: .dark)),
            .addBookmark(id: UUID(), title: "Chapter", anchor: anchor), .renameBookmark(id: UUID(), title: "Renamed"),
            .removeBookmark(id: UUID()), .navigateBookmark(id: UUID())]
        for command in commands {
            let request = OperationRequest(operationID: UUID(), sessionID: SessionID(rawValue: UUID()),
                expectedRevisionID: RevisionID(rawValue: UUID()), command: .reader(command: command), idempotencyKey: UUID())
            let bytes = try JSONEncoder().encode(request)
            XCTAssertEqual(try JSONDecoder().decode(OperationRequest.self, from: bytes), request)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let root = ["command", "reader", "command"]
            let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
            let tag = try XCTUnwrap(encoded.keys.first)
            var paths = [root, root + [tag]]
            if case .view = command { paths.append(root + [tag, "state"]) }
            if case .jump = command { paths += [root + [tag, "anchor"], root + [tag, "anchor", "pageID"], root + [tag, "anchor", "point"]] }
            if case .addBookmark = command { paths += [root + [tag, "anchor"], root + [tag, "anchor", "pageID"], root + [tag, "anchor", "point"]] }
            for path in paths {
                let malformed = try Self.inject(object, path)
                XCTAssertThrowsError(try JSONDecoder().decode(OperationRequest.self,
                    from: JSONSerialization.data(withJSONObject: malformed)))
            }
        }
        for command in [ReaderCommand.search(phrase: " "), .view(state: ReaderViewState(display: .singlePage,
            zoom: .infinity, fit: .none, appearance: .light)), .step(resultSetID: UUID(), fromIndex: -1, delta: 1),
            .step(resultSetID: UUID(), fromIndex: 0, delta: 0), .renameBookmark(id: UUID(), title: "")] {
            XCTAssertThrowsError(try command.validate())
        }
        for json in [#"{"futureReader":{}}"#, #"{"search":{"phrase":null}}"#,
                     #"{"search":{}}"#, #"{"search":{"phrase":"x"},"jump":{}}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(ReaderCommand.self, from: Data(json.utf8)))
        }
    }

    func testDeniedPermissionUsesExistingAuthorizerBeforeBookmarkMutation() async throws {
        let f = try await fixture(), store = fixtureStore!
        let a = try await importSelected("a.pdf", f, store)
        let request = try request(a, .addBookmark(id: UUID(), title: "Denied",
            anchor: ReaderAnchor(pageID: a.pageIDs[0], point: PDFPoint(x: 72, y: 700))))
        let snapshot = try await store.openCommittedSnapshot(sessionID: a.sessionID,
            expectedBase: XCTUnwrap(a.currentRevisionID), operationID: request.operationID)
        defer { try? snapshot.handle.close() }
        let denied = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none,
            canCopy: true, canEdit: false, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
        XCTAssertThrowsError(try PermissionAuthorizer.authorize(.edit, request: request, source: snapshot.source,
            inspection: PermissionInspection(source: snapshot.source, permissions: denied, certificateSignatures: .absent))) {
            XCTAssertEqual(($0 as? OperationError)?.code, .permissionDenied)
        }
    }

    private func unchangedOnTeardown(_ session: DocumentSession, _ store: SessionStore) {
        addTeardownBlock {
            let after = try await store.snapshot(sessionID: session.sessionID)
            XCTAssertEqual(after, session, "Read-only query must preserve revision, dirty state and source binding even on error")
        }
    }
    private func fixture() async throws -> ReaderOwnedFixtures {
        let f = try await ReaderOwnedFixtures.make()
        let store = SessionStore(rootURL: f.url("store"))
        let service = try ReaderDocumentService(store: store, workspaceURL: f.url("store"), client: DocumentWorkerClient())
        fixtureStore = store
        self.service = service
        boundPort = T024ReaderPortBinding(service: service)
        // XCTest teardown is LIFO: unchanged-snapshot blocks registered by the
        // test run first, then finish actual owned jobs, then remove the root.
        addTeardownBlock {
            try await service.finish()
            try await f.finish()
        }
        return f
    }
    private func selection(_ name: String, _ f: ReaderOwnedFixtures) -> FileAccessSelection {
        FileAccessSelection(id: UUID(), selectedURL: f.url(name), role: .sourceRead)
    }
    private func request(_ session: DocumentSession, _ command: ReaderCommand) throws -> OperationRequest {
        OperationRequest(operationID: UUID(), sessionID: session.sessionID,
            expectedRevisionID: try XCTUnwrap(session.currentRevisionID), command: .reader(command: command), idempotencyKey: UUID())
    }
    private func error(_ expected: OperationErrorCode, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("Expected refusal: \(expected.rawValue)") }
        catch { XCTAssertEqual((error as? OperationError)?.code, expected) }
    }
    private static func inject(_ object: [String: Any], _ path: [String]) throws -> [String: Any] {
        var result = object
        if let key = path.first { result[key] = try inject(XCTUnwrap(object[key] as? [String: Any]), Array(path.dropFirst())) }
        else { result["unknownExecutionPolicy"] = true }
        return result
    }
    private func importSelected(_ name: String, _ f: ReaderOwnedFixtures, _ store: SessionStore) async throws -> DocumentSession {
        guard store === fixtureStore else { throw OperationError(code: .revisionConflict) }
        return try await service.open(selection(name, f))
    }
}

/// Adapter changes only arity/labels; no fixture-created session metadata.
private nonisolated struct T024ReaderPortBinding: ReaderContractPort {
    let service: ReaderDocumentService
    func open(_ selection: FileAccessSelection) async throws -> DocumentSession { try await service.open(selection) }
    func query(_ request: OperationRequest) async throws -> ReaderQueryResult { try await service.query(request) }
    func bookmark(_ request: OperationRequest) async throws -> DocumentSession { try await service.bookmark(request) }
    func bookmarks(session: SessionID, revision: RevisionID) async throws -> [ReaderBookmark] {
        try await service.bookmarks(session: session, revision: revision)
    }
    func saveCopy(session: SessionID, revision: RevisionID, destination: URL) async throws -> DocumentSession {
        try await service.saveCopy(session: session, revision: revision,
            selection: FileAccessSelection(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
    }
    func close(session: SessionID) async throws { try await service.close(session: session, operationID: UUID()) }
}

// Explicit unavailable dependency remains private to its diagnostic test.
private nonisolated struct T024UnavailableReaderPortBinding: ReaderContractPort {
    func open(_ selection: FileAccessSelection) async throws -> DocumentSession { throw OperationError(code: .providerUnavailable) }
    func query(_ request: OperationRequest) async throws -> ReaderQueryResult {
        try request.validate()
        throw OperationError(code: .providerUnavailable)
    }
    func bookmark(_ request: OperationRequest) async throws -> DocumentSession {
        try request.validate()
        throw OperationError(code: .providerUnavailable)
    }
    func bookmarks(session: SessionID, revision: RevisionID) async throws -> [ReaderBookmark] { throw OperationError(code: .providerUnavailable) }
    func saveCopy(session: SessionID, revision: RevisionID, destination: URL) async throws -> DocumentSession { throw OperationError(code: .providerUnavailable) }
    func close(session: SessionID) async throws { throw OperationError(code: .providerUnavailable) }
}

/// Future service ports, not XPC selectors. File selections/URLs stay host-local.
/// Query returns immutable state; bookmark mutations return committed session values.
nonisolated protocol ReaderContractPort: Sendable {
    func open(_ selection: FileAccessSelection) async throws -> DocumentSession
    func query(_ request: OperationRequest) async throws -> ReaderQueryResult
    func bookmark(_ request: OperationRequest) async throws -> DocumentSession
    func bookmarks(session: SessionID, revision: RevisionID) async throws -> [ReaderBookmark]
    func saveCopy(session: SessionID, revision: RevisionID, destination: URL) async throws -> DocumentSession
    func close(session: SessionID) async throws
}

// Identical fixture body compiled in each owning test module; never app/worker.
// Kept here to avoid project/target-membership changes for a test-only task.
// Only synthetic generation and independent readback use native PDF frameworks.
nonisolated struct ReaderOwnedFixtures: Sendable {
    let root: URL
    let originals: [String: Data]
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }
    enum Failure: Error { case fixture, changedOriginal, notDenied, invalidOutput }

    @concurrent static func make() async throws -> Self {
        guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw Failure.fixture }
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("T024-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        do {
            let a = try pdf(["ordinary literal phrase", "middle page", "ordinary literal phrase"])
            let b = try pdf(["second document", "second final page"])
            let aURL = root.appendingPathComponent("a.pdf")
            try a.write(to: aURL, options: .withoutOverwriting)
            try b.write(to: root.appendingPathComponent("b.pdf"), options: .withoutOverwriting)
            try a.write(to: root.appendingPathComponent("denied.pdf"), options: .withoutOverwriting)
            try Data().write(to: root.appendingPathComponent("empty.pdf"), options: .withoutOverwriting)
            try Data("not a PDF".utf8).write(to: root.appendingPathComponent("invalid.pdf"), options: .withoutOverwriting)
            try b.write(to: root.appendingPathComponent("collision.pdf"), options: .withoutOverwriting)
            guard let doc = PDFDocument(data: a) else { throw Failure.fixture }
            // Credentials exist only in this scope; no literal, log or launch argument.
            let user = UUID().uuidString, owner = UUID().uuidString
            guard doc.write(to: root.appendingPathComponent("locked.pdf"), withOptions: [
                .userPasswordOption: user, .ownerPasswordOption: owner]),
                let locked = PDFDocument(url: root.appendingPathComponent("locked.pdf")), locked.isLocked,
                !locked.unlock(withPassword: UUID().uuidString) else { throw Failure.fixture }
            try check(a, expected: ["ordinary literal phrase", "middle page", "ordinary literal phrase"])
            try check(b, expected: ["second document", "second final page"])
            guard try Data(contentsOf: root.appendingPathComponent("empty.pdf")).isEmpty,
                  PDFDocument(url: root.appendingPathComponent("invalid.pdf")) == nil else { throw Failure.fixture }
            guard chmod(root.appendingPathComponent("denied.pdf").path, 0) == 0 else { throw Failure.fixture }
            try requireDenied(root.appendingPathComponent("denied.pdf"))
            return Self(root: root, originals: ["a.pdf": a, "b.pdf": b, "collision.pdf": b,
                "denied.pdf": a, "empty.pdf": Data(), "invalid.pdf": Data("not a PDF".utf8),
                "locked.pdf": try Data(contentsOf: root.appendingPathComponent("locked.pdf"))])
        } catch {
            _ = chmod(root.appendingPathComponent("denied.pdf").path, 0o600)
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    @concurrent func read(_ name: String) async throws -> Data { try Data(contentsOf: url(name)) }
    @concurrent func moveSource() async throws {
        try FileManager.default.moveItem(at: url("a.pdf"), to: url("moved.pdf"))
    }
    @concurrent func checkCopy(_ name: String, bookmarkTitle: String?) async throws {
        let bytes = try Data(contentsOf: url(name))
        try Self.check(bytes, expected: ["ordinary literal phrase", "middle page", "ordinary literal phrase"])
        guard let doc = PDFDocument(data: bytes) else { throw Failure.invalidOutput }
        if let bookmarkTitle {
            guard let root = doc.outlineRoot, root.numberOfChildren == 1,
                  let child = root.child(at: 0), child.label == bookmarkTitle,
                  let page = child.destination?.page, doc.index(for: page) == 2 else { throw Failure.invalidOutput }
        }
    }
    /// Runs even when the service/UI assertion throws. Readback precedes owned cleanup.
    @concurrent func finish() async throws {
        var failure: (any Error)?
        if chmod(url("denied.pdf").path, 0o600) != 0 { failure = Failure.fixture }
        for (name, bytes) in originals {
            let location = name == "a.pdf" && FileManager.default.fileExists(atPath: url("moved.pdf").path)
                ? url("moved.pdf") : url(name)
            do {
                guard try Data(contentsOf: location) == bytes else { throw Failure.changedOriginal }
            } catch { failure = error }
        }
        if FileManager.default.fileExists(atPath: url("copy.pdf").path) {
            do {
                let bytes = try Data(contentsOf: url("copy.pdf"))
                try Self.check(bytes, expected: ["ordinary literal phrase", "middle page", "ordinary literal phrase"])
                guard let doc = PDFDocument(data: bytes), let outline = doc.outlineRoot,
                      outline.numberOfChildren == 1, let child = outline.child(at: 0), child.label == "Return here",
                      let page = child.destination?.page, doc.index(for: page) == 2 else { throw Failure.invalidOutput }
            } catch { failure = error }
        }
        do { try FileManager.default.removeItem(at: root) }
        catch { failure = error }
        if let failure { throw failure }
    }
    private static func requireDenied(_ url: URL) throws {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd >= 0 { _ = Darwin.close(fd); throw Failure.notDenied }
        guard errno == EACCES || errno == EPERM else { throw Failure.notDenied }
    }
    private static func check(_ data: Data, expected: [String]) throws {
        guard let doc = PDFDocument(data: data), !doc.isLocked, doc.pageCount == expected.count else {
            throw Failure.fixture
        }
        for (index, text) in expected.enumerated() {
            guard let page = doc.page(at: index), page.string?.contains(text) == true,
                  page.bounds(for: .mediaBox).width == 612, page.bounds(for: .mediaBox).height == 792 else {
                throw Failure.fixture
            }
        }
    }
    private static func pdf(_ pages: [String]) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data) else { throw Failure.fixture }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw Failure.fixture }
        for text in pages {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 72, y: 700)
            let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,
                attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]) as CFAttributedString)
            CTLineDraw(line, context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
