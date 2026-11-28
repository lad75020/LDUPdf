import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Closed PDF paint grammar. Core Graphics resolves dictionaries, but every
/// content byte must belong to an admitted command. Unknown paint cannot fall
/// through a scanner callback table.
nonisolated enum PresentationPDFSource {
    private typealias Failure = PresentationAdapter.Failure
    private typealias Color = PresentationAdapter.Color
    private typealias Object = PresentationAdapter.Object

    static func read(_ bytes: Data, ordinals: [Int], check: () throws -> Void) throws -> [PresentationAdapter.Slide] {
        guard !bytes.isEmpty, bytes.count <= ConversionOOXMLPackage.maxArchiveBytes else { throw Failure.resourceLimit }
        guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider),
              !pdf.isEncrypted, pdf.allowsCopying,
              let catalog = pdf.catalog, keys(catalog) == ["Type", "Pages"],
              named(catalog, "Type", "Catalog"), let root = dictionary(catalog, "Pages") else {
            throw Failure.unsupportedPDF
        }
        guard (1...100).contains(pdf.numberOfPages) else { throw Failure.resourceLimit }
        guard ordinals.allSatisfy({ $0 < pdf.numberOfPages }) else { throw Failure.invalidSelection }
        var size: CGSize?
        var pixels = 0
        var encodedBytes = 0
        return try ordinals.map { ordinal in
            try check()
            guard let page = pdf.page(at: ordinal + 1), let metadata = page.dictionary,
                  keys(metadata).isSubset(of: ["Type", "Parent", "MediaBox", "Resources", "Contents"]),
                  named(metadata, "Type", "Page"), page.rotationAngle == 0,
                  let resources = dictionary(metadata, "Resources"),
                  keys(resources).isSubset(of: ["Font", "XObject", "ColorSpace", "ExtGState", "ProcSet"]) else { throw Failure.unsupportedPDF }
            try validateResources(resources)
            let media = try mediaBox(validateParents(metadata, root: root))
            guard page.getBoxRect(.mediaBox) == media, page.getBoxRect(.cropBox) == media,
                  PresentationAdapter.validSize(media.size), size == nil || size == media.size,
                  media.width * 12_700 == (media.width * 12_700).rounded(),
                  media.height * 12_700 == (media.height * 12_700).rounded() else { throw Failure.unsupportedGeometry }
            size = media.size
            let contents = try stream(metadata, "Contents")
            let data = try boundedStream(contents, keys: ["Length"], maximum: 64 * 1024, flate: true, check: check)
            var commands = try Commands(data)
            var objects: [Object] = []
            var state = Paint()
            var saved: [Paint] = []
            var editable = false
            var textCount = 0
            var quartzText: QuartzText?
            while let op = commands.nextOperator {
                try check()
                guard objects.count < 128 else { throw Failure.resourceLimit }
                switch op {
                case "rg":
                    state.fill = try rgb(commands.numbers("rg", 3))
                    state.space = nil
                case "cs":
                    let id = try name(commands.take("cs", 1)[0])
                    state.space = try iccProfile(id, resources: resources, check: check)
                    state.fill = nil
                case "sc", "scn":
                    guard let space = state.space else { throw Failure.unsupportedPDF }
                    state.fill = try rgb(commands.numbers(String(op), space.numberOfComponents), from: space)
                case "gs":
                    let id = try name(commands.take("gs", 1)[0])
                    state.opacity = try opacity(id, resources: resources, previous: state.opacity)
                case "re":
                    let v = try commands.numbers("re", 4)
                    let fillOperator = commands.nextOperator
                    guard fillOperator == "f" || fillOperator == "f*",
                          state.space?.model != .monochrome, let fill = state.fill else {
                        throw Failure.unsupportedPDF
                    }
                    _ = try commands.take(fillOperator == "f" ? "f" : "f*", 0)
                    let frame = try frame(v[0], v[1], v[2], v[3], media.size)
                    objects.append(.shape(frame, "rect", fill, opacity: state.opacity))
                    editable = editable || frame.size != media.size
                case "BT":
                    guard state.opacity == 100_000, let fill = state.fill else { throw Failure.unsupportedPDF }
                    _ = try commands.take("BT", 0)
                    textCount += 1
                    if commands.nextOperator == "Tm" {
                        guard textCount == 1, state.space?.model == .monochrome else { throw Failure.unsupportedPDF }
                        let evidence = try readQuartzText(&commands, resources: resources, check: check)
                        objects.append(try editableText(evidence.label, fontSize: evidence.size,
                                                        origin: evidence.origin, pageSize: media.size, color: fill))
                        quartzText = evidence
                    } else {
                        guard quartzText == nil, state.space?.model != .monochrome else {
                            throw Failure.unsupportedPDF
                        }
                        objects.append(try text(&commands, resources, media.size, fill))
                    }
                    editable = true
                case "q":
                    _ = try commands.take("q", 0)
                    guard saved.count < 16 else { throw Failure.resourceLimit }
                    saved.append(state)
                    // Preserve the existing narrowly scoped positive picture transform.
                    if commands.nextOperator == "cm" {
                        guard state.opacity == 100_000 else { throw Failure.unsupportedPDF }
                        let v = try commands.numbers("cm", 6)
                        guard v[0] > 0, v[1] == 0, v[2] == 0, v[3] > 0 else { throw Failure.unsupportedGeometry }
                        let frame = try frame(v[4], v[5], v[0], v[3], media.size)
                        guard frame.size != media.size else { throw Failure.unsupportedGeometry }
                        let id = try name(commands.take("Do", 1)[0])
                        _ = try commands.take("Q", 0)
                        _ = saved.popLast()
                        guard let images = dictionary(resources, "XObject") else { throw Failure.unsupportedPDF }
                        let png = try image(stream(images, id), pixels: &pixels, check: check)
                        encodedBytes += png.count
                        guard encodedBytes <= 6 * 1024 * 1024 else { throw Failure.resourceLimit }
                        objects.append(.picture(frame, png))
                    }
                case "Q":
                    _ = try commands.take("Q", 0)
                    guard let restored = saved.popLast() else { throw Failure.unsupportedPDF }
                    state = restored
                default:
                    throw Failure.unsupportedPDF
                }
            }
            guard saved.isEmpty, commands.isEmpty else { throw Failure.unsupportedPDF }
            // A page-sized background alone cannot qualify a picture-only slide.
            guard editable else { throw Failure.unsupportedPDF }
            if let quartzText {
                try reconcile(quartzText, source: bytes, ordinal: ordinal, media: media, check: check)
            }
            return .init(size: media.size, objects: objects, usesQuartzText: quartzText != nil)
        }
    }

    private struct Paint {
        var fill: Color? = Color(red: 0, green: 0, blue: 0)
        var space: CGColorSpace?
        var opacity = 100_000
    }

    private static func validateResources(_ resources: CGPDFDictionaryRef) throws {
        if keys(resources).contains("ColorSpace") {
            guard let spaces = dictionary(resources, "ColorSpace"),
                  keys(spaces).isDisjoint(with: ["DefaultGray", "DefaultRGB", "DefaultCMYK"]) else {
                throw Failure.unsupportedPDF
            }
        }
        guard keys(resources).contains("ProcSet") else { return }
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(resources, "ProcSet", &array), let array,
              (1...5).contains(CGPDFArrayGetCount(array)) else { throw Failure.unsupportedPDF }
        for index in 0..<CGPDFArrayGetCount(array) {
            var name: UnsafePointer<CChar>?
            guard CGPDFArrayGetName(array, index, &name), let name,
                  ["PDF", "Text", "ImageB", "ImageC", "ImageI"].contains(String(cString: name)) else {
                throw Failure.unsupportedPDF
            }
        }
    }

    private static func iccProfile(_ id: String, resources: CGPDFDictionaryRef,
                                   check: () throws -> Void) throws -> CGColorSpace {
        var definition: CGPDFArrayRef?
        var type: UnsafePointer<CChar>?
        var profile: CGPDFStreamRef?
        var channels = 0
        guard let spaces = dictionary(resources, "ColorSpace"),
              CGPDFDictionaryGetArray(spaces, id, &definition), let definition,
              CGPDFArrayGetCount(definition) == 2,
              CGPDFArrayGetName(definition, 0, &type), let type, String(cString: type) == "ICCBased",
              CGPDFArrayGetStream(definition, 1, &profile), let profile,
              let info = CGPDFStreamGetDictionary(profile),
              CGPDFDictionaryGetInteger(info, "N", &channels), [1, 3].contains(channels) else { throw Failure.unsupportedPDF }

        var allowed: Set<String> = ["Length", "N"]
        if keys(info).contains("Alternate") {
            guard named(info, "Alternate", channels == 1 ? "DeviceGray" : "DeviceRGB") else { throw Failure.unsupportedPDF }
            allowed.insert("Alternate")
        }
        let data = try boundedStream(profile, keys: allowed, maximum: 64 * 1024, flate: true, check: check)
        guard let space = CGColorSpace(iccData: data as CFData),
              space.model == (channels == 1 ? .monochrome : .rgb), space.numberOfComponents == channels else { throw Failure.unsupportedPDF }
        return space
    }

    private static func rgb(_ components: [CGFloat], from space: CGColorSpace? = nil) throws -> Color {
        guard components.allSatisfy({ (0...1).contains($0) }) else { throw Failure.unsupportedPDF }
        var rgb = components
        if let space {
            guard let source = CGColor(colorSpace: space, components: components + [1]),
                  let srgb = CGColorSpace(name: CGColorSpace.sRGB),
                  let converted = source.converted(to: srgb, intent: .relativeColorimetric, options: nil),
                  let values = converted.components, values.count == 4,
                  values.allSatisfy({ (0...1).contains($0) }) else { throw Failure.unsupportedPDF }
            rgb = Array(values.prefix(3))
        }
        let bytes = rgb.map { UInt8(($0 * 255).rounded()) }
        return Color(red: bytes[0], green: bytes[1], blue: bytes[2])
    }

    private static func opacity(_ id: String, resources: CGPDFDictionaryRef, previous: Int) throws -> Int {
        guard let states = dictionary(resources, "ExtGState"), let info = dictionary(states, id) else {
            throw Failure.unsupportedPDF
        }
        let entries = keys(info)
        guard !entries.isEmpty, entries.isSubset(of: ["Type", "ca", "CA", "BM", "SMask", "AIS"]),
              !entries.contains("Type") || named(info, "Type", "ExtGState"),
              !entries.contains("BM") || named(info, "BM", "Normal"),
              !entries.contains("SMask") || named(info, "SMask", "None") else { throw Failure.unsupportedPDF }
        if entries.contains("AIS") {
            var alphaIsShape: CGPDFBoolean = 0
            guard CGPDFDictionaryGetBoolean(info, "AIS", &alphaIsShape), alphaIsShape == 0 else {
                throw Failure.unsupportedPDF
            }
        }
        if entries.contains("CA") {
            // No PDF stroke operation is admitted.
            var value: CGPDFReal = 0
            guard CGPDFDictionaryGetNumber(info, "CA", &value), (0...1).contains(value) else {
                throw Failure.unsupportedPDF
            }
        }
        guard entries.contains("ca") else { return previous }
        var value: CGPDFReal = 0
        guard CGPDFDictionaryGetNumber(info, "ca", &value), (0...1).contains(value) else { throw Failure.unsupportedPDF }
        let scaled = value * 100_000
        let rounded = scaled.rounded()
        guard rounded > 0, abs(scaled - rounded) < 0.000_001 else { throw Failure.unsupportedPDF }
        return Int(rounded)
    }

    private static func text(_ lines: inout Commands, _ resources: CGPDFDictionaryRef,
                             _ size: CGSize, _ color: Color) throws -> Object {
        let fontCommand = try lines.take("Tf", 2)
        let resource = try name(fontCommand[0])
        let fontSize = try number(fontCommand[1])
        guard (6...72).contains(fontSize), abs(fontSize * 100 - (fontSize * 100).rounded()) < 0.000_001,
              let fonts = dictionary(resources, "Font"),
              let font = dictionary(fonts, resource), keys(font) == ["Type", "Subtype", "BaseFont", "Encoding"],
              named(font, "Type", "Font"), named(font, "Subtype", "Type1"),
              named(font, "BaseFont", "Helvetica"), named(font, "Encoding", "WinAnsiEncoding") else {
            throw Failure.unsupportedPDF
        }
        let v = try lines.numbers("Tm", 6)
        guard Array(v.prefix(4)) == [1, 0, 0, 1] else { throw Failure.unsupportedGeometry }
        let token = try lines.take("Tj", 1)[0]
        _ = try lines.take("ET", 0)
        let hex = token.dropFirst().dropLast()
        guard token.first == "<", token.last == ">", (2...512).contains(hex.count),
              hex.count.isMultiple(of: 2), hex.utf8.allSatisfy({
                  (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
              }) else { throw Failure.unsupportedPDF }
        var samples: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let end = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<end], radix: 16) else { throw Failure.unsupportedPDF }
            samples.append(byte)
            index = end
        }
        return try editableText(String(decoding: samples, as: UTF8.self), fontSize: fontSize,
                                origin: CGPoint(x: v[4], y: v[5]), pageSize: size, color: color)
    }

    private struct QuartzText {
        let label: String
        let size: CGFloat
        let nominalSize: CGFloat
        let origin: CGPoint
        let fontName: String
        // Cumulative PDF advances, including TJ adjustments, in page points.
        let offsets: [CGFloat]
    }

    private static func readQuartzText(_ commands: inout Commands, resources: CGPDFDictionaryRef,
                                       check: () throws -> Void) throws -> QuartzText {
        let matrix = try commands.numbers("Tm", 6)
        let fontCommand = try commands.take("Tf", 2)
        let nominalSize = try number(fontCommand[1])
        let size = nominalSize * matrix[0]
        guard matrix[0] > 0, matrix[0] == matrix[3], matrix[1] == 0, matrix[2] == 0,
              nominalSize > 0, (6...72).contains(size),
              abs(size * 100 - (size * 100).rounded()) < 0.000_001 else { throw Failure.unsupportedGeometry }

        let resource = try name(fontCommand[0])
        guard let fonts = dictionary(resources, "Font"), let font = dictionary(fonts, resource) else {
            throw Failure.unsupportedPDF
        }
        let (fontName, firstCode, widths) = try quartzFont(font, check: check)
        let fragments = try commands.textArray()
        _ = try commands.take("ET", 0)
        var bytes: [UInt8] = []
        var offsets: [CGFloat] = []
        var advance: CGFloat = 0
        var canAdjust = false
        for fragment in fragments {
            if fragment.first == "(" {
                let literal = fragment.dropFirst().dropLast()
                guard fragment.last == ")", !literal.isEmpty, literal.utf8.count <= 256 - bytes.count,
                      literal.utf8.allSatisfy({ (32...126).contains($0) && ![40, 41, 92].contains($0) }) else {
                    throw Failure.unsupportedPDF
                }
                for code in literal.utf8 {
                    let index = Int(code) - firstCode
                    guard widths.indices.contains(index), widths[index] > 0,
                          offsets.last.map({ $0 < advance }) ?? (advance == 0) else {
                        throw Failure.unsupportedPDF
                    }
                    offsets.append(advance)
                    bytes.append(code)
                    advance += widths[index] * size / 1_000
                }
                canAdjust = true
            } else {
                let adjustment = try number(fragment)
                guard canAdjust, abs(adjustment) <= 100 else { throw Failure.unsupportedPDF }
                advance -= adjustment * size / 1_000
                canAdjust = false
            }
        }
        guard canAdjust else { throw Failure.unsupportedPDF }
        offsets.append(advance)
        return QuartzText(label: String(decoding: bytes, as: UTF8.self), size: size, nominalSize: nominalSize,
                          origin: CGPoint(x: matrix[4], y: matrix[5]), fontName: fontName, offsets: offsets)
    }

    private static func quartzFont(_ font: CGPDFDictionaryRef, check: () throws -> Void)
        throws -> (String, Int, [CGFloat]) {
        var base: UnsafePointer<CChar>?
        var first = 0, last = 0, flags = 0, length = 0
        var widths: CGPDFArrayRef?
        guard keys(font) == ["Type", "Subtype", "BaseFont", "Encoding", "FontDescriptor", "FirstChar", "LastChar", "Widths"],
              named(font, "Type", "Font"), named(font, "Subtype", "TrueType"),
              named(font, "Encoding", "MacRomanEncoding"),
              CGPDFDictionaryGetName(font, "BaseFont", &base), let base,
              CGPDFDictionaryGetInteger(font, "FirstChar", &first), (32...126).contains(first),
              CGPDFDictionaryGetInteger(font, "LastChar", &last), (first...126).contains(last),
              CGPDFDictionaryGetArray(font, "Widths", &widths), let widths,
              CGPDFArrayGetCount(widths) == last - first + 1,
              let descriptor = dictionary(font, "FontDescriptor"),
              keys(descriptor).isSubset(of: ["Type", "FontName", "Flags", "FontBBox", "ItalicAngle", "Ascent",
                                            "Descent", "CapHeight", "StemV", "XHeight", "StemH", "AvgWidth",
                                            "MaxWidth", "FontFile2"]),
              named(descriptor, "Type", "FontDescriptor"),
              CGPDFDictionaryGetInteger(descriptor, "Flags", &flags), flags == 32 else {
            throw Failure.unsupportedPDF
        }
        let fontName = String(cString: base)
        guard fontName.dropFirst(6) == "+Helvetica", fontName.utf8.prefix(6).allSatisfy({ (65...90).contains($0) }),
              named(descriptor, "FontName", fontName) else { throw Failure.unsupportedPDF }
        let embedded = try stream(descriptor, "FontFile2")
        guard let metadata = CGPDFStreamGetDictionary(embedded), CGPDFDictionaryGetInteger(metadata, "Length1", &length),
              (1...64 * 1024).contains(length) else { throw Failure.unsupportedPDF }
        let data = try boundedStream(embedded, keys: ["Length", "Length1"], maximum: length, flate: true, check: check)
        guard data.count == length,
              data.starts(with: [0, 1, 0, 0]) || data.starts(with: "true".utf8),
              let provider = CGDataProvider(data: data as CFData),
              let graphicsFont = CGFont(provider), let embeddedName = graphicsFont.postScriptName,
              embeddedName as String == fontName else { throw Failure.unsupportedPDF }
        let advances = try (0..<CGPDFArrayGetCount(widths)).map { index in
            var width: CGFloat = 0
            guard CGPDFArrayGetNumber(widths, index, &width), (0...1_500).contains(width) else {
                throw Failure.unsupportedPDF
            }
            return width
        }
        return (fontName, first, advances)
    }

    private static func reconcile(_ text: QuartzText, source: Data, ordinal: Int, media: CGRect,
                                  check: () throws -> Void) throws {
        // The admitted page has exactly one text show. Require an exact,
        // one-to-one native witness before using the source matrix as the anchor.
        let observation = try DocumentLayout.extract(source, pageOrdinals: [ordinal],
                                                     limits: .init(characters: 256, blocks: 1),
                                                     checkCancellation: check)
        guard let page = observation.pages.first, page.sourceOrdinal == ordinal,
              page.mediaBox == media, page.cropBox == media, page.nativeText == text.label,
              page.blocks.count == 1, let block = page.blocks.first, block.text == text.label,
              !block.spans.isEmpty, block.spans.map(\.text).joined() == text.label,
              block.spans.allSatisfy({ span in
                  (span.fontName == "Helvetica" || span.fontName == text.fontName) && !span.bold && !span.italic &&
                  (abs(span.fontSize - text.size) <= 0.01 || abs(span.fontSize - text.nominalSize) <= 0.01)
              }) else { throw Failure.unsupportedPDF }

        let bytes = Array(text.label.utf8)
        let visible = bytes.indices.filter { bytes[$0] != 32 }
        // Selection bounds are typographic rectangles. Horizontal edges can
        // vary from PDF advances by side bearings. Vertical placement must
        // still agree with the decoded baseline and effective size.
        let tolerance = text.size * 0.2
        guard block.glyphs.count == visible.count else { throw Failure.unsupportedPDF }
        for (glyph, index) in zip(block.glyphs, visible) {
            try check()
            let bounds = glyph.bounds
            let x = text.origin.x + text.offsets[index]
            guard glyph.sourceIndex == index, Array(glyph.text.utf8) == [bytes[index]],
                  abs(bounds.minX - x) <= tolerance, bounds.minY <= text.origin.y + tolerance,
                  bounds.minY >= text.origin.y - text.size * 0.5,
                  bounds.maxY >= text.origin.y + text.size * 0.4,
                  bounds.maxY <= text.origin.y + text.size * 1.25 else { throw Failure.unsupportedGeometry }
        }
        guard let end = text.offsets.last,
              abs(block.bounds.maxX - (text.origin.x + end)) <= tolerance else { throw Failure.unsupportedGeometry }

        // Keep one editable run only when its local nominal layout is close
        // across the line. Office chooses the final font and line metrics.
        let localFont = CTFontCreateWithName("Helvetica" as CFString, text.size, nil)
        guard CTFontCopyPostScriptName(localFont) as String == "Helvetica" else { throw Failure.unsupportedPDF }
        let line = try PresentationAdapter.textLine(text.label, size: text.size, color: .init(red: 0, green: 0, blue: 0))
        for (index, offset) in text.offsets.enumerated() {
            guard abs(CTLineGetOffsetForStringIndex(line, index, nil) - offset) <= tolerance else {
                throw Failure.unsupportedGeometry
            }
        }
    }

    private static func editableText(_ label: String, fontSize: CGFloat, origin: CGPoint,
                                     pageSize: CGSize, color: Color) throws -> Object {
        let line = try PresentationAdapter.textLine(label, size: fontSize, color: color)
        let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let advance = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let width = ceil(max(ink.maxX, advance) + fontSize)
        let height = ceil(fontSize * 1.5)
        guard !ink.isEmpty, ink.minX >= 0, ink.maxY <= fontSize,
              fontSize - ink.minY <= height else { throw Failure.unsupportedGeometry }
        let position = try frame(origin.x, origin.y + fontSize - height, width, height, pageSize)
        return .text(position, label, fontSize, color)
    }

    private static func frame(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ size: CGSize) throws -> CGRect {
        let rect = CGRect(x: x, y: size.height - y - height, width: width, height: height)
        try PresentationAdapter.requireFrame(rect, on: size)
        // Move each edge at most half an EMU, refusing collapsed frames.
        guard (rect.maxX * 12_700).rounded() > (rect.minX * 12_700).rounded(),
              (rect.maxY * 12_700).rounded() > (rect.minY * 12_700).rounded() else {
            throw Failure.unsupportedGeometry
        }
        return rect
    }

    private static func image(_ stream: CGPDFStreamRef, pixels: inout Int, check: () throws -> Void) throws -> Data {
        var width = 0, height = 0, bits = 0
        let allowed: Set<String> = ["Type", "Subtype", "ColorSpace", "Width", "Height", "BitsPerComponent", "Length"]
        guard let d = CGPDFStreamGetDictionary(stream), named(d, "Type", "XObject"), named(d, "Subtype", "Image"),
              named(d, "ColorSpace", "DeviceRGB"), CGPDFDictionaryGetInteger(d, "Width", &width),
              CGPDFDictionaryGetInteger(d, "Height", &height), CGPDFDictionaryGetInteger(d, "BitsPerComponent", &bits),
              bits == 8, (1...512).contains(width), (1...512).contains(height) else { throw Failure.unsupportedPDF }
        let count = width * height
        guard count <= 4_194_304 - pixels else { throw Failure.resourceLimit }
        let samples = try boundedStream(stream, keys: allowed, maximum: count * 3, check: check)
        guard samples.count == count * 3, let provider = CGDataProvider(data: samples as CFData),
              let cg = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 24,
                               bytesPerRow: width * 3, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw Failure.unsupportedPDF
        }
        let png = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil) else {
            throw Failure.outputFailed
        }
        CGImageDestinationAddImage(destination, cg, nil)
        guard CGImageDestinationFinalize(destination), (1...1_048_576).contains(png.length) else { throw Failure.outputFailed }
        try check()
        pixels += count
        return png as Data
    }

    private static func mediaBox(_ page: CGPDFDictionaryRef) throws -> CGRect {
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(page, "MediaBox", &array), let array,
              CGPDFArrayGetCount(array) == 4 else { throw Failure.unsupportedGeometry }
        var values = [CGFloat](repeating: 0, count: 4)
        for index in values.indices {
            guard CGPDFArrayGetNumber(array, index, &values[index]), values[index].isFinite else {
                throw Failure.unsupportedGeometry
            }
        }
        guard values[0] == 0, values[1] == 0 else { throw Failure.unsupportedGeometry }
        return CGRect(x: 0, y: 0, width: values[2], height: values[3])
    }

    private static func validateParents(_ page: CGPDFDictionaryRef, root: CGPDFDictionaryRef) throws -> CGPDFDictionaryRef {
        var current = page
        var mediaOwner: CGPDFDictionaryRef? = keys(page).contains("MediaBox") ? page : nil
        for _ in 0..<16 {
            guard let parent = dictionary(current, "Parent"), named(parent, "Type", "Pages"),
                  keys(parent).subtracting(["MediaBox"]) == (parent == root ? ["Type", "Count", "Kids"] : ["Type", "Count", "Kids", "Parent"]) else {
                throw Failure.unsupportedPDF
            }
            var kids: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(parent, "Kids", &kids), let kids,
                  (1...100).contains(CGPDFArrayGetCount(kids)) else { throw Failure.unsupportedPDF }
            var matches = 0
            for index in 0..<CGPDFArrayGetCount(kids) {
                var kid: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(kids, index, &kid) else { throw Failure.unsupportedPDF }
                if kid == current { matches += 1 }
            }
            guard matches == 1 else { throw Failure.unsupportedPDF }
            if mediaOwner == nil, keys(parent).contains("MediaBox") { mediaOwner = parent }
            if parent == root {
                guard let mediaOwner else { throw Failure.unsupportedGeometry }
                return mediaOwner
            }
            current = parent
        }
        throw Failure.unsupportedPDF
    }

    private static func boundedStream(_ stream: CGPDFStreamRef, keys allowed: Set<String>, maximum: Int,
                                      flate: Bool = false, check: () throws -> Void) throws -> Data {
        var length = 0
        guard let d = CGPDFStreamGetDictionary(stream),
              CGPDFDictionaryGetInteger(d, "Length", &length) else { throw Failure.unsupportedPDF }
        let compressed = keys(d) == allowed.union(["Filter"])
        if compressed {
            // Cap the encoded bytes before Quartz expands the sole admitted
            // filter. A 16 KiB DEFLATE stream expands to at most about 17 MiB.
            guard flate, named(d, "Filter", "FlateDecode"), (1...16_384).contains(length) else {
                throw Failure.unsupportedPDF
            }
        } else {
            guard keys(d) == allowed, (1...maximum).contains(length) else { throw Failure.unsupportedPDF }
        }
        try check()
        var format = CGPDFDataFormat.raw
        guard let bytes = CGPDFStreamCopyData(stream, &format), format == .raw,
              (1...maximum).contains(CFDataGetLength(bytes)),
              compressed || CFDataGetLength(bytes) == length else { throw Failure.unsupportedPDF }
        try check()
        return bytes as Data
    }

    private static func stream(_ parent: CGPDFDictionaryRef, _ key: String) throws -> CGPDFStreamRef {
        var value: CGPDFStreamRef?
        guard CGPDFDictionaryGetStream(parent, key, &value), let value else { throw Failure.unsupportedPDF }
        return value
    }

    private static func dictionary(_ parent: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
        var value: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(parent, key, &value) else { return nil }
        return value
    }

    private static func named(_ dictionary: CGPDFDictionaryRef, _ key: String, _ name: String) -> Bool {
        var value: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(dictionary, key, &value) && value.map { String(cString: $0) } == name
    }

    private static func keys(_ dictionary: CGPDFDictionaryRef) -> Set<String> {
        var names = Set<String>()
        withUnsafeMutablePointer(to: &names) { pointer in
            CGPDFDictionaryApplyFunction(dictionary, { key, _, context in
                _ = context?.assumingMemoryBound(to: Set<String>.self).pointee.insert(String(cString: key))
            }, pointer)
        }
        return names
    }

    private static func name(_ token: Substring) throws -> String {
        let id = token.dropFirst()
        guard token.first == "/", (1...32).contains(id.utf8.count), id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }) else { throw Failure.unsupportedPDF }
        return String(id)
    }

    private static func number(_ token: Substring) throws -> CGFloat {
        guard token.count <= 16, token.range(of: #"\A[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)\z"#,
                                             options: .regularExpression) != nil,
              let number = Double(token), abs(number) <= 14_400 else { throw Failure.unsupportedPDF }
        return CGFloat(number)
    }

    private struct Commands {
        private static let operators: Set<Substring> = [
            "rg", "cs", "sc", "scn", "gs", "re", "f", "f*", "BT", "Tf",
            "Tm", "Tj", "TJ", "ET", "q", "cm", "Do", "Q"
        ]
        private var tokens: ArraySlice<Substring>

        init(_ data: Data) throws {
            guard data.allSatisfy({ $0 == 9 || $0 == 10 || $0 == 13 || (32...126).contains($0) }) else {
                throw Failure.unsupportedPDF
            }
            let source = String(decoding: data, as: UTF8.self)
            var rest = source[...]
            var lexemes: [Substring] = []
            while let first = rest.first {
                if first.isWhitespace {
                    rest = rest.dropFirst()
                    continue
                }
                let end: String.Index
                if first == "(" {
                    guard let close = rest.firstIndex(of: ")") else { throw Failure.unsupportedPDF }
                    end = rest.index(after: close)
                    guard end == rest.endIndex || rest[end].isWhitespace else { throw Failure.unsupportedPDF }
                } else {
                    end = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
                }
                lexemes.append(rest[..<end])
                guard lexemes.count <= 12_288 else { throw Failure.resourceLimit }
                rest = rest[end...]
            }
            tokens = lexemes[...]
        }

        var isEmpty: Bool { tokens.isEmpty }
        var nextOperator: Substring? { tokens.prefix(7).first { Self.operators.contains($0) } }

        mutating func take(_ op: String, _ operands: Int) throws -> [Substring] {
            guard tokens.count > operands, tokens[tokens.startIndex + operands] == Substring(op) else {
                throw Failure.unsupportedPDF
            }
            let values = tokens.prefix(operands)
            tokens = tokens.dropFirst(operands + 1)
            return Array(values)
        }

        mutating func textArray() throws -> [Substring] {
            guard tokens.first == "[",
                  let end = tokens.prefix(514).firstIndex(of: "]"), end > tokens.startIndex else {
                throw Failure.unsupportedPDF
            }
            let values = Array(tokens[tokens.index(after: tokens.startIndex)..<end])
            tokens = tokens[end...].dropFirst()
            _ = try take("TJ", 0)
            return values
        }

        mutating func numbers(_ op: String, _ operands: Int) throws -> [CGFloat] {
            try take(op, operands).map(PresentationPDFSource.number)
        }
    }
}
