import Foundation
import PDFKit
import CoreGraphics
import CoreText
import ImageIO

nonisolated enum CorpusNative {
    static var japanese: String { "日本語の合成文書。青い橋と静かな庭。" }
    static var chinese: String { "中文合成文档。蓝色桥梁与安静花园。" }
    static var arabic: String { "وثيقة اصطناعية للاختبار جسر أزرق وحديقة هادئة" }
    static var hebrew: String { "מסמך סינתטי לבדיקה גשר כחול וגן שקט" }
    static var french: String { "Document synthétique : un pont orange et un jardin calme." }

    nonisolated struct Fonts {
        let sans: CTFont
        let serif: CTFont
        let mono: CTFont
        let japanese: CTFont
        let chinese: CTFont
        let arabic: CTFont
        let hebrew: CTFont

        static func load() throws -> Fonts {
            let available = Set((CTFontManagerCopyAvailablePostScriptNames() as? [String]) ?? [])
            func choose(_ names: [String], sample: String) throws -> CTFont {
                for name in names where available.contains(name) {
                    let font = CTFontCreateWithName(name as CFString, 14, nil)
                    guard CTFontCopyPostScriptName(font) as String == name else { continue }
                    let units = Array(sample.utf16).filter { $0 != 10 && $0 != 13 && $0 != 9 }
                    var glyphs = [CGGlyph](repeating: 0, count: units.count)
                    let hasGlyphs = units.withUnsafeBufferPointer { chars in
                        glyphs.withUnsafeMutableBufferPointer { destination in
                            CTFontGetGlyphsForCharacters(font, chars.baseAddress!, destination.baseAddress!, units.count)
                        }
                    }
                    if hasGlyphs && !glyphs.contains(0) { return font }
                }
                throw CorpusError.missingFont(names.joined(separator: ", "))
            }
            return try Fonts(
                sans: choose(["Helvetica", "ArialMT"], sample: "SYNTHETIC orange bridge 0123456789"),
                serif: choose(["TimesNewRomanPSMT", "Times-Roman", "Baskerville"], sample: CorpusNative.french + " office affinity ﬁ ﬂ"),
                mono: choose(["Menlo-Regular", "CourierNewPSMT", "Courier"], sample: "let sample = 42; [0...9] {}"),
                japanese: choose(["HiraginoSans-W3", "HiraKakuProN-W3", "HiraginoKakuGothicProN-W3"], sample: CorpusNative.japanese),
                chinese: choose(["PingFangSC-Regular", "STSongti-SC-Regular", "SongtiSC-Regular", "STHeitiSC-Light"], sample: CorpusNative.chinese),
                arabic: choose(["GeezaPro", "GeezaPro-Regular", "ArialUnicodeMS"], sample: CorpusNative.arabic),
                hebrew: choose(["ArialHebrew", "ArialHebrew-Regular", "NewPeninimMT", "ArialUnicodeMS"], sample: CorpusNative.hebrew))
        }
    }

    static var names: [String] {
        ["serif-ligature-booklet", "monospaced-code-review", "type-size-specimen", "japanese-essay",
         "chinese-editorial", "arabic-report", "hebrew-newsletter", "arabic-english-bilingual",
         "japanese-latin-catalogue", "french-diacritics", "scan-english", "scan-french", "scan-japanese",
         "scan-arabic", "scan-rotated", "scan-cropped", "scan-low-contrast", "mixed-scan-and-text",
         "rotated-clipped-editorial", "scan-duplex-mixed-geometry"]
    }

    static func pageCount(_ index: Int) -> Int {
        [4, 3, 2, 3, 2, 2, 2, 3, 3, 2, 1, 2, 1, 1, 2, 2, 2, 3, 2, 4][index]
    }

    static func geometries(_ index: Int) -> [CorpusGeometry] {
        if index == 14 { return [CorpusGeometry(rotation: 90), CorpusGeometry()] }
        if index == 15 { return [CorpusGeometry(crop: [54, 96, 558, 720]), CorpusGeometry(792, 612, crop: [72, 54, 720, 558])] }
        if index == 19 { return [CorpusGeometry(), CorpusGeometry(792, 612), CorpusGeometry(rotation: 180), CorpusGeometry(595, 842)] }
        let box = index == 1 || index == 7 ? CorpusGeometry(792, 612) :
            index == 3 || index == 4 ? CorpusGeometry(595, 842) : CorpusGeometry()
        return Array(repeating: box, count: pageCount(index))
    }

    static func selectedFonts(_ index: Int, _ fonts: Fonts) -> [CTFont] {
        switch index {
        case 0, 9, 11, 18: return [fonts.sans, fonts.serif]
        case 1: return [fonts.sans, fonts.mono]
        case 2: return [fonts.sans, fonts.serif, fonts.mono]
        case 3, 12: return [fonts.sans, fonts.japanese]
        case 4: return [fonts.sans, fonts.chinese]
        case 5, 7, 13: return [fonts.sans, fonts.arabic]
        case 6: return [fonts.sans, fonts.hebrew]
        case 8: return [fonts.sans, fonts.serif, fonts.japanese]
        case 17: return [fonts.sans, fonts.serif]
        default: return [fonts.sans]
        }
    }

    static func isScan(_ index: Int) -> Bool { (10...17).contains(index) || index == 19 }

    static func phrase(_ index: Int) -> (String, String) {
        switch index {
        case 3, 8, 12: return (japanese, "ja")
        case 4: return (chinese, "zh-Hans")
        case 5, 7, 13: return (arabic, "ar")
        case 6: return (hebrew, "he")
        case 9, 11: return (french, "fr")
        default: return ("SYNTHETIC SCAN ORANGE BRIDGE", "en")
        }
    }

    static func recipes(fonts: Fonts) throws -> [CorpusRecipe] {
        (0..<20).map { index in
            let name = names[index], count = pageCount(index)
            let id = String(format: "rep-%03d-", index + 81) + name
            let scan = isScan(index)
            let selected = selectedFonts(index, fonts)
            let scriptFont: CTFont? = index == 3 || index == 8 ? fonts.japanese : index == 4 ? fonts.chinese :
                index == 5 || index == 7 ? fonts.arabic : index == 6 ? fonts.hebrew : nil
            let required = scriptFont.map { [CTFontCopyPostScriptName($0) as String] } ?? []
            let actualFonts = selected.map { font in
                CorpusFont(postScriptName: CTFontCopyPostScriptName(font) as String,
                           role: scan ? "scan rasterization source font" : "Core Text glyph drawing font",
                           embedding: scan && index != 17 ? "raster pixels only; no extractable PDF glyphs" : "Core Graphics PDF font resource; embedded program required for CJK/RTL font")
            }
            var features = scan ? ["raster-scan", "ocr-target-no-ocr-executed", "150-dpi-synthetic-source"] : ["coretext-glyphs", "native-font-resources"]
            if (3...8).contains(index) { features += ["embedded-multilingual-glyphs", index == 5 || index == 6 || index == 7 ? "rtl-shaping" : "cjk"] }
            if index == 0 { features += ["ligature-shaping", "serif-paragraphs"] }
            if index == 14 { features += ["page-rotation", "baked-pixel-rotation"] }
            if index == 15 { features += ["crop-box", "mixed-page-sizes"] }
            if index == 17 { features += ["text-only-page", "image-only-page", "mixed-content-page"] }
            if index == 18 { features += ["rotated-text", "clipped-text", "vector-background"] }
            let (sample, language) = phrase(index)
            let expected: [CorpusText]
            if scan {
                expected = [CorpusText("SYNTHETIC \(name)", page: index == 17 ? 2 : 1, source: "ocr"),
                            CorpusText(sample, page: index == 17 ? 2 : 1, source: "ocr", language: language)] +
                    (index == 17 ? [CorpusText("MIXED NATIVE TEXT PAGE", page: 1), CorpusText("MIXED NATIVE HEADER", page: 3)] : [])
            } else {
                expected = [CorpusText("SYNTHETIC \(name)"), CorpusText((3...9).contains(index) ? sample : "office affinity efficient", language: language,
                            match: language == "ar" || language == "he" ? "logical-or-visual-order-normalized" : "unicode-normalized-contains")]
            }
            let geometry = geometries(index)
            return CorpusRecipe(id: id, path: "representative/\(id).pdf", pageCount: count,
                properties: CorpusProperties(documentClass: name, recipe: id, generator: "coretext-coregraphics-pdfkit-v1",
                    deterministic: false, features: features, fonts: actualFonts, geometry: geometry, geometryRepeats: false,
                    structures: ["fontPolicy": "Exact available PostScript font, full recipe phrase glyph coverage; required CJK/RTL fonts must have embedded font streams in produced PDF resources.",
                                 "scanTextPolicy": index == 17 ? "Page 1 native text; page 2 image only; page 3 native header plus scanned lower panel." : scan ? "Image-only PDF. expectedText.source=ocr names pixel ground truth, not existing selectable text." : "Visible glyphs drawn with CTLine; native shaping/Unicode extraction must be independently qualified."],
                    limitations: ["OS/font version and native PDF serialization may change bytes, subset names, extraction order or rendering. Hashes are from the actual published bytes.",
                                  "OCR expectations are ground truth, not a language availability or accuracy certification."]),
                text: expected, inspect: { data in try inspectPDF(data, pages: count, embedded: required) }) {
                    try make(index, fonts: fonts)
                }
        }
    }

    static func line(_ text: String, font: CTFont, size: CGFloat, x: CGFloat, y: CGFloat,
                     in context: CGContext, rtl: Bool = false, width: CGFloat = 500,
                     gray: CGFloat = 0) {
        let scaled = CTFontCreateCopyWithAttributes(font, size, nil, nil)
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): scaled,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1),
            NSAttributedString.Key(kCTLigatureAttributeName as String): 1
        ]
        if rtl {
            // Core Text's embedding value: bit 0 = right-to-left, no override bit.
            attributes[NSAttributedString.Key(kCTWritingDirectionAttributeName as String)] = [NSNumber(value: 1)]
        }
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let value = CTLineCreateWithAttributedString(attributed)
        context.textMatrix = .identity
        let offset = rtl ? CTLineGetPenOffsetForFlush(value, 1, Double(width)) : 0
        context.textPosition = CGPoint(x: x + CGFloat(offset), y: y)
        CTLineDraw(value, context)
    }

    static func make(_ index: Int, fonts: Fonts) throws -> Data {
        let output = NSMutableData()
        let geometries = geometries(index)
        var initial = rect(geometries[0].mediaBox)
        guard let consumer = CGDataConsumer(data: output as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &initial,
                  [kCGPDFContextTitle as String: "Synthetic \(names[index])",
                   kCGPDFContextAuthor as String: "Synthetic Corpus",
                   kCGPDFContextCreator as String: "LDUPdf T003 native recipe v1"] as CFDictionary) else {
            throw CorpusError.invalidOutput("Cannot create native PDF context")
        }
        for (page, geometry) in geometries.enumerated() {
            var box = rect(geometry.mediaBox), crop = rect(geometry.cropBox)
            let mediaData = withUnsafeBytes(of: &box) { Data($0) }
            let cropData = withUnsafeBytes(of: &crop) { Data($0) }
            context.beginPDFPage([kCGPDFContextMediaBox as String: mediaData,
                                  kCGPDFContextCropBox as String: cropData] as CFDictionary)
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(box)
            if isScan(index) {
                if index == 17 && page == 0 {
                    line("MIXED NATIVE TEXT PAGE", font: fonts.sans, size: 20, x: 42, y: box.height - 85, in: context)
                    for row in 0..<14 { line("Native searchable synthetic paragraph \(row + 1).", font: fonts.serif, size: 12, x: 42, y: box.height - 140 - CGFloat(row) * 28, in: context) }
                } else {
                    let image = try scan(index, page: page, box: box, fonts: fonts)
                    if index == 17 && page == 2 {
                        line("MIXED NATIVE HEADER", font: fonts.sans, size: 20, x: 42, y: box.height - 85, in: context)
                        context.draw(image, in: CGRect(x: 0, y: 0, width: box.width, height: box.height * 0.62))
                    } else {
                        context.draw(image, in: box)
                    }
                }
            } else {
                editorial(index, page: page, box: box, fonts: fonts, context: context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        let bytes = output as Data
        if geometries.contains(where: { $0.rotation != 0 }) {
            guard let document = PDFDocument(data: bytes) else { throw CorpusError.invalidOutput("Native PDFKit rotation import") }
            for (index, geometry) in geometries.enumerated() {
                guard let page = document.page(at: index) else { throw CorpusError.invalidOutput("Missing native page") }
                page.rotation = geometry.rotation
                page.setBounds(rect(geometry.cropBox), for: .cropBox)
            }
            guard let rotated = document.dataRepresentation() else { throw CorpusError.invalidOutput("Native rotation write") }
            return rotated
        }
        return bytes
    }

    static func editorial(_ index: Int, page: Int, box: CGRect, fonts: Fonts, context: CGContext) {
        line("SYNTHETIC \(names[index])", font: fonts.sans, size: 19, x: 36, y: box.height - 48, in: context)
        line("office affinity efficient", font: fonts.sans, size: 12, x: 42, y: 52, in: context)
        line("Native page \(page + 1)", font: fonts.sans, size: 9, x: 42, y: 26, in: context)
        if index == 1 {
            for row in 0..<20 {
                let snippet = row % 4 == 0 ? "struct Sample\(page)_\(row) { let count = \(row + page) }" : "    // synthetic code line \(row): no execution"
                line(snippet, font: fonts.mono, size: 12, x: 48, y: box.height - 110 - CGFloat(row) * 20, in: context)
            }
        } else if index == 2 {
            for (row, size) in [8, 10, 12, 18, 24, 36, 48].enumerated() {
                line("Type specimen \(size) pt", font: row % 2 == 0 ? fonts.serif : fonts.mono,
                     size: CGFloat(size), x: 42, y: box.height - 120 - CGFloat(row) * 75, in: context)
            }
        } else if (3...9).contains(index) {
            let (sample, _) = phrase(index)
            let body = index == 3 || index == 8 ? fonts.japanese : index == 4 ? fonts.chinese :
                index == 5 || index == 7 ? fonts.arabic : index == 6 ? fonts.hebrew : fonts.serif
            let rtl = index == 5 || index == 6 || index == 7
            for row in 0..<12 {
                line(sample, font: body, size: rtl ? 19 : index == 9 ? 13 : 17,
                     x: 42, y: box.height - 120 - CGFloat(row) * 34, in: context, rtl: rtl, width: box.width - 84)
                if index == 7 && row % 2 == 0 {
                    line("Synthetic bilingual paragraph \(row + 1)", font: fonts.sans, size: 11,
                         x: 42, y: box.height - 136 - CGFloat(row) * 34, in: context)
                }
                if index == 8 && row % 3 == 0 {
                    line("Catalogue item \(page * 12 + row): office / affinity", font: fonts.serif, size: 9,
                         x: 42, y: box.height - 137 - CGFloat(row) * 34, in: context)
                }
            }
        } else if index == 18 {
            context.setFillColor(CGColor(red: 0.85, green: 0.92, blue: 0.98, alpha: 1))
            context.fill(CGRect(x: 42, y: 220, width: 510, height: 430))
            for row in 0..<12 { line("Editorial column \(page + 1), line \(row + 1): synthetic typography.", font: fonts.serif, size: 12, x: 52, y: 620 - CGFloat(row) * 26, in: context) }
            context.saveGState()
            context.translateBy(x: 570, y: 140); context.rotate(by: .pi / 2)
            line("ROTATED MARGIN TYPE", font: fonts.sans, size: 13, x: 0, y: 0, in: context)
            context.restoreGState()
            context.saveGState(); context.clip(to: CGRect(x: 42, y: 105, width: 220, height: 44))
            line("CLIPPED SYNTHETIC TYPE EXTENDS BEYOND REGION", font: fonts.serif, size: 24, x: 42, y: 120, in: context)
            context.restoreGState()
        } else {
            for column in 0..<2 { for row in 0..<20 {
                let sentence = row % 4 == 0 ? "office affinity efficient ﬁ ﬂ" : "Synthetic serif paragraph and local layout."
                line(sentence, font: fonts.serif, size: row % 5 == 0 ? 14 : 10,
                     x: 42 + CGFloat(column) * 270, y: box.height - 110 - CGFloat(row) * 27, in: context)
            } }
        }
    }

    static func scan(_ index: Int, page: Int, box: CGRect, fonts: Fonts) throws -> CGImage {
        let scale: CGFloat = 150 / 72
        let width = Int((box.width * scale).rounded()), height = Int((box.height * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw CorpusError.invalidOutput("Cannot create bounded scan bitmap")
        }
        context.setFillColor(CGColor(gray: index == 16 ? 0.94 : 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        context.scaleBy(x: scale, y: scale)
        if index == 14 && page == 1 {
            // This is pixel rotation independent of the first page's /Rotate entry.
            context.translateBy(x: box.width / 2, y: box.height / 2)
            context.rotate(by: .pi / 2)
            context.translateBy(x: -box.width / 2, y: -box.height / 2)
        }
        if index == 19 && page == 1 {
            context.translateBy(x: box.width, y: box.height); context.rotate(by: .pi)
        }
        let gray: CGFloat = index == 16 ? 0.60 : 0.06
        line("SYNTHETIC \(names[index])", font: fonts.sans, size: 17, x: 70, y: box.height - 120, in: context, gray: gray)
        let (sample, _) = phrase(index)
        let font = index == 12 ? fonts.japanese : index == 13 ? fonts.arabic : index == 11 ? fonts.serif : fonts.sans
        for row in 0..<10 {
            line(sample, font: font, size: index == 13 ? 19 : index == 11 ? 12 : 15,
                 x: 70, y: box.height - 170 - CGFloat(row) * 34, in: context,
                 rtl: index == 13, width: box.width - 140, gray: gray)
        }
        line("Scan page \(page + 1) / synthetic pixels only", font: fonts.sans, size: 10, x: 70, y: 120, in: context, gray: gray)
        guard let image = context.makeImage() else { throw CorpusError.invalidOutput("Scan bitmap readback") }
        return image
    }

    static func rect(_ coordinates: [Double]) -> CGRect {
        CGRect(x: coordinates[0], y: coordinates[1], width: coordinates[2] - coordinates[0], height: coordinates[3] - coordinates[1])
    }

    // This is a producer sanity check, not the independent T004 oracle.
    static func inspectPDF(_ bytes: Data, pages: Int, embedded: [String]) throws {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              document.numberOfPages == pages else { throw CorpusError.invalidOutput("Native page count") }
        if embedded.isEmpty { return }
        let audit = FontAudit()
        for index in 1...pages {
            guard let page = document.page(at: index), let dictionary = page.dictionary else {
                throw CorpusError.invalidOutput("Native PDF page dictionary")
            }
            var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
                  CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts else {
                throw CorpusError.invalidOutput("Native multilingual page has no font resources")
            }
            CGPDFDictionaryApplyFunction(fonts, { _, object, info in
                guard let info else { return }
                let audit = Unmanaged<FontAudit>.fromOpaque(info).takeUnretainedValue()
                var font: CGPDFDictionaryRef?
                if CGPDFObjectGetValue(object, .dictionary, &font), let font { CorpusNative.recordFont(font, audit: audit) }
            }, Unmanaged.passUnretained(audit).toOpaque())
        }
        for name in embedded where !audit.embedded.contains(name) {
            throw CorpusError.invalidOutput("No embedded font program for actual selected font \(name); do not claim CJK/RTL coverage")
        }
    }

    nonisolated final class FontAudit { var embedded: Set<String> = [] }

    private static func recordFont(_ font: CGPDFDictionaryRef, audit: FontAudit) {
        var base: UnsafePointer<CChar>?
        var descriptor: CGPDFDictionaryRef?
        if CGPDFDictionaryGetName(font, "BaseFont", &base), let base,
           CGPDFDictionaryGetDictionary(font, "FontDescriptor", &descriptor), let descriptor {
            var stream: CGPDFStreamRef?
            let hasProgram = CGPDFDictionaryGetStream(descriptor, "FontFile", &stream) ||
                CGPDFDictionaryGetStream(descriptor, "FontFile2", &stream) ||
                CGPDFDictionaryGetStream(descriptor, "FontFile3", &stream)
            if hasProgram {
                let value = String(cString: base)
                let name = value.split(separator: "+", maxSplits: 1).last.map(String.init) ?? value
                audit.embedded.insert(name)
            }
        }
        var descendants: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(font, "DescendantFonts", &descendants), let descendants {
            for index in 0..<CGPDFArrayGetCount(descendants) {
                var descendant: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(descendants, index, &descendant), let descendant { recordFont(descendant, audit: audit) }
            }
        }
    }

    static func importRecipes(fonts: Fonts) throws -> [CorpusRecipe] {
        let formats = [("png", "public.png", 1), ("jpeg", "public.jpeg", 1),
                       ("tiff", "public.tiff", 2), ("gif", "com.compuserve.gif", 1)]
        return formats.map { ext, type, frames in
            CorpusRecipe(id: "import-\(ext)", path: "raster-import/synthetic.\(ext)", category: "raster-import", pageCount: frames,
                properties: CorpusProperties(documentClass: "raster-import/\(ext)", recipe: "imageio-\(ext)-v1", generator: "imageio-v1",
                    deterministic: false, features: ["synthetic-image-import", "\(frames)-frames"],
                    fonts: [CorpusFont(postScriptName: CTFontCopyPostScriptName(fonts.sans) as String, role: "raster source", embedding: "pixels only")],
                    geometry: [CorpusGeometry(612, 792)], structures: ["pixelDimensions": "1275 x 1650 pixels per frame (150 DPI recipe canvas); geometry is the intended PDF placement in points."],
                    limitations: ["pageCount means image frame count for category raster-import."]),
                text: [CorpusText("SYNTHETIC scan-english", source: "ocr")], outcome: "decodesRasterFrames",
                inspect: { bytes in
                    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(source) == frames else {
                        throw CorpusError.invalidOutput("Raster import frame count")
                    }
                    for index in 0..<frames where CGImageSourceCreateImageAtIndex(source, index, nil) == nil {
                        throw CorpusError.invalidOutput("Raster frame decode")
                    }
                }) {
                    let output = NSMutableData()
                    guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, type as CFString, frames, nil) else {
                        throw CorpusError.invalidOutput("ImageIO destination \(ext)")
                    }
                    for frame in 0..<frames {
                        let image = try scan(10, page: frame, box: CGRect(x: 0, y: 0, width: 612, height: 792), fonts: fonts)
                        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality as String: 0.85] as CFDictionary)
                    }
                    guard CGImageDestinationFinalize(destination) else { throw CorpusError.invalidOutput("ImageIO finalize \(ext)") }
                    return output as Data
                }
        }
    }

    /// Fixed 5x7 bitmap alphabet keeps the *raw* hidden-canary family byte deterministic.
    /// This is image content, independent of Core Text and OS fonts.
    static func canaryImage() throws -> (width: Int, height: Int, bytes: Data) {
        let alphabet: [Character: [String]] = [
            "A": ["01110","10001","10001","11111","10001","10001","10001"],
            "C": ["01111","10000","10000","10000","10000","10000","01111"],
            "N": ["10001","11001","10101","10011","10001","10001","10001"],
            "R": ["11110","10001","10001","11110","10100","10010","10001"],
            "Y": ["10001","10001","01010","00100","00100","00100","00100"],
            "I": ["11111","00100","00100","00100","00100","00100","11111"],
            "M": ["10001","11011","10101","10101","10001","10001","10001"],
            "G": ["01111","10000","10000","10111","10001","10001","01110"],
            "E": ["11111","10000","10000","11110","10000","10000","11111"],
            "7": ["11111","00001","00010","00100","01000","01000","01000"],
            "4": ["00010","00110","01010","10010","11111","00010","00010"],
            "1": ["00100","01100","00100","00100","00100","00100","01110"],
            "_": ["00000","00000","00000","00000","00000","00000","11111"]
        ]
        let message = Array("CANARY_IMAGE_7C41")
        let scale = 3, width = (message.count * 6 + 4) * scale, height = 11 * scale
        var bytes = [UInt8](repeating: 255, count: width * height * 3)
        for (column, character) in message.enumerated() {
            guard let rows = alphabet[character] else { throw CorpusError.invalidRecipe("Missing bitmap canary letter") }
            for (row, pattern) in rows.enumerated() { for (pixel, bit) in pattern.enumerated() where bit == "1" {
                for dy in 0..<scale { for dx in 0..<scale {
                    let x = (column * 6 + pixel + 2) * scale + dx
                    let y = (row + 2) * scale + dy
                    let offset = (y * width + x) * 3
                    bytes[offset] = 12; bytes[offset + 1] = 30; bytes[offset + 2] = 90
                } }
            } }
        }
        return (width, height, Data(bytes))
    }
}
