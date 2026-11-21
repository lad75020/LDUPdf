import Foundation
import CryptoKit
import PDFKit
import XCTest
@testable import LDUPdf

/// Ordinary app scheduler -> signed worker -> store -> existing new-copy
/// publisher. Source only; the parent owns execution and captured results.
@MainActor final class ReviewWorkerRoundTripTests: XCTestCase {
    func testActualBootstrapFinishesBeforeAnyReviewDispatch() async throws {
        let (_,service,session,_)=try await host()
        XCTAssertNotNil(session.currentRevisionID)
        XCTAssertEqual(service.reviewBoundaryForQualification,.bootstrapPassed)
        add(boundary(service))
    }
    func testActualReviewStageCommitHistorySaveCopyAndReopen() async throws {
        let (root, service, original, bytes) = try await host()
        defer {add(boundary(service))}
        let base = try XCTUnwrap(original.currentRevisionID), id = UUID(), page = original.pageIDs[1]
        let command = ReviewCommand.addInk(pageID: page, annotationID: id,
            strokes: [[.init(x: 40, y: 100), .init(x: 140, y: 140)]], width: 2,
            color: .init(red: 1, green: 0, blue: 0, alpha: 1), author: "T041 fixture")
        let result = try await service.review(session: original.sessionID, revision: base, command: command, operationID: UUID())
        let revision = try XCTUnwrap(result.session.currentRevisionID)
        XCTAssertNotEqual(revision, base); XCTAssertEqual(result.delta.affectedPageIDs, [page])
        XCTAssertEqual(result.delta.baseRevisionID, base); XCTAssertEqual(result.delta.newRevisionID, revision)
        XCTAssertEqual(result.annotationID, id)
        let view = try await service.presentationSnapshot(session: original.sessionID, revision: revision)
        add(pdf(view.readOnlyData, "T041-ordinary-committed"))
        try T035Conservation.verify(source: bytes, candidate: view.readOnlyData, pageIndex: 1, annotationIndex: 4, operation: .add)
        let undone = try await service.undo(session: original.sessionID, revision: revision, redo: false, operationID: UUID())
        XCTAssertEqual(undone.currentRevisionID, base)
        let redone = try await service.undo(session: original.sessionID, revision: base, redo: true, operationID: UUID())
        XCTAssertEqual(redone.currentRevisionID, revision)
        let destination = root.appendingPathComponent("review-new-copy.pdf")
        let saved = try await service.saveCopy(session: original.sessionID, revision: revision,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        XCTAssertFalse(saved.dirty)
        let actual = try Data(contentsOf: destination); add(pdf(actual, "T041-ordinary-saved-copy"))
        XCTAssertEqual(actual, view.readOnlyData)
        let reopened = try XCTUnwrap(PDFDocument(data: actual)), last = try XCTUnwrap(reopened.page(at: 1)?.annotations.last)
        XCTAssertEqual(last.value(forAnnotationKey: .name) as? String, id.uuidString)
        XCTAssertEqual(last.type, "Ink"); XCTAssertTrue(last.hasAppearanceStream)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("original.pdf")), bytes)
        var collision: OperationErrorCode?
        do {
            _ = try await service.saveCopy(session: original.sessionID, revision: revision,
                selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        } catch { collision = (error as? OperationError)?.code }
        XCTAssertEqual(collision,.nameCollision)
        XCTAssertEqual(try Data(contentsOf: destination), actual)
    }
    func testStaleCancelledAndChangedSelectedSourceNeverCommit() async throws {
        let (root, service, original, bytes) = try await host()
        defer {add(boundary(service))}
        let base = try XCTUnwrap(original.currentRevisionID)
        let command = ReviewCommand.addComment(pageID: original.pageIDs[1], annotationID: UUID(), subtype: .note,
            bounds: .init(x: 160, y: 240, width: 20, height: 20), contents: "T041 fixture", author: "Reviewer", calloutPoints: nil)
        var failure: OperationErrorCode?
        do { _ = try await service.review(session: original.sessionID, revision: .init(rawValue: UUID()), command: command, operationID: UUID()) }
        catch { failure = (error as? OperationError)?.code }
        XCTAssertEqual(failure,.revisionConflict); failure = nil
        let cancelled = UUID(); await service.cancel(cancelled)
        do { _ = try await service.review(session: original.sessionID, revision: base, command: command, operationID: cancelled) }
        catch { failure = (error as? OperationError)?.code }
        XCTAssertEqual(failure,.cancelled); failure = nil
        let source = root.appendingPathComponent("original.pdf")
        var changed = bytes; changed.append(10); try changed.write(to: source)
        defer { try? bytes.write(to: source) }
        do { _ = try await service.review(session: original.sessionID, revision: base, command: command, operationID: UUID()) }
        catch { failure = (error as? OperationError)?.code }
        XCTAssertEqual(failure,.sourceChanged)
        let after = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(after.currentRevisionID, base); XCTAssertFalse(after.dirty); XCTAssertEqual(after.revisions.count, 1)
    }
    func testActualReviewInkEraseCommitsRetainedStrokeThenRemovalThroughSameWorker() async throws {
        let (root,service,original,source)=try await host(),page=original.pageIDs[1],id=UUID()
        defer {add(boundary(service))}
        let added=try await service.review(session:original.sessionID,revision:XCTUnwrap(original.currentRevisionID),
            command:.addInk(pageID:page,annotationID:id,strokes:[ [.init(x:40,y:100),.init(x:160,y:100)], [.init(x:40,y:140),.init(x:160,y:140)] ],
                width:2,color:.init(red:1,green:0,blue:0,alpha:1),author:"Eraser fixture"),operationID:UUID())
        let prior=try await service.presentationSnapshot(session:original.sessionID,revision:XCTUnwrap(added.session.currentRevisionID))
        let path=[PDFPoint(x:100,y:90),.init(x:100,y:110)]
        let partial=try await service.review(session:original.sessionID,revision:XCTUnwrap(added.session.currentRevisionID),
            command:.eraseInk(pageID:page,annotationIDs:[id],path:path,radius:1),operationID:UUID())
        let snapshot=try await service.presentationSnapshot(session:original.sessionID,revision:XCTUnwrap(partial.session.currentRevisionID))
        add(pdf(snapshot.readOnlyData,"T041-ordinary-erase-retained-stroke"))
        try await Task.detached {try NativeExecutionLane.queue.sync {
            try ReviewConservation.verifyInkErase(source:prior.readOnlyData,candidate:snapshot.readOnlyData,pageIndex:1,annotationIndices:[4],path:path,radius:1)
        }}.value
        XCTAssertEqual(partial.delta.affectedPageIDs,[page]);XCTAssertNotEqual(partial.session.currentRevisionID,added.session.currentRevisionID)
        let remaining=try XCTUnwrap(PDFDocument(data:snapshot.readOnlyData)),annotation=try XCTUnwrap(remaining.page(at:1)?.annotations.last)
        XCTAssertEqual(annotation.paths?.count,1)
        let removed=try await service.review(session:original.sessionID,revision:XCTUnwrap(partial.session.currentRevisionID),
            command:.eraseInk(pageID:page,annotationIDs:[id],path:[.init(x:100,y:130),.init(x:100,y:150)],radius:1),operationID:UUID())
        let final=try await service.presentationSnapshot(session:original.sessionID,revision:XCTUnwrap(removed.session.currentRevisionID))
        let document=try XCTUnwrap(PDFDocument(data:final.readOnlyData));XCTAssertEqual(document.page(at:1)?.annotations.count,4)
        let destination=root.appendingPathComponent("erased-new-copy.pdf")
        _ = try await service.saveCopy(session:original.sessionID,revision:XCTUnwrap(removed.session.currentRevisionID),
            selection:.init(id:UUID(),selectedURL:destination,role:.outputWrite),operationID:UUID())
        XCTAssertEqual(try Data(contentsOf:destination),final.readOnlyData)
        XCTAssertEqual(try Data(contentsOf:root.appendingPathComponent("original.pdf")),source)
    }
    private func host() async throws -> (URL, ReaderDocumentService, DocumentSession, Data) {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T041-owned-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let bytes = T039ReviewFixture.pdf(), source = root.appendingPathComponent("original.pdf")
        try bytes.write(to: source, options: .withoutOverwriting); add(pdf(bytes, "T041-ordinary-source"))
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let store = root.appendingPathComponent("store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: store), workspaceURL: store, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let session:DocumentSession
        do {
            session = try await service.open(.init(id: UUID(), selectedURL: source, role: .sourceRead))
        } catch {
            let receipt=XCTAttachment(string:"T041-bootstrap/"+service.reviewBoundaryForQualification.rawValue)
            receipt.name="T041-bootstrap-boundary-failed";receipt.lifetime = .keepAlways;add(receipt)
            throw error
        }
        let receipt=XCTAttachment(string:"T041-bootstrap/"+service.reviewBoundaryForQualification.rawValue)
        receipt.name="T041-bootstrap-boundary-passed";receipt.lifetime = .keepAlways;add(receipt)
        return (root,service,session,bytes)
    }
    private func pdf(_ bytes: Data, _ name: String) -> XCTAttachment {
        let hash = SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined()
        let a = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf"); a.name = name + "-sha256-" + hash; a.lifetime = .keepAlways; return a
    }
    private func boundary(_ service:ReaderDocumentService)->XCTAttachment {
        let receipt=XCTAttachment(string:"T041-boundary/"+service.reviewBoundaryForQualification.rawValue)
        receipt.name="T041-review-last-boundary";receipt.lifetime = .keepAlways;return receipt
    }
}
