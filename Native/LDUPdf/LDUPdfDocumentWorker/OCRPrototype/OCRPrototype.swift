#if DEBUG
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Vision

/// T019 feasibility only. Invoke on the existing native lane after normal
/// preflight. No URLs, new execution lane, final publication or language claims.
nonisolated enum OCRPrototype {
    struct Runtime: Codable {
        let revision: Int
        let accurate: [String]
        let fast: [String]
        let unavailable: Bool
    }
    struct PageReport: Codable {
        let index: Int
        let status: String
        let reasons: [String]
        let lines: Int
        let minimumConfidence: Float
    }
    struct Report: Codable {
        var status = "INCOMPLETE"
        var language = "en-US"
        var revision = VNRecognizeTextRequest.currentRevision
        var runtime: [Runtime] = []
        var pages: [PageReport] = []
        var certifiedLanguages: [String] = [] // Runtime availability is never certification.
        var editedOldText: String?
        var editedNewText: String?
        var reason: String?
    }
    nonisolated struct Line {
        let text: String
        let confidence: Float
        let box: CGRect
        let bottomLeft: CGPoint
        let bottomRight: CGPoint
        let topLeft: CGPoint
    }
    nonisolated struct Raster {
        let context: CGContext
        let image: CGImage
        let pdfToPixels: CGAffineTransform
        let rect: CGRect
        let firstRowIsBottom: Bool
    }

    static func inventory() -> Report {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        var report = Report()
        report.runtime = VNRecognizeTextRequest.supportedRevisions.map { revision in
            do {
                let request = VNRecognizeTextRequest()
                request.revision = revision
                request.recognitionLevel = .accurate
                let accurate = try request.supportedRecognitionLanguages().sorted()
                request.recognitionLevel = .fast
                return Runtime(revision: revision, accurate: accurate,
                    fast: try request.supportedRecognitionLanguages().sorted(), unavailable: false)
            } catch {
                // Do not invent a supported list after a runtime resource error.
                return Runtime(revision: revision, accurate: [], fast: [], unavailable: true)
            }
        }
        report.status = report.runtime.contains { $0.revision == report.revision && !$0.unavailable } ? "AVAILABLE" : "INCOMPLETE"
        return report
    }

    static func evidence(_ report: Report) throws -> Data {
        let bytes = try JSONEncoder().encode(report)
        guard bytes.count <= 32_768 else { throw OperationError(code: .resourceLimit) }
        return bytes
    }

    static func language(for mode: String) -> String {
        if mode == "ocrUnsupported" { return "zz-ZZ" }
        return mode.hasSuffix("FR") ? "fr-FR" : mode.hasSuffix("DE") ? "de-DE" : mode.hasSuffix("ES") ? "es-ES" : "en-US"
    }

    /// The report survives an honest incomplete refusal; private bytes do not.
    static func run(_ bytes: Data, mode: String, indices: [Int], safePoint: () throws -> Void,
                    progress: (FoundationOCRProgress) -> Void,
                    didRecognize: () -> Void, record: (Data) throws -> Void) throws -> Data {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        var report = Report()
        var processed = 0, total = 0
        func emit(_ phase: FoundationOCRProgress.Phase, page: Int? = nil) {
            progress(FoundationOCRProgress(phase: phase, processedPages: processed, totalPages: total, pageIndex: page))
        }
        do {
            try safePoint()
            emit(.inventory)
            report = inventory() // Included in the same operation deadline, including cold load.
            report.language = language(for: mode)
            try safePoint()
            guard let runtime = report.runtime.first(where: { $0.revision == report.revision }),
                  !runtime.unavailable, runtime.accurate.contains(report.language) else {
                report.reason = "unsupportedLanguageOrUnavailableRevision"
                throw OperationError(code: .languageUnsupported)
            }
            guard let source = PDFDocument(data: bytes), !source.isEncrypted,
                  source.pageCount > 0, source.pageCount <= 8, !indices.isEmpty else {
                throw OperationError(code: .unsupportedContent)
            }
            guard Set(indices).count == indices.count,
                  indices.allSatisfy({ (0..<source.pageCount).contains($0) }) else {
                report.reason = "invalidSelectedRange"
                throw OperationError(code: .unsupportedContent)
            }
            total = source.pageCount; emit(.preparing)
            try admitSourceSubset(bytes)
            // This prototype has no loss-consent UI. Refuse properties that a
            // fresh CGContext document cannot faithfully carry, rather than drop them.
            let carried: Set<AnyHashable> = [PDFDocumentAttribute.creationDateAttribute,
                PDFDocumentAttribute.modificationDateAttribute, PDFDocumentAttribute.producerAttribute,
                PDFDocumentAttribute.creatorAttribute]
            guard (source.documentAttributes ?? [:]).keys.allSatisfy({ carried.contains($0) }),
                  source.outlineRoot == nil else { throw OperationError(code: .fidelityRequiresReview) }
            for index in 0..<source.pageCount {
                guard source.page(at: index)?.annotations.isEmpty == true else {
                    throw OperationError(code: .fidelityRequiresReview)
                }
            }
            if mode.hasPrefix("ocrEditSaved") {
                // A separate operation reloads the saved REAL text objects in
                // PDFium. It never edits an invisible layer or overlays old pixels.
                let before = try required(source.page(at: 0)?.string)
                let stems = ["en-US": "Amber marker", "fr-FR": "Café numéro", "de-DE": "Grüner Garten", "es-ES": "Número rápido"]
                let stem = try required(stems[report.language])
                let old = stem + " 00", new = stem + " 99"
                guard before.contains(old) else { throw OperationError(code: .verificationFailed) }
                emit(.composing, page: 0)
                let edited = try LDUPdfNativeStage.editOCRTextForQualification(bytes, old: old, replacement: new)
                emit(.verifying)
                let output = try verifyCandidate(edited, sourceCount: source.pageCount, report: &report, safePoint: safePoint)
                try safePoint()
                report.editedOldText = old; report.editedNewText = new
                report.status = "COMPLETE"
                try record(evidence(report))
                processed = total; emit(.candidateReady)
                return output
            }
            let consumerData = NSMutableData()
            var media = CGRect(x: 0, y: 0, width: 612, height: 792)
            guard let consumer = CGDataConsumer(data: consumerData as CFMutableData),
                  let pdf = CGContext(consumer: consumer, mediaBox: &media, nil) else {
                throw OperationError(code: .resourceLimit)
            }
            var closed = false
            defer { if !closed { pdf.closePDF() } }
            let editable = mode.hasPrefix("ocrEditable")
            // Producer-owned erasure geometry only. No path in the retained
            // source is selected or recolored by the native finishing step.
            var masksByPage = Array(repeating: [[NSNumber]](), count: source.pageCount)
            for index in 0..<source.pageCount {
                try safePoint()
                try autoreleasepool {
                    let page = try required(source.page(at: index))
                    let cg = try required(page.pageRef)
                    var media = page.bounds(for: .mediaBox), crop = page.bounds(for: .cropBox)
                    let info = [kCGPDFContextMediaBox as String: Data(bytes: &media, count: MemoryLayout<CGRect>.size),
                                kCGPDFContextCropBox as String: Data(bytes: &crop, count: MemoryLayout<CGRect>.size)] as CFDictionary
                    pdf.beginPDFPage(info)
                    defer { pdf.endPDFPage() }
                    let hasText = !(page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if !indices.contains(index) || hasText {
                        emit(.composing, page: index)
                        pdf.drawPDFPage(cg)
                        var ambiguous = false
                        if indices.contains(index) && hasText { ambiguous = try hasXObjects(cg) }
                        report.pages.append(PageReport(index: index,
                            status: ambiguous ? "INCOMPLETE" : !indices.contains(index) ? "UNSELECTED" : "EXISTING_TEXT",
                            reasons: ambiguous ? ["existingTextWithUnqualifiedImageCoverage"] : [], lines: 0, minimumConfidence: 1))
                        return
                    }
                    // Empty extraction alone cannot exclude an unmapped native
                    // text layer. Qualify the image-only base before retaining
                    // its resources underneath either kind of OCR text.
                    try requireImageOnlyBase(cg)
                    emit(.rasterizing, page: index)
                    let raster = try raster(cg)
                    let request = VNRecognizeTextRequest()
                    request.revision = report.revision; request.recognitionLevel = .accurate
                    request.recognitionLanguages = [report.language]
                    request.usesLanguageCorrection = true
                    request.automaticallyDetectsLanguage = false
                    request.minimumTextHeight = 0
                    // No customWords/ground truth, model download or remote fallback.
                    // Vision does not provide a trustworthy fractional amount of
                    // recognition work. Report this phase as indeterminate.
                    emit(.recognizing, page: index)
                    try safePoint()
                    do {
                        try VNImageRequestHandler(cgImage: raster.image, options: [:]).perform([request])
                    } catch {
                        report.pages.append(PageReport(index: index, status: "INCOMPLETE",
                            reasons: ["visionRequestFailed"], lines: 0, minimumConfidence: 0))
                        try safePoint() // Preserve cancellation rather than relabel it as recognition failure.
                        throw error
                    }
                    didRecognize() // Real Vision perform returned; existing probe may hold here.
                    try safePoint()
                    let observations: [VNRecognizedTextObservation] = request.results ?? []
                    guard observations.count <= 256 else { throw OperationError(code: .resourceLimit) }
                    let unsorted: [Line] = try observations.map { (observation: VNRecognizedTextObservation) -> Line in
                        let text = try required(observation.topCandidates(1).first)
                        func pixel(_ point: CGPoint) -> CGPoint {
                            CGPoint(x: point.x * raster.rect.width, y: point.y * raster.rect.height)
                        }
                        let confidence: Float = mode == "ocrLowConfidence" ? min(text.confidence, 0.01) : text.confidence
                        let width: CGFloat = raster.rect.width, height: CGFloat = raster.rect.height
                        let bounds: CGRect = observation.boundingBox
                        let box = CGRect(x: bounds.minX * width, y: bounds.minY * height,
                            width: bounds.width * width, height: bounds.height * height)
                        let bottomLeft: CGPoint = pixel(observation.bottomLeft)
                        let bottomRight: CGPoint = pixel(observation.bottomRight)
                        let topLeft: CGPoint = pixel(observation.topLeft)
                        let string: String = text.string
                        guard !string.isEmpty, string.utf8.count <= 1024,
                              confidence.isFinite, (0...1).contains(confidence),
                              [box.minX, box.minY, box.width, box.height, bottomLeft.x, bottomLeft.y,
                               bottomRight.x, bottomRight.y, topLeft.x, topLeft.y].allSatisfy(\.isFinite),
                              box.width > 0, box.height > 0,
                              raster.rect.insetBy(dx: -1, dy: -1).contains(box) else {
                            throw OperationError(code: .verificationFailed)
                        }
                        return Line(text: string, confidence: confidence, box: box,
                            bottomLeft: bottomLeft, bottomRight: bottomRight, topLeft: topLeft)
                    }
                    let lines = readingOrder(unsorted)
                    var reasons: [String] = []
                    if lines.isEmpty { reasons.append("noRecognizedText") }
                    guard lines.count <= 256, lines.allSatisfy({ $0.text.utf8.count <= 1024 }) else {
                        throw OperationError(code: .resourceLimit)
                    }
                    if lines.contains(where: { $0.confidence < 0.8 }) { reasons.append("lowConfidence") }
                    if try hasUnrecognizedInk(raster, lines: lines, safePoint: safePoint) { reasons.append("unrecognizedInk") }
                    if editable, try !supportsWhitePaper(raster, lines: lines, safePoint: safePoint) { reasons.append("nonWhitePaperRequiresReview") }
                    report.pages.append(PageReport(index: index, status: reasons.isEmpty ? "COMPLETE" : "INCOMPLETE",
                        reasons: reasons, lines: lines.count, minimumConfidence: lines.map(\.confidence).min() ?? 0))
                    guard reasons.isEmpty else { return }
                    emit(.composing, page: index)
                    if editable {
                        // Keep the full PDF base in its original user space:
                        // rasterizing only CropBox would discard retained
                        // MediaBox content when a later edit expands the crop.
                        // The image-only resource check excludes native fonts
                        // and nested text carriers. Compose real visible text;
                        // opaque erasures are inserted natively AFTER the final
                        // PDFKit write. The captured CoreGraphics/PDFKit producer
                        // encoded even device-RGB CGColors through ICC, whose
                        // fill was lost during native content regeneration.
                        pdf.drawPDFPage(cg)
                        pdf.saveGState()
                        pdf.clip(to: cg.getBoxRect(.cropBox))
                        pdf.concatenate(raster.pdfToPixels.inverted())
                        // This clip bounds replacement only; the full base
                        // above is never clipped to the recognition CropBox.
                        pdf.clip(to: raster.rect)
                        for line in lines {
                            try safePoint()
                            let mask = line.box.insetBy(dx: -4, dy: -4)
                                .applying(raster.pdfToPixels.inverted()).intersection(crop)
                            guard !mask.isNull, mask.width > 0, mask.height > 0,
                                  [mask.minX, mask.minY, mask.maxX, mask.maxY].allSatisfy(\.isFinite) else {
                                throw OperationError(code: .verificationFailed)
                            }
                            masksByPage[index].append([mask.minX, mask.minY, mask.maxX, mask.maxY]
                                .map { NSNumber(value: Double($0)) })
                        }
                        for line in lines {
                            try safePoint()
                            try draw(inkAligned(line, raster: raster, safePoint: safePoint), in: pdf, invisible: false)
                        }
                        pdf.restoreGState()
                    } else {
                        pdf.drawPDFPage(cg) // Original image stays visible.
                        pdf.saveGState()
                        pdf.concatenate(raster.pdfToPixels.inverted())
                        for line in lines {
                            try safePoint()
                            try draw(inkAligned(line, raster: raster, safePoint: safePoint), in: pdf, invisible: true)
                        }
                        pdf.restoreGState()
                    }
                }
                processed += 1
                emit(.composing)
            }
            pdf.closePDF()
            closed = true
            guard !report.pages.contains(where: { $0.status == "INCOMPLETE" }) else {
                throw OperationError(code: .fidelityRequiresReview)
            }
            // CoreGraphics has no public PDF page /Rotate output key. Set that
            // metadata through PDFKit without flattening the text/image content.
            let composed = try required(PDFDocument(data: consumerData as Data))
            for index in 0..<source.pageCount { composed.page(at: index)?.rotation = source.page(at: index)?.rotation ?? 0 }
            // These are the only admitted document attributes. A fresh CGContext
            // document otherwise silently substitutes its own dates/creator.
            composed.documentAttributes = source.documentAttributes
            let platformGenerated = try required(composed.dataRepresentation())
            try safePoint()
            // This is completion of a newly authored producer, not a rewrite
            // normalizer. The unchanged strict verifier starts AFTER this step.
            let generated: Data
            do {
                generated = masksByPage.contains(where: { !$0.isEmpty })
                    ? try LDUPdfNativeStage.finishEditableOCR(platformGenerated, masksByPage: masksByPage)
                    : platformGenerated
            } catch {
                let gate = (error as NSError).userInfo["LDUPdfOCRFinishGate"] as? String
                let allowed = ["entry", "input", "cropBox", "pageObjects", "maskInsertion", "savedObjectCount", "savedMaskColor", "savedMaskBounds"]
                report.reason = gate.flatMap { allowed.contains($0) ? "nativeOCRFinish-" + $0 : nil }
                    ?? "nativeOCRFinishFailed"
                throw error
            }
            try safePoint()
            let saved = try required(PDFDocument(data: generated))
            // Source-to-composed geometry/metadata is separate from the strict
            // generated-to-rewritten comparator. Refuse a setter that did not
            // persist the admitted property instead of silently losing it.
            let attributes = NSDictionary(dictionary: saved.documentAttributes ?? [:])
            guard saved.pageCount == source.pageCount,
                  attributes.isEqual(to: source.documentAttributes ?? [:]) else {
                report.reason = "sourceToComposedPreservationRefused"
                throw OperationError(code: .fidelityRequiresReview)
            }
            for index in 0..<source.pageCount {
                try safePoint()
                let before = try required(source.page(at: index)), after = try required(saved.page(at: index))
                guard before.rotation == after.rotation,
                      before.bounds(for: .mediaBox) == after.bounds(for: .mediaBox),
                      before.bounds(for: .cropBox) == after.bounds(for: .cropBox) else {
                    report.reason = "sourceToComposedGeometryRefused"
                    throw OperationError(code: .fidelityRequiresReview)
                }
            }
            emit(.verifying)
            let output = try verifyCandidate(generated, sourceCount: source.pageCount, report: &report, safePoint: safePoint)
            guard Int64(output.count) <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .resourceLimit) }
            try safePoint()
            report.status = "COMPLETE"
            try record(evidence(report))
            emit(.candidateReady) // The owning job must still write/fsync/close the actual stage.
            return output
        } catch {
            report.status = "INCOMPLETE"
            if report.reason == nil { report.reason = error is OperationError ? "recognitionOrFidelityRefused" : "visionOrCompositionFailed" }
            try record(evidence(report))
            emit((error as? OperationError)?.code == .cancelled ? .cancelled : .incomplete)
            throw error
        }
    }

    static func raster(_ page: CGPDFPage) throws -> Raster {
        let crop = page.getBoxRect(.cropBox)
        guard crop.minX.isFinite, crop.minY.isFinite, crop.width.isFinite, crop.height.isFinite,
              crop.width > 0, crop.height > 0, crop.width <= 1024, crop.height <= 1024 else {
            throw OperationError(code: .resourceLimit)
        }
        // Recognize in unrotated PDF user space. /Rotate is a presentation
        // property: applying it here sends sideways/upside-down glyphs to Vision.
        // The inverse below places glyphs back through the nonzero CropBox origin;
        // the output page retains the original /Rotate independently.
        guard page.rotationAngle % 90 == 0 else { throw OperationError(code: .unsupportedContent) }
        let width = Int(ceil(crop.width * 2))
        let height = Int(ceil(crop.height * 2))
        guard width > 0, height > 0, width <= 2048, height <= 2048 else { throw OperationError(code: .resourceLimit) }
        let rect = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw OperationError(code: .resourceLimit)
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(rect)
        // CGPDFPageGetDrawingTransform only scales DOWN: when a 2x target
        // bitmap is larger, it centers a 1x crop inside it. Treating that whole
        // bitmap as the crop admits outside-crop ink into recognition/removal.
        // Draw raw PDF user space at the requested 2 pixels/point explicitly;
        // /Rotate remains a presentation property on the saved page.
        let scale: CGFloat = 2
        let transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
            tx: -crop.minX * scale, ty: -crop.minY * scale)
        guard [transform.a, transform.b, transform.c, transform.d, transform.tx, transform.ty].allSatisfy(\.isFinite),
              abs(transform.a * transform.d - transform.b * transform.c) > 0 else {
            throw OperationError(code: .verificationFailed)
        }
        // The recognition bitmap is point-sampled at pixel centers. Avoid an
        // image interpolation kernel/edge coverage borrowing color from beyond
        // the selected crop. Existing ink/quality gates still inspect all real
        // in-crop samples; the retained PDF base is never resampled here.
        context.interpolationQuality = .none
        context.setShouldAntialias(false)
        context.saveGState(); context.concatenate(transform)
        // Ceil-rounded bitmap dimensions must not admit a fractional strip
        // beyond the exact selected crop into recognition or ink diagnostics.
        context.clip(to: crop)
        context.drawPDFPage(page); context.restoreGState()
        // Calibrate bitmap row orientation with the same pixel format rather
        // than assuming raw storage rows are Quartz user-space Y coordinates.
        let probe = try required(CGContext(data: nil, width: 1, height: 2, bitsPerComponent: 8,
            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        probe.setFillColor(CGColor(gray: 0, alpha: 1)); probe.fill(CGRect(x: 0, y: 0, width: 1, height: 2))
        probe.setFillColor(CGColor(gray: 1, alpha: 1)); probe.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let firstRowIsBottom = try required(probe.data).assumingMemoryBound(to: UInt8.self)[0] == 255
        // A fractional clip may leave partial coverage in its ceil-rounded last
        // cell. That cell is padding when its sample center is outside the exact
        // crop, not evidence of colored paper inside the selection. Initialize
        // only those outside-center samples to white, with calibrated row order.
        let pixels = try required(context.data).assumingMemoryBound(to: UInt8.self)
        let sampleWidth = crop.width * scale, sampleHeight = crop.height * scale
        let validWidth = min(width, max(0, Int(ceil(sampleWidth - 0.5))))
        let validHeight = min(height, max(0, Int(ceil(sampleHeight - 0.5))))
        for y in 0..<height {
            let firstOutsideX = y < validHeight ? validWidth : 0
            if firstOutsideX == width { continue }
            let row = firstRowIsBottom ? y : height - y - 1
            for x in firstOutsideX..<width {
                let offset = row * context.bytesPerRow + x * 4
                for component in 0..<4 { pixels[offset + component] = 255 }
            }
        }
        return Raster(context: context, image: try required(context.makeImage()), pdfToPixels: transform,
            rect: rect, firstRowIsBottom: firstRowIsBottom)
    }

    /// A fail-closed qualification subset, not a general PDF sanitizer. Retain
    /// the production independent inventory unchanged. Reject source properties
    /// a fresh CGContext document would omit BEFORE composing any output.
    static func admitSourceSubset(_ bytes: Data) throws {
        let provider = try required(CGDataProvider(data: bytes as CFData))
        let document = try required(CGPDFDocument(provider))
        guard (1...8).contains(document.numberOfPages) else { throw OperationError(code: .resourceLimit) }
        let catalog = try required(document.catalog)
        try allowKeys(catalog, allowed: ["Type", "Pages", "Version"])
        for index in 1...document.numberOfPages {
            let page = try required(document.page(at: index))
            var node: CGPDFDictionaryRef? = try required(page.dictionary)
            var depth = 0
            while let dictionary = node {
                guard depth < 16 else { throw OperationError(code: .unsupportedContent) }
                try allowKeys(dictionary, allowed: ["Type", "Parent", "Kids", "Count", "MediaBox", "CropBox", "Rotate", "Resources", "Contents"])
                var parent: CGPDFDictionaryRef?
                if CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent) { node = parent } else { node = nil }
                depth += 1
            }
        }
    }
    private static func allowKeys(_ dictionary: CGPDFDictionaryRef, allowed: Set<String>) throws {
        let keys = Keys()
        CGPDFDictionaryApplyFunction(dictionary, { key, _, context in
            guard let context else { return }
            Unmanaged<Keys>.fromOpaque(context).takeUnretainedValue().values.insert(String(cString: key))
        }, Unmanaged.passUnretained(keys).toOpaque())
        guard keys.values.isSubset(of: allowed) else { throw OperationError(code: .fidelityRequiresReview) }
    }
    private static func hasXObjects(_ page: CGPDFPage) throws -> Bool {
        var node: CGPDFDictionaryRef? = try required(page.dictionary)
        for _ in 0..<16 {
            guard let dictionary = node else { return false }
            var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources {
                return CGPDFDictionaryGetDictionary(resources, "XObject", &objects) && objects.map { CGPDFDictionaryGetCount($0) > 0 } == true
            }
            var parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent) { node = parent } else { return false }
        }
        throw OperationError(code: .unsupportedContent)
    }
    private static func requireImageOnlyBase(_ page: CGPDFPage) throws {
        // Reuse the existing Core Graphics resource inspection, not a content
        // parser. An image-only page cannot depend on fonts, Forms, patterns or
        // soft-mask Forms that could retain unextractable/stale native text.
        var node: CGPDFDictionaryRef? = try required(page.dictionary)
        for _ in 0..<16 {
            guard let dictionary = node else { return }
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources {
                try allowKeys(resources, allowed: ["XObject", "ColorSpace", "ProcSet", "ExtGState"])
                for category in ["XObject", "ExtGState"] {
                    var entries: CGPDFDictionaryRef?
                    guard CGPDFDictionaryGetDictionary(resources, category, &entries), let entries else { continue }
                    let keys = Keys()
                    CGPDFDictionaryApplyFunction(entries, { key, _, context in
                        guard let context else { return }
                        Unmanaged<Keys>.fromOpaque(context).takeUnretainedValue().values.insert(String(cString: key))
                    }, Unmanaged.passUnretained(keys).toOpaque())
                    guard keys.values.count <= 256 else { throw OperationError(code: .resourceLimit) }
                    for key in keys.values {
                        if category == "XObject" {
                            var stream: CGPDFStreamRef?, subtype: UnsafePointer<CChar>?
                            guard CGPDFDictionaryGetStream(entries, key, &stream), let stream,
                                  let imageDictionary = CGPDFStreamGetDictionary(stream),
                                  CGPDFDictionaryGetName(imageDictionary, "Subtype", &subtype),
                                  let subtype, String(cString: subtype) == "Image" else {
                                throw OperationError(code: .fidelityRequiresReview)
                            }
                        } else {
                            var state: CGPDFDictionaryRef?
                            guard CGPDFDictionaryGetDictionary(entries, key, &state), let state else {
                                throw OperationError(code: .fidelityRequiresReview)
                            }
                            // Ordinary image opacity/blending is retained;
                            // Font and SMask are deliberately not admitted.
                            try allowKeys(state, allowed: ["Type", "CA", "ca", "BM", "AIS", "TK", "OP", "op", "OPM", "SA", "SM"])
                        }
                    }
                }
                return
            }
            var parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent) { node = parent } else { return }
        }
        throw OperationError(code: .unsupportedContent)
    }
    private nonisolated final class Keys { var values: Set<String> = [] }

    private static func readingOrder(_ lines: [Line]) -> [Line] {
        // A pairwise |dy| tolerance is not a transitive sorting relation. First
        // form bounded rows against a fixed top anchor, then sort each row by X.
        let topDown = lines.sorted {
            if $0.box.midY != $1.box.midY { return $0.box.midY > $1.box.midY }
            return $0.box.minX < $1.box.minX
        }
        var rows: [[Line]] = []
        for line in topDown {
            if let last = rows.last, let anchor = last.first, anchor.box.midY - line.box.midY <= 8 {
                rows[rows.count - 1].append(line)
            } else { rows.append([line]) }
        }
        return rows.flatMap { row in row.sorted {
            if $0.box.minX != $1.box.minX { return $0.box.minX < $1.box.minX }
            if $0.box.midY != $1.box.midY { return $0.box.midY > $1.box.midY }
            return $0.text < $1.text
        } }
    }

    private static func hasUnrecognizedInk(_ raster: Raster, lines: [Line], safePoint: () throws -> Void) throws -> Bool {
        let context = raster.context
        let data = try required(context.data).assumingMemoryBound(to: UInt8.self)
        // Draw a coverage mask with the same CGContext geometry. Comparing
        // matching memory offsets avoids guessing the bitmap storage Y origin.
        let mask = try required(CGContext(data: nil, width: context.width, height: context.height,
            bitsPerComponent: 8, bytesPerRow: context.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        mask.setFillColor(CGColor(gray: 0, alpha: 1)); mask.fill(raster.rect)
        mask.setFillColor(CGColor(gray: 1, alpha: 1))
        for line in lines { mask.fill(line.box.insetBy(dx: -8, dy: -8)) }
        let covered = try required(mask.data).assumingMemoryBound(to: UInt8.self)
        var ink = 0, uncovered = 0
        for row in 0..<context.height {
            if row % 64 == 0 { try safePoint() }
            for x in 0..<context.width {
                let offset = row * context.bytesPerRow + x * 4
                if min(data[offset], min(data[offset + 1], data[offset + 2])) < 160 {
                    ink += 1
                    if covered[row * mask.bytesPerRow + x] < 128 { uncovered += 1 }
                }
            }
        }
        // Conservative diagnostic for this text-only white-paper subset. This
        // is not a general detector of every confidently missed word.
        return ink > 0 && Double(uncovered) / Double(ink) > 0.05
    }

    private static func supportsWhitePaper(_ raster: Raster, lines: [Line], safePoint: () throws -> Void) throws -> Bool {
        let context = raster.context
        let data = try required(context.data).assumingMemoryBound(to: UInt8.self)
        let mask = try required(CGContext(data: nil, width: context.width, height: context.height,
            bitsPerComponent: 8, bytesPerRow: context.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        mask.setFillColor(CGColor(gray: 0, alpha: 1)); mask.fill(raster.rect)
        mask.setFillColor(CGColor(gray: 1, alpha: 1))
        for line in lines { mask.fill(line.box.insetBy(dx: -8, dy: -8)) }
        let covered = try required(mask.data).assumingMemoryBound(to: UInt8.self)
        for row in 0..<context.height {
            if row % 64 == 0 { try safePoint() }
            for x in 0..<context.width {
                let offset = row * context.bytesPerRow + x * 4
                let low = min(data[offset], min(data[offset + 1], data[offset + 2]))
                let high = max(data[offset], max(data[offset + 1], data[offset + 2]))
                if Int(high) - Int(low) > 3 { return false }
                if covered[row * mask.bytesPerRow + x] == 0 && low < 250 { return false }
            }
        }
        return true
    }

    /// Reuse the COMPLETE production transition comparator on real in-memory
    /// candidate bytes. No invented source/descriptor identity or normalization.
    private static func verifyCandidate(_ bytes: Data, sourceCount: Int, report: inout Report, safePoint: () throws -> Void) throws -> Data {
        do {
            return try PDFEngine.roundTripGeneratedOCRForQualification(bytes, pageCount: sourceCount, safePoint: safePoint)
        } catch {
            report.reason = (error as? OperationError)?.code == .cancelled
                ? "cancelledDuringCandidateVerification" : "generatedCandidateTransitionRefused"
            throw error // Preserve the strict comparator's actual refusal.
        }
    }

    /// Vision's observation encloses a line; it is not a font ink box. Fitting
    /// glyph paths to its padding magnifies both visible ink and PDF selection
    /// metrics. Measure the actual dark scan pixels within the observed quad,
    /// in that quad's affine basis, without fixture text or expected dimensions.
    private static func inkAligned(_ line: Line, raster: Raster, safePoint: () throws -> Void) throws -> Line {
        let basis = CGAffineTransform(a: line.bottomRight.x - line.bottomLeft.x,
            b: line.bottomRight.y - line.bottomLeft.y, c: line.topLeft.x - line.bottomLeft.x,
            d: line.topLeft.y - line.bottomLeft.y, tx: line.bottomLeft.x, ty: line.bottomLeft.y)
        guard basis.a * basis.d - basis.b * basis.c > 0 else { throw OperationError(code: .verificationFailed) }
        let inverse = basis.inverted()
        let halfU = (abs(inverse.a) + abs(inverse.c)) / 2
        let halfV = (abs(inverse.b) + abs(inverse.d)) / 2
        let context = raster.context
        let data = try required(context.data).assumingMemoryBound(to: UInt8.self)
        let left = max(0, Int(floor(line.box.minX))), right = min(context.width, Int(ceil(line.box.maxX)))
        let bottom = max(0, Int(floor(line.box.minY))), top = min(context.height, Int(ceil(line.box.maxY)))
        guard left < right, bottom < top else { throw OperationError(code: .verificationFailed) }
        var minU = CGFloat.infinity, minV = CGFloat.infinity
        var maxU = -CGFloat.infinity, maxV = -CGFloat.infinity
        for y in bottom..<top {
            if y % 64 == 0 { try safePoint() }
            let row = raster.firstRowIsBottom ? y : context.height - y - 1
            for x in left..<right {
                let offset = row * context.bytesPerRow + x * 4
                guard min(data[offset], min(data[offset + 1], data[offset + 2])) < 160 else { continue }
                let point = CGPoint(x: CGFloat(x) + 0.5, y: CGFloat(y) + 0.5).applying(inverse)
                guard (0...1).contains(point.x), (0...1).contains(point.y) else { continue }
                minU = min(minU, max(0, point.x - halfU)); maxU = max(maxU, min(1, point.x + halfU))
                minV = min(minV, max(0, point.y - halfV)); maxV = max(maxV, min(1, point.y + halfV))
            }
        }
        guard minU.isFinite, minV.isFinite, maxU > minU, maxV > minV else {
            throw OperationError(code: .fidelityRequiresReview)
        }
        return Line(text: line.text, confidence: line.confidence, box: line.box,
            bottomLeft: CGPoint(x: minU, y: minV).applying(basis),
            bottomRight: CGPoint(x: maxU, y: minV).applying(basis),
            topLeft: CGPoint(x: minU, y: maxV).applying(basis))
    }

    private static func draw(_ line: Line, in context: CGContext, invisible: Bool) throws {
        let font = CTFontCreateWithName("Helvetica" as CFString, 32, nil)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true] as CFDictionary
        let attributed = CFAttributedStringCreate(nil, line.text as CFString, attributes)!
        let text = CTLineCreateWithAttributedString(attributed)
        let bounds = CTLineGetBoundsWithOptions(text, [.useGlyphPathBounds])
        let dx = line.bottomRight.x - line.bottomLeft.x, dy = line.bottomRight.y - line.bottomLeft.y
        let ux = line.topLeft.x - line.bottomLeft.x, uy = line.topLeft.y - line.bottomLeft.y
        guard bounds.width > 0, bounds.height > 0, dx * uy - dy * ux > 0 else {
            throw OperationError(code: .verificationFailed)
        }
        // Use both observed edges. Rotate + independent scale discards shear
        // and can displace skewed text even when its bounding rectangle overlaps.
        let placement = CGAffineTransform(a: dx / bounds.width, b: dy / bounds.width,
            c: ux / bounds.height, d: uy / bounds.height, tx: line.bottomLeft.x, ty: line.bottomLeft.y)
        context.saveGState(); defer { context.restoreGState() }
        context.concatenate(placement)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        context.textMatrix = .identity; context.textPosition = .zero
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.setTextDrawingMode(invisible ? .invisible : .fill)
        CTLineDraw(text, context)
    }

    private static func required<T>(_ value: T?) throws -> T {
        guard let value else { throw OperationError(code: .verificationFailed) }
        return value
    }
}
#endif
