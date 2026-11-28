import AppKit
import CoreGraphics
import CoreText
import Foundation

nonisolated enum TextImport {
    static let fontKey = NSAttributedString.Key(kCTFontAttributeName as String)
    static let defaultFont = "Helvetica"

    static func font(_ name: String, size: CGFloat, bold: Bool = false, italic: Bool = false) throws -> CTFont {
        var base = CTFontCreateWithName(name as CFString, size, nil)
        if CTFontCopyPostScriptName(base) as String != name, CTFontCopyFamilyName(base) as String != name {
            let attributes = [kCTFontFamilyNameAttribute as String: name] as CFDictionary
            base = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes), size, nil)
            guard CTFontCopyFamilyName(base) as String == name else { throw TextAdapter.Failure.unsupportedStyle }
        }
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard !traits.isEmpty else { return base }
        guard let styled = CTFontCreateCopyWithSymbolicTraits(base, size, nil, traits, traits),
              CTFontGetSymbolicTraits(styled).isSuperset(of: traits) else { throw TextAdapter.Failure.unsupportedStyle }
        return styled
    }

    static func pdf(_ text: NSAttributedString, check: () throws -> Void) throws -> (Data, Bool) {
        try check()
        guard text.length <= TextAdapter.characterLimit else { throw TextAdapter.Failure.resourceLimit }
        let string = text.string as NSString
        guard text.string.unicodeScalars.contains(where: { !CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            throw TextAdapter.Failure.noText
        }
        let storage = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let body = page.insetBy(dx: 54, dy: 54)
        guard let consumer = CGDataConsumer(data: storage), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw TextAdapter.Failure.invalidOutput
        }
        var closed = false
        defer { if !closed { context.closePDF() } }
        let path = CGPath(rect: body, transform: nil)
        let setter = CTFramesetterCreateWithAttributedString(text)
        var offset = 0, pages = 0, glyphs = 0, fallback = false
        while offset < text.length {
            try check()
            guard pages < 100, storage.length <= TextAdapter.pdfByteLimit else { throw TextAdapter.Failure.resourceLimit }
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: offset, length: 0), path, nil)
            let visible = CTFrameGetVisibleStringRange(frame)
            let lines = CTFrameGetLines(frame) as! [CTLine]
            guard visible.location == offset, visible.length > 0, visible.length <= text.length - offset,
                  !lines.isEmpty else { throw TextAdapter.Failure.layoutOverflow }
            var origins = [CGPoint](repeating: .zero, count: lines.count)
            CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
            context.beginPDFPage(nil)
            do {
                context.textMatrix = .identity
                for (line, origin) in zip(lines, origins) {
                    try check()
                    let position = CGPoint(x: body.minX + origin.x, y: body.minY + origin.y)
                    let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).offsetBy(dx: position.x, dy: position.y)
                    let width = CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)
                    // Core Text fits advances to the body. Italic glyphs may overhang
                    // those advances; check that their ink still fits on the actual page.
                    guard width.isFinite, width <= Double(body.width) + 0.01,
                          ink.isEmpty || page.contains(ink) else {
                        throw TextAdapter.Failure.layoutOverflow
                    }
                    if try usesFallback(line, text: text, string: string, glyphs: &glyphs, check: check) { fallback = true }
                    context.textPosition = position
                    CTLineDraw(line, context)
                }
            } catch {
                context.endPDFPage()
                throw error
            }
            context.endPDFPage()
            offset += visible.length
            pages += 1
        }
        context.closePDF()
        closed = true
        try check()
        guard storage.length <= TextAdapter.pdfByteLimit else { throw TextAdapter.Failure.resourceLimit }
        let bytes = Data(referencing: storage)
        guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider),
              pdf.numberOfPages == pages else { throw TextAdapter.Failure.invalidOutput }
        try check()
        return (bytes, fallback)
    }

    private static func usesFallback(_ line: CTLine, text: NSAttributedString, string: NSString,
                                     glyphs usedGlyphs: inout Int, check: () throws -> Void) throws -> Bool {
        var fallback = false
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            try check()
            let range = CTRunGetStringRange(run)
            guard let value = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName],
                  range.location >= 0, range.location < text.length,
                  let requested = text.attribute(fontKey, at: range.location, effectiveRange: nil) else {
                throw TextAdapter.Failure.unsupportedText
            }
            let actual = value as! CTFont
            let name = CTFontCopyPostScriptName(actual) as String
            guard !name.lowercased().contains("lastresort"), !CTFontGetSymbolicTraits(actual).contains(.traitColorGlyphs) else {
                throw TextAdapter.Failure.unsupportedText
            }
            let requestedName = CTFontCopyPostScriptName(requested as! CTFont) as String
            fallback = fallback || requestedName != name
            let count = CTRunGetGlyphCount(run)
            guard count >= 0, count <= TextAdapter.characterLimit * 8 - usedGlyphs else { throw TextAdapter.Failure.resourceLimit }
            usedGlyphs += count
            if count == 0 { continue }
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            for (glyph, index) in zip(glyphs, indices) {
                guard (0..<string.length).contains(index) else { throw TextAdapter.Failure.unsupportedText }
                let separator = UnicodeScalar(string.character(at: index)).map(CharacterSet.whitespacesAndNewlines.contains) ?? false
                if !separator {
                    guard glyph != 0, let path = CTFontCreatePathForGlyph(actual, glyph, nil), !path.isEmpty else {
                        throw TextAdapter.Failure.unsupportedText
                    }
                }
            }
        }
        return fallback
    }
}

/// Closed RTF 1 reader. Control words are interpreted here, never passed to an
/// importer capable of resolving destinations, attachments, or external data.
nonisolated struct LocalRTF {
    private struct Style: Hashable {
        var font = 0
        var halfPoints = 24
        var bold = false
        var italic = false
    }

    private struct State {
        var style: Style
        var fallbackCount = 1
    }

    private struct Word {
        let name: String
        let number: Int?
    }

    private let bytes: [UInt8]
    private var position = 0
    private var fonts: [Int: String] = [:]
    private var defaultFont = 0
    private var total = 0
    private var units: [UInt16] = []
    private var pendingStyle: Style?
    private var resolvedFonts: [Style: CTFont] = [:]
    private var runCount = 0
    private let output = NSMutableAttributedString(string: "")

    init(_ bytes: Data) { self.bytes = Array(bytes) }

    mutating func read(check: () throws -> Void) throws -> NSAttributedString {
        guard take(123), take(92) else { throw TextAdapter.Failure.invalidInput }
        let version = try word()
        guard version.name == "rtf", version.number == 1 else { throw TextAdapter.Failure.invalidInput }
        skipLineBreaks()
        guard take(92) else { throw TextAdapter.Failure.invalidInput }
        let charset = try word()
        guard charset.name == "ansi", charset.number == nil else { throw TextAdapter.Failure.unsupportedRTF }
        var headers = Set<String>()
        while true {
            try check()
            skipLineBreaks()
            let start = position
            if take(92), let next = current, Self.letter(next) {
                let header = try word()
                if header.name == "ansicpg" || header.name == "deff" {
                    guard headers.insert(header.name).inserted else { throw TextAdapter.Failure.invalidInput }
                    switch (header.name, header.number) {
                    case ("ansicpg", .some(1252)): break
                    case ("deff", let index?) where (0...255).contains(index): defaultFont = index
                    default: throw TextAdapter.Failure.unsupportedRTF
                    }
                    continue
                }
            }
            position = start
            if take(123), take(92), let next = current, Self.letter(next) {
                let destination = try word()
                if destination.name == "fonttbl", destination.number == nil, fonts.isEmpty {
                    try fontTable(check: check)
                    continue
                }
            }
            position = start
            break
        }
        if fonts.isEmpty { fonts[0] = TextImport.defaultFont }
        guard fonts[defaultFont] != nil else { throw TextAdapter.Failure.unsupportedStyle }
        try body(State(style: Style(font: defaultFont)), depth: 1, check: check)
        try flush()
        while let byte = current, [9, 10, 13, 32].contains(byte) { position += 1 }
        guard position == bytes.count else { throw TextAdapter.Failure.invalidInput }
        try check()
        return output
    }

    private mutating func fontTable(check: () throws -> Void) throws {
        while true {
            try check()
            while take(32) { }
            skipLineBreaks()
            if take(125) {
                guard !fonts.isEmpty else { throw TextAdapter.Failure.invalidInput }
                return
            }
            guard fonts.count < 64, take(123), take(92) else { throw TextAdapter.Failure.unsupportedRTF }
            let id = try word()
            guard id.name == "f", let index = id.number, (0...255).contains(index), fonts[index] == nil else {
                throw TextAdapter.Failure.invalidInput
            }
            var familySeen = false, charsetSeen = false
            while take(92) {
                let control = try word()
                switch (control.name, control.number) {
                case ("fnil", nil), ("froman", nil), ("fswiss", nil), ("fmodern", nil),
                     ("fscript", nil), ("fdecor", nil), ("ftech", nil), ("fbidi", nil):
                    guard !familySeen else { throw TextAdapter.Failure.invalidInput }
                    familySeen = true
                case ("fcharset", .some(0)):
                    guard !charsetSeen else { throw TextAdapter.Failure.invalidInput }
                    charsetSeen = true
                default: throw TextAdapter.Failure.unsupportedRTF
                }
            }
            let start = position
            while let byte = current, Self.letter(byte) || Self.digit(byte) || [32, 45, 46, 95].contains(byte) {
                position += 1
                guard position - start <= 128 else { throw TextAdapter.Failure.resourceLimit }
            }
            let name = String(decoding: bytes[start..<position], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, take(59), take(125) else { throw TextAdapter.Failure.unsupportedRTF }
            fonts[index] = name
        }
    }

    private mutating func body(_ initial: State, depth: Int, check: () throws -> Void) throws {
        guard depth <= 32 else { throw TextAdapter.Failure.resourceLimit }
        var state = initial
        while let byte = current {
            try check()
            position += 1
            switch byte {
            case 123: try body(state, depth: depth + 1, check: check)
            case 125: return
            case 10, 13: continue
            case 92:
                if let next = current, Self.letter(next) {
                    let control = try word()
                    try apply(control, state: &state)
                } else {
                    let unit = try escaped()
                    try append(unit, as: state.style)
                }
            case 32...126: try append(UInt16(byte), as: state.style)
            default: throw TextAdapter.Failure.unsupportedRTF
            }
        }
        throw TextAdapter.Failure.invalidInput
    }

    private mutating func apply(_ control: Word, state: inout State) throws {
        switch (control.name, control.number) {
        case ("b", nil), ("b", .some(1)): state.style.bold = true
        case ("b", .some(0)): state.style.bold = false
        case ("i", nil), ("i", .some(1)): state.style.italic = true
        case ("i", .some(0)): state.style.italic = false
        case ("fs", let value?) where (2...288).contains(value): state.style.halfPoints = value
        case ("f", let value?) where fonts[value] != nil: state.style.font = value
        case ("plain", nil): state.style = Style(font: defaultFont)
        case ("pard", nil): break // No nondefault paragraph state is admitted.
        case ("par", nil), ("line", nil): try append(10, as: state.style)
        case ("tab", nil): try append(9, as: state.style)
        case ("uc", let value?) where (0...1).contains(value): state.fallbackCount = value
        case ("u", let value?) where (Int(Int16.min)...Int(Int16.max)).contains(value):
            if state.fallbackCount == 1 { try skipFallback() }
            try append(UInt16(bitPattern: Int16(value)), as: state.style)
        default: throw TextAdapter.Failure.unsupportedRTF
        }
    }

    private mutating func skipFallback() throws {
        guard let byte = current else { throw TextAdapter.Failure.invalidInput }
        position += 1
        if byte == 92 {
            _ = try escaped(fallback: true)
        } else if !(32...126).contains(byte) || byte == 123 || byte == 125 {
            throw TextAdapter.Failure.unsupportedRTF
        }
    }

    private mutating func escaped(fallback: Bool = false) throws -> UInt16 {
        guard let byte = current else { throw TextAdapter.Failure.invalidInput }
        position += 1
        switch byte {
        case 92, 123, 125: return UInt16(byte)
        case 126 where !fallback: return 0xA0
        case 95 where !fallback: return 0x2011
        case 39:
            guard position + 2 <= bytes.count,
                  let value = UInt8(String(decoding: bytes[position..<(position + 2)], as: UTF8.self), radix: 16),
                  bytes[position..<(position + 2)].allSatisfy(Self.hex) else { throw TextAdapter.Failure.invalidInput }
            position += 2
            if fallback { return 0 }
            if (0x80...0x9F).contains(value) {
                let cp1252: [UInt16] = [
                    0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
                    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0x017D, 0,
                    0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
                    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178
                ]
                return cp1252[Int(value) - 0x80]
            }
            return UInt16(value)
        default: throw TextAdapter.Failure.unsupportedRTF
        }
    }

    private mutating func append(_ unit: UInt16, as style: Style) throws {
        guard total < TextAdapter.characterLimit else { throw TextAdapter.Failure.resourceLimit }
        if pendingStyle != style {
            try flush()
            pendingStyle = style
        }
        units.append(unit)
        total += 1
    }

    private mutating func flush() throws {
        guard let style = pendingStyle, !units.isEmpty else { return }
        let text = String(decoding: units, as: UTF16.self)
        guard text.utf16.elementsEqual(units), TextAdapter.supportsText(text) else { throw TextAdapter.Failure.unsupportedText }
        guard let name = fonts[style.font] else { throw TextAdapter.Failure.unsupportedStyle }
        guard runCount < 2_048 else { throw TextAdapter.Failure.resourceLimit }
        runCount += 1
        let font: CTFont
        if let resolved = resolvedFonts[style] {
            font = resolved
        } else {
            font = try TextImport.font(name, size: CGFloat(style.halfPoints) / 2, bold: style.bold, italic: style.italic)
            resolvedFonts[style] = font
        }
        output.append(NSAttributedString(string: text, attributes: [TextImport.fontKey: font]))
        units.removeAll(keepingCapacity: true)
    }

    private var current: UInt8? { position < bytes.count ? bytes[position] : nil }

    private mutating func take(_ byte: UInt8) -> Bool {
        guard current == byte else { return false }
        position += 1
        return true
    }

    private mutating func skipLineBreaks() {
        while let byte = current, byte == 10 || byte == 13 { position += 1 }
    }

    private mutating func word() throws -> Word {
        let start = position
        while let byte = current, Self.letter(byte) {
            position += 1
            guard position - start <= 32 else { throw TextAdapter.Failure.invalidInput }
        }
        guard position > start else { throw TextAdapter.Failure.invalidInput }
        let name = String(decoding: bytes[start..<position], as: UTF8.self)
        let negative = take(45)
        let digits = position
        var magnitude = 0
        while let byte = current, Self.digit(byte) {
            position += 1
            guard position - digits <= 6 else { throw TextAdapter.Failure.invalidInput }
            magnitude = magnitude * 10 + Int(byte - 48)
        }
        guard !negative || position > digits else { throw TextAdapter.Failure.invalidInput }
        let number = position > digits ? (negative ? -magnitude : magnitude) : nil
        _ = take(32)
        return Word(name: name, number: number)
    }

    private static func letter(_ b: UInt8) -> Bool { (65...90).contains(b) || (97...122).contains(b) }
    private static func digit(_ b: UInt8) -> Bool { (48...57).contains(b) }
    private static func hex(_ b: UInt8) -> Bool { digit(b) || (65...70).contains(b) || (97...102).contains(b) }
}
