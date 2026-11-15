import CoreGraphics
import Foundation
import ImageIO

/// ImageIO is independent of PDFium. All allocations are dimension/byte bounded
/// before decode. No external data provider or URL ever enters these APIs.
nonisolated enum T034Raster {
    struct Pixels: Sendable, Equatable {
        let width: Int, height: Int
        let bgra: Data // opaque, top-down; PDFium bitmap convention
    }
    static func decode(_ bytes: Data, format: ImageArtifactFormat, width: Int, height: Int, requireQualifiedJPEG: Bool = false) throws -> Pixels {
        guard !bytes.isEmpty, bytes.count <= 16 * 1_024 * 1_024,
              width > 0, height > 0, width <= 4096, height <= 4096,
              width * height <= SelectedImageResource.maximumPixels else { throw OperationError(code: .resourceLimit) }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?,
              type == (format == .png ? "public.png" : "public.jpeg"),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let h = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              w.doubleValue == Double(width), h.doubleValue == Double(height),
              ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) == 1,
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              image.width == width, image.height == height, image.bitsPerComponent == 8,
              [.rgb, .monochrome].contains(image.colorSpace?.model ?? .unknown) else {
            throw OperationError(code: .unsupportedContent)
        }
        // New/replace JPEG bytes are embedded as DeviceRGB by the existing
        // native branch. Only the measured sRGB RGB profile is admitted there;
        // an arbitrary ICC-to-RGB expected raster cannot certify those bytes.
        // Source JPEG observation/extraction deliberately keeps its old exact
        // encoded-payload path (the default argument is false).
        if requireQualifiedJPEG, format == .jpeg {
            guard image.colorSpace?.model == .rgb, image.colorSpace?.name == CGColorSpace.sRGB else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        var output = Data(count: width * height * 4)
        try output.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo:
                    CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else {
                throw OperationError(code: .resourceLimit)
            }
            context.interpolationQuality = .none
            // A bitmap context already writes CGImage rows in top-down order.
            // An extra CTM flip reverses the selected PNG/JPEG's pixel rows.
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        guard output.enumerated().allSatisfy({ $0.offset % 4 != 3 || $0.element == 255 }) else {
            throw OperationError(code: .unsupportedContent) // no hidden mask/alpha flattening
        }
        return Pixels(width: width, height: height, bgra: output)
    }
    static func raw(_ bytes: Data, width: Int, height: Int, gray: Bool) throws -> Pixels {
        guard width > 0, height > 0, width <= 4096, height <= 4096,
              width * height <= SelectedImageResource.maximumPixels,
              bytes.count == width * height * (gray ? 1 : 3) else { throw OperationError(code: .resourceLimit) }
        let source = [UInt8](bytes)
        var output = Data(count: width * height * 4)
        output.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
            for pixel in 0..<(width * height) {
                let i = pixel * (gray ? 1 : 3), o = pixel * 4
                buffer[o] = source[i + (gray ? 0 : 2)]; buffer[o+1] = source[i + (gray ? 0 : 1)]
                buffer[o+2] = source[i]; buffer[o+3] = 255
            }
        }
        return Pixels(width: width, height: height, bgra: output)
    }
    static func png(_ pixels: Pixels) throws -> Data {
        guard let provider = CGDataProvider(data: pixels.bgra as CFData),
              let image = CGImage(width: pixels.width, height: pixels.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: pixels.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo:
                    CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw OperationError(code: .verificationFailed)
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
            throw OperationError(code: .providerUnavailable)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination), data.length <= WorkerTransportCodec.maximumStageBytes else {
            throw OperationError(code: .verificationFailed)
        }
        let result = data as Data
        guard try decode(result, format: .png, width: pixels.width, height: pixels.height) == pixels else {
            throw OperationError(code: .verificationFailed)
        }
        return result
    }
}
