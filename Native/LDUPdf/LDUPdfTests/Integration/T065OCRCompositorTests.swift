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

#if T064_OCR_FIXTURES
final class T065OCRCompositorTests: XCTestCase {
    private let old = "Amber marker 00"
    private let replacement = "Amber marker 99"
    private let other = "Amber marker 19"
    private let width = 320
    private let height = 160

    func testNearHorizontalVisionQuadsComposeInBothModes() throws {
        let scan = try letterSkewFixture()
        let sourceSamples = try imageSamples(scan.bytes)
        XCTAssertTrue(sourceSamples.contains { $0 < 160 })

        let searchable = skewInput(scan.bytes, geometry: scan.geometry, lines: scan.lines, mode: .searchable)
        let result = try compose(searchable)
        let searchablePDF = try XCTUnwrap(result.bytes)
        XCTAssertNil(result.loss)
        try assertText(searchablePDF, contains: scan.lines.map(\.text))
        XCTAssertEqual(try imageSamples(searchablePDF), sourceSamples)

        let editable = skewInput(scan.bytes, geometry: scan.geometry, lines: scan.lines, mode: .editable)
        let pending = try compose(editable)
        XCTAssertNil(pending.bytes)
        let loss = try XCTUnwrap(pending.loss)
        let expectedRegions: [OCRCompositor.Region] = scan.lines.map { line in
            let quad = line.quad
            let minX = floor((quad.upperLeft.x - 3) * 2) / 2
            let minY = floor((quad.lowerLeft.y - 3) * 2) / 2
            let maxX = ceil((quad.lowerRight.x + 3) * 2) / 2
            let maxY = ceil((quad.upperRight.y + 3) * 2) / 2
            return .init(pageOrdinal: 0, bounds: .init(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        }
        XCTAssertEqual(loss.regions, expectedRegions)
        let editablePDF = try XCTUnwrap(compose(editable, consent: loss).bytes)
        try assertText(editablePDF, contains: scan.lines.map(\.text))
        let editableSamples = try imageSamples(editablePDF)
        XCTAssertEqual(editableSamples.count, sourceSamples.count)
        XCTAssertTrue(editableSamples.allSatisfy { $0 == 255 })
    }

    func testRealVisionQuadsOnLetterScanComposeInBothModes() throws {
        let language = "de-DE"
        let groundTruth = try XCTUnwrap(T067OCRGroundTruth.phrases[language])
        let phrases = Array(groundTruth.prefix(4))
        let scan = try letterScan(phrases)
        var inputs: [Input] = []
        for mode in [OCRMode.searchable, .editable] {
            do {
                inputs.append(try recognize(scan, mode: mode, language: language, revision: 3, selectedScanOnly: true))
            } catch {
                XCTFail("\(mode.rawValue): live Vision recognition threw: \(error)")
            }
        }
        try attachJSON(Dictionary(uniqueKeysWithValues: inputs.map { ($0.report.config.mode.rawValue, $0.report) }),
                       "T102-real-quads")

        for input in inputs {
            let mode = input.report.config.mode
            let page = input.report.pages.first
            XCTAssertEqual(page?.status, .recognized, "\(mode.rawValue): Vision did not recognize the scan: \(page?.reviewReasons ?? [])")
            if page?.lines.contains(where: { exceedsOldAxisGate($0.quad) }) != true {
                XCTFail("\(mode.rawValue): no real Vision line exceeded the old 0.25 pt axis-alignment gate; normalization was not exercised")
            }

            do {
                let initial = try compose(input)
                var result = initial
                if mode == .editable {
                    XCTAssertNil(initial.bytes, "Editable OCR must stage loss consent before emitting a PDF")
                    let loss = try XCTUnwrap(initial.loss, "Editable OCR did not stage a loss report")
                    result = try compose(input, consent: loss)
                } else {
                    XCTAssertNil(initial.loss, "Searchable OCR must not require editable loss consent")
                }
                try assertText(try XCTUnwrap(result.bytes, "\(mode.rawValue): missing composed PDF"), contains: phrases)
            } catch {
                XCTFail("\(mode.rawValue): live Vision quad composition or readback failed: \(error)")
            }
        }
    }

    private func letterScan(_ phrases: [String]) throws -> Data {
        let letterWidth = 612, letterHeight = 792
        let context = try XCTUnwrap(CGContext(data: nil, width: letterWidth * 2, height: letterHeight * 2,
            bitsPerComponent: 8, bytesPerRow: letterWidth * 2, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: letterWidth * 2, height: letterHeight * 2))
        context.scaleBy(x: 2, y: 2)
        for (index, phrase) in phrases.enumerated() {
            t067Draw(phrase, at: CGPoint(x: 100, y: CGFloat(700 - 24 * index)), in: context)
        }
        let samples = Data(bytes: try XCTUnwrap(context.data), count: letterWidth * 2 * letterHeight * 2)
        return try fixture(selectedRaster: (letterWidth, letterHeight, samples))
    }

    private func exceedsOldAxisGate(_ quad: PDFQuad) -> Bool {
        abs(quad.lowerRight.y - quad.lowerLeft.y) > 0.25 ||
        abs(quad.upperRight.y - quad.upperLeft.y) > 0.25 ||
        abs(quad.upperLeft.x - quad.lowerLeft.x) > 0.25 ||
        abs(quad.upperRight.x - quad.lowerRight.x) > 0.25
    }

    func testInvalidVisionQuadsStillRequireReviewInBothModes() throws {
        let scan = try letterSkewFixture()
        let cases: [(label: String, quad: PDFQuad, confidence: Float)] = [
            ("rotation", skewQuad(x: 100, y: 672, run: 65, lift: 5, height: 16, slant: 16 * 5.0 / 65), 1),
            ("relative skew", skewQuad(x: 100, y: 672, run: 210, lift: 9, height: 16, slant: 16 * 9.0 / 210), 1),
            ("degenerate", skewQuad(x: 100, y: 672, run: 150, lift: 4.51, height: 0, slant: 0), 1),
            ("non-finite", skewQuad(x: .nan, y: 672, run: 150, lift: 1.4, height: 16, slant: 0), 1),
            ("outside crop", skewQuad(x: 80.25, y: 672, run: 130, lift: 1.4, height: 16, slant: 0.5), 1),
            ("low confidence", scan.lines[0].quad, 0.79)
        ]
        for mode in [OCRMode.searchable, .editable] {
            for candidate in cases {
                let line = VisionOCRService.Line(text: scan.lines[0].text, confidence: candidate.confidence,
                                                 quad: candidate.quad)
                let input = skewInput(scan.bytes, geometry: scan.geometry, lines: [line, scan.lines[1]], mode: mode)
                let context = "\(candidate.label) in \(mode)"
                XCTAssertThrowsError(try compose(input), context) { error in
                    XCTAssertEqual((error as? OperationError)?.code, .fidelityRequiresReview, context)
                }
            }
        }
    }

    func testNearHorizontalVisionQuadsDoNotHideUncoveredInk() throws {
        let scan = try letterSkewFixture()
        let lines = [scan.lines[0]]
        let searchable = skewInput(scan.bytes, geometry: scan.geometry, lines: lines, mode: .searchable)
        XCTAssertNotNil(try compose(searchable).bytes)
        let editable = skewInput(scan.bytes, geometry: scan.geometry, lines: lines, mode: .editable)
        assertError(.fidelityRequiresReview) { try compose(editable) }
    }

    func testEditableSplitsWhitePaddingOverlapBeforeConsent() throws {
        let input = try paddingOverlapInput()
        let pending = try compose(input)
        XCTAssertNil(pending.bytes)
        let loss = try XCTUnwrap(pending.loss)
        let expected: [OCRCompositor.Region] = [
            .init(pageOrdinal: 0, bounds: .init(x: 57, y: 100, width: 126.5, height: 21.5)),
            .init(pageOrdinal: 0, bounds: .init(x: 56.5, y: 76, width: 141.5, height: 24))
        ]
        XCTAssertEqual(loss.regions, expected)
        let reversed = try compose(paddingOverlapInput(reverse: true))
        XCTAssertNil(reversed.bytes)
        XCTAssertEqual(try XCTUnwrap(reversed.loss).regions, Array(expected.reversed()))

        let output = try XCTUnwrap(compose(input, consent: loss).bytes)
        try assertText(output, contains: input.report.pages[0].lines.map(\.text))
        let sourceSamples = try imageSamples(input.bytes)
        let clearedSamples = try imageSamples(output)
        XCTAssertTrue(sourceSamples.contains { $0 < 160 })
        XCTAssertEqual(clearedSamples.count, sourceSamples.count)
        XCTAssertTrue(clearedSamples.allSatisfy { $0 == 255 })
    }

    func testEditableRefusesPaddingOverlapWithNonwhiteSamples() throws {
        for mark in [(column: 200, row: 120, value: UInt8(0)), (column: 200, row: 120, value: UInt8(254)),
                     (column: 380, row: 119, value: UInt8(0))] {
            let input = try paddingOverlapInput(mark: mark)
            assertError(.fidelityRequiresReview) { try compose(input) }
        }
    }

    func testEditableRefusesConflictingLineCoreSamples() throws {
        for lowerY in [85.0, 84.125] {
            let input = try paddingOverlapInput(lowerY: lowerY)
            assertError(.fidelityRequiresReview) { try compose(input) }
        }
    }

    func testEditableSplitsWhiteOverlapAtSnappedCoreEdgeButRefusesNonwhiteBand() throws {
        let input = try paddingOverlapInput(lowerY: 81.5)
        let pending = try compose(input)
        XCTAssertNil(pending.bytes)
        let loss = try XCTUnwrap(pending.loss)
        let output = try XCTUnwrap(compose(input, consent: loss).bytes)
        try assertText(output, contains: input.report.pages[0].lines.map(\.text))
        XCTAssertTrue(try imageSamples(output).allSatisfy { $0 == 255 })
        let marked = try paddingOverlapInput(lowerY: 81.5, mark: (column: 200, row: 116, value: 254))
        assertError(.fidelityRequiresReview) { try compose(marked) }
    }

    func testSearchableSavedScanIsPixelIdenticalAndTextIsAligned() throws {
        let input = try recognize(fixture(), mode: .searchable)
        attach(input.bytes, "T065-searchable-source")
        try attachJSON(input.report, "T065-searchable-observations")
        let result = try compose(input)
        let output = try XCTUnwrap(result.bytes)
        attach(output, "T065-searchable")
        XCTAssertNil(result.loss)
        try assertText(output, contains: [old, other])
        let document = try XCTUnwrap(PDFDocument(data: output))
        let page = try XCTUnwrap(document.page(at: 0))
        for line in input.report.pages[0].lines {
            let matches = document.findString(line.text, withOptions: [.literal])
            let match = try XCTUnwrap(matches.first)
            let box = match.bounds(for: page)
            XCTAssertEqual(box.minX, line.quad.lowerLeft.x, accuracy: 8)
            XCTAssertEqual(box.midY, (line.quad.lowerLeft.y + line.quad.upperLeft.y) / 2, accuracy: 8)
            XCTAssertEqual(box.width, line.quad.lowerRight.x - line.quad.lowerLeft.x, accuracy: 8)
        }
        let sourceSamples = try imageSamples(input.bytes)
        XCTAssertTrue(sourceSamples.contains { $0 < 160 })
        XCTAssertEqual(try imageSamples(output), sourceSamples)
        XCTAssertEqual(try render(input.bytes, 0), try render(output, 0))
        try assertUnselected(input.bytes, output)
    }

    func testEditableRemovesRasterInkAndSavedNativeEditChangesVisibleAndExtractedTextLocally() throws {
        let input = try recognize(fixture(), mode: .editable)
        attach(input.bytes, "T065-editable-source")
        try attachJSON(input.report, "T065-editable-observations")
        let pending = try compose(input)
        let loss = try XCTUnwrap(pending.loss)
        XCTAssertNil(pending.bytes)
        XCTAssertTrue(loss.disclosure.contains("Every original mark"))
        XCTAssertTrue(loss.disclosure.contains("handwriting, stamps, or underlines"))
        XCTAssertEqual(loss.regions.map(\.pageOrdinal), [0, 0])
        try attachJSON(loss.regions.map { $0.bounds }, "T065-editable-regions-page-0")
        let authorized = try compose(input, consent: loss)
        let output = try XCTUnwrap(authorized.bytes)
        attach(output, "T065-editable")
        XCTAssertTrue(try imageSamples(input.bytes).contains { $0 < 160 })
        let blankedSamples = try imageSamples(output)
        XCTAssertEqual(blankedSamples.count, width * height * 4)
        XCTAssertTrue(blankedSamples.allSatisfy { $0 == 255 })
        let edited = try LDUPdfNativeStage.editOCRTextForQualification(output, old: old, replacement: replacement)
        attach(edited, "T065-edited")
        XCTAssertEqual(try imageSamples(edited), blankedSamples)
        try assertText(output, contains: [old, other], absent: [replacement])
        try assertText(edited, contains: [replacement, other], absent: [old])
        XCTAssertEqual(try visibleLines(output), Set([old, other]))
        XCTAssertEqual(try visibleLines(edited), Set([replacement, other]))

        let changedLine = try XCTUnwrap(loss.regions.first { $0.bounds.y > 90 }).bounds
        let before = try render(output, 0), after = try render(edited, 0)
        let source = try render(input.bytes, 0)
        // Calibrate row order against a PDF-space mark, not the compositor's mask.
        let probe = try bitmap()
        probe.setFillColor(gray: 1, alpha: 1)
        probe.fill(CGRect(x: 0, y: 0, width: width * 2, height: height * 2))
        probe.setFillColor(gray: 0, alpha: 1)
        probe.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let samples = try XCTUnwrap(probe.data).assumingMemoryBound(to: UInt8.self)
        let firstRowIsBottom = samples[0] == 0
        XCTAssertNotEqual(firstRowIsBottom, samples[(height * 2 - 1) * width * 2] == 0)
        for row in 0..<(height * 2) {
            for column in 0..<(width * 2) {
                let point = CGPoint(x: (Double(column) + 0.5) / 2,
                                    y: firstRowIsBottom ? (Double(row) + 0.5) / 2 : Double(height) - (Double(row) + 0.5) / 2)
                let offset = row * width * 2 + column
                let bounds = CGRect(x: changedLine.x, y: changedLine.y,
                                    width: changedLine.width, height: changedLine.height)
                if !bounds.contains(point), before[offset] != after[offset] {
                    return XCTFail("Edit changed a pixel at \(point) outside \(bounds): \(before[offset]) → \(after[offset])")
                }
                let inReconstruction = loss.regions.contains { region in
                    let box = region.bounds
                    return CGRect(x: box.x, y: box.y, width: box.width, height: box.height).contains(point)
                }
                if !inReconstruction, source[offset] != before[offset] {
                    return XCTFail("Composition changed a pixel at \(point) outside the consented regions")
                }
            }
        }
        XCTAssertNotEqual(before, after)
        try assertUnselected(input.bytes, output)
        try assertUnselected(output, edited)
    }

    func testEditableSharedRasterDetachesOnlySelectedPage() throws {
        let bytes = try fixture(sharedRaster: true)
        attach(bytes, "T065-shared-source")
        let sourceSamples = try imageSamples(bytes)
        XCTAssertEqual(try imageSamples(bytes, 1), sourceSamples)
        XCTAssertTrue(sourceSamples.contains { $0 < 160 })

        let input = try recognize(bytes, mode: .editable)
        let page = try XCTUnwrap(input.report.pages.first { $0.sourceOrdinal == 0 })
        XCTAssertEqual(input.report.status, .observationsReady, "\(page.status): \(page.reviewReasons)")
        XCTAssertEqual(page.status, .recognized)
        XCTAssertEqual(page.lines.map(\.text).sorted(), [old, other])

        let pending = try compose(input)
        XCTAssertNil(pending.bytes)
        let loss = try XCTUnwrap(pending.loss)
        XCTAssertEqual(loss.regions.map(\.pageOrdinal), [0, 0])
        let authorized = try compose(input, consent: loss)
        let output = try XCTUnwrap(authorized.bytes)
        attach(output, "T065-shared-editable")

        try assertText(output, contains: [old, other])
        XCTAssertEqual(try visibleLines(output), Set([old, other]))
        let blankedSamples = try imageSamples(output)
        XCTAssertEqual(blankedSamples.count, sourceSamples.count)
        XCTAssertTrue(blankedSamples.allSatisfy { $0 == 255 })
        XCTAssertEqual(try imageSamples(output, 1), sourceSamples)
        try assertUnselected(bytes, output)
    }

    func testIndirectResourcesPreserveSharedImageInBothOCRModes() throws {
        try assertSharedImageInBothOCRModes(fixture(scanResources: .indirect), attachmentPrefix: "T065-indirect")
    }

    func testInheritedResourcesPreserveSharedImageInBothOCRModes() throws {
        try assertSharedImageInBothOCRModes(fixture(scanResources: .inherited), attachmentPrefix: "T065-inherited")
    }

    func testSegmentedContentsPreserveOriginalStreamsInBothOCRModes() throws {
        try assertSharedImageInBothOCRModes(fixture(sharedRaster: true, scanSegments: .segmented),
                                           attachmentPrefix: "T065-segmented", preserveOriginalStreams: true)
    }

    func testIndirectContentsPreserveSharedArrayInBothOCRModes() throws {
        try assertSharedImageInBothOCRModes(fixture(sharedRaster: true, scanSegments: .indirect),
                                           attachmentPrefix: "T065-indirect-contents", preserveOriginalStreams: true)
    }

    func testSegmentedContentsRefuseExtraPaint() throws {
        let bytes = try fixture(sharedRaster: true, scanSegments: .extraPaint)
        let singlePaint = try fixture(sharedRaster: true, scanSegments: .segmented)
        XCTAssertEqual(try render(bytes, 0), try render(singlePaint, 0))
        for mode in [OCRMode.searchable, .editable] {
            let input = try recognize(bytes, mode: mode)
            let page = try XCTUnwrap(input.report.pages.first { $0.sourceOrdinal == 0 })
            XCTAssertEqual(input.report.status, .observationsReady, "\(page.status): \(page.reviewReasons)")
            XCTAssertEqual(page.status, .recognized)
            XCTAssertEqual(page.lines.map(\.text).sorted(), [old, other])
            assertError(.fidelityRequiresReview) { try compose(input) }
        }
    }

    private func assertSharedImageInBothOCRModes(_ bytes: Data, attachmentPrefix: String,
                                                preserveOriginalStreams: Bool = false) throws {
        attach(bytes, "\(attachmentPrefix)-source")
        let originalStreams = preserveOriginalStreams ? try selectedContentStreams(bytes) : []
        if preserveOriginalStreams { XCTAssertEqual(originalStreams.count, 3) }
        let sourceSamples = try imageSamples(bytes)
        XCTAssertEqual(try imageSamples(bytes, 1), sourceSamples)
        XCTAssertTrue(sourceSamples.contains { $0 < 160 })

        let searchable = try recognize(bytes, mode: .searchable)
        let editable = try recognize(bytes, mode: .editable)
        for input in [searchable, editable] {
            let page = try XCTUnwrap(input.report.pages.first { $0.sourceOrdinal == 0 })
            XCTAssertEqual(input.report.status, .observationsReady, "\(page.status): \(page.reviewReasons)")
            XCTAssertEqual(page.status, .recognized)
            XCTAssertEqual(page.lines.map(\.text).sorted(), [old, other])
        }

        let searchResult = try compose(searchable)
        let searchOutput = try XCTUnwrap(searchResult.bytes)
        attach(searchOutput, "\(attachmentPrefix)-searchable")
        if preserveOriginalStreams {
            XCTAssertEqual(Array(try selectedContentStreams(searchOutput).prefix(originalStreams.count)), originalStreams)
        }
        XCTAssertNil(searchResult.loss)
        try assertText(searchOutput, contains: [old, other])
        XCTAssertEqual(try render(searchOutput, 0), try render(bytes, 0))
        XCTAssertEqual(try imageSamples(searchOutput), sourceSamples)
        XCTAssertEqual(try imageSamples(searchOutput, 1), sourceSamples)
        try assertUnselected(bytes, searchOutput)

        let pending = try compose(editable)
        XCTAssertNil(pending.bytes)
        let loss = try XCTUnwrap(pending.loss)
        XCTAssertEqual(loss.regions.map(\.pageOrdinal), [0, 0])
        let editOutput = try XCTUnwrap(try compose(editable, consent: loss).bytes)
        attach(editOutput, "\(attachmentPrefix)-editable")
        if preserveOriginalStreams {
            XCTAssertEqual(Array(try selectedContentStreams(editOutput).prefix(originalStreams.count)), originalStreams)
        }
        try assertText(editOutput, contains: [old, other])
        XCTAssertEqual(try visibleLines(editOutput), Set([old, other]))
        let clearedSamples = try imageSamples(editOutput)
        XCTAssertEqual(clearedSamples.count, sourceSamples.count)
        XCTAssertTrue(clearedSamples.allSatisfy { $0 == 255 })
        XCTAssertEqual(try imageSamples(editOutput, 1), sourceSamples)
        try assertUnselected(bytes, editOutput)

        assertError(.cancelled) {
            try compose(editable, consent: loss) { $0 == .beforeReturn }
        }
    }

    func testAccentedTextSurvivesBothSavedModes() throws {
        let phrases = ["Café numéro 00", "Café numéro 19", "Œuvre inachevée"]
        let bytes = try fixture(phrases: phrases, rgb: true)
        attach(bytes, "T065-accent-source")
        for mode in [OCRMode.searchable, .editable] {
            let input = try recognize(bytes, mode: mode, language: "fr-FR")
            let initial = try compose(input)
            let final = mode == .searchable ? initial : try compose(input, consent: XCTUnwrap(initial.loss))
            let saved = try XCTUnwrap(final.bytes)
            attach(saved, "T065-accent-\(mode.rawValue)")
            try assertText(saved, contains: phrases)
            if mode == .searchable { XCTAssertEqual(try render(bytes, 0), try render(saved, 0)) }
        }
    }

    func testWinAnsiPunctuationSurvivesBothSavedModes() throws {
        let phrases = ["Amber marker 00 €", "Amber marker 19 €"]
        let bytes = try fixture(phrases: phrases, rgb: true)
        attach(bytes, "T065-punctuation-source")

        for mode in [OCRMode.searchable, .editable] {
            let input = try recognize(bytes, mode: mode)
            let page = try XCTUnwrap(input.report.pages.first { $0.sourceOrdinal == 0 })
            XCTAssertEqual(input.report.status, .observationsReady, "\(page.status): \(page.reviewReasons)")
            XCTAssertEqual(page.status, .recognized)
            XCTAssertEqual(page.lines.map(\.text).sorted(), phrases)

            let initial = try compose(input)
            let saved: Data
            if mode == .searchable {
                XCTAssertNil(initial.loss)
                saved = try XCTUnwrap(initial.bytes)
                attach(saved, "T065-punctuation-searchable")
                XCTAssertEqual(try render(saved, 0), try render(bytes, 0))
            } else {
                XCTAssertNil(initial.bytes)
                let consent = try XCTUnwrap(initial.loss)
                saved = try XCTUnwrap(try compose(input, consent: consent).bytes)
                attach(saved, "T065-punctuation-editable")
                XCTAssertEqual(try visibleLines(saved), Set(phrases))
            }
            try assertText(saved, contains: phrases)
        }
    }

    func testSearchableInteriorEuroPreservesExactText() throws {
        let phrases = ["Amber marker € 00", "Amber marker € 19"]
        var bytes = try fixture(phrases: phrases, rgb: true)
        XCTAssertTrue(bytes.starts(with: Data("%PDF-1.4".utf8)))
        bytes[7] = 51 // PDF 1.3, without moving any xref offsets.
        attach(bytes, "T065-logical-source")

        let input = try recognize(bytes, mode: .searchable)
        let page = try XCTUnwrap(input.report.pages.first { $0.sourceOrdinal == 0 })
        XCTAssertEqual(input.report.status, .observationsReady, "\(page.status): \(page.reviewReasons)")
        XCTAssertEqual(page.status, .recognized)
        XCTAssertEqual(page.lines.map(\.text).sorted(), phrases)

        let result = try compose(input)
        let saved = try XCTUnwrap(result.bytes)
        attach(saved, "T065-logical-searchable")
        XCTAssertTrue(saved.starts(with: Data("%PDF-1.4".utf8)))
        XCTAssertNil(result.loss)
        try assertText(saved, contains: phrases)
        let document = try XCTUnwrap(PDFDocument(data: saved))
        let extracted = try XCTUnwrap(document.page(at: 0)?.string)
        XCTAssertEqual(extracted.split(whereSeparator: \.isNewline).map(String.init), phrases)
        XCTAssertEqual(try render(saved, 0), try render(bytes, 0))

        let appendedStreams = try selectedContentStreams(saved).dropFirst()
        let actualTextProperty = Data("/ActualText".utf8)
        XCTAssertTrue(appendedStreams.contains { $0.range(of: actualTextProperty) != nil },
                      "Expected /ActualText in the appended OCR content")

        let editable = try recognize(bytes, mode: .editable)
        XCTAssertEqual(editable.report.pages.first?.lines.map(\.text).sorted(), phrases)
        let pending = try compose(editable)
        XCTAssertNil(pending.bytes)
        let loss = try XCTUnwrap(pending.loss)
        let visible = try XCTUnwrap(try compose(editable, consent: loss).bytes)
        attach(visible, "T065-logical-editable")
        XCTAssertTrue(visible.starts(with: Data("%PDF-1.3".utf8)))
        try assertText(visible, contains: phrases)
    }

    func testRefusesStaleBytesRevisionGeometrySelectionAndConsent() throws {
        let input = try recognize(fixture(), mode: .editable)
        var changed = input.bytes
        changed[changed.startIndex + 1] ^= 1
        assertError(.revisionConflict) { try compose(input, bytes: changed) }
        let stale = OperationSourceBinding(sessionID: input.source.sessionID, revisionID: .init(rawValue: UUID()))
        assertError(.revisionConflict) { try compose(input, source: stale) }
        assertError(.revisionConflict) {
            try compose(input, manifest: .init(pageIDs: Array(input.manifest.pageIDs.reversed())))
        }
        let consent = try XCTUnwrap(try compose(input).loss)
        let differentSession = try recognize(input.bytes, mode: .editable)
        assertError(.fidelityRequiresReview) { try compose(differentSession, consent: consent) }

        let observation = input.report.pages[0]
        let geometry = try XCTUnwrap(observation.geometry)
        let changedPage = VisionOCRService.Page(pageID: observation.pageID, sourceOrdinal: observation.sourceOrdinal,
            geometry: .init(mediaBox: geometry.mediaBox, cropBox: geometry.cropBox, rotationDegrees: 90),
            status: observation.status, lines: observation.lines, reviewReasons: [], failure: nil)
        let staleReport = VisionOCRService.Report(source: input.source, sourceSHA256: input.report.sourceSHA256,
            runtime: input.report.runtime, config: input.report.config,
            pages: [changedPage] + Array(input.report.pages.dropFirst()), status: .observationsReady)
        assertError(.revisionConflict) { try compose(input, report: staleReport) }
    }

    func testIncompleteFailedMixedAndCancelledRecognitionDoNotProduceBytes() throws {
        let blank = try recognize(fixture(blank: true), mode: .searchable)
        XCTAssertEqual(blank.report.status, .incomplete)
        assertError(.fidelityRequiresReview) { try compose(blank) }

        let failed = try recognize(fixture(), mode: .searchable, dpi: 2400)
        XCTAssertEqual(failed.report.pages[0].failure, .resourceLimit)
        assertError(.resourceLimit) { try compose(failed) }

        let mixed = try recognize(fixture(mixed: true), mode: .searchable)
        XCTAssertEqual(mixed.report.pages[0].status, .needsReview)
        assertError(.fidelityRequiresReview) { try compose(mixed) }

        let cancelled = try recognize(fixture(), mode: .searchable) {
            if case .afterVision(0) = $0 { return true }
            return false
        }
        XCTAssertEqual(cancelled.report.status, .cancelled)
        assertError(.cancelled) { try compose(cancelled) }
    }

    func testSearchableFractionalCropAndPresentationRotationPreserveScanAndGeometry() throws {
        for rotation in [90, 180, 270] {
            let bytes = try geometryFixture(rotation: rotation)
            attach(bytes, "T065-geometry-source-\(rotation)")
            let input = try recognize(bytes, mode: .searchable)
            try assertGeometryObservations(input, rotation: rotation)
            let result = try compose(input)
            let output = try XCTUnwrap(result.bytes)
            attach(output, "T065-geometry-searchable-\(rotation)")

            XCTAssertNil(result.loss)
            try assertSavedGeometry(output, rotation: rotation)
            try assertText(output, contains: [old, other], absent: [replacement])
            XCTAssertEqual(try imageSamples(output), try imageSamples(bytes))
            XCTAssertEqual(try render(output, 0), try render(bytes, 0))
            try assertUnselected(bytes, output)
        }
    }

    func testEditableFractionalCropAndRotate90RequiresReviewThenSavesVisibleNativeEdit() throws {
        let bytes = try geometryFixture(rotation: 90)
        attach(bytes, "T065-geometry-editable-source-90")
        let input = try recognize(bytes, mode: .editable)
        try assertGeometryObservations(input, rotation: 90)
        let pending = try compose(input)
        XCTAssertNil(pending.bytes)
        let loss = try XCTUnwrap(pending.loss)
        XCTAssertTrue(loss.disclosure.contains("Every original mark"))
        XCTAssertEqual(loss.regions.map(\.pageOrdinal), [0, 0])
        for region in loss.regions {
            let box = region.bounds
            XCTAssertTrue(geometryCrop.contains(CGRect(x: box.x, y: box.y, width: box.width, height: box.height)))
        }

        let output = try XCTUnwrap(try compose(input, consent: loss).bytes)
        attach(output, "T065-geometry-editable-90")
        try assertSavedGeometry(output, rotation: 90)
        try assertText(output, contains: [old, other], absent: [replacement])
        XCTAssertEqual(try visibleLines(output), Set([old, other]))
        XCTAssertTrue(try imageSamples(bytes).contains { $0 < 160 })
        let cleared = try imageSamples(output)
        XCTAssertEqual(cleared.count, width * height * 4)
        XCTAssertTrue(cleared.allSatisfy { $0 == 255 })
        try assertUnselected(bytes, output)

        let edited = try LDUPdfNativeStage.editOCRTextForQualification(output, old: old, replacement: replacement)
        attach(edited, "T065-geometry-edited-90")
        try assertSavedGeometry(edited, rotation: 90)
        try assertText(edited, contains: [replacement, other], absent: [old])
        XCTAssertEqual(try visibleLines(edited), Set([replacement, other]))
        XCTAssertNotEqual(try render(output, 0), try render(edited, 0))
        XCTAssertEqual(try imageSamples(edited), cleared)
        try assertUnselected(output, edited)
    }

    func testEditableFractionalCropPreservesOffCropCanaryAfterConsent() throws {
        let bytes = try geometryFixture(rotation: 90, canaryColumns: 4..<12)
        attach(bytes, "T065-crop-canary-source")
        let input = try recognize(bytes, mode: .editable)
        try assertGeometryObservations(input, rotation: 90)
        let source = try imageSamples(bytes)
        XCTAssertEqual(source.count, width * height * 4)
        for row in 80..<88 {
            let start = row * width * 2 + 4
            XCTAssertEqual(Array(source[start..<(start + 8)]), Array(repeating: UInt8(37), count: 8))
        }

        let pending = try compose(input)
        XCTAssertNil(pending.bytes)
        let loss = try XCTUnwrap(pending.loss)
        XCTAssertEqual(loss.regions.map(\.pageOrdinal), [0, 0])
        let regions = loss.regions.map {
            CGRect(x: $0.bounds.x, y: $0.bounds.y, width: $0.bounds.width, height: $0.bounds.height)
        }
        XCTAssertTrue(regions.allSatisfy { geometryCrop.contains($0) })
        let output = try XCTUnwrap(try compose(input, consent: loss).bytes)
        attach(output, "T065-crop-canary-composed")
        try assertSavedGeometry(output, rotation: 90)

        var expected = source
        for offset in source.indices {
            let row = offset / (width * 2), column = offset % (width * 2)
            let center = CGPoint(x: (Double(column) + 0.5) / 2,
                                 y: Double(height) - (Double(row) + 0.5) / 2)
            if regions.contains(where: { $0.contains(center) }) {
                expected[offset] = 255
            }
        }
        XCTAssertNotEqual(expected, source)
        XCTAssertEqual(try imageSamples(output), expected)

        // Sample 26 spans x=13...13.5, crossing the x=13.25 crop edge.
        // A tiny uncovered mark can pass Vision's heuristic but not this audit.
        let edge = try recognize(geometryFixture(rotation: 90, canaryColumns: 26..<27), mode: .editable)
        try assertGeometryObservations(edge, rotation: 90)
        XCTAssertEqual(try imageSamples(edge.bytes)[80 * width * 2 + 26], 37)
        assertError(.fidelityRequiresReview) { try compose(edge) }
    }

    func testTranslatedMediaBoxSupportsBothOCRModes() throws {
        let origin = CGPoint(x: -40.5, y: 23.25)
        let crop = geometryCrop.offsetBy(dx: origin.x, dy: origin.y)
        let bytes = try translatedGeometryFixture(origin: origin)
        attach(bytes, "T065-translated-source")
        try assertSavedGeometry(bytes, rotation: 90, origin: origin)

        let source = try imageSamples(bytes)
        XCTAssertEqual(source.count, width * height * 4)
        for row in 80..<88 {
            let start = row * width * 2 + 4
            XCTAssertEqual(Array(source[start..<(start + 8)]), Array(repeating: UInt8(37), count: 8))
        }

        let searchable = try recognize(bytes, mode: .searchable)
        try assertGeometryObservations(searchable, rotation: 90, origin: origin)
        let editable = try recognize(bytes, mode: .editable)
        try assertGeometryObservations(editable, rotation: 90, origin: origin)

        let searchResult = try compose(searchable)
        let searchOutput = try XCTUnwrap(searchResult.bytes)
        attach(searchOutput, "T065-translated-searchable")
        XCTAssertNil(searchResult.loss)
        try assertSavedGeometry(searchOutput, rotation: 90, origin: origin)
        try assertText(searchOutput, contains: [old, other], absent: [replacement])
        XCTAssertEqual(try imageSamples(searchOutput), source)
        XCTAssertEqual(try render(searchOutput, 0), try render(bytes, 0))
        try assertUnselected(bytes, searchOutput)

        let pending = try compose(editable)
        XCTAssertNil(pending.bytes)
        let loss = try XCTUnwrap(pending.loss)
        XCTAssertTrue(loss.disclosure.contains("Every original mark"))
        XCTAssertEqual(loss.regions.map(\.pageOrdinal), [0, 0])
        let regions = loss.regions.map {
            CGRect(x: $0.bounds.x, y: $0.bounds.y, width: $0.bounds.width, height: $0.bounds.height)
        }
        XCTAssertTrue(regions.allSatisfy { crop.contains($0) })

        let editOutput = try XCTUnwrap(try compose(editable, consent: loss).bytes)
        attach(editOutput, "T065-translated-editable")
        try assertSavedGeometry(editOutput, rotation: 90, origin: origin)
        try assertText(editOutput, contains: [old, other], absent: [replacement])
        XCTAssertEqual(try visibleLines(editOutput, clip: crop), Set([old, other]))
        XCTAssertNotEqual(try render(editOutput, 0), try render(bytes, 0))
        try assertUnselected(bytes, editOutput)

        var expected = source
        for offset in source.indices {
            let row = offset / (width * 2), column = offset % (width * 2)
            let center = CGPoint(x: origin.x + (CGFloat(column) + 0.5) / 2,
                                 y: origin.y + CGFloat(height) - (CGFloat(row) + 0.5) / 2)
            if regions.contains(where: { $0.contains(center) }) {
                expected[offset] = 255
            }
        }
        XCTAssertNotEqual(expected, source)
        XCTAssertEqual(try imageSamples(editOutput), expected)
    }

    func testTranslatedMediaBoxRefusesMismatchedCarrier() throws {
        let origin = CGPoint(x: -40.5, y: 23.25)
        let bytes = try translatedGeometryFixture(origin: origin, imageOffsetX: 0.5)
        try assertSavedGeometry(bytes, rotation: 90, origin: origin)
        for mode in [OCRMode.searchable, .editable] {
            let input = try recognize(bytes, mode: mode)
            let page = try XCTUnwrap(input.report.pages.first)
            XCTAssertEqual(input.report.status, .observationsReady)
            XCTAssertEqual(page.status, .recognized)
            XCTAssertEqual(page.lines.map(\.text).sorted(), [old, other])
            assertError(.fidelityRequiresReview) { try compose(input) }
        }
    }

    func testEditableFractionalCropRefusesOutwardPixelAlignmentAcrossCropEdge() throws {
        let input = try recognize(geometryFixture(rotation: 90), mode: .editable)
        try assertGeometryObservations(input, rotation: 90)
        let original = try XCTUnwrap(input.report.pages.first)
        let line = try XCTUnwrap(original.lines.first)
        let quad = line.quad
        let step = 0.5
        XCTAssertEqual(geometryCrop.minX, 13.25)

        // Perturb one Vision quad locally to isolate rounding at the crop edge.
        for (minX, paddedLeft, alignedLeft) in [(16.375, 13.375, 13.0), (16.625, 13.625, 13.5)] {
            XCTAssertEqual(minX - 3, paddedLeft) // compositor margin is three PDF points
            XCTAssertGreaterThan(paddedLeft, Double(geometryCrop.minX))
            XCTAssertEqual(floor(paddedLeft / step) * step, alignedLeft)
            let changed = VisionOCRService.Line(text: line.text, confidence: line.confidence, quad: .init(
                lowerLeft: .init(x: minX, y: quad.lowerLeft.y), lowerRight: quad.lowerRight,
                upperRight: quad.upperRight, upperLeft: .init(x: minX, y: quad.upperLeft.y)))
            let page = VisionOCRService.Page(pageID: original.pageID, sourceOrdinal: original.sourceOrdinal,
                geometry: original.geometry, status: original.status,
                lines: [changed] + Array(original.lines.dropFirst()),
                reviewReasons: original.reviewReasons, failure: original.failure)
            let report = VisionOCRService.Report(source: input.report.source, sourceSHA256: input.report.sourceSHA256,
                runtime: input.report.runtime, config: input.report.config,
                pages: input.report.pages.map { $0.pageID == page.pageID ? page : $0 }, status: input.report.status)
            if alignedLeft < Double(geometryCrop.minX) {
                assertError(.fidelityRequiresReview) { try compose(input, report: report) }
            } else {
                let pending = try compose(input, report: report)
                XCTAssertNil(pending.bytes)
                let loss = try XCTUnwrap(pending.loss)
                XCTAssertEqual(loss.regions.map(\.pageOrdinal), [0, 0])
                XCTAssertEqual(loss.regions.first?.bounds.x, alignedLeft)
            }
        }
    }

    func testUnsupportedCatalogAndNonWhiteEditablePaperRefuse() throws {
        let labelled = try recognize(fixture(catalogExtra: "/PageLabels << /Nums [0 << /P (Scan) >>] >>"), mode: .searchable)
        assertError(.fidelityRequiresReview) { try compose(labelled) }
        let gray = try recognize(fixture(paper: 0.85), mode: .editable)
        assertError(.fidelityRequiresReview) { try compose(gray) }
    }

    func testCompositionCancellationBeforeReturnProducesNoBytes() throws {
        let input = try recognize(fixture(), mode: .searchable)
        for target in [OCRCompositor.Checkpoint.admission, .page(0), .verification, .beforeReturn] {
            var reached = false
            assertError(.cancelled) {
                try compose(input) {
                    if $0 == target { reached = true }
                    return reached
                }
            }
            XCTAssertTrue(reached)
        }
    }

    private struct Input {
        let bytes: Data
        let source: OperationSourceBinding
        let manifest: PageManifest
        let report: VisionOCRService.Report
    }

    private var geometryCrop: CGRect {
        CGRect(x: 13.25, y: 17.375, width: 287.375, height: 130.875)
    }

    private func geometryFixture(rotation: Int, canaryColumns: Range<Int>? = nil) throws -> Data {
        try fixture(pageExtra: "/CropBox [13.25 17.375 300.625 148.25] /Rotate \(rotation)",
                    canaryColumns: canaryColumns)
    }

    private func translatedGeometryFixture(origin: CGPoint, imageOffsetX: CGFloat = 0) throws -> Data {
        let crop = geometryCrop.offsetBy(dx: origin.x, dy: origin.y)
        return try fixture(pageExtra: "/CropBox [\(crop.minX) \(crop.minY) \(crop.maxX) \(crop.maxY)] /Rotate 90",
                           canaryColumns: 4..<12, mediaOrigin: origin, imageOffsetX: imageOffsetX)
    }

    private func assertGeometryObservations(_ input: Input, rotation: Int, origin: CGPoint = .zero) throws {
        let page = try XCTUnwrap(input.report.pages.first)
        XCTAssertEqual(input.report.status, .observationsReady, "\(page.status): \(page.reviewReasons)")
        XCTAssertEqual(page.status, .recognized)
        let crop = geometryCrop.offsetBy(dx: origin.x, dy: origin.y)
        XCTAssertEqual(page.geometry, PageGeometry(
            mediaBox: .init(x: Double(origin.x), y: Double(origin.y), width: Double(width), height: Double(height)),
            cropBox: .init(x: Double(crop.minX), y: Double(crop.minY),
                           width: Double(crop.width), height: Double(crop.height)),
            rotationDegrees: rotation))
        XCTAssertEqual(page.lines.map(\.text).sorted(), [old, other])
        for line in page.lines {
            let quad = line.quad
            let baseline = line.text == old ? 110.0 : 66.0
            let corners = [quad.lowerLeft, quad.lowerRight, quad.upperRight, quad.upperLeft]
            XCTAssertTrue(corners.allSatisfy { crop.contains(CGPoint(x: $0.x, y: $0.y)) })
            // The fixture paints these baselines directly in unrotated PDF space.
            XCTAssertEqual(quad.lowerLeft.x, 40 + Double(origin.x), accuracy: 8)
            XCTAssertEqual(quad.lowerLeft.y, baseline + Double(origin.y), accuracy: 8)
            XCTAssertEqual(quad.lowerRight.y, quad.lowerLeft.y, accuracy: 0.25)
            XCTAssertEqual(quad.upperLeft.x, quad.lowerLeft.x, accuracy: 0.25)
            XCTAssertGreaterThan(quad.lowerRight.x, quad.lowerLeft.x)
            XCTAssertGreaterThan(quad.upperLeft.y, quad.lowerLeft.y)
        }
    }

    private func assertSavedGeometry(_ bytes: Data, rotation: Int, origin: CGPoint = .zero) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        let fields = try XCTUnwrap(document.page(at: 1)?.dictionary)
        let crop = geometryCrop.offsetBy(dx: origin.x, dy: origin.y)
        let media = CGRect(origin: origin, size: CGSize(width: width, height: height))
        for (key, expected) in [
            ("MediaBox", [media.minX, media.minY, media.maxX, media.maxY]),
            ("CropBox", [crop.minX, crop.minY, crop.maxX, crop.maxY])
        ] {
            var value: CGPDFArrayRef?
            XCTAssertTrue(CGPDFDictionaryGetArray(fields, key, &value))
            let array = try XCTUnwrap(value)
            XCTAssertEqual(CGPDFArrayGetCount(array), expected.count)
            for (index, coordinate) in expected.enumerated() {
                var actual: CGPDFReal = 0
                XCTAssertTrue(CGPDFArrayGetNumber(array, index, &actual))
                XCTAssertEqual(actual, coordinate, key)
            }
        }
        var angle: CGPDFInteger = 0
        XCTAssertTrue(CGPDFDictionaryGetInteger(fields, "Rotate", &angle))
        XCTAssertEqual(Int(angle), rotation)
    }

    private func recognize(_ bytes: Data, mode: OCRMode, dpi: Double = 144, language: String = "en-US",
                           revision: Int = VNRecognizeTextRequest.currentRevision, selectedScanOnly: Bool = false,
                           cancel: (VisionOCRService.Checkpoint) -> Bool = { _ in false }) throws -> Input {
        let source = OperationSourceBinding(sessionID: .init(rawValue: UUID()), revisionID: .init(rawValue: UUID()))
        let ids = (0..<3).map { _ in PageID(rawValue: UUID()) }
        let manifest = PageManifest(pageIDs: ids)
        let pageIDs = selectedScanOnly ? [ids[0]] : [ids[0], ids[2], ids[0]]
        let config = OCRConfig(selection: .init(source: source, range: .init(pageIDs: pageIDs)),
            sourceScan: .init(resourceID: UUID(), format: .pdf,
                contentHash: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined(),
                byteCount: Int64(bytes.count)), mode: mode, languages: [language],
            recognitionRevision: revision, recognitionLevel: .accurate, rasterDPI: dpi)
        let report = try VisionOCRService.recognizeDevelopmentFixture(bytes, config: config, source: source,
            manifest: manifest, certifications: [.init(runtime: VisionOCRService.currentRuntime,
                revision: config.recognitionRevision, mode: mode, language: language)], isCancelled: cancel)
        return Input(bytes: bytes, source: source, manifest: manifest, report: report)
    }

    private func letterSkewFixture() throws -> (bytes: Data, geometry: PageGeometry, lines: [VisionOCRService.Line]) {
        let letterWidth = 612, letterHeight = 792
        let context = try XCTUnwrap(CGContext(data: nil, width: letterWidth * 2, height: letterHeight * 2,
                                              bitsPerComponent: 8, bytesPerRow: letterWidth * 2,
                                              space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: letterWidth * 2, height: letterHeight * 2))
        context.setFillColor(gray: 0, alpha: 1)
        context.scaleBy(x: 2, y: 2)
        context.textMatrix = .identity
        let font = CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        let recorded: [(text: String, x: Double, y: Double, lift: Double)] = [
            ("Quiet harbor lights", 99.92, 672.21, 1.4246492385865395),
            ("Übung macht Meister", 99.58, 623.98, 4.5111494064331055)
        ]
        let lines = try recorded.map { sample in
            let attributed = try XCTUnwrap(CFAttributedStringCreate(nil, sample.text as CFString,
                                                                   [kCTFontAttributeName: font] as CFDictionary))
            let textLine = CTLineCreateWithAttributedString(attributed)
            let ink = CTLineGetBoundsWithOptions(textLine, .useGlyphPathBounds)
            let run = Double(ink.width) + 2, height = Double(ink.height) + 2
            let slope = sample.lift / run
            context.saveGState()
            context.translateBy(x: sample.x, y: sample.y)
            context.rotate(by: atan(slope))
            context.textPosition = CGPoint(x: 1 - ink.minX, y: 1 - ink.minY)
            CTLineDraw(textLine, context)
            context.restoreGState()
            return VisionOCRService.Line(text: sample.text, confidence: 1,
                quad: skewQuad(x: sample.x, y: sample.y, run: run, lift: sample.lift,
                               height: height, slant: height * slope))
        }
        let samples = Data(bytes: try XCTUnwrap(context.data), count: letterWidth * letterHeight * 4)
        let bytes = try fixture(pageExtra: "/CropBox [80 550 580 760]",
                                selectedRaster: (letterWidth, letterHeight, samples))
        let geometry = PageGeometry(mediaBox: .init(x: 0, y: 0, width: 612, height: 792),
                                    cropBox: .init(x: 80, y: 550, width: 500, height: 210), rotationDegrees: 0)
        return (bytes, geometry, lines)
    }

    private func paddingOverlapInput(
        lowerY: Double = 79.25, mark: (column: Int, row: Int, value: UInt8)? = nil, reverse: Bool = false
    ) throws -> Input {
        let rasterWidth = width * 2
        var samples = Data(repeating: 255, count: rasterWidth * height * 2)
        for (rows, columns) in [(88..<108, 134..<326), (132..<154, 132..<352)] {
            for row in rows {
                let start = row * rasterWidth + columns.lowerBound
                samples.replaceSubrange(start..<(start + columns.count),
                                        with: repeatElement(UInt8(0), count: columns.count))
            }
        }
        if let mark { samples[mark.row * rasterWidth + mark.column] = mark.value }
        let bounds = PDFRect(x: 0, y: 0, width: Double(width), height: Double(height))
        let geometry = PageGeometry(mediaBox: bounds, cropBox: bounds, rotationDegrees: 0)
        let lines: [VisionOCRService.Line] = [
            .init(text: "Upper padding line", confidence: 1,
                  quad: skewQuad(x: 60.25, y: 102.25, run: 120, lift: 0, height: 16, slant: 0)),
            .init(text: "Lower padding line", confidence: 1,
                  quad: skewQuad(x: 59.75, y: lowerY, run: 135, lift: 0, height: 18, slant: 0))
        ]
        let bytes = try fixture(selectedRaster: (width, height, samples))
        return skewInput(bytes, geometry: geometry, lines: reverse ? Array(lines.reversed()) : lines, mode: .editable)
    }

    private func skewQuad(x: Double, y: Double, run: Double, lift: Double, height: Double, slant: Double) -> PDFQuad {
        .init(lowerLeft: .init(x: x, y: y), lowerRight: .init(x: x + run, y: y + lift),
              upperRight: .init(x: x + run - slant, y: y + lift + height), upperLeft: .init(x: x - slant, y: y + height))
    }

    private func skewInput(_ bytes: Data, geometry: PageGeometry, lines: [VisionOCRService.Line], mode: OCRMode) -> Input {
        let source = OperationSourceBinding(sessionID: .init(rawValue: UUID()), revisionID: .init(rawValue: UUID()))
        let ids = (0..<3).map { _ in PageID(rawValue: UUID()) }
        let manifest = PageManifest(pageIDs: ids)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let config = OCRConfig(selection: .init(source: source, range: .init(pageIDs: [ids[0]])),
            sourceScan: .init(resourceID: UUID(), format: .pdf, contentHash: digest, byteCount: Int64(bytes.count)),
            mode: mode, languages: ["en-US"], recognitionRevision: VNRecognizeTextRequest.currentRevision,
            recognitionLevel: .accurate, rasterDPI: 144)
        let report = VisionOCRService.Report(source: source, sourceSHA256: digest, runtime: VisionOCRService.currentRuntime,
            config: config, pages: [.init(pageID: ids[0], sourceOrdinal: 0, geometry: geometry,
                                         status: .recognized, lines: lines, reviewReasons: [], failure: nil)],
            status: .observationsReady)
        return Input(bytes: bytes, source: source, manifest: manifest, report: report)
    }

    private func compose(_ input: Input, bytes: Data? = nil, source: OperationSourceBinding? = nil,
                         manifest: PageManifest? = nil, report: VisionOCRService.Report? = nil,
                         consent: OCRCompositor.Loss? = nil,
                         cancel: @escaping (OCRCompositor.Checkpoint) -> Bool = { _ in false }) throws -> OCRCompositor.Result {
        try OCRCompositor.compose(bytes ?? input.bytes, source: source ?? input.source,
            manifest: manifest ?? input.manifest, report: report ?? input.report, accepting: consent, isCancelled: cancel)
    }

    private func assertError(_ code: OperationErrorCode, file: StaticString = #filePath, line: UInt = #line,
                             _ action: () throws -> OCRCompositor.Result) {
        XCTAssertThrowsError(try action(), file: file, line: line) {
            XCTAssertEqual(($0 as? OperationError)?.code, code, file: file, line: line)
        }
    }

    private enum ScanResources {
        case direct, indirect, inherited
    }

    private enum ScanSegments {
        case singleStream, segmented, indirect, extraPaint
    }

    private func fixture(blank: Bool = false, mixed: Bool = false, paper: CGFloat = 1,
                         catalogExtra: String = "", pageExtra: String = "", phrases: [String]? = nil,
                         rgb: Bool = false, canaryColumns: Range<Int>? = nil,
                         mediaOrigin: CGPoint? = nil, imageOffsetX: CGFloat = 0,
                         sharedRaster: Bool = false, scanResources: ScanResources = .direct,
                         scanSegments: ScanSegments = .singleStream,
                         selectedRaster: (width: Int, height: Int, samples: Data)? = nil) throws -> Data {
        let width = selectedRaster?.width ?? self.width, height = selectedRaster?.height ?? self.height
        var selected = try selectedRaster?.samples ?? scan(blank ? [] : (phrases ?? [old, other]), paper: paper)
        if let canaryColumns {
            for row in 80..<88 {
                let start = row * width * 2 + canaryColumns.lowerBound
                selected.replaceSubrange(start..<(start + canaryColumns.count),
                                         with: repeatElement(UInt8(37), count: canaryColumns.count))
            }
        }
        let unselected = try selectedRaster?.samples ?? scan(["Unselected scan 271828"], paper: 1)
        func bytes(_ s: String) -> Data { Data(s.utf8) }
        func stream(_ payload: Data, _ entries: String = "") -> Data {
            bytes("<< /Length \(payload.count) \(entries) >>\nstream\n") + payload + bytes("\nendstream")
        }
        let image = "/Type /XObject /Subtype /Image /Width \(width * 2) /Height \(height * 2) /ColorSpace /\(rgb ? "DeviceRGB" : "DeviceGray") /BitsPerComponent 8"
        let paint = "q \(width) 0 0 \(height) 0 0 cm /Scan Do Q"
        var selectedMediaBox = "0 0 \(width) \(height)"
        var selectedTransform = "q \(width) 0 0 \(height) 0 0 cm"
        if let origin = mediaOrigin {
            selectedMediaBox = "\(origin.x) \(origin.y) \(origin.x + CGFloat(width)) \(origin.y + CGFloat(height))"
            selectedTransform = "q \(width) 0 0 \(height) \(origin.x + imageOffsetX) \(origin.y) cm"
        }
        let mixedPaint = mixed ? " BT /F1 15 Tf 1 0 0 1 40 20 Tm (Native token) Tj ET" : ""
        let mixedFont = mixed ? "/Font << /F1 11 0 R >>" : ""
        let isSegmented = scanSegments != .singleStream
        let contentArray = "[6 0 R 13 0 R 14 0 R]"
        let selectedContents = scanSegments == .indirect ? "15 0 R" : isSegmented ? contentArray : "6 0 R"
        let unselectedContents = scanSegments == .indirect ? "15 0 R" : "7 0 R"
        let selectedPaint = isSegmented ? "\(selectedTransform)\n" : "\(selectedTransform) /Scan Do Q\(mixedPaint)"
        let parentResources: String
        let selectedResources: String
        let unselectedResources: String
        switch scanResources {
        case .direct:
            parentResources = ""
            selectedResources = "/Resources << /XObject << /Scan 9 0 R >> \(mixedFont) >> "
            unselectedResources = " /Resources << /XObject << /Scan \(sharedRaster ? 9 : 10) 0 R >> >>"
        case .indirect:
            parentResources = ""
            selectedResources = "/Resources 13 0 R "
            unselectedResources = " /Resources 13 0 R"
        case .inherited:
            parentResources = " /Resources 13 0 R"
            selectedResources = ""
            unselectedResources = ""
        }
        var objects = [
            bytes("<< /Type /Catalog /Pages 2 0 R \(catalogExtra) >>"),
            bytes("<< /Type /Pages /Count 3 /Kids [3 0 R 4 0 R 5 0 R]\(parentResources) >>"),
            bytes("<< /Type /Page /Parent 2 0 R /MediaBox [\(selectedMediaBox)] /Contents \(selectedContents) \(selectedResources)\(pageExtra) >>"),
            bytes("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Contents \(unselectedContents)\(unselectedResources) >>"),
            bytes("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Contents 8 0 R /Resources << /Font << /F1 11 0 R >> >> >>"),
            stream(bytes(selectedPaint)), stream(bytes(paint)),
            stream(bytes("BT /F1 18 Tf 1 0 0 1 40 110 Tm (Already digital 314159) Tj ET")),
            stream(rgb ? Data(selected.flatMap { [$0, $0, $0] }) : selected, image),
            stream(rgb ? Data(unselected.flatMap { [$0, $0, $0] }) : unselected, image),
            bytes("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"),
            bytes("<< /Title (T065 synthetic scan) /Author (LDUPdf fixture) >>")
        ]
        if isSegmented {
            objects.append(stream(bytes(" /Scan Do\n")))
            let closingPaint = scanSegments == .extraPaint ? " /Scan Do Q\n" : " Q\n"
            objects.append(stream(bytes(closingPaint)))
            if scanSegments == .indirect { objects.append(bytes(contentArray)) }
        }
        if scanResources != .direct {
            // Both scan pages resolve the same image through a single alias.
            objects.append(bytes("<< /XObject 14 0 R \(mixedFont) >>"))
            objects.append(bytes("<< /Scan 9 0 R >>"))
        }
        var pdf = bytes("%PDF-1.4\n%fixture\n")
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf += bytes("\(index + 1) 0 obj\n") + object + bytes("\nendobj\n")
        }
        let xref = pdf.count
        pdf += bytes("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n")
        for offset in offsets { pdf += bytes(String(format: "%010d 00000 n \n", offset)) }
        pdf += bytes("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 12 0 R /ID [<0123456789abcdef> <0123456789abcdef>] >>\nstartxref\n\(xref)\n%%EOF\n")
        return pdf
    }

    private func bitmap() throws -> CGContext {
        try XCTUnwrap(CGContext(data: nil, width: width * 2, height: height * 2, bitsPerComponent: 8,
            bytesPerRow: width * 2, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
    }

    private func scan(_ lines: [String], paper: CGFloat) throws -> Data {
        let context = try bitmap()
        context.scaleBy(x: 2, y: 2)
        context.setFillColor(gray: paper, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(gray: 0, alpha: 1)
        let font = CTFontCreateWithName("Helvetica" as CFString, 20, nil)
        for (index, text) in lines.enumerated() {
            let attrs = [kCTFontAttributeName: font] as CFDictionary
            let string = CFAttributedStringCreate(nil, text as CFString, attrs)!
            context.textPosition = CGPoint(x: 40, y: 110 - index * 44)
            CTLineDraw(CTLineCreateWithAttributedString(string), context)
        }
        return Data(bytes: try XCTUnwrap(context.data), count: width * height * 4)
    }

    private func renderedBitmap(_ data: Data, _ index: Int, clip: CGRect? = nil) throws -> CGContext {
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        let page = try XCTUnwrap(document.page(at: index + 1))
        let context = try bitmap()
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width * 2, height: height * 2))
        context.scaleBy(x: 2, y: 2)
        let origin = page.getBoxRect(.mediaBox).origin
        context.translateBy(x: -origin.x, y: -origin.y)
        if let clip { context.clip(to: clip) }
        context.drawPDFPage(page)
        return context
    }

    private func render(_ data: Data, _ index: Int) throws -> Data {
        let context = try renderedBitmap(data, index)
        return Data(bytes: try XCTUnwrap(context.data), count: width * height * 4)
    }

    private func imageSamples(_ data: Data, _ index: Int = 0) throws -> Data {
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        let page = try XCTUnwrap(document.page(at: index + 1))
        let fields = try XCTUnwrap(page.dictionary)
        var resources: CGPDFDictionaryRef?, images: CGPDFDictionaryRef?
        var hasResources = CGPDFDictionaryGetDictionary(fields, "Resources", &resources)
        if !hasResources {
            // The inherited fixture stores its scan resources on the immediate Pages node.
            var parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(fields, "Parent", &parent), let parent {
                hasResources = CGPDFDictionaryGetDictionary(parent, "Resources", &resources)
            }
        }
        XCTAssertTrue(hasResources)
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &images))
        let objects = try XCTUnwrap(images)
        XCTAssertEqual(CGPDFDictionaryGetCount(objects), 1)
        var image: CGPDFStreamRef?
        CGPDFDictionaryApplyFunction(objects, { _, object, context in
            guard let context else { return }
            _ = CGPDFObjectGetValue(object, .stream, context)
        }, &image)
        var format = CGPDFDataFormat.raw
        let samples = try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(image), &format))
        XCTAssertEqual(format, .raw)
        return samples as Data
    }

    private func selectedContentStreams(_ data: Data) throws -> [Data] {
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider))
        let fields = try XCTUnwrap(document.page(at: 1)?.dictionary)
        var contents: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(fields, "Contents", &contents))
        let array = try XCTUnwrap(contents)
        return try (0..<CGPDFArrayGetCount(array)).map { index in
            var stream: CGPDFStreamRef?
            XCTAssertTrue(CGPDFArrayGetStream(array, index, &stream))
            var format = CGPDFDataFormat.raw
            return try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(stream), &format)) as Data
        }
    }

    private func visibleLines(_ data: Data, clip: CGRect? = nil) throws -> Set<String> {
        let context = try renderedBitmap(data, 0, clip: clip)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["en-US"]
        try VNImageRequestHandler(cgImage: try XCTUnwrap(context.makeImage())).perform([request])
        return Set((request.results ?? []).compactMap { $0.topCandidates(1).first?.string })
    }

    private func assertText(_ data: Data, contains: [String], absent: [String] = []) throws {
        let document = try XCTUnwrap(PDFDocument(data: data))
        let text = try XCTUnwrap(document.page(at: 0)?.string)
        for line in contains {
            XCTAssertEqual(text.components(separatedBy: line).count, 2)
            XCTAssertEqual(document.findString(line, withOptions: [.literal]).count, 1)
        }
        for line in absent { XCTAssertFalse(text.contains(line)) }
    }

    private func assertUnselected(_ before: Data, _ after: Data) throws {
        let beforePDF = try XCTUnwrap(PDFDocument(data: before))
        let afterPDF = try XCTUnwrap(PDFDocument(data: after))
        XCTAssertEqual(beforePDF.pageCount, afterPDF.pageCount)
        for index in [1, 2] {
            let lhs = try XCTUnwrap(beforePDF.page(at: index)), rhs = try XCTUnwrap(afterPDF.page(at: index))
            XCTAssertEqual(lhs.string, rhs.string)
            XCTAssertEqual(lhs.bounds(for: .mediaBox), rhs.bounds(for: .mediaBox))
            XCTAssertEqual(lhs.bounds(for: .cropBox), rhs.bounds(for: .cropBox))
            XCTAssertEqual(lhs.rotation, rhs.rotation)
            XCTAssertEqual(try render(before, index), try render(after, index))
        }
    }

    private func attach(_ bytes: Data, _ name: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = name + ".pdf"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attachJSON(_ value: some Encodable, _ name: String) throws {
        let attachment = XCTAttachment(data: try JSONEncoder().encode(value), uniformTypeIdentifier: "public.json")
        attachment.name = name + ".json"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
