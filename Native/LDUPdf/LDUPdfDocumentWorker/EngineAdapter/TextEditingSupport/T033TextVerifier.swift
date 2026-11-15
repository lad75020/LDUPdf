import CoreGraphics
import Foundation
import PDFKit

/// Saved-PDF verification is independent of PDFium's handles and return values.
/// Core Text's pre-mutation measured plan supplies the requested glyph positions;
/// CG independently reads actual operators/font program/CMap/CID map/widths.
nonisolated enum T033TextVerifier {
    static func verify(source: Data, candidate: Data, pageIndex: Int,
                       selected: T033ContentObserver.TextShow?, plan: [String: Any]?,
                       font: Data?, size: Double?, color: [Double]?, frame: PDFRect?,
                       requestedText: String? = nil, safePoint: () throws -> Void) throws {
        try safePoint()
        let a = try cg(source), b = try cg(candidate)
        guard a.numberOfPages == b.numberOfPages, !a.isEncrypted, !b.isEncrypted else { throw OperationError(code: .fidelityRequiresReview) }
        // Existing strict independent graph inventory: retains actual dictionaries,
        // unused fonts, XObjects, forms, annotations and catalog/metadata payloads.
        let old = try LDUPdfNativeStage.preservation(source, password: nil)
        let new = try LDUPdfNativeStage.preservation(candidate, password: nil)
        try resources(old, new, selectedPage: pageIndex+1, allowFont: plan != nil)
        let platformA = try PDFKitStage.inventory(source, credential: nil)
        let platformB = try PDFKitStage.inventory(candidate, credential: nil)
        guard platformA.attributes == platformB.attributes, platformA.encrypted == platformB.encrypted,
              platformA.role == platformB.role, platformA.access == platformB.access,
              platformA.pages.count == platformB.pages.count else { throw OperationError(code: .fidelityRequiresReview) }
        for ordinal in 0..<a.numberOfPages {
            try safePoint()
            guard let p = a.page(at: ordinal+1), let q = b.page(at: ordinal+1),
                  p.getBoxRect(.mediaBox) == q.getBoxRect(.mediaBox), p.getBoxRect(.cropBox) == q.getBoxRect(.cropBox),
                  p.rotationAngle == q.rotationAngle,
                  try T033PageProperties.snapshot(p) == T033PageProperties.snapshot(q) else { throw OperationError(code: .fidelityRequiresReview) }
            if ordinal != pageIndex {
                guard platformA.pages[ordinal] == platformB.pages[ordinal],
                      try T033ContentObserver.content(p) == T033ContentObserver.content(q) else {
                    throw OperationError(code: .fidelityRequiresReview)
                }
                continue
            }
            let before = try T033ContentObserver.observe(p, safePoint: safePoint)
            let after = try T033ContentObserver.observe(q, safePoint: safePoint, allowGeneratedActualText: true)
            guard before.paint == after.paint else { throw OperationError(code: .fidelityRequiresReview) }
            var retainedOrder = before.order
            if let selected {
                guard let index = retainedOrder.firstIndex(of: .text(selected)) else { throw OperationError(code: .revisionConflict) }
                retainedOrder.remove(at: index)
            }
            guard Array(after.order.prefix(retainedOrder.count)) == retainedOrder,
                  after.order.dropFirst(retainedOrder.count).allSatisfy({ if case .text = $0 { return true }; return false }) else {
                throw OperationError(code: .fidelityRequiresReview)
            }
            var retained = before.text
            if let selected {
                let matches = retained.indices.filter { retained[$0] == selected }
                guard matches.count == 1 else { throw OperationError(code: .revisionConflict) }
                retained.remove(at: matches[0])
            }
            guard after.text.count >= retained.count, Array(after.text.prefix(retained.count)) == retained else {
                throw OperationError(code: .fidelityRequiresReview)
            }
            let created = Array(after.text.dropFirst(retained.count))
            if let plan, let font, let size, let color, let frame, let requestedText {
                try newText(created, page: q, plan: plan, font: font, size: size, color: color, frame: frame, requestedText: requestedText)
            } else {
                guard created.isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
            }
        }
        // No output source repair, no PDFKit serialization and no qpdf authoring.
        try safePoint()
    }
    static func selectedShow(page: CGPDFPage, matrix: [Double], fontSize: Double,
                             text: String, safePoint: () throws -> Void) throws -> T033ContentObserver.TextShow {
        let page = try T033ContentObserver.observe(page, safePoint: safePoint)
        let matches = page.text.filter { $0.matrix == matrix && $0.size == fontSize }
        guard matches.count == 1, !text.isEmpty else { throw OperationError(code: .unsupportedContent) }
        // Native source observation binds exact text plus matrix; independent CG
        // admits a unique source show at that matrix, never a raw slot number.
        return matches[0]
    }
    static func sourceFontIsSubset(page: CGPDFPage, show: T033ContentObserver.TextShow) throws -> Bool {
        guard let pageDictionary = page.dictionary else { throw OperationError(code: .invalidPDF) }
        let font = try subdict(subdict(subdict(pageDictionary, "Resources"), "Font"), show.font)
        var baseName: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(font, "BaseFont", &baseName), let baseName else {
            throw OperationError(code: .unsupportedContent)
        }
        let bytes = Array(String(cString: baseName).utf8)
        guard bytes.count <= 1024 else { throw OperationError(code: .resourceLimit) }
        return bytes.count > 7 && bytes[6] == 43 && bytes.prefix(6).allSatisfy { (65...90).contains($0) }
    }
    private static func cg(_ data: Data) throws -> CGPDFDocument {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider) else { throw OperationError(code: .invalidPDF) }; return pdf
    }
    private static func dictionary(_ value: Any) throws -> [String: NSArray] {
        guard let tagged = value as? NSArray, tagged.count == 2, tagged[0] as? String == "dictionary",
              let entries = tagged[1] as? [NSArray], entries.count <= 4096 else { throw OperationError(code: .fidelityRequiresReview) }
        var result: [String: NSArray] = [:]
        for entry in entries {
            guard entry.count == 2, let key = entry[0] as? String, let value = entry[1] as? NSArray,
                  result.updateValue(value, forKey: key) == nil else { throw OperationError(code: .fidelityRequiresReview) }
        }; return result
    }
    private static func resources(_ before: Data, _ after: Data, selectedPage: Int, allowFont: Bool) throws {
        guard let a = try JSONSerialization.jsonObject(with: before) as? [NSArray],
              let b = try JSONSerialization.jsonObject(with: after) as? [NSArray], a.count == b.count else { throw OperationError(code: .fidelityRequiresReview) }
        for (x, y) in zip(a,b) {
            if x.isEqual(y) { continue }
            guard allowFont, x.count == 3, y.count == 3, x[0] as? String == "Resources", y[0] as? String == "Resources",
                  (x[1] as? NSNumber)?.intValue == selectedPage, (y[1] as? NSNumber)?.intValue == selectedPage else {
                throw OperationError(code: .fidelityRequiresReview)
            }
            let old = try dictionary(x[2]), new = try dictionary(y[2])
            guard Set(new.keys).subtracting(old.keys).isSubset(of: ["Font"]), Set(old.keys).isSubset(of: Set(new.keys)) else { throw OperationError(code: .fidelityRequiresReview) }
            for (key, value) in old {
                guard let other = new[key] else { throw OperationError(code: .fidelityRequiresReview) }
                if key != "Font" { guard value.isEqual(other) else { throw OperationError(code: .fidelityRequiresReview) }; continue }
                let fonts = try dictionary(value), saved = try dictionary(other)
                for (name, font) in fonts { guard let retained = saved[name], font.isEqual(retained) else { throw OperationError(code: .fidelityRequiresReview) } }
                guard saved.count == fonts.count+1 else { throw OperationError(code: .fidelityRequiresReview) }
            }
        }
    }
    private static func subdict(_ d: CGPDFDictionaryRef, _ key: String) throws -> CGPDFDictionaryRef {
        var value: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(d,key,&value), let value else { throw OperationError(code: .fidelityRequiresReview) }; return value
    }
    private static func stream(_ d: CGPDFDictionaryRef, _ key: String) throws -> Data {
        var value: CGPDFStreamRef?, format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(d,key,&value), let value, let bytes = CGPDFStreamCopyData(value,&format),
              format == .raw, CFDataGetLength(bytes) <= 1_048_576 else { throw OperationError(code: .fidelityRequiresReview) }; return bytes as Data
    }
    private static func newText(_ shows: [T033ContentObserver.TextShow], page: CGPDFPage, plan: [String: Any],
                                font: Data, size: Double, color: [Double], frame: PDFRect, requestedText: String) throws {
        guard let lines = plan["lines"] as? [[String: Any]], let map = plan["gidMap"] as? Data,
              let cmap = plan["cmap"] as? String, shows.count == lines.count, !shows.isEmpty,
              let clusters = plan["clusters"] as? [String], clusters.count * 2 + 2 == map.count,
              let logical = plan["logicalText"] as? String, logical.utf16.elementsEqual(requestedText.utf16),
              let pageDictionary = page.dictionary else { throw OperationError(code: .fidelityRequiresReview) }
        let lineText = try lines.map { line -> String in
            guard let value = line["logicalText"] as? String else { throw OperationError(code: .fidelityRequiresReview) }; return value
        }.joined()
        guard lineText.utf16.elementsEqual(requestedText.utf16) else { throw OperationError(code: .fidelityRequiresReview) }
        let fonts = try subdict(subdict(pageDictionary,"Resources"),"Font")
        var fontDictionary: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(fonts,shows[0].font,&fontDictionary), let fontDictionary else { throw OperationError(code: .fidelityRequiresReview) }
        var descendants: CGPDFArrayRef?, descendant: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetArray(fontDictionary,"DescendantFonts",&descendants), let descendants,
              CGPDFArrayGetCount(descendants) == 1, CGPDFArrayGetDictionary(descendants,0,&descendant), let descendant,
              try stream(subdict(descendant,"FontDescriptor"),"FontFile2") == font,
              try stream(descendant,"CIDToGIDMap") == map,
              try stream(fontDictionary,"ToUnicode") == Data(cmap.utf8) else { throw OperationError(code: .fidelityRequiresReview) }
        var encoding: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(fontDictionary,"Encoding",&encoding), let encoding,
              String(cString: encoding) == "Identity-H" else { throw OperationError(code: .fidelityRequiresReview) }
        for (show, line) in zip(shows,lines) {
            guard show.font == shows[0].font, abs(show.size-size) <= 0.001, show.color.count == 3,
                  zip(show.color,color).allSatisfy({ pair in abs(pair.0-pair.1) <= 0.5/255 + 0.000001 }),
                  let codes = line["codes"] as? [NSNumber], let positions = line["positions"] as? [NSNumber],
                  let logical = line["logicalText"] as? String, let needsActualText = line["actualText"] as? Bool,
                  let logicalOffsets = line["logicalOffsets"] as? [NSNumber], logicalOffsets.count == codes.count,
                  let x = line["x"] as? NSNumber, let y = line["y"] as? NSNumber,
                  Array(show.matrix.prefix(4)) == [1,0,0,1],
                  abs(show.matrix[4]-x.doubleValue) <= 0.001, abs(show.matrix[5]-y.doubleValue) <= 0.001,
                  x.doubleValue >= frame.x, x.doubleValue <= frame.x+frame.width,
                  y.doubleValue >= frame.y, y.doubleValue <= frame.y+frame.height else { throw OperationError(code: .fidelityRequiresReview) }
            // ActualText is admissible ONLY on one newly generated measured
            // line, and is bound to the exact requested Unicode and CID clusters.
            // It never substitutes for font program/CMap/glyph/position proof.
            let mapped = try codes.map { code -> String in
                guard code.intValue > 0, code.intValue <= clusters.count else { throw OperationError(code: .fidelityRequiresReview) }
                return clusters[code.intValue - 1]
            }
            let ordered = zip(logicalOffsets, mapped).sorted { $0.0.intValue < $1.0.intValue }
            var logicalCursor = 0
            for (offset, cluster) in ordered {
                guard offset.doubleValue == Double(logicalCursor), !cluster.isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
                logicalCursor += cluster.utf16.count
            }
            guard logicalCursor == logical.utf16.count,
                  ordered.map({ $0.1 }).joined().utf16.elementsEqual(logical.utf16) else { throw OperationError(code: .fidelityRequiresReview) }
            let actualText = Data([0xfe, 0xff]) + Data(logical.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] })
            guard show.actualText == (needsActualText ? actualText : nil) else { throw OperationError(code: .fidelityRequiresReview) }
            var observed: [UInt16] = [], offsets: [Double] = [], cursor = 0.0
            for token in show.payload {
                switch token {
                case .number(let adjustment): cursor -= adjustment * size/1000
                case .bytes(let bytes):
                    guard bytes.count%2 == 0 else { throw OperationError(code: .fidelityRequiresReview) }
                    for i in stride(from: 0, to: bytes.count, by: 2) {
                        let code = UInt16(bytes[i]) << 8 | UInt16(bytes[i+1]); observed.append(code); offsets.append(cursor)
                        let cid = Int(code)
                        guard cid*2+1 < map.count else { throw OperationError(code: .fidelityRequiresReview) }
                        let gid = Int(map[cid*2]) * 256 + Int(map[cid*2+1])
                        let declared = try width(descendant,cid: cid)
                        guard abs(declared - (try sfntWidth(font, glyph: gid))) <= 0.001 else { throw OperationError(code: .fidelityRequiresReview) }
                        cursor += declared * size/1000
                    }
                default: throw OperationError(code: .fidelityRequiresReview)
                }
            }
            guard observed.map(Int.init) == codes.map(\.intValue), offsets.count == positions.count+1,
                  abs(offsets[0]) <= 0.001, zip(offsets.dropFirst(),positions).allSatisfy({ pair in abs(pair.0-pair.1.doubleValue) <= 0.001 }) else {
                throw OperationError(code: .fidelityRequiresReview)
            }
        }
    }
    private static func sfntWidth(_ font: Data, glyph: Int) throws -> Double {
        func u16(_ offset: Int) throws -> Int {
            guard offset >= 0, offset+1 < font.count else { throw OperationError(code: .fidelityRequiresReview) }
            return Int(font[offset])*256+Int(font[offset+1])
        }
        func u32(_ offset: Int) throws -> Int { try u16(offset)*65536+u16(offset+2) }
        let count = try u16(4)
        guard count > 0, count <= 128 else { throw OperationError(code: .fidelityRequiresReview) }
        var tables: [String: (Int,Int)] = [:]
        for i in 0..<count {
            let offset = 12+i*16
            guard offset+16 <= font.count else { throw OperationError(code: .fidelityRequiresReview) }
            let tag = String(decoding: font[offset..<offset+4],as: UTF8.self)
            let start = try u32(offset+8), length = try u32(offset+12)
            guard start >= 0, start <= font.count, length <= font.count-start, tables[tag] == nil else { throw OperationError(code: .fidelityRequiresReview) }
            tables[tag] = (start,length)
        }
        guard let head = tables["head"], head.1 >= 54, let hhea = tables["hhea"], hhea.1 >= 36,
              let maxp = tables["maxp"], maxp.1 >= 6, let metrics = tables["hmtx"] else { throw OperationError(code: .fidelityRequiresReview) }
        let units = try u16(head.0+18), longMetrics = try u16(hhea.0+34), glyphs = try u16(maxp.0+4)
        guard units > 0, glyph >= 0, glyph < glyphs, longMetrics > 0, longMetrics <= glyphs,
              longMetrics*4 <= metrics.1 else { throw OperationError(code: .fidelityRequiresReview) }
        return try Double(u16(metrics.0+min(glyph,longMetrics-1)*4))*1000/Double(units)
    }
    private static func width(_ font: CGPDFDictionaryRef, cid: Int) throws -> Double {
        var widths: CGPDFArrayRef?, defaultWidth: CGPDFReal = 1000
        _ = CGPDFDictionaryGetNumber(font,"DW",&defaultWidth)
        guard CGPDFDictionaryGetArray(font,"W",&widths), let widths else { return Double(defaultWidth) }
        let count = CGPDFArrayGetCount(widths); guard count <= 16384 else { throw OperationError(code: .resourceLimit) }
        var i = 0
        while i < count {
            var first: CGPDFInteger = 0, last: CGPDFInteger = 0, list: CGPDFArrayRef?, value: CGPDFReal = 0
            guard CGPDFArrayGetInteger(widths,i,&first), first >= 0, first <= 65535, i+1 < count else { throw OperationError(code: .fidelityRequiresReview) }; i += 1
            if CGPDFArrayGetArray(widths,i,&list), let list {
                let n = CGPDFArrayGetCount(list); guard n <= 4096 else { throw OperationError(code: .resourceLimit) }
                if cid >= first && cid-first < n {
                    guard CGPDFArrayGetNumber(list,cid-first,&value), value.isFinite, value >= 0 else { throw OperationError(code: .fidelityRequiresReview) }; return Double(value)
                }; i += 1
            } else {
                guard CGPDFArrayGetInteger(widths,i,&last), last >= first, last <= 65535, i+1 < count,
                      CGPDFArrayGetNumber(widths,i+1,&value), value.isFinite, value >= 0 else { throw OperationError(code: .fidelityRequiresReview) }
                if (first...last).contains(cid) { return Double(value) }; i += 2
            }
        }
        return Double(defaultWidth)
    }
}
