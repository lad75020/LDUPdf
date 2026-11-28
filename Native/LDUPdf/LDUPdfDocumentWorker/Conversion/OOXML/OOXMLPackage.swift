import Foundation
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif
import ZIPFoundation

/// Bounded OPC transport for the worker's synchronous conversion lane.
nonisolated struct ConversionOOXMLPackage: Sendable {
    enum Family: Sendable, Equatable {
        case word, excel, powerPoint
    }

    struct Relationship: Sendable, Equatable {
        let kind: String
        let target: String
    }

    static let manifest = "[Content_Types].xml"
    static let rootRelationships = "_rels/.rels"
    static let maxArchiveBytes = 16 * 1024 * 1024
    static let maxEntries = 128
    static let maxEntryBytes = 2 * 1024 * 1024
    static let maxExpandedBytes = 8 * 1024 * 1024
    static let maxRatio = 100
    static let chunkSize = 16 * 1024

    let family: Family
    let mainPart: String
    let parts: [String: Data]
    let contentTypes: [String: String]
    /// Keys are exact owner part names. The empty string denotes the package root.
    let relationships: [String: [String: Relationship]]

    init(_ bytes: Data, safePoint: () throws -> Void = {}) throws {
        try safePoint()
        let inventory = try ConversionOOXMLZIP.inventory(bytes, safePoint: safePoint)
        let archive: Archive
        do {
            archive = try Archive(data: Data(bytes), accessMode: .read)
        } catch {
            throw OperationError(code: .unsupportedContent)
        }

        // The library iterator can end early. Reconcile the complete sequence
        // before extracting anything, including files with no relationship.
        var entries: [Entry] = []
        let iterator = archive.makeIterator()
        for record in inventory {
            try safePoint()
            guard let entry = iterator.next(),
                  entry.type == .file, entry.path == record.name,
                  entry.isCompressed == record.deflated,
                  entry.compressedSize == UInt64(record.payload.count),
                  entry.uncompressedSize == UInt64(record.expanded),
                  entry.checksum == record.crc else {
                throw OperationError(code: .unsupportedContent)
            }
            entries.append(entry)
        }
        guard iterator.next() == nil else { throw OperationError(code: .unsupportedContent) }

        var files: [String: Data] = [:]
        var total = 0
        for (record, entry) in zip(inventory, entries) {
            try safePoint()
            try record.validateDeflate(in: bytes, safePoint: safePoint)
            var part = Data()
            var cancellation: (any Error)?
            let checksum: UInt32
            do {
                checksum = try archive.extract(entry, bufferSize: Self.chunkSize, skipCRC32: false) { chunk in
                    do { try safePoint() } catch {
                        cancellation = error
                        throw error
                    }
                    guard chunk.count <= Self.maxExpandedBytes - total,
                          chunk.count <= Self.maxEntryBytes - part.count else {
                        throw OperationError(code: .resourceLimit)
                    }
                    guard chunk.count <= record.expanded - part.count else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    try Self.validateEntrySizes(compressed: record.payload.count, expanded: part.count + chunk.count)
                    // ZIPFoundation's compressed consumer supplies a borrowed buffer.
                    chunk.withUnsafeBytes { buffer in
                        if let base = buffer.bindMemory(to: UInt8.self).baseAddress {
                            part.append(base, count: buffer.count)
                        }
                    }
                    total += chunk.count
                }
            } catch {
                if let cancellation { throw cancellation }
                throw (error as? OperationError) ?? OperationError(code: .unsupportedContent)
            }
            guard checksum == record.crc, part.count == record.expanded else {
                throw OperationError(code: .unsupportedContent)
            }
            files[record.name] = part
        }

        let metadata = try ConversionOOXMLOPC(parts: files, safePoint: safePoint)
        try safePoint()
        family = metadata.family
        mainPart = metadata.mainPart
        parts = files
        contentTypes = metadata.contentTypes
        relationships = metadata.relationships
    }

    /// Serializes the caller's complete OPC part map. The same reader must
    /// accept the output and return exactly the original logical bytes.
    static func write(_ parts: [String: Data], safePoint: () throws -> Void = {}) throws -> Data {
        try safePoint()
        guard parts.count <= maxEntries else { throw OperationError(code: .resourceLimit) }
        let names = parts.keys.sorted()
        try validatePartNames(names)
        var total = 0
        for part in parts.values {
            try safePoint()
            guard part.count <= maxEntryBytes, part.count <= maxExpandedBytes - total else {
                throw OperationError(code: .resourceLimit)
            }
            total += part.count
        }

        let archive: Archive
        do { archive = try Archive(data: Data(), accessMode: .create) } catch {
            throw OperationError(code: .verificationFailed)
        }
        let timestamp = Date(timeIntervalSince1970: 315_532_800) // ZIP epoch, UTC
        for name in names {
            try safePoint()
            guard let part = parts[name] else { throw OperationError(code: .verificationFailed) }
            var cancellation: (any Error)?
            do {
                try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(part.count),
                                     modificationDate: timestamp, permissions: 0o644,
                                     compressionMethod: .none, bufferSize: chunkSize) { position, count in
                    do { try safePoint() } catch {
                        cancellation = error
                        throw error
                    }
                    guard position >= 0, position <= Int64(part.count),
                          count >= 0, count <= part.count - Int(position) else {
                        throw OperationError(code: .verificationFailed)
                    }
                    let start = part.startIndex + Int(position)
                    return part.subdata(in: start..<(start + count))
                }
            } catch {
                if let cancellation { throw cancellation }
                throw OperationError(code: .verificationFailed)
            }
        }
        guard let output = archive.data else { throw OperationError(code: .verificationFailed) }
        let readback = try Self(output, safePoint: safePoint)
        guard readback.parts == parts else { throw OperationError(code: .verificationFailed) }
        try safePoint()
        return output
    }

    static func validateEntrySizes(compressed: Int, expanded: Int) throws {
        guard compressed >= 0, compressed <= maxArchiveBytes, expanded >= 0, expanded <= maxEntryBytes,
              (expanded == 0 || compressed > 0), expanded <= compressed * maxRatio else {
            throw OperationError(code: .resourceLimit)
        }
    }

    static func validatePartNames(_ names: [String]) throws {
        var files = Set<String>()
        var folders: [String: String] = [:]
        for name in names {
            try validatePartName(name)
            let folded = name.lowercased()
            guard files.insert(folded).inserted, folders[folded] == nil else {
                throw OperationError(code: .unsupportedContent)
            }
            var prefix = ""
            for component in name.split(separator: "/").dropLast() {
                prefix += prefix.isEmpty ? String(component) : "/" + String(component)
                let key = prefix.lowercased()
                guard !files.contains(key), folders[key, default: prefix] == prefix else {
                    throw OperationError(code: .unsupportedContent)
                }
                folders[key] = prefix
            }
        }
    }

    static func validatePartName(_ name: String) throws {
        if name == manifest { return }
        guard !name.isEmpty, name.utf8.count <= 240 else {
            throw OperationError(code: .unsupportedContent)
        }
        let components = name.split(separator: "/", omittingEmptySubsequences: false)
        for (index, component) in components.enumerated() {
            let rootRelationshipLeaf = name == rootRelationships && index == 1
            guard !component.isEmpty, (rootRelationshipLeaf || !component.hasPrefix(".")),
                  !component.hasSuffix("."), component.utf8.allSatisfy(Self.isNameByte) else {
                throw OperationError(code: .unsupportedContent)
            }
        }
    }

    /// A target may use leading parent segments. Its spelling must be the
    /// shortest relative path from the owner directory to the existing part.
    static func resolveTarget(_ target: String, owner: String) throws -> String {
        guard !target.isEmpty, target.utf8.count <= 240 else {
            throw OperationError(code: .unsupportedContent)
        }
        if !owner.isEmpty { try validatePartName(owner) }
        if target.hasPrefix("/") {
            let name = String(target.dropFirst())
            try validatePartName(name)
            return name
        }
        let base = Array(owner.split(separator: "/").dropLast())
        let segments = target.split(separator: "/", omittingEmptySubsequences: false)
        let ascents = segments.prefix { $0 == ".." }.count
        guard ascents <= base.count, ascents < segments.count else {
            throw OperationError(code: .unsupportedContent)
        }
        let descent = segments.dropFirst(ascents)
        let retained = base.dropLast(ascents)
        if ascents > 0, descent.first == base[retained.count] {
            throw OperationError(code: .unsupportedContent)
        }
        let path = (Array(retained) + Array(descent)).joined(separator: "/")
        try validatePartName(path)
        return path
    }

    static func validateRelationshipType(_ type: String, mode: String?, ownerType: String?, targetType: String) throws -> String {
        try ConversionOOXMLOPC.relationshipKind(type, mode: mode, ownerType: ownerType, targetType: targetType)
    }

    static func isNameByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 65...90, 97...122, 48...57, 45, 46, 95: true
        default: false
        }
    }
}
