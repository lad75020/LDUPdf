import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// SOURCE ONLY. Uses the actual shipping signed job, SDK producer, normalization
/// and independent verifier. Parent must integrate the documented DEBUG bypass.
@MainActor final class OutlineLinkNormalizationQualificationTests: XCTestCase {
    func testSignedNormalizationProducesSiblingBytesAndStableIDs() async throws {
        let fixtures = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await fixtures.finish() }
        let source = Self.plainPDF()
        let manifest = PageManifest(pageIDs: [PageID(rawValue: UUID())])
        let anchor = ReaderAnchor(pageID: manifest.pageIDs[0], point: PDFPoint(x: 20, y: 100))
        let first = UUID(), second = UUID()
        let added = try await run(source, manifest, [], .addBookmark(id: first, title: "First", anchor: anchor), fixtures)
        let siblings = try await run(added.0, manifest, added.1, .addBookmark(id: second, title: "Second", anchor: anchor), fixtures)
        XCTAssertEqual(siblings.1.map(\.id), [first, second])
        let renamed = try await run(siblings.0, manifest, siblings.1, .renameBookmark(id: first, title: "Renamed"), fixtures)
        XCTAssertEqual(renamed.1.map(\.id), [first, second])
        let removed = try await run(renamed.0, manifest, renamed.1, .removeBookmark(id: first), fixtures)
        XCTAssertEqual(removed.1, [ReaderBookmark(id: second, title: "Second", anchor: anchor)])
        let titles = try await outlineLinkIO { try Self.rawTitles(siblings.0) }
        XCTAssertEqual(titles, ["First", "Second"])
        #if DEBUG
        // Same selected source and real operation, but the actual production
        // normalization call is bypassed via existing numericEquivalent mode.
        // If parent forgets the hook this MUST fail: a successful stage is RED.
        _ = try await run(source, manifest, [], .addBookmark(id: first, title: "First", anchor: anchor),
            fixtures, bypass: true)
        #endif
    }

    func testSignedOutlineApplicationPreservesOriginalFontAndUnselectedCanaries() async throws {
        let fixtures = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await fixtures.finish() }
        let source = Self.fontCanaryPDF()
        let manifest = PageManifest(pageIDs: [PageID(rawValue: UUID())])
        let anchor = ReaderAnchor(pageID: manifest.pageIDs[0], point: PDFPoint(x: 20, y: 100))
        let id = UUID()
        let added = try await run(source, manifest, [], .addBookmark(id: id, title: "Native outline", anchor: anchor), fixtures)
        let renamed = try await run(added.0, manifest, added.1, .renameBookmark(id: id, title: "Native renamed"), fixtures)
        let removed = try await run(renamed.0, manifest, renamed.1, .removeBookmark(id: id), fixtures)
        XCTAssertTrue(removed.1.isEmpty)
        try await outlineLinkIO {
            let original = try Self.canaries(source)
            XCTAssertEqual(Array(original.prefix(4)), ["717", "523", "85", "441"])
            for bytes in [added.0, renamed.0, removed.0] { XCTAssertEqual(try Self.canaries(bytes), original) }
        }
    }

    #if DEBUG
    /// Direct public-library helper coverage, separate from the required signed
    /// positives above. Parent adds the documented test-only forwarding selector.
    /// SDK owners and untyped native facts never leave this native-lane closure.
    func testRealSDKMissingSelectedTitleOrDestinationCannotBeRestoredFromFacts() async throws {
        try await outlineLinkIO {
            let source = Self.fontCanaryPDF(), id = UUID()
            let generated = try Self.generatedAdd(source, id: id)
            // Required paired positive uses these very same real SDK bytes.
            let positive = try LDUPdfNativeStage.applyGeneratedOutline(source, candidate: generated.0,
                beforePreorder: [], afterPreorder: generated.1, operationKind: "add", selectedID: id.uuidString)
            XCTAssertEqual(try Self.rawTitles(positive), ["Native outline"])
            XCTAssertEqual(try Self.canaries(positive), try Self.canaries(source))
            for key in ["/Title", "/Dest"] {
                let corrupted = try Self.renameRawKey(generated.0, from: key, to: key == "/Title" ? "/Tytle" : "/Dost")
                // Facts still contain the REAL native title/anchor. They must
                // never become replacement payload for the missing raw key.
                XCTAssertThrowsError(try LDUPdfNativeStage.applyGeneratedOutline(source, candidate: corrupted,
                    beforePreorder: [], afterPreorder: generated.1, operationKind: "add", selectedID: id.uuidString))
            }
        }
    }

    func testCorruptOriginalRootCountRefusesInsteadOfRepairingSource() async throws {
        try await outlineLinkIO {
            let first = UUID(), second = UUID(), source = Self.fontCanaryPDF()
            let generated = try Self.generatedAdd(source, id: first)
            let withOutline = try LDUPdfNativeStage.applyGeneratedOutline(source, candidate: generated.0,
                beforePreorder: [], afterPreorder: generated.1, operationKind: "add", selectedID: first.uuidString)
            let next = try Self.generatedAdd(withOutline, id: second, existingIDs: [first])
            // Equal-width lexical corruption keeps every xref offset intact.
            // qpdf must not normalize an invalid ORIGINAL root count, even with
            // a genuine native candidate that could supply the missing repair.
            let invalid = try Self.corruptRootCount(withOutline)
            XCTAssertThrowsError(try LDUPdfNativeStage.applyGeneratedOutline(invalid, candidate: next.0,
                beforePreorder: generated.1, afterPreorder: next.1, operationKind: "add", selectedID: second.uuidString))
        }
    }
    #endif

    private nonisolated static func generatedAdd(_ source: Data, id: UUID, existingIDs: [UUID] = []) throws -> (Data, [[Any]]) {
        guard let document = PDFDocument(data: source), let page = document.page(at: 0) else {
            throw OperationError(code: .invalidPDF)
        }
        let root = document.outlineRoot ?? PDFOutline()
        document.outlineRoot = root
        let node = PDFOutline(); node.label = "Native outline"
        node.destination = PDFDestination(page: page, at: CGPoint(x: 20, y: 100))
        root.insertChild(node, at: root.numberOfChildren)
        let count = document.pageCount
        document.insert(PDFPage(), at: count); document.removePage(at: count)
        guard document.page(at: 0) === page, let bytes = document.dataRepresentation() else {
            throw OperationError(code: .verificationFailed)
        }
        // This helper appends only flat fixture nodes. For the second add the
        // caller supplies the first node's real stable ID, never inferred here.
        guard existingIDs.count + 1 == root.numberOfChildren else { throw OperationError(code: .verificationFailed) }
        let identities = existingIDs + [id]
        var facts: [[Any]] = []
        for index in 0..<root.numberOfChildren {
            guard let child = root.child(at: index), let title = child.label,
                  let destination = child.destination, let target = destination.page else {
                throw OperationError(code: .verificationFailed)
            }
            facts.append([identities[index].uuidString, title, document.index(for: target),
                Double(destination.point.x), Double(destination.point.y), 0, child.isOpen])
        }
        return (bytes, facts)
    }
    private nonisolated static func corruptRootCount(_ bytes: Data) throws -> Data {
        // The positive was emitted from an uncompressed synthetic source by
        // qpdf. Target ONLY its actual Outlines dictionary, not Pages.Count.
        guard let type = bytes.range(of: Data("/Type /Outlines".utf8)),
              let start = bytes.range(of: Data(" obj".utf8), options: .backwards, in: 0..<type.lowerBound),
              let end = bytes.range(of: Data("endobj".utf8), in: type.upperBound..<bytes.count),
              let count = bytes.range(of: Data("/Count 1".utf8), in: start.upperBound..<end.lowerBound) else {
            throw OperationError(code: .verificationFailed)
        }
        var result = bytes; result.replaceSubrange(count, with: Data("/Count 9".utf8))
        return result
    }
    private nonisolated static func renameRawKey(_ bytes: Data, from: String, to: String) throws -> Data {
        try replaceRaw(bytes, from: from, to: to)
    }
    private nonisolated static func replaceRaw(_ bytes: Data, from: String, to: String) throws -> Data {
        let old = Data(from.utf8), new = Data(to.utf8)
        guard old.count == new.count else { throw OperationError(code: .verificationFailed) }
        var result = bytes, offset = result.startIndex, changed = false
        while offset < result.endIndex, let range = result.range(of: old, in: offset..<result.endIndex) {
            result.replaceSubrange(range, with: new); offset = range.upperBound; changed = true
        }
        guard changed else { throw OperationError(code: .verificationFailed) }
        return result
    }
    private nonisolated static func fontCanaryPDF() -> Data {
        let content = "BT /F1 12 Tf 20 100 Td (Original content canary) Tj ET\n"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /LDUPdfCanary (catalog unchanged) >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /Font << /F1 7 0 R >> >> /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream",
            "<< /Type /FontDescriptor /FontName /Helvetica /Flags 32 /FontBBox [-166 -225 1000 931] /ItalicAngle 0 /Ascent 718 /Descent -207 /StemV 88 /CapHeight 717 /XHeight 523 /StemH 85 /AvgWidth 441 /LDUPdfCanary (font unchanged) >>",
            "<< /Title (Original metadata) /LDUPdfCanary (metadata unchanged) >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /FontDescriptor 5 0 R >>"
        ]
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [Int]()
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 6 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    private nonisolated static func canaries(_ bytes: Data) throws -> [String] {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              let catalog = document.catalog, let info = document.info,
              let page = document.page(at: 1)?.dictionary else { throw OperationError(code: .invalidPDF) }
        func dictionary(_ object: CGPDFDictionaryRef, _ key: String) throws -> CGPDFDictionaryRef {
            var child: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(object, key, &child), let child else { throw OperationError(code: .verificationFailed) }
            return child
        }
        func string(_ object: CGPDFDictionaryRef, _ key: String) throws -> String {
            var value: CGPDFStringRef?
            guard CGPDFDictionaryGetString(object, key, &value), let value,
                  let decoded = CGPDFStringCopyTextString(value) else { throw OperationError(code: .verificationFailed) }
            return decoded as String
        }
        let descriptor = try dictionary(dictionary(dictionary(dictionary(page, "Resources"), "Font"), "F1"), "FontDescriptor")
        var values: [String] = []
        for key in ["CapHeight", "XHeight", "StemH", "AvgWidth"] {
            var value: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(descriptor, key, &value) else { throw OperationError(code: .verificationFailed) }
            values.append(String(value))
        }
        for object in [descriptor, catalog, info] { values.append(try string(object, "LDUPdfCanary")) }
        values.append(try string(info, "Title"))
        var stream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(page, "Contents", &stream), let stream,
              let data = CGPDFStreamCopyData(stream, &format) else { throw OperationError(code: .verificationFailed) }
        values.append((data as Data).base64EncodedString())
        return values
    }

    private func run(_ bytes: Data, _ manifest: PageManifest, _ known: [ReaderBookmark],
        _ command: ReaderCommand, _ fixtures: ReaderOwnedFixtures, bypass: Bool = false) async throws -> (Data, [ReaderBookmark]) {
        let files = try await OutlineLinkFiles.make(bytes, manifest, command, known, fixtures.root)
        let client = DocumentWorkerClient()
        do {
            #if DEBUG
            if bypass { client.armFoundationForQualification(.numericEquivalent) }
            #endif
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
            let result = try await files.read()
            XCTAssertEqual(result.source, bytes); XCTAssertTrue(client.foundationDrained)
            let cleanup = try XCTUnwrap(reply.cleanup); try cleanup.validate(for: files.request)
            if bypass {
                XCTAssertNotNil(reply.error, "Actual bypass must refuse SDK linkage; success cannot qualify the control")
                XCTAssertNil(reply.stage); XCTAssertNil(reply.readerBookmarks)
                XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.readerDescription); XCTAssertTrue(result.stage.isEmpty)
                client.close(); try await files.close(); return (Data(), [])
            }
            XCTAssertNil(reply.error, "Refusal never qualifies the positive SDK stage")
            let receipt = try XCTUnwrap(reply.stage), bookmarks = try XCTUnwrap(reply.readerBookmarks)
            XCTAssertFalse(result.stage.isEmpty); XCTAssertNotEqual(result.stage, bytes)
            XCTAssertEqual(receipt.contentHash, outlineLinkHash(result.stage)); XCTAssertEqual(receipt.byteCount, Int64(result.stage.count))
            client.close(); try await files.close(); return (result.stage, bookmarks)
        } catch { client.close(); try? await files.close(); throw error }
    }
    private nonisolated static func plainPDF() -> Data {
        // Authored independently of PDFKit serialization under qualification.
        let content = "q 0 0 20 20 re S Q\n"
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << >> /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"]
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [Int]()
        for (i, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(i + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 5\n0000000000 65535 f \n".utf8))
        for offset in offsets { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    private nonisolated static func rawTitles(_ bytes: Data) throws -> [String] {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              let catalog = document.catalog else { throw OperationError(code: .invalidPDF) }
        var root: CGPDFDictionaryRef?, child: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "Outlines", &root), let root,
              CGPDFDictionaryGetDictionary(root, "First", &child) else { throw OperationError(code: .verificationFailed) }
        var seen: [CGPDFDictionaryRef] = [], result: [String] = [], previous: CGPDFDictionaryRef?
        while let node = child {
            var parent: CGPDFDictionaryRef?, prev: CGPDFDictionaryRef?, title: CGPDFStringRef?
            guard seen.count < 1024, !seen.contains(where: { $0 == node }),
                  CGPDFDictionaryGetDictionary(node, "Parent", &parent), parent == root,
                  CGPDFDictionaryGetString(node, "Title", &title), let title,
                  let text = CGPDFStringCopyTextString(title) else { throw OperationError(code: .verificationFailed) }
            _ = CGPDFDictionaryGetDictionary(node, "Prev", &prev)
            guard prev == previous else { throw OperationError(code: .verificationFailed) }
            seen.append(node); result.append(text as String); previous = node
            child = nil; _ = CGPDFDictionaryGetDictionary(node, "Next", &child)
        }
        var last: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(root, "Last", &last), last == previous else { throw OperationError(code: .verificationFailed) }
        return result
    }
}

private nonisolated func outlineLinkHash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}
/// Synthetic fixture/file/readback work uses the existing test native queue.
/// This is not a worker producer and creates no second execution policy.
private nonisolated func outlineLinkIO<T: Sendable>(
    _ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        NativeExecutionLane.queue.async {
            do { continuation.resume(returning: try autoreleasepool(invoking: work)) }
            catch { continuation.resume(throwing: error) }
        }
    }
}

private nonisolated struct OutlineLinkFiles: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle
    let request: FoundationStageRequest
    static func make(_ bytes: Data, _ manifest: PageManifest, _ command: ReaderCommand, _ known: [ReaderBookmark],
        _ parent: URL, phase: FoundationStagePhase = .readerBookmark) async throws -> Self {
        try await outlineLinkIO {
            let root = parent.appendingPathComponent("bookmark-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var sourceFD: Int32 = -1, stageFD: Int32 = -1
            do {
                let input = root.appendingPathComponent("source.pdf"), output = root.appendingPathComponent("private.pdf")
                try bytes.write(to: input, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: input.path)
                sourceFD = Darwin.open(input.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
                stageFD = Darwin.open(output.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
                guard sourceFD >= 0, stageFD >= 0 else { throw OperationError(code: .verificationFailed) }
                let hash = outlineLinkHash(bytes)
                let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
                let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                    command: .reader(command: command), idempotencyKey: UUID())
                let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                    revision: RevisionBinding(revisionID: revision, contentHash: hash),
                    identity: SourceIdentity(resourceIdentifier: try identity(sourceFD), contentHash: hash), byteCount: Int64(bytes.count))
                let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [source],
                    stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: try identity(stageFD),
                        byteLimit: WorkerTransportCodec.maximumStageBytes))
                return Self(root: root, source: FileHandle(fileDescriptor: sourceFD, closeOnDealloc: false),
                    stage: FileHandle(fileDescriptor: stageFD, closeOnDealloc: false),
                    request: FoundationStageRequest(transport: transport, manifest: manifest, phase: phase, readerBookmarks: known))
            } catch {
                if sourceFD >= 0 { _ = Darwin.close(sourceFD) }; if stageFD >= 0 { _ = Darwin.close(stageFD) }
                try? FileManager.default.removeItem(at: root)
                throw error
            }
        }
    }
    private static func identity(_ fd: Int32) throws -> Data {
        var value = stat()
        guard fstat(fd, &value) == 0 else { throw OperationError(code: .verificationFailed) }
        return Data([UInt64(UInt32(bitPattern: value.st_dev)), UInt64(value.st_ino)].flatMap { number in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: number >> ($0 * 8)) }
        })
    }
    func read() async throws -> (source: Data, stage: Data) {
        try await outlineLinkIO { (try Self.read(source), try Self.read(stage)) }
    }
    private static func read(_ handle: FileHandle) throws -> Data {
        var value = stat()
        guard fstat(handle.fileDescriptor, &value) == 0, value.st_size >= 0,
              value.st_size <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .verificationFailed) }
        var bytes = Data(count: Int(value.st_size))
        let count = bytes.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress, $0.count, 0) }
        guard count == bytes.count else { throw OperationError(code: .verificationFailed) }
        return bytes
    }
    func close() async throws {
        try await outlineLinkIO {
            defer { try? FileManager.default.removeItem(at: root) }
            defer { try? stage.close() }
            try source.close()
        }
    }
}

