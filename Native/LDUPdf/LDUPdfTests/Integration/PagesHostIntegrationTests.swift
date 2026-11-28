import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Real shared service/store/signed-worker paths. No injected success, metadata,
/// stage or UI execution seam. Test-target source; native execution is parent-owned.
@MainActor final class PagesHostIntegrationTests: XCTestCase {
    func testReorderDuplicateCopiesHistoryAndOrdinaryNewCopy() async throws {
        let f = try await fixture()
        let first = try await f.reader.pages(f.request(f.a, .reorder(selection: f.selection(f.a, [2, 0, 3, 1]))))
        let reordered = try XCTUnwrap(first.session)
        XCTAssertNil(first.failure); XCTAssertNil(first.publication)
        XCTAssertEqual(reordered.pageIDs, [f.a.pageIDs[2], f.a.pageIDs[0], f.a.pageIDs[3], f.a.pageIDs[1]])
        let copies = try await f.reader.pages(f.request(reordered,
            .insert(sources: [f.selection(reordered, [2, 3, 2])], at: 1)))
        let inserted = try XCTUnwrap(copies.session)
        XCTAssertNil(copies.failure)
        XCTAssertEqual(inserted.pageIDs.count, 7)
        let fresh = copies.mapping.rows.filter { $0.kind == .inserted }.map(\.destinationPageID)
        XCTAssertEqual(fresh.count, 3); XCTAssertEqual(Set(fresh).count, 3)
        XCTAssertTrue(Set(fresh).isDisjoint(with: f.a.pageIDs))
        let undone = try await f.reader.undo(session: inserted.sessionID,
            revision: XCTUnwrap(inserted.currentRevisionID), redo: false, operationID: UUID())
        XCTAssertEqual(undone.pageIDs, reordered.pageIDs)
        let redone = try await f.reader.undo(session: undone.sessionID,
            revision: XCTUnwrap(undone.currentRevisionID), redo: true, operationID: UUID())
        XCTAssertEqual(redone.pageIDs, inserted.pageIDs)
        let saved = try await f.reader.saveCopy(session: redone.sessionID, revision: XCTUnwrap(redone.currentRevisionID),
            selection: f.output("inserted.pdf"), operationID: UUID())
        XCTAssertFalse(saved.dirty)
        try await f.checkPDF("inserted.pdf", expected: [T048SyntheticPDF.a3, T048SyntheticPDF.a4, T048SyntheticPDF.a2,
            T048SyntheticPDF.a4, T048SyntheticPDF.a1, T048SyntheticPDF.a4, T048SyntheticPDF.a2])
        try f.originalsUnchanged()
    }

    func testExplicitMergeOrderAndSupportedReplacementUseActualAdditionalInput() async throws {
        let f = try await fixture()
        let merged = try await f.reader.pages(f.request(f.a,
            .merge(sources: [f.selection(f.b, [1, 0]), f.selection(f.a, [3, 1, 3])]), additional: [f.b]))
        let combined = try XCTUnwrap(merged.session)
        XCTAssertNil(merged.failure)
        _ = try await f.reader.saveCopy(session: combined.sessionID, revision: XCTUnwrap(combined.currentRevisionID),
            selection: f.output("merged.pdf"), operationID: UUID())
        try await f.checkPDF("merged.pdf", expected: [T048SyntheticPDF.b2, T048SyntheticPDF.b1,
            T048SyntheticPDF.a4, T048SyntheticPDF.a2, T048SyntheticPDF.a4])
        // A separate unchanged input exercises replacement independently of merge.
        let replacement = try await f.reader.pages(f.request(f.identical,
            .replace(selection: f.selection(f.identical, [1, 2]), sources: [f.selection(f.b, [1, 1])]), additional: [f.b]))
        let replaced = try XCTUnwrap(replacement.session)
        XCTAssertNil(replacement.failure)
        _ = try await f.reader.saveCopy(session: replaced.sessionID, revision: XCTUnwrap(replaced.currentRevisionID),
            selection: f.output("replaced.pdf"), operationID: UUID())
        try await f.checkPDF("replaced.pdf", expected: [T048SyntheticPDF.a1, T048SyntheticPDF.b2,
            T048SyntheticPDF.b2, T048SyntheticPDF.a4])
        // Descending targets remain outside the ordered replacement contract.
        let before = try await f.reader.snapshot(session: f.b.sessionID)
        do {
            _ = try await f.reader.pages(f.request(before,
                .replace(selection: f.selection(before, [1, 0]), sources: [f.selection(combined, [0, 1])]), additional: [combined]))
            XCTFail("Descending targets must be refused")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .unsupportedContent) }
        let after = try await f.reader.snapshot(session: f.b.sessionID)
        XCTAssertEqual(after, before)
        try f.originalsUnchanged()
    }

    func testNoncontiguousReplacementCommitsOnceAndPreservesUnselectedPages() async throws {
        let f = try await fixture()
        let result = try await f.reader.pages(f.request(f.a,
            .replace(selection: f.selection(f.a, [1, 3]), sources: [f.selection(f.b, [1, 1])]), additional: [f.b]))
        let replaced = try XCTUnwrap(result.session)
        XCTAssertEqual(replaced.revisions.count, f.a.revisions.count + 1)
        XCTAssertEqual(replaced.pageIDs[0], f.a.pageIDs[0])
        XCTAssertEqual(replaced.pageIDs[2], f.a.pageIDs[2])
        XCTAssertNotEqual(replaced.pageIDs[1], replaced.pageIDs[3])
        _ = try await f.reader.saveCopy(session: replaced.sessionID, revision: XCTUnwrap(replaced.currentRevisionID),
            selection: f.output("noncontiguous.pdf"), operationID: UUID())
        try await f.checkPDF("noncontiguous.pdf", expected: [T048SyntheticPDF.a1, T048SyntheticPDF.b2,
            T048SyntheticPDF.a3, T048SyntheticPDF.b2])
        try f.originalsUnchanged()
    }

    func testExtractAndSeparateSplitCopiesLeaveCanonicalRevisionUnchangedAndRefuseCollision() async throws {
        let f = try await fixture()
        let pick = try f.selection(f.a, [3, 1, 3])
        let extract = try f.request(f.a, .extract(selection: pick))
        let exported = try await f.reader.pages(extract, output: f.output("extract.pdf"))
        XCTAssertNotNil(exported.publication); XCTAssertNil(exported.session); XCTAssertNil(exported.failure)
        let stillOriginal = try await f.reader.snapshot(session: f.a.sessionID)
        XCTAssertEqual(stillOriginal, f.a)
        try await f.checkPDF("extract.pdf", expected: [T048SyntheticPDF.a4, T048SyntheticPDF.a2, T048SyntheticPDF.a4])
        let existing = try Data(contentsOf: f.root.appendingPathComponent("extract.pdf"))
        do {
            _ = try await f.reader.pages(f.request(f.a, .extract(selection: pick)), output: f.output("extract.pdf"))
            XCTFail("Existing copy must not be replaced")
        } catch { XCTAssertEqual((error as? OperationError)?.code, .nameCollision) }
        XCTAssertEqual(try Data(contentsOf: f.root.appendingPathComponent("extract.pdf")), existing)
        for (index, ordinals) in [[2, 0], [3, 1]].enumerated() {
            let group = try f.selection(f.a, ordinals)
            let result = try await f.reader.pages(f.request(f.a, .split(groups: [group])), output: f.output("part-\(index + 1).pdf"))
            XCTAssertNotNil(result.publication); XCTAssertNil(result.failure)
        }
        try await f.checkPDF("part-1.pdf", expected: [T048SyntheticPDF.a3, T048SyntheticPDF.a1])
        try await f.checkPDF("part-2.pdf", expected: [T048SyntheticPDF.a4, T048SyntheticPDF.a2])
        let after = try await f.reader.snapshot(session: f.a.sessionID)
        XCTAssertEqual(after, f.a)
        try f.originalsUnchanged()
    }

    func testActualT049SelfAndTwoSourceComparisonLeaveEveryPrivateFileAndRevisionUnchanged() async throws {
        let f = try await fixture()
        let before = try f.privateFiles()
        for right in [f.a, f.identical] {
            let l = try f.binding(f.a), r = try f.binding(right), id = UUID()
            let result = try await f.reader.compare(.init(operationID: id, sessionID: l.sessionID, expectedRevisionID: l.revisionID,
                command: .compare(left: l, right: r, alignment: .pageTextRenderHeuristic), idempotencyKey: id,
                additionalSources: l == r ? [] : [r]))
            XCTAssertEqual(result.left.binding, l); XCTAssertEqual(result.right.binding, r)
            XCTAssertEqual(result.pages.map(\.kind), [.unchanged, .unchanged, .unchanged, .unchanged])
            XCTAssertEqual(result.pages.map(\.leftPageID), f.a.pageIDs.map(Optional.some))
            XCTAssertEqual(result.pages.map(\.rightPageID), right.pageIDs.map(Optional.some))
            XCTAssertEqual(Set(result.limitations), Set(CompareLimitation.allCases))
            let a = try await f.reader.snapshot(session: f.a.sessionID)
            let b = try await f.reader.snapshot(session: right.sessionID)
            XCTAssertEqual(a, f.a); XCTAssertEqual(b, right)
            XCTAssertEqual(try f.privateFiles(), before, "No comparison stage, journal, revision or source change")
        }
        try f.originalsUnchanged()
    }

    func testStalePreviewAndAlreadyCancelledPageCallCannotCommit() async throws {
        let f = try await fixture()
        let stale = try f.request(f.a, .delete(selection: f.selection(f.a, [1])))
        let actual = try await f.reader.pages(f.request(f.a, .reorder(selection: f.selection(f.a, [3, 2, 1, 0]))))
        let current = try XCTUnwrap(actual.session)
        do { _ = try await f.reader.pages(stale); XCTFail("Stale preview must refuse") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .revisionConflict) }
        let next = try f.request(current, .delete(selection: f.selection(current, [1])))
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await f.reader.pages(next); return false }
            catch { return (error as? OperationError)?.code == .cancelled || error is CancellationError }
        }
        let refused = await cancelled.value
        XCTAssertTrue(refused)
        let after = try await f.reader.snapshot(session: f.a.sessionID)
        XCTAssertEqual(after, current)
        try f.originalsUnchanged()
    }

    private func fixture() async throws -> PagesHostFixture {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T051-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let a = T048SyntheticPDF.pdf(T048SyntheticPDF.a), b = T048SyntheticPDF.pdf(T048SyntheticPDF.b)
        let originals = ["a.pdf": a, "b.pdf": b, "identical.pdf": a]
        for (name, bytes) in originals { try bytes.write(to: root.appendingPathComponent(name), options: .withoutOverwriting) }
        let workspace = root.appendingPathComponent("private")
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace), workspaceURL: workspace, client: DocumentWorkerClient())
        addTeardownBlock {
            defer { try? FileManager.default.removeItem(at: root) }
            try await reader.finish()
            for (name, bytes) in originals { XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(name)), bytes) }
        }
        func open(_ name: String) async throws -> DocumentSession {
            try await reader.open(.init(id: UUID(), selectedURL: root.appendingPathComponent(name), role: .sourceRead))
        }
        let openedA = try await open("a.pdf")
        let openedB = try await open("b.pdf")
        let identical = try await open("identical.pdf")
        return PagesHostFixture(root: root, workspace: workspace, reader: reader,
            a: openedA, b: openedB, identical: identical, originals: originals)
    }
}

@MainActor private struct PagesHostFixture {
    let root: URL, workspace: URL
    let reader: ReaderDocumentService
    let a: DocumentSession, b: DocumentSession, identical: DocumentSession
    let originals: [String: Data]
    func output(_ name: String) -> FileAccessSelection { .init(id: UUID(), selectedURL: root.appendingPathComponent(name), role: .outputWrite) }
    func binding(_ source: DocumentSession) throws -> OperationSourceBinding {
        .init(sessionID: source.sessionID, revisionID: try XCTUnwrap(source.currentRevisionID))
    }
    func selection(_ source: DocumentSession, _ ordinals: [Int]) throws -> PageSelection {
        .init(source: try binding(source), range: .init(pageIDs: ordinals.map { source.pageIDs[$0] }))
    }
    func request(_ source: DocumentSession, _ command: PageCommand, additional: [DocumentSession] = []) throws -> OperationRequest {
        let id = UUID(), bound = try binding(source)
        return .init(operationID: id, sessionID: bound.sessionID, expectedRevisionID: bound.revisionID,
            command: .pages(command: command), idempotencyKey: id, additionalSources: try additional.map(binding))
    }
    func originalsUnchanged() throws {
        for (name, expected) in originals { XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(name)), expected) }
    }
    func privateFiles() throws -> [String: Data] {
        let entries = try XCTUnwrap(FileManager.default.enumerator(at: workspace, includingPropertiesForKeys: [.isRegularFileKey]))
        var result: [String: Data] = [:]
        for case let url as URL in entries where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            result[String(url.path.dropFirst(workspace.path.count))] = try Data(contentsOf: url)
        }
        return result
    }
    func checkPDF(_ name: String, expected: [T048SyntheticPDF.Page]) async throws {
        let bytes = try Data(contentsOf: root.appendingPathComponent(name))
        try await Task.detached {
            let actual = try XCTUnwrap(PDFDocument(data: bytes))
            let reference = try XCTUnwrap(PDFDocument(data: T048SyntheticPDF.pdf(expected)))
            XCTAssertEqual(actual.pageCount, expected.count)
            for index in expected.indices {
                let page = try XCTUnwrap(actual.page(at: index)), original = try XCTUnwrap(reference.page(at: index))
                XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines), expected[index].label)
                XCTAssertEqual(page.rotation, original.rotation)
                XCTAssertEqual(page.bounds(for: .cropBox), original.bounds(for: .cropBox))
                XCTAssertEqual(page.bounds(for: .mediaBox), original.bounds(for: .mediaBox))
            }
        }.value
    }
}
