import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Bounded read-only RFC 1950/1951 decoding for independent stream comparison.
/// No new library/framework, compression writer or PDF authoring capability.
/// Preset dictionaries, concatenated members and PDF predictors are excluded.
nonisolated enum T035Flate {
    static func decode(_ bytes: Data, limit: Int, safePoint: () throws -> Void = {}) throws -> Data {
        guard bytes.count >= 6, bytes.count <= WorkerTransportCodec.maximumStageBytes, limit >= 0,
              limit <= WorkerTransportCodec.maximumStageBytes else { throw T035Flate.failure() }
        let input = Array(bytes)
        guard input[0] & 15 == 8, input[0] >> 4 <= 7,
              (Int(input[0]) * 256 + Int(input[1])) % 31 == 0, input[1] & 32 == 0 else { throw T035Flate.failure() }
        var bits = Bits(bytes: input, position: 16, end: (input.count - 4) * 8)
        var output: [UInt8] = [], final = false, blocks = 0
        let window = 1 << (Int(input[0] >> 4) + 8)
        while !final {
            try safePoint(); blocks += 1
            guard blocks <= 20_000 else { throw OperationError(code: .resourceLimit) }
            final = try bits.read(1) == 1
            let blockType = try bits.read(2)
            switch blockType {
            case 0:
                bits.align()
                let count = try bits.read(16), complement = try bits.read(16)
                guard (count ^ complement) == 65535 else { throw T035Flate.failure() }
                guard count <= limit - output.count else { throw OperationError(code: .resourceLimit) }
                for _ in 0..<count { output.append(UInt8(try bits.read(8))) }
            case 1, 2:
                let literal: Huffman, distance: Huffman
                if blockType == 1 {
                    literal = try Huffman((0..<288).map { $0 < 144 ? 8 : $0 < 256 ? 9 : $0 < 280 ? 7 : 8 })
                    distance = try Huffman(Array(repeating: 5, count: 32))
                } else {
                    let trees = try dynamic(&bits); literal = trees.0; distance = trees.1
                }
                var symbols = 0
                while true {
                    if symbols % 4096 == 0 { try safePoint() }; symbols += 1
                    guard symbols <= WorkerTransportCodec.maximumStageBytes + 1 else { throw OperationError(code: .resourceLimit) }
                    let symbol = try literal.symbol(&bits)
                    if symbol == 256 { break }
                    if symbol < 256 {
                        guard output.count < limit else { throw OperationError(code: .resourceLimit) }; output.append(UInt8(symbol)); continue
                    }
                    guard (257...285).contains(symbol) else { throw T035Flate.failure() }
                    let length = lengths[symbol - 257] + (try bits.read(lengthExtras[symbol - 257]))
                    let ds = try distance.symbol(&bits)
                    guard ds < distances.count else { throw T035Flate.failure() }
                    let back = distances[ds] + (try bits.read(distanceExtras[ds]))
                    guard back > 0, back <= window, back <= output.count else { throw T035Flate.failure() }
                    guard length <= limit - output.count else { throw OperationError(code: .resourceLimit) }
                    for _ in 0..<length { output.append(output[output.count - back]) }
                }
            default: throw T035Flate.failure()
            }
        }
        bits.align(); guard bits.position == bits.end else { throw T035Flate.failure() }
        var low: UInt32 = 1, high: UInt32 = 0
        for (index, byte) in output.enumerated() {
            if index % 4096 == 0 { try safePoint() }
            low = (low + UInt32(byte)) % 65521; high = (high + low) % 65521
        }
        let expected = input.suffix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard ((high << 16) | low) == expected else { throw T035Flate.failure() }
        return Data(output)
    }

    private static let lengths = [3,4,5,6,7,8,9,10,11,13,15,17,19,23,27,31,35,43,51,59,67,83,99,115,131,163,195,227,258]
    private static let lengthExtras = [0,0,0,0,0,0,0,0,1,1,1,1,2,2,2,2,3,3,3,3,4,4,4,4,5,5,5,5,0]
    private static let distances = [1,2,3,4,5,7,9,13,17,25,33,49,65,97,129,193,257,385,513,769,1025,1537,2049,3073,4097,6145,8193,12289,16385,24577]
    private static let distanceExtras = [0,0,0,0,1,1,2,2,3,3,4,4,5,5,6,6,7,7,8,8,9,9,10,10,11,11,12,12,13,13]
    private static func dynamic(_ bits: inout Bits) throws -> (Huffman, Huffman) {
        let literalCount = try bits.read(5) + 257, distanceCount = try bits.read(5) + 1, codeCount = try bits.read(4) + 4
        guard literalCount <= 286, distanceCount <= 32 else { throw T035Flate.failure() }
        // RFC 1951 code-length alphabet order (nineteen entries).
        let codeOrder = [16,17,18,0,8,7,9,6,10,5,11,4,12,3,13,2,14,1,15]
        var codeLengths = Array(repeating: 0, count: 19)
        for i in 0..<codeCount { codeLengths[codeOrder[i]] = try bits.read(3) }
        let tree = try Huffman(codeLengths)
        let count = literalCount + distanceCount
        var lengths: [Int] = []
        while lengths.count < count {
            let value = try tree.symbol(&bits)
            if value <= 15 { lengths.append(value); continue }
            let repeated: Int, repetitions: Int
            switch value {
            case 16: guard let last = lengths.last else { throw T035Flate.failure() }; repeated = last; repetitions = try bits.read(2) + 3
            case 17: repeated = 0; repetitions = try bits.read(3) + 3
            case 18: repeated = 0; repetitions = try bits.read(7) + 11
            default: throw T035Flate.failure()
            }
            guard repetitions <= count - lengths.count else { throw T035Flate.failure() }
            lengths.append(contentsOf: repeatElement(repeated, count: repetitions))
        }
        guard lengths[256] > 0 else { throw T035Flate.failure() }
        return (try Huffman(Array(lengths.prefix(literalCount))), try Huffman(Array(lengths.suffix(distanceCount))))
    }
    private nonisolated struct Bits {
        let bytes: [UInt8]
        var position: Int
        let end: Int
        mutating func align() { position = (position + 7) & ~7 }
        mutating func read(_ n: Int) throws -> Int {
            guard n >= 0, n <= 16, n <= end - position else { throw T035Flate.failure() }
            var value = 0
            for i in 0..<n { value |= Int((bytes[position / 8] >> (position % 8)) & 1) << i; position += 1 }
            return value
        }
    }
    private nonisolated struct Huffman {
        let symbols: [Int: Int]
        let maximum: Int
        init(_ lengths: [Int]) throws {
            guard lengths.count <= 288, lengths.allSatisfy({ (0...15).contains($0) }) else { throw T035Flate.failure() }
            var counts = Array(repeating: 0, count: 16), next = Array(repeating: 0, count: 16)
            for length in lengths where length != 0 { counts[length] += 1 }
            var code = 0, space = 1
            for length in 1...15 {
                space = space * 2 - counts[length]; guard space >= 0 else { throw T035Flate.failure() }
                code = (code + counts[length - 1]) << 1; next[length] = code
            }
            var values: [Int: Int] = [:]
            for (symbol, length) in lengths.enumerated() where length != 0 {
                let key = (length << 16) | next[length]
                guard values.updateValue(symbol, forKey: key) == nil else { throw T035Flate.failure() }; next[length] += 1
            }
            symbols = values; maximum = lengths.max() ?? 0
        }
        func symbol(_ bits: inout Bits) throws -> Int {
            guard maximum > 0 else { throw T035Flate.failure() }
            var code = 0
            for length in 1...maximum {
                code = (code << 1) | (try bits.read(1))
                if let symbol = symbols[(length << 16) | code] { return symbol }
            }
            throw T035Flate.failure()
        }
    }
    private static func failure() -> OperationError { OperationError(code: .unsupportedContent) }
}
