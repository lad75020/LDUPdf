import Foundation

/// App-only readback of LF classic-xref PDFs in the bounded T079 profile.
nonisolated enum MetadataSanitizationReadback {
    @concurrent static func admit(_ source: Data) async throws {
        try Task.checkCancellation()
        _ = try read(source, hasInfo: true)
    }

    @concurrent static func verify(source: Data, candidate: Data) async throws {
        try compare(source: source, candidate: candidate)
    }

    static func compare(source: Data, candidate: Data) throws {
        try Task.checkCancellation()
        let before = try read(source, hasInfo: true)
        let after = try read(candidate, hasInfo: false)
        try require(before == after)
    }

    private nonisolated struct Retained: Equatable {
        let version: UInt8
        let id: [Data]?
        let graph: [Value]
        let stream: Data
    }

    private nonisolated indirect enum Value: Equatable {
        case name(String), number(String), bytes(Data), reference(Int)
        case list([Value]), dictionary([String: Value])

        var objectNumber: Int? {
            if case .reference(let number) = self { return number }
            return nil
        }

        var numeric: Double? {
            if case .number(let text) = self, let number = Double(text), number.isFinite { return number }
            return nil
        }

        func remap(_ mapping: [Int: Int]) throws -> Value {
            switch self {
            case .reference(let ref):
                guard let mapped = mapping[ref] else { throw MetadataSanitizationReadback.failure }
                return .reference(mapped)
            case .list(let items): return .list(try items.map { try $0.remap(mapping) })
            case .dictionary(let fields): return .dictionary(try fields.mapValues { try $0.remap(mapping) })
            default: return self
            }
        }
    }

    private nonisolated struct Body {
        let dictionary: [String: Value]
        let stream: Data?
    }

    private static var failure: OperationError { OperationError(code: .verificationFailed) }

    private static func require(_ condition: Bool) throws {
        guard condition else { throw failure }
    }

    private static func read(_ data: Data, hasInfo: Bool) throws -> Retained {
        try require((1...FoundationMetadataResult.byteLimit).contains(Int64(data.count)))
        let bytes = Array(data)
        let start = Data("\nstartxref\n".utf8)
        guard let marker = data.range(of: start, options: .backwards),
              marker.lowerBound - data.startIndex >= 9, data.endIndex - marker.lowerBound < 128 else { throw failure }
        // Data slices can carry a nonzero startIndex. Cursors use zero-based offsets.
        let trailerEnd = marker.lowerBound - data.startIndex
        var tail = Cursor(bytes, from: trailerEnd, to: bytes.count)
        try tail.take("\nstartxref\n")
        let xref = try tail.unsigned()
        try tail.take("\n%%EOF\n")
        try require(tail.atEnd && xref >= 9 && xref < trailerEnd)

        var head = Cursor(bytes, from: 0, to: xref)
        try head.take("%PDF-1.")
        let version = try head.byte()
        try require((48...55).contains(version))
        try head.take("\n")
        if head.peek == 37 {
            _ = try head.byte()
            for _ in 0..<4 { try require(try head.byte() >= 128) }
            try head.take("\n")
        }
        // Any other percent byte can hide comments or revision markers.
        try require(!bytes[head.index..<trailerEnd].contains(37))

        var table = Cursor(bytes, from: xref, to: trailerEnd)
        try table.take("xref\n0 ")
        let size = try table.unsigned()
        try require((2...16).contains(size))
        try table.take("\n0000000000 65535 f \n")
        var physical: [(ref: Int, offset: Int)] = []
        for object in 1..<size {
            let offset = try table.unsigned(width: 10)
            try require(offset >= head.index && offset < xref)
            try table.take(" 00000 n \n")
            physical.append((object, offset))
        }
        try table.take("trailer")
        let trailer = try table.dictionary()
        table.space()
        try require(table.atEnd && trailer["Size"] == .number(String(size)))
        try require(Set(trailer.keys).isSubset(of: ["Size", "Root", "Info", "ID"]))
        try require((trailer["Info"] != nil) == hasInfo)

        physical.sort { $0.offset < $1.offset }
        let firstOffset = physical[0].offset
        head.space()
        try require(head.index == firstOffset)
        var bodies: [Int: Body] = [:]
        for index in physical.indices {
            let (ref, offset) = physical[index]
            let end = index + 1 < physical.count ? physical[index + 1].offset : xref
            try require(end > offset)
            var object = Cursor(bytes, from: offset, to: end)
            try object.take("\(ref) 0 obj\n")
            let dictionary = try object.dictionary()
            object.space()
            var stream: Data? = nil
            if object.starts("stream\n") {
                guard case .number(let token) = dictionary["Length"], let length = Int(token), length >= 0 else {
                    throw failure
                }
                try object.take("stream\n")
                stream = try object.payload(length)
                if object.peek == 10 { _ = try object.byte() }
                try object.take("endstream\n")
            }
            try object.take("endobj")
            try require(object.peek.map(Cursor.isSpace) == true)
            object.space()
            try require(object.atEnd)
            bodies[ref] = Body(dictionary: dictionary, stream: stream)
        }

        let retained = try retainedGraph(trailer: trailer, bodies: bodies)
        // Comparing in role order removes xref numbering from the proof.
        let mapping = Dictionary(uniqueKeysWithValues: retained.references.enumerated().map { ($0.element, $0.offset) })
        let graph = try retained.references.map { ref in
            guard let body = bodies[ref] else { throw failure }
            return try Value.dictionary(body.dictionary).remap(mapping)
        }
        let id: [Data]?
        if let value = trailer["ID"] {
            guard case .list(let pair) = value, pair.count == 2,
                  case .bytes(let firstBytes) = pair[0], case .bytes(let secondBytes) = pair[1] else { throw failure }
            id = [firstBytes, secondBytes]
        } else {
            id = nil
        }
        return Retained(version: version, id: id, graph: graph, stream: retained.stream)
    }

    private static func retainedGraph(trailer: [String: Value], bodies: [Int: Body])
        throws -> (references: [Int], stream: Data) {
        var references: [Int] = []
        var reached: Set<Int> = []
        func role(_ value: Value?, _ type: String, _ required: Set<String>, optional: Set<String> = [])
            throws -> (ref: Int, dict: [String: Value]) {
            guard let ref = value?.objectNumber, reached.insert(ref).inserted,
                  let body = bodies[ref], body.stream == nil, body.dictionary["Type"] == .name(type) else { throw failure }
            let keys = Set(body.dictionary.keys)
            try require(required.isSubset(of: keys) && keys.isSubset(of: required.union(optional)))
            references.append(ref)
            return (ref, body.dictionary)
        }
        let root = try role(trailer["Root"], "Catalog", ["Type", "Pages"]).dict
        let pages = try role(root["Pages"], "Pages", ["Type", "Kids", "Count"])
        guard pages.dict["Count"] == .number("1"), case .list(let kids) = pages.dict["Kids"], kids.count == 1 else {
            throw failure
        }
        let page = try role(kids[0], "Page", ["Type", "Parent", "MediaBox", "Resources", "Contents"],
                            optional: ["CropBox"]).dict
        try require(page["Parent"] == .reference(pages.ref))
        try box(page["MediaBox"])
        if let crop = page["CropBox"] { try box(crop) }

        guard case .dictionary(let resources) = page["Resources"], resources.count == 1,
              case .dictionary(let fonts) = resources["Font"], !fonts.isEmpty else { throw failure }
        let baseFonts: Set<String> = ["Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique",
            "Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique",
            "Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic"]
        for name in fonts.keys.sorted() {
            let font = try role(fonts[name], "Font", ["Type", "Subtype", "BaseFont", "Encoding"]).dict
            guard font["Subtype"] == .name("Type1"), font["Encoding"] == .name("WinAnsiEncoding"),
                  case .name(let family) = font["BaseFont"], baseFonts.contains(family) else { throw failure }
        }
        guard let contents = page["Contents"]?.objectNumber, reached.insert(contents).inserted,
              let body = bodies[contents], let stream = body.stream,
              body.dictionary == ["Length": .number(String(stream.count))] else { throw failure }
        references.append(contents)
        try passiveContent(stream, fonts: Set(fonts.keys))

        // Every retained edge is accounted for by the roles above. Info is a
        // distinct direct-string dictionary, reachable only from the trailer.
        if let info = trailer["Info"] {
            let infoKeys: Set<String> = ["Title", "Author", "Subject", "Keywords",
                "Creator", "Producer", "CreationDate", "ModDate"]
            guard let ref = info.objectNumber, reached.insert(ref).inserted,
                  let body = bodies[ref], body.stream == nil, !body.dictionary.isEmpty,
                  Set(body.dictionary.keys).isSubset(of: infoKeys) else { throw failure }
            for value in body.dictionary.values {
                guard case .bytes = value else { throw failure }
            }
        }
        try require(reached == Set(bodies.keys))
        return (references, stream)
    }

    private static func box(_ value: Value?) throws {
        guard case .list(let items) = value else { throw failure }
        let numbers = items.compactMap(\.numeric)
        try require(items.count == 4 && numbers.count == 4)
        try require(numbers[0] < numbers[2] && numbers[1] < numbers[3])
    }

    private static func passiveContent(_ data: Data, fonts: Set<String>) throws {
        var cursor = Cursor(Array(data), from: 0, to: data.count)
        var operands: [Value] = []
        var qDepth = 0
        var inText = false
        var fontSet = false
        var path = false
        while true {
            cursor.space()
            if cursor.atEnd { break }
            if let next = cursor.peek, next == 40 || next == 47 || Cursor.isNumberByte(next) {
                try require(operands.count < 4)
                operands.append(try cursor.value(depth: 0, allowReferences: false))
                continue
            }
            let op = try cursor.word()
            func numbers(_ count: Int) throws {
                try require(operands.count == count && operands.allSatisfy { $0.numeric != nil })
            }
            switch op {
            case "q":
                try require(!inText && !path && qDepth < 8)
                try numbers(0)
                qDepth += 1
            case "Q":
                try require(!inText && !path && qDepth > 0)
                try numbers(0)
                qDepth -= 1
            case "rg", "RG": try numbers(3)
            case "g", "G": try numbers(1)
            case "re":
                try require(!inText)
                try numbers(4)
                path = true
            case "f", "S":
                try require(!inText && path)
                try numbers(0)
                path = false
            case "BT":
                try require(!inText && !path)
                try numbers(0)
                inText = true
                fontSet = false
            case "ET":
                try require(inText)
                try numbers(0)
                inText = false
            case "Tf":
                guard inText, operands.count == 2, case .name(let name) = operands[0], fonts.contains(name),
                      let size = operands[1].numeric, size > 0 else { throw failure }
                fontSet = true
            case "Td":
                try require(inText)
                try numbers(2)
            case "Tj":
                guard inText, fontSet, operands.count == 1, case .bytes = operands[0] else { throw failure }
            default: throw failure
            }
            operands.removeAll(keepingCapacity: true)
        }
        try require(operands.isEmpty && qDepth == 0 && !inText && !path)
    }

    private nonisolated struct Cursor {
        let bytes: [UInt8]
        var index: Int
        let end: Int
        var peek: UInt8? { index < end ? bytes[index] : nil }
        var atEnd: Bool { index == end }

        init(_ bytes: [UInt8], from: Int, to: Int) {
            self.bytes = bytes
            index = from
            end = to
        }

        mutating func byte() throws -> UInt8 {
            guard let peek else { throw failure }
            index += 1
            return peek
        }

        func starts(_ token: String) -> Bool {
            bytes[index..<end].starts(with: token.utf8)
        }

        mutating func take(_ token: String) throws {
            try require(starts(token))
            index += token.utf8.count
        }

        mutating func payload(_ length: Int) throws -> Data {
            try require(length <= end - index)
            let data = Data(bytes[index..<(index + length)])
            index += length
            return data
        }

        static func isSpace(_ byte: UInt8) -> Bool { [9, 10, 12, 13, 32].contains(byte) }
        static func isDelimiter(_ byte: UInt8) -> Bool {
            isSpace(byte) || [37, 40, 41, 47, 60, 62, 91, 93, 123, 125].contains(byte)
        }
        static func isNumberByte(_ byte: UInt8) -> Bool { (48...57).contains(byte) || [43, 45, 46].contains(byte) }

        mutating func space() {
            while let peek, Self.isSpace(peek) { index += 1 }
        }

        mutating func unsigned(width: Int? = nil) throws -> Int {
            let start = index
            while let peek, (48...57).contains(peek), index - start < (width ?? 10) { index += 1 }
            guard index > start, width == nil || index - start == width,
                  let value = Int(String(decoding: bytes[start..<index], as: UTF8.self)) else { throw failure }
            return value
        }

        mutating func word() throws -> String {
            let start = index
            while let peek, !Self.isDelimiter(peek) {
                try require((33...126).contains(peek) && peek != 35)
                index += 1
            }
            try require(index > start)
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }

        mutating func dictionary() throws -> [String: Value] {
            guard case .dictionary(let dict) = try value(depth: 0) else { throw failure }
            return dict
        }

        mutating func value(depth: Int, allowReferences: Bool = true) throws -> Value {
            try require(depth <= 8)
            space()
            if starts("<<") {
                try take("<<")
                var result: [String: Value] = [:]
                space()
                while !starts(">>") {
                    try take("/")
                    let key = try word()
                    try require(result[key] == nil)
                    result[key] = try value(depth: depth + 1)
                    space()
                }
                try take(">>")
                return .dictionary(result)
            }
            if peek == 91 {
                try take("[")
                var values: [Value] = []
                space()
                while peek != 93 {
                    values.append(try value(depth: depth + 1))
                    space()
                }
                try take("]")
                return .list(values)
            }
            if peek == 47 {
                try take("/")
                return .name(try word())
            }
            if peek == 40 { return .bytes(try string()) }
            if peek == 60 { return .bytes(try hexString()) }
            let token = try word()
            let digits = token.utf8.dropFirst(token.first == "+" || token.first == "-" ? 1 : 0)
            try require(digits.contains { (48...57).contains($0) } &&
                digits.allSatisfy { (48...57).contains($0) || $0 == 46 } && digits.filter { $0 == 46 }.count <= 1)
            if allowReferences, let ref = Int(token), (1...15).contains(ref), token == String(ref) {
                let saved = index
                space()
                if starts("0"), index > saved {
                    index += 1
                    let afterZero = index
                    space()
                    if index > afterZero, starts("R") {
                        index += 1
                        try require(peek.map(Self.isDelimiter) ?? true)
                        return .reference(ref)
                    }
                }
                index = saved
            }
            return .number(token)
        }

        mutating func hexString() throws -> Data {
            try take("<")
            var result = Data()
            var high: UInt8? = nil
            while true {
                space()
                let c = try byte()
                if c == 62 {
                    try require(high == nil)
                    return result
                }
                let digit: UInt8
                switch c {
                case 48...57: digit = c - 48
                case 65...70: digit = c - 55
                case 97...102: digit = c - 87
                default: throw failure
                }
                if let upper = high { result.append(upper * 16 + digit); high = nil }
                else { high = digit }
            }
        }

        mutating func string() throws -> Data {
            try take("(")
            var result = Data()
            var depth = 1
            while depth > 0 {
                let c = try byte()
                try require((32...126).contains(c))
                switch c {
                case 40: depth += 1
                case 41: depth -= 1
                case 92:
                    let escaped = try byte()
                    switch escaped {
                    case 40, 41, 92: result.append(escaped)
                    case 98: result.append(8)
                    case 102: result.append(12)
                    case 110: result.append(10)
                    case 114: result.append(13)
                    case 116: result.append(9)
                    case 48...55:
                        var octal = Int(escaped - 48)
                        for _ in 0..<2 {
                            guard let next = peek, (48...55).contains(next) else { break }
                            index += 1
                            octal = octal * 8 + Int(next - 48)
                        }
                        try require(octal <= 255)
                        result.append(UInt8(octal))
                    default: throw failure
                    }
                    continue
                default: break
                }
                if depth > 0 { result.append(c) }
            }
            return result
        }
    }
}
