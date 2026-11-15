import Darwin
import Foundation
import XCTest
@testable import LDUPdf

/// Additional bounded Q2 text actions through the ordinary service, one real
/// signed worker, immutable store/history and parent-only new-copy publisher.
/// The already executed change tracer remains separate and byte-for-byte intact.
@MainActor final class EditingTextRoundTripTests: XCTestCase {
    func testQ2TextAddPublishesReopensAndPreservesOriginalSelectedText() async throws { try await run(.add) }
    func testQ2TextFormatPublishesReopensAndKeepsLogicalTextWithRequestedStyle() async throws { try await run(.format) }
    func testQ2TextRemovePublishesReopensWithoutSelectedTextOrInk() async throws { try await run(.remove) }

    private func run(_ action: T038RoundTripFixture.TextAction) async throws {
        // Literal expectations exist before any candidate or preview is read.
        var receipt: [String: Any] = ["caseID": action.caseID, "expected": try json(action.expectation),
            "fixtureProfile": "T033/t037-display; subset=false", "publisherReceiptExposedBySaveCopy": false,
            "externalForensics": "UNRUN; exact attachments require independent TEXT profile and negative calibration"]
        defer {
            do { attach(try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]),
                action, "receipt.json", "public.json") }
            catch { XCTFail("Cannot encode actual text-family observations") }
        }
        let (files, root, service, original) = try await host(action)
        let source = root.appendingPathComponent("original.pdf")
        let destination = root.appendingPathComponent(action.prefix + "-new-copy.pdf")
        let sourceBefore = try await Task.detached { try Data(contentsOf: source) }.value
        XCTAssertEqual(sourceBefore, files.bytes)
        let originalBytes = try await bytes(service, original)
        XCTAssertEqual(originalBytes, sourceBefore)
        receipt["original"] = try json(try await Task.detached {
            try T038RoundTripFixture.observeFamily(sourceBefore, action: action)
        }.value)
        let oldRevision = try XCTUnwrap(original.currentRevisionID)
        let selected = try await hit(service, original, point: .init(x: 80, y: 704), text: "OLD_T033")
        receipt["originalSelection"] = try json(selected.token)
        receipt["selectedPageOrdinal"] = try XCTUnwrap(original.pageIDs.firstIndex(of: selected.token.pageID))

        var font: T033FontResource?
        var resource: EditorResource?
        if action != .remove {
            let selectedFont = try await Task.detached {
                try T033FontResource(referenceID: UUID(), bytes: Data(contentsOf:
                    URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf")))
            }.value
            XCTAssertEqual(selectedFont.bytes.count, 109700)
            font = selectedFont
            resource = .init(binding: .init(sessionID: original.sessionID, revisionID: oldRevision),
                purpose: .font, payload: .font(selectedFont), displayName: "AndaleMono")
            attach(selectedFont.bytes, action, "selected-font.ttf", "public.truetype-ttf-font")
            receipt["selectedFont"] = ["referenceID": selectedFont.referenceID.uuidString,
                "byteCount": selectedFont.bytes.count, "sha256": T033Fixtures.hash(selectedFont.bytes)]
        }
        let command: EditingCommand
        switch action {
        case .add: command = .addText(pageID: original.pageIDs[0], text: action.expectation.newText,
            origin: .init(x: 72, y: 650), style: action.style)
        case .format: command = .formatText(token: selected.token, style: action.style)
        case .remove: command = .removeElement(token: selected.token)
        }
        let request = OperationRequest(operationID: UUID(), sessionID: original.sessionID, expectedRevisionID: oldRevision,
            command: .content(command: command), idempotencyKey: UUID())
        let options: T033TextOptions
        if action == .remove { options = .init() }
        else { options = try .init(font: font, frame: action.frame) }
        let proposed = EditorCommand(request: request, options: .text(options: options, resource: resource))
        var accepted = proposed
        if action != .remove {
            guard case .preview(let preview) = try await call(service, original, .preview(proposed)),
                  case .preview(let repeated) = try await call(service, original, .preview(proposed)) else {
                return XCTFail("Real repeated text preview required")
            }
            XCTAssertEqual(preview, repeated)
            XCTAssertEqual(preview.actualFont, "AndaleMono"); XCTAssertEqual(preview.lineCount, 1)
            XCTAssertEqual(preview.glyphCount, action.expectation.newText.utf16.count)
            accepted = try proposed.acceptingPreview(preview.digest)
            receipt["preview"] = ["digest": preview.digest, "actualFont": preview.actualFont,
                "requestedFont": preview.requestedFont, "glyphCount": preview.glyphCount, "lineCount": preview.lineCount,
                "repeatIdentical": preview == repeated, "substitutionRequired": preview.substitutionRequired]
        } else { receipt["previewRequired"] = false }
        let afterReview = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(afterReview, original)
        let reviewedBytes = try await bytes(service, afterReview)
        XCTAssertEqual(reviewedBytes, originalBytes)
        guard case .prepared(let warning) = try await call(service, original, .prepare(accepted)) else {
            return XCTFail("Fresh signature/permission preparation required")
        }
        receipt["signatureWarningPresent"] = warning != nil
        if let warning {
            receipt["signatureWarning"] = ["request": try json(warning.request), "input": try json(warning.input),
                "action": String(describing: warning.action)]
            return XCTFail("Unsigned fixture unexpectedly requires consent; none supplied")
        }
        guard case .committed(let edited, let delta) = try await call(service, original, .apply(accepted, consent: nil)) else {
            return XCTFail("Actual verified canonical commit required")
        }
        let editedRevision = try XCTUnwrap(edited.currentRevisionID)
        let revision = try XCTUnwrap(edited.revisions.first { $0.revisionID == editedRevision })
        XCTAssertNotEqual(editedRevision, oldRevision); XCTAssertTrue(edited.dirty)
        XCTAssertEqual(edited.sourceIdentity, original.sourceIdentity); XCTAssertEqual(edited.pageIDs, original.pageIDs)
        XCTAssertEqual(edited.permissionSnapshot, original.permissionSnapshot)
        XCTAssertEqual(revision.parentRevisionID, oldRevision); XCTAssertEqual(revision.verificationState, .verified)
        XCTAssertEqual(revision.triggeringOperationID, request.operationID)
        XCTAssertEqual(delta.baseRevisionID, oldRevision); XCTAssertEqual(delta.undoRevisionID, oldRevision)
        XCTAssertEqual(delta.newRevisionID, editedRevision); XCTAssertEqual(delta.affectedPageIDs, [selected.token.pageID])
        XCTAssertTrue(delta.warnings.isEmpty); XCTAssertTrue(delta.preservationReport.lost.isEmpty)
        XCTAssertEqual(Set(delta.preservationReport.preserved), Set([PreservationAspect.pageOrder,
            .images, .annotations, .forms, .links, .metadata, .permissions]))
        receipt["committedRevision"] = try json(revision); receipt["preservationReport"] = try json(delta.preservationReport)
        let committed = try await bytes(service, edited)
        if committed != sourceBefore { attach(committed, action, "committed.pdf", "com.adobe.pdf") }
        XCTAssertNotEqual(committed, sourceBefore); XCTAssertEqual(revision.byteCount, Int64(committed.count))
        XCTAssertEqual(revision.contentHash, T033Fixtures.hash(committed))
        let fontBytes = font?.bytes
        receipt["committed"] = try json(try await Task.detached {
            try T038RoundTripFixture.checkFamily(committed, original: sourceBefore, font: fontBytes, action: action)
        }.value)
        receipt["committedCurrentHit"] = try await currentHit(service, edited, action)

        let beforeFiles = try await Task.detached { try T038RoundTripFixture.inventory(root) }.value
        #if DEBUG
        let beforeJobs = try service.client.qualificationSnapshot().submittedJobs
        #endif
        let oldAccepted = accepted
        var codes: [String: String] = [:]
        codes["oldExpectedRevisionAndSelection"] = await refuses(.revisionConflict) {
            _ = try await self.call(service, original, .apply(oldAccepted, consent: nil))
        }
        codes["oldQueryUnderCurrentEnvelope"] = await refuses(.revisionConflict) {
            _ = try await self.call(service, edited, action == .remove ? .prepare(proposed) : .preview(proposed))
        }
        codes["oldAcceptedUnderCurrentEnvelope"] = await refuses(.revisionConflict) {
            _ = try await self.call(service, edited, .apply(oldAccepted, consent: nil))
        }
        receipt["staleRefusalCodes"] = codes
        #if DEBUG
        let afterJobs = try service.client.qualificationSnapshot().submittedJobs
        XCTAssertEqual(beforeJobs, afterJobs)
        receipt["staleWorkerSubmissions"] = ["before": beforeJobs, "after": afterJobs]
        #endif
        let afterStale = try await service.snapshot(session: edited.sessionID)
        let staleBytes = try await bytes(service, afterStale)
        let afterFiles = try await Task.detached { try T038RoundTripFixture.inventory(root) }.value
        XCTAssertEqual(afterStale, edited); XCTAssertEqual(staleBytes, committed); XCTAssertEqual(afterFiles, beforeFiles)
        receipt["staleSnapshotUnchanged"] = afterStale == edited && staleBytes == committed
        receipt["staleOwnedFilesUnchanged"] = afterFiles == beforeFiles

        let undone = try await service.undo(session: edited.sessionID, revision: editedRevision, redo: false, operationID: UUID())
        let undoBytes = try await bytes(service, undone)
        XCTAssertEqual(undoBytes, originalBytes); XCTAssertEqual(undone.currentRevisionID, oldRevision); XCTAssertFalse(undone.dirty)
        let undoHit = try await hit(service, undone, point: .init(x: 80, y: 704), text: "OLD_T033")
        let redone = try await service.undo(session: undone.sessionID, revision: XCTUnwrap(undone.currentRevisionID), redo: true, operationID: UUID())
        let redoBytes = try await bytes(service, redone)
        XCTAssertEqual(redoBytes, committed); XCTAssertEqual(redone.currentRevisionID, editedRevision); XCTAssertTrue(redone.dirty)
        receipt["history"] = ["undoSHA256": T033Fixtures.hash(undoBytes), "redoSHA256": T033Fixtures.hash(redoBytes),
            "undoDirty": undone.dirty, "redoDirty": redone.dirty, "undoSelection": try json(undoHit.token),
            "redoCurrentHit": try await currentHit(service, redone, action)]
        let saveID = UUID()
        let saved = try await service.saveCopy(session: redone.sessionID, revision: editedRevision,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: saveID)
        let published = try await Task.detached { try Data(contentsOf: destination) }.value
        attach(published, action, "published.pdf", "com.adobe.pdf")
        XCTAssertEqual(published, committed); XCTAssertEqual(Int64(published.count), revision.byteCount)
        XCTAssertEqual(T033Fixtures.hash(published), revision.contentHash)
        XCTAssertEqual(saved.currentRevisionID, editedRevision); XCTAssertEqual(saved.savedOutputRevisionID, editedRevision)
        XCTAssertFalse(saved.dirty); XCTAssertNil(service.publicationRequiringInspection)
        receipt["save"] = ["operationID": saveID.uuidString, "savedRevisionID": try XCTUnwrap(saved.savedOutputRevisionID).rawValue.uuidString,
            "dirty": saved.dirty, "publicationRequiresInspection": service.publicationRequiringInspection != nil]
        receipt["published"] = try json(try await Task.detached {
            try T038RoundTripFixture.checkFamily(published, original: sourceBefore, font: fontBytes, action: action)
        }.value)
        receipt["collisionRefusalCode"] = await refuses(.nameCollision) {
            _ = try await service.saveCopy(session: saved.sessionID, revision: editedRevision,
                selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        }
        let collisionBytes = try await Task.detached { try Data(contentsOf: destination) }.value
        let collisionSession = try await service.snapshot(session: saved.sessionID)
        XCTAssertEqual(collisionBytes, published); XCTAssertEqual(collisionSession, saved)
        receipt["collisionOutputUnchanged"] = collisionBytes == published
        let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
        XCTAssertNotEqual(reopened.sessionID, original.sessionID); XCTAssertNotEqual(reopened.currentRevisionID, editedRevision)
        XCTAssertEqual(reopened.permissionSnapshot, original.permissionSnapshot)
        let reopenedBytes = try await bytes(service, reopened)
        XCTAssertEqual(reopenedBytes, published)
        receipt["reopenedCurrentHit"] = try await currentHit(service, reopened, action)
        receipt["reopened"] = try json(try await Task.detached {
            try T038RoundTripFixture.observeFamily(reopenedBytes, action: action)
        }.value)
        let sourceAfter = try await Task.detached { try Data(contentsOf: source) }.value
        XCTAssertEqual(sourceAfter, sourceBefore)
        receipt["sourceAfterSHA256"] = T033Fixtures.hash(sourceAfter); receipt["sourceBytesUnchanged"] = sourceAfter == sourceBefore
        XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
        receipt["workerDrained"] = service.client.foundationDrained; receipt["cleanupUncertain"] = service.cleanupUncertain
    }

    private func host(_ action: T038RoundTripFixture.TextAction) async throws -> (T033Fixtures, URL, ReaderDocumentService, DocumentSession) {
        let files = try await Task.detached { try T033Fixtures.make(variant: "t037-display", subset: false) }.value
        addTeardownBlock { try await Task.detached { try files.finish() }.value }
        let actual = try await Task.detached { try Data(contentsOf: files.root.appendingPathComponent("original.pdf")) }.value
        attach(actual, action, "original.pdf", "com.adobe.pdf")
        let root = try await Task.detached { () throws -> URL in
            guard let path = Darwin.realpath(files.root.path, nil) else { throw OperationError(code: .verificationFailed) }
            defer { Darwin.free(path) }
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }.value
        let store = root.appendingPathComponent("host-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: store), workspaceURL: store, client: DocumentWorkerClient())
        // LIFO teardown always closes/drains the service before fixture cleanup,
        // including throws and early guard exits. No detached I/O is abandoned.
        addTeardownBlock { try await service.finish() }
        let opened = try await service.open(.init(id: UUID(), selectedURL: root.appendingPathComponent("original.pdf"), role: .sourceRead))
        return (files, root, service, opened)
    }
    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput) async throws -> EditorServiceResult {
        try await service.editor(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID), input: input, operationID: UUID())
    }
    private func bytes(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Data {
        let revision = try XCTUnwrap(session.currentRevisionID)
        let actual = try await service.presentationSnapshot(session: session.sessionID, revision: revision)
        XCTAssertEqual(actual.sessionID, session.sessionID); XCTAssertEqual(actual.revisionID, revision)
        XCTAssertEqual(actual.contentHash, T033Fixtures.hash(actual.readOnlyData))
        return actual.readOnlyData
    }
    private func hit(_ service: ReaderDocumentService, _ session: DocumentSession, point: PDFPoint, text: String) async throws -> ContentElement {
        guard case .elements(let elements) = try await call(service, session, .hit(page: session.pageIDs[0], point: point, kind: .text)) else {
            throw OperationError(code: .verificationFailed)
        }
        XCTAssertEqual(elements.count, 1)
        let element = try XCTUnwrap(elements.first)
        XCTAssertEqual(element.token.sessionID, session.sessionID); XCTAssertEqual(element.token.revisionID, session.currentRevisionID)
        XCTAssertEqual(element.token.pageID, session.pageIDs[0])
        guard case .text(let descriptor) = element.payload else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(descriptor.text, text)
        return element
    }
    private func currentHit(_ service: ReaderDocumentService, _ session: DocumentSession, _ action: T038RoundTripFixture.TextAction) async throws -> [String: Any] {
        if action == .remove {
            guard case .elements(let elements) = try await call(service, session,
                .hit(page: session.pageIDs[0], point: .init(x: 80, y: 704), kind: .text)) else { throw OperationError(code: .verificationFailed) }
            XCTAssertTrue(elements.isEmpty)
            let retained = try await hit(service, session, point: .init(x: 80, y: 744), text: "KEEP_T033")
            return ["selectedAbsentAtLiteralPoint": elements.isEmpty, "retainedSelection": try json(retained.token)]
        }
        let point = action == .add ? PDFPoint(x: 80, y: 654) : PDFPoint(x: 180, y: 704)
        let selected = try await hit(service, session, point: point, text: action.expectation.newText)
        if action == .add { _ = try await hit(service, session, point: .init(x: 80, y: 704), text: "OLD_T033") }
        return ["selection": try json(selected.token)]
    }
    private func refuses(_ expected: OperationErrorCode, _ body: () async throws -> Void) async -> String {
        do { try await body() }
        catch { let code = (error as? OperationError)?.code; XCTAssertEqual(code, expected); return code?.rawValue ?? "unexpected-error-type" }
        XCTFail("Expected refusal \(expected.rawValue)"); return "unexpected-success"
    }
    private func attach(_ bytes: Data, _ action: T038RoundTripFixture.TextAction, _ suffix: String, _ type: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        attachment.name = action.prefix + "-" + suffix; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func json<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
}
