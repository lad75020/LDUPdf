import Foundation
import XCTest
@testable import LDUPdf

/// Source-only successor profile; UNCOMPILED / UNRUN. Exactly one ordinary-host
/// text/metadata chain. The original image-inclusive refusal is preserved separately.
@MainActor final class EditingMixedFamilyRoundTripTests: XCTestCase {
    private typealias F = T038MixedFamilyRoundTripFixture
    private var retainedServices: [ReaderDocumentService] = []
    private var retainedFiles: [F.Files] = []
    private var protectedDiskFacts: [URL:F.DiskFact] = [:]
    private var contextCheckpoint = "not-entered"
    private final class Record {
        var phase = "declared-plan", attempted: [String] = [], committed: [String] = []
        var published: [String] = [], reopened: [String] = [], completedBodies: [String] = [], stages: [[String:Any]] = []
        var history: [[String:Any]] = [], artifacts: [[String:Any]] = []
    }
    private struct Context {
        let session: DocumentSession, data: Data, metadata: MetadataFieldsValue
        let tokens: [SelectionToken], handle: SessionSelectionHandle, facts: [String:Any]
    }

    func testQ2MixedTextMetadataFormatHistoryPublishesThreeCurrentCopies() async throws {
        let record = Record()
        defer {
            attachJSON(["schemaVersion":1,
                "nativeTestIdentifier":"LDUPdfTests/EditingMixedFamilyRoundTripTests/testQ2MixedTextMetadataFormatHistoryPublishesThreeCurrentCopies",
                "plannedStageIDs":F.stages,"existingBaseIDs":F.bases,"commonIDs":F.common,
                "plannedSavedReopenedCount":3,"completedStageBodyIDs":record.completedBodies,"completedStageBodyCount":record.completedBodies.count,
                "attemptedStageIDs":record.attempted,"actualCommittedStageIDs":record.committed,
                "actualPublishedStageIDs":record.published,"actualSavedStagesCount":record.published.count,
                "actualFreshReopenedStageIDs":record.reopened,"completedSavedReopenedCount":record.reopened.count,
                "remainingUnrunStageIDs":F.stages.filter { !record.attempted.contains($0) },
                "attemptedButNotPublished":record.attempted.filter { !record.published.contains($0) },
                "stages":record.stages,"history":record.history,"artifacts":record.artifacts,"phase":record.phase,
                "contextCheckpoint":contextCheckpoint,
                "nativeOutcome":"NOT_INFERRED: compiler/XCTest/xcresult is authoritative","allQ2Accepted":false,
                "externalConsumers":"UNRUN; separate original-plus-literal-typed-edits QA actor required",
                "scope":"one ASCII text-add/title-metadata/text-format sequence; original images conserved; no image-service support or all-pairs claim",
                "supersededImageInclusiveProfile":"UNQUALIFIED: preserved R0 image-hit resourceLimit; no old stage marked complete",
                "architecture":"ordinary unsandboxed host; one signed sandboxed worker/native lane; existing Store/Scheduler/parent publisher",
                "sharedSafetyEvidence":"existing current-architecture permission/signature/cancellation/drain/source matrix retained; not reexecuted here",
                "taskAcceptance":false], record, role:"partial-or-final-summary.json")
        }
        // Literal declared inventory is attached before any source/candidate parse.
        attachJSON(["role":"PLAN_NOT_RUNTIME_PROOF","stageIntents":(0...3).map(F.intent),
            "commonIDs":F.common,"allQ2Accepted":false], record, role:"declared-intent.json")
        let files = try await Task.detached { try F.make() }.value
        let workspace = files.root.appendingPathComponent("host-store")
        let service: ReaderDocumentService
        do { service = try ReaderDocumentService(store: SessionStore(rootURL:workspace), workspaceURL:workspace, client:DocumentWorkerClient()) }
        catch { try await Task.detached { try files.finish() }.value; throw error }
        addTeardownBlock { @MainActor [self] in
            do {
                try await service.finish()
                try F.require(service.client.foundationDrained && !service.cleanupUncertain)
                try await Task.detached {
                    try F.require(F.read(files.sourceURL) == files.source && F.mode(files.sourceURL) == 0o400)
                    try files.finish()
                }.value
            } catch {
                retainedServices.append(service); retainedFiles.append(files)
                XCTFail("Mixed-family owner/files retained: actual drain or cleanup uncertain")
                throw error
            }
        }
        var protected: [URL:Data] = [files.sourceURL:files.source, files.collision:try await read(files.collision)]
        protectedDiskFacts = try await Task.detached {
            [files.sourceURL:try F.diskFact(files.sourceURL),files.collision:try F.diskFact(files.collision)]
        }.value
        capture(files.source,record,role:"SOURCE-R0.pdf",type:"com.adobe.pdf")
        record.phase = "R0-ordinary-open-firstReadable"
        let original = try await service.open(.init(id:UUID(),selectedURL:files.sourceURL,role:.sourceRead))
        let r0 = try await context(service,original,stage:0,font:nil,files:files)
        try F.require(r0.data == files.source && original.sourceState == .source && original.pageIDs.count == 2)
        attachJSON(r0.facts,record,role:"R0-actual-context.json")
        var current = original
        var revisions = [try XCTUnwrap(original.currentRevisionID)]
        var historical = [r0.data]
        var r0Font: EditorResource?, r1Text: SelectionToken?
        var actualFontBytes: Data?
        do {
            for stage in 1...3 {
                let id = F.stages[stage-1], slot = record.stages.count
                record.attempted.append(id)
                var facts: [String:Any] = ["stageID":id,"baseID":F.bases[stage-1],"intent":F.intent(stage),
                    "nativeOutcome":"NOT_INFERRED","allQ2Accepted":false,"publisherReceipt":"NOT_EXPOSED by ordinary saveCopy"]
                record.stages.append(facts)
                defer { record.stages[slot] = facts; attachJSON(facts,record,role:id+"-receipt.json") }
                record.phase = id+":current-source-before-command"
                let before = current
                let beforeData = try await bytes(service,before)
                try F.require(beforeData == historical[stage-1])
                try await unchanged(protected)
                let beforeContext = try await context(service,before,stage:stage-1,font:actualFontBytes,files:files)
                facts["beforeActualContext"] = beforeContext.facts
                facts["beforeNoOverwrite"] = try await noOverwrite(service,before,files:files,protected:protected)
                let proposed: EditorCommand
                switch stage {
                case 1:
                    let resource = try await font(service,before)
                    r0Font = resource
                    try F.require(resource.binding.revisionID == revisions[0])
                    let selected = try fontValue(resource); actualFontBytes = selected.bytes
                    capture(selected.bytes,record,role:"selected-AndaleMono.ttf",type:"public.truetype-ttf-font")
                    proposed = try textCommand(before,.addText(pageID:before.pageIDs[0],text:F.logical,
                        origin:.init(x:72,y:650),style:F.style(1)),resource:resource)
                    facts["actualResource"] = try resourceFacts(resource)
                case 2:
                    // Actual R1 added-text token, retained across the metadata commit.
                    r1Text = try await textHit(service,before).token
                    try F.require(try XCTUnwrap(r1Text).revisionID == revisions[1])
                    guard case .metadata(let known) = try await call(service,before,.metadata) else { throw OperationError(code:.verificationFailed) }
                    try F.require(known.title == "T033 metadata canary" && known.author == nil && known.subject == nil && known.keywords == nil)
                    let fields = MetadataFieldsValue(title:"MIXED title",author:nil,subject:nil,keywords:nil)
                    proposed = try command(before,.setMetadata(fields:fields),options:.presentation(try .init()))
                    facts["completeFourFieldEndState"] = try json(fields)
                    facts["retainedR1TextTokenForLaterInnerStaleControl"] = try json(XCTUnwrap(r1Text))
                    facts["nilSetterMeaning"] = "nil removes; original Author/Subject/Keywords truly absent"
                case 3:
                    let freshText = try await textHit(service,before), freshFont = try await font(service,before)
                    let staleText = try XCTUnwrap(r1Text), staleFont = try XCTUnwrap(r0Font)
                    try F.require(before.currentRevisionID == revisions[2] && freshText.token.revisionID == revisions[2]
                        && freshFont.binding.revisionID == revisions[2])
                    try F.require(staleText.revisionID == revisions[1] && staleText.revisionID != before.currentRevisionID)
                    try F.require(staleFont.binding.revisionID == revisions[0] && staleFont.binding.revisionID != before.currentRevisionID)
                    try F.require(try fontValue(freshFont).bytes == fontValue(staleFont).bytes)
                    // Both outer typed commands are CURRENT R2; isolate only one
                    // stale inner component. No accepted-digest substitution.
                    let tokenOnly = try textCommand(before,.formatText(token:staleText,style:F.style(3)),resource:freshFont)
                    let resourceOnly = try textCommand(before,.formatText(token:freshText.token,style:F.style(3)),resource:staleFont)
                    record.phase = id+":current-R2-outer-stale-R1-text-control"
                    facts["staleR1TokenUnderCurrentR2OuterCurrentR2Font"] = try await stale(service,before,tokenOnly,files:files)
                    record.phase = id+":current-R2-outer-stale-R0-whole-font-control"
                    facts["staleR0WholeFontUnderCurrentR2OuterCurrentR2Token"] = try await stale(service,before,resourceOnly,files:files)
                    record.phase = id+":matched-fresh-current-R2-successor"
                    proposed = try textCommand(before,.formatText(token:freshText.token,style:F.style(3)),resource:freshFont)
                    facts["matchedCurrentText"] = try json(freshText)
                    facts["matchedCurrentFont"] = try resourceFacts(freshFont)
                default: throw OperationError(code:.verificationFailed)
                }
                facts["typedRequestBeforePreview"] = try json(proposed.request)
                facts["typedOptions"] = try optionFacts(proposed)
                var accepted = proposed
                if stage == 1 || stage == 3 {
                    record.phase = id+":repeat-current-preview"
                    let inventoryBefore = try await inventory(files.root)
                    guard case .preview(let first) = try await call(service,before,.preview(proposed)),
                          case .preview(let repeated) = try await call(service,before,.preview(proposed)) else { throw OperationError(code:.verificationFailed) }
                    let afterPreview = try await service.snapshot(session:before.sessionID)
                    let afterPreviewBytes = try await bytes(service,afterPreview)
                    let afterInventory = try await inventory(files.root)
                    try F.require(first == repeated && first.actualFont == "AndaleMono" && first.glyphCount == F.logical.utf16.count && first.lineCount == 1)
                    try F.require(afterPreview == before && afterPreviewBytes == beforeData && afterInventory == inventoryBefore)
                    accepted = try proposed.acceptingPreview(first.digest)
                    facts["actualPreview"] = try json(first); facts["repeatPreviewIdenticalNoCanonicalOrFilesChange"] = true
                    facts["acceptedTypedOptions"] = try optionFacts(accepted)
                }
                record.phase = id+":current-policy-prepare"
                guard case .prepared(let warning) = try await call(service,before,.prepare(accepted)) else { throw OperationError(code:.verificationFailed) }
                facts["signatureWarningPresent"] = warning != nil
                try F.require(warning == nil)
                let prepared = try await service.snapshot(session:before.sessionID)
                try F.require(prepared == before)
                record.phase = id+":apply-real-worker-commit"
                guard case .committed(let edited,let delta) = try await call(service,before,.apply(accepted,consent:nil)) else { throw OperationError(code:.verificationFailed) }
                record.committed.append(id)
                facts["actualCommittedSnapshot"] = try json(edited)
                facts["actualDelta"] = try json(delta)
                let newID = try XCTUnwrap(edited.currentRevisionID), oldID = try XCTUnwrap(before.currentRevisionID)
                let revision = try XCTUnwrap(edited.revisions.first { $0.revisionID == newID })
                let data = try await bytes(service,edited)
                capture(data,record,role:id+"-ACTUAL-CANONICAL.pdf",type:"com.adobe.pdf")
                facts["actualRevision"] = try json(revision); facts["actualDelta"] = try json(delta)
                try F.require(newID != oldID && data != beforeData && revision.parentRevisionID == oldID
                    && revision.triggeringOperationID == accepted.request.operationID && revision.verificationState == .verified
                    && revision.contentHash == F.hash(data) && revision.byteCount == Int64(data.count))
                try F.require(edited.revisions.count == before.revisions.count + 1 && edited.dirty
                    && edited.pageIDs == original.pageIDs && edited.sourceIdentity == original.sourceIdentity && edited.permissionSnapshot == original.permissionSnapshot)
                try F.require(delta.baseRevisionID == oldID && delta.newRevisionID == newID && delta.undoRevisionID == oldID
                    && delta.affectedPageIDs == (stage == 2 ? [] : [original.pageIDs[0]])
                    && delta.warnings.isEmpty && delta.preservationReport.lost.isEmpty
                    && Set(delta.preservationReport.preserved) == Set(accepted.preservation.preserved))
                try await Task.detached { try F.checkTransition(beforeData,data,stage:stage) }.value
                let committed = try await context(service,edited,stage:stage,font:actualFontBytes,files:files)
                facts["committedActualContext"] = committed.facts
                revisions.append(newID); historical.append(data)
                try await unchanged(protected)
                record.phase = id+":parent-publish-new-copy"
                facts["prewriteCurrentCommittedNoOverwrite"] = try await noOverwrite(service,edited,files:files,protected:protected)
                let destination = files.root.appendingPathComponent(id+"-new-copy.pdf"), saveID = UUID()
                let saved = try await service.saveCopy(session:edited.sessionID,revision:newID,
                    selection:.init(id:UUID(),selectedURL:destination,role:.outputWrite),operationID:saveID)
                record.published.append(id)
                facts["actualSaveSnapshot"] = try json(saved)
                let published = try await read(destination)
                capture(published,record,role:id+"-ACTUAL-PUBLISHED.pdf",type:"com.adobe.pdf")
                facts["actualPublicationSHA256"] = F.hash(published); facts["actualSaveOperationID"] = saveID.uuidString
                facts["actualSaveSnapshot"] = try json(saved)
                try F.require(published == data && saved.currentRevisionID == newID && saved.savedOutputRevisionID == newID && !saved.dirty)
                try F.require(saved.revisions == edited.revisions && saved.sourceIdentity == original.sourceIdentity
                    && saved.pageIDs == original.pageIDs && service.publicationRequiringInspection == nil)
                let outputMode = try await Task.detached { try F.mode(destination) }.value
                try F.require(outputMode == 0o600); facts["outputMode"] = outputMode
                protected[destination] = published
                protectedDiskFacts[destination] = try await Task.detached { try F.diskFact(destination) }.value
                facts["afterPublicationNoOverwrite"] = try await noOverwrite(service,saved,files:files,protected:protected)
                record.phase = id+":fresh-ordinary-open-combined-readback"
                let fresh = try await service.open(.init(id:UUID(),selectedURL:destination,role:.sourceRead))
                facts["freshOpenReturnedSession"] = try json(fresh)
                let reopened = try await context(service,fresh,stage:stage,font:actualFontBytes,files:files)
                try F.require(fresh.sessionID != saved.sessionID && fresh.currentRevisionID != newID
                    && reopened.data == published && fresh.permissionSnapshot == original.permissionSnapshot)
                facts["freshOrdinaryReopenContext"] = reopened.facts
                record.reopened.append(id)
                // Keep the original session and its original source identity.
                current = try await service.snapshot(session:saved.sessionID)
                let afterReopenData = try await bytes(service,current)
                try F.require(current == saved && afterReopenData == data)
                try await unchanged(protected)
                facts["originalSessionStillCurrent"] = try json(current)
                facts["protectedOriginalAndPriorOutputCount"] = protected.count
                facts["ownedInventoryAfterStage"] = try await inventory(files.root)
                facts["stageBodyReachedEnd"] = true
                record.completedBodies.append(id)
            }
            try F.require(F.stages.count == 3 && revisions.count == 4 && historical.count == 4
                && record.committed == F.stages && record.published == F.stages && record.reopened == F.stages
                && record.completedBodies == F.stages)
            record.phase = "exact-cross-family-undo-redo"
            let r3 = try await context(service,current,stage:3,font:actualFontBytes,files:files)
            let epochToken = try XCTUnwrap(r3.tokens.last)
            try F.require(epochToken.revisionID == revisions[3] && r3.tokens.count == 3)
            let r3Saved = try XCTUnwrap(current.savedOutputRevisionID)
            try F.require(r3Saved == revisions[3])
            for target in [2,1,0,1,2,3] {
                let redo = record.history.count >= 3
                let before = current
                current = try await service.undo(session:before.sessionID,revision:XCTUnwrap(before.currentRevisionID),redo:redo,operationID:UUID())
                let data = try await bytes(service,current)
                try F.require(current.currentRevisionID == revisions[target] && data == historical[target]
                    && current.savedOutputRevisionID == r3Saved && current.sourceIdentity == original.sourceIdentity
                    && current.pageIDs == original.pageIDs && current.permissionSnapshot == original.permissionSnapshot)
                let expectedDirty = current.currentRevisionID != (current.savedOutputRevisionID ?? current.importedRevisionID)
                try F.require(current.dirty == expectedDirty)
                // Check BEFORE minting another inspection handle at same R3.
                #if DEBUG
                let jobsBeforeHandle = try service.client.qualificationSnapshot().submittedJobs
                #endif
                let retired = try await refusal(.revisionConflict) {
                    try await service.store.validateSelection(epochToken,handle:r3.handle)
                }
                #if DEBUG
                let jobsAfterHandle = try service.client.qualificationSnapshot().submittedJobs
                try F.require(jobsBeforeHandle == jobsAfterHandle)
                #endif
                let actual = try await context(service,current,stage:target,font:actualFontBytes,files:files)
                try await unchanged(protected)
                var historyFacts: [String:Any] = ["direction":redo ? "REDO" : "UNDO","fromActualRevision":try json(before.currentRevisionID),
                    "targetStage":target,"actualRevision":try json(current.currentRevisionID),"actualSHA256":F.hash(data),
                    "capturedHistoricalSHA256":F.hash(historical[target]),"dirty":current.dirty,"expectedDirty":expectedDirty,
                    "savedOutputRevisionID":try json(current.savedOutputRevisionID),"oldR3HandleActualError":retired,
                    "currentSemanticReadback":actual.facts,"protectedFileCount":protected.count]
                #if DEBUG
                historyFacts["handleGateWorkerSubmissionsBefore"] = jobsBeforeHandle
                historyFacts["handleGateWorkerSubmissionsAfter"] = jobsAfterHandle
                #endif
                record.history.append(historyFacts)
            }
            try F.require(record.history.count == 6)
            record.phase = "same-R3-old-handle-retired-fresh-current-font-preview-positive"
            let currentText = try await textHit(service,current), currentFont = try await font(service,current)
            let healthy = try textCommand(current,.formatText(token:currentText.token,style:F.style(3)),resource:currentFont)
            let beforeFresh = try await bytes(service,current), beforeFiles = try await inventory(files.root)
            guard case .preview(let a) = try await call(service,current,.preview(healthy)),
                  case .preview(let b) = try await call(service,current,.preview(healthy)) else { throw OperationError(code:.verificationFailed) }
            try F.require(a == b && a.actualFont == "AndaleMono")
            let afterFresh = try await service.snapshot(session:current.sessionID)
            let afterFreshBytes = try await bytes(service,afterFresh), afterFiles = try await inventory(files.root)
            try F.require(afterFresh == current && afterFreshBytes == beforeFresh && afterFiles == beforeFiles)
            attachJSON(["oldBeforeUndoR3Token":try json(epochToken),"freshAfterRedoCurrentText":try json(currentText),
                "freshCurrentResource":try resourceFacts(currentFont),"freshRepeatPreview":try json(a),
                "canonicalHistoryAndFilesUnchanged":true,"additionalCommits":0],record,role:"same-R3-epoch-retirement-and-fresh-positive.json")
            try await unchanged(protected)
            try F.require(service.client.foundationDrained && !service.cleanupUncertain)
            record.phase = "body-returned-consult-actual-XCTest; external-unrun"
        } catch {
            attachJSON(["failedPhase":record.phase,"actualErrorCode":(error as? OperationError)?.code.rawValue ?? "NON_OPERATION_ERROR",
                "sourceProfile":"original T033 display 2299 bytes; unchanged; no replacement/fallback",
                "laterStages":"UNRUN if not attempted; actual commits/publications retained in summary",
                "nativeOutcome":"NOT_INFERRED","allQ2Accepted":false],record,role:"first-failure.json")
            throw error
        }
    }

    private func context(_ service:ReaderDocumentService,_ session:DocumentSession,stage:Int,font:Data?,files:F.Files) async throws -> Context {
        contextCheckpoint = "R\(stage):presentation-snapshot"
        let revision = try XCTUnwrap(session.currentRevisionID)
        let snapshot = try await service.presentationSnapshot(session:session.sessionID,revision:revision)
        try snapshot.validate()
        let data = snapshot.readOnlyData
        try F.require(snapshot.sessionID == session.sessionID && snapshot.revisionID == revision && snapshot.pages.count == 2
            && snapshot.pageManifest.pageIDs == session.pageIDs && snapshot.permissions == session.permissionSnapshot && snapshot.contentHash == F.hash(data))
        var tiles: [[String:Any]] = [], tokens: [SelectionToken] = [], hits: [[String:Any]] = []
        for ordinal in 0..<2 {
            contextCheckpoint = "R\(stage):page\(ordinal+1):reader-render"
            let page = session.pageIDs[ordinal]
            let viewport = ReaderRenderRequest(pageID:page,pixelWidth:306,pixelHeight:396)
            let tile = try await service.renderPage(session:session.sessionID,revision:revision,viewport:viewport)
            try tile.validate(snapshot:snapshot,viewport:viewport)
            try F.require(tile.rgba.count == viewport.byteCount && tile.result.geometry == snapshot.pages[ordinal].geometry)
            tiles.append(["physicalPage":ordinal+1,"rgbaSHA256":F.hash(tile.rgba),"geometry":try json(tile.result.geometry),"revision":try json(revision)])
            let point = PDFPoint(x:80,y:704), expectedText = ordinal == 0 ? "OLD_T033" : "PAGE2_T033"
            contextCheckpoint = "R\(stage):page\(ordinal+1):source-text-hit"
            let element = try await hit(service,session,page:ordinal,point:point,kind:.text)
            guard case .text(let value) = element.payload else { throw OperationError(code:.verificationFailed) }
            try F.require(value.text == expectedText)
            tokens.append(element.token)
            hits.append(["literalText":expectedText,"point":[80,704],"physicalPage":ordinal+1,"actualText":try json(element)])
        }
        for (point,text) in [(PDFPoint(x:80,y:744),"KEEP_T033")] {
            contextCheckpoint = "R\(stage):text-hit:\(text)"
            let element = try await hit(service,session,page:0,point:point,kind:.text)
            guard case .text(let value) = element.payload else { throw OperationError(code:.verificationFailed) }
            try F.require(value.text == text); hits.append(["literalText":text,"actualText":try json(element)])
        }
        if stage >= 1 {
            let text = try await textHit(service,session); tokens.append(text.token)
            hits.append(["literalText":F.logical,"point":[76,654],"actualText":try json(text)])
        }
        contextCheckpoint = "R\(stage):metadata"
        guard case .metadata(let metadata) = try await call(service,session,.metadata) else { throw OperationError(code:.verificationFailed) }
        try F.require(metadata.title == (stage < 2 ? "T033 metadata canary" : "MIXED title")
            && metadata.author == nil && metadata.subject == nil && metadata.keywords == nil)
        let selection = SelectionContext(sessionID:session.sessionID,revisionID:revision,
            pages:Array(tokens.prefix(2)).map { .init(pageID:$0.pageID,contentFingerprint:$0.contentFingerprint) })
        for token in tokens { try token.validate(in:selection) }
        // Existing read-only observer handle API; no synthetic token/cache data.
        let handle = try await service.store.cacheInspection(selection,revision:.init(revisionID:revision,contentHash:snapshot.contentHash))
        for token in tokens { try await service.store.validateSelection(token,handle:handle) }
        let cached = try XCTUnwrap(service.metadata(session.sessionID,binding:.init(revisionID:revision,contentHash:snapshot.contentHash)))
        try F.require(cached.description.manifest == snapshot.pageManifest && cached.description.geometry == snapshot.pages.map(\.geometry))
        contextCheckpoint = "R\(stage):independent-native-observer"
        let observed = try await Task.detached { try F.check(data,source:files.source,font:font,stage:stage) }.value
        let actual = try await service.snapshot(session:session.sessionID)
        try F.require(actual == session && service.client.foundationDrained && !service.cleanupUncertain)
        let sourceReadOnly = try await Task.detached { try F.sourceDescriptorReadOnly(files) }.value
        let facts: [String:Any] = ["actualSession":try json(session),"canonicalSHA256":snapshot.contentHash,
            "actualReaderGeometry":try json(snapshot.pages.map(\.geometry)),"currentHits":hits,"firstReadableTiles":tiles,
            "actualMetadata":try json(metadata),"nativeIndependentObservation":try json(observed),
            "actualCachedAdmissionBinding":try json(cached.binding),"permissions":try json(snapshot.permissions),
            "ownedSourceDescriptorReadOnly":sourceReadOnly,"ownedSourceMode":0o400,"ownedRootMode":0o700,
            "scope":"ordinary explicitly owned URL; no UI/TCC or external consumer claim"]
        return Context(session:session,data:data,metadata:metadata,tokens:tokens,handle:handle,facts:facts)
    }
    private func font(_ service:ReaderDocumentService,_ session:DocumentSession) async throws -> EditorResource {
        let resource = try await EditorResource.read(.init(id:UUID(),selectedURL:F.fontURL,role:.sourceRead),
            binding:.init(sessionID:session.sessionID,revisionID:XCTUnwrap(session.currentRevisionID)),purpose:.font)
        let value = try fontValue(resource)
        try F.require(value.bytes.count == 109700 && resource.displayName == "AndaleMono")
        return resource
    }
    private func fontValue(_ resource:EditorResource) throws -> T033FontResource {
        guard resource.purpose == .font, case .font(let value) = resource.payload else { throw OperationError(code:.verificationFailed) }; return value
    }
    private func textCommand(_ session:DocumentSession,_ edit:EditingCommand,resource:EditorResource) throws -> EditorCommand {
        try command(session,edit,options:.text(options:try .init(font:fontValue(resource),frame:F.frame),resource:resource))
    }
    private func command(_ session:DocumentSession,_ edit:EditingCommand,options:EditorOptions) throws -> EditorCommand {
        .init(request:.init(operationID:UUID(),sessionID:session.sessionID,expectedRevisionID:try XCTUnwrap(session.currentRevisionID),
            command:.content(command:edit),idempotencyKey:UUID()),options:options)
    }
    private func stale(_ service:ReaderDocumentService,_ current:DocumentSession,_ command:EditorCommand,files:F.Files) async throws -> [String:Any] {
        try F.require(command.binding == .init(sessionID:current.sessionID,revisionID:XCTUnwrap(current.currentRevisionID)))
        let before = try await bytes(service,current), beforeFiles = try await inventory(files.root)
        #if DEBUG
        let jobsBefore = try service.client.qualificationSnapshot().submittedJobs
        #endif
        let code = try await refusal(.revisionConflict) { _ = try await call(service,current,.preview(command)) }
        let after = try await service.snapshot(session:current.sessionID), afterFiles = try await inventory(files.root)
        let afterBytes = try await bytes(service,after)
        try F.require(after == current && before == afterBytes && beforeFiles == afterFiles)
        var facts: [String:Any] = ["currentOuterRevision":try json(current.currentRevisionID),"typedCurrentRequestWithOneStaleInner":try json(command.request),
            "actualOptionsAndResourceBinding":try optionFacts(command),"actualError":code,"canonicalHistorySourceFilesUnchanged":true,
            "beforeInventory":beforeFiles,"afterInventory":afterFiles]
        #if DEBUG
        let jobsAfter = try service.client.qualificationSnapshot().submittedJobs
        try F.require(jobsBefore == jobsAfter); facts["workerSubmissionsBefore"] = jobsBefore; facts["workerSubmissionsAfter"] = jobsAfter
        #else
        throw OperationError(code:.verificationFailed) // This qualification requires actual submission observations.
        #endif
        return facts
    }
    private func noOverwrite(_ service:ReaderDocumentService,_ current:DocumentSession,files:F.Files,protected:[URL:Data]) async throws -> [String:Any] {
        let beforeFiles = try await inventory(files.root), canonical = try await bytes(service,current)
        var codes: [String:String] = [:]
        #if DEBUG
        let jobsBefore = try service.client.qualificationSnapshot().submittedJobs
        #endif
        let destinations = [files.sourceURL,files.collision,files.alias,files.traversal] + protected.keys.filter { $0 != files.sourceURL && $0 != files.collision }.sorted { $0.path < $1.path }
        for (index,url) in destinations.enumerated() {

            // Lexical traversal is rejected before filename/inode collision
            // classification (FileGrantStore validates components first).
            let expected: OperationErrorCode = index == 3 ? .permissionDenied : .nameCollision
            codes[String(index)+":"+url.lastPathComponent] = try await refusal(expected) {
                _ = try await service.saveCopy(session:current.sessionID,revision:XCTUnwrap(current.currentRevisionID),
                    selection:.init(id:UUID(),selectedURL:url,role:.outputWrite),operationID:UUID())
            }
        }
        #if DEBUG
        let jobsAfter = try service.client.qualificationSnapshot().submittedJobs
        // publishCurrent re-inspects immutable current bytes for fresh copy
        // permission/signature policy before entering the no-overwrite exporter.
        // These read-only jobs create no candidate or successful publication.

        try F.require(jobsAfter == jobsBefore + destinations.count)
        #endif
        let afterFiles = try await inventory(files.root), after = try await service.snapshot(session:current.sessionID)
        let afterBytes = try await bytes(service,after)
        try F.require(beforeFiles == afterFiles && after == current && canonical == afterBytes && service.publicationRequiringInspection == nil)
        try await unchanged(protected)
        var proof: [String:Any] = ["actualCodes":codes,"beforeInventory":beforeFiles,"afterInventory":afterFiles,
            "canonicalHistoryOriginalAndPriorOutputsUnchanged":true,"positiveSaveCount":0]
        #if DEBUG
        proof["workerSubmissionsBefore"] = jobsBefore; proof["workerSubmissionsAfter"] = jobsAfter
        proof["expectedReadOnlyCurrentPolicyInspections"] = destinations.count
        #endif
        return proof
    }
    private func hit(_ service:ReaderDocumentService,_ session:DocumentSession,page:Int,point:PDFPoint,kind:EditorHitKind) async throws -> ContentElement {
        guard case .elements(let elements) = try await call(service,session,.hit(page:session.pageIDs[page],point:point,kind:kind)),elements.count == 1,
              let element = elements.first else { throw OperationError(code:.verificationFailed) }
        try F.require(element.token.sessionID == session.sessionID && element.token.revisionID == session.currentRevisionID && element.token.pageID == session.pageIDs[page])
        return element
    }
    private func textHit(_ service:ReaderDocumentService,_ session:DocumentSession) async throws -> ContentElement {
        contextCheckpoint = "added-text-hit"
        // The native hit API uses zero-tolerance character boxes. At 14pt,
        // x=80 falls in the M/I inter-character gap; x=76 is inside literal M.
        let text = try await hit(service,session,page:0,point:.init(x:76,y:654),kind:.text)

        guard case .text(let value) = text.payload else { throw OperationError(code:.verificationFailed) }
        try F.require(value.text == F.logical); return text
    }
    private func call(_ service:ReaderDocumentService,_ session:DocumentSession,_ input:EditorServiceInput) async throws -> EditorServiceResult {
        try await service.editor(session:session.sessionID,revision:XCTUnwrap(session.currentRevisionID),input:input,operationID:UUID())
    }
    private func bytes(_ service:ReaderDocumentService,_ session:DocumentSession) async throws -> Data {
        let actual = try await service.presentationSnapshot(session:session.sessionID,revision:XCTUnwrap(session.currentRevisionID))
        try actual.validate(); try F.require(actual.sessionID == session.sessionID && actual.revisionID == session.currentRevisionID
            && actual.pageManifest.pageIDs == session.pageIDs && actual.permissions == session.permissionSnapshot && actual.contentHash == F.hash(actual.readOnlyData))
        return actual.readOnlyData
    }
    private func read(_ url:URL) async throws -> Data { try await Task.detached { try F.read(url) }.value }
    private func inventory(_ root:URL) async throws -> [String:String] { try await Task.detached { try F.inventory(root) }.value }
    private func unchanged(_ protected:[URL:Data]) async throws {
        let expected = protectedDiskFacts
        try F.require(Set(expected.keys) == Set(protected.keys))
        try await Task.detached { for (url,data) in protected {
            try F.require(F.read(url) == data && F.diskFact(url) == expected[url])
        } }.value
    }
    private func refusal(_ expected:OperationErrorCode,_ body:() async throws -> Void) async throws -> String {
        let code: OperationErrorCode?
        do { try await body(); code = nil } catch {

            code = (error as? OperationError)?.code
        }
        try F.require(code == expected); return try XCTUnwrap(code).rawValue
    }
    private func resourceFacts(_ resource:EditorResource) throws -> [String:Any] {
        let font = try fontValue(resource)
        return ["actualBinding":try json(resource.binding),"purpose":"font","displayName":resource.displayName,
            "actualReferenceID":font.referenceID.uuidString,"actualBytesSHA256":F.hash(font.bytes),"actualByteCount":font.bytes.count]
    }
    private func optionFacts(_ command:EditorCommand) throws -> [String:Any] {
        switch command.options {
        case .text(let options,let resource): return ["kind":"text","completeTypedOptions":try json(options),
            "resource":try resource.map(resourceFacts) as Any? ?? NSNull()]
        case .image: return ["kind":"image","resource":NSNull()]
        case .presentation(let options): return ["kind":"presentation","completeTypedOptions":try json(options)]
        case .content: throw OperationError(code:.verificationFailed)
        }
    }
    private func json<T:Encodable>(_ value:T) throws -> Any {
        try JSONSerialization.jsonObject(with:JSONEncoder().encode(value),options:[.fragmentsAllowed])
    }
    private func capture(_ data:Data,_ record:Record,role:String,type:String) {
        let name = "T038-MIXED-TEXTMETA-"+role, attachment = XCTAttachment(data:data,uniformTypeIdentifier:type)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        record.artifacts.append(["role":role,"filename":name,"sha256":F.hash(data),"byteCount":data.count])
    }
    private func attachJSON(_ facts:[String:Any],_ record:Record,role:String) {
        do { capture(try JSONSerialization.data(withJSONObject:facts,options:[.prettyPrinted,.sortedKeys]),record,role:role,type:"public.json") }
        catch { XCTFail("Could not attach actual mixed-family partial receipt") }
    }
}
