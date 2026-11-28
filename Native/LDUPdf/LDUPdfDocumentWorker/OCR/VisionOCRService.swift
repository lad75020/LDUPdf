import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import Vision
#if T064_OCR_FIXTURES && canImport(LDUPdf)
@testable import LDUPdf
#endif

/// Recognition on the worker's existing serialized native lane. The caller
/// supplies the admitted revision and its manifest alongside the selected bytes.
nonisolated enum VisionOCRService {
    nonisolated struct Runtime: Codable, Sendable, Equatable {
        let platform: String
        let providerVersion: String
    }

    nonisolated struct Certification: Codable, Sendable, Equatable {
        let runtime: Runtime
        let revision: Int
        let mode: OCRMode
        let language: String
    }

    nonisolated enum Checkpoint: Sendable {
        case admission
        case page(Int)
        case beforeRaster(Int)
        case beforeVision(Int)
        case afterVision(Int)
        case evaluating(Int)
    }

    nonisolated enum Status: String, Codable, Sendable {
        case observationsReady, incomplete, cancelled
    }

    nonisolated enum PageStatus: String, Codable, Sendable {
        case recognized, nativeTextPreserved, needsReview, failed, cancelled
    }

    nonisolated enum ReviewReason: String, Codable, Sendable {
        case mixedNativeAndRaster, ambiguousPageContent, noRecognizedText, lowConfidence, uncoveredInk
    }

    nonisolated struct Line: Codable, Sendable, Equatable {
        let text: String
        let confidence: Float
        let quad: PDFQuad
    }

    nonisolated struct Page: Codable, Sendable, Equatable {
        let pageID: PageID
        let sourceOrdinal: Int
        let geometry: PageGeometry?
        let status: PageStatus
        let lines: [Line]
        let reviewReasons: [ReviewReason]
        let failure: OperationErrorCode?

        var minimumConfidence: Float? { lines.map(\.confidence).min() }
    }

    /// Observations in selected occurrence order, with no PDF artifact.
    nonisolated struct Report: Codable, Sendable, Equatable {
        let source: OperationSourceBinding
        let sourceSHA256: String
        let runtime: Runtime
        let config: OCRConfig
        let pages: [Page]
        let status: Status
    }

    private static let maxSourceBytes = 64 * 1024 * 1024
    private static let maxDocumentPages = 10_000
    private static let maxSelectedOccurrences = 32
    private static let maxRasterEdge = 4096
    private static let maxRasterPixels = 4 * 1024 * 1024
    private static let minimumConfidence: Float = 0.8

    // System Vision is shipped with macOS. The OS build identifies that
    // framework deployment, but does not attest to installed model assets.
    static var currentRuntime: Runtime {
#if arch(arm64)
        let architecture = "arm64"
#else
        let architecture = "unsupported-architecture"
#endif
#if T064_OCR_FIXTURES
        let channel = "development-fixture"
#elseif DEBUG
        let channel = "development"
#else
        let channel = "release"
#endif
        let system = ProcessInfo.processInfo.operatingSystemVersionString
        return Runtime(platform: "\(system)/\(architecture)/\(channel)", providerVersion: "Apple Vision/\(system)")
    }

    // Reviewed, source-controlled release evidence belongs here once qualified.
    // The prototype, runtime enumeration and caller payloads confer no admission.
    private static let trustedCertifications: [Certification] = []

    private static let winAnsiLanguages: Set<String> = [
        "en-US", "fr-FR", "it-IT", "de-DE", "es-ES", "pt-BR", "da-DK", "nl-NL", "no-NO", "nn-NO", "nb-NO",
        "sv-SE", "fi-FI"
    ]

    static func allowsProductLanguage(_ tag: String) -> Bool {
        winAnsiLanguages.contains(tag)
    }

    static func runtimeLanguages(revision: Int) throws -> [String] {
#if !arch(arm64)
        throw OperationError(code: .providerUnavailable)
#else
        guard VNRecognizeTextRequest.supportedRevisions.contains(revision) else {
            throw OperationError(code: .providerUnavailable)
        }
        do {
            let languages = try request(revision: revision).supportedRecognitionLanguages()
            return Set(languages.filter(allowsProductLanguage)).sorted()
        } catch {
            throw OperationError(code: .providerUnavailable)
        }
#endif
    }

    static func availableLanguages(revision: Int, mode: OCRMode) throws -> [String] {
        let runtime = currentRuntime
        return try runtimeLanguages(revision: revision).filter {
            trustedCertifications.contains(.init(runtime: runtime, revision: revision, mode: mode, language: $0))
        }
    }

    static func requireQualifiedLanguages(_ config: OCRConfig) throws {
        try requireQualifiedLanguages(config, runtime: currentRuntime, certifications: trustedCertifications)
    }

    private static func requireQualifiedLanguages(_ config: OCRConfig, runtime: Runtime,
                                                  certifications: [Certification]) throws {
        let supported = try runtimeLanguages(revision: config.recognitionRevision)
        guard config.languages.allSatisfy({ supported.contains($0) }) else {
            throw OperationError(code: .languageUnsupported)
        }
        for language in config.languages {
            let key = Certification(runtime: runtime, revision: config.recognitionRevision, mode: config.mode,
                                    language: language)
            guard certifications.contains(key) else { throw OperationError(code: .providerUnqualified) }
        }
    }

    static func recognize(
        _ bytes: Data, config: OCRConfig, source: OperationSourceBinding, manifest: PageManifest,
        pageProgress: (Int, Int) -> Void = { _, _ in },
        isCancelled: (Checkpoint) -> Bool = { _ in false }
    ) throws -> Report {
        try recognize(bytes, config: config, source: source, manifest: manifest,
                      certifications: trustedCertifications, pageProgress: pageProgress, isCancelled: isCancelled)
    }

#if T064_OCR_FIXTURES
    /// Compiled into the test harness only. The normal entry point always
    /// uses the private trusted table, including in a fixture build.
    static func recognizeDevelopmentFixture(
        _ bytes: Data, config: OCRConfig, source: OperationSourceBinding, manifest: PageManifest,
        certifications: [Certification], pageProgress: (Int, Int) -> Void = { _, _ in },
        isCancelled: (Checkpoint) -> Bool
    ) throws -> Report {
        try recognize(bytes, config: config, source: source, manifest: manifest,
                      certifications: certifications, pageProgress: pageProgress, isCancelled: isCancelled)
    }
#endif

    private static func recognize(
        _ bytes: Data, config: OCRConfig, source: OperationSourceBinding, manifest: PageManifest,
        certifications: [Certification], pageProgress: (Int, Int) -> Void,
        isCancelled: (Checkpoint) -> Bool
    ) throws -> Report {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(Int64(FoundationOperationKind.accurateOCR.workerSeconds))
        func check(_ point: Checkpoint) throws {
            if Task.isCancelled || isCancelled(point) { throw OperationError(code: .cancelled) }
            if clock.now >= deadline { throw OperationError(code: .resourceLimit) }
        }

        try check(.admission)
        guard bytes.count <= maxSourceBytes, manifest.pageIDs.count <= maxDocumentPages,
              config.selection.range.pageIDs.count <= maxSelectedOccurrences else {
            throw OperationError(code: .resourceLimit)
        }
        try config.validate()
        try config.selection.validate(primary: source, manifest: manifest)
        guard Int64(bytes.count) == config.sourceScan.byteCount else {
            throw OperationError(code: .revisionConflict)
        }
        // Pin the hashed and parsed bytes even if the caller bridged from mutable storage.
        let sourceBytes = bytes.withUnsafeBytes { Data($0) }
        let hash = SHA256.hash(data: sourceBytes).map { String(format: "%02x", $0) }.joined()
        guard hash == config.sourceScan.contentHash else { throw OperationError(code: .revisionConflict) }

        let runtime = currentRuntime
        try requireQualifiedLanguages(config, runtime: runtime, certifications: certifications)
        try check(.admission)
        guard let document = PDFDocument(data: sourceBytes),
              let provider = CGDataProvider(data: sourceBytes as CFData),
              let pdf = CGPDFDocument(provider), pdf.numberOfPages > 0 else {
            throw OperationError(code: .invalidPDF)
        }
        guard !pdf.isEncrypted, !document.isLocked, !document.isEncrypted,
              pdf.allowsCopying, document.allowsCopying else { throw OperationError(code: .permissionDenied) }
        guard pdf.numberOfPages == manifest.pageIDs.count, document.pageCount == pdf.numberOfPages else {
            throw OperationError(code: .revisionConflict)
        }

        let ordinals = Dictionary(uniqueKeysWithValues: manifest.pageIDs.enumerated().map { ($0.element, $0.offset) })
        var observations: [PageID: Page] = [:]
        var cancelled = false
        var pages: [Page] = []
        let total = config.selection.range.pageIDs.count
        pageProgress(0, total)
        for id in config.selection.range.pageIDs {
            guard let ordinal = ordinals[id] else { throw OperationError(code: .revisionConflict) }
            do {
                if cancelled { throw OperationError(code: .cancelled) }
                try check(.page(ordinal))
                if let observation = observations[id] {
                    pages.append(observation)
                    pageProgress(pages.count, total)
                    continue
                }
                let observation = try autoreleasepool {
                    try recognizePage(id, ordinal: ordinal, document: document, pdf: pdf, config: config, check: check)
                }
                try check(.evaluating(ordinal))
                observations[id] = observation
                pages.append(observation)
            } catch {
                let failure = (error as? OperationError)?.code ?? .providerUnavailable
                cancelled = failure == .cancelled
                let observation = Page(pageID: id, sourceOrdinal: ordinal, geometry: nil,
                    status: cancelled ? .cancelled : .failed, lines: [], reviewReasons: [], failure: failure)
                if !cancelled { observations[id] = observation }
                pages.append(observation)
            }
            if !cancelled { pageProgress(pages.count, total) }
        }
        let incomplete = pages.contains { $0.status == .needsReview || $0.status == .failed }
        return Report(source: source, sourceSHA256: hash, runtime: runtime, config: config, pages: pages,
                      status: cancelled ? .cancelled : (incomplete ? .incomplete : .observationsReady))
    }

    private static func recognizePage(
        _ id: PageID, ordinal: Int, document: PDFDocument, pdf: CGPDFDocument, config: OCRConfig,
        check: (Checkpoint) throws -> Void
    ) throws -> Page {
        guard let page = pdf.page(at: ordinal + 1), let native = document.page(at: ordinal) else {
            throw OperationError(code: .invalidPDF)
        }
        let crop = page.getBoxRect(.cropBox)
        let media = page.getBoxRect(.mediaBox)
        let geometry = try PageGeometry(mediaBox: rect(media), cropBox: rect(crop),
                                        rotationDegrees: Int(page.rotationAngle)).validated()
        guard media.contains(crop) else { throw OperationError(code: .unsupportedContent) }
        let content = try pageContent(page)
        let nativeText = native.string?.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil
        if nativeText || content.hasFonts || content.ambiguous {
            let reason: ReviewReason? = if nativeText && content.hasRaster {
                .mixedNativeAndRaster
            } else if content.ambiguous || !nativeText {
                .ambiguousPageContent
            } else {
                try nativePageReview(page, native: native, crop: crop) { try check(.evaluating(ordinal)) }
            }
            return Page(pageID: id, sourceOrdinal: ordinal, geometry: geometry,
                        status: reason == nil ? .nativeTextPreserved : .needsReview,
                        lines: [], reviewReasons: reason.map { [$0] } ?? [], failure: nil)
        }

        try check(.beforeRaster(ordinal))
        let bitmap = try raster(page, crop: crop, dpi: config.rasterDPI)
        let request = request(revision: config.recognitionRevision)
        request.recognitionLanguages = config.languages
        try check(.beforeVision(ordinal))
        do {
            try VNImageRequestHandler(cgImage: bitmap.image, options: [:]).perform([request])
        } catch {
            try check(.evaluating(ordinal))
            throw OperationError(code: .providerUnavailable)
        }
        try check(.afterVision(ordinal))
        let observations = request.results ?? []
        guard observations.count <= 256 else { throw OperationError(code: .resourceLimit) }

        let lines = try observations.map { try line($0, crop: crop) }
        var reasons: [ReviewReason] = []
        if lines.isEmpty {
            reasons.append(.noRecognizedText)
        } else {
            if lines.contains(where: { $0.confidence < minimumConfidence }) {
                reasons.append(.lowConfidence)
            }
            if try hasUncoveredInk(bitmap.context, boxes: observations.map(\.boundingBox),
                                   check: { try check(.evaluating(ordinal)) }) {
                reasons.append(.uncoveredInk)
            }
        }
        return Page(pageID: id, sourceOrdinal: ordinal, geometry: geometry,
                    status: reasons.isEmpty ? .recognized : .needsReview, lines: lines,
                    reviewReasons: reasons, failure: nil)
    }

    private static func request(revision: Int) -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.revision = revision
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = false
        return request
    }

    private static func rect(_ rect: CGRect) -> PDFRect {
        PDFRect(x: Double(rect.minX), y: Double(rect.minY),
                width: Double(rect.width), height: Double(rect.height))
    }

    /// A page with fonts whose text cannot be extracted, or with nested Forms
    /// or other ambiguous resources, requires review before any OCR is emitted.
    private static func pageContent(_ page: CGPDFPage) throws -> (hasRaster: Bool, hasFonts: Bool, ambiguous: Bool) {
        var node = page.dictionary
        for _ in 0..<16 {
            guard let dictionary = node else { return (false, false, true) }
            var rawResources: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(dictionary, "Resources", &rawResources) {
                var resources: CGPDFDictionaryRef?
                guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources else {
                    return (false, false, true)
                }
                return try classifyResources(resources)
            }
            var parent: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dictionary, "Parent", &parent) else { return (false, false, false) }
            node = parent
        }
        throw OperationError(code: .unsupportedContent)
    }

    private static func classifyResources(_ resources: CGPDFDictionaryRef) throws -> (Bool, Bool, Bool) {
        let names = try keys(resources)
        let hasFonts = names.contains("Font")
        var ambiguous = !names.isSubset(of: ["XObject", "Font", "ColorSpace", "ProcSet", "ExtGState"])
        if names.contains("ExtGState") {
            var states: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(resources, "ExtGState", &states), let states else {
                return (false, hasFonts, true)
            }
            for name in try keys(states) {
                var state: CGPDFDictionaryRef?
                guard CGPDFDictionaryGetDictionary(states, name, &state), let state else { return (false, hasFonts, true) }
                if try !keys(state).isSubset(of: ["Type", "CA", "ca", "BM", "AIS", "TK", "OP", "op", "OPM", "SA", "SM"]) {
                    ambiguous = true
                }
            }
        }

        var raster = false
        if names.contains("XObject") {
            var objects: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects else {
                return (false, hasFonts, true)
            }
            for name in try keys(objects) {
                var stream: CGPDFStreamRef?
                var subtype: UnsafePointer<CChar>?
                guard CGPDFDictionaryGetStream(objects, name, &stream), let stream,
                      let dictionary = CGPDFStreamGetDictionary(stream),
                      CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype,
                      String(cString: subtype) == "Image" else {
                    ambiguous = true
                    continue
                }
                raster = true
            }
        }
        return (raster, hasFonts, ambiguous)
    }

    private nonisolated final class ResourceKeys { var values: Set<String> = [] }

    private nonisolated final class NativePaint { var hasInlineImage = false; var unresolvedObject = false }

    private static func nativePageReview(_ page: CGPDFPage, native: PDFPage, crop: CGRect,
                                         check: () throws -> Void) throws -> ReviewReason? {
        guard let table = CGPDFOperatorTableCreate() else { throw OperationError(code: .resourceLimit) }
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "BI") { _, context in
            if let context { Unmanaged<NativePaint>.fromOpaque(context).takeUnretainedValue().hasInlineImage = true }
        }
        CGPDFOperatorTableSetCallback(table, "EI") { _, context in
            if let context { Unmanaged<NativePaint>.fromOpaque(context).takeUnretainedValue().hasInlineImage = true }
        }
        CGPDFOperatorTableSetCallback(table, "Do") { _, context in
            if let context { Unmanaged<NativePaint>.fromOpaque(context).takeUnretainedValue().unresolvedObject = true }
        }
        let paint = NativePaint()
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(paint).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        guard CGPDFScannerScan(scanner), !paint.unresolvedObject else { return .ambiguousPageContent }
        if paint.hasInlineImage { return .mixedNativeAndRaster }
        // Extracted text alone cannot establish that all visible content is
        // accounted for. Audit the visible ink without creating OCR duplicates.
        guard (1...4096).contains(native.numberOfCharacters),
              let selection = native.selection(for: NSRange(location: 0, length: native.numberOfCharacters)) else {
            return .ambiguousPageContent
        }
        let lines = selection.selectionsByLine()
        guard (1...256).contains(lines.count) else { return .ambiguousPageContent }
        let boxes = lines.map { line in
            let bounds = line.bounds(for: native)
            return CGRect(x: (bounds.minX - crop.minX) / crop.width,
                          y: (bounds.minY - crop.minY) / crop.height,
                          width: bounds.width / crop.width, height: bounds.height / crop.height)
        }
        let sample = try raster(page, crop: crop, dpi: 72)
        return try hasUncoveredInk(sample.context, boxes: boxes, strict: true, check: check) ? .uncoveredInk : nil
    }

    private static func keys(_ dictionary: CGPDFDictionaryRef) throws -> Set<String> {
        guard CGPDFDictionaryGetCount(dictionary) <= 256 else { throw OperationError(code: .resourceLimit) }
        let keys = ResourceKeys()
        CGPDFDictionaryApplyFunction(dictionary, { name, _, context in
            guard let context else { return }
            Unmanaged<ResourceKeys>.fromOpaque(context).takeUnretainedValue().values.insert(String(cString: name))
        }, Unmanaged.passUnretained(keys).toOpaque())
        return keys.values
    }

    private static func raster(_ page: CGPDFPage, crop: CGRect, dpi: Double) throws -> (context: CGContext, image: CGImage) {
        let scale = CGFloat(dpi / 72)
        let columns = ceil(crop.width * scale)
        let rows = ceil(crop.height * scale)
        guard columns >= 1, rows >= 1, columns <= CGFloat(maxRasterEdge), rows <= CGFloat(maxRasterEdge),
              columns * rows <= CGFloat(maxRasterPixels) else { throw OperationError(code: .resourceLimit) }

        // Fit the exact fractional CropBox across the bitmap. Raw PDF drawing
        // leaves /Rotate as presentation metadata and keeps text upright in PDF space.
        let sx = columns / crop.width
        let sy = rows / crop.height
        let tx = -crop.minX * sx
        let ty = -crop.minY * sy
        guard [sx, sy, tx, ty].allSatisfy(\.isFinite),
              let context = CGContext(data: nil, width: Int(columns), height: Int(rows),
                bitsPerComponent: 8, bytesPerRow: Int(columns) * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw OperationError(code: .resourceLimit)
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: columns, height: rows))
        context.interpolationQuality = .none
        context.setShouldAntialias(false)
        context.saveGState()
        context.concatenate(CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: tx, ty: ty))
        context.clip(to: crop)
        context.drawPDFPage(page)
        context.restoreGState()
        guard let image = context.makeImage() else { throw OperationError(code: .verificationFailed) }
        return (context, image)
    }

    private static func line(_ observation: VNRecognizedTextObservation, crop: CGRect) throws -> Line {
        guard let candidate = observation.topCandidates(1).first,
              candidate.string.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) != nil,
              candidate.confidence.isFinite, (0...1).contains(candidate.confidence) else {
            throw OperationError(code: .verificationFailed)
        }
        guard candidate.string.utf8.count <= 1024 else { throw OperationError(code: .resourceLimit) }
        let corners = [observation.bottomLeft, observation.bottomRight, observation.topRight, observation.topLeft]
        guard corners.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else {
            throw OperationError(code: .verificationFailed)
        }
        let mapped = corners.map {
            PDFPoint(x: Double(crop.minX + $0.x * crop.width), y: Double(crop.minY + $0.y * crop.height))
        }
        for index in mapped.indices {
            let a = mapped[index], b = mapped[(index + 1) % 4], c = mapped[(index + 2) % 4]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            guard cross.isFinite, cross > 0 else { throw OperationError(code: .verificationFailed) }
        }
        return Line(text: candidate.string, confidence: candidate.confidence,
                    quad: PDFQuad(lowerLeft: mapped[0], lowerRight: mapped[1],
                                  upperRight: mapped[2], upperLeft: mapped[3]))
    }

    /// Conservative dark-ink diagnostic for simple scans. Vision confidence
    /// and coverage together still do not attest to semantic completeness.
    private static func hasUncoveredInk(
        _ raster: CGContext, boxes: [CGRect], strict: Bool = false, check: () throws -> Void
    ) throws -> Bool {
        guard let mask = CGContext(data: nil, width: raster.width, height: raster.height,
                bitsPerComponent: 8, bytesPerRow: raster.bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = raster.data, let coverage = mask.data else {
            throw OperationError(code: .resourceLimit)
        }
        let width = CGFloat(raster.width), height = CGFloat(raster.height)
        mask.setFillColor(CGColor(gray: 0, alpha: 1))
        mask.fill(CGRect(x: 0, y: 0, width: width, height: height))
        mask.setFillColor(CGColor(gray: 1, alpha: 1))
        for box in boxes {
            let scaled = CGRect(x: box.minX * width, y: box.minY * height,
                                width: box.width * width, height: box.height * height)
            guard [scaled.minX, scaled.minY, scaled.maxX, scaled.maxY].allSatisfy(\.isFinite),
                  scaled.width > 0, scaled.height > 0 else { throw OperationError(code: .verificationFailed) }
            mask.fill(scaled.insetBy(dx: -4, dy: -4))
        }

        let rgb = pixels.assumingMemoryBound(to: UInt8.self)
        let covered = coverage.assumingMemoryBound(to: UInt8.self)
        var ink = 0
        var uncovered = 0
        for y in 0..<raster.height {
            if y.isMultiple(of: 64) { try check() }
            for x in 0..<raster.width {
                let offset = y * raster.bytesPerRow + x * 4
                if min(rgb[offset], rgb[offset + 1], rgb[offset + 2]) < 160 {
                    ink += 1
                    if covered[offset] < 128 { uncovered += 1 }
                }
            }
        }
        return strict ? uncovered > 0 : uncovered * 20 > ink
    }
}
