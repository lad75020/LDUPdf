import Darwin
import Foundation
import XCTest
@testable import LDUPdf

/// SOURCE ONLY: uncompiled/unrun. Three literal positive profiles, one finite
/// refusal table. The first real result must survive unchanged in xcresult.
@MainActor final class EditingTextFontProfileRoundTripTests: XCTestCase {
    private typealias F = T038TextFontProfileRoundTripFixture

    func testQ2GenericUnicodeCJKAddWithRealFontPublishesAndReopens() async throws { try await run(.cjkAdd) }
    func testQ2SubsetSourceChangeRequiresExactCurrentPreviewThenPublishesCJK() async throws { try await run(.subsetChange) }
    func testQ2RealDefaultLigaturesCharacterizeClustersAndPublishLogicalText() async throws { try await run(.ligatureAdd) }

    private func run(_ profile: F.Profile) async throws {
        var receipt: [String: Any] = ["caseID": profile.publicationID, "allQ2Accepted": false,
            "nativeOutcome": "STARTED_NOT_INFERRED", "phase": "literal-expectation",
            "expectedText": profile.text, "sourceProfile": profile == .subsetChange ? "subset" : "ordinary",
            "expectedFont": profile.fontName, "expectedFrame": [profile.frame.x,profile.frame.y,profile.frame.width,profile.frame.height],
            "expectedBaseline": [72,profile.baseline], "expectedSize": 18, "expectedRGB": [0,0,0],
            "oldTextRetained": profile != .subsetChange, "expectedSourcePages": 2,
            "expectedSourceCanaries": ["KEEP_T033","PAGE2_T033","FORM_T033","ANNOT_T033","T033 metadata canary"],
            "expectedLigatureContraction": profile == .ligatureAdd,
            "externalConsumer": "UNRUN; parent owns later independent pypdf/Poppler/ReportLab qualification",
            "publisherWorkerIdentityReceiptExposed": false]
        defer { attachReceipt(receipt, prefix: profile.publicationID) }
        do {
            receipt["phase"] = "ordinary-source-open"
            let (files, service, original) = try await host(profile == .subsetChange ? .subset : .ordinary)
            let prefix = profile.publicationID
            capture(files.bytes, prefix, "source.pdf", "com.adobe.pdf")
            let originalBytes = try await bytes(service, original)
            XCTAssertEqual(originalBytes, files.bytes)
            receipt["sourceFirstReadableTile"] = try await readable(service, original, prefix: prefix, role: "source-R0")
            let sourceObservation = try await Task.detached { try F.observe(files.bytes) }.value
            capture(try JSONEncoder().encode(sourceObservation), prefix, "source-observation.json", "public.json")
            XCTAssertEqual(sourceObservation.pageCount, 2)
            XCTAssertEqual(sourceObservation.rawSourceBaseFont, profile == .subsetChange ? "ABCDEF+Helvetica" : "Helvetica")
            let selected = try await hit(service, original, point: .init(x: 80,y: 704), text: "OLD_T033")
            XCTAssertTrue(selected.editability.editable)
            receipt["sourceSelection"] = try json(selected)
            guard case .text(let sourceText) = selected.payload else { throw OperationError(code: .verificationFailed) }
            receipt["sourceFontDescriptor"] = try json(sourceText.font)
            receipt["rawSourceSubset"] = sourceObservation.rawSourceBaseFont.hasPrefix("ABCDEF+")
            receipt["subsetReviewReason"] = "Raw BaseFont prefix, nonembedded selected Helvetica and explicitly selected replacement bytes; normalized SDK fontName is not subset evidence"
            receipt["sourceMetadata"] = try await metadata(service, original)
            let inventory = try await Task.detached {
                try PropertyListSerialization.data(fromPropertyList: T033IndependentInventory.read(files.bytes), format: .binary, options: 0)
            }.value
            capture(inventory, prefix, "source-inventory.plist", "com.apple.binary-property-list")

            receipt["phase"] = "real-selected-resource-prerequisite"
            // Missing assets throw and fail. No skip, synthetic font, lookup or download.
            let font = try await Task.detached { try F.selectedFont(profile) }.value
            capture(font.resource.bytes, prefix, "selected-font.ttf", "public.truetype-ttf-font")
            capture(font.manifest, prefix, "font-manifest.json", "public.json")
            capture(font.license, prefix, "font-OFL.txt", "public.plain-text")
            receipt["selectedFont"] = ["sha256":font.entry.sha256,"bytes":font.entry.byteCount,
                "sourceURL":font.entry.source.fontURL,"sourceGitBlobSHA1":font.entry.sourceGitBlobSHA1,
                "sourceSHA256":font.entry.sourceSHA256,"postScriptName":font.entry.postScriptName,
                "fsType":font.entry.fsType,"referenceID":font.resource.referenceID.uuidString]
            let oldRevision = try XCTUnwrap(original.currentRevisionID)
            let resource = EditorResource(binding: .init(sessionID: original.sessionID,revisionID: oldRevision),
                purpose: .font,payload: .font(font.resource),displayName: profile.fontName)
            let command: EditingCommand = profile == .subsetChange ? .changeText(token: selected.token,text: profile.text) :
                .addText(pageID: original.pageIDs[0],text: profile.text,origin: .init(x:72,y:profile.baseline),style: profile.style)
            let proposed = try proposal(original, command: command, font: font.resource, resource: resource, frame: profile.frame)
            receipt["request"] = try json(proposed.request)
            if case .text(let options, _) = proposed.options { receipt["options"] = try json(options) }
            receipt["resourceBinding"] = try json(resource.binding)
            let beforePreview = try await owned(files.root)
            if profile == .subsetChange {
                receipt["phase"] = "unaccepted-subset-refusal"
                receipt["unacceptedCode"] = try await unchangedRefusal(.fidelityRequiresReview, service, original, files.root) {
                    _ = try await self.call(service, original, .apply(proposed,consent:nil))
                }
            }
            receipt["phase"] = "actual-repeated-preview"
            guard case .preview(let preview) = try await call(service, original, .preview(proposed)) else { throw OperationError(code:.verificationFailed) }
            // Preserve the first real preview before attempting any later gate.
            capture(try JSONEncoder().encode(preview),prefix,"preview-first.json","public.json")
            capture(preview.raster.rgba,prefix,"preview-first.rgba","public.data")
            guard case .preview(let repeated) = try await call(service, original, .preview(proposed)) else { throw OperationError(code:.verificationFailed) }
            capture(try JSONEncoder().encode(repeated),prefix,"preview-repeated.json","public.json")
            XCTAssertEqual(preview,repeated); XCTAssertEqual(preview.actualFont,profile.fontName)
            XCTAssertTrue(preview.substitutionRequired); XCTAssertEqual(preview.lineCount,1)
            let measured = try await Task.detached { try F.shape(font.resource.bytes,text:profile.text,expectedFont:profile.fontName) }.value
            capture(try JSONEncoder().encode(measured),prefix,"independent-CoreText-shape.json","public.json")
            XCTAssertEqual(preview.glyphCount,measured.glyphs.count)
            if profile == .ligatureAdd {
                XCTAssertTrue(measured.contracted,"Expected actual default-feature ligatures; no conditional refusal-green")
                XCTAssertLessThan(preview.glyphCount,profile.text.utf16.count)
                XCTAssertTrue(measured.clusters.contains("ffi")); XCTAssertTrue(measured.clusters.contains("fi"))
            }
            receipt["actualPreview"] = try json(preview)
            let afterPreview = try await service.snapshot(session:original.sessionID)
            let previewBytes = try await bytes(service,afterPreview), afterPreviewFiles = try await owned(files.root)
            XCTAssertEqual(afterPreview,original); XCTAssertEqual(previewBytes,originalBytes); XCTAssertEqual(afterPreviewFiles,beforePreview)
            let accepted = try proposed.acceptingPreview(preview.digest)
            if profile == .subsetChange {
                receipt["phase"] = "current-outer-mismatched-text-digest-refusal"
                // Real current token/resource/envelope; only text differs. This
                // is a semantic digest negative, not the old outer-revision gate.
                let mismatched = try proposal(original,command:.changeText(token:selected.token,text:"日本語 編集 A"),
                    font:font.resource,resource:resource,frame:profile.frame).acceptingPreview(preview.digest)
                receipt["mismatchRequest"] = try json(mismatched.request)
                receipt["mismatchCode"] = try await unchangedRefusal(.fidelityRequiresReview,service,original,files.root) {
                    _ = try await self.call(service,original,.apply(mismatched,consent:nil))
                }
            }
            receipt["phase"] = "prepare-signature-permission"
            guard case .prepared(let warning) = try await call(service,original,.prepare(accepted)) else { throw OperationError(code:.verificationFailed) }
            receipt["signatureWarningPresent"] = warning != nil
            if let warning {
                receipt["unexpectedWarning"] = ["request":try json(warning.request),"input":try json(warning.input),"action":String(describing:warning.action)]
                XCTFail("Unsigned source unexpectedly needs consent; none supplied")
                throw OperationError(code:.verificationFailed)
            }
            receipt["phase"] = "actual-apply"
            guard case .committed(let edited,let delta) = try await call(service,original,.apply(accepted,consent:nil)) else { throw OperationError(code:.verificationFailed) }
            let current = try XCTUnwrap(edited.currentRevisionID), revision = try XCTUnwrap(edited.revisions.first { $0.revisionID == current })
            receipt["committedSession"] = try json(edited); receipt["delta"] = try json(delta)
            XCTAssertNotEqual(current,oldRevision); XCTAssertTrue(edited.dirty)
            XCTAssertEqual(edited.sourceIdentity,original.sourceIdentity); XCTAssertEqual(edited.pageIDs,original.pageIDs)
            XCTAssertEqual(edited.permissionSnapshot,original.permissionSnapshot)
            XCTAssertEqual(revision.parentRevisionID,oldRevision); XCTAssertEqual(revision.verificationState,.verified)
            XCTAssertEqual(revision.triggeringOperationID,proposed.request.operationID)
            XCTAssertEqual(delta.baseRevisionID,oldRevision); XCTAssertEqual(delta.undoRevisionID,oldRevision)
            XCTAssertEqual(delta.newRevisionID,current); XCTAssertEqual(delta.affectedPageIDs,[original.pageIDs[0]])
            XCTAssertTrue(delta.warnings.isEmpty); XCTAssertTrue(delta.preservationReport.lost.isEmpty)
            XCTAssertEqual(Set(delta.preservationReport.preserved),Set([PreservationAspect.pageOrder,.images,.annotations,.forms,.links,.metadata,.permissions]))
            let canonical = try await bytes(service,edited)
            capture(canonical,prefix,"canonical.pdf","com.adobe.pdf")
            XCTAssertNotEqual(canonical,originalBytes); XCTAssertEqual(revision.contentHash,T033Fixtures.hash(canonical))
            XCTAssertEqual(revision.byteCount,Int64(canonical.count))
            receipt["phase"] = "canonical-independent-glyph-font-preservation"
            let canonicalProof = try await Task.detached { try F.check(canonical,original:originalBytes,font:font.resource.bytes,profile:profile) }.value
            capture(try JSONEncoder().encode(canonicalProof),prefix,"canonical-proof.json","public.json")
            let fresh = try await currentHit(service,edited,profile)
            receipt["committedCurrentHit"] = try json(fresh)
            receipt["committedReaderTile"] = try await readable(service,edited,prefix:prefix,role:"canonical")

            receipt["phase"] = "stale-and-current-resource-binding"
            receipt["oldOuterCode"] = try await unchangedRefusal(.revisionConflict,service,edited,files.root) {
                _ = try await self.call(service,original,.apply(accepted,consent:nil))
            }
            receipt["oldOuterRepeatedCode"] = try await unchangedRefusal(.revisionConflict,service,edited,files.root) {
                _ = try await self.call(service,original,.apply(accepted,consent:nil))
            }
            receipt["oldCommandUnderCurrentOuterCode"] = try await unchangedRefusal(.revisionConflict,service,edited,files.root) {
                _ = try await self.call(service,edited,.preview(proposed))
            }
            receipt["oldAcceptedUnderCurrentOuterCode"] = try await unchangedRefusal(.revisionConflict,service,edited,files.root) {
                _ = try await self.call(service,edited,.apply(accepted,consent:nil))
            }
            let freshCommand = EditingCommand.changeText(token:fresh.token,text:profile.text)
            let staleResource = try proposal(edited,command:freshCommand,font:font.resource,resource:resource,frame:profile.frame)
            receipt["currentOuterOldResourceCode"] = try await unchangedRefusal(.revisionConflict,service,edited,files.root) {
                _ = try await self.call(service,edited,.preview(staleResource))
            }
            let successorResource = EditorResource(binding:.init(sessionID:edited.sessionID,revisionID:current),
                purpose:.font,payload:.font(font.resource),displayName:profile.fontName)
            let successor = try proposal(edited,command:freshCommand,font:font.resource,resource:successorResource,frame:profile.frame)
            guard case .preview(let successorPreview) = try await call(service,edited,.preview(successor)) else { throw OperationError(code:.verificationFailed) }
            capture(try JSONEncoder().encode(successorPreview),prefix,"successor-current-preview.json","public.json")
            // Demonstrates a usable successor after refusal without committing
            // a fourth profile or falsifying a new font/locator capability.
            XCTAssertEqual(successorPreview.actualFont,profile.fontName)

            receipt["phase"] = "exact-undo-redo-retired-handles"
            let undone = try await service.undo(session:edited.sessionID,revision:current,redo:false,operationID:UUID())
            let undoBytes = try await bytes(service,undone)
            XCTAssertEqual(undoBytes,originalBytes); XCTAssertEqual(undone.currentRevisionID,oldRevision); XCTAssertFalse(undone.dirty)
            let undoHit = try await hit(service,undone,point:.init(x:80,y:704),text:"OLD_T033")
            receipt["undoCurrentHit"] = try json(undoHit)
            receipt["retiredEditedTokenUnderUndoCode"] = try await unchangedRefusal(.revisionConflict,service,undone,files.root) {
                _ = try await self.call(service,undone,.preview(successor))
            }
            let redone = try await service.undo(session:undone.sessionID,revision:oldRevision,redo:true,operationID:UUID())
            let redoBytes = try await bytes(service,redone)
            XCTAssertEqual(redoBytes,canonical); XCTAssertEqual(redone.currentRevisionID,current); XCTAssertTrue(redone.dirty)
            receipt["redoCurrentHit"] = try json(try await currentHit(service,redone,profile))
            receipt["undoSHA256"] = T033Fixtures.hash(undoBytes); receipt["redoSHA256"] = T033Fixtures.hash(redoBytes)

            receipt["phase"] = "normal-parent-new-copy-publication"
            let destination = files.root.appendingPathComponent(prefix+"-new-copy.pdf"), saveID = UUID()
            let saved = try await service.saveCopy(session:redone.sessionID,revision:current,
                selection:.init(id:UUID(),selectedURL:destination,role:.outputWrite),operationID:saveID)
            let published = try await read(destination)
            capture(published,prefix,"published.pdf","com.adobe.pdf")
            XCTAssertEqual(published,canonical); XCTAssertEqual(T033Fixtures.hash(published),revision.contentHash)
            XCTAssertEqual(saved.savedOutputRevisionID,current); XCTAssertEqual(saved.currentRevisionID,current); XCTAssertFalse(saved.dirty)
            XCTAssertNil(service.publicationRequiringInspection)
            receipt["saveOperationID"] = saveID.uuidString; receipt["savedSession"] = try json(saved)
            let publishedProof = try await Task.detached { try F.check(published,original:originalBytes,font:font.resource.bytes,profile:profile) }.value
            capture(try JSONEncoder().encode(publishedProof),prefix,"published-proof.json","public.json")
            receipt["phase"] = "source-alias-and-existing-output-refusals"
            receipt["duplicateDestinationCode"] = try await unchangedRefusal(.nameCollision,service,saved,files.root) {
                _ = try await service.saveCopy(session:saved.sessionID,revision:current,
                    selection:.init(id:UUID(),selectedURL:destination,role:.outputWrite),operationID:UUID())
            }
            receipt["sourceDestinationCode"] = try await unchangedRefusal(.nameCollision,service,saved,files.root) {
                _ = try await service.saveCopy(session:saved.sessionID,revision:current,
                    selection:.init(id:UUID(),selectedURL:files.source,role:.outputWrite),operationID:UUID())
            }
            let alias = files.root.appendingPathComponent("source-alias.pdf")
            try await Task.detached { try FileManager.default.createSymbolicLink(at:alias,withDestinationURL:files.source) }.value
            receipt["sourceSymlinkAliasCode"] = try await unchangedRefusal(.nameCollision,service,saved,files.root) {
                _ = try await service.saveCopy(session:saved.sessionID,revision:current,
                    selection:.init(id:UUID(),selectedURL:alias,role:.outputWrite),operationID:UUID())
            }
            let diskSource = try await read(files.source), diskOutput = try await read(destination)
            XCTAssertEqual(diskSource,files.bytes); XCTAssertEqual(diskOutput,published)

            receipt["phase"] = "fresh-ordinary-published-copy-reopen"
            let reopened = try await service.open(.init(id:UUID(),selectedURL:destination,role:.sourceRead))
            XCTAssertNotEqual(reopened.sessionID,saved.sessionID); XCTAssertNotEqual(reopened.currentRevisionID,current)
            XCTAssertEqual(reopened.pageIDs.count,original.pageIDs.count); XCTAssertEqual(reopened.permissionSnapshot,original.permissionSnapshot)
            let reopenedBytes = try await bytes(service,reopened)
            XCTAssertEqual(reopenedBytes,published)
            receipt["reopenedCurrentHit"] = try json(try await currentHit(service,reopened,profile))
            receipt["reopenedReaderTile"] = try await readable(service,reopened,prefix:prefix,role:"reopened")
            let reopenedProof = try await Task.detached { try F.check(reopenedBytes,original:originalBytes,font:font.resource.bytes,profile:profile) }.value
            capture(try JSONEncoder().encode(reopenedProof),prefix,"reopened-proof.json","public.json")
            receipt["reopenedSession"] = try json(reopened)
            let sourceFinal = try await read(files.source), outputFinal = try await read(destination)
            XCTAssertEqual(sourceFinal,files.bytes); XCTAssertEqual(outputFinal,published)
            receipt["sourceFinalSHA256"] = T033Fixtures.hash(sourceFinal); receipt["publishedFinalSHA256"] = T033Fixtures.hash(outputFinal)
            try drained(service)
            receipt["phase"] = "native-method-returned"; receipt["nativeOutcome"] = "RETURNED; XCTest assertions remain authoritative"
        } catch {
            receipt["nativeOutcome"] = "THREW_NOT_ACCEPTED"
            receipt["initialErrorType"] = String(reflecting:type(of:error))
            receipt["initialOperationErrorCode"] = (error as? OperationError)?.code.rawValue ?? "non-operation-prerequisite-or-runtime-error"
            throw error
        }
    }

    func testQ2RotatedClippedMissingFontAndMissingGlyphRefuseWithLiveControls() async throws {
        struct Row {
            let id: String, source: F.SourceProfile, expected: OperationErrorCode
        }
        let rows = [Row(id:"rotated",source:.rotated,expected:.unsupportedContent),
                    Row(id:"clipped",source:.clipped,expected:.unsupportedContent),
                    Row(id:"missing-selected-font-resource",source:.ordinary,expected:.fidelityRequiresReview),
                    Row(id:"missing-U1F600-glyph",source:.ordinary,expected:.unsupportedContent)]
        for row in rows {
            var receipt: [String:Any] = ["caseID":"T038-font-REFUSAL-"+row.id,"expectedCode":row.expected.rawValue,
                "allQ2Accepted":false,"phase":"source-admission","nativeOutcome":"STARTED_NOT_INFERRED",
                "missingFontMeaning":"No explicitly selected resource on nonembedded Helvetica; not missing original font dictionary"]
            let prefix = "T038-font-REFUSAL-"+row.id
            defer { attachReceipt(receipt,prefix:prefix) }
            do {
                // Same resource and ordinary source establish a live positive
                // before each mutant. No earlier render/constructor refusal counts.
                let font = try await Task.detached { try F.selectedFont(.cjkAdd) }.value
                capture(font.manifest,prefix,"font-manifest.json","public.json")
                capture(font.resource.bytes,prefix,"selected-font.ttf","public.truetype-ttf-font")
                capture(font.license,prefix,"font-OFL.txt","public.plain-text")
                let (controlFiles,controlService,control) = try await host(.ordinary)
                capture(controlFiles.bytes,prefix,"control-source.pdf","com.adobe.pdf")
                receipt["controlAdmission"] = try await readable(controlService,control,prefix:prefix,role:"control-R0")
                let controlHit = try await hit(controlService,control,point:.init(x:80,y:704),text:"OLD_T033")
                XCTAssertTrue(controlHit.editability.editable)
                let controlResource = EditorResource(binding:.init(sessionID:control.sessionID,revisionID:try XCTUnwrap(control.currentRevisionID)),
                    purpose:.font,payload:.font(font.resource),displayName:"LDUPdfQACJK-Regular")
                let controlProposal = try proposal(control,command:.changeText(token:controlHit.token,text:"日本語 編集"),
                    font:font.resource,resource:controlResource,frame:F.Profile.subsetChange.frame)
                guard case .preview(let p) = try await call(controlService,control,.preview(controlProposal)),
                      case .prepared(nil) = try await call(controlService,control,.prepare(try controlProposal.acceptingPreview(p.digest))),
                      case .committed(let controlEdited,_) = try await call(controlService,control,.apply(try controlProposal.acceptingPreview(p.digest),consent:nil)) else {
                    throw OperationError(code:.verificationFailed)
                }
                let controlBytes = try await bytes(controlService,controlEdited)
                capture(controlBytes,prefix,"control-canonical.pdf","com.adobe.pdf")
                let controlProof = try await Task.detached { try F.check(controlBytes,original:controlFiles.bytes,font:font.resource.bytes,profile:.subsetChange) }.value
                capture(try JSONEncoder().encode(controlProof),prefix,"control-proof.json","public.json")
                try drained(controlService)
                try await controlService.finish()
                if row.id == "rotated" || row.id == "clipped" {
                    // The exact guarded operation is removal; establish its
                    // ordinary positive independently of the font preview.
                    let (removeFiles,removeService,removeSource) = try await host(.ordinary)
                    let target = try await hit(removeService,removeSource,point:.init(x:80,y:704),text:"OLD_T033")
                    let remove = try proposal(removeSource,command:.removeElement(token:target.token),font:nil,resource:nil,frame:nil)
                    guard case .prepared(nil) = try await call(removeService,removeSource,.prepare(remove)),
                          case .committed(let removed,_) = try await call(removeService,removeSource,.apply(remove,consent:nil)) else { throw OperationError(code:.verificationFailed) }
                    let removedBytes = try await bytes(removeService,removed)
                    try await Task.detached { try T033Fixtures.check(removedBytes,original:removeFiles.bytes,changed:"remove") }.value
                    capture(removedBytes,prefix,"remove-control-canonical.pdf","com.adobe.pdf")
                    try drained(removeService)
                    try await removeService.finish()
                }
                // Finish the previous owner before constructing the next one.
                let (files,service,source) = try await host(row.source)
                capture(files.bytes,prefix,"source.pdf","com.adobe.pdf")
                let actualSource = try await bytes(service,source)
                XCTAssertEqual(actualSource,files.bytes)
                receipt["sourceAdmission"] = try await readable(service,source,prefix:prefix,role:"source-R0")
                receipt["phase"] = "current-source-hit"
                let selected = try await hit(service,source,point:.init(x:80,y:704),text:"OLD_T033")
                receipt["actualSelectedElement"] = try json(selected)
                let command: EditingCommand
                let resource: EditorResource?
                let supplied: T033FontResource?
                let frame: PDFRect?
                switch row.id {
                case "rotated", "clipped":
                    if row.id == "rotated" {
                        XCTAssertFalse(selected.editability.editable)
                        XCTAssertNotNil(selected.editability.reason)
                    } else {
                        // Hit-test object metadata does not expose the enclosing
                        // stream clip. The existing full-content edit guard is
                        // authoritative; its exact refusal and no-change/drain
                        // assertions below remain mandatory.
                        receipt["clipInspectionClaim"] = "Observed descriptor only; enclosing-stream clip is qualified by actual edit refusal, not an invented descriptor guarantee"
                    }
                    command = .removeElement(token:selected.token); resource = nil; supplied = nil; frame = nil
                case "missing-selected-font-resource":
                    XCTAssertTrue(selected.editability.editable)
                    command = .changeText(token:selected.token,text:"日本語 編集"); supplied = nil; resource = nil; frame = F.Profile.subsetChange.frame
                default:
                    XCTAssertTrue(selected.editability.editable)
                    XCTAssertNil(font.entry.cmap[String(0x1F600)])
                    command = .changeText(token:selected.token,text:"😀"); supplied = font.resource; frame = F.Profile.subsetChange.frame
                    resource = .init(binding:.init(sessionID:source.sessionID,revisionID:try XCTUnwrap(source.currentRevisionID)),
                        purpose:.font,payload:.font(font.resource),displayName:"LDUPdfQACJK-Regular")
                }
                let attempted = try proposal(source,command:command,font:supplied,resource:resource,frame:frame)
                receipt["request"] = try json(attempted.request)
                if case .text(let options,_) = attempted.options { receipt["options"] = try json(options) }
                receipt["phase"] = "exact-text-guard-refusal"
                receipt["actualRefusal"] = try await unchangedRefusal(row.expected,service,source,files.root) {
                    if row.id == "missing-U1F600-glyph" {
                        _ = try await self.call(service,source,.preview(attempted))
                    } else { _ = try await self.call(service,source,.apply(attempted,consent:nil)) }
                }
                let finalSource = try await read(files.source)
                XCTAssertEqual(finalSource,files.bytes)
                receipt["sourceSHA256"] = T033Fixtures.hash(finalSource)
                receipt["phase"] = "refusal-returned"; receipt["nativeOutcome"] = "RETURNED; XCTest assertions remain authoritative"
                try drained(service)
                try await service.finish()
            } catch {
                receipt["nativeOutcome"] = "THREW_NOT_ACCEPTED"
                receipt["initialOperationErrorCode"] = (error as? OperationError)?.code.rawValue ?? "non-operation-prerequisite-or-admission-error"
                throw error
            }
        }
    }

    private func host(_ profile: F.SourceProfile) async throws -> (F.Files, ReaderDocumentService, DocumentSession) {
        let files = try await Task.detached { try F.make(profile) }.value
        addTeardownBlock { try await Task.detached { try files.finish() }.value }
        let store = files.root.appendingPathComponent("host-store",isDirectory:true)
        let service = try ReaderDocumentService(store:SessionStore(rootURL:store),workspaceURL:store,client:DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let opened = try await service.open(.init(id:UUID(),selectedURL:files.source,role:.sourceRead))
        return (files,service,opened)
    }
    private func proposal(_ session: DocumentSession, command: EditingCommand, font: T033FontResource?,
                          resource: EditorResource?, frame: PDFRect?) throws -> EditorCommand {
        let request = OperationRequest(operationID:UUID(),sessionID:session.sessionID,expectedRevisionID:try XCTUnwrap(session.currentRevisionID),
            command:.content(command:command),idempotencyKey:UUID())
        let options: T033TextOptions
        if case .removeElement = command { options = .init() }
        else { options = try .init(font:font,frame:frame) }
        return EditorCommand(request:request,options:.text(options:options,resource:resource))
    }
    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput) async throws -> EditorServiceResult {
        try await service.editor(session:session.sessionID,revision:XCTUnwrap(session.currentRevisionID),input:input,operationID:UUID())
    }
    private func bytes(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Data {
        let actual = try await service.presentationSnapshot(session:session.sessionID,revision:XCTUnwrap(session.currentRevisionID))
        try actual.validate()
        XCTAssertEqual(actual.sessionID,session.sessionID); XCTAssertEqual(actual.revisionID,session.currentRevisionID)
        XCTAssertEqual(actual.pageManifest.pageIDs,session.pageIDs); XCTAssertEqual(actual.permissions,session.permissionSnapshot)
        XCTAssertEqual(actual.contentHash,T033Fixtures.hash(actual.readOnlyData))
        return actual.readOnlyData
    }
    private func readable(_ service: ReaderDocumentService, _ session: DocumentSession, prefix: String, role: String) async throws -> [String:Any] {
        let revision = try XCTUnwrap(session.currentRevisionID)
        let snapshot = try await service.presentationSnapshot(session:session.sessionID,revision:revision)
        let viewport = ReaderRenderRequest(pageID:session.pageIDs[0],pixelWidth:200,pixelHeight:200,includeText:true)
        let tile = try await service.renderPage(session:session.sessionID,revision:revision,viewport:viewport)
        try tile.validate(snapshot:snapshot,viewport:viewport)
        XCTAssertEqual(tile.rgba.count,200*200*4); XCTAssertNotEqual(tile.rgba,Data(repeating:255,count:200*200*4))
        capture(tile.rgba,prefix,role+".rgba","public.data")
        return ["rgbaSHA256":T033Fixtures.hash(tile.rgba),"width":200,"height":200,"bytes":tile.rgba.count,
            "sessionID":session.sessionID.rawValue.uuidString,"revisionID":revision.rawValue.uuidString,
            "scope":"Real service R0 admission; no performance or UI first-paint claim"]
    }
    private func metadata(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Any {
        guard case .metadata(let value) = try await call(service,session,.metadata) else { throw OperationError(code:.verificationFailed) }
        return try json(value)
    }
    private func hit(_ service: ReaderDocumentService, _ session: DocumentSession, point: PDFPoint, text: String) async throws -> ContentElement {
        guard case .elements(let elements) = try await call(service,session,.hit(page:session.pageIDs[0],point:point,kind:.text)),
              elements.count == 1, let element = elements.first, case .text(let descriptor) = element.payload else { throw OperationError(code:.verificationFailed) }
        XCTAssertEqual(descriptor.text,text); XCTAssertEqual(element.token.sessionID,session.sessionID)
        XCTAssertEqual(element.token.revisionID,session.currentRevisionID); XCTAssertEqual(element.token.pageID,session.pageIDs[0])
        return element
    }
    private func currentHit(_ service: ReaderDocumentService, _ session: DocumentSession, _ profile: F.Profile) async throws -> ContentElement {
        let result = try await hit(service,session,point:.init(x:80,y:profile.baseline+4),text:profile.text)
        if profile != .subsetChange { _ = try await hit(service,session,point:.init(x:80,y:704),text:"OLD_T033") }
        _ = try await hit(service,session,point:.init(x:80,y:744),text:"KEEP_T033")
        return result
    }
    private func unchangedRefusal(_ expected: OperationErrorCode, _ service: ReaderDocumentService,
                                  _ session: DocumentSession, _ root: URL, _ body: () async throws -> Void) async throws -> [String:Any] {
        let before = try await service.snapshot(session:session.sessionID), canonical = try await bytes(service,session), inventory = try await owned(root)
        #if DEBUG
        let jobs = try service.client.qualificationSnapshot().submittedJobs
        #endif
        var actual: OperationErrorCode?
        do { try await body(); XCTFail("Expected exact refusal \(expected.rawValue)") }
        catch let failure as OperationError { actual = failure.code; XCTAssertEqual(failure.code,expected) }
        catch { XCTFail("Unexpected error type at exact refusal boundary"); throw error }
        #if DEBUG
        let afterJobs = try service.client.qualificationSnapshot().submittedJobs
        if expected == .revisionConflict { XCTAssertEqual(jobs,afterJobs) }
        #endif
        let after = try await service.snapshot(session:session.sessionID), afterBytes = try await bytes(service,after), afterFiles = try await owned(root)
        XCTAssertEqual(before,after); XCTAssertEqual(canonical,afterBytes); XCTAssertEqual(inventory,afterFiles)
        XCTAssertNil(service.publicationRequiringInspection); try drained(service)
        var report: [String:Any] = ["actualCode":actual?.rawValue ?? "unexpected-success","expectedCode":expected.rawValue,
            "canonicalSHA256":T033Fixtures.hash(afterBytes),"snapshotUnchanged":before == after,
            "ownedFilesUnchanged":inventory == afterFiles,"history":try json(after.revisions),"workerDrained":service.client.foundationDrained]
        #if DEBUG
        report["submittedJobsBefore"] = jobs; report["submittedJobsAfter"] = afterJobs
        #endif
        return report
    }
    private func drained(_ service: ReaderDocumentService) throws {
        XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
        #if DEBUG
        let state = try service.client.qualificationSnapshot()
        XCTAssertEqual(state.ownedHandleCount,0); XCTAssertEqual(state.activeConnectionCount,0); XCTAssertEqual(state.pendingJobCount,0)
        #endif
    }
    private func owned(_ root: URL) async throws -> [String:String] {
        try await Task.detached { try T038RoundTripFixture.inventory(root) }.value
    }
    private func read(_ url: URL) async throws -> Data { try await Task.detached { try Data(contentsOf:url) }.value }
    private func json<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with:JSONEncoder().encode(value)) }
    private func capture(_ data: Data, _ prefix: String, _ role: String, _ type: String) {
        let attachment = XCTAttachment(data:data,uniformTypeIdentifier:type)
        attachment.name = prefix+"-"+role; attachment.lifetime = .keepAlways; add(attachment)
    }
    private func attachReceipt(_ receipt: [String:Any], prefix: String) {
        do { capture(try JSONSerialization.data(withJSONObject:receipt,options:[.prettyPrinted,.sortedKeys]),prefix,"receipt.json","public.json") }
        catch { XCTFail("Cannot preserve actual font-profile receipt") }
    }
}
