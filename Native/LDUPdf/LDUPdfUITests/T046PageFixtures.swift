import Darwin
import Foundation

/// Test-owned recipes and literal reference data only. No production PageID,
/// mapping, transaction, comparator, reader or success receipt is supplied here.
/// Compile this file in LDUPdfUITests; LDUPdfTests may reuse it for later real
/// reader qualification. Never compile it in the app or document worker.
nonisolated enum T046PageFixtures {
    struct Page: Sendable {
        let label: String
        let width: Int
        let height: Int
        let crop: [Int] // PDF endpoints, not x/y/width/height
        let rotation: Int
        let canaryWidth: Int
    }

    static let a1 = Page(label: "T046 A1 ALPHA", width: 300, height: 400,
                         crop: [0, 0, 300, 400], rotation: 0, canaryWidth: 11)
    static let a2 = Page(label: "T046 A2 BRAVO", width: 320, height: 420,
                         crop: [10, 20, 300, 390], rotation: 90, canaryWidth: 22)
    static let a3 = Page(label: "T046 A3 CHARLIE", width: 360, height: 460,
                         crop: [15, 25, 340, 430], rotation: 180, canaryWidth: 33)
    static let a4 = Page(label: "T046 A4 DELTA", width: 400, height: 500,
                         crop: [20, 30, 370, 460], rotation: 270, canaryWidth: 44)
    static let b1 = Page(label: "T046 B1 ECHO", width: 340, height: 440,
                         crop: [0, 0, 340, 440], rotation: 0, canaryWidth: 55)
    static let b2 = Page(label: "T046 B2 FOXTROT", width: 380, height: 480,
                         crop: [12, 18, 360, 450], rotation: 90, canaryWidth: 66)
    static let x = Page(label: "T046 X INSERTED", width: 360, height: 280,
                        crop: [0, 0, 360, 280], rotation: 0, canaryWidth: 77)
    static let changed = Page(label: "T046 A2 CHANGED", width: 320, height: 420,
                              crop: [10, 20, 300, 390], rotation: 90, canaryWidth: 22)

    static let sourceA = [a1, a2, a3, a4]
    static let sourceB = [b1, b2]
    // Literal independent reference: insert X before A2 and delete A3.
    static let comparisonRight = [a1, x, a2, a4]
    static let recipes: [String: [Page]] = [
        "a.pdf": sourceA, "b.pdf": sourceB,
        "alignment.pdf": comparisonRight, "changed.pdf": [a1, changed, a3, a4],
        "identical.pdf": sourceA, "collision.pdf": sourceB
    ]

    /// Classic unfiltered PDFs, following the existing raw fixture pattern.
    /// ASCII Base-14 text and distinct filled rectangles, no SDK generation,
    /// actions, annotations, encryption, repair, external assets or timestamps.
    static func pdf(_ pages: [Page]) -> Data {
        let kids = pages.indices.map { "\(4 + 2 * $0) 0 R" }.joined(separator: " ")
        var objects = ["<< /Type /Catalog /Pages 2 0 R >>",
                       "<< /Type /Pages /Count \(pages.count) /Kids [\(kids)] >>",
                       "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"]
        for (index, page) in pages.enumerated() {
            let crop = page.crop.map(String.init).joined(separator: " ")
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(page.width) \(page.height)] /CropBox [\(crop)] /Rotate \(page.rotation) /Resources << /Font << /F1 3 0 R >> >> /Contents \(5 + 2 * index) 0 R >>")
            let payload = "BT /F1 14 Tf 40 190 Td (\(page.label)) Tj ET\nq 0 0 0 rg 50 60 \(page.canaryWidth) 17 re f Q\n"
            objects.append("<< /Length \(payload.utf8.count) >>\nstream\n\(payload)endstream")
        }
        var bytes = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, body) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes.append(Data("\(index + 1) 0 obj\n\(body)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { bytes.append(Data(String(format: "%010ld 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
}

/// Only disposable synthetic files. The physical temporary-root resolution is
/// the same realpath pattern as PhysicalTemporaryDirectory/Reader/Review tests.
nonisolated struct T046OwnedFiles: Sendable {
    let root: URL
    let originals: [String: Data]
    enum Failure: Error { case temporaryRoot, changedOriginal(String) }
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }

    @concurrent static func make() async throws -> Self {
        guard let physical = realpath(FileManager.default.temporaryDirectory.path, nil) else {
            throw Failure.temporaryRoot
        }
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent("T046-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        do {
            let originals = T046PageFixtures.recipes.mapValues { T046PageFixtures.pdf($0) }
            for (name, bytes) in originals {
                try bytes.write(to: root.appendingPathComponent(name), options: .withoutOverwriting)
            }
            return Self(root: root, originals: originals)
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }

    @concurrent func checkOriginals() async throws {
        for (name, expected) in originals {
            guard try Data(contentsOf: url(name)) == expected else { throw Failure.changedOriginal(name) }
        }
    }

    @concurrent func finish() async throws {
        // Preserve a source-integrity failure's bytes for diagnosis. Cleanup is
        // test teardown only, never the meaning of a page-move user operation.
        try await checkOriginals()
        try FileManager.default.removeItem(at: root)
    }
}
