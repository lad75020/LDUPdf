import CoreGraphics
import Foundation
import ImageIO
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

nonisolated struct RasterImageSource {
    typealias Failure = RasterAdapter.Failure

    struct Frame {
        let width: Int
        let height: Int
        let orientation: Int

        var orientedWidth: Int { orientation >= 5 ? height : width }
        var orientedHeight: Int { orientation >= 5 ? width : height }

        // EXIF orientations expressed in Quartz's lower-left coordinates.
        var transform: CGAffineTransform {
            let w = CGFloat(width)
            let h = CGFloat(height)
            switch orientation {
            case 2: return .init(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)
            case 3: return .init(a: -1, b: 0, c: 0, d: -1, tx: w, ty: h)
            case 4: return .init(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
            case 5: return .init(a: 0, b: -1, c: -1, d: 0, tx: h, ty: w)
            case 6: return .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: w)
            case 7: return .init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
            case 8: return .init(a: 0, b: 1, c: -1, d: 0, tx: h, ty: 0)
            default: return .identity
            }
        }
    }

    static var noCache: CFDictionary { [kCGImageSourceShouldCache as String: false] as CFDictionary }

    private let source: CGImageSource
    let frames: [Frame]

    init(_ data: Data, format: ConversionFormat, check: () throws -> Void) throws {
        let gif: GIFLayout?
        let type: String
        switch format {
        case .png:
            guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else { throw Failure.invalidInput }
            try Self.admitStillPNG(data, check: check)
            type = "public.png"
            gif = nil
        case .jpeg:
            guard data.starts(with: [255, 216, 255]) else { throw Failure.invalidInput }
            type = "public.jpeg"
            gif = nil
        case .tiff:
            guard data.starts(with: [73, 73, 42, 0]) || data.starts(with: [77, 77, 0, 42]) else {
                throw Failure.invalidInput
            }
            type = "public.tiff"
            gif = nil
        case .gif:
            guard data.starts(with: "GIF87a".utf8) || data.starts(with: "GIF89a".utf8) else {
                throw Failure.invalidInput
            }
            gif = try data.withUnsafeBytes { try GIFLayout($0, check: check) }
            type = "com.compuserve.gif"
        default:
            throw Failure.unsupportedSettings
        }
        try check()
        guard let source = CGImageSourceCreateWithData(data as CFData, Self.noCache),
              (CGImageSourceGetType(source) as String?) == type,
              CGImageSourceGetStatus(source) == .statusComplete else { throw Failure.invalidInput }
        let count = CGImageSourceGetCount(source)
        guard (1...RasterAdapter.frameLimit).contains(count) else { throw Failure.resourceLimit }
        if format == .png || format == .jpeg {
            guard count == 1 else { throw Failure.unsupportedImage }
        }
        if let gif, count != gif.count { throw Failure.unsupportedImage }

        var frames: [Frame] = []
        var total = 0
        for index in 0..<count {
            try check()
            guard let metadata = CGImageSourceCopyPropertiesAtIndex(source, index, Self.noCache) as? [String: Any],
                  let width = metadata[kCGImagePropertyPixelWidth as String] as? Int,
                  let height = metadata[kCGImagePropertyPixelHeight as String] as? Int else { throw Failure.decodeFailed }
            try RasterAdapter.chargePixels(width, height, total: &total)
            if let gif, gif.width != width || gif.height != height { throw Failure.unsupportedImage }
            if let depth = metadata[kCGImagePropertyDepth as String] {
                guard let bits = depth as? Int, (1...16).contains(bits) else { throw Failure.unsupportedImage }
            }
            let orientation: Int
            if let value = metadata[kCGImagePropertyOrientation as String] {
                guard let raw = value as? Int, (1...8).contains(raw) else { throw Failure.unsupportedImage }
                orientation = raw
            } else {
                orientation = 1
            }
            frames.append(.init(width: width, height: height, orientation: orientation))
        }
        self.source = source
        self.frames = frames
    }

    func decode(_ index: Int) throws -> CGImage {
        let frame = frames[index]
        guard let image = CGImageSourceCreateImageAtIndex(source, index, Self.noCache),
              CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
              image.width == frame.width, image.height == frame.height else { throw Failure.decodeFailed }
        guard image.bitsPerComponent <= 16, image.bitsPerPixel <= 64,
              !image.bitmapInfo.contains(.floatComponents), image.colorSpace != nil else { throw Failure.unsupportedImage }
        return image
    }

    private static func admitStillPNG(_ data: Data, check: () throws -> Void) throws {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var position = 8
            var chunks = 0
            while bytes.count - position >= 12 {
                try check()
                chunks += 1
                guard chunks <= 16_384 else { throw Failure.resourceLimit }
                let length = Int(bytes[position]) << 24 | Int(bytes[position + 1]) << 16 |
                    Int(bytes[position + 2]) << 8 | Int(bytes[position + 3])
                guard length <= bytes.count - position - 12 else { throw Failure.invalidInput }
                let name = String(decoding: bytes[(position + 4)..<(position + 8)], as: UTF8.self)
                if ["acTL", "fcTL", "fdAT", "cICP", "mDCV", "cLLI"].contains(name) { throw Failure.unsupportedImage }
                position += 12 + length
                if name == "IEND", length == 0, position == bytes.count { return }
            }
            throw Failure.invalidInput
        }
    }

    /// A descriptor-only walk. ImageIO remains the pixel decoder. Full-canvas
    /// opaque frames are independent even when a GIF has disposal instructions.
    private struct GIFLayout {
        let width: Int
        let height: Int
        let count: Int

        init(_ bytes: UnsafeRawBufferPointer, check: () throws -> Void) throws {
            guard bytes.count >= 14 else { throw Failure.invalidInput }
            func word(_ index: Int) -> Int { Int(bytes[index]) | (Int(bytes[index + 1]) << 8) }
            let width = word(6)
            let height = word(8)
            let flags = bytes[10]
            func tableSize(_ flags: UInt8) -> Int {
                flags & 0x80 == 0 ? 0 : 3 * (1 << (Int(flags & 7) + 1))
            }
            var position = 13 + tableSize(flags)
            var count = 0
            var total = 0
            var hasTransparency = false
            var pendingTransparency: Bool?
            var blocks = 0

            func skipBlocks() throws {
                while position < bytes.count {
                    blocks += 1
                    if blocks.isMultiple(of: 256) { try check() }
                    guard blocks <= 262_144 else { throw Failure.resourceLimit }
                    let length = Int(bytes[position])
                    position += 1
                    guard length <= bytes.count - position else { throw Failure.invalidInput }
                    if length == 0 { return }
                    position += length
                }
                throw Failure.invalidInput
            }

            while position < bytes.count {
                try check()
                let marker = bytes[position]
                position += 1
                switch marker {
                case 0x3B:
                    guard position == bytes.count, count > 0, pendingTransparency == nil else { throw Failure.invalidInput }
                    if count > 1, hasTransparency { throw Failure.unsupportedImage }
                    self.width = width
                    self.height = height
                    self.count = count
                    return
                case 0x21:
                    guard position < bytes.count else { throw Failure.invalidInput }
                    let label = bytes[position]
                    position += 1
                    switch label {
                    case 0xF9:
                        guard pendingTransparency == nil, bytes.count - position >= 6,
                              bytes[position] == 4, bytes[position + 5] == 0 else { throw Failure.invalidInput }
                        pendingTransparency = bytes[position + 1] & 1 != 0
                        position += 6
                    case 0xFE, 0xFF:
                        try skipBlocks()
                    default:
                        throw Failure.unsupportedImage
                    }
                case 0x2C:
                    guard bytes.count - position >= 9 else { throw Failure.invalidInput }
                    guard word(position) == 0, word(position + 2) == 0,
                          word(position + 4) == width, word(position + 6) == height else {
                        throw Failure.unsupportedImage
                    }
                    count += 1
                    guard count <= RasterAdapter.frameLimit else { throw Failure.resourceLimit }
                    try RasterAdapter.chargePixels(width, height, total: &total)
                    hasTransparency = hasTransparency || pendingTransparency == true
                    pendingTransparency = nil
                    position += 9 + tableSize(bytes[position + 8])
                    guard position < bytes.count else { throw Failure.invalidInput }
                    position += 1 // LZW minimum code size, interpreted by ImageIO.
                    try skipBlocks()
                default:
                    throw Failure.invalidInput
                }
            }
            throw Failure.invalidInput
        }
    }
}
