import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import LDUPdf

@MainActor struct T067CreationFixture {
    let client: DocumentWorkerClient
    let coordinator: PDFCreationCoordinator

    init(root: URL) {
        let grants = FileGrantStore()
        let diagnostics = ReaderPublicationDiagnostics()
        let worker = DocumentWorkerClient()
        let publisher = OutputPublisher(grants: grants, privateWorkspaceURL: root,
                                        ioObserver: FileAccessNoopIOObserver(), diagnostics: diagnostics)
        client = worker
        coordinator = PDFCreationCoordinator(client: worker, grants: grants, publisher: publisher,
                                             privateWorkspaceURL: root, diagnostics: diagnostics)
    }
}

private struct T067ImportedPage {
    let size: CGSize
    let tokens: [String]
    var image = false
    var blank = false
    var dominantChannel: Int?
}

private func t067WordInput() throws -> Data {
    let body = "<w:p><w:r><w:t>Word fixture</w:t></w:r></w:p><w:p><w:r><w:t>Word ending</w:t></w:r></w:p><w:sectPr><w:pgSz w:w='7200' w:h='8000'/><w:pgMar w:left='400' w:right='400' w:top='400' w:bottom='400'/></w:sectPr>"
    return try ConversionOOXMLPackage.write([
        "[Content_Types].xml": Data("<Types xmlns='http://schemas.openxmlformats.org/package/2006/content-types'><Default Extension='rels' ContentType='application/vnd.openxmlformats-package.relationships+xml'/><Override PartName='/word/document.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml'/></Types>".utf8),
        "_rels/.rels": Data("<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'><Relationship Id='main' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument' Target='word/document.xml'/></Relationships>".utf8),
        "word/document.xml": Data("<w:document xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'><w:body>\(body)</w:body></w:document>".utf8)
    ])
}

private func t067RasterInput(_ format: ConversionFormat, _ channels: [Int]) throws -> Data {
    let type = switch format {
    case .png: "public.png"
    case .jpeg: "public.jpeg"
    case .tiff: "public.tiff"
    default: "com.compuserve.gif"
    }
    let bytes = NSMutableData()
    let writer = try t067Value(CGImageDestinationCreateWithData(bytes, type as CFString, channels.count, nil), "Missing raster encoder")
    for channel in channels {
        let canvas = try t067Bitmap(width: 48, height: 40)
        canvas.setFillColor(red: channel == 0 ? 1 : 0, green: 0, blue: channel == 2 ? 1 : 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 48, height: 40))
        CGImageDestinationAddImage(writer, try t067Value(canvas.makeImage(), "Missing fixture bitmap"), nil)
    }
    try t067Require(CGImageDestinationFinalize(writer), "Could not encode \(format)")
    return bytes as Data
}

@MainActor private func t067ImportInput(_ format: ConversionFormat?, label: String, root: URL,
                                        fixture: T067CreationFixture, originals: inout [(URL, Data)])
    async throws -> (PDFCreationCoordinator.Input, [T067ImportedPage]) {
    let letter = CGSize(width: 612, height: 792)
    func select(_ bytes: Data, name: String) throws -> FileAccessSelection {
        let url = root.appendingPathComponent(name)
        try bytes.write(to: url, options: .withoutOverwriting)
        originals.append((url, bytes))
        return t067Selection(url)
    }
    guard let format else {
        if label == "blank" {
            return (.blank(width: 300, height: 410), [.init(size: CGSize(width: 300, height: 410), tokens: [], blank: true)])
        }
        return (.paste(.text, Data("Clipboard first\nClipboard next".utf8)),
                [.init(size: letter, tokens: ["Clipboard first", "Clipboard next"])])
    }
    let name = "selected." + (format == .jpeg ? "jpg" : format.rawValue)
    switch format {
    case .pdf:
        let selection = try select(t067RichPDF(), name: name)
        let inspected = try await fixture.coordinator.inspectPDF(selection)
        let ids = inspected.manifest.pageIDs
        try t067Require(ids.count == 3, "Unexpected inspected source page count")
        return (.selected(.init(selection: selection, format: .pdf, pdf: inspected, range: .init(pageIDs: [ids[1], ids[0]]))),
                [.init(size: t067Paper, tokens: t067PageTokens[1], image: true), .init(size: t067Paper, tokens: t067PageTokens[0])])
    case .docx:
        return (.selected(.init(selection: try select(t067WordInput(), name: name), format: format)),
                [.init(size: t067Paper, tokens: ["Word fixture", "Word ending"])])
    case .xlsx:
        let bytes = try ExcelWorkbookWriter.write([[[.text("Sheet alpha")]], [[.text("Sheet beta")]]], check: {})
        let size = CGSize(width: 360, height: 792)
        return (.selected(.init(selection: try select(bytes, name: name), format: format,
                                 sheets: [.init(ordinal: 1, range: "A1:A1"), .init(ordinal: 0, range: "A1:A1")])),
                [.init(size: size, tokens: ["Sheet beta"]), .init(size: size, tokens: ["Sheet alpha"])])
    case .pptx:
        let size = CGSize(width: 320, height: 240)
        let box = CGRect(x: 30, y: 30, width: 180, height: 24)
        let black = PresentationAdapter.Color(red: 0, green: 0, blue: 0)
        let bytes = try PresentationSlides.write(["Slide alpha", "Slide beta"].map {
            PresentationAdapter.Slide(size: size, objects: [.text(box, $0, 12, black)])
        }, check: {})
        return (.selected(.init(selection: try select(bytes, name: name), format: format, slides: [1, 0])),
                [.init(size: size, tokens: ["Slide beta"]), .init(size: size, tokens: ["Slide alpha"])])
    case .rtf, .txt:
        let bytes = format == .rtf ? Data(#"{\rtf1\ansi{\fonttbl{\f0 Helvetica;}}\f0\fs24 Text first\par Text next}"#.utf8)
            : Data("Text first\nText next".utf8)
        return (.selected(.init(selection: try select(bytes, name: name), format: format)),
                [.init(size: letter, tokens: ["Text first", "Text next"])])
    case .png, .jpeg, .tiff, .gif:
        let multi = format == .tiff
        let bytes = try t067RasterInput(format, multi ? [0, 2] : [0])
        let size = CGSize(width: 48, height: 40)
        return (.selected(.init(selection: try select(bytes, name: name), format: format, frames: multi ? [1, 0] : [0])),
                (multi ? [2, 0] : [0]).map { .init(size: size, tokens: [], image: true, dominantChannel: $0) })
    case .html:
        let markup = Data(#"<html><body><p>Bound image</p><img src="images/swatch.png"></body></html>"#.utf8)
        let source = try select(markup, name: name)
        let image = try select(t067RasterInput(.png, [0]), name: "chosen.png")
        return (.selected(.init(selection: source, format: format, htmlImages: ["images/swatch.png": image])),
                [.init(size: letter, tokens: ["Bound image"], image: true)])
    default:
        throw T067EvidenceError(message: "Unexpected import \(format)")
    }
}

@MainActor extension ConversionMatrixTests {
    func qualifyT067Imports() async throws {
        let formats: [ConversionFormat] = [.pdf, .docx, .xlsx, .pptx, .rtf, .txt, .png, .jpeg, .tiff, .gif, .html]
        XCTAssertEqual(Set(formats), Set(ConversionRegistry.inputs))
        var cells: [T067ConversionCell] = []
        for (label, format) in formats.map({ ($0.rawValue, Optional($0)) }) + [("blank", nil), ("clipboard-text", nil)] {
            let root = try t067Scratch()
            defer { try? FileManager.default.removeItem(at: root) }
            let fixture = T067CreationFixture(root: root)
            defer { fixture.client.close() }
            let order: [Int] = switch format {
            case .pdf, .xlsx, .pptx, .tiff: [1, 0]
            default: [0]
            }
            var cell = T067ConversionCell(family: label, sourceOrder: order)
            var originals: [(URL, Data)] = []
            do {
                let (input, expected) = try await t067ImportInput(format, label: label, root: root, fixture: fixture, originals: &originals)
                let before = try t067Entries(root)
                let output = root.appendingPathComponent("created.pdf")
                let destination = t067Selection(output, output: true)
                try t067Require(!before.contains(output.lastPathComponent), "Destination already exists")
                let result = try await fixture.coordinator.create([input], combination: .combined, destinations: [destination]) { reviews in
                    cell.review = reviews.flatMap { review in
                        review.candidate.fidelity.joined().map { "\($0.property): \($0.state.rawValue) — \($0.reason)" }
                    }
                    return true
                }
                try t067Require(result.failure == nil && result.published.map(\.destinationID) == [destination.id],
                                "Unexpected creation receipt: \(String(describing: result.failure))")
                let receipt = try t067Value(result.published.first?.receipt, "Missing publication receipt")
                let published = try Data(contentsOf: output)
                cell.artifacts.append(output.lastPathComponent)
                try t067Require(receipt.outputSHA256 == FoundationStageHostIO.hash(published) && receipt.byteCount == Int64(published.count),
                                "Publication receipt disagrees with readback")
                try t067Require(try t067Entries(root).subtracting(before) == [output.lastPathComponent], "Unexpected output entries")
                cell.checks.append("exclusive new PDF and matching publication receipt")
                let readback = try T067PDFReadback(published)
                try readback.checkSizes(expected.map(\.size))
                cell.checks.append("PDFKit and CoreGraphics page counts, exact media boxes")
                for (index, page) in expected.enumerated() {
                    let text = try readback.text(index)
                    if label == "pdf" { try t067Present(page.tokens, in: text, label: "\(label) page \(index + 1)") }
                    else { try t067Ordered(page.tokens, in: text, label: "\(label) page \(index + 1)") }
                    for token in page.tokens {
                        try t067Require(text.components(separatedBy: token).count == 2, "Duplicate token \(token)")
                    }
                    for token in expected.enumerated().filter({ $0.offset != index }).flatMap({ $0.element.tokens }) {
                        try t067Require(!text.contains(token), "Unexpected text from another occurrence: \(token)")
                    }
                    if page.tokens.isEmpty { try t067Require(text.isEmpty, "Unexpected extractable text") }
                    if page.image { try readback.imageResource(index) }
                    let pixels = try T067Pixels(readback.image(index))
                    try t067Require(pixels.hasInk != page.blank, "Wrong blank/nonblank appearance on page \(index + 1)")
                    if let channel = page.dominantChannel {
                        let rgb = pixels.rgb(pixels.width / 2, pixels.height / 2)
                        try t067Require(rgb[channel] > 200 && rgb.enumerated().allSatisfy { $0.offset == channel || $0.element < 45 },
                                        "Wrong raster color or frame order on page \(index + 1)")
                    }
                }
                cell.checks.append("page-local ordered tokens, Image XObjects and rendered appearance where applicable")
            } catch { cell.error = String(describing: error) }
            do {
                for (url, data) in originals {
                    try t067Require(try Data(contentsOf: url) == data, "Selected input \(url.lastPathComponent) changed")
                }
                if !originals.isEmpty { cell.checks.append("all selected bytes unchanged") }
            } catch { cell.error = [cell.error, String(describing: error)].compactMap { $0 }.joined(separator: "; ") }
            cells.append(cell)
        }
        try attachT067JSON(cells, name: "t067-import-matrix.json")
        for cell in cells where !cell.pass { XCTFail("\(cell.family): \(cell.error ?? "unknown error")") }
    }
}
