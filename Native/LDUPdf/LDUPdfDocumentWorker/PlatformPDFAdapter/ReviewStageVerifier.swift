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
        case typedSingleLineProducerSelected,singleLineMissingQFailure,singleLineFontPayloadFailure,singleLineLiteralEntered
        case singleLineExpectedDrawingEntered
        case textBoxNativeProjectionEntered,textBoxNativeProjectionPassed
        case typedFontPresenceFailure,typedFontNameFailure,typedFontSizeFailure
        case originalInkPaintEntered,originalInkPaintPassed,retainedInkPaintEntered,retainedInkPaintPassed
        case authoredSRGBEntered,authoredSRGBPassed
        case newInkStoredEntered,newInkStoredPassed,newInkUsedPaintEntered,newInkUsedPaintPassed,newInkLiteralEntered,newInkLiteralPassed
        case inkExpectedStoredEntered,inkExpectedStoredPassed,inkGetterCoordinatesDiffer
        case retainedIntermediatePaintEntered,retainedIntermediatePaintPassed,retainedNativeObservePassed,retainedNativeApplyPassed
    }
    static func trace(_ stage:Trace) {
        #if DEBUG
        NSLog("T041-review-subgate:%@",stage.rawValue)
        #endif
        #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
        (Thread.current.threadDictionary[qualificationTraceKey] as? QualificationTrace)?.stages.append(stage)
        #endif
    }
    #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
    // Ephemeral observations on the current native-lane thread only. No
    // process-global mutable recorder, SDK owner, callback or admission flag.
    private static let qualificationTraceKey="T042.ReviewStageVerifier.qualificationTrace"
    nonisolated private final class QualificationTrace {var stages=[Trace]()}
    static func recordedTracesForQualification(_ body:() throws ->Void) rethrows ->[Trace] {
        dispatchPrecondition(condition:.onQueue(NativeExecutionLane.queue))
        let dictionary=Thread.current.threadDictionary
        precondition(dictionary[qualificationTraceKey] == nil)
        let recording=QualificationTrace();dictionary[qualificationTraceKey]=recording
        defer {dictionary.removeObject(forKey:qualificationTraceKey)}
        try body();return recording.stages
    }
    #endif
    nonisolated struct FormsSignaturePlacement {
        let bounds: CGRect
        let rotation: Int

        var logicalBounds: CGRect {
            guard rotation == 90 || rotation == 270 else { return bounds }
            return CGRect(origin: bounds.origin, size: CGSize(width: bounds.height, height: bounds.width))
        }

        var localTransform: CGAffineTransform {
            switch rotation {
            case 90: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: bounds.width, ty: 0)
            case 180: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: bounds.width, ty: bounds.height)
            case 270: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: bounds.height)
            default: .identity
            }
        }

        init(bounds: CGRect, rotation: Int) throws {
            guard [90, 180, 270].contains(rotation) else { throw ReviewStageVerifier.loss() }
            self.bounds = bounds
            self.rotation = rotation
        }

        func placedStrokes(_ signature: VisualSignatureValue) throws -> [[PDFPoint]] {
            let layout = CGRect(origin: .zero, size: logicalBounds.size)
            return try signature.placedStrokes(in: PDFRect(x: 0, y: 0, width: layout.width, height: layout.height)).map { stroke in
                stroke.map { point in
                    let transformed = CGPoint(x: point.x, y: point.y).applying(localTransform)
                    return PDFPoint(x: bounds.minX + transformed.x, y: bounds.minY + transformed.y)
                }
            }
        }
    }

    static func importAdded(_ raw: Data, original: Data, facts: [String: Any], page: Int, index: Int,
                            id: UUID, subtype: String, bounds: CGRect, metadata: LDUPdfSDKReviewMetadata? = nil,
                            savedBounds: CGRect? = nil, capture: ((Data) -> Void)?,
                            safePoint: @escaping () throws -> Void) throws -> Data {
        try safePoint()
        let coordinates = [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY].map { NSNumber(value: Double($0)) }
        var cancellation: (any Error)?
        let checkpoint: () -> Bool = { do { try safePoint(); return true } catch { cancellation = error; return false } }
        let candidate: Data
        let ordinaryAppearance: Bool
        do {
            let observation = try LDUPdfNativeStage.observeSDKReview(original, candidate: raw, page: page,
                annotationID: id.uuidString, subtype: subtype, bounds: coordinates, metadata: metadata, safePoint: checkpoint)
            ordinaryAppearance = observation.ordinaryAppearance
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
        let callout = try metadata.flatMap { try calloutGeometry($0) }
        guard callout == nil || ordinaryAppearance else { throw loss() }
        try storedSelection(candidate, page: page, index: index, id: id, subtype: subtype, bounds: savedBounds ?? bounds, coordinates: callout?.coordinates)
        trace(.importSelectionPassed)
        if let metadata, metadata.kind != .ordinaryText || ordinaryAppearance {
            let syntax=try T035PDFSyntax(candidate,safePoint:safePoint),pages=try syntax.pageReferences()
            let items=try syntax.annotations(page:pages[page]),a=try syntax.dictionary(items[index])
            switch metadata.kind {
            case .inkOpacity:
                try inkOpacity(candidate,page:page,index:index,alpha:metadata.opacity,safePoint:safePoint)
            case .typedText:
                guard metadata.fontName == "Helvetica",metadata.fontSize == 66,
                      a[Data("DA".utf8)] == .string(Data("/Helvetica 66 Tf 0 g".utf8)) else {throw loss()}
            case .ordinaryText:
                try verifyOrdinaryDA(a[Data("DA".utf8)])
                do {try LDUPdfNativeStage.verifyOrdinaryReview(candidate,page:page,annotationIndex:index,
                    annotationID:id.uuidString,metadata:metadata,safePoint:checkpoint)}
                catch {if let cancellation {throw cancellation};throw failure(error)}
            case .practicalText:
                guard metadata.fontName == "Helvetica",metadata.fontSize>0,metadata.fontSize<=72,
                      metadata.fontSize.rounded(.down)==metadata.fontSize,
                      a[Data("DA".utf8)] == .string(Data("/Helvetica \(Int(metadata.fontSize)) Tf 0 g".utf8)) else {throw loss()}
            case .textBox:
                guard metadata.fontName == "Helvetica",metadata.fontSize == 12,
                      a[Data("DA".utf8)] == .string(Data("/Helvetica 12 Tf 0 g".utf8)) else {throw loss()}
            case .boxGeometry:
                // Native observe/apply has closed every request-bound box role.
                // This metadata kind adapts neither DA nor CA on final bytes.
                guard let kind=metadata.shapeKind, let author=metadata.producerAuthor,
                      kind == "rectangle" || kind == "ellipse",
                      a[Data("Subtype".utf8)] == .name(Data((kind == "ellipse" ? "Circle":"Square").utf8)),
                      a[Data("T".utf8)] == .string(Data(author.utf8)),
                      a[Data("DA".utf8)] == nil, a[Data("CA".utf8)] == nil else {throw loss()}
            case .lineGeometry:
                guard let kind=metadata.shapeKind,let author=metadata.producerAuthor,
                      kind == "line" || kind == "arrow",a[Data("Subtype".utf8)] == .name(Data("Line".utf8)),
                      a[Data("T".utf8)] == .string(Data(author.utf8)),
                      a[Data("DA".utf8)] == nil,a[Data("CA".utf8)] == nil else {throw loss()}
            @unknown default:throw loss()
            }
        }
        try safePoint(); return candidate
    }
    static func verifyOrdinaryDA(_ value:T035PDFValue?) throws {
        guard value == .string(Data("/Helvetica 12 Tf 0 g".utf8)) else {throw loss()}
    }
    static func calloutGeometry(_ metadata: LDUPdfSDKReviewMetadata) throws -> (bounds: CGRect, insets: [NSNumber], coordinates: [CGFloat])? {
        guard metadata.kind == .ordinaryText, metadata.ordinaryKind == "callout" else { return nil }
        guard let text = metadata.textBounds?.map(\.doubleValue), text.count == 4,
              let points = metadata.callout?.map(\.doubleValue), points.count == 4 || points.count == 6 else { throw loss() }
        var rect = text
        for index in stride(from: 0, to: points.count, by: 2) {
            rect[0] = min(rect[0], points[index] - 1)
            rect[1] = min(rect[1], points[index + 1] - 1)
            rect[2] = max(rect[2], points[index] + 1)
            rect[3] = max(rect[3], points[index + 1] + 1)
        }
        return (CGRect(x: rect[0], y: rect[1], width: rect[2] - rect[0], height: rect[3] - rect[1]),
                [text[0] - rect[0], rect[3] - text[3], rect[2] - text[2], text[1] - rect[1]].map { NSNumber(value: $0) },
                rect.map { CGFloat($0) })
    }
    static func ordinaryMetadata(kind:String,text:String,author:String,bounds:CGRect,callout:[Double],
                                 safePoint:()throws->Void)throws -> LDUPdfSDKReviewMetadata? {
        let units=Array(text.utf16)
        let validCallout = kind == "callout" ? (callout.count == 4 || callout.count == 6) : callout.isEmpty
        guard validCallout,callout.allSatisfy({$0.isFinite && abs($0)<=1e9}),
              !units.isEmpty,units.count<=1024,units.allSatisfy({(32...126).contains($0)}),
              units.contains(where:{$0 != 32}),!author.isEmpty,author.utf8.count<=256 else {return nil}
        let font=CTFontCreateWithName("Helvetica" as CFString,12,nil)
        guard CTFontCopyPostScriptName(font) as String == "Helvetica",CTFontGetMatrix(font) == .identity else {return nil}
        var glyphs=[CGGlyph](repeating:0,count:units.count)
        guard CTFontGetGlyphsForCharacters(font,units,&glyphs,units.count),!glyphs.contains(0) else {return nil}
        var tables=[Data](),total=0
        for tag in ["head","hhea","maxp","cmap","glyf","hmtx","loca","cvt ","fpgm","prep","name","post","Zapf"] {
            try safePoint();let value=tag.utf8.reduce(UInt32(0)){($0<<8)|UInt32($1)}
            guard let data=CTFontCopyTable(font,CTFontTableTag(value),[]) as Data?,data.count<=1_048_576 else {return nil}
            total+=data.count;guard total<=4_194_304 else {return nil};tables.append(data)
        }
        return .init(ordinaryText:text,kind:kind,bounds:[bounds.minX,bounds.minY,bounds.maxX,bounds.maxY].map{NSNumber(value:Double($0))},
            author:author,callout:callout.map{NSNumber(value:$0)},trustedTables:tables,
            glyphPairs:zip(units,glyphs).flatMap{[NSNumber(value:$0.0),NSNumber(value:$0.1)]})
    }
    static func storedSelection(_ bytes: Data, page: Int, index: Int, id: UUID, subtype: String, bounds: CGRect,
                                coordinates: [CGFloat]? = nil) throws {
        guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider), let p = pdf.page(at: page + 1)?.dictionary else { throw loss() }
        var array: CGPDFArrayRef?, a: CGPDFDictionaryRef?, rectangle: CGPDFArrayRef?, ap: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
        var type: UnsafePointer<CChar>?, name: CGPDFStringRef?
        guard CGPDFDictionaryGetArray(p, "Annots", &array), let array, CGPDFArrayGetCount(array) == index + 1,
              CGPDFArrayGetDictionary(array, index, &a), let a,
              CGPDFDictionaryGetName(a, "Subtype", &type), let type, String(cString: type) == subtype,
              CGPDFDictionaryGetString(a, "NM", &name), let name, let text = CGPDFStringCopyTextString(name), text as String == id.uuidString,
              CGPDFDictionaryGetArray(a, "Rect", &rectangle), let rectangle, CGPDFArrayGetCount(rectangle) == 4,
              CGPDFDictionaryGetDictionary(a, "AP", &ap), let ap, CGPDFDictionaryGetStream(ap, "N", &stream), stream != nil else { throw loss() }
        let expected = coordinates ?? [bounds.minX, bounds.minY, bounds.maxX, bounds.maxY]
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
    /// Closed ORIGINAL/request decision before using the unsupported setter's
    /// replacement proof. Neither a RAW field nor a pixel match selects it.
    static func retainedIntermediateOriginal(_ original:Data,page:Int,index:Int,identity:String,retained:[[PDFPoint]],
                                            path:[PDFPoint],radius:Double,safePoint:@escaping ()throws->Void)throws->ReviewInkPaintStyle? {
        guard page == 1,index == 7,radius == 1,
              path == [.init(x:100,y:90),.init(x:100,y:110)],
              retained == [[.init(x:40,y:150),.init(x:140,y:150)]] else {return nil}
        let syntax=try T035PDFSyntax(original,safePoint:safePoint),pages=try syntax.pageReferences()
        guard pages.indices.contains(page) else {throw loss()}
        let items=try syntax.annotations(page:pages[page])
        guard items.indices.contains(index) else {throw loss()}
        let d=try syntax.dictionary(items[index])
        guard case .number(let ca)?=d[syntax.key("CA")],try T035PDFSyntax.sameNumber(ca,"0.5") else {return nil}
        guard case .string(let name)?=d[syntax.key("NM")],let uuid=UUID(uuidString:identity),
              name == Data(uuid.uuidString.utf8) else {throw loss()}
        let paint=try ReviewInkPaintStyle.original(d,syntax:syntax,bounds:CGRect(x:32,y:92,width:116,height:66),
            strokes:[[.init(x:40,y:100),.init(x:140,y:100)],[.init(x:40,y:150),.init(x:140,y:150)]],
            style:try ReviewStyle(color:.init(red:1,green:0,blue:0,alpha:1),opacity:0.5,width:8),safePoint:safePoint)
        guard paint.profile == .sRGBRound else {throw loss()}
        return paint
    }
    static func requireRetainedInkIntermediate(_ raw:Data,original:Data,page:Int,index:Int,identity:String,
                                               retained:[[PDFPoint]],path:[PDFPoint],radius:Double,
                                               safePoint:@escaping ()throws->Void)throws {
        trace(.retainedIntermediatePaintEntered)
        guard let paint=try retainedIntermediateOriginal(original,page:page,index:index,identity:identity,
            retained:retained,path:path,radius:radius,safePoint:safePoint) else {throw loss()}
        try requireRetainedInkAP(raw,page:page,index:index,identity:identity)
        let syntax=try T035PDFSyntax(raw,safePoint:safePoint),pages=try syntax.pageReferences()
        guard pages.indices.contains(page) else {throw loss()}
        let items=try syntax.annotations(page:pages[page])
        guard items.indices.contains(index) else {throw loss()}
        let d=try syntax.dictionary(items[index])
        try paint.requireRetainedIntermediateAppearance(d,syntax:syntax,safePoint:safePoint)
        trace(.retainedIntermediatePaintPassed)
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
        #if DEBUG
        NSLog("T041-visible-text-native-enter")
        #endif
        do{actual=try LDUPdfNativeStage.reviewAppearanceText(bytes,expectedFacts:facts,page:page,annotationIndex:index,safePoint:checkpoint)}
        catch{
            #if DEBUG
            NSLog("T041-visible-text-native-failed code=%ld cancelled=%d",(error as NSError).code,cancellation == nil ? 0:1)
            #endif
            #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
            if diagnostic {NSLog("T042-fixed-text native-failure cancelled=%d code=%ld",cancellation == nil ? 0:1,(error as NSError).code)}
            #endif
            if let cancellation{throw cancellation};throw failure(error)
        }
        let intended=String(String.UnicodeScalarView(expected.unicodeScalars.filter{$0.value != 10 && $0.value != 13}))
        #if DEBUG
        let requestedUnits=Array(intended.utf16),actualUnits=Array(actual.utf16)
        let firstDifference=zip(requestedUnits,actualUnits).enumerated().first(where:{$0.element.0 != $0.element.1})?.offset ?? min(requestedUnits.count,actualUnits.count)
        NSLog("T041-visible-text-native-returned expectedLength=%ld actualLength=%ld firstDifference=%ld expectedSpace=%d actualSpace=%d",
            requestedUnits.count,actualUnits.count,firstDifference,
            firstDifference<requestedUnits.count && requestedUnits[firstDifference]==32 ? 1:0,
            firstDifference<actualUnits.count && actualUnits[firstDifference]==32 ? 1:0)
        #endif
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
        guard !intended.isEmpty,Array(actual.utf16)==Array(intended.utf16) else {
            #if DEBUG
            NSLog("T041-visible-text-exact-UTF16-failed")
            #endif
            throw loss()
        }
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
                #if DEBUG
                NSLog("T041-visible-text-achromatic-failed pixel=%ld",i/4)
                #endif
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
        // The measured opaque unit signature has a separate new-selected-only
        // whole-program proof. Other requests keep the existing explicit-width
        // recipes. Original/retained entry points never select the new recipe.
        let paint=ReviewInkPaintStyle(profile:.sRGBRound,style:style)
        trace(.newInkUsedPaintEntered)
        try paint.requireNewSelectedAppearance(d,syntax:syntax,bounds:bounds,strokes:strokes,safePoint:safePoint)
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
    enum PracticalTextMode {case signature,textBox}
    struct PracticalTypedGlyph {
        let glyph: CGGlyph, code: UInt8, start: Int, end: Int
        let position: CGPoint, advance: CGSize, outline: CGPath?
    }
    struct PracticalTypedLine {
        let range:Range<Int>,baseline:CGPoint
        let typographicWidth:Double,trailingWhitespaceWidth:Double
    }
    struct TextBoxNativeProjection {
        let requestUTF16:[UInt16],expectedUTF16:[UInt16],omittedSpaceIndices:[Int]
        var expectedString:String {String(decoding:expectedUTF16,as:UTF16.self)}
    }
    struct PracticalTypedPlan {
        let font: CTFont, size: Double, glyphs: [PracticalTypedGlyph], tables: [Data]
        let text: String, bounds: CGRect, mode: PracticalTextMode
        let lines:[PracticalTypedLine]
        var layout: [NSNumber] { glyphs.flatMap { g in
            [Double(g.glyph),Double(g.code),Double(g.start),Double(g.end),Double(g.position.x),Double(g.position.y),Double(g.advance.width),Double(g.advance.height)].map { NSNumber(value:$0) }
        } }
        var usedPairs: [NSNumber] { glyphs.flatMap { [NSNumber(value:$0.code),NSNumber(value:$0.glyph)] } }
        func metadata(author:String,formsRotation:Int? = nil)->LDUPdfSDKReviewMetadata {
            let b=[bounds.minX,bounds.minY,bounds.width,bounds.height].map{NSNumber(value:Double($0))}
            if mode == .textBox {return .init(textBoxText:text,bounds:b,producerAuthor:author,trustedTables:tables,glyphLayout:layout)}
            let layoutWithPlacement = formsRotation.map { layout + [NSNumber(value:$0)] } ?? layout
            return .init(practicalText:text,fontSize:size,bounds:b,producerAuthor:author,trustedTables:tables,glyphLayout:layoutWithPlacement)
        }
        /// Measured public CT producer / PDFium consumer relation, ONLY for
        /// nonfinal textbox line suffixes. Derivation consumes fresh trusted
        /// request layout, never candidate/native text or serialized getters.
        /// Caller must first prove the FULL request's stored text, font and AP,
        /// including every space Tj and every source-derived line position.
        func textBoxNativeProjection(safePoint:()throws->Void)throws->TextBoxNativeProjection {
            func refuse()->OperationError {OperationError(code:.unsupportedContent)}
            let units=Array(text.utf16)
            guard mode == .textBox,size==12,!units.isEmpty,!lines.isEmpty,
                  lines.count<=units.count,glyphs.count==units.count else {throw refuse()}
            var cursor=0,previousY:CGFloat?,omitted=[Int]()
            for line in lines {
                try safePoint()
                guard line.range.lowerBound==cursor,line.range.upperBound>cursor,line.range.upperBound<=units.count,
                      [line.baseline.x,line.baseline.y].allSatisfy(\.isFinite),line.typographicWidth.isFinite,
                      line.trailingWhitespaceWidth.isFinite,line.typographicWidth>0,line.trailingWhitespaceWidth>=0,
                      line.trailingWhitespaceWidth<=line.typographicWidth else {throw refuse()}
                if let previousY {guard line.baseline.y<previousY else {throw refuse()}}
                for i in line.range {
                    let g=glyphs[i]
                    guard g.start==i,g.end==i+1,g.position.y==line.baseline.y else {throw refuse()}
                }
                var firstTrailing=line.range.upperBound
                while firstTrailing>line.range.lowerBound,units[firstTrailing-1]==32 {firstTrailing-=1}
                var trailingAdvance=0.0
                for i in firstTrailing..<line.range.upperBound {
                    let g=glyphs[i]
                    guard g.code==32,g.outline?.isEmpty != false,g.advance.width.isFinite,
                          g.advance.width>0,g.advance.height==0 else {throw refuse()}
                    trailingAdvance+=Double(g.advance.width)
                }
                // Exact CT trailing width must identify precisely these source
                // space records. Unknown/ambiguous whitespace profiles refuse.
                guard trailingAdvance.isFinite,trailingAdvance==line.trailingWhitespaceWidth else {throw refuse()}
                if line.range.upperBound<units.count,firstTrailing<line.range.upperBound {
                    guard firstTrailing>line.range.lowerBound,units[line.range.upperBound] != 32 else {throw refuse()}
                    omitted.append(contentsOf:firstTrailing..<line.range.upperBound)
                }
                cursor=line.range.upperBound;previousY=line.baseline.y
            }
            guard cursor==units.count else {throw refuse()}
            let indices=Set(omitted)
            guard indices.count==omitted.count,omitted.allSatisfy({units[$0]==32}) else {throw refuse()}
            let expected=units.enumerated().compactMap{indices.contains($0.offset) ? nil:$0.element}
            let result=TextBoxNativeProjection(requestUTF16:units,expectedUTF16:expected,omittedSpaceIndices:omitted)
            guard !expected.isEmpty,Array(result.expectedString.utf16)==expected else {throw refuse()}
            return result
        }
    }
    static func legacySingleLine(text:String,bounds:CGRect)->Bool {
        let u=Array(text.utf16)
        return bounds == CGRect(x:40,y:150,width:200,height:70) && (u == [65,100,97] || u == [65,100,97,32,101,769])
    }
    /// Rebuilt separately for production and final verification. No candidate,
    /// subset font, capture file, producer plan or serialized coordinate input.
    static func practicalTypedPlan(text:String,bounds:CGRect,mode:PracticalTextMode = .signature,safePoint:()throws->Void)throws->PracticalTypedPlan {
        func refuse(line:UInt = #line)->OperationError {
            #if DEBUG && (T035_TEST_HOST || T042_TEST_HOST)
            NSLog("T042-practical-plan-gate:%lu",line)
            #endif
            return OperationError(code:.unsupportedContent)
        }
        try safePoint();try ReviewAdmission.text(text,limit:4096)
        let units=Array(text.utf16),inset=bounds.insetBy(dx:2,dy:2)
        guard !units.isEmpty,inset.width>0,inset.height>0,
              [bounds.minX,bounds.minY,bounds.maxX,bounds.maxY].allSatisfy(\.isFinite),
              text.unicodeScalars.allSatisfy({$0.value>=32 && $0.value != 127 && !CharacterSet.controlCharacters.contains($0)}),
              let codes=text.data(using:.macOSRoman,allowLossyConversion:false),codes.count==units.count,
              let decoded=String(data:codes,encoding:.macOSRoman),Array(decoded.utf16)==units,
              // The complete private RTF constructor currently closes CP1252
              // literal/hex/brace/backslash escapes. A different Unicode RTF
              // representation remains an unsupported producer profile; no
              // unmeasured escape is guessed or request string normalized.
              text.data(using:.windowsCP1252,allowLossyConversion:false) != nil else {throw refuse()}
        func font(_ size:Double)throws->CTFont {
            let f=CTFontCreateWithName("Helvetica" as CFString,CGFloat(size),nil)
            guard CTFontCopyPostScriptName(f) as String == "Helvetica",CTFontGetSize(f)==size,CTFontGetMatrix(f) == .identity else {throw refuse()};return f
        }
        func line(_ f:CTFont)->CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string:text,attributes:[
                NSAttributedString.Key(kCTFontAttributeName as String):f,
                NSAttributedString.Key(kCTLigatureAttributeName as String):0]))
        }
        func sameSourceFont(_ observed:CTFont,_ expected:CTFont)->Bool {
            // Core Text specializes run descriptors for the requested features;
            // CFEqual on descriptors is not font-program identity. Compare the
            // entire closed source-table family as well as size/matrix/traits.
            guard CTFontCopyPostScriptName(observed) as String == "Helvetica",
                  CTFontGetSize(observed)==CTFontGetSize(expected),CTFontGetMatrix(observed)==CTFontGetMatrix(expected),
                  CFEqual(CTFontCopyTraits(observed),CTFontCopyTraits(expected)) else {return false}
            let a=CTFontCopyVariation(observed),b=CTFontCopyVariation(expected)
            guard (a == nil && b == nil) || (a != nil && b != nil && CFEqual(a!,b!)) else {return false}
            for tag in ["head","hhea","maxp","cmap","glyf","hmtx","loca","cvt ","fpgm","prep","name","post","Zapf"] {
                let code=tag.utf8.reduce(UInt32(0)){($0<<8)|UInt32($1)}
                guard let left=CTFontCopyTable(observed,code,[]) as Data?,let right=CTFontCopyTable(expected,code,[]) as Data?,
                      left.count<=1_048_576,left==right else {return false}
            }
            return true
        }
        let base=try font(12),initial=line(base)
        var ascent:CGFloat=0,descent:CGFloat=0,leading:CGFloat=0
        let initialWidth=CTLineGetTypographicBounds(initial,&ascent,&descent,&leading)
        guard initialWidth.isFinite,initialWidth>0 else {throw refuse()}
        var ink=CGRect.null
        for value in CTLineGetGlyphRuns(initial) as NSArray {
            guard CFGetTypeID(value as CFTypeRef)==CTRunGetTypeID() else {throw refuse()}
            let run=value as! CTRun,n=CTRunGetGlyphCount(run),attrs=CTRunGetAttributes(run) as NSDictionary
            guard let raw=attrs[kCTFontAttributeName],CFGetTypeID(raw as CFTypeRef)==CTFontGetTypeID(),sameSourceFont(raw as! CTFont,base),n>0,n<=units.count else {throw refuse()}
            var glyphs=[CGGlyph](repeating:0,count:n),positions=[CGPoint](repeating:.zero,count:n)
            CTRunGetGlyphs(run,CFRange(location:0,length:n),&glyphs);CTRunGetPositions(run,CFRange(location:0,length:n),&positions)
            for i in 0..<n {
                var t=CGAffineTransform(translationX:positions[i].x,y:positions[i].y)
                if let p=CTFontCreatePathForGlyph(base,glyphs[i],&t),!p.isEmpty {ink=ink.union(p.boundingBox)}
            }
        }
        guard !ink.isNull,[ink.minX,ink.minY,ink.maxX,ink.maxY,ascent,descent,leading].allSatisfy(\.isFinite) else {throw refuse()}
        let overhang=max(0,-ink.minX),top=max(ascent+leading,ink.maxY),bottom=min(-descent,ink.minY)
        // If the control outline, rather than typographic ascent, determines
        // the top edge, choose a strictly interior integral automatic baseline.
        // One point of available height guarantees that grid choice without a
        // tolerance, requested-coordinate change or post-candidate correction.
        let controlTop=top==ink.maxY
        let maximum=min(72,12*min(inset.width/max(1,initialWidth),inset.height/max(1,ascent+descent+leading)))
        let inkHeight=mode == .signature && controlTop ? inset.height-1:inset.height
        let inkMaximum=12*min(inset.width/max(1,max(initialWidth,ink.maxX)+overhang),inkHeight/max(1,top-bottom))
        let size=mode == .signature ? floor(min(maximum,inkMaximum)):12
        guard size.isFinite,size>0,(mode == .textBox || size<=maximum) else {throw refuse()}
        let trusted=try font(size)
        var lines=[(CTLine,CGPoint)](),lineRecords=[PracticalTypedLine]()
        if mode == .signature {
            let shaped=line(trusted),range=CTLineGetStringRange(shaped),width=CTLineGetTypographicBounds(shaped,nil,nil,nil)
            guard range.location==0,range.length==units.count,width.isFinite,width>0,width+overhang*size/12<=inset.width else {throw refuse()}
            let idealY=inset.maxY-top*size/12
            lines.append((shaped,.init(x:inset.minX+overhang*size/12,y:controlTop ? ceil(idealY)-1:idealY)))
            lineRecords.append(.init(range:0..<units.count,baseline:lines[0].1,typographicWidth:width,
                trailingWhitespaceWidth:CTLineGetTrailingWhitespaceWidth(shaped)))
        } else {
            let attributed=NSAttributedString(string:text,attributes:[NSAttributedString.Key(kCTFontAttributeName as String):trusted,NSAttributedString.Key(kCTLigatureAttributeName as String):0])
            let typesetter=CTTypesetterCreateWithAttributedString(attributed)
            var cursor=0,row=0
            while cursor<units.count {
                try safePoint();let length=CTTypesetterSuggestLineBreak(typesetter,cursor,Double(inset.width-overhang))
                guard length>0,length<=units.count-cursor else {throw refuse()}
                let shaped=CTTypesetterCreateLine(typesetter,CFRange(location:cursor,length:length))
                let width=CTLineGetTypographicBounds(shaped,nil,nil,nil)
                let range=CTLineGetStringRange(shaped),trailing=CTLineGetTrailingWhitespaceWidth(shaped)
                guard range.location==cursor,range.length==length,trailing.isFinite,trailing>=0 else {throw refuse()}
                // Wrapping retains the complete trailing-space code records;
                // visible ink must fit, and no request character is dropped.
                guard width.isFinite,width>0,max(0,width-CTLineGetTrailingWhitespaceWidth(shaped))+overhang<=inset.width else {throw refuse()}
                let idealY=inset.maxY-top-Double(row)*(top-bottom+leading)
                lines.append((shaped,.init(x:inset.minX+overhang,y:controlTop ? ceil(idealY)-1:idealY)))
                lineRecords.append(.init(range:cursor..<(cursor+length),baseline:lines[lines.count-1].1,
                    typographicWidth:width,trailingWhitespaceWidth:trailing))
                cursor+=length;row+=1
            }
        }
        var result=[PracticalTypedGlyph](),covered=0,visible=0
        for (shaped,baseline) in lines {
        for value in CTLineGetGlyphRuns(shaped) as NSArray {
            try safePoint();guard CFGetTypeID(value as CFTypeRef)==CTRunGetTypeID() else {throw refuse()}
            let run=value as! CTRun,r=CTRunGetStringRange(run),n=CTRunGetGlyphCount(run),attrs=CTRunGetAttributes(run) as NSDictionary
            guard let raw=attrs[kCTFontAttributeName],CFGetTypeID(raw as CFTypeRef)==CTFontGetTypeID(),sameSourceFont(raw as! CTFont,trusted),
                  CTRunGetStatus(run).rawValue==0,CTRunGetTextMatrix(run) == .identity,r.location==covered,r.length>0,r.length<=units.count-covered,n==r.length else {throw refuse()}
            var glyphs=[CGGlyph](repeating:0,count:n),positions=[CGPoint](repeating:.zero,count:n),advances=[CGSize](repeating:.zero,count:n),starts=[CFIndex](repeating:0,count:n)
            let all=CFRange(location:0,length:n)
            CTRunGetGlyphs(run,all,&glyphs);CTRunGetPositions(run,all,&positions);CTRunGetAdvances(run,all,&advances);CTRunGetStringIndices(run,all,&starts)
            for i in 0..<n {
                let start=covered+i,p=CGPoint(x:baseline.x+positions[i].x,y:baseline.y+positions[i].y),a=advances[i]
                guard starts[i]==start,glyphs[i] != 0,[p.x,p.y,a.width,a.height].allSatisfy(\.isFinite),a.width>=0,a.height==0 else {throw refuse()}
                var placement=CGAffineTransform(translationX:p.x,y:p.y)
                let path=CTFontCreatePathForGlyph(trusted,glyphs[i],&placement)
                if let path,!path.isEmpty {
                    guard inset.contains(path.boundingBoxOfPath) else {throw refuse()}
                    // The same existing final control-point/projection guard
                    // is also required before serialization. No late reference
                    // retry can select a different layout from candidate paint.
                    guard let px=Double(String(format:"%.7g",locale:Locale(identifier:"en_US_POSIX"),Double(p.x))),
                          let py=Double(String(format:"%.7g",locale:Locale(identifier:"en_US_POSIX"),Double(p.y))) else {throw refuse()}
                    let dx=px-p.x,dy=py-p.y;var contained=true
                    path.applyWithBlock { pointer in
                        let e=pointer.pointee,count:Int
                        switch e.type {case .moveToPoint,.addLineToPoint:count=1;case .addQuadCurveToPoint:count=2;case .addCurveToPoint:count=3;case .closeSubpath:count=0;@unknown default:contained=false;return}
                        for j in 0..<count {let q=e.points[j];if !inset.contains(q) || !inset.contains(CGPoint(x:q.x+dx,y:q.y+dy)){contained=false}}
                    }
                    guard contained else {throw refuse()};visible+=1
                } else {guard units[start]==32,a.width>0 else {throw refuse()}}
                result.append(.init(glyph:glyphs[i],code:codes[codes.startIndex+start],start:start,end:start+1,position:p,advance:a,outline:path))
            }
            covered+=r.length
        }
        }
        guard covered==units.count,visible>0,result.count==units.count else {throw refuse()}
        var tables=[Data](),total=0
        for tag in ["head","hhea","maxp","cmap","glyf","hmtx","loca","cvt ","fpgm","prep","name","post","Zapf"] {
            try safePoint();let value=tag.utf8.reduce(UInt32(0)){($0<<8)|UInt32($1)}
            guard let data=CTFontCopyTable(trusted,CTFontTableTag(value),[]) as Data?,data.count<=1_048_576 else {throw refuse()}
            total+=data.count;guard total<=WorkerTransportCodec.maximumStageBytes else {throw OperationError(code:.resourceLimit)};tables.append(data)
        }
        return .init(font:trusted,size:size,glyphs:result,tables:tables,text:text,bounds:bounds,mode:mode,lines:lineRecords)
    }

    static func practicalSingleLineAppearance(_ bytes:Data,page:Int,index:Int,id:UUID,bounds:CGRect,text:String,author:String,mode:PracticalTextMode = .signature,
                                              formsPlacement:FormsSignaturePlacement? = nil,
                                              safePoint:@escaping ()throws->Void)throws {
        trace(.singleLineStoredEntered)
        let logicalBounds=formsPlacement?.logicalBounds ?? bounds
        let plan=try practicalTypedPlan(text:text,bounds:logicalBounds,mode:mode,safePoint:safePoint)
        let m=plan.metadata(author:author,formsRotation:formsPlacement?.rotation) // fresh font/request; never producer's plan
        let s=try T035PDFSyntax(bytes,safePoint:safePoint),pages=try s.pageReferences()
        guard pages.indices.contains(page) else {throw loss()}
        let items=try s.annotations(page:pages[page]);guard items.indices.contains(index) else {throw loss()}
        let a=try s.dictionary(items[index]);func k(_ n:String)->Data{Data(n.utf8)}
        let ascii=text.data(using:.ascii,allowLossyConversion:false)
        var contents=Data([0xfe,0xff]);for u in text.utf16 {contents.append(UInt8(u>>8));contents.append(UInt8(u&255))}
        let keys = mode == .signature ? ["NM","BS","AP","Q","Contents","DA","Rect","T","Subtype","F","P"]:
            ["NM","BS","AP","C","Contents","DA","Rect","T","Subtype","F","P"]
        guard Set(a.keys)==Set(keys.map(k)),
              a[k("Subtype")] == .name(k("FreeText")),a[k("NM")] == .string(k(id.uuidString)),a[k("P")] == .reference(pages[page]),
              a[k("F")] == .number("4"),
              a[k("Contents")] == .string(ascii ?? contents),a[k("T")] == .string(k(author)),
              a[k("DA")] == .string(k("/Helvetica \(Int(plan.size)) Tf 0 g")) else {throw loss()}
        if mode == .signature {
            guard a[k("Q")] == .number("0"),a[k("BS")] == .dictionary([k("W"):.number("0")]) else {throw loss()}
        } else {
            guard a[k("BS")] == .dictionary([:]),a[k("C")] == .array([.number("1")]) else {throw loss()}
        }
        var cancelled:(any Error)?
        let checkpoint:()->Bool={do {try safePoint();return true}catch {cancelled=error;return false}}
        do {try LDUPdfNativeStage.verifyPracticalReview(bytes,page:page,annotationIndex:index,annotationID:id.uuidString,metadata:m,safePoint:checkpoint)}
        catch {if let cancelled {throw cancelled};throw failure(error)}
        trace(.singleLineStoredPassed)
        let inset=logicalBounds.insetBy(dx:2,dy:2)
        for g in plan.glyphs {
            try safePoint()
            guard let px=Double(String(format:"%.7g",locale:Locale(identifier:"en_US_POSIX"),Double(g.position.x))),
                  let py=Double(String(format:"%.7g",locale:Locale(identifier:"en_US_POSIX"),Double(g.position.y))) else {throw loss()}
            let dx=px-g.position.x,dy=py-g.position.y;var inside=true
            g.outline?.applyWithBlock { p in
                let e=p.pointee,n:Int
                switch e.type {case .moveToPoint,.addLineToPoint:n=1;case .addQuadCurveToPoint:n=2;case .addCurveToPoint:n=3;case .closeSubpath:n=0;@unknown default:inside=false;return}
                for i in 0..<n {let q=e.points[i];if !inset.contains(q) || !inset.contains(CGPoint(x:q.x+dx,y:q.y+dy)){inside=false}}
            }
            guard inside else {throw loss()}
        }
        trace(.singleLineReferencePassed)
        if mode == .textBox {
            let projection=try plan.textBoxNativeProjection(safePoint:safePoint)
            if projection.omittedSpaceIndices.isEmpty {
                try visibleText(bytes,page:page,index:index,expected:text,safePoint:safePoint)
            } else {
                // Full stored request + all-glyph/font/AP/position proof above
                // returned first. Only this textbox consumer expectation is
                // projected; neither source/candidate nor actual text changes.
                trace(.textBoxNativeProjectionEntered)
                try visibleText(bytes,page:page,index:index,expected:projection.expectedString,safePoint:safePoint)
                trace(.textBoxNativeProjectionPassed)
            }
        } else {try visibleText(bytes,page:page,index:index,expected:text,safePoint:safePoint)}
        trace(.singleLineNativeAchromaticPassed)
        let black=PDFColorValue(red:0,green:0,blue:0,alpha:1)
        let reference=try literalPixels(bounds:bounds,color:black,width:1,opacity:1) { context in
            if let formsPlacement {
                context.translateBy(x:bounds.minX,y:bounds.minY)
                context.concatenate(formsPlacement.localTransform)
                context.translateBy(x:-logicalBounds.minX,y:-logicalBounds.minY)
            }
            if mode == .textBox {context.setFillColor(CGColor(srgbRed:1,green:1,blue:1,alpha:1));context.fill(bounds)}
            context.setFillColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1));context.setAlpha(1);context.setBlendMode(.normal)
            context.setShadow(offset:.zero,blur:0,color:nil);context.setCharacterSpacing(0)
            context.setTextDrawingMode(.fill);context.textMatrix = .identity
            for g in plan.glyphs {context.textPosition = .zero;var glyph=g.glyph,p=g.position;CTFontDrawGlyphs(plan.font,&glyph,&p,1,context)}
            if mode == .textBox {context.setStrokeColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1));context.setLineWidth(1);context.stroke(bounds.insetBy(dx:0.5,dy:0.5))}
        }
        let actual=try savedPixels(bytes,page:page,id:id,safePoint:safePoint)
        trace(.singleLineLiteralEntered)
        try match(actual,reference,color:black,opacity:1,safePoint:safePoint)
        trace(.singleLineLiteralPassed)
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
        guard a[k("Q")] != nil else {trace(.singleLineMissingQFailure);throw loss()}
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
        do {
            try pin(fontBytes,canary ? 7284:6488,canary ? "e4fb53056ebe3bd360b121785c477b186fc23b497c07b0adb3660d746b04e74e":"d732c70c6f2022facf2fd2bf02478f136566a4349bbbeb5dfb78899d2ddd99a7")
        } catch {trace(.singleLineFontPayloadFailure);throw error}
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
    static func singleLineAppearance(_ bytes:Data,page:Int,index:Int,id:UUID,bounds:CGRect,text:String,fontName:String,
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
        let literal=try singleLineGlyphRaster(bounds:bounds,request:reference,safePoint:safePoint)
        let actual=try savedPixels(bytes,page:page,id:id,safePoint:safePoint)
        trace(.singleLineLiteralEntered)
        try match(actual,literal,color:black,opacity:1,safePoint:safePoint)
    }
    /// The sole finite raster policy. Geometry remains the exact canonical
    /// CGPath/metric/backing/order witness; only its raster primitive changes.
    /// No candidate, producer plan, subset font or actual pixel enters here.
    private static func singleLineGlyphRaster(bounds:CGRect,request:ProposedTypedSingleLineReference,
                                              safePoint:()throws->Void)throws->Data {
        guard bounds == CGRect(x:40,y:150,width:200,height:70) else {throw loss()}
        try requireSingleLineReference(request)
        let font=CTFontCreateWithName("Helvetica" as CFString,66,nil)
        guard CTFontCopyPostScriptName(font) as String == "Helvetica",CTFontGetSize(font)==66,
              CTFontGetMatrix(font) == .identity else {throw loss()}
        // Repeat the diagnostic's fresh-font path/metric receipt before any
        // bitmap drawing. Advances/positions remain independently reconstructed
        // request values, not a claim of a second independent shaping engine.
        let freshGlyphs=try request.glyphs.map { g -> ProposedTypedGlyph in
            try safePoint()
            var placement=CGAffineTransform(translationX:request.baseline.x+g.position.x,y:request.baseline.y+g.position.y)
            let local=CTFontCreatePathForGlyph(font,g.trustedFontGlyph,nil)
            let path:CGPath?
            if let local,!local.isEmpty {
                guard let placed=local.copy(using:&placement) else {throw loss()};path=placed
            } else {path=nil}
            return .init(backingIndex:g.backingIndex,trustedFontGlyph:g.trustedFontGlyph,position:g.position,
                advance:g.advance,outline:path.flatMap{$0.isEmpty ? nil:$0})
        }
        try requireSingleLineReference(.init(requestedUTF16:request.requestedUTF16,baseline:request.baseline,width:request.width,
            ascent:CTFontGetAscent(font),descent:CTFontGetDescent(font),leading:CTFontGetLeading(font),glyphs:freshGlyphs))
        let ids=request.glyphs.map(\.trustedFontGlyph)
        let positions=request.glyphs.map{CGPoint(x:request.baseline.x+$0.position.x,y:request.baseline.y+$0.position.y)}
        guard !ids.isEmpty,ids.count==positions.count else {throw loss()}
        try safePoint();trace(.singleLineExpectedDrawingEntered)
        return try literalPixels(bounds:bounds,color:.init(red:0,green:0,blue:0,alpha:1),width:1,opacity:1){context in
            context.setFillColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1))
            context.textMatrix = .identity;context.textPosition = .zero;context.setTextDrawingMode(.fill)
            ids.withUnsafeBufferPointer { glyphBuffer in
                positions.withUnsafeBufferPointer { pointBuffer in
                    CTFontDrawGlyphs(font,glyphBuffer.baseAddress!,pointBuffer.baseAddress!,ids.count,context)
                }
            }
        }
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
    /// Wrong request witnesses must refuse in the same production helper
    /// before expected drawing. This seam supplies no alternate policy.
    static func singleLineGlyphRasterForQualification(_ request:ProposedTypedSingleLineReference)throws->Data {
        try singleLineGlyphRaster(bounds:CGRect(x:40,y:150,width:200,height:70),request:request,safePoint:{})
    }

    /// EXECUTION_ONLY / RUNTIME_RASTER_COMPARISON / UNQUALIFIED_OUTPUT.
    /// Two bounded primitives, one actual saved carrier; never returns a product
    /// or changes admission. All native objects die on the existing native lane.
    static func singleLineRasterDiagnosticForQualification(_ bytes:Data,page:Int,id:UUID,text:String,
                                                           safePoint:@escaping @Sendable ()throws->Void)throws {
        dispatchPrecondition(condition:.onQueue(NativeExecutionLane.queue))
        let bounds=CGRect(x:40,y:150,width:200,height:70),before=bytes
        let canary=Array(text.utf16)==[65,100,97,32,101,769]
        let profile=canary ? "pinned-decomposed":"Ada",prefix="T042-raster-"+profile
        var reach=["preparation=ENTERED","CGPath=UNREACHED","CTFontDrawGlyphs=UNREACHED",
            "CGPDFContext=OMITTED: independent PDF coordinate/lifetime control is not established by the bitmap helpers; no new PDF producer added"]
        defer {recordTextMetrics(reach,name:prefix+"-reach-UNQUALIFIED_OUTPUT")}
        try requireSingleLineSaved(bytes,page:page,index:0,id:id,bounds:bounds,text:text,safePoint:safePoint)
        let request=try proposedTypedSingleLineReference(text:text,fontName:"Helvetica",fontSize:66,bounds:bounds,safePoint:safePoint)
        try requireSingleLineReference(request)
        reach.append("storedAndCanonicalRequest=PASSED nativeTextAchromatic=ENTERED")
        if canary {try singleLineCanaryText(bytes,page:page,index:0,safePoint:safePoint)}
        else {try visibleText(bytes,page:page,index:0,expected:text,safePoint:safePoint)}
        // Reuse exactly this actual for BOTH comparisons. Its expected inputs
        // below are solely request-derived, never AP/font/transform/pixel data.
        reach.append("nativeTextAchromatic=RETURNED savedCarrier=ENTERED")
        let actual=try savedPixels(bytes,page:page,id:id,safePoint:safePoint)
        reach.append("preparation=RETURNED actualSavedRGBA_SHA256=\(rasterDiagnosticHash(actual)) finalPDF_SHA256=\(rasterDiagnosticHash(bytes))")
        let black=PDFColorValue(red:0,green:0,blue:0,alpha:1)
        let intentConfiguration=["canonicalRequestReceipt=PASSED SHA256=\(canary ? "679c3e307a3afb0e3b9962c8fd4d1f61f4a3dfd341b8233ce11f344ef0da3db5":"826331eaa061b359477583f07e7ddc28db849c3d532bfc81e469b4d88049f287")",
            "requestedUTF16=\(request.requestedUTF16) font=Helvetica66 baseline=\(request.baseline) width=\(request.width) ascent=\(request.ascent) descent=\(request.descent) leading=\(request.leading)",
            "trustedFontLocalGlyphs=\(request.glyphs.map(\.trustedFontGlyph)) backingIndices=\(request.glyphs.map(\.backingIndex)) relativeRequestPositions=\(request.glyphs.map(\.position)) advances=\(request.glyphs.map(\.advance)) wholeGlyphContainment=canonicalRequestInset2"]
        var configuration=intentConfiguration+["primitive=CGPath.fillPath existing literalPixels unchanged fill=explicit sRGB black alpha1"]
        let baseline=try literalPixels(bounds:bounds,color:black,width:1,opacity:1){context in
            configuration += rasterDiagnosticConfiguration(context)
            context.setFillColor(CGColor(srgbRed:0,green:0,blue:0,alpha:1))
            for g in request.glyphs {if let outline=g.outline {context.addPath(outline);context.fillPath()}}
        }
        let baselineResult=try rasterDiagnosticCompare(actual,baseline,name:prefix+"-CGPath",bounds:bounds,
            configuration:configuration,safePoint:safePoint)
        reach.append("CGPath=EXECUTED matched=\(baselineResult.matched) detector=\(baselineResult.detector?.rawValue ?? "none")")
        // Historical buffers, independently hashed from retained MASTER
        // master-single-line36-{Ada,canary}-red-attachments (not pixel tuning).
        let retainedReference=canary ? "0ac0d8ff1471759a2903a71526097ed934a45137ca7c88f43366fad56d34e34a":"c37a0ba4781537cf25b547ec61b1e15a568361c7419d1aed81a9d84106694113"
        let retainedActual=canary ? "19ae5011f8215241beb5ff6b371aa3451827cb6f9e8fc4b8d08bd59619fb1c78":"156fe1d16ab23e3ed4a1b0518c17447e86ba608b8e409a80cdfa7333f2cc571c"
        reach.append("retainedReferenceSHA256=\(retainedReference) retainedActualSHA256=\(retainedActual) referenceExact=\(rasterDiagnosticHash(baseline)==retainedReference) actualExact=\(rasterDiagnosticHash(actual)==retainedActual)")
        guard rasterDiagnosticHash(baseline)==retainedReference,rasterDiagnosticHash(actual)==retainedActual,
              !baselineResult.matched,baselineResult.detector == .maskColorFailure else {throw loss()}

        configuration=intentConfiguration+["primitive=public CTFontDrawGlyphs fresh requested Helvetica66 identity font matrix canonical metric/path receipt PASSED",
            "bitmap=unchanged literalPixels 256x256 sRGB 8bpc row1024 premultipliedLast white background request CTM; same private helper as production",
            "textMatrix=identity textPosition=zero drawingMode=fill fill=explicit sRGB black alpha1; no candidate placement or rounding"]
        let glyphRaster=try singleLineGlyphRaster(bounds:bounds,request:request,safePoint:safePoint)
        let glyphResult=try rasterDiagnosticCompare(actual,glyphRaster,name:prefix+"-CTFontDrawGlyphs",bounds:bounds,
            configuration:configuration,safePoint:safePoint)
        reach.append("CTFontDrawGlyphs=EXECUTED matched=\(glyphResult.matched) detector=\(glyphResult.detector?.rawValue ?? "none") productQualification=NONE")
        guard glyphResult.matched,glyphResult.detector == nil else {throw loss()}
        try requireSingleLineSaved(bytes,page:page,index:0,id:id,bounds:bounds,text:text,safePoint:safePoint)
        guard bytes==before else {throw loss()}
        reach.append("finalPDFExactBeforeAfter=true storedMetadataLexicalAPResourcesRechecked=true comparisonsExecuted=2 status=EXECUTION_ONLY RUNTIME_RASTER_COMPARISON UNQUALIFIED_OUTPUT")
        try safePoint()
    }
    private static func rasterDiagnosticHash(_ data:Data)->String {
        SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()
    }
    private static func rasterDiagnosticConfiguration(_ context:CGContext)->[String] {
        ["bitmap width=\(context.width) height=\(context.height) bitsPerComponent=\(context.bitsPerComponent) bitsPerPixel=\(context.bitsPerPixel) rowStride=\(context.bytesPerRow) bitmapInfo=\(context.bitmapInfo.rawValue) alphaInfo=\(context.alphaInfo.rawValue) colorSpace=explicit kCGColorSpaceSRGB",
         "CTM=\(context.ctm) textMatrix=\(context.textMatrix) textPosition=\(context.textPosition) interpolationQuality=\(context.interpolationQuality.rawValue)",
         "antialias/fontAntialias/fontSmoothing/subpixelPosition/subpixelQuantization=UNMODIFIED_CONTEXT_DEFAULTS; no public getter values claimed; no OS global changes",
         "blend/alpha/shadow/characterSpacing=UNMODIFIED_CONTEXT_DEFAULTS; background=opaque white; buffer bytes unchanged/no row flip"]
    }
    private static func rasterDiagnosticCompare(_ actual:Data,_ reference:Data,name:String,bounds:CGRect,
                                                configuration:[String],safePoint:@Sendable ()throws->Void)throws->(matched:Bool,detector:Trace?) {
        guard actual.count==256*256*4,reference.count==actual.count else {throw loss()}
        var report=["status=EXECUTION_ONLY RUNTIME_RASTER_COMPARISON UNQUALIFIED_OUTPUT profile=\(name)",
            "actualSourceRoot=/Volumes/WDBlack4TB/Code/.worktrees/LDUPdf-master-native actualSource=savedPixels(final imported annotation carrier) expectedSource=independent request only",
            "actualSHA256=\(rasterDiagnosticHash(actual)) referenceSHA256=\(rasterDiagnosticHash(reference))",
            rectMetrics("requestBounds",bounds),
            "pointToDevice x=(point.x-request.minX)*256/request.width y=(point.y-request.minY)*256/request.height; zero-origin device rectangle [0,256]^2; buffer index=(row*256+column)*4; existing unflipped row order; no image/UI-origin conversion",
            "actual configuration: unchanged pixels(carrier) 256x256 sRGB 8bpc row1024 premultipliedLast bitmapInfo=\(CGImageAlphaInfo.premultipliedLast.rawValue) white background scale by carrier mediaBox then translate -mediaBox.origin drawPDFPage; drawing flags untouched defaults; no private state inferred",
            "matcher=UNCHANGED match radius2 channel32 strength.75 proximity8; pass means only this finite comparison"]
        report += configuration
        report += rasterDiagnosticStatistics(actual,label:"actual") + rasterDiagnosticStatistics(reference,label:"reference")
        var caught:(any Error)?,gates=[Trace]()
        // Activity scopes attribute even the unchanged matcher's automatic
        // first-failure RGBA/metadata attachments to this exact mode/profile.
        XCTContext.runActivity(named:name+"-RUNTIME_RASTER_COMPARISON") { activity in
            for (label,data) in [("actual",actual),("reference",reference)] {
                let a=XCTAttachment(data:data,uniformTypeIdentifier:"public.data")
                a.name=name+"-"+label+"-rgba-sha256-"+rasterDiagnosticHash(data);a.lifetime = .keepAlways;activity.add(a)
            }
            gates=recordedTracesForQualification {
                do {try match(actual,reference,color:.init(red:0,green:0,blue:0,alpha:1),opacity:1,safePoint:safePoint)}
                catch {caught=error}
            }
        }
        let detector=gates.last
        report.append("comparison=\(caught == nil ? "MATCHED":"REJECTED") maskGate=\(detector?.rawValue ?? "none") gates=\(gates.map(\.rawValue).joined(separator:",")) errorCode=\((caught as? OperationError).map{String(describing:$0.code)} ?? (caught == nil ? "none":"non-operation-error"))")
        if caught == nil || detector == .maskColorFailure || detector == .maskGeometryFailure || detector == .maskBlankFailure {
            report.append("firstFailureNumericReplay=OBSERVATIONAL only; unchanged matcher gate and its attributed first-failure attachment are authoritative")
            report += rasterDiagnosticFirstFailure(actual,reference,bounds:bounds)
        } else {report.append("firstFailure=UNREACHED matcher did not report a mask detector")}
        recordTextMetrics(report,name:name+"-receipt-UNQUALIFIED_OUTPUT")
        if let caught {
            guard (caught as? OperationError)?.code == .fidelityRequiresReview,
                  detector == .maskColorFailure || detector == .maskGeometryFailure || detector == .maskBlankFailure else {throw caught}
        } else {guard gates.isEmpty else {throw loss()}}
        return (caught == nil,detector)
    }
    /// Observational histogram/bounds only; never supplies mask admission.
    private static func rasterDiagnosticStatistics(_ data:Data,label:String)->[String] {
        let bytes=[UInt8](data)
        func contrast(_ p:Int)->Int {255-Int(min(bytes[p*4],min(bytes[p*4+1],bytes[p*4+2])))}
        var counts=[Int](repeating:0,count:3),boxes=[CGRect?](repeating:nil,count:3)
        var intensity=[Int](repeating:0,count:256),edgeIntensity=intensity,alpha=intensity,edges=0
        for row in 0..<256 {for column in 0..<256 {
            let p=row*256+column,c=contrast(p);intensity[255-c]+=1;alpha[Int(bytes[p*4+3])]+=1
            if c<8 {continue}
            let categories=[0,c>=192 ? 1:2]
            for kind in categories {
                counts[kind]+=1
                let pixel=CGRect(x:CGFloat(column),y:CGFloat(row),width:1,height:1)
                boxes[kind]=boxes[kind].map{$0.union(pixel)} ?? pixel
            }
            let neighbors=[(column-1,row),(column+1,row),(column,row-1),(column,row+1)]
            if neighbors.contains(where:{x,y in x<0 || x>=256 || y<0 || y>=256 || contrast(y*256+x)<8}) {
                edges+=1;edgeIntensity[255-c]+=1
            }
        }}
        return ["\(label).coverage(anyContrastGE8,strongContrastGE191.25,weak8to191.25)=\(counts) boundsPixelHalfOpen=\(boxes.map{String(describing:$0)})",
            "\(label).edge4ForegroundToBackgroundOrBufferBoundary=\(edges) intensityDefinition=minRGB alphaSeparate=true",
            "\(label).intensityHistogram0through255=\(intensity)","\(label).edgeIntensityHistogram0through255=\(edgeIntensity)",
            "\(label).alphaHistogram0through255=\(alpha)"]
    }
    /// Replay the first predicate for numeric attribution only. The unchanged
    /// match above is the sole comparison decision; no replacement matcher.
    private static func rasterDiagnosticFirstFailure(_ actual:Data,_ reference:Data,bounds:CGRect)->[String] {
        let a=[UInt8](actual),b=[UInt8](reference)
        func contrast(_ d:[UInt8],_ i:Int)->Int {255-Int(min(d[i],min(d[i+1],d[i+2])))}
        for forward in [true,false] {
            let source=forward ? a:b,target=forward ? b:a
            var ink=0
            for row in 0..<256 {for column in 0..<256 {
                let i=(row*256+column)*4,c=contrast(source,i);if c<8 {continue};ink+=1
                var near=false,minimum=256,best=(x:-1,y:-1),eligible=0,eligibleMinimum=256
                for r in max(0,row-2)...min(255,row+2) {for s in max(0,column-2)...min(255,column+2) {
                    let j=(r*256+s)*4
                    let distance=max(abs(Int(source[i])-Int(target[j])),max(abs(Int(source[i+1])-Int(target[j+1])),abs(Int(source[i+2])-Int(target[j+2]))))
                    if distance<minimum {minimum=distance;best=(s,r)}
                    if contrast(target,j)>=8 {near=true;eligible+=1;eligibleMinimum=min(eligibleMinimum,distance)}
                }}
                if !near || (Double(c)>=191.25 && minimum>32) {
                    let j=(best.y*256+best.x)*4
                    let point=CGPoint(x:bounds.minX+CGFloat(column)*bounds.width/256,y:bounds.minY+CGFloat(row)*bounds.height/256)
                    return ["firstFailure.direction=\(forward ? "actual-to-reference":"reference-to-actual") maskGate=\(near ? "maskColorFailure":"maskGeometryFailure") bufferX=\(column) bufferY=\(row) requestPointAtDeviceInteger=\(point) sourceContrast=\(c)",
                        "firstFailure.sourceRGBA=\(Array(source[i..<i+4])) targetSameCoordinateRGBA=\(Array(target[i..<i+4])) nearestTargetX=\(best.x) nearestTargetY=\(best.y) nearestTargetRGBA=\(Array(target[j..<j+4])) perChannelAbsRGB=\((0..<3).map{abs(Int(source[i+$0])-Int(target[j+$0]))}) maxChannelDistance=\(minimum) eligibleCount=\(eligible) minimumEligibleDistance=\(eligibleMinimum)"]
                }
            }}
            if ink==0 {return ["firstFailure.direction=\(forward ? "actual-to-reference":"reference-to-actual") maskGate=maskBlankFailure point=none"]}
        }
        return ["firstFailure=none"]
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

// T043-only independent read/compare path. It never writes or normalizes PDF
// objects and does not change the accepted T035/T041/T042 proof paths above.
extension ReviewStageVerifier {
    static func verifyCommentMutation(source: Data, candidate: Data, selected: [T035PDFReference: Int],
                                      visible: Bool?, safePoint: @escaping () throws -> Void) throws {
        try CommentMutationProof.verify(source: source, candidate: candidate, selected: selected, visible: visible, safePoint: safePoint)
    }
}

private nonisolated enum CommentMutationProof {
    static func verify(source: Data, candidate: Data, selected: [T035PDFReference: Int],
                       visible: Bool?, safePoint: @escaping () throws -> Void) throws {
        let before = try T035PDFSyntax(source, safePoint: safePoint)
        do {
            let after = try T035PDFSyntax(candidate, safePoint: safePoint)
            guard let p = CGDataProvider(data: source as CFData), let old = CGPDFDocument(p),
                  let q = CGDataProvider(data: candidate as CFData), let new = CGPDFDocument(q) else { throw loss() }
            try Comparison(before: before, after: after, original: old, candidate: new,
                selected: selected, visible: visible, safePoint: safePoint).run()
        } catch let error as OperationError where error.code == .cancelled || error.code == .resourceLimit { throw error }
        catch { throw loss() }
    }

    private nonisolated struct Pair: Hashable { let before: T035PDFReference; let after: T035PDFReference }
    private nonisolated enum CGNode {
        case object(CGPDFObjectRef), dictionary(CGPDFDictionaryRef)
        func dictionary() throws -> CGPDFDictionaryRef {
            switch self {
            case .dictionary(let d): return d
            case .object(let o):
                var d: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(o, .dictionary, &d), let d else { throw CommentMutationProof.loss() }; return d
            }
        }
        func child(_ key: Data) throws -> CGNode {
            guard let key = String(data: key, encoding: .utf8), !key.contains("\0") else { throw CommentMutationProof.loss() }
            var value: CGPDFObjectRef?
            guard CGPDFDictionaryGetObject(try dictionary(), key, &value), let value else { throw CommentMutationProof.loss() }
            return .object(value)
        }
        func item(_ index: Int) throws -> CGNode {
            guard case .object(let o) = self else { throw CommentMutationProof.loss() }
            var a: CGPDFArrayRef?, item: CGPDFObjectRef?
            guard CGPDFObjectGetValue(o, .array, &a), let a,
                  index < CGPDFArrayGetCount(a), CGPDFArrayGetObject(a, index, &item), let item else { throw CommentMutationProof.loss() }
            return .object(item)
        }
        func stream() throws -> (CGPDFDictionaryRef, Data, CGPDFDataFormat) {
            guard case .object(let o) = self else { throw CommentMutationProof.loss() }
            var s: CGPDFStreamRef?
            guard CGPDFObjectGetValue(o, .stream, &s), let s else { throw CommentMutationProof.loss() }
            var format = CGPDFDataFormat.raw
            guard let data = CGPDFStreamCopyData(s, &format), CFDataGetLength(data) <= WorkerTransportCodec.maximumStageBytes else {
                throw OperationError(code: .resourceLimit)
            }
            guard let dictionary = CGPDFStreamGetDictionary(s) else { throw CommentMutationProof.loss() }
            return (dictionary, data as Data, format)
        }
    }

    private nonisolated final class Comparison {
        let before: T035PDFSyntax, after: T035PDFSyntax
        let oldCG: CGPDFDocument, newCG: CGPDFDocument
        let oldPages: [T035PDFReference], newPages: [T035PDFReference]
        let selected: [T035PDFReference: Int], visible: Bool?
        let deletionPages: Set<T035PDFReference>
        let safePoint: () throws -> Void
        var visited = Set<Pair>(), forward: [T035PDFReference: T035PDFReference] = [:], reverse: [T035PDFReference: T035PDFReference] = [:]
        var annotationArrays = Set<T035PDFReference>(), ordinaryReferences = Set<T035PDFReference>()
        var visitedNodes = 0, decodedBytes = 0

        init(before: T035PDFSyntax, after: T035PDFSyntax, original: CGPDFDocument, candidate: CGPDFDocument,
             selected: [T035PDFReference: Int], visible: Bool?, safePoint: @escaping () throws -> Void) throws {
            self.before = before; self.after = after; self.selected = selected; self.visible = visible; self.safePoint = safePoint
            guard !original.isEncrypted, !candidate.isEncrypted, !selected.isEmpty else { throw CommentMutationProof.loss() }
            oldCG = original; newCG = candidate
            oldPages = try before.pageReferences(); newPages = try after.pageReferences()
            // Independently bind the supplied selection to actual original
            // occurrences and flags before permitting any /F exemption.
            var matched = Set<T035PDFReference>()
            for page in oldPages {
                for item in try before.annotations(page: page) {
                    try safePoint()
                    guard case .reference(let ref) = item else { throw CommentMutationProof.loss() }
                    guard let expected = selected[ref] else { continue }
                    guard matched.insert(ref).inserted else { throw CommentMutationProof.loss() }
                    let dictionary = try before.dictionary(item)
                    if let flags = dictionary[CommentMutationProof.key("F")] {
                        guard let actual = before.integer(flags), (0...1023).contains(actual), actual == expected else { throw CommentMutationProof.loss() }
                    } else { guard expected == 0 else { throw CommentMutationProof.loss() } }
                }
            }
            guard matched == Set(selected.keys) else { throw CommentMutationProof.loss() }
            deletionPages = visible == nil ? Set(try oldPages.filter { page in
                try before.annotations(page: page).contains { if case .reference(let ref) = $0 { return selected[ref] != nil }; return false }
            }) : []
            guard oldPages.count == newPages.count, original.numberOfPages == oldPages.count,
                  candidate.numberOfPages == newPages.count else { throw CommentMutationProof.loss() }
        }

        func run() throws {
            guard let old = oldCG.catalog, let new = newCG.catalog else { throw CommentMutationProof.loss() }
            try compare(before.root, after.root, .dictionary(old), .dictionary(new), depth: 0)
            // Size is xref bookkeeping; Root is already proved as a complete
            // graph. All remaining trailer metadata/IDs retain exact values.
            let keys = Set(before.trailer.keys).subtracting([CommentMutationProof.key("Size"), CommentMutationProof.key("Root")])
            guard keys == Set(after.trailer.keys).subtracting([CommentMutationProof.key("Size"), CommentMutationProof.key("Root")]) else { throw CommentMutationProof.loss() }
            for name in keys {
                let left: CGNode?, right: CGNode?
                if name == CommentMutationProof.key("Info") {
                    guard let a = oldCG.info, let b = newCG.info else { throw CommentMutationProof.loss() }
                    left = .dictionary(a); right = .dictionary(b)
                } else { left = nil; right = nil }
                try compare(before.trailer[name]!, after.trailer[name]!, left, right, depth: 0)
            }
            guard try before.hasCanonicalUnpairedNumbers(paired: Set(forward.keys)),
                  try after.hasCanonicalUnpairedNumbers(paired: Set(reverse.keys)) else { throw CommentMutationProof.loss() }
            try safePoint()
        }

        func compare(_ a: T035PDFValue, _ b: T035PDFValue, _ x: CGNode?, _ y: CGNode?,
                     depth: Int, flags: Int? = nil, selectedPage: Bool = false, annotationArray: Bool = false) throws {
            try safePoint(); visitedNodes += 1
            guard depth <= 96, visitedNodes <= T035PDFSyntax.maximumNodes else { throw OperationError(code: .resourceLimit) }
            switch (a, b) {
            case (.number(let p), .number(let q)):
                guard p == q else { throw CommentMutationProof.loss() }
            case (.reference(let p), .reference(let q)):
                // An Annots array aliased into another retained role cannot
                // acquire a deletion exemption through traversal order.
                if annotationArray {
                    guard !ordinaryReferences.contains(p) else { throw CommentMutationProof.loss() }
                    annotationArrays.insert(p)
                } else {
                    guard !annotationArrays.contains(p) else { throw CommentMutationProof.loss() }
                    ordinaryReferences.insert(p)
                }
                guard forward[p] == nil || forward[p] == q, reverse[q] == nil || reverse[q] == p else { throw CommentMutationProof.loss() }
                forward[p] = q; reverse[q] = p
                guard visited.insert(Pair(before: p, after: q)).inserted else { return }
                if visible == nil, selected[p] != nil { throw CommentMutationProof.loss() }
                let pageIndex = oldPages.firstIndex(of: p)
                if let pageIndex { guard q == newPages[pageIndex] else { throw CommentMutationProof.loss() } }
                try compare(before.object(p), after.object(q), x, y, depth: depth + 1,
                    flags: selected[p], selectedPage: deletionPages.contains(p), annotationArray: annotationArray)
            case (.dictionary(let p), .dictionary(let q)):
                var removed = Set<Data>()
                if let flags, let visible {
                    let expected = visible ? flags & ~(2 | 32) : flags | 2
                    if expected != flags {
                        guard q[CommentMutationProof.key("F")] == .number(String(expected)) else { throw CommentMutationProof.loss() }
                        removed.insert(CommentMutationProof.key("F"))
                    }
                }
                if selectedPage, visible == nil {
                    removed.insert(CommentMutationProof.key("Annots"))
                    let left = p[CommentMutationProof.key("Annots")], right = q[CommentMutationProof.key("Annots")]
                    if let left, let right {
                        try compare(left, right, x.map { try $0.child(CommentMutationProof.key("Annots")) },
                            y.map { try $0.child(CommentMutationProof.key("Annots")) }, depth: depth + 1, annotationArray: true)
                    } else if let left {
                        let items = try before.array(left)
                        guard !items.isEmpty, items.allSatisfy({ if case .reference(let r) = $0 { return selected[r] != nil }; return false }) else { throw CommentMutationProof.loss() }
                    } else { guard right == nil else { throw CommentMutationProof.loss() } }
                }
                try dictionaries(p, q, x, y, removing: removed, depth: depth + 1)
            case (.array(let p), .array(let q)):
                if annotationArray {
                    let kept = p.indices.filter { if case .reference(let r) = p[$0] { return selected[r] == nil }; return true }
                    guard kept.count == q.count else { throw CommentMutationProof.loss() }
                    for (next, index) in kept.enumerated() {
                        try compare(p[index], q[next], x.map { try $0.item(index) }, y.map { try $0.item(next) }, depth: depth + 1)
                    }
                } else {
                    guard p.count == q.count else { throw CommentMutationProof.loss() }
                    for i in p.indices { try compare(p[i], q[i], x.map { try $0.item(i) }, y.map { try $0.item(i) }, depth: depth + 1) }
                }
            case (.stream(let p, let rawA), .stream(let q, let rawB)):
                // This is the FINAL retained graph, not raw SDK transport.
                // Encoded bytes and every transport dictionary value must be
                // exact in addition to the bounded independent/CG decodes.
                guard rawA == rawB else { throw CommentMutationProof.loss() }
                guard let x, let y else { throw CommentMutationProof.loss() }
                let left = try before.decodedStream(rawA, dictionary: p), right = try after.decodedStream(rawB, dictionary: q)
                decodedBytes += left.count + right.count
                guard decodedBytes <= WorkerTransportCodec.maximumStageBytes * 2 else { throw OperationError(code: .resourceLimit) }
                guard left == right else { throw CommentMutationProof.loss() }
                // The bounded independent decoder establishes the allocation
                // ceiling BEFORE the second consumer asks CG to decode.
                let old = try x.stream(), new = try y.stream()
                guard old.2 == .raw, new.2 == .raw, old.1 == left, new.1 == right else { throw CommentMutationProof.loss() }
                try dictionaries(p, q, .dictionary(old.0), .dictionary(new.0),
                    removing: [], depth: depth + 1)
            default: guard a == b else { throw CommentMutationProof.loss() }
            }
        }

        func dictionaries(_ a: [Data: T035PDFValue], _ b: [Data: T035PDFValue], _ x: CGNode?, _ y: CGNode?,
                          removing: Set<Data>, depth: Int) throws {
            let keys = Set(a.keys).subtracting(removing)
            guard keys == Set(b.keys).subtracting(removing) else { throw CommentMutationProof.loss() }
            for name in keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                try compare(a[name]!, b[name]!, x.map { try $0.child(name) }, y.map { try $0.child(name) }, depth: depth + 1)
            }
        }

    }
    private static func key(_ text: String) -> Data { Data(text.utf8) }
    private static func loss() -> OperationError { OperationError(code: .fidelityRequiresReview) }
}
