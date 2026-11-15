import CryptoKit
import Foundation
import XCTest
@testable import LDUPdf

/// Source decoder admission controls. Output-verifier success cannot certify a
/// source painting operation that the native renderer silently failed to decode.
nonisolated final class RedactionSourceStreamTests: XCTestCase {
    func testControlUnfilteredInlineImageActuallyPaintsRed() throws {
        let pixels = try lane { try T021Fixture.render(Self.inlineFixture(filter: ""), index: 0, width: 32, height: 24) }
        XCTAssertEqual(T021Fixture.pixel(pixels, width: 32, x: 1, y: 1), [255,0,0])
    }

    func testInlineImagesAreExplicitlyOutsideQualifiedSourceProfile() throws {
        try assertInlineRefusal("")
    }

    func testMalformedFlateInlineImageRefusesBeforeRasterReview() throws {
        try assertInlineRefusal("/F /Fl")
    }

    func testUnknownInlineImageFilterRefusesBeforeRasterReview() throws {
        try assertInlineRefusal("/F /T021Unsupported")
    }

    private func assertInlineRefusal(_ filter: String) throws {
        let source = Self.inlineFixture(filter: filter)
        XCTAssertThrowsError(try lane { try RedactionPrototype.prepare(source, request: request(source), safePoint: {}) }) {
            XCTAssertEqual($0 as? RedactionPrototypeError, .unsupportedSource)
        }
    }

    func testInlineBeginMarkerSplitAcrossSourceStreamsRefuses() throws {
        let source = Self.inlineFixture(filter: "/F /Fl", splitMarker: true)
        XCTAssertThrowsError(try lane { try RedactionPrototype.prepare(source, request: request(source), safePoint: {}) }) {
            XCTAssertEqual($0 as? RedactionPrototypeError, .unsupportedSource)
        }
    }

    static func inlineFixture(filter: String, splitMarker: Bool = false) -> Data {
        var content = Data("q\n32 0 0 24 0 0 cm\nBI /W 1 /H 1 /CS /RGB /BPC 8 \(filter) ID\n".utf8)
        content.append(contentsOf: [0xff,0x00,0x00])
        content.append(Data("\nEI\nQ\n".utf8))
        if splitMarker {
            let middle = content.range(of: Data("BI".utf8))!.lowerBound + 1
            return T021Fixture.write(objects: [
                Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
                Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
                Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 32 24] /Resources << >> /Contents [4 0 R 5 0 R] >>".utf8),
                T021Fixture.stream(content.prefix(middle)), T021Fixture.stream(content.suffix(from: middle)),
                Data("<< /Title (T021_SPLIT_INLINE_CONTROL) >>".utf8)
            ], info: 6).0
        }
        return T021Fixture.write(objects: [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 32 24] /Resources << >> /Contents 4 0 R >>".utf8),
            T021Fixture.stream(content), Data("<< /Title (T021_INLINE_CONTROL) >>".utf8)
        ], info: 5).0
    }

    func testUnfilteredSourcePaintsKnownOutsideMaskPixels() throws {
        let source = fixture(extra: "")
        let request = request(source)
        let review = try lane { try RedactionPrototype.prepare(source, request: request, safePoint: {}) }
        let pixels = try T021Fixture.decode(review.raster.pages[0].sanitizedPNG)
        XCTAssertEqual(T021Fixture.pixel(pixels.rgb, width: 32, x: 1, y: 1), [255,0,0])
    }

    func testMalformedFlateSourceCannotBecomeSuccessfulBlankRaster() throws {
        let source = fixture(extra: "/Filter /FlateDecode ")
        XCTAssertThrowsError(try lane { try RedactionPrototype.prepare(source, request: request(source), safePoint: {}) }) {
            XCTAssertEqual($0 as? RedactionPrototypeError, .unsupportedSource)
        }
    }

    func testUnqualifiedDecodeParametersRefuseBeforeRasterReview() throws {
        let source = fixture(extra: "/DecodeParms << /Predictor 12 >> ")
        XCTAssertThrowsError(try lane { try RedactionPrototype.prepare(source, request: request(source), safePoint: {}) }) {
            XCTAssertEqual($0 as? RedactionPrototypeError, .unsupportedSource)
        }
    }

    private func fixture(extra: String) -> Data {
        let operators = Data("1 0 0 rg 0 0 32 24 re f\n".utf8)
        return T021Fixture.write(objects: [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 32 24] /Resources << >> /Contents 4 0 R >>".utf8),
            T021Fixture.stream(operators, keys: extra),
            Data("<< /Title (T021_STREAM_ADMISSION_CONTROL) >>".utf8)
        ], info: 5).0
    }
    private func request(_ source: Data) -> RedactionPrototypeRequest {
        let id = UUID()
        return .init(binding: .init(operationID: UUID(), baseRevisionID: UUID(), baseSHA256: Data(SHA256.hash(data: source))),
            pageIDs: [id], regions: [.init(pageID: id, rect: .init(x: 8, y: 8, width: 4, height: 4))])
    }
    private enum FixtureError: Error { case busy }
    private func lane<T>(_ body: () throws -> T) throws -> T {
        let token = UUID()
        guard NativeExecutionLane.reserve(token) else { throw FixtureError.busy }
        defer { NativeExecutionLane.release(token) }
        return try NativeExecutionLane.queue.sync {
            guard NativeExecutionLane.begin(token) else { throw FixtureError.busy }
            defer { NativeExecutionLane.end(token) }
            return try autoreleasepool(invoking: body)
        }
    }
}
