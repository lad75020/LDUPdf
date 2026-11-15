import AppKit
import CryptoKit
import PDFKit
import XCTest

/// Architecture spike only, not production-reader/first-readable-page acceptance.
/// Samples actual PDFView primitives before the T028 adapter is adopted.
@MainActor final class ReaderPDFViewArchitectureProbeTests: XCTestCase {
    private nonisolated struct Row: Decodable, Sendable {
        let category: String
        let path: String
        let sha256: String
        let pageCount: Int?
    }
    private nonisolated struct Manifest: Decodable, Sendable { let fixtures: [Row] }
    private nonisolated struct Input: Sendable {
        let bytes: Data
        let ioSeconds: Double
        let ioOnMain: Bool
        let hashMatches: Bool
    }
    private nonisolated struct Sample: Codable, Sendable {
        let fixture: String
        let parseMainSeconds: Double
        let assignLayoutMainSeconds: Double
        let firstPageDecodeMainSeconds: Double
        let ioSeconds: Double
        let ioOnMain: Bool
        let mainThread: Bool
        let pageCountMatches: Bool
        let imageProduced: Bool
    }
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Tests/Corpus", isDirectory: true)

    func testRecordUnintegratedPDFViewPrimitiveCosts() async throws {
        let rows = try await Self.rows(root: Self.root)
        XCTAssertEqual(rows.count, 100)
        var results: [Sample] = []
        for row in rows {
            XCTAssertNotNil(row.pageCount, "Representative fixture must declare a page count")
            let input = try await Self.input(row, root: Self.root)
            XCTAssertTrue(input.hashMatches, "Approved synthetic fixture hash")
            XCTAssertFalse(input.ioOnMain)
            let sample = autoreleasepool {
                let clock = ContinuousClock()
                let start = clock.now
                let doc = PDFDocument(data: input.bytes)
                let parsed = Self.seconds(start.duration(to: clock.now))
                let view = PDFView(frame: NSRect(x: 0, y: 0, width: 1000, height: 720))
                view.displayMode = .singlePage
                view.autoScales = true
                let assigned = clock.now
                view.document = doc
                view.layoutSubtreeIfNeeded()
                let laidOut = Self.seconds(assigned.duration(to: clock.now))
                let decode = clock.now
                let image = doc?.page(at: 0)?.thumbnail(of: NSSize(width: 900, height: 680), for: .cropBox)
                let decoded = Self.seconds(decode.duration(to: clock.now))
                return Sample(fixture: row.path, parseMainSeconds: parsed,
                    assignLayoutMainSeconds: laidOut, firstPageDecodeMainSeconds: decoded,
                    ioSeconds: input.ioSeconds, ioOnMain: input.ioOnMain,
                    mainThread: Thread.isMainThread, pageCountMatches: doc?.pageCount == row.pageCount,
                    imageProduced: image != nil)
            }
            XCTAssertTrue(sample.mainThread)
            XCTAssertTrue(sample.pageCountMatches)
            XCTAssertTrue(sample.imageProduced)
            results.append(sample)
            await Task.yield()
        }
        let attachment = XCTAttachment(data: try JSONEncoder().encode(results),
            uniformTypeIdentifier: "public.json")
        attachment.name = "unintegrated-pdfview-main-actor-primitives.json"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("ARCHITECTURE PROBE ONLY: \(results.count) actual primitive samples; no production/UI latency acceptance")
    }
    private nonisolated static func seconds(_ d: Duration) -> Double {
        Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
    @concurrent private static func rows(root: URL) async throws -> [Row] {
        let data = try Data(contentsOf: root.appendingPathComponent("manifest.json"))
        return try JSONDecoder().decode(Manifest.self, from: data).fixtures.filter { $0.category == "representative" }
    }
    @concurrent private static func input(_ row: Row, root: URL) async throws -> Input {
        try readInputSynchronously(row, root: root)
    }
    private nonisolated static func readInputSynchronously(_ row: Row, root: URL) throws -> Input {
        let start = ContinuousClock.now
        let bytes = try Data(contentsOf: root.appendingPathComponent(row.path))
        let elapsed = seconds(start.duration(to: .now))
        let actual = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return Input(bytes: bytes, ioSeconds: elapsed, ioOnMain: Thread.isMainThread,
                     hashMatches: actual == row.sha256)
    }
}
