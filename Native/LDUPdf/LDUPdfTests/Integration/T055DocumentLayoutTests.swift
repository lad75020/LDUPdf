import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Native in-memory fixtures; no adapter, transport, file or prototype dependency.
final class T055DocumentLayoutTests: XCTestCase {
    func testUnicodeSelectedOrderDuplicatesGeometryAndSourceBytes() throws {
        let source = try pdf([[.init("café Ω", 40, 220)], [.init("SECOND", 60, 180)]])
        let original = source
        let result = try DocumentLayout.extract(source, pageOrdinals: [1, 0, 1])
        XCTAssertEqual(source, original)
        XCTAssertEqual(result.pages.map(\.sourceOrdinal), [1, 0, 1])
        XCTAssertEqual(result.pages.map { $0.blocks.map(\.text).joined() }, ["SECOND", "café Ω", "SECOND"])
        XCTAssertEqual(result.pages[0].mediaBox, CGRect(x: 0, y: 0, width: 320, height: 280))
        let bounds = try XCTUnwrap(result.pages[1].blocks.first?.bounds)
        XCTAssertEqual(bounds.minX, 40, accuracy: 1)
        XCTAssertTrue((215...240).contains(bounds.midY))
        XCTAssertTrue(result.pages[1].mediaBox.contains(bounds))
        let spans = result.pages[1].blocks.flatMap(\.spans)
        XCTAssertEqual(Array(spans.map(\.text).joined().utf16), Array("café Ω".utf16))
        XCTAssertTrue(spans.allSatisfy { !$0.fontName.isEmpty && abs($0.fontSize - 12) < 0.01 })
        XCTAssertEqual(result, try DocumentLayout.extract(source, pageOrdinals: [1, 0, 1]))
        XCTAssertTrue(result.pages.allSatisfy { $0.reports.contains { $0.property == .graphics && $0.state == .unassessed } })
        XCTAssertTrue(result.requiresReview)
    }

    func testTableCandidatesKeepExactTextTypesAndDemandReview() throws {
        let source = try pdf([[.init("Item", 30, 220), .init("Value", 200, 220),
                              .init("=SUM(A1)", 30, 180), .init("007", 200, 180),
                              .init("-2", 30, 140), .init("@name", 200, 140)]])
        let page = try DocumentLayout.extract(source, pageOrdinals: [0]).pages[0]
        let table = try XCTUnwrap(page.tableCandidates.first)
        XCTAssertEqual(table.rows.map { $0.map(\.text) }, [["Item", "Value"], ["=SUM(A1)", "007"], ["-2", "@name"]])
        XCTAssertTrue(table.rows.flatMap { $0 }.allSatisfy { $0.kind == .text })
        XCTAssertTrue(table.requiresReview, "Aligned PDF text cannot prove source table semantics")
        XCTAssertTrue(page.reports.contains { $0.property == .tables && $0.state == .requiresReview })
    }

    func testRaggedColumnsAreAmbiguousWithoutInventedEmptyCells() throws {
        let source = try pdf([[.init("A", 30, 220), .init("B", 200, 220), .init("C", 30, 180)]])
        let page = try DocumentLayout.extract(source, pageOrdinals: [0]).pages[0]
        XCTAssertTrue(page.reports.contains { $0.property == .tables && $0.state == .requiresReview })
        XCTAssertEqual(page.blocks.map(\.text).joined(), "ABC")
        XCTAssertEqual(Array(page.nativeText.utf16), Array(try XCTUnwrap(PDFDocument(data: source)?.page(at: 0)?.string).utf16))
        XCTAssertNotEqual(page.nativeText, "ABC")
        XCTAssertFalse(page.tableCandidates.flatMap(\.rows).flatMap { $0 }.contains { $0.text.isEmpty })
        XCTAssertTrue(page.reports.contains { $0.property == .text && $0.state == .requiresReview },
                      "Blocks cannot claim to preserve native separators between cells")
    }

    func testMixedReadingOrderAndOverlapRefuseRatherThanReorder() throws {
        let reversed = try pdf([[.init("LOW", 30, 80), .init("HIGH", 30, 220)]])
        // PDFKit may choose visual order itself. Either an explicit refusal or
        // an observed native-order report is required, never certified order.
        do {
            let page = try DocumentLayout.extract(reversed, pageOrdinals: [0]).pages[0]
            XCTAssertTrue(page.reports.contains { $0.property == .readingOrder && $0.state == .requiresReview })
        } catch { XCTAssertEqual(error as? DocumentLayout.Failure, .ambiguousGeometry) }
        let overlap = try pdf([[.init("FIRST", 30, 180), .init("SECOND", 31, 181)]])
        XCTAssertThrowsError(try DocumentLayout.extract(overlap, pageOrdinals: [0])) {
            XCTAssertEqual($0 as? DocumentLayout.Failure, .ambiguousGeometry)
        }
    }

    func testLimitsAdmissionAndCooperativeCancellation() throws {
        let source = try pdf([[.init("bounded text", 30, 180)]])
        var limits = DocumentLayout.Limits()
        limits.sourceBytes = source.count - 1
        XCTAssertThrowsError(try DocumentLayout.extract(source, pageOrdinals: [0], limits: limits)) {
            XCTAssertEqual($0 as? DocumentLayout.Failure, .resourceLimit)
        }
        limits = .init(); limits.characters = 3
        XCTAssertThrowsError(try DocumentLayout.extract(source, pageOrdinals: [0], limits: limits)) {
            XCTAssertEqual($0 as? DocumentLayout.Failure, .resourceLimit)
        }
        XCTAssertThrowsError(try DocumentLayout.extract(source, pageOrdinals: [1]))
        XCTAssertThrowsError(try DocumentLayout.extract(Data("not PDF".utf8), pageOrdinals: [0]))
        var checks = 0
        XCTAssertThrowsError(try DocumentLayout.extract(source, pageOrdinals: [0], checkCancellation: {
            checks += 1
            if checks == 8 { throw DocumentLayout.Failure.cancelled }
        })) { XCTAssertEqual($0 as? DocumentLayout.Failure, .cancelled) }
        XCTAssertEqual(checks, 8)
    }

    func testCoreTextMeasuresWrapsAndActuallyRenders() throws {
        let input = DocumentLayout.TextInput(text: "café Ω one two three four five six seven eight nine", fontName: "Helvetica", fontSize: 18)
        let result = try DocumentLayout.layout(input, size: CGSize(width: 140, height: 200))
        XCTAssertGreaterThan(result.lines.count, 1)
        XCTAssertEqual(result.consumedUTF16, input.text.utf16.count)
        XCTAssertTrue(result.lines.allSatisfy { $0.width > 0 && $0.ascent > 0 && $0.baseline.y > 0 })
        let independentFont = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        let first = try XCTUnwrap(result.lines.first)
        let substring = (input.text as NSString).substring(with: NSRange(location: first.location, length: first.length))
        let reference = CTLineCreateWithAttributedString(NSAttributedString(string: substring, attributes: [.font: independentFont]))
        XCTAssertEqual(first.width, CGFloat(CTLineGetTypographicBounds(reference, nil, nil, nil)), accuracy: 0.01)
        XCTAssertEqual(result.rgba.count, 140 * 200 * 4)
        XCTAssertTrue(stride(from: 0, to: result.rgba.count, by: 4).contains { result.rgba[$0] < 240 })
        XCTAssertEqual(result, try DocumentLayout.layout(input, size: CGSize(width: 140, height: 200)))
    }

    func testMissingFontAndGlyphFallbackAreDisclosed() throws {
        let result = try DocumentLayout.layout(.init(text: "Hello 世界", fontName: "T055-Definitely-Missing-Font", fontSize: 18), size: CGSize(width: 250, height: 100))
        XCTAssertTrue(result.reports.contains { $0.property == .fonts && $0.state == .substituted })
        XCTAssertFalse(result.actualFonts.isEmpty)
        XCTAssertFalse(result.actualFonts.contains("T055-Definitely-Missing-Font"))
        XCTAssertThrowsError(try DocumentLayout.layout(.init(text: String(repeating: "overflow ", count: 100), fontName: "Helvetica", fontSize: 18), size: CGSize(width: 30, height: 20))) {
            XCTAssertEqual($0 as? DocumentLayout.Failure, .layoutOverflow)
        }
        XCTAssertThrowsError(try DocumentLayout.layout(.init(text: "x", fontName: "Helvetica", fontSize: .nan), size: CGSize(width: 100, height: 100)))
    }

    func testColorEmojiWithoutAnOutlineDoesNotCertifyContainment() throws {
        XCTAssertThrowsError(try DocumentLayout.layout(.init(text: "😀", fontName: "AppleColorEmoji", fontSize: 24),
                                                       size: CGSize(width: 120, height: 120))) {
            XCTAssertEqual($0 as? DocumentLayout.Failure, .unsupportedText)
        }
    }

    func testKnownFontCJKFallbackAndLineBreaks() throws {
        let input = DocumentLayout.TextInput(text: "Latin\n世界", fontName: "Helvetica", fontSize: 18)
        let result = try DocumentLayout.layout(input, size: CGSize(width: 200, height: 120))
        XCTAssertEqual(result.consumedUTF16, input.text.utf16.count)
        XCTAssertEqual(result.lines.count, 2)
        XCTAssertGreaterThan(result.actualFonts.count, 1)
        XCTAssertTrue(result.reports.contains { $0.property == .fonts && $0.state == .substituted })
        XCTAssertGreaterThan(result.lines[0].baseline.y, result.lines[1].baseline.y)
    }

    func testAggregateBudgetsAndLayoutCancellationCannotReturnPartialSuccess() throws {
        let source = try pdf([[.init("repeat", 30, 180)]])
        let nativeCount = try XCTUnwrap(PDFDocument(data: source)?.page(at: 0)).numberOfCharacters
        var limits = DocumentLayout.Limits(); limits.characters = nativeCount
        XCTAssertThrowsError(try DocumentLayout.extract(source, pageOrdinals: [0, 0], limits: limits)) {
            XCTAssertEqual($0 as? DocumentLayout.Failure, .resourceLimit)
        }
        limits = .init(); limits.pixels = 100
        XCTAssertThrowsError(try DocumentLayout.layout(.init(text: "x", fontName: "Helvetica", fontSize: 12), size: CGSize(width: 100, height: 100), limits: limits)) {
            XCTAssertEqual($0 as? DocumentLayout.Failure, .resourceLimit)
        }
        limits = .init(); limits.pages = 101
        XCTAssertThrowsError(try DocumentLayout.extract(source, pageOrdinals: [0], limits: limits))
        var checks = 0
        XCTAssertThrowsError(try DocumentLayout.layout(.init(text: "cancel here", fontName: "Helvetica", fontSize: 12), size: CGSize(width: 100, height: 100), checkCancellation: {
            checks += 1
            if checks == 3 { throw DocumentLayout.Failure.cancelled }
        })) { XCTAssertEqual($0 as? DocumentLayout.Failure, .cancelled) }
        XCTAssertEqual(checks, 3)
    }

    func testRotationAndAnnotationPropertiesAreExplicit() throws {
        let bytes = try pdf([[.init("visible", 30, 180)]])
        let doc = try XCTUnwrap(PDFDocument(data: bytes))
        let page = try XCTUnwrap(doc.page(at: 0))
        page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 10, y: 10, width: 20, height: 20), forType: .text, withProperties: nil))
        let annotated = try XCTUnwrap(doc.dataRepresentation())
        let result = try DocumentLayout.extract(annotated, pageOrdinals: [0])
        XCTAssertTrue(result.pages[0].reports.contains { $0.property == .annotations && $0.state == .unsupported })
        page.rotation = 90
        XCTAssertThrowsError(try DocumentLayout.extract(try XCTUnwrap(doc.dataRepresentation()), pageOrdinals: [0])) {
            XCTAssertEqual($0 as? DocumentLayout.Failure, .unsupportedGeometry)
        }
    }

    private struct Label {
        let text: String; let x: CGFloat; let y: CGFloat
        init(_ text: String, _ x: CGFloat, _ y: CGFloat) { self.text = text; self.x = x; self.y = y }
    }

    private func pdf(_ pages: [[Label]]) throws -> Data {
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 320, height: 280)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for labels in pages {
            context.beginPDFPage(nil)
            for label in labels {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: label.text, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 12, nil)]))
                context.textPosition = CGPoint(x: label.x, y: label.y)
                CTLineDraw(line, context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
}
