import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Synchronous conversion of already-owned bytes. Ordinals are zero-based
/// occurrences in caller order, including intentional duplicates.
nonisolated enum PresentationAdapter {
    enum Failure: Error, Equatable {
        case invalidSelection, unsupportedPresentation, unsupportedPDF
        case unsupportedGeometry, resourceLimit, outputFailed
    }

    struct Output: Sendable {
        let data: Data
        let reports: [DocumentLayout.Report]
        let requiresReview = true
    }

    static func pptxToPDF(_ bytes: Data, slideOrdinals: [Int],
                          checkCancellation: () throws -> Void = {}) throws -> Output {
        try checkCancellation()
        try checkSelection(slideOrdinals)
        let package = try ConversionOOXMLPackage(bytes, safePoint: checkCancellation)
        let slides = try PresentationSlides.read(package, ordinals: slideOrdinals, check: checkCancellation)
        let data = try render(slides, check: checkCancellation)
        return Output(data: data, reports: [
            .init(property: .selectedOrder, state: .observed, reason: "Selected presentation relationship occurrences retain request order."),
            .init(property: .geometry, state: .observed, reason: "The declared slide size and local axis-aligned object frames determine PDF placement."),
            .init(property: .graphics, state: .observed, reason: "Local pictures and preset shapes with explicit fills and admitted outlines retain paint order."),
            .init(property: .fonts, state: .requiresReview, reason: "Single-line Helvetica text is composed with Core Text. Office text metrics may differ."),
            .init(property: .metadata, state: .unsupported, reason: "Presentation metadata and editing semantics do not transfer to PDF.")
        ])
    }

    static func pdfToPPTX(_ bytes: Data, pageOrdinals: [Int],
                          checkCancellation: () throws -> Void = {}) throws -> Output {
        try checkCancellation()
        try checkSelection(pageOrdinals)
        let slides = try PresentationPDFSource.read(bytes, ordinals: pageOrdinals, check: checkCancellation)
        let data = try PresentationSlides.write(slides, check: checkCancellation)
        var reports: [DocumentLayout.Report] = [
            .init(property: .selectedOrder, state: .observed, reason: "Each selected page occurrence produces one slide in request order."),
            .init(property: .geometry, state: .requiresReview, reason: "Axis-aligned frames retain placement. Text boxes use reconstructed line metrics."),
            .init(property: .text, state: .requiresReview, reason: "Each admitted PDF text show becomes editable Helvetica text. Office font substitution and baseline metrics may differ."),
            .init(property: .graphics, state: .observed, reason: "Rectangle fills remain native shapes with explicit opacity. ICC colors are converted to sRGB. Individual RGB images become embedded PNG pictures in source paint order."),
            .init(property: .metadata, state: .unsupported, reason: "PDF metadata and nonselected pages do not transfer.")
        ]
        if slides.contains(where: \.usesQuartzText) {
            reports.append(.init(property: .fonts, state: .substituted,
                                 reason: "Embedded Quartz text uses editable Helvetica. Text box placement is reconstructed from the source baseline, with approximate character spacing and Office line metrics."))
        }
        return Output(data: data, reports: reports)
    }

    private static func checkSelection(_ ordinals: [Int]) throws {
        guard (1...32).contains(ordinals.count), ordinals.allSatisfy({ $0 >= 0 }) else {
            throw Failure.invalidSelection
        }
    }

    struct Slide {
        let size: CGSize
        let objects: [Object]
        var usesQuartzText = false
    }

    enum Object {
        case shape(CGRect, String, Color, opacity: Int = 100_000, stroke: Stroke? = nil)
        case picture(CGRect, Data)
        case text(CGRect, String, CGFloat, Color)
    }

    struct Stroke {
        let width: CGFloat
        let color: Color
    }

    struct Color {
        let red: UInt8
        let green: UInt8
        let blue: UInt8

        var hex: String { String(format: "%02X%02X%02X", Int(red), Int(green), Int(blue)) }

        var cg: CGColor {
            CGColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255,
                    blue: CGFloat(blue) / 255, alpha: 1)
        }
    }

    static func validSize(_ size: CGSize) -> Bool {
        (72...4032).contains(size.width) && (72...4032).contains(size.height)
    }

    static func requireFrame(_ frame: CGRect, on size: CGSize) throws {
        guard frame.width > 0, frame.height > 0, frame.origin.x >= 0, frame.origin.y >= 0,
              frame.maxX <= size.width, frame.maxY <= size.height else { throw Failure.unsupportedGeometry }
    }

    static func textLine(_ string: String, size: CGFloat, color: Color) throws -> CTLine {
        guard (6...72).contains(size), (1...256).contains(string.utf8.count),
              string.utf8.allSatisfy({ (32...126).contains($0) }),
              string.first != " ", string.last != " ",
              string.range(of: #"_x[0-9a-fA-F]{4}_"#, options: [.regularExpression, .caseInsensitive]) == nil else {
            throw Failure.unsupportedGeometry
        }
        let font = CTFontCreateWithName("Helvetica" as CFString, size, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): color.cg,
            .init(kCTKernAttributeName as String): 0,
            .init(kCTLigatureAttributeName as String): 0
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }

    private static func render(_ slides: [Slide], check: () throws -> Void) throws -> Data {
        let storage = NSMutableData()
        guard let consumer = CGDataConsumer(data: storage as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw Failure.outputFailed }
        var decodedPixels = 0
        for slide in slides {
            try check()
            var box = CGRect(origin: .zero, size: slide.size)
            let boxData = withUnsafeBytes(of: &box) { Data($0) }
            context.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
            defer { context.endPDFPage() }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(box)
            func pdfFrame(_ frame: CGRect) -> CGRect {
                CGRect(x: frame.minX, y: slide.size.height - frame.maxY, width: frame.width, height: frame.height)
            }
            for object in slide.objects {
                try check()
                switch object {
                case .shape(let frame, let preset, let fill, let opacity, let stroke):
                    context.saveGState()
                    context.setFillColor(fill.cg)
                    context.setAlpha(CGFloat(opacity) / 100_000)
                    let bounds = pdfFrame(frame)
                    context.beginPath()
                    if preset == "ellipse" { context.addEllipse(in: bounds) }
                    else { context.addRect(bounds) }
                    if let stroke {
                        context.setStrokeColor(stroke.color.cg)
                        context.setLineWidth(stroke.width)
                        context.setLineJoin(.miter)
                        context.setMiterLimit(8)
                        context.drawPath(using: .fillStroke)
                    } else {
                        context.fillPath()
                    }
                    context.restoreGState()
                case .picture(let frame, let bytes):
                    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
                          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
                          (properties[kCGImagePropertyOrientation as String] as? Int ?? 1) == 1,
                          let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
                          let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
                          (1...4096).contains(width), (1...4096).contains(height) else {
                        throw Failure.unsupportedPresentation
                    }
                    decodedPixels += width * height
                    guard decodedPixels <= 32_000_000 else { throw Failure.resourceLimit }
                    guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                        throw Failure.unsupportedPresentation
                    }
                    context.saveGState()
                    context.interpolationQuality = .none
                    context.draw(image, in: pdfFrame(frame))
                    context.restoreGState()
                case .text(let frame, let text, let size, let color):
                    let line = try textLine(text, size: size, color: color)
                    let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                    guard !ink.isEmpty, ink.minX >= 0, ink.maxX <= frame.width,
                          ink.maxY <= size, size - ink.minY <= frame.height,
                          CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) <= frame.width else {
                        throw Failure.unsupportedGeometry
                    }
                    context.textMatrix = .identity
                    context.textPosition = CGPoint(x: frame.minX, y: slide.size.height - frame.minY - size)
                    CTLineDraw(line, context)
                }
            }
            guard storage.length <= ConversionOOXMLPackage.maxArchiveBytes else { throw Failure.resourceLimit }
        }
        context.closePDF()
        try check()
        guard storage.length > 0, storage.length <= ConversionOOXMLPackage.maxArchiveBytes else {
            throw Failure.resourceLimit
        }
        return storage as Data
    }
}
