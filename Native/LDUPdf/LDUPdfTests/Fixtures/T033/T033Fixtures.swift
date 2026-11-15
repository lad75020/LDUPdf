import AppKit
import CoreGraphics
import CoreText
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

nonisolated struct T033Fixtures: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle
    let credential: EphemeralPDFCredential?
    let bytes: Data, sourceIdentity: Data, stageIdentity: Data
    let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
    let page = PageID(rawValue: UUID()), secondPage = PageID(rawValue: UUID())
    static let fontID = UUID(uuidString: "00330033-0033-4033-8033-003300330033")!

    static func font() throws -> T033FontResource {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("T033Synthetic.ttf")
        return try .init(referenceID: fontID, bytes: Data(contentsOf: url))
    }
    static func make(variant: String, subset: Bool, savedBytes: Data? = nil) throws -> Self {
        // Explicit roots are honored; otherwise create a private test-owned
        // scratch child of the runner's physical temporary directory.
        let environment = ProcessInfo.processInfo.environment
        let scratch = environment["LDUPDF_T033_FIXTURE_ROOT"] ?? FileManager.default.temporaryDirectory
            .resolvingSymlinksInPath().appendingPathComponent(".scratch", isDirectory: true).path
        guard scratch.contains("/.scratch/") || scratch.hasSuffix("/.scratch") else { throw OperationError(code: .accessRevoked) }
        let root = URL(fileURLWithPath: scratch,isDirectory: true).appendingPathComponent("T033-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var bytes: Data
        if let savedBytes { bytes = savedBytes }
        else { bytes = variant == "invalid" ? Data("%PDF-1.7\ninvalid".utf8) : try pdf(variant: variant, subset: subset) }
        var credential: EphemeralPDFCredential?
        if variant.hasPrefix("denied") {
            let document = try XCTUnwrap(PDFDocument(data: bytes))
            let user = "T033 synthetic user", owner = "T033 synthetic owner"
            bytes = try XCTUnwrap(document.dataRepresentation(options: [
                PDFDocumentWriteOption.ownerPasswordOption.rawValue: owner,
                PDFDocumentWriteOption.userPasswordOption.rawValue: user,
                PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: PDFAccessPermissions.allowsContentCopying.rawValue)]))
            credential = try EphemeralPDFCredential(password: variant == "denied-owner" ? owner : user)
        }
        let input = root.appendingPathComponent("original.pdf"), output = root.appendingPathComponent("stage.pdf")
        try bytes.write(to: input, options: .withoutOverwriting)
        let a = Darwin.open(input.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        let b = Darwin.open(output.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard a >= 0, b >= 0 else {
            if a >= 0 { _ = Darwin.close(a) }; if b >= 0 { _ = Darwin.close(b) }
            try? FileManager.default.removeItem(at: root)
            throw OperationError(code: .verificationFailed)
        }
        return Self(root: root, source: .init(fileDescriptor: a, closeOnDealloc: false),
            stage: .init(fileDescriptor: b, closeOnDealloc: false), credential: credential, bytes: bytes,
            sourceIdentity: try identity(a), stageIdentity: try identity(b))
    }
    func request(_ command: EditingCommand, options: T033TextOptions, hash overrideHash: String? = nil) throws -> FoundationStageRequest {
        let op = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
            command: .content(command: command), idempotencyKey: UUID())
        let descriptor = WorkerSourceDescriptor(operationID: op.operationID, sessionID: session,
            revision: .init(revisionID: revision, contentHash: overrideHash ?? Self.hash(bytes)),
            identity: .init(resourceIdentifier: sourceIdentity, contentHash: overrideHash ?? Self.hash(bytes)), byteCount: Int64(bytes.count))
        let base = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: op, sources: [descriptor],
            stage: .init(stageID: UUID(), resourceIdentifier: stageIdentity, byteLimit: WorkerTransportCodec.maximumStageBytes)),
            manifest: .init(pageIDs: [page, secondPage]), phase: .roundTrip)
        // Compiles before shared grammar integration; grammar must be wired BEFORE
        // running behavioral RED. Decoding failure alone is not a RED receipt.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(base)) as? [String: Any])
        if case .hitTest = command { json["phase"] = "textInspect" }
        else { json["phase"] = options.previewOnly ? "textPreview" : "textEdit" }
        json["textEditing"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(options))
        return try JSONDecoder().decode(FoundationStageRequest.self, from: JSONSerialization.data(withJSONObject: json))
    }
    func stageBytes() throws -> Data {
        var s = stat(); guard fstat(stage.fileDescriptor, &s) == 0, s.st_size > 0, s.st_size <= 32 * 1024 * 1024 else {
            throw OperationError(code: .verificationFailed)
        }
        var data = Data(count: Int(s.st_size))
        let n = data.withUnsafeMutableBytes { pread(stage.fileDescriptor, $0.baseAddress, $0.count, 0) }
        guard n == data.count else { throw OperationError(code: .verificationFailed) }; return data
    }
    func assertOriginalAndStage(empty: Bool) throws {
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("original.pdf")), bytes)
        XCTAssertEqual(try Self.identity(source.fileDescriptor), sourceIdentity)
        XCTAssertEqual(try Self.identity(stage.fileDescriptor), stageIdentity)
        var s = stat(); XCTAssertEqual(fstat(stage.fileDescriptor, &s), 0)
        if empty { XCTAssertEqual(s.st_size, 0) } else { XCTAssertGreaterThan(s.st_size, 0) }
    }
    func finish() throws {
        defer { try? source.close(); try? stage.close(); try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("original.pdf")), bytes)
    }
    static func check(_ saved: Data, original: Data, changed mode: String, replacement: String = "NEW_T033") throws {
        let doc = try XCTUnwrap(PDFDocument(data: saved)), old = try XCTUnwrap(PDFDocument(data: original))
        XCTAssertEqual(doc.pageCount, 2)
        let text = try XCTUnwrap(doc.page(at: 0)?.string)
        XCTAssertTrue(text.contains("KEEP_T033"))
        XCTAssertEqual(text.contains("OLD_T033"), mode == "add" || mode == "style")
        XCTAssertEqual(text.contains(replacement), mode == "add" || mode == "change")
        if mode == "style" {
            let attributed = try XCTUnwrap(doc.page(at: 0)?.attributedString)
            let location = (attributed.string as NSString).range(of: "OLD_T033").location
            XCTAssertNotEqual(location, NSNotFound)
            guard location != NSNotFound else { throw OperationError(code: .verificationFailed) }
            let attributes = attributed.attributes(at: location,effectiveRange: nil)
            let font = try XCTUnwrap(attributes[.font] as? NSFont)
            XCTAssertEqual(font.pointSize,22,accuracy: 0.001)
            let color = try XCTUnwrap((attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.deviceRGB))
            XCTAssertEqual(color.blueComponent,0.8,accuracy: 0.01)
        }
        XCTAssertEqual(doc.page(at: 1)?.string, old.page(at: 1)?.string)
        XCTAssertEqual(doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "T033 metadata canary")
        for i in 0..<2 {
            XCTAssertEqual(doc.page(at: i)?.bounds(for: .mediaBox), old.page(at: i)?.bounds(for: .mediaBox))
            XCTAssertEqual(doc.page(at: i)?.rotation, old.page(at: i)?.rotation)
            XCTAssertEqual(doc.page(at: i)?.annotations.count, old.page(at: i)?.annotations.count)
        }
        XCTAssertEqual(doc.page(at: 0)?.annotations.first(where: { $0.widgetFieldType == .text })?.widgetStringValue, "FORM_T033")
        // Exact raster on untouched page observes image/path pixels as well as
        // text. Selected-page canaries have their own complete region checks.
        XCTAssertEqual(try raster(saved, page: 2), try raster(original, page: 2))
        let a = try raster(original, page: 1), b = try raster(saved, page: 1)
        for y in 90..<151 { for x in 90..<151 {
            // The canary bounds are PDF coordinates, not top-down bitmap rows.
            let k = ((792 - 1 - y) * 612 + x) * 4
            XCTAssertEqual(a[k..<k+4], b[k..<k+4])
        } }
        // Nonincremental ordinary editing is distinct from secure redaction.
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("/Prev "))
    }
    /// Independent saved-byte oracle for the real selected resource. Expected
    /// advances come from source SFNT tables and expected glyphs/offsets from a
    /// separate CTLine, never the producer's plan, font API or success receipt.
    static func checkInstalledTrueType(_ saved: Data, original: Data, font: Data, text: String,
                                       adding: Bool = false, fontSize: Double = 18, boundaryGlyphCount: Int? = nil) throws {
        XCTAssertEqual(font.count, 109700)
        XCTAssertTrue(font.starts(with: [0,1,0,0]))
        try check(saved, original: original, changed: adding ? "add" : "change", replacement: text)
        let provider = try XCTUnwrap(CGDataProvider(data: saved as CFData)), oldProvider = try XCTUnwrap(CGDataProvider(data: original as CFData))
        let pdf = try XCTUnwrap(CGPDFDocument(provider)), old = try XCTUnwrap(CGPDFDocument(oldProvider))
        let page = try XCTUnwrap(pdf.page(at: 1)), oldPage = try XCTUnwrap(old.page(at: 1))
        let shows = try T033ContentObserver.observe(page, safePoint: {}).text
        XCTAssertEqual(shows.count, adding ? 3 : 2)
        let oldShows = try T033ContentObserver.observe(oldPage, safePoint: {}).text
        if adding { XCTAssertEqual(Array(shows.dropLast()), oldShows) }
        else { XCTAssertEqual(shows.first, oldShows.last) }
        let show = try XCTUnwrap(shows.last)
        XCTAssertEqual(show.matrix, [1,0,0,1,72,700]); XCTAssertEqual(show.size, fontSize)
        XCTAssertEqual(show.color, [0,0,0]); XCTAssertNil(show.actualText)
        func dictionary(_ d: CGPDFDictionaryRef, _ key: String) throws -> CGPDFDictionaryRef {
            var result: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(d, key, &result), let result else { throw OperationError(code: .verificationFailed) }
            return result
        }
        func stream(_ d: CGPDFDictionaryRef, _ key: String) throws -> Data {
            var result: CGPDFStreamRef?, format = CGPDFDataFormat.raw
            guard CGPDFDictionaryGetStream(d, key, &result), let result, let data = CGPDFStreamCopyData(result, &format),
                  format == .raw else { throw OperationError(code: .verificationFailed) }
            return data as Data
        }
        let pageDictionary = try XCTUnwrap(page.dictionary)
        let fonts = try dictionary(dictionary(pageDictionary, "Resources"), "Font")
        let type0 = try dictionary(fonts, show.font)
        var descendants: CGPDFArrayRef?, cidFont: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetArray(type0, "DescendantFonts", &descendants), let descendants,
              CGPDFArrayGetCount(descendants) == 1, CGPDFArrayGetDictionary(descendants, 0, &cidFont), let cidFont else {
            throw OperationError(code: .verificationFailed)
        }
        XCTAssertEqual(try stream(dictionary(cidFont, "FontDescriptor"), "FontFile2"), font)
        let map = try stream(cidFont, "CIDToGIDMap"), unicode = String(decoding: try stream(type0, "ToUnicode"), as: UTF8.self)
        func u16(_ at: Int) throws -> Int {
            guard at >= 0, at + 2 <= font.count else { throw OperationError(code: .verificationFailed) }
            return Int(font[at]) * 256 + Int(font[at + 1])
        }
        func u32(_ at: Int) throws -> Int { try u16(at) * 65536 + u16(at + 2) }
        var tables: [String: (Int,Int)] = [:]
        let tableCount = try u16(4)
        guard tableCount > 0, tableCount <= 128 else { throw OperationError(code: .verificationFailed) }
        for i in 0..<tableCount {
            let at = 12 + i * 16
            guard at + 16 <= font.count else { throw OperationError(code: .verificationFailed) }
            let start = try u32(at + 8), count = try u32(at + 12)
            guard start <= font.count, count <= font.count - start else { throw OperationError(code: .verificationFailed) }
            tables[String(decoding: font[at..<at+4], as: UTF8.self)] = (start,count)
        }
        let head = try XCTUnwrap(tables["head"]), hhea = try XCTUnwrap(tables["hhea"])
        let hmtx = try XCTUnwrap(tables["hmtx"]), maxp = try XCTUnwrap(tables["maxp"])
        let units = try u16(head.0 + 18), longMetrics = try u16(hhea.0 + 34), glyphCount = try u16(maxp.0 + 4)
        guard units > 0, longMetrics > 0, longMetrics <= glyphCount, longMetrics * 4 <= hmtx.1 else {
            throw OperationError(code: .verificationFailed)
        }
        var widths: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(cidFont, "W", &widths), let widths else { throw OperationError(code: .verificationFailed) }
        // Read the actual PDF W grammar (array or range), not the spelling
        // chosen by this producer. Every used CID must have an explicit width.
        var declared: [Int: Double] = [:], i = 0
        while i < CGPDFArrayGetCount(widths) {
            var first = CGPDFInteger(0), last = CGPDFInteger(0), list: CGPDFArrayRef?, width = CGPDFReal(0)
            guard CGPDFArrayGetInteger(widths, i, &first), first >= 0, first <= 4096 else { throw OperationError(code: .verificationFailed) }
            i += 1
            if CGPDFArrayGetArray(widths, i, &list), let list {
                guard CGPDFArrayGetCount(list) <= 4096 else { throw OperationError(code: .verificationFailed) }
                for j in 0..<CGPDFArrayGetCount(list) {
                    guard CGPDFArrayGetNumber(list, j, &width) else { throw OperationError(code: .verificationFailed) }
                    declared[first+j] = Double(width)
                }
                i += 1
            } else {
                guard CGPDFArrayGetInteger(widths, i, &last), last >= first, last <= 4096,
                      CGPDFArrayGetNumber(widths, i+1, &width) else { throw OperationError(code: .verificationFailed) }
                for cid in first...last { declared[cid] = Double(width) }; i += 2
            }
        }
        if let count = boundaryGlyphCount {
            XCTAssertEqual(declared.count, count + 1, "CID 0 and every generated CID retain an explicit precise width")
            XCTAssertEqual(Set(declared.keys), Set(0...count))
            XCTAssertEqual(map.count, (count + 1) * 2)
            XCTAssertEqual(CGPDFArrayGetCount(widths), count == 4096 ? 4 : 2)
            var first = CGPDFInteger(-1), firstList: CGPDFArrayRef?
            XCTAssertTrue(CGPDFArrayGetInteger(widths, 0, &first)); XCTAssertEqual(first, 0)
            XCTAssertTrue(CGPDFArrayGetArray(widths, 1, &firstList))
            XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(firstList)), 4096)
            if count == 4096 {
                var last = CGPDFInteger(-1), lastList: CGPDFArrayRef?
                XCTAssertTrue(CGPDFArrayGetInteger(widths, 2, &last)); XCTAssertEqual(last, 4096)
                XCTAssertTrue(CGPDFArrayGetArray(widths, 3, &lastList))
                XCTAssertEqual(CGPDFArrayGetCount(try XCTUnwrap(lastList)), 1)
            }
            // Independently prove CID 0 too; it is not painted by any show.
            let zeroGID = Int(map[0]) * 256 + Int(map[1])
            XCTAssertEqual(try XCTUnwrap(declared[0]), try Double(u16(hmtx.0 + min(zeroGID,longMetrics-1)*4)) * 1000 / Double(units), accuracy: 0.000001)
        }
        let fontProvider = try XCTUnwrap(CGDataProvider(data: font as CFData)), cgFont = try XCTUnwrap(CGFont(fontProvider))
        let ctFont = CTFontCreateWithGraphicsFont(cgFont, fontSize, nil, nil)
        let attributed = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTKernAttributeName as String): 0])
        let line = CTLineCreateWithAttributedString(attributed)
        let runs = CTLineGetGlyphRuns(line) as! [CTRun]
        var expectedGlyphs: [CGGlyph] = [], expectedPoints: [CGPoint] = []
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            var ids = [CGGlyph](repeating: 0, count: count), points = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: count), &ids)
            CTRunGetPositions(run, CFRange(location: 0, length: count), &points)
            expectedGlyphs += ids; expectedPoints += points
        }
        XCTAssertEqual(expectedGlyphs.count, text.utf16.count, "This independent ASCII regression expects one actual glyph per character")
        let expectedCharacters = Array(text.utf16)
        var observed: [CGGlyph] = [], offsets: [Double] = [], cursor = 0.0, hasFractionalWidth = false
        for token in show.payload {
            switch token {
            case .number(let adjustment): cursor -= adjustment * fontSize / 1000
            case .bytes(let bytes):
                guard bytes.count % 2 == 0 else { throw OperationError(code: .verificationFailed) }
                for j in stride(from: 0, to: bytes.count, by: 2) {
                    let cid = Int(bytes[j]) * 256 + Int(bytes[j+1])
                    guard cid > 0, cid*2+1 < map.count else { throw OperationError(code: .verificationFailed) }
                    let gid = Int(map[cid*2]) * 256 + Int(map[cid*2+1])
                    guard gid < glyphCount else { throw OperationError(code: .verificationFailed) }
                    let actual = try XCTUnwrap(declared[cid])
                    let expected = try Double(u16(hmtx.0 + min(gid,longMetrics-1)*4)) * 1000 / Double(units)
                    XCTAssertEqual(actual, expected, accuracy: 0.000001)
                    hasFractionalWidth = hasFractionalWidth || abs(expected - expected.rounded()) > 0.001
                    observed.append(CGGlyph(gid)); offsets.append(cursor); cursor += actual * fontSize / 1000
                    let index = observed.count-1
                    guard index < text.utf16.count else { throw OperationError(code: .verificationFailed) }
                    XCTAssertTrue(unicode.contains(String(format: "<%04X> <%04X>", cid, expectedCharacters[index])))
                }
            default: throw OperationError(code: .verificationFailed)
            }
        }
        XCTAssertTrue(hasFractionalWidth, "A 1000-unit synthetic font cannot exercise this regression")
        XCTAssertEqual(observed, expectedGlyphs); XCTAssertEqual(offsets.count, expectedPoints.count)
        for (offset, point) in zip(offsets,expectedPoints) { XCTAssertEqual(offset, Double(point.x), accuracy: 0.001) }
        XCTAssertNotEqual(try raster(saved, page: 1), try raster(original, page: 1))
        let before = try T033IndependentInventory.read(original)
        let after = try T033IndependentInventory.read(saved)
        func entries(_ value: Any) throws -> [String: NSArray] {
            let tagged = try XCTUnwrap(value as? NSArray)
            guard tagged.count == 2, tagged[0] as? String == "dictionary", let rows = tagged[1] as? [NSArray] else {
                throw OperationError(code: .verificationFailed)
            }
            var result: [String: NSArray] = [:]
            for row in rows {
                guard row.count == 2, let key = row[0] as? String, let value = row[1] as? NSArray,
                      result.updateValue(value, forKey: key) == nil else { throw OperationError(code: .verificationFailed) }
            }
            return result
        }
        XCTAssertEqual(before.count, after.count)
        for (a,b) in zip(before,after) {
            if a[0] as? String == "Resources", (a[1] as? NSNumber)?.intValue == 1 {
                let oldResources = try entries(a[2]), newResources = try entries(b[2])
                XCTAssertEqual(Set(oldResources.keys), Set(newResources.keys))
                for (key,value) in oldResources {
                    let actual = try XCTUnwrap(newResources[key])
                    if key == "Font" {
                        let oldFonts = try entries(value), newFonts = try entries(actual)
                        XCTAssertEqual(newFonts.count, oldFonts.count+1)
                        for (name,font) in oldFonts { XCTAssertTrue(try XCTUnwrap(newFonts[name]).isEqual(font)) }
                    } else { XCTAssertTrue(value.isEqual(actual), "Selected-page unselected resource payload") }
                }
                continue
            }
            XCTAssertTrue(a.isEqual(b), "Untouched Info, annotations, forms and page-2 resources must remain exact")
        }
        let secondPage = try XCTUnwrap(pdf.page(at: 2)), oldSecondPage = try XCTUnwrap(old.page(at: 2))
        XCTAssertEqual(try T033ContentObserver.content(secondPage), try T033ContentObserver.content(oldSecondPage))
        // Both owned originals have absent IDs. Inspect the actual bounded
        // classic trailer, outside font/stream payloads, for synthesized IDs.
        for bytes in [original,saved] {
            let start = try XCTUnwrap(bytes.range(of: Data("\ntrailer".utf8), options: .backwards))
            let end = try XCTUnwrap(bytes.range(of: Data("startxref".utf8), options: .backwards))
            guard start.upperBound < end.lowerBound else { throw OperationError(code: .verificationFailed) }
            XCTAssertFalse(String(decoding: bytes[start.upperBound..<end.lowerBound], as: UTF8.self).contains("/ID"))
        }
    }
    static func raster(_ bytes: Data, page index: Int) throws -> Data {
        guard let p = CGDataProvider(data: bytes as CFData), let doc = CGPDFDocument(p), let page = doc.page(at: index),
              let c = CGContext(data: nil, width: 612, height: 792, bitsPerComponent: 8, bytesPerRow: 2448,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw OperationError(code: .verificationFailed)
        }
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 612, height: 792)); c.drawPDFPage(page)
        guard let data = c.data else { throw OperationError(code: .verificationFailed) }
        return Data(bytes: data, count: 612 * 792 * 4)
    }
    private static func pdf(variant: String, subset: Bool) throws -> Data {
        let prefix = variant == "clipped" ? "q 72 690 200 40 re W n\n" : ""
        let matrix = variant == "rotated" ? "0 1 -1 0 90 700" :
            variant == "t037-metric-boundary" ? "1 0 0 1 72 650" : "1 0 0 1 72 700"
        let selected = "\(prefix)BT /F1 18 Tf \(matrix) Tm (OLD_T033) Tj ET\n" + (prefix.isEmpty ? "" : "Q\n")
        func stream(_ s: String, extra: String = "") -> String { "<< /Length \(s.utf8.count) \(extra) >>\nstream\n\(s)endstream" }
        let content = selected + "BT /F1 18 Tf 1 0 0 1 72 740 Tm (KEEP_T033) Tj ET\nq 50 0 0 50 100 100 cm /Im1 Do Q\n0 0 1 rg 200 100 50 50 re f\n"
        var objects = ["<< /Type /Catalog /Pages 2 0 R /AcroForm 13 0 R >>", "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources 7 0 R /Contents 8 0 R /Annots [10 0 R 14 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources 7 0 R /Contents 9 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /\(subset ? "ABCDEF+MissingT033" : "Helvetica") >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>",
            "<< /Font << /F1 5 0 R /Unused 6 0 R >> /XObject << /Im1 11 0 R >> >>",
            stream(content), stream("BT /F1 18 Tf 1 0 0 1 72 700 Tm (PAGE2_T033) Tj ET\nq 50 0 0 50 100 100 cm /Im1 Do Q\n"),
            "<< /Type /Annot /Subtype /Text /Rect [400 100 420 120] /Contents (ANNOT_T033) /F 4 >>",
            "<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode /Length 7 >>\nstream\nFF0000>\nendstream",
            "<< /Title (T033 metadata canary) >>"]
        let appearance = "BT /F1 14 Tf 4 10 Td (FORM_T033) Tj ET\n"
        objects.append("<< /Fields [14 0 R] /NeedAppearances false /DR << /Font << /F1 5 0 R >> >> /DA (/F1 14 Tf 0 g) >>")
        objects.append("<< /Type /Annot /Subtype /Widget /FT /Tx /T (T033Field) /V (FORM_T033) /Rect [400 200 550 230] /P 3 0 R /F 4 /AP << /N 15 0 R >> /DA (/F1 14 Tf 0 g) >>")
        objects.append("<< /Type /XObject /Subtype /Form /BBox [0 0 150 30] /Resources << /Font << /F1 5 0 R >> >> /Length \(appearance.utf8.count) >>\nstream\n\(appearance)endstream")
        // N1: well-formed nonempty streams; only the selected dictionary key
        // differs from the ordinary counterparts. No codec/geometry fault.
        if variant.hasPrefix("contents-") {
            let privateKey = "/ReviewPrivate (selected-stream-canary)"
            if variant == "contents-private-single" { objects[7] = stream(content, extra: privateKey) }
            else {
                // Keep the target with retained objects in the first stream;
                // deleting an entire one-object stream is a separate SDK
                // profile. The second, nonempty q/Q member still carries an
                // independent dictionary that must never be silently dropped.
                let remainder = "q\nQ\n"
                let last = objects.count + 1
                objects[7] = stream(content, extra: variant == "contents-private-first" ? privateKey : "")
                objects.append(stream(remainder, extra: variant == "contents-private-last" ? privateKey : ""))
                objects[2] = objects[2].replacingOccurrences(of: "/Contents 8 0 R", with: "/Contents [8 0 R \(last) 0 R]")
            }
        }
        if subset {
            let program = try font().bytes
            objects[4] = "<< /Type /Font /Subtype /TrueType /BaseFont /ABCDEF+T033Synthetic /FirstChar 32 /LastChar 126 /Widths [" + String(repeating: "600 ", count: 95) + "] /Encoding /WinAnsiEncoding /FontDescriptor 16 0 R >>"
            objects.append("<< /Type /FontDescriptor /FontName /ABCDEF+T033Synthetic /Flags 32 /FontBBox [0 0 600 800] /ItalicAngle 0 /Ascent 800 /Descent -200 /CapHeight 700 /StemV 80 /FontFile2 17 0 R >>")
            let hex = program.map { String(format: "%02X", $0) }.joined() + ">"
            objects.append("<< /Length \(hex.utf8.count) /Length1 \(program.count) /Filter /ASCIIHexDecode >>\nstream\n\(hex)\nendstream")
        }
        // Additive T037 host composition input: the ordinary engine fixture's
        // visible note deliberately lacks AP, outside the reader display
        // profile. Preserve every original engine variant byte-for-byte.
        if variant == "t037-display" || variant == "t037-metric-boundary" {
            let notePaint = "1 1 0 rg 0 0 20 20 re f\n"
            let noteForm = objects.count + 1
            objects[9] = "<< /Type /Annot /Subtype /Text /Rect [400 100 420 120] /Contents (ANNOT_T033) /F 4 /AP << /N \(noteForm) 0 R >> >>"
            objects.append("<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Resources << >> /Length \(notePaint.utf8.count) >>\nstream\n\(notePaint)endstream")
        }
        // Test-only plain classic-xref source. At 1 pt all 4096 actual ASCII
        // glyphs fit a single line, so this reaches W serialization rather than
        // failing reflow/ink admission or changing the verifier's limits.
        if variant == "t037-metric-boundary" {
            objects[2] = objects[2].replacingOccurrences(of: "/MediaBox [0 0 612 792]", with: "/MediaBox [0 0 3000 792]")
        }
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (i, body) in objects.enumerated() { offsets.append(data.count); data.append(Data("\(i+1) 0 obj\n\(body)\nendobj\n".utf8)) }
        let start = data.count
        data.append(Data("xref\n0 \(objects.count+1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(objects.count+1) /Root 1 0 R /Info 12 0 R >>\nstartxref\n\(start)\n%%EOF\n".utf8))
        return data
    }
    private static func identity(_ fd: Int32) throws -> Data {
        var s = stat(); guard fstat(fd, &s) == 0 else { throw OperationError(code: .verificationFailed) }
        return Data([UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)].flatMap { n in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: n >> ($0*8)) }
        })
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}
