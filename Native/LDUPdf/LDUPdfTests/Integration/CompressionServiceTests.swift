import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

final class CompressionServiceTests: XCTestCase {
    func testLosslessActuallyCompressesAndRetainsTextMetadataAndOutline() throws {
        let program = Data(("BT /F1 12 Tf 8 30 Td (Retained text) Tj ET\n" +
            String(repeating: "q 1 0 0 1 0 0 cm Q\n", count: 3000)).utf8)
        let source = Self.textPDF(program: program)
        let result = try Self.run(source)
        XCTAssertEqual(result.preview.sizeChange, .smaller)
        XCTAssertEqual(result.preview.sourceBytes, source.count)
        XCTAssertEqual(result.preview.candidateBytes, result.bytes.count)
        XCTAssertEqual(result.preview.sourceSHA256, Self.hash(source))
        XCTAssertEqual(result.preview.candidateSHA256, Self.hash(result.bytes))
        XCTAssertEqual(result.preview.pageCount, 1)
        XCTAssertEqual(result.preview.objectCount, 10)
        XCTAssertEqual(result.preview.losslesslyReencodedStreams, 1)
        XCTAssertNil(result.preview.image)
        XCTAssertEqual(try Self.readProgram(result.bytes), program)

        let document = try XCTUnwrap(PDFDocument(data: result.bytes))
        XCTAssertEqual(document.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Retained text")
        XCTAssertEqual(document.page(at: 0)?.bounds(for: .cropBox), CGRect(x: 2, y: 3, width: 96, height: 74))
        XCTAssertEqual(document.outlineRoot?.child(at: 0)?.label, "Retained outline")
        XCTAssertEqual(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Retained title")

        let before = try T035PDFSyntax(source), after = try T035PDFSyntax(result.bytes)
        XCTAssertEqual(before.trailer, after.trailer)
        // Both the encoded XMP and a physically present unreachable object
        // must survive even though neither helps draw the page.
        for id in [5, 6, 7, 8, 9, 10] {
            let ref = T035PDFReference(object: id, generation: 0)
            XCTAssertEqual(try before.object(ref), try after.object(ref))
        }

        let repeated = try Self.run(result.bytes)
        XCTAssertEqual(repeated.preview.sizeChange, .unchanged)
        XCTAssertEqual(repeated.preview.losslesslyReencodedStreams, 0)
        XCTAssertEqual(repeated.bytes, result.bytes)
    }

    func testLargerRewriteIsReportedAndOriginalProgramSurvives() throws {
        let source = Self.textPDF(program: Data("q Q\n".utf8), title: String(repeating: "B", count: 1024))
        let result = try Self.run(source)
        XCTAssertGreaterThan(result.bytes.count, source.count)
        XCTAssertEqual(result.preview.sizeChange, .larger)
        XCTAssertEqual(result.preview.losslesslyReencodedStreams, 0)
        XCTAssertEqual(try Self.readProgram(result.bytes), Data("q Q\n".utf8))
    }

    func testLossyDPIAndQualityChangeActualSamplesAndMeasuredPreview() throws {
        let pixels = Data([16, 48, 176, 208, 16, 48, 176, 208, 16, 48, 176, 208, 16, 48, 176, 208])
        let source = Self.imagePDF(width: 4, height: 4, samples: pixels)
        let high = try LossyCompressionSettings(imageQuality: 1, maximumImageDPI: 36)
        let low = try LossyCompressionSettings(imageQuality: 0, maximumImageDPI: 36)
        let fine = try Self.run(source, .lossy(high))
        let coarse = try Self.run(source, .lossy(low))

        XCTAssertEqual(try Self.readImage(fine.bytes), Data([32, 192, 32, 192]))
        XCTAssertEqual(try Self.readImage(coarse.bytes), Data([0, 255, 0, 255]))
        let fineLoss = try XCTUnwrap(fine.preview.image), coarseLoss = try XCTUnwrap(coarse.preview.image)
        XCTAssertEqual(fineLoss.sourceSize, .init(width: 4, height: 4))
        XCTAssertEqual(fineLoss.candidateSize, .init(width: 2, height: 2))
        XCTAssertEqual(fineLoss.source.samples, pixels)
        XCTAssertEqual(fineLoss.candidate.samples, try Self.readImage(fine.bytes))
        XCTAssertEqual(fineLoss.meanAbsoluteSampleError, 16)
        XCTAssertEqual(fineLoss.maximumAbsoluteSampleError, 16)
        XCTAssertEqual(fineLoss.changedSampleCount, 16)
        XCTAssertEqual(coarseLoss.meanAbsoluteSampleError, 47.5)
        XCTAssertEqual(coarseLoss.maximumAbsoluteSampleError, 79)
        XCTAssertEqual(coarse.preview.candidateBytes, coarse.bytes.count)
        XCTAssertEqual(try Self.readProgram(coarse.bytes), try Self.readProgram(source))
        XCTAssertEqual(PDFDocument(data: coarse.bytes)?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String,
                       "Image title")
    }

    func testLossyHighQualityWithinDPIReportsZeroObservedLoss() throws {
        let source = Self.imagePDF(width: 2, height: 2, samples: Data([32, 192, 64, 128]))
        let settings = try LossyCompressionSettings(imageQuality: 1, maximumImageDPI: 2400)
        let result = try Self.run(source, .lossy(settings))
        let loss = try XCTUnwrap(result.preview.image)
        XCTAssertEqual(loss.sourceSize, loss.candidateSize)
        XCTAssertEqual(loss.changedSampleCount, 0)
        XCTAssertEqual(loss.meanAbsoluteSampleError, 0)
        XCTAssertEqual(try Self.readImage(result.bytes), try Self.readImage(source))
    }

    func testLossyRGBResamplingPreservesAspectAndProducesRealFlateImage() throws {
        let triplet: [UInt8] = [91, 127, 171]
        let source = Self.imagePDF(width: 64, height: 32, samples: Data(Array(repeating: triplet, count: 64 * 32).joined()),
                                   colorSpace: "DeviceRGB")
        let settings = try LossyCompressionSettings(imageQuality: 1, maximumImageDPI: 144)
        let result = try Self.run(source, .lossy(settings))
        let loss = try XCTUnwrap(result.preview.image)
        XCTAssertEqual(loss.candidateSize, .init(width: 8, height: 4))
        XCTAssertEqual(loss.channels, 3)
        XCTAssertEqual(loss.meanAbsoluteSampleError, 0)
        XCTAssertEqual(result.preview.sizeChange, .smaller)
        XCTAssertEqual(try Self.readImage(result.bytes), Data(Array(repeating: triplet, count: 8 * 4).joined()))
        let reopened = try T035PDFSyntax(result.bytes)
        guard case .stream(let fields, _) = try reopened.object(.init(object: 5, generation: 0)) else {
            return XCTFail("Expected saved image stream")
        }
        XCTAssertEqual(fields[Data("Filter".utf8)], .name(Data("FlateDecode".utf8)))
    }

    func testLossyRefusesTextAndAnImageWithAnAdditionalPaintOperation() throws {
        let settings = try LossyCompressionSettings(imageQuality: 0.5, maximumImageDPI: 36)
        let text = Self.textPDF(program: Data("BT /F1 12 Tf (Text) Tj ET\n".utf8))
        let withVector = Self.imagePDF(width: 2, height: 2, samples: Data([32, 192, 64, 128]),
                                       extraProgram: "0 0 1 1 re f\n")
        for source in [text, withVector] {
            XCTAssertThrowsError(try Self.run(source, .lossy(settings))) {
                XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
            }
        }
    }

    func testReadbackRefusesIndependentlyAuthoredMetadataOrProgramLoss() throws {
        let program = Data("q Q\n".utf8)
        let source = Self.textPDF(program: program)
        let candidates = [
            Self.textPDF(program: program, title: "Different title"),
            Self.textPDF(program: Data("q 0 0 1 1 re f Q\n".utf8)),
        ]
        for candidate in candidates {
            XCTAssertThrowsError(try Self.verify(source, candidate, .lossless)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .verificationFailed)
            }
        }
    }

    func testReadbackRefusesCandidateWithCorrectDimensionsButWrongSampleTransform() throws {
        let source = Self.imagePDF(width: 4, height: 4, samples: Data(repeating: 60, count: 16))
        let wrong = Self.imagePDF(width: 2, height: 2, samples: Data(repeating: 200, count: 4))
        let settings = try LossyCompressionSettings(imageQuality: 1, maximumImageDPI: 36)
        XCTAssertThrowsError(try Self.verify(source, wrong, .lossy(settings))) {
            XCTAssertEqual(($0 as? OperationError)?.code, .verificationFailed)
        }
    }

    func testBindingOutputBudgetAndMidOperationCancellation() throws {
        let source = Self.textPDF(program: Data(String(repeating: "q Q\n", count: 1000).utf8))
        XCTAssertThrowsError(try Self.run(source, hash: String(repeating: "0", count: 64))) {
            XCTAssertEqual(($0 as? OperationError)?.code, .sourceChanged)
        }
        XCTAssertThrowsError(try Self.run(source, byteLimit: 128)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }

        // The first safe point supplies entry cancellation. This control arms a
        // later point so the request enters the bounded structural work.
        var checkpoints = 0
        XCTAssertThrowsError(try Self.run(source, safePoint: {
            checkpoints += 1
            if checkpoints == 20 { throw OperationError(code: .cancelled) }
        })) {
            XCTAssertEqual(($0 as? OperationError)?.code, .cancelled)
        }
        XCTAssertEqual(checkpoints, 20)
        XCTAssertEqual(try Self.readProgram(source), Data(String(repeating: "q Q\n", count: 1000).utf8))
    }

    private static func run(_ source: Data, _ settings: CompressionSettings = .lossless,
                            hash: String? = nil, byteLimit: Int64 = 8 * 1024 * 1024,
                            safePoint: @escaping () throws -> Void = {}) throws -> CompressionService.Product {
        let revision = RevisionBinding(revisionID: RevisionID(rawValue: UUID()), contentHash: hash ?? Self.hash(source))
        return try NativeExecutionLane.queue.sync {
            try CompressionService.execute(source, request: .init(revisionID: revision.revisionID, settings: settings),
                revision: revision, byteLimit: byteLimit, safePoint: safePoint)
        }
    }

    private static func verify(_ source: Data, _ candidate: Data, _ settings: CompressionSettings) throws {
        try NativeExecutionLane.queue.sync {
            let original = try CompressionDocument(source, safePoint: {})
            _ = try CompressionVerifier.check(source: original, sourceBytes: source, candidate: candidate,
                settings: settings, safePoint: {})
        }
    }

    private static func readProgram(_ pdf: Data) throws -> Data {
        let doc = try cgDocument(pdf)
        let page = try XCTUnwrap(doc.page(at: 1))
        return try withExtendedLifetime(doc) {
            try rawStream(try XCTUnwrap(page.dictionary), "Contents")
        }
    }

    private static func readImage(_ pdf: Data) throws -> Data {
        let doc = try cgDocument(pdf)
        return try withExtendedLifetime(doc) {
            let page = try XCTUnwrap(doc.page(at: 1))
            let dictionary = try XCTUnwrap(page.dictionary)
            var resources: CGPDFDictionaryRef?, xobjects: CGPDFDictionaryRef?
            XCTAssertTrue(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources))
            XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &xobjects))
            return try rawStream(try XCTUnwrap(xobjects), "Im0")
        }
    }

    private static func rawStream(_ dictionary: CGPDFDictionaryRef, _ key: String) throws -> Data {
        var stream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
        XCTAssertTrue(CGPDFDictionaryGetStream(dictionary, key, &stream))
        let data = try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(stream), &format)) as Data
        XCTAssertEqual(format, .raw)
        return data
    }

    private static func cgDocument(_ pdf: Data) throws -> CGPDFDocument {
        try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: pdf as CFData))))
    }

    private static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    // Independent fixture authoring. The service writer never supplies these
    // offsets, dictionaries, metadata or candidate negative controls.
    private static func textPDF(program: Data, title: String = "Retained title") -> Data {
        pdf([
            ascii("<< /Type /Catalog /Pages 2 0 R /Metadata 7 0 R /Outlines 8 0 R >>"),
            ascii("<< /Type /Pages /Count 1 /Kids [3 0 R] >>"),
            ascii("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 80] /CropBox [2 3 98 77] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>"),
            stream(program),
            ascii("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"),
            ascii("<< /Title (\(title)) /Author (Source author) /Custom 5.00000000000001 >>"),
            stream(ascii("<x:xmpmeta xmlns:x='adobe:ns:meta/'></x:xmpmeta>"), fields: "/Type /Metadata /Subtype /XML"),
            ascii("<< /Type /Outlines /Count 1 /First 9 0 R /Last 9 0 R >>"),
            ascii("<< /Title (Retained outline) /Parent 8 0 R /Dest [3 0 R /Fit] >>"),
            ascii("<< /Note (Unreferenced retained object) >>"),
        ], trailer: "/Info 6 0 R /ID [<00112233> <44556677>]")
    }

    static func imagePDF(width: Int, height: Int, samples: Data, extraProgram: String = "",
                         colorSpace: String = "DeviceGray") -> Data {
        pdf([
            ascii("<< /Type /Catalog /Pages 2 0 R >>"),
            ascii("<< /Type /Pages /Count 1 /Kids [3 0 R] >>"),
            ascii("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 4 4] /Resources << /XObject << /Im0 5 0 R >> >> /Contents 4 0 R >>"),
            stream(ascii("q 4 0 0 4 0 0 cm /Im0 Do Q\n" + extraProgram)),
            stream(samples, fields: "/Type /XObject /Subtype /Image /Width \(width) /Height \(height) /ColorSpace /\(colorSpace) /BitsPerComponent 8"),
            ascii("<< /Title (Image title) >>"),
        ], trailer: "/Info 6 0 R")
    }

    private static func pdf(_ objects: [Data], trailer: String) -> Data {
        var output = ascii("%PDF-1.4\n")
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(output.count)
            output.append(ascii("\(index + 1) 0 obj\n"))
            output.append(object)
            output.append(ascii("\nendobj\n"))
        }
        let xref = output.count
        output.append(ascii("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"))
        for offset in offsets { output.append(ascii(String(format: "%010d 00000 n \n", offset))) }
        output.append(ascii("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R \(trailer) >>\nstartxref\n\(xref)\n%%EOF\n"))
        return output
    }

    private static func stream(_ bytes: Data, fields: String = "") -> Data {
        var result = ascii("<< /Length \(bytes.count) \(fields) >>\nstream\n")
        result.append(bytes)
        result.append(ascii("\nendstream"))
        return result
    }

    private static func ascii(_ value: String) -> Data { Data(value.utf8) }
}
