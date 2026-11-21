import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Approved route, distinct from the untouched raw-SDK feasibility probe.
@MainActor final class AnnotationServiceTests: XCTestCase {
    // Shared-start LINE21 is command9's shaft-only capture. Each negative is
    // constructed before XCTAssertThrowsError; native first-gate evidence is
    // deliberately left to the stable parent lane, never inferred here.
    nonisolated private static func sharedLineApply(_ bytes:Data,bounds:[NSNumber] = [38,38,142,82])throws->Data {
        let source=SharedStartLine21Fixture.source,id=SharedStartLine21Fixture.identity
        let facts=try LDUPdfNativeStage.inspect(source,password:nil)
        let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:bytes,page:1,annotationID:id,
            subtype:"Line",bounds:bounds,safePoint:{true})
        return try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observed,
            page:1,annotationID:id,subtype:"Line",bounds:bounds,safePoint:{true})
    }
    nonisolated private static func sharedLinePayload(_ bytes:Data)throws->[Data] {
        func k(_ s:String)->Data {Data(s.utf8)}
        let s=try T035PDFSyntax(bytes),p=try s.pageReferences(),items=try s.annotations(page:p[1])
        guard items.count==6 else {throw OperationError(code:.verificationFailed)}
        let a=try s.dictionary(items[5]),ap=try s.dictionary(try XCTUnwrap(a[k("AP")]))
        guard case .reference(let normal)?=ap[k("N")],case .stream(let form,let encoded)=try s.object(normal) else {throw OperationError(code:.verificationFailed)}
        let resources=try s.dictionary(try XCTUnwrap(form[k("Resources")])),spaces=try s.dictionary(try XCTUnwrap(resources[k("ColorSpace")]))
        guard Set(resources.keys)==[k("ColorSpace")],Set(spaces.keys)==[k("CS1")] else {throw OperationError(code:.verificationFailed)}
        let cs=try s.array(try XCTUnwrap(spaces[k("CS1")]))
        guard cs.count==2,cs[0] == .name(k("ICCBased")),case .reference(let icc)=cs[1],
              case .stream(let profile,let raw)=try s.object(icc),normal != icc,normal != p[1],icc != p[1] else {throw OperationError(code:.verificationFailed)}
        return [encoded,try s.decodedStream(encoded,dictionary:form),raw,try s.decodedStream(raw,dictionary:profile)]
    }
    nonisolated private static func sharedLineLiteral(_ bytes:Data)throws {
        guard try sharedLinePayload(bytes)[1]==SharedStartLine21Fixture.program else {throw OperationError(code:.fidelityRequiresReview)}
    }
    nonisolated private static func sharedLineShape(_ bytes:Data)throws {
        let id=try XCTUnwrap(UUID(uuidString:SharedStartLine21Fixture.identity))
        try ReviewStageVerifier.shapeAppearance(bytes,page:1,id:id,bounds:CGRect(x:38,y:38,width:104,height:44),
            kind:.line,points:[.init(x:40,y:40),.init(x:140,y:80)],
            color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{})
    }
    nonisolated private func sharedLinePositive()throws->Data {
        func h(_ d:Data)->String {SHA256.hash(data:d).map{String(format:"%02x",$0)}.joined()}
        func k(_ s:String)->Data {Data(s.utf8)}
        let source=SharedStartLine21Fixture.source,raw=SharedStartLine21Fixture.raw
        XCTAssertEqual(source.count,3116);XCTAssertEqual(raw.count,9330)
        XCTAssertEqual(h(source),"405a3adab428e5e5810a7ec105cb7a47148ce35b830d9103a85e0bbc098a92e7")
        XCTAssertEqual(h(raw),"bcc3ab01ab08680fa190d8016a937d399ea70262e89ae1a9011ff3a747a539b9")
        let original=try T035PDFSyntax(source),capture=try T035PDFSyntax(raw)
        let originalPages=try original.pageReferences(),capturePages=try capture.pageReferences()
        XCTAssertEqual(try original.annotations(page:originalPages[1]).count,5)
        let capturedItems=try capture.annotations(page:capturePages[1]);XCTAssertEqual(capturedItems.count,6)
        XCTAssertEqual(capturedItems[5],.reference(.init(object:13,generation:0)))
        XCTAssertNil(original.trailer[k("Info")]);XCTAssertNil(original.trailer[k("ID")])
        XCTAssertNotNil(capture.trailer[k("Info")]);XCTAssertNotNil(capture.trailer[k("ID")])
        let archive=try Native40GateFixture.archive(raw)
        XCTAssertEqual(archive.count,1789);XCTAssertEqual(h(archive),"ab74d52fcb4855ac8ee9f29d354f4409ff0af8d487b1b11029e0dcbacf0bbc41")
        XCTAssertEqual(try SharedStartLine21Fixture.token(raw,75),Data([0xa2,76,76]))
        XCTAssertEqual(try SharedStartLine21Fixture.token(raw,76),Data([0x80,8]))
        XCTAssertEqual(try SharedStartLine21Fixture.token(raw,77),Data([0x80,8])) // unused distinct slot
        let result=try Self.sharedLineApply(raw) // initial positive MUST return before paired faults
        try T035Conservation.verify(source:source,candidate:result,pageIndex:1,annotationIndex:5,operation:.add)
        let id=try XCTUnwrap(UUID(uuidString:SharedStartLine21Fixture.identity))
        try ReviewStageVerifier.storedSelection(result,page:1,index:5,id:id,subtype:"Line",bounds:CGRect(x:38,y:38,width:104,height:44))
        let saved=try T035PDFSyntax(result),p=try saved.pageReferences(),items=try saved.annotations(page:p[1]),a=try saved.dictionary(items[5])
        XCTAssertNil(saved.trailer[k("Info")]);XCTAssertNil(saved.trailer[k("ID")])
        XCTAssertNil(a[k("AAPL:AKExtras")]);XCTAssertEqual(a[k("P")],.reference(p[1]))
        XCTAssertEqual(a[k("NM")],.string(k(SharedStartLine21Fixture.identity)))
        XCTAssertEqual(a[k("T")],.string(k("Laurent Dubertrand")))
        for absent in ["Type","DA","CA","Contents","RD","IC","Border","A","AA"] {XCTAssertNil(a[k(absent)],absent)}
        XCTAssertEqual(a[k("L")],.array([40,40,140,80].map{.number(String($0))}))
        XCTAssertEqual(a[k("LE")],.array([.name(k("None")),.name(k("None"))]))
        let rawSelected=try capture.dictionary(capturedItems[5])
        XCTAssertEqual(Set(rawSelected.keys),Set(["NM","AP","C","BS","LE","L","Rect","T","AAPL:AKExtras","Subtype","F"].map(k)))
        let rawExtras=try capture.dictionary(try XCTUnwrap(rawSelected[k("AAPL:AKExtras")])),rawDuplicate=try capture.dictionary(try XCTUnwrap(rawExtras[k("AAPL:AKPDFAnnotationDictionary")]))
        XCTAssertEqual(Set(rawExtras.keys),Set(["AAPL:AKAnnotationObject","AAPL:AKPDFAnnotationDictionary"].map(k)))
        XCTAssertEqual(Set(rawDuplicate.keys),Set(["NM","C","BS","LE","L","Rect","T","Subtype","F"].map(k)))
        let savedAP=try saved.dictionary(try XCTUnwrap(a[k("AP")]))
        guard case .reference(let normal)?=savedAP[k("N")],case .stream(let form,_)=try saved.object(normal) else {throw OperationError(code:.verificationFailed)}
        XCTAssertEqual(Set(form.keys),Set(["BBox","Filter","Length","Resources","Subtype","Type"].map(k)))
        XCTAssertEqual(form[k("BBox")],.array([0,0,104,44].map{.number(String($0))}))
        XCTAssertEqual(form[k("Length")],.number("84"));XCTAssertEqual(form[k("Filter")],.name(k("FlateDecode")))
        XCTAssertNil(form[k("Matrix")]);XCTAssertEqual(a[k("BS")],.dictionary([k("W"):.number("2")]))
        XCTAssertEqual(a[k("C")],.array([1,0,0].map{.number(String($0))}));XCTAssertEqual(a[k("F")],.number("4"))
        let payload=try Self.sharedLinePayload(result)
        XCTAssertEqual(payload,try Self.sharedLinePayload(raw),"Exact encoded AND decoded AP/ICC")
        let pins=["76d48d70f99f4fa643a8d9bb4a8096dadfa801951ad0f3ce2306e1abbf8b90e8",
            "c9c30739009560d8fc42e12e02908bf2d5a5df36df0b1320f538843abc0ab269",
            "80e79ecf6f2fbcc7641c08a003c5a2331c0e703281d8d934be5643eaa558bbdb",
            "2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e"]
        XCTAssertEqual(payload.map(\.count),[84,96,2612,3144]);XCTAssertEqual(payload.map(h),pins)
        try Self.sharedLineLiteral(result)
        try ReviewStageVerifier.authoredSRGB(result,page:1,index:5,color:.init(red:1,green:0,blue:0,alpha:1),safePoint:{})
        try Self.sharedLineShape(result)
        // Active headed intent must refuse this same shaft, independently of
        // the private AKArrowAnnotation class-family spelling.
        XCTAssertThrowsError(try ReviewStageVerifier.shapeAppearance(result,page:1,id:id,
            bounds:CGRect(x:38,y:38,width:104,height:44),kind:.arrow,
            points:[.init(x:40,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{}))
        add(Self.attachment(result,"T041-Line21-positive"));return result
    }

    nonisolated func testSharedStartLine21ClosedArchiveAliasesAndPairedRefusals() throws {
        try NativeExecutionLane.queue.sync {
            let raw=SharedStartLine21Fixture.raw
            add(Self.attachment(SharedStartLine21Fixture.source,"T041-Line21-input-source"))
            add(Self.attachment(raw,"T041-Line21-input-raw"))
            _ = try sharedLinePositive()
            var controls=0
            func refused(_ changed:Data,_ label:String)throws {
                controls+=1;NSLog("T041-Line21-control:%@/earliestGate:parent-capture-required",label)
                add(Self.attachment(changed,"T041-Line21-private-"+label))
                XCTAssertThrowsError(try Self.sharedLineApply(changed),label)
                _ = try Self.sharedLineApply(raw)
            }
            let faults:[(String,Int,Data)] = [
                ("unused-int",44,Data([0x10,0])),("unused-string",44,Data([0x50])),("unused-container",44,Data([0xa0])),
                ("unused-multiset",44,Data([9])),("unused-wide-UID",53,Data([0x81,0,0])),("unused-without-witness",53,Data([0x80,21])),
                ("reachable-wide-UID",63,Data([0x81,0,5])),("semantic-cycle",63,Data([0x80,1])),("UID-range",63,Data([0x80,255])),
                ("bool-for-int",49,Data([9])),("real-for-int",49,Data([0x23,0x40,0,0,0,0,0,0,0])),
                ("int-for-real",52,Data([0x10,2])),("bool-for-real",52,Data([9])),("wrong-width",52,Data([0x23,0x40,8,0,0,0,0,0,0])),
                ("start-coordinate",81,Data([0x23,0x40,0x44,0x80,0,0,0,0,0])),
                ("end-X",97,Data([0x23,0x40,0x61,0xa0,0,0,0,0,0])),("end-Y",98,Data([0x23,0x40,0x54,0x40,0,0,0,0,0])),
                ("mid-X",107,Data([0x23,0x40,0x56,0xc0,0,0,0,0,0])),("mid-Y",108,Data([0x23,0x40,0x4e,0x80,0,0,0,0,0])),
                ("typing-nonempty",118,Data([0xa1,73])),("wrong-class-order",125,Data([0xa5,127,126,128,129,88])),
                ("point-class-reroute",78,Data([0x80,19])),("point-key-alias",90,Data([0xa2,74,73]))]
            for (label,index,value) in faults {let changed=try SharedStartLine21Fixture.slot(raw,index,value);try refused(changed,label)}
            for mode in ["header","offset-width","ref-width","root","overlap","gap","extent","physical-cycle","declared-table","extra-slot","missing-slot","over-budget"] {
                let changed=try SharedStartLine21Fixture.physicalFault(raw,mode);try refused(changed,mode)
            }
            let physicalClone=try SharedStartLine21Fixture.splitPhysicalStart(raw)
            try refused(physicalClone,"equal-value-physical-UID8-clone")
            let semanticClone=try SharedStartLine21Fixture.splitSemanticStart(raw)
            try refused(semanticClone,"equal-value-semantic-REAL40-clone-22rows")
            for (key,value) in [("unknownAction",UInt8(47)),("rotationAngle",UInt8(46))] {
                let changed=try SharedStartLine21Fixture.rootKey(raw,key,valueSlot:value);try refused(changed,"root-vocabulary-"+key)
            }
            var duplicate=try SharedStartLine21Fixture.token(raw,12);duplicate[3]=14
            let duplicateRoot=try SharedStartLine21Fixture.slot(raw,12,duplicate);try refused(duplicateRoot,"duplicate-root-key")
            for (field,target,label) in [(1,41,"private-bool"),(11,49,"code2-None-None"),(19,47,"UUID-null"),(23,57,"null-reroute"),(25,64,"start-mid-reroute")] {
                var r=try SharedStartLine21Fixture.token(raw,12);r[31+field]=UInt8(target)
                let changed=try SharedStartLine21Fixture.slot(raw,12,r);try refused(changed,label)
            }
            var rtf=try SharedStartLine21Fixture.token(raw,111);rtf[rtf.count-2]=98
            let changedRTF=try SharedStartLine21Fixture.slot(raw,111,rtf);try refused(changedRTF,"RTF-byte")
            for (slot,text,label) in [(124,"AKOtherAnnotation","unknown-class"),(68,"0.000000 0.000000 1.000000 1.000000 kCGColorSpaceSRGB 1.000000","color"),
                (66,"ZZZZZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZZZZZZZZZ","invalid-UUID"),(66,SharedStartLine21Fixture.identity,"private-equals-public-UUID"),
                (66,"770e0f44-ff0c-48f8-a464-ea2d2ca8c827","noncanonical-UUID"),(67,"Reviewer","author-mismatch")] {
                let changed=try SharedStartLine21Fixture.slot(raw,slot,SharedStartLine21Fixture.ascii(text));try refused(changed,label)
            }
            let fresh=try SharedStartLine21Fixture.slot(raw,66,SharedStartLine21Fixture.ascii("5AC32045-11E1-4A42-B441-EE6302EBF57E"))
            let freshOutput=try Self.sharedLineApply(fresh);try Self.sharedLineShape(freshOutput)
            NSLog("T041-Line21-private-constructed-controls:%ld",controls)
            _ = try sharedLinePositive()
        }
    }

    nonisolated func testSharedStartLine21StandardDuplicateResourcesAndBindings() throws {
        try NativeExecutionLane.queue.sync {
            func k(_ s:String)->Data {Data(s.utf8)}
            let raw=SharedStartLine21Fixture.raw,result=try sharedLinePositive()
            var controls=0
            func refused(_ changed:Data,_ label:String,bounds:[NSNumber] = [38,38,142,82])throws {
                controls+=1;NSLog("T041-Line21-control:%@/earliestGate:parent-capture-required",label)
                add(Self.attachment(changed,"T041-Line21-standard-"+label))
                XCTAssertThrowsError(try Self.sharedLineApply(changed,bounds:bounds),label)
                _ = try Self.sharedLineApply(raw)
            }
            let standard:[(String,T035PDFValue)] = [
                ("L",.array([41,40,140,80].map{.number(String($0))})),("Rect",.array([39,38,143,82].map{.number(String($0))})),
                ("C",.array([0,0,1].map{.number(String($0))})),("BS",.dictionary([k("W"):.number("3")])),
                ("LE",.array([.name(k("None")),.name(k("OpenArrow"))]))]
            for (key,value) in standard {for coherent in [false,true] {
                let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                    let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                    guard case .reference(let ref)=items[5] else {throw OperationError(code:.verificationFailed)}
                    var a=try s.dictionary(items[5]),e=try s.dictionary(try XCTUnwrap(a[k("AAPL:AKExtras")])),d=try s.dictionary(try XCTUnwrap(e[k("AAPL:AKPDFAnnotationDictionary")]))
                    d[k(key)]=value;if coherent {a[k(key)]=value}
                    e[k("AAPL:AKPDFAnnotationDictionary")] = .dictionary(d);a[k("AAPL:AKExtras")] = .dictionary(e);objects[ref] = .dictionary(a)
                }
                try refused(changed,(coherent ? "coherent-":"duplicate-only-")+key,
                    bounds:coherent && key=="Rect" ? [39,38,143,82]:[38,38,142,82])
            }}
            for field in ["/Unknown null","/Type null","/Type /Annot","/P null","/P 4 0 R","/DA null","/DA (x)","/CA 1","/Contents (x)","/A << /S /JavaScript >>","/AA null","/C [1 0 0]"] {
                let changed=try TextBoxSquareProfileFixture.field(raw,field);try refused(changed,"raw-field-"+field)
            }
            for mode in ["null-extras","null-wrapper-key","null-duplicate-key","nested-null-BS","public-only-L","public-only-Rect","public-only-C","public-only-BS","public-only-LE"] {
                let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                    let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                    guard case .reference(let ref)=items[5] else {throw OperationError(code:.verificationFailed)}
                    var a=try s.dictionary(items[5]),e=try s.dictionary(try XCTUnwrap(a[k("AAPL:AKExtras")])),d=try s.dictionary(try XCTUnwrap(e[k("AAPL:AKPDFAnnotationDictionary")]))
                    if mode=="null-extras" {a[k("AAPL:AKExtras")] = .null}
                    else if mode.hasPrefix("public-only-") {let key=String(mode.dropFirst(12));a[k(key)]=try XCTUnwrap(standard.first{$0.0==key}?.1)}
                    else {
                        if mode=="null-wrapper-key" {e[k("Unknown")] = .null}
                        else if mode=="null-duplicate-key" {d[k("Unknown")] = .null}
                        else {d[k("BS")] = .dictionary([k("W"):.number("2"),k("Unknown"):.null])}
                        e[k("AAPL:AKPDFAnnotationDictionary")] = .dictionary(d);a[k("AAPL:AKExtras")] = .dictionary(e)
                    };objects[ref] = .dictionary(a)
                };try refused(changed,mode)
            }
            let typedFaults:[(String,T035PDFValue)] = [
                ("F",.boolean(true)),("F",.number("4.0")),("C",.array([.boolean(true),.number("0"),.number("0")])),
                ("BS",.dictionary([k("W"):.number("2.0")])),("L",.array([.number("40.0"),.number("40"),.number("140"),.number("80")])),
                ("Rect",.array([.number("38.0"),.number("38"),.number("142"),.number("82")])),("Subtype",.name(k("Square")))]
            for (i,fault) in typedFaults.enumerated() {
                let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                    let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                    guard case .reference(let ref)=items[5] else {throw OperationError(code:.verificationFailed)}
                    var a=try s.dictionary(items[5]),e=try s.dictionary(try XCTUnwrap(a[k("AAPL:AKExtras")])),d=try s.dictionary(try XCTUnwrap(e[k("AAPL:AKPDFAnnotationDictionary")]))
                    a[k(fault.0)]=fault.1;d[k(fault.0)]=fault.1;e[k("AAPL:AKPDFAnnotationDictionary")] = .dictionary(d)
                    a[k("AAPL:AKExtras")] = .dictionary(e);objects[ref] = .dictionary(a)
                };try refused(changed,"coherent-public-kind-\(i)-"+fault.0)
            }
            let missingExtras=try ReviewFixture.mutate(raw){s,objects,_ in
                let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                guard case .reference(let ref)=items[5] else {throw OperationError(code:.verificationFailed)}
                var a=try s.dictionary(items[5]);a.removeValue(forKey:k("AAPL:AKExtras"));objects[ref] = .dictionary(a)
            };try refused(missingExtras,"missing-extras-fixed-domain")
            for mode in ["Matrix","BBox","foreignICC","ICCcycle","unusedDependency","ICCpayload","ICCtagExtent"] {
                let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                    let p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[5]),ap=try s.dictionary(try XCTUnwrap(a[k("AP")]))
                    guard case .reference(let normal)?=ap[k("N")],case .stream(var form,let bytes)=try s.object(normal) else {throw OperationError(code:.verificationFailed)}
                    var resources=try s.dictionary(try XCTUnwrap(form[k("Resources")])),spaces=try s.dictionary(try XCTUnwrap(resources[k("ColorSpace")]))
                    let cs=try s.array(try XCTUnwrap(spaces[k("CS1")]))
                    if mode=="Matrix" {form[k("Matrix")] = .array([1,0,0,1,1,0].map{.number(String($0))})}
                    if mode=="BBox" {form[k("BBox")] = .array([0,0,103,44].map{.number(String($0))})}
                    if mode=="foreignICC" || mode=="ICCcycle" {spaces[k("CS1")] = .array([.name(k("ICCBased")),.reference(mode=="foreignICC" ? p[0]:normal)]);resources[k("ColorSpace")] = .dictionary(spaces)}
                    if mode=="unusedDependency" {resources[k("Font")] = .dictionary([k("Unused"):.reference(p[0])])}
                    if mode=="ICCpayload" || mode=="ICCtagExtent" {
                        guard case .reference(let icc)=cs[1],case .stream(var profile,let encoded)=try s.object(icc) else {throw OperationError(code:.verificationFailed)}
                        var payload=try s.decodedStream(encoded,dictionary:profile)
                        payload[mode=="ICCpayload" ? 24:139] ^= 0xff
                        profile.removeValue(forKey:k("Filter"));profile[k("Length")] = .number(String(payload.count));objects[icc] = .stream(profile,payload)
                    }
                    form[k("Resources")] = .dictionary(resources);objects[normal] = .stream(form,bytes)
                };try refused(changed,mode)
            }
            for (label,encoded) in SharedStartLine21Fixture.literalProgramFaults {
                let changed=try SharedStartLine21Fixture.replacingPayload(raw,icc:false,encoded:encoded)
                try refused(changed,"same-extent-encoded-AP-"+label)
            }
            let iccLoss=try SharedStartLine21Fixture.replacingPayload(raw,icc:true,encoded:SharedStartLine21Fixture.sameExtentICCLoss)
            try refused(iccLoss,"same-extent-encoded-ICC-payload")
            for (authorIndex,author) in ["A\0B",String(repeating:"x",count:129),"é"].enumerated() {
                let token:Data
                if let ascii=author.data(using:.ascii) {token=Data([0x5f,0x10,UInt8(ascii.count)])+ascii}
                else {token=Data([0x61,0,0xe9])}
                let changed=try SharedStartLine21Fixture.slot(raw,67,token);try refused(changed,"private-author-domain-\(authorIndex)")
            }
            let source=SharedStartLine21Fixture.source,id=SharedStartLine21Fixture.identity,bounds:[NSNumber]=[38,38,142,82]
            let facts=try LDUPdfNativeStage.inspect(source,password:nil)
            let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:"Line",bounds:bounds,safePoint:{true})
            for mode in ["source","candidate","page","identity","subtype","bounds","current-facts","cancel"] {
                var current=facts;if mode=="current-facts" {current["pageCount"] = NSNumber(value:99)}
                XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(mode=="source" ? source+Data([10]):source,
                    expectedFacts:current,candidate:mode=="candidate" ? raw+Data([10]):raw,observation:observed,
                    page:mode=="page" ? 0:1,annotationID:mode=="identity" ? UUID().uuidString:id,
                    subtype:mode=="subtype" ? "Square":"Line",bounds:mode=="bounds" ? [39,38,143,82]:bounds,
                    safePoint:{mode != "cancel"}),mode)
            }
            for mode in ["Info","ID","reply","stream","alias"] {
                let changed=try ReviewFixture.mutate(result){s,objects,trailer in
                    if mode=="Info" {trailer[k("Info")] = .dictionary([k("Producer"):.string(k("SDK"))]);return}
                    if mode=="ID" {trailer[k("ID")] = .array([.string(Data([1])),.string(Data([1]))]);return}
                    let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                    if mode=="reply" {guard case .reference(let ref)=items[3] else {throw OperationError(code:.verificationFailed)};var a=try s.dictionary(items[3]);a.removeValue(forKey:k("IRT"));objects[ref] = .dictionary(a)}
                    else if mode=="stream" {guard case .reference(let ref)?=try s.dictionary(.reference(p[0]))[k("Contents")],case .stream(var d,let bytes)=try s.object(ref) else {throw OperationError(code:.verificationFailed)};let changed=bytes+Data([32]);d[k("Length")] = .number(String(changed.count));objects[ref] = .stream(d,changed)}
                    else {
                        var page=try s.dictionary(.reference(p[0])),resources=try s.dictionary(try XCTUnwrap(page[k("Resources")])),fonts=try s.dictionary(try XCTUnwrap(resources[k("Font")]))
                        let originalFont=try XCTUnwrap(fonts[k("F1")]),clone=T035PDFReference(object:(objects.keys.map(\.object).max() ?? 0)+1,generation:0)
                        objects[clone]=try s.resolve(originalFont);fonts[k("F1")] = .reference(clone)
                        resources[k("Font")] = .dictionary(fonts);page[k("Resources")] = .dictionary(resources);objects[p[0]] = .dictionary(page)
                    }
                }
                XCTAssertThrowsError(try T035Conservation.verify(source:source,candidate:changed,pageIndex:1,annotationIndex:5,operation:.add),mode)
            }
            NSLog("T041-Line21-standard-constructed-controls:%ld",controls)
            _ = try sharedLinePositive()
        }
    }

    nonisolated func testSharedStartLine21IndependentSavedPaintMaskAndLiteralControls() throws {
        try NativeExecutionLane.queue.sync {
            let result=try sharedLinePositive(),raw=SharedStartLine21Fixture.raw
            let id=try XCTUnwrap(UUID(uuidString:SharedStartLine21Fixture.identity))
            let modes=["added-head","shifted","clipped","blank-used-CS1","blue","width","wrong-family","extra-paint"]
            for mode in modes {
                let edit:(inout [Data:T035PDFValue],inout [Data:T035PDFValue],inout Data)throws->Void = {_,_,program in
                    if mode=="added-head" {program+=Data(" q /CS1 CS 1 0 0 SC 2 w 1 J 94 42 m 102 42 l 96 34 l S Q".utf8)}
                    else if mode=="shifted" {program=Data("q 1 0 0 1 16 0 cm ".utf8)+program+Data(" Q".utf8)}
                    else if mode=="clipped" {program=Data("q 0 0 1 1 re W n ".utf8)+program+Data(" Q".utf8)}
                    else if mode=="blank-used-CS1" {program=Data("q /CS1 CS 1 0 0 SC 2 w 0 0 m 0 0 l S Q".utf8)}
                    else if mode=="wrong-family" {program=Data("q /CS1 CS 1 0 0 SC 2 w 2 2 100 40 re S Q".utf8)}
                    else if mode=="extra-paint" {program+=Data(" q /CS1 CS 1 0 0 SC 8 w 10 30 m 80 8 l S Q".utf8)}
                    else {let old=mode=="blue" ? "1 0 0 SC":"2 w",new=mode=="blue" ? "0 0 1 SC":"8 w";let at=try XCTUnwrap(program.range(of:Data(old.utf8)));program.replaceSubrange(at,with:Data(new.utf8))}
                }
                let rawLoss=try Self.inkAP(raw,index:5,change:edit)
                add(Self.attachment(rawLoss,"T041-Line21-import-program-"+mode))
                XCTAssertThrowsError(try Self.sharedLineApply(rawLoss),"import literal/dictionary detector; earliest gate UNOBSERVED")
                let changed=try Self.inkAP(result,index:5,change:edit)
                NSLog("T041-Line21-saved-consumer-before:%@",mode)
                _ = try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{})
                NSLog("T041-Line21-saved-consumer-RETURN:%@",mode)
                XCTAssertThrowsError(try Self.sharedLineLiteral(changed),mode+" independent literal-program equality")
                NSLog("T041-Line21-independent-shape-before:%@",mode)
                XCTAssertThrowsError(try Self.sharedLineShape(changed),mode+" independent request-derived mask")
                try Self.sharedLineShape(result);try Self.sharedLineLiteral(result)
                add(Self.attachment(changed,"T041-Line21-saved-paint-"+mode))
            }
            NSLog("T041-Line21-paint-constructed-controls:%ld",modes.count)
            _ = try sharedLinePositive()
        }
    }

    nonisolated func testSharedStartLine21CurrentProducerAndImmutableRequestControls() throws {
        try NativeExecutionLane.queue.sync {
            _ = try sharedLinePositive()
            let source=SharedStartLine21Fixture.source,pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
            let command=ReviewCommand.addShape(pageID:pages[1],annotationID:id,kind:.line,
                points:[.init(x:40,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2)
            let product=try Self.run(source,pages:pages,command:command)
            try T035Conservation.verify(source:source,candidate:product.bytes,pageIndex:1,annotationIndex:5,operation:.add)
            try ReviewStageVerifier.authoredSRGB(product.bytes,page:1,index:5,color:.init(red:1,green:0,blue:0,alpha:1),safePoint:{})
            try ReviewStageVerifier.shapeAppearance(product.bytes,page:1,id:id,bounds:CGRect(x:38,y:38,width:104,height:44),kind:.line,
                points:[.init(x:40,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{})
            for mode in ["cancel","permission","revision"] {
                XCTAssertThrowsError(try Self.run(source,pages:pages,command:command,cancelled:mode=="cancel",annotate:mode != "permission",stale:mode=="revision"),mode)
            }
            add(Self.attachment(product.bytes,"T041-Line21-current-producer-positive"))
        }
    }

    nonisolated private static func circleApply(_ bytes:Data,bounds:[NSNumber] = [38,78,162,142])throws->Data {
        let source=CircleProfileFixture.source,id=CircleProfileFixture.identity
        let facts=try LDUPdfNativeStage.inspect(source,password:nil)
        let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:bytes,page:1,annotationID:id,
            subtype:"Circle",bounds:bounds,safePoint:{true})
        return try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observed,
            page:1,annotationID:id,subtype:"Circle",bounds:bounds,safePoint:{true})
    }
    nonisolated private static func circlePayload(_ bytes:Data)throws->[Data] {
        func key(_ text:String)->Data {Data(text.utf8)}
        let s=try T035PDFSyntax(bytes),p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[7])
        let ap=try s.dictionary(try XCTUnwrap(a[key("AP")]))
        guard case .reference(let normal)?=ap[key("N")],case .stream(let form,let encoded)=try s.object(normal) else {throw OperationError(code:.verificationFailed)}
        XCTAssertEqual(form[key("BBox")],.array([0,0,124,64].map{.number(String($0))}));XCTAssertNil(form[key("Matrix")])
        let resources=try s.dictionary(try XCTUnwrap(form[key("Resources")]))
        XCTAssertEqual(Set(resources.keys),[key("ColorSpace")])
        let spaces=try s.dictionary(try XCTUnwrap(resources[key("ColorSpace")]))
        XCTAssertEqual(Set(spaces.keys),[key("CS1")])
        let cs=try s.array(try XCTUnwrap(spaces[key("CS1")]))
        guard cs.count==2,cs[0] == .name(key("ICCBased")),case .reference(let icc)=cs[1],
              case .stream(let profile,let raw)=try s.object(icc) else {throw OperationError(code:.verificationFailed)}
        XCTAssertNotEqual(normal,icc);XCTAssertNotEqual(normal,p[1]);XCTAssertNotEqual(icc,p[1])
        return [encoded,try s.decodedStream(encoded,dictionary:form),raw,try s.decodedStream(raw,dictionary:profile)]
    }
    nonisolated private static func circleAppearance(_ bytes:Data)throws {
        // Expectations come from the original request/approved new-sRGB
        // contract, never candidate geometry or its stored path control points.
        let id=try XCTUnwrap(UUID(uuidString:CircleProfileFixture.identity))
        let red=PDFColorValue(red:1,green:0,blue:0,alpha:1)
        try ReviewStageVerifier.authoredSRGB(bytes,page:1,index:7,color:red,safePoint:{})
        try ReviewStageVerifier.shapeAppearance(bytes,page:1,id:id,bounds:CGRect(x:38,y:78,width:124,height:64),
            kind:.ellipse,points:[.init(x:40,y:80),.init(x:160,y:140)],color:red,width:2,safePoint:{})
    }
    nonisolated private func circlePositive()throws->Data {
        func hash(_ bytes:Data)->String {SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()}
        let source=CircleProfileFixture.source,raw=CircleProfileFixture.raw
        XCTAssertEqual(hash(source),"43ee7c57963ac2a117549ffdd71f648c2be76e88716081da60cc9993fe80d3c1")
        XCTAssertEqual(hash(raw),"36b9594a42344cb990883cfecf0a9d5d73bde7871552b46f56460da0e66fa563")
        // Throws stop this test before ANY negative can count as evidence.
        let result=try Self.circleApply(raw)
        try T035Conservation.verify(source:source,candidate:result,pageIndex:1,annotationIndex:7,operation:.add)
        let id=try XCTUnwrap(UUID(uuidString:CircleProfileFixture.identity)),box=CGRect(x:38,y:78,width:124,height:64)
        try ReviewStageVerifier.storedSelection(result,page:1,index:7,id:id,subtype:"Circle",bounds:box)
        let s=try T035PDFSyntax(result),p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[7])
        XCTAssertNil(a[Data("AAPL:AKExtras".utf8)]);XCTAssertEqual(a[Data("P".utf8)],.reference(p[1]))
        XCTAssertEqual(a[Data("NM".utf8)],.string(Data(CircleProfileFixture.identity.utf8)))
        XCTAssertEqual(a[Data("T".utf8)],.string(Data("Laurent Dubertrand".utf8)))
        let captured=try Self.circlePayload(raw),actual=try Self.circlePayload(result)
        XCTAssertEqual(actual,captured,"Both encoded and decoded AP AND ICC bytes must survive import")
        XCTAssertEqual(actual[1],CircleProfileFixture.program)
        XCTAssertEqual(hash(actual[1]),"ebcc4d0a6d4fd7a32ba6e4114d8d1748151b99eca9618a48072f9bb960e56c5b")
        XCTAssertEqual(actual[3].count,3144);XCTAssertEqual(hash(actual[3]),"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e")
        let words=try XCTUnwrap(String(data:actual[1],encoding:.ascii)).split(whereSeparator:{$0.isWhitespace})
        XCTAssertEqual(words.filter{$0=="c"}.count,4);XCTAssertEqual(words.filter{$0=="m"}.count,1)
        XCTAssertEqual(words.filter{$0=="re"}.count,1);XCTAssertTrue(words.joined(separator:" ").contains("re W n"))
        XCTAssertTrue(words.joined(separator:" ").hasSuffix("c h S Q Q"))
        try Self.circleAppearance(result)
        add(Self.attachment(result,"T041-Circle20-measured-import-positive"))
        return result
    }

    nonisolated func testMeasuredCircle20ClosedPhysicalSemanticProfileAndPairedRefusals() throws {
        try NativeExecutionLane.queue.sync {
            let raw=CircleProfileFixture.raw
            _ = try circlePositive()
            func refused(_ changed:Data,_ label:String)throws {
                NSLog("T041-circle-profile-control:%@",label)
                add(Self.attachment(changed,"T041-Circle20-private-"+label))
                XCTAssertThrowsError(try Self.circleApply(changed),label)
                let control=try Self.circleApply(raw)
                try T035Conservation.verify(source:CircleProfileFixture.source,candidate:control,pageIndex:1,annotationIndex:7,operation:.add)
            }
            let faults:[(String,Int,Data)] = [
                ("unused-integer",40,Data([0x10,0])),("unused-string",40,Data([0x50])),
                ("unused-container",40,Data([0xa0])),("unused-multiset",40,Data([8])),
                ("unused-wide-UID",52,Data([0x81,0,0])),("unused-unknown-UID",52,Data([0x80,255])),
                ("semantic-cycle",53,Data([0x80,1])),("UID-range",53,Data([0x80,255])),
                ("reachable-wide-UID",53,Data([0x81,0,5])),("bool-not-real",49,Data([9])),
                ("int-not-real",49,Data([0x10,2])),("wrong-real-width",49,Data([0x23,0x40,8,0,0,0,0,0,0])),
                ("private-width",83,Data([0x23,0x40,0x5f,0x40,0,0,0,0,0])),
                ("private-height",84,Data([0x23,0x40,0x50,0x40,0,0,0,0,0])),
                ("private-Y",85,Data([0x23,0x40,0x53,0xc0,0,0,0,0,0])),
                ("private-X",86,Data([0x23,0x40,0x43,0x80,0,0,0,0,0])),
                ("typing-nonempty",103,Data([0xa1,69])),("stroke-null",54,Data([0x80,0])),
                ("class-order",110,Data([0xa6,112,111,113,114,115,93]))]
            for (label,index,token) in faults {
                let changed=try CircleProfileFixture.slot(raw,index,token)
                try refused(changed,label)
            }
            for mode in ["header","offset-width","ref-width","overlap","extent","root","physical-cycle","gap","physical117"] {
                let changed=try CircleProfileFixture.physicalFault(raw,mode)
                try refused(changed,mode)
            }
            var semantic=try CircleProfileFixture.token(raw,10);semantic[2]=21;semantic.append(11)
            let extraSemantic=try CircleProfileFixture.slot(raw,10,semantic)
            try refused(extraSemantic,"extra-semantic-null")
            // Still20 semantic rows: wrong Square class spelling/vector, a
            // real+0 corner field, and a mixed Square physical dictionary.
            for slot in [109,111] {
                let changed=try CircleProfileFixture.slot(raw,slot,CircleProfileFixture.ascii("AKRectAnnotation"))
                try refused(changed,"Square-class-\(slot)")
            }
            let squareClass=try CircleProfileFixture.slot(raw,109,CircleProfileFixture.ascii("AKRectAnnotation"))
            let squareClassVector=try CircleProfileFixture.slot(squareClass,111,CircleProfileFixture.ascii("AKRectAnnotation"))
            try refused(squareClassVector,"coherent-Square-class-vector-semantic20")
            let invalidUUID=try CircleProfileFixture.slot(raw,62,CircleProfileFixture.ascii("ZZZZZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZZZZZZZZZ"))
            try refused(invalidUUID,"invalid-private-UUID")
            let rootKeys:[(String,UInt8,String)] = [("cornerRadius",44,"corner-real-zero"),("cornerRadius",47,"corner-bool"),
                ("cornerRadius",45,"corner-UID-null"),("unknownAction",45,"unknown-null-key")]
            for (key,value,label) in rootKeys {
                let changed=try CircleProfileFixture.rootKey(raw,key,valueSlot:value)
                try refused(changed,label)
            }
            let squareRoot=try TextBoxSquareProfileFixture.token(TextBoxSquareProfileFixture.square,12)
            let mixed=try CircleProfileFixture.slot(raw,12,squareRoot)
            try refused(mixed,"mixed-Square-recipe")
            let root=try CircleProfileFixture.token(raw,12)
            for (field,target,label) in [(1,47,"fixed-height"),(3,47,"fixed-width"),(12,51,"brush"),
                (15,54,"fill"),(20,39,"shadow"),(22,39,"dash"),(7,49,"rotation")] {
                var changedRoot=root;changedRoot[29+field]=UInt8(target)
                let changed=try CircleProfileFixture.slot(raw,12,changedRoot)
                try refused(changed,label)
            }
            var duplicate=root;duplicate[3]=32
            let duplicateKey=try CircleProfileFixture.slot(raw,12,duplicate)
            try refused(duplicateKey,"duplicate-key")
            var rtf=try CircleProfileFixture.token(raw,96);rtf[rtf.count-2]=98
            let changedRTF=try CircleProfileFixture.slot(raw,96,rtf)
            try refused(changedRTF,"placeholder-RTF")
            for (old,new) in [("kCGColorSpaceSRGB","kCGColorSpaceXXXX"),("\\fs24","\\fs26"),
                ("1.000000 0.000000 0.000000 1.000000","0.000000 0.000000 1.000000 1.000000"),
                ("23E6336B-5A27-40BB-A59C-5FC980885574",CircleProfileFixture.identity),
                ("Laurent Dubertrand","Unknown XXXXXXXXXX")] {
                let changed=try CapturedSDKProfileFixture.changingArchive(raw,old:old,new:new)
                try refused(changed,"literal-"+old)
            }
            // Fresh valid distinct private UUID uses ONLY the already-bound
            // dynamic slot. This is not a frozen unrelated UUID allowance.
            let fresh=try CircleProfileFixture.slot(raw,62,CircleProfileFixture.ascii("5AC32045-11E1-4A42-B441-EE6302EBF57E"))
            let freshResult=try Self.circleApply(fresh)
            try T035Conservation.verify(source:CircleProfileFixture.source,candidate:freshResult,pageIndex:1,annotationIndex:7,operation:.add)
            try Self.circleAppearance(freshResult)
        }
    }

    nonisolated func testMeasuredCircle20StandardDuplicateIdentityResourcesAndAPRefusals() throws {
        try NativeExecutionLane.queue.sync {
            let raw=CircleProfileFixture.raw,result=try circlePositive()
            func refused(_ changed:Data,_ label:String,bounds:[NSNumber] = [38,78,162,142])throws {
                NSLog("T041-circle-standard-control:%@",label)
                add(Self.attachment(changed,"T041-Circle20-standard-"+label))
                XCTAssertThrowsError(try Self.circleApply(changed,bounds:bounds),label)
                _ = try Self.circleApply(raw)
            }
            for (old,new,label) in [("/C [ 1 0 0 ]","/C [ 0 0 1 ]","color"),
                ("[ 38 78 162 142 ]","[ 39 78 163 142 ]","rectangle"),
                ("/RD [ 2 2 2 2 ]","/RD [ 1 2 2 2 ]","RD"),("/W 2","/W 3","BS")] {
                let onlyDuplicate=try TextBoxSquareProfileFixture.literal(raw,old:old,new:new,occurrence:1)
                try refused(onlyDuplicate,"duplicate-only-"+label)
                let coherent=try TextBoxSquareProfileFixture.literal(raw,old:old,new:new)
                try refused(coherent,"coherent-"+label,bounds:label=="rectangle" ? [39,78,163,142]:[38,78,162,142])
            }
            for field in ["/Unexpected null","/Type null","/P null","/P 4 0 R","/IC [1 0 0]","/CA 1","/DA null","/Contents (hidden)","/A << /S /JavaScript >>"] {
                let changed=try TextBoxSquareProfileFixture.field(raw,field)
                try refused(changed,field)
            }
            for mode in ["null-extras","unknown-null-wrapper","unknown-null-duplicate","nested-null-BS"] {
                let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                    func key(_ text:String)->Data{Data(text.utf8)}
                    let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                    guard case .reference(let ref)=items[7] else {throw OperationError(code:.verificationFailed)}
                    var a=try s.dictionary(items[7]),extras=try s.dictionary(try XCTUnwrap(a[key("AAPL:AKExtras")]))
                    if mode=="null-extras" {a[key("AAPL:AKExtras")] = .null}
                    else {
                        if mode=="unknown-null-wrapper" {extras[key("Unknown")] = .null}
                        else {
                            var duplicate=try s.dictionary(try XCTUnwrap(extras[key("AAPL:AKPDFAnnotationDictionary")]))
                            if mode=="unknown-null-duplicate" {duplicate[key("Unknown")] = .null}
                            else {
                                var border=try s.dictionary(try XCTUnwrap(duplicate[key("BS")]))
                                border[key("Unknown")] = .null;duplicate[key("BS")] = .dictionary(border)
                            }
                            extras[key("AAPL:AKPDFAnnotationDictionary")] = .dictionary(duplicate)
                        }
                        a[key("AAPL:AKExtras")] = .dictionary(extras)
                    }
                    objects[ref] = .dictionary(a)
                }
                try refused(changed,mode)
            }
            let apRoot=try TextBoxSquareProfileFixture.literal(raw,old:"/N 24 0 R",new:"/N 17 0 R")
            try refused(apRoot,"AP-root-backedge")
            for author in ["Other reviewer","A\0B",String(repeating:"x",count:129),"é"] {
                // Constructor throws remain test failures; over-cap/non-ASCII
                // tokens are deliberately constructed directly for refusals.
                let token:Data
                if let ascii=author.data(using:.ascii),ascii.count<=255 {
                    token=(ascii.count<15 ? Data([UInt8(0x50+ascii.count)]) : Data([0x5f,0x10,UInt8(ascii.count)]))+ascii
                } else {token=Data([0x61,0,0xe9])}
                let changed=try CircleProfileFixture.slot(raw,63,token)
                try refused(changed,"private-author")
            }
            // Valid author-bound dynamic positive, no normalization/truncation.
            let privateAuthor=try CircleProfileFixture.slot(raw,63,CircleProfileFixture.ascii("Circle reviewer"))
            let authorBound=try ReviewFixture.mutate(privateAuthor){s,objects,_ in
                func key(_ text:String)->Data{Data(text.utf8)}
                let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                guard case .reference(let ref)=items[7] else {throw OperationError(code:.verificationFailed)}
                var a=try s.dictionary(items[7]),extras=try s.dictionary(try XCTUnwrap(a[key("AAPL:AKExtras")])),d=try s.dictionary(try XCTUnwrap(extras[key("AAPL:AKPDFAnnotationDictionary")]))
                a[key("T")] = .string(key("Circle reviewer"));d[key("T")] = .string(key("Circle reviewer"))
                extras[key("AAPL:AKPDFAnnotationDictionary")] = .dictionary(d);a[key("AAPL:AKExtras")] = .dictionary(extras);objects[ref] = .dictionary(a)
            }
            let authorResult=try Self.circleApply(authorBound)
            try T035Conservation.verify(source:CircleProfileFixture.source,candidate:authorResult,pageIndex:1,annotationIndex:7,operation:.add)
            try Self.circleAppearance(authorResult)
            let source=CircleProfileFixture.source,identity=CircleProfileFixture.identity,bounds:[NSNumber]=[38,78,162,142]
            let facts=try LDUPdfNativeStage.inspect(source,password:nil)
            let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:identity,subtype:"Circle",bounds:bounds,safePoint:{true})
            let foreignSource=source+Data("\n".utf8),foreignCandidate=raw+Data("\n".utf8),foreignID=UUID().uuidString
            for mode in ["source","candidate","page","identity","subtype","bounds"] {
                XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(mode=="source" ? foreignSource:source,
                    expectedFacts:facts,candidate:mode=="candidate" ? foreignCandidate:raw,observation:observed,
                    page:mode=="page" ? 0:1,annotationID:mode=="identity" ? foreignID:identity,
                    subtype:mode=="subtype" ? "Square":"Circle",bounds:mode=="bounds" ? [39,78,163,142]:bounds,safePoint:{true}),mode)
            }
            for mode in ["BBox","Matrix","foreignICC","unusedFont","ICCpayload","ICCcycle"] {
                let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                    func key(_ text:String)->Data{Data(text.utf8)}
                    let p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[7]),ap=try s.dictionary(try XCTUnwrap(a[key("AP")]))
                    guard case .reference(let normal)?=ap[key("N")],case .stream(var form,let bytes)=try s.object(normal) else {throw OperationError(code:.verificationFailed)}
                    var resources=try s.dictionary(try XCTUnwrap(form[key("Resources")])),spaces=try s.dictionary(try XCTUnwrap(resources[key("ColorSpace")]))
                    let cs=try s.array(try XCTUnwrap(spaces[key("CS1")]))
                    if mode=="BBox" {form[key("BBox")] = .array([0,0,123,64].map{.number(String($0))})}
                    if mode=="Matrix" {form[key("Matrix")] = .array([1,0,0,1,1,0].map{.number(String($0))})}
                    if mode=="foreignICC" || mode=="ICCcycle" {
                        spaces[key("CS1")] = .array([.name(key("ICCBased")),.reference(mode=="foreignICC" ? p[0]:normal)])
                        resources[key("ColorSpace")] = .dictionary(spaces)
                    }
                    if mode=="unusedFont" {resources[key("Font")] = .dictionary([key("Unused"):.reference(p[0])])}
                    if mode=="ICCpayload" {
                        guard case .reference(let icc)=cs[1],case .stream(var profile,_)=try s.object(icc) else {throw OperationError(code:.verificationFailed)}
                        let generic=try Self.measuredGenericRGB()
                        profile[key("Length")] = .number(String(generic.count));profile.removeValue(forKey:key("Filter"));objects[icc] = .stream(profile,generic)
                    }
                    form[key("Resources")] = .dictionary(resources);objects[normal] = .stream(form,bytes)
                }
                try refused(changed,mode)
            }
            let changedPayload=try CircleProfileFixture.changedICCPayload(raw)
            try refused(changedPayload,"same-extents-ICC-payload")
            for (label,encoded) in CircleProfileFixture.literalProgramFaults {
                let changed=try CircleProfileFixture.encodedProgram(raw,encoded)
                try refused(changed,"literal-program-"+label)
            }
            for mode in ["curve","close","fill","rectangle"] {
                let changed=try Self.inkAP(raw,index:7){_,_,program in
                    let old=mode=="curve" ? "160 126.5685" : mode=="close" ? "c h S" : mode=="fill" ? "h S" : "160 110\nm"
                    let new=mode=="curve" ? "160 146.5685" : mode=="close" ? "c S" : mode=="fill" ? "h f" : "40 80 120 60 re S 160 110 m"
                    let at=try XCTUnwrap(program.range(of:Data(old.utf8)));program.replaceSubrange(at,with:Data(new.utf8))
                }
                // Unfiltered test mutation can stop at the earlier AP recipe
                // dictionary gate. This is NOT evidence of shape-mask reach.
                try refused(changed,"AP-recipe-"+mode)
            }
            // Protected original graph/IDs/Info/aliases remain independent of
            // omission. The existing conservation check must detect each loss.
            for mode in ["ID","Info","T041Private","T041Alias"] {
                let changed=try ReviewFixture.mutate(result){s,objects,trailer in
                    let key=Data(mode.utf8)
                    if mode=="ID" {trailer[key] = .array([.string(Data([0])),.string(Data([1]))]);return}
                    if mode=="Info" {trailer.removeValue(forKey:key);return}
                    guard case .reference(let ref)?=trailer[Data("Root".utf8)] else {throw OperationError(code:.verificationFailed)}
                    var catalog=try s.dictionary(.reference(ref));catalog[key] = .null;objects[ref] = .dictionary(catalog)
                }
                XCTAssertThrowsError(try T035Conservation.verify(source:CircleProfileFixture.source,candidate:changed,pageIndex:1,annotationIndex:7,operation:.add),mode)
            }
        }
    }

    nonisolated func testMeasuredCircle20IndependentSavedShapeMaskRejectsPairedPaintLosses() throws {
        try NativeExecutionLane.queue.sync {
            let result=try circlePositive(),id=try XCTUnwrap(UUID(uuidString:CircleProfileFixture.identity))
            for mode in ["Square-family","shifted","clipped","blank-used-CS1","color","vertex","ellipse-flattened","open-curve","filled"] {
                let changed=try Self.inkAP(result,index:7){_,_,program in
                    if mode=="Square-family" {program=Data("q 0 0 124 64 re W n 2 w /CS1 CS 1 0 0 SC 2 2 120 60 re S Q".utf8)}
                    else if mode=="shifted" {program=Data("q 1 0 0 1 16 0 cm ".utf8)+program+Data(" Q".utf8)}
                    else if mode=="clipped" {program=Data("q 0 0 1 1 re W n ".utf8)+program+Data(" Q".utf8)}
                    else if mode=="blank-used-CS1" {program=Data("q /CS1 CS 1 0 0 SC 2 w 0 0 m 0 0 l S Q".utf8)}
                    else if mode=="ellipse-flattened" {program=Data("q 1 0 0 0.25 0 0 cm ".utf8)+program+Data(" Q".utf8)}
                    else {
                        let old=mode=="color" ? "1 0 0 SC" : mode=="vertex" ? "160 126.5685 133.1371 140 100 140 c" : mode=="open-curve" ? "133.1371 80 160 93.43146 160 110 c h S" : "h S"
                        let new=mode=="color" ? "0 0 1 SC" : mode=="vertex" ? "160 166.5685 133.1371 170 100 170 c" : mode=="open-curve" ? "S" : "h f"
                        let at=try XCTUnwrap(program.range(of:Data(old.utf8)));program.replaceSubrange(at,with:Data(new.utf8))
                    }
                }
                NSLog("T041-circle-saved-consumer-before:%@",mode)
                // A throwing consumer is an uncaught failure, so these cannot
                // pass just because CS1 became unused or the PDF malformed.
                _ = try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{})
                NSLog("T041-circle-independent-shape-before:%@",mode)
                XCTAssertThrowsError(try Self.circleAppearance(changed),mode)
                // Reach the shape gate separately: color is allowed to fail
                // the earlier sRGB contract in the combined proof above.
                XCTAssertThrowsError(try ReviewStageVerifier.shapeAppearance(changed,page:1,id:id,
                    bounds:CGRect(x:38,y:78,width:124,height:64),kind:.ellipse,
                    points:[.init(x:40,y:80),.init(x:160,y:140)],color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{}),mode)
                try Self.circleAppearance(result)
                add(Self.attachment(changed,"T041-Circle20-saved-mask-loss-"+mode))
            }
        }
    }

    nonisolated func testSelectedOpaqueDefaultAndPresentCAHaveExactProfiles() throws {
        try NativeExecutionLane.queue.sync {
            let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
            // Producer contract: min/max of a nondegenerate stroke, padded by
            // the requested width on each side. Every extent is integral:
            // [40-8,100-8,140+8,150+8] = [32,92,148,158].
            let strokes=[[PDFPoint(x:40,y:100),.init(x:140,y:150)]]
            let product=try Self.run(source,pages:pages,command:.addInk(pageID:pages[1],annotationID:id,
                strokes:strokes,width:8,
                color:.init(red:1,green:0,blue:0,alpha:1),author:"opaque profile"))
            let facts=try LDUPdfNativeStage.inspect(source,password:nil),bounds:[NSNumber]=[32,92,148,158]
            for explicit in [false,true] {
                NSLog("T041-opaque-presence case=%d entered",explicit ? 1:0)
                let bytes=try ReviewFixture.mutate(product.bytes){syntax,objects,_ in
                    let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1])
                    guard case .reference(let ref)=items[7] else {throw OperationError(code:.verificationFailed)}
                    var d=try syntax.dictionary(items[7]);if explicit {d[Data("CA".utf8)] = .number("1")} else {d.removeValue(forKey:Data("CA".utf8))};objects[ref] = .dictionary(d)
                }
                let m=LDUPdfSDKReviewMetadata(inkOpacity:1)
                let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:bytes,page:1,annotationID:id.uuidString,
                    subtype:"Ink",bounds:bounds,metadata:m,safePoint:{true})
                NSLog("T041-opaque-presence case=%d observed",explicit ? 1:0)
                let output=try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observed,
                    page:1,annotationID:id.uuidString,subtype:"Ink",bounds:bounds,metadata:m,safePoint:{true})
                NSLog("T041-opaque-presence case=%d applied",explicit ? 1:0)
                let syntax=try T035PDFSyntax(output),p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1]),d=try syntax.dictionary(items[7])
                XCTAssertEqual(d[Data("CA".utf8)],explicit ? .number("1"):nil)
                try ReviewStageVerifier.inkOpacity(output,page:1,index:7,alpha:1,safePoint:{})
                try ReviewStageVerifier.newSelectedInk(output,page:1,index:7,id:id,bounds:CGRect(x:32,y:92,width:116,height:66),
                    strokes:strokes,color:.init(red:1,green:0,blue:0,alpha:1),width:8,safePoint:{})
                try T035Conservation.verify(source:source,candidate:output,pageIndex:1,annotationIndex:7,operation:.add)
                NSLog("T041-opaque-presence case=%d exact-and-appearance-passed",explicit ? 1:0)
                add(Self.attachment(output,explicit ? "T041-opaque-explicit-CA-positive":"T041-opaque-absent-CA-positive"))
            }
        }
    }

    nonisolated func testHorizontalFractionalInkConstructorRefusesExactPrivateHeightDisagreement() throws {
        try NativeExecutionLane.queue.sync {
            let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            var raw=Data(),imported=false
            // This is its own precision REFUSAL, never a CA presence negative.
            // The public producer's 0.01 minimum height plus 2*8 padding is
            // retained exactly; no rounding, repair or consistency epsilon.
            XCTAssertThrowsError(try Self.run(source,pages:pages,command:.addInk(pageID:pages[1],annotationID:UUID(),
                strokes:[[.init(x:40,y:100),.init(x:140,y:100)]],width:8,
                color:.init(red:1,green:0,blue:0,alpha:1),author:"opaque precision"),capture:{raw=$0},
                imported:{_ in imported=true})) {
                XCTAssertEqual(($0 as? OperationError)?.code,.fidelityRequiresReview)
            }
            XCTAssertFalse(raw.isEmpty);XCTAssertFalse(imported)
            add(Self.attachment(raw,"T041-horizontal-fractional-private-height-refusal-raw"))
        }
    }

    nonisolated func testSelectedOpacityAdapterBindsIntentAndRejectsHostileMetadata() throws {
        try NativeExecutionLane.queue.sync {
            let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
            var raw=Data()
            let strokes=[[PDFPoint(x:40,y:100),.init(x:140,y:100)],[PDFPoint(x:40,y:150),.init(x:140,y:150)]]
            let result=try Self.run(source,pages:pages,command:.addInk(pageID:pages[1],annotationID:id,strokes:strokes,
                width:8,color:.init(red:1,green:0,blue:0,alpha:0.5),author:"bound opacity"),capture:{raw=$0})
            let facts=try LDUPdfNativeStage.inspect(source,password:nil),box:[NSNumber]=[32,92,148,158]
            let intent=LDUPdfSDKReviewMetadata(inkOpacity:0.5)
            let expected=PDFAnnotation(bounds:CGRect(x:32,y:92,width:116,height:66),forType:.ink,withProperties:nil)
            expected.color=NSColor(srgbRed:1,green:0,blue:0,alpha:0.5);expected.userName="bound opacity"
            let border=PDFBorder();border.lineWidth=8;expected.border=border
            XCTAssertTrue(expected.setValue(id.uuidString,forAnnotationKey:.name))
            try ReviewAssetService.addPaths(strokes,to:expected)
            func fullProof(_ bytes:Data)throws {
                try ReviewAssetService.verifySaved(bytes,pageIndex:1,index:7,expected:expected,annotationID:id,safePoint:{})
            }
            // Even this semantic-only entry cannot omit direct metadata,
            // used paint and independent literal/raster opacity verification.
            try fullProof(result.bytes)
            for mode in ["missingCA","wrongCA","nullCA","nameCA","stringCA","indirectCA","wrongC","indirectC"] {
                let changed=try ReviewFixture.mutate(result.bytes){syntax,objects,_ in
                    let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1])
                    guard case .reference(let ref)=items[7] else {throw OperationError(code:.verificationFailed)}
                    var d=try syntax.dictionary(items[7])
                    switch mode {
                    case "missingCA":d.removeValue(forKey:Data("CA".utf8))
                    case "wrongCA":d[Data("CA".utf8)] = .number("1")
                    case "nullCA":d[Data("CA".utf8)] = .null
                    case "nameCA":d[Data("CA".utf8)] = .name(Data("Half".utf8))
                    case "stringCA":d[Data("CA".utf8)] = .string(Data("0.5".utf8))
                    case "wrongC":d[Data("C".utf8)] = .array([.number("0"),.number("0"),.number("1")])
                    default:
                        let extra=T035PDFReference(object:(objects.keys.map(\.object).max() ?? 0)+1,generation:0)
                        let key=Data((mode == "indirectCA" ? "CA":"C").utf8)
                        objects[extra]=try XCTUnwrap(d[key]);d[key] = .reference(extra)
                    }
                    objects[ref] = .dictionary(d)
                }
                // AP is untouched and independently renderable. Metadata
                // disagreement cannot be hidden by its correct half-alpha.
                _ = try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{})
                XCTAssertThrowsError(try fullProof(changed),mode)
                add(Self.attachment(changed,"T041-conjunctive-opacity-"+mode))
            }
            let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id.uuidString,
                subtype:"Ink",bounds:box,metadata:intent,safePoint:{true})
            func apply(_ bytes:Data,_ metadata:LDUPdfSDKReviewMetadata?,_ observed:LDUPdfSDKReviewObservation)throws->Data {
                try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observed,page:1,
                    annotationID:id.uuidString,subtype:"Ink",bounds:box,metadata:metadata,safePoint:{true})
            }
            let repeated=try apply(raw,LDUPdfSDKReviewMetadata(inkOpacity:0.5),observation)
            try ReviewStageVerifier.inkOpacity(repeated,page:1,index:7,alpha:0.5,safePoint:{})
            try T035Conservation.verify(source:source,candidate:repeated,pageIndex:1,annotationIndex:7,operation:.add)
            XCTAssertThrowsError(try apply(raw,nil,observation))
            for alpha in [1.0,0.25,Double.nan] {XCTAssertThrowsError(try apply(raw,LDUPdfSDKReviewMetadata(inkOpacity:alpha),observation))}
            for mode in ["null","name","string","wrong","zero","widget","action","DA"] {
                NSLog("T041-opacity-control hostile-input=%@",mode)
                let changed=try ReviewFixture.mutate(raw){syntax,objects,_ in
                    let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1])
                    guard case .reference(let ref)=items[7] else {throw OperationError(code:.verificationFailed)}
                    var d=try syntax.dictionary(items[7])
                    switch mode {
                    case "null":d[Data("CA".utf8)] = .null
                    case "name":d[Data("CA".utf8)] = .name(Data("Half".utf8))
                    case "string":d[Data("CA".utf8)] = .string(Data("0.5".utf8))
                    case "wrong":d[Data("CA".utf8)] = .number("1")
                    case "zero":d[Data("CA".utf8)] = .number("0")
                    case "widget":d[Data("Subtype".utf8)] = .name(Data("Widget".utf8))
                    case "action":d[Data("A".utf8)] = .dictionary([Data("S".utf8):.name(Data("JavaScript".utf8))])
                    default:d[Data("DA".utf8)] = .string(Data("/Helvetica 66 Tf 0 g".utf8))
                    };objects[ref] = .dictionary(d)
                }
                XCTAssertThrowsError(try apply(changed,intent,observation),mode+" swapped candidate")
                XCTAssertThrowsError(try ReviewStageVerifier.importAdded(changed,original:source,facts:facts,page:1,index:7,id:id,
                    subtype:"Ink",bounds:CGRect(x:32,y:92,width:116,height:66),metadata:intent,capture:nil,safePoint:{}),mode)
            }
            NSLog("T041-opacity-control before-present-observe")
            let present=try LDUPdfNativeStage.observeSDKReview(source,candidate:result.bytes,page:1,annotationID:id.uuidString,
                subtype:"Ink",bounds:box,metadata:intent,safePoint:{true})
            try ReviewStageVerifier.inkOpacity(try apply(result.bytes,intent,present),page:1,index:7,alpha:0.5,safePoint:{})
            NSLog("T041-opacity-control after-present-apply")
            // Each former identity dimension remains bound alongside intent.
            for mode in ["source","page","UUID","subtype","bounds"] {
                let input=mode == "source" ? source+Data("\n".utf8):source
                XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(input,expectedFacts:facts,candidate:raw,observation:observation,
                    page:mode == "page" ? 0:1,annotationID:mode == "UUID" ? UUID().uuidString:id.uuidString,
                    subtype:mode == "subtype" ? "FreeText":"Ink",bounds:mode == "bounds" ? [33,92,149,158]:box,
                    metadata:intent,safePoint:{true}),mode)
            }
            NSLog("T041-opacity-control before-used-state-loss")
            let stateLoss=try Self.inkAP(result.bytes,index:7){_,resources,_ in
                let key=Data("ExtGState".utf8)
                guard case .dictionary(var states)?=resources[key],case .dictionary(var state)?=states[Data("GS1".utf8)] else {throw OperationError(code:.verificationFailed)}
                state[Data("CA".utf8)] = .number("1");states[Data("GS1".utf8)] = .dictionary(state);resources[key] = .dictionary(states)
            }
            _ = try ReviewStageVerifier.savedPixels(stateLoss,page:1,id:id,safePoint:{})
            XCTAssertThrowsError(try fullProof(stateLoss),"correct annotation CA cannot certify wrong USED AP alpha")
            XCTAssertThrowsError(try ReviewStageVerifier.inkAppearance(stateLoss,page:1,index:7,bounds:CGRect(x:32,y:92,width:116,height:66),
                strokes:strokes,color:.init(red:1,green:0,blue:0,alpha:0.5),width:8,opacity:1,safePoint:{}))
            NSLog("T041-opacity-control before-unused-state-loss")
            let unused=try Self.inkAP(result.bytes,index:7){_,_,program in
                let use=Data("/GS1 gs".utf8);var removed=0
                while let at=program.range(of:use) {program.replaceSubrange(at,with:Data());removed+=1}
                guard removed>0 else {throw OperationError(code:.verificationFailed)}
            }
            // Removing the only use leaves GS1 unreferenced: this case must
            // fail closed-resource admission, not claim a literal-pixel result.
            // The used-but-wrong GS1 case above separately reaches the mask.
            XCTAssertThrowsError(try ReviewStageVerifier.savedPixels(unused,page:1,id:id,safePoint:{}))
            XCTAssertThrowsError(try fullProof(unused),"unused correct GS1 cannot certify opaque paint")
            XCTAssertThrowsError(try ReviewStageVerifier.inkAppearance(unused,page:1,index:7,bounds:CGRect(x:32,y:92,width:116,height:66),
                strokes:strokes,color:.init(red:1,green:0,blue:0,alpha:0.5),width:8,opacity:1,safePoint:{}))
            try fullProof(result.bytes)
        }
    }

    nonisolated func testCurrentSRGBLineArrowSquareHaveIndependentColorAndGeometryProofs() throws {
        try NativeExecutionLane.queue.sync {
            let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            let points=[PDFPoint(x:40,y:80),.init(x:160,y:140)],red=PDFColorValue(red:1,green:0,blue:0,alpha:1)
            for kind in [ReviewShapeKind.line,.arrow,.rectangle] {
                let id=UUID(),result=try Self.run(source,pages:pages,command:.addShape(pageID:pages[1],annotationID:id,
                    kind:kind,points:points,color:red,width:2))
                let box=kind == .arrow ? CGRect(x:32,y:72,width:136,height:76):CGRect(x:38,y:78,width:124,height:64)
                func verify(_ bytes:Data)throws {
                    try ReviewStageVerifier.authoredSRGB(bytes,page:1,index:7,color:red,safePoint:{})
                    try ReviewStageVerifier.shapeAppearance(bytes,page:1,id:id,bounds:box,kind:kind,points:points,color:red,width:2,safePoint:{})
                }
                try verify(result.bytes)
                try T035Conservation.verify(source:source,candidate:result.bytes,pageIndex:1,annotationIndex:7,operation:.add)
                let blue=try Self.inkAP(result.bytes,index:7){_,_,program in
                    let at=try XCTUnwrap(program.range(of:Data("/CS1 CS 1 0 0 SC".utf8)))
                    program.replaceSubrange(at,with:Data("/CS1 CS 0 0 1 SC".utf8))
                }
                _ = try ReviewStageVerifier.savedPixels(blue,page:1,id:id,safePoint:{})
                XCTAssertThrowsError(try verify(blue))
                XCTAssertThrowsError(try ReviewStageVerifier.shapeAppearance(blue,page:1,id:id,bounds:box,kind:kind,
                    points:points,color:red,width:2,safePoint:{}))
                try verify(result.bytes)
                add(Self.attachment(result.bytes,"T041-current-sRGB-primitive-positive"))
                add(Self.attachment(blue,"T041-current-sRGB-primitive-used-color-loss"))
            }
        }
    }

    /// Pinned source epochs, separate from today's independent sRGB oracle.
    /// A hostile missing resource must throw without recording an XCTUnwrap
    /// failure before the surrounding XCTAssertThrowsError can observe it.
    nonisolated private static func historicalShapeAP(_ bytes:Data,captured:Data,index:Int)throws {
        let pinned=Set(["a14c33c8017bdc494ac70d802d35364fa00e2585b64e887ac7ddff6b46f045f5",
                        "d1786aaddb70d28e3d370c5e41583a58779e05cc7c1fd42722981b18446f05a8",
                        "46dd497bb7122759c2a356ddff7aa03072e92274be1927d258ef30887ad575e5"])
        let hash=SHA256.hash(data:captured).map{String(format:"%02x",$0)}.joined()
        guard pinned.contains(hash) else {throw OperationError(code:.verificationFailed)}
        func payload(_ bytes:Data)throws->(Data,Data,Data) {
            let s=try T035PDFSyntax(bytes),p=try s.pageReferences(),a=try s.annotations(page:p[1])
            let d=try s.dictionary(a[index])
            guard let apValue=d[Data("AP".utf8)] else {throw OperationError(code:.verificationFailed)}
            let ap=try s.dictionary(apValue)
            guard let normal=ap[Data("N".utf8)],case .stream(let form,let encoded)=try s.resolve(normal),
                  let r=form[Data("Resources".utf8)] else {throw OperationError(code:.verificationFailed)}
            let resources=try s.dictionary(r)
            // All three current pinned captures have exactly this USED ICC
            // profile. DeviceRGB + empty resources is the no-head hostile epoch,
            // not a substitute expected profile inferred from that candidate.
            guard Set(resources.keys)==[Data("ColorSpace".utf8)],let value=resources[Data("ColorSpace".utf8)] else {throw OperationError(code:.verificationFailed)}
            let spaces=try s.dictionary(value)
            guard Set(spaces.keys)==[Data("CS1".utf8)],let space=spaces[Data("CS1".utf8)] else {throw OperationError(code:.verificationFailed)}
            let cs=try s.array(space)
            guard cs.count==2,cs[0] == .name(Data("ICCBased".utf8)),
                  case .stream(let icc,let profile)=try s.resolve(cs[1]) else {throw OperationError(code:.verificationFailed)}
            return (try s.decodedStream(encoded,dictionary:form),encoded,try s.decodedStream(profile,dictionary:icc))
        }
        let original=try payload(captured),actual=try payload(bytes)
        guard actual.0==original.0,actual.1==original.1,actual.2==original.2,
              original.2 == (try measuredGenericRGB()) else {throw OperationError(code:.fidelityRequiresReview)}
        _ = try ReviewStageVerifier.savedPixels(bytes,page:1,index:index,safePoint:{})
    }

    nonisolated func testOriginalInkPaintProofPreservesDeviceRGBButtMiterAndRejectsContradictions() throws {
        try NativeExecutionLane.queue.sync {
            let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            let paint=try Self.originalInkPaint(source)
            XCTAssertEqual(paint.profile,.deviceRGBButtMiter)
            XCTAssertEqual(paint.cap,.butt);XCTAssertEqual(paint.join,.miter)
            let result=try Self.run(source,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.ink],
                path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1))
            let kept=[[PDFPoint(x:40,y:140),.init(x:160,y:140)],[PDFPoint(x:40,y:180),.init(x:160,y:180)]]
            let syntax=try T035PDFSyntax(result.bytes),refs=try syntax.pageReferences(),items=try syntax.annotations(page:refs[1])
            try paint.requireAppearance(try syntax.dictionary(items[0]),syntax:syntax,bounds:CGRect(x:30,y:80,width:150,height:120),strokes:kept,safePoint:{})
            XCTAssertEqual(try syntax.dictionary(items[0])[Data("NM".utf8)],.string(Data(ReviewFixture.ink.uuidString.utf8)))
            // Each mutation is constructed before asserting refusal. These
            // are original-style admission controls, not claimed pixel gates.
            for mode in ["cap","join","color","opacity","width","geometry","matrix","defaultRGB","roundedColor","roundedWidth"] {
                let changed=try Self.inkAP(source,index:0){d,resources,program in
                    switch mode {
                    case "cap":program=Data("1 J ".utf8)+program
                    case "join":program=Data("1 j ".utf8)+program
                    case "color":
                        let at=try XCTUnwrap(program.range(of:Data("1 0 0 RG".utf8)));program.replaceSubrange(at,with:Data("0 0 1 RG".utf8))
                    case "opacity":program=Data("/GS1 gs ".utf8)+program;resources[Data("ExtGState".utf8)] = .dictionary([Data("GS1".utf8):.dictionary([Data("CA".utf8):.number("0.5")])])
                    case "width":
                        let at=try XCTUnwrap(program.range(of:Data("2 w".utf8)));program.replaceSubrange(at,with:Data("3 w".utf8))
                    case "roundedColor":
                        let at=try XCTUnwrap(program.range(of:Data("1 0 0 RG".utf8)));program.replaceSubrange(at,with:Data("0.99999999999999999999 0 0 RG".utf8))
                    case "roundedWidth":
                        let at=try XCTUnwrap(program.range(of:Data("2 w".utf8)));program.replaceSubrange(at,with:Data("2.00000000000000000001 w".utf8))
                    case "geometry":program=program+Data("10 10 m 130 10 l S".utf8)
                    case "matrix":d[Data("Matrix".utf8)] = .array([1,0,0,1,2,0].map{.number(String($0))})
                    default:resources[Data("ColorSpace".utf8)] = .dictionary([Data("DefaultRGB".utf8):.name(Data("DeviceRGB".utf8))])
                    }
                }
                add(Self.attachment(changed,"T041-original-paint-refusal-"+mode))
                XCTAssertThrowsError(try Self.originalInkPaint(changed),mode)
                var generated=false
                XCTAssertThrowsError(try Self.run(changed,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.ink],
                    path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1),capture:{_ in generated=true}),mode)
                XCTAssertFalse(generated,"Contradictory original must refuse before SDK output")
            }
            let explicit=try Self.inkAP(source,index:0){_,_,program in program=Data("0 J 0 j ".utf8)+program}
            XCTAssertEqual(try Self.originalInkPaint(explicit).profile,.deviceRGBButtMiter)
            let blueAP=try Self.inkAP(source,index:0){_,_,program in
                let at=try XCTUnwrap(program.range(of:Data("1 0 0 RG".utf8)));program.replaceSubrange(at,with:Data("0 0 1 RG".utf8))
            }
            let blue=try ReviewFixture.mutate(blueAP){syntax,objects,_ in
                let p=try syntax.pageReferences(),a=try syntax.annotations(page:p[1])
                guard case .reference(let ref)=a[0] else {throw OperationError(code:.verificationFailed)}
                var d=try syntax.dictionary(a[0]);d[Data("C".utf8)] = .array([.number("0"),.number("0"),.number("1")]);objects[ref] = .dictionary(d)
            }
            let blueColor=PDFColorValue(red:0,green:0,blue:1,alpha:1)
            XCTAssertEqual(try Self.originalInkPaint(blue,color:blueColor).style.color,blueColor)
            let blueResult=try Self.run(blue,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.ink],
                path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1))
            add(Self.attachment(blueResult.bytes,"T041-original-blue-retained-positive"))
        }
    }

    nonisolated func testOriginalInkCapJoinColorOpacityAndGeometryLossReachSavedConsumerAndLiteralMask() throws {
        try NativeExecutionLane.queue.sync {
            // Wide acute bends and separated endpoints make cap/join loss
            // exceed the unchanged two-pixel domain in either direction.
            let strokes=[[PDFPoint(x:60,y:110),.init(x:100,y:180),.init(x:110,y:110)],
                         [PDFPoint(x:60,y:190),.init(x:140,y:190)]]
            let source=try ReviewFixture.mutate(ReviewFixture.pdf()){syntax,objects,_ in
                let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
                guard case .reference(let ref)=items[0] else {throw OperationError(code:.verificationFailed)}
                var d=try syntax.dictionary(items[0]);d[Data("BS".utf8)] = .dictionary([Data("W".utf8):.number("16"),Data("S".utf8):.name(Data("S".utf8))])
                d[Data("InkList".utf8)] = .array(strokes.map{.array($0.flatMap{[.number(String($0.x)),.number(String($0.y))]})})
                objects[ref] = .dictionary(d)
            }
            let original=try Self.inkAP(source,index:0){_,resources,program in
                resources=[:];program=Data("1 0 0 RG 16 w 30 30 m 70 100 l 80 30 l S 30 110 m 110 110 l S".utf8)
            }
            let paint=try Self.originalInkPaint(original),box=CGRect(x:30,y:80,width:150,height:120)
            func mask(_ bytes:Data,_ expected:ReviewInkPaintStyle)throws {
                try ReviewStageVerifier.inkAppearance(bytes,page:1,index:0,bounds:box,strokes:strokes,
                    color:expected.style.color,width:expected.style.width,opacity:expected.style.opacity,paint:expected,safePoint:{})
            }
            try mask(original,paint)
            for mode in ["cap","join","color","opacity","geometry","extraGeometry","blank"] {
                let changed=try Self.inkAP(original,index:0){_,resources,program in
                    if mode == "cap" {program=Data("1 J ".utf8)+program}
                    if mode == "join" {program=Data("1 j ".utf8)+program}
                    if mode == "color" {program=Data("0 0 1 RG 16 w 30 30 m 70 100 l 80 30 l S 30 110 m 110 110 l S".utf8)}
                    if mode == "opacity" {
                        resources[Data("ExtGState".utf8)] = .dictionary([Data("GS1".utf8):.dictionary([Data("CA".utf8):.number("0.25")])])
                        program=Data("/GS1 gs ".utf8)+program
                    }
                    // Missing only the second stroke exercises reference to
                    // actual coverage; an extra far stroke exercises actual
                    // to reference coverage. No opacity/AA threshold changes.
                    if mode == "geometry" {program=Data("1 0 0 RG 16 w 30 30 m 70 100 l 80 30 l S".utf8)}
                    if mode == "extraGeometry" {program+=Data(" 120 20 m 120 80 l S".utf8)}
                    if mode == "blank" {program=Data("q Q".utf8)}
                }
                add(Self.attachment(changed,"T041-original-paint-actual-mask-loss-"+mode))
                // No unused ICC/resource fault may satisfy these negatives.
                // The saved consumer must return before the literal mask runs.
                _ = try ReviewStageVerifier.savedPixels(changed,page:1,id:ReviewFixture.ink,safePoint:{})
                XCTAssertThrowsError(try mask(changed,paint),mode)
                try mask(original,paint)
            }
        }
    }

    nonisolated func testPublicInkOpacitySetterDiagnosticRecordsOpaqueDefaultAndUnsupportedTranslucentMetadata() throws {
        try NativeExecutionLane.queue.sync {
            // Test-owned public producer capture remains available even when
            // the selected-import operation refuses before returning a stage.
            var captures=[(bytes:Data,alpha:Double,accepted:Bool)]()
            for alpha in [1.0,0.5] {
                let document=try XCTUnwrap(PDFDocument(data:ReviewFixture.pdf()))
                let page=try XCTUnwrap(document.page(at:1)),id=UUID()
                let annotation=PDFAnnotation(bounds:CGRect(x:32,y:92,width:116,height:66),forType:.ink,withProperties:nil)
                let color=NSColor(srgbRed:1,green:0,blue:0,alpha:alpha)
                annotation.color=color
                try ReviewAssetService.addPaths([[.init(x:40,y:100),.init(x:140,y:100)],
                    [.init(x:40,y:150),.init(x:140,y:150)]],to:annotation)
                let border=PDFBorder();border.lineWidth=8;annotation.border=border
                XCTAssertTrue(annotation.setValue(id.uuidString,forAnnotationKey:.name))
                let accepted=annotation.setValue(NSNumber(value:alpha),forAnnotationKey:PDFAnnotationKey(rawValue:"/CA"))
                page.addAnnotation(annotation)
                let raw=try XCTUnwrap(document.dataRepresentation())
                add(Self.attachment(raw,"T041-public-CA-setter-alpha-\(alpha)"))
                captures.append((raw,alpha,accepted))
                withExtendedLifetime(document) {}
            }
            // Capture BOTH inputs before any persistence/getter/render proof.
            for (raw,alpha,accepted) in captures {
                // Retained SDK limitation diagnostic. A passing diagnostic
                // records unsupported metadata, never adapter qualification.
                XCTAssertFalse(accepted,"Measured SDK /CA setter is unsupported")
                let syntax=try T035PDFSyntax(raw),pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
                let d=try syntax.dictionary(items[7])
                XCTAssertNil(d[Data("CA".utf8)],"Raw SDK profile has no annotation CA")
                if alpha == 1 {try ReviewStageVerifier.inkOpacity(raw,page:1,index:7,alpha:alpha,safePoint:{})}
                else {XCTAssertThrowsError(try ReviewStageVerifier.inkOpacity(raw,page:1,index:7,alpha:alpha,safePoint:{}))}
                let reopened=try XCTUnwrap(PDFDocument(data:raw))
                XCTAssertEqual(reopened.page(at:1)?.annotations.last?.color.usingColorSpace(.sRGB),
                    NSColor(srgbRed:1,green:0,blue:0,alpha:1).usingColorSpace(.sRGB))
                try ReviewStageVerifier.inkAppearance(raw,page:1,index:7,bounds:CGRect(x:32,y:92,width:116,height:66),
                    strokes:[[.init(x:40,y:100),.init(x:140,y:100)],[.init(x:40,y:150),.init(x:140,y:150)]],
                    color:.init(red:1,green:0,blue:0,alpha:alpha),width:8,opacity:1,safePoint:{})
                withExtendedLifetime(reopened) {}
            }
        }
    }

    nonisolated func testNewSRGBInkSavedProfileAlphaAndRoundOriginalErase() throws {
        try NativeExecutionLane.queue.sync {
            let pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
            let strokes=[[PDFPoint(x:40,y:100),.init(x:140,y:100)],[PDFPoint(x:40,y:150),.init(x:140,y:150)]]
            for alpha in [1.0,0.5] {
                let color=PDFColorValue(red:1,green:0,blue:0,alpha:alpha)
                let result=try Self.run(ReviewFixture.pdf(),pages:pages,command:.addInk(pageID:pages[1],annotationID:id,
                    strokes:strokes,width:8,color:color,author:"sRGB source control"))
                try ReviewStageVerifier.inkOpacity(result.bytes,page:1,index:7,alpha:alpha,safePoint:{})
                try ReviewStageVerifier.authoredSRGB(result.bytes,page:1,index:7,color:color,safePoint:{})
                let syntax=try T035PDFSyntax(result.bytes),refs=try syntax.pageReferences(),items=try syntax.annotations(page:refs[1])
                let d=try syntax.dictionary(items[7]),paint=try ReviewInkPaintStyle.original(d,syntax:syntax,
                    bounds:CGRect(x:32,y:92,width:116,height:66),strokes:strokes,
                    style:try ReviewStyle(color:.init(red:1,green:0,blue:0,alpha:1),opacity:alpha,width:8),safePoint:{})
                XCTAssertEqual(paint.profile,.sRGBRound);XCTAssertEqual(paint.cap,.round);XCTAssertEqual(paint.join,.round)
                if alpha != 1 {
                    for missing in [false,true] {
                        let lostCA=try ReviewFixture.mutate(result.bytes){syntax,objects,_ in
                            let p=try syntax.pageReferences(),a=try syntax.annotations(page:p[1])
                            guard case .reference(let ref)=a[7] else {throw OperationError(code:.verificationFailed)}
                            var d=try syntax.dictionary(a[7])
                            if missing {d.removeValue(forKey:Data("CA".utf8))} else {d[Data("CA".utf8)] = .number("1")}
                            objects[ref] = .dictionary(d)
                        }
                        XCTAssertNotEqual(lostCA,result.bytes)
                        XCTAssertThrowsError(try ReviewStageVerifier.inkOpacity(lostCA,page:1,index:7,alpha:alpha,safePoint:{}))
                        let changed=try T035PDFSyntax(lostCA),p=try changed.pageReferences(),a=try changed.annotations(page:p[1])
                        let alteredDictionary=try changed.dictionary(a[7])
                        // Correct used AP opacity cannot supply missing or
                        // contradictory ORIGINAL annotation /CA semantics.
                        XCTAssertThrowsError(try ReviewInkPaintStyle.original(alteredDictionary,syntax:changed,
                            bounds:CGRect(x:32,y:92,width:116,height:66),strokes:strokes,style:paint.style,safePoint:{}))
                        add(Self.attachment(lostCA,missing ? "T041-missing-annotation-CA-loss":"T041-changed-annotation-CA-loss"))
                    }
                }
                let erased=try Self.run(result.bytes,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[id],
                    path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1))
                try ReviewConservation.verifyInkErase(source:result.bytes,candidate:erased.bytes,pageIndex:1,annotationIndices:[7],
                    path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1)
                let altered=try Self.inkAP(result.bytes,index:7){_,_,program in
                    program=Data("q 0.25 0 0 1 0 0 cm ".utf8)+program+Data(" Q".utf8)
                }
                _ = try ReviewStageVerifier.savedPixels(altered,page:1,id:id,safePoint:{})
                XCTAssertThrowsError(try ReviewStageVerifier.inkAppearance(altered,page:1,index:7,bounds:CGRect(x:32,y:92,width:116,height:66),
                    strokes:strokes,color:color,width:8,opacity:1,safePoint:{}))
                if alpha == 1 {
                    // The old measured Line contains the known Generic RGB
                    // bytes. Keep its actual valid profile as a dependency-
                    // only color-space loss; the resource is still USED.
                    let generic=try Self.measuredGenericRGB()
                    let wrongSpace=try ReviewFixture.mutate(result.bytes){syntax,objects,_ in
                        let p=try syntax.pageReferences(),a=try syntax.annotations(page:p[1]),d=try syntax.dictionary(a[7])
                        let ap=try syntax.dictionary(try XCTUnwrap(d[Data("AP".utf8)]))
                        guard let normal=ap[Data("N".utf8)],case .stream(let form,_)=try syntax.resolve(normal),let r=form[Data("Resources".utf8)] else {throw OperationError(code:.verificationFailed)}
                        let resources=try syntax.dictionary(r),spaces=try syntax.dictionary(try XCTUnwrap(resources[Data("ColorSpace".utf8)]))
                        let cs=try syntax.array(try XCTUnwrap(spaces[Data("CS1".utf8)]))
                        guard cs.count==2,case .reference(let ref)=cs[1],case .stream(var icc,_)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                        icc[Data("Length".utf8)] = .number(String(generic.count));icc.removeValue(forKey:Data("Filter".utf8));icc.removeValue(forKey:Data("DecodeParms".utf8));objects[ref] = .stream(icc,generic)
                    }
                    _ = try ReviewStageVerifier.savedPixels(wrongSpace,page:1,id:id,safePoint:{})
                    XCTAssertThrowsError(try ReviewStageVerifier.authoredSRGB(wrongSpace,page:1,index:7,color:color,safePoint:{}))
                    XCTAssertThrowsError(try ReviewStageVerifier.inkAppearance(wrongSpace,page:1,index:7,bounds:CGRect(x:32,y:92,width:116,height:66),
                        strokes:strokes,color:color,width:8,opacity:1,safePoint:{}))
                    add(Self.attachment(wrongSpace,"T041-used-ICC-only-Generic-RGB-loss"))
                } else {
                    let opaque=try Self.inkAP(result.bytes,index:7){_,resources,program in
                        let key=Data("ExtGState".utf8)
                        var states=try syntax.dictionary(try XCTUnwrap(resources[key]))
                        let name=Data("GS1".utf8)
                        XCTAssertEqual(Set(states.keys),[name])
                        var state=try syntax.dictionary(try XCTUnwrap(states[name]))
                        XCTAssertEqual(Set(state.keys),Set(["Type","CA"].map{Data($0.utf8)}))
                        let tokens=try ReviewInkPaintStyle.plainPaintTokens(program,safePoint:{})
                        XCTAssertTrue(zip(tokens,tokens.dropFirst()).contains{$0.0 == .name("GS1") && $0.1 == .op("gs")})
                        guard case .number(let actual)?=state[Data("CA".utf8)],
                              try T035PDFSyntax.sameNumber(actual,String(alpha)) else {throw OperationError(code:.verificationFailed)}
                        state[Data("CA".utf8)] = .number("1")
                        states[name] = .dictionary(state);resources[key] = .dictionary(states)
                    }
                    XCTAssertNotEqual(opaque,result.bytes)
                    // Annotation /CA is still 0.5; only the USED AP state lost
                    // opacity. Metadata/profile proof cannot satisfy this RED.
                    try ReviewStageVerifier.inkOpacity(opaque,page:1,index:7,alpha:alpha,safePoint:{})
                    try ReviewStageVerifier.authoredSRGB(opaque,page:1,index:7,color:color,safePoint:{})
                    _ = try ReviewStageVerifier.savedPixels(opaque,page:1,id:id,safePoint:{})
                    XCTAssertThrowsError(try ReviewStageVerifier.inkAppearance(opaque,page:1,index:7,bounds:CGRect(x:32,y:92,width:116,height:66),
                        strokes:strokes,color:color,width:8,opacity:1,safePoint:{}))
                    add(Self.attachment(opaque,"T041-used-opacity-state-only-loss"))
                }
                add(Self.attachment(result.bytes,"T041-new-sRGB-alpha-\(alpha)"))
            }
        }
    }

    nonisolated private static func measuredGenericRGB()throws->Data {
        let syntax=try T035PDFSyntax(MeasuredGateFixture.line),pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
        let d=try syntax.dictionary(try XCTUnwrap(items.last)),ap=try syntax.dictionary(try XCTUnwrap(d[Data("AP".utf8)]))
        guard let n=ap[Data("N".utf8)],case .stream(let form,_)=try syntax.resolve(n) else {throw OperationError(code:.verificationFailed)}
        let resources=try syntax.dictionary(try XCTUnwrap(form[Data("Resources".utf8)])),spaces=try syntax.dictionary(try XCTUnwrap(resources[Data("ColorSpace".utf8)]))
        let a=try syntax.array(try XCTUnwrap(spaces[Data("CS1".utf8)]))
        guard a.count==2,case .stream(let icc,let raw)=try syntax.resolve(a[1]) else {throw OperationError(code:.verificationFailed)}
        let bytes=try syntax.decodedStream(raw,dictionary:icc)
        XCTAssertEqual(SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined(),"49429d4dd70f439f6fa47a298e5ffbd280375d2cbd18708b1e05a34aafe5d219")
        return bytes
    }

    nonisolated private static func originalInkPaint(_ bytes:Data,color:PDFColorValue = .init(red:1,green:0,blue:0,alpha:1))throws->ReviewInkPaintStyle {
        let syntax=try T035PDFSyntax(bytes),pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
        let d=try syntax.dictionary(items[0]),border=try syntax.dictionary(try XCTUnwrap(d[Data("BS".utf8)]))
        guard case .number(let text)?=border[Data("W".utf8)],let width=Double(text) else {throw OperationError(code:.verificationFailed)}
        let strokes=try syntax.array(try XCTUnwrap(d[Data("InkList".utf8)])).map{value->[PDFPoint] in
            let n=try syntax.array(value).map{v->Double in guard case .number(let s)=v,let n=Double(s) else {throw OperationError(code:.verificationFailed)};return n}
            guard n.count>=4,n.count%2==0 else {throw OperationError(code:.verificationFailed)}
            return stride(from:0,to:n.count,by:2).map{PDFPoint(x:n[$0],y:n[$0+1])}
        }
        let style=try ReviewStyle(color:color,opacity:1,width:width)
        return try ReviewInkPaintStyle.original(d,syntax:syntax,bounds:CGRect(x:30,y:80,width:150,height:120),strokes:strokes,style:style,safePoint:{})
    }

    nonisolated private static func inkAP(_ bytes:Data,index:Int,
        change:(inout [Data:T035PDFValue],inout [Data:T035PDFValue],inout Data)throws->Void)throws->Data {
        try ReviewFixture.mutate(bytes){syntax,objects,_ in
            let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1]),a=try syntax.dictionary(items[index])
            let ap=try syntax.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
            guard case .reference(let ref)?=ap[Data("N".utf8)],case .stream(var d,let encoded)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
            var resources=try d[Data("Resources".utf8)].map(syntax.dictionary) ?? [:],program=try syntax.decodedStream(encoded,dictionary:d)
            try change(&d,&resources,&program)
            d[Data("Resources".utf8)] = .dictionary(resources);d[Data("Length".utf8)] = .number(String(program.count))
            d.removeValue(forKey:Data("Filter".utf8));d.removeValue(forKey:Data("DecodeParms".utf8));objects[ref] = .stream(d,program)
        }
    }

    nonisolated func testMeasuredTextBox30ClosedProfileImportsCapturedOriginalAndRejectsPairedLosses() throws {
        try NativeExecutionLane.queue.sync { try exerciseMeasuredTextBoxSquare(textBox: true) }
    }
    nonisolated func testMeasuredSquare20ClosedProfileImportsCapturedOriginalAndRejectsPairedLosses() throws {
        try NativeExecutionLane.queue.sync { try exerciseMeasuredTextBoxSquare(textBox: false) }
    }
    nonisolated private func exerciseMeasuredTextBoxSquare(textBox: Bool) throws {
        let source = textBox ? TextBoxSquareProfileFixture.textBoxSource : TextBoxSquareProfileFixture.squareSource
        let raw = textBox ? TextBoxSquareProfileFixture.textBox : TextBoxSquareProfileFixture.square
        let name = textBox ? "TextBox30" : "Square20", subtype = textBox ? "FreeText" : "Square"
        let id = textBox ? "D5316563-3A85-48E1-A5B1-ABEF2B86F99D" : "F56FB5CB-3E9F-4F5C-95ED-B29F587A2FE8"
        let uuid = try XCTUnwrap(UUID(uuidString: id)), index = textBox ? 5 : 7
        let bounds: [NSNumber] = textBox ? [40,40,140,80] : [38,78,162,142]
        let rectangle = textBox ? CGRect(x:40,y:40,width:100,height:40) : CGRect(x:38,y:78,width:124,height:64)
        func hash(_ bytes: Data) -> String { SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined() }
        XCTAssertEqual(hash(raw), textBox ? "0222a6d4c9d26903347ea709e50ffb203179482e81ed175dc8530fd5b533f5d0" : "46dd497bb7122759c2a356ddff7aa03072e92274be1927d258ef30887ad575e5")
        XCTAssertEqual(hash(source), textBox ? "405a3adab428e5e5810a7ec105cb7a47148ce35b830d9103a85e0bbc098a92e7" : "43ee7c57963ac2a117549ffdd71f648c2be76e88716081da60cc9993fe80d3c1")
        let facts = try LDUPdfNativeStage.inspect(source,password:nil)
        func apply(_ bytes: Data, box: [NSNumber]? = nil, identity: String? = nil) throws -> Data {
            let b = box ?? bounds, n = identity ?? id
            let observed = try LDUPdfNativeStage.observeSDKReview(source,candidate:bytes,page:1,annotationID:n,subtype:subtype,bounds:b,safePoint:{true})
            return try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observed,page:1,annotationID:n,subtype:subtype,bounds:b,safePoint:{true})
        }
        add(Self.attachment(source,"T041-"+name+"-source")); add(Self.attachment(raw,"T041-"+name+"-raw"))
        // A genuine captured positive must import/conserve before ANY mutant.
        let result = try apply(raw)
        add(Self.attachment(result,"T041-"+name+"-imported"))
        try T035Conservation.verify(source:source,candidate:result,pageIndex:1,annotationIndex:index,operation:.add)
        try ReviewStageVerifier.storedSelection(result,page:1,index:index,id:uuid,subtype:subtype,bounds:rectangle)
        func key(_ s: String) -> Data { Data(s.utf8) }
        let syntax = try T035PDFSyntax(result), pages = try syntax.pageReferences(), items = try syntax.annotations(page:pages[1])
        guard case .reference(let root) = items[index] else { throw OperationError(code:.verificationFailed) }
        let selected = try syntax.dictionary(items[index])
        XCTAssertNil(selected[key("AAPL:AKExtras")]); XCTAssertEqual(selected[key("P")],.reference(pages[1]))
        XCTAssertEqual(selected[key("F")],.number("4")); XCTAssertEqual(selected[key("NM")],.string(Data(id.utf8)))
        XCTAssertEqual(selected[key("BS")], textBox ? .dictionary([:]) : .dictionary([key("W"):.number("2")]))
        XCTAssertEqual(selected[key("C")],.array((textBox ? [1] : [1,0,0]).map { .number(String($0)) }))
        if textBox {
            XCTAssertEqual(selected[key("DA")],.name(key("Helvetica#2012#20Tf#200#20g")))
            XCTAssertEqual(selected[key("Contents")],.string(key("T041 visible")))
        } else { XCTAssertEqual(selected[key("RD")],.array(Array(repeating:.number("2"),count:4))) }
        let ap = try syntax.dictionary(try XCTUnwrap(selected[key("AP")]))
        guard case .reference(let normal)? = ap[key("N")], case .stream(let apDictionary,_) = try syntax.object(normal) else { throw OperationError(code:.verificationFailed) }
        XCTAssertNotEqual(root,normal); XCTAssertNotEqual(root,pages[1])
        if textBox {
            let resources = try syntax.dictionary(try XCTUnwrap(apDictionary[key("Resources")]))
            let fonts = try syntax.dictionary(try XCTUnwrap(resources[key("Font")]))
            let font = try syntax.dictionary(try XCTUnwrap(fonts[key("TT1")]))
            let descriptor = try syntax.dictionary(try XCTUnwrap(font[key("FontDescriptor")]))
            guard case .reference(let fontRef)? = descriptor[key("FontFile2")], case .stream(let d,let bytes) = try syntax.object(fontRef),
                  case .number(let length)? = d[key("Length1")], let count = Int(length) else { throw OperationError(code:.verificationFailed) }
            let marker = Data("<< /Length1 \(count) >> \nstream\n".utf8), start = try XCTUnwrap(raw.range(of:marker)).upperBound
            XCTAssertEqual(bytes,raw.subdata(in:start..<(start+count)))
            XCTAssertEqual(d[key("Length")],.number(length)); XCTAssertNotEqual(fontRef,root)
        }
        // Re-run the unchanged positive for each contradictory input. A source
        // constructor error remains a thrown test failure, never a passed gate.
        func refused(_ changed: Data, _ label: String, box: [NSNumber]? = nil) throws {
            add(Self.attachment(changed,"T041-"+name+"-loss-"+label))
            if label.hasPrefix("duplicate-only") || label.hasPrefix("coherent") {
                XCTAssertNoThrow(try LDUPdfNativeStage.observeSDKReview(source,candidate:changed,page:1,annotationID:id,subtype:subtype,bounds:box ?? bounds,safePoint:{true}),label+" observation")
            }
            XCTAssertThrowsError(try apply(changed,box:box),label)
            let control = try apply(raw)
            try T035Conservation.verify(source:source,candidate:control,pageIndex:1,annotationIndex:index,operation:.add)
        }
        let unused = textBox ? 44 : 41, nullUID = textBox ? 56 : 53
        let slotFaults: [(String, Int, Data)] = [
            ("unused-integer",unused,Data([0x10,0])), ("unused-string",unused,Data([0x50])),
            ("unused-container",unused,Data([0xa0])), ("unused-known-bool-multiset",unused,Data([textBox ? 9 : 8])),
            ("unused-unknown-UID",nullUID,Data([0x80,0xff])), ("unused-wide-UID",nullUID,Data([0x81,0,0])),
            ("UID-cycle",textBox ? 55 : 54,Data([0x80,1])),
            ("UID-range",textBox ? 55 : 54,Data([0x80,0xff])),
            ("UID-width",textBox ? 55 : 54,Data([0x81,0,5])),
            ("root-type",textBox ? 51 : 50,Data([0x10,textBox ? 1 : 2]))
        ]
        for (label,slot,token) in slotFaults { try refused(TextBoxSquareProfileFixture.slot(raw,slot,token:token),label) }
        // Every declared class, key and semantic row is part of the profile.
        for (old,new) in [(textBox ? "AKTextBoxAnnotation":"AKRectAnnotation",textBox ? "AKUnknownAnnotation":"AKFakeAnnotation"),
                          ("rectangle","otherRect"),("$objects","$unknown"),("NSKeyedArchiver","NSOtherArchiver"),
                          ("NSMutableData","NSUnknownData"),("Helvetica","OtherFont")] {
            try refused(CapturedSDKProfileFixture.changingArchive(raw,old:old,new:new),"literal-"+old)
        }
        // Offset/ref widths, header, duplicate offsets, extent, extra physical
        // slot, extra semantic row, root backedge and noncanonical base64.
        var extraRow = try TextBoxSquareProfileFixture.token(raw,10)
        extraRow[2] = UInt8(textBox ? 31 : 21); extraRow.append(11) // extra semantic $null row, valid physical array
        try refused(TextBoxSquareProfileFixture.slot(raw,10,token:extraRow),"extra-semantic-null")
        for mode in ["header","offset-width","ref-width","overlap","extent","physical-extra","semantic-count-extent","physical-cycle"] {
            var archive = try Native40GateFixture.archive(raw)
            func integer(_ at: Int, _ count: Int) -> Int { archive[at..<(at+count)].reduce(0) { ($0 << 8) | Int($1) } }
            let table = integer(archive.count-8,8), count = integer(archive.count-24,8)
            switch mode {
            case "header": archive[0] = 0
            case "offset-width": archive[archive.count-26] = 1
            case "ref-width": archive[archive.count-25] = 2
            case "overlap": archive[table+2] = archive[table]; archive[table+3] = archive[table+1]
            case "extent": archive[integer(table+2*nullUID,2)] = 8
            case "physical-cycle": archive[16] = 0 // envelope $objects -> physical root
            case "semantic-count-extent":
                let at = integer(table+20,2); archive[at+2] = UInt8(textBox ? 31 : 21)
            default:
                var trailer = Data(archive.suffix(32))
                for (value,at) in [(count+1,8),(table+1,24)] { for i in 0..<8 { trailer[at+i] = UInt8(truncatingIfNeeded:value >> ((7-i)*8)) } }
                var extra = archive.subdata(in:0..<table); extra.append(textBox ? 8 : 9)
                extra.append(archive.subdata(in:table..<(archive.count-32)))
                extra.append(UInt8(table >> 8)); extra.append(UInt8(truncatingIfNeeded:table)); extra.append(trailer); archive = extra
            }
            try refused(Native40GateFixture.replacingArchive(raw,with:archive),mode)
        }
        let base64 = try Native40GateFixture.archive(raw).base64EncodedString()
        try refused(TextBoxSquareProfileFixture.literal(raw,old:base64,new:" "+String(base64.dropFirst())),"base64")
        try refused(Native40GateFixture.replacingArchive(raw,with:Data()),"empty-private")
        let rootToken = try TextBoxSquareProfileFixture.token(raw,12)
        var unknownRoot = rootToken; unknownRoot[3] = 32 // duplicate UUID key replaces a root key
        try refused(TextBoxSquareProfileFixture.slot(raw,12,token:unknownRoot),"root-unknown-or-duplicate")
        // Change just ONE root-field physical edge, preserving other users of
        // its shared Bool/real/UID token and the original slot inventory.
        for (field,physical,label) in [(1,textBox ? 41 : 48,"fixed-height"),(3,textBox ? 41 : 48,"fixed-width"),
            (22,textBox ? 41 : 40,"dash"),(15,textBox ? 47 : 55,"fill"),(12,textBox ? 53 : 52,"brush")] +
            (textBox ? [] : [(25,50,"corner-only"),(25,48,"corner-bool-only")]) {
            var token = rootToken; token[(textBox ? 31 : 30)+field] = UInt8(physical)
            try refused(TextBoxSquareProfileFixture.slot(raw,12,token:token),label)
        }
        // Duplicate-only vs coherent standard+duplicate: the second must get
        // past the common duplicate check to the private/standard relation.
        let colorOld = textBox ? "/C [ 1 ]" : "/C [ 1 0 0 ]", colorNew = textBox ? "/C [ 0 ]" : "/C [ 0 0 1 ]"
        try refused(TextBoxSquareProfileFixture.literal(raw,old:colorOld,new:colorNew,occurrence:1),"duplicate-only-color")
        try refused(TextBoxSquareProfileFixture.literal(raw,old:colorOld,new:colorNew),"coherent-color")
        let oldBox = textBox ? "[ 40 40 140 80 ]" : "[ 38 78 162 142 ]"
        let newBox = textBox ? "[ 41 40 141 80 ]" : "[ 39 78 163 142 ]"
        try refused(TextBoxSquareProfileFixture.literal(raw,old:oldBox,new:newBox,occurrence:1),"duplicate-only-bounds")
        try refused(TextBoxSquareProfileFixture.literal(raw,old:oldBox,new:newBox),"coherent-bounds",box:textBox ? [41,40,141,80] : [39,78,163,142])
        try refused(TextBoxSquareProfileFixture.literal(raw,old:"/F 4",new:"/F 0"),"flags")
        try refused(TextBoxSquareProfileFixture.field(raw,textBox ? "/P 3 0 R" : "/P 4 0 R"),"wrong-owning-page")
        try refused(TextBoxSquareProfileFixture.field(raw,"/Unexpected true"),"unknown-standard-key")
        try refused(TextBoxSquareProfileFixture.field(raw,"/Unexpected null"),"unknown-null-standard-key")
        try refused(TextBoxSquareProfileFixture.field(raw,"/Type null"),"null-type")
        try refused(TextBoxSquareProfileFixture.field(raw,"/P null"),"null-owning-page")
        try refused(TextBoxSquareProfileFixture.literal(raw,old:textBox ? "/N 18 0 R" : "/N 24 0 R",new:textBox ? "/N 13 0 R" : "/N 17 0 R"),"AP-root-backedge")
        try refused(CapturedSDKProfileFixture.changingArchive(raw,old:textBox ? "416DC9FF-3CF7-4181-ADC3-69CA978A6BFD" : "409B8666-07B9-4B7B-AD53-EB5734C0F4F1",new:id),"private-UUID-equals-public-NM")
        try refused(CapturedSDKProfileFixture.changingArchive(raw,old:textBox ? "Reviewer" : "Laurent Dubertrand",new:textBox ? "OtherUsr" : "Unknown XXXXXXXXXX"),"author-binding")
        XCTAssertThrowsError(try apply(raw,identity:UUID().uuidString))
        let observation = try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:subtype,bounds:bounds,safePoint:{true})
        let foreign = textBox ? TextBoxSquareProfileFixture.squareSource : TextBoxSquareProfileFixture.textBoxSource
        XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(foreign,expectedFacts:LDUPdfNativeStage.inspect(foreign,password:nil),candidate:raw,observation:observation,page:1,annotationID:id,subtype:subtype,bounds:bounds,safePoint:{true}))
        if textBox {
            let textFaults: [(Int, Data, String)] = [(51,Data([0x23,0,0,0,0,0,0,0,0]),"stroke-width"),
                (87,Data([0x23,0x40,0x59,0x40,0,0,0,0,0]),"rect-width"),
                (88,Data([0x23,0x40,0x44,0x80,0,0,0,0,0]),"shared-40"),
                (125,Data([0x23,0x40,0x2a,0,0,0,0,0,0]),"font-size"),
                (126,Data([0x10,17]),"font-flags"),(129,Data([0x59])+Data("OtherFont".utf8),"font-name"),
                (131,Data([0x56])+Data("NSFake".utf8),"font-class"),(136,Data([0x42,0x31,0]),"black-color"),
                (137,Data([0x10,4]),"color-space"),(152,Data([0xa2,113,114]),"typing-key-sharing"),
                (155,Data([0xa2,116,117]),"typing-font-color-sharing")]
            for (slot,token,label) in textFaults {
                try refused(TextBoxSquareProfileFixture.slot(raw,slot,token:token),label)
            }
            for (old,new) in [("kCGColorSpaceGenericGrayGamma2_2","kCGColorSpaceGenericGrayGamma1_8"),("1.000000 1.000000","0.000000 1.000000"),("\\fs24","\\fs26")] {
                try refused(CapturedSDKProfileFixture.changingArchive(raw,old:old,new:new),old)
            }
            // RTF payload/class, attributed literal and DA NAME type are closed.
            for slot in [98,149] { var token = try TextBoxSquareProfileFixture.token(raw,slot); token[token.count-2] = 98; try refused(TextBoxSquareProfileFixture.slot(raw,slot,token:token),"RTF-\(slot)") }
            try refused(CapturedSDKProfileFixture.changingArchive(raw,old:"T041 visible",new:"T041 altered"),"private-contents")
            try refused(TextBoxSquareProfileFixture.literal(raw,old:"(T041 visible)",new:"(T041 altered)"),"coherent-contents")
            try refused(TextBoxSquareProfileFixture.literal(raw,old:"/Helvetica#232012#2320Tf#23200#2320g",new:"(Helvetica#232012#2320Tf#23200#2320)"),"DA-string")
        } else {
            for (slot,token,label) in [(45,Data([0x23,0x3f,0xf0,0,0,0,0,0,0]),"corner-real"),
                (45,Data([8]),"shared-zero-bool-type"),
                (50,Data([0x23,0x3f,0xf0,0,0,0,0,0,0]),"stroke-width"),
                (84,Data([0x23,0x40,0x5f,0x40,0,0,0,0,0]),"private-width"),
                (104,Data([0xa1,70]),"nonempty-typing"),(55,Data([0x80,0]),"stroke-null")] {
                try refused(TextBoxSquareProfileFixture.slot(raw,slot,token:token),label)
            }
            var rtf = try TextBoxSquareProfileFixture.token(raw,97); rtf[rtf.count-2] = 98
            try refused(TextBoxSquareProfileFixture.slot(raw,97,token:rtf),"placeholder-RTF")
            for (old,new) in [("kCGColorSpaceSRGB","kCGColorSpaceXXXX"),("/RD [ 2 2 2 2 ]","/RD [ 1 2 2 2 ]"),("/W 2","/W 3")] {
                let changed = old.hasPrefix("kCG") ? try CapturedSDKProfileFixture.changingArchive(raw,old:old,new:new) : try TextBoxSquareProfileFixture.literal(raw,old:old,new:new)
                try refused(changed,old)
            }
            try refused(CapturedSDKProfileFixture.changingArchive(raw,old:"1.000000 0.000000 0.000000 1.000000",new:"0.000000 0.000000 1.000000 1.000000"),"private-stroke-blue")
        }
        for mode in ["IDs","Info","original-private","original-alias"] {
            let changed = try ReviewFixture.mutate(result) { s,objects,trailer in
                if mode == "IDs" { trailer[key("ID")] = .array([.string(Data([0])),.string(Data([1]))]); return }
                if mode == "Info" {
                    if textBox { trailer[key("Info")] = .dictionary([key("Producer"):.string(key("unexpected"))]) }
                    else { trailer.removeValue(forKey:key("Info")) }
                    return
                }
                guard case .reference(let ref)? = trailer[key("Root")] else { throw OperationError(code:.verificationFailed) }
                var catalog = try s.dictionary(.reference(ref))
                catalog[key(mode == "original-private" ? "T041Private" : "T041Alias")] = mode == "original-private" ? .string(key("changed")) : .array([.reference(pages[0]),.reference(pages[1])])
                objects[ref] = .dictionary(catalog)
            }
            add(Self.attachment(changed,"T041-"+name+"-retained-loss-"+mode))
            XCTAssertThrowsError(try T035Conservation.verify(source:source,candidate:changed,pageIndex:1,annotationIndex:index,operation:.add),mode)
            try T035Conservation.verify(source:source,candidate:result,pageIndex:1,annotationIndex:index,operation:.add)
        }
        // Independent saved-product readback and AP consumption; the raw SDK
        // input is evidence, never passed to the strict general saved reader.
        let document = try XCTUnwrap(PDFDocument(data:raw)), expected = try XCTUnwrap(document.page(at:1)?.annotations[index])
        defer { withExtendedLifetime(document) {} }
        func appearance(_ bytes: Data) throws {
            try ReviewAssetService.verifySaved(bytes,pageIndex:1,index:index,expected:expected,annotationID:uuid,safePoint:{})
            // Independent literal program inspection closes the measured white
            // gray fill/black border/default width and Square inset transform.
            // This is NOT a new pixel tolerance or glyph-calibration waiver.
            let s = try T035PDFSyntax(bytes), p = try s.pageReferences(), a = try s.annotations(page:p[1])
            let d = try s.dictionary(a[index]), ap = try s.dictionary(try XCTUnwrap(d[key("AP")]))
            guard case .stream(let dictionary,let encoded) = try s.resolve(try XCTUnwrap(ap[key("N")])) else { throw OperationError(code:.verificationFailed) }
            let program = try s.decodedStream(encoded,dictionary:dictionary)
            guard program == (textBox ? TextBoxSquareProfileFixture.textBoxProgram : TextBoxSquareProfileFixture.squareProgram) else { throw OperationError(code:.fidelityRequiresReview) }
            if !textBox { try Self.historicalShapeAP(bytes, captured: raw, index: index) }
        }
        try appearance(result)
        if !textBox {
            // This captured source epoch contains Generic RGB. Its structural
            // import is evidence; it must refuse the new-output sRGB contract.
            XCTAssertThrowsError(try ReviewStageVerifier.authoredSRGB(result,page:1,index:index,
                color:.init(red:1,green:0,blue:0,alpha:1),safePoint:{}))
        }
        let foreignResource = try ReviewFixture.mutate(result) { s,objects,_ in
            let p = try s.pageReferences(), a = try s.annotations(page:p[1]), d = try s.dictionary(a[index]), ap = try s.dictionary(try XCTUnwrap(d[key("AP")]))
            guard case .reference(let ref)? = ap[key("N")], case .stream(var dictionary,let bytes) = try s.object(ref) else { throw OperationError(code:.verificationFailed) }
            var resources = try s.dictionary(try XCTUnwrap(dictionary[key("Resources")]))
            var spaces = try s.dictionary(try XCTUnwrap(resources[key("ColorSpace")]))
            spaces[key("CS1")] = .array([.name(key("ICCBased")),.reference(p[0])])
            resources[key("ColorSpace")] = .dictionary(spaces); dictionary[key("Resources")] = .dictionary(resources)
            objects[ref] = .stream(dictionary,bytes)
        }
        XCTAssertThrowsError(try ReviewStageVerifier.savedPixels(foreignResource,page:1,id:uuid,safePoint:{}))
        try appearance(result)
        for mode in ["blank","placement","color","clip",textBox ? "border" : "family"] + (textBox ? ["fill","glyph"] : []) {
            let changed = try ReviewFixture.mutate(result) { syntax,objects,_ in
                let p = try syntax.pageReferences(), values = try syntax.annotations(page:p[1]), a = try syntax.dictionary(values[index]), ap = try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                guard case .reference(let ref)? = ap[key("N")], case .stream(var d,let encoded) = try syntax.object(ref) else { throw OperationError(code:.verificationFailed) }
                var program = try syntax.decodedStream(encoded,dictionary:d)
                if mode == "blank" { program = Data("q Q\n".utf8) }
                else if mode == "placement" { program = Data("q 1 0 0 1 12 0 cm\n".utf8)+program+Data("\nQ".utf8) }
                else if mode == "clip" { program = Data("q 0 0 1 1 re W n\n".utf8)+program+Data("\nQ".utf8) }
                else {
                    let old = textBox ? (mode == "border" ? "0.5 0.5 99 39 re S" : mode == "fill" ? "0 0 100 40 re f" : mode == "glyph" ? "(T041 )" : "/CS2 cs 0 sc") : (mode == "family" ? "re S" : "1 0 0 SC")
                    let new = textBox ? (mode == "border" ? "0.5 0.5 99 39 re n" : mode == "fill" ? "0 0 100 40 re n" : mode == "glyph" ? "(T042 )" : "/CS2 cs 1 sc") : (mode == "family" ? "re f" : "0 0 1 SC")
                    let at = try XCTUnwrap(program.range(of:Data(old.utf8))); program.replaceSubrange(at,with:Data(new.utf8))
                }
                d[key("Length")] = .number(String(program.count)); d.removeValue(forKey:key("Filter")); d.removeValue(forKey:key("DecodeParms")); objects[ref] = .stream(d,program)
            }
            add(Self.attachment(changed,"T041-"+name+"-AP-only-"+mode))
            // Metadata and resources stay intact; missing used resources are
            // not allowed to masquerade as a later appearance-loss assertion.
            // A blank AP may refuse at resource-use closure because its real
            // resources are now unused; do not claim a later pixel subgate.
            if mode != "blank" { XCTAssertNoThrow(try ReviewStageVerifier.savedPixels(changed,page:1,id:uuid,safePoint:{})) }
            XCTAssertThrowsError(try appearance(changed),mode)
            try appearance(result)
        }
    }
    nonisolated func testMeasuredOrdinaryFreeTextSharingHasProfileSpecificSeventeenSlotBudget() throws {
        try NativeExecutionLane.queue.sync {
            let source=Native40GateFixture.freeTextSource,raw=Native40GateFixture.freeText,id="C18F2234-0446-4324-A4E7-1BE51066170A",bounds:[NSNumber]=[40,40,140,80]
            let facts=try LDUPdfNativeStage.inspect(source,password:nil)
            func apply(_ bytes:Data)throws->Data {
                let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:bytes,page:1,annotationID:id,subtype:"FreeText",bounds:bounds,safePoint:{true})
                return try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observation,page:1,annotationID:id,subtype:"FreeText",bounds:bounds,safePoint:{true})
            }
            add(Self.attachment(source,"T041-shared-FreeText-source"));add(Self.attachment(raw,"T041-shared-FreeText-raw"))
            let result=try apply(raw);add(Self.attachment(result,"T041-shared-FreeText-imported"))
            try T035Conservation.verify(source:source,candidate:result,pageIndex:1,annotationIndex:5,operation:.add)
            for mode in ["overLimit","integer","string","container","unknownUID","wideUID","extent","overlap"] {
                let changed=try Native40GateFixture.freeTextUnusedLoss(mode)
                add(Self.attachment(changed,"T041-shared-FreeText-unused-"+mode))
                XCTAssertNoThrow(try LDUPdfNativeStage.observeSDKReview(source,candidate:changed,page:1,annotationID:id,subtype:"FreeText",bounds:bounds,safePoint:{true}))
                if mode == "overLimit" {XCTAssertThrowsError(try apply(changed)){XCTAssertEqual(($0 as NSError).code,2)}}
                else {XCTAssertThrowsError(try apply(changed),mode)}
            }
            for (old,new) in [("Height","BadKey"),("Helvetica","OtherFont"),("T041 visible","T041 altered")] {
                let changed=try CapturedSDKProfileFixture.changingArchive(raw,old:old,new:new)
                XCTAssertThrowsError(try apply(changed))
            }
        }
    }
    nonisolated func testMeasuredTwoPointArrowBindsPrivateCodeEndingsBoundsAndActualHeadAP() throws {
        try NativeExecutionLane.queue.sync {
            let source=MeasuredGateFixture.lineSource,raw=Native40GateFixture.arrow,id="3032368A-FC23-4725-8075-E550667204D4",bounds:[NSNumber]=[32,72,168,148]
            let facts=try LDUPdfNativeStage.inspect(source,password:nil),uuid=try XCTUnwrap(UUID(uuidString:id))
            func apply(_ bytes:Data,rectangle:[NSNumber]?=nil)throws->Data {
                let selectedBounds=rectangle ?? bounds
                let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:bytes,page:1,annotationID:id,subtype:"Line",bounds:selectedBounds,safePoint:{true})
                return try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observation,page:1,annotationID:id,subtype:"Line",bounds:selectedBounds,safePoint:{true})
            }
            add(Self.attachment(source,"T041-two-point-arrow-source"));add(Self.attachment(raw,"T041-two-point-arrow-raw"))
            let result=try apply(raw);add(Self.attachment(result,"T041-two-point-arrow-imported"))
            try T035Conservation.verify(source:source,candidate:result,pageIndex:1,annotationIndex:7,operation:.add)
            func appearance(_ bytes:Data)throws {try Self.historicalShapeAP(bytes,captured:raw,index:7)}
            try appearance(result)
            XCTAssertThrowsError(try ReviewStageVerifier.authoredSRGB(result,page:1,index:7,
                color:.init(red:1,green:0,blue:0,alpha:1),safePoint:{}))
            XCTAssertThrowsError(try apply(Native40GateFixture.arrowWithPrivateCodeZero()))
            for ends in [["None","None"],["OpenArrow","None"]] {
                let changed=try ReviewFixture.mutate(raw){syntax,objects,_ in
                    func key(_ s:String)->Data{Data(s.utf8)}
                    let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1])
                    guard case .reference(let ref)?=items.last else {throw OperationError(code:.verificationFailed)}
                    var a=try syntax.dictionary(.reference(ref)),extras=try syntax.dictionary(try XCTUnwrap(a[key("AAPL:AKExtras")])),duplicate=try syntax.dictionary(try XCTUnwrap(extras[key("AAPL:AKPDFAnnotationDictionary")]))
                    let value:T035PDFValue = .array(ends.map{.name(key($0))});a[key("LE")]=value;duplicate[key("LE")]=value;extras[key("AAPL:AKPDFAnnotationDictionary")] = .dictionary(duplicate);a[key("AAPL:AKExtras")] = .dictionary(extras);objects[ref] = .dictionary(a)
                }
                XCTAssertThrowsError(try apply(changed))
            }
            let wrongMid=try MeasuredGateFixture.changingBinaryArchive(raw){bytes in
                let at=try XCTUnwrap(bytes.range(of:Data([0x23,0x40,0x59,0,0,0,0,0,0])));bytes[at.lowerBound+3]=0x40 // 100 -> 101
            }
            XCTAssertThrowsError(try apply(wrongMid))
            let wrongStart=try MeasuredGateFixture.changingBinaryArchive(raw){bytes in
                let at=try XCTUnwrap(bytes.range(of:Data([0x23,0x40,0x44,0,0,0,0,0,0])));bytes[at.lowerBound+3]=0x80 // 40 -> 41
            }
            XCTAssertThrowsError(try apply(wrongStart))
            let wrongBox=try ReviewFixture.mutate(raw){syntax,objects,_ in
                func key(_ s:String)->Data{Data(s.utf8)}
                let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1])
                guard case .reference(let ref)?=items.last else {throw OperationError(code:.verificationFailed)}
                var a=try syntax.dictionary(.reference(ref)),extras=try syntax.dictionary(try XCTUnwrap(a[key("AAPL:AKExtras")])),duplicate=try syntax.dictionary(try XCTUnwrap(extras[key("AAPL:AKPDFAnnotationDictionary")]))
                let box:T035PDFValue = .array([30,70,170,150].map{.number(String($0))});a[key("Rect")]=box;duplicate[key("Rect")]=box;extras[key("AAPL:AKPDFAnnotationDictionary")] = .dictionary(duplicate);a[key("AAPL:AKExtras")] = .dictionary(extras);objects[ref] = .dictionary(a)
            }
            XCTAssertThrowsError(try apply(wrongBox,rectangle:[30,70,170,150]))
            let noHead=try ReviewFixture.mutate(result){syntax,objects,_ in
                func key(_ s:String)->Data{Data(s.utf8)}
                let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1]),a=try syntax.dictionary(try XCTUnwrap(items.last)),ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                guard case .reference(let ref)?=ap[key("N")],case .stream(var d,_)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                let program=Data("q 1 0 0 RG 2 w 1 J 1 j 8 8 m 128 68 l S Q\n".utf8)
                d[key("Length")] = .number(String(program.count));d[key("Resources")] = .dictionary([:]);d.removeValue(forKey:key("Filter"));d.removeValue(forKey:key("DecodeParms"));objects[ref] = .stream(d,program)
            }
            XCTAssertNoThrow(try ReviewStageVerifier.savedPixels(noHead,page:1,id:uuid,safePoint:{}));XCTAssertThrowsError(try appearance(noHead))
            let shifted=try ReviewFixture.mutate(result){syntax,objects,_ in
                func key(_ s:String)->Data{Data(s.utf8)}
                let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1]),a=try syntax.dictionary(try XCTUnwrap(items.last)),ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                guard case .reference(let ref)?=ap[key("N")],case .stream(var d,let encoded)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                // Preserve the real program, resource names and ALL resource
                // uses. Only its geometry is displaced by a literal transform.
                let program=Data("q 1 0 0 1 0 12 cm\n".utf8)+(try syntax.decodedStream(encoded,dictionary:d))+Data("\nQ\n".utf8)
                d[key("Length")] = .number(String(program.count));d.removeValue(forKey:key("Filter"));d.removeValue(forKey:key("DecodeParms"));objects[ref] = .stream(d,program)
            }
            add(Self.attachment(shifted,"T041-arrow-resource-preserved-displacement"))
            XCTAssertNoThrow(try ReviewStageVerifier.savedPixels(shifted,page:1,id:uuid,safePoint:{}))
            XCTAssertThrowsError(try appearance(shifted))
        }
    }

    nonisolated func testRetainedInkRawSDKContainsFreshAPExactStrokesAndIdentity() throws {
        try NativeExecutionLane.queue.sync {
            let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            var raw=Data()
            add(Self.attachment(source,"T041-retained-ink-original"))
            let result=try Self.run(source,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.ink],path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1),capture:{bytes in
                raw=bytes
                self.add(Self.attachment(bytes,"T041-retained-ink-fresh-raw"))
                do {
                    try ReviewStageVerifier.requireRetainedInkAP(bytes,page:1,index:0,identity:ReviewFixture.ink.uuidString)
                } catch {
                    XCTFail("Captured retained-Ink SDK output must contain its genuine normal appearance")
                }
            })
            add(Self.attachment(result.bytes,"T041-retained-ink-imported"))
            let syntax=try T035PDFSyntax(raw),p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1]),a=try syntax.dictionary(items[0])
            XCTAssertEqual(try syntax.array(try XCTUnwrap(a[Data("InkList".utf8)])),[
                .array([.number("40"),.number("140"),.number("160"),.number("140")]),
                .array([.number("40"),.number("180"),.number("160"),.number("180")])])
            for mode in ["missing","blank","oldGeometry"] {
                let changed=try ReviewFixture.mutate(raw){syntax,objects,_ in
                    func key(_ s:String)->Data{Data(s.utf8)}
                    let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1])
                    guard case .reference(let ref)=items[0] else {throw OperationError(code:.verificationFailed)}
                    var a=try syntax.dictionary(.reference(ref))
                    if mode == "missing" {a.removeValue(forKey:key("AP"));objects[ref] = .dictionary(a);return}
                    let ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                    guard case .reference(let normal)?=ap[key("N")],case .stream(var d,_)=try syntax.object(normal) else {throw OperationError(code:.verificationFailed)}
                    let program=Data((mode == "blank" ? "q Q\n":"q 1 0 0 RG 2 w 1 J 1 j 10 20 m 130 20 l S 10 60 m 130 60 l S 10 100 m 130 100 l S Q\n").utf8)
                    d[key("Length")] = .number(String(program.count));d[key("Resources")] = .dictionary([:]);d.removeValue(forKey:key("Filter"));d.removeValue(forKey:key("DecodeParms"));objects[normal] = .stream(d,program)
                }
                add(Self.attachment(changed,"T041-retained-ink-AP-loss-"+mode))
                if mode == "missing" {XCTAssertThrowsError(try ReviewStageVerifier.requireRetainedInkAP(changed,page:1,index:0,identity:ReviewFixture.ink.uuidString))}
                else {
                    XCTAssertNoThrow(try ReviewStageVerifier.savedPixels(changed,page:1,id:ReviewFixture.ink,safePoint:{}))
                    XCTAssertThrowsError(try ReviewStageVerifier.inkAppearance(changed,page:1,index:0,bounds:CGRect(x:30,y:80,width:150,height:120),strokes:[ [.init(x:40,y:140),.init(x:160,y:140)], [.init(x:40,y:180),.init(x:160,y:180)] ],color:.init(red:1,green:0,blue:0,alpha:1),width:2,opacity:1,safePoint:{}))
                }
            }
        }
    }

    nonisolated func testStoredReviewFlagsRejectMissingNonintegerHiddenNonprintAndForbiddenBits() throws {
        try NativeExecutionLane.queue.sync {
            let source=T039ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
            let quad=PDFQuad(lowerLeft:.init(x:40,y:180),lowerRight:.init(x:140,y:180),upperRight:.init(x:140,y:200),upperLeft:.init(x:40,y:200))
            let result=try Self.run(source,pages:pages,command:.addMarkup(pageID:pages[1],annotationID:id,subtype:.squiggle,quads:[quad],color:.init(red:1,green:0,blue:0,alpha:1),author:"Reviewer"))
            let document=try XCTUnwrap(PDFDocument(data:result.bytes)),expected=try XCTUnwrap(document.page(at:1)?.annotations[4])
            defer {withExtendedLifetime(document){}}
            func verify(_ bytes:Data)throws {try ReviewAssetService.verifySaved(bytes,pageIndex:1,index:4,expected:expected,annotationID:id,safePoint:{})}
            try verify(result.bytes)
            var faults:[T035PDFValue?]=[nil,.number("4.5"),.number("4.0"),.string(Data("4".utf8)),.boolean(true),.number("0"),.number("8"),.number("-4"),.number("1028")]
            for bit in [1,2,32,64,128,512] {faults.append(.number(String(4|bit)))}
            for (i,value) in faults.enumerated() {
                let changed=try ReviewFixture.mutate(result.bytes){syntax,objects,_ in
                    let p=try syntax.pageReferences(),a=try syntax.annotations(page:p[1])
                    guard case .reference(let ref)=a[4] else {throw OperationError(code:.verificationFailed)}
                    var d=try syntax.dictionary(.reference(ref));d[Data("F".utf8)]=value;objects[ref] = .dictionary(d)
                }
                add(Self.attachment(changed,"T041-stored-flags-loss-\(i)"))
                XCTAssertNoThrow(try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{}))
                XCTAssertThrowsError(try verify(changed))
            }
        }
    }

    nonisolated func testMeasuredPrimitiveLineExtrasBindPointsMidpointStrokeColorAndEndings() throws {
        try NativeExecutionLane.queue.sync {
            let source=MeasuredGateFixture.lineSource,raw=MeasuredGateFixture.line,id="93E3EF3A-839F-480D-858F-371D5F0CAD6C",bounds:[NSNumber]=[38,78,162,142]
            let facts=try LDUPdfNativeStage.inspect(source,password:nil)
            func apply(_ bytes:Data)throws->Data {
                let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:bytes,page:1,annotationID:id,subtype:"Line",bounds:bounds,safePoint:{true})
                return try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observation,page:1,annotationID:id,subtype:"Line",bounds:bounds,safePoint:{true})
            }
            add(Self.attachment(source,"T041-line-profile-source"));add(Self.attachment(raw,"T041-line-profile-raw"))
            let result=try apply(raw);add(Self.attachment(result,"T041-line-profile-imported"))
            try T035Conservation.verify(source:source,candidate:result,pageIndex:1,annotationIndex:7,operation:.add)
            try Self.historicalShapeAP(result, captured: raw, index: 7)
            XCTAssertThrowsError(try ReviewStageVerifier.authoredSRGB(result,page:1,index:7,
                color:.init(red:1,green:0,blue:0,alpha:1),safePoint:{}))
            for (old,new) in [("AKArrowAnnotation","AKOtherAnnotation"),("startPoint","wrongPoint"),("midPoint","badPoint"),("arrowHeadStyle","arrowHeadOther"),
                              ("1.000000 0.000000 0.000000 1.000000 kCGColorSpaceSRGB 1.000000","0.000000 0.000000 1.000000 1.000000 kCGColorSpaceSRGB 1.000000")] {
                let changed=try CapturedSDKProfileFixture.changingArchive(raw,old:old,new:new)
                add(Self.attachment(changed,"T041-line-private-profile-loss"))
                XCTAssertNoThrow(try LDUPdfNativeStage.observeSDKReview(source,candidate:changed,page:1,annotationID:id,subtype:"Line",bounds:bounds,safePoint:{true}))
                XCTAssertThrowsError(try apply(changed))
            }
            let changed=try MeasuredGateFixture.changingBinaryArchive(raw){bytes in
                let old=Data([0x23,0x40,0x44,0,0,0,0,0,0]) // captured private start X = 40
                let at=try XCTUnwrap(bytes.range(of:old));bytes[at.lowerBound+3]=0x80 // 41; standard /L remains 40
            }
            XCTAssertThrowsError(try apply(changed))
            let wrongEnds=try ReviewFixture.mutate(raw){syntax,objects,_ in
                func key(_ s:String)->Data{Data(s.utf8)}
                let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1])
                guard case .reference(let ref)?=items.last else {throw OperationError(code:.verificationFailed)}
                var a=try syntax.dictionary(.reference(ref)),extras=try syntax.dictionary(try XCTUnwrap(a[key("AAPL:AKExtras")])),duplicate=try syntax.dictionary(try XCTUnwrap(extras[key("AAPL:AKPDFAnnotationDictionary")]))
                let ends:T035PDFValue = .array([.name(key("None")),.name(key("OpenArrow"))])
                a[key("LE")]=ends;duplicate[key("LE")]=ends;extras[key("AAPL:AKPDFAnnotationDictionary")] = .dictionary(duplicate);a[key("AAPL:AKExtras")] = .dictionary(extras);objects[ref] = .dictionary(a)
            }
            XCTAssertNoThrow(try LDUPdfNativeStage.observeSDKReview(source,candidate:wrongEnds,page:1,annotationID:id,subtype:"Line",bounds:bounds,safePoint:{true}))
            XCTAssertThrowsError(try apply(wrongEnds)) // private arrowHeadStyle remains the measured zero
        }
    }

    nonisolated func testSquigglySavedWaveformRejectsFlatShiftedColorClippedAndBlankAP() throws {
        try NativeExecutionLane.queue.sync {
            let source=T039ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
            let quad=PDFQuad(lowerLeft:.init(x:40,y:180),lowerRight:.init(x:140,y:180),upperRight:.init(x:140,y:200),upperLeft:.init(x:40,y:200))
            let color=PDFColorValue(red:1,green:0,blue:0,alpha:1),box=CGRect(x:40,y:180,width:100,height:20)
            let result=try Self.run(source,pages:pages,command:.addMarkup(pageID:pages[1],annotationID:id,subtype:.squiggle,quads:[quad],color:color,author:"Reviewer"))
            func verify(_ bytes:Data)throws {try ReviewStageVerifier.squigglyAppearance(bytes,page:1,id:id,bounds:box,quads:[quad],color:color,safePoint:{})}
            try verify(result.bytes);add(Self.attachment(result.bytes,"T041-waveform-positive"))
            for mode in ["flat","shifted","color","clipped","blank"] {
                let changed=try ReviewFixture.mutate(result.bytes){syntax,objects,_ in
                    func key(_ s:String)->Data{Data(s.utf8)}
                    let p=try syntax.pageReferences(),items=try syntax.annotations(page:p[1]),a=try syntax.dictionary(try XCTUnwrap(items.last)),ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                    guard case .reference(let ref)?=ap[key("N")],case .stream(var d,let encoded)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                    let actual=try syntax.decodedStream(encoded,dictionary:d),program:Data
                    if mode == "blank" {program=Data("q Q\n".utf8);d[key("Resources")] = .dictionary([:])}
                    else if mode == "flat" || mode == "color" {
                        if mode == "flat" {program=Data("q 1 0 0 RG 1 w 1 J 0 2 m 100 2 l S Q\n".utf8)}
                        else {
                            var waveform="q 0 0 1 RG 1 w 1 J 1 j "
                            for i in 0...1600 {let x=Double(i)/16,y=2+sin(Double.pi*x/2);waveform+="\(x) \(y) \(i==0 ? "m":"l")\n"}
                            waveform+="S Q\n";program=Data(waveform.utf8)
                        }
                        d[key("Resources")] = .dictionary([:])
                    } else {program=Data((mode == "shifted" ? "q 1 0 0 1 0 8 cm\n":"q 0 0 1 1 re W n\n").utf8)+actual+Data("\nQ\n".utf8)}
                    d[key("Length")] = .number(String(program.count));d.removeValue(forKey:key("Filter"));d.removeValue(forKey:key("DecodeParms"));objects[ref] = .stream(d,program)
                }
                add(Self.attachment(changed,"T041-waveform-loss-"+mode))
                XCTAssertNoThrow(try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{}))
                let a=try T035PDFSyntax(result.bytes),b=try T035PDFSyntax(changed),p=try a.pageReferences(),q=try b.pageReferences()
                XCTAssertEqual(try a.dictionary(a.annotations(page:p[1])[4]),try b.dictionary(b.annotations(page:q[1])[4]))
                XCTAssertThrowsError(try verify(changed),mode)
            }
            XCTAssertThrowsError(try ReviewStageVerifier.squigglyAppearance(result.bytes,page:1,id:id,bounds:box,quads:[quad],color:.init(red:0,green:0,blue:1,alpha:1),safePoint:{}))
        }
    }
    nonisolated func testSquigglyUsesEveryQuadOnRotatedCroppedPage() throws {
        try NativeExecutionLane.queue.sync {
            let source=T039ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
            let first=PDFQuad(lowerLeft:.init(x:40,y:180),lowerRight:.init(x:140,y:180),upperRight:.init(x:140,y:200),upperLeft:.init(x:40,y:200))
            let second=PDFQuad(lowerLeft:.init(x:160,y:200),lowerRight:.init(x:240,y:220),upperRight:.init(x:236,y:240),upperLeft:.init(x:156,y:220))
            let color=PDFColorValue(red:1,green:0,blue:0,alpha:1),box=CGRect(x:40,y:180,width:200,height:60)
            let result=try Self.run(source,pages:pages,command:.addMarkup(pageID:pages[1],annotationID:id,subtype:.squiggle,quads:[first,second],color:color,author:"Reviewer"))
            try ReviewStageVerifier.authoredSRGB(result.bytes,page:1,index:4,color:color,expectedAssignments:2,safePoint:{})
            XCTAssertThrowsError(try ReviewStageVerifier.authoredSRGB(result.bytes,page:1,index:4,color:color,safePoint:{}))
            try ReviewStageVerifier.squigglyAppearance(result.bytes,page:1,id:id,bounds:box,quads:[first,second],color:color,safePoint:{})
            XCTAssertThrowsError(try ReviewStageVerifier.squigglyAppearance(result.bytes,page:1,id:id,bounds:box,quads:[first],color:color,safePoint:{}))
            try T035Conservation.verify(source:source,candidate:result.bytes,pageIndex:1,annotationIndex:4,operation:.add)
            let laterColor=try Self.inkAP(result.bytes,index:4){_,_,program in
                let red=Data("/CS1 CS 1 0 0 SC".utf8)
                let firstUse=try XCTUnwrap(program.range(of:red))
                let laterUse=try XCTUnwrap(program.range(of:red,in:firstUse.upperBound..<program.endIndex))
                XCTAssertNil(program.range(of:red,in:laterUse.upperBound..<program.endIndex))
                let prefix=program[..<laterUse.lowerBound]
                program.replaceSubrange(laterUse,with:Data("/CS1 CS 0 0 1 SC".utf8))
                XCTAssertEqual(program[..<laterUse.lowerBound],prefix)
            }
            XCTAssertNotEqual(laterColor,result.bytes)
            add(Self.attachment(laterColor,"T041-second-quad-used-color-only-loss"))
            let before=try T035PDFSyntax(result.bytes),after=try T035PDFSyntax(laterColor)
            let p=try before.pageReferences(),q=try after.pageReferences()
            XCTAssertEqual(try before.dictionary(before.annotations(page:p[1])[4]),try after.dictionary(after.annotations(page:q[1])[4]))
            _ = try ReviewStageVerifier.savedPixels(laterColor,page:1,id:id,safePoint:{})
            XCTAssertThrowsError(try ReviewStageVerifier.authoredSRGB(laterColor,page:1,index:4,color:color,expectedAssignments:2,safePoint:{}))
            XCTAssertThrowsError(try ReviewStageVerifier.squigglyAppearance(laterColor,page:1,id:id,bounds:box,quads:[first,second],color:color,safePoint:{}))
            try ReviewStageVerifier.squigglyAppearance(result.bytes,page:1,id:id,bounds:box,quads:[first,second],color:color,safePoint:{})
        }
    }

    nonisolated func testNewInkRejectsAPOnlyWrongGeometryColorClippingAndBlankWithMetadataIntact() throws {
        try NativeExecutionLane.queue.sync {
            let source=T039ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
            let strokes=[[PDFPoint(x:40,y:100),.init(x:90,y:140),.init(x:160,y:100)]]
            let color=PDFColorValue(red:1,green:0,blue:0,alpha:1),box=CGRect(x:38,y:98,width:124,height:44)
            let result=try Self.run(source,pages:pages,command:.addInk(pageID:pages[1],annotationID:id,strokes:strokes,width:2,color:color,author:"Ink proof"))
            func verify(_ bytes:Data)throws {
                try ReviewStageVerifier.inkAppearance(bytes,page:1,index:4,bounds:box,strokes:strokes,color:color,width:2,opacity:1,safePoint:{})
            }
            try verify(result.bytes)
            for mode in ["geometry","color","clipping","blank"] {
                let changed=try ReviewFixture.mutate(result.bytes){syntax,objects,_ in
                    func key(_ s:String)->Data{Data(s.utf8)}
                    let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1]),a=try syntax.dictionary(try XCTUnwrap(items.last)),ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                    guard case .reference(let ref)?=ap[key("N")],case .stream(var d,_)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                    let program=Data((mode == "blank" ? "q Q\n":
                        "q \(mode == "clipping" ? "0 0 1 1 re W n ":"")\(mode == "color" ? "0 0 1":"1 0 0") RG 2 w 1 J 1 j 2 2 m 52 \(mode == "geometry" ? "4":"42") l 122 2 l S Q\n").utf8)
                    d[Data("Length".utf8)] = .number(String(program.count));d.removeValue(forKey:key("Filter"));d.removeValue(forKey:key("DecodeParms"));d[key("Resources")] = .dictionary([:]);objects[ref] = .stream(d,program)
                }
                add(Self.attachment(changed,"T041-new-ink-AP-only-"+mode))
                let before=try T035PDFSyntax(result.bytes),after=try T035PDFSyntax(changed)
                let p=try before.pageReferences(),q=try after.pageReferences(),a=try before.annotations(page:p[1]),b=try after.annotations(page:q[1])
                XCTAssertEqual(try before.dictionary(a[4]),try after.dictionary(b[4]))
                XCTAssertNoThrow(try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{}))
                XCTAssertThrowsError(try verify(changed),mode)
            }
        }
    }

    nonisolated func testSquigglyRetainsActualStoredAuthorAndRejectsAuthorQuadColorTypeBoundsFlagLoss() throws {
        try NativeExecutionLane.queue.sync {
            let source=T039ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
            let quad=PDFQuad(lowerLeft:.init(x:40,y:180),lowerRight:.init(x:140,y:180),upperRight:.init(x:140,y:200),upperLeft:.init(x:40,y:200))
            let result=try Self.run(source,pages:pages,command:.addMarkup(pageID:pages[1],annotationID:id,subtype:.squiggle,
                quads:[quad],color:.init(red:1,green:0,blue:0,alpha:1),author:"Reviewer"))
            add(Self.attachment(result.bytes,"T041-squiggly-stored-author-positive"))
            let expected=PDFAnnotation(bounds:CGRect(x:40,y:180,width:100,height:20),forType:PDFAnnotationSubtype(rawValue:"Squiggly"),withProperties:nil)
            expected.color = .red;expected.userName="Reviewer"
            XCTAssertTrue(expected.setValue("Reviewer",forAnnotationKey:PDFAnnotationKey(rawValue:"T")))
            expected.quadrilateralPoints=[NSValue(point:.init(x:0,y:20)),NSValue(point:.init(x:100,y:20)),NSValue(point:.init(x:0,y:0)),NSValue(point:.init(x:100,y:0))]
            let syntax=try T035PDFSyntax(result.bytes),refs=try syntax.pageReferences(),annotations=try syntax.annotations(page:refs[1])
            let actual=try syntax.dictionary(try XCTUnwrap(annotations.last))
            XCTAssertEqual(actual[Data("T".utf8)],.string(Data("Reviewer".utf8)))
            try ReviewAssetService.verifySaved(result.bytes,pageIndex:1,index:4,expected:expected,annotationID:id,safePoint:{})
            for key in ["T","QuadPoints","C","Subtype","Rect","F"] {
                let changed=try ReviewFixture.mutate(result.bytes){syntax,objects,_ in
                    let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
                    guard case .reference(let ref)?=items.last else {throw OperationError(code:.verificationFailed)}
                    var dictionary=try syntax.dictionary(.reference(ref));dictionary.removeValue(forKey:Data(key.utf8));objects[ref] = .dictionary(dictionary)
                }
                add(Self.attachment(changed,"T041-squiggly-loss-"+key))
                XCTAssertThrowsError(try ReviewAssetService.verifySaved(changed,pageIndex:1,index:4,expected:expected,annotationID:id,safePoint:{}),key)
            }
        }
    }

    nonisolated func testAllAddFamiliesKeepOriginalGraphOnRotatedCroppedSecondPage() throws {
        try NativeExecutionLane.queue.sync {
            let source = T039ReviewFixture.pdf(importFlags: 1), pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())]
            let quad = PDFQuad(lowerLeft: .init(x: 40, y: 180), lowerRight: .init(x: 140, y: 180),
                upperRight: .init(x: 140, y: 200), upperLeft: .init(x: 40, y: 200))
            let color = PDFColorValue(red: 1, green: 0, blue: 0, alpha: 1)
            var commands = [ReviewCommand]()
            for type in [ReviewMarkupKind.highlight, .underline, .squiggle, .strikeout] {
                commands.append(.addMarkup(pageID: pages[1], annotationID: UUID(), subtype: type, quads: [quad], color: color, author: "Reviewer"))
            }
            for type in [ReviewCommentKind.note, .freeText, .textBox, .callout] {
                commands.append(.addComment(pageID: pages[1], annotationID: UUID(), subtype: type,
                    bounds: .init(x: 40, y: 40, width: 100, height: 40), contents: "T041 visible", author: "Reviewer",
                    calloutPoints: type == .callout ? [.init(x: 25, y: 30), .init(x: 40, y: 40)] : nil))
            }
            commands.append(.addInk(pageID: pages[1], annotationID: UUID(), strokes: [[.init(x: 40, y: 40), .init(x: 140, y: 80)]],
                width: 2, color: color, author: "Reviewer"))
            for type in [ReviewShapeKind.line, .arrow, .rectangle, .ellipse, .polygon, .polyline] {
                commands.append(.addShape(pageID: pages[1], annotationID: UUID(), kind: type,
                    points: type == .line || type == .arrow ? [.init(x: 40, y: 40), .init(x: 140, y: 80)] :
                        [.init(x: 40, y: 40), .init(x: 140, y: 40), .init(x: 140, y: 80)], color: color, width: 2))
            }
            for (index, command) in commands.enumerated() {
                var captured = Data()
                defer { if !captured.isEmpty { add(Self.attachment(captured, "T041-raw-\(index)")) } }
                let result = try Self.run(source, pages: pages, command: command, capture: { captured = $0 })
                add(Self.attachment(result.bytes, "T041-approved-\(index)"))
                try T035Conservation.verify(source: source, candidate: result.bytes, pageIndex: 1, annotationIndex: 5, operation: .add)
                let syntax = try T035PDFSyntax(result.bytes), refs = try syntax.pageReferences()
                let annotations = try syntax.annotations(page: refs[1])
                XCTAssertEqual(annotations.count, 6)
                let saved = try syntax.dictionary(annotations[5])
                XCTAssertNotNil(saved[Data("AP".utf8)])
                XCTAssertEqual(result.affectedPageID, pages[1])
                XCTAssertFalse(captured.isEmpty)
            }
        }
    }
    nonisolated func testPrivateObservationRejectsSwappedCandidateAndSource() throws {
        try NativeExecutionLane.queue.sync {
            let source = T039ReviewFixture.pdf(), document = try XCTUnwrap(PDFDocument(data: source)), page = try XCTUnwrap(document.page(at: 1))
            let id = UUID().uuidString, bounds: [NSNumber] = [160, 240, 180, 260]
            let note = PDFAnnotation(bounds: CGRect(x: 160, y: 240, width: 20, height: 20), forType: .text, withProperties: nil)
            XCTAssertTrue(note.setValue(id, forAnnotationKey: .name)); note.modificationDate = nil; note.shouldPrint = true; note.shouldDisplay = true; page.addAnnotation(note)
            let raw = try XCTUnwrap(document.dataRepresentation()); add(Self.attachment(raw, "T041-provenance-actual-raw"))
            let observed = try LDUPdfNativeStage.observeSDKReview(source, candidate: raw, page: 1, annotationID: id,
                subtype: "Text", bounds: bounds, safePoint: { true })
            let facts = try LDUPdfNativeStage.inspect(source, password: nil)
            let good = try LDUPdfNativeStage.applySDKReview(source, expectedFacts: facts, candidate: raw, observation: observed,
                page: 1, annotationID: id, subtype: "Text", bounds: bounds, safePoint: { true })
            try T035Conservation.verify(source: source, candidate: good, pageIndex: 1, annotationIndex: 4, operation: .add)
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(T039ReviewFixture.pdf(importFlags: 1), expectedFacts: facts,
                candidate: raw, observation: observed, page: 1, annotationID: id, subtype: "Text", bounds: bounds, safePoint: { true }))
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source, expectedFacts: facts, candidate: source,
                observation: observed, page: 1, annotationID: id, subtype: "Text", bounds: bounds, safePoint: { true }))
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source, expectedFacts: facts, candidate: raw,
                observation: observed, page: 0, annotationID: id, subtype: "Text", bounds: bounds, safePoint: { true }))
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source, expectedFacts: facts, candidate: raw,
                observation: observed, page: 1, annotationID: UUID().uuidString, subtype: "Text", bounds: bounds, safePoint: { true }))
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source, expectedFacts: facts, candidate: raw,
                observation: observed, page: 1, annotationID: id, subtype: "Ink", bounds: bounds, safePoint: { true }))
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source, expectedFacts: facts, candidate: raw,
                observation: observed, page: 1, annotationID: id, subtype: "Text", bounds: [161,240,181,260], safePoint: { true }))
        }
    }
    nonisolated func testCancelledDeniedAndDuplicateIdentityProduceNoCandidate() throws {
        try NativeExecutionLane.queue.sync {
            let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())], bytes = T039ReviewFixture.pdf(), id = UUID()
            let command = ReviewCommand.addComment(pageID: pages[1], annotationID: id, subtype: .note,
                bounds: .init(x: 160, y: 240, width: 20, height: 20), contents: "Note", author: "Reviewer", calloutPoints: nil)
            let first = try Self.run(bytes, pages: pages, command: command)
            XCTAssertThrowsError(try Self.run(first.bytes, pages: pages, command: command))
            XCTAssertThrowsError(try Self.run(bytes, pages: pages, command: command, cancelled: true))
            XCTAssertThrowsError(try Self.run(bytes, pages: pages, command: command, annotate: false))
        }
    }
    nonisolated func testSavedNormalAppearanceUsesIndependentConsumerAndLiteralRedStrokeMask() throws {
        try NativeExecutionLane.queue.sync {
            let source = T039ReviewFixture.pdf(), pages = [PageID(rawValue: UUID()),PageID(rawValue: UUID())], id = UUID()
            let result = try Self.run(source, pages: pages, command: .addInk(pageID: pages[1], annotationID: id,
                strokes: [[.init(x: 40,y: 100),.init(x: 140,y: 140)]], width: 2,
                color: .init(red: 1,green: 0,blue: 0,alpha: 1), author: "Literal mask"))
            add(Self.attachment(result.bytes,"T041-AP-literal-positive"))
            let positive = try ReviewStageVerifier.savedPixels(result.bytes, page: 1, id: id, safePoint: {})
            let raster = XCTAttachment(data: positive, uniformTypeIdentifier: "public.data")
            raster.name = "T041-literal-red-positive-256x256-rgba"; raster.lifetime = .keepAlways; add(raster)
            let count = Self.redStrokePixels(positive)
            XCTAssertGreaterThan(count.inside, 200); XCTAssertEqual(count.outside, 0)
            for mode in ["blue","shifted","blank"] {
                let document = try XCTUnwrap(PDFDocument(data: result.bytes)), page = try XCTUnwrap(document.page(at: 1))
                let selected = try XCTUnwrap(page.annotations.last)
                for path in try XCTUnwrap(selected.paths) { selected.remove(path) }
                if mode != "blank" {
                    let path = NSBezierPath(); path.move(to: .init(x: 2,y: mode == "shifted" ? 18 : 2))
                    path.line(to: .init(x: 102,y: mode == "shifted" ? 18 : 42)); selected.add(path)
                }
                selected.color = mode == "blue" ? .blue : .red
                let changed = try XCTUnwrap(document.dataRepresentation()); add(Self.attachment(changed,"T041-AP-literal-" + mode))
                if mode == "blank" {
                    do {
                        let pixels = try ReviewStageVerifier.savedPixels(changed, page: 1, id: id, safePoint: {})
                        XCTAssertEqual(Self.redStrokePixels(pixels).inside, 0)
                    } catch {
                        let failure = try XCTUnwrap(error as? OperationError)
                        XCTAssertTrue([OperationErrorCode.unsupportedContent,.fidelityRequiresReview].contains(failure.code))
                    }
                } else {
                    let pixels = try ReviewStageVerifier.savedPixels(changed, page: 1, id: id, safePoint: {})
                    let altered = Self.redStrokePixels(pixels)
                    if mode == "blue" { XCTAssertEqual(altered.inside + altered.outside, 0) }
                    else { XCTAssertGreaterThan(altered.outside, 200) }
                }
            }
        }
    }
    nonisolated func testObservedSelectedActionCannotEnterOriginalGraph() throws {
        try NativeExecutionLane.queue.sync {
            let source = T039ReviewFixture.pdf(), document = try XCTUnwrap(PDFDocument(data: source)), page = try XCTUnwrap(document.page(at: 1))
            let id = UUID().uuidString, bounds: [NSNumber] = [160,240,180,260]
            let a = PDFAnnotation(bounds: .init(x:160,y:240,width:20,height:20), forType: .text, withProperties:nil)
            XCTAssertTrue(a.setValue(id,forAnnotationKey:.name)); a.shouldPrint = true; a.shouldDisplay = true; page.addAnnotation(a)
            let facts = try LDUPdfNativeStage.inspect(source,password:nil)
            let good = try XCTUnwrap(document.dataRepresentation()); add(Self.attachment(good,"T041-closure-positive-raw"))
            let observed = try LDUPdfNativeStage.observeSDKReview(source,candidate:good,page:1,annotationID:id,subtype:"Text",bounds:bounds,safePoint:{true})
            _ = try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:good,observation:observed,page:1,annotationID:id,subtype:"Text",bounds:bounds,safePoint:{true})
            a.action = PDFActionURL(url: try XCTUnwrap(URL(string:"https://example.org/forbidden-review-action")))
            let malicious = try XCTUnwrap(document.dataRepresentation()); add(Self.attachment(malicious,"T041-selected-action-refused-raw"))
            let bad = try LDUPdfNativeStage.observeSDKReview(source,candidate:malicious,page:1,annotationID:id,subtype:"Text",bounds:bounds,safePoint:{true})
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:malicious,observation:bad,page:1,annotationID:id,subtype:"Text",bounds:bounds,safePoint:{true}))
        }
    }
    nonisolated func testInkEraserCrossingParallelNearMissAndRetainedStrokes() throws {
        try NativeExecutionLane.queue.sync {
            let source = ReviewFixture.pdf(), pages = [PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            for path in [[PDFPoint(x:100,y:90),.init(x:100,y:110)], [.init(x:50,y:101.5),.init(x:150,y:101.5)]] {
                let result = try Self.run(source,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.ink],path:path,radius:1))
                let syntax = try T035PDFSyntax(result.bytes), refs = try syntax.pageReferences(), annotations = try syntax.annotations(page:refs[1])
                let selected = try syntax.dictionary(annotations[0]), list = try syntax.array(try XCTUnwrap(selected[Data("InkList".utf8)]))
                XCTAssertEqual(list,[.array([.number("40"),.number("140"),.number("160"),.number("140")]),.array([.number("40"),.number("180"),.number("160"),.number("180")])])
                try ReviewConservation.verifyInkErase(source:source,candidate:result.bytes,pageIndex:1,annotationIndices:[0],path:path,radius:1)
                let pixels = try ReviewStageVerifier.savedPixels(result.bytes,page:1,id:ReviewFixture.ink,safePoint:{})
                XCTAssertTrue(pixels.contains(where:{$0 < 100}))
            }
            for y in [102.5,104.0] {
                var captures = 0
                XCTAssertThrowsError(try Self.run(source,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.ink],
                    path:[.init(x:50,y:y),.init(x:150,y:y)],radius:1),capture:{_ in captures += 1}))
                XCTAssertEqual(captures,0)
            }
        }
    }
    nonisolated func testInkEraserAllStrokesRemovalKeepsMixedContentAndUnselectedInk() throws {
        try NativeExecutionLane.queue.sync {
            let source = ReviewFixture.pdf(), pages = [PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            let path = [PDFPoint(x:100,y:90),.init(x:100,y:190)]
            let result = try Self.run(source,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.ink,ReviewFixture.otherInk],path:path,radius:2))
            add(Self.attachment(result.bytes,"T041-erase-all-selected-strokes"))
            try ReviewConservation.verifyInkErase(source:source,candidate:result.bytes,pageIndex:1,annotationIndices:[0,1],path:path,radius:2)
            let document = try XCTUnwrap(PDFDocument(data:result.bytes)), page = try XCTUnwrap(document.page(at:1))
            XCTAssertEqual(page.annotations.count,6)
            XCTAssertFalse(page.annotations.contains(where:{($0.value(forAnnotationKey:.name) as? String)==ReviewFixture.ink.uuidString}))
            XCTAssertEqual(page.annotations.first?.value(forAnnotationKey:.name) as? String,ReviewFixture.otherInk.uuidString)
            let syntax = try T035PDFSyntax(result.bytes), refs = try syntax.pageReferences(), values = try syntax.annotations(page:refs[1])
            let remaining = try syntax.dictionary(values[0]); XCTAssertEqual(try syntax.array(try XCTUnwrap(remaining[Data("InkList".utf8)])).count,1)
            XCTAssertTrue(try XCTUnwrap(document.page(at:1)?.string).contains("retained page text"))
        }
    }
    nonisolated func testInkEraserRejectsNonInkWrongPageDeniedCancelAndStaleBinding() throws {
        try NativeExecutionLane.queue.sync {
            let source = ReviewFixture.pdf(), pages = [PageID(rawValue:UUID()),PageID(rawValue:UUID())], path = [PDFPoint(x:100,y:90),.init(x:100,y:110)]
            let command = ReviewCommand.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.ink],path:path,radius:1)
            for invalid in [ReviewCommand.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.text],path:path,radius:1),
                .eraseInk(pageID:pages[0],annotationIDs:[ReviewFixture.ink],path:path,radius:1),
                .eraseInk(pageID:pages[1],annotationIDs:[UUID()],path:path,radius:1)] { XCTAssertThrowsError(try Self.run(source,pages:pages,command:invalid)) }
            XCTAssertThrowsError(try Self.run(source,pages:pages,command:command,annotate:false))
            XCTAssertThrowsError(try Self.run(source,pages:pages,command:command,cancelled:true))
            XCTAssertThrowsError(try Self.run(source,pages:pages,command:command,stale:true))
            var cancelled = false, raw = Data()
            XCTAssertThrowsError(try Self.run(source,pages:pages,command:command,capture:{raw=$0;cancelled=true},check:{if cancelled {throw OperationError(code:.cancelled)}})) {
                XCTAssertEqual(($0 as? OperationError)?.code,.cancelled)
            }
            XCTAssertFalse(raw.isEmpty)
        }
    }
    nonisolated func testInkObservationBindsActualOldNewStrokeIdentityAndRejectsRetainedStrokeLoss() throws {
        try NativeExecutionLane.queue.sync {
            let source = ReviewFixture.pdf(), pages = [PageID(rawValue:UUID()),PageID(rawValue:UUID())], path = [PDFPoint(x:100,y:90),.init(x:100,y:110)]
            var raw = Data()
            _ = try Self.run(source,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.ink],path:path,radius:1),capture:{raw=$0})
            let coordinates = path.map { [NSNumber(value:$0.x),NSNumber(value:$0.y)] }, facts = try LDUPdfNativeStage.inspect(source,password:nil)
            let observation = try LDUPdfNativeStage.observeSDKInkErase(source,candidate:raw,page:1,annotationIndices:[0],path:coordinates,radius:1,safePoint:{true})
            let final = try LDUPdfNativeStage.applySDKInkErase(source,expectedFacts:facts,candidate:raw,observation:observation,page:1,annotationIndices:[0],path:coordinates,radius:1,safePoint:{true})
            try ReviewConservation.verifyInkErase(source:source,candidate:final,pageIndex:1,annotationIndices:[0],path:path,radius:1)
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKInkErase(source,expectedFacts:facts,candidate:source,observation:observation,page:1,annotationIndices:[0],path:coordinates,radius:1,safePoint:{true}))
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKInkErase(source,expectedFacts:facts,candidate:raw,observation:observation,page:1,annotationIndices:[1],path:coordinates,radius:1,safePoint:{true}))
            XCTAssertThrowsError(try LDUPdfNativeStage.applySDKInkErase(source,expectedFacts:facts,candidate:raw,observation:observation,page:1,annotationIndices:[0],path:coordinates,radius:3,safePoint:{true}))
            let damaged = try ReviewFixture.mutate(raw) { syntax,objects,_ in
                let p = try syntax.pageReferences(), a = try syntax.annotations(page:p[1]); guard case .reference(let ref)=a[0] else {throw OperationError(code:.verificationFailed)}
                var d = try syntax.dictionary(a[0]), list = try syntax.array(try XCTUnwrap(d[Data("InkList".utf8)]))
                var stroke = try syntax.array(list[0]); stroke[0] = .number("41"); list[0] = .array(stroke); d[Data("InkList".utf8)] = .array(list); objects[ref] = .dictionary(d)
            }
            add(Self.attachment(damaged,"T041-raw-retained-stroke-loss"))
            XCTAssertThrowsError(try LDUPdfNativeStage.observeSDKInkErase(source,candidate:damaged,page:1,annotationIndices:[0],path:coordinates,radius:1,safePoint:{true}))
        }
    }
    nonisolated func testThreePointLineArrowPreserveMiddleVertexAndIndependentSavedShape() throws {
        try NativeExecutionLane.queue.sync {
            let source = ReviewFixture.pdf(), pages = [PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            let points = [PDFPoint(x:40,y:80),.init(x:100,y:140),.init(x:160,y:80)]
            for kind in [ReviewShapeKind.line,.arrow] {
                let id = UUID(), result = try Self.run(source,pages:pages,command:.addShape(pageID:pages[1],annotationID:id,kind:kind,points:points,color:.init(red:1,green:0,blue:0,alpha:1),width:2))
                let syntax = try T035PDFSyntax(result.bytes), p = try syntax.pageReferences(), values = try syntax.annotations(page:p[1]), selected = try syntax.dictionary(try XCTUnwrap(values.last))
                XCTAssertEqual(selected[Data("Subtype".utf8)],.name(Data("PolyLine".utf8)))
                XCTAssertEqual(try syntax.array(try XCTUnwrap(selected[Data("Vertices".utf8)])),points.flatMap{[T035PDFValue.number(String(Int($0.x))),.number(String(Int($0.y)))]})
                let bounds = kind == .arrow ? CGRect(x:32,y:72,width:136,height:76):CGRect(x:38,y:78,width:124,height:64)
                try ReviewStageVerifier.polylineAppearance(result.bytes,page:1,id:id,bounds:bounds,points:points,color:.init(red:1,green:0,blue:0,alpha:1),width:2,arrow:kind == .arrow,safePoint:{})
                let altered = try ReviewFixture.mutate(result.bytes) { syntax,objects,_ in
                    let p = try syntax.pageReferences(), a = try syntax.annotations(page:p[1]), d = try syntax.dictionary(try XCTUnwrap(a.last)), ap = try syntax.dictionary(try XCTUnwrap(d[Data("AP".utf8)]))
                    guard case .reference(let ref)?=ap[Data("N".utf8)], case .stream(var sd,_) = try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                    let raw = Data("q 1 0 0 RG 2 w 2 2 m 122 2 l S Q\n".utf8); sd[Data("Length".utf8)] = .number(String(raw.count)); sd.removeValue(forKey:Data("Filter".utf8)); sd.removeValue(forKey:Data("DecodeParms".utf8)); objects[ref] = .stream(sd,raw)
                }
                add(Self.attachment(altered,"T041-three-point-middle-AP-loss"))
                XCTAssertThrowsError(try ReviewStageVerifier.polylineAppearance(altered,page:1,id:id,bounds:bounds,points:points,color:.init(red:1,green:0,blue:0,alpha:1),width:2,arrow:kind == .arrow,safePoint:{}))
            }
        }
    }
    nonisolated func testIndependentInkProofRejectsMetadataIDsUnusedResourcesAliasesRepliesAndAPLoss() throws {
        try NativeExecutionLane.queue.sync {
            let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],path=[PDFPoint(x:100,y:90),.init(x:100,y:110)]
            let result=try Self.run(source,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[ReviewFixture.ink],path:path,radius:1))
            func proof(_ bytes:Data)throws {try ReviewConservation.verifyInkErase(source:source,candidate:bytes,pageIndex:1,annotationIndices:[0],path:path,radius:1)}
            try proof(result.bytes)
            for mode in ["Producer","KeywordsType","ID0","ID1","unused","alias","reply","image","stroke","blankAP","blueAP"] {
                let changed=try ReviewFixture.mutate(result.bytes) { syntax,objects,trailer in
                    func key(_ text:String)->Data{Data(text.utf8)}
                    let pages=try syntax.pageReferences(),annotations=try syntax.annotations(page:pages[1])
                    func ref(_ value:T035PDFValue?)throws->T035PDFReference{guard case .reference(let r)?=value else {throw OperationError(code:.verificationFailed)};return r}
                    if mode=="Producer" || mode=="KeywordsType" {
                        let r=try ref(trailer[key("Info")]);var d=try syntax.dictionary(.reference(r));d[key(mode=="Producer" ? "Producer":"Keywords")]=mode=="Producer" ? .string(Data("producer-damaged".utf8)):.name(Data("alpha,beta".utf8));objects[r] = .dictionary(d)
                    } else if mode.hasPrefix("ID") {
                        var ids=try syntax.array(try XCTUnwrap(trailer[key("ID")]));let i=mode=="ID0" ? 0:1
                        guard case .string(var bytes)=ids[i] else {throw OperationError(code:.verificationFailed)};bytes[0]^=1;ids[i] = .string(bytes);trailer[key("ID")] = .array(ids)
                    } else if mode=="unused" {
                        var page=try syntax.dictionary(.reference(pages[1])),resources=try syntax.dictionary(try XCTUnwrap(page[key("Resources")])),font=try syntax.dictionary(try XCTUnwrap(resources[key("Font")]))
                        font.removeValue(forKey:key("Unused"));resources[key("Font")] = .dictionary(font);page[key("Resources")] = .dictionary(resources);objects[pages[1]] = .dictionary(page)
                    } else if mode=="alias" {
                        let r=try ref(syntax.root);var root=try syntax.dictionary(syntax.root),array=try syntax.array(try XCTUnwrap(root[key("T041Alias")]))
                        let clone=T035PDFReference(object:(objects.keys.map(\.object).max() ?? 0)+1,generation:0);objects[clone]=try syntax.resolve(array[1]);array[1] = .reference(clone);root[key("T041Alias")] = .array(array);objects[r] = .dictionary(root)
                    } else if mode=="reply" {
                        let r=try ref(annotations[5]);var d=try syntax.dictionary(annotations[5]);d[key("IRT")]=annotations[2];objects[r] = .dictionary(d)
                    } else if mode=="image" {
                        let page=try syntax.dictionary(.reference(pages[1])),resources=try syntax.dictionary(try XCTUnwrap(page[key("Resources")])),images=try syntax.dictionary(try XCTUnwrap(resources[key("XObject")]))
                        let r=try ref(images[key("Im")]);guard case .stream(let d,var bytes)=try syntax.object(r) else {throw OperationError(code:.verificationFailed)};bytes[0]^=1;objects[r] = .stream(d,bytes)
                    } else if mode=="stroke" {
                        let r=try ref(annotations[0]);var d=try syntax.dictionary(annotations[0]),list=try syntax.array(try XCTUnwrap(d[key("InkList")])),stroke=try syntax.array(list[0]);stroke[0] = .number("41");list[0] = .array(stroke);d[key("InkList")] = .array(list);objects[r] = .dictionary(d)
                    } else {
                        let d=try syntax.dictionary(annotations[0]),ap=try syntax.dictionary(try XCTUnwrap(d[key("AP")])),r=try ref(ap[key("N")])
                        guard case .stream(var sd,_)=try syntax.object(r) else {throw OperationError(code:.verificationFailed)}
                        let raw=Data((mode=="blankAP" ? "q Q\n":"q 0 0 1 RG 2 w 10 60 m 130 60 l S 10 100 m 130 100 l S Q\n").utf8)
                        sd[key("Length")] = .number(String(raw.count));sd.removeValue(forKey:key("Filter"));sd.removeValue(forKey:key("DecodeParms"));objects[r] = .stream(sd,raw)
                    }
                }
                add(Self.attachment(changed,"T041-retained-loss-"+mode));XCTAssertThrowsError(try proof(changed),mode)
            }
            let recompressed=try T035Fixture.recompressUntouchedStream(result.bytes)
            add(Self.attachment(recompressed,"T041-retained-recompressed"));XCTAssertThrowsError(try proof(recompressed));try proof(result.bytes)
        }
    }
    nonisolated func testActualSelectedAPRejectsForeignGraphsCycleExternalUnusedAndOvercapResources() throws {
        try NativeExecutionLane.queue.sync {
            let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID();var raw=Data()
            _ = try Self.run(source,pages:pages,command:.addComment(pageID:pages[1],annotationID:id,subtype:.note,bounds:.init(x:40,y:260,width:20,height:20),contents:"Closure",author:"Reviewer",calloutPoints:nil),capture:{raw=$0})
            let facts=try LDUPdfNativeStage.inspect(source,password:nil),bounds:[NSNumber]=[40,260,60,280]
            let observation=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id.uuidString,subtype:"Text",bounds:bounds,safePoint:{true})
            _ = try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:raw,observation:observation,page:1,annotationID:id.uuidString,subtype:"Text",bounds:bounds,safePoint:{true})
            for mode in ["Catalog","Info","Page","cycle","external","unusedImage","overcap","action","helper","wrongP"] {
                let malicious=try ReviewFixture.mutate(raw) { syntax,objects,trailer in
                    func key(_ s:String)->Data{Data(s.utf8)}
                    let pages=try syntax.pageReferences(),annotations=try syntax.annotations(page:pages[1]);guard case .reference(let selected)=try XCTUnwrap(annotations.last) else {throw OperationError(code:.verificationFailed)}
                    var a=try syntax.dictionary(.reference(selected))
                    if mode=="action" {a[key("AA")] = .dictionary([key("E"):.dictionary([key("S"):.name(key("JavaScript")),key("JS"):.string(Data("app.alert('forbidden')".utf8))])]);objects[selected] = .dictionary(a);return}
                    if mode=="helper" {a[key("Popup")]=annotations[4];objects[selected] = .dictionary(a);return}
                    if mode=="wrongP" {a[key("P")] = .reference(pages[0]);objects[selected] = .dictionary(a);return}
                    let ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]));guard case .reference(let ref)?=ap[key("N")],case .stream(var dictionary,let data)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                    if mode=="external" {dictionary[key("F")] = .string(Data("/forbidden-not-opened.pdf".utf8))}
                    else {
                        var resources=try dictionary[key("Resources")].map(syntax.dictionary) ?? [:],xobjects=try resources[key("XObject")].map(syntax.dictionary) ?? [:]
                        let dependency:T035PDFValue
                        switch mode {
                        case "Catalog":dependency=syntax.root
                        case "Info":dependency=try XCTUnwrap(trailer[key("Info")])
                        case "Page":dependency = .reference(pages[0])
                        case "cycle":dependency = .reference(ref)
                        case "overcap":dependency = .array(Array(repeating:.number("1"),count:8193))
                        default:
                            let page=try syntax.dictionary(.reference(pages[1])),r=try syntax.dictionary(try XCTUnwrap(page[key("Resources")])),images=try syntax.dictionary(try XCTUnwrap(r[key("XObject")]))
                            dependency=try XCTUnwrap(images[key("Im")])
                        }
                        xobjects[key("Unrelated")] = dependency;resources[key("XObject")] = .dictionary(xobjects);dictionary[key("Resources")] = .dictionary(resources)
                    }
                    objects[ref] = .stream(dictionary,data)
                }
                add(Self.attachment(malicious,"T041-actual-raw-closure-loss-"+mode))
                let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:malicious,page:1,annotationID:id.uuidString,subtype:"Text",bounds:bounds,safePoint:{true})
                XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:malicious,observation:observed,page:1,annotationID:id.uuidString,subtype:"Text",bounds:bounds,safePoint:{true}),mode)
            }
        }
    }
    nonisolated func testPolygonPolylineSavedAPRejectsMissingVertexAndWrongColor() throws {
        try NativeExecutionLane.queue.sync {
            let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            let points=[PDFPoint(x:40,y:80),.init(x:100,y:160),.init(x:160,y:80),.init(x:100,y:100)],color=PDFColorValue(red:1,green:0,blue:0,alpha:1),bounds=CGRect(x:38,y:78,width:124,height:84)
            for kind in [ReviewShapeKind.polygon,.polyline] {
                let id=UUID(),result=try Self.run(source,pages:pages,command:.addShape(pageID:pages[1],annotationID:id,kind:kind,points:points,color:color,width:2))
                try ReviewStageVerifier.vertexAppearance(result.bytes,page:1,id:id,bounds:bounds,points:points,color:color,width:2,closed:kind == .polygon,arrow:false,safePoint:{})
                for mode in ["vertex","color"] {
                    let changed=try ReviewFixture.mutate(result.bytes) { syntax,objects,_ in
                        func key(_ s:String)->Data{Data(s.utf8)}
                        let p=try syntax.pageReferences(),values=try syntax.annotations(page:p[1]),a=try syntax.dictionary(try XCTUnwrap(values.last)),ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                        guard case .reference(let ref)?=ap[key("N")],case .stream(var d,_)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                        let program=mode=="vertex" ? "q 1 0 0 RG 2 w 2 2 m 122 2 l S Q\n":"q 0 0 1 RG 2 w 2 2 m 62 82 l 122 2 l 62 22 l \(kind == .polygon ? "h":"") S Q\n"
                        let data=Data(program.utf8);d[key("Length")] = .number(String(data.count));d.removeValue(forKey:key("Filter"));d.removeValue(forKey:key("DecodeParms"));objects[ref] = .stream(d,data)
                    }
                    add(Self.attachment(changed,"T041-vertices-AP-only-loss-"+mode))
                    XCTAssertThrowsError(try ReviewStageVerifier.vertexAppearance(changed,page:1,id:id,bounds:bounds,points:points,color:color,width:2,closed:kind == .polygon,arrow:false,safePoint:{}))
                }
            }
        }
    }
    nonisolated func testPrimitiveShapeSavedAPRejectsWrongFamilyColorAndDisplacement() throws {
        try NativeExecutionLane.queue.sync {
            let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],points=[PDFPoint(x:40,y:80),.init(x:160,y:140)],color=PDFColorValue(red:1,green:0,blue:0,alpha:1)
            for kind in [ReviewShapeKind.line,.arrow,.rectangle,.ellipse] {
                let id=UUID(),result=try Self.run(source,pages:pages,command:.addShape(pageID:pages[1],annotationID:id,kind:kind,points:points,color:color,width:2))
                let bounds=kind == .arrow ? CGRect(x:32,y:72,width:136,height:76):CGRect(x:38,y:78,width:124,height:64)
                try ReviewStageVerifier.shapeAppearance(result.bytes,page:1,id:id,bounds:bounds,kind:kind,points:points,color:color,width:2,safePoint:{})
                let path:String
                switch kind {
                case .line:path="2 2 m 122 62 l S"
                case .arrow:path="8 8 m 128 68 l S 119.05572809 68 m 128 68 l 122.63343685 60.84458247 l S"
                case .rectangle:path="2 2 120 60 re S"
                default:path="122 32 m 122 48.56854249 95.13708499 62 62 62 c 28.86291501 62 2 48.56854249 2 32 c 2 15.43145751 28.86291501 2 62 2 c 95.13708499 2 122 15.43145751 122 32 c S"
                }
                for mode in ["family","color","placement"] {
                    let changed=try ReviewFixture.mutate(result.bytes) { syntax,objects,_ in
                        func key(_ s:String)->Data{Data(s.utf8)}
                        let p=try syntax.pageReferences(),values=try syntax.annotations(page:p[1]),a=try syntax.dictionary(try XCTUnwrap(values.last)),ap=try syntax.dictionary(try XCTUnwrap(a[key("AP")]))
                        guard case .reference(let ref)?=ap[key("N")],case .stream(var d,_)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                        let program="q \(mode=="placement" ? "1 0 0 1 12 0 cm":"") \(mode=="color" ? "0 0 1":"1 0 0") RG 2 w 1 J 1 j \(mode=="family" ? "2 2 120 60 re f":path) Q\n"
                        let data=Data(program.utf8);d[key("Length")] = .number(String(data.count));d[key("Resources")] = .dictionary([:]);d.removeValue(forKey:key("Filter"));d.removeValue(forKey:key("DecodeParms"));objects[ref] = .stream(d,data)
                    }
                    add(Self.attachment(changed,"T041-primitive-AP-only-loss-"+mode))
                    XCTAssertThrowsError(try ReviewStageVerifier.shapeAppearance(changed,page:1,id:id,bounds:bounds,kind:kind,points:points,color:color,width:2,safePoint:{}))
                }
            }
        }
    }
    nonisolated private static func redStrokePixels(_ pixels: Data) -> (inside: Int,outside: Int) {
        var inside = 0, outside = 0
        for y in 0..<256 { for x in 0..<256 {
            let offset = (y * 256 + x) * 4
            guard pixels[offset] > 180, pixels[offset+1] < 80, pixels[offset+2] < 80 else { continue }
            // The saved carrier buffer is top-row-first; PDF coordinates are y-up.
            let px = 38 + (Double(x) + 0.5) * 104 / 256, py = 98 + (Double(255 - y) + 0.5) * 44 / 256
            if px >= 37 && px <= 143 && abs(py - (100 + 0.4 * (px - 40))) < 2.5 { inside += 1 } else { outside += 1 }
        } }
        return (inside,outside)
    }
    nonisolated private static func run(_ bytes: Data, pages: [PageID], command: ReviewCommand,
        cancelled: Bool = false, annotate: Bool = true, stale: Bool = false, capture: ((Data) -> Void)? = nil,
        imported: ((Data) -> Void)? = nil,
        check: @escaping () throws -> Void = {}) throws -> AnnotationService.Product {
        let operation = OperationRequest(operationID: UUID(), sessionID: .init(rawValue: UUID()), expectedRevisionID: .init(rawValue: UUID()),
            command: .review(command: command), idempotencyKey: UUID())
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: operation.sessionID,
            revision: .init(revisionID: stale ? .init(rawValue:UUID()):operation.expectedRevisionID, contentHash: hash),
            identity: .init(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash), byteCount: Int64(bytes.count))
        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
        let inspection = FoundationStageInspection(source: source,
            permissions: .init(encrypted: false, locked: false, authenticatedRole: .none, canCopy: true, canEdit: false,
                canAnnotate: annotate, canFill: true, canSign: true, canPrint: true), securityRevision: -1,
            authoredPermissions: (facts["authoredPermissions"] as? NSNumber)?.uint32Value ?? 0,
            signatureCount: 0, certificationPermissions: [], pageCount: pages.count)
        XCTContext.runActivity(named:"T041 actual source") { $0.add(attachment(bytes,"T041-source")) }
        return try AnnotationService.mutate(bytes, operation: operation, source: source, manifest: .init(pageIDs: pages),
            inspection: inspection, captureCandidate: { raw in
                XCTContext.runActivity(named:"T041 actual raw SDK") { $0.add(attachment(raw,"T041-raw")) }; capture?(raw)
            }, captureImportedCandidate: { candidate in
                XCTContext.runActivity(named:"T041 actual imported candidate before verification") { $0.add(attachment(candidate,"T041-imported")) }
                imported?(candidate)
            }, safePoint: { if cancelled { throw OperationError(code: .cancelled) }; try check() })
    }
    nonisolated private static func attachment(_ data: Data, _ name: String) -> XCTAttachment {
        let hash = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        let a = XCTAttachment(data: data, uniformTypeIdentifier: "com.adobe.pdf"); a.name = name + "-sha256-" + hash; a.lifetime = .keepAlways; return a
    }
}
