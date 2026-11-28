import Foundation

/// Closed, case-sensitive grammar. Every token must belong to a production.
nonisolated struct StaticHTMLGrammar {
    typealias Failure = StaticHTMLAdapter.Failure

    enum Scope { case flow, phrasing }
    enum Alignment: String { case left, center, right }

    struct Tag {
        let name: String
        let attributes: [String: String]

        func alignment() throws -> Alignment? {
            guard let style = attributes["style"] else { return nil }
            let whitespace = CharacterSet(charactersIn: " \t\r\n")
            let declaration = style.trimmingCharacters(in: whitespace)
            let value = declaration.hasSuffix(";") ? declaration.dropLast() : declaration[...]
            let fields = value.split(separator: ":", omittingEmptySubsequences: false)
            guard fields.count == 2,
                  fields[0].trimmingCharacters(in: whitespace) == "text-align",
                  let alignment = Alignment(rawValue: fields[1].trimmingCharacters(in: whitespace))
            else { throw Failure.unsupportedHTML }
            return alignment
        }
    }

    enum Node {
        case text(String)
        case element(Tag, [Node])
    }

    private let bytes: [UInt8]
    private var index = 0
    private var nodes = 0
    private let check: () throws -> Void

    init(_ data: Data, check: @escaping () throws -> Void) throws {
        guard !data.isEmpty else { throw Failure.invalidHTML }
        guard data.count <= 256 * 1024 else { throw Failure.resourceLimit }
        guard let source = String(data: data, encoding: .utf8), Self.supportedText(source) else {
            throw Failure.invalidHTML
        }
        bytes = Array(source.utf8)
        self.check = check
    }

    mutating func parse() throws -> [Node] {
        skipSpace()
        if consume("<!doctype html>") { skipSpace() }
        if consume("<html>") {
            skipSpace()
            guard consume("<body>") else { throw Failure.unsupportedHTML }
            let body = try contents(.flow, closing: "body", depth: 0)
            skipSpace()
            guard consume("</html>") else { throw Failure.invalidHTML }
            skipSpace()
            guard index == bytes.count else { throw Failure.invalidHTML }
            return body
        }
        return try contents(.flow, closing: nil, depth: 0)
    }

    private mutating func contents(_ scope: Scope, closing: String?, depth: Int) throws -> [Node] {
        guard depth <= 16 else { throw Failure.resourceLimit }
        var result: [Node] = []
        while index < bytes.count {
            try check()
            if let closing, consume("</\(closing)>") { return result }
            guard nodes < 4096 else { throw Failure.resourceLimit }
            nodes += 1
            if consume("<") {
                let tag = try readTag(scope)
                let children: [Node]
                switch tag.name {
                case "img", "br": children = []
                case "div":
                    children = try contents(.flow, closing: tag.name, depth: depth + 1)
                default:
                    children = try contents(.phrasing, closing: tag.name, depth: depth + 1)
                }
                result.append(.element(tag, children))
            } else {
                result.append(.text(try text(until: 60)))
            }
        }
        guard closing == nil else { throw Failure.invalidHTML }
        return result
    }

    private mutating func readTag(_ scope: Scope) throws -> Tag {
        let name = try nameToken()
        let allowed: Set<String>
        switch name {
        case "div", "p", "h1", "h2", "h3":
            guard scope == .flow else { throw Failure.unsupportedHTML }
            allowed = ["style"]
        case "img" where scope == .flow:
            allowed = ["src", "alt"]
        case "strong", "em", "b", "i", "br":
            allowed = []
        default:
            throw Failure.unsupportedHTML
        }

        var attributes: [String: String] = [:]
        while true {
            let separated = skipSpace()
            if consume(">") { break }
            if name == "img" || name == "br", consume("/>") { break }
            guard separated else { throw Failure.invalidHTML }
            let attribute = try nameToken()
            guard allowed.contains(attribute), attributes[attribute] == nil else {
                throw Failure.unsupportedHTML
            }
            skipSpace()
            guard consume("=") else { throw Failure.invalidHTML }
            skipSpace()
            guard let quote = current, quote == 34 || quote == 39 else { throw Failure.invalidHTML }
            index += 1
            let start = index
            let value = try text(until: quote, attribute: true)
            guard index - start <= 512, current == quote else { throw Failure.invalidHTML }
            index += 1
            if attribute == "src" {
                // Asset identifiers are literal ASCII, with no entity aliases.
                guard value.utf8.elementsEqual(bytes[start..<(index - 1)]),
                      Self.assetFormat(value) != nil else { throw Failure.unsupportedAsset }
            }
            attributes[attribute] = value
        }
        guard name != "img" || attributes["src"] != nil else { throw Failure.unsupportedAsset }
        let tag = Tag(name: name, attributes: attributes)
        _ = try tag.alignment()
        return tag
    }

    enum AssetFormat { case png, jpeg }

    static func assetFormat(_ name: String) -> AssetFormat? {
        guard name.utf8.count <= 192 else { return nil }
        let parts = name.utf8.split(separator: 47, omittingEmptySubsequences: false)
        guard (1...8).contains(parts.count), let leaf = parts.last,
              parts.allSatisfy({ part in
                  (1...64).contains(part.count) && part.first.map(isAlphanumeric) == true &&
                      part.last.map(isAlphanumeric) == true &&
                      part.allSatisfy { isAlphanumeric($0) || $0 == 45 || $0 == 95 || $0 == 46 } &&
                      !String(decoding: part, as: UTF8.self).contains("..")
              }) else { return nil }
        let filename = String(decoding: leaf, as: UTF8.self)
        if filename.hasSuffix(".png") { return .png }
        if filename.hasSuffix(".jpg") || filename.hasSuffix(".jpeg") { return .jpeg }
        return nil
    }

    static func supportedText(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { scalar in
            if [9, 10, 13].contains(scalar.value) { return true }
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .unassigned:
                return false
            default:
                return scalar.value != 0xfffd
            }
        }
    }

    private mutating func text(until delimiter: UInt8, attribute: Bool = false) throws -> String {
        var decoded: [UInt8] = []
        while let byte = current, byte != delimiter {
            if attribute && byte == 60 { throw Failure.invalidHTML }
            if byte == 38 {
                index += 1
                let entity = try nameToken()
                guard consume(";") else { throw Failure.invalidHTML }
                switch entity {
                case "amp": decoded.append(38)
                case "lt": decoded.append(60)
                case "gt": decoded.append(62)
                case "quot": decoded.append(34)
                case "apos": decoded.append(39)
                default: throw Failure.unsupportedHTML
                }
            } else {
                decoded.append(byte)
                index += 1
            }
        }
        return String(decoding: decoded, as: UTF8.self)
    }

    private var current: UInt8? { index < bytes.count ? bytes[index] : nil }

    private mutating func nameToken() throws -> String {
        let start = index
        while let byte = current, (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 {
            index += 1
            guard index - start <= 24 else { throw Failure.unsupportedHTML }
        }
        guard index > start else { throw Failure.invalidHTML }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }

    private mutating func consume(_ token: String) -> Bool {
        guard bytes[index...].starts(with: token.utf8) else { return false }
        index += token.utf8.count
        return true
    }

    @discardableResult
    private mutating func skipSpace() -> Bool {
        let start = index
        while let byte = current, Self.isSpace(byte) { index += 1 }
        return index != start
    }

    static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }

    private static func isAlphanumeric(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte)
    }
}
