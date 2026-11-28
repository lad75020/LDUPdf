import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import LDUPdf

@Suite("T053 OCR contracts")
nonisolated struct OCRTests {
    @Test(arguments: T053OCRGroundTruth.languages, ["searchable", "editable"])
    func selectedRasterScanAdmission(language: String, mode: String) throws {
        let fixture = try T053OCRGroundTruth.scan(language)
        try T053OCRGroundTruth.inspect(fixture)
        try T053Wire.admit(T053OCRGroundTruth.command(language: language, mode: mode, scan: fixture))
        // Actual frozen OperationRequest refusal is admission RED, not recall,
        // composition, availability, selected-page conservation or edit proof.
    }

    @Test(arguments: T053OCRGroundTruth.languages)
    func exactPhraseRecallOracleIsPerCandidateNotAveraged(language: String) throws {
        let expected = try T053OCRGroundTruth.phrases(language)
        #expect(expected.count == 20 && Set(expected).count == 20)
        #expect(T053OCRGroundTruth.meetsRecall(expected, language: language))
        #expect(T053OCRGroundTruth.meetsRecall(Array(expected.prefix(19)), language: language))
        #expect(!T053OCRGroundTruth.meetsRecall(Array(expected.prefix(18)), language: language))
        #expect(!T053OCRGroundTruth.meetsRecall(Array(repeating: expected[0], count: 20), language: language))
        #expect(!T053OCRGroundTruth.meetsRecall(expected.map { $0.uppercased() }, language: language))
        #expect(!T053OCRGroundTruth.meetsRecall(expected.map { $0 + " " }, language: language))
        let other = language == "en-US" ? "fr-FR" : "en-US"
        #expect(!T053OCRGroundTruth.meetsRecall(try T053OCRGroundTruth.phrases(other), language: language))
        #expect(!T053OCRGroundTruth.meetsRecall(expected, language: "zz-ZZ"))
        // Self-tests of the ground-truth oracle, NOT recognition results.
    }

    @Test func runtimeCertifiedAndUnavailableAreSeparateCapabilityFacts() throws {
        let baseline = Capability(schemaVersion: 1, operation: .open, format: .pdf,
            platform: CapabilityPlatform(operatingSystem: .macOS, majorVersion: 27, minorVersion: 0,
                                         architecture: .arm64, channel: .development),
            provider: .vision, providerVersion: ProviderVersion(major: 1, minor: 0, patch: 0),
            qualificationState: .unqualified, status: .unavailable, reason: .providerUnqualified,
            fidelityLimitations: [], certificationEvidence: nil)
        try baseline.validate()
        let control = try JSONDecoder().decode(Capability.self, from: JSONEncoder().encode(baseline))
        try #require(control == baseline)
        var root = try #require(T053Wire.object(control) as? [String: Any])
        root["ocrLanguages"] = ["runtimeSupported": ["en-US", "fr-FR", "de-DE"], "certified": ["en-US"],
            "unavailable": [["language": "fr-FR", "reason": "assetsUnavailable"]],
            "certificationReferences": ["en-US": "T053-synthetic-reference-not-certification"]]
        let proposal = try T053Wire.json(root)
        let actual = try JSONDecoder().decode(Capability.self, from: proposal) // Current closed capability RED.
        try actual.validate()
        try #require(T053Wire.json(T053Wire.object(actual)) == proposal)
        // Runtime de-DE is not certified; unavailable fr-FR must not be offered.
        // Neither the historical E2 candidate set nor this fixture certifies it.
    }

    @Test func invalidModeLanguagesRangesAndDPIAfterPositiveBaseline() throws {
        let fixture = try T053OCRGroundTruth.scan("en-US")
        let valid = try T053OCRGroundTruth.command(language: "en-US", mode: "searchable", scan: fixture)
        try T053Wire.admit(valid)
        for (key, value) in [("mode", "invisibleEditable"), ("languages", []), ("languages", ["zz-ZZ"]),
                             ("recognitionLevel", "fast"), ("rasterDPI", 0), ("rasterDPI", -144),
                             ("recognitionRevision", -1), ("languages", ["en-US", "zz-ZZ"])] as [(String, Any)] {
            var payload = try #require(valid["ocr"] as? [String: Any]); payload[key] = value
            try T053Wire.refuse(["ocr": payload], because: "Invalid OCR " + key)
        }
        var payload = try #require(valid["ocr"] as? [String: Any]); payload["selection"] = try T053Wire.selection([])
        try T053Wire.refuse(["ocr": payload], because: "Empty OCR range")
        // Foreign membership requires the revision manifest; shared range control in ConversionTests.
    }

    @Test(arguments: ["searchable", "editable"])
    func incompleteLowConfidenceCancelledAndDuplicateTextAfterCompleteBaseline(mode: String) throws {
        let complete = try T053OCRGroundTruth.receipt(mode: mode)
        try T053Wire.admitResult(field: "ocrResult", proposal: complete)
        // Result-shape admission only. No real OCR result is synthesized here.
        for reason in ["lowConfidence", "unreadablePage", "partialRecognition", "languageUnsupported", "assetsUnavailable", "cancelled", "workerFailed"] {
            var invalid = complete; invalid["reviewFlags"] = [reason] // Still asserts complete: contradictory.
            try T053Wire.refuseResult(field: "ocrResult", proposal: invalid)
        }
        for key in ["pageID", "revisionID", "mode", "sourceScanHash", "quads", "language"] {
            var invalid = complete; invalid.removeValue(forKey: key)
            try T053Wire.refuseResult(field: "ocrResult", proposal: invalid)
        }
        var duplicated = complete
        duplicated["lines"] = ["Amber marker 00", "Amber marker 00"]
        try T053Wire.refuseResult(field: "ocrResult", proposal: duplicated)
        var badGeometry = complete; badGeometry["quads"] = [["x": "NaN", "y": 700, "width": -1, "height": 0]]
        try T053Wire.refuseResult(field: "ocrResult", proposal: badGeometry)
        var wrongMode = complete
        wrongMode["textRendering"] = mode == "editable" ? "invisibleOnly" : "visibleReplacement"
        try T053Wire.refuseResult(field: "ocrResult", proposal: wrongMode)
    }

    @Test func selectedScanFixtureIsRasterOnlyWithUnselectedScanAndDigitalCanary() throws {
        let fixture = try T053OCRGroundTruth.scan("en-US")
        try T053OCRGroundTruth.inspect(fixture)
        // Independent PDFKit + CoreGraphics inspection of INPUT only. No output
        // exists until the ordinary OCR command/service is implemented.
    }
}

nonisolated enum T053OCRGroundTruth {
    static let languages = ["en-US", "fr-FR", "de-DE", "es-ES"]
    static let stems = ["en-US": "Amber marker", "fr-FR": "Café numéro", "de-DE": "Grüner Garten", "es-ES": "Número rápido"]
    static func phrases(_ language: String) throws -> [String] {
        let stem = try #require(stems[language])
        return (0..<20).map { String(format: "%@ %02d", stem, $0) }
    }
    static func meetsRecall(_ observedLines: [String], language: String) -> Bool {
        guard let stem = stems[language] else { return false }
        let expected = (0..<20).map { String(format: "%@ %02d", stem, $0) }
        // Exact whole-line UTF-16 equality: no case, accent, whitespace or
        // Unicode normalization; duplicate observations cannot inflate recall.
        let hits = expected.filter { phrase in observedLines.contains { Array($0.utf16) == Array(phrase.utf16) } }.count
        return hits >= 19 // 19/20 = 95%, separately for each candidate/mode/case.
    }
    static func command(language: String, mode: String, scan: Data) throws -> [String: Any] {
        ["ocr": ["selection": try T053Wire.selection([T053Wire.p1]),
            "sourceScan": try T053Wire.asset(format: "pdf", bytes: scan), "mode": mode,
            "languages": [language], "recognitionRevision": 3, "recognitionLevel": "accurate", "rasterDPI": 144]]
        // Revision 3 is a PROPOSED fixture choice, not runtime enumeration.
        // Ground-truth words, confidence/recall thresholds and output paths are
        // deliberately not supplied to the recognizer.
    }
    static func receipt(mode: String) throws -> [String: Any] {
        ["mode": mode, "language": "en-US", "pageID": try T053Wire.object(T053Wire.p1),
         "revisionID": try T053Wire.object(T053Wire.revision), "status": "complete", "reviewFlags": [],
         "sourceScanHash": T053Wire.hash(try scan("en-US")), "lines": try phrases("en-US"),
         "confidence": 0.99, "textRendering": mode == "editable" ? "visibleGlyphs" : "invisibleAlignedLayer",
         "quads": (0..<20).map { ["x": 100, "y": 700 - $0 * 24, "width": 160, "height": 18] }]
    }
    /// T019 fixture pattern: Core Text into a 2x bitmap, then image-only PDF
    /// pages. Selected page 1, unselected scan 2, born-digital page 3.
    static func scan(_ language: String) throws -> Data {
        let data = NSMutableData(), lines = try phrases(language)
        var media = CGRect(x: 0, y: 0, width: 612, height: 792)
        let consumer = try #require(CGDataConsumer(data: data as CFMutableData))
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &media, nil))
        for selected in [true, false] {
            let bitmap = try #require(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8,
                bytesPerRow: 4896, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            bitmap.setFillColor(CGColor(gray: 1, alpha: 1)); bitmap.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
            bitmap.scaleBy(x: 2, y: 2)
            for (i, line) in (selected ? lines : ["Unselected scan 271828"]).enumerated() {
                draw(line, at: CGPoint(x: 100, y: 700 - i * 24), in: bitmap)
            }
            pdf.beginPDFPage(nil); pdf.draw(try #require(bitmap.makeImage()), in: media); pdf.endPDFPage()
        }
        pdf.beginPDFPage(nil); draw("Already digital 314159", at: CGPoint(x: 100, y: 700), in: pdf); pdf.endPDFPage()
        pdf.closePDF(); return data as Data
    }
    private static func draw(_ text: String, at point: CGPoint, in context: CGContext) {
        let attributes = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 16, nil),
                          kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
        context.textPosition = point; CTLineDraw(line, context)
    }
    static func inspect(_ bytes: Data) throws {
        let doc = try #require(PDFDocument(data: bytes))
        try #require(doc.pageCount == 3)
        let provider = try #require(CGDataProvider(data: bytes as CFData))
        let cg = try #require(CGPDFDocument(provider))
        try #require(cg.numberOfPages == 3)
        for index in [0, 1] {
            try #require(doc.page(at: index)?.string?.isEmpty != false)
            let page = try #require(cg.page(at: index + 1))
            let dictionary = try #require(page.dictionary)
            var resources: CGPDFDictionaryRef?, xobjects: CGPDFDictionaryRef?
            try #require(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources))
            try #require(CGPDFDictionaryGetDictionary(try #require(resources), "XObject", &xobjects))
            try #require(CGPDFDictionaryGetCount(try #require(xobjects)) > 0)
        }
        try #require(doc.page(at: 2)?.string?.contains("Already digital 314159") == true)
    }
}
