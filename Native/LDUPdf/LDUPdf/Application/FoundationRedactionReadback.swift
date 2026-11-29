import CryptoKit
import Foundation

/// App-only recognizer for the single T020 canonical generated profile. It has
/// no PDF token/model/parser fallback, renderer, writer or worker-source imports.
/// Every non-pixel byte must equal the format; pixel spans are consumed by their
/// independently derived dimensions. Thus extra objects/keys/filters/history,
/// alternate encodings, gaps, wrong xrefs and trailing bytes all refuse.
nonisolated enum FoundationRedactionReadback {
    #if DEBUG
    static func verify(_ pdf: Data, review: FoundationRedactionReview) throws {
        try review.validate()
        try verifyProfile(pdf, pageCount: review.pages.count, maximumImageBytes: FoundationRedactionWire.maximumPNGBytes,
            dimensions: { index in
                let page = review.pages[index]
                return (page.widthPoints, page.heightPoints, page.pixelWidth, page.pixelHeight)
            }, verifyPixels: { bytes, range, index in
                try pixels(bytes, range: range, page: review.pages[index])
            })
    }
    #endif

    @concurrent static func verify(_ pdf: Data, manifest: SanitizedRasterManifest) async throws {
        try manifest.validate()
        guard manifest.purpose == .redaction, [72.0, 144.0].contains(manifest.render.dpi),
              (1...8).contains(manifest.pages.count) else { throw refused() }
        try verifyProfile(pdf, pageCount: manifest.pages.count, maximumImageBytes: 384 * 1024,
            dimensions: { index in
                let page = manifest.pages[index]
                return (page.outputWidthPoints, page.outputHeightPoints, page.pixelWidth, page.pixelHeight)
            }, verifyPixels: { bytes, range, index in
                let page = manifest.pages[index]
                let digest = SHA256.hash(data: Data(bytes[range])).map { String(format: "%02x", $0) }.joined()
                guard digest == page.outputImageSHA256 else { throw refused() }
                for mask in page.masks {
                    for y in mask.y..<(mask.y + mask.height) {
                        try Task.checkCancellation()
                        for x in mask.x..<(mask.x + mask.width) {
                            let i = range.lowerBound + (y * page.pixelWidth + x) * 3
                            guard bytes[i] == mask.fill.red, bytes[i + 1] == mask.fill.green,
                                  bytes[i + 2] == mask.fill.blue else { throw refused() }
                        }
                    }
                }
            })
    }

    private static func verifyProfile(_ pdf: Data, pageCount: Int, maximumImageBytes: Int,
                                      dimensions: (Int) -> (Double, Double, Int, Int),
                                      verifyPixels: (UnsafeRawBufferPointer, Range<Int>, Int) throws -> Void) throws {
        guard pdf.count <= WorkerTransportCodec.maximumWireBytes else { throw refused() }
        try pdf.withUnsafeBytes { bytes in
            var c = Cursor(bytes: bytes)
            var offsets: [Int] = []
            try c.take("%PDF-1.4\n")
            try begin(1, cursor: &c, offsets: &offsets)
            try c.take("<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
            try begin(2, cursor: &c, offsets: &offsets)
            let kids = (0..<pageCount).map { "\(3 + $0 * 3) 0 R" }.joined(separator: " ")
            try c.take("<< /Type /Pages /Kids [\(kids)] /Count \(pageCount) >>\nendobj\n")
            for index in 0..<pageCount {
                try Task.checkCancellation()
                let (width, height, pixelWidth, pixelHeight) = dimensions(index)
                guard (1...1_440).contains(width), (1...1_440).contains(height),
                      width.rounded(.towardZero) == width, height.rounded(.towardZero) == height else {
                    throw refused()
                }
                let w = Int(width), h = Int(height)
                let id = 3 + index * 3
                try begin(id, cursor: &c, offsets: &offsets)
                try c.take("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(w) \(h)] /Resources << /XObject << /Im0 \(id + 1) 0 R >> >> /Contents \(id + 2) 0 R >>\nendobj\n")
                try begin(id + 1, cursor: &c, offsets: &offsets)
                let length = pixelWidth * pixelHeight * 3 // Page admission bounds the multiplication.
                guard length <= maximumImageBytes else { throw refused() }
                try c.take("<< /Type /XObject /Subtype /Image /Width \(pixelWidth) /Height \(pixelHeight) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length \(length) >>\nstream\n")
                try verifyPixels(bytes, c.span(length), index)
                try c.take("\nendstream\nendobj\n")
                try begin(id + 2, cursor: &c, offsets: &offsets)
                let operators = "q\n\(w) 0 0 \(h) 0 0 cm\n/Im0 Do\nQ\n"
                try c.take("<< /Length \(operators.utf8.count) >>\nstream\n\(operators)\nendstream\nendobj\n")
            }
            let xref = c.position, size = offsets.count + 1
            guard offsets.count == 2 + 3 * pageCount else { throw refused() }
            try c.take("xref\n0 \(size)\n0000000000 65535 f \n")
            for offset in offsets {
                let decimal = String(offset)
                guard decimal.count <= 10 else { throw refused() }
                try c.take(String(repeating: "0", count: 10 - decimal.count) + decimal + " 00000 n \n")
            }
            try c.take("trailer\n<< /Size \(size) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n")
            guard c.position == bytes.count else { throw refused() }
        }
    }

    private static func begin(_ id: Int, cursor: inout Cursor, offsets: inout [Int]) throws {
        guard id == offsets.count + 1, id <= 26 else { throw refused() }
        offsets.append(cursor.position)
        try cursor.take("\(id) 0 obj\n")
    }
    #if DEBUG
    private static func pixels(_ pdf: UnsafeRawBufferPointer, range: Range<Int>, page: FoundationRedactionPage) throws {
        let decoded = try png(page.sanitizedPNG, width: page.pixelWidth, height: page.pixelHeight)
        guard decoded.count == range.count,
              Data(SHA256.hash(data: decoded)) == page.sanitizedPixelSHA256,
              Data(SHA256.hash(data: Data(pdf[range]))) == page.sanitizedPixelSHA256 else { throw refused() }
        // Hashes are claims too; require exact equality of ALL decoded RGB pixels.
        try decoded.withUnsafeBytes { (oracle: UnsafeRawBufferPointer) in
            for row in 0..<page.pixelHeight {
                try Task.checkCancellation()
                let start = row * page.pixelWidth * 3, end = start + page.pixelWidth * 3
                for i in start..<end where oracle[i] != pdf[range.lowerBound + i] { throw refused() }
            }
            for mask in page.masks {
                for y in mask.y..<(mask.y + mask.height) {
                    try Task.checkCancellation()
                    for x in mask.x..<(mask.x + mask.width) {
                        let i = (y * page.pixelWidth + x) * 3
                        guard oracle[i] == mask.fill.red, oracle[i + 1] == mask.fill.green,
                              oracle[i + 2] == mask.fill.blue else { throw refused() }
                    }
                }
            }
        }
    }

    /// Independently decode the bounded generated PNG subset: opaque RGB8,
    /// IHDR/one IDAT/IEND only, filter 0, zlib stored blocks <=16KiB. Validate
    /// lengths, CRCs, complement lengths, final bit, Adler32 and exact EOF.
    /// No arbitrary input-image/native decoder or general compression backend.
    private static func png(_ png: Data, width: Int, height: Int) throws -> Data {
        let stride = width * 3 + 1, filtered = stride * height
        let blocks = (filtered + 16_383) / 16_384
        guard png.count <= FoundationRedactionWire.maximumPNGBytes,
              png.count == filtered + blocks * 5 + 63 else { throw refused() }
        return try png.withUnsafeBytes { bytes in
            var c = Cursor(bytes: bytes)
            try c.take([137,80,78,71,13,10,26,10])
            let header = try c.chunk("IHDR", length: 13)
            var ihdr = Cursor(bytes: UnsafeRawBufferPointer(rebasing: bytes[header]))
            guard try ihdr.big32() == UInt32(width), try ihdr.big32() == UInt32(height) else { throw refused() }
            try ihdr.take([8,2,0,0,0])
            let idat = try c.chunk("IDAT", length: filtered + blocks * 5 + 6)
            try c.chunk("IEND", length: 0)
            guard c.position == bytes.count else { throw refused() }
            var z = Cursor(bytes: UnsafeRawBufferPointer(rebasing: bytes[idat]))
            try z.take([0x78,0x01])
            // Allocation follows full dimensions, aggregate PNG admission and CRCs.
            var rgb = Data(count: width * height * 3)
            var position = 0, a: UInt32 = 1, b: UInt32 = 0
            try rgb.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                while position < filtered {
                    try Task.checkCancellation()
                    let length = min(16_384, filtered - position)
                    try z.take([position + length == filtered ? 1 : 0])
                    let stored = try z.little16(), inverse = try z.little16()
                    guard stored == UInt16(length), inverse == ~stored else { throw refused() }
                    let block = try z.span(length)
                    for i in 0..<length {
                        let value = z.bytes[block.lowerBound + i], location = position + i
                        let column = location % stride
                        if column == 0 { guard value == 0 else { throw refused() } }
                        else { output[(location / stride) * (stride - 1) + column - 1] = value }
                        a = (a + UInt32(value)) % 65_521; b = (b + a) % 65_521
                    }
                    position += length
                }
            }
            guard try z.big32() == ((b << 16) | a), z.position == z.bytes.count else { throw refused() }
            return rgb
        }
    }
    #endif
    private static func refused() -> OperationError { OperationError(code: .verificationFailed) }

    /// Local borrowed bytes only. Subtraction guards precede every advance;
    /// fixed syntax and hard dimensions avoid token/depth/count allocations.
    private nonisolated struct Cursor {
        let bytes: UnsafeRawBufferPointer
        var position = 0
        mutating func span(_ count: Int) throws -> Range<Int> {
            guard count >= 0, count <= bytes.count - position else { throw refused() }
            let start = position; position += count
            return start..<position
        }
        mutating func take(_ text: String) throws { try take(Array(text.utf8)) }
        mutating func take(_ expected: [UInt8]) throws {
            try Task.checkCancellation()
            let range = try span(expected.count)
            for i in expected.indices where expected[i] != bytes[range.lowerBound + i] { throw refused() }
        }
        mutating func big32() throws -> UInt32 {
            let r = try span(4)
            return (UInt32(bytes[r.lowerBound]) << 24) | (UInt32(bytes[r.lowerBound + 1]) << 16)
                | (UInt32(bytes[r.lowerBound + 2]) << 8) | UInt32(bytes[r.lowerBound + 3])
        }
        mutating func little16() throws -> UInt16 {
            let r = try span(2)
            return UInt16(bytes[r.lowerBound]) | (UInt16(bytes[r.lowerBound + 1]) << 8)
        }
        @discardableResult mutating func chunk(_ name: String, length: Int) throws -> Range<Int> {
            guard try big32() == UInt32(length) else { throw refused() }
            let start = position
            try take(name)
            let payload = try span(length)
            var crc = UInt32.max
            for i in start..<position {
                if (i - start) % 16_384 == 0 { try Task.checkCancellation() }
                crc ^= UInt32(bytes[i])
                for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xedb88320) }
            }
            guard try big32() == (crc ^ UInt32.max) else { throw refused() }
            return payload
        }
    }
}
