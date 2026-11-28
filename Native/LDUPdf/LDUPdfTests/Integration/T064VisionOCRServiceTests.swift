import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import PDFKit
import Vision
import XCTest
#if canImport(LDUPdf)
@testable import LDUPdf
#endif

final class T064VisionOCRServiceTests: XCTestCase {
    private let winAnsiLocales: Set<String> = [
        "en-US", "fr-FR", "it-IT", "de-DE", "es-ES", "pt-BR", "da-DK", "nl-NL",
        "no-NO", "nn-NO", "nb-NO", "sv-SE", "fi-FI"
    ]
    private let excludedLocales = ["tr-TR", "cs-CZ", "pl-PL", "ro-RO"]

    func testProductLanguageScopeUsesExactWinAnsiLocaleTags() {
        for tag in winAnsiLocales {
            XCTAssertTrue(VisionOCRService.allowsProductLanguage(tag), tag)
        }
        for tag in excludedLocales + ["sr-Latn-RS", "bs-Latn", "es-419", "en-GB", "en-us",
                    "zh-Hans", "ja-JP", "vi-VN", "id-ID", "el-GR", "ru-RU", "sr-RS", "sr-Cyrl-RS",
                    "bs-Cyrl", "en-Cyrl-US", "en--US", "en-US-Cyrl", ""] {
            XCTAssertFalse(VisionOCRService.allowsProductLanguage(tag), tag)
        }
    }

    func testRevisionThreeInventoryAndAdmissionExcludeNonWinAnsiLocales() throws {
        let revision = 3
        let vision = VNRecognizeTextRequest()
        vision.revision = revision
        vision.recognitionLevel = .accurate
        let raw = try vision.supportedRecognitionLanguages()
        let outside = try XCTUnwrap(raw.first { $0.hasPrefix("zh-") || $0 == "zh" },
                                   "Vision must supply an out-of-scope control")
        let offered = try VisionOCRService.runtimeLanguages(revision: revision)
        XCTAssertEqual(offered, winAnsiLocales.intersection(raw).sorted())
        XCTAssertTrue(raw.contains("en-US"))
        XCTAssertTrue(offered.contains("en-US"))
        let bytes = try T053OCRGroundTruth.scan("en-US")
        for mode in [OCRMode.searchable, .editable] {
            for language in excludedLocales + [outside] {
                let input = makeInput(bytes, language: language, mode: mode, revision: revision)
                assertRefusal(.languageUnsupported) {
                    try VisionOCRService.recognize(bytes, config: input.config, source: input.source, manifest: input.manifest)
                }
            }
        }
    }

    func testRevisionThreeUncertifiedAndUnavailableProviderRefusals() throws {
        let bytes = try T053OCRGroundTruth.scan("en-US")
        XCTAssertTrue(try VisionOCRService.runtimeLanguages(revision: 3).contains("en-US"))
        for mode in [OCRMode.searchable, .editable] {
            XCTAssertEqual(try VisionOCRService.availableLanguages(revision: 3, mode: mode), [])
            for (revision, expected) in [(3, OperationErrorCode.providerUnqualified), (99, .providerUnavailable)] {
                let input = makeInput(bytes, mode: mode, revision: revision)
                assertRefusal(expected) {
                    try VisionOCRService.recognize(bytes, config: input.config, source: input.source, manifest: input.manifest)
                }
            }
        }
    }

    func testProductionAdmissionRejectsAbsentCertificationAndWrongSourceBinding() throws {
        let bytes = try T053OCRGroundTruth.scan("en-US")
        let input = makeInput(bytes)
        attach(bytes, name: "production-refusal-input")
        let runtimeLanguages = try VisionOCRService.runtimeLanguages(revision: input.config.recognitionRevision)
        let report = [
            "sha256": input.config.sourceScan.contentHash,
            "revision": String(input.config.recognitionRevision),
            "runtimeLanguages": runtimeLanguages.joined(separator: ","),
            "admittedLanguages": try VisionOCRService.availableLanguages(
                revision: input.config.recognitionRevision, mode: .searchable).joined(separator: ",")
        ]
        attachReport(report, name: "production-admission")
        attachReport(input.config, name: "production-config")
        XCTAssertEqual(report["admittedLanguages"], "")
        let changedBytes = bytes + Data([0])
        attach(changedBytes, name: "wrong-length-input")
        assertRefusal(.revisionConflict) {
            try VisionOCRService.recognize(changedBytes, config: input.config, source: input.source, manifest: input.manifest)
        }
        var wrongHashBytes = bytes
        wrongHashBytes[wrongHashBytes.startIndex] ^= 1
        attach(wrongHashBytes, name: "wrong-hash-input")
        assertRefusal(.revisionConflict) {
            try VisionOCRService.recognize(wrongHashBytes, config: input.config, source: input.source, manifest: input.manifest)
        }
        let stale = OperationSourceBinding(sessionID: input.source.sessionID, revisionID: .init(rawValue: UUID()))
        attachReport(stale, name: "stale-source-binding")
        assertRefusal(.revisionConflict) {
            try VisionOCRService.recognize(bytes, config: input.config, source: stale, manifest: input.manifest)
        }
        assertRefusal(runtimeLanguages.contains("en-US") ? .providerUnqualified : .languageUnsupported) {
            try VisionOCRService.recognize(bytes, config: input.config, source: input.source, manifest: input.manifest)
        }
    }

#if T064_OCR_FIXTURES
    func testT053CandidateLanguagesAndOrderedMixedSelection() throws {
        for language in T053OCRGroundTruth.languages {
            let bytes = try T053OCRGroundTruth.scan(language)
            try T053OCRGroundTruth.inspect(bytes)
            let input = makeInput(bytes, language: language, ordinals: [2, 0, 0])
            attach(bytes, name: "T053-\(language)")
            var attempts: [Int] = []
            let result = try fixtureRun(bytes, input, certifications: [certification(input)]) { checkpoint in
                if case .beforeVision(let ordinal) = checkpoint { attempts.append(ordinal) }
                return false
            }
            attachReport(result, name: "recognition-\(language)")
            XCTAssertEqual(result.source, input.source)
            XCTAssertEqual(result.sourceSHA256, input.config.sourceScan.contentHash)
            XCTAssertEqual(result.pages.map(\.pageID), input.config.selection.range.pageIDs)
            XCTAssertEqual(result.pages.map(\.sourceOrdinal), [2, 0, 0])
            XCTAssertEqual(attempts, [0])
            XCTAssertEqual(result.pages.first?.status, .nativeTextPreserved)
            XCTAssertEqual(result.pages.first?.lines, [])
            XCTAssertEqual(result.pages[1], result.pages[2])
            XCTAssertTrue(T053OCRGroundTruth.meetsRecall(result.pages[1].lines.map(\.text), language: language))
            XCTAssertEqual(result.pages[1].minimumConfidence, result.pages[1].lines.map(\.confidence).min())
            XCTAssertFalse(result.pages.flatMap(\.lines).contains { $0.text.contains("271828") })
        }
    }

    func testFractionalCropAndAllPresentationRotationsMapToUnrotatedPDFSpace() throws {
        let base = try T053OCRGroundTruth.scan("en-US")
        let crop = CGRect(x: 72.25, y: 645.75, width: 290.375, height: 97.375)
        for angle in [0, 90, 180, 270] {
            let fixture = try XCTUnwrap(PDFDocument(data: base))
            let page = try XCTUnwrap(fixture.page(at: 0))
            page.setBounds(crop, for: .cropBox)
            page.rotation = angle
            let bytes = try XCTUnwrap(fixture.dataRepresentation())
            attach(bytes, name: "fractional-crop-\(angle)")
            let input = makeInput(bytes, mode: .editable)
            let result = try fixtureRun(bytes, input, certifications: [certification(input)])
            attachReport(result, name: "geometry-\(angle)")
            let recognized = try XCTUnwrap(result.pages.first)
            XCTAssertEqual(recognized.geometry?.rotationDegrees, angle)
            XCTAssertEqual(recognized.geometry?.cropBox, PDFRect(x: 72.25, y: 645.75, width: 290.375, height: 97.375))
            let lines = recognized.lines
            XCTAssertEqual(Set(lines.map(\.text)), ["Amber marker 00", "Amber marker 01", "Amber marker 02"])
            for line in lines {
                let index = try XCTUnwrap(Int(line.text.suffix(2)))
                let expectedBaseline = Double(700 - 24 * index)
                let corners = [line.quad.lowerLeft, line.quad.lowerRight, line.quad.upperRight, line.quad.upperLeft]
                XCTAssertTrue(corners.allSatisfy { crop.contains(CGPoint(x: CGFloat($0.x), y: CGFloat($0.y))) })
                XCTAssertEqual(line.quad.lowerLeft.x, 100, accuracy: 8)
                XCTAssertEqual(line.quad.lowerLeft.y, expectedBaseline, accuracy: 8)
                XCTAssertGreaterThan(line.quad.upperRight.x, line.quad.lowerLeft.x)
                XCTAssertGreaterThan(line.quad.upperRight.y, line.quad.lowerLeft.y)
            }
        }
    }

    func testFixtureAdmissionRequiresExactRuntimeRevisionModeProviderAndLanguage() throws {
        let bytes = try T053OCRGroundTruth.scan("en-US")
        let input = makeInput(bytes)
        attach(bytes, name: "tuple-input")
        let valid = certification(input)
        let runtime = valid.runtime
        let wrongPlatform = VisionOCRService.Runtime(platform: "other", providerVersion: runtime.providerVersion)
        let wrongProvider = VisionOCRService.Runtime(platform: runtime.platform, providerVersion: "other")
        let mismatches = [
            certification(input, runtime: wrongPlatform),
            certification(input, runtime: wrongProvider),
            certification(input, revision: input.config.recognitionRevision + 1),
            certification(input, mode: .editable),
            certification(input, language: "fr-FR")
        ]
        attachReport([valid] + mismatches, name: "development-tuples")
        for mismatch in mismatches {
            assertRefusal(.providerUnqualified) { try fixtureRun(bytes, input, certifications: [mismatch]) }
        }
        let unavailable = makeInput(bytes, language: "qaa")
        assertRefusal(.languageUnsupported) {
            try fixtureRun(bytes, unavailable, certifications: [certification(unavailable)])
        }
    }

    func testCancellationAfterVisionDiscardsCurrentObservationsAndStopsLaterPages() throws {
        let bytes = try T053OCRGroundTruth.scan("en-US")
        let input = makeInput(bytes, ordinals: [2, 0, 1, 0])
        attach(bytes, name: "cancel-input")
        var attempts: [Int] = []
        var finishedVision = false
        let result = try fixtureRun(bytes, input, certifications: [certification(input)]) { checkpoint in
            if case .beforeVision(let ordinal) = checkpoint { attempts.append(ordinal) }
            if case .afterVision(0) = checkpoint { finishedVision = true; return true }
            return false
        }
        attachReport(result, name: "cancel-report")
        XCTAssertTrue(finishedVision)
        XCTAssertEqual(attempts, [0])
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(result.pages.map(\.status), [.nativeTextPreserved, .cancelled, .cancelled, .cancelled])
        XCTAssertTrue(result.pages.allSatisfy { $0.lines.isEmpty })
    }

    func testExtractableTextDoesNotHideOtherVisibleContent() throws {
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        let font = CTFontCreateWithName("Helvetica" as CFString, 24, nil)
        pdf.beginPDFPage(nil)
        pdf.setFillColor(CGColor(gray: 0, alpha: 1))
        let text = "Extractable title"
        let attributes = [kCTFontAttributeName: font] as CFDictionary
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
        pdf.textPosition = CGPoint(x: 100, y: 700)
        CTLineDraw(line, pdf)
        // Ordinary vector outlines can be visible without adding extractable text.
        var characters = Array("Outlined section".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        XCTAssertTrue(CTFontGetGlyphsForCharacters(font, &characters, &glyphs, glyphs.count))
        for (index, glyph) in glyphs.enumerated() where glyph != 3 {
            var translation = CGAffineTransform(translationX: 100 + CGFloat(index) * 26, y: 480)
            if let outline = CTFontCreatePathForGlyph(font, glyph, &translation) {
                pdf.addPath(outline)
                pdf.fillPath()
            }
        }
        pdf.endPDFPage()
        pdf.closePDF()
        let bytes = data as Data
        attach(bytes, name: "partially-extractable-input")
        XCTAssertEqual(PDFDocument(data: bytes)?.page(at: 0)?.string, text)
        let input = makeInput(bytes, ordinals: [0], pageCount: 1)
        let result = try fixtureRun(bytes, input, certifications: [certification(input)]) { point in
            if case .beforeVision = point { XCTFail("Native page should not emit another text layer") }
            return false
        }
        attachReport(result, name: "partially-extractable-report")
        XCTAssertEqual(result.status, .incomplete)
        XCTAssertEqual(result.pages.first?.status, .needsReview)
        XCTAssertTrue(result.pages.first?.lines.isEmpty == true)
    }

    func testBlankAndMixedContentRemainIncompleteWithoutDuplicateRecognition() throws {
        let base = try T053OCRGroundTruth.scan("en-US")
        let source = try XCTUnwrap(PDFDocument(data: base))
        let scan = try XCTUnwrap(source.page(at: 0)?.pageRef)
        let rgb = CGColorSpaceCreateDeviceRGB()
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8,
            bytesPerRow: 4896, space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.scaleBy(x: 2, y: 2)
        bitmap.drawPDFPage(scan)
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.draw(try XCTUnwrap(bitmap.makeImage()), in: box)
        let attributes = [
            kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 16, nil),
            kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)
        ] as CFDictionary
        let text = "Native token 314159"
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
        pdf.textPosition = CGPoint(x: 100, y: 746)
        CTLineDraw(line, pdf)
        pdf.endPDFPage()
        pdf.beginPDFPage(nil)
        pdf.endPDFPage()
        pdf.closePDF()
        let bytes = data as Data
        attach(bytes, name: "mixed-and-blank-input")
        XCTAssertTrue(PDFDocument(data: bytes)?.page(at: 0)?.string?.contains(text) == true)
        let input = makeInput(bytes, ordinals: [0, 1], pageCount: 2)
        var attempts: [Int] = []
        let result = try fixtureRun(bytes, input, certifications: [certification(input)]) { checkpoint in
            if case .beforeVision(let ordinal) = checkpoint { attempts.append(ordinal) }
            return false
        }
        attachReport(result, name: "mixed-and-blank-report")
        XCTAssertEqual(result.status, .incomplete)
        XCTAssertEqual(attempts, [1])
        XCTAssertEqual(result.pages.map(\.status), [.needsReview, .needsReview])
        XCTAssertTrue(result.pages[0].reviewReasons.contains(.mixedNativeAndRaster))
        XCTAssertTrue(result.pages[1].reviewReasons.contains(.noRecognizedText))
        XCTAssertTrue(result.pages.allSatisfy { $0.lines.isEmpty && $0.minimumConfidence == nil })
    }

    func testRasterLimitReportsFailedOccurrenceAndPreservesLaterNativePage() throws {
        let bytes = try T053OCRGroundTruth.scan("en-US")
        let input = makeInput(bytes, ordinals: [0, 2], dpi: 2400)
        attach(bytes, name: "raster-limit-input")
        var reachedVision = false
        let result = try fixtureRun(bytes, input, certifications: [certification(input)]) { checkpoint in
            if case .beforeVision = checkpoint { reachedVision = true }
            return false
        }
        attachReport(result, name: "raster-limit-report")
        XCTAssertFalse(reachedVision)
        XCTAssertEqual(result.status, .incomplete)
        XCTAssertEqual(result.pages.map(\.status), [.failed, .nativeTextPreserved])
        XCTAssertEqual(result.pages.first?.failure, .resourceLimit)
        XCTAssertTrue(result.pages.allSatisfy { $0.lines.isEmpty })
    }

    private func certification(
        _ input: Input, runtime: VisionOCRService.Runtime = VisionOCRService.currentRuntime,
        revision: Int? = nil, mode: OCRMode? = nil, language: String? = nil
    ) -> VisionOCRService.Certification {
        .init(runtime: runtime, revision: revision ?? input.config.recognitionRevision,
              mode: mode ?? input.config.mode, language: language ?? input.config.languages[0])
    }

    private func fixtureRun(
        _ bytes: Data, _ input: Input, certifications: [VisionOCRService.Certification],
        isCancelled: (VisionOCRService.Checkpoint) -> Bool = { _ in false }
    ) throws -> VisionOCRService.Report {
        attachReport(input.config, name: "development-config")
        return try VisionOCRService.recognizeDevelopmentFixture(bytes, config: input.config, source: input.source,
            manifest: input.manifest, certifications: certifications, isCancelled: isCancelled)
    }
#endif

    private struct Input {
        let config: OCRConfig
        let source: OperationSourceBinding
        let manifest: PageManifest
    }

    private func makeInput(_ bytes: Data, language: String = "en-US", mode: OCRMode = .searchable,
                           revision: Int = VNRecognizeTextRequest.currentRevision,
                           ordinals: [Int] = [0], pageCount: Int = 3, dpi: Double = 144) -> Input {
        let source = OperationSourceBinding(sessionID: .init(rawValue: UUID()), revisionID: .init(rawValue: UUID()))
        let pages = (0..<pageCount).map { _ in PageID(rawValue: UUID()) }
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let selection = ConversionSelection(source: source, range: .init(pageIDs: ordinals.map { pages[$0] }))
        let config = OCRConfig(selection: selection,
            sourceScan: .init(resourceID: UUID(), format: .pdf, contentHash: hash, byteCount: Int64(bytes.count)),
            mode: mode, languages: [language], recognitionRevision: revision,
            recognitionLevel: .accurate, rasterDPI: dpi)
        return Input(config: config, source: source, manifest: .init(pageIDs: pages))
    }

    private func assertRefusal(_ code: OperationErrorCode, _ run: () throws -> VisionOCRService.Report,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try run(), file: file, line: line) {
            XCTAssertEqual(($0 as? OperationError)?.code, code, file: file, line: line)
        }
    }

    private func attach(_ bytes: Data, name: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attachReport(_ report: some Encodable, name: String) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let attachment = XCTAttachment(data: try encoder.encode(report), uniformTypeIdentifier: "public.json")
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        } catch { XCTFail("Could not attach value report: \(error)") }
    }
}
