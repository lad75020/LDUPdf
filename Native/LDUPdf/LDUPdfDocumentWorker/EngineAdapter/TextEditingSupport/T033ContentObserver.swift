import CoreGraphics
import Foundation

/// Independent bounded observer of decoded PDF operators. This is deliberately
/// narrower than PDFium. It never uses a producer inventory, object pointer or
/// producer ToUnicode as the expectation for retained content. Unsupported
/// operators fail closed; there is no rewriting/normalization of candidate bytes.
nonisolated enum T033ContentObserver {
    enum Token: Equatable {
        case number(Double), name(String), bytes(Data), array([Token]), dictionary([String: Token]), op(String)
    }
    struct Paint: Equatable {
        let kind: String
        let values: [Double]
        let resource: String
        let payload: [Token]
    }
    struct TextShow: Equatable {
        let font: String
        let size: Double
        let matrix: [Double]
        let color: [Double]
        let payload: [Token]
        var actualText: Data? = nil
    }
    enum Mark: Equatable { case text(TextShow), paint(Paint) }
    struct Page: Equatable { var text: [TextShow] = []; var paint: [Paint] = []; var order: [Mark] = [] }
    struct State {
        var matrix = [1.0, 0, 0, 1, 0, 0]
        var color = [0.0, 0, 0], stroke = [0.0, 0, 0]
        var font = "", size = 0.0, width = 1.0
        var cap = 0.0, join = 0.0, miter = 10.0
    }
    static func content(_ page: CGPDFPage, requireTransportKeys: Bool = false) throws -> Data {
        guard let dictionary = page.dictionary else { throw OperationError(code: .invalidPDF) }
        var object: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dictionary, "Contents", &object), let object else { return Data() }
        var stream: CGPDFStreamRef?, array: CGPDFArrayRef?, streams: [CGPDFStreamRef] = []
        if CGPDFObjectGetValue(object, .stream, &stream), let stream { streams.append(stream) }
        else if CGPDFObjectGetValue(object, .array, &array), let array {
            guard CGPDFArrayGetCount(array) <= 32 else { throw OperationError(code: .resourceLimit) }
            for i in 0..<CGPDFArrayGetCount(array) {
                var item: CGPDFStreamRef?
                guard CGPDFArrayGetStream(array, i, &item), let item else { throw OperationError(code: .unsupportedContent) }
                streams.append(item)
            }
        } else { throw OperationError(code: .unsupportedContent) }
        var data = Data()
        for stream in streams {
            if requireTransportKeys {
                guard let dictionary = CGPDFStreamGetDictionary(stream) else { throw OperationError(code: .unsupportedContent) }
                var admitted = true
                withUnsafeMutablePointer(to: &admitted) { pointer in
                    CGPDFDictionaryApplyFunction(dictionary, { key, _, context in
                        guard let context else { return }
                        if !["Length", "Filter", "DecodeParms"].contains(String(cString: key)) {
                            context.assumingMemoryBound(to: Bool.self).pointee = false
                        }
                    }, pointer)
                }
                guard admitted else { throw OperationError(code: .unsupportedContent) }
            }
            var format = CGPDFDataFormat.raw
            guard let copied = CGPDFStreamCopyData(stream, &format), format == .raw else { throw OperationError(code: .unsupportedContent) }
            guard CFDataGetLength(copied) <= 2_097_152 - data.count else { throw OperationError(code: .resourceLimit) }
            data.append(copied as Data); data.append(10)
        }
        return data
    }
    static func tokens(_ bytes: Data) throws -> [Token] {
        var lexer = Lexer(bytes: Array(bytes)), result: [Token] = []
        while let token = try lexer.next() {
            guard result.count < 100_000 else { throw OperationError(code: .resourceLimit) }
            result.append(token)
        }
        return result
    }
    static func observe(_ page: CGPDFPage, safePoint: () throws -> Void, allowImageIdentityGraphics: Bool = false,
                        allowGeneratedActualText: Bool = false) throws -> Page {
        var lexer = Lexer(bytes: Array(try content(page)))
        var state = State(), stack: [State] = [], operands: [Token] = [], result = Page()
        var text = false, showed = false, tm = [1.0, 0, 0, 1, 0, 0], path: [Double] = []
        var count = 0
        var actualText: Data?, markedStart: Int?
        while let token = try lexer.next() {
            try safePoint(); count += 1
            guard count <= 100_000 else { throw OperationError(code: .resourceLimit) }
            guard case .op(let op) = token else {
                guard operands.count < 8 else { throw OperationError(code: .unsupportedContent) }
                operands.append(token); continue
            }
            func numbers(_ n: Int) throws -> [Double] {
                guard operands.count == n else { throw OperationError(code: .unsupportedContent) }
                return try operands.map { t in
                    guard case .number(let x) = t, x.isFinite, abs(x) <= 100_000 else { throw OperationError(code: .unsupportedContent) }
                    return x
                }
            }
            func zero() throws { guard operands.isEmpty else { throw OperationError(code: .unsupportedContent) } }
            switch op {
            case "BDC" where allowGeneratedActualText:
                guard !text, actualText == nil, path.isEmpty, operands.count == 2,
                      operands[0] == .name("LDUPdfT033Logical"), case .dictionary(let fields) = operands[1],
                      fields.count == 1, let value = fields["ActualText"], case .bytes(let bytes) = value,
                      bytes.count >= 4, bytes.count <= 8194, bytes.count % 2 == 0,
                      bytes.starts(with: [0xfe, 0xff]),
                      let logical = String(data: bytes.dropFirst(2), encoding: .utf16BigEndian),
                      logical.data(using: .utf16BigEndian) == bytes.dropFirst(2) else { throw OperationError(code: .unsupportedContent) }
                actualText = bytes; markedStart = result.order.count
            case "EMC" where allowGeneratedActualText:
                guard !text, actualText != nil, let start = markedStart, result.order.count == start + 1,
                      case .text = result.order[start] else { throw OperationError(code: .unsupportedContent) }
                actualText = nil; markedStart = nil
            case "gs" where allowImageIdentityGraphics:
                guard !text, operands.count == 1, case .name(let name) = operands[0], let dictionary = page.dictionary else { throw OperationError(code: .unsupportedContent) }
                var resources: CGPDFDictionaryRef?, states: CGPDFDictionaryRef?, entry: CGPDFDictionaryRef?
                guard CGPDFDictionaryGetDictionary(dictionary,"Resources",&resources), let resources,
                      CGPDFDictionaryGetDictionary(resources,"ExtGState",&states), let states,
                      CGPDFDictionaryGetDictionary(states,name,&entry), let entry else { throw OperationError(code: .unsupportedContent) }
                var keys = Set<String>()
                withUnsafeMutablePointer(to: &keys) { pointer in
                    CGPDFDictionaryApplyFunction(entry, { key,_,context in
                        guard let context else { return }
                        let pointer=context.assumingMemoryBound(to:Set<String>.self)
                        if pointer.pointee.count <= 16 { pointer.pointee.insert(String(cString:key)) }
                    }, pointer)
                }
                guard keys.isSubset(of:["Type","BM","CA","ca"]) else { throw OperationError(code: .unsupportedContent) }
                for key in ["CA","ca"] where keys.contains(key) {
                    var value: CGPDFReal = 0
                    guard CGPDFDictionaryGetNumber(entry,key,&value), value == 1 else { throw OperationError(code: .unsupportedContent) }
                }
                for (key,expected) in [("Type","ExtGState"),("BM","Normal")] where keys.contains(key) {
                    var name: UnsafePointer<CChar>?
                    guard CGPDFDictionaryGetName(entry,key,&name), let name, String(cString:name) == expected else { throw OperationError(code: .unsupportedContent) }
                }
            case "q": try zero(); guard !text, stack.count < 64 else { throw OperationError(code: .unsupportedContent) }; stack.append(state)
            case "Q":
                try zero(); guard !text, let restored = stack.popLast() else { throw OperationError(code: .unsupportedContent) }; state = restored
            case "cm": state.matrix = multiply(state.matrix, try numbers(6))
            case "BT": try zero(); guard !text else { throw OperationError(code: .unsupportedContent) }; text = true; showed = false; tm = [1,0,0,1,0,0]
            case "ET": try zero(); guard text else { throw OperationError(code: .unsupportedContent) }; text = false
            case "Tf":
                guard text, operands.count == 2, case .name(let name) = operands[0], case .number(let size) = operands[1], size > 0, size <= 1296 else {
                    throw OperationError(code: .unsupportedContent)
                }; state.font = name; state.size = size
            case "Tm": guard text else { throw OperationError(code: .unsupportedContent) }; tm = try numbers(6)
            case "Td", "TD":
                guard text, !showed else { throw OperationError(code: .unsupportedContent) }
                let n = try numbers(2); tm = multiply(tm, [1,0,0,1,n[0],n[1]])
            case "Tc", "Tw", "Ts", "TL", "Tr":
                guard try numbers(1) == [0] else { throw OperationError(code: .unsupportedContent) }
            case "Tz": guard try numbers(1) == [100] else { throw OperationError(code: .unsupportedContent) }
            case "Tj", "TJ":
                guard text, !showed, !state.font.isEmpty, operands.count == 1 else { throw OperationError(code: .unsupportedContent) }
                let payload: [Token]
                if op == "Tj", case .bytes(let data) = operands[0] { payload = [.bytes(data)] }
                else if op == "TJ", case .array(let values) = operands[0] {
                    payload = try normalizedShow(values)
                } else { throw OperationError(code: .unsupportedContent) }
                result.text.append(.init(font: state.font, size: state.size, matrix: multiply(state.matrix, tm), color: state.color, payload: payload, actualText: actualText))
                result.order.append(.text(result.text.last!))
                showed = true
            case "g", "G":
                let n = try numbers(1); guard (0...1).contains(n[0]) else { throw OperationError(code: .unsupportedContent) }
                if op == "g" { state.color = [n[0],n[0],n[0]] } else { state.stroke = [n[0],n[0],n[0]] }
            case "rg", "RG":
                let n = try numbers(3); guard n.allSatisfy({ (0...1).contains($0) }) else { throw OperationError(code: .unsupportedContent) }
                if op == "rg" { state.color = n } else { state.stroke = n }
            case "w": state.width = try numbers(1)[0]
            case "J": state.cap = try numbers(1)[0]
            case "j": state.join = try numbers(1)[0]
            case "M": state.miter = try numbers(1)[0]
            case "m", "l", "c", "v", "y", "re":
                guard !text else { throw OperationError(code: .unsupportedContent) }
                let arity = ["m":2,"l":2,"c":6,"v":4,"y":4,"re":4][op]!
                path.append(Double(["m","l","c","v","y","re"].firstIndex(of: op)!)); path += try numbers(arity)
            case "h": try zero(); path.append(6)
            case "f", "F", "f*", "S", "s", "B", "B*", "b", "b*", "n":
                try zero(); guard !text else { throw OperationError(code: .unsupportedContent) }
                if op != "n" { result.paint.append(.init(kind: op == "F" ? "f" : op,
                    values: state.matrix + state.color + state.stroke + [state.width,state.cap,state.join,state.miter] + path, resource: "", payload: [])); result.order.append(.paint(result.paint.last!)) }
                path = []
            case "Do":
                guard !text, operands.count == 1, case .name(let resource) = operands[0] else { throw OperationError(code: .unsupportedContent) }
                result.paint.append(.init(kind: "Do", values: state.matrix, resource: resource, payload: [])); result.order.append(.paint(result.paint.last!))
            default:
                // Clipping, marked content, inline images, patterns, shadings,
                // graphics-state dictionaries and unknown syntax are not erased.
                throw OperationError(code: .unsupportedContent)
            }
            operands = []
        }
        guard !text, stack.isEmpty, path.isEmpty, operands.isEmpty, actualText == nil else { throw OperationError(code: .unsupportedContent) }
        return result
    }
    private static func normalizedShow(_ values: [Token]) throws -> [Token] {
        // Only equivalent concatenated strings and zero kerning collapse. Every
        // nonzero spacing adjustment remains observable in the exact record.
        var result: [Token] = [], data = Data()
        for value in values {
            switch value {
            case .bytes(let bytes): data.append(bytes)
            case .number(let x) where x == 0: break
            case .number(let x) where x.isFinite && abs(x) <= 100_000:
                if !data.isEmpty { result.append(.bytes(data)); data = Data() }; result.append(.number(x))
            default: throw OperationError(code: .unsupportedContent)
            }
        }
        if !data.isEmpty { result.append(.bytes(data)) }
        guard !result.isEmpty else { throw OperationError(code: .unsupportedContent) }; return result
    }
    private static func multiply(_ a: [Double], _ b: [Double]) -> [Double] {
        [a[0]*b[0]+a[2]*b[1],a[1]*b[0]+a[3]*b[1],a[0]*b[2]+a[2]*b[3],a[1]*b[2]+a[3]*b[3],a[0]*b[4]+a[2]*b[5]+a[4],a[1]*b[4]+a[3]*b[5]+a[5]]
    }
    private struct Lexer {
        let bytes: [UInt8]; var i = 0
        mutating func skip() {
            while i < bytes.count {
                if [0,9,10,12,13,32].contains(bytes[i]) { i += 1 }
                else if bytes[i] == 37 { while i < bytes.count && bytes[i] != 10 && bytes[i] != 13 { i += 1 } }
                else { break }
            }
        }
        mutating func next(depth: Int = 0) throws -> Token? {
            skip(); guard i < bytes.count else { return nil }
            guard depth <= 8 else { throw OperationError(code: .resourceLimit) }
            let b = bytes[i]; i += 1
            if b == 40 {
                var data = Data(), nesting = 1
                while i < bytes.count {
                    let c = bytes[i]; i += 1
                    if c == 92 {
                        guard i < bytes.count else { throw OperationError(code: .unsupportedContent) }
                        let escaped = bytes[i]; i += 1
                        if escaped == 13 || escaped == 10 { if escaped == 13 && i < bytes.count && bytes[i] == 10 { i += 1 }; continue }
                        if (48...55).contains(escaped) {
                            var v = Int(escaped-48), n = 1
                            while n < 3 && i < bytes.count && (48...55).contains(bytes[i]) { v = v*8+Int(bytes[i]-48); i += 1; n += 1 }
                            data.append(UInt8(truncatingIfNeeded: v))
                        } else { data.append([110:10,114:13,116:9,98:8,102:12][escaped] ?? escaped) }
                    } else if c == 40 { nesting += 1; guard nesting <= 16 else { throw OperationError(code: .resourceLimit) }; data.append(c) }
                    else if c == 41 { nesting -= 1; if nesting == 0 { return .bytes(data) }; data.append(c) }
                    else if c == 13 { data.append(10); if i < bytes.count && bytes[i] == 10 { i += 1 } }
                    else { data.append(c) }
                    guard data.count <= 65536 else { throw OperationError(code: .resourceLimit) }
                }; throw OperationError(code: .unsupportedContent)
            }
            if b == 60 {
                if i < bytes.count && bytes[i] == 60 {
                    i += 1; var fields: [String: Token] = [:]
                    while true {
                        skip(); guard i + 1 < bytes.count else { throw OperationError(code: .unsupportedContent) }
                        if bytes[i] == 62 && bytes[i+1] == 62 { i += 2; return .dictionary(fields) }
                        guard fields.count < 8, let key = try next(depth: depth+1), case .name(let name) = key,
                              let value = try next(depth: depth+1), fields.updateValue(value, forKey: name) == nil else {
                            throw OperationError(code: .unsupportedContent)
                        }
                    }
                }
                var digits: [UInt8] = []
                while i < bytes.count && bytes[i] != 62 {
                    let c = bytes[i]; i += 1
                    if [0,9,10,12,13,32].contains(c) { continue }
                    guard let v = hex(c), digits.count < 131072 else { throw OperationError(code: .unsupportedContent) }; digits.append(v)
                }
                guard i < bytes.count else { throw OperationError(code: .unsupportedContent) }; i += 1
                if digits.count % 2 != 0 { digits.append(0) }
                return .bytes(Data(stride(from: 0, to: digits.count, by: 2).map { digits[$0]*16+digits[$0+1] }))
            }
            if b == 91 {
                var values: [Token] = []
                while true {
                    skip(); guard i < bytes.count else { throw OperationError(code: .unsupportedContent) }
                    if bytes[i] == 93 { i += 1; return .array(values) }
                    guard values.count < 8192, let value = try next(depth: depth+1) else { throw OperationError(code: .resourceLimit) }; values.append(value)
                }
            }
            let name = b == 47
            let start = name ? i : i-1
            while i < bytes.count && ![0,9,10,12,13,32,40,41,60,62,91,93,47,37].contains(bytes[i]) { i += 1 }
            guard i > start else { throw OperationError(code: .unsupportedContent) }
            let raw = Array(bytes[start..<i]); guard raw.count <= 256 else { throw OperationError(code: .resourceLimit) }
            if name {
                var decoded: [UInt8] = [], n = 0
                while n < raw.count {
                    if raw[n] == 35 {
                        guard n+2 < raw.count, let a = hex(raw[n+1]), let b = hex(raw[n+2]) else { throw OperationError(code: .unsupportedContent) }
                        decoded.append(a*16+b); n += 3
                    } else { decoded.append(raw[n]); n += 1 }
                }
                guard let value = String(bytes: decoded, encoding: .utf8) else { throw OperationError(code: .unsupportedContent) }; return .name(value)
            }
            let atom = String(decoding: raw, as: UTF8.self)
            if let value = Double(atom) {
                guard value.isFinite, !atom.contains("e"), !atom.contains("E") else { throw OperationError(code: .unsupportedContent) }
                return .number(value)
            }
            return .op(atom)
        }
        private func hex(_ c: UInt8) -> UInt8? {
            if (48...57).contains(c) { return c-48 }; if (65...70).contains(c) { return c-55 }; if (97...102).contains(c) { return c-87 }; return nil
        }
    }
}
