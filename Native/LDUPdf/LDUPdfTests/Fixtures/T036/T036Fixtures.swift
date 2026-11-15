import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

nonisolated struct T036FixtureBinding: Sendable {
    let root: URL
    let session: SessionID
    let revision: RevisionID
    let pages: [PageID]
    var binding: OperationSourceBinding { .init(sessionID: session, revisionID: revision) }
    static func make() throws -> Self {
        // Parent supplies TMPDIR inside its owned qualification root. No fixed
        // /tmp path, user document or shared fixture is touched.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("T036-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return Self(root: root, session: .init(rawValue: UUID()), revision: .init(rawValue: UUID()),
                    pages: (0..<3).map { _ in .init(rawValue: UUID()) })
    }
}

/// Same signed-worker descriptor pattern as BookmarkQualificationFiles. All
/// files are unique test-owned children; sources are opened read-only.
nonisolated struct T036Files: Sendable {
    let root: URL, sourceURL: URL
    let original: Data
    let source: FileHandle, stage: FileHandle
    let request: FoundationStageRequest
    static func make(_ bytes: Data, _ f: T036FixtureBinding, _ command: EditingCommand,
                     previous: PresentationElement?, media: PDFRect?, wrongHash: Bool = false) throws -> Self {
        let root = f.root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let sourceURL = root.appendingPathComponent("selected.pdf"), stageURL = root.appendingPathComponent("private.pdf")
        var input: Int32 = -1, output: Int32 = -1
        do {
            try bytes.write(to: sourceURL, options: .withoutOverwriting)
            input = Darwin.open(sourceURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
            output = Darwin.open(stageURL.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard input >= 0, output >= 0 else { throw OperationError(code: .verificationFailed) }
            let hash = wrongHash ? String(repeating: "0", count: 64) : T036Fixtures.hash(bytes)
            let operation = OperationRequest(operationID: UUID(), sessionID: f.session, expectedRevisionID: f.revision,
                command: .content(command: command), idempotencyKey: UUID())
            let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: f.session,
                revision: .init(revisionID: f.revision, contentHash: hash),
                identity: .init(resourceIdentifier: try identity(input), contentHash: hash), byteCount: Int64(bytes.count))
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [source],
                stage: .init(stageID: UUID(), resourceIdentifier: try identity(output), byteLimit: WorkerTransportCodec.maximumStageBytes))
            var request = FoundationStageRequest(transport: transport, manifest: .init(pageIDs: f.pages), phase: .presentationEdit)
            request.presentation = try PresentationEditingOptions(previous: previous, mediaBox: media)
            return Self(root: root, sourceURL: sourceURL, original: bytes,
                source: FileHandle(fileDescriptor: input, closeOnDealloc: false), stage: FileHandle(fileDescriptor: output, closeOnDealloc: false), request: request)
        } catch {
            if input >= 0 { _ = Darwin.close(input) }; if output >= 0 { _ = Darwin.close(output) }
            try? FileManager.default.removeItem(at: root); throw error
        }
    }
    private static func identity(_ fd: Int32) throws -> Data {
        var s = stat(); guard fstat(fd, &s) == 0 else { throw OperationError(code: .verificationFailed) }
        return Data([UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)].flatMap { n in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: n >> ($0 * 8)) }
        })
    }
    func readStage() throws -> Data {
        var s = stat(); guard fstat(stage.fileDescriptor, &s) == 0, s.st_size >= 0, s.st_size <= 32 * 1024 * 1024 else {
            throw OperationError(code: .verificationFailed)
        }
        var data = Data(count: Int(s.st_size))
        let count = data.withUnsafeMutableBytes { pread(stage.fileDescriptor, $0.baseAddress, $0.count, 0) }
        guard count == data.count else { throw OperationError(code: .verificationFailed) }; return data
    }
    func close() {
        // Check source integrity on every exit, including an unexpected positive
        // refusal, before deleting ONLY these fixture-owned files.
        do { XCTAssertEqual(try Data(contentsOf: sourceURL), original) }
        catch { XCTFail("T036 synthetic source could not be read during teardown") }
        try? source.close(); try? stage.close(); try? FileManager.default.removeItem(at: root)
    }
}

/// Independent fixture author and CG/PDFKit output reader. It neither invokes
/// PresentationService inspection nor trusts its returned tag/text inventories.
nonisolated enum T036Fixtures {
    struct Audit {
        let text: [String], pixels: [Data], boxes: [[CGRect]], tags: [[String]]
    }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func pdf(duplicateTag: String? = nil, info: String? = nil, trailerID: String? = nil, richCanaries: Bool = false,
                    selectedStreamProfile: String? = nil) -> Data {
        var bodies = ["<< /Type /Catalog /Pages 2 0 R /Lang (en) >>",
                      "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>"]
        for i in 0..<3 {
            bodies.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [0 0 300 400] /Resources << >> /Contents \(6+i) 0 R >>")
        }
        for i in 0..<3 {
            let content: String
            if i == 0, let tag = duplicateTag {
                content = (0..<2).map { _ in "/LDUPdfPresentation << /Tag (\(tag)) >> BDC\nq 1 0 0 rg 20 20 40 30 re f Q\nEMC\n" }.joined()
            } else {
                content = "q \(i == 1 ? "0 0 1" : "1 0 0") rg \(20 + i * 10) 20 40 30 re f Q\n" +
                    (richCanaries && i == 1 ? "q 10 0 0 10 200 200 cm /Im1 Do Q\n" : "")
            }
            bodies.append("<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream")
        }
        if richCanaries {
            bodies[3] = bodies[3].replacingOccurrences(of: "/Resources << >>", with:
                "/Resources << /Font << /Unused 9 0 R >> /XObject << /Im1 10 0 R >> >>")
            bodies.append("<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>")
            bodies.append("<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode /Length 7 >>\nstream\nFF0000>\nendstream")
        }
        if let profile = selectedStreamProfile {
            let extra = "/ReviewPrivate (selected-stream-canary) "
            if profile == "private-single" || profile == "private-first" {
                bodies[5] = bodies[5].replacingOccurrences(of: "<< /Length", with: "<< " + extra + "/Length")
            }
            if profile != "private-single" {
                let next = bodies.count + 1, content = "q\nQ\n"
                bodies.append("<< \(profile == "private-last" ? extra : "")/Length \(content.utf8.count) >>\nstream\n\(content)endstream")
                bodies[2] = bodies[2].replacingOccurrences(of: "/Contents 6 0 R", with: "/Contents [6 0 R \(next) 0 R]")
            }
        }
        if let info { bodies.append(info) }
        var data = Data("%PDF-1.7\n".utf8), offsets = [Int]()
        for (i, body) in bodies.enumerated() { offsets.append(data.count); data.append(Data("\(i+1) 0 obj\n\(body)\nendobj\n".utf8)) }
        let xref = data.count
        data.append(Data("xref\n0 \(bodies.count+1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(bodies.count+1) /Root 1 0 R\(info == nil ? "" : " /Info \(bodies.count) 0 R")\(trailerID.map { " /ID " + $0 } ?? "") >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
    static func restrictedPDF(_ bytes: Data, openingPassword: String = "synthetic-user") throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        return try XCTUnwrap(document.dataRepresentation(options: [PDFDocumentWriteOption.ownerPasswordOption: "synthetic-owner", PDFDocumentWriteOption.userPasswordOption: openingPassword, PDFDocumentWriteOption.accessPermissionsOption: 0]))
    }
    static func selector(_ f: T036FixtureBinding, bytes: Data, ordinal: Int, object: Int, rect: CGRect) throws -> ContentSelector {
        let point: (CGFloat, CGFloat) -> PDFPoint = { .init(x: Double($0), y: Double($1)) }
        let quad = PDFQuad(lowerLeft: point(rect.minX, rect.minY), lowerRight: point(rect.maxX, rect.minY),
                           upperRight: point(rect.maxX, rect.maxY), upperLeft: point(rect.minX, rect.maxY))
        let fingerprint = hash(Data((hash(bytes) + ":" + f.session.rawValue.uuidString + ":" + f.revision.rawValue.uuidString + ":" + f.pages[ordinal].rawValue.uuidString).utf8))
        return try ContentSelector(token: .init(sessionID: f.session, revisionID: f.revision, pageID: f.pages[ordinal],
            engineObjectLocator: "pdfium:page-object:\(object)", boundingQuads: [quad], contentFingerprint: fingerprint))
    }
    static func info(_ bytes: Data) throws -> [String: String] {
        let cg = try document(bytes); var result = [String: String]()
        if let dictionary = cg.info {
            for key in ["Title", "Author", "Subject", "Keywords"] {
                var value: CGPDFStringRef?
                if CGPDFDictionaryGetString(dictionary, key, &value), let value, let text = CGPDFStringCopyTextString(value) { result[key] = text as String }
            }
        }
        return result
    }
    static func audit(_ bytes: Data) throws -> Audit {
        let cg = try document(bytes), kit = try XCTUnwrap(PDFDocument(data: bytes))
        var text = [String](), pixels = [Data](), boxes = [[CGRect]](), tags = [[String]]()
        for i in 0..<cg.numberOfPages {
            let page = try XCTUnwrap(cg.page(at: i+1))
            text.append(kit.page(at: i)?.string ?? "")
            boxes.append([page.getBoxRect(.mediaBox), page.getBoxRect(.cropBox)])
            var buffer = Data(count: 300 * 400 * 4)
            try buffer.withUnsafeMutableBytes { ptr in
                let context = try XCTUnwrap(CGContext(data: ptr.baseAddress, width: 300, height: 400, bitsPerComponent: 8,
                    bytesPerRow: 1200, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 300, height: 400)); context.drawPDFPage(page)
            }
            pixels.append(Data(SHA256.hash(data: buffer)))
            // Use a CG scanner over ACTUAL saved streams and resolve named
            // properties. This fixture audit extracts only BDC tag parameters.
            let collected = T036TagCollector()
            let table = CGPDFOperatorTableCreate()!
            defer { CGPDFOperatorTableRelease(table) }
            CGPDFOperatorTableSetCallback(table, "BDC") { scanner, context in
                guard let context else { return }
                let result = Unmanaged<T036TagCollector>.fromOpaque(context).takeUnretainedValue()
                var object: CGPDFObjectRef?, name: UnsafePointer<CChar>?
                guard CGPDFScannerPopObject(scanner, &object), let object,
                      CGPDFScannerPopName(scanner, &name), let name, String(cString: name) == "LDUPdfPresentation" else { return }
                var dictionary: CGPDFDictionaryRef?
                if CGPDFObjectGetType(object) == .dictionary { _ = CGPDFObjectGetValue(object, .dictionary, &dictionary) }
                else if CGPDFObjectGetType(object) == .name {
                    var key: UnsafePointer<CChar>?
                    if CGPDFObjectGetValue(object, .name, &key), let key,
                       let resource = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "Properties", key) {
                        _ = CGPDFObjectGetValue(resource, .dictionary, &dictionary)
                    }
                }
                var tag: CGPDFStringRef?
                if let dictionary, CGPDFDictionaryGetString(dictionary, "Tag", &tag), let tag,
                   let value = CGPDFStringCopyTextString(tag) { result.tags.append(value as String) }
            }
            let stream = CGPDFContentStreamCreateWithPage(page)
            defer { CGPDFContentStreamRelease(stream) }
            let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(collected).toOpaque())
            defer { CGPDFScannerRelease(scanner) }
            XCTAssertTrue(CGPDFScannerScan(scanner)); tags.append(collected.tags)
        }
        return Audit(text: text, pixels: pixels, boxes: boxes, tags: tags)
    }
    static func assertSaved(_ bytes: Data, original: Data, kind: PresentationKindValue, text: String, pages: [Int], start: Int) throws {
        let before = try audit(original), after = try audit(bytes)
        XCTAssertEqual(after.text.count, 3); XCTAssertEqual(after.boxes, before.boxes)
        for i in 0..<3 {
            if let offset = pages.firstIndex(of: i) {
                XCTAssertEqual(after.tags[i].count, 1); XCTAssertTrue(after.tags[i][0].contains("/\(kind.rawValue)/"))
                XCTAssertNotEqual(after.pixels[i], before.pixels[i])
                if kind == .bates { XCTAssertTrue(after.text[i].contains(String(format: "DOC-%04d-X", start + offset))) }
                else if kind != .background { XCTAssertTrue(after.text[i].contains(text)) }
                if kind == .pageNumber { XCTAssertTrue(after.text[i].contains(String(i + 1))) }
            } else { XCTAssertEqual(after.pixels[i], before.pixels[i]); XCTAssertEqual(after.text[i], before.text[i]); XCTAssertTrue(after.tags[i].isEmpty) }
        }
    }
    private static func document(_ bytes: Data) throws -> CGPDFDocument {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)); return try XCTUnwrap(CGPDFDocument(provider))
    }
}
private nonisolated final class T036TagCollector { var tags = [String]() }
