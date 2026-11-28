import AppKit
import CoreGraphics
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import ImageIO
import XCTest
@testable import LDUPdf

@MainActor final class T067ExportReview {
    private(set) var requestedTableReview = false
    private(set) var table: [String] = []
    private(set) var fidelity: [PDFCreationFidelity] = []

    func record(_ disclosure: ConversionCoordinator.Disclosure) {
        if let lines = disclosure.table {
            requestedTableReview = true
            table += lines
        }
        fidelity += disclosure.fidelity
    }
}

struct T067ConversionCell: Encodable {
    let family: String
    let sourceOrder: [Int]
    var checks: [String] = []
    var artifacts: [String] = []
    var review: [String] = []
    var error: String?
    var pass: Bool { error == nil }

    enum CodingKeys: String, CodingKey { case family, sourceOrder, checks, artifacts, review, error, pass }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(family, forKey: .family)
        try box.encode(sourceOrder, forKey: .sourceOrder)
        try box.encode(checks, forKey: .checks)
        try box.encode(artifacts, forKey: .artifacts)
        try box.encode(review, forKey: .review)
        try box.encode(error, forKey: .error)
        try box.encode(pass, forKey: .pass)
    }
}

let t067Paper = CGSize(width: 360, height: 400)
let t067PageTokens = [["Item", "Value", "Code", "42"], ["Second heading", "Second ending"], ["Café", "Amount", "=1+1", "73"]]
let t067PageTranscripts = ["Item\tValue\nCode\t42", "Second heading\nSecond ending", "Café\tAmount\n=1+1\t73"]

func t067RichPDF() -> Data {
    func ascii(_ text: String) -> Data { Data(text.utf8) }
    func stream(_ bytes: Data, entries: String = "") -> Data {
        ascii("<< /Length \(bytes.count) \(entries) >>\nstream\n") + bytes + ascii("\nendstream")
    }
    func page(_ content: Int, font: Int, image: Int? = nil) -> Data {
        let xobjects = image.map { "/XObject << /Im1 \($0) 0 R >>" } ?? ""
        return ascii("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 360 400] /Resources << /Font << /F1 \(font) 0 R >> \(xobjects) >> /Contents \(content) 0 R >>")
    }
    func show(_ token: String, x: Int, y: Int) -> String {
        "BT\n/F1 12 Tf\n1 0 0 1 \(x) \(y) Tm\n\(token) Tj\nET\n"
    }
    func hex(_ bytes: [UInt8]) -> String {
        "<" + bytes.map { String(format: "%02X", Int($0)) }.joined() + ">"
    }
    func table(_ tokens: [String]) -> String {
        let horizontal = [250, 290, 330].map { "40 \($0) m\n240 \($0) l\nS\n" }
        let vertical = [40, 140, 240].map { "\($0) 250 m\n\($0) 330 l\nS\n" }
        let cells = tokens.enumerated().map { show($0.element, x: 55 + ($0.offset % 2) * 100, y: 307 - ($0.offset / 2) * 40) }
        return (horizontal + vertical + cells).joined()
    }
    func image(_ color: [UInt8]) -> Data {
        stream(Data(Array(repeating: color, count: 4).flatMap { $0 }),
               entries: "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8")
    }
    let placeImage = "q\n80 0 0 80 140 160 cm\n/Im1 Do\nQ\n"
    let slideLabels = t067PageTokens[1].enumerated().map {
        show(hex(Array($0.element.utf8)), x: 55, y: 335 - $0.offset * 24)
    }.joined()
    let wordTable = table(t067PageTokens[0].map { "(\($0))" })
    let csvTable = table([hex([67, 97, 102, 233])] + t067PageTokens[2].dropFirst().map { hex(Array($0.utf8)) })
    let objects = [ascii("<< /Type /Catalog /Pages 2 0 R >>"),
                   ascii("<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>"),
                   page(7, font: 6), page(8, font: 11, image: 12), page(10, font: 11, image: 9),
                   ascii("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"),
                   stream(ascii(wordTable)), stream(ascii(placeImage + slideLabels)),
                   image([255, 0, 0]), stream(ascii(placeImage + csvTable)),
                   ascii("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"),
                   image([0, 0, 255])]
    var bytes = ascii("%PDF-1.4\n")
    var offsets: [Int] = []
    for (index, object) in objects.enumerated() {
        offsets.append(bytes.count)
        bytes += ascii("\(index + 1) 0 obj\n") + object + ascii("\nendobj\n")
    }
    let xref = bytes.count
    bytes += ascii("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n")
    for offset in offsets { bytes += ascii(String(format: "%010d 00000 n \n", offset)) }
    bytes += ascii("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
    return bytes
}

func t067Ordered(_ tokens: [String], in text: String, label: String) throws {
    var cursor = text.startIndex
    for token in tokens {
        let match = try t067Value(text.range(of: token, options: .literal, range: cursor..<text.endIndex),
                                  "\(label): missing or out-of-order token \(token.debugDescription)")
        cursor = match.upperBound
    }
}

/// PDFKit's own extraction order is not ground truth for a ruled table (it
/// reads "Item Code Value 42"), so PDF-to-text readback checks presence only.
/// Reading order is asserted on the structured export outputs instead.
func t067Present(_ tokens: [String], in text: String, label: String) throws {
    for token in tokens {
        try t067Require(text.contains(token), "\(label): missing token \(token.debugDescription)")
    }
}

func t067Entries(_ directory: URL) throws -> Set<String> {
    Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
}

@MainActor extension ConversionMatrixTests {
    func testProvedCSVOracleRequiresGridProvenanceAndFormulaDisclosure() throws {
        let bytes = Data("Café,Amount\r\n'=1+1,73\r\n".utf8)
        let generic = PDFCreationFidelity(property: "tables", state: .requiresReview,
                                          reason: "Geometry supplies candidates only; cell types, merges, boundaries and table intent require review.")
        let grid = PDFCreationFidelity(property: "tables", state: .requiresReview,
                                       reason: "One ruled editable-text grid per occurrence; cell bounds describe source text geometry.")
        let formula = PDFCreationFidelity(property: "text", state: .requiresReview,
                                          reason: "Formula-like prefixes are guarded by a leading apostrophe. Changed cells: 1.")
        let proved = T067ExportReview()
        proved.record(.init(fidelity: [generic, grid, formula]))
        XCTAssertNoThrow(try t067CheckProvedCSV(bytes, review: proved))

        let genericOnly = T067ExportReview()
        genericOnly.record(.init(fidelity: [generic, formula]))
        XCTAssertThrowsError(try t067CheckProvedCSV(bytes, review: genericOnly))

        let withoutFormula = T067ExportReview()
        withoutFormula.record(.init(fidelity: [generic, grid]))
        XCTAssertThrowsError(try t067CheckProvedCSV(bytes, review: withoutFormula))

        proved.record(.init(table: []))
        XCTAssertThrowsError(try t067CheckProvedCSV(bytes, review: proved))
    }

    func testHTMLTranscriptOracleRequiresExactUTF8AndOccurrenceOrder() throws {
        let expected = ["Café\t&lt;\n< & \" '\r", "Second page"]
        let first = "Café\t&amp;lt;\n&lt; &amp; &quot; &#39;&#13;"
        func html(_ first: String, _ second: String) -> Data {
            Data("<pre><code>\(first)</code></pre><pre><code>\(second)</code></pre>".utf8)
        }
        let valid = html(first, "Second page")
        let mojibake = first.replacingOccurrences(of: "Café", with: "CafÃ©")
        let flattened = first.replacingOccurrences(of: "\t", with: " ")
        XCTAssertNoThrow(try t067CheckHTMLTranscripts(valid, expected: expected))
        XCTAssertThrowsError(try t067CheckHTMLTranscripts(html(mojibake, "Second page"), expected: expected))
        XCTAssertThrowsError(try t067CheckHTMLTranscripts(html(flattened, "Second page"), expected: expected))
        XCTAssertThrowsError(try t067CheckHTMLTranscripts(html("Second page", first), expected: expected))
        XCTAssertThrowsError(try t067CheckHTMLTranscripts(valid + Data([0xFF]), expected: expected))
        XCTAssertThrowsError(try t067CheckHTMLTranscripts(Data("<!--".utf8) + valid + Data("-->".utf8), expected: expected))
    }

    func qualifyT067Exports() async throws {
        let root = try t067Scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = t067RichPDF()
        let source = try T067PDFReadback(bytes)
        try source.checkSizes(Array(repeating: t067Paper, count: 3))
        try source.imageResource(1)
        try source.imageResource(2)
        for (index, tokens) in t067PageTokens.enumerated() {
            try t067Present(tokens, in: source.text(index), label: "source page \(index + 1)")
        }
        let fixture = try await t067Open(bytes, root: root)
        let families: [ConversionFormat] = [.docx, .xlsx, .pptx, .csv, .rtf, .txt, .png, .jpeg, .tiff, .gif, .xml, .html]
        XCTAssertEqual(Set(families), Set(ConversionRegistry.exports))
        var cells: [T067ConversionCell] = []
        for family in families {
            let pages: [Int] = switch family {
            case .docx, .xlsx: [0]
            case .csv: [2]
            case .pptx: [1, 1]
            case .rtf, .txt, .xml, .html: [1, 0, 2]
            default: [1, 2]
            }
            let base = "export-" + family.rawValue
            var controls = ExportControls()
            controls.format = family
            controls.dpi = "144"
            controls.quality = 0.95
            controls.transparent = false
            controls.multipage = family == .tiff
            let suffix = controls.fileExtension
            let destination = root.appendingPathComponent("\(base).\(suffix)")
            let folder = root.appendingPathComponent(base + "_files", isDirectory: true)
            let fileURLs: [URL] = switch family {
            case .png, .jpeg, .gif: pages.indices.map { root.appendingPathComponent("\(base)-\($0 + 1).\(suffix)") }
            case .html: [destination] + pages.indices.map { folder.appendingPathComponent("page-\($0 + 1).png") }
            default: [destination]
            }
            var cell = T067ConversionCell(family: family.rawValue, sourceOrder: pages)
            let review = T067ExportReview()
            do {
                let before = try t067Entries(root)
                let expectedEntries = family == .html ? [destination.lastPathComponent, folder.lastPathComponent] : fileURLs.map(\.lastPathComponent)
                try t067Require(Set(expectedEntries).isDisjoint(with: before) && !before.contains(destination.lastPathComponent),
                                "Destination was already present")
                let result = try await ConversionCoordinator(reader: fixture.reader).export(fixture.session.sessionID,
                    revision: fixture.revision, pages: pages, options: controls.options(),
                    destination: t067Selection(destination, output: true)) { disclosure in
                        review.record(disclosure)
                        return true
                    }
                cell.artifacts = result.saved.map { family == .html && $0.pathExtension == "png" ? "\(folder.lastPathComponent)/\($0.lastPathComponent)" : $0.lastPathComponent }
                let published = try result.saved.map { url in
                    let output = try Data(contentsOf: url)
                    attachT067(output, name: "t067-\(family.rawValue)-\(url.lastPathComponent)", type: "public.data")
                    return output
                }
                try t067Require(result.failure == nil && result.cleanupWarning == nil && result.htmlFolderResidue == nil,
                                "Export reported \(String(describing: result.failure)); cleanup: \(String(describing: result.cleanupWarning))")
                try t067Require(result.saved.map(\.path) == fileURLs.map(\.path), "Wrong published paths or order")
                try t067Require(try t067Entries(root).subtracting(before) == Set(expectedEntries), "Unexpected publication entries")
                cell.checks.append("exclusive new paths and order")
                cell.checks += try t067VerifyExport(family, urls: fileURLs, bytes: published, source: source, pages: pages, review: review)
            } catch { cell.error = error.localizedDescription + " (\(error))" }
            cell.review = review.table + review.fidelity.map { "\($0.property): \($0.state.rawValue) — \($0.reason)" }
            do {
                try t067Require(try Data(contentsOf: fixture.source) == bytes, "Selected source changed")
                cell.checks.append("source bytes unchanged")
            } catch { cell.error = [cell.error, error.localizedDescription].compactMap { $0 }.joined(separator: "; ") }
            cells.append(cell)
        }
        try attachT067JSON(cells, name: "t067-export-matrix.json")
        for cell in cells where !cell.pass { XCTFail("\(cell.family): \(cell.error ?? "unknown error")") }
        try await fixture.reader.close(session: fixture.session.sessionID, operationID: UUID())
    }
}
