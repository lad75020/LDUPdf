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
    private func host(fixture: Data? = nil) async throws -> (URL, ReaderDocumentService, DocumentSession, Data) {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T041-owned-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let bytes = fixture ?? T039ReviewFixture.pdf(), source = root.appendingPathComponent("original.pdf")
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

// BEGIN T041/T042 normal-worker service matrix (SOURCE ONLY / UNRUN)
// Preserve the complete original class above. These tests use its real host().
import AppKit
import CoreGraphics
import ImageIO

@MainActor extension ReviewWorkerRoundTripTests {
    func testActualServiceMeasurementLengthInches72() async throws {
        try await qualificationMeasurement(.length, unit: .inches, scale: 72,
            points: [.init(x: 40, y: 80), .init(x: 184, y: 80)], value: 2,
            unitLabel: "in", label: "2 in (72 pt/in)", bounds: CGRect(x: 36, y: 76, width: 152, height: 28))
    }
    func testActualServiceMeasurementAreaInches72() async throws {
        try await qualificationMeasurement(.area, unit: .inches, scale: 72,
            points: Self.qualificationPolygon, value: 2, unitLabel: "in²", label: "2 in² (72 pt/in)",
            bounds: CGRect(x: 36, y: 76, width: 152, height: 100))
    }
    func testActualServiceMeasurementPerimeterInches72() async throws {
        try await qualificationMeasurement(.perimeter, unit: .inches, scale: 72,
            points: Self.qualificationPolygon, value: 6, unitLabel: "in", label: "6 in (72 pt/in)",
            bounds: CGRect(x: 36, y: 76, width: 152, height: 100))
    }
    func testActualServiceMeasurementNondefaultCentimeters36() async throws {
        // Explicit engineering calibration, not the physical pt/cm conversion:
        // 144 PDF points / 36 points per calibrated centimeter = exactly 4 cm.
        try await qualificationMeasurement(.length, unit: .centimeters, scale: 36,
            points: [.init(x: 40, y: 80), .init(x: 184, y: 80)], value: 4,
            unitLabel: "cm", label: "4 cm (36 pt/cm)", bounds: CGRect(x: 36, y: 76, width: 152, height: 28))
    }
    func testActualServiceBundledSmileSticker() async throws {
        try await qualificationAsset(id: "review.sticker.smile", kind: .sticker, file: "sticker-smile",
            hash: "c7a2c052f383509ac9ec9da7f34cccc4c1d35040799426588c54a0d83cd9628f", size: 620)
    }
    func testActualServiceBundledCheckStamp() async throws {
        // The installed manifest spells this kind "stamp", not "sticker".
        try await qualificationAsset(id: "review.stamp.check", kind: .stamp, file: "stamp-check",
            hash: "e3cc2f7251c41ff1f4b2e07a3ccd074d21288160fbd9893f0f0e4fc62d2c63c5", size: 525)
    }
    func testActualServiceMissingAssetIDRefusesThenValidBundleCommand() async throws {
        try await qualificationAssetRefusal(id: "review.sticker.missing", kind: .sticker)
    }
    func testActualServiceWrongAssetKindIDRefusesThenValidBundleCommand() async throws {
        // Syntactically valid stamp ID; deliberately absent from the manifest.
        try await qualificationAssetRefusal(id: "review.stamp.smile", kind: .stamp)
    }
    func testActualServiceTypedAdaHelvetica66() async throws {
        try await qualificationTyped("Ada", extractedUTF16: [65, 100, 97])
    }
    func testActualServiceTypedPinnedDecomposedHelvetica66() async throws {
        try await qualificationTyped("Ada e\u{0301}", extractedUTF16: [65, 100, 97, 32, 233])
    }
    func testActualServiceDrawnOpaqueBlackUnitWidthThreePoints() async throws {
        try await qualificationDrawn(repeatInFreshSession: false)
    }
    func testActualServiceReusableDrawnValueSameBoxFreshSessionAndIdentity() async throws {
        try await qualificationDrawn(repeatInFreshSession: true)
    }
    func testActualServiceSelectedAttachmentPayloadUTF16HistoryAndNewCopy() async throws {
        let (root, service, session, source) = try await host()
        let id = UUID(), operation = UUID(), name = Self.qualificationAttachmentName
        let resource = try await qualificationResource(root, service, session: session, name: name)
        let result = try await qualificationReview(root, service, session, source: source,
            command: .addAttachment(pageID: session.pageIDs[1], annotationID: id,
                bounds: .init(x: 80, y: 120, width: 24, height: 24),
                resourceID: resource.descriptor.resourceID, fileName: name), resources: [resource], operation: operation)
        let output = try await qualificationCommitted(root, service, before: session, source: source,
            result: result, id: id, operation: operation)
        try await Self.qualificationNative {
            try Self.qualificationAttachment(output, id: id, name: name, payload: T035Fixture.payload)
        }
        let base = try XCTUnwrap(session.currentRevisionID), revision = try XCTUnwrap(result.session.currentRevisionID)
        let undone = try await service.undo(session: session.sessionID, revision: revision, redo: false, operationID: UUID())
        XCTAssertEqual(undone.currentRevisionID, base)
        let oldView = try await service.presentationSnapshot(session: session.sessionID, revision: base)
        XCTAssertEqual(oldView.readOnlyData, source)
        let redone = try await service.undo(session: session.sessionID, revision: base, redo: true, operationID: UUID())
        XCTAssertEqual(redone.currentRevisionID, revision)
        let redoView = try await service.presentationSnapshot(session: session.sessionID, revision: revision)
        XCTAssertEqual(redoView.readOnlyData, output)
        try await Self.qualificationNative {
            try Self.qualificationAttachment(redoView.readOnlyData, id: id, name: name, payload: T035Fixture.payload)
        }
        let destination = root.appendingPathComponent("T042-attachment-new-copy.pdf")
        let saved = try await service.saveCopy(session: session.sessionID, revision: revision,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        XCTAssertFalse(saved.dirty)
        let published = try Data(contentsOf: destination)
        add(pdf(published, "T042-attachment-published")); XCTAssertEqual(published, output)
        var collision: OperationErrorCode?
        do {
            _ = try await service.saveCopy(session: session.sessionID, revision: revision,
                selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        } catch { collision = (error as? OperationError)?.code; qualificationError(error, label: "new-copy-collision") }
        XCTAssertEqual(collision, .nameCollision)
        XCTAssertEqual(try Data(contentsOf: destination), output)
        let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
        XCTAssertNotEqual(reopened.sessionID, session.sessionID)
        try await qualificationPrivateBytes(service, session: reopened, expected: published)
        try await Self.qualificationNative {
            try Self.qualificationAttachment(published, id: id, name: name, payload: T035Fixture.payload)
        }
        try qualificationClean(root, service, source: source)
        try await qualificationSubsequent(root, service, session: saved, prior: output, original: source)
    }
    func testActualServiceAttachmentMissingResourceRefusesThenValid() async throws {
        try await qualificationAttachmentRefusal(.missing)
    }
    func testActualServiceAttachmentWrongResourceIDRefusesThenValid() async throws {
        try await qualificationAttachmentRefusal(.wrongID)
    }
    func testActualServiceAttachmentExtraResourceRefusesThenValid() async throws {
        try await qualificationAttachmentRefusal(.extra)
    }
    func testActualServiceAttachmentStaleFilenameRefusesThenValid() async throws {
        try await qualificationAttachmentRefusal(.staleName)
    }
    func testActualServiceAttachmentMalformedFilenameRefusesThenValid() async throws {
        try await qualificationAttachmentRefusal(.malformedName)
    }
    func testActualServiceAttachmentPreAdmissionCancelRefusesThenValid() async throws {
        // Explicitly pre-admission. The separate late-cancel selector below
        // requires an actual successful worker stage before cancelling.
        try await qualificationAttachmentRefusal(.cancelled)
    }
    func testActualServiceAttachmentStaleRevisionRefusesThenValid() async throws {
        try await qualificationAttachmentRefusal(.staleRevision)
    }
    func testActualServiceAttachmentRefusalPreservesExistingPayloadAndFreshResourceBinding() async throws {
        let (root, service, original, source) = try await host()
        let firstResource = try await qualificationResource(root, service, session: original, name: Self.qualificationAttachmentName)
        let firstID = UUID(), firstOp = UUID()
        let first = try await qualificationReview(root, service, original, source: source,
            command: .addAttachment(pageID: original.pageIDs[1], annotationID: firstID,
                bounds: .init(x: 80, y: 120, width: 24, height: 24), resourceID: firstResource.descriptor.resourceID,
                fileName: firstResource.descriptor.fileName), resources: [firstResource], operation: firstOp)
        let prior = try await qualificationCommitted(root, service, before: original, source: source,
            result: first, id: firstID, operation: firstOp)
        // A prior UUID cannot stand in for a newly selected filename/resource.
        try await qualificationRefused(root, service, first.session, original: source, selected: prior,
            selectedURL: root.appendingPathComponent("original.pdf"), expectedSelectedFile: source,
            command: .addAttachment(pageID: original.pageIDs[1], annotationID: UUID(),
                bounds: .init(x: 80, y: 120, width: 24, height: 24), resourceID: firstResource.descriptor.resourceID,
                fileName: "stale-owned.bin"), resources: [firstResource], operation: UUID(), expected: .permissionDenied)
        let fresh = try await qualificationResource(root, service, session: first.session, name: firstResource.descriptor.fileName)
        XCTAssertNotEqual(fresh.descriptor.resourceID, firstResource.descriptor.resourceID)
        let id = UUID(), op = UUID()
        let second = try await qualificationReview(root, service, first.session, source: prior,
            command: .addAttachment(pageID: original.pageIDs[1], annotationID: id,
                bounds: .init(x: 80, y: 120, width: 24, height: 24), resourceID: fresh.descriptor.resourceID,
                fileName: fresh.descriptor.fileName), resources: [fresh], operation: op)
        let output = try await qualificationCommitted(root, service, before: first.session, source: prior,
            result: second, id: id, operation: op, original: source)
        try await Self.qualificationNative {
            try Self.qualificationAttachment(output, id: firstID, name: firstResource.descriptor.fileName,
                payload: firstResource.bytes, index: 4, expectedCount: 6)
            try Self.qualificationAttachment(output, id: id, name: fresh.descriptor.fileName, payload: fresh.bytes, index: 5)
        }
        try qualificationClean(root, service, source: source)
    }
    func testActualServiceMarkupQuadsOnOriginalFourAnnotations() async throws {
        let (root, service, session, source) = try await host()
        let id = UUID(), operation = UUID()
        let quad = PDFQuad(lowerLeft: .init(x: 40, y: 180), lowerRight: .init(x: 140, y: 180),
            upperRight: .init(x: 140, y: 200), upperLeft: .init(x: 40, y: 200))
        let result = try await qualificationReview(root, service, session, source: source,
            command: .addMarkup(pageID: session.pageIDs[1], annotationID: id, subtype: .highlight,
                quads: [quad], color: .init(red: 1, green: 0, blue: 0, alpha: 1), author: "Reviewer"), operation: operation)
        let output = try await qualificationCommitted(root, service, before: session, source: source,
            result: result, id: id, operation: operation)
        try await Self.qualificationNative {
            let a = try Self.qualificationAnnotation(output, id: id, type: "Highlight", bounds: CGRect(x: 40, y: 180, width: 100, height: 20))
            XCTAssertEqual(a.userName, "Reviewer")
            let syntax = try T035PDFSyntax(output), pages = try syntax.pageReferences()
            let raw = try syntax.dictionary(try syntax.annotations(page: pages[1])[4])
            XCTAssertEqual(raw[Data("QuadPoints".utf8)], .array([40, 200, 140, 200, 40, 180, 140, 180].map { .number(String($0)) }))
            _ = try Self.qualificationAppearancePixels(output, id: id)
        }
        try await qualificationSubsequent(root, service, session: result.session, prior: output, original: source)
    }
    func testActualServiceCommentOnOriginalFourAnnotations() async throws {
        let (root, service, session, source) = try await host()
        let id = UUID(), operation = UUID()
        // PDFKit's supported sticky-note icon is 24x24; retain the chosen
        // left/top anchor (40,80) and require exact requested placement.
        let result = try await qualificationReview(root, service, session, source: source,
            command: .addComment(pageID: session.pageIDs[1], annotationID: id, subtype: .note,
                bounds: .init(x: 40, y: 56, width: 24, height: 24), contents: "T041 visible", author: "Reviewer", calloutPoints: nil), operation: operation)
        let output = try await qualificationCommitted(root, service, before: session, source: source,
            result: result, id: id, operation: operation)
        try await Self.qualificationNative {
            let a = try Self.qualificationAnnotation(output, id: id, type: "Text", bounds: CGRect(x: 40, y: 56, width: 24, height: 24))
            XCTAssertEqual(a.contents, "T041 visible"); XCTAssertEqual(a.userName, "Reviewer")
            _ = try Self.qualificationAppearancePixels(output, id: id)
        }
        try await qualificationSubsequent(root, service, session: result.session, prior: output, original: source)
    }
    func testActualServiceRectangleOnOriginalFourAnnotations() async throws {
        try await qualificationShape(.rectangle, type: "Square")
    }
    func testActualServiceEllipseOnOriginalFourAnnotations() async throws {
        try await qualificationShape(.ellipse, type: "Circle")
    }
    func testActualServiceLateCancelAfterRealAttachmentWorkerReplyNeverCommits() async throws {
        try await qualificationLateBoundary(.cancel)
    }
    func testActualServiceSourceChangeAfterRealAttachmentWorkerReplyNeverCommits() async throws {
        try await qualificationLateBoundary(.sourceChange)
    }
    func testActualServiceMismatchedStageIDAfterRealAttachmentWorkerReplyNeverCommits() async throws {
        try await qualificationLateBoundary(.stageID)
    }
    func testActualServiceSignedSourceWithoutConsentNeverCommits() async throws {
        let (root, service, original, originalBytes) = try await host()
        // Independently authored signature-presence fixture, not a claim of a
        // cryptographically valid certificate. Rebuild classic xref before Open.
        let signed = try await Task.detached {
            try NativeExecutionLane.queue.sync {
                try ReviewFixture.mutate(originalBytes) { _, objects, _ in
                    let field = T035PDFReference(object: 16, generation: 0), signature = T035PDFReference(object: 17, generation: 0)
                    let catalogID = T035PDFReference(object: 1, generation: 0)
                    guard case .dictionary(var catalog)? = objects[catalogID] else { throw OperationError(code: .invalidPDF) }
                    catalog[Data("AcroForm".utf8)] = .dictionary([Data("Fields".utf8): .array([.reference(field)])])
                    objects[catalogID] = .dictionary(catalog)
                    objects[field] = .dictionary([Data("FT".utf8): .name(Data("Sig".utf8)), Data("T".utf8): .string(Data("qualification".utf8)), Data("V".utf8): .reference(signature)])
                    objects[signature] = .dictionary([Data("Type".utf8): .name(Data("Sig".utf8)),
                        Data("Filter".utf8): .name(Data("Adobe.PPKLite".utf8)), Data("SubFilter".utf8): .name(Data("adbe.pkcs7.detached".utf8)),
                        Data("ByteRange".utf8): .array([0, 1, 2, 1].map { .number(String($0)) }), Data("Contents".utf8): .string(Data([0x30, 0]))])
                }
            }
        }.value
        try await Self.qualificationNative {
            let facts = try LDUPdfNativeStage.inspect(signed, password: nil)
            XCTAssertEqual((facts["signatureCount"] as? NSNumber)?.intValue, 1)
            guard (facts["signatureCount"] as? NSNumber)?.intValue == 1 else { throw OperationError(code: .verificationFailed) }
        }
        let selected = root.appendingPathComponent("signed-presence.pdf")
        try signed.write(to: selected, options: .withoutOverwriting); add(pdf(signed, "T042-signed-presence-source"))
        let session = try await service.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead))
        let resource = try await qualificationResource(root, service, session: session, name: Self.qualificationAttachmentName), id = UUID(), op = UUID()
        try await qualificationRefused(root, service, session, original: originalBytes, selected: signed, selectedURL: selected,
            command: .addAttachment(pageID: session.pageIDs[1], annotationID: id, bounds: .init(x: 80, y: 120, width: 24, height: 24),
                resourceID: resource.descriptor.resourceID, fileName: resource.descriptor.fileName), resources: [resource],
            operation: op, expected: .fidelityRequiresReview)
        XCTAssertEqual(try Data(contentsOf: selected), signed)
        try await qualificationSubsequent(root, service, session: original, prior: originalBytes, original: originalBytes)
    }
    func testActualServiceDeniedAnnotationPermissionNeverCommits() async throws {
        let (root, service, original, originalBytes) = try await host()
        let protected = try await Task.detached {
            try NativeExecutionLane.queue.sync {
                let document = try XCTUnwrap(PDFDocument(data: originalBytes))
                return try XCTUnwrap(document.dataRepresentation(options: [
                    PDFDocumentWriteOption.ownerPasswordOption.rawValue: "fixture-owner",
                    PDFDocumentWriteOption.userPasswordOption.rawValue: "fixture-user",
                    PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: 16)]))
            }
        }.value
        let selected = root.appendingPathComponent("denied-annotation.pdf")
        try protected.write(to: selected, options: .withoutOverwriting); add(pdf(protected, "T042-denied-annotation-source"))
        let session = try await service.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead),
            credential: EphemeralPDFCredential(password: "fixture-user"))
        XCTAssertTrue(session.permissionSnapshot.encrypted); XCTAssertFalse(session.permissionSnapshot.canAnnotate)
        // A fixture whose actual native permissions allow annotating must not
        // masquerade as a negative. No synthetic permission snapshot injection.
        guard !session.permissionSnapshot.canAnnotate else { throw OperationError(code: .verificationFailed) }
        let resource = try await qualificationResource(root, service, session: session, name: Self.qualificationAttachmentName)
        try await qualificationRefused(root, service, session, original: originalBytes, selected: protected, selectedURL: selected,
            command: .addAttachment(pageID: session.pageIDs[1], annotationID: UUID(), bounds: .init(x: 80, y: 120, width: 24, height: 24),
                resourceID: resource.descriptor.resourceID, fileName: resource.descriptor.fileName), resources: [resource],
            operation: UUID(), expected: .permissionDenied, comparePresentation: false)
        try await qualificationSubsequent(root, service, session: original, prior: originalBytes, original: originalBytes)
    }

    // MARK: Normal service products and literal request references
    private func qualificationMeasurement(_ kind: ReviewMeasurementKind, unit: ReviewUnit, scale: Double,
        points: [PDFPoint], value: Double, unitLabel: String, label: String, bounds: CGRect) async throws {
        let (root, service, session, source) = try await host()
        let id = UUID(), op = UUID(), calibration = try ReviewCalibration(unit: unit, pointsPerUnit: scale)
        let measurement = try ReviewMeasurement(kind: kind, calibration: calibration, points: points)
        XCTAssertEqual(try measurement.value, value); XCTAssertEqual(measurement.unitLabel, unitLabel)
        let result = try await qualificationReview(root, service, session, source: source,
            command: .measure(pageID: session.pageIDs[1], annotationID: id, kind: kind, calibration: calibration, points: points), operation: op)
        let output = try await qualificationCommitted(root, service, before: session, source: source, result: result, id: id, operation: op)
        try await Self.qualificationNative {
            let a = try Self.qualificationAnnotation(output, id: id, type: "Ink", bounds: bounds)
            XCTAssertEqual(a.contents.map { Array($0.utf16) }, Array(label.utf16))
            try ReviewStageVerifier.measurementAppearance(output, page: 1, id: id, bounds: bounds,
                measurement: measurement, label: label, safePoint: {})
        }
        try await qualificationSubsequent(root, service, session: result.session, prior: output, original: source)
    }
    private func qualificationAsset(id assetID: String, kind: ReviewAssetKind, file: String, hash: String, size: Int) async throws {
        let (root, service, session, source) = try await host()
        // These bytes are an independent test reference, NEVER supplied to the
        // service. FoundationStageService must load its worker Bundle.main.
        let bundle = Bundle(for: ReviewWorkerRoundTripTests.self)
        let manifest = try Data(contentsOf: XCTUnwrap(bundle.url(forResource: "manifest", withExtension: "json", subdirectory: "ReviewAssets")))
        let license = try Data(contentsOf: XCTUnwrap(bundle.url(forResource: "LICENSE-GRAPHICS", withExtension: "txt", subdirectory: "ReviewAssets")))
        let image = try Data(contentsOf: XCTUnwrap(bundle.url(forResource: file, withExtension: "png", subdirectory: "ReviewAssets")))
        XCTAssertEqual(Self.qualificationHash(manifest), "f921eb8d590d4c65cc830f764197aeca1aab74276985f7c4f586f0b1664e16f9")
        XCTAssertEqual(license.count, 18524)
        XCTAssertEqual(Self.qualificationHash(license), "8ae9438818c26e4873b91d8c6ad620526c011e27e125677f13031eda903f007c")
        XCTAssertEqual(image.count, size); XCTAssertEqual(Self.qualificationHash(image), hash)
        let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        let entries = try XCTUnwrap(catalog["assets"] as? [[String: Any]])
        let entry = try XCTUnwrap(entries.first { ($0["id"] as? String) == assetID })
        XCTAssertEqual(entry["kind"] as? String, kind.rawValue)
        qualificationData(manifest, name: "T042-reference-manifest", type: "public.json")
        qualificationData(license, name: "T042-reference-license", type: "public.plain-text")
        qualificationData(image, name: "T042-reference-" + assetID, type: "public.png")
        let id = UUID(), op = UUID()
        let result = try await qualificationReview(root, service, session, source: source,
            command: .placeAsset(pageID: session.pageIDs[1], annotationID: id,
                bounds: .init(x: 60, y: 160, width: 72, height: 72), kind: kind, bundledAssetID: assetID), operation: op)
        let output = try await qualificationCommitted(root, service, before: session, source: source, result: result, id: id, operation: op)
        try await Self.qualificationNative {
            _ = try Self.qualificationAnnotation(output, id: id, type: "Stamp", bounds: CGRect(x: 60, y: 160, width: 72, height: 72))
            let actual = try Self.qualificationAppearancePixels(output, id: id)
            let reference = try Self.qualificationImagePixels(image)
            XCTAssertEqual(actual, reference)
            XCTAssertNotEqual(reference, Data(repeating: 255, count: reference.count))
            XCTAssertNotEqual(reference, try Self.qualificationImagePixels(image, shifted: true))
            XCTAssertNotEqual(reference, try Self.qualificationImagePixels(image, wrongColor: true))
        }
        try await qualificationSubsequent(root, service, session: result.session, prior: output, original: source)
    }
    private func qualificationTyped(_ text: String, extractedUTF16: [UInt16]) async throws {
        let (root, service, session, source) = try await host()
        let id = UUID(), op = UUID(), mark = ReviewVisualMark.typed(text: text, fontName: "Helvetica")
        let result = try await qualificationReview(root, service, session, source: source,
            command: .placeVisualSignature(pageID: session.pageIDs[1], annotationID: id,
                bounds: .init(x: 40, y: 150, width: 200, height: 70), mark: mark), operation: op)
        let output = try await qualificationCommitted(root, service, before: session, source: source, result: result, id: id, operation: op)
        XCTAssertEqual(result.visualSignature, try VisualSignatureValue(mark: mark))
        guard case .typed(let returnedText, let returnedFont) = result.visualSignature?.mark else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(Array(returnedText.utf16), Array(text.utf16)); XCTAssertEqual(returnedFont, "Helvetica")
        try await Self.qualificationNative {
            let box = CGRect(x: 40, y: 150, width: 200, height: 70)
            let a = try Self.qualificationAnnotation(output, id: id, type: "FreeText", bounds: box)
            XCTAssertEqual(a.contents.map { Array($0.utf16) }, Array(text.utf16))
            XCTAssertEqual(a.font?.fontName, "Helvetica"); XCTAssertEqual(a.font?.pointSize, 66)
            let syntax = try T035PDFSyntax(output), pages = try syntax.pageReferences()
            let raw = try syntax.dictionary(try syntax.annotations(page: pages[1])[4])
            XCTAssertEqual(raw[Data("DA".utf8)], .string(Data("/Helvetica 66 Tf 0 g".utf8)))
            try ReviewStageVerifier.typedAppearance(output, page: 1, index: 4, id: id, bounds: box,
                text: text, fontName: "Helvetica", fontSize: 66, safePoint: {})
            let facts = try LDUPdfNativeStage.inspect(output, password: nil)
            let actualText = try LDUPdfNativeStage.reviewAppearanceText(output, expectedFacts: facts, page: 1, annotationIndex: 4, safePoint: { true })
            XCTAssertEqual(Array(actualText.utf16), extractedUTF16)
            try Self.qualificationNoCertificateFields(source, output)
        }
        try await qualificationSubsequent(root, service, session: result.session, prior: output, original: source)
    }
    private func qualificationDrawn(repeatInFreshSession: Bool) async throws {
        let (root, service, original, source) = try await host()
        let mark = Self.qualificationDrawnMark, value = try VisualSignatureValue(mark: mark)
        let box = PDFRect(x: 40, y: 150, width: 200, height: 70)
        // Exact three-point measured mark/box only. No generic aspect-fit claim.
        XCTAssertEqual(try value.placedStrokes(in: box), Self.qualificationDrawnStrokes)
        let id = UUID(), op = UUID()
        let first = try await qualificationReview(root, service, original, source: source,
            command: .placeVisualSignature(pageID: original.pageIDs[1], annotationID: id, bounds: box, mark: mark), operation: op)
        let output = try await qualificationCommitted(root, service, before: original, source: source, result: first, id: id, operation: op)
        XCTAssertEqual(first.visualSignature, value)
        try await Self.qualificationNative { try Self.qualificationDrawnOutput(source: source, output: output, id: id) }
        if repeatInFreshSession {
            // Same-path selection must keep the existing edited session. Reuse
            // in a fresh session requires a distinct, explicitly selected file.
            let samePath = try await service.open(.init(id: UUID(), selectedURL: root.appendingPathComponent("original.pdf"), role: .sourceRead))
            XCTAssertEqual(samePath.sessionID, original.sessionID)
            XCTAssertEqual(samePath.currentRevisionID, first.session.currentRevisionID)
            let freshURL = root.appendingPathComponent("signature-reuse-source.pdf")
            try source.write(to: freshURL, options: .withoutOverwriting)
            let oldAttributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("original.pdf").path)
            let freshAttributes = try FileManager.default.attributesOfItem(atPath: freshURL.path)
            XCTAssertEqual(try XCTUnwrap(oldAttributes[.systemNumber] as? NSNumber), try XCTUnwrap(freshAttributes[.systemNumber] as? NSNumber))
            XCTAssertNotEqual(try XCTUnwrap(oldAttributes[.systemFileNumber] as? NSNumber), try XCTUnwrap(freshAttributes[.systemFileNumber] as? NSNumber))
            XCTAssertEqual(try Data(contentsOf: freshURL), source)
            let second = try await service.open(.init(id: UUID(), selectedURL: freshURL, role: .sourceRead))
            XCTAssertNotEqual(second.sessionID, original.sessionID)
            let originalIdentity = try XCTUnwrap(original.sourceIdentity), freshIdentity = try XCTUnwrap(second.sourceIdentity)
            XCTAssertNotEqual(freshIdentity.resourceIdentifier, originalIdentity.resourceIdentifier)
            XCTAssertEqual(freshIdentity.contentHash, originalIdentity.contentHash)
            XCTAssertEqual(freshIdentity.contentHash, Self.qualificationHash(source))
            XCTAssertEqual(second.revisions.count, 1); XCTAssertFalse(second.dirty)
            let freshSnapshot = try await service.presentationSnapshot(session: second.sessionID, revision: XCTUnwrap(second.currentRevisionID))
            XCTAssertEqual(freshSnapshot.readOnlyData, source)
            let secondID = UUID(), secondOp = UUID(), reusable = try XCTUnwrap(first.visualSignature)
            XCTAssertNotEqual(secondID, id); XCTAssertNotEqual(secondOp, op)
            let repeated = try await qualificationReview(root, service, second, source: source,
                command: .placeVisualSignature(pageID: second.pageIDs[1], annotationID: secondID, bounds: box, mark: reusable.mark), operation: secondOp)
            let secondOutput = try await qualificationCommitted(root, service, before: second, source: source, result: repeated, id: secondID, operation: secondOp)
            XCTAssertEqual(repeated.visualSignature, value)
            try await Self.qualificationNative { try Self.qualificationDrawnOutput(source: source, output: secondOutput, id: secondID) }
            try await qualificationSubsequent(root, service, session: repeated.session, prior: secondOutput, original: source)
            XCTAssertEqual(try Data(contentsOf: freshURL), source)
            let firstAfterReuse = try await service.snapshot(session: original.sessionID)
            XCTAssertEqual(firstAfterReuse, first.session)
        } else {
            try await qualificationSubsequent(root, service, session: first.session, prior: output, original: source)
        }
    }
    private func qualificationShape(_ kind: ReviewShapeKind, type: String) async throws {
        let (root, service, session, source) = try await host()
        let id = UUID(), op = UUID(), points: [PDFPoint] = [.init(x: 40, y: 40), .init(x: 140, y: 40), .init(x: 140, y: 80)]
        let color = PDFColorValue(red: 1, green: 0, blue: 0, alpha: 1)
        let result = try await qualificationReview(root, service, session, source: source,
            command: .addShape(pageID: session.pageIDs[1], annotationID: id, kind: kind, points: points, color: color, width: 2), operation: op)
        let output = try await qualificationCommitted(root, service, before: session, source: source, result: result, id: id, operation: op)
        try await Self.qualificationNative {
            let box = CGRect(x: 38, y: 38, width: 104, height: 44)
            _ = try Self.qualificationAnnotation(output, id: id, type: type, bounds: box)
            try ReviewStageVerifier.shapeAppearance(output, page: 1, id: id, bounds: box, kind: kind, points: points, color: color, width: 2, safePoint: {})
        }
        try await qualificationSubsequent(root, service, session: result.session, prior: output, original: source)
    }

    // MARK: Refusals on valid owned inputs and existing reply seams
    private enum QualificationAttachmentFault { case missing, wrongID, extra, staleName, malformedName, cancelled, staleRevision }
    private func qualificationAttachmentRefusal(_ fault: QualificationAttachmentFault) async throws {
        let (root, service, session, source) = try await host()
        let resource = try await qualificationResource(root, service, session: session, name: Self.qualificationAttachmentName), operation = UUID()
        var resources = [resource], resourceID = resource.descriptor.resourceID, name = resource.descriptor.fileName
        var expected = OperationErrorCode.permissionDenied, revision = try XCTUnwrap(session.currentRevisionID)
        switch fault {
        case .missing: resources = []
        case .wrongID: resourceID = UUID()
        case .extra: resources.append(try await qualificationResource(root, service, session: session, name: "second-owned.bin"))
        case .staleName: name = "stale-owned.bin"
        case .malformedName: name = "../not-selected.bin"; expected = .unsupportedContent
        case .cancelled: await service.cancel(operation); expected = .cancelled
        case .staleRevision: revision = .init(rawValue: UUID()); expected = .revisionConflict
        }
        try await qualificationRefused(root, service, session, original: source, selected: source,
            selectedURL: root.appendingPathComponent("original.pdf"),
            command: .addAttachment(pageID: session.pageIDs[1], annotationID: UUID(),
                bounds: .init(x: 80, y: 120, width: 24, height: 24), resourceID: resourceID, fileName: name),
            resources: resources, operation: operation, revision: revision, expected: expected)
        // Fresh operation and annotation identity, same current revision, actual
        // selected envelope. A refusal must not poison the next normal command.
        let id = UUID(), next = UUID()
        let result = try await qualificationReview(root, service, session, source: source,
            command: .addAttachment(pageID: session.pageIDs[1], annotationID: id,
                bounds: .init(x: 80, y: 120, width: 24, height: 24),
                resourceID: resource.descriptor.resourceID, fileName: resource.descriptor.fileName), resources: [resource], operation: next)
        let output = try await qualificationCommitted(root, service, before: session, source: source, result: result, id: id, operation: next)
        try await Self.qualificationNative {
            try Self.qualificationAttachment(output, id: id, name: resource.descriptor.fileName, payload: resource.bytes)
        }
    }
    private func qualificationResource(_ root: URL, _ service: ReaderDocumentService, session: DocumentSession,
        name: String, payload: Data = T035Fixture.payload) async throws -> SelectedAttachmentResource {
        let selectedURL = root.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: selectedURL.path) {
            XCTAssertEqual(try Data(contentsOf: selectedURL), payload)
        } else { try payload.write(to: selectedURL, options: .withoutOverwriting) }
        let selection = FileAccessSelection(id: UUID(), selectedURL: selectedURL, role: .sourceRead)
        let basename = try XCTUnwrap(selection.selectedURL).lastPathComponent
        XCTAssertEqual(Array(basename.utf16), Array(name.utf16))
        let binding = OperationSourceBinding(sessionID: session.sessionID, revisionID: try XCTUnwrap(session.currentRevisionID))
        let loaded = try await EditorResource.read(selection, binding: binding, purpose: .attachment)
        try loaded.validate(binding: binding, purpose: .attachment)
        guard case .attachment(let resource) = loaded.payload else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(resource.bytes, payload); XCTAssertEqual(resource.descriptor.declaredBytes, Int64(payload.count))
        XCTAssertEqual(Array(resource.descriptor.fileName.utf16), Array(name.utf16))
        XCTAssertEqual(try Data(contentsOf: selectedURL), payload)
        let afterRead = try await service.snapshot(session: session.sessionID)
        XCTAssertEqual(afterRead, session, "Selected resource read must not create a revision")
        qualificationText("selectionID=\(selection.id) role=sourceRead purpose=attachment SID=\(binding.sessionID.rawValue) revision=\(binding.revisionID.rawValue) resourceID=\(resource.descriptor.resourceID) declaredBytes=\(resource.descriptor.declaredBytes) actualBytes=\(payload.count) SHA256=\(Self.qualificationHash(payload)) filenameUTF16=\(Array(name.utf16))", name: "T042-new-selected-attachment-resource")
        return resource
    }
    private func qualificationAssetRefusal(id: String, kind: ReviewAssetKind) async throws {
        let (root, service, session, source) = try await host()
        try await qualificationRefused(root, service, session, original: source, selected: source,
            selectedURL: root.appendingPathComponent("original.pdf"), command: .placeAsset(pageID: session.pageIDs[1],
                annotationID: UUID(), bounds: .init(x: 60, y: 160, width: 72, height: 72), kind: kind, bundledAssetID: id),
            operation: UUID(), expected: .unsupportedContent)
        let nextID = UUID(), next = UUID()
        let result = try await qualificationReview(root, service, session, source: source,
            command: .placeAsset(pageID: session.pageIDs[1], annotationID: nextID,
                bounds: .init(x: 60, y: 160, width: 72, height: 72), kind: .sticker, bundledAssetID: "review.sticker.smile"), operation: next)
        let output = try await qualificationCommitted(root, service, before: session, source: source, result: result, id: nextID, operation: next)
        try await Self.qualificationNative {
            _ = try Self.qualificationAnnotation(output, id: nextID, type: "Stamp", bounds: CGRect(x: 60, y: 160, width: 72, height: 72))
            _ = try Self.qualificationAppearancePixels(output, id: nextID)
        }
    }
    private enum QualificationLateFault { case cancel, sourceChange, stageID }
    private func qualificationLateBoundary(_ fault: QualificationLateFault) async throws {
        let (root, service, session, source) = try await host()
        let resource = try await qualificationResource(root, service, session: session, name: Self.qualificationAttachmentName), id = UUID(), op = UUID()
        let selected = root.appendingPathComponent("original.pdf")
        let command = ReviewCommand.addAttachment(pageID: session.pageIDs[1], annotationID: id,
            bounds: .init(x: 80, y: 120, width: 24, height: 24), resourceID: resource.descriptor.resourceID, fileName: resource.descriptor.fileName)
        var work: Task<ReviewCommitResult, any Error>?, reachedRealStage = false
        let action: @MainActor (Data, FoundationStageReply) throws -> Data = { [self] data, reply in
            guard reply.operationID == op else { return data }
            // Never manufacture a positive stage for a worker refusal. Preserve
            // the actual reply and let the parent see its exact first error.
            guard reply.error == nil, reply.stage != nil, reply.cleanup != nil else { return data }
            XCTAssertEqual(reply.sessionID, session.sessionID)
            XCTAssertEqual(reply.revision.revisionID, session.currentRevisionID)
            XCTAssertEqual(reply.revision.contentHash, Self.qualificationHash(source))
            reachedRealStage = true
            qualificationText("after-real-worker-reply/before-host-review-return fault=\(fault) operation=\(op) stage=\(reply.stageID)", name: "T042-late-boundary-reached")
            switch fault {
            case .cancel: work?.cancel(); return data
            case .sourceChange:
                var changed = source; changed.append(10)
                try changed.write(to: selected); return data
            case .stageID:
                var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                object["stageID"] = UUID().uuidString // Only a hostile receipt, never a product.
                let altered = try JSONSerialization.data(withJSONObject: object)
                qualificationData(altered, name: "T042-hostile-stage-ID-reply", type: "public.json")
                return altered
            }
        }
        defer { try? source.write(to: selected) }
        work = Task { @MainActor in
            try await qualificationReview(root, service, session, source: source, command: command,
                resources: [resource], operation: op, replyAction: action)
        }
        var failure: OperationErrorCode?
        do { _ = try await work!.value; XCTFail("Late hostile operation committed") }
        catch { failure = (error as? OperationError)?.code; qualificationError(error, label: "late-boundary") }
        XCTAssertTrue(reachedRealStage, "No late-cancellation/receipt claim without an actual successful worker stage")
        switch fault {
        case .cancel: XCTAssertEqual(failure, .cancelled)
        case .sourceChange: XCTAssertEqual(failure, .sourceChanged)
        case .stageID: XCTAssertEqual(failure, .verificationFailed)
        }
        if fault == .sourceChange { try source.write(to: selected) }
        let after = try await service.snapshot(session: session.sessionID)
        XCTAssertEqual(after, session)
        try await qualificationPrivateBytes(service, session: session, expected: source)
        try qualificationClean(root, service, source: source, requireDrain: fault != .stageID)
        if fault == .stageID {
            // Invalid correlation intentionally latches the genuine client.
            // This explicit test-owner recovery is not automatic replay/drain.
            XCTAssertFalse(service.client.foundationDrained)
            try await service.recover(operationID: UUID())
            XCTAssertTrue(service.client.foundationDrained)
        }
        let nextSession: DocumentSession
        if fault == .sourceChange {
            // A changed/replaced selected inode is reselected explicitly, never
            // repaired in the host's authority cache to make the next op pass.
            nextSession = try await service.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead))
        } else { nextSession = after }
        let nextResource = try await qualificationResource(root, service, session: nextSession, name: resource.descriptor.fileName)
        let nextID = UUID(), nextOp = UUID()
        let next = try await qualificationReview(root, service, nextSession, source: source,
            command: .addAttachment(pageID: nextSession.pageIDs[1], annotationID: nextID,
                bounds: .init(x: 80, y: 120, width: 24, height: 24), resourceID: nextResource.descriptor.resourceID,
                fileName: nextResource.descriptor.fileName), resources: [nextResource], operation: nextOp)
        let output = try await qualificationCommitted(root, service, before: nextSession, source: source,
            result: next, id: nextID, operation: nextOp)
        try await Self.qualificationNative {
            try Self.qualificationAttachment(output, id: nextID, name: resource.descriptor.fileName, payload: resource.bytes)
        }
    }
    private func qualificationRefused(_ root: URL, _ service: ReaderDocumentService, _ session: DocumentSession,
        original: Data, selected: Data, selectedURL: URL, expectedSelectedFile: Data? = nil, command: ReviewCommand, resources: [SelectedAttachmentResource] = [],
        operation: UUID, revision: RevisionID? = nil, expected: OperationErrorCode, comparePresentation: Bool = true) async throws {
        var failure: OperationErrorCode?
        do {
            _ = try await qualificationReview(root, service, session, source: selected, command: command,
                resources: resources, operation: operation, revision: revision, captureWorker: false)
            XCTFail("Refusal escaped as a committed review result")
        } catch { failure = (error as? OperationError)?.code; qualificationError(error, label: "expected-refusal") }
        XCTAssertEqual(failure, expected)
        let after = try await service.snapshot(session: session.sessionID)
        XCTAssertEqual(after, session); XCTAssertEqual(after.currentRevisionID, session.currentRevisionID)
        XCTAssertEqual(after.revisions.count, session.revisions.count); XCTAssertEqual(after.dirty, session.dirty)
        XCTAssertEqual(try Data(contentsOf: selectedURL), expectedSelectedFile ?? selected)
        try await qualificationPrivateBytes(service, session: session, expected: selected)
        if comparePresentation {
            let view = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
            XCTAssertEqual(view.readOnlyData, selected)
        }
        try qualificationClean(root, service, source: original)
    }

    // MARK: Actual receipts, committed snapshots, cleanup and subsequent work
    private func qualificationReview(_ root: URL, _ service: ReaderDocumentService, _ session: DocumentSession,
        source: Data, command: ReviewCommand, resources: [SelectedAttachmentResource] = [], operation: UUID,
        revision override: RevisionID? = nil, captureWorker: Bool = true,
        replyAction: (@MainActor (Data, FoundationStageReply) throws -> Data)? = nil) async throws -> ReviewCommitResult {
        let revision = try override ?? XCTUnwrap(session.currentRevisionID)
        let originalAtEntry = try Data(contentsOf: root.appendingPathComponent("original.pdf"))
        qualificationText("operation=\(operation) SID=\(session.sessionID.rawValue) expectedRevision=\(revision.rawValue) pageIndex=1 sourceSHA256=\(Self.qualificationHash(source)) bytes=\(source.count) resourceIDs=\(resources.map { $0.descriptor.resourceID.uuidString })", name: "T041-T042-request-bindings")
        qualificationData(try JSONEncoder().encode(command), name: "T041-T042-request-command", type: "public.json")
        qualificationData(try JSONEncoder().encode(resources), name: "T042-request-selected-resources", type: "public.json")
        add(pdf(source, "T041-T042-request-source"))
        qualificationCaptureReplies(root, service, operation: operation, replyAction: replyAction)
        defer {
            add(boundary(service))
            qualificationText("operation=\(operation) lastBoundary=\(service.reviewBoundaryForQualification.rawValue) foundationDrained=\(service.client.foundationDrained) cleanupUncertain=\(service.cleanupUncertain)", name: "T041-T042-operation-exit")
            for resource in resources {
                do {
                    let selected = try Data(contentsOf: root.appendingPathComponent(resource.descriptor.fileName))
                    XCTAssertEqual(selected, resource.bytes, "Selected owned attachment bytes must remain unchanged")
                } catch { qualificationError(error, label: "selected-resource-readback-error"); XCTFail("Selected owned resource became unreadable") }
            }
            // Remove observational recursive capture even after early admission
            // failure. It cannot leak an action into a subsequent operation.
            service.client.alterNextFoundationReplyForQualification { $0 }
        }
        do {
            if captureWorker {
                return try await qualificationCapturedServiceCall(service, session: session.sessionID, revision: revision,
                    command: command, resources: resources, operation: operation)
            }
            return try await service.review(session: session.sessionID, revision: revision, command: command,
                resources: resources, operationID: operation)
        } catch {
            qualificationError(error, label: "actual-service-first-fault")
            // Preserve state evidence before teardown even when the positive
            // never returns. A changed source is recorded, never concealed.
            do {
                let after = try await service.snapshot(session: session.sessionID)
                qualificationData(try JSONEncoder().encode(after), name: "T041-T042-session-after-error", type: "public.json")
                XCTAssertEqual(after.currentRevisionID, session.currentRevisionID)
                XCTAssertEqual(after.revisions.count, session.revisions.count); XCTAssertEqual(after.dirty, session.dirty)
                try await qualificationPrivateBytes(service, session: session, expected: source)
                let observedOriginal = try Data(contentsOf: root.appendingPathComponent("original.pdf"))
                qualificationText("sourceUnchangedAtError=\(observedOriginal == originalAtEntry) sourceSHA256=\(Self.qualificationHash(observedOriginal))", name: "T041-T042-source-at-error")
            } catch { qualificationError(error, label: "secondary-readonly-state-capture-error") }
            throw error
        }
    }
    private func qualificationCapturedServiceCall(_ service: ReaderDocumentService, session: SessionID, revision: RevisionID,
        command: ReviewCommand, resources: [SelectedAttachmentResource], operation: UUID) async throws -> ReviewCommitResult {
        // Existing observational mode records bounded RAW SDK bytes and pauses
        // only after the genuine stage write. beforeClose is deliberately NOT
        // used: its current implementation forces a cleanup fault.
        service.client.armFoundationForQualification(.afterWrite)
        var completed = false
        let worker = Task { @MainActor () throws -> ReviewCommitResult in
            defer { completed = true }
            return try await service.review(session: session, revision: revision, command: command,
                resources: resources, operationID: operation)
        }
        let observer = Task { @MainActor in
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            while !completed, !Task.isCancelled, ContinuousClock.now < deadline {
                do {
                    if let observation = try await service.client.controlFoundationForQualification(operation, action: "observe"),
                       observation.phase == .writeHeld {
                        qualificationObservation(observation)
                        _ = try await service.client.controlFoundationForQualification(operation, action: "release")
                        return
                    }
                } catch let error as OperationError where error.code == .resourceLimit {
                    // The same client's DEBUG arm owns this slot until ack.
                } catch { qualificationError(error, label: "capture-sideband-error"); return }
                do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
            }
            if !completed, !Task.isCancelled {
                qualificationText("operation=\(operation) existing-afterWrite-checkpoint-unreached", name: "T041-T042-capture-checkpoint")
                // Bound the instrumentation; do not convert a missing probe
                // into a synthetic native result or unresponsive-drain PASS.
                _ = try? await service.client.controlFoundationForQualification(operation, action: "release")
            }
        }
        defer { observer.cancel() }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
    private func qualificationObservation(_ observation: FoundationQualificationObservation) {
        if let data = try? JSONEncoder().encode(observation) {
            qualificationData(data, name: "T041-T042-existing-native-observation", type: "public.json")
        }
        if let bytes = observation.readerEvidence {
            add(pdf(bytes, "T041-T042-actual-raw-SDK-candidate"))
        } else {
            qualificationText("operation=\(observation.operationID) RAW-unavailable-existing-probe-cap-32768-or-no-serialization", name: "T041-T042-raw-capture-limit")
        }
    }
    private func qualificationCaptureReplies(_ root: URL, _ service: ReaderDocumentService, operation: UUID,
        replyAction: (@MainActor (Data, FoundationStageReply) throws -> Data)?) {
        var applied = false
        @MainActor func capture(_ data: Data) throws -> Data {
            // Always archive the untouched actual wire before decoding or a
            // hostile transformation; the actual error code remains available.
            qualificationData(data, name: "T041-T042-actual-worker-reply", type: "public.json")
            add(boundary(service))
            if let observation = service.client.lastFoundationObservationForQualification { qualificationObservation(observation) }
            let reply = try JSONDecoder().decode(FoundationStageReply.self, from: data)
            qualificationText("operation=\(reply.operationID) SID=\(reply.sessionID.rawValue) revision=\(reply.revision.revisionID.rawValue) sourceSHA256=\(reply.revision.contentHash) stageID=\(reply.stageID) actualError=\(reply.error?.code.rawValue ?? "none") hasStage=\(reply.stage != nil) hasCleanup=\(reply.cleanup != nil)", name: "T041-T042-actual-stage-return")
            if let receipt = reply.stage {
                let urls = try FileManager.default.contentsOfDirectory(at: service.workspaceURL, includingPropertiesForKeys: nil)
                var matched = 0
                for url in urls where url.lastPathComponent.hasPrefix("reader-stage-") {
                    let bytes = try Data(contentsOf: url)
                    // Includes the render stage too; preserve exact bytes with
                    // a generic type, and use PDF type only for actual PDFs.
                    if bytes.count == receipt.byteCount, Self.qualificationHash(bytes) == receipt.contentHash {
                        matched += 1
                        qualificationData(bytes, name: "T041-T042-actual-private-stage-" + reply.stageID.uuidString,
                            type: bytes.starts(with: Data("%PDF-".utf8)) ? "com.adobe.pdf" : "public.data")
                    }
                }
                XCTAssertEqual(matched, 1, "Actual stage receipt must identify exactly one owned stage")
            }
            service.client.alterNextFoundationReplyForQualification(capture)
            if reply.operationID == operation, !applied, let replyAction {
                applied = true; return try replyAction(data, reply)
            }
            return data // Identity for every positive operation.
        }
        service.client.alterNextFoundationReplyForQualification(capture)
    }
    private func qualificationCommitted(_ root: URL, _ service: ReaderDocumentService, before: DocumentSession,
        source: Data, result: ReviewCommitResult, id: UUID, operation: UUID, original: Data? = nil) async throws -> Data {
        let base = try XCTUnwrap(before.currentRevisionID), revision = try XCTUnwrap(result.session.currentRevisionID)
        XCTAssertNotEqual(revision, base); XCTAssertEqual(result.session.sessionID, before.sessionID)
        XCTAssertEqual(result.annotationID, id); XCTAssertEqual(result.delta.baseRevisionID, base)
        XCTAssertEqual(result.delta.newRevisionID, revision); XCTAssertEqual(result.delta.undoRevisionID, base)
        XCTAssertEqual(result.delta.affectedPageIDs, [before.pageIDs[1]])
        XCTAssertEqual(result.delta.affectedResourceIDs, [])
        XCTAssertEqual(result.session.pageIDs, before.pageIDs); XCTAssertTrue(result.session.dirty)
        XCTAssertEqual(result.session.revisions.count, before.revisions.count + 1)
        let stored = try XCTUnwrap(result.session.revisions.first { $0.revisionID == revision })
        XCTAssertEqual(stored.parentRevisionID, base); XCTAssertEqual(stored.triggeringOperationID, operation)
        XCTAssertEqual(stored.verificationState, .verified)
        let snapshot = try await service.snapshot(session: before.sessionID)
        XCTAssertEqual(snapshot, result.session)
        let presentation = try await service.presentationSnapshot(session: before.sessionID, revision: revision)
        let output = presentation.readOnlyData
        add(pdf(output, "T041-T042-committed-presentation"))
        qualificationData(try JSONEncoder().encode(result.delta), name: "T041-T042-committed-delta", type: "public.json")
        qualificationData(try JSONEncoder().encode(stored), name: "T041-T042-committed-revision", type: "public.json")
        XCTAssertEqual(Self.qualificationHash(output), stored.contentHash); XCTAssertEqual(Int64(output.count), stored.byteCount)
        XCTAssertNotEqual(output, source)
        try await qualificationPrivateBytes(service, session: result.session, expected: output)
        try await Self.qualificationNative {
            let old = try T035PDFSyntax(source), pages = try old.pageReferences()
            let index = try old.annotations(page: pages[1]).count
            XCTAssertEqual(index, before.revisions.count == 1 ? 4 : 5, "T039 original remains four annotations; no silent canary switch")
            try T035Conservation.verify(source: source, candidate: output, pageIndex: 1, annotationIndex: index, operation: .add)
            let syntax = try T035PDFSyntax(output), newPages = try syntax.pageReferences()
            let items = try syntax.annotations(page: newPages[1])
            XCTAssertEqual(items.count, index + 1)
            let annotation = try syntax.dictionary(items[index])
            XCTAssertEqual(annotation[Data("NM".utf8)], .string(Data(id.uuidString.utf8)))
            XCTAssertEqual(annotation[Data("P".utf8)], .reference(newPages[1]))
        }
        try qualificationClean(root, service, source: original ?? source)
        qualificationText("operation=\(operation) privateCommit=returned selectedAnnotationID=\(id) base=\(base.rawValue) new=\(revision.rawValue) undo=\(result.delta.undoRevisionID.rawValue) targetPage=\(before.pageIDs[1].rawValue) outputSHA256=\(Self.qualificationHash(output))", name: "T041-T042-private-commit-return")
        return output
    }
    private func qualificationPrivateBytes(_ service: ReaderDocumentService, session: DocumentSession, expected: Data) async throws {
        let revision = try XCTUnwrap(session.currentRevisionID)
        let snapshot = try await service.store.openCommittedSnapshot(sessionID: session.sessionID, expectedBase: revision, operationID: UUID())
        defer { try? snapshot.handle.close() }
        let bytes = try FoundationStageHostIO.read(snapshot.handle, limit: snapshot.source.byteCount)
        XCTAssertEqual(bytes, expected); XCTAssertEqual(snapshot.revision.contentHash, Self.qualificationHash(expected))
        XCTAssertEqual(snapshot.source.revision.revisionID, revision)
        XCTAssertEqual(snapshot.source.sessionID, session.sessionID)
    }
    private func qualificationClean(_ root: URL, _ service: ReaderDocumentService, source: Data, requireDrain: Bool = true) throws {
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("original.pdf")), source)
        if requireDrain { XCTAssertTrue(service.client.foundationDrained) }
        XCTAssertFalse(service.cleanupUncertain)
        let leftovers = try FileManager.default.contentsOfDirectory(at: service.workspaceURL, includingPropertiesForKeys: nil)
            .map(\.lastPathComponent).filter { $0.hasPrefix("reader-stage-") || $0.hasPrefix("reader-ingress-") }
        XCTAssertEqual(leftovers, [], "Owned stages and candidate inspection/render ingress must be removed")
    }
    private func qualificationSubsequent(_ root: URL, _ service: ReaderDocumentService, session: DocumentSession,
        prior: Data, original: Data) async throws {
        let id = UUID(), op = UUID()
        let result = try await qualificationReview(root, service, session, source: prior,
            command: .addInk(pageID: session.pageIDs[1], annotationID: id,
                strokes: [[.init(x: 40, y: 100), .init(x: 140, y: 140)]], width: 2,
                color: .init(red: 1, green: 0, blue: 0, alpha: 1), author: "T041 fixture"), operation: op)
        _ = try await qualificationCommitted(root, service, before: session, source: prior, result: result, id: id, operation: op, original: original)
        try qualificationClean(root, service, source: original)
    }
    private func qualificationError(_ error: any Error, label: String) {
        qualificationText("\(label): actualCode=\((error as? OperationError)?.code.rawValue ?? "non-OperationError") actualType=\(String(reflecting: type(of: error)))", name: "T041-T042-first-error")
    }
    private func qualificationText(_ text: String, name: String) {
        let attachment = XCTAttachment(string: text); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func qualificationData(_ bytes: Data, name: String, type: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        attachment.name = name + "-bytes-\(bytes.count)-sha256-" + Self.qualificationHash(bytes)
        attachment.lifetime = .keepAlways; add(attachment)
    }

    // MARK: Native objects never leave the existing native execution lane
    nonisolated private static func qualificationNative(_ body: @escaping @Sendable () throws -> Void) async throws {
        try await Task.detached { try NativeExecutionLane.queue.sync { try autoreleasepool { try body() } } }.value
    }
    nonisolated private static func qualificationHash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    nonisolated private static var qualificationPolygon: [PDFPoint] {
        [.init(x: 40, y: 80), .init(x: 184, y: 80), .init(x: 184, y: 152), .init(x: 40, y: 152)]
    }
    nonisolated private static var qualificationAttachmentName: String { "Re\u{301}sume\u{301} 日本語.bin" }
    nonisolated private static var qualificationDrawnMark: ReviewVisualMark {
        .drawn(strokes: [[.init(x: 1000, y: 2000), .init(x: 1100, y: 2050), .init(x: 1200, y: 2000)]])
    }
    nonisolated private static var qualificationDrawnStrokes: [[PDFPoint]] {
        [[.init(x: 42, y: 160.5), .init(x: 140, y: 209.5), .init(x: 238, y: 160.5)]]
    }
    nonisolated private static func qualificationAnnotation(_ bytes: Data, id: UUID, type: String,
        bounds: CGRect, requiresAppearance: Bool = true, expectedCount: Int = 5) throws -> PDFAnnotation {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let document = try XCTUnwrap(PDFDocument(data: bytes)), page = try XCTUnwrap(document.page(at: 1))
        XCTAssertEqual(page.annotations.count, expectedCount)
        let matches = page.annotations.filter { ($0.value(forAnnotationKey: .name) as? String) == id.uuidString }
        XCTAssertEqual(matches.count, 1)
        let annotation = try XCTUnwrap(matches.first)
        XCTAssertEqual(annotation.type, type); XCTAssertEqual(annotation.bounds, bounds)
        if requiresAppearance { XCTAssertTrue(annotation.hasAppearanceStream) }
        return annotation // Used only synchronously on this queue by caller.
    }
    nonisolated private static func qualificationNoCertificateFields(_ source: Data, _ output: Data) throws {
        let before = try T035PDFSyntax(source), after = try T035PDFSyntax(output)
        let oldRoot = try before.dictionary(try XCTUnwrap(before.trailer[Data("Root".utf8)]))
        let newRoot = try after.dictionary(try XCTUnwrap(after.trailer[Data("Root".utf8)]))
        for key in ["AcroForm", "Perms"] {
            XCTAssertNil(oldRoot[Data(key.utf8)]); XCTAssertNil(newRoot[Data(key.utf8)])
        }
        let pages = try after.pageReferences()
        for page in pages {
            for value in try after.annotations(page: page) {
                let annotation = try after.dictionary(value)
                XCTAssertNotEqual(annotation[Data("FT".utf8)], .name(Data("Sig".utf8)))
            }
        }
    }
    nonisolated private static func qualificationDrawnOutput(source: Data, output: Data, id: UUID) throws {
        let box = CGRect(x: 40, y: 150, width: 200, height: 70)
        _ = try qualificationAnnotation(output, id: id, type: "Ink", bounds: box)
        // Immutable expected mark, constructed independently from the request;
        // no output getter chooses its paint, layout, metadata or strokes.
        let expected = PDFAnnotation(bounds: box, forType: .ink, withProperties: nil)
        let path = NSBezierPath(); path.move(to: .init(x: 2, y: 10.5))
        path.line(to: .init(x: 100, y: 59.5)); path.line(to: .init(x: 198, y: 10.5)); expected.add(path)
        expected.color = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let border = PDFBorder(); border.lineWidth = 1; expected.border = border
        expected.userName = "Laurent Dubertrand"
        guard expected.setValue(id.uuidString, forAnnotationKey: .name) else { throw OperationError(code: .verificationFailed) }
        try ReviewAssetService.verifySaved(output, pageIndex: 1, index: 4, expected: expected, annotationID: id, safePoint: {})
        try ReviewStageVerifier.inkAppearance(output, page: 1, index: 4, bounds: box, strokes: qualificationDrawnStrokes,
            color: .init(red: 0, green: 0, blue: 0, alpha: 1), width: 1, opacity: 1, safePoint: {})
        try qualificationNoCertificateFields(source, output)
    }
    nonisolated private static func qualificationAttachment(_ bytes: Data, id: UUID, name: String, payload: Data, index: Int = 4, expectedCount: Int? = nil) throws {
        _ = try qualificationAnnotation(bytes, id: id, type: "FileAttachment",
            bounds: CGRect(x: 80, y: 120, width: 24, height: 24), requiresAppearance: false, expectedCount: expectedCount ?? (index + 1))
        let syntax = try T035PDFSyntax(bytes), pages = try syntax.pageReferences()
        let annotation = try syntax.dictionary(try syntax.annotations(page: pages[1])[index])
        let fs = try syntax.dictionary(try XCTUnwrap(annotation[Data("FS".utf8)]))
        var utf16 = Data([0xfe, 0xff])
        for unit in name.utf16 { utf16.append(UInt8(unit >> 8)); utf16.append(UInt8(truncatingIfNeeded: unit)) }
        XCTAssertEqual(try syntax.resolve(try XCTUnwrap(fs[Data("F".utf8)])), .string(utf16))
        XCTAssertEqual(try syntax.resolve(try XCTUnwrap(fs[Data("UF".utf8)])), .string(utf16))
        let ef = try syntax.dictionary(try XCTUnwrap(fs[Data("EF".utf8)]))
        XCTAssertEqual(ef[Data("F".utf8)], ef[Data("UF".utf8)])
        guard case .stream(let dictionary, let encoded) = try syntax.resolve(try XCTUnwrap(ef[Data("UF".utf8)])) else {
            throw OperationError(code: .verificationFailed)
        }
        XCTAssertEqual(dictionary[Data("Type".utf8)], .name(Data("EmbeddedFile".utf8)))
        XCTAssertEqual(try syntax.decodedStream(encoded, dictionary: dictionary), payload)
        for key in ["A", "AA", "OpenAction"] { XCTAssertNil(annotation[Data(key.utf8)]); XCTAssertNil(fs[Data(key.utf8)]) }
        // No payload open/execution API is called. The normal reader's marker
        // display is exercised by service.review before private commit.
    }
    // Copied from the existing admissible component reference because those
    // helpers are private. The expected PNG is pinned separately above.
    nonisolated private static func qualificationImagePixels(_ bytes: Data, shifted: Bool = false, wrongColor: Bool = false) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixels = Data(count: 256 * 256 * 4)
        try pixels.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: 256, height: 256, bitsPerComponent: 8,
                bytesPerRow: 1024, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            context.scaleBy(x: 256 / 300, y: 256 / 400); context.interpolationQuality = .high
            let bounds = CGRect(x: shifted ? 80 : 60, y: 160, width: 72, height: 72)
            if wrongColor { context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); context.fill(bounds) }
            else { context.draw(image, in: bounds) }
        }
        return pixels
    }
    nonisolated private static func qualificationAppearancePixels(_ bytes: Data, id: UUID) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: bytes)), selected = try XCTUnwrap(document.page(at: 1))
        let annotation = try XCTUnwrap(selected.annotations.first { ($0.value(forAnnotationKey: .name) as? String) == id.uuidString })
        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
        let carrier = try LDUPdfNativeStage.reviewAppearance(bytes, expectedFacts: facts, page: 1, annotationID: id.uuidString, safePoint: { true })
        let provider = try XCTUnwrap(CGDataProvider(data: carrier as CFData)), pdf = try XCTUnwrap(CGPDFDocument(provider))
        let appearance = try XCTUnwrap(pdf.page(at: 1)), box = appearance.getBoxRect(.mediaBox)
        var pixels = Data(count: 256 * 256 * 4)
        try pixels.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: 256, height: 256, bitsPerComponent: 8,
                bytesPerRow: 1024, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            context.scaleBy(x: 256 / 300, y: 256 / 400)
            context.translateBy(x: annotation.bounds.minX, y: annotation.bounds.minY)
            context.scaleBy(x: annotation.bounds.width / box.width, y: annotation.bounds.height / box.height)
            context.translateBy(x: -box.minX, y: -box.minY); context.drawPDFPage(appearance)
        }
        XCTAssertNotEqual(pixels, Data(repeating: 255, count: pixels.count))
        return pixels
    }
}
// END T041/T042 normal-worker service matrix (SOURCE ONLY / UNRUN)

// Corrective source-only controls. Parent alone compiles/runs this source epoch.
@MainActor extension ReviewWorkerRoundTripTests {
    func testReaderDefaultPushPinActualStageAndAbsentNamePreserveOverlayPixelsAndSource() async throws {
        let (root, service, original, originalBytes) = try await host()
        let actual = try Self.qualificationPinStage()
        let absent = try await Task.detached {
            try NativeExecutionLane.queue.sync { try Self.qualificationPinMutant(actual, .absent) }
        }.value
        let explicitOverlay = try await Self.qualificationPinOverlay(actual)
        let absentOverlay = try await Self.qualificationPinOverlay(absent)
        try await Self.qualificationNative {
            try Self.qualificationPinGraph(actual)
            try Self.qualificationPinGraph(absent)
            let explicitProgram = try Self.qualificationPinDisplayProgram(explicitOverlay)
            let absentProgram = try Self.qualificationPinDisplayProgram(absentOverlay)
            XCTAssertEqual(explicitProgram, absentProgram)
            // Independent literal geometry: Rect [80 120 104 144], blue inset
            // [83 123 18 18], white center [89 126 6 12]. No icon-shape claim.
            let marker = "q 0 0 1 rg 83 123 18 18 re f 1 1 1 rg 89 126 6 12 re f Q"
            let expectedMarker = Self.qualificationPinTokens(Data(marker.utf8))
            XCTAssertEqual(Array(explicitProgram.suffix(expectedMarker.count)), expectedMarker)
            var filename = Data([0xfe, 0xff])
            for unit in Self.qualificationAttachmentName.utf16 { filename.append(UInt8(unit >> 8)); filename.append(UInt8(truncatingIfNeeded: unit)) }
            for display in [explicitOverlay, absentOverlay] {
                XCTAssertNil(display.range(of: T035Fixture.payload))
                XCTAssertNil(display.range(of: filename))
                XCTAssertNil(display.range(of: Data("EmbeddedFile".utf8)))
                XCTAssertNil(display.range(of: Data("Filespec".utf8)))
                XCTAssertNil(display.range(of: Data("20CD4854-AF4A-46B9-B406-D95E3E8ECBA8".utf8)))
            }
        }
        let oracle = Self.qualificationPinOracle(includeBase: false)
        let expectedOverlay = try await Self.qualificationPinPixels(oracle)
        let explicitPixels = try await Self.qualificationPinPixels(explicitOverlay)
        let absentPixels = try await Self.qualificationPinPixels(absentOverlay)
        XCTAssertEqual(explicitPixels, expectedOverlay); XCTAssertEqual(absentPixels, expectedOverlay)
        XCTAssertNotEqual(expectedOverlay, Data(repeating: 255, count: 360 * 280 * 4))
        let expectedFull = try await Self.qualificationPinPixels(Self.qualificationPinOracle(includeBase: true))
        var rendered = [Data]()
        for (name, bytes) in [("explicit-PushPin", actual), ("absent-default-PushPin", absent)] {
            let selected = root.appendingPathComponent(name + ".pdf")
            try bytes.write(to: selected, options: .withoutOverwriting)
            let session = try await service.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead))
            let revision = try XCTUnwrap(session.currentRevisionID)
            let tile = try await service.renderPage(session: session.sessionID, revision: revision,
                viewport: .init(pageID: session.pageIDs[1], pixelWidth: 360, pixelHeight: 280))
            XCTAssertEqual(tile.rgba, expectedFull, name)
            rendered.append(tile.rgba)
            let after = try await service.presentationSnapshot(session: session.sessionID, revision: revision)
            XCTAssertEqual(after.readOnlyData, bytes)
            XCTAssertEqual(try Data(contentsOf: selected), bytes)
            let canonical = try await service.snapshot(session: session.sessionID)
            XCTAssertEqual(canonical, session)
            add(pdf(bytes, "T041-default-PushPin-" + name))
        }
        XCTAssertEqual(rendered.count, 2); XCTAssertEqual(rendered.first, rendered.last)
        add(pdf(explicitOverlay, "T041-default-PushPin-actual-private-display"))
        add(pdf(absentOverlay, "T041-default-PushPin-absent-private-display"))
        add(pdf(oracle, "T041-default-PushPin-independent-literal-overlay-oracle"))
        try qualificationClean(root, service, source: originalBytes)
        let originalAfter = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(originalAfter, original)
    }

    func testReaderDefaultPushPinRejectsOtherNamesTypesAndForeignAttachmentGraphs() async throws {
        let actual = try Self.qualificationPinStage()
        let faults: [QualificationPinFault] = [
            .name("Graph"), .name("Paperclip"), .name("Tag"), .name("Unknown"),
            .nullName, .stringName, .indirectName, .action, .additionalAction,
            .fsURI, .externalPayload, .filteredPayload, .lengthMismatch, .optionalContent,
            .badAlias, .hiddenAction, .noRotate, .noZoom, .toggleNoView, .outsideCrop,
            .foreignParams, .wrongFilespecType, .filespecAction, .unsafeFilename,
            .wrongPayloadType, .nullAP, .duplicateOwnership, .filespecCycle
        ]
        for fault in faults {
            try await Self.qualificationNative {
                let bytes = try Self.qualificationPinMutant(actual, fault), before = bytes
                // Each hostile starts from the archived positive, retaining the
                // direct default Name. Filtered payload carries invalid Flate
                // bytes; dictionary refusal precedes any inflation/execution.
                try Self.qualificationPinRefuses(bytes, code: fault == .optionalContent ? 8 : 5, label: String(describing: fault))
                XCTAssertEqual(bytes, before)
            }
        }
        XCTAssertEqual(Self.qualificationHash(actual), "d101f1a294e0ba2837e77c18d9186575c85bb9b6e1d4f248f398bad00c45cce2")
    }

    func testReaderDefaultPushPinEncryptedInputRefusesBeforeDisplayPayloadImport() async throws {
        let actual = try Self.qualificationPinStage()
        try await Self.qualificationNative {
            for user in ["", "pin-synthetic-user"] {
                let document = try XCTUnwrap(PDFDocument(data: actual))
                let protected = try XCTUnwrap(document.dataRepresentation(options: [
                    PDFDocumentWriteOption.ownerPasswordOption: "pin-synthetic-owner",
                    PDFDocumentWriteOption.userPasswordOption: user,
                    PDFDocumentWriteOption.accessPermissionsOption: NSNumber(value: 0)]))
                let provider = try XCTUnwrap(CGDataProvider(data: protected as CFData))
                let independentlyParsed = try XCTUnwrap(CGPDFDocument(provider))
                XCTAssertTrue(independentlyParsed.isEncrypted)
                guard independentlyParsed.isEncrypted else { throw OperationError(code: .verificationFailed) }
                // No unlock, decrypted serialization or fabricated permissions.
                try Self.qualificationPinRefuses(protected, code: 8)
            }
        }
    }

    nonisolated private enum QualificationPinFault: Equatable, Sendable {
        case absent, name(String), nullName, stringName, indirectName, action, additionalAction
        case fsURI, externalPayload, filteredPayload, lengthMismatch, optionalContent, badAlias
        case hiddenAction, noRotate, noZoom, toggleNoView, outsideCrop, foreignParams
        case wrongFilespecType, filespecAction, unsafeFilename, wrongPayloadType, nullAP
        case duplicateOwnership, filespecCycle
    }
    nonisolated private static func qualificationPinMutant(_ bytes: Data, _ fault: QualificationPinFault) throws -> Data {
        try ReviewFixture.mutate(bytes) { _, objects, _ in
            let annotation = T035PDFReference(object: 11, generation: 0)
            let filespec = T035PDFReference(object: 17, generation: 0)
            let payload = T035PDFReference(object: 18, generation: 0)
            guard case .dictionary(var a)? = objects[annotation],
                  case .dictionary(var fs)? = objects[filespec],
                  case .stream(var stream, let raw)? = objects[payload] else { throw OperationError(code: .invalidPDF) }
            let key: (String) -> Data = { Data($0.utf8) }
            let name: (String) -> T035PDFValue = { .name(Data($0.utf8)) }
            let inertAction = T035PDFValue.dictionary([key("S"): name("Launch"), key("F"): .string(Data("never-open".utf8))])
            switch fault {
            case .absent: a.removeValue(forKey: key("Name"))
            case .name(let value): a[key("Name")] = name(value)
            case .nullName: a[key("Name")] = .null
            case .stringName: a[key("Name")] = .string(Data("PushPin".utf8))
            case .indirectName:
                let ref = T035PDFReference(object: 19, generation: 0)
                objects[ref] = name("PushPin"); a[key("Name")] = .reference(ref)
            case .action: a[key("A")] = inertAction
            case .additionalAction: a[key("AA")] = .dictionary([key("E"): inertAction])
            case .fsURI: fs[key("FS")] = name("URL")
            case .externalPayload: fs.removeValue(forKey: key("EF"))
            case .filteredPayload: stream[key("Filter")] = name("FlateDecode")
            case .lengthMismatch: stream[key("Params")] = .dictionary([key("Size"): .number("11")])
            case .optionalContent: a[key("OC")] = .dictionary([key("Type"): name("OCG")])
            case .badAlias: fs[key("EF")] = .dictionary([key("F"): .reference(payload), key("UF"): .reference(filespec)])
            case .hiddenAction: a[key("F")] = .number("2"); a[key("A")] = inertAction
            case .noRotate: a[key("F")] = .number("16")
            case .noZoom: a[key("F")] = .number("8")
            case .toggleNoView: a[key("F")] = .number("256")
            case .outsideCrop: a[key("Rect")] = .array([0, 0, 24, 24].map { .number(String($0)) })
            case .foreignParams: stream[key("Params")] = .dictionary([key("Size"): .number("10"), key("CheckSum"): .string(Data([0]))])
            case .wrongFilespecType: fs[key("Type")] = name("URL")
            case .filespecAction: fs[key("A")] = inertAction
            case .unsafeFilename: fs[key("UF")] = .string(Data("../never-open".utf8))
            case .wrongPayloadType: stream[key("Type")] = name("XObject")
            case .nullAP: a[key("AP")] = .null
            case .duplicateOwnership:
                let page = T035PDFReference(object: 3, generation: 0)
                guard case .dictionary(var p)? = objects[page] else { throw OperationError(code: .invalidPDF) }
                p[key("Annots")] = .array([.reference(annotation)]); objects[page] = .dictionary(p)
            case .filespecCycle: fs[key("EF")] = .dictionary([key("F"): .reference(filespec), key("UF"): .reference(filespec)])
            }
            objects[annotation] = .dictionary(a); objects[filespec] = .dictionary(fs)
            objects[payload] = .stream(stream, raw)
        }
    }
    nonisolated private static func qualificationPinRefuses(_ bytes: Data, code: Int, label: String = "encrypted") throws {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        do {
            _ = try LDUPdfNativeStage.readerDisplayOverlay(bytes, pageIndex: 1)
            XCTFail("Closed reader display profile admitted hostile input: " + label)
        } catch {
            let native = error as NSError
            XCTAssertEqual(native.domain, "LDUPdf.Stage", label); XCTAssertEqual(native.code, code, label)
        }
    }
    nonisolated private static func qualificationPinOverlay(_ bytes: Data) async throws -> Data {
        try await Task.detached {
            try NativeExecutionLane.queue.sync { try autoreleasepool {
                let prepared = try LDUPdfNativeStage.readerDisplayOverlay(bytes, pageIndex: 1)
                XCTAssertEqual((prepared["pageCount"] as? NSNumber)?.intValue, 2)
                return try XCTUnwrap(prepared["overlayPDF"] as? Data)
            } }
        }.value
    }
    nonisolated private static func qualificationPinGraph(_ bytes: Data) throws {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let syntax = try T035PDFSyntax(bytes), pages = try syntax.pageReferences()
        let annotations = try syntax.annotations(page: pages[1])
        XCTAssertEqual(annotations.count, 5)
        let a = try syntax.dictionary(annotations[4])
        XCTAssertNil(a[Data("AP".utf8)])
        XCTAssertEqual(a[Data("FS".utf8)], .reference(.init(object: 17, generation: 0)))
        if let name = a[Data("Name".utf8)] { XCTAssertEqual(name, .name(Data("PushPin".utf8))) }
        let fs = try syntax.dictionary(try XCTUnwrap(a[Data("FS".utf8)]))
        var filename = Data([0xfe, 0xff])
        for unit in qualificationAttachmentName.utf16 { filename.append(UInt8(unit >> 8)); filename.append(UInt8(truncatingIfNeeded: unit)) }
        XCTAssertEqual(fs[Data("F".utf8)], .string(filename)); XCTAssertEqual(fs[Data("UF".utf8)], .string(filename))
        let ef = try syntax.dictionary(try XCTUnwrap(fs[Data("EF".utf8)]))
        XCTAssertEqual(ef[Data("F".utf8)], .reference(.init(object: 18, generation: 0)))
        XCTAssertEqual(ef[Data("F".utf8)], ef[Data("UF".utf8)])
        guard case .stream(let dictionary, let raw) = try syntax.resolve(try XCTUnwrap(ef[Data("F".utf8)])) else {
            throw OperationError(code: .verificationFailed)
        }
        XCTAssertEqual(dictionary[Data("Type".utf8)], .name(Data("EmbeddedFile".utf8)))
        XCTAssertEqual(dictionary[Data("Length".utf8)], .number("10")); XCTAssertNil(dictionary[Data("Filter".utf8)])
        XCTAssertEqual(dictionary[Data("Params".utf8)], .dictionary([Data("Size".utf8): .number("10")]))
        XCTAssertEqual(raw, T035Fixture.payload) // Raw bounded bytes only; never decoded or executed.
    }
    nonisolated private static func qualificationPinDisplayProgram(_ bytes: Data) throws -> [String] {
        let syntax = try T035PDFSyntax(bytes), pages = try syntax.pageReferences()
        XCTAssertEqual(pages.count, 1)
        let page = try syntax.dictionary(.reference(pages[0]))
        for key in ["Annots", "FS", "A", "AA"] { XCTAssertNil(page[Data(key.utf8)]) }
        XCTAssertEqual(page[Data("MediaBox".utf8)], .array([0, 0, 300, 400].map { .number(String($0)) }))
        XCTAssertEqual(page[Data("CropBox".utf8)], .array([10, 20, 290, 380].map { .number(String($0)) }))
        XCTAssertEqual(page[Data("Rotate".utf8)], .number("90"))
        let resources = try syntax.dictionary(try XCTUnwrap(page[Data("Resources".utf8)]))
        XCTAssertEqual(Set(resources.keys), Set([Data("XObject".utf8)]))
        let forms = try syntax.dictionary(try XCTUnwrap(resources[Data("XObject".utf8)]))
        XCTAssertEqual(Set(forms.keys), Set((0..<4).map { Data("readerAP\($0)".utf8) }))
        guard case .stream(let dictionary, let raw) = try syntax.resolve(try XCTUnwrap(page[Data("Contents".utf8)])) else {
            throw OperationError(code: .verificationFailed)
        }
        // Decode only this generated display content, never the source payload.
        return qualificationPinTokens(try syntax.decodedStream(raw, dictionary: dictionary))
    }
    nonisolated private static func qualificationPinTokens(_ bytes: Data) -> [String] {
        String(decoding: bytes, as: UTF8.self).split(whereSeparator: { $0.isWhitespace }).map {
            if let number = Double($0) { return String(number) }; return String($0)
        }
    }
    nonisolated private static func qualificationPinPixels(_ bytes: Data) async throws -> Data {
        // Same existing native lane, independent public CG renderer. Only RGBA
        // values cross the queue; no PDFPage/CGContext escapes its owner.
        try await Task.detached {
            try NativeExecutionLane.queue.sync { try autoreleasepool {
                let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
                let document = try XCTUnwrap(CGPDFDocument(provider)), page = try XCTUnwrap(document.page(at: 1))
                XCTAssertFalse(document.isEncrypted); XCTAssertEqual(document.numberOfPages, 1)
                var pixels = Data(count: 360 * 280 * 4)
                try pixels.withUnsafeMutableBytes { storage in
                    let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: 360, height: 280,
                        bitsPerComponent: 8, bytesPerRow: 1440, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
                    let target = CGRect(x: 0, y: 0, width: 360, height: 280)
                    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(target); context.clip(to: target)
                    // Independently pinned crop [10 20 290 380], Rotate 90:
                    // visible point dimensions are exactly 360x280, no scaling.
                    XCTAssertEqual(page.getBoxRect(.cropBox), CGRect(x: 10, y: 20, width: 280, height: 360))
                    XCTAssertEqual(page.rotationAngle, 90)
                    context.concatenate(page.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: false))
                    context.drawPDFPage(page)
                }
                return pixels
            } }
        }.value
    }
    nonisolated private static func qualificationPinOracle(includeBase: Bool) -> Data {
        // Independently authored retained AP paint + literal marker geometry.
        // No FS, filename, annotation, payload or output-derived coordinates.
        let base = includeBase ? "BT /F1 14 Tf 40 190 Td (T039 anchor text) Tj ET\n0 0 0 rg 220 60 20 20 re f\n" : ""
        let program = base + "q 1 1 0 rg 40 180 100 20 re f Q\n" +
            "q 40 100 100 40 re W n 0 0 1 RG 2 w 40 100 m 80 120 l 140 100 l S 40 120 m 140 140 l S Q\n" +
            "q 0 1 1 rg 160 240 20 20 re f Q\nq 0 1 1 rg 190 240 20 20 re f Q\n" +
            "q 0 0 1 rg 83 123 18 18 re f 1 1 1 rg 89 126 6 12 re f Q\n"
        let bodies = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [10 20 290 380] /Rotate 90 /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
            "<< /Length \(program.utf8.count) >>\nstream\n" + program + "endstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
        var bytes = Data("%PDF-1.4\n".utf8), offsets = [0]
        for (i, body) in bodies.enumerated() { offsets.append(bytes.count); bytes.append(Data("\(i + 1) 0 obj\n\(body)\nendobj\n".utf8)) }
        let xref = bytes.count
        bytes.append(Data("xref\n0 6\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)); return bytes
    }
    nonisolated private static func qualificationPinStage() throws -> Data {
        // Exact actual authored stage CA7E53D7... from 22-19-17, embedded here
        // solely to keep the test independent of archive paths/target membership.
        let bytes = try XCTUnwrap(Data(base64Encoded: """
        JVBERi0xLjQKJb/3ov4KMSAwIG9iago8PCAvUGFnZXMgMiAwIFIgL1R5cGUgL0NhdGFsb2cgPj4KZW5kb2JqCjIgMCBvYmoKPDwg
        L0NvdW50IDIgL0tpZHMgWyAzIDAgUiA0IDAgUiBdIC9UeXBlIC9QYWdlcyA+PgplbmRvYmoKMyAwIG9iago8PCAvQ29udGVudHMg
        NSAwIFIgL01lZGlhQm94IFsgMCAwIDMwMCA0MDAgXSAvUGFyZW50IDIgMCBSIC9SZXNvdXJjZXMgPDwgL0ZvbnQgPDwgL0YxIDYg
        MCBSID4+ID4+IC9UeXBlIC9QYWdlID4+CmVuZG9iago0IDAgb2JqCjw8IC9Bbm5vdHMgWyA3IDAgUiA4IDAgUiA5IDAgUiAxMCAw
        IFIgMTEgMCBSIF0gL0NvbnRlbnRzIDEyIDAgUiAvQ3JvcEJveCBbIDEwIDIwIDI5MCAzODAgXSAvTWVkaWFCb3ggWyAwIDAgMzAw
        IDQwMCBdIC9QYXJlbnQgMiAwIFIgL1Jlc291cmNlcyA8PCAvRm9udCA8PCAvRjEgNiAwIFIgPj4gPj4gL1JvdGF0ZSA5MCAvVHlw
        ZSAvUGFnZSA+PgplbmRvYmoKNSAwIG9iago8PCAvTGVuZ3RoIDUxID4+CnN0cmVhbQpCVCAvRjEgMTQgVGYgMzAgMzMwIFRkIChU
        MDM5IHVudG91Y2hlZCBwYWdlKSBUaiBFVAplbmRzdHJlYW0KZW5kb2JqCjYgMCBvYmoKPDwgL0Jhc2VGb250IC9IZWx2ZXRpY2Eg
        L1N1YnR5cGUgL1R5cGUxIC9UeXBlIC9Gb250ID4+CmVuZG9iago3IDAgb2JqCjw8IC9BUCA8PCAvTiAxMyAwIFIgPj4gL0MgWyAx
        IDEgMCBdIC9Db250ZW50cyAocmV0YWluZWQgaGlnaGxpZ2h0KSAvQ3JlYXRpb25EYXRlIChEOjIwMjYxMTE1MDgwMDAwWikgL0Yg
        NCAvTSAoRDoyMDI2MTExNTA5MDAwMFopIC9OTSAobWFya3VwKSAvUCA0IDAgUiAvUXVhZFBvaW50cyBbIDQwIDIwMCAxNDAgMjAw
        IDQwIDE4MCAxNDAgMTgwIF0gL1JlY3QgWyA0MCAxODAgMTQwIDIwMCBdIC9TdWJ0eXBlIC9IaWdobGlnaHQgL1QgKFN5bnRoZXRp
        YyByZXZpZXdlcikgL1R5cGUgL0Fubm90ID4+CmVuZG9iago4IDAgb2JqCjw8IC9BUCA8PCAvTiAxNCAwIFIgPj4gL0JTIDw8IC9T
        IC9TIC9XIDIgPj4gL0MgWyAwIDAgMSBdIC9DcmVhdGlvbkRhdGUgKEQ6MjAyNjExMTUwODAwMDBaKSAvRiA0IC9JbmtMaXN0IFsg
        WyA0MCAxMDAgODAgMTIwIDE0MCAxMDAgXSBbIDQwIDEyMCAxNDAgMTQwIF0gXSAvTSAoRDoyMDI2MTExNTA5MDAwMFopIC9OTSAo
        aW5rKSAvUCA0IDAgUiAvUmVjdCBbIDQwIDEwMCAxNDAgMTQwIF0gL1N1YnR5cGUgL0luayAvVCAoU3ludGhldGljIHJldmlld2Vy
        KSAvVHlwZSAvQW5ub3QgPj4KZW5kb2JqCjkgMCBvYmoKPDwgL0FQIDw8IC9OIDE1IDAgUiA+PiAvQ29udGVudHMgKHJldGFpbmVk
        IHJvb3QpIC9DcmVhdGlvbkRhdGUgKEQ6MjAyNjExMTUwODAwMDBaKSAvRiA0IC9NIChEOjIwMjYxMTE1MDkwMDAwWikgL05NICh0
        aHJlYWQtcm9vdCkgL1AgNCAwIFIgL1JlY3QgWyAxNjAgMjQwIDE4MCAyNjAgXSAvU3VidHlwZSAvVGV4dCAvVCAoU3ludGhldGlj
        IHJldmlld2VyKSAvVHlwZSAvQW5ub3QgPj4KZW5kb2JqCjEwIDAgb2JqCjw8IC9BUCA8PCAvTiAxNiAwIFIgPj4gL0NvbnRlbnRz
        IChyZXRhaW5lZCByZXBseSkgL0NyZWF0aW9uRGF0ZSAoRDoyMDI2MTExNTA4MDAwMFopIC9GIDQgL0lSVCA5IDAgUiAvTSAoRDoy
        MDI2MTExNTA5MDAwMFopIC9OTSAodGhyZWFkLXJlcGx5KSAvUCA0IDAgUiAvUlQgL1IgL1JlY3QgWyAxOTAgMjQwIDIxMCAyNjAg
        XSAvU3VidHlwZSAvVGV4dCAvVCAoU3ludGhldGljIHJldmlld2VyKSAvVHlwZSAvQW5ub3QgPj4KZW5kb2JqCjExIDAgb2JqCjw8
        IC9GIDQgL0ZTIDE3IDAgUiAvTk0gKDIwQ0Q0ODU0LUFGNEEtNDZCOS1CNDA2LUQ5NUUzRThFQ0JBOCkgL05hbWUgL1B1c2hQaW4g
        L1AgNCAwIFIgL1JlY3QgWyA4MCAxMjAgMTA0IDE0NCBdIC9TdWJ0eXBlIC9GaWxlQXR0YWNobWVudCAvVHlwZSAvQW5ub3QgPj4K
        ZW5kb2JqCjEyIDAgb2JqCjw8IC9MZW5ndGggNzUgPj4Kc3RyZWFtCkJUIC9GMSAxNCBUZiA0MCAxOTAgVGQgKFQwMzkgYW5jaG9y
        IHRleHQpIFRqIEVUCjAgMCAwIHJnIDIyMCA2MCAyMCAyMCByZSBmCmVuZHN0cmVhbQplbmRvYmoKMTMgMCBvYmoKPDwgL0JCb3gg
        WyAwIDAgMTAwIDIwIF0gL0Zvcm1UeXBlIDEgL01hdHJpeCBbIDEgMCAwIDEgMCAwIF0gL1Jlc291cmNlcyA8PCA+PiAvU3VidHlw
        ZSAvRm9ybSAvVHlwZSAvWE9iamVjdCAvTGVuZ3RoIDI5ID4+CnN0cmVhbQpxCjEgMSAwIHJnCjAgMCAxMDAgMjAgcmUgZgpRCmVu
        ZHN0cmVhbQplbmRvYmoKMTQgMCBvYmoKPDwgL0JCb3ggWyAwIDAgMTAwIDQwIF0gL0Zvcm1UeXBlIDEgL01hdHJpeCBbIDEgMCAw
        IDEgMCAwIF0gL1Jlc291cmNlcyA8PCA+PiAvU3VidHlwZSAvRm9ybSAvVHlwZSAvWE9iamVjdCAvTGVuZ3RoIDU5ID4+CnN0cmVh
        bQpxCjAgMCAxIFJHCjIgdwowIDAgbSA0MCAyMCBsIDEwMCAwIGwgUwowIDIwIG0gMTAwIDQwIGwgUwpRCmVuZHN0cmVhbQplbmRv
        YmoKMTUgMCBvYmoKPDwgL0JCb3ggWyAwIDAgMjAgMjAgXSAvRm9ybVR5cGUgMSAvTWF0cml4IFsgMSAwIDAgMSAwIDAgXSAvUmVz
        b3VyY2VzIDw8ID4+IC9TdWJ0eXBlIC9Gb3JtIC9UeXBlIC9YT2JqZWN0IC9MZW5ndGggMjggPj4Kc3RyZWFtCnEKMCAxIDEgcmcK
        MCAwIDIwIDIwIHJlIGYKUQplbmRzdHJlYW0KZW5kb2JqCjE2IDAgb2JqCjw8IC9CQm94IFsgMCAwIDIwIDIwIF0gL0Zvcm1UeXBl
        IDEgL01hdHJpeCBbIDEgMCAwIDEgMCAwIF0gL1Jlc291cmNlcyA8PCA+PiAvU3VidHlwZSAvRm9ybSAvVHlwZSAvWE9iamVjdCAv
        TGVuZ3RoIDI4ID4+CnN0cmVhbQpxCjAgMSAxIHJnCjAgMCAyMCAyMCByZSBmClEKZW5kc3RyZWFtCmVuZG9iagoxNyAwIG9iago8
        PCAvRUYgPDwgL0YgMTggMCBSIC9VRiAxOCAwIFIgPj4gL0YgPGZlZmYwMDUyMDA2NTAzMDEwMDczMDA3NTAwNmQwMDY1MDMwMTAw
        MjA2NWU1NjcyYzhhOWUwMDJlMDA2MjAwNjkwMDZlPiAvVHlwZSAvRmlsZXNwZWMgL1VGIDxmZWZmMDA1MjAwNjUwMzAxMDA3MzAw
        NzUwMDZkMDA2NTAzMDEwMDIwNjVlNTY3MmM4YTllMDAyZTAwNjIwMDY5MDA2ZT4gPj4KZW5kb2JqCjE4IDAgb2JqCjw8IC9QYXJh
        bXMgPDwgL1NpemUgMTAgPj4gL1R5cGUgL0VtYmVkZGVkRmlsZSAvTGVuZ3RoIDEwID4+CnN0cmVhbQoAAQL/Cg0lUERGZW5kc3Ry
        ZWFtCmVuZG9iagp4cmVmCjAgMTkKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAwNjQgMDAw
        MDAgbiAKMDAwMDAwMDEyOSAwMDAwMCBuIAowMDAwMDAwMjU3IDAwMDAwIG4gCjAwMDAwMDA0NjggMDAwMDAgbiAKMDAwMDAwMDU2
        OCAwMDAwMCBuIAowMDAwMDAwNjM4IDAwMDAwIG4gCjAwMDAwMDA5MzUgMDAwMDAgbiAKMDAwMDAwMTIyNSAwMDAwMCBuIAowMDAw
        MDAxNDU5IDAwMDAwIG4gCjAwMDAwMDE3MTQgMDAwMDAgbiAKMDAwMDAwMTg4MiAwMDAwMCBuIAowMDAwMDAyMDA3IDAwMDAwIG4g
        CjAwMDAwMDIxOTAgMDAwMDAgbiAKMDAwMDAwMjQwMyAwMDAwMCBuIAowMDAwMDAyNTg0IDAwMDAwIG4gCjAwMDAwMDI3NjUgMDAw
        MDAgbiAKMDAwMDAwMjk4MyAwMDAwMCBuIAp0cmFpbGVyCjw8IC9Sb290IDEgMCBSIC9TaXplIDE5ID4+CnN0YXJ0eHJlZgozMDg2
        CiUlRU9GCg==
        """, options: .ignoreUnknownCharacters))
        let hash = qualificationHash(bytes)
        XCTAssertEqual(bytes.count, 3532)
        XCTAssertEqual(hash, "d101f1a294e0ba2837e77c18d9186575c85bb9b6e1d4f248f398bad00c45cce2")
        guard bytes.count == 3532, hash == "d101f1a294e0ba2837e77c18d9186575c85bb9b6e1d4f248f398bad00c45cce2" else {
            throw OperationError(code: .verificationFailed)
        }
        return bytes
    }
}
// BEGIN T041 authenticated read-only no-outline bootstrap qualification (SOURCE ONLY / UNRUN)
// All preceding bytes, all 37 selectors and their helpers are frozen unchanged.
@MainActor extension ReviewWorkerRoundTripTests {
    // Only the canonical operation-specific proof is linked into this unit target.
    // Whole BookmarkService behavior is qualified by the real worker selectors.
    private typealias ReaderBookmarkVerifier = ReaderAuthenticatedNoOutlineProof
    func testAuthenticatedNoOutlineInspectionPreservesCiphertextUserRoleAndGeometry() async throws {
        try await Self.bootstrapNative {
            let fixture = try Self.bootstrapFixture()
            try Self.bootstrapPositive(fixture)
            // PROOF UNIT: false means plaintext, never an admitted empty tree.
            // The unchanged normal-host/plaintext verifier selectors still apply.
            let plaintextProof = try ReaderBookmarkVerifier.validateAuthenticatedNoOutlinesIfEncrypted(
                fixture.plaintext, manifest: fixture.manifest, knownBookmarks: [],
                credential: EphemeralPDFCredential(password: "fixture-user"), safePoint: {})
            XCTAssertFalse(plaintextProof)
            // Plaintext admission is exercised by the unchanged real-worker
            // bootstrap and bookmark-verifier selectors, not this narrow unit.
        }
    }

    func testAuthenticatedNoOutlineMissingAndWrongCredentialsRefuseHonestly() async throws {
        let fixture = try await Self.bootstrapNative {
            let fixture = try Self.bootstrapFixture()
            let wrongCredential = try EphemeralPDFCredential(password: "fixture-wrong")
            try Self.bootstrapPositive(fixture)
            // PROOF UNIT: the production proof requires a supplied credential.
            XCTAssertThrowsError(try ReaderBookmarkVerifier.validateAuthenticatedNoOutlinesIfEncrypted(
                fixture.encrypted, manifest: fixture.manifest, knownBookmarks: [],
                credential: wrongCredential, safePoint: {})) {
                XCTAssertEqual(($0 as? OperationError)?.code, .authenticationFailed)
            }
            try Self.bootstrapPositive(fixture)
            return fixture
        }
        // Missing credentials exercise the normal worker's actual authentication
        // path, rather than inventing a nil-credential branch in the proof unit.
        let (root, service, original, originalBytes) = try await host()
        try await bootstrapWorkerPositive(fixture, root: root, client: service.client)
        let missing = try await bootstrapWorkerInspection(fixture, root: root, client: service.client, credential: nil)
        let missingReply = try missing.get()
        XCTAssertEqual(missingReply.error?.code, .passwordRequired)
        try await bootstrapWorkerPositive(fixture, root: root, client: service.client)
        let unchanged = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(unchanged, original)
        try await qualificationPrivateBytes(service, session: original, expected: originalBytes)
        try qualificationClean(root, service, source: originalBytes)
    }

    func testAuthenticatedNoOutlineRejectsSideMapsDuplicateIDsAndWrongPageCount() async throws {
        try await Self.bootstrapNative {
            let fixture = try Self.bootstrapFixture(), page = fixture.manifest.pageIDs[0]
            let bookmark = ReaderBookmark(id: UUID(), title: "Owned outline control", anchor: ReaderAnchor(pageID: page, point: nil))
            let cases: [(label: String, manifest: PageManifest, known: [ReaderBookmark], code: OperationErrorCode)] = [
                ("nonempty side map", fixture.manifest, [bookmark], .revisionConflict),
                ("duplicate bookmark IDs", fixture.manifest, [bookmark, bookmark], .revisionConflict),
                ("duplicate page IDs", PageManifest(pageIDs: [page, page]), [], .unsupportedContent),
                ("wrong page count", PageManifest(pageIDs: [page, PageID(rawValue: UUID())]), [], .revisionConflict),
                ("empty manifest", PageManifest(pageIDs: []), [], .resourceLimit)
            ]
            for control in cases {
                try Self.bootstrapPositive(fixture)
                XCTAssertThrowsError(try ReaderBookmarkVerifier.validateAuthenticatedNoOutlinesIfEncrypted(
                    fixture.encrypted, manifest: control.manifest, knownBookmarks: control.known, credential: EphemeralPDFCredential(password: "fixture-user"), safePoint: {})) {
                    XCTAssertEqual(($0 as? OperationError)?.code, control.code, control.label)
                }
                try Self.bootstrapPositive(fixture)
            }
        }
    }

    func testAuthenticatedNoOutlineRejectsActualNonemptyEncryptedOutlineTree() async throws {
        try await Self.bootstrapNative {
            let fixture = try Self.bootstrapFixture()
            try Self.bootstrapPositive(fixture)
            // Author a valid retained outline in the owned plaintext first:
            // this SDK drops a newly assigned in-memory outline on encryption.
            let withOutline = try ReviewFixture.mutate(fixture.plaintext) { syntax, objects, _ in
                func key(_ value: String) -> Data { Data(value.utf8) }
                guard case .reference(let catalogRef)? = syntax.trailer[key("Root")],
                      case .dictionary(var catalog)? = objects[catalogRef] else {
                    throw OperationError(code: .invalidPDF)
                }
                let page = try XCTUnwrap(try syntax.pageReferences().first)
                let root = T035PDFReference(object: (objects.keys.map(\.object).max() ?? 0) + 1, generation: 0)
                let leaf = T035PDFReference(object: root.object + 1, generation: 0)
                objects[root] = .dictionary([key("Type"): .name(key("Outlines")), key("Count"): .number("1"),
                    key("First"): .reference(leaf), key("Last"): .reference(leaf)])
                objects[leaf] = .dictionary([key("Title"): .string(key("Owned outline control")),
                    key("Parent"): .reference(root), key("Dest"): .array([.reference(page), .name(key("XYZ")),
                        .number("40"), .number("80"), .null])])
                catalog[key("Outlines")] = .reference(root); objects[catalogRef] = .dictionary(catalog)
            }
            let document = try XCTUnwrap(PDFDocument(data: withOutline))
            XCTAssertEqual(document.outlineRoot?.numberOfChildren, 1)
            let encrypted = try Self.bootstrapEncrypt(document)
            XCTAssertNotEqual(encrypted, fixture.encrypted)
            guard encrypted != fixture.encrypted else { throw OperationError(code: .verificationFailed) }
            // Actual encrypted root, authentication and nonempty PDFKit tree
            // are constructor preconditions, never part of XCTAssertThrowsError.
            try Self.bootstrapObserve(encrypted, expectedOutline: .dictionary, nativeChildren: 1)
            XCTAssertThrowsError(try ReaderBookmarkVerifier.validateAuthenticatedNoOutlinesIfEncrypted(
                encrypted, manifest: fixture.manifest, knownBookmarks: [], credential: EphemeralPDFCredential(password: "fixture-user"), safePoint: {})) {
                XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
            }
            try Self.bootstrapPositive(fixture)
        }
    }

    func testAuthenticatedNoOutlineRejectsConstructedExplicitNullCatalogEntry() async throws {
        try await bootstrapCatalogControl(.null)
    }
    func testAuthenticatedNoOutlineRejectsConstructedEmptyDictionaryCatalogEntry() async throws {
        try await bootstrapCatalogControl(.emptyDictionary)
    }
    func testAuthenticatedNoOutlineRejectsConstructedMalformedScalarCatalogEntry() async throws {
        try await bootstrapCatalogControl(.scalar)
    }
    func testAuthenticatedNoOutlineRejectsConstructedUnknownOutlineRootAuthority() async throws {
        try await bootstrapCatalogControl(.unknownRoot)
    }

    func testAuthenticatedNoOutlineCancellationAtAuthenticatedCaptureReturnsNoTree() async throws {
        try await Self.bootstrapNative {
            let fixture = try Self.bootstrapFixture()
            try Self.bootstrapPositive(fixture)
            var checkpoints = 0
            // PROOF UNIT: pre-capture, then the authenticated-capture safe point.
            // The removed adapter's entry checkpoint is not part of this proof.
            XCTAssertThrowsError(try ReaderBookmarkVerifier.validateAuthenticatedNoOutlinesIfEncrypted(
                fixture.encrypted, manifest: fixture.manifest, knownBookmarks: [], credential: EphemeralPDFCredential(password: "fixture-user"), safePoint: {
                    checkpoints += 1
                    if checkpoints == 2 { throw OperationError(code: .cancelled) }
                })) { XCTAssertEqual(($0 as? OperationError)?.code, .cancelled) }
            XCTAssertEqual(checkpoints, 2)
            try Self.bootstrapPositive(fixture)
        }
    }

    func testAuthenticatedNoOutlineSourceBindingsStillPrecedeOutlineAdmission() async throws {
        let (root, service, original, originalBytes) = try await host()
        let fixture = try await Self.bootstrapNative { try Self.bootstrapFixture() }
        let controls: [(fault: BootstrapBindingFault, code: OperationErrorCode)] = [
            (.wrongHash, .sourceChanged), (.staleRevision, .revisionConflict), (.changedBytes, .sourceChanged),
            (.wrongByteCount, .sourceChanged), (.wrongSession, .revisionConflict),
            (.wrongOperation, .revisionConflict), (.wrongResource, .sourceChanged), (.wrongPageCount, .verificationFailed)
        ]
        for control in controls {
            // Real positive on this exact ciphertext before EACH mutant; the
            // existing factory supplies actual owned, read-only source FDs.
            try await bootstrapWorkerPositive(fixture, root: root, client: service.client)
            // Construction/owned-FD failures propagate outside the error oracle.
            let outcome = try await bootstrapWorkerInspection(fixture, root: root, client: service.client,
                credential: EphemeralPDFCredential(password: "fixture-user"), fault: control.fault)
            let observed: OperationErrorCode?
            switch outcome {
            case .success(let reply):
                observed = reply.error?.code
                XCTAssertNil(reply.inspection); XCTAssertNil(reply.readerDescription); XCTAssertNil(reply.readerBookmarks)
                XCTAssertNil(reply.stage)
            case .failure(let error):
                let envelopeFaults: [BootstrapBindingFault] = [.staleRevision, .wrongSession, .wrongOperation]
                // Every valid-envelope FD/hash/count/page control must return a
                // real validated worker refusal, not a client/decoder exception.
                XCTAssertTrue(envelopeFaults.contains(control.fault), control.fault.rawValue)
                guard envelopeFaults.contains(control.fault) else { throw error }
                observed = error.code
            }
            XCTAssertEqual(observed, control.code, control.fault.rawValue)
            // All FD cleanup completes inside each call, including thrown
            // execute admission failures, before the next real positive.
            try await bootstrapWorkerPositive(fixture, root: root, client: service.client)
            let unchanged = try await service.snapshot(session: original.sessionID)
            XCTAssertEqual(unchanged, original)
            try await qualificationPrivateBytes(service, session: original, expected: originalBytes)
            try qualificationClean(root, service, source: originalBytes)
        }
    }

    func testActualAuthenticatedNoOutlineCredentialFailuresReturnNoStageAndLeaveHostUnchanged() async throws {
        let (root, service, original, originalBytes) = try await host()
        let fixture = try await Self.bootstrapNative { try Self.bootstrapFixture() }
        let cases: [(credential: EphemeralPDFCredential?, code: OperationErrorCode)] = [
            (nil, .passwordRequired), (try EphemeralPDFCredential(password: "fixture-wrong"), .authenticationFailed)
        ]
        for (index, control) in cases.enumerated() {
            let selected = root.appendingPathComponent("owned-auth-control-\(index).pdf")
            try fixture.encrypted.write(to: selected, options: .withoutOverwriting)
            let expected = control.code
            var observedReply = false
            service.client.alterNextFoundationReplyForQualification { data in
                let reply = try JSONDecoder().decode(FoundationStageReply.self, from: data)
                observedReply = true
                XCTAssertEqual(reply.error?.code, expected); XCTAssertNil(reply.stage)
                XCTAssertNil(reply.readerDescription); XCTAssertNil(reply.readerBookmarks)
                return data
            }
            var code: OperationErrorCode?
            do {
                _ = try await service.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead), credential: control.credential)
                XCTFail("Missing/wrong credential imported a protected session")
            } catch { code = (error as? OperationError)?.code }
            service.client.alterNextFoundationReplyForQualification { $0 }
            XCTAssertTrue(observedReply); XCTAssertEqual(code, control.code)
            XCTAssertEqual(try Data(contentsOf: selected), fixture.encrypted)
            let unchanged = try await service.snapshot(session: original.sessionID); XCTAssertEqual(unchanged, original)
            try await qualificationPrivateBytes(service, session: original, expected: originalBytes)
            try qualificationClean(root, service, source: originalBytes)
            let positive = try await service.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead),
                credential: EphemeralPDFCredential(password: "fixture-user"))
            XCTAssertEqual(positive.permissionSnapshot.authenticatedRole, .user)
            XCTAssertFalse(positive.permissionSnapshot.canAnnotate)
            try await qualificationPrivateBytes(service, session: positive, expected: fixture.encrypted)
            XCTAssertEqual(try Data(contentsOf: selected), fixture.encrypted)
            try qualificationClean(root, service, source: originalBytes)
        }
    }

    func testActualAuthenticatedNoOutlinePublicBootstrapAndDeniedReviewPreservePrivateRevision() async throws {
        let (root, service, original, originalBytes) = try await host()
        let fixture = try await Self.bootstrapNative { try Self.bootstrapFixture() }
        let selected = root.appendingPathComponent("owned-no-outline-protected.pdf")
        try fixture.encrypted.write(to: selected, options: .withoutOverwriting)
        service.client.alterNextFoundationReplyForQualification { data in
            let reply = try JSONDecoder().decode(FoundationStageReply.self, from: data)
            XCTAssertNil(reply.error); XCTAssertNil(reply.stage); XCTAssertEqual(reply.readerBookmarks, [])
            XCTAssertEqual(reply.inspection?.permissions.authenticatedRole, .user)
            XCTAssertEqual(reply.inspection?.permissions.canAnnotate, false)
            // Observation carries identifiers/flags only, never credentials.
            return data
        }
        let session = try await service.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead),
            credential: EphemeralPDFCredential(password: "fixture-user"))
        XCTAssertEqual(service.reviewBoundaryForQualification, .bootstrapPassed)
        XCTAssertEqual(session.permissionSnapshot.authenticatedRole, .user)
        XCTAssertTrue(session.permissionSnapshot.encrypted); XCTAssertFalse(session.permissionSnapshot.canAnnotate)
        XCTAssertFalse(session.permissionSnapshot.locked); XCTAssertEqual(session.revisions.count, 1)
        let revision = try XCTUnwrap(session.currentRevisionID)
        XCTAssertEqual(session.pageIDs.count, 1)
        try await qualificationPrivateBytes(service, session: session, expected: fixture.encrypted)
        var code: OperationErrorCode?
        do {
            _ = try await service.review(session: session.sessionID, revision: revision,
                command: .addInk(pageID: session.pageIDs[0], annotationID: UUID(),
                    strokes: [[.init(x: 40, y: 80), .init(x: 100, y: 120)]], width: 2,
                    color: .init(red: 1, green: 0, blue: 0, alpha: 1), author: "Owned control"), operationID: UUID())
            XCTFail("Denied actual user annotation permission committed")
        } catch { code = (error as? OperationError)?.code }
        XCTAssertEqual(code, .permissionDenied)
        let after = try await service.snapshot(session: session.sessionID)
        XCTAssertEqual(after, session)
        try await qualificationPrivateBytes(service, session: session, expected: fixture.encrypted)
        XCTAssertEqual(try Data(contentsOf: selected), fixture.encrypted)
        try qualificationClean(root, service, source: originalBytes)
        // Existing host policy refuses every protected render. Preserve it and
        // report this boundary independently of worker content-only rendering.
        code = nil
        do {
            _ = try await service.renderPage(session: session.sessionID, revision: revision,
                viewport: .init(pageID: session.pageIDs[0], pixelWidth: 360, pixelHeight: 280))
            XCTFail("Host protected-render guard was bypassed")
        } catch { code = (error as? OperationError)?.code }
        XCTAssertEqual(code, .unsupportedContent)
        let afterRender = try await service.snapshot(session: session.sessionID)
        XCTAssertEqual(afterRender, session)
        try await qualificationPrivateBytes(service, session: session, expected: fixture.encrypted)
        XCTAssertEqual(try Data(contentsOf: selected), fixture.encrypted)
        try qualificationClean(root, service, source: originalBytes)
        try await qualificationSubsequent(root, service, session: original, prior: originalBytes, original: originalBytes)
    }

    func testActualAuthenticatedNoOutlineWorkerContentOnlyFirstPageDoesNotWaiveHostOrAPPolicy() async throws {
        let (root, service, _, originalBytes) = try await host()
        let fixture = try await Self.bootstrapNative { try Self.bootstrapFixture() }
        let selected = root.appendingPathComponent("owned-content-only-protected.pdf")
        try fixture.encrypted.write(to: selected, options: .withoutOverwriting)
        let session = try await service.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead),
            credential: EphemeralPDFCredential(password: "fixture-user"))
        let revision = try XCTUnwrap(session.currentRevisionID), operation = UUID()
        let snapshot = try await service.store.openCommittedSnapshot(sessionID: session.sessionID, expectedBase: revision, operationID: operation)
        defer { try? snapshot.handle.close() }
        let workspace = service.workspaceURL
        let stage = try await Task.detached { try ReaderRevisionIO.create(root: workspace) }.value
        var ownsStage = true
        defer { if ownsStage { XCTAssertTrue(ReaderRevisionIO.cleanup(stage)) } }
        let viewport = ReaderRenderRequest(pageID: session.pageIDs[0], pixelWidth: 360, pixelHeight: 280)
        let request = OperationRequest(operationID: operation, sessionID: session.sessionID, expectedRevisionID: revision,
            command: .reader(command: .describe), idempotencyKey: UUID())
        var wire = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1, operation: request,
            sources: [snapshot.source], stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: stage.identity,
                byteLimit: Int64(viewport.byteCount))), manifest: snapshot.revision.pageManifest, phase: .readerRender)
        wire.readerRender = viewport; try wire.validate()
        // Existing public client, existing secret channel, real signed worker;
        // no host render approval, AP display, PDF stage or edited revision.
        let reply = try await service.client.execute(wire, credential: EphemeralPDFCredential(password: "fixture-user"),
            sources: [snapshot.handle], stages: [stage.handle])
        try reply.validate(for: wire); XCTAssertNil(reply.error)
        if let error = reply.error { throw error }
        let rendered = try XCTUnwrap(reply.readerRender), receipt = try XCTUnwrap(reply.stage)
        XCTAssertEqual(rendered.ordinal, 0); XCTAssertEqual(rendered.request, viewport)
        XCTAssertEqual(rendered.geometry, Self.bootstrapGeometry); XCTAssertNil(rendered.visibleText)
        XCTAssertFalse(rendered.workerOnMainThread)
        XCTAssertEqual(reply.inspection?.permissions, session.permissionSnapshot)
        let rgba = try FoundationStageHostIO.read(stage.handle, limit: Int64(viewport.byteCount))
        XCTAssertEqual(rgba.count, viewport.byteCount); XCTAssertEqual(receipt.byteCount, Int64(rgba.count))
        XCTAssertEqual(receipt.contentHash, Self.qualificationHash(rgba))
        XCTAssertFalse(rgba.starts(with: Data("%PDF-".utf8)))
        let oracle = try await Self.bootstrapNative { try Self.bootstrapPixels(fixture.plaintext) }
        XCTAssertEqual(rgba, oracle); XCTAssertNotEqual(rgba, Data(repeating: 255, count: rgba.count))
        try await qualificationPrivateBytes(service, session: session, expected: fixture.encrypted)
        let after = try await service.snapshot(session: session.sessionID); XCTAssertEqual(after, session)
        XCTAssertEqual(try Data(contentsOf: selected), fixture.encrypted)
        XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
        let cleaned = ReaderRevisionIO.cleanup(stage)
        ownsStage = false
        XCTAssertTrue(cleaned)
        // Cleanup owns the real handle; don't claim drain from a queued job.
        try qualificationClean(root, service, source: originalBytes)
    }

    private func bootstrapCatalogControl(_ fault: BootstrapOutlineFault) async throws {
        try await Self.bootstrapNative {
            let fixture = try Self.bootstrapFixture()
            try Self.bootstrapPositive(fixture)
            let plaintext = try ReviewFixture.mutate(fixture.plaintext) { syntax, objects, _ in
                guard case .reference(let ref)? = syntax.trailer[Data("Root".utf8)],
                      case .dictionary(var catalog)? = objects[ref] else { throw OperationError(code: .invalidPDF) }
                let value: T035PDFValue
                switch fault {
                case .null: value = .null
                case .emptyDictionary: value = .dictionary([:])
                case .scalar: value = .number("17")
                case .unknownRoot: value = .dictionary([Data("Type".utf8): .name(Data("UnknownOutlineAuthority".utf8))])
                }
                catalog[Data("Outlines".utf8)] = value; objects[ref] = .dictionary(catalog)
            }
            XCTAssertNotEqual(plaintext, fixture.plaintext)
            // Author the special catalog BEFORE public SDK encryption. If the
            // SDK drops it, this is UNCONSTRUCTED and fails at the precondition;
            // no password/parser error may count as outline-policy evidence.
            let document = try XCTUnwrap(PDFDocument(data: plaintext), "UNCONSTRUCTED: SDK could not open the owned catalog control")
            let encrypted: Data
            do { encrypted = try Self.bootstrapEncrypt(document) }
            catch { XCTFail("UNCONSTRUCTED: public SDK could not encrypt the owned catalog control"); throw error }
            XCTAssertNotEqual(encrypted, fixture.encrypted)
            guard encrypted != fixture.encrypted else { throw OperationError(code: .verificationFailed) }
            try Self.bootstrapObserve(encrypted, expectedOutline: fault.objectType, outlineFault: fault)
            XCTAssertThrowsError(try ReaderBookmarkVerifier.validateAuthenticatedNoOutlinesIfEncrypted(
                encrypted, manifest: fixture.manifest, knownBookmarks: [], credential: EphemeralPDFCredential(password: "fixture-user"), safePoint: {})) {
                XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
            }
            try Self.bootstrapPositive(fixture)
        }
    }

    nonisolated private enum BootstrapOutlineFault: Sendable {
        case null, emptyDictionary, scalar, unknownRoot
        var objectType: CGPDFObjectType {
            switch self {
            case .null: .null
            case .scalar: .integer
            case .emptyDictionary, .unknownRoot: .dictionary
            }
        }
    }
    nonisolated private struct BootstrapFixture: Sendable {
        let plaintext: Data
        let encrypted: Data
        let manifest: PageManifest
    }
    nonisolated private static var bootstrapGeometry: PageGeometry {
        PageGeometry(mediaBox: .init(x: 0, y: 0, width: 300, height: 400),
            cropBox: .init(x: 10, y: 20, width: 280, height: 360), rotationDegrees: 90)
    }
    nonisolated private static func bootstrapNative<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached { try NativeExecutionLane.queue.sync { try autoreleasepool { try body() } } }.value
    }
    nonisolated private static func bootstrapFixture() throws -> BootstrapFixture {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        // Independent owned content-only PDF, no annotation or saved-AP graph.
        let program = "0 0 0 rg 40 60 80 100 re f\n"
        let bodies = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [10 20 290 380] /Rotate 90 /Resources << >> /Contents 4 0 R >>",
            "<< /Length \(program.utf8.count) >>\nstream\n" + program + "endstream"]
        var plaintext = Data("%PDF-1.4\n".utf8), offsets = [0]
        for (index, body) in bodies.enumerated() {
            offsets.append(plaintext.count); plaintext.append(Data("\(index + 1) 0 obj\n\(body)\nendobj\n".utf8))
        }
        let xref = plaintext.count
        plaintext.append(Data("xref\n0 5\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { plaintext.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        plaintext.append(Data("trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        let document = try XCTUnwrap(PDFDocument(data: plaintext))
        XCTAssertEqual(document.pageCount, 1); XCTAssertNil(document.outlineRoot)
        let encrypted = try bootstrapEncrypt(document)
        try bootstrapObserve(encrypted, expectedOutline: nil)
        return BootstrapFixture(plaintext: plaintext, encrypted: encrypted, manifest: PageManifest(pageIDs: [PageID(rawValue: UUID())]))
    }
    nonisolated private static func bootstrapEncrypt(_ document: PDFDocument) throws -> Data {
        try XCTUnwrap(document.dataRepresentation(options: [
            PDFDocumentWriteOption.ownerPasswordOption: "fixture-owner",
            PDFDocumentWriteOption.userPasswordOption: "fixture-user",
            PDFDocumentWriteOption.accessPermissionsOption: NSNumber(value: 16)]))
    }
    nonisolated private static func bootstrapObserve(_ bytes: Data, expectedOutline: CGPDFObjectType?,
        nativeChildren: Int? = nil, outlineFault: BootstrapOutlineFault? = nil) throws {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertTrue(document.isEncrypted); XCTAssertTrue(document.isLocked)
        guard document.isEncrypted, document.isLocked, document.unlock(withPassword: "fixture-user"), !document.isLocked else {
            throw OperationError(code: .verificationFailed)
        }
        XCTAssertEqual(document.permissionsStatus, .user); XCTAssertFalse(document.allowsCommenting)
        guard document.permissionsStatus == .user, !document.allowsCommenting else { throw OperationError(code: .verificationFailed) }
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), native = try XCTUnwrap(CGPDFDocument(provider))
        guard native.isEncrypted, "fixture-user".withCString({ native.unlockWithPassword($0) }), native.isUnlocked,
              native.numberOfPages == 1, let catalog = native.catalog, let page = native.page(at: 1) else {
            throw OperationError(code: .verificationFailed)
        }
        var object: CGPDFObjectRef?
        let present = CGPDFDictionaryGetObject(catalog, "Outlines", &object)
        XCTAssertEqual(present, expectedOutline != nil, "UNCONSTRUCTED if public SDK discarded the requested catalog entry")
        guard present == (expectedOutline != nil) else { throw OperationError(code: .verificationFailed) }
        if let expectedOutline {
            let actual = CGPDFObjectGetType(try XCTUnwrap(object))
            XCTAssertEqual(actual, expectedOutline, "UNCONSTRUCTED if public SDK changed the requested catalog type")
            guard actual == expectedOutline else { throw OperationError(code: .verificationFailed) }
        } else { XCTAssertNil(document.outlineRoot) }
        if let outlineFault {
            let constructed: Bool
            switch outlineFault {
            case .null: constructed = object.map { CGPDFObjectGetType($0) == .null } == true
            case .scalar:
                var number: CGPDFInteger = 0
                constructed = CGPDFDictionaryGetInteger(catalog, "Outlines", &number) && number == 17
            case .emptyDictionary:
                var dictionary: CGPDFDictionaryRef?
                constructed = CGPDFDictionaryGetDictionary(catalog, "Outlines", &dictionary) &&
                    dictionary.map { CGPDFDictionaryGetCount($0) == 0 } == true
            case .unknownRoot:
                var dictionary: CGPDFDictionaryRef?, type: UnsafePointer<CChar>?
                if CGPDFDictionaryGetDictionary(catalog, "Outlines", &dictionary), let dictionary {
                    constructed = CGPDFDictionaryGetCount(dictionary) == 1 && CGPDFDictionaryGetName(dictionary, "Type", &type) &&
                        type.map { String(cString: $0) == "UnknownOutlineAuthority" } == true
                } else { constructed = false }
            }
            XCTAssertTrue(constructed, "UNCONSTRUCTED: SDK did not preserve this owned hostile catalog representation")
            guard constructed else { throw OperationError(code: .verificationFailed) }
        }
        if let nativeChildren {
            XCTAssertEqual(document.outlineRoot?.numberOfChildren, nativeChildren)
            guard document.outlineRoot?.numberOfChildren == nativeChildren else { throw OperationError(code: .verificationFailed) }
        }
        XCTAssertEqual(page.getBoxRect(.mediaBox), CGRect(x: 0, y: 0, width: 300, height: 400))
        XCTAssertEqual(page.getBoxRect(.cropBox), CGRect(x: 10, y: 20, width: 280, height: 360))
        XCTAssertEqual(page.rotationAngle, 90)
    }
    nonisolated private static func bootstrapPositive(_ fixture: BootstrapFixture) throws {
        let before = fixture.encrypted, hash = qualificationHash(before)
        try bootstrapObserve(before, expectedOutline: nil)
        // PROOF UNIT, not a BookmarkService product: encrypted admission must
        // return true. Only the normal-worker selectors assert an empty tree.
        let admitted = try ReaderBookmarkVerifier.validateAuthenticatedNoOutlinesIfEncrypted(
            before, manifest: fixture.manifest, knownBookmarks: [],
            credential: EphemeralPDFCredential(password: "fixture-user"), safePoint: {})
        XCTAssertTrue(admitted)
        guard admitted else { throw OperationError(code: .verificationFailed) }
        try bootstrapObserve(fixture.encrypted, expectedOutline: nil)
        XCTAssertEqual(fixture.encrypted, before)
        XCTAssertEqual(qualificationHash(fixture.encrypted), hash)
    }

    nonisolated private enum BootstrapBindingFault: String, Sendable {
        case none, wrongHash, staleRevision, changedBytes, wrongByteCount
        case wrongSession, wrongOperation, wrongResource, wrongPageCount
    }

    /// Request mutation only; all source metadata starts at the existing real
    /// ingress factory. No byte/binding admission or fabricated reply lives here.
    nonisolated private static func bootstrapRequest(_ ingress: ReaderImportIO.Ingress,
        manifest: PageManifest, fault: BootstrapBindingFault) -> FoundationStageRequest {
        let transport = ingress.transport, source = transport.sources[0]
        let hash = fault == .wrongHash ? String(repeating: "0", count: 64) : source.revision.contentHash
        var resource = source.identity.resourceIdentifier
        if fault == .wrongResource { resource[0] ^= 1 }
        let mutant = WorkerSourceDescriptor(
            operationID: fault == .wrongOperation ? UUID() : source.operationID,
            sessionID: fault == .wrongSession ? SessionID(rawValue: UUID()) : source.sessionID,
            revision: RevisionBinding(revisionID: fault == .staleRevision ? RevisionID(rawValue: UUID()) : source.revision.revisionID,
                contentHash: hash),
            identity: SourceIdentity(resourceIdentifier: resource, contentHash: hash),
            byteCount: source.byteCount + (fault == .wrongByteCount ? 1 : 0))
        let pages = fault == .wrongPageCount ? PageManifest(pageIDs: manifest.pageIDs + [PageID(rawValue: UUID())]) : manifest
        return FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: transport.schemaVersion,
            operation: transport.operation, sources: [mutant], stage: transport.stage), manifest: pages, phase: .readerInspect)
    }

    /// Actual normal-worker read-only inspection; one existing client owner and
    /// ReaderImportIO factory, with no stage FD or new native owner/framework.
    private func bootstrapWorkerInspection(_ fixture: BootstrapFixture, root: URL, client: DocumentWorkerClient,
        credential: EphemeralPDFCredential?, fault: BootstrapBindingFault = .none) async throws -> Result<FoundationStageReply, OperationError> {
        let operation = OperationRequest(operationID: UUID(), sessionID: SessionID(rawValue: UUID()),
            expectedRevisionID: RevisionID(rawValue: UUID()), command: .reader(command: .describe), idempotencyKey: UUID())
        let ingress = try await Task.detached { try ReaderImportIO.prepare(fixture.encrypted, root: root, request: operation) }.value
        var currentBytes = fixture.encrypted
        defer {
            do {
                let readback = try FoundationStageHostIO.read(ingress.handle, limit: Int64(currentBytes.count))
                XCTAssertEqual(readback, currentBytes)
                XCTAssertEqual(Self.qualificationHash(readback), Self.qualificationHash(currentBytes))
            } catch { XCTFail("Owned readerInspect source readback failed") }
            XCTAssertTrue(ReaderImportIO.cleanup(ingress))
            XCTAssertFalse(FileManager.default.fileExists(atPath: ingress.url.path))
            XCTAssertTrue(client.foundationDrained)
        }
        let wire = Self.bootstrapRequest(ingress, manifest: fixture.manifest, fault: fault)
        if fault == .changedBytes {
            currentBytes.append(10)
            let changed = currentBytes
            try await Self.bootstrapNative { try Self.bootstrapObserve(changed, expectedOutline: nil) }
            XCTAssertNotEqual(currentBytes, fixture.encrypted)
            // Mutate only this owned input inode AFTER capturing its descriptor;
            // actual size/hash gates must reject it, before outline admission.
            do {
                let writer = try FileHandle(forWritingTo: ingress.url)
                defer { XCTAssertNoThrow(try writer.close()) }
                _ = try writer.seekToEnd()
                try writer.write(contentsOf: Data([10]))
            }
        }
        // Inconsistent operation/SID/revision mutants are rejected by execute's
        // real production envelope gate. The valid-wire hash/count/resource/
        // changed-byte/page-count controls travel to the actual signed worker.
        let reply: FoundationStageReply
        do { reply = try await client.execute(wire, credential: credential, sources: [ingress.handle], stages: []) }
        catch let error as OperationError { return .failure(error) }
        try reply.validate(for: wire)
        XCTAssertNil(reply.stage); XCTAssertNil(reply.readerRender); XCTAssertNil(reply.readerQuery)
        XCTAssertEqual(reply.cleanup?.received, 1); XCTAssertEqual(reply.cleanup?.closed, 1)
        if reply.error != nil {
            XCTAssertNil(reply.inspection); XCTAssertNil(reply.readerDescription); XCTAssertNil(reply.readerBookmarks)
        }
        return .success(reply)
    }

    private func bootstrapWorkerPositive(_ fixture: BootstrapFixture, root: URL, client: DocumentWorkerClient) async throws {
        let outcome = try await bootstrapWorkerInspection(fixture, root: root, client: client,
            credential: EphemeralPDFCredential(password: "fixture-user"))
        let reply = try outcome.get()
        XCTAssertNil(reply.error)
        if let error = reply.error { throw error }
        let inspection = try XCTUnwrap(reply.inspection), description = try XCTUnwrap(reply.readerDescription)
        let bookmarks: [ReaderBookmark] = try XCTUnwrap(reply.readerBookmarks)
        let emptyBookmarks: [ReaderBookmark] = []
        XCTAssertEqual(bookmarks, emptyBookmarks)
        XCTAssertEqual(inspection.permissions.authenticatedRole, .user)
        XCTAssertTrue(inspection.permissions.encrypted); XCTAssertFalse(inspection.permissions.locked)
        XCTAssertFalse(inspection.permissions.canAnnotate)
        XCTAssertEqual(description.manifest, fixture.manifest); XCTAssertEqual(description.geometry, [Self.bootstrapGeometry])
        try await Self.bootstrapNative { try Self.bootstrapPositive(fixture) }
    }

    nonisolated private static func bootstrapPixels(_ plaintext: Data) throws -> Data {
        let native = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: plaintext as CFData))))
        let page = try XCTUnwrap(native.page(at: 1)), target = CGRect(x: 0, y: 0, width: 360, height: 280)
        var pixels = Data(count: 360 * 280 * 4)
        try pixels.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: 360, height: 280, bitsPerComponent: 8,
                bytesPerRow: 1440, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(target); context.clip(to: target)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: false))
            context.drawPDFPage(page)
        }
        return pixels
    }
}
// END T041 authenticated read-only no-outline bootstrap qualification

// BEGIN finish practical XPC qualification append (SOURCE PREPARED / NATIVE UNRUN)
// The complete preceding WT50 source is an immutable prefix. These scenarios
// call the ordinary host scheduler and signed worker; native audits below read
// only actual committed Products and never manufacture a worker result.
@MainActor extension ReviewWorkerRoundTripTests {
    func testFinishXPCPracticalTypedThenWrappedTextBoxHistoryAndNewCopy() async throws {
        let (root, service, original, source) = try await host()
        let typedID = UUID(), typedOp = UUID(), text = "Laurent Dubertrand"
        let typedBox = PDFRect(x: 40, y: 150, width: 200, height: 70)
        let mark = ReviewVisualMark.typed(text: text, fontName: "Helvetica")
        let first = try await finishXPCApply(root, service, before: original, source: source, original: source,
            command: .placeVisualSignature(pageID: original.pageIDs[1], annotationID: typedID, bounds: typedBox, mark: mark),
            id: typedID, operation: typedOp)
        XCTAssertEqual(first.0.visualSignature, try VisualSignatureValue(mark: mark))
        try await Self.qualificationNative {
            try Self.finishXPCTextOutput(source: source, output: first.1, id: typedID, index: 4,
                box: typedBox, text: text, nativeText: text, expectedCount: 5)
        }

        // Obtain the second base from the actual store. The observed worker
        // input below must hash the first private Product, not selected.pdf.
        let current = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(current, first.0.session)
        let paragraph = "A short note with a second line and full text"
        let wrappedBox = PDFRect(x: 55, y: 170, width: 136, height: 90), wrappedID = UUID(), wrappedOp = UUID()
        XCTAssertNotEqual(wrappedOp, typedOp); XCTAssertNotEqual(wrappedID, typedID)
        let second = try await finishXPCApply(root, service, before: current, source: first.1, original: source,
            command: .addComment(pageID: current.pageIDs[1], annotationID: wrappedID, subtype: .textBox,
                bounds: wrappedBox, contents: paragraph, author: "Reviewer", calloutPoints: nil),
            id: wrappedID, operation: wrappedOp)
        XCTAssertNil(second.0.visualSignature)
        try await Self.qualificationNative {
            // This measured request/layout omits only source ASCII-space19 in
            // native extraction. Stored Contents and the worker's mandatory
            // complete glyph/AP proof still cover the full paragraph.
            try Self.finishXPCTextOutput(source: first.1, output: second.1, id: wrappedID, index: 5,
                box: wrappedBox, text: paragraph, nativeText: "A short note with asecond line and full text", expectedCount: 6)
            try Self.finishXPCTextOutput(source: source, output: second.1, id: typedID, index: 4,
                box: typedBox, text: text, nativeText: text, expectedCount: 6)
        }
        try await finishXPCHistoryAndNewCopy(root, service, before: current, after: second.0.session,
            prior: first.1, output: second.1, original: source, name: "practical-typed-wrapped-new-copy.pdf")
    }

    func testFinishXPCPracticalVerticalLineRectangleAndExact25BlueInk() async throws {
        let (root, service, original, source) = try await host()
        let red = PDFColorValue(red: 1, green: 0, blue: 0, alpha: 1)
        let lineID = UUID(), linePoints = [PDFPoint(x: 65, y: 85), .init(x: 65, y: 165)]
        let line = try await finishXPCApply(root, service, before: original, source: source, original: source,
            command: .addShape(pageID: original.pageIDs[1], annotationID: lineID, kind: .line,
                points: linePoints, color: red, width: 2), id: lineID, operation: UUID())
        try await Self.qualificationNative {
            _ = try Self.qualificationAnnotation(line.1, id: lineID, type: "Line",
                bounds: CGRect(x: 63, y: 83, width: 4, height: 84))
            try Self.finishXPCShapeDictionary(line.1, id: lineID, line: [65, 85, 65, 165])
            _ = try Self.qualificationAppearancePixels(line.1, id: lineID)
        }
        let rectangleID = UUID(), current = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(current, line.0.session)
        let rectangle = try await finishXPCApply(root, service, before: current, source: line.1, original: source,
            command: .addShape(pageID: current.pageIDs[1], annotationID: rectangleID, kind: .rectangle,
                points: [.init(x: 40, y: 55), .init(x: 155, y: 55), .init(x: 155, y: 105)], color: red, width: 2),
            id: rectangleID, operation: UUID())
        try await Self.qualificationNative {
            _ = try Self.qualificationAnnotation(rectangle.1, id: rectangleID, type: "Square",
                bounds: CGRect(x: 38, y: 53, width: 119, height: 54), expectedCount: 6)
            try Self.finishXPCShapeDictionary(rectangle.1, id: rectangleID, line: nil)
            _ = try Self.qualificationAppearancePixels(rectangle.1, id: rectangleID)
        }
        let inkID = UUID(), inkBase = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(inkBase, rectangle.0.session)
        let curve: [PDFPoint] = (0..<25).map { i in
            PDFPoint(x: 40 + Double(i) * 5, y: 82 + Double(i * i) / 32)
        }
        let ink = try await finishXPCApply(root, service, before: inkBase, source: rectangle.1, original: source,
            command: .addInk(pageID: inkBase.pageIDs[1], annotationID: inkID, strokes: [curve], width: 2,
                color: .init(red: 0, green: 0, blue: 1, alpha: 1), author: "Phase A blue ink author"),
            id: inkID, operation: UUID())
        try await Self.qualificationNative {
            try Self.finishXPCInkOutput(source: rectangle.1, output: ink.1, id: inkID,
                box: .init(x: 38, y: 80, width: 124, height: 22), strokes: [curve], width: 2,
                color: .init(red: 0, green: 0, blue: 1, alpha: 1), expectedCount: 7)
        }
        try await finishXPCHistoryAndNewCopy(root, service, before: inkBase, after: ink.0.session,
            prior: rectangle.1, output: ink.1, original: source, name: "practical-geometry-ink-new-copy.pdf")
    }

    func testFinishXPCPracticalExplicitStyleInkPartialAndAllEraseCurrentRevision() async throws {
        let (root, service, original, source) = try await host()
        let id = UUID(), strokes: [[PDFPoint]] = [
            [.init(x: 40, y: 100), .init(x: 160, y: 100)],
            [.init(x: 40, y: 140), .init(x: 160, y: 140)]
        ]
        let added = try await finishXPCApply(root, service, before: original, source: source, original: source,
            command: .addInk(pageID: original.pageIDs[1], annotationID: id, strokes: strokes, width: 2,
                color: .init(red: 1, green: 0, blue: 0, alpha: 1), author: "Eraser fixture"), id: id, operation: UUID())
        let current = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(current, added.0.session)
        let path = [PDFPoint(x: 100, y: 90), .init(x: 100, y: 110)]
        let partial = try await finishXPCApply(root, service, before: current, source: added.1, original: source,
            command: .eraseInk(pageID: current.pageIDs[1], annotationIDs: [id], path: path, radius: 1),
            id: id, operation: UUID(), change: .change)
        try await Self.qualificationNative {
            try ReviewConservation.verifyInkErase(source: added.1, candidate: partial.1,
                pageIndex: 1, annotationIndices: [4], path: path, radius: 1)
            let doc = try XCTUnwrap(PDFDocument(data: partial.1)), a = try XCTUnwrap(doc.page(at: 1)?.annotations.last)
            XCTAssertEqual(a.paths?.count, 1)
            let syntax = try T035PDFSyntax(partial.1), pages = try syntax.pageReferences()
            let item = try syntax.dictionary(try syntax.annotations(page: pages[1])[4])
            try Self.finishXPCStoredStrokes(syntax, item: item, strokes: [strokes[1]])
        }
        let remaining = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(remaining, partial.0.session)
        let allPath = [PDFPoint(x: 100, y: 130), .init(x: 100, y: 150)]
        let removed = try await finishXPCApply(root, service, before: remaining, source: partial.1, original: source,
            command: .eraseInk(pageID: remaining.pageIDs[1], annotationIDs: [id], path: allPath, radius: 1),
            id: id, operation: UUID(), change: .remove)
        try await Self.qualificationNative {
            try ReviewConservation.verifyInkErase(source: partial.1, candidate: removed.1,
                pageIndex: 1, annotationIndices: [4], path: allPath, radius: 1)
            let doc = try XCTUnwrap(PDFDocument(data: removed.1)); XCTAssertEqual(doc.page(at: 1)?.annotations.count, 4)
            try Self.qualificationNoCertificateFields(source, removed.1)
        }
        try await finishXPCHistoryAndNewCopy(root, service, before: remaining, after: removed.0.session,
            prior: partial.1, output: removed.1, original: source, name: "practical-explicit-eraser-new-copy.pdf")
    }

    func testFinishXPCPracticalReusableThreeStrokeValueDifferentSelectedFiles() async throws {
        let (root, service, original, source) = try await host()
        let intrinsic: [[PDFPoint]] = (0..<3).map { row in
            (0..<4).map { column in PDFPoint(x: Double(column) * 3, y: Double(row) * 5 + Double(column % 2)) }
        }
        let value = try VisualSignatureValue(mark: .drawn(strokes: intrinsic))
        let firstBox = PDFRect(x: 40, y: 150, width: 200, height: 70)
        let secondBox = PDFRect(x: 60, y: 180, width: 136, height: 70)
        // Both exact representable placements were qualified independently at
        // component level. The same intrinsic value, not a page-coordinate
        // reconstruction, is passed through the real host in both sessions.
        let firstStrokes = try value.placedStrokes(in: firstBox), secondStrokes = try value.placedStrokes(in: secondBox)
        XCTAssertEqual(firstStrokes.count, 3); XCTAssertEqual(firstStrokes.flatMap { $0 }.count, 12)
        XCTAssertNotEqual(firstStrokes, secondStrokes)
        let id = UUID(), operation = UUID()
        let first = try await finishXPCApply(root, service, before: original, source: source, original: source,
            command: .placeVisualSignature(pageID: original.pageIDs[1], annotationID: id, bounds: firstBox, mark: value.mark),
            id: id, operation: operation)
        XCTAssertEqual(first.0.visualSignature, value)
        try await Self.qualificationNative {
            try Self.finishXPCInkOutput(source: source, output: first.1, id: id, box: firstBox,
                strokes: firstStrokes, width: 1, color: .init(red: 0, green: 0, blue: 0, alpha: 1), expectedCount: 5)
        }
        let same = try await service.open(.init(id: UUID(), selectedURL: root.appendingPathComponent("original.pdf"), role: .sourceRead))
        XCTAssertEqual(same.sessionID, original.sessionID); XCTAssertEqual(same.currentRevisionID, first.0.session.currentRevisionID)
        let selected = root.appendingPathComponent("practical-reuse-selected.pdf")
        try source.write(to: selected, options: .withoutOverwriting)
        let a = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("original.pdf").path)
        let b = try FileManager.default.attributesOfItem(atPath: selected.path)
        XCTAssertEqual(try XCTUnwrap(a[.systemNumber] as? NSNumber), try XCTUnwrap(b[.systemNumber] as? NSNumber))
        XCTAssertNotEqual(try XCTUnwrap(a[.systemFileNumber] as? NSNumber), try XCTUnwrap(b[.systemFileNumber] as? NSNumber))
        let fresh = try await service.open(.init(id: UUID(), selectedURL: selected, role: .sourceRead))
        XCTAssertNotEqual(fresh.sessionID, original.sessionID)
        let oldIdentity = try XCTUnwrap(original.sourceIdentity), newIdentity = try XCTUnwrap(fresh.sourceIdentity)
        XCTAssertNotEqual(oldIdentity.resourceIdentifier, newIdentity.resourceIdentifier)
        XCTAssertEqual(newIdentity.contentHash, oldIdentity.contentHash); XCTAssertEqual(newIdentity.contentHash, Self.qualificationHash(source))
        XCTAssertEqual(fresh.revisions.count, 1); XCTAssertFalse(fresh.dirty)
        try await qualificationPrivateBytes(service, session: fresh, expected: source)
        let secondID = UUID(), secondOp = UUID(), reusable = try XCTUnwrap(first.0.visualSignature)
        XCTAssertNotEqual(id, secondID); XCTAssertNotEqual(operation, secondOp)
        XCTAssertEqual(reusable, value); XCTAssertEqual(try reusable.placedStrokes(in: secondBox), secondStrokes)
        let second = try await finishXPCApply(root, service, before: fresh, source: source, original: source,
            command: .placeVisualSignature(pageID: fresh.pageIDs[1], annotationID: secondID, bounds: secondBox, mark: reusable.mark),
            id: secondID, operation: secondOp)
        XCTAssertEqual(second.0.visualSignature, value)
        try await Self.qualificationNative {
            try Self.finishXPCInkOutput(source: source, output: second.1, id: secondID, box: secondBox,
                strokes: secondStrokes, width: 1, color: .init(red: 0, green: 0, blue: 0, alpha: 1), expectedCount: 5)
        }
        XCTAssertEqual(try Data(contentsOf: selected), source)
        let untouchedFirstSession = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(untouchedFirstSession, first.0.session)
        try await qualificationPrivateBytes(service, session: untouchedFirstSession, expected: first.1)
        try await finishXPCHistoryAndNewCopy(root, service, before: fresh, after: second.0.session,
            prior: source, output: second.1, original: source, name: "practical-reusable-drawn-new-copy.pdf")
        XCTAssertEqual(try Data(contentsOf: selected), source)
    }

    /// Observes one genuine editing reply through the pre-existing identity
    /// callback. No JSON/receipt is changed, and no success is synthesized.
    private func finishXPCApply(_ root: URL, _ service: ReaderDocumentService, before: DocumentSession,
        source: Data, original: Data, command: ReviewCommand, id: UUID, operation: UUID,
        change: T035Conservation.Change = .add) async throws -> (ReviewCommitResult, Data) {
        let actualBefore = try await service.snapshot(session: before.sessionID)
        XCTAssertEqual(actualBefore, before)
        try await qualificationPrivateBytes(service, session: actualBefore, expected: source)
        let base = try XCTUnwrap(actualBefore.currentRevisionID)
        var observedReceipt: WorkerStageReceipt?, observedStage: UUID?
        let result = try await qualificationReview(root, service, actualBefore, source: source, command: command, operation: operation,
            replyAction: { data, reply in
                XCTAssertEqual(reply.operationID, operation); XCTAssertEqual(reply.sessionID, actualBefore.sessionID)
                XCTAssertEqual(reply.revision.revisionID, base)
                XCTAssertEqual(reply.revision.contentHash, Self.qualificationHash(source))
                XCTAssertNil(reply.error)
                let receipt = try XCTUnwrap(reply.stage), cleanup = try XCTUnwrap(reply.cleanup)
                XCTAssertEqual(cleanup.operationID, operation); XCTAssertEqual(cleanup.stageID, reply.stageID)
                XCTAssertEqual(cleanup.received, 2); XCTAssertEqual(cleanup.closed, cleanup.received)
                XCTAssertGreaterThan(receipt.byteCount, 0)
                observedReceipt = receipt; observedStage = reply.stageID
                return data
            })
        let receipt = try XCTUnwrap(observedReceipt), stageID = try XCTUnwrap(observedStage)
        let revision = try XCTUnwrap(result.session.currentRevisionID)
        XCTAssertNotEqual(revision, base); XCTAssertEqual(result.session.sessionID, before.sessionID)
        XCTAssertEqual(result.session.sourceIdentity, before.sourceIdentity)
        XCTAssertEqual(result.annotationID, id); XCTAssertEqual(result.delta.baseRevisionID, base)
        XCTAssertEqual(result.delta.newRevisionID, revision); XCTAssertEqual(result.delta.undoRevisionID, base)
        XCTAssertEqual(result.delta.affectedPageIDs, [before.pageIDs[1]]); XCTAssertEqual(result.delta.affectedResourceIDs, [])
        XCTAssertEqual(result.session.pageIDs, before.pageIDs); XCTAssertTrue(result.session.dirty)
        XCTAssertEqual(result.session.revisions.count, before.revisions.count + 1)
        XCTAssertEqual(result.session.revisions.filter { $0.triggeringOperationID == operation }.count, 1)
        let stored = try XCTUnwrap(result.session.revisions.first { $0.revisionID == revision })
        XCTAssertEqual(stored.parentRevisionID, base); XCTAssertEqual(stored.triggeringOperationID, operation)
        XCTAssertEqual(stored.verificationState, .verified)
        let actualAfter = try await service.snapshot(session: before.sessionID)
        XCTAssertEqual(actualAfter, result.session)
        let view = try await service.presentationSnapshot(session: before.sessionID, revision: revision), output = view.readOnlyData
        XCTAssertEqual(Self.qualificationHash(output), receipt.contentHash); XCTAssertEqual(Int64(output.count), receipt.byteCount)
        XCTAssertEqual(stored.contentHash, receipt.contentHash); XCTAssertEqual(stored.byteCount, receipt.byteCount)
        XCTAssertNotEqual(output, source)
        try await qualificationPrivateBytes(service, session: actualAfter, expected: output)
        try await Self.qualificationNative {
            let old = try T035PDFSyntax(source), oldPages = try old.pageReferences(), oldItems = try old.annotations(page: oldPages[1])
            let new = try T035PDFSyntax(output), newPages = try new.pageReferences(), newItems = try new.annotations(page: newPages[1])
            let index: Int
            if change == .add { index = oldItems.count }
            else {
                index = try XCTUnwrap(try oldItems.indices.first { i in
                    try old.dictionary(oldItems[i])[Data("NM".utf8)] == .string(Data(id.uuidString.utf8))
                })
            }
            if change == .add {
                try T035Conservation.verify(source: source, candidate: output, pageIndex: 1, annotationIndex: index, operation: .add)
            } else {
                // T035 change/removal cover link/attachment edits. Ink erasure
                // has its own existing retained-graph and exact paint proof.
                guard case .eraseInk(_, let ids, let path, let radius) = command, ids == [id] else {
                    throw OperationError(code: .verificationFailed)
                }
                try ReviewConservation.verifyInkErase(source: source, candidate: output,
                    pageIndex: 1, annotationIndices: [index], path: path, radius: radius)
            }
            XCTAssertEqual(newItems.count, oldItems.count + (change == .add ? 1 : change == .remove ? -1 : 0))
            let matches = try newItems.filter { try new.dictionary($0)[Data("NM".utf8)] == .string(Data(id.uuidString.utf8)) }
            XCTAssertEqual(matches.count, change == .remove ? 0 : 1)
            if change != .remove {
                let annotation = try new.dictionary(try XCTUnwrap(matches.first))
                XCTAssertEqual(annotation[Data("P".utf8)], .reference(newPages[1]))
            }
            try Self.qualificationNoCertificateFields(source, output)
        }
        add(pdf(output, "finish-XPC-actual-Product-" + operation.uuidString))
        qualificationData(try JSONEncoder().encode(command), name: "finish-XPC-request-only-command", type: "public.json")
        qualificationData(try JSONEncoder().encode(stored), name: "finish-XPC-actual-committed-revision", type: "public.json")
        qualificationData(try JSONEncoder().encode(result.delta), name: "finish-XPC-actual-delta", type: "public.json")
        qualificationText("operation=\(operation) SID=\(before.sessionID.rawValue) base=\(base.rawValue) new=\(revision.rawValue) stage=\(stageID) inputSHA256=\(Self.qualificationHash(source)) outputSHA256=\(receipt.contentHash) bytes=\(receipt.byteCount)", name: "finish-XPC-bound-real-stage-and-private-commit")
        try qualificationClean(root, service, source: original)
        return (result, output)
    }

    private func finishXPCHistoryAndNewCopy(_ root: URL, _ service: ReaderDocumentService,
        before: DocumentSession, after: DocumentSession, prior: Data, output: Data, original: Data, name: String) async throws {
        let base = try XCTUnwrap(before.currentRevisionID), revision = try XCTUnwrap(after.currentRevisionID)
        let undone = try await service.undo(session: after.sessionID, revision: revision, redo: false, operationID: UUID())
        XCTAssertEqual(undone.currentRevisionID, base)
        try await qualificationPrivateBytes(service, session: undone, expected: prior)
        let undoView = try await service.presentationSnapshot(session: after.sessionID, revision: base)
        XCTAssertEqual(undoView.readOnlyData, prior)
        let redone = try await service.undo(session: after.sessionID, revision: base, redo: true, operationID: UUID())
        XCTAssertEqual(redone.currentRevisionID, revision)
        try await qualificationPrivateBytes(service, session: redone, expected: output)
        let redoView = try await service.presentationSnapshot(session: after.sessionID, revision: revision)
        XCTAssertEqual(redoView.readOnlyData, output)
        let destination = root.appendingPathComponent(name)
        let saved = try await service.saveCopy(session: after.sessionID, revision: revision,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        XCTAssertFalse(saved.dirty); XCTAssertEqual(try Data(contentsOf: destination), output)
        var collision: OperationErrorCode?
        do {
            _ = try await service.saveCopy(session: after.sessionID, revision: revision,
                selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        } catch { collision = (error as? OperationError)?.code }
        XCTAssertEqual(collision, .nameCollision); XCTAssertEqual(try Data(contentsOf: destination), output)
        let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
        XCTAssertNotEqual(reopened.sessionID, after.sessionID); XCTAssertEqual(reopened.revisions.count, 1); XCTAssertFalse(reopened.dirty)
        let identity = try XCTUnwrap(reopened.sourceIdentity), selectedIdentity = try XCTUnwrap(after.sourceIdentity)
        XCTAssertNotEqual(identity.resourceIdentifier, selectedIdentity.resourceIdentifier)
        XCTAssertEqual(identity.contentHash, Self.qualificationHash(output)); XCTAssertEqual(reopened.pageIDs.count, after.pageIDs.count)
        try await qualificationPrivateBytes(service, session: reopened, expected: output)
        let reopenedView = try await service.presentationSnapshot(session: reopened.sessionID, revision: XCTUnwrap(reopened.currentRevisionID))
        XCTAssertEqual(reopenedView.readOnlyData, output)
        add(pdf(reopenedView.readOnlyData, "finish-XPC-published-and-freshly-reopened"))
        try qualificationClean(root, service, source: original)
    }

    nonisolated private static func finishXPCTextOutput(source: Data, output: Data, id: UUID, index: Int,
        box: PDFRect, text: String, nativeText: String, expectedCount: Int) throws {
        let a = try qualificationAnnotation(output, id: id, type: "FreeText",
            bounds: CGRect(x: box.x, y: box.y, width: box.width, height: box.height), expectedCount: expectedCount)
        XCTAssertEqual(a.contents.map { Array($0.utf16) }, Array(text.utf16)); XCTAssertEqual(a.font?.fontName, "Helvetica")
        let size = try XCTUnwrap(a.font?.pointSize)
        XCTAssertGreaterThan(size, 0); XCTAssertLessThanOrEqual(size, 72)
        let syntax = try T035PDFSyntax(output), pages = try syntax.pageReferences(), items = try syntax.annotations(page: pages[1])
        let item = try syntax.dictionary(items[index])
        XCTAssertEqual(item[Data("Contents".utf8)], .string(Data(text.utf8)))
        let facts = try LDUPdfNativeStage.inspect(output, password: nil)
        let extracted = try LDUPdfNativeStage.reviewAppearanceText(output, expectedFacts: facts, page: 1, annotationIndex: index, safePoint: { true })
        XCTAssertEqual(Array(extracted.utf16), Array(nativeText.utf16))
        let pixels = try qualificationAppearancePixels(output, id: id)
        let offsets = stride(from: 0, to: pixels.count, by: 4)
        XCTAssertTrue(offsets.allSatisfy { pixels[$0] == pixels[$0 + 1] && pixels[$0 + 1] == pixels[$0 + 2] })
        XCTAssertTrue(offsets.contains { pixels[$0] < 128 })
        try qualificationNoCertificateFields(source, output)
    }

    nonisolated private static func finishXPCNumbers(_ value: T035PDFValue?, expected: [Double]) throws {
        guard case .array(let values) = try XCTUnwrap(value) else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(values.count, expected.count)
        guard values.count == expected.count else { throw OperationError(code: .verificationFailed) }
        for (value, expectedValue) in zip(values, expected) {
            guard case .number(let token) = value else { throw OperationError(code: .verificationFailed) }
            XCTAssertTrue(try T035PDFSyntax.sameNumber(token, String(expectedValue)))
        }
    }
    nonisolated private static func finishXPCStoredStrokes(_ syntax: T035PDFSyntax,
        item: [Data: T035PDFValue], strokes: [[PDFPoint]]) throws {
        guard case .array(let lists) = try syntax.resolve(try XCTUnwrap(item[Data("InkList".utf8)])) else {
            throw OperationError(code: .verificationFailed)
        }
        XCTAssertEqual(lists.count, strokes.count)
        guard lists.count == strokes.count else { throw OperationError(code: .verificationFailed) }
        for (list, stroke) in zip(lists, strokes) {
            try finishXPCNumbers(try syntax.resolve(list), expected: stroke.flatMap { [$0.x, $0.y] })
        }
    }
    nonisolated private static func finishXPCInkOutput(source: Data, output: Data, id: UUID, box: PDFRect,
        strokes: [[PDFPoint]], width: Double, color: PDFColorValue, expectedCount: Int) throws {
        let a = try qualificationAnnotation(output, id: id, type: "Ink",
            bounds: CGRect(x: box.x, y: box.y, width: box.width, height: box.height), expectedCount: expectedCount)
        XCTAssertEqual(a.border?.lineWidth, CGFloat(width)); XCTAssertEqual(a.paths?.count, strokes.count)
        let paint = try XCTUnwrap(a.color.usingColorSpace(.sRGB))
        XCTAssertEqual(paint.redComponent, CGFloat(color.red)); XCTAssertEqual(paint.greenComponent, CGFloat(color.green))
        XCTAssertEqual(paint.blueComponent, CGFloat(color.blue)); XCTAssertEqual(paint.alphaComponent, 1)
        let syntax = try T035PDFSyntax(output), pages = try syntax.pageReferences(), items = try syntax.annotations(page: pages[1])
        let selected = try XCTUnwrap(try items.first { try syntax.dictionary($0)[Data("NM".utf8)] == .string(Data(id.uuidString.utf8)) })
        let item = try syntax.dictionary(selected)
        try finishXPCNumbers(item[Data("Rect".utf8)], expected: [box.x, box.y, box.x + box.width, box.y + box.height])
        try finishXPCStoredStrokes(syntax, item: item, strokes: strokes)
        // The exact lexical path above is authoritative. PDFKit path getters
        // retain observational topology checks without reintroducing their
        // measured one-ULP coordinate projection as a byte-loss assertion.
        let paths = try XCTUnwrap(a.paths)
        guard paths.count == strokes.count else { throw OperationError(code: .verificationFailed) }
        for (path, stroke) in zip(paths, strokes) {
            XCTAssertEqual(path.elementCount, stroke.count)
            for index in 0..<path.elementCount { XCTAssertEqual(path.element(at: index, associatedPoints: nil), index == 0 ? .moveTo : .lineTo) }
        }
        _ = try qualificationAppearancePixels(output, id: id)
        try qualificationNoCertificateFields(source, output)
    }
    nonisolated private static func finishXPCShapeDictionary(_ output: Data, id: UUID, line: [Double]?) throws {
        let syntax = try T035PDFSyntax(output), pages = try syntax.pageReferences(), items = try syntax.annotations(page: pages[1])
        let selected = try XCTUnwrap(try items.first { try syntax.dictionary($0)[Data("NM".utf8)] == .string(Data(id.uuidString.utf8)) })
        let item = try syntax.dictionary(selected)
        try finishXPCNumbers(item[Data("C".utf8)], expected: [1, 0, 0])
        let border = try syntax.dictionary(try XCTUnwrap(item[Data("BS".utf8)]))
        guard case .number(let token) = try XCTUnwrap(border[Data("W".utf8)]) else { throw OperationError(code: .verificationFailed) }
        XCTAssertTrue(try T035PDFSyntax.sameNumber(token, "2"))
        if let line { try finishXPCNumbers(item[Data("L".utf8)], expected: line) }
    }
}
// END finish practical XPC qualification append (SOURCE PREPARED / NATIVE UNRUN)

@MainActor extension ReviewWorkerRoundTripTests {
    func testT045HostOrdinaryFreeTextRotatedCroppedNewCopy() async throws {
        try await t045OrdinaryCommentNewCopy(.freeText)
    }

    func testT045HostOrdinaryTextBoxRotatedCroppedNewCopy() async throws {
        try await t045OrdinaryCommentNewCopy(.textBox)
    }

    func testT045HostOrdinaryCalloutRotatedCroppedNewCopy() async throws {
        try await t045OrdinaryCommentNewCopy(.callout)
    }

    func testT045HostCalloutLeaderRotatedCroppedSaveAsReopen() async throws {
        try await t045OrdinaryCommentNewCopy(.callout, contents: "Leader T045", author: "Editor",
            leader: [.init(x: 18, y: 104), .init(x: 28, y: 64), .init(x: 40, y: 64)])
    }

    func testT045HostOrdinaryFreeTextDistinctRequestNewCopy() async throws {
        try await t045OrdinaryCommentNewCopy(.freeText, contents: "visible T041", author: "Editor")
    }

    func testT045PublishAndReopenAllMarkupKinds() async throws {
        let quad = PDFQuad(lowerLeft: .init(x: 40, y: 180), lowerRight: .init(x: 140, y: 180),
            upperRight: .init(x: 140, y: 200), upperLeft: .init(x: 40, y: 200))
        for kind in [ReviewMarkupKind.highlight, .underline, .squiggle, .strikeout] {
            try await t045PublishAndReopen(kind.rawValue) { page, id in
                .addMarkup(pageID: page, annotationID: id, subtype: kind, quads: [quad],
                    color: .init(red: 1, green: 0, blue: 0, alpha: 1), author: "Reviewer")
            }
        }
    }

    func testT045PublishAndReopenAllShapeKinds() async throws {
        for kind in [ReviewShapeKind.line, .arrow, .rectangle, .ellipse, .polygon, .polyline] {
            try await t045PublishAndReopen(kind.rawValue) { page, id in
                let points: [PDFPoint] = kind == .line || kind == .arrow
                    ? [.init(x: 40, y: 40), .init(x: 140, y: 80)]
                    : [.init(x: 40, y: 40), .init(x: 140, y: 40), .init(x: 140, y: 80)]
                return .addShape(pageID: page, annotationID: id, kind: kind, points: points,
                    color: .init(red: 1, green: 0, blue: 0, alpha: 1), width: 2)
            }
        }
    }

    func testT045PublishAndReopenNoteAndInk() async throws {
        try await t045PublishAndReopen("note") { page, id in
            .addComment(pageID: page, annotationID: id, subtype: .note,
                bounds: .init(x: 40, y: 40, width: 100, height: 40), contents: "T041 visible",
                author: "Reviewer", calloutPoints: nil)
        }
        try await t045PublishAndReopen("ink") { page, id in
            .addInk(pageID: page, annotationID: id, strokes: [[.init(x: 40, y: 40), .init(x: 140, y: 80)]],
                width: 2, color: .init(red: 1, green: 0, blue: 0, alpha: 1), author: "Reviewer")
        }
    }

    func testT045PublishAndReopenMeasurements() async throws {
        let calibration = try ReviewCalibration(unit: .inches, pointsPerUnit: 72)
        for kind in [ReviewMeasurementKind.length, .area, .perimeter] {
            let points: [PDFPoint] = kind == .length ? [.init(x: 40, y: 80), .init(x: 184, y: 80)] : Self.qualificationPolygon
            try await t045PublishAndReopen("measure-\(kind.rawValue)", rotated: false) { page, id in
                .measure(pageID: page, annotationID: id, kind: kind, calibration: calibration, points: points)
            }
        }
    }

    func testT045PublishAndReopenAssetsAndSignatures() async throws {
        for (kind, asset) in [(ReviewAssetKind.sticker, "review.sticker.smile"), (.stamp, "review.stamp.check")] {
            try await t045PublishAndReopen(kind.rawValue, rotated: false) { page, id in
                .placeAsset(pageID: page, annotationID: id, bounds: .init(x: 60, y: 160, width: 72, height: 72),
                    kind: kind, bundledAssetID: asset)
            }
        }
        for (label, mark) in [("typed-signature", ReviewVisualMark.typed(text: "Ada", fontName: "Helvetica")),
                              ("drawn-signature", Self.qualificationDrawnMark)] {
            try await t045PublishAndReopen(label, rotated: false) { page, id in
                .placeVisualSignature(pageID: page, annotationID: id,
                    bounds: .init(x: 40, y: 150, width: 200, height: 70), mark: mark)
            }
        }
    }

    func testT073TypedSignatureStaysUprightAfterReopen() async {
        await t073SignatureRotationMatrix("typed", mark: .typed(text: "Width", fontName: "Helvetica"))
    }

    func testT073DrawnSignatureStaysUprightAfterReopen() async {
        await t073SignatureRotationMatrix("drawn", mark: .drawn(strokes: [[
            .init(x: 0, y: 0), .init(x: 192, y: 0), .init(x: 48, y: 56)
        ]]))
    }

    private func t073SignatureRotationMatrix(_ kind: String, mark: ReviewVisualMark) async {
        let side = 300
        var upright: [Bool]?
        for rotation in [0, 90, 180, 270] {
            let label = "T073-\(kind)-\(rotation)"
            do {
                guard let mask = try await t073PublishedSignatureMask(mark, rotation: rotation, side: side, label: label) else {
                    continue
                }
                if rotation == 0 {
                    let rotatedOverlaps = (1...3).map {
                        Self.t073MaskOverlap(mask, reference: mask, side: side, quarterTurns: $0)
                    }
                    guard rotatedOverlaps.allSatisfy({ $0 < 0.60 }) else {
                        XCTFail("\(label): control does not distinguish quarter turns: \(rotatedOverlaps)")
                        continue
                    }
                    upright = mask
                } else if let upright {
                    let overlap = Self.t073MaskOverlap(mask, reference: upright, side: side)
                    XCTAssertGreaterThanOrEqual(overlap, 0.85, "\(label): saved viewer-space mark differs from the 0° control")
                }
            } catch {
                qualificationError(error, label: "\(label): source open, save, or appearance readback")
                XCTFail("\(label): source open, save, or appearance readback failed: \(error)")
            }
        }
    }

    private func t073PublishedSignatureMask(_ mark: ReviewVisualMark, rotation: Int, side: Int, label: String) async throws -> [Bool]? {
        let fixture = T039ReviewFixture.pdf(replacing: ("/Rotate 90", "/Rotate \(rotation)"))
        let (root, service, original, source) = try await host(fixture: fixture)
        let sourceURL = root.appendingPathComponent("original.pdf")
        defer { XCTAssertEqual(try Data(contentsOf: sourceURL), source, label) }
        let page = try XCTUnwrap(original.pageIDs.dropFirst().first, label)
        let base = try XCTUnwrap(original.currentRevisionID, label)
        let destination = root.appendingPathComponent("\(label).pdf")
        let bounds = PDFRect(x: 64, y: 150, width: 100, height: 100)
        let id = UUID()
        let result: ReviewCommitResult
        do {
            result = try await service.review(session: original.sessionID, revision: base,
                command: .placeFormsVisualSignature(pageID: page, annotationID: id, bounds: bounds, mark: mark), operationID: UUID())
        } catch {
            let code = (error as? OperationError)?.code.rawValue ?? "non-OperationError"
            XCTFail("\(label): worker admission/commit failed before orientation (\(code), \(service.reviewBoundaryForQualification.rawValue))")
            add(boundary(service))
            let unchanged = try await service.snapshot(session: original.sessionID)
            XCTAssertEqual(unchanged, original, label)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path), label)
            return nil
        }
        XCTAssertEqual(result.annotationID, id, label)
        XCTAssertEqual(result.delta.affectedPageIDs, [page], label)
        let revision = try XCTUnwrap(result.session.currentRevisionID, label)
        XCTAssertNotEqual(revision, base, label)
        _ = try await service.saveCopy(session: original.sessionID, revision: revision,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        let published = try Data(contentsOf: destination)
        add(pdf(published, "\(label)-published"))
        let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
        XCTAssertNotEqual(reopened.sessionID, original.sessionID, label)
        try await qualificationPrivateBytes(service, session: reopened, expected: published)
        return try await Task.detached {
            try NativeExecutionLane.queue.sync {
                try autoreleasepool {
                    try Self.t073SavedSignatureMask(published, id: id, bounds: bounds, rotation: rotation, side: side, label: label)
                }
            }
        }.value
    }

    nonisolated private static func t073SavedSignatureMask(_ bytes: Data, id: UUID, bounds: PDFRect,
        rotation: Int, side: Int, label: String) throws -> [Bool] {
        let document = try XCTUnwrap(PDFDocument(data: bytes), label)
        let selected = try XCTUnwrap(document.page(at: 1), label)
        let annotation = try XCTUnwrap(selected.annotations.first {
            ($0.value(forAnnotationKey: .name) as? String) == id.uuidString
        }, label)
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData), label)
        let savedPDF = try XCTUnwrap(CGPDFDocument(provider), label)
        let page = try XCTUnwrap(savedPDF.page(at: 2), label)
        _ = try XCTUnwrap(Int(page.rotationAngle) == rotation ? page : nil, "\(label): saved page rotation changed")
        let crop = page.getBoxRect(.cropBox)
        let viewport = CGRect(x: 0, y: 0, width: rotation % 180 == 0 ? crop.width : crop.height,
            height: rotation % 180 == 0 ? crop.height : crop.width)
        let viewer = page.getDrawingTransform(.cropBox, rect: viewport, rotate: 0, preserveAspectRatio: true)
        let placement = CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height).applying(viewer)
        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
        let carrier = try LDUPdfNativeStage.reviewAppearance(bytes, expectedFacts: facts, page: 1, annotationID: id.uuidString, safePoint: { true })
        let carrierProvider = try XCTUnwrap(CGDataProvider(data: carrier as CFData), label)
        let carrierPDF = try XCTUnwrap(CGPDFDocument(carrierProvider), label)
        let appearance = try XCTUnwrap(carrierPDF.page(at: 1), label)
        let appearanceBox = appearance.getBoxRect(.mediaBox)
        let savedBounds = annotation.bounds
        var pixels = Data(count: side * side * 4)
        try pixels.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), label)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: CGFloat(side), height: CGFloat(side)))
            let scale = CGFloat(side) / placement.width
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -placement.minX, y: -placement.minY)
            context.concatenate(viewer)
            context.translateBy(x: savedBounds.minX, y: savedBounds.minY)
            context.scaleBy(x: savedBounds.width / appearanceBox.width, y: savedBounds.height / appearanceBox.height)
            context.translateBy(x: -appearanceBox.minX, y: -appearanceBox.minY)
            context.drawPDFPage(appearance)
        }
        let mask = stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] < 160 }
        return try XCTUnwrap(mask.filter { $0 }.count > 100 ? mask : nil, "\(label): no visible saved mark in the viewer-space placement")
    }

    nonisolated private static func t073MaskOverlap(_ observed: [Bool], reference: [Bool], side: Int, quarterTurns: Int = 0) -> Double {
        var intersection = 0, union = 0
        for row in 0..<side {
            for column in 0..<side {
                let index = row * side + column
                let referenceIndex = switch quarterTurns {
                case 1: (side - 1 - column) * side + row
                case 2: (side - 1 - row) * side + (side - 1 - column)
                case 3: column * side + (side - 1 - row)
                default: index
                }
                if observed[index] || reference[referenceIndex] { union += 1 }
                if observed[index] && reference[referenceIndex] { intersection += 1 }
            }
        }
        return Double(intersection) / Double(max(union, 1))
    }

    private func t045PublishAndReopen(_ label: String, rotated: Bool = true,
        command: (PageID, UUID) -> ReviewCommand) async throws {
        let (root, service, original, source) = try await host(fixture: rotated ? T039ReviewFixture.pdf(importFlags: 1) : nil)
        let selectedIndex = rotated ? 5 : 4
        let page = original.pageIDs[1], base = try XCTUnwrap(original.currentRevisionID), id = UUID()
        let prefix = "T045-q3-" + label
        let request = command(page, id)
        add(pdf(source, prefix + "-source"))
        qualificationData(try JSONEncoder().encode(request), name: prefix + "-request", type: "public.json")
        let result = try await qualificationReview(root, service, original, source: source, command: request, operation: UUID())
        let rev = try XCTUnwrap(result.session.currentRevisionID)
        XCTAssertNotEqual(rev, base)
        XCTAssertEqual(result.delta.affectedPageIDs, [page])
        let destination = root.appendingPathComponent(prefix + ".pdf")
        _ = try await service.saveCopy(session: original.sessionID, revision: rev,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        let published = try Data(contentsOf: destination)
        add(pdf(published, prefix + "-published"))
        try await qualificationPrivateBytes(service, session: result.session, expected: published)
        let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
        XCTAssertNotEqual(original.sessionID, reopened.sessionID)
        try await qualificationPrivateBytes(service, session: reopened, expected: published)
        try await Self.qualificationNative {
            let syntax = try T035PDFSyntax(published), pages = try syntax.pageReferences()
            let items = try syntax.annotations(page: pages[1])
            XCTAssertEqual(items.count, selectedIndex + 1)
            let selected = try syntax.dictionary(XCTUnwrap(items.last))
            XCTAssertEqual(selected[Data("NM".utf8)], .string(Data(id.uuidString.utf8)))
            XCTAssertEqual(selected[Data("P".utf8)], .reference(pages[1]))
            try T035Conservation.verify(source: source, candidate: published, pageIndex: 1, annotationIndex: selectedIndex, operation: .add)
        }
        try qualificationClean(root, service, source: source)
    }

    private func t045OrdinaryCommentNewCopy(_ kind: ReviewCommentKind, contents: String = "T041 visible",
        author: String = "Reviewer", x: Double = 40, leader: [PDFPoint]? = nil) async throws {
        let profile = "T045-host-rotated-cropped-\(kind.rawValue)"
        let root = try physicalTestTemporaryDirectory().appendingPathComponent(profile + "-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let sourceURL = root.appendingPathComponent("original.pdf")
        let fixture = T039ReviewFixture.pdf(importFlags: 1)
        try fixture.write(to: sourceURL, options: .withoutOverwriting)
        let source = try Data(contentsOf: sourceURL)
        add(pdf(source, profile + "-source"))
        XCTAssertEqual(source, fixture)
        defer { XCTAssertEqual(try Data(contentsOf: sourceURL), source) }

        let store = root.appendingPathComponent("store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: store), workspaceURL: store, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        var phase = "source-open"
        defer {
            qualificationText("phase=\(phase) boundary=\(service.reviewBoundaryForQualification.rawValue) foundationDrained=\(service.client.foundationDrained) cleanupUncertain=\(service.cleanupUncertain)", name: profile + "-exit")
        }
        let original = try await service.open(.init(id: UUID(), selectedURL: sourceURL, role: .sourceRead))
        XCTAssertEqual(service.reviewBoundaryForQualification, .bootstrapPassed)
        phase = "source-snapshot"
        let base = try XCTUnwrap(original.currentRevisionID)
        let sourceIdentity = try XCTUnwrap(original.sourceIdentity)
        XCTAssertEqual(sourceIdentity.contentHash, Self.qualificationHash(source))
        XCTAssertEqual(original.pageIDs.count, 2)
        let page = try XCTUnwrap(original.pageIDs.dropFirst().first)
        XCTAssertFalse(original.dirty)
        let before = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(before, original)
        try await qualificationPrivateBytes(service, session: before, expected: source)

        let annotationID = UUID(), operationID = UUID()
        let command = ReviewCommand.addComment(pageID: page, annotationID: annotationID, subtype: kind,
            bounds: .init(x: x, y: 40, width: 100, height: 40), contents: contents, author: author,
            calloutPoints: kind == .callout ? leader ?? [.init(x: 25, y: 30), .init(x: 40, y: 40)] : nil)
        qualificationData(try JSONEncoder().encode(command), name: profile + "-command", type: "public.json")
        let destination = root.appendingPathComponent(profile + "-published.pdf")
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        phase = "host-review"
        let result: ReviewCommitResult
        do {
            result = try await service.review(session: original.sessionID, revision: base, command: command, operationID: operationID)
        } catch {
            let reviewError = error
            qualificationText("operation=\(operationID) boundary=\(service.reviewBoundaryForQualification.rawValue) code=\((reviewError as? OperationError)?.code.rawValue ?? "non-OperationError")", name: profile + "-review-error")
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            do {
                let unchanged = try await service.snapshot(session: original.sessionID)
                XCTAssertEqual(unchanged, before)
                try await qualificationPrivateBytes(service, session: unchanged, expected: source)
            } catch {
                XCTFail("Could not verify unchanged private source after review error: \(error)")
            }
            throw reviewError
        }
        qualificationText("operation=\(operationID) boundary=\(service.reviewBoundaryForQualification.rawValue)", name: profile + "-review-return")

        phase = "committed-snapshot"
        let revision = try XCTUnwrap(result.session.currentRevisionID)
        XCTAssertNotEqual(revision, base)
        XCTAssertEqual(result.annotationID, annotationID)
        XCTAssertEqual(result.delta.baseRevisionID, base)
        XCTAssertEqual(result.delta.newRevisionID, revision)
        XCTAssertEqual(result.delta.undoRevisionID, base)
        XCTAssertEqual(result.delta.affectedPageIDs, [page])
        XCTAssertEqual(result.delta.affectedResourceIDs, [])
        let committed = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(committed, result.session)
        XCTAssertEqual(committed.sessionID, original.sessionID)
        XCTAssertEqual(committed.pageIDs, original.pageIDs)
        XCTAssertEqual(committed.sourceIdentity, original.sourceIdentity)
        XCTAssertTrue(committed.dirty)
        XCTAssertEqual(committed.revisions.count, original.revisions.count + 1)
        let stored = try XCTUnwrap(committed.revisions.first { $0.revisionID == revision })
        XCTAssertEqual(stored.parentRevisionID, base)
        XCTAssertEqual(stored.triggeringOperationID, operationID)
        XCTAssertEqual(stored.verificationState, .verified)
        let view = try await service.presentationSnapshot(session: original.sessionID, revision: revision)
        let output = view.readOnlyData
        XCTAssertNotEqual(output, source)
        XCTAssertEqual(stored.contentHash, Self.qualificationHash(output))
        XCTAssertEqual(stored.byteCount, Int64(output.count))
        try await qualificationPrivateBytes(service, session: committed, expected: output)

        phase = "publish-new-copy"
        let saved = try await service.saveCopy(session: original.sessionID, revision: revision,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        let published = try Data(contentsOf: destination)
        add(pdf(published, profile + "-published"))
        XCTAssertFalse(saved.dirty)
        XCTAssertEqual(published, output)

        phase = "reopen-new-copy"
        let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
        XCTAssertNotEqual(reopened.sessionID, original.sessionID)
        XCTAssertEqual(reopened.revisions.count, 1)
        XCTAssertFalse(reopened.dirty)
        XCTAssertEqual(reopened.pageIDs.count, original.pageIDs.count)
        let reopenedIdentity = try XCTUnwrap(reopened.sourceIdentity)
        XCTAssertNotEqual(reopenedIdentity.resourceIdentifier, sourceIdentity.resourceIdentifier)
        XCTAssertEqual(reopenedIdentity.contentHash, Self.qualificationHash(published))
        try await qualificationPrivateBytes(service, session: reopened, expected: published)
        let reopenedRevision = try XCTUnwrap(reopened.currentRevisionID)
        let reopenedView = try await service.presentationSnapshot(session: reopened.sessionID, revision: reopenedRevision)
        let reopenedBytes = reopenedView.readOnlyData
        XCTAssertEqual(reopenedBytes, published)

        phase = "published-pdf-facts"
        try await Self.qualificationNative {
            try Self.t045OrdinaryCommentFacts(source: source, published: published, annotationID: annotationID,
                kind: kind, contents: contents, author: author, x: x, leader: leader)
            if let leader {
                for point in [leader[0], .init(x: 23, y: 84), .init(x: 34, y: 64)] {
                    XCTAssertTrue(try T045CalloutLeaderRaster.hasInk(reopenedBytes, id: annotationID, near: point),
                        "Reopened appearance has no leader ink at \(point)")
                }
                XCTAssertFalse(try T045CalloutLeaderRaster.hasInk(reopenedBytes, id: annotationID, near: .init(x: 161, y: 33)))
            }
        }
        try qualificationClean(root, service, source: source)
        phase = "checked"
    }

    nonisolated private static func t045OrdinaryCommentFacts(source: Data, published: Data, annotationID: UUID,
        kind: ReviewCommentKind, contents: String, author: String, x: Double, leader: [PDFPoint]?) throws {
        let originalPDF = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: source as CFData))))
        let publishedPDF = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: published as CFData))))
        XCTAssertEqual(originalPDF.numberOfPages, 2)
        XCTAssertEqual(publishedPDF.numberOfPages, 2)
        for pageNumber in [1, 2] {
            let originalPage = try XCTUnwrap(originalPDF.page(at: pageNumber))
            let publishedPage = try XCTUnwrap(publishedPDF.page(at: pageNumber))
            let crop = originalPage.getBoxRect(.cropBox), media = originalPage.getBoxRect(.mediaBox)
            if pageNumber == 2 {
                XCTAssertEqual(originalPage.rotationAngle, 90)
                XCTAssertEqual(crop, CGRect(x: 10, y: 20, width: 280, height: 360))
                XCTAssertEqual(media, CGRect(x: 0, y: 0, width: 300, height: 400))
            }
            XCTAssertEqual(publishedPage.rotationAngle, originalPage.rotationAngle)
            XCTAssertEqual(publishedPage.getBoxRect(.cropBox), crop)
            XCTAssertEqual(publishedPage.getBoxRect(.mediaBox), media)
        }
        try T035Conservation.verify(source: source, candidate: published, pageIndex: 1, annotationIndex: 5, operation: .add)
        let syntax = try T035PDFSyntax(published)
        let pages = try syntax.pageReferences()
        let secondPage = try XCTUnwrap(pages.dropFirst().first)
        let items = try syntax.annotations(page: secondPage)
        XCTAssertEqual(items.count, 6)
        let selected = try syntax.dictionary(try XCTUnwrap(items.dropFirst(5).first))
        XCTAssertEqual(selected[Data("NM".utf8)], .string(Data(annotationID.uuidString.utf8)))
        XCTAssertEqual(selected[Data("Subtype".utf8)], .name(Data("FreeText".utf8)))
        XCTAssertEqual(selected[Data("DA".utf8)], .string(Data("/Helvetica 12 Tf 0 g".utf8)),
            "Published FreeText-family default appearance must be a PDF string")
        let appearance = try syntax.dictionary(try XCTUnwrap(selected[Data("AP".utf8)]))
        guard case .stream(let form, _) = try syntax.resolve(try XCTUnwrap(appearance[Data("N".utf8)])) else {
            throw OperationError(code: .verificationFailed)
        }
        let document = try XCTUnwrap(PDFDocument(data: published)), page = try XCTUnwrap(document.page(at: 1))
        let annotation = try XCTUnwrap(page.annotations.first { ($0.value(forAnnotationKey: .name) as? String) == annotationID.uuidString })
        XCTAssertEqual(page.annotations.count, 6)
        XCTAssertTrue(annotation.bounds.contains(CGRect(x: x, y: 40, width: 100, height: 40)))
        XCTAssertEqual(annotation.contents, contents)
        XCTAssertEqual(annotation.userName, author)
        if kind == .callout {
            XCTAssertEqual(selected[Data("IT".utf8)], .name(Data("FreeTextCallout".utf8)))
            XCTAssertNil(selected[Data("LE".utf8)])
            try finishXPCNumbers(try syntax.resolve(try XCTUnwrap(selected[Data("CL".utf8)])),
                expected: leader?.flatMap { [$0.x, $0.y] } ?? [25, 30, 40, 40])
            try finishXPCNumbers(selected[Data("Rect".utf8)], expected: leader == nil ? [24, 29, 140, 80] : [17, 40, 140, 105])
            try finishXPCNumbers(selected[Data("RD".utf8)], expected: leader == nil ? [16, 0, 0, 11] : [23, 25, 0, 0])
            try finishXPCNumbers(form[Data("BBox".utf8)], expected: leader == nil ? [0, 0, 116, 51] : [0, 0, 123, 65])
            XCTAssertNil(form[Data("Matrix".utf8)])
        } else {
            try finishXPCNumbers(selected[Data("Rect".utf8)], expected: [x, 40, x + 100, 80])
        }
    }
}
