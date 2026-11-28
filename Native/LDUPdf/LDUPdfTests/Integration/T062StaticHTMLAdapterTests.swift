import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import XCTest
@testable import LDUPdf

final class T062StaticHTMLAdapterTests: XCTestCase {
    func testImportKeepsSelectableTextAndPaintsAuthorizedRaster() throws {
        let html = Data("""
        <!doctype html><html><body><h1>Sample &amp; caf\u{e9}</h1>
        <div><p style="text-align: center"><strong>Bold</strong> and <em>italic</em>.</p>
        <img src="images/sample.png" alt="Red swatch"><p>After image</p></div></body></html>
        """.utf8)
        let image = try redPNG()
        attach(html, "import-input.html", "public.html")
        attach(image, "import-input-sample.png", "public.png")
        let output = try StaticHTMLAdapter.toPDF(html, localImages: ["images/sample.png": image])
        attach(output.pdf, "import-output.pdf", "com.adobe.pdf")
        let pdf = try XCTUnwrap(PDFDocument(data: output.pdf))
        XCTAssertEqual(pdf.pageCount, 1)
        let page = try XCTUnwrap(pdf.page(at: 0))
        let value = try XCTUnwrap(page.string)
        XCTAssertTrue(value.contains("Sample & caf\u{e9}"))
        XCTAssertTrue(value.contains("Bold and italic."))
        // PDFKit groups differently aligned blocks by column. Assert physical reading
        // order here; the independent Poppler check verifies serialized text order.
        let documentText = value as NSString
        let labels = ["Sample & café", "Bold and italic.", "After image"]
        let boxes = try labels.map { label in
            let range = documentText.range(of: label)
            XCTAssertNotEqual(range.location, NSNotFound)
            return try XCTUnwrap(page.selection(for: range)).bounds(for: page)
        }
        XCTAssertTrue(boxes.allSatisfy { !$0.isEmpty })
        XCTAssertGreaterThan(boxes[0].midY, boxes[1].midY)
        XCTAssertGreaterThan(boxes[1].midY, boxes[2].midY)
        let nativePage = try XCTUnwrap(page.pageRef)
        let canvas = try bitmap(612, 792)
        canvas.drawPDFPage(nativePage)
        // Scan the image's known left inset, independent of line metrics.
        let raw = try XCTUnwrap(canvas.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertTrue((0..<792).contains { row in
            let offset = row * canvas.bytesPerRow + 38 * 4
            return raw[offset] >= 245 && raw[offset + 1] <= 10 && raw[offset + 2] <= 10
        })
    }

    func testClosedGrammarAndExactAssetKeys() throws {
        let image = try redPNG()
        let cases = [
            "<section>Extra block</section>",
            "<p style=\"letter-spacing: 1px\">Spacing</p>",
            "<p style=\"text-align: left; text-align: right\">Duplicate</p>",
            "<p title=\"Note\">Note</p>",
            "<p><em>Unfinished</p>",
            "<p>&copy;</p>",
            "<img src=\"Images/sample.png\">",
            "<img src=\"../sample.png\">",
            "<img src=\"images//sample.png\">",
            "<img src=\"images/sample%20red.png\">",
            "<img src=\"sample.svg\">",
            "<img src=\"images/wrong.png\">"
        ]
        for (index, fragment) in cases.enumerated() {
            let input = Data(fragment.utf8)
            attach(input, "refused-\(index).html", "public.html")
            XCTAssertThrowsError(try StaticHTMLAdapter.toPDF(input, localImages: [
                "images/sample.png": image, "../sample.png": image,
                "images//sample.png": image, "images/sample%20red.png": image,
                "sample.svg": image, "images/wrong.png": Data("plain bytes".utf8)
            ]), fragment)
        }
        XCTAssertThrowsError(try StaticHTMLAdapter.toPDF(Data([0xff]), localImages: [:]))
        let oversized = Data(repeating: 32, count: 256 * 1024 + 1)
        XCTAssertThrowsError(try StaticHTMLAdapter.toPDF(oversized, localImages: [:]))
        let deep = String(repeating: "<div>", count: 17) + "<p>Text</p>" +
            String(repeating: "</div>", count: 17)
        XCTAssertThrowsError(try StaticHTMLAdapter.toPDF(Data(deep.utf8), localImages: [:]))
    }

    func testExportPreservesSelectedOccurrencesPixelsAndEscapedText() throws {
        let pdf = sourcePDF()
        attach(pdf, "export-input.pdf", "com.adobe.pdf")
        let output = try StaticHTMLAdapter.fromPDF(pdf, pageOrdinals: [1, 0, 1])
        attach(output.html, "export-output.html", "public.html")
        XCTAssertEqual(output.sourceOrdinals, [1, 0, 1])
        XCTAssertTrue(output.requiresReview)
        XCTAssertTrue(output.reports.contains { $0.property == .geometry && $0.reason.contains("150%") })
        let html = try XCTUnwrap(String(data: output.html, encoding: .utf8))
        let expected = ["Blue &amp; &lt;two&gt;", "Red &amp; &lt;one&gt;", "Blue &amp; &lt;two&gt;"]
        let sections = html.components(separatedBy: "<section>").dropFirst()
        XCTAssertEqual(sections.count, expected.count)
        for (index, pair) in zip(sections, expected).enumerated() {
            let key = "page-\(index + 1).png"
            XCTAssertTrue(pair.0.contains("src=\"\(key)\""))
            XCTAssertTrue(pair.0.contains(pair.1))
            let bytes = try XCTUnwrap(output.localImages[key])
            attach(bytes, key, "public.png")
            let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(image.width, 360)
            XCTAssertEqual(image.height, 240)
            let pixel = try bitmap(1, 1)
            let interior = try XCTUnwrap(image.cropping(to: CGRect(x: 20, y: 20, width: 1, height: 1)))
            pixel.draw(interior, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let bytesAtPixel = try XCTUnwrap(pixel.data).assumingMemoryBound(to: UInt8.self)
            XCTAssertGreaterThanOrEqual(bytesAtPixel[index == 1 ? 0 : 2], 245)
            XCTAssertLessThanOrEqual(bytesAtPixel[index == 1 ? 2 : 0], 10)
        }
        XCTAssertEqual(output.localImages.count, 3)
        XCTAssertThrowsError(try StaticHTMLAdapter.fromPDF(pdf, pageOrdinals: [2]))
    }

    func testT104HTMLAdmissionChargesRepeatedEncodedAndDecodedOccurrences() throws {
        let pdf = sourcePDF()
        let totals: [WritableKeyPath<T035PDFSyntax.SelectedContentLimits, Int>] = [\.totalEncoded, \.totalDecoded]
        for total in totals {
            var limits = T035PDFSyntax.SelectedContentLimits()
            limits[keyPath: total] = 150
            XCTAssertEqual(try StaticHTMLAdapter.fromPDF(pdf, pageOrdinals: [0], contentLimits: limits).sourceOrdinals, [0])
            XCTAssertThrowsError(try StaticHTMLAdapter.fromPDF(pdf, pageOrdinals: [0, 0], contentLimits: limits)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
            }
        }
    }

    func testExportRefusesUnsupportedVisibleAnnotation() throws {
        let pdf = try XCTUnwrap(PDFDocument(data: sourcePDF()))
        let page = try XCTUnwrap(pdf.page(at: 0))
        page.addAnnotation(PDFAnnotation(bounds: CGRect(x: 8, y: 8, width: 45, height: 25),
                                         forType: .square, withProperties: nil))
        let input = try XCTUnwrap(pdf.dataRepresentation())
        attach(input, "refused-annotation.pdf", "com.adobe.pdf")
        XCTAssertThrowsError(try StaticHTMLAdapter.fromPDF(input, pageOrdinals: [0]))
    }

    private func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        return try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                       bytesPerRow: width * 4, space: space,
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                           CGBitmapInfo.byteOrder32Big.rawValue))
    }

    private func redPNG() throws -> Data {
        let canvas = try bitmap(24, 12)
        canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 24, height: 12))
        let image = try XCTUnwrap(canvas.makeImage())
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return bytes as Data
    }

    private func sourcePDF() -> Data {
        // Hand-authored inputs keep operator expectations independent of the adapter.
        func stream(_ paint: String) -> String {
            "<< /Length \(paint.utf8.count) >>\nstream\n\(paint)endstream"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 180 120] /Resources 5 0 R /Contents 7 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 180 120] /Resources 5 0 R /Contents 8 0 R >>",
            "<< /Font << /F1 6 0 R >> >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            stream("1 0 0 rg 0 0 180 120 re f 1 g 8 22 164 35 re f 0 g BT /F1 14 Tf 1 0 0 1 16 36 Tm (Red & <one>) Tj ET\n"),
            stream("0 0 1 rg 0 0 180 120 re f 1 g 8 22 164 35 re f 0 g BT /F1 14 Tf 1 0 0 1 16 36 Tm (Blue & <two>) Tj ET\n")
        ]
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xref = pdf.count
        pdf.append(contentsOf: "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
        for offset in offsets {
            pdf.append(contentsOf: (String(format: "%010d", Int32(offset)) + " 00000 n \n").utf8)
        }
        pdf.append(contentsOf: "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return pdf
    }

    private func attach(_ data: Data, _ name: String, _ uti: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: uti)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
