import CoreGraphics
import Foundation
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

/// Synchronous worker-lane conversion over admitted bytes and exact selections.
/// The caller owns revision binding, deadline, fidelity consent and publication.
nonisolated enum StaticHTMLAdapter {
    enum Failure: Error, Equatable {
        case invalidHTML, unsupportedHTML, unsupportedText, unsupportedAsset
        case emptyDocument, layoutOverflow, resourceLimit, unsupportedPDF, outputFailed
    }

    struct PDFOutput: Sendable {
        let pdf: Data
        let reports: [DocumentLayout.Report]
        var requiresReview: Bool { reports.contains { $0.state != .observed } }
    }

    struct HTMLOutput: Sendable {
        let html: Data
        let localImages: [String: Data]
        let sourceOrdinals: [Int]
        let reports: [DocumentLayout.Report]
        var requiresReview: Bool { reports.contains { $0.state != .observed } }
    }

    static func toPDF(_ html: Data, localImages: [String: Data],
                      checkCancellation: @escaping () throws -> Void = {}) throws -> PDFOutput {
        try checkCancellation()
        guard localImages.count <= 128 else { throw Failure.resourceLimit }
        var parser = try StaticHTMLGrammar(html, check: checkCancellation)
        let body = try parser.parse()
        let composer = try StaticHTMLPDFComposer(images: localImages, check: checkCancellation)
        return try composer.render(body)
    }

    static func fromPDF(_ pdf: Data, pageOrdinals: [Int],
                        contentLimits: T035PDFSyntax.SelectedContentLimits = .init(),
                        checkCancellation: () throws -> Void = {}) throws -> HTMLOutput {
        try checkCancellation()
        guard pdf.count <= DocumentLayout.Limits().sourceBytes else { throw Failure.resourceLimit }
        // Inspect dictionaries without opening external streams or rendering.
        let source = try RasterPDFSource(pdf, ordinals: pageOrdinals, dpi: 144, check: checkCancellation)
        guard let pageCount = source.frames.first?.page.document?.numberOfPages else { throw Failure.unsupportedPDF }
        let extraction = try T035PDFSyntax.SelectedContentReader.withReader(
            pdf, expectedPageCount: pageCount, limits: contentLimits, check: checkCancellation
        ) { reader in
            guard let reader else { throw Failure.unsupportedPDF }
            let resources = PDFResources()
            var inspected = Set<Int>()
            for (ordinal, frame) in zip(pageOrdinals, source.frames) {
                try checkCancellation()
                if inspected.insert(ordinal).inserted {
                    try resources.admit(frame.page, selectedContent: { try reader.content(pageOrdinal: ordinal) },
                                        check: checkCancellation)
                } else {
                    guard try reader.content(pageOrdinal: ordinal) != nil else { throw Failure.unsupportedPDF }
                }
            }
            return try TextAdapter.readingOrderExtraction(pdf, pageOrdinals: pageOrdinals,
                                                           admittedContent: { reader.admittedContent(pageOrdinal: $0) },
                                                           checkCancellation: checkCancellation)
        }
        guard extraction.pages.allSatisfy({ page in
            StaticHTMLGrammar.supportedText(page.nativeText) &&
                page.blocks.allSatisfy { page.cropBox.insetBy(dx: -0.1, dy: -0.1).contains($0.bounds) }
        }) else { throw Failure.unsupportedText }

        let raster = try RasterAdapter.fromPDF(pdf, pageOrdinals: pageOrdinals,
                                               options: .png(.init(dpi: 144, colorProfile: "sRGB",
                                                                  alpha: false, background: "white")),
                                               checkCancellation: checkCancellation)
        guard raster.artifacts.count == extraction.pages.count, source.frames.count == extraction.pages.count,
              raster.artifacts.flatMap(\.sourceOrdinals) == pageOrdinals else { throw Failure.outputFailed }

        var html = """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8"><title>PDF export</title></head><body>
        """
        var images: [String: Data] = [:]
        var readingOrder: [DocumentLayout.Report] = []
        for index in extraction.pages.indices {
            try checkCancellation()
            let key = "page-\(index + 1).png"
            let frame = source.frames[index]
            let page = extraction.pages[index]
            for report in page.reports where report.property == .readingOrder && !readingOrder.contains(report) {
                readingOrder.append(report)
            }
            images[key] = raster.artifacts[index].data
            html += """

            <section>
            <img src="\(key)" width="\(frame.width)" height="\(frame.height)" alt="Page \(index + 1)">
            """
            if !page.nativeText.isEmpty {
                html += """

                <details><summary>Page text</summary><pre><code>\(escape(page.nativeText))</code></pre></details>
                """
            }
            html += "\n</section>"
        }
        html += "\n</body></html>\n"
        try checkCancellation()
        return .init(html: Data(html.utf8), localImages: images, sourceOrdinals: pageOrdinals,
                     reports: [
            .init(property: .selectedOrder, state: .observed,
                  reason: "One section and one separately named image per requested page occurrence."),
            .init(property: .geometry, state: .requiresReview,
                  reason: "CropBox appearance is sampled at 144 DPI and rounded to whole pixels. At default browser zoom, images display at approximately 150% of the source physical page size in CSS units. Spaces outside the CropBox are excluded."),
            .init(property: .graphics, state: .requiresReview,
                  reason: "Quartz paints complete pages as opaque sRGB PNGs on white. Resolution, color and fine detail depend on rasterization."),
            .init(property: .text, state: .requiresReview,
                  reason: "Extracted PDF text is escaped into a separately expandable transcript. It may include invisible text. The page facsimile itself is raster."),
            .init(property: .fonts, state: .requiresReview,
                  reason: "The facsimile rasterizes font appearance; the transcript uses viewer defaults."),
            .init(property: .styles, state: .requiresReview,
                  reason: "Visible styling is captured in the image; transcript styling is plain text."),
            .init(property: .tables, state: .unsupported,
                  reason: "Table appearance is rasterized and table structure is not inferred."),
            .init(property: .annotations, state: .unsupported, reason: "Selected pages with annotations are refused."),
            .init(property: .forms, state: .unsupported, reason: "Interactive forms and optional content are refused."),
            .init(property: .links, state: .unsupported, reason: "PDF links and actions are not carried over."),
            .init(property: .metadata, state: .unsupported, reason: "PDF metadata, attachments and navigation are not transferred.")
        ] + readingOrder)
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
            .replacingOccurrences(of: "\r", with: "&#13;")
    }

    /// Inspect the selected content and its reachable resources before extraction or drawing.
    private nonisolated final class PDFResources {
        private var visited = Set<CGPDFDictionaryRef>()
        private var active = Set<CGPDFDictionaryRef>()
        private var slots = 0
        private var pixels = 0

        func admit(_ page: CGPDFPage, selectedContent: () throws -> Data?, check: () throws -> Void) throws {
            guard let dictionary = page.dictionary else { throw Failure.unsupportedPDF }
            try walkDictionary(dictionary, depth: 0, skipParent: true)
            var ancestor = dictionary
            var parents: Set<CGPDFDictionaryRef> = [dictionary]
            var effective: CGPDFDictionaryRef?
            while true {
                try check()
                if contains(ancestor, "Resources") {
                    var resources: CGPDFDictionaryRef?
                    guard CGPDFDictionaryGetDictionary(ancestor, "Resources", &resources), let resources else {
                        throw Failure.unsupportedPDF
                    }
                    try walkDictionary(resources, depth: 0)
                    if effective == nil { effective = resources }
                }
                guard contains(ancestor, "Parent") else { break }
                var parent: CGPDFDictionaryRef?
                guard parents.count < 32, CGPDFDictionaryGetDictionary(ancestor, "Parent", &parent),
                      let parent, parents.insert(parent).inserted else { throw Failure.unsupportedPDF }
                ancestor = parent
            }
            try admitContentTransport(dictionary)
            guard let content = try selectedContent() else { throw Failure.unsupportedPDF }
            try admitOperators(content, resources: effective, check: check)
        }

        private func admitContentTransport(_ page: CGPDFDictionaryRef) throws {
            var object: CGPDFObjectRef?
            guard CGPDFDictionaryGetObject(page, "Contents", &object), let object else { return }
            func admit(_ stream: CGPDFStreamRef) throws {
                guard let dictionary = CGPDFStreamGetDictionary(stream) else { throw OperationError(code: .unsupportedContent) }
                var allowed = true
                withUnsafeMutablePointer(to: &allowed) { pointer in
                    CGPDFDictionaryApplyFunction(dictionary, { key, _, context in
                        if let context, !["Length", "Filter", "DecodeParms"].contains(String(cString: key)) {
                            context.assumingMemoryBound(to: Bool.self).pointee = false
                        }
                    }, pointer)
                }
                guard allowed else { throw OperationError(code: .unsupportedContent) }
            }
            var stream: CGPDFStreamRef?, array: CGPDFArrayRef?
            if CGPDFObjectGetValue(object, .stream, &stream), let stream {
                try admit(stream)
            } else if CGPDFObjectGetValue(object, .array, &array), let array {
                guard CGPDFArrayGetCount(array) <= 32 else { throw OperationError(code: .resourceLimit) }
                for index in 0..<CGPDFArrayGetCount(array) {
                    var item: CGPDFStreamRef?
                    guard CGPDFArrayGetStream(array, index, &item), let item else { throw OperationError(code: .unsupportedContent) }
                    try admit(item)
                }
            } else { throw OperationError(code: .unsupportedContent) }
        }

        private func admitOperators(_ content: Data, resources: CGPDFDictionaryRef?,
                                    check: () throws -> Void) throws {
            // Standard inline paint, path, text, color and clipping operators.
            // In particular, inline image syntax, shading, marked content,
            // compatibility sections and PostScript operators are refused.
            let arity = [
                "q": 0, "Q": 0, "cm": 6, "w": 1, "J": 1, "j": 1, "M": 1, "d": 2, "ri": 1, "i": 1,
                "m": 2, "l": 2, "c": 6, "v": 4, "y": 4, "h": 0, "re": 4,
                "S": 0, "s": 0, "f": 0, "F": 0, "f*": 0, "B": 0, "B*": 0, "b": 0, "b*": 0, "n": 0,
                "W": 0, "W*": 0, "BT": 0, "ET": 0, "Tc": 1, "Tw": 1, "Tz": 1, "TL": 1, "Tf": 2,
                "Tr": 1, "Ts": 1, "Td": 2, "TD": 2, "Tm": 6, "T*": 0, "Tj": 1, "TJ": 1, "'": 1, "\"": 3,
                "CS": 1, "cs": 1, "G": 1, "g": 1, "RG": 3, "rg": 3, "K": 4, "k": 4, "gs": 1, "Do": 1
            ]
            var operands: [T033ContentObserver.Token] = []
            var saved = 0
            var inText = false
            for token in try T033ContentObserver.tokens(content) {
                try check()
                guard case .op(let op) = token else {
                    guard operands.count < 16 else { throw Failure.unsupportedPDF }
                    operands.append(token)
                    continue
                }
                if ["SC", "sc", "SCN", "scn"].contains(op) {
                    guard (1...4).contains(operands.count), operands.allSatisfy(isNumber) else {
                        throw Failure.unsupportedPDF
                    }
                } else {
                    guard arity[op] == operands.count else { throw Failure.unsupportedPDF }
                    switch op {
                    case "Do", "gs", "Tf", "CS", "cs", "ri":
                        guard case .name(let name) = operands[0] else { throw Failure.unsupportedPDF }
                        if op == "Do" {
                            guard !inText, let resources,
                                  let objects = subdictionary(resources, "XObject") else { throw Failure.unsupportedPDF }
                            var stream: CGPDFStreamRef?
                            guard CGPDFDictionaryGetStream(objects, name, &stream), let stream,
                                  let info = CGPDFStreamGetDictionary(stream), named(info, "Subtype") == "Image"
                            else { throw Failure.unsupportedPDF }
                        } else if op == "Tf" || op == "gs" {
                            guard let resources, let category = subdictionary(resources, op == "Tf" ? "Font" : "ExtGState"),
                                  subdictionary(category, name) != nil,
                                  op != "Tf" || (inText && isNumber(operands[1])) else { throw Failure.unsupportedPDF }
                        } else if op == "CS" || op == "cs" {
                            if !["DeviceGray", "DeviceRGB", "DeviceCMYK"].contains(name) {
                                guard name != "Pattern", let resources,
                                      let spaces = subdictionary(resources, "ColorSpace"), contains(spaces, name)
                                else { throw Failure.unsupportedPDF }
                            }
                        }
                    case "q":
                        saved += 1
                        guard !inText, saved <= 32 else { throw Failure.unsupportedPDF }
                    case "Q":
                        guard !inText, saved > 0 else { throw Failure.unsupportedPDF }
                        saved -= 1
                    case "BT":
                        guard !inText else { throw Failure.unsupportedPDF }
                        inText = true
                    case "ET":
                        guard inText else { throw Failure.unsupportedPDF }
                        inText = false
                    case "Tj", "'", "\"":
                        guard inText, case .bytes = operands[operands.count - 1],
                              operands.dropLast().allSatisfy(isNumber) else { throw Failure.unsupportedPDF }
                    case "TJ":
                        guard inText, case .array(let items) = operands[0],
                              items.allSatisfy({ if case .bytes = $0 { return true }; return isNumber($0) })
                        else { throw Failure.unsupportedPDF }
                    case "d":
                        guard case .array(let pattern) = operands[0], pattern.allSatisfy(isNumber),
                              isNumber(operands[1]) else { throw Failure.unsupportedPDF }
                    default:
                        guard operands.allSatisfy(isNumber) else { throw Failure.unsupportedPDF }
                    }
                }
                operands.removeAll(keepingCapacity: true)
            }
            guard operands.isEmpty, saved == 0, !inText else { throw Failure.unsupportedPDF }
            try check()
        }

        private func isNumber(_ token: T033ContentObserver.Token) -> Bool {
            guard case .number(let value) = token else { return false }
            return abs(value) <= 1_000_000
        }

        private func subdictionary(_ dictionary: CGPDFDictionaryRef, _ key: String) -> CGPDFDictionaryRef? {
            var result: CGPDFDictionaryRef?
            return CGPDFDictionaryGetDictionary(dictionary, key, &result) ? result : nil
        }

        private func contains(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
            var object: CGPDFObjectRef?
            return CGPDFDictionaryGetObject(dictionary, key, &object)
        }

        private func named(_ dictionary: CGPDFDictionaryRef, _ key: String) -> String? {
            var name: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(dictionary, key, &name), let name else { return nil }
            return String(cString: name)
        }

        private func charge(_ count: Int, depth: Int) throws {
            guard depth <= 32, count <= 32_768 - slots else { throw Failure.resourceLimit }
            slots += count
        }

        private func walkDictionary(_ dictionary: CGPDFDictionaryRef, depth: Int, skipParent: Bool = false) throws {
            guard !active.contains(dictionary) else { throw Failure.unsupportedPDF }
            if visited.contains(dictionary) { return }
            try charge(CGPDFDictionaryGetCount(dictionary), depth: depth)
            active.insert(dictionary)
            for key in ["OPI", "OC", "Alternates", "Ref", "PS", "PresSteps", "Pattern"] where contains(dictionary, key) {
                throw Failure.unsupportedPDF
            }
            if let subtype = named(dictionary, "Subtype"), ["PS", "Type3", "Form"].contains(subtype) {
                throw Failure.unsupportedPDF
            }
            var keys: [String] = []
            withUnsafeMutablePointer(to: &keys) { entries in
                CGPDFDictionaryApplyFunction(dictionary, { key, _, data in
                    data?.assumingMemoryBound(to: [String].self).pointee.append(String(cString: key))
                }, entries)
            }
            for key in keys where !(skipParent && key == "Parent") {
                var object: CGPDFObjectRef?
                guard CGPDFDictionaryGetObject(dictionary, key, &object), let object else { throw Failure.unsupportedPDF }
                try walkObject(object, depth: depth + 1)
            }
            active.remove(dictionary)
            visited.insert(dictionary)
        }

        private func admitFilters(_ dictionary: CGPDFDictionaryRef) throws {
            guard contains(dictionary, "Filter") else { return }
            let supported: Set<String> = ["FlateDecode", "DCTDecode", "ASCIIHexDecode", "ASCII85Decode",
                                          "RunLengthDecode", "LZWDecode", "CCITTFaxDecode"]
            if let name = named(dictionary, "Filter"), supported.contains(name) { return }
            var filters: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(dictionary, "Filter", &filters), let filters,
                  (1...4).contains(CGPDFArrayGetCount(filters)) else { throw Failure.unsupportedPDF }
            for index in 0..<CGPDFArrayGetCount(filters) {
                var name: UnsafePointer<CChar>?
                guard CGPDFArrayGetName(filters, index, &name), let name,
                      supported.contains(String(cString: name)) else { throw Failure.unsupportedPDF }
            }
        }

        private func walkObject(_ object: CGPDFObjectRef, depth: Int) throws {
            switch CGPDFObjectGetType(object) {
            case .dictionary:
                var dictionary: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary else {
                    throw Failure.unsupportedPDF
                }
                try walkDictionary(dictionary, depth: depth)
            case .array:
                var array: CGPDFArrayRef?
                guard CGPDFObjectGetValue(object, .array, &array), let array else { throw Failure.unsupportedPDF }
                let count = CGPDFArrayGetCount(array)
                try charge(count, depth: depth)
                for index in 0..<count {
                    var element: CGPDFObjectRef?
                    guard CGPDFArrayGetObject(array, index, &element), let element else { throw Failure.unsupportedPDF }
                    try walkObject(element, depth: depth + 1)
                }
            case .stream:
                var stream: CGPDFStreamRef?
                guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                      let dictionary = CGPDFStreamGetDictionary(stream) else { throw Failure.unsupportedPDF }
                for key in ["F", "FFilter", "FDecodeParms"] where contains(dictionary, key) {
                    throw Failure.unsupportedPDF
                }
                try admitFilters(dictionary)
                if !visited.contains(dictionary), named(dictionary, "Subtype") == "Image" {
                    var width = 0, height = 0
                    guard CGPDFDictionaryGetInteger(dictionary, "Width", &width),
                          CGPDFDictionaryGetInteger(dictionary, "Height", &height) else {
                        throw Failure.unsupportedPDF
                    }
                    try RasterAdapter.chargePixels(width, height, total: &pixels)
                }
                try walkDictionary(dictionary, depth: depth)
            default:
                return
            }
        }
    }
}
