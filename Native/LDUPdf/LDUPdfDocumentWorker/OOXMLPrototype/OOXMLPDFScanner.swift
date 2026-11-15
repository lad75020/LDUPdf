#if DEBUG
import CoreGraphics
import CoreText
import Foundation
import ImageIO

nonisolated struct OOXMLPDFImage {
    let png: Data, bounds: CGRect
}
nonisolated struct OOXMLPDFRectangle {
    let bounds: CGRect, red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat
}
nonisolated enum OOXMLPDFGraphic {
    case image(OOXMLPDFImage)
    case rectangle(OOXMLPDFRectangle)
    var bounds: CGRect {
        switch self { case .image(let image): image.bounds; case .rectangle(let shape): shape.bounds }
    }
}
nonisolated struct OOXMLPDFScan {
    let graphics: [OOXMLPDFGraphic], textColors: Set<String>
    let actualText: [OOXMLPDFActualText]
    let textShows: [OOXMLPDFTextShow]
}
nonisolated struct OOXMLPDFActualText {
    let text: String, bounds: CGRect
    let showOrdinal: Int
    var selectionBounds: CGRect {
        bounds.insetBy(dx: min(0.1, bounds.width * 0.05), dy: bounds.height * 0.2)
    }
}
nonisolated struct OOXMLPDFTextShow {
    // nil is an unbounded/unknown show, never an empty or zero-width show.
    // These are source font-code advances, not inferred Unicode glyph counts.
    let glyphBounds: [CGRect]?
}

/// This owner and every borrowed PDF handle live only inside the synchronous
/// NativeExecutionLane call. Callbacks neither escape nor initialize PDFium.
/// An operand-count lexer also covers unknown operators and trailing operands;
/// CGPDFScanner alone can silently ignore operators absent from its table.
nonisolated final class OOXMLPDFScanner {
    private struct State {
        var transform = CGAffineTransform.identity
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        var fillAlpha: CGFloat = 1, strokeAlpha: CGFloat = 1
        var fillSpace = CGColorSpaceCreateDeviceGray()
        var fillComponents: [CGFloat] = [0]
        var strokeSpace = CGColorSpaceCreateDeviceGray()
        var renderingIntent: CGColorRenderingIntent = .relativeColorimetric
        var fontSelected = false
        var font: CGPDFDictionaryRef?
        var fontMetrics: FontMetrics?
        var fontSize: CGFloat = 1, characterSpacing: CGFloat = 0, wordSpacing: CGFloat = 0, leading: CGFloat = 0
    }
    private struct FontMetrics {
        let first: Int, widths: [CGFloat], ascent: CGFloat, descent: CGFloat
    }
    private struct MarkedText { let text: String; var bounds: CGRect?; var showOrdinal: Int? }
    private var state = State(), saved: [State] = []
    private var inText = false, rectangle: CGRect?, paints = 0
    private var failure: Error?, graphics: [OOXMLPDFGraphic] = []
    private let box: CGRect, safePoint: () throws -> Void
    private var imageBytes = 0
    private var textColors = Set<String>()
    private var marked: MarkedText?, actualText: [OOXMLPDFActualText] = []
    private var actualTextUnits = 0
    private var textShows: [OOXMLPDFTextShow] = [], sourceCodeCount = 0
    private var standardFontMetrics: [String: FontMetrics] = [:]
    private var textMatrix = CGAffineTransform.identity, lineMatrix = CGAffineTransform.identity
    private var textPositioned = false
    private init(box: CGRect, safePoint: @escaping () throws -> Void) { self.box = box; self.safePoint = safePoint }

    static func inspect(_ page: CGPDFPage, safePoint: () throws -> Void) throws -> OOXMLPDFScan {
        try withoutActuallyEscaping(safePoint) { check in
            let owner = OOXMLPDFScanner(box: page.getBoxRect(.mediaBox), safePoint: check)
            try owner.scan(page)
            return OOXMLPDFScan(graphics: owner.graphics, textColors: owner.textColors, actualText: owner.actualText, textShows: owner.textShows)
        }
    }
    private func scan(_ page: CGPDFPage) throws {
        guard let dictionary = page.dictionary else { throw OperationError(code: .invalidPDF) }
        var contents: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dictionary, "Contents", &contents), let contents else { throw OperationError(code: .fidelityRequiresReview) }
        try OOXMLPDFTokens.check(contents, safePoint: safePoint)
        guard let table = CGPDFOperatorTableCreate() else { throw OperationError(code: .unsupportedContent) }
        defer { CGPDFOperatorTableRelease(table) }
        // Explicit callbacks for the supported subset only. All remaining PDF
        // operators are rejected by the lexer before native scanning begins.
        CGPDFOperatorTableSetCallback(table, "q") { s, p in OOXMLPDFScanner.invoke(s, p, "q") }
        CGPDFOperatorTableSetCallback(table, "Q") { s, p in OOXMLPDFScanner.invoke(s, p, "Q") }
        CGPDFOperatorTableSetCallback(table, "cm") { s, p in OOXMLPDFScanner.invoke(s, p, "cm") }
        CGPDFOperatorTableSetCallback(table, "BT") { s, p in OOXMLPDFScanner.invoke(s, p, "BT") }
        CGPDFOperatorTableSetCallback(table, "ET") { s, p in OOXMLPDFScanner.invoke(s, p, "ET") }
        CGPDFOperatorTableSetCallback(table, "Tr") { s, p in OOXMLPDFScanner.invoke(s, p, "Tr") }
        CGPDFOperatorTableSetCallback(table, "Tf") { s, p in OOXMLPDFScanner.invoke(s, p, "Tf") }
        CGPDFOperatorTableSetCallback(table, "Tm") { s, p in OOXMLPDFScanner.invoke(s, p, "Tm") }
        CGPDFOperatorTableSetCallback(table, "Td") { s, p in OOXMLPDFScanner.invoke(s, p, "Td") }
        CGPDFOperatorTableSetCallback(table, "TD") { s, p in OOXMLPDFScanner.invoke(s, p, "TD") }
        CGPDFOperatorTableSetCallback(table, "T*") { s, p in OOXMLPDFScanner.invoke(s, p, "T*") }
        CGPDFOperatorTableSetCallback(table, "Tc") { s, p in OOXMLPDFScanner.invoke(s, p, "Tc") }
        CGPDFOperatorTableSetCallback(table, "Tw") { s, p in OOXMLPDFScanner.invoke(s, p, "Tw") }
        CGPDFOperatorTableSetCallback(table, "Tz") { s, p in OOXMLPDFScanner.invoke(s, p, "Tz") }
        CGPDFOperatorTableSetCallback(table, "Ts") { s, p in OOXMLPDFScanner.invoke(s, p, "Ts") }
        CGPDFOperatorTableSetCallback(table, "TL") { s, p in OOXMLPDFScanner.invoke(s, p, "TL") }
        CGPDFOperatorTableSetCallback(table, "Tj") { s, p in OOXMLPDFScanner.invoke(s, p, "Tj") }
        CGPDFOperatorTableSetCallback(table, "TJ") { s, p in OOXMLPDFScanner.invoke(s, p, "TJ") }
        CGPDFOperatorTableSetCallback(table, "BDC") { s, p in OOXMLPDFScanner.invoke(s, p, "BDC") }
        CGPDFOperatorTableSetCallback(table, "EMC") { s, p in OOXMLPDFScanner.invoke(s, p, "EMC") }
        CGPDFOperatorTableSetCallback(table, "g") { s, p in OOXMLPDFScanner.invoke(s, p, "g") }
        CGPDFOperatorTableSetCallback(table, "rg") { s, p in OOXMLPDFScanner.invoke(s, p, "rg") }
        CGPDFOperatorTableSetCallback(table, "G") { s, p in OOXMLPDFScanner.invoke(s, p, "G") }
        CGPDFOperatorTableSetCallback(table, "RG") { s, p in OOXMLPDFScanner.invoke(s, p, "RG") }
        CGPDFOperatorTableSetCallback(table, "cs") { s, p in OOXMLPDFScanner.invoke(s, p, "cs") }
        CGPDFOperatorTableSetCallback(table, "CS") { s, p in OOXMLPDFScanner.invoke(s, p, "CS") }
        CGPDFOperatorTableSetCallback(table, "sc") { s, p in OOXMLPDFScanner.invoke(s, p, "sc") }
        CGPDFOperatorTableSetCallback(table, "scn") { s, p in OOXMLPDFScanner.invoke(s, p, "scn") }
        CGPDFOperatorTableSetCallback(table, "SC") { s, p in OOXMLPDFScanner.invoke(s, p, "SC") }
        CGPDFOperatorTableSetCallback(table, "SCN") { s, p in OOXMLPDFScanner.invoke(s, p, "SCN") }
        CGPDFOperatorTableSetCallback(table, "gs") { s, p in OOXMLPDFScanner.invoke(s, p, "gs") }
        CGPDFOperatorTableSetCallback(table, "w") { s, p in OOXMLPDFScanner.invoke(s, p, "w") }
        CGPDFOperatorTableSetCallback(table, "J") { s, p in OOXMLPDFScanner.invoke(s, p, "J") }
        CGPDFOperatorTableSetCallback(table, "j") { s, p in OOXMLPDFScanner.invoke(s, p, "j") }
        CGPDFOperatorTableSetCallback(table, "M") { s, p in OOXMLPDFScanner.invoke(s, p, "M") }
        CGPDFOperatorTableSetCallback(table, "d") { s, p in OOXMLPDFScanner.invoke(s, p, "d") }
        CGPDFOperatorTableSetCallback(table, "i") { s, p in OOXMLPDFScanner.invoke(s, p, "i") }
        CGPDFOperatorTableSetCallback(table, "ri") { s, p in OOXMLPDFScanner.invoke(s, p, "ri") }
        CGPDFOperatorTableSetCallback(table, "re") { s, p in OOXMLPDFScanner.invoke(s, p, "re") }
        CGPDFOperatorTableSetCallback(table, "f") { s, p in OOXMLPDFScanner.invoke(s, p, "f") }
        CGPDFOperatorTableSetCallback(table, "f*") { s, p in OOXMLPDFScanner.invoke(s, p, "f*") }
        CGPDFOperatorTableSetCallback(table, "F") { s, p in OOXMLPDFScanner.invoke(s, p, "F") }
        CGPDFOperatorTableSetCallback(table, "n") { s, p in OOXMLPDFScanner.invoke(s, p, "n") }
        CGPDFOperatorTableSetCallback(table, "Do") { s, p in OOXMLPDFScanner.invoke(s, p, "Do") }
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        let success = CGPDFScannerScan(scanner)
        if let failure { throw failure }
        guard success, saved.isEmpty, !inText, rectangle == nil, marked == nil else { throw OperationError(code: .unsupportedContent) }
    }
    private static func invoke(_ scanner: CGPDFScannerRef, _ info: UnsafeMutableRawPointer?, _ op: String) {
        guard let info else { CGPDFScannerStop(scanner); return }
        let owner = Unmanaged<OOXMLPDFScanner>.fromOpaque(info).takeUnretainedValue()
        do {
            try owner.safePoint(); try owner.apply(op, scanner)
            var extra: CGPDFObjectRef?
            guard !CGPDFScannerPopObject(scanner, &extra) else { throw OperationError(code: .unsupportedContent) }
        } catch { owner.failure = error; CGPDFScannerStop(scanner) }
    }
    private func number(_ scanner: CGPDFScannerRef) throws -> CGFloat {
        var value: CGPDFReal = 0
        guard CGPDFScannerPopNumber(scanner, &value), value.isFinite, abs(value) <= 100_000_000 else { throw OperationError(code: .unsupportedContent) }
        return CGFloat(value)
    }
    private func numbers(_ count: Int, _ scanner: CGPDFScannerRef) throws -> [CGFloat] {
        Array(try (0..<count).map { _ in try number(scanner) }.reversed())
    }
    private func name(_ scanner: CGPDFScannerRef) throws -> String {
        var pointer: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(scanner, &pointer), let pointer else { throw OperationError(code: .unsupportedContent) }
        return String(cString: pointer)
    }
    private func resource(_ scanner: CGPDFScannerRef, _ category: String, _ key: String) throws -> CGPDFObjectRef {
        guard let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), category, key) else { throw OperationError(code: .unsupportedContent) }
        return object
    }
    private func bounded(_ rect: CGRect) throws -> CGRect {
        guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite), rect.width > 0, rect.height > 0,
              box.insetBy(dx: -0.01, dy: -0.01).contains(rect) else { throw OperationError(code: .fidelityRequiresReview) }
        return rect
    }
    private func apply(_ op: String, _ s: CGPDFScannerRef) throws {
        switch op {
        case "q":
            guard !inText, marked == nil, saved.count < 32 else { throw OperationError(code: .unsupportedContent) }
            saved.append(state)
        case "Q":
            guard !inText, marked == nil, let previous = saved.popLast() else { throw OperationError(code: .unsupportedContent) }; state = previous
        case "cm":
            let v = try numbers(6, s)
            guard !inText, marked == nil, v[0] > 0, v[3] > 0, v[1] == 0, v[2] == 0 else { throw OperationError(code: .fidelityRequiresReview) }
            state.transform = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(state.transform)
            guard [state.transform.a, state.transform.d, state.transform.tx, state.transform.ty].allSatisfy({ $0.isFinite && abs($0) <= 100_000_000 }) else { throw OperationError(code: .resourceLimit) }
        case "BT":
            guard !inText, rectangle == nil else { throw OperationError(code: .unsupportedContent) }; inText = true
            textMatrix = .identity; lineMatrix = .identity; textPositioned = false
        case "ET":
            guard inText else { throw OperationError(code: .unsupportedContent) }; inText = false
        case "Tr":
            // Tr=0 is ordinary filled, visible text. Modes 1...7 need stroke,
            // hidden-text or clipping support and MUST NOT become acceptance.
            var mode = 0
            guard CGPDFScannerPopInteger(s, &mode) else { throw OperationError(code: .unsupportedContent) }
            guard mode == 0 else { throw OperationError(code: .fidelityRequiresReview) }
        case "Tf":
            let size = try number(s), key = try name(s)
            var font: CGPDFDictionaryRef?
            let object = try resource(s, "Font", key)
            guard size >= 1, size <= 144, CGPDFObjectGetValue(object, .dictionary, &font), let font else { throw OperationError(code: .unsupportedContent) }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(font, "Subtype", &subtype), let subtype,
                  ["Type0", "TrueType", "Type1"].contains(String(cString: subtype)) else { throw OperationError(code: .fidelityRequiresReview) }
            state.fontSelected = true
            state.font = font; state.fontSize = size
            state.fontMetrics = metrics(font, subtype: String(cString: subtype))
        case "Tm":
            let v = try numbers(6, s)
            guard inText, v[0] > 0, v[3] > 0, v[1] == 0, v[2] == 0 else { throw OperationError(code: .fidelityRequiresReview) }
            textMatrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            lineMatrix = textMatrix; textPositioned = true
        case "Td", "TD":
            let v = try numbers(2, s); guard inText else { throw OperationError(code: .unsupportedContent) }
            if op == "TD" { state.leading = -v[1] }
            lineMatrix = lineMatrix.translatedBy(x: v[0], y: v[1]); textMatrix = lineMatrix; textPositioned = true
        case "T*":
            guard inText else { throw OperationError(code: .unsupportedContent) }
            lineMatrix = lineMatrix.translatedBy(x: 0, y: -state.leading); textMatrix = lineMatrix; textPositioned = true
        case "Tc", "Tw", "Ts", "Tz", "TL":
            let value = try number(s)
            switch op {
            // Native character/selection geometry includes these exact values,
            // including Core Text's -0.0002 Tc. Do not round them to zero. Office
            // flow reconstruction discloses the loss of exact PDF spacing.
            case "Tc": state.characterSpacing = value
            case "Tw": state.wordSpacing = value
            case "TL": state.leading = value
            default: guard value == (op == "Tz" ? 100 : 0) else { throw OperationError(code: .fidelityRequiresReview) }
            }
        case "Tj", "TJ":
            guard inText, state.fontSelected, state.fillAlpha == 1,
                  min(state.red, state.green, state.blue) < 0.95 else { throw OperationError(code: .fidelityRequiresReview) }
            if op == "Tj" {
                var string: CGPDFStringRef?
                guard CGPDFScannerPopString(s, &string), let string, CGPDFStringGetLength(string) <= 80_000 else { throw OperationError(code: .unsupportedContent) }
                if var span = marked {
                    guard span.bounds == nil, textPositioned else { throw OperationError(code: .fidelityRequiresReview) }
                    span.bounds = try markedBounds(string); span.showOrdinal = textShows.count; marked = span
                }
                textShows.append(OOXMLPDFTextShow(glyphBounds: try textBounds(string)))
            } else {
                guard marked == nil else { throw OperationError(code: .fidelityRequiresReview) }
                var array: CGPDFArrayRef?
                guard CGPDFScannerPopArray(s, &array), let array, CGPDFArrayGetCount(array) <= 40_000 else { throw OperationError(code: .unsupportedContent) }
                var bounds: [CGRect] = [], modeled = true
                for index in 0..<CGPDFArrayGetCount(array) {
                    var object: CGPDFObjectRef?, string: CGPDFStringRef?, value: CGPDFReal = 0
                    guard CGPDFArrayGetObject(array, index, &object), let object else { throw OperationError(code: .unsupportedContent) }
                    if CGPDFObjectGetType(object) == .string {
                        guard CGPDFObjectGetValue(object, .string, &string), let string, CGPDFStringGetLength(string) <= 80_000 else { throw OperationError(code: .unsupportedContent) }
                        if let next = try textBounds(string) { bounds.append(contentsOf: next) } else { modeled = false }
                    } else {
                        guard CGPDFObjectGetValue(object, .real, &value) || CGPDFArrayGetNumber(array, index, &value), value.isFinite, abs(value) <= 100_000 else { throw OperationError(code: .unsupportedContent) }
                        // TJ numbers translate the current text matrix; they
                        // neither reset it nor change the text-line matrix.
                        textMatrix = textMatrix.translatedBy(x: -CGFloat(value) / 1000 * state.fontSize, y: 0)
                        // An unmodeled font may also have an unknown writing
                        // mode. A numeric-only TJ must not leave a falsely
                        // known horizontal position for a later font switch.
                        if state.fontMetrics == nil { textPositioned = false }
                    }
                }
                textShows.append(OOXMLPDFTextShow(glyphBounds: modeled ? bounds : nil))
            }
            textColors.insert([state.red, state.green, state.blue].map { String(format: "%02X", Int(($0 * 255).rounded())) }.joined())
            paints += 1
        case "BDC":
            guard !inText, marked == nil, rectangle == nil else { throw OperationError(code: .unsupportedContent) }
            var dictionary: CGPDFDictionaryRef?, value: CGPDFStringRef?
            guard CGPDFScannerPopDictionary(s, &dictionary), let dictionary else { throw OperationError(code: .unsupportedContent) }
            let tag = try name(s)
            guard tag == "Span", CGPDFDictionaryGetCount(dictionary) == 1 else { throw OperationError(code: .fidelityRequiresReview) }
            guard CGPDFDictionaryGetString(dictionary, "ActualText", &value), let value,
                  CGPDFStringGetLength(value) <= 4096, let decoded = CGPDFStringCopyTextString(value) else { throw OperationError(code: .unsupportedContent) }
            let text = decoded as String
            guard !text.isEmpty, text.unicodeScalars.allSatisfy({ $0.value >= 32 && ![0xfffd, 0xfffe, 0xffff].contains($0.value) }) else { throw OperationError(code: .fidelityRequiresReview) }
            marked = MarkedText(text: text)
        case "EMC":
            guard !inText, let span = marked else { throw OperationError(code: .unsupportedContent) }
            guard let bounds = span.bounds, let showOrdinal = span.showOrdinal else { throw OperationError(code: .fidelityRequiresReview) }
            actualTextUnits += span.text.utf16.count
            guard actualTextUnits <= 20_000 else { throw OperationError(code: .resourceLimit) }
            actualText.append(OOXMLPDFActualText(text: span.text, bounds: bounds, showOrdinal: showOrdinal)); marked = nil
        case "cs", "CS":
            let key = try name(s)
            let space: CGColorSpace
            if key == "DeviceRGB" { space = CGColorSpaceCreateDeviceRGB() }
            else if key == "DeviceGray" { space = CGColorSpaceCreateDeviceGray() }
            else if key == "DeviceCMYK" { throw OperationError(code: .fidelityRequiresReview) }
            else { space = try colorSpace(resource(s, "ColorSpace", key)) }
            if op == "cs" {
                state.fillSpace = space
                // cs also selects the new space's initial color. The admitted
                // gray/RGB spaces have default components of zero; retaining
                // the preceding rg/sc color would repaint subsequent fills.
                try fillColor(Array(repeating: 0, count: space.numberOfComponents), space: space)
            } else { state.strokeSpace = space }
        case "g", "rg", "G", "RG", "sc", "scn", "SC", "SCN":
            let fill = ["g", "rg", "sc", "scn"].contains(op)
            if op == "g" { state.fillSpace = CGColorSpaceCreateDeviceGray() }
            if op == "rg" { state.fillSpace = CGColorSpaceCreateDeviceRGB() }
            if op == "G" { state.strokeSpace = CGColorSpaceCreateDeviceGray() }
            if op == "RG" { state.strokeSpace = CGColorSpaceCreateDeviceRGB() }
            let space = fill ? state.fillSpace : state.strokeSpace, count = space.numberOfComponents
            let v = try numbers(count, s)
            guard v.allSatisfy({ (0...1).contains($0) }) else { throw OperationError(code: .unsupportedContent) }
            if fill {
                try fillColor(v, space: space)
            }
        case "gs": try applyState(try resource(s, "ExtGState", name(s)))
        case "w", "J", "j", "M", "i":
            // Stroke paint operators are still refused. Validate their harmless
            // state settings exactly instead of treating them as painted paths.
            let value: CGFloat
            if op == "J" || op == "j" {
                var integer = 0
                guard CGPDFScannerPopInteger(s, &integer) else { throw OperationError(code: .unsupportedContent) }
                value = CGFloat(integer)
            } else { value = try number(s) }
            let valid: Bool
            switch op {
            case "J", "j": valid = value.rounded() == value && (0...2).contains(value)
            case "M": valid = (1...1000).contains(value)
            default: valid = (0...100).contains(value)
            }
            guard valid else { throw OperationError(code: .unsupportedContent) }
        case "d":
            let phase = try number(s); var dash: CGPDFArrayRef?
            guard phase >= 0, CGPDFScannerPopArray(s, &dash), let dash, CGPDFArrayGetCount(dash) <= 32 else { throw OperationError(code: .unsupportedContent) }
            var sum: CGPDFReal = 0
            for index in 0..<CGPDFArrayGetCount(dash) {
                var value: CGPDFReal = 0
                guard CGPDFArrayGetNumber(dash, index, &value), value.isFinite, value >= 0, value <= 10000 else { throw OperationError(code: .unsupportedContent) }
                sum += value
            }
            guard CGPDFArrayGetCount(dash) == 0 || sum > 0 else { throw OperationError(code: .unsupportedContent) }
        case "ri":
            state.renderingIntent = try renderingIntent(name(s))
            // Intent is applied when painting, even if color was selected first.
            // Recompute from PDF components, not an already converted sRGB value.
            try fillColor(state.fillComponents, space: state.fillSpace)
        case "re":
            let v = try numbers(4, s)
            guard !inText, marked == nil, rectangle == nil, v[2] > 0, v[3] > 0 else { throw OperationError(code: .fidelityRequiresReview) }
            rectangle = try bounded(CGRect(x: v[0], y: v[1], width: v[2], height: v[3]).applying(state.transform))
        case "f", "F", "f*":
            guard !inText, let rect = rectangle else { throw OperationError(code: .fidelityRequiresReview) }
            graphics.append(.rectangle(OOXMLPDFRectangle(bounds: rect, red: state.red, green: state.green, blue: state.blue, alpha: state.fillAlpha)))
            rectangle = nil; paints += 1
        case "n":
            guard !inText else { throw OperationError(code: .unsupportedContent) }; rectangle = nil
        case "Do":
            guard !inText, marked == nil, rectangle == nil, state.fillAlpha == 1 else { throw OperationError(code: .fidelityRequiresReview) }
            let object = try resource(s, "XObject", name(s))
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream else { throw OperationError(code: .unsupportedContent) }
            let bounds = try bounded(CGRect(x: 0, y: 0, width: 1, height: 1).applying(state.transform))
            let png = try image(stream, scanner: s)
            imageBytes += png.count
            guard imageBytes <= OOXMLPackage.maxExpandedBytes else { throw OperationError(code: .resourceLimit) }
            graphics.append(.image(OOXMLPDFImage(png: png, bounds: bounds))); paints += 1
        default: throw OperationError(code: .fidelityRequiresReview)
        }
        guard paints <= 1024, graphics.count <= 64 else { throw OperationError(code: .resourceLimit) }
    }
    /// Model every source show, including ordinary text. Simple-font PDF codes
    /// index Widths directly, independently of ToUnicode, ligatures or UTF-16.
    /// A missing model poisons the position until a new Tm/Td/T* establishes it;
    /// it is retained as unknown so a later ActualText span cannot consume it.
    private func textBounds(_ string: CGPDFStringRef) throws -> [CGRect]? {
        let count = CGPDFStringGetLength(string)
        sourceCodeCount += count
        guard sourceCodeCount <= 80_000 else { throw OperationError(code: .resourceLimit) }
        if count == 0 { return [] }
        guard textPositioned, let metrics = state.fontMetrics, let bytes = CGPDFStringGetBytePtr(string) else {
            textPositioned = false; return nil
        }
        var result: [CGRect] = []
        for index in 0..<count {
            if index % 256 == 0 { try safePoint() }
            let code = Int(bytes[index])
            guard code >= metrics.first, code - metrics.first < metrics.widths.count else { textPositioned = false; return nil }
            let width = metrics.widths[code - metrics.first] / 1000 * state.fontSize
            let advance = width + state.characterSpacing + (code == 32 ? state.wordSpacing : 0)
            guard width > 0, advance.isFinite, advance > 0 else { textPositioned = false; return nil }
            // Positive tracking/word spacing may enlarge the selectable native
            // advance box. Negative tracking must never shrink away the glyph.
            let rect = CGRect(x: 0, y: metrics.descent / 1000 * state.fontSize, width: max(width, advance),
                              height: (metrics.ascent - metrics.descent) / 1000 * state.fontSize)
                .applying(textMatrix).applying(state.transform)
            guard !rect.isEmpty, [rect.minX, rect.minY, rect.maxX, rect.maxY].allSatisfy({ $0.isFinite && abs($0) <= 100_000_000 }) else {
                textPositioned = false; return nil
            }
            result.append(rect)
            textMatrix = textMatrix.translatedBy(x: advance, y: 0)
        }
        return result
    }

    private func metrics(_ font: CGPDFDictionaryRef, subtype: String) -> FontMetrics? {
        guard ["TrueType", "Type1"].contains(subtype) else { return nil }
        var object: CGPDFObjectRef?, widths: CGPDFArrayRef?, descriptor: CGPDFDictionaryRef?, first = 0
        if CGPDFDictionaryGetObject(font, "Widths", &object) {
            var ascent: CGPDFReal = 0, descent: CGPDFReal = 0
            guard CGPDFDictionaryGetInteger(font, "FirstChar", &first), (0...255).contains(first),
                  CGPDFDictionaryGetArray(font, "Widths", &widths), let widths,
                  (1...(256 - first)).contains(CGPDFArrayGetCount(widths)),
                  CGPDFDictionaryGetDictionary(font, "FontDescriptor", &descriptor), let descriptor,
                  CGPDFDictionaryGetNumber(descriptor, "Ascent", &ascent), CGPDFDictionaryGetNumber(descriptor, "Descent", &descent),
                  ascent.isFinite, descent.isFinite, ascent > descent, (0...10000).contains(ascent), (-10000...0).contains(descent) else { return nil }
            var values: [CGFloat] = []
            for index in 0..<CGPDFArrayGetCount(widths) {
                var value: CGPDFReal = 0
                guard CGPDFArrayGetNumber(widths, index, &value), value.isFinite, (0...10000).contains(value) else { return nil }
                values.append(CGFloat(value))
            }
            return FontMetrics(first: first, widths: values, ascent: CGFloat(ascent), descent: CGFloat(descent))
        }
        // The required raw-PDF Helvetica header has no Widths/FontDescriptor.
        // Admit a narrowly known standard-14 Latin face, explicit WinAnsi and
        // ASCII codes only. Never decode an arbitrary font as PDFDocEncoding or
        // infer its glyph identities from an extracted UTF-16 string.
        var name: UnsafePointer<CChar>?, encoding: UnsafePointer<CChar>?
        guard subtype == "Type1", !CGPDFDictionaryGetObject(font, "FontDescriptor", &object),
              !CGPDFDictionaryGetObject(font, "ToUnicode", &object),
              CGPDFDictionaryGetName(font, "BaseFont", &name), let name,
              CGPDFDictionaryGetName(font, "Encoding", &encoding), let encoding, String(cString: encoding) == "WinAnsiEncoding" else { return nil }
        let base = String(cString: name)
        guard ["Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique",
               "Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic",
               "Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique"].contains(base) else { return nil }
        if let cached = standardFontMetrics[base] { return cached }
        let native = CTFontCreateWithName(base as CFString, 1000, nil)
        guard CTFontCopyPostScriptName(native) as String == base else { return nil }
        let ascent = CTFontGetAscent(native), descent = -CTFontGetDescent(native)
        guard ascent.isFinite, descent.isFinite, ascent > descent, ascent > 0, descent <= 0 else { return nil }
        var values: [CGFloat] = []
        for code in 32...126 {
            var character = UniChar(code), glyph: CGGlyph = 0, advance = CGSize.zero
            guard CTFontGetGlyphsForCharacters(native, &character, &glyph, 1), glyph != 0 else { return nil }
            _ = CTFontGetAdvancesForGlyphs(native, .horizontal, &glyph, &advance, 1)
            // Standard-14 PDF advance widths are integer thousandths of an em.
            let width = advance.width.rounded()
            guard width.isFinite, width > 0, width <= 10000 else { return nil }
            values.append(width)
        }
        let result = FontMetrics(first: 32, widths: values, ascent: ascent, descent: descent)
        standardFontMetrics[base] = result
        return result
    }

    /// A bounded ActualText span covers one simple-font text show. Derive its
    /// selection rectangle from the PDF's own widths/metrics and text matrix,
    /// never from UTF-16 length or an assumed installed-font glyph count.
    private func markedBounds(_ string: CGPDFStringRef) throws -> CGRect {
        guard let font = state.font, let bytes = CGPDFStringGetBytePtr(string),
              (1...32).contains(CGPDFStringGetLength(string)) else { throw OperationError(code: .fidelityRequiresReview) }
        var subtype: UnsafePointer<CChar>?, first = 0, widths: CGPDFArrayRef?, descriptor: CGPDFDictionaryRef?
        var ascent: CGPDFReal = 0, descent: CGPDFReal = 0
        guard CGPDFDictionaryGetName(font, "Subtype", &subtype), let subtype, ["TrueType", "Type1"].contains(String(cString: subtype)),
              CGPDFDictionaryGetInteger(font, "FirstChar", &first), (0...255).contains(first),
              CGPDFDictionaryGetArray(font, "Widths", &widths), let widths, CGPDFArrayGetCount(widths) <= 256,
              CGPDFDictionaryGetDictionary(font, "FontDescriptor", &descriptor), let descriptor,
              CGPDFDictionaryGetNumber(descriptor, "Ascent", &ascent), CGPDFDictionaryGetNumber(descriptor, "Descent", &descent),
              ascent.isFinite, descent.isFinite, ascent > descent, (0...10000).contains(ascent), (-10000...0).contains(descent) else { throw OperationError(code: .fidelityRequiresReview) }
        var advance: CGFloat = 0
        for index in 0..<CGPDFStringGetLength(string) {
            let code = Int(bytes[index]); var width: CGPDFReal = 0
            guard code >= first, code - first < CGPDFArrayGetCount(widths),
                  CGPDFArrayGetNumber(widths, code - first, &width), width.isFinite, width > 0, width <= 10000 else { throw OperationError(code: .fidelityRequiresReview) }
            advance += CGFloat(width) / 1000 * state.fontSize + state.characterSpacing + (code == 32 ? state.wordSpacing : 0)
        }
        guard advance.isFinite, advance > 0 else { throw OperationError(code: .fidelityRequiresReview) }
        let rect = CGRect(x: 0, y: CGFloat(descent) / 1000 * state.fontSize, width: advance,
                          height: CGFloat(ascent - descent) / 1000 * state.fontSize)
        return try bounded(rect.applying(textMatrix).applying(state.transform))
    }
    private func fillColor(_ components: [CGFloat], space: CGColorSpace) throws {
        guard let color = CGColor(colorSpace: space, components: components + [1])?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: state.renderingIntent, options: nil),
              let rgb = color.components, rgb.count == 4, rgb.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { throw OperationError(code: .fidelityRequiresReview) }
        state.red = rgb[0]; state.green = rgb[1]; state.blue = rgb[2]
        state.fillComponents = components
    }
    private func renderingIntent(_ name: String) throws -> CGColorRenderingIntent {
        switch name {
        case "RelativeColorimetric": return .relativeColorimetric
        case "Perceptual": return .perceptual
        default: throw OperationError(code: .fidelityRequiresReview)
        }
    }
    private func colorSpace(_ object: CGPDFObjectRef, scanner: CGPDFScannerRef? = nil) throws -> CGColorSpace {
        var name: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(object, .name, &name), let name {
            switch String(cString: name) {
            case "DeviceRGB": return CGColorSpaceCreateDeviceRGB()
            case "DeviceGray": return CGColorSpaceCreateDeviceGray()
            case "DeviceCMYK": throw OperationError(code: .fidelityRequiresReview)
            default:
                guard let scanner else { throw OperationError(code: .fidelityRequiresReview) }
                return try colorSpace(resource(scanner, "ColorSpace", String(cString: name)))
            }
        }
        // No Indexed/DeviceN/Separation/Pattern functions. An actual local ICC
        // RGB/gray profile can be interpreted by Core Graphics, with conversion
        // to sRGB explicitly disclosed in the export's review properties.
        var array: CGPDFArrayRef?, profile: CGPDFStreamRef?
        guard CGPDFObjectGetValue(object, .array, &array), let array, CGPDFArrayGetCount(array) == 2,
              CGPDFArrayGetName(array, 0, &name), let name, String(cString: name) == "ICCBased",
              CGPDFArrayGetStream(array, 1, &profile), let profile, let dictionary = CGPDFStreamGetDictionary(profile) else { throw OperationError(code: .fidelityRequiresReview) }
        var count = 0
        guard CGPDFDictionaryGetInteger(dictionary, "N", &count), [1, 3].contains(count) else { throw OperationError(code: .fidelityRequiresReview) }
        // Nondefault ICC ranges change both initial colors and image sample
        // interpretation. This bounded adapter only models the default [0,1].
        var rangeObject: CGPDFObjectRef?, ranges: CGPDFArrayRef?
        if CGPDFDictionaryGetObject(dictionary, "Range", &rangeObject) {
            guard CGPDFDictionaryGetArray(dictionary, "Range", &ranges), let ranges,
                  CGPDFArrayGetCount(ranges) == count * 2 else { throw OperationError(code: .fidelityRequiresReview) }
            for index in 0..<(count * 2) {
                var value: CGPDFReal = 0
                guard CGPDFArrayGetNumber(ranges, index, &value), value == CGFloat(index % 2) else { throw OperationError(code: .fidelityRequiresReview) }
            }
        }
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(profile, &format), format == .raw, CFDataGetLength(data) <= 64 * 1024,
              let space = CGColorSpace(iccData: data), space.numberOfComponents == count,
              [CGColorSpaceModel.rgb, .monochrome].contains(space.model) else { throw OperationError(code: .fidelityRequiresReview) }
        return space
    }
    private func applyState(_ object: CGPDFObjectRef) throws {
        var dictionary: CGPDFDictionaryRef?
        guard CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary else { throw OperationError(code: .unsupportedContent) }
        var keys = Set<String>()
        withUnsafeMutablePointer(to: &keys) { pointer in
            CGPDFDictionaryApplyFunction(dictionary, { key, _, p in p?.assumingMemoryBound(to: Set<String>.self).pointee.insert(String(cString: key)) }, pointer)
        }
        guard keys.isSubset(of: ["Type", "ca", "CA", "BM", "SMask", "AIS"]) else { throw OperationError(code: .fidelityRequiresReview) }
        if keys.contains("Type") {
            var type: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, "Type", &type), let type, String(cString: type) == "ExtGState" else { throw OperationError(code: .unsupportedContent) }
        }
        for key in ["ca", "CA"] where keys.contains(key) {
            var alpha: CGPDFReal = 0
            guard CGPDFDictionaryGetNumber(dictionary, key, &alpha), alpha.isFinite, alpha > 0, alpha <= 1 else { throw OperationError(code: .fidelityRequiresReview) }
            if key == "ca" { state.fillAlpha = CGFloat(alpha) } else { state.strokeAlpha = CGFloat(alpha) }
        }
        for (key, accepted) in [("BM", ["Normal", "Compatible"]), ("SMask", ["None"])] where keys.contains(key) {
            var name: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, key, &name), let name, accepted.contains(String(cString: name)) else { throw OperationError(code: .fidelityRequiresReview) }
        }
        if keys.contains("AIS") {
            var value: CGPDFBoolean = 0
            guard CGPDFDictionaryGetBoolean(dictionary, "AIS", &value), value == 0 else { throw OperationError(code: .fidelityRequiresReview) }
        }
    }
    private func image(_ stream: CGPDFStreamRef, scanner: CGPDFScannerRef) throws -> Data {
        let decoded = try decodeImage(stream, scanner: scanner, softMaskAllowed: true)
        // PNG profile tagging alone cannot retain an image dictionary's Intent
        // override. Materialize the declared source profile AND painting intent
        // into sRGB pixels before serialization, as the review report promises.
        guard let dictionary = CGPDFStreamGetDictionary(stream) else { throw OperationError(code: .unsupportedContent) }
        let converted = try sRGBImage(decoded, intent: imageRenderingIntent(dictionary))
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw OperationError(code: .verificationFailed) }
        CGImageDestinationAddImage(destination, converted, nil)
        guard CGImageDestinationFinalize(destination), data.length <= OOXMLPackage.maxEntryBytes else { throw OperationError(code: .resourceLimit) }
        try safePoint(); return data as Data
    }
    private func imageRenderingIntent(_ dictionary: CGPDFDictionaryRef) throws -> CGColorRenderingIntent {
        var object: CGPDFObjectRef?, name: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetObject(dictionary, "Intent", &object) else { return state.renderingIntent }
        guard CGPDFDictionaryGetName(dictionary, "Intent", &name), let name else { throw OperationError(code: .unsupportedContent) }
        return try renderingIntent(String(cString: name))
    }
    private func sRGBImage(_ image: CGImage, intent: CGColorRenderingIntent) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw OperationError(code: .verificationFailed) }
        context.setRenderingIntent(intent)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        guard let result = context.makeImage() else { throw OperationError(code: .verificationFailed) }
        return result
    }
    private func decodeImage(_ stream: CGPDFStreamRef, scanner: CGPDFScannerRef, softMaskAllowed: Bool) throws -> CGImage {
        guard let dictionary = CGPDFStreamGetDictionary(stream) else { throw OperationError(code: .unsupportedContent) }
        var subtype: UnsafePointer<CChar>?, width = 0, height = 0, bits = 0, spaceObject: CGPDFObjectRef?
        guard CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image" else { throw OperationError(code: .fidelityRequiresReview) }
        guard CGPDFDictionaryGetInteger(dictionary, "Width", &width), CGPDFDictionaryGetInteger(dictionary, "Height", &height),
              width > 0, height > 0, width <= 4096, height <= 4096, width * height <= 4_000_000 else { throw OperationError(code: .resourceLimit) }
        var ignored: CGPDFObjectRef?
        for key in ["Mask", "Alternates", "OPI", "Metadata", "Matte"] {
            if CGPDFDictionaryGetObject(dictionary, key, &ignored) { throw OperationError(code: .fidelityRequiresReview) }
        }
        var imageMask: CGPDFBoolean = 0
        if CGPDFDictionaryGetObject(dictionary, "ImageMask", &ignored) {
            guard CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &imageMask), imageMask == 0 else { throw OperationError(code: .fidelityRequiresReview) }
        }
        guard CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bits), bits == 8,
              CGPDFDictionaryGetObject(dictionary, "ColorSpace", &spaceObject), let spaceObject else { throw OperationError(code: .fidelityRequiresReview) }
        let space = try colorSpace(spaceObject, scanner: scanner), channels = space.numberOfComponents
        let imageIntent = try imageRenderingIntent(dictionary)
        var decode: CGPDFArrayRef?
        if CGPDFDictionaryGetObject(dictionary, "Decode", &ignored) {
            guard CGPDFDictionaryGetArray(dictionary, "Decode", &decode), let decode, CGPDFArrayGetCount(decode) == channels * 2 else { throw OperationError(code: .fidelityRequiresReview) }
            for i in 0..<(channels * 2) {
                var value: CGPDFReal = 0
                guard CGPDFArrayGetNumber(decode, i, &value), value == CGFloat(i % 2) else { throw OperationError(code: .fidelityRequiresReview) }
            }
        }
        var format = CGPDFDataFormat.raw
        guard let copied = CGPDFStreamCopyData(stream, &format) else { throw OperationError(code: .unsupportedContent) }
        let bytes = copied as Data
        guard bytes.count <= 16 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
        let decoded: CGImage
        if format == .jpegEncoded {
            // A standalone JPEG's embedded/default profile does not override
            // the PDF image's ColorSpace. Decode its samples, then retag those
            // samples with the PDF-declared compatible gray/RGB space. PNG
            // serialization retains that profile for appearance conversion.
            var parameters: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(dictionary, "DecodeParms", &parameters), let parameters,
               CGPDFObjectGetType(parameters) != .null { throw OperationError(code: .fidelityRequiresReview) }
            guard let provider = CGDataProvider(data: copied),
                  let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: false, intent: imageIntent) else { throw OperationError(code: .unsupportedContent) }
            guard jpeg.width == width, jpeg.height == height else { throw OperationError(code: .unsupportedContent) }
            guard jpeg.bitsPerComponent == 8, jpeg.colorSpace?.numberOfComponents == channels,
                  jpeg.colorSpace?.model == space.model,
                  [CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(jpeg.alphaInfo),
                  let retagged = jpeg.copy(colorSpace: space) else { throw OperationError(code: .fidelityRequiresReview) }
            decoded = retagged
        } else {
            guard format == .raw, bytes.count == width * height * channels,
                  let provider = CGDataProvider(data: copied),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: channels * 8,
                    bytesPerRow: width * channels, space: space,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: imageIntent) else { throw OperationError(code: .unsupportedContent) }
            decoded = image
        }
        guard CGPDFDictionaryGetObject(dictionary, "SMask", &ignored) else { return decoded }
        var mask: CGPDFStreamRef?
        guard softMaskAllowed, CGPDFDictionaryGetStream(dictionary, "SMask", &mask), let mask else { throw OperationError(code: .fidelityRequiresReview) }
        let alpha = try decodeImage(mask, scanner: scanner, softMaskAllowed: false)
        guard alpha.width == width, alpha.height == height, alpha.colorSpace?.model == .monochrome else { throw OperationError(code: .fidelityRequiresReview) }
        var gray = [UInt8](repeating: 0, count: width * height), rgba = [UInt8](repeating: 0, count: width * height * 4)
        try gray.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw OperationError(code: .verificationFailed) }
            context.draw(alpha, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        }
        try rgba.withUnsafeMutableBytes { raw in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw OperationError(code: .verificationFailed) }
            context.setRenderingIntent(imageIntent)
            context.interpolationQuality = .none
            context.draw(decoded, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        }
        for pixel in gray.indices {
            if pixel % 4096 == 0 { try safePoint() }
            for component in 0..<3 { rgba[pixel * 4 + component] = UInt8((Int(rgba[pixel * 4 + component]) * Int(gray[pixel]) + 127) / 255) }
            rgba[pixel * 4 + 3] = gray[pixel]
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let combined = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw OperationError(code: .verificationFailed) }
        return combined
    }
}

/// A lexical preflight, not a second PDF parser: CGPDFScanner checks operand
/// types/resources. Strings, names, arrays, comments and hex data are skipped as
/// objects, so operator-looking bytes in a string cannot authorize an operator.
private nonisolated struct OOXMLPDFTokens {
    private static let arity: [String: Set<Int>] = [
        "q": [0], "Q": [0], "cm": [6], "BT": [0], "ET": [0], "Tr": [1], "Tf": [2], "Tm": [6], "Td": [2], "TD": [2], "T*": [0],
        "Tc": [1], "Tw": [1], "Tz": [1], "Ts": [1], "TL": [1], "Tj": [1], "TJ": [1], "g": [1], "G": [1], "rg": [3], "RG": [3],
        "cs": [1], "CS": [1], "sc": [1, 3], "scn": [1, 3], "SC": [1, 3], "SCN": [1, 3], "gs": [1], "re": [4], "f": [0], "F": [0], "f*": [0], "n": [0], "Do": [1],
        "w": [1], "J": [1], "j": [1], "M": [1], "d": [2], "i": [1], "ri": [1], "BDC": [2], "EMC": [0]]
    private var bytes: [UInt8], index = 0
    static func check(_ contents: CGPDFObjectRef, safePoint: () throws -> Void) throws {
        var streams: [CGPDFStreamRef] = [], array: CGPDFArrayRef?, stream: CGPDFStreamRef?
        if CGPDFObjectGetValue(contents, .stream, &stream), let stream { streams.append(stream) }
        else if CGPDFObjectGetValue(contents, .array, &array), let array {
            guard CGPDFArrayGetCount(array) <= 32 else { throw OperationError(code: .resourceLimit) }
            for i in 0..<CGPDFArrayGetCount(array) {
                var stream: CGPDFStreamRef?
                guard CGPDFArrayGetStream(array, i, &stream), let stream else { throw OperationError(code: .unsupportedContent) }; streams.append(stream)
            }
        } else { throw OperationError(code: .unsupportedContent) }
        var total = 0, data = Data()
        for stream in streams {
            try safePoint(); var format = CGPDFDataFormat.raw
            guard let copied = CGPDFStreamCopyData(stream, &format), format == .raw else { throw OperationError(code: .unsupportedContent) }
            total += CFDataGetLength(copied)
            guard total <= 2 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
            data.append(copied as Data); data.append(10)
        }
        var lexer = Self(bytes: Array(data)), operands = 0, operators = 0
        while lexer.skip() {
            try safePoint()
            let byte = lexer.bytes[lexer.index]
            if byte == 47 || byte == 40 || byte == 60 || byte == 91 || byte == 43 || byte == 45 || byte == 46 || (48...57).contains(byte) {
                try lexer.object(depth: 0); operands += 1
                guard operands <= 6 else { throw OperationError(code: .unsupportedContent) }
            } else {
                let token = lexer.atom()
                guard let counts = arity[token] else { throw OperationError(code: .fidelityRequiresReview) }
                guard counts.contains(operands) else { throw OperationError(code: .unsupportedContent) }
                operands = 0; operators += 1
                guard operators <= 100_000 else { throw OperationError(code: .resourceLimit) }
            }
        }
        guard operands == 0 else { throw OperationError(code: .unsupportedContent) }
    }
    private mutating func skip() -> Bool {
        while index < bytes.count {
            if [0, 9, 10, 12, 13, 32].contains(bytes[index]) { index += 1 }
            else if bytes[index] == 37 { while index < bytes.count && bytes[index] != 10 && bytes[index] != 13 { index += 1 } }
            else { return true }
        }
        return false
    }
    private func delimiter(_ byte: UInt8) -> Bool { [0, 9, 10, 12, 13, 32, 40, 41, 60, 62, 91, 93, 123, 125, 47, 37].contains(byte) }
    private mutating func atom() -> String {
        let start = index
        while index < bytes.count && !delimiter(bytes[index]) { index += 1 }
        if start == index { index += 1 }
        return String(decoding: bytes[start..<index], as: UTF8.self)
    }
    private mutating func object(depth: Int) throws {
        guard depth <= 8, skip() else { throw OperationError(code: .unsupportedContent) }
        let byte = bytes[index]; index += 1
        if byte == 47 { while index < bytes.count && !delimiter(bytes[index]) { index += 1 }; return }
        if byte == 40 {
            var nesting = 1
            while index < bytes.count {
                let c = bytes[index]; index += 1
                if c == 92 { guard index < bytes.count else { break }; index += 1 }
                else if c == 40 { nesting += 1 }
                else if c == 41 { nesting -= 1; if nesting == 0 { return } }
            }
            throw OperationError(code: .unsupportedContent)
        }
        if byte == 60 {
            guard index < bytes.count else { throw OperationError(code: .unsupportedContent) }
            if bytes[index] == 60 {
                // Only the actual inline Span property dictionary is modeled.
                // Do not admit optional content, arbitrary properties, duplicate
                // keys or operator-looking values as a side effect of BDC.
                index += 1
                guard skip(), bytes[index] == 47 else { throw OperationError(code: .unsupportedContent) }
                index += 1
                let key = atom()
                guard key == "ActualText" else { throw OperationError(code: .fidelityRequiresReview) }
                try object(depth: depth + 1)
                guard skip(), index + 1 < bytes.count, bytes[index] == 62, bytes[index + 1] == 62 else { throw OperationError(code: .fidelityRequiresReview) }
                index += 2; return
            }
            while index < bytes.count {
                let c = bytes[index]; index += 1
                if c == 62 { return }
                guard [0, 9, 10, 12, 13, 32].contains(c) || (48...57).contains(c) || (65...70).contains(c) || (97...102).contains(c) else { throw OperationError(code: .unsupportedContent) }
            }
            throw OperationError(code: .unsupportedContent)
        }
        if byte == 91 {
            while skip() {
                if bytes[index] == 93 { index += 1; return }
                try object(depth: depth + 1)
            }
            throw OperationError(code: .unsupportedContent)
        }
        index -= 1
        let token = atom()
        guard !token.isEmpty, token.utf8.allSatisfy({ (48...57).contains($0) || [43, 45, 46].contains($0) }),
              let value = Double(token), value.isFinite else { throw OperationError(code: .unsupportedContent) }
    }
}
#endif
