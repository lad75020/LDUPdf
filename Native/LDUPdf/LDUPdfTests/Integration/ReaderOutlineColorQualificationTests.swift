import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// SOURCE ONLY: signed production-worker positives and same-source loss controls.
/// This file never invokes a host copy of ReaderBookmarkVerifier.
@MainActor final class ReaderOutlineColorQualificationTests: XCTestCase {
    func testSignedCapturedOriginalAndAppliedPairRenamePreservesColorAndCanaries() async throws {
        let fixtures = try await fixture()
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        for source in [try ReaderColorCapturedPDFs.original(), try ReaderColorCapturedPDFs.applied()] {
            let known = try await inspect(source, manifest, [], fixtures)
            XCTAssertEqual(Array(known.map(\.title).suffix(2)), ["Child", "Sibling"])
            let selected = try XCTUnwrap(known.first)
            let product = try await mutate(source, manifest, known,
                .renameBookmark(id: selected.id, title: "Color qualified rename"), fixtures)
            let originalAudit = try await readerColorIO { try ReaderColorAudit.read(source) }
            let finalAudit = try await readerColorIO { try ReaderColorAudit.read(product.bytes) }
            XCTAssertEqual(originalAudit.pages, finalAudit.pages); XCTAssertEqual(originalAudit.info, finalAudit.info)
            let colors = try await readerColorIO {
                try [source, product.bytes].map {
                    try ReaderOutlineColorTokens.read($0, parents: [nil, 0, nil], counts: [1, nil, nil], safePoint: {})
                }
            }
            XCTAssertEqual(colors[0], colors[1]); XCTAssertNotNil(colors[1][2])
            let reopened = try await inspect(product.bytes, manifest, product.bookmarks, fixtures)
            XCTAssertEqual(reopened, product.bookmarks)
        }
    }

    func testSignedRichPrivateParentColorRenameSpliceAndPairedConservationLosses() async throws {
        let fixtures = try await fixture()
        let source = try await readerColorIO { ReaderColorAudit.nestedPDF() }
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        let known = try await inspect(source, manifest, [], fixtures)
        let selected = try XCTUnwrap(known.first)
        let command = ReaderCommand.renameBookmark(id: selected.id, title: "Rich rename")
        let renamed = try await mutate(source, manifest, known, command, fixtures)
        let spliced = try await mutate(renamed.bytes, manifest, renamed.bookmarks, .removeBookmark(id: selected.id), fixtures)
        XCTAssertEqual(spliced.bookmarks.map(\.title), ["Child", "Sibling"])
        let audits = try await readerColorIO {
            try [source, renamed.bytes, spliced.bytes].map { try ReaderColorAudit.read($0) }
        }
        for audit in audits.dropFirst() { XCTAssertEqual(audit.pages, audits[0].pages); XCTAssertEqual(audit.info, audits[0].info) }
        let colors = try await readerColorIO {
            let first = try ReaderOutlineColorTokens.read(source, parents: [nil, 0, nil], counts: [1, nil, nil], safePoint: {})
            let last = try ReaderOutlineColorTokens.read(spliced.bytes, parents: [nil, nil], counts: [nil, nil], safePoint: {})
            return (first[2], last[1])
        }
        XCTAssertEqual(colors.0, colors.1)
        let canaries = try await readerColorIO {
            try [source, renamed.bytes, spliced.bytes].map { try ReaderColorAudit.siblingCanaries($0) }
        }
        XCTAssertEqual(canaries[0], canaries[1]); XCTAssertEqual(canaries[0], canaries[2])
        #if DEBUG
        // Existing REAL final-candidate perturbations; no new producer/proof hook.
        for mode in [FoundationQualificationMode.loseMetadata, .loseLink, .changedStream, .changedNumber, .loseForm] {
            try await refuse(source, manifest, known, command, fixtures, mode: mode, expected: .fidelityRequiresReview)
        }
        #endif
    }
    #if DEBUG
    func testSignedFinalCandidateColorTokenLossIsRefused() async throws {
        try await pairedOutlineLoss(.readerColorTokenLoss)
    }
    func testSignedFinalCandidateOutlineFlagsLossIsRefused() async throws {
        try await pairedOutlineLoss(.readerOutlineFlagsLoss)
    }
    func testSignedFinalCandidateOutlinePrivateLossIsRefused() async throws {
        try await pairedOutlineLoss(.readerOutlinePrivateLoss)
    }
    private func pairedOutlineLoss(_ mode: FoundationQualificationMode) async throws {
        let fixtures = try await fixture()
        let source = try await readerColorIO { ReaderColorAudit.nestedPDF() }
        let manifest = PageManifest(pageIDs: (0..<2).map { _ in PageID(rawValue: UUID()) })
        let known = try await inspect(source, manifest, [], fixtures)
        let selected = try XCTUnwrap(known.first)
        let command = ReaderCommand.renameBookmark(id: selected.id, title: "Paired retained outline rename")
        let client = DocumentWorkerClient()
        defer { client.close() }
        let baseline = try await mutate(source, manifest, known, command, fixtures, using: client)
        try await refuse(source, manifest, known, command, fixtures, mode: mode,
            expected: .fidelityRequiresReview, using: client)
        // A normal fidelity refusal must leave this same signed client reusable.
        let fresh = try await mutate(source, manifest, known, command, fixtures, using: client)
        XCTAssertEqual(baseline.bookmarks, fresh.bookmarks)
        let preserved = try await readerColorIO {
            try [source, baseline.bytes, fresh.bytes].map { bytes in
                let audit = try ReaderColorAudit.read(bytes)
                let canaries = try ReaderColorAudit.siblingCanaries(bytes)
                let colors = try ReaderOutlineColorTokens.read(bytes,
                    parents: [nil, 0, nil], counts: [1, nil, nil], safePoint: {})
                return (audit, canaries, colors)
            }
        }
        for value in preserved.dropFirst() {
            XCTAssertEqual(value.0.pages, preserved[0].0.pages)
            XCTAssertEqual(value.0.info, preserved[0].0.info)
            XCTAssertEqual(value.1, preserved[0].1)
            XCTAssertEqual(value.2, preserved[0].2)
        }
    }
    private func refuse(_ bytes: Data, _ manifest: PageManifest, _ known: [ReaderBookmark], _ command: ReaderCommand,
        _ fixtures: ReaderOwnedFixtures, mode: FoundationQualificationMode? = nil, expected: OperationErrorCode,
        using existingClient: DocumentWorkerClient? = nil) async throws {
        let files = try await ReaderColorFiles.make(bytes, manifest, command, known, fixtures.root)
        let client = existingClient ?? DocumentWorkerClient()
        do {
            if let mode { client.armFoundationForQualification(mode) }
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, expected)
            XCTAssertNil(reply.stage); XCTAssertNil(reply.readerBookmarks); XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.readerDescription)
            let cleanup = try XCTUnwrap(reply.cleanup); try cleanup.validate(for: files.request)
            let result = try await files.read(); XCTAssertTrue(result.stage.isEmpty); XCTAssertEqual(result.source, bytes)
            XCTAssertTrue(client.foundationDrained)
            if existingClient != nil {
                let observed = try XCTUnwrap(client.lastFoundationObservationForQualification)
                XCTAssertEqual(observed.operationID, files.request.transport.operation.operationID)
                XCTAssertEqual(observed.phase, .finished)
                XCTAssertTrue(observed.nativeEntered); XCTAssertTrue(observed.nativeBalanced)
                XCTAssertEqual(observed.activeNativeJobs, 0); XCTAssertFalse(observed.wrote)
                XCTAssertTrue(observed.cleanupComplete); XCTAssertEqual(observed.closePasses, 1)
                XCTAssertEqual(observed.closedHandles, cleanup.closed)
                let handles = try client.qualificationSnapshot()
                XCTAssertEqual(handles.ownedHandleCount, 0)
                XCTAssertEqual(handles.duplicatedHandleCount, handles.closedHandleCount)
                XCTAssertEqual(handles.closeFailureCount, 0)
            }
        } catch { client.close(); try? await files.close(); throw error }
        if existingClient == nil { client.close() }; try await files.close()
    }
    #endif
    private func fixture() async throws -> ReaderOwnedFixtures {
        let fixtures = try await ReaderOwnedFixtures.make()
        addTeardownBlock { try await fixtures.finish() }
        return fixtures
    }
    private func mutate(_ bytes: Data, _ manifest: PageManifest, _ known: [ReaderBookmark],
        _ command: ReaderCommand, _ fixtures: ReaderOwnedFixtures,
        using existingClient: DocumentWorkerClient? = nil) async throws -> ReaderColorProduct {
        let files = try await ReaderColorFiles.make(bytes, manifest, command, known, fixtures.root)
        let client = existingClient ?? DocumentWorkerClient()
        do {
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error, "A refusal does not qualify a positive bookmark stage")
            let receipt = try XCTUnwrap(reply.stage), bookmarks = try XCTUnwrap(reply.readerBookmarks)
            let result = try await files.read()
            XCTAssertFalse(result.stage.isEmpty); XCTAssertNotEqual(result.stage, bytes)
            XCTAssertTrue(result.stage.starts(with: Data("%PDF-".utf8)))
            XCTAssertEqual(receipt.byteCount, Int64(result.stage.count)); XCTAssertEqual(receipt.contentHash, readerColorHash(result.stage))
            XCTAssertEqual(result.source, bytes); XCTAssertTrue(client.foundationDrained)
            let cleanup = try XCTUnwrap(reply.cleanup); try cleanup.validate(for: files.request)
            if existingClient == nil { client.close() }; try await files.close()
            return ReaderColorProduct(bytes: result.stage, bookmarks: bookmarks)
        } catch { client.close(); try? await files.close(); throw error }
    }
    private func inspect(_ bytes: Data, _ manifest: PageManifest, _ known: [ReaderBookmark],
        _ fixtures: ReaderOwnedFixtures) async throws -> [ReaderBookmark] {
        let files = try await ReaderColorFiles.make(bytes, manifest, .describe, known, fixtures.root, phase: .readerInspect)
        let client = DocumentWorkerClient()
        do {
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [])
            XCTAssertNil(reply.error); XCTAssertNil(reply.stage)
            let bookmarks = try XCTUnwrap(reply.readerBookmarks)
            let result = try await files.read(); XCTAssertTrue(result.stage.isEmpty); XCTAssertEqual(result.source, bytes)
            XCTAssertTrue(client.foundationDrained)
            client.close(); try await files.close()
            return bookmarks
        } catch { client.close(); try? await files.close(); throw error }
    }
}

private nonisolated struct ReaderColorProduct: Sendable { let bytes: Data; let bookmarks: [ReaderBookmark] }
private nonisolated func readerColorHash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}
/// Synthetic fixture/file/readback work uses the existing test native queue.
/// This is not a worker producer and creates no second execution policy.
private nonisolated func readerColorIO<T: Sendable>(
    _ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        NativeExecutionLane.queue.async {
            do { continuation.resume(returning: try autoreleasepool(invoking: work)) }
            catch { continuation.resume(throwing: error) }
        }
    }
}

private nonisolated struct ReaderColorFiles: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle
    let request: FoundationStageRequest
    static func make(_ bytes: Data, _ manifest: PageManifest, _ command: ReaderCommand, _ known: [ReaderBookmark],
        _ parent: URL, phase: FoundationStagePhase = .readerBookmark) async throws -> Self {
        try await readerColorIO {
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
                let hash = readerColorHash(bytes)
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
        try await readerColorIO { (try Self.read(source), try Self.read(stage)) }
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
        try await readerColorIO {
            defer { try? FileManager.default.removeItem(at: root) }
            defer { try? stage.close() }
            try source.close()
        }
    }
}

/// Independent CG object readback plus PDFKit text checks. It never calls the
/// producer's inspect or parses a typed reply as evidence that PDF bytes changed.
private nonisolated enum ReaderColorAudit {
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
    struct SiblingCanaries: Equatable, Sendable {
        let flags: Int, value: String, parentValue: String, parentColor: [Int]
    }
    static func siblingCanaries(_ bytes: Data) throws -> SiblingCanaries {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              let catalog = document.catalog else { throw OperationError(code: .verificationFailed) }
        var root: CGPDFDictionaryRef?, sibling: CGPDFDictionaryRef?, nested: CGPDFDictionaryRef?, parent: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(catalog, "Outlines", &root), let root,
              CGPDFDictionaryGetDictionary(root, "Last", &sibling), let sibling,
              CGPDFDictionaryGetDictionary(sibling, "FixturePrivate", &nested), let nested,
              CGPDFDictionaryGetDictionary(nested, "Parent", &parent), let parent else { throw OperationError(code: .verificationFailed) }
        var flags: CGPDFInteger = 0, color: CGPDFArrayRef?
        guard CGPDFDictionaryGetInteger(sibling, "F", &flags),
              CGPDFDictionaryGetArray(parent, "C", &color), let color, CGPDFArrayGetCount(color) == 3 else { throw OperationError(code: .verificationFailed) }
        var components: [Int] = []
        for index in 0..<3 {
            var value: CGPDFInteger = 0
            guard CGPDFArrayGetInteger(color, index, &value) else { throw OperationError(code: .verificationFailed) }
            components.append(Int(value))
        }
        return SiblingCanaries(flags: Int(flags), value: try string(nested, "Value"),
            parentValue: try string(parent, "Value"), parentColor: components)
    }
    static func nestedPDF(remote: Bool = false, cycle: Bool = false, oversizedTitle: Bool = false,
                          includeOutlines: Bool = true) -> Data {
        let first = "BT /F1 14 Tf 20 120 Td (nested first) Tj ET\n"
        let second = "BT /F1 14 Tf 20 120 Td (nested second) Tj ET\n"
        let destination = remote ? "/A << /S /URI /URI (https://example.invalid/never-open) >>" : "/Dest [3 0 R /XYZ 20 100 null]"
        let parentTitle = oversizedTitle ? String(repeating: "A", count: 4_097) : "Parent"
        let childNext = cycle ? " /Next 11 0 R" : ""
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R\(includeOutlines ? " /Outlines 9 0 R" : "") >>",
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
            "<< /Title (Sibling) /F 2 /C [0.2 0.4 0.6] /FixturePrivate << /Value (retain me) /Parent << /C [1 2 3] /Value (private parent canary) >> >> /Parent 9 0 R /Prev 10 0 R /Dest [3 0 R /XYZ 30 70 null] >>",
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
