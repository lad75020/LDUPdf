import Foundation

/// Shared pure byte helper so app tests can exercise the worker implementation
/// without importing the executable worker or duplicating its verifier.
/// Operation-local, read-only classic-xref profile. No SDK/producer parser,
/// paths, cached proofs, decimal conversion or repair. Only the catalog and
/// reachable outline dictionaries are resolved; arbitrary values are lexed in
/// full so strings, comments, streams elsewhere and nested /C cannot confer authority.
nonisolated enum ReaderOutlineColorTokens {
    private nonisolated struct Ref: Hashable, Sendable { let object: Int; let generation: Int }
    private nonisolated indirect enum Value: Sendable {
        case number(Data), name(String), array([Value]), dictionary([String: Value])
        case reference(Ref), other
    }
    private nonisolated struct Entry: Sendable { let offset: Int; let generation: Int; let live: Bool }
    private nonisolated struct Node: Sendable {
        let parent: Int?, count: Int?, color: [Data]?
    }

    /// Called afresh with the SAME immutable buffers as the CG inventories.
    /// Ordinals have authority only after the complete independent preorder,
    /// parent and disclosure-count vectors agree with the native tree.
    static func read(_ bytes: Data, parents: [Int?], counts: [Int?],
                     safePoint: () throws -> Void) throws -> [[Data]?] {
        guard bytes.count <= min(WorkerTransportCodec.maximumStageBytes, 64 * 1_024 * 1_024) else { throw limit() }
        try safePoint()
        return try withoutActuallyEscaping(safePoint) { checkpoint in
            // Parser and its callback stay inside this synchronous invocation.
            var parser = Parser(bytes: Array(bytes), safePoint: checkpoint)
            let nodes = try parser.read()
            guard nodes.map(\.parent) == parents, nodes.map(\.count) == counts else { throw refusal() }
            return nodes.map(\.color)
        }
    }
    private static func refusal() -> OperationError { OperationError(code: .unsupportedContent) }
    private static func limit() -> OperationError { OperationError(code: .resourceLimit) }

    private nonisolated struct Parser {
        let bytes: [UInt8]
        let safePoint: () throws -> Void
        var position = 0, work = 0, values = 0
        var entries: [Int: Entry] = [:]
        var boundaries: [Int: Int] = [:]
        var xref = 0
        var seen = Set<Ref>()
        var nodes: [Node] = []

        mutating func tick() throws {
            work += 1
            guard work <= 8_000_000 else { throw ReaderOutlineColorTokens.limit() }
            if work % 1_024 == 0 { try safePoint() }
        }
        func white(_ c: UInt8) -> Bool { [0, 9, 10, 12, 13, 32].contains(c) }
        func delimiter(_ c: UInt8) -> Bool { white(c) || [40, 41, 60, 62, 91, 93, 123, 125, 47, 37].contains(c) }
        mutating func skip() throws {
            while position < bytes.count {
                try tick()
                if white(bytes[position]) { position += 1 }
                else if bytes[position] == 37 {
                    while position < bytes.count && bytes[position] != 10 && bytes[position] != 13 {
                        try tick(); position += 1
                    }
                } else { break }
            }
        }
        mutating func word() throws -> Data {
            try skip()
            let start = position
            while position < bytes.count && !delimiter(bytes[position]) {
                try tick(); position += 1
                guard position - start <= 16_384 else { throw ReaderOutlineColorTokens.limit() }
            }
            guard position > start else { throw ReaderOutlineColorTokens.refusal() }
            return Data(bytes[start..<position])
        }
        mutating func expect(_ text: String) throws {
            guard try word() == Data(text.utf8) else { throw ReaderOutlineColorTokens.refusal() }
        }
        func unsigned(_ token: Data) throws -> Int {
            guard !token.isEmpty else { throw ReaderOutlineColorTokens.refusal() }
            var n = 0
            for c in token {
                guard c >= 48, c <= 57, n <= (Int.max - Int(c - 48)) / 10 else { throw ReaderOutlineColorTokens.refusal() }
                n = n * 10 + Int(c - 48)
            }
            return n
        }
        mutating func integer() throws -> Int { try unsigned(word()) }
        func numeric(_ token: Data) -> Bool {
            var digits = 0, dots = 0
            for (i, c) in token.enumerated() {
                if i == 0 && (c == 43 || c == 45) { continue }
                if c == 46 { dots += 1; if dots > 1 { return false } }
                else if c >= 48 && c <= 57 { digits += 1 }
                else { return false }
            }
            return digits > 0
        }
        func hex(_ c: UInt8) throws -> UInt8 {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: throw ReaderOutlineColorTokens.refusal()
            }
        }
        mutating func name() throws -> String {
            guard position < bytes.count, bytes[position] == 47 else { throw ReaderOutlineColorTokens.refusal() }
            position += 1
            var decoded: [UInt8] = []
            while position < bytes.count && !delimiter(bytes[position]) {
                try tick()
                var c = bytes[position]; position += 1
                if c == 35 {
                    guard position + 1 < bytes.count else { throw ReaderOutlineColorTokens.refusal() }
                    c = try hex(bytes[position]) * 16 + hex(bytes[position + 1]); position += 2
                }
                guard c != 0 else { throw ReaderOutlineColorTokens.refusal() }
                decoded.append(c)
                guard decoded.count <= 16_384 else { throw ReaderOutlineColorTokens.limit() }
            }
            // One scalar per byte: lossless even for private non-UTF8 names.
            return String(String.UnicodeScalarView(decoded.map { UnicodeScalar(Int($0))! }))
        }
        mutating func value(depth: Int = 0) throws -> Value {
            try skip(); try tick(); values += 1
            guard depth <= 64, values <= 100_000 else { throw ReaderOutlineColorTokens.limit() }
            guard position < bytes.count else { throw ReaderOutlineColorTokens.refusal() }
            let start = position, c = bytes[position]
            switch c {
            case 47: return .name(try name())
            case 40:
                position += 1; var nesting = 1
                while position < bytes.count && nesting > 0 {
                    try tick()
                    let b = bytes[position]; position += 1
                    if b == 92 {
                        guard position < bytes.count else { throw ReaderOutlineColorTokens.refusal() }
                        // Escaped delimiter, octal digit or CR/LF continuation.
                        // Consuming one byte suffices for delimiter ownership.
                        position += 1
                    } else if b == 40 { nesting += 1 } else if b == 41 { nesting -= 1 }
                    guard nesting <= 64, position - start <= 16_384 else { throw ReaderOutlineColorTokens.limit() }
                }
                guard nesting == 0 else { throw ReaderOutlineColorTokens.refusal() }
                return .other
            case 60:
                position += 1
                if position < bytes.count && bytes[position] == 60 {
                    position += 1; var dictionary: [String: Value] = [:]
                    while true {
                        try skip()
                        guard position < bytes.count else { throw ReaderOutlineColorTokens.refusal() }
                        if bytes[position] == 62 {
                            guard position + 1 < bytes.count, bytes[position + 1] == 62 else { throw ReaderOutlineColorTokens.refusal() }
                            position += 2; return .dictionary(dictionary)
                        }
                        let key = try name()
                        guard dictionary[key] == nil else { throw ReaderOutlineColorTokens.refusal() }
                        dictionary[key] = try value(depth: depth + 1)
                        guard dictionary.count <= 10_000 else { throw ReaderOutlineColorTokens.limit() }
                    }
                }
                while position < bytes.count && bytes[position] != 62 {
                    try tick()
                    if !white(bytes[position]) { _ = try hex(bytes[position]) }
                    position += 1
                    guard position - start <= 16_384 else { throw ReaderOutlineColorTokens.limit() }
                }
                guard position < bytes.count else { throw ReaderOutlineColorTokens.refusal() }
                position += 1; return .other
            case 91:
                position += 1; var array: [Value] = []
                while true {
                    try skip()
                    guard position < bytes.count else { throw ReaderOutlineColorTokens.refusal() }
                    if bytes[position] == 93 { position += 1; return .array(array) }
                    guard array.count < 10_000 else { throw ReaderOutlineColorTokens.limit() }
                    array.append(try value(depth: depth + 1))
                }
            default:
                let token = try word()
                if numeric(token) {
                    // Look ahead for the full integer integer R grammar. Restore
                    // the cursor, but never restore the total-work accounting.
                    let end = position
                    if token.allSatisfy({ $0 >= 48 && $0 <= 57 }) {
                        try skip()
                        if position < bytes.count, bytes[position] >= 48, bytes[position] <= 57 {
                            let second = try word()
                            if second.allSatisfy({ $0 >= 48 && $0 <= 57 }) {
                                try skip()
                                if position < bytes.count, bytes[position] == 82,
                                   position + 1 == bytes.count || delimiter(bytes[position + 1]) {
                                    position += 1
                                    return .reference(Ref(object: try unsigned(token), generation: try unsigned(second)))
                                }
                            }
                        }
                    }
                    position = end; return .number(token)
                }
                guard [Data("true".utf8), Data("false".utf8), Data("null".utf8)].contains(token) else { throw ReaderOutlineColorTokens.refusal() }
                return .other
            }
        }
        func dictionary(_ value: Value) throws -> [String: Value] {
            guard case .dictionary(let dictionary) = value else { throw ReaderOutlineColorTokens.refusal() }
            return dictionary
        }
        func ref(_ dictionary: [String: Value], _ key: String) throws -> Ref? {
            guard let value = dictionary[key] else { return nil }
            guard case .reference(let reference) = value else { throw ReaderOutlineColorTokens.refusal() }
            return reference
        }
        func count(_ dictionary: [String: Value]) throws -> Int? {
            guard let value = dictionary["Count"] else { return nil }
            guard case .number(let bytes) = value, let text = String(data: bytes, encoding: .ascii),
                  !text.contains("."), let number = Int(text), number >= -1_024, number <= 1_024 else { throw ReaderOutlineColorTokens.refusal() }
            return number
        }
        mutating func object(_ reference: Ref) throws -> [String: Value] {
            try safePoint()
            guard let entry = entries[reference.object], entry.live, entry.generation == reference.generation,
                  let boundary = boundaries[entry.offset] else { throw ReaderOutlineColorTokens.refusal() }
            position = entry.offset
            // No whitespace/repair at an xref offset: it must name the header.
            guard position < bytes.count, bytes[position] >= 48, bytes[position] <= 57,
                  try integer() == reference.object, try integer() == reference.generation else { throw ReaderOutlineColorTokens.refusal() }
            try expect("obj")
            let result = try dictionary(value())
            try expect("endobj") // stream-valued dictionaries deliberately refuse.
            guard position <= boundary else { throw ReaderOutlineColorTokens.refusal() }
            if case .name(let type) = result["Type"], ["ObjStm", "XRef"].contains(type) { throw ReaderOutlineColorTokens.refusal() }
            return result
        }
        mutating func read() throws -> [Node] {
            try safePoint()
            guard bytes.starts(with: Array("%PDF-".utf8)) else { throw ReaderOutlineColorTokens.refusal() }
            // Locate the terminal marker backwards, not a PDF-wide text search.
            var end = bytes.count
            while end > 0 && white(bytes[end - 1]) { end -= 1; try tick() }
            let eof = Array("%%EOF".utf8)
            guard end >= eof.count, Array(bytes[(end - eof.count)..<end]) == eof else { throw ReaderOutlineColorTokens.refusal() }
            end -= eof.count
            guard end > 0, white(bytes[end - 1]) else { throw ReaderOutlineColorTokens.refusal() }
            while end > 0 && white(bytes[end - 1]) { end -= 1; try tick() }
            let numberEnd = end
            while end > 0 && bytes[end - 1] >= 48 && bytes[end - 1] <= 57 { end -= 1; try tick() }
            xref = try unsigned(Data(bytes[end..<numberEnd]))
            guard end > 0, white(bytes[end - 1]) else { throw ReaderOutlineColorTokens.refusal() }
            while end > 0 && white(bytes[end - 1]) { end -= 1; try tick() }
            let marker = Array("startxref".utf8)
            guard end >= marker.count, Array(bytes[(end - marker.count)..<end]) == marker else { throw ReaderOutlineColorTokens.refusal() }
            let terminalStart = end - marker.count
            guard terminalStart > 0, white(bytes[terminalStart - 1]), xref > 0, xref < terminalStart else { throw ReaderOutlineColorTokens.refusal() }
            position = xref
            guard bytes[position] == 120 else { throw ReaderOutlineColorTokens.refusal() }
            try expect("xref")
            while true {
                try skip()
                guard position < terminalStart else { throw ReaderOutlineColorTokens.refusal() }
                if bytes[position] == 116 { try expect("trailer"); break }
                let first = try integer(), size = try integer()
                guard size > 0, first <= 100_000, size <= 100_000 - first,
                      entries.count <= 100_000 - size else { throw ReaderOutlineColorTokens.limit() }
                // Classic records occupy exactly 20 bytes. A permissive token
                // reader here could disagree with CG about record boundaries.
                while position < bytes.count && [0, 9, 12, 32].contains(bytes[position]) { position += 1; try tick() }
                guard position < bytes.count, bytes[position] == 10 || bytes[position] == 13 else { throw ReaderOutlineColorTokens.refusal() }
                let newline = bytes[position]; position += 1
                if newline == 13 && position < bytes.count && bytes[position] == 10 { position += 1 }
                for id in first..<(first + size) {
                    try tick()
                    guard position + 20 <= bytes.count else { throw ReaderOutlineColorTokens.refusal() }
                    let record = bytes[position..<(position + 20)]
                    let start = position
                    guard bytes[start + 10] == 32, bytes[start + 16] == 32,
                          [110, 102].contains(bytes[start + 17]),
                          (bytes[start + 18] == 32 && [10, 13].contains(bytes[start + 19])) ||
                          (bytes[start + 18] == 13 && bytes[start + 19] == 10) else { throw ReaderOutlineColorTokens.refusal() }
                    let offset = try unsigned(Data(record.prefix(10)))
                    let generation = try unsigned(Data(bytes[(start + 11)..<(start + 16)]))
                    let live = bytes[start + 17] == 110
                    position += 20
                    guard entries[id] == nil, generation <= 65_535 else { throw ReaderOutlineColorTokens.refusal() }
                    guard !live || (id > 0 && offset > 0 && offset < xref) else { throw ReaderOutlineColorTokens.refusal() }
                    entries[id] = Entry(offset: offset, generation: generation, live: live)
                }
            }
            let trailer = try dictionary(value())
            try skip()
            guard position == terminalStart, trailer["Prev"] == nil, trailer["XRefStm"] == nil,
                  trailer["Encrypt"] == nil, case .number(let size) = trailer["Size"],
                  try unsigned(size) == entries.count, entries[0]?.live == false,
                  entries.keys.allSatisfy({ $0 < entries.count }) else { throw ReaderOutlineColorTokens.refusal() }
            let offsets = entries.values.filter(\.live).map(\.offset).sorted()
            guard Set(offsets).count == offsets.count else { throw ReaderOutlineColorTokens.refusal() }
            for (index, offset) in offsets.enumerated() { boundaries[offset] = index + 1 < offsets.count ? offsets[index + 1] : xref }
            guard let rootRef = try ref(trailer, "Root") else { throw ReaderOutlineColorTokens.refusal() }
            let catalog = try object(rootRef)
            guard case .name("Catalog") = catalog["Type"] else { throw ReaderOutlineColorTokens.refusal() }
            guard let outlineRef = try ref(catalog, "Outlines") else { return [] }
            guard outlineRef != rootRef else { throw ReaderOutlineColorTokens.refusal() }
            seen = [rootRef, outlineRef]
            let root = try object(outlineRef)
            guard root["Parent"] == nil, root["Prev"] == nil, root["Next"] == nil else { throw ReaderOutlineColorTokens.refusal() }
            let visible = try children(root, owner: outlineRef, parent: nil, depth: 0)
            let rootCount = try count(root)
            guard (visible == 0 && (rootCount == nil || rootCount == 0)) || rootCount == visible else { throw ReaderOutlineColorTokens.refusal() }
            return nodes
        }
        mutating func children(_ dictionary: [String: Value], owner: Ref, parent: Int?, depth: Int) throws -> Int {
            var next = try ref(dictionary, "First"), previous: Ref?, visible = 0
            while let current = next {
                try safePoint()
                guard depth <= 32, nodes.count < 1_024 else { throw ReaderOutlineColorTokens.limit() }
                guard seen.insert(current).inserted else { throw ReaderOutlineColorTokens.refusal() }
                let item = try object(current)
                guard try ref(item, "Parent") == owner, try ref(item, "Prev") == previous else { throw ReaderOutlineColorTokens.refusal() }
                let color: [Data]?
                if let value = item["C"] {
                    guard case .array(let array) = value, array.count == 3 else { throw ReaderOutlineColorTokens.refusal() }
                    color = try array.map {
                        guard case .number(let token) = $0 else { throw ReaderOutlineColorTokens.refusal() }
                        return token
                    }
                } else { color = nil }
                let index = nodes.count, disclosure = try count(item)
                nodes.append(Node(parent: parent, count: disclosure, color: color))
                let descendants = try children(item, owner: current, parent: index, depth: depth + 1)
                if descendants == 0 {
                    guard disclosure == nil || disclosure == 0 else { throw ReaderOutlineColorTokens.refusal() }
                } else {
                    guard let disclosure, disclosure != 0, abs(disclosure) == descendants else { throw ReaderOutlineColorTokens.refusal() }
                }
                visible += 1 + ((disclosure ?? 0) > 0 ? descendants : 0)
                previous = current; next = try ref(item, "Next")
            }
            guard try ref(dictionary, "Last") == previous else { throw ReaderOutlineColorTokens.refusal() }
            return visible
        }
    }
}
