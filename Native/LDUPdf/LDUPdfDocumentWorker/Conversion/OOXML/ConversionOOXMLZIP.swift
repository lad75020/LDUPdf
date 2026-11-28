import Foundation
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif
import zlib

/// Independently accounts for classic headers and every input byte before
/// ZIPFoundation sees the archive. All offsets refer to the in-memory bytes.
nonisolated enum ConversionOOXMLZIP {
    private typealias Package = ConversionOOXMLPackage

    struct Record {
        let name: String
        let localSpan: Range<Int>
        let payload: Range<Int>
        let expanded: Int
        let crc: UInt32
        let deflated: Bool

        /// ZIPFoundation reports decoded CRC and length but does not expose
        /// consumed input length. Prove the exact raw DEFLATE span with libz.
        func validateDeflate(in bytes: Data, safePoint: () throws -> Void) throws {
            guard deflated else { return }
            let capacity = ConversionOOXMLPackage.chunkSize
            let output = UnsafeMutablePointer<UInt8>.allocate(capacity: capacity)
            defer { output.deallocate() }

            try bytes.withUnsafeBytes { buffer in
                guard let input = buffer.bindMemory(to: UInt8.self).baseAddress else {
                    throw OperationError(code: .unsupportedContent)
                }
                var stream = z_stream()
                guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                    throw OperationError(code: .unsupportedContent)
                }
                defer { _ = inflateEnd(&stream) }
                stream.next_in = UnsafeMutablePointer(mutating: input.advanced(by: payload.lowerBound))
                stream.avail_in = uInt(payload.count)

                while true {
                    try safePoint()
                    let beforeInput = stream.avail_in
                    let beforeOutput = stream.total_out
                    stream.next_out = output
                    stream.avail_out = uInt(capacity)
                    let status = inflate(&stream, Z_NO_FLUSH)
                    try ConversionOOXMLPackage.validateEntrySizes(compressed: payload.count, expanded: Int(stream.total_out))
                    guard stream.total_out <= uLong(expanded) else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    if status == Z_STREAM_END {
                        guard stream.avail_in == 0, stream.total_out == uLong(expanded) else {
                            throw OperationError(code: .unsupportedContent)
                        }
                        return
                    }
                    guard status == Z_OK, stream.avail_in < beforeInput || stream.total_out > beforeOutput else {
                        throw OperationError(code: .unsupportedContent)
                    }
                }
            }
        }
    }

    static func inventory(_ bytes: Data, safePoint: () throws -> Void) throws -> [Record] {
        guard bytes.count <= Package.maxArchiveBytes else { throw OperationError(code: .resourceLimit) }
        return try bytes.withUnsafeBytes { buffer in
            let end = buffer.count - 22
            guard end >= 0, buffer.u32(end) == 0x06054B50,
                  buffer.u32(end + 4) == 0, buffer.u16(end + 20) == 0 else {
                throw OperationError(code: .unsupportedContent)
            }
            let count = buffer.u16(end + 10)
            guard count != 0, count != 0xFFFF, count == buffer.u16(end + 8) else {
                throw OperationError(code: .unsupportedContent)
            }
            guard count <= Package.maxEntries else { throw OperationError(code: .resourceLimit) }
            let directory = Int(buffer.u32(end + 16))
            guard directory <= end, Int(buffer.u32(end + 12)) == end - directory else {
                throw OperationError(code: .unsupportedContent)
            }

            var records: [Record] = []
            var cursor = directory
            var total = 0
            for _ in 0..<count {
                try safePoint()
                let record = try centralRecord(buffer, cursor: &cursor, directory: directory, end: end)
                guard record.expanded <= Package.maxExpandedBytes - total else {
                    throw OperationError(code: .resourceLimit)
                }
                total += record.expanded
                records.append(record)
            }
            guard cursor == end else { throw OperationError(code: .unsupportedContent) }
            try Package.validatePartNames(records.map(\.name))

            var nextOffset = 0
            for record in records.sorted(by: { $0.localSpan.lowerBound < $1.localSpan.lowerBound }) {
                guard record.localSpan.lowerBound == nextOffset else { throw OperationError(code: .unsupportedContent) }
                nextOffset = record.localSpan.upperBound
            }
            guard nextOffset == directory else { throw OperationError(code: .unsupportedContent) }
            return records
        }
    }

    private static func centralRecord(_ bytes: UnsafeRawBufferPointer, cursor: inout Int,
                                      directory: Int, end: Int) throws -> Record {
        let header = cursor
        guard end - header >= 46, bytes.u32(header) == 0x02014B50 else {
            throw OperationError(code: .unsupportedContent)
        }
        let length = bytes.u16(header + 28)
        let nameStart = header + 46
        guard length > 0, length <= 240, length <= end - nameStart,
              bytes.u16(header + 30) == 0, bytes.u16(header + 32) == 0, bytes.u16(header + 34) == 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        cursor = nameStart + length
        let nameBytes = bytes[nameStart..<cursor]
        guard let name = String(bytes: nameBytes, encoding: .ascii) else {
            throw OperationError(code: .unsupportedContent)
        }
        let method = bytes.u16(header + 10)
        let flags = bytes.u16(header + 8)
        let version = bytes.u16(header + 6)
        let attributes = bytes.u32(header + 38)
        let host = bytes.u16(header + 4) >> 8
        let fileType = (attributes >> 16) & 0xF000
        let dosAttributes = attributes & 0xFFFF
        let allowedFlags = method == 8 ? 0x080E : 0x0808
        guard (method == 0 || method == 8), (10...20).contains(version),
              flags & ~allowedFlags == 0,
              [0, 3, 19].contains(host), fileType == 0 || (host != 0 && fileType == 0x8000),
              dosAttributes & ~UInt32(0x27) == 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        let compressed = Int(bytes.u32(header + 20))
        let expanded = Int(bytes.u32(header + 24))
        guard compressed != Int(UInt32.max), expanded != Int(UInt32.max),
              (method == 0 ? compressed == expanded : compressed > 0) else {
            throw OperationError(code: .unsupportedContent)
        }
        try Package.validateEntrySizes(compressed: compressed, expanded: expanded)
        let local = Int(bytes.u32(header + 42))
        guard directory - local >= 30 + length, bytes.u32(local) == 0x04034B50,
              bytes.u16(local + 4) == version, bytes.u16(local + 6) == flags,
              bytes.u16(local + 8) == method, bytes.u32(local + 10) == bytes.u32(header + 12),
              bytes.u16(local + 26) == length, bytes.u16(local + 28) == 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        let start = local + 30 + length
        guard bytes[(local + 30)..<start].elementsEqual(nameBytes), compressed <= directory - start else {
            throw OperationError(code: .unsupportedContent)
        }
        let payload = start..<(start + compressed)
        let crc = bytes.u32(header + 16)
        let endOfRecord: Int
        if flags & 0x0008 != 0 {
            guard bytes.u32(local + 14) == 0, bytes.u32(local + 18) == 0, bytes.u32(local + 22) == 0 else {
                throw OperationError(code: .unsupportedContent)
            }
            endOfRecord = try descriptorEnd(bytes, start: payload.upperBound, limit: directory,
                                            crc: crc, compressed: compressed, expanded: expanded)
        } else {
            guard bytes.u32(local + 14) == crc, bytes.u32(local + 18) == UInt32(compressed),
                  bytes.u32(local + 22) == UInt32(expanded) else {
                throw OperationError(code: .unsupportedContent)
            }
            endOfRecord = payload.upperBound
        }
        return Record(name: name, localSpan: local..<endOfRecord, payload: payload,
                      expanded: expanded, crc: crc, deflated: method == 8)
    }

    private static func descriptorEnd(_ bytes: UnsafeRawBufferPointer, start: Int, limit: Int,
                                      crc: UInt32, compressed: Int, expanded: Int) throws -> Int {
        guard limit - start >= 12 else { throw OperationError(code: .unsupportedContent) }
        let fields = bytes.u32(start) == 0x08074B50 ? start + 4 : start
        guard limit - fields >= 12, bytes.u32(fields) == crc,
              bytes.u32(fields + 4) == UInt32(compressed), bytes.u32(fields + 8) == UInt32(expanded) else {
            throw OperationError(code: .unsupportedContent)
        }
        return fields + 12
    }
}

private extension UnsafeRawBufferPointer {
    nonisolated func u16(_ offset: Int) -> Int {
        Int(self[offset]) | Int(self[offset + 1]) << 8
    }

    nonisolated func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }
}
