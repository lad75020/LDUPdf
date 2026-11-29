import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// T035 supplies the PDF grammar, reference checks and bounded Flate decode.
nonisolated struct CompressionDocument {
    static let maximumBytes = CompressionPreview.maximumPDFBytes
    static let maximumEncodedSamples = CompressionPreview.maximumImageSamples
    static let streamEncodingKeys = keys(["Length", "Filter", "DecodeParms"])

    let syntax: T035PDFSyntax
    let pages: [T035PDFReference]
    let objects: [T035PDFValue]
    let referenceUses: [T035PDFReference: Int]

    init(_ data: Data, safePoint: @escaping () throws -> Void) throws {
        try safePoint()
        guard data.count <= Self.maximumBytes else { throw OperationError(code: .resourceLimit) }
        // This existing reader mode caps indirect /Length resolution depth
        // and checks the passive profile in the trailer as well as the objects.
        let syntax = try T035PDFSyntax(data, captureSignatureContents: true, safePoint: safePoint)
        guard syntax.headerMinorVersionByte >= 50,
              Set(syntax.trailer.keys).isSubset(of: Self.keys(["Root", "Size", "Info", "ID"])),
              let sizeValue = syntax.trailer[syntax.key("Size")], let count = syntax.integer(sizeValue) else {
            throw syntax.unsupported()
        }
        if let id = syntax.trailer[syntax.key("ID")] {
            guard case .array(let parts) = id, parts.count == 2,
                  parts.allSatisfy({ if case .string = $0 { return true }; return false }) else {
                throw syntax.unsupported()
            }
        }
        let catalog = try syntax.dictionary(syntax.root)
        guard catalog[syntax.key("Extensions")] == nil else { throw syntax.unsupported() }
        if let version = catalog[syntax.key("Version")] {
            guard case .name(let name) = version, Self.supportedVersions.contains(name) else {
                throw syntax.unsupported()
            }
        }
        let pages = try syntax.pageReferences()
        guard (1...CompressionPreview.maximumPages).contains(pages.count) else { throw OperationError(code: .resourceLimit) }
        var referenceUses: [T035PDFReference: Int] = [:]
        try Self.inspect(.dictionary(syntax.trailer), uses: &referenceUses, safePoint: safePoint)
        let objects = try (1..<count).map { id in
            let object = try syntax.object(.init(object: id, generation: 0))
            try Self.inspect(object, uses: &referenceUses, safePoint: safePoint)
            return object
        }
        self.syntax = syntax
        self.pages = pages
        self.objects = objects
        self.referenceUses = referenceUses
    }

    static func keys(_ values: [String]) -> Set<Data> { Set(values.map { Data($0.utf8) }) }

    /// Only uniquely owned, indirect page programs with a plain, direct
    /// length are re-encoded. Metadata, resources and attachments retain their
    /// original encoded streams along with any non-target program shape.
    func losslessPrograms() throws -> [T035PDFReference: Int] {
        var programs: [T035PDFReference: Int] = [:]
        for (ordinal, page) in pages.enumerated() {
            let dictionary = try syntax.dictionary(.reference(page))
            guard case .reference(let ref)? = dictionary[syntax.key("Contents")], referenceUses[ref] == 1,
                  case .stream(let fields, let bytes) = try syntax.object(ref),
                  fields.count == 1, case .number(_)? = fields[syntax.key("Length")],
                  (1...Self.maximumEncodedSamples).contains(bytes.count) else { continue }
            programs[ref] = ordinal + 1
        }
        return programs
    }

    private static let unsupportedKeys = keys(["Linearized", "Perms", "ByteRange"])
    private static let signatureNames = keys(["Sig", "DocTimeStamp", "DocMDP", "FieldMDP"])
    private static let supportedVersions = keys(["1.2", "1.3", "1.4", "1.5", "1.6", "1.7"])

    private static func inspect(_ value: T035PDFValue, uses: inout [T035PDFReference: Int],
                                safePoint: () throws -> Void) throws {
        try safePoint()
        switch value {
        case .dictionary(let fields), .stream(let fields, _):
            guard unsupportedKeys.isDisjoint(with: fields.keys) else { throw OperationError(code: .unsupportedContent) }
            for field in fields.values { try inspect(field, uses: &uses, safePoint: safePoint) }
        case .array(let values):
            for item in values { try inspect(item, uses: &uses, safePoint: safePoint) }
        case .reference(let reference):
            uses[reference, default: 0] += 1
        case .name(let name) where signatureNames.contains(name):
            throw OperationError(code: .unsupportedContent)
        default:
            break
        }
    }
}

/// Emits the admitted classic container without renumbering indirect objects.
/// Verification compares the reopened candidate with the original graph.
nonisolated enum CompressionWriter {
    static func write(_ document: CompressionDocument, objects: [T035PDFValue], limit: Int,
                      safePoint: () throws -> Void) throws -> Data {
        var output = Data()
        func append(_ data: Data) throws {
            guard data.count <= limit - output.count else { throw OperationError(code: .resourceLimit) }
            output.append(data)
        }
        func text(_ value: String) throws { try append(Data(value.utf8)) }
        func dictionary(_ fields: [Data: T035PDFValue]) throws {
            try text("<<")
            for (key, value) in fields.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
                try text(" " + name(key) + " ")
                try writeValue(value)
            }
            try text(" >>")
        }
        func writeValue(_ value: T035PDFValue) throws {
            try safePoint()
            switch value {
            case .null: try text("null")
            case .boolean(let flag): try text(flag ? "true" : "false")
            case .number(let token): try text(token)
            case .name(let bytes): try text(name(bytes))
            case .string(let bytes):
                guard bytes.count <= (limit - output.count) / 2 else { throw OperationError(code: .resourceLimit) }
                try text("<")
                for chunkStart in stride(from: 0, to: bytes.count, by: 4096) {
                    try safePoint()
                    let start = bytes.startIndex + chunkStart
                    let end = min(start + 4096, bytes.endIndex)
                    var encoded = Data(capacity: (end - start) * 2)
                    for byte in bytes[start..<end] {
                        encoded.append(hex[Int(byte >> 4)])
                        encoded.append(hex[Int(byte & 15)])
                    }
                    try append(encoded)
                }
                try text(">")
            case .reference(let reference): try text("\(reference.object) \(reference.generation) R")
            case .array(let items):
                try text("[")
                for item in items { try writeValue(item); try text(" ") }
                try text("]")
            case .dictionary(let fields): try dictionary(fields)
            case .stream(let fields, let bytes):
                try dictionary(fields)
                try text("\nstream\n")
                try append(bytes)
                try text("\nendstream")
            }
        }

        try text("%PDF-1.")
        try append(Data([document.syntax.headerMinorVersionByte, 10, 37, 226, 227, 207, 211, 10]))
        var offsets: [Int] = []
        for (index, value) in objects.enumerated() {
            offsets.append(output.count)
            try text("\(index + 1) 0 obj\n")
            try writeValue(value)
            try text("\nendobj\n")
        }
        let xref = output.count
        try text("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n")
        for offset in offsets {
            try safePoint()
            try text(String(format: "%010d 00000 n \n", offset))
        }
        try text("trailer\n")
        try dictionary(document.syntax.trailer)
        try text("\nstartxref\n\(xref)\n%%EOF\n")
        return output
    }

    private static let hex = Array("0123456789ABCDEF".utf8)

    private static func name(_ bytes: Data) -> String {
        var encoded: [UInt8] = [47]
        let escaped = Set("()<>[]{}/%#".utf8)
        for byte in bytes {
            if (33...126).contains(byte), !escaped.contains(byte) {
                encoded.append(byte)
            } else {
                encoded.append(contentsOf: [35, hex[Int(byte >> 4)], hex[Int(byte & 15)]])
            }
        }
        return String(decoding: encoded, as: UTF8.self)
    }
}
