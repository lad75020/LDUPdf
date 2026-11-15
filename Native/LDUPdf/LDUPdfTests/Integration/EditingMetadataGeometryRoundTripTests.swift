import Foundation
import XCTest
@testable import LDUPdf

/// SOURCE PREPARED, UNCOMPILED, UNRUN. Exactly six explicit native selectors,
/// 28 separately published metadata profiles + two separately published boxes.
/// A prefix/method return/receipt/phase string is never a native PASS receipt.
@MainActor final class EditingMetadataGeometryRoundTripTests: XCTestCase {
    private typealias F = T038MetadataGeometryRoundTripFixture
    private var retainedServices: [ReaderDocumentService] = []

    func testQ2MetadataTitleSevenPublishedProfiles() async throws { try await metadata(.title, #function) }
    func testQ2MetadataAuthorSevenPublishedProfiles() async throws { try await metadata(.author, #function) }
    func testQ2MetadataSubjectSevenPublishedProfiles() async throws { try await metadata(.subject, #function) }
    func testQ2MetadataKeywordsSevenPublishedProfiles() async throws { try await metadata(.keywords, #function) }
    func testQ2CropOnlySelectedPhysicalThreeThenOnePublishesReopens() async throws { try await run([F.Case(.cropOnly)], #function) }
    func testQ2SizeSeparateSelectedPhysicalThreeThenOnePublishesReopens() async throws { try await run([F.Case(.sizeSeparate)], #function) }

    private final class Record {
        let method: String, plans: [F.Case]
        var phase = "source-prepared-runtime-not-inferred"
        var stages: [[String: Any]] = [], artifacts: [[String: Any]] = [], completed: [String] = []
        init(_ plans: [F.Case], _ method: String) { self.plans = plans; self.method = method }
    }
    private struct Context {
        let session: DocumentSession, data: Data, metadata: MetadataFieldsValue, rawInfo: F.Info
        let contentHash: String
        let geometry: [PageGeometry], tokens: [SelectionToken], handle: SessionSelectionHandle
        let facts: [String: Any]
    }
    private func metadata(_ field: F.Field, _ method: String) async throws {
        try await run(F.Profile.allCases.map { F.Case(field, $0) }, method)
    }
    private func run(_ plans: [F.Case], _ method: String) async throws {
        let record = Record(plans, method)
        var protected: [URL: Data] = [:]
        defer {
            let attempted = Set(record.stages.compactMap { $0["caseID"] as? String })
            let completed = Set(record.completed)
            attachJSON(["schemaVersion": 1, "nativeTestIdentifier": "LDUPdfTests/EditingMetadataGeometryRoundTripTests/" + method,
                "plannedAll30OrderedCaseIDs": F.allCases.map(\.id), "plannedMethodCaseIDs": plans.map(\.id),
                "completedMethodPublicationAndReopenIDs": record.completed, "completedPubCount": record.completed.count,
                "actualPublicationCountIncludingLaterFailedReadback": record.stages.filter { $0["publicationSHA256"] != nil }.count,
                "remainingMethodCaseIDs": plans.filter { !completed.contains($0.id) }.map(\.id),
                "unrunMethodCaseIDs": plans.filter { !attempted.contains($0.id) }.map(\.id),
                "otherMethodsNotObservedByThisInvocation": F.allCases.filter { !plans.map(\.id).contains($0.id) }.map(\.id),
                "phase": record.phase, "stageReceipts": record.stages, "artifacts": record.artifacts,
                "nativeOutcome": "NOT_INFERRED: actual compiler/XCTest/xcresult required",
                "allQ2Accepted": false, "externalConsumers": "UNRUN", "sourceAuthorshipStatus": "SOURCE_PREPARED_UNCOMPILED_UNRUN",
                "noRollbackReplayOrTaskAcceptance": true], record, role: "partial-or-final-summary.json")
        }
        // Declarative inventory is attached BEFORE fixture creation/SDK work.
        try F.require(F.allCases.count == 30 && Set(F.allCases.map(\.id)).count == 30)
        try F.require(F.Field.allCases.count * F.Profile.allCases.count == 28)
        attachJSON(["role": "PLAN_NOT_RUNTIME_PROOF", "plannedAll30OrderedCaseIDs": F.allCases.map(\.id),
            "methodPlans": plans.map { F.intent($0) }, "nativeOutcome": "NOT_INFERRED", "allQ2Accepted": false], record, role: "declared-plan.json")
        // A thrown profile stops THIS method. Completed copies/receipts remain
        // attached; later variants remain unrun, never converted into skips.
        for plan in plans {
            try await stage(plan, record: record, protected: &protected)
        }
        try F.require(record.completed == plans.map(\.id))
        try await unchanged(protected)
        record.phase = "method-body-returned-consult-actual-XCTest"
    }

    private func stage(_ plan: F.Case, record: Record, protected: inout [URL: Data]) async throws {
        let slot = record.stages.count
        var facts: [String: Any] = ["caseID": plan.id, "baseQ2ID": plan.baseID, "literalIntent": F.intent(plan),
            "nativeOutcome": "NOT_INFERRED", "allQ2Accepted": false,
            "appMode": "ordinary unsandboxed main host + existing signed sandboxed single worker; no test executor",
            "metadataInnerSnapshotResourceStale": "NOT_APPLICABLE: setMetadata fields has no inner binding/resource/selector; common parent lifecycle coverage remains separate",
            "geometryInnerSnapshotStale": "NOT_APPLICABLE: setPageCrop and PresentationEditingOptions expose no sourceMediaBox snapshot or inner binding; nil media reads actual current worker source",
            "signatureScope": "PermissionAuthorizer .edit changesPDF on complete typed request; metadata document Info scope has [] affectedPageIDs, never rendered page-one treated as mutation scope",
            "publisherReceipt": "NOT_EXPOSED by ordinary saveCopy", "workerIdentity": "NOT_EXPOSED by completed ordinary call; existing signed client peer checks unchanged",
            "operationEpoch": "NOT_EXPOSED; actual Store inspection handle retirement tested across commit/undo/redo; no fabricated epoch/token",
            "fullPermissionSignatureCancellationMatrix": "OPEN; normal prepare/apply policy and real drain only"]
        record.stages.append(facts)
        func phase(_ value: String) { record.phase = plan.id + ":" + value; facts["phase"] = value; record.stages[slot] = facts }
        defer { record.stages[slot] = facts; attachJSON(facts, record, role: plan.id + "-receipt.json") }
        // Literal expectations are persisted independently BEFORE candidate data.
        attachJSON(F.intent(plan), record, role: plan.id + "-literal-intent.json")
        do {
            phase("fixture-create-and-original-raw-source-validation")
            try await unchanged(protected)
            let files = try await Task.detached { try F.make(plan.source) }.value
            let root = files.root.appendingPathComponent("host-store")
            let service: ReaderDocumentService
            do { service = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient()) }
            catch { try await Task.detached { try files.finish() }.value; throw error }
            // LIFO teardown keeps EVERY published file until actual drain. If
            // finish/drain fails, retain both owner and fixture, never force kill.
            addTeardownBlock { @MainActor [self] in
                do {
                    try await service.finish()
                    try F.require(service.client.foundationDrained && !service.cleanupUncertain)
                    try await Task.detached {
                        try F.require(F.read(files.sourceURL) == files.source)
                        _ = try F.sourceMode(files); try files.finish()
                    }.value
                } catch {
                    retainedServices.append(service)
                    XCTFail("Metadata/geometry teardown uncertain: owner and owned files retained until genuine drain")
                    throw error
                }
            }
            let source = try await read(files.sourceURL), mode = try await Task.detached { try F.sourceMode(files) }.value
            try F.require(source == files.source && mode == 0o400)
            protected[files.sourceURL] = source
            let sourceHash = await digest(source)
            capture(source, record, role: plan.id + "-SOURCE-R0.pdf", type: "com.adobe.pdf", sha256: sourceHash)
            let originalObservation = try await Task.detached { try F.checkSource(source, plan: plan) }.value
            captureJSON(originalObservation, record, role: plan.id + "-SOURCE-R0-observation.json")
            facts["sourceSHA256"] = sourceHash; facts["sourceByteCount"] = source.count
            facts["sourceMode"] = mode; facts["metadataRawBefore"] = try json(originalObservation.info)
            facts["ownedRootMode"] = try await Task.detached { try F.rootMode(files) }.value

            phase("ordinary-open-all-three-pages-firstReadable")
            let opened = try await service.open(.init(id: UUID(), selectedURL: files.sourceURL, role: .sourceRead))
            let before = try await context(service, opened, plan: plan, changed: false)
            try F.require(before.data == source && before.rawInfo == originalObservation.info)
            facts["R0"] = before.facts; facts["originalSession"] = try json(opened)
            facts["sourceScope"] = ["sourceRole": "sourceRead", "inputBookmarkBytes": 0,
                "authority": "one explicit synthetic owned plain URL; no real panel/TCC proof; no directory authority/cache fabricated"]

            let command: EditorCommand
            if plan.field != nil {
                // The current raw Info was compared to the literal source by
                // TWO read paths before building the complete request endstate.
                let fields = try F.request(plan, actual: before.rawInfo)
                command = try makeCommand(opened, .setMetadata(fields: fields), media: nil)
                facts["actualRequestAllFourKnownFields"] = fieldFacts(fields)
                facts["requestKnownEndState"] = plan.expectedKnown
                facts["metadataDisplayProjectionLimit"] = "editor(.metadata) currently CG-direct scalar/[]; PDFKit display may omit empty keys/split Keywords. Raw Info distinguishes nil and present-empty."
            } else {
                let pages = F.ordinals.map { opened.pageIDs[$0] }
                command = try makeCommand(opened, .setPageCrop(pageIDs: pages, cropBox: XCTUnwrap(plan.crop)), media: plan.mediaOption)
                facts["geometryCurrentMediaAuthority"] = ["actualCurrentReaderGeometry": try json(before.geometry),
                    "callerSourceMediaSnapshot": "NOT_A_FIELD", "mediaOption": try json(plan.mediaOption),
                    "rule": "PresentationService.run uses current before.pages[index].geometry[0] when mediaBox nil; explicit side option supplies SIZE only",
                    "expectedSelectionOrder": try json(pages), "contentScalingRequested": false]
            }
            facts["actualCommandRequest"] = try json(command.request)
            switch command.command {
            case .setMetadata: facts["actualCommandKind"] = "setMetadata"
            case .setPageCrop: facts["actualCommandKind"] = "setPageCrop"
            default: throw OperationError(code: .verificationFailed)
            }
            facts["actualPresentationOptions"] = try json(options(command))
            facts["actualCurrentCommandBinding"] = try json(command.binding)
            try F.require(command.binding == OperationSourceBinding(sessionID: opened.sessionID, revisionID: XCTUnwrap(opened.currentRevisionID)))

            phase("actual-prewrite-source-alias-existing-destination-refusals")
            facts["prewriteNoOverwrite"] = try await noOverwrite(service, current: before, files: files,
                destinations: [("existingOwnedCollision", files.collisionURL), ("originalSource", files.sourceURL), ("sourceSymlinkAlias", files.aliasURL)])
            try await unchanged(protected)

            phase("actual-current-full-command-prepare-permission-signature")
            guard case .prepared(let warning) = try await call(service, opened, .prepare(command)) else { throw OperationError(code: .verificationFailed) }
            facts["signatureWarningPresent"] = warning != nil
            try F.require(warning == nil)
            let prepared = try await service.snapshot(session: opened.sessionID)
            try F.require(prepared == opened)
            #if DEBUG
            facts["beforeApplyClient"] = clientFacts(try service.client.qualificationSnapshot())
            #endif
            phase("real-worker-edit-independent-verifier-candidate-admission-store-commit")
            let envelopeID = UUID()
            facts["hostApplyEnvelopeOperationID"] = envelopeID.uuidString
            guard case .committed(let edited, let delta) = try await call(service, opened, .apply(command, consent: nil), operationID: envelopeID) else { throw OperationError(code: .verificationFailed) }
            let canonical = try await bytes(service, edited)
            let canonicalHash = await digest(canonical)
            capture(canonical, record, role: plan.id + "-CANONICAL.pdf", type: "com.adobe.pdf", sha256: canonicalHash)
            facts["canonicalSHA256"] = canonicalHash; facts["canonicalByteCount"] = canonical.count
            facts["actualDelta"] = try json(delta)
            let baseID = try XCTUnwrap(opened.currentRevisionID), newID = try XCTUnwrap(edited.currentRevisionID)
            let revision = try XCTUnwrap(edited.revisions.first { $0.revisionID == newID })
            facts["actualCommitRevision"] = try json(revision)
            try F.require(newID != baseID && canonical != source && canonicalHash != sourceHash)
            try F.require(revision.parentRevisionID == baseID && revision.triggeringOperationID == command.request.operationID
                && revision.verificationState == .verified && revision.contentHash == canonicalHash && revision.byteCount == Int64(canonical.count))
            try F.require(edited.revisions.count == opened.revisions.count + 1 && edited.dirty
                && edited.pageIDs == opened.pageIDs && edited.sourceIdentity == opened.sourceIdentity && edited.permissionSnapshot == opened.permissionSnapshot)
            let expectedAffected = plan.geometry == nil ? [] : F.ordinals.map { opened.pageIDs[$0] }
            try F.require(delta.baseRevisionID == baseID && delta.newRevisionID == newID && delta.undoRevisionID == baseID
                && delta.affectedPageIDs == expectedAffected && delta.affectedResourceIDs.isEmpty && delta.warnings.isEmpty && delta.preservationReport.lost.isEmpty)
            facts["expectedAffectedPageIDsInContractOrder"] = try json(expectedAffected)
            facts["deltaContract"] = "EditorCommand.affectedPages: metadata default []; geometry ordered input; ReaderEditorService constructs EditDelta. Internal one-page metadata display admission is not metadata scope."
            let preserved: Set<PreservationAspect> = plan.geometry == nil ? [.pageOrder, .text, .images, .annotations, .forms, .links, .permissions]
                : [.pageOrder, .text, .images, .annotations, .forms, .links, .metadata, .permissions]
            try F.require(Set(delta.preservationReport.preserved) == preserved)

            phase("actual-canonical-raw-Info-graph-geometry-all-page-RGB-oracles")
            let committed = try await context(service, edited, plan: plan, changed: true)
            facts["committedContext"] = committed.facts
            let observed = try await Task.detached { try F.check(canonical, original: source, plan: plan) }.value
            captureJSON(observed, record, role: plan.id + "-canonical-observation.json")
            facts["metadataRawAfter"] = try json(observed.info)
            try F.require(observed.info == committed.rawInfo)
            let loss = try await Task.detached { try F.catalogLossControl(canonical, original: source, plan: plan) }.value
            capture(loss.bytes, record, role: plan.id + "-ORACLE-LOSS-UNPUBLISHED-catalog.pdf", type: "com.adobe.pdf", sha256: loss.alteredSHA256)
            facts["pairedCatalogLossControl"] = ["role": "ORACLE_LOSS_UNPUBLISHED_NOT_A_STAGE", "originalCanonicalSHA256": loss.originalSHA256,
                "alteredCopySHA256": loss.alteredSHA256, "changedByteCount": loss.changedByteCount, "actualRefusalCode": loss.actualRefusalCode,
                "syntaxAndInfoStillValid": true, "positiveSavedCaseCount": 0,
                "limit": "one private catalog scalar-loss control only; comprehensive external paired-loss calibration remains UNRUN"]
            facts["priorHandleAfterCommit"] = try await retired(service, before)

            phase("exact-canonical-undo-redo-and-retired-inspection-handles")
            let undone = try await service.undo(session: edited.sessionID, revision: newID, redo: false, operationID: UUID())
            let undoContext = try await context(service, undone, plan: plan, changed: false)
            try F.require(undone.currentRevisionID == baseID && undoContext.data == before.data
                && undoContext.rawInfo == before.rawInfo && undoContext.metadata == before.metadata && undone.dirty == opened.dirty)
            facts["commitHandleAfterUndo"] = try await retired(service, committed)
            facts["originalHandleStillRetiredAtSameR0"] = try await retired(service, before)
            let redone = try await service.undo(session: edited.sessionID, revision: baseID, redo: true, operationID: UUID())
            let redoContext = try await context(service, redone, plan: plan, changed: true)
            try F.require(redone.currentRevisionID == newID && redoContext.data == canonical && redoContext.rawInfo == committed.rawInfo
                && redoContext.metadata == committed.metadata && redone.dirty && redone.revisions == edited.revisions)
            facts["undoHandleAfterRedo"] = try await retired(service, undoContext)
            facts["oldCommitHandleStillRetiredAtSameR1"] = try await retired(service, committed)
            facts["history"] = ["undoSHA256": undoContext.contentHash, "actualSourceSHA256": before.contentHash,
                "redoSHA256": redoContext.contentHash, "actualCanonicalSHA256": canonicalHash,
                "undoRevision": try json(undone.currentRevisionID), "redoRevision": try json(redone.currentRevisionID),
                "undoRawInfo": try json(undoContext.rawInfo), "redoRawInfo": try json(redoContext.rawInfo),
                "undoCurrentContext": undoContext.facts, "redoCurrentContext": redoContext.facts, "implicitRollbackReplay": false]

            phase("current-envelope-historical-command-binding-control-not-inner-token")
            facts["genericStaleBindingControl"] = try await staleCommand(service, current: redoContext, historical: command, files: files)
            try await unchanged(protected)

            phase("ordinary-parent-new-copy-publication")
            let saveID = UUID(), selectionID = UUID()
            let saved = try await service.saveCopy(session: redone.sessionID, revision: newID,
                selection: .init(id: selectionID, selectedURL: files.destination, role: .outputWrite), operationID: saveID)
            let published = try await read(files.destination)
            let publishedHash = await digest(published)
            capture(published, record, role: plan.id + "-PUBLISHED.pdf", type: "com.adobe.pdf", sha256: publishedHash)
            facts["publicationSHA256"] = publishedHash; facts["publicationByteCount"] = published.count
            facts["publicationFileMode"] = try await Task.detached { try F.outputMode(files) }.value
            facts["save"] = ["operationID": saveID.uuidString, "selectionID": selectionID.uuidString, "role": "outputWrite", "bookmarkBytes": 0,
                "savedOutputRevisionID": try json(saved.savedOutputRevisionID), "dirty": saved.dirty, "publisherReceipt": "NOT_EXPOSED"]
            try F.require(published == canonical && saved.savedOutputRevisionID == newID && saved.currentRevisionID == newID && !saved.dirty
                && saved.revisions == redone.revisions && saved.pageIDs == redone.pageIDs && saved.sourceIdentity == redone.sourceIdentity)
            try F.require(service.publicationRequiringInspection == nil)
            protected[files.destination] = published
            facts["duplicateActualNewCopyRefusal"] = try await noOverwrite(service, current: try await context(service, saved, plan: plan, changed: true),
                files: files, destinations: [("alreadyPublishedCopy", files.destination)])
            try await unchanged(protected)

            phase("actual-published-copy-fresh-ordinary-open-all-three-pages")
            let fresh = try await service.open(.init(id: UUID(), selectedURL: files.destination, role: .sourceRead))
            let reopened = try await context(service, fresh, plan: plan, changed: true)
            try F.require(fresh.sessionID != saved.sessionID && fresh.currentRevisionID != newID && reopened.data == published
                && fresh.permissionSnapshot == saved.permissionSnapshot && reopened.rawInfo == committed.rawInfo && reopened.metadata == committed.metadata)
            let reobserved = try await Task.detached { try F.check(published, original: source, plan: plan) }.value
            captureJSON(reobserved, record, role: plan.id + "-published-fresh-reopen-observation.json")
            facts["reopenedSHA256"] = reopened.contentHash; facts["freshSessionID"] = try json(fresh.sessionID)
            facts["freshRevisionID"] = try json(fresh.currentRevisionID); facts["freshReopenContext"] = reopened.facts
            facts["freshPageIDs"] = try json(fresh.pageIDs)
            // Publication/reopen must not silently replace/close the CURRENT
            // original editor. Its actual history/binding remains authoritative.
            let current = try await service.snapshot(session: saved.sessionID)
            let currentContext = try await context(service, current, plan: plan, changed: true)
            try F.require(current == saved && currentContext.data == canonical && currentContext.rawInfo == committed.rawInfo)
            facts["originalCurrentAfterPublicationAndFreshReopen"] = currentContext.facts
            let finalSource = try await read(files.sourceURL)
            facts["sourceSHA256After"] = await digest(finalSource)
            facts["finalSourceMode"] = try await Task.detached { try F.sourceMode(files) }.value
            facts["ownedInventory"] = try await inventory(files.root)
            facts["allPriorOwnedOriginalsAndCopiesChecked"] = protected.count
            try await unchanged(protected)
            #if DEBUG
            facts["finalClient"] = clientFacts(try service.client.qualificationSnapshot())
            #endif
            try F.require(service.client.foundationDrained && !service.cleanupUncertain)
            // Finish each owner before the next profile creates another owner.
            // Files persist until teardown, and remain protected by exact bytes.
            try await service.finish()
            try F.require(service.client.foundationDrained && !service.cleanupUncertain)
            record.completed.append(plan.id)
            phase("case-body-returned-native-outcome-still-not-inferred")
        } catch {
            facts["actualErrorCode"] = (error as? OperationError)?.code.rawValue ?? "NON_OPERATION_ERROR_consult_XCTest"
            facts["failedPhase"] = record.phase
            facts["laterMethodProfiles"] = "UNRUN; loop aborts; completed files/attachments remain until actual drained teardown"
            facts["internalSDKOrCandidateFailureSubphase"] = "NOT_EXPOSED by ordinary throwing host call; retain worker diagnostics and xcresult"
            throw error
        }
    }

    private func context(_ service: ReaderDocumentService, _ session: DocumentSession, plan: F.Case, changed: Bool) async throws -> Context {
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        try snapshot.validate()
        let data = snapshot.readOnlyData, actualHash = await digest(snapshot.readOnlyData)
        try F.require(snapshot.sessionID == session.sessionID && snapshot.pageManifest.pageIDs == session.pageIDs && snapshot.pages.count == 3
            && snapshot.permissions == session.permissionSnapshot && snapshot.contentHash == actualHash)
        let raw = try await Task.detached { try F.info(data) }.value
        guard case .metadata(let metadata) = try await call(service, session, .metadata) else { throw OperationError(code: .verificationFailed) }
        try F.require(metadata == F.normalizedDisplay(raw))
        // Actual service cache created by normal admission. No source-profile
        // substitution, synthetic metadata cache, or test-inserted description.
        let cached = try XCTUnwrap(service.metadata(session.sessionID, binding: .init(revisionID: snapshot.revisionID, contentHash: snapshot.contentHash)))
        try F.require(cached.description.manifest == snapshot.pageManifest && cached.description.geometry == snapshot.pages.map(\.geometry))
        var tokens: [SelectionToken] = [], tiles: [[String: Any]] = []
        let hitPoints = [PDFPoint(x: 20, y: 20), .init(x: 50, y: 30), .init(x: 245, y: 325)]
        for ordinal in 0..<3 {
            let expected = changed ? plan.boxes(ordinal: ordinal) : PageGeometry(mediaBox: F.originalBox, cropBox: F.originalBox, rotationDegrees: 0)
            try F.require(snapshot.pages[ordinal].geometry == expected)
            let pageID = session.pageIDs[ordinal]
            let viewport = ReaderRenderRequest(pageID: pageID, pixelWidth: Int(expected.cropBox.width), pixelHeight: Int(expected.cropBox.height))
            let tile = try await service.renderPage(session: session.sessionID, revision: snapshot.revisionID, viewport: viewport)
            try tile.validate(snapshot: snapshot, viewport: viewport)
            try F.require(tile.rgba.count == viewport.byteCount && tile.result.geometry == expected)
            tiles.append(["physicalPage": ordinal + 1, "pageID": try json(pageID), "boundRevision": try json(tile.result.revision),
                "geometry": try json(tile.result.geometry), "byteCount": tile.rgba.count, "claim": "firstReadable admission/dimensions/binding ONLY; no subjective RGBA fidelity claim"])
            guard case .presentations(let hits) = try await call(service, session, .hit(page: pageID, point: hitPoints[ordinal], kind: .presentation)), hits.count == 1 else {
                throw OperationError(code: .verificationFailed)
            }
            let token = hits[0].selector.token
            try F.require(hits[0].primitive == .path && token.sessionID == session.sessionID && token.revisionID == snapshot.revisionID && token.pageID == pageID)
            let fingerprint = [snapshot.contentHash, session.sessionID.rawValue.uuidString, snapshot.revisionID.rawValue.uuidString, pageID.rawValue.uuidString].joined(separator: ":")
            let expectedFingerprint = await digest(Data(fingerprint.utf8))
            try F.require(token.contentFingerprint == expectedFingerprint)
            tokens.append(token)
        }
        let selection = SelectionContext(sessionID: session.sessionID, revisionID: snapshot.revisionID,
            pages: tokens.map { .init(pageID: $0.pageID, contentFingerprint: $0.contentFingerprint) })
        for token in tokens { try token.validate(in: selection) }
        let handle = try await service.store.cacheInspection(selection, revision: .init(revisionID: snapshot.revisionID, contentHash: snapshot.contentHash))
        for token in tokens { try await service.store.validateSelection(token, handle: handle) }
        let current = try await service.snapshot(session: session.sessionID)
        try F.require(current == session && service.client.foundationDrained && !service.cleanupUncertain)
        var facts: [String: Any] = ["sessionID": try json(session.sessionID), "revisionID": try json(snapshot.revisionID),
            "canonicalSHA256": snapshot.contentHash, "byteCount": data.count, "currentPageIDs": try json(session.pageIDs),
            "actualReaderGeometry": try json(snapshot.pages.map(\.geometry)), "actualEditorMetadataSnapshot": fieldFacts(metadata),
            "rawInfo": try json(raw), "permissions": try json(snapshot.permissions), "tiles": tiles,
            "actualReadOnlyPathTokensForHistoryHandleProbe": try json(tokens),
            "metadataMutationUsesTheseTokens": false, "geometryMutationUsesTheseTokens": false,
            "actualAdmissionBookmarks": try json(cached.bookmarks), "metadataCacheBinding": try json(cached.binding),
            "sourceAccess": "ordinary explicit plain selected URL; bookmark empty; no grants cache authored",
            "signature": "prepare inspects actual current source for every mutation; nil warning required for unsigned literal source"]
        #if DEBUG
        let client = try service.client.qualificationSnapshot()
        try F.require(client.pendingJobCount == 0 && client.activeConnectionCount == 0 && client.ownedHandleCount == 0)
        facts["clientAtSerialBoundary"] = clientFacts(client)
        #endif
        return Context(session: session, data: data, metadata: metadata, rawInfo: raw, contentHash: actualHash,
            geometry: snapshot.pages.map(\.geometry), tokens: tokens, handle: handle, facts: facts)
    }
    private func noOverwrite(_ service: ReaderDocumentService, current: Context, files: F.Files, destinations: [(String, URL)]) async throws -> [String: Any] {
        let before = try await inventory(files.root)
        var codes: [String: String] = [:]
        for (name, url) in destinations {
            codes[name] = try await refusal(.nameCollision) {
                _ = try await service.saveCopy(session: current.session.sessionID, revision: XCTUnwrap(current.session.currentRevisionID),
                    selection: .init(id: UUID(), selectedURL: url, role: .outputWrite), operationID: UUID())
            }
        }
        let after = try await inventory(files.root), actual = try await service.snapshot(session: current.session.sessionID)
        let actualBytes = try await bytes(service, actual), source = try await read(files.sourceURL)
        try F.require(before == after && actual == current.session && actualBytes == current.data && source == files.source)
        try F.require(service.publicationRequiringInspection == nil && service.client.foundationDrained && !service.cleanupUncertain)
        return ["codes": codes, "beforeOwnedInventory": before, "afterOwnedInventory": after,
            "currentSessionAndCanonicalBytesUnchanged": true, "countedPositiveCases": 0]
    }
    private func staleCommand(_ service: ReaderDocumentService, current: Context, historical: EditorCommand, files: F.Files) async throws -> [String: Any] {
        let beforeFiles = try await inventory(files.root)
        let envelope = UUID()
        var facts: [String: Any] = ["currentOuterRevision": try json(current.session.currentRevisionID),
            "historicalCommandBinding": try json(historical.binding), "hostEnvelopeOperationID": envelope.uuidString,
            "guard": "ReaderDocumentService.executeEditor command.binding equality, BEFORE native submission",
            "deepMetadataOrGeometryTokenGate": "NOT_APPLICABLE; no inner binding field exists", "countedPositiveCases": 0]
        try F.require(historical.binding.revisionID != current.session.currentRevisionID)
        #if DEBUG
        let jobsBefore = try service.client.qualificationSnapshot()
        facts["beforeClient"] = clientFacts(jobsBefore)
        #endif
        facts["actualRefusalCode"] = try await refusal(.revisionConflict) {
            _ = try await call(service, current.session, .apply(historical, consent: nil), operationID: envelope)
        }
        #if DEBUG
        let jobsAfter = try service.client.qualificationSnapshot()
        try F.require(jobsBefore.submittedJobs == jobsAfter.submittedJobs)
        facts["afterClient"] = clientFacts(jobsAfter)
        #endif
        let afterFiles = try await inventory(files.root), after = try await service.snapshot(session: current.session.sessionID)
        let data = try await bytes(service, after)
        try F.require(afterFiles == beforeFiles && after == current.session && data == current.data)
        for token in current.tokens { try await service.store.validateSelection(token, handle: current.handle) }
        guard case .metadata(let metadata) = try await call(service, after, .metadata) else { throw OperationError(code: .verificationFailed) }
        try F.require(metadata == current.metadata && service.client.foundationDrained && !service.cleanupUncertain)
        facts["beforeOwnedInventory"] = beforeFiles; facts["afterOwnedInventory"] = afterFiles
        facts["currentHandleAndMetadataUnchanged"] = true
        return facts
    }
    private func retired(_ service: ReaderDocumentService, _ context: Context) async throws -> String {
        try await refusal(.revisionConflict) { try await service.store.validateSelection(context.tokens[0], handle: context.handle) }
    }
    private func makeCommand(_ session: DocumentSession, _ command: EditingCommand, media: PDFRect?) throws -> EditorCommand {
        .init(request: .init(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: try XCTUnwrap(session.currentRevisionID),
            command: .content(command: command), idempotencyKey: UUID()), options: .presentation(try .init(mediaBox: media)))
    }
    private func options(_ command: EditorCommand) throws -> PresentationEditingOptions {
        guard case .presentation(let value) = command.options else { throw OperationError(code: .verificationFailed) }; return value
    }
    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput, operationID: UUID = UUID()) async throws -> EditorServiceResult {
        try await service.editor(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID), input: input, operationID: operationID)
    }
    private func bytes(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Data {
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        let hash = await digest(snapshot.readOnlyData)
        try snapshot.validate(); try F.require(snapshot.sessionID == session.sessionID && snapshot.revisionID == session.currentRevisionID && snapshot.contentHash == hash)
        return snapshot.readOnlyData
    }
    private func digest(_ bytes: Data) async -> String { await Task.detached { F.hash(bytes) }.value }
    private func read(_ url: URL) async throws -> Data { try await Task.detached { try F.read(url) }.value }
    private func inventory(_ root: URL) async throws -> [String: String] { try await Task.detached { try F.inventory(root) }.value }
    private func unchanged(_ protected: [URL: Data]) async throws {
        try await Task.detached { for (url, expected) in protected { try F.require(F.read(url) == expected) } }.value
    }
    private func refusal(_ expected: OperationErrorCode, _ action: () async throws -> Void) async throws -> String {
        let code: OperationErrorCode?
        do { try await action(); code = nil } catch { code = (error as? OperationError)?.code }
        guard code == expected else {
            XCTFail("Expected \(expected.rawValue); observed \(code?.rawValue ?? "success-or-non-operation-error")")
            throw OperationError(code: .verificationFailed)
        }
        return try XCTUnwrap(code).rawValue
    }
    private func fieldFacts(_ fields: MetadataFieldsValue) -> [String: Any] {
        ["Title": fields.title as Any? ?? NSNull(), "Author": fields.author as Any? ?? NSNull(),
         "Subject": fields.subject as Any? ?? NSNull(), "Keywords-array-intent": fields.keywords as Any? ?? NSNull(),
         "Keywords-decoded-scalar": fields.keywords.map { $0.joined(separator: ", ") } as Any? ?? NSNull()]
    }
    #if DEBUG
    private func clientFacts(_ value: DocumentWorkerClientObservation) -> [String: Any] {
        ["submittedJobs": value.submittedJobs, "pendingJobCount": value.pendingJobCount, "ownedHandleCount": value.ownedHandleCount,
         "activeConnectionCount": value.activeConnectionCount, "activeWorkerProcessIDs": value.activeWorkerProcessIDs,
         "identityClaim": "actual idle observations; no invented worker PID/identity receipt"]
    }
    #endif
    private func json<T: Encodable>(_ value: T) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: [.fragmentsAllowed])
    }
    private func captureJSON<T: Encodable>(_ value: T, _ record: Record, role: String) {
        do { capture(try JSONEncoder().encode(value), record, role: role, type: "public.json") }
        catch { XCTFail("Cannot encode actual metadata/geometry observation") }
    }
    private func attachJSON(_ facts: [String: Any], _ record: Record, role: String) {
        do { capture(try JSONSerialization.data(withJSONObject: facts, options: [.prettyPrinted, .sortedKeys]), record, role: role, type: "public.json") }
        catch { XCTFail("Cannot encode metadata/geometry partial receipt") }
    }
    private func capture(_ data: Data, _ record: Record, role: String, type: String, sha256: String? = nil) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        let name = "T038-metadata-geometry-" + role
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        var artifact: [String: Any] = ["role": role, "filename": name, "byteCount": data.count]
        if let sha256 { artifact["sha256"] = sha256 }
        else { artifact["hashScope"] = "JSON receipt; parent export hashes it separately; all actual PDF roles have detached measured hashes" }
        record.artifacts.append(artifact)
    }
}
