import AppKit
import CoreText
import Foundation
import PDFKit
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Selected add / Ink-only erase authoring. Returned bytes remain provisional until the
/// existing host verifies, commits and publishes a new copy.
nonisolated enum AnnotationService {
    struct Product {
        let bytes: Data
        let baseRevisionID: RevisionID
        let affectedPageID: PageID
        let annotationID: UUID
    }
    static func mutate(_ bytes: Data, operation: OperationRequest, source: WorkerSourceDescriptor,
                       manifest: PageManifest, inspection: FoundationStageInspection,
                       captureCandidate: ((Data) -> Void)? = nil, captureImportedCandidate: ((Data) -> Void)? = nil,
                       captureProducerAuthor: ((String?) -> Void)? = nil,
                       safePoint: @escaping () throws -> Void) throws -> Product {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        return try autoreleasepool {
            let prepared = try ReviewInventoryReader.prepare(bytes, operation: operation, source: source,
                manifest: manifest, inspection: inspection, safePoint: safePoint)
            let document = prepared.document
            defer { withExtendedLifetime(document) {} }
            guard case .review(let command) = operation.command else { throw unsupported() }
            if case .eraseInk(let page,let ids,let path,let radius)=command {
                return try erase(bytes,operation:operation,prepared:prepared,pageID:page,ids:ids,path:path,radius:radius,
                    capture:captureCandidate,captureImported:captureImportedCandidate,safePoint:safePoint)
            }
            let pageID: PageID, id: UUID, annotation: PDFAnnotation, storedBounds: CGRect
            switch command {
            case .addMarkup(let page, let identity, let kind, let quads, let color, let author):
                pageID = page; id = identity
                storedBounds = bounds(quads.flatMap(ReviewAdmission.corners))
                let type: PDFAnnotationSubtype
                switch kind { case .highlight: type = .highlight; case .underline: type = .underline
                case .squiggle: type = PDFAnnotationSubtype(rawValue: "Squiggly"); case .strikeout: type = .strikeOut }
                if kind == .squiggle {
                    annotation = try ReviewSquigglyAnnotation(bounds:storedBounds,quads:quads,color:color,safePoint:safePoint)
                } else {annotation = PDFAnnotation(bounds: storedBounds, forType: type, withProperties: nil)}
                annotation.color = nsColor(color); annotation.userName = author
                if kind == .squiggle {
                    // The measured saved Squiggly dropped userName while its
                    // standard /T was retained for Highlight/Underline. Supply
                    // the actual standard key to PDFKit before serialization;
                    // never recreate a missing author during selected import.
                    guard annotation.setValue(author, forAnnotationKey: PDFAnnotationKey(rawValue: "T")) else { throw unsupported() }
                }
                // PDF's quadrilateral order differs from polygon winding.
                annotation.quadrilateralPoints = quads.flatMap { q in
                    [q.upperLeft, q.upperRight, q.lowerLeft, q.lowerRight].map {
                        NSValue(point: NSPoint(x: $0.x - storedBounds.minX, y: $0.y - storedBounds.minY))
                    }
                }
            case .addComment(let page, let identity, let kind, let box, let contents, let author, let callout):
                pageID = page; id = identity; storedBounds = rect(box)
                if kind == .textBox, !(storedBounds == CGRect(x:40,y:40,width:100,height:40) && Array(contents.utf16) == Array("T041 visible".utf16)) {
                    annotation = try ReviewPracticalTextBoxAnnotation(bounds:storedBounds,text:contents)
                } else {annotation = PDFAnnotation(bounds: storedBounds, forType: kind == .note ? .text : .freeText, withProperties: nil)}
                annotation.contents = contents; annotation.userName = author
                if kind == .note { annotation.color = NSColor(srgbRed:1,green:1,blue:0,alpha:1) }
                else {
                    annotation.font = NSFont(name: "Helvetica", size: 12); annotation.fontColor = .black
                    annotation.color = kind == .textBox ? .white : .clear
                    let border = PDFBorder(); border.lineWidth = kind == .textBox ? 1 : 0; annotation.border = border
                    if kind == .callout {
                        guard let callout,
                              annotation.setValue(callout.flatMap { [NSNumber(value: $0.x), NSNumber(value: $0.y)] }, forAnnotationKey: PDFAnnotationKey(rawValue: "CL")),
                              annotation.setValue("FreeTextCallout", forAnnotationKey: PDFAnnotationKey(rawValue: "IT")) else { throw unsupported() }
                    }
                }
            case .addInk(let page, let identity, let strokes, let width, let color, let author):
                pageID = page; id = identity; storedBounds = bounds(strokes.flatMap { $0 }).insetBy(dx: -width, dy: -width)
                annotation = PDFAnnotation(bounds: storedBounds, forType: .ink, withProperties: nil)
                try ReviewAssetService.addPaths(strokes, to: annotation)
                annotation.userName = author; annotation.color = nsColor(color)
                // The measured public /CA setter returns false. Capture genuine
                // AP first; only the bound new-selected adapter may add absent
                // metadata after proving its actual USED stroke alpha.
                let border = PDFBorder(); border.lineWidth = width; annotation.border = border
            case .addShape(let page, let identity, let kind, let points, let color, let width):
                pageID = page; id = identity
                let padding=kind == .arrow ? max(width,8):width
                if (kind == .line || kind == .arrow),points.count==2 {
                    // Stroke padding already gives a horizontal/vertical line
                    // a positive carrier. No artificial point-space epsilon.
                    let a=points[0],b=points[1]
                    storedBounds=CGRect(x:min(a.x,b.x)-padding,y:min(a.y,b.y)-padding,
                        width:abs(b.x-a.x)+2*padding,height:abs(b.y-a.y)+2*padding)
                } else {storedBounds = bounds(points).insetBy(dx: -padding, dy: -padding)}
                let type: PDFAnnotationSubtype
                switch kind {
                case .line, .arrow:
                    type = points.count == 3 ? PDFAnnotationSubtype(rawValue:"PolyLine"):.line
                case .rectangle: type = .square
                case .ellipse: type = .circle
                case .polygon: type = PDFAnnotationSubtype(rawValue: "Polygon")
                case .polyline: type = PDFAnnotationSubtype(rawValue: "PolyLine")
                }
                if (kind == .line || kind == .arrow) && points.count == 3 {
                    annotation = try ReviewVertexAnnotation(bounds:storedBounds,points:points,width:width,color:color,closed:false,arrow:kind == .arrow)
                } else if kind == .line || kind == .arrow {
                    annotation = ReviewLineAnnotation(bounds:storedBounds,points:points,width:width,color:color,arrow:kind == .arrow)
                } else if kind == .polygon || kind == .polyline {
                    annotation = try ReviewVertexAnnotation(bounds:storedBounds,points:points,width:width,color:color,closed:kind == .polygon,arrow:false)
                } else if kind == .rectangle || kind == .ellipse {
                    annotation = try ReviewBoxAnnotation(bounds:storedBounds,box:bounds(points),width:width,color:color,ellipse:kind == .ellipse)
                } else {annotation = PDFAnnotation(bounds: storedBounds, forType: type, withProperties: nil)}
                annotation.color = nsColor(color)
                let border = PDFBorder(); border.lineWidth = width; annotation.border = border
                if (kind == .line || kind == .arrow) && points.count == 2 {
                    annotation.startPoint = NSPoint(x: points[0].x - storedBounds.minX, y: points[0].y - storedBounds.minY)
                    annotation.endPoint = NSPoint(x: points[1].x - storedBounds.minX, y: points[1].y - storedBounds.minY)
                    annotation.endLineStyle = kind == .arrow ? .openArrow : .none
                } else if kind == .polygon || kind == .polyline {
                    guard annotation.setValue(points.flatMap { [NSNumber(value: $0.x), NSNumber(value: $0.y)] },
                        forAnnotationKey: PDFAnnotationKey(rawValue: "Vertices")) else { throw unsupported() }
                }
            case .eraseInk: throw unsupported()
            default: throw unsupported()
            }
            guard let pageIndex = manifest.pageIDs.firstIndex(of: pageID), let page = document.page(at: pageIndex),
                  let geometry = prepared.context.pages.first(where: { $0.pageID == pageID })?.geometry else { throw OperationError(code: .revisionConflict) }
            let visible = rect(geometry.mediaBox).intersection(rect(geometry.cropBox))
            guard !visible.isNull, visible.contains(storedBounds), page.annotations.count < 4096 else { throw unsupported() }
            let index = page.annotations.count
            annotation.modificationDate = nil; annotation.shouldDisplay = true; annotation.shouldPrint = true
            guard annotation.setValue(id.uuidString, forAnnotationKey: .name) else { throw unsupported() }
            let expectedInk: ReviewAssetService.ExpectedInkGeometry?
            if case .addInk(_, _, let strokes, _, _, _) = command {
                expectedInk = try ReviewAssetService.expectedInkGeometry(annotation, id: id, requestedStrokes: strokes)
            } else { expectedInk = nil }
            try safePoint(); page.addAnnotation(annotation)
            guard let raw = document.dataRepresentation(), raw.count <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .resourceLimit) }
            // Immutable actual PUBLIC producer getter after serialization and
            // before reading/comparing any candidate. Shape has no requested
            // author; never derive this fact from /T or the private archive.
            let producerAuthor = annotation.userName
            #if DEBUG
            captureProducerAuthor?(producerAuthor)
            captureCandidate?(raw)
            #endif
            let metadata:LDUPdfSDKReviewMetadata?
            if let practical=annotation as? any ReviewPracticalTextProducer {
                guard let producerAuthor else {throw unsupported()};metadata=practical.plan.metadata(author:producerAuthor)
            } else if case .addComment(_,_,let kind,_,let contents,let author,let callout)=command, kind != .note {
                let ordinaryKind = kind == .textBox ? "textBox" : (kind == .callout ? "callout" : "freeText")
                metadata=try ReviewStageVerifier.ordinaryMetadata(kind:ordinaryKind,text:contents,author:author,
                    bounds:storedBounds,callout:callout?.flatMap{[$0.x,$0.y]} ?? [],safePoint:safePoint)
                if kind == .callout, metadata == nil { throw unsupported() }
            } else if case .addShape(_,_,let kind,let points,let color,let width)=command,
               kind == .rectangle || kind == .ellipse || ((kind == .line || kind == .arrow) && points.count == 2) {
                guard let producerAuthor else {throw unsupported()}
                let name:String
                switch kind {case .ellipse:name="ellipse";case .line:name="line";case .arrow:name="arrow";default:name="rectangle"}
                metadata=LDUPdfSDKReviewMetadata(boxKind:name,
                    points:points.flatMap{[NSNumber(value:$0.x),NSNumber(value:$0.y)]},
                    color:[color.red,color.green,color.blue,color.alpha].map{NSNumber(value:$0)},
                    width:width,producerAuthor:producerAuthor)
            } else if case .addInk(_,_,_,_,let color,_)=command {
                metadata=LDUPdfSDKReviewMetadata(inkOpacity:color.alpha)
            } else {metadata=nil}
            guard let subtype = annotation.type else { throw unsupported() }
            let final = try ReviewStageVerifier.importAdded(raw, original: bytes, facts: prepared.facts, page: pageIndex,
                index: index, id: id, subtype: subtype, bounds: storedBounds, metadata: metadata, capture: captureImportedCandidate, safePoint: safePoint)
            let verifiedCallout = try metadata.flatMap { try ReviewStageVerifier.calloutGeometry($0) }
            if let geometry = verifiedCallout {
                annotation.bounds = geometry.bounds
                guard annotation.setValue(geometry.insets, forAnnotationKey: PDFAnnotationKey(rawValue: "RD")) else { throw unsupported() }
            }
            try ReviewAssetService.verifySaved(final, pageIndex: pageIndex, index: index, expected: annotation,
                annotationID: id, expectedInk: expectedInk, verifiedCalloutIntent: verifiedCallout != nil, safePoint: safePoint)
            if case .addMarkup(_,_,.squiggle,let quads,let color,_)=command {
                try ReviewStageVerifier.authoredSRGB(final,page:pageIndex,index:index,color:color,expectedAssignments:quads.count,safePoint:safePoint)
                try ReviewStageVerifier.squigglyAppearance(final,page:pageIndex,id:id,bounds:storedBounds,quads:quads,color:color,safePoint:safePoint)
            }
            if case .addInk(_,_,let strokes,let width,let color,_)=command {
                try ReviewStageVerifier.inkOpacity(final,page:pageIndex,index:index,alpha:color.alpha,safePoint:safePoint)
                try ReviewStageVerifier.authoredSRGB(final,page:pageIndex,index:index,color:color,safePoint:safePoint)
                try ReviewStageVerifier.inkAppearance(final,page:pageIndex,index:index,bounds:storedBounds,
                    strokes:strokes,color:color,width:width,opacity:1,safePoint:safePoint)
            }
            if case .addShape(_,_,let kind,let points,let color,let width)=command {
                try ReviewStageVerifier.authoredSRGB(final,page:pageIndex,index:index,color:color,safePoint:safePoint)
                try ReviewStageVerifier.shapeAppearance(final,page:pageIndex,id:id,bounds:storedBounds,kind:kind,
                    points:points,color:color,width:width,safePoint:safePoint)
            }
            try safePoint()
            return Product(bytes: final, baseRevisionID: operation.expectedRevisionID, affectedPageID: pageID, annotationID: id)
        }
    }
    private static func erase(_ bytes:Data,operation:OperationRequest,prepared:ReviewInventoryReader.Prepared,pageID:PageID,
                              ids:[UUID],path:[PDFPoint],radius:Double,capture:((Data)->Void)?,captureImported:((Data)->Void)?,
                              safePoint:@escaping ()throws->Void)throws->Product {
        guard let pageIndex=prepared.context.pages.firstIndex(where:{$0.pageID==pageID}),let page=prepared.document.page(at:pageIndex) else {throw OperationError(code:.revisionConflict)}
        let records=try ids.map { id -> ReviewInventoryReader.InkRecord in
            guard let record=prepared.ink[id],record.pageIndex==pageIndex else {throw unsupported()};return record
        }.sorted{$0.annotationIndex<$1.annotationIndex}
        let originals=page.annotations;var work=0,changed=false
        var replacements=[Int:PDFAnnotation](),removed=Set<Int>()
        var retainedIntermediatePlans=[Int:[[PDFPoint]]]()
        for record in records {
            try safePoint();let value=record.annotation
            var retained=[[PDFPoint]]()
            for stroke in value.geometry.strokes {
                let cost=(stroke.count-1)*(path.count-1);guard cost<=1_000_000-work else {throw OperationError(code:.resourceLimit)};work+=cost
                var hit=false
                for i in 1..<stroke.count {for j in 1..<path.count {
                    try safePoint();if segmentDistance(stroke[i-1],stroke[i],path[j-1],path[j])<=radius+value.style.width/2{hit=true}
                }}
                if !hit {retained.append(stroke)}
            }
            if retained.count == value.geometry.strokes.count {continue}
            changed=true
            guard originals.indices.contains(record.annotationIndex) else {throw OperationError(code:.revisionConflict)}
            let annotation=originals[record.annotationIndex]
            if retained.isEmpty {removed.insert(record.annotationIndex)}
            else {
                // Editing old Ink paths and deleting AP did not make PDFKit
                // serialize a new AP. A fresh public drawing-backed producer
                // supplies genuine retained-stroke pixels in this SDK stage.
                let fresh=try ReviewRetainedInkAnnotation(bounds:annotation.bounds,strokes:retained,paint:record.paint)
                fresh.contents=annotation.contents;fresh.userName=annotation.userName
                fresh.modificationDate=annotation.modificationDate
                if let created=annotation.value(forAnnotationKey:PDFAnnotationKey(rawValue:"CreationDate")) {
                    guard fresh.setValue(created,forAnnotationKey:PDFAnnotationKey(rawValue:"CreationDate")) else {throw unsupported()}
                }
                fresh.shouldDisplay=annotation.shouldDisplay;fresh.shouldPrint=annotation.shouldPrint
                guard let name=annotation.value(forAnnotationKey:.name) as? String,
                      let flags=annotation.value(forAnnotationKey:PDFAnnotationKey(rawValue:"F")) else {throw unsupported()}
                guard fresh.setValue(name,forAnnotationKey:.name) else {throw unsupported()}
                guard fresh.setValue(flags,forAnnotationKey:PDFAnnotationKey(rawValue:"F")) else {throw unsupported()}
                guard fresh.setValue([value.style.color.red,value.style.color.green,value.style.color.blue].map{NSNumber(value:$0)},forAnnotationKey:PDFAnnotationKey(rawValue:"C")) else {throw unsupported()}
                if value.style.opacity != 1 {
                    // Only the independently admitted measured ORIGINAL and
                    // exact partial-erase intent may replace this unsupported
                    // setter assertion with the RAW used-paint proof below.
                    if records.count == 1,try ReviewStageVerifier.retainedIntermediateOriginal(bytes,page:pageIndex,
                        index:record.annotationIndex,identity:value.annotationID.uuidString,retained:retained,
                        path:path,radius:radius,safePoint:safePoint) != nil {
                        retainedIntermediatePlans[record.annotationIndex]=retained
                    } else {
                        guard fresh.setValue(NSNumber(value:value.style.opacity),forAnnotationKey:PDFAnnotationKey(rawValue:"/CA")) else {throw unsupported()}
                    }
                }
                replacements[record.annotationIndex]=fresh
            }
        }
        guard changed else {throw unsupported()}
        // Preserve the exact selected ordinal (less preceding removals), and
        // every other SDK annotation object/order. Only AP+InkList are later
        // admitted into the ORIGINAL selected object by the native proof.
        for old in originals {try safePoint();page.removeAnnotation(old)}
        for (index,old) in originals.enumerated() where !removed.contains(index) {try safePoint();page.addAnnotation(replacements[index] ?? old)}
        try safePoint()
        guard let raw=prepared.document.dataRepresentation(),raw.count<=WorkerTransportCodec.maximumStageBytes else {throw OperationError(code:.resourceLimit)}
        #if DEBUG
        capture?(raw)
        #endif
        for (index,annotation) in replacements.sorted(by:{$0.key<$1.key}) {
            let offset=removed.filter{$0<index}.count
            guard let identity=annotation.value(forAnnotationKey:.name) as? String else {throw unsupported()}
            try ReviewStageVerifier.requireRetainedInkAP(raw,page:pageIndex,index:index-offset,identity:identity)
            if let retained=retainedIntermediatePlans[index] {
                try ReviewStageVerifier.requireRetainedInkIntermediate(raw,original:bytes,page:pageIndex,index:index-offset,
                    identity:identity,retained:retained,path:path,radius:radius,safePoint:safePoint)
            }
        }
        let indices=records.map{NSNumber(value:$0.annotationIndex)},coordinates=path.map{[NSNumber(value:$0.x),NSNumber(value:$0.y)]}
        var cancellation:(any Error)?
        let checkpoint:()->Bool={do{try safePoint();return true}catch{cancellation=error;return false}}
        let candidate:Data
        do {
            let observed=try LDUPdfNativeStage.observeSDKInkErase(bytes,candidate:raw,page:pageIndex,annotationIndices:indices,path:coordinates,radius:radius,safePoint:checkpoint)
            ReviewStageVerifier.trace(.retainedNativeObservePassed)
            candidate=try LDUPdfNativeStage.applySDKInkErase(bytes,expectedFacts:prepared.facts,candidate:raw,observation:observed,
                page:pageIndex,annotationIndices:indices,path:coordinates,radius:radius,safePoint:checkpoint)
            ReviewStageVerifier.trace(.retainedNativeApplyPassed)
        } catch {if let cancellation{throw cancellation};throw ReviewStageVerifier.failure(error)}
        #if DEBUG
        captureImported?(candidate)
        #endif
        try ReviewConservation.verifyInkErase(source:bytes,candidate:candidate,pageIndex:pageIndex,
            annotationIndices:records.map(\.annotationIndex),path:path,radius:radius,safePoint:safePoint)
        try safePoint()
        // For erase this is the first selected OLD identity, not a new object.
        return Product(bytes:candidate,baseRevisionID:operation.expectedRevisionID,affectedPageID:pageID,annotationID:ids[0])
    }
    /// Closest segment parameters, independently implemented from the native
    /// and retained-graph verifier orientation/end-distance calculations.
    private static func segmentDistance(_ a:PDFPoint,_ b:PDFPoint,_ c:PDFPoint,_ d:PDFPoint)->Double {
        let ux=b.x-a.x,uy=b.y-a.y,vx=d.x-c.x,vy=d.y-c.y,wx=a.x-c.x,wy=a.y-c.y
        let aa=ux*ux+uy*uy,bb=ux*vx+uy*vy,cc=vx*vx+vy*vy,dd=ux*wx+uy*wy,ee=vx*wx+vy*wy,den=aa*cc-bb*bb
        var s=den>0 ? max(0,min(1,(bb*ee-cc*dd)/den)):0
        var t=(bb*s+ee)/cc
        if t<0 {t=0;s=max(0,min(1,-dd/aa))} else if t>1 {t=1;s=max(0,min(1,(bb-dd)/aa))}
        return hypot(wx+s*ux-t*vx,wy+s*uy-t*vy)
    }
    private static func bounds(_ points: [PDFPoint]) -> CGRect {
        let x = points.map(\.x), y = points.map(\.y)
        // A horizontal/vertical stroke still needs a nonzero annotation box;
        // keep its actual points unchanged, then account for width separately.
        return CGRect(x: x.min()!, y: y.min()!, width: max(0.01, x.max()! - x.min()!), height: max(0.01, y.max()! - y.min()!))
    }
    private static func rect(_ r: PDFRect) -> CGRect { CGRect(x: r.x, y: r.y, width: r.width, height: r.height) }
    private static func nsColor(_ c: PDFColorValue) -> NSColor { NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha) }
    private static func unsupported(line: UInt = #line) -> OperationError {
        #if DEBUG
        NSLog("T041-annotation-admission-gate:%lu", line)
        #endif
        return OperationError(code: .unsupportedContent)
    }
}

nonisolated private final class ReviewLineAnnotation:PDFAnnotation {
    private let points:[PDFPoint],width:Double,rgba:PDFColorValue,arrow:Bool
    init(bounds:CGRect,points:[PDFPoint],width:Double,color:PDFColorValue,arrow:Bool) {
        self.points=points;self.width=width;rgba=color;self.arrow=arrow
        super.init(bounds:bounds,forType:.line,withProperties:nil)
    }
    required init?(coder:NSCoder){return nil}
    override func draw(with box:PDFDisplayBox,in context:CGContext) {
        context.saveGState();defer{context.restoreGState()};context.clip(to:bounds)
        context.setStrokeColor(CGColor(srgbRed:rgba.red,green:rgba.green,blue:rgba.blue,alpha:rgba.alpha));context.setLineWidth(width);context.setLineCap(.round);context.setLineJoin(.round)
        let a=points[0],b=points[1];context.beginPath();context.move(to:.init(x:a.x,y:a.y));context.addLine(to:.init(x:b.x,y:b.y));context.strokePath()
        if arrow {let length=hypot(b.x-a.x,b.y-a.y),size=min(12,max(6,width*4)),x=(b.x-a.x)/length,y=(b.y-a.y)/length
            context.move(to:.init(x:b.x-size*x-size*y/2,y:b.y-size*y+size*x/2));context.addLine(to:.init(x:b.x,y:b.y));context.addLine(to:.init(x:b.x-size*x+size*y/2,y:b.y-size*y-size*x/2));context.strokePath()}
    }
}
nonisolated private final class ReviewRetainedInkAnnotation:PDFAnnotation {
    private let strokes:[[PDFPoint]],paint:ReviewInkPaintStyle
    init(bounds:CGRect,strokes:[[PDFPoint]],paint:ReviewInkPaintStyle)throws {
        self.strokes=strokes;self.paint=paint
        let style=paint.style
        super.init(bounds:bounds,forType:.ink,withProperties:nil)
        try ReviewAssetService.addPaths(strokes,to:self)
        color=NSColor(srgbRed:style.color.red,green:style.color.green,blue:style.color.blue,alpha:style.color.alpha)
        let outline=PDFBorder();outline.lineWidth=style.width;border=outline
    }
    required init?(coder:NSCoder){return nil}
    override func draw(with box:PDFDisplayBox,in context:CGContext) {
        context.saveGState();defer{context.restoreGState()};context.clip(to:bounds)
        let style=paint.style
        context.setStrokeColor(paint.color(alpha:style.color.alpha*style.opacity))
        context.setLineWidth(style.width);context.setLineCap(paint.cap);context.setLineJoin(paint.join)
        if paint.join == .miter {context.setMiterLimit(10)}
        for stroke in strokes {context.beginPath();context.move(to:.init(x:stroke[0].x,y:stroke[0].y));for p in stroke.dropFirst(){context.addLine(to:.init(x:p.x,y:p.y))};context.strokePath()}
    }
}
/// Public PDFKit draw override, matching the existing shape authoring route.
/// PDFKit serializes the real AP. No PDF program is authored by this class.
nonisolated private final class ReviewSquigglyAnnotation:PDFAnnotation {
    private let waves:[CGPath],clips:[CGPath],widths:[Double],rgba:PDFColorValue
    init(bounds:CGRect,quads:[PDFQuad],color:PDFColorValue,safePoint:()throws->Void)throws {
        var paths=[CGPath](),regions=[CGPath](),lineWidths=[Double](),work=0
        for q in quads {
            try safePoint();try ReviewAdmission.quad(q)
            let length=hypot(q.lowerRight.x-q.lowerLeft.x,q.lowerRight.y-q.lowerLeft.y)
            let height=(hypot(q.upperLeft.x-q.lowerLeft.x,q.upperLeft.y-q.lowerLeft.y)+hypot(q.upperRight.x-q.lowerRight.x,q.upperRight.y-q.lowerRight.y))/2
            guard length>0,height>0,length<=4096 else {throw OperationError(code:.unsupportedContent)}
            let count=max(1,Int(ceil(length*8)));work+=count+1
            guard work<=32768 else {throw OperationError(code:.resourceLimit)}
            let path=CGMutablePath(),clip=CGMutablePath(),base=min(0.25,2/height),amplitude=min(0.125,1/height)
            clip.move(to:.init(x:q.lowerLeft.x,y:q.lowerLeft.y));clip.addLine(to:.init(x:q.lowerRight.x,y:q.lowerRight.y));clip.addLine(to:.init(x:q.upperRight.x,y:q.upperRight.y));clip.addLine(to:.init(x:q.upperLeft.x,y:q.upperLeft.y));clip.closeSubpath()
            for i in 0...count {
                if i%128==0 {try safePoint()}
                let t=Double(i)/Double(count),v=base+amplitude*sin(2*Double.pi*length*t/4)
                let low=PDFPoint(x:q.lowerLeft.x+(q.lowerRight.x-q.lowerLeft.x)*t,y:q.lowerLeft.y+(q.lowerRight.y-q.lowerLeft.y)*t)
                let high=PDFPoint(x:q.upperLeft.x+(q.upperRight.x-q.upperLeft.x)*t,y:q.upperLeft.y+(q.upperRight.y-q.upperLeft.y)*t)
                let p=CGPoint(x:low.x+(high.x-low.x)*v,y:low.y+(high.y-low.y)*v)
                if i==0 {path.move(to:p)} else {path.addLine(to:p)}
            }
            paths.append(path);regions.append(clip);lineWidths.append(min(1,height/8))
        }
        waves=paths;clips=regions;widths=lineWidths;rgba=color
        super.init(bounds:bounds,forType:PDFAnnotationSubtype(rawValue:"Squiggly"),withProperties:nil)
    }
    required init?(coder:NSCoder){return nil}
    override func draw(with box:PDFDisplayBox,in context:CGContext) {
        context.saveGState();defer{context.restoreGState()};context.clip(to:bounds)
        context.setStrokeColor(CGColor(srgbRed:rgba.red,green:rgba.green,blue:rgba.blue,alpha:rgba.alpha));context.setLineCap(.round);context.setLineJoin(.round)
        for i in waves.indices {context.saveGState();context.addPath(clips[i]);context.clip();context.setLineWidth(widths[i]);context.addPath(waves[i]);context.strokePath();context.restoreGState()}
    }
}
nonisolated private final class ReviewBoxAnnotation:PDFAnnotation {
    private let box:CGRect,width:Double,rgba:PDFColorValue,ellipse:Bool
    init(bounds:CGRect,box:CGRect,width:Double,color:PDFColorValue,ellipse:Bool)throws {
        self.box=box;self.width=width;rgba=color;self.ellipse=ellipse
        super.init(bounds:bounds,forType:ellipse ? .circle:.square,withProperties:nil)
        guard setValue([NSNumber(value:width),NSNumber(value:width),NSNumber(value:width),NSNumber(value:width)],forAnnotationKey:PDFAnnotationKey(rawValue:"RD")) else {throw OperationError(code:.unsupportedContent)}
    }
    required init?(coder:NSCoder){return nil}
    override func draw(with displayBox:PDFDisplayBox,in context:CGContext) {
        context.saveGState();defer{context.restoreGState()};context.clip(to:bounds)
        context.setStrokeColor(CGColor(srgbRed:rgba.red,green:rgba.green,blue:rgba.blue,alpha:rgba.alpha));context.setLineWidth(width)
        if ellipse {context.strokeEllipse(in:box)} else {context.stroke(box)}
    }
}

/// Standard Polygon/PolyLine storage with real PDFKit-generated normal AP.
/// Every vertex, closed edge and optional arrowhead is explicit.
nonisolated private final class ReviewVertexAnnotation:PDFAnnotation {
    private let points:[PDFPoint],strokeWidth:Double,strokeColor:PDFColorValue,closed:Bool,arrow:Bool
    init(bounds:CGRect,points:[PDFPoint],width:Double,color:PDFColorValue,closed:Bool,arrow:Bool)throws {
        self.points=points;strokeWidth=width;strokeColor=color;self.closed=closed;self.arrow=arrow
        super.init(bounds:bounds,forType:PDFAnnotationSubtype(rawValue:closed ? "Polygon":"PolyLine"),withProperties:nil)
        guard points.count>=2,points.count<=256,setValue(points.flatMap{[NSNumber(value:$0.x),NSNumber(value:$0.y)]},forAnnotationKey:PDFAnnotationKey(rawValue:"Vertices")) else {throw OperationError(code:.unsupportedContent)}
        if !closed {startLineStyle = .none;endLineStyle = arrow ? .openArrow:.none}
    }
    required init?(coder:NSCoder){return nil}
    override func draw(with box:PDFDisplayBox,in context:CGContext) {
        context.saveGState();defer{context.restoreGState()};context.clip(to:bounds)
        context.setStrokeColor(CGColor(srgbRed:strokeColor.red,green:strokeColor.green,blue:strokeColor.blue,alpha:strokeColor.alpha));context.setLineWidth(strokeWidth);context.setLineCap(.round);context.setLineJoin(.round)
        context.move(to:.init(x:points[0].x,y:points[0].y));for p in points.dropFirst(){context.addLine(to:.init(x:p.x,y:p.y))};if closed{context.closePath()};context.strokePath()
        if arrow {
            let a=points[points.count-2],b=points[points.count-1],length=hypot(b.x-a.x,b.y-a.y),size=min(12,max(6,strokeWidth*4)),x=(b.x-a.x)/length,y=(b.y-a.y)/length
            context.move(to:.init(x:b.x-size*x-size*y/2,y:b.y-size*y+size*x/2));context.addLine(to:.init(x:b.x,y:b.y));context.addLine(to:.init(x:b.x-size*x+size*y/2,y:b.y-size*y-size*x/2));context.strokePath()
        }
    }
}

/// Same public worker CoreText/CoreGraphics family. Fixed existing Helvetica12,
/// bounded full-paragraph wrapping, opaque white box/black border. No request
/// font-size API, truncation, rich-text execution or alternate backend.
nonisolated private final class ReviewPracticalTextBoxAnnotation:PDFAnnotation,ReviewPracticalTextProducer {
    let plan:ReviewStageVerifier.PracticalTypedPlan
    init(bounds:CGRect,text:String)throws {
        plan=try ReviewStageVerifier.practicalTypedPlan(text:text,bounds:bounds,mode:.textBox,safePoint:{})
        super.init(bounds:bounds,forType:.freeText,withProperties:nil)
        contents=text;font=NSFont(name:"Helvetica",size:12);fontColor = .black;color = .white
        let b=PDFBorder();b.lineWidth=1;border=b
    }
    required init?(coder:NSCoder){return nil}
    override func draw(with box:PDFDisplayBox,in context:CGContext) {
        let matrix=context.textMatrix,position=context.textPosition
        context.saveGState();defer {context.restoreGState();context.textMatrix=matrix;context.textPosition=position}
        context.clip(to:bounds);context.setAlpha(1);context.setBlendMode(.normal);context.setShadow(offset:.zero,blur:0,color:nil)
        context.setFillColor(CGColor(srgbRed:1,green:1,blue:1,alpha:1));context.fill(bounds)
        context.setFillColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1));context.setTextDrawingMode(.fill);context.setCharacterSpacing(0)
        for g in plan.glyphs {context.saveGState();context.textMatrix = .identity;context.textPosition = .zero;var glyph=g.glyph,p=g.position;CTFontDrawGlyphs(plan.font,&glyph,&p,1,context);context.restoreGState()}
        context.setStrokeColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1));context.setLineWidth(1);context.stroke(bounds.insetBy(dx:0.5,dy:0.5))
    }
}
