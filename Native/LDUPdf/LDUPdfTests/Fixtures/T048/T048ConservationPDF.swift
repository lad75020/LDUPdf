import Foundation
import XCTest

/// TEST-ONLY surgery on the finite classic-xref canaries, including actual raw
/// PDFium output. Uses physical xref offsets, never scans compressed payloads
/// for objects. This is neither a production parser nor a success oracle.
nonisolated struct T048ConservationPDF {
    var objects: [Int: Data]
    var trailer: String
    let root: Int

    init(_ bytes: Data) throws {
        guard let end = bytes.range(of: Data("startxref".utf8), options: .backwards),
              let suffix = String(data: bytes[end.upperBound...], encoding: .ascii),
              let token = suffix.split(whereSeparator: { $0.isWhitespace }).first,
              let at = Int(token), at > 0, at < end.lowerBound,
              let table = String(data: bytes[at..<end.lowerBound], encoding: .ascii),
              let marker = table.range(of: "trailer") else { throw Self.invalid() }
        let tokens = table[..<marker.lowerBound].split(whereSeparator: { $0.isWhitespace })
        guard tokens.first == "xref" else { throw Self.invalid() }
        var offsets: [Int: Int] = [:], cursor = 1
        while cursor < tokens.count {
            guard cursor + 1 < tokens.count, let first = Int(tokens[cursor]), let count = Int(tokens[cursor + 1]),
                  first >= 0, count > 0, count <= 20_000, cursor + 2 + count * 3 <= tokens.count else { throw Self.invalid() }
            cursor += 2
            for i in 0..<count {
                guard let offset = Int(tokens[cursor]), let generation = Int(tokens[cursor + 1]) else { throw Self.invalid() }
                let flag = tokens[cursor + 2]; cursor += 3
                if flag == "n" {
                    guard generation == 0, offset > 0, offset < at, offsets[first + i] == nil else { throw Self.invalid() }
                    offsets[first + i] = offset
                } else if flag != "f" { throw Self.invalid() }
            }
        }
        let ordered = offsets.sorted { $0.value < $1.value }
        var objects: [Int: Data] = [:]
        for (index, entry) in ordered.enumerated() {
            let limit = index + 1 < ordered.count ? ordered[index + 1].value : at
            let header = Data("\(entry.key) 0 obj".utf8)
            guard limit > entry.value, bytes[entry.value..<limit].starts(with: header) else { throw Self.invalid() }
            let fragment = Data(bytes[(entry.value + header.count)..<limit])
            guard let finish = fragment.range(of: Data("endobj".utf8), options: .backwards),
                  fragment[finish.upperBound...].allSatisfy({ [9, 10, 13, 32].contains($0) }) else { throw Self.invalid() }
            objects[entry.key] = Data(fragment[..<finish.lowerBound])
        }
        self.objects = objects
        trailer = String(table[marker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        root = try Self.reference("Root", in: Data(trailer.utf8))
    }

    func pdf() throws -> Data {
        var result = Data("%PDF-1.7\n".utf8), offsets: [Int: Int] = [:]
        for id in objects.keys.sorted() {
            offsets[id] = result.count; result.append(Data("\(id) 0 obj\n".utf8))
            result.append(try XCTUnwrap(objects[id])); result.append(Data("\nendobj\n".utf8))
        }
        let at = result.count
        result.append(Data("xref\n0 1\n0000000000 65535 f \n".utf8))
        // Sparse sections are deliberate intermediate-proof controls. If the
        // input was dense, the output remains dense in ID membership as well.
        for id in offsets.keys.sorted() {
            result.append(Data("\(id) 1\n".utf8))
            result.append(Data(String(format: "%010d 00000 n \n", try XCTUnwrap(offsets[id])).utf8))
        }
        let size = (objects.keys.max() ?? 0) + 1
        let updated = try Self.replacing("/Size\\s*\\d+", in: trailer, with: "/Size \(size)")
        result.append(Data("trailer\n\(updated)\nstartxref\n\(at)\n%%EOF\n".utf8)); return result
    }

    var pages: [Int] {
        get throws {
            let tree = try Self.reference("Pages", in: XCTUnwrap(objects[root]))
            let body = try Self.ascii(XCTUnwrap(objects[tree]))
            let kids = try Self.capture("/Kids\\s*\\[([^]]*)\\]", in: body)
            let regex = try NSRegularExpression(pattern: "(\\d+)\\s+0\\s+R")
            return try regex.matches(in: kids, range: NSRange(kids.startIndex..., in: kids)).map {
                try XCTUnwrap(Int((kids as NSString).substring(with: $0.range(at: 1))))
            }
        }
    }
    mutating func setPages(_ ids: [Int]) throws {
        let tree = try Self.reference("Pages", in: XCTUnwrap(objects[root]))
        var body = try Self.ascii(XCTUnwrap(objects[tree]))
        body = try Self.replacing("/Kids\\s*\\[[^]]*\\]", in: body, with: "/Kids [" + ids.map { "\($0) 0 R" }.joined(separator: " ") + "]")
        body = try Self.replacing("/Count\\s*\\d+", in: body, with: "/Count \(ids.count)")
        objects[tree] = Data(body.utf8)
    }
    mutating func replace(_ pattern: String, object: Int, with value: String) throws {
        objects[object] = Data(try Self.replacing(pattern, in: Self.ascii(XCTUnwrap(objects[object])), with: value).utf8)
    }
    func reference(_ name: String, object: Int) throws -> Int {
        try Self.reference(name, in: XCTUnwrap(objects[object]))
    }
    mutating func cloneFont(on page: Int) throws {
        let font = try reference("F1", object: page), fresh = (objects.keys.max() ?? 0) + 1
        objects[fresh] = try XCTUnwrap(objects[font])
        try replace("/F1\\s*\\d+\\s+0\\s+R", object: page, with: "/F1 \(fresh) 0 R")
    }
    mutating func addIDs() throws {
        guard !trailer.contains("/ID") else { throw Self.invalid() }
        guard let end = trailer.range(of: ">>", options: .backwards) else { throw Self.invalid() }
        trailer.insert(contentsOf: " /ID [<00112233><44556677>] ", at: end.lowerBound)
    }
    var info: Int { get throws { try Self.reference("Info", in: Data(trailer.utf8)) } }
    var infoNumber: String {
        get throws { try Self.capture("/Number\\s*([^\\s<>()\\[\\]/%]+)", in: Self.ascii(XCTUnwrap(objects[info]))) }
    }
    mutating func setInfoNumber(_ token: String) throws {
        try replace("/Number\\s*[^\\s<>()\\[\\]/%]+", object: info, with: "/Number " + token)
    }
    mutating func appendDictionaryEntry(_ entry: String, object: Int) throws {
        try replace(">>\\s*$", object: object, with: " " + entry + " >>")
    }
    mutating func addResourceEntry(_ entry: String, on page: Int) throws {
        // These finite fixtures have an inline Resources dictionary. Refuse a
        // different representation instead of guessing at nested dictionaries.
        try replace("/Resources\\s*<<", object: page, with: "/Resources << " + entry + " ")
    }
    mutating func shareInfoNumberWithResources(_ token: String, on page: Int) throws {
        let fresh = (objects.keys.max() ?? 0) + 1
        objects[fresh] = Data(token.utf8)
        try setInfoNumber("\(fresh) 0 R")
        try addResourceEntry("/ProofNumber \(fresh) 0 R", on: page)
    }
    mutating func setInfoAliases(distinct: Bool, token: String) throws {
        let left = (objects.keys.max() ?? 0) + 1, right = left + (distinct ? 1 : 0)
        objects[left] = Data("<< /Number \(token) >>".utf8)
        if distinct { objects[right] = objects[left] }
        objects[try info] = Data("<< /Private << /Left \(left) 0 R /Right \(right) 0 R >> >>".utf8)
    }
    mutating func cloneContents(on page: Int) throws {
        let stream = try reference("Contents", object: page), fresh = (objects.keys.max() ?? 0) + 1
        objects[fresh] = try XCTUnwrap(objects[stream])
        try replace("/Contents\\s*\\d+\\s+0\\s+R", object: page, with: "/Contents \(fresh) 0 R")
    }
    mutating func setPlainContents(_ text: String, on page: Int) throws {
        let stream = try reference("Contents", object: page), bytes = Data(text.utf8)
        var body = Data("<< /Length \(bytes.count) >>\nstream\n".utf8)
        body.append(bytes); body.append(Data("endstream".utf8)); objects[stream] = body
    }
    static func reference(_ name: String, in bytes: Data) throws -> Int {
        try XCTUnwrap(Int(capture("/" + name + "\\s*(\\d+)\\s+0\\s+R", in: ascii(bytes))))
    }
    static func capture(_ pattern: String, in text: String) throws -> String {
        let regex = try NSRegularExpression(pattern: pattern)
        let match = try XCTUnwrap(regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)))
        return (text as NSString).substring(with: match.range(at: 1))
    }
    static func replacing(_ pattern: String, in text: String, with replacement: String) throws -> String {
        let regex = try NSRegularExpression(pattern: pattern), range = NSRange(text.startIndex..., in: text)
        guard regex.numberOfMatches(in: text, range: range) == 1 else { throw invalid() }
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: replacement)
    }
    private static func ascii(_ bytes: Data) throws -> String { try XCTUnwrap(String(data: bytes, encoding: .ascii)) }
    private static func invalid() -> NSError { NSError(domain: "T048OwnedFixture", code: 1) }
}
