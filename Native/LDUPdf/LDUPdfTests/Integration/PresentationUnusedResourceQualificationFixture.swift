import CryptoKit
import Darwin
import Foundation
import OSLog
import XCTest
@testable import LDUPdf

/// Literal input and read-only facts only. No native producer runs here.
nonisolated enum T038PresentationUnusedResourceQualification {
    static let names = ["T038PresRawA", "T038PresRawAliasA", "T038PresRawB", "T038PresRawAliasB"]
    static let messages = [
        "T038_PRES_RAW_CONTROL partial-omission normal=1 accepted=1 code=0 target=selectedSubset",
        "T038_PRES_RAW_CONTROL encoded-payload normal=1 refused=1 code=9 target=retainedEncodedGraph",
        "T038_PRES_RAW_CONTROL private-dictionary normal=1 refused=1 code=9 target=retainedDictionaryGraph",
        "T038_PRES_RAW_CONTROL spoofed-name normal=1 refused=1 code=9 target=sourceNameSubset",
        "T038_PRES_RAW_CONTROL alias-split normal=1 refused=1 code=9 target=globalForwardExact",
        "T038_PRES_RAW_CONTROL alias-merge normal=1 refused=1 code=9 target=globalReverseExact",
        "T038_PRES_RAW_CONTROL unselected-alias-loss normal=1 refused=1 code=9 target=unselectedCategoryGraph"
    ]
    static func require(_ value: Bool) throws {
        guard value else { throw OperationError(code: .verificationFailed) }
    }
    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    struct Scope: Codable, Sendable {
        let normalOperationID: UUID, faultOperationID: UUID
        let normalProcessID: Int32, processID: Int32
        let started: Double, ended: Double
        let sourceSHA256: String, normalSHA256: String
        let sessionID: SessionID, revisionID: RevisionID
    }
    struct LogRow: Codable, Sendable {
        let processID: Int32, timestamp: Double, message: String
    }
    static func logs(_ scope: Scope) throws -> [LogRow] {
        let store = try OSLogStore(scope: .system)
        let predicate = NSPredicate(format: "processIdentifier == %d AND subsystem == %@ AND category == %@",
            scope.processID, "com.lad75020.LDUPdf", "T038PresentationRawQualification")
        let entries = try store.getEntries(with: [], at: store.position(date: Date(timeIntervalSince1970: scope.started)), matching: predicate)
        var result: [LogRow] = []
        for entry in entries {
            let timestamp = entry.date.timeIntervalSince1970
            if timestamp > scope.ended { break }
            guard timestamp >= scope.started, let row = entry as? OSLogEntryLog,
                  row.processIdentifier == scope.processID, row.subsystem == "com.lad75020.LDUPdf",
                  row.category == "T038PresentationRawQualification", result.count < 7,
                  messages.contains(row.composedMessage) else { throw OperationError(code: .verificationFailed) }
            result.append(.init(processID: row.processIdentifier, timestamp: timestamp, message: row.composedMessage))
        }
        return result
    }
    struct Files: Sendable {
        let root: URL, sourceURL: URL, stageURL: URL, original: Data
        let session: SessionID, revision: RevisionID, pages: [PageID]
        let source: FileHandle, stage: FileHandle
        let sourceIdentity: Data, stageIdentity: Data

        static func make(_ bytes: Data) throws -> Self {
            let root = try physicalTestTemporaryDirectory().appendingPathComponent("T038-pres-raw-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let sourceURL = root.appendingPathComponent("selected.pdf"), stageURL = root.appendingPathComponent("private.pdf")
            var input: Int32 = -1, output: Int32 = -1
            do {
                // Owner-private creation, then immutable read-only source leaf.
                input = Darwin.open(sourceURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
                try require(input >= 0)
                var offset = 0
                try bytes.withUnsafeBytes { buffer in
                    while offset < buffer.count {
                        let count = Darwin.write(input, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                        try require(count > 0); offset += count
                    }
                }
                try require(fchmod(input, 0o400) == 0)
                let writeFD = input; input = -1; try require(Darwin.close(writeFD) == 0)
                input = Darwin.open(sourceURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                output = Darwin.open(stageURL.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
                try require(input >= 0 && output >= 0)
                return Self(root: root, sourceURL: sourceURL, stageURL: stageURL, original: bytes,
                    session: .init(rawValue: UUID()), revision: .init(rawValue: UUID()),
                    pages: (0..<3).map { _ in .init(rawValue: UUID()) },
                    source: FileHandle(fileDescriptor: input, closeOnDealloc: false),
                    stage: FileHandle(fileDescriptor: output, closeOnDealloc: false),
                    sourceIdentity: try identity(input), stageIdentity: try identity(output))
            } catch {
                if input >= 0 { _ = Darwin.close(input) }; if output >= 0 { _ = Darwin.close(output) }
                try? FileManager.default.removeItem(at: root); throw error
            }
        }
        func request(_ command: EditingCommand) throws -> FoundationStageRequest {
            let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                command: .content(command: command), idempotencyKey: UUID())
            let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                revision: .init(revisionID: revision, contentHash: hash(original)),
                identity: .init(resourceIdentifier: sourceIdentity, contentHash: hash(original)), byteCount: Int64(original.count))
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [source],
                stage: .init(stageID: UUID(), resourceIdentifier: stageIdentity, byteLimit: WorkerTransportCodec.maximumStageBytes))
            var request = FoundationStageRequest(transport: transport, manifest: .init(pageIDs: pages), phase: .presentationEdit)
            request.presentation = try PresentationEditingOptions(previous: nil, mediaBox: nil)
            return request
        }
        func stageBytes() throws -> Data {
            var s = stat()
            try require(fstat(stage.fileDescriptor, &s) == 0 && s.st_size >= 0 && s.st_size <= WorkerTransportCodec.maximumStageBytes)
            var bytes = Data(count: Int(s.st_size))
            let count = bytes.withUnsafeMutableBytes { pread(stage.fileDescriptor, $0.baseAddress, $0.count, 0) }
            try require(count == bytes.count); return bytes
        }
        func inventory() throws -> [String: String] {
            let fm = FileManager.default
            try require(Set(try fm.contentsOfDirectory(atPath: root.path)) == ["selected.pdf", "private.pdf"])
            var result = [String: String]()
            let rootMode = (try fm.attributesOfItem(atPath: root.path)[.posixPermissions] as? NSNumber)?.intValue
            try require(rootMode == 0o700)
            result["root-mode"] = "0700"
            for (name, expected) in [("selected.pdf", 0o400), ("private.pdf", 0o600)] {
                let url = root.appendingPathComponent(name), attributes = try fm.attributesOfItem(atPath: url.path)
                try require(attributes[.type] as? FileAttributeType == .typeRegular)
                try require((attributes[.posixPermissions] as? NSNumber)?.intValue == expected)
                let bytes = try Data(contentsOf: url)
                result[name] = "mode=\(expected);bytes=\(bytes.count);sha256=\(hash(bytes))"
            }
            try require(try Data(contentsOf: sourceURL) == original)
            try require(try identity(source.fileDescriptor) == sourceIdentity && identity(stage.fileDescriptor) == stageIdentity)
            try require(fcntl(source.fileDescriptor, F_GETFL) & O_ACCMODE == O_RDONLY)
            return result
        }
        func finish() throws {
            _ = try inventory()
            try source.close(); try stage.close()
            try FileManager.default.removeItem(at: root)
        }
        private static func identity(_ fd: Int32) throws -> Data {
            var s = stat(); try require(fstat(fd, &s) == 0)
            return Data([UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)].flatMap { n in
                (0..<8).reversed().map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) }
            })
        }
        private func identity(_ fd: Int32) throws -> Data { try Self.identity(fd) }
    }

    /// Actual lexical reference identity is checked independently of qpdf. The
    /// frozen round-trip observer additionally compares the complete retained
    /// encoded graph and global bijection through all three page roots.
    static func assertTwoAliasClasses(_ bytes: Data) throws {
        let syntax = try T035PDFSyntax(bytes), pages = try syntax.pageReferences()
        try require(pages.count == 3)
        var expected: [T035PDFReference]?
        for page in pages {
            let dictionary = try syntax.dictionary(.reference(page))
            let resources = try syntax.dictionary(try XCTUnwrap(dictionary[Data("Resources".utf8)]))
            let objects = try syntax.dictionary(try XCTUnwrap(resources[Data("XObject".utf8)]))
            try require(Set(objects.keys) == Set(names.map { Data($0.utf8) }))
            let refs = try names.map { name -> T035PDFReference in
                guard case .reference(let reference)? = objects[Data(name.utf8)] else { throw OperationError(code: .verificationFailed) }
                return reference
            }
            try require(refs[0] == refs[1] && refs[2] == refs[3] && refs[0] != refs[2])
            try require(try syntax.resolve(.reference(refs[0])) == syntax.resolve(.reference(refs[2])))
            guard case .stream(let fields, let encoded) = try syntax.resolve(.reference(refs[0])) else { throw OperationError(code: .verificationFailed) }
            try require(fields[Data("Subtype".utf8)] == .name(Data("Form".utf8)))
            try require(fields[Data("Filter".utf8)] == .name(Data("FlateDecode".utf8)) && !encoded.isEmpty)
            if let expected { try require(refs == expected) } else { expected = refs }
        }
    }

    static func pdf() -> Data {
        func data(_ string: String) -> Data { Data(string.utf8) }
        func stream(_ bytes: Data, _ fields: String = "") -> Data {
            var result = data("<< /Length \(bytes.count) \(fields) >>\nstream\n")
            result.append(bytes); result.append(data("\nendstream")); return result
        }
        let resources = "/Resources << /Font << /Keep 11 0 R /KeepAlias 11 0 R >> /XObject << /T038PresRawA 10 0 R /T038PresRawAliasA 10 0 R /T038PresRawB 12 0 R /T038PresRawAliasB 12 0 R >> >>"
        func page(_ content: Int) -> Data {
            data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [0 0 300 400] /Rotate 0 \(resources) /Contents \(content) 0 R >>")
        }
        let payload = data("q 0 1 0 rg 0 0 1 1 re f Q\n"), count = payload.count, inverse = 65535 - payload.count
        var encoded = Data([0x78, 0x01, 0x01, UInt8(count & 255), UInt8(count >> 8), UInt8(inverse & 255), UInt8(inverse >> 8)])
        encoded.append(payload)
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in payload { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        let checksum = (b << 16) | a
        encoded.append(contentsOf: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: checksum >> $0) })
        let form = stream(encoded, "/Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << >> /Filter /FlateDecode /T038Private (encoded-unused)")
        let objects = [
            data("<< /Type /Catalog /Pages 2 0 R /Lang (en) /T038Private << /Canary (catalog) >> >>"),
            data("<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>"), page(6), page(7), page(9),
            stream(data("q 0 0 1 rg 20 20 40 30 re f Q\n")),
            stream(data("q 0 0 1 rg 30 20 40 30 re f Q\n")),
            data("<< /Title (T038 presentation unused RAW input) /Author (Synthetic) /Subject (preserve) /Keywords (one, two) /MetadataPrivate (info-kept) >>"),
            stream(data("q 0 0 1 rg 40 20 40 30 re f Q\n")), form,
            data("<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>"), form
        ]
        return T035Fixture.write(objects, trailerID: "[<0011223344556677> <8899AABBCCDDEEFF>]")
    }
}
