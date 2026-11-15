import Darwin
import Foundation
import XCTest
@testable import LDUPdf

/// First Q2 vertical tracer: ordinary host/service -> scheduler/store -> actual
/// signed worker -> parent new-copy publisher -> new ordinary reader session.
/// Source only here; native execution and external paired oracles belong to parent.
@MainActor final class EditingRoundTripTests: XCTestCase {
    func testQ2TextChangePublishesReopensAndRejectsOldRevisionWithoutChangingOriginal() async throws {
        var receipt: [String: Any] = ["caseID": T038RoundTripFixture.caseID,
            "fixtureProfile": "T033/t037-display; subset=false; explicit Andale Mono TrueType",
            "expected": ["oldSelectedText": "OLD_T033", "newSelectedText": T038RoundTripFixture.changedText,
                "unselectedText": ["KEEP_T033", "PAGE2_T033"], "title": "T033 metadata canary",
                "widgetValue": "FORM_T033", "noteContents": "ANNOT_T033"],
            "externalForensics": "UNRUN; parent owns exact attachment Poppler/pypdf and paired negative calibration",
            "publisherReceiptExposedBySaveCopy": false]
        defer {
            do { attach(try JSONSerialization.data(withJSONObject: receipt, options: [.prettyPrinted, .sortedKeys]),
                        suffix: "receipt.json", type: "public.json") }
            catch { XCTFail("Could not encode actual T038 observations") }
        }
        let (files, root, service, original) = try await host()
        let sourceURL = root.appendingPathComponent("original.pdf")
        let destination = root.appendingPathComponent("T038-text-change-new-copy.pdf")
        let sourceBefore = try await Task.detached { try Data(contentsOf: sourceURL) }.value
        XCTAssertEqual(sourceBefore, files.bytes)
        let originalBytes = try await bytes(service, original)
        XCTAssertEqual(originalBytes, sourceBefore)
        let originalObservation = try await Task.detached { try T038RoundTripFixture.observe(sourceBefore) }.value
        receipt["original"] = try json(originalObservation)
        let oldRevision = try XCTUnwrap(original.currentRevisionID)
        let selected = try await hit(service, original, expectedText: "OLD_T033")
        receipt["selectedPageOrdinal"] = try XCTUnwrap(original.pageIDs.firstIndex(of: selected.token.pageID))
        receipt["originalSelection"] = try json(selected.token)

        let font = try await Task.detached {
            try T033FontResource(referenceID: UUID(), bytes: Data(contentsOf:
                URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf")))
        }.value
        XCTAssertEqual(font.bytes.count, 109700)
        attach(font.bytes, suffix: "selected-font.ttf", type: "public.truetype-ttf-font")
        receipt["selectedFont"] = ["referenceID": font.referenceID.uuidString,
            "byteCount": font.bytes.count, "sha256": T033Fixtures.hash(font.bytes)]
        let resource = EditorResource(binding: .init(sessionID: original.sessionID, revisionID: oldRevision),
            purpose: .font, payload: .font(font), displayName: "AndaleMono")
        let request = OperationRequest(operationID: UUID(), sessionID: original.sessionID, expectedRevisionID: oldRevision,
            command: .content(command: .changeText(token: selected.token, text: T038RoundTripFixture.changedText)), idempotencyKey: UUID())
        let proposed = EditorCommand(request: request, options: .text(options: try .init(font: font,
            frame: .init(x: 72, y: 640, width: 300, height: 90)), resource: resource))
        guard case .preview(let preview) = try await call(service, original, .preview(proposed)),
              case .preview(let repeated) = try await call(service, original, .preview(proposed)) else {
            return XCTFail("Actual repeatable selected-font preview required")
        }
        XCTAssertEqual(repeated, preview)
        receipt["preview"] = ["digest": preview.digest, "requestedFont": preview.requestedFont,
            "actualFont": preview.actualFont, "substitutionRequired": preview.substitutionRequired,
            "glyphCount": preview.glyphCount, "lineCount": preview.lineCount, "repeatIdentical": repeated == preview]
        let afterPreview = try await service.snapshot(session: original.sessionID)
        XCTAssertEqual(afterPreview, original)
        let accepted = try proposed.acceptingPreview(preview.digest)
        // This synthetic source has no certificate. Do not invent consent if
        // fresh native policy unexpectedly reports a warning: stop and retain it.
        guard case .prepared(let warning) = try await call(service, original, .prepare(accepted)) else {
            return XCTFail("Actual signature/permission preparation required")
        }
        receipt["signatureWarningPresent"] = warning != nil
        if let warning {
            receipt["signatureWarning"] = ["request": try json(warning.request), "input": try json(warning.input),
                "action": String(describing: warning.action)]
            return XCTFail("Unexpected certificate warning on unsigned fixture; no consent supplied")
        }
        guard case .committed(let edited, let delta) = try await call(service, original, .apply(accepted, consent: nil)) else {
            return XCTFail("Actual canonical commit required")
        }
        let editedRevision = try XCTUnwrap(edited.currentRevisionID)
        let revision = try XCTUnwrap(edited.revisions.first { $0.revisionID == editedRevision })
        XCTAssertNotEqual(editedRevision, oldRevision); XCTAssertTrue(edited.dirty)
        XCTAssertEqual(edited.sourceIdentity, original.sourceIdentity)
        XCTAssertEqual(edited.permissionSnapshot, original.permissionSnapshot)
        XCTAssertEqual(edited.pageIDs, original.pageIDs)
        XCTAssertEqual(revision.parentRevisionID, oldRevision); XCTAssertEqual(revision.verificationState, .verified)
        XCTAssertEqual(revision.triggeringOperationID, request.operationID)
        XCTAssertEqual(delta.baseRevisionID, oldRevision); XCTAssertEqual(delta.newRevisionID, editedRevision)
        XCTAssertEqual(delta.undoRevisionID, oldRevision); XCTAssertEqual(delta.affectedPageIDs, [selected.token.pageID])
        XCTAssertTrue(delta.preservationReport.lost.isEmpty); XCTAssertTrue(delta.warnings.isEmpty)
        XCTAssertEqual(Set(delta.preservationReport.preserved), Set([PreservationAspect.pageOrder,
            .images, .annotations, .forms, .links, .metadata, .permissions]))
        receipt["committedRevision"] = try json(revision)
        receipt["preservationReport"] = try json(delta.preservationReport)
        let committed = try await bytes(service, edited)
        if committed != sourceBefore { attach(committed, suffix: "committed.pdf", type: "com.adobe.pdf") }
        XCTAssertNotEqual(committed, originalBytes)
        XCTAssertEqual(Int64(committed.count), revision.byteCount)
        XCTAssertEqual(T033Fixtures.hash(committed), revision.contentHash)
        let committedObservation = try await Task.detached {
            try T038RoundTripFixture.checkPublished(committed, original: sourceBefore, font: font.bytes)
        }.value
        receipt["committed"] = try json(committedObservation)
        let fresh = try await hit(service, edited, expectedText: T038RoundTripFixture.changedText)
        XCTAssertNotEqual(fresh.token, selected.token)
        receipt["committedSelection"] = try json(fresh.token)

        // Existing current(envelope) and command.binding guards precede snapshot
        // opening/stage creation. Reuse actual old selection/resource/preview.
        let beforeStale = try await Task.detached { try T038RoundTripFixture.inventory(root) }.value
        #if DEBUG
        let beforeStaleJobs = try service.client.qualificationSnapshot().submittedJobs
        #endif
        var staleCodes: [String: String] = [:]
        staleCodes["oldExpectedRevisionAndSelection"] = await refuses(.revisionConflict) {
            _ = try await self.call(service, original, .apply(accepted, consent: nil))
        }
        staleCodes["oldPreviewUnderCurrentEnvelope"] = await refuses(.revisionConflict) {
            _ = try await self.call(service, edited, .preview(proposed))
        }
        staleCodes["oldAcceptedPreviewUnderCurrentEnvelope"] = await refuses(.revisionConflict) {
            _ = try await self.call(service, edited, .apply(accepted, consent: nil))
        }
        receipt["staleRefusalCodes"] = staleCodes
        #if DEBUG
        // Read-only counters on the ordinary client, no qualification request or
        // injected reply. Check before the next legitimate snapshot worker call.
        let afterStaleJobs = try service.client.qualificationSnapshot().submittedJobs
        XCTAssertEqual(afterStaleJobs, beforeStaleJobs)
        receipt["staleWorkerSubmissions"] = ["before": beforeStaleJobs, "after": afterStaleJobs]
        #endif
        let afterStale = try await service.snapshot(session: edited.sessionID)
        let afterStaleBytes = try await bytes(service, afterStale)
        let afterStaleFiles = try await Task.detached { try T038RoundTripFixture.inventory(root) }.value
        XCTAssertEqual(afterStale, edited); XCTAssertEqual(afterStaleBytes, committed)
        XCTAssertEqual(afterStaleFiles, beforeStale)
        receipt["staleSnapshotUnchanged"] = afterStale == edited && afterStaleBytes == committed
        receipt["staleOwnedFilesUnchanged"] = afterStaleFiles == beforeStale

        let undone = try await service.undo(session: edited.sessionID, revision: editedRevision, redo: false, operationID: UUID())
        let undoBytes = try await bytes(service, undone)
        let undoHit = try await hit(service, undone, expectedText: "OLD_T033")
        XCTAssertEqual(undone.currentRevisionID, oldRevision); XCTAssertFalse(undone.dirty)
        XCTAssertEqual(undoBytes, originalBytes)
        let redone = try await service.undo(session: undone.sessionID, revision: XCTUnwrap(undone.currentRevisionID), redo: true, operationID: UUID())
        let redoBytes = try await bytes(service, redone)
        let redoHit = try await hit(service, redone, expectedText: T038RoundTripFixture.changedText)
        XCTAssertEqual(redone.currentRevisionID, editedRevision); XCTAssertTrue(redone.dirty)
        XCTAssertEqual(redoBytes, committed); XCTAssertNotEqual(redoHit.token, selected.token)
        receipt["history"] = ["undoSHA256": T033Fixtures.hash(undoBytes), "redoSHA256": T033Fixtures.hash(redoBytes),
            "undoSelection": try json(undoHit.token), "redoSelection": try json(redoHit.token),
            "undoDirty": undone.dirty, "redoDirty": redone.dirty]

        let saveID = UUID()
        let saved = try await service.saveCopy(session: redone.sessionID, revision: editedRevision,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: saveID)
        let published = try await Task.detached { try Data(contentsOf: destination) }.value
        attach(published, suffix: "published.pdf", type: "com.adobe.pdf")
        XCTAssertEqual(published, committed); XCTAssertEqual(Int64(published.count), revision.byteCount)
        XCTAssertEqual(T033Fixtures.hash(published), revision.contentHash)
        XCTAssertEqual(saved.currentRevisionID, editedRevision); XCTAssertEqual(saved.savedOutputRevisionID, editedRevision)
        XCTAssertFalse(saved.dirty); XCTAssertNil(service.publicationRequiringInspection)
        receipt["save"] = ["operationID": saveID.uuidString, "savedRevisionID": try XCTUnwrap(saved.savedOutputRevisionID).rawValue.uuidString,
            "dirty": saved.dirty, "publicationRequiresInspection": service.publicationRequiringInspection != nil]
        receipt["published"] = try json(try await Task.detached {
            try T038RoundTripFixture.checkPublished(published, original: sourceBefore, font: font.bytes)
        }.value)
        receipt["collisionRefusalCode"] = await refuses(.nameCollision) {
            _ = try await service.saveCopy(session: saved.sessionID, revision: editedRevision,
                selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        }
        let afterCollision = try await Task.detached { try Data(contentsOf: destination) }.value
        let collisionSession = try await service.snapshot(session: saved.sessionID)
        XCTAssertEqual(afterCollision, published); XCTAssertEqual(collisionSession, saved)
        receipt["collisionOutputUnchanged"] = afterCollision == published

        // Same one native owner, newly selected output and a genuinely new
        // ordinary reader session; never return the old in-memory session.
        let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
        XCTAssertNotEqual(reopened.sessionID, saved.sessionID)
        XCTAssertNotEqual(reopened.currentRevisionID, editedRevision)
        let reopenedBytes = try await bytes(service, reopened)
        XCTAssertEqual(reopenedBytes, published)
        XCTAssertEqual(reopened.permissionSnapshot, original.permissionSnapshot)
        let reopenedHit = try await hit(service, reopened, expectedText: T038RoundTripFixture.changedText)
        receipt["reopenedSelection"] = try json(reopenedHit.token)
        receipt["reopened"] = try json(try await Task.detached { try T038RoundTripFixture.observe(reopenedBytes) }.value)
        let sourceAfter = try await Task.detached { try Data(contentsOf: sourceURL) }.value
        XCTAssertEqual(sourceAfter, sourceBefore)
        receipt["sourceAfterSHA256"] = T033Fixtures.hash(sourceAfter)
        receipt["sourceBytesUnchanged"] = sourceAfter == sourceBefore
        XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
    }

    private func host() async throws -> (T033Fixtures, URL, ReaderDocumentService, DocumentSession) {
        let files = try await Task.detached { try T033Fixtures.make(variant: "t037-display", subset: false) }.value
        addTeardownBlock { try await Task.detached { try files.finish() }.value }
        let actualSource = try await Task.detached { try Data(contentsOf: files.root.appendingPathComponent("original.pdf")) }.value
        attach(actualSource, suffix: "original.pdf", type: "com.adobe.pdf")
        // Resolve only the private owned fixture. Foundation may leave /var as
        // an alias that the production O_NOFOLLOW_ANY source open must refuse.
        let root = try await Task.detached { () throws -> URL in
            guard let path = Darwin.realpath(files.root.path, nil) else { throw OperationError(code: .verificationFailed) }
            defer { Darwin.free(path) }
            return URL(fileURLWithPath: String(cString: path), isDirectory: true)
        }.value
        let storeRoot = root.appendingPathComponent("host-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: storeRoot), workspaceURL: storeRoot, client: DocumentWorkerClient())
        // XCTest runs teardown blocks LIFO even after throws/guard exits. Finish
        // drains/closes the actual service before the earlier fixture cleanup.
        addTeardownBlock { try await service.finish() }
        let original = try await service.open(.init(id: UUID(), selectedURL: root.appendingPathComponent("original.pdf"), role: .sourceRead))
        return (files, root, service, original)
    }

    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput) async throws -> EditorServiceResult {
        try await service.editor(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID), input: input, operationID: UUID())
    }

    private func bytes(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Data {
        let revision = try XCTUnwrap(session.currentRevisionID)
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: revision)
        XCTAssertEqual(snapshot.sessionID, session.sessionID); XCTAssertEqual(snapshot.revisionID, revision)
        XCTAssertEqual(snapshot.contentHash, T033Fixtures.hash(snapshot.readOnlyData))
        return snapshot.readOnlyData
    }

    private func hit(_ service: ReaderDocumentService, _ session: DocumentSession, expectedText: String) async throws -> ContentElement {
        guard case .elements(let elements) = try await call(service, session,
            .hit(page: session.pageIDs[0], point: .init(x: 80, y: 704), kind: .text)) else {
            throw OperationError(code: .verificationFailed)
        }
        let element = try XCTUnwrap(elements.first)
        XCTAssertEqual(element.token.sessionID, session.sessionID); XCTAssertEqual(element.token.revisionID, session.currentRevisionID)
        XCTAssertEqual(element.token.pageID, session.pageIDs[0])
        guard case .text(let text) = element.payload else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(text.text, expectedText)
        return element
    }

    private func refuses(_ expected: OperationErrorCode, _ body: () async throws -> Void) async -> String {
        do { try await body() }
        catch {
            let actual = (error as? OperationError)?.code
            XCTAssertEqual(actual, expected)
            return actual?.rawValue ?? "unexpected-error-type"
        }
        XCTFail("Expected stable refusal \(expected.rawValue)")
        return "unexpected-success"
    }

    private func attach(_ data: Data, suffix: String, type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = T038RoundTripFixture.caseID + "-" + suffix
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func json<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }
}
