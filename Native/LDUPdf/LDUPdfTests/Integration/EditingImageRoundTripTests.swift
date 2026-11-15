import Foundation
import XCTest
@testable import LDUPdf

/// T038 IMAGE source-only. Eleven explicit native selectors; authorship is not
/// an execution receipt. UI/TCC, external consumer and color-profile gates remain
/// separate. Uses the ordinary host/store/scheduler/signed sandboxed worker only.
@MainActor final class EditingImageRoundTripTests: XCTestCase {
    private typealias F = T038ImageRoundTripFixture
    func testQ2ImageSelectedStreamPrivateKeyRefusesWithoutCommitOrSourceChange() async throws {
        let files = try await Task.detached { try F.make(.move,selectedStreamPrivate:true) }.value
        addTeardownBlock { try await Task.detached { try files.finish() }.value }
        let store = files.root.appendingPathComponent("host-store")
        let service = try ReaderDocumentService(store:SessionStore(rootURL:store),workspaceURL:store,client:DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let original = try await service.open(.init(id:UUID(),selectedURL:files.sourceURL,role:.sourceRead))
        _ = try await readable(service,original)
        let selected = try await hit(service,original,point:.init(x:30,y:40))
        let request = try makeCommand(.move,session:original,token:selected.token,image:nil)
        let proposed = EditorCommand(request:request,options:.image(resource:nil))
        let before = try await bytes(service,original)
        let beforeFiles = try await inventory(files.root)
        let refusal = await refuses(.unsupportedContent) {
            _ = try await self.call(service,original,.apply(proposed,consent:nil))
        }
        let after = try await service.snapshot(session:original.sessionID)
        let afterBytes = try await bytes(service,after)
        let afterFiles = try await inventory(files.root)
        let source = try await read(files.sourceURL)
        XCTAssertEqual(after,original); XCTAssertEqual(afterBytes,before); XCTAssertEqual(afterFiles,beforeFiles)
        XCTAssertEqual(source,files.source); XCTAssertTrue(service.client.foundationDrained)
        let attachment = XCTAttachment(string: "Actual refusal: \(refusal); source/canonical/history and owned files unchanged")
        attachment.name = "T038-image-selected-private-refusal"; attachment.lifetime = .keepAlways; add(attachment)
    }
    func testQ2ImageDisplayRasterEnlargementMatchesLiteralSourcePixels() async throws {
        try await Task.detached {
            let source = F.pdf(variant:.add,candidate:false)
            let samples: [(x:Int,y:Int,color:[UInt8])] = [
                (30,45,[255,0,0,255]), (50,45,[0,255,0,255]),
                (30,35,[0,0,255,255]), (50,35,[255,255,0,255])]
            for scale in [1,2] {
                let actual = try F.raster(source,page:1,scale:scale,display:true)
                for sample in samples {
                    XCTAssertEqual(F.pixel(actual,x:sample.x*scale,y:sample.y*scale),sample.color,
                                   "Literal source pixels at actual display scale \(scale)")
                }
            }
        }.value
    }
    func testQ2ImageAddPNGPublishesReopens() async throws { try await run(.add, #function) }
    func testQ2ImageReplaceSharedOccurrencePublishesReopens() async throws { try await run(.replace, #function) }
    func testQ2ImageIntrinsicCropPublishesReopens() async throws { try await run(.crop, #function) }
    func testQ2ImageIntrinsicCropRotatedNonzeroCropPagePublishesReopens() async throws { try await run(.cropRotated, #function) }
    func testQ2ImageRotate90PublishesReopens() async throws { try await run(.rotate90, #function) }
    func testQ2ImageRotate180PublishesReopens() async throws { try await run(.rotate180, #function) }
    func testQ2ImageRotate270PublishesReopens() async throws { try await run(.rotate270, #function) }
    func testQ2ImageMovePublishesReopens() async throws { try await run(.move, #function) }
    func testQ2ImageRemoveSharedOccurrencePublishesReopens() async throws { try await run(.remove, #function) }
    func testQ2ImageExtractActualPNGPreservesCanonicalAndReopensPDF() async throws { try await run(.extractPNG, #function) }
    func testQ2ImageExtractOriginalDCTJPEGPreservesCanonicalAndReopensPDF() async throws { try await run(.extractJPEG, #function) }

    private func run(_ variant: F.Variant, _ method: String) async throws {
        var receipt: [String:Any] = ["schemaVersion":1,"caseID":variant.caseID,"variantID":variant.variantID,
            "nativeTestIdentifier":"LDUPdfTests/EditingImageRoundTripTests/"+method,
            "fixtureProfile":"T038 literal classic-xref RGB 2x2 /Shared 7; two occurrences + page2; no Annots",
            "literalIntent":["action":variant.action,"matrix":variant.matrix,"intrinsicCrop":variant.crop,
                             "sourceRGBTopDown":variant == .extractJPEG ? [] : Array(F.sourceRGB),
                             "selectedRGBTopDown":Array(F.selectedRGB),
                             "jpegExpectation":"Exact attached original DCT bytes; decoded type/dimensions; no exact lossy RGBA claim"],
            "publisherPDFReceipt":"privateReceiptNotExposed",
            "externalConsumer":"UNRUN; source-only; parent must export complete xcresult and all eleven variants",
            "nativeExecutionOutcome":"Use actual XCTest result; never infer from this receipt",
            "allQ2Accepted":false,"safeURI":"NA: no URI action", "sourceRootPolicy":"owned synthetic files only",
            "phase":"fixture-not-created"]
        var artifacts: [[String:Any]] = []
        defer {
            receipt["artifacts"] = artifacts
            do { attach(try JSONSerialization.data(withJSONObject:receipt,options:[.prettyPrinted,.sortedKeys]),
                        variant,"receipt.json","public.json") }
            catch { XCTFail("Cannot attach partial actual IMAGE receipt") }
        }
        let files = try await Task.detached { try F.make(variant) }.value
        addTeardownBlock { try await Task.detached { try files.finish() }.value }
        let root = files.root, sourceURL = files.sourceURL
        capture(files.source,variant,"source.pdf","com.adobe.pdf",&artifacts)
        if let jpeg = files.jpeg { capture(jpeg,variant,"source-resource.jpg","public.jpeg",&artifacts) }
        if let png = files.selectedPNG { capture(png,variant,"selected-resource.png","public.png",&artifacts) }
        receipt["phase"] = "ordinary-source-open"
        let store = root.appendingPathComponent("host-store")
        let service = try ReaderDocumentService(store:SessionStore(rootURL:store),workspaceURL:store,client:DocumentWorkerClient())
        // XCTest teardown is LIFO, so service finish/drain precedes file removal,
        // even if admission, a guard, or any assertion below fails.
        addTeardownBlock { try await service.finish() }
        let original = try await service.open(.init(id:UUID(),selectedURL:sourceURL,role:.sourceRead))
        receipt["sourceSession"] = try json(original)
        receipt["sourceFirstReadableTile"] = try await readable(service,original)
        receipt["phase"] = "actual-source-image-hit"
        let selected = try await hit(service,original,point:.init(x:30,y:40))
        let other = try await hit(service,original,point:.init(x:100,y:40))
        let a = try descriptor(selected), b = try descriptor(other)
        XCTAssertNotEqual(a.occurrenceID,b.occurrenceID); XCTAssertEqual(a.resourceID,b.resourceID)
        XCTAssertEqual(a.pixelWidth,2); XCTAssertEqual(a.pixelHeight,2)
        XCTAssertEqual(selected.token.boundingQuads,[F.quad(20,30)])
        XCTAssertEqual(other.token.boundingQuads,[F.quad(80,30)])
        receipt["originalSelection"] = try json(selected)
        receipt["originalOtherSelection"] = try json(other)
        receipt["selectedPageOrdinal"] = try XCTUnwrap(original.pageIDs.firstIndex(of:selected.token.pageID))
        let originalBytes = try await bytes(service,original)
        let diskSource = try await read(sourceURL)
        XCTAssertEqual(originalBytes,files.source); XCTAssertEqual(diskSource,files.source)
        receipt["sourceObservation"] = try json(try await Task.detached {
            try F.check(originalBytes,source:files.source,variant:variant,jpeg:files.jpeg)
        }.value)
        let oldRevision = try XCTUnwrap(original.currentRevisionID)
        var resource: EditorResource?
        var selectedImage: SelectedImageResource?
        if variant.selectedResource {
            let actualResource = try await EditorResource.read(.init(id:UUID(),selectedURL:root.appendingPathComponent("selected.png"),role:.sourceRead),
                binding:.init(sessionID:original.sessionID,revisionID:oldRevision),purpose:.image)
            guard case .image(let value) = actualResource.payload else { throw OperationError(code:.verificationFailed) }
            resource = actualResource; selectedImage = value
            let decoded = try await Task.detached { try F.decode(value.bytes) }.value
            XCTAssertEqual(decoded.type,"public.png"); XCTAssertEqual(decoded.topDownRGBA,F.rgba(F.selectedRGB))
            XCTAssertEqual(value.bytes,files.selectedPNG)
            receipt["selectedResource"] = ["binding":try json(actualResource.binding),"resourceID":value.resourceID.uuidString,
                "declaredFormat":value.format.rawValue,"actualDecode":try json(decoded),
                "sha256":F.hash(value.bytes),"byteCount":value.bytes.count]
        }
        let command = try makeCommand(variant,session:original,token:selected.token,image:selectedImage)
        let proposed = EditorCommand(request:command,options:.image(resource:resource))
        receipt["command"] = try json(command)
        receipt["phase"] = "signature-permission-prepare"
        guard case .prepared(let warning) = try await call(service,original,.prepare(proposed)) else {
            throw OperationError(code:.verificationFailed)
        }
        receipt["signatureWarningPresent"] = warning != nil
        if warning != nil { XCTFail("Unsigned literal source unexpectedly requires consent; no consent supplied"); return }
        var current = original
        var committed = originalBytes
        if variant.extraction {
            receipt["phase"] = "actual-separate-extract"
            try original.permissionSnapshot.authorize(.extract)
            let output = root.appendingPathComponent("selected-extracted."+(variant == .extractJPEG ? "jpg":"png"))
            let selection = FileAccessSelection(id:UUID(),selectedURL:output,role:.outputWrite)
            let beforeExtract = try await service.snapshot(session:original.sessionID)
            let beforeCanonical = try await bytes(service,beforeExtract)
            guard case .extracted(let artifact,let publication) = try await call(service,original,
                .extract(proposed,destination:selection,consent:nil)) else { throw OperationError(code:.verificationFailed) }
            // Attach actual artifact BEFORE its oracle, retaining partial evidence.
            let extracted = try await read(output)
            capture(extracted,variant,"extracted."+output.pathExtension,variant == .extractJPEG ? "public.jpeg":"public.png",&artifacts)
            let decoded = try await Task.detached { try F.decode(extracted) }.value
            XCTAssertEqual(decoded.type,variant == .extractJPEG ? "public.jpeg":"public.png")
            XCTAssertEqual(output.pathExtension,variant == .extractJPEG ? "jpg":"png")
            XCTAssertEqual(artifact.format,variant == .extractJPEG ? .jpeg:.png)
            XCTAssertEqual(artifact.destinationSelectionID,selection.id)
            XCTAssertEqual(artifact.pixelWidth,2); XCTAssertEqual(artifact.pixelHeight,2)
            XCTAssertEqual(artifact.byteCount,extracted.count); XCTAssertEqual(artifact.sha256,F.hash(extracted))
            XCTAssertEqual(publication.outputSHA256,F.hash(extracted)); XCTAssertEqual(publication.byteCount,Int64(extracted.count))
            XCTAssertNil(publication.backupURL)
            if let jpeg = files.jpeg { XCTAssertEqual(extracted,jpeg) }
            else { XCTAssertEqual(decoded.topDownRGBA,F.rgba(F.sourceRGB)) }
            let afterExtract = try await service.snapshot(session:original.sessionID)
            let afterCanonical = try await bytes(service,afterExtract)
            XCTAssertEqual(afterExtract,beforeExtract); XCTAssertEqual(afterCanonical,beforeCanonical)
            let afterHit = try await hit(service,afterExtract,point:.init(x:30,y:40))
            XCTAssertEqual(afterHit,selected)
            receipt["extraction"] = ["artifact":try json(artifact),"actualDecode":try json(decoded),
                "filename":output.lastPathComponent,"selectionID":selection.id.uuidString,"selectionRole":"outputWrite",
                "permissionAction":"extract", "publication":["transactionID":publication.transactionID.uuidString,
                    "sha256":publication.outputSHA256,"byteCount":publication.byteCount],
                "canonicalSHA256Before":F.hash(beforeCanonical),"canonicalSHA256After":F.hash(afterCanonical),
                "sessionHistoryDirtyUnchanged":beforeExtract == afterExtract,"visibleCurrentHit":try json(afterHit)]
            receipt["extractionCollisionCode"] = await refuses(.nameCollision) {
                _ = try await self.call(service,original,.extract(proposed,destination:selection,consent:nil))
            }
            let collisionData = try await read(output)
            let collisionSession = try await service.snapshot(session:original.sessionID)
            let collisionCanonical = try await bytes(service,collisionSession)
            XCTAssertEqual(collisionData,extracted); XCTAssertEqual(collisionSession,beforeExtract)
            XCTAssertEqual(collisionCanonical,beforeCanonical)
            receipt["extractionCollisionUnchanged"] = collisionData == extracted && collisionSession == beforeExtract && collisionCanonical == beforeCanonical
            // Current image and canonical PDF remain usable; extraction creates
            // no edit delta, undo entry or PDF revision and auto-opens nothing.
            receipt["extractionCreatedPDFRevision"] = afterExtract.revisions != beforeExtract.revisions
        } else {
            receipt["phase"] = "actual-verified-commit"
            guard case .committed(let edited,let delta) = try await call(service,original,.apply(proposed,consent:nil)) else {
                throw OperationError(code:.verificationFailed)
            }
            current = edited
            let newRevision = try XCTUnwrap(edited.currentRevisionID)
            let revision = try XCTUnwrap(edited.revisions.first { $0.revisionID == newRevision })
            XCTAssertNotEqual(newRevision,oldRevision); XCTAssertTrue(edited.dirty)
            XCTAssertEqual(edited.sourceIdentity,original.sourceIdentity); XCTAssertEqual(edited.pageIDs,original.pageIDs)
            XCTAssertEqual(edited.permissionSnapshot,original.permissionSnapshot)
            XCTAssertEqual(revision.parentRevisionID,oldRevision); XCTAssertEqual(revision.triggeringOperationID,command.operationID)
            XCTAssertEqual(revision.verificationState,.verified)
            XCTAssertEqual(revision.pageManifest.pageIDs,original.pageIDs)
            XCTAssertEqual(delta.baseRevisionID,oldRevision); XCTAssertEqual(delta.newRevisionID,newRevision)
            XCTAssertEqual(delta.undoRevisionID,oldRevision); XCTAssertEqual(delta.affectedPageIDs,[selected.token.pageID])
            XCTAssertTrue(delta.warnings.isEmpty); XCTAssertTrue(delta.preservationReport.lost.isEmpty)
            XCTAssertEqual(Set(delta.preservationReport.preserved),Set([PreservationAspect.pageOrder,.text,.annotations,.forms,.links,.metadata,.permissions]))
            committed = try await bytes(service,edited)
            capture(committed,variant,"committed.pdf","com.adobe.pdf",&artifacts)
            XCTAssertNotEqual(committed,originalBytes); XCTAssertEqual(F.hash(committed),revision.contentHash)
            XCTAssertEqual(Int64(committed.count),revision.byteCount)
            receipt["committedRevision"] = try json(revision); receipt["delta"] = try json(delta)
            let committedValue = committed
            receipt["committedObservation"] = try json(try await Task.detached {
                try F.check(committedValue,source:files.source,variant:variant,jpeg:files.jpeg)
            }.value)
            receipt["committedCurrentHits"] = try await currentHits(service,edited,variant)
        }
        receipt["phase"] = "stale-bindings"
        // Capture after genuine current-selector positives, before any refusal.
        let beforeFiles = try await inventory(root)
        let beforeStale = try await service.snapshot(session:current.sessionID)
        let beforeStaleBytes = try await bytes(service,beforeStale)
        #if DEBUG
        let jobsBefore = try service.client.qualificationSnapshot().submittedJobs
        #endif
        let actualCurrent = current
        var stale: [String:String] = [:]
        if variant.extraction {
            let fakeRevision = RevisionID(rawValue:UUID())
            stale["wrongExpectedRevision"] = await refuses(.revisionConflict) {
                _ = try await service.editor(session:original.sessionID,revision:fakeRevision,input:.prepare(proposed),operationID:UUID())
            }
            let staleCommand = EditorCommand(request:.init(operationID:UUID(),sessionID:original.sessionID,
                expectedRevisionID:fakeRevision,command:.content(command:.extractImage(token:selected.token)),idempotencyKey:UUID()),options:.image(resource:nil))
            stale["oldBindingUnderCurrentEnvelope"] = await refuses(.revisionConflict) {
                _ = try await self.call(service,original,.extract(staleCommand,destination:.init(id:UUID(),
                    selectedURL:root.appendingPathComponent("stale.png"),role:.outputWrite),consent:nil))
            }
        } else {
            stale["oldExpectedRevisionAndActualSelection"] = await refuses(.revisionConflict) {
                _ = try await self.call(service,original,.apply(proposed,consent:nil))
            }
            stale["oldBindingUnderCurrentEnvelope"] = await refuses(.revisionConflict) {
                _ = try await self.call(service,actualCurrent,.apply(proposed,consent:nil))
            }
            stale["oldBindingPrepareUnderCurrentEnvelope"] = await refuses(.revisionConflict) {
                _ = try await self.call(service,actualCurrent,.prepare(proposed))
            }
        }
        #if DEBUG
        let jobsAfter = try service.client.qualificationSnapshot().submittedJobs
        XCTAssertEqual(jobsAfter,jobsBefore)
        receipt["staleWorkerSubmissions"] = ["before":jobsBefore,"after":jobsAfter]
        #endif
        let afterStale = try await service.snapshot(session:current.sessionID)
        let afterStaleBytes = try await bytes(service,afterStale)
        let afterFiles = try await inventory(root)
        XCTAssertEqual(afterStale,beforeStale); XCTAssertEqual(afterStaleBytes,beforeStaleBytes); XCTAssertEqual(afterFiles,beforeFiles)
        receipt["staleRefusalCodes"] = stale
        receipt["staleSnapshotCanonicalUnchanged"] = afterStale == beforeStale && afterStaleBytes == beforeStaleBytes
        receipt["staleOwnedInventoryUnchanged"] = afterFiles == beforeFiles
        if !variant.extraction {
            receipt["phase"] = "canonical-undo-redo"
            let newRevision = try XCTUnwrap(current.currentRevisionID)
            let undone = try await service.undo(session:current.sessionID,revision:newRevision,redo:false,operationID:UUID())
            let undoData = try await bytes(service,undone)
            XCTAssertEqual(undoData,originalBytes); XCTAssertEqual(undone.currentRevisionID,oldRevision); XCTAssertFalse(undone.dirty)
            XCTAssertEqual(undone.savedOutputRevisionID,original.savedOutputRevisionID)
            let undoHit = try await hit(service,undone,point:.init(x:30,y:40))
            XCTAssertEqual(undoHit,selected)
            let redone = try await service.undo(session:undone.sessionID,revision:XCTUnwrap(undone.currentRevisionID),redo:true,operationID:UUID())
            let redoData = try await bytes(service,redone)
            XCTAssertEqual(redoData,committed); XCTAssertEqual(redone.currentRevisionID,newRevision); XCTAssertTrue(redone.dirty)
            XCTAssertEqual(redone.savedOutputRevisionID,original.savedOutputRevisionID)
            receipt["history"] = ["undoSHA256":F.hash(undoData),"redoSHA256":F.hash(redoData),
                "undoDirty":undone.dirty,"redoDirty":redone.dirty,"undoSelection":try json(undoHit),
                "redoCurrentHits":try await currentHits(service,redone,variant)]
            current = redone
        }
        receipt["phase"] = "parent-new-copy-publication"
        let destination = root.appendingPathComponent("new-copy.pdf")
        XCTAssertNotEqual(destination,sourceURL)
        let revisionID = try XCTUnwrap(current.currentRevisionID)
        let saveID = UUID()
        let saved = try await service.saveCopy(session:current.sessionID,revision:revisionID,
            selection:.init(id:UUID(),selectedURL:destination,role:.outputWrite),operationID:saveID)
        let published = try await read(destination)
        capture(published,variant,"published.pdf","com.adobe.pdf",&artifacts)
        XCTAssertEqual(published,committed)
        let publishedRevision = try XCTUnwrap(saved.revisions.first { $0.revisionID == revisionID })
        XCTAssertEqual(F.hash(published),publishedRevision.contentHash); XCTAssertEqual(Int64(published.count),publishedRevision.byteCount)
        XCTAssertEqual(saved.currentRevisionID,revisionID); XCTAssertEqual(saved.savedOutputRevisionID,revisionID)
        XCTAssertFalse(saved.dirty); XCTAssertNil(service.publicationRequiringInspection)
        receipt["save"] = ["operationID":saveID.uuidString,"snapshot":try json(saved),
            "sha256":F.hash(published),"byteCount":published.count,"filename":destination.lastPathComponent,
            "publisherReceipt":"privateReceiptNotExposed"]
        receipt["publicationCollisionCode"] = await refuses(.nameCollision) {
            _ = try await service.saveCopy(session:saved.sessionID,revision:revisionID,
                selection:.init(id:UUID(),selectedURL:destination,role:.outputWrite),operationID:UUID())
        }
        let collisionOutput = try await read(destination), sourceAfterSave = try await read(sourceURL)
        let afterCollision = try await service.snapshot(session:saved.sessionID)
        XCTAssertEqual(collisionOutput,published); XCTAssertEqual(sourceAfterSave,files.source); XCTAssertEqual(afterCollision,saved)
        receipt["publicationCollisionUnchanged"] = collisionOutput == published && afterCollision == saved
        receipt["phase"] = "new-session-ordinary-reopen"
        let reopened = try await service.open(.init(id:UUID(),selectedURL:destination,role:.sourceRead))
        XCTAssertNotEqual(reopened.sessionID,original.sessionID); XCTAssertNotEqual(reopened.currentRevisionID,revisionID)
        XCTAssertEqual(reopened.permissionSnapshot,original.permissionSnapshot)
        receipt["reopenedFirstReadableTile"] = try await readable(service,reopened)
        let reopenedBytes = try await bytes(service,reopened)
        XCTAssertEqual(reopenedBytes,published)
        receipt["reopenedCurrentHits"] = try await currentHits(service,reopened,variant)
        receipt["publishedObservation"] = try json(try await Task.detached {
            try F.check(published,source:files.source,variant:variant,jpeg:files.jpeg)
        }.value)
        receipt["reopenedSession"] = try json(reopened)
        let sourceAfter = try await read(sourceURL)
        XCTAssertEqual(sourceAfter,files.source)
        receipt["sourceAfterSHA256"] = F.hash(sourceAfter); receipt["sourceBytesUnchanged"] = sourceAfter == files.source
        XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
        receipt["workerDrained"] = service.client.foundationDrained; receipt["cleanupUncertain"] = service.cleanupUncertain
        receipt["phase"] = "assertion-body-reached-end; consult XCTest result"
    }

    private func makeCommand(_ variant: F.Variant, session: DocumentSession, token: SelectionToken,
                             image: SelectedImageResource?) throws -> OperationRequest {
        let command: EditingCommand
        switch variant {
        case .add: command = .addImage(pageID:session.pageIDs[0],bounds:F.quad(140,30),resourceID:try XCTUnwrap(image).resourceID)
        case .replace: command = .replaceImage(token:token,resourceID:try XCTUnwrap(image).resourceID)
        case .crop, .cropRotated: command = .cropImage(token:token,crop:.init(x:0.5,y:0,width:0.5,height:1))
        case .rotate90: command = .rotateImage(token:token,degrees:90)
        case .rotate180: command = .rotateImage(token:token,degrees:180)
        case .rotate270: command = .rotateImage(token:token,degrees:270)
        case .move: command = .moveImage(token:token,bounds:F.quad(20,90))
        case .remove: command = .removeElement(token:token)
        case .extractPNG, .extractJPEG: command = .extractImage(token:token)
        }
        return .init(operationID:UUID(),sessionID:session.sessionID,expectedRevisionID:try XCTUnwrap(session.currentRevisionID),
            command:.content(command:command),idempotencyKey:UUID())
    }
    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput) async throws -> EditorServiceResult {
        try await service.editor(session:session.sessionID,revision:XCTUnwrap(session.currentRevisionID),input:input,operationID:UUID())
    }
    private func bytes(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Data {
        let actual = try await service.presentationSnapshot(session:session.sessionID,revision:XCTUnwrap(session.currentRevisionID))
        try actual.validate()
        XCTAssertEqual(actual.sessionID,session.sessionID); XCTAssertEqual(actual.revisionID,session.currentRevisionID)
        XCTAssertEqual(actual.pageManifest.pageIDs,session.pageIDs); XCTAssertEqual(actual.permissions,session.permissionSnapshot)
        XCTAssertEqual(actual.contentHash,F.hash(actual.readOnlyData))
        return actual.readOnlyData
    }
    private func readable(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> [String:Any] {
        let revision = try XCTUnwrap(session.currentRevisionID)
        let snapshot = try await service.presentationSnapshot(session:session.sessionID,revision:revision)
        let viewport = ReaderRenderRequest(pageID:session.pageIDs[0],pixelWidth:200,pixelHeight:200)
        let tile = try await service.renderPage(session:session.sessionID,revision:revision,viewport:viewport)
        try tile.validate(snapshot:snapshot,viewport:viewport)
        XCTAssertEqual(tile.rgba.count,200*200*4)
        XCTAssertNotEqual(tile.rgba,Data(repeating:255,count:200*200*4))
        return ["rgbaSHA256":F.hash(tile.rgba),"byteCount":tile.rgba.count,"width":200,"height":200,
            "sessionID":session.sessionID.rawValue.uuidString,"revisionID":revision.rawValue.uuidString,
            "scope":"actual ordinary service tile; no UI first-paint/performance claim"]
    }
    private func descriptor(_ element: ContentElement) throws -> ImageOccurrenceDescriptor {
        guard case .image(let value) = element.payload else { throw OperationError(code:.verificationFailed) }; return value
    }
    private func hit(_ service: ReaderDocumentService, _ session: DocumentSession, point: PDFPoint) async throws -> ContentElement {
        guard case .elements(let values) = try await call(service,session,.hit(page:session.pageIDs[0],point:point,kind:.image)),
              values.count == 1, let value = values.first else { throw OperationError(code:.verificationFailed) }
        XCTAssertEqual(value.token.sessionID,session.sessionID); XCTAssertEqual(value.token.revisionID,session.currentRevisionID)
        XCTAssertEqual(value.token.pageID,session.pageIDs[0]); XCTAssertEqual(value.kind,.image)
        let image = try descriptor(value); XCTAssertEqual(image.pixelWidth,2); XCTAssertEqual(image.pixelHeight,2)
        return value
    }
    private func currentHits(_ service: ReaderDocumentService, _ session: DocumentSession, _ variant: F.Variant) async throws -> [String:Any] {
        let chosen = try await hit(service,session,point:variant.currentPoint)
        let other = try await hit(service,session,point:.init(x:100,y:40))
        if variant == .remove || variant == .move || variant.action == "crop" {
            // Unlike text inspection, the current single-image hit contract
            // reports unsupportedContent when no image contains this point.
            // Two genuine current positive hits above establish healthy input.
            _ = await refuses(.unsupportedContent) {
                _ = try await self.call(service,session,
                    .hit(page:session.pageIDs[0],point:.init(x:25,y:40),kind:.image))
            }
        }
        if variant == .move { XCTAssertEqual(chosen.token.boundingQuads,[F.quad(20,90)]) }
        if variant == .add {
            XCTAssertEqual(chosen.token.boundingQuads,[F.quad(140,30)])
            let first = try await hit(service,session,point:.init(x:30,y:40))
            XCTAssertNotEqual(try descriptor(first).occurrenceID,try descriptor(other).occurrenceID)
            XCTAssertEqual(try descriptor(first).resourceID,try descriptor(other).resourceID)
            XCTAssertNotEqual(try descriptor(chosen).resourceID,try descriptor(other).resourceID)
        }
        if variant != .remove {
            XCTAssertNotEqual(try descriptor(chosen).occurrenceID,try descriptor(other).occurrenceID)
        }
        if variant == .replace { XCTAssertNotEqual(try descriptor(chosen).resourceID,try descriptor(other).resourceID) }
        let matrix = variant == .remove ? [40.0,0,0,20,80,30] : variant.matrix
        let transform = chosen.transform
        for (actual,expected) in zip([transform.a,transform.b,transform.c,transform.d,transform.tx,transform.ty],matrix) {
            XCTAssertEqual(actual,expected,accuracy:0.000001)
        }
        let crop = variant.action == "crop" ? PDFRect(x:0.5,y:0,width:0.5,height:1) : PDFRect(x:0,y:0,width:1,height:1)
        XCTAssertEqual(try descriptor(chosen).crop,crop)
        func point(_ x: Double, _ y: Double) -> PDFPoint {
            .init(x:matrix[0]*x+matrix[2]*y+matrix[4],y:matrix[1]*x+matrix[3]*y+matrix[5])
        }
        let literalCorners = [point(crop.x,crop.y),point(crop.x+crop.width,crop.y),
            point(crop.x+crop.width,crop.y+crop.height),point(crop.x,crop.y+crop.height)]
        XCTAssertEqual(chosen.token.boundingQuads.count,1)
        let quad = try XCTUnwrap(chosen.token.boundingQuads.first)
        for (actual,expected) in zip([quad.lowerLeft,quad.lowerRight,quad.upperRight,quad.upperLeft],literalCorners) {
            XCTAssertEqual(actual.x,expected.x,accuracy:0.000001); XCTAssertEqual(actual.y,expected.y,accuracy:0.000001)
        }
        return ["chosen":try json(chosen),"other":try json(other),"literalPoint":[variant.currentPoint.x,variant.currentPoint.y]]
    }
    private func read(_ url: URL) async throws -> Data { try await Task.detached { try Data(contentsOf:url) }.value }
    private func inventory(_ root: URL) async throws -> [String:String] { try await Task.detached { try F.inventory(root) }.value }
    private func refuses(_ expected: OperationErrorCode, _ body: () async throws -> Void) async -> String {
        do { try await body() }
        catch { let code = (error as? OperationError)?.code; XCTAssertEqual(code,expected); return code?.rawValue ?? "unexpected-error-type" }
        XCTFail("Expected refusal \(expected.rawValue)"); return "unexpected-success"
    }
    private func capture(_ data: Data, _ variant: F.Variant, _ role: String, _ type: String, _ artifacts: inout [[String:Any]]) {
        attach(data,variant,role,type)
        artifacts.append(["role":role,"filename":variant.prefix+"-"+role,"sha256":F.hash(data),"byteCount":data.count])
    }
    private func attach(_ data: Data, _ variant: F.Variant, _ role: String, _ type: String) {
        let attachment = XCTAttachment(data:data,uniformTypeIdentifier:type)
        attachment.name = variant.prefix+"-"+role; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func json<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with:JSONEncoder().encode(value)) }
}
