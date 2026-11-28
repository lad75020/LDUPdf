import CoreGraphics
import Foundation
import ImageIO
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

/// Synchronous bytes-only conversion on the caller's existing worker lane.
/// The caller binds ordinals to its admitted source and owns the deadline,
/// fidelity consent and publication of any completed result.
nonisolated enum RasterAdapter {
    enum Failure: Error, Equatable {
        case invalidInput, invalidSelection, permissionDenied, unsupportedSettings
        case unsupportedImage, unsupportedGeometry, unsupportedOverlay
        case resourceLimit, decodeFailed, outputFailed
    }

    enum Background: Sendable { case transparent, white }

    struct Artifact: Sendable {
        let data: Data
        let format: ConversionFormat
        let sourceOrdinals: [Int]
    }

    struct Output: Sendable {
        let artifacts: [Artifact]
        let reports: [DocumentLayout.Report]
        var requiresReview: Bool { reports.contains { $0.state != .observed } }
    }

    static let encodedLimit = 32 * 1024 * 1024
    static let outputLimit = 64 * 1024 * 1024
    static let frameLimit = 100
    static let dimensionLimit = 8_192
    static let framePixelLimit = 16_777_216
    static let totalPixelLimit = 33_554_432

    static func toPDF(_ data: Data, format: ConversionFormat, frameOrdinals: [Int],
                      background: Background = .transparent,
                      checkCancellation: () throws -> Void = {}) throws -> Output {
        try checkCancellation()
        try admitBytes(data)
        let source = try RasterImageSource(data, format: format, check: checkCancellation)
        try admitSelection(frameOrdinals, count: source.frames.count)
        // Repeated selections also consume work, even though their source
        // frame was already counted once when admitting the container.
        var selectedPixels = 0
        for index in frameOrdinals {
            let frame = source.frames[index]
            try chargePixels(frame.width, frame.height, total: &selectedPixels)
        }

        let buffer = RasterOutputBuffer(limit: outputLimit)
        let consumer = try buffer.consumer()
        guard let pdf = CGContext(consumer: consumer, mediaBox: nil, nil) else { throw Failure.outputFailed }
        let space = try sRGB()
        for index in frameOrdinals {
            try checkCancellation()
            try autoreleasepool {
                let frame = source.frames[index]
                let canvas = try bitmap(width: frame.orientedWidth, height: frame.orientedHeight,
                                        space: space, background: background, alpha: background == .transparent)
                let image = try source.decode(index)
                try checkCancellation()
                canvas.interpolationQuality = .none
                canvas.concatenate(frame.transform)
                canvas.draw(image, in: CGRect(x: 0, y: 0, width: frame.width, height: frame.height))
                guard let normalized = canvas.makeImage() else { throw Failure.outputFailed }
                var box = CGRect(x: 0, y: 0, width: frame.orientedWidth, height: frame.orientedHeight)
                let bounds = Data(bytes: &box, count: MemoryLayout<CGRect>.size)
                pdf.beginPDFPage([kCGPDFContextMediaBox as String: bounds] as CFDictionary)
                pdf.interpolationQuality = .none
                pdf.draw(normalized, in: box)
                pdf.endPDFPage()
                try buffer.checkLimit()
            }
            try checkCancellation()
        }
        pdf.closePDF()
        let bytes = try buffer.result()
        try checkCancellation()
        guard let provider = CGDataProvider(data: bytes as CFData),
              let result = CGPDFDocument(provider), result.numberOfPages == frameOrdinals.count else {
            throw Failure.outputFailed
        }
        for (occurrence, index) in frameOrdinals.enumerated() {
            try checkCancellation()
            let frame = source.frames[index]
            guard result.page(at: occurrence + 1)?.getBoxRect(.mediaBox) ==
                    CGRect(x: 0, y: 0, width: frame.orientedWidth, height: frame.orientedHeight) else {
                throw Failure.outputFailed
            }
        }
        try checkCancellation()
        var reports: [DocumentLayout.Report] = [
            .init(property: .selectedOrder, state: .observed, reason: "One PDF page per requested frame occurrence, in request order."),
            .init(property: .geometry, state: .requiresReview, reason: "One oriented pixel maps to one PDF point. Source resolution and pixel aspect metadata are discarded."),
            .init(property: .graphics, state: .requiresReview, reason: background == .white
                  ? "ImageIO and Quartz convert samples to 8-bit sRGB and composite transparency onto white."
                  : "ImageIO and Quartz convert samples to 8-bit sRGB and retain decoded transparency. PDF viewers choose the background for unpainted areas."),
            .init(property: .metadata, state: .unsupported, reason: "Source metadata is not transferred. Supported orientation is applied to pixels.")
        ]
        if format == .gif {
            reports.append(.init(property: .graphics, state: .requiresReview,
                                 reason: "GIF frames become still pages. Animation timing, looping and disposal are discarded. Dependent frames are refused."))
        }
        return Output(artifacts: [.init(data: bytes, format: .pdf, sourceOrdinals: frameOrdinals)], reports: reports)
    }

    static func fromPDF(_ data: Data, pageOrdinals: [Int], options: ConversionOptions,
                        checkCancellation: () throws -> Void = {}) throws -> Output {
        try checkCancellation()
        try admitBytes(data)
        let settings = try RasterPDFSource.Settings(options)
        let pages = try RasterPDFSource(data, ordinals: pageOrdinals, dpi: settings.dpi, check: checkCancellation)
        let groups = settings.multipage ? [pages.frames.indices] : pages.frames.indices.map { $0..<($0 + 1) }
        let space = try sRGB()
        var remaining = outputLimit
        var artifacts: [Artifact] = []
        for group in groups {
            try checkCancellation()
            let bytes = try autoreleasepool {
                try encode(pages, group: group, settings: settings, space: space,
                           remaining: remaining, check: checkCancellation)
            }
            remaining -= bytes.count
            artifacts.append(.init(data: bytes, format: options.format, sourceOrdinals: group.map { pageOrdinals[$0] }))
        }
        try checkCancellation()
        return Output(artifacts: artifacts, reports: settings.reports)
    }

    private static func encode(_ source: RasterPDFSource, group: Range<Int>, settings: RasterPDFSource.Settings,
                               space: CGColorSpace, remaining: Int, check: () throws -> Void) throws -> Data {
        let buffer = RasterOutputBuffer(limit: remaining)
        let consumer = try buffer.consumer()
        guard let destination = CGImageDestinationCreateWithDataConsumer(consumer, settings.type as CFString,
                                                                         group.count, nil) else {
            throw Failure.outputFailed
        }
        for index in group {
            try check()
            try autoreleasepool {
                let frame = source.frames[index]
                let context = try bitmap(width: frame.width, height: frame.height, space: space,
                                         background: settings.background, alpha: settings.alpha)
                context.clip(to: frame.drawable)
                context.concatenate(frame.transform)
                context.drawPDFPage(frame.page)
                try check()
                guard let image = context.makeImage() else { throw Failure.outputFailed }
                CGImageDestinationAddImage(destination, image, settings.properties)
                try buffer.checkLimit()
            }
            try check()
        }
        let finalized = CGImageDestinationFinalize(destination)
        try buffer.checkLimit()
        guard finalized else { throw Failure.outputFailed }
        try check()
        let bytes = try buffer.result()
        // Inspect the encoded container without decoding pixels. A successful
        // finalize alone does not establish that all frames were written.
        guard let sourceCheck = CGImageSourceCreateWithData(bytes as CFData, RasterImageSource.noCache),
              CGImageSourceGetStatus(sourceCheck) == .statusComplete,
              (CGImageSourceGetType(sourceCheck) as String?) == settings.type,
              CGImageSourceGetCount(sourceCheck) == group.count else { throw Failure.outputFailed }
        for (frameIndex, occurrence) in group.enumerated() {
            try check()
            guard let properties = CGImageSourceCopyPropertiesAtIndex(sourceCheck, frameIndex, RasterImageSource.noCache)
                    as? [String: Any],
                  properties[kCGImagePropertyPixelWidth as String] as? Int == source.frames[occurrence].width,
                  properties[kCGImagePropertyPixelHeight as String] as? Int == source.frames[occurrence].height else {
                throw Failure.outputFailed
            }
        }
        return bytes
    }

    static func admitSelection(_ indices: [Int], count: Int) throws {
        guard indices.count <= frameLimit else { throw Failure.resourceLimit }
        guard !indices.isEmpty, indices.allSatisfy({ (0..<count).contains($0) }) else { throw Failure.invalidSelection }
    }

    static func chargePixels(_ width: Int, _ height: Int, total: inout Int) throws {
        guard (1...dimensionLimit).contains(width), (1...dimensionLimit).contains(height) else {
            throw Failure.resourceLimit
        }
        let pixels = width * height
        guard pixels <= framePixelLimit, pixels <= totalPixelLimit - total else { throw Failure.resourceLimit }
        total += pixels
    }

    private static func admitBytes(_ data: Data) throws {
        guard !data.isEmpty else { throw Failure.invalidInput }
        guard data.count <= encodedLimit else { throw Failure.resourceLimit }
    }

    private static func sRGB() throws -> CGColorSpace {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw Failure.outputFailed }
        return space
    }

    private static func bitmap(width: Int, height: Int, space: CGColorSpace,
                               background: Background, alpha: Bool) throws -> CGContext {
        let alphaInfo: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: alphaInfo.rawValue) else {
            throw Failure.outputFailed
        }
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        if background == .white {
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(rect)
        } else {
            context.clear(rect)
        }
        return context
    }
}

/// The consumer owns this private accumulator through its release callback.
/// Returning a short write discards the entire operation via checkLimit().
private nonisolated final class RasterOutputBuffer {
    private let limit: Int
    private var data = Data()
    private var overflow = false

    init(limit: Int) { self.limit = limit }

    func consumer() throws -> CGDataConsumer {
        var callbacks = CGDataConsumerCallbacks(putBytes: { info, bytes, count in
            guard let info else { return 0 }
            let output = Unmanaged<RasterOutputBuffer>.fromOpaque(info).takeUnretainedValue()
            guard !output.overflow, count <= output.limit - output.data.count else {
                output.overflow = true
                return 0
            }
            output.data.append(bytes.assumingMemoryBound(to: UInt8.self), count: count)
            return count
        }, releaseConsumer: { info in
            if let info { Unmanaged<RasterOutputBuffer>.fromOpaque(info).release() }
        })
        let info = Unmanaged.passRetained(self)
        guard let consumer = CGDataConsumer(info: info.toOpaque(), cbks: &callbacks) else {
            info.release()
            throw RasterAdapter.Failure.outputFailed
        }
        return consumer
    }

    func checkLimit() throws {
        if overflow { throw RasterAdapter.Failure.resourceLimit }
    }

    func result() throws -> Data {
        try checkLimit()
        guard !data.isEmpty else { throw RasterAdapter.Failure.outputFailed }
        return data
    }
}
