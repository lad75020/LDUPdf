import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import PDFKit
#if T064_OCR_FIXTURES && canImport(LDUPdf)
@testable import LDUPdf
#endif

/// Runs synchronously on the caller's worker lane. Report provenance is the
/// in-worker T064 call. A decoded report from outside that lane is not authority.
nonisolated enum OCRCompositor {
    enum Checkpoint: Sendable, Equatable {
        case admission, page(Int), verification, beforeReturn
    }

    struct Region: Sendable, Equatable {
        let pageOrdinal: Int
        let bounds: PDFRect
    }

    /// Returning this value alone requests review. No pixels are published.
    struct Loss: Sendable, Equatable {
        let regions: [Region]
        // Present this disclosure with the exact regions before requesting acceptance.
        let disclosure = "Every original mark inside the listed regions will be erased, including any handwriting, stamps, or underlines. Recognized text will be rebuilt in Helvetica; original glyph shapes and styling will be lost."
        fileprivate let observation: VisionOCRService.Report
        fileprivate let manifest: PageManifest
    }

    struct Result: Sendable {
        let bytes: Data?
        let loss: Loss?
    }

    private static let maxBytes = Int(WorkerTransportCodec.maximumStageBytes)
    private static let maxPixels = 4 * 1024 * 1024

    static func compose(
        _ bytes: Data, source: OperationSourceBinding, manifest: PageManifest,
        report: VisionOCRService.Report, accepting consent: Loss? = nil,
        isCancelled: @escaping (Checkpoint) -> Bool = { _ in false }
    ) throws -> Result {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(Int64(FoundationOperationKind.accurateOCR.workerSeconds))
        func check(_ point: Checkpoint) throws {
            if Task.isCancelled || isCancelled(point) { throw OperationError(code: .cancelled) }
            if clock.now >= deadline { throw OperationError(code: .resourceLimit) }
        }
        try check(.admission)
        guard bytes.count <= maxBytes, manifest.pageIDs.count <= 1000, report.pages.count <= 32 else {
            throw OperationError(code: .resourceLimit)
        }
        let input = bytes.withUnsafeBytes { Data($0) }
        try validate(input, source: source, manifest: manifest, report: report)
        guard let provider = CGDataProvider(data: input as CFData), let pdf = CGPDFDocument(provider),
              let native = PDFDocument(data: input) else { throw OperationError(code: .invalidPDF) }
        guard !pdf.isEncrypted, !native.isEncrypted, !native.isLocked, pdf.allowsCopying,
              native.allowsCopying else { throw OperationError(code: .permissionDenied) }
        guard native.pageCount == manifest.pageIDs.count, pdf.numberOfPages == native.pageCount else {
            throw OperationError(code: .revisionConflict)
        }

        let graph = try T035PDFSyntax(input) { try check(.admission) }
        let pageRefs = try graph.pageReferences()
        guard pageRefs.count == native.pageCount else { throw review() }
        let sourceObjects = try readObjects(graph, pageRefs: pageRefs)
        var objects = sourceObjects
        let editable = report.config.mode == .editable
        var regions: [Region] = []
        var written = Set<Int>()
        var fontRef: T035PDFReference?
        for observation in report.pages {
            let ordinal = observation.sourceOrdinal
            try check(.page(ordinal))
            guard let page = pdf.page(at: ordinal + 1), let nativePage = native.page(at: ordinal),
                  let observedGeometry = observation.geometry,
                  observedGeometry == geometry(page) else { throw OperationError(code: .revisionConflict) }
            if observation.status == .nativeTextPreserved {
                guard nativePage.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false,
                      observation.lines.isEmpty else { throw review() }
                continue
            }
            guard written.insert(ordinal).inserted else { continue }
            let media = page.getBoxRect(.mediaBox)
            let crop = page.getBoxRect(.cropBox)
            guard (try? observedGeometry.validated()) != nil, media.contains(crop),
                  abs(media.minX) <= 16_384, abs(media.minY) <= 16_384,
                  (1...4096).contains(media.width), (1...4096).contains(media.height),
                  nativePage.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false else {
                throw review()
            }
            let carrier = try imageCarrier(graph, pageRef: pageRefs[ordinal], media: media)
            // T064 reports quads in raw PDF user space. The retained page
            // geometry controls presentation and the image still spans MediaBox.
            var placements = try observation.lines.map { try lineBounds($0, crop: crop) }
            var resources = carrier.resources
            if editable {
                let references = try referenceCount(carrier.image, in: sourceObjects, check: { try check(.page(ordinal)) })
                guard references > 0 else { throw review() }
                let cleared = try erase(carrier.pixels, width: carrier.width, height: carrier.height, channels: carrier.channels,
                    media: media, crop: crop, placements: placements, check: { try check(.page(ordinal)) })
                placements = cleared.ink
                regions += cleared.regions.map { Region(pageOrdinal: ordinal, bounds: rect($0)) }
                var image = carrier.imageDictionary
                image[key("Filter")] = nil
                image[key("DecodeParms")] = nil
                let clearedImage = stream(cleared.pixels, fields: image)
                if references == 1 && !carrier.requiresImageDetachment {
                    objects[carrier.image.object - 1] = clearedImage
                } else {
                    // A shared dictionary can fan out one image edge to many pages.
                    // Rebind only this page, leaving all original shared objects intact.
                    let selectedImage = append(clearedImage, to: &objects)
                    resources[key("XObject")] = .dictionary([carrier.imageAlias: .reference(selectedImage)])
                }
            }

            if fontRef == nil {
                fontRef = append(.dictionary([
                    key("Type"): name("Font"), key("Subtype"): name("Type1"),
                    key("BaseFont"): name("Helvetica"), key("Encoding"): name("WinAnsiEncoding")
                ]), to: &objects)
            }
            guard let fontRef else { throw OperationError(code: .verificationFailed) }
            let glyphs = try zip(observation.lines, placements).map {
                try textCommand($0.0.text, bounds: $0.1, invisible: !editable)
            }.joined(separator: "\n")
            let layer = append(stream(Data(glyphs.utf8)), to: &objects)
            var fields = carrier.page
            resources[key("Font")] = .dictionary([key("OCR"): .reference(fontRef)])
            fields[key("Resources")] = .dictionary(resources)
            fields[key("Contents")] = .array(carrier.contents.map(T035PDFValue.reference) + [.reference(layer)])
            objects[pageRefs[ordinal].object - 1] = .dictionary(fields)
        }

        guard !written.isEmpty else { throw review() }
        let loss = editable ? Loss(regions: regions, observation: report, manifest: manifest) : nil
        if let loss, consent == nil {
            try check(.beforeReturn)
            return Result(bytes: nil, loss: loss)
        }
        guard consent == loss else { throw review() }

        try check(.verification)
        var trailer = graph.trailer
        trailer[key("Size")] = .number(String(objects.count + 1))
        // /ActualText was introduced in PDF 1.4. Raise only the searchable
        // output's header when its source declares an earlier minor version.
        let version = editable ? graph.headerMinorVersionByte : max(graph.headerMinorVersionByte, 52)
        let output = try save(objects, trailer: trailer, version: version) { try check(.verification) }
        try verify(output, objects: objects, trailer: trailer, pageRefs: pageRefs, pages: report.pages,
                   check: { try check(.verification) })
        try check(.beforeReturn)
        return Result(bytes: output, loss: loss)
    }

    private static func validate(
        _ bytes: Data, source: OperationSourceBinding, manifest: PageManifest, report: VisionOCRService.Report
    ) throws {
        try report.config.validate()
        try report.config.selection.validate(primary: source, manifest: manifest)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        guard source == report.source, Int64(bytes.count) == report.config.sourceScan.byteCount,
              digest == report.sourceSHA256, digest == report.config.sourceScan.contentHash,
              report.runtime == VisionOCRService.currentRuntime,
              report.pages.map(\.pageID) == report.config.selection.range.pageIDs else {
            throw OperationError(code: .revisionConflict)
        }
        var previous: [PageID: VisionOCRService.Page] = [:]
        for page in report.pages {
            guard manifest.pageIDs.indices.contains(page.sourceOrdinal),
                  manifest.pageIDs[page.sourceOrdinal] == page.pageID,
                  previous[page.pageID].map({ $0 == page }) ?? true else {
                throw OperationError(code: .revisionConflict)
            }
            previous[page.pageID] = page
        }
        if report.status == .cancelled || report.pages.contains(where: { $0.status == .cancelled }) {
            throw OperationError(code: .cancelled)
        }
        if let failed = report.pages.first(where: { $0.status == .failed }) {
            throw OperationError(code: failed.failure ?? .verificationFailed)
        }
        guard report.status == .observationsReady,
              report.pages.allSatisfy({ page in
                  page.failure == nil && page.reviewReasons.isEmpty &&
                  (page.status == .nativeTextPreserved ||
                   (page.status == .recognized && (1...256).contains(page.lines.count)))
              }) else { throw review() }
    }

    private static func geometry(_ page: CGPDFPage) -> PageGeometry {
        .init(mediaBox: rect(page.getBoxRect(.mediaBox)), cropBox: rect(page.getBoxRect(.cropBox)),
              rotationDegrees: (Int(page.rotationAngle) % 360 + 360) % 360)
    }

    private static func rect(_ box: CGRect) -> PDFRect {
        .init(x: box.minX, y: box.minY, width: box.width, height: box.height)
    }

    private static func lineBounds(_ line: VisionOCRService.Line, crop: CGRect) throws -> CGRect {
        let q = line.quad
        let corners = [q.lowerLeft, q.lowerRight, q.upperLeft, q.upperRight]
        guard line.confidence.isFinite, (0.8...1).contains(line.confidence),
              corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite && crop.contains(CGPoint(x: $0.x, y: $0.y)) })
        else { throw review() }

        let lowerWidth = q.lowerRight.x - q.lowerLeft.x
        let upperWidth = q.upperRight.x - q.upperLeft.x
        let leftHeight = q.upperLeft.y - q.lowerLeft.y
        let rightHeight = q.upperRight.y - q.lowerRight.y
        let lowerRise = abs(q.lowerRight.y - q.lowerLeft.y)
        let upperRise = abs(q.upperRight.y - q.upperLeft.y)
        let leftDrift = abs(q.upperLeft.x - q.lowerLeft.x)
        let rightDrift = abs(q.upperRight.x - q.lowerRight.x)
        let maxAxisSlope = tan(3 * Double.pi / 180)
        let maxRelativeSkew = 0.5
        guard min(lowerWidth, upperWidth) >= 3, min(leftHeight, rightHeight) >= 3,
              lowerRise <= lowerWidth * maxAxisSlope, upperRise <= upperWidth * maxAxisSlope,
              leftDrift <= leftHeight * maxAxisSlope, rightDrift <= rightHeight * maxAxisSlope,
              max(lowerRise, upperRise) <= min(leftHeight, rightHeight) * maxRelativeSkew,
              max(leftDrift, rightDrift) <= min(lowerWidth, upperWidth) * maxRelativeSkew
        else { throw review() }

        let x = corners.map(\.x), y = corners.map(\.y)
        guard let minX = x.min(), let maxX = x.max(), let minY = y.min(), let maxY = y.max() else {
            throw review()
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // As in T055, measure actual Core Text ink. Restrict the PDF font encoding
    // to exact, visible WinAnsi glyphs and keep native text objects editable.
    private static func textCommand(_ text: String, bounds: CGRect, invisible: Bool) throws -> String {
        guard let encoded = text.data(using: .windowsCP1252, allowLossyConversion: false),
              String(data: encoded, encoding: .windowsCP1252)?.utf16.elementsEqual(text.utf16) == true,
              (1...256).contains(encoded.count),
              encoded.allSatisfy(isVisibleWinAnsi),
              text == text.trimmingCharacters(in: .whitespacesAndNewlines) else { throw review() }
        let font = CTFontCreateWithName("Helvetica" as CFString, 20, nil)
        guard CTFontCopyPostScriptName(font) as String == "Helvetica",
              let attributed = CFAttributedStringCreate(nil, text as CFString, [kCTFontAttributeName: font] as CFDictionary)
        else { throw review() }
        let ink = CTLineGetBoundsWithOptions(CTLineCreateWithAttributedString(attributed), .useGlyphPathBounds)
        guard !ink.isEmpty, !ink.isInfinite else { throw review() }
        let sx = bounds.width / ink.width, sy = bounds.height / ink.height
        guard (0.15...8).contains(sx), (0.15...8).contains(sy) else { throw review() }
        // Bound visible placement to a binary grid to reduce matrix drift on a native edit/save.
        let sxFit = invisible ? sx : (sx * 256).rounded() / 256
        let syFit = invisible ? sy : (sy * 256).rounded() / 256
        let x = bounds.minX - ink.minX * sxFit
        let y = bounds.minY - ink.minY * syFit
        let coefficients: [CGFloat] = invisible ? [sx, 0, 0, sy, x, y] :
            [sxFit, 0, 0, syFit, (x * 8).rounded() / 8, (y * 8).rounded() / 8]
        let matrix = coefficients.map {
            String(format: "%.8f", locale: Locale(identifier: "en_US_POSIX"), Double($0))
        }.joined(separator: " ")
        let show = "<\(hex(encoded))> Tj"
        // The searchable layer carries the recognized line, including its
        // spaces; readers need not reconstruct words from fitted glyph gaps.
        // Leave visible text unwrapped so native editing still sees glyphs.
        let content = invisible ? "/Span << /ActualText <\(hex(utf16PDFString(text)))> >> BDC \(show) EMC" : show
        return "q 0 0 0 rg 0 0 0 RG BT /OCR 20 Tf \(invisible ? 3 : 0) Tr \(matrix) Tm \(content) ET Q"
    }

    private static func utf16PDFString(_ text: String) -> Data {
        var bytes = Data([0xFE, 0xFF])
        for unit in text.utf16 {
            bytes.append(UInt8(unit >> 8))
            bytes.append(UInt8(truncatingIfNeeded: unit))
        }
        return bytes
    }

    private static func isVisibleWinAnsi(_ byte: UInt8) -> Bool {
        // Admit individually covered WinAnsi glyphs, not the surrounding
        // range containing undefined positions and other glyphs.
        switch byte {
        case 32...126, 0x80, 0x8C, 0xA1...0xAC, 0xAE...0xFF:
            return true
        default:
            return false
        }
    }

    private struct Cleared {
        let pixels: Data
        let ink: [CGRect]
        let regions: [CGRect]
    }

    private static func erase(
        _ pixels: Data, width: Int, height: Int, channels: Int, media: CGRect, crop: CGRect,
        placements: [CGRect], check: () throws -> Void
    ) throws -> Cleared {
        let dx = media.width / CGFloat(width), dy = media.height / CGFloat(height)
        var cleared = pixels, ink: [CGRect] = [], regions: [CGRect] = []
        func coveringSamples(_ bounds: CGRect) -> (columns: Range<Int>, rows: Range<Int>) {
            let left = Int(floor((bounds.minX - media.minX) / dx))
            let right = min(width, Int(ceil((bounds.maxX - media.minX) / dx)))
            let top = max(0, height - Int(ceil((bounds.maxY - media.minY) / dy)))
            let bottom = height - Int(floor((bounds.minY - media.minY) / dy))
            return (left..<right, top..<bottom)
        }
        func box(_ left: Int, _ top: Int, _ right: Int, _ bottom: Int) -> CGRect {
            CGRect(x: media.minX + CGFloat(left) * dx, y: media.minY + CGFloat(height - bottom) * dy,
                   width: CGFloat(right - left) * dx, height: CGFloat(bottom - top) * dy)
        }
        func requireWhite(columns: Range<Int>, rows: Range<Int>) throws {
            for row in rows {
                if row == rows.lowerBound || row.isMultiple(of: 32) { try check() }
                let start = (row * width + columns.lowerBound) * channels
                let end = (row * width + columns.upperBound) * channels
                guard pixels[start..<end].allSatisfy({ $0 == 255 }) else { throw review() }
            }
        }
        let envelopes = try placements.map { placement -> (columns: Range<Int>, rows: Range<Int>, coreRows: Range<Int>) in
            try check()
            let padded = placement.insetBy(dx: -3, dy: -3)
            guard media.contains(padded) else { throw review() }
            let (columns, rows) = coveringSamples(padded)
            guard crop.contains(box(columns.lowerBound, rows.lowerBound, columns.upperBound, rows.upperBound)) else {
                throw review()
            }
            return (columns, rows, coveringSamples(placement).rows)
        }
        var ownedRows = envelopes.map { $0.rows }
        var claimedTops = Set<Int>(), claimedBottoms = Set<Int>()
        for first in envelopes.indices {
            try check()
            for second in (first + 1)..<envelopes.count {
                guard envelopes[first].columns.overlaps(envelopes[second].columns),
                      envelopes[first].rows.overlaps(envelopes[second].rows) else { continue }
                let (upper, lower) = envelopes[first].coreRows.lowerBound < envelopes[second].coreRows.lowerBound
                    ? (first, second) : (second, first)
                let sharedTop = envelopes[lower].rows.lowerBound
                let sharedBottom = envelopes[upper].rows.upperBound
                let upperCoreEnd = envelopes[upper].coreRows.upperBound
                let lowerCoreStart = envelopes[lower].coreRows.lowerBound
                guard upperCoreEnd <= lowerCoreStart,
                      claimedBottoms.insert(upper).inserted, claimedTops.insert(lower).inserted else { throw review() }
                // A snapped envelope may graze the other line's core even when
                // the entire contested band is white. Never assign ink in that case.
                if upperCoreEnd > sharedTop || sharedBottom > lowerCoreStart {
                    let contested = sharedTop..<sharedBottom
                    try requireWhite(columns: envelopes[upper].columns, rows: contested)
                    try requireWhite(columns: envelopes[lower].columns, rows: contested)
                }
                let midpoint = upperCoreEnd + (lowerCoreStart - upperCoreEnd) / 2
                let seam = min(sharedBottom, max(sharedTop, midpoint))
                guard (upperCoreEnd...lowerCoreStart).contains(seam) else { throw review() }
                try requireWhite(columns: envelopes[upper].columns, rows: seam..<sharedBottom)
                try requireWhite(columns: envelopes[lower].columns, rows: sharedTop..<seam)
                ownedRows[upper] = ownedRows[upper].lowerBound..<seam
                ownedRows[lower] = seam..<ownedRows[lower].upperBound
            }
        }
        for index in envelopes.indices {
            try check()
            let columns = envelopes[index].columns, rows = ownedRows[index]
            let (left, right) = (columns.lowerBound, columns.upperBound)
            let (top, bottom) = (rows.lowerBound, rows.upperBound)
            let region = box(left, top, right, bottom)
            guard crop.contains(region),
                  !regions.contains(where: { !$0.intersection(region).isEmpty }) else { throw review() }
            var minColumn = right, minRow = bottom, maxColumn = -1, maxRow = -1
            var whiteCount = 0
            for row in top..<bottom {
                if row.isMultiple(of: 32) { try check() }
                for column in left..<right {
                    let offset = (row * width + column) * channels
                    var sample: UInt8 = 255
                    for channel in 0..<channels {
                        sample = min(sample, pixels[offset + channel])
                        cleared[offset + channel] = 255
                    }
                    if sample == 255 { whiteCount += 1 }
                    if sample < 160 {
                        minColumn = min(minColumn, column)
                        maxColumn = max(maxColumn, column)
                        minRow = min(minRow, row)
                        maxRow = max(maxRow, row)
                    }

                }
            }
            guard minColumn < maxColumn, minRow < maxRow,
                  whiteCount >= (right - left) * (bottom - top) / 2 else { throw review() }
            ink.append(box(minColumn, minRow, maxColumn + 1, maxRow + 1))
            regions.append(region)
        }
        // Audit every sample that intersects CropBox, including fractional
        // boundary pixels. Samples wholly outside it were never writable.
        let (visibleColumns, visibleRows) = coveringSamples(crop)
        for row in visibleRows {
            if row == visibleRows.lowerBound || row.isMultiple(of: 32) { try check() }
            let start = (row * width + visibleColumns.lowerBound) * channels
            let end = (row * width + visibleColumns.upperBound) * channels
            guard cleared[start..<end].allSatisfy({ $0 == 255 }) else { throw review() }
        }
        return Cleared(pixels: cleared, ink: ink, regions: regions)
    }

    private struct Carrier {
        let page: [Data: T035PDFValue]
        let resources: [Data: T035PDFValue]
        let requiresImageDetachment: Bool
        let imageAlias: Data
        let image: T035PDFReference
        let imageDictionary: [Data: T035PDFValue]
        let contents: [T035PDFReference]
        let width: Int
        let height: Int
        let channels: Int
        let pixels: Data
    }

    private static func imageCarrier(_ graph: T035PDFSyntax, pageRef: T035PDFReference, media: CGRect) throws -> Carrier {
        let page = try graph.dictionary(.reference(pageRef))
        guard let (resourceValue, inherited) = try effectiveResources(page, graph: graph),
              let (resources, indirectResources) = try carrierDictionary(resourceValue, graph: graph),
              Set(resources.keys).isSubset(of: keys(["XObject", "ProcSet"])),
              let imageValue = resources[key("XObject")],
              let (images, indirectImages) = try carrierDictionary(imageValue, graph: graph), images.count == 1,
              let (alias, value) = images.first, let imageName = String(data: alias, encoding: .utf8),
              case .reference(let image) = value,
              let contentValue = page[key("Contents")],
              case .stream(let fields, let raw) = try graph.object(image),
              Set(fields.keys).isSubset(of: keys(["Type", "Subtype", "Width", "Height", "ColorSpace",
                  "BitsPerComponent", "Length", "Filter", "DecodeParms", "Interpolate"])),
              fields[key("Type")] == name("XObject"), fields[key("Subtype")] == name("Image"),
              let colorSpace = fields[key("ColorSpace")], colorSpace == name("DeviceGray") || colorSpace == name("DeviceRGB"),
              fields[key("BitsPerComponent")] == .number("8"),
              fields[key("Interpolate")] == nil || fields[key("Interpolate")] == .boolean(false),
              let widthValue = fields[key("Width")], let width = graph.integer(widthValue),
              let heightValue = fields[key("Height")], let height = graph.integer(heightValue),
              (1...4096).contains(width), (1...4096).contains(height), width * height <= maxPixels else { throw review() }
        let (contents, program) = try scanProgram(contentValue, graph: graph)
        let tokens = try T033ContentObserver.tokens(program)
        guard tokens == [.op("q"), .number(Double(media.width)), .number(0), .number(0),
                         .number(Double(media.height)), .number(Double(media.minX)), .number(Double(media.minY)),
                         .op("cm"), .name(imageName), .op("Do"), .op("Q")]
        else { throw review() }
        let pixels = try graph.decodedStream(raw, dictionary: fields)
        let channels = colorSpace == name("DeviceGray") ? 1 : 3
        guard pixels.count == width * height * channels else { throw review() }
        return Carrier(page: page, resources: resources,
                       requiresImageDetachment: inherited || indirectResources || indirectImages,
                       imageAlias: alias,
                       image: image, imageDictionary: fields, contents: contents,
                       width: width, height: height, channels: channels, pixels: pixels)
    }

    private static func scanProgram(
        _ value: T035PDFValue, graph: T035PDFSyntax
    ) throws -> ([T035PDFReference], Data) {
        let entries: [T035PDFValue]
        switch value {
        case .reference(let reference):
            // Resolve exactly one array object. Never append to it: unselected
            // pages may use that same array with their own resources.
            if case .array(let values) = try graph.object(reference) {
                entries = values
            } else {
                return ([reference], try decodedScanStream(reference, graph: graph))
            }
        case .array(let values): entries = values
        default: throw review()
        }
        guard (1...16).contains(entries.count) else { throw review() }
        var references: [T035PDFReference] = []
        var program = Data()
        for entry in entries {
            guard case .reference(let reference) = entry else { throw review() }
            let bytes = try decodedScanStream(reference, graph: graph)
            // Keep lexical boundaries unambiguous, including a final comment
            // before the newly appended OCR stream. Do not synthesize separators.
            guard bytes.last == 10 || bytes.last == 13,
                  bytes.count <= 65_536 - program.count else { throw review() }
            references.append(reference)
            program.append(bytes)
        }
        return (references, program)
    }

    private static func decodedScanStream(_ reference: T035PDFReference, graph: T035PDFSyntax) throws -> Data {
        guard case .stream(let fields, let raw) = try graph.object(reference),
              Set(fields.keys).isSubset(of: keys(["Length", "Filter", "DecodeParms"])) else { throw review() }
        return try graph.decodedStream(raw, dictionary: fields)
    }

    // pageReferences() already checked the tree topology and Parent backlinks.
    // The nearest definition is authoritative; dictionaries are never merged.
    private static func effectiveResources(
        _ page: [Data: T035PDFValue], graph: T035PDFSyntax
    ) throws -> (T035PDFValue, inherited: Bool)? {
        if let value = page[key("Resources")] { return (value, false) }
        var parent = page[key("Parent")]
        for _ in 0..<32 {
            guard case .reference(let reference)? = parent,
                  case .dictionary(let fields) = try graph.object(reference),
                  fields[key("Type")] == name("Pages") else { return nil }
            if let value = fields[key("Resources")] { return (value, true) }
            parent = fields[key("Parent")]
        }
        return nil
    }

    // Accept direct dictionaries or one indirect object at each resource level.
    // Arbitrary reference chains and Forms are not resolved here.
    private static func carrierDictionary(
        _ value: T035PDFValue, graph: T035PDFSyntax
    ) throws -> (fields: [Data: T035PDFValue], indirect: Bool)? {
        switch value {
        case .dictionary(let fields): return (fields, false)
        case .reference(let reference):
            guard case .dictionary(let fields) = try graph.object(reference) else { return nil }
            return (fields, true)
        default: return nil
        }
    }

    private static func readObjects(_ graph: T035PDFSyntax, pageRefs: [T035PDFReference]) throws -> [T035PDFValue] {
        guard Set(graph.trailer.keys).isSubset(of: keys(["Root", "Size", "Info", "ID"])),
              let sizeValue = graph.trailer[key("Size")], let size = graph.integer(sizeValue),
              (2...T035PDFSyntax.maximumObjects).contains(size),
              Set(try graph.dictionary(graph.root).keys).isSubset(of: keys(["Type", "Pages", "Version"])) else {
            throw review()
        }
        if let id = graph.trailer[key("ID")] {
            guard case .array(let parts) = id, parts.count == 2,
                  parts.allSatisfy({ if case .string = $0 { return true }; return false }) else { throw review() }
        }
        let pageKeys = keys(["Type", "Parent", "Resources", "Contents", "MediaBox", "CropBox", "Rotate"])
        let treeKeys = keys(["Type", "Parent", "Kids", "Count", "Resources", "MediaBox", "CropBox", "Rotate"])
        var visited = Set<T035PDFReference>()
        for page in pageRefs {
            var node = page
            while visited.insert(node).inserted {
                let fields = try graph.dictionary(.reference(node))
                guard Set(fields.keys).isSubset(of: node == page ? pageKeys : treeKeys) else { throw review() }
                guard case .reference(let parent)? = fields[key("Parent")] else { break }
                node = parent
            }
        }
        // T035 admits a contiguous classic xref. This author only emits
        // generation zero and preserves all object numbers and graph edges.
        return try (1..<size).map {
            let object = try graph.object(.init(object: $0, generation: 0))
            if case .dictionary(let fields) = object,
               fields[key("ByteRange")] != nil || fields[key("Type")] == name("Sig") ||
               fields[key("Type")] == name("DocTimeStamp") {
                throw review()
            }
            return object
        }
    }

    private static func referenceCount(_ reference: T035PDFReference, in objects: [T035PDFValue],
                                       check: () throws -> Void) throws -> Int {
        func count(_ value: T035PDFValue) -> Int {
            switch value {
            case .reference(let item): return item == reference ? 1 : 0
            case .array(let items): return items.reduce(0) { $0 + count($1) }
            case .dictionary(let fields), .stream(let fields, _): return fields.values.reduce(0) { $0 + count($1) }
            default: return 0
            }
        }
        var total = 0
        for object in objects {
            try check()
            total += count(object)
            if total > 1 { break }
        }
        return total
    }

    private static func verify(
        _ bytes: Data, objects: [T035PDFValue], trailer: [Data: T035PDFValue],
        pageRefs: [T035PDFReference], pages: [VisionOCRService.Page], check: @escaping () throws -> Void
    ) throws {
        let saved = try T035PDFSyntax(bytes, safePoint: check)
        guard saved.trailer == trailer, try saved.pageReferences() == pageRefs,
              let provider = CGDataProvider(data: bytes as CFData), let cg = CGPDFDocument(provider),
              let document = PDFDocument(data: bytes), document.pageCount == pageRefs.count,
              cg.numberOfPages == pageRefs.count else { throw OperationError(code: .verificationFailed) }
        for (index, object) in objects.enumerated() {
            try check()
            guard try saved.object(.init(object: index + 1, generation: 0)) == object else {
                throw OperationError(code: .verificationFailed)
            }
        }
        for page in pages {
            try check()
            guard let cgPage = cg.page(at: page.sourceOrdinal + 1), geometry(cgPage) == page.geometry else {
                throw OperationError(code: .verificationFailed)
            }
            if page.status == .recognized {
                let extracted = document.page(at: page.sourceOrdinal)?.string ?? ""
                let lines = extracted.split(whereSeparator: \.isNewline).map(String.init)
                guard lines.sorted() == page.lines.map(\.text).sorted() else {
                    throw OperationError(code: .verificationFailed)
                }
            }
        }
    }

    private static func key(_ value: String) -> Data { Data(value.utf8) }
    private static func keys(_ values: [String]) -> Set<Data> { Set(values.map(key)) }
    private static func name(_ value: String) -> T035PDFValue { .name(key(value)) }
    private static func review() -> OperationError { OperationError(code: .fidelityRequiresReview) }

    private static func append(_ value: T035PDFValue, to objects: inout [T035PDFValue]) -> T035PDFReference {
        objects.append(value)
        return .init(object: objects.count, generation: 0)
    }

    private static func stream(_ bytes: Data, fields: [Data: T035PDFValue] = [:]) -> T035PDFValue {
        var dictionary = fields
        dictionary[key("Length")] = .number(String(bytes.count))
        return .stream(dictionary, bytes)
    }

    // Serialize only the already parsed classic-xref profile. Keep exact
    // numeric tokens, decoded name/string bytes, references and encoded streams.
    private static func save(
        _ objects: [T035PDFValue], trailer: [Data: T035PDFValue], version: UInt8, check: () throws -> Void
    ) throws -> Data {
        guard objects.count < T035PDFSyntax.maximumObjects else { throw OperationError(code: .resourceLimit) }
        var output = Data("%PDF-1.".utf8)
        output.append(version)
        output.append(contentsOf: [10, 37, 226, 227, 207, 211, 10])
        var offsets: [Int] = []
        func write(_ text: String) { output.append(contentsOf: text.utf8) }
        func dictionary(_ fields: [Data: T035PDFValue]) throws {
            write("<<")
            for (key, field) in fields.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
                write(" " + pdfName(key) + " ")
                try value(field)
            }
            write(" >>")
        }
        func value(_ object: T035PDFValue) throws {
            try check()
            switch object {
            case .null: write("null")
            case .boolean(let flag): write(flag ? "true" : "false")
            case .number(let number): write(number)
            case .name(let data): write(pdfName(data))
            case .string(let data):
                guard data.count <= (maxBytes - output.count) / 2 else { throw OperationError(code: .resourceLimit) }
                write("<" + hex(data) + ">")
            case .reference(let reference): write("\(reference.object) \(reference.generation) R")
            case .array(let values):
                write("[")
                for item in values { try value(item); write(" ") }
                write("]")
            case .dictionary(let fields): try dictionary(fields)
            case .stream(let fields, let bytes):
                try dictionary(fields)
                guard bytes.count <= maxBytes - output.count else { throw OperationError(code: .resourceLimit) }
                write("\nstream\n")
                output.append(bytes)
                write("\nendstream")
            }
            guard output.count <= maxBytes else { throw OperationError(code: .resourceLimit) }
        }
        for (index, object) in objects.enumerated() {
            offsets.append(output.count)
            write("\(index + 1) 0 obj\n")
            try value(object)
            write("\nendobj\n")
        }
        let xref = output.count
        write("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n")
        for offset in offsets { write(String(format: "%010d 00000 n \n", offset)) }
        write("trailer\n")
        try dictionary(trailer)
        write("\nstartxref\n\(xref)\n%%EOF\n")
        guard output.count <= maxBytes else { throw OperationError(code: .resourceLimit) }
        return output
    }

    private static let hexDigits = Array("0123456789ABCDEF".utf8)

    private static func hex(_ bytes: Data) -> String {
        var result: [UInt8] = []
        result.reserveCapacity(bytes.count * 2)
        for byte in bytes {
            result.append(hexDigits[Int(byte >> 4)])
            result.append(hexDigits[Int(byte & 15)])
        }
        return String(decoding: result, as: UTF8.self)
    }

    private static func pdfName(_ bytes: Data) -> String {
        let delimiters = Data("()<>[]{}/%#".utf8)
        var result: [UInt8] = [47]
        for byte in bytes {
            if (33...126).contains(byte), !delimiters.contains(byte) { result.append(byte) }
            else {
                result.append(35)
                result.append(hexDigits[Int(byte >> 4)])
                result.append(hexDigits[Int(byte & 15)])
            }
        }
        return String(decoding: result, as: UTF8.self)
    }
}
