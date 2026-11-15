import Foundation

/// Deterministic opaque RGB8 PNG: IHDR + one IDAT + IEND only. Filter zero,
/// RFC1950/RFC1951 stored blocks, no platform encoder metadata or color guessing.
/// T020 independently checks CRCs and decodes the resulting image via ImageIO.
nonisolated enum RedactionPrototypePNG {
    typealias Work = RedactionPrototypeWork

    static func byteCount(width: Int, height: Int) throws -> Int {
        let filtered = try Work.multiply(Work.add(Work.multiply(width, 3), 1), height)
        let blocks = try Work.add(filtered, 16_383) / 16_384
        return try Work.add(Work.add(filtered, Work.multiply(blocks, 5)), 63)
    }

    static func encode(_ rgb: [UInt8], width: Int, height: Int, limits: RuntimeRasterLimits,
                       safePoint: () throws -> Void) throws -> Data {
        let row = try Work.multiply(width, 3)
        let stride = try Work.add(row, 1)
        let filtered = try Work.multiply(stride, height)
        guard rgb.count == (try Work.multiply(row, height)) else { throw RedactionPrototypeError.invalidRequest }
        // Blocks <= 16KiB bound copy/checksum work and cancellation latency.
        let blocks = try Work.add(filtered, 16_383) / 16_384
        let compressedCount = try Work.add(try Work.add(filtered, Work.multiply(blocks, 5)), 6)
        let pngCount = try byteCount(width: width, height: height)
        guard pngCount <= limits.maximumPNGBytesPerPage else { throw RedactionPrototypeError.resourceLimit }
        try safePoint()
        var zlib: [UInt8] = []
        zlib.reserveCapacity(compressedCount)
        zlib.append(contentsOf: [0x78, 0x01])
        var position = 0, a: UInt32 = 1, b: UInt32 = 0
        while position < filtered {
            try safePoint()
            let length = min(16_384, filtered - position)
            let n = UInt16(length), inverse = ~n
            zlib.append(position + length == filtered ? 1 : 0)
            zlib.append(UInt8(truncatingIfNeeded: n)); zlib.append(UInt8(truncatingIfNeeded: n >> 8))
            zlib.append(UInt8(truncatingIfNeeded: inverse)); zlib.append(UInt8(truncatingIfNeeded: inverse >> 8))
            for i in position..<(position + length) {
                let column = i % stride
                let byte: UInt8 = column == 0 ? 0 : rgb[(i / stride) * row + column - 1]
                zlib.append(byte)
                a = (a + UInt32(byte)) % 65_521
                b = (b + a) % 65_521
            }
            position += length
        }
        zlib.append(contentsOf: bigEndian((b << 16) | a))
        var png = Data([137,80,78,71,13,10,26,10])
        png.reserveCapacity(pngCount)
        let header = bigEndian(UInt32(width)) + bigEndian(UInt32(height)) + [8,2,0,0,0]
        try chunk("IHDR", payload: header, into: &png, safePoint: safePoint)
        try chunk("IDAT", payload: zlib, into: &png, safePoint: safePoint)
        try chunk("IEND", payload: [], into: &png, safePoint: safePoint)
        guard png.count == pngCount else { throw RedactionPrototypeError.invalidPDF }
        try safePoint()
        return png
    }

    private static func chunk(_ type: String, payload: [UInt8], into output: inout Data,
                              safePoint: () throws -> Void) throws {
        output.append(contentsOf: bigEndian(UInt32(payload.count)))
        var crc = UInt32.max
        for byte in type.utf8 {
            output.append(byte)
            crc = update(crc, byte)
        }
        var offset = 0
        while offset < payload.count {
            try safePoint()
            let end = offset + min(16_384, payload.count - offset)
            output.append(contentsOf: payload[offset..<end])
            for byte in payload[offset..<end] { crc = update(crc, byte) }
            offset = end
        }
        output.append(contentsOf: bigEndian(crc ^ UInt32.max))
        try safePoint()
    }
    private static func update(_ state: UInt32, _ byte: UInt8) -> UInt32 {
        var result = state ^ UInt32(byte)
        for _ in 0..<8 { result = (result >> 1) ^ ((result & 1) == 1 ? 0xedb88320 : 0) }
        return result
    }
    private static func bigEndian(_ n: UInt32) -> [UInt8] {
        [UInt8(truncatingIfNeeded: n >> 24), UInt8(truncatingIfNeeded: n >> 16),
         UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]
    }
}