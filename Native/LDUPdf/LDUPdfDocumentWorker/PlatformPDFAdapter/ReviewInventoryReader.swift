import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Reconstructs admission context from the captured original, never a wire
/// inventory. Only bounded literal InkList/RGB/width profiles are editable;
/// all other existing objects remain preservation-only original graph objects.
nonisolated enum ReviewInventoryReader {
    struct InkRecord {
        let annotation: ReviewAnnotation
        let pageIndex: Int
        let annotationIndex: Int
        let paint: ReviewInkPaintStyle
    }
    struct Prepared {
        let document: PDFDocument
        let context: ReviewValidationContext
        let facts: [String: Any]
        let ink: [UUID:InkRecord]
    }
    static func prepare(_ bytes: Data, operation: OperationRequest, source: WorkerSourceDescriptor,
                        manifest: PageManifest, inspection: FoundationStageInspection,
                        resources: [SelectedAttachmentResource] = [], safePoint: @escaping () throws -> Void) throws -> Prepared {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint(); try operation.validate(); _ = try manifest.validated()
        try source.revision.validate(); try source.identity.validate()
        guard !bytes.isEmpty, bytes.count <= WorkerTransportCodec.maximumInputBytes else { throw OperationError(code: .resourceLimit) }
        guard (operation.additionalSources ?? []).isEmpty, operation.consentReceipt == nil,
              inspection.source == source, source.operationID == operation.operationID, source.sessionID == operation.sessionID,
              source.revision.revisionID == operation.expectedRevisionID, inspection.pageCount == manifest.pageIDs.count else {
            throw OperationError(code: .revisionConflict)
        }
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard Int64(bytes.count) == source.byteCount, hash == source.identity.contentHash,
              hash == source.revision.contentHash else { throw OperationError(code: .sourceChanged) }
        if let output = operation.outputIntent {
            guard output.intent == .newCopy, output.input == source.revision else { throw OperationError(code: .permissionDenied) }
        }
        try PermissionAuthorizer.authorize(.annotate, request: operation, source: source, inspection: inspection.policy, consent: nil)
        try inspection.permissions.authorize(.annotate)
        let facts = try ReviewStageVerifier.native { try LDUPdfNativeStage.inspect(bytes, password: nil) }
        guard (facts["securityRevision"] as? NSNumber)?.intValue == -1,
              (facts["pageCount"] as? NSNumber)?.intValue == manifest.pageIDs.count,
              (facts["authoredPermissions"] as? NSNumber)?.uint32Value == inspection.authoredPermissions,
              (facts["signatureCount"] as? NSNumber)?.intValue == 0,
              inspection.securityRevision == -1, !inspection.permissions.encrypted,
              inspection.signatureCount == 0, inspection.certificationPermissions.isEmpty else { throw OperationError(code: .permissionDenied) }
        let document = try PDFKitStage.authenticated(bytes, credential: nil)
        guard !document.isEncrypted, document.allowsCommenting, document.pageCount == manifest.pageIDs.count else {
            throw OperationError(code: .permissionDenied)
        }
        let syntax = try T035PDFSyntax(bytes, safePoint: safePoint), refs = try syntax.pageReferences()
        guard let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              cg.numberOfPages == refs.count else { throw OperationError(code: .invalidPDF) }
        var pages = [ReviewPage](), imported = [ReviewImportedAnnotation](), identities = Set<UUID>(), supported = [ReviewAnnotation](), ink = [UUID:InkRecord]()
        var names = [String:Int]()
        for index in 0..<document.pageCount {
            try safePoint();guard let page=document.page(at:index) else {throw OperationError(code:.invalidPDF)}
            for a in page.annotations {if let name=a.value(forAnnotationKey:.name) as? String {names[name,default:0]+=1}}
        }
        for (ordinal, id) in manifest.pageIDs.enumerated() {
            try safePoint()
            guard let page = document.page(at: ordinal), let rawPage = cg.page(at: ordinal + 1) else { throw OperationError(code: .invalidPDF) }
            func value(_ r: CGRect) -> PDFRect { .init(x: r.minX, y: r.minY, width: r.width, height: r.height) }
            let geometry = try PageGeometry(mediaBox: value(rawPage.getBoxRect(.mediaBox)), cropBox: value(rawPage.getBoxRect(.cropBox)),
                rotationDegrees: Int(rawPage.rotationAngle)).validated()
            pages.append(ReviewPage(pageID: id, geometry: geometry))
            let annotations = try syntax.annotations(page: refs[ordinal])
            guard annotations.count == page.annotations.count, identities.count + annotations.count <= 4096 else { throw OperationError(code: .resourceLimit) }
            for (index, object) in annotations.enumerated() {
                try safePoint(); let dictionary = try syntax.dictionary(object)
                guard case .name(let subtype) = dictionary[Data("Subtype".utf8)], let name = String(data: subtype, encoding: .utf8),
                      let rawRect = dictionary[Data("Rect".utf8)] else { throw OperationError(code: .unsupportedContent) }
                let numbers = try syntax.array(rawRect).map { item -> Double in
                    guard case .number(let text) = try syntax.resolve(item), let value = Double(text), value.isFinite else {
                        throw OperationError(code: .unsupportedContent)
                    }; return value
                }
                guard numbers.count == 4 else { throw OperationError(code: .unsupportedContent) }
                let bounds = PDFRect(x: numbers[0], y: numbers[1], width: numbers[2] - numbers[0], height: numbers[3] - numbers[1])
                let actualName = page.annotations[index].value(forAnnotationKey: .name) as? String
                let identity: UUID
                if let actualName, let uuid = UUID(uuidString: actualName) { identity = uuid }
                else {
                    // Observational correlation only, bound to this exact PDF.
                    let seed = Data((hash + ":" + String(ordinal) + ":" + String(index)).utf8)
                    let d = Array(SHA256.hash(data: seed))
                    identity = UUID(uuid: (d[0],d[1],d[2],d[3],d[4],d[5],d[6],d[7],d[8],d[9],d[10],d[11],d[12],d[13],d[14],d[15]))
                }
                guard identities.insert(identity).inserted else { throw OperationError(code: .revisionConflict) }
                if name == "Ink", let actualName, names[actualName] == 1,
                   let record = try supportedInk(dictionary,syntax:syntax,native:page.annotations[index],identity:identity,
                       pageID:id,operation:operation,pageIndex:ordinal,index:index,bounds:bounds,safePoint:safePoint) {
                    supported.append(record.annotation);ink[identity]=record;continue
                }
                let entry = ReviewImportedAnnotation(annotationID: identity, sessionID: operation.sessionID,
                    revisionID: operation.expectedRevisionID, pageID: id, subtypeName: "PDF:" + name, bounds: bounds, appearance: nil)
                try entry.validate(); imported.append(entry)
            }
        }
        for resource in resources { _ = try SelectedAttachmentResource(descriptor: resource.descriptor, bytes: resource.bytes) }
        let inventory = try ReviewInventory(sessionID: operation.sessionID, revisionID: operation.expectedRevisionID,
            pageIDs: manifest.pageIDs, annotations: supported, imported: imported, comments: [])
        let context = ReviewValidationContext(inventory: inventory, pages: pages,
            attachmentResourceIDs: resources.map { $0.descriptor.resourceID }, permissions: inspection.permissions)
        guard case .review(let command) = operation.command else { throw OperationError(code: .unsupportedContent) }
        try command.validate(in: context, sessionID: operation.sessionID, revisionID: operation.expectedRevisionID)
        try safePoint(); return Prepared(document: document, context: context, facts: facts, ink:ink)
    }
    private static func supportedInk(_ d:[Data:T035PDFValue],syntax:T035PDFSyntax,native:PDFAnnotation,identity:UUID,
                                     pageID:PageID,operation:OperationRequest,pageIndex:Int,index:Int,bounds:PDFRect,
                                     safePoint:()throws->Void) throws -> InkRecord? {
        func key(_ s:String)->Data {Data(s.utf8)}
        guard ["IRT","Popup","Parent","A","AA","Dest","FS"].allSatisfy({d[key($0)] == nil}),
              let flag=d[key("F")],let flags=syntax.integer(try syntax.resolve(flag)), flags>=0,flags<=1023,
              flags & (1|2|32|64|128|512) == 0,let list=d[key("InkList")],let color=d[key("C")] else {return nil}
        func numbers(_ value:T035PDFValue)throws->[Double] {
            try syntax.array(value).map { item in
                guard case .number(let token)=try syntax.resolve(item),let number=Double(token),number.isFinite else {throw OperationError(code:.unsupportedContent)};return number
            }
        }
        do {
            let rgb=try numbers(color);guard rgb.count==3 else {return nil}
            let strokes=try syntax.array(list).map { value -> [PDFPoint] in
                let n=try numbers(value);guard n.count>=4,n.count%2==0,n.count<=8192 else {throw OperationError(code:.unsupportedContent)}
                return stride(from:0,to:n.count,by:2).map{PDFPoint(x:n[$0],y:n[$0+1])}
            }
            var width=1.0,opacity=1.0
            if let bs=d[key("BS")],let w=try syntax.dictionary(bs)[key("W")] {
                guard case .number(let n)=try syntax.resolve(w),let v=Double(n) else {return nil};width=v
            } else if let border=d[key("Border")] {let a=try numbers(border);guard a.count==3 else {return nil};width=a[2]}
            if let ca=d[key("CA")] {guard case .number(let n)=try syntax.resolve(ca),let v=Double(n) else {return nil};opacity=v}
            let geometry=try ReviewGeometry(bounds:bounds,strokes:strokes)
            let style=try ReviewStyle(color:.init(red:rgb[0],green:rgb[1],blue:rgb[2],alpha:1),opacity:opacity,width:width)
            let paint=try ReviewInkPaintStyle.original(d,syntax:syntax,
                bounds:CGRect(x:bounds.x,y:bounds.y,width:bounds.width,height:bounds.height),strokes:strokes,style:style,safePoint:safePoint)
            let a=try ReviewAnnotation(annotationID:identity,sessionID:operation.sessionID,revisionID:operation.expectedRevisionID,pageID:pageID,
                subtype:.ink,geometry:geometry,style:style,contents:native.contents,author:native.userName,createdAt:nil,modifiedAt:nil,
                appearance:nil,attachmentID:nil,replyParentID:nil,visibility:.visible,measurement:nil)
            return InkRecord(annotation:a,pageIndex:pageIndex,annotationIndex:index,paint:paint)
        } catch let error as OperationError where error.code == .unsupportedContent {return nil}
    }
}

/// Private immutable facts proved from the selected ORIGINAL. This is a closed
/// paint recipe, not a content interpreter or a requested new-annotation style.
/// Unknown transforms/operators/resources, defaults and contradictions refuse.
nonisolated struct ReviewInkPaintStyle {
    enum Profile:Equatable { case deviceRGBButtMiter, sRGBRound }
    let profile:Profile
    let style:ReviewStyle
    var cap:CGLineCap {profile == .deviceRGBButtMiter ? .butt:.round}
    var join:CGLineJoin {profile == .deviceRGBButtMiter ? .miter:.round}
    func color(alpha:Double)->CGColor {
        let c=style.color
        if profile == .deviceRGBButtMiter {
            return CGColor(colorSpace:CGColorSpaceCreateDeviceRGB(),components:[c.red,c.green,c.blue,alpha])!
        }
        return CGColor(srgbRed:c.red,green:c.green,blue:c.blue,alpha:alpha)
    }
    static func original(_ d:[Data:T035PDFValue],syntax:T035PDFSyntax,bounds:CGRect,strokes:[[PDFPoint]],
                         style:ReviewStyle,safePoint:()throws->Void)throws->Self {
        ReviewStageVerifier.trace(.originalInkPaintEntered)
        try metadata(d,syntax:syntax,bounds:bounds,style:style)
        let (_,resources,_)=try appearance(d,syntax:syntax,bounds:bounds)
        // The complete program and resources must prove this choice below.
        // An ICC description/name is never a color-equivalence test.
        let profile:Profile=resources[syntax.key("ColorSpace")] == nil ? .deviceRGBButtMiter:.sRGBRound
        let fact=Self(profile:profile,style:style)
        try fact.requireAppearance(d,syntax:syntax,bounds:bounds,strokes:strokes,safePoint:safePoint)
        ReviewStageVerifier.trace(.originalInkPaintPassed)
        return fact
    }
    private static func metadata(_ d:[Data:T035PDFValue],syntax:T035PDFSyntax,bounds:CGRect,style:ReviewStyle)throws {
        func k(_ s:String)->Data{syntax.key(s)}
        func number(_ value:T035PDFValue)throws->Double {
            guard case .number(let s)=try syntax.resolve(value),let n=Double(s),n.isFinite,
                  try T035PDFSyntax.sameNumber(s,String(n)) else {throw syntax.unsupported()};return n
        }
        func numbers(_ value:T035PDFValue?)throws->[Double] {
            guard let value else {throw syntax.unsupported()}
            return try syntax.array(value).map(number)
        }
        guard d[k("Subtype")] == .name(k("Ink")),style.color.alpha == 1,
              try numbers(d[k("C")]) == [style.color.red,style.color.green,style.color.blue],
              try numbers(d[k("Rect")]) == [bounds.minX,bounds.minY,bounds.maxX,bounds.maxY] else {throw syntax.unsupported()}
        var width=1.0
        if let bs=d[k("BS")] {
            let border=try syntax.dictionary(bs)
            guard Set(border.keys).isSubset(of:Set(["W","S","Type"].map(k))),d[k("Border")] == nil,
                  border[k("S")] == nil || border[k("S")] == .name(k("S")),
                  border[k("Type")] == nil || border[k("Type")] == .name(k("Border")) else {throw syntax.unsupported()}
            if let w=border[k("W")] {width=try number(w)}
        } else if let border=d[k("Border")] {
            let n=try numbers(border);guard n.count==3,n[0]==0,n[1]==0 else {throw syntax.unsupported()};width=n[2]
        }
        var opacity=1.0
        if let ca=d[k("CA")] {opacity=try number(ca)}
        guard width==style.width,opacity==style.opacity else {throw syntax.unsupported()}
        // Alternate annotation-level paint/blend/dash defaults are outside
        // these two measured profiles, even if a viewer ignores them.
        guard ["IC","BE","BM","ca","AS","OC","MK","RD","DA","AAPL:AKExtras"].allSatisfy({d[k($0)] == nil}) else {throw syntax.unsupported()}
    }
    private static func appearance(_ d:[Data:T035PDFValue],syntax:T035PDFSyntax,bounds:CGRect)throws
        ->([Data:T035PDFValue],[Data:T035PDFValue],Data) {
        func k(_ s:String)->Data{syntax.key(s)}
        guard bounds.width>0,bounds.height>0,let value=d[k("AP")] else {throw syntax.unsupported()}
        let ap=try syntax.dictionary(value)
        guard Set(ap.keys)==[k("N")],case .reference?=ap[k("N")],let normal=ap[k("N")],
              case .stream(let form,let raw)=try syntax.resolve(normal),
              Set(form.keys).isSubset(of:Set(["Type","Subtype","FormType","BBox","Matrix","Resources","Length","Filter","DecodeParms"].map(k))),
              form[k("Type")] == .name(k("XObject")),form[k("Subtype")] == .name(k("Form")),
              form[k("FormType")] == nil || form[k("FormType")] == .number("1"),
              let bbox=form[k("BBox")],let resources=form[k("Resources")] else {throw syntax.unsupported()}
        func numbers(_ v:T035PDFValue)throws->[Double] {
            try syntax.array(v).map {item in
                guard case .number(let s)=try syntax.resolve(item),let n=Double(s),n.isFinite,
                      try T035PDFSyntax.sameNumber(s,String(n)) else {throw syntax.unsupported()};return n
            }
        }
        guard try numbers(bbox)==[0,0,bounds.width,bounds.height] else {throw syntax.unsupported()}
        if let matrix=form[k("Matrix")] {guard try numbers(matrix)==[1,0,0,1,0,0] else {throw syntax.unsupported()}}
        let decoded=try syntax.decodedStream(raw,dictionary:form)
        guard decoded.count<=1_048_576 else {throw OperationError(code:.resourceLimit)}
        return (form,try syntax.dictionary(resources),decoded)
    }
    /// Validate the actual saved payload against an independently supplied
    /// ORIGINAL fact, including retained stroke order and exact paint state.
    func requireAppearance(_ d:[Data:T035PDFValue],syntax:T035PDFSyntax,bounds:CGRect,strokes:[[PDFPoint]],
                           safePoint:()throws->Void)throws {
        try safePoint();try ReviewAdmission.strokes(strokes)
        try Self.metadata(d,syntax:syntax,bounds:bounds,style:style)
        try requirePaintBody(d,syntax:syntax,bounds:bounds,strokes:strokes,safePoint:safePoint)
    }
    /// RAW retained producer only. Original/final readers keep metadata() and
    /// its strict CA semantics. No dictionary with synthetic CA is constructed.
    func requireRetainedIntermediateAppearance(_ d:[Data:T035PDFValue],syntax:T035PDFSyntax,
                                               safePoint:()throws->Void)throws {
        func k(_ s:String)->Data{syntax.key(s)}
        let bounds=CGRect(x:32,y:92,width:116,height:66)
        guard profile == .sRGBRound,style.width == 8,style.opacity == 0.5,
              style.color == PDFColorValue(red:1,green:0,blue:0,alpha:1),
              d[k("Subtype")] == .name(k("Ink")),
              ["IC","BE","BM","ca","AS","OC","MK","RD","DA","Border"].allSatisfy({d[k($0)] == nil}),
              let border=d[k("BS")],case .dictionary(let bs)=border,Set(bs.keys)==[k("W")] else {throw syntax.unsupported()}
        func numbers(_ value:T035PDFValue?,_ expected:[Double])throws {
            guard case .array(let values)?=value,values.count==expected.count else {throw syntax.unsupported()}
            for (actual,n) in zip(values,expected) {
                guard case .number(let token)=actual,try T035PDFSyntax.sameNumber(token,String(n)) else {throw syntax.unsupported()}
            }
        }
        try numbers(d[k("Rect")],[32,92,148,158]);try numbers(d[k("C")],[1,0,0])
        guard case .number(let width)?=bs[k("W")],try T035PDFSyntax.sameNumber(width,"8") else {throw syntax.unsupported()}
        // Absent only is the exception. An explicit correct direct number is
        // still proved as actual metadata; null/type/indirect/conflicts refuse.
        if let ca=d[k("CA")] {
            guard case .number(let token)=ca,try T035PDFSyntax.sameNumber(token,"0.5") else {throw syntax.unsupported()}
        }
        // The existing importer never imports private SDK metadata; only AP
        // and InkList enter the held ORIGINAL. Actual paint is proved below,
        // without decoding or trusting an SDK-private duplicate dictionary.
        try safePoint()
        try requirePaintBody(d,syntax:syntax,bounds:bounds,
            strokes:[[.init(x:40,y:150),.init(x:140,y:150)]],safePoint:safePoint)
    }
    private func requirePaintBody(_ d:[Data:T035PDFValue],syntax:T035PDFSyntax,bounds:CGRect,strokes:[[PDFPoint]],
                                  safePoint:()throws->Void)throws {
        guard let list=d[syntax.key("InkList")] else {throw syntax.unsupported()}
        let actual=try syntax.array(list)
        guard actual.count==strokes.count else {throw syntax.unsupported()}
        for (value,stroke) in zip(actual,strokes) {
            try safePoint()
            let coordinates=try syntax.array(value).map{item->Double in
                guard case .number(let text)=try syntax.resolve(item),let n=Double(text),n.isFinite,
                      try T035PDFSyntax.sameNumber(text,String(n)) else {throw syntax.unsupported()};return n
            }
            guard coordinates==stroke.flatMap({[$0.x,$0.y]}) else {throw syntax.unsupported()}
        }
        let (_,resources,program)=try Self.appearance(d,syntax:syntax,bounds:bounds)
        func k(_ s:String)->Data{syntax.key(s)}
        let opacity=style.opacity
        let expectedKeys=Set((profile == .sRGBRound ? ["ColorSpace"]:[])+(opacity == 1 ? []:["ExtGState"]))
        guard Set(resources.keys)==Set(expectedKeys.map(k)) else {throw syntax.unsupported()}
        if profile == .sRGBRound {try Self.requireSRGB(resources,syntax:syntax)}
        if opacity != 1 {
            let states=try syntax.dictionary(resources[k("ExtGState")]!),state=try states[k("GS1")].map(syntax.dictionary)
            guard Set(states.keys)==[k("GS1")],let state,
                  Set(state.keys).isSubset(of:Set(["Type","CA","ca"].map(k))),
                  state[k("Type")] == nil || state[k("Type")] == .name(k("ExtGState")),
                  case .number(let a)?=state[k("CA")],try T035PDFSyntax.sameNumber(a,String(opacity)) else {throw syntax.unsupported()}
            if let fill=state[k("ca")] {guard case .number(let a)=fill,try T035PDFSyntax.sameNumber(a,String(opacity)) else {throw syntax.unsupported()}}
        }
        typealias T=T033ContentObserver.Token
        func n(_ values:[Double])->[T]{values.map{.number($0)}}
        func op(_ s:String)->[T]{[.op(s)]}
        var color=n([style.color.red,style.color.green,style.color.blue])+op("RG")
        if profile == .sRGBRound {color=[.name("CS1"),.op("CS")]+n([style.color.red,style.color.green,style.color.blue])+op("SC")}
        let weight=n([style.width])+op("w")
        let caps=n([profile == .sRGBRound ? 1:0])+op("J")+n([profile == .sRGBRound ? 1:0])+op("j")
        let alpha:[T]=opacity == 1 ? []:[.name("GS1"),.op("gs")]
        var local=[T](),global=[T]()
        for stroke in strokes {
            try safePoint()
            global+=op("q")+n([1,0,0,1,-bounds.minX,-bounds.minY])+op("cm")
            for (i,p) in stroke.enumerated() {
                if i%128==0 {try safePoint()}
                local+=n([p.x-bounds.minX,p.y-bounds.minY])+op(i==0 ? "m":"l")
                global+=n([p.x,p.y])+op(i==0 ? "m":"l")
                guard local.count<=100_000,global.count<=100_000 else {throw OperationError(code:.resourceLimit)}
            }
            local+=op("S");global+=op("S")+op("Q")
        }
        let tokens=try Self.plainPaintTokens(program,safePoint:safePoint)
        let clip=n([0,0,bounds.width,bounds.height])+op("re")+op("W")+op("n")
        // Exactly the literal DeviceRGB source and the two observed public
        // SDK path encodings. No operator evaluation, arbitrary nesting,
        // alternate paint assignments, dash/miter overrides or unused state.
        for geometry in [local,global] {
            var headers=[weight+caps+color+alpha,alpha+weight+caps+color]
            if profile == .deviceRGBButtMiter {
                let miter=n([10])+op("M")
                headers += [color+weight+alpha,weight+color+alpha,caps+color+weight+alpha,
                            weight+caps+miter+color+alpha,alpha+weight+caps+miter+color]
            }
            for header in headers {
                try safePoint()
                let body=header+geometry
                let recipes=[body,op("q")+body+op("Q"),op("q")+clip+body+op("Q"),op("q")+op("Q")+op("q")+clip+body+op("Q")]
                if recipes.contains(tokens) {try safePoint();return}
            }
        }
        throw syntax.unsupported()
    }
    /// Only newSelectedInk calls this entry, after its independent request and
    /// stored-selection/C/CA proofs. Original/retained callers keep the exact
    /// requireAppearance entry above, including mandatory explicit widths.
    func requireNewSelectedAppearance(_ d:[Data:T035PDFValue],syntax:T035PDFSyntax,bounds:CGRect,strokes:[[PDFPoint]],
                                      safePoint:()throws->Void)throws {
        // Request-derived NEW selected opaque black unit strokes only. The
        // original/retained readers still require explicit stored paint width.
        guard profile == .sRGBRound,style.width == 1,style.opacity == 1,
              style.color.red == 0,style.color.green == 0,style.color.blue == 0,style.color.alpha == 1 else {
            try requireAppearance(d,syntax:syntax,bounds:bounds,strokes:strokes,safePoint:safePoint)
            return
        }
        try safePoint();try ReviewAdmission.strokes(strokes)
        try Self.metadata(d,syntax:syntax,bounds:bounds,style:style)
        guard case .array(let actual)?=d[syntax.key("InkList")],actual.count == strokes.count else {throw syntax.unsupported()}
        for (value,stroke) in zip(actual,strokes) {
            try safePoint()
            guard case .array(let points)=value,points.count == stroke.count*2 else {throw syntax.unsupported()}
            for (coordinate,expected) in zip(points,stroke.flatMap({[$0.x,$0.y]})) {
                guard case .number(let token)=coordinate,try T035PDFSyntax.sameNumber(token,String(expected)) else {throw syntax.unsupported()}
            }
        }
        let (form,resources,program)=try Self.appearance(d,syntax:syntax,bounds:bounds)
        guard case .dictionary?=d[syntax.key("AP")],
              case .dictionary?=form[syntax.key("Resources")],
              Set(resources.keys) == [syntax.key("ColorSpace")],
              case .dictionary?=resources[syntax.key("ColorSpace")] else {throw syntax.unsupported()}
        try Self.requireSRGB(resources,syntax:syntax)
        typealias T=T033ContentObserver.Token
        let prefix:[T]=[.op("q"),.op("Q"),.op("q"),.number(0),.number(0),.number(bounds.width),.number(bounds.height),.op("re"),.op("W"),.op("n")]
        let paint:[T]=[.number(1),.op("J"),.number(1),.op("j"),.name("CS1"),.op("CS"),.number(0),.number(0),.number(0),.op("SC")]
        var path=[T]()
        for stroke in strokes {
            try safePoint()
            for (i,p) in stroke.enumerated() {
                if i%128 == 0 {try safePoint()}
                path += [.number(p.x-bounds.minX),.number(p.y-bounds.minY),.op(i == 0 ? "m":"l")]
            }
            path.append(.op("S"))
        }
        path.append(.op("Q"))
        let tokens=try Self.plainPaintTokens(program,safePoint:safePoint)
        // Two whole programs only. q/Q saves/restores; it does NOT reset state.
        // Default 1 belongs to the existing empty single-AP carrier in
        // SelectedContentAuthoring.mm, consumed on a fresh pixels() context.
        // Its only outer operators are q, identity cm, Selected Do, Q for this
        // proved BBox/Matrix/Rect. No general Form-inheritance claim is made.
        // The native literal comparison still must return on these SAME bytes.
        guard tokens == prefix+paint+path || tokens == prefix+[.number(1),.op("w")]+paint+path else {throw syntax.unsupported()}
        try safePoint()
    }
    static func plainPaintTokens(_ program:Data,safePoint:()throws->Void)throws->[T033ContentObserver.Token] {
        guard program.count<=1_048_576 else {throw OperationError(code:.resourceLimit)}
        let tokens=try T033ContentObserver.tokens(program)
        // The existing tokenizer exposes Double values. Prove its finite
        // numeric conversion lossless for this plain-token profile too: a
        // higher-precision contradictory operand must not round into equality.
        let words=program.split(whereSeparator:{[UInt8(0),9,10,12,13,32].contains($0)})
        guard words.count==tokens.count else {throw OperationError(code:.unsupportedContent)}
        for (i,pair) in zip(words,tokens).enumerated() {
            if i%128==0 {try safePoint()}
            let (raw,token)=pair
            guard let word=String(bytes:raw,encoding:.ascii) else {throw OperationError(code:.unsupportedContent)}
            switch token {
            case .number(let n):guard try T035PDFSyntax.sameNumber(word,String(n)) else {throw OperationError(code:.unsupportedContent)}
            case .op(let s):guard word==s else {throw OperationError(code:.unsupportedContent)}
            case .name(let s):guard word=="/"+s else {throw OperationError(code:.unsupportedContent)}
            default:throw OperationError(code:.unsupportedContent)
            }
        }
        return tokens
    }
    /// Exact payload identity of the previously measured public sRGB profile.
    /// Names and the candidate's own declaration do not set the expectation.
    static func requireSRGB(_ resources:[Data:T035PDFValue],syntax:T035PDFSyntax)throws {
        func k(_ s:String)->Data{syntax.key(s)}
        guard let c=resources[k("ColorSpace")] else {throw syntax.unsupported()}
        let spaces=try syntax.dictionary(c)
        guard Set(spaces.keys)==[k("CS1")],case .array(let a)?=spaces[k("CS1")],a.count==2,a[0] == .name(k("ICCBased")),
              case .reference=a[1],case .stream(let d,let raw)=try syntax.resolve(a[1]),
              Set(d.keys).isSubset(of:Set(["N","Alternate","Length","Filter","DecodeParms"].map(k))),
              d[k("N")] == .number("3"),d[k("Alternate")] == .name(k("DeviceRGB")) else {throw syntax.unsupported()}
        let bytes=try syntax.decodedStream(raw,dictionary:d)
        guard bytes.count==3144,SHA256.hash(data:bytes).map({String(format:"%02x",$0)}).joined()=="2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e" else {throw syntax.unsupported()}
    }
}
