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
        // This is a fresh producer execution, whatever private shape this OS
        // emits. Never label it 43 from a previous capture or its pixels.
        defer {
            if let raw {add(Self.attachment(raw,name:"T042-fresh-normal-raw-"+Self.hash(raw)))}
        }
        let result=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,
            bounds:.init(x:40,y:150,width:200,height:70),mark:.typed(text:text,fontName:"Helvetica")),
            capture:{raw=$0;rawCount+=1},captureImported:{imported=$0;importCount+=1})
        XCTAssertEqual(rawCount,1);XCTAssertEqual(importCount,1)
        XCTAssertNotNil(raw);XCTAssertEqual(try XCTUnwrap(imported),result.bytes)
        let captured=try XCTUnwrap(raw),archive=try Native40GateFixture.archive(captured)
        let plist=try XCTUnwrap(try PropertyListSerialization.propertyList(from:archive,options:[],format:nil) as? [String:Any])
        let logical=try XCTUnwrap(plist["$objects"] as? [Any]).count
        guard archive.count>=32 else {throw OperationError(code:.verificationFailed)}
        let physical=archive.subdata(in:(archive.count-24)..<(archive.count-16)).reduce(UInt64(0)){($0<<8)|UInt64($1)}
        let receipt=XCTAttachment(string:"input=fresh-normal requestedUTF16=\(Array(text.utf16)) observedLogicalObjects=\(logical) observedPhysicalSlots=\(physical) rawSHA256=\(Self.hash(captured)) finalSHA256=\(Self.hash(result.bytes)) profileCountsAreObservationalOnly=true")
        receipt.name="T042-fresh-normal-actual-input-profile";receipt.lifetime = .keepAlways;add(receipt)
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
        add(Self.attachment(result.bytes,name:text.utf16.count==3 ? "T042-fresh-normal-Ada-PRODUCT-final":"T042-fresh-normal-decomposed-PRODUCT-final"))
    }
    // Fresh43 is a distinct captured input epoch. These helpers never supply
    // default metadata or borrow old36's annotation identity.
    nonisolated private static func freshCanary43Import(_ raw:Data,metadata:LDUPdfSDKReviewMetadata)throws->Data {
        let source=FreshCanary43ProfileFixture.source,box:[NSNumber]=[40,150,240,220]
        let facts=try LDUPdfNativeStage.inspect(source,password:nil)
        let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,
            annotationID:FreshCanary43ProfileFixture.annotationID,subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
        return try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:raw,observation:observation,page:1,
            annotationID:FreshCanary43ProfileFixture.annotationID,subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
    }
    nonisolated private static func freshCanary43Intent()->LDUPdfSDKReviewMetadata {
        LDUPdfSDKReviewMetadata(singleLineText:"Ada e\u{0301}",fontName:"Helvetica",fontSize:66,producerAuthor:"Laurent Dubertrand")
    }
    nonisolated private static func assertFreshCanary43Stored(_ bytes:Data)throws {
        try assertPreserved(FreshCanary43ProfileFixture.source,bytes)
        try assertDAString(bytes,value:"/Helvetica 66 Tf 0 g")
        let a=try savedAnnotation(bytes,page:1)
        XCTAssertEqual(a.font?.fontName,"Helvetica");XCTAssertEqual(a.font?.pointSize,66)
        XCTAssertEqual(a.contents.map{Array($0.utf16)},[65,100,97,32,101,769])
        XCTAssertEqual(a.userName,"Laurent Dubertrand")
        let syntax=try T035PDFSyntax(bytes),pages=try syntax.pageReferences()
        func k(_ s:String)->Data {Data(s.utf8)}
        let selected=try syntax.dictionary(try syntax.annotations(page:pages[1])[0])
        XCTAssertEqual(Set(selected.keys),Set(["NM","BS","AP","Q","Contents","DA","Rect","T","Subtype","F","P"].map(k)))
        XCTAssertEqual(selected[k("NM")],.string(k(FreshCanary43ProfileFixture.annotationID)))
        XCTAssertEqual(selected[k("P")],.reference(pages[1]));XCTAssertEqual(selected[k("Q")],.number("0"))
        XCTAssertEqual(selected[k("BS")],.dictionary([k("W"):.number("0")]))
        XCTAssertEqual(selected[k("F")],.number("4"))
        let ap=try syntax.dictionary(try XCTUnwrap(selected[k("AP")]))
        guard case .reference(let normal)?=ap[k("N")],case .stream(let form,let encoded)=try syntax.object(normal) else {throw OperationError(code:.verificationFailed)}
        let resources=try syntax.dictionary(try XCTUnwrap(form[k("Resources")])),spaces=try syntax.dictionary(try XCTUnwrap(resources[k("ColorSpace")]))
        guard case .array(let cs)?=spaces[k("CS1")],cs.count==2,case .reference(let icc)=cs[1],
              case .stream(let profile,let iccBytes)=try syntax.object(icc) else {throw OperationError(code:.verificationFailed)}
        let fonts=try syntax.dictionary(try XCTUnwrap(resources[k("Font")]))
        guard case .reference(let fontRef)?=fonts[k("TT1")] else {throw OperationError(code:.verificationFailed)}
        let font=try syntax.dictionary(.reference(fontRef))
        guard case .reference(let descriptorRef)?=font[k("FontDescriptor")] else {throw OperationError(code:.verificationFailed)}
        let descriptor=try syntax.dictionary(.reference(descriptorRef))
        guard case .reference(let file)?=descriptor[k("FontFile2")],case .stream(let fileDictionary,let payload)=try syntax.object(file) else {throw OperationError(code:.verificationFailed)}
        XCTAssertEqual(Set([normal,icc,fontRef,descriptorRef,file]).count,5)
        XCTAssertEqual(fileDictionary,[k("Length"):.number("7284"),k("Length1"):.number("7284")])
        // Compare to the ACTUAL current capture's bounded literal extents,
        // independent of NSFont/descriptor labels; never resolve its raw font.
        let raw=FreshCanary43ProfileFixture.raw
        XCTAssertEqual(encoded,raw.subdata(in:5468..<5604))
        XCTAssertEqual(iccBytes,raw.subdata(in:13700..<16312))
        XCTAssertEqual(payload,raw.subdata(in:6314..<13598))
        XCTAssertEqual(Self.hash(encoded),"3a599e43db7c08c0c03cf3627509d46124bc84eb718f4280cdf41a254977fc45")
        XCTAssertEqual(Self.hash(try syntax.decodedStream(encoded,dictionary:form)),"35a1f8c1d2da3cb91eda7938c1a6e75356357b36d398d333b009c00abe3d78e9")
        XCTAssertEqual(Self.hash(try syntax.decodedStream(iccBytes,dictionary:profile)),"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e")
        XCTAssertEqual(Self.hash(payload),"e4fb53056ebe3bd360b121785c477b186fc23b497c07b0adb3660d746b04e74e")
    }
    /// Run this input-admission positive FIRST. It deliberately ends before
    /// rendering; a returned import is not mutate/product-return qualification.
    nonisolated func testFreshCanary43MeasuredInputAdmissionPreservesOriginalAndActualPublicBytes() throws {
        try NativeExecutionLane.queue.sync {
            let source=FreshCanary43ProfileFixture.source,raw=FreshCanary43ProfileFixture.raw
            XCTAssertEqual(source.count,1276);XCTAssertEqual(raw.count,16809)
            XCTAssertEqual(Self.hash(source),FreshCanary43ProfileFixture.sourceSHA256)
            XCTAssertEqual(Self.hash(raw),FreshCanary43ProfileFixture.rawSHA256)
            XCTAssertEqual(Self.hash(try Native40GateFixture.archive(raw)),FreshCanary43ProfileFixture.archiveSHA256)
            let result=try Self.freshCanary43Import(raw,metadata:Self.freshCanary43Intent())
            try Self.assertFreshCanary43Stored(result)
            XCTAssertEqual(Self.hash(source),FreshCanary43ProfileFixture.sourceSHA256)
            add(Self.attachment(result,name:"T042-fresh43-input-import-UNQUALIFIED_OUTPUT"))
        }
    }
    nonisolated func testFreshCanary43DescriptorAndPhysicalPairedControlsRejectWithCorrectPublicPaint() throws {
        try NativeExecutionLane.queue.sync {
            let raw=FreshCanary43ProfileFixture.raw,intent=Self.freshCanary43Intent()
            try Self.assertFreshCanary43Stored(try Self.freshCanary43Import(raw,metadata:intent))
            var losses=[(String,Data)]()
            func slot(_ name:String,_ index:Int,_ token:Data)throws {
                losses.append((name,try TextBoxSquareProfileFixture.slot(raw,index,token:token)))
            }
            let slotLosses:[(String,Int,Data)]=[
                ("option-byte",158,Data([0x12,0x80,0,0,1])),
                ("option-zero",158,Data([0x12,0,0,0,0])),
                ("option-wider-integer",158,Data([0x13,0,0,0,0,0x80,0,0,0])),
                ("option-Boolean",158,Data([9])),
                ("option-null-UID",158,Data([0x80,0])),
                ("size-integer",147,Data([0x10,66])),
                ("size-Boolean",147,Data([9])),
                ("size-different-real",147,Data([0x23,0x40,0x50,0,0,0,0,0,0])),
                ("descriptor-wrong-attributes",159,Data([0x80,18])),
                ("originalCode29-wrong-attributes-UID",159,Data([0x80,28])),
                ("descriptor-wrong-class-UID",157,Data([0x80,35])),
                ("typing-collapsed-attributed-font",194,Data([0x80,26])),
                ("attributed-points-to-typing",119,Data([0x80,41])),
                ("descriptor-name-wrong-UID",164,Data([0xa2,165,165])),
                ("descriptor-size-wrong-UID",165,Data([0x80,27])),
                ("wrong-immutable-paragraph",136,Data([0x80,40])),
                ("wrong-mutable-paragraph",197,Data([0x80,25])),
                ("private-color-type",128,Data([9]))]
            for (name,index,token) in slotLosses {try slot(name,index,token)}
            for (name,index,text) in [("font-name",153,"Courier"),("descriptor-unknown-key",155,"UnknownDescriptorOptions"),
                ("unknown-URL-field",155,"NSFontURLAttribute"),("descriptor-class-name",173,"NSObject"),
                ("descriptor-class-chain",175,"NSObject"),("descriptor-name-attribute",169,"NSFontURLAttribute"),
                ("private-UUID-equals-NM",65,FreshCanary43ProfileFixture.annotationID),
                ("private-UUID-noncanonical",65,"3e72c7da-0f13-4bb4-99de-9156ddf6df52"),
                ("private-author",66,"Other author")] {try slot(name,index,try CircleProfileFixture.ascii(text))}
            var font=try TextBoxSquareProfileFixture.token(raw,141)
            // Six keys, then six physical references: only NSHasWidth's edge.
            XCTAssertEqual(font[10],42)
            var widthTrue=font;widthTrue[10]=41;try slot("width-true",141,widthTrue)
            var widthInteger=font;widthInteger[10]=45;try slot("width-integer-zero",141,widthInteger)
            var noDescriptor=font;noDescriptor.remove(at:9);noDescriptor.remove(at:3);noDescriptor[0]=0xd5
            try slot("drop-descriptor",141,noDescriptor)
            font.remove(at:10);font.remove(at:4);font[0]=0xd5
            try slot("drop-width",141,font)
            let descriptor=try TextBoxSquareProfileFixture.token(raw,154)
            var duplicate=descriptor;duplicate[0]=0xd4
            duplicate.insert(155,at:4);duplicate.append(158)
            try slot("duplicate-extra-edge",154,duplicate)
            var nullKey=descriptor;nullKey[1]=47;try slot("null-key",154,nullKey)
            var rtf=try TextBoxSquareProfileFixture.token(raw,98);rtf[rtf.count-2] ^= 1
            try slot("RTF",98,rtf)
            try slot("UTF16-composed",110,Data([0x65,0,65,0,100,0,97,0,32,0,233]))
            try slot("UTF16-drop-mark",110,Data([0x65,0,65,0,100,0,97,0,32,0,101]))
            try slot("UTF16-wrong-mark",110,Data([0x66,0,65,0,100,0,97,0,32,0,101,3,0]))
            for unused in FreshCanary43ProfileFixture.unusedSlots {
                let original=try TextBoxSquareProfileFixture.token(raw,unused)
                let witnessed=original == Data([8]) ? Data([9]):original == Data([9]) ? Data([8]):original == Data([0x80,0]) ? Data([0x80,27]):Data([0x80,0])
                try slot("unused-different-reachable-witness-\(unused)",unused,witnessed)
                try slot("unused-not-witness-\(unused)",unused,Data([0x80,43]))
                try slot("unused-ghost-container-\(unused)",unused,Data([0xa0]))
            }
            for mode in ["extra-unused","new-semantic-clone","split-size-alias","container-cycle","private73","missing-token"] {
                let changed=try FreshCanary43ProfileFixture.rebuilding(raw){tokens in
                    switch mode {
                    case "extra-unused":tokens.append(Data([8]))
                    case "new-semantic-clone":
                        tokens.append(tokens[153]);tokens[10][2]=44;tokens[10].append(213)
                    case "split-size-alias":
                        tokens.append(tokens[147]);tokens[202][5]=213
                    case "container-cycle":tokens[164]=Data([0xa2,164,151])
                    case "private73":
                        tokens[10][2]=73;tokens[10].append(contentsOf:repeatElement(UInt8(47),count:30))
                    default:tokens.removeLast()
                    }
                }
                losses.append((mode,changed))
            }
            let binary=try Native40GateFixture.archive(raw)
            var wrongWidth=binary;wrongWidth[wrongWidth.count-25]=2
            losses.append(("reference-width",try Native40GateFixture.replacingArchive(raw,with:wrongWidth)))
            var wrongOffset=binary;wrongOffset[2293+3] ^= 1
            losses.append(("offset-table",try Native40GateFixture.replacingArchive(raw,with:wrongOffset)))
            for (name,index,value) in [("offset-width",binary.count-26,UInt8(1)),
                ("physical-count",binary.count-17,UInt8(214)),("header",7,UInt8(49)),
                ("top-object",binary.count-9,UInt8(1))] {
                var changed=binary;changed[index]=value
                losses.append((name,try Native40GateFixture.replacingArchive(raw,with:changed)))
            }
            for (name,changed) in losses {
                // Construction and the original positive are outside Throws.
                XCTAssertThrowsError(try Self.freshCanary43Import(changed,metadata:intent),name){error in
                    let code=ReviewStageVerifier.failure(error).code
                    if name == "reference-width" || name == "missing-token" {
                        // Structurally malformed tables can hit the existing
                        // index/count resource bound before the exact recipe.
                        XCTAssertTrue(code == .resourceLimit || code == .fidelityRequiresReview,name)
                    } else {XCTAssertEqual(code,.fidelityRequiresReview,name)}
                }
            }
            let recapturedID=try TextBoxSquareProfileFixture.slot(raw,65,token:try CircleProfileFixture.ascii("A3E72C7D-0F13-4BB4-99DE-9156DDF6DF52"))
            try Self.assertFreshCanary43Stored(try Self.freshCanary43Import(recapturedID,metadata:intent))
        }
    }
    nonisolated func testFreshCanary43StandardIntentAndObservationBindingsCannotFallback() throws {
        try NativeExecutionLane.queue.sync {
            let source=FreshCanary43ProfileFixture.source,raw=FreshCanary43ProfileFixture.raw
            let intent=Self.freshCanary43Intent(),id=FreshCanary43ProfileFixture.annotationID,box:[NSNumber]=[40,150,240,220]
            let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:"FreeText",bounds:box,metadata:intent,safePoint:{true})
            func apply(_ s:Data,_ c:Data,_ page:Int,_ nm:String,_ bounds:[NSNumber],_ metadata:LDUPdfSDKReviewMetadata?)throws->Data {
                try LDUPdfNativeStage.applySDKReview(s,expectedFacts:LDUPdfNativeStage.inspect(s,password:nil),candidate:c,
                    observation:observation,page:page,annotationID:nm,subtype:"FreeText",bounds:bounds,metadata:metadata,safePoint:{true})
            }
            try Self.assertFreshCanary43Stored(try apply(source,raw,1,id,box,intent))
            for (name,old,new) in [("Q-type","/Q 0","/Q 0.0"),("Q-wrong","/Q 0","/Q 1"),
                ("Q-missing","/Q 0",""),("Q-null","/Q 0","/Q null"),("F","/F 4","/F 0"),
                ("BS","/W 0","/W 1"),("CA","/Q 0","/Q 0 /CA 1"),("DR","/Q 0","/Q 0 /DR << >>"),
                ("unknown-null","/Q 0","/Q 0 /Unknown null"),("author","Laurent Dubertrand","Other author"),
                ("wrong-DA-font","/Helvetica#232066#2320Tf#23200#2320g","/Courier#232066#2320Tf#23200#2320g"),
                ("extras-null","/AAPL:AKExtras","/AAPL:AKExtras null /DeletedExtras")] {
                let changed=try SingleLineTypedProfileFixture.literal(raw,old:old,new:new)
                XCTAssertThrowsError(try Self.freshCanary43Import(changed,metadata:intent),name)
                XCTAssertThrowsError(try apply(source,changed,1,id,box,intent),"candidate observation "+name)
            }
            let mismatchedDuplicate=try SingleLineTypedProfileFixture.literal(raw,old:"/Q 0",new:"/Q 1",occurrence:0)
            XCTAssertThrowsError(try Self.freshCanary43Import(mismatchedDuplicate,metadata:intent))
            let publicComposed=try SingleLineTypedProfileFixture.literal(raw,
                old:Data([40,0xfe,0xff])+Data("\\000A\\000d\\000a\\000 \\000e\\003\\001)".utf8),new:Data("<feff004100640061002000e9>".utf8))
            let bothComposed=try TextBoxSquareProfileFixture.slot(publicComposed,110,token:Data([0x65,0,65,0,100,0,97,0,32,0,233]))
            XCTAssertThrowsError(try Self.freshCanary43Import(bothComposed,metadata:intent),"correct paint cannot rescue composed Contents")
            let otherSource=try ReviewFixture.mutate(source){_,_,trailer in trailer[Data("SourceLoss".utf8)] = .number("1")}
            XCTAssertThrowsError(try apply(otherSource,raw,1,id,box,intent))
            XCTAssertThrowsError(try apply(source,raw,0,id,box,intent))
            XCTAssertThrowsError(try apply(source,raw,1,UUID().uuidString,box,intent))
            XCTAssertThrowsError(try apply(source,raw,1,id,[40,150,241,220],intent))
            XCTAssertThrowsError(try apply(source,raw,1,id,box,nil),"no nil-metadata fallback")
            for metadata in [LDUPdfSDKReviewMetadata(text:"Ada e\u{0301}",fontName:"Helvetica",fontSize:66),
                LDUPdfSDKReviewMetadata(singleLineText:"Ada",fontName:"Helvetica",fontSize:66,producerAuthor:"Laurent Dubertrand"),
                LDUPdfSDKReviewMetadata(singleLineText:"Ada é",fontName:"Helvetica",fontSize:66,producerAuthor:"Laurent Dubertrand"),
                LDUPdfSDKReviewMetadata(singleLineText:"Ada e\u{0301}",fontName:"Helvetica",fontSize:12,producerAuthor:"Laurent Dubertrand"),
                LDUPdfSDKReviewMetadata(singleLineText:"Ada e\u{0301}",fontName:"Courier",fontSize:66,producerAuthor:"Laurent Dubertrand"),
                LDUPdfSDKReviewMetadata(singleLineText:"Ada e\u{0301}",fontName:"Helvetica",fontSize:66,producerAuthor:"Other author")] {
                XCTAssertThrowsError(try Self.freshCanary43Import(raw,metadata:metadata),"closed request domain")
                XCTAssertThrowsError(try apply(source,raw,1,id,box,metadata),"immutable metadata observation")
            }
            let f=try Fixture(),command=ReviewCommand.placeVisualSignature(pageID:f.pages[1],annotationID:UUID(),
                bounds:.init(x:40,y:150,width:200,height:70),mark:.typed(text:"Ada e\u{0301}",fontName:"Helvetica"))
            let stale=try f.context(revision:RevisionID(rawValue:UUID())),denied=try f.context(annotate:false)
            XCTAssertThrowsError(try f.run(command,context:stale),"current revision")
            XCTAssertThrowsError(try f.run(command,context:denied),"permission")
        }
    }

    nonisolated func testFreshCanary43ActualPaintLossesCannotBeCertifiedByPrivateDescriptor() throws {
        try NativeExecutionLane.queue.sync {
            let raw=FreshCanary43ProfileFixture.raw,intent=Self.freshCanary43Intent()
            try Self.assertFreshCanary43Stored(try Self.freshCanary43Import(raw,metadata:intent))
            let archive=try Native40GateFixture.archive(raw)
            var losses=[(String,Data)]()
            for (name,encoded) in SingleLineTypedProfileFixture.programLosses {
                losses.append(("AP-"+name,try FreshCanary43ProfileFixture.program(raw,encoded:encoded)))
            }
            for (name,offset) in [("glyph",5804),("hints",2488),("metrics",5372)] {
                var changed=raw;changed[6314+offset] ^= 1;losses.append((name,changed))
            }
            var validRemap=raw
            XCTAssertEqual(raw.subdata(in:(6314+5622)..<(6314+5624)),Data([0,6]))
            validRemap.replaceSubrange((6314+5622)..<(6314+5624),with:Data([0,5]))
            losses.append(("valid-cmap142-GID6-to-existing-base-e-GID5-early-payload-pin",validRemap))
            for (name,old,new) in [("font-encoding","/MacRomanEncoding","/WinAnsiEncoding"),
                ("FontFile2-to-ICC-alias","/FontFile2 15 0 R","/FontFile2 12 0 R"),
                ("referenceRaw-copy-role","/TT1 13 0 R","/TT1 15 0 R"),
                ("ICC-role","/ICCBased 12 0 R","/ICCBased 15 0 R")] {
                let range=try XCTUnwrap(raw.range(of:Data(old.utf8)))
                losses.append((name,try SingleLineTypedProfileFixture.replacing(raw,range:range,with:Data(new.utf8))))
            }
            for (name,changed) in losses {
                XCTAssertEqual(try Native40GateFixture.archive(changed),archive,name+" private43 stays exact")
                XCTAssertThrowsError(try Self.freshCanary43Import(changed,metadata:intent),name)
            }
        }
    }

    nonisolated func testFreshCanary43CurrentOperationSessionRevisionPageBindingsRejectBeforeCapture() throws {
        try NativeExecutionLane.queue.sync {
            let f=try Fixture(bytes:FreshCanary43ProfileFixture.source),hash=Self.hash(f.bytes)
            let context=try f.context(),manifest=PageManifest(pageIDs:f.pages)
            let command=ReviewCommand.placeVisualSignature(pageID:f.pages[1],annotationID:UUID(),
                bounds:.init(x:40,y:150,width:200,height:70),mark:.typed(text:"Ada e\u{0301}",fontName:"Helvetica"))
            for mode in ["operation","session","revision","page"] {
                let op=OperationRequest(operationID:UUID(),sessionID:f.session,expectedRevisionID:f.revision,
                    command:.review(command:mode == "page" ? .placeVisualSignature(pageID:PageID(rawValue:UUID()),annotationID:UUID(),
                        bounds:.init(x:40,y:150,width:200,height:70),mark:.typed(text:"Ada e\u{0301}",fontName:"Helvetica")):command),idempotencyKey:UUID())
                let source=WorkerSourceDescriptor(operationID:mode == "operation" ? UUID():op.operationID,
                    sessionID:mode == "session" ? SessionID(rawValue:UUID()):f.session,
                    revision:.init(revisionID:mode == "revision" ? RevisionID(rawValue:UUID()):f.revision,contentHash:hash),
                    identity:.init(resourceIdentifier:Data((0..<16).map{UInt8($0)}),contentHash:hash),byteCount:Int64(f.bytes.count))
                let facts=try LDUPdfNativeStage.inspect(f.bytes,password:nil)
                let inspection=FoundationStageInspection(source:source,permissions:f.permissions(),securityRevision:-1,
                    authoredPermissions:(facts["authoredPermissions"] as? NSNumber)?.uint32Value ?? 0,
                    signatureCount:0,certificationPermissions:[],pageCount:2)
                var captures=0
                XCTAssertThrowsError(try ReviewAssetService.mutate(f.bytes,operation:op,source:source,manifest:manifest,
                    inspection:inspection,context:context,captureCandidate:{_ in captures+=1},safePoint:{}),mode){error in
                    XCTAssertEqual((error as? OperationError)?.code,.revisionConflict,mode)
                }
                XCTAssertEqual(captures,0,mode);XCTAssertEqual(Self.hash(f.bytes),FreshCanary43ProfileFixture.sourceSHA256)
            }
        }
    }

    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    /// Data forwarding only: run the genuine M1 dispatch and unchanged full
    /// proof, recording only a returned proof or the PRECISE later mask gate.
    /// An early profile/native/refusal fails this diagnostic. Product positives
    /// above remain strong and uncaught; no diagnostic PASS qualifies them.
    nonisolated func testFreshCanary43StoredRequestNativeGlyphGateDiagnosticUnqualifiedOutput() throws {
        try NativeExecutionLane.queue.sync {
            let id=try XCTUnwrap(UUID(uuidString:FreshCanary43ProfileFixture.annotationID)),text="Ada e\u{0301}"
            let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
            let original=try Self.freshCanary43Import(FreshCanary43ProfileFixture.raw,metadata:Self.freshCanary43Intent())
            try Self.assertFreshCanary43Stored(original)
            let facts=try LDUPdfNativeStage.inspect(original,password:nil)
            let extracted=try LDUPdfNativeStage.reviewAppearanceText(original,expectedFacts:facts,page:1,annotationIndex:0,safePoint:{true})
            XCTAssertEqual(Array(extracted.utf16),[65,100,97,32,233])
            var caught:(any Error)?
            let gates=ReviewStageVerifier.recordedTracesForQualification {
                do {try ReviewAssetService.verifySaved(original,pageIndex:1,index:0,expected:expected,annotationID:id,safePoint:{})}
                catch {caught=error}
            }
            let stages=gates.map(\.rawValue)
            let gateLabels=stages.joined(separator:","),errorLabel=(caught as? OperationError).map{String(describing:$0.code)} ?? "none-or-non-operation-error"
            let receipt=XCTAttachment(string:"status=UNQUALIFIED_OUTPUT rawSHA256=\(FreshCanary43ProfileFixture.rawSHA256) importedSHA256=\(Self.hash(original)) knownExtractionUTF16=\(Array(extracted.utf16)) fullProofReturned=\(caught == nil) gates=\(gateLabels) error=\(errorLabel)")
            receipt.name="T042-fresh43-stored-native-glyph-gates-UNQUALIFIED_OUTPUT";receipt.lifetime = .keepAlways;add(receipt)
            guard gates.contains(.typedSingleLineProducerSelected),gates.contains(.singleLineStoredPassed),
                  gates.contains(.singleLineReferencePassed),gates.contains(.singleLineNativeAchromaticPassed),
                  gates.contains(.singleLineLiteralEntered) else {throw caught ?? OperationError(code:.verificationFailed)}
            if let caught {throw caught}
            guard gates.contains(.singleLineExpectedDrawingEntered),gates.contains(.singleLineLiteralPassed) else {
                throw OperationError(code:.verificationFailed)
            }
            try Self.assertFreshCanary43Stored(original)
            add(Self.attachment(original,name:"T042-fresh43-stored-native-UNQUALIFIED_OUTPUT"))
        }
    }
    nonisolated func testFreshCanary43GenuineMissingQStillRequiresMandatoryM1Profile() throws {
        try NativeExecutionLane.queue.sync {
            let id=try XCTUnwrap(UUID(uuidString:FreshCanary43ProfileFixture.annotationID))
            let expected=try ReviewAssetService.typedExpectedForQualification(text:"Ada e\u{0301}",annotationID:id)
            let original=try Self.freshCanary43Import(FreshCanary43ProfileFixture.raw,metadata:Self.freshCanary43Intent())
            try Self.assertFreshCanary43Stored(original)
            let changed=try ReviewFixture.mutate(original){syntax,objects,_ in
                let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
                guard case .reference(let ref)=items[0] else {throw OperationError(code:.verificationFailed)}
                var a=try syntax.dictionary(items[0]);XCTAssertEqual(a.removeValue(forKey:Data("Q".utf8)),.number("0"))
                objects[ref] = .dictionary(a)
            }
            let gates=try ReviewStageVerifier.recordedTracesForQualification {
                XCTAssertThrowsError(try ReviewAssetService.verifySaved(changed,pageIndex:1,index:0,expected:expected,annotationID:id,safePoint:{})){error in
                    XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview)
                }
            }
            XCTAssertEqual(Array(gates.suffix(3)),[.typedSingleLineProducerSelected,.singleLineStoredEntered,.singleLineMissingQFailure])
            XCTAssertFalse(gates.contains(.singleLineStoredPassed))
        }
    }
    /// Original full positive is mandatory and uncaught BEFORE mutation/native
    /// controls. A failure leaves every later detector UNREACHED.
    nonisolated func testFreshCanary43PostImportLossesRequireFullPositiveAndNativeReturnBeforeDetectors() throws {
        try NativeExecutionLane.queue.sync {
            let id=try XCTUnwrap(UUID(uuidString:FreshCanary43ProfileFixture.annotationID)),text="Ada e\u{0301}"
            let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
            let original=try Self.freshCanary43Import(FreshCanary43ProfileFixture.raw,metadata:Self.freshCanary43Intent())
            var stage="originalFullProof=ENTERED"
            defer {
                let a=XCTAttachment(string:"status=UNQUALIFIED_OUTPUT \(stage)")
                a.name="T042-fresh43-post-import-reach";a.lifetime = .keepAlways;add(a)
            }
            try Self.assertFreshCanary43Stored(original)
            try ReviewAssetService.verifySaved(original,pageIndex:1,index:0,expected:expected,annotationID:id,safePoint:{})
            try ReviewStageVerifier.singleLineLiteralForQualification(original,page:1,id:id,text:text,safePoint:{})
            stage="originalFullProof=RETURNED construction=ENTERED nativeConsumer=UNREACHED"
            var losses=[("valid-cmap142-0006-to-0005",try Self.singleLineBaseERemap(original))]
            for (name,payload) in SingleLineTypedProfileFixture.programLosses where name != "extra-BT" {
                losses.append((name,try Self.singleLineProgramMutation(original,encoded:payload)))
            }
            let dropMark=try Self.singleLineFontMutation(original){bytes in
                let compound=Data([0xff,0xff,0,0x48,0xff,0xda,4,0x1a,5,0xde,2,0x22,0,5,0,0,0,3,0,7,0,0xf3,0,0])
                let at=try XCTUnwrap(bytes.range(of:compound)).lowerBound
                bytes[at+19]=1;bytes[at+8]=4;bytes[at+9]=0x49
            }
            losses.append(("drop-acute",dropMark))
            for (name,changed) in losses {
                stage="control=\(name) constructor=RETURNED nativeConsumer=ENTERED detectors=UNREACHED"
                let fontPin=name == "valid-cmap142-0006-to-0005" || name == "drop-acute"
                try requireSingleLineLoss(changed,expected:expected,id:id,text:text,name:"captured43-"+name,
                    fullGate:fontPin ? .singleLineFontPayloadFailure:name == "invisible" ? .semanticPixelsEntered:.singleLineStoredEntered,
                    sameUnicode:fontPin)
                stage="control=\(name) nativeConsumer=RETURNED fullProofAndIsolatedMask=REFUSED_NAMED_GATES"
            }
        }
    }
    #endif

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
            // High-byte XOR: 00 06 -> 01 06, GID262 in an eight-glyph
            // font. EARLY invalid-payload control, never valid mapping/mask proof.
            for (name,offset) in [("cmap142-invalid-GID262-early-payload",5622),("hmtx6",5372),("glyf",5704+100),("hints",2388+100)] {
                var changed=raw;changed[range.upperBound+offset] ^= 1
                if offset==5622 {
                    let field=(range.upperBound+offset)..<(range.upperBound+offset+2)
                    XCTAssertEqual(raw.subdata(in:field),Data([0,6]))
                    XCTAssertEqual(changed.subdata(in:field),Data([1,6]))
                }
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
    nonisolated func testBoundedGlyphRasterRetained36AdaRequiresFullPositive() throws {
        try NativeExecutionLane.queue.sync {try retainedSingleLinePositive(canary:false)}
    }
    nonisolated func testBoundedGlyphRasterRetained36PinnedDecomposedRequiresFullPositive() throws {
        try NativeExecutionLane.queue.sync {try retainedSingleLinePositive(canary:true)}
    }
    nonisolated private func retainedSingleLinePositive(canary:Bool)throws {
        let text=canary ? "Ada e\u{0301}":"Ada"
        let id=try XCTUnwrap(UUID(uuidString:canary ? SingleLineTypedProfileFixture.canaryID:SingleLineTypedProfileFixture.adaID))
        let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
        let original=try Self.singleLineImport(canary ? SingleLineTypedProfileFixture.canary:SingleLineTypedProfileFixture.ada,canary:canary)
        try Self.assertPreserved(SingleLineTypedProfileFixture.source,original)
        try requireSingleLinePositive(original,expected:expected,id:id,text:text)
    }
    nonisolated func testBoundedGlyphRasterCaptured43RequiresFullPositive() throws {
        try NativeExecutionLane.queue.sync {
            let text="Ada e\u{0301}",id=try XCTUnwrap(UUID(uuidString:FreshCanary43ProfileFixture.annotationID))
            let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
            let original=try Self.freshCanary43Import(FreshCanary43ProfileFixture.raw,metadata:Self.freshCanary43Intent())
            try Self.assertFreshCanary43Stored(original)
            try requireSingleLinePositive(original,expected:expected,id:id,text:text)
            add(Self.attachment(original,name:"T042-captured43-full-glyph-positive"))
        }
    }

    /// A returned full proof AND the selected isolated raster are mandatory
    /// prerequisites. Never catch an original positive to reach a mutant.
    nonisolated private func requireSingleLinePositive(_ original:Data,expected:PDFAnnotation,id:UUID,text:String)throws {
        let gates=try ReviewStageVerifier.recordedTracesForQualification {
            try ReviewAssetService.verifySaved(original,pageIndex:1,index:0,expected:expected,annotationID:id,safePoint:{})
        }
        let mandatory:[ReviewStageVerifier.Trace]=[.typedSingleLineProducerSelected,.singleLineStoredPassed,
            .singleLineReferencePassed,.singleLineNativeAchromaticPassed,.singleLineExpectedDrawingEntered,
            .singleLineLiteralEntered,.singleLineLiteralPassed]
        guard mandatory.allSatisfy({gates.contains($0)}),gates.last == .semanticPassed else {
            throw OperationError(code:.verificationFailed)
        }
        try ReviewStageVerifier.singleLineLiteralForQualification(original,page:1,id:id,text:text,safePoint:{})
        let a=XCTAttachment(string:"positive=RETURNED fullGates=\(gates.map(\.rawValue).joined(separator:",")) isolatedSelectedGlyphRaster=RETURNED finalSHA256=\(Self.hash(original))")
        a.name="T042-selected-glyph-paired-positive";a.lifetime = .keepAlways;add(a)
    }

    /// Caller constructs the actual loss before entering this helper. Native
    /// reopen/scalar/nonspace boxes must RETURN before either refusal is run.
    /// Stored program/resource refusal is distinct from a used-font pin, and
    /// neither is evidence that the independent raster detector executed.
    nonisolated private func requireSingleLineLoss(_ changed:Data,expected:PDFAnnotation,id:UUID,text:String,
                                                   name:String,fullGate:ReviewStageVerifier.Trace = .singleLineStoredEntered,
                                                   sameUnicode:Bool=false)throws {
        var reach=["control=\(name) constructor=RETURNED nativeConsumer=ENTERED fullProof=UNREACHED isolatedMask=UNREACHED"]
        defer {
            let a=XCTAttachment(string:reach.joined(separator:"\n"));a.name="T042-glyph-loss-"+name
            a.lifetime = .keepAlways;add(a)
        }
        try Self.assertPreserved(SingleLineTypedProfileFixture.source,changed)
        let facts=try LDUPdfNativeStage.inspect(changed,password:nil)
        let extracted=try LDUPdfNativeStage.reviewAppearanceText(changed,expectedFacts:facts,page:1,annotationIndex:0,safePoint:{true})
        guard !extracted.isEmpty else {throw OperationError(code:.verificationFailed)}
        if sameUnicode {XCTAssertEqual(Array(extracted.utf16),[65,100,97,32,233],name)}
        reach.append("nativeConsumer=RETURNED scalarAndNonspaceBoxes=RETURNED fullProof=ENTERED")
        let full=try ReviewStageVerifier.recordedTracesForQualification {
            XCTAssertThrowsError(try ReviewAssetService.verifySaved(changed,pageIndex:1,index:0,expected:expected,annotationID:id,safePoint:{}),name){error in
                XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview,name)
            }
        }
        guard !full.contains(.singleLineStoredPassed),full.last == fullGate else {
            throw OperationError(code:.verificationFailed)
        }
        reach.append("fullProof=REFUSED_AT_\(fullGate.rawValue) gates=\(full.map(\.rawValue)) isolatedMask=ENTERED")
        let mask=try ReviewStageVerifier.recordedTracesForQualification {
            XCTAssertThrowsError(try ReviewStageVerifier.singleLineLiteralForQualification(changed,page:1,id:id,text:text,safePoint:{}),name){error in
                XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview,name)
            }
        }
        guard mask.contains(.singleLineExpectedDrawingEntered),mask.contains(.singleLineLiteralEntered),
              mask.last == .maskColorFailure || mask.last == .maskGeometryFailure || mask.last == .maskBlankFailure else {
            throw OperationError(code:.verificationFailed)
        }
        reach.append("isolatedMask=REFUSED_NAMED_MASK gates=\(mask.map(\.rawValue)) finalSHA256=\(Self.hash(changed))")
    }

    nonisolated func testSingleLine36AdaRasterPrimitiveDiagnosticExecutionOnlyUnqualifiedOutput() throws {
        try NativeExecutionLane.queue.sync {try singleLineRasterPrimitiveDiagnostic(canary:false)}
    }
    nonisolated func testSingleLine36PinnedDecomposedRasterPrimitiveDiagnosticExecutionOnlyUnqualifiedOutput() throws {
        try NativeExecutionLane.queue.sync {try singleLineRasterPrimitiveDiagnostic(canary:true)}
    }
    /// Genuine retained raw import, never an alternate product-return path.
    /// Require full calibrated production return first, then the historical
    /// CGPath rejection and selected glyph match on the same retained actual.
    /// Diagnostic return alone does not qualify production loss sensitivity.
    nonisolated private func singleLineRasterPrimitiveDiagnostic(canary:Bool)throws {
        try autoreleasepool {
            let text=canary ? "Ada e\u{0301}":"Ada",profile=canary ? "pinned-decomposed":"Ada"
            let id=try XCTUnwrap(UUID(uuidString:canary ? SingleLineTypedProfileFixture.canaryID:SingleLineTypedProfileFixture.adaID))
            // Expected object precedes candidate reading and uses the existing
            // private producer seam; this diagnostic adds no native owner.
            let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
            let source=SingleLineTypedProfileFixture.source,raw=canary ? SingleLineTypedProfileFixture.canary:SingleLineTypedProfileFixture.ada
            let sourceBefore=source,rawBefore=raw
            var importedSnapshot:Data?
            var report=["status=EXECUTION_ONLY RUNTIME_RASTER_COMPARISON UNQUALIFIED_OUTPUT profile=\(profile) productQualification=NONE",
                "actualSourceRoot=/Volumes/WDBlack4TB/Code/.worktrees/LDUPdf-master-native sourceSHA256=\(Self.hash(source)) rawSHA256=\(Self.hash(raw))",
                "requestedUTF16=\(Array(text.utf16)) requestedFont=Helvetica66 bounds=(40,150,200,70) pageIndex=1 annotationID=\(id)",
                "import=UNREACHED productionProof=UNREACHED CGPath=UNREACHED CTFontDrawGlyphs=UNREACHED"]
            defer {
                XCTAssertEqual(source,sourceBefore);XCTAssertEqual(raw,rawBefore)
                report.append("sourceSHA256After=\(Self.hash(source)) rawSHA256After=\(Self.hash(raw)) importedSnapshotSHA256=\(importedSnapshot.map{Self.hash($0)} ?? "UNREACHED") sourceAndRawWholeByteIdentity=\(source==sourceBefore && raw==rawBefore)")
                let a=XCTAttachment(string:report.joined(separator:"\n"))
                a.name="T042-raster-"+profile+"-preparation-UNQUALIFIED_OUTPUT";a.lifetime = .keepAlways;add(a)
            }
            guard Self.hash(source)==SingleLineTypedProfileFixture.sourceSHA256,
                  Self.hash(raw)==(canary ? SingleLineTypedProfileFixture.canarySHA256:SingleLineTypedProfileFixture.adaSHA256) else {
                throw OperationError(code:.verificationFailed)
            }
            add(Self.attachment(source,name:"T042-raster-"+profile+"-source-UNQUALIFIED_OUTPUT"))
            add(Self.attachment(raw,name:"T042-raster-"+profile+"-raw-UNQUALIFIED_OUTPUT"))
            report.append("import=ENTERED")
            let final=try Self.singleLineImport(raw,canary:canary),finalBefore=final
            importedSnapshot=final
            report.append("import=RETURNED finalSHA256=\(Self.hash(final))")
            add(Self.attachment(final,name:"T042-raster-"+profile+"-final-import-UNQUALIFIED_OUTPUT"))
            try Self.assertPreserved(source,final)
            try Self.assertDAString(final,value:"/Helvetica 66 Tf 0 g")
            let saved=try Self.savedAnnotation(final,page:1)
            XCTAssertEqual(saved.contents.map{Array($0.utf16)},Array(text.utf16))
            XCTAssertEqual(saved.font?.fontName,"Helvetica");XCTAssertEqual(saved.font?.pointSize,66)
            var caught:(any Error)?
            var gates=[ReviewStageVerifier.Trace]()
            XCTContext.runActivity(named:"T042-raster-"+profile+"-preserved-production-proof") { _ in
                gates=ReviewStageVerifier.recordedTracesForQualification {
                    do {try ReviewAssetService.verifySaved(final,pageIndex:1,index:0,expected:expected,annotationID:id,safePoint:{})}
                    catch {caught=error}
                }
            }
            report.append("productionProof=\(caught == nil ? "RETURNED":"REJECTED") gates=\(gates.map(\.rawValue).joined(separator:",")) errorCode=\((caught as? OperationError).map{String(describing:$0.code)} ?? "none-or-non-operation-error")")
            // A parser/consumer/metadata failure cannot count as calibration.
            // Existing product-positive bodies are unchanged; this selector
            // cannot supply their product qualification.
            if let caught {throw caught}
            guard gates.contains(.typedSingleLineProducerSelected),gates.contains(.singleLineStoredPassed),
                  gates.contains(.singleLineReferencePassed),gates.contains(.singleLineNativeAchromaticPassed),
                  gates.contains(.singleLineExpectedDrawingEntered),gates.contains(.singleLineLiteralEntered),
                  gates.contains(.singleLineLiteralPassed),!gates.contains(.maskColorFailure),!gates.contains(.maskGeometryFailure) else {
                throw OperationError(code:.verificationFailed)
            }
            report.append("requiredFullProductionProof=RETURNED selectedGlyphRaster=PASSED diagnosticComparisons=ENTERED")
            try ReviewStageVerifier.singleLineRasterDiagnosticForQualification(final,page:1,id:id,text:text,safePoint:{})
            try Self.assertPreserved(source,final)
            try Self.assertDAString(final,value:"/Helvetica 66 Tf 0 g")
            XCTAssertEqual(final,finalBefore)
            report.append("finalSHA256After=\(Self.hash(final)) finalWholeByteIdentity=\(final==finalBefore) includesMetadataLexicalAPResources=true")
            report.append("diagnosticComparisons=EXECUTED_AND_CAPTURED count=2 noProductQualification=true")
        }
    }

    nonisolated func testSingleLine36GenuineExpectedMissingQRejectsAtMandatoryProfileWithAPAndFontLoss() throws {
        try NativeExecutionLane.queue.sync {
            let text="Ada e\u{0301}",id=try XCTUnwrap(UUID(uuidString:SingleLineTypedProfileFixture.canaryID))
            // Expected object is created FIRST, from separately admitted intent
            // by the real private producer factory. No candidate getter feeds it.
            let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
            XCTAssertEqual(Array(try XCTUnwrap(expected.contents).utf16),[65,100,97,32,101,769])
            XCTAssertEqual(expected.userName,"Laurent Dubertrand")
            let original=try Self.singleLineImport(SingleLineTypedProfileFixture.canary,canary:true)
            let apLoss=try Self.singleLineProgramMutation(original,encoded:try XCTUnwrap(
                SingleLineTypedProfileFixture.programLosses.first(where:{$0.0 == "base-e"})?.1))
            let fontLoss=try Self.singleLineBaseERemap(original)
            for (name,input) in [("Q-only",original),("Q-and-AP-base-e",apLoss),("Q-and-valid-cmap-base-e",fontLoss)] {
                let changed=try ReviewFixture.mutate(input){syntax,objects,_ in
                    let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
                    guard case .reference(let selected)=items[0] else {throw OperationError(code:.verificationFailed)}
                    var a=try syntax.dictionary(items[0])
                    XCTAssertEqual(a.removeValue(forKey:Data("Q".utf8)),.number("0"))
                    objects[selected] = .dictionary(a)
                }
                try Self.assertPreserved(SingleLineTypedProfileFixture.source,changed)
                let traces=try ReviewStageVerifier.recordedTracesForQualification {
                    XCTAssertThrowsError(try ReviewAssetService.verifySaved(changed,pageIndex:1,index:0,expected:expected,
                        annotationID:id,safePoint:{}),name){error in
                        XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview,name)
                    }
                }
                // An unrelated getter/parser/native refusal cannot satisfy this.
                XCTAssertEqual(Array(traces.suffix(3)),[.typedSingleLineProducerSelected,.singleLineStoredEntered,.singleLineMissingQFailure],name)
                XCTAssertFalse(traces.contains(.singleLineStoredPassed),name)
                XCTAssertFalse(traces.contains(.singleLineReferencePassed),name)
                let receipt=XCTAttachment(string:"control=\(name) gates=\(traces.map(\.rawValue).joined(separator:","))")
                receipt.name="T042-M1-genuine-expected-"+name;receipt.lifetime = .keepAlways;add(receipt)
            }
        }
    }

    nonisolated func testSingleLine36ValidCmap142BaseERemapRequiresPositiveNativeReturnAndSeparateProofAndMaskRefusals() throws {
        try NativeExecutionLane.queue.sync {
            let text="Ada e\u{0301}",id=try XCTUnwrap(UUID(uuidString:SingleLineTypedProfileFixture.canaryID))
            let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
            var positive="UNREACHED",construction="UNREACHED",native="UNREACHED",proof="UNREACHED",mask="UNREACHED"
            var proofGates=[String](),maskGates=[String]()
            defer {
                let receipt=XCTAttachment(string:"control=valid-cmap142-GID6-to-existing-base-e-GID5 originalFullProof=\(positive) construction=\(construction) nativeConsumer=\(native) fullSavedProof=\(proof) isolatedLiteralMask=\(mask) proofGates=\(proofGates.joined(separator:",")) maskGates=\(maskGates.joined(separator:","))")
                receipt.name="T042-M2-valid-cmap142-reach";receipt.lifetime = .keepAlways;add(receipt)
            }
            let original=try Self.singleLineImport(SingleLineTypedProfileFixture.canary,canary:true)
            positive="ENTERED"
            try ReviewAssetService.verifySaved(original,pageIndex:1,index:0,expected:expected,annotationID:id,safePoint:{})
            try ReviewStageVerifier.singleLineLiteralForQualification(original,page:1,id:id,text:text,safePoint:{})
            positive="RETURNED"
            let changed=try Self.singleLineBaseERemap(original)
            try Self.assertPreserved(SingleLineTypedProfileFixture.source,changed)
            construction="VALID_MAPPING_CHECKED"
            add(Self.attachment(changed,name:"T042-M2-valid-cmap142-GID5"))
            // Native reopen + scalar/nonspace-box consumer MUST RETURN uncaught.
            // Failure here leaves mask UNREACHED and fails this selector.
            native="ENTERED"
            let facts=try LDUPdfNativeStage.inspect(changed,password:nil)
            let extracted=try LDUPdfNativeStage.reviewAppearanceText(changed,expectedFacts:facts,page:1,annotationIndex:0,safePoint:{true})
            XCTAssertFalse(extracted.isEmpty)
            XCTAssertEqual(Array(extracted.utf16),[65,100,97,32,233],"valid outline remap retains the same Unicode labels")
            let labeled=try Self.savedAnnotation(changed,page:1)
            XCTAssertEqual(labeled.font?.fontName,"Helvetica");XCTAssertEqual(labeled.font?.pointSize,66)
            native="RETURNED"
            proof="ENTERED"
            let proofTraces=try ReviewStageVerifier.recordedTracesForQualification {
                XCTAssertThrowsError(try ReviewAssetService.verifySaved(changed,pageIndex:1,index:0,expected:expected,
                    annotationID:id,safePoint:{}),"full saved proof must retain its font pin"){error in
                    XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview)
                }
            }
            proofGates=proofTraces.map(\.rawValue)
            XCTAssertEqual(Array(proofTraces.suffix(3)),[.typedSingleLineProducerSelected,.singleLineStoredEntered,.singleLineFontPayloadFailure])
            if proofTraces.last == .singleLineFontPayloadFailure {proof="REFUSED_AT_FONT_PIN"}
            mask="ENTERED"
            let maskTraces=try ReviewStageVerifier.recordedTracesForQualification {
                XCTAssertThrowsError(try ReviewStageVerifier.singleLineLiteralForQualification(changed,page:1,id:id,text:text,safePoint:{}),
                    "isolated literal mask, independent of font-pin rejection"){error in
                    XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview)
                }
            }
            maskGates=maskTraces.map(\.rawValue)
            XCTAssertTrue(maskTraces.contains(.singleLineLiteralEntered))
            let maskRefused=maskTraces.contains(.maskGeometryFailure) || maskTraces.contains(.maskColorFailure)
            XCTAssertTrue(maskRefused,"a parser/consumer/blank refusal is not mapping-loss mask evidence")
            if maskRefused {mask="REFUSED_AT_LITERAL_MASK"}
        }
    }

    /// Owned post-import stream mutation, preserving Flate and correcting only
    /// its actual encoded Length. No production resource rewrite.
    nonisolated private static func singleLineProgramMutation(_ original:Data,encoded:Data)throws->Data {
        try ReviewFixture.mutate(original){syntax,objects,_ in
            let pages=try syntax.pageReferences(),a=try syntax.dictionary(try syntax.annotations(page:pages[1])[0])
            let ap=try syntax.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
            guard case .reference(let normal)?=ap[Data("N".utf8)],case .stream(var d,_)=try syntax.object(normal) else {throw OperationError(code:.verificationFailed)}
            d[Data("Length".utf8)] = .number(String(encoded.count));objects[normal] = .stream(d,encoded)
        }
    }
    /// Same existing owned FontFile2 mutation path as the acute controls. The
    /// imported font is unfiltered; lengths, graph and dictionaries stay exact.
    nonisolated private static func singleLineFontMutation(_ original:Data,_ edit:(inout Data)throws->Void)throws->Data {
        var changedFile:T035PDFReference?,editedFont:Data?
        let result=try ReviewFixture.mutate(original){syntax,objects,_ in
            let pages=try syntax.pageReferences(),a=try syntax.dictionary(try syntax.annotations(page:pages[1])[0])
            let ap=try syntax.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
            guard case .stream(let form,_)=try syntax.resolve(try XCTUnwrap(ap[Data("N".utf8)])) else {throw OperationError(code:.verificationFailed)}
            let resources=try syntax.dictionary(try XCTUnwrap(form[Data("Resources".utf8)])),fonts=try syntax.dictionary(try XCTUnwrap(resources[Data("Font".utf8)]))
            let font=try syntax.dictionary(try XCTUnwrap(fonts[Data("TT1".utf8)])),descriptor=try syntax.dictionary(try XCTUnwrap(font[Data("FontDescriptor".utf8)]))
            guard case .reference(let file)?=descriptor[Data("FontFile2".utf8)],case .stream(let d,var bytes)=try syntax.object(file),
                  d == [Data("Length".utf8):.number("7284"),Data("Length1".utf8):.number("7284")],bytes.count==7284 else {throw OperationError(code:.verificationFailed)}
            try edit(&bytes)
            guard bytes.count==7284 else {throw OperationError(code:.verificationFailed)}
            objects[file] = .stream(d,bytes)
            changedFile=file;editedFont=bytes
        }
        // Independently re-read constructed final bytes. The only semantic
        // object delta may be this payload; font labels/AP/metadata/edges and
        // every other resource/object/trailer value must remain identical.
        let before=try T035PDFSyntax(original),after=try T035PDFSyntax(result),file=try XCTUnwrap(changedFile),edited=try XCTUnwrap(editedFont)
        guard before.trailer==after.trailer,case .number(let count)?=before.trailer[Data("Size".utf8)],let total=Int(count),
              case .stream(let oldDictionary,_)=try before.object(file),
              case .stream(let newDictionary,let savedFont)=try after.object(file),
              oldDictionary==newDictionary,savedFont==edited else {throw OperationError(code:.verificationFailed)}
        for i in 1..<total {
            let reference=T035PDFReference(object:i,generation:0)
            if reference != file {
                guard try before.object(reference)==after.object(reference) else {throw OperationError(code:.verificationFailed)}
            }
        }
        return result
    }
    nonisolated private static func singleLineBaseERemap(_ original:Data)throws->Data {
        try singleLineFontMutation(original){bytes in
            guard Self.hash(bytes)=="e4fb53056ebe3bd360b121785c477b186fc23b497c07b0adb3660d746b04e74e" else {throw OperationError(code:.verificationFailed)}
            let before=bytes
            // Independent bounded SFNT field checks, test-owned pinned font
            // only. No native font parser, checksums or production exception.
            func word(_ data:Data,_ at:Int)throws->Int {
                guard at>=0,at+2<=data.count else {throw OperationError(code:.verificationFailed)}
                return Int(data[at])<<8 | Int(data[at+1])
            }
            let glyphCount=try word(before,224),firstCode=try word(before,5398),entryCount=try word(before,5400)
            let mapping=5402+2*(142-firstCode),baseE=5402+2*(101-firstCode)
            let format=try word(before,5392),oldGID=try word(before,mapping),baseGID=try word(before,baseE)
            let baseStart=try word(before,5684+2*5),baseEnd=try word(before,5684+2*6)
            guard glyphCount==8,firstCode==32,entryCount==140,142-firstCode<entryCount,
                  format==6,mapping==5622,oldGID==6,baseGID==5,5<glyphCount,baseStart<baseEnd else {throw OperationError(code:.verificationFailed)}
            bytes.replaceSubrange(mapping..<(mapping+2),with:Data([0,5])) // exactly 00 06 -> 00 05
            let newGID=try word(bytes,mapping),unchangedBaseGID=try word(bytes,baseE)
            guard newGID==5,newGID<glyphCount,unchangedBaseGID==newGID,
                  bytes.subdata(in:0..<mapping)==before.subdata(in:0..<mapping),
                  bytes.subdata(in:(mapping+2)..<bytes.count)==before.subdata(in:(mapping+2)..<before.count) else {throw OperationError(code:.verificationFailed)}
        }
    }

    nonisolated func testSingleLine36PostImportGlyphAndPaintDetectorsReachNativeThenLiteralMask() throws {
        try NativeExecutionLane.queue.sync {
            let id=try XCTUnwrap(UUID(uuidString:SingleLineTypedProfileFixture.canaryID)),text="Ada e\u{0301}"
            let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
            let original=try Self.singleLineImport(SingleLineTypedProfileFixture.canary,canary:true)
            try requireSingleLinePositive(original,expected:expected,id:id,text:text)
            for (name,payload) in SingleLineTypedProfileFixture.programLosses where name != "extra-BT" {
                let changed=try Self.singleLineProgramMutation(original,encoded:payload)
                try requireSingleLineLoss(changed,expected:expected,id:id,text:text,name:name,
                    fullGate:name == "invisible" ? .semanticPixelsEntered:.singleLineStoredEntered)
            }
            for mode in ["drop-acute","move-acute","replace-acute-outline"] {
                let changed=try Self.singleLineFontMutation(original){bytes in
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
                }
                try requireSingleLineLoss(changed,expected:expected,id:id,text:text,name:mode,fullGate:.singleLineFontPayloadFailure,sameUnicode:true)
            }
        }
    }
    /// Test-owned zlib vectors authored from the literal canary program.
    /// These constants are inert inputs, never production expected pixels.
    nonisolated private static var glyphCalibrationProgramLosses:[(String,Data)] { [
        ("repeat-glyph",Data(base64Encoded:"eAGFjr0KwlAMhXef4ht7h9smpW1cq7i4FQMO4iBFB6FC7Xv4zF6uOIpkSM5PTjIzMCOpahFMeF458qDaHpRxyYqwjMmkGSixEaK2wjixcbou86k1NdpZqba2lU9U7pqW/MaJou8DUcqa4vIdCJzxPTvPP/yNV7PSTNofR4pXwO+ftOENCgEtNQ==")!),
        ("text-code-substitute",Data(base64Encoded:"eAGFjjELwlAMhHd/xTe2Q1+TR9s4Ky5uxYCDOEjVQWih9n/4m308cRTJcJdc7pKZnhlJFUUw4XnjyES9PSjDkhVhGdKS5kapGqHSVhhGNk7X5XmCJqKdBbW1rXykdtdk8jsnisu1pJIQE/sSSs74np3nH/7Gq1kwk/bHkeJV4o9PWv8GJusteA==")!),
        ("extra-glyph",Data(base64Encoded:"eAGNjr0KwlAMRnef4ozt0DYpbdO1iotbMeAgDlJ1ECrUvofP7OWCiIMoGfL7nXwTPRMSohTBhPuZHTeK1VYZ5rgR5iEcaWyUrBIyrYVhZOk0TZyHVJVoY7laawsfKdw1iPzCnqQ7pWSSlyTHV0HKAd+w9ujhJ17NcjOpvzxJHil+/ZvWSuAIHz6T7o3on7fzO0o=")!),
        ("Tm-size",Data(base64Encoded:"eAGFjrEKwmAMhHef4hv7D22T0jauKi5uxYCDOEjVQahQ+x4+s39/cRTJkDsud5eRjhGJU4lgwvPKgQflZq/0U1KEqY9HmoiS10KujdAPrJ12Nsu86gptrVBb2sIHSneNJr9xJFtdArkUFdn5Cwic8B1bTz/8jVezwkyaHyXZK+D3T1r3Bg/zLUA=")!),
        ("TJ-position",Data(base64Encoded:"eAGFjjELwlAMhHd/xTe+Dm2TR9u4qri4FQMO4iBVh0KF2v/hb/bxnEUyXO6Su2SmZ0ZSRRFMeN058aTeHZVhyRNhGdKSZqKUjVBqKwwTW6frsp6giWhnldraVj5Ru2sy+YMzYXMrkikK4ZoaqSKBggt+YO/5h7/xalaZSfvjSHgX+PhN6z8aSS1b")!),
        ("cm-position",Data(base64Encoded:"eAGFjr0KwlAMhXef4hvb4bZJ9TauKi5uxYCDOEjVQahQ+x4+s5crjiIZkvOTk4x0jEiqRgQTnlcOPKg3e6WfsiJMfTJpBkqYR4JGoR9YO22b+dQWDdpapba0mQ/U7pqW/MaRYnUpCVI1FOfvQMkJ37H1/MPfeDWrzCT+OFK8Svz+SeveHJ0tYA==")!),
        ("blank-white-paint",Data(base64Encoded:"eAGFjrEKwlAMRXe/4ozt0Nfk0TauKi5uxYCDOEjVoVCh9j/8ZusTR5E73HA5uclIy4jMiiKY8Lhy4E652SvdhCZN3QxpwpSiEgqthW5g7TRNymerItpYUFvawgdK9/e23ziSrS45hYRIdv4O5JzwHVtPP/ytV7NgJvWPI9kzx/tPW/sCGyotWw==")!),
        ("alpha",Data(base64Encoded:"eAGFjr0KwlAMhXef4ht7h7ZJaRtXFRHcigEHcZD6A0KF2vfwmb1ccRTJcMKXk5OMdIxIrEoEE54X9jwoVzuln9JEmHrKTQS3KZo1QSWvhVwboR9YOm2beJS6Qlsr1OY284HSXeOSXzmQLc6BXIqK7PRtCBzxLWtPv/yNV7PCTJofR7JXwO+ftO4N1pUvbA==")!),
        ("blend-Screen",Data(base64Encoded:"eAGFjr0KwlAMhXef4ht7h7ZJaRtXFRHcigEHcZD6A0KF2vfwmb1ccRTJcMKXk5OMdIxIrEoEE54X9jwoVzuln9JEmHrKTQS3KZo1QSWvhVwboR9YOm2beJS6Qlsr1OY284HSXeOSXzmQLc6BXIqK7PRtCBzxLWtPv/yNV7PCTJofR7JXwO+ftO4N1pUvbA==")!),
    ] }

    nonisolated func testBoundedGlyphRasterProgramGeometryAndPaintLossesRequireNativeReturn() throws {
        try NativeExecutionLane.queue.sync {
            let id=try XCTUnwrap(UUID(uuidString:SingleLineTypedProfileFixture.canaryID)),text="Ada e\u{0301}"
            let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
            let original=try Self.singleLineImport(SingleLineTypedProfileFixture.canary,canary:true)
            try requireSingleLinePositive(original,expected:expected,id:id,text:text)
            for (name,payload) in Self.glyphCalibrationProgramLosses {
                var changed=try Self.singleLineProgramMutation(original,encoded:payload)
                if name == "alpha" || name == "blend-Screen" {
                    changed=try ReviewFixture.mutate(changed){syntax,objects,_ in
                        let pages=try syntax.pageReferences(),a=try syntax.dictionary(try syntax.annotations(page:pages[1])[0])
                        let ap=try syntax.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
                        guard case .reference(let normal)?=ap[Data("N".utf8)],case .stream(var form,let encoded)=try syntax.object(normal),
                              case .dictionary(var resources)?=form[Data("Resources".utf8)] else {throw OperationError(code:.verificationFailed)}
                        resources[Data("ExtGState".utf8)] = .dictionary([Data("GS1".utf8):.dictionary([
                            Data("Type".utf8):.name(Data("ExtGState".utf8)),
                            Data("ca".utf8):.number(name == "alpha" ? "0.2":"1"),
                            Data("CA".utf8):.number(name == "alpha" ? "0.2":"1"),
                            Data("BM".utf8):.name(Data((name == "alpha" ? "Normal":"Screen").utf8))])])
                        form[Data("Resources".utf8)] = .dictionary(resources);objects[normal] = .stream(form,encoded)
                    }
                }
                try requireSingleLineLoss(changed,expected:expected,id:id,text:text,name:name,
                    fullGate:name == "blank-white-paint" || name == "blend-Screen" ? .semanticPixelsEntered:.singleLineStoredEntered)
            }
            let bboxLoss=try ReviewFixture.mutate(original){syntax,objects,_ in
                let pages=try syntax.pageReferences(),a=try syntax.dictionary(try syntax.annotations(page:pages[1])[0])
                let ap=try syntax.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
                guard case .reference(let normal)?=ap[Data("N".utf8)],case .stream(var form,let encoded)=try syntax.object(normal) else {throw OperationError(code:.verificationFailed)}
                form[Data("BBox".utf8)] = .array([0,0,190,70].map{.number(String($0))})
                objects[normal] = .stream(form,encoded)
            }
            try requireSingleLineLoss(bboxLoss,expected:expected,id:id,text:text,name:"BBox-scale")
        }
    }

    nonisolated func testBoundedGlyphRasterExactFontMetricsHintsResourceUnicodeAndRectProofsRemainMandatory() throws {
        try NativeExecutionLane.queue.sync {
            let id=try XCTUnwrap(UUID(uuidString:SingleLineTypedProfileFixture.canaryID)),text="Ada e\u{0301}"
            let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
            let original=try Self.singleLineImport(SingleLineTypedProfileFixture.canary,canary:true)
            try requireSingleLinePositive(original,expected:expected,id:id,text:text)
            // Well-formed tiny hmtx/CVT changes retain glyph labels and Unicode.
            // Exact font refusal is mandatory; no pixel-sensitivity claim for a
            // one-unit metric/hint change below the existing sampling threshold.
            for (name,offset) in [("hmtx6-one-unit",5373),("cvt-hint-one-unit",1481)] {
                let changed=try Self.singleLineFontMutation(original){bytes in
                    guard Self.hash(bytes)=="e4fb53056ebe3bd360b121785c477b186fc23b497c07b0adb3660d746b04e74e" else {throw OperationError(code:.verificationFailed)}
                    let before=bytes;bytes[offset] ^= 1
                    guard bytes.enumerated().filter({$0.element != before[$0.offset]}).map(\.offset)==[offset] else {throw OperationError(code:.verificationFailed)}
                }
                let facts=try LDUPdfNativeStage.inspect(changed,password:nil)
                let extracted=try LDUPdfNativeStage.reviewAppearanceText(changed,expectedFacts:facts,page:1,annotationIndex:0,safePoint:{true})
                XCTAssertEqual(Array(extracted.utf16),[65,100,97,32,233])
                let gates=try ReviewStageVerifier.recordedTracesForQualification {
                    XCTAssertThrowsError(try ReviewAssetService.verifySaved(changed,pageIndex:1,index:0,expected:expected,annotationID:id,safePoint:{}),name){error in
                        XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview,name)
                    }
                }
                XCTAssertEqual(gates.last,.singleLineFontPayloadFailure,name)
                let a=XCTAttachment(string:"control=\(name) nativeScalarAndBoxConsumer=RETURNED exactFontPin=\(gates.last?.rawValue ?? "UNREACHED") isolatedMask=NOT_CLAIMED tinyChangeBelowFiniteSensitivityPossible=true")
                a.name="T042-glyph-exact-font-"+name;a.lifetime = .keepAlways;add(a)
            }
            for mode in ["Widths","font-label","font-role-alias","font-resource-alias","Contents-composed","Rect"] {
                let changed=try ReviewFixture.mutate(original){syntax,objects,_ in
                    func k(_ s:String)->Data {Data(s.utf8)}
                    let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
                    guard case .reference(let selected)=items[0] else {throw OperationError(code:.verificationFailed)}
                    var a=try syntax.dictionary(items[0])
                    if mode == "Contents-composed" {a[k("Contents")] = .string(Data([0xfe,0xff,0,65,0,100,0,97,0,32,0,233]));objects[selected] = .dictionary(a);return}
                    if mode == "Rect" {a[k("Rect")] = .array([40,150,250,220].map{.number(String($0))});objects[selected] = .dictionary(a);return}
                    let ap=try syntax.dictionary(try XCTUnwrap(a[k("AP")]))
                    guard case .reference(let normal)?=ap[k("N")],case .stream(var form,let encoded)=try syntax.object(normal),
                          case .dictionary(var resources)?=form[k("Resources")],case .dictionary(var fonts)?=resources[k("Font")],
                          case .reference(let fontRef)?=fonts[k("TT1")] else {throw OperationError(code:.verificationFailed)}
                    var font=try syntax.dictionary(.reference(fontRef))
                    if mode == "Widths" {
                        guard case .array(var widths)?=font[k("Widths")],widths.count==111,widths[110] == .number("556") else {throw OperationError(code:.verificationFailed)}
                        widths[110] = .number("555");font[k("Widths")] = .array(widths);objects[fontRef] = .dictionary(font)
                    } else if mode == "font-label" {
                        font[k("BaseFont")] = .name(k("AAAAAA+Courier"));objects[fontRef] = .dictionary(font)
                    } else if mode == "font-role-alias" {
                        guard case .reference(let descriptorRef)?=font[k("FontDescriptor")],case .dictionary(let spaces)?=resources[k("ColorSpace")],
                              case .array(let cs)?=spaces[k("CS1")],cs.count==2 else {throw OperationError(code:.verificationFailed)}
                        var descriptor=try syntax.dictionary(.reference(descriptorRef));descriptor[k("FontFile2")] = cs[1]
                        objects[descriptorRef] = .dictionary(descriptor)
                    } else {
                        // Correct original pixels with an added alias edge must
                        // still fail the exact role/resource closure proof.
                        fonts[k("TT1Twin")] = fonts[k("TT1")];resources[k("Font")] = .dictionary(fonts)
                        form[k("Resources")] = .dictionary(resources);objects[normal] = .stream(form,encoded)
                    }
                }
                try Self.assertPreserved(SingleLineTypedProfileFixture.source,changed)
                // Full closed saved-byte predicate rejects before reference,
                // consumer or expected drawing. No isolated raster claim for
                // metadata/alias/Rect, whose normalized carrier can look equal.
                let gates=try ReviewStageVerifier.recordedTracesForQualification {
                    XCTAssertThrowsError(try ReviewStageVerifier.singleLineAppearance(changed,page:1,index:0,id:id,
                        bounds:CGRect(x:40,y:150,width:200,height:70),text:text,fontName:"Helvetica",fontSize:66,safePoint:{}),mode){error in
                        XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview,mode)
                    }
                }
                XCTAssertEqual(gates,[.singleLineStoredEntered],mode)
                let a=XCTAttachment(string:"control=\(mode) constructor=RETURNED closedSavedPredicate=REFUSED_BEFORE_STORED_PASSED gates=\(gates.map(\.rawValue)) nativeConsumerAndIsolatedMask=NOT_CLAIMED")
                a.name="T042-glyph-exact-structure-"+mode;a.lifetime = .keepAlways;add(a)
            }
        }
    }

    nonisolated func testSingleLine36RequestReferenceCannotFollowCandidateFontBaselineOrMark() throws {
        try NativeExecutionLane.queue.sync {
            let box=CGRect(x:40,y:150,width:200,height:70),text="Ada e\u{0301}"
            let p=try ReviewStageVerifier.proposedTypedSingleLineReference(text:text,fontName:"Helvetica",fontSize:66,bounds:box,safePoint:{})
            try ReviewStageVerifier.singleLineReferenceForQualification(p)
            XCTAssertEqual(try ReviewStageVerifier.singleLineGlyphRasterForQualification(p).count,256*256*4)
            let wrongBaseline=ReviewStageVerifier.ProposedTypedSingleLineReference(requestedUTF16:p.requestedUTF16,
                baseline:CGPoint(x:p.baseline.x,y:p.baseline.y+1),width:p.width,ascent:p.ascent,descent:p.descent,leading:p.leading,glyphs:p.glyphs)
            var glyphs=p.glyphs;let last=try XCTUnwrap(glyphs.last)
            glyphs[glyphs.count-1] = .init(backingIndex:last.backingIndex,trustedFontGlyph:last.trustedFontGlyph,
                position:last.position,advance:last.advance,outline:nil)
            let wrongMark=ReviewStageVerifier.ProposedTypedSingleLineReference(requestedUTF16:p.requestedUTF16,baseline:p.baseline,
                width:p.width,ascent:p.ascent,descent:p.descent,leading:p.leading,glyphs:glyphs)
            var wrongBacking=p.glyphs
            wrongBacking[wrongBacking.count-1] = .init(backingIndex:3,trustedFontGlyph:last.trustedFontGlyph,
                position:last.position,advance:last.advance,outline:last.outline)
            var wrongOrder=p.glyphs;wrongOrder.swapAt(0,1)
            var wrongAdvance=p.glyphs
            wrongAdvance[wrongAdvance.count-1] = .init(backingIndex:last.backingIndex,trustedFontGlyph:last.trustedFontGlyph,
                position:last.position,advance:CGSize(width:last.advance.width+1,height:0),outline:last.outline)
            let bad:[(String,ReviewStageVerifier.ProposedTypedSingleLineReference)]=[
                ("baseline",wrongBaseline),("mark-path-witness",wrongMark),
                ("Unicode-backing",.init(requestedUTF16:[65,100,97,32,233],baseline:p.baseline,width:p.width,
                    ascent:p.ascent,descent:p.descent,leading:p.leading,glyphs:p.glyphs)),
                ("backing-index",.init(requestedUTF16:p.requestedUTF16,baseline:p.baseline,width:p.width,
                    ascent:p.ascent,descent:p.descent,leading:p.leading,glyphs:wrongBacking)),
                ("glyph-order",.init(requestedUTF16:p.requestedUTF16,baseline:p.baseline,width:p.width,
                    ascent:p.ascent,descent:p.descent,leading:p.leading,glyphs:wrongOrder)),
                ("advance-witness",.init(requestedUTF16:p.requestedUTF16,baseline:p.baseline,width:p.width,
                    ascent:p.ascent,descent:p.descent,leading:p.leading,glyphs:wrongAdvance)),
                ("metric-witness",.init(requestedUTF16:p.requestedUTF16,baseline:p.baseline,width:p.width,
                    ascent:p.ascent+1,descent:p.descent,leading:p.leading,glyphs:p.glyphs))]
            for (name,request) in bad {
                let gates=try ReviewStageVerifier.recordedTracesForQualification {
                    XCTAssertThrowsError(try ReviewStageVerifier.singleLineGlyphRasterForQualification(request),name){error in
                        XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview,name)
                    }
                }
                XCTAssertTrue(gates.isEmpty,name+" must refuse before expectedDrawing, not after raster comparison")
                let a=XCTAttachment(string:"wrongRequest=\(name) canonicalWitness=REFUSED expectedDrawing=UNREACHED gates=\(gates.map(\.rawValue))")
                a.name="T042-reference-independence-"+name;a.lifetime = .keepAlways;add(a)
            }
            for (name,font,size,input) in [("font","Courier",66.0,text),("size","Helvetica",65.0,text),
                ("composed","Helvetica",66.0,"Ada é"),("mark-omitted","Helvetica",66.0,"Ada e")] {
                let gates=try ReviewStageVerifier.recordedTracesForQualification {
                    XCTAssertThrowsError(try ReviewStageVerifier.proposedTypedSingleLineReference(text:input,fontName:font,fontSize:size,bounds:box,safePoint:{}),name){error in
                        XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview,name)
                    }
                }
                XCTAssertTrue(gates.isEmpty,name+" request admission before expectedDrawing")
            }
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

    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    nonisolated private static func plainAda43Intent()->LDUPdfSDKReviewMetadata {
        LDUPdfSDKReviewMetadata(singleLineText:"Ada",fontName:"Helvetica",fontSize:66,producerAuthor:"Laurent Dubertrand")
    }
    nonisolated private static func plainAda43Import(_ capture:PlainAda43ProfileFixture.Capture,
                                                    raw:Data,metadata:LDUPdfSDKReviewMetadata)throws->Data {
        let bounds:[NSNumber]=[40,150,240,220]
        let facts=try LDUPdfNativeStage.inspect(capture.source,password:nil)
        let observation=try LDUPdfNativeStage.observeSDKReview(capture.source,candidate:raw,page:1,
            annotationID:capture.annotationID,subtype:"FreeText",bounds:bounds,metadata:metadata,safePoint:{true})
        return try LDUPdfNativeStage.applySDKReview(capture.source,expectedFacts:facts,candidate:raw,observation:observation,
            page:1,annotationID:capture.annotationID,subtype:"FreeText",bounds:bounds,metadata:metadata,safePoint:{true})
    }
    /// Both retained positives must return before ANY paired closure controls.
    /// Expected private producer objects precede candidate access, from intent.
    nonisolated private func requireBothPlainAda43Positives()throws {
        for (name,annotationID) in [("infoIDs","D29947DE-4008-4899-A2CE-902BF9B4A290"),
            ("apLoss","7202336C-BED8-473D-BEAF-F19631A29F90")] {
            let id=try XCTUnwrap(UUID(uuidString:annotationID))
            let expected=try ReviewAssetService.typedExpectedForQualification(text:"Ada",annotationID:id)
            let capture=name == "infoIDs" ? PlainAda43ProfileFixture.infoIDs:PlainAda43ProfileFixture.apLoss
            XCTAssertEqual(capture.annotationID,annotationID)
            XCTAssertEqual(Self.hash(capture.source),capture.sourceSHA256)
            XCTAssertEqual(Self.hash(capture.raw),capture.rawSHA256)
            XCTAssertEqual(Self.hash(try Native40GateFixture.archive(capture.raw)),capture.archiveSHA256)
            let final=try Self.plainAda43Import(capture,raw:capture.raw,metadata:Self.plainAda43Intent())
            try Self.assertPreserved(capture.source,final)
            try Self.assertDAString(final,value:"/Helvetica 66 Tf 0 g")
            let saved=try Self.savedAnnotation(final,page:1)
            XCTAssertEqual(saved.font?.fontName,"Helvetica");XCTAssertEqual(saved.font?.pointSize,66)
            XCTAssertEqual(saved.contents.map{Array($0.utf16)},[65,100,97])
            XCTAssertEqual(saved.userName,"Laurent Dubertrand")
            let before=try T035PDFSyntax(capture.source),after=try T035PDFSyntax(final)
            XCTAssertEqual(before.trailer[Data("ID".utf8)],after.trailer[Data("ID".utf8)])
            // Object numbers are local to each serialization; compare the
            // actual Info dictionary, retaining the full conservation proof above.
            if let originalInfo=before.trailer[Data("Info".utf8)] {
                let savedInfo=try XCTUnwrap(after.trailer[Data("Info".utf8)])
                XCTAssertEqual(try before.dictionary(originalInfo),try after.dictionary(savedInfo))
            } else {XCTAssertNil(after.trailer[Data("Info".utf8)])}
            let pages=try after.pageReferences(),items=try after.annotations(page:pages[1])
            let selected=try after.dictionary(try XCTUnwrap(items.last))
            func k(_ s:String)->Data {Data(s.utf8)}
            XCTAssertNil(selected[k("AAPL:AKExtras")]);XCTAssertEqual(selected[k("Q")],.number("0"))
            let ap=try after.dictionary(try XCTUnwrap(selected[k("AP")]))
            guard case .reference(let normal)?=ap[k("N")],case .stream(let form,let encoded)=try after.object(normal) else {throw OperationError(code:.verificationFailed)}
            let resources=try after.dictionary(try XCTUnwrap(form[k("Resources")]))
            let fonts=try after.dictionary(try XCTUnwrap(resources[k("Font")]))
            guard case .reference(let fontRef)?=fonts[k("TT1")] else {throw OperationError(code:.verificationFailed)}
            let font=try after.dictionary(.reference(fontRef))
            guard case .reference(let descriptorRef)?=font[k("FontDescriptor")] else {throw OperationError(code:.verificationFailed)}
            let descriptor=try after.dictionary(.reference(descriptorRef))
            guard case .reference(let file)?=descriptor[k("FontFile2")],case .stream(let fd,let payload)=try after.object(file) else {throw OperationError(code:.verificationFailed)}
            let spaces=try after.dictionary(try XCTUnwrap(resources[k("ColorSpace")]))
            guard case .array(let cs)?=spaces[k("CS1")],cs.count==2,case .reference(let icc)=cs[1],
                  case .stream(let profile,let iccBytes)=try after.object(icc) else {throw OperationError(code:.verificationFailed)}
            XCTAssertEqual(Set([normal,fontRef,descriptorRef,file,icc]).count,5)
            XCTAssertEqual(fd,[k("Length"):.number("6488"),k("Length1"):.number("6488")])
            XCTAssertEqual(encoded,capture.raw.subdata(in:capture.apRange))
            XCTAssertEqual(payload,capture.raw.subdata(in:capture.fontRange))
            XCTAssertEqual(iccBytes,capture.raw.subdata(in:capture.iccRange))
            XCTAssertEqual(Self.hash(payload),"d732c70c6f2022facf2fd2bf02478f136566a4349bbbeb5dfb78899d2ddd99a7")
            XCTAssertEqual(Self.hash(try after.decodedStream(encoded,dictionary:form)),"8f35c8c09b378c2198887ea3c2d532dc7fb3aad741f1e58daaecb610441b5405")
            XCTAssertEqual(Self.hash(try after.decodedStream(iccBytes,dictionary:profile)),"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e")
            try requireSingleLinePositive(final,expected:expected,id:id,text:"Ada")
            try ReviewStageVerifier.typedAppearance(final,page:1,index:0,id:id,bounds:expected.bounds,text:"Ada",fontName:"Helvetica",fontSize:66,safePoint:{})
            add(Self.attachment(final,name:"T042-plain-Ada43-"+capture.name+"-full-positive"))
            XCTAssertEqual(Self.hash(capture.source),capture.sourceSHA256);XCTAssertEqual(Self.hash(capture.raw),capture.rawSHA256)
        }
    }
    nonisolated func testPlainAda43BothActualCapturesRequireFullGenuinePositive() throws {
        try NativeExecutionLane.queue.sync {try requireBothPlainAda43Positives()}
    }
    nonisolated func testPlainAda43PhysicalDescriptorTextAndAliasClosureRequiresBothPositives() throws {
        try NativeExecutionLane.queue.sync {
            try requireBothPlainAda43Positives()
            for capture in PlainAda43ProfileFixture.captures {
                let raw=capture.raw,intent=Self.plainAda43Intent()
                var losses=[(String,Data)]()
                func slot(_ name:String,_ index:Int,_ token:Data)throws {
                    losses.append((name,try TextBoxSquareProfileFixture.slot(raw,index,token:token)))
                }
                let descriptorLosses:[(String,Int,Data)]=[
                    ("descriptor-options-bit",158,Data([0x12,0x80,0,0,1])),
                    ("descriptor-options-zero",158,Data([0x12,0,0,0,0])),
                    ("descriptor-options-wide",158,Data([0x13,0,0,0,0,0x80,0,0,0])),
                    ("descriptor-options-Boolean",158,Data([9])),("descriptor-options-null",158,Data([0x80,0])),
                    ("descriptor-class",157,Data([0x80,35])),("descriptor-attributes",159,Data([0x80,18])),
                    ("size-integer",147,Data([0x10,66])),("size-Boolean",147,Data([9])),
                    ("all-shared-size65",147,Data([0x23,0x40,0x50,0x40,0,0,0,0,0])),
                    ("typing-font-clone",194,Data([0x80,26])),("attributed-font-is-typing",119,Data([0x80,41])),
                    ("text-wrong",110,try CircleProfileFixture.ascii("Bob")),
                    ("text-canary",110,try TextBoxSquareProfileFixture.token(FreshCanary43ProfileFixture.raw,110)),
                    ("null-text",110,Data([0x80,0])),("color-type",128,Data([9]))]
                for (name,index,token) in descriptorLosses {try slot(name,index,token)}
                for (name,index,value) in [("descriptor-class-name",173,"NSObject"),("descriptor-class-chain",175,"NSObject"),
                    ("unknown-URL",155,"NSFontURLAttribute"),("descriptor-name-URL",169,"NSFontURLAttribute"),
                    ("font-name",153,"Courier"),("private-author",66,"Other author"),
                    ("private-UUID-equals-public",65,capture.annotationID)] {
                    try slot(name,index,try CircleProfileFixture.ascii(value))
                }
                for index in [98,184] {
                    var rtf=try TextBoxSquareProfileFixture.token(raw,index);rtf[rtf.count-2] ^= 1
                    try slot("RTF-\(index)",index,rtf)
                }
                try slot("canary-main-RTF",98,try TextBoxSquareProfileFixture.token(FreshCanary43ProfileFixture.raw,98))
                var font=try TextBoxSquareProfileFixture.token(raw,141)
                XCTAssertEqual(font[10],42);font[10]=41;try slot("NSHasWidth-true",141,font)
                font[10]=45;try slot("NSHasWidth-integer-zero",141,font)
                for index in PlainAda43ProfileFixture.unusedSlots {
                    let original=try TextBoxSquareProfileFixture.token(raw,index)
                    let other=original == Data([8]) ? Data([9]):original == Data([9]) ? Data([8]):
                        original == Data([0x80,0]) ? Data([0x80,27]):Data([0x80,0])
                    try slot("unused-reachable-witness-\(index)",index,other)
                    try slot("unused-container-\(index)",index,Data([0xa0]))
                    try slot("unused-unknownUID-\(index)",index,Data([0x80,43]))
                }
                for mode in ["logicalCount","extraUnused","splitSharedSize","typingFontPhysicalClone","cycle"] {
                    let changed=try FreshCanary43ProfileFixture.rebuilding(raw){tokens in
                        switch mode {
                        case "logicalCount":tokens[10][2]=44;tokens[10].append(47)
                        case "extraUnused":tokens.append(Data([8]))
                        case "splitSharedSize":tokens.append(tokens[147]);tokens[202][5]=213
                        case "typingFontPhysicalClone":tokens.append(tokens[202]);tokens[10][44]=213
                        default:tokens[164]=Data([0xa2,164,151])
                        }
                    }
                    losses.append((mode,changed))
                }
                let binary=try Native40GateFixture.archive(raw)
                for (name,index,value) in [("referenceWidth",binary.count-25,UInt8(2)),
                    ("offsetWidth",binary.count-26,UInt8(1)),("offsetTable",2279+3,UInt8(binary[2279+3]^1))] {
                    var changed=binary;changed[index]=value
                    losses.append((name,try Native40GateFixture.replacingArchive(raw,with:changed)))
                }
                let annotationObject=capture.name == "infoIDs" ? 9:10
                let apObject=annotationObject+1,fontObject=annotationObject+3
                // Public marker/type and early AP-resource controls remain
                // input refusals, separately from post-import glyph detectors.
                losses.append(("missing-public-Q-mark",try Self.currentDAObjectLiteral(raw,object:annotationObject,old:"/Q 0",new:"")))
                losses.append(("public-Q-ScalarType",try Self.currentDAObjectLiteral(raw,object:annotationObject,old:"/Q 0",new:"/Q 0.0")))
                losses.append(("early-AP-font-resource",try Self.currentDAObjectLiteral(raw,object:apObject,old:"/TT1",new:"/TT2")))
                losses.append(("actual-font-width",try Self.currentDAObjectLiteral(raw,object:fontObject,old:"667",new:"668")))
                for (name,changed) in losses {
                    XCTAssertNotEqual(changed,raw,name)
                    // Constructors are outside Throws. This is private input
                    // closure only; no font-pin refusal is called raster proof.
                    XCTAssertThrowsError(try Self.plainAda43Import(capture,raw:changed,metadata:intent),name){error in
                        let code=ReviewStageVerifier.failure(error).code
                        if name == "referenceWidth" {XCTAssertTrue(code == .resourceLimit || code == .fidelityRequiresReview,name)}
                        else {XCTAssertEqual(code,.fidelityRequiresReview,name)}
                    }
                }
                let receipt=XCTAttachment(string:"capture=\(capture.name) bothFullPositives=RETURNED constructedPrivateControls=\(losses.count) attribution=PRIVATE_INPUT_CLOSURE rasterSensitivity=NOT_CLAIMED")
                receipt.name="T042-plain-Ada43-private-closure";receipt.lifetime = .keepAlways;add(receipt)
            }
        }
    }
    nonisolated func testPlainAda43CurrentSourceCandidatePageSessionRevisionBindingsRemainRequired() throws {
        try NativeExecutionLane.queue.sync {
            try requireBothPlainAda43Positives()
            for capture in PlainAda43ProfileFixture.captures {
                let source=capture.source,raw=capture.raw,id=capture.annotationID,intent=Self.plainAda43Intent(),bounds:[NSNumber]=[40,150,240,220]
                let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:"FreeText",bounds:bounds,metadata:intent,safePoint:{true})
                func apply(_ s:Data,_ c:Data,_ page:Int,_ nm:String,_ box:[NSNumber],_ metadata:LDUPdfSDKReviewMetadata?)throws->Data {
                    try LDUPdfNativeStage.applySDKReview(s,expectedFacts:LDUPdfNativeStage.inspect(s,password:nil),candidate:c,
                        observation:observation,page:page,annotationID:nm,subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
                }
                let otherSource=try ReviewFixture.mutate(source){_,_,trailer in trailer[Data("WrongSource".utf8)] = .number("1")}
                let otherCandidate=try TextBoxSquareProfileFixture.slot(raw,65,token:try CircleProfileFixture.ascii("A3E72C7D-0F13-4BB4-99DE-9156DDF6DF52"))
                XCTAssertThrowsError(try apply(otherSource,raw,1,id,bounds,intent),"source bytes")
                XCTAssertThrowsError(try apply(source,otherCandidate,1,id,bounds,intent),"candidate bytes")
                XCTAssertThrowsError(try apply(source,raw,0,id,bounds,intent),"page")
                XCTAssertThrowsError(try apply(source,raw,1,UUID().uuidString,bounds,intent),"identity")
                XCTAssertThrowsError(try apply(source,raw,1,id,[40,150,241,220],intent),"bounds")
                XCTAssertThrowsError(try apply(source,raw,1,id,bounds,nil),"no nil fallback")
                for metadata in [LDUPdfSDKReviewMetadata(singleLineText:"Ada",fontName:"Helvetica",fontSize:65,producerAuthor:"Laurent Dubertrand"),
                    LDUPdfSDKReviewMetadata(singleLineText:"Ada",fontName:"Courier",fontSize:66,producerAuthor:"Laurent Dubertrand"),
                    LDUPdfSDKReviewMetadata(singleLineText:"Ada e\u{0301}",fontName:"Helvetica",fontSize:66,producerAuthor:"Laurent Dubertrand"),
                    LDUPdfSDKReviewMetadata(singleLineText:"Ada",fontName:"Helvetica",fontSize:66,producerAuthor:"Other author"),
                    LDUPdfSDKReviewMetadata(text:"Ada",fontName:"Helvetica",fontSize:66)] {
                    XCTAssertThrowsError(try apply(source,raw,1,id,bounds,metadata),"immutable observation metadata")
                    XCTAssertThrowsError(try Self.plainAda43Import(capture,raw:raw,metadata:metadata),"independent closed intent")
                }
                let f=try Fixture(bytes:source),hash=Self.hash(source),context=try f.context(),manifest=PageManifest(pageIDs:f.pages)
                for mode in ["operation","session","revision","page"] {
                    let command=ReviewCommand.placeVisualSignature(pageID:mode == "page" ? PageID(rawValue:UUID()):f.pages[1],
                        annotationID:UUID(),bounds:.init(x:40,y:150,width:200,height:70),mark:.typed(text:"Ada",fontName:"Helvetica"))
                    let op=OperationRequest(operationID:UUID(),sessionID:f.session,expectedRevisionID:f.revision,command:.review(command:command),idempotencyKey:UUID())
                    let descriptor=WorkerSourceDescriptor(operationID:mode == "operation" ? UUID():op.operationID,
                        sessionID:mode == "session" ? SessionID(rawValue:UUID()):f.session,
                        revision:.init(revisionID:mode == "revision" ? RevisionID(rawValue:UUID()):f.revision,contentHash:hash),
                        identity:.init(resourceIdentifier:Data((0..<16).map{UInt8($0)}),contentHash:hash),byteCount:Int64(source.count))
                    let facts=try LDUPdfNativeStage.inspect(source,password:nil)
                    let inspection=FoundationStageInspection(source:descriptor,permissions:f.permissions(),securityRevision:-1,
                        authoredPermissions:(facts["authoredPermissions"] as? NSNumber)?.uint32Value ?? 0,signatureCount:0,certificationPermissions:[],pageCount:2)
                    var captures=0
                    XCTAssertThrowsError(try ReviewAssetService.mutate(source,operation:op,source:descriptor,manifest:manifest,inspection:inspection,
                        context:context,captureCandidate:{_ in captures+=1},safePoint:{}),mode){error in
                        XCTAssertEqual((error as? OperationError)?.code,.revisionConflict,mode)
                    }
                    XCTAssertEqual(captures,0,mode)
                }
                XCTAssertEqual(Self.hash(source),capture.sourceSHA256)
            }
        }
    }

    nonisolated func testSelectedDAAdapterKeepsExactCanaryFontAndBindsIntendedMetadata() throws {
        try NativeExecutionLane.queue.sync {
            // Approved migration: genuine CURRENT single-line36 capture and
            // independent immutable intent; expected precedes candidate access.
            let text="Ada e\u{0301}",id=SingleLineTypedProfileFixture.canaryID,box:[NSNumber]=[40,150,240,220]
            let uuid=try XCTUnwrap(UUID(uuidString:id))
            let expected=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:uuid)
            let metadata=LDUPdfSDKReviewMetadata(singleLineText:text,fontName:"Helvetica",fontSize:66,producerAuthor:"Laurent Dubertrand")
            let source=SingleLineTypedProfileFixture.source,raw=SingleLineTypedProfileFixture.canary
            XCTAssertEqual(Self.hash(source),SingleLineTypedProfileFixture.sourceSHA256)
            XCTAssertEqual(Self.hash(raw),SingleLineTypedProfileFixture.canarySHA256)
            let facts=try LDUPdfNativeStage.inspect(source,password:nil)
            let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:"FreeText",
                bounds:box,metadata:metadata,safePoint:{true})
            func apply(_ bytes:Data,_ intended:LDUPdfSDKReviewMetadata?,_ observed:LDUPdfSDKReviewObservation)throws->Data {
                try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observed,page:1,
                    annotationID:id,subtype:"FreeText",bounds:box,metadata:intended,safePoint:{true})
            }
            func qualified(_ bytes:Data)throws {
                try Self.assertPreserved(source,bytes)
                try Self.assertDAString(bytes,value:"/Helvetica 66 Tf 0 g")
                let saved=try Self.savedAnnotation(bytes,page:1)
                XCTAssertEqual(saved.font?.fontName,"Helvetica");XCTAssertEqual(saved.font?.pointSize,66)
                XCTAssertEqual(saved.contents.map{Array($0.utf16)},[65,100,97,32,101,769])
                try requireSingleLinePositive(bytes,expected:expected,id:uuid,text:text)
                try ReviewStageVerifier.typedAppearance(bytes,page:1,index:0,id:uuid,bounds:expected.bounds,
                    text:text,fontName:"Helvetica",fontSize:66,safePoint:{})
            }
            let result=try apply(raw,metadata,observation)
            try qualified(result) // Full genuine proof + independent glyph method BEFORE mutants.
            XCTAssertThrowsError(try apply(raw,nil,observation),"nil metadata")
            for changed in [LDUPdfSDKReviewMetadata(singleLineText:text,fontName:"Helvetica",fontSize:12,producerAuthor:"Laurent Dubertrand"),
                LDUPdfSDKReviewMetadata(singleLineText:text,fontName:"Courier",fontSize:66,producerAuthor:"Laurent Dubertrand"),
                LDUPdfSDKReviewMetadata(singleLineText:"Ada é",fontName:"Helvetica",fontSize:66,producerAuthor:"Laurent Dubertrand"),
                LDUPdfSDKReviewMetadata(singleLineText:text,fontName:"Helvetica",fontSize:66,producerAuthor:"Other author"),
                LDUPdfSDKReviewMetadata(text:text,fontName:"Helvetica",fontSize:66),LDUPdfSDKReviewMetadata(inkOpacity:0.5)] {
                XCTAssertThrowsError(try apply(raw,changed,observation),"immutable font/text/opacity/author/producer metadata")
            }
            let proper=try Self.capturedDA(raw,replacement:"(/Helvetica 66 Tf 0 g)")
            let properObservation=try LDUPdfNativeStage.observeSDKReview(source,candidate:proper,page:1,annotationID:id,
                subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
            try qualified(try apply(proper,metadata,properObservation))
            var controls=0
            func refuseObserved(_ changed:Data,_ name:String)throws {
                XCTAssertNotEqual(changed,raw,name)
                // Observation must return outside Throws; then check BOTH the
                // old byte binding and a fresh same-byte importer rejection.
                let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:changed,page:1,annotationID:id,
                    subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
                XCTAssertThrowsError(try apply(changed,metadata,observation),name+" bound raw bytes")
                XCTAssertThrowsError(try apply(changed,metadata,observed),name+" exact input/AP conjunction"){error in
                    XCTAssertEqual(ReviewStageVerifier.failure(error).code,.fidelityRequiresReview,name)
                }
                controls+=1
            }
            for replacement in ["null","66","/Unknown","(/Helvetica 12 Tf 0 g)","(/Helvetica 66 Tf 0 g q)",
                "(/TT1 66 Tf 0 g)","(/Helvetica 66 1 Tf 0 g)","/Helvetica#232012#2320Tf#23200#2320g"] {
                let changed=try Self.capturedDA(raw,replacement:replacement)
                try refuseObserved(changed,"DA "+replacement)
            }
            // Literal mutants of the CURRENT compressed AP, retaining its
            // actual resource/font dependencies. No old paragraph constructor.
            let programLosses:[(String,Data)]=[
                ("66 0 0 66",Data(base64Encoded:"eAGFjr0KwlAMhXef4ht7h7bJpTWuKi5uxYCDOMhVB6FC7Xv4zF5aHEWy5Jycnwx0DEieKIIJrxtHntTbg5LG6SKMKYt0AkrZCKW2QurZOBpnPtJEdGmV2soW3lO7azb5nRPF+hoopYoUl+9C4Izv2fn0w994NavMpP1RUrwD/pjTug8LUy00")!),
                ("(Ad)",Data(base64Encoded:"eAGFjr0KwlAMhXef4hvb4bZJaRvniotbMeAgDnLVQahQ+x4+s5crjiIZkvOTk8yMzEiqRgQTnlcOPKg3eyUuWRGWmEyagRJaIWgnxInB6fvMp9Y2aG+V2tpWPlG7a1ryG0eK4VISpGoozt+BkhO+Y+v5h7/xalaZSffjSPEq8fsnbXwDGXotWQ==")!),
                ("/TT1 1 Tf",Data(base64Encoded:"eAGFjrEKwkAQRHu/4pW5IsnukWRtVWzsggsWYiFRCyFCzH/4zR4nliJb7M7sMDMTPROSJopgwvPKgQf1Zq8Mc/4I85BEmoFSNkKprTCMrJ2uy3xaTUQ7q9SWtvCR2j0R+I0jxeoSKKWKFOfvQeCE79h67vDXXs0qM2l/hBSvgN8/bv0bGZgtWg==")!)
            ]
            for (name,encoded) in programLosses {
                let changed=try SingleLineTypedProfileFixture.rawProgram(raw,encoded:encoded)
                try refuseObserved(changed,"actual AP "+name)
            }
            let scaled=try SingleLineTypedProfileFixture.literal(raw,old:"40 150 240 220",new:"40 150 140 170")
            let scaledBox:[NSNumber]=[40,150,140,170]
            let scaledObservation=try LDUPdfNativeStage.observeSDKReview(source,candidate:scaled,page:1,annotationID:id,
                subtype:"FreeText",bounds:scaledBox,metadata:metadata,safePoint:{true})
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:scaled,observation:scaledObservation,
                page:1,annotationID:id,subtype:"FreeText",bounds:scaledBox,metadata:metadata,safePoint:{true}),"coherent Rect cannot scale fitted66 AP")
            for mode in ["matrix","fontProgram","fontWidth","fontAlias","nullDA","missingDA","extraCA","DR","action","widget","text"] {
                let changed:Data
                switch mode {
                case "matrix":changed=try Self.currentDAObjectLiteral(raw,object:11,old:"/BBox",new:"/Matrix [ 1 0 0 1 1 0 ] /BBox")
                case "fontAlias":changed=try Self.currentDAObjectLiteral(raw,object:11,old:"/TT1 13 0 R",new:"/TT1 13 0 R /TT2 13 0 R")
                case "fontWidth":changed=try Self.currentDAObjectLiteral(raw,object:13,old:"667",new:"668")
                case "fontProgram":
                    let marker=Data("<< /Length1 7284 >> \nstream\n".utf8)
                    let start=try XCTUnwrap(raw.range(of:marker)).upperBound
                    var loss=raw;loss[start+7283] ^= 1;changed=loss
                case "nullDA":changed=try Self.capturedDA(raw,replacement:"null")
                case "missingDA":changed=try SingleLineTypedProfileFixture.literal(raw,old:"/DA /Helvetica#232066#2320Tf#23200#2320g",new:"")
                case "extraCA":changed=try SingleLineTypedProfileFixture.literal(raw,old:"/Q 0",new:"/Q 0 /CA 0.5")
                case "DR":changed=try SingleLineTypedProfileFixture.literal(raw,old:"/Q 0",new:"/Q 0 /DR << >>")
                case "action":changed=try SingleLineTypedProfileFixture.literal(raw,old:"/Q 0",new:"/Q 0 /A << /S /JavaScript >>")
                case "widget":changed=try SingleLineTypedProfileFixture.literal(raw,old:"/FreeText",new:"/Widget")
                default:
                    changed=try SingleLineTypedProfileFixture.literal(raw,
                        old:Data([40,0xfe,0xff])+Data("\\000A\\000d\\000a\\000 \\000e\\003\\001)".utf8),
                        new:Data("<feff004100640061002000e9>".utf8))
                }
                if mode == "widget" {
                    // Deliberate subtype mismatch: only the bound-input
                    // refusal is ascribed; no successful FreeText observation.
                    XCTAssertThrowsError(try apply(changed,metadata,observation),mode+" subtype/binding")
                } else {try refuseObserved(changed,mode)}
            }
            let wrongSource=try ReviewFixture.mutate(source){_,_,trailer in trailer[Data("WrongSource".utf8)] = .number("1")}
            let wrongFacts=try LDUPdfNativeStage.inspect(wrongSource,password:nil)
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(wrongSource,expectedFacts:wrongFacts,
                candidate:raw,observation:observation,page:1,annotationID:id,subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true}),"source observation binding")
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:raw,observation:observation,
                page:0,annotationID:id,subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true}),"page binding")
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:raw,observation:observation,
                page:1,annotationID:UUID().uuidString,subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true}),"identity binding")
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:raw,observation:observation,
                page:1,annotationID:id,subtype:"FreeText",bounds:[40,150,241,220],metadata:metadata,safePoint:{true}),"bounds binding")
            XCTAssertEqual(Self.hash(source),SingleLineTypedProfileFixture.sourceSHA256)
            XCTAssertEqual(Self.hash(raw),SingleLineTypedProfileFixture.canarySHA256)
            let receipt=XCTAttachment(string:"route=CURRENT_SINGLE_LINE36 genuineFullPositive=RETURNED independentGlyph=RETURNED nameAndStringDA=RETURNED freshObservedInputRefusals=\(controls) attribution=BOUND_INPUT_AND_EXACT_PRIVATE_PUBLIC_AP_FONT_CONJUNCTION rasterSensitivity=NOT_ASCRIBED_TO_INPUT_REFUSALS")
            receipt.name="T042-current-DA-migration-reach";receipt.lifetime = .keepAlways;add(receipt)
            add(Self.attachment(result,name:"T042-selected-DA-string-native-qualification-candidate"))
        }
    }
    /// Literal, test-owned object-local mutation; retains missing-Length font
    /// bytes and rebases classic xref offsets with the existing fixture helper.
    nonisolated private static func currentDAObjectLiteral(_ raw:Data,object:Int,old:String,new:String)throws->Data {
        let header=try XCTUnwrap(raw.range(of:Data("\n\(object) 0 obj\n".utf8)))
        let end=try XCTUnwrap(raw.range(of:Data("\nendobj".utf8),in:header.upperBound..<raw.count))
        let range=try XCTUnwrap(raw.range(of:Data(old.utf8),in:header.upperBound..<end.lowerBound))
        return try SingleLineTypedProfileFixture.replacing(raw,range:range,with:Data(new.utf8))
    }
    #endif

    nonisolated func testHistoricalParagraphDACanaryRetainsStrictOrdinaryExactUTF16Refusal() throws {
        try NativeExecutionLane.queue.sync {
            let source=CapturedSDKProfileFixture.source,raw=CapturedSDKProfileFixture.typed
            XCTAssertEqual(Self.hash(source),"f8ca2d82eeb969913c293b1e468613d12098b19df4c2323e9aeefbc2040047f2")
            XCTAssertEqual(Self.hash(raw),"aa96f870b6a3d4472b69fcc7d7135c6533fa1801f547520af6c36926a7a94a56")
            let text="Ada e\u{0301}",id="C345A0CA-F077-4E1D-A2CE-1329AF6FAA50",box:[NSNumber]=[40,150,240,220]
            let uuid=try XCTUnwrap(UUID(uuidString:id))
            let metadata=LDUPdfSDKReviewMetadata(text:text,fontName:"Helvetica",fontSize:66)
            let facts=try LDUPdfNativeStage.inspect(source,password:nil)
            let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
            let result=try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:raw,observation:observation,
                page:1,annotationID:id,subtype:"FreeText",bounds:box,metadata:metadata,safePoint:{true})
            try Self.assertPreserved(source,result);try Self.assertDAString(result,value:"/Helvetica 66 Tf 0 g")
            let saved=try Self.savedAnnotation(result,page:1)
            XCTAssertEqual(saved.font?.fontName,"Helvetica");XCTAssertEqual(saved.font?.pointSize,66)
            XCTAssertEqual(saved.contents.map{Array($0.utf16)},[65,100,97,32,101,769])
            // Native consumer MUST RETURN, proving the precise legacy conflict.
            let actual=try LDUPdfNativeStage.reviewAppearanceText(result,expectedFacts:LDUPdfNativeStage.inspect(result,password:nil),
                page:1,annotationIndex:0,safePoint:{true})
            XCTAssertEqual(Array(actual.utf16),[65,100,97,32,233]);XCTAssertNotEqual(Array(actual.utf16),Array(text.utf16))
            XCTAssertThrowsError(try ReviewStageVerifier.visibleText(result,page:1,index:0,expected:text,safePoint:{})){error in
                XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview)
            }
            // Ordinary expected object deliberately retains generic dispatch.
            let expected=PDFAnnotation(bounds:CGRect(x:40,y:150,width:200,height:70),forType:.freeText,withProperties:nil)
            expected.contents=text;expected.font=try XCTUnwrap(NSFont(name:"Helvetica",size:66));expected.fontColor = .black;expected.color = .clear
            expected.userName="Laurent Dubertrand";let border=PDFBorder();border.lineWidth=0;expected.border=border
            #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
            let traces=try ReviewStageVerifier.recordedTracesForQualification {
                XCTAssertThrowsError(try ReviewAssetService.verifySaved(result,pageIndex:1,index:0,expected:expected,
                    annotationID:uuid,safePoint:{})){error in
                    XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview)
                }
            }
            XCTAssertEqual(traces.last,.semanticPixelsPassed)
            XCTAssertFalse(traces.contains(.typedSingleLineProducerSelected));XCTAssertFalse(traces.contains(.semanticPassed))
            #endif
            try Self.assertPreserved(source,result)
            XCTAssertEqual(Self.hash(source),"f8ca2d82eeb969913c293b1e468613d12098b19df4c2323e9aeefbc2040047f2")
            XCTAssertEqual(Self.hash(raw),"aa96f870b6a3d4472b69fcc7d7135c6533fa1801f547520af6c36926a7a94a56")
            let receipt=XCTAttachment(string:"historicalRoute=ORDINARY_PARAGRAPH apply=RETURNED conservation=RETURNED DAgetter=RETURNED nativeConsumer=RETURNED requestedUTF16=65,100,97,32,101,769 extractedUTF16=65,100,97,32,233 exactLegacyVisibleUTF16=REFUSED noProductReturn=true noCommitOrPublication=true historicalRED=UNCHANGED")
            receipt.name="T042-historical-DA-strict-UTF16-refusal";receipt.lifetime = .keepAlways;add(receipt)
        }
    }
    /// Test-local equal-extent DA type/value faults on the pinned object-10
    /// CURRENT single-line36 capture. Both public and private duplicate change together; xref/font/AP
    /// bytes stay literal. This is never labeled a genuine SDK STRING output.
    nonisolated private static func capturedDA(_ raw:Data,replacement:String)throws->Data {
        guard hash(raw)==SingleLineTypedProfileFixture.canarySHA256 else {throw OperationError(code:.verificationFailed)}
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

    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    nonisolated private static var drawnUnitBounds:CGRect {CGRect(x:40,y:150,width:200,height:70)}
    nonisolated private static var drawnUnitStrokes:[[PDFPoint]] {
        [[.init(x:42,y:160.5),.init(x:140,y:209.5),.init(x:238,y:160.5)]]
    }
    nonisolated private static var drawnUnitMark:ReviewVisualMark {
        .drawn(strokes:[[.init(x:1000,y:2000),.init(x:1100,y:2050),.init(x:1200,y:2000)]])
    }
    /// Independent immutable request construction; never use saved getters/AP
    /// to choose this geometry, color, width, opacity or expected object.
    nonisolated private static func drawnUnitExpected(_ id:UUID)throws->PDFAnnotation {
        let a=PDFAnnotation(bounds:drawnUnitBounds,forType:.ink,withProperties:nil)
        let path=NSBezierPath();path.move(to:.init(x:2,y:10.5));path.line(to:.init(x:100,y:59.5));path.line(to:.init(x:198,y:10.5));a.add(path)
        a.color=NSColor(srgbRed:0,green:0,blue:0,alpha:1);let border=PDFBorder();border.lineWidth=1;a.border=border
        a.userName="Laurent Dubertrand"
        guard a.setValue(id.uuidString,forAnnotationKey:.name) else {throw OperationError(code:.verificationFailed)}
        return a
    }
    nonisolated private func requireDrawnUnitPositive(_ bytes:Data,id:UUID,expected:PDFAnnotation,label:String)throws {
        let stages=try ReviewStageVerifier.recordedTracesForQualification {
            try ReviewAssetService.verifySaved(bytes,pageIndex:1,index:0,expected:expected,annotationID:id,safePoint:{})
        }
        let required:[ReviewStageVerifier.Trace]=[.newInkStoredPassed,.newInkUsedPaintPassed,.authoredSRGBPassed,
            .inkPixelsPassed,.inkReferencePassed,.inkMatchPassed,.newInkLiteralPassed,.semanticPassed]
        for gate in required {
            XCTAssertTrue(stages.contains(gate),label+" missing "+gate.rawValue)
        }
        XCTAssertEqual(stages.last,.semanticPassed,label)
        let cg=try Self.cg(bytes);var acroForm:CGPDFDictionaryRef?
        XCTAssertFalse(CGPDFDictionaryGetDictionary(try XCTUnwrap(cg.catalog),"AcroForm",&acroForm))
        // This must RETURN outside any refusal assertion, on the real native
        // carrier. Inspect its entire outer program as well as the full AP proof.
        let carrier=try LDUPdfNativeStage.reviewAppearance(bytes,expectedFacts:LDUPdfNativeStage.inspect(bytes,password:nil),
            page:1,annotationID:id.uuidString,safePoint:{true})
        let syntax=try T035PDFSyntax(carrier),pages=try syntax.pageReferences()
        XCTAssertEqual(pages.count,1)
        let page=try syntax.dictionary(.reference(pages[0])),resources=try syntax.dictionary(try XCTUnwrap(page[Data("Resources".utf8)]))
        XCTAssertEqual(Set(resources.keys),[Data("XObject".utf8)])
        let forms=try syntax.dictionary(try XCTUnwrap(resources[Data("XObject".utf8)]))
        XCTAssertEqual(Set(forms.keys),[Data("Selected".utf8)])
        let root=try syntax.dictionary(try XCTUnwrap(syntax.trailer[Data("Root".utf8)]))
        let tree=try syntax.dictionary(try XCTUnwrap(root[Data("Pages".utf8)]))
        XCTAssertNil(tree[Data("Resources".utf8)]);XCTAssertNil(tree[Data("Contents".utf8)])
        guard case .stream(let d,let raw)=try syntax.resolve(try XCTUnwrap(page[Data("Contents".utf8)])) else {throw OperationError(code:.verificationFailed)}
        let tokens=try ReviewInkPaintStyle.plainPaintTokens(syntax.decodedStream(raw,dictionary:d),safePoint:{})
        let expectedTokens:[T033ContentObserver.Token]=[.op("q"),.number(1),.number(0),.number(0),.number(1),.number(0),.number(0),.op("cm"),.name("Selected"),.op("Do"),.op("Q")]
        XCTAssertEqual(tokens,expectedTokens,"single initial-state AP carrier: no prior w/gs/paint")
        let receipt=XCTAttachment(string:"profile=captured-three-point-unit label=\(label) positive=RETURNED finalSHA256=\(Self.hash(bytes)) nativeCarrier=RETURNED outerIdentitySingleDo=CHECKED gates=\(stages.map(\.rawValue).joined(separator:",")) originalEligibility=NOT_EXTENDED")
        receipt.name="T042-drawn-unit-positive";receipt.lifetime = .keepAlways;add(receipt)
        add(Self.attachment(bytes,name:"T042-drawn-unit-"+label))
    }
    nonisolated private func requireBothDrawnUnitCaptures()throws {
        for capture in DrawnUnitPaintFixture.captures {
            let id=try XCTUnwrap(UUID(uuidString:capture.annotationID)),expected=try Self.drawnUnitExpected(id)
            let source=DrawnUnitPaintFixture.source
            XCTAssertEqual(Self.hash(source),DrawnUnitPaintFixture.sourceSHA256)
            XCTAssertEqual(Self.hash(capture.raw),capture.rawSHA256);XCTAssertEqual(Self.hash(capture.imported),capture.importedSHA256)
            let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:capture.raw,page:1,
                annotationID:id.uuidString,subtype:"Ink",bounds:[40,150,240,220],safePoint:{true})
            let applied=try LDUPdfNativeStage.applySDKReview(source,expectedFacts:LDUPdfNativeStage.inspect(source,password:nil),candidate:capture.raw,
                observation:observed,page:1,annotationID:id.uuidString,subtype:"Ink",bounds:[40,150,240,220],safePoint:{true})
            for (label,bytes) in [("retained-import",capture.imported),("current-import",applied)] {
                try Self.assertPreserved(source,bytes)
                try requireDrawnUnitPositive(bytes,id:id,expected:expected,label:capture.name+"-"+label)
            }
            let explicit=try DrawnUnitPaintFixture.program(capture.imported,replacingWith:DrawnUnitPaintFixture.explicitProgram)
            XCTAssertNotEqual(explicit,capture.imported)
            try Self.assertPreserved(source,explicit)
            try requireDrawnUnitPositive(explicit,id:id,expected:expected,label:capture.name+"-constructed-explicit-1w")
        }
    }
    nonisolated func testDrawnUnitBothActualCapturesAndCurrentNormalProducerRequireFullPositive()throws {
        try NativeExecutionLane.queue.sync {
            // This genuine normal product must return before retained captures
            // or any mutant can earn credit. No failed positive is caught.
            let f=try Fixture(),id=UUID(),expected=try Self.drawnUnitExpected(id)
            let mark=Self.drawnUnitMark,box=PDFRect(x:40,y:150,width:200,height:70)
            XCTAssertEqual(try VisualSignatureValue(mark:mark).placedStrokes(in:box),Self.drawnUnitStrokes)
            let product=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:box,mark:mark))
            XCTAssertEqual(product.signature?.mark,mark)
            XCTAssertEqual(product.baseRevisionID,f.revision);XCTAssertEqual(product.affectedPageID,f.pages[1]);XCTAssertEqual(product.annotationID,id)
            try Self.assertPreserved(f.bytes,product.bytes)
            XCTAssertEqual(Self.hash(f.bytes),DrawnUnitPaintFixture.sourceSHA256)
            try requireDrawnUnitPositive(product.bytes,id:id,expected:expected,label:"current-normal-product")
            try requireBothDrawnUnitCaptures()
        }
    }
    nonisolated private func refuseDrawnUnit(_ changed:Data,original:Data,id:UUID,label:String,
        last:ReviewStageVerifier.Trace = .newInkUsedPaintEntered,width:Double = 1,strokes:[[PDFPoint]]? = nil)throws {
        XCTAssertNotEqual(changed,original,label) // Constructor completed BEFORE Throws.
        let gates=try ReviewStageVerifier.recordedTracesForQualification {
            XCTAssertThrowsError(try ReviewStageVerifier.newSelectedInk(changed,page:1,index:0,id:id,bounds:Self.drawnUnitBounds,
                strokes:strokes ?? Self.drawnUnitStrokes,color:.init(red:0,green:0,blue:0,alpha:1),width:width,safePoint:{}),label){error in
                let code=(error as? OperationError)?.code
                XCTAssertTrue(code == .unsupportedContent || code == .fidelityRequiresReview,label)
            }
        }
        XCTAssertEqual(gates.last,last,label);XCTAssertFalse(gates.contains(.newInkUsedPaintPassed),label)
        let receipt=XCTAttachment(string:"control=\(label) changedSHA256=\(Self.hash(changed)) firstBoundary=\(gates.last?.rawValue ?? "none") gates=\(gates.map(\.rawValue).joined(separator:",")) attribution=STORED_OR_EXACT_PROGRAM_CLOSURE maskSensitivity=NOT_CLAIMED")
        receipt.name="T042-drawn-unit-refusal";receipt.lifetime = .keepAlways;add(receipt)
    }
    nonisolated func testDrawnUnitWholeProgramOverridesAndPathLossRequireBothPositives()throws {
        try NativeExecutionLane.queue.sync {
            try requireBothDrawnUnitCaptures()
            let implicit=DrawnUnitPaintFixture.implicitProgram
            let programs:[(String,String)]=[
                ("width-half",implicit.replacingOccurrences(of:"n 1 J",with:"n 0.5 w 1 J")),
                ("width-two",implicit.replacingOccurrences(of:"n 1 J",with:"n 2 w 1 J")),
                ("duplicate-width",implicit.replacingOccurrences(of:"n 1 J",with:"n 1 w 1 w 1 J")),
                ("earlier-width","2 w "+implicit),("restored-earlier-width","q 2 w Q "+implicit),
                ("final-width",implicit+" 2 w"),("after-paint-width",implicit.replacingOccurrences(of:"S Q",with:"S 2 w Q")),
                ("high-precision-width",implicit.replacingOccurrences(of:"n 1 J",with:"n 1.00000000000000000001 w 1 J")),
                ("dash",implicit.replacingOccurrences(of:"n 1 J",with:"n [2 1] 0 d 1 J")),
                ("miter",implicit.replacingOccurrences(of:"n 1 J",with:"n 10 M 1 J")),
                ("cap",implicit.replacingOccurrences(of:"1 J",with:"0 J")),
                ("join",implicit.replacingOccurrences(of:"1 j",with:"0 j")),
                ("blue",implicit.replacingOccurrences(of:"0 0 0 SC",with:"0 0 1 SC")),
                ("point-shift",implicit.replacingOccurrences(of:"100 59.5 l",with:"100 39.5 l")),
                ("tiny-exact-point",implicit.replacingOccurrences(of:"100 59.5 l",with:"100 59.50001 l")),
                ("wrong-order",implicit.replacingOccurrences(of:"2 10.5 m 100 59.5 l 198 10.5",with:"198 10.5 m 100 59.5 l 2 10.5")),
                ("missing-bend",implicit.replacingOccurrences(of:"100 59.5 l ",with:"")),
                ("missing-stroke",implicit.replacingOccurrences(of:"l S Q",with:"l n Q")),
                ("blank","q Q"),("extra-paint",implicit+" 0 0 m 200 70 l S"),
                ("offset","q 1 0 0 1 20 0 cm "+implicit+" Q"),
                ("clip",implicit.replacingOccurrences(of:"0 0 200 70 re",with:"0 0 1 1 re")),
                ("nesting","q "+implicit+" Q"),("unknown-operator",implicit+" Unknown")]
            for capture in DrawnUnitPaintFixture.captures {
                let id=try XCTUnwrap(UUID(uuidString:capture.annotationID)),original=capture.imported
                for (name,program) in programs {
                    XCTAssertNotEqual(program,implicit,name)
                    let changed=try DrawnUnitPaintFixture.program(original,replacingWith:program)
                    try refuseDrawnUnit(changed,original:original,id:id,label:capture.name+"-"+name)
                }
                // Different independent request widths must refuse the genuine
                // unchanged implicit stream; this is an intent conflict, not a
                // changed-byte control and is kept separate from the table.
                for width in [0.5,2.0] {
                    XCTAssertThrowsError(try ReviewStageVerifier.newSelectedInk(original,page:1,index:0,id:id,bounds:Self.drawnUnitBounds,
                        strokes:Self.drawnUnitStrokes,color:.init(red:0,green:0,blue:0,alpha:1),width:width,safePoint:{}))
                }
                let requestLosses:[[[PDFPoint]]]=[
                    [[.init(x:42,y:160.5),.init(x:140,y:209.50001),.init(x:238,y:160.5)]],
                    [[.init(x:238,y:160.5),.init(x:140,y:209.5),.init(x:42,y:160.5)]],[[]]]
                for requested in requestLosses {
                    XCTAssertNotEqual(requested,Self.drawnUnitStrokes)
                    XCTAssertThrowsError(try ReviewStageVerifier.newSelectedInk(original,page:1,index:0,id:id,bounds:Self.drawnUnitBounds,
                        strokes:requested,color:.init(red:0,green:0,blue:0,alpha:1),width:1,safePoint:{}))
                }
            }
        }
    }

    nonisolated func testDrawnUnitStoredWidthOpacityInkListAndResourceClosureRequireBothPositives()throws {
        try NativeExecutionLane.queue.sync {
            try requireBothDrawnUnitCaptures()
            func k(_ s:String)->Data{Data(s.utf8)}
            let fieldLosses:[(String,String,T035PDFValue,ReviewStageVerifier.Trace)]=[
                ("physical-BS-W2","BS",.dictionary([k("W"):.number("2")]),.newInkUsedPaintEntered),
                ("physical-BS-W-null","BS",.dictionary([k("W"):.null]),.newInkUsedPaintEntered),
                ("physical-BS-W-wrong-scalar","BS",.dictionary([k("W"):.string(Data("1".utf8))]),.newInkUsedPaintEntered),
                ("physical-BS-null","BS",.null,.newInkUsedPaintEntered),
                ("physical-BS-dash","BS",.dictionary([k("D"):.array([.number("2")])]),.newInkUsedPaintEntered),
                ("physical-border-conflict","Border",.array([.number("0"),.number("0"),.number("2")]),.newInkUsedPaintEntered),
                ("stored-alpha-half","CA",.number("0.5"),.newInkStoredEntered),
                ("stored-alpha-null","CA",.null,.newInkStoredEntered),
                ("stored-alpha-type","CA",.string(Data("1".utf8)),.newInkStoredEntered),
                ("stored-fill-alpha","ca",.number("0.5"),.newInkUsedPaintEntered),
                ("stored-screen","BM",.name(k("Screen")),.newInkUsedPaintEntered),
                ("stored-blue","C",.array([.number("0"),.number("0"),.number("1")]),.newInkStoredEntered),
                ("stored-C-null","C",.null,.newInkStoredEntered),
                ("stored-C-component-type","C",.array([.number("0"),.number("0"),.null]),.newInkStoredEntered),
                ("wrong-InkList","InkList",.array([.array([.number("42"),.number("160.5"),.number("140"),.number("209.5"),.number("238"),.number("161.5")])]),.newInkUsedPaintEntered),
                ("wrong-InkList-order","InkList",.array([.array([.number("238"),.number("160.5"),.number("140"),.number("209.5"),.number("42"),.number("160.5")])]),.newInkUsedPaintEntered),
                ("empty-stroke","InkList",.array([.array([])]),.newInkUsedPaintEntered),
                ("null-InkList","InkList",.null,.newInkUsedPaintEntered)]
            for capture in DrawnUnitPaintFixture.captures {
                let original=capture.imported,id=try XCTUnwrap(UUID(uuidString:capture.annotationID))
                for (name,field,value,last) in fieldLosses {
                    let changed=try DrawnUnitPaintFixture.changing(original){_,a,_,_,_,_ in a[k(field)]=value}
                    try refuseDrawnUnit(changed,original:original,id:id,label:capture.name+"-"+name,last:last)
                }
                let covariant=try DrawnUnitPaintFixture.changing(original){_,a,_,_,program,_ in
                    a[k("BS")] = .dictionary([k("W"):.number("2")])
                    program=Data(DrawnUnitPaintFixture.implicitProgram.replacingOccurrences(of:"n 1 J",with:"n 2 w 1 J").utf8)
                }
                try refuseDrawnUnit(covariant,original:original,id:id,label:capture.name+"-covariant-BS2-and-AP2")
                // Match stored/requested width, leaving the implicit AP intact:
                // refusal must reach used paint, not a metadata disagreement.
                for requestedWidth in [0.5,2.0] {
                    let coherent=try DrawnUnitPaintFixture.changing(original){_,a,_,_,_,_ in
                        a[k("BS")] = .dictionary([k("W"):.number(String(requestedWidth))])
                    }
                    try refuseDrawnUnit(coherent,original:original,id:id,
                        label:capture.name+"-coherent-BS-request-implicit-AP-\(requestedWidth)",width:requestedWidth)
                }
                let states:[(String,[Data:T035PDFValue],Bool)]=[
                    ("used-LW2",[k("LW"):.number("2")],true),
                    ("unused-LW2",[k("LW"):.number("2")],false),
                    ("alpha-half",[k("CA"):.number("0.5"),k("ca"):.number("0.5")],true),
                    ("Screen",[k("BM"):.name(k("Screen"))],true),
                    ("soft-mask",[k("SMask"):.dictionary([k("S"):.name(k("Alpha"))])],false),
                    ("ca-contradiction",[k("CA"):.number("1"),k("ca"):.number("0.5")],true)]
                for (name,state,used) in states {
                    let changed=try DrawnUnitPaintFixture.changing(original){_,_,_,resources,program,_ in
                        resources[k("ExtGState")] = .dictionary([k("GS1"):.dictionary(state)])
                        if used {program=Data(DrawnUnitPaintFixture.implicitProgram.replacingOccurrences(of:"n 1 J",with:"n /GS1 gs 1 J").utf8)}
                    }
                    try refuseDrawnUnit(changed,original:original,id:id,label:capture.name+"-state-"+name)
                }
                for mode in ["ICC-bytes","ICC-N2","ICC-N-null","ICC-N-type","ICC-filter","ICC-filter-null","ICC-alternate",
                    "CS-alias","CS-extra","CS-null","CS-direct-profile","resource-unknown","resource-null",
                    "form-group","form-matrix","form-matrix-null","form-BBox-clip","form-type","form-filter","form-resources-null"] {
                    let changed=try DrawnUnitPaintFixture.changing(original){syntax,_,form,resources,_,objects in
                        if mode.hasPrefix("ICC-") {
                            let spaces=try syntax.dictionary(try XCTUnwrap(resources[k("ColorSpace")]))
                            guard case .array(let cs)?=spaces[k("CS1")],case .reference(let ref)=cs[1],
                                  case .stream(var d,let raw)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                            var payload=raw
                            switch mode {
                            case "ICC-bytes":payload=try syntax.decodedStream(raw,dictionary:d);payload[100] ^= 1;d.removeValue(forKey:k("Filter"));d.removeValue(forKey:k("DecodeParms"))
                            case "ICC-N2":d[k("N")] = .number("2")
                            case "ICC-N-null":d[k("N")] = .null
                            case "ICC-N-type":d[k("N")] = .string(Data("3".utf8))
                            case "ICC-filter":d[k("Filter")] = .name(k("Unknown"))
                            case "ICC-filter-null":d[k("Filter")] = .null
                            default:d[k("Alternate")] = .name(k("DeviceGray"))
                            }
                            d[k("Length")] = .number(String(payload.count));objects[ref] = .stream(d,payload)
                        } else if mode.hasPrefix("CS-") {
                            var spaces=try syntax.dictionary(try XCTUnwrap(resources[k("ColorSpace")]))
                            switch mode {
                            case "CS-alias":spaces[k("CS2")]=spaces.removeValue(forKey:k("CS1"))
                            case "CS-extra":spaces[k("CS2")]=spaces[k("CS1")]
                            case "CS-null":spaces[k("CS1")] = .null
                            default:spaces[k("CS1")] = .array([.name(k("ICCBased")),.dictionary([k("N"):.number("3")])])
                            }
                            resources[k("ColorSpace")] = .dictionary(spaces)
                        } else {
                            switch mode {
                            case "resource-unknown":resources[k("Unknown")] = .dictionary([:])
                            case "resource-null":resources[k("ExtGState")] = .null
                            case "form-group":form[k("Group")] = .dictionary([k("S"):.name(k("Transparency"))])
                            case "form-matrix":form[k("Matrix")] = .array([.number("2"),.number("0"),.number("0"),.number("1"),.number("0"),.number("0")])
                            case "form-matrix-null":form[k("Matrix")] = .null
                            case "form-BBox-clip":form[k("BBox")] = .array([.number("0"),.number("0"),.number("1"),.number("1")])
                            case "form-type":form[k("FormType")] = .string(Data("1".utf8))
                            case "form-filter":form[k("Filter")] = .name(k("Unknown"))
                            default:form[k("Resources")] = .null
                            }
                        }
                    }
                    // T035 initializes/validates every stream filter before
                    // the stored proof can return; do not credit AP closure.
                    let last:ReviewStageVerifier.Trace=["ICC-filter","ICC-filter-null","form-filter"].contains(mode) ? .newInkStoredEntered:.newInkUsedPaintEntered
                    try refuseDrawnUnit(changed,original:original,id:id,label:capture.name+"-"+mode,last:last)
                }
            }
        }
    }

    nonisolated func testDrawnUnitSavedConsumerAndIndependentMaskRejectVisibleAPLoss()throws {
        try NativeExecutionLane.queue.sync {
            try requireBothDrawnUnitCaptures()
            let implicit=DrawnUnitPaintFixture.implicitProgram
            // Width2, half-width and the tiny operand case are exact-program
            // controls elsewhere. These larger losses have separate native
            // consumer-return and unchanged mask-detector requirements.
            let programs:[(String,String)]=[
                ("wide-eight",implicit.replacingOccurrences(of:"n 1 J",with:"n 8 w 1 J")),
                ("blue",implicit.replacingOccurrences(of:"0 0 0 SC",with:"0 0 1 SC")),
                ("missing-bend",implicit.replacingOccurrences(of:"100 59.5 l ",with:"")),
                ("shifted-bend",implicit.replacingOccurrences(of:"100 59.5 l",with:"100 39.5 l")),
                ("missing-stroke",implicit.replacingOccurrences(of:"l S Q",with:"l n Q")),
                // Keep the declared color resource genuinely used so the
                // blank control reaches raster detection, not closure refusal.
                ("blank","q /CS1 CS 0 0 0 SC Q"),("clip",implicit.replacingOccurrences(of:"0 0 200 70 re",with:"0 0 1 1 re")),
                ("extra-paint",implicit+" 0 0 m 200 70 l S"),
                ("offset","q 1 0 0 1 20 0 cm "+implicit+" Q")]
            for capture in DrawnUnitPaintFixture.captures {
                let original=capture.imported,id=try XCTUnwrap(UUID(uuidString:capture.annotationID))
                for (name,program) in programs {
                    XCTAssertNotEqual(program,implicit,name)
                    let changed=try DrawnUnitPaintFixture.program(original,replacingWith:program)
                    XCTAssertNotEqual(changed,original,name)
                    // Exact-program refusal has its OWN boundary assertion.
                    try refuseDrawnUnit(changed,original:original,id:id,label:capture.name+"-mask-pair-"+name)
                    // Real actual carrier consumption must RETURN first. A
                    // closure/import failure cannot masquerade as mask loss.
                    let actual=try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{})
                    XCTAssertEqual(actual.count,256*256*4)
                    let stages=try ReviewStageVerifier.recordedTracesForQualification {
                        XCTAssertThrowsError(try ReviewStageVerifier.inkAppearance(changed,page:1,index:0,bounds:Self.drawnUnitBounds,
                            strokes:Self.drawnUnitStrokes,color:.init(red:0,green:0,blue:0,alpha:1),width:1,opacity:1,safePoint:{}),name){error in
                            XCTAssertEqual((error as? OperationError)?.code,.fidelityRequiresReview,name)
                        }
                    }
                    XCTAssertTrue(stages.contains(.inkPixelsPassed),name);XCTAssertTrue(stages.contains(.inkReferencePassed),name)
                    let detectors:[ReviewStageVerifier.Trace]=[.maskGeometryFailure,.maskColorFailure,.maskBlankFailure]
                    XCTAssertTrue(stages.last.map{detectors.contains($0)} ?? false,name)
                    let receipt=XCTAttachment(string:"control=\(capture.name)-\(name) nativeConsumer=RETURNED changedSHA256=\(Self.hash(changed)) firstMaskPredicate=\(stages.last?.rawValue ?? "none") gates=\(stages.map(\.rawValue).joined(separator:",")) reference=IMMUTABLE_REQUEST width=EXACT_1 matcher=UNCHANGED_256_sRGB_32_radius2_strength.75_proximity8")
                    receipt.name="T042-drawn-unit-mask-refusal";receipt.lifetime = .keepAlways;add(receipt)
                }
            }
        }
    }
    nonisolated func testDrawnUnitNativeCarrierKeepsInitialStateDespiteSourcePageWidthOverrides()throws {
        try NativeExecutionLane.queue.sync {
            try requireBothDrawnUnitCaptures()
            for mode in ["earlier-page-w2","earlier-page-gs-LW2"] {
                let source=try ReviewFixture.mutate(DrawnUnitPaintFixture.source){syntax,objects,_ in
                    func k(_ s:String)->Data{syntax.key(s)}
                    let pages=try syntax.pageReferences()
                    let page=pages[1]
                    var d=try syntax.dictionary(.reference(page))
                    let ref=T035PDFReference(object:(objects.keys.map(\.object).max() ?? 0)+1,generation:0)
                    let program=Data((mode == "earlier-page-w2" ? "2 w":"/LW2 gs").utf8)
                    objects[ref] = .stream([k("Length"):.number(String(program.count))],program);d[k("Contents")] = .reference(ref)
                    var resources=try syntax.dictionary(try XCTUnwrap(d[k("Resources")]))
                    resources[k("ExtGState")] = .dictionary([k("LW2"):.dictionary([k("LW"):.number("2")])]);d[k("Resources")] = .dictionary(resources)
                    objects[page] = .dictionary(d)
                }
                XCTAssertNotEqual(source,DrawnUnitPaintFixture.source,mode)
                let f=try Fixture(bytes:source),id=UUID(),expected=try Self.drawnUnitExpected(id)
                let product=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:.init(x:40,y:150,width:200,height:70),mark:Self.drawnUnitMark))
                XCTAssertEqual(product.signature?.mark,Self.drawnUnitMark)
                try Self.assertPreserved(source,product.bytes)
                try requireDrawnUnitPositive(product.bytes,id:id,expected:expected,label:mode)
                XCTAssertEqual(f.bytes,source)
            }
        }
    }
    nonisolated func testDrawnUnitOriginalAndRetainedAdmissionStillRequireExplicitWidth()throws {
        try NativeExecutionLane.queue.sync {
            try requireBothDrawnUnitCaptures()
            let style=try ReviewStyle(color:.init(red:0,green:0,blue:0,alpha:1),opacity:1,width:1)
            for capture in DrawnUnitPaintFixture.captures {
                let implicit=capture.imported
                let explicit=try DrawnUnitPaintFixture.program(implicit,replacingWith:DrawnUnitPaintFixture.explicitProgram)
                XCTAssertNotEqual(explicit,implicit)
                func selected(_ bytes:Data)throws->(T035PDFSyntax,[Data:T035PDFValue]) {
                    let s=try T035PDFSyntax(bytes),p=try s.pageReferences(),items=try s.annotations(page:p[1])
                    return (s,try s.dictionary(items[0]))
                }
                let (oldSyntax,old)=try selected(explicit)
                let fact=try ReviewInkPaintStyle.original(old,syntax:oldSyntax,bounds:Self.drawnUnitBounds,
                    strokes:Self.drawnUnitStrokes,style:style,safePoint:{})
                XCTAssertEqual(fact.profile,.sRGBRound)
                try fact.requireAppearance(old,syntax:oldSyntax,bounds:Self.drawnUnitBounds,strokes:Self.drawnUnitStrokes,safePoint:{})
                let (syntax,d)=try selected(implicit)
                XCTAssertThrowsError(try ReviewInkPaintStyle.original(d,syntax:syntax,bounds:Self.drawnUnitBounds,
                    strokes:Self.drawnUnitStrokes,style:style,safePoint:{})){error in
                    XCTAssertEqual((error as? OperationError)?.code,.unsupportedContent)
                }
                XCTAssertThrowsError(try fact.requireAppearance(d,syntax:syntax,bounds:Self.drawnUnitBounds,strokes:Self.drawnUnitStrokes,safePoint:{})){error in
                    XCTAssertEqual((error as? OperationError)?.code,.unsupportedContent)
                }
            }
        }
    }
    #endif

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

// BEGIN PHASE A PRACTICAL CORPUS — TEST SOURCE ONLY; parent executes after source EXIT.
import CoreText
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension ReviewAssetServiceTests {
    /// Throws a value error without registering an XCTest failure; the caller
    /// records it and only the Product-required selector emits XCTFail.
    nonisolated private static func phaseARequire<T>(_ value:T?)throws->T {
        guard let value else {throw OperationError(code:.verificationFailed)}
        return value
    }
    nonisolated private struct PhaseAInput {
        let id: String
        let text: String?
        let strokes: [[PDFPoint]]
        let box: PDFRect
        var mark: ReviewVisualMark {
            if let text { return .typed(text: text, fontName: "Helvetica") }
            return .drawn(strokes: strokes)
        }
    }
    nonisolated private static func phaseAInputs(typed: Bool) -> [PhaseAInput] {
        let usual = PDFRect(x:40,y:150,width:200,height:70)
        if typed {
            let seeds: [(String,String,PDFRect)] = [
                ("typed-laurent","Laurent",usual),
                ("typed-full-name","Laurent Dubertrand",usual),
                ("typed-apostrophe-hyphen","Jean-Luc O'Neill",usual),
                ("typed-elodie-ascii","Elodie",usual),
                ("typed-elodie-precomposed","\u{00C9}lodie",usual),
                ("typed-generated-latin","Zora-Mae Vale",usual),
                ("typed-laurent-second-box","Laurent",.init(x:30,y:120,width:240,height:90)),
                ("typed-ada-noncanary-box","Ada",.init(x:70,y:190,width:160,height:50)),
                ("typed-decomposed-regression","Ada e\u{0301}",usual)]
            return seeds.map { PhaseAInput(id:$0.0,text:$0.1,strokes:[],box:$0.2) }
        }
        // Immutable intrinsic inputs, authored before any producer/candidate.
        let curve: [PDFPoint] = (0..<25).map { i in
            let x = Double(i) / 2
            return PDFPoint(x:x,y:1 + x * x / 48)
        }
        let three: [[PDFPoint]] = (0..<3).map { row in
            (0..<4).map { column in PDFPoint(x:Double(column)*3,y:Double(row)*5 + Double(column%2)) }
        }
        return [
            .init(id:"drawn-diagonal2",text:nil,strokes:[[.init(x:0,y:0),.init(x:12,y:6)]],box:usual),
            .init(id:"drawn-curve25",text:nil,strokes:[curve],box:usual),
            .init(id:"drawn-three-strokes12",text:nil,strokes:three,box:usual),
            .init(id:"drawn-horizontal",text:nil,strokes:[[.init(x:0,y:3),.init(x:12,y:3)]],box:usual),
            .init(id:"drawn-vertical",text:nil,strokes:[[.init(x:3,y:0),.init(x:3,y:12)]],box:usual),
            .init(id:"drawn-fractional-placement",text:nil,
                strokes:[[.init(x:-0.25,y:0.125),.init(x:2.5,y:3.75),.init(x:8.125,y:1.25)]],
                box:.init(x:35.5,y:122.25,width:213.5,height:83.25))]
    }

    nonisolated func testPhaseAPracticalTypedNormalProductsRequired() {
        NativeExecutionLane.queue.sync { autoreleasepool { phaseAAssetCases(typed:true,requireProduct:true) } }
    }
    nonisolated func testPhaseAPracticalDrawnNormalProductsRequired() {
        // Exactly representable placements must return. The other inputs must
        // prove an actual stored numeric mismatch and no Product. Successor
        // implicit-width original admission is a separate goal below.
        NativeExecutionLane.queue.sync { autoreleasepool { phaseAAssetCases(typed:false,requireProduct:true) } }
    }
    nonisolated private static func phaseADrawnExactDecimalProfile(_ input: PhaseAInput) throws -> Bool {
        let points = try phaseAIndependentPlacement(input.strokes, in: input.box).flatMap { $0 }
        let b = input.box
        let values = [b.x,b.y,b.x+b.width,b.y+b.height,b.width,b.height]
            + points.flatMap { [$0.x,$0.y,$0.x-b.x,$0.y-b.y] }
        // Test expectation only: measured public serialization has seven
        // significant digits. Never round a request or authorize a candidate.
        // The actual stored mismatch and normal refusal are also mandatory.
        return values.allSatisfy { n in
            let spelling = String(format:"%.7g",locale:Locale(identifier:"en_US_POSIX"),n)
            return (try? T035PDFSyntax.sameNumber(spelling,String(n))) == true
        }
    }
    nonisolated private static func phaseAStoredDrawnDiffers(_ bytes:Data,index:Int,expected:[[PDFPoint]])throws->Bool {
        let s=try T035PDFSyntax(bytes),pages=try s.pageReferences(),items=try s.annotations(page:pages[1])
        let d=try s.dictionary(items[index])
        guard case .array(let paths)?=d[Data("InkList".utf8)],paths.count==expected.count else {throw OperationError(code:.verificationFailed)}
        var different=false
        for (path,points) in zip(paths,expected) {
            guard case .array(let numbers)=path,numbers.count==points.count*2 else {throw OperationError(code:.verificationFailed)}
            for (number,value) in zip(numbers,points.flatMap({[$0.x,$0.y]})) {
                guard case .number(let text)=number else {throw OperationError(code:.verificationFailed)}
                if try !T035PDFSyntax.sameNumber(text,String(value)) {different=true}
            }
        }
        return different
    }
    /// PASS here means every attempt has a receipt; it grants no Product/font proof.
    nonisolated func testPhaseAPracticalAssetCaptureAccountingAllInputs() {
        NativeExecutionLane.queue.sync { autoreleasepool {
            phaseAAssetCases(typed:true,requireProduct:false)
            phaseAAssetCases(typed:false,requireProduct:false)
        } }
    }
    nonisolated private func phaseAAssetCases(typed:Bool,requireProduct:Bool) {
        let inputs = Self.phaseAInputs(typed:typed)
        var attempted = [String](), failures = [String]()
        var outcomes=[[String:Any]]()
        for input in inputs {
            autoreleasepool {
                attempted.append(input.id)
                let exactDrawnProfile = typed || (try? Self.phaseADrawnExactDecimalProfile(input)) == true
                var receipt: [String:Any] = ["caseID":input.id,"origin":"NORMAL_PRODUCT",
                    "normalExpectedProduct":exactDrawnProfile,"accountingOnly":!requireProduct,
                    "expectedProfile":typed ? "TYPED_PRACTICAL_REQUIRED":(exactDrawnProfile ? "DRAWN_EXACT_REPRESENTABLE_PLACEMENT":"DRAWN_UNSUPPORTED_EXACT_SERIALIZATION_NO_PRODUCT"),
                    "requestBox":[input.box.x,input.box.y,input.box.width,input.box.height],
                    "requestIntrinsicStrokes":Self.phaseAPoints(input.strokes),
                    "requestUTF16":input.text.map { Array($0.utf16).map(Int.init) } ?? [],
                    "requestFont":typed ? "Helvetica":"NONE", "firstFault":"NONE",
                    "stageReturn":false,"normalMutateAttempted":false,"nativeSavedConsumer":"UNREACHED","mask":"UNREACHED",
                    "erase":"ERASE_UNREACHED","hostCommit":"UNRUN_PARENT_ONLY"]
                var raw:Data?, imported:Data?, product:Data?
                var source:Data?, traces = [ReviewStageVerifier.Trace]()
                var rawCount=0, importedCount=0, fault:String?
                var selectedIndex:Int?
                var measuredTypedSize:CGFloat?
                var phase="ORIGINAL_SETUP"
                defer {
                    Self.phaseAFinish(&receipt,source:source,raw:raw,imported:imported,product:product,
                        rawCount:rawCount,importedCount:importedCount,traces:traces)
                    receipt["categoryDenominator"]=inputs.count
                    receipt["attemptOrdinal"]=attempted.count
                    phaseAReceipt(receipt)
                    outcomes.append(["caseID":input.id,"normalResult":receipt["normalResult"] ?? "NO_RESULT_receiptED",
                        "stageReturn":receipt["stageReturn"] ?? false,"rawWasCaptured":receipt["rawWasCaptured"] ?? false,
                        "rawBytes":receipt["rawBytes"] ?? 0,"importedBytes":receipt["importedBytes"] ?? 0,
                        "returnedBytes":receipt["returnedBytes"] ?? 0,"firstFault":receipt["firstFault"] ?? "NONE",
                        "firstFaultPhase":receipt["firstFaultPhase"] ?? "NONE",
                        "successorFirstFault":receipt["successorFirstFault"] ?? "NONE", "erase":receipt["erase"] ?? "ERASE_UNREACHED"])
                    if requireProduct, let fault { failures.append(input.id + ": " + fault) }
                }
                // Catch INSIDE trace recorder: preserve subgate observations on throw.
                traces = ReviewStageVerifier.recordedTracesForQualification {
                    do {
                        let f = try Fixture(bytes:ReviewFixture.pdf())
                        let original=f.bytes; source=original
                        add(Self.attachment(original,name:input.id+"-SOURCE"))
                        let id=UUID()
                        let command=ReviewCommand.placeVisualSignature(pageID:f.pages[1],annotationID:id,
                            bounds:input.box,mark:input.mark)
                        let operation=OperationRequest(operationID:UUID(),sessionID:f.session,expectedRevisionID:f.revision,
                            command:.review(command:command),idempotencyKey:UUID())
                        let binding=Self.phaseABinding(original,operation:operation)
                        let inspection=try Self.phaseAInspection(original,source:binding,pages:f.pages)
                        receipt["operationID"]=operation.operationID.uuidString
                        receipt["sessionID"]=f.session.rawValue.uuidString
                        receipt["revisionID"]=f.revision.rawValue.uuidString
                        receipt["pageIDs"]=f.pages.map { $0.rawValue.uuidString }
                        receipt["selectedPageID"]=f.pages[1].rawValue.uuidString
                        receipt["pageIndex"]=1; receipt["annotationID"]=id.uuidString
                        receipt["resourceIdentifierHex"]=binding.identity.resourceIdentifier.map { String(format:"%02x",$0) }.joined()
                        // CURRENT actual context from ORIGINAL, not Fixture's old full-page geometry.
                        phase="ORIGINAL_CONTEXT_ADMISSION"
                        let prepared=try ReviewInventoryReader.prepare(original,operation:operation,source:binding,
                            manifest:.init(pageIDs:f.pages),inspection:inspection,safePoint:{})
                        let index=try Self.phaseARequire(prepared.document.page(at:1)).annotations.count
                        selectedIndex=index
                        receipt["selectedIndex"]=index
                        receipt["sourceProfile"]="ReviewFixture.mixed2page.crop10,20,280,360.rotate90.retained7.InfoIDs.aliases.replies"
                        receipt["sourceGeometry"]=String(describing:prepared.context.pages)
                        let originalSyntax=try T035PDFSyntax(original),originalRefs=try originalSyntax.pageReferences()
                        let originalPage=try originalSyntax.dictionary(.reference(originalRefs[1]))
                        receipt["originalSelectedResources"]=String(describing:originalPage[Data("Resources".utf8)])
                        let intended=try VisualSignatureValue(mark:input.mark)
                        if let text=input.text {
                            // Independent trusted request measurement, never candidate as oracle.
                            do {
                                let measurement=try Self.phaseARequestMeasurement(text,in:Self.phaseARect(input.box))
                                measuredTypedSize=measurement.size
                                receipt["requestOnlyTrustedLineFacts"]=measurement.facts
                                if !ReviewStageVerifier.legacySingleLine(text:text,bounds:Self.phaseARect(input.box)) {
                                    let selected=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:Self.phaseARect(input.box),safePoint:{})
                                    measuredTypedSize=CGFloat(selected.size)
                                    receipt["currentRequestOnlySelectedPointSize"]=selected.size
                                    receipt["currentFitPolicy"]="conservative-integral-within-typographic-and-control-ink-maximum; fresh request only"
                                }
                            } catch { receipt["requestOnlyTrustedLineFacts"]="EXPERIMENT_UNAVAILABLE: \(error)" }
                            receipt["normalPreSerializationProducerFacts"]="Existing T042-single-line-immutable-intent attachment if reached; otherwise UNAVAILABLE"
                        } else {
                            let mapped=try Self.phaseAIndependentPlacement(input.strokes,in:input.box)
                            guard try intended.placedStrokes(in:input.box) == mapped else { throw OperationError(code:.verificationFailed) }
                            receipt["requestPlacedStrokes"]=Self.phaseAPoints(mapped)
                            receipt["requestRGBAWidth"]=[0,0,0,1,1]
                        }
                        phase="NORMAL_REVIEW_ASSET_MUTATE"
                        receipt["normalMutateAttempted"]=true
                        let result=try ReviewAssetService.mutate(original,operation:operation,source:binding,
                            manifest:.init(pageIDs:f.pages),inspection:inspection,context:prepared.context,
                            captureCandidate:{ data in raw=data;rawCount+=1; self.add(Self.attachment(data,name:input.id+"-RAW")) },
                            captureImportedCandidate:{ data in imported=data;importedCount+=1; self.add(Self.attachment(data,name:input.id+"-IMPORTED")) },
                            safePoint:{})
                        product=result.bytes; receipt["stageReturn"]=true;phase="RETURNED_PRODUCT_REQUEST_CHECKS"
                        add(Self.attachment(result.bytes,name:input.id+"-PRODUCT-RETURN"))
                        guard exactDrawnProfile else {throw OperationError(code:.verificationFailed)}
                        guard result.baseRevisionID==operation.expectedRevisionID,result.affectedPageID==f.pages[1],
                              result.annotationID==id,result.sourceSHA256==Self.hash(original),result.signature==intended,
                              f.bytes==original else { throw OperationError(code:.verificationFailed) }
                        try T035Conservation.verify(source:original,candidate:result.bytes,pageIndex:1,annotationIndex:index,operation:.add)
                        receipt["independentOriginalConservation"]="RETURNED"
                        let doc=try Self.phaseARequire(PDFDocument(data:result.bytes)), page=try Self.phaseARequire(doc.page(at:1))
                        let saved=try Self.phaseARequire(page.annotations.last)
                        guard doc.pageCount==2, page.annotations.count==index+1,
                              doc.page(at:0)?.annotations.count==prepared.document.page(at:0)?.annotations.count,
                              saved.bounds==Self.phaseARect(input.box),saved.value(forAnnotationKey:.name) as? String==id.uuidString,
                              saved.hasAppearanceStream,saved.action==nil else { throw OperationError(code:.verificationFailed) }
                        if let text=input.text {
                            guard let expectedSize=measuredTypedSize,
                                  Array(saved.contents?.utf16 ?? "".utf16)==Array(text.utf16),saved.font?.fontName=="Helvetica",
                                  saved.font?.pointSize==expectedSize else { throw OperationError(code:.verificationFailed) }
                            if let font=saved.font { receipt["savedFontSize"]=Double(font.pointSize) }
                        } else {
                            let mapped=try Self.phaseAIndependentPlacement(input.strokes,in:input.box)
                            guard try Self.phaseASavedStrokes(saved)==mapped,saved.contents==nil,
                                  saved.border?.lineWidth==1,let color=saved.color.usingColorSpace(.sRGB),
                                  color.redComponent==0,color.greenComponent==0,color.blueComponent==0,color.alphaComponent==1 else {
                                throw OperationError(code:.verificationFailed)
                            }
                            try ReviewStageVerifier.inkAppearance(result.bytes,page:1,index:index,bounds:Self.phaseARect(input.box),
                                strokes:mapped,color:.init(red:0,green:0,blue:0,alpha:1),width:1,opacity:1,safePoint:{})
                            receipt["independentRequestInkVerifier"]="RETURNED"
                            // Component successor revision only; canonical host commit remains parent-only.
                            phase="SUCCESSOR_COMPONENT_ERASE"
                            let eraseObservation=phaseAAssetErase(result.bytes,pages:f.pages,session:f.session,id:id,
                                strokes:mapped,caseID:input.id)
                            let eraseFault=eraseObservation.firstFault
                            receipt["erase"]=eraseFault ?? "COMPONENT_SUCCESSOR_RETURNED"
                            if let eraseFault { receipt["successorFirstFault"]=eraseFault }
                            // The fully closed NEW-selected placement is the
                            // Product goal. The original reader deliberately
                            // still refuses implicit paint width. Keep that
                            // limitation visible; never call it a passed erase.
                            if eraseFault != nil {
                                guard eraseObservation.onlyOriginalProfileRefusals else {throw OperationError(code:.verificationFailed)}
                                // Independently attribute the unsupported
                                // ORIGINAL profile to these actual stored bytes.
                                let s=try T035PDFSyntax(result.bytes),refs=try s.pageReferences(),items=try s.annotations(page:refs[1])
                                let d=try s.dictionary(items[index])
                                let style=try ReviewStyle(color:.init(red:0,green:0,blue:0,alpha:1),opacity:1,width:1)
                                let fresh=ReviewInkPaintStyle(profile:.sRGBRound,style:style)
                                try fresh.requireNewSelectedAppearance(d,syntax:s,bounds:Self.phaseARect(input.box),strokes:mapped,safePoint:{})
                                do {
                                    _ = try ReviewInkPaintStyle.original(d,syntax:s,bounds:Self.phaseARect(input.box),strokes:mapped,style:style,safePoint:{})
                                    throw OperationError(code:.verificationFailed)
                                } catch let e as OperationError where e.code == .unsupportedContent { }
                                receipt["successorGoal"]="UNSUPPORTED_ORIGINAL_IMPLICIT_WIDTH_NO_ERASE_PRODUCT"
                            }
                        }
                        receipt["normalResult"]="PRODUCT_RETURNED_AND_REQUEST_CHECKS_RETURNED"
                    } catch {
                        receipt["firstFaultPhase"]=phase
                        fault=String(describing:error); receipt["firstFault"]=String(describing:error); receipt["firstErrorCode"]=(error as? OperationError).map { String(describing:$0.code) } ?? "NON_OPERATION_ERROR"
                        receipt["normalResult"]=product == nil ? "ERROR_NO_PRODUCT":
                            (phase == "SUCCESSOR_COMPONENT_ERASE" ? "PRODUCT_RETURNED_BUT_SUCCESSOR_FAILED":"PRODUCT_RETURNED_BUT_REQUEST_CHECK_FAILED")
                        if !typed,!exactDrawnProfile,product == nil,rawCount==1,importedCount==1,
                           raw != nil,let imported,let selectedIndex,
                           (error as? OperationError)?.code == .fidelityRequiresReview,
                           phase == "NORMAL_REVIEW_ASSET_MUTATE" {
                            do {
                                let mapped=try Self.phaseAIndependentPlacement(input.strokes,in:input.box)
                                guard source == ReviewFixture.pdf(),
                                      try Self.phaseAStoredDrawnDiffers(imported,index:selectedIndex,expected:mapped) else {
                                    throw OperationError(code:.verificationFailed)
                                }
                                receipt["normalResult"]="UNSUPPORTED_EXACT_SERIALIZATION_NO_PRODUCT"
                                receipt["independentStoredCoordinateMismatch"]=true
                                receipt["sourceUnchanged"]=source == ReviewFixture.pdf()
                                fault=nil // expected refusal, never a Product success
                            } catch {receipt["profileRefusalProof"]="FAILED: \(error)"}
                        }
                    }
                }
            }
        }
        XCTAssertEqual(attempted,inputs.map(\.id),"accounting denominator includes EVERY input, even early refusals")
        XCTAssertEqual(Set(attempted).count,inputs.count)
        phaseAReceipt(["caseID":(typed ? "typed":"drawn")+(requireProduct ? "-normal-required-summary":"-capture-accounting-summary"),
            "origin":"EXECUTION_ACCOUNTING_SUMMARY","denominator":inputs.count,"attempted":attempted.count,
            "productReturnCount":outcomes.filter { $0["stageReturn"] as? Bool == true }.count,"perInput":outcomes,
            "qualification":"NONE_GRANTED_BY_ACCOUNTING"])
        // All captures finish before failure reporting, even if the runner
        // aborts a selector on its first XCTest failure.
        if !failures.isEmpty {XCTFail(failures.joined(separator:"\n"))}
    }

    nonisolated private static func phaseARequestMeasurement(_ text:String,in bounds:CGRect)throws->(size:CGFloat,facts:[String:Any]) {
        guard let base=NSFont(name:"Helvetica",size:12),base.fontName=="Helvetica" else {throw OperationError(code:.unsupportedContent)}
        let initial=CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:[.font:base]))
        var a:CGFloat=0,d:CGFloat=0,l:CGFloat=0
        let width=CTLineGetTypographicBounds(initial,&a,&d,&l)
        let size=min(72,12*min((bounds.width-4)/max(1,width),(bounds.height-4)/max(1,a+d+l)))
        guard size.isFinite,size>0,let font=NSFont(name:"Helvetica",size:size),font.fontName=="Helvetica" else {
            throw OperationError(code:.unsupportedContent)
        }
        let line=CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:[.font:font]))
        let fittedWidth=CTLineGetTypographicBounds(line,&a,&d,&l)
        var runs=[[String:Any]]()
        for value in CTLineGetGlyphRuns(line) as NSArray {
            guard CFGetTypeID(value as CFTypeRef)==CTRunGetTypeID() else {throw OperationError(code:.unsupportedContent)}
            let run=value as! CTRun,n=CTRunGetGlyphCount(run),range=CTRunGetStringRange(run)
            let attrs=CTRunGetAttributes(run) as NSDictionary
            guard let valueFont=attrs[kCTFontAttributeName],CFGetTypeID(valueFont as CFTypeRef)==CTFontGetTypeID() else {
                throw OperationError(code:.unsupportedContent)
            }
            let actual=valueFont as! CTFont
            var glyphs=[CGGlyph](repeating:0,count:n),starts=[CFIndex](repeating:0,count:n)
            var positions=[CGPoint](repeating:.zero,count:n),advances=[CGSize](repeating:.zero,count:n)
            CTRunGetGlyphs(run,CFRange(location:0,length:n),&glyphs);CTRunGetStringIndices(run,CFRange(location:0,length:n),&starts)
            CTRunGetPositions(run,CFRange(location:0,length:n),&positions);CTRunGetAdvances(run,CFRange(location:0,length:n),&advances)
            runs.append(["range":[range.location,range.length],"glyphs":glyphs.map(Int.init),"clusterStarts":starts,
                "positions":positions.map { [Double($0.x),Double($0.y)] },"advances":advances.map { [Double($0.width),Double($0.height)] },
                "actualFont":CTFontCopyPostScriptName(actual) as String,"actualSize":Double(CTFontGetSize(actual)),
                "trustedIdentity":CFEqual(actual,font as CTFont),"status":Int(CTRunGetStatus(run).rawValue)])
        }
        return (size,["origin":"REQUEST_ONLY_TRUSTED_CORETEXT_NOT_PRODUCER","utf16":Array(text.utf16).map(Int.init),
            "finalSize":Double(size),"width":fittedWidth,"ascent":Double(a),"descent":Double(d),"leading":Double(l),"runs":runs])
    }
    nonisolated private static func phaseARect(_ b:PDFRect)->CGRect { CGRect(x:b.x,y:b.y,width:b.width,height:b.height) }
    nonisolated private static func phaseAPoints(_ strokes:[[PDFPoint]])->[[[Double]]] { strokes.map { $0.map { [$0.x,$0.y] } } }
    nonisolated private static func phaseABinding(_ bytes:Data,operation:OperationRequest)->WorkerSourceDescriptor {
        let digest=hash(bytes)
        return .init(operationID:operation.operationID,sessionID:operation.sessionID,
            revision:.init(revisionID:operation.expectedRevisionID,contentHash:digest),
            identity:.init(resourceIdentifier:Data((0..<16).map { UInt8($0) }),contentHash:digest),byteCount:Int64(bytes.count))
    }
    nonisolated private static func phaseAInspection(_ bytes:Data,source:WorkerSourceDescriptor,pages:[PageID])throws->FoundationStageInspection {
        let facts=try LDUPdfNativeStage.inspect(bytes,password:nil)
        return .init(source:source,permissions:.init(encrypted:false,locked:false,authenticatedRole:.none,
            canCopy:true,canEdit:true,canAnnotate:true,canFill:true,canSign:true,canPrint:true),securityRevision:-1,
            authoredPermissions:(facts["authoredPermissions"] as? NSNumber)?.uint32Value ?? 0,
            signatureCount:0,certificationPermissions:[],pageCount:pages.count)
    }
    nonisolated private static func phaseAIndependentPlacement(_ strokes:[[PDFPoint]],in b:PDFRect)throws->[[PDFPoint]] {
        let all=strokes.flatMap { $0 }
        let left=try Self.phaseARequire(all.map(\.x).min()),right=try Self.phaseARequire(all.map(\.x).max())
        let bottom=try Self.phaseARequire(all.map(\.y).min()),top=try Self.phaseARequire(all.map(\.y).max())
        let factor=min((b.width-4)/max(1,right-left),(b.height-4)/max(1,top-bottom))
        return strokes.map { stroke in stroke.map {
            PDFPoint(x:b.x+b.width/2+($0.x-(left+(right-left)/2))*factor,
                y:b.y+b.height/2+($0.y-(bottom+(top-bottom)/2))*factor)
        } }
    }
    nonisolated private static func phaseASavedStrokes(_ a:PDFAnnotation)throws->[[PDFPoint]] {
        try Self.phaseARequire(a.paths).map { path in
            var points=[PDFPoint]()
            for i in 0..<path.elementCount {
                var values=[NSPoint](repeating:.zero,count:3)
                let kind=values.withUnsafeMutableBufferPointer { path.element(at:i,associatedPoints:$0.baseAddress) }
                guard kind == .moveTo || kind == .lineTo else { throw OperationError(code:.verificationFailed) }
                points.append(.init(x:values[0].x+a.bounds.minX,y:values[0].y+a.bounds.minY))
            }
            return points
        }
    }
    nonisolated private func phaseAReceipt(_ receipt:[String:Any]) {
        do {
            let bytes=try JSONSerialization.data(withJSONObject:receipt,options:[.sortedKeys,.prettyPrinted])
            let a=XCTAttachment(data:bytes,uniformTypeIdentifier:"public.json")
            a.name="PhaseA-"+(receipt["caseID"] as? String ?? "unknown")+"-receipt";a.lifetime = .keepAlways;add(a)
        } catch { XCTFail("PhaseA receipt serialization: \(error)") }
    }
    nonisolated private static func phaseAFinish(_ r:inout [String:Any],source:Data?,raw:Data?,imported:Data?,product:Data?,
        rawCount:Int,importedCount:Int,traces:[ReviewStageVerifier.Trace]) {
        r["rawWasCaptured"]=raw != nil; r["rawCaptureCount"]=rawCount; r["importCaptureCount"]=importedCount
        for (name,data) in [("source",source),("raw",raw),("imported",imported),("returned",product)] {
            r[name+"Bytes"]=data?.count ?? 0
            if let data { r[name+"SHA256"]=hash(data) }
        }
        r["trace"]=traces.map(\.rawValue)
        if traces.contains(.semanticPixelsPassed) || traces.contains(.singleLineNativeAchromaticPassed) {
            r["nativeSavedConsumer"]="RETURNED"
        } else { r["nativeSavedConsumer"]=traces.contains(.semanticPixelsEntered) ? "ENTERED_NO_RETURN":(product == nil ? "UNREACHED":"UNOBSERVED_NO_SEPARATE_TRACE") }
        if traces.contains(.inkMatchPassed) || traces.contains(.singleLineLiteralPassed) || traces.contains(.newInkLiteralPassed) ||
            r["independentRequestShapeVerifier"] as? String == "RETURNED" {
            r["mask"]="RETURNED"
        } else if traces.contains(.inkMatchEntered) || traces.contains(.singleLineLiteralEntered) || traces.contains(.newInkLiteralEntered) {
            r["mask"]="ENTERED_NO_RETURN"
        } else { r["mask"]=product == nil ? "UNREACHED":"UNOBSERVED_NO_SEPARATE_TRACE" }
        r["lastObservedGate"]=traces.last?.rawValue ?? "NONE"
        r["rawSelectedObservation"]=raw.map { phaseAObserve($0) } ?? ["availability":"UNAVAILABLE_NO_RAW"]
    }
    nonisolated private static func phaseAObserve(_ bytes:Data)->[String:Any] {
        // Observational only. Strict parser refusal is metadata UNAVAILABLE, never repair.
        var r:[String:Any]=[:]
        if let doc=PDFDocument(data:bytes),let page=doc.page(at:1),let a=page.annotations.last {
            r["publicReadbackType"]=a.type ?? "nil"; r["publicReadbackBounds"]=NSStringFromRect(a.bounds)
            r["publicReadbackContentsUTF16"]=a.contents.map { Array($0.utf16).map(Int.init) } ?? []
            r["publicReadbackFont"]=a.font?.fontName ?? "nil"; if let font=a.font { r["publicReadbackFontSize"]=Double(font.pointSize) }
            r["publicReadbackAuthor"]=a.userName ?? "nil";r["hasAP"]=a.hasAppearanceStream
            r["pageRotation"]=page.rotation;r["cropBox"]=NSStringFromRect(page.bounds(for:.cropBox))
        } else { r["publicReadback"]="UNAVAILABLE" }
        do {
            let s=try T035PDFSyntax(bytes),p=try s.pageReferences(),items=try s.annotations(page:p[1])
            let d=try s.dictionary(try Self.phaseARequire(items.last))
            r["strictSelectedDictionary"]=String(describing:d)
            r["strictAPMetadata"]="AVAILABLE_DICTIONARY_ONLY"
        } catch { r["strictAPMetadata"]="UNAVAILABLE: \(error)" }
        return r
    }

    nonisolated private struct PhaseAAssetEraseObservation {
        let firstFault:String?
        let onlyOriginalProfileRefusals:Bool
    }
    nonisolated private func phaseAAssetErase(_ bytes:Data,pages:[PageID],session:SessionID,id:UUID,
        strokes:[[PDFPoint]],caseID:String)->PhaseAAssetEraseObservation {
        var firstFault:String?
        var onlyOriginalProfileRefusals=true
        let all=strokes.flatMap { $0 }
        guard let start=strokes.first?.first,let minY=all.map(\.y).min(),let maxY=all.map(\.y).max(),
              let minX=all.map(\.x).min(),let maxX=all.map(\.x).max() else {
            return .init(firstFault:"ERASE_INVALID_TEST_INTENT",onlyOriginalProfileRefusals:false)
        }
        let modes=strokes.count>1 ? ["subset","all"]:["all"]
        for mode in modes {
            var r:[String:Any]=["caseID":caseID+"-erase-"+mode,"origin":"NORMAL_PRODUCT_SUCCESSOR_COMPONENT",
                "hostCommit":"UNRUN_PARENT_ONLY","firstFault":"NONE","inventory":"UNREACHED","stageReturn":false]
            var raw:Data?,imported:Data?,output:Data?
            var rawCount=0,importedCount=0
            var erasePhase="SUCCESSOR_ORIGINAL_INVENTORY"
            add(Self.attachment(bytes,name:caseID+"-erase-"+mode+"-SOURCE"))
            defer {
                Self.phaseAFinish(&r,source:bytes,raw:raw,imported:imported,product:output,
                    rawCount:rawCount,importedCount:importedCount,traces:[])
                phaseAReceipt(r)
            }
            do {
                let revision=RevisionID(rawValue:UUID())
                let path:[PDFPoint]=mode=="subset" ? [.init(x:start.x,y:start.y-1),.init(x:start.x,y:start.y+1)] :
                    [.init(x:(minX+maxX)/2,y:minY-2),.init(x:(minX+maxX)/2,y:maxY+2)]
                let command=ReviewCommand.eraseInk(pageID:pages[1],annotationIDs:[id],path:path,radius:1)
                let op=OperationRequest(operationID:UUID(),sessionID:session,expectedRevisionID:revision,
                    command:.review(command:command),idempotencyKey:UUID())
                let binding=Self.phaseABinding(bytes,operation:op),inspection=try Self.phaseAInspection(bytes,source:binding,pages:pages)
                r["operationID"]=op.operationID.uuidString;r["sessionID"]=session.rawValue.uuidString
                r["revisionID"]=revision.rawValue.uuidString;r["pageID"]=pages[1].rawValue.uuidString
                r["annotationID"]=id.uuidString;r["path"]=Self.phaseAPoints([path]);r["radius"]=1
                let prepared=try ReviewInventoryReader.prepare(bytes,operation:op,source:binding,manifest:.init(pageIDs:pages),inspection:inspection,safePoint:{})
                let record=try Self.phaseARequire(prepared.ink[id])
                guard record.annotation.geometry.strokes==strokes else {throw OperationError(code:.verificationFailed)}
                r["inventory"]="RETURNED"
                erasePhase="NORMAL_ERASE_MUTATE"
                let result=try AnnotationService.mutate(bytes,operation:op,source:binding,manifest:.init(pageIDs:pages),inspection:inspection,
                    captureCandidate:{raw=$0;rawCount+=1;self.add(Self.attachment($0,name:caseID+"-erase-"+mode+"-RAW"))},
                    captureImportedCandidate:{imported=$0;importedCount+=1;self.add(Self.attachment($0,name:caseID+"-erase-"+mode+"-IMPORTED"))},safePoint:{})
                output=result.bytes;r["stageReturn"]=true;erasePhase="ERASE_RETURNED_PRODUCT_CHECKS";add(Self.attachment(result.bytes,name:caseID+"-erase-"+mode+"-PRODUCT"))
                try ReviewConservation.verifyInkErase(source:bytes,candidate:result.bytes,pageIndex:1,
                    annotationIndices:[record.annotationIndex],path:path,radius:1)
                let doc=try Self.phaseARequire(PDFDocument(data:result.bytes)),page=try Self.phaseARequire(doc.page(at:1))
                let selected=page.annotations.first { $0.value(forAnnotationKey:.name) as? String==id.uuidString }
                if mode=="all" { guard selected==nil else {throw OperationError(code:.verificationFailed)} }
                else {
                    let retained=try Self.phaseARequire(selected)
                    guard try Self.phaseASavedStrokes(retained)==Array(strokes.dropFirst()),
                          retained.border.map({ Double($0.lineWidth) })==record.annotation.style.width else {throw OperationError(code:.verificationFailed)}
                }
                guard result.baseRevisionID==revision,result.affectedPageID==pages[1],result.annotationID==id else {
                    throw OperationError(code:.verificationFailed)
                }
                // Actual returned bytes become a fresh component read revision;
                // no canonical store commit is inferred or performed here.
                let readOp=OperationRequest(operationID:UUID(),sessionID:session,expectedRevisionID:.init(rawValue:UUID()),
                    command:.review(command:.listComments(filter:.init(query:nil,author:nil,includeHidden:true),sort:.pageThenPositionThenID)),
                    idempotencyKey:UUID())
                let readBinding=Self.phaseABinding(result.bytes,operation:readOp)
                let readInspection=try Self.phaseAInspection(result.bytes,source:readBinding,pages:pages)
                r["finalInventoryOperationID"]=readOp.operationID.uuidString
                r["finalInventoryRevisionID"]=readOp.expectedRevisionID.rawValue.uuidString
                erasePhase="FINAL_SUCCESSOR_INVENTORY"
                let finalInventory=try ReviewInventoryReader.prepare(result.bytes,operation:readOp,source:readBinding,
                    manifest:.init(pageIDs:pages),inspection:readInspection,safePoint:{})
                if mode=="all" { guard finalInventory.ink[id]==nil else {throw OperationError(code:.verificationFailed)} }
                else {
                    let retainedRecord=try Self.phaseARequire(finalInventory.ink[id])
                    guard retainedRecord.annotation.geometry.strokes==Array(strokes.dropFirst()),
                          retainedRecord.annotation.style==record.annotation.style else {throw OperationError(code:.verificationFailed)}
                }
                r["finalInventory"]="RETURNED"
                r["conservationAndIntendedRetainedSet"]="RETURNED"
            } catch {
                let message=String(describing:error);r["firstFaultPhase"]=erasePhase;r["firstFault"]=message
                if firstFault==nil {firstFault=mode+": "+erasePhase+": "+message}
                if erasePhase != "SUCCESSOR_ORIGINAL_INVENTORY" || (error as? OperationError)?.code != .unsupportedContent {
                    onlyOriginalProfileRefusals=false
                }
            }
        }
        return .init(firstFault:firstFault,onlyOriginalProfileRefusals:onlyOriginalProfileRefusals)
    }

    nonisolated func testPhaseAUnqualifiedPublicSDKCompleteLineCaptureAccounting() {
        NativeExecutionLane.queue.sync { autoreleasepool {
            var attempted=[String]()
            for input in Self.phaseAInputs(typed:true) {
                autoreleasepool {
                    attempted.append(input.id)
                    var r:[String:Any]=["caseID":"experiment-"+input.id,"origin":"EXPERIMENTALPUBLICSDK",
                        "qualification":"UNQUALIFIED","normalProduct":false,"firstFault":"NONE",
                        "requestUTF16":Array((input.text ?? "").utf16).map(Int.init),
                        "requestBox":[input.box.x,input.box.y,input.box.width,input.box.height],
                        "fontGlyphProductProof":"UNREACHED","normalProducerEquivalence":"UNPROVED"]
                    let source=ReviewFixture.pdf();var raw:Data?
                    defer {
                        Self.phaseAFinish(&r,source:source,raw:raw,imported:nil,product:nil,
                            rawCount:raw == nil ? 0:1,importedCount:0,traces:[])
                        add(Self.attachment(source,name:"experiment-"+input.id+"-SOURCE"));phaseAReceipt(r)
                    }
                    do {
                        let text=try Self.phaseARequire(input.text),annotation=try PhaseAExperimentalCompleteLineAnnotation(bounds:Self.phaseARect(input.box),text:text)
                        let id=UUID();r["annotationID"]=id.uuidString;r["producerBeforeSerialization"]=annotation.publicLineFacts
                        r["publicGetterContentsUTF16BeforeSerialization"]=annotation.contents.map { Array($0.utf16).map(Int.init) } ?? []
                        r["publicGetterAuthorBeforeSerialization"]=annotation.userName ?? "nil"
                        r["publicGetterFontBeforeSerialization"]=annotation.font?.fontName ?? "nil"
                        if let font=annotation.font {r["publicGetterSizeBeforeSerialization"]=Double(font.pointSize)}
                        r["publicGetterBoundsBeforeSerialization"]=NSStringFromRect(annotation.bounds)
                        guard annotation.setValue(id.uuidString,forAnnotationKey:.name) else {throw OperationError(code:.verificationFailed)}
                        annotation.modificationDate=nil;annotation.shouldDisplay=true;annotation.shouldPrint=true
                        let doc=try Self.phaseARequire(PDFDocument(data:source)),page=try Self.phaseARequire(doc.page(at:1))
                        page.addAnnotation(annotation)
                        let bytes=try Self.phaseARequire(doc.dataRepresentation());raw=bytes
                        add(Self.attachment(bytes,name:"experiment-"+input.id+"-RAW-UNQUALIFIED"))
                        r["sdkSerialization"]="RETURNED"
                    } catch { r["firstFault"]=String(describing:error);r["sdkSerialization"]="UNREACHED_OR_FAILED" }
                }
            }
            XCTAssertEqual(attempted,Self.phaseAInputs(typed:true).map(\.id))
        } }
    }

    /// Non-Product unit controls only. Existing value admission deliberately
    /// allows tab/newline; observe that fact instead of claiming glyph proof.
    nonisolated func testPhaseATypedNonProductInvalidInputValidationOnly() {
        NativeExecutionLane.queue.sync { autoreleasepool {
            let cases:[(String,String,Bool)]=[("control","A\u{0001}da",true),
                ("overbudget",String(repeating:"A",count:4097),true),
                ("tab","Ada\tVale",false),("newline","Ada\nVale",false),("cjk","漢字",false),
                ("unsupported-script","علي",false),("missing-glyph","A\u{10FFFF}",false)]
            for (id,text,mustRefuse) in cases {
                var refused=false,constructorRefused=false,firstFault="NONE"
                do { _ = try VisualSignatureValue(mark:.typed(text:text,fontName:"Helvetica")) }
                catch { refused=true;firstFault=String(describing:error) }
                if mustRefuse { XCTAssertTrue(refused,id) }
                // Existing current TEST-HOST genuine constructor, no mutation/
                // Product. Its canary guard refuses before a new glyph proof;
                // these negatives NEVER count as practical glyph calibration.
                do { _ = try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:UUID()) }
                catch { constructorRefused=true;if firstFault=="NONE" {firstFault=String(describing:error)} }
                XCTAssertTrue(constructorRefused,id+" non-Product constructor refusal")
                phaseAReceipt(["caseID":"validation-"+id,"origin":"NON_PRODUCT_VALUE_AND_CONSTRUCTOR_VALIDATION",
                    "utf16":Array(text.utf16).map(Int.init),"valueRefused":refused,"constructorRefused":constructorRefused,
                    "firstFault":firstFault,"glyphProof":"UNREACHED_CANARY_OR_VALUE_GATE","normalProduct":"NOT_ATTEMPTED"])
            }
        } }
    }
}

/// Test-owned complete-line producer. It NEVER grants production eligibility,
/// supplies a candidate oracle, repairs raw bytes, or invokes a default wrapped
/// FreeText painter. Mirrors the CURRENT public CTLineDraw override, retaining
/// whole-run fonts/glyphs/indices/containment and the existing fit arithmetic.
nonisolated private final class PhaseAExperimentalCompleteLineAnnotation: PDFAnnotation {
    private let complete:CTLine
    private let baseline:CGPoint
    let publicLineFacts:[String:Any]
    init(bounds:CGRect,text:String)throws {
        func refuse()->OperationError { OperationError(code:.unsupportedContent) }
        let units=Array(text.utf16)
        guard !units.isEmpty,text.utf8.count<=4096,
              !text.unicodeScalars.contains(where:{$0.value<32 || $0.value==127}),
              let base=NSFont(name:"Helvetica",size:12),base.fontName=="Helvetica" else {throw refuse()}
        let baseLine=CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:[.font:base]))
        var ba:CGFloat=0,bd:CGFloat=0,bl:CGFloat=0
        let bw=CTLineGetTypographicBounds(baseLine,&ba,&bd,&bl)
        let size=min(72,12*min((bounds.width-4)/max(1,bw),(bounds.height-4)/max(1,ba+bd+bl)))
        guard size.isFinite,size>0,let font=NSFont(name:"Helvetica",size:size),font.fontName=="Helvetica" else {throw refuse()}
        let trusted=font as CTFont,inset=bounds.insetBy(dx:2,dy:2)
        let requested=NSAttributedString(string:text,attributes:[
            NSAttributedString.Key(kCTFontAttributeName as String):trusted,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(srgbRed:0,green:0,blue:0,alpha:1)])
        let line=CTLineCreateWithAttributedString(requested),range=CTLineGetStringRange(line)
        var a:CGFloat=0,d:CGFloat=0,l:CGFloat=0
        let width=CTLineGetTypographicBounds(line,&a,&d,&l)
        let ascent=CTFontGetAscent(trusted),descent=CTFontGetDescent(trusted),leading=CTFontGetLeading(trusted)
        guard range.location==0,range.length==requested.length,
              [width,Double(a),Double(d),Double(l)].allSatisfy({$0.isFinite && $0>=0}),width>0,width<=inset.width,
              a==ascent,d==descent,l==leading,ascent+descent+leading<=inset.height,
              CTFontGetMatrix(trusted) == .identity else {throw refuse()}
        let origin=CGPoint(x:inset.minX,y:inset.maxY-ascent-leading)
        guard origin.y-descent>=inset.minY else {throw refuse()}
        var covered=0,visible=0,runs=[[String:Any]]()
        for value in CTLineGetGlyphRuns(line) as NSArray {
            guard CFGetTypeID(value as CFTypeRef)==CTRunGetTypeID() else {throw refuse()}
            let run=value as! CTRun,rr=CTRunGetStringRange(run),attrs=CTRunGetAttributes(run) as NSDictionary
            guard let valueFont=attrs[kCTFontAttributeName],CFGetTypeID(valueFont as CFTypeRef)==CTFontGetTypeID() else {throw refuse()}
            let actual=valueFont as! CTFont,n=CTRunGetGlyphCount(run)
            guard CFEqual(actual,trusted),CTFontCopyPostScriptName(actual) as String=="Helvetica",CTFontGetSize(actual)==size,
                  CTRunGetTextMatrix(run) == .identity,CTRunGetStatus(run).rawValue==0,n>0,n<=requested.length,
                  rr.location==covered,rr.length>0,rr.length<=requested.length-covered else {throw refuse()}
            var glyphs=[CGGlyph](repeating:0,count:n),positions=[CGPoint](repeating:.zero,count:n)
            var advances=[CGSize](repeating:.zero,count:n),starts=[CFIndex](repeating:0,count:n)
            CTRunGetGlyphs(run,CFRange(location:0,length:n),&glyphs);CTRunGetPositions(run,CFRange(location:0,length:n),&positions)
            CTRunGetAdvances(run,CFRange(location:0,length:n),&advances);CTRunGetStringIndices(run,CFRange(location:0,length:n),&starts)
            guard starts.first==covered else {throw refuse()}
            for i in 0..<n {
                let p=positions[i],advance=advances[i],start=starts[i]
                guard glyphs[i] != 0,p.x.isFinite,p.y.isFinite,advance.width.isFinite,advance.height==0,advance.width>=0,
                      start>=covered,start<covered+rr.length,(i==0 || start>starts[i-1]),p.x>=0,p.x+advance.width<=inset.width else {throw refuse()}
                let end=i+1<n ? starts[i+1]:covered+rr.length
                // Complete non-overlapping cluster backing, including the
                // existing decomposed cluster; no normalization or fallback.
                guard end>start,end<=covered+rr.length else {throw refuse()}
                var transform=CGAffineTransform(translationX:origin.x+p.x,y:origin.y+p.y)
                if let path=CTFontCreatePathForGlyph(actual,glyphs[i],&transform),!path.isEmpty {
                    let b=path.boundingBoxOfPath
                    guard [b.minX,b.minY,b.maxX,b.maxY].allSatisfy(\.isFinite),inset.contains(b) else {throw refuse()}
                    visible+=1
                } else {guard units[start]==32,end==start+1,advance.width>0 else {throw refuse()}}
            }
            runs.append(["font":CTFontCopyPostScriptName(actual) as String,"range":[rr.location,rr.length],
                "glyphs":glyphs.map(Int.init),"clusterStarts":starts,"positions":positions.map { [Double($0.x),Double($0.y)] },
                "advances":advances.map { [Double($0.width),Double($0.height)] }])
            covered+=rr.length
        }
        guard covered==requested.length,visible>0 else {throw refuse()}
        complete=line;baseline=origin
        publicLineFacts=["origin":"EXPERIMENTALPUBLICSDK","utf16":units.map(Int.init),"font":"Helvetica",
            "finalSize":Double(size),"width":width,"ascent":Double(ascent),"descent":Double(descent),"leading":Double(leading),
            "baseline":[Double(origin.x),Double(origin.y)],"runs":runs,"coveredUTF16":covered,"visibleGlyphs":visible]
        super.init(bounds:bounds,forType:.freeText,withProperties:nil)
        userName=NSFullUserName();contents=text;self.font=font;fontColor=NSColor(srgbRed:0,green:0,blue:0,alpha:1)
        color = .clear;alignment = .left
        let b=PDFBorder();b.lineWidth=0;border=b
    }
    required init?(coder:NSCoder) {return nil}
    override func draw(with box:PDFDisplayBox,in context:CGContext) {
        let matrix=context.textMatrix,position=context.textPosition
        context.saveGState();defer {context.restoreGState();context.textMatrix=matrix;context.textPosition=position}
        context.clip(to:bounds);context.setAlpha(1);context.setBlendMode(.normal)
        context.setShadow(offset:.zero,blur:0,color:nil);context.setCharacterSpacing(0)
        context.setFillColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1));context.setTextDrawingMode(.fill)
        context.textMatrix = .identity;context.textPosition=baseline;CTLineDraw(complete,context)
    }
}
#endif
// END PHASE A PRACTICAL CORPUS

// BEGIN PHASE B1 — SOURCE ONLY / ALL SELECTORS UNRUN.
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension ReviewAssetServiceTests {
    nonisolated func testB1DrawnRequestDerivedExactPathsAndPlacementRequireNormalProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let inputs:[[[PDFPoint]]]=[
                [[.init(x:0,y:0),.init(x:12,y:6)]],
                [[.init(x:0,y:3),.init(x:12,y:3)]],
                [[.init(x:3,y:0),.init(x:3,y:12)]],
                (0..<3).map { row in (0..<4).map { col in
                    PDFPoint(x:Double(col)*3,y:Double(row)*5+Double(col%2))
                } }]
            // This placement differs from the old one-mark captured canary.
            for box in [PDFRect(x:40,y:150,width:200,height:70),.init(x:60,y:180,width:136,height:70)] {
                for intrinsic in inputs {
                    let f=try Fixture(),id=UUID(),mark=ReviewVisualMark.drawn(strokes:intrinsic)
                    let expected=try Self.phaseAIndependentPlacement(intrinsic,in:box)
                    XCTAssertEqual(try VisualSignatureValue(mark:mark).placedStrokes(in:box),expected)
                    let product=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:box,mark:mark))
                    XCTAssertEqual(product.signature?.mark,mark);XCTAssertEqual(product.annotationID,id)
                    try Self.assertPreserved(f.bytes,product.bytes)
                    let saved=try XCTUnwrap(PDFDocument(data:product.bytes)?.page(at:1)?.annotations.last)
                    XCTAssertEqual(try Self.phaseASavedStrokes(saved),expected)
                    try ReviewStageVerifier.newSelectedInk(product.bytes,page:1,index:0,id:id,bounds:Self.phaseARect(box),strokes:expected,
                        color:.init(red:0,green:0,blue:0,alpha:1),width:1,safePoint:{})
                }
            }
        } }
    }
    /// Real normal multistroke positive first; then a final-program seam with
    /// exact request-derived paths. Refusals target program closure, not mask
    /// sensitivity. The old/retained explicit-width test remains unchanged.
    nonisolated func testB1DrawnMultistrokeWholeProgramLossPairs()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let f=try Fixture(),id=UUID(),box=PDFRect(x:40,y:150,width:200,height:70)
            let intrinsic:[[PDFPoint]]=(0..<3).map { row in (0..<4).map { col in
                PDFPoint(x:Double(col)*3,y:Double(row)*5+Double(col%2))
            } }
            let strokes=try Self.phaseAIndependentPlacement(intrinsic,in:box)
            let product=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:box,mark:.drawn(strokes:intrinsic)))
            let bounds=Self.phaseARect(box)
            func prove(_ bytes:Data)throws {
                try ReviewStageVerifier.newSelectedInk(bytes,page:1,index:0,id:id,bounds:bounds,strokes:strokes,
                    color:.init(red:0,green:0,blue:0,alpha:1),width:1,safePoint:{})
            }
            try prove(product.bytes)
            let paths=strokes.map { stroke in stroke.enumerated().map { i,p in
                "\(p.x-bounds.minX) \(p.y-bounds.minY) \(i == 0 ? "m":"l")"
            }.joined(separator:" ")+" S" }
            let header="q Q q 0 0 200 70 re W n 1 J 1 j /CS1 CS 0 0 0 SC "
            let program=header+paths.joined(separator:" ")+" Q"
            let constructed=try DrawnUnitPaintFixture.program(product.bytes,replacingWith:program)
            try prove(constructed)
            let mutants:[(String,String)]=[
                ("missing-stroke",header+paths.dropLast().joined(separator:" ")+" Q"),
                ("stroke-order",header+paths.reversed().joined(separator:" ")+" Q"),
                ("duplicate-stroke",header+(paths+[paths[0]]).joined(separator:" ")+" Q"),
                ("width-two",program.replacingOccurrences(of:"n 1 J",with:"n 2 w 1 J")),
                ("missing-round-cap",program.replacingOccurrences(of:"1 J ",with:"")),
                ("missing-round-join",program.replacingOccurrences(of:"1 j ",with:"")),
                ("blue",program.replacingOccurrences(of:"0 0 0 SC",with:"0 0 1 SC")),
                ("inherited-width","2 w "+program),
                ("restored-width","q 2 w Q "+program)]
            for (label,text) in mutants {
                XCTAssertNotEqual(text,program,label)
                let changed=try DrawnUnitPaintFixture.program(product.bytes,replacingWith:text)
                XCTAssertNotEqual(changed,product.bytes,label)
                let gates=try ReviewStageVerifier.recordedTracesForQualification {XCTAssertThrowsError(try prove(changed),label)}
                XCTAssertEqual(gates.last,.newInkUsedPaintEntered,label)
                XCTAssertFalse(gates.contains(.newInkUsedPaintPassed),label)
            }
        } }
    }
}
#endif
// END PHASE B1

// Finish source candidate: generated request domain, no literal-mark selector.
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension ReviewAssetServiceTests {
    nonisolated func testFinishDrawnGeneratedExactDomainNormalProductsAfterProfileRefusal() throws {
        try NativeExecutionLane.queue.sync { try autoreleasepool {
            // Every nonrepresentable corpus input first proves a real stored
            // decimal mismatch and an actual normal-service refusal. This is
            // a no-Product control, never a best-effort preview or mark repair.
            for input in Self.phaseAInputs(typed:false) {
                if try Self.phaseADrawnExactDecimalProfile(input) {continue}
                let f=try Fixture(),id=UUID(),mapped=try Self.phaseAIndependentPlacement(input.strokes,in:input.box)
                var raw:Data?,imported:Data?,product:ReviewAssetService.ProvisionalEdit?,fault:OperationErrorCode?
                let trace=ReviewStageVerifier.recordedTracesForQualification {
                    do {product=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:input.box,mark:input.mark),
                        capture: {raw=$0},captureImported:{imported=$0})}
                    catch {fault=(error as? OperationError)?.code}
                }
                XCTAssertNil(product);XCTAssertEqual(fault,.fidelityRequiresReview)
                XCTAssertNotNil(raw);let actual=try XCTUnwrap(imported)
                XCTAssertTrue(try Self.phaseAStoredDrawnDiffers(actual,index:0,expected:mapped))
                XCTAssertTrue(trace.contains(.inkExpectedStoredEntered));XCTAssertFalse(trace.contains(.inkExpectedStoredPassed))
                XCTAssertEqual(f.bytes,try Fixture().bytes)
                add(Self.attachment(actual,name:"Finish-drawn-unrepresentable-"+input.id))
            }
            // Independent integer construction: varied 9-point marks in two
            // placements, with optional second stroke; all mapped coordinates
            // have exact finite decimals in the measured serializer domain.
            // No whole input/box/text/hash allowlist is used in production.
            for seed in 0..<4 {
                let first:[PDFPoint]=(0..<9).map { n in
                    .init(x:Double(n*2),y:Double((n*n+seed)%17))
                }
                let intrinsic = seed%2 == 0 ? [first] : [first,[.init(x:0,y:0),.init(x:16,y:16)]]
                for shift in [0.0,12.5] {
                    let box=PDFRect(x:50+shift,y:130+shift,width:100,height:100)
                    let input=PhaseAInput(id:"generated-\(seed)-\(shift)",text:nil,strokes:intrinsic,box:box)
                    XCTAssertTrue(try Self.phaseADrawnExactDecimalProfile(input))
                    let f=try Fixture(),id=UUID(),mapped=try Self.phaseAIndependentPlacement(intrinsic,in:box)
                    let expected=PDFAnnotation(bounds:Self.phaseARect(box),forType:.ink,withProperties:nil)
                    try ReviewAssetService.addPaths(mapped,to:expected)
                    guard expected.setValue(id.uuidString,forAnnotationKey:.name) else {throw OperationError(code:.verificationFailed)}
                    let snapshot=try ReviewAssetService.expectedInkGeometry(expected,id:id,requestedStrokes:mapped)
                    let p=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:box,mark:input.mark))
                    XCTAssertEqual(p.annotationID,id);XCTAssertEqual(p.signature?.mark,input.mark)
                    try Self.assertPreserved(f.bytes,p.bytes)
                    // Normal f.run already required the genuine producer's
                    // complete semantic/native proof. This extra independent
                    // request path snapshot supplies geometry only, no guessed
                    // default author/color/metadata as an expected object.
                    try ReviewAssetService.requireStoredExpectedInk(p.bytes,page:1,index:0,expected:snapshot,safePoint:{})
                    try ReviewStageVerifier.newSelectedInk(p.bytes,page:1,index:0,id:id,bounds:Self.phaseARect(box),strokes:mapped,
                        color:.init(red:0,green:0,blue:0,alpha:1),width:1,safePoint:{})
                    add(Self.attachment(p.bytes,name:"Finish-drawn-"+input.id+"-PRODUCT"))
                }
            }
        } }
    }
}
#endif

// Fresh trusted-font practical implementation: SOURCE PREPARED / UNRUN.
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension ReviewAssetServiceTests {
    nonisolated private static func finishFontPayload(_ bytes:Data,index:Int)throws->Data {
        let s=try T035PDFSyntax(bytes),pages=try s.pageReferences(),items=try s.annotations(page:pages[1])
        let a=try s.dictionary(items[index]),ap=try s.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
        guard case .stream(let form,_)=try s.resolve(try XCTUnwrap(ap[Data("N".utf8)])) else {throw OperationError(code:.verificationFailed)}
        let resources=try s.dictionary(try XCTUnwrap(form[Data("Resources".utf8)])),fonts=try s.dictionary(try XCTUnwrap(resources[Data("Font".utf8)]))
        let font=try s.dictionary(try XCTUnwrap(fonts[Data("TT1".utf8)])),descriptor=try s.dictionary(try XCTUnwrap(font[Data("FontDescriptor".utf8)]))
        guard case .stream(let d,let raw)=try s.resolve(try XCTUnwrap(descriptor[Data("FontFile2".utf8)])) else {throw OperationError(code:.verificationFailed)}
        return try s.decodedStream(raw,dictionary:d)
    }
    nonisolated func testFinishFontFreshTrustedSubsetAdaAndCompositeAndTableLosses()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            for canary in [false,true] {
                let text=canary ? "Ada e\u{0301}":"Ada",box=CGRect(x:40,y:150,width:200,height:70)
                let id=try XCTUnwrap(UUID(uuidString:canary ? SingleLineTypedProfileFixture.canaryID:SingleLineTypedProfileFixture.adaID))
                let product=try Self.singleLineImport(canary ? SingleLineTypedProfileFixture.canary:SingleLineTypedProfileFixture.ada,canary:canary)
                let genuine=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id)
                try ReviewAssetService.verifySaved(product,pageIndex:1,index:0,expected:genuine,annotationID:id,safePoint:{})
                let reference=try ReviewStageVerifier.proposedTypedSingleLineReference(text:text,fontName:"Helvetica",fontSize:66,bounds:box,safePoint:{})
                let fresh=try ReviewStageVerifier.practicalTypedPlan(text:"Ada",bounds:box,safePoint:{})
                let codes:[UInt8]=canary ? [65,100,97,32,142]:[65,100,97]
                guard reference.glyphs.count==codes.count else {throw OperationError(code:.verificationFailed)}
                let pairs=zip(codes,reference.glyphs).flatMap{[NSNumber(value:$0.0),NSNumber(value:$0.1.trustedFontGlyph)]}
                let font=try Self.finishFontPayload(product,index:0)
                func verify(_ bytes:Data,_ source:[Data]?=nil,_ glyphs:[NSNumber]?=nil)throws {
                    try LDUPdfNativeStage.verifyReviewFont(bytes,trustedTables:source ?? fresh.tables,usedGlyphs:glyphs ?? pairs,safePoint:{true})
                }
                try verify(font)
                func word(_ bytes:Data,_ at:Int,_ length:Int)->Int {bytes[at..<(at+length)].reduce(0){($0<<8)|Int($1)}}
                var table=[String:(Int,Int)]()
                for i in 0..<13 {let at=12+16*i;let tag=try XCTUnwrap(String(data:font.subdata(in:at..<at+4),encoding:.ascii));table[tag]=(word(font,at+8,4),word(font,at+12,4))}
                for tag in ["head","hhea","maxp","cmap","glyf","hmtx","loca","cvt ","fpgm","prep","name","post","Zapf"] {
                    let extent=try XCTUnwrap(table[tag]);var lost=font;lost[extent.0+extent.1-1] ^= 1
                    XCTAssertNotEqual(lost,font);XCTAssertThrowsError(try verify(lost),tag)
                }
                for mode in ["directory-checksum","overlap","notdef-hint","directory-tag","extra-byte"] {
                    var lost=font
                    switch mode {
                    case "directory-checksum":lost[19]=1
                    case "overlap":lost[23]=0
                    case "notdef-hint":let at=try XCTUnwrap(table["glyf"]);lost[at.0+20] ^= 1
                    case "directory-tag":lost[12]=65
                    default:lost.append(0)
                    }
                    XCTAssertNotEqual(lost,font,mode);XCTAssertThrowsError(try verify(lost),mode)
                }
                var wrongSource=fresh.tables;wrongSource[8][0] ^= 1 // fresh original global hint fact, not candidate
                XCTAssertThrowsError(try verify(font,wrongSource))
                var wrongPairs=pairs;wrongPairs[1]=NSNumber(value:1);XCTAssertThrowsError(try verify(font,nil,wrongPairs))
                wrongPairs=pairs;wrongPairs[0]=NSNumber(value:true);XCTAssertThrowsError(try verify(font,nil,wrongPairs))
                XCTAssertThrowsError(try LDUPdfNativeStage.verifyReviewFont(font,trustedTables:fresh.tables,usedGlyphs:pairs,safePoint:{false}))
                try verify(font) // a genuine positive must still return after all controls
            }
        }}
    }
    nonisolated private func finishFontNormalTyped(_ text:String,box:PDFRect)throws {
        let f=try Fixture(),id=UUID(),mark=ReviewVisualMark.typed(text:text,fontName:"Helvetica")
        let fresh=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:Self.phaseARect(box),safePoint:{})
        let genuine=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id,bounds:Self.phaseARect(box))
        let author=try XCTUnwrap(genuine.userName)
        var raw:Data?,imported:Data?
        defer {
            if let raw {add(Self.attachment(raw,name:"Finish-font-normal-RAW"))}
            if let imported {add(Self.attachment(imported,name:"Finish-font-normal-IMPORTED"))}
        }
        let result=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:box,mark:mark),capture:{raw=$0},captureImported:{imported=$0})
        XCTAssertEqual(result.annotationID,id);XCTAssertEqual(result.signature?.mark,mark);XCTAssertEqual(result.sourceSHA256,Self.hash(f.bytes))
        XCTAssertEqual(result.baseRevisionID,f.revision);XCTAssertEqual(result.affectedPageID,f.pages[1])
        try Self.assertPreserved(f.bytes,result.bytes)
        let saved=try Self.savedAnnotation(result.bytes,page:1)
        XCTAssertEqual(Array(saved.contents?.utf16 ?? "".utf16),Array(text.utf16));XCTAssertEqual(saved.font?.pointSize,CGFloat(fresh.size))
        try ReviewAssetService.verifySaved(result.bytes,pageIndex:1,index:0,expected:genuine,annotationID:id,safePoint:{})
        try ReviewStageVerifier.practicalSingleLineAppearance(result.bytes,page:1,index:0,id:id,bounds:Self.phaseARect(box),text:text,author:author,safePoint:{})
        add(Self.attachment(result.bytes,name:"Finish-font-normal-PRODUCT"))
    }
    nonisolated func testFinishFontPracticalLaurentNormalProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            try finishFontNormalTyped("Laurent",box:.init(x:40,y:150,width:200,height:70))
        }}
    }
    nonisolated func testT073TypedSavedAppearanceRejectsWrongMatrix() throws {
        try NativeExecutionLane.queue.sync { try autoreleasepool {
            let fixture = try Fixture(bytes: T039ReviewFixture.pdf())
            let originalContext = try fixture.context()
            var pages = originalContext.pages
            pages[1] = .init(pageID: fixture.pages[1], geometry: .init(
                mediaBox: .init(x: 0, y: 0, width: 300, height: 400),
                cropBox: .init(x: 10, y: 20, width: 280, height: 360), rotationDegrees: 90))
            let context = ReviewValidationContext(inventory: originalContext.inventory, pages: pages,
                attachmentResourceIDs: [], permissions: originalContext.permissions)
            let id = UUID(), text = "Width", bounds = CGRect(x: 64, y: 150, width: 100, height: 68)
            let placement = try ReviewStageVerifier.FormsSignaturePlacement(bounds: bounds, rotation: 90)
            let plan = try ReviewStageVerifier.practicalTypedPlan(text: text, bounds: placement.logicalBounds, safePoint: {})
            let expected = try ReviewAssetService.typedExpectedForQualification(text: text, annotationID: id, bounds: placement.logicalBounds)
            let metadata = plan.metadata(author: try XCTUnwrap(expected.userName), formsRotation: 90)
            let index = try XCTUnwrap(PDFDocument(data: fixture.bytes)?.page(at: 1)).annotations.count
            let result = try fixture.run(.placeFormsVisualSignature(pageID: fixture.pages[1], annotationID: id,
                bounds: .init(x: 64, y: 150, width: 100, height: 68), mark: .typed(text: text, fontName: "Helvetica")), context: context)
            func prove(_ bytes: Data) throws {
                try LDUPdfNativeStage.verifyPracticalReview(bytes, page: 1, annotationIndex: index,
                    annotationID: id.uuidString, metadata: metadata, safePoint: { true })
            }
            try prove(result.bytes)
            let syntax = try T035PDFSyntax(result.bytes, safePoint: {})
            let items = try syntax.annotations(page: syntax.pageReferences()[1])
            let annotation = try syntax.dictionary(items[index])
            let appearance = try syntax.dictionary(XCTUnwrap(annotation[Data("AP".utf8)]))
            guard case .reference(let formReference)? = appearance[Data("N".utf8)],
                  case .stream(let form, _) = try syntax.object(formReference),
                  case .array(let operands)? = form[Data("Matrix".utf8)], operands.count == 6 else {
                return XCTFail("Expected a selected, rotation-aware Form matrix")
            }
            let tokens = try operands.map { operand in
                guard case .number(let token) = operand else { throw OperationError(code: .unsupportedContent) }
                return token
            }
            let translationIndex = 4
            guard tokens[translationIndex].hasPrefix("1") else { return XCTFail("Expected the saved X translation to be 100") }
            let needle = Data(tokens.joined(separator: " ").utf8)
            let match = try XCTUnwrap(result.bytes.range(of: needle))
            XCTAssertNil(result.bytes.range(of: needle, in: match.upperBound..<result.bytes.endIndex))
            var damaged = result.bytes
            let translationOffset = tokens.prefix(translationIndex).reduce(0) { $0 + $1.utf8.count + 1 }
            damaged[match.lowerBound + translationOffset] = 50
            _ = try LDUPdfNativeStage.inspect(damaged, password: nil)
            XCTAssertThrowsError(try prove(damaged))
        }}
    }
    /// Actual normal Product first. Every loss keeps the original font labels,
    /// request and genuine expected object; none is a raster sensitivity claim.
    nonisolated func testFinishFontPracticalMetadataBindingsAndFontProgramLossPairs()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let f=try Fixture(),id=UUID(),text="Laurent",box=CGRect(x:40,y:150,width:200,height:70)
            let fresh=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:box,safePoint:{})
            let genuine=try ReviewAssetService.typedExpectedForQualification(text:text,annotationID:id,bounds:box)
            let author=try XCTUnwrap(genuine.userName),metadata=fresh.metadata(author:author)
            var captured:Data?
            let result=try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:.init(x:40,y:150,width:200,height:70),
                mark:.typed(text:text,fontName:"Helvetica")),capture:{captured=$0})
            let raw=try XCTUnwrap(captured),rectangle=[40,150,240,220].map{NSNumber(value:$0)}
            let facts=try LDUPdfNativeStage.inspect(f.bytes,password:nil)
            let observation=try LDUPdfNativeStage.observeSDKReview(f.bytes,candidate:raw,page:1,annotationID:id.uuidString,
                subtype:"FreeText",bounds:rectangle,metadata:metadata,safePoint:{true})
            func apply(_ candidate:Data,_ m:LDUPdfSDKReviewMetadata)throws->Data {
                try LDUPdfNativeStage.applySDKReview(f.bytes,expectedFacts:facts,candidate:candidate,observation:observation,
                    page:1,annotationID:id.uuidString,subtype:"FreeText",bounds:rectangle,metadata:m,safePoint:{true})
            }
            func prove(_ bytes:Data)throws {
                try ReviewAssetService.verifySaved(bytes,pageIndex:1,index:0,expected:genuine,annotationID:id,safePoint:{})
            }
            try prove(result.bytes);try prove(apply(raw,metadata))
            for label in ["header","private-class","private-text","private-root-key","private-RTF-size"] {
                let changed=try MeasuredGateFixture.changingBinaryArchive(raw){bytes in
                    if label=="header" {bytes[0]=0;return}
                    let needle:String
                    switch label {
                    case "private-class":needle="AKTextBoxAnnotation"
                    case "private-text":needle=text
                    case "private-root-key":needle="typingAttributesRTF"
                    default:needle="\\fs\(Int(fresh.size*2))"
                    }
                    let at=try XCTUnwrap(bytes.range(of:Data(needle.utf8)));bytes[at.lowerBound] ^= 1
                }
                XCTAssertNotEqual(changed,raw,label)
                let o=try LDUPdfNativeStage.observeSDKReview(f.bytes,candidate:changed,page:1,annotationID:id.uuidString,
                    subtype:"FreeText",bounds:rectangle,metadata:metadata,safePoint:{true})
                XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(f.bytes,expectedFacts:facts,candidate:changed,observation:o,
                    page:1,annotationID:id.uuidString,subtype:"FreeText",bounds:rectangle,metadata:metadata,safePoint:{true}),label)
            }
            var wrongTables=fresh.tables;wrongTables[8][0] ^= 1
            var wrongLayout=fresh.layout;wrongLayout[0]=NSNumber(value:1)
            var booleanLayout=fresh.layout;booleanLayout[1]=NSNumber(value:true)
            var shifted=fresh.layout;shifted[4]=NSNumber(value:fresh.glyphs[0].position.x+1)
            let b=[box.minX,box.minY,box.width,box.height].map{NSNumber(value:Double($0))}
            let variants:[(String,LDUPdfSDKReviewMetadata)]=[
                ("source-font",.init(practicalText:text,fontSize:fresh.size,bounds:b,producerAuthor:author,trustedTables:wrongTables,glyphLayout:fresh.layout)),
                ("source-glyph",.init(practicalText:text,fontSize:fresh.size,bounds:b,producerAuthor:author,trustedTables:fresh.tables,glyphLayout:wrongLayout)),
                ("boolean-code",.init(practicalText:text,fontSize:fresh.size,bounds:b,producerAuthor:author,trustedTables:fresh.tables,glyphLayout:booleanLayout)),
                ("glyph-position",.init(practicalText:text,fontSize:fresh.size,bounds:b,producerAuthor:author,trustedTables:fresh.tables,glyphLayout:shifted)),
                ("size",.init(practicalText:text,fontSize:fresh.size-1,bounds:b,producerAuthor:author,trustedTables:fresh.tables,glyphLayout:fresh.layout)),
                ("author",fresh.metadata(author:author+" changed")),
                ("box",.init(practicalText:text,fontSize:fresh.size,bounds:[41,150,200,70],producerAuthor:author,trustedTables:fresh.tables,glyphLayout:fresh.layout))]
            for (label,m) in variants {
                // Valid alternate facts can be observed without certifying
                // the candidate. Applying an observation with different facts
                // must refuse before selected import.
                XCTAssertThrowsError(try apply(raw,m),label+" observation binding")
                do {
                    let alternate=try LDUPdfNativeStage.observeSDKReview(f.bytes,candidate:raw,page:1,annotationID:id.uuidString,
                        subtype:"FreeText",bounds:rectangle,metadata:m,safePoint:{true})
                    XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(f.bytes,expectedFacts:facts,candidate:raw,observation:alternate,
                        page:1,annotationID:id.uuidString,subtype:"FreeText",bounds:rectangle,metadata:m,safePoint:{true}),label+" full conjunction")
                } catch { /* Closed malformed metadata may refuse at observation. */ }
            }
            func selected(_ syntax:T035PDFSyntax)throws->([Data:T035PDFValue],T035PDFReference,[Data:T035PDFValue],Data) {
                let pages=try syntax.pageReferences(),a=try syntax.dictionary(try syntax.annotations(page:pages[1])[0])
                let ap=try syntax.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
                guard case .reference(let ref)?=ap[Data("N".utf8)],case .stream(let d,let encoded)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                return (a,ref,d,try syntax.decodedStream(encoded,dictionary:d))
            }
            let syntax=try T035PDFSyntax(result.bytes),(_,_,_,program)=try selected(syntax)
            let originalProgram=try XCTUnwrap(String(data:program,encoding:.ascii))
            // Test-owned RFC1950 stream with stored DEFLATE blocks. Re-reading
            // proves its exact decoded program; no production encoder is used.
            func storedZlib(_ data:Data)->Data {
                var out=Data([0x78,0x01]),cursor=0,a:UInt32=1,b:UInt32=0
                for byte in data {a=(a+UInt32(byte))%65521;b=(b+a)%65521}
                repeat {
                    let n=min(65535,data.count-cursor),last=cursor+n==data.count
                    out.append(last ? 1:0);out.append(UInt8(n&255));out.append(UInt8(n>>8))
                    let inverse=n^65535;out.append(UInt8(inverse&255));out.append(UInt8(inverse>>8))
                    out.append(data.subdata(in:cursor..<cursor+n));cursor+=n
                } while cursor<data.count
                let sum=(b<<16)|a;for shift in [24,16,8,0] {out.append(UInt8((sum>>shift)&255))};return out
            }
            func replacingProgram(_ text:String)throws->Data {
                let plain=Data(text.utf8),encoded=storedZlib(plain)
                let changed=try Self.singleLineProgramMutation(result.bytes,encoded:encoded)
                let reread=try T035PDFSyntax(changed),after=try selected(reread)
                XCTAssertEqual(after.3,plain);return changed
            }
            // Recompression has no semantic role in the complete AP proof.
            try prove(replacingProgram(originalProgram))
            let losses=[("glyph",originalProgram.replacingOccurrences(of:"(L)",with:"(M)")),
                ("paint",originalProgram.replacingOccurrences(of:"0 0 0 sc",with:"0 0 1 sc")),
                ("clip",originalProgram.replacingOccurrences(of:"re W n",with:"re n")),("blank","q Q")]
            for (label,program) in losses {
                XCTAssertNotEqual(program,originalProgram,label)
                let changed=try replacingProgram(program)
                XCTAssertThrowsError(try LDUPdfNativeStage.verifyPracticalReview(changed,page:1,annotationIndex:0,
                    annotationID:id.uuidString,metadata:metadata,safePoint:{true}),label+" complete AP")
                XCTAssertThrowsError(try prove(changed),label+" genuine expected object")
            }
            var changedReference:T035PDFReference?
            let fontLoss=try ReviewFixture.mutate(result.bytes){s,objects,_ in
                let (a,_,form,_)=try selected(s),resources=try s.dictionary(try XCTUnwrap(form[Data("Resources".utf8)]))
                let fonts=try s.dictionary(try XCTUnwrap(resources[Data("Font".utf8)])),font=try s.dictionary(try XCTUnwrap(fonts[Data("TT1".utf8)]))
                let descriptor=try s.dictionary(try XCTUnwrap(font[Data("FontDescriptor".utf8)]))
                guard a[Data("Contents".utf8)] == .string(Data(text.utf8)),case .reference(let ref)?=descriptor[Data("FontFile2".utf8)],
                      case .stream(let d,var bytes)=try s.object(ref),d[Data("Filter".utf8)]==nil,bytes.count>220 else {throw OperationError(code:.verificationFailed)}
                bytes[bytes.count-1] ^= 1;objects[ref] = .stream(d,bytes);changedReference=ref
            }
            // All font dictionaries, text, AP and every unrelated object stay
            // exact. Only a byte in the selected FontFile2 payload is changed.
            let after=try T035PDFSyntax(fontLoss),ref=try XCTUnwrap(changedReference)
            XCTAssertEqual(syntax.trailer,after.trailer)
            guard case .number(let total)?=syntax.trailer[Data("Size".utf8)],let count=Int(total) else {throw OperationError(code:.verificationFailed)}
            for i in 1..<count {let r=T035PDFReference(object:i,generation:0);if r != ref {XCTAssertEqual(try syntax.object(r),try after.object(r))}}
            XCTAssertNotEqual(try Self.finishFontPayload(fontLoss,index:0),try Self.finishFontPayload(result.bytes,index:0))
            XCTAssertThrowsError(try prove(fontLoss));XCTAssertThrowsError(try apply(fontLoss,metadata),"candidate byte binding")
            try prove(apply(raw,metadata));try prove(result.bytes)
            try Self.assertPreserved(f.bytes,result.bytes)
        }}
    }
    nonisolated func testFinishFontPracticalFullNameElodieAndAlternateBoxNormalProducts()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            for (text,box) in [("Laurent Dubertrand",PDFRect(x:40,y:150,width:200,height:70)),("Élodie",.init(x:40,y:150,width:200,height:70)),("Laurent",.init(x:30,y:120,width:240,height:90))] {
                try finishFontNormalTyped(text,box:box)
            }
        }}
    }
    nonisolated func testFinishFontNonCorpusNamesSemanticAndSizeAliasesRequireNormalProducts()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            var firstFailure:(any Error)?
            for text in ["Mira Zane","a","Helvetica","Width"] {
                do {try finishFontNormalTyped(text,box:.init(x:64,y:150,width:100,height:68))}
                catch {XCTFail("Typed alias \(text): normal Product required; \(error)");if firstFailure==nil {firstFailure=error}}
            }
            if let firstFailure {throw firstFailure}
        }}
    }
    nonisolated func testFinishFontWholeLineFitBoundariesAndLatinPunctuationRequireNormalProducts()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            for (text,box) in [("Ana O'Neil",PDFRect(x:40,y:150,width:90,height:70)),
                ("Zoë-Lou",.init(x:40,y:150,width:200,height:40)),("Mira",.init(x:30,y:120,width:240,height:90))] {
                let fresh=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:Self.phaseARect(box),safePoint:{})
                XCTAssertEqual(fresh.size,floor(fresh.size));XCTAssertGreaterThan(fresh.size,0);XCTAssertLessThanOrEqual(fresh.size,72)
                XCTAssertEqual(fresh.glyphs.count,Array(text.utf16).count)
                for g in fresh.glyphs {if let outline=g.outline,!outline.isEmpty {XCTAssertTrue(Self.phaseARect(box).insetBy(dx:2,dy:2).contains(outline.boundingBoxOfPath))}}
                try finishFontNormalTyped(text,box:box)
            }
        }}
    }
    nonisolated func testFinishNativeRepairTypedIndependentStringRoleAliasesRequireNormalProducts()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            // Obtain the real author from an independently constructed genuine
            // public producer, before any candidate. No literal author pin.
            let genuineProducer=try ReviewAssetService.typedExpectedForQualification(text:"Mira Vale",annotationID:UUID())
            let author=try XCTUnwrap(genuineProducer.userName)
            var firstFailure:(any Error)?
            for text in ["a","Helvetica","Width","Reviewer",author,"Élodie"] {
                do {try finishFontNormalTyped(text,box:.init(x:64,y:150,width:100,height:68))}
                catch {XCTFail("Independent typed role \(text): normal Product required; \(error)");if firstFailure==nil {firstFailure=error}}
            }
            if let firstFailure {throw firstFailure}
        }}
    }
    nonisolated func testFinishNativeRepairAccentedControlTopRequiresNormalProducts()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            for text in ["Élodie","Álvaro"] {
                try finishFontNormalTyped(text,box:.init(x:40,y:150,width:200,height:70))
            }
        }}
    }
    nonisolated func testFinishNativeRepair2TypedWidthRequiresNormalProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            try finishFontNormalTyped("Width",box:.init(x:64,y:150,width:100,height:68))
        }}
    }
    nonisolated func testFinishNativeRepair2TypedHelveticaRequiresNormalProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            try finishFontNormalTyped("Helvetica",box:.init(x:64,y:150,width:100,height:68))
        }}
    }
    nonisolated func testFinishNativeRepair2SignerInitialsRequireNormalProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            try finishFontNormalTyped("A.L.",box:.init(x:40,y:150,width:200,height:70))
        }}
    }
    nonisolated func testFinishWrapSignatureCannotBorrowTextboxProjection()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let box=PDFRect(x:40,y:150,width:200,height:70)
            let plan=try ReviewStageVerifier.practicalTypedPlan(text:"A.L. Vale",bounds:Self.phaseARect(box),safePoint:{})
            XCTAssertThrowsError(try plan.textBoxNativeProjection(safePoint:{}))
            try finishFontNormalTyped("A.L. Vale",box:box)
        }}
    }
    nonisolated func testFinishFontUnsupportedTextAndFitCannotReturnProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let inputs:[(String,String,PDFRect)]=[
                ("CJK","東京",.init(x:40,y:150,width:200,height:70)),
                ("newline","Ada\nBo",.init(x:40,y:150,width:200,height:70)),
                ("tab","Ada\tBo",.init(x:40,y:150,width:200,height:70)),
                ("unapproved-combining","e\u{0301}",.init(x:40,y:150,width:200,height:70)),
                ("empty-inset-width","a",.init(x:40,y:150,width:4,height:70)),
                ("empty-inset-height","a",.init(x:40,y:150,width:200,height:4)),
                ("empty-inset-both","a",.init(x:40,y:150,width:4,height:4))]
            for (label,text,box) in inputs {
                let f=try Fixture(),id=UUID();var captured=false
                if label.hasPrefix("empty-inset") {XCTAssertTrue(box.width<=4 || box.height<=4,label)}
                XCTAssertThrowsError(try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:Self.phaseARect(box),safePoint:{}),label+" independent fit/domain precondition") {error in
                    XCTAssertEqual((error as? OperationError)?.code,.unsupportedContent,label)
                }
                XCTAssertThrowsError(try f.run(.placeVisualSignature(pageID:f.pages[1],annotationID:id,bounds:box,mark:.typed(text:text,fontName:"Helvetica")),capture:{_ in captured=true}),label) {error in
                    XCTAssertEqual((error as? OperationError)?.code,.unsupportedContent,label)
                }
                XCTAssertFalse(captured,label);XCTAssertEqual(f.bytes,try Fixture().bytes,label)
            }
            // The captured 5x5 input was valid automatic fitting, not a hostile
            // minimum-size case. Keep it as a real normal Product requirement.
            let small=PDFRect(x:40,y:150,width:5,height:5)
            XCTAssertEqual(try ReviewStageVerifier.practicalTypedPlan(text:"a",bounds:Self.phaseARect(small),safePoint:{}).size,1)
            try finishFontNormalTyped("a",box:small)
            try finishFontNormalTyped("Mira Vale",box:.init(x:40,y:150,width:200,height:70))
        }}
    }
}
#endif
