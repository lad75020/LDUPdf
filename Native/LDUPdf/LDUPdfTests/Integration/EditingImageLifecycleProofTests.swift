import CoreGraphics
import Foundation
import XCTest
@testable import LDUPdf

/// Independent current-envelope Q2-STALE supplement. Existing IMAGE sources,
/// export manifest and saved-PDF qualification remain frozen. Source only until
/// the parent executes these selectors against the ordinary signed worker.
@MainActor final class EditingImageLifecycleProofTests: XCTestCase {
    private typealias F = T038ImageRoundTripFixture
    private enum Case: String, Sendable {
        case historicalToken = "historical-token-remove"
        case addResource = "old-resource-add"
        case replaceResource = "old-resource-replace"
    }
    func testQ2StaleImageTokenCurrentEnvelopeThenFreshTokenRemoveCommits() async throws {
        try await run(.historicalToken, #function)
    }
    func testQ2StaleImageResourceCurrentAddEnvelopeThenFreshResourceCommits() async throws {
        try await run(.addResource, #function)
    }
    func testQ2StaleImageResourceFreshTokenCurrentReplaceEnvelopeThenFreshResourceCommits() async throws {
        try await run(.replaceResource, #function)
    }

    private func run(_ mode: Case, _ method: String) async throws {
        var receipt: [String: Any] = ["schemaVersion": 1, "caseID": "Q2-STALE/" + mode.rawValue,
            "nativeTestIdentifier": "LDUPdfTests/EditingImageLifecycleProofTests/" + method,
            "nativeOutcome": "Consult actual XCTest result; reached-end receipt is not PASS",
            "tileClaim": "Admission, exact binding and dimensions only; no pixel-correctness, UI or performance claim",
            "allQ2Accepted": false, "phase": "fixture-not-created"]
        defer {
            do { attach(try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys, .prettyPrinted]),
                        mode, "receipt.json", "public.json") }
            catch { XCTFail("Cannot attach partial actual lifecycle observations") }
        }
        let files = try await Task.detached { try F.make(.move) }.value
        addTeardownBlock { try await Task.detached { try files.finish() }.value }
        let diskSource = try await read(files.sourceURL)
        XCTAssertEqual(diskSource, files.source)
        attach(diskSource, mode, "actual-selected-SOURCE.pdf", "com.adobe.pdf")
        let store = files.root.appendingPathComponent("host-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: store), workspaceURL: store, client: DocumentWorkerClient())
        // XCTest is LIFO: finish/drain the sole owner before private root removal,
        // also after source admission or any later thrown error.
        addTeardownBlock { try await service.finish() }
        receipt["phase"] = "ordinary-open-and-service-tile-admission"
        let r0 = try await service.open(.init(id: UUID(), selectedURL: files.sourceURL, role: .sourceRead))
        receipt["R0TileAdmission"] = try await readable(service, r0)
        let r0Bytes = try await bytes(service, r0)
        attach(r0Bytes, mode, "actual-R0.pdf", "com.adobe.pdf")
        XCTAssertEqual(r0Bytes, files.source); XCTAssertEqual(diskSource, files.source)
        let oldHit = try await hit(service, r0, point: .init(x: 30, y: 40), bounds: F.quad(20, 30))
        receipt["actualR0Token"] = try json(oldHit.token)
        receipt["R0"] = try json(r0)

        let pngURL = files.root.appendingPathComponent("lifecycle-selected.png")
        let oldResource: EditorResource?
        if mode != .historicalToken {
            // Synchronous SDK encode/write entirely off actor; no CG object
            // crosses this boundary. This is a legal owned selected PNG.
            let png = try await Task.detached {
                let value = try T034Fixture.resource()
                try value.bytes.write(to: pngURL, options: .withoutOverwriting)
                return value.bytes
            }.value
            attach(png, mode, "selected-resource.png", "public.png")
            oldResource = try await resource(r0, pngURL, expected: png, role: "R0Resource", receipt: &receipt)
        } else { oldResource = nil }
        let move = try command(r0, .moveImage(token: oldHit.token, bounds: F.quad(20, 90)))
        try await prepare(service, r0, move)
        receipt["phase"] = "real-R0-to-R1-move"
        let moved = try await commit(service, r0, move, mode, role: "R1", receipt: &receipt)
        let movedBytes = try await bytes(service, moved)
        receipt["R1MoveObservation"] = try json(try await Task.detached {
            try F.check(movedBytes, source: files.source, variant: .move, jpeg: nil)
        }.value)
        let r1 = try await publishReopen(service, moved, files, mode, role: "R1", receipt: &receipt)
        let freshHit = try await hit(service, r1, point: .init(x: 30, y: 100), bounds: F.quad(20, 90))
        receipt["actualR1Token"] = try json(freshHit.token)
        XCTAssertNotEqual(oldHit.token.revisionID, freshHit.token.revisionID)
        XCTAssertEqual(oldHit.token.sessionID, freshHit.token.sessionID)
        XCTAssertEqual(oldHit.token.pageID, freshHit.token.pageID)
        let freshResource: EditorResource?
        if mode != .historicalToken {
            guard case .image(let originalPNG) = try XCTUnwrap(oldResource).payload else { throw OperationError(code: .verificationFailed) }
            let pngAfterMove = try await read(pngURL)
            XCTAssertEqual(pngAfterMove, originalPNG.bytes)
            freshResource = try await resource(r1, pngURL, expected: originalPNG.bytes, role: "R1Resource", receipt: &receipt)
            XCTAssertNotEqual(oldResource?.binding.revisionID, freshResource?.binding.revisionID)
        } else { freshResource = nil }
        let negative = try pairedCommand(mode, r1, token: mode == .historicalToken ? oldHit.token : freshHit.token, resource: oldResource)
        let positive = try pairedCommand(mode, r1, token: freshHit.token, resource: freshResource)
        let current = try XCTUnwrap(r1.currentRevisionID)
        XCTAssertEqual(negative.binding, positive.binding)
        XCTAssertEqual(negative.request.sessionID, r1.sessionID)
        XCTAssertEqual(negative.request.expectedRevisionID, current)
        XCTAssertEqual(positive.request.expectedRevisionID, current)
        receipt["negativeInput"] = try inputFacts(negative, envelope: r1)
        receipt["matchedPositiveInput"] = try inputFacts(positive, envelope: r1)
        receipt["isolatedStaleField"] = mode == .historicalToken ? "payloadToken.revisionID=actual R0; resource=nil" : "resourceBinding.revisionID=actual R0; Add has no token, Replace token=current R1"
        // Legitimate resource preparation and current-selector queries are all
        // BEFORE the negative's jobs/files snapshot. Positive APPLY is after it.
        try await prepare(service, r1, positive)
        let before = try await service.snapshot(session: r1.sessionID)
        let beforeBytes = try await bytes(service, before), beforeSource = try await read(files.sourceURL)
        let beforeFiles = try await inventory(files.root)
        XCTAssertEqual(before, r1); XCTAssertEqual(beforeBytes, movedBytes); XCTAssertEqual(beforeSource, files.source)
        var refusal: [String: Any] = ["beforeSnapshot": try json(before), "beforeCanonicalSHA256": F.hash(beforeBytes),
            "beforeSourceSHA256": F.hash(beforeSource), "beforeOwnedInventory": beforeFiles,
            "expectedCode": OperationErrorCode.revisionConflict.rawValue, "phase": "apply-unreached"]
        #if DEBUG
        let beforeJobs = try service.client.qualificationSnapshot().submittedJobs
        refusal["beforeWorkerJobs"] = beforeJobs
        #else
        XCTFail("Q2-STALE requires DEBUG worker submission observations")
        #endif
        receipt["refusal"] = refusal
        receipt["phase"] = "current-outer-envelope-isolated-stale-input-apply"
        let code = await refuses(.revisionConflict) { _ = try await self.call(service, r1, .apply(negative, consent: nil)) }
        refusal["actualCode"] = code; refusal["phase"] = "actual-apply-returned; post-state-unreached"
        receipt["refusal"] = refusal
        #if DEBUG
        let afterJobs = try service.client.qualificationSnapshot().submittedJobs
        refusal["afterWorkerJobs"] = afterJobs
        XCTAssertEqual(afterJobs, beforeJobs)
        #endif
        let after = try await service.snapshot(session: r1.sessionID)
        let afterBytes = try await bytes(service, after), afterSource = try await read(files.sourceURL)
        let afterFiles = try await inventory(files.root)
        attach(afterBytes, mode, "refused-current-actual-R1.pdf", "com.adobe.pdf")
        XCTAssertEqual(after, before); XCTAssertEqual(afterBytes, beforeBytes)
        XCTAssertEqual(afterSource, beforeSource); XCTAssertEqual(afterFiles, beforeFiles)
        XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
        refusal["afterSnapshot"] = try json(after); refusal["afterCanonicalSHA256"] = F.hash(afterBytes)
        refusal["afterSourceSHA256"] = F.hash(afterSource); refusal["afterOwnedInventory"] = afterFiles
        refusal["noCommitSnapshotCanonicalAndFullFilesUnchanged"] = after == before && afterBytes == beforeBytes && afterFiles == beforeFiles && afterSource == beforeSource
        refusal["workerDrained"] = service.client.foundationDrained
        refusal["phase"] = "refusal-assertions-reached-end; consult-XCTest-result"
        receipt["refusal"] = refusal
        guard code == OperationErrorCode.revisionConflict.rawValue else { throw OperationError(code: .verificationFailed) }
        let unchangedHit = try await hit(service, after, point: .init(x: 30, y: 100), bounds: F.quad(20, 90))
        XCTAssertEqual(unchangedHit, freshHit)
        receipt["postRefusalCurrentHit"] = try json(unchangedHit)
        receipt["phase"] = "matched-current-input-real-R2-apply"
        let r2 = try await commit(service, r1, positive, mode, role: "R2", receipt: &receipt)
        let r2Bytes = try await bytes(service, r2)
        let action = mode.rawValue
        receipt["R2Observation"] = try await Task.detached {
            try T038ImageLifecycleObservation.check(r2Bytes, moved: movedBytes, action: action)
        }.value
        receipt["R2CurrentHits"] = try await currentHits(service, r2, mode)
        XCTAssertEqual(r2.revisions.count, r0.revisions.count + 2)
        let undone = try await service.undo(session: r2.sessionID, revision: XCTUnwrap(r2.currentRevisionID), redo: false, operationID: UUID())
        let undoBytes = try await bytes(service, undone)
        XCTAssertEqual(undoBytes, movedBytes); XCTAssertEqual(undone.currentRevisionID, r1.currentRevisionID)
        XCTAssertEqual(undone.savedOutputRevisionID, r1.savedOutputRevisionID); XCTAssertFalse(undone.dirty)
        let redone = try await service.undo(session: undone.sessionID, revision: XCTUnwrap(undone.currentRevisionID), redo: true, operationID: UUID())
        let redoBytes = try await bytes(service, redone)
        XCTAssertEqual(redoBytes, r2Bytes); XCTAssertEqual(redone.currentRevisionID, r2.currentRevisionID); XCTAssertTrue(redone.dirty)
        receipt["explicitPositiveHistory"] = ["undoSnapshot": try json(undone), "redoSnapshot": try json(redone),
            "undoSHA256": F.hash(undoBytes), "redoSHA256": F.hash(redoBytes)]
        _ = try await publishReopen(service, redone, files, mode, role: "R2", receipt: &receipt)
        let sourceAfter = try await read(files.sourceURL)
        XCTAssertEqual(sourceAfter, files.source)
        XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
        receipt["sourceAfterSHA256"] = F.hash(sourceAfter)
        receipt["workerDrained"] = service.client.foundationDrained
        receipt["phase"] = "assertion-body-reached-end; consult-XCTest-result"
    }

    private func pairedCommand(_ mode: Case, _ session: DocumentSession, token: SelectionToken, resource: EditorResource?) throws -> EditorCommand {
        if mode == .historicalToken { return try command(session, .removeElement(token: token)) }
        guard case .image(let image) = try XCTUnwrap(resource).payload else { throw OperationError(code: .verificationFailed) }
        let value: EditingCommand = mode == .addResource
            ? .addImage(pageID: session.pageIDs[0], bounds: F.quad(140, 30), resourceID: image.resourceID)
            : .replaceImage(token: token, resourceID: image.resourceID)
        return try command(session, value, resource: resource)
    }
    private func command(_ session: DocumentSession, _ value: EditingCommand, resource: EditorResource? = nil) throws -> EditorCommand {
        .init(request: .init(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: try XCTUnwrap(session.currentRevisionID),
            command: .content(command: value), idempotencyKey: UUID()), options: .image(resource: resource))
    }
    private func inputFacts(_ command: EditorCommand, envelope: DocumentSession) throws -> [String: Any] {
        var facts: [String: Any] = ["outerSession": try json(envelope.sessionID), "outerRevision": try json(envelope.currentRevisionID),
            "request": try json(command.request), "commandBinding": try json(command.binding)]
        switch command.command {
        case .removeElement(let token), .replaceImage(let token, _): facts["payloadToken"] = try json(token)
        default: facts["payloadToken"] = NSNull()
        }
        if case .image(let resource?) = command.options { facts["resourceBinding"] = try json(resource.binding) }
        else { facts["resourceBinding"] = NSNull() }
        return facts
    }
    private func prepare(_ service: ReaderDocumentService, _ session: DocumentSession, _ command: EditorCommand) async throws {
        guard case .prepared(let warning) = try await call(service, session, .prepare(command)), warning == nil else {
            XCTFail("Unsigned legal fixture must prepare without signature consent"); throw OperationError(code: .verificationFailed)
        }
        let after = try await service.snapshot(session: session.sessionID); XCTAssertEqual(after, session)
    }
    private func commit(_ service: ReaderDocumentService, _ base: DocumentSession, _ command: EditorCommand,
                        _ mode: Case, role: String, receipt: inout [String: Any]) async throws -> DocumentSession {
        guard case .committed(let edited, let delta) = try await call(service, base, .apply(command, consent: nil)) else {
            throw OperationError(code: .verificationFailed)
        }
        // Retain actual SDK/service output before subsequent oracles can throw.
        receipt[role + "Commit"] = ["snapshot": try json(edited), "delta": try json(delta), "command": try json(command.request)]
        let actual = try await bytes(service, edited)
        attach(actual, mode, "actual-" + role + ".pdf", "com.adobe.pdf")
        let id = try XCTUnwrap(edited.currentRevisionID), old = try XCTUnwrap(base.currentRevisionID)
        let revision = try XCTUnwrap(edited.revisions.first { $0.revisionID == id })
        XCTAssertNotEqual(id, old); XCTAssertTrue(edited.dirty)
        XCTAssertEqual(edited.sessionID, base.sessionID); XCTAssertEqual(edited.sourceIdentity, base.sourceIdentity)
        XCTAssertEqual(edited.pageIDs, base.pageIDs); XCTAssertEqual(edited.permissionSnapshot, base.permissionSnapshot)
        XCTAssertEqual(edited.savedOutputRevisionID, base.savedOutputRevisionID)
        XCTAssertEqual(edited.revisions.count, base.revisions.count + 1)
        XCTAssertEqual(revision.parentRevisionID, old); XCTAssertEqual(revision.triggeringOperationID, command.request.operationID)
        XCTAssertEqual(revision.verificationState, .verified); XCTAssertEqual(revision.pageManifest.pageIDs, base.pageIDs)
        XCTAssertEqual(revision.contentHash, F.hash(actual)); XCTAssertEqual(revision.byteCount, Int64(actual.count))
        XCTAssertEqual(delta.baseRevisionID, old); XCTAssertEqual(delta.undoRevisionID, old); XCTAssertEqual(delta.newRevisionID, id)
        XCTAssertEqual(delta.affectedPageIDs, [base.pageIDs[0]])
        XCTAssertTrue(delta.affectedResourceIDs.isEmpty); XCTAssertTrue(delta.warnings.isEmpty); XCTAssertTrue(delta.preservationReport.lost.isEmpty)
        XCTAssertEqual(Set(delta.preservationReport.preserved), Set([PreservationAspect.pageOrder, .text, .annotations, .forms, .links, .metadata, .permissions]))
        return edited
    }
    private func publishReopen(_ service: ReaderDocumentService, _ session: DocumentSession, _ files: F.Files,
                               _ mode: Case, role: String, receipt: inout [String: Any]) async throws -> DocumentSession {
        let canonical = try await bytes(service, session), revision = try XCTUnwrap(session.currentRevisionID)
        let destination = files.root.appendingPathComponent(role + "-new-copy.pdf")
        let saved = try await service.saveCopy(session: session.sessionID, revision: revision,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        let published = try await read(destination)
        attach(published, mode, role + "-published.pdf", "com.adobe.pdf")
        receipt[role + "Publication"] = ["snapshot": try json(saved), "sha256": F.hash(published), "byteCount": published.count,
            "publisherReceipt": "private receipt not exposed by saveCopy"]
        XCTAssertEqual(published, canonical); XCTAssertEqual(saved.currentRevisionID, revision)
        XCTAssertEqual(saved.savedOutputRevisionID, revision); XCTAssertFalse(saved.dirty); XCTAssertNil(service.publicationRequiringInspection)
        var codes: [String: String] = [:]
        for (label, url) in [("existingDestination", destination), ("sourceSameFile", files.sourceURL)] {
            codes[label] = await refuses(.nameCollision) {
                _ = try await service.saveCopy(session: saved.sessionID, revision: revision,
                    selection: .init(id: UUID(), selectedURL: url, role: .outputWrite), operationID: UUID())
            }
        }
        let after = try await service.snapshot(session: saved.sessionID)
        let reread = try await read(destination), source = try await read(files.sourceURL)
        XCTAssertEqual(after, saved); XCTAssertEqual(reread, published); XCTAssertEqual(source, files.source)
        receipt[role + "CollisionCodes"] = codes
        let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
        XCTAssertNotEqual(reopened.sessionID, saved.sessionID); XCTAssertNotEqual(reopened.currentRevisionID, revision)
        XCTAssertEqual(reopened.permissionSnapshot, saved.permissionSnapshot)
        receipt[role + "ReopenedTileAdmission"] = try await readable(service, reopened)
        let reopenedBytes = try await bytes(service, reopened); XCTAssertEqual(reopenedBytes, published)
        if role == "R1" {
            let current = try await hit(service, reopened, point: .init(x: 30, y: 100), bounds: F.quad(20, 90))
            receipt[role + "ReopenedCurrentHit"] = try json(current)
        } else { receipt[role + "ReopenedCurrentHits"] = try await currentHits(service, reopened, mode) }
        receipt[role + "ReopenedSession"] = try json(reopened)
        XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
        return saved
    }
    private func resource(_ session: DocumentSession, _ url: URL, expected: Data, role: String,
                          receipt: inout [String: Any]) async throws -> EditorResource {
        let selection = FileAccessSelection(id: UUID(), selectedURL: url, role: .sourceRead)
        let binding = OperationSourceBinding(sessionID: session.sessionID, revisionID: try XCTUnwrap(session.currentRevisionID))
        let value = try await EditorResource.read(selection, binding: binding, purpose: .image)
        guard case .image(let image) = value.payload else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(value.binding, binding); XCTAssertEqual(value.purpose, .image)
        XCTAssertEqual(image.bytes, expected); XCTAssertEqual(image.format, .png)
        XCTAssertEqual(image.pixelWidth, 2); XCTAssertEqual(image.pixelHeight, 2)
        let decoded = try await Task.detached { try F.decode(image.bytes) }.value
        XCTAssertEqual(decoded.type, "public.png"); XCTAssertEqual(decoded.topDownRGBA, F.rgba(F.selectedRGB))
        receipt[role] = ["binding": try json(value.binding), "selectionID": selection.id.uuidString, "selectionRole": "sourceRead",
            "purpose": "image", "resourceID": image.resourceID.uuidString, "sha256": F.hash(image.bytes), "actualDecode": try json(decoded)]
        return value
    }
    private func currentHits(_ service: ReaderDocumentService, _ session: DocumentSession, _ mode: Case) async throws -> [String: Any] {
        var result: [String: Any] = [:]
        let retained = try await hit(service, session, point: .init(x: 100, y: 40), bounds: F.quad(80, 30))
        result["retained"] = try json(retained)
        if mode == .historicalToken {
            // The existing single-image inspect route reports no hit as precise
            // unsupportedContent; no synthesized absence token is accepted.
            result["removedPointCode"] = await refuses(.unsupportedContent) {
                _ = try await self.call(service, session, .hit(page: session.pageIDs[0], point: .init(x: 30, y: 100), kind: .image))
            }
        } else {
            result["moved"] = try json(try await hit(service, session, point: .init(x: 30, y: 100), bounds: F.quad(20, 90)))
            if mode == .addResource {
                result["added"] = try json(try await hit(service, session, point: .init(x: 150, y: 40), bounds: F.quad(140, 30)))
            }
        }
        return result
    }
    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput) async throws -> EditorServiceResult {
        try await service.editor(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID), input: input, operationID: UUID())
    }
    private func hit(_ service: ReaderDocumentService, _ session: DocumentSession, point: PDFPoint, bounds: PDFQuad) async throws -> ContentElement {
        guard case .elements(let values) = try await call(service, session, .hit(page: session.pageIDs[0], point: point, kind: .image)),
              values.count == 1, let value = values.first, case .image(let image) = value.payload else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(value.kind, .image); XCTAssertEqual(value.token.sessionID, session.sessionID)
        XCTAssertEqual(value.token.revisionID, session.currentRevisionID); XCTAssertEqual(value.token.pageID, session.pageIDs[0])
        // Image elements carry local unit bounds and a page transform; the
        // actual selector carries page-space bounds. Keep both contracts.
        XCTAssertEqual(value.bounds, PDFQuad(lowerLeft: .init(x: 0, y: 0), lowerRight: .init(x: 1, y: 0),
            upperRight: .init(x: 1, y: 1), upperLeft: .init(x: 0, y: 1)))
        XCTAssertEqual(value.transform, try ContentTransformValue(a: 40, b: 0, c: 0, d: 20,
            tx: bounds.lowerLeft.x, ty: bounds.lowerLeft.y))
        XCTAssertEqual(value.token.boundingQuads, [bounds])
        XCTAssertEqual(image.pixelWidth, 2); XCTAssertEqual(image.pixelHeight, 2)
        let actual = try await bytes(service, session), revision = try XCTUnwrap(session.currentRevisionID)
        let binding = [F.hash(actual), session.sessionID.rawValue.uuidString, revision.rawValue.uuidString,
                       session.pageIDs[0].rawValue.uuidString].joined(separator: ":")
        XCTAssertEqual(value.token.contentFingerprint, F.hash(Data(binding.utf8)))
        XCTAssertTrue(value.token.engineObjectLocator.hasPrefix("t034-image-v1:"))
        return value
    }
    private func bytes(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Data {
        let actual = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        try actual.validate(); XCTAssertEqual(actual.sessionID, session.sessionID); XCTAssertEqual(actual.revisionID, session.currentRevisionID)
        XCTAssertEqual(actual.pageManifest.pageIDs, session.pageIDs); XCTAssertEqual(actual.permissions, session.permissionSnapshot)
        XCTAssertEqual(actual.contentHash, F.hash(actual.readOnlyData)); return actual.readOnlyData
    }
    private func readable(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> [String: Any] {
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        let viewport = ReaderRenderRequest(pageID: session.pageIDs[0], pixelWidth: 200, pixelHeight: 200)
        let tile = try await service.renderPage(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID), viewport: viewport)
        try tile.validate(snapshot: snapshot, viewport: viewport)
        XCTAssertEqual(tile.rgba.count, 200*200*4)
        return ["sessionID": try json(session.sessionID), "revisionID": try json(session.currentRevisionID),
            "width": 200, "height": 200, "byteCount": tile.rgba.count, "rgbaSHA256": F.hash(tile.rgba),
            "claim": "binding/dimensions/admission only; pixels not independently qualified"]
    }
    private func read(_ url: URL) async throws -> Data { try await Task.detached { try Data(contentsOf: url) }.value }
    private func inventory(_ root: URL) async throws -> [String: String] { try await Task.detached { try F.inventory(root) }.value }
    private func refuses(_ expected: OperationErrorCode, _ body: () async throws -> Void) async -> String {
        do { try await body(); XCTFail("Expected precise \(expected.rawValue)"); return "unexpected-success" }
        catch { XCTAssertEqual((error as? OperationError)?.code, expected); return (error as? OperationError)?.code.rawValue ?? "unexpected-error-type" }
    }
    private func attach(_ bytes: Data, _ mode: Case, _ role: String, _ type: String) {
        let value = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        value.name = "T038-image-lifecycle-" + mode.rawValue + "-" + role; value.lifetime = .keepAlways; add(value)
    }
    private func json<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: [.fragmentsAllowed])
    }
}

/// Synchronous graph readback of real accumulated MOVE + matched positive bytes.
/// Only primitive Sendable facts leave this off-actor observer. This supplement
/// makes no new per-variant independent-render or encoded-byte qualification claim.
private nonisolated enum T038ImageLifecycleObservation {
    static func check(_ candidate: Data, moved: Data, action: String) throws -> [String: String] {
        let before = try T034Observation.observe(moved, selectedPage: 0, safePoint: {})
        let after = try T034Observation.observe(candidate, selectedPage: 0, safePoint: {})
        guard before.images.count == 2, before.pages.count == 2, after.pages.count == 2 else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(after.catalog, before.catalog); XCTAssertEqual(after.info, before.info)
        XCTAssertEqual(after.pages[1], before.pages[1])
        XCTAssertEqual(after.pages[0].attributes, before.pages[0].attributes)
        XCTAssertEqual(after.pages[0].geometry, before.pages[0].geometry); XCTAssertEqual(after.pages[0].inheritance, before.pages[0].inheritance)
        for (name, value) in before.pages[0].resources where name != "XObject" && name != "ExtGState" {
            XCTAssertEqual(after.pages[0].resources[name], value)
        }
        guard case .dictionary(let oldStates)? = before.pages[0].resources["ExtGState"],
              case .dictionary(let newStates)? = after.pages[0].resources["ExtGState"] else {
            throw OperationError(code: .verificationFailed)
        }
        // Retain every original state and its alias identity. Only the actual
        // newly generated, used neutral wrapper may be added independently.
        for (name, value) in oldStates { XCTAssertEqual(newStates[name], value) }
        let addedStates = Set(newStates.keys).subtracting(oldStates.keys)
        XCTAssertEqual(addedStates.count, 1)
        for name in addedStates {
            XCTAssertTrue(T034Observation.isDefaultGraphics(try XCTUnwrap(newStates[name])))
            XCTAssertTrue(after.images.contains { $0.defaultGraphicsNames.contains(name) })
        }
        XCTAssertEqual(try stateAliases(moved, names: Set(oldStates.keys)),
                       try stateAliases(candidate, names: Set(oldStates.keys)))
        let allAliases = try stateAliases(candidate, names: Set(newStates.keys))
        for name in addedStates { XCTAssertTrue(Set(try XCTUnwrap(allAliases[name])).isDisjoint(with: oldStates.keys)) }
        guard case .dictionary(let oldX)? = before.pages[0].resources["XObject"],
              case .dictionary(let newX)? = after.pages[0].resources["XObject"] else { throw OperationError(code: .verificationFailed) }
        for (name, value) in oldX { XCTAssertEqual(newX[name], value) }
        let retained: (T034Observation.Layer) -> Bool = { if case .retained = $0 { true } else { false } }
        XCTAssertEqual(after.layers.filter(retained), before.layers.filter(retained))
        let removing = action == "historical-token-remove", adding = action == "old-resource-add"
        let matrices: [[Double]] = removing ? [[40,0,0,20,80,30]] : adding
            ? [[40,0,0,20,20,90], [40,0,0,20,80,30], [40,0,0,20,140,30]]
            : [[40,0,0,20,20,90], [40,0,0,20,80,30]]
        XCTAssertEqual(after.images.count, matrices.count)
        guard after.images.count == matrices.count else { throw OperationError(code: .verificationFailed) }
        for (i, image) in after.images.enumerated() {
            XCTAssertEqual(image.matrix.v.count, 6)
            for (actual, expected) in zip(image.matrix.v, matrices[i]) { XCTAssertEqual(actual, expected, accuracy: 0.000001) }
            XCTAssertEqual(image.crop, T034Observation.unit); XCTAssertEqual(image.width, 2); XCTAssertEqual(image.height, 2)
            if (adding && i == 2) || (!adding && !removing && i == 0) {
                XCTAssertEqual(try image.pixels().bgra, Data([255,0,0,255, 0,0,255,255, 0,255,255,255, 255,255,255,255]))
            } else {
                let original = before.images[removing ? 1 : i]
                XCTAssertEqual(image.payload, original.payload); XCTAssertEqual(image.graph, original.graph)
            }
        }
        return ["canonicalSHA256": T038ImageRoundTripFixture.hash(candidate), "oracle": "literal accumulated geometry/pixels plus preserved CG graph; no new external/render claim"]
    }

    private static func stateAliases(_ bytes: Data, names: Set<String>) throws -> [String: [String]] {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        defer { withExtendedLifetime(document) {} }
        let page = try XCTUnwrap(document.page(at: 1)?.dictionary)
        var resources: CGPDFDictionaryRef?, states: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "ExtGState", &states), let states else {
            throw OperationError(code: .verificationFailed)
        }
        var handles: [String: CGPDFDictionaryRef] = [:]
        for name in names {
            var value: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(states, name, &value), let value else {
                throw OperationError(code: .verificationFailed)
            }
            handles[name] = value
        }
        return handles.mapValues { value in handles.keys.filter { handles[$0] == value }.sorted() }
    }
}
