import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import PDFKit
import XCTest
@testable import LDUPdf

/// Tests authored before T042 production files. Parent must source-link the
/// IDENTICAL worker implementation/support into this target and bundle assets.
/// No signed-worker, host commit, publication, build or executed RED is claimed.
@MainActor final class ReviewAssetServiceTests: XCTestCase {
    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    nonisolated func testPlainAdaFrameHeightMetricsProbeDoesNotQualifyOutput() {
        // Metrics only: no candidate, changed production frame, saved consumer
        // or output-qualification assertion belongs to this selector.
        NativeExecutionLane.queue.sync { ReviewStageVerifier.recordPlainAdaHeightProbe() }
    }

    nonisolated func testSingleLineAdaProducerCaptureExecutionOnlyUnqualifiedOutput() throws {
        try NativeExecutionLane.queue.sync {
            try captureSingleLineProducer(text:"Ada",label:"Ada",
                id:try XCTUnwrap(UUID(uuidString:"D534CC72-934C-49DD-93D3-353AB3D1A001")))
        }
    }
    nonisolated func testSingleLinePinnedDecomposedProducerCaptureExecutionOnlyUnqualifiedOutput() throws {
        try NativeExecutionLane.queue.sync {
            try captureSingleLineProducer(text:"Ada e\u{0301}",label:"pinned-decomposed",
                id:try XCTUnwrap(UUID(uuidString:"D534CC72-934C-49DD-93D3-353AB3D1A002")))
        }
    }

    /// Genuine Fixture.run -> mutate -> raw SDK callback, on the existing lane.
    /// A pass means CAPTURE EXECUTED, never a production typed positive. Only
    /// expected fidelity/profile refusals AFTER actual capture are tolerated.
    nonisolated private func captureSingleLineProducer(text:String,label:String,id:UUID) throws {
        let f = try Fixture(), original = f.bytes, originalHash = Self.hash(f.bytes)
        let bounds = CGRect(x:40,y:150,width:200,height:70)
        var raw:Data?, imported:Data?, rawCount = 0, importCount = 0
        var returned = false, refusal = "none"
        do {
            _ = try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,
                bounds:.init(x:40,y:150,width:200,height:70),mark:.typed(text:text,fontName:"Helvetica")),
                capture:{raw = $0; rawCount += 1},captureImported:{imported = $0; importCount += 1})
            returned = true
        } catch let error as OperationError {
            guard raw != nil, error.code == .fidelityRequiresReview || error.code == .unsupportedContent else { throw error }
            refusal = String(describing:error.code)
        }
        let captured = try XCTUnwrap(raw,"normal producer must reach actual raw SDK capture")
        add(Self.attachment(captured,name:"T042-single-line-"+label+"-RAW-UNQUALIFIED_OUTPUT"))
        XCTAssertEqual(rawCount,1); XCTAssertLessThanOrEqual(importCount,1)
        XCTAssertFalse(captured.isEmpty); XCTAssertNotEqual(captured,original)
        XCTAssertEqual(f.bytes,original); XCTAssertEqual(Self.hash(f.bytes),originalHash)
        var report = ["status=UNQUALIFIED_OUTPUT diagnostic=CAPTURE_EXECUTION_ONLY",
            "profile=\(label) requestedUTF16=\(Array(text.utf16)) requestedFont=Helvetica requestedBounds=\(bounds)",
            "sessionID=\(f.session.rawValue) revisionID=\(f.revision.rawValue) pageID=\(f.pages[1].rawValue) pageIndex=1 annotationID=\(id)",
            "sourceSHA256Before=\(originalHash) sourceSHA256After=\(Self.hash(f.bytes)) sourceUnchanged=\(f.bytes == original)",
            "rawSHA256=\(Self.hash(captured)) rawCaptureCount=\(rawCount) importCallbackReached=\(importCount > 0) importCallbackCount=\(importCount)",
            "normalMutateReturned=\(returned) normalRefusal=\(refusal)",
            "normalBoundary=\(returned ? "returned":"refused-" + (importCount == 0 ? "before-import-callback":"after-import-callback")) (callback is before conservation/selection)",
            "productionQualification=UNRUN independentSavedFontGlyphMappingOutlineMaskProof=UNRUN"]
        defer {
            let a = XCTAttachment(string:report.joined(separator:"\n"))
            a.name = "T042-single-line-"+label+"-capture-UNQUALIFIED_OUTPUT"; a.lifetime = .keepAlways; add(a)
        }
        if let imported {
            add(Self.attachment(imported,name:"T042-single-line-"+label+"-IMPORTED-UNQUALIFIED_OUTPUT"))
            report.append("importedSHA256=\(Self.hash(imported))")
        }
        let document = try XCTUnwrap(PDFDocument(data:captured))
        defer { withExtendedLifetime(document) {} }
        let annotations = try XCTUnwrap(document.page(at:1)).annotations
        XCTAssertEqual(annotations.count,1)
        let selected = try XCTUnwrap(annotations.last)
        func rgba(_ color:NSColor?) -> String {
            guard let c = color?.usingColorSpace(.sRGB) else { return "unavailable" }
            return "\(c.redComponent),\(c.greenComponent),\(c.blueComponent),\(c.alphaComponent)"
        }
        report += ["actual.type=\(selected.type ?? "nil") actual.bounds=\(selected.bounds)",
            "actual.ContentsUTF16=\(selected.contents.map{Array($0.utf16)} ?? [])",
            "actual.font=\(selected.font?.fontName ?? "nil") actual.fontSize=\(selected.font.map{Double($0.pointSize)}.map{String($0)} ?? "nil")",
            "actual.colorSRGB=\(rgba(selected.color)) actual.fontColorSRGB=\(rgba(selected.fontColor))",
            "actual.author=\(selected.userName ?? "nil") actual.identity=\(selected.value(forAnnotationKey:.name) as? String ?? "nil")",
            "actual.hasAP=\(selected.hasAppearanceStream) actual.display=\(selected.shouldDisplay) actual.print=\(selected.shouldPrint)"]
        // Observe actual SDK storage through Core Graphics. Do not rewrite a
        // NAME into a STRING, fabricate an AP or invoke the strict importer a
        // second time. Raw PDF attachment retains all private/resource bytes.
        let cg = try Self.cg(captured), page = try XCTUnwrap(cg.page(at:2)?.dictionary)
        var array:CGPDFArrayRef?, dictionary:CGPDFDictionaryRef?, da:CGPDFObjectRef?
        guard CGPDFDictionaryGetArray(page,"Annots",&array), let array,
              CGPDFArrayGetCount(array) == 1, CGPDFArrayGetDictionary(array,0,&dictionary), let dictionary else {
            throw OperationError(code:.verificationFailed)
        }
        defer { withExtendedLifetime(cg) {} }
        if CGPDFDictionaryGetObject(dictionary,"DA",&da), let da {
            report.append("actual.DA.CGType=\(CGPDFObjectGetType(da).rawValue)")
            var string:CGPDFStringRef?, name:UnsafePointer<CChar>?
            if CGPDFDictionaryGetString(dictionary,"DA",&string), let string {
                let count = CGPDFStringGetLength(string)
                if let pointer = CGPDFStringGetBytePtr(string) {
                    report.append("actual.DA.STRING.hex=\(Data(bytes:pointer,count:count).map{String(format:"%02x",$0)}.joined())")
                }
            } else if CGPDFDictionaryGetName(dictionary,"DA",&name), let name {
                report.append("actual.DA.NAME.decoded=\(String(cString:name)) (exact lexical bytes in RAW attachment)")
            }
        } else { report.append("actual.DA=absent") }
        var storedContents:CGPDFStringRef?, rectangle:CGPDFArrayRef?
        if CGPDFDictionaryGetString(dictionary,"Contents",&storedContents), let storedContents,
           let value = CGPDFStringCopyTextString(storedContents) {
            report.append("actual.storedContentsUTF16=\(Array((value as String).utf16))")
        } else { report.append("actual.storedContents=absent-or-nonstring") }
        if CGPDFDictionaryGetArray(dictionary,"Rect",&rectangle), let rectangle {
            var numbers = [Double]()
            for i in 0..<CGPDFArrayGetCount(rectangle) {
                var n:CGPDFReal = 0
                if CGPDFArrayGetNumber(rectangle,i,&n) { numbers.append(Double(n)) }
            }
            report.append("actual.storedRect=\(numbers)")
        }
        // Request-only proposed helper: no producer method/plan, AP transform,
        // resource or readback size feeds these expectations. No active proof.
        do {
            let plan = try ReviewStageVerifier.proposedTypedSingleLineReference(text:text,fontName:"Helvetica",fontSize:66,bounds:bounds,safePoint:{})
            report += ["proposedReference=constructed NOT_ADMISSION trustedGlyphOutlineWitness=UNQUALIFIED",
                "proposedReference.requestedUTF16=\(plan.requestedUTF16) baseline=\(plan.baseline) width=\(plan.width) ascent=\(plan.ascent) descent=\(plan.descent) leading=\(plan.leading)"]
            for (i,glyph) in plan.glyphs.enumerated() {
                report.append("referenceGlyph=\(i) trustedFontLocalGID=\(glyph.trustedFontGlyph) backingIndex=\(glyph.backingIndex) position=\(glyph.position) advance=\(glyph.advance) outlineBounds=\(String(describing:glyph.outline?.boundingBoxOfPath))")
                glyph.outline?.applyWithBlock { element in
                    let e = element.pointee
                    let count:Int
                    switch e.type {
                    case .moveToPoint,.addLineToPoint: count = 1
                    case .addQuadCurveToPoint: count = 2
                    case .addCurveToPoint: count = 3
                    case .closeSubpath: count = 0
                    @unknown default: report.append("referenceOutlineUnknownElement=1"); return
                    }
                    report.append("referenceGlyph=\(i) pathElement=\(e.type.rawValue) points=\((0..<count).map{String(describing:e.points[$0])}.joined(separator:";"))")
                }
            }
        } catch let error as OperationError {
            report.append("proposedReference=refused code=\(error.code) proof=UNREACHED output=UNQUALIFIED_OUTPUT")
        }
    }
    #endif
    nonisolated func testSingleLine36AdaNormalMutateReturnsFullyVerifiedFinalBytes() throws {
        try NativeExecutionLane.queue.sync {try singleLineProductPositive("Ada")}
    }
    nonisolated func testSingleLine36PinnedDecomposedNormalMutateReturnsFullyVerifiedFinalBytes() throws {
        try NativeExecutionLane.queue.sync {try singleLineProductPositive("Ada e\u{0301}")}
    }
    nonisolated private func singleLineProductPositive(_ text:String)throws {
        let f=try Fixture(),id=UUID(),source=f.bytes
        XCTAssertEqual(Self.hash(source),SingleLineTypedProfileFixture.sourceSHA256)
        var raw:Data?,imported:Data?,rawCount=0,importCount=0
        let result=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,
            bounds:.init(x:40,y:150,width:200,height:70),mark:.typed(text:text,fontName:"Helvetica")),
            capture:{raw=$0;rawCount+=1},captureImported:{imported=$0;importCount+=1})
        XCTAssertEqual(rawCount,1);XCTAssertEqual(importCount,1)
        XCTAssertNotNil(raw);XCTAssertEqual(try XCTUnwrap(imported),result.bytes)
        XCTAssertEqual(f.bytes,source);XCTAssertEqual(result.sourceSHA256,Self.hash(source))
        let a=try Self.savedAnnotation(result.bytes,page:1)
        XCTAssertEqual(a.font?.fontName,"Helvetica");XCTAssertEqual(a.font?.pointSize,66)
        XCTAssertEqual(a.contents.map{Array($0.utf16)},Array(text.utf16))
        try Self.assertDAString(result.bytes,value:"/Helvetica 66 Tf 0 g")
        try Self.assertPreserved(source,result.bytes)
        // Full FINAL-byte pin, exact request-font paths, native scalar/boxes,
        // actual+reference containment, achromatic and literal mask again.
        try ReviewStageVerifier.typedAppearance(result.bytes,page:1,index:0,id:id,bounds:CGRect(x:40,y:150,width:200,height:70),
            text:text,fontName:"Helvetica",fontSize:66,safePoint:{})
        let facts=try LDUPdfNativeStage.inspect(result.bytes,password:nil)
        let extracted=try LDUPdfNativeStage.reviewAppearanceText(result.bytes,expectedFacts:facts,page:1,annotationIndex:0,safePoint:{true})
        XCTAssertEqual(Array(extracted.utf16),text.utf16.count==3 ? [65,100,97]:[65,100,97,32,233])
        add(Self.attachment(result.bytes,name:text.utf16.count==3 ? "T042-single-line36-Ada-PRODUCT-final":"T042-single-line36-decomposed-PRODUCT-final"))
    }
    nonisolated private static func singleLineImport(_ raw:Data,canary:Bool,
                                                     metadata:LDUPdfSDKReviewMetadata?=nil)throws->Data {
        let source=SingleLineTypedProfileFixture.source,id=canary ? SingleLineTypedProfileFixture.canaryID:SingleLineTypedProfileFixture.adaID
        let intent=metadata ?? LDUPdfSDKReviewMetadata(singleLineText:canary ? "Ada e\u{0301}":"Ada",fontName:"Helvetica",fontSize:66,producerAuthor:"Laurent Dubertrand")
        let facts=try LDUPdfNativeStage.inspect(source,password:nil),box:[NSNumber]=[40,150,240,220]
        let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:"FreeText",bounds:box,metadata:intent,safePoint:{true})
        return try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:raw,observation:observation,page:1,
            annotationID:id,subtype:"FreeText",bounds:box,metadata:intent,safePoint:{true})
    }
    nonisolated func testSingleLine36GenuineRawProfilesCloseExactMeasuredInputEpoch() throws {
        try NativeExecutionLane.queue.sync {
            XCTAssertEqual(Self.hash(SingleLineTypedProfileFixture.source),SingleLineTypedProfileFixture.sourceSHA256)
            for (raw,canary,digest) in [(SingleLineTypedProfileFixture.ada,false,SingleLineTypedProfileFixture.adaSHA256),
                                      (SingleLineTypedProfileFixture.canary,true,SingleLineTypedProfileFixture.canarySHA256)] {
                XCTAssertEqual(Self.hash(raw),digest)
                let result=try Self.singleLineImport(raw,canary:canary),id=try XCTUnwrap(UUID(uuidString:canary ? SingleLineTypedProfileFixture.canaryID:SingleLineTypedProfileFixture.adaID))
                try Self.assertPreserved(SingleLineTypedProfileFixture.source,result)
                try ReviewStageVerifier.typedAppearance(result,page:1,index:0,id:id,bounds:CGRect(x:40,y:150,width:200,height:70),
                    text:canary ? "Ada e\u{0301}":"Ada",fontName:"Helvetica",fontSize:66,safePoint:{})
                XCTAssertEqual(try Self.savedAnnotation(result,page:1).font?.pointSize,66)
                add(Self.attachment(result,name:canary ? "T042-single-line36-captured-canary-import":"T042-single-line36-captured-Ada-import"))
            }
        }
    }
    nonisolated func testSingleLine36PrivateAndStandardPairedLossesCannotBorrowOldProfiles() throws {
        try NativeExecutionLane.queue.sync {
            let raw=SingleLineTypedProfileFixture.canary
            _=try Self.singleLineImport(raw,canary:true) // passing pair before loss family
            var losses=[(String,Data)]()
            for (name,old,new,one) in [("Q-disagreement","/Q 0","/Q 1",true),("Q-one","/Q 0","/Q 1",false),
                ("Q-type","/Q 0","/Q 0.0",false),("Q-null","/Q 0","/Q null",false),
                ("BS-one","/W 0","/W 1",false),("F-no-print","/F 4","/F 0",false),
                ("unknown-null","/Q 0","/Q 0 /Unknown null",false),
                ("extras-null","/AAPL:AKExtras","/AAPL:AKExtras null /DeletedExtras",false),
                ("opaque-CA","/Q 0","/Q 0 /CA 1",false),
                ("DR","/Q 0","/Q 0 /DR << >>",false),
                ("action","/Q 0","/Q 0 /A << /S /JavaScript >>",false),
                ("author","Laurent Dubertrand","Other author",false),
                ("DA-wrong-font","/Helvetica#232066#2320Tf#23200#2320g","/Courier#232066#2320Tf#23200#2320g",false)] {
                losses.append((name,try SingleLineTypedProfileFixture.literal(raw,old:old,new:new,occurrence:one ? 0:nil)))
            }
            for (name,slot,value) in [("unused-not-witness",44,Data([0x10,0])),("font-size",145,Data([0x23,0x40,0x50,0,0,0,0,0,0])),
                ("paragraph-class",139,try CircleProfileFixture.ascii("NSMutableParagraphStyle")),
                ("private-UUID-equals-NM",65,try CircleProfileFixture.ascii(SingleLineTypedProfileFixture.canaryID)),
                ("paragraph-alias",136,Data([0x80,34])),("private-type",128,Data([0x09]))] {
                losses.append((name,try TextBoxSquareProfileFixture.slot(raw,slot,token:value)))
            }
            let rtf=try TextBoxSquareProfileFixture.token(raw,98)
            var wrongRTF=rtf;wrongRTF[wrongRTF.count-2] ^= 1
            losses.append(("RTF",try TextBoxSquareProfileFixture.slot(raw,98,token:wrongRTF)))
            losses.append(("nineteenth-unused",try SingleLineTypedProfileFixture.rebuilding(raw){$0.append(Data([8]))}))
            losses.append(("physical-alias-clone",try SingleLineTypedProfileFixture.rebuilding(raw){tokens in
                // Semantic Color/Font alias topology cannot change through an
                // equal-byte physical clone, even with equal decoded values.
                tokens.append(tokens[129]);tokens[124][tokens[124].count-1]=186
            }))
            for (name,changed) in losses { // constructors are OUTSIDE throwing assertions
                XCTAssertThrowsError(try Self.singleLineImport(changed,canary:true),name)
            }
            for intended in [LDUPdfSDKReviewMetadata(singleLineText:"Ada é",fontName:"Helvetica",fontSize:66,producerAuthor:"Laurent Dubertrand"),
                LDUPdfSDKReviewMetadata(singleLineText:"Ada e\u{0301}",fontName:"Helvetica",fontSize:12,producerAuthor:"Laurent Dubertrand"),
                LDUPdfSDKReviewMetadata(singleLineText:"Ada e\u{0301}",fontName:"Courier",fontSize:66,producerAuthor:"Laurent Dubertrand"),
                LDUPdfSDKReviewMetadata(singleLineText:"Ada e\u{0301}",fontName:"Helvetica",fontSize:66,producerAuthor:"Other author")] {
                XCTAssertThrowsError(try Self.singleLineImport(raw,canary:true,metadata:intended),"immutable requested intent")
            }
            // Identical private RTF/paint does NOT permit composing Contents.
            let decomposed=Data([40,0xfe,0xff])+Data("\\000A\\000d\\000a\\000 \\000e\\003\\001)".utf8)
            let composed=Data("<feff004100640061002000e9>".utf8)
            let publicComposed=try SingleLineTypedProfileFixture.literal(raw,old:decomposed,new:composed)
            let bothComposed=try TextBoxSquareProfileFixture.slot(publicComposed,110,token:Data([0x65,0,65,0,100,0,97,0,32,0,233]))
            XCTAssertThrowsError(try Self.singleLineImport(bothComposed,canary:true),"exact decomposed Contents independent of paint")
        }
    }
    nonisolated func testSingleLine36SourceReadFontEnvelopesAndActualAPLossesRefuse() throws {
        try NativeExecutionLane.queue.sync {
            let raw=SingleLineTypedProfileFixture.canary
            _=try Self.singleLineImport(raw,canary:true)
            let header=Data("15 0 obj\n<< /Length1 7284 >> \nstream\n".utf8),range=try XCTUnwrap(raw.range(of:header))
            var envelopes=[(String,Data)]()
            for (name,new) in [("missing-Length1","15 0 obj\n<< >> \nstream\n"),
                ("mistyped-Length1","15 0 obj\n<< /Length1 (7284) >> \nstream\n"),
                ("extra-Length","15 0 obj\n<< /Length 7284 /Length1 7284 >> \nstream\n"),
                ("header-role","15 0 obj\n<< /Length2 7284 >> \nstream\n"),
                ("wrong-generation","15 1 obj\n<< /Length1 7284 >> \nstream\n")] {
                envelopes.append((name,try SingleLineTypedProfileFixture.replacing(raw,range:range,with:Data(new.utf8))))
            }
            let end=range.upperBound+7284
            envelopes.append(("trailing-payload",try SingleLineTypedProfileFixture.replacing(raw,range:end..<end,with:Data([0]))))
            envelopes.append(("gap-before-next-header",try SingleLineTypedProfileFixture.replacing(raw,range:(end+18)..<(end+18),with:Data([10]))))
            for (name,offset) in [("cmap142",5622),("hmtx6",5372),("glyf",5704+100),("hints",2388+100)] {
                var changed=raw;changed[range.upperBound+offset] ^= 1
                envelopes.append((name,changed))
            }
            for (name,changed) in envelopes {XCTAssertThrowsError(try Self.singleLineImport(changed,canary:true),"SourceRead "+name)}
            for (name,payload) in SingleLineTypedProfileFixture.programLosses {
                let changed=try SingleLineTypedProfileFixture.rawProgram(raw,encoded:payload)
                XCTAssertThrowsError(try Self.singleLineImport(changed,canary:true),"actual AP recipe "+name)
            }
        }
    }
    nonisolated func testSingleLine36ObservationAndProductBindingsRemainMandatory() throws {
        try NativeExecutionLane.queue.sync {
            let source=SingleLineTypedProfileFixture.source,raw=SingleLineTypedProfileFixture.canary,id=SingleLineTypedProfileFixture.canaryID
            let metadata=LDUPdfSDKReviewMetadata(singleLineText:"Ada e\u{0301}",fontName:"Helvetica",fontSize:66,producerAuthor:"Laurent Dubertrand")
            let box:[NSNumber]=[40,150,240,220],facts=try LDUPdfNativeStage.inspect(source,password:nil)
            let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
            func apply(_ input:Data,_ candidate:Data,_ page:Int,_ identity:String,_ bounds:[NSNumber],_ intent:LDUPdfSDKReviewMetadata)throws->Data {
                try LDUPdfNativeStage.applySDKReview(input,expectedFacts:LDUPdfNativeStage.inspect(input,password:nil),candidate:candidate,
                    observation:observation,page:page,annotationID:identity,subtype:"FreeText",bounds:bounds,metadata:intent,safePoint:{true})
            }
            _=try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:raw,observation:observation,page:1,
                annotationID:id,subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
            let changed=try SingleLineTypedProfileFixture.literal(raw,old:"/Q 0",new:"/Q 1")
            let otherSource=try ReviewFixture.mutate(source){_,_,trailer in trailer[Data("SingleLineSourceLoss".utf8)] = .number("1")}
            XCTAssertThrowsError(try apply(source,changed,1,id,box,metadata),"candidate binding")
            XCTAssertThrowsError(try apply(otherSource,raw,1,id,box,metadata),"source binding")
            XCTAssertThrowsError(try apply(source,raw,0,id,box,metadata),"page binding")
            XCTAssertThrowsError(try apply(source,raw,1,UUID().uuidString,box,metadata),"annotation UUID binding")
            XCTAssertThrowsError(try apply(source,raw,1,id,[40,150,241,220],metadata),"bounds binding")
            let otherAuthor=LDUPdfSDKReviewMetadata(singleLineText:"Ada e\u{0301}",fontName:"Helvetica",fontSize:66,producerAuthor:"Other author")
            XCTAssertThrowsError(try apply(source,raw,1,id,box,otherAuthor),"immutable producer-author observation binding")
            let f=try Fixture(),command=ReviewCommand.placeVisualSignature(pageID:f.pages[1],annotationID:UUID(),
                bounds:.init(x:40,y:150,width:200,height:70),mark:.typed(text:"Ada e\u{0301}",fontName:"Helvetica"))
            let stale=try f.context(revision:RevisionID(rawValue:UUID())),denied=try f.context(annotate:false)
            XCTAssertThrowsError(try f.run(command,context:stale),"current revision")
            XCTAssertThrowsError(try f.run(command,context:denied),"permission")
        }
    }
    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    nonisolated func testSingleLine36PostImportGlyphAndPaintDetectorsReachNativeThenLiteralMask() throws {
        try NativeExecutionLane.queue.sync {
            let original=try Self.singleLineImport(SingleLineTypedProfileFixture.canary,canary:true)
            let id=try XCTUnwrap(UUID(uuidString:SingleLineTypedProfileFixture.canaryID)),text="Ada e\u{0301}"
            try ReviewStageVerifier.singleLineLiteralForQualification(original,page:1,id:id,text:text,safePoint:{})
            func consume(_ bytes:Data)throws {
                let facts=try LDUPdfNativeStage.inspect(bytes,password:nil)
                let value=try LDUPdfNativeStage.reviewAppearanceText(bytes,expectedFacts:facts,page:1,annotationIndex:0,safePoint:{true})
                XCTAssertFalse(value.isEmpty) // native scalar+box consumer RETURNED
            }
            for (name,payload) in SingleLineTypedProfileFixture.programLosses where name != "extra-BT" {
                let changed=try ReviewFixture.mutate(original){syntax,objects,_ in
                    let pages=try syntax.pageReferences(),a=try syntax.dictionary(try syntax.annotations(page:pages[1])[0])
                    let ap=try syntax.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
                    guard case .reference(let normal)?=ap[Data("N".utf8)],case .stream(var d,_)=try syntax.object(normal) else {throw OperationError(code:.verificationFailed)}
                    d[Data("Length".utf8)] = .number(String(payload.count));objects[normal] = .stream(d,payload)
                }
                try consume(changed) // construction/reopen/consumer outside Throws
                XCTAssertThrowsError(try ReviewStageVerifier.typedAppearance(changed,page:1,index:0,id:id,bounds:CGRect(x:40,y:150,width:200,height:70),
                    text:text,fontName:"Helvetica",fontSize:66,safePoint:{}),"exact saved proof "+name)
                XCTAssertThrowsError(try ReviewStageVerifier.singleLineLiteralForQualification(changed,page:1,id:id,text:text,safePoint:{}),"isolated literal mask "+name)
            }
            for mode in ["drop-acute","move-acute","replace-acute-outline"] {
                let changed=try ReviewFixture.mutate(original){syntax,objects,_ in
                    let pages=try syntax.pageReferences(),a=try syntax.dictionary(try syntax.annotations(page:pages[1])[0])
                    let ap=try syntax.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
                    guard case .stream(let form,_)=try syntax.resolve(try XCTUnwrap(ap[Data("N".utf8)])) else {throw OperationError(code:.verificationFailed)}
                    let resources=try syntax.dictionary(try XCTUnwrap(form[Data("Resources".utf8)])),fonts=try syntax.dictionary(try XCTUnwrap(resources[Data("Font".utf8)]))
                    let font=try syntax.dictionary(try XCTUnwrap(fonts[Data("TT1".utf8)])),descriptor=try syntax.dictionary(try XCTUnwrap(font[Data("FontDescriptor".utf8)]))
                    guard case .reference(let file)?=descriptor[Data("FontFile2".utf8)],case .stream(let d,var bytes)=try syntax.object(file) else {throw OperationError(code:.verificationFailed)}
                    let compound=Data([0xff,0xff,0,0x48,0xff,0xda,4,0x1a,5,0xde,2,0x22,0,5,0,0,0,3,0,7,0,0xf3,0,0])
                    let at=try XCTUnwrap(bytes.range(of:compound)).lowerBound
                    if mode == "move-acute" {bytes[at+20]=1;bytes[at+21]=0x90} // x400; exact bbox still set by base-e
                    else if mode == "drop-acute" {
                        bytes[at+19]=1 // existing space glyph, empty component outline
                        bytes[at+8]=4;bytes[at+9]=0x49 // exact composite maxY1097
                    } else {
                        // Same four on-curve points/topology/instructions/bbox;
                        // replace point1 x276 with x393, retaining x138/x543.
                        let coordinates=Data([2,0x1f,0xfe,0xf5,0x8a,0xb7,5,0xde,0xfe,0xdf,1,0x21,0,0,0])
                        let xy=try XCTUnwrap(bytes.range(of:coordinates)).lowerBound
                        bytes[xy+2]=0xff;bytes[xy+3]=0x6a;bytes[xy+4]=0xff
                    }
                    objects[file] = .stream(d,bytes) // Length/loca/table topology unchanged; labels/metadata preserved
                }
                try consume(changed)
                XCTAssertThrowsError(try ReviewStageVerifier.typedAppearance(changed,page:1,index:0,id:id,bounds:CGRect(x:40,y:150,width:200,height:70),
                    text:text,fontName:"Helvetica",fontSize:66,safePoint:{}),"full used-font payload "+mode)
                XCTAssertThrowsError(try ReviewStageVerifier.singleLineLiteralForQualification(changed,page:1,id:id,text:text,safePoint:{}),"isolated mark mask "+mode)
            }
        }
    }
    nonisolated func testSingleLine36RequestReferenceCannotFollowCandidateFontBaselineOrMark() throws {
        try NativeExecutionLane.queue.sync {
            let box=CGRect(x:40,y:150,width:200,height:70),text="Ada e\u{0301}"
            let p=try ReviewStageVerifier.proposedTypedSingleLineReference(text:text,fontName:"Helvetica",fontSize:66,bounds:box,safePoint:{})
            try ReviewStageVerifier.singleLineReferenceForQualification(p)
            let wrongBaseline=ReviewStageVerifier.ProposedTypedSingleLineReference(requestedUTF16:p.requestedUTF16,
                baseline:CGPoint(x:p.baseline.x,y:p.baseline.y+1),width:p.width,ascent:p.ascent,descent:p.descent,leading:p.leading,glyphs:p.glyphs)
            var glyphs=p.glyphs;let last=try XCTUnwrap(glyphs.last)
            glyphs[glyphs.count-1] = .init(backingIndex:last.backingIndex,trustedFontGlyph:last.trustedFontGlyph,
                position:last.position,advance:last.advance,outline:nil)
            let wrongMark=ReviewStageVerifier.ProposedTypedSingleLineReference(requestedUTF16:p.requestedUTF16,baseline:p.baseline,
                width:p.width,ascent:p.ascent,descent:p.descent,leading:p.leading,glyphs:glyphs)
            XCTAssertThrowsError(try ReviewStageVerifier.singleLineReferenceForQualification(wrongBaseline))
            XCTAssertThrowsError(try ReviewStageVerifier.singleLineReferenceForQualification(wrongMark))
            XCTAssertThrowsError(try ReviewStageVerifier.proposedTypedSingleLineReference(text:text,fontName:"Courier",fontSize:66,bounds:box,safePoint:{}))
        }
    }
    #endif

    nonisolated func testCurrentTypedDA66ProfilesUseValidatedFittedProducer() throws {
        try NativeExecutionLane.queue.sync {
            for text in ["Ada","Ada e\u{0301}"] {
                let f=try Fixture(),id=UUID(),box=CGRect(x:40,y:150,width:200,height:70)
                let product=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,
                    bounds:.init(x:40,y:150,width:200,height:70),mark:.typed(text:text,fontName:"Helvetica")))
                try Self.assertDAString(product.bytes,value:"/Helvetica 66 Tf 0 g")
                let saved=try Self.savedAnnotation(product.bytes,page:1)
                XCTAssertEqual(saved.font?.fontName,"Helvetica");XCTAssertEqual(saved.font?.pointSize,66)
                XCTAssertEqual(saved.contents.map{Array($0.utf16)},Array(text.utf16))
                try ReviewStageVerifier.typedAppearance(product.bytes,page:1,index:0,id:id,bounds:box,
                    text:text,fontName:"Helvetica",fontSize:66,safePoint:{})
                try Self.assertPreserved(f.bytes,product.bytes)
                add(Self.attachment(product.bytes,name:"T042-current-typed-DA66-positive"))
            }
        }
    }

    nonisolated func testSelectedDAAdapterKeepsExactCanaryFontAndBindsIntendedMetadata() throws {
        try NativeExecutionLane.queue.sync {
            let source=CapturedSDKProfileFixture.source,raw=CapturedSDKProfileFixture.typed
            let id="C345A0CA-F077-4E1D-A2CE-1329AF6FAA50",box:[NSNumber]=[40,150,240,220],text="Ada e\u{0301}"
            let facts=try LDUPdfNativeStage.inspect(source,password:nil)
            let metadata=LDUPdfSDKReviewMetadata(text:text,fontName:"Helvetica",fontSize:66)
            let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:"FreeText",
                bounds:box,metadata:metadata,safePoint:{true})
            func apply(_ bytes:Data,_ intended:LDUPdfSDKReviewMetadata?,_ observed:LDUPdfSDKReviewObservation)throws->Data {
                try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observed,page:1,
                    annotationID:id,subtype:"FreeText",bounds:box,metadata:intended,safePoint:{true})
            }
            let result=try apply(raw,metadata,observation)
            try Self.assertPreserved(source,result)
            let expected=PDFAnnotation(bounds:CGRect(x:40,y:150,width:200,height:70),forType:.freeText,withProperties:nil)
            expected.contents=text;expected.font=try XCTUnwrap(NSFont(name:"Helvetica",size:66));expected.fontColor = .black;expected.color = .clear
            expected.userName="Laurent Dubertrand";let border=PDFBorder();border.lineWidth=0;expected.border=border
            try Self.assertDAString(result,value:"/Helvetica 66 Tf 0 g")
            try ReviewAssetService.verifySaved(result,pageIndex:1,index:0,expected:expected,annotationID:try XCTUnwrap(UUID(uuidString:id)),safePoint:{})
            try ReviewStageVerifier.typedAppearance(result,page:1,index:0,id:try XCTUnwrap(UUID(uuidString:id)),bounds:expected.bounds,
                text:text,fontName:"Helvetica",fontSize:66,safePoint:{})
            XCTAssertThrowsError(try apply(raw,nil,observation))
            for changed in [LDUPdfSDKReviewMetadata(text:text,fontName:"Helvetica",fontSize:12),
                            LDUPdfSDKReviewMetadata(text:text,fontName:"Courier",fontSize:66),
                            LDUPdfSDKReviewMetadata(text:"Ada é",fontName:"Helvetica",fontSize:66),LDUPdfSDKReviewMetadata(inkOpacity:0.5)] {
                XCTAssertThrowsError(try apply(raw,changed,observation))
            }
            let proper=try Self.capturedDA(raw,replacement:"(/Helvetica 66 Tf 0 g)")
            let properObservation=try LDUPdfNativeStage.observeSDKReview(source,candidate:proper,page:1,annotationID:id,
                subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
            try Self.assertDAString(try apply(proper,metadata,properObservation),value:"/Helvetica 66 Tf 0 g")
            // Both types are finite profiles. Null, unknown names, wrong size,
            // operators, operands and type substitutions never get repaired.
            for replacement in ["null","66","/Unknown","(/Helvetica 12 Tf 0 g)","(/Helvetica 66 Tf 0 g q)",
                                "(/TT1 66 Tf 0 g)","(/Helvetica 66 1 Tf 0 g)","/Helvetica#232012#2320Tf#23200#2320g"] {
                let changed=try Self.capturedDA(raw,replacement:replacement)
                let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:changed,page:1,annotationID:id,
                    subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
                XCTAssertThrowsError(try apply(changed,metadata,observed),replacement)
                XCTAssertThrowsError(try apply(changed,metadata,observation),"bound raw bytes")
            }
            for (old,new) in [("66 0 0 66","12 0 0 12"),("(Ad)","(Bd)"),("/TT1 1 Tf","/TT2 1 Tf")] {
                let changed=try ReviewFixture.mutate(result){syntax,objects,_ in
                    let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1]),a=try syntax.dictionary(try XCTUnwrap(items.last))
                    let ap=try syntax.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
                    guard case .reference(let ref)?=ap[Data("N".utf8)],case .stream(var form,let encoded)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                    var program=try syntax.decodedStream(encoded,dictionary:form)
                    let range=try XCTUnwrap(program.range(of:Data(old.utf8)));program.replaceSubrange(range,with:Data(new.utf8))
                    form.removeValue(forKey:Data("Filter".utf8));form[Data("Length".utf8)] = .number(String(program.count));objects[ref] = .stream(form,program)
                }
                let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:changed,page:1,annotationID:id,
                    subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
                XCTAssertThrowsError(try apply(changed,metadata,observed),"actual AP "+old)
            }
            let scaled=try ReviewFixture.mutate(result){syntax,objects,_ in
                let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1])
                guard case .reference(let ref)?=items.last else {throw OperationError(code:.verificationFailed)}
                var a=try syntax.dictionary(.reference(ref));a[Data("Rect".utf8)] = .array([40,150,140,170].map{.number(String($0))});objects[ref] = .dictionary(a)
            }
            let scaledBox:[NSNumber]=[40,150,140,170]
            let scaledObservation=try LDUPdfNativeStage.observeSDKReview(source,candidate:scaled,page:1,annotationID:id,
                subtype:"FreeText",bounds:scaledBox,metadata:metadata,safePoint:{true})
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:scaled,observation:scaledObservation,
                page:1,annotationID:id,subtype:"FreeText",bounds:scaledBox,metadata:metadata,safePoint:{true}),"coherent Rect cannot scale a fitted-66 AP")
            for mode in ["matrix","fontProgram","fontWidth","fontAlias","nullDA","missingDA","extraCA","DR","action","widget","text"] {
                let changed=try ReviewFixture.mutate(result){syntax,objects,_ in
                    func key(_ s:String)->Data{Data(s.utf8)}
                    let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1])
                    guard case .reference(let selected)?=items.last else {throw OperationError(code:.verificationFailed)}
                    var a=try syntax.dictionary(.reference(selected))
                    if ["nullDA","missingDA","extraCA","DR","action","widget","text"].contains(mode) {
                        switch mode {
                        case "nullDA":a[key("DA")] = .null
                        case "missingDA":a.removeValue(forKey:key("DA"))
                        case "extraCA":a[key("CA")] = .number("0.5")
                        case "DR":a[key("DR")] = .dictionary([:])
                        case "action":a[key("A")] = .dictionary([key("S"):.name(key("JavaScript"))])
                        case "widget":a[key("Subtype")] = .name(key("Widget"))
                        default:a[key("Contents")] = .string(Data("Ada é".utf8))
                        };objects[selected] = .dictionary(a);return
                    }
                    let ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                    guard case .reference(let normal)?=ap[key("N")],case .stream(var form,let encoded)=try syntax.object(normal) else {throw OperationError(code:.verificationFailed)}
                    if mode == "matrix" {form[key("Matrix")] = .array([1,0,0,1,1,0].map{.number(String($0))});objects[normal] = .stream(form,encoded);return}
                    var resources=try syntax.dictionary(try XCTUnwrap(form[key("Resources")]))
                    var table=try syntax.dictionary(try XCTUnwrap(resources[key("Font")]))
                    if mode == "fontAlias" {table[key("TT2")]=table[key("TT1")];resources[key("Font")] = .dictionary(table);form[key("Resources")] = .dictionary(resources);objects[normal] = .stream(form,encoded);return}
                    guard case .reference(let fontRef)?=table[key("TT1")] else {throw OperationError(code:.verificationFailed)}
                    var font=try syntax.dictionary(.reference(fontRef))
                    if mode == "fontWidth" {
                        var widths=try syntax.array(try XCTUnwrap(font[key("Widths")]));widths[65-32] = .number("668")
                        font[key("Widths")] = .array(widths);objects[fontRef] = .dictionary(font);return
                    }
                    let descriptor=try syntax.dictionary(try XCTUnwrap(font[key("FontDescriptor")]))
                    guard case .reference(let file)?=descriptor[key("FontFile2")],case .stream(let d,let original)=try syntax.object(file),!original.isEmpty else {throw OperationError(code:.verificationFailed)}
                    var payload=original;payload[payload.count-1] ^= 1;objects[file] = .stream(d,payload)
                }
                XCTAssertThrowsError(try apply(changed,metadata,observation),mode+" raw binding")
                if mode != "widget" {
                    let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:changed,page:1,annotationID:id,
                        subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
                    XCTAssertThrowsError(try apply(changed,metadata,observed),mode+" independent eligibility")
                }
            }
            add(Self.attachment(result,name:"T042-selected-DA-string-native-qualification-candidate"))
        }
    }
    /// Test-local equal-extent DA type/value faults on the pinned object-10
    /// capture. Both public and private duplicate change together; xref/font/AP
    /// bytes stay literal. This is never labeled a genuine SDK STRING output.
    nonisolated private static func capturedDA(_ raw:Data,replacement:String)throws->Data {
        guard hash(raw)=="aa96f870b6a3d4472b69fcc7d7135c6533fa1801f547520af6c36926a7a94a56" else {throw OperationError(code:.verificationFailed)}
        let old=Data("/Helvetica#232066#2320Tf#23200#2320g".utf8),new=Data(replacement.utf8)
        guard new.count<=old.count else {throw OperationError(code:.verificationFailed)}
        var padded=new;padded.append(Data(repeating:32,count:old.count-new.count))
        var result=raw,cursor=0,count=0
        while let range=raw.range(of:old,in:cursor..<raw.count) {
            result.replaceSubrange(range,with:padded);cursor=range.upperBound;count+=1
        }
        guard count==2 else {throw OperationError(code:.verificationFailed)}
        return result
    }

    nonisolated private static func assertDAString(_ bytes:Data,value:String)throws {
        let syntax=try T035PDFSyntax(bytes),pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
        let a=try syntax.dictionary(try XCTUnwrap(items.last))
        XCTAssertEqual(a[Data("DA".utf8)],.string(Data(value.utf8)))
    }

    nonisolated func testCapturedMeasurementFontPositiveRecordsFirstWarningBoundary() throws {
        try NativeExecutionLane.queue.sync {
            let source=CapturedSDKProfileFixture.source,raw=CapturedSDKProfileFixture.measurement
            add(Self.attachment(source,name:"T042-one-font-source"));add(Self.attachment(raw,name:"T042-one-font-raw"))
            let marker=Data("<< /Length1 7476 >> \nstream\n".utf8),start=try XCTUnwrap(raw.range(of:marker)).upperBound
            let payload=raw.subdata(in:start..<(start+7476))
            XCTAssertEqual(Self.hash(payload),"bd8bbb2ab0aca3ec308e2347ba232756299df6769df807a71b4cfa358235cef2")
            let facts=try LDUPdfNativeStage.inspect(source,password:nil),id="90F66FCE-DE3E-486B-9D60-776032EC509F",bounds:[NSNumber]=[36,76,188,104]
            let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:"Ink",bounds:bounds,safePoint:{true})
            let result=try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:raw,observation:observed,page:1,annotationID:id,subtype:"Ink",bounds:bounds,safePoint:{true})
            add(Self.attachment(result,name:"T042-one-font-imported"));try Self.assertPreserved(source,result)
            XCTAssertNotNil(result.range(of:payload))
        }
    }

    nonisolated func testMeasuredStickerAllowsOnlyIdenticalUnusedBooleanAndUIDEncodings() throws {
        try NativeExecutionLane.queue.sync {
            let source=CapturedSDKProfileFixture.source,raw=MeasuredGateFixture.sticker
            let facts=try LDUPdfNativeStage.inspect(source,password:nil)
            let id="56DCFC1E-78E0-40BA-BB85-C9B8507210DB",bounds:[NSNumber]=[60,160,132,232]
            func apply(_ bytes:Data)throws->Data {
                let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:bytes,page:1,annotationID:id,subtype:"Stamp",bounds:bounds,safePoint:{true})
                return try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observation,page:1,annotationID:id,subtype:"Stamp",bounds:bounds,safePoint:{true})
            }
            add(Self.attachment(source,name:"T042-unused-primitive-source"));add(Self.attachment(raw,name:"T042-unused-primitive-raw"))
            let result=try apply(raw);add(Self.attachment(result,name:"T042-unused-primitive-imported"))
            try Self.assertPreserved(source,result)
            for mode in ["integer","string","container","unknownUID","UIDwidth","extent","overlap"] {
                let changed=try MeasuredGateFixture.unusedStickerObjectLoss(mode)
                add(Self.attachment(changed,name:"T042-unused-primitive-"+mode))
                XCTAssertNoThrow(try LDUPdfNativeStage.observeSDKReview(source,candidate:changed,page:1,annotationID:id,subtype:"Stamp",bounds:bounds,safePoint:{true}))
                XCTAssertThrowsError(try apply(changed),mode)
            }
        }
    }

    nonisolated func testPlacedSignatureAndPinnedImageRejectAPOnlyGeometryFontImageClippingAndBlankLoss() throws {
        let bundled=try Self.bundled(),catalog=try ReviewAssetCatalog.decode(manifest:bundled.manifest,license:bundled.license)
        try NativeExecutionLane.queue.sync {
            for family in ["typed","drawn","image"] {
                let f=try Fixture(),id=UUID(),box=PDFRect(x:40,y:150,width:200,height:70)
                let mark:ReviewVisualMark = family == "typed" ? .typed(text:"Ada",fontName:"Helvetica"):
                    .drawn(strokes:[[.init(x:1000,y:2000),.init(x:1100,y:2050),.init(x:1200,y:2000)]])
                let entry=catalog.entries[0],asset=try catalog.select(id:entry.id,kind:entry.kind,bytes:bundled.images[0])
                let result=try f.run(family == "image" ? .placeAsset(pageID:f.pages[1],annotationID:id,bounds:box,kind:entry.kind,bundledAssetID:entry.id):
                    .placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:box,mark:mark),asset:family == "image" ? asset:nil)
                let expected=try Self.savedAnnotation(result.bytes,page:1)
                let pngSource=try XCTUnwrap(CGImageSourceCreateWithData(bundled.images[0] as CFData,nil)),image=try XCTUnwrap(CGImageSourceCreateImageAtIndex(pngSource,0,nil))
                func verify(_ bytes:Data)throws {
                    if family == "image" {try ReviewStageVerifier.assetAppearance(bytes,page:1,id:id,bounds:expected.bounds,image:image,safePoint:{})}
                    else if family == "typed" {try ReviewStageVerifier.typedAppearance(bytes,page:1,index:0,id:id,bounds:expected.bounds,text:"Ada",fontName:"Helvetica",fontSize:try XCTUnwrap(expected.font).pointSize,safePoint:{})}
                    else {try ReviewStageVerifier.inkAppearance(bytes,page:1,index:0,bounds:expected.bounds,strokes:try VisualSignatureValue(mark:mark).placedStrokes(in:box),color:.init(red:0,green:0,blue:0,alpha:1),width:1,opacity:1,safePoint:{})}
                }
                try verify(result.bytes)
                for mode in ["geometry","clipping","blank",family == "typed" ? "font":"image"] {
                    let changed=try ReviewFixture.mutate(result.bytes){syntax,objects,_ in
                        func key(_ s:String)->Data{Data(s.utf8)}
                        let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1]),a=try syntax.dictionary(try XCTUnwrap(items.last)),ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                        guard case .reference(let ref)?=ap[key("N")],case .stream(var d,let encoded)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                        let original=try syntax.decodedStream(encoded,dictionary:d)
                        let program:Data
                        if mode == "blank" {program=Data("q Q\n".utf8);d[key("Resources")] = .dictionary([:])}
                        else if mode == "font" {
                            program=Data("q 0 g BT /WrongFont 24 Tf 2 20 Td (Ada) Tj ET Q\n".utf8)
                            d[key("Resources")] = .dictionary([key("Font"):.dictionary([key("WrongFont"):.dictionary([key("Type"):.name(key("Font")),key("Subtype"):.name(key("Type1")),key("BaseFont"):.name(key("Courier"))])])])
                        } else if mode == "image" {program=Data("q 0 0 1 rg 0 0 200 70 re f Q\n".utf8);d[key("Resources")] = .dictionary([:])}
                        else {program=Data((mode == "geometry" ? "q 0.5 0 0 0.5 0 0 cm\n":"q 0 0 1 1 re W n\n").utf8)+original+Data("\nQ\n".utf8)}
                        d[key("Length")] = .number(String(program.count));d.removeValue(forKey:key("Filter"));d.removeValue(forKey:key("DecodeParms"));objects[ref] = .stream(d,program)
                    }
                    add(Self.attachment(changed,name:"T042-AP-only-"+family+"-"+mode))
                    let before=try T035PDFSyntax(result.bytes),after=try T035PDFSyntax(changed)
                    let p=try before.pageReferences(),q=try after.pageReferences(),a=try before.annotations(page:p[1]),b=try after.annotations(page:q[1])
                    XCTAssertEqual(try before.dictionary(a[0]),try after.dictionary(b[0]))
                    XCTAssertNoThrow(try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{}))
                    XCTAssertThrowsError(try verify(changed),family+"/"+mode)
                }
            }
        }
    }

    nonisolated func testMeasuredSelectedFontFile2ImportsExactPayloadAndPreservesOriginalGraph() throws {
        try NativeExecutionLane.queue.sync {
            for (raw, identity, subtype, bounds, length) in [
                (CapturedSDKProfileFixture.measurement, "90F66FCE-DE3E-486B-9D60-776032EC509F", "Ink", [36,76,188,104], 7476),
                (CapturedSDKProfileFixture.typed, "C345A0CA-F077-4E1D-A2CE-1329AF6FAA50", "FreeText", [40,150,240,220], 7284)
            ] {
                let source = CapturedSDKProfileFixture.source
                XCTAssertEqual(Self.hash(source),"f8ca2d82eeb969913c293b1e468613d12098b19df4c2323e9aeefbc2040047f2")
                XCTAssertEqual(Self.hash(raw),subtype == "Ink" ? "1722d12fef238be820c92dc640d4cf4a978b401ed7d0451b0ed511691bc7ab75":
                    "aa96f870b6a3d4472b69fcc7d7135c6533fa1801f547520af6c36926a7a94a56")
                add(Self.attachment(source, name: "T042-measured-profile-source"))
                add(Self.attachment(raw, name: "T042-measured-profile-raw"))
                let facts = try LDUPdfNativeStage.inspect(source, password: nil)
                let rectangle = bounds.map { NSNumber(value: $0) }
                func apply(_ candidate: Data) throws -> Data {
                    let observed = try LDUPdfNativeStage.observeSDKReview(source, candidate: candidate, page: 1,
                        annotationID: identity, subtype: subtype, bounds: rectangle, safePoint: { true })
                    return try LDUPdfNativeStage.applySDKReview(source, expectedFacts: facts, candidate: candidate,
                        observation: observed, page: 1, annotationID: identity, subtype: subtype, bounds: rectangle, safePoint: { true })
                }
                let result = try apply(raw)
                add(Self.attachment(result, name: "T042-measured-profile-imported"))
                try Self.assertPreserved(source, result)
                let syntax = try T035PDFSyntax(result), pages = try syntax.pageReferences()
                let annotations = try syntax.annotations(page: pages[1])
                let annotation = try syntax.dictionary(try XCTUnwrap(annotations.last))
                XCTAssertNil(annotation[Data("AAPL:AKExtras".utf8)])
                // The exact measured font program must occur unchanged in the
                // destination. Its delimiter is addressed by Length1, not scanned.
                let marker = Data("<< /Length1 \(length) >> \nstream\n".utf8)
                let start = try XCTUnwrap(raw.range(of: marker)).upperBound
                let payload = raw.subdata(in: start..<(start + length))
                let ap=try syntax.dictionary(try XCTUnwrap(annotation[Data("AP".utf8)]))
                guard case .stream(let apDictionary,_)=try syntax.resolve(try XCTUnwrap(ap[Data("N".utf8)])) else {throw OperationError(code:.verificationFailed)}
                let resources=try syntax.dictionary(try XCTUnwrap(apDictionary[Data("Resources".utf8)]))
                let fonts=try syntax.dictionary(try XCTUnwrap(resources[Data("Font".utf8)]))
                let font=try syntax.dictionary(try XCTUnwrap(fonts[Data("TT1".utf8)]))
                let descriptor=try syntax.dictionary(try XCTUnwrap(font[Data("FontDescriptor".utf8)]))
                guard case .stream(let fontDictionary,let fontBytes)=try syntax.resolve(try XCTUnwrap(descriptor[Data("FontFile2".utf8)])) else {throw OperationError(code:.verificationFailed)}
                XCTAssertEqual(fontDictionary[Data("Length1".utf8)],.number(String(length)))
                XCTAssertEqual(fontDictionary[Data("Length".utf8)],.number(String(length)))
                XCTAssertEqual(fontBytes,payload)
                for (old, new) in [("/Length1 \(length)", "/Length1 0000"),
                                   ("/Length1 \(length)", "/Length1 9999"),
                                   ("/Length1 \(length)", "/Length1 -001"),
                                   ("/Length1 \(length)", "/Length1 16 R"),
                                   ("/Length1 \(length)", "/Filter /Foo "),
                                   ("/Length1 \(length)", "/F (bad.pdf) "),
                                   ("/FontFile2", "/FontFile3")] {
                    let damaged = try T035Fixture.replacing(raw, old, new)
                    add(Self.attachment(damaged, name: "T042-measured-profile-loss"))
                    XCTAssertThrowsError(try apply(damaged))
                }
                for (old,new) in [(subtype == "Ink" ? "AKImageAnnotation":"AKTextBoxAnnotation",
                                   subtype == "Ink" ? "AKOtherAnnotation":"AKUnknownAnnotation"),
                                  ("rotationAngle","rotationOther"),
                                  ("Laurent Dubertrand","Unknown XXXXXXXXXX")] {
                    let damaged=try CapturedSDKProfileFixture.changingArchive(raw,old:old,new:new)
                    add(Self.attachment(damaged,name:"T042-measured-private-profile-loss"))
                    XCTAssertThrowsError(try apply(damaged))
                }
                // Change only the private duplicate Rect. The genuine standard
                // selected Rect must still pass closed native observation.
                let old=Data((subtype == "Ink" ? "[ 36 76 188 104 ]":"[ 40 150 240 220\n]").utf8)
                let new=Data((subtype == "Ink" ? "[ 37 76 189 104 ]":"[ 41 150 241 220\n]").utf8)
                var contradictory=raw
                let rectangleRange=try XCTUnwrap(contradictory.range(of:old,options:.backwards));contradictory.replaceSubrange(rectangleRange,with:new)
                XCTAssertNoThrow(try LDUPdfNativeStage.observeSDKReview(source,candidate:contradictory,page:1,annotationID:identity,subtype:subtype,bounds:rectangle,safePoint:{true}))
                XCTAssertThrowsError(try apply(contradictory))
            }
        }
    }

    nonisolated func testMeasuredSharedSelectedFontKeepsDestinationAliasesAndOriginalPageRoot() throws {
        try NativeExecutionLane.queue.sync {
            let source=CapturedSDKProfileFixture.source,raw=CapturedSDKProfileFixture.measurement
            add(Self.attachment(source,name:"T042-shared-font-source"))
            add(Self.attachment(raw,name:"T042-shared-font-captured-parent"))
            let candidate:Data
            do {candidate=try Native40GateFixture.sharedMeasuredFontCandidate()}
            catch {
                XCTContext.runActivity(named:"T042 shared font constructor UNREACHED alias proof") { activity in
                    let a=XCTAttachment(string:"sharedFontConstructorRefused; destinationAliasAssertions=UNREACHED")
                    a.lifetime = .keepAlways;activity.add(a)
                }
                throw error
            }
            // Capture before observation/import, even if earlier closure refuses.
            add(Self.attachment(candidate,name:"T042-shared-font-candidate-before-observation"))
            let identity="90F66FCE-DE3E-486B-9D60-776032EC509F",bounds:[NSNumber]=[36,76,188,104]
            let facts=try LDUPdfNativeStage.inspect(source,password:nil),result:Data
            do {
                let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:candidate,page:1,annotationID:identity,subtype:"Ink",bounds:bounds,safePoint:{true})
                result=try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:candidate,observation:observation,page:1,annotationID:identity,subtype:"Ink",bounds:bounds,safePoint:{true})
            } catch {
                XCTContext.runActivity(named:"T042 shared font import UNREACHED alias proof") { activity in
                    let a=XCTAttachment(string:"sharedFontObservationOrImportRefused; destinationAliasAssertions=UNREACHED; not calibrated")
                    a.lifetime = .keepAlways;activity.add(a)
                }
                throw error
            }
            add(Self.attachment(result,name:"T042-shared-font-actual-imported-stage"))
            try Self.assertPreserved(source,result)
            let original=try T035PDFSyntax(source),originalPages=try original.pageReferences()
            let syntax=try T035PDFSyntax(result),pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
            func key(_ s:String)->Data {Data(s.utf8)}
            guard case .reference(let root)=try XCTUnwrap(items.last) else {throw OperationError(code:.verificationFailed)}
            let annotation=try syntax.dictionary(.reference(root))
            XCTAssertEqual(pages.count,originalPages.count)
            XCTAssertEqual(annotation[key("P")],.reference(pages[1]))
            let originalPage=try original.dictionary(.reference(originalPages[1])),owningPage=try syntax.dictionary(.reference(pages[1]))
            XCTAssertEqual(owningPage[key("T035Canary")],originalPage[key("T035Canary")])
            XCTAssertEqual(owningPage[key("Type")],.name(key("Page")))
            XCTAssertNotEqual(root,pages[1]);XCTAssertNil(annotation[key("AAPL:AKExtras")])
            let apValue=try XCTUnwrap(annotation[key("AP")]),ap=try syntax.dictionary(apValue)
            guard case .reference(let normal)?=ap[key("N")],case .stream(let apDictionary,let encoded)=try syntax.object(normal) else {throw OperationError(code:.verificationFailed)}
            XCTAssertNotEqual(root,normal)
            let resourceValue=try XCTUnwrap(apDictionary[key("Resources")]),resources=try syntax.dictionary(resourceValue)
            for container in [apValue,resourceValue] {if case .reference(let ref)=container {XCTAssertNotEqual(root,ref)}}
            let fontResources=try XCTUnwrap(resources[key("Font")])
            if case .reference(let ref)=fontResources {XCTAssertNotEqual(root,ref)}
            let fonts=try syntax.dictionary(fontResources)
            XCTAssertEqual(Set(fonts.keys),Set([key("TT1"),key("TT2")]))
            guard case .reference(let shared)=try XCTUnwrap(fonts[key("TT1")]) else {throw OperationError(code:.verificationFailed)}
            for name in fonts.keys {XCTAssertEqual(fonts[name],.reference(shared))}
            XCTAssertNotEqual(root,shared);XCTAssertNotEqual(normal,shared)
            let font=try syntax.dictionary(.reference(shared))
            guard case .reference(let descriptor)=try XCTUnwrap(font[key("FontDescriptor")]) else {throw OperationError(code:.verificationFailed)}
            XCTAssertNotEqual(root,descriptor);XCTAssertNotEqual(shared,descriptor)
            let description=try syntax.dictionary(.reference(descriptor))
            guard case .reference(let file)=try XCTUnwrap(description[key("FontFile2")]),case .stream(let dictionary,let payload)=try syntax.object(file) else {throw OperationError(code:.verificationFailed)}
            XCTAssertNotEqual(root,file);XCTAssertNotEqual(descriptor,file)
            XCTAssertEqual(dictionary[key("Length")],.number("7476"));XCTAssertEqual(dictionary[key("Length1")],.number("7476"))
            let marker=Data("<< /Length1 7476 >> \nstream\n".utf8),start=try XCTUnwrap(raw.range(of:marker)).upperBound
            XCTAssertEqual(payload,raw.subdata(in:start..<(start+7476)))
            XCTAssertEqual(Self.hash(payload),"bd8bbb2ab0aca3ec308e2347ba232756299df6769df807a71b4cfa358235cef2")
            let program=try syntax.decodedStream(encoded,dictionary:apDictionary)
            XCTAssertNotNil(program.range(of:Data("/TT1 1 Tf (2) Tj /TT2 1 Tf [".utf8)))
            let fontMarker=Data("<< /Length1 7476 >> \nstream\n".utf8)
            let candidateStart=try XCTUnwrap(candidate.range(of:fontMarker)).upperBound
            XCTAssertEqual(candidate.subdata(in:candidateStart..<(candidateStart+7476)),payload)
            // This positive qualifies a real sharing shape when executed; it
            // does not adversarially execute every internal root-map refusal.
        }
    }

    nonisolated func testCatalogUsesOnlyPinnedLicensedBytesAndClosedLocalBasenames() throws {
        let input = try Self.bundled()
        let catalog = try ReviewAssetCatalog.decode(manifest: input.manifest, license: input.license)
        XCTAssertEqual(catalog.entries.map(\.id), ["review.sticker.smile", "review.stamp.check"])
        XCTAssertEqual(catalog.entries.map(\.label), ["Smile Sticker", "Check Mark Stamp"])
        XCTAssertEqual(catalog.entries.map(\.file), ["sticker-smile.png", "stamp-check.png"])
        XCTAssertEqual(input.images.map { Self.hash($0) }, [
            "c7a2c052f383509ac9ec9da7f34cccc4c1d35040799426588c54a0d83cd9628f",
            "e3cc2f7251c41ff1f4b2e07a3ccd074d21288160fbd9893f0f0e4fc62d2c63c5"])
        for (entry, bytes) in zip(catalog.entries, input.images) {
            let selected = try catalog.select(id: entry.id, kind: entry.kind, bytes: bytes)
            XCTAssertEqual(selected.bytes, bytes)
            XCTAssertThrowsError(try catalog.select(id: entry.id, kind: entry.kind, bytes: Data()))
            var damaged = bytes; damaged[damaged.count - 1] ^= 1
            XCTAssertThrowsError(try catalog.select(id: entry.id, kind: entry.kind, bytes: damaged))
        }
        XCTAssertThrowsError(try catalog.select(id: "review.sticker.smile", kind: .stamp, bytes: input.images[0]))
        for id in ["review.sticker.unknown", "review.stamp.approved", "../sticker-smile.png", "https://example.org/a"] {
            XCTAssertThrowsError(try catalog.select(id: id, kind: .sticker, bytes: input.images[0]))
        }
        var license = input.license; license[0] ^= 1
        XCTAssertThrowsError(try ReviewAssetCatalog.decode(manifest: input.manifest, license: license))
    }

    nonisolated func testCatalogRejectsNullUnknownCountDimensionHashPathAndSourceChanges() throws {
        let input = try Self.bundled()
        let baseline = try XCTUnwrap(JSONSerialization.jsonObject(with: input.manifest) as? [String: Any])
        func refuse(_ object: [String: Any]) throws {
            XCTAssertThrowsError(try ReviewAssetCatalog.decode(
                manifest: JSONSerialization.data(withJSONObject: object), license: input.license))
        }
        for key in baseline.keys {
            var object = baseline; object[key] = NSNull(); try refuse(object)
        }
        var object = baseline; object["networkURL"] = "https://example.org/a"; try refuse(object)
        object = baseline; object["assets"] = []; try refuse(object)
        let assets = try XCTUnwrap(baseline["assets"] as? [[String: Any]])
        object = baseline; object["assets"] = assets + assets; try refuse(object)
        for key in assets[0].keys {
            var changed = assets; changed[0][key] = NSNull()
            object = baseline; object["assets"] = changed; try refuse(object)
        }
        for (key, value) in [("width", 71 as Any), ("height", 73 as Any), ("byteCount", 619 as Any),
                             ("sha256", String(repeating: "0", count: 64) as Any),
                             ("file", "../sticker-smile.png" as Any), ("file", "https://example.org/a" as Any),
                             ("id", "review.stamp.approved" as Any), ("mime", "image/jpeg" as Any),
                             ("unknown", true as Any)] {
            var changed = assets; changed[0][key] = value
            object = baseline; object["assets"] = changed; try refuse(object)
        }
        object = baseline; object["commit"] = String(repeating: "0", count: 40); try refuse(object)
        // A normal positive control follows all mutations, using the original bytes.
        XCTAssertEqual(try ReviewAssetCatalog.decode(manifest: input.manifest, license: input.license).entries.count, 2)
    }

    nonisolated func testReusableSignatureValueMapsIntrinsicStrokesWithUniformAspectFit() throws {
        let mark = ReviewVisualMark.drawn(strokes: [[.init(x: 1000, y: 2000), .init(x: 1100, y: 2050)]])
        let value = try VisualSignatureValue(mark: mark)
        let placement = PDFRect(x: 20, y: 30, width: 204, height: 104)
        let mapped = try value.placedStrokes(in: placement)
        XCTAssertEqual(mapped, [[.init(x: 22, y: 32), .init(x: 222, y: 132)]])
        XCTAssertEqual(value.mark, mark) // retain the editable intrinsic base
        XCTAssertEqual(try value.placedStrokes(in: placement), mapped)
        XCTAssertThrowsError(try value.placedStrokes(in: .init(x: 0, y: 0, width: 4, height: 20)))
        XCTAssertThrowsError(try VisualSignatureValue(mark: .drawn(strokes: [[.init(x: .nan, y: 0), .init(x: 1, y: 2)]])))
        let horizontal = try VisualSignatureValue(mark: .drawn(strokes: [[.init(x: 0, y: 0), .init(x: 100, y: 0)]]))
        XCTAssertTrue(try horizontal.placedStrokes(in: placement).flatMap { $0 }.allSatisfy { $0.x.isFinite && $0.y.isFinite })
    }

    nonisolated func testLengthAreaPerimeterSaveRealPathsVisibleUnitsAndPreserveOriginalGraph() throws {
        try NativeExecutionLane.queue.sync {
            for (kind, points, number, label) in [
                (ReviewMeasurementKind.length, [PDFPoint(x: 40, y: 80), .init(x: 184, y: 80)], 2.0, "2 in"),
                (.area, Self.polygon, 2.0, "2 in²"), (.perimeter, Self.polygon, 6.0, "6 in")
            ] {
                let f = try Fixture()
                let command = try ReviewCommand.measure(pageID: f.pages[1], annotationID: UUID(), kind: kind,
                    calibration: ReviewCalibration(unit: .inches, pointsPerUnit: 72), points: points)
                var raw = Data()
                defer { if !raw.isEmpty { add(Self.attachment(raw, name: "T042-raw-measurement-" + kind.rawValue)) } }
                let result = try f.run(command, capture: { raw = $0 })
                let output = try Self.savedAnnotation(result.bytes, page: 1)
                XCTAssertEqual(output.contents, label + " (72 pt/in)")
                XCTAssertEqual(try ReviewMeasurement(kind: kind, calibration: ReviewCalibration(unit: .inches, pointsPerUnit: 72), points: points).value, number)
                XCTAssertTrue(output.hasAppearanceStream)
                XCTAssertEqual(output.type, "Ink")
                try Self.assertPreserved(f.bytes, result.bytes)
                XCTAssertEqual(result.baseRevisionID, f.revision)
                XCTAssertEqual(result.affectedPageID, f.pages[1])
                XCTAssertNotEqual(try Self.inkPixels(result.bytes, page: 1), Data(repeating: 255, count: 256 * 256 * 4))
            }
        }
    }

    nonisolated func testTypedAndDrawnSignaturesSaveActualFontStrokesAppearanceAndNoCertificateField() throws {
        try NativeExecutionLane.queue.sync {
            for mark in [ReviewVisualMark.typed(text: "Ada e\u{301}", fontName: "Helvetica"),
                         .drawn(strokes: [[.init(x: 1000, y: 2000), .init(x: 1100, y: 2050), .init(x: 1200, y: 2000)]])] {
                let f = try Fixture(), bounds = PDFRect(x: 40, y: 150, width: 200, height: 70), id = UUID()
                var raw = Data()
                defer { if !raw.isEmpty { add(Self.attachment(raw, name: "T042-raw-visual-signature")) } }
                let output = try f.run(.placeVisualSignature(pageID: f.pages[1], annotationID: id, bounds: bounds, mark: mark), capture: { raw = $0 })
                XCTAssertEqual(output.signature?.mark, mark)
                let a = try Self.savedAnnotation(output.bytes, page: 1)
                XCTAssertEqual(a.bounds, CGRect(x: 40, y: 150, width: 200, height: 70))
                XCTAssertTrue(a.hasAppearanceStream)
                let pixels = try Self.inkPixels(output.bytes, page: 1)
                XCTAssertNotEqual(pixels, Data(repeating: 255, count: pixels.count))
                if case .typed(let text, let font) = mark {
                    XCTAssertEqual(a.type, "FreeText"); XCTAssertEqual(a.contents?.utf8.map { $0 }, text.utf8.map { $0 })
                    XCTAssertEqual(a.font?.fontName, font)
                } else { XCTAssertEqual(a.type, "Ink"); XCTAssertFalse(try XCTUnwrap(a.paths).isEmpty) }
                let cg = try Self.cg(output.bytes)
                var form: CGPDFDictionaryRef?
                XCTAssertFalse(CGPDFDictionaryGetDictionary(try XCTUnwrap(cg.catalog), "AcroForm", &form))
                try Self.assertPreserved(f.bytes, output.bytes)
            }
        }
    }

    nonisolated func testExactStaticPNGAnnotationsSurviveSavedAppearanceAndRequestedPlacement() throws {
        let bundle = try Self.bundled()
        let catalog = try ReviewAssetCatalog.decode(manifest: bundle.manifest, license: bundle.license)
        try NativeExecutionLane.queue.sync {
            for (entry, bytes) in zip(catalog.entries, bundle.images) {
                let f = try Fixture(), selected = try catalog.select(id: entry.id, kind: entry.kind, bytes: bytes)
                var raw = Data()
                defer { if !raw.isEmpty { add(Self.attachment(raw, name: "T042-raw-" + entry.id)) } }
                let result = try f.run(.placeAsset(pageID: f.pages[1], annotationID: UUID(),
                    bounds: .init(x: 60, y: 160, width: 72, height: 72), kind: entry.kind, bundledAssetID: entry.id), asset: selected, capture: { raw = $0 })
                let a = try Self.savedAnnotation(result.bytes, page: 1)
                XCTAssertEqual(a.type, "Stamp"); XCTAssertTrue(a.hasAppearanceStream)
                XCTAssertEqual(a.bounds, CGRect(x: 60, y: 160, width: 72, height: 72))
                XCTAssertEqual(result.assetSHA256, Self.hash(bytes))
                try Self.assertPreserved(f.bytes, result.bytes)
                let pixels = try Self.inkPixels(result.bytes, page: 1)
                let expected = try Self.referenceImagePixels(bytes)
                XCTAssertEqual(pixels, expected)
                XCTAssertNotEqual(expected, Data(repeating: 255, count: expected.count))
                XCTAssertNotEqual(expected, try Self.referenceImagePixels(bytes, shifted: true))
                XCTAssertNotEqual(expected, try Self.referenceImagePixels(bytes, wrongColor: true))
            }
        }
    }

    nonisolated func testStalePagePermissionGeometryMissingAssetAndCancellationRefuseBeforeCandidate() throws {
        try NativeExecutionLane.queue.sync {
            let f = try Fixture(), mark = ReviewVisualMark.typed(text: "Ada", fontName: "Helvetica")
            let good = ReviewCommand.placeVisualSignature(pageID: f.pages[1], annotationID: UUID(),
                bounds: .init(x: 40, y: 150, width: 200, height: 70), mark: mark)
            // Positive goes to the genuine SDK; the independent fidelity gate
            // may reject it. Capture still proves serialization was reached.
            var captured = Data()
            do { _ = try f.run(good, capture: { captured = $0 }) }
            catch let error as OperationError { XCTAssertEqual(error.code, .fidelityRequiresReview) }
            XCTAssertFalse(captured.isEmpty)
            var captures = 0
            let absent = ReviewCommand.placeAsset(pageID: f.pages[1], annotationID: UUID(),
                bounds: .init(x: 60, y: 160, width: 72, height: 72), kind: .sticker, bundledAssetID: "review.sticker.smile")
            for command in [absent,
                .placeVisualSignature(pageID: PageID(rawValue: UUID()), annotationID: UUID(), bounds: .init(x: 40, y: 150, width: 200, height: 70), mark: mark),
                .placeVisualSignature(pageID: f.pages[1], annotationID: UUID(), bounds: .init(x: 290, y: 150, width: 200, height: 70), mark: mark)] {
                XCTAssertThrowsError(try f.run(command, capture: { _ in captures += 1 }))
            }
            XCTAssertThrowsError(try f.run(good, context: f.context(revision: RevisionID(rawValue: UUID())), capture: { _ in captures += 1 }))
            XCTAssertThrowsError(try f.run(good, context: f.context(annotate: false), capture: { _ in captures += 1 }))
            XCTAssertThrowsError(try f.run(good, safePoint: { throw OperationError(code: .cancelled) }, capture: { _ in captures += 1 }))
            XCTAssertEqual(captures, 0)
        }
    }

    nonisolated func testSelectedAttachmentBoundsAndIdentityCannotBeSilentlyLostByExistingRoute() throws {
        try NativeExecutionLane.queue.sync {
            let f = try Fixture(), name = "Re\u{301}sume\u{301} 日本語.bin"
            let resource = try SelectedAttachmentResource(descriptor: AttachmentDescriptor(resourceID: UUID(),
                fileName: name, declaredBytes: Int64(T035Fixture.payload.count)), bytes: T035Fixture.payload)
            let id = UUID()
            let command = ReviewCommand.addAttachment(pageID: f.pages[1], annotationID: id,
                bounds: .init(x: 80, y: 120, width: 24, height: 24), resourceID: resource.descriptor.resourceID, fileName: name)
            // Actual approved extension must retain both fields; the existing
            // content attachment API remains unchanged.
            let result = try f.run(command, resources: [resource])
            let a = try Self.savedAnnotation(result.bytes, page: 1)
            XCTAssertEqual(a.type, "FileAttachment")
            XCTAssertEqual(a.bounds, CGRect(x: 80, y: 120, width: 24, height: 24))
            XCTAssertEqual(a.value(forAnnotationKey:.name) as? String,id.uuidString)
            XCTAssertEqual(result.annotationID,id)
            let syntax = try T035PDFSyntax(result.bytes), pages = try syntax.pageReferences()
            let raw = try syntax.dictionary(try XCTUnwrap(try syntax.annotations(page: pages[1]).last))
            let fs = try syntax.dictionary(try XCTUnwrap(raw[Data("FS".utf8)]))
            let uf = try syntax.resolve(try XCTUnwrap(fs[Data("UF".utf8)]))
            var unicode = Data([0xfe, 0xff])
            for unit in name.utf16 { unicode.append(UInt8(unit >> 8)); unicode.append(UInt8(truncatingIfNeeded: unit)) }
            XCTAssertEqual(uf, .string(unicode))
            XCTAssertEqual(try syntax.resolve(try XCTUnwrap(fs[Data("F".utf8)])),.string(unicode))
            let ef = try syntax.dictionary(try XCTUnwrap(fs[Data("EF".utf8)]))
            guard case .stream(let dict, let payload) = try syntax.resolve(try XCTUnwrap(ef[Data("UF".utf8)])) else {
                throw OperationError(code: .verificationFailed)
            }
            XCTAssertEqual(try syntax.decodedStream(payload, dictionary: dict), resource.bytes)
            try Self.assertPreserved(f.bytes, result.bytes)
        }
    }

    nonisolated func testRawSDKCandidateIsAttachedBeforeOriginalBasedImport() throws {
        let raw: Data = try NativeExecutionLane.queue.sync {
            let f = try Fixture(), command = ReviewCommand.placeVisualSignature(pageID: f.pages[1], annotationID: UUID(),
                bounds: .init(x: 40, y: 150, width: 200, height: 70), mark: .typed(text: "Ada", fontName: "Helvetica"))
            var candidate = Data()
            let result = try f.run(command, capture: { candidate = $0 })
            try Self.assertPreserved(f.bytes,result.bytes)
            XCTAssertFalse(candidate.isEmpty)
            // No metadata normalization/conservation/writer is used on raw output.
            _ = try Self.savedAnnotation(candidate, page: 1)
            return candidate
        }
        let attachment = XCTAttachment(data: raw, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = "T042-actual-unmodified-PDFKit-signature-candidate"
        attachment.lifetime = .keepAlways; add(attachment)
    }

    nonisolated func testSavedAppearanceReadbackRejectsBlankColorUnitAndPlacementLosses() throws {
        try NativeExecutionLane.queue.sync {
            let f = try Fixture(), id = UUID()
            let command = try ReviewCommand.measure(pageID: f.pages[1], annotationID: id, kind: .length,
                calibration: ReviewCalibration(unit: .inches, pointsPerUnit: 72),
                points: [.init(x: 40, y: 80), .init(x: 184, y: 80)])
            var raw = Data()
            let result = try f.run(command, capture: { raw = $0 })
            XCTAssertFalse(raw.isEmpty)
            add(Self.attachment(raw,name:"T042-measurement-raw-strict-reader-evidence"))
            add(Self.attachment(result.bytes,name:"T042-measurement-actual-stage-positive"))
            let baseline = try XCTUnwrap(PDFDocument(data: result.bytes))
            let expected = try XCTUnwrap(baseline.page(at: 1)?.annotations.last)
            let expectedLabel = try XCTUnwrap(expected.contents)
            defer { withExtendedLifetime(baseline) {} }
            // Raw SDK FontFile2 lacks Length: the general strict reader must
            // still refuse it. Only the ACTUAL returned stage is the positive.
            XCTAssertThrowsError(try ReviewStageVerifier.savedPixels(raw,page:1,id:id,safePoint:{})) { error in
                XCTAssertEqual((error as? OperationError)?.code,.unsupportedContent)
            }
            let measurement = try ReviewMeasurement(kind: .length,
                calibration: ReviewCalibration(unit: .inches, pointsPerUnit: 72),
                points: [.init(x: 40, y: 80), .init(x: 184, y: 80)])
            // Match the production semantic/visible-label/appearance chain.
            func verifyMeasurement(_ bytes: Data) throws {
                try ReviewAssetService.verifySaved(bytes, pageIndex: 1, index: 0, expected: expected,
                    annotationID: id, visibleText: expectedLabel, safePoint: {})
                try ReviewStageVerifier.measurementAppearance(bytes, page: 1, id: id, bounds: expected.bounds,
                    measurement: measurement, label: expectedLabel, safePoint: {})
            }
            try verifyMeasurement(result.bytes)
            try Self.assertPreserved(f.bytes,result.bytes)
            for loss in ["blank", "color", "unit", "placement", "stroke"] {
                let changed=try ReviewFixture.mutate(result.bytes){syntax,objects,_ in
                    func key(_ s:String)->Data {Data(s.utf8)}
                    let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
                    guard case .reference(let selected)=try XCTUnwrap(items.last) else {throw OperationError(code:.verificationFailed)}
                    var annotation=try syntax.dictionary(.reference(selected))
                    if loss == "unit" {annotation[key("Contents")] = .string(Data("2 ft (72 pt/in)".utf8));objects[selected] = .dictionary(annotation);return}
                    if loss == "placement" {
                        let rectangle=try syntax.array(try XCTUnwrap(annotation[key("Rect")]))
                        var shifted=rectangle
                        for i in [0,2] {guard case .number(let text)=rectangle[i],let n=Double(text) else {throw OperationError(code:.verificationFailed)};shifted[i] = .number(String(n+20))}
                        annotation[key("Rect")] = .array(shifted);objects[selected] = .dictionary(annotation);return
                    }
                    // Mutate the actual selected stage AP, preserving all
                    // original metadata/IDs and the annotation's semantic keys.
                    let ap=try syntax.dictionary(try XCTUnwrap(annotation[key("AP")]))
                    guard case .reference(let normal)?=ap[key("N")],case .stream(var dictionary,let encoded)=try syntax.object(normal) else {throw OperationError(code:.verificationFailed)}
                    let original=try syntax.decodedStream(encoded,dictionary:dictionary)
                    var program=Data("q Q\n".utf8)
                    if loss == "color" {
                        program=original
                        // Captured explicit-sRGB stage: retain both USED CS1
                        // selections and every resource, changing RGB only.
                        // The second measured assignment spans one newline.
                        for (old,new) in [("/CS1 CS 0 0 0 SC","/CS1 CS 0 0 1 SC"),("/CS1 cs 0\n0 0 sc","/CS1 cs 0\n0 1 sc")] {
                            let range=try XCTUnwrap(program.range(of:Data(old.utf8)))
                            XCTAssertNil(program.range(of:Data(old.utf8),in:range.upperBound..<program.endIndex))
                            program.replaceSubrange(range,with:Data(new.utf8))
                        }
                    } else if loss == "stroke" {
                        program=original
                        let range=try XCTUnwrap(program.range(of:Data("4 4 m 148 4 l S".utf8)))
                        program.replaceSubrange(range,with:Data("n".utf8))
                        annotation[key("InkList")] = .array([]);objects[selected] = .dictionary(annotation)
                    }
                    dictionary[key("Length")] = .number(String(program.count));dictionary.removeValue(forKey:key("Filter"));dictionary.removeValue(forKey:key("DecodeParms"));objects[normal] = .stream(dictionary,program)
                }
                add(Self.attachment(changed,name:"T042-actual-stage-loss-"+loss))
                XCTAssertNotEqual(changed, result.bytes)
                try Self.assertPreserved(f.bytes,changed)
                if loss == "color" {
                    let before=try T035PDFSyntax(result.bytes),after=try T035PDFSyntax(changed)
                    let p=try before.pageReferences(),q=try after.pageReferences()
                    XCTAssertEqual(try before.dictionary(before.annotations(page:p[1])[0]),try after.dictionary(after.annotations(page:q[1])[0]))
                    // Consumer must accept used resources before the separate
                    // color detector refuses the changed actual pixels.
                    _ = try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{})
                    XCTAssertThrowsError(try ReviewStageVerifier.visibleText(changed,page:1,index:0,expected:expectedLabel,safePoint:{}))
                }
                XCTAssertThrowsError(try verifyMeasurement(changed), loss)
            }
            try verifyMeasurement(result.bytes)
        }
    }

    nonisolated func testOriginalInfoAbsencePrivateKeysAndIDsRemainRequiredSDKGates() throws {
        try NativeExecutionLane.queue.sync {
            for hasInfo in [false, true] {
                for id in [nil, "[<0011223344556677> <8899AABBCCDDEEFF>]"] as [String?] {
                    var bytes = T035Fixture.pdf(trailerID: id)
                    if !hasInfo { bytes = try T035Fixture.replacing(bytes, "/Info 8 0 R", "           ") }
                    let f = try Fixture(bytes: bytes)
                    var raw = Data()
                    defer { if !raw.isEmpty { add(Self.attachment(raw, name: "T042-raw-Info-ID-profile")) } }
                    let output = try f.run(.placeVisualSignature(pageID: f.pages[1], annotationID: UUID(),
                        bounds: .init(x: 40, y: 150, width: 200, height: 70), mark: .typed(text: "Ada", fontName: "Helvetica")), capture: { raw = $0 })
                    try Self.assertPreserved(bytes, output.bytes)
                    let before = try T035PDFSyntax(bytes), after = try T035PDFSyntax(output.bytes)
                    XCTAssertEqual(before.trailer[Data("ID".utf8)], after.trailer[Data("ID".utf8)])
                    XCTAssertEqual(before.trailer[Data("Info".utf8)] == nil, after.trailer[Data("Info".utf8)] == nil)
                    let recompressed = try T035Fixture.recompressUntouchedStream(output.bytes)
                    XCTAssertThrowsError(try Self.assertPreserved(bytes, recompressed))
                    for (old, new) in [("catalog-retained", "catalog-damaged!"), ("info-retained", "info-damaged!"),
                                       ("unrelated-note", "unrelated-xxxx")] where hasInfo || old != "info-retained" {
                        let damaged = try T035Fixture.replacing(output.bytes, old, new)
                        XCTAssertThrowsError(try Self.assertPreserved(bytes, damaged))
                    }
                }
            }
        }
    }

    nonisolated func testCancellationAfterActualSerializationReturnsNoProvisionalEdit() throws {
        try NativeExecutionLane.queue.sync {
            let f = try Fixture(); var cancelled = false; var raw = Data()
            let command = ReviewCommand.placeVisualSignature(pageID: f.pages[1], annotationID: UUID(),
                bounds: .init(x: 40, y: 150, width: 200, height: 70), mark: .typed(text: "Ada", fontName: "Helvetica"))
            XCTAssertThrowsError(try f.run(command, safePoint: {
                if cancelled { throw OperationError(code: .cancelled) }
            }, capture: { raw = $0; cancelled = true })) {
                XCTAssertEqual(($0 as? OperationError)?.code, .cancelled)
            }
            XCTAssertFalse(raw.isEmpty)
        }
    }

    nonisolated func testSavedAPOnlyWrongGlyphColorAndBlankRefuseWithUnchangedContents() throws {
        try NativeExecutionLane.queue.sync {
            for measure in [false,true] {
                let f=try Fixture(),id=UUID(),label=measure ? "2 in (72 pt/in)":"Ada"
                let command:ReviewCommand
                if measure {command = .measure(pageID:f.pages[1],annotationID:id,kind:.length,calibration:try .init(unit:.inches,pointsPerUnit:72),points:[.init(x:40,y:80),.init(x:184,y:80)])}
                else {command = .placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:.init(x:40,y:150,width:200,height:70),mark:.typed(text:"Ada",fontName:"Helvetica"))}
                let result=try f.run(command)
                try ReviewStageVerifier.visibleText(result.bytes,page:1,index:0,expected:label,safePoint:{})
                for mode in ["glyph","color","blank"] {
                    let changed=try ReviewFixture.mutate(result.bytes) { syntax,objects,_ in
                        func key(_ s:String)->Data{Data(s.utf8)}
                        let pages=try syntax.pageReferences(),annotations=try syntax.annotations(page:pages[1]),a=try syntax.dictionary(try XCTUnwrap(annotations.last)),ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                        guard case .reference(let ref)?=ap[key("N")],case .stream(var dictionary,_)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                        let text=(mode=="glyph" ? "Bob":label).replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"(",with:"\\(").replacingOccurrences(of:")",with:"\\)")
                        let bytes=Data((mode=="blank" ? "q Q\n":"q \(mode=="color" ? "0 0 1":"0 0 0") rg BT /Q3Proof 12 Tf 3 12 Td (\(text)) Tj ET Q\n").utf8)
                        dictionary[key("Length")] = .number(String(bytes.count));dictionary.removeValue(forKey:key("Filter"));dictionary.removeValue(forKey:key("DecodeParms"))
                        dictionary[key("Resources")] = .dictionary([key("Font"):.dictionary([key("Q3Proof"):.dictionary([key("Type"):.name(key("Font")),key("Subtype"):.name(key("Type1")),key("BaseFont"):.name(key("Helvetica"))])])])
                        objects[ref] = .stream(dictionary,bytes)
                    }
                    add(Self.attachment(changed,name:"T042-AP-only-"+mode))
                    let before=try T035PDFSyntax(result.bytes),after=try T035PDFSyntax(changed)
                    let p=try before.pageReferences(),q=try after.pageReferences(),a=try before.annotations(page:p[1]),b=try after.annotations(page:q[1])
                    XCTAssertEqual(try before.dictionary(a[0])[Data("Contents".utf8)],try after.dictionary(b[0])[Data("Contents".utf8)])
                    XCTAssertThrowsError(try ReviewStageVerifier.visibleText(changed,page:1,index:0,expected:label,safePoint:{}),mode)
                }
            }
        }
    }
    nonisolated func testMeasurementSavedAPMissingGeometryCannotPassVisibleLabelAlone() throws {
        try NativeExecutionLane.queue.sync {
            let f=try Fixture(),id=UUID(),measurement=try ReviewMeasurement(kind:.length,calibration:.init(unit:.inches,pointsPerUnit:72),points:[.init(x:40,y:80),.init(x:184,y:80)])
            let result=try f.run(.measure(pageID:f.pages[1],annotationID:id,kind:measurement.kind,calibration:measurement.calibration,points:measurement.points))
            let document=try XCTUnwrap(PDFDocument(data:result.bytes)),a=try XCTUnwrap(document.page(at:1)?.annotations.last),label=try XCTUnwrap(a.contents)
            try ReviewStageVerifier.measurementAppearance(result.bytes,page:1,id:id,bounds:a.bounds,measurement:measurement,label:label,safePoint:{})
            let changed=try ReviewFixture.mutate(result.bytes) { syntax,objects,_ in
                func key(_ s:String)->Data{Data(s.utf8)}
                let p=try syntax.pageReferences(),values=try syntax.annotations(page:p[1]),d=try syntax.dictionary(values[0]),ap=try syntax.dictionary(try XCTUnwrap(d[key("AP")]))
                guard case .reference(let ref)?=ap[key("N")],case .stream(var sd,_)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                let bytes=Data("q 0 g BT /Q3Proof 10 Tf 2 14 Td (2 in \\(72 pt/in\\)) Tj ET Q\n".utf8)
                sd[key("Length")] = .number(String(bytes.count));sd.removeValue(forKey:key("Filter"));sd.removeValue(forKey:key("DecodeParms"));sd[key("Resources")] = .dictionary([key("Font"):.dictionary([key("Q3Proof"):.dictionary([key("Type"):.name(key("Font")),key("Subtype"):.name(key("Type1")),key("BaseFont"):.name(key("Helvetica"))])])]);objects[ref] = .stream(sd,bytes)
            }
            add(Self.attachment(changed,name:"T042-AP-label-without-measurement-path"))
            XCTAssertThrowsError(try ReviewStageVerifier.measurementAppearance(changed,page:1,id:id,bounds:a.bounds,measurement:measurement,label:label,safePoint:{}))
        }
    }
    nonisolated private static let polygon: [PDFPoint] = [.init(x: 40, y: 80), .init(x: 184, y: 80), .init(x: 184, y: 152), .init(x: 40, y: 152)]
    nonisolated private static func attachment(_ bytes: Data, name: String) -> XCTAttachment {
        let result = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
        result.name = name + "-sha256-" + hash(bytes); result.lifetime = .keepAlways; return result
    }
    nonisolated private static func referenceImagePixels(_ bytes: Data, shifted: Bool = false, wrongColor: Bool = false) throws -> Data {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixels = Data(count: 256 * 256 * 4)
        try pixels.withUnsafeMutableBytes { storage in
            let c = try XCTUnwrap(CGContext(data: storage.baseAddress, width: 256, height: 256, bitsPerComponent: 8,
                bytesPerRow: 1024, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            c.scaleBy(x: 256 / 300, y: 256 / 400); c.interpolationQuality = .high
            let bounds = CGRect(x: shifted ? 80 : 60, y: 160, width: 72, height: 72)
            if wrongColor { c.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1)); c.fill(bounds) }
            else { c.draw(image, in: bounds) }
        }
        return pixels
    }
    nonisolated private static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    nonisolated private static func bundled() throws -> (manifest: Data, license: Data, images: [Data]) {
        let bundle = Bundle(for: ReviewAssetServiceTests.self)
        func read(_ name: String, _ ext: String) throws -> Data {
            try Data(contentsOf: XCTUnwrap(bundle.url(forResource: name, withExtension: ext, subdirectory: "ReviewAssets")))
        }
        return (try read("manifest", "json"), try read("LICENSE-GRAPHICS", "txt"),
                [try read("sticker-smile", "png"), try read("stamp-check", "png")])
    }
    nonisolated private static func cg(_ bytes: Data) throws -> CGPDFDocument {
        try XCTUnwrap(CGPDFDocument(XCTUnwrap(CGDataProvider(data: bytes as CFData))))
    }
    nonisolated private static func savedAnnotation(_ bytes: Data, page: Int) throws -> PDFAnnotation {
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        let selected = try XCTUnwrap(document.page(at: page))
        XCTAssertEqual(document.page(at: 0)?.annotations.count, 2)
        XCTAssertEqual(selected.annotations.count, 1)
        return try XCTUnwrap(selected.annotations.last)
    }
    nonisolated private static func assertPreserved(_ before: Data, _ after: Data) throws {
        try T035Conservation.verify(source: before, candidate: after, pageIndex: 1, annotationIndex: 0, operation: .add)
    }
    nonisolated private static func inkPixels(_ bytes: Data, page: Int) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: bytes)), selected = try XCTUnwrap(document.page(at: page))
        let annotation = try XCTUnwrap(selected.annotations.last)
        let id = try XCTUnwrap(annotation.value(forAnnotationKey:.name) as? String)
        let facts = try LDUPdfNativeStage.inspect(bytes,password:nil)
        let carrier = try LDUPdfNativeStage.reviewAppearance(bytes,expectedFacts:facts,page:page,annotationID:id,safePoint:{true})
        let provider = try XCTUnwrap(CGDataProvider(data:carrier as CFData)), cg = try XCTUnwrap(CGPDFDocument(provider))
        let appearance = try XCTUnwrap(cg.page(at:1)), box = appearance.getBoxRect(.mediaBox)
        var pixels = Data(count: 256 * 256 * 4)
        try pixels.withUnsafeMutableBytes { storage in
            let c = try XCTUnwrap(CGContext(data: storage.baseAddress, width: 256, height: 256, bitsPerComponent: 8,
                bytesPerRow: 1024, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            c.scaleBy(x: 256 / 300, y: 256 / 400)
            c.translateBy(x:annotation.bounds.minX,y:annotation.bounds.minY)
            c.scaleBy(x:annotation.bounds.width / box.width,y:annotation.bounds.height / box.height)
            c.translateBy(x:-box.minX,y:-box.minY); c.drawPDFPage(appearance)
        }
        return pixels
    }

    nonisolated private struct Fixture {
        let bytes: Data
        let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
        let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())]
        init(bytes: Data? = nil) throws { self.bytes = bytes ?? T035Fixture.pdf(trailerID: "[<0011223344556677> <8899AABBCCDDEEFF>]") }
        func permissions(_ annotate: Bool = true) -> PermissionSnapshot {
            .init(encrypted: false, locked: false, authenticatedRole: .none, canCopy: true, canEdit: true,
                  canAnnotate: annotate, canFill: true, canSign: true, canPrint: true)
        }
        func context(revision override: RevisionID? = nil, annotate: Bool = true, resources: [UUID] = []) throws -> ReviewValidationContext {
            // T042 adds only; source's unknown native annotations remain original
            // graph objects, not reconstructed from this component inventory.
            .init(inventory: try ReviewInventory(sessionID: session, revisionID: override ?? revision, pageIDs: pages,
                annotations: [], imported: [], comments: []), pages: pages.map { .init(pageID: $0,
                    geometry: PageGeometry(mediaBox: .init(x: 0, y: 0, width: 300, height: 400),
                        cropBox: .init(x: 0, y: 0, width: 300, height: 400), rotationDegrees: 0)) },
                attachmentResourceIDs: resources, permissions: permissions(annotate))
        }
        func run(_ command: ReviewCommand, context supplied: ReviewValidationContext? = nil,
                 asset: ReviewBundledAsset? = nil, resources: [SelectedAttachmentResource] = [],
                 safePoint: @escaping () throws -> Void = {}, capture: ((Data) -> Void)? = nil,
                 captureImported: ((Data) -> Void)? = nil) throws -> ReviewAssetService.ProvisionalEdit {
            let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                command: .review(command: command), idempotencyKey: UUID())
            let hash = ReviewAssetServiceTests.hash(bytes)
            let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                revision: .init(revisionID: revision, contentHash: hash),
                identity: .init(resourceIdentifier: Data((0..<16).map { UInt8($0) }), contentHash: hash), byteCount: Int64(bytes.count))
            let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
            let inspection = FoundationStageInspection(source: source, permissions: permissions(), securityRevision: -1,
                authoredPermissions: (facts["authoredPermissions"] as? NSNumber)?.uint32Value ?? 0,
                signatureCount: 0, certificationPermissions: [], pageCount: 2)
            XCTContext.runActivity(named:"T042 actual source") { $0.add(ReviewAssetServiceTests.attachment(bytes,name:"T042-source")) }
            return try ReviewAssetService.mutate(bytes, operation: operation, source: source,
                manifest: PageManifest(pageIDs: pages), inspection: inspection,
                context: supplied ?? context(resources: resources.map { $0.descriptor.resourceID }),
                asset: asset, resources: resources, captureCandidate: { raw in
                    XCTContext.runActivity(named:"T042 actual raw SDK or typed attachment") { $0.add(ReviewAssetServiceTests.attachment(raw,name:"T042-raw")) }; capture?(raw)
                }, captureImportedCandidate: { candidate in
                    XCTContext.runActivity(named:"T042 actual imported candidate before verification") { $0.add(ReviewAssetServiceTests.attachment(candidate,name:"T042-imported")) }
                    captureImported?(candidate)
                }, safePoint: safePoint)
        }
    }
}
