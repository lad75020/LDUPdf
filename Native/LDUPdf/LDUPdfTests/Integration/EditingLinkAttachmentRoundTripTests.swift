import Foundation
import XCTest
@testable import LDUPdf

/// T038 API qualification sources only. Execute this class in the parent's
/// ordinary signed native lane after source handoff. No UI or authoring changes.
@MainActor final class EditingLinkAttachmentRoundTripTests: XCTestCase {
    private typealias F = T038LinkAttachmentRoundTripFixture
    func testQ2WebAddHTTPPublishesReopens() async throws { try await run(.webAddHTTP, #function) }
    func testQ2WebAddHTTPSPublishesReopens() async throws { try await run(.webAddHTTPS, #function) }
    func testQ2WebChangeHTTPToHTTPSPublishesReopens() async throws { try await run(.webChange, #function) }
    func testQ2WebRemoveCurrentOnlyPublishesReopens() async throws { try await run(.webRemove, #function) }
    func testQ2InternalAddFitPublishesReopens() async throws { try await run(.internalAddFit, #function) }
    func testQ2InternalAddXYZNullZoomPublishesReopens() async throws { try await run(.internalAddXYZ, #function) }
    func testQ2InternalChangeFitToFitPublishesReopens() async throws { try await run(.internalChangeFit, #function) }
    func testQ2InternalChangeXYZToXYZPublishesReopens() async throws { try await run(.internalChangeXYZ, #function) }
    func testQ2InternalRemoveFitPublishesReopens() async throws { try await run(.internalRemoveFit, #function) }
    func testQ2InternalRemoveXYZPublishesReopens() async throws { try await run(.internalRemoveXYZ, #function) }
    func testQ2AttachmentAddUnicodeBinaryPublishesReopens() async throws { try await run(.attachmentAdd, #function) }
    func testQ2AttachmentRemoveCurrentOnlyPublishesReopens() async throws { try await run(.attachmentRemove, #function) }
    func testQ2AttachmentChangeExplicitRemoveThenNewSelectionAddTwoSavedRevisions() async throws { try await run(.attachmentChange, #function) }
    func testQ2AttachmentSecondAddWithLegalR0ResourceRefusesAndKeepsSavedR1Removal() async throws { try await run(.attachmentSecondAddStale, #function) }

    private func run(_ variant: F.Variant, _ method: String) async throws {
        var receipt: [String:Any] = ["schemaVersion": 1, "caseID": variant.caseID, "variantID": variant.variantID,
            "nativeTestIdentifier": "LDUPdfTests/EditingLinkAttachmentRoundTripTests/" + method,
            "sourceLiteralTarget": try json(variant.sourceTarget), "finalLiteralIntent": try json(variant.editedTarget),
            "requestedFixtureFinalLiteralIntent": try json(variant.editedTarget),
            "fixtureProfile": "T038 classic xref, two pages, actual preexisting Note/AP, invisible links, no-AP attachments",
            "publisherReceiptExposedBySaveCopy": false, "allQ2Accepted": false,
            "coverageRole": variant == .attachmentSecondAddStale ? "paired failure control; NOT completed replacement" : "planned positive variant; execution unproven",
            "externalConsumer": "UNRUN; exact actual exported PDFs require independent pypdf/Poppler and calibrated controls",
            "nativeOutcome": "Consult actual XCTest result; a receipt or reached-end phase is not PASS",
            "replacementContract": "Explicit user Remove then Add; separate commits; no atomicity, rollback or replay",
            "phase": "fixture-not-created"]
        var artifacts: [[String:Any]] = []
        defer {
            receipt["artifacts"] = artifacts
            do { attach(try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys, .prettyPrinted]), variant, "receipt.json", "public.json") }
            catch { XCTFail("Cannot attach partial actual link/attachment receipt") }
        }
        let files = try await Task.detached { try F.make(variant) }.value
        addTeardownBlock { try await Task.detached { try files.finish() }.value }
        let sourceOnDisk = try await read(files.sourceURL)
        XCTAssertEqual(sourceOnDisk, files.source)
        capture(sourceOnDisk, variant, "SOURCE.pdf", "com.adobe.pdf", &artifacts)
        if variant.attachment {
            let ownedA = try await read(files.root.appendingPathComponent(F.nameA))
            XCTAssertEqual(ownedA, F.payloadA)
            capture(ownedA, variant, "fixture-owned-A-payload.bin", "public.data", &artifacts)
        }
        let store = files.root.appendingPathComponent("host-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: store), workspaceURL: store, client: DocumentWorkerClient())
        // LIFO: finish/drain the one owner before deleting this private fixture,
        // including open/first-tile failures. No detached task is abandoned.
        addTeardownBlock { try await service.finish() }
        receipt["phase"] = "ordinary-source-open; target-API-unreached"
        let original = try await service.open(.init(id: UUID(), selectedURL: files.sourceURL, role: .sourceRead))
        receipt["phase"] = "source-first-readable-tiles; target-API-unreached"
        let sourceTiles = try await readable(service, original)
        for i in sourceTiles.indices { capture(sourceTiles[i], variant, "SOURCE-native-page\(i+1).rgba", "public.data", &artifacts) }
        let imported = try await bytes(service, original)
        XCTAssertEqual(imported, files.source)
        receipt["sourceObservation"] = try json(try await Task.detached {
            try F.check(imported, source: files.source, variant: variant, expected: variant.sourceTarget)
        }.value)
        receipt["sourceSession"] = try json(original)
        receipt["phase"] = "actual-source-contentInspectSource"
        receipt["sourceHits"] = try await currentHits(service, original, variant, expected: variant.sourceTarget)
        let selected: ContentElement?
        if let expected = variant.sourceTarget {
            selected = try await hit(service, original, page: 0, point: variant.point, expected: expected, bounds: variant.bounds)
        } else { selected = nil }

        if variant.sequential {
            // The paired control selects LEGAL B at R0; the successful workflow
            // creates B's resource binding only AFTER the real R1 removal.
            let oldResource: EditorResource?
            if variant == .attachmentSecondAddStale {
                oldResource = try await resource(service, original, files, variant, useB: true, role: "B-selected-at-R0", artifacts: &artifacts, receipt: &receipt).resource
            } else { oldResource = nil }
            let remove = try command(original, .removeElement(token: XCTUnwrap(selected).token))
            receipt["phase"] = "explicit-user-Remove-R1"
            let r1 = try await stage(service, original, remove, files, variant, expected: nil, baseExpected: variant.sourceTarget,
                sourceTiles: sourceTiles, role: "R1-removal", exerciseHistory: variant != .attachmentSecondAddStale,
                artifacts: &artifacts, receipt: &receipt)
            XCTAssertEqual(r1.revisions.count, original.revisions.count + 1)
            let r1Bytes = try await bytes(service, r1)
            if variant == .attachmentSecondAddStale {
                receipt["phase"] = "failed-second-user-Add; exact-R1-must-remain"
                let stale = try XCTUnwrap(oldResource)
                let add = try attachmentCommand(r1, stale)
                let beforeFiles = try await inventory(files.root)
                #if DEBUG
                let jobs = try service.client.qualificationSnapshot().submittedJobs
                #endif
                let code = await refuses(.revisionConflict) { _ = try await self.call(service, r1, .apply(add, consent: nil)) }
                #if DEBUG
                let afterJobs = try service.client.qualificationSnapshot().submittedJobs
                XCTAssertEqual(afterJobs, jobs)
                receipt["failedSecondAddWorkerSubmissions"] = ["before": jobs, "after": afterJobs]
                #endif
                let after = try await service.snapshot(session: r1.sessionID)
                let actual = try await bytes(service, after), afterFiles = try await inventory(files.root)
                XCTAssertEqual(after, r1); XCTAssertEqual(actual, r1Bytes); XCTAssertEqual(afterFiles, beforeFiles)
                XCTAssertEqual(after.savedOutputRevisionID, r1.currentRevisionID); XCTAssertFalse(after.dirty)
                receipt["failedSecondAdd"] = ["code": code, "resourceBinding": try json(stale.binding),
                    "currentBinding": try json(add.binding), "canonicalSHA256": F.hash(actual),
                    "historyAndFilesUnchanged": after == r1 && actual == r1Bytes && afterFiles == beforeFiles,
                    "replacementCompleted": false, "automaticRollbackOrReplay": false]
                capture(actual, variant, "FAILED-SECOND-ADD-current-R1.pdf", "com.adobe.pdf", &artifacts)
                receipt["failedSecondAddCurrentHits"] = try await currentHits(service, after, variant, expected: nil)
                // No Undo, Redo, restoration or retry occurs after this failure.
            } else {
                let newResource = try await resource(service, r1, files, variant, useB: true, role: "B-selected-after-R1", artifacts: &artifacts, receipt: &receipt)
                let add = try attachmentCommand(r1, newResource.resource)
                receipt["finalLiteralIntent"] = try json(newResource.expectedTarget)
                receipt["phase"] = "explicit-user-new-selection-Add-R2"
                let r2 = try await stage(service, r1, add, files, variant, expected: newResource.expectedTarget, baseExpected: nil,
                    sourceTiles: sourceTiles, role: "R2-replacement-addition", artifacts: &artifacts, receipt: &receipt)
                XCTAssertEqual(r2.revisions.count, original.revisions.count + 2)
                let final = try XCTUnwrap(r2.revisions.first { $0.revisionID == r2.currentRevisionID })
                XCTAssertEqual(final.parentRevisionID, r1.currentRevisionID)
                receipt["replacementHistory"] = ["R0": try json(original.currentRevisionID), "R1": try json(r1.currentRevisionID),
                    "R2": try json(r2.currentRevisionID), "removeOperationID": remove.request.operationID.uuidString,
                    "addOperationID": add.request.operationID.uuidString, "twoExplicitUserActions": true,
                    "newResourceCreatedAtRevision": try json(newResource.resource.binding.revisionID)]
            }
        } else {
            let proposed: EditorCommand
            var expectedTarget = variant.editedTarget
            if variant == .attachmentAdd {
                let value = try await resource(service, original, files, variant, useB: false, role: "A-selected-at-R0", artifacts: &artifacts, receipt: &receipt)
                proposed = try attachmentCommand(original, value.resource)
                expectedTarget = value.expectedTarget
                receipt["finalLiteralIntent"] = try json(expectedTarget)
            } else if variant.action == "REMOVE" {
                proposed = try command(original, .removeElement(token: XCTUnwrap(selected).token))
            } else {
                let target = try linkTarget(XCTUnwrap(variant.editedTarget), original)
                proposed = try command(original, variant.action == "ADD"
                    ? .addLink(pageID: original.pageIDs[0], bounds: variant.bounds, target: target)
                    : .changeLink(token: XCTUnwrap(selected).token, target: target))
            }
            receipt["phase"] = "ordinary-prepare-apply-single-user-action"
            _ = try await stage(service, original, proposed, files, variant, expected: expectedTarget,
                baseExpected: variant.sourceTarget, sourceTiles: sourceTiles, role: "R1-committed", artifacts: &artifacts, receipt: &receipt)
        }
        let sourceAfter = try await read(files.sourceURL)
        XCTAssertEqual(sourceAfter, files.source); XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
        receipt["sourceAfter"] = ["sha256": F.hash(sourceAfter), "byteCount": sourceAfter.count, "unchanged": sourceAfter == files.source]
        receipt["workerDrained"] = service.client.foundationDrained; receipt["cleanupUncertain"] = service.cleanupUncertain
        receipt["phase"] = "assertion-body-reached-end; consult-XCTest-result"
    }

    private func stage(_ service: ReaderDocumentService, _ base: DocumentSession, _ proposed: EditorCommand,
                       _ files: F.Files, _ variant: F.Variant, expected: F.Target?, baseExpected: F.Target?,
                       sourceTiles: [Data], role: String, exerciseHistory: Bool = true,
                       artifacts: inout [[String:Any]], receipt: inout [String:Any]) async throws -> DocumentSession {
        var facts: [String:Any] = ["command": try json(proposed.request), "literalExpectedTarget": try json(expected),
            "baseRevision": try json(base.currentRevisionID), "previewRequired": false, "phase": "prepare-not-reached"]
        receipt[role] = facts
        let baseBytes = try await bytes(service, base)
        guard case .prepared(let warning) = try await call(service, base, .prepare(proposed)) else { throw OperationError(code: .verificationFailed) }
        facts["signatureWarningPresent"] = warning != nil
        facts["phase"] = "actual-prepare-returned; apply-unreached"; receipt[role] = facts
        guard warning == nil else { XCTFail("Unsigned fixture unexpectedly requires signature consent"); throw OperationError(code: .verificationFailed) }
        let prepared = try await service.snapshot(session: base.sessionID)
        XCTAssertEqual(prepared, base)
        guard case .committed(let edited, let delta) = try await call(service, base, .apply(proposed, consent: nil)) else { throw OperationError(code: .verificationFailed) }
        let id = try XCTUnwrap(edited.currentRevisionID), old = try XCTUnwrap(base.currentRevisionID)
        let revision = try XCTUnwrap(edited.revisions.first { $0.revisionID == id })
        XCTAssertNotEqual(id, old); XCTAssertTrue(edited.dirty)
        XCTAssertEqual(edited.sourceIdentity, base.sourceIdentity); XCTAssertEqual(edited.pageIDs, base.pageIDs)
        XCTAssertEqual(edited.permissionSnapshot, base.permissionSnapshot)
        XCTAssertEqual(revision.parentRevisionID, old); XCTAssertEqual(revision.triggeringOperationID, proposed.request.operationID)
        XCTAssertEqual(revision.verificationState, .verified); XCTAssertEqual(revision.pageManifest.pageIDs, base.pageIDs)
        XCTAssertEqual(delta.baseRevisionID, old); XCTAssertEqual(delta.undoRevisionID, old); XCTAssertEqual(delta.newRevisionID, id)
        // Literal intent changes exactly page one. Source inspection found the
        // existing changeLink accessor returns []; do not use that accessor as
        // its own expected oracle or waive this metadata check. Parent must
        // classify the ACTUAL native result after this source lane exits.
        XCTAssertEqual(delta.affectedPageIDs, [base.pageIDs[0]])
        XCTAssertEqual(Set(delta.preservationReport.preserved), Set([PreservationAspect.pageOrder, .text, .images, .forms, .metadata, .permissions]))
        XCTAssertTrue(delta.preservationReport.lost.isEmpty); XCTAssertTrue(delta.warnings.isEmpty)
        let committed = try await bytes(service, edited)
        capture(committed, variant, role + "-CANONICAL.pdf", "com.adobe.pdf", &artifacts)
        XCTAssertNotEqual(committed, baseBytes); XCTAssertEqual(revision.contentHash, F.hash(committed)); XCTAssertEqual(revision.byteCount, Int64(committed.count))
        facts["committedRevision"] = try json(revision); facts["delta"] = try json(delta)
        facts["literalExpectedAffectedPageIDs"] = try json([base.pageIDs[0]])
        facts["phase"] = "actual-commit; current-oracles-unreached"
        receipt[role] = facts // Preserve known actual commit even if a later check throws.
        facts["canonicalObservation"] = try json(try await Task.detached {
            try F.check(committed, source: files.source, variant: variant, expected: expected)
        }.value)
        facts["currentHits"] = try await currentHits(service, edited, variant, expected: expected)
        let currentTiles = try await readable(service, edited)
        checkNativePaint(sourceTiles, currentTiles, variant, expected: expected)
        for i in currentTiles.indices { capture(currentTiles[i], variant, role + "-native-page\(i+1).rgba", "public.data", &artifacts) }

        let beforeFiles = try await inventory(files.root)
        #if DEBUG
        let beforeJobs = try service.client.qualificationSnapshot().submittedJobs
        #endif
        var stale: [String:String] = [:]
        stale["oldExpectedRevision"] = await refuses(.revisionConflict) { _ = try await self.call(service, base, .apply(proposed, consent: nil)) }
        stale["oldCommandUnderCurrentEnvelope"] = await refuses(.revisionConflict) { _ = try await self.call(service, edited, .apply(proposed, consent: nil)) }
        if let oldTarget = baseExpected {
            // This is an actually observed historical token, freshly queried
            // above before mutation by the caller; its exact serialized value
            // is retained by the command for change/remove operations.
            if case .removeElement(let token) = proposed.command {
                let rewrapped = try command(edited, .removeElement(token: token))
                stale["actualOldTokenUnderNewRequestBinding"] = await refuses(.revisionConflict) { _ = try await self.call(service, edited, .apply(rewrapped, consent: nil)) }
            } else if case .changeLink(let token, let target) = proposed.command {
                let rewrapped = try command(edited, .changeLink(token: token, target: target))
                stale["actualOldTokenUnderNewRequestBinding"] = await refuses(.revisionConflict) { _ = try await self.call(service, edited, .apply(rewrapped, consent: nil)) }
            }
            facts["historicalLiteralTarget"] = try json(oldTarget)
        }
        if case .content(let resource?) = proposed.options {
            let rewrapped = try attachmentCommand(edited, resource)
            stale["actualOldResourceUnderNewRequestBinding"] = await refuses(.revisionConflict) { _ = try await self.call(service, edited, .apply(rewrapped, consent: nil)) }
        }
        #if DEBUG
        let afterJobs = try service.client.qualificationSnapshot().submittedJobs
        XCTAssertEqual(beforeJobs, afterJobs); facts["staleWorkerSubmissions"] = ["before": beforeJobs, "after": afterJobs]
        #endif
        let afterStale = try await service.snapshot(session: edited.sessionID), afterFiles = try await inventory(files.root)
        let afterBytes = try await bytes(service, afterStale)
        XCTAssertEqual(afterStale, edited); XCTAssertEqual(afterBytes, committed); XCTAssertEqual(afterFiles, beforeFiles)
        facts["staleCodes"] = stale; facts["staleHistoryAndOwnedFilesUnchanged"] = afterStale == edited && afterBytes == committed && afterFiles == beforeFiles
        // Explicit test-user history on positives only. The paired second-Add
        // failure control performs NO Undo/Redo before or after its failure.
        let redone: DocumentSession
        if exerciseHistory {
            let undone = try await service.undo(session: base.sessionID, revision: id, redo: false, operationID: UUID())
            let undoBytes = try await bytes(service, undone)
            XCTAssertEqual(undoBytes, baseBytes); XCTAssertEqual(undone.currentRevisionID, old); XCTAssertEqual(undone.dirty, base.dirty)
            facts["undoHits"] = try await currentHits(service, undone, variant, expected: baseExpected)
            redone = try await service.undo(session: base.sessionID, revision: old, redo: true, operationID: UUID())
            let redoBytes = try await bytes(service, redone)
            XCTAssertEqual(redoBytes, committed); XCTAssertEqual(redone.currentRevisionID, id); XCTAssertTrue(redone.dirty)
            facts["explicitUserHistory"] = ["undoSHA256": F.hash(undoBytes), "redoSHA256": F.hash(redoBytes), "undoDirty": undone.dirty, "redoDirty": redone.dirty]
            facts["redoHits"] = try await currentHits(service, redone, variant, expected: expected)
        } else {
            redone = edited
            facts["explicitUserHistory"] = "Not exercised in paired failure control; no Undo/Redo, automatic rollback or replay"
        }
        receipt[role] = facts

        let destination = files.root.appendingPathComponent(role + "-new-copy.pdf"), saveID = UUID()
        let saved = try await service.saveCopy(session: redone.sessionID, revision: id,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: saveID)
        let published = try await read(destination)
        capture(published, variant, role + "-ACTUAL-published-reread.pdf", "com.adobe.pdf", &artifacts)
        XCTAssertEqual(published, committed); XCTAssertEqual(F.hash(published), revision.contentHash); XCTAssertEqual(Int64(published.count), revision.byteCount)
        XCTAssertEqual(saved.currentRevisionID, id); XCTAssertEqual(saved.savedOutputRevisionID, id); XCTAssertFalse(saved.dirty)
        XCTAssertNil(service.publicationRequiringInspection)
        facts["save"] = ["operationID": saveID.uuidString, "savedRevision": try json(saved.savedOutputRevisionID),
            "dirty": saved.dirty, "byteCount": published.count, "sha256": F.hash(published), "privatePublisherReceiptExposed": false]
        facts["publishedObservation"] = try json(try await Task.detached {
            try F.check(published, source: files.source, variant: variant, expected: expected)
        }.value)
        var collisions: [String:String] = [:]
        for (label, url) in [("existingDestination", destination), ("sourceSameFile", files.sourceURL)] {
            collisions[label] = await refuses(.nameCollision) {
                _ = try await service.saveCopy(session: saved.sessionID, revision: id,
                    selection: .init(id: UUID(), selectedURL: url, role: .outputWrite), operationID: UUID())
            }
        }
        let alias = files.root.appendingPathComponent(role + "-owned-source-alias.pdf")
        try await Task.detached { try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: files.sourceURL) }.value
        collisions["ownedSourceSymlinkAlias"] = await refuses(.nameCollision) {
            _ = try await service.saveCopy(session: saved.sessionID, revision: id,
                selection: .init(id: UUID(), selectedURL: alias, role: .outputWrite), operationID: UUID())
        }
        try await Task.detached { try FileManager.default.removeItem(at: alias) }.value
        let collisionSession = try await service.snapshot(session: saved.sessionID), collisionOutput = try await read(destination)
        let sourceAfter = try await read(files.sourceURL)
        XCTAssertEqual(collisionSession, saved); XCTAssertEqual(collisionOutput, published); XCTAssertEqual(sourceAfter, files.source)
        facts["collisionCodes"] = collisions; facts["sourceAndExistingOutputUnchanged"] = collisionSession == saved && collisionOutput == published && sourceAfter == files.source
        receipt[role] = facts
        let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
        XCTAssertNotEqual(reopened.sessionID, base.sessionID); XCTAssertNotEqual(reopened.currentRevisionID, id)
        XCTAssertEqual(reopened.permissionSnapshot, base.permissionSnapshot)
        let reopenedTiles = try await readable(service, reopened)
        XCTAssertEqual(reopenedTiles, currentTiles)
        let reopenedBytes = try await bytes(service, reopened); XCTAssertEqual(reopenedBytes, published)
        facts["reopenedHits"] = try await currentHits(service, reopened, variant, expected: expected)
        facts["reopenedSession"] = try json(reopened)
        facts["reopenedSourceSHA256"] = F.hash(reopenedBytes)
        facts["reopenedObservation"] = try json(try await Task.detached {
            try F.check(reopenedBytes, source: files.source, variant: variant, expected: expected)
        }.value)
        XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
        facts["workerDrained"] = service.client.foundationDrained
        facts["phase"] = "stage-assertion-body-reached-end; consult-XCTest-result"
        receipt[role] = facts
        return saved
    }

    func testQ2UnsafeURIHostAdmissionRefusesWithoutWorkerCommitOrPublication() async throws {
        try await guards(uris: ["javascript:alert(1)", "file:///tmp/owned.bin", "data:text/plain,inert", "relative/path", "//example.org"], names: [])
    }
    func testQ2InvalidAttachmentFilenameConstructorRefusesWithoutNativeStage() async throws {
        try await guards(uris: [], names: ["../x", "a/b", "a\\b", "/absolute.bin", "nul\u{0000}.bin", ".hidden", "a%2fb", "a:"])
    }
    private func guards(uris: [String], names: [String]) async throws {
        let variant: F.Variant = .webAddHTTP
        var receipt: [String:Any] = ["variantID": uris.isEmpty ? "Q2-ATTACH-REFUSAL/filename-constructor" : "Q2-WEB-REFUSAL/unsafe-uri",
            "phase": "source-admission; target-guard-unreached", "allQ2Accepted": false]
        defer {
            do { attach(try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys, .prettyPrinted]), variant,
                uris.isEmpty ? "filename-refusal.json" : "URI-refusal.json", "public.json") }
            catch { XCTFail("Cannot attach guard observations") }
        }
        let files = try await Task.detached { try F.make(variant) }.value
        addTeardownBlock { try await Task.detached { try files.finish() }.value }
        let sourceOnDisk = try await read(files.sourceURL)
        XCTAssertEqual(sourceOnDisk, files.source)
        attach(sourceOnDisk, variant, uris.isEmpty ? "filename-control-SOURCE.pdf" : "URI-control-SOURCE.pdf", "com.adobe.pdf")
        let store = files.root.appendingPathComponent("host-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: store), workspaceURL: store, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let original = try await service.open(.init(id: UUID(), selectedURL: files.sourceURL, role: .sourceRead))
        _ = try await readable(service, original)
        _ = try await currentHits(service, original, variant, expected: nil)
        let canonical = try await bytes(service, original), beforeFiles = try await inventory(files.root)
        #if DEBUG
        let jobs = try service.client.qualificationSnapshot().submittedJobs
        #endif
        var codes: [String:String] = [:]
        for uri in uris {
            let value = try command(original, .addLink(pageID: original.pageIDs[0], bounds: variant.bounds, target: .web(url: uri)))
            codes[uri] = await refuses(.unsupportedContent) { _ = try await self.call(service, original, .apply(value, consent: nil)) }
        }
        for (i, name) in names.enumerated() {
            do {
                _ = try SelectedAttachmentResource(descriptor: .init(resourceID: UUID(), fileName: name, declaredBytes: 1), bytes: Data([0]))
                XCTFail("Invalid filename accepted"); codes[String(i)] = "unexpected-success"
            } catch {
                XCTAssertEqual((error as? OperationError)?.code, .unsupportedContent)
                codes[String(i)] = (error as? OperationError)?.code.rawValue ?? "unexpected-error-type"
            }
        }
        #if DEBUG
        let afterJobs = try service.client.qualificationSnapshot().submittedJobs
        XCTAssertEqual(jobs, afterJobs); receipt["workerSubmissions"] = ["before": jobs, "after": afterJobs]
        #endif
        let after = try await service.snapshot(session: original.sessionID), afterFiles = try await inventory(files.root)
        let actual = try await bytes(service, after), source = try await read(files.sourceURL)
        XCTAssertEqual(after, original); XCTAssertEqual(actual, canonical); XCTAssertEqual(afterFiles, beforeFiles); XCTAssertEqual(source, files.source)
        receipt["codes"] = codes; receipt["guardLayer"] = uris.isEmpty ? "constructor-only; NativeStage-not-reached" : "host/wire command admission before NativeStage; submittedJobs checked"
        receipt["sourceSHA256"] = F.hash(source); receipt["canonicalSHA256"] = F.hash(actual)
        receipt["historyFilesAndCanonicalUnchanged"] = after == original && actual == canonical && afterFiles == beforeFiles
        receipt["phase"] = "guard-assertion-body-reached-end; consult-XCTest-result"
        XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
    }

    private func resource(_ service: ReaderDocumentService, _ session: DocumentSession, _ files: F.Files, _ variant: F.Variant,
                          useB: Bool, role: String, artifacts: inout [[String:Any]], receipt: inout [String:Any]) async throws -> (resource: EditorResource, expectedTarget: F.Target) {
        let name = useB ? F.nameB : F.nameA, expected = useB ? F.payloadB : F.payloadA
        let selection = FileAccessSelection(id: UUID(), selectedURL: files.root.appendingPathComponent(name), role: .sourceRead)
        // Capture the selection INPUT before the producer reads it. String
        // equality keeps the logical intent; UTF-16 binds every saved name to
        // the exact selected basename, including filesystem accent spelling.
        let selectedBasename = try XCTUnwrap(selection.selectedURL).lastPathComponent
        let selectedBasenameUTF16 = Array(selectedBasename.utf16)
        XCTAssertEqual(selectedBasename, name)
        receipt[role] = ["requestedFixtureUTF16": Array(name.utf16), "selectedURLBasenameUTF16": selectedBasenameUTF16,
            "phase": "actual-selection-captured-before-EditorResource.read"]
        let binding = OperationSourceBinding(sessionID: session.sessionID, revisionID: try XCTUnwrap(session.currentRevisionID))
        let value = try await EditorResource.read(selection, binding: binding, purpose: .attachment)
        guard case .attachment(let actual) = value.payload else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(actual.bytes, expected); XCTAssertEqual(actual.descriptor.fileName, name)
        XCTAssertEqual(Array(actual.descriptor.fileName.utf16), selectedBasenameUTF16)
        XCTAssertEqual(value.binding, binding); XCTAssertEqual(actual.descriptor.declaredBytes, Int64(expected.count))
        capture(actual.bytes, variant, role + "-payload.bin", "public.data", &artifacts)
        receipt[role] = ["selectionID": selection.id.uuidString, "selectionRole": "sourceRead", "bindingCreationRevision": try json(binding.revisionID),
            "binding": try json(binding), "descriptor": try json(actual.descriptor), "sha256": F.hash(actual.bytes), "byteCount": actual.bytes.count,
            "requestedFixtureUTF16": Array(name.utf16), "selectedURLBasenameUTF16": selectedBasenameUTF16,
            "actualDescriptorUTF16": Array(actual.descriptor.fileName.utf16),
            "logicalNameMatches": selectedBasename == name, "requestedAndSelectedExactUnitsDiffer": Array(name.utf16) != selectedBasenameUTF16,
            "expectedTargetOrigin": "pre-read selected URL basename plus known selected payload; no normalization"]
        // A selected file is a transient resource, never an edit/history step.
        let after = try await service.snapshot(session: session.sessionID); XCTAssertEqual(after, session)
        return (value, .attachment(selectedBasename, expected))
    }
    private func attachmentCommand(_ session: DocumentSession, _ resource: EditorResource) throws -> EditorCommand {
        guard case .attachment(let value) = resource.payload else { throw OperationError(code: .verificationFailed) }
        return try command(session, .addAttachment(pageID: session.pageIDs[0], fileName: value.descriptor.fileName,
            resourceID: value.descriptor.resourceID), resource: resource)
    }
    private func command(_ session: DocumentSession, _ value: EditingCommand, resource: EditorResource? = nil) throws -> EditorCommand {
        .init(request: .init(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: try XCTUnwrap(session.currentRevisionID),
            command: .content(command: value), idempotencyKey: UUID()), options: .content(resource: resource))
    }
    private func linkTarget(_ value: F.Target, _ session: DocumentSession) throws -> LinkTargetValue {
        switch value {
        case .web(let uri): .web(url: uri)
        case .fit(let page): .internal(anchor: ReaderAnchor(fitPageID: session.pageIDs[page]))
        case .xyz(let page, let x, let y): .internal(anchor: ReaderAnchor(pageID: session.pageIDs[page], point: .init(x: x, y: y)))
        case .attachment: throw OperationError(code: .unsupportedContent)
        }
    }
    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput) async throws -> EditorServiceResult {
        try await service.editor(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID), input: input, operationID: UUID())
    }
    private func bytes(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Data {
        let value = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        try value.validate(); XCTAssertEqual(value.sessionID, session.sessionID); XCTAssertEqual(value.revisionID, session.currentRevisionID)
        XCTAssertEqual(value.pageManifest.pageIDs, session.pageIDs); XCTAssertEqual(value.permissions, session.permissionSnapshot)
        XCTAssertEqual(value.contentHash, F.hash(value.readOnlyData)); return value.readOnlyData
    }
    private func hit(_ service: ReaderDocumentService, _ session: DocumentSession, page: Int, point: PDFPoint,
                     expected: F.Target, bounds: PDFQuad? = nil) async throws -> ContentElement {
        // EditorHitKind.link is the existing contentInspect route for BOTH
        // typed link and attachment elements. No new public hit kind is added.
        guard case .elements(let values) = try await call(service, session, .hit(page: session.pageIDs[page], point: point, kind: .link)),
              values.count == 1, let value = values.first else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(value.token.sessionID, session.sessionID); XCTAssertEqual(value.token.revisionID, session.currentRevisionID)
        XCTAssertEqual(value.token.pageID, session.pageIDs[page]); XCTAssertEqual(value.token.boundingQuads, [value.bounds])
        XCTAssertEqual(value.token.contentFingerprint.count, 64); XCTAssertTrue(value.token.engineObjectLocator.hasPrefix("t035:annotation:\(page):"))
        let currentBytes = try await bytes(service, session)
        let actualSourceHash = F.hash(currentBytes)
        let revision = try XCTUnwrap(session.currentRevisionID)
        let bindingText = [actualSourceHash, session.sessionID.rawValue.uuidString,
            revision.rawValue.uuidString, session.pageIDs[page].rawValue.uuidString].joined(separator: ":")
        XCTAssertEqual(value.token.contentFingerprint, F.hash(Data(bindingText.utf8)))
        if let bounds { XCTAssertEqual(value.bounds, bounds) }
        switch expected {
        case .attachment(let name, let payload):
            XCTAssertEqual(value.kind, .attachment)
            guard case .attachment(let descriptor) = value.payload else { throw OperationError(code: .verificationFailed) }
            XCTAssertEqual(descriptor.fileName, name); XCTAssertEqual(descriptor.declaredBytes, Int64(payload.count))
            XCTAssertEqual(Array(descriptor.fileName.utf16), Array(name.utf16))
        default:
            XCTAssertEqual(value.kind, .link)
            guard case .link(let descriptor) = value.payload else { throw OperationError(code: .verificationFailed) }
            XCTAssertEqual(descriptor.target, try linkTarget(expected, session))
        }
        return value
    }
    private func currentHits(_ service: ReaderDocumentService, _ session: DocumentSession, _ variant: F.Variant, expected: F.Target?) async throws -> [String:Any] {
        let old = try await hit(service, session, page: 0, point: .init(x: 60, y: 110), expected: .web(F.oldURI), bounds: F.quad(50, 100, 100, 30))
        let other = try await hit(service, session, page: 0, point: .init(x: 190, y: 110), expected: .web(F.otherURI), bounds: F.quad(180, 100, 80, 30))
        let kept = try await hit(service, session, page: 1, point: .init(x: 210, y: 310), expected: .attachment(F.keptName, F.keptPayload), bounds: F.quad(200, 300, 20, 20))
        var result: [String:Any] = ["oldRetainedLink": try json(old), "otherRetainedLink": try json(other), "page2RetainedAttachment": try json(kept)]
        if let expected {
            result["selected"] = try json(try await hit(service, session, page: 0, point: variant.point, expected: expected, bounds: variant.bounds))
        } else {
            // Traced exact LinkAttachmentService.inspect filter + wire contract:
            // a healthy no-hit is .elements([]), unlike single-image inspection.
            guard case .elements(let values) = try await call(service, session, .hit(page: session.pageIDs[0], point: variant.point, kind: .link)) else { throw OperationError(code: .verificationFailed) }
            XCTAssertTrue(values.isEmpty); result["selectedAbsentAtLiteralPoint"] = values.isEmpty
        }
        return result
    }
    private func readable(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> [Data] {
        let revision = try XCTUnwrap(session.currentRevisionID)
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: revision)
        var pages: [Data] = []
        for page in session.pageIDs {
            let viewport = ReaderRenderRequest(pageID: page, pixelWidth: 300, pixelHeight: 400)
            let tile = try await service.renderPage(session: session.sessionID, revision: revision, viewport: viewport)
            try tile.validate(snapshot: snapshot, viewport: viewport)
            XCTAssertEqual(tile.rgba.count, 300*400*4); XCTAssertNotEqual(tile.rgba, Data(repeating: 255, count: 300*400*4))
            guard tile.rgba.count == 300*400*4, tile.rgba != Data(repeating: 255, count: 300*400*4) else { throw OperationError(code: .verificationFailed) }
            pages.append(tile.rgba)
        }
        XCTAssertEqual(pages.count, 2)
        guard pages.count == 2 else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(pixel(pages[0], x: 210, y: 190), [255, 255, 0, 255], "Actual owned Note/AP is rendered, not silently omitted")
        for page in pages { XCTAssertEqual(pixel(page, x: 20, y: 330), [0, 0, 255, 255], "Actual retained blue path") }
        guard pixel(pages[0], x: 210, y: 190) == [255, 255, 0, 255],
              pages.allSatisfy({ pixel($0, x: 20, y: 330) == [0, 0, 255, 255] }) else { throw OperationError(code: .verificationFailed) }
        return pages
    }
    private func checkNativePaint(_ source: [Data], _ current: [Data], _ variant: F.Variant, expected: F.Target?) {
        XCTAssertEqual(current[1], source[1], "Full unselected native page includes retained attachment marker")
        let beforeMarker: Bool = if case .attachment = variant.sourceTarget { true } else { false }
        let afterMarker: Bool = if case .attachment = expected { true } else { false }
        if beforeMarker == afterMarker { XCTAssertEqual(current[0], source[0], "Full native page includes actual retained Note/AP") }
        else {
            // Only the approved DISPLAY marker's literal 20x20 rectangle may
            // change. Canonical PDF/AP and underlying CG page paint stay exact.
            for y in 0..<400 {
                let row = y*1200
                if (80..<100).contains(y) {
                    XCTAssertEqual(current[0][row..<(row+80)], source[0][row..<(row+80)])
                    XCTAssertEqual(current[0][(row+160)..<(row+1200)], source[0][(row+160)..<(row+1200)])
                    if !afterMarker { XCTAssertEqual(current[0][(row+80)..<(row+160)], Data(repeating: 255, count: 80)) }
                } else { XCTAssertEqual(current[0][row..<(row+1200)], source[0][row..<(row+1200)]) }
            }
        }
        if afterMarker {
            XCTAssertEqual(pixel(current[0], x: 24, y: 86), [0, 0, 255, 255])
            XCTAssertEqual(pixel(current[0], x: 30, y: 90), [255, 255, 255, 255])
            XCTAssertEqual(pixel(current[0], x: 21, y: 90), [255, 255, 255, 255])
        }
    }
    private func pixel(_ data: Data, x: Int, y: Int) -> [UInt8] { let i = y*1200+x*4; return Array(data[i..<i+4]) }
    private func read(_ url: URL) async throws -> Data { try await Task.detached { try Data(contentsOf: url) }.value }
    private func inventory(_ root: URL) async throws -> [String:String] { try await Task.detached { try F.inventory(root) }.value }
    private func refuses(_ code: OperationErrorCode, _ body: () async throws -> Void) async -> String {
        do { try await body(); XCTFail("Expected \(code.rawValue)"); return "unexpected-success" }
        catch { XCTAssertEqual((error as? OperationError)?.code, code); return (error as? OperationError)?.code.rawValue ?? "unexpected-error-type" }
    }
    private func capture(_ bytes: Data, _ variant: F.Variant, _ role: String, _ type: String, _ artifacts: inout [[String:Any]]) {
        attach(bytes, variant, role, type)
        artifacts.append(["role": role, "filename": variant.prefix + "-" + role, "sha256": F.hash(bytes), "byteCount": bytes.count])
    }
    private func attach(_ bytes: Data, _ variant: F.Variant, _ role: String, _ type: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        attachment.name = variant.prefix + "-" + role; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func json<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: [.fragmentsAllowed]) }
}
