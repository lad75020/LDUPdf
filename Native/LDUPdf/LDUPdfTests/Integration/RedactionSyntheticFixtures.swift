import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import PDFKit
import XCTest

/// Synthetic SOURCE writer and independent native/pixel observations only.
/// No redaction, mask projection, consent checking or output-PDF writer here.
nonisolated enum T021Fixture {
    enum Failure: Error { case document, bitmap, image }
    struct Spec: Sendable {
        var width = 32
        var height = 24
        var originX = 0
        var originY = 0
        var inset = 0
        var rotation = 0
        var userUnit: String? = nil
    }
    struct Value: Sendable {
        var bytes: Data
        var request: RedactionPrototypeRequest
    }
    static let canaries = ["T021_VISIBLE_TEXT", "T021_IMAGE", "T021_HIDDEN_OCR",
        "T021_HIDDEN_LAYER", "T021_ANNOTATION", "T021_FORM_VALUE", "T021_ATTACHMENT",
        "T021_XMP_METADATA", "T021_INFO_METADATA", "T021_THUMBNAIL", "T021_PREVIOUS_REVISION"]

    static func make(specs: [Spec] = [Spec(), Spec(width: 24, height: 32), Spec(width: 20, height: 20)],
                     history: Bool = true) -> Value {
        let font = 3 + specs.count * 2
        let image = font + 1, annotation = font + 2, thumb = font + 3
        let filespec = font + 4, embedded = font + 5, metadata = font + 6
        let layer = font + 7, widget = font + 8, info = font + 9
        let kids = specs.indices.map { "\(3 + $0 * 2) 0 R" }.joined(separator: " ")
        var objects = [Data("<< /Type /Catalog /Pages 2 0 R /Names << /EmbeddedFiles << /Names [(fixture.bin) \(filespec) 0 R] >> >> /Metadata \(metadata) 0 R /OCProperties << /OCGs [\(layer) 0 R] /D << /OFF [\(layer) 0 R] >> >> /AcroForm << /Fields [\(widget) 0 R] /DR << /Font << /F1 \(font) 0 R >> >> /DA (/F1 2 Tf 0 g) >> >>".utf8),
            Data("<< /Type /Pages /Kids [\(kids)] /Count \(specs.count) >>".utf8)]
        var activeFirst = Data()
        for (index, spec) in specs.enumerated() {
            let x = spec.originX, y = spec.originY, w = spec.width, h = spec.height, i = spec.inset
            let extra = spec.userUnit.map { " /UserUnit \($0)" } ?? ""
            let annots = index == 0 ? " /Annots [\(annotation) 0 R \(widget) 0 R] /Thumb \(thumb) 0 R" : ""
            objects.append(Data("<< /Type /Page /Parent 2 0 R /MediaBox [\(x) \(y) \(x+w) \(y+h)] /CropBox [\(x+i) \(y+i) \(x+w-i) \(y+h-i)] /Rotate \(spec.rotation)\(extra) /Resources << /Font << /F1 \(font) 0 R >> /XObject << /Sensitive \(image) 0 R >> /Properties << /Hidden \(layer) 0 R >> >> /Contents \(4+index*2) 0 R\(annots) >>".utf8))
            var content = "q\n1 0 0 1 \(x) \(y) cm\n"
            content += "0 0 1 rg 0 0 \(w/2) \(h/2) re f\n1 1 0 rg \(w/2) 0 \(w-w/2) \(h/2) re f\n"
            content += "1 0 0 rg 0 \(h/2) \(w/2) \(h-h/2) re f\n0 1 0 rg \(w/2) \(h/2) \(w-w/2) \(h-h/2) re f\n"
            if index == 0 {
                // All visible sensitive items are INSIDE the default reviewed region.
                content += "0.5 0.25 0.75 rg 8 8 16 8 re f\nq 8 0 0 4 10 9 cm /Sensitive Do Q\n"
                content += "BT /F1 1 Tf 0 g 8 14 Td (T021_VISIBLE_TEXT) Tj ET\n"
            }
            content += "BT /F1 1 Tf 3 Tr 2 2 Td (T021_HIDDEN_OCR) Tj ET\n"
            content += "/OC /Hidden BDC BT /F1 1 Tf 3 Tr 3 3 Td (T021_HIDDEN_LAYER) Tj ET EMC\nQ\n"
            let active = stream(Data(content.utf8))
            if index == 0 { activeFirst = active }
            let old = content + "BT /F1 1 Tf 3 Tr 1 1 Td (T021_PREVIOUS_REVISION) Tj ET\n"
            objects.append(history && index == 0 ? stream(Data(old.utf8)) : active)
        }
        objects.append(Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8))
        var imagePixels = Data(repeating: 70, count: 8 * 4 * 3)
        imagePixels.replaceSubrange(0..<10, with: Data("T021_IMAGE".utf8))
        objects.append(stream(imagePixels, keys: "/Type /XObject /Subtype /Image /Width 8 /Height 4 /ColorSpace /DeviceRGB /BitsPerComponent 8"))
        objects.append(Data("<< /Type /Annot /Subtype /Text /Rect [10 10 12 12] /F 2 /Contents (T021_ANNOTATION) >>".utf8))
        var thumbPixels = Data(repeating: 100, count: 8 * 2 * 3)
        thumbPixels.replaceSubrange(0..<14, with: Data("T021_THUMBNAIL".utf8))
        objects.append(stream(thumbPixels, keys: "/Type /XObject /Subtype /Image /Width 8 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8"))
        objects.append(Data("<< /Type /Filespec /F (fixture.bin) /EF << /F \(embedded) 0 R >> >>".utf8))
        objects.append(stream(Data("T021_ATTACHMENT".utf8), keys: "/Type /EmbeddedFile"))
        objects.append(stream(Data("<?xpacket begin=''?><x:xmpmeta xmlns:x='adobe:ns:meta/'>T021_XMP_METADATA</x:xmpmeta><?xpacket end='w'?>".utf8), keys: "/Type /Metadata /Subtype /XML"))
        objects.append(Data("<< /Type /OCG /Name (T021_HIDDEN_LAYER) >>".utf8))
        objects.append(Data("<< /Type /Annot /Subtype /Widget /FT /Tx /T (fixture-field) /V (T021_FORM_VALUE) /Rect [10 10 12 12] /F 2 /P 3 0 R /DA (/F1 2 Tf 0 g) >>".utf8))
        objects.append(Data("<< /Title (T021_INFO_METADATA) >>".utf8))
        let initial = write(objects: objects, info: info)
        var bytes = initial.0; let previous = initial.1
        if history, !specs.isEmpty {
            let offset = bytes.count
            bytes.append(Data("4 0 obj\n".utf8)); bytes.append(activeFirst); bytes.append(Data("\nendobj\n".utf8))
            let start = bytes.count
            bytes.append(Data("xref\n4 1\n\(String(format: "%010d", offset)) 00000 n \ntrailer\n<< /Size \(objects.count+1) /Root 1 0 R /Info \(info) 0 R /Prev \(previous) >>\nstartxref\n\(start)\n%%EOF\n".utf8))
        }
        let ids = specs.indices.map { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", $0+1))! }
        var regions: [RedactionPrototypeRegion] = []
        if let first = ids.first { regions.append(.init(pageID: first, rect: .init(x: 8, y: 8, width: 16, height: 8))) }
        if ids.count > 2 { regions.append(.init(pageID: ids[2], rect: .init(x: 0, y: 0, width: 4, height: 4))) }
        let binding = RuntimeRasterBinding(operationID: UUID(), baseRevisionID: UUID(), baseSHA256: hash(bytes))
        return Value(bytes: bytes, request: .init(binding: binding, pageIDs: ids, regions: regions))
    }

    static func stream(_ bytes: Data, keys: String = "") -> Data {
        var result = Data("<< \(keys.isEmpty ? "" : keys + " ")/Length \(bytes.count) >>\nstream\n".utf8)
        result.append(bytes); result.append(Data("\nendstream".utf8)); return result
    }
    static func write(objects: [Data], info: Int) -> (Data, Int) {
        var result = Data("%PDF-1.4\n".utf8), offsets = [0]
        for (index, body) in objects.enumerated() {
            offsets.append(result.count); result.append(Data("\(index+1) 0 obj\n".utf8))
            result.append(body); result.append(Data("\nendobj\n".utf8))
        }
        let start = result.count
        result.append(Data("xref\n0 \(offsets.count)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { result.append(Data("\(String(format: "%010d", offset)) 00000 n \n".utf8)) }
        result.append(Data("trailer\n<< /Size \(offsets.count) /Root 1 0 R /Info \(info) 0 R >>\nstartxref\n\(start)\n%%EOF\n".utf8))
        return (result, start)
    }
    static func hash(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }
    static func hex(_ data: Data) -> String { hash(data).map { String(format: "%02x", $0) }.joined() }
    static func consent(_ review: RedactionPrototypeReview) -> RedactionPrototypeConsent {
        .init(reviewed: review, acknowledgedLosses: Set(RedactionPrototypeLoss.allCases))
    }
    static func cg(_ bytes: Data) throws -> CGPDFDocument {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        return try XCTUnwrap(CGPDFDocument(provider))
    }
    static func decode(_ png: Data) throws -> (width: Int, height: Int, rgb: [UInt8]) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return (image.width, image.height, try bitmap(width: image.width, height: image.height) {
            $0.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        })
    }
    static func render(_ bytes: Data, index: Int, width: Int, height: Int) throws -> [UInt8] {
        let page = try XCTUnwrap(try cg(bytes).page(at: index+1))
        return try bitmap(width: width, height: height) { context in
            let crop = page.getBoxRect(.cropBox)
            let rotated = page.rotationAngle % 180 != 0
            let displayWidth = rotated ? crop.height : crop.width
            let displayHeight = rotated ? crop.width : crop.height
            // Independent oracle scales explicitly; native false-aspect transforms
            // center the unscaled page on this runtime when the target is larger.
            context.scaleBy(x: CGFloat(width) / displayWidth, y: CGFloat(height) / displayHeight)
            let target = CGRect(x: 0, y: 0, width: displayWidth, height: displayHeight)
            context.concatenate(page.getDrawingTransform(.cropBox, rect: target, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
        }
    }
    private static func bitmap(width: Int, height: Int, draw: (CGContext) -> Void) throws -> [UInt8] {
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        try rgba.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { throw Failure.bitmap }
            context.setShouldAntialias(false); context.setAllowsAntialiasing(false); context.interpolationQuality = .none
            context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            draw(context); context.flush()
        }
        var rgb: [UInt8] = []
        for i in stride(from: 0, to: rgba.count, by: 4) {
            XCTAssertEqual(rgba[i+3], 255); rgb.append(contentsOf: rgba[i..<i+3])
        }
        return rgb
    }
    static func pixel(_ rgb: [UInt8], width: Int, x: Int, y: Int) -> [UInt8] {
        let i = (y * width + x) * 3; return Array(rgb[i..<i+3])
    }
}
