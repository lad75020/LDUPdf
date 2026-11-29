import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// A reader, never a serializer/normalizer. The intentionally bounded profile is
/// classic xref, one revision, no encryption/object streams/repair. Exact number
/// tokens are retained; Core Graphics rounding cannot hide lexical value drift.
nonisolated struct T035PDFReference: Hashable, Sendable { let object: Int; let generation: Int }
nonisolated indirect enum T035PDFValue: Equatable, Sendable {
    case null, boolean(Bool), number(String), name(Data), string(Data)
    case array([T035PDFValue]), dictionary([Data: T035PDFValue])
    case reference(T035PDFReference), stream([Data: T035PDFValue], Data)
}

nonisolated final class T035PDFSyntax {
    static let maximumObjects = 20_000
    static let maximumNodes = 100_000
    private static let maximumObjectLoadingDepth = 32
    private nonisolated enum InputBytes: RandomAccessCollection {
        case mutation([UInt8])
        case selectedContent(Data)

        var startIndex: Int { 0 }
        var endIndex: Int {
            switch self {
            case .mutation(let bytes): bytes.count
            case .selectedContent(let bytes): bytes.count
            }
        }
        func index(after index: Int) -> Int { index + 1 }
        func index(before index: Int) -> Int { index - 1 }
        subscript(index: Int) -> UInt8 {
            switch self {
            case .mutation(let bytes): bytes[index]
            case .selectedContent(let bytes): bytes[bytes.startIndex + index]
            }
        }
    }

    private let bytes: InputBytes
    var headerMinorVersionByte: UInt8 { bytes[7] }
    private(set) var trailer: [Data: T035PDFValue] = [:]
    private var offsets: [T035PDFReference: Int] = [:]
    private var ends: [T035PDFReference: Int] = [:]
    private var parsed: [T035PDFReference: T035PDFValue] = [:]
    private var loading = Set<T035PDFReference>()
    private let objectLoadingLimit: Int?
    private var nodes = 0
    private let safePoint: () throws -> Void
    private var streamExtents: [T035PDFReference: Range<Int>]?
    private var signatureContents: [T035PDFReference: Range<Int>]?
    private nonisolated struct StreamKey: Hashable { let flate: Bool; let bytes: Data }
    private var decoded: [StreamKey: Data] = [:]

    convenience init(_ data: Data, safePoint: @escaping () throws -> Void = {}) throws {
        try self.init(data, captureStreamExtents: false, safePoint: safePoint)
    }

    convenience init(_ data: Data, captureSignatureContents: Bool, signatureObjectLoadingLimit: Int? = nil,
                     safePoint: @escaping () throws -> Void = {}) throws {
        try self.init(data, captureStreamExtents: false, captureSignatureContents: captureSignatureContents,
            signatureObjectLoadingLimit: signatureObjectLoadingLimit, safePoint: safePoint)
    }

    // Owner-approved workaround (TD-T078-02): Swift 6.4.2 -O CopyPropagation
    // crashes on this initializer; optimization only, behavior unchanged.
    @_optimize(none)
    private init(_ data: Data, captureStreamExtents: Bool, captureSignatureContents: Bool = false,
                 signatureObjectLoadingLimit: Int? = nil, safePoint: @escaping () throws -> Void) throws {
        guard !data.isEmpty, data.count <= WorkerTransportCodec.maximumStageBytes,
              data.starts(with: Data("%PDF-1.".utf8)) else { throw OperationError(code: .invalidPDF) }
        bytes = captureStreamExtents ? .selectedContent(data) : .mutation(Array(data))
        self.safePoint = safePoint
        streamExtents = captureStreamExtents ? [:] : nil
        signatureContents = captureSignatureContents ? [:] : nil
        if captureSignatureContents {
            let maximum = Self.maximumObjectLoadingDepth
            objectLoadingLimit = min(signatureObjectLoadingLimit ?? maximum, maximum)
        } else {
            objectLoadingLimit = captureStreamExtents ? Self.maximumObjectLoadingDepth : nil
        }
        guard bytes.count > 8, (48...55).contains(bytes[7]), bytes[8] == 10 || bytes[8] == 13 else { throw unsupported() }
        let tailStart = max(0, data.count - 4096), tail = data.suffix(4096)
        guard let marker = tail.range(of: Data("startxref".utf8), options: .backwards) else { throw unsupported() }
        var end = Cursor(owner: self, position: tailStart + marker.lowerBound - tail.startIndex, limit: bytes.count)
        try end.expect("startxref")
        let xref = try end.unsigned()
        try end.whitespaceOnlyBeforeEOF()
        guard xref > 8, xref < end.position, xref < bytes.count else { throw unsupported() }
        var c = Cursor(owner: self, position: xref, limit: bytes.count)
        guard c.starts("xref") else { throw unsupported() }
        try c.expect("xref")
        var seenIDs = Set<Int>(), liveOffsets = Set<Int>()
        while true {
            try c.space()
            if c.starts("trailer") { break }
            let start = try c.unsigned(), count = try c.unsigned()
            guard count > 0, start <= Self.maximumObjects, count <= Self.maximumObjects - start,
                  seenIDs.count + count <= Self.maximumObjects else { throw OperationError(code: .resourceLimit) }
            for id in start..<(start + count) {
                try safePoint()
                let offset = try c.unsigned(), generation = try c.unsigned(), flag = try c.word()
                guard seenIDs.insert(id).inserted, generation <= 65535, flag == "n" || flag == "f",
                      id == 0 ? (flag == "f" && generation == 65535 && offset == 0) : flag == "n" else { throw unsupported() }
                if flag == "n" {
                    guard id > 0, offset > 8, offset < xref, liveOffsets.insert(offset).inserted else { throw unsupported() }
                    offsets[T035PDFReference(object: id, generation: generation)] = offset
                }
            }
        }
        try c.expect("trailer")
        guard case .dictionary(let dictionary) = try c.value(depth: 0),
              dictionary[key("Prev")] == nil, dictionary[key("XRefStm")] == nil,
              dictionary[key("Encrypt")] == nil,
              let sizeValue = dictionary[key("Size")], let size = integer(sizeValue),
              size == (seenIDs.max() ?? -1) + 1, seenIDs.count == size, seenIDs.contains(0),
              let root = dictionary[key("Root")], case .reference = root else { throw unsupported() }
        trailer = dictionary
        try c.expect("startxref")
        guard try c.unsigned() == xref else { throw unsupported() }
        try c.whitespaceOnlyBeforeEOF()
        let sorted = offsets.sorted { $0.value < $1.value }
        guard let first = sorted.first else { throw unsupported() }
        var prefix = Cursor(owner: self, position: 0, limit: first.value)
        try prefix.space(); guard prefix.position == first.value else { throw unsupported() }
        for i in sorted.indices { ends[sorted[i].key] = i + 1 < sorted.count ? sorted[i + 1].value : xref }
        // Check every admitted object's header, extent, direct/indirect stream
        // length and duplicate decoded dictionary keys, including unreachable
        // objects. No permissive CG repair can admit a malformed source.
        for ref in offsets.keys.sorted(by: { $0.object < $1.object }) { _ = try object(ref) }
        if captureStreamExtents { return }
        if let info = trailer[key("Info")] { _ = try self.dictionary(info) }
        try passiveProfile()
        // Prove expanded payload bounds before handing these bytes to another
        // native consumer. Count each actual stream object, even equal payloads.
        var expanded = 0
        for value in parsed.values {
            if case .stream(let dictionary, let raw) = value {
                if captureSignatureContents {
                    guard dictionary[key("F")] == nil, dictionary[key("FFilter")] == nil,
                          dictionary[key("FDecodeParms")] == nil else { throw unsupported() }
                }
                let key = try streamKey(dictionary, raw: raw)
                let remaining = Int(WorkerTransportCodec.maximumStageBytes) - expanded
                let payload: Data
                if let known = decoded[key] { payload = known }
                else { payload = key.flate ? try T035Flate.decode(raw, limit: remaining, safePoint: safePoint) : raw }
                guard payload.count <= remaining else { throw OperationError(code: .resourceLimit) }
                expanded += payload.count; decoded[key] = payload
            }
        }
    }

    func key(_ text: String) -> Data { Data(text.utf8) }
    /// Outside the paired graph, only integer tokens with a unique spelling
    /// per value are supported. Native readback still proves object identity,
    /// type, value and streams; this check does not pair unbound references.
    func hasCanonicalUnpairedNumbers(paired: Set<T035PDFReference>) throws -> Bool {
        func check(_ value: T035PDFValue) throws -> Bool {
            try safePoint()
            switch value {
            case .number(let token): return Int64(token).map { String($0) == token } ?? false
            case .array(let items): return try items.allSatisfy(check)
            case .dictionary(let items), .stream(let items, _): return try items.values.allSatisfy(check)
            default: return true
            }
        }
        for (reference, value) in parsed where !paired.contains(reference) {
            if try !check(value) { return false }
        }
        return true
    }
    func unsupported() -> OperationError { OperationError(code: .unsupportedContent) }
    func integer(_ value: T035PDFValue) -> Int? {
        guard case .number(let token) = value, !token.contains(".") else { return nil }; return Int(token)
    }
    static func sameNumber(_ left: String, _ right: String) throws -> Bool {
        try Cursor.number(left) == Cursor.number(right)
    }
    func decodedStream(_ raw: Data, dictionary: [Data: T035PDFValue]) throws -> Data {
        guard let payload = decoded[try streamKey(dictionary, raw: raw)] else { throw unsupported() }; return payload
    }
    private func streamKey(_ dictionary: [Data: T035PDFValue], raw: Data) throws -> StreamKey {
        if let parms = dictionary[key("DecodeParms")], parms != .null { throw unsupported() }
        guard let filter = dictionary[key("Filter")] else { return StreamKey(flate: false, bytes: raw) }
        guard filter == .name(key("FlateDecode")) || filter == .array([.name(key("FlateDecode"))]) else { throw unsupported() }
        return StreamKey(flate: true, bytes: raw)
    }
    func resolve(_ value: T035PDFValue) throws -> T035PDFValue {
        try resolvedObject(value).1
    }
    private func resolvedObject(_ value: T035PDFValue) throws -> (T035PDFReference?, T035PDFValue) {
        var result = value, visited = Set<T035PDFReference>()
        var reference: T035PDFReference?
        while case .reference(let ref) = result {
            guard visited.count < 32, visited.insert(ref).inserted else { throw unsupported() }
            reference = ref
            result = try object(ref)
        }
        return (reference, result)
    }
    func dictionary(_ value: T035PDFValue) throws -> [Data: T035PDFValue] {
        guard case .dictionary(let d) = try resolve(value) else { throw unsupported() }; return d
    }
    func array(_ value: T035PDFValue) throws -> [T035PDFValue] {
        guard case .array(let a) = try resolve(value) else { throw unsupported() }; return a
    }
    func object(_ ref: T035PDFReference) throws -> T035PDFValue {
        try safePoint()
        if let value = parsed[ref] { return value }
        guard objectLoadingLimit.map({ loading.count < $0 }) ?? true,
              loading.insert(ref).inserted, let start = offsets[ref], let end = ends[ref] else { throw unsupported() }
        defer { loading.remove(ref) }
        var c = Cursor(owner: self, position: start, limit: end)
        guard let digit = c.peek, (48...57).contains(digit) else { throw unsupported() }
        guard try c.unsigned() == ref.object, try c.unsigned() == ref.generation else { throw unsupported() }
        try c.expect("obj")
        var value = try c.value(depth: 0)
        var extent: Range<Int>?
        try c.space()
        if c.starts("stream") {
            guard case .dictionary(let d) = value, let rawLength = d[key("Length")],
                  let length = integer(try resolve(rawLength)), length >= 0,
                  length <= WorkerTransportCodec.maximumStageBytes else { throw unsupported() }
            try c.expect("stream", skipSpace: false)
            if c.peek == 13 { c.position += 1; if c.peek == 10 { c.position += 1 } }
            else if c.peek == 10 { c.position += 1 } else { throw unsupported() }
            guard length <= c.limit - c.position else { throw unsupported() }
            let range = c.position..<(c.position + length)
            let data = streamExtents == nil ? Data(bytes[range]) : Data()
            extent = range; c.position += length
            // Only a PDF line delimiter may separate the payload and endstream.
            if c.peek == 13 { c.position += 1; if c.peek == 10 { c.position += 1 } }
            else if c.peek == 10 { c.position += 1 }
            try c.expect("endstream", skipSpace: false)
            value = .stream(d, data)
        }
        try c.expect("endobj"); try c.space()
        guard c.position == end else { throw unsupported() }
        if let extent { streamExtents?[ref] = extent }
        if let span = c.contentsToken, case .dictionary(let entries) = value,
           entries[key("Type")] == .name(key("Sig")) {
            signatureContents?[ref] = span
        }
        parsed[ref] = value; return value
    }

    func signatureContentsSpan(for reference: T035PDFReference) -> Range<Int>? { signatureContents?[reference] }

    func requirePassiveSignatureProfile(field: T035PDFReference, signature: T035PDFReference) throws {
        guard signatureContents?[signature] != nil else { throw unsupported() }
        func check(_ value: T035PDFValue, reference: T035PDFReference? = nil) throws {
            try safePoint()
            switch value {
            case .dictionary(let entries), .stream(let entries, _):
                func resolved(_ entry: String) throws -> T035PDFValue {
                    try entries[key(entry)].map(resolve) ?? .null
                }
                let type = try resolved("Type")
                let subtype = try resolved("Subtype")
                let transform = try resolved("TransformMethod")
                guard type != .name(key("Action")), entries[key("PresSteps")] == nil,
                      try resolved("A") == .null,
                      subtype != .name(key("RichMedia")), subtype != .name(key("Screen")),
                      subtype != .name(key("3D")), type != .name(key("DocTimeStamp")),
                      transform != .name(key("DocMDP")), transform != .name(key("FieldMDP")),
                      reference == signature || (type != .name(key("Sig")) && entries[key("ByteRange")] == nil) else {
                    throw unsupported()
                }
                if try resolved("FT") == .name(key("Sig")) {
                    guard try resolved("DV") == .null else { throw unsupported() }
                    if reference == field {
                        guard entries[key("V")] == .reference(signature), try resolved("SV") == .null,
                              try resolved("Lock") == .null else { throw unsupported() }
                    } else {
                        guard try resolved("V") == .null else { throw unsupported() }
                    }
                }
                for item in entries.values { try check(item) }
            case .array(let items):
                for item in items { try check(item) }
            default: break
            }
        }
        try check(.dictionary(trailer))
        for (reference, value) in parsed { try check(value, reference: reference) }
    }

    var root: T035PDFValue { trailer[key("Root")]! }
    func pageReferences() throws -> [T035PDFReference] {
        let catalog = try dictionary(root)
        guard catalog[key("Type")] == .name(key("Catalog")), let pages = catalog[key("Pages")] else { throw unsupported() }
        var result: [T035PDFReference] = [], seen = Set<T035PDFReference>()
        func walk(_ value: T035PDFValue, parent: T035PDFReference?, depth: Int) throws -> Int {
            try safePoint()
            guard depth <= 32, seen.count < Self.maximumObjects,
                  case .reference(let ref) = value, seen.insert(ref).inserted else { throw unsupported() }
            let d = try dictionary(value)
            guard d[key("Parent")] == parent.map(T035PDFValue.reference) else { throw unsupported() }
            if d[key("Type")] == .name(key("Page")) {
                guard result.count < 1000, d[key("Kids")] == nil else { throw unsupported() }
                result.append(ref); return 1
            }
            guard d[key("Type")] == .name(key("Pages")), let kidsValue = d[key("Kids")],
                  let countValue = d[key("Count")], let declared = integer(try resolve(countValue)) else { throw unsupported() }
            let kids = try array(kidsValue)
            guard !kids.isEmpty, kids.count <= 1000 else { throw unsupported() }
            var count = 0
            for child in kids { count += try walk(child, parent: ref, depth: depth + 1) }
            guard count == declared else { throw unsupported() }; return count
        }
        _ = try walk(pages, parent: nil, depth: 0)
        return result
    }
    func annotations(page: T035PDFReference) throws -> [T035PDFValue] {
        let d = try dictionary(.reference(page))
        guard let value = d[key("Annots")] else { return [] }
        let items = try array(value)
        guard items.count <= 1000 else { throw OperationError(code: .resourceLimit) }
        var identities = Set<T035PDFReference>()
        for value in items {
            // A stable selected occurrence is one actual indirect object. No
            // arbitrary /NM metadata or duplicate aliases identify a selection.
            guard case .reference(let ref) = value, identities.insert(ref).inserted else { throw unsupported() }
            _ = try dictionary(value)
        }
        return items
    }

    private func passiveProfile() throws {
        let forbiddenKeys = Set(["AA", "OpenAction", "JS", "JavaScript", "XFA", "RichMediaContent"].map(key))
        let forbiddenActions = Set(["JavaScript", "Launch", "GoToR", "GoToE", "SubmitForm", "ImportData", "Rendition",
            "Movie", "Sound", "Named", "SetOCGState", "RichMediaExecute", "Hide", "ResetForm", "Trans"].map(key))
        func check(_ value: T035PDFValue, depth: Int) throws {
            guard depth <= 64 else { throw unsupported() }
            switch value {
            case .dictionary(let d), .stream(let d, _):
                guard forbiddenKeys.isDisjoint(with: d.keys),
                      d[key("Type")] != .name(key("ObjStm")), d[key("Type")] != .name(key("XRef")) else { throw unsupported() }
                if let subtype = d[key("S")], case .name(let name) = subtype, forbiddenActions.contains(name) { throw unsupported() }
                for item in d.values { try check(item, depth: depth + 1) }
            case .array(let a): for item in a { try check(item, depth: depth + 1) }
            case .reference(let ref): guard offsets[ref] != nil else { throw unsupported() }
            case .name(let name): if forbiddenActions.contains(name) { throw unsupported() }
            default: break
            }
        }
        if signatureContents != nil { try check(.dictionary(trailer), depth: 0) }
        for value in parsed.values { try safePoint(); try check(value, depth: 0) }
    }

    private nonisolated struct Cursor {
        let owner: T035PDFSyntax
        var position: Int
        let limit: Int
        var contentsToken: Range<Int>? = nil
        var peek: UInt8? { position < limit ? owner.bytes[position] : nil }
        func starts(_ text: String) -> Bool {
            let token = Array(text.utf8)
            guard token.count <= limit - position else { return false }
            return owner.bytes[position..<(position + token.count)].elementsEqual(token)
        }
        static func whitespace(_ b: UInt8) -> Bool { [0, 9, 10, 12, 13, 32].contains(b) }
        static func delimiter(_ b: UInt8) -> Bool { whitespace(b) || [40, 41, 60, 62, 91, 93, 123, 125, 47, 37].contains(b) }
        mutating func space() throws {
            while let b = peek {
                if Self.whitespace(b) { position += 1 }
                else if b == 37 { while let q = peek, q != 10, q != 13 { position += 1 } }
                else { break }
            }
        }
        mutating func expect(_ text: String, skipSpace: Bool = true) throws {
            if skipSpace { try space() }
            guard starts(text) else { throw owner.unsupported() }
            position += text.utf8.count
            if let b = peek, !Self.delimiter(b) { throw owner.unsupported() }
        }
        mutating func word() throws -> String {
            try space(); let start = position
            while let b = peek, !Self.delimiter(b) { position += 1 }
            guard position > start, position - start <= 128,
                  let text = String(bytes: owner.bytes[start..<position], encoding: .ascii) else { throw owner.unsupported() }
            return text
        }
        mutating func unsigned() throws -> Int {
            let token = try word()
            guard token.allSatisfy({ $0 >= "0" && $0 <= "9" }), let result = Int(token) else { throw owner.unsupported() }
            return result
        }
        mutating func whitespaceOnlyBeforeEOF() throws {
            while let b = peek, Self.whitespace(b) { position += 1 }
            guard starts("%%EOF") else { throw owner.unsupported() }; position += 5
            while let b = peek, Self.whitespace(b) { position += 1 }
            guard position == limit else { throw owner.unsupported() }
        }
        mutating func value(depth: Int) throws -> T035PDFValue {
            try owner.safePoint(); try space(); owner.nodes += 1
            guard owner.nodes <= T035PDFSyntax.maximumNodes, depth <= 64 else { throw OperationError(code: .resourceLimit) }
            guard let b = peek else { throw owner.unsupported() }
            if starts("<<") {
                position += 2; var entries: [Data: T035PDFValue] = [:]
                while true {
                    try space()
                    if starts(">>") { position += 2; return .dictionary(entries) }
                    guard entries.count < 10_000, peek == 47 else { throw owner.unsupported() }
                    let name = try readName()
                    guard entries[name] == nil else { throw owner.unsupported() }
                    if depth == 0, owner.signatureContents != nil, name == owner.key("Contents") {
                        try space()
                        if peek == 60, !starts("<<") {
                            let start = position
                            entries[name] = try value(depth: depth + 1)
                            contentsToken = start..<position
                            continue
                        }
                    }
                    entries[name] = try value(depth: depth + 1)
                }
            }
            if b == 91 {
                position += 1; var items: [T035PDFValue] = []
                while true {
                    try space(); if peek == 93 { position += 1; return .array(items) }
                    guard items.count < 10_000 else { throw OperationError(code: .resourceLimit) }
                    items.append(try value(depth: depth + 1))
                }
            }
            if b == 47 { return .name(try readName()) }
            if b == 40 { return .string(try literal()) }
            if b == 60 { return .string(try hexString()) }
            let token = try word()
            if token == "null" { return .null }
            if token == "true" { return .boolean(true) }; if token == "false" { return .boolean(false) }
            _ = try Self.number(token)
            let save = position
            if let id = Int(token), id > 0, !token.hasPrefix("+"), !token.hasPrefix("-") {
                do {
                    let generation = try unsigned(); try space()
                    if starts("R"), generation <= 65535 {
                        try expect("R", skipSpace: false)
                        return .reference(T035PDFReference(object: id, generation: generation))
                    }
                } catch { }
            }
            position = save; return .number(token)
        }
        static func number(_ text: String) throws -> String {
            var token = text
            if token.hasPrefix("+") { token.removeFirst() }
            let negative = token.hasPrefix("-"); if negative { token.removeFirst() }
            guard !token.isEmpty, token.contains(where: { $0 >= "0" && $0 <= "9" }),
                  token.allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." }),
                  token.filter({ $0 == "." }).count <= 1,
                  let finite = Double(text), finite.isFinite else { throw OperationError(code: .unsupportedContent) }
            let parts = token.split(separator: ".", omittingEmptySubsequences: false)
            var whole = String(parts[0]); while whole.first == "0" { whole.removeFirst() }; if whole.isEmpty { whole = "0" }
            var fraction = parts.count == 2 ? String(parts[1]) : ""
            while fraction.last == "0" { fraction.removeLast() }
            return (negative && (whole != "0" || !fraction.isEmpty) ? "-" : "") + whole + (fraction.isEmpty ? "" : "." + fraction)
        }
        static func hex(_ b: UInt8) -> UInt8? {
            switch b { case 48...57: b - 48; case 65...70: b - 55; case 97...102: b - 87; default: nil }
        }
        mutating func readName() throws -> Data {
            guard peek == 47 else { throw owner.unsupported() }; position += 1; var result = Data()
            while let b = peek, !Self.delimiter(b) {
                position += 1
                if b == 35 {
                    guard position + 1 < limit, let a = Self.hex(owner.bytes[position]), let q = Self.hex(owner.bytes[position + 1]) else { throw owner.unsupported() }
                    result.append(a * 16 + q); position += 2
                } else { result.append(b) }
                guard result.count <= 4096 else { throw OperationError(code: .resourceLimit) }
            }
            guard !result.contains(0) else { throw owner.unsupported() }; return result
        }
        mutating func hexString() throws -> Data {
            position += 1; var result = Data(), high: UInt8?
            while let b = peek {
                position += 1
                if b == 62 { if let high { result.append(high * 16) }; return result }
                if Self.whitespace(b) { continue }
                guard let q = Self.hex(b) else { throw owner.unsupported() }
                if let h = high { result.append(h * 16 + q); high = nil } else { high = q }
                guard result.count <= 16 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
            }
            throw owner.unsupported()
        }
        mutating func literal() throws -> Data {
            position += 1; var result = Data(), depth = 1
            while let b = peek {
                position += 1
                if b == 92 {
                    guard let q = peek else { throw owner.unsupported() }; position += 1
                    switch q {
                    case 110: result.append(10); case 114: result.append(13); case 116: result.append(9)
                    case 98: result.append(8); case 102: result.append(12)
                    case 13: if peek == 10 { position += 1 }
                    case 10: break
                    case 48...55:
                        var octal = Int(q - 48)
                        for _ in 0..<2 { if let d = peek, (48...55).contains(d) { octal = octal * 8 + Int(d - 48); position += 1 } else { break } }
                        result.append(UInt8(truncatingIfNeeded: octal))
                    default: result.append(q)
                    }
                } else if b == 40 { depth += 1; guard depth <= 64 else { throw owner.unsupported() }; result.append(b) }
                else if b == 41 { depth -= 1; if depth == 0 { return result }; result.append(b) }
                else if b == 13 { result.append(10); if peek == 10 { position += 1 } }
                else { result.append(b) }
                guard result.count <= 16 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
            }
            throw owner.unsupported()
        }
    }
}

extension T035PDFSyntax {
    nonisolated struct SelectedContentLimits {
        var encodedPerPage = 2 * 1024 * 1024
        var decodedPerPage = 2 * 1024 * 1024
        var totalEncoded = 8 * 1024 * 1024
        var totalDecoded = 8 * 1024 * 1024
    }

    nonisolated final class SelectedContentReader {
        private struct Interruption: Error {
            let underlying: any Error
        }

        private struct Stream {
            let extent: Range<Int>
            let flate: Bool
            let lengthOnly: Bool
        }

        private struct Content {
            let encoded: Int
            let bytes: Data
        }

        private let syntax: T035PDFSyntax
        private let pages: [T035PDFReference]
        private let limits: SelectedContentLimits
        private let check: () throws -> Void
        private var encodedRemaining: Int
        private var decodedRemaining: Int
        private var cache: [Int: Content] = [:]

        private init(syntax: T035PDFSyntax, pages: [T035PDFReference], limits: SelectedContentLimits,
                     check: @escaping () throws -> Void) {
            self.syntax = syntax; self.pages = pages; self.limits = limits; self.check = check
            encodedRemaining = limits.totalEncoded; decodedRemaining = limits.totalDecoded
        }

        static func withReader<Result>(_ data: Data, expectedPageCount: Int, limits: SelectedContentLimits,
                                       check: () throws -> Void,
                                       use: (SelectedContentReader?) throws -> Result) throws -> Result {
            let maximum = SelectedContentLimits()
            guard (0...maximum.encodedPerPage).contains(limits.encodedPerPage),
                  (0...maximum.decodedPerPage).contains(limits.decodedPerPage),
                  (0...maximum.totalEncoded).contains(limits.totalEncoded),
                  (0...maximum.totalDecoded).contains(limits.totalDecoded) else {
                throw OperationError(code: .resourceLimit)
            }
            return try withoutActuallyEscaping(check) { scopedCheck in
                let safePoint: () throws -> Void = {
                    do { try scopedCheck() } catch { throw Interruption(underlying: error) }
                }
                do {
                    let reader: SelectedContentReader?
                    do {
                        try safePoint()
                        let syntax = try T035PDFSyntax(data, captureStreamExtents: true, safePoint: safePoint)
                        let pages = try syntax.pageReferences()
                        guard pages.count == expectedPageCount else { throw syntax.unsupported() }
                        reader = SelectedContentReader(syntax: syntax, pages: pages, limits: limits, check: safePoint)
                    } catch {
                        guard Self.isUnsupported(error) else { throw error }
                        reader = nil
                    }
                    return try use(reader)
                } catch let interruption as Interruption {
                    throw interruption.underlying
                }
            }
        }

        func admittedContent(pageOrdinal: Int) -> Data? { cache[pageOrdinal]?.bytes }

        func content(pageOrdinal: Int) throws -> Data? {
            try check()
            do {
                if let cached = cache[pageOrdinal] {
                    try charge(encoded: cached.encoded, decoded: cached.bytes.count)
                    return cached.bytes
                }
                let streams = try streams(pageOrdinal: pageOrdinal).items
                let encoded = streams.reduce(0) { $0 + $1.extent.count }
                try charge(encoded: encoded, decoded: 0)
                let decodedLimit = min(limits.decodedPerPage, decodedRemaining)
                var output = Data()
                for stream in streams {
                    try check()
                    let remaining = decodedLimit - output.count - 1
                    guard remaining >= 0, stream.flate || stream.extent.count <= remaining else {
                        throw OperationError(code: .resourceLimit)
                    }
                    let raw = Data(syntax.bytes[stream.extent])
                    let payload = stream.flate ? try T035Flate.decode(raw, limit: remaining, safePoint: check) : raw
                    try check()
                    output.append(payload)
                    output.append(10)
                }
                decodedRemaining -= output.count
                cache[pageOrdinal] = Content(encoded: encoded, bytes: output)
                return output
            } catch {
                if Self.isUnsupported(error) { return nil }
                throw error
            }
        }

        func reserveNativeRawContent(pageOrdinals: [Int], matchesNativeLength: (Int, Int) -> Bool) throws -> Bool {
            guard pageOrdinals.count <= 64 else { return false }
            var bytes = 0
            for ordinal in pageOrdinals {
                try check()
                let streams: (single: Bool, items: [Stream])
                do { streams = try self.streams(pageOrdinal: ordinal) } catch {
                    if Self.isUnsupported(error) { return false }
                    throw error
                }
                guard streams.single, let stream = streams.items.first, stream.lengthOnly,
                      (1...(128 * 1024)).contains(stream.extent.count),
                      matchesNativeLength(ordinal, stream.extent.count) else { return false }
                let count = stream.extent.count
                guard count <= limits.encodedPerPage, count <= limits.decodedPerPage else {
                    throw OperationError(code: .resourceLimit)
                }
                bytes += count
            }
            guard bytes <= encodedRemaining, bytes <= decodedRemaining else {
                throw OperationError(code: .resourceLimit)
            }
            encodedRemaining -= bytes; decodedRemaining -= bytes
            return true
        }

        private func charge(encoded: Int, decoded: Int) throws {
            guard encoded <= limits.encodedPerPage, encoded <= encodedRemaining,
                  decoded <= limits.decodedPerPage, decoded <= decodedRemaining else {
                throw OperationError(code: .resourceLimit)
            }
            encodedRemaining -= encoded; decodedRemaining -= decoded
        }

        private func streams(pageOrdinal: Int) throws -> (single: Bool, items: [Stream]) {
            guard pages.indices.contains(pageOrdinal) else { throw syntax.unsupported() }
            let page = try syntax.dictionary(.reference(pages[pageOrdinal]))
            guard let contents = page[syntax.key("Contents")] else { return (false, []) }
            let single: Bool, entries: [T035PDFValue]
            switch try syntax.resolve(contents) {
            case .stream: single = true; entries = [contents]
            case .array(let items):
                guard items.count <= 32 else { throw OperationError(code: .resourceLimit) }
                single = false; entries = items
            default: throw syntax.unsupported()
            }
            let allowed = Set(["Length", "Filter", "DecodeParms"].map(syntax.key))
            return (single, try entries.map { item in
                try check()
                let (reference, value) = try syntax.resolvedObject(item)
                guard let reference, let extent = syntax.streamExtents?[reference],
                      case .stream(let dictionary, _) = value, dictionary.keys.allSatisfy(allowed.contains) else {
                    throw syntax.unsupported()
                }
                let filter = try dictionary[syntax.key("Filter")].map(syntax.resolve)
                let parameters = try dictionary[syntax.key("DecodeParms")].map(syntax.resolve)
                let flate: Bool
                switch filter {
                case nil, .some(.null): flate = false
                case .some(.name(let name)) where name == syntax.key("FlateDecode"): flate = true
                case .some(.array(let filters)) where filters.count == 1:
                    guard try syntax.resolve(filters[0]) == .name(syntax.key("FlateDecode")) else {
                        throw syntax.unsupported()
                    }
                    flate = true
                default: throw syntax.unsupported()
                }
                if let parameters, parameters != .null {
                    guard flate, case .array(let items) = parameters, items.count == 1,
                          try syntax.resolve(items[0]) == .null else { throw syntax.unsupported() }
                }
                return Stream(extent: extent, flate: flate, lengthOnly: dictionary.count == 1)
            })
        }

        private static func isUnsupported(_ error: any Error) -> Bool {
            guard let error = error as? OperationError else { return false }
            return error.code == .unsupportedContent || error.code == .invalidPDF
        }
    }
}
