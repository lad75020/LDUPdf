import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import XCTest
@testable import LDUPdf

/// Closed, literal qualification input. No PDF SDK writes expected documents.
/// Synchronous CG/parser/file owners stay inside awaited off-main calls.
nonisolated enum T038LinkAttachmentRoundTripFixture {
    enum Variant: String, CaseIterable, Sendable {
        case webAddHTTP, webAddHTTPS, webChange, webRemove
        case internalAddFit, internalAddXYZ, internalChangeFit, internalChangeXYZ, internalRemoveFit, internalRemoveXYZ
        case attachmentAdd, attachmentRemove, attachmentChange, attachmentSecondAddStale
        var family: String { rawValue.hasPrefix("web") ? "WEB" : (rawValue.hasPrefix("internal") ? "INTERNAL" : "ATTACH") }
        var action: String {
            if rawValue.contains("Add") && self != .attachmentSecondAddStale { return "ADD" }
            if rawValue.contains("Remove") { return "REMOVE" }
            return "CHANGE"
        }
        var caseID: String { "Q2-" + family + "-" + action }
        var variantID: String { caseID + "/" + rawValue }
        var prefix: String { "T038-link-attachment-" + rawValue }
        var attachment: Bool { family == "ATTACH" }
        var sequential: Bool { self == .attachmentChange || self == .attachmentSecondAddStale }
        var point: PDFPoint { attachment ? .init(x: 30, y: 310) : .init(x: 80, y: 170) }
        var bounds: PDFQuad { attachment ? quad(20, 300, 20, 20) : quad(70, 160, 100, 30) }
        var sourceTarget: Target? {
            switch self {
            case .webChange: .web("http://example.org/selected?q=old#before")
            case .webRemove: .web("https://example.org/selected?q=old#before")
            case .internalChangeFit, .internalRemoveFit: .fit(1)
            case .internalChangeXYZ, .internalRemoveXYZ: .xyz(1, 25, 350)
            case .attachmentRemove, .attachmentChange, .attachmentSecondAddStale: .attachment(nameA, payloadA)
            default: nil
            }
        }
        var editedTarget: Target? {
            switch self {
            case .webAddHTTP: .web("http://example.org/selected?q=1#two")
            case .webAddHTTPS, .webChange: .web("https://example.org/selected?q=2#three")
            case .internalAddFit: .fit(1)
            case .internalAddXYZ: .xyz(1, 25, 350)
            case .internalChangeFit: .fit(0)
            case .internalChangeXYZ: .xyz(0, 30, 250)
            case .attachmentAdd: .attachment(nameA, payloadA)
            case .attachmentChange: .attachment(nameB, payloadB)
            default: nil
            }
        }
    }
    enum Target: Codable, Sendable, Equatable {
        case web(String), fit(Int), xyz(Int, Double, Double), attachment(String, Data)
    }
    static let nameA = "Résumé日本語.bin", nameB = "Nouveau資料-B.bin"
    static let payloadA = T035Fixture.payload
    static let payloadB = Data([255, 0, 66, 45, 84, 48, 51, 56, 13, 10, 128, 7])
    static let keptPayload = Data([55, 0, 255, 75, 69, 69, 80, 10])
    static let keptName = "Conservé日本語.bin"
    static let oldURI = "https://example.com/old", otherURI = "https://example.net/retained?q=keep#anchor"
    static let trailerID = "[<0011223344556677> <8899AABBCCDDEEFF>]"
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func quad(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> PDFQuad {
        .init(lowerLeft: .init(x: x, y: y), lowerRight: .init(x: x+w, y: y),
              upperRight: .init(x: x+w, y: y+h), upperLeft: .init(x: x, y: y+h))
    }
    struct Files: Sendable {
        let root: URL, source: Data
        var sourceURL: URL { root.appendingPathComponent("original.pdf") }
        func finish() throws { try FileManager.default.removeItem(at: root) }
    }
    static func make(_ variant: Variant) throws -> Files {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T038-link-attachment-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let source = pdf(variant)
            try source.write(to: root.appendingPathComponent("original.pdf"), options: .withoutOverwriting)
            // These are owned explicit selections, never payload paths imported from a PDF.
            try payloadA.write(to: root.appendingPathComponent(nameA), options: .withoutOverwriting)
            try payloadB.write(to: root.appendingPathComponent(nameB), options: .withoutOverwriting)
            guard let path = Darwin.realpath(root.path, nil) else { throw OperationError(code: .verificationFailed) }
            defer { Darwin.free(path) }
            return Files(root: URL(fileURLWithPath: String(cString: path), isDirectory: true), source: source)
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    static func pdf(_ variant: Variant) -> Data {
        let selectedLink: String
        switch variant.sourceTarget {
        case .web(let uri): selectedLink = "/A << /S /URI /URI (\(uri)) >>"
        case .fit(let page): selectedLink = "/Dest [\(page == 0 ? 3 : 4) 0 R /Fit]"
        case .xyz(let page, _, _): selectedLink = "/Dest [\(page == 0 ? 3 : 4) 0 R /XYZ 25 350 null]"
        default: selectedLink = ""
        }
        let selected = variant.sourceTarget == nil ? "" : (variant.attachment ? " 12 0 R" : " 11 0 R")
        let ink = Data("q 0.2 0.4 0.6 rg 20 20 30 30 re f Q\nq 0 0 1 rg 10 60 20 20 re f Q\n".utf8)
        let note = Data("q 1 1 0 rg 0 0 20 20 re f Q\n".utf8)
        let objects: [Data] = [
            d("<< /Type /Catalog /Pages 2 0 R /T035Private << /Canary (catalog-retained) >> >>"),
            d("<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>"),
            d("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [0 0 300 400] /Rotate 0 /Resources << /XObject << /Unused 15 0 R >> >> /Contents 5 0 R /Annots [6 0 R 7 0 R 10 0 R\(selected)] /T035Canary (selected-page) >>"),
            d("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [0 0 300 400] /Rotate 0 /Resources << /XObject << /Unused 15 0 R >> >> /Contents 5 0 R /Annots [16 0 R] /T035Canary (unselected-page) >>"),
            stream(ink, "/T038Private (shared-content-retained)"),
            d("<< /Type /Annot /Subtype /Link /Rect [50 100 150 130] /Border [0 0 0] /NM (not-an-authority) /Contents (link-retained) /A << /S /URI /URI (\(oldURI)) >> >>"),
            d("<< /Type /Annot /Subtype /Text /Rect [200 200 220 220] /Contents (unrelated-note) /NM (also-not-an-authority) /T038Private (note-retained) /AP << /N 9 0 R >> >>"),
            d("<< /Title (T038 link attachment literal fixture) /Author (Synthetic) /T035Private (info-retained) >>"),
            stream(note, "/Type /XObject /Subtype /Form /BBox [0 0 20 20] /Matrix [1 0 0 1 0 0] /Resources << >> /T038Private (owned-note-AP)"),
            d("<< /Type /Annot /Subtype /Link /Rect [180 100 260 130] /Border [0 0 0] /NM (retained-link-label) /A << /S /URI /URI (\(otherURI)) >> >>"),
            d(selectedLink.isEmpty ? "<< /T038Private (unused-selected-slot) >>" : "<< /Type /Annot /Subtype /Link /Rect [70 160 170 190] /Border [0 0 0] /NM (selected-label-not-authority) /Contents (selected-link-retained) \(selectedLink) >>"),
            d("<< /Type /Annot /Subtype /FileAttachment /Rect [20 300 40 320] /FS 13 0 R /Contents (selected attachment) >>"),
            filespec(nameA, fallback: "sample.bin", embedded: 14),
            stream(payloadA, "/Type /EmbeddedFile /Params << /Size \(payloadA.count) >>"),
            stream(d("q 0 1 0 rg 0 0 2 2 re f Q\n"), "/Type /XObject /Subtype /Form /BBox [0 0 2 2] /Resources << >> /T038Private (unused-resource-retained)"),
            d("<< /Type /Annot /Subtype /FileAttachment /Rect [200 300 220 320] /FS 17 0 R /Contents (unselected attachment) /NM (kept-attachment) >>"),
            filespec(keptName, fallback: "retained.bin", embedded: 18),
            stream(keptPayload, "/Type /EmbeddedFile /Params << /Size \(keptPayload.count) >>")]
        // Existing literal classic-xref test serializer; no product writer or SDK.
        return T035Fixture.write(objects, trailerID: trailerID)
    }
    private static func d(_ text: String) -> Data { Data(text.utf8) }
    private static func stream(_ bytes: Data, _ fields: String) -> Data {
        var result = d("<< /Length \(bytes.count) \(fields) >>\nstream\n")
        result.append(bytes); result.append(d("\nendstream")); return result
    }
    private static func filespec(_ name: String, fallback: String, embedded: Int) -> Data {
        let utf16 = "<FEFF" + name.utf16.map { String(format: "%04X", $0) }.joined() + ">"
        return d("<< /Type /Filespec /F (\(fallback)) /UF \(utf16) /EF << /F \(embedded) 0 R /UF \(embedded) 0 R >> >>")
    }

    struct Observation: Codable, Sendable {
        let sha256: String, byteCount: Int, selected: Target?, annotationCounts: [Int]
        let keptAttachmentSHA256: String, storedPageRasterSHA256At72And144: [String]
        let noteAppearanceEncodedSHA256: String
        let rasterScope: String
    }
    /// T035 syntax is a component parser, not the production stage verifier.
    /// Independent Core Graphics additionally checks actual targets and payloads.
    /// External pypdf/Poppler calibration remains a separate, unrun gate.
    static func check(_ bytes: Data, source: Data, variant: Variant, expected: Target?) throws -> Observation {
        let before = try T035PDFSyntax(source), after = try T035PDFSyntax(bytes)
        let bp = try before.pageReferences(), ap = try after.pageReferences()
        XCTAssertEqual(bp.count, 2); XCTAssertEqual(ap.count, 2)
        guard bp.count == 2, ap.count == 2 else { throw OperationError(code: .verificationFailed) }
        let document = try XCTUnwrap(CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) })
        XCTAssertEqual(document.numberOfPages, 2); XCTAssertFalse(document.isEncrypted)
        let page0 = try after.dictionary(.reference(ap[0])), page1 = try after.dictionary(.reference(ap[1]))
        XCTAssertEqual(page0[d("Contents")], page1[d("Contents")], "Actual shared Contents association survives")
        guard case .reference = page0[d("Contents")] else { throw OperationError(code: .verificationFailed) }
        let resources0 = try after.dictionary(try XCTUnwrap(page0[d("Resources")]))
        let resources1 = try after.dictionary(try XCTUnwrap(page1[d("Resources")]))
        let xobjects0 = try after.dictionary(try XCTUnwrap(resources0[d("XObject")]))
        let xobjects1 = try after.dictionary(try XCTUnwrap(resources1[d("XObject")]))
        XCTAssertEqual(xobjects0[d("Unused")], xobjects1[d("Unused")], "Actual shared unused resource association survives")
        guard case .reference = xobjects0[d("Unused")] else { throw OperationError(code: .verificationFailed) }
        // Compare graph values with actual page references mapped to ordinal
        // identities. Encoded stream bytes and exact numeric tokens stay exact.
        var bt = before.trailer, at = after.trailer
        for key in ["Root", "Info", "Size"] { bt.removeValue(forKey: d(key)); at.removeValue(forKey: d(key)) }
        XCTAssertEqual(try normal(.dictionary(bt), before, bp), try normal(.dictionary(at), after, ap))
        let bc = try before.dictionary(try XCTUnwrap(before.trailer[d("Root")]))
        let ac = try after.dictionary(try XCTUnwrap(after.trailer[d("Root")]))
        var bCatalog = bc, aCatalog = ac
        bCatalog.removeValue(forKey: d("Pages")); aCatalog.removeValue(forKey: d("Pages"))
        XCTAssertEqual(try normal(.dictionary(bCatalog), before, bp), try normal(.dictionary(aCatalog), after, ap))
        XCTAssertNil(ac[d("AcroForm")], "This profile proves absent Form preservation, not existing Widget qualification")
        XCTAssertEqual(try normal(try XCTUnwrap(before.trailer[d("Info")]), before, bp),
                       try normal(try XCTUnwrap(after.trailer[d("Info")]), after, ap))
        var counts: [Int] = [], selected: Target?, noteHash = ""
        for page in 0..<2 {
            var bPage = try before.dictionary(.reference(bp[page])), aPage = try after.dictionary(.reference(ap[page]))
            for key in ["Parent", "Annots"] { bPage.removeValue(forKey: d(key)); aPage.removeValue(forKey: d(key)) }
            XCTAssertEqual(try normal(.dictionary(bPage), before, bp), try normal(.dictionary(aPage), after, ap))
            let old = try before.annotations(page: bp[page]), current = try after.annotations(page: ap[page])
            let selectedRect = rectValue(variant.bounds)
            let oldKept = try old.filter { value in
                let raw = try before.dictionary(value)
                return !(page == 0 && raw[d("Rect")] == selectedRect)
            }
            let newKept = try current.filter { value in
                let raw = try after.dictionary(value)
                return !(page == 0 && raw[d("Rect")] == selectedRect)
            }
            XCTAssertEqual(try oldKept.map { try normal($0, before, bp) }, try newKept.map { try normal($0, after, ap) })
            let targets = try current.filter { value in
                let raw = try after.dictionary(value)
                return page == 0 && raw[d("Rect")] == selectedRect
            }
            XCTAssertEqual(targets.count, page == 0 && expected != nil ? 1 : 0)
            if let target = targets.first {
                let raw = try after.dictionary(target)
                selected = try targetValue(raw, syntax: after, pages: ap)
                XCTAssertEqual(selected, expected)
                if case .attachment(let actualName, _) = selected, case .attachment(let intendedName, _) = expected {
                    XCTAssertEqual(Array(actualName.utf16), Array(intendedName.utf16), "Exact decoded filename code units")
                }
                XCTAssertNil(raw[d("AP")], "Canonical target must not receive a display-only AP")
                if case .attachment(let name, _) = selected, bytes != source {
                    let fs = try after.dictionary(try XCTUnwrap(raw[d("FS")]))
                    XCTAssertEqual(try text(try XCTUnwrap(fs[d("F")]), after), name,
                        "Existing typed author writes F and UF as the same decoded filename; representation bytes need not match")
                }
                if !variant.attachment {
                    if let border = raw[d("Border")] {
                        XCTAssertNil(raw[d("BS")])
                        XCTAssertEqual(border, .array([.number("0"), .number("0"), .number("0")]))
                    } else {
                        // Actual typed additions author /BS << /W 0 >>.
                        // Missing both styles would paint the default border
                        // and is not an accepted invisible-link alternative.
                        let style = try after.dictionary(try XCTUnwrap(raw[d("BS")]))
                        XCTAssertEqual(style, [d("W"): .number("0")])
                    }
                    if variant.sourceTarget != nil {
                        let original = try XCTUnwrap(old.first { try before.dictionary($0)[d("Rect")] == selectedRect })
                        var left = try before.dictionary(original), right = raw
                        for key in ["A", "Dest"] { left.removeValue(forKey: d(key)); right.removeValue(forKey: d(key)) }
                        XCTAssertEqual(try normal(.dictionary(left), before, bp), try normal(.dictionary(right), after, ap))
                    }
                }
            }
            counts.append(current.count)
            // CG uses resolved dictionaries: check the SAME actual page target,
            // exact decoded Unicode/bytes, no launch/JS or chained action.
            try crossCheck(document, page: page, values: current, syntax: after, pages: ap)
            for value in current {
                let raw = try after.dictionary(value)
                if raw[d("Subtype")] == .name(d("Text")) {
                    let appearance = try after.dictionary(try XCTUnwrap(raw[d("AP")]))
                    guard case .stream(_, let encoded) = try after.resolve(try XCTUnwrap(appearance[d("N")])) else { throw OperationError(code: .verificationFailed) }
                    noteHash = hash(encoded)
                }
            }
        }
        XCTAssertEqual(selected, expected)
        let retained = try after.dictionary(try XCTUnwrap(try after.annotations(page: ap[1]).first))
        let kept = try targetValue(retained, syntax: after, pages: ap)
        XCTAssertEqual(kept, .attachment(keptName, keptPayload))
        guard case .attachment(let actualKeptName, let actualKeptPayload) = kept else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(Array(actualKeptName.utf16), Array(keptName.utf16))
        var rasters: [String] = []
        for scale in [1, 2] {
            for page in 1...2 {
                let original = try raster(source, page: page, scale: scale), actual = try raster(bytes, page: page, scale: scale)
                XCTAssertEqual(actual, original, "Underlying page paint, full raster, \(72*scale) DPI page \(page)")
                rasters.append(hash(actual))
            }
        }
        return Observation(sha256: hash(bytes), byteCount: bytes.count, selected: selected, annotationCounts: counts,
            keptAttachmentSHA256: hash(actualKeptPayload), storedPageRasterSHA256At72And144: rasters,
            noteAppearanceEncodedSHA256: noteHash,
            rasterScope: "CG drawPDFPage: underlying page paint only; actual note AP and static attachment marker separately checked in ordinary worker tiles; external annotation icons UNRUN")
    }
    private static func rectValue(_ q: PDFQuad) -> T035PDFValue {
        .array([q.lowerLeft.x, q.lowerLeft.y, q.upperRight.x, q.upperRight.y].map { .number(String(Int($0))) })
    }
    private static func normal(_ value: T035PDFValue, _ syntax: T035PDFSyntax, _ pages: [T035PDFReference], depth: Int = 0) throws -> T035PDFValue {
        guard depth < 32 else { throw OperationError(code: .resourceLimit) }
        if case .reference(let ref) = value, let page = pages.firstIndex(of: ref) { return .name(d("T038-page-\(page)")) }
        switch try syntax.resolve(value) {
        case .array(let a): return .array(try a.map { try normal($0, syntax, pages, depth: depth+1) })
        case .dictionary(let fields): return .dictionary(try fields.mapValues { try normal($0, syntax, pages, depth: depth+1) })
        case .stream(let fields, let encoded): return .stream(try fields.mapValues { try normal($0, syntax, pages, depth: depth+1) }, encoded)
        case let scalar: return scalar
        }
    }
    private static func text(_ value: T035PDFValue, _ syntax: T035PDFSyntax) throws -> String {
        guard case .string(let raw) = try syntax.resolve(value) else { throw OperationError(code: .verificationFailed) }
        let result = raw.starts(with: [0xFE, 0xFF]) ? String(data: raw.dropFirst(2), encoding: .utf16BigEndian) : String(data: raw, encoding: .isoLatin1)
        return try XCTUnwrap(result)
    }
    private static func targetValue(_ raw: [Data:T035PDFValue], syntax s: T035PDFSyntax, pages: [T035PDFReference]) throws -> Target {
        for key in ["AA", "JS", "Next"] { XCTAssertNil(raw[d(key)], "No extra active annotation action") }
        if raw[d("Subtype")] == .name(d("FileAttachment")) {
            XCTAssertNil(raw[d("A")]); XCTAssertNil(raw[d("Dest")])
            let fs = try s.dictionary(try XCTUnwrap(raw[d("FS")]))
            XCTAssertEqual(fs[d("Type")], .name(d("Filespec")))
            XCTAssertTrue(Set(fs.keys).isSubset(of: Set([d("Type"), d("F"), d("UF"), d("EF")])))
            let ef = try s.dictionary(try XCTUnwrap(fs[d("EF")]))
            XCTAssertTrue(Set(ef.keys).isSubset(of: Set([d("F"), d("UF")])))
            let f = try XCTUnwrap(ef[d("F")]); XCTAssertEqual(ef[d("UF")], f)
            guard case .reference = f else { throw OperationError(code: .verificationFailed) }
            guard case .stream(let fields, let encoded) = try s.resolve(f) else { throw OperationError(code: .verificationFailed) }
            XCTAssertEqual(fields[d("Type")], .name(d("EmbeddedFile")))
            let bytes = try s.decodedStream(encoded, dictionary: fields)
            let params = try s.dictionary(try XCTUnwrap(fields[d("Params")]))
            XCTAssertEqual(params[d("Size")], .number(String(bytes.count)))
            _ = try text(try XCTUnwrap(fs[d("F")]), s) // legacy fallback is independently decoded, not assumed UTF-8
            return .attachment(try text(try XCTUnwrap(fs[d("UF")]), s), bytes)
        }
        XCTAssertEqual(raw[d("Subtype")], .name(d("Link")))
        if let action = raw[d("A")] {
            let a = try s.dictionary(action)
            XCTAssertTrue(Set(a.keys).isSubset(of: Set([d("S"), d("URI"), d("Type")])))
            if let type = a[d("Type")] { XCTAssertEqual(type, .name(d("Action"))) }
            XCTAssertEqual(a[d("S")], .name(d("URI"))); XCTAssertNil(raw[d("Dest")])
            return .web(try text(try XCTUnwrap(a[d("URI")]), s))
        }
        let dest = try s.array(try XCTUnwrap(raw[d("Dest")]))
        guard dest.count == 2 || dest.count == 5 else { throw OperationError(code: .verificationFailed) }
        guard case .reference(let ref) = try XCTUnwrap(dest.first), let page = pages.firstIndex(of: ref) else { throw OperationError(code: .verificationFailed) }
        if dest[1] == .name(d("Fit")) { XCTAssertEqual(dest.count, 2); return .fit(page) }
        XCTAssertEqual(dest.count, 5)
        guard dest.count == 5 else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(dest[1], .name(d("XYZ"))); XCTAssertEqual(dest[4], .null)
        guard case .number(let x) = dest[2], case .number(let y) = dest[3], let px = Double(x), let py = Double(y) else { throw OperationError(code: .verificationFailed) }
        return .xyz(page, px, py)
    }
    private static func crossCheck(_ doc: CGPDFDocument, page: Int, values: [T035PDFValue], syntax s: T035PDFSyntax, pages: [T035PDFReference]) throws {
        let pageDictionary = try XCTUnwrap(doc.page(at: page+1)?.dictionary)
        var array: CGPDFArrayRef?
        XCTAssertTrue(CGPDFDictionaryGetArray(pageDictionary, "Annots", &array))
        let annotations = try XCTUnwrap(array); XCTAssertEqual(CGPDFArrayGetCount(annotations), values.count)
        for (i, value) in values.enumerated() {
            let raw = try s.dictionary(value)
            if raw[d("Subtype")] == .name(d("Text")) { continue }
            var item: CGPDFDictionaryRef?
            XCTAssertTrue(CGPDFArrayGetDictionary(annotations, i, &item)); let a = try XCTUnwrap(item)
            switch try targetValue(raw, syntax: s, pages: pages) {
            case .web(let uri):
                var action: CGPDFDictionaryRef?; XCTAssertTrue(CGPDFDictionaryGetDictionary(a, "A", &action))
                let actionDictionary = try XCTUnwrap(action)
                XCTAssertEqual(try cgText(actionDictionary, "URI"), uri)
                var kind: UnsafePointer<CChar>?; XCTAssertTrue(CGPDFDictionaryGetName(actionDictionary, "S", &kind))
                XCTAssertEqual(String(cString: try XCTUnwrap(kind)), "URI")
            case .fit(let ordinal), .xyz(let ordinal, _, _):
                var destination: CGPDFArrayRef?; XCTAssertTrue(CGPDFDictionaryGetArray(a, "Dest", &destination))
                let dest = try XCTUnwrap(destination)
                var pageRef: CGPDFDictionaryRef?, mode: UnsafePointer<CChar>?
                XCTAssertTrue(CGPDFArrayGetDictionary(dest, 0, &pageRef)); XCTAssertEqual(pageRef, doc.page(at: ordinal+1)?.dictionary)
                XCTAssertTrue(CGPDFArrayGetName(dest, 1, &mode))
                if case .xyz(_, let x, let y) = try targetValue(raw, syntax: s, pages: pages) {
                    XCTAssertEqual(String(cString: try XCTUnwrap(mode)), "XYZ"); XCTAssertEqual(CGPDFArrayGetCount(dest), 5)
                    var px: CGPDFReal = 0, py: CGPDFReal = 0, zoom: CGPDFObjectRef?
                    XCTAssertTrue(CGPDFArrayGetNumber(dest, 2, &px)); XCTAssertTrue(CGPDFArrayGetNumber(dest, 3, &py))
                    XCTAssertEqual(Double(px), x); XCTAssertEqual(Double(py), y)
                    XCTAssertTrue(CGPDFArrayGetObject(dest, 4, &zoom)); XCTAssertEqual(CGPDFObjectGetType(try XCTUnwrap(zoom)), .null)
                } else { XCTAssertEqual(String(cString: try XCTUnwrap(mode)), "Fit"); XCTAssertEqual(CGPDFArrayGetCount(dest), 2) }
            case .attachment(let name, let payload):
                var fs: CGPDFDictionaryRef?, ef: CGPDFDictionaryRef?, embedded: CGPDFStreamRef?
                XCTAssertTrue(CGPDFDictionaryGetDictionary(a, "FS", &fs)); let specification = try XCTUnwrap(fs)
                let unicodeName = try cgText(specification, "UF")
                XCTAssertEqual(Array(unicodeName.utf16), Array(name.utf16))
                let legacy = try cgText(specification, "F")
                let rawFS = try s.dictionary(try XCTUnwrap(raw[d("FS")]))
                XCTAssertEqual(legacy, try text(try XCTUnwrap(rawFS[d("F")]), s))
                XCTAssertTrue(CGPDFDictionaryGetDictionary(specification, "EF", &ef))
                XCTAssertTrue(CGPDFDictionaryGetStream(try XCTUnwrap(ef), "F", &embedded))
                var format = CGPDFDataFormat.raw
                XCTAssertEqual(try XCTUnwrap(CGPDFStreamCopyData(try XCTUnwrap(embedded), &format)) as Data, payload)
            }
        }
    }
    private static func cgText(_ dictionary: CGPDFDictionaryRef, _ key: String) throws -> String {
        var string: CGPDFStringRef?; XCTAssertTrue(CGPDFDictionaryGetString(dictionary, key, &string))
        return try XCTUnwrap(CGPDFStringCopyTextString(try XCTUnwrap(string))) as String
    }
    private static func raster(_ bytes: Data, page: Int, scale: Int) throws -> Data {
        let document = try XCTUnwrap(CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) })
        let actual = try XCTUnwrap(document.page(at: page)); let w = 300*scale, h = 400*scale
        var pixels = Data(repeating: 255, count: w*h*4)
        try pixels.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data: storage.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: w, height: h))
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale)); context.drawPDFPage(actual)
        }
        return pixels
    }
    static func inventory(_ root: URL) throws -> [String:String] {
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { throw OperationError(code: .verificationFailed) }
        var result: [String:String] = [:]
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw OperationError(code: .verificationFailed) }
            if values.isRegularFile == true { result[String(url.path.dropFirst(root.path.count+1))] = hash(try Data(contentsOf: url)) }
        }
        return result
    }
}
