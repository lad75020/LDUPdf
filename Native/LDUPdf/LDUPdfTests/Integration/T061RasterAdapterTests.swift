import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import XCTest
@testable import LDUPdf

final class T061RasterAdapterTests: XCTestCase {
    func testPDFExportsPreserveOccurrencesGeometryAndPixels() throws {
        let source = try colorPDF()
        attach(source, "color-source.pdf", "com.adobe.pdf")
        let png: ConversionOptions = .png(.init(dpi: 144, colorProfile: "sRGB", alpha: true, background: "transparent"))
        let tiff: ConversionOptions = .tiff(.init(dpi: 144, colorProfile: "sRGB", frames: "multipage", bitDepth: 8))
        let gif: ConversionOptions = .gif(.init(dpi: 144, frames: "separate", animation: false, paletteLoss: "review"))
        let jpeg: ConversionOptions = .jpeg(.init(dpi: 144, colorProfile: "sRGB", quality: 0.95, background: "white"))
        let ordinals = [1, 0, 1]
        for (options, suffix, uti) in [(png, "png", "public.png"), (tiff, "tiff", "public.tiff"),
                                       (gif, "gif", "com.compuserve.gif"), (jpeg, "jpg", "public.jpeg")] {
            let output = try RasterAdapter.fromPDF(source, pageOrdinals: ordinals, options: options)
            XCTAssertEqual(output.artifacts.flatMap(\.sourceOrdinals), ordinals)
            XCTAssertEqual(output.artifacts.count, suffix == "tiff" ? 1 : 3)
            XCTAssertTrue(output.requiresReview)
            if suffix == "gif" { XCTAssertTrue(output.reports.contains { $0.reason.contains("palette") }) }
            var occurrence = 0
            for (index, artifact) in output.artifacts.enumerated() {
                attach(artifact.data, "color-export-\(index).\(suffix)", uti)
                let decoded = try XCTUnwrap(CGImageSourceCreateWithData(artifact.data as CFData, nil))
                XCTAssertEqual(CGImageSourceGetType(decoded) as String?, uti)
                XCTAssertEqual(CGImageSourceGetCount(decoded), artifact.sourceOrdinals.count)
                for frame in artifact.sourceOrdinals.indices {
                    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoded, frame, nil))
                    XCTAssertEqual(image.width, ordinals[occurrence] == 0 ? 144 : 96)
                    XCTAssertEqual(image.height, 64)
                    if suffix != "gif" { XCTAssertEqual(image.bitsPerComponent, 8) }
                    let interior = try pixel(image, x: 20, y: 20)
                    let expected: [UInt8] = ordinals[occurrence] == 0 ? [255, 0, 0, 255] : [0, 0, 255, 255]
                    for (actual, target) in zip(interior, expected) {
                        XCTAssertLessThanOrEqual(abs(Int(actual) - Int(target)), suffix == "jpg" ? 12 : 4)
                    }
                    let background = try pixel(image, x: image.width - 4, y: 20)
                    XCTAssertEqual(background[3], suffix == "png" ? 0 : 255)
                    if suffix == "jpg" { XCTAssertTrue(background.prefix(3).allSatisfy { $0 >= 245 }) }
                    occurrence += 1
                }
            }
            XCTAssertEqual(occurrence, 3)
        }
    }

    func testEachImageFamilyImportsAndTIFFRepeatsSelectedFrames() throws {
        let pdf = try colorPDF()
        let options: [(ConversionOptions, String, String)] = [
            (.png(.init(dpi: 72, colorProfile: "sRGB", alpha: true, background: "transparent")), "png", "public.png"),
            (.jpeg(.init(dpi: 72, colorProfile: "sRGB", quality: 0.9, background: "white")), "jpg", "public.jpeg"),
            (.tiff(.init(dpi: 72, colorProfile: "sRGB", frames: "multipage", bitDepth: 8)), "tiff", "public.tiff"),
            (.gif(.init(dpi: 72, frames: "separate", animation: false, paletteLoss: "review")), "gif", "com.compuserve.gif")
        ]
        for (settings, suffix, uti) in options {
            let artifact = try XCTUnwrap(RasterAdapter.fromPDF(pdf, pageOrdinals: [0, 1],
                                                              options: settings).artifacts.first)
            let order = suffix == "tiff" ? [1, 0, 1] : [0]
            let result = try RasterAdapter.toPDF(artifact.data, format: settings.format, frameOrdinals: order,
                                                  background: suffix == "png" ? .white : .transparent)
            let imported = try XCTUnwrap(result.artifacts.first)
            attach(artifact.data, "import-source.\(suffix)", uti)
            attach(imported.data, "imported-\(suffix).pdf", "com.adobe.pdf")
            XCTAssertEqual(imported.sourceOrdinals, order)
            let provider = try XCTUnwrap(CGDataProvider(data: imported.data as CFData))
            let document = try XCTUnwrap(CGPDFDocument(provider))
            XCTAssertEqual(document.numberOfPages, order.count)
            for (index, ordinal) in order.enumerated() {
                let page = try XCTUnwrap(document.page(at: index + 1))
                XCTAssertEqual(page.getBoxRect(.mediaBox), CGRect(x: 0, y: 0, width: ordinal == 0 ? 72 : 48, height: 32))
            }
        }
    }

    func testPNGImportBackgroundPolicy() throws {
        let png: ConversionOptions = .png(.init(dpi: 72, colorProfile: "sRGB", alpha: true, background: "transparent"))
        let original = try XCTUnwrap(RasterAdapter.fromPDF(colorPDF(), pageOrdinals: [0],
                                                            options: png).artifacts.first?.data)
        attach(original, "alpha-source.png", "public.png")
        let backgrounds: [(RasterAdapter.Background, UInt8, String)] = [
            (.transparent, 0, "alpha-preserved"), (.white, 255, "alpha-on-white")
        ]
        for (background, alpha, name) in backgrounds {
            let imported = try RasterAdapter.toPDF(original, format: .png, frameOrdinals: [0], background: background)
            let pdf = try XCTUnwrap(imported.artifacts.first?.data)
            attach(pdf, name + ".pdf", "com.adobe.pdf")
            let provider = try XCTUnwrap(CGDataProvider(data: pdf as CFData))
            let document = try XCTUnwrap(CGPDFDocument(provider))
            let page = try XCTUnwrap(document.page(at: 1))
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil, width: 72, height: 32,
                                                  bitsPerComponent: 8, bytesPerRow: 288, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.clear(CGRect(x: 0, y: 0, width: 72, height: 32))
            context.drawPDFPage(page)
            let rendered = try XCTUnwrap(context.makeImage())
            XCTAssertEqual(try pixel(rendered, x: 12, y: 10), [255, 0, 0, 255])
            XCTAssertEqual(try pixel(rendered, x: 60, y: 10), alpha == 0 ? [0, 0, 0, 0] : [255, 255, 255, 255])
        }
    }

    func testJPEGQualityChangesEncoding() throws {
        let source = try colorPDF(detailed: true)
        attach(source, "jpeg-quality-source.pdf", "com.adobe.pdf")
        func encode(_ quality: Double) throws -> Data {
            let settings: ConversionOptions = .jpeg(.init(dpi: 288, colorProfile: "sRGB", quality: quality, background: "white"))
            return try XCTUnwrap(RasterAdapter.fromPDF(source, pageOrdinals: [0], options: settings).artifacts.first).data
        }
        let low = try encode(0.1)
        let high = try encode(0.98)
        XCTAssertLessThan(low.count, high.count)
        attach(low, "quality-low.jpg", "public.jpeg")
        attach(high, "quality-high.jpg", "public.jpeg")
    }

    func testBenignRefusalsAndCancellation() throws {
        let pdf = try colorPDF()
        let options: ConversionOptions = .png(.init(dpi: 72, colorProfile: "sRGB", alpha: false, background: "white"))
        XCTAssertThrowsError(try RasterAdapter.toPDF(pdf, format: .png, frameOrdinals: [0])) {
            XCTAssertEqual($0 as? RasterAdapter.Failure, .invalidInput)
        }
        XCTAssertThrowsError(try RasterAdapter.fromPDF(pdf, pageOrdinals: [0, 2], options: options)) {
            XCTAssertEqual($0 as? RasterAdapter.Failure, .invalidSelection)
        }
        XCTAssertThrowsError(try RasterAdapter.fromPDF(annotatedPDF(), pageOrdinals: [0, 1], options: options)) {
            XCTAssertEqual($0 as? RasterAdapter.Failure, .unsupportedOverlay)
        }
        var checks = 0
        XCTAssertThrowsError(try RasterAdapter.fromPDF(pdf, pageOrdinals: [1, 0], options: options) {
            checks += 1
            if checks == 7 { throw CancellationError() }
        }) { XCTAssertTrue($0 is CancellationError) }
    }

    func testRotatedCropAndSeparateTIFF() throws {
        let document = try XCTUnwrap(PDFDocument(data: colorPDF()))
        let page = try XCTUnwrap(document.page(at: 0))
        page.setBounds(CGRect(x: 4, y: 8, width: 32, height: 16), for: .cropBox)
        page.rotation = 90
        let source = try XCTUnwrap(document.dataRepresentation())
        let settings: ConversionOptions = .tiff(.init(dpi: 99, colorProfile: "sRGB", frames: "separate", bitDepth: 8))
        let output = try RasterAdapter.fromPDF(source, pageOrdinals: [0, 0], options: settings)
        XCTAssertEqual(output.artifacts.map(\.sourceOrdinals), [[0], [0]])
        let bytes = try XCTUnwrap(output.artifacts.first?.data)
        attach(source, "rotated-crop-source.pdf", "com.adobe.pdf")
        attach(bytes, "rotated-crop-output.tiff", "public.tiff")
        let decoded = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(decoded), 1)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoded, 0, nil))
        XCTAssertEqual(image.width, 22)
        XCTAssertEqual(image.height, 44)
        XCTAssertEqual(try pixel(image, x: 20, y: 42), [255, 0, 0, 255])
    }

    func testEXIFOrientationAndResourceCeilings() throws {
        let jpeg: ConversionOptions = .jpeg(.init(dpi: 72, colorProfile: "sRGB", quality: 1, background: "white"))
        let exports = try RasterAdapter.fromPDF(colorPDF(), pageOrdinals: [0], options: jpeg)
        let encoded = try XCTUnwrap(exports.artifacts.first?.data)
        let decoder = try XCTUnwrap(CGImageSourceCreateWithData(encoded as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
        let oriented = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(oriented, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, [kCGImagePropertyOrientation as String: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let input = oriented as Data
        let output = try RasterAdapter.toPDF(input, format: .jpeg, frameOrdinals: [0])
        let result = try XCTUnwrap(output.artifacts.first?.data)
        attach(input, "orientation-source.jpg", "public.jpeg")
        attach(result, "orientation-output.pdf", "com.adobe.pdf")
        let provider = try XCTUnwrap(CGDataProvider(data: result as CFData))
        let pdf = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertEqual(pdf.page(at: 1)?.getBoxRect(.mediaBox), CGRect(x: 0, y: 0, width: 32, height: 72))
        XCTAssertThrowsError(try RasterAdapter.toPDF(input, format: .jpeg,
                                                     frameOrdinals: Array(repeating: 0, count: 101))) {
            XCTAssertEqual($0 as? RasterAdapter.Failure, .resourceLimit)
        }
        let large: ConversionOptions = .png(.init(dpi: 2400, colorProfile: "sRGB", alpha: false, background: "white"))
        XCTAssertThrowsError(try RasterAdapter.fromPDF(colorPDF(), pageOrdinals: Array(repeating: 0, count: 14),
                                                       options: large)) {
            XCTAssertEqual($0 as? RasterAdapter.Failure, .resourceLimit)
        }
    }

    func testProtectedPDFAndPartialCanvasGIFRefuse() throws {
        let options: ConversionOptions = .png(.init(dpi: 72, colorProfile: "sRGB", alpha: false, background: "white"))
        let protected = try colorPDF(password: "fixture")
        XCTAssertThrowsError(try RasterAdapter.fromPDF(protected, pageOrdinals: [0], options: options)) {
            XCTAssertEqual($0 as? RasterAdapter.Failure, .permissionDenied)
        }
        // One legal 1 × 1 black image in the upper-left of a 2 × 2 GIF screen.
        // Rendering the image descriptor alone would discard the logical canvas.
        let partial = Data("GIF89a".utf8) + Data([
            2, 0, 2, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255,
            0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 0x01, 0, 0x3B
        ])
        attach(partial, "partial-canvas-source.gif", "com.compuserve.gif")
        XCTAssertThrowsError(try RasterAdapter.toPDF(partial, format: .gif, frameOrdinals: [0])) {
            XCTAssertEqual($0 as? RasterAdapter.Failure, .unsupportedImage)
        }
    }

    func testIndependentOpaqueGIFFrames() throws {
        // Two self-contained, full-canvas GIF frames. The LZW literals are
        // palette entries 0 (black) and 1 (white), respectively.
        let header = Data("GIF89a".utf8) + Data([1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255])
        let descriptor: [UInt8] = [0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2]
        let input = header + Data(descriptor + [0x44, 0x01, 0] + descriptor + [0x4C, 0x01, 0, 0x3B])
        let result = try RasterAdapter.toPDF(input, format: .gif, frameOrdinals: [1, 0, 1])
        let artifact = try XCTUnwrap(result.artifacts.first)
        XCTAssertEqual(artifact.sourceOrdinals, [1, 0, 1])
        attach(input, "gif-frames-source.gif", "com.compuserve.gif")
        attach(artifact.data, "gif-frames-output.pdf", "com.adobe.pdf")
    }

    private func annotatedPDF() throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: colorPDF()))
        let page = try XCTUnwrap(document.page(at: 1))
        let annotation = PDFAnnotation(bounds: CGRect(x: 4, y: 4, width: 12, height: 12),
                                       forType: .square, withProperties: nil)
        annotation.color = .red
        page.addAnnotation(annotation)
        return try XCTUnwrap(document.dataRepresentation())
    }

    private func colorPDF(detailed: Bool = false, password: String? = nil) throws -> Data {
        let bytes = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: bytes as CFMutableData))
        let security: [String: Any]? = password.map {
            [kCGPDFContextOwnerPassword as String: "fixture-owner",
             kCGPDFContextUserPassword as String: $0, kCGPDFContextAllowsCopying as String: false]
        }
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: nil, security.map { $0 as CFDictionary }))
        for ordinal in 0..<2 {
            var box = CGRect(x: 0, y: 0, width: ordinal == 0 ? 72 : 48, height: 32)
            let info = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
            context.beginPDFPage([kCGPDFContextMediaBox as String: info] as CFDictionary)
            context.setFillColor(red: ordinal == 0 ? 1 : 0, green: 0, blue: ordinal == 0 ? 0 : 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: box.width / 2, height: box.height))
            if detailed {
                for x in 0..<72 {
                    for y in 0..<32 {
                        context.setFillColor(red: CGFloat((x * 13 + y * 5) % 23) / 22, green: CGFloat(y % 7) / 6,
                                             blue: CGFloat(x % 11) / 10, alpha: 1)
                        context.fill(CGRect(x: x, y: y, width: 1, height: 1))
                    }
                }
            }
            context.endPDFPage()
        }
        context.closePDF()
        return bytes as Data
    }

    private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
        let cropped = try XCTUnwrap(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: 4)
        try bytes.withUnsafeMutableBytes {
            let context = try XCTUnwrap(CGContext(data: $0.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 4, space: color,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
    }

    private func attach(_ data: Data, _ name: String, _ type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = "T061-" + (name as NSString).deletingPathExtension
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
