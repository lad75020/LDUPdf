import Foundation
import XCTest
@testable import LDUPdf

@MainActor
final class ConversionMatrixTests: XCTestCase {
    func testGroundTruthCoversExactlyTheRuntimeProductLanguages() throws {
        let runtime = try VisionOCRService.runtimeLanguages(revision: 3)
        XCTAssertEqual(Set(runtime), Set(T067OCRGroundTruth.languages), "Product OCR inventory is the 13 WinAnsi languages")
        XCTAssertTrue(Set(runtime).isDisjoint(with: T067OCRGroundTruth.outOfScope), "tr/cs/pl/ro must not be offered")
        XCTAssertEqual(Set(T067OCRGroundTruth.authoredLanguages), Set(T067OCRGroundTruth.phrases.keys))
        XCTAssertEqual(T067OCRGroundTruth.languages.count, 13)
        for (language, phrases) in T067OCRGroundTruth.phrases {
            XCTAssertEqual(phrases.count, 20, language)
            XCTAssertEqual(Set(phrases.map { Array($0.utf16) }).count, 20, language)
        }
    }

    func testOCRCertificationMeasurementMatrix() throws { try measureT067OCR() }

    func testUnqualifiedQuartzScanCarrierIsRefusedForReview() throws { try refuseT067QuartzCarrier() }

    func testSignedCertifiedOCRMeetsRecallThroughProductionPath() async throws { try await qualifyT067SignedOCR() }

    func testSignedOCRRefusalsAndHonestUnavailability() async throws { try await refuseT067OCR() }

    func testSignedExportMatrixTwelveFamilies() async throws { try await qualifyT067Exports() }

    func testSignedImportMatrixEveryDirection() async throws { try await qualifyT067Imports() }

    func testSignedConversionRefusalsPublishNothing() async throws { try await refuseT067Conversion() }

    func attachT067(_ bytes: Data, name: String, type: String = "com.adobe.pdf") {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func attachT067JSON(_ receipt: some Encodable, name: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try attachT067(encoder.encode(receipt), name: name, type: "public.json")
    }
}
