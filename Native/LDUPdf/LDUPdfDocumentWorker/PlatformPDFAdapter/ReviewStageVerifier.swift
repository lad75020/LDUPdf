import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import PDFKit
#if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
import XCTest
#endif
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Finalizes the selected SDK result into the ORIGINAL graph. The SDK's whole
/// document serialization is evidence/input only and is never a stage product.
nonisolated enum ReviewStageVerifier {
    nonisolated enum Trace:String {
        case importNativePassed,importConservationEntered,importConservationPassed,importSelectionEntered,importSelectionPassed
        case semanticEntered,semanticGettersPassed,semanticStoredPassed,semanticPixelsEntered,semanticPixelsPassed,semanticPassed
        case inkEntered,inkPixelsPassed,inkReferencePassed,inkMatchEntered,inkMatchPassed
        case eraseEntered,eraseParsePassed,erasePlanEntered,erasePlanPassed,eraseGraphEntered,eraseGraphPassed
        case retainedRawAPEntered,retainedRawAPPassed,eraseOldAPEntered,eraseOldAPPassed,eraseRetainedAPEntered,eraseRetainedAPPassed
        case maskGeometryFailure,maskColorFailure,maskBlankFailure
        case singleLineStoredEntered,singleLineStoredPassed,singleLineReferencePassed,singleLineNativeAchromaticPassed,singleLineLiteralPassed
        case typedFontPresenceFailure,typedFontNameFailure,typedFontSizeFailure
        case originalInkPaintEntered,originalInkPaintPassed,retainedInkPaintEntered,retainedInkPaintPassed
        case authoredSRGBEntered,authoredSRGBPassed
        case newInkStoredEntered,newInkStoredPassed,newInkUsedPaintEntered,newInkUsedPaintPassed,newInkLiteralEntered,newInkLiteralPassed
    }
    static func trace(_ stage:Trace) {
        #if DEBUG
        NSLog("T041-review-subgate:%@",stage.rawValue)
        #endif
    }
    static func importAdded(_ raw: Data, original: Data, facts: [String: Any], page: Int, index: Int,
                            id: UUID, subtype: String, bounds: CGRect, metadata: LDUPdfSDKReviewMetadata? = nil, capture: ((Data) -> Void)?,
                            safePoint: @escaping () throws -> Void) throws -> Data {
        try safePoint()
        let coordinates = [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].map { NSNumber(value: Double($0)) }
        var cancellation: (any Error)?
        let checkpoint: () -> Bool = { do { try safePoint(); return true } catch { cancellation = error; return false } }
        let candidate: Data
        do {
            let observation = try LDUPdfNativeStage.observeSDKReview(original, candidate: raw, page: page,
                annotationID: id.uuidString, subtype: subtype, bounds: coordinates, metadata: metadata, safePoint: checkpoint)
            candidate = try LDUPdfNativeStage.applySDKReview(original, expectedFacts: facts, candidate: raw,
                observation: observation, page: page, annotationID: id.uuidString, subtype: subtype, bounds: coordinates, metadata: metadata, safePoint: checkpoint)
        } catch { if let cancellation { throw cancellation }; throw failure(error) }
        #if DEBUG
        capture?(candidate)
        #endif
        trace(.importNativePassed);trace(.importConservationEntered)
        try T035Conservation.verify(source: original, candidate: candidate, pageIndex: page, annotationIndex: index,
            operation: .add, safePoint: safePoint)
        trace(.importConservationPassed);trace(.importSelectionEntered)
        try storedSelection(candidate, page: page, index: index, id: id, subtype: subtype, bounds: bounds)
        trace(.importSelectionPassed)
        if let metadata {
            let syntax=try T035PDFSyntax(candidate,safePoint:safePoint),pages=try syntax.pageReferences()
            let items=try syntax.annotations(page:pages[page]),a=try syntax.dictionary(items[index])
            switch metadata.kind {
            case .inkOpacity:
                try inkOpacity(candidate,page:page,index:index,alpha:metadata.opacity,safePoint:safePoint)
            case .typedText:
                guard metadata.fontName == "Helvetica",metadata.fontSize == 66,
                      a[Data("DA".utf8)] == .string(Data("/Helvetica 66 Tf 0 g".utf8)) else {throw loss()}
            @unknown default:throw loss()
            }
        }
        try safePoint(); return candidate
    }
    static func storedSelection(_ bytes: Data, page: Int, index: Int, id: UUID, subtype: String, bounds: CGRect) throws {
        guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider), let p = pdf.page(at: page + 1)?.dictionary else { throw loss() }
        var array: CGPDFArrayRef?, a: CGPDFDictionaryRef?, rectangle: CGPDFArrayRef?, ap: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
        var type: UnsafePointer<CChar>?, name: CGPDFStringRef?
        guard CGPDFDictionaryGetArray(p, "Annots", &array), let array, CGPDFArrayGetCount(array) == index + 1,
              CGPDFArrayGetDictionary(array, index, &a), let a,
              CGPDFDictionaryGetName(a, "Subtype", &type), let type, String(cString: type) == subtype,
              CGPDFDictionaryGetString(a, "NM", &name), let name, let text = CGPDFStringCopyTextString(name), text as String == id.uuidString,
              CGPDFDictionaryGetArray(a, "Rect", &rectangle), let rectangle, CGPDFArrayGetCount(rectangle) == 4,
              CGPDFDictionaryGetDictionary(a, "AP", &ap), let ap, CGPDFDictionaryGetStream(ap, "N", &stream), stream != nil else { throw loss() }
        let expected = [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY]
        for i in 0..<4 {
            var n: CGPDFReal = 0
            guard CGPDFArrayGetNumber(rectangle, i, &n), n.isFinite, n == expected[i] else { throw loss() }
        }
    }
    static func requireRetainedInkAP(_ bytes:Data,page:Int,index:Int,identity:String)throws {
        trace(.retainedRawAPEntered)
        guard let provider=CGDataProvider(data:bytes as CFData),let pdf=CGPDFDocument(provider),let dictionary=pdf.page(at:page+1)?.dictionary else {throw loss()}
        defer {withExtendedLifetime(pdf){}}
        var annotations:CGPDFArrayRef?,raw:CGPDFDictionaryRef?,ap:CGPDFDictionaryRef?,normal:CGPDFStreamRef?,name:CGPDFStringRef?,type:UnsafePointer<CChar>?
        guard CGPDFDictionaryGetArray(dictionary,"Annots",&annotations),let annotations,CGPDFArrayGetDictionary(annotations,index,&raw),let raw,
              CGPDFDictionaryGetName(raw,"Subtype",&type),let type,String(cString:type)=="Ink",
              CGPDFDictionaryGetString(raw,"NM",&name),let name,let text=CGPDFStringCopyTextString(name),Array((text as String).utf16)==Array(identity.utf16),
              CGPDFDictionaryGetDictionary(raw,"AP",&ap),let ap,CGPDFDictionaryGetCount(ap)==1,
              CGPDFDictionaryGetStream(ap,"N",&normal),normal != nil else {throw loss()}
        trace(.retainedRawAPPassed)
    }
    static func loss() -> OperationError { OperationError(code: .fidelityRequiresReview) }
    static func failure(_ error: any Error) -> OperationError {
        if let error = error as? OperationError { return error }
        let code: OperationErrorCode
        switch (error as NSError).code {
        case 1: code = .invalidPDF
        case 2: code = .resourceLimit
        case 3: code = .cancelled
        case 5: code = .unsupportedContent
        case 8: code = .permissionDenied
        case 9: code = .fidelityRequiresReview
        default: code = .verificationFailed
        }
        return OperationError(code: code)
    }
    static func native<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch { throw failure(error) }
    }
    static func visibleText(_ bytes:Data,page:Int,index:Int,expected:String,safePoint:@escaping () throws -> Void)throws {
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        // Exact fixed request units, not Swift canonical String equality.
        let diagnostic=page == 1 && index == 0 && ([65,100,97] == Array(expected.utf16) || [65,100,97,32,101,769] == Array(expected.utf16))
        if diagnostic {NSLog("T042-fixed-text native-enter requestedUTF16Length=%ld",expected.utf16.count)}
        #endif
        let facts=try native{try LDUPdfNativeStage.inspect(bytes,password:nil)};var cancellation:(any Error)?
        let checkpoint:()->Bool={do{try safePoint();return true}catch{cancellation=error;return false}}
        let actual:String
        do{actual=try LDUPdfNativeStage.reviewAppearanceText(bytes,expectedFacts:facts,page:page,annotationIndex:index,safePoint:checkpoint)}
        catch{
            #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
            if diagnostic {NSLog("T042-fixed-text native-failure cancelled=%d code=%ld",cancellation == nil ? 0:1,(error as NSError).code)}
            #endif
            if let cancellation{throw cancellation};throw failure(error)
        }
        let intended=String(String.UnicodeScalarView(expected.unicodeScalars.filter{$0.value != 10 && $0.value != 13}))
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        if diagnostic {
            let requested=Array(intended.utf16),extracted=Array(actual.utf16)
            // Only the owned Ada/decomposed-canary alphabet (including its
            // hypothesized composed extraction) may be emitted as code units.
            let allowed:Set<UInt16>=[65,100,97,32,101,769,233,10,13]
            var lines=["gate=fixedTextNativeReturned requestedLength=\(requested.count) extractedLength=\(extracted.count) exactUTF16=\(requested == extracted ? 1:0)",
                "requestedUTF16=\(requested.map{String($0)}.joined(separator:","))"]
            if extracted.count<=16,extracted.allSatisfy({allowed.contains($0)}) {
                lines.append("extractedUTF16=\(extracted.map{String($0)}.joined(separator:","))")
            } else {lines.append("extractedUTF16=outside-fixed-alphabet-redacted")}
            recordTextMetrics(lines,name:"T042-fixed-text-UTF16")
            NSLog("T042-fixed-text native-success exactUTF16=%d",requested == extracted ? 1:0)
        }
        #endif
        guard !intended.isEmpty,Array(actual.utf16)==Array(intended.utf16) else {throw loss()}
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        if diagnostic {NSLog("T042-fixed-text achromatic-enter")}
        #endif
        let rendered=try savedPixels(bytes,page:page,index:index,safePoint:safePoint)
        // These closed text/measurement profiles paint black on transparent or
        // white backgrounds. Chromatic AP-only changes cannot hide behind /C,
        // /DA, Contents, or a matching Unicode mapping.
        let rgb=[UInt8](rendered)
        for i in stride(from:0,to:rgb.count,by:4) {
            guard max(rgb[i],max(rgb[i+1],rgb[i+2]))-min(rgb[i],min(rgb[i+1],rgb[i+2]))<=4 else {
                #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
                if diagnostic {NSLog("T042-fixed-text achromatic-failure pixel=%ld rgb=%u,%u,%u",i/4,UInt32(rgb[i]),UInt32(rgb[i+1]),UInt32(rgb[i+2]))}
                #endif
                throw loss()
            }
        }
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        if diagnostic {NSLog("T042-fixed-text achromatic-success")}
        #endif
        try safePoint()
    }
    /// Actual SAVED /AP /N and its resources, rendered by Core Graphics in a
    /// content-free carrier. No PDFKit annotation renderer is an oracle here.
    static func savedPixels(_ bytes: Data, page: Int, id: UUID, safePoint: @escaping () throws -> Void) throws -> Data {
        let facts = try native { try LDUPdfNativeStage.inspect(bytes, password: nil) }
        var cancellation: (any Error)?
        let checkpoint: () -> Bool = { do { try safePoint(); return true } catch { cancellation = error; return false } }
        let carrier: Data
        do { carrier = try LDUPdfNativeStage.reviewAppearance(bytes, expectedFacts: facts, page: page, annotationID: id.uuidString, safePoint: checkpoint) }
        catch { if let cancellation { throw cancellation }; throw failure(error) }
        let result = try pixels(carrier);try safePoint();return result
    }
    static func savedPixels(_ bytes:Data,page:Int,index:Int,safePoint:@escaping () throws -> Void) throws -> Data {
        let facts=try native{try LDUPdfNativeStage.inspect(bytes,password:nil)};var cancellation:(any Error)?
        let checkpoint:()->Bool={do{try safePoint();return true}catch{cancellation=error;return false}}
        let carrier:Data
        do{carrier=try LDUPdfNativeStage.reviewAppearance(bytes,expectedFacts:facts,page:page,annotationIndex:index,safePoint:checkpoint)}
        catch{if let cancellation{throw cancellation};throw failure(error)}
        let result=try pixels(carrier);try safePoint();return result
    }
    private static func pixels(_ carrier:Data)throws->Data {
        guard let provider = CGDataProvider(data: carrier as CFData), let pdf = CGPDFDocument(provider), pdf.numberOfPages == 1,
              let page = pdf.page(at: 1) else { throw loss() }
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { throw loss() }
        var pixels = Data(count: 256 * 256 * 4)
        try pixels.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: 256, height: 256, bitsPerComponent: 8,
                bytesPerRow: 1024, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw loss() }
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
            context.scaleBy(x: 256 / box.width, y: 256 / box.height)
            context.translateBy(x: -box.minX, y: -box.minY); context.drawPDFPage(page)
        }
        return pixels
    }
    static func inkAppearance(_ bytes:Data,page:Int,index:Int,bounds:CGRect,strokes:[[PDFPoint]],color:PDFColorValue,
                              width:Double,opacity:Double,paint:ReviewInkPaintStyle? = nil,safePoint:@escaping () throws -> Void)throws {
        trace(.inkEntered)
        try ReviewAdmission.strokes(strokes)
        if let paint {
            guard paint.style == (try ReviewStyle(color:color,opacity:opacity,width:width)) else {throw loss()}
        }
        let actual=try savedPixels(bytes,page:page,index:index,safePoint:safePoint)
        trace(.inkPixelsPassed)
        let reference=try literalPixels(bounds:bounds,color:color,width:width,opacity:opacity,originalPaint:paint){context in
            context.setLineCap(paint?.cap ?? .round);context.setLineJoin(paint?.join ?? .round)
            if paint?.join == .miter {context.setMiterLimit(10)}
            for stroke in strokes {context.beginPath();context.move(to:.init(x:stroke[0].x,y:stroke[0].y));for p in stroke.dropFirst(){context.addLine(to:.init(x:p.x,y:p.y))};context.strokePath()}
        }
        trace(.inkReferencePassed);trace(.inkMatchEntered)
        try match(actual,reference,color:color,opacity:opacity,safePoint:safePoint)
        trace(.inkMatchPassed)
    }
    /// Check stored Ink opacity independently of PDFKit's in-memory setter or
    /// color getter. Absence means the PDF default 1, never inferred AP alpha.
    static func inkOpacity(_ bytes:Data,page:Int,index:Int,alpha:Double,safePoint:@escaping ()throws->Void)throws {
        try safePoint()
        guard alpha.isFinite,(0...1).contains(alpha) else {throw loss()}
        let syntax=try T035PDFSyntax(bytes,safePoint:safePoint),pages=try syntax.pageReferences()
        guard pages.indices.contains(page) else {throw loss()}
        let items=try syntax.annotations(page:pages[page])
        guard items.indices.contains(index) else {throw loss()}
        let d=try syntax.dictionary(items[index])
        guard d[syntax.key("Subtype")] == .name(syntax.key("Ink")) else {throw loss()}
        if let stored=d[syntax.key("CA")] {
            guard case .number(let n)=try syntax.resolve(stored),try T035PDFSyntax.sameNumber(n,String(alpha)) else {throw loss()}
        } else {guard alpha == 1 else {throw loss()}}
        try safePoint()
    }
    /// New-selected Ink only. All expectations are supplied by the genuine
    /// request-backed producer, never read from the candidate. Prove the SAME
    /// final bytes' selection, direct C/CA, used AP paint and literal opacity.
    /// This does not change original/retained style readers or their defaults.
    static func newSelectedInk(_ bytes:Data,page:Int,index:Int,id:UUID,bounds:CGRect,strokes:[[PDFPoint]],
                               color:PDFColorValue,width:Double,safePoint:@escaping ()throws->Void)throws {
        trace(.newInkStoredEntered)
        guard color.alpha == 1 || color.alpha == 0.5 else {throw loss()}
        try storedSelection(bytes,page:page,index:index,id:id,subtype:"Ink",bounds:bounds)
        let syntax=try T035PDFSyntax(bytes,safePoint:safePoint),pages=try syntax.pageReferences()
        guard pages.indices.contains(page) else {throw loss()}
        let items=try syntax.annotations(page:pages[page])
        guard items.indices.contains(index) else {throw loss()}
        let d=try syntax.dictionary(items[index])
        // Direct storage is part of the measured new-selected contract. Null,
        // indirect, mistyped and higher-precision contradictory values refuse.
        guard case .array(let rgb)?=d[syntax.key("C")],rgb.count==3 else {throw loss()}
        for (value,expected) in zip(rgb,[color.red,color.green,color.blue]) {
            guard case .number(let token)=value,try T035PDFSyntax.sameNumber(token,String(expected)) else {throw loss()}
        }
        if let ca=d[syntax.key("CA")] {
            guard case .number(let token)=ca,try T035PDFSyntax.sameNumber(token,String(color.alpha)) else {throw loss()}
        } else {guard color.alpha == 1 else {throw loss()}}
        try inkOpacity(bytes,page:page,index:index,alpha:color.alpha,safePoint:safePoint)
        trace(.newInkStoredPassed)
        let style=try ReviewStyle(color:.init(red:color.red,green:color.green,blue:color.blue,alpha:1),
            opacity:color.alpha,width:width)
        // Reuse the existing finite sRGBRound recipes: complete operator order,
        // GS1 use before every S, stroke geometry and exact profile bytes. A
        // merely present/unused state cannot satisfy this proof.
        let paint=ReviewInkPaintStyle(profile:.sRGBRound,style:style)
        trace(.newInkUsedPaintEntered)
        try paint.requireAppearance(d,syntax:syntax,bounds:bounds,strokes:strokes,safePoint:safePoint)
        trace(.newInkUsedPaintPassed)
        try authoredSRGB(bytes,page:page,index:index,color:color,safePoint:safePoint)
        trace(.newInkLiteralEntered)
        try inkAppearance(bytes,page:page,index:index,bounds:bounds,strokes:strokes,color:color,
            width:width,opacity:1,safePoint:safePoint)
        trace(.newInkLiteralPassed)
        try safePoint()
    }
    /// New RGB paint has an owner-defined sRGB expectation. Prove the actual
    /// saved profile bytes AND their only paint-color use, independently of
    /// NSColor setters and of any candidate ICC description/private label.
    /// Shape/Ink geometry and opacity are checked separately by saved consumer
    /// and literal mask; this does not replace either check.
    static func authoredSRGB(_ bytes:Data,page:Int,index:Int,color:PDFColorValue,expectedAssignments:Int = 1,
                             safePoint:@escaping ()throws->Void)throws {
        trace(.authoredSRGBEntered)
        try safePoint()
        // One paint assignment per requested Squiggly quad (at most the
        // existing 128-quad admission bound); other qualified paths keep one.
        // The caller supplies intent, never a count derived from this AP.
        guard (1...128).contains(expectedAssignments) else {throw loss()}
        let syntax=try T035PDFSyntax(bytes,safePoint:safePoint),pages=try syntax.pageReferences()
        guard pages.indices.contains(page) else {throw loss()}
        let items=try syntax.annotations(page:pages[page])
        guard items.indices.contains(index) else {throw loss()}
        let d=try syntax.dictionary(items[index])
        func k(_ s:String)->Data{syntax.key(s)}
        guard let value=d[k("AP")] else {throw loss()}
        let ap=try syntax.dictionary(value)
        guard Set(ap.keys)==[k("N")],let normal=ap[k("N")],case .stream(let form,let raw)=try syntax.resolve(normal),
              let r=form[k("Resources")] else {throw loss()}
        let resources=try syntax.dictionary(r)
        try ReviewInkPaintStyle.requireSRGB(resources,syntax:syntax)
        let program=try syntax.decodedStream(raw,dictionary:form)
        guard program.count<=1_048_576 else {throw OperationError(code:.resourceLimit)}
        let tokens=try ReviewInkPaintStyle.plainPaintTokens(program,safePoint:safePoint)
        var assignments=0
        for (i,token) in tokens.enumerated() {
            try safePoint()
            guard case .op(let op)=token else {continue}
            switch op {
            case "CS":guard i>0,tokens[i-1] == .name("CS1") else {throw loss()}
            case "SC":
                guard i>=5,Array(tokens[(i-5)..<i]) == [.name("CS1"),.op("CS"),.number(color.red),.number(color.green),.number(color.blue)] else {throw loss()}
                assignments+=1
                guard assignments<=expectedAssignments else {throw loss()}
            case "cs","sc","SCN","scn","RG","rg","G","g","K","k","Do","sh","BI","ID","EI":throw loss()
            default:break
            }
        }
        guard assignments==expectedAssignments else {throw loss()}
        trace(.authoredSRGBPassed)
        try safePoint()
    }
    /// Literal four-point bilinear waveform, independently sampled at 1/16 pt.
    /// The producer uses its own path construction at 1/8 pt; neither consumer
    /// calls the annotation's draw override or uses its rendered pixels.
    static func squigglyAppearance(_ bytes:Data,page:Int,id:UUID,bounds:CGRect,quads:[PDFQuad],color:PDFColorValue,
                                   safePoint:@escaping () throws -> Void)throws {
        guard !quads.isEmpty else {throw loss()}
        var work=0
        let reference=try literalPixels(bounds:bounds,color:color,width:1,opacity:1){context in
            for q in quads {
                try safePoint();try ReviewAdmission.quad(q)
                let bottom=hypot(q.lowerRight.x-q.lowerLeft.x,q.lowerRight.y-q.lowerLeft.y)
                let vertical=(hypot(q.upperLeft.x-q.lowerLeft.x,q.upperLeft.y-q.lowerLeft.y)+hypot(q.upperRight.x-q.lowerRight.x,q.upperRight.y-q.lowerRight.y))/2
                guard bottom>0,bottom<=4096,vertical>0 else {throw loss()}
                let samples=max(1,Int(ceil(bottom*16)));work+=samples+1
                guard work<=65536 else {throw OperationError(code:.resourceLimit)}
                context.saveGState()
                context.move(to:.init(x:q.lowerLeft.x,y:q.lowerLeft.y));context.addLine(to:.init(x:q.lowerRight.x,y:q.lowerRight.y));context.addLine(to:.init(x:q.upperRight.x,y:q.upperRight.y));context.addLine(to:.init(x:q.upperLeft.x,y:q.upperLeft.y));context.closePath();context.clip()
                context.setLineWidth(min(1,vertical/8));context.setLineCap(.round);context.setLineJoin(.round)
                for n in 0...samples {
                    if n%128==0 {try safePoint()}
                    let u=Double(n)/Double(samples),v=min(0.25,2/vertical)+min(0.125,1/vertical)*sin(Double.pi*bottom*u/2)
                    let ll=(1-u)*(1-v),lr=u*(1-v),ur=u*v,ul=(1-u)*v
                    let p=CGPoint(x:ll*q.lowerLeft.x+lr*q.lowerRight.x+ur*q.upperRight.x+ul*q.upperLeft.x,
                                  y:ll*q.lowerLeft.y+lr*q.lowerRight.y+ur*q.upperRight.y+ul*q.upperLeft.y)
                    if n==0 {context.move(to:p)} else {context.addLine(to:p)}
                }
                context.strokePath();context.restoreGState()
            }
        }
        let actual=try savedPixels(bytes,page:page,id:id,safePoint:safePoint)
        try match(actual,reference,color:color,opacity:1,safePoint:safePoint)
    }
    static func assetAppearance(_ bytes:Data,page:Int,id:UUID,bounds:CGRect,image:CGImage,
                                safePoint:@escaping () throws -> Void)throws {
        guard image.width==72,image.height==72 else {throw loss()}
        let black=PDFColorValue(red:0,green:0,blue:0,alpha:1)
        let reference=try literalPixels(bounds:bounds,color:black,width:1,opacity:1){context in
            context.interpolationQuality = .high;context.draw(image,in:bounds)
        }
        let actual=try savedPixels(bytes,page:page,id:id,safePoint:safePoint)
        try match(actual,reference,color:black,opacity:1,safePoint:safePoint)
    }
    nonisolated struct ProposedTypedGlyph {
        let backingIndex: CFIndex
        let trustedFontGlyph: CGGlyph
        let position: CGPoint
        let advance: CGSize
        let outline: CGPath?
    }
    nonisolated struct ProposedTypedSingleLineReference {
        let requestedUTF16: [UInt16]
        let baseline: CGPoint
        let width: Double
        let ascent: CGFloat, descent: CGFloat, leading: CGFloat
        let glyphs: [ProposedTypedGlyph]
    }
    /// Request-only reconstruction: no candidate or producer-plan input.
    /// The measured single-line36 path ALSO requires the independent used-
    /// outline receipt below, exact final resources/program, native consumer
    /// and both paint checks. Two Core Text calls alone are not certification.
    /// This helper remains callable by the historical diagnostic capture.
    static func proposedTypedSingleLineReference(text:String,fontName:String,fontSize:Double,bounds:CGRect,
                                                 safePoint:() throws -> Void) throws -> ProposedTypedSingleLineReference {
        try safePoint()
        let utf16 = Array(text.utf16)
        guard utf16 == [65,100,97] || utf16 == [65,100,97,32,101,769],
              fontName == "Helvetica", fontSize == 66,
              bounds.size.width == 200, bounds.size.height == 70,
              [bounds.origin.x,bounds.origin.y,bounds.maxX,bounds.maxY].allSatisfy(\.isFinite) else { throw loss() }
        let font = CTFontCreateWithName(fontName as CFString,CGFloat(fontSize),nil)
        guard CTFontCopyPostScriptName(font) as String == fontName,
              CTFontGetSize(font) == 66, CTFontGetMatrix(font) == .identity else { throw loss() }
        let referenceString = NSAttributedString(string:text,attributes:[
            NSAttributedString.Key(kCTFontAttributeName as String):font])
        let shaped = CTLineCreateWithAttributedString(referenceString)
        let lineRange = CTLineGetStringRange(shaped)
        var lineAscent:CGFloat = 0, lineDescent:CGFloat = 0, lineLeading:CGFloat = 0
        let advanceWidth = CTLineGetTypographicBounds(shaped,&lineAscent,&lineDescent,&lineLeading)
        let up = CTFontGetAscent(font), down = CTFontGetDescent(font), gapAbove = CTFontGetLeading(font)
        let left = bounds.origin.x + 2, right = bounds.origin.x + bounds.size.width - 2
        let bottom = bounds.origin.y + 2, top = bounds.origin.y + bounds.size.height - 2
        // Separate arithmetic from the producer, using REQUEST + trusted font.
        let anchor = CGPoint(x:left,y:top - (up + gapAbove))
        guard lineRange.location == 0, lineRange.length == utf16.count,
              [advanceWidth,Double(lineAscent),Double(lineDescent),Double(lineLeading),Double(up),Double(down),Double(gapAbove)].allSatisfy({$0.isFinite && $0 >= 0}),
              advanceWidth > 0, advanceWidth <= Double(right-left),
              lineAscent == up, lineDescent == down, lineLeading == gapAbove,
              up + down + gapAbove <= top-bottom, anchor.y-down >= bottom else { throw loss() }
        var backing = IndexSet(), result = [ProposedTypedGlyph]()
        for object in CTLineGetGlyphRuns(shaped) as NSArray {
            try safePoint()
            guard CFGetTypeID(object as CFTypeRef) == CTRunGetTypeID() else { throw loss() }
            let run = object as! CTRun
            let r = CTRunGetStringRange(run), count = CTRunGetGlyphCount(run)
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let objectFont = attributes[kCTFontAttributeName], CFGetTypeID(objectFont as CFTypeRef) == CTFontGetTypeID() else { throw loss() }
            let usedFont = objectFont as! CTFont
            guard CFEqual(usedFont,font), CTFontCopyPostScriptName(usedFont) as String == fontName,
                  CTFontGetSize(usedFont) == 66, CTRunGetTextMatrix(run) == .identity,
                  CTRunGetStatus(run).rawValue == 0,
                  r.location >= 0, r.location <= utf16.count, r.length > 0, r.length <= utf16.count-r.location,
                  count > 0, count <= utf16.count else { throw loss() }
            let characters = IndexSet(integersIn:r.location..<(r.location+r.length))
            guard backing.intersection(characters).isEmpty else { throw loss() }
            backing.formUnion(characters)
            var ids = [CGGlyph](repeating:0,count:count), locations = [CGPoint](repeating:.zero,count:count)
            var distances = [CGSize](repeating:.zero,count:count), associations = [CFIndex](repeating:0,count:count)
            let all = CFRange(location:0,length:count)
            CTRunGetGlyphs(run,all,&ids); CTRunGetPositions(run,all,&locations)
            CTRunGetAdvances(run,all,&distances); CTRunGetStringIndices(run,all,&associations)
            guard associations.first == r.location else { throw loss() }
            for offset in ids.indices {
                try safePoint()
                let p = locations[offset], step = distances[offset], index = associations[offset]
                guard ids[offset] != 0, p.x.isFinite, p.y.isFinite, step.width.isFinite,
                      step.width >= 0, step.height == 0, p.x >= 0, p.x+step.width <= right-left,
                      characters.contains(index), offset == 0 || associations[offset-1] <= index else { throw loss() }
                // Request-font outlines, positioned independently. These IDs
                // have meaning only in this trusted font, not a saved subset.
                let local = CTFontCreatePathForGlyph(usedFont,ids[offset],nil)
                let placed:CGPath?
                if let local, !local.isEmpty {
                    var transform = CGAffineTransform(translationX:anchor.x+p.x,y:anchor.y+p.y)
                    guard let path = local.copy(using:&transform) else { throw loss() }
                    let b = path.boundingBoxOfPath
                    guard [b.minX,b.minY,b.maxX,b.maxY].allSatisfy(\.isFinite),
                          b.minX >= left, b.maxX <= right, b.minY >= bottom, b.maxY <= top else { throw loss() }
                    placed = path
                } else {
                    guard utf16[index] == 32, step.width > 0 else { throw loss() }
                    placed = nil
                }
                result.append(.init(backingIndex:index,trustedFontGlyph:ids[offset],position:p,advance:step,outline:placed))
            }
        }
        let starts = result.map(\.backingIndex)
        guard backing == IndexSet(integersIn:0..<utf16.count),
              (utf16.count == 3 && starts == [0,1,2]) ||
              (utf16.count == 6 && (starts == [0,1,2,3,4] || starts == [0,1,2,3,4,5])) else { throw loss() }
        return .init(requestedUTF16:utf16,baseline:anchor,width:advanceWidth,ascent:up,descent:down,leading:gapAbove,glyphs:result)
    }

    /// Static measured request-font receipt. The bytes include exact UTF16,
    /// baseline/metrics, cluster starts, trusted-font local IDs, advances and
    /// EVERY placed CGPath command/Double bit. No candidate supplies a digest,
    /// font choice, placement or reference pixels. The independently decoded
    /// saved subset comparison is retained in measured-single-line-profiles.
    private static func requireSingleLineReference(_ plan:ProposedTypedSingleLineReference)throws {
        var data=Data("T042-single-line36-request-reference-v1\0".utf8)
        func integer(_ n:UInt64) { var big=n.bigEndian;withUnsafeBytes(of:&big){data.append(contentsOf:$0)} }
        func scalar(_ n:Double) { integer(n.bitPattern) }
        integer(UInt64(plan.requestedUTF16.count));for u in plan.requestedUTF16 {integer(UInt64(u))}
        for n in [Double(plan.baseline.x),Double(plan.baseline.y),plan.width,Double(plan.ascent),Double(plan.descent),Double(plan.leading)] {scalar(n)}
        integer(UInt64(plan.glyphs.count))
        for g in plan.glyphs {
            guard g.backingIndex>=0 else {throw loss()}
            integer(UInt64(g.backingIndex));integer(UInt64(g.trustedFontGlyph))
            for n in [g.position.x,g.position.y,g.advance.width,g.advance.height] {scalar(Double(n))}
            var elements=[(UInt64,[CGPoint])](),unknown=false
            g.outline?.applyWithBlock { pointer in
                let e=pointer.pointee,count:Int
                switch e.type {
                case .moveToPoint,.addLineToPoint:count=1
                case .addQuadCurveToPoint:count=2
                case .addCurveToPoint:count=3
                case .closeSubpath:count=0
                @unknown default:unknown=true;return
                }
                elements.append((UInt64(e.type.rawValue),(0..<count).map{e.points[$0]}))
            }
            guard !unknown,elements.count<=128 else {throw loss()}
            integer(UInt64(elements.count))
            for (kind,points) in elements {integer(kind);for p in points {scalar(Double(p.x));scalar(Double(p.y))}}
        }
        let canary=plan.requestedUTF16 == [65,100,97,32,101,769]
        guard data.count==(canary ? 4016:2864),
              SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==(canary ?
                "679c3e307a3afb0e3b9962c8fd4d1f61f4a3dfd341b8233ce11f344ef0da3db5":
                "826331eaa061b359477583f07e7ddc28db849c3d532bfc81e469b4d88049f287") else {throw loss()}
    }
    /// Closed FINAL-byte proof, repeated independently of C++ raw import. Its
    /// exact program and complete payload pins bind the offline used-outline
    /// witness (including the acute component/cmap/hmtx/hints) to these bytes.
    private static func requireSingleLineSaved(_ bytes:Data,page:Int,index:Int,id:UUID,bounds:CGRect,text:String,
                                               safePoint:@escaping ()throws->Void)throws {
        try storedSelection(bytes,page:page,index:index,id:id,subtype:"FreeText",bounds:bounds)
        let units=Array(text.utf16),canary=units == [65,100,97,32,101,769]
        guard units == [65,100,97] || canary,bounds == CGRect(x:40,y:150,width:200,height:70) else {throw loss()}
        let syntax=try T035PDFSyntax(bytes,safePoint:safePoint),pages=try syntax.pageReferences()
        guard pages.indices.contains(page) else {throw loss()}
        let items=try syntax.annotations(page:pages[page]);guard items.indices.contains(index) else {throw loss()}
        func k(_ s:String)->Data {Data(s.utf8)}
        let a=try syntax.dictionary(items[index])
        guard Set(a.keys)==Set(["NM","BS","AP","Q","Contents","DA","Rect","T","Subtype","F","P"].map(k)),
              a[k("NM")] == .string(Data(id.uuidString.utf8)),a[k("P")] == .reference(pages[page]),a[k("Q")] == .number("0"),a[k("F")] == .number("4"),
              a[k("BS")] == .dictionary([k("W"):.number("0")]),a[k("Subtype")] == .name(k("FreeText")),
              a[k("Rect")] == .array([40,150,240,220].map{.number(String($0))}),
              a[k("DA")] == .string(k("/Helvetica 66 Tf 0 g")),case .string(let author)?=a[k("T")],
              !author.isEmpty,author.count<=128,author.allSatisfy({(32...126).contains($0)}) else {throw loss()}
        var exactContents=Data([0xfe,0xff]);for u in units {exactContents.append(UInt8(u>>8));exactContents.append(UInt8(u&255))}
        guard a[k("Contents")] == .string(canary ? exactContents:k("Ada")),
              case .dictionary(let ap)?=a[k("AP")],Set(ap.keys)==[k("N")],case .reference(let normal)?=ap[k("N")],
              case .stream(let form,let encoded)=try syntax.object(normal),
              Set(form.keys)==Set(["BBox","Filter","Resources","Type","Subtype","Length"].map(k)),
              form[k("BBox")] == .array([0,0,200,70].map{.number(String($0))}),form[k("Type")] == .name(k("XObject")),
              form[k("Subtype")] == .name(k("Form")),form[k("Filter")] == .name(k("FlateDecode")),
              form[k("Length")] == .number(String(canary ? 136:113)),
              case .dictionary(let resources)?=form[k("Resources")],Set(resources.keys)==[k("ColorSpace"),k("Font")],
              case .dictionary(let spaces)?=resources[k("ColorSpace")],Set(spaces.keys)==[k("CS1")],
              case .array(let cs)?=spaces[k("CS1")],cs.count==2,cs[0] == .name(k("ICCBased")),case .reference(let icc)=cs[1],
              case .dictionary(let fonts)?=resources[k("Font")],Set(fonts.keys)==[k("TT1")],case .reference(let fontRef)?=fonts[k("TT1")] else {throw loss()}
        func pin(_ data:Data,_ length:Int,_ digest:String)throws {
            guard data.count==length,SHA256.hash(data:data).map({String(format:"%02x",$0)}).joined()==digest else {throw loss()}
        }
        try pin(encoded,canary ? 136:113,canary ? "3a599e43db7c08c0c03cf3627509d46124bc84eb718f4280cdf41a254977fc45":"2386494f9e1624e3c0fc9a71681e9c4656b26ca39faf99a5b393eb53159cae12")
        let program=try syntax.decodedStream(encoded,dictionary:form)
        let prefix="q Q q 0 0 200 70 re W n /CS1 cs 0 0 0 sc q 1 0 0 1 -40 -150 cm BT 66 0 0 66 42 167.1787\nTm /TT1 1 Tf "
        var expected=k(prefix+(canary ? "[ (Ad) -0.2 (a) -0.2 ( ) ] TJ ET Q q 1 0 0 1 -40 -150 cm BT 66 0 0 66 177.7705 167.1787\nTm /TT1 1 Tf (":"[ (Ad) -0.2 (a) ] TJ ET Q Q"))
        if canary {expected.append(0x8e);expected.append(k(") Tj ET Q Q"))}
        guard program==expected,case .stream(let profile,let iccBytes)=try syntax.object(icc),
              profile == [k("Length"):.number("2612"),k("Alternate"):.name(k("DeviceRGB")),k("Filter"):.name(k("FlateDecode")),k("N"):.number("3")] else {throw loss()}
        try pin(iccBytes,2612,"80e79ecf6f2fbcc7641c08a003c5a2331c0e703281d8d934be5643eaa558bbdb")
        try pin(syntax.decodedStream(iccBytes,dictionary:profile),3144,"2b3aa1645779a9e634744faf9b01e9102b0c9b88fd6deced7934df86b949af7e")
        let font=try syntax.dictionary(.reference(fontRef)),first=canary ? 32:65,last=canary ? 142:100
        guard Set(font.keys)==Set(["Type","Subtype","BaseFont","Encoding","FirstChar","LastChar","Widths","FontDescriptor"].map(k)),
              font[k("Type")] == .name(k("Font")),font[k("Subtype")] == .name(k("TrueType")),font[k("BaseFont")] == .name(k("AAAAAA+Helvetica")),
              font[k("Encoding")] == .name(k("MacRomanEncoding")),font[k("FirstChar")] == .number(String(first)),font[k("LastChar")] == .number(String(last)),
              case .array(let widths)?=font[k("Widths")],widths == (first...last).map({c in .number(String(c==32 ? 278:c==65 ? 667:[97,100,142].contains(c) ? 556:0))}),
              case .reference(let descriptorRef)?=font[k("FontDescriptor")] else {throw loss()}
        let descriptor=try syntax.dictionary(.reference(descriptorRef))
        guard Set(descriptor.keys)==Set(["Type","FontName","FontFile2","AvgWidth","Descent","StemH","CapHeight","XHeight","StemV","Ascent","MaxWidth","ItalicAngle","Flags","FontBBox"].map(k)),
              descriptor[k("Type")] == .name(k("FontDescriptor")),descriptor[k("FontName")] == .name(k("AAAAAA+Helvetica")),
              descriptor[k("FontBBox")] == .array([-951,-481,2396,1603].map{.number(String($0))}),
              case .reference(let file)?=descriptor[k("FontFile2")],Set([normal,icc,fontRef,descriptorRef,file]).count==5,
              case .stream(let fileDictionary,let fontBytes)=try syntax.object(file),
              Set(fileDictionary.keys)==[k("Length"),k("Length1")],fileDictionary[k("Length1")] == .number(String(canary ? 7284:6488)),
              fileDictionary[k("Length")] == .number(String(canary ? 7284:6488)) else {throw loss()}
        for (name,value) in ["AvgWidth":441,"Descent":-230,"StemH":85,"CapHeight":717,"XHeight":523,"StemV":0,"Ascent":770,"MaxWidth":1500,"ItalicAngle":0,"Flags":32] {
            guard descriptor[k(name)] == .number(String(value)) else {throw loss()}
        }
        try pin(fontBytes,canary ? 7284:6488,canary ? "e4fb53056ebe3bd360b121785c477b186fc23b497c07b0adb3660d746b04e74e":"d732c70c6f2022facf2fd2bf02478f136566a4349bbbeb5dfb78899d2ddd99a7")
        try safePoint()
    }
    /// Only called AFTER the full final-byte and independently pinned request
    /// reference conjunction. Scalar/finite/nonspace-box checks still run in
    /// the unmodified native consumer. No arbitrary expected-extraction API.
    private static func singleLineCanaryText(_ bytes:Data,page:Int,index:Int,safePoint:@escaping ()throws->Void)throws {
        let facts=try native{try LDUPdfNativeStage.inspect(bytes,password:nil)}
        var cancellation:(any Error)?
        let checkpoint:()->Bool={do{try safePoint();return true}catch{cancellation=error;return false}}
        let actual:String
        do {actual=try LDUPdfNativeStage.reviewAppearanceText(bytes,expectedFacts:facts,page:page,annotationIndex:index,safePoint:checkpoint)}
        catch {if let cancellation {throw cancellation};throw failure(error)}
        guard Array(actual.utf16)==[65,100,97,32,233] else {throw loss()}
        let pixels=[UInt8](try savedPixels(bytes,page:page,index:index,safePoint:safePoint))
        for i in stride(from:0,to:pixels.count,by:4) {
            guard max(pixels[i],max(pixels[i+1],pixels[i+2]))-min(pixels[i],min(pixels[i+1],pixels[i+2]))<=4 else {throw loss()}
        }
        try safePoint()
    }
    private static func singleLineAppearance(_ bytes:Data,page:Int,index:Int,id:UUID,bounds:CGRect,text:String,fontName:String,
                                             fontSize:Double,safePoint:@escaping ()throws->Void)throws {
        trace(.singleLineStoredEntered)
        try requireSingleLineSaved(bytes,page:page,index:index,id:id,bounds:bounds,text:text,safePoint:safePoint)
        trace(.singleLineStoredPassed)
        let reference=try proposedTypedSingleLineReference(text:text,fontName:fontName,fontSize:fontSize,bounds:bounds,safePoint:safePoint)
        try requireSingleLineReference(reference)
        // Actual design paths have the independently interpreted, fixed PDF
        // Widths/TJ/Tm offsets below. NEVER move the reference by those deltas.
        // Both actual and reference control points must fit the inset; clip
        // and low-resolution pixels cannot stand in for glyph containment.
        let xDelta:[CGFloat]=[0,0.000515625,0.0036609375,0.00680625,-0.0000078125]
        let inset=bounds.insetBy(dx:2,dy:2)
        for (i,g) in reference.glyphs.enumerated() {
            try safePoint();guard i<xDelta.count else {throw loss()}
            var inside=true
            g.outline?.applyWithBlock { pointer in
                let e=pointer.pointee,count:Int
                switch e.type {
                case .moveToPoint,.addLineToPoint:count=1
                case .addQuadCurveToPoint:count=2
                case .addCurveToPoint:count=3
                case .closeSubpath:count=0
                @unknown default:inside=false;return
                }
                for n in 0..<count {
                    let p=e.points[n],actual=CGPoint(x:p.x+xDelta[i],y:p.y-0.0000109375)
                    if !inset.contains(p) || !inset.contains(actual) {inside=false}
                }
            }
            guard inside else {throw loss()}
        }
        trace(.singleLineReferencePassed)
        if reference.requestedUTF16 == [65,100,97,32,101,769] {
            try singleLineCanaryText(bytes,page:page,index:index,safePoint:safePoint)
        } else {try visibleText(bytes,page:page,index:index,expected:text,safePoint:safePoint)}
        trace(.singleLineNativeAchromaticPassed)
        try singleLineLiteral(bytes,page:page,id:id,bounds:bounds,reference:reference,safePoint:safePoint)
        trace(.singleLineLiteralPassed);try safePoint()
    }
    private static func singleLineLiteral(_ bytes:Data,page:Int,id:UUID,bounds:CGRect,reference:ProposedTypedSingleLineReference,
                                           safePoint:@escaping ()throws->Void)throws {
        let black=PDFColorValue(red:0,green:0,blue:0,alpha:1)
        let literal=try literalPixels(bounds:bounds,color:black,width:1,opacity:1){context in
            context.setFillColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1))
            for g in reference.glyphs {if let outline=g.outline {context.addPath(outline);context.fillPath()}}
        }
        let actual=try savedPixels(bytes,page:page,id:id,safePoint:safePoint)
        try match(actual,literal,color:black,opacity:1,safePoint:safePoint)
    }
    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    /// Detector isolation ONLY. Product uses the full conjunction above.
    /// Tests must construct/reopen/consume each mutant BEFORE invoking this.
    static func singleLineLiteralForQualification(_ bytes:Data,page:Int,id:UUID,text:String,safePoint:@escaping ()throws->Void)throws {
        let bounds=CGRect(x:40,y:150,width:200,height:70)
        let request=try proposedTypedSingleLineReference(text:text,fontName:"Helvetica",fontSize:66,bounds:bounds,safePoint:safePoint)
        try requireSingleLineReference(request)
        try singleLineLiteral(bytes,page:page,id:id,bounds:bounds,reference:request,safePoint:safePoint)
    }
    static func singleLineReferenceForQualification(_ request:ProposedTypedSingleLineReference)throws {
        try requireSingleLineReference(request)
    }
    #endif

    /// New single-line36 and historical paragraph recipes stay distinct.
    /// The new finite path consumes independent request outlines and complete
    /// final-byte proof; the legacy path keeps its exact extraction/CTFrame.
    /// Parent native qualification of this source candidate remains required.
    static func typedAppearance(_ bytes:Data,page:Int,index:Int,id:UUID,bounds:CGRect,text:String,fontName:String,
                                fontSize:Double,safePoint:@escaping () throws -> Void)throws {
        guard !text.isEmpty,fontName=="Helvetica",fontSize.isFinite,(4...72).contains(fontSize),bounds.width>4,bounds.height>4 else {throw loss()}
        let syntax=try T035PDFSyntax(bytes,safePoint:safePoint),pages=try syntax.pageReferences()
        guard pages.indices.contains(page) else {throw loss()}
        let annotations=try syntax.annotations(page:pages[page]);guard annotations.indices.contains(index) else {throw loss()}
        let selected=try syntax.dictionary(annotations[index])
        if selected[Data("Q".utf8)] != nil {
            // Q is dispatch only; all eleven FINAL keys/types and exact program,
            // font/ICC/reference/consumer/containment/raster gates must pass.
            try singleLineAppearance(bytes,page:page,index:index,id:id,bounds:bounds,text:text,fontName:fontName,fontSize:fontSize,safePoint:safePoint)
        } else {
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        NSLog("T042-adapter-typed-stage before-visible-text")
        #endif
        try visibleText(bytes,page:page,index:index,expected:text,safePoint:safePoint)
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        NSLog("T042-adapter-typed-stage after-visible-text")
        #endif
        let font=CTFontCreateWithName(fontName as CFString,CGFloat(fontSize),nil)
        guard CTFontCopyPostScriptName(font) as String == fontName else {throw loss()}
        let black=PDFColorValue(red:0,green:0,blue:0,alpha:1)
        let literal=NSAttributedString(string:text,attributes:[
            NSAttributedString.Key(kCTFontAttributeName as String):font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(gray:0,alpha:1)])
        let framesetter=CTFramesetterCreateWithAttributedString(literal)
        let path=CGPath(rect:bounds.insetBy(dx:2,dy:2),transform:nil)
        let frame=CTFramesetterCreateFrame(framesetter,CFRange(location:0,length:literal.length),path,nil)
        let range=CTFrameGetVisibleStringRange(frame)
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        if Array(text.utf16) == [65,100,97], fontSize == 66, bounds == CGRect(x:40,y:150,width:200,height:70) {
            recordPlainAdaFrame(bounds:bounds,font:font,literal:literal,framesetter:framesetter,frame:frame)
        }
        NSLog("T042-adapter-typed-frame location=%ld visible=%ld expected=%ld fontSize=%g width=%g height=%g",
              range.location, range.length, literal.length, fontSize, bounds.width, bounds.height)
        #endif
        guard range.location==0,range.length==literal.length else {throw loss()}
        let reference=try literalPixels(bounds:bounds,color:black,width:1,opacity:1){context in
            context.textMatrix = .identity;CTFrameDraw(frame,context)
        }
        let actual=try savedPixels(bytes,page:page,id:id,safePoint:safePoint)
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        NSLog("T042-adapter-typed-stage before-mask-match")
        #endif
        try match(actual,reference,color:black,opacity:1,safePoint:safePoint)
        }
    }
    static func polylineAppearance(_ bytes:Data,page:Int,id:UUID,bounds:CGRect,points:[PDFPoint],color:PDFColorValue,
                                   width:Double,arrow:Bool,safePoint:@escaping () throws -> Void)throws {
        guard points.count==3 else {throw loss()}
        try vertexAppearance(bytes,page:page,id:id,bounds:bounds,points:points,color:color,width:width,closed:false,arrow:arrow,safePoint:safePoint)
    }
    static func shapeAppearance(_ bytes:Data,page:Int,id:UUID,bounds:CGRect,kind:ReviewShapeKind,points:[PDFPoint],color:PDFColorValue,
                                width:Double,safePoint:@escaping () throws -> Void)throws {
        try ReviewAdmission.shape(kind,points)
        if kind == .rectangle || kind == .ellipse {
            let xs=points.map(\.x),ys=points.map(\.y),box=CGRect(x:xs.min()!,y:ys.min()!,width:xs.max()!-xs.min()!,height:ys.max()!-ys.min()!)
            let reference=try literalPixels(bounds:bounds,color:color,width:width,opacity:1){context in
                if kind == .ellipse {context.strokeEllipse(in:box)} else {context.stroke(box)}
            }
            let actual=try savedPixels(bytes,page:page,id:id,safePoint:safePoint)
            try match(actual,reference,color:color,opacity:1,safePoint:safePoint)
        } else {
            try vertexAppearance(bytes,page:page,id:id,bounds:bounds,points:points,color:color,width:width,
                closed:kind == .polygon,arrow:kind == .arrow,safePoint:safePoint)
        }
    }
    static func vertexAppearance(_ bytes:Data,page:Int,id:UUID,bounds:CGRect,points:[PDFPoint],color:PDFColorValue,
                                 width:Double,closed:Bool,arrow:Bool,safePoint:@escaping () throws -> Void)throws {
        guard points.count>=2,points.count<=256 else {throw loss()}
        let actual=try savedPixels(bytes,page:page,id:id,safePoint:safePoint)
        let reference=try literalPixels(bounds:bounds,color:color,width:width,opacity:1){context in
            context.setLineCap(.round);context.setLineJoin(.round)
            context.move(to:.init(x:points[0].x,y:points[0].y));for point in points.dropFirst(){context.addLine(to:.init(x:point.x,y:point.y))};if closed{context.closePath()};context.strokePath()
            if arrow {
                let end=points[points.count-1],prior=points[points.count-2],length=hypot(end.x-prior.x,end.y-prior.y),size=min(12,max(6,4*width))
                guard length>0 else {throw loss()};let x=(end.x-prior.x)/length,y=(end.y-prior.y)/length
                context.move(to:.init(x:end.x-size*x-size*y/2,y:end.y-size*y+size*x/2));context.addLine(to:.init(x:end.x,y:end.y));context.addLine(to:.init(x:end.x-size*x+size*y/2,y:end.y-size*y-size*x/2));context.strokePath()
            }
        }
        try match(actual,reference,color:color,opacity:1,safePoint:safePoint)
    }
    static func measurementAppearance(_ bytes:Data,page:Int,id:UUID,bounds:CGRect,measurement:ReviewMeasurement,label:String,
                                      safePoint:@escaping () throws -> Void)throws {
        let color=PDFColorValue(red:0,green:0,blue:0,alpha:1),points=measurement.points
        let actual=try savedPixels(bytes,page:page,id:id,safePoint:safePoint)
        let reference=try literalPixels(bounds:bounds,color:color,width:1,opacity:1){context in
            context.move(to:.init(x:points[0].x,y:points[0].y));for p in points.dropFirst(){context.addLine(to:.init(x:p.x,y:p.y))}
            if measurement.kind != .length {context.closePath()};context.strokePath()
            let font=CTFontCreateWithName("Helvetica" as CFString,10,nil)
            let line=CTLineCreateWithAttributedString(NSAttributedString(string:label,attributes:[
                NSAttributedString.Key(kCTFontAttributeName as String):font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(srgbRed:0,green:0,blue:0,alpha:1)]))
            context.textMatrix = .identity;context.textPosition = .init(x:bounds.minX+2,y:bounds.maxY-14);CTLineDraw(line,context)
        }
        try match(actual,reference,color:color,opacity:1,safePoint:safePoint)
    }
    private static func literalPixels(bounds:CGRect,color:PDFColorValue,width:Double,opacity:Double,originalPaint:ReviewInkPaintStyle? = nil,
                                      draw:(CGContext)throws->Void)throws->Data {
        _ = try ReviewStyle(color:color,opacity:opacity,width:width)
        guard bounds.width>0,bounds.height>0 else {throw loss()}
        var data=Data(count:256*256*4)
        try data.withUnsafeMutableBytes{storage in
            guard let c=CGContext(data:storage.baseAddress,width:256,height:256,bitsPerComponent:8,bytesPerRow:1024,
                space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else {throw loss()}
            c.setFillColor(CGColor(gray:1,alpha:1));c.fill(CGRect(x:0,y:0,width:256,height:256));c.scaleBy(x:256/bounds.width,y:256/bounds.height);c.translateBy(x:-bounds.minX,y:-bounds.minY)
            c.setStrokeColor(originalPaint?.color(alpha:color.alpha*opacity)
                ?? CGColor(srgbRed:color.red,green:color.green,blue:color.blue,alpha:color.alpha*opacity));c.setLineWidth(width)
            try draw(c)
        };return data
    }
    /// Finite 256-square sRGB mask: at most two pixels of edge displacement and
    /// 32/255 channel difference at strong coverage, checked in BOTH directions.
    /// Source tests include positive/blank/wrong-color/missing-bend controls.
    /// Parent execution must qualify these thresholds; this is not universal
    /// renderer/glyph certification.
    private static func match(_ actual:Data,_ reference:Data,color:PDFColorValue,opacity:Double,
                              safePoint:()throws->Void)throws {
        guard actual.count==256*256*4,reference.count==actual.count else {throw loss()}
        let a=[UInt8](actual),b=[UInt8](reference)
        let strength=max(1,255*max(1-color.red,max(1-color.green,1-color.blue))*color.alpha*opacity*0.75)
        func contrast(_ d:[UInt8],_ i:Int)->Int {255-Int(min(d[i],min(d[i+1],d[i+2])))}
        func one(_ x:[UInt8],_ y:[UInt8],actualToReference:Bool)throws {
            var ink=0
            for row in 0..<256 {try safePoint();for column in 0..<256 {
                let i=(row*256+column)*4,c=contrast(x,i);if c<8{continue};ink+=1
                var near=false,colorMatch=false
                for r in max(0,row-2)...min(255,row+2){for s in max(0,column-2)...min(255,column+2){
                    let j=(r*256+s)*4;if contrast(y,j)>=8{near=true}
                    if max(abs(Int(x[i])-Int(y[j])),max(abs(Int(x[i+1])-Int(y[j+1])),abs(Int(x[i+2])-Int(y[j+2]))))<=32{colorMatch=true}
                }}
                guard near,Double(c)<strength || colorMatch else {
                    trace(near ? .maskColorFailure:.maskGeometryFailure)
                    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
                    recordMaskFailure(actual:actual,reference:reference,source:x,target:y,row:row,column:column,
                        strength:strength,actualToReference:actualToReference)
                    #endif
                    throw loss()
                }
            }}
            guard ink>0 else {trace(.maskBlankFailure);throw loss()}
        }
        try one(a,b,actualToReference:true);try one(b,a,actualToReference:false)
    }
    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    /// Fixed Ada fixture only, numeric point metrics on the existing XCTest
    /// channel. No AP coordinates, candidate-derived layout or acceptance edit.
    static func recordPlainAdaProducer(bounds:CGRect,base:CTFont,fitted:CTFont,baseLine:CTLine,fittedLine:CTLine) {
        var lines=["gate=plainAdaProducer",rectMetrics("outer",bounds),rectMetrics("inset",bounds.insetBy(dx:2,dy:2))]
        lines += fontMetrics("base",base) + fontMetrics("fitted",fitted)
        lines += lineMetrics("baseLine",baseLine) + lineMetrics("fittedLine",fittedLine)
        recordTextMetrics(lines,name:"T042-plain-Ada-producer-metrics")
    }
    private static func metric(_ n:Double)->String {String(format:"%.17g",n)+" bits="+String(n.bitPattern)}
    private static func rectMetrics(_ label:String,_ r:CGRect)->String {
        "\(label) x=\(metric(Double(r.minX))) y=\(metric(Double(r.minY))) width=\(metric(Double(r.width))) height=\(metric(Double(r.height)))"
    }
    private static func fontMetrics(_ label:String,_ font:CTFont)->[String] {
        ["\(label) size=\(metric(Double(CTFontGetSize(font)))) ascent=\(metric(Double(CTFontGetAscent(font)))) descent=\(metric(Double(CTFontGetDescent(font)))) leading=\(metric(Double(CTFontGetLeading(font))))"]
    }
    private static func lineMetrics(_ label:String,_ line:CTLine)->[String] {
        var ascent:CGFloat=0,descent:CGFloat=0,leading:CGFloat=0
        let width=CTLineGetTypographicBounds(line,&ascent,&descent,&leading)
        return ["\(label) width=\(metric(width)) ascent=\(metric(Double(ascent))) descent=\(metric(Double(descent))) leading=\(metric(Double(leading)))"]
    }
    private static func frameMetrics(_ frame:CTFrame)->[String] {
        let range=CTFrameGetVisibleStringRange(frame),all=CTFrameGetLines(frame) as NSArray
        var result=[rectMetrics("framePathBox",CTFrameGetPath(frame).boundingBoxOfPath),
            "visible location=\(range.location) length=\(range.length) lineCount=\(all.count)"]
        // Diagnostic cap only; never participates in full-string fit policy.
        let count=min(16,all.count)
        if count>0 {
            var origins=[CGPoint](repeating:.zero,count:count)
            origins.withUnsafeMutableBufferPointer { CTFrameGetLineOrigins(frame,CFRange(location:0,length:count),$0.baseAddress!) }
            for (i,p) in origins.enumerated() {result.append("origin index=\(i) x=\(metric(Double(p.x))) y=\(metric(Double(p.y)))")}
        }
        return result
    }
    private static func recordPlainAdaFrame(bounds:CGRect,font:CTFont,literal:NSAttributedString,
                                             framesetter:CTFramesetter,frame:CTFrame) {
        let base=CTFontCreateWithName("Helvetica" as CFString,12,nil),inset=bounds.insetBy(dx:2,dy:2)
        let baseLine=CTLineCreateWithAttributedString(NSAttributedString(string:"Ada",attributes:[NSAttributedString.Key(kCTFontAttributeName as String):base]))
        var fit=CFRange(location:0,length:0)
        let suggestion=CTFramesetterSuggestFrameSizeWithConstraints(framesetter,CFRange(location:0,length:literal.length),nil,inset.size,&fit)
        var lines=["gate=plainAdaReference",rectMetrics("outer",bounds),rectMetrics("inset",inset)]
        lines += fontMetrics("base",base) + fontMetrics("fitted",font)
        lines += lineMetrics("baseLine",baseLine) + lineMetrics("fittedLine",CTLineCreateWithAttributedString(literal))
        lines.append("suggested width=\(metric(Double(suggestion.width))) height=\(metric(Double(suggestion.height))) fitLocation=\(fit.location) fitLength=\(fit.length)")
        lines += frameMetrics(frame)
        recordTextMetrics(lines,name:"T042-plain-Ada-frame-metrics")
    }
    /// Metrics-only adjacent-height experiment. No altered frame reaches the
    /// production reference, saved consumer, fit predicate or mask matcher.
    static func recordPlainAdaHeightProbe() {
        let font=CTFontCreateWithName("Helvetica" as CFString,66,nil)
        let literal=NSAttributedString(string:"Ada",attributes:[NSAttributedString.Key(kCTFontAttributeName as String):font])
        let setter=CTFramesetterCreateWithAttributedString(literal),height=66.0
        var lines=["gate=plainAdaHeightProbe metricsOnly=1 qualifiedOutput=0"]
        var unconstrainedFit=CFRange()
        let suggested=CTFramesetterSuggestFrameSizeWithConstraints(setter,CFRange(location:0,length:literal.length),nil,
            CGSize(width:196,height:CGFloat.greatestFiniteMagnitude),&unconstrainedFit)
        lines.append("unconstrained width=\(metric(Double(suggested.width))) height=\(metric(Double(suggested.height))) fitLength=\(unconstrainedFit.length)")
        for h in [height.nextDown,height,height.nextUp,height+0.25,height+1,height+4,80,100,200] {
            for origin in [CGPoint.zero,CGPoint(x:42,y:152)] {
                let path=CGPath(rect:CGRect(x:origin.x,y:origin.y,width:196,height:h),transform:nil)
                let frame=CTFramesetterCreateFrame(setter,CFRange(location:0,length:literal.length),path,nil)
                lines.append("probe height=\(metric(h)) originX=\(origin.x) originY=\(origin.y)");lines += frameMetrics(frame)
            }
        }
        recordTextMetrics(lines,name:"T042-plain-Ada-height-probe")
    }
    private static func recordTextMetrics(_ lines:[String],name:String) {
        XCTContext.runActivity(named:name) { activity in
            let a=XCTAttachment(data:Data(lines.joined(separator:"\n").utf8),uniformTypeIdentifier:"public.utf8-plain-text")
            a.name=name;a.lifetime = .keepAlways;activity.add(a)
        }
    }
    /// Test-host attachments only. No observer, worker callback, file output or
    /// SDK handle escapes. Called once at the first failed predicate of a match.
    private static func recordMaskFailure(actual:Data,reference:Data,source:[UInt8],target:[UInt8],
                                          row:Int,column:Int,strength:Double,actualToReference:Bool) {
        let i=(row*256+column)*4
        func rgb(_ bytes:[UInt8],_ at:Int)->String {"\(bytes[at]),\(bytes[at+1]),\(bytes[at+2])"}
        var eligible=[String](),minimum=256,bestRow = -1,bestColumn = -1
        var eligibleMinimum=256,eligibleRow = -1,eligibleColumn = -1
        // Repeat only the failing 5x5 neighborhood, preserving the policy's
        // distinction: proximity uses contrast>=8; color tests ALL neighbors.
        for r in max(0,row-2)...min(255,row+2) {for s in max(0,column-2)...min(255,column+2) {
            let j=(r*256+s)*4,contrast=255-Int(min(target[j],min(target[j+1],target[j+2])))
            let distance=max(abs(Int(source[i])-Int(target[j])),max(abs(Int(source[i+1])-Int(target[j+1])),abs(Int(source[i+2])-Int(target[j+2]))))
            if distance<minimum {minimum=distance;bestRow=r;bestColumn=s}
            if contrast>=8 {
                eligible.append("x=\(s) y=\(r) rgb=\(rgb(target,j)) contrast=\(contrast) maxChannelDistance=\(distance)")
                if distance<eligibleMinimum {eligibleMinimum=distance;eligibleRow=r;eligibleColumn=s}
            }
        }}
        let metadata=[
            "gate=firstMaskFailure direction=\(actualToReference ? "actual-to-reference":"reference-to-actual")",
            "x=\(column) y=\(row) sourceRGB=\(rgb(source,i)) targetSameCoordinateRGB=\(rgb(target,i))",
            "sourceContrast=\(255-Int(min(source[i],min(source[i+1],source[i+2])))) strength=\(String(format:"%.17g",strength))",
            "radius=2 channelTolerance=32 proximityContrast=8 eligibleCount=\(eligible.count)",
            "minimumAllDistance=\(minimum) x=\(bestColumn) y=\(bestRow) rgb=\(rgb(target,(bestRow*256+bestColumn)*4))",
            "minimumEligibleDistance=\(eligibleMinimum) x=\(eligibleColumn) y=\(eligibleRow) (256/-1 means absent)",
            "actual: colorSpace=kCGColorSpaceSRGB alpha=premultipliedLast bitmapInfo=\(CGImageAlphaInfo.premultipliedLast.rawValue) width=256 height=256 rowStride=1024 bitsPerComponent=8",
            "reference: colorSpace=kCGColorSpaceSRGB alpha=premultipliedLast bitmapInfo=\(CGImageAlphaInfo.premultipliedLast.rawValue) width=256 height=256 rowStride=1024 bitsPerComponent=8",
            "coordinates are buffer column/row; eligible neighbors:",eligible.joined(separator:"\n")
        ].joined(separator:"\n")
        XCTContext.runActivity(named:"T041 first mask failure (owned test buffers)") { activity in
            for (name,data,type) in [("T041-mask-actual-rgba",actual,"public.data"),
                                     ("T041-mask-reference-rgba",reference,"public.data"),
                                     ("T041-mask-first-failure",Data(metadata.utf8),"public.utf8-plain-text")] {
                let attachment=XCTAttachment(data:data,uniformTypeIdentifier:type)
                attachment.name=name;attachment.lifetime = .keepAlways;activity.add(attachment)
            }
        }
    }
    #endif
    static func attachment(_ bytes: Data, page: Int, index: Int, id: UUID, bounds: CGRect,
                           name: String, payload: Data, safePoint: @escaping () throws -> Void) throws {
        let syntax = try T035PDFSyntax(bytes, safePoint: safePoint), pages = try syntax.pageReferences()
        let values = try syntax.annotations(page: pages[page])
        guard values.count == index + 1 else { throw loss() }
        let a = try syntax.dictionary(values[index])
        func key(_ text: String) -> Data { Data(text.utf8) }
        guard Set(a.keys) == Set(["Type","Subtype","Rect","FS","F","NM","P","Name"].map(key)),
              a[key("Subtype")] == .name(key("FileAttachment")), a[key("P")] == .reference(pages[page]),
              a[key("F")] == .number("4"), let file = a[key("FS")] else { throw loss() }
        let fs = try syntax.dictionary(file)
        var exactName = Data([0xfe, 0xff]); for unit in name.utf16 { exactName.append(UInt8(unit >> 8)); exactName.append(UInt8(unit & 255)) }
        guard Set(fs.keys) == Set(["Type","F","UF","EF"].map(key)), fs[key("Type")] == .name(key("Filespec")),
              fs[key("F")] == .string(exactName), fs[key("UF")] == .string(exactName), let ef = fs[key("EF")] else { throw loss() }
        let files = try syntax.dictionary(ef)
        guard Set(files.keys) == Set([key("F"),key("UF")]), let data = files[key("F")], data == files[key("UF")],
              case .stream(let dictionary, let encoded) = try syntax.resolve(data),
              try syntax.decodedStream(encoded, dictionary: dictionary) == payload else { throw loss() }
        guard let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider), let rawPage = cg.page(at: page + 1)?.dictionary else { throw loss() }
        var array: CGPDFArrayRef?, selected: CGPDFDictionaryRef?, nm: CGPDFStringRef?, box: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(rawPage,"Annots",&array), let array, CGPDFArrayGetDictionary(array,index,&selected), let selected,
              CGPDFDictionaryGetString(selected,"NM",&nm), let nm, let text = CGPDFStringCopyTextString(nm), text as String == id.uuidString,
              CGPDFDictionaryGetArray(selected,"Rect",&box), let box, CGPDFArrayGetCount(box) == 4 else { throw loss() }
        for (i,n) in [bounds.minX,bounds.minY,bounds.maxX,bounds.maxY].enumerated() {
            var actual: CGPDFReal = 0; guard CGPDFArrayGetNumber(box,i,&actual), actual == n else { throw loss() }
        }
        try safePoint()
    }
}
