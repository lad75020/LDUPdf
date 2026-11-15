import CoreGraphics
import Foundation
import PDFKit

/// Synchronous, stateless worker adapter. FoundationStageService owns the job,
/// descriptors, safe points and 12s deadline. PDFEngine owns preflight. All SDK
/// graphs remain inside NativeExecutionLane; the only product is immutable Data.
nonisolated enum PresentationService {
    struct Product: Sendable { let bytes: Data; let inspection: FoundationStageInspection }
    #if DEBUG
    enum QualificationFault {
        case payloadLoss, unselectedLoss, missingTargetOpacity, wrongTargetOpacity, selectedRetainedLoss
        case rawMetadataLoss, rawPaintLoss, rawFontLoss, rawImageLoss, finalTrailerLoss
    }
    #endif

    static func run(_ bytes: Data, request: FoundationStageRequest, credential: EphemeralPDFCredential?,
                    safePoint: () throws -> Void) throws -> Product {
        try produce(bytes, request:request, credential:credential, safePoint:safePoint, transform:nil)
    }
    #if DEBUG
    /// Observe the same actual producer before its strict verifier. The existing
    /// bounded beforeClose sideband owns capture; this returns identical bytes.
    static func captureForQualification(_ bytes: Data, request: FoundationStageRequest,
                                        credential: EphemeralPDFCredential?, safePoint: () throws -> Void,
                                        captureCandidate: @escaping (Data) -> Void) throws -> Product {
        try produce(bytes, request: request, credential: credential, safePoint: safePoint, transform: { candidate in
            captureCandidate(candidate)
            return candidate
        })
    }

    /// Inject AFTER the real producer, BEFORE the unchanged independent gate.
    /// The enclosing job still owns every descriptor and watchdog. No fake
    /// success, permission bypass or alternative production serializer.
    static func qualify(_ bytes:Data,request:FoundationStageRequest,credential:EphemeralPDFCredential?,
                        fault:QualificationFault,safePoint:() throws -> Void) throws -> Product {
        let rawLoss: Int
        switch fault {
        case .rawMetadataLoss: rawLoss = 1
        case .rawPaintLoss: rawLoss = 2
        case .rawFontLoss: rawLoss = 3
        case .rawImageLoss: rawLoss = 4
        default: rawLoss = 0
        }
        if rawLoss != 0 {
            return try produce(bytes,request:request,credential:credential,safePoint:safePoint,transform:nil,rawConservationLoss:rawLoss)
        }
        return try withoutActuallyEscaping(safePoint) { checkpoint in
        try produce(bytes,request:request,credential:credential,safePoint:checkpoint) { candidate in
            if fault == .finalTrailerLoss {
                // Ordinary actual PDFium full-save through the CURRENT bridge,
                // after the conserved call released its Process reservation.
                // No recursive NativeStage call or manufactured trailer bytes.
                let facts = try LDUPdfNativeStage.inspect(candidate,password:nil)
                let damaged = try native { try LDUPdfNativeStage.rewrite(candidate,password:nil,expectedFacts:facts,indices:[0]) }
                let a = try PresentationReadback.capture(candidate,selected:[],safePoint:checkpoint)
                let b = try PresentationReadback.capture(damaged,selected:[],safePoint:checkpoint)
                guard a.trailerID != b.trailerID else { throw OperationError(code:.verificationFailed) }
                return damaged
            }
            if case .content(.setMetadata(let fields)) = request.transport.operation.command {
                guard fault == .payloadLoss else { throw OperationError(code:.unsupportedContent) }
                // Remove one ACTUALLY requested field from the real authored
                // candidate, then run the same ordinary native/raw verifier.
                let damaged:MetadataFieldsValue
                if fields.title != nil { damaged = .init(title:nil,author:fields.author,subject:fields.subject,keywords:fields.keywords) }
                else if fields.author != nil { damaged = .init(title:fields.title,author:nil,subject:fields.subject,keywords:fields.keywords) }
                else if fields.subject != nil { damaged = .init(title:fields.title,author:fields.author,subject:nil,keywords:fields.keywords) }
                else if let keywords = fields.keywords, !keywords.isEmpty {
                    // Keep the requested key present but change its actual
                    // nonempty text: presence alone must not satisfy readback.
                    var changed = keywords; changed[0] += "!"
                    damaged = .init(title:fields.title,author:fields.author,subject:fields.subject,keywords:changed)
                }
                else if fields.keywords != nil { damaged = .init(title:fields.title,author:fields.author,subject:fields.subject,keywords:nil) }
                else { throw OperationError(code:.unsupportedContent) }
                return try writeMetadata(candidate,fields:damaged,safePoint:checkpoint)
            }
            let original = try snapshotObjects(candidate)
            guard let pages=original["pages"] as? [[[String:Any]]] else { throw OperationError(code:.verificationFailed) }
            guard case .content(.setPresentation(let spec)) = request.transport.operation.command else { throw OperationError(code:.unsupportedContent) }
            let tag=PresentationTagValue(elementID:spec.elementID,kind:spec.kind).rawValue
            let selected=Set(spec.pageIDs.compactMap { request.manifest.pageIDs.firstIndex(of:$0) })
            guard let target=pages.enumerated().first(where:{ index,rows in
                selected.contains(index) && rows.contains { $0["tag"] as? String == tag }
            }) else { throw OperationError(code:.verificationFailed) }
            let ordinal:Int, object:[String:Any]
            switch fault {
            case .payloadLoss, .missingTargetOpacity, .wrongTargetOpacity:
                ordinal=target.offset
                let matches=target.element.filter { $0["tag"] as? String == tag }
                guard matches.count == 1,let value=matches.first else { throw OperationError(code:.verificationFailed) }; object=value
            case .selectedRetainedLoss:
                ordinal=target.offset
                guard let value=target.element.first(where:{ $0["tag"] is NSNull }) else { throw OperationError(code:.verificationFailed) }; object=value
            case .unselectedLoss:
                guard let value=pages.enumerated().first(where:{ index,rows in !selected.contains(index) && !rows.isEmpty && !rows.contains { ($0["tag"] as? String) != nil } }),let first=value.element.first else { throw OperationError(code:.verificationFailed) }
                ordinal=value.offset; object=first
            case .rawMetadataLoss, .rawPaintLoss, .rawFontLoss, .rawImageLoss, .finalTrailerLoss:
                throw OperationError(code:.unsupportedContent)
            }
            guard let index=object["index"],let observedTag=object["tag"],let bounds=object["bounds"] else { throw OperationError(code:.verificationFailed) }
            var row:[String:Any] = ["page":ordinal,"action":"remove","index":index,
                "expectedTag":observedTag,"expectedBounds":bounds]
            if fault == .missingTargetOpacity || fault == .wrongTargetOpacity {
                // Model the resulting missing/wrong opacity EFFECT on the real
                // tagged draw. This does not claim to delete a raw gs operator.
                row["action"]="qualificationFillAlpha"
                row["alpha"]=fault == .missingTargetOpacity ? 255 : 179
            }
            let facts=try LDUPdfNativeStage.inspect(candidate,password:nil)
            return try rewrite(candidate,facts:facts,rows:[row],safePoint:checkpoint)
        }
        }
    }
    #endif

    /// Read-only: called by the same reserved FoundationStageJob, outside any
    /// RunStage callback/Process mutex. Each normal native inspection owns and
    /// releases its existing native owner before the next observation begins.
    static func inspectImported(_ bytes: Data, request: FoundationStageRequest,
                                credential: EphemeralPDFCredential?, safePoint: () throws -> Void) throws
        -> (FoundationStageInspection, [ImportedPresentationSelector]) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint(); try request.validate()
        guard request.phase == .presentationInspect,
              case .content(.hitTest(let page, let point)) = request.transport.operation.command,
              let index = request.manifest.pageIDs.firstIndex(of: page) else { throw OperationError(code: .revisionConflict) }
        let inspection = try PDFEngine.inspect(bytes, request: request, credential: credential)
        try PermissionAuthorizer.authorize(.copy, request: request.transport.operation, source: request.transport.sources[0], inspection: inspection.policy)
        guard !inspection.permissions.encrypted else { throw OperationError(code: .unsupportedContent) }
        try safePoint()
        // Existing native observation only; no new dictionary crosses the wire.
        let observed = try snapshotObjects(bytes)
        let independent = try PresentationReadback.capture(bytes, selected: [index], safePoint: safePoint)
        guard let pages = observed["pages"] as? [[[String: Any]]], pages.count == request.manifest.pageIDs.count,
              independent.pages.count == pages.count, let draws = independent.pages[index].draws,
              draws.count == pages[index].count else { throw OperationError(code: .unsupportedContent) }
        var result: [ImportedPresentationSelector] = []
        let live = context(request)
        for (offset, row) in pages[index].enumerated() {
            try safePoint()
            guard let ordinal = (row["index"] as? NSNumber)?.intValue, ordinal == offset,
                  let type = (row["type"] as? NSNumber)?.intValue, let bounds = row["bounds"] as? [NSNumber], bounds.count == 4,
                  draws[offset].tag == (row["tag"] as? String) else { throw OperationError(code: .verificationFailed) }
            guard row["tag"] is NSNull else { continue } // App tags have their separate exact mapping.
            let primitive: ImportedPresentationSelector.Primitive
            if type == 1, draws[offset].text != nil { primitive = .text }
            else if type == 2, draws[offset].rectangle != nil { primitive = .path }
            else { continue }
            let q = quad(bounds)
            guard point.x >= q.lowerLeft.x, point.x <= q.lowerRight.x,
                  point.y >= q.lowerLeft.y, point.y <= q.upperLeft.y else { continue }
            guard result.count < 64, let identity = live.pages.first(where: { $0.pageID == page }) else { throw OperationError(code: .resourceLimit) }
            let token = SelectionToken(sessionID: live.sessionID, revisionID: live.revisionID, pageID: page,
                engineObjectLocator: "pdfium:page-object:" + String(ordinal), boundingQuads: [q], contentFingerprint: identity.contentFingerprint)
            let value = try ImportedPresentationSelector(selector: ContentSelector(token: token), primitive: primitive)
            try value.validate(for: request); result.append(value)
        }
        try safePoint()
        return (inspection, result)
    }

    private struct Plan {
        let rows:[[String:Any]]
        let expected:[Int:[PresentationDraw]]
        let authored:[Int:Int]
    }
    private static func produce(_ bytes:Data,request:FoundationStageRequest,credential:EphemeralPDFCredential?,
                                safePoint:() throws -> Void,transform:((Data) throws -> Data)?,rawConservationLoss:Int = 0) throws -> Product {
        #if DEBUG
        // Fixed labels only: parent can identify the actual failed lifecycle
        // gate without logging document content/selection/path or changing wire.
        var diagnosticGate="preflight", completed=false
        defer { if !completed { NSLog("T036_GATE %@",diagnosticGate) } }
        #endif
        dispatchPrecondition(condition:.onQueue(NativeExecutionLane.queue))
        try safePoint(); try request.validate()
        guard request.phase == .presentationEdit, let options=request.presentation,
              case .content(let command)=request.transport.operation.command else { throw OperationError(code:.unsupportedContent) }
        try options.validate(command:command,manifest:request.manifest)
        // Actual descriptor/hash/page/signature/permission observation, not a
        // toolbar snapshot or a successful PDFKit unlock's Bool.
        let inspection=try PDFEngine.inspect(bytes,request:request,credential:credential)
        try PermissionAuthorizer.authorize(.edit,request:request.transport.operation,source:request.transport.sources[0],inspection:inspection.policy)
        guard inspection.signatureCount == 0, inspection.certificationPermissions.allSatisfy({ $0 == 0 }) else { throw OperationError(code:.permissionDenied) }
        guard !inspection.permissions.encrypted else { throw OperationError(code:.unsupportedContent) }
        let context=context(request)
        if let previous=options.previous { try previous.validate(in:context) }
        let ids:[PageID]
        let content:Bool
        switch command {
        case .setPresentation(let spec): ids=spec.pageIDs; content=true
        case .removePresentation: ids=options.previous!.spec.pageIDs; content=true
        case .setPageCrop(let pages,_): ids=pages; content=false
        case .setMetadata: ids=[]; content=false
        default: throw OperationError(code:.unsupportedContent)
        }
        let selected=Set(ids.compactMap { request.manifest.pageIDs.firstIndex(of:$0) })
        #if DEBUG
        diagnosticGate="source-readback"
        #endif
        let before=try PresentationReadback.capture(bytes,selected:content ? selected : [],safePoint:safePoint)
        guard before.pages.count == request.manifest.pageIDs.count else { throw OperationError(code:.revisionConflict) }
        try safePoint()
        let candidate:Data, expected:[Int:[PresentationDraw]], authored:[Int:Int]
        var metadata:MetadataFieldsValue?, crop:PDFRect?
        switch command {
        case .setMetadata(let fields):
            metadata=fields; expected=[:]; authored=[:]
            candidate=try writeMetadata(bytes,fields:fields,safePoint:safePoint)
        case .setPageCrop(_,let box):
            crop=box; expected=[:]; authored=[:]
            let rows=try ids.map { id -> [String:Any] in
                guard let index=request.manifest.pageIDs.firstIndex(of:id) else { throw OperationError(code:.revisionConflict) }
                let old=before.pages[index].geometry[0]
                let media=options.mediaBox ?? PDFRect(x:old.minX,y:old.minY,width:old.width,height:old.height)
                guard PresentationEditingOptions.contains(media,box) else { throw OperationError(code:.unsupportedContent) }
                return ["page":index,"action":"boxes","crop":array(box),"media":(options.mediaBox.map(array) as Any?) ?? NSNull()]
            }
            let facts=try LDUPdfNativeStage.inspect(bytes,password:nil)
            candidate=try rewrite(bytes,facts:facts,rows:rows,safePoint:safePoint)
        default:
            #if DEBUG
            diagnosticGate="selected-plan"
            #endif
            let plan=try plan(bytes,request:request,command:command,options:options,before:before)
            expected=plan.expected; authored=plan.authored
            let facts=try LDUPdfNativeStage.inspect(bytes,password:nil)
            #if DEBUG
            diagnosticGate="native-rewrite"
            #endif
            candidate=try rewrite(bytes,facts:facts,rows:plan.rows,safePoint:safePoint,rawLoss:rawConservationLoss)
        }
        try safePoint()
        let output=try transform?(candidate) ?? candidate
        guard !output.isEmpty, Int64(output.count) <= request.transport.stage.byteLimit,
              output.count <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code:.resourceLimit) }
        let after:PresentationReadback.Snapshot
        #if DEBUG
        diagnosticGate="saved-readback"
        #endif
        do { after=try PresentationReadback.capture(output,selected:content ? selected : [],safePoint:safePoint) }
        catch let error as OperationError where error.code == .cancelled { throw error }
        catch { throw OperationError(code:.fidelityRequiresReview) }
        #if DEBUG
        diagnosticGate="independent-conservation-and-draws"
        #endif
        try PresentationReadback.verify(before,after,selected:selected,content:content,metadata:metadata,crop:crop,media:options.mediaBox,
            expectedDraws:expected,authoredIndices:authored,safePoint:safePoint)
        // Reinspect the full saved candidate for permissions/signatures/count;
        // changing the source binding solely for this observation grants no FD.
        let savedFacts=try LDUPdfNativeStage.inspect(output,password:nil)
        #if DEBUG
        diagnosticGate="saved-facts"
        #endif
        let sourceFacts=try LDUPdfNativeStage.inspect(bytes,password:nil)
        guard NSDictionary(dictionary:savedFacts).isEqual(to:sourceFacts) else { throw OperationError(code:.fidelityRequiresReview) }
        try safePoint()
        #if DEBUG
        completed=true
        #endif
        return Product(bytes:output,inspection:inspection)
    }
    private static func plan(_ bytes:Data,request:FoundationStageRequest,command:EditingCommand,options:PresentationEditingOptions,
                             before:PresentationReadback.Snapshot) throws -> Plan {
        guard let objects=try snapshotObjects(bytes)["pages"] as? [[[String:Any]]], objects.count == before.pages.count else { throw OperationError(code:.verificationFailed) }
        let previous=options.previous
        let spec:PresentationSpecValue
        switch command {
        case .setPresentation(let next): spec=next
        case .removePresentation: guard let previous else { throw OperationError(code:.revisionConflict) }; spec=previous.spec
        default: throw OperationError(code:.unsupportedContent)
        }
        let tag=PresentationTagValue(elementID:spec.elementID,kind:spec.kind)
        _ = try PresentationElement(spec:spec,binding:.init(sessionID:request.transport.operation.sessionID,revisionID:request.transport.operation.expectedRevisionID),origin:.appCreated(tag:tag))
        let indices=spec.pageIDs.compactMap { request.manifest.pageIDs.firstIndex(of:$0) }
        guard indices.count == spec.pageIDs.count else { throw OperationError(code:.revisionConflict) }
        let currentTagged=try objects.enumerated().flatMap { page,rows -> [(Int,[String:Any])] in
            try rows.compactMap { row in
                guard let raw=row["tag"] as? String else { return nil }
                let observed=try PresentationTagValue(rawValue:raw)
                return observed.elementID == tag.elementID ? (page,row) : nil
            }
        }
        if previous == nil {
            guard currentTagged.isEmpty else { throw OperationError(code:.revisionConflict) }
        } else if case .appCreated(let expectedTag)=previous!.origin {
            guard currentTagged.count == indices.count, Set(currentTagged.map(\.0)) == Set(indices),
                  currentTagged.allSatisfy({ $0.1["tag"] as? String == expectedTag.rawValue }) else { throw OperationError(code:.revisionConflict) }
        } else {
            guard currentTagged.isEmpty else { throw OperationError(code:.revisionConflict) }
        }
        var rows=[[String:Any]](), expected=[Int:[PresentationDraw]](), authored=[Int:Int]()
        for (offset,index) in indices.enumerated() {
            guard var draws=before.pages[index].draws, draws.count == objects[index].count,
                  zip(draws,objects[index]).allSatisfy({ draw,row in draw.tag == (row["tag"] as? String) }) else { throw OperationError(code:.unsupportedContent) }
            let oldRow:[String:Any]?
            if let previous {
                switch previous.origin {
                case .appCreated:
                    oldRow=currentTagged.first(where:{ $0.0 == index })?.1
                case .imported(let selectors):
                    let selector=selectors[offset]
                    try selector.validate(in:context(request))
                    let prefix="pdfium:page-object:"
                    let locator=selector.token.engineObjectLocator
                    guard locator.hasPrefix(prefix), let ordinal=Int(locator.dropFirst(prefix.count)),
                          locator == prefix+String(ordinal), objects[index].indices.contains(ordinal) else { throw OperationError(code:.revisionConflict) }
                    let found=objects[index][ordinal]
                    guard found["tag"] is NSNull, let bounds=found["bounds"] as? [NSNumber],
                          bounds.count == 4, selector.token.boundingQuads == [quad(bounds)] else { throw OperationError(code:.revisionConflict) }
                    oldRow=found
                }
                guard let row=oldRow,let ordinal=(row["index"] as? NSNumber)?.intValue,draws.indices.contains(ordinal),
                      draws[ordinal].tag == (row["tag"] as? String) else { throw OperationError(code:.revisionConflict) }
                if case .appCreated=previous.origin {
                    let old=try authoredDraw(previous.spec,offset:offset,page:index,crop:before.pages[index].geometry[1])
                    guard PresentationReadback.matchesAuthored(draws[ordinal],old) else { throw OperationError(code:.revisionConflict) }
                }
            } else { oldRow=nil }
            let ordinal=(oldRow?["index"] as? NSNumber)?.intValue ?? (spec.kind == .background ? 0 : draws.count)
            var row:[String:Any] = ["page":index,"action":oldRow == nil ? "add" : "edit","index":ordinal,
                "expectedTag":oldRow?["tag"] ?? NSNull(),"expectedBounds":oldRow?["bounds"] ?? NSNull()]
            if oldRow != nil { draws.remove(at:ordinal) }
            if case .removePresentation=command { row["action"]="remove" }
            else {
                let draw=try authoredDraw(spec,offset:offset,page:index,crop:before.pages[index].geometry[1])
                let rgba=try components(spec)
                let position=draw.origin ?? CGPoint.zero
                row.merge(["kind":spec.kind.rawValue,"text":draw.text ?? "","size":draw.fontSize ?? 12,
                    "position":[Double(position.x),Double(position.y)],"rect":(draw.rectangle.map { [Double($0.minX),Double($0.minY),Double($0.maxX),Double($0.maxY)] } as Any?) ?? NSNull(),
                    "rgba":rgba,"tag":tag.rawValue]) { _,new in new }
                draws.insert(draw,at:ordinal); authored[index]=ordinal
            }
            rows.append(row); expected[index]=draws
        }
        return Plan(rows:rows,expected:expected,authored:authored)
    }

    /// The input bytes are not retained in Plan. Obtain actual saved object
    /// indices/tags before mutation; no label/appearance-based watermark guess.
    private static func snapshotObjects(_ bytes:Data) throws -> [String:Any] {
        try native { try LDUPdfNativeStage.presentationObjects(bytes) }
    }
    private static func context(_ request:FoundationStageRequest)->SelectionContext {
        let operation=request.transport.operation, hash=request.transport.sources[0].revision.contentHash
        return .init(sessionID:operation.sessionID,revisionID:operation.expectedRevisionID,pages:request.manifest.pageIDs.map { page in
            .init(pageID:page,contentFingerprint:ReceiverCapabilities.hash(Data((hash+":"+operation.sessionID.rawValue.uuidString+":"+operation.expectedRevisionID.rawValue.uuidString+":"+page.rawValue.uuidString).utf8)))
        })
    }
    private static func quad(_ bounds:[NSNumber])->PDFQuad {
        PDFQuad(lowerLeft:.init(x:bounds[0].doubleValue,y:bounds[1].doubleValue),lowerRight:.init(x:bounds[2].doubleValue,y:bounds[1].doubleValue),
                upperRight:.init(x:bounds[2].doubleValue,y:bounds[3].doubleValue),upperLeft:.init(x:bounds[0].doubleValue,y:bounds[3].doubleValue))
    }
    private static func array(_ box:PDFRect)->[Double] { [box.x,box.y,box.x+box.width,box.y+box.height] }
    private static func components(_ spec:PresentationSpecValue) throws -> [Int] {
        if let a=spec.color,let b=spec.style?.color,a != b { throw OperationError(code:.unsupportedContent) }
        let c=spec.color ?? spec.style?.color ?? .init(red:0,green:0,blue:0,alpha:1)
        try c.validate()
        let values=[c.red,c.green,c.blue,c.alpha*spec.opacity].map { Int(($0*255).rounded()) }
        guard values[3] > 0 else { throw OperationError(code:.unsupportedContent) }; return values
    }
    private static func authoredDraw(_ spec:PresentationSpecValue,offset:Int,page:Int,crop:CGRect) throws -> PresentationDraw {
        try spec.validate(); let color=try components(spec), tag=PresentationTagValue(elementID:spec.elementID,kind:spec.kind).rawValue
        let rgb=color.prefix(3).map { Double($0)/255 }, alpha=Double(color[3])/255
        if spec.kind == .background {
            guard spec.value.isEmpty,spec.style == nil,spec.position == nil,spec.color != nil else { throw OperationError(code:.unsupportedContent) }
            return .init(tag:tag,rectangle:crop,text:nil,origin:nil,fontSize:nil,color:rgb,alpha:alpha)
        }
        let style=spec.style ?? .init(fontName:"Helvetica",fontSize:12,color:nil,alignment:.left)
        guard style.fontName == "Helvetica" else { throw OperationError(code:.fidelityRequiresReview) }
        guard style.alignment == nil || style.alignment == .left,Double(Float(style.fontSize)) == style.fontSize else { throw OperationError(code:.unsupportedContent) }
        let text:String
        switch spec.kind {
        case .bates:
            guard spec.value.isEmpty,let start=spec.batesStart,let padding=spec.batesPadding,let prefix=spec.batesPrefix,let suffix=spec.batesSuffix else { throw OperationError(code:.unsupportedContent) }
            let (number,overflow)=start.addingReportingOverflow(offset); guard !overflow else { throw OperationError(code:.resourceLimit) }
            let digits=String(number); text=prefix+String(repeating:"0",count:max(0,padding-digits.count))+digits+suffix
        case .pageNumber:
            guard spec.value.components(separatedBy:"{page}").count == 2 else { throw OperationError(code:.unsupportedContent) }
            text=spec.value.replacingOccurrences(of:"{page}",with:String(page+1))
        default:text=spec.value
        }
        guard !text.isEmpty,text.utf8.count <= 4096,text.utf8.allSatisfy({ (32...126).contains($0) }) else { throw OperationError(code:.unsupportedContent) }
        let fallback:PDFPoint
        switch spec.kind {
        case .header:fallback = .init(x:crop.minX+24,y:crop.maxY-24)
        case .footer,.pageNumber,.bates:fallback = .init(x:crop.minX+24,y:crop.minY+24)
        default:fallback = .init(x:crop.minX+24,y:crop.midY)
        }
        let point=spec.position ?? fallback
        guard [point.x,point.y].allSatisfy({ abs($0) <= 1_000_000 && Double(Float($0)) == $0 }),crop.contains(CGPoint(x:point.x,y:point.y)) else { throw OperationError(code:.unsupportedContent) }
        return .init(tag:tag,rectangle:nil,text:text,origin:CGPoint(x:point.x,y:point.y),fontSize:style.fontSize,color:rgb,alpha:alpha)
    }
    private static func writeMetadata(_ bytes:Data,fields:MetadataFieldsValue,safePoint:() throws -> Void) throws -> Data {
        try fields.validate()
        let facts=try LDUPdfNativeStage.inspect(bytes,password:nil)
        var failure:(any Error)?
        let result:Data
        do {
            result=try withoutActuallyEscaping(safePoint) { check in
                try native { try LDUPdfNativeStage.authorInfo(bytes,expectedFacts:facts,title:fields.title,author:fields.author,
                    subject:fields.subject,keywords:fields.keywords,safePoint:{
                        do { try check(); return true } catch { failure=error;return false }
                    }) }
            }
        } catch { if let failure { throw failure };throw error }
        if let failure { throw failure };return result
    }
    private static func rewrite(_ bytes:Data,facts:[String:Any],rows:[[String:Any]],safePoint:() throws -> Void,rawLoss:Int = 0) throws -> Data {
        var failure:(any Error)?
        let result:Data
        do {
            result=try withoutActuallyEscaping(safePoint) { checkpoint in
                let check = { () -> Bool in do { try checkpoint();return true } catch { failure=error;return false } }
                #if DEBUG
                if rawLoss != 0 {
                    return try native { try LDUPdfNativeStage.presentationRawLossForQualification(bytes,expectedFacts:facts,plan:["rows":rows],loss:rawLoss,safePoint:check) }
                }
                #endif
                return try native { try LDUPdfNativeStage.presentationRewriteChecked(bytes,expectedFacts:facts,plan:["rows":rows],safePoint:check) }
            }
        } catch { if let failure { throw failure };throw error }
        if let failure { throw failure };return result
    }
    private static func native<T>(_ body:() throws -> T) throws -> T {
        do { return try body() }
        catch let error as OperationError { throw error }
        catch {
            let code:OperationErrorCode
            switch (error as NSError).code {
            case 1:code = .invalidPDF
            case 2:code = .resourceLimit
            case 3:code = .cancelled
            case 5:code = .unsupportedContent
            case 8:code = .permissionDenied
            case 9:code = .fidelityRequiresReview
            case 10:code = .revisionConflict
            default:code = .verificationFailed
            }; throw OperationError(code:code)
        }
    }
}
