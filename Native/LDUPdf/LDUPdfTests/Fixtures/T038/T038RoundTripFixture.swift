import CoreGraphics
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Value-only observations of the exact owned bytes. All PDF/CG objects stay
/// within the caller's off-main task; this helper produces no PDF candidates.
nonisolated enum T038RoundTripFixture {
    static let caseID = "T038-text-change"
    static let changedText = "T038_CHANGED_CONTENT"

    struct Observation: Codable, Sendable {
        let sha256: String
        let byteCount: Int
        let pageCount: Int
        let selectedInkSHA256: String
        let unselectedPageSHA256: String
        let containsChangedText: Bool
        let containsOldSelectedText: Bool
        let containsRetainedText: Bool
        let containsPage2Text: Bool
    }

    static func observe(_ bytes: Data) throws -> Observation {
        try autoreleasepool {
            let pdf = try XCTUnwrap(PDFDocument(data: bytes))
            XCTAssertEqual(pdf.pageCount, 2)
            let first = try XCTUnwrap(pdf.page(at: 0)?.string)
            let second = try XCTUnwrap(pdf.page(at: 1)?.string)
            let raster = try T033Fixtures.raster(bytes, page: 1)
            // PDF coordinates around only the changed baseline, excluding the
            // retained text at y=740 and the lower-page image/colored canaries.
            var selectedInk = Data()
            for y in 680..<725 {
                let start = ((792 - 1 - y) * 612 + 72) * 4
                selectedInk.append(raster[start..<start + 300 * 4])
            }
            return Observation(sha256: T033Fixtures.hash(bytes), byteCount: bytes.count, pageCount: pdf.pageCount,
                selectedInkSHA256: T033Fixtures.hash(selectedInk),
                unselectedPageSHA256: T033Fixtures.hash(try T033Fixtures.raster(bytes, page: 2)),
                containsChangedText: first.contains(changedText), containsOldSelectedText: first.contains("OLD_T033"),
                containsRetainedText: first.contains("KEEP_T033"), containsPage2Text: second.contains("PAGE2_T033"))
        }
    }

    static func checkPublished(_ bytes: Data, original: Data, font: Data) throws -> Observation {
        try autoreleasepool {
            // Independent CG content scanning + SFNT/W/CMap/GID/TJ/CTLine,
            // retained resource semantics/decoded streams, Info, Widget/AP, geometry,
            // original semantic/color canaries and untouched-page pixel equality.
            try T033Fixtures.checkInstalledTrueType(bytes, original: original, font: font, text: changedText)
            let before = try observe(original), after = try observe(bytes)
            XCTAssertTrue(before.containsOldSelectedText); XCTAssertFalse(before.containsChangedText)
            XCTAssertTrue(after.containsChangedText); XCTAssertFalse(after.containsOldSelectedText)
            XCTAssertTrue(after.containsRetainedText); XCTAssertTrue(after.containsPage2Text)
            XCTAssertNotEqual(after.selectedInkSHA256, before.selectedInkSHA256)
            XCTAssertEqual(after.unselectedPageSHA256, before.unselectedPageSHA256)
            return after
        }
    }

    /// Read only this test's private root to detect persistent stage/publication
    /// side effects of stale refusals. This is not an ephemeral dispatch probe.
    static func inventory(_ root: URL) throws -> [String: String] {
        let manager = FileManager.default
        guard let entries = manager.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]) else {
            throw OperationError(code: .verificationFailed)
        }
        var result: [String: String] = [:]
        for case let url as URL in entries {
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                let relative = String(url.path.dropFirst(root.path.count + 1))
                result[relative] = T033Fixtures.hash(try Data(contentsOf: url))
            }
        }
        return result
    }
}

import CoreText

// Additive family oracle. The original change oracle above is deliberately
// untouched; its literal baseline cannot be reused for the disjoint Add case.
extension T038RoundTripFixture {
    enum TextAction: String, Sendable, Equatable { case add, format, remove
        var prefix: String { "T038-text-" + rawValue }
        var caseID: String { "Q2-TXT-" + rawValue.uppercased() }
        var frame: PDFRect { .init(x: 72, y: self == .add ? 620 : 640, width: 300, height: self == .add ? 70 : 90) }
        var style: TextStyleValue { .init(fontName: "AndaleMono", fontSize: self == .format ? 22 : 18,
            color: .init(red: 0, green: 0, blue: self == .format ? 0.8 : 0, alpha: 1), alignment: self == .format ? .center : .left) }
        var expectation: TextExpectation { .init(action: rawValue, oldSelectedText: "OLD_T033",
            oldTextDisposition: self == .remove ? "absent" : "retained",
            newText: self == .add ? "T038_ADDED_CONTENT" : self == .format ? "OLD_T033" : "",
            origin: [72, self == .add ? 650 : 700], frame: [frame.x, frame.y, frame.width, frame.height],
            fontName: self == .remove ? "" : "AndaleMono", fontSize: self == .format ? 22 : self == .add ? 18 : 0,
            color: self == .format ? [0, 0, 0.8] : [0, 0, 0], alignment: self == .format ? "center" : "left",
            selectedPageOrdinal: 0, unselectedText: ["KEEP_T033", "PAGE2_T033"], title: "T033 metadata canary",
            widgetValue: "FORM_T033", noteContents: "ANNOT_T033") }
    }
    struct TextExpectation: Codable, Sendable {
        let action: String, oldSelectedText: String, oldTextDisposition: String, newText: String
        let origin: [Double], frame: [Double], fontName: String, fontSize: Double, color: [Double], alignment: String
        let selectedPageOrdinal: Int, unselectedText: [String], title: String, widgetValue: String, noteContents: String
    }
    struct FamilyObservation: Codable, Sendable {
        let sha256: String, byteCount: Int, pageCount: Int, selectedInkSHA256: String, unselectedPageSHA256: String
        let containsOldSelectedText: Bool, containsAddedText: Bool, containsRetainedText: Bool, containsPage2Text: Bool
    }
    static func observeFamily(_ bytes: Data, action: TextAction) throws -> FamilyObservation {
        try autoreleasepool {
            let pdf = try XCTUnwrap(PDFDocument(data: bytes)), first = try XCTUnwrap(pdf.page(at: 0)?.string)
            let second = try XCTUnwrap(pdf.page(at: 1)?.string)
            return FamilyObservation(sha256: T033Fixtures.hash(bytes), byteCount: bytes.count, pageCount: pdf.pageCount,
                selectedInkSHA256: T033Fixtures.hash(try familyPixels(bytes, frame: action.frame, selected: true)),
                unselectedPageSHA256: T033Fixtures.hash(try T033Fixtures.raster(bytes, page: 2)),
                containsOldSelectedText: first.contains("OLD_T033"), containsAddedText: first.contains("T038_ADDED_CONTENT"),
                containsRetainedText: first.contains("KEEP_T033"), containsPage2Text: second.contains("PAGE2_T033"))
        }
    }
    static func checkFamily(_ bytes: Data, original: Data, font: Data?, action: TextAction) throws -> FamilyObservation {
        try autoreleasepool {
            try T033Fixtures.check(bytes, original: original, changed: action == .format ? "style" : action.rawValue,
                replacement: "T038_ADDED_CONTENT")
            let before = try observeFamily(original, action: action), after = try observeFamily(bytes, action: action)
            XCTAssertEqual(after.pageCount, 2); XCTAssertTrue(before.containsOldSelectedText)
            XCTAssertEqual(after.containsOldSelectedText, action != .remove)
            XCTAssertEqual(after.containsAddedText, action == .add)
            XCTAssertTrue(after.containsRetainedText); XCTAssertTrue(after.containsPage2Text)
            XCTAssertNotEqual(after.selectedInkSHA256, before.selectedInkSHA256)
            XCTAssertEqual(after.unselectedPageSHA256, before.unselectedPageSHA256)
            XCTAssertEqual(try familyPixels(bytes, frame: action.frame, selected: false),
                try familyPixels(original, frame: action.frame, selected: false), "All pixels outside literal intent frame")
            let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), oldProvider = try XCTUnwrap(CGDataProvider(data: original as CFData))
            let pdf = try XCTUnwrap(CGPDFDocument(provider)), oldPDF = try XCTUnwrap(CGPDFDocument(oldProvider))
            let page = try XCTUnwrap(pdf.page(at: 1)), oldPage = try XCTUnwrap(oldPDF.page(at: 1))
            for index in 1...2 {
                let actualPage = try XCTUnwrap(pdf.page(at: index)), originalPage = try XCTUnwrap(oldPDF.page(at: index))
                XCTAssertEqual(actualPage.getBoxRect(.cropBox), originalPage.getBoxRect(.cropBox))
            }
            XCTAssertEqual(try T033ContentObserver.content(XCTUnwrap(pdf.page(at: 2))),
                try T033ContentObserver.content(XCTUnwrap(oldPDF.page(at: 2))))
            let observed = try T033ContentObserver.observe(page, safePoint: {}), old = try T033ContentObserver.observe(oldPage, safePoint: {})
            XCTAssertEqual(old.text.count, 2)
            XCTAssertEqual(observed.paint, old.paint)
            switch action {
            case .add:
                XCTAssertEqual(observed.text.count, 3); XCTAssertEqual(Array(observed.order.dropLast()), old.order)
            case .format:
                XCTAssertEqual(observed.text.count, 2); XCTAssertEqual(Array(observed.order.dropLast()), Array(old.order.dropFirst()))
            case .remove:
                XCTAssertEqual(observed.text, Array(old.text.dropFirst())); XCTAssertEqual(observed.order, Array(old.order.dropFirst()))
                XCTAssertNil(font)
                // No overlay or invisible old show: the strict operator observer
                // admits neither Tr=3 nor a new white path. The vacated ink area
                // must actually be white, including all RGBA bytes.
                let oldInk = PDFRect(x: 72, y: 680, width: 120, height: 45)
                XCTAssertTrue(try familyPixels(bytes, frame: oldInk, selected: true).allSatisfy { $0 == 255 })
            }
            if action != .remove {
                try checkFamilyFont(page, show: XCTUnwrap(observed.text.last), font: XCTUnwrap(font), action: action)
            }
            try familyConservation(original, bytes, addedFont: action != .remove)
            return after
        }
    }
    private static func familyPixels(_ bytes: Data, frame: PDFRect, selected: Bool) throws -> Data {
        let raster = try T033Fixtures.raster(bytes, page: 1)
        var result = Data()
        for y in 0..<792 {
            let inY = y >= Int(frame.y) && y < Int(frame.y + frame.height)
            let row = (791 - y) * 612 * 4
            if selected && inY { result.append(raster[(row + Int(frame.x) * 4)..<(row + Int(frame.x + frame.width) * 4)]) }
            else if !selected {
                if inY {
                    result.append(raster[row..<(row + Int(frame.x) * 4)])
                    result.append(raster[(row + Int(frame.x + frame.width) * 4)..<(row + 612 * 4)])
                } else { result.append(raster[row..<(row + 612 * 4)]) }
            }
        }
        return result
    }
    private static func familyConservation(_ original: Data, _ bytes: Data, addedFont: Bool) throws {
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
        let before = try T033IndependentInventory.read(original), after = try T033IndependentInventory.read(bytes)
        XCTAssertEqual(before.count, after.count)
        for (a, b) in zip(before, after) {
            if addedFont, a[0] as? String == "Resources", (a[1] as? NSNumber)?.intValue == 1 {
                let left = try entries(a[2]), right = try entries(b[2])
                XCTAssertEqual(Set(left.keys), Set(right.keys))
                for (key, value) in left {
                    let actual = try XCTUnwrap(right[key])
                    if key == "Font" {
                        let oldFonts = try entries(value), newFonts = try entries(actual)
                        XCTAssertEqual(newFonts.count, oldFonts.count + 1)
                        for (name, payload) in oldFonts { XCTAssertTrue(try XCTUnwrap(newFonts[name]).isEqual(payload)) }
                    } else { XCTAssertTrue(value.isEqual(actual)) }
                }
            } else { XCTAssertTrue(a.isEqual(b), "Info/catalog/forms/Widget AP/note/resource semantic payload") }
        }
        for value in [original, bytes] {
            let start = try XCTUnwrap(value.range(of: Data("\ntrailer".utf8), options: .backwards))
            let end = try XCTUnwrap(value.range(of: Data("startxref".utf8), options: .backwards))
            guard start.upperBound < end.lowerBound else { throw OperationError(code: .verificationFailed) }
            XCTAssertFalse(String(decoding: value[start.upperBound..<end.lowerBound], as: UTF8.self).contains("/ID"))
        }
    }
    /// Independent CG operators, literal positions, CTLine glyphs and SFNT hmtx
    /// metrics. No candidate-derived expected origin or producer preview plan.
    private static func checkFamilyFont(_ page: CGPDFPage, show: T033ContentObserver.TextShow, font: Data, action: TextAction) throws {
        let expected = action.expectation
        XCTAssertEqual(font.count, 109700); XCTAssertTrue(font.starts(with: [0, 1, 0, 0]))
        let provider = try XCTUnwrap(CGDataProvider(data: font as CFData)), graphics = try XCTUnwrap(CGFont(provider))
        let ctFont = CTFontCreateWithGraphicsFont(graphics, expected.fontSize, nil, nil)
        XCTAssertEqual(CTFontCopyPostScriptName(ctFont) as String, expected.fontName)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: expected.newText, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont, NSAttributedString.Key(kCTKernAttributeName as String): 0]))
        let offset = CTLineGetPenOffsetForFlush(line, action == .format ? 0.5 : 0, 300)
        XCTAssertEqual(show.matrix.count, 6)
        XCTAssertEqual(Array(show.matrix.prefix(4)), [1, 0, 0, 1])
        XCTAssertEqual(show.matrix[4], 72 + offset, accuracy: 0.001)
        XCTAssertEqual(show.matrix[5], expected.origin[1]); XCTAssertEqual(show.size, expected.fontSize)
        XCTAssertEqual(show.color, expected.color); XCTAssertNil(show.actualText)
        var glyphs: [CGGlyph] = [], points: [CGPoint] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var ids = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, .init(location: 0, length: count), &ids); CTRunGetPositions(run, .init(location: 0, length: count), &positions)
            glyphs += ids; points += positions
        }
        XCTAssertEqual(glyphs.count, expected.newText.utf16.count)
        func dictionary(_ parent: CGPDFDictionaryRef, _ name: String) throws -> CGPDFDictionaryRef {
            var value: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(parent, name, &value), let value else { throw OperationError(code: .verificationFailed) }
            return value
        }
        func stream(_ parent: CGPDFDictionaryRef, _ name: String) throws -> Data {
            var value: CGPDFStreamRef?, format = CGPDFDataFormat.raw
            guard CGPDFDictionaryGetStream(parent, name, &value), let value,
                  let data = CGPDFStreamCopyData(value, &format), format == .raw else { throw OperationError(code: .verificationFailed) }
            return data as Data
        }
        let resources = try dictionary(XCTUnwrap(page.dictionary), "Resources"), fonts = try dictionary(resources, "Font")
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
        var tables: [String: (Int, Int)] = [:]
        let count = try u16(4)
        guard count > 0, count <= 128 else { throw OperationError(code: .verificationFailed) }
        for i in 0..<count {
            let at = 12 + i * 16, start = try u32(at + 8), length = try u32(at + 12)
            guard at + 16 <= font.count, start <= font.count, length <= font.count - start else { throw OperationError(code: .verificationFailed) }
            tables[String(decoding: font[at..<at + 4], as: UTF8.self)] = (start, length)
        }
        let head = try XCTUnwrap(tables["head"]), hhea = try XCTUnwrap(tables["hhea"]), hmtx = try XCTUnwrap(tables["hmtx"])
        let maxp = try XCTUnwrap(tables["maxp"]), units = try u16(head.0 + 18), metrics = try u16(hhea.0 + 34), totalGlyphs = try u16(maxp.0 + 4)
        guard units > 0, metrics > 0, metrics <= totalGlyphs, metrics * 4 <= hmtx.1 else { throw OperationError(code: .verificationFailed) }
        var widths: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(cidFont, "W", &widths), let widths else { throw OperationError(code: .verificationFailed) }
        var declared: [Int: Double] = [:], i = 0
        while i < CGPDFArrayGetCount(widths) {
            var first = CGPDFInteger(0), last = CGPDFInteger(0), list: CGPDFArrayRef?, value = CGPDFReal(0)
            guard CGPDFArrayGetInteger(widths, i, &first), first >= 0, first <= 4096 else { throw OperationError(code: .verificationFailed) }; i += 1
            if CGPDFArrayGetArray(widths, i, &list), let list {
                guard CGPDFArrayGetCount(list) <= 4096 else { throw OperationError(code: .verificationFailed) }
                for j in 0..<CGPDFArrayGetCount(list) {
                    guard CGPDFArrayGetNumber(list, j, &value) else { throw OperationError(code: .verificationFailed) }; declared[first + j] = Double(value)
                }; i += 1
            } else {
                guard CGPDFArrayGetInteger(widths, i, &last), last >= first, last <= 4096,
                      CGPDFArrayGetNumber(widths, i + 1, &value) else { throw OperationError(code: .verificationFailed) }
                for cid in first...last { declared[cid] = Double(value) }; i += 2
            }
        }
        var actualGlyphs: [CGGlyph] = [], actualPositions: [Double] = [], cursor = 0.0
        let characters = Array(expected.newText.utf16)
        for token in show.payload {
            switch token {
            case .number(let adjust): cursor -= adjust * expected.fontSize / 1000
            case .bytes(let bytes):
                guard bytes.count % 2 == 0 else { throw OperationError(code: .verificationFailed) }
                for j in stride(from: 0, to: bytes.count, by: 2) {
                    let cid = Int(bytes[j]) * 256 + Int(bytes[j + 1])
                    guard cid > 0, cid * 2 + 1 < map.count else { throw OperationError(code: .verificationFailed) }
                    let gid = Int(map[cid * 2]) * 256 + Int(map[cid * 2 + 1]), index = actualGlyphs.count
                    guard gid < totalGlyphs, index < characters.count else { throw OperationError(code: .verificationFailed) }
                    let width = try XCTUnwrap(declared[cid])
                    XCTAssertEqual(width, try Double(u16(hmtx.0 + min(gid, metrics - 1) * 4)) * 1000 / Double(units), accuracy: 0.000001)
                    XCTAssertTrue(unicode.contains(String(format: "<%04X> <%04X>", cid, characters[index])))
                    actualGlyphs.append(CGGlyph(gid)); actualPositions.append(cursor); cursor += width * expected.fontSize / 1000
                }
            default: throw OperationError(code: .verificationFailed)
            }
        }
        XCTAssertEqual(actualGlyphs, glyphs); XCTAssertEqual(actualPositions.count, points.count)
        for (position, point) in zip(actualPositions, points) { XCTAssertEqual(position, Double(point.x), accuracy: 0.001) }
    }
}
