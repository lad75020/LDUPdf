import CoreGraphics
import Foundation
import ImageIO
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

nonisolated struct RasterPDFSource {
    typealias Failure = RasterAdapter.Failure

    struct Settings {
        let type: String
        let dpi: Double
        let background: RasterAdapter.Background
        let alpha: Bool
        let multipage: Bool
        let properties: CFDictionary
        let reports: [DocumentLayout.Report]

        init(_ options: ConversionOptions) throws {
            try options.validate()
            var quality: Double?
            var limitations: [DocumentLayout.Report] = []
            switch options {
            case .png(let value):
                type = "public.png"
                dpi = value.dpi
                background = value.background == "transparent" ? .transparent : .white
                alpha = value.alpha
                multipage = false
            case .jpeg(let value):
                type = "public.jpeg"
                dpi = value.dpi
                background = .white
                alpha = false
                multipage = false
                quality = value.quality
                limitations.append(.init(property: .graphics, state: .requiresReview,
                                         reason: "Lossy JPEG encoding can change colors and edges at the chosen quality. The background is white."))
            case .tiff(let value):
                type = "public.tiff"
                dpi = value.dpi
                background = .white
                alpha = false
                multipage = value.frames == "multipage"
            case .gif(let value):
                type = "com.compuserve.gif"
                dpi = value.dpi
                background = .white
                alpha = false
                multipage = false
                limitations.append(.init(property: .graphics, state: .requiresReview,
                                         reason: "Each GIF is a single still frame on white. Indexed encoding quantizes the palette to at most 256 colors. GIF carries no DPI or ICC profile."))
            default:
                throw Failure.unsupportedSettings
            }
            var metadata: [String: Any] = [:]
            if type != "com.compuserve.gif" {
                metadata[kCGImagePropertyDPIWidth as String] = dpi
                metadata[kCGImagePropertyDPIHeight as String] = dpi
            }
            if let quality { metadata[kCGImageDestinationLossyCompressionQuality as String] = quality }
            properties = metadata as CFDictionary
            reports = [
                .init(property: .selectedOrder, state: .observed, reason: "Output frames follow selected page occurrences, including repeats."),
                .init(property: .geometry, state: .requiresReview, reason: "The rotated CropBox is rendered at the requested DPI. Fractional pixel sizes round up and get subpixel padding without stretching. CropBox-exterior content and PDF page boxes are discarded."),
                .init(property: .graphics, state: .requiresReview, reason: background == .white
                      ? "Quartz renders the visible page in 8-bit sRGB on white. Fonts, blend effects, and color can vary across renderers."
                      : "Quartz renders the visible page in 8-bit sRGB with transparency in unpainted areas. Fonts, blend effects, and color can vary across renderers."),
                .init(property: .text, state: .unsupported, reason: "Text, tables, and vector content become pixels. Search, selection, and editability are lost."),
                .init(property: .metadata, state: .unsupported, reason: "PDF metadata, outlines, attachments, and interactive document structure are discarded.")
            ] + limitations
        }
    }

    struct Frame {
        let page: CGPDFPage
        let width: Int
        let height: Int
        let drawable: CGRect
        let transform: CGAffineTransform
    }

    // Retain the document and its provider for the lifetime of the plan.
    private let document: CGPDFDocument
    let frames: [Frame]

    init(_ data: Data, ordinals: [Int], dpi: Double, check: () throws -> Void) throws {
        guard data.starts(with: "%PDF-".utf8), let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider) else { throw Failure.invalidInput }
        try check()
        guard !document.isEncrypted, document.isUnlocked, document.allowsCopying else {
            throw Failure.permissionDenied
        }
        guard (1...RasterAdapter.frameLimit).contains(document.numberOfPages) else { throw Failure.resourceLimit }
        try RasterAdapter.admitSelection(ordinals, count: document.numberOfPages)
        guard let catalog = document.catalog else { throw Failure.invalidInput }
        if Self.has(catalog, "Perms") { throw Failure.permissionDenied }
        for key in ["AcroForm", "OCProperties", "NeedsRendering"] where Self.has(catalog, key) {
            throw Failure.unsupportedOverlay
        }
        var pixels = 0
        var frames: [Frame] = []
        for ordinal in ordinals {
            try check()
            guard let page = document.page(at: ordinal + 1), let dictionary = page.dictionary else {
                throw Failure.invalidInput
            }
            if Self.has(dictionary, "Annots") {
                var annotations: CGPDFArrayRef?
                guard CGPDFDictionaryGetArray(dictionary, "Annots", &annotations), let annotations,
                      CGPDFArrayGetCount(annotations) == 0 else { throw Failure.unsupportedOverlay }
            }
            if Self.has(dictionary, "UserUnit") {
                var value: CGFloat = 0
                guard CGPDFDictionaryGetNumber(dictionary, "UserUnit", &value), value == 1 else {
                    throw Failure.unsupportedGeometry
                }
            }
            let frame = try Self.geometry(page, scale: dpi / 72)
            try RasterAdapter.chargePixels(frame.width, frame.height, total: &pixels)
            frames.append(frame)
        }
        self.document = document
        self.frames = frames
    }

    private static func geometry(_ page: CGPDFPage, scale: CGFloat) throws -> Frame {
        let media = page.getBoxRect(.mediaBox)
        let crop = page.getBoxRect(.cropBox)
        let rotation = page.rotationAngle % 360
        guard rotation % 90 == 0, valid(media), valid(crop), media.contains(crop) else {
            throw Failure.unsupportedGeometry
        }
        let swapped = rotation % 180 != 0
        let exactWidth = (swapped ? crop.height : crop.width) * scale
        let exactHeight = (swapped ? crop.width : crop.height) * scale
        let width = ceil(exactWidth)
        let height = ceil(exactHeight)
        guard width <= CGFloat(RasterAdapter.dimensionLimit), height <= CGFloat(RasterAdapter.dimensionLimit) else {
            throw Failure.resourceLimit
        }
        let drawable = CGRect(x: (width - exactWidth) / 2, y: (height - exactHeight) / 2,
                              width: exactWidth, height: exactHeight)
        // Build the PDF-to-pixel transform directly: the requested DPI must
        // determine scale, independently of Quartz's rectangle-fitting helper.
        let x = drawable.minX, y = drawable.minY
        let transform: CGAffineTransform
        switch (rotation + 360) % 360 {
        case 0:
            transform = .init(a: scale, b: 0, c: 0, d: scale,
                              tx: x - crop.minX * scale, ty: y - crop.minY * scale)
        case 90:
            transform = .init(a: 0, b: -scale, c: scale, d: 0,
                              tx: x - crop.minY * scale, ty: y + crop.maxX * scale)
        case 180:
            transform = .init(a: -scale, b: 0, c: 0, d: -scale,
                              tx: x + crop.maxX * scale, ty: y + crop.maxY * scale)
        case 270:
            transform = .init(a: 0, b: scale, c: -scale, d: 0,
                              tx: x + crop.maxY * scale, ty: y - crop.minX * scale)
        default:
            throw Failure.unsupportedGeometry
        }
        let mapped = crop.applying(transform)
        guard abs(mapped.minX - drawable.minX) < 0.000_01, abs(mapped.minY - drawable.minY) < 0.000_01,
              abs(mapped.width - drawable.width) < 0.000_01, abs(mapped.height - drawable.height) < 0.000_01,
              abs(hypot(transform.a, transform.b) - scale) < 0.000_01,
              abs(hypot(transform.c, transform.d) - scale) < 0.000_01 else {
            throw Failure.unsupportedGeometry
        }
        return Frame(page: page, width: Int(width), height: Int(height), drawable: drawable, transform: transform)
    }

    private static func valid(_ rect: CGRect) -> Bool {
        rect.width > 0 && rect.height > 0 &&
            [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy { $0.isFinite && abs($0) <= 14_400 }
    }

    private static func has(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
        var object: CGPDFObjectRef?
        return CGPDFDictionaryGetObject(dictionary, key, &object)
    }
}
