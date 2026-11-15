import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Authored input and read-only oracles. No worker/SDK producer, expected PDF,
/// candidate-derived mask, or production presentation verifier is called here.
nonisolated enum T038PresentationRoundTripFixture {
    enum Family: String, CaseIterable, Sendable {
        case background, watermark, header, footer, pageNumber, bates
        var kind: PresentationKindValue {
            switch self {
            case .background: .background
            case .watermark: .watermark
            case .header: .header
            case .footer: .footer
            case .pageNumber: .pageNumber
            case .bates: .bates
            }
        }
        var key: String {
            switch self {
            case .background: "BG"
            case .watermark: "WM"
            case .header: "HEADER"
            case .footer: "FOOTER"
            case .pageNumber: "PAGENO"
            case .bates: "BATES"
            }
        }
        func caseID(_ stage: Int) -> String { "Q2-" + key + "-" + ["ADD", "CHANGE", "REMOVE"][stage - 1] }
        var prefix: String { "T038-presentation-" + rawValue }
    }
    static let ordinals = [2, 0]
    /// These tables are independent intent, not extracted candidate expectations.
    /// Page-number semantics are physical page numbers; Bates increments in the
    /// DECLARED [page3,page1] order. Generic header/footer/watermark are literals.
    static func labels(_ family: Family, stage: Int) -> [String] {
        guard stage == 1 || stage == 2 else { return ["", "", ""] }
        switch (family, stage) {
        case (.background, _): return ["", "", ""]
        case (.pageNumber, 1): return ["FIRST 1", "", "FIRST 3"]
        case (.pageNumber, 2): return ["SECOND 1", "", "SECOND 3"]
        case (.bates, 1): return ["DOC-0008-X", "", "DOC-0007-X"]
        case (.bates, 2): return ["REV-0018-Y", "", "REV-0017-Y"]
        case (_, 1): return ["FIRST {page}", "", "FIRST {page}"]
        default: return ["SECOND {page}", "", "SECOND {page}"]
        }
    }
    static func spec(_ family: Family, stage: Int, pages: [PageID], id: UUID) -> PresentationSpecValue {
        let changed = stage == 2
        let color = PDFColorValue(red: changed ? 0.1 : 0.8, green: changed ? 0.4 : 0.2, blue: changed ? 0.8 : 0.1, alpha: 1)
        return PresentationSpecValue(elementID: id, kind: family.kind, pageIDs: pages,
            value: family == .background || family == .bates ? "" : (changed ? "SECOND {page}" : "FIRST {page}"),
            style: family == .background ? nil : .init(fontName: "Helvetica", fontSize: changed ? 18 : 12, color: color, alignment: .left),
            color: color, opacity: changed ? 0.75 : 0.5,
            position: family == .background ? nil : .init(x: changed ? 50 : 45, y: changed ? 250 : 150),
            batesPrefix: family == .bates ? (changed ? "REV-" : "DOC-") : nil,
            batesSuffix: family == .bates ? (changed ? "-Y" : "-X") : nil,
            batesStart: family == .bates ? (changed ? 17 : 7) : nil, batesPadding: family == .bates ? 4 : nil)
    }
    static func intent(_ family: Family) -> [String: Any] {
        ["kind": family.rawValue, "zeroBasedPageOrdinalOrder": [2, 0], "displayPageOrder": [3, 1],
         "R1": ["operation": "ADD", "template": family == .background || family == .bates ? "" : "FIRST {page}",
                "perPageLabels": labels(family, stage: 1), "colorRGB": [0.8, 0.2, 0.1], "quantizedRGB": [204, 51, 26],
                "opacity": 0.5, "quantizedAlpha": 128, "font": "Helvetica", "size": 12, "origin": [45, 150],
                "prefix": "DOC-", "suffix": "-X", "start": 7, "padding": 4],
         "R2": ["operation": "CHANGE", "template": family == .background || family == .bates ? "" : "SECOND {page}",
                "perPageLabels": labels(family, stage: 2), "colorRGB": [0.1, 0.4, 0.8], "quantizedRGB": [26, 102, 204],
                "opacity": 0.75, "quantizedAlpha": 191, "font": "Helvetica", "size": 18, "origin": [50, 250],
                "prefix": "REV-", "suffix": "-Y", "start": 17, "padding": 4],
         "R3": ["operation": "REMOVE", "perPageLabels": ["", "", ""]],
         "backgroundHasText": false, "backgroundBounds": [0, 0, 300, 400],
         "textRegionsFromLiteralIntent": [[40, 130, 240, 50], [40, 230, 250, 60]],
         "rotation": "No rotation field exists on PresentationSpecValue; placement/size/color/opacity change",
         "unusedFields": "Background uses color/opacity only; Bates uses prefix/suffix/start/padding, no generic text template",
         "sourceBlueRectangles": [[20, 20, 40, 30], [30, 20, 40, 30], [40, 20, 40, 30]],
         "sourceProfile": "Three 300x400 pages; literal blue paths; Info/private/ID; globally aliased unused Font and encoded Form",
         "referenceOrigin": "ORIGINAL R0 plus literal tables; no expected SDK-output PDF",
         "claimLimit": "Finite ASCII Helvetica profile. No imported selection or secure erasure of unreachable history bytes."]
    }
    struct Files: Sendable {
        let root: URL, source: Data
        var sourceURL: URL { root.appendingPathComponent("original.pdf") }
        var aliasURL: URL { root.appendingPathComponent("source-alias.pdf") }
        func finish() throws { try FileManager.default.removeItem(at: root) }
    }
    static func make() throws -> Files {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T038-presentation-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let source = sourcePDF(), files = Files(root: root, source: source)
            try source.write(to: files.sourceURL, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: files.sourceURL.path)
            try FileManager.default.createSymbolicLink(at: files.aliasURL, withDestinationURL: files.sourceURL)
            return files
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    static func sourcePDF() -> Data {
        let resources = "/Resources << /Font << /Keep 11 0 R /KeepAlias 11 0 R >> /XObject << /Unused 10 0 R /Alias 10 0 R >> >>"
        func page(_ content: Int) -> Data {
            // Current presentation readback admits only the standard page keys;
            // distinct blue geometry, not a private page key, identifies order.
            d("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [0 0 300 400] /Rotate 0 \(resources) /Contents \(content) 0 R >>")
        }
        let objects: [Data] = [
            d("<< /Type /Catalog /Pages 2 0 R /Lang (en) /T038Private << /Canary (catalog) >> >>"),
            d("<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>"), page(6), page(7), page(9),
            stream(d("q 0 0 1 rg 20 20 40 30 re f Q\n")),
            stream(d("q 0 0 1 rg 30 20 40 30 re f Q\n"), fields: "/DecodeParms null"),
            d("<< /Title (T038 presentation literal source) /Author (Synthetic) /Subject (preserve) /Keywords (one, two) /MetadataPrivate (info-kept) >>"),
            stream(d("q 0 0 1 rg 40 20 40 30 re f Q\n")),
            // Literal source paint encoded as a single stored DEFLATE block.
            // This is unused ORIGINAL input, never an SDK-output golden.
            stream(sourceEncodedCanary(), fields: "/Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << >> /Filter /FlateDecode /DecodeParms null /T038Private (encoded-unused)"),
            d("<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>")]
        return T035Fixture.write(objects, trailerID: "[<0011223344556677> <8899AABBCCDDEEFF>]")
    }
    static func d(_ text: String) -> Data { Data(text.utf8) }
    private static func sourceEncodedCanary() -> Data {
        let payload = d("q 0 1 0 rg 0 0 1 1 re f Q\n"), count = payload.count, complement = 65535 - count
        var encoded = Data([0x78, 0x01, 0x01, UInt8(count & 255), UInt8(count >> 8), UInt8(complement & 255), UInt8(complement >> 8)])
        encoded.append(payload)
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in payload { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        let checksum = (b << 16) | a
        encoded.append(contentsOf: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: checksum >> $0) })
        return encoded
    }
    private static func stream(_ bytes: Data, fields: String = "") -> Data {
        var result = d("<< /Length \(bytes.count) \(fields) >>\nstream\n")
        result.append(bytes); result.append(d("\nendstream")); return result
    }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func inventory(_ root: URL) throws -> [String: String] {
        let fm = FileManager.default
        let iterator = try XCTUnwrap(fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]))
        var result: [String: String] = [:]
        for case let url as URL in iterator {
            let key = String(url.path.dropFirst(root.path.count + 1))
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                // Never log the absolute target; verify against our OWN leaf.
                let target = try fm.destinationOfSymbolicLink(atPath: url.path)
                guard target == root.appendingPathComponent("original.pdf").path else { throw OperationError(code: .verificationFailed) }
                result[key] = "symlink:original.pdf"
            } else if values.isRegularFile == true { result[key] = hash(try Data(contentsOf: url)) }
        }
        return result
    }
    struct Draw: Equatable, Codable, Sendable {
        let tag: String?, text: String?, rectangle: [Double]?, origin: [Double]?, font: String?, size: Double
        let color: [Double], alpha: Double
    }
    struct Observation: Codable, Sendable {
        let sha256: String, byteCount: Int, stage: Int, perPageText: [String], draws: [[Draw]]
        let rasterSHA256: [String], originalGraphCompared: Bool
        let scope: String
    }
    /// Construct/use/destroy every CG/PDFKit object in this synchronous method,
    /// called only in awaited Task.detached by the test. Return value facts only.
    static func check(_ bytes: Data, original: Data, family: Family, stage: Int, tag: String) throws -> Observation {
        let old = try T036Fixtures.audit(original), current = try T036Fixtures.audit(bytes)
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), cg = try XCTUnwrap(CGPDFDocument(provider))
        try require(cg.numberOfPages == 3 && current.text.count == 3 && current.boxes == old.boxes)
        try Graph(original, bytes).compare()
        var all: [[Draw]] = [], rasterHashes: [String] = []
        let expectedLabels = labels(family, stage: stage)
        for page in 0..<3 {
            let pageObject = try XCTUnwrap(cg.page(at: page + 1))
            let draws = try T038PresentationPaintReader.read(pageObject)
            all.append(draws)
            let active = stage == 1 || stage == 2
            let selected = page != 1 && active
            let authored = draws.filter { $0.tag != nil }
            try require(authored.count == (selected ? 1 : 0))
            let retained = draws.filter { $0.tag == nil }
            try require(retained == [Draw(tag: nil, text: nil, rectangle: [Double(20 + 10 * page), 20, 40, 30], origin: nil, font: nil, size: 0, color: [0, 0, 1], alpha: 1)])
            if selected {
                let draw = try XCTUnwrap(authored.first)
                try require(draw.tag == tag)
                let rgb: [Double] = stage == 1 ? [204, 51, 26] : [26, 102, 204]
                for channel in 0..<3 { try require(abs(draw.color[channel] - rgb[channel] / 255) <= 0.0000005) }
                try require(abs(draw.alpha - (stage == 1 ? 128.0 : 191.0) / 255) <= 0.0000005)
                if family == .background {
                    try require(draw.text == nil && draw.rectangle == [0, 0, 300, 400] && draw.origin == nil)
                    try require(current.text[page].isEmpty)
                } else {
                    try require(draw.text == expectedLabels[page] && draw.rectangle == nil && draw.font == "Helvetica")
                    try require(draw.size == (stage == 1 ? 12 : 18) && draw.origin == (stage == 1 ? [45, 150] : [50, 250]))
                    try require(current.text[page].trimmingCharacters(in: .whitespacesAndNewlines) == expectedLabels[page])
                    // Exact inventory rejects FIRST+SECOND, even white/hidden
                    // extra paint. Extraction independently reads actual glyphs.
                    try require(draws.compactMap(\.text) == [expectedLabels[page]])
                }
                try require(current.pixels[page] != old.pixels[page])
            } else {
                try require(current.text[page] == old.text[page] && current.tags[page].isEmpty && current.pixels[page] == old.pixels[page])
            }
            // CG raster assertion domains come only from ORIGINAL+literal intent.
            // Two resolutions; no production tile RGBA used as a paint oracle.
            for scale in [1, 2] {
                let before = try raster(original, page: page + 1, scale: scale)
                let after = try raster(bytes, page: page + 1, scale: scale)
                rasterHashes.append(hash(after))
                if !selected { try require(after == before); continue }
                if family == .background {
                    try require(pixel(after, x: 150 * scale, y: 100 * scale, scale: scale) != pixel(before, x: 150 * scale, y: 100 * scale, scale: scale))
                } else {
                    let region = stage == 1 ? [40, 130, 240, 50] : [40, 230, 250, 60]
                    var changedPixels = 0
                    for y in 0..<(400 * scale) {
                        let pdfY = 400 * scale - 1 - y // Bitmap row zero is top; intent is PDF lower-left.
                        for x in 0..<(300 * scale) {
                            let allowed = x >= region[0] * scale && x < (region[0] + region[2]) * scale && pdfY >= region[1] * scale && pdfY < (region[1] + region[3]) * scale
                            let offset = (y * 300 * scale + x) * 4
                            let a = after[offset..<(offset + 4)], b = before[offset..<(offset + 4)]
                            if allowed { if a != b { changedPixels += 1 } }
                            else { try require(a == b) }
                        }
                    }
                    try require(changedPixels > 8 * scale * scale)
                    // R2's R1 area is outside R2's literal allowed region, so
                    // retained FIRST pixels cannot pass behind an overlay.
                }
            }
        }
        return Observation(sha256: hash(bytes), byteCount: bytes.count, stage: stage, perPageText: current.text, draws: all,
            rasterSHA256: rasterHashes, originalGraphCompared: true,
            scope: "T035 exact retained graph/encoded streams/aliases plus CG marked paint, PDFKit extraction and CG raster at 72/144dpi. External corpus calibration UNRUN. Unreachable historical bytes are not secure-erased.")
    }
    static func raster(_ bytes: Data, page: Int, scale: Int) throws -> Data {
        let cg = try XCTUnwrap(CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) })
        let pdfPage = try XCTUnwrap(cg.page(at: page)), width = 300 * scale, height = 400 * scale
        var pixels = Data(count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale)); context.drawPDFPage(pdfPage)
        }
        return pixels
    }
    private static func pixel(_ bytes: Data, x: Int, y: Int, scale: Int) -> Data {
        let offset = ((400 * scale - 1 - y) * 300 * scale + x) * 4; return bytes[offset..<(offset + 4)]
    }
    static func require(_ condition: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        guard condition else { XCTFail("T038 literal presentation assertion failed", file: file, line: line); throw OperationError(code: .verificationFailed) }
    }

    /// Traverse the actual ORIGINAL root and corresponding saved graph. Retained
    /// number lexemes, encoded stream bytes/Filter/DecodeParms and GLOBAL aliases
    /// are compared, with one bijective reference mapping across all pages.
    private final class Graph {
        let before: T035PDFSyntax, after: T035PDFSyntax
        var forward: [T035PDFReference: T035PDFReference] = [:], reverse: [T035PDFReference: T035PDFReference] = [:]
        var visited = Set<T035PDFReference>()
        init(_ original: Data, _ current: Data) throws { before = try T035PDFSyntax(original); after = try T035PDFSyntax(current) }
        func compare() throws {
            let bp = try before.pageReferences(), ap = try after.pageReferences()
            try require(bp.count == 3 && ap.count == 3)
            for i in 0..<3 { try bind(bp[i], ap[i]) }
            var bt = before.trailer, at = after.trailer
            for key in ["Size", "Root", "Info"] { bt.removeValue(forKey: d(key)); at.removeValue(forKey: d(key)) }
            try equal(.dictionary(bt), .dictionary(at))
            let bc = try before.dictionary(try XCTUnwrap(before.trailer[d("Root")])), ac = try after.dictionary(try XCTUnwrap(after.trailer[d("Root")]))
            try fields(bc, ac, excluding: ["Pages"])
            try equal(try XCTUnwrap(before.trailer[d("Info")]), try XCTUnwrap(after.trailer[d("Info")]))
            let bTree = try before.dictionary(try XCTUnwrap(bc[d("Pages")])), aTree = try after.dictionary(try XCTUnwrap(ac[d("Pages")]))
            try fields(bTree, aTree, excluding: ["Kids"])
            for i in 0..<3 {
                let b = try before.dictionary(.reference(bp[i])), a = try after.dictionary(.reference(ap[i]))
                try fields(b, a, excluding: ["Parent", "Resources", "Contents"])
                let br = try before.dictionary(try XCTUnwrap(b[d("Resources")])), ar = try after.dictionary(try XCTUnwrap(a[d("Resources")]))
                try require(Set(br.keys).isSubset(of: Set(ar.keys)))
                for (category, value) in br {
                    let old = try before.dictionary(value), new = try after.dictionary(try XCTUnwrap(ar[category]))
                    try require(Set(old.keys).isSubset(of: Set(new.keys)))
                    for (name, resource) in old { try equal(resource, try XCTUnwrap(new[name])) }
                    if category != d("Font") { try require(Set(old.keys) == Set(new.keys)) }
                }
                let added = Set(ar.keys).subtracting(br.keys)
                try require(added.isSubset(of: Set([d("Font"), d("ExtGState"), d("Properties")])))
                if i == 1 {
                    try equal(try XCTUnwrap(b[d("Resources")]), try XCTUnwrap(a[d("Resources")]))
                    try equal(try XCTUnwrap(b[d("Contents")]), try XCTUnwrap(a[d("Contents")]))
                }
            }
        }
        func bind(_ a: T035PDFReference, _ b: T035PDFReference) throws {
            if let found = forward[a] { try require(found == b) }
            if let found = reverse[b] { try require(found == a) }
            forward[a] = b; reverse[b] = a
        }
        func fields(_ a: [Data: T035PDFValue], _ b: [Data: T035PDFValue], excluding: Set<String>) throws {
            let left = a.filter { !excluding.contains(String(decoding: $0.key, as: UTF8.self)) }
            let right = b.filter { !excluding.contains(String(decoding: $0.key, as: UTF8.self)) }
            try require(Set(left.keys) == Set(right.keys))
            for (key, value) in left { try equal(value, try XCTUnwrap(right[key])) }
        }
        func equal(_ a: T035PDFValue, _ b: T035PDFValue, depth: Int = 0) throws {
            try require(depth < 32)
            if case .reference(let x) = a {
                guard case .reference(let y) = b else { try require(false); return }
                try bind(x, y)
                if !visited.insert(x).inserted { return }
            } else if case .reference = b { try require(false) }
            switch (try before.resolve(a), try after.resolve(b)) {
            case (.dictionary(let x), .dictionary(let y)):
                try require(Set(x.keys) == Set(y.keys))
                for (key, value) in x { try equal(value, try XCTUnwrap(y[key]), depth: depth + 1) }
            case (.array(let x), .array(let y)):
                try require(x.count == y.count)
                for i in x.indices { try equal(x[i], y[i], depth: depth + 1) }
            case (.stream(let x, let rawX), .stream(let y, let rawY)):
                try require(rawX == rawY)
                // In a PDF dictionary a null value is equivalent to absence.
                // qpdf omits this measured no-parameters spelling on write.
                // Scope the equivalence to this STREAM's removed DecodeParms
                // null; real parameters, Filter, payload and all other keys
                // still compare exactly through the same global alias map.
                var sourceFields = x
                if x[d("DecodeParms")] == .null && y[d("DecodeParms")] == nil {
                    sourceFields.removeValue(forKey: d("DecodeParms"))
                }
                try equal(.dictionary(sourceFields), .dictionary(y), depth: depth + 1)
            case (let x, let y): try require(x == y)
            }
        }
    }
}

/// Test-owned CG scanner observes ACTUAL executed page paint. Callback closures
/// capture nothing. Unknown image/Form execution is outside this finite fixture;
/// fail rather than ignore it. It never asks PresentationService to self-report.
private nonisolated final class T038PresentationPaintReader {
    typealias F = T038PresentationRoundTripFixture
    private struct State {
        var transform = CGAffineTransform.identity, textMatrix = CGAffineTransform.identity
        var color = [0.0, 0.0, 0.0], alpha = 1.0, size = 0.0
        var font: String?
    }
    private var state = State(), stack: [State] = [], tags: [String] = []
    private var points: [CGPoint] = [], textOpen = false
    private var draws: [F.Draw] = [], failed = false
    static func read(_ page: CGPDFPage) throws -> [F.Draw] {
        let owner = T038PresentationPaintReader(), table = try XCTUnwrap(CGPDFOperatorTableCreate())
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { s, p in T038PresentationPaintReader.invoke(s, p, "q") }
        CGPDFOperatorTableSetCallback(table, "Q") { s, p in T038PresentationPaintReader.invoke(s, p, "Q") }
        CGPDFOperatorTableSetCallback(table, "cm") { s, p in T038PresentationPaintReader.invoke(s, p, "cm") }
        CGPDFOperatorTableSetCallback(table, "rg") { s, p in T038PresentationPaintReader.invoke(s, p, "rg") }
        CGPDFOperatorTableSetCallback(table, "g") { s, p in T038PresentationPaintReader.invoke(s, p, "g") }
        CGPDFOperatorTableSetCallback(table, "gs") { s, p in T038PresentationPaintReader.invoke(s, p, "gs") }
        CGPDFOperatorTableSetCallback(table, "re") { s, p in T038PresentationPaintReader.invoke(s, p, "re") }
        CGPDFOperatorTableSetCallback(table, "m") { s, p in T038PresentationPaintReader.invoke(s, p, "m") }
        CGPDFOperatorTableSetCallback(table, "l") { s, p in T038PresentationPaintReader.invoke(s, p, "l") }
        CGPDFOperatorTableSetCallback(table, "h") { s, p in T038PresentationPaintReader.invoke(s, p, "h") }
        CGPDFOperatorTableSetCallback(table, "f") { s, p in T038PresentationPaintReader.invoke(s, p, "f") }
        CGPDFOperatorTableSetCallback(table, "f*") { s, p in T038PresentationPaintReader.invoke(s, p, "f") }
        CGPDFOperatorTableSetCallback(table, "F") { s, p in T038PresentationPaintReader.invoke(s, p, "f") }
        CGPDFOperatorTableSetCallback(table, "BT") { s, p in T038PresentationPaintReader.invoke(s, p, "BT") }
        CGPDFOperatorTableSetCallback(table, "ET") { s, p in T038PresentationPaintReader.invoke(s, p, "ET") }
        CGPDFOperatorTableSetCallback(table, "Tf") { s, p in T038PresentationPaintReader.invoke(s, p, "Tf") }
        CGPDFOperatorTableSetCallback(table, "Tm") { s, p in T038PresentationPaintReader.invoke(s, p, "Tm") }
        CGPDFOperatorTableSetCallback(table, "Td") { s, p in T038PresentationPaintReader.invoke(s, p, "Td") }
        CGPDFOperatorTableSetCallback(table, "Tj") { s, p in T038PresentationPaintReader.invoke(s, p, "Tj") }
        CGPDFOperatorTableSetCallback(table, "TJ") { s, p in T038PresentationPaintReader.invoke(s, p, "TJ") }
        CGPDFOperatorTableSetCallback(table, "BDC") { s, p in T038PresentationPaintReader.invoke(s, p, "BDC") }
        CGPDFOperatorTableSetCallback(table, "EMC") { s, p in T038PresentationPaintReader.invoke(s, p, "EMC") }
        CGPDFOperatorTableSetCallback(table, "Do") { s, p in T038PresentationPaintReader.invoke(s, p, "FORBIDDEN") }
        CGPDFOperatorTableSetCallback(table, "Tr") { s, p in T038PresentationPaintReader.invoke(s, p, "ZERO") }
        CGPDFOperatorTableSetCallback(table, "Tc") { s, p in T038PresentationPaintReader.invoke(s, p, "ZERO") }
        CGPDFOperatorTableSetCallback(table, "Tw") { s, p in T038PresentationPaintReader.invoke(s, p, "ZERO") }
        CGPDFOperatorTableSetCallback(table, "Ts") { s, p in T038PresentationPaintReader.invoke(s, p, "ZERO") }
        CGPDFOperatorTableSetCallback(table, "Tz") { s, p in T038PresentationPaintReader.invoke(s, p, "HUNDRED") }
        for op in ["W", "W*", "n", "S", "s", "B", "B*", "b", "b*", "sh", "BI", "ID", "EI", "T*", "'", "\"", "BMC", "MP", "DP", "k", "K", "cs", "CS", "sc", "SC", "scn", "SCN"] {
            // The callback does not capture the loop variable.
            CGPDFOperatorTableSetCallback(table, op) { s, p in T038PresentationPaintReader.invoke(s, p, "FORBIDDEN") }
        }
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(owner).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        try F.require(CGPDFScannerScan(scanner) && !owner.failed && owner.stack.isEmpty && owner.tags.isEmpty && !owner.textOpen && owner.points.isEmpty)
        return owner.draws
    }
    private static func invoke(_ scanner: CGPDFScannerRef, _ pointer: UnsafeMutableRawPointer?, _ op: String) {
        guard let pointer else { CGPDFScannerStop(scanner); return }
        let owner = Unmanaged<T038PresentationPaintReader>.fromOpaque(pointer).takeUnretainedValue()
        do { try owner.apply(scanner, op) } catch { owner.failed = true; CGPDFScannerStop(scanner) }
    }
    private func numbers(_ scanner: CGPDFScannerRef, _ count: Int) throws -> [Double] {
        var result: [Double] = []
        for _ in 0..<count {
            var n: CGPDFReal = 0
            try F.require(CGPDFScannerPopNumber(scanner, &n) && n.isFinite)
            result.insert(Double(n), at: 0)
        }
        return result
    }
    private func name(_ scanner: CGPDFScannerRef) throws -> String {
        var n: UnsafePointer<CChar>?
        try F.require(CGPDFScannerPopName(scanner, &n)); return String(cString: try XCTUnwrap(n))
    }
    private func resource(_ scanner: CGPDFScannerRef, _ category: String, _ name: String) throws -> CGPDFDictionaryRef {
        let object = try XCTUnwrap(CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), category, name))
        var dictionary: CGPDFDictionaryRef?
        try F.require(CGPDFObjectGetValue(object, .dictionary, &dictionary)); return try XCTUnwrap(dictionary)
    }
    private func text(_ value: CGPDFStringRef) throws -> String {
        let count = CGPDFStringGetLength(value), pointer = try XCTUnwrap(CGPDFStringGetBytePtr(value))
        try F.require(count > 0 && count <= 4096)
        let bytes = Data(bytes: pointer, count: count)
        try F.require(bytes.allSatisfy { (32...126).contains($0) })
        return try XCTUnwrap(String(data: bytes, encoding: .ascii))
    }
    private func apply(_ s: CGPDFScannerRef, _ op: String) throws {
        switch op {
        case "q": stack.append(state)
        case "Q": state = try XCTUnwrap(stack.popLast())
        case "cm":
            let n = try numbers(s, 6)
            state.transform = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5]).concatenating(state.transform)
        case "rg": state.color = try numbers(s, 3)
        case "g": state.color = Array(repeating: try numbers(s, 1)[0], count: 3)
        case "gs":
            let dictionary = try resource(s, "ExtGState", name(s)); var alpha: CGPDFReal = 1
            if CGPDFDictionaryGetNumber(dictionary, "ca", &alpha) { state.alpha = Double(alpha) }
        case "re":
            let n = try numbers(s, 4)
            points = [CGPoint(x: n[0], y: n[1]), CGPoint(x: n[0]+n[2], y: n[1]), CGPoint(x: n[0]+n[2], y: n[1]+n[3]), CGPoint(x: n[0], y: n[1]+n[3])]
        case "m": let n = try numbers(s, 2); try F.require(points.isEmpty); points = [CGPoint(x: n[0], y: n[1])]
        case "l": let n = try numbers(s, 2); points.append(CGPoint(x: n[0], y: n[1]))
        case "h": break
        case "f":
            if points.count == 5 && points.first == points.last { points.removeLast() }
            try F.require(points.count == 4)
            let p = points.map { $0.applying(state.transform) }
            try F.require(p[0].y == p[1].y && p[1].x == p[2].x && p[2].y == p[3].y && p[3].x == p[0].x)
            draws.append(.init(tag: tags.last, text: nil, rectangle: [p[0].x, p[0].y, p[1].x-p[0].x, p[3].y-p[0].y].map(Double.init), origin: nil, font: nil, size: 0, color: state.color, alpha: state.alpha)); points = []
        case "BT": try F.require(!textOpen); textOpen = true; state.textMatrix = .identity
        case "ET": try F.require(textOpen); textOpen = false
        case "Tf":
            state.size = try numbers(s, 1)[0]
            let dictionary = try resource(s, "Font", name(s)); var font: UnsafePointer<CChar>?
            try F.require(CGPDFDictionaryGetName(dictionary, "BaseFont", &font)); state.font = String(cString: try XCTUnwrap(font))
        case "Tm":
            let n = try numbers(s, 6); state.textMatrix = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
            try F.require(n[0] == 1 && n[1] == 0 && n[2] == 0 && n[3] == 1)
        case "Td": let n = try numbers(s, 2); state.textMatrix = state.textMatrix.translatedBy(x: n[0], y: n[1])
        case "Tj", "TJ":
            try F.require(textOpen)
            var value = ""
            if op == "Tj" {
                var string: CGPDFStringRef?; try F.require(CGPDFScannerPopString(s, &string)); value = try text(XCTUnwrap(string))
            } else {
                var array: CGPDFArrayRef?; try F.require(CGPDFScannerPopArray(s, &array)); let a = try XCTUnwrap(array)
                for i in 0..<CGPDFArrayGetCount(a) {
                    var string: CGPDFStringRef?
                    if CGPDFArrayGetString(a, i, &string), let string { value += try text(string) }
                    else { var n: CGPDFReal = 0; try F.require(CGPDFArrayGetNumber(a, i, &n) && n == 0) }
                }
            }
            let point = CGPoint.zero.applying(state.textMatrix).applying(state.transform)
            draws.append(.init(tag: tags.last, text: value, rectangle: nil, origin: [Double(point.x), Double(point.y)], font: state.font, size: state.size, color: state.color, alpha: state.alpha))
        case "BDC":
            var object: CGPDFObjectRef?; try F.require(CGPDFScannerPopObject(s, &object)); let o = try XCTUnwrap(object)
            try F.require(try name(s) == "LDUPdfPresentation" && tags.isEmpty)
            var dictionary: CGPDFDictionaryRef?
            if CGPDFObjectGetType(o) == .dictionary { try F.require(CGPDFObjectGetValue(o, .dictionary, &dictionary)) }
            else {
                var key: UnsafePointer<CChar>?; try F.require(CGPDFObjectGetValue(o, .name, &key))
                dictionary = try resource(s, "Properties", String(cString: XCTUnwrap(key)))
            }
            var string: CGPDFStringRef?
            try F.require(CGPDFDictionaryGetString(try XCTUnwrap(dictionary), "Tag", &string))
            let raw = try XCTUnwrap(CGPDFStringCopyTextString(try XCTUnwrap(string))) as String
            _ = try PresentationTagValue(rawValue: raw); tags.append(raw)
        case "EMC": try F.require(!tags.isEmpty); tags.removeLast()
        case "ZERO": try F.require(try numbers(s, 1) == [0])
        case "HUNDRED": try F.require(try numbers(s, 1) == [100])
        default: try F.require(false)
        }
        try F.require(draws.count <= 16 && stack.count <= 32 && points.count <= 5)
    }
}
