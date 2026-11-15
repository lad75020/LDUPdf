import CoreGraphics
import CryptoKit
import Foundation
import XCTest
@testable import LDUPdf

/// ON/OFF shape is hidden only by OCG state, never by invisible text/alpha/clipping.
/// Either preserve the independently known OFF state or explicitly refuse the source.
nonisolated final class RedactionOptionalContentTests: XCTestCase {
    func testOffLayerVisibleShapeIsNotBurnedIntoUnmarkedOutput() throws {
        let source = try fixture(on: false)
        let ids = [UUID(), UUID(), UUID()]
        let request = RedactionPrototypeRequest(binding: .init(operationID: UUID(), baseRevisionID: UUID(), baseSHA256: Data(SHA256.hash(data: source))),
            pageIDs: ids, regions: [.init(pageID: ids[0], rect: .init(x: 8, y: 8, width: 16, height: 8))])
        let token = UUID()
        guard NativeExecutionLane.reserve(token) else { throw FixtureError.busy }
        defer { NativeExecutionLane.release(token) }
        try NativeExecutionLane.queue.sync {
            guard NativeExecutionLane.begin(token) else { throw FixtureError.busy }
            defer { NativeExecutionLane.end(token) }
            do {
                let review = try RedactionPrototype.prepare(source, request: request, safePoint: {})
                let candidate = try RedactionPrototype.apply(source, request: request, review: review,
                    consent: .init(reviewed: review, acknowledgedLosses: Set(RedactionPrototypeLoss.allCases)), safePoint: {})
                let actual = try T021Fixture.render(candidate.pdf, index: 1, width: 24, height: 32)
                XCTAssertEqual(T021Fixture.pixel(actual, width: 24, x: 2, y: 29), [255,255,255], "OFF layer must not become visible raster content")
            } catch RedactionPrototypeError.unsupportedSource {
                // An honest bounded refusal is allowed; no candidate/publication occurs.
            }
        }
    }

    func testCaptureONOFFLayerPairForIndependentVisibilityCalibration() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let captures = root.appendingPathComponent("Documentation/Evidence/T021/optional-content-controls", isDirectory: true)
        try FileManager.default.createDirectory(at: captures, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for on in [false, true] {
            let bytes = try fixture(on: on)
            let target = captures.appendingPathComponent(on ? "on.pdf" : "off.pdf")
            if FileManager.default.fileExists(atPath: target.path) { XCTAssertEqual(try Data(contentsOf: target), bytes) }
            else { try bytes.write(to: target, options: .withoutOverwriting) }
        }
    }

    private enum FixtureError: Error { case malformed, busy }
    private func fixture(on: Bool) throws -> Data {
        var bytes = T021Fixture.make(history: false).bytes
        if on {
            guard let range = bytes.range(of: Data("/OFF [16 0 R]".utf8)) else { throw FixtureError.malformed }
            bytes.replaceSubrange(range, with: Data("/ON  [16 0 R]".utf8))
        }
        let text = String(decoding: bytes, as: UTF8.self)
        guard let suffix = text.components(separatedBy: "startxref\n").last,
              let previous = Int(suffix.components(separatedBy: "\n")[0]) else { throw FixtureError.malformed }
        let offset = bytes.count
        let stream = T021Fixture.stream(Data("q /OC /Hidden BDC 1 0 1 rg 1 1 4 4 re f EMC Q\n".utf8))
        bytes.append(Data("6 0 obj\n".utf8)); bytes.append(stream); bytes.append(Data("\nendobj\n".utf8))
        let xref = bytes.count
        bytes.append(Data("xref\n0 1\n0000000000 65535 f \n6 1\n\(String(format: "%010d", offset)) 00000 n \ntrailer\n<< /Size 19 /Root 1 0 R /Info 18 0 R /Prev \(previous) >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
}
