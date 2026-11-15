import Foundation

/// Strict, read-only admission for the prototype's classic-xref source subset.
/// Never asks a framework to reconstruct xrefs or find a replacement stream end.
/// Xref/object streams and indirect stream lengths are unqualified and refuse.
nonisolated struct RedactionPrototypeInput {
    private indirect enum Value {
        case dictionary([String: Value]), array([Value]), integer(Int), reference(Int, Int), name(String), real(Double), other
        func entry(_ key: String) -> Value? {
            guard case .dictionary(let d) = self else { return nil }
            return d[key]
        }
        var integer: Int? { if case .integer(let n) = self { return n }; return nil }
    }
    private let bytes: UnsafeRawBufferPointer
    private var cursor = 0
    private var budget = 0
    private var nodes = 0
    private var objects: [Int: (generation: Int, offset: Int)] = [:]
    private var values: [Int: Value] = [:]
    private var updated = Set<Int>()
    private var references: [(id: Int, generation: Int)] = []
    private var previousXref: Int?
    private var revisions = 0
    private var rootID = 0
    private typealias Failure = RedactionPrototypeError

    static func admit(_ source: Data, request: RedactionPrototypeRequest, safePoint: () throws -> Void) throws -> [RedactionPrototypePageGeometry] {
        try source.withUnsafeBytes { bytes in
            var reader = Self(bytes: bytes)
            try reader.read(safePoint: safePoint)
            return try reader.pageTree(request: request, safePoint: safePoint)
        }
    }

    private mutating func read(safePoint: () throws -> Void) throws {
        guard matches("%PDF-1."), bytes.count >= 9,
              bytes[7] >= 48, bytes[7] <= 55 else { throw Failure.invalidPDF }
        while cursor < bytes.count, bytes[cursor] != 10, bytes[cursor] != 13 {
            try advance(1, safePoint)
        }
        while true {
            try whitespace(safePoint)
            guard cursor < bytes.count else { throw Failure.invalidPDF }
            if matches("xref") {
                try xref(safePoint)
                if cursor == bytes.count { return }
                continue
            }
            guard objects.count < 4_096 else { throw Failure.resourceLimit }
            let offset = cursor
            let id = try unsigned(safePoint), generation = try unsigned(safePoint)
            guard id > 0, id <= 4_096, generation <= 65_535 else { throw Failure.unsupportedSource }
            guard updated.insert(id).inserted else { throw Failure.invalidPDF }
            if let existing = objects[id] {
                guard existing.generation == generation else { throw Failure.unsupportedSource }
            }
            try takeWord("obj", safePoint)
            let v = try value(depth: 0, safePoint)
            try refuseSignature(v, depth: 0, safePoint: safePoint)
            if case .name("ObjStm")? = v.entry("Type") { throw Failure.unsupportedSource }
            if case .name("XRef")? = v.entry("Type") { throw Failure.unsupportedSource }
            if v.entry("Encrypt") != nil { throw Failure.unsupportedSource }
            try whitespace(safePoint)
            if matches("stream") {
                // This bounded prototype qualifies only unfiltered source streams.
                // A void native draw cannot distinguish decoder failure from an
                // intentionally blank page; never certify that failure as pixels.
                guard v.entry("Filter") == nil, v.entry("DecodeParms") == nil,
                      v.entry("F") == nil, v.entry("FFilter") == nil,
                      v.entry("FDecodeParms") == nil else { throw Failure.unsupportedSource }
                guard let length = v.entry("Length")?.integer, length >= 0 else { throw Failure.unsupportedSource }
                try take("stream", safePoint)
                if matches("\r") { try advance(1, safePoint) }
                try take("\n", safePoint)
                guard length <= bytes.count - cursor else { throw Failure.invalidPDF }
                // Inline images have a separate decoder dictionary inside these
                // bytes. They are unqualified even when the outer stream is raw.
                // Conservatively exclude the BI byte marker (including binary,
                // string/comment occurrences) and split-token stream endpoints;
                // this is an explicit subset refusal, not a general content parser.
                if length > 0, bytes[cursor] == 73 || bytes[cursor + length - 1] == 66 {
                    throw Failure.unsupportedSource
                }
                for offset in 0..<max(0, length - 1) {
                    if offset % 16_384 == 0 { try safePoint() }
                    if bytes[cursor + offset] == 66, bytes[cursor + offset + 1] == 73 {
                        throw Failure.unsupportedSource
                    }
                }
                try advance(length, safePoint)
                if matches("\r") { try advance(1, safePoint) }
                if matches("\n") { try advance(1, safePoint) }
                try takeWord("endstream", safePoint)
                try whitespace(safePoint)
            }
            try takeWord("endobj", safePoint)
            objects[id] = (generation, offset)
            values[id] = v
        }
    }

    private mutating func xref(_ safePoint: () throws -> Void) throws {
        revisions += 1
        guard revisions <= 16 else { throw Failure.resourceLimit }
        let start = cursor
        try takeWord("xref", safePoint)
        var seen = Set<Int>()
        var live = Set<Int>()
        while true {
            try whitespace(safePoint)
            if matches("trailer") { break }
            let first = try unsigned(safePoint), count = try unsigned(safePoint)
            guard first <= 4_096, count > 0, count <= 4_097 - first else { throw Failure.resourceLimit }
            for id in first..<(first + count) {
                try safePoint()
                guard seen.insert(id).inserted else { throw Failure.invalidPDF }
                let offset = try unsigned(safePoint), generation = try unsigned(safePoint)
                let state = try word(safePoint)
                guard state == "n" || state == "f" else { throw Failure.invalidPDF }
                if state == "n" {
                    guard let object = objects[id], object.offset == offset,
                          object.generation == generation else { throw Failure.invalidPDF }
                    live.insert(id)
                } else if id == 0 {
                    guard offset == 0, generation == 65_535 else { throw Failure.invalidPDF }
                } else {
                    // Deleted-object revisions are outside this bounded source profile.
                    throw Failure.unsupportedSource
                }
            }
        }
        try takeWord("trailer", safePoint)
        let trailer = try value(depth: 0, safePoint)
        guard let size = trailer.entry("Size")?.integer, size > 0, size <= 4_097,
              case .reference(let root, let generation)? = trailer.entry("Root"),
              let object = objects[root], object.generation == generation,
              objects.keys.allSatisfy({ $0 < size }) else { throw Failure.invalidPDF }
        for reference in references {
            try safePoint()
            guard let target = objects[reference.id], target.generation == reference.generation else { throw Failure.invalidPDF }
        }
        rootID = root
        if trailer.entry("Encrypt") != nil { throw Failure.unsupportedSource }
        if trailer.entry("XRefStm") != nil { throw Failure.unsupportedSource }
        if let previousXref {
            guard trailer.entry("Prev")?.integer == previousXref else { throw Failure.invalidPDF }
        } else {
            guard trailer.entry("Prev") == nil else { throw Failure.invalidPDF }
        }
        if previousXref == nil {
            guard live.count == objects.count else { throw Failure.invalidPDF }
        } else {
            for (id, object) in objects where object.offset > (previousXref ?? 0) {
                guard live.contains(id) else { throw Failure.invalidPDF }
            }
        }
        try takeWord("startxref", safePoint)
        guard try unsigned(safePoint) == start else { throw Failure.invalidPDF }
        // Whitespace only here: %%EOF is a marker, not a discarded comment.
        while cursor < bytes.count, isSpace(bytes[cursor]) { try advance(1, safePoint) }
        try take("%%EOF", safePoint)
        while cursor < bytes.count, isSpace(bytes[cursor]) { try advance(1, safePoint) }
        previousXref = start
        updated.removeAll(keepingCapacity: true)
        references.removeAll(keepingCapacity: true)
        try safePoint()
    }

    /// Conservatively refuse signature dictionaries anywhere in the admitted
    /// graph, including hidden orphan widgets. No credentials or certificate
    /// invalidation consent can make this prototype handle protected sources.
    private func refuseSignature(_ value: Value, depth: Int, safePoint: () throws -> Void) throws {
        try safePoint()
        guard depth <= 32 else { throw Failure.resourceLimit }
        switch value {
        case .dictionary(let d):
            if d["ByteRange"] != nil { throw Failure.unsupportedSource }
            if case .name("Sig")? = d["Type"] { throw Failure.unsupportedSource }
            if case .name("Sig")? = d["FT"] { throw Failure.unsupportedSource }
            for child in d.values { try refuseSignature(child, depth: depth + 1, safePoint: safePoint) }
        case .array(let a):
            for child in a { try refuseSignature(child, depth: depth + 1, safePoint: safePoint) }
        default: break
        }
    }

    /// Validate declared page counts, order, ownership and cycles BEFORE asking
    /// CoreGraphics to walk a page tree. Direct/ambiguous tree nodes refuse.
    private func pageTree(request: RedactionPrototypeRequest,
                          safePoint: () throws -> Void) throws -> [RedactionPrototypePageGeometry] {
        guard let root = values[rootID], case .name("Catalog")? = root.entry("Type"),
              case .reference(let pages, _)? = root.entry("Pages"),
              let tree = values[pages], case .name("Pages")? = tree.entry("Type") else { throw Failure.invalidPDF }
        var visited = Set<Int>(), order: [Int] = []
        let maximumPages = min(request.limits.maximumPages, request.limits.verification.maximumPages)
        let count = try walk(pages, parent: nil, depth: 0, maximumPages: maximumPages,
                             visited: &visited, order: &order, safePoint: safePoint)
        guard count > 0 else { throw Failure.invalidPDF }
        guard count == request.pageIDs.count else { throw Failure.invalidRequest }
        return try order.enumerated().map { index, id in
            try geometry(id, pageID: request.pageIDs[index], limits: request.limits, safePoint: safePoint)
        }
    }

    private func walk(_ id: Int, parent: Int?, depth: Int, maximumPages: Int,
                      visited: inout Set<Int>, order: inout [Int], safePoint: () throws -> Void) throws -> Int {
        try safePoint()
        guard depth <= 16, visited.count < 256 else { throw Failure.resourceLimit }
        guard visited.insert(id).inserted, let node = values[id] else { throw Failure.invalidPDF }
        if let parent {
            guard case .reference(let actual, _)? = node.entry("Parent"), actual == parent else { throw Failure.invalidPDF }
        } else if node.entry("Parent") != nil { throw Failure.invalidPDF }
        switch node.entry("Type") {
        case .name("Page")?:
            guard node.entry("Kids") == nil, node.entry("Count") == nil else { throw Failure.invalidPDF }
            order.append(id)
            return 1
        case .name("Pages")?:
            guard let declared = node.entry("Count")?.integer, declared > 0,
                  case .array(let kids)? = node.entry("Kids"), !kids.isEmpty else { throw Failure.invalidPDF }
            guard declared <= maximumPages, kids.count <= maximumPages else { throw Failure.resourceLimit }
            var count = 0
            for child in kids {
                guard case .reference(let childID, _) = child else { throw Failure.unsupportedSource }
                count = try RedactionPrototypeWork.add(count, walk(childID, parent: id, depth: depth + 1,
                    maximumPages: maximumPages, visited: &visited, order: &order, safePoint: safePoint))
                guard count <= maximumPages else { throw Failure.resourceLimit }
            }
            guard declared == count else { throw Failure.invalidPDF }
            return count
        default: throw Failure.invalidPDF
        }
    }

    /// Raw byte-model geometry admission precedes CoreGraphics creation. Native
    /// clipped/repaired effective boxes can only confirm these admitted values.
    private func geometry(_ id: Int, pageID: UUID, limits: RedactionPrototypeLimits,
                          safePoint: () throws -> Void) throws -> RedactionPrototypePageGeometry {
        guard let mediaValue = try inherited("MediaBox", id: id, safePoint: safePoint) else { throw Failure.unsupportedGeometry }
        let media = try box(mediaValue, limits: limits)
        let crop = try inherited("CropBox", id: id, safePoint: safePoint).map { try box($0, limits: limits) } ?? media
        guard crop.x >= media.x, crop.y >= media.y,
              crop.x - media.x <= media.width - crop.width,
              crop.y - media.y <= media.height - crop.height else { throw Failure.unsupportedGeometry }
        var rotation = 0
        if let value = try inherited("Rotate", id: id, safePoint: safePoint) {
            guard let integer = value.integer, [0,90,180,270].contains(integer) else { throw Failure.unsupportedGeometry }
            rotation = integer
        }
        if let value = try inherited("UserUnit", id: id, safePoint: safePoint) {
            guard try scalar(value) == 1 else { throw Failure.unsupportedGeometry }
        }
        let swap = rotation == 90 || rotation == 270
        return .init(pageID: pageID, mediaBox: media, cropBox: crop, clockwiseRotation: rotation,
                     output: .init(widthPoints: swap ? crop.height : crop.width, heightPoints: swap ? crop.width : crop.height))
    }

    private func inherited(_ key: String, id: Int, safePoint: () throws -> Void) throws -> Value? {
        var current = id
        for _ in 0..<16 {
            try safePoint()
            guard let dictionary = values[current] else { throw Failure.invalidPDF }
            if let value = dictionary.entry(key) { return try resolved(value, depth: 0) }
            guard let parent = dictionary.entry("Parent") else { return nil }
            guard case .reference(let next, _) = parent else { throw Failure.unsupportedGeometry }
            current = next
        }
        throw Failure.unsupportedGeometry
    }

    private func resolved(_ value: Value, depth: Int) throws -> Value {
        guard depth < 16 else { throw Failure.unsupportedGeometry }
        if case .reference(let id, _) = value {
            guard let target = values[id] else { throw Failure.invalidPDF }
            return try resolved(target, depth: depth + 1)
        }
        return value
    }

    private func scalar(_ value: Value) throws -> Double {
        switch try resolved(value, depth: 0) {
        case .integer(let n): return Double(n)
        case .real(let n): return n
        default: throw Failure.unsupportedGeometry
        }
    }

    private func box(_ value: Value, limits: RedactionPrototypeLimits) throws -> RedactionPrototypeRect {
        guard case .array(let values) = value, values.count == 4 else { throw Failure.unsupportedGeometry }
        let c = try values.map { try scalar($0) }
        let width = c[2] - c[0], height = c[3] - c[1]
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { throw Failure.unsupportedGeometry }
        let maximum = Double(min(limits.maximumPointExtent, limits.verification.maximumPointExtent))
        guard width <= maximum, height <= maximum else { throw Failure.resourceLimit }
        guard c.allSatisfy({ $0.isFinite && $0.rounded(.towardZero) == $0 && abs($0) <= 1_000_000 }),
              width.rounded(.towardZero) == width, height.rounded(.towardZero) == height else { throw Failure.unsupportedGeometry }
        return .init(x: c[0], y: c[1], width: width, height: height)
    }

    private mutating func value(depth: Int, _ safePoint: () throws -> Void) throws -> Value {
        try whitespace(safePoint)
        nodes += 1
        guard nodes <= 65_536, depth <= 32 else { throw Failure.resourceLimit }
        if matches("<<") {
            try advance(2, safePoint)
            var d: [String: Value] = [:]
            while true {
                try whitespace(safePoint)
                if matches(">>") { try advance(2, safePoint); return .dictionary(d) }
                guard d.count < 256, matches("/") else { throw Failure.invalidPDF }
                let key = try name(safePoint)
                guard d[key] == nil else { throw Failure.invalidPDF }
                d[key] = try value(depth: depth + 1, safePoint)
            }
        }
        if matches("[") {
            try advance(1, safePoint)
            var a: [Value] = []
            while true {
                try whitespace(safePoint)
                if matches("]") { try advance(1, safePoint); return .array(a) }
                guard a.count < 4_096 else { throw Failure.resourceLimit }
                a.append(try value(depth: depth + 1, safePoint))
            }
        }
        if matches("/") { return .name(try name(safePoint)) }
        if matches("(") {
            try advance(1, safePoint)
            var nesting = 1
            while nesting > 0 {
                guard cursor < bytes.count else { throw Failure.invalidPDF }
                let b = bytes[cursor]
                try advance(1, safePoint)
                if b == 92 { guard cursor < bytes.count else { throw Failure.invalidPDF }; try advance(1, safePoint) }
                else if b == 40 { nesting += 1; guard nesting <= 32 else { throw Failure.resourceLimit } }
                else if b == 41 { nesting -= 1 }
            }
            return .other
        }
        if matches("<") {
            try advance(1, safePoint)
            while cursor < bytes.count, bytes[cursor] != 62 {
                let b = bytes[cursor]
                guard isSpace(b) || hex(b) != nil else { throw Failure.invalidPDF }
                try advance(1, safePoint)
            }
            try take(">", safePoint)
            return .other
        }
        let token = try word(safePoint)
        if token == "true" || token == "false" || token == "null" { return .other }
        guard let number = Double(token), number.isFinite,
              token.utf8.allSatisfy({ (48...57).contains($0) || $0 == 43 || $0 == 45 || $0 == 46 }) else {
            throw Failure.invalidPDF
        }
        if let first = Int(token) {
            let saved = cursor
            try whitespace(safePoint)
            if first >= 0, cursor < bytes.count, (48...57).contains(bytes[cursor]) {
                let second = try word(safePoint)
                try whitespace(safePoint)
                if let generation = Int(second), matches("R"), isDelimiter(at: cursor + 1) {
                    try advance(1, safePoint)
                    guard first > 0, first <= 4_096, generation <= 65_535 else { throw Failure.unsupportedSource }
                    references.append((first, generation))
                    return .reference(first, generation)
                }
            }
            cursor = saved
            return .integer(first)
        }
        return .real(number)
    }

    private mutating func name(_ safePoint: () throws -> Void) throws -> String {
        try take("/", safePoint)
        var name: [UInt8] = []
        while cursor < bytes.count, !isDelimiter(at: cursor) {
            guard name.count < 127 else { throw Failure.resourceLimit }
            let b = bytes[cursor]
            try advance(1, safePoint)
            if b == 35 {
                guard bytes.count - cursor >= 2, let hi = hex(bytes[cursor]), let lo = hex(bytes[cursor + 1]) else { throw Failure.invalidPDF }
                name.append(hi * 16 + lo)
                try advance(2, safePoint)
            } else { name.append(b) }
        }
        return String(decoding: name, as: UTF8.self)
    }

    private mutating func unsigned(_ safePoint: () throws -> Void) throws -> Int {
        let t = try word(safePoint)
        guard !t.isEmpty, t.utf8.allSatisfy({ (48...57).contains($0) }), let n = Int(t) else { throw Failure.invalidPDF }
        return n
    }
    private mutating func word(_ safePoint: () throws -> Void) throws -> String {
        try whitespace(safePoint)
        let start = cursor
        while cursor < bytes.count, !isDelimiter(at: cursor) {
            guard cursor - start < 128 else { throw Failure.resourceLimit }
            try advance(1, safePoint)
        }
        guard cursor > start else { throw Failure.invalidPDF }
        return String(decoding: bytes[start..<cursor], as: UTF8.self)
    }
    private mutating func takeWord(_ text: String, _ safePoint: () throws -> Void) throws {
        try whitespace(safePoint)
        try take(text, safePoint)
        guard isDelimiter(at: cursor) else { throw Failure.invalidPDF }
    }
    private mutating func whitespace(_ safePoint: () throws -> Void) throws {
        while cursor < bytes.count {
            if isSpace(bytes[cursor]) { try advance(1, safePoint) }
            else if bytes[cursor] == 37 {
                while cursor < bytes.count, bytes[cursor] != 10, bytes[cursor] != 13 { try advance(1, safePoint) }
            } else { return }
        }
    }
    private func matches(_ text: String) -> Bool {
        let t = text.utf8
        guard t.count <= bytes.count - cursor else { return false }
        return bytes[cursor..<(cursor + t.count)].elementsEqual(t)
    }
    private mutating func take(_ text: String, _ safePoint: () throws -> Void) throws {
        guard matches(text) else { throw Failure.invalidPDF }
        try advance(text.utf8.count, safePoint)
    }
    private mutating func advance(_ count: Int, _ safePoint: () throws -> Void) throws {
        guard count >= 0, count <= bytes.count - cursor else { throw Failure.invalidPDF }
        var remaining = count
        while remaining > 0 {
            let step = min(remaining, 16_384 - budget)
            cursor += step; budget += step; remaining -= step
            if budget == 16_384 { try safePoint(); budget = 0 }
        }
    }
    private func isSpace(_ b: UInt8) -> Bool { b == 0 || b == 9 || b == 10 || b == 12 || b == 13 || b == 32 }
    private func isDelimiter(at i: Int) -> Bool {
        i >= bytes.count || isSpace(bytes[i]) || [UInt8(40),41,60,62,91,93,123,125,47,37].contains(bytes[i])
    }
    private func hex(_ b: UInt8) -> UInt8? {
        switch b { case 48...57: b - 48; case 65...70: b - 55; case 97...102: b - 87; default: nil }
    }
}