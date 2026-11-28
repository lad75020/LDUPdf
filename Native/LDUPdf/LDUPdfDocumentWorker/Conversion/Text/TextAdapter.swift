import AppKit
import CoreGraphics
import CoreText
import CryptoKit
import Foundation
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

/// Synchronous, worker-owned conversion. Callers bind the source and selection
/// to their current revision and supply the worker cancellation/deadline check.
nonisolated enum TextAdapter {
    enum Failure: Error, Equatable {
        case invalidInput, unsupportedRTF, unsupportedStyle, unsupportedText
        case resourceLimit, layoutOverflow, invalidOutput, noText
        case ambiguousTable, staleTableReview, invalidSchema, invalidXML
    }

    enum InputFormat: Sendable, Equatable { case txt, rtf }

    struct Output: Sendable {
        let data: Data
        let sourceOrdinals: [Int]
        let reports: [DocumentLayout.Report]
        var requiresReview: Bool { reports.contains { $0.state != .observed } }
    }

    struct Cell: Sendable, Equatable {
        let text: String
        let bounds: CGRect
    }

    struct TableCandidate: Sendable, Equatable {
        let sourceOrdinal: Int
        let occurrence: Int
        let rows: [[Cell]]
    }

    struct TableReview: Sendable, Equatable {
        fileprivate let sourceDigest: Data
        let tables: [TableCandidate]
    }

    enum TableBasis: Sendable, Equatable { case ruledGrid, confirmedCandidate }

    struct TableArtifact: Sendable {
        let data: Data
        let sourceOrdinal: Int
        let occurrence: Int
        let rows: [[Cell]]
        let textBounds: CGRect
        let basis: TableBasis
        let neutralizedCells: Int
        let reports: [DocumentLayout.Report]
    }

    enum CSVResult: Sendable {
        case reviewRequired(TableReview)
        case tables([TableArtifact])
    }

    static let characterLimit = 20_000
    static let pdfByteLimit = 16 * 1024 * 1024

    static func toPDF(_ data: Data, format: InputFormat, checkCancellation: () throws -> Void = {}) throws -> Output {
        try checkCancellation()
        guard !data.isEmpty else { throw Failure.noText }
        guard data.count <= 256 * 1024 else { throw Failure.resourceLimit }
        let text: NSAttributedString
        switch format {
        case .txt:
            let bom = [UInt8(0xEF), 0xBB, 0xBF]
            let bytes = data.starts(with: bom) ? data.dropFirst(bom.count) : data[...]
            // Avoid accepting common non-text containers as literal text.
            guard !bytes.starts(with: "%PDF-".utf8), !bytes.starts(with: #"{\rtf"#.utf8),
                  let string = String(bytes: bytes, encoding: .utf8), supportsText(string) else {
                throw Failure.invalidInput
            }
            let font = try TextImport.font(TextImport.defaultFont, size: 12)
            text = NSAttributedString(string: string, attributes: [TextImport.fontKey: font])
        case .rtf:
            var reader = LocalRTF(data)
            text = try reader.read(check: checkCancellation)
        }
        let (pdf, fallback) = try TextImport.pdf(text, check: checkCancellation)
        let reports: [DocumentLayout.Report] = [
            .init(property: .geometry, state: .requiresReview, reason: "Text reflows on 612 × 792 point pages with 54-point margins."),
            .init(property: .text, state: .requiresReview, reason: "The PDF paints native glyphs. PDF readers may reconstruct line boundaries, whitespace, and reading order differently."),
            .init(property: .fonts, state: fallback ? .substituted : .observed,
                  reason: fallback ? "Core Text used local glyph fallback; its fonts can differ from the requested face." : "Core Text used the admitted local typefaces."),
            .init(property: .styles, state: .requiresReview,
                  reason: format == .rtf ? "The admitted RTF profile renders local font, size, bold and italic; paragraph defaults and tabs reflow." : "Plain text uses 12-point Helvetica and default paragraph layout.")
        ]
        try checkCancellation()
        return Output(data: pdf, sourceOrdinals: [], reports: reports)
    }

    static func pdfToTXT(_ data: Data, pageOrdinals: [Int], contentLimits: T035PDFSyntax.SelectedContentLimits = .init(),
                         checkCancellation: () throws -> Void = {}) throws -> Output {
        let extraction = try extract(data, pageOrdinals, contentLimits: contentLimits, check: checkCancellation)
        let bytes = Data(extraction.pages.map(\.nativeText).joined(separator: "\u{000C}").utf8)
        try checkCancellation()
        return Output(data: bytes, sourceOrdinals: pageOrdinals, reports: reports(extraction) + [
            .init(property: .text, state: .observed, reason: "UTF-8 retains the emitted text with one form feed between selected occurrences."),
            .init(property: .styles, state: .unsupported, reason: "Plain text carries no typography."),
            .init(property: .geometry, state: .unsupported, reason: "Plain text carries no PDF geometry.")
        ])
    }

    static func pdfToRTF(_ data: Data, pageOrdinals: [Int], contentLimits: T035PDFSyntax.SelectedContentLimits = .init(),
                         checkCancellation: () throws -> Void = {}) throws -> Output {
        let extraction = try extract(data, pageOrdinals, contentLimits: contentLimits, check: checkCancellation)
        let output = NSMutableAttributedString(string: "")
        let plain = NSFont.systemFont(ofSize: 12)
        var fallback = false
        var supportedRuns: [(NSRange, NSFont)] = []
        for (occurrence, page) in extraction.pages.enumerated() {
            try checkCancellation()
            if occurrence > 0 { output.append(NSAttributedString(string: "\n\n", attributes: [.font: plain])) }
            let styled = NSMutableAttributedString(string: page.nativeText, attributes: [.font: plain])
            let native = page.nativeText as NSString
            for block in page.blocks {
                try checkCancellation()
                let range = try blockRange(block)
                guard NSMaxRange(range) <= native.length,
                      native.substring(with: range).utf16.elementsEqual(block.text.utf16) else { throw Failure.unsupportedText }
                var offset = range.location
                for span in block.spans {
                    try checkCancellation()
                    let length = span.text.utf16.count
                    guard length > 0, length <= NSMaxRange(range) - offset,
                          native.substring(with: NSRange(location: offset, length: length)).utf16.elementsEqual(span.text.utf16)
                    else { throw Failure.unsupportedText }
                    let resolved = try exportFont(span)
                    fallback = fallback || resolved.substituted
                    styled.addAttribute(.font, value: resolved.font, range: NSRange(location: offset, length: length))
                    supportedRuns.append((NSRange(location: output.length + offset, length: length), resolved.font))
                    offset += length
                }
                guard offset == NSMaxRange(range) else { throw Failure.unsupportedText }
            }
            output.append(styled)
        }
        try checkCancellation()
        guard let bytes = output.rtf(from: NSRange(location: 0, length: output.length), documentAttributes: [:]),
              bytes.count <= pdfByteLimit else { throw Failure.invalidOutput }
        try checkCancellation()
        // Reopen only our own text-only serialization. Refuse native rewrites of
        // the admitted UTF-16 sequence (for example, newline normalization).
        let decoded = try NSAttributedString(data: bytes,
                                             options: [.documentType: NSAttributedString.DocumentType.rtf],
                                             documentAttributes: nil)
        guard decoded.string.utf16.elementsEqual(output.string.utf16) else { throw Failure.invalidOutput }
        for (range, expected) in supportedRuns {
            try checkCancellation()
            var position = range.location
            while position < NSMaxRange(range) {
                var actualRange = NSRange()
                guard let actual = decoded.attribute(.font, at: position, effectiveRange: &actualRange) as? NSFont,
                      NSMaxRange(actualRange) > position, actual.fontName == expected.fontName,
                      actual.pointSize == expected.pointSize,
                      actual.fontDescriptor.symbolicTraits.intersection([.bold, .italic]) ==
                          expected.fontDescriptor.symbolicTraits.intersection([.bold, .italic]) else {
                    throw Failure.invalidOutput
                }
                position = NSMaxRange(actualRange)
            }
        }
        try checkCancellation()
        return Output(data: bytes, sourceOrdinals: pageOrdinals, reports: reports(extraction) + [
            .init(property: .text, state: .observed, reason: "Native RTF round-trip retained exact UTF-16, with two line feeds between selected occurrences."),
            .init(property: .fonts, state: fallback ? .substituted : .observed,
                  reason: fallback ? "Unavailable PDF font faces use local Helvetica with matching supported traits and size." : "Observed PDF font faces resolve locally."),
            .init(property: .styles, state: .requiresReview, reason: "RTF reconstructs native font, size, bold and italic; boundaries and other paint attributes can differ."),
            .init(property: .geometry, state: .unsupported, reason: "RTF reflows text and omits PDF coordinates.")
        ])
    }

    static func pdfToCSV(_ data: Data, pageOrdinals: [Int], confirmed: TableReview? = nil,
                         contentLimits: T035PDFSyntax.SelectedContentLimits = .init(),
                         checkCancellation check: () throws -> Void = {}) throws -> CSVResult {
        let extraction = try extract(data, pageOrdinals, ordered: false, check: check)
        if confirmed == nil, let document = pdfDocument(data) {
            let proof = try T035PDFSyntax.SelectedContentReader.withReader(
                data, expectedPageCount: document.numberOfPages, limits: contentLimits, check: check
            ) { reader -> CSVResult? in
                guard let reader else { return nil }
                if try reader.reserveNativeRawContent(pageOrdinals: pageOrdinals, matchesNativeLength: { ordinal, length in
                    guard let dictionary = document.page(at: ordinal + 1)?.dictionary else { return false }
                    var stream: CGPDFStreamRef?
                    var nativeLength = 0
                    guard CGPDFDictionaryGetStream(dictionary, "Contents", &stream), let stream,
                          let transport = CGPDFStreamGetDictionary(stream) else { return false }
                    return CGPDFDictionaryGetInteger(transport, "Length", &nativeLength) && nativeLength == length
                }), let tables = try provedTables(data, extraction: extraction, check: check) {
                    return .tables(try tables.map { try csv($0, basis: .ruledGrid, reports: reports(extraction), check: check) })
                }
                var artifacts: [TableArtifact] = []
                for (occurrence, page) in extraction.pages.enumerated() {
                    guard let rows = try ruledRows(page, in: document, content: {
                        try reader.content(pageOrdinal: page.sourceOrdinal)
                    }, check: check) else { return nil }
                    let table = TableCandidate(sourceOrdinal: page.sourceOrdinal, occurrence: occurrence,
                                               rows: rows.map { $0.map { Cell(text: $0.text, bounds: $0.bounds) } })
                    let report = geometricOrderReport
                    artifacts.append(try csv(table, basis: .ruledGrid,
                                             reports: (extraction.reports + page.reports).filter { !describesNativeSequence($0) } + [report],
                                             check: check))
                }
                return .tables(artifacts)
            }
            if let proof { return proof }
        }
        let tables = try extraction.pages.enumerated().map { occurrence, page in
            try check()
            guard page.tableCandidates.count == 1, let candidate = page.tableCandidates.first,
                  candidate.rows.count >= 2, let columns = candidate.rows.first?.count, columns >= 2,
                  candidate.rows.allSatisfy({ $0.count == columns }),
                  candidate.rows.reduce(0, { $0 + $1.count }) == page.blocks.count else { throw Failure.ambiguousTable }
            for row in candidate.rows {
                guard zip(row, row.dropFirst()).allSatisfy({ $0.0.bounds.maxX <= $0.1.bounds.minX }) else {
                    throw Failure.ambiguousTable
                }
            }
            guard zip(candidate.rows, candidate.rows.dropFirst()).allSatisfy({ upper, lower in
                guard let top = upper.map(\.bounds.minY).min(), let bottom = lower.map(\.bounds.maxY).max() else { return false }
                return top >= bottom
            }) else { throw Failure.ambiguousTable }
            return TableCandidate(sourceOrdinal: page.sourceOrdinal, occurrence: occurrence,
                                  rows: candidate.rows.map { $0.map { Cell(text: $0.text, bounds: $0.bounds) } })
        }
        try check()
        let review = TableReview(sourceDigest: Data(SHA256.hash(data: data)), tables: tables)
        try check()
        guard let confirmed else { return .reviewRequired(review) }
        guard confirmed == review else { throw Failure.staleTableReview }
        return .tables(try tables.map { try csv($0, basis: .confirmedCandidate, reports: reports(extraction), check: check) })
    }

    static func pdfToXML(_ data: Data, pageOrdinals: [Int], schema: Data,
                         contentLimits: T035PDFSyntax.SelectedContentLimits = .init(),
                         checkCancellation check: () throws -> Void = {}) throws -> Output {
        try check()
        try TextXML.requireShippedSchema(schema)
        let extraction = try extract(data, pageOrdinals, contentLimits: contentLimits, check: check)
        let bytes = try TextXML.encode(extraction, check: check)
        try validateXML(bytes, schema: schema, checkCancellation: check)
        return Output(data: bytes, sourceOrdinals: pageOrdinals, reports: reports(extraction) + [
            .init(property: .geometry, state: .requiresReview,
                  reason: "Quads are axis-aligned envelopes of native boxes. Each T055 text block yields one line fragment."),
            .init(property: .text, state: .observed, reason: "Page nativeText retains the emitted sequence; line fragments retain observed block spans.")
        ])
    }

    static func validateXML(_ data: Data, schema: Data, checkCancellation: () throws -> Void = {}) throws {
        try TextXML.validate(data, schema: schema, check: checkCancellation)
    }

    static func supportsText(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            let value = $0.value
            return value == 9 || value == 10 || value == 13 ||
                (value >= 32 && !(0x7F...0x9F).contains(value) &&
                 value != 0xFFFD && !(0xFDD0...0xFDEF).contains(value) && (value & 0xFFFF) < 0xFFFE)
        }
    }

    static func blockRange(_ block: DocumentLayout.Block) throws -> NSRange {
        guard let start = block.glyphs.first?.sourceIndex, let end = block.glyphs.last?.sourceIndex,
              end >= start, end - start + 1 == block.text.utf16.count else { throw Failure.unsupportedText }
        return NSRange(location: start, length: end - start + 1)
    }

    private static func extract(_ data: Data, _ ordinals: [Int], ordered: Bool = true,
                                contentLimits: T035PDFSyntax.SelectedContentLimits = .init(),
                                check: () throws -> Void) throws -> DocumentLayout.Extraction {
        let result = try ordered
            ? readingOrderExtraction(data, pageOrdinals: ordinals, contentLimits: contentLimits, checkCancellation: check)
            : DocumentLayout.extract(data, pageOrdinals: ordinals, requireOrderedBlocks: false, checkCancellation: check)
        guard result.pages.contains(where: { !$0.blocks.isEmpty }) else { throw Failure.noText }
        try check()
        guard result.pages.allSatisfy({ supportsText($0.nativeText) }) else { throw Failure.unsupportedText }
        return result
    }

    static func readingOrderExtraction(_ data: Data, pageOrdinals: [Int], limits: DocumentLayout.Limits = .init(),
                                       contentLimits: T035PDFSyntax.SelectedContentLimits = .init(),
                                       admittedContent: ((Int) -> Data?)? = nil,
                                       checkCancellation check: () throws -> Void = {}) throws -> DocumentLayout.Extraction {
        var interrupted = false
        do {
            return try DocumentLayout.extract(data, pageOrdinals: pageOrdinals, limits: limits) {
                do { try check() } catch { interrupted = true; throw error }
            }
        } catch DocumentLayout.Failure.ambiguousGeometry where !interrupted {
            let native = try DocumentLayout.extract(data, pageOrdinals: pageOrdinals, limits: limits,
                                                    requireOrderedBlocks: false, checkCancellation: check)
            guard let document = pdfDocument(data) else { throw DocumentLayout.Failure.ambiguousGeometry }
            func repair(content: (Int) throws -> Data?) throws -> DocumentLayout.Extraction {
                var repaired = false
                let pages = try native.pages.map { page in
                    try check()
                    guard !hasOrderedBlocks(page.blocks) else { return page }
                    guard let rows = try ruledRows(page, in: document, content: { try content(page.sourceOrdinal) },
                                                   check: check) else { throw DocumentLayout.Failure.ambiguousGeometry }
                    repaired = true
                    return try reorderedPage(page, rows: rows, check: check)
                }
                guard repaired else { throw DocumentLayout.Failure.ambiguousGeometry }
                return .init(pages: pages, reports: native.reports)
            }
            if let admittedContent { return try repair(content: admittedContent) }
            return try T035PDFSyntax.SelectedContentReader.withReader(
                data, expectedPageCount: document.numberOfPages, limits: contentLimits, check: check
            ) { reader in
                try repair { try reader?.content(pageOrdinal: $0) }
            }
        }
    }

    private static var geometricOrderReport: DocumentLayout.Report {
        .init(property: .readingOrder, state: .requiresReview,
              reason: "Ruled cells use geometric row order (top to bottom, left to right); native separators are replaced.")
    }

    private static func describesNativeSequence(_ report: DocumentLayout.Report) -> Bool {
        report.property == .text || report.property == .readingOrder
    }

    private static func hasOrderedBlocks(_ blocks: [DocumentLayout.Block]) -> Bool {
        zip(blocks, blocks.dropFirst()).allSatisfy { previous, next in
            let first = previous.bounds, second = next.bounds
            let overlap = min(first.maxY, second.maxY) - max(first.minY, second.minY)
            let sameRow = overlap >= min(first.height, second.height) * 0.5
            return sameRow ? second.minX >= first.maxX : second.maxY <= first.minY + 0.5
        }
    }

    private static func reorderedPage(_ page: DocumentLayout.Page, rows: [[DocumentLayout.Block]],
                                      check: () throws -> Void) throws -> DocumentLayout.Page {
        var text = "", offset = 0
        var blocks: [DocumentLayout.Block] = []
        for (rowIndex, row) in rows.enumerated() {
            if rowIndex > 0 { text += "\n"; offset += 1 }
            for (columnIndex, block) in row.enumerated() {
                try check()
                if columnIndex > 0 { text += "\t"; offset += 1 }
                let range = try blockRange(block)
                let glyphs = block.glyphs.map {
                    DocumentLayout.Glyph(sourceIndex: offset + ($0.sourceIndex - range.location), text: $0.text, bounds: $0.bounds)
                }
                blocks.append(.init(text: block.text, bounds: block.bounds, glyphs: glyphs, spans: block.spans))
                text += block.text
                offset += range.length
            }
        }
        return .init(sourceOrdinal: page.sourceOrdinal, mediaBox: page.mediaBox, cropBox: page.cropBox,
                     nativeText: text, blocks: blocks, tableCandidates: [],
                     reports: page.reports.filter { !describesNativeSequence($0) } + [geometricOrderReport])
    }

    private struct Rule {
        let axis: CGFloat
        let lower: CGFloat
        let upper: CGFloat
    }

    private struct RuledPaint {
        var horizontal: [Rule] = []
        var vertical: [Rule] = []
        var shows: [(origin: CGPoint, text: String)] = []
        var image: CGRect?
    }

    private static func pdfDocument(_ data: Data) -> CGPDFDocument? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGPDFDocument(provider)
    }

    private static func ruledRows(_ page: DocumentLayout.Page, in document: CGPDFDocument,
                                  content: () throws -> Data?, check: () throws -> Void) throws -> [[DocumentLayout.Block]]? {
        try check()
        guard let source = document.page(at: page.sourceOrdinal + 1), let dictionary = source.dictionary,
              let bytes = try content(),
              let tokens = try? T033ContentObserver.tokens(bytes) else { return nil }
        var resources: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
              let paint = try ruledPaint(tokens, resources: resources, check: check) else { return nil }
        let horizontal = paint.horizontal.sorted { $0.axis > $1.axis }
        let vertical = paint.vertical.sorted { $0.axis < $1.axis }
        guard (3...17).contains(horizontal.count), (3...17).contains(vertical.count),
              let top = horizontal.first, let bottom = horizontal.last,
              let left = vertical.first, let right = vertical.last,
              zip(horizontal, horizontal.dropFirst()).allSatisfy({ $0.0.axis > $0.1.axis }),
              zip(vertical, vertical.dropFirst()).allSatisfy({ $0.0.axis < $0.1.axis }),
              horizontal.allSatisfy({ $0.lower == left.axis && $0.upper == right.axis }),
              vertical.allSatisfy({ $0.lower == bottom.axis && $0.upper == top.axis }) else { return nil }
        let grid = CGRect(x: left.axis, y: bottom.axis, width: right.axis - left.axis, height: top.axis - bottom.axis)
        guard page.cropBox.contains(grid), paint.image.map({ page.cropBox.contains($0) && !$0.intersects(grid) }) ?? true else { return nil }
        let columns = vertical.count - 1, count = columns * (horizontal.count - 1)
        guard page.blocks.count == count, paint.shows.count == count else { return nil }

        func cell(minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat) -> Int? {
            guard let column = (0..<columns).first(where: { vertical[$0].axis < minX && maxX < vertical[$0 + 1].axis }),
                  let row = (0..<(horizontal.count - 1)).first(where: { horizontal[$0 + 1].axis < minY && maxY < horizontal[$0].axis }) else { return nil }
            return row * columns + column
        }

        var shows: [Int: String] = [:]
        for show in paint.shows {
            guard let position = cell(minX: show.origin.x, maxX: show.origin.x, minY: show.origin.y, maxY: show.origin.y),
                  shows.updateValue(show.text, forKey: position) == nil else { return nil }
        }
        var blocks: [Int: DocumentLayout.Block] = [:]
        for block in page.blocks {
            try check()
            guard let position = cell(minX: block.bounds.minX, maxX: block.bounds.maxX,
                                      minY: block.bounds.minY, maxY: block.bounds.maxY),
                  let shown = shows[position], shown.utf16.elementsEqual(block.text.utf16),
                  blocks.updateValue(block, forKey: position) == nil else { return nil }
        }
        return stride(from: 0, to: count, by: columns).map { start in
            (start..<(start + columns)).compactMap { blocks[$0] }
        }
    }

    private static func ruledPaint(_ tokens: [T033ContentObserver.Token], resources: CGPDFDictionaryRef,
                                   check: () throws -> Void) throws -> RuledPaint? {
        var paint = RuledPaint(), index = 0
        while index < tokens.count {
            try check()
            let remaining = tokens.count - index
            if remaining >= 14, tokens[index] == .op("BT"),
               case let .name(font) = tokens[index + 1], case let .number(size) = tokens[index + 2], size > 0,
               tokens[index + 3] == .op("Tf"), tokens[index + 4] == .number(1), tokens[index + 5] == .number(0),
               tokens[index + 6] == .number(0), tokens[index + 7] == .number(1),
               case let .number(x) = tokens[index + 8], case let .number(y) = tokens[index + 9],
               tokens[index + 10] == .op("Tm"), case let .bytes(bytes) = tokens[index + 11],
               tokens[index + 12] == .op("Tj"), tokens[index + 13] == .op("ET"),
               let text = ruledText(bytes, font: font, resources: resources), paint.shows.count < 256 {
                paint.shows.append((CGPoint(x: x, y: y), text))
                index += 14
            } else if remaining >= 7, case let .number(startX) = tokens[index], case let .number(startY) = tokens[index + 1],
                      tokens[index + 2] == .op("m"), case let .number(endX) = tokens[index + 3],
                      case let .number(endY) = tokens[index + 4], tokens[index + 5] == .op("l"), tokens[index + 6] == .op("S") {
                if startY == endY, startX != endX, paint.horizontal.count < 17 {
                    paint.horizontal.append(.init(axis: startY, lower: min(startX, endX), upper: max(startX, endX)))
                } else if startX == endX, startY != endY, paint.vertical.count < 17 {
                    paint.vertical.append(.init(axis: startX, lower: min(startY, endY), upper: max(startY, endY)))
                } else { return nil }
                index += 7
            } else if remaining >= 11, tokens[index] == .op("q"), paint.image == nil,
                      case let .number(width) = tokens[index + 1], width > 0, tokens[index + 2] == .number(0),
                      tokens[index + 3] == .number(0), case let .number(height) = tokens[index + 4], height > 0,
                      case let .number(x) = tokens[index + 5], case let .number(y) = tokens[index + 6],
                      tokens[index + 7] == .op("cm"), case let .name(name) = tokens[index + 8],
                      tokens[index + 9] == .op("Do"), tokens[index + 10] == .op("Q"),
                      isRuledPageImage(name, resources: resources) {
                paint.image = CGRect(x: x, y: y, width: width, height: height)
                index += 11
            } else { return nil }
        }
        return paint
    }

    private static func ruledText(_ bytes: Data, font: String, resources: CGPDFDictionaryRef) -> String? {
        var fonts: CGPDFDictionaryRef?, dictionary: CGPDFDictionaryRef?
        guard !bytes.isEmpty, CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts,
              CGPDFDictionaryGetDictionary(fonts, font, &dictionary), let dictionary,
              pdfName(dictionary, "Type") == "Font", pdfName(dictionary, "Subtype") == "Type1",
              pdfName(dictionary, "BaseFont") == "Helvetica" else { return nil }
        let text: String?
        switch CGPDFDictionaryGetCount(dictionary) {
        case 3 where bytes.allSatisfy({ (32...126).contains($0) }):
            text = String(data: bytes, encoding: .ascii)
        case 4 where pdfName(dictionary, "Encoding") == "WinAnsiEncoding":
            text = String(data: bytes, encoding: .windowsCP1252)
        default: return nil
        }
        guard let text, supportsText(text), !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return text
    }

    private static func isRuledPageImage(_ name: String, resources: CGPDFDictionaryRef) -> Bool {
        var xObjects: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
        guard CGPDFDictionaryGetDictionary(resources, "XObject", &xObjects), let xObjects,
              CGPDFDictionaryGetStream(xObjects, name, &stream), let stream,
              let dictionary = CGPDFStreamGetDictionary(stream) else { return false }
        return pdfName(dictionary, "Subtype") == "Image"
    }

    private static func pdfName(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
        var name: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(dictionary, key, &name), let name else { return nil }
        return String(cString: name)
    }

    private static func reports(_ extraction: DocumentLayout.Extraction) -> [DocumentLayout.Report] {
        var reports = extraction.reports
        for report in extraction.pages.flatMap(\.reports) where !reports.contains(report) { reports.append(report) }
        return reports
    }

    private static func exportFont(_ span: DocumentLayout.Span) throws -> (font: NSFont, substituted: Bool) {
        func matches(_ font: NSFont) -> Bool {
            let traits = font.fontDescriptor.symbolicTraits
            return font.pointSize == span.fontSize && traits.contains(.bold) == span.bold && traits.contains(.italic) == span.italic
        }
        if let font = NSFont(name: span.fontName, size: span.fontSize), font.fontName == span.fontName, matches(font) { return (font, false) }
        let fallback = try TextImport.font(TextImport.defaultFont, size: span.fontSize, bold: span.bold, italic: span.italic)
        guard let font = NSFont(name: CTFontCopyPostScriptName(fallback) as String, size: span.fontSize),
              matches(font) else { throw Failure.unsupportedStyle }
        return (font, true)
    }

    private static func provedTables(_ data: Data, extraction: DocumentLayout.Extraction,
                                     check: () throws -> Void) throws -> [TableCandidate]? {
        // Proof failures may route to review. A thrown checkpoint always exits.
        var interrupted: (any Error)?
        let pages: [[WordPDFSource.Item]]
        do {
            pages = try WordPDFSource.inspect(data, extraction: extraction) {
                do { try check() } catch {
                    interrupted = error
                    throw error
                }
            }
        } catch {
            if let interrupted { throw interrupted }
            if error is WordAdapter.Failure { return nil }
            throw error
        }
        var tables: [TableCandidate] = []
        for (occurrence, items) in pages.enumerated() {
            try check()
            guard items.count == 1, case .table(_, let rows) = items[0] else { return nil }
            tables.append(TableCandidate(sourceOrdinal: extraction.pages[occurrence].sourceOrdinal, occurrence: occurrence,
                                         rows: rows.map { $0.map { Cell(text: $0.text, bounds: $0.bounds) } }))
        }
        return tables
    }

    private static func csv(_ table: TableCandidate, basis: TableBasis, reports: [DocumentLayout.Report],
                            check: () throws -> Void) throws -> TableArtifact {
        var bytes = Data(), count = 0, bounds = CGRect.null
        for row in table.rows {
            var fields: [String] = []
            for cell in row {
                try check()
                bounds = bounds.union(cell.bounds)
                var value = cell.text
                if startsLikeFormula(value) {
                    value = "'" + value
                    count += 1
                }
                if value.utf8.contains(where: { $0 == 34 || $0 == 44 || $0 == 10 || $0 == 13 }) {
                    value = "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                }
                fields.append(value)
            }
            bytes.append(contentsOf: fields.joined(separator: ",").utf8)
            bytes.append(contentsOf: [13, 10])
        }
        try check()
        return TableArtifact(data: bytes, sourceOrdinal: table.sourceOrdinal, occurrence: table.occurrence,
                             rows: table.rows, textBounds: bounds, basis: basis, neutralizedCells: count, reports: reports + [
                                .init(property: .tables, state: .requiresReview, reason: basis == .ruledGrid
                                      ? "One ruled editable-text grid per occurrence; cell bounds describe source text geometry."
                                      : "User-confirmed native text candidate; cell geometry and original strings are retained as provenance."),
                                .init(property: .text, state: count == 0 ? .observed : .requiresReview,
                                      reason: "Formula-like prefixes are guarded by a leading apostrophe. Changed cells: \(count).")
                             ])
    }

    private static func startsLikeFormula(_ value: String) -> Bool {
        let prefixes: Set<UInt32> = [61, 43, 45, 64, 0xFF1D, 0xFF0B, 0xFF0D, 0xFF20]
        for scalar in value.unicodeScalars {
            if prefixes.contains(scalar.value) || scalar.value == 9 || scalar.value == 10 || scalar.value == 13 { return true }
            if !scalar.properties.isWhitespace && scalar.properties.generalCategory != .format { return false }
        }
        return false
    }
}
