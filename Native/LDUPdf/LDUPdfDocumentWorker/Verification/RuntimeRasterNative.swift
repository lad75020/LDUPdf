import Foundation
import CoreGraphics
import ImageIO
import PDFKit

#if DEBUG
/// Fixed stage identifiers only; zero-based page index accompanies each event.
/// No native object, pixel buffer, expected hash or publication authority escapes.
nonisolated enum RuntimeRasterNativeStage: Sendable, Equatable {
    case pngSource, pngProperties, pngDecode
    case bmpSource, bmpProperties, bmpDecode
    case coreGraphicsDraw, pdfKitDraw
}
#endif

/// All native objects stay on the caller's existing synchronous native lane.
/// Autorelease scopes prevent one page's ImageIO/PDFKit caches accumulating into
/// the next. The actual decoder receives only a bounded synthetic raw BMP.
nonisolated struct RuntimeRasterNative {
    typealias Failure = RuntimeRasterVerificationError
    typealias Work = RuntimeRasterWork

    static func verify(pdf: Data, bytes: UnsafeRawBufferPointer,
                       pages: [RuntimeRasterPDFPage], expectations: [RuntimeRasterPageExpectation],
                       limits: RuntimeRasterLimits, safePoint: () throws -> Void) throws
        -> [RuntimeRasterPageVerification] {
        try Self().verifyPages(pdf: pdf, bytes: bytes, pages: pages,
            expectations: expectations, limits: limits, safePoint: safePoint)
    }

    #if DEBUG
    // Stored only in this synchronous stack-scoped invocation. The public
    // callbacks remain nonescaping; neither self nor either callback is returned,
    // queued, retained by native objects or written to global/process state.
    private var observe: (RuntimeRasterNativeStage, Int) -> Void = { _, _ in }
    private var perturb: (RuntimeRasterNativeStage, Int) -> Bool = { _, _ in false }

    static func verify(pdf: Data, bytes: UnsafeRawBufferPointer,
                       pages: [RuntimeRasterPDFPage], expectations: [RuntimeRasterPageExpectation],
                       limits: RuntimeRasterLimits, safePoint: () throws -> Void,
                       observe: (RuntimeRasterNativeStage, Int) -> Void,
                       perturb: (RuntimeRasterNativeStage, Int) -> Bool) throws
        -> [RuntimeRasterPageVerification] {
        try withoutActuallyEscaping(observe) { observation in
            try withoutActuallyEscaping(perturb) { perturbation in
                try Self(observe: observation, perturb: perturbation).verifyPages(
                    pdf: pdf, bytes: bytes, pages: pages, expectations: expectations,
                    limits: limits, safePoint: safePoint)
            }
        }
    }
    #endif

    private func verifyPages(pdf: Data, bytes: UnsafeRawBufferPointer,
                       pages: [RuntimeRasterPDFPage], expectations: [RuntimeRasterPageExpectation],
                       limits: RuntimeRasterLimits, safePoint: () throws -> Void) throws
        -> [RuntimeRasterPageVerification] {
        var results: [RuntimeRasterPageVerification] = []
        for index in pages.indices {
            try safePoint()
            let receipt = try autoreleasepool {
                let page = pages[index]
                let expectation = expectations[index]
                // T020-MUTATION-PNG: full bypass recipe is in MUTATIONS.md.
                let oracle = try expectedPixels(expectation, index: index, limits: limits, safePoint: safePoint)
                guard try Work.hash(oracle, safePoint: safePoint) == expectation.sanitizedPixelSHA256 else {
                    throw Failure.pixelHashMismatch
                }
                let actualHash = try actualPixels(bytes: bytes, page: page, oracle: oracle,
                    expectation: expectation, index: index, safePoint: safePoint)
                try Work.masks(oracle, expectation: expectation, safePoint: safePoint)
                // Full coverage is an independent structural requirement, even
                // for solid pixels whose clipped rendering would look identical.
                guard page.fullCoverage else { throw Failure.renderMismatch }
                // T020-MUTATION-CG: replace this real render call, not just a hook.
                let cgHash = try renderCG(pdf, index: index, count: pages.count, page: page,
                                         oracle: oracle, safePoint: safePoint)
                // T020-MUTATION-PDFKIT: includes a separate page-two control.
                let kitHash = try renderPDFKit(pdf, index: index, count: pages.count, page: page,
                                              oracle: oracle, safePoint: safePoint)
                return RuntimeRasterPageVerification(pageID: expectation.pageID,
                    geometry: page.geometry, pixelWidth: page.width, pixelHeight: page.height,
                    decodedPixelSHA256: actualHash, coreGraphicsRenderSHA256: cgHash,
                    pdfKitRenderSHA256: kitHash)
            }
            results.append(receipt)
            try safePoint()
        }
        return results
    }

    private func expectedPixels(_ expectation: RuntimeRasterPageExpectation, index: Int,
                                       limits: RuntimeRasterLimits,
                                       safePoint: () throws -> Void) throws -> [UInt8] {
        try autoreleasepool {
            try admitPNG(expectation.sanitizedPNG, width: expectation.pixelWidth,
                         height: expectation.pixelHeight, limits: limits, safePoint: safePoint)
            return try decode(expectation.sanitizedPNG, type: "public.png",
                width: expectation.pixelWidth, height: expectation.pixelHeight, index: index, safePoint: safePoint)
        }
    }

    /// IHDR dimensions/caps are checked before CRC traversal or any native call.
    /// This operation-local generated oracle is not general PNG input. Only
    /// IHDR, optional bounded sRGB/eXIf, consecutive IDAT and terminal IEND are
    /// admitted. Reject unsupported metadata rather than stripping/repairing it.
    private func admitPNG(_ png: Data, width: Int, height: Int,
                                  limits: RuntimeRasterLimits, safePoint: () throws -> Void) throws {
        try png.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
            guard bytes.count >= 33, Array(bytes[0..<8]) == signature,
                  bigEndian(bytes, 8) == 13, String(decoding: bytes[12..<16], as: UTF8.self) == "IHDR" else {
                throw Failure.imageDecodeFailed
            }
            let headerWidth = Int(bigEndian(bytes, 16))
            let headerHeight = Int(bigEndian(bytes, 20))
            guard headerWidth > 0, headerHeight > 0 else { throw Failure.imageDecodeFailed }
            _ = try Work.pixels(width: headerWidth, height: headerHeight, limits: limits)
            try Work.workingBytes(width: headerWidth, height: headerHeight, pngBytes: bytes.count, limits: limits)
            guard bytes[24] == 8, bytes[25] == 2, bytes[26] == 0, bytes[27] == 0,
                  bytes[28] == 0 else { throw Failure.imageDecodeFailed }
            guard headerWidth == width, headerHeight == height else { throw Failure.geometryMismatch }
            var position = 8
            var sawIDAT = false
            var endedIDAT = false
            var sawEnd = false
            var sawSRGB = false
            var sawExif = false
            while position < bytes.count {
                try safePoint()
                guard bytes.count - position >= 12 else { throw Failure.imageDecodeFailed }
                let length = Int(bigEndian(bytes, position))
                guard length <= bytes.count - position - 12 else { throw Failure.imageDecodeFailed }
                let body = position + 8
                let crcPosition = body + length // guarded by remaining byte count.
                let type = String(decoding: bytes[(position + 4)..<body], as: UTF8.self)
                for byte in bytes[(position + 4)..<body] {
                    guard (65...90).contains(byte) || (97...122).contains(byte) else {
                        throw Failure.imageDecodeFailed
                    }
                }
                if position == 8 {
                    guard type == "IHDR", length == 13 else { throw Failure.imageDecodeFailed }
                } else if type == "IHDR" { throw Failure.imageDecodeFailed }
                switch type {
                case "IHDR": break // already proved exactly once and first.
                case "sRGB":
                    guard !sawSRGB, !sawIDAT, length == 1, bytes[body] <= 3 else {
                        throw Failure.imageDecodeFailed
                    }
                    sawSRGB = true
                case "eXIf":
                    guard !sawExif, !sawIDAT, length == 56 else { throw Failure.imageDecodeFailed }
                    // ImageIO's observed tiny big-endian TIFF: only the two
                    // Exif pixel dimensions vary. No general TIFF parser/offsets.
                    let template = generatedExif(width: headerWidth, height: headerHeight)
                    guard bytes[body..<crcPosition].elementsEqual(template) else {
                        throw Failure.imageDecodeFailed
                    }
                    sawExif = true
                case "IDAT":
                    guard !endedIDAT else { throw Failure.imageDecodeFailed }
                    sawIDAT = true
                case "IEND": break // length, prior IDAT and terminal position checked below.
                default: throw Failure.imageDecodeFailed
                }
                if type != "IDAT", sawIDAT { endedIDAT = true }
                var crc = UInt32.max
                for index in (position + 4)..<crcPosition {
                    if (index - position - 4) % 16_384 == 0 { try safePoint() }
                    crc ^= UInt32(bytes[index])
                    for _ in 0..<8 {
                        crc = (crc >> 1) ^ ((crc & 1) == 1 ? 0xedb88320 : 0)
                    }
                }
                guard crc ^ UInt32.max == bigEndian(bytes, crcPosition) else { throw Failure.imageDecodeFailed }
                position = crcPosition + 4
                if type == "IEND" {
                    guard length == 0, sawIDAT, position == bytes.count else { throw Failure.imageDecodeFailed }
                    sawEnd = true
                    break
                }
            }
            guard sawEnd else { throw Failure.imageDecodeFailed }
            try safePoint()
        }
    }

    /// Pinned to the generated opaque DeviceRGB public.png oracle profile.
    /// TIFF bytes are constant apart from the IHDR-bound uint32 dimensions.
    private func generatedExif(width: Int, height: Int) -> [UInt8] {
        var bytes: [UInt8] = [
            0x4d, 0x4d, 0x00, 0x2a, 0x00, 0x00, 0x00, 0x08,
            0x00, 0x01, 0x87, 0x69, 0x00, 0x04, 0x00, 0x00,
            0x00, 0x01, 0x00, 0x00, 0x00, 0x1a, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x02, 0xa0, 0x02, 0x00, 0x04,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
            0xa0, 0x03, 0x00, 0x04, 0x00, 0x00, 0x00, 0x01,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ]
        for offset in 0..<4 {
            bytes[36 + offset] = UInt8(truncatingIfNeeded: width >> (24 - 8 * offset))
            bytes[48 + offset] = UInt8(truncatingIfNeeded: height >> (24 - 8 * offset))
        }
        return bytes
    }

    private func bigEndian(_ bytes: UnsafeRawBufferPointer, _ index: Int) -> UInt32 {
        UInt32(bytes[index]) << 24 | UInt32(bytes[index + 1]) << 16 |
            UInt32(bytes[index + 2]) << 8 | UInt32(bytes[index + 3])
    }

    private func actualPixels(bytes: UnsafeRawBufferPointer, page: RuntimeRasterPDFPage,
                                     oracle: [UInt8], expectation: RuntimeRasterPageExpectation, index: Int,
                                     safePoint: () throws -> Void) throws -> Data {
        try autoreleasepool {
            // T020-MUTATION-BMP: bypass decode while keeping equality/hash/masks.
            let bmp = try bitmapWrapper(bytes: bytes, page: page, safePoint: safePoint)
            let actual = try decode(bmp, type: "com.microsoft.bmp", width: page.width,
                                    height: page.height, index: index, safePoint: safePoint)
            let agreesWithRaw = try actual.withUnsafeBytes {
                try Work.equal($0, UnsafeRawBufferPointer(rebasing: bytes[page.rawRGB]), safePoint: safePoint)
            }
            guard agreesWithRaw, try Work.equal(actual, oracle, safePoint: safePoint) else {
                throw Failure.pixelHashMismatch
            }
            let hash = try Work.hash(actual, safePoint: safePoint)
            guard hash == expectation.sanitizedPixelSHA256 else { throw Failure.pixelHashMismatch }
            try Work.masks(actual, expectation: expectation, safePoint: safePoint)
            return hash
        }
    }

    /// Positive-height bottom-up 24-bit BI_RGB. Only synthetic padding/header
    /// bytes accompany the exact output pixels; nothing is written to a file.
    private func bitmapWrapper(bytes: UnsafeRawBufferPointer, page: RuntimeRasterPDFPage,
                                      safePoint: () throws -> Void) throws -> Data {
        let row = try Work.multiply(page.width, 3)
        let stride = try Work.multiply(try Work.add(row, 3) / 4, 4)
        let storage = try Work.multiply(stride, page.height)
        let count = try Work.add(54, storage)
        guard let fileSize = UInt32(exactly: count), let imageSize = UInt32(exactly: storage),
              let width = UInt32(exactly: page.width), let height = UInt32(exactly: page.height) else {
            throw Failure.resourceLimit
        }
        try safePoint()
        var bmp = Data(repeating: 0, count: count)
        try bmp.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
            output[0] = 66; output[1] = 77
            littleEndian(fileSize, into: output, at: 2)
            littleEndian(54, into: output, at: 10)
            littleEndian(40, into: output, at: 14)
            littleEndian(width, into: output, at: 18)
            littleEndian(height, into: output, at: 22)
            output[26] = 1; output[28] = 24
            littleEndian(imageSize, into: output, at: 34)
            for y in 0..<page.height {
                try safePoint()
                let source = page.rawRGB.lowerBound + (page.height - 1 - y) * row
                let target = 54 + y * stride
                for x in 0..<page.width {
                    if x % 4_096 == 0 { try safePoint() }
                    let input = source + 3 * x
                    let destination = target + 3 * x
                    output[destination] = bytes[input + 2]
                    output[destination + 1] = bytes[input + 1]
                    output[destination + 2] = bytes[input]
                }
            }
        }
        try safePoint()
        return bmp
    }

    private func littleEndian(_ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at index: Int) {
        for byte in 0..<4 { bytes[index + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
    }

    private func decode(_ data: Data, type: String, width: Int, height: Int, index: Int,
                               safePoint: () throws -> Void) throws -> [UInt8] {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let sourceValue = try Work.native(safePoint) {
            let value = CGImageSourceCreateWithData(data as CFData, options)
            #if DEBUG
            observe(type == "public.png" ? .pngSource : .bmpSource, index)
            #endif
            return value
        }
        guard let source = sourceValue else { throw Failure.imageDecodeFailed }
        let facts = try Work.native(safePoint) {
            let value = (CGImageSourceGetCount(source), CGImageSourceGetType(source), CGImageSourceGetStatus(source),
                         CGImageSourceGetStatusAtIndex(source, 0),
                         CGImageSourceCopyPropertiesAtIndex(source, 0, options))
            #if DEBUG
            observe(type == "public.png" ? .pngProperties : .bmpProperties, index)
            #endif
            return value
        }
        guard facts.0 == 1, let sourceType = facts.1, sourceType as String == type,
              facts.2 == .statusComplete, facts.3 == .statusComplete,
              let properties = facts.4 as? [String: Any],
              (properties[kCGImagePropertyPixelWidth as String] as? NSNumber)?.intValue == width,
              (properties[kCGImagePropertyPixelHeight as String] as? NSNumber)?.intValue == height,
              (properties[kCGImagePropertyDepth as String] as? NSNumber)?.intValue == 8,
              (properties[kCGImagePropertyColorModel as String] as? String) == (kCGImagePropertyColorModelRGB as String),
              (properties[kCGImagePropertyHasAlpha as String] as? NSNumber)?.boolValue != true else {
            throw Failure.imageDecodeFailed
        }
        let decoded = try Work.native(safePoint) {
            CGImageSourceCreateImageAtIndex(source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        guard let image = decoded else { throw Failure.imageDecodeFailed }
        let maximumRowBytes = try Work.nativeRowBytes(width: width)
        let imageFacts = try Work.native(safePoint) {
            (image.width == width && image.height == height && image.bitsPerComponent == 8 &&
             image.bitsPerPixel > 0 && image.bitsPerPixel <= 32 && image.colorSpace?.model == .rgb &&
             (image.alphaInfo == .none || image.alphaInfo == .noneSkipFirst || image.alphaInfo == .noneSkipLast),
             image.bytesPerRow)
        }
        guard imageFacts.0, imageFacts.1 > 0 else { throw Failure.imageDecodeFailed }
        guard imageFacts.1 <= maximumRowBytes else { throw Failure.resourceLimit }
        var pixels = try bitmap(width: width, height: height, safePoint: safePoint) { context in
            try Work.native(safePoint) {
                context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
                #if DEBUG
                observe(type == "public.png" ? .pngDecode : .bmpDecode, index)
                #endif
            }
        }
        #if DEBUG
        // A single RGB channel AFTER real ImageIO decode, draw, flush and RGB
        // normalization. No caller can supply substitute pixels or a hash.
        if perturb(type == "public.png" ? .pngDecode : .bmpDecode, index) {
            pixels[0] ^= 1 // GREEN: exactly one returned RGB channel.
        }
        #endif
        return pixels
    }

    private func renderCG(_ pdf: Data, index: Int, count: Int, page: RuntimeRasterPDFPage,
                                 oracle: [UInt8], safePoint: () throws -> Void) throws -> Data {
        try autoreleasepool {
            let providerValue = try Work.native(safePoint) { CGDataProvider(data: pdf as CFData) }
            guard let provider = providerValue else { throw Failure.invalidPDF }
            let documentValue = try Work.native(safePoint) { CGPDFDocument(provider) }
            guard let document = documentValue else { throw Failure.invalidPDF }
            guard try Work.native(safePoint, { document.numberOfPages }) == count else {
                throw Failure.pageCountMismatch
            }
            let pageValue = try Work.native(safePoint) { document.page(at: index + 1) }
            guard let nativePage = pageValue else { throw Failure.invalidPDF }
            let expected = rectangle(page.geometry)
            let correctGeometry = try Work.native(safePoint) {
                nativePage.getBoxRect(.mediaBox) == expected && nativePage.getBoxRect(.cropBox) == expected &&
                    nativePage.rotationAngle == 0
            }
            guard correctGeometry else { throw Failure.geometryMismatch }
            var actual = try bitmap(width: page.width, height: page.height, safePoint: safePoint) { context in
                try Work.native(safePoint) {
                    context.scaleBy(x: CGFloat(page.width) / expected.width, y: CGFloat(page.height) / expected.height)
                }
                try Work.native(safePoint) {
                    context.drawPDFPage(nativePage)
                    #if DEBUG
                    observe(.coreGraphicsDraw, index)
                    #endif
                }
            }
            #if DEBUG
            // Perturb only the normalized pixels returned by the real draw.
            if perturb(.coreGraphicsDraw, index) {
                actual[0] ^= 1 // GREEN: exactly one returned RGB channel.
            }
            #endif
            guard try Work.equal(actual, oracle, safePoint: safePoint) else { throw Failure.renderMismatch }
            return try Work.hash(actual, safePoint: safePoint)
        }
    }

    private func renderPDFKit(_ pdf: Data, index: Int, count: Int, page: RuntimeRasterPDFPage,
                                     oracle: [UInt8], safePoint: () throws -> Void) throws -> Data {
        try autoreleasepool {
            let documentValue = try Work.native(safePoint) { PDFDocument(data: pdf) }
            guard let document = documentValue else { throw Failure.invalidPDF }
            guard try Work.native(safePoint, { document.pageCount }) == count else { throw Failure.pageCountMismatch }
            let pageValue = try Work.native(safePoint) { document.page(at: index) }
            guard let nativePage = pageValue else { throw Failure.invalidPDF }
            let expected = rectangle(page.geometry)
            let correctGeometry = try Work.native(safePoint) {
                nativePage.bounds(for: .mediaBox) == expected && nativePage.bounds(for: .cropBox) == expected &&
                    nativePage.rotation == 0
            }
            guard correctGeometry else { throw Failure.geometryMismatch }
            var actual = try bitmap(width: page.width, height: page.height, safePoint: safePoint) { context in
                try Work.native(safePoint) {
                    context.scaleBy(x: CGFloat(page.width) / expected.width, y: CGFloat(page.height) / expected.height)
                }
                try Work.native(safePoint) {
                    nativePage.draw(with: .mediaBox, to: context)
                    #if DEBUG
                    observe(.pdfKitDraw, index)
                    #endif
                }
            }
            #if DEBUG
            // Perturb only the normalized pixels returned by the real draw.
            if perturb(.pdfKitDraw, index) {
                actual[0] ^= 1 // GREEN: exactly one returned RGB channel.
            }
            #endif
            guard try Work.equal(actual, oracle, safePoint: safePoint) else { throw Failure.renderMismatch }
            return try Work.hash(actual, safePoint: safePoint)
        }
    }

    private func rectangle(_ geometry: RuntimeRasterGeometry) -> CGRect {
        CGRect(x: 0, y: 0, width: CGFloat(geometry.widthPoints), height: CGFloat(geometry.heightPoints))
    }

    /// This matches the qualified native controls: RGBA DeviceRGB, no context
    /// row flip, white backdrop, antialiasing disabled and nearest interpolation.
    private func bitmap(width: Int, height: Int, safePoint: () throws -> Void,
                               paint: (CGContext) throws -> Void) throws -> [UInt8] {
        let stride = try Work.multiply(width, 4)
        let count = try Work.multiply(stride, height)
        try safePoint()
        var rgba = [UInt8](repeating: 0, count: count)
        try rgba.withUnsafeMutableBytes { storage in
            let colorSpace = try Work.native(safePoint) { CGColorSpaceCreateDeviceRGB() }
            let contextValue = try Work.native(safePoint) {
                CGContext(data: storage.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: stride, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            }
            guard let context = contextValue else { throw Failure.imageDecodeFailed }
            try Work.native(safePoint) {
                context.setShouldAntialias(false)
                context.setAllowsAntialiasing(false)
                context.interpolationQuality = .none
                context.setFillColor(gray: 1, alpha: 1)
            }
            try Work.native(safePoint) {
                context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            }
            try paint(context)
            try Work.native(safePoint) { context.flush() }
        }
        // Compact in place, preserving a single allocation with capacity 4*p.
        try rgba.withUnsafeMutableBufferPointer { buffer in
            for y in 0..<height {
                try safePoint()
                for x in 0..<width {
                    if x % 4_096 == 0 { try safePoint() }
                    let pixel = y * width + x
                    let source = pixel * 4
                    guard buffer[source + 3] == 255 else { throw Failure.imageDecodeFailed }
                    let red = buffer[source], green = buffer[source + 1], blue = buffer[source + 2]
                    let destination = pixel * 3
                    buffer[destination] = red
                    buffer[destination + 1] = green
                    buffer[destination + 2] = blue
                }
            }
        }
        rgba.removeLast(count / 4)
        try safePoint()
        return rgba
    }
}
