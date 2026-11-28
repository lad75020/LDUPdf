import CoreGraphics
import CryptoKit
import Foundation
import Vision
import XCTest
@testable import LDUPdf

private let t067ScanSize = CGSize(width: 612, height: 792)
private let t067DigitalCanary = "Already digital 314159"

private struct T067Recall: Encodable {
    let hits: Int
    let missedPhrases: [String]
    let observedNonmatches: [String]
    let duplicateLines: [String]

    init(expected: [String], observed: [String]) {
        let targets = Set(expected.map { Array($0.utf16) })
        let counts = Dictionary(grouping: observed, by: { Array($0.utf16) }).mapValues(\.count)
        missedPhrases = expected.filter { counts[Array($0.utf16)] == nil }
        hits = expected.count - missedPhrases.count
        observedNonmatches = observed.filter { !targets.contains(Array($0.utf16)) }
        var recorded = Set<[UInt16]>()
        duplicateLines = observed.filter {
            let codeUnits = Array($0.utf16)
            return counts[codeUnits, default: 0] > 1 && recorded.insert(codeUnits).inserted
        }
    }

    var qualifies: Bool { hits >= 19 && duplicateLines.isEmpty }
}

private struct T067OCRCell: Encodable {
    let language: String
    let mode: OCRMode
    var certified: Bool
    var recall: T067Recall
    var minConfidence: Float?
    var pageStatus = "notObserved"
    var reviewReasons: [String] = []
    var reviewPresented: Bool?
    var visibleRecall: T067Recall?
    var error: String?
    var pass = false

    private enum CodingKeys: String, CodingKey {
        case language, mode, certified, hits, missedPhrases, observedNonmatches, duplicateLines, minConfidence
        case pageStatus, reviewReasons, reviewPresented, visibleRecall, error, pass
    }

    func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(language, forKey: .language)
        try fields.encode(mode, forKey: .mode)
        try fields.encode(certified, forKey: .certified)
        try fields.encode(recall.hits, forKey: .hits)
        try fields.encode(recall.missedPhrases, forKey: .missedPhrases)
        try fields.encode(recall.observedNonmatches, forKey: .observedNonmatches)
        try fields.encode(recall.duplicateLines, forKey: .duplicateLines)
        try fields.encode(minConfidence, forKey: .minConfidence)
        try fields.encode(pageStatus, forKey: .pageStatus)
        try fields.encode(reviewReasons, forKey: .reviewReasons)
        try fields.encodeIfPresent(reviewPresented, forKey: .reviewPresented)
        try fields.encodeIfPresent(visibleRecall, forKey: .visibleRecall)
        try fields.encodeIfPresent(error, forKey: .error)
        try fields.encode(pass, forKey: .pass)
    }
}

@MainActor private final class T067OCRReviewLog {
    var presentations: [[String]] = []
}

extension ConversionMatrixTests {
    func measureT067OCR() throws {
        let runtime = try VisionOCRService.runtimeLanguages(revision: 3)
        XCTAssertEqual(Set(runtime), Set(T067OCRGroundTruth.languages))
        var cells: [T067OCRCell] = []
        for mode in [OCRMode.searchable, .editable] {
            let certified = Set(try VisionOCRService.availableLanguages(revision: 3, mode: mode))
            for language in T067OCRGroundTruth.languages {
                let phrases = try t067Phrases(language)
                var cell = T067OCRCell(language: language, mode: mode, certified: certified.contains(language),
                                       recall: .init(expected: phrases, observed: []))
                let label = "t067-measure-\(language)-\(mode.rawValue)"
                do {
                    let bytes = try t067Scan(phrases)
                    attachT067(bytes, name: "\(label)-input.pdf")
                    let original = try inspectT067Scan(bytes)
                    let source = OperationSourceBinding(sessionID: .init(rawValue: UUID()), revisionID: .init(rawValue: UUID()))
                    let pages = (0..<3).map { _ in PageID(rawValue: UUID()) }
                    let manifest = PageManifest(pageIDs: pages)
                    let sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                    let config = OCRConfig(selection: .init(source: source, range: .init(pageIDs: [pages[0]])),
                        sourceScan: .init(resourceID: UUID(), format: .pdf, contentHash: sha, byteCount: Int64(bytes.count)),
                        mode: mode, languages: [language], recognitionRevision: 3, recognitionLevel: .accurate, rasterDPI: 144)
                    let candidate = VisionOCRService.Certification(runtime: VisionOCRService.currentRuntime,
                                                                   revision: 3, mode: mode, language: language)
                    let report = try VisionOCRService.recognizeDevelopmentFixture(bytes, config: config, source: source,
                        manifest: manifest, certifications: [candidate], isCancelled: { _ in false })
                    let page = try t067Value(report.pages.first, "No recognition page in report")
                    cell.pageStatus = page.status.rawValue
                    cell.minConfidence = page.minimumConfidence
                    cell.reviewReasons = page.reviewReasons.map(\.rawValue)
                    let initial = try OCRCompositor.compose(bytes, source: source, manifest: manifest, report: report)
                    let composed: OCRCompositor.Result
                    if mode == .editable {
                        try t067Require(initial.bytes == nil, "Editable output before loss consent")
                        let loss = try t067Value(initial.loss, "Missing editable loss disclosure")
                        try t067Require(!loss.regions.isEmpty, "Empty editable loss disclosure")
                        composed = try OCRCompositor.compose(bytes, source: source, manifest: manifest, report: report, accepting: loss)
                    } else { composed = initial }
                    let output = try t067Value(composed.bytes, "No composed PDF (recognition failure: \(String(describing: page.failure)))")
                    attachT067(output, name: "\(label)-output.pdf")
                    let readback = try T067PDFReadback(output)
                    cell.recall = .init(expected: phrases, observed: try readback.lines(0))
                    try checkT067OCRPreservation(original, readback, mode: mode)
                    try t067Require(report.pages.count == 1 && page.sourceOrdinal == 0 &&
                                    page.status != .failed && page.status != .cancelled && page.failure == nil,
                                    "Recognition did not succeed on only page 1")
                    try t067Require(cell.recall.qualifies, "Exact recall \(cell.recall.hits)/20 or duplicate text")
                    cell.pass = true
                } catch { cell.error = String(describing: error) }
                cells.append(cell)
            }
        }
        try attachT067JSON(cells, name: "t067-ocr-measurement.json")
        for cell in cells where cell.certified {
            XCTAssertTrue(cell.pass, "\(cell.language)/\(cell.mode.rawValue): \(cell.error ?? "no evidence")")
        }
    }

    func qualifyT067SignedOCR() async throws {
        let probeRoot = try t067Scratch()
        defer { try? FileManager.default.removeItem(at: probeRoot) }
        let probe = try await t067Open(t067Scan(t067Phrases("en-US")), root: probeRoot)
        let capabilities = try await OCRCoordinator(reader: probe.reader).capabilities(probe.session.sessionID, revision: probe.revision)
        try await probe.reader.close(session: probe.session.sessionID, operationID: UUID())
        let profile = capabilities.revisions.first { $0.revision == 3 }
        let modes: [(OCRMode, [String])] = [(.searchable, profile?.searchable ?? []), (.editable, profile?.editable ?? [])]
        var cells: [T067OCRCell] = []
        for (mode, languages) in modes {
            for language in languages.sorted() {
                let phrases = T067OCRGroundTruth.phrases[language] ?? []
                var cell = T067OCRCell(language: language, mode: mode, certified: true,
                                       recall: .init(expected: phrases, observed: []))
                let review = T067OCRReviewLog()
                do {
                    try t067Require(phrases.count == 20, "Certified language has no frozen ground truth")
                    let bytes = try t067Scan(phrases)
                    let original = try inspectT067Scan(bytes)
                    let root = try t067Scratch()
                    defer { try? FileManager.default.removeItem(at: root) }
                    let fixture = try await t067Open(bytes, root: root)
                    let coordinator = OCRCoordinator(reader: fixture.reader)
                    let result = try await coordinator.apply(fixture.session.sessionID, revision: fixture.revision,
                        pages: [0], mode: mode, language: language, visionRevision: 3) { lines in
                            review.presentations.append(lines)
                            return true
                        }
                    guard case .committed(let committed, let warning) = result else { throw T067EvidenceError(message: "OCR did not commit") }
                    cell.pageStatus = "committed"
                    let revision = try t067Value(committed.currentRevisionID, "Commit has no revision")
                    let current = try await fixture.reader.snapshot(session: fixture.session.sessionID)
                    try t067Require(revision != fixture.revision && revision == current.currentRevisionID && warning == nil,
                                    "OCR revision did not advance cleanly")
                    let output = root.appendingPathComponent("qualified.pdf")
                    try t067Require(!FileManager.default.fileExists(atPath: output.path), "Save As destination already exists")
                    _ = try await fixture.reader.saveCopy(session: fixture.session.sessionID, revision: revision,
                                                         selection: t067Selection(output, output: true), operationID: UUID())
                    let outputBytes = try Data(contentsOf: output)
                    attachT067(outputBytes, name: "t067-signed-\(language)-\(mode.rawValue).pdf")
                    let readback = try T067PDFReadback(outputBytes)
                    cell.recall = .init(expected: phrases, observed: try readback.lines(0))
                    if mode == .editable {
                        let request = VNRecognizeTextRequest()
                        request.revision = 3
                        request.recognitionLevel = .accurate
                        request.recognitionLanguages = [language]
                        try VNImageRequestHandler(cgImage: readback.image(0, scale: 2), options: [:]).perform([request])
                        let observations = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                        cell.visibleRecall = .init(expected: phrases, observed: observations)
                        try t067Require(cell.visibleRecall?.qualifies == true, "Visible glyphs did not meet exact recall")
                        try t067Require(review.presentations.count == 1 && review.presentations.first?.isEmpty == false,
                                        "Missing editable loss review")
                    } else { try t067Require(review.presentations.isEmpty, "Unexpected searchable review") }
                    try checkT067OCRPreservation(original, readback, mode: mode)
                    try t067Require(cell.recall.qualifies, "Exact recall \(cell.recall.hits)/20 or duplicate text")
                    try t067Require(try Data(contentsOf: fixture.source) == bytes, "OCR modified the selected source")
                    try await fixture.reader.close(session: fixture.session.sessionID, operationID: UUID())
                    cell.pass = true
                } catch { cell.error = String(describing: error) }
                cell.reviewPresented = !review.presentations.isEmpty
                cell.reviewReasons = review.presentations.flatMap { $0 }
                cells.append(cell)
            }
        }
        try attachT067JSON(cells, name: "t067-ocr-signed.json")
        XCTAssertFalse(cells.isEmpty, "No signed revision-3 certified OCR cells; qualification is intentionally RED")
        for cell in cells {
            XCTAssertTrue(cell.pass, "\(cell.language)/\(cell.mode.rawValue): \(cell.error ?? "no evidence")")
        }
    }

    func refuseT067OCR() async throws {
        let root = try t067Scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = try t067Scan(t067Phrases("en-US"))
        let fixture = try await t067Open(bytes, root: root)
        let coordinator = OCRCoordinator(reader: fixture.reader)
        let id = fixture.session.sessionID
        let capabilities = try await coordinator.capabilities(id, revision: fixture.revision)
        let revision3 = capabilities.revisions.first { $0.revision == 3 }
        let language = revision3?.searchable.first ?? revision3?.runtime.first ?? "en-US"
        let revision2Language = capabilities.revisions.first { $0.revision == 2 }?.runtime.first
        let review = T067OCRReviewLog()
        let decline: OCRCoordinator.Review = { lines in review.presentations.append(lines); return false }
        let cases: [(String, [Int], RevisionID, Int, String, OperationErrorCode)] = [
            ("out of scope", [0], fixture.revision, 3, "zh-Hans", .languageUnsupported),
            ("non-WinAnsi Latin language", [0], fixture.revision, 3, "tr-TR", .languageUnsupported),
            ("unknown revision", [0], fixture.revision, 99, language, .providerUnavailable),
            ("empty selection", [], fixture.revision, 3, language, .unsupportedContent),
            ("duplicate selection", [0, 0], fixture.revision, 3, language, .unsupportedContent),
            ("out of range", [3], fixture.revision, 3, language, .unsupportedContent),
            ("stale revision", [0], .init(rawValue: UUID()), 3, language, .revisionConflict)
        ]
        for (label, pages, revision, visionRevision, locale, code) in cases {
            await expectT067Refusal(code, label: label) {
                _ = try await coordinator.apply(id, revision: revision, pages: pages, mode: .searchable,
                                                language: locale, visionRevision: visionRevision, review: decline)
            }
            let current = try await fixture.reader.snapshot(session: id)
            XCTAssertEqual(current.currentRevisionID, fixture.revision, label)
            XCTAssertEqual(try Data(contentsOf: fixture.source), bytes, label)
        }
        XCTAssertNotNil(revision2Language, "Signed provider did not advertise any runtime revision-2 language")
        if let revision2Language {
            await expectT067Refusal(.providerUnqualified, label: "uncertified revision 2 before editable consent") {
                _ = try await coordinator.apply(id, revision: fixture.revision, pages: [0], mode: .editable,
                                                language: revision2Language, visionRevision: 2, review: decline)
            }
        }
        await expectT067Refusal(.cancelled, label: "pre-cancelled OCR") {
            _ = try await Task { @MainActor in
                withUnsafeCurrentTask { $0?.cancel() }
                return try await coordinator.apply(id, revision: fixture.revision, pages: [0], mode: .searchable,
                                                   language: language, visionRevision: 3, review: decline)
            }.value
        }
        let current = try await fixture.reader.snapshot(session: id)
        XCTAssertEqual(current.currentRevisionID, fixture.revision)
        XCTAssertEqual(try Data(contentsOf: fixture.source), bytes)
        XCTAssertTrue(review.presentations.isEmpty, "Refused OCR asked for consent")
        try await fixture.reader.close(session: id, operationID: UUID())

        let lockedRoot = try t067Scratch()
        defer { try? FileManager.default.removeItem(at: lockedRoot) }
        let locked = try t067Encrypted(locked: true)
        await expectT067Refusal(.passwordRequired, label: "locked PDF admission") {
            _ = try await t067Open(locked, root: lockedRoot)
        }
        XCTAssertEqual(try Data(contentsOf: lockedRoot.appendingPathComponent("selected.pdf")), locked)

        let encryptedRoot = try t067Scratch()
        defer { try? FileManager.default.removeItem(at: encryptedRoot) }
        let encrypted: T101HostedFixture
        do {
            encrypted = try await t067Open(locked, root: encryptedRoot, credential: try .init(password: "T067-reader-only"))
        } catch let error as OperationError {
            // Refused at admission, before any OCR: equally no commit, no consent.
            XCTAssertEqual(error.code, .unsupportedContent, "Copy-restricted admission refusal")
            XCTAssertEqual(try Data(contentsOf: encryptedRoot.appendingPathComponent("selected.pdf")), locked)
            XCTAssertTrue(review.presentations.isEmpty)
            return
        }
        let encryptedID = encrypted.session.sessionID
        await expectT067Refusal(.unsupportedContent, label: "OCR with an unlocked encrypted source") {
            _ = try await OCRCoordinator(reader: encrypted.reader).apply(encryptedID, revision: encrypted.revision,
                pages: [0], mode: .searchable, language: language, visionRevision: 3, review: decline)
        }
        let encryptedCurrent = try await encrypted.reader.snapshot(session: encryptedID)
        XCTAssertEqual(encryptedCurrent.currentRevisionID, encrypted.revision)
        XCTAssertEqual(try Data(contentsOf: encrypted.source), locked)
        XCTAssertTrue(review.presentations.isEmpty)
        try await encrypted.reader.close(session: encryptedID, operationID: UUID())
    }

    /// A confidently recognized scan in an unqualified carrier must be refused
    /// for review with no output, never reported as composed or partially done.
    func refuseT067QuartzCarrier() throws {
        let phrases = try t067Phrases("en-US")
        let bytes = try t067QuartzScan(phrases)
        let source = OperationSourceBinding(sessionID: .init(rawValue: UUID()), revisionID: .init(rawValue: UUID()))
        let pages = (0..<3).map { _ in PageID(rawValue: UUID()) }
        let manifest = PageManifest(pageIDs: pages)
        let sha = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        for mode in [OCRMode.searchable, .editable] {
            let config = OCRConfig(selection: .init(source: source, range: .init(pageIDs: [pages[0]])),
                sourceScan: .init(resourceID: UUID(), format: .pdf, contentHash: sha, byteCount: Int64(bytes.count)),
                mode: mode, languages: ["en-US"], recognitionRevision: 3, recognitionLevel: .accurate, rasterDPI: 144)
            let candidate = VisionOCRService.Certification(runtime: VisionOCRService.currentRuntime,
                                                           revision: 3, mode: mode, language: "en-US")
            let report = try VisionOCRService.recognizeDevelopmentFixture(bytes, config: config, source: source,
                manifest: manifest, certifications: [candidate], isCancelled: { _ in false })
            XCTAssertEqual(report.pages.first?.status, .recognized, "Recognition itself succeeds")
            XCTAssertThrowsError(try OCRCompositor.compose(bytes, source: source, manifest: manifest, report: report)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .fidelityRequiresReview, mode.rawValue)
            }
        }
    }

    func expectT067Refusal(_ expected: OperationErrorCode, label: String,
                           _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("\(label): expected \(expected), operation returned success") }
        catch { XCTAssertEqual((error as? OperationError)?.code, expected, "\(label): \(error)") }
    }

    private func t067Phrases(_ language: String) throws -> [String] {
        try t067Value(T067OCRGroundTruth.phrases[language], "Missing ground truth for \(language)")
    }

    /// Admitted T065 carrier representation: classic one-revision PDF, one
    /// uncompressed DeviceGray 8-bit full-MediaBox image per scan page painted by
    /// exactly `q W 0 0 H 0 0 cm /Scan Do Q`. The same glyph raster (2x, Helvetica
    /// 16, CoreText) as the Quartz fixture; only the PDF carrier differs.
    func t067Scan(_ phrases: [String]) throws -> Data {
        let width = Int(t067ScanSize.width), height = Int(t067ScanSize.height)
        func raster(_ lines: [String]) throws -> Data {
            let context = try t067Value(CGContext(data: nil, width: width * 2, height: height * 2, bitsPerComponent: 8,
                bytesPerRow: width * 2, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
                "Could not allocate gray scan")
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width * 2, height: height * 2))
            context.scaleBy(x: 2, y: 2)
            for (index, line) in lines.enumerated() {
                t067Draw(line, at: CGPoint(x: 100, y: CGFloat(700 - 24 * index)), in: context)
            }
            return Data(bytes: try t067Value(context.data, "Missing scan samples"), count: width * 2 * height * 2)
        }
        func bytes(_ s: String) -> Data { Data(s.utf8) }
        func stream(_ payload: Data, _ entries: String = "") -> Data {
            bytes("<< /Length \(payload.count) \(entries) >>\nstream\n") + payload + bytes("\nendstream")
        }
        let image = "/Type /XObject /Subtype /Image /Width \(width * 2) /Height \(height * 2) /ColorSpace /DeviceGray /BitsPerComponent 8"
        let paint = "q \(width) 0 0 \(height) 0 0 cm /Scan Do Q"
        let objects = [
            bytes("<< /Type /Catalog /Pages 2 0 R >>"),
            bytes("<< /Type /Pages /Count 3 /Kids [3 0 R 4 0 R 5 0 R] >>"),
            bytes("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Contents 6 0 R /Resources << /XObject << /Scan 9 0 R >> >> >>"),
            bytes("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Contents 7 0 R /Resources << /XObject << /Scan 10 0 R >> >> >>"),
            bytes("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Contents 8 0 R /Resources << /Font << /F1 11 0 R >> >> >>"),
            stream(bytes(paint)), stream(bytes(paint)),
            stream(bytes("BT /F1 16 Tf 1 0 0 1 100 700 Tm (\(t067DigitalCanary)) Tj ET")),
            stream(try raster(phrases), image),
            stream(try raster(["Unselected scan 271828"]), image),
            bytes("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>")
        ]
        var pdf = bytes("%PDF-1.4\n%T067 admitted scan carrier\n")
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf += bytes("\(index + 1) 0 obj\n") + object + bytes("\nendobj\n")
        }
        let xref = pdf.count
        pdf += bytes("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n")
        for offset in offsets { pdf += bytes(String(format: "%010d 00000 n \n", offset)) }
        pdf += bytes("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /ID [<0123456789abcdef> <0123456789abcdef>] >>\nstartxref\n\(xref)\n%%EOF\n")
        return pdf
    }

    /// Quartz-written scan (ICC sRGB image with alpha). Outside the qualified
    /// T065 carrier profile; kept as the honest-refusal negative.
    func t067QuartzScan(_ phrases: [String]) throws -> Data {
        try t067PDFDocument(size: t067ScanSize) { pdf, media in
            for lines in [phrases, ["Unselected scan 271828"]] {
                let bitmap = try t067Bitmap(width: 1224, height: 1584)
                bitmap.scaleBy(x: 2, y: 2)
                for (index, line) in lines.enumerated() {
                    t067Draw(line, at: CGPoint(x: 100, y: CGFloat(700 - 24 * index)), in: bitmap)
                }
                pdf.beginPDFPage(nil)
                pdf.draw(try t067Value(bitmap.makeImage(), "Could not make scanned page"), in: media)
                pdf.endPDFPage()
            }
            pdf.beginPDFPage(nil)
            t067Draw(t067DigitalCanary, at: CGPoint(x: 100, y: 700), in: pdf)
            pdf.endPDFPage()
        }
    }

    private func inspectT067Scan(_ bytes: Data) throws -> T067PDFReadback {
        let pdf = try T067PDFReadback(bytes)
        try pdf.checkSizes(Array(repeating: t067ScanSize, count: 3))
        for index in [0, 1] {
            try pdf.imageResource(index, rasterOnly: true)
            try t067Require(try T067Pixels(pdf.image(index, scale: 2)).hasInk, "Input scan is blank")
        }
        try checkT067DigitalCanary(pdf)
        return pdf
    }

    private func checkT067DigitalCanary(_ pdf: T067PDFReadback) throws {
        let lines = try pdf.lines(2).map { Array($0.utf16) }
        try t067Require(lines == [Array(t067DigitalCanary.utf16)], "Born-digital canary missing, changed, or duplicated")
    }

    private func checkT067OCRPreservation(_ original: T067PDFReadback, _ output: T067PDFReadback, mode: OCRMode) throws {
        try output.checkSizes(Array(repeating: t067ScanSize, count: 3))
        try t067Require(try output.lines(1).isEmpty, "Unselected scan unexpectedly acquired extractable text")
        try checkT067DigitalCanary(output)
        for index in mode == .searchable ? [0, 1, 2] : [1, 2] {
            let before = try T067Pixels(original.image(index, scale: 2))
            let after = try T067Pixels(output.image(index, scale: 2))
            try t067Require(before.bytes == after.bytes, "Rendered page \(index + 1) changed")
        }
    }
}
