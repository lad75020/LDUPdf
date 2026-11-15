import Foundation

/// Small bounded lexical representation used only to classify profile refusals.
/// It is never a general PDF model and cannot authorize bytes by itself.
nonisolated indirect enum RuntimeRasterPDFValue {
    case dictionary([(String, RuntimeRasterPDFValue)])
    case array([RuntimeRasterPDFValue])
    case name(String)
    case atom(String)
    case reference(String, String)
    case forbidden

    func entry(_ name: String) -> RuntimeRasterPDFValue? {
        guard case .dictionary(let entries) = self else { return nil }
        return entries.first { $0.0 == name }?.1
    }
}

nonisolated struct RuntimeRasterPDFObject {
    let offset: Int
    let dictionaryRange: Range<Int>
    let value: RuntimeRasterPDFValue
    let pixelsOrContent: Range<Int>?
    let forbiddenLexeme: Bool
}

nonisolated struct RuntimeRasterPDFWire {
    let objects: [RuntimeRasterPDFObject]
    let trailer: RuntimeRasterPDFValue
    let trailerRange: Range<Int>
    let forbiddenTrailerLexeme: Bool
    let xrefSize: Int
    let accountedByteCount: Int
}

nonisolated struct RuntimeRasterPDFScanner {
    typealias Failure = RuntimeRasterVerificationError
    let bytes: UnsafeRawBufferPointer
    let limits: RuntimeRasterLimits
    private var position = 0
    private var sinceCheck = 0
    private var nodes = 0
    private var forbiddenLexeme = false

    init(bytes: UnsafeRawBufferPointer, limits: RuntimeRasterLimits) {
        self.bytes = bytes
        self.limits = limits
    }

    mutating func read(safePoint: () throws -> Void) throws -> RuntimeRasterPDFWire {
        guard matches("%PDF-") else { throw Failure.invalidPDF }
        guard matches("%PDF-1.4\n") else { throw Failure.unsupportedStructure }
        try take("%PDF-1.4\n", safePoint: safePoint)
        var objects: [RuntimeRasterPDFObject] = []
        while !matches("xref\n") {
            guard position < bytes.count else { throw Failure.invalidPDF }
            guard isDigit(bytes[position]) else { throw Failure.unaccountedBytes }
            guard objects.count < limits.maximumObjects else { throw Failure.resourceLimit }
            let offset = position
            let identifier = try unsigned(try token(safePoint: safePoint))
            guard identifier == objects.count + 1 else { throw Failure.xrefMismatch }
            try take(" 0 obj\n", safePoint: safePoint, failure: .xrefMismatch)
            forbiddenLexeme = false
            let begin = position
            let value = try value(depth: 0, trailer: false, safePoint: safePoint)
            let dictionaryRange = begin..<position
            var payload: Range<Int>?
            if matches("\nstream\n") {
                guard let lengthValue = value.entry("Length"), case .atom(let text) = lengthValue else {
                    throw Failure.invalidPDF
                }
                let length = try unsigned(text)
                guard length <= limits.maximumStreamBytes else { throw Failure.resourceLimit }
                try take("\nstream\n", safePoint: safePoint)
                guard length <= bytes.count - position else { throw Failure.invalidPDF }
                let end = position + length // subtraction guard proves representability.
                payload = position..<end
                try advance(length, safePoint: safePoint)
                try take("\nendstream", safePoint: safePoint)
            }
            try take("\nendobj\n", safePoint: safePoint)
            objects.append(RuntimeRasterPDFObject(offset: offset, dictionaryRange: dictionaryRange,
                value: value, pixelsOrContent: payload, forbiddenLexeme: forbiddenLexeme))
        }
        let xrefOffset = position
        try take("xref\n0 ", safePoint: safePoint, failure: .xrefMismatch)
        let size = try unsigned(try token(safePoint: safePoint), failure: .xrefMismatch)
        guard size > 0 else { throw Failure.xrefMismatch }
        guard size <= limits.maximumObjects + 1 else { throw Failure.resourceLimit }
        try take("\n0000000000 65535 f \n", safePoint: safePoint, failure: .xrefMismatch)
        for index in 1..<size {
            guard index <= objects.count else { throw Failure.xrefMismatch }
            let offset = String(objects[index - 1].offset)
            let entry = String(repeating: "0", count: 10 - offset.count) + offset + " 00000 n \n"
            try take(entry, safePoint: safePoint, failure: .xrefMismatch)
        }
        // A physical object not present in the xref is an unaccounted gap.
        guard size == objects.count + 1 else { throw Failure.unaccountedBytes }
        try take("trailer\n", safePoint: safePoint, failure: .xrefMismatch)
        forbiddenLexeme = false
        let trailerStart = position
        let trailer = try value(depth: 0, trailer: true, safePoint: safePoint)
        let trailerRange = trailerStart..<position
        guard let sizeValue = trailer.entry("Size"), case .atom(let sizeToken) = sizeValue else {
            throw Failure.xrefMismatch
        }
        let trailerSize = try unsigned(sizeToken, failure: .xrefMismatch)
        guard trailerSize <= limits.maximumObjects + 1 else { throw Failure.resourceLimit }
        guard trailerSize == size else { throw Failure.xrefMismatch }
        try take("\nstartxref\n", safePoint: safePoint)
        let start = try unsigned(try token(safePoint: safePoint), failure: .xrefMismatch)
        guard start == xrefOffset else { throw Failure.xrefMismatch }
        try take("\n%%EOF\n", safePoint: safePoint)
        guard position == bytes.count else { throw Failure.unaccountedBytes }
        try safePoint()
        return RuntimeRasterPDFWire(objects: objects, trailer: trailer, trailerRange: trailerRange,
            forbiddenTrailerLexeme: forbiddenLexeme, xrefSize: size, accountedByteCount: position)
    }

    private mutating func value(depth: Int, trailer: Bool,
                                safePoint: () throws -> Void) throws -> RuntimeRasterPDFValue {
        try whitespace(safePoint: safePoint)
        nodes += 1
        // The accepted inventory needs fewer than 6,000 nodes even at 64 pages.
        // This bounds hostile metadata allocations independently of stream bytes.
        guard nodes <= 16_384 else { throw Failure.resourceLimit }
        guard position < bytes.count else { throw Failure.invalidPDF }
        if matches("<<") {
            guard depth < limits.maximumNestingDepth else { throw Failure.resourceLimit }
            try take("<<", safePoint: safePoint)
            var entries: [(String, RuntimeRasterPDFValue)] = []
            var keys = Set<String>()
            while true {
                try whitespace(safePoint: safePoint)
                if matches(">>") {
                    try take(">>", safePoint: safePoint)
                    return .dictionary(entries)
                }
                guard matches("/") else { throw Failure.invalidPDF }
                let key = try name(safePoint: safePoint)
                guard keys.insert(key).inserted else {
                    throw trailer ? Failure.unsupportedStructure : Failure.invalidPDF
                }
                guard entries.count < 32 else { throw Failure.resourceLimit }
                let item = try value(depth: depth + 1, trailer: trailer, safePoint: safePoint)
                entries.append((key, item))
            }
        }
        if matches("[") {
            guard depth < limits.maximumNestingDepth else { throw Failure.resourceLimit }
            try take("[", safePoint: safePoint)
            var values: [RuntimeRasterPDFValue] = []
            while true {
                try whitespace(safePoint: safePoint)
                if matches("]") {
                    try take("]", safePoint: safePoint)
                    return .array(values)
                }
                guard values.count < RuntimeRasterLimits.hardMaximum.maximumObjects else {
                    throw Failure.resourceLimit
                }
                values.append(try value(depth: depth + 1, trailer: trailer, safePoint: safePoint))
            }
        }
        if matches("/") { return .name(try name(safePoint: safePoint)) }
        if matches("(") {
            try forbiddenString(depth: depth, safePoint: safePoint)
            return .forbidden
        }
        if matches("<") {
            try take("<", safePoint: safePoint)
            let start = position
            while position < bytes.count, !matches(">") {
                guard position - start < limits.maximumTokenBytes else { throw Failure.resourceLimit }
                try advance(1, safePoint: safePoint)
            }
            try take(">", safePoint: safePoint)
            return .forbidden
        }
        let first = try token(safePoint: safePoint)
        // Look ahead only for the finite `unsigned unsigned R` reference grammar.
        // No thrown error is caught: safePoint failures always leave immediately.
        if Self.isUnsigned(first) {
            let saved = position
            try whitespace(safePoint: safePoint)
            if position < bytes.count, isDigit(bytes[position]) {
                let second = try token(safePoint: safePoint)
                try whitespace(safePoint: safePoint)
                if Self.isUnsigned(second), matches("R"),
                   position + 1 == bytes.count || isDelimiter(bytes[position + 1]) {
                    try take("R", safePoint: safePoint)
                    return .reference(first, second)
                }
            }
            position = saved
        }
        return .atom(first)
    }

    private mutating func name(safePoint: () throws -> Void) throws -> String {
        try take("/", safePoint: safePoint)
        let result = try token(safePoint: safePoint)
        guard !result.contains("#") else { throw Failure.invalidPDF }
        return result
    }

    private mutating func forbiddenString(depth: Int, safePoint: () throws -> Void) throws {
        try take("(", safePoint: safePoint)
        var nesting = 1
        let start = position
        while nesting > 0 {
            guard position < bytes.count else { throw Failure.invalidPDF }
            guard position - start <= limits.maximumTokenBytes else { throw Failure.resourceLimit }
            let byte = bytes[position]
            try advance(1, safePoint: safePoint)
            if byte == 92 {
                guard position < bytes.count else { throw Failure.invalidPDF }
                try advance(1, safePoint: safePoint)
            } else if byte == 40 {
                nesting += 1
                guard depth + nesting <= limits.maximumNestingDepth else { throw Failure.resourceLimit }
            } else if byte == 41 { nesting -= 1 }
        }
    }

    private mutating func whitespace(safePoint: () throws -> Void) throws {
        let begin = position
        while position < bytes.count {
            guard position - begin <= 16_384 else { throw Failure.resourceLimit }
            let byte = bytes[position]
            if byte == 0 || byte == 9 || byte == 10 || byte == 12 || byte == 13 || byte == 32 {
                try advance(1, safePoint: safePoint)
            } else if byte == 37 {
                forbiddenLexeme = true
                while position < bytes.count, bytes[position] != 10, bytes[position] != 13 {
                    guard position - begin <= 16_384 else { throw Failure.resourceLimit }
                    try advance(1, safePoint: safePoint)
                }
            } else { return }
        }
    }

    private mutating func token(safePoint: () throws -> Void) throws -> String {
        let start = position
        while position < bytes.count, !isDelimiter(bytes[position]) {
            guard position - start < limits.maximumTokenBytes else { throw Failure.resourceLimit }
            guard bytes[position] >= 33, bytes[position] <= 126 else { throw Failure.invalidPDF }
            try advance(1, safePoint: safePoint)
        }
        guard position > start else { throw Failure.invalidPDF }
        return String(decoding: bytes[start..<position], as: UTF8.self)
    }

    private func isDigit(_ value: UInt8) -> Bool { value >= 48 && value <= 57 }

    private func isDelimiter(_ value: UInt8) -> Bool {
        value == 0 || value == 9 || value == 10 || value == 12 || value == 13 || value == 32 ||
        value == 40 || value == 41 || value == 60 || value == 62 || value == 91 || value == 93 ||
        value == 47 || value == 37
    }

    private func matches(_ text: String) -> Bool {
        let pattern = text.utf8
        guard pattern.count <= bytes.count - position else { return false }
        for (index, byte) in pattern.enumerated() where bytes[position + index] != byte { return false }
        return true
    }

    private mutating func take(_ text: String, safePoint: () throws -> Void,
                               failure: Failure = .invalidPDF) throws {
        guard matches(text) else { throw failure }
        try advance(text.utf8.count, safePoint: safePoint)
    }

    private mutating func advance(_ amount: Int, safePoint: () throws -> Void) throws {
        guard amount >= 0, amount <= bytes.count - position else { throw Failure.invalidPDF }
        var remaining = amount
        while remaining > 0 {
            let count = min(remaining, 16_384 - sinceCheck)
            position += count
            remaining -= count
            sinceCheck += count
            if sinceCheck == 16_384 {
                try safePoint()
                sinceCheck = 0
            }
        }
    }

    private func unsigned(_ text: String, failure: Failure = .invalidPDF) throws -> Int {
        guard Self.isUnsigned(text), let value = Int(text) else { throw failure }
        return value
    }

    static func isUnsigned(_ text: String) -> Bool {
        let bytes = text.utf8
        guard !bytes.isEmpty, bytes.count == 1 || bytes.first != 48 else { return false }
        return bytes.allSatisfy { $0 >= 48 && $0 <= 57 }
    }
}
