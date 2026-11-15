#if DEBUG
import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit

nonisolated struct OOXMLPDFStyle: Equatable {
    let font: String, size: CGFloat, bold: Bool, italic: Bool, color: String, rtl: Bool
}
nonisolated struct OOXMLPDFRun { let text: String, style: OOXMLPDFStyle }
nonisolated struct OOXMLPDFCell {
    let runs: [OOXMLPDFRun], bounds: CGRect
    var text: String { runs.map(\.text).joined() }
}
nonisolated struct OOXMLPDFPage {
    let size: CGSize, rows: [[OOXMLPDFCell]], graphics: [OOXMLPDFGraphic]
    let sourceOrdinal: Int
}

/// PDFKit supplies Unicode and native line membership; Core Text supplies bidi
/// run direction. Geometry partitions cells, never reorders their codepoints.
/// No string in the qualification fixtures is known to this extractor.
nonisolated enum OOXMLPDFText {
    private struct Glyph { let range: NSRange, bounds: CGRect }
    private struct Line { var indices: Set<Int>; var bounds: CGRect }
    private struct Replacement { let range: NSRange, text: String }
    static func rows(_ page: PDFPage, actualText: [OOXMLPDFActualText] = [], sourceShows: [OOXMLPDFTextShow] = [], safePoint: () throws -> Void) throws -> [[OOXMLPDFCell]] {
        guard let text = page.attributedString, text.length > 0, text.length <= 20_000,
              text.string == page.string, (1...20_000).contains(page.numberOfCharacters),
              let selection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)),
              selection.string == text.string else { throw OperationError(code: .fidelityRequiresReview) }
        guard text.string.unicodeScalars.allSatisfy({ scalar in
            scalar.value == 9 || scalar.value == 10 || scalar.value == 13 ||
            (scalar.value >= 32 && scalar.value != 0xfffd && scalar.value != 0xfffe && scalar.value != 0xffff)
        }) else { throw OperationError(code: .fidelityRequiresReview) }
        // PDFKit's range/geometry domain is kept separate from the UTF-16
        // domain of NSAttributedString. A native glyph can represent a ligature,
        // surrogate pair, combining sequence or ActualText replacement.
        let count = page.numberOfCharacters, box = page.bounds(for: .mediaBox)
        var values: [String] = [], rectangles: [CGRect] = []
        for index in 0..<count {
            try safePoint()
            let single = page.selection(for: NSRange(location: index, length: 1))
            let value = single?.string ?? ""
            // Selection ranges and selected text share the same index domain.
            // characterBounds(at:) can index native glyphs without synthesized
            // line breaks, shifting later bounds into adjacent table columns.
            var rect = single?.bounds(for: page) ?? .null
            if rect.isNull || rect.isEmpty { rect = page.characterBounds(at: index) }
            values.append(value); rectangles.append(rect)
        }
        // Establish source-show exclusivity before selecting ANY replacement.
        // A metrics rectangle is selection geometry, not authority to consume
        // an ordinary or another marked source show that happens to lie in it.
        let claims = try ownership(page, actualText: actualText, shows: sourceShows,
                                   values: values, rectangles: rectangles, safePoint: safePoint)
        var replacements: [Replacement] = [], replaced = Set<Int>()
        for span in actualText {
            // The interior of the source metrics rectangle selects the actual
            // native range. Never search/replace a token elsewhere on the page.
            let interior = span.selectionBounds
            guard let selected = page.selection(for: interior), (1...64).contains(selected.numberOfTextRanges(on: page)) else { throw OperationError(code: .fidelityRequiresReview) }
            var indices = Set<Int>()
            for index in 0..<selected.numberOfTextRanges(on: page) {
                let range = selected.range(at: index, on: page)
                guard valid(range, count: count) else { throw OperationError(code: .fidelityRequiresReview) }
                indices.formUnion(range.location..<NSMaxRange(range))
            }
            guard indices == claims[span.showOrdinal] else { throw OperationError(code: .fidelityRequiresReview) }
            guard let first = indices.min(), let last = indices.max(), indices.count == last - first + 1 else { throw OperationError(code: .fidelityRequiresReview) }
            let range = NSRange(location: first, length: last - first + 1)
            for index in range.location..<NSMaxRange(range) {
                guard replaced.insert(index).inserted, rectangles[index].intersects(span.bounds),
                      rectangles[index].minX >= span.bounds.minX - 0.1, rectangles[index].maxX <= span.bounds.maxX + 0.1 else { throw OperationError(code: .fidelityRequiresReview) }
            }
            replacements.append(Replacement(range: range, text: span.text))
        }
        var lines: [Line] = [], seen = Set<Int>()
        for nativeLine in selection.selectionsByLine() {
            try safePoint()
            let rect = nativeLine.bounds(for: page)
            guard !rect.isEmpty, [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite),
                  box.insetBy(dx: -0.1, dy: -0.1).contains(rect) else { throw OperationError(code: .fidelityRequiresReview) }
            var indices = Set<Int>()
            for n in 0..<nativeLine.numberOfTextRanges(on: page) {
                let range = nativeLine.range(at: n, on: page)
                guard valid(range, count: count) else { throw OperationError(code: .unsupportedContent) }
                for index in range.location..<NSMaxRange(range) {
                    // Native line fragments can repeat the SAME glyph range.
                    // Set ownership emits it once, without deleting distinct
                    // glyphs that happen to have equal bounds or equal text.
                    seen.insert(index)
                    indices.insert(index)
                }
            }
            // Native line selections can split a table row into separate cells.
            // Merge only boxes sharing at least half the smaller line height.
            var merged = Line(indices: indices, bounds: rect)
            let matches = lines.indices.filter { row in
                !lines[row].indices.isDisjoint(with: indices) || min(lines[row].bounds.maxY, rect.maxY) - max(lines[row].bounds.minY, rect.minY) >= min(lines[row].bounds.height, rect.height) * 0.5
            }
            for row in matches.reversed() {
                merged.indices.formUnion(lines[row].indices); merged.bounds = merged.bounds.union(lines[row].bounds)
                lines.remove(at: row)
            }
            lines.append(merged)
        }
        // Native line selection must account for every non-whitespace code unit.
        for index in 0..<count where !seen.contains(index) {
            guard values[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
        }
        var result: [[OOXMLPDFCell]] = [], originalCells: [String] = [], applied = Set<Int>()
        for line in lines.sorted(by: { $0.bounds.maxY == $1.bounds.maxY ? ($0.indices.min() ?? 0) < ($1.indices.min() ?? 0) : $0.bounds.maxY > $1.bounds.maxY }) {
            try safePoint()
            var glyphs: [Glyph] = []
            for index in line.indices.sorted() {
                let value = values[index]
                if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                let bounds = rectangles[index]
                guard !bounds.isNull, !bounds.isEmpty, [bounds.minX, bounds.minY, bounds.width, bounds.height].allSatisfy(\.isFinite),
                      box.insetBy(dx: -0.1, dy: -0.1).contains(bounds) else { throw OperationError(code: .fidelityRequiresReview) }
                glyphs.append(Glyph(range: NSRange(location: index, length: 1), bounds: bounds))
            }
            var groups: [[Glyph]] = [], group: [Glyph] = [], edge: CGFloat = 0
            for glyph in glyphs.sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
                if !group.isEmpty && glyph.bounds.minX - edge > 18 { groups.append(group); group = [] }
                group.append(glyph); edge = max(group.count == 1 ? glyph.bounds.maxX : edge, glyph.bounds.maxX)
            }
            if !group.isEmpty { groups.append(group) }
            var cells: [OOXMLPDFCell] = []
            for group in groups {
                let logical = group.sorted { $0.range.location < $1.range.location }
                guard let first = logical.first, let last = logical.last else { continue }
                let range = NSRange(location: first.range.location, length: NSMaxRange(last.range) - first.range.location)
                // Interleaved columns/ambiguous reading order must be reviewed.
                let owned = Set(logical.flatMap { $0.range.location..<NSMaxRange($0.range) })
                for offset in range.location..<NSMaxRange(range) where !owned.contains(offset) {
                    guard line.indices.contains(offset), values[offset].trimmingCharacters(in: .whitespaces).isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
                }
                let bounds = group.reduce(CGRect.null) { $0.union($1.bounds) }
                let native = try attributed(page, range)
                originalCells.append(native.string)
                let reconstructed = NSMutableAttributedString(attributedString: native)
                var edits: [(NSRange, String)] = []
                for (index, replacement) in replacements.enumerated() where NSIntersectionRange(range, replacement.range).length > 0 {
                    guard NSIntersectionRange(range, replacement.range) == replacement.range, applied.insert(index).inserted else { throw OperationError(code: .fidelityRequiresReview) }
                    let prefix = try attributed(page, NSRange(location: range.location, length: replacement.range.location - range.location))
                    let middle = try attributed(page, replacement.range)
                    let suffix = try attributed(page, NSRange(location: NSMaxRange(replacement.range), length: NSMaxRange(range) - NSMaxRange(replacement.range)))
                    guard (prefix.string + middle.string + suffix.string).utf16.elementsEqual(native.string.utf16) else { throw OperationError(code: .fidelityRequiresReview) }
                    edits.append((NSRange(location: prefix.length, length: middle.length), replacement.text))
                }
                for (range, value) in edits.sorted(by: { $0.0.location > $1.0.location }) { reconstructed.replaceCharacters(in: range, with: value) }
                cells.append(OOXMLPDFCell(runs: try runs(reconstructed), bounds: bounds))
            }
            if !cells.isEmpty { result.append(cells) }
        }
        // Geometry may partition flow, but it must not drop, duplicate or reorder
        // any native non-whitespace codepoint. ActualText is applied only after
        // this check, to the source-position-bound ranges above.
        func content(_ value: String) -> [UInt32] {
            value.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(\.value)
        }
        guard content(originalCells.joined()) == content(text.string), applied.count == replacements.count else { throw OperationError(code: .fidelityRequiresReview) }
        guard !result.isEmpty, result.count <= 1000 else { throw OperationError(code: .fidelityRequiresReview) }
        let tables = result.filter { $0.count > 1 }
        if let first = tables.first {
            guard tables.count >= 2, first.count <= 8, tables.allSatisfy({ row in
                row.count == first.count && zip(row, first).allSatisfy { abs($0.bounds.minX - $1.bounds.minX) <= 3 }
            }) else { throw OperationError(code: .fidelityRequiresReview) }
        }
        return result
    }
    private static func ownership(_ page: PDFPage, actualText: [OOXMLPDFActualText], shows: [OOXMLPDFTextShow],
                                  values: [String], rectangles: [CGRect], safePoint: () throws -> Void) throws -> [Set<Int>] {
        if actualText.isEmpty { return [] }
        guard !shows.isEmpty, shows.count <= 1024, shows.allSatisfy({ $0.glyphBounds != nil }) else { throw OperationError(code: .fidelityRequiresReview) }
        for span in actualText {
            guard shows.indices.contains(span.showOrdinal), let own = shows[span.showOrdinal].glyphBounds, !own.isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
            // Use precisely the rectangle passed to PDFKit, without changing
            // its existing inset. Test every other SOURCE glyph envelope, not
            // the pre-replacement Unicode coverage or the paint order.
            for (ordinal, show) in shows.enumerated() where ordinal != span.showOrdinal {
                try safePoint()
                guard let bounds = show.glyphBounds, !bounds.contains(where: { $0.intersects(span.selectionBounds) }) else { throw OperationError(code: .fidelityRequiresReview) }
            }
        }
        // Native range claims corroborate the source model in the SAME
        // selection index domain as extraction. A native non-whitespace range
        // may belong to only one source show. Repeated ranges within a show,
        // ligatures and multi-unit replacements remain sets, not glyph counts.
        var claims: [Set<Int>] = [], owner: [Int: Int] = [:]
        for (ordinal, show) in shows.enumerated() {
            try safePoint()
            guard let bounds = show.glyphBounds else { throw OperationError(code: .fidelityRequiresReview) }
            var indices = Set<Int>()
            for rect in bounds {
                try safePoint()
                let interior = rect.insetBy(dx: min(0.1, rect.width * 0.05), dy: rect.height * 0.2)
                guard let selection = page.selection(for: interior), (1...64).contains(selection.numberOfTextRanges(on: page)) else { throw OperationError(code: .fidelityRequiresReview) }
                for index in 0..<selection.numberOfTextRanges(on: page) {
                    let range = selection.range(at: index, on: page)
                    guard valid(range, count: values.count) else { throw OperationError(code: .fidelityRequiresReview) }
                    indices.formUnion(range.location..<NSMaxRange(range))
                }
            }
            guard bounds.isEmpty || !indices.isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
            let envelope = bounds.reduce(CGRect.null) { $0.union($1) }
            for index in indices where !values[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let rect = rectangles[index]
                guard rect.intersects(envelope), rect.minX >= envelope.minX - 0.1, rect.maxX <= envelope.maxX + 0.1,
                      owner[index] == nil || owner[index] == ordinal else { throw OperationError(code: .fidelityRequiresReview) }
                owner[index] = ordinal
            }
            claims.append(indices)
        }
        for index in values.indices where !values[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard owner[index] != nil else { throw OperationError(code: .fidelityRequiresReview) }
        }
        return claims
    }
    private static func valid(_ range: NSRange, count: Int) -> Bool {
        range.location != NSNotFound && range.location >= 0 && range.length >= 0 && range.length <= count && range.location <= count - range.length
    }
    private static func attributed(_ page: PDFPage, _ range: NSRange) throws -> NSAttributedString {
        if range.length == 0 { return NSAttributedString(string: "") }
        guard let selection = page.selection(for: range), let text = selection.attributedString,
              text.string == selection.string else { throw OperationError(code: .fidelityRequiresReview) }
        return text
    }
    private static func runs(_ text: NSAttributedString) throws -> [OOXMLPDFRun] {
        let line = CTLineCreateWithAttributedString(text), nativeRuns = CTLineGetGlyphRuns(line) as! [CTRun]
        var directions: [Bool?] = Array(repeating: nil, count: text.length)
        for run in nativeRuns {
            let range = CTRunGetStringRange(run), rtl = CTRunGetStatus(run).contains(.rightToLeft)
            guard range.location >= 0, range.length > 0, range.location <= text.length - range.length else { throw OperationError(code: .fidelityRequiresReview) }
            for index in range.location..<(range.location + range.length) { directions[index] = rtl }
        }
        var result: [OOXMLPDFRun] = [], index = 0
        while index < text.length {
            var effective = NSRange()
            let attributes = text.attributes(at: index, effectiveRange: &effective)
            guard let font = attributes[.font] as? NSFont, let color = (attributes[.foregroundColor] as? NSColor ?? .black).usingColorSpace(.sRGB),
                  color.alphaComponent == 1, font.pointSize.isFinite, (1...144).contains(font.pointSize),
                  [color.redComponent, color.greenComponent, color.blueComponent].allSatisfy({ $0.isFinite && (0...1).contains($0) }),
                  let rtl = directions[index] else { throw OperationError(code: .fidelityRequiresReview) }
            var end = index + 1
            while end < NSMaxRange(effective) && directions[end] == rtl { end += 1 }
            let name = font.fontName
            guard name.utf8.count <= 128 else { throw OperationError(code: .resourceLimit) }
            let components = name.split(separator: "+", maxSplits: 1)
            let subset = components.count == 2 && components[0].utf8.count == 6 && components[0].utf8.allSatisfy { (65...90).contains($0) }
            let family = subset ? String(components[1]) : name
            let traits = font.fontDescriptor.symbolicTraits
            let rgb = [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
            let style = OOXMLPDFStyle(font: family, size: font.pointSize, bold: traits.contains(.bold), italic: traits.contains(.italic),
                color: rgb.map { String(format: "%02X", $0) }.joined(), rtl: rtl)
            result.append(OOXMLPDFRun(text: (text.string as NSString).substring(with: NSRange(location: index, length: end - index)), style: style))
            index = end
        }
        return result
    }
}
#endif
