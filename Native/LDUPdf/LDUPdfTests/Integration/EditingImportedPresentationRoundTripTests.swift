import Foundation
import XCTest
@testable import LDUPdf

/// Two independent R0 cases. SOURCE ONLY; actual XCTest is authoritative.
@MainActor final class EditingImportedPresentationRoundTripTests: XCTestCase {
    private typealias F = T038ImportedPresentationRoundTripFixture
    private var retainedServices: [ReaderDocumentService] = []
    func testQ2ImportedBackgroundChangePublishedCopy() async throws { try await run(change: true, method: #function) }
    func testQ2ImportedBackgroundRemovePublishedCopy() async throws { try await run(change: false, method: #function) }
    private final class Record {
        let id: String
        var phase = "not-started", artifacts: [[String: Any]] = [], attempts: [[String: Any]] = []
        var facts: [String: Any]
        init(_ change: Bool, _ method: String) {
            id = "T038-PRES-IMPORTED-BG-" + (change ? "CHANGE" : "REMOVE")
            facts = ["caseID": id, "baseCaseID": change ? "Q2-BG-CHANGE" : "Q2-BG-REMOVE", "commonIDs": F.common,
                "nativeTestIdentifier": "LDUPdfTests/EditingImportedPresentationRoundTripTests/" + method.replacingOccurrences(of: "()", with: ""),
                "nativeOutcome": "NOT_INFERRED", "allQ2Accepted": false, "TaskAcceptance": false, "UIrouteGate": "OPEN",
                "safetySharedPrereqMatrix": ["wrongBoundsFingerprintLocatorSessionSource": "Existing EditorHostIntegrationTests.testImportedPresentationWrongBoundsFingerprintLocatorSessionAndSourceRefuse plus actual cross-source transplant in testImportedInspectionClosedWireCurrentByteBindingDeniedCancelAndDrain; prerequisites, zero rerun count here; constructor rejection is not worker refusal",
                    "explicitChoiceUIModel": "Existing testImportedPresentationNormalModelExplicitChoiceEditAndPageInvalidation (single row remains unselected until choose); separate component prerequisite, not new full UI acceptance",
                    "permissionSignatureCancelDrain": "Existing current-architecture shared qualification; no Cartesian rerun count or new waiver"],
                "intentOrigin": "USER explicitly declares selected imported primitive to be a background; never inferred from red paint",
                "input": "T036Fixtures.pdf() DEFAULT ONLY, runtime bytes/hash attached; no source regeneration",
                "sourceAuthorship": "SOURCE_PREPARED_ONLY", "publisherReceipt": "NOT_EXPOSED", "opaqueHandle": "NOT_USED by stateless presentation API",
                "externalTwoPUBTwelveViewsAndPairedLossControls": "UNRUN_PARENT_GATE", "committed": false, "published": false, "reopened": false]
        }
    }
    private func run(change: Bool, method: String) async throws {
        let r = Record(change, method)
        defer { r.facts["phase"] = r.phase; r.facts["artifacts"] = r.artifacts; r.facts["attempts"] = r.attempts; attachJSON(r.facts,r,"partial-or-final.json") }
        do {
            r.phase = "owned-default-fixture"
            let files = try await Task.detached { try F.make() }.value, root = files.root.appendingPathComponent("host-store")
            let service: ReaderDocumentService
            do { service = try ReaderDocumentService(store: SessionStore(rootURL: root), workspaceURL: root, client: DocumentWorkerClient()) }
            catch { try await Task.detached { try files.finish() }.value; throw error }
            addTeardownBlock { @MainActor [self] in
                do {
                    try await service.finish(); try drained(service)
                    let final = try await inventory(files.root)
                    try await Task.detached { try F.require(Data(contentsOf: files.sourceURL) == files.source && F.mode(files.sourceURL) == 0o400); try files.finish() }.value
                    attachJSON(["finishReturned": true,"workerDrained": true,"cleanupUncertain":false,"finalOwnedInventory":final,"ownedRootRemoved":true],r,"cleanup.json")
                } catch { retainedServices.append(service); attachJSON(["cleanupFailed":true,"ownerAndFilesRetained":true],r,"cleanup-failure.json"); XCTFail("Imported teardown failed; retained owner/files"); throw error }
            }
            let source = try await read(files.sourceURL), initialFiles = try await inventory(files.root)
            capture(source,r,"SOURCE-R0.pdf","com.adobe.pdf")
            try F.require(source == files.source)
            r.facts["runtimeInput"] = ["sha256":F.hash(source),"byteCount":source.count,"originalDataMatchesT036Function":source == T036Fixtures.pdf(),"membership":"default T036 only; no expanded canaries"]
            try await Task.detached { try F.require(F.mode(files.sourceURL) == 0o400 && F.mode(files.root) == 0o700 && F.mode(root) == 0o700) }.value
            r.phase = "ordinary-R0-open-and-readonly-admission"
            let r0 = try await service.open(.init(id:UUID(),selectedURL:files.sourceURL,role:.sourceRead)), originalID = try XCTUnwrap(r0.currentRevisionID)
            try F.require(r0.importedRevisionID == originalID && r0.revisions.count == 1 && !r0.dirty)
            try F.require(try await context(service,r0,r,"R0") == source)
            let beforeHit = try await inventory(files.root)
            guard case .presentations(let rows) = try await call(service,r0,.hit(page:r0.pageIDs[0],point:.init(x:40,y:35),kind:.presentation)) else { throw OperationError(code:.verificationFailed) }
            let row = try XCTUnwrap(rows.first), token = row.selector.token
            try F.require(rows.count == 1 && row.primitive == .path && token.engineObjectLocator == "pdfium:page-object:0")
            let bounds = PDFQuad(lowerLeft:.init(x:20,y:20),lowerRight:.init(x:60,y:20),upperRight:.init(x:60,y:50),upperLeft:.init(x:20,y:50))
            try F.require(token.boundingQuads == [bounds] && token.sessionID == r0.sessionID && token.revisionID == originalID && token.pageID == r0.pageIDs[0])
            let snapshot0 = try await service.presentationSnapshot(session:r0.sessionID,revision:originalID)
            let fingerprint = [snapshot0.contentHash,r0.sessionID.rawValue.uuidString,originalID.rawValue.uuidString,r0.pageIDs[0].rawValue.uuidString].joined(separator:":")
            try F.require(token.contentFingerprint == F.hash(Data(fingerprint.utf8))) // verify actual row; never manufacture target.
            let afterHit = try await service.snapshot(session:r0.sessionID)
            try F.require(afterHit == r0 && snapshot0.readOnlyData == source)
            try F.require(try await inventory(files.root) == beforeHit)
            let id = UUID(), sourceIntent = F.spec(r0,id:id,blue:false), newBlue = F.spec(r0,id:id,blue:true)
            let previous = try PresentationElement(spec:sourceIntent,binding:.init(sessionID:r0.sessionID,revisionID:originalID),origin:.imported(selectors:[row.selector]))
            let tag = "org.ldupdf.presentation/v1/background/" + newBlue.elementID.uuidString.lowercased()
            r.facts["actualCandidateRow"] = try json(row); r.facts["explicitUserSourceIntent"] = try json(sourceIntent); r.facts["previous"] = try json(previous)
            r.facts["literalExpected"] = ["page0":change ? "ALL 300x400 opaque BLUE; zero old red path; exactly one new caller tag" : "ALL 300x400 WHITE; zero path and zero tag",
                "pages1and2":"source blue rectangle [30,20,40,30] and red rectangle [40,20,40,30], exact encoded content/resources and all pixels",
                "tag":change ? tag : "ABSENT","noTextFontResource":true]
            try await observation(source,source,0,tag,r,"SOURCE-observation.json")
            let edit: EditingCommand = change ? .setPresentation(spec:newBlue) : .removePresentation(elementID:id)
            let positive = try command(r0,edit,previous)
            r.facts["actualRequest"] = try json(positive.request); r.facts["actualOptions"] = try json(PresentationEditingOptions(previous:previous))
            r.phase = "prepare-current-policy-signature"
            guard case .prepared(let warning) = try await call(service,r0,.prepare(positive)) else { throw OperationError(code:.verificationFailed) }
            let afterPrepare = try await service.snapshot(session:r0.sessionID)
            r.facts["prepare"] = ["returned":true,"warningPresent":warning != nil,"consent":"nil","canonicalHistoryUnchanged":afterPrepare == r0]
            try F.require(warning == nil && afterPrepare == r0)
            let envelopeID = UUID(); r.facts["hostApplyEnvelopeID"] = envelopeID.uuidString
            r.phase = "normal-apply"; r.attempts.append(["kind":"matched-current-positive","operationID":positive.request.operationID.uuidString,"attempted":true,"returned":false])
            guard case .committed(let r1,let delta) = try await call(service,r0,.apply(positive,consent:nil),envelopeID) else { throw OperationError(code:.verificationFailed) }
            r.attempts[r.attempts.count-1]["returned"] = true; r.facts["committed"] = true
            let revisionID = try XCTUnwrap(r1.currentRevisionID)
            let canonical = try await service.presentationSnapshot(session:r1.sessionID,revision:revisionID).readOnlyData
            capture(canonical,r,"R1-CANONICAL.pdf","com.adobe.pdf") // BEFORE any post-commit helper assertions.
            r.facts["actualCommit"] = try json(r1); r.facts["delta"] = try json(delta); r.facts["canonicalSHA256"] = F.hash(canonical)
            let revision = try XCTUnwrap(r1.revisions.first { $0.revisionID == revisionID })
            try F.require(revisionID != originalID && revision.parentRevisionID == originalID && revision.triggeringOperationID == positive.request.operationID
                && revision.verificationState == .verified && revision.contentHash == F.hash(canonical) && revision.byteCount == Int64(canonical.count))
            try F.require(r1.dirty && r1.revisions.count == r0.revisions.count+1 && r1.sourceIdentity == r0.sourceIdentity && r1.permissionSnapshot == r0.permissionSnapshot && r1.pageIDs == r0.pageIDs)
            try F.require(delta.baseRevisionID == originalID && delta.newRevisionID == revisionID && delta.undoRevisionID == originalID && delta.affectedPageIDs == [r0.pageIDs[0]] && delta.preservationReport.lost.isEmpty && delta.warnings.isEmpty)
            try F.require(Set(delta.preservationReport.preserved) == Set([PreservationAspect.pageOrder,.annotations,.forms,.links,.metadata,.permissions]))
            r.phase = "independent-canonical-and-current-R1"
            try await observation(canonical,source,change ? 1 : 2,tag,r,"R1-canonical-observation.json")
            try F.require(try await context(service,r1,r,"R1") == canonical)
            // Current outer AND current command revision, whole actual OLD R0 imported previous.
            let staleInner = try command(r1,edit,previous)
            try await stale(service,r1,staleInner,files,r,"current-R1-outer-whole-R0-previous")
            try await stale(service,r1,positive,files,r,"repeated-old-R0-command-ID")
            try F.require(try await context(service,r1,r,"R1-healthy-after-stale") == canonical)
            r.phase = "parent-normal-new-copy-save"
            let destination = files.root.appendingPathComponent("R1-copy.pdf"), saveID = UUID(), selectionID = UUID()
            r.attempts.append(["kind":"save-new-copy","operationID":saveID.uuidString,"selectionID":selectionID.uuidString,"attempted":true,"returned":false])
            let saved = try await service.saveCopy(session:r1.sessionID,revision:revisionID,selection:.init(id:selectionID,selectedURL:destination,role:.outputWrite),operationID:saveID)
            r.attempts[r.attempts.count-1]["returned"] = true
            let published = try await read(destination); capture(published,r,"R1-PUBLISHED.pdf","com.adobe.pdf")
            try F.require(published == canonical && !saved.dirty && saved.savedOutputRevisionID == revisionID && saved.currentRevisionID == revisionID && service.publicationRequiringInspection == nil)
            r.facts["published"] = true
            try await Task.detached { try F.require(F.mode(destination) == 0o600) }.value
            r.facts["savedSession"] = try json(saved); r.facts["publicationSHA256"] = F.hash(published)
            try await observation(published,source,change ? 1 : 2,tag,r,"R1-published-observation.json")
            try await noOverwrite(service,saved,files,destination,r)
            r.phase = "ordinary-fresh-copy-reopen"
            let reopened = try await service.open(.init(id:UUID(),selectedURL:destination,role:.sourceRead))
            let reopenedBytes = try await context(service,reopened,r,"fresh-published-reopen")
            capture(reopenedBytes,r,"R1-REOPENED.pdf","com.adobe.pdf"); r.facts["reopened"] = true; r.facts["reopenedSHA256"] = F.hash(reopenedBytes)
            try F.require(reopened.sessionID != r1.sessionID && reopened.currentRevisionID != revisionID && reopenedBytes == published && reopened.permissionSnapshot == saved.permissionSnapshot && reopened.pageIDs.count == 3)
            try await observation(reopenedBytes,source,change ? 1 : 2,tag,r,"R1-reopen-observation.json")
            let protectedFiles = try await inventory(files.root)
            r.phase = "after-save-exact-undo-redo"
            let undo = try await service.undo(session:saved.sessionID,revision:revisionID,redo:false,operationID:UUID())
            let undoBytes = try await context(service,undo,r,"undo-R0")
            capture(undoBytes,r,"UNDO-R0.pdf","com.adobe.pdf")
            try F.require(undo.currentRevisionID == originalID && undoBytes == source && undo.dirty == (undo.currentRevisionID != undo.savedOutputRevisionID))
            try F.require(undo.dirty && undo.savedOutputRevisionID == revisionID)
            try await observation(undoBytes,source,0,tag,r,"undo-original-observation.json")
            let redo = try await service.undo(session:saved.sessionID,revision:originalID,redo:true,operationID:UUID())
            let redoBytes = try await context(service,redo,r,"redo-R1")
            capture(redoBytes,r,"REDO-R1.pdf","com.adobe.pdf")
            try F.require(redo.currentRevisionID == revisionID && redoBytes == canonical && !redo.dirty && redo.dirty == (redo.currentRevisionID != redo.savedOutputRevisionID) && redo.revisions == saved.revisions)
            try await observation(redoBytes,source,change ? 1 : 2,tag,r,"redo-observation.json")
            let outputFinal = try await read(destination), sourceFinal = try await read(files.sourceURL)
            try F.require(outputFinal == published && sourceFinal == source)
            try F.require(try await read(files.collision) == Data("T038 existing destination canary".utf8))
            let finalFiles = try await inventory(files.root); try F.require(finalFiles["original.pdf"] == initialFiles["original.pdf"] && finalFiles["existing.pdf"] == initialFiles["existing.pdf"] && finalFiles["R1-copy.pdf"] == protectedFiles["R1-copy.pdf"])
            try drained(service); r.facts["finalOwnedInventory"] = finalFiles
            r.facts["hashPairs"] = ["canonical":F.hash(canonical),"published":F.hash(published),"reopened":F.hash(reopenedBytes),"originalBefore":F.hash(source),"originalAfter":F.hash(sourceFinal)]
            r.facts["history"] = ["undoSHA256":F.hash(undoBytes),"redoSHA256":F.hash(redoBytes),"undoDirty":undo.dirty,"redoDirty":redo.dirty,"formula":"currentRevisionID != savedOutputRevisionID after saving R1","extraPositiveStages":0]
            r.phase = "body-returned-consult-actual-XCTest"
        } catch { r.facts["failedPhase"] = r.phase; r.facts["errorCode"] = (error as? OperationError)?.code.rawValue ?? "NON_OPERATION_ERROR"; throw error }
    }
    private func context(_ s: ReaderDocumentService, _ session: DocumentSession, _ r: Record, _ role: String) async throws -> Data {
        let before = try await inventory(s.workspaceURL), snapshot = try await s.presentationSnapshot(session:session.sessionID,revision:XCTUnwrap(session.currentRevisionID))
        try snapshot.validate(); try F.require(snapshot.sessionID == session.sessionID && snapshot.revisionID == session.currentRevisionID && snapshot.pageManifest.pageIDs == session.pageIDs && snapshot.pages.count == 3 && snapshot.permissions == session.permissionSnapshot && snapshot.contentHash == F.hash(snapshot.readOnlyData))
        var tiles: [[String: Any]] = []
        for page in session.pageIDs {
            let viewport = ReaderRenderRequest(pageID:page,pixelWidth:300,pixelHeight:400)
            let tile = try await s.renderPage(session:session.sessionID,revision:snapshot.revisionID,viewport:viewport)
            try tile.validate(snapshot:snapshot,viewport:viewport); try F.require(tile.rgba.count == 300*400*4)
            tiles.append(["pageID":try json(page),"revision":try json(tile.result.revision),"rgbaSHA256":F.hash(tile.rgba),"byteCount":tile.rgba.count,"claim":"native readable admission, not pixel golden"])
        }
        guard case .metadata(let fields) = try await call(s,session,.metadata) else { throw OperationError(code:.verificationFailed) }
        let after = try await s.snapshot(session:session.sessionID), afterFiles = try await inventory(s.workspaceURL)
        try F.require(after == session && afterFiles == before)
        try drained(s)
        #if DEBUG
        let client = try s.client.qualificationSnapshot()
        attachJSON(["duplicatedHandleCount":client.duplicatedHandleCount,"closedHandleCount":client.closedHandleCount,"closeFailureCount":client.closeFailureCount],r,role+"-descriptor-balance.json")
        attachJSON(["submittedJobs":client.submittedJobs,"pendingJobCount":client.pendingJobCount,"activeConnectionCount":client.activeConnectionCount,"ownedHandleCount":client.ownedHandleCount,"foundationDrained":s.client.foundationDrained,"cleanupUncertain":s.cleanupUncertain,"identityClaim":"ordinary signed client peer admission; no idle PID invented"],r,role+"-client.json")
        #endif
        attachJSON(["session":try json(session),"currentSourceBinding":try json(OperationSourceBinding(sessionID:session.sessionID,revisionID:snapshot.revisionID)),"sourceSHA256":snapshot.contentHash,"sourceByteCount":snapshot.readOnlyData.count,"metadata":try json(fields),"tiles":tiles],r,role+"-context.json")
        return snapshot.readOnlyData
    }
    private func stale(_ s: ReaderDocumentService, _ current: DocumentSession, _ command: EditorCommand, _ f: F.Files, _ r: Record, _ label: String) async throws {
        r.phase = label; let before = try await inventory(f.root), bytes = try await s.presentationSnapshot(session:current.sessionID,revision:XCTUnwrap(current.currentRevisionID)).readOnlyData
        #if DEBUG
        let jobs = try s.client.qualificationSnapshot().submittedJobs
        #endif
        var fact: [String: Any] = ["kind":label,"attempted":true,"currentOuter":try json(current.currentRevisionID),"request":try json(command.request),"options":try json(options(command)),"positiveCount":0]
        defer { r.attempts.append(fact) }
        do {
            let result = try await call(s,current,.apply(command,consent:nil)); fact["actualCode"] = "UNEXPECTED_SUCCESS"
            if case .committed(let unexpected,let delta) = result {
                let data = try await s.presentationSnapshot(session:unexpected.sessionID,revision:XCTUnwrap(unexpected.currentRevisionID)).readOnlyData
                capture(data,r,label+"-unexpected-CANONICAL.pdf","com.adobe.pdf"); fact["unexpectedSession"] = try json(unexpected); fact["unexpectedDelta"] = try json(delta)
            }
        } catch { fact["actualCode"] = (error as? OperationError)?.code.rawValue ?? "UNEXPECTED_NON_OPERATION_ERROR" }
        try F.require(fact["actualCode"] as? String == OperationErrorCode.revisionConflict.rawValue)
        #if DEBUG
        let after = try s.client.qualificationSnapshot().submittedJobs; fact["submittedBefore"] = jobs; fact["submittedAfter"] = after; try F.require(after == jobs)
        #endif
        let afterSession = try await s.snapshot(session:current.sessionID), afterFiles = try await inventory(f.root)
        try F.require(afterSession == current && afterFiles == before)
        let afterBytes = try await s.presentationSnapshot(session:current.sessionID,revision:XCTUnwrap(current.currentRevisionID)).readOnlyData
        let sourceAfter = try await read(f.sourceURL)
        try F.require(afterBytes == bytes && sourceAfter == f.source); try drained(s)
        fact["unchangedFullOwnedInventory"] = before; fact["canonicalSHA256"] = F.hash(bytes); fact["guardLayer"] = "host current/previous wire binding, not native-refusal claim"
    }
    private func noOverwrite(_ s: ReaderDocumentService, _ session: DocumentSession, _ f: F.Files, _ output: URL, _ r: Record) async throws {
        r.phase = "save-nooverwrite-controls"; let before = try await inventory(f.root)
        #if DEBUG
        let jobs = try s.client.qualificationSnapshot().submittedJobs
        #endif
        let destinations: [(String,URL,OperationErrorCode)] = [("source",f.sourceURL,.nameCollision),("priorCollision",f.collision,.nameCollision),("symlinkAlias",f.alias,.nameCollision),("traversal",f.traversal,.permissionDenied),("savedOutput",output,.nameCollision)]
        for (label,url,expected) in destinations {
            var fact: [String: Any] = ["kind":"save-refusal-"+label,"attempted":true,"expectedCode":expected.rawValue,"positiveCount":0]
            defer { r.attempts.append(fact) }
            fact["actualCode"] = try await refusal(expected) { _ = try await s.saveCopy(session:session.sessionID,revision:XCTUnwrap(session.currentRevisionID),selection:.init(id:UUID(),selectedURL:url,role:.outputWrite),operationID:UUID()) }
            try F.require(fact["actualCode"] as? String == expected.rawValue)
        }
        #if DEBUG
        let after = try s.client.qualificationSnapshot().submittedJobs; try F.require(after == jobs+destinations.count)
        r.facts["deniedSaveInspections"] = ["before":jobs,"after":after,"expectedReadonlyJobs":destinations.count,"source":"publishCurrent fresh readerInspect before exporter, including refused destination"]
        #endif
        let afterFiles = try await inventory(f.root), afterSession = try await s.snapshot(session:session.sessionID)
        try F.require(afterFiles == before && afterSession == session && s.publicationRequiringInspection == nil)
        r.facts["noOverwriteFullInventory"] = before; try drained(s)
    }
    private func drained(_ s: ReaderDocumentService) throws {
        try F.require(s.client.foundationDrained && !s.cleanupUncertain)
        #if DEBUG
        let state = try s.client.qualificationSnapshot(); try F.require(state.pendingJobCount == 0 && state.activeConnectionCount == 0 && state.ownedHandleCount == 0 && state.duplicatedHandleCount == state.closedHandleCount && state.closeFailureCount == 0)
        #else
        throw OperationError(code:.providerUnqualified) // This qualification needs real lifecycle/dispatch counters, never a skipped assertion.
        #endif
    }
    private func command(_ s: DocumentSession, _ edit: EditingCommand, _ previous: PresentationElement) throws -> EditorCommand {
        .init(request:.init(operationID:UUID(),sessionID:s.sessionID,expectedRevisionID:try XCTUnwrap(s.currentRevisionID),command:.content(command:edit),idempotencyKey:UUID()),options:.presentation(try .init(previous:previous)))
    }
    private func options(_ c: EditorCommand) throws -> PresentationEditingOptions { guard case .presentation(let x) = c.options else { throw OperationError(code:.verificationFailed) }; return x }
    private func call(_ s: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput, _ id: UUID = UUID()) async throws -> EditorServiceResult { try await s.editor(session:session.sessionID,revision:XCTUnwrap(session.currentRevisionID),input:input,operationID:id) }
    private func read(_ url: URL) async throws -> Data { try await Task.detached { try Data(contentsOf:url) }.value }
    private func inventory(_ url: URL) async throws -> [String:String] { try await Task.detached { try F.inventory(url) }.value }
    private func observation(_ data: Data, _ original: Data, _ stage: Int, _ tag: String, _ r: Record, _ name: String) async throws { let evidence = try await Task.detached { try F.observe(data,original:original,stage:stage,tag:tag) }.value; capture(evidence,r,name,"public.json") }
    private func refusal(_ expected: OperationErrorCode, _ action: () async throws -> Void) async throws -> String {
        do { try await action(); return "UNEXPECTED_SUCCESS" } catch { return (error as? OperationError)?.code.rawValue ?? "UNEXPECTED_NON_OPERATION_ERROR" }
    }
    private func json<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with:JSONEncoder().encode(value),options:.fragmentsAllowed) }
    private func attachJSON(_ facts: [String:Any], _ r: Record, _ name: String) { do { capture(try JSONSerialization.data(withJSONObject:facts,options:[.sortedKeys,.prettyPrinted]),r,name,"public.json") } catch { XCTFail("Cannot attach truthful partial imported evidence") } }
    private func capture(_ data: Data, _ r: Record, _ name: String, _ type: String) {
        let filename = r.id+"-"+name, a = XCTAttachment(data:data,uniformTypeIdentifier:type); a.name = filename; a.lifetime = .keepAlways; add(a)
        r.artifacts.append(["role":name,"filename":filename,"sha256":F.hash(data),"byteCount":data.count])
    }
}
