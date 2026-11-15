import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// T027 source-prepared qualification. All producers below are the shipping
/// Foundation XPC selector. No worker-module import or host copy of the adapter.
@MainActor final class BookmarkQualificationTests: XCTestCase {
    func testSignedAddRenameRemoveAndStableInspectionProduceRealPDF() async throws {
        let fixtures = try await fixture()
        let original = try XCTUnwrap(fixtures.originals["a.pdf"])
        let manifest = PageManifest(pageIDs: (0..<3).map { _ in PageID(rawValue: UUID()) })
        let id = UUID(), anchor = ReaderAnchor(pageID: manifest.pageIDs[2], point: PDFPoint(x: 72, y: 700))
        let added = try await mutate(original, manifest, [], .addBookmark(id: id, title: "Return here", anchor: anchor), fixtures)
        XCTAssertNotEqual(added.bytes, original)
        XCTAssertEqual(added.bookmarks, [ReaderBookmark(id: id, title: "Return here", anchor: anchor)])
        let inspected = try await inspect(added.bytes, manifest, added.bookmarks, fixtures)
        XCTAssertEqual(inspected, added.bookmarks)
        let renamed = try await mutate(added.bytes, manifest, added.bookmarks,
            .renameBookmark(id: id, title: "Renamed"), fixtures)
        XCTAssertNotEqual(renamed.bytes, added.bytes)
        XCTAssertEqual(renamed.bookmarks, [ReaderBookmark(id: id, title: "Renamed", anchor: anchor)])
        let removed = try await mutate(renamed.bytes, manifest, renamed.bookmarks, .removeBookmark(id: id), fixtures)
        XCTAssertTrue(removed.bookmarks.isEmpty)
        let audits = try await bookmarkQualificationIO {
            try [original, added.bytes, renamed.bytes, removed.bytes].map { try BookmarkIndependentAudit.read($0) }
        }
        for audit in audits.dropFirst() { XCTAssertEqual(audit.pages, audits[0].pages); XCTAssertEqual(audit.info, audits[0].info) }
        XCTAssertEqual(audits[1].outlines, [.init(title: "Return here", ordinal: 2, x: 72, y: 700, depth: 0)])
        XCTAssertEqual(audits[2].outlines, [.init(title: "Renamed", ordinal: 2, x: 72, y: 700, depth: 0)])
        XCTAssertTrue(audits[3].outlines.isEmpty)
        // Navigation is the inspected anchor; the T026 query/host binding owns
        // .navigateBookmark. T027 does not publish or synthesize a session commit.
    }

    func testNestedRemovalSplicesChildrenAndPreservesOtherNativeObjects() async throws {
        let fixtures = try await fixture()
        let original = try await bookmarkQualificationIO { BookmarkIndependentAudit.nestedPDF() }
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        let imported = try await inspect(original, manifest, [], fixtures)
        XCTAssertEqual(imported.map(\.title), ["Parent", "Child", "Sibling"])
        let parent = try XCTUnwrap(imported.first)
        let renamed = try await mutate(original, manifest, imported, .renameBookmark(id: parent.id, title: "Parent renamed"), fixtures)
        XCTAssertEqual(renamed.bookmarks.map(\.id), imported.map(\.id))
        let removed = try await mutate(renamed.bytes, manifest, renamed.bookmarks, .removeBookmark(id: parent.id), fixtures)
        XCTAssertEqual(removed.bookmarks, Array(imported.dropFirst()))
        let before = try await bookmarkQualificationIO { try BookmarkIndependentAudit.read(original) }
        let after = try await bookmarkQualificationIO { try BookmarkIndependentAudit.read(removed.bytes) }
        XCTAssertEqual(before.pages, after.pages); XCTAssertEqual(before.info, after.info)
        XCTAssertEqual(after.outlines, [.init(title: "Child", ordinal: 1, x: 40, y: 80, depth: 0),
            .init(title: "Sibling", ordinal: 0, x: 30, y: 70, depth: 0)])
    }

    func testStaleOrDuplicateBindingsAndInvalidAnchorsRefuseWithoutStage() async throws {
        let fixtures = try await fixture()
        let bytes = try XCTUnwrap(fixtures.originals["a.pdf"])
        let manifest = PageManifest(pageIDs: (0..<3).map { _ in PageID(rawValue: UUID()) })
        let id = UUID(), anchor = ReaderAnchor(pageID: manifest.pageIDs[0], point: PDFPoint(x: 72, y: 700))
        let added = try await mutate(bytes, manifest, [], .addBookmark(id: id, title: "Bound", anchor: anchor), fixtures)
        let stale = [ReaderBookmark(id: id, title: "Different", anchor: anchor)]
        try await refusal(added.bytes, manifest, stale, .renameBookmark(id: id, title: "Bad"), fixtures, expected: .revisionConflict)
        try await refusal(added.bytes, manifest, added.bookmarks + added.bookmarks,
            .removeBookmark(id: id), fixtures, expected: .revisionConflict)
        try await refusal(added.bytes, manifest, added.bookmarks, .addBookmark(id: id, title: "Duplicate", anchor: anchor),
            fixtures, expected: .revisionConflict)
        try await refusal(added.bytes, manifest, [], .removeBookmark(id: id), fixtures, expected: .revisionConflict)
        for point in [PDFPoint(x: -1, y: 700), PDFPoint(x: 72, y: 793)] {
            try await refusal(bytes, manifest, [], .addBookmark(id: UUID(), title: "Outside",
                anchor: ReaderAnchor(pageID: manifest.pageIDs[0], point: point)), fixtures, expected: .unsupportedContent)
        }
        try await refusal(bytes, manifest, [], .addBookmark(id: UUID(), title: "Missing page",
            anchor: ReaderAnchor(pageID: PageID(rawValue: UUID()), point: anchor.point)), fixtures, expected: .revisionConflict)
    }

    func testLockedInputAndUnsupportedOutlineActionRefuseWithoutStage() async throws {
        let fixtures = try await fixture()
        let manifest = PageManifest(pageIDs: (0..<3).map { _ in PageID(rawValue: UUID()) })
        let command = ReaderCommand.addBookmark(id: UUID(), title: "Blocked",
            anchor: ReaderAnchor(pageID: manifest.pageIDs[0], point: PDFPoint(x: 72, y: 700)))
        try await refusal(XCTUnwrap(fixtures.originals["locked.pdf"]), manifest, [], command, fixtures, expected: .passwordRequired)
        let remote = try await bookmarkQualificationIO { BookmarkIndependentAudit.nestedPDF(remote: true) }
        let two = PageManifest(pageIDs: Array(manifest.pageIDs.prefix(2)))
        try await refusal(remote, two, [], command, fixtures, expected: .unsupportedContent)
    }

    func testCyclicOutlineAndOversizedTitleRefuseWithoutStage() async throws {
        let fixtures = try await fixture()
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        let command = ReaderCommand.addBookmark(id: UUID(), title: "Blocked",
            anchor: ReaderAnchor(pageID: manifest.pageIDs[0], point: PDFPoint(x: 20, y: 100)))
        let cyclic = try await bookmarkQualificationIO { BookmarkIndependentAudit.nestedPDF(cycle: true) }
        try await refusal(cyclic, manifest, [], command, fixtures, expected: .unsupportedContent)
        let oversized = try await bookmarkQualificationIO { BookmarkIndependentAudit.nestedPDF(oversizedTitle: true) }
        try await refusal(oversized, manifest, [], command, fixtures, expected: .resourceLimit)
    }

    func testFingerprintMismatchAndSourceStageAliasCannotProduceBytes() async throws {
        let fixtures = try await fixture()
        let bytes = try XCTUnwrap(fixtures.originals["a.pdf"])
        let manifest = PageManifest(pageIDs: (0..<3).map { _ in PageID(rawValue: UUID()) })
        let command = ReaderCommand.addBookmark(id: UUID(), title: "Never applied",
            anchor: ReaderAnchor(pageID: manifest.pageIDs[0], point: PDFPoint(x: 72, y: 700)))
        for alias in [false, true] {
            let files = try await BookmarkQualificationFiles.make(bytes, manifest, command, [], fixtures.root,
                wrongHash: !alias, alias: alias)
            let client = DocumentWorkerClient()
            do {
                // Admission can reject locally or return a correlated worker error.
                var refused = false
                do {
                    let reply = try await client.execute(files.request, credential: nil,
                        sources: [files.source], stages: [alias ? files.source : files.stage])
                    refused = reply.error != nil
                    XCTAssertNil(reply.stage)
                } catch { refused = error is OperationError }
                XCTAssertTrue(refused)
                let result = try await files.read()
                XCTAssertEqual(result.source, bytes); XCTAssertTrue(result.stage.isEmpty)
            } catch { client.close(); try? await files.close(); throw error }
            client.close(); try await files.close()
        }
    }

    func testAlreadyCancelledNativeRequestDoesNotProduceStage() async throws {
        let fixtures = try await fixture()
        let bytes = try XCTUnwrap(fixtures.originals["a.pdf"])
        let manifest = PageManifest(pageIDs: (0..<3).map { _ in PageID(rawValue: UUID()) })
        let files = try await BookmarkQualificationFiles.make(bytes, manifest,
            .addBookmark(id: UUID(), title: "Cancelled", anchor: ReaderAnchor(pageID: manifest.pageIDs[0],
                point: PDFPoint(x: 72, y: 700))), [], fixtures.root)
        let client = DocumentWorkerClient()
        do {
            let code = await Task { @MainActor () -> OperationErrorCode? in
                withUnsafeCurrentTask { $0?.cancel() }
                do {
                    let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
                    return reply.error?.code
                } catch { return (error as? OperationError)?.code }
            }.value
            XCTAssertEqual(code, .cancelled)
            let result = try await files.read()
            XCTAssertTrue(result.stage.isEmpty); XCTAssertEqual(result.source, bytes)
        } catch { client.close(); try? await files.close(); throw error }
        client.close(); try await files.close()
    }

    /// Diagnostic capture only: a refused candidate is NOT a positive stage.


    private func fixture() async throws -> ReaderOwnedFixtures {
        let fixtures = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await fixtures.finish() }
        return fixtures
    }
    private func mutate(_ bytes: Data, _ manifest: PageManifest, _ known: [ReaderBookmark],
        _ command: ReaderCommand, _ fixtures: ReaderOwnedFixtures) async throws -> BookmarkQualificationProduct {
        let files = try await BookmarkQualificationFiles.make(bytes, manifest, command, known, fixtures.root)
        let client = DocumentWorkerClient()
        do {
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error, "A refusal does not qualify a positive bookmark stage")
            let receipt = try XCTUnwrap(reply.stage), bookmarks = try XCTUnwrap(reply.readerBookmarks)
            let result = try await files.read()
            XCTAssertFalse(result.stage.isEmpty)
            XCTAssertTrue(result.stage.starts(with: Data("%PDF-".utf8)))
            XCTAssertEqual(receipt.byteCount, Int64(result.stage.count))
            XCTAssertEqual(receipt.contentHash, bookmarkQualificationHash(result.stage))
            XCTAssertEqual(result.source, bytes); XCTAssertTrue(client.foundationDrained)
            try reply.cleanup?.validate(for: files.request)
            client.close(); try await files.close()
            return BookmarkQualificationProduct(bytes: result.stage, bookmarks: bookmarks)
        } catch { client.close(); try? await files.close(); throw error }
    }
    private func inspect(_ bytes: Data, _ manifest: PageManifest, _ known: [ReaderBookmark],
        _ fixtures: ReaderOwnedFixtures) async throws -> [ReaderBookmark] {
        let files = try await BookmarkQualificationFiles.make(bytes, manifest, .describe, known, fixtures.root, phase: .readerInspect)
        let client = DocumentWorkerClient()
        do {
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [])
            XCTAssertNil(reply.error); XCTAssertNil(reply.stage)
            let bookmarks = try XCTUnwrap(reply.readerBookmarks)
            let result = try await files.read()
            XCTAssertTrue(result.stage.isEmpty); XCTAssertEqual(result.source, bytes)
            XCTAssertTrue(client.foundationDrained)
            client.close(); try await files.close()
            return bookmarks
        } catch { client.close(); try? await files.close(); throw error }
    }
    private func refusal(_ bytes: Data, _ manifest: PageManifest, _ known: [ReaderBookmark], _ command: ReaderCommand,
        _ fixtures: ReaderOwnedFixtures, expected: OperationErrorCode) async throws {
        let files = try await BookmarkQualificationFiles.make(bytes, manifest, command, known, fixtures.root)
        let client = DocumentWorkerClient()
        do {
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, expected); XCTAssertNil(reply.stage); XCTAssertNil(reply.readerBookmarks)
            let result = try await files.read()
            XCTAssertTrue(result.stage.isEmpty); XCTAssertEqual(result.source, bytes)
            XCTAssertTrue(client.foundationDrained)
        } catch let error as OperationError where error.code == expected {
            // Closed host admission may reject this malformed map before RPC.
            let result = try await files.read()
            XCTAssertTrue(result.stage.isEmpty); XCTAssertEqual(result.source, bytes)
            XCTAssertTrue(client.foundationDrained)
        } catch { client.close(); try? await files.close(); throw error }
        client.close(); try await files.close()
    }
}

private nonisolated struct BookmarkQualificationProduct: Sendable { let bytes: Data; let bookmarks: [ReaderBookmark] }
private nonisolated func bookmarkQualificationHash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}
/// Synthetic fixture/file/readback work uses the existing test native queue.
/// This is not a worker producer and creates no second execution policy.
private nonisolated func bookmarkQualificationIO<T: Sendable>(
    _ work: @escaping @Sendable () throws -> T) async throws -> T {
    // Fixture-only SDK work; the worker's execution queue is not a host API.
    try await Task.detached { try autoreleasepool(invoking: work) }.value
}

private nonisolated struct BookmarkQualificationFiles: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle
    let request: FoundationStageRequest
    static func make(_ bytes: Data, _ manifest: PageManifest, _ command: ReaderCommand, _ known: [ReaderBookmark],
        _ parent: URL, phase: FoundationStagePhase = .readerBookmark, wrongHash: Bool = false, alias: Bool = false) async throws -> Self {
        try await bookmarkQualificationIO {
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
                let hash = wrongHash ? String(repeating: "0", count: 64) : bookmarkQualificationHash(bytes)
                let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
                let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                    command: .reader(command: command), idempotencyKey: UUID())
                let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                    revision: RevisionBinding(revisionID: revision, contentHash: hash),
                    identity: SourceIdentity(resourceIdentifier: try identity(sourceFD), contentHash: hash), byteCount: Int64(bytes.count))
                let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [source],
                    stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: try identity(alias ? sourceFD : stageFD),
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
        try await bookmarkQualificationIO { (try Self.read(source), try Self.read(stage)) }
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
        try await bookmarkQualificationIO {
            defer { try? FileManager.default.removeItem(at: root) }
            defer { try? stage.close() }
            try source.close()
        }
    }
}

/// Independent CG object readback plus PDFKit text checks. It never calls the
/// producer's inspect or parses a typed reply as evidence that PDF bytes changed.
private nonisolated enum BookmarkIndependentAudit {
    struct Outline: Equatable, Sendable { let title: String; let ordinal: Int; let x: Double; let y: Double; let depth: Int }
    struct Page: Equatable, Sendable {
        let media: CGRect, crop: CGRect
        let rotation: Int32
        let text: String
        let content: [Data]
        let annotationContents: [String]
    }
    struct Audit: Sendable { let pages: [Page]; let info: [String: String]; let outlines: [Outline] }
    static func read(_ bytes: Data) throws -> Audit {
        guard let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              let catalog = cg.catalog, let native = PDFDocument(data: bytes), !native.isLocked,
              cg.numberOfPages == native.pageCount else { throw OperationError(code: .verificationFailed) }
        var pages: [Page] = []
        for index in 0..<cg.numberOfPages {
            guard let page = cg.page(at: index + 1), let pageDictionary = page.dictionary,
                  let text = native.page(at: index)?.string else { throw OperationError(code: .verificationFailed) }
            var streams: [Data] = [], content: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(pageDictionary, "Contents", &content), let content {
                if CGPDFObjectGetType(content) == .stream {
                    var stream: CGPDFStreamRef?
                    guard CGPDFObjectGetValue(content, .stream, &stream), let stream else { throw OperationError(code: .verificationFailed) }
                    streams.append(try decoded(stream))
                } else {
                    var array: CGPDFArrayRef?
                    guard CGPDFObjectGetValue(content, .array, &array), let array else { throw OperationError(code: .verificationFailed) }
                    for offset in 0..<CGPDFArrayGetCount(array) {
                        var stream: CGPDFStreamRef?
                        guard CGPDFArrayGetStream(array, offset, &stream), let stream else { throw OperationError(code: .verificationFailed) }
                        streams.append(try decoded(stream))
                    }
                }
            }
            var annotations: CGPDFArrayRef?, contents: [String] = []
            if CGPDFDictionaryGetArray(pageDictionary, "Annots", &annotations), let annotations {
                for offset in 0..<CGPDFArrayGetCount(annotations) {
                    var annotation: CGPDFDictionaryRef?
                    guard CGPDFArrayGetDictionary(annotations, offset, &annotation), let annotation else { throw OperationError(code: .verificationFailed) }
                    contents.append(try string(annotation, "Contents"))
                }
            }
            pages.append(Page(media: page.getBoxRect(.mediaBox), crop: page.getBoxRect(.cropBox), rotation: page.rotationAngle,
                text: text, content: streams, annotationContents: contents))
        }
        var info: [String: String] = [:]
        if let dictionary = cg.info {
            for key in ["Title", "Author", "Subject"] {
                var value: CGPDFStringRef?
                if CGPDFDictionaryGetString(dictionary, key, &value), let value,
                   let text = CGPDFStringCopyTextString(value) { info[key] = text as String }
            }
        }
        var root: CGPDFDictionaryRef?, outlines: [Outline] = []
        if CGPDFDictionaryGetDictionary(catalog, "Outlines", &root), let root {
            var seen: [CGPDFDictionaryRef] = []
            try walk(root, depth: 0, cg: cg, result: &outlines, seen: &seen)
        }
        return Audit(pages: pages, info: info, outlines: outlines)
    }
    private static func walk(_ parent: CGPDFDictionaryRef, depth: Int, cg: CGPDFDocument,
        result: inout [Outline], seen: inout [CGPDFDictionaryRef]) throws {
        guard depth <= 32 else { throw OperationError(code: .verificationFailed) }
        var child: CGPDFDictionaryRef?
        _ = CGPDFDictionaryGetDictionary(parent, "First", &child)
        while let node = child {
            guard result.count < 1024, !seen.contains(where: { $0 == node }) else { throw OperationError(code: .verificationFailed) }
            seen.append(node)
            var destination: CGPDFArrayRef?, action: CGPDFDictionaryRef?
            if !CGPDFDictionaryGetArray(node, "Dest", &destination) {
                guard CGPDFDictionaryGetDictionary(node, "A", &action), let action,
                      CGPDFDictionaryGetArray(action, "D", &destination) else { throw OperationError(code: .verificationFailed) }
            }
            guard let destination, CGPDFArrayGetCount(destination) == 5 else { throw OperationError(code: .verificationFailed) }
            var page: CGPDFDictionaryRef?, mode: UnsafePointer<CChar>?, x: CGPDFReal = 0, y: CGPDFReal = 0
            guard CGPDFArrayGetDictionary(destination, 0, &page), let page,
                  CGPDFArrayGetName(destination, 1, &mode), let mode, String(cString: mode) == "XYZ",
                  CGPDFArrayGetNumber(destination, 2, &x), CGPDFArrayGetNumber(destination, 3, &y),
                  let ordinal = (0..<cg.numberOfPages).first(where: { cg.page(at: $0 + 1)?.dictionary == page }) else {
                throw OperationError(code: .verificationFailed)
            }
            result.append(Outline(title: try string(node, "Title"), ordinal: ordinal, x: Double(x), y: Double(y), depth: depth))
            try walk(node, depth: depth + 1, cg: cg, result: &result, seen: &seen)
            child = nil; _ = CGPDFDictionaryGetDictionary(node, "Next", &child)
        }
    }
    private static func decoded(_ stream: CGPDFStreamRef) throws -> Data {
        var format = CGPDFDataFormat.raw
        guard let bytes = CGPDFStreamCopyData(stream, &format), format == .raw else { throw OperationError(code: .verificationFailed) }
        return bytes as Data
    }
    private static func string(_ dictionary: CGPDFDictionaryRef, _ key: String) throws -> String {
        var value: CGPDFStringRef?
        guard CGPDFDictionaryGetString(dictionary, key, &value), let value,
              let text = CGPDFStringCopyTextString(value) else { throw OperationError(code: .verificationFailed) }
        return text as String
    }
    static func nestedPDF(remote: Bool = false, cycle: Bool = false, oversizedTitle: Bool = false) -> Data {
        let first = "BT /F1 14 Tf 20 120 Td (nested first) Tj ET\n"
        let second = "BT /F1 14 Tf 20 120 Td (nested second) Tj ET\n"
        let destination = remote ? "/A << /S /URI /URI (https://example.invalid/never-open) >>" : "/Dest [3 0 R /XYZ 20 100 null]"
        let parentTitle = oversizedTitle ? String(repeating: "A", count: 4_097) : "Parent"
        let childNext = cycle ? " /Next 11 0 R" : ""
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /Outlines 9 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /Font << /F1 7 0 R >> >> /Contents 5 0 R /Annots [13 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Rotate 90 /Resources << /Font << /F1 7 0 R >> >> /Contents 6 0 R >>",
            "<< /Length \(first.utf8.count) >>\nstream\n\(first)endstream",
            "<< /Length \(second.utf8.count) >>\nstream\n\(second)endstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Title (Bookmark fixture) /Author (Synthetic) /Subject (Preserve) >>",
            "<< /Type /Outlines /First 10 0 R /Last 12 0 R /Count 3 >>",
            "<< /Title (\(parentTitle)) /Parent 9 0 R /First 11 0 R /Last 11 0 R /Next 12 0 R /Count 1 \(destination) >>",
            "<< /Title (Child) /Parent 10 0 R\(childNext) /Dest [4 0 R /XYZ 40 80 null] >>",
            "<< /Title (Sibling) /Parent 9 0 R /Prev 10 0 R /Dest [3 0 R /XYZ 30 70 null] >>",
            "<< /Type /Annot /Subtype /Text /Rect [10 10 30 30] /Contents (kept annotation) /Name /Note >>"
        ]
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 8 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
}
