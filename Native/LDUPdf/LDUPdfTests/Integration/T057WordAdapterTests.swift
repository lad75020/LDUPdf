import AppKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import XCTest
@testable import LDUPdf

/// Source-prepared only. The parent owns target membership and native execution.
final class T057WordAdapterTests: XCTestCase {
    func testSerializedTypedWordToPDF() throws {
        let source = try fixture()
        let result = try WordAdapter.docxToPDF(source)
        attach(result.data, name: "T057-emitted.pdf", type: "com.adobe.pdf")
        attach(source, name: "T057-input.docx", type: "org.openxmlformats.wordprocessingml.document")
        let pdf = try XCTUnwrap(PDFDocument(data: result.data))
        XCTAssertEqual(pdf.pageCount, 2)
        let first = try XCTUnwrap(pdf.page(at: 0))
        XCTAssertEqual(first.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 360, height: 400))
        let text = try XCTUnwrap(first.string)
        for expected in ["Alpha Bold Italic", "Cell A", "Cell B"] { XCTAssertTrue(text.contains(expected)) }
        XCTAssertLessThan((text as NSString).range(of: "Alpha").location, (text as NSString).range(of: "Cell A").location)
        XCTAssertTrue(try XCTUnwrap(pdf.page(at: 1)?.string).contains("SECOND"))
        let attributed = try XCTUnwrap(first.attributedString)
        for (token, trait) in [("Bold", CTFontSymbolicTraits.traitBold), ("Italic", .traitItalic)] {
            let range = (attributed.string as NSString).range(of: token)
            XCTAssertNotEqual(range.location, NSNotFound)
            let font = try XCTUnwrap(attributed.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(trait == .traitBold ? .bold : .italic))
        }
        let provider = try XCTUnwrap(CGDataProvider(data: result.data as CFData))
        let cgDocument = try XCTUnwrap(CGPDFDocument(provider))
        let page = try XCTUnwrap(cgDocument.page(at: 1))
        var resources: CGPDFDictionaryRef?, objects: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(page.dictionary), "Resources", &resources))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &objects))
        XCTAssertGreaterThan(CGPDFDictionaryGetCount(try XCTUnwrap(objects)), 0)
        try assertSquareImage(page)
        let a = try XCTUnwrap(first.selection(for: (text as NSString).range(of: "Cell A")))
        let b = try XCTUnwrap(first.selection(for: (text as NSString).range(of: "Cell B")))
        XCTAssertEqual(b.bounds(for: first).minX - a.bounds(for: first).minX, 100, accuracy: 1)
        XCTAssertEqual(a.bounds(for: first).midY, b.bounds(for: first).midY, accuracy: 1)
        XCTAssertTrue(result.requiresReview)
    }

    func testEditableDOCXRetainsObservedTextStyleAndSelectedPageOrder() throws {
        let source = try nativePDF()
        XCTAssertThrowsError(try WordAdapter.pdfToDOCX(source, pageOrdinals: [0]))
        let result = try WordAdapter.pdfToDOCX(source, pageOrdinals: [1, 0, 1], policy: .observedTextWithLoss)
        attach(result.data, name: "T057-emitted.docx", type: "org.openxmlformats.wordprocessingml.document")
        attach(source, name: "T057-source.pdf", type: "com.adobe.pdf")
        let package = try ConversionOOXMLPackage(result.data)
        let documentXML = try XCTUnwrap(package.parts[package.mainPart])
        let xml = try XCTUnwrap(String(data: documentXML, encoding: .utf8))
        let readback = T057DOCXReadback()
        let parser = XMLParser(data: documentXML)
        parser.shouldProcessNamespaces = true; parser.delegate = readback
        XCTAssertTrue(parser.parse())
        XCTAssertEqual(readback.paragraphs, ["SECOND", "FIRST", "SECOND"])
        XCTAssertEqual(readback.pageBreaks, 2)
        XCTAssertTrue(readback.runs.contains { $0.text == "FIRST" && $0.bold && !$0.italic })
        XCTAssertEqual(readback.runs.filter { $0.text == "SECOND" && $0.italic && !$0.bold }.count, 2)
        XCTAssertEqual(readback.pageWidth, "7200"); XCTAssertEqual(readback.pageHeight, "8000")
        XCTAssertEqual(xml.components(separatedBy: "SECOND").count - 1, 2)
        XCTAssertTrue(xml.contains("FIRST"))
        XCTAssertLessThan(try XCTUnwrap(xml.range(of: "SECOND")?.lowerBound), try XCTUnwrap(xml.range(of: "FIRST")?.lowerBound))
        XCTAssertTrue(xml.contains("<w:b")); XCTAssertTrue(xml.contains("<w:i"))
        XCTAssertEqual(xml.components(separatedBy: "w:type=\"page\"").count - 1, 2)
        XCTAssertTrue(xml.contains("w:w=\"7200\"")); XCTAssertTrue(xml.contains("w:h=\"8000\""))
        XCTAssertTrue(result.requiresReview)
        XCTAssertTrue(result.reports.contains { $0.property == .graphics && $0.state == .unsupported })
    }

    func testSafeRefusalsAndCancellation() throws {
        for body in ["<w:p><w:hyperlink/></w:p>", "<w:p><w:r><w:tab/></w:r></w:p>",
                     "<w:p><w:r><w:rPr><w:vanish/></w:rPr><w:t>Hidden</w:t></w:r></w:p>",
                     "<w:p><w:r><w:rPr><w:rFonts w:ascii='UnqualifiedFont'/></w:rPr><w:t>Font</w:t></w:r></w:p>",
                     "<w:p><w:r><w:rPr><w:color w:val='FF0000'/></w:rPr><w:t>Red</w:t></w:r></w:p>",
                     "<w:p><w:r><w:rPr><w:sz w:val='288'/></w:rPr><w:t>OVERFLOWOVERFLOW</w:t></w:r></w:p>",
                     "<w:p><w:r><w:t xmlns:other='urn:unqualified' other:required='yes'>Unknown</w:t></w:r></w:p>",
                     "<w:p><w:r><w:t>Before</w:t><w:br w:type='page'/><w:t>After</w:t></w:r></w:p>",
                     "<w:tbl><w:tblGrid><w:gridCol w:w='1000'/></w:tblGrid><w:tr><w:tc><w:p/><w:tbl/></w:tc></w:tr></w:tbl>"] {
            XCTAssertThrowsError(try WordAdapter.docxToPDF(fixture(body: body)))
        }
        XCTAssertThrowsError(try WordAdapter.docxToPDF(fixture(body: "<w:p><w:r><w:t>" + String(repeating: "A", count: 20_001) + "</w:t></w:r></w:p>")))
        XCTAssertThrowsError(try WordAdapter.docxToPDF(fixture(imageExtent: 5_080_000))) {
            XCTAssertEqual($0 as? WordAdapter.Failure, .overflow)
        }
        let breaks = String(repeating: "<w:p><w:r><w:br w:type='page'/><w:t>Page</w:t></w:r></w:p>", count: 65)
        XCTAssertThrowsError(try WordAdapter.docxToPDF(fixture(body: breaks))) {
            XCTAssertEqual($0 as? WordAdapter.Failure, .resourceLimit)
        }
        enum Stop: Error { case requested }
        XCTAssertThrowsError(try WordAdapter.docxToPDF(fixture(), checkCancellation: { throw Stop.requested })) {
            XCTAssertTrue($0 is Stop)
        }
        XCTAssertThrowsError(try WordAdapter.pdfToDOCX(Data(), pageOrdinals: [0], policy: .observedTextWithLoss))
    }

    func testOptionalSourceRefusalAndImageOnlyPDF() throws {
        // An optional source is never silently replaced with fabricated content.
        XCTAssertThrowsError(try WordAdapter.docxToPDF(fixture(body: "<w:p><w:r><w:drawing/></w:r></w:p>")))
        let bytes = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 360, height: 400)
        let context = try XCTUnwrap(CGContext(consumer: try XCTUnwrap(CGDataConsumer(data: bytes)), mediaBox: &box, nil))
        context.beginPDFPage(nil); context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(x: 20, y: 20, width: 80, height: 80)); context.endPDFPage(); context.closePDF()
        XCTAssertThrowsError(try WordAdapter.pdfToDOCX(bytes as Data, pageOrdinals: [0], policy: .observedTextWithLoss))
        if let path = ProcessInfo.processInfo.environment["T057_OPTIONAL_DOCX"] {
            // Optional external fixture is read only when the parent explicitly supplies it.
            let source = try Data(contentsOf: URL(fileURLWithPath: path))
            XCTAssertThrowsError(try WordAdapter.docxToPDF(source)) {
                // Parent supplies a known unsupported Office source for this opt-in control.
                XCTAssertTrue($0 is WordAdapter.Failure || $0 is OperationError)
            }
        }
    }

    func testAmbiguousPDFTableAndLateCancellationRefuse() throws {
        let bytes = NSMutableData(); var box = CGRect(x: 0, y: 0, width: 360, height: 400)
        let context = try XCTUnwrap(CGContext(consumer: try XCTUnwrap(CGDataConsumer(data: bytes)), mediaBox: &box, nil))
        context.beginPDFPage(nil)
        for (text, x, y) in [("A", 30.0, 340.0), ("B", 200.0, 340.0), ("C", 30.0, 300.0), ("D", 200.0, 300.0)] {
            context.textMatrix = .identity; context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName("Helvetica" as CFString, 12, nil)])), context)
        }
        context.endPDFPage(); context.closePDF()
        XCTAssertThrowsError(try WordAdapter.pdfToDOCX(bytes as Data, pageOrdinals: [0], policy: .observedTextWithLoss)) {
            XCTAssertEqual($0 as? WordAdapter.Failure, .ambiguousTable)
        }
        let source = try fixture()
        var checkpoints = 0
        _ = try WordAdapter.docxToPDF(source, checkCancellation: { checkpoints += 1 })
        enum Stop: Error { case late }
        var cancelledCheckpoints = 0
        XCTAssertThrowsError(try WordAdapter.docxToPDF(source, checkCancellation: {
            cancelledCheckpoints += 1
            if cancelledCheckpoints == checkpoints { throw Stop.late }
        })) { XCTAssertTrue($0 is Stop) }
        let pdf = try nativePDF()
        XCTAssertThrowsError(try WordAdapter.pdfToDOCX(pdf, pageOrdinals: Array(repeating: 0, count: 65), policy: .observedTextWithLoss))
    }

    func testBasicNamedStylesAndDirectOverride() throws {
        let body = "<w:p><w:pPr><w:pStyle w:val='Paragraph'/></w:pPr><w:r><w:t>Styled</w:t></w:r><w:r><w:rPr><w:rStyle w:val='Character'/><w:b w:val='0'/></w:rPr><w:t xml:space='preserve'> Override</w:t></w:r></w:p>"
        let styles = "<w:style w:type='paragraph' w:styleId='Paragraph'><w:rPr><w:b/></w:rPr></w:style><w:style w:type='character' w:styleId='Character'><w:rPr><w:i/></w:rPr></w:style>"
        let input = try fixture(body: body, styles: styles)
        let result = try WordAdapter.docxToPDF(input)
        let document = try XCTUnwrap(PDFDocument(data: result.data))
        let text = try XCTUnwrap(document.page(at: 0)?.attributedString)
        XCTAssertEqual(text.string.trimmingCharacters(in: .whitespacesAndNewlines), "Styled Override")
        let first = try XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let second = try XCTUnwrap(text.attribute(.font, at: 7, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(first.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(second.fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertFalse(second.fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertThrowsError(try WordAdapter.docxToPDF(fixture(body: body, styles: styles.replacingOccurrences(of: "<w:b/>", with: "<w:u/>"))))
        attach(input, name: "T057-named-input.docx", type: "org.openxmlformats.wordprocessingml.document")
        attach(result.data, name: "T057-named-output.pdf", type: "com.adobe.pdf")
    }

    func testReconstructedRuledTableAndInlineRGBImage() throws {
        let source = literalPDF()
        let result = try WordAdapter.pdfToDOCX(source, pageOrdinals: [0, 0], policy: .boundedReconstruction)
        attach(source, name: "T057-ruled-image-source.pdf", type: "com.adobe.pdf")
        attach(result.data, name: "T057-ruled-image-output.docx", type: "org.openxmlformats.wordprocessingml.document")

        let package = try ConversionOOXMLPackage(result.data)
        let xml = String(decoding: try XCTUnwrap(package.parts[package.mainPart]), as: UTF8.self)
        XCTAssertEqual(xml.components(separatedBy: "<w:tbl>").count - 1, 2)
        XCTAssertEqual(xml.components(separatedBy: "<w:tr>").count - 1, 4)
        XCTAssertEqual(xml.components(separatedBy: "<w:tc>").count - 1, 8)
        XCTAssertEqual(xml.components(separatedBy: "<wp:inline>").count - 1, 2)
        XCTAssertEqual(xml.components(separatedBy: "w:type=\"page\"").count - 1, 1)
        for occurrence in xml.components(separatedBy: "<w:br w:type=\"page\"/>") {
            var cursor = occurrence.startIndex
            for marker in [">Before</w:t>", "<w:tbl>", ">Alpha</w:t>", ">Beta</w:t>",
                           ">Gamma</w:t>", ">Delta</w:t>", "</w:tbl>", "<wp:inline>",
                           "cx=\"508000\" cy=\"254000\"", ">After</w:t>"] {
                cursor = try XCTUnwrap(occurrence.range(of: marker, range: cursor..<occurrence.endIndex)).upperBound
            }
        }
        let images = try XCTUnwrap(package.relationships[package.mainPart]?.values.filter { $0.kind == "image" })
        XCTAssertEqual(images.count, 2)
        for image in images {
            let png = try XCTUnwrap(package.parts[image.target])
            let reader = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
            let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(reader, 0, nil))
            XCTAssertEqual(decoded.width, 2)
            XCTAssertEqual(decoded.height, 2)
        }
        XCTAssertTrue(result.requiresReview)
        for property in [DocumentLayout.Property.tables, .graphics, .geometry] {
            XCTAssertTrue(result.reports.contains { $0.property == property && $0.state == .requiresReview })
        }
        XCTAssertThrowsError(try WordAdapter.pdfToDOCX(source, pageOrdinals: [0])) {
            XCTAssertEqual($0 as? WordAdapter.Failure, .incompleteSourceEvidence)
        }
    }

    func testReconstructionRefusesAmbiguousAndUnsupportedSource() throws {
        XCTAssertThrowsError(try WordAdapter.pdfToDOCX(literalPDF(ruled: false), pageOrdinals: [0],
                                                       policy: .boundedReconstruction)) {
            XCTAssertEqual($0 as? WordAdapter.Failure, .ambiguousTable)
        }
        for source in [literalPDF(clip: true), literalPDF(imageY: 263), literalPDF(extraImageKey: "/Interpolate true"),
                       literalPDF(imageShear: 1)] {
            XCTAssertThrowsError(try WordAdapter.pdfToDOCX(source, pageOrdinals: [0], policy: .boundedReconstruction))
        }
        XCTAssertThrowsError(try WordAdapter.pdfToDOCX(literalPDF(), pageOrdinals: [1], policy: .boundedReconstruction))
    }

    private func literalPDF(ruled: Bool = true, clip: Bool = false, imageY: Int = 195,
                            extraImageKey: String = "", imageShear: Int = 0) -> Data {
        func show(_ text: String, _ x: Int, _ y: Int) -> String {
            "BT\n/F1 12 Tf\n1 0 0 1 \(x) \(y) Tm\n(\(text)) Tj\nET\n"
        }
        var content = show("Before", 45, 355)
        if ruled {
            for y in [250, 290, 330] { content += "40 \(y) m\n240 \(y) l\nS\n" }
            for x in [40, 140, 240] { content += "\(x) 250 m\n\(x) 330 l\nS\n" }
        }
        content += show("Alpha", 55, 307) + show("Beta", 155, 307)
        content += show("Gamma", 55, 267) + show("Delta", 155, 267)
        content += "q\n"
        if clip { content += "45 195 20 10 re\nW\nn\n" }
        content += "40 \(imageShear) 0 20 45 \(imageY) cm\n/Im1 Do\nQ\n"
        content += show("After", 45, 165)

        let samples = Data([255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0])
        let objects = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Count 1 /Kids [3 0 R] >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 360 400] /Resources << /Font << /F1 5 0 R >> /XObject << /Im1 6 0 R >> >> /Contents 4 0 R >>".utf8),
            Data("<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream".utf8),
            Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8),
            Data("<< /Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length \(samples.count) \(extraImageKey) >>\nstream\n".utf8)
                + samples + Data("\nendstream".utf8)
        ]
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(Data("\(index + 1) 0 obj\n".utf8))
            pdf.append(object)
            pdf.append(Data("\nendobj\n".utf8))
        }
        let xref = pdf.count
        pdf.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { pdf.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        pdf.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return pdf
    }

    private func fixture(body: String? = nil, imageExtent: Int = 457_200, styles: String? = nil) throws -> Data {
        let rawContent = body ?? "<w:p><w:r><w:t xml:space='preserve'>Alpha </w:t></w:r><w:r><w:rPr><w:b/></w:rPr><w:t xml:space='preserve'>Bold </w:t></w:r><w:r><w:rPr><w:i/></w:rPr><w:t>Italic</w:t></w:r></w:p><w:tbl><w:tblGrid><w:gridCol w:w='2000'/><w:gridCol w:w='2000'/></w:tblGrid><w:tr><w:tc><w:p><w:r><w:t>Cell A</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Cell B</w:t></w:r></w:p></w:tc></w:tr></w:tbl><w:p><w:r><w:drawing><wp:inline><wp:extent cx='457200' cy='457200'/><wp:docPr id='1' name='Square'/><a:graphic><a:graphicData uri='http://schemas.openxmlformats.org/drawingml/2006/picture'><pic:pic><pic:nvPicPr><pic:cNvPr id='1' name='Square'/><pic:cNvPicPr/></pic:nvPicPr><pic:blipFill><a:blip r:embed='image'/><a:stretch><a:fillRect/></a:stretch></pic:blipFill><pic:spPr><a:prstGeom prst='rect'><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p><w:p><w:r><w:br w:type='page'/><w:t>SECOND</w:t></w:r></w:p>"
        let content = rawContent.replacingOccurrences(of: "457200", with: String(imageExtent))
        let section = "<w:sectPr><w:pgSz w:w='7200' w:h='8000'/><w:pgMar w:left='400' w:right='400' w:top='400' w:bottom='400'/></w:sectPr>"
        // Independently authored typed envelope; do not use the adapter's writer helper.
        var parts = [
            "[Content_Types].xml": Data("<Types xmlns='http://schemas.openxmlformats.org/package/2006/content-types'><Default Extension='rels' ContentType='application/vnd.openxmlformats-package.relationships+xml'/><Override PartName='/word/document.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml'/></Types>".utf8),
            "_rels/.rels": Data("<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'><Relationship Id='main' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument' Target='word/document.xml'/></Relationships>".utf8),
            "word/document.xml": Data(("<w:document xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main' xmlns:r='http://schemas.openxmlformats.org/officeDocument/2006/relationships' xmlns:wp='http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing' xmlns:a='http://schemas.openxmlformats.org/drawingml/2006/main' xmlns:pic='http://schemas.openxmlformats.org/drawingml/2006/picture'><w:body>" + content + section + "</w:body></w:document>").utf8)
        ]
        if body == nil {
            let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 0, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            let data = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            parts["word/media/image.png"] = data as Data
            parts["word/_rels/document.xml.rels"] = Data("<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'><Relationship Id='image' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/image' Target='media/image.png'/></Relationships>".utf8)
            parts["[Content_Types].xml"] = Data(try XCTUnwrap(String(data: try XCTUnwrap(parts["[Content_Types].xml"]), encoding: .utf8)).replacingOccurrences(of: "</Types>", with: "<Default Extension='png' ContentType='image/png'/></Types>").utf8)
        }
        if let styles {
            parts["word/styles.xml"] = Data("<w:styles xmlns:w='http://schemas.openxmlformats.org/wordprocessingml/2006/main'>\(styles)</w:styles>".utf8)
            parts["word/_rels/document.xml.rels"] = Data("<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'><Relationship Id='styles' Type='http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles' Target='styles.xml'/></Relationships>".utf8)
            parts["[Content_Types].xml"] = Data(try XCTUnwrap(String(data: try XCTUnwrap(parts["[Content_Types].xml"]), encoding: .utf8)).replacingOccurrences(of: "</Types>", with: "<Override PartName='/word/styles.xml' ContentType='application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml'/></Types>").utf8)
        }
        return try ConversionOOXMLPackage.write(parts)
    }

    private func nativePDF() throws -> Data {
        let bytes = NSMutableData(); var box = CGRect(x: 0, y: 0, width: 360, height: 400)
        let context = try XCTUnwrap(CGContext(consumer: try XCTUnwrap(CGDataConsumer(data: bytes)), mediaBox: &box, nil))
        for (text, font) in [("FIRST", "Helvetica-Bold"), ("SECOND", "Helvetica-Oblique")] {
            context.beginPDFPage(nil); context.textMatrix = .identity; context.textPosition = CGPoint(x: 30, y: 340)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: CTFontCreateWithName(font as CFString, 12, nil)])), context)
            context.endPDFPage()
        }
        context.closePDF(); return bytes as Data
    }
    private func assertSquareImage(_ page: CGPDFPage) throws {
        var pixels = [UInt8](repeating: 255, count: 360 * 400 * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 360, height: 400,
                bitsPerComponent: 8, bytesPerRow: 360 * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 360, height: 400))
            context.drawPDFPage(page)
        }
        let rows = (0..<400).filter { y in
            (21...54).allSatisfy { x in
                let i = (y * 360 + x) * 4
                return pixels[i] < 8 && pixels[i + 1] < 8 && pixels[i + 2] < 8
            }
        }
        XCTAssertTrue((34...38).contains(rows.count), "Expected a visible 36 point square at x=20")
        if let y = rows.dropFirst(rows.count / 2).first {
            let black = (0..<360).filter { x in pixels[(y * 360 + x) * 4] < 8 }
            XCTAssertEqual(black.first, 20); XCTAssertEqual(black.last, 55)
        }
    }
    private func attach(_ data: Data, name: String, type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

/// Independent, test-only semantic consumer; never calls WordXML/WordDocument.
private nonisolated final class T057DOCXReadback: NSObject, XMLParserDelegate {
    struct Run { var text = ""; var bold = false; var italic = false }
    var paragraphs: [String] = []
    var runs: [Run] = []
    var active: Run?
    var inText = false
    var pageBreaks = 0
    var pageWidth: String?, pageHeight: String?
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        guard namespaceURI == "http://schemas.openxmlformats.org/wordprocessingml/2006/main" else { parser.abortParsing(); return }
        switch elementName {
        case "p": paragraphs.append("")
        case "r": active = Run()
        case "b": active?.bold = true
        case "i": active?.italic = true
        case "t": inText = true
        case "br": if attributes["w:type"] == "page" { pageBreaks += 1 } else { paragraphs[paragraphs.count - 1] += "\n" }
        case "pgSz": pageWidth = attributes["w:w"]; pageHeight = attributes["w:h"]
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard inText, !paragraphs.isEmpty else { return }
        paragraphs[paragraphs.count - 1] += string; active?.text += string
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        if elementName == "t" { inText = false }
        if elementName == "r", let active { runs.append(active); self.active = nil }
    }
}
