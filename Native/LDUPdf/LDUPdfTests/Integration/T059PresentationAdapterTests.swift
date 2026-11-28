import CoreGraphics
import Foundation
import PDFKit
import XCTest
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

@MainActor final class T059PresentationAdapterTests: XCTestCase {
    func testEditableExportAndSelectedSlideComposition() throws {
        let source = fixture()
        let pptx = try PresentationAdapter.pdfToPPTX(source, pageOrdinals: [1, 0]).data
        let package = try ConversionOOXMLPackage(pptx)
        XCTAssertEqual(package.family, .powerPoint)
        let first = try slideXML(package, 1)
        let second = try slideXML(package, 2)
        XCTAssertEqual(try first.nodes(forXPath: "//*[local-name()='t']").map(\.stringValue), ["Slide B"])
        XCTAssertEqual(try second.nodes(forXPath: "//*[local-name()='t']").map(\.stringValue), ["Slide A"])

        let objects = try first.nodes(forXPath: "//*[local-name()='spTree']/*[local-name()='sp' or local-name()='pic']")
        XCTAssertEqual(objects.map(\.localName), ["sp", "pic", "sp"])
        let geometry = try objects.map { object in
            try object.nodes(forXPath: ".//*[local-name()='off' or local-name()='ext']").flatMap { node in
                let element = try XCTUnwrap(node as? XMLElement)
                return element.localName == "off"
                    ? ["x", "y"].compactMap { element.attribute(forName: $0)?.stringValue }
                    : ["cx", "cy"].compactMap { element.attribute(forName: $0)?.stringValue }
            }
        }
        XCTAssertEqual(geometry[0], ["381000", "1016000", "1016000", "381000"])
        XCTAssertEqual(geometry[1], ["1270000", "1016000", "508000", "508000"])
        XCTAssertEqual(Array(geometry[2].prefix(2)), ["254000", "609600"])
        XCTAssertEqual(try objects[0].nodes(forXPath: ".//*[local-name()='prstGeom']/@prst").first?.stringValue, "rect")
        XCTAssertEqual(try objects[2].nodes(forXPath: ".//*[local-name()='cNvSpPr']/@txBox").first?.stringValue, "1")
        let imageLink = try XCTUnwrap(package.relationships["ppt/slides/slide1.xml"]?.values.first { $0.kind == "image" })
        let image = try XCTUnwrap(package.parts[imageLink.target])
        XCTAssertTrue(image.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))

        // Reverse relationship-list order independently of part filenames.
        var parts = package.parts
        let path = "ppt/presentation.xml"
        let main = try XMLDocument(data: XCTUnwrap(parts[path]), options: [.nodeLoadExternalEntitiesNever])
        let list = try XCTUnwrap(main.nodes(forXPath: "//*[local-name()='sldIdLst']").first as? XMLElement)
        let ids = try XCTUnwrap(list.children)
        XCTAssertEqual(ids.count, 2)
        for id in ids { id.detach() }
        for id in ids.reversed() { list.addChild(id) }
        parts[path] = main.xmlData
        let importSource = try ConversionOOXMLPackage.write(parts)
        let pdf = try PresentationAdapter.pptxToPDF(importSource, slideOrdinals: [1, 0, 1]).data
        let document = try XCTUnwrap(PDFDocument(data: pdf))
        XCTAssertEqual(document.pageCount, 3)
        for (index, label) in ["Slide B", "Slide A", "Slide B"].enumerated() {
            let page = try XCTUnwrap(document.page(at: index))
            XCTAssertEqual(page.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 240, height: 180))
            XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines), label)
            let reference = try XCTUnwrap(page.pageRef)
            let red = try sample(reference, x: 50, y: 85)
            XCTAssertGreaterThan(red[0], 220)
            XCTAssertLessThan(red[1], 35)
            XCTAssertLessThan(red[2], 35)
            let overlap = try sample(reference, x: 105, y: 95)
            XCTAssertLessThan(overlap[0], 60)
            XCTAssertGreaterThan(overlap[2], 195)
        }
        attach(source, "T059-source.pdf", "com.adobe.pdf")
        attach(pptx, "T059-editable.pptx", "org.openxmlformats.presentationml.presentation")
        attach(importSource, "T059-reordered.pptx", "org.openxmlformats.presentationml.presentation")
        attach(pdf, "T059-composed.pdf", "com.adobe.pdf")
    }

    func testTransparentPDFRectangleRetainsGeometryAlphaAndPaintOrder() throws {
        let source = fixture(extra: "q\n/half gs\n0 1 0 rg\n90 80 30 20 re\nf\nQ\n150 20 10 10 re\nf\n",
                             graphicsStates: "/half << /ca 0.5 >>")
        attach(source, "T059-layered-source.pdf", "com.adobe.pdf")
        let pptx = try PresentationAdapter.pdfToPPTX(source, pageOrdinals: [0]).data
        let xml = try slideXML(ConversionOOXMLPackage(pptx), 1)
        let objects = try xml.nodes(forXPath: "//*[local-name()='spTree']/*[local-name()='sp' or local-name()='pic']")
        XCTAssertEqual(objects.map(\.localName), ["sp", "pic", "sp", "sp", "sp"])
        let overlay = try XCTUnwrap(objects.dropLast().last)
        let restored = try XCTUnwrap(objects.last)
        XCTAssertEqual(try restored.nodes(forXPath: ".//*[local-name()='srgbClr' and @val='000000' and not(*)]").count, 1)
        XCTAssertEqual(try overlay.nodes(forXPath: ".//*[local-name()='srgbClr' and @val='00FF00']/*[local-name()='alpha']/@val").first?.stringValue, "50000")
        XCTAssertEqual(try overlay.nodes(forXPath: ".//*[local-name()='off' and @x='1143000' and @y='1016000']").count, 1)
        XCTAssertEqual(try overlay.nodes(forXPath: ".//*[local-name()='ext' and @cx='381000' and @cy='254000']").count, 1)
        attach(pptx, "T059-layered-editable.pptx", "org.openxmlformats.presentationml.presentation")

        let unknownBlend = fixture(extra: "/half gs\n90 80 30 20 re\nf\n",
                                   graphicsStates: "/half << /ca 0.5 /BM /Multiply >>")
        XCTAssertThrowsError(try PresentationAdapter.pdfToPPTX(unknownBlend, pageOrdinals: [0]))
    }

    func testCombinedQuartzTextAndVectorQualificationProbe() throws {
        let storage = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: storage))
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
        context.textPosition = CGPoint(x: 36, y: 740)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "T018_PARAGRAPH", attributes: attrs)), context)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.5))
        context.fill(CGRect(x: 36, y: 500, width: 72, height: 72))
        context.endPDFPage()
        context.closePDF()
        let source = storage as Data
        attach(source, "T059-combined-Quartz-source.pdf", "com.adobe.pdf")
        let output = try PresentationAdapter.pdfToPPTX(source, pageOrdinals: [0])
        attach(output.data, "T059-combined-Quartz-editable.pptx", "org.openxmlformats.presentationml.presentation")
        XCTAssertTrue(output.requiresReview)
        XCTAssertTrue(output.reports.contains { $0.property == .fonts && $0.state == .substituted })
        XCTAssertTrue(output.reports.contains { $0.property == .geometry && $0.state == .requiresReview })

        let package = try ConversionOOXMLPackage(output.data)
        XCTAssertFalse(package.parts.keys.contains { $0.hasPrefix("ppt/media/") })
        let xml = try slideXML(package, 1)
        let paint = try xml.nodes(forXPath: "//*[local-name()='spTree']/*[local-name()='sp' or local-name()='pic']")
        XCTAssertEqual(paint.map(\.localName), ["sp", "sp"])
        let text = try XCTUnwrap(paint.first)
        XCTAssertEqual(try text.nodes(forXPath: ".//*[local-name()='cNvSpPr']/@txBox").first?.stringValue, "1")
        XCTAssertEqual(try text.nodes(forXPath: ".//*[local-name()='txBody']//*[local-name()='t']").map(\.stringValue),
                       ["T018_PARAGRAPH"])
        XCTAssertEqual(try text.nodes(forXPath: ".//*[local-name()='rPr']/@sz").first?.stringValue, "1400")
        XCTAssertEqual(try text.nodes(forXPath: ".//*[local-name()='latin']/@typeface").first?.stringValue, "Helvetica")
        XCTAssertEqual(try text.nodes(forXPath: ".//*[local-name()='off' and @x='457200' and @y='482600']").count, 1)

        let rectangle = try XCTUnwrap(paint.last)
        XCTAssertTrue(try rectangle.nodes(forXPath: ".//*[local-name()='txBody']").isEmpty)
        XCTAssertEqual(try rectangle.nodes(forXPath: ".//*[local-name()='prstGeom']/@prst").first?.stringValue, "rect")
        XCTAssertEqual(try rectangle.nodes(forXPath: ".//*[local-name()='off' and @x='457200' and @y='2794000']").count, 1)
        XCTAssertEqual(try rectangle.nodes(forXPath: ".//*[local-name()='ext' and @cx='914400' and @cy='914400']").count, 1)
        let fill = try XCTUnwrap(rectangle.nodes(forXPath:
            ".//*[local-name()='srgbClr']/*[local-name()='alpha' and @val='50000']/../@val").first?.stringValue)
        let rgb = try XCTUnwrap(UInt32(fill, radix: 16))
        let document = try XCTUnwrap(PDFDocument(data: source))
        let page = try XCTUnwrap(document.page(at: 0)?.pageRef)
        let native = try sample(page, x: 60, y: 520, white: true)
        for (index, shift) in [16, 8, 0].enumerated() {
            let channel = Int((rgb >> shift) & 255)
            XCTAssertLessThanOrEqual(abs((channel + 256) / 2 - Int(native[index])), 1)
        }
    }

    func testQuartzQualificationRectangleMatchesNativeSourceColor() throws {
        // Same Quartz color constructor, page size, geometry and opacity as
        // OOXMLFixtures.pdf(vector: true), isolated from its Core Text stream.
        let storage = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: storage))
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.5))
        context.fill(CGRect(x: 36, y: 500, width: 72, height: 72))
        context.endPDFPage()
        context.closePDF()
        let source = storage as Data
        attach(source, "T059-Quartz-vector-source.pdf", "com.adobe.pdf")
        let document = try XCTUnwrap(PDFDocument(data: source))
        let page = try XCTUnwrap(document.page(at: 0))
        let reference = try XCTUnwrap(page.pageRef)
        let metadata = try XCTUnwrap(reference.dictionary)
        var resources: CGPDFDictionaryRef?
        var spaces: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(metadata, "Resources", &resources))
        let pageResources = try XCTUnwrap(resources)
        XCTAssertTrue(CGPDFDictionaryGetDictionary(pageResources, "ColorSpace", &spaces))
        let colorSpaces = try XCTUnwrap(spaces)
        var hasICC = false
        withUnsafeMutablePointer(to: &hasICC) { flag in
            CGPDFDictionaryApplyFunction(colorSpaces, { _, object, context in
                var definition: CGPDFArrayRef?
                var kind: UnsafePointer<CChar>?
                if CGPDFObjectGetValue(object, .array, &definition), let definition,
                   CGPDFArrayGetName(definition, 0, &kind), let kind, String(cString: kind) == "ICCBased" {
                    context?.assumingMemoryBound(to: Bool.self).pointee = true
                }
            }, flag)
        }
        XCTAssertTrue(hasICC, "The Quartz fixture must exercise an ICC-based color space")
        let pptx = try PresentationAdapter.pdfToPPTX(source, pageOrdinals: [0]).data
        attach(pptx, "T059-Quartz-vector-editable.pptx", "org.openxmlformats.presentationml.presentation")
        let package = try ConversionOOXMLPackage(pptx)
        XCTAssertFalse(package.parts.keys.contains { $0.hasPrefix("ppt/media/") })
        let xml = try slideXML(package, 1)
        let shapes = try xml.nodes(forXPath: "//*[local-name()='sp']")
        XCTAssertEqual(shapes.count, 1)
        let shape = try XCTUnwrap(shapes.first)
        XCTAssertEqual(try shape.nodes(forXPath: ".//*[local-name()='prstGeom']/@prst").first?.stringValue, "rect")
        XCTAssertEqual(try shape.nodes(forXPath: ".//*[local-name()='off' and @x='457200' and @y='2794000']").count, 1)
        XCTAssertEqual(try shape.nodes(forXPath: ".//*[local-name()='ext' and @cx='914400' and @cy='914400']").count, 1)
        let color = try XCTUnwrap(shape.nodes(forXPath: ".//*[local-name()='srgbClr']/*[local-name()='alpha' and @val='50000']/../@val").first?.stringValue)
        let rgb = try XCTUnwrap(UInt32(color, radix: 16))
        let native = try sample(reference, x: 60, y: 520, white: true)
        for (index, shift) in [16, 8, 0].enumerated() {
            let channel = Int((rgb >> shift) & 255)
            XCTAssertLessThanOrEqual(abs((channel + 256) / 2 - Int(native[index])), 1)
        }
    }

    func testExplicitOutlineImportPaintsFillAndStrokeBehindPicture() throws {
        // Use a known admitted package for the blank master, layout and image.
        // The entire slide payload below is authored independently of the writer.
        let scaffold = try PresentationAdapter.pdfToPPTX(fixture(), pageOrdinals: [0]).data
        var parts = try ConversionOOXMLPackage(scaffold).parts
        let slide = """
        <p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main"
          xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <p:cSld><p:bg><p:bgPr><a:solidFill><a:srgbClr val="FFFFFF"/></a:solidFill><a:effectLst/></p:bgPr></p:bg>
          <p:spTree><p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>
          <p:sp><p:nvSpPr><p:cNvPr id="2" name="Outlined rectangle"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
            <p:spPr><a:xfrm><a:off x="381000" y="1016000"/><a:ext cx="1016000" cy="381000"/></a:xfrm>
              <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
              <a:solidFill><a:srgbClr val="FF0000"/></a:solidFill>
              <a:ln w="50800"><a:solidFill><a:srgbClr val="00FF00"/></a:solidFill><a:prstDash val="solid"/><a:miter lim="800000"/></a:ln>
            </p:spPr></p:sp>
          <p:pic><p:nvPicPr><p:cNvPr id="3" name="Picture"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr>
            <p:blipFill><a:blip r:embed="image3"/><a:stretch><a:fillRect/></a:stretch></p:blipFill>
            <p:spPr><a:xfrm><a:off x="1270000" y="1016000"/><a:ext cx="508000" cy="508000"/></a:xfrm>
              <a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:ln><a:noFill/></a:ln></p:spPr></p:pic>
          <p:sp><p:nvSpPr><p:cNvPr id="4" name="Label"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>
            <p:spPr><a:xfrm><a:off x="254000" y="609600"/><a:ext cx="1524000" cy="228600"/></a:xfrm>
              <a:prstGeom prst="rect"><a:avLst/></a:prstGeom><a:noFill/><a:ln><a:noFill/></a:ln></p:spPr>
            <p:txBody><a:bodyPr wrap="none" lIns="0" rIns="0" tIns="0" bIns="0"><a:noAutofit/></a:bodyPr>
              <a:lstStyle/><a:p><a:pPr algn="l"/><a:r><a:rPr sz="1200" b="0" i="0" spc="0" kern="0">
              <a:solidFill><a:srgbClr val="000000"/></a:solidFill><a:latin typeface="Helvetica"/></a:rPr><a:t>Outline</a:t>
              </a:r></a:p></p:txBody></p:sp>
          </p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
        </p:sld>
        """
        let path = "ppt/slides/slide1.xml"
        parts[path] = Data(slide.utf8)
        let source = try ConversionOOXMLPackage.write(parts)
        attach(source, "T059-outline-source.pptx", "org.openxmlformats.presentationml.presentation")
        let pdf = try PresentationAdapter.pptxToPDF(source, slideOrdinals: [0]).data
        let document = try XCTUnwrap(PDFDocument(data: pdf))
        XCTAssertEqual(document.pageCount, 1)
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertEqual(page.bounds(for: .mediaBox), CGRect(x: 0, y: 0, width: 240, height: 180))
        XCTAssertEqual(page.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Outline")
        let text = try XCTUnwrap(page.selection(for: NSRange(location: 0, length: 7)))
        XCTAssertEqual(text.bounds(for: page).minX, 20, accuracy: 2)
        XCTAssertEqual(text.bounds(for: page).minY, 117, accuracy: 3)
        let reference = try XCTUnwrap(page.pageRef)
        for (x, y, expected) in [(27, 85, [255, 255, 255]), (29, 85, [0, 255, 0]),
                                  (31, 85, [0, 255, 0]), (33, 85, [255, 0, 0]),
                                  (50, 85, [255, 0, 0]), (105, 70, [255, 255, 0]),
                                  (109, 95, [0, 0, 255])] {
            for (actual, channel) in zip(try sample(reference, x: CGFloat(x), y: CGFloat(y)), expected) {
                XCTAssertLessThanOrEqual(abs(Int(actual) - channel), 12, "Sample at \(x), \(y)")
            }
        }
        attach(pdf, "T059-outline-composed.pdf", "com.adobe.pdf")
        for rejected in [slide.replacingOccurrences(of: "val=\"solid\"", with: "val=\"dash\""),
                         slide.replacingOccurrences(of: "w=\"50800\"", with: "w=\"0\"")] {
            parts[path] = Data(rejected.utf8)
            XCTAssertThrowsError(try PresentationAdapter.pptxToPDF(ConversionOOXMLPackage.write(parts), slideOrdinals: [0]))
        }
    }

    func testRefusesUnsupportedPDFPaintAndImageOnlyPage() throws {
        XCTAssertThrowsError(try PresentationAdapter.pdfToPPTX(
            fixture(extra: "20 20 m 25 50 l S\n"), pageOrdinals: [0]))
        XCTAssertThrowsError(try PresentationAdapter.pdfToPPTX(
            fixture(editable: false), pageOrdinals: [0]))
    }

    func testRefusesReflectedPictureRatherThanChangingOrientation() throws {
        XCTAssertThrowsError(try PresentationAdapter.pdfToPPTX(
            fixture(imageMatrix: "-40 0 0 40 140 60"), pageOrdinals: [0]))
    }

    func testRefusesUnknownLayoutAndInheritedObjects() throws {
        let pptx = try PresentationAdapter.pdfToPPTX(fixture(), pageOrdinals: [0]).data
        let package = try ConversionOOXMLPackage(pptx)
        let layout = "ppt/slideLayouts/slideLayout1.xml"
        let xml = try XCTUnwrap(String(data: XCTUnwrap(package.parts[layout]), encoding: .utf8))
        let slide = try slideXML(package, 1)
        let shape = try XCTUnwrap(slide.nodes(forXPath: "//*[local-name()='sp']").first).xmlString
        for replacement in [
            xml.replacingOccurrences(of: "type=\"blank\"", with: "type=\"title\""),
            xml.replacingOccurrences(of: "</p:spTree>", with: shape + "</p:spTree>")
        ] {
            XCTAssertNotEqual(replacement, xml)
            var parts = package.parts
            parts[layout] = Data(replacement.utf8)
            let input = try ConversionOOXMLPackage.write(parts)
            XCTAssertThrowsError(try PresentationAdapter.pptxToPDF(input, slideOrdinals: [0]))
        }
    }

    private func slideXML(_ package: ConversionOOXMLPackage, _ number: Int) throws -> XMLDocument {
        try XMLDocument(data: XCTUnwrap(package.parts["ppt/slides/slide\(number).xml"]),
                        options: [.nodeLoadExternalEntitiesNever])
    }

    private func sample(_ page: CGPDFPage, x: CGFloat, y: CGFloat, white: Bool = false) throws -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        try pixel.withUnsafeMutableBytes { buffer in
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue))
            if white {
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            context.interpolationQuality = .none
            context.translateBy(x: -x, y: -y)
            context.drawPDFPage(page)
        }
        return pixel
    }

    private func attach(_ bytes: Data, _ name: String, _ type: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func fixture(extra: String = "", graphicsStates: String = "", editable: Bool = true, imageMatrix: String = "40 0 0 40 100 60") -> Data {
        func ascii(_ string: String) -> Data { Data(string.utf8) }
        func stream(_ data: Data, _ entries: String = "") -> Data {
            ascii("<< /Length \(data.count) \(entries) >>\nstream\n") + data + ascii("\nendstream")
        }
        func page(_ content: Int) -> Data {
            let states = graphicsStates.isEmpty ? "" : "/ExtGState << \(graphicsStates) >>"
            return ascii("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 240 180] /Resources << /Font << /F1 5 0 R >> /XObject << /Im1 6 0 R >> \(states) >> /Contents \(content) 0 R >>")
        }
        func paint(_ suffix: String) -> Data {
            let shape = editable ? "1 0 0 rg\n30 70 80 30 re\nf\n" : ""
            let label = editable ? "0 0 0 rg\nBT\n/F1 12 Tf\n1 0 0 1 20 120 Tm\n<536C69646520\(suffix)> Tj\nET\n" : ""
            return ascii(shape + "q\n\(imageMatrix) cm\n/Im1 Do\nQ\n" + label + extra)
        }
        let objects = [
            ascii("<< /Type /Catalog /Pages 2 0 R >>"),
            ascii("<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>"),
            page(7), page(8),
            ascii("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>"),
            stream(Data([0, 0, 255, 0, 255, 0, 255, 255, 0, 0, 255, 255]),
                   "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8"),
            stream(paint("41")), stream(paint("42"))
        ]
        var pdf = ascii("%PDF-1.4\n")
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf += ascii("\(index + 1) 0 obj\n") + object + ascii("\nendobj\n")
        }
        let xref = pdf.count
        pdf += ascii("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n")
        for offset in offsets { pdf += ascii(String(format: "%010d 00000 n \n", offset)) }
        pdf += ascii("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
        return pdf
    }
}
