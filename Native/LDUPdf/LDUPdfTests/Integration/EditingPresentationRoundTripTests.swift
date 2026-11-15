import Foundation
import XCTest
@testable import LDUPdf

/// SOURCE ONLY until the parent runs the six explicit native selectors. These
/// are eighteen independently published positive stages, not six prefix wins.
@MainActor final class EditingPresentationRoundTripTests: XCTestCase {
    private typealias F = T038PresentationRoundTripFixture
    // Only an uncertain teardown retains owners/files. No worker kill or replay.
    private var retainedServices: [ReaderDocumentService] = []

    func testQ2BackgroundAddChangeRemoveThreePublishedCopies() async throws { try await lifecycle(.background, #function) }
    func testQ2WatermarkAddChangeRemoveThreePublishedCopies() async throws { try await lifecycle(.watermark, #function) }
    func testQ2HeaderAddChangeRemoveThreePublishedCopies() async throws { try await lifecycle(.header, #function) }
    func testQ2FooterAddChangeRemoveThreePublishedCopies() async throws { try await lifecycle(.footer, #function) }
    func testQ2PageNumberAddChangeRemoveThreePublishedCopies() async throws { try await lifecycle(.pageNumber, #function) }
    func testQ2BatesAddChangeRemoveThreePublishedCopies() async throws { try await lifecycle(.bates, #function) }

    private final class Record {
        let family: F.Family
        var facts: [String: Any]
        var stages: [[String: Any]] = [], artifacts: [[String: Any]] = []
        var phase = "fixture-not-created"
        init(_ family: F.Family, method: String) {
            self.family = family
            facts = ["schemaVersion": 1, "caseKey": family.rawValue, "templateKind": family.rawValue,
                "nativeTestIdentifier": "LDUPdfTests/EditingPresentationRoundTripTests/" + method,
                "plannedStageCaseIDs": (1...3).map { family.caseID($0) },
                "nativeOutcome": "NOT_INFERRED: consult actual XCTest result, never phase/end/receipt",
                "sourceAuthorshipStatus": "SOURCE_PREPARED_ONLY; parent owns compile/native/external qualification",
                "tileClaim": "firstReadable admission, dimensions and binding only; no service RGBA correctness claim",
                "publisherReceipt": "NOT_EXPOSED by ordinary saveCopy; no atomic-publication receipt invented",
                "newCurrentWorkerID": "NOT_EXPOSED by ordinary completed host call; normal signed DocumentWorkerClient path",
                "normalSelectedResource": "NONE: closed Helvetica presentation profile; no selected resource required",
                "externalCorpus": "UNRUN; no external consumer or pre-generated SDK golden",
                "importedSelectionChangeRemove": "OPEN; not covered, rejected or retired by these six app-tagged lifecycles",
                "fullPermissionSignatureCancelMatrix": "OPEN; prepare/policy/normal worker protections only",
                "allQ2Accepted": false, "automaticRollbackOrReplay": false]
        }
    }
    private struct Context {
        let session: DocumentSession, data: Data, selection: SelectionContext
        let tokens: [SelectionToken], handle: SessionSelectionHandle
        let metadata: MetadataFieldsValue
        let facts: [String: Any]
    }

    private func lifecycle(_ family: F.Family, _ method: String) async throws {
        let record = Record(family, method: method)
        let intent = try JSONSerialization.data(withJSONObject: F.intent(family), options: [.sortedKeys, .prettyPrinted])
        capture(intent, record, "literal-intent.json", "public.json")
        defer {
            record.facts["phase"] = record.phase
            record.facts["stageReceipts"] = record.stages
            record.facts["artifacts"] = record.artifacts
            record.facts["publishedPositiveStageCount"] = record.stages.filter { $0["publicationSHA256"] != nil }.count
            attachJSON(record.facts, record, "partial-or-final-summary.json")
        }
        do {
            let files = try await Task.detached { try F.make() }.value
            let root = files.root.appendingPathComponent("host-store")
            let service: ReaderDocumentService
            do { service = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient()) }
            catch { try await Task.detached { try files.finish() }.value; throw error }
            addTeardownBlock { @MainActor [self] in
                do {
                    try await service.finish()
                    guard service.client.foundationDrained, !service.cleanupUncertain else { throw OperationError(code: .recoveryRequired) }
                    try await Task.detached {
                        try F.require(Data(contentsOf: files.sourceURL) == files.source)
                        try files.finish()
                    }.value
                } catch {
                    retainedServices.append(service)
                    XCTFail("Presentation teardown uncertain: retained owner and all owned files; no force cleanup")
                    throw error
                }
            }
            let disk = try await read(files.sourceURL)
            try F.require(disk == files.source)
            capture(disk, record, "SOURCE-R0.pdf", "com.adobe.pdf")
            record.facts["originalInput"] = ["sha256": F.hash(disk), "byteCount": disk.count, "sourceMode": "0400 fixture-owned read-only leaf"]
            let sourceMode = try await Task.detached { (try FileManager.default.attributesOfItem(atPath: files.sourceURL.path)[.posixPermissions] as? NSNumber)?.intValue }.value
            try F.require(sourceMode == 0o400)
            record.phase = "R0-ordinary-source-open"
            let r0 = try await service.open(.init(id: UUID(), selectedURL: files.sourceURL, role: .sourceRead))
            record.phase = "R0-firstReadable-and-actual-read-only-inspection"
            let original = try await context(service, r0)
            try F.require(original.data == disk)
            record.facts["R0"] = original.facts
            let id = UUID(), selectedPages = F.ordinals.map { r0.pageIDs[$0] }
            let tag = PresentationTagValue(elementID: id, kind: family.kind).rawValue
            let sourceObservation = try await Task.detached { try F.check(disk, original: disk, family: family, stage: 0, tag: tag) }.value
            captureJSON(sourceObservation, record, "SOURCE-R0-observation.json")
            let first = F.spec(family, stage: 1, pages: selectedPages, id: id)
            let second = F.spec(family, stage: 2, pages: selectedPages, id: id)
            // No previous for ADD: R0 has no tagged element. Source must have
            // actually passed reader + worker inspection + independent audit.
            let add = try command(r0, .setPresentation(spec: first), previous: nil)
            let r1 = try await stage(service, files, family, 1, base: original, proposed: add,
                expected: first, priorSpec: nil, tag: tag, record: record)
            let actualR1 = try await context(service, r1)
            let previousR1 = try await boundPrevious(service, actualR1, files, family, stage: 1, retainedIntent: first, tag: tag, record: record)

            // Isolated deep-payload negative: BOTH outer and command expected
            // revision remain actual R1. Only previous.binding.revision is R0.
            // All other previous fields come from validated actual saved R1.
            let staleR0 = try PresentationElement(spec: previousR1.spec,
                binding: .init(sessionID: previousR1.binding.sessionID, revisionID: try XCTUnwrap(r0.currentRevisionID)), origin: previousR1.origin)
            let staleChange = try command(r1, .setPresentation(spec: second), previous: staleR0)
            try await staleControl(service, files, current: actualR1, command: staleChange,
                label: "R1-current-envelope-previous-binding-only-R0", record: record)
            let change = try command(r1, .setPresentation(spec: second), previous: previousR1)
            let r2 = try await stage(service, files, family, 2, base: actualR1, proposed: change,
                expected: second, priorSpec: first, tag: tag, record: record)
            let actualR2 = try await context(service, r2)
            let previousR2 = try await boundPrevious(service, actualR2, files, family, stage: 2, retainedIntent: second, tag: tag, record: record)
            let staleRemove = try command(r2, .removePresentation(elementID: id), previous: previousR1)
            try await staleControl(service, files, current: actualR2, command: staleRemove,
                label: "R2-current-envelope-actual-historical-R1-previous", record: record)
            let remove = try command(r2, .removePresentation(elementID: id), previous: previousR2)
            let r3 = try await stage(service, files, family, 3, base: actualR2, proposed: remove,
                expected: nil, priorSpec: second, tag: tag, record: record)
            let actualR3 = try await context(service, r3)
            try F.require(r3.revisions.count == r0.revisions.count + 3)
            try F.require(record.stages.count == 3 && record.stages.allSatisfy { $0["publicationSHA256"] != nil && $0["reopenedSHA256"] != nil })
            record.facts["finalCanonicalSHA256"] = F.hash(actualR3.data)
            record.facts["sourceFinalSHA256"] = F.hash(try await read(files.sourceURL))
            let finalSourceMode = try await Task.detached { (try FileManager.default.attributesOfItem(atPath: files.sourceURL.path)[.posixPermissions] as? NSNumber)?.intValue }.value
            try F.require(finalSourceMode == 0o400)
            record.facts["sourceReadOnlyModePreserved"] = finalSourceMode == sourceMode
            record.facts["allOwnedFiles"] = try await inventory(files.root)
            record.facts["commonControls"] = ["history": "R2 and R3 exact undo/redo plus current selection generation",
                "stale": "two current-envelope previous payload negatives followed by real matched-current commits",
                "saveSafety": "R1 existing output + source + symlink alias; all stages source integrity",
                "notPositiveCases": "These common controls add zero to the 18 positive stage count"]
            record.phase = "assertion-body-returned; consult-XCTest-not-this-phase"
        } catch {
            record.facts["errorCode"] = (error as? OperationError)?.code.rawValue ?? "NON_OPERATION_ERROR_consult_XCTest_compiler_or_runtime_diagnostics"
            record.facts["failedPhase"] = record.phase
            record.facts["replacementCompleted"] = false
            record.facts["savedPriorStagesRetainedUntilDrainedTeardown"] = true
            throw error
        }
    }

    private func stage(_ service: ReaderDocumentService, _ files: F.Files, _ family: F.Family, _ number: Int,
                       base: Context, proposed: EditorCommand, expected: PresentationSpecValue?, priorSpec: PresentationSpecValue?,
                       tag: String, record: Record) async throws -> DocumentSession {
        let role = "R\(number)", caseID = family.caseID(number), envelopeID = UUID()
        let slot = record.stages.count
        var facts: [String: Any] = ["stageCaseID": caseID, "caseKey": family.rawValue, "templateKind": family.rawValue,
            "role": role, "tag": tag, "request": try json(proposed.request), "actualOptionsBinding": try json(proposed.binding),
            "options": try json(presentationOptions(proposed)), "originalInputSHA256": F.hash(files.source),
            "originalInputByteCount": files.source.count, "baseCanonicalSHA256": F.hash(base.data),
            "expectedPerPageLabels": F.labels(family, stage: number), "privatePublisherReceipt": "NOT_EXPOSED",
            "hostApplyEnvelopeOperationID": envelopeID.uuidString,
            "nativeOutcome": "NOT_INFERRED; actual XCTest only"]
        record.stages.append(facts)
        defer { record.stages[slot] = facts; attachJSON(facts, record, role + "-" + caseID + "-receipt.json") }
        func phase(_ value: String) { record.phase = role + "-" + value; facts["phase"] = record.phase; record.stages[slot] = facts }
        phase("signature-permission-prepare")
        guard case .prepared(let warning) = try await call(service, base.session, .prepare(proposed)) else { throw OperationError(code: .verificationFailed) }
        facts["signatureWarningPresent"] = warning != nil
        try F.require(warning == nil)
        let prepared = try await service.snapshot(session: base.session.sessionID)
        try F.require(prepared == base.session)
        #if DEBUG
        facts["beforeApplyClient"] = clientFacts(try service.client.qualificationSnapshot())
        #endif
        phase("ordinary-apply-SDK-mutation-reader-admission-verified-store-commit")
        // Existing public host call includes SDK mutation AND normal reader
        // candidate admission. Internal subphase is NOT_EXPOSED on error; parent
        // must retain worker log/xcresult instead of inventing an SDK outcome.
        guard case .committed(let edited, let delta) = try await call(service, base.session, .apply(proposed, consent: nil), operationID: envelopeID) else { throw OperationError(code: .verificationFailed) }
        facts["internalFailureSubphase"] = "NOT_EXPOSED; normal host returned actual verified commit"
        let revisionID = try XCTUnwrap(edited.currentRevisionID), baseID = try XCTUnwrap(base.session.currentRevisionID)
        let revision = try XCTUnwrap(edited.revisions.first { $0.revisionID == revisionID })
        let canonical = try await bytes(service, edited)
        capture(canonical, record, role + "-" + caseID + "-CANONICAL.pdf", "com.adobe.pdf")
        facts["actualCommitRevision"] = try json(revision)
        facts["canonicalSHA256"] = F.hash(canonical); facts["canonicalByteCount"] = canonical.count
        facts["delta"] = try json(delta)
        try F.require(revisionID != baseID && revision.parentRevisionID == baseID && revision.triggeringOperationID == proposed.request.operationID)
        try F.require(revision.verificationState == .verified && revision.contentHash == F.hash(canonical) && revision.byteCount == Int64(canonical.count))
        try F.require(edited.dirty && edited.revisions.count == base.session.revisions.count + 1)
        try F.require(edited.pageIDs == base.session.pageIDs && edited.sourceIdentity == base.session.sourceIdentity && edited.permissionSnapshot == base.session.permissionSnapshot)
        try F.require(delta.baseRevisionID == baseID && delta.newRevisionID == revisionID && delta.undoRevisionID == baseID)
        let selected = F.ordinals.map { base.session.pageIDs[$0] }
        try F.require(delta.affectedPageIDs == selected)
        facts["deltaPageIDsExpectedInDeclaredOrder"] = try json(selected)
        try F.require(delta.preservationReport.lost.isEmpty && delta.warnings.isEmpty)
        try F.require(Set(delta.preservationReport.preserved) == Set([PreservationAspect.pageOrder, .annotations, .forms, .links, .metadata, .permissions]))
        #if DEBUG
        facts["afterApplyClient"] = clientFacts(try service.client.qualificationSnapshot())
        #endif
        phase("committed-current-inspection-and-independent-oracles")
        let committedContext = try await context(service, edited)
        facts["currentContext"] = committedContext.facts
        let observation = try await Task.detached { try F.check(canonical, original: files.source, family: family, stage: number, tag: tag) }.value
        captureJSON(observation, record, role + "-canonical-observation.json")
        // Original cache handle MUST retire on commit, even though its page
        // membership and content shape can appear unchanged.
        facts["priorSelectionHandleRefusal"] = try await refusal(.revisionConflict) {
            try await service.store.validateSelection(base.tokens[0], handle: base.handle)
        }
        var publishSession = edited
        if number >= 2 {
            phase("exact-user-undo-redo-and-selection-generation")
            let undone = try await service.undo(session: edited.sessionID, revision: revisionID, redo: false, operationID: UUID())
            let undoContext = try await context(service, undone)
            try F.require(undone.currentRevisionID == baseID && undoContext.data == base.data && undone.dirty == base.session.dirty)
            try F.require(undoContext.metadata == base.metadata)
            facts["commitHandleRefusedAfterUndo"] = try await refusal(.revisionConflict) {
                try await service.store.validateSelection(committedContext.tokens[0], handle: committedContext.handle)
            }
            // Actual semantic content of the restored revision, not generated
            // expected bytes. R2 undo is R1; R3 undo is R2.
            let restoredStage = number - 1
            let undoBytes = undoContext.data
            let undoObservation = try await Task.detached { try F.check(undoBytes, original: files.source, family: family, stage: restoredStage, tag: tag) }.value
            captureJSON(undoObservation, record, role + "-undo-observation.json")
            let redone = try await service.undo(session: undone.sessionID, revision: baseID, redo: true, operationID: UUID())
            let redoContext = try await context(service, redone)
            try F.require(redone.currentRevisionID == revisionID && redoContext.data == canonical && redone.dirty)
            facts["undoHandleRefusedAfterRedo"] = try await refusal(.revisionConflict) {
                try await service.store.validateSelection(undoContext.tokens[0], handle: undoContext.handle)
            }
            // Returning to the same revision must not resurrect an older cached
            // selection-generation handle.
            facts["commitHandleStillRetiredAfterRedo"] = try await refusal(.revisionConflict) {
                try await service.store.validateSelection(committedContext.tokens[0], handle: committedContext.handle)
            }
            facts["history"] = ["undoSHA256": F.hash(undoContext.data), "actualPriorSHA256": F.hash(base.data),
                "redoSHA256": F.hash(redoContext.data), "actualCommitSHA256": F.hash(canonical),
                "undoRevision": try json(undone.currentRevisionID), "redoRevision": try json(redone.currentRevisionID),
                "undoDirty": undone.dirty, "redoDirty": redone.dirty,
                "undoContext": undoContext.facts, "redoContext": redoContext.facts,
                "automaticRollbackOrReplay": false, "exactActualBytesCompared": true]
            publishSession = redone
        } else { facts["history"] = "Actual first commit checked; full exact history controls occur around R2/R3" }
        // Retain this source-bound prior spec fact; previous values were already
        // checked against actual saved paint before this call, never guessed.
        facts["previousRetainedIntent"] = try json(priorSpec)
        facts["currentRetainedIntent"] = try json(expected)
        phase("ordinary-parent-save-new-copy")
        let destination = files.root.appendingPathComponent(role + "-new-copy.pdf"), saveID = UUID(), selectionID = UUID()
        let saved = try await service.saveCopy(session: publishSession.sessionID, revision: revisionID,
            selection: .init(id: selectionID, selectedURL: destination, role: .outputWrite), operationID: saveID)
        let published = try await read(destination)
        capture(published, record, role + "-" + caseID + "-PUBLISHED.pdf", "com.adobe.pdf")
        facts["publicationSHA256"] = F.hash(published); facts["publicationByteCount"] = published.count
        facts["save"] = ["operationID": saveID.uuidString, "selectionID": selectionID.uuidString, "role": "outputWrite",
            "leaf": destination.lastPathComponent, "savedOutputRevision": try json(saved.savedOutputRevisionID),
            "privatePublisherReceipt": "NOT_EXPOSED", "dirty": saved.dirty]
        try F.require(published == canonical && saved.currentRevisionID == revisionID && saved.savedOutputRevisionID == revisionID && !saved.dirty)
        try F.require(service.publicationRequiringInspection == nil)
        let sourceAfterSave = try await read(files.sourceURL)
        try F.require(sourceAfterSave == files.source)
        facts["sourceBeforeAfter"] = ["beforeSHA256": F.hash(files.source), "afterSHA256": F.hash(sourceAfterSave), "unchanged": sourceAfterSave == files.source]
        if number == 1 {
            phase("known-existing-output-original-and-source-alias-nooverwrite-controls")
            let beforeFiles = try await inventory(files.root)
            var codes: [String: String] = [:]
            for (name, url) in [("existingDestination", destination), ("originalSource", files.sourceURL), ("sourceSymlinkAlias", files.aliasURL)] {
                codes[name] = try await refusal(.nameCollision) {
                    _ = try await service.saveCopy(session: saved.sessionID, revision: revisionID,
                        selection: .init(id: UUID(), selectedURL: url, role: .outputWrite), operationID: UUID())
                }
            }
            let afterFiles = try await inventory(files.root), afterSession = try await service.snapshot(session: saved.sessionID)
            let afterSource = try await read(files.sourceURL), afterPublished = try await read(destination)
            try F.require(afterFiles == beforeFiles && afterSession == saved && afterSource == files.source && afterPublished == published)
            facts["noOverwrite"] = ["codes": codes, "beforeOwnedInventory": beforeFiles, "afterOwnedInventory": afterFiles,
                "actualSourceAndOutputAndSessionUnchanged": true]
        }
        phase("published-copy-ordinary-open-firstReadable-inspection")
        let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
        let reopenedContext = try await context(service, reopened)
        try F.require(reopened.sessionID != saved.sessionID && reopened.currentRevisionID != revisionID)
        try F.require(reopenedContext.data == published && reopened.permissionSnapshot == saved.permissionSnapshot)
        try F.require(reopenedContext.metadata == base.metadata)
        facts["newSessionID"] = try json(reopened.sessionID)
        facts["reopenedRevisionID"] = try json(reopened.currentRevisionID)
        facts["reopenedSHA256"] = F.hash(reopenedContext.data); facts["reopenedContext"] = reopenedContext.facts
        let reopenedBytes = reopenedContext.data
        let reopenedObservation = try await Task.detached { try F.check(reopenedBytes, original: files.source, family: family, stage: number, tag: tag) }.value
        captureJSON(reopenedObservation, record, role + "-published-reopen-observation.json")
        // Check disk readback independently of session import/store bytes.
        let finalPublished = try await read(destination), finalSource = try await read(files.sourceURL)
        try F.require(finalPublished == canonical && finalSource == files.source)
        facts["ownedFileInventoryNoOverwrite"] = try await inventory(files.root)
        facts["workerDrained"] = service.client.foundationDrained; facts["cleanupUncertain"] = service.cleanupUncertain
        try F.require(service.client.foundationDrained && !service.cleanupUncertain)
        phase("stage-assertion-body-returned; actual-XCTest-outcome-required")
        return saved
    }

    private func boundPrevious(_ service: ReaderDocumentService, _ current: Context, _ files: F.Files, _ family: F.Family,
                               stage: Int, retainedIntent: PresentationSpecValue, tag: String, record: Record) async throws -> PresentationElement {
        record.phase = "R\(stage)-saved-source-validated-current-previous"
        let actual = try await service.snapshot(session: current.session.sessionID)
        try F.require(actual == current.session && actual.savedOutputRevisionID == actual.currentRevisionID && !actual.dirty)
        let copy = try await read(files.root.appendingPathComponent("R\(stage)-new-copy.pdf"))
        try F.require(copy == current.data)
        let observation = try await Task.detached { try F.check(copy, original: files.source, family: family, stage: stage, tag: tag) }.value
        let actualTags = observation.draws.enumerated().compactMap { index, rows in rows.contains(where: { $0.tag == tag }) ? index : nil }
        try F.require(Set(actualTags) == Set(F.ordinals))
        let actualTag = try PresentationTagValue(rawValue: XCTUnwrap(observation.draws[2].first(where: { $0.tag != nil })?.tag))
        try F.require(actualTag.elementID == retainedIntent.elementID && actualTag.kind == retainedIntent.kind)
        let value = try PresentationElement(spec: retainedIntent,
            binding: .init(sessionID: actual.sessionID, revisionID: try XCTUnwrap(actual.currentRevisionID)), origin: .appCreated(tag: actualTag))
        try value.validate(in: current.selection)
        record.facts["R\(stage)-previousActualSelectorSemanticProof"] = ["previous": try json(value), "savedSourceSHA256": F.hash(copy),
            "readOnlyCurrentInspection": current.facts, "actualTagPageOrdinals": actualTags,
            "styleTextColorPositionComparedToLiteralIntent": true,
            "origin": "Retained original intent accepted ONLY AFTER actual saved-source tag/draw/text/style audit and current typed worker binding",
            "importedOrdinalInvention": false]
        return value
    }

    private func staleControl(_ service: ReaderDocumentService, _ files: F.Files, current: Context, command: EditorCommand,
                              label: String, record: Record) async throws {
        record.phase = label + "-isolated-negative"
        let envelopeID = UUID()
        try F.require(command.binding == OperationSourceBinding(sessionID: current.session.sessionID, revisionID: try XCTUnwrap(current.session.currentRevisionID)))
        let beforeFiles = try await inventory(files.root), beforeSource = try await read(files.sourceURL)
        let before = try await service.snapshot(session: current.session.sessionID)
        #if DEBUG
        let jobsBefore = try service.client.qualificationSnapshot()
        #endif
        var facts: [String: Any] = ["outerExpectedRevision": try json(current.session.currentRevisionID),
            "hostEnvelopeOperationID": envelopeID.uuidString,
            "request": try json(command.request), "actualOptions": try json(presentationOptions(command)),
            "guard": "EditorCommand.wire -> FoundationStageRequest.validateEditing previous.binding equality; host payload admission before native submission; current outer and command revisions",
            "countedAsPositiveStage": false, "phase": record.phase]
        defer { record.facts[label] = facts; attachJSON(facts, record, label + "-control.json") }
        var observed = "UNREACHED"
        do {
            let unexpected = try await call(service, current.session, .apply(command, consent: nil), operationID: envelopeID)
            observed = "UNEXPECTED_SUCCESS"
            if case .committed(let session, let delta) = unexpected {
                facts["unexpectedCommit"] = ["session": try json(session), "delta": try json(delta)]
            }
        } catch { observed = (error as? OperationError)?.code.rawValue ?? "UNEXPECTED_NON_OPERATION_ERROR" }
        facts["actualRefusalCode"] = observed
        try F.require(observed == OperationErrorCode.revisionConflict.rawValue)
        #if DEBUG
        let jobsAfter = try service.client.qualificationSnapshot()
        facts["beforeClient"] = clientFacts(jobsBefore); facts["afterClient"] = clientFacts(jobsAfter)
        // Actual earliest guard is the payload binding check in the host's
        // wire validator. Both envelope bindings were asserted current above.
        // Do not claim a worker/native guard from this host refusal.
        try F.require(jobsAfter.submittedJobs == jobsBefore.submittedJobs)
        #endif
        let after = try await service.snapshot(session: current.session.sessionID)
        let afterData = try await bytes(service, after), afterFiles = try await inventory(files.root), afterSource = try await read(files.sourceURL)
        try F.require(after == before && afterData == current.data && afterFiles == beforeFiles && beforeSource == afterSource && afterSource == files.source)
        // Same actual cached selection remains usable after a refused operation.
        try await service.store.validateSelection(current.tokens[0], handle: current.handle)
        let fresh = try await context(service, after)
        try F.require(fresh.tokens == current.tokens && fresh.metadata == current.metadata)
        try F.require(service.client.foundationDrained && !service.cleanupUncertain)
        facts["canonicalSHA256Before"] = F.hash(current.data); facts["canonicalSHA256After"] = F.hash(afterData)
        facts["beforeOwnedInventory"] = beforeFiles; facts["afterOwnedInventory"] = afterFiles
        facts["sourceHistorySelectionDisplayBindingsAndFullFilesUnchanged"] = true
        facts["phase"] = "negative-returned; matched-current-positive-is-next-real-stage-not-assumed"
    }

    private func context(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Context {
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        try snapshot.validate()
        try F.require(snapshot.pageManifest.pageIDs == session.pageIDs && snapshot.pages.count == 3 && snapshot.permissions == session.permissionSnapshot)
        var tokens: [SelectionToken] = [], tiles: [[String: Any]] = []
        for ordinal in 0..<3 {
            let pageID = session.pageIDs[ordinal]
            let viewport = ReaderRenderRequest(pageID: pageID, pixelWidth: 300, pixelHeight: 400)
            let tile = try await service.renderPage(session: session.sessionID, revision: snapshot.revisionID, viewport: viewport)
            try tile.validate(snapshot: snapshot, viewport: viewport)
            try F.require(tile.rgba.count == 300 * 400 * 4 && tile.rgba != Data(repeating: 255, count: 300 * 400 * 4))
            tiles.append(["ordinal": ordinal, "pageID": try json(pageID), "revision": try json(tile.result.revision),
                "byteCount": tile.rgba.count, "claim": "firstReadable_ADMISSION_ONLY"])
            guard case .presentations(let hits) = try await call(service, session,
                .hit(page: pageID, point: .init(x: Double(30 + 10 * ordinal), y: 35), kind: .presentation)), hits.count == 1 else {
                throw OperationError(code: .verificationFailed)
            }
            let hit = hits[0], token = hit.selector.token
            try F.require(hit.primitive == .path && token.sessionID == session.sessionID && token.revisionID == snapshot.revisionID && token.pageID == pageID)
            try F.require(token.boundingQuads == [quad(x: Double(20 + 10 * ordinal))])
            let fingerprintInput = [snapshot.contentHash, session.sessionID.rawValue.uuidString, snapshot.revisionID.rawValue.uuidString, pageID.rawValue.uuidString].joined(separator: ":")
            try F.require(token.contentFingerprint == F.hash(Data(fingerprintInput.utf8)))
            // Locator stays the actual worker-returned bounded value; no guessed
            // ordinal/UUID or source hash enters any previous payload.
            tokens.append(token)
        }
        let selection = SelectionContext(sessionID: session.sessionID, revisionID: snapshot.revisionID,
            pages: tokens.map { .init(pageID: $0.pageID, contentFingerprint: $0.contentFingerprint) })
        for token in tokens { try token.validate(in: selection) }
        let handle = try await service.store.cacheInspection(selection, revision: .init(revisionID: snapshot.revisionID, contentHash: snapshot.contentHash))
        for token in tokens { try await service.store.validateSelection(token, handle: handle) }
        guard case .metadata(let metadata) = try await call(service, session, .metadata) else { throw OperationError(code: .verificationFailed) }
        let current = try await service.snapshot(session: session.sessionID)
        try F.require(current == session && snapshot.contentHash == F.hash(snapshot.readOnlyData))
        var facts: [String: Any] = ["sessionID": try json(session.sessionID), "revisionID": try json(snapshot.revisionID),
            "sourceSHA256": snapshot.contentHash, "byteCount": snapshot.readOnlyData.count,
            "currentPageIDs": try json(snapshot.pageManifest.pageIDs), "actualWorkerPrimitiveTokens": try json(tokens),
            "currentSourceBinding": try json(OperationSourceBinding(sessionID: session.sessionID, revisionID: snapshot.revisionID)),
            "metadata": try json(metadata), "permissions": try json(snapshot.permissions), "tileAdmission": tiles,
            "signature": "Fresh .prepare on every mutation; no consent for unsigned fixture. No nonexistent metadataSignature API claimed.",
            "API": "presentationSnapshot + editor(.hit kind:presentation) + editor(.metadata) + SessionStore.cacheInspection/validateSelection"]
        #if DEBUG
        let client = try service.client.qualificationSnapshot()
        try F.require(client.pendingJobCount == 0 && client.activeConnectionCount == 0 && client.ownedHandleCount == 0)
        facts["clientAtSerialBoundary"] = clientFacts(client)
        #endif
        try F.require(service.client.foundationDrained && !service.cleanupUncertain)
        return Context(session: session, data: snapshot.readOnlyData, selection: selection, tokens: tokens, handle: handle, metadata: metadata, facts: facts)
    }
    private func quad(x: Double) -> PDFQuad {
        .init(lowerLeft: .init(x: x, y: 20), lowerRight: .init(x: x + 40, y: 20), upperRight: .init(x: x + 40, y: 50), upperLeft: .init(x: x, y: 50))
    }
    private func command(_ session: DocumentSession, _ value: EditingCommand, previous: PresentationElement?) throws -> EditorCommand {
        .init(request: .init(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: try XCTUnwrap(session.currentRevisionID),
            command: .content(command: value), idempotencyKey: UUID()), options: .presentation(try .init(previous: previous)))
    }
    private func presentationOptions(_ command: EditorCommand) throws -> PresentationEditingOptions {
        guard case .presentation(let options) = command.options else { throw OperationError(code: .verificationFailed) }; return options
    }
    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput, operationID: UUID = UUID()) async throws -> EditorServiceResult {
        try await service.editor(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID), input: input, operationID: operationID)
    }
    private func bytes(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Data {
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        try snapshot.validate()
        try F.require(snapshot.sessionID == session.sessionID && snapshot.revisionID == session.currentRevisionID && snapshot.contentHash == F.hash(snapshot.readOnlyData))
        return snapshot.readOnlyData
    }
    private func read(_ url: URL) async throws -> Data { try await Task.detached { try Data(contentsOf: url) }.value }
    private func inventory(_ root: URL) async throws -> [String: String] { try await Task.detached { try F.inventory(root) }.value }
    private func refusal(_ expected: OperationErrorCode, _ action: () async throws -> Void) async throws -> String {
        let code: OperationErrorCode?
        do { try await action(); code = nil }
        catch { code = (error as? OperationError)?.code }
        guard code == expected else {
            XCTFail("Expected \(expected.rawValue), observed \(code?.rawValue ?? "success-or-non-operation-error")")
            throw OperationError(code: .verificationFailed)
        }
        return try XCTUnwrap(code).rawValue
    }
    #if DEBUG
    private func clientFacts(_ value: DocumentWorkerClientObservation) -> [String: Any] {
        ["submittedJobs": value.submittedJobs, "pendingJobCount": value.pendingJobCount, "ownedHandleCount": value.ownedHandleCount,
         "activeConnectionCount": value.activeConnectionCount, "activeWorkerProcessIDs": value.activeWorkerProcessIDs,
         "identityClaim": "Normal signed client/peer admission; idle PID array is not invented worker identity"]
    }
    #endif
    private func json<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: [.fragmentsAllowed])
    }
    private func captureJSON<T: Encodable>(_ value: T, _ record: Record, _ role: String) {
        do { capture(try JSONEncoder().encode(value), record, role, "public.json") }
        catch { XCTFail("Cannot encode actual presentation observation") }
    }
    private func attachJSON(_ value: [String: Any], _ record: Record, _ role: String) {
        do { attach(try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .prettyPrinted]), record, role, "public.json") }
        catch { XCTFail("Cannot encode partial presentation receipt") }
    }
    private func capture(_ data: Data, _ record: Record, _ role: String, _ type: String) {
        attach(data, record, role, type)
        record.artifacts.append(["role": role, "filename": record.family.prefix + "-" + role, "sha256": F.hash(data), "byteCount": data.count])
    }
    private func attach(_ data: Data, _ record: Record, _ role: String, _ type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = record.family.prefix + "-" + role; attachment.lifetime = .keepAlways; add(attachment)
    }
}
