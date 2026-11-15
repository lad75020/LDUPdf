import CryptoKit
import Foundation
import XCTest
@testable import LDUPdf

/// Captures the direct producer bytes for independently frozen external QA.
/// This test executes exact worker leaf source, not the signed-XPC request path.
nonisolated final class RedactionExternalCaptureTests: XCTestCase {
    func testCaptureDirectProducerForIndependentFrozenSyntheticOracle() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let fixture = root.appendingPathComponent("Tests/Corpus/redaction-independent-t021")
        let source = try Data(contentsOf: fixture.appendingPathComponent("source.pdf"))
        let sourceHash = Data(SHA256.hash(data: source))
        XCTAssertEqual(hex(sourceHash), "fd9dcbbca57f79017c65000cd02d523f63c929d46b2522a6d4bed663186da418")
        let pageIDs = [UUID(), UUID()]
        var request = RedactionPrototypeRequest(binding: .init(operationID: UUID(), baseRevisionID: UUID(), baseSHA256: sourceHash),
            pageIDs: pageIDs, regions: [.init(pageID: pageIDs[0], rect: .init(x: 4, y: 4, width: 116, height: 112))])
        request.render.edgeMarginPixels = 2
        let token = UUID()
        guard NativeExecutionLane.reserve(token) else { throw CaptureError.busy }
        defer { NativeExecutionLane.release(token) }
        let candidate = try NativeExecutionLane.queue.sync {
            guard NativeExecutionLane.begin(token) else { throw CaptureError.busy }
            defer { NativeExecutionLane.end(token) }
            return try autoreleasepool {
                let review = try RedactionPrototype.prepare(source, request: request, safePoint: {})
                let consent = RedactionPrototypeConsent(reviewed: review, acknowledgedLosses: Set(RedactionPrototypeLoss.allCases))
                return try RedactionPrototype.apply(source, request: request, review: review, consent: consent, safePoint: {})
            }
        }
        XCTAssertEqual(candidate.verification.binding, request.binding)
        XCTAssertEqual(candidate.verification.pdfSHA256, Data(SHA256.hash(data: candidate.pdf)))
        XCTAssertEqual(candidate.verification.pages.count, 2)
        XCTAssertEqual(candidate.review.raster.pages.map(\.masks.count), [1, 0])
        let captures = root.appendingPathComponent("Documentation/Evidence/T021/native-captures", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let capture = captures.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: capture, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try candidate.pdf.write(to: capture.appendingPathComponent("direct-candidate.pdf"), options: .withoutOverwriting)
        let provenance: [String: Any] = ["sourceSHA256": hex(sourceHash), "candidateSHA256": hex(candidate.verification.pdfSHA256),
            "operationID": request.binding.operationID.uuidString, "revisionID": request.binding.baseRevisionID.uuidString,
            "pageIDs": pageIDs.map(\.uuidString), "byteCount": candidate.pdf.count,
            "losses": candidate.review.losses.map(\.rawValue).sorted(), "signedXPC": false,
            "oracle": "Tests/Corpus/redaction-independent-t021/expectations.json"]
        try JSONSerialization.data(withJSONObject: provenance, options: [.prettyPrinted, .sortedKeys])
            .write(to: capture.appendingPathComponent("capture.json"), options: .withoutOverwriting)
        XCTAssertEqual(try Data(contentsOf: fixture.appendingPathComponent("source.pdf")), source)
        XCTAssertEqual(try Data(contentsOf: capture.appendingPathComponent("direct-candidate.pdf")), candidate.pdf)
    }

    private enum CaptureError: Error { case busy }
    private func hex(_ bytes: Data) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
}
