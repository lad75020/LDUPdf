import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

enum T045CalloutLeaderRaster {
    nonisolated static func pixels(_ bytes: Data, id: UUID, sample: CGRect) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: bytes)), selected = try XCTUnwrap(document.page(at: 1))
        let annotation = try XCTUnwrap(selected.annotations.first { ($0.value(forAnnotationKey: .name) as? String) == id.uuidString })
        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
        let carrier = try LDUPdfNativeStage.reviewAppearance(bytes, expectedFacts: facts, page: 1,
            annotationID: id.uuidString, safePoint: { true })
        let provider = try XCTUnwrap(CGDataProvider(data: carrier as CFData))
        let pdf = try XCTUnwrap(CGPDFDocument(provider))
        defer { withExtendedLifetime(pdf) {} }
        let appearance = try XCTUnwrap(pdf.page(at: 1)), box = appearance.getBoxRect(.mediaBox)
        let width = Int(sample.width * 4), height = Int(sample.height * 4)
        var pixels = Data(count: width * height * 4)
        try pixels.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: 4, y: 4)
            context.translateBy(x: annotation.bounds.minX - sample.minX, y: annotation.bounds.minY - sample.minY)
            context.scaleBy(x: annotation.bounds.width / box.width, y: annotation.bounds.height / box.height)
            context.translateBy(x: -box.minX, y: -box.minY)
            context.drawPDFPage(appearance)
        }
        return pixels
    }

    nonisolated static func hasInk(_ pixels: Data) -> Bool { pixels.contains { $0 < 192 } }

    nonisolated static func hasInk(_ bytes: Data, id: UUID, near point: PDFPoint) throws -> Bool {
        try hasInk(pixels(bytes, id: id, sample: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)))
    }
}

/// Approved route, distinct from the untouched raw-SDK feasibility probe.
@MainActor final class AnnotationServiceTests: XCTestCase {
    nonisolated func testT043FinalCommentConservationRefusesUnprovedUnreachableNumericTokens() throws {
        try NativeExecutionLane.queue.sync {
            let flags = Data("F".utf8), counter = Data("PrivateCounter".utf8)
            let selected = T035PDFReference(object: 14, generation: 0)
            let unreferenced = T035PDFReference(object: 23, generation: 0)
            func original(_ token: String) throws -> Data {
                try ReviewFixture.mutate(ReviewFixture.pdf()) { _, objects, _ in
                    objects[unreferenced] = .dictionary([counter: .number(token)])
                }
            }
            func candidate(_ source: Data) throws -> Data {
                try ReviewFixture.mutate(source) { syntax, objects, _ in
                    var annotation = try syntax.dictionary(.reference(selected))
                    annotation[flags] = .number("6")
                    objects[selected] = .dictionary(annotation)
                }
            }
            let canonical = try original("7"), positive = try candidate(canonical)
            let noncanonical = try original("+0007")
            XCTAssertEqual(try T035PDFSyntax(noncanonical).object(unreferenced), .dictionary([counter: .number("+0007")]))
            XCTAssertEqual(try T035PDFSyntax(positive).object(unreferenced), .dictionary([counter: .number("7")]))
            func verify(_ source: Data, _ candidate: Data) throws {
                try ReviewStageVerifier.verifyCommentMutation(source: source, candidate: candidate,
                    selected: [selected: 4], visible: false, safePoint: {})
            }
            try verify(canonical, positive)
            XCTAssertThrowsError(try verify(noncanonical, positive)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
            }
            XCTAssertThrowsError(try verify(canonical, candidate(noncanonical))) {
                XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
            }
        }
    }

    nonisolated func testT043FinalCommentConservationRejectsRetainedNumericTokenNormalization() throws {
        // Approved scope sanity check: final retained tokens stay exact outside
        // the selected F delta. Test only; no file-handling/authority/editor change.
        // SOURCE ONLY / UNRUN. This real production verifier is already compiled
        // into LDUPdfTests and is called by CommentService before stage success.
        try NativeExecutionLane.queue.sync {
            func key(_ name: String) -> Data { Data(name.utf8) }
            let root = T035PDFReference(object: 14, generation: 0)
            let source = try ReviewFixture.mutate(ReviewFixture.pdf()) { syntax, objects, trailer in
                guard case .reference(let info)? = trailer[key("Info")] else {
                    throw OperationError(code: .verificationFailed)
                }
                var metadata = try syntax.dictionary(.reference(info))
                metadata[key("PrivateCounter")] = .number("+0007")
                var retainedPrivate = try syntax.dictionary(try XCTUnwrap(metadata[key("T041Private")]))
                retainedPrivate[key("PrivateCounter")] = .number("+0007")
                metadata[key("T041Private")] = .dictionary(retainedPrivate)
                objects[info] = .dictionary(metadata)
            }
            let original = source
            let before = try T035PDFSyntax(source), pages = try before.pageReferences()
            XCTAssertEqual(try before.annotations(page: pages[1])[4], .reference(root))
            let oldRoot = try before.dictionary(.reference(root))
            XCTAssertEqual(oldRoot[key("NM")], .string(key("thread-root")))
            XCTAssertEqual(oldRoot[key("F")], .number("4"))
            let positive = try ReviewFixture.mutate(source) { syntax, objects, _ in
                var annotation = try syntax.dictionary(.reference(root))
                annotation[key("F")] = .number("6")
                objects[root] = .dictionary(annotation)
            }
            func verify(_ candidate: Data) throws {
                try ReviewStageVerifier.verifyCommentMutation(source: source, candidate: candidate,
                    selected: [root: 4], visible: false, safePoint: {})
            }
            func counters(_ bytes: Data) throws -> [T035PDFValue] {
                let syntax = try T035PDFSyntax(bytes)
                let info = try syntax.dictionary(try XCTUnwrap(syntax.trailer[key("Info")]))
                let retainedPrivate = try syntax.dictionary(try XCTUnwrap(info[key("T041Private")]))
                return [try XCTUnwrap(info[key("PrivateCounter")]),
                        try XCTUnwrap(retainedPrivate[key("PrivateCounter")])]
            }
            XCTAssertNotEqual(positive, source, "Positive must contain the selected visibility delta")
            XCTAssertEqual(try counters(source), [.number("+0007"), .number("+0007")])
            XCTAssertEqual(try counters(positive), try counters(source))
            // Mandatory exact-retained production positive BEFORE any negative.
            // A bootstrap refusal throws here; it cannot count as a loss refusal.
            try verify(positive)
            for location in ["Info", "Info/T041Private"] {
                try XCTContext.runActivity(named: "T043-final-numeric-token/" + location) { _ in
                    let changed = try ReviewFixture.mutate(positive) { syntax, objects, trailer in
                        guard case .reference(let info)? = trailer[key("Info")] else {
                            throw OperationError(code: .verificationFailed)
                        }
                        var metadata = try syntax.dictionary(.reference(info))
                        if location == "Info" {
                            metadata[key("PrivateCounter")] = .number("7")
                        } else {
                            var retainedPrivate = try syntax.dictionary(try XCTUnwrap(metadata[key("T041Private")]))
                            retainedPrivate[key("PrivateCounter")] = .number("7")
                            metadata[key("T041Private")] = .dictionary(retainedPrivate)
                        }
                        objects[info] = .dictionary(metadata)
                    }
                    XCTAssertEqual(try counters(changed), location == "Info"
                        ? [.number("7"), .number("+0007")]
                        : [.number("+0007"), .number("7")])
                    let syntax = try T035PDFSyntax(changed)
                    XCTAssertEqual(try syntax.dictionary(.reference(root))[key("F")], .number("6"))
                    // Expected first RED: current sameNumber accepts +0007 -> 7,
                    // so this exact final-production rejection assertion fails.
                    XCTAssertThrowsError(try verify(changed), "Reject retained token normalization at " + location) {
                        XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
                    }
                    try verify(positive) // paired exact-retained control remains required
                }
            }
            XCTAssertEqual(source, original, "Owned original bytes remain unchanged")
        }
    }

    // BEGIN FamilyEllipse12 closed-profile qualification (SOURCE ONLY / UNRUN)
    nonisolated private static func ellipse12Hash(_ bytes:Data)->String {
        SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
    }
    nonisolated private static func ellipse12ID(_ raw:Data)throws->UUID {
        let s=try T035PDFSyntax(raw),p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[5])
        guard case .string(let bytes)?=a[Data("NM".utf8)],let text=String(data:bytes,encoding:.ascii),
              let id=UUID(uuidString:text),id.uuidString==text else {throw OperationError(code:.verificationFailed)}
        return id
    }
    nonisolated private static func ellipse12Run(_ pages:[PageID],id:UUID,kind:ReviewShapeKind = .ellipse,
        fault:String = "",capture:((Data)->Void)? = nil,imported:((Data)->Void)? = nil,
        author:((String?)->Void)? = nil,request:((OperationRequest,WorkerSourceDescriptor)->Void)? = nil,
        check:@escaping ()throws->Void = {})throws->AnnotationService.Product {
        let bytes=T039ReviewFixture.pdf(importFlags:1),hash=ellipse12Hash(bytes)
        let command=ReviewCommand.addShape(pageID:fault == "page" ? PageID(rawValue:UUID()):pages[1],annotationID:id,kind:kind,
            points:[.init(x:40,y:40),.init(x:140,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2)
        let op=OperationRequest(operationID:UUID(),sessionID:.init(rawValue:UUID()),expectedRevisionID:.init(rawValue:UUID()),
            command:.review(command:command),idempotencyKey:UUID())
        let bound=WorkerSourceDescriptor(operationID:op.operationID,sessionID:op.sessionID,
            revision:.init(revisionID:op.expectedRevisionID,contentHash:hash),
            identity:.init(resourceIdentifier:Data(repeating:1,count:16),contentHash:hash),byteCount:Int64(bytes.count))
        let source=WorkerSourceDescriptor(operationID:fault == "operation" ? UUID():bound.operationID,
            sessionID:fault == "session" ? .init(rawValue:UUID()):bound.sessionID,
            revision:.init(revisionID:fault == "revision" ? .init(rawValue:UUID()):bound.revision.revisionID,
                contentHash:fault == "sourceHash" ? String(repeating:"0",count:64):hash),
            identity:.init(resourceIdentifier:fault == "resource" ? Data(repeating:2,count:16):bound.identity.resourceIdentifier,contentHash:hash),
            byteCount:Int64(bytes.count))
        let facts=try LDUPdfNativeStage.inspect(bytes,password:nil)
        let inspection=FoundationStageInspection(source:fault == "resource" ? bound:source,
            permissions:.init(encrypted:false,locked:false,authenticatedRole:.none,canCopy:true,canEdit:false,
                canAnnotate:fault != "permission",canFill:true,canSign:true,canPrint:true),securityRevision:-1,
            authoredPermissions:(facts["authoredPermissions"] as? NSNumber)?.uint32Value ?? 0,
            signatureCount:fault == "signature" ? 1:0,certificationPermissions:[],pageCount:pages.count)
        request?(op,source)
        return try AnnotationService.mutate(bytes,operation:op,source:source,manifest:.init(pageIDs:pages),inspection:inspection,
            captureCandidate:capture,captureImportedCandidate:imported,captureProducerAuthor:author,safePoint:check)
    }
    nonisolated private static func ellipse12Apply(_ raw:Data,id:UUID,source:Data = FamilyEllipse12ProfileFixture.source,
        page:Int = 1,bounds:[NSNumber] = [38,38,142,82],check:@escaping ()throws->Void = {})throws->Data {
        try check()
        let facts=try LDUPdfNativeStage.inspect(source,password:nil)
        return try ReviewStageVerifier.importAdded(raw,original:source,facts:facts,page:page,index:5,id:id,subtype:"Circle",
            bounds:CGRect(x:bounds[0].doubleValue,y:bounds[1].doubleValue,
                width:bounds[2].doubleValue-bounds[0].doubleValue,height:bounds[3].doubleValue-bounds[1].doubleValue),
            capture:nil,safePoint:check)
    }
    nonisolated private static func ellipse12Mask(_ bytes:Data,id:UUID)throws {
        let red=PDFColorValue(red:1,green:0,blue:0,alpha:1)
        try ReviewStageVerifier.authoredSRGB(bytes,page:1,index:5,color:red,safePoint:{})
        try ReviewStageVerifier.shapeAppearance(bytes,page:1,id:id,bounds:CGRect(x:38,y:38,width:104,height:44),kind:.ellipse,
            points:[.init(x:40,y:40),.init(x:140,y:40),.init(x:140,y:80)],color:red,width:2,safePoint:{})
    }
    nonisolated private func ellipse12CurrentPositive(id:UUID = UUID())throws->AnnotationService.Product {
        let pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],source=T039ReviewFixture.pdf(importFlags:1)
        var raw=Data(),getter:String?,getterCaptured=false,expectedRevision:RevisionID?
        defer {
            add(Self.attachment(source,"T041-Ellipse12-current-source-before-proof"))
            if !raw.isEmpty {add(Self.attachment(raw,"T041-Ellipse12-current-raw-before-proof"))}
            let witness=XCTAttachment(string:"getterCaptured=\(getterCaptured)\nactualPublicProducerGetter=\(getter ?? "nil")\nsourceSHA=\(Self.ellipse12Hash(source))\nselectedNM=\(id.uuidString)")
            witness.name="T041-Ellipse12-independent-original-getter";witness.lifetime = .keepAlways;add(witness)
        }
        let result=try Self.ellipse12Run(pages,id:id,capture:{raw=$0},author:{getter=$0;getterCaptured=true},
            request:{op,_ in expectedRevision=op.expectedRevisionID})
        XCTAssertTrue(getterCaptured);XCTAssertEqual(getter?.utf8.map{$0},Array("Laurent Dubertrand".utf8),"actual original-object getter, never raw /T")
        XCTAssertEqual(result.affectedPageID,pages[1]);XCTAssertEqual(result.annotationID,id)
        XCTAssertEqual(result.baseRevisionID,try XCTUnwrap(expectedRevision))
        XCTAssertEqual(Self.ellipse12Hash(source),FamilyEllipse12ProfileFixture.sourceSHA)
        XCTAssertEqual(source,FamilyEllipse12ProfileFixture.source)
        XCTAssertFalse(raw.isEmpty);try Self.ellipse12Mask(result.bytes,id:id)
        try T035Conservation.verify(source:source,candidate:result.bytes,pageIndex:1,annotationIndex:5,operation:.add)
        XCTAssertEqual(try Self.sharedHeadPayload(raw),try Self.sharedHeadPayload(result.bytes))
        add(Self.attachment(source,"T041-Ellipse12-current-source"));add(Self.attachment(raw,"T041-Ellipse12-current-raw"))
        add(Self.attachment(result.bytes,"T041-Ellipse12-current-PRODUCT-RETURN"))
        return result
    }
    nonisolated private func ellipse12OwnedPositive(_ raw:Data)throws->Data {
        let source=FamilyEllipse12ProfileFixture.source,id=try Self.ellipse12ID(raw)
        let result=try Self.ellipse12Apply(raw,id:id) // actual return is mandatory before ANY hostile assertion
        try T035Conservation.verify(source:source,candidate:result,pageIndex:1,annotationIndex:5,operation:.add)
        let s=try T035PDFSyntax(result),p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[5])
        func k(_ text:String)->Data{Data(text.utf8)}
        XCTAssertNil(s.trailer[k("Info")]);XCTAssertNil(s.trailer[k("ID")]);XCTAssertEqual(items.count,6)
        XCTAssertEqual(a[k("NM")],.string(Data(id.uuidString.utf8)));XCTAssertEqual(a[k("T")],.string(k("Laurent Dubertrand")))
        XCTAssertEqual(a[k("P")],.reference(p[1]));XCTAssertNil(a[k("AAPL:AKExtras")])
        for absent in ["Type","CA","Contents","IC","Border","DA"] {XCTAssertNil(a[k(absent)],absent)}
        let payload=try Self.sharedHeadPayload(result)
        XCTAssertEqual(payload,try Self.sharedHeadPayload(raw));XCTAssertEqual(payload[1],FamilyEllipse12ProfileFixture.program)
        XCTAssertEqual(payload.map(\.count),[135,213,2612,3144])
        XCTAssertEqual(Self.ellipse12Hash(payload[0]),"464bdb129d3495d2e1677d8c3782a713e05d1eadcc207581f659a63593921c3c")
        XCTAssertEqual(Self.ellipse12Hash(payload[3]),"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e")
        let root=try s.dictionary(s.root),pagesRoot=try s.dictionary(try XCTUnwrap(root[k("Pages")]))
        XCTAssertEqual(try s.array(try XCTUnwrap(pagesRoot[k("Kids")])).count,2)
        let page=try s.dictionary(.reference(p[1]));XCTAssertEqual(page[k("Rotate")],.number("90"))
        XCTAssertEqual(page[k("CropBox")],.array([10,20,290,380].map{.number(String($0))}))
        let reply=try s.dictionary(items[3]);XCTAssertEqual(reply[k("IRT")],items[2])
        let firstAP=try s.dictionary(try XCTUnwrap(try s.dictionary(items[2])[k("AP")]))
        let secondAP=try s.dictionary(try XCTUnwrap(reply[k("AP")]))
        XCTAssertNotEqual(firstAP[k("N")],secondAP[k("N")],"equal thread streams must remain distinct")
        let r0=try s.dictionary(try XCTUnwrap(try s.dictionary(.reference(p[0]))[k("Resources")]))
        let r1=try s.dictionary(try XCTUnwrap(page[k("Resources")]))
        XCTAssertEqual(try s.dictionary(try XCTUnwrap(r0[k("Font")]))[k("F1")],try s.dictionary(try XCTUnwrap(r1[k("Font")]))[k("F1")])
        _ = try ReviewStageVerifier.savedPixels(result,page:1,id:id,safePoint:{}) // native consumer RETURN before mask
        let ap=try s.dictionary(try XCTUnwrap(a[k("AP")]))
        guard case .reference(let normal)?=ap[k("N")],case .stream(let form,_)=try s.object(normal) else {throw OperationError(code:.verificationFailed)}
        XCTAssertEqual(form[k("BBox")],.array([0,0,104,44].map{.number(String($0))}));XCTAssertNil(form[k("Matrix")])
        try Self.ellipse12Mask(result,id:id)
        add(Self.attachment(result,"T041-Ellipse12-owned-PRODUCT-CONSUMER-MASK-RETURN"))
        return result
    }
    nonisolated private func ellipse12Refused(_ changed:Data,positive:Data,label:String,bounds:[NSNumber] = [38,38,142,82])throws {
        let id=try Self.ellipse12ID(positive)
        XCTAssertNotEqual(changed,positive,label)
        guard changed != positive else {throw OperationError(code:.verificationFailed)}
        NSLog("T041-Ellipse12-control-BEGIN:%@/firstGate:observe-scoped-native-console",label)
        add(Self.attachment(changed,"T041-Ellipse12-hostile-"+label))
        XCTAssertThrowsError(try Self.ellipse12Apply(changed,id:id,bounds:bounds),label)
        NSLog("T041-Ellipse12-control-END:%@",label)
        _ = try ellipse12OwnedPositive(positive) // paired full positive AFTER the loss
    }
    nonisolated func testFamilyEllipse12OwnedCapturesAndCurrentProducerReturn() throws {
        try NativeExecutionLane.queue.sync {
            for (index,raw) in FamilyEllipse12ProfileFixture.captures.enumerated() {
                XCTAssertEqual(Self.ellipse12Hash(raw),FamilyEllipse12ProfileFixture.rawSHAs[index])
                _ = try ellipse12CurrentPositive(id:Self.ellipse12ID(raw))
                _ = try ellipse12OwnedPositive(raw)
            }
        }
    }
    nonisolated func testFamilyEllipse12ArchiveAndFramingPairedRefusals() throws {
        try NativeExecutionLane.queue.sync {
            _ = try ellipse12CurrentPositive()
            for raw in FamilyEllipse12ProfileFixture.captures {
                _ = try ellipse12OwnedPositive(raw)
                let faults:[(String,Int,Data)] = [
                    ("known-unused-wrong-multiset",77,Data([0x80,0])),("unknown-unused-primitive",77,Data([0x80,255])),
                    ("unused-wide-UID",77,Data([0x81,0,12])),("unused-int-not-UID",77,Data([0x10,12])),
                    ("unused-Bool-flip-known-witness",40,Data([8])),("real-width-as-int",49,Data([0x10,2])),
                    ("real-width-as-Bool",49,Data([9])),("real-zero-as-Bool",44,Data([8])),("UID-null-as-physical-null",45,Data([0])),("width105",83,Data([0x23,0x40,0x5a,0x40,0,0,0,0,0])),
                    ("height45",84,Data([0x23,0x40,0x46,0x80,0,0,0,0,0])),("sharedXY39",85,Data([0x23,0x40,0x43,0x80,0,0,0,0,0])),
                    ("rectangle-vector-collapse",73,Data([0xa4,74,74,76,76])),("rectangle-class-edge",78,Data([0x80,17])),
                    ("typing-nonempty",102,Data([0xa1,69])),("root-class-edge",48,Data([0x80,17])),
                    ("RTF-class-edge",96,Data([0x80,17])),("invalid-UUID",62,try FamilyEllipse12ProfileFixture.ascii(String(repeating:"Z",count:36))),
                    ("private-equals-public-NM",62,try FamilyEllipse12ProfileFixture.ascii(Self.ellipse12ID(raw).uuidString)),
                    ("private-author-only",63,try FamilyEllipse12ProfileFixture.ascii("Unknown XXXXXXXXXX")),
                    ("class-name",108,try FamilyEllipse12ProfileFixture.ascii("AKRectAnnotation")),
                    ("private-stroke-space",64,try FamilyEllipse12ProfileFixture.ascii("1.000000 0.000000 0.000000 1.000000 kCGColorSpaceGenericRGB 1.000000")),
                    ("private-stroke-color",64,try FamilyEllipse12ProfileFixture.ascii("0.000000 0.000000 1.000000 1.000000 kCGColorSpaceSRGB 1.000000")),
                    ("class-vector",109,Data([0xa6,111,110,112,113,114,92])),("empty-attrs-null",103,Data([0x80,0])),
                    ("null-row-kind",11,Data([0x80,0])),("top-root-UID",9,Data([0x80,0])),("version-kind",5,Data([9]))]
                for (label,slot,token) in faults {
                    let changed=try FamilyEllipse12ProfileFixture.slot(raw,slot,token)
                    try ellipse12Refused(changed,positive:raw,label:label)
                }
                let root=try FamilyEllipse12ProfileFixture.token(raw,12)
                let flags:[(Int,UInt8,String)] = [(0,47,"placeholder"),(1,47,"fixed-height"),(3,47,"fixed-width"),
                    (4,46,"Exif"),(5,49,"base-scale"),(7,49,"rotation"),(8,43,"version"),(9,39,"form"),
                    (12,46,"brush"),(13,39,"clipped"),(14,46,"platform"),(15,54,"fill"),(18,46,"content-type"),
                    (20,39,"shadow"),(21,47,"appearance-override"),(22,39,"dashed"),(23,54,"custom-text")]
                for (field,target,label) in flags {
                    var value=root;value[29+field]=target
                    let changed=try FamilyEllipse12ProfileFixture.slot(raw,12,value)
                    try ellipse12Refused(changed,positive:raw,label:"root-"+label)
                }
                var rtf=try FamilyEllipse12ProfileFixture.token(raw,95);rtf[rtf.count-2] ^= 1
                try ellipse12Refused(FamilyEllipse12ProfileFixture.slot(raw,95,rtf),positive:raw,label:"RTF-data-byte")
                let added=try FamilyEllipse12ProfileFixture.rootKey(raw,"unknownAction",valueSlot:45)
                try ellipse12Refused(added,positive:raw,label:"unknown-root-key")
                let extraKeys:[(String,UInt8)] = [("unknownNull",45),("cornerRadius",44),("cornerRadius",47),("cornerRadius",45)]
                for (key,target) in extraKeys {
                    let extra=try FamilyEllipse12ProfileFixture.rootKey(raw,key,valueSlot:target)
                    try ellipse12Refused(extra,positive:raw,label:"unmeasured-root-"+key)
                }
                let split=try FamilyEllipse12ProfileFixture.rebuilding(raw){tokens in
                    tokens[10][2]=20;tokens[10].append(115);tokens[73][4]=77;tokens[77]=Data([0x80,19]);tokens.append(tokens[85])
                }
                try ellipse12Refused(split,positive:raw,label:"split-equalXY-adds-semantic20-first-count-gate")
                let physicalSplit=try FamilyEllipse12ProfileFixture.rebuilding(raw){tokens in
                    tokens.append(tokens[76]);tokens[73][4]=115
                }
                try ellipse12Refused(physicalSplit,positive:raw,label:"split-physical-equalUID12-semantic19")
                for mode in ["header","offset-width","ref-width","overlap","extent","root","physical-cycle","gap","physical116"] {
                    let changed=try FamilyEllipse12ProfileFixture.physicalFault(raw,mode)
                    try ellipse12Refused(changed,positive:raw,label:"framing-"+mode)
                }
                let nonfinite=try FamilyEllipse12ProfileFixture.slot(raw,85,Data([0x23,0x7f,0xf0,0,0,0,0,0,0]))
                try ellipse12Refused(nonfinite,positive:raw,label:"nonfinite-real-reader")
                let uuidToken=try FamilyEllipse12ProfileFixture.token(raw,62)
                let privateUUID=try XCTUnwrap(String(data:Data(uuidToken.dropFirst(3)),encoding:.ascii))
                let lower=try FamilyEllipse12ProfileFixture.slot(raw,62,FamilyEllipse12ProfileFixture.ascii(privateUUID.lowercased()))
                try ellipse12Refused(lower,positive:raw,label:"noncanonical-lowercase-private-UUID")
                let encodings:[(Int,String,String)] = [(62,privateUUID,"private-UUID"),(63,"Laurent Dubertrand","author")]
                for (slot,text,label) in encodings {
                    let utf16=Data([0x6f,0x10,UInt8(text.utf16.count)])+Data(try XCTUnwrap(text.data(using:.utf16BigEndian)))
                    let changed=try FamilyEllipse12ProfileFixture.slot(raw,slot,utf16)
                    try ellipse12Refused(changed,positive:raw,label:"equal-string-unmeasured-UTF16-encoding-"+label)
                }
                var wrongRTFKind=try FamilyEllipse12ProfileFixture.token(raw,95);wrongRTFKind[0]=0x5f
                try ellipse12Refused(FamilyEllipse12ProfileFixture.slot(raw,95,wrongRTFKind),positive:raw,label:"RTF-string-not-DATA")
                let deep=try FamilyEllipse12ProfileFixture.rebuilding(raw){tokens in
                    tokens[12][54]=115
                    for index in 115..<133 {tokens.append(Data([0xa1,UInt8(index+1)]))}
                    tokens.append(Data([8]))
                }
                try ellipse12Refused(deep,positive:raw,label:"physical-depth-reader-budget")
                let extraSemantic=try FamilyEllipse12ProfileFixture.rebuilding(raw){tokens in tokens[10][2]=20;tokens[10].append(11)}
                try ellipse12Refused(extraSemantic,positive:raw,label:"extra-semantic-null")
                let overSlots=try FamilyEllipse12ProfileFixture.rebuilding(raw){tokens in tokens.append(contentsOf:Array(repeating:Data([9]),count:398))}
                try ellipse12Refused(overSlots,positive:raw,label:"physical513-reader-budget")
                let oversized=try Native40GateFixture.replacingArchive(raw,with:Data(repeating:0,count:65537))
                try ellipse12Refused(oversized,positive:raw,label:"decoded-reader-budget")
                let overBase64=try Native40GateFixture.replacingArchive(raw,with:Data(repeating:0,count:67501))
                try ellipse12Refused(overBase64,positive:raw,label:"base64-reader-budget")
                let overContainer=try FamilyEllipse12ProfileFixture.rebuilding(raw){tokens in
                    tokens[10]=Data([0xaf,0x10,129])+Data(repeating:11,count:129)
                }
                try ellipse12Refused(overContainer,positive:raw,label:"container129-reader-budget")
                let overWork=try FamilyEllipse12ProfileFixture.rebuilding(raw){tokens in
                    tokens[12][54]=115
                    tokens.append(Data([0xaf,0x10,128])+Data((0..<128).map{UInt8(116+($0%32))}))
                    for _ in 0..<32 {tokens.append(Data([0xaf,0x10,128])+Data(repeating:45,count:128))}
                }
                try ellipse12Refused(overWork,positive:raw,label:"work4096-reader-budget")
                // Unused77==800c is the POSITIVE, never a negative/no-op.
                XCTAssertEqual(try FamilyEllipse12ProfileFixture.token(raw,77),Data([0x80,12]))
                let fresh=try FamilyEllipse12ProfileFixture.slot(raw,62,FamilyEllipse12ProfileFixture.ascii(UUID().uuidString))
                _ = try ellipse12OwnedPositive(fresh)
            }
        }
    }
    nonisolated func testFamilyEllipse12PublicAPICCAndBindingPairedRefusals() throws {
        try NativeExecutionLane.queue.sync {
            _ = try ellipse12CurrentPositive()
            var actualGetter:String?
            _ = try Self.ellipse12Run([PageID(rawValue:UUID()),PageID(rawValue:UUID())],id:UUID(),author:{actualGetter=$0})
            let heldBeforeCandidateComparison=try XCTUnwrap(actualGetter)
            XCTAssertEqual(Array(heldBeforeCandidateComparison.utf8),Array("Laurent Dubertrand".utf8))
            for raw in FamilyEllipse12ProfileFixture.captures {
                _ = try ellipse12OwnedPositive(raw)
                let fields:[(String,String,String)] = [("/C [ 1 0 0 ]","/C [ 0 0 1 ]","C"),
                    ("[ 38 38 142 82 ]","[ 39 38 143 82 ]","Rect"),("/RD [ 2 2 2 2 ]","/RD [ 1 2 2 2 ]","RD"),
                    ("/W 2","/W 3","W"),("/F 4","/F 0","F"),("/T (Laurent Dubertrand)","/T (Unknown XXXXXXXXXX)","T")]
                for (old,new,label) in fields {
                    let duplicate=try FamilyEllipse12ProfileFixture.literal(raw,old:old,new:new,occurrence:1)
                    try ellipse12Refused(duplicate,positive:raw,label:"duplicate-only-"+label)
                    let coherent=try FamilyEllipse12ProfileFixture.literal(raw,old:old,new:new)
                    // Rect retains the unchanged independent requested bounds:
                    // its first refusal is the binding gate, not a claimed
                    // private-geometry or mask refusal.
                    try ellipse12Refused(coherent,positive:raw,label:"coherent-"+label)
                }
                let coherentAuthor=try FamilyEllipse12ProfileFixture.literal(raw,old:"Laurent Dubertrand",new:"Unknown XXXXXXXXXX")
                let allAuthor=try FamilyEllipse12ProfileFixture.slot(coherentAuthor,63,FamilyEllipse12ProfileFixture.ascii("Unknown XXXXXXXXXX"))
                XCTAssertEqual(heldBeforeCandidateComparison,"Laurent Dubertrand")
                try ellipse12Refused(allAuthor,positive:raw,label:"all-candidate-authors-changed-independent-getter-fixed")
                XCTAssertEqual(heldBeforeCandidateComparison,actualGetter)
                let nm=try Self.ellipse12ID(raw).uuidString,otherNM=UUID().uuidString
                let duplicateNM=try FamilyEllipse12ProfileFixture.literal(raw,old:nm,new:otherNM,occurrence:1)
                try ellipse12Refused(duplicateNM,positive:raw,label:"duplicate-only-NM")
                let coherentNM=try FamilyEllipse12ProfileFixture.literal(raw,old:nm,new:otherNM)
                try ellipse12Refused(coherentNM,positive:raw,label:"coherent-NM-independent-selected-binding")
                for mode in ["real-W","real-Rect","null-W","unknown-null-wrapper","unknown-null-duplicate","noncanonical-base64"] {
                    let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                        func k(_ text:String)->Data{Data(text.utf8)}
                        let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                        guard case .reference(let ref)=items[5] else {throw OperationError(code:.verificationFailed)}
                        var a=try s.dictionary(items[5]),extras=try s.dictionary(try XCTUnwrap(a[k("AAPL:AKExtras")]))
                        var duplicate=try s.dictionary(try XCTUnwrap(extras[k("AAPL:AKPDFAnnotationDictionary")]))
                        switch mode {
                        case "real-W","null-W":
                            let border=T035PDFValue.dictionary([k("W"):mode == "real-W" ? .number("2.0"):.null])
                            a[k("BS")] = border;duplicate[k("BS")] = border
                        case "real-Rect":
                            let rect=T035PDFValue.array(["38.0","38","142","82"].map{.number($0)})
                            a[k("Rect")] = rect;duplicate[k("Rect")] = rect
                        case "unknown-null-wrapper":extras[k("Unknown")] = .null
                        case "unknown-null-duplicate":duplicate[k("Unknown")] = .null
                        default:
                            guard case .string(var data)?=extras[k("AAPL:AKAnnotationObject")] else {throw OperationError(code:.verificationFailed)}
                            data.append(61);extras[k("AAPL:AKAnnotationObject")] = .string(data)
                        }
                        extras[k("AAPL:AKPDFAnnotationDictionary")] = .dictionary(duplicate)
                        a[k("AAPL:AKExtras")] = .dictionary(extras);objects[ref] = .dictionary(a)
                    }
                    try ellipse12Refused(changed,positive:raw,label:mode)
                }
                for field in ["/Type null","/P null","/CA null","/Contents null","/DA null","/IC [1 0 0]","/Border []","/Unknown null"] {
                    let changed=try TextBoxSquareProfileFixture.field(raw,field)
                    try ellipse12Refused(changed,positive:raw,label:"selected-field-"+field)
                }
                for (label,encoded,decoded) in FamilyEllipse12ProfileFixture.programFaults {
                    let changed=try FamilyEllipse12ProfileFixture.replacingStream(raw,icc:false,encoded:encoded)
                    let payload=try Self.sharedHeadPayload(changed)
                    XCTAssertEqual(payload[0],encoded);XCTAssertEqual(payload[1],decoded)
                    try ellipse12Refused(changed,positive:raw,label:"AP-"+label+"-encodedBytes-\(encoded.count)")
                }
                let payload=try Self.sharedHeadPayload(raw)
                var apHeader=payload[0];apHeader[1]=0x9c
                let reheaderAP=try FamilyEllipse12ProfileFixture.replacingStream(raw,icc:false,encoded:apHeader)
                XCTAssertEqual(try Self.sharedHeadPayload(reheaderAP)[1],payload[1])
                try ellipse12Refused(reheaderAP,positive:raw,label:"AP-valid-sameExtent-sameDecoded-encoded-pin")
                var headerOnly=payload[2];headerOnly[1]=0x9c
                let reheader=try FamilyEllipse12ProfileFixture.replacingStream(raw,icc:true,encoded:headerOnly)
                XCTAssertEqual(try Self.sharedHeadPayload(reheader)[3],payload[3]);XCTAssertNotEqual(headerOnly,payload[2])
                try ellipse12Refused(reheader,positive:raw,label:"ICC-valid-sameExtent-sameDecoded-zlib-header")
                let recompressed=try FamilyEllipse12ProfileFixture.replacingStream(raw,icc:true,encoded:FamilyEllipse12ProfileFixture.recompressedICC)
                XCTAssertEqual(try Self.sharedHeadPayload(recompressed)[3],payload[3])
                try ellipse12Refused(recompressed,positive:raw,label:"ICC-valid-recompression-encodedLength-first-gate")
                let payloadLoss=try FamilyEllipse12ProfileFixture.replacingStream(raw,icc:true,encoded:SharedStartHead21Fixture.sameExtentICCLoss)
                XCTAssertEqual(try Self.sharedHeadPayload(payloadLoss)[3].count,3144)
                try ellipse12Refused(payloadLoss,positive:raw,label:"ICC-sameExtent-actual-payload-loss")
                let headerLoss=try FamilyEllipse12ProfileFixture.replacingStream(raw,icc:true,encoded:FamilyEllipse12ProfileFixture.wrongICCHeader)
                let headerPayload=try Self.sharedHeadPayload(headerLoss)
                XCTAssertEqual(headerPayload[2].count,2612);XCTAssertEqual(headerPayload[3].count,3144)
                XCTAssertNotEqual(headerPayload[3],payload[3])
                try ellipse12Refused(headerLoss,positive:raw,label:"ICC-sameExtent-actual-version-header-loss")
                for mode in ["genericRGB","N","Alternate","unusedGS","unusedFont","Matrix","BBox","sourceFontAlias"] {
                    let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                        func k(_ text:String)->Data{Data(text.utf8)}
                        let p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[5]),ap=try s.dictionary(try XCTUnwrap(a[k("AP")]))
                        guard case .reference(let normal)?=ap[k("N")],case .stream(var form,let encoded)=try s.object(normal) else {throw OperationError(code:.verificationFailed)}
                        var resources=try s.dictionary(try XCTUnwrap(form[k("Resources")])),spaces=try s.dictionary(try XCTUnwrap(resources[k("ColorSpace")]))
                        let cs=try s.array(try XCTUnwrap(spaces[k("CS1")]))
                        guard case .reference(let ref)=cs[1],case .stream(var icc,let iccBytes)=try s.object(ref) else {throw OperationError(code:.verificationFailed)}
                        switch mode {
                        case "genericRGB":
                            let old=try Self.circlePayload(TextBoxSquareProfileFixture.square)
                            XCTAssertEqual(Self.ellipse12Hash(old[3]),"49429d4dd70f439f6fa47a298e5ffbd280375d2cbd18708b1e05a34aafe5d219")
                            XCTAssertEqual(Self.ellipse12Hash(old[2]),"7fd64677d155cb862b70494659ea48d752c149e82aedb01f5b4913ac5d37b312")
                            icc[k("Length")] = .number(String(old[2].count));objects[ref] = .stream(icc,old[2])
                        case "N":icc[k("N")] = .number("1");objects[ref] = .stream(icc,iccBytes)
                        case "Alternate":icc[k("Alternate")] = .name(k("DeviceGray"));objects[ref] = .stream(icc,iccBytes)
                        case "unusedGS":resources[k("ExtGState")] = .dictionary([k("GS1"):.dictionary([k("CA"):.number("1")])])
                        case "unusedFont":resources[k("Font")] = .dictionary([k("Unrelated"):.reference(p[0])])
                        case "Matrix":form[k("Matrix")] = .array([1,0,0,1,1,0].map{.number(String($0))})
                        case "BBox":form[k("BBox")] = .array([0,0,103,44].map{.number(String($0))})
                        default:
                            let pd=try s.dictionary(.reference(p[0])),pr=try s.dictionary(try XCTUnwrap(pd[k("Resources")])),fonts=try s.dictionary(try XCTUnwrap(pr[k("Font")]))
                            spaces[k("CS1")] = .array([.name(k("ICCBased")),try XCTUnwrap(fonts[k("F1")])]);resources[k("ColorSpace")] = .dictionary(spaces)
                        }
                        form[k("Resources")] = .dictionary(resources);objects[normal] = .stream(form,encoded)
                    }
                    try ellipse12Refused(changed,positive:raw,label:mode)
                }
                let id=try Self.ellipse12ID(raw)
                let wrongID=UUID()
                XCTAssertThrowsError(try Self.ellipse12Apply(raw,id:wrongID))
                _ = try ellipse12OwnedPositive(raw)
                XCTAssertThrowsError(try Self.ellipse12Apply(raw,id:id,page:0))
                _ = try ellipse12OwnedPositive(raw)
                XCTAssertThrowsError(try Self.ellipse12Apply(raw,id:id,source:TextBoxSquareProfileFixture.squareSource))
                _ = try ellipse12OwnedPositive(raw)
                let facts=try LDUPdfNativeStage.inspect(FamilyEllipse12ProfileFixture.source,password:nil),bounds:[NSNumber]=[38,38,142,82]
                let observed=try LDUPdfNativeStage.observeSDKReview(FamilyEllipse12ProfileFixture.source,candidate:raw,page:1,annotationID:id.uuidString,subtype:"Circle",bounds:bounds,safePoint:{true})
                let swapped=try FamilyEllipse12ProfileFixture.slot(raw,62,FamilyEllipse12ProfileFixture.ascii(UUID().uuidString))
                XCTAssertNotEqual(swapped,raw);guard swapped != raw else {throw OperationError(code:.verificationFailed)}
                _ = try ellipse12OwnedPositive(swapped) // independently admissible; old observation must STILL refuse it
                XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(FamilyEllipse12ProfileFixture.source,expectedFacts:facts,candidate:swapped,
                    observation:observed,page:1,annotationID:id.uuidString,subtype:"Circle",bounds:bounds,safePoint:{true}))
                _ = try ellipse12OwnedPositive(raw)
            }
        }
    }
    nonisolated func testFamilyEllipse12SavedCarrierMaskAndConservationControls() throws {
        try NativeExecutionLane.queue.sync {
            _ = try ellipse12CurrentPositive()
            for raw in FamilyEllipse12ProfileFixture.captures {
                let good=try ellipse12OwnedPositive(raw),id=try Self.ellipse12ID(raw)
                let maskFaults:[(String,String)] = [("blank",""),("blue","102 22 m 102 33.04569 79.6142 42 52 42 c 24.38576 42 2 33.04569 2 22 c 2 10.95431 24.38576 2 52 2 c 79.6142 2 102 10.95431 102 22 c h S"),
                    ("rectangle","2 2 100 40 re S"),("displaced","12 2 90 40 re S"),("fill","2 2 100 40 re f")]
                for (label,path) in maskFaults {
                    let changed=try Self.inkAP(good,index:5){form,resources,program in
                        resources=[:];form.removeValue(forKey:Data("Matrix".utf8))
                        program=Data(("q \(label == "blue" ? "0 0 1":"1 0 0") RG 2 w "+path+" Q").utf8)
                    }
                    XCTAssertNotEqual(changed,good)
                    guard changed != good else {throw OperationError(code:.verificationFailed)}
                    _ = try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{}) // real carrier/native consumer RETURN first
                    XCTAssertThrowsError(try ReviewStageVerifier.shapeAppearance(changed,page:1,id:id,bounds:CGRect(x:38,y:38,width:104,height:44),kind:.ellipse,
                        points:[.init(x:40,y:40),.init(x:140,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{}),label)
                    try Self.ellipse12Mask(good,id:id)
                }
                for mode in ["reply","collapse-equal-AP","split-font","unsupported-author","InfoID","Info","raw-stream"] {
                    let changed=try ReviewFixture.mutate(good){s,objects,trailer in
                        func k(_ text:String)->Data{Data(text.utf8)}
                        let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                        if mode == "InfoID" {trailer[k("ID")] = .array([.string(Data(repeating:1,count:16)),.string(Data(repeating:1,count:16))]);return}
                        if mode == "Info" {
                            let next=T035PDFReference(object:(objects.keys.map(\.object).max() ?? 0)+1,generation:0)
                            objects[next] = .dictionary([k("Producer"):.string(k("Unselected addition"))]);trailer[k("Info")] = .reference(next);return
                        }
                        if mode == "raw-stream" {
                            let pd=try s.dictionary(.reference(p[0]))
                            guard case .reference(let ref)?=pd[k("Contents")],case .stream(let dict,var bytes)=try s.object(ref),!bytes.isEmpty else {throw OperationError(code:.verificationFailed)}
                            bytes[bytes.count-1] ^= 1;objects[ref] = .stream(dict,bytes);return
                        }
                        if mode == "split-font" {
                            let next=T035PDFReference(object:(objects.keys.map(\.object).max() ?? 0)+1,generation:0)
                            var page=try s.dictionary(.reference(p[1])),resources=try s.dictionary(try XCTUnwrap(page[k("Resources")])),fonts=try s.dictionary(try XCTUnwrap(resources[k("Font")]))
                            objects[next] = try s.resolve(try XCTUnwrap(fonts[k("F1")]));fonts[k("F1")] = .reference(next)
                            resources[k("Font")] = .dictionary(fonts);page[k("Resources")] = .dictionary(resources);objects[p[1]] = .dictionary(page);return
                        }
                        let index=mode == "unsupported-author" ? 4:3
                        guard case .reference(let ref)=items[index] else {throw OperationError(code:.verificationFailed)}
                        var a=try s.dictionary(items[index])
                        if mode == "reply" {a[k("IRT")] = items[0]}
                        else if mode == "unsupported-author" {a[k("T")] = .string(k("Changed"))}
                        else {a[k("AP")] = try s.dictionary(items[2])[k("AP")]}
                        objects[ref] = .dictionary(a)
                    }
                    XCTAssertNotEqual(changed,good)
                    guard changed != good else {throw OperationError(code:.verificationFailed)}
                    XCTAssertThrowsError(try T035Conservation.verify(source:FamilyEllipse12ProfileFixture.source,candidate:changed,pageIndex:1,annotationIndex:5,operation:.add),mode)
                    _ = try ellipse12OwnedPositive(raw)
                }
                // The richer Square20 positive and its pre-existing Info/ID /
                // alias negatives are protected separately, not borrowed here.
            }
        }
    }
    nonisolated func testFamilyEllipse12RuntimeBindingPermissionSignatureAndCancel() throws {
        try NativeExecutionLane.queue.sync {
            _ = try ellipse12CurrentPositive()
            let pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            for fault in ["operation","session","revision","sourceHash","resource","page","permission","signature"] {
                XCTAssertThrowsError(try Self.ellipse12Run(pages,id:UUID(),fault:fault),fault)
                _ = try ellipse12CurrentPositive()
            }
            var captured=false
            XCTAssertThrowsError(try Self.ellipse12Run(pages,id:UUID(),capture:{_ in captured=true},check:{if captured {throw OperationError(code:.cancelled)}}))
            XCTAssertTrue(captured,"cancel AFTER real SDK capture; no Product may return")
            _ = try ellipse12CurrentPositive()
            var afterCapture=false
            XCTAssertThrowsError(try Self.ellipse12Run(pages,id:UUID(),capture:{_ in afterCapture=true},check:{if afterCapture {throw OperationError(code:.revisionConflict)}}))
            XCTAssertTrue(afterCapture,"stale revision safe point AFTER actual capture; no Product")
            _ = try ellipse12CurrentPositive()
            // Existing deadline value composed with the existing safe point;
            // this is not signed-worker timer/drain execution evidence.
            var deadline=FoundationOperationDeadline(token:UUID(),kind:.standard,now:0)
            let originalTicket=deadline.ticket
            XCTAssertFalse(deadline.ownsExpiration(originalTicket,now:deadline.deadline-1))
            var reachedDeadline=false
            XCTAssertThrowsError(try Self.ellipse12Run(pages,id:UUID(),capture:{_ in reachedDeadline=true},check:{
                if reachedDeadline && deadline.ownsExpiration(originalTicket,now:deadline.deadline) {throw OperationError(code:.resourceLimit)}
            }))
            XCTAssertTrue(reachedDeadline)
            deadline.cancel(now:1)
            XCTAssertFalse(deadline.ownsExpiration(originalTicket,now:UInt64.max),"pre-cancel ticket is stale")
            let cancelTicket=deadline.ticket;deadline.finish()
            XCTAssertFalse(deadline.ownsExpiration(cancelTicket,now:UInt64.max),"terminal ticket cannot terminate another operation")
            _ = try ellipse12CurrentPositive()
            let good=try ellipse12CurrentPositive(),id=good.annotationID
            let wrongExpected=PDFAnnotation(bounds:CGRect(x:38,y:38,width:104,height:44),forType:.circle,withProperties:nil)
            wrongExpected.color=NSColor(srgbRed:1,green:0,blue:0,alpha:1);let border=PDFBorder();border.lineWidth=2;wrongExpected.border=border
            wrongExpected.userName="Wrong producer getter" // hostile EXPECTED object only; never assigned to create a positive
            XCTAssertTrue(wrongExpected.setValue(id.uuidString,forAnnotationKey:.name));wrongExpected.shouldPrint=true;wrongExpected.shouldDisplay=true
            XCTAssertThrowsError(try ReviewAssetService.verifySaved(good.bytes,pageIndex:1,index:5,expected:wrongExpected,annotationID:id,safePoint:{}))
            try Self.ellipse12Mask(good.bytes,id:id)
            _ = try ellipse12CurrentPositive()
        }
    }
    // END FamilyEllipse12 closed-profile qualification

    // BEGIN FamilyRectangle11 closed-profile qualification (SOURCE ONLY / UNRUN)
    nonisolated private static func rectangle11Hash(_ bytes:Data)->String {
        SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
    }
    nonisolated private static func rectangle11ID(_ raw:Data)throws->UUID {
        let s=try T035PDFSyntax(raw),p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[5])
        guard case .string(let bytes)?=a[Data("NM".utf8)],let text=String(data:bytes,encoding:.ascii),
              let id=UUID(uuidString:text),id.uuidString==text else {throw OperationError(code:.verificationFailed)}
        return id
    }
    nonisolated private static func rectangle11Run(_ pages:[PageID],id:UUID,kind:ReviewShapeKind = .rectangle,
        fault:String = "",capture:((Data)->Void)? = nil,imported:((Data)->Void)? = nil,
        author:((String?)->Void)? = nil,request:((OperationRequest,WorkerSourceDescriptor)->Void)? = nil,
        check:@escaping ()throws->Void = {})throws->AnnotationService.Product {
        let bytes=T039ReviewFixture.pdf(importFlags:1),hash=rectangle11Hash(bytes)
        let command=ReviewCommand.addShape(pageID:fault == "page" ? PageID(rawValue:UUID()):pages[1],annotationID:id,kind:kind,
            points:[.init(x:40,y:40),.init(x:140,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2)
        let op=OperationRequest(operationID:UUID(),sessionID:.init(rawValue:UUID()),expectedRevisionID:.init(rawValue:UUID()),
            command:.review(command:command),idempotencyKey:UUID())
        let bound=WorkerSourceDescriptor(operationID:op.operationID,sessionID:op.sessionID,
            revision:.init(revisionID:op.expectedRevisionID,contentHash:hash),
            identity:.init(resourceIdentifier:Data(repeating:1,count:16),contentHash:hash),byteCount:Int64(bytes.count))
        let source=WorkerSourceDescriptor(operationID:fault == "operation" ? UUID():bound.operationID,
            sessionID:fault == "session" ? .init(rawValue:UUID()):bound.sessionID,
            revision:.init(revisionID:fault == "revision" ? .init(rawValue:UUID()):bound.revision.revisionID,
                contentHash:fault == "sourceHash" ? String(repeating:"0",count:64):hash),
            identity:.init(resourceIdentifier:fault == "resource" ? Data(repeating:2,count:16):bound.identity.resourceIdentifier,contentHash:hash),
            byteCount:Int64(bytes.count))
        let facts=try LDUPdfNativeStage.inspect(bytes,password:nil)
        let inspection=FoundationStageInspection(source:fault == "resource" ? bound:source,
            permissions:.init(encrypted:false,locked:false,authenticatedRole:.none,canCopy:true,canEdit:false,
                canAnnotate:fault != "permission",canFill:true,canSign:true,canPrint:true),securityRevision:-1,
            authoredPermissions:(facts["authoredPermissions"] as? NSNumber)?.uint32Value ?? 0,
            signatureCount:fault == "signature" ? 1:0,certificationPermissions:[],pageCount:pages.count)
        request?(op,source)
        return try AnnotationService.mutate(bytes,operation:op,source:source,manifest:.init(pageIDs:pages),inspection:inspection,
            captureCandidate:capture,captureImportedCandidate:imported,captureProducerAuthor:author,safePoint:check)
    }
    nonisolated private static func rectangle11Apply(_ raw:Data,id:UUID,source:Data = FamilyRectangle11ProfileFixture.source,
        page:Int = 1,bounds:[NSNumber] = [38,38,142,82],check:@escaping ()throws->Void = {})throws->Data {
        try check()
        let facts=try LDUPdfNativeStage.inspect(source,password:nil)
        return try ReviewStageVerifier.importAdded(raw,original:source,facts:facts,page:page,index:5,id:id,subtype:"Square",
            bounds:CGRect(x:bounds[0].doubleValue,y:bounds[1].doubleValue,
                width:bounds[2].doubleValue-bounds[0].doubleValue,height:bounds[3].doubleValue-bounds[1].doubleValue),
            capture:nil,safePoint:check)
    }
    nonisolated private static func rectangle11Mask(_ bytes:Data,id:UUID)throws {
        let red=PDFColorValue(red:1,green:0,blue:0,alpha:1)
        try ReviewStageVerifier.authoredSRGB(bytes,page:1,index:5,color:red,safePoint:{})
        try ReviewStageVerifier.shapeAppearance(bytes,page:1,id:id,bounds:CGRect(x:38,y:38,width:104,height:44),kind:.rectangle,
            points:[.init(x:40,y:40),.init(x:140,y:40),.init(x:140,y:80)],color:red,width:2,safePoint:{})
    }
    nonisolated private func rectangle11CurrentPositive(id:UUID = UUID())throws->AnnotationService.Product {
        let pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],source=T039ReviewFixture.pdf(importFlags:1)
        var raw=Data(),getter:String?,getterCaptured=false,expectedRevision:RevisionID?
        defer {
            add(Self.attachment(source,"T041-Rectangle11-current-source-before-proof"))
            if !raw.isEmpty {add(Self.attachment(raw,"T041-Rectangle11-current-raw-before-proof"))}
            let witness=XCTAttachment(string:"getterCaptured=\(getterCaptured)\nactualPublicProducerGetter=\(getter ?? "nil")\nsourceSHA=\(Self.rectangle11Hash(source))\nselectedNM=\(id.uuidString)")
            witness.name="T041-Rectangle11-independent-original-getter";witness.lifetime = .keepAlways;add(witness)
        }
        let result=try Self.rectangle11Run(pages,id:id,capture:{raw=$0},author:{getter=$0;getterCaptured=true},
            request:{op,_ in expectedRevision=op.expectedRevisionID})
        XCTAssertTrue(getterCaptured);XCTAssertEqual(getter?.utf8.map{$0},Array("Laurent Dubertrand".utf8),"actual original-object getter, never raw /T")
        XCTAssertEqual(result.affectedPageID,pages[1]);XCTAssertEqual(result.annotationID,id)
        XCTAssertEqual(result.baseRevisionID,try XCTUnwrap(expectedRevision))
        XCTAssertEqual(Self.rectangle11Hash(source),FamilyRectangle11ProfileFixture.sourceSHA)
        XCTAssertEqual(source,FamilyRectangle11ProfileFixture.source)
        XCTAssertFalse(raw.isEmpty);try Self.rectangle11Mask(result.bytes,id:id)
        try T035Conservation.verify(source:source,candidate:result.bytes,pageIndex:1,annotationIndex:5,operation:.add)
        XCTAssertEqual(try Self.sharedHeadPayload(raw),try Self.sharedHeadPayload(result.bytes))
        add(Self.attachment(source,"T041-Rectangle11-current-source"));add(Self.attachment(raw,"T041-Rectangle11-current-raw"))
        add(Self.attachment(result.bytes,"T041-Rectangle11-current-PRODUCT-RETURN"))
        return result
    }
    nonisolated private func rectangle11OwnedPositive(_ raw:Data)throws->Data {
        let source=FamilyRectangle11ProfileFixture.source,id=try Self.rectangle11ID(raw)
        let result=try Self.rectangle11Apply(raw,id:id) // actual return is mandatory before ANY hostile assertion
        try T035Conservation.verify(source:source,candidate:result,pageIndex:1,annotationIndex:5,operation:.add)
        let s=try T035PDFSyntax(result),p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[5])
        func k(_ text:String)->Data{Data(text.utf8)}
        XCTAssertNil(s.trailer[k("Info")]);XCTAssertNil(s.trailer[k("ID")]);XCTAssertEqual(items.count,6)
        XCTAssertEqual(a[k("NM")],.string(Data(id.uuidString.utf8)));XCTAssertEqual(a[k("T")],.string(k("Laurent Dubertrand")))
        XCTAssertEqual(a[k("P")],.reference(p[1]));XCTAssertNil(a[k("AAPL:AKExtras")])
        for absent in ["Type","CA","Contents","IC","Border","DA"] {XCTAssertNil(a[k(absent)],absent)}
        let payload=try Self.sharedHeadPayload(result)
        XCTAssertEqual(payload,try Self.sharedHeadPayload(raw));XCTAssertEqual(payload[1],FamilyRectangle11ProfileFixture.program)
        XCTAssertEqual(payload.map(\.count),[75,87,2612,3144])
        XCTAssertEqual(Self.rectangle11Hash(payload[0]),"a7669da22b8370783ae38dea398b28de70b975dfd3b072e3892256b405f95590")
        XCTAssertEqual(Self.rectangle11Hash(payload[3]),"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e")
        let root=try s.dictionary(s.root),pagesRoot=try s.dictionary(try XCTUnwrap(root[k("Pages")]))
        XCTAssertEqual(try s.array(try XCTUnwrap(pagesRoot[k("Kids")])).count,2)
        let page=try s.dictionary(.reference(p[1]));XCTAssertEqual(page[k("Rotate")],.number("90"))
        XCTAssertEqual(page[k("CropBox")],.array([10,20,290,380].map{.number(String($0))}))
        let reply=try s.dictionary(items[3]);XCTAssertEqual(reply[k("IRT")],items[2])
        let firstAP=try s.dictionary(try XCTUnwrap(try s.dictionary(items[2])[k("AP")]))
        let secondAP=try s.dictionary(try XCTUnwrap(reply[k("AP")]))
        XCTAssertNotEqual(firstAP[k("N")],secondAP[k("N")],"equal thread streams must remain distinct")
        let r0=try s.dictionary(try XCTUnwrap(try s.dictionary(.reference(p[0]))[k("Resources")]))
        let r1=try s.dictionary(try XCTUnwrap(page[k("Resources")]))
        XCTAssertEqual(try s.dictionary(try XCTUnwrap(r0[k("Font")]))[k("F1")],try s.dictionary(try XCTUnwrap(r1[k("Font")]))[k("F1")])
        try Self.rectangle11Mask(result,id:id)
        add(Self.attachment(result,"T041-Rectangle11-owned-PRODUCT-CONSUMER-MASK-RETURN"))
        return result
    }
    nonisolated private func rectangle11Refused(_ changed:Data,positive:Data,label:String,bounds:[NSNumber] = [38,38,142,82])throws {
        let id=try Self.rectangle11ID(positive)
        XCTAssertNotEqual(changed,positive,label)
        guard changed != positive else {throw OperationError(code:.verificationFailed)}
        NSLog("T041-Rectangle11-control-BEGIN:%@/firstGate:observe-scoped-native-console",label)
        add(Self.attachment(changed,"T041-Rectangle11-hostile-"+label))
        XCTAssertThrowsError(try Self.rectangle11Apply(changed,id:id,bounds:bounds),label)
        NSLog("T041-Rectangle11-control-END:%@",label)
        _ = try rectangle11OwnedPositive(positive) // paired full positive AFTER the loss
    }
    nonisolated func testFamilyRectangle11OwnedCapturesAndCurrentProducerReturn() throws {
        try NativeExecutionLane.queue.sync {
            for (index,raw) in FamilyRectangle11ProfileFixture.captures.enumerated() {
                XCTAssertEqual(Self.rectangle11Hash(raw),FamilyRectangle11ProfileFixture.rawSHAs[index])
                _ = try rectangle11CurrentPositive(id:Self.rectangle11ID(raw))
                _ = try rectangle11OwnedPositive(raw)
            }
        }
    }
    nonisolated func testFamilyRectangle11ArchiveAndFramingPairedRefusals() throws {
        try NativeExecutionLane.queue.sync {
            _ = try rectangle11CurrentPositive()
            for raw in FamilyRectangle11ProfileFixture.captures {
                _ = try rectangle11OwnedPositive(raw)
                let faults:[(String,Int,Data)] = [
                    ("known-unused-wrong-multiset",78,Data([0x80,0])),("unknown-unused-primitive",78,Data([0x80,255])),
                    ("unused-wide-UID",78,Data([0x81,0,12])),("unused-int-not-UID",78,Data([0x10,12])),
                    ("unused-Bool-flip-known-witness",41,Data([8])),("real-width-as-int",50,Data([0x10,2])),
                    ("real-width-as-Bool",50,Data([9])),("width105",84,Data([0x23,0x40,0x5a,0x40,0,0,0,0,0])),
                    ("height45",85,Data([0x23,0x40,0x46,0x80,0,0,0,0,0])),("sharedXY39",86,Data([0x23,0x40,0x43,0x80,0,0,0,0,0])),
                    ("rectangle-vector-collapse",74,Data([0xa4,75,75,77,77])),("rectangle-class-edge",79,Data([0x80,17])),
                    ("typing-nonempty",103,Data([0xa1,70])),("root-class-edge",49,Data([0x80,17])),
                    ("RTF-class-edge",97,Data([0x80,17])),("invalid-UUID",63,try FamilyRectangle11ProfileFixture.ascii(String(repeating:"Z",count:36))),
                    ("private-equals-public-NM",63,try FamilyRectangle11ProfileFixture.ascii(Self.rectangle11ID(raw).uuidString)),
                    ("private-author-only",64,try FamilyRectangle11ProfileFixture.ascii("Unknown XXXXXXXXXX")),
                    ("class-name",109,try FamilyRectangle11ProfileFixture.ascii("AKOvalAnnotation")),
                    ("class-vector",110,Data([0xa6,112,111,113,114,115,93])),("empty-attrs-null",104,Data([0x80,0])),
                    ("null-row-kind",11,Data([0x80,0])),("top-root-UID",9,Data([0x80,0])),("version-kind",5,Data([9]))]
                for (label,slot,token) in faults {
                    let changed=try FamilyRectangle11ProfileFixture.slot(raw,slot,token)
                    try rectangle11Refused(changed,positive:raw,label:label)
                }
                let root=try FamilyRectangle11ProfileFixture.token(raw,12)
                let flags:[(Int,UInt8,String)] = [(0,48,"placeholder"),(1,48,"fixed-height"),(3,48,"fixed-width"),
                    (4,47,"Exif"),(5,50,"base-scale"),(7,50,"rotation"),(8,44,"version"),(9,40,"form"),
                    (12,47,"brush"),(13,40,"clipped"),(14,47,"platform"),(15,55,"fill"),(18,47,"content-type"),
                    (20,40,"shadow"),(21,48,"appearance-override"),(22,40,"dashed"),(23,55,"custom-text"),(25,50,"radius")]
                for (field,target,label) in flags {
                    var value=root;value[30+field]=target
                    let changed=try FamilyRectangle11ProfileFixture.slot(raw,12,value)
                    try rectangle11Refused(changed,positive:raw,label:"root-"+label)
                }
                var rtf=try FamilyRectangle11ProfileFixture.token(raw,96);rtf[rtf.count-2] ^= 1
                try rectangle11Refused(FamilyRectangle11ProfileFixture.slot(raw,96,rtf),positive:raw,label:"RTF-data-byte")
                let added=try FamilyRectangle11ProfileFixture.rootKey(raw,"unknownAction",valueSlot:46)
                try rectangle11Refused(added,positive:raw,label:"unknown-root-key")
                let split=try FamilyRectangle11ProfileFixture.rebuilding(raw){tokens in
                    tokens[10][2]=20;tokens[10].append(116);tokens[74][4]=78;tokens[78]=Data([0x80,19]);tokens.append(tokens[86])
                }
                try rectangle11Refused(split,positive:raw,label:"split-equalXY-adds-semantic20-first-count-gate")
                let physicalSplit=try FamilyRectangle11ProfileFixture.rebuilding(raw){tokens in
                    tokens.append(tokens[77]);tokens[74][4]=116
                }
                try rectangle11Refused(physicalSplit,positive:raw,label:"split-physical-equalUID12-semantic19")
                for mode in ["header","offset-width","ref-width","overlap","extent","root","physical-cycle","gap","physical117"] {
                    let changed=try CircleProfileFixture.physicalFault(raw,mode)
                    try rectangle11Refused(changed,positive:raw,label:"framing-"+mode)
                }
                let nonfinite=try FamilyRectangle11ProfileFixture.slot(raw,86,Data([0x23,0x7f,0xf0,0,0,0,0,0,0]))
                try rectangle11Refused(nonfinite,positive:raw,label:"nonfinite-real-reader")
                let uuidToken=try FamilyRectangle11ProfileFixture.token(raw,63)
                let privateUUID=try XCTUnwrap(String(data:Data(uuidToken.dropFirst(3)),encoding:.ascii))
                let lower=try FamilyRectangle11ProfileFixture.slot(raw,63,FamilyRectangle11ProfileFixture.ascii(privateUUID.lowercased()))
                try rectangle11Refused(lower,positive:raw,label:"noncanonical-lowercase-private-UUID")
                for (slot,text,label) in [(63,privateUUID,"private-UUID"),(64,"Laurent Dubertrand","author")] {
                    let utf16=Data([0x6f,0x10,UInt8(text.utf16.count)])+Data(try XCTUnwrap(text.data(using:.utf16BigEndian)))
                    let changed=try FamilyRectangle11ProfileFixture.slot(raw,slot,utf16)
                    try rectangle11Refused(changed,positive:raw,label:"equal-string-unmeasured-UTF16-encoding-"+label)
                }
                var wrongRTFKind=try FamilyRectangle11ProfileFixture.token(raw,96);wrongRTFKind[0]=0x5f
                try rectangle11Refused(FamilyRectangle11ProfileFixture.slot(raw,96,wrongRTFKind),positive:raw,label:"RTF-string-not-DATA")
                let deep=try FamilyRectangle11ProfileFixture.rebuilding(raw){tokens in
                    tokens[12][56]=116
                    for index in 116..<134 {tokens.append(Data([0xa1,UInt8(index+1)]))}
                    tokens.append(Data([8]))
                }
                try rectangle11Refused(deep,positive:raw,label:"physical-depth-reader-budget")
                let extraSemantic=try FamilyRectangle11ProfileFixture.rebuilding(raw){tokens in tokens[10][2]=20;tokens[10].append(11)}
                try rectangle11Refused(extraSemantic,positive:raw,label:"extra-semantic-null")
                let overSlots=try FamilyRectangle11ProfileFixture.rebuilding(raw){tokens in tokens.append(contentsOf:Array(repeating:Data([9]),count:397))}
                try rectangle11Refused(overSlots,positive:raw,label:"physical513-reader-budget")
                let oversized=try Native40GateFixture.replacingArchive(raw,with:Data(repeating:0,count:65537))
                try rectangle11Refused(oversized,positive:raw,label:"decoded-reader-budget")
                let overBase64=try Native40GateFixture.replacingArchive(raw,with:Data(repeating:0,count:67501))
                try rectangle11Refused(overBase64,positive:raw,label:"base64-reader-budget")
                let overContainer=try FamilyRectangle11ProfileFixture.rebuilding(raw){tokens in
                    tokens[10]=Data([0xaf,0x10,129])+Data(repeating:11,count:129)
                }
                try rectangle11Refused(overContainer,positive:raw,label:"container129-reader-budget")
                let overWork=try FamilyRectangle11ProfileFixture.rebuilding(raw){tokens in
                    tokens[12][56]=116
                    tokens.append(Data([0xaf,0x10,128])+Data((0..<128).map{UInt8(117+($0%32))}))
                    for _ in 0..<32 {tokens.append(Data([0xaf,0x10,128])+Data(repeating:46,count:128))}
                }
                try rectangle11Refused(overWork,positive:raw,label:"work4096-reader-budget")
                // Unused78==800c is the POSITIVE, never a negative/no-op.
                XCTAssertEqual(try FamilyRectangle11ProfileFixture.token(raw,78),Data([0x80,12]))
                let fresh=try FamilyRectangle11ProfileFixture.slot(raw,63,FamilyRectangle11ProfileFixture.ascii(UUID().uuidString))
                _ = try rectangle11OwnedPositive(fresh)
            }
        }
    }
    nonisolated func testFamilyRectangle11PublicAPICCAndBindingPairedRefusals() throws {
        try NativeExecutionLane.queue.sync {
            _ = try rectangle11CurrentPositive()
            for raw in FamilyRectangle11ProfileFixture.captures {
                _ = try rectangle11OwnedPositive(raw)
                let fields:[(String,String,String)] = [("/C [ 1 0 0 ]","/C [ 0 0 1 ]","C"),
                    ("[ 38 38 142 82 ]","[ 39 38 143 82 ]","Rect"),("/RD [ 2 2 2 2 ]","/RD [ 1 2 2 2 ]","RD"),
                    ("/W 2","/W 3","W"),("/F 4","/F 0","F"),("/T (Laurent Dubertrand)","/T (Unknown XXXXXXXXXX)","T")]
                for (old,new,label) in fields {
                    let duplicate=try FamilyRectangle11ProfileFixture.literal(raw,old:old,new:new,occurrence:1)
                    try rectangle11Refused(duplicate,positive:raw,label:"duplicate-only-"+label)
                    let coherent=try FamilyRectangle11ProfileFixture.literal(raw,old:old,new:new)
                    // Rect retains the unchanged independent requested bounds:
                    // its first refusal is the binding gate, not a claimed
                    // private-geometry or mask refusal.
                    try rectangle11Refused(coherent,positive:raw,label:"coherent-"+label)
                }
                let coherentAuthor=try FamilyRectangle11ProfileFixture.literal(raw,old:"Laurent Dubertrand",new:"Unknown XXXXXXXXXX")
                let allAuthor=try FamilyRectangle11ProfileFixture.slot(coherentAuthor,64,FamilyRectangle11ProfileFixture.ascii("Unknown XXXXXXXXXX"))
                try rectangle11Refused(allAuthor,positive:raw,label:"all-candidate-authors-changed-independent-getter-fixed")
                let nm=try Self.rectangle11ID(raw).uuidString,otherNM=UUID().uuidString
                let duplicateNM=try FamilyRectangle11ProfileFixture.literal(raw,old:nm,new:otherNM,occurrence:1)
                try rectangle11Refused(duplicateNM,positive:raw,label:"duplicate-only-NM")
                let coherentNM=try FamilyRectangle11ProfileFixture.literal(raw,old:nm,new:otherNM)
                try rectangle11Refused(coherentNM,positive:raw,label:"coherent-NM-independent-selected-binding")
                for mode in ["real-W","real-Rect","null-W","unknown-null-wrapper","unknown-null-duplicate","noncanonical-base64"] {
                    let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                        func k(_ text:String)->Data{Data(text.utf8)}
                        let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                        guard case .reference(let ref)=items[5] else {throw OperationError(code:.verificationFailed)}
                        var a=try s.dictionary(items[5]),extras=try s.dictionary(try XCTUnwrap(a[k("AAPL:AKExtras")]))
                        var duplicate=try s.dictionary(try XCTUnwrap(extras[k("AAPL:AKPDFAnnotationDictionary")]))
                        switch mode {
                        case "real-W","null-W":
                            let border=T035PDFValue.dictionary([k("W"):mode == "real-W" ? .number("2.0"):.null])
                            a[k("BS")] = border;duplicate[k("BS")] = border
                        case "real-Rect":
                            let rect=T035PDFValue.array(["38.0","38","142","82"].map{.number($0)})
                            a[k("Rect")] = rect;duplicate[k("Rect")] = rect
                        case "unknown-null-wrapper":extras[k("Unknown")] = .null
                        case "unknown-null-duplicate":duplicate[k("Unknown")] = .null
                        default:
                            guard case .string(var data)?=extras[k("AAPL:AKAnnotationObject")] else {throw OperationError(code:.verificationFailed)}
                            data.append(61);extras[k("AAPL:AKAnnotationObject")] = .string(data)
                        }
                        extras[k("AAPL:AKPDFAnnotationDictionary")] = .dictionary(duplicate)
                        a[k("AAPL:AKExtras")] = .dictionary(extras);objects[ref] = .dictionary(a)
                    }
                    try rectangle11Refused(changed,positive:raw,label:mode)
                }
                for field in ["/Type null","/P null","/CA null","/Contents null","/DA null","/IC [1 0 0]","/Border []","/Unknown null"] {
                    let changed=try TextBoxSquareProfileFixture.field(raw,field)
                    try rectangle11Refused(changed,positive:raw,label:"selected-field-"+field)
                }
                for (label,encoded,decoded) in FamilyRectangle11ProfileFixture.programFaults {
                    let changed=try FamilyRectangle11ProfileFixture.replacingStream(raw,icc:false,encoded:encoded)
                    let payload=try Self.sharedHeadPayload(changed)
                    XCTAssertEqual(payload[0],encoded);XCTAssertEqual(payload[1],decoded)
                    try rectangle11Refused(changed,positive:raw,label:"AP-"+label+"-encodedBytes-\(encoded.count)")
                }
                let payload=try Self.sharedHeadPayload(raw)
                var headerOnly=payload[2];headerOnly[1]=0x9c
                let reheader=try FamilyRectangle11ProfileFixture.replacingStream(raw,icc:true,encoded:headerOnly)
                XCTAssertEqual(try Self.sharedHeadPayload(reheader)[3],payload[3]);XCTAssertNotEqual(headerOnly,payload[2])
                try rectangle11Refused(reheader,positive:raw,label:"ICC-valid-sameExtent-sameDecoded-zlib-header")
                let recompressed=try FamilyRectangle11ProfileFixture.replacingStream(raw,icc:true,encoded:FamilyRectangle11ProfileFixture.recompressedICC)
                XCTAssertEqual(try Self.sharedHeadPayload(recompressed)[3],payload[3])
                try rectangle11Refused(recompressed,positive:raw,label:"ICC-valid-recompression-encodedLength-first-gate")
                let payloadLoss=try FamilyRectangle11ProfileFixture.replacingStream(raw,icc:true,encoded:SharedStartHead21Fixture.sameExtentICCLoss)
                XCTAssertEqual(try Self.sharedHeadPayload(payloadLoss)[3].count,3144)
                try rectangle11Refused(payloadLoss,positive:raw,label:"ICC-sameExtent-actual-payload-loss")
                let headerLoss=try FamilyRectangle11ProfileFixture.replacingStream(raw,icc:true,encoded:FamilyRectangle11ProfileFixture.wrongICCHeader)
                let headerPayload=try Self.sharedHeadPayload(headerLoss)
                XCTAssertEqual(headerPayload[2].count,2612);XCTAssertEqual(headerPayload[3].count,3144)
                XCTAssertNotEqual(headerPayload[3],payload[3])
                try rectangle11Refused(headerLoss,positive:raw,label:"ICC-sameExtent-actual-version-header-loss")
                for mode in ["genericRGB","N","Alternate","unusedGS","unusedFont","Matrix","BBox","sourceFontAlias"] {
                    let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                        func k(_ text:String)->Data{Data(text.utf8)}
                        let p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[5]),ap=try s.dictionary(try XCTUnwrap(a[k("AP")]))
                        guard case .reference(let normal)?=ap[k("N")],case .stream(var form,let encoded)=try s.object(normal) else {throw OperationError(code:.verificationFailed)}
                        var resources=try s.dictionary(try XCTUnwrap(form[k("Resources")])),spaces=try s.dictionary(try XCTUnwrap(resources[k("ColorSpace")]))
                        let cs=try s.array(try XCTUnwrap(spaces[k("CS1")]))
                        guard case .reference(let ref)=cs[1],case .stream(var icc,let iccBytes)=try s.object(ref) else {throw OperationError(code:.verificationFailed)}
                        switch mode {
                        case "genericRGB":
                            let old=try Self.circlePayload(TextBoxSquareProfileFixture.square)
                            XCTAssertEqual(Self.rectangle11Hash(old[3]),"49429d4dd70f439f6fa47a298e5ffbd280375d2cbd18708b1e05a34aafe5d219")
                            XCTAssertEqual(Self.rectangle11Hash(old[2]),"7fd64677d155cb862b70494659ea48d752c149e82aedb01f5b4913ac5d37b312")
                            icc[k("Length")] = .number(String(old[2].count));objects[ref] = .stream(icc,old[2])
                        case "N":icc[k("N")] = .number("1");objects[ref] = .stream(icc,iccBytes)
                        case "Alternate":icc[k("Alternate")] = .name(k("DeviceGray"));objects[ref] = .stream(icc,iccBytes)
                        case "unusedGS":resources[k("ExtGState")] = .dictionary([k("GS1"):.dictionary([k("CA"):.number("1")])])
                        case "unusedFont":resources[k("Font")] = .dictionary([k("Unrelated"):.reference(p[0])])
                        case "Matrix":form[k("Matrix")] = .array([1,0,0,1,1,0].map{.number(String($0))})
                        case "BBox":form[k("BBox")] = .array([0,0,103,44].map{.number(String($0))})
                        default:
                            let pd=try s.dictionary(.reference(p[0])),pr=try s.dictionary(try XCTUnwrap(pd[k("Resources")])),fonts=try s.dictionary(try XCTUnwrap(pr[k("Font")]))
                            spaces[k("CS1")] = .array([.name(k("ICCBased")),try XCTUnwrap(fonts[k("F1")])]);resources[k("ColorSpace")] = .dictionary(spaces)
                        }
                        form[k("Resources")] = .dictionary(resources);objects[normal] = .stream(form,encoded)
                    }
                    try rectangle11Refused(changed,positive:raw,label:mode)
                }
                let id=try Self.rectangle11ID(raw)
                let wrongID=UUID()
                XCTAssertThrowsError(try Self.rectangle11Apply(raw,id:wrongID))
                _ = try rectangle11OwnedPositive(raw)
                XCTAssertThrowsError(try Self.rectangle11Apply(raw,id:id,page:0))
                _ = try rectangle11OwnedPositive(raw)
                XCTAssertThrowsError(try Self.rectangle11Apply(raw,id:id,source:TextBoxSquareProfileFixture.squareSource))
                _ = try rectangle11OwnedPositive(raw)
                let facts=try LDUPdfNativeStage.inspect(FamilyRectangle11ProfileFixture.source,password:nil),bounds:[NSNumber]=[38,38,142,82]
                let observed=try LDUPdfNativeStage.observeSDKReview(FamilyRectangle11ProfileFixture.source,candidate:raw,page:1,annotationID:id.uuidString,subtype:"Square",bounds:bounds,safePoint:{true})
                let swapped=try FamilyRectangle11ProfileFixture.slot(raw,63,FamilyRectangle11ProfileFixture.ascii(UUID().uuidString))
                _ = try rectangle11OwnedPositive(swapped) // independently admissible; old observation must STILL refuse it
                XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(FamilyRectangle11ProfileFixture.source,expectedFacts:facts,candidate:swapped,
                    observation:observed,page:1,annotationID:id.uuidString,subtype:"Square",bounds:bounds,safePoint:{true}))
                _ = try rectangle11OwnedPositive(raw)
            }
        }
    }
    nonisolated func testFamilyRectangle11SavedCarrierMaskAndConservationControls() throws {
        try NativeExecutionLane.queue.sync {
            _ = try rectangle11CurrentPositive()
            for raw in FamilyRectangle11ProfileFixture.captures {
                let good=try rectangle11OwnedPositive(raw),id=try Self.rectangle11ID(raw)
                for (label,path) in [("blank",""),("blue","2 2 100 40 re S"),("displaced","12 2 90 40 re S"),("fill","2 2 100 40 re f")] {
                    let changed=try Self.inkAP(good,index:5){form,resources,program in
                        resources=[:];form.removeValue(forKey:Data("Matrix".utf8))
                        program=Data(("q \(label == "blue" ? "0 0 1":"1 0 0") RG 2 w "+path+" Q").utf8)
                    }
                    XCTAssertNotEqual(changed,good)
                    _ = try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{}) // real carrier/native consumer RETURN first
                    XCTAssertThrowsError(try ReviewStageVerifier.shapeAppearance(changed,page:1,id:id,bounds:CGRect(x:38,y:38,width:104,height:44),kind:.rectangle,
                        points:[.init(x:40,y:40),.init(x:140,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{}),label)
                    try Self.rectangle11Mask(good,id:id)
                }
                for mode in ["reply","collapse-equal-AP","split-font","unsupported-author","InfoID"] {
                    let changed=try ReviewFixture.mutate(good){s,objects,trailer in
                        func k(_ text:String)->Data{Data(text.utf8)}
                        let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                        if mode == "InfoID" {trailer[k("ID")] = .array([.string(Data(repeating:1,count:16)),.string(Data(repeating:1,count:16))]);return}
                        if mode == "split-font" {
                            let next=T035PDFReference(object:(objects.keys.map(\.object).max() ?? 0)+1,generation:0)
                            var page=try s.dictionary(.reference(p[1])),resources=try s.dictionary(try XCTUnwrap(page[k("Resources")])),fonts=try s.dictionary(try XCTUnwrap(resources[k("Font")]))
                            objects[next] = try s.resolve(try XCTUnwrap(fonts[k("F1")]));fonts[k("F1")] = .reference(next)
                            resources[k("Font")] = .dictionary(fonts);page[k("Resources")] = .dictionary(resources);objects[p[1]] = .dictionary(page);return
                        }
                        let index=mode == "unsupported-author" ? 4:3
                        guard case .reference(let ref)=items[index] else {throw OperationError(code:.verificationFailed)}
                        var a=try s.dictionary(items[index])
                        if mode == "reply" {a[k("IRT")] = items[0]}
                        else if mode == "unsupported-author" {a[k("T")] = .string(k("Changed"))}
                        else {a[k("AP")] = try s.dictionary(items[2])[k("AP")]}
                        objects[ref] = .dictionary(a)
                    }
                    XCTAssertNotEqual(changed,good)
                    XCTAssertThrowsError(try T035Conservation.verify(source:FamilyRectangle11ProfileFixture.source,candidate:changed,pageIndex:1,annotationIndex:5,operation:.add),mode)
                    _ = try rectangle11OwnedPositive(raw)
                }
                // The richer Square20 positive and its pre-existing Info/ID /
                // alias negatives are protected separately, not borrowed here.
            }
        }
    }
    nonisolated func testFamilyRectangle11RuntimeBindingPermissionSignatureAndCancel() throws {
        try NativeExecutionLane.queue.sync {
            _ = try rectangle11CurrentPositive()
            let pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            for fault in ["operation","session","revision","sourceHash","resource","page","permission","signature"] {
                XCTAssertThrowsError(try Self.rectangle11Run(pages,id:UUID(),fault:fault),fault)
                _ = try rectangle11CurrentPositive()
            }
            var captured=false
            XCTAssertThrowsError(try Self.rectangle11Run(pages,id:UUID(),capture:{_ in captured=true},check:{if captured {throw OperationError(code:.cancelled)}}))
            XCTAssertTrue(captured,"cancel AFTER real SDK capture; no Product may return")
            _ = try rectangle11CurrentPositive()
            let good=try rectangle11CurrentPositive(),id=good.annotationID
            let wrongExpected=PDFAnnotation(bounds:CGRect(x:38,y:38,width:104,height:44),forType:.square,withProperties:nil)
            wrongExpected.color=NSColor(srgbRed:1,green:0,blue:0,alpha:1);let border=PDFBorder();border.lineWidth=2;wrongExpected.border=border
            wrongExpected.userName="Wrong producer getter" // hostile EXPECTED object only; never assigned to create a positive
            XCTAssertTrue(wrongExpected.setValue(id.uuidString,forAnnotationKey:.name));wrongExpected.shouldPrint=true;wrongExpected.shouldDisplay=true
            XCTAssertThrowsError(try ReviewAssetService.verifySaved(good.bytes,pageIndex:1,index:5,expected:wrongExpected,annotationID:id,safePoint:{}))
            try Self.rectangle11Mask(good.bytes,id:id)
            _ = try rectangle11CurrentPositive()
        }
    }
    /// Execution-only: PASS asserts four independent attempts/raw captures and
    /// complete receipts, NEVER four accepted families. Existing allFamily
    /// selector is unchanged and still throws at the next genuine refusal.
    nonisolated func testFamilyShape11Through14ExecutionOnlyCaptureAccounting() throws {
        try NativeExecutionLane.queue.sync {
            let source=T039ReviewFixture.pdf(importFlags:1),sourceSHA=Self.rectangle11Hash(source)
            let pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())]
            var attempted=0,captured=0,receipts=0
            let cases:[(Int,ReviewShapeKind)] = [(11,.rectangle),(12,.ellipse),(13,.polygon),(14,.polyline)]
            for (command,kind) in cases {
                attempted+=1;let id=UUID();var raw=Data(),getter:String?,getterCaptured=false,imported=false,returned=false
                var receipt:[String:String] = ["status":"EXECUTION-ONLY-NOT-FEATURE-ACCEPTANCE","command":String(command),"kind":String(describing:kind),
                    "id":id.uuidString,"sourceSHA":sourceSHA,"sourceBytes":String(source.count),"pageIndex":"1","pointRequest":"40,40;140,40;140,80","styleRequest":"sRGB(1,0,0,1),width2",
                    "firstError":"none","stageReturn":"UNREACHED","nativeFirstGate":"scoped T041-selected-proof-gate console; no guessed mapping"]
                NSLog("T041-family-execution-BEGIN:command%d/id:%@",command,id.uuidString)
                let traces=ReviewStageVerifier.recordedTracesForQualification {
                    do {
                        let result=try Self.rectangle11Run(pages,id:id,kind:kind,capture:{raw=$0},imported:{_ in imported=true},
                            author:{getter=$0;getterCaptured=true},request:{op,descriptor in
                                receipt["operationID"]=op.operationID.uuidString;receipt["sessionID"]=String(describing:op.sessionID)
                                receipt["revisionID"]=String(describing:op.expectedRevisionID);receipt["resourceIdentityHex"]=descriptor.identity.resourceIdentifier.map{String(format:"%02x",$0)}.joined()
                            })
                        returned=true;receipt["stageReturn"]="PRODUCT RETURN";receipt["affectedPageID"]=String(describing:result.affectedPageID)
                        receipt["productSHA"]=Self.rectangle11Hash(result.bytes);add(Self.attachment(result.bytes,"T041-family-execution-product-\(command)"))
                    } catch {receipt["firstError"]=String(reflecting:error);receipt["errorCode"]=String((error as NSError).code)}
                }
                receipt["swiftGates"]=traces.map(\.rawValue).joined(separator:",")
                receipt["getterCaptured"]=String(getterCaptured);receipt["actualProducerGetter"]=getter ?? "nil"
                receipt["importedCaptured"]=String(imported);receipt["returned"]=String(returned)
                if !raw.isEmpty {
                    captured+=1;receipt["rawSHA"]=Self.rectangle11Hash(raw);receipt["rawBytes"]=String(raw.count)
                    add(Self.attachment(raw,"T041-family-execution-raw-before-proof-\(command)"))
                    do {
                        let s=try T035PDFSyntax(raw),p=try s.pageReferences(),items=try s.annotations(page:p[1]),a=try s.dictionary(items[5])
                        receipt["actualPublicFlags"]=String(reflecting:a[Data("F".utf8)])
                        receipt["actualPublicT"]=String(reflecting:a[Data("T".utf8)])
                        receipt["actualPublicNM"]=String(reflecting:a[Data("NM".utf8)])
                    } catch {receipt["rawObservationError"]=String(reflecting:error)}
                } else {receipt["rawCapture"]="UNREACHED"}
                let json=try JSONSerialization.data(withJSONObject:receipt,options:[.sortedKeys,.prettyPrinted])
                let attachment=XCTAttachment(data:json,uniformTypeIdentifier:"public.json");attachment.name="T041-family-execution-accounting-\(command)";attachment.lifetime = .keepAlways;add(attachment)
                add(Self.attachment(source,"T041-family-execution-source-\(command)"));receipts+=1
                NSLog("T041-family-execution-END:command%d/id:%@/productReturn:%d",command,id.uuidString,returned ? 1:0)
            }
            XCTAssertEqual(attempted,4);XCTAssertEqual(captured,4);XCTAssertEqual(receipts,4)
        }
    }
    // END FamilyRectangle11 closed-profile qualification

    // Shared-start HEAD21 is command10's genuine headed capture. Each negative is
    // constructed before XCTAssertThrowsError; native first-gate evidence is
    // deliberately left to the stable parent lane, never inferred here.
    nonisolated private static func sharedHeadApply(_ bytes:Data,bounds:[NSNumber] = [32,32,148,88])throws->Data {
        let source=SharedStartHead21Fixture.source,id=SharedStartHead21Fixture.identity
        let facts=try LDUPdfNativeStage.inspect(source,password:nil)
        let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:bytes,page:1,annotationID:id,
            subtype:"Line",bounds:bounds,safePoint:{true})
        return try LDUPdfNativeStage.applySDKReview(source,expectedFacts:facts,candidate:bytes,observation:observed,
            page:1,annotationID:id,subtype:"Line",bounds:bounds,safePoint:{true})
    }
    nonisolated private static func sharedHeadPayload(_ bytes:Data)throws->[Data] {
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
    nonisolated private static func sharedHeadLiteral(_ bytes:Data)throws {
        guard try sharedHeadPayload(bytes)[1]==SharedStartHead21Fixture.program else {throw OperationError(code:.fidelityRequiresReview)}
    }
    nonisolated private static func sharedHeadShape(_ bytes:Data)throws {
        let id=try XCTUnwrap(UUID(uuidString:SharedStartHead21Fixture.identity))
        try ReviewStageVerifier.shapeAppearance(bytes,page:1,id:id,bounds:CGRect(x:32,y:32,width:116,height:56),
            kind:.arrow,points:[.init(x:40,y:40),.init(x:140,y:80)],
            color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{})
    }
    nonisolated private func sharedHeadPositive()throws->Data {
        func h(_ d:Data)->String {SHA256.hash(data:d).map{String(format:"%02x",$0)}.joined()}
        func k(_ s:String)->Data {Data(s.utf8)}
        let source=SharedStartHead21Fixture.source,raw=SharedStartHead21Fixture.raw
        XCTAssertEqual(source.count,3116);XCTAssertEqual(raw.count,9376)
        XCTAssertEqual(h(source),"405a3adab428e5e5810a7ec105cb7a47148ce35b830d9103a85e0bbc098a92e7")
        XCTAssertEqual(h(raw),"6103311bdd885ee696e1057e0049c1258bad6524850df31e3f845c9e9bd71ad9")
        let original=try T035PDFSyntax(source),capture=try T035PDFSyntax(raw)
        let originalPages=try original.pageReferences(),capturePages=try capture.pageReferences()
        XCTAssertEqual(try original.annotations(page:originalPages[1]).count,5)
        let capturedItems=try capture.annotations(page:capturePages[1]);XCTAssertEqual(capturedItems.count,6)
        XCTAssertEqual(capturedItems[5],.reference(.init(object:13,generation:0)))
        XCTAssertNil(original.trailer[k("Info")]);XCTAssertNil(original.trailer[k("ID")])
        XCTAssertNotNil(capture.trailer[k("Info")]);XCTAssertNotNil(capture.trailer[k("ID")])
        let archive=try Native40GateFixture.archive(raw)
        XCTAssertEqual(archive.count,1789);XCTAssertEqual(h(archive),"787ebdf52bec6b93d76601d797752836c26c1eb6e4f3419f5df4e89b8fbc19b1")
        XCTAssertEqual(try SharedStartHead21Fixture.token(raw,75),Data([0xa2,76,76]))
        XCTAssertEqual(try SharedStartHead21Fixture.token(raw,76),Data([0x80,8]))
        XCTAssertEqual(try SharedStartHead21Fixture.token(raw,77),Data([0x80,8])) // unused distinct slot
        let rootToken=try SharedStartHead21Fixture.token(raw,12)
        XCTAssertEqual(rootToken[42],49);XCTAssertEqual(rootToken[39],49)
        XCTAssertEqual(try SharedStartHead21Fixture.token(raw,45),Data([0x10,0]))
        XCTAssertEqual(try SharedStartHead21Fixture.token(raw,49),Data([0x10,2]))
        let result=try Self.sharedHeadApply(raw) // initial positive MUST return before paired faults
        try T035Conservation.verify(source:source,candidate:result,pageIndex:1,annotationIndex:5,operation:.add)
        let id=try XCTUnwrap(UUID(uuidString:SharedStartHead21Fixture.identity))
        try ReviewStageVerifier.storedSelection(result,page:1,index:5,id:id,subtype:"Line",bounds:CGRect(x:32,y:32,width:116,height:56))
        let saved=try T035PDFSyntax(result),p=try saved.pageReferences(),items=try saved.annotations(page:p[1]),a=try saved.dictionary(items[5])
        XCTAssertNil(saved.trailer[k("Info")]);XCTAssertNil(saved.trailer[k("ID")])
        XCTAssertNil(a[k("AAPL:AKExtras")]);XCTAssertEqual(a[k("P")],.reference(p[1]))
        XCTAssertEqual(a[k("NM")],.string(k(SharedStartHead21Fixture.identity)))
        XCTAssertEqual(a[k("T")],.string(k("Laurent Dubertrand")))
        for absent in ["Type","DA","CA","Contents","RD","IC","Border","A","AA"] {XCTAssertNil(a[k(absent)],absent)}
        XCTAssertEqual(a[k("L")],.array([40,40,140,80].map{.number(String($0))}))
        XCTAssertEqual(a[k("LE")],.array([.name(k("None")),.name(k("OpenArrow"))]))
        let rawSelected=try capture.dictionary(capturedItems[5])
        XCTAssertEqual(Set(rawSelected.keys),Set(["NM","AP","C","BS","LE","L","Rect","T","AAPL:AKExtras","Subtype","F"].map(k)))
        let rawExtras=try capture.dictionary(try XCTUnwrap(rawSelected[k("AAPL:AKExtras")])),rawDuplicate=try capture.dictionary(try XCTUnwrap(rawExtras[k("AAPL:AKPDFAnnotationDictionary")]))
        XCTAssertEqual(Set(rawExtras.keys),Set(["AAPL:AKAnnotationObject","AAPL:AKPDFAnnotationDictionary"].map(k)))
        XCTAssertEqual(Set(rawDuplicate.keys),Set(["NM","C","BS","LE","L","Rect","T","Subtype","F"].map(k)))
        let savedAP=try saved.dictionary(try XCTUnwrap(a[k("AP")]))
        guard case .reference(let normal)?=savedAP[k("N")],case .stream(let form,_)=try saved.object(normal) else {throw OperationError(code:.verificationFailed)}
        XCTAssertEqual(Set(form.keys),Set(["BBox","Filter","Length","Resources","Subtype","Type"].map(k)))
        XCTAssertEqual(form[k("BBox")],.array([0,0,116,56].map{.number(String($0))}))
        XCTAssertEqual(form[k("Length")],.number("119"));XCTAssertEqual(form[k("Filter")],.name(k("FlateDecode")))
        XCTAssertNil(form[k("Matrix")]);XCTAssertEqual(a[k("BS")],.dictionary([k("W"):.number("2")]))
        XCTAssertEqual(a[k("C")],.array([1,0,0].map{.number(String($0))}));XCTAssertEqual(a[k("F")],.number("4"))
        let payload=try Self.sharedHeadPayload(result)
        XCTAssertEqual(payload,try Self.sharedHeadPayload(raw),"Exact encoded AND decoded AP/ICC")
        let pins=["d180ccecd96a6fba0ccea5766fab7abb1676eae86030a6020a7f1af619f59582",
            "bc2ec4159d99c4db9ea202ca9bd1402b9e12cf7304d770a21e99ecdb66b4d31a",
            "80e79ecf6f2fbcc7641c08a003c5a2331c0e703281d8d934be5643eaa558bbdb",
            "2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e"]
        XCTAssertEqual(payload.map(\.count),[119,170,2612,3144]);XCTAssertEqual(payload.map(h),pins)
        try Self.sharedHeadLiteral(result)
        try ReviewStageVerifier.authoredSRGB(result,page:1,index:5,color:.init(red:1,green:0,blue:0,alpha:1),safePoint:{})
        try Self.sharedHeadShape(result)
        // Active plain-Line intent must refuse this same head, independently of
        // the private AKArrowAnnotation class-family spelling.
        XCTAssertThrowsError(try ReviewStageVerifier.shapeAppearance(result,page:1,id:id,
            bounds:CGRect(x:32,y:32,width:116,height:56),kind:.line,
            points:[.init(x:40,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{}))
        add(Self.attachment(result,"T041-Head21-positive"));return result
    }

    nonisolated func testSharedStartHead21ClosedArchiveAliasesAndPairedRefusals() throws {
        try NativeExecutionLane.queue.sync {
            let raw=SharedStartHead21Fixture.raw
            add(Self.attachment(SharedStartHead21Fixture.source,"T041-Head21-input-source"))
            add(Self.attachment(raw,"T041-Head21-input-raw"))
            _ = try sharedHeadPositive()
            var controls=0
            func refused(_ changed:Data,_ label:String)throws {
                controls+=1;NSLog("T041-Head21-control:%@/earliestGate:parent-capture-required",label)
                add(Self.attachment(changed,"T041-Head21-private-"+label))
                XCTAssertThrowsError(try Self.sharedHeadApply(changed),label)
                _ = try Self.sharedHeadApply(raw)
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
            for (label,index,value) in faults {let changed=try SharedStartHead21Fixture.slot(raw,index,value);try refused(changed,label)}
            for mode in ["header","offset-width","ref-width","root","overlap","gap","extent","physical-cycle","declared-table","extra-slot","missing-slot","over-budget"] {
                let changed=try SharedStartHead21Fixture.physicalFault(raw,mode);try refused(changed,mode)
            }
            let physicalClone=try SharedStartHead21Fixture.splitPhysicalStart(raw)
            try refused(physicalClone,"equal-value-physical-UID8-clone")
            let semanticClone=try SharedStartHead21Fixture.splitSemanticStart(raw)
            try refused(semanticClone,"equal-value-semantic-REAL40-clone-22rows")
            for (key,value) in [("unknownAction",UInt8(47)),("rotationAngle",UInt8(46))] {
                let changed=try SharedStartHead21Fixture.rootKey(raw,key,valueSlot:value);try refused(changed,"root-vocabulary-"+key)
            }
            var duplicate=try SharedStartHead21Fixture.token(raw,12);duplicate[3]=14
            let duplicateRoot=try SharedStartHead21Fixture.slot(raw,12,duplicate);try refused(duplicateRoot,"duplicate-root-key")
            for (field,target,label) in [(1,41,"private-bool"),(11,45,"code0-None-OpenArrow"),(19,47,"UUID-null"),(23,57,"null-reroute"),(25,64,"start-mid-reroute")] {
                var r=try SharedStartHead21Fixture.token(raw,12);r[31+field]=UInt8(target)
                let changed=try SharedStartHead21Fixture.slot(raw,12,r);try refused(changed,label)
            }
            var rtf=try SharedStartHead21Fixture.token(raw,111);rtf[rtf.count-2]=98
            let changedRTF=try SharedStartHead21Fixture.slot(raw,111,rtf);try refused(changedRTF,"RTF-byte")
            for (slot,text,label) in [(124,"AKOtherAnnotation","unknown-class"),(68,"0.000000 0.000000 1.000000 1.000000 kCGColorSpaceSRGB 1.000000","color"),
                (66,"ZZZZZZZZ-ZZZZ-ZZZZ-ZZZZ-ZZZZZZZZZZZZ","invalid-UUID"),(66,SharedStartHead21Fixture.identity,"private-equals-public-UUID"),
                (66,"770e0f44-ff0c-48f8-a464-ea2d2ca8c827","noncanonical-UUID"),(67,"Reviewer","author-mismatch")] {
                let changed=try SharedStartHead21Fixture.slot(raw,slot,SharedStartHead21Fixture.ascii(text));try refused(changed,label)
            }
            let headAliasClone=try SharedStartHead21Fixture.splitHeadCode(raw)
            try refused(headAliasClone,"equal-value-headCode2-akVers2-physical-clone")
            for (target,label) in [(54,"unknown-code1"),(41,"Boolean-head"),(52,"REAL-head")] {
                var root=try SharedStartHead21Fixture.token(raw,12);root[42]=UInt8(target)
                let changed=try SharedStartHead21Fixture.slot(raw,12,root);try refused(changed,label)
            }
            let uidShapeLosses:[(Int,Data,String)]=[
                (51,Data([0x80,9]),"root-class-UID"),(112,Data([0x80,19]),"data-class-UID"),
                (120,Data([0x80,17]),"empty-class-UID"),(78,Data([0x81,0,9]),"point-class-wide-UID"),
                (86,Data([0xa3,87,85,88]),"point-class-vector"),(115,Data([0xa3,116,114,88]),"data-class-vector"),
                (122,Data([0xa2,88,87]),"empty-class-vector"),(125,Data([0xa5,126,127,129,128,88]),"head-class-vector"),
                (48,Data([0x81,0,16]),"new-headed-wide-UID-no22-fallback")
            ]
            for (slot,value,label) in uidShapeLosses {let changed=try SharedStartHead21Fixture.slot(raw,slot,value);try refused(changed,label)}
            for (slot,role) in [(51,"root"),(78,"point"),(112,"data"),(120,"empty")] {
                for (value,kind) in [(Data([9]),"Boolean"),(Data([0x10,9]),"integer"),
                    (Data([0x23,0x40,0x22,0,0,0,0,0,0]),"REAL"),(Data([0x80,255]),"range")] {
                    let changed=try SharedStartHead21Fixture.slot(raw,slot,value);try refused(changed,role+"-class-"+kind)
                }
            }
            let fresh=try SharedStartHead21Fixture.slot(raw,66,SharedStartHead21Fixture.ascii("5AC32045-11E1-4A42-B441-EE6302EBF57E"))
            let freshOutput=try Self.sharedHeadApply(fresh);try Self.sharedHeadShape(freshOutput)
            NSLog("T041-Head21-private-constructed-controls:%ld",controls)
            _ = try sharedHeadPositive()
        }
    }

    nonisolated func testSharedStartHead21StandardDuplicateResourcesAndBindings() throws {
        try NativeExecutionLane.queue.sync {
            func k(_ s:String)->Data {Data(s.utf8)}
            let raw=SharedStartHead21Fixture.raw,result=try sharedHeadPositive()
            var controls=0
            func refused(_ changed:Data,_ label:String,bounds:[NSNumber] = [32,32,148,88])throws {
                controls+=1;NSLog("T041-Head21-control:%@/earliestGate:parent-capture-required",label)
                add(Self.attachment(changed,"T041-Head21-standard-"+label))
                XCTAssertThrowsError(try Self.sharedHeadApply(changed,bounds:bounds),label)
                _ = try Self.sharedHeadApply(raw)
            }
            let standard:[(String,T035PDFValue)] = [
                ("L",.array([41,40,140,80].map{.number(String($0))})),("Rect",.array([33,32,149,88].map{.number(String($0))})),
                ("C",.array([0,0,1].map{.number(String($0))})),("BS",.dictionary([k("W"):.number("3")])),
                ("LE",.array([.name(k("None")),.name(k("None"))])),
                ("NM",.string(k("070CF6D9-A2C1-428C-AAC8-3EAA41BBBA1D"))),("T",.string(k("Reviewer")))]
            for (key,value) in standard {for coherent in [false,true] {
                let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                    let p=try s.pageReferences(),items=try s.annotations(page:p[1])
                    guard case .reference(let ref)=items[5] else {throw OperationError(code:.verificationFailed)}
                    var a=try s.dictionary(items[5]),e=try s.dictionary(try XCTUnwrap(a[k("AAPL:AKExtras")])),d=try s.dictionary(try XCTUnwrap(e[k("AAPL:AKPDFAnnotationDictionary")]))
                    d[k(key)]=value;if coherent {a[k(key)]=value}
                    e[k("AAPL:AKPDFAnnotationDictionary")] = .dictionary(d);a[k("AAPL:AKExtras")] = .dictionary(e);objects[ref] = .dictionary(a)
                }
                try refused(changed,(coherent ? "coherent-":"duplicate-only-")+key,
                    bounds:coherent && key=="Rect" ? [33,32,149,88]:[32,32,148,88])
            }}
            for (label,key,value) in [
                ("plain-padding","Rect",T035PDFValue.array([38,38,142,82].map{.number(String($0))})),
                ("head-at-start-LE","LE",.array([.name(k("OpenArrow")),.name(k("None"))])),
                ("unknown-LE","LE",.array([.name(k("None")),.name(k("ClosedArrow"))]))
            ] {
                let changed=try ReviewFixture.mutate(raw){s,objects,_ in
                    let pages=try s.pageReferences(),items=try s.annotations(page:pages[1])
                    guard case .reference(let ref)=items[5] else {throw OperationError(code:.verificationFailed)}
                    var a=try s.dictionary(items[5]),extras=try s.dictionary(try XCTUnwrap(a[k("AAPL:AKExtras")])),duplicate=try s.dictionary(try XCTUnwrap(extras[k("AAPL:AKPDFAnnotationDictionary")]))
                    a[k(key)]=value;duplicate[k(key)]=value;extras[k("AAPL:AKPDFAnnotationDictionary")] = .dictionary(duplicate)
                    a[k("AAPL:AKExtras")] = .dictionary(extras);objects[ref] = .dictionary(a)
                }
                try refused(changed,label,bounds:label=="plain-padding" ? [38,38,142,82]:[32,32,148,88])
            }
            for field in ["/Unknown null","/Type null","/Type /Annot","/P null","/P 4 0 R","/DA null","/DA (x)","/CA 1","/Contents (x)","/A << /S /JavaScript >>","/AA null","/C [1 0 0]","/RD null","/Contents null","/IC null","/Border null","/CA null","/NM null","/T null","/LE null","/L null","/BS null","/Rect null","/Subtype null","/F null","/AP null"] {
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
                ("Rect",.array([.number("32.0"),.number("32"),.number("148"),.number("88")])),("Subtype",.name(k("Square")))]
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
                    if mode=="BBox" {form[k("BBox")] = .array([0,0,115,56].map{.number(String($0))})}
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
            for (label,encoded) in SharedStartHead21Fixture.literalProgramFaults {
                let changed=try SharedStartHead21Fixture.replacingPayload(raw,icc:false,encoded:encoded)
                try refused(changed,"same-extent-encoded-AP-"+label)
            }
            let iccLoss=try SharedStartHead21Fixture.replacingPayload(raw,icc:true,encoded:SharedStartHead21Fixture.sameExtentICCLoss)
            try refused(iccLoss,"same-extent-encoded-ICC-payload")
            for (authorIndex,author) in ["A\0B",String(repeating:"x",count:129),"é"].enumerated() {
                let token:Data
                if let ascii=author.data(using:.ascii) {token=Data([0x5f,0x10,UInt8(ascii.count)])+ascii}
                else {token=Data([0x61,0,0xe9])}
                let changed=try SharedStartHead21Fixture.slot(raw,67,token);try refused(changed,"private-author-domain-\(authorIndex)")
            }
            let source=SharedStartHead21Fixture.source,id=SharedStartHead21Fixture.identity,bounds:[NSNumber]=[32,32,148,88]
            let facts=try LDUPdfNativeStage.inspect(source,password:nil)
            let observed=try LDUPdfNativeStage.observeSDKReview(source,candidate:raw,page:1,annotationID:id,subtype:"Line",bounds:bounds,safePoint:{true})
            for mode in ["source","candidate","page","identity","subtype","bounds","current-facts","cancel"] {
                var current=facts;if mode=="current-facts" {current["pageCount"] = NSNumber(value:99)}
                XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(mode=="source" ? source+Data([10]):source,
                    expectedFacts:current,candidate:mode=="candidate" ? raw+Data([10]):raw,observation:observed,
                    page:mode=="page" ? 0:1,annotationID:mode=="identity" ? UUID().uuidString:id,
                    subtype:mode=="subtype" ? "Square":"Line",bounds:mode=="bounds" ? [33,32,149,88]:bounds,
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
            NSLog("T041-Head21-standard-constructed-controls:%ld",controls)
            _ = try sharedHeadPositive()
        }
    }

    nonisolated func testSharedStartHead21IndependentSavedPaintMaskAndLiteralControls() throws {
        try NativeExecutionLane.queue.sync {
            let result=try sharedHeadPositive(),raw=SharedStartHead21Fixture.raw
            let id=try XCTUnwrap(UUID(uuidString:SharedStartHead21Fixture.identity))
            let modes=["lost-head","lost-wing","mirrored-head","closed-head","filled-head","head-at-start","moved-tip",
                "shifted","clipped","blank-used-CS1","blue","width","cap","join","wrong-family","extra-paint"]
            var maskRefusals=0,maskNotDetected=0
            for mode in modes {
                let edit:(inout [Data:T035PDFValue],inout [Data:T035PDFValue],inout Data)throws->Void = {_,_,program in
                    func replace(_ old:String,_ new:String)throws {
                        let at=try XCTUnwrap(program.range(of:Data(old.utf8)));program.replaceSubrange(at,with:Data(new.utf8))
                    }
                    let head="q 1 0 0 1 -32 -32 cm 131.0866 80.74278 m 140 80 l 134.0577\n73.31497 l S Q"
                    if mode=="lost-head" {try replace(head,"")}
                    else if mode=="lost-wing" {try replace("134.0577\n73.31497 l","")}
                    else if mode=="mirrored-head" {try replace(head,"q 1 0 0 1 -32 -32 cm 148.9134 79.25722 m 140 80 l 145.9423 86.68503 l S Q")}
                    else if mode=="closed-head" {try replace("73.31497 l S","73.31497 l h S")}
                    else if mode=="filled-head" {
                        try replace("/CS1 CS 1 0 0 SC","/CS1 CS 1 0 0 SC /CS1 cs 1 0 0 sc")
                        try replace("73.31497 l S","73.31497 l h f")
                    }
                    else if mode=="head-at-start" {try replace(head,"q 1 0 0 1 -32 -32 cm 48.9134 39.25722 m 40 40 l 45.9423 46.68503 l S Q")}
                    else if mode=="moved-tip" {try replace("80.74278 m 140 80 l","80.74278 m 146 80 l")}
                    else if mode=="shifted" {program=Data("q 1 0 0 1 16 0 cm ".utf8)+program+Data(" Q".utf8)}
                    else if mode=="clipped" {program=Data("q 0 0 1 1 re W n ".utf8)+program+Data(" Q".utf8)}
                    else if mode=="blank-used-CS1" {program=Data("q /CS1 CS 1 0 0 SC 2 w 0 0 m 0 0 l S Q".utf8)}
                    else if mode=="wrong-family" {program=Data("q /CS1 CS 1 0 0 SC 2 w 8 8 100 40 re S Q".utf8)}
                    else if mode=="extra-paint" {program+=Data(" q /CS1 CS 1 0 0 SC 8 w 10 30 m 80 8 l S Q".utf8)}
                    else if mode=="blue" {try replace("1 0 0 SC","0 0 1 SC")}
                    else if mode=="width" {try replace("2 w","8 w")}
                    else if mode=="cap" {try replace("1 J","0 J")}
                    else {try replace("1 j","0 j")}
                }
                let rawLoss=try Self.inkAP(raw,index:5,change:edit)
                add(Self.attachment(rawLoss,"T041-Head21-import-program-"+mode))
                // inkAP removes Filter/DecodeParms: historical actual first
                // gate is Form dictionary closure (old CPP1209), not literal1229.
                XCTAssertThrowsError(try Self.sharedHeadApply(rawLoss),"raw Form-key closure; capture current first gate separately")
                let changed=try Self.inkAP(result,index:5,change:edit)
                NSLog("T041-Head21-saved-consumer-before:%@",mode)
                _ = try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{})
                NSLog("T041-Head21-saved-consumer-RETURN:%@",mode)
                XCTAssertThrowsError(try Self.sharedHeadLiteral(changed),mode+" independent literal-program equality")
                NSLog("T041-Head21-independent-shape-before:%@",mode)
                if mode=="join" {
                    try Self.sharedHeadShape(changed)
                    maskNotDetected+=1
                    NSLog("T041-Head21-isolated-request-mask:join/NOT DETECTED")
                } else {
                    XCTAssertThrowsError(try Self.sharedHeadShape(changed),mode+" independent request-derived mask")
                    maskRefusals+=1
                }
                try Self.sharedHeadShape(result);try Self.sharedHeadLiteral(result)
                add(Self.attachment(changed,"T041-Head21-saved-paint-"+mode))
            }
            NSLog("T041-Head21-paint-constructed-controls:%ld",modes.count)
            XCTAssertEqual(maskRefusals,15);XCTAssertEqual(maskNotDetected,1)
            _ = try sharedHeadPositive()
        }
    }

    nonisolated func testSharedStartHead21JoinStructuralRepresentationPreservingControl() throws {
        try NativeExecutionLane.queue.sync {
            let positive=try sharedHeadPositive(),raw=SharedStartHead21Fixture.raw
            // Constructor + independent decoder + owned native consumer all
            // return OUTSIDE the expected importer error assertion.
            let changed=try SharedStartHead21Fixture.replacingPayload(raw,icc:false,encoded:SharedStartHead21Fixture.joinFaultEncoded)
            let originalPayload=try Self.sharedHeadPayload(raw),payload=try Self.sharedHeadPayload(changed)
            let text=String(decoding:SharedStartHead21Fixture.program,as:UTF8.self)
            let join0=Data(text.replacingOccurrences(of:"1 j",with:"0 j").utf8)
            XCTAssertEqual(payload[0].count,119);XCTAssertEqual(payload[1],join0)
            XCTAssertEqual(Array(payload[2...]),Array(originalPayload[2...]))
            let syntax=try T035PDFSyntax(changed),pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
            let annotation=try syntax.dictionary(items[5]),ap=try syntax.dictionary(try XCTUnwrap(annotation[Data("AP".utf8)]))
            guard case .reference(let normal)?=ap[Data("N".utf8)],case .stream(let form,_)=try syntax.object(normal) else {throw OperationError(code:.verificationFailed)}
            XCTAssertEqual(Set(form.keys),Set(["BBox","Filter","Length","Resources","Subtype","Type"].map{Data($0.utf8)}))
            XCTAssertEqual(form[Data("Filter".utf8)],.name(Data("FlateDecode".utf8)))
            XCTAssertEqual(form[Data("Length".utf8)],.number("119"))
            let original=try T035PDFSyntax(raw)
            XCTAssertEqual(syntax.trailer,original.trailer)
            // Same object numbers/generations and every unrelated value/raw
            // stream: representation-preserving constructor, not repair.
            guard case .number(let size)?=syntax.trailer[Data("Size".utf8)],let count=Int(size) else {throw OperationError(code:.verificationFailed)}
            for index in 1..<count {
                let ref=T035PDFReference(object:index,generation:0)
                if ref==normal {
                    guard case .stream(let oldForm,_)=try original.object(ref) else {throw OperationError(code:.verificationFailed)}
                    XCTAssertEqual(form,oldForm)
                } else {XCTAssertEqual(try syntax.object(ref),try original.object(ref))}
            }
            _ = try ReviewStageVerifier.savedPixels(changed,page:1,id:try XCTUnwrap(UUID(uuidString:SharedStartHead21Fixture.identity)),safePoint:{})
            NSLog("T041-Head21-raw-join119-constructor-and-consumer-RETURN/firstGate:parent-capture-required")
            add(Self.attachment(changed,"T041-Head21-raw-join119"))
            XCTAssertThrowsError(try Self.sharedHeadApply(changed),"representation preserved; capture actual program gate, never infer old1229")
            try Self.sharedHeadLiteral(positive)
            _ = try sharedHeadPositive()
        }
    }

#if DEBUG && T035_TEST_HOST
    nonisolated func testSharedStartHead21JoinExactCopyAndSerializedWriteRefuseAndCleanUp() throws {
        try NativeExecutionLane.queue.sync {
            func h(_ bytes:Data)->String {SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()}
            let source=SharedStartHead21Fixture.source,raw=SharedStartHead21Fixture.raw
            let sourceHash=h(source),rawHash=h(raw)
            _ = try sharedHeadPositive() // genuine positive/native consumer first
            func positive() throws {
                let receipt=LDUPdfHead21JoinQualification.run(source,candidate:raw,mode:.positive)
                XCTAssertNil(receipt["constructionError"]);XCTAssertNil(receipt["errorCode"])
                XCTAssertEqual(receipt["cleaned"] as? Bool,true)
                let output=try XCTUnwrap(receipt["output"] as? Data)
                XCTAssertEqual(try Self.sharedHeadPayload(output),try Self.sharedHeadPayload(raw))
                try T035Conservation.verify(source:source,candidate:output,pageIndex:1,annotationIndex:5,operation:.add)
                try Self.sharedHeadLiteral(output);try Self.sharedHeadShape(output)
            }
            try positive()
            let modes:[(LDUPdfHead21JoinQualificationMode,String)]=[
                (.selectedCopy,"Exact selected-copy"),(.serializedWrite,"Write final-reparse Exact")]
            for (mode,boundary) in modes {
                let receipt=LDUPdfHead21JoinQualification.run(source,candidate:raw,mode:mode)
                XCTAssertNil(receipt["constructionError"],boundary)
                XCTAssertEqual(receipt["constructed"] as? Bool,true,boundary)
                XCTAssertEqual(receipt["soleDifference"] as? Bool,true,boundary)
                XCTAssertEqual(receipt["proofRefused"] as? Bool,true,boundary)
                XCTAssertEqual(receipt["refusalCode"] as? Int,9,boundary)
                XCTAssertEqual(receipt["errorCode"] as? Int,9,boundary)
                XCTAssertEqual(receipt["errorDomain"] as? String,"LDUPdf.Stage",boundary)
                XCTAssertEqual(receipt["boundary"] as? String,boundary)
                XCTAssertGreaterThan(receipt["firstGate"] as? Int ?? 0,0,boundary)
                XCTAssertNil(receipt["output"],"No native result, so no Product/stage/commit can be formed from this call")
                XCTAssertEqual(receipt["cleaned"] as? Bool,true,boundary)
                if mode == .serializedWrite {
                    let before=try XCTUnwrap(receipt["serializedBefore"] as? Data)
                    let fault=try XCTUnwrap(receipt["serializedFault"] as? Data)
                    let expected=try Self.sharedHeadPayload(before),actual=try Self.sharedHeadPayload(fault)
                    let range=try XCTUnwrap(before.range(of:expected[0]))
                    var exact=before;exact.replaceSubrange(range,with:SharedStartHead21Fixture.joinFaultEncoded)
                    XCTAssertEqual(fault,exact,"Only one equal-length AP payload substitution in actual serialized bytes")
                    XCTAssertEqual(actual[0],SharedStartHead21Fixture.joinFaultEncoded)
                    XCTAssertEqual(actual[1],Data(String(decoding:SharedStartHead21Fixture.program,as:UTF8.self).replacingOccurrences(of:"1 j",with:"0 j").utf8))
                    XCTAssertEqual(Array(actual[2...]),Array(expected[2...]))
                    _ = try ReviewStageVerifier.savedPixels(fault,page:1,id:try XCTUnwrap(UUID(uuidString:SharedStartHead21Fixture.identity)),safePoint:{})
                    add(Self.attachment(before,"T041-Head21-Write-before"));add(Self.attachment(fault,"T041-Head21-Write-join-fault"))
                }
                NSLog("T041-Head21-join-boundary:%@/gate:%@/code:%@/constructed:%@/soleDifference:%@/cleaned:%@",boundary,
                    String(describing:receipt["firstGate"]),String(describing:receipt["refusalCode"]),String(describing:receipt["constructed"]),
                    String(describing:receipt["soleDifference"]),String(describing:receipt["cleaned"]))
                XCTAssertEqual(h(source),sourceHash);XCTAssertEqual(h(raw),rawHash)
                try positive() // after EACH fault, through the same scoped entry
                _ = try sharedHeadPositive() // ordinary bridge also stays clean
            }
        }
    }
#endif

    nonisolated func testSharedStartHead21CurrentProducerAndImmutableRequestControls() throws {
        try NativeExecutionLane.queue.sync {
            _ = try sharedHeadPositive()
            let source=SharedStartHead21Fixture.source,pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
            let command=ReviewCommand.addShape(pageID:pages[1],annotationID:id,kind:.arrow,
                points:[.init(x:40,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2)
            let product=try Self.run(source,pages:pages,command:command)
            try T035Conservation.verify(source:source,candidate:product.bytes,pageIndex:1,annotationIndex:5,operation:.add)
            try ReviewStageVerifier.authoredSRGB(product.bytes,page:1,index:5,color:.init(red:1,green:0,blue:0,alpha:1),safePoint:{})
            try ReviewStageVerifier.shapeAppearance(product.bytes,page:1,id:id,bounds:CGRect(x:32,y:32,width:116,height:56),kind:.arrow,
                points:[.init(x:40,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{})
            for mode in ["cancel","permission","revision"] {
                XCTAssertThrowsError(try Self.run(source,pages:pages,command:command,cancelled:mode=="cancel",annotate:mode != "permission",stale:mode=="revision"),mode)
            }
            add(Self.attachment(product.bytes,"T041-Head21-current-producer-positive"))
        }
    }

    nonisolated func testSharedStartHead21ResourceCoherentICCAndDirectMaskControls() throws {
        try NativeExecutionLane.queue.sync {
            let result=try sharedHeadPositive(),raw=SharedStartHead21Fixture.raw
            let id=try XCTUnwrap(UUID(uuidString:SharedStartHead21Fixture.identity))
            func wrongICC(_ bytes:Data)throws->Data {
                try ReviewFixture.mutate(bytes){s,objects,_ in
                    func k(_ text:String)->Data {Data(text.utf8)}
                    let pages=try s.pageReferences(),items=try s.annotations(page:pages[1]),a=try s.dictionary(items[5]),ap=try s.dictionary(try XCTUnwrap(a[k("AP")]))
                    guard case .reference(let normal)?=ap[k("N")],case .stream(let form,_)=try s.object(normal) else {throw OperationError(code:.verificationFailed)}
                    let resources=try s.dictionary(try XCTUnwrap(form[k("Resources")])),spaces=try s.dictionary(try XCTUnwrap(resources[k("ColorSpace")])),cs=try s.array(try XCTUnwrap(spaces[k("CS1")]))
                    guard case .reference(let icc)=cs[1],case .stream(var profile,let encoded)=try s.object(icc) else {throw OperationError(code:.verificationFailed)}
                    var payload=try s.decodedStream(encoded,dictionary:profile)
                    guard payload.count==3144 else {throw OperationError(code:.verificationFailed)}
                    // rXYZ and bXYZ retain valid XYZ tag headers/extents. Swap
                    // their payloads only, yielding a meaningful red/blue loss.
                    let red=payload.subdata(in:536..<556),blue=payload.subdata(in:576..<596)
                    payload.replaceSubrange(536..<556,with:blue);payload.replaceSubrange(576..<596,with:red)
                    profile.removeValue(forKey:k("Filter"));profile[k("Length")] = .number(String(payload.count))
                    objects[icc] = .stream(profile,payload)
                }
            }
            let rawICC=try wrongICC(raw)
            add(Self.attachment(rawICC,"T041-Head21-import-wrong-used-ICC"))
            XCTAssertThrowsError(try Self.sharedHeadApply(rawICC),"structural ICC pin; not mask evidence")
            let changed=try wrongICC(result)
            _ = try ReviewStageVerifier.savedPixels(changed,page:1,id:id,safePoint:{})
            NSLog("T041-Head21-wrong-used-ICC-saved-consumer-RETURN")
            try Self.sharedHeadLiteral(changed) // head program is still exact
            XCTAssertThrowsError(try ReviewStageVerifier.authoredSRGB(changed,page:1,index:5,
                color:.init(red:1,green:0,blue:0,alpha:1),safePoint:{}),"current sRGB proof")
            XCTAssertThrowsError(try Self.sharedHeadShape(changed),"direct request-derived color/head mask")
            add(Self.attachment(changed,"T041-Head21-saved-wrong-used-ICC"))
            // Direct reference controls run separately from import/program/ICC
            // pins. Same carrier116x56 throughout; no bounds-mismatch shortcut.
            let otherFamilies:[ReviewShapeKind]=[.rectangle,.ellipse]
            for kind in otherFamilies {
                XCTAssertThrowsError(try ReviewStageVerifier.shapeAppearance(result,page:1,id:id,
                    bounds:CGRect(x:32,y:32,width:116,height:56),kind:kind,
                    points:[.init(x:40,y:40),.init(x:140,y:80)],color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{}),"direct-family-\(kind)")
            }
            try Self.sharedHeadShape(result)
            _ = try sharedHeadPositive()
        }
    }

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

    // BEGIN retained-half-opacity product qualification (source-only authored)
    nonisolated private struct RetainedHalfProduct {
        let original:Data,raw:Data,final:Data,pages:[PageID],id:UUID
    }
    nonisolated private static func retainedHalfProduct()throws->RetainedHalfProduct {
        let pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
        let strokes=[[PDFPoint(x:40,y:100),.init(x:140,y:100)],[PDFPoint(x:40,y:150),.init(x:140,y:150)]]
        let original=try run(ReviewFixture.pdf(),pages:pages,command:.addInk(pageID:pages[1],annotationID:id,
            strokes:strokes,width:8,color:.init(red:1,green:0,blue:0,alpha:0.5),author:"retained half product"))
        let before=original.bytes,hash=SHA256.hash(data:before)
        var raw=Data(),final=Data()
        let stages=try ReviewStageVerifier.recordedTracesForQualification {
            let product=try run(before,pages:pages,command:.eraseInk(pageID:pages[1],annotationIDs:[id],
                path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1),capture:{raw=$0},imported:{final=$0})
            XCTAssertEqual(product.bytes,final)
            XCTAssertEqual(product.affectedPageID,pages[1]);XCTAssertEqual(product.annotationID,id)
        }
        XCTAssertFalse(raw.isEmpty);XCTAssertFalse(final.isEmpty)
        XCTAssertEqual(SHA256.hash(data:before),hash)
        for stage in [ReviewStageVerifier.Trace.retainedIntermediatePaintPassed,.retainedNativeObservePassed,
                      .retainedNativeApplyPassed,.eraseOldAPPassed,.retainedInkPaintPassed,.eraseRetainedAPPassed,.eraseGraphPassed] {
            XCTAssertTrue(stages.contains(stage),stage.rawValue)
        }
        let old=try T035PDFSyntax(before),new=try T035PDFSyntax(final),oldPages=try old.pageReferences(),newPages=try new.pageReferences()
        let oldItems=try old.annotations(page:oldPages[1]),newItems=try new.annotations(page:newPages[1])
        let a=try old.dictionary(oldItems[7]),b=try new.dictionary(newItems[7])
        XCTAssertEqual(a[Data("CA".utf8)],.number("0.5"));XCTAssertEqual(b[Data("CA".utf8)],a[Data("CA".utf8)])
        XCTAssertEqual(Set(a.keys),Set(b.keys))
        // Tokens of every direct non-delta field must stay exact. The full
        // verifier below independently follows references, streams and aliases.
        for key in a.keys where key != Data("AP".utf8) && key != Data("InkList".utf8) {
            if case .reference?=a[key] {continue}
            XCTAssertEqual(a[key],b[key],String(decoding:key,as:UTF8.self))
        }
        XCTAssertEqual(try new.array(try XCTUnwrap(b[Data("InkList".utf8)])),
            [.array([.number("40"),.number("150"),.number("140"),.number("150")])])
        try ReviewConservation.verifyInkErase(source:before,candidate:final,pageIndex:1,annotationIndices:[7],
            path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1)
        let syntax=try T035PDFSyntax(raw),refs=try syntax.pageReferences(),items=try syntax.annotations(page:refs[1])
        XCTAssertNil(try syntax.dictionary(items[7])[Data("CA".utf8)],"Measured RAW has absent CA; final keeps ORIGINAL CA")
        return RetainedHalfProduct(original:before,raw:raw,final:final,pages:pages,id:id)
    }
    nonisolated private static func retainedHalfProof(_ raw:Data,_ p:RetainedHalfProduct)throws {
        try ReviewStageVerifier.requireRetainedInkIntermediate(raw,original:p.original,page:1,index:7,identity:p.id.uuidString,
            retained:[[.init(x:40,y:150),.init(x:140,y:150)]],path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1,safePoint:{})
    }
    nonisolated private static func retainedHalfAnnotation(_ bytes:Data,change:(inout [Data:T035PDFValue],inout [T035PDFReference:T035PDFValue])throws->Void)throws->Data {
        try ReviewFixture.mutate(bytes){syntax,objects,_ in
            let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
            guard case .reference(let ref)=items[7] else {throw OperationError(code:.verificationFailed)}
            var d=try syntax.dictionary(items[7]);try change(&d,&objects);objects[ref] = .dictionary(d)
        }
    }
    nonisolated func testRetainedHalfOpacityNormalProductPreservesOriginalMetadataAndActualPaint()throws {
        try NativeExecutionLane.queue.sync {
            let p=try Self.retainedHalfProduct()
            try Self.retainedHalfProof(p.raw,p)
            // Strict general readers still refuse RAW missing CA, independently
            // of the named intermediate proof and the final Product success.
            let syntax=try T035PDFSyntax(p.raw),pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
            let d=try syntax.dictionary(items[7]),style=try ReviewStyle(color:.init(red:1,green:0,blue:0,alpha:1),opacity:0.5,width:8)
            XCTAssertThrowsError(try ReviewInkPaintStyle.original(d,syntax:syntax,bounds:CGRect(x:32,y:92,width:116,height:66),
                strokes:[[.init(x:40,y:150),.init(x:140,y:150)]],style:style,safePoint:{}))
            add(Self.attachment(p.final,"T041-retained-half-normal-product"))
        }
    }
    nonisolated func testRetainedHalfOpacityCandidateMetadataAndUsedPaintHostilesAtSwiftAndNativeBoundaries()throws {
        try NativeExecutionLane.queue.sync {
            let p=try Self.retainedHalfProduct(),facts=try LDUPdfNativeStage.inspect(p.original,password:nil)
            let path:[[NSNumber]]=[[100,90],[100,110]]
            func native(_ raw:Data)throws->Data {
                let observation=try LDUPdfNativeStage.observeSDKInkErase(p.original,candidate:raw,page:1,annotationIndices:[7],path:path,radius:1,safePoint:{true})
                return try LDUPdfNativeStage.applySDKInkErase(p.original,expectedFacts:facts,candidate:raw,observation:observation,
                    page:1,annotationIndices:[7],path:path,radius:1,safePoint:{true})
            }
            // Both real boundaries return before negative constructors run.
            try Self.retainedHalfProof(p.raw,p)
            let positive=try native(p.raw)
            try ReviewConservation.verifyInkErase(source:p.original,candidate:positive,pageIndex:1,annotationIndices:[7],
                path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1)
            let correct=try Self.retainedHalfAnnotation(p.raw){d,_ in d[Data("CA".utf8)] = .number("0.5")}
            XCTAssertNotEqual(correct,p.raw);try Self.retainedHalfProof(correct,p)
            let explicit=try native(correct)
            try ReviewConservation.verifyInkErase(source:p.original,candidate:explicit,pageIndex:1,annotationIndices:[7],
                path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1)
            var mutants=[(String,Data)]()
            for (label,value) in [("CA-zero",T035PDFValue.number("0")),("CA-one",.number("1")),("CA-quarter",.number("0.25")),
                                  ("CA-string",.string(Data("0.5".utf8))),("CA-null",.null)] {
                let changed=try Self.retainedHalfAnnotation(p.raw){d,_ in d[Data("CA".utf8)] = value}
                mutants.append((label,changed))
            }
            let indirect=try Self.retainedHalfAnnotation(p.raw){d,objects in
                let ref=T035PDFReference(object:(objects.keys.map(\.object).max() ?? 0)+1,generation:0)
                objects[ref] = .number("0.5");d[Data("CA".utf8)] = .reference(ref)
            };mutants.append(("CA-indirect",indirect))
            for mode in ["alpha-one","alpha-quarter","missing-alpha","missing-gs","unused-gs","after-paint-gs","shadowed-gs","fill-conflict",
                         "extra-state","soft-mask","transfer","GS-width","GS-cap","GS-join","GS-dash","cap","join","width","color","path","extra-paint","clip","transform",
                         "missing-paint","dash","extra-operator","unused-role","bbox","matrix"] {
                let changed=try Self.inkAP(p.raw,index:7){form,resources,program in
                    let beforeProgram=program
                    var text=try XCTUnwrap(String(data:program,encoding:.ascii))
                    let key=Data("ExtGState".utf8),name=Data("GS1".utf8)
                    let stateOnly=["alpha-one","alpha-quarter","missing-alpha","fill-conflict","extra-state","soft-mask","transfer","GS-width","GS-cap","GS-join","GS-dash"]
                    if stateOnly.contains(mode) || mode == "shadowed-gs" {
                        let syntax=try T035PDFSyntax(p.raw)
                        var states=try syntax.dictionary(try XCTUnwrap(resources[key]))
                        var gs=try syntax.dictionary(try XCTUnwrap(states[name]))
                        if mode == "missing-alpha" {gs.removeValue(forKey:Data("CA".utf8))}
                        else if mode == "fill-conflict" {gs[Data("ca".utf8)] = .number("1")}
                        else if mode == "extra-state" {gs[Data("BM".utf8)] = .name(Data("Multiply".utf8))}
                        else if mode == "soft-mask" {gs[Data("SMask".utf8)] = .name(Data("None".utf8))}
                        else if mode == "transfer" {gs[Data("TR".utf8)] = .name(Data("Identity".utf8))}
                        else if mode == "GS-width" {gs[Data("LW".utf8)] = .number("16")}
                        else if mode == "GS-cap" {gs[Data("LC".utf8)] = .number("0")}
                        else if mode == "GS-join" {gs[Data("LJ".utf8)] = .number("0")}
                        else if mode == "GS-dash" {gs[Data("D".utf8)] = .array([.array([.number("1"),.number("1")]),.number("0")])}
                        else {gs[Data("CA".utf8)] = .number(mode == "alpha-quarter" ? "0.25":"1")}
                        if mode == "shadowed-gs" {
                            states[Data("GS2".utf8)] = .dictionary(gs)
                            text=text.replacingOccurrences(of:"/GS1 gs",with:"/GS1 gs /GS2 gs")
                        } else {states[name] = .dictionary(gs)}
                        resources[key] = .dictionary(states)
                    }
                    switch mode {
                    case "missing-gs":resources.removeValue(forKey:key);text=text.replacingOccurrences(of:"/GS1 gs",with:"")
                    case "unused-gs":text=text.replacingOccurrences(of:"/GS1 gs",with:"")
                    case "after-paint-gs":text=text.replacingOccurrences(of:"/GS1 gs",with:"")+" /GS1 gs"
                    case "cap":text=text.replacingOccurrences(of:"1 J",with:"0 J")
                    case "join":text=text.replacingOccurrences(of:"1 j",with:"0 j")
                    case "width":text=text.replacingOccurrences(of:"8 w",with:"4 w")
                    case "color":text=text.replacingOccurrences(of:"1 0 0 SC",with:"0 0 1 SC")
                    case "path":text=text.replacingOccurrences(of:"140 150 l",with:"120 150 l")
                    case "extra-paint":text += " 0 0 m 10 10 l S"
                    case "clip":text=text.replacingOccurrences(of:"116 66 re",with:"60 66 re")
                    case "transform":text="q 0.5 0 0 1 0 0 cm "+text+" Q"
                    case "missing-paint":text=text.replacingOccurrences(of:" S",with:" n")
                    case "dash":text="[1 1] 0 d "+text
                    case "extra-operator":text += " 10 M"
                    case "unused-role":resources[Data("XObject".utf8)] = .dictionary([:])
                    case "bbox":form[Data("BBox".utf8)] = .array([.number("0"),.number("0"),.number("60"),.number("66")])
                    case "matrix":form[Data("Matrix".utf8)] = .array([.number("1"),.number("0"),.number("0"),.number("1"),.number("2"),.number("0")])
                    default:break
                    }
                    program=Data(text.utf8)
                    if !stateOnly.contains(mode) && !["unused-role","bbox","matrix"].contains(mode) {
                        guard program != beforeProgram else {throw OperationError(code:.verificationFailed)}
                    }
                }
                mutants.append((mode,changed))
            }
            let wrongICC=try ReviewFixture.mutate(p.raw){syntax,objects,_ in
                let pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1]),d=try syntax.dictionary(items[7])
                let ap=try syntax.dictionary(try XCTUnwrap(d[Data("AP".utf8)]))
                guard case .stream(let form,_)=try syntax.resolve(try XCTUnwrap(ap[Data("N".utf8)])) else {throw OperationError(code:.verificationFailed)}
                let resources=try syntax.dictionary(try XCTUnwrap(form[Data("Resources".utf8)])),spaces=try syntax.dictionary(try XCTUnwrap(resources[Data("ColorSpace".utf8)]))
                let cs=try syntax.array(try XCTUnwrap(spaces[Data("CS1".utf8)]))
                guard case .reference(let ref)=cs[1],case .stream(var icc,_)=try syntax.object(ref) else {throw OperationError(code:.verificationFailed)}
                let generic=try Self.measuredGenericRGB();icc[Data("Length".utf8)] = .number(String(generic.count))
                icc.removeValue(forKey:Data("Filter".utf8));icc.removeValue(forKey:Data("DecodeParms".utf8));objects[ref] = .stream(icc,generic)
            };mutants.append(("used-ICC",wrongICC))
            let wrongIdentity=try Self.retainedHalfAnnotation(p.raw){d,_ in d[Data("NM".utf8)] = .string(Data(UUID().uuidString.utf8))}
            mutants.append(("selected-identity",wrongIdentity))
            let wrongList=try Self.retainedHalfAnnotation(p.raw){d,_ in
                d[Data("InkList".utf8)] = .array([.array([.number("40"),.number("100"),.number("140"),.number("100")])])
            };mutants.append(("retained-stroke-plan",wrongList))
            let covariant=try Self.retainedHalfAnnotation(mutants.first{$0.0 == "alpha-one"}!.1){d,_ in d[Data("CA".utf8)] = .number("0.5")}
            mutants.append(("covariant-fake-CA",covariant))
            for (label,raw) in mutants {
                XCTAssertNotEqual(raw,p.raw,label)
                // Consumer is observed before any mask claim. Closure refusals
                // remain named refusals, never opacity/pixel-loss PASS receipts.
                var consumer="UNREACHED"
                do {_ = try ReviewStageVerifier.savedPixels(raw,page:1,index:7,safePoint:{});consumer="RETURN"}
                catch {consumer="REFUSED code=\((error as NSError).code)"}
                var swiftOutcome="RETURN",nativeOutcome="RETURN",boundary="observe"
                do {try Self.retainedHalfProof(raw,p);XCTFail("Swift intermediate accepted \(label)")}
                catch {swiftOutcome="REFUSED code=\((error as NSError).code)"}
                do {
                    let observed=try LDUPdfNativeStage.observeSDKInkErase(p.original,candidate:raw,page:1,annotationIndices:[7],path:path,radius:1,safePoint:{true})
                    boundary="apply"
                    let final=try LDUPdfNativeStage.applySDKInkErase(p.original,expectedFacts:facts,candidate:raw,observation:observed,
                        page:1,annotationIndices:[7],path:path,radius:1,safePoint:{true})
                    boundary="final-conservation"
                    try ReviewConservation.verifyInkErase(source:p.original,candidate:final,pageIndex:1,annotationIndices:[7],
                        path:[.init(x:100,y:90),.init(x:100,y:110)],radius:1)
                    XCTFail("Native/conservation conjunction accepted \(label)")
                } catch {nativeOutcome="REFUSED at=\(boundary) code=\((error as NSError).code)"}
                let receipt=XCTAttachment(string:"case=\(label); constructor=RETURN; differentBytes=true; consumer=\(consumer); SwiftIntermediate=\(swiftOutcome); nativeConjunction=\(nativeOutcome); mask=UNRUN")
                receipt.name="T041-retained-half-hostile-"+label;receipt.lifetime = .keepAlways
                add(receipt)
            }
            // Keep the actual good operation at the end as well.
            try Self.retainedHalfProof(p.raw,p);_ = try native(p.raw)
        }
    }
    nonisolated func testRetainedHalfOpacityRetainedLiteralLossesRequireActualConsumers()throws {
        try NativeExecutionLane.queue.sync {
            let p=try Self.retainedHalfProduct(),syntax=try T035PDFSyntax(p.original),pages=try syntax.pageReferences()
            let items=try syntax.annotations(page:pages[1]),d=try syntax.dictionary(items[7])
            let paint=try ReviewInkPaintStyle.original(d,syntax:syntax,bounds:CGRect(x:32,y:92,width:116,height:66),
                strokes:[[.init(x:40,y:100),.init(x:140,y:100)],[.init(x:40,y:150),.init(x:140,y:150)]],
                style:try ReviewStyle(color:.init(red:1,green:0,blue:0,alpha:1),opacity:0.5,width:8),safePoint:{})
            func mask(_ bytes:Data)throws {
                try ReviewStageVerifier.inkAppearance(bytes,page:1,index:7,bounds:CGRect(x:32,y:92,width:116,height:66),
                    strokes:[[.init(x:40,y:150),.init(x:140,y:150)]],color:paint.style.color,width:paint.style.width,
                    opacity:paint.style.opacity,paint:paint,safePoint:{})
            }
            try mask(p.final)
            for mode in ["alpha-one","alpha-quarter","width","path","blank","color"] {
                let lost=try Self.inkAP(p.final,index:7){_,resources,program in
                    if mode.hasPrefix("alpha-") {
                        let key=Data("ExtGState".utf8),name=Data("GS1".utf8)
                        var states=try syntax.dictionary(try XCTUnwrap(resources[key]))
                        var state=try syntax.dictionary(try XCTUnwrap(states[name]))
                        state[Data("CA".utf8)] = .number(mode == "alpha-one" ? "1":"0.25")
                        states[name] = .dictionary(state);resources[key] = .dictionary(states)
                    } else {
                        var text=try XCTUnwrap(String(data:program,encoding:.ascii))
                        switch mode {
                        case "width":text=text.replacingOccurrences(of:"8 w",with:"16 w")
                        case "path":text=text.replacingOccurrences(of:"40 150 m 140 150 l",with:"40 120 m 140 120 l")
                        case "blank":text=text.replacingOccurrences(of:" S",with:" n")
                        case "color":text=text.replacingOccurrences(of:"1 0 0 SC",with:"0 0 1 SC")
                        default:throw OperationError(code:.verificationFailed)
                        }
                        guard Data(text.utf8) != program else {throw OperationError(code:.verificationFailed)}
                        program=Data(text.utf8)
                    }
                }
                XCTAssertNotEqual(lost,p.final)
                try ReviewStageVerifier.inkOpacity(lost,page:1,index:7,alpha:0.5,safePoint:{})
                _ = try ReviewStageVerifier.savedPixels(lost,page:1,index:7,safePoint:{})
                let stages=try ReviewStageVerifier.recordedTracesForQualification {XCTAssertThrowsError(try mask(lost),mode)}
                XCTAssertTrue(stages.contains(.inkPixelsPassed),mode);XCTAssertTrue(stages.contains(.inkReferencePassed),mode)
                XCTAssertTrue(stages.contains(.maskGeometryFailure) || stages.contains(.maskColorFailure) || stages.contains(.maskBlankFailure),mode)
                let receipt=XCTAttachment(string:"case=\(mode); constructor=RETURN; nativeConsumer=RETURN; storedCA=0.5; literalTraces="+stages.map(\.rawValue).joined(separator:","))
                receipt.name="T041-retained-half-literal-"+mode;receipt.lifetime = .keepAlways;add(receipt)
                try mask(p.final)
            }
        }
    }
    nonisolated func testRetainedHalfOpacityOriginalRolesBindingsAndFinalConservationRefuseLoss()throws {
        try NativeExecutionLane.queue.sync {
            let p=try Self.retainedHalfProduct(),path=[PDFPoint(x:100,y:90),.init(x:100,y:110)]
            for mode in ["missing","quarter","wrong-width","wrong-profile"] {
                var original:Data
                if mode == "wrong-profile" {
                    original=try Self.inkAP(p.original,index:7){_,resources,program in
                        resources.removeValue(forKey:Data("ColorSpace".utf8))
                        program=Data("q 8 w 0 J 0 j 1 0 0 RG /GS1 gs 8 8 m 108 8 l S 8 58 m 108 58 l S Q".utf8)
                    }
                } else {
                    original=try Self.retainedHalfAnnotation(p.original){d,_ in
                        if mode == "missing" {d.removeValue(forKey:Data("CA".utf8))}
                        if mode == "quarter" {d[Data("CA".utf8)] = .number("0.25")}
                        if mode == "wrong-width" {d[Data("BS".utf8)] = .dictionary([Data("W".utf8):.number("4")])}
                    }
                }
                if mode == "quarter" || mode == "wrong-width" {
                    let read=try T035PDFSyntax(original)
                    original=try Self.inkAP(original,index:7){_,resources,program in
                        if mode == "quarter" {
                            let key=Data("ExtGState".utf8),name=Data("GS1".utf8)
                            var states=try read.dictionary(try XCTUnwrap(resources[key]))
                            var state=try read.dictionary(try XCTUnwrap(states[name]))
                            state[Data("CA".utf8)] = .number("0.25");states[name] = .dictionary(state);resources[key] = .dictionary(states)
                        } else {
                            let text=try XCTUnwrap(String(data:program,encoding:.ascii)).replacingOccurrences(of:"8 w",with:"4 w")
                            guard Data(text.utf8) != program else {throw OperationError(code:.verificationFailed)}
                            program=Data(text.utf8)
                        }
                    }
                }
                XCTAssertNotEqual(original,p.original)
                if mode != "missing" {
                    let syntax=try T035PDFSyntax(original),pages=try syntax.pageReferences(),items=try syntax.annotations(page:pages[1])
                    _ = try ReviewInkPaintStyle.original(try syntax.dictionary(items[7]),syntax:syntax,bounds:CGRect(x:32,y:92,width:116,height:66),
                        strokes:[[.init(x:40,y:100),.init(x:140,y:100)],[.init(x:40,y:150),.init(x:140,y:150)]],
                        style:try ReviewStyle(color:.init(red:1,green:0,blue:0,alpha:1),opacity:mode == "quarter" ? 0.25:0.5,width:mode == "wrong-width" ? 4:8),safePoint:{})
                }
                _ = try ReviewStageVerifier.savedPixels(original,page:1,index:7,safePoint:{})
                XCTAssertThrowsError(try Self.run(original,pages:p.pages,command:.eraseInk(pageID:p.pages[1],annotationIDs:[p.id],path:path,radius:1)),mode)
                XCTAssertThrowsError(try ReviewStageVerifier.requireRetainedInkIntermediate(p.raw,original:original,page:1,index:7,identity:p.id.uuidString,
                    retained:[[.init(x:40,y:150),.init(x:140,y:150)]],path:path,radius:1,safePoint:{}),mode)
                // A missing ORIGINAL CA may still reach the legacy opaque
                // native route; it is not credited as the new absence proof.
                // Observe/apply plus the independent final gate must refuse.
                let facts=try LDUPdfNativeStage.inspect(original,password:nil),coords=path.map{[NSNumber(value:$0.x),NSNumber(value:$0.y)]}
                var boundary="observe",outcome="RETURN"
                do {
                    let observed=try LDUPdfNativeStage.observeSDKInkErase(original,candidate:p.raw,page:1,annotationIndices:[7],path:coords,radius:1,safePoint:{true})
                    boundary="apply"
                    let final=try LDUPdfNativeStage.applySDKInkErase(original,expectedFacts:facts,candidate:p.raw,observation:observed,
                        page:1,annotationIndices:[7],path:coords,radius:1,safePoint:{true})
                    boundary="final-conservation"
                    try ReviewConservation.verifyInkErase(source:original,candidate:final,pageIndex:1,annotationIndices:[7],path:path,radius:1)
                    XCTFail("Invalid ORIGINAL accepted \(mode)")
                } catch {outcome="REFUSED at=\(boundary) code=\((error as NSError).code)"}
                let receipt=XCTAttachment(string:"original=\(mode); constructor=RETURN; originalPaint=\(mode == "missing" ? "UNADMITTED_MISSING_CA":"RETURN"); nativeConsumer=RETURN; nativeConjunction=\(outcome); intermediateException=NOT_ELIGIBLE; mask=UNRUN")
                receipt.name="T041-retained-half-original-"+mode;receipt.lifetime = .keepAlways;add(receipt)
            }
            for mode in ["missing","one","quarter","null"] {
                let lost=try Self.retainedHalfAnnotation(p.final){d,_ in
                    if mode == "missing" {d.removeValue(forKey:Data("CA".utf8))}
                    else {d[Data("CA".utf8)] = mode == "null" ? .null:.number(mode == "one" ? "1":"0.25")}
                }
                XCTAssertNotEqual(lost,p.final)
                // Same saved AP really consumes; no raster mismatch is needed
                // for independent original-metadata conservation to refuse.
                _ = try ReviewStageVerifier.savedPixels(lost,page:1,index:7,safePoint:{})
                XCTAssertThrowsError(try ReviewConservation.verifyInkErase(source:p.original,candidate:lost,pageIndex:1,
                    annotationIndices:[7],path:path,radius:1),mode)
            }
            let facts=try LDUPdfNativeStage.inspect(p.original,password:nil),coordinates=path.map{[NSNumber(value:$0.x),NSNumber(value:$0.y)]}
            let observed=try LDUPdfNativeStage.observeSDKInkErase(p.original,candidate:p.raw,page:1,annotationIndices:[7],path:coordinates,radius:1,safePoint:{true})
            for mode in ["source-bytes","candidate-bytes","page","identity-index","sweep","radius"] {
                let otherSource=mode == "source-bytes" ? ReviewFixture.pdf():p.original
                let otherCandidate=mode == "candidate-bytes" ? p.final:p.raw
                let otherPage=mode == "page" ? 0:1,indices:[NSNumber]=mode == "identity-index" ? [0]:[7]
                let otherPath:[[NSNumber]]=mode == "sweep" ? [[101,90],[101,110]]:coordinates
                XCTAssertThrowsError(try LDUPdfNativeStage.applySDKInkErase(otherSource,expectedFacts:facts,candidate:otherCandidate,
                    observation:observed,page:otherPage,annotationIndices:indices,path:otherPath,radius:mode == "radius" ? 2:1,safePoint:{true}),mode)
            }
            XCTAssertThrowsError(try Self.run(p.original,pages:p.pages,command:.eraseInk(pageID:p.pages[1],annotationIDs:[p.id],path:path,radius:1),stale:true))
            XCTAssertThrowsError(try Self.run(p.original,pages:p.pages,command:.eraseInk(pageID:p.pages[0],annotationIDs:[p.id],path:path,radius:1)))
            for mode in ["session","revision","operation","source-hash"] {
                let operation=OperationRequest(operationID:UUID(),sessionID:.init(rawValue:UUID()),expectedRevisionID:.init(rawValue:UUID()),
                    command:.review(command:.eraseInk(pageID:p.pages[1],annotationIDs:[p.id],path:path,radius:1)),idempotencyKey:UUID())
                let hash=SHA256.hash(data:p.original).map{String(format:"%02x",$0)}.joined()
                let source=WorkerSourceDescriptor(operationID:mode == "operation" ? UUID():operation.operationID,
                    sessionID:mode == "session" ? .init(rawValue:UUID()):operation.sessionID,
                    revision:.init(revisionID:mode == "revision" ? .init(rawValue:UUID()):operation.expectedRevisionID,contentHash:hash),
                    identity:.init(resourceIdentifier:Data(repeating:1,count:16),contentHash:mode == "source-hash" ? String(repeating:"0",count:64):hash),byteCount:Int64(p.original.count))
                let inspection=FoundationStageInspection(source:source,
                    permissions:.init(encrypted:false,locked:false,authenticatedRole:.none,canCopy:true,canEdit:false,canAnnotate:true,canFill:true,canSign:true,canPrint:true),
                    securityRevision:-1,authoredPermissions:(facts["authoredPermissions"] as? NSNumber)?.uint32Value ?? 0,
                    signatureCount:0,certificationPermissions:[],pageCount:p.pages.count)
                XCTAssertThrowsError(try AnnotationService.mutate(p.original,operation:operation,source:source,
                    manifest:.init(pageIDs:p.pages),inspection:inspection,safePoint:{}),mode)
            }
            // Same RAW cannot be rescued by no-change, full-removal or an
            // empty retained role; these are not this partial-erase intent.
            let noChange=try ReviewStageVerifier.recordedTracesForQualification {
                XCTAssertThrowsError(try Self.run(p.original,pages:p.pages,command:.eraseInk(pageID:p.pages[1],annotationIDs:[p.id],
                    path:[.init(x:100,y:190),.init(x:100,y:210)],radius:1)))
            }
            XCTAssertFalse(noChange.contains(.retainedIntermediatePaintEntered))
            let fullPath=[PDFPoint(x:100,y:90),.init(x:100,y:160)]
            let removal=try ReviewStageVerifier.recordedTracesForQualification {
                let product=try Self.run(p.original,pages:p.pages,command:.eraseInk(pageID:p.pages[1],annotationIDs:[p.id],path:fullPath,radius:1))
                try ReviewConservation.verifyInkErase(source:p.original,candidate:product.bytes,pageIndex:1,annotationIndices:[7],path:fullPath,radius:1)
            }
            XCTAssertFalse(removal.contains(.retainedIntermediatePaintEntered));XCTAssertTrue(removal.contains(.eraseOldAPPassed))
            XCTAssertThrowsError(try LDUPdfNativeStage.observeSDKInkErase(p.original,candidate:p.raw,page:1,annotationIndices:[],path:coordinates,radius:1,safePoint:{true}))
            for points in [[PDFPoint(x:100,y:190),.init(x:100,y:210)],[PDFPoint(x:100,y:90),.init(x:100,y:160)]] {
                let coords=points.map{[NSNumber(value:$0.x),NSNumber(value:$0.y)]}
                XCTAssertThrowsError(try LDUPdfNativeStage.observeSDKInkErase(p.original,candidate:p.raw,page:1,annotationIndices:[7],path:coords,radius:1,safePoint:{true}))
            }
            XCTAssertThrowsError(try ReviewStageVerifier.requireRetainedInkIntermediate(p.raw,original:p.original,page:1,index:7,identity:p.id.uuidString,
                retained:[],path:path,radius:1,safePoint:{}))
            XCTAssertThrowsError(try ReviewStageVerifier.requireRetainedInkIntermediate(p.raw,original:p.original,page:1,index:7,identity:UUID().uuidString,
                retained:[[.init(x:40,y:150),.init(x:140,y:150)]],path:path,radius:1,safePoint:{}))
        }
    }
    // END retained-half-opacity product qualification

    // BEGIN retained-opacity public-construction execution-only probe
    /// Execution/capture only: unsupported observations are receipts, never
    /// qualification, an expected PASS for missing CA, or a product workaround.
    nonisolated func testRetainedInkOpacityPublicConstructionProbeExecutionOnly() throws {
        try NativeExecutionLane.queue.sync {
            let bounds = CGRect(x:32,y:92,width:116,height:66)
            let strokes: [[PDFPoint]] = [
                [.init(x:40,y:100),.init(x:140,y:100)],
                [.init(x:40,y:150),.init(x:140,y:150)]
            ]
            let producers: [String] = ["plain", "public-draw-backed"]
            let alphas: [Double] = [0.5, 1.0]
            let variants: [String] = ["nil-set-CA", "nil-set-slashCA",
                "init-string-CA", "init-typed-CA", "init-string-slashCA-negative"]
            let checks: [String] = ["serializedInspection", "publicReadback", "storedOpacity",
                "storedSelection", "retainedRawAP", "requestOracle", "originalReader",
                "immutableRetainedPaint", "authoredSRGB", "nativeConsumer", "literalMask"]
            var captures: [(Data?, Double, UUID, [String:String])] = []
            func describe(_ value: Any?) -> String {
                guard let value else { return "nil" }
                return "type=\(String(reflecting:type(of:value)));value=\(String(reflecting:value))"
            }
            func failure(_ error: any Error) -> String {
                let code = (error as? OperationError).map { String(describing:$0.code) } ?? "none"
                let ns = error as NSError
                return "REFUSED type=\(String(reflecting:type(of:error)));operationCode=\(code);domain=\(ns.domain);code=\(ns.code)"
            }
            func isAlpha(_ value: Any?, _ alpha: Double) -> Bool {
                guard let number = value as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
                return number.doubleValue == alpha
            }
            func emit(_ receipt: [String:String]) throws {
                let options: JSONSerialization.WritingOptions = [.sortedKeys,.prettyPrinted]
                let data = try JSONSerialization.data(withJSONObject:receipt,options:options)
                let attachment = XCTAttachment(data:data,uniformTypeIdentifier:"public.json")
                attachment.name = "T041-retained-opacity-" + (receipt["case"] ?? "accounting")
                attachment.lifetime = .keepAlways; add(attachment)
            }

            // Phase 1 captures ALL actual SDK bytes before any saved-output
            // proof can throw. No import, patch, normalization or service call.
            for producer in producers { for alpha in alphas { for variant in variants {
                let label = "\(producer)-alpha\(alpha)-\(variant)", id = UUID()
                var receipt: [String:String] = ["case":label,"requestedAlpha":String(alpha),
                    "meaning":"execution-only; no retained qualification", "captureBoundary":"ownedInput",
                    "setterBool":"UNRUN", "nameSetterBool":"UNRUN", "firstRefusal":"none",
                    "actualUsedAP":"UNRUN", "fullRequestedUsedPaint":"UNRUN",
                    "satisfiesCurrentChecks":"UNRUN", "privateFields":"UNRUN",
                    "serializedCA":"UNRUN", "serializedCAType":"UNRUN", "standardCAPresent":"UNRUN",
                    "actualClass":"UNRUN", "constructor":"UNRUN", "withProperties":"UNRUN",
                    "savedCAExactValueEqualsRequest":"UNRUN", "publicCAEqualsRequest":"UNRUN"]
                for check in checks { receipt[check] = "UNRUN" }
                var captured: Data?
                do {
                    guard let document = PDFDocument(data:ReviewFixture.pdf()),
                          let page = document.page(at:1) else { throw OperationError(code:.invalidPDF) }
                    receipt["captureBoundary"] = "publicConstructor"
                    // Pinned PDFAnnotation.h takes nullable NSDictionary*, not
                    // a dictionary constrained to PDFAnnotationKey. Keep the
                    // two public key representations distinct at construction.
                    let properties: [AnyHashable:Any]?
                    switch variant {
                    case "init-string-CA": properties = [AnyHashable("CA"):NSNumber(value:alpha)]
                    case "init-typed-CA": properties = [AnyHashable(PDFAnnotationKey(rawValue:"CA")):NSNumber(value:alpha)]
                    case "init-string-slashCA-negative": properties = [AnyHashable("/CA"):NSNumber(value:alpha)]
                    default: properties = nil
                    }
                    receipt["withProperties"] = describe(properties)
                    receipt["withPropertiesKeyTypes"] = properties?.keys.map {
                        String(reflecting:type(of:$0.base))
                    }.sorted().joined(separator:",") ?? "nil"
                    let annotation: PDFAnnotation
                    if producer == "plain" {
                        annotation = PDFAnnotation(bounds:bounds,forType:.ink,withProperties:properties)
                    } else {
                        annotation = RetainedOpacityPublicDrawProbeAnnotation(bounds:bounds,alpha:alpha,properties:properties)
                    }
                    receipt["actualClass"] = String(reflecting:type(of:annotation))
                    receipt["constructor"] = "RETURN (public nonfailable initializer)"
                    receipt["constructorGetterCA"] = describe(annotation.value(forAnnotationKey:PDFAnnotationKey(rawValue:"CA")))
                    receipt["constructorGetterSlashCA"] = describe(annotation.value(forAnnotationKey:PDFAnnotationKey(rawValue:"/CA")))
                    receipt["captureBoundary"] = "publicConfiguration"
                    // Draw-backed metadata stays opaque, as in the retained
                    // producer; only its public draw override paints alpha.
                    annotation.color = NSColor(srgbRed:1,green:0,blue:0,alpha:producer == "plain" ? alpha:1)
                    try ReviewAssetService.addPaths(strokes,to:annotation)
                    let border = PDFBorder(); border.lineWidth = 8; annotation.border = border
                    let named = annotation.setValue(id.uuidString,forAnnotationKey:.name)
                    receipt["nameSetterBool"] = String(named)
                    if !named { receipt["firstRefusal"] = "publicNameSetter returned false (serialization still attempted)" }
                    receipt["setterBool"] = "NOT_ATTEMPTED initializer-only"
                    if variant == "nil-set-CA" || variant == "nil-set-slashCA" {
                        let key = variant == "nil-set-CA" ? "CA":"/CA"
                        let accepted = annotation.setValue(NSNumber(value:alpha),forAnnotationKey:PDFAnnotationKey(rawValue:key))
                        receipt["setterBool"] = String(accepted)
                        receipt["setterKey"] = key
                        if !accepted, receipt["firstRefusal"] == "none" {
                            receipt["firstRefusal"] = "publicSetter returned false (serialization still attempted)"
                        }
                    }
                    receipt["getterCA"] = describe(annotation.value(forAnnotationKey:PDFAnnotationKey(rawValue:"CA")))
                    receipt["getterSlashCA"] = describe(annotation.value(forAnnotationKey:PDFAnnotationKey(rawValue:"/CA")))
                    receipt["metadataColor"] = describe(annotation.color.usingColorSpace(.sRGB))
                    receipt["publicAnnotationKeyValues"] = describe(annotation.annotationKeyValues)
                    page.addAnnotation(annotation)
                    receipt["captureBoundary"] = "rawSerialization"
                    guard let raw = document.dataRepresentation() else { throw OperationError(code:.verificationFailed) }
                    captured = raw
                    add(Self.attachment(raw,"T041-retained-opacity-RAW-" + label))
                    receipt["rawByteCount"] = String(raw.count)
                    receipt["rawSHA256"] = SHA256.hash(data:raw).map { String(format:"%02x",$0) }.joined()
                    receipt["captureBoundary"] = "RAW_CAPTURED before proofs"
                    withExtendedLifetime(document) {}
                } catch {
                    receipt["captureFailure"] = failure(error)
                    if receipt["firstRefusal"] == "none" { receipt["firstRefusal"] = receipt["captureBoundary"] }
                }
                captures.append((captured,alpha,id,receipt))
            } } }

            // Phase 2 records each predicate separately. A setter refusal does
            // not predict serialized CA; a getter or declared GS is not proof
            // of effective saved paint. Existing closed readers provide that
            // proof, including explicit width, without candidate repair.
            var receipts: [[String:String]] = []
            for (raw,alpha,id,initial) in captures {
                var receipt = initial
                func observe(_ label: String, _ body: () throws -> Void) -> Bool {
                    do { try body(); receipt[label] = "RETURN"; return true }
                    catch {
                        receipt[label] = failure(error)
                        if receipt["firstRefusal"] == "none" { receipt["firstRefusal"] = label }
                        return false
                    }
                }
                if let raw {
                    var dictionary: [Data:T035PDFValue] = [:]
                    var syntax: T035PDFSyntax?
                    let inspected = observe("serializedInspection") {
                        let saved = try T035PDFSyntax(raw), pages = try saved.pageReferences()
                        guard pages.indices.contains(1) else { throw OperationError(code:.invalidPDF) }
                        let items = try saved.annotations(page:pages[1])
                        guard items.indices.contains(7) else { throw OperationError(code:.verificationFailed) }
                        dictionary = try saved.dictionary(items[7]); syntax = saved
                        func k(_ text: String) -> Data { Data(text.utf8) }
                        receipt["standardCAPresent"] = String(dictionary[k("CA")] != nil)
                        receipt["serializedCA"] = String(reflecting:dictionary[k("CA")])
                        receipt["serializedSlashCA"] = String(reflecting:dictionary[k("/CA")])
                        receipt["savedCAExactValueEqualsRequest"] = "false"
                        if case .number(let token)? = dictionary[k("CA")] {
                            receipt["serializedCANumericToken"] = token
                            receipt["savedCAExactValueEqualsRequest"] = String(try T035PDFSyntax.sameNumber(token,String(alpha)))
                        }
                        if let value = dictionary[k("CA")] {
                            receipt["serializedCAType"] = String(reflecting:value)
                            receipt["resolvedCA"] = String(reflecting:try saved.resolve(value))
                        } else { receipt["serializedCAType"] = "ABSENT (not an opacity proof for 0.5)" }
                        receipt["savedAnnotationFields"] = String(reflecting:dictionary)
                        let privateKeys = dictionary.keys.filter {
                            String(decoding:$0,as:UTF8.self).hasPrefix("AAPL:")
                        }
                        receipt["privateFields"] = String(reflecting:dictionary.filter { privateKeys.contains($0.key) })
                    }
                    _ = observe("publicReadback") {
                        guard let reopened = PDFDocument(data:raw),let page = reopened.page(at:1),
                              page.annotations.indices.contains(7) else { throw OperationError(code:.invalidPDF) }
                        let annotation = page.annotations[7]
                        let ca = annotation.value(forAnnotationKey:PDFAnnotationKey(rawValue:"CA"))
                        let slash = annotation.value(forAnnotationKey:PDFAnnotationKey(rawValue:"/CA"))
                        receipt["readbackClass"] = String(reflecting:type(of:annotation))
                        receipt["readbackCA"] = describe(ca); receipt["readbackSlashCA"] = describe(slash)
                        receipt["readbackColor"] = describe(annotation.color.usingColorSpace(.sRGB))
                        receipt["publicCAEqualsRequest"] = String(isAlpha(ca,alpha) || isAlpha(slash,alpha))
                        withExtendedLifetime(reopened) {}
                    }
                    if inspected, let saved = syntax {
                        _ = observe("actualUsedAP") {
                            func k(_ text: String) -> Data { Data(text.utf8) }
                            guard let value = dictionary[k("AP")] else { throw OperationError(code:.unsupportedContent) }
                            let ap = try saved.dictionary(value)
                            guard let normal = ap[k("N")],case .stream(let form,let encoded) = try saved.resolve(normal),
                                  let resourcesValue = form[k("Resources")] else { throw OperationError(code:.unsupportedContent) }
                            let resources = try saved.dictionary(resourcesValue)
                            let program = try saved.decodedStream(encoded,dictionary:form)
                            let attachment = XCTAttachment(data:program,uniformTypeIdentifier:"public.data")
                            attachment.name = "T041-retained-opacity-actual-AP-" + (receipt["case"] ?? "")
                            attachment.lifetime = .keepAlways; add(attachment)
                            receipt["APForm"] = String(reflecting:form)
                            receipt["APResources"] = String(reflecting:resources)
                            receipt["APDecodedProgram"] = String(decoding:program,as:UTF8.self)
                            let states: [Data:T035PDFValue]
                            if let value = resources[k("ExtGState")] { states = try saved.dictionary(value) }
                            else { states = [:] }
                            // Observe actual name/gs invocations, not merely
                            // declared resources. Effective complete paint is
                            // certified ONLY by the unchanged closed reader.
                            let tokens = try ReviewInkPaintStyle.plainPaintTokens(program,safePoint:{})
                            var uses: [String] = []
                            for (left,right) in zip(tokens,tokens.dropFirst()) {
                                if case .name(let name) = left, right == .op("gs") {
                                    guard let state = states[k(name)] else { throw OperationError(code:.unsupportedContent) }
                                    uses.append(name + "=" + String(reflecting:try saved.dictionary(state)))
                                }
                            }
                            receipt["actualGSInvocations"] = uses.isEmpty ? "none":uses.joined(separator:";")
                            receipt["actualGSMeaning"] = "observed invocations/values; full used alpha requires immutableRetainedPaint RETURN"
                        }
                        let stored = observe("storedOpacity") {
                            try ReviewStageVerifier.inkOpacity(raw,page:1,index:7,alpha:alpha,safePoint:{})
                        }
                        _ = observe("storedSelection") {
                            try ReviewStageVerifier.storedSelection(raw,page:1,index:7,id:id,subtype:"Ink",bounds:bounds)
                        }
                        _ = observe("retainedRawAP") {
                            try ReviewStageVerifier.requireRetainedInkAP(raw,page:1,index:7,identity:id.uuidString)
                        }
                        var requestPaint: ReviewInkPaintStyle?
                        let oracle = observe("requestOracle") {
                            try ReviewAdmission.strokes(strokes)
                            let style = try ReviewStyle(color:.init(red:1,green:0,blue:0,alpha:1),opacity:alpha,width:8)
                            requestPaint = ReviewInkPaintStyle(profile:.sRGBRound,style:style)
                            // Literal request geometry/style; no saved getter,
                            // AP-derived expectation or producer draw reuse.
                        }
                        let original = observe("originalReader") {
                            guard let paint = requestPaint else { throw OperationError(code:.verificationFailed) }
                            _ = try ReviewInkPaintStyle.original(dictionary,syntax:saved,bounds:bounds,
                                strokes:strokes,style:paint.style,safePoint:{})
                        }
                        let used = observe("immutableRetainedPaint") {
                            guard let paint = requestPaint else { throw OperationError(code:.verificationFailed) }
                            try paint.requireAppearance(dictionary,syntax:saved,bounds:bounds,strokes:strokes,safePoint:{})
                        }
                        receipt["fullRequestedUsedPaint"] = used ? "RETURN exact request alpha/width/color/strokes/resources":"UNPROVED (see independent refusal)"
                        let srgb = observe("authoredSRGB") {
                            try ReviewStageVerifier.authoredSRGB(raw,page:1,index:7,
                                color:.init(red:1,green:0,blue:0,alpha:alpha),safePoint:{})
                        }
                        var consumer = false, mask = false
                        // Independent literal diagnostics may still consume a
                        // captured AP whose metadata/reader check refused. A
                        // pixel match never supplies missing annotation CA.
                        if oracle, let paint = requestPaint {
                            consumer = observe("nativeConsumer") {
                                _ = try ReviewStageVerifier.savedPixels(raw,page:1,index:7,safePoint:{})
                            }
                            if consumer {
                                let traces = ReviewStageVerifier.recordedTracesForQualification {
                                    mask = observe("literalMask") {
                                        try ReviewStageVerifier.inkAppearance(raw,page:1,index:7,bounds:bounds,strokes:strokes,
                                            color:paint.style.color,width:8,opacity:alpha,paint:paint,safePoint:{})
                                    }
                                }
                                receipt["literalMaskTraces"] = traces.map(\.rawValue).joined(separator:",")
                            }
                        }
                        receipt["satisfiesCurrentChecks"] = String(stored && original && used && srgb && consumer && mask
                            && receipt["storedSelection"] == "RETURN" && receipt["retainedRawAP"] == "RETURN")
                        receipt["publicReadbackComparison"] = "separate from saved-byte checks; absent opaque CA is not explicit CA=1 preservation"
                        receipt["qualificationLimit"] = "construction checks only; no erase/import/conservation/product or task acceptance"
                    }
                }
                try emit(receipt); receipts.append(receipt)
            }
            let expectedCount = producers.count * alphas.count * variants.count
            XCTAssertEqual(captures.count,expectedCount,"execution accounting only")
            XCTAssertEqual(receipts.count,expectedCount,"every construction has an independent receipt")
            try emit(["case":"accounting", "planned":String(expectedCount),"attempted":String(captures.count),
                "rawCaptured":String(captures.filter { $0.0 != nil }.count),"receipts":String(receipts.count),
                "meaning":"PASS means execution/capture accounting only; no CA waiver or retained qualification"])
        }
    }
    // END retained-opacity public-construction execution-only probe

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
    nonisolated func testT045CalloutAppearanceLeaderFollowsRequest() throws {
        try NativeExecutionLane.queue.sync {
            let source = T039ReviewFixture.pdf(importFlags: 1)
            let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())], id = UUID()
            let straight = [PDFPoint(x: 182, y: 26), .init(x: 140, y: 40)]
            let bent = [PDFPoint(x: 18, y: 104), .init(x: 28, y: 64), .init(x: 40, y: 64)]
            func produce(_ points: [PDFPoint]?) throws -> Data {
                try Self.run(source, pages: pages, command: .addComment(pageID: pages[1], annotationID: id,
                    subtype: points == nil ? .freeText : .callout, bounds: .init(x: 40, y: 40, width: 100, height: 40),
                    contents: "Leader T045", author: "Editor", calloutPoints: points)).bytes
            }
            let missing = try produce(nil), straightOutput = try produce(straight), bentOutput = try produce(bent)
            let rightProbes = [straight[0], .init(x: 161, y: 33)]
            let leftProbes = [bent[0], .init(x: 23, y: 84), .init(x: 34, y: 64)]
            for (matching, misplaced, probes) in [(straightOutput, bentOutput, rightProbes), (bentOutput, straightOutput, leftProbes)] {
                for point in probes {
                    XCTAssertFalse(try T045CalloutLeaderRaster.hasInk(missing, id: id, near: point), "Missing control at \(point)")
                    XCTAssertFalse(try T045CalloutLeaderRaster.hasInk(misplaced, id: id, near: point), "Misplaced control at \(point)")
                    XCTAssertTrue(try T045CalloutLeaderRaster.hasInk(matching, id: id, near: point), "No leader ink at \(point)")
                }
            }
            let interior = CGRect(x: 42, y: 42, width: 96, height: 36)
            let textPixels = try T045CalloutLeaderRaster.pixels(missing, id: id, sample: interior)
            XCTAssertTrue(T045CalloutLeaderRaster.hasInk(textPixels))
            for output in [straightOutput, bentOutput] {
                XCTAssertEqual(try T045CalloutLeaderRaster.pixels(output, id: id, sample: interior), textPixels)
            }
        }
    }

    nonisolated func testT045CalloutProofRejectsMissingOrMisplacedPaintWithUnchangedCL() throws {
        try NativeExecutionLane.queue.sync {
            let source = T039ReviewFixture.pdf(importFlags: 1)
            let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())], id = UUID()
            let text = "Leader T045", author = "Editor"
            let points = [PDFPoint(x: 18, y: 104), .init(x: 28, y: 64), .init(x: 40, y: 64)]
            let metadata = try XCTUnwrap(try ReviewStageVerifier.ordinaryMetadata(kind: "callout", text: text,
                author: author, bounds: CGRect(x: 40, y: 40, width: 100, height: 40),
                callout: points.flatMap { [$0.x, $0.y] }, safePoint: {}))
            let final = try Self.run(source, pages: pages, command: .addComment(pageID: pages[1], annotationID: id,
                subtype: .callout, bounds: .init(x: 40, y: 40, width: 100, height: 40),
                contents: text, author: author, calloutPoints: points)).bytes
            func verify(_ bytes: Data) throws {
                try LDUPdfNativeStage.verifyOrdinaryReview(bytes, page: 1, annotationIndex: 5,
                    annotationID: id.uuidString, metadata: metadata, safePoint: { true })
            }
            func selected(_ bytes: Data) throws -> [Data: T035PDFValue] {
                let syntax = try T035PDFSyntax(bytes), pages = try syntax.pageReferences()
                let annotations = try syntax.annotations(page: pages[1])
                return try syntax.dictionary(XCTUnwrap(annotations.last))
            }
            func changed(_ original: String, to replacement: String) throws -> Data {
                let token = Data(original.utf8), replacementBytes = Data(replacement.utf8)
                XCTAssertEqual(token.count, replacementBytes.count)
                let range = try XCTUnwrap(final.range(of: token))
                XCTAssertNil(final.range(of: token, in: range.upperBound..<final.endIndex))
                var bytes = final
                bytes.replaceSubrange(range, with: replacementBytes)
                return bytes
            }
            try verify(final)
            let original = try selected(final), tip = points[0]
            let missing = try changed(" l S Q\nq 1 0 0 1 ", to: " l n Q\nq 1 0 0 1 ")
            let move = try XCTUnwrap(final.range(of: Data(" m ".utf8),
                in: try XCTUnwrap(final.range(of: Data("q 0 G 1 w 1 J 1 j [] 0 d ".utf8))).upperBound..<final.endIndex))
            let horizontalEnd = try XCTUnwrap(final[..<move.lowerBound].lastIndex(of: 32))
            let verticalStart = horizontalEnd + 1
            XCTAssertEqual(final[verticalStart], UInt8(ascii: "6"))
            var misplaced = final
            misplaced[verticalStart] = UInt8(ascii: "5")
            for mutant in [missing, misplaced] {
                let annotation = try selected(mutant)
                for key in ["CL", "Rect", "RD", "IT", "DA"] {
                    XCTAssertNotNil(original[Data(key.utf8)])
                    XCTAssertEqual(annotation[Data(key.utf8)], original[Data(key.utf8)])
                }
                XCTAssertFalse(try T045CalloutLeaderRaster.hasInk(mutant, id: id, near: tip))
                XCTAssertThrowsError(try verify(mutant))
            }
            XCTAssertTrue(try T045CalloutLeaderRaster.hasInk(misplaced, id: id, near: .init(x: 18, y: 94)))
        }
    }

    nonisolated func testT045OrdinaryDARequestAndFinalMismatchControls() throws {
        try NativeExecutionLane.queue.sync {
            let source = T039ReviewFixture.pdf(importFlags: 1)
            let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())], id = UUID()
            let bounds = CGRect(x: 40, y: 40, width: 100, height: 40), coordinates: [NSNumber] = [40, 40, 140, 80]
            let text = "visible T041", author = "Editor"
            let facts = try LDUPdfNativeStage.inspect(source, password: nil)
            let command = ReviewCommand.addComment(pageID: pages[1], annotationID: id, subtype: .freeText,
                bounds: .init(x: 40, y: 40, width: 100, height: 40), contents: text, author: author, calloutPoints: nil)
            func intent(_ kind: String) throws -> LDUPdfSDKReviewMetadata {
                try XCTUnwrap(try ReviewStageVerifier.ordinaryMetadata(kind: kind, text: text, author: author,
                    bounds: bounds, callout: [], safePoint: {}))
            }
            func approve(_ bytes: Data, _ metadata: LDUPdfSDKReviewMetadata) throws -> Data {
                let observation = try LDUPdfNativeStage.observeSDKReview(source, candidate: bytes, page: 1,
                    annotationID: id.uuidString, subtype: "FreeText", bounds: coordinates, metadata: metadata, safePoint: { true })
                XCTAssertTrue(observation.ordinaryAppearance)
                return try LDUPdfNativeStage.applySDKReview(source, expectedFacts: facts, candidate: bytes, observation: observation,
                    page: 1, annotationID: id.uuidString, subtype: "FreeText", bounds: coordinates, metadata: metadata, safePoint: { true })
            }
            func replaced(_ bytes: Data, _ old: String, _ new: String, occurrences: Int) throws -> Data {
                let oldBytes = Data(old.utf8), newBytes = Data(new.utf8)
                XCTAssertEqual(oldBytes.count, newBytes.count)
                var result = bytes, offset = bytes.startIndex
                for _ in 0..<occurrences {
                    let range = try XCTUnwrap(result.range(of: oldBytes, in: offset..<result.endIndex))
                    result.replaceSubrange(range, with: newBytes)
                    offset = range.upperBound
                }
                XCTAssertNil(result.range(of: oldBytes, in: offset..<result.endIndex))
                return result
            }
            let metadata = try intent("freeText")
            var captured: Data?
            let final = try Self.run(source, pages: pages, command: command, capture: { captured = $0 }).bytes
            let raw = try XCTUnwrap(captured)
            let wrongKind = try intent("textBox")
            XCTAssertThrowsError(try approve(raw, wrongKind))
            let wrongCandidateDA = try replaced(raw, "/Helvetica#232012#2320Tf#23200#2320g",
                "/Helvetica#232013#2320Tf#23200#2320g", occurrences: 2)
            XCTAssertThrowsError(try approve(wrongCandidateDA, metadata))
            let wrongCandidatePaint = try replaced(raw, "/Alternate /DeviceGray", "/Alternate /DeviceRGB ", occurrences: 1)
            XCTAssertThrowsError(try approve(wrongCandidatePaint, metadata))
            let wrongCandidateFont = try replaced(raw, "/MacRomanEncoding", "/WinAnsiEncoding ", occurrences: 1)
            XCTAssertThrowsError(try approve(wrongCandidateFont, metadata))

            func finalDA(_ bytes: Data) throws -> T035PDFValue? {
                let syntax = try T035PDFSyntax(bytes), pageRefs = try syntax.pageReferences()
                let annotations = try syntax.annotations(page: pageRefs[1])
                return try syntax.dictionary(XCTUnwrap(annotations.dropFirst(5).first))[Data("DA".utf8)]
            }
            func finalAppearance(_ bytes: Data) throws {
                try LDUPdfNativeStage.verifyOrdinaryReview(bytes, page: 1, annotationIndex: 5,
                    annotationID: id.uuidString, metadata: metadata, safePoint: { true })
            }
            try ReviewStageVerifier.verifyOrdinaryDA(finalDA(final))
            try finalAppearance(final)
            let wrongFinalDA = try replaced(final, "(/Helvetica 12 Tf 0 g)", "(/Helvetica 13 Tf 0 g)", occurrences: 1)
            XCTAssertThrowsError(try ReviewStageVerifier.verifyOrdinaryDA(finalDA(wrongFinalDA)))
            try finalAppearance(wrongFinalDA)
            let wrongFinalType = try replaced(final, "(/Helvetica 12 Tf 0 g)", "/Helvetica12Tf0g      ", occurrences: 1)
            XCTAssertThrowsError(try ReviewStageVerifier.verifyOrdinaryDA(finalDA(wrongFinalType)))
            try finalAppearance(wrongFinalType)
            let wrongFinalPaint = try replaced(final, "/Alternate /DeviceGray", "/Alternate /DeviceRGB ", occurrences: 1)
            try ReviewStageVerifier.verifyOrdinaryDA(finalDA(wrongFinalPaint))
            XCTAssertThrowsError(try finalAppearance(wrongFinalPaint))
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
// BEGIN retained-opacity public-draw probe class
/// Test-local public producer, comparable to the retained producer's opaque
/// metadata and draw-time alpha. PDFKit generates its genuine saved AP.
nonisolated private final class RetainedOpacityPublicDrawProbeAnnotation: PDFAnnotation {
    private let requestedAlpha: Double
    init(bounds: CGRect, alpha: Double, properties: [AnyHashable:Any]?) {
        requestedAlpha = alpha
        super.init(bounds:bounds,forType:.ink,withProperties:properties)
    }
    required init?(coder: NSCoder) { return nil }
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState(); defer { context.restoreGState() }
        context.clip(to:bounds)
        context.setStrokeColor(CGColor(srgbRed:1,green:0,blue:0,alpha:requestedAlpha))
        context.setLineWidth(8); context.setLineCap(.round); context.setLineJoin(.round)
        // Intentionally separate literal drawing from the independent mask's
        // request points; no production helper or candidate-derived plan.
        let heights: [CGFloat] = [100,150]
        for y in heights {
            context.beginPath(); context.move(to:CGPoint(x:40,y:y))
            context.addLine(to:CGPoint(x:140,y:y)); context.strokePath()
        }
    }
}
// END retained-opacity public-draw probe class

// BEGIN PHASE A PRACTICAL CORPUS — TEST SOURCE ONLY; parent executes after source EXIT.
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension AnnotationServiceTests {
    /// Throws a value error without registering an XCTest failure; the caller
    /// records it and only the Product-required selector emits XCTFail.
    nonisolated private static func phaseAAnnotationRequire<T>(_ value:T?)throws->T {
        guard let value else {throw OperationError(code:.verificationFailed)}
        return value
    }
    nonisolated private struct PhaseAAnnotationInput {
        let id:String
        let kind:ReviewShapeKind?
        let points:[PDFPoint]
        let strokes:[[PDFPoint]]
        let width:Double
        let color:PDFColorValue
        let author:String?
    }
    nonisolated private static func phaseAAnnotationInputs(ink:Bool)->[PhaseAAnnotationInput] {
        let red=PDFColorValue(red:1,green:0,blue:0,alpha:1)
        if ink {
            let curve:[PDFPoint]=(0..<25).map { i in
                let x=40+Double(i)*5
                return PDFPoint(x:x,y:82+Double(i*i)/32)
            }
            let three:[[PDFPoint]]=(0..<3).map { row in
                (0..<4).map { col in PDFPoint(x:40+Double(col)*35,y:82+Double(row)*34+Double(col%2)*5) }
            }
            return [
                .init(id:"ink-curve25-width2-blue",kind:nil,points:[],strokes:[curve],width:2,
                    color:.init(red:0,green:0,blue:1,alpha:1),author:"Phase A blue ink author"),
                .init(id:"ink-three-strokes12-width3-red",kind:nil,points:[],strokes:three,width:3,
                    color:red,author:"Phase A red ink author")]
        }
        let two=[PDFPoint(x:30,y:80),.init(x:180,y:90)]
        let three=[PDFPoint(x:30,y:80),.init(x:90,y:120),.init(x:180,y:90)]
        let rect=[PDFPoint(x:40,y:55),.init(x:155,y:55),.init(x:155,y:105)]
        let square=[PDFPoint(x:40,y:40),.init(x:120,y:40),.init(x:120,y:120)]
        let ellipse=[PDFPoint(x:60,y:90),.init(x:210,y:90),.init(x:210,y:150)]
        let circle=[PDFPoint(x:65,y:65),.init(x:155,y:65),.init(x:155,y:155)]
        let polygon=[PDFPoint(x:35,y:85),.init(x:105,y:155),.init(x:175,y:95),.init(x:95,y:65)]
        let polyline=[PDFPoint(x:35,y:85),.init(x:95,y:145),.init(x:145,y:75),.init(x:190,y:125)]
        let seeds:[(String,ReviewShapeKind,[PDFPoint])]=[
            ("shape-line2",.line,two),("shape-line3",.line,three),
            ("shape-arrow2",.arrow,two),("shape-arrow3",.arrow,three),
            ("shape-rectangle-xne-y-nonsquare",.rectangle,rect),("shape-rectangle-xeq-y-square",.rectangle,square),
            ("shape-ellipse-xne-y-rect",.ellipse,ellipse),("shape-ellipse-xeq-y-circle",.ellipse,circle),
            ("shape-polygon4",.polygon,polygon),("shape-polyline4",.polyline,polyline)]
        return seeds.map { .init(id:$0.0,kind:$0.1,points:$0.2,strokes:[],width:2,color:red,author:nil) }
    }
    nonisolated func testPhaseAPracticalGeometryNormalProductsRequired() {
        NativeExecutionLane.queue.sync { autoreleasepool { phaseAAnnotationCases(ink:false,requireProduct:true) } }
    }
    nonisolated func testPhaseAPracticalInkNormalProductsRequired() {
        NativeExecutionLane.queue.sync { autoreleasepool { phaseAAnnotationCases(ink:true,requireProduct:true) } }
    }
    /// Execution accounting alone may pass on explicit errors/unsupported inputs.
    nonisolated func testPhaseAPracticalAnnotationCaptureAccountingAllInputs() {
        NativeExecutionLane.queue.sync { autoreleasepool {
            phaseAAnnotationCases(ink:false,requireProduct:false)
            phaseAAnnotationCases(ink:true,requireProduct:false)
        } }
    }
    nonisolated private func phaseAAnnotationCases(ink:Bool,requireProduct:Bool) {
        let inputs=Self.phaseAAnnotationInputs(ink:ink)
        var attempted=[String](),failures=[String]()
        var outcomes=[[String:Any]]()
        for input in inputs {
            autoreleasepool {
                attempted.append(input.id)
                var r:[String:Any]=["caseID":input.id,"origin":"NORMAL_PRODUCT","normalExpectedProduct":true,
                    "accountingOnly":!requireProduct,"requestKind":input.kind?.rawValue ?? "ink",
                    "requestPoints":Self.phaseAAnnotationPoints([input.points]),"requestStrokes":Self.phaseAAnnotationPoints(input.strokes),
                    "requestRGBAWidth":[input.color.red,input.color.green,input.color.blue,input.color.alpha,input.width],
                    "firstFault":"NONE","stageReturn":false,"normalMutateAttempted":false,"erase":"ERASE_UNREACHED","hostCommit":"UNRUN_PARENT_ONLY",
                    "producerAuthorCaptured":false,"producerAuthorTiming":"existing callback AFTER serialization BEFORE candidate proof"]
                if let author=input.author {r["requestAuthorUTF16"]=Array(author.utf16).map(Int.init)}
                var source:Data?,raw:Data?,imported:Data?,product:Data?
                var rawCount=0,importedCount=0,fault:String?,producerAuthor:String?,authorCaptured=false
                var traces=[ReviewStageVerifier.Trace]()
                var phase="ORIGINAL_SETUP"
                defer {
                    Self.phaseAAnnotationFinish(&r,source:source,raw:raw,imported:imported,product:product,
                        rawCount:rawCount,importedCount:importedCount,traces:traces)
                    r["categoryDenominator"]=inputs.count
                    r["attemptOrdinal"]=attempted.count
                    phaseAAnnotationReceipt(r)
                    outcomes.append(["caseID":input.id,"normalResult":r["normalResult"] ?? "NO_RESULT_rED",
                        "stageReturn":r["stageReturn"] ?? false,"rawWasCaptured":r["rawWasCaptured"] ?? false,
                        "rawBytes":r["rawBytes"] ?? 0,"importedBytes":r["importedBytes"] ?? 0,
                        "returnedBytes":r["returnedBytes"] ?? 0,"firstFault":r["firstFault"] ?? "NONE",
                        "firstFaultPhase":r["firstFaultPhase"] ?? "NONE",
                        "successorFirstFault":r["successorFirstFault"] ?? "NONE", "erase":r["erase"] ?? "ERASE_UNREACHED"])
                    if requireProduct,let fault {failures.append(input.id+": "+fault)}
                }
                traces=ReviewStageVerifier.recordedTracesForQualification {
                    do {
                        let original=ReviewFixture.pdf();source=original
                        add(Self.attachment(original,input.id+"-SOURCE"))
                        let pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
                        let command:ReviewCommand
                        if let kind=input.kind {
                            command = .addShape(pageID:pages[1],annotationID:id,kind:kind,points:input.points,color:input.color,width:input.width)
                        } else {
                            command = .addInk(pageID:pages[1],annotationID:id,strokes:input.strokes,width:input.width,
                                color:input.color,author:try Self.phaseAAnnotationRequire(input.author))
                        }
                        let op=OperationRequest(operationID:UUID(),sessionID:.init(rawValue:UUID()),expectedRevisionID:.init(rawValue:UUID()),
                            command:.review(command:command),idempotencyKey:UUID())
                        let binding=Self.phaseAAnnotationBinding(original,operation:op)
                        let inspection=try Self.phaseAAnnotationInspection(original,source:binding,pages:pages)
                        r["operationID"]=op.operationID.uuidString;r["sessionID"]=op.sessionID.rawValue.uuidString
                        r["revisionID"]=op.expectedRevisionID.rawValue.uuidString;r["pageIDs"]=pages.map { $0.rawValue.uuidString }
                        r["selectedPageID"]=pages[1].rawValue.uuidString;r["pageIndex"]=1;r["annotationID"]=id.uuidString
                        r["resourceIdentifierHex"]=binding.identity.resourceIdentifier.map { String(format:"%02x",$0) }.joined()
                        phase="ORIGINAL_CONTEXT_ADMISSION"
                        let prepared=try ReviewInventoryReader.prepare(original,operation:op,source:binding,
                            manifest:.init(pageIDs:pages),inspection:inspection,safePoint:{})
                        let index=try Self.phaseAAnnotationRequire(prepared.document.page(at:1)).annotations.count
                        r["selectedIndex"]=index;r["sourceGeometry"]=String(describing:prepared.context.pages)
                        let originalSyntax=try T035PDFSyntax(original),originalRefs=try originalSyntax.pageReferences()
                        let originalPage=try originalSyntax.dictionary(.reference(originalRefs[1]))
                        r["originalSelectedResources"]=String(describing:originalPage[Data("Resources".utf8)])
                        r["sourceProfile"]="ReviewFixture.mixed2page.crop10,20,280,360.rotate90.retained7.InfoIDs.aliases.replies"
                        let points=input.kind == nil ? input.strokes.flatMap { $0 }:input.points
                        let padding=input.kind == .arrow ? max(input.width,8):input.width
                        let bounds=try Self.phaseAAnnotationPaddedBounds(points,padding:padding)
                        r["requestStoredBounds"]=[Double(bounds.minX),Double(bounds.minY),Double(bounds.width),Double(bounds.height)]
                        phase="NORMAL_ANNOTATION_MUTATE"
                        r["normalMutateAttempted"]=true
                        let result=try AnnotationService.mutate(original,operation:op,source:binding,
                            manifest:.init(pageIDs:pages),inspection:inspection,
                            captureCandidate:{raw=$0;rawCount+=1;self.add(Self.attachment($0,input.id+"-RAW"))},
                            captureImportedCandidate:{imported=$0;importedCount+=1;self.add(Self.attachment($0,input.id+"-IMPORTED"))},
                            captureProducerAuthor:{producerAuthor=$0;authorCaptured=true},safePoint:{})
                        product=result.bytes;r["stageReturn"]=true;phase="RETURNED_PRODUCT_REQUEST_CHECKS"
                        r["producerAuthorCaptured"]=authorCaptured;r["producerAuthorUTF16"]=producerAuthor.map {Array($0.utf16).map(Int.init)} ?? []
                        add(Self.attachment(result.bytes,input.id+"-PRODUCT-RETURN"))
                        guard result.baseRevisionID==op.expectedRevisionID,result.affectedPageID==pages[1],result.annotationID==id,
                              original==ReviewFixture.pdf() else {throw OperationError(code:.verificationFailed)}
                        try T035Conservation.verify(source:original,candidate:result.bytes,pageIndex:1,annotationIndex:index,operation:.add)
                        r["independentOriginalConservation"]="RETURNED"
                        let doc=try Self.phaseAAnnotationRequire(PDFDocument(data:result.bytes)),page=try Self.phaseAAnnotationRequire(doc.page(at:1)),a=try Self.phaseAAnnotationRequire(page.annotations.last)
                        guard doc.pageCount==2,page.annotations.count==index+1,
                              doc.page(at:0)?.annotations.count==prepared.document.page(at:0)?.annotations.count,
                              a.bounds==bounds,a.value(forAnnotationKey:.name) as? String==id.uuidString,
                              a.border.map({ Double($0.lineWidth) })==input.width,a.hasAppearanceStream,a.contents==nil,a.action==nil,
                              a.userName?.utf16.map(Int.init)==producerAuthor?.utf16.map(Int.init),authorCaptured,
                              let color=a.color.usingColorSpace(.sRGB),color.redComponent==input.color.red,
                              color.greenComponent==input.color.green,color.blueComponent==input.color.blue,color.alphaComponent==1 else {
                            throw OperationError(code:.verificationFailed)
                        }
                        if let author=input.author {
                            guard a.userName?.utf16.map(Int.init)==Array(author.utf16).map(Int.init) else {throw OperationError(code:.verificationFailed)}
                        }
                        try ReviewStageVerifier.authoredSRGB(result.bytes,page:1,index:index,color:input.color,safePoint:{})
                        if let kind=input.kind {
                            let subtype:String
                            switch kind {
                            case .line,.arrow: subtype=input.points.count==3 ? "PolyLine":"Line"
                            case .rectangle: subtype="Square"
                            case .ellipse: subtype="Circle"
                            case .polygon: subtype="Polygon"
                            case .polyline: subtype="PolyLine"
                            }
                            guard a.type==subtype else {throw OperationError(code:.verificationFailed)}
                            let syntax=try T035PDFSyntax(result.bytes),refs=try syntax.pageReferences()
                            let values=try syntax.annotations(page:refs[1]),dict=try syntax.dictionary(values[index])
                            if kind == .polygon || kind == .polyline || input.points.count==3 && (kind == .line || kind == .arrow) {
                                let actual=try syntax.array(try Self.phaseAAnnotationRequire(dict[Data("Vertices".utf8)]))
                                let intended=input.points.flatMap { [$0.x,$0.y] }
                                guard actual.count==intended.count else {throw OperationError(code:.verificationFailed)}
                                for i in intended.indices {
                                    guard case .number(let token)=actual[i],try T035PDFSyntax.sameNumber(token,String(intended[i])) else {
                                        throw OperationError(code:.verificationFailed)
                                    }
                                }
                            } else if kind == .line || kind == .arrow {
                                let actual=try syntax.array(try Self.phaseAAnnotationRequire(dict[Data("L".utf8)]))
                                let intended=input.points.flatMap { [$0.x,$0.y] }
                                guard actual.count==intended.count else {throw OperationError(code:.verificationFailed)}
                                for i in intended.indices {
                                    guard case .number(let token)=actual[i],try T035PDFSyntax.sameNumber(token,String(intended[i])) else {
                                        throw OperationError(code:.verificationFailed)
                                    }
                                }
                            }
                            try ReviewStageVerifier.shapeAppearance(result.bytes,page:1,id:id,bounds:bounds,kind:kind,
                                points:input.points,color:input.color,width:input.width,safePoint:{})
                            r["independentRequestShapeVerifier"]="RETURNED"
                        } else {
                            // Stored decimals, not reopened getter arithmetic,
                            // prove the exact request. Keep the getter result
                            // explicitly observational in the current receipt.
                            r["reopenedGetterStrokesEqualRequest"] = try Self.phaseAAnnotationSavedStrokes(a)==input.strokes
                            let genuine = PDFAnnotation(bounds:bounds,forType:.ink,withProperties:nil)
                            try ReviewAssetService.addPaths(input.strokes,to:genuine)
                            guard genuine.setValue(id.uuidString,forAnnotationKey:.name) else {throw OperationError(code:.verificationFailed)}
                            let snapshot = try ReviewAssetService.expectedInkGeometry(genuine,id:id,requestedStrokes:input.strokes)
                            try ReviewAssetService.requireStoredExpectedInk(result.bytes,page:1,index:index,expected:snapshot,safePoint:{})
                            try ReviewStageVerifier.newSelectedInk(result.bytes,page:1,index:index,id:id,bounds:bounds,strokes:input.strokes,
                                color:input.color,width:input.width,safePoint:{})
                            r["independentRequestInkVerifier"]="RETURNED"
                            phase="SUCCESSOR_COMPONENT_ERASE"
                            let eraseFault=phaseAAnnotationErase(result.bytes,pages:pages,session:op.sessionID,id:id,
                                strokes:input.strokes,caseID:input.id)
                            r["erase"]=eraseFault ?? "COMPONENT_SUCCESSOR_RETURNED"
                            if let eraseFault { r["successorFirstFault"]=eraseFault }
                            if eraseFault != nil {throw OperationError(code:.fidelityRequiresReview)}
                        }
                        r["normalResult"]="PRODUCT_RETURNED_AND_REQUEST_CHECKS_RETURNED"
                    } catch {
                        r["firstFaultPhase"]=phase
                        let message=String(describing:error);fault=message;r["firstFault"]=message;r["firstErrorCode"]=(error as? OperationError).map { String(describing:$0.code) } ?? "NON_OPERATION_ERROR"
                        r["normalResult"]=product == nil ? "ERROR_NO_PRODUCT":
                            (phase == "SUCCESSOR_COMPONENT_ERASE" ? "PRODUCT_RETURNED_BUT_SUCCESSOR_FAILED":"PRODUCT_RETURNED_BUT_REQUEST_CHECK_FAILED")
                    }
                }
                // Available even if import/refusal throws after public getter.
                r["producerAuthorCaptured"]=authorCaptured
                r["producerAuthorUTF16"]=producerAuthor.map {Array($0.utf16).map(Int.init)} ?? []
            }
        }
        XCTAssertEqual(attempted,inputs.map(\.id));XCTAssertEqual(Set(attempted).count,inputs.count)
        phaseAAnnotationReceipt(["caseID":(ink ? "ink":"shapes")+(requireProduct ? "-normal-required-summary":"-capture-accounting-summary"),
            "origin":"EXECUTION_ACCOUNTING_SUMMARY","denominator":inputs.count,"attempted":attempted.count,
            "productReturnCount":outcomes.filter { $0["stageReturn"] as? Bool == true }.count,"perInput":outcomes,
            "qualification":"NONE_GRANTED_BY_ACCOUNTING"])
        // All captures finish before failure reporting, even if the runner
        // aborts a selector on its first XCTest failure.
        if !failures.isEmpty {XCTFail(failures.joined(separator:"\n"))}
    }
    nonisolated private static func phaseAAnnotationPaddedBounds(_ points:[PDFPoint],padding:Double)throws->CGRect {
        let x=try Self.phaseAAnnotationRequire(points.map(\.x).min()),right=try Self.phaseAAnnotationRequire(points.map(\.x).max())
        let y=try Self.phaseAAnnotationRequire(points.map(\.y).min()),top=try Self.phaseAAnnotationRequire(points.map(\.y).max())
        return CGRect(x:x-padding,y:y-padding,width:right-x+2*padding,height:top-y+2*padding)
    }
    nonisolated private static func phaseAAnnotationRect(_ b:PDFRect)->CGRect { CGRect(x:b.x,y:b.y,width:b.width,height:b.height) }
    nonisolated private static func phaseAAnnotationPoints(_ strokes:[[PDFPoint]])->[[[Double]]] { strokes.map { $0.map { [$0.x,$0.y] } } }
    nonisolated private static func phaseAAnnotationBinding(_ bytes:Data,operation:OperationRequest)->WorkerSourceDescriptor {
        let digest=ellipse12Hash(bytes)
        return .init(operationID:operation.operationID,sessionID:operation.sessionID,
            revision:.init(revisionID:operation.expectedRevisionID,contentHash:digest),
            identity:.init(resourceIdentifier:Data((0..<16).map { UInt8($0) }),contentHash:digest),byteCount:Int64(bytes.count))
    }
    nonisolated private static func phaseAAnnotationInspection(_ bytes:Data,source:WorkerSourceDescriptor,pages:[PageID])throws->FoundationStageInspection {
        let facts=try LDUPdfNativeStage.inspect(bytes,password:nil)
        return .init(source:source,permissions:.init(encrypted:false,locked:false,authenticatedRole:.none,
            canCopy:true,canEdit:true,canAnnotate:true,canFill:true,canSign:true,canPrint:true),securityRevision:-1,
            authoredPermissions:(facts["authoredPermissions"] as? NSNumber)?.uint32Value ?? 0,
            signatureCount:0,certificationPermissions:[],pageCount:pages.count)
    }
    nonisolated private static func phaseAAnnotationIndependentPlacement(_ strokes:[[PDFPoint]],in b:PDFRect)throws->[[PDFPoint]] {
        let all=strokes.flatMap { $0 }
        let left=try Self.phaseAAnnotationRequire(all.map(\.x).min()),right=try Self.phaseAAnnotationRequire(all.map(\.x).max())
        let bottom=try Self.phaseAAnnotationRequire(all.map(\.y).min()),top=try Self.phaseAAnnotationRequire(all.map(\.y).max())
        let factor=min((b.width-4)/max(1,right-left),(b.height-4)/max(1,top-bottom))
        return strokes.map { stroke in stroke.map {
            PDFPoint(x:b.x+b.width/2+($0.x-(left+(right-left)/2))*factor,
                y:b.y+b.height/2+($0.y-(bottom+(top-bottom)/2))*factor)
        } }
    }
    nonisolated private static func phaseAAnnotationSavedStrokes(_ a:PDFAnnotation)throws->[[PDFPoint]] {
        try Self.phaseAAnnotationRequire(a.paths).map { path in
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
    nonisolated private func phaseAAnnotationReceipt(_ receipt:[String:Any]) {
        do {
            let bytes=try JSONSerialization.data(withJSONObject:receipt,options:[.sortedKeys,.prettyPrinted])
            let a=XCTAttachment(data:bytes,uniformTypeIdentifier:"public.json")
            a.name="PhaseA-"+(receipt["caseID"] as? String ?? "unknown")+"-receipt";a.lifetime = .keepAlways;add(a)
        } catch { XCTFail("PhaseA receipt serialization: \(error)") }
    }
    nonisolated private static func phaseAAnnotationFinish(_ r:inout [String:Any],source:Data?,raw:Data?,imported:Data?,product:Data?,
        rawCount:Int,importedCount:Int,traces:[ReviewStageVerifier.Trace]) {
        r["rawWasCaptured"]=raw != nil; r["rawCaptureCount"]=rawCount; r["importCaptureCount"]=importedCount
        for (name,data) in [("source",source),("raw",raw),("imported",imported),("returned",product)] {
            r[name+"Bytes"]=data?.count ?? 0
            if let data { r[name+"SHA256"]=ellipse12Hash(data) }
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
        r["rawSelectedObservation"]=raw.map { phaseAAnnotationObserve($0) } ?? ["availability":"UNAVAILABLE_NO_RAW"]
    }
    nonisolated private static func phaseAAnnotationObserve(_ bytes:Data)->[String:Any] {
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
            let d=try s.dictionary(try Self.phaseAAnnotationRequire(items.last))
            r["strictSelectedDictionary"]=String(describing:d)
            r["strictAPMetadata"]="AVAILABLE_DICTIONARY_ONLY"
        } catch { r["strictAPMetadata"]="UNAVAILABLE: \(error)" }
        return r
    }

    nonisolated private func phaseAAnnotationErase(_ bytes:Data,pages:[PageID],session:SessionID,id:UUID,
        strokes:[[PDFPoint]],caseID:String)->String? {
        var firstFault:String?
        let all=strokes.flatMap { $0 }
        guard let start=strokes.first?.first,let minY=all.map(\.y).min(),let maxY=all.map(\.y).max(),
              let minX=all.map(\.x).min(),let maxX=all.map(\.x).max() else { return "ERASE_INVALID_TEST_INTENT" }
        let modes=strokes.count>1 ? ["subset","all"]:["all"]
        for mode in modes {
            var r:[String:Any]=["caseID":caseID+"-erase-"+mode,"origin":"NORMAL_PRODUCT_SUCCESSOR_COMPONENT",
                "hostCommit":"UNRUN_PARENT_ONLY","firstFault":"NONE","inventory":"UNREACHED","stageReturn":false]
            var raw:Data?,imported:Data?,output:Data?
            var rawCount=0,importedCount=0
            var erasePhase="SUCCESSOR_ORIGINAL_INVENTORY"
            add(Self.attachment(bytes,caseID+"-erase-"+mode+"-SOURCE"))
            defer {
                Self.phaseAAnnotationFinish(&r,source:bytes,raw:raw,imported:imported,product:output,
                    rawCount:rawCount,importedCount:importedCount,traces:[])
                phaseAAnnotationReceipt(r)
            }
            do {
                let revision=RevisionID(rawValue:UUID())
                let path:[PDFPoint]=mode=="subset" ? [.init(x:start.x,y:start.y-1),.init(x:start.x,y:start.y+1)] :
                    [.init(x:(minX+maxX)/2,y:minY-2),.init(x:(minX+maxX)/2,y:maxY+2)]
                let command=ReviewCommand.eraseInk(pageID:pages[1],annotationIDs:[id],path:path,radius:1)
                let op=OperationRequest(operationID:UUID(),sessionID:session,expectedRevisionID:revision,
                    command:.review(command:command),idempotencyKey:UUID())
                let binding=Self.phaseAAnnotationBinding(bytes,operation:op),inspection=try Self.phaseAAnnotationInspection(bytes,source:binding,pages:pages)
                r["operationID"]=op.operationID.uuidString;r["sessionID"]=session.rawValue.uuidString
                r["revisionID"]=revision.rawValue.uuidString;r["pageID"]=pages[1].rawValue.uuidString
                r["annotationID"]=id.uuidString;r["path"]=Self.phaseAAnnotationPoints([path]);r["radius"]=1
                let prepared=try ReviewInventoryReader.prepare(bytes,operation:op,source:binding,manifest:.init(pageIDs:pages),inspection:inspection,safePoint:{})
                let record=try Self.phaseAAnnotationRequire(prepared.ink[id])
                guard record.annotation.geometry.strokes==strokes else {throw OperationError(code:.verificationFailed)}
                r["inventory"]="RETURNED"
                erasePhase="NORMAL_ERASE_MUTATE"
                let result=try AnnotationService.mutate(bytes,operation:op,source:binding,manifest:.init(pageIDs:pages),inspection:inspection,
                    captureCandidate:{raw=$0;rawCount+=1;self.add(Self.attachment($0,caseID+"-erase-"+mode+"-RAW"))},
                    captureImportedCandidate:{imported=$0;importedCount+=1;self.add(Self.attachment($0,caseID+"-erase-"+mode+"-IMPORTED"))},safePoint:{})
                output=result.bytes;r["stageReturn"]=true;erasePhase="ERASE_RETURNED_PRODUCT_CHECKS";add(Self.attachment(result.bytes,caseID+"-erase-"+mode+"-PRODUCT"))
                try ReviewConservation.verifyInkErase(source:bytes,candidate:result.bytes,pageIndex:1,
                    annotationIndices:[record.annotationIndex],path:path,radius:1)
                let doc=try Self.phaseAAnnotationRequire(PDFDocument(data:result.bytes)),page=try Self.phaseAAnnotationRequire(doc.page(at:1))
                let selected=page.annotations.first { $0.value(forAnnotationKey:.name) as? String==id.uuidString }
                if mode=="all" { guard selected==nil else {throw OperationError(code:.verificationFailed)} }
                else {
                    let retained=try Self.phaseAAnnotationRequire(selected)
                    guard try Self.phaseAAnnotationSavedStrokes(retained)==Array(strokes.dropFirst()),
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
                let readBinding=Self.phaseAAnnotationBinding(result.bytes,operation:readOp)
                let readInspection=try Self.phaseAAnnotationInspection(result.bytes,source:readBinding,pages:pages)
                r["finalInventoryOperationID"]=readOp.operationID.uuidString
                r["finalInventoryRevisionID"]=readOp.expectedRevisionID.rawValue.uuidString
                erasePhase="FINAL_SUCCESSOR_INVENTORY"
                let finalInventory=try ReviewInventoryReader.prepare(result.bytes,operation:readOp,source:readBinding,
                    manifest:.init(pageIDs:pages),inspection:readInspection,safePoint:{})
                if mode=="all" { guard finalInventory.ink[id]==nil else {throw OperationError(code:.verificationFailed)} }
                else {
                    let retainedRecord=try Self.phaseAAnnotationRequire(finalInventory.ink[id])
                    guard retainedRecord.annotation.geometry.strokes==Array(strokes.dropFirst()),
                          retainedRecord.annotation.style==record.annotation.style else {throw OperationError(code:.verificationFailed)}
                }
                r["finalInventory"]="RETURNED"
                r["conservationAndIntendedRetainedSet"]="RETURNED"
            } catch { let message=String(describing:error);r["firstFaultPhase"]=erasePhase;r["firstFault"]=message;if firstFault==nil {firstFault=mode+": "+erasePhase+": "+message} }
        }
        return firstFault
    }

}
#endif
// END PHASE A PRACTICAL CORPUS

// BEGIN PHASE B1 — SOURCE ONLY / ALL SELECTORS UNRUN.
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension AnnotationServiceTests {
    nonisolated private struct B1BoxCapture {
        let source:Data,raw:Data,final:Data
        let id:UUID,points:[PDFPoint],kind:ReviewShapeKind,author:String,bounds:CGRect
        var subtype:String {kind == .ellipse ? "Circle":"Square"}
        var metadata:LDUPdfSDKReviewMetadata {
            LDUPdfSDKReviewMetadata(boxKind:kind == .ellipse ? "ellipse":"rectangle",
                points:points.flatMap{[NSNumber(value:$0.x),NSNumber(value:$0.y)]},
                color:[1,0,0,1],width:2,producerAuthor:author)
        }
        var nativeBounds:[NSNumber] {[bounds.minX,bounds.minY,bounds.maxX,bounds.maxY].map{NSNumber(value:Double($0))}}
    }
    nonisolated private func b1Box(_ kind:ReviewShapeKind,points:[PDFPoint])throws->B1BoxCapture {
        let source=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
        let command=ReviewCommand.addShape(pageID:pages[1],annotationID:id,kind:kind,points:points,
            color:.init(red:1,green:0,blue:0,alpha:1),width:2)
        let op=OperationRequest(operationID:UUID(),sessionID:.init(rawValue:UUID()),expectedRevisionID:.init(rawValue:UUID()),
            command:.review(command:command),idempotencyKey:UUID())
        let binding=Self.phaseAAnnotationBinding(source,operation:op)
        var raw:Data?,author:String?
        let result=try AnnotationService.mutate(source,operation:op,source:binding,manifest:.init(pageIDs:pages),
            inspection:Self.phaseAAnnotationInspection(source,source:binding,pages:pages),
            captureCandidate:{raw=$0},captureProducerAuthor:{author=$0},safePoint:{})
        XCTAssertEqual(result.annotationID,id);XCTAssertEqual(result.baseRevisionID,op.expectedRevisionID)
        XCTAssertEqual(result.affectedPageID,pages[1]);XCTAssertEqual(source,ReviewFixture.pdf())
        try T035Conservation.verify(source:source,candidate:result.bytes,pageIndex:1,annotationIndex:7,operation:.add)
        return B1BoxCapture(source:source,raw:try XCTUnwrap(raw),final:result.bytes,id:id,points:points,kind:kind,
            author:try XCTUnwrap(author),bounds:try Self.phaseAAnnotationPaddedBounds(points,padding:2))
    }
    /// All 15 equivalence partitions of Width,Height,Y,X, for both independent
    /// kind intents. Generated geometry is absent from the Phase A seeds.
    nonisolated func testB1BoxAllGeometryRolePartitionsRequireNormalProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            var partitions=[[Int]]()
            func visit(_ labels:[Int]) {
                if labels.count==4 {partitions.append(labels);return}
                for next in 0...((labels.max() ?? -1)+1) {visit(labels+[next])}
            }
            visit([0]);XCTAssertEqual(partitions.count,15)
            for kind in [ReviewShapeKind.rectangle,.ellipse] {
                for labels in partitions {
                    let roles=labels.map{40+Double($0)*20},w=roles[0],h=roles[1],y=roles[2],x=roles[3]
                    let points=[PDFPoint(x:x+2,y:y+2),.init(x:x+w-2,y:y+2),.init(x:x+w-2,y:y+h-2)]
                    let p=try b1Box(kind,points:points)
                    let saved=try XCTUnwrap(PDFDocument(data:p.final)?.page(at:1)?.annotations.last)
                    XCTAssertEqual(saved.bounds,p.bounds);XCTAssertEqual(saved.type,p.subtype)
                    XCTAssertEqual(saved.userName?.utf16.map(Int.init),Array(p.author.utf16).map(Int.init))
                    try ReviewStageVerifier.shapeAppearance(p.final,page:1,id:p.id,bounds:p.bounds,kind:kind,points:points,
                        color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{})
                }
            }
        } }
    }
    /// Controls are attributed to exact raw/profile closure, never to pixels.
    /// Each constructor and the same genuine normal positive must return first.
    nonisolated func testB1BoxPrivatePhysicalAndImmutableIntentPairs()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            for kind in [ReviewShapeKind.rectangle,.ellipse] {
                let p=try b1Box(kind,points:[.init(x:40,y:55),.init(x:155,y:55),.init(x:155,y:105)])
                let facts=try LDUPdfNativeStage.inspect(p.source,password:nil),metadata=p.metadata
                func apply(_ raw:Data,_ intent:LDUPdfSDKReviewMetadata)throws->Data {
                    let observed=try LDUPdfNativeStage.observeSDKReview(p.source,candidate:raw,page:1,annotationID:p.id.uuidString,
                        subtype:p.subtype,bounds:p.nativeBounds,metadata:intent,safePoint:{true})
                    return try LDUPdfNativeStage.applySDKReview(p.source,expectedFacts:facts,candidate:raw,observation:observed,
                        page:1,annotationID:p.id.uuidString,subtype:p.subtype,bounds:p.nativeBounds,metadata:intent,safePoint:{true})
                }
                _ = try apply(p.raw,metadata)
                for mode in ["real-bits","bool-for-real","UID-width","UID-merge","unused-null","private-author","private-class","root-key"] {
                    let changed=try MeasuredGateFixture.changingBinaryArchive(p.raw){bytes in
                        func integer(_ at:Int,_ count:Int)->Int {bytes[at..<(at+count)].reduce(0){($0<<8)|Int($1)}}
                        let ow=Int(bytes[bytes.count-26]),count=integer(bytes.count-24,8),table=integer(bytes.count-8,8)
                        let offsets=(0..<count).map{integer(table+$0*ow,ow)}
                        func token(_ body:[UInt8])throws->Int {
                            try XCTUnwrap(offsets.first { at in
                                let end=offsets.first(where:{$0>at}) ?? table
                                return bytes.subdata(in:at..<end)==Data(body)
                            })
                        }
                        switch mode {
                        case "real-bits","bool-for-real":
                            let at=try token([0x23,0x40,0x5d,0xc0,0,0,0,0,0]) // REAL64 119, independently requested width.
                            if mode=="real-bits" {bytes[at+8]=1} else {bytes[at]=9}
                        case "UID-width":let at=try token([0x80,0]);bytes[at]=0x81
                        case "UID-merge":let at=try token([0x80,10]);bytes[at+1]=11
                        case "unused-null":
                            let booleans=offsets.filter{bytes[$0]==9};let at=try XCTUnwrap(booleans.dropFirst().first);bytes[at]=0
                        case "private-author":
                            let at=try XCTUnwrap(bytes.range(of:Data(p.author.utf8)));bytes[at.lowerBound] ^= 1
                        case "private-class":
                            let label=kind == .ellipse ? "AKOvalAnnotation":"AKRectAnnotation"
                            let at=try XCTUnwrap(bytes.range(of:Data(label.utf8)));bytes[at.lowerBound]=66
                        default:
                            let at=try XCTUnwrap(bytes.range(of:Data("rectangle".utf8)))
                            bytes[at.lowerBound]=82
                        }
                    }
                    XCTAssertNotEqual(changed,p.raw,mode)
                    XCTAssertThrowsError(try apply(changed,metadata),mode)
                }
                let points=p.points.flatMap{[NSNumber(value:$0.x),NSNumber(value:$0.y)]}
                let wrongKind=LDUPdfSDKReviewMetadata(boxKind:kind == .ellipse ? "rectangle":"ellipse",points:points,
                    color:[1,0,0,1],width:2,producerAuthor:p.author)
                let wrongAuthor=LDUPdfSDKReviewMetadata(boxKind:kind == .ellipse ? "ellipse":"rectangle",points:points,
                    color:[1,0,0,1],width:2,producerAuthor:p.author+" altered")
                let boolPoint=LDUPdfSDKReviewMetadata(boxKind:kind == .ellipse ? "ellipse":"rectangle",points:[NSNumber(value:true)]+Array(points.dropFirst()),
                    color:[1,0,0,1],width:2,producerAuthor:p.author)
                for bad in [wrongKind,wrongAuthor,boolPoint] {XCTAssertThrowsError(try apply(p.raw,bad))}
                let observed=try LDUPdfNativeStage.observeSDKReview(p.source,candidate:p.raw,page:1,annotationID:p.id.uuidString,
                    subtype:p.subtype,bounds:p.nativeBounds,metadata:metadata,safePoint:{true})
                XCTAssertThrowsError(try LDUPdfNativeStage.applySDKReview(p.source,expectedFacts:facts,candidate:p.raw,observation:observed,
                    page:1,annotationID:p.id.uuidString,subtype:p.subtype,bounds:p.nativeBounds,metadata:wrongAuthor,safePoint:{true}))
            }
        } }
    }
    nonisolated func testB1BoxMetadataCopiesScalarArraysBeforeObservation()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let p=try b1Box(.rectangle,points:[.init(x:40,y:55),.init(x:155,y:55),.init(x:155,y:105)])
            var points=p.points.flatMap{[NSNumber(value:$0.x),NSNumber(value:$0.y)]},color:[NSNumber]=[1,0,0,1]
            let frozen=LDUPdfSDKReviewMetadata(boxKind:"rectangle",points:points,color:color,width:2,producerAuthor:p.author)
            points[0]=999;color[0]=0
            XCTAssertEqual(frozen.shapePoints?.first?.doubleValue,40);XCTAssertEqual(frozen.shapeColor?.first?.doubleValue,1)
            let observed=try LDUPdfNativeStage.observeSDKReview(p.source,candidate:p.raw,page:1,annotationID:p.id.uuidString,
                subtype:p.subtype,bounds:p.nativeBounds,metadata:frozen,safePoint:{true})
            _ = try LDUPdfNativeStage.applySDKReview(p.source,expectedFacts:LDUPdfNativeStage.inspect(p.source,password:nil),candidate:p.raw,
                observation:observed,page:1,annotationID:p.id.uuidString,subtype:p.subtype,bounds:p.nativeBounds,metadata:p.metadata,safePoint:{true})
        } }
    }
}
#endif
// END PHASE B1

// BEGIN PHASE B2 — EXECUTION ONLY / UNQUALIFIED; parent runs after source EXIT.
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension AnnotationServiceTests {
    nonisolated private struct B2Scalar: Encodable, Sendable {
        let value: Double
        let hexBits: String
        init(_ value: Double) {
            self.value = value
            hexBits = String(format: "%016llx", value.bitPattern)
        }
    }
    nonisolated private struct B2Point: Encodable, Sendable {
        let x: B2Scalar, y: B2Scalar
        init(_ point: PDFPoint) { x = .init(point.x); y = .init(point.y) }
    }
    nonisolated private struct B2Path: Encodable, Sendable {
        let elementKinds: [Int]
        let localNativeGetter: [B2Point]?
        let globalComputedKnownArithmetic: [B2Point]?
        init(_ path: ReviewAssetService.InkPathObservation.Path, bounds: [Double]) {
            elementKinds = path.elementKinds
            localNativeGetter = path.localPoints?.map { B2Point($0) }
            // Derived values are labelled arithmetic, never a native getter or oracle.
            globalComputedKnownArithmetic = path.localPoints?.map {
                B2Point(.init(x: $0.x + bounds[4], y: $0.y + bounds[5]))
            }
        }
    }
    nonisolated private struct B2Difference: Encodable, Sendable {
        let pathIndex: Int, pointIndex: Int?
        let kind: String
    }
    nonisolated private struct B2Pair: Encodable, Sendable {
        let sourceOfObservation = "NativeGetter"
        let site = "expectedObjectInkPaths.getterDiagnosticAfterExactStoredProof"
        let pageIndex: Int, annotationIndex: Int
        let boundsOrder = ["originX","originY","width","height","minX","minY","maxX","maxY"]
        let savedBoundsNativeGetter: [B2Scalar], producerBoundsNativeGetter: [B2Scalar]
        let savedPathCount: Int?, producerPathCount: Int?
        let savedPointCounts: [Int?]?, producerPointCounts: [Int?]?
        let saved: [B2Path]?, producer: [B2Path]?
        let firstDifferenceIndex: B2Difference?, firstBitDifferenceIndex: B2Difference?
        init(_ value: ReviewAssetService.InkPathObservation) {
            pageIndex = value.pageIndex; annotationIndex = value.annotationIndex
            savedBoundsNativeGetter = value.savedBounds.map { B2Scalar($0) }
            producerBoundsNativeGetter = value.producerBounds.map { B2Scalar($0) }
            savedPathCount = value.saved?.count; producerPathCount = value.producer?.count
            savedPointCounts = value.saved?.map { $0.localPoints?.count }
            producerPointCounts = value.producer?.map { $0.localPoints?.count }
            saved = value.saved?.map { B2Path($0, bounds: value.savedBounds) }
            producer = value.producer?.map { B2Path($0, bounds: value.producerBounds) }
            firstDifferenceIndex = AnnotationServiceTests.phaseB2FirstDifference(value, bits: false)
            firstBitDifferenceIndex = AnnotationServiceTests.phaseB2FirstDifference(value, bits: true)
        }
    }
    nonisolated private static func phaseB2FirstDifference(_ value: ReviewAssetService.InkPathObservation,
                                                          bits: Bool) -> B2Difference? {
        guard let saved = value.saved, let producer = value.producer else {
            return .init(pathIndex: 0, pointIndex: nil, kind: "pathsUnavailable")
        }
        if saved.count != producer.count {
            return .init(pathIndex: min(saved.count, producer.count), pointIndex: nil, kind: "pathCount")
        }
        for index in 0..<min(saved.count, producer.count) {
            guard let left = saved[index].localPoints, let right = producer[index].localPoints else {
                return .init(pathIndex: index, pointIndex: nil, kind: "unsupportedPrimitive")
            }
            // Match the existing guard order: count equality precedes coordinate equality.
            if left.count != right.count { return .init(pathIndex: index, pointIndex: nil, kind: "pointCount") }
            for point in left.indices {
                let differs = bits ? (left[point].x.bitPattern != right[point].x.bitPattern || left[point].y.bitPattern != right[point].y.bitPattern) :
                    (left[point].x != right[point].x || left[point].y != right[point].y)
                if differs { return .init(pathIndex: index, pointIndex: point, kind: "coordinate") }
            }
        }
        return nil
    }
    nonisolated private struct B2Bytes: Encodable, Sendable {
        let byteCount: Int
        let sha256: String?
        init(_ bytes: Data?) {
            byteCount = bytes?.count ?? 0
            sha256 = bytes.map { AnnotationServiceTests.ellipse12Hash($0) }
        }
    }
    nonisolated private struct B2Receipt: Encodable, Sendable {
        let caseID = "ink-curve25-width2-blue"
        let qualification = "EXECUTION_ONLY_NO_FEATURE_ACCEPTANCE"
        let sourceProfile = "ReviewFixture.mixed2page.crop10,20,280,360.rotate90.retained7.InfoIDs.aliases.replies"
        let source: B2Bytes, raw: B2Bytes, imported: B2Bytes, lastStage: B2Bytes, product: B2Bytes
        let rawCaptureCount: Int, importedCaptureCount: Int
        let normalMutateAttempted: Bool, actualAttemptedData: Bool, stageReturn: Bool
        let normalResult: String, firstFaultPhase: String, errorCode: String?, lastStageOrigin: String
        let currentRequestStrokes: [[B2Point]], currentRequestBounds: [B2Scalar]
        let operationID: UUID, sessionID: UUID, revisionID: UUID, pageIDs: [UUID], annotationID: UUID
        let selectedIndex: Int?
        let trace: [String], lastObservedGate: String
        let priorNativeLiteralMatchReturned: Bool
        let pairs: [B2Pair]
    }
    /// Current source must return a genuine Product through the exact stored
    /// path proof. The archived B2 refusal receipt remains historical. This
    /// selector still grants no whole-task/native-worker acceptance.
    nonisolated func testPhaseB2Ink25BluePathPairsExecutionOnlyUnqualified() {
        NativeExecutionLane.queue.sync { autoreleasepool {
            let source = ReviewFixture.pdf()
            let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())], id = UUID()
            let operationID = UUID(), sessionID = SessionID(rawValue: UUID()), revisionID = RevisionID(rawValue: UUID())
            var raw: Data?, imported: Data?, product: Data?
            var rawCount = 0, importedCount = 0, selectedIndex: Int?
            var attempted = false, errorCode: OperationErrorCode?
            var phase = "ORIGINAL_SETUP", faultPhase = "NONE"
            var requestStrokes = [[B2Point]](), requestBounds = [B2Scalar]()
            var observations = [ReviewAssetService.InkPathObservation]()
            let traces = ReviewStageVerifier.recordedTracesForQualification {
                ReviewAssetService.observingInkPathsForQualification({ observations.append($0) }) {
                    do {
                        let input = try Self.phaseAAnnotationRequire(Self.phaseAAnnotationInputs(ink: true).first { $0.id == "ink-curve25-width2-blue" })
                        requestStrokes = input.strokes.map { $0.map { B2Point($0) } }
                        let bounds = try Self.phaseAAnnotationPaddedBounds(input.strokes.flatMap { $0 }, padding: input.width)
                        requestBounds = [bounds.origin.x,bounds.origin.y,bounds.width,bounds.height].map { B2Scalar(Double($0)) }
                        let command = ReviewCommand.addInk(pageID: pages[1], annotationID: id, strokes: input.strokes,
                            width: input.width, color: input.color, author: try Self.phaseAAnnotationRequire(input.author))
                        let op = OperationRequest(operationID: operationID, sessionID: sessionID, expectedRevisionID: revisionID,
                            command: .review(command: command), idempotencyKey: UUID())
                        let binding = Self.phaseAAnnotationBinding(source, operation: op)
                        let inspection = try Self.phaseAAnnotationInspection(source, source: binding, pages: pages)
                        phase = "ORIGINAL_CONTEXT_ADMISSION"
                        let prepared = try ReviewInventoryReader.prepare(source, operation: op, source: binding,
                            manifest: .init(pageIDs: pages), inspection: inspection, safePoint: {})
                        selectedIndex = try Self.phaseAAnnotationRequire(prepared.document.page(at: 1)).annotations.count
                        phase = "NORMAL_ANNOTATION_MUTATE"; attempted = true
                        let result = try AnnotationService.mutate(source, operation: op, source: binding,
                            manifest: .init(pageIDs: pages), inspection: inspection,
                            captureCandidate: { raw = $0; rawCount += 1 },
                            captureImportedCandidate: { imported = $0; importedCount += 1 }, safePoint: {})
                        product = result.bytes
                    } catch {
                        faultPhase = phase
                        errorCode = (error as? OperationError)?.code
                    }
                }
            }
            let pairs = observations.map { B2Pair($0) }
            let lastStage = product ?? imported ?? raw
            let receipt = B2Receipt(source: .init(source), raw: .init(raw), imported: .init(imported),
                lastStage: .init(lastStage), product: .init(product), rawCaptureCount: rawCount, importedCaptureCount: importedCount,
                normalMutateAttempted: attempted, actualAttemptedData: attempted && rawCount > 0 && importedCount > 0,
                stageReturn: product != nil, normalResult: product == nil ? "ERROR_NO_PRODUCT" : "PRODUCT_RETURNED_CURRENT_SOURCE",
                firstFaultPhase: faultPhase, errorCode: errorCode.map { String(describing: $0) },
                lastStageOrigin: product != nil ? "product" : (imported != nil ? "imported" : (raw != nil ? "raw" : "unavailable")),
                currentRequestStrokes: requestStrokes, currentRequestBounds: requestBounds, operationID: operationID,
                sessionID: sessionID.rawValue, revisionID: revisionID.rawValue, pageIDs: pages.map { $0.rawValue }, annotationID: id,
                selectedIndex: selectedIndex, trace: traces.map { $0.rawValue }, lastObservedGate: traces.last?.rawValue ?? "NONE",
                priorNativeLiteralMatchReturned: traces.contains(.newInkLiteralPassed), pairs: pairs)
            // Capture this source's actual result before asserting its current
            // Product contract. Historical B2 refusal receipts stay unchanged.
            for (name, bytes) in [("SOURCE", Optional(source)), ("RAW", raw), ("IMPORTED", imported), ("LAST-STAGE", lastStage)] {
                if let bytes { add(Self.attachment(bytes, "PhaseB2-ink25-" + name)) }
            }
            do {
                let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
                let attachment = XCTAttachment(data: try encoder.encode(receipt), uniformTypeIdentifier: "public.json")
                attachment.name = "PhaseB2-ink25-path-pairs-ExecutionOnlyUnqualified"; attachment.lifetime = .keepAlways; add(attachment)
            } catch { XCTFail("B2 owned-fixture receipt encoding failed") }
            XCTAssertTrue(receipt.actualAttemptedData)
            XCTAssertGreaterThan(raw?.count ?? 0, 0); XCTAssertGreaterThan(imported?.count ?? 0, 0)
            XCTAssertEqual(rawCount, 1); XCTAssertEqual(importedCount, 1)
            XCTAssertNotNil(product); XCTAssertNil(errorCode)
            XCTAssertEqual(faultPhase, "NONE")
            XCTAssertTrue(traces.contains(.inkExpectedStoredPassed))
            XCTAssertTrue(traces.contains(.semanticPassed))
            XCTAssertTrue(receipt.priorNativeLiteralMatchReturned)
            XCTAssertEqual(pairs.count, 1)
            for pair in pairs {
                XCTAssertEqual(pair.pageIndex, 1); XCTAssertEqual(Optional(pair.annotationIndex), selectedIndex)
                XCTAssertGreaterThan(pair.savedPathCount ?? 0, 0); XCTAssertGreaterThan(pair.producerPathCount ?? 0, 0)
                XCTAssertEqual(pair.savedPathCount, pair.producerPathCount)
                XCTAssertEqual(pair.savedPointCounts, pair.producerPointCounts)
                XCTAssertTrue(pair.savedPointCounts?.allSatisfy { ($0 ?? 0) > 0 } == true)
                XCTAssertTrue(pair.producerPointCounts?.allSatisfy { ($0 ?? 0) > 0 } == true)
                XCTAssertEqual(pair.firstDifferenceIndex?.kind, "coordinate")
            }
        } }
    }
}
#endif
// END PHASE B2

// Finish candidate: SOURCE PREPARED / UNRUN. Parent owns native execution.
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension AnnotationServiceTests {
    nonisolated private struct FinishInkPair {
        let source: Data, final: Data, raw: Data
        let expected: PDFAnnotation
        let geometry: ReviewAssetService.ExpectedInkGeometry
        let index: Int
    }
    /// Separate genuine expected object, built from the request before normal
    /// service serialization. Neither imported nor reopened paths are inputs.
    nonisolated private func finishInkPair(strokes: [[PDFPoint]], width: Double = 2) throws -> FinishInkPair {
        let original = ReviewFixture.pdf(), pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())], id = UUID()
        let color = PDFColorValue(red: 0, green: 0, blue: 1, alpha: 1)
        let box = try Self.phaseAAnnotationPaddedBounds(strokes.flatMap { $0 }, padding: width)
        let expected = PDFAnnotation(bounds: box, forType: .ink, withProperties: nil)
        try ReviewAssetService.addPaths(strokes, to: expected)
        expected.userName = "Reviewer"; expected.color = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        let border = PDFBorder(); border.lineWidth = width; expected.border = border
        expected.modificationDate = nil; expected.shouldDisplay = true; expected.shouldPrint = true
        guard expected.setValue(id.uuidString, forAnnotationKey: .name) else { throw OperationError(code: .verificationFailed) }
        let frozen = try ReviewAssetService.expectedInkGeometry(expected, id: id, requestedStrokes: strokes)
        let op = OperationRequest(operationID: UUID(), sessionID: .init(rawValue: UUID()), expectedRevisionID: .init(rawValue: UUID()),
            command: .review(command: .addInk(pageID: pages[1], annotationID: id, strokes: strokes,
                width: width, color: color, author: "Reviewer")), idempotencyKey: UUID())
        let source = Self.phaseAAnnotationBinding(original, operation: op)
        let inspection = try Self.phaseAAnnotationInspection(original, source: source, pages: pages)
        let prepared = try ReviewInventoryReader.prepare(original, operation: op, source: source,
            manifest: .init(pageIDs: pages), inspection: inspection, safePoint: {})
        let index = try XCTUnwrap(prepared.document.page(at: 1)).annotations.count
        var raw: Data?
        let result = try AnnotationService.mutate(original, operation: op, source: source, manifest: .init(pageIDs: pages),
            inspection: inspection, captureCandidate: { raw = $0 }, safePoint: {})
        XCTAssertEqual(result.baseRevisionID, op.expectedRevisionID); XCTAssertEqual(result.affectedPageID, pages[1])
        XCTAssertEqual(result.annotationID, id)
        try T035Conservation.verify(source: original, candidate: result.bytes, pageIndex: 1, annotationIndex: index, operation: .add)
        return .init(source: original, final: result.bytes, raw: try XCTUnwrap(raw), expected: expected, geometry: frozen, index: index)
    }
    nonisolated private static func finishSelectedInkMutation(_ pair: FinishInkPair,
        change: (inout [Data: T035PDFValue]) throws -> Void) throws -> Data {
        try ReviewFixture.mutate(pair.final) { syntax, objects, _ in
            let pages = try syntax.pageReferences(), items = try syntax.annotations(page: pages[1])
            guard case .reference(let ref) = items[pair.index] else { throw OperationError(code: .verificationFailed) }
            var d = try syntax.dictionary(.reference(ref)); try change(&d); objects[ref] = .dictionary(d)
        }
    }
    nonisolated private static func finishInkAP(_ bytes: Data, index: Int) throws -> T035PDFValue {
        let syntax = try T035PDFSyntax(bytes), pages = try syntax.pageReferences(), items = try syntax.annotations(page: pages[1])
        let selected = try syntax.dictionary(items[index]), ap = try syntax.dictionary(try XCTUnwrap(selected[Data("AP".utf8)]))
        return try syntax.resolve(try XCTUnwrap(ap[Data("N".utf8)]))
    }
    nonisolated func testFinishInkExactStored25BlueNormalProduct() throws {
        try NativeExecutionLane.queue.sync { try autoreleasepool {
            let input = try XCTUnwrap(Self.phaseAAnnotationInputs(ink: true).first { $0.id == "ink-curve25-width2-blue" })
            let pair = try finishInkPair(strokes: input.strokes)
            let trace = try ReviewStageVerifier.recordedTracesForQualification {
                try ReviewAssetService.verifySaved(pair.final, pageIndex: 1, index: pair.index, expected: pair.expected,
                    annotationID: pair.geometry.annotationID, expectedInk: pair.geometry, safePoint: {})
            }
            XCTAssertTrue(trace.contains(.inkExpectedStoredEntered)); XCTAssertTrue(trace.contains(.inkExpectedStoredPassed))
            XCTAssertTrue(trace.contains(.newInkUsedPaintPassed)); XCTAssertTrue(trace.contains(.newInkLiteralPassed))
            XCTAssertTrue(trace.contains(.semanticStoredPassed)); XCTAssertTrue(trace.contains(.semanticPassed))
            add(Self.attachment(pair.source, "Finish-ink25-SOURCE")); add(Self.attachment(pair.raw, "Finish-ink25-RAW"))
            add(Self.attachment(pair.final, "Finish-ink25-PRODUCT"))
        } }
    }
    nonisolated func testFinishInkExactStoredDecimalTypeOrderIdentityBoundsControls() throws {
        try NativeExecutionLane.queue.sync { try autoreleasepool {
            let input = try XCTUnwrap(Self.phaseAAnnotationInputs(ink: true).first { $0.id == "ink-curve25-width2-blue" })
            let pair = try finishInkPair(strokes: input.strokes)
            func proof(_ bytes: Data) throws {
                try ReviewAssetService.requireStoredExpectedInk(bytes, page: 1, index: pair.index, expected: pair.geometry, safePoint: {})
            }
            try proof(pair.final)
            let originalAP = try Self.finishInkAP(pair.final, index: pair.index)
            for mode in ["distinct-decimal", "bool-coordinate", "name-coordinate", "indirect-coordinate", "short-point-count",
                         "extra-point-count", "extra-path", "path-not-array", "reverse-points", "swap-xy", "identity", "swapped-identity", "bounds", "bool-bounds", "subtype"] {
                let changed = try Self.finishSelectedInkMutation(pair) { d in
                    let inkKey = Data("InkList".utf8)
                    guard case .array(var paths)? = d[inkKey], case .array(var points) = paths[0] else {
                        throw OperationError(code: .verificationFailed)
                    }
                    switch mode {
                    case "identity": d[Data("NM".utf8)] = .string(Data(UUID().uuidString.utf8))
                    case "swapped-identity": d[Data("NM".utf8)] = .string(Data("41000000-0000-0000-0000-000000000001".utf8))
                    case "subtype": d[Data("Subtype".utf8)] = .name(Data("Line".utf8))
                    case "bounds", "bool-bounds":
                        guard case .array(var b)? = d[Data("Rect".utf8)] else { throw OperationError(code: .verificationFailed) }
                        b[0] = mode == "bounds" ? .number("38.00000000000000001") : .boolean(true)
                        d[Data("Rect".utf8)] = .array(b)
                    default:
                        switch mode {
                        case "distinct-decimal":
                            // Point13 y: genuine request/stored=87.28125. AP
                            // stays exact; an SDK getter is never this oracle.
                            points[27] = .number("87.28125000000001")
                        case "bool-coordinate": points[27] = .boolean(true)
                        case "name-coordinate": points[27] = .name(Data("87.28125".utf8))
                        case "indirect-coordinate": points[27] = .reference(.init(object: 1, generation: 0))
                        case "short-point-count": points.removeLast(2)
                        case "extra-point-count": points += Array(points.suffix(2))
                        case "reverse-points":
                            points = stride(from: points.count - 2, through: 0, by: -2).flatMap { [points[$0], points[$0+1]] }
                        case "swap-xy": points.swapAt(26, 27)
                        case "extra-path": paths.append(paths[0])
                        case "path-not-array": paths[0] = .boolean(false)
                        default: throw OperationError(code: .verificationFailed)
                        }
                        if mode != "path-not-array" { paths[0] = .array(points) }
                        d[inkKey] = .array(paths)
                    }
                }
                XCTAssertNotEqual(changed, pair.final, mode)
                XCTAssertEqual(try Self.finishInkAP(changed, index: pair.index), originalAP, "AP must stay unchanged: " + mode)
                // Raw lexical proof is called directly to attribute refusal;
                // full saved verification is an additional independent check.
                let trace = try ReviewStageVerifier.recordedTracesForQualification {
                    XCTAssertThrowsError(try proof(changed), mode)
                }
                XCTAssertTrue(trace.contains(.inkExpectedStoredEntered), mode)
                XCTAssertFalse(trace.contains(.inkExpectedStoredPassed), mode)
                XCTAssertThrowsError(try ReviewAssetService.verifySaved(changed, pageIndex: 1, index: pair.index,
                    expected: pair.expected, annotationID: pair.geometry.annotationID, expectedInk: pair.geometry, safePoint: {}), mode)
                add(Self.attachment(changed, "Finish-ink25-refusal-" + mode))
            }
            // Exact decimal *value* scope models integer and real numeric
            // spellings; it grants neither lexical conservation nor bool-as-1.
            let equivalent = try Self.finishSelectedInkMutation(pair) { d in
                guard case .array(var paths)? = d[Data("InkList".utf8)], case .array(var coordinates) = paths[0],
                      case .number(let n) = coordinates[0] else { throw OperationError(code: .verificationFailed) }
                coordinates[0] = .number(n.contains(".") ? n + "0" : n + ".0")
                paths[0] = .array(coordinates); d[Data("InkList".utf8)] = .array(paths)
            }
            try proof(equivalent)
            try ReviewAssetService.verifySaved(equivalent, pageIndex: 1, index: pair.index,
                expected: pair.expected, annotationID: pair.geometry.annotationID, expectedInk: pair.geometry, safePoint: {})
            try proof(pair.final)
        } }
    }
    nonisolated func testFinishInkGenuineSnapshotAndPathKindsCannotBeReplaced() throws {
        try NativeExecutionLane.queue.sync { try autoreleasepool {
            let strokes: [[PDFPoint]] = [[.init(x: 40, y: 90), .init(x: 70, y: 100), .init(x: 100, y: 90)],
                                       [.init(x: 50, y: 115), .init(x: 80, y: 125)]]
            let pair = try finishInkPair(strokes: strokes)
            try ReviewAssetService.verifySaved(pair.final, pageIndex: 1, index: pair.index, expected: pair.expected,
                annotationID: pair.geometry.annotationID, expectedInk: pair.geometry, safePoint: {})
            // Full path order, not merely coordinates inside each subpath.
            let reversed = try Self.finishSelectedInkMutation(pair) { d in
                guard case .array(let paths)? = d[Data("InkList".utf8)] else { throw OperationError(code: .verificationFailed) }
                d[Data("InkList".utf8)] = .array(Array(paths.reversed()))
            }
            XCTAssertThrowsError(try ReviewAssetService.requireStoredExpectedInk(reversed, page: 1, index: pair.index,
                expected: pair.geometry, safePoint: {}))
            // Public genuine object mutation cannot override the frozen request.
            let altered = PDFAnnotation(bounds: pair.geometry.bounds, forType: .ink, withProperties: nil)
            var changedStrokes = strokes; changedStrokes[0][1] = .init(x: 71, y: 100)
            try ReviewAssetService.addPaths(changedStrokes, to: altered)
            guard altered.setValue(pair.geometry.annotationID.uuidString, forAnnotationKey: .name) else { throw OperationError(code: .verificationFailed) }
            XCTAssertThrowsError(try ReviewAssetService.verifySaved(pair.final, pageIndex: 1, index: pair.index,
                expected: altered, annotationID: pair.geometry.annotationID, expectedInk: pair.geometry, safePoint: {}))
            let invalid = PDFAnnotation(bounds: pair.geometry.bounds, forType: .ink, withProperties: nil)
            guard invalid.setValue(pair.geometry.annotationID.uuidString, forAnnotationKey: .name) else { throw OperationError(code: .verificationFailed) }
            let repeatedMove = NSBezierPath(); repeatedMove.move(to: .init(x: 2, y: 2)); repeatedMove.move(to: .init(x: 32, y: 12))
            invalid.add(repeatedMove)
            XCTAssertThrowsError(try ReviewAssetService.expectedInkGeometry(invalid, id: pair.geometry.annotationID))
        } }
    }
}
#endif

#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension AnnotationServiceTests {
    nonisolated func testFinishInkStoredProofSelectionAndCancellationStayClosed() throws {
        try NativeExecutionLane.queue.sync { try autoreleasepool {
            let pair=try finishInkPair(strokes:[[.init(x:40,y:90),.init(x:100,y:110)]])
            try ReviewAssetService.requireStoredExpectedInk(pair.final,page:1,index:pair.index,expected:pair.geometry,safePoint:{})
            for (page,index) in [(0,pair.index),(1,0),(-1,pair.index),(1,pair.index+1)] {
                XCTAssertThrowsError(try ReviewAssetService.requireStoredExpectedInk(pair.final,page:page,index:index,
                    expected:pair.geometry,safePoint:{}))
            }
            XCTAssertThrowsError(try ReviewAssetService.requireStoredExpectedInk(pair.final,page:1,index:pair.index,
                expected:pair.geometry,safePoint:{throw OperationError(code:.cancelled)})) { error in
                XCTAssertEqual((error as? OperationError)?.code,.cancelled)
            }
            try ReviewAssetService.verifySaved(pair.final,pageIndex:1,index:pair.index,expected:pair.expected,
                annotationID:pair.geometry.annotationID,expectedInk:pair.geometry,safePoint:{})
            try T035Conservation.verify(source:pair.source,candidate:pair.final,pageIndex:1,annotationIndex:pair.index,operation:.add)
        } }
    }
}
#endif

// Fresh font / generic line and text-box implementation. SOURCE UNRUN.
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension AnnotationServiceTests {
    nonisolated private struct FinishFontAnnotationPair {
        let source:Data,raw:Data,final:Data,id:UUID,index:Int
        let producerAuthor:String
    }
    nonisolated private func finishFontAnnotation(_ command:(PageID,UUID)->ReviewCommand)throws->FinishFontAnnotationPair {
        let original=ReviewFixture.pdf(),pages=[PageID(rawValue:UUID()),PageID(rawValue:UUID())],id=UUID()
        let op=OperationRequest(operationID:UUID(),sessionID:.init(rawValue:UUID()),expectedRevisionID:.init(rawValue:UUID()),command:.review(command:command(pages[1],id)),idempotencyKey:UUID())
        let source=Self.phaseAAnnotationBinding(original,operation:op),inspection=try Self.phaseAAnnotationInspection(original,source:source,pages:pages)
        let prepared=try ReviewInventoryReader.prepare(original,operation:op,source:source,manifest:.init(pageIDs:pages),inspection:inspection,safePoint:{})
        let index=try XCTUnwrap(prepared.document.page(at:1)).annotations.count
        var raw:Data?,imported:Data?,producerAuthor:String?
        defer {if let raw {add(Self.attachment(raw,"Finish-font-annotation-RAW"))};if let imported {add(Self.attachment(imported,"Finish-font-annotation-IMPORTED"))}}
        let p:AnnotationService.Product
        do {
            p=try AnnotationService.mutate(original,operation:op,source:source,manifest:.init(pageIDs:pages),inspection:inspection,
                captureCandidate:{raw=$0},captureImportedCandidate:{imported=$0},captureProducerAuthor:{producerAuthor=$0},safePoint:{})
        } catch let productError {
            // Owned test input only: retain the exact independent request and
            // actual native extraction on a refused imported candidate. This
            // is a diagnostic receipt, never a Product or an expected string.
            if let imported,case .review(let request)=op.command,
               case .addComment(_,_,let kind,_,let text,_,_)=request,kind == .textBox {
                var receipt:[String:Any]=["origin":"IMPORTED_FROM_REFUSED_NORMAL_SERVICE_NO_PRODUCT",
                    "operationID":op.operationID.uuidString,"annotationID":id.uuidString,
                    "expectedUTF16":Array(text.utf16),"productReturned":false]
                do {
                    let facts=try LDUPdfNativeStage.inspect(imported,password:nil)
                    let actual=try LDUPdfNativeStage.reviewAppearanceText(imported,expectedFacts:facts,page:1,annotationIndex:index,safePoint:{true})
                    receipt["actualUTF16"]=Array(actual.utf16);receipt["exactUTF16"]=Array(actual.utf16)==Array(text.utf16)
                } catch let nativeError {receipt["nativeErrorCode"]=(nativeError as NSError).code}
                do {
                    let attachment=XCTAttachment(data:try JSONSerialization.data(withJSONObject:receipt,options:[.prettyPrinted,.sortedKeys]),uniformTypeIdentifier:"public.json")
                    attachment.name="Finish-native-repair2-refused-text-native-observation";attachment.lifetime = .keepAlways;add(attachment)
                } catch {XCTFail("Owned text observation receipt encoding failed")}
            }
            throw productError
        }
        XCTAssertEqual(p.annotationID,id);XCTAssertEqual(p.baseRevisionID,op.expectedRevisionID);XCTAssertEqual(p.affectedPageID,pages[1])
        try T035Conservation.verify(source:original,candidate:p.bytes,pageIndex:1,annotationIndex:index,operation:.add)
        add(Self.attachment(p.bytes,"Finish-font-annotation-PRODUCT"))
        return .init(source:original,raw:try XCTUnwrap(raw),final:p.bytes,id:id,index:index,producerAuthor:try XCTUnwrap(producerAuthor))
    }
    nonisolated func testFinishFontTextBoxGenericPlacementAndWrappedTextRequireNormalProducts()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            for (text,box) in [("Review complete",PDFRect(x:45,y:130,width:170,height:64)),
                ("A short note with a second line and full text",.init(x:55,y:170,width:136,height:90)),
                ("Élodie approved",.init(x:65,y:135,width:156,height:80))] {
                let p=try finishFontAnnotation {page,id in .addComment(pageID:page,annotationID:id,subtype:.textBox,bounds:box,contents:text,author:"Reviewer",calloutPoints:nil)}
                let doc=try XCTUnwrap(PDFDocument(data:p.final)),a=try XCTUnwrap(doc.page(at:1)?.annotations.last)
                XCTAssertEqual(a.bounds,Self.phaseAAnnotationRect(box));XCTAssertEqual(Array(a.contents?.utf16 ?? "".utf16),Array(text.utf16))
                XCTAssertEqual(a.font?.pointSize,12);XCTAssertEqual(a.userName,"Reviewer")
                try ReviewStageVerifier.practicalSingleLineAppearance(p.final,page:1,index:p.index,id:p.id,bounds:Self.phaseAAnnotationRect(box),text:text,author:"Reviewer",mode:.textBox,safePoint:{})
            }
        }}
    }
    nonisolated func testFinishFontTextBoxPrimitiveAndGeometryAliasesRequireNormalProducts()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            var firstFailure:(any Error)?
            for (text,box) in [("a",PDFRect(x:12,y:120,width:120,height:40)),("Width",.init(x:50,y:50,width:100,height:50)),("Reviewer",.init(x:50,y:120,width:120,height:50))] {
                do {_ = try finishFontAnnotation {page,id in .addComment(pageID:page,annotationID:id,subtype:.textBox,bounds:box,contents:text,author:"Reviewer",calloutPoints:nil)}}
                catch {XCTFail("Textbox alias \(text): normal Product required; \(error)");if firstFailure==nil {firstFailure=error}}
            }
            if let firstFailure {throw firstFailure}
        }}
    }
    nonisolated func testFinishFontTextBoxPrivateRolesAndImmutableIntentLossPairs()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let text="Mira Zane",box=CGRect(x:45,y:130,width:170,height:64)
            let p=try finishFontAnnotation {page,id in .addComment(pageID:page,annotationID:id,subtype:.textBox,
                bounds:.init(x:45,y:130,width:170,height:64),contents:text,author:"Reviewer",calloutPoints:nil)}
            let fresh=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:box,mode:.textBox,safePoint:{})
            let metadata=fresh.metadata(author:p.producerAuthor),bounds=[45,130,215,194].map{NSNumber(value:$0)}
            let facts=try LDUPdfNativeStage.inspect(p.source,password:nil)
            func apply(_ raw:Data,_ m:LDUPdfSDKReviewMetadata)throws->Data {
                let o=try LDUPdfNativeStage.observeSDKReview(p.source,candidate:raw,page:1,annotationID:p.id.uuidString,
                    subtype:"FreeText",bounds:bounds,metadata:m,safePoint:{true})
                return try LDUPdfNativeStage.applySDKReview(p.source,expectedFacts:facts,candidate:raw,observation:o,
                    page:1,annotationID:p.id.uuidString,subtype:"FreeText",bounds:bounds,metadata:m,safePoint:{true})
            }
            let positive=try apply(p.raw,metadata)
            try ReviewStageVerifier.practicalSingleLineAppearance(positive,page:1,index:p.index,id:p.id,bounds:box,
                text:text,author:"Reviewer",mode:.textBox,safePoint:{})
            for label in ["header","class","root-key","RTF-size","private-text"] {
                let changed=try MeasuredGateFixture.changingBinaryArchive(p.raw){bytes in
                    if label=="header" {bytes[0]=0;return}
                    let needle=label=="class" ? "AKTextBoxAnnotation":label=="root-key" ? "rectangle":label=="RTF-size" ? "\\fs24":text
                    let at=try XCTUnwrap(bytes.range(of:Data(needle.utf8)));bytes[at.lowerBound] ^= 1
                }
                XCTAssertNotEqual(changed,p.raw,label);XCTAssertThrowsError(try apply(changed,metadata),label)
            }
            for m in [fresh.metadata(author:"Other author"),
                LDUPdfSDKReviewMetadata(textBoxText:text,bounds:[45,130,170,65],producerAuthor:"Reviewer",trustedTables:fresh.tables,glyphLayout:fresh.layout),
                LDUPdfSDKReviewMetadata(textBoxText:"Mira Zany",bounds:[45,130,170,64],producerAuthor:"Reviewer",trustedTables:fresh.tables,glyphLayout:fresh.layout)] {
                XCTAssertThrowsError(try apply(p.raw,m))
            }
            let after=try apply(p.raw,metadata)
            try T035Conservation.verify(source:p.source,candidate:after,pageIndex:1,annotationIndex:p.index,operation:.add)
            try ReviewStageVerifier.practicalSingleLineAppearance(after,page:1,index:p.index,id:p.id,bounds:box,
                text:text,author:"Reviewer",mode:.textBox,safePoint:{})
        }}
    }
    nonisolated func testFinishNativeRepairTextBoxBorderAndFillProgramLossPairs()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let text="Mira Vale",box=CGRect(x:45,y:130,width:170,height:64)
            let p=try finishFontAnnotation {page,id in .addComment(pageID:page,annotationID:id,subtype:.textBox,
                bounds:.init(x:45,y:130,width:170,height:64),contents:text,author:"Reviewer",calloutPoints:nil)}
            let fresh=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:box,mode:.textBox,safePoint:{})
            let metadata=fresh.metadata(author:"Reviewer")
            func prove(_ bytes:Data)throws {
                try LDUPdfNativeStage.verifyPracticalReview(bytes,page:1,annotationIndex:p.index,annotationID:p.id.uuidString,
                    metadata:metadata,safePoint:{true})
            }
            func storedZlib(_ data:Data)->Data {
                var out=Data([0x78,0x01]),cursor=0,a:UInt32=1,b:UInt32=0
                for byte in data {a=(a+UInt32(byte))%65521;b=(b+a)%65521}
                repeat {let n=min(65535,data.count-cursor),last=cursor+n==data.count
                    out.append(last ? 1:0);out.append(UInt8(n&255));out.append(UInt8(n>>8))
                    let inverse=n^65535;out.append(UInt8(inverse&255));out.append(UInt8(inverse>>8))
                    out.append(data.subdata(in:cursor..<cursor+n));cursor+=n
                }while cursor<data.count
                let sum=(b<<16)|a;for shift in [24,16,8,0] {out.append(UInt8((sum>>shift)&255))};return out
            }
            var originalProgram:String?
            // Test-only program mutation. Resources, metadata, font and all
            // glyph positions stay fixed; the positive precedes all losses.
            func program(_ edit:(String)->String)throws->Data {
                var expectedPlain:Data?
                let changed=try ReviewFixture.mutate(p.final){s,objects,_ in
                    let pages=try s.pageReferences(),a=try s.dictionary(try s.annotations(page:pages[1])[p.index])
                    let ap=try s.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
                    guard case .reference(let ref)?=ap[Data("N".utf8)],case .stream(var d,let raw)=try s.object(ref),
                          let text=String(data:try s.decodedStream(raw,dictionary:d),encoding:.ascii) else {throw OperationError(code:.verificationFailed)}
                    let flattened=text.split(whereSeparator:{$0.isWhitespace}).joined(separator:" ")
                    originalProgram=flattened
                    let edited=edit(flattened),plain=Data(edited.utf8),encoded=storedZlib(plain)
                    expectedPlain=plain
                    d[Data("Length".utf8)] = .number(String(encoded.count))
                    objects[ref] = .stream(d,encoded)
                }
                // decodedStream is an immutable parsed-document cache. New
                // encoded bytes must be decoded by a fresh syntax instance of
                // the changed FINAL PDF, never queried in the original cache.
                let reread=try T035PDFSyntax(changed),pages=try reread.pageReferences()
                let a=try reread.dictionary(try reread.annotations(page:pages[1])[p.index])
                let ap=try reread.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
                guard case .stream(let d,let raw)=try reread.resolve(try XCTUnwrap(ap[Data("N".utf8)])) else {throw OperationError(code:.verificationFailed)}
                XCTAssertEqual(try reread.decodedStream(raw,dictionary:d),try XCTUnwrap(expectedPlain))
                return changed
            }
            try prove(p.final);let recompressed=try program{$0};try prove(recompressed)
            let original=try XCTUnwrap(originalProgram)
            for (label,old,new) in [("white-fill","1 1 1 sc","0 0 0 sc"),
                ("stroke-color","/CS1 CS 0 0 0 SC","/CS1 CS 0 0 1 SC"),
                ("border-width-geometry","169 63 re S","168 63 re S"),
                ("missing-border-paint","169 63 re S","169 63 re n")] {
                XCTAssertTrue(original.contains(old),label)
                let changed=try program{$0.replacingOccurrences(of:old,with:new)}
                XCTAssertNotEqual(changed,recompressed,label);XCTAssertThrowsError(try prove(changed),label)
            }
            try prove(recompressed);try prove(p.final)
            try ReviewStageVerifier.practicalSingleLineAppearance(p.final,page:1,index:p.index,id:p.id,bounds:box,
                text:text,author:"Reviewer",mode:.textBox,safePoint:{})
            try T035Conservation.verify(source:p.source,candidate:p.final,pageIndex:1,annotationIndex:p.index,operation:.add)
        }}
    }
    nonisolated private func finishFontLinePartitions(_ kind:ReviewShapeKind)throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            var partitions=[[Int]]()
            func visit(_ labels:[Int]) {if labels.count==4 {partitions.append(labels);return};for n in 0...((labels.max() ?? -1)+1){visit(labels+[n])}}
            visit([0]);XCTAssertEqual(partitions.count,15)
                for labels in partitions {
                    let n=labels.map{40+Double($0)*20}
                    if n[0]==n[2] && n[1]==n[3] {continue} // domain-invalid zero segment
                    let points=[PDFPoint(x:n[0],y:n[1]),.init(x:n[2],y:n[3])]
                    let padding=kind == .arrow ? 8.0:2.0
                    let expectedBounds=CGRect(x:min(n[0],n[2])-padding,y:min(n[1],n[3])-padding,
                        width:abs(n[2]-n[0])+2*padding,height:abs(n[3]-n[1])+2*padding)
                    let p=try finishFontAnnotation {page,id in .addShape(pageID:page,annotationID:id,kind:kind,points:points,color:.init(red:1,green:0,blue:0,alpha:1),width:2)}
                    let saved=try XCTUnwrap(PDFDocument(data:p.final)?.page(at:1)?.annotations.last)
                    XCTAssertEqual(saved.bounds,expectedBounds)
                    try ReviewStageVerifier.shapeAppearance(p.final,page:1,id:p.id,bounds:expectedBounds,kind:kind,points:points,color:.init(red:1,green:0,blue:0,alpha:1),width:2,safePoint:{})
                }
        }}
    }
    nonisolated func testFinishFontLineGeometryRolePartitionsRequireNormalProducts()throws {
        try finishFontLinePartitions(.line)
    }
    nonisolated func testFinishFontArrowGeometryRolePartitionsRequireNormalProducts()throws {
        try finishFontLinePartitions(.arrow)
    }
    nonisolated func testFinishFontLineIntentAndFinalGeometryLossesStayBound()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let points=[PDFPoint(x:45,y:55),.init(x:145,y:95)]
            let p=try finishFontAnnotation {page,id in .addShape(pageID:page,annotationID:id,kind:.arrow,points:points,color:.init(red:1,green:0,blue:0,alpha:1),width:3)}
            // Request geometry and a genuine in-memory producer getter supply
            // all facts. Saved candidate getters cannot become the reference.
            let box=CGRect(x:37,y:47,width:116,height:56),author=p.producerAuthor
            let expected=PDFAnnotation(bounds:box,forType:.line,withProperties:nil)
            expected.startPoint = .init(x:8,y:8);expected.endPoint = .init(x:108,y:48)
            expected.startLineStyle = .none;expected.endLineStyle = .openArrow
            expected.userName=author;expected.color=NSColor(srgbRed:1,green:0,blue:0,alpha:1)
            let border=PDFBorder();border.lineWidth=3;expected.border=border
            expected.modificationDate=nil;expected.shouldDisplay=true;expected.shouldPrint=true
            guard expected.setValue(p.id.uuidString,forAnnotationKey:.name) else {throw OperationError(code:.verificationFailed)}
            try ReviewAssetService.verifySaved(p.final,pageIndex:1,index:p.index,expected:expected,annotationID:p.id,safePoint:{})
            let bounds=[box.minX,box.minY,box.maxX,box.maxY].map{NSNumber(value:Double($0))},facts=try LDUPdfNativeStage.inspect(p.source,password:nil)
            func apply(_ m:LDUPdfSDKReviewMetadata)throws {
                let o=try LDUPdfNativeStage.observeSDKReview(p.source,candidate:p.raw,page:1,annotationID:p.id.uuidString,subtype:"Line",bounds:bounds,metadata:m,safePoint:{true})
                _ = try LDUPdfNativeStage.applySDKReview(p.source,expectedFacts:facts,candidate:p.raw,observation:o,page:1,annotationID:p.id.uuidString,subtype:"Line",bounds:bounds,metadata:m,safePoint:{true})
            }
            let correct=LDUPdfSDKReviewMetadata(boxKind:"arrow",points:points.flatMap{[NSNumber(value:$0.x),NSNumber(value:$0.y)]},color:[1,0,0,1],width:3,producerAuthor:author)
            try apply(correct)
            for bad in [LDUPdfSDKReviewMetadata(boxKind:"line",points:correct.shapePoints ?? [],color:[1,0,0,1],width:3,producerAuthor:author),
                LDUPdfSDKReviewMetadata(boxKind:"arrow",points:[45,55,145,96],color:[1,0,0,1],width:3,producerAuthor:author),
                LDUPdfSDKReviewMetadata(boxKind:"arrow",points:correct.shapePoints ?? [],color:[1,0,0,1],width:2,producerAuthor:author)] {
                XCTAssertThrowsError(try apply(bad))
            }
            let lost=try ReviewFixture.mutate(p.final) {s,objects,_ in
                let pages=try s.pageReferences(),items=try s.annotations(page:pages[1])
                guard case .reference(let ref)=items[p.index] else {throw OperationError(code:.verificationFailed)}
                var d=try s.dictionary(items[p.index]);d[Data("L".utf8)] = .array([45,55,145,96].map{.number(String($0))});objects[ref] = .dictionary(d)
            }
            XCTAssertThrowsError(try ReviewAssetService.verifySaved(lost,pageIndex:1,index:p.index,expected:expected,annotationID:p.id,safePoint:{}))
            try apply(correct)
            try ReviewAssetService.verifySaved(p.final,pageIndex:1,index:p.index,expected:expected,annotationID:p.id,safePoint:{})
        }}
    }
    nonisolated private func finishNativeRepair2TextBox(_ text:String,box:PDFRect)throws {
        let p=try finishFontAnnotation {page,id in .addComment(pageID:page,annotationID:id,subtype:.textBox,
            bounds:box,contents:text,author:"Reviewer",calloutPoints:nil)}
        try ReviewStageVerifier.practicalSingleLineAppearance(p.final,page:1,index:p.index,id:p.id,
            bounds:Self.phaseAAnnotationRect(box),text:text,author:"Reviewer",mode:.textBox,safePoint:{})
    }
    nonisolated func testFinishNativeRepair2TextBoxPlainRequiresNormalProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            try finishNativeRepair2TextBox("Review complete",box:.init(x:45,y:130,width:170,height:64))
        }}
    }
    nonisolated func testFinishNativeRepair2TextBoxWrappedRequiresNormalProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            try finishNativeRepair2TextBox("A short note with a second line and full text",box:.init(x:55,y:170,width:136,height:90))
        }}
    }
    nonisolated func testFinishNativeRepair2TextBoxWidthRequiresNormalProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            try finishNativeRepair2TextBox("Width",box:.init(x:50,y:50,width:100,height:50))
        }}
    }
    nonisolated func testFinishNativeRepair2TextBoxDigitsPunctuationAndEscapesRequireNormalProducts()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            var firstFailure:(any Error)?
            for text in ["Invoice 42","Count 7.","Paid: \"yes\"; {42} \\copy"] {
                do {try finishNativeRepair2TextBox(text,box:.init(x:45,y:130,width:210,height:90))}
                catch {XCTFail("Printable textbox \(text): normal Product required; \(error)");if firstFailure==nil {firstFailure=error}}
            }
            if let firstFailure {throw firstFailure}
        }}
    }
    nonisolated func testFinishNativeRepair2LineExactUnusedInventoryAndLossPairs()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let points=[PDFPoint(x:40,y:40),.init(x:40,y:60)]
            for kind in [ReviewShapeKind.line,.arrow] {
                let p=try finishFontAnnotation {page,id in .addShape(pageID:page,annotationID:id,kind:kind,
                    points:points,color:.init(red:1,green:0,blue:0,alpha:1),width:2)}
                let pad=kind == .arrow ? 8:2
                let bounds=[40-pad,40-pad,40+pad,60+pad].map{NSNumber(value:$0)}
                let metadata=LDUPdfSDKReviewMetadata(boxKind:kind == .arrow ? "arrow":"line",
                    points:[40,40,40,60],color:[1,0,0,1],width:2,producerAuthor:p.producerAuthor)
                let facts=try LDUPdfNativeStage.inspect(p.source,password:nil)
                func apply(_ raw:Data)throws->Data {
                    let observed=try LDUPdfNativeStage.observeSDKReview(p.source,candidate:raw,page:1,annotationID:p.id.uuidString,
                        subtype:"Line",bounds:bounds,metadata:metadata,safePoint:{true})
                    return try LDUPdfNativeStage.applySDKReview(p.source,expectedFacts:facts,candidate:raw,observation:observed,
                        page:1,annotationID:p.id.uuidString,subtype:"Line",bounds:bounds,metadata:metadata,safePoint:{true})
                }
                _ = try apply(p.raw)
                for mode in ["unused-bool-multiset","unused-UID-multiset","unused-unknown-null"] {
                    let changed=try MeasuredGateFixture.changingBinaryArchive(p.raw){bytes in
                        func integer(_ at:Int,_ width:Int)->Int {bytes[at..<(at+width)].reduce(0){($0<<8)|Int($1)}}
                        let ow=Int(bytes[bytes.count-26]),rw=Int(bytes[bytes.count-25]),count=integer(bytes.count-24,8),table=integer(bytes.count-8,8)
                        guard rw==1,count>0,count<=512 else {throw OperationError(code:.verificationFailed)}
                        let offsets=(0..<count).map{integer(table+$0*ow,ow)};var reached=Set<Int>()
                        func walk(_ slot:Int)throws {
                            guard offsets.indices.contains(slot) else {throw OperationError(code:.verificationFailed)}
                            if !reached.insert(slot).inserted {return}
                            let at=offsets[slot],kind=bytes[at]>>4
                            if kind==10 || kind==13 {
                                var n=Int(bytes[at]&15),header=1
                                if n==15 {let width=1<<Int(bytes[at+1]&15);n=integer(at+2,width);header=2+width}
                                for i in 0..<(n*(kind==13 ? 2:1)) {try walk(Int(bytes[at+header+i]))}
                            }
                        }
                        try walk(0)
                        let unused=offsets.indices.filter{!reached.contains($0)}
                        XCTAssertGreaterThan(unused.count,16,"known axis route must exercise exact inventory beyond legacy coarse16")
                        let bool=try XCTUnwrap(unused.first{bytes[offsets[$0]]==8 || bytes[offsets[$0]]==9})
                        if mode=="unused-bool-multiset" {bytes[offsets[bool]] ^= 1}
                        else if mode=="unused-unknown-null" {bytes[offsets[bool]]=0}
                        else {
                            let uid=try XCTUnwrap(unused.first{bytes[offsets[$0]]==0x80}),at=offsets[uid]
                            let different=try XCTUnwrap(reached.first{bytes[offsets[$0]]==0x80 && bytes[offsets[$0]+1] != bytes[at+1]})
                            bytes[at+1]=bytes[offsets[different]+1]
                        }
                    }
                    XCTAssertNotEqual(changed,p.raw,mode)
                    XCTAssertThrowsError(try apply(changed),mode){error in
                        XCTAssertEqual(ReviewStageVerifier.failure(error).code,.fidelityRequiresReview,mode)
                    }
                }
                let after=try apply(p.raw)
                try T035Conservation.verify(source:p.source,candidate:after,pageIndex:1,annotationIndex:p.index,operation:.add)
            }
        }}
    }
    /// Test-only final AP mutation; every new encoded stream is independently
    /// reparsed. Production font/stream readers and expected layout are unused
    /// as writers. The original normal Product stays immutable.
    nonisolated private func finishWrapProgram(_ bytes:Data,index:Int,edit:(String)throws->String)throws->Data {
        func storedZlib(_ plain:Data)->Data {
            var out=Data([0x78,0x01]),cursor=0,a:UInt32=1,b:UInt32=0
            for byte in plain {a=(a+UInt32(byte))%65521;b=(b+a)%65521}
            repeat {let n=min(65535,plain.count-cursor),last=cursor+n==plain.count
                out.append(last ? 1:0);out.append(UInt8(n&255));out.append(UInt8(n>>8))
                let inverse=n^65535;out.append(UInt8(inverse&255));out.append(UInt8(inverse>>8))
                out.append(plain.subdata(in:cursor..<cursor+n));cursor+=n
            }while cursor<plain.count
            let sum=(b<<16)|a;for shift in [24,16,8,0] {out.append(UInt8((sum>>shift)&255))};return out
        }
        var expected:Data?
        let changed=try ReviewFixture.mutate(bytes){s,objects,_ in
            let pages=try s.pageReferences(),a=try s.dictionary(try s.annotations(page:pages[1])[index])
            let ap=try s.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
            guard case .reference(let ref)?=ap[Data("N".utf8)],case .stream(var d,let raw)=try s.object(ref),
                  let original=String(data:try s.decodedStream(raw,dictionary:d),encoding:.ascii) else {throw OperationError(code:.verificationFailed)}
            let plain=Data(try edit(original).utf8),encoded=storedZlib(plain);expected=plain
            d[Data("Length".utf8)] = .number(String(encoded.count));objects[ref] = .stream(d,encoded)
        }
        let reread=try T035PDFSyntax(changed),pages=try reread.pageReferences()
        let a=try reread.dictionary(try reread.annotations(page:pages[1])[index]),ap=try reread.dictionary(try XCTUnwrap(a[Data("AP".utf8)]))
        guard case .stream(let d,let raw)=try reread.resolve(try XCTUnwrap(ap[Data("N".utf8)])) else {throw OperationError(code:.verificationFailed)}
        XCTAssertEqual(try reread.decodedStream(raw,dictionary:d),try XCTUnwrap(expected));return changed
    }
    nonisolated func testFinishWrapExactLayoutProjectionRequiresNormalProduct()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let text="A short note with a second line and full text",box=PDFRect(x:55,y:170,width:136,height:90)
            let plan=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:Self.phaseAAnnotationRect(box),mode:.textBox,safePoint:{})
            let projection=try plan.textBoxNativeProjection(safePoint:{})
            XCTAssertGreaterThan(plan.lines.count,1);XCTAssertEqual(projection.requestUTF16,Array(text.utf16))
            XCTAssertEqual(projection.omittedSpaceIndices,[19])
            XCTAssertEqual(projection.expectedUTF16,Array("A short note with asecond line and full text".utf16))
            XCTAssertEqual(plan.glyphs.count,Array(text.utf16).count)
            let p=try finishFontAnnotation {page,id in .addComment(pageID:page,annotationID:id,subtype:.textBox,
                bounds:box,contents:text,author:"Reviewer",calloutPoints:nil)}
            let original=p.final
            let s=try T035PDFSyntax(p.final),pages=try s.pageReferences(),a=try s.dictionary(try s.annotations(page:pages[1])[p.index])
            XCTAssertEqual(a[Data("Contents".utf8)],.string(Data(text.utf8)))
            let facts=try LDUPdfNativeStage.inspect(p.final,password:nil)
            let native=try LDUPdfNativeStage.reviewAppearanceText(p.final,expectedFacts:facts,page:1,annotationIndex:p.index,safePoint:{true})
            XCTAssertEqual(Array(native.utf16),projection.expectedUTF16)
            let gates=try ReviewStageVerifier.recordedTracesForQualification {
                try ReviewStageVerifier.practicalSingleLineAppearance(p.final,page:1,index:p.index,id:p.id,
                    bounds:Self.phaseAAnnotationRect(box),text:text,author:"Reviewer",mode:.textBox,safePoint:{})
            }
            let whole=try XCTUnwrap(gates.firstIndex(of:.singleLineStoredPassed)),entered=try XCTUnwrap(gates.firstIndex(of:.textBoxNativeProjectionEntered))
            XCTAssertLessThan(whole,entered);XCTAssertTrue(gates.contains(.textBoxNativeProjectionPassed));XCTAssertTrue(gates.contains(.singleLineLiteralPassed))
            XCTAssertThrowsError(try ReviewStageVerifier.visibleText(p.final,page:1,index:p.index,expected:text,safePoint:{}))
            XCTAssertThrowsError(try ReviewStageVerifier.visibleText(p.final,page:1,index:p.index,expected:projection.expectedString+"!",safePoint:{}))
            XCTAssertThrowsError(try ReviewStageVerifier.visibleText(p.final,page:1,index:p.index,expected:String(projection.expectedString.dropFirst()),safePoint:{}))
            XCTAssertEqual(p.final,original)
            try T035Conservation.verify(source:p.source,candidate:p.final,pageIndex:1,annotationIndex:p.index,operation:.add)
        }}
    }
    nonisolated func testFinishWrapSpaceGlyphProgramAndIdentityLossesCannotBorrowProjection()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let text="A short note with a second line and full text",box=PDFRect(x:55,y:170,width:136,height:90)
            let plan=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:Self.phaseAAnnotationRect(box),mode:.textBox,safePoint:{})
            let projection=try plan.textBoxNativeProjection(safePoint:{})
            let omitted=try XCTUnwrap(projection.omittedSpaceIndices.first)
            let internalSpace=try XCTUnwrap(Array(text.utf16).indices.first{Array(text.utf16)[$0]==32 && !projection.omittedSpaceIndices.contains($0)})
            let p=try finishFontAnnotation {page,id in .addComment(pageID:page,annotationID:id,subtype:.textBox,
                bounds:box,contents:text,author:"Reviewer",calloutPoints:nil)}
            func prove(_ bytes:Data)throws {
                try ReviewStageVerifier.practicalSingleLineAppearance(bytes,page:1,index:p.index,id:p.id,
                    bounds:Self.phaseAAnnotationRect(box),text:text,author:"Reviewer",mode:.textBox,safePoint:{})
            }
            try prove(p.final)
            let recompressed=try finishWrapProgram(p.final,index:p.index){$0};try prove(recompressed)
            // Owned ASCII paragraph: one isolated q/cm/BT/Tj/ET/Q segment for
            // EVERY source glyph, including spaces. Regex is only a fixture
            // mutation locator, never a product matcher or expected oracle.
            let pattern=#"q\s+1\s+0\s+0\s+1\s+[^\s]+\s+[^\s]+\s+cm\s+BT\s+.*?\s+Tj\s+ET\s+Q"#
            let locator=try NSRegularExpression(pattern:pattern,options:[.dotMatchesLineSeparators])
            for mode in ["delete-wrap-space","delete-internal-space","missing-nonspace","extra-character","different-line-group"] {
                let changed=try finishWrapProgram(p.final,index:p.index){program in
                    let matches=locator.matches(in:program,range:NSRange(location:0,length:program.utf16.count))
                    XCTAssertEqual(matches.count,plan.glyphs.count)
                    guard matches.count==plan.glyphs.count else {throw OperationError(code:.verificationFailed)}
                    let index:Int
                    switch mode {case "delete-wrap-space":index=omitted;case "delete-internal-space":index=internalSpace;case "different-line-group":index=plan.lines[1].range.lowerBound;default:index=0}
                    let range=try XCTUnwrap(Range(matches[index].range,in:program)),segment=String(program[range])
                    var replacement=""
                    if mode=="extra-character" {replacement=segment+" "+segment}
                    else if mode=="different-line-group" {
                        func seven(_ n:CGFloat)->String {String(format:"%.7g",locale:Locale(identifier:"en_US_POSIX"),Double(n))}
                        let position=plan.glyphs[index].position
                        var tokens=segment.split(whereSeparator:{$0.isWhitespace}).map(String.init)
                        let tm=try XCTUnwrap(tokens.firstIndex(of:"Tm"))
                        guard tm>=6 else {throw OperationError(code:.verificationFailed)}
                        XCTAssertEqual(tokens[tm-2],seven(position.x));XCTAssertEqual(tokens[tm-1],seven(position.y))
                        tokens[tm-1]=seven(position.y+1);replacement=tokens.joined(separator:" ")
                    }
                    var result=program;result.replaceSubrange(range,with:replacement);XCTAssertNotEqual(result,program,mode);return result
                }
                let gates=try ReviewStageVerifier.recordedTracesForQualification {XCTAssertThrowsError(try prove(changed),mode)}
                XCTAssertFalse(gates.contains(.singleLineStoredPassed),mode)
                XCTAssertFalse(gates.contains(.textBoxNativeProjectionEntered),mode)
            }
            for field in ["Contents","T","Rect"] {
                let changed=try ReviewFixture.mutate(p.final){s,objects,_ in
                    let pages=try s.pageReferences(),items=try s.annotations(page:pages[1])
                    guard case .reference(let ref)=items[p.index] else {throw OperationError(code:.verificationFailed)}
                    var d=try s.dictionary(items[p.index])
                    if field=="Rect" {d[Data(field.utf8)] = .array([56,170,192,260].map{.number(String($0))})}
                    else {d[Data(field.utf8)] = .string(Data((field=="T" ? "Other author":text+"!").utf8))}
                    objects[ref] = .dictionary(d)
                }
                let gates=try ReviewStageVerifier.recordedTracesForQualification {XCTAssertThrowsError(try prove(changed),field)}
                XCTAssertFalse(gates.contains(.textBoxNativeProjectionEntered),field)
            }
            try prove(p.final);try prove(recompressed)
            try T035Conservation.verify(source:p.source,candidate:p.final,pageIndex:1,annotationIndex:p.index,operation:.add)
        }}
    }
    nonisolated func testFinishWrapNonwrappedTextKeepsGenericExactUTF16()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let text="alphabeta",box=PDFRect(x:45,y:130,width:170,height:64)
            let plan=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:Self.phaseAAnnotationRect(box),mode:.textBox,safePoint:{})
            let projection=try plan.textBoxNativeProjection(safePoint:{})
            XCTAssertEqual(plan.lines.count,1);XCTAssertTrue(projection.omittedSpaceIndices.isEmpty);XCTAssertEqual(projection.expectedUTF16,Array(text.utf16))
            let p=try finishFontAnnotation {page,id in .addComment(pageID:page,annotationID:id,subtype:.textBox,
                bounds:box,contents:text,author:"Reviewer",calloutPoints:nil)}
            try ReviewStageVerifier.visibleText(p.final,page:1,index:p.index,expected:text,safePoint:{})
            XCTAssertThrowsError(try ReviewStageVerifier.visibleText(p.final,page:1,index:p.index,expected:"alpha beta",safePoint:{}))
            try ReviewStageVerifier.practicalSingleLineAppearance(p.final,page:1,index:p.index,id:p.id,
                bounds:Self.phaseAAnnotationRect(box),text:text,author:"Reviewer",mode:.textBox,safePoint:{})
        }}
    }
    nonisolated func testFinishWrapProjectionRejectsAmbiguousSourceLineFactsAndCancellation()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            let text="A short note with a second line and full text",box=PDFRect(x:55,y:170,width:136,height:90)
            let plan=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:Self.phaseAAnnotationRect(box),mode:.textBox,safePoint:{})
            let expected=try plan.textBoxNativeProjection(safePoint:{})
            let p=try finishFontAnnotation {page,id in .addComment(pageID:page,annotationID:id,subtype:.textBox,
                bounds:box,contents:text,author:"Reviewer",calloutPoints:nil)}
            for mode in ["range","baseline","trailing-width","signature"] {
                var lines=plan.lines
                let first=try XCTUnwrap(lines.first)
                switch mode {
                case "range":lines[0] = .init(range:1..<first.range.upperBound,baseline:first.baseline,
                    typographicWidth:first.typographicWidth,trailingWhitespaceWidth:first.trailingWhitespaceWidth)
                case "baseline":lines[0] = .init(range:first.range,baseline:.init(x:first.baseline.x,y:first.baseline.y+1),
                    typographicWidth:first.typographicWidth,trailingWhitespaceWidth:first.trailingWhitespaceWidth)
                case "trailing-width":lines[0] = .init(range:first.range,baseline:first.baseline,
                    typographicWidth:first.typographicWidth,trailingWhitespaceWidth:first.trailingWhitespaceWidth+1)
                default:break
                }
                let inconsistent=ReviewStageVerifier.PracticalTypedPlan(font:plan.font,size:plan.size,glyphs:plan.glyphs,tables:plan.tables,
                    text:plan.text,bounds:plan.bounds,mode:mode=="signature" ? .signature:.textBox,lines:lines)
                XCTAssertThrowsError(try inconsistent.textBoxNativeProjection(safePoint:{}),mode)
            }
            XCTAssertThrowsError(try plan.textBoxNativeProjection(safePoint:{throw OperationError(code:.cancelled)})){error in
                XCTAssertEqual((error as? OperationError)?.code,.cancelled)
            }
            XCTAssertEqual(try plan.textBoxNativeProjection(safePoint:{}).expectedUTF16,expected.expectedUTF16)
            try ReviewStageVerifier.practicalSingleLineAppearance(p.final,page:1,index:p.index,id:p.id,
                bounds:Self.phaseAAnnotationRect(box),text:text,author:"Reviewer",mode:.textBox,safePoint:{})
        }}
    }
    nonisolated func testFinishWrapGenericParagraphsPreserveFullRequests()throws {
        try NativeExecutionLane.queue.sync {try autoreleasepool {
            var firstFailure:(any Error)?
            for text in ["Invoice 42 is ready for review. Count 7.","One two three four five six seven eight nine."] {
                do {
                    let box=PDFRect(x:45,y:120,width:120,height:140)
                    let plan=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:Self.phaseAAnnotationRect(box),mode:.textBox,safePoint:{})
                    let projection=try plan.textBoxNativeProjection(safePoint:{})
                    XCTAssertGreaterThan(plan.lines.count,1);XCTAssertFalse(projection.omittedSpaceIndices.isEmpty)
                    XCTAssertEqual(projection.requestUTF16,Array(text.utf16));XCTAssertEqual(plan.glyphs.count,Array(text.utf16).count)
                    let p=try finishFontAnnotation {page,id in .addComment(pageID:page,annotationID:id,subtype:.textBox,
                        bounds:box,contents:text,author:"Reviewer",calloutPoints:nil)}
                    try ReviewStageVerifier.practicalSingleLineAppearance(p.final,page:1,index:p.index,id:p.id,
                        bounds:Self.phaseAAnnotationRect(box),text:text,author:"Reviewer",mode:.textBox,safePoint:{})
                    let s=try T035PDFSyntax(p.final),pages=try s.pageReferences(),a=try s.dictionary(try s.annotations(page:pages[1])[p.index])
                    XCTAssertEqual(a[Data("Contents".utf8)],.string(Data(text.utf8)))
                } catch {XCTFail("Wrapped request \(text): normal Product required; \(error)");if firstFailure==nil {firstFailure=error}}
            }
            if let firstFailure {throw firstFailure}
        }}
    }
}
#endif

// T045 independent-review regressions. SOURCE ONLY / UNRUN in this lane.
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
extension AnnotationServiceTests {
    nonisolated func testT045CalloutProofRejectsTextWhollyOutsideClipWithLeaderIntact() throws {
        try NativeExecutionLane.queue.sync {
            let source = T039ReviewFixture.pdf(importFlags: 1)
            let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())], id = UUID()
            let text = "Leader T045", author = "Editor"
            let points = [PDFPoint(x: 18, y: 104), .init(x: 28, y: 64), .init(x: 40, y: 64)]
            let metadata = try XCTUnwrap(try ReviewStageVerifier.ordinaryMetadata(kind: "callout", text: text,
                author: author, bounds: CGRect(x: 40, y: 40, width: 100, height: 40),
                callout: points.flatMap { [$0.x, $0.y] }, safePoint: {}))
            let genuine = try Self.run(source, pages: pages, command: .addComment(pageID: pages[1], annotationID: id,
                subtype: .callout, bounds: .init(x: 40, y: 40, width: 100, height: 40),
                contents: text, author: author, calloutPoints: points)).bytes
            func key(_ name: String) -> Data { Data(name.utf8) }
            func selected(_ syntax: T035PDFSyntax) throws -> (T035PDFReference, [Data: T035PDFValue]) {
                let refs = try syntax.pageReferences(), items = try syntax.annotations(page: refs[1])
                XCTAssertEqual(items.count, 6)
                guard case .reference(let ref) = items[5] else { throw OperationError(code: .verificationFailed) }
                return (ref, try syntax.dictionary(items[5]))
            }
            func verify(_ bytes: Data) throws {
                try LDUPdfNativeStage.verifyOrdinaryReview(bytes, page: 1, annotationIndex: 5,
                    annotationID: id.uuidString, metadata: metadata, safePoint: { true })
            }
            let before = try T035PDFSyntax(genuine), (annotationRef, annotation) = try selected(before)
            let ap = try before.dictionary(XCTUnwrap(annotation[key("AP")]))
            guard case .reference(let outerRef)? = ap[key("N")],
                  case .stream(let outerForm, let leaderProgram) = try before.object(outerRef) else {
                throw OperationError(code: .verificationFailed)
            }
            let outerResources = try before.dictionary(XCTUnwrap(outerForm[key("Resources")]))
            let xobjects = try before.dictionary(XCTUnwrap(outerResources[key("XObject")]))
            guard case .reference(let innerRef)? = xobjects[key("TextAppearance")],
                  case .stream(let innerForm, let innerRaw) = try before.object(innerRef) else {
                throw OperationError(code: .verificationFailed)
            }
            let innerProgram = try before.decodedStream(innerRaw, dictionary: innerForm)
            XCTAssertEqual(annotation[key("NM")], .string(key(id.uuidString)))
            XCTAssertEqual(annotation[key("Subtype")], .name(key("FreeText")))
            XCTAssertEqual(annotation[key("IT")], .name(key("FreeTextCallout")))
            XCTAssertEqual(annotation[key("Contents")], .string(key(text)))
            // Strictly inside the requested text rectangle, clear of the leader.
            let interior = CGRect(x: 42, y: 42, width: 96, height: 36)
            try verify(genuine) // a bootstrap refusal is a setup failure
            XCTAssertTrue(T045CalloutLeaderRaster.hasInk(try T045CalloutLeaderRaster.pixels(genuine, id: id, sample: interior)))

            // Project the existing inner form into the existing fixture encoder's
            // selected-AP slot, then restore the unchanged selected dictionary.
            // Neither temporary projection is passed to the production verifier.
            let projected = try ReviewFixture.mutate(genuine) { _, objects, _ in
                var view = annotation
                view[key("AP")] = .dictionary([key("N"): .reference(innerRef)])
                objects[annotationRef] = .dictionary(view)
            }
            func rewrapped(_ edit: (String) throws -> String) throws -> Data {
                let encoded = try finishWrapProgram(projected, index: 5, edit: edit)
                return try ReviewFixture.mutate(encoded) { _, objects, _ in
                    objects[annotationRef] = .dictionary(annotation)
                }
            }
            let positive = try rewrapped { $0 }
            try verify(positive) // same encoder/rewrap, unchanged layout
            XCTAssertEqual(try T045CalloutLeaderRaster.pixels(positive, id: id, sample: interior),
                           try T045CalloutLeaderRaster.pixels(genuine, id: id, sample: interior))
            let mutant = try rewrapped { program in
                // Preserve clip, text-show bytes, font/paint and all resources.
                // Identity cm and a (-100,-100) baseline put every run below
                // the 2 2 96 36 clip, within today's +/-112 numeric allowance.
                let matrix = try NSRegularExpression(pattern: #"q\s+[-+0-9.]+\s+[-+0-9.]+\s+[-+0-9.]+\s+[-+0-9.]+\s+[-+0-9.]+\s+[-+0-9.]+\s+cm\s+BT"#)
                let layout = try NSRegularExpression(pattern: #"12\s+0\s+0\s+12\s+[-+0-9.]+\s+[-+0-9.]+\s+Tm"#)
                let runs = matrix.numberOfMatches(in: program, range: NSRange(program.startIndex..., in: program))
                XCTAssertGreaterThan(runs, 0)
                XCTAssertEqual(layout.numberOfMatches(in: program, range: NSRange(program.startIndex..., in: program)), runs)
                let identity = matrix.stringByReplacingMatches(in: program, range: NSRange(program.startIndex..., in: program),
                    withTemplate: "q 1 0 0 1 0 0 cm BT")
                let outside = layout.stringByReplacingMatches(in: identity, range: NSRange(identity.startIndex..., in: identity),
                    withTemplate: "12 0 0 12 -100 -100 Tm")
                XCTAssertNotEqual(outside, program)
                return outside
            }
            // Walk the actual inner resource closure, including encoded font/ICC
            // streams. A matching resource name alone would not prove retention.
            func resourceClosure(_ syntax: T035PDFSyntax) throws -> [T035PDFReference: T035PDFValue] {
                var result = [T035PDFReference: T035PDFValue]()
                func visit(_ value: T035PDFValue) throws {
                    switch value {
                    case .reference(let ref):
                        if result[ref] != nil { return }
                        let object = try syntax.object(ref); result[ref] = object; try visit(object)
                    case .array(let values): for value in values { try visit(value) }
                    case .dictionary(let values), .stream(let values, _): for value in values.values { try visit(value) }
                    default: break
                    }
                }
                try visit(XCTUnwrap(innerForm[key("Resources")]))
                return result
            }
            let retainedResources = try resourceClosure(before)
            XCTAssertFalse(retainedResources.isEmpty)
            for bytes in [positive, mutant] {
                let syntax = try T035PDFSyntax(bytes), (ref, saved) = try selected(syntax)
                XCTAssertEqual(ref, annotationRef); XCTAssertEqual(saved, annotation)
                XCTAssertEqual(try syntax.object(outerRef), .stream(outerForm, leaderProgram))
                guard case .stream(let storedForm, let raw) = try syntax.object(innerRef) else {
                    throw OperationError(code: .verificationFailed)
                }
                var form = storedForm, originalForm = innerForm
                form.removeValue(forKey: key("Length")); originalForm.removeValue(forKey: key("Length"))
                XCTAssertEqual(form, originalForm)
                XCTAssertEqual(try resourceClosure(syntax), retainedResources)
                let decoded = try syntax.decodedStream(raw, dictionary: storedForm)
                if bytes == positive { XCTAssertEqual(decoded, innerProgram) }
                else { XCTAssertNotEqual(decoded, innerProgram) }
                for point in [points[0], .init(x: 23, y: 84), .init(x: 34, y: 64)] {
                    XCTAssertTrue(try T045CalloutLeaderRaster.hasInk(bytes, id: id, near: point))
                }
            }
            XCTAssertFalse(T045CalloutLeaderRaster.hasInk(try T045CalloutLeaderRaster.pixels(mutant, id: id, sample: interior)),
                           "Synthetic downstream layout must paint no selected inner text inside its clip")
            XCTAssertThrowsError(try verify(mutant), "Expected RED: bounded translations alone admit wholly clipped text")
            try verify(genuine); try verify(positive)
        }
    }

    nonisolated func testT045AddPreservesLiveUnreferencedMarkerOrRefusesBeforeProduct() throws {
        try NativeExecutionLane.queue.sync {
            func key(_ name: String) -> Data { Data(name.utf8) }
            let base = T039ReviewFixture.pdf(importFlags: 1)
            let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())], id = UUID()
            let command = ReviewCommand.addComment(pageID: pages[1], annotationID: id, subtype: .callout,
                bounds: .init(x: 40, y: 40, width: 100, height: 40), contents: "Leader T045", author: "Editor",
                calloutPoints: [.init(x: 18, y: 104), .init(x: 28, y: 64), .init(x: 40, y: 64)])
            let baseSyntax = try T035PDFSyntax(base)
            let markerRef = T035PDFReference(object: try XCTUnwrap(baseSyntax.trailer[key("Size")].flatMap(baseSyntax.integer)), generation: 0)
            let marker = T035PDFValue.dictionary([key("T045UnreferencedMarker"): .string(key("owned-live-marker-T045"))])
            let source = try ReviewFixture.mutate(base) { _, objects, _ in
                XCTAssertNil(objects[markerRef]); objects[markerRef] = marker
            }
            let original = source
            // Reuse the strict reader's xref-backed object lookup. This owned
            // fixture/writer profile is dense classic xref with generation zero;
            // every slot must resolve, including slots outside trailer reachability.
            func liveInventory(_ syntax: T035PDFSyntax) throws -> [T035PDFReference: T035PDFValue] {
                let size = try XCTUnwrap(syntax.trailer[key("Size")].flatMap(syntax.integer))
                XCTAssertGreaterThan(size, 1); XCTAssertLessThanOrEqual(size, T035PDFSyntax.maximumObjects)
                var result = [T035PDFReference: T035PDFValue]()
                for object in 1..<size {
                    let ref = T035PDFReference(object: object, generation: 0)
                    result[ref] = try syntax.object(ref)
                }
                return result
            }
            func reachable(_ syntax: T035PDFSyntax) throws -> Set<T035PDFReference> {
                var seen = Set<T035PDFReference>()
                func visit(_ value: T035PDFValue) throws {
                    switch value {
                    case .reference(let ref): if seen.insert(ref).inserted { try visit(syntax.object(ref)) }
                    case .array(let values): for value in values { try visit(value) }
                    case .dictionary(let values), .stream(let values, _): for value in values.values { try visit(value) }
                    default: break
                    }
                }
                try visit(.dictionary(syntax.trailer)); return seen
            }
            let before = try T035PDFSyntax(source), inventory = try liveInventory(before)
            XCTAssertEqual(try before.object(markerRef), marker)
            XCTAssertEqual(inventory[markerRef], marker)
            XCTAssertEqual(inventory.values.filter { $0 == marker }.count, 1)
            let reachableBefore = try reachable(before)
            XCTAssertFalse(reachableBefore.contains(markerRef), "Live xref presence is distinct from reachability")
            XCTAssertTrue(Set(inventory.keys).isStrictSuperset(of: reachableBefore))
            // The same native add path must work on the paired marker-free source.
            let positive = try Self.run(base, pages: pages, command: command)
            XCTAssertFalse(positive.bytes.isEmpty); XCTAssertEqual(positive.annotationID, id)
            var product: AnnotationService.Product?, refusal: (any Error)?
            do { product = try Self.run(source, pages: pages, command: command) }
            catch { refusal = error }
            if let product {
                XCTAssertNil(refusal)
                let after = try T035PDFSyntax(product.bytes), liveAfter = try liveInventory(after)
                // Search the full live inventory: preserving a source object may
                // renumber it. No trailer edge is added to keep the marker alive.
                let retained = liveAfter.filter { $0.value == marker }
                XCTAssertEqual(retained.count, 1, "Expected RED: returned Product must not discard a live unreferenced object")
                let reachableAfter = try reachable(after)
                for ref in retained.keys { XCTAssertFalse(reachableAfter.contains(ref)) }
                XCTAssertEqual(product.annotationID, id); XCTAssertEqual(product.affectedPageID, pages[1])
            } else {
                let error = try XCTUnwrap(refusal as? OperationError)
                XCTAssertTrue(error.code == .unsupportedContent || error.code == .fidelityRequiresReview,
                              "Only an explicit correctness refusal is admitted; setup/native failures are not positives")
                // Self.run returns the stage Product only after all final gates.
                // Its raw/imported diagnostic callbacks are not stage publication.
                XCTAssertNil(product)
            }
            XCTAssertEqual(source, original)
        }
    }

    // Additional SOURCE ONLY / UNRUN pairs. Reuse the existing fixture and AP
    // encoders; neither original independent-review regression above is edited.
    nonisolated func testT045CalloutTextPlacementComposesMatricesAndRejectsGlyphOverflow() throws {
        try NativeExecutionLane.queue.sync {
            // Start with producer profiles that reach the placement verifier.
            for (text, box) in [("Leader T045", CGRect(x: 40, y: 40, width: 100, height: 40)),
                                ("T041 visible", CGRect(x: 40, y: 40, width: 100, height: 40))] {
                let source = T039ReviewFixture.pdf(importFlags: 1), id = UUID()
                let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())]
                let x = Double(box.minX), y = Double(box.minY), width = Double(box.width), height = Double(box.height)
                let points = [PDFPoint(x: x-20, y: y+height+14), .init(x: x, y: y+height/2)]
                let metadata = try XCTUnwrap(try ReviewStageVerifier.ordinaryMetadata(kind: "callout", text: text,
                    author: "Editor", bounds: box, callout: points.flatMap { [$0.x, $0.y] }, safePoint: {}))
                let genuine = try Self.run(source, pages: pages, command: .addComment(pageID: pages[1], annotationID: id,
                    subtype: .callout, bounds: .init(x: x, y: y, width: width, height: height),
                    contents: text, author: "Editor", calloutPoints: points)).bytes
                try LDUPdfNativeStage.verifyOrdinaryReview(genuine, page: 1, annotationIndex: 5,
                    annotationID: id.uuidString, metadata: metadata, safePoint: { true })
                let syntax = try T035PDFSyntax(genuine), refs = try syntax.pageReferences(), items = try syntax.annotations(page: refs[1])
                guard case .reference(let annotationRef) = items[5] else { throw OperationError(code: .verificationFailed) }
                let annotation = try syntax.dictionary(items[5]), ap = try syntax.dictionary(XCTUnwrap(annotation[Data("AP".utf8)]))
                guard case .stream(let outer, _) = try syntax.resolve(XCTUnwrap(ap[Data("N".utf8)])) else {
                    throw OperationError(code: .verificationFailed)
                }
                let resources = try syntax.dictionary(XCTUnwrap(outer[Data("Resources".utf8)]))
                let objects = try syntax.dictionary(XCTUnwrap(resources[Data("XObject".utf8)]))
                let inner = try XCTUnwrap(objects[Data("TextAppearance".utf8)])
                let projected = try ReviewFixture.mutate(genuine) { _, objects, _ in
                    var view = annotation; view[Data("AP".utf8)] = .dictionary([Data("N".utf8): inner])
                    objects[annotationRef] = .dictionary(view)
                }
                let pattern = #"q\s+([-+0-9.]+)\s+([-+0-9.]+)\s+([-+0-9.]+)\s+([-+0-9.]+)\s+([-+0-9.]+)\s+([-+0-9.]+)\s+cm\s+BT(.*?)12\s+0\s+0\s+12\s+([-+0-9.]+)\s+([-+0-9.]+)\s+Tm"#
                let regex = try NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
                for overflow in [false, true] {
                    let encoded = try finishWrapProgram(projected, index: 5) { program in
                        let matches = regex.matches(in: program, range: NSRange(program.startIndex..., in: program))
                        XCTAssertFalse(matches.isEmpty)
                        var changed = program
                        for match in matches.reversed() {
                            let pieces = try (1...9).map { try XCTUnwrap(Range(match.range(at: $0), in: program)) }
                            let a = try XCTUnwrap(Double(program[pieces[0]])), b = try XCTUnwrap(Double(program[pieces[1]]))
                            let c = try XCTUnwrap(Double(program[pieces[2]])), d = try XCTUnwrap(Double(program[pieces[3]]))
                            let e = try XCTUnwrap(Double(program[pieces[4]])), f = try XCTUnwrap(Double(program[pieces[5]]))
                            let tx = try XCTUnwrap(Double(program[pieces[7]])), ty = try XCTUnwrap(Double(program[pieces[8]]))
                            XCTAssertEqual(a*d-b*c, 1)
                            let newE = overflow ? e : e+8
                            // Positive: cancel an outer +8 translation in text space.
                            // Negative: put each run's baseline INSIDE the clip,
                            // one point below its top edge; actual glyphs spill.
                            let localX = a*tx+c*ty+e, localY = height-3
                            let newX = overflow ? a*(localX-e)+b*(localY-f) : tx-a*8
                            let newY = overflow ? c*(localX-e)+d*(localY-f) : ty-c*8
                            XCTAssertLessThanOrEqual(abs(newX), max(width, height)+12)
                            XCTAssertLessThanOrEqual(abs(newY), max(width, height)+12)
                            // Preserve the grammar's exact integer axis tokens.
                            let axes = pieces.prefix(4).map { String(program[$0]) }.joined(separator: " ")
                            let prefix = "q \(axes) \(newE) \(f) cm BT"
                            let replacement = prefix + String(program[pieces[6]]) + "12 0 0 12 \(newX) \(newY) Tm"
                            changed.replaceSubrange(try XCTUnwrap(Range(match.range, in: changed)), with: replacement)
                        }
                        XCTAssertNotEqual(changed, program); return changed
                    }
                    let final = try ReviewFixture.mutate(encoded) { _, objects, _ in objects[annotationRef] = .dictionary(annotation) }
                    if overflow {
                        XCTAssertThrowsError(try LDUPdfNativeStage.verifyOrdinaryReview(final, page: 1, annotationIndex: 5,
                            annotationID: id.uuidString, metadata: metadata, safePoint: { true }))
                    } else {
                        try LDUPdfNativeStage.verifyOrdinaryReview(final, page: 1, annotationIndex: 5,
                            annotationID: id.uuidString, metadata: metadata, safePoint: { true })
                        let sample = box.insetBy(dx: 2, dy: 2)
                        XCTAssertEqual(try T045CalloutLeaderRaster.pixels(final, id: id, sample: sample),
                                       try T045CalloutLeaderRaster.pixels(genuine, id: id, sample: sample))
                    }
                }
            }
        }
    }

    nonisolated func testT045AddRefusesDisconnectedOwnersOfReachableDependenciesWithAliasControl() throws {
        try NativeExecutionLane.queue.sync {
            let base = T039ReviewFixture.pdf(importFlags: 1), before = try T035PDFSyntax(base)
            let size = try XCTUnwrap(before.trailer[Data("Size".utf8)].flatMap(before.integer))
            let root = try XCTUnwrap(before.trailer[Data("Root".utf8)])
            guard case .reference(let rootRef) = root else { throw OperationError(code: .verificationFailed) }
            let owner = T035PDFReference(object: size, generation: 0)
            let leaf = T035PDFReference(object: size+1, generation: 0), twin = T035PDFReference(object: size+2, generation: 0)
            let payload = T035PDFValue.dictionary([Data("OwnedValue".utf8): .string(Data("private value".utf8))])
            let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())], id = UUID()
            let command = ReviewCommand.addComment(pageID: pages[1], annotationID: id, subtype: .callout,
                bounds: .init(x: 40, y: 40, width: 100, height: 40), contents: "Leader T045", author: "Editor",
                calloutPoints: [.init(x: 18, y: 104), .init(x: 40, y: 64)])
            for connected in [true, false] {
                let source = try ReviewFixture.mutate(base) { syntax, objects, _ in
                    var catalog = try syntax.dictionary(root)
                    // Both leaves remain reachable, equal-valued DISTINCT objects.
                    catalog[Data("ReviewLeaves".utf8)] = .array([.reference(leaf), .reference(twin)])
                    if connected { catalog[Data("ReviewOwner".utf8)] = .reference(owner) }
                    objects[rootRef] = .dictionary(catalog)
                    objects[leaf] = payload; objects[twin] = payload
                    objects[owner] = .dictionary([Data("Left".utf8): .reference(leaf), Data("Right".utf8): .reference(leaf),
                                                 Data("Back".utf8): root])
                }
                let original = source, syntax = try T035PDFSyntax(source)
                XCTAssertEqual(try syntax.object(owner), .dictionary([Data("Left".utf8): .reference(leaf),
                    Data("Right".utf8): .reference(leaf), Data("Back".utf8): root]))
                XCTAssertEqual(try syntax.object(leaf), try syntax.object(twin)); XCTAssertNotEqual(leaf, twin)
                if connected {
                    let product = try Self.run(source, pages: pages, command: command)
                    try T035Conservation.verify(source: source, candidate: product.bytes, pageIndex: 1, annotationIndex: 5, operation: .add)
                    let saved = try T035PDFSyntax(product.bytes), catalog = try saved.dictionary(XCTUnwrap(saved.trailer[Data("Root".utf8)]))
                    let kept = try saved.dictionary(XCTUnwrap(catalog[Data("ReviewOwner".utf8)]))
                    XCTAssertEqual(kept[Data("Left".utf8)], kept[Data("Right".utf8)])
                    guard case .array(let leaves)? = catalog[Data("ReviewLeaves".utf8)] else { throw OperationError(code: .verificationFailed) }
                    XCTAssertEqual(leaves.count, 2); XCTAssertNotEqual(leaves[0], leaves[1])
                    XCTAssertEqual(kept[Data("Left".utf8)], leaves[0])
                    XCTAssertEqual(try saved.resolve(leaves[0]), try saved.resolve(leaves[1]))
                } else {
                    XCTAssertThrowsError(try Self.run(source, pages: pages, command: command)) {
                        XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview)
                    }
                }
                XCTAssertEqual(source, original)
            }
        }
    }
}
#endif
