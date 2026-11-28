import CoreGraphics
import Foundation

import PDFKit

/// Synchronous execution inside the existing signed foundation job.
nonisolated enum PDFCreationWorker {
    private struct PageFacts: Equatable {
        let media: CGRect
        let crop: CGRect
        let rotation: Int
        let text: String
        let rasterSample: String

        init(_ page: PDFPage) throws {
            media = page.bounds(for: .mediaBox)
            crop = page.bounds(for: .cropBox)
            rotation = page.rotation
            let extracted = page.string ?? ""
            guard extracted.utf8.count <= 256 * 1024 else { throw OperationError(code: .resourceLimit) }
            text = extracted
            guard [media, crop].allSatisfy({ !$0.isEmpty && [$0.minX, $0.minY, $0.maxX, $0.maxY].allSatisfy(\.isFinite) }),
                  let ref = page.pageRef else { throw OperationError(code: .verificationFailed) }
            rasterSample = try Self.sample(ref)
        }

        private static func sample(_ page: CGPDFPage) throws -> String {
            let edge = 128
            let canvas = CGRect(x: 0, y: 0, width: edge, height: edge)
            var pixels = Data(count: edge * edge * 4)
            try pixels.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
                guard let color = CGColorSpace(name: CGColorSpace.sRGB),
                      let context = CGContext(data: raw.baseAddress, width: edge, height: edge, bitsPerComponent: 8,
                        bytesPerRow: edge * 4, space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    throw OperationError(code: .verificationFailed)
                }
                context.setFillColor(gray: 1, alpha: 1)
                context.fill(canvas)
                // Normalize the same crop into the same sampling grid, including tiny
                // image-only pages. Quartz rectangle fitting need not scale pages up.
                let crop = page.getBoxRect(.cropBox)
                let rotation = ((page.rotationAngle % 360) + 360) % 360
                let swap = rotation == 90 || rotation == 270
                let sx = swap ? crop.height : crop.width
                let sy = swap ? crop.width : crop.height
                let scale = CGFloat(edge) / max(sx, sy)
                guard scale.isFinite, scale > 0, sx > 0, sy > 0 else {
                    throw OperationError(code: .verificationFailed)
                }
                let x = (CGFloat(edge) - sx * scale) / 2
                let y = (CGFloat(edge) - sy * scale) / 2
                let transform: CGAffineTransform
                switch rotation {
                case 0: transform = .init(a: scale, b: 0, c: 0, d: scale, tx: x - crop.minX * scale, ty: y - crop.minY * scale)
                case 90: transform = .init(a: 0, b: -scale, c: scale, d: 0, tx: x - crop.minY * scale, ty: y + crop.maxX * scale)
                case 180: transform = .init(a: -scale, b: 0, c: 0, d: -scale, tx: x + crop.maxX * scale, ty: y + crop.maxY * scale)
                case 270: transform = .init(a: 0, b: scale, c: -scale, d: 0, tx: x + crop.maxY * scale, ty: y - crop.minX * scale)
                default: throw OperationError(code: .unsupportedContent)
                }
                context.clip(to: CGRect(x: x, y: y, width: sx * scale, height: sy * scale))
                context.concatenate(transform)
                context.drawPDFPage(page)
            }
            return ReceiverCapabilities.hash(pixels)
        }
    }

    static func render(_ request: FoundationStageRequest, inputs: [Data], safePoint: @escaping () throws -> Void)
        throws -> (Data, PDFCreationStageResult) {
        guard case .create(let command) = request.transport.operation.command,
              let details = request.pdfCreation?.details, inputs.count == request.transport.sources.count else {
            throw OperationError(code: .verificationFailed)
        }
        let combined = PDFDocument()

        var counts: [Int] = []
        var reports: [[PDFCreationFidelity]] = []
        var expected: [PageFacts] = []
        var retainedDocuments: [PDFDocument] = []
        var pages: [PDFPage] = []
        for (input, detail) in zip(command.inputs, details) {
            try safePoint()
            let bytes: Data
            let ordinals: [Int]?
            let fidelity: [PDFCreationFidelity]
            if input.kind == .blank {
                guard let width = input.width, let height = input.height else { throw OperationError(code: .verificationFailed) }
                bytes = try blank(width: width, height: height)
                ordinals = [0]
                fidelity = [.init(property: "geometry", state: .observed, reason: "Blank page uses the requested dimensions in PDF points.")]
            } else {
                guard let resource = input.resource else { throw OperationError(code: .verificationFailed) }
                let source: WorkerSourceDescriptor?
                let captured: Data
                if input.kind == .selectedFile {
                    guard let sourceIndex = request.transport.sources.firstIndex(where: {
                        $0.sessionID.rawValue == resource.resourceID
                    }) else { throw OperationError(code: .verificationFailed) }
                    source = request.transport.sources[sourceIndex]
                    captured = inputs[sourceIndex]
                } else {
                    source = nil
                    guard let paste = detail.paste else { throw OperationError(code: .verificationFailed) }
                    captured = paste
                }
                if resource.format == .pdf {
                    try admitPDF(captured, safePoint: safePoint)
                    bytes = captured
                    if let selection = input.selection, let manifest = detail.manifest, let source {
                        let inspection = try PDFEngine.inspectComparison(bytes, source: source, manifest: manifest,
                            credential: nil, safePoint: safePoint).inspection
                        guard inspection.signatureCount == 0 else { throw OperationError(code: .fidelityRequiresReview) }
                        let map = Dictionary(uniqueKeysWithValues: manifest.pageIDs.enumerated().map { ($0.element, $0.offset) })
                        ordinals = try selection.range.pageIDs.map { id in
                            guard let ordinal = map[id] else { throw OperationError(code: .revisionConflict) }
                            return ordinal
                        }
                    } else {
                        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
                        guard let signatures = facts["signatureCount"] as? NSNumber, signatures.intValue == 0 else {
                            throw OperationError(code: .fidelityRequiresReview)
                        }
                        ordinals = nil
                    }
                    fidelity = [.init(property: "metadata", state: .requiresReview,
                        reason: "Creation copies selected pages. Document metadata, outlines and document-level behavior are outside this page-copy profile.")]
                } else {
                    var images: [String: Data] = [:]
                    for binding in detail.htmlImages ?? [] {
                        guard StaticHTMLGrammar.assetFormat(binding.identifier) != nil,
                              let index = request.transport.sources.firstIndex(where: {
                                  $0.sessionID.rawValue == binding.selectionID
                              }) else {
                            throw OperationError(code: .unsupportedContent)
                        }
                        images[binding.identifier] = inputs[index]
                    }
                    let converted = try convert(captured, format: resource.format, input: input,
                        detail: detail, htmlImages: images, safePoint: safePoint)
                    bytes = converted.0
                    ordinals = nil
                    fidelity = converted.1
                }
            }
            let document = try PDFKitStage.authenticated(bytes, credential: nil)
            if input.pasteKind == .pdf {
                guard document.allowsCopying else { throw OperationError(code: .permissionDenied) }
            }
            guard document.pageCount > 0, document.pageCount <= 1_000 else { throw OperationError(code: .resourceLimit) }
            let selected = ordinals ?? Array(0..<document.pageCount)
            guard selected.count <= PDFCreationStageInputs.maximumPages - expected.count else {
                throw OperationError(code: .resourceLimit)
            }
            retainedDocuments.append(document)
            var seen = Set<Int>()
            for ordinal in selected {
                try safePoint()
                let owner: PDFDocument
                if seen.insert(ordinal).inserted { owner = document }
                else {
                    owner = try PDFKitStage.authenticated(bytes, credential: nil)
                    retainedDocuments.append(owner)
                }
                guard let page = owner.page(at: ordinal) else { throw OperationError(code: .verificationFailed) }
                guard page.annotations.isEmpty else { throw OperationError(code: .unsupportedContent) }
                expected.append(try PageFacts(page))
                pages.append(page)
            }
            counts.append(selected.count)
            reports.append(fidelity)
        }
        for page in pages {
            try safePoint()
            combined.insert(page, at: combined.pageCount)
        }
        try safePoint()
        let output = try withExtendedLifetime(retainedDocuments) {
            guard let bytes = combined.dataRepresentation() else { throw OperationError(code: .verificationFailed) }
            return bytes
        }
        guard output.count <= request.transport.stage.byteLimit else { throw OperationError(code: .resourceLimit) }
        let reopened = try PDFKitStage.authenticated(output, credential: nil)
        guard let provider = CGDataProvider(data: output as CFData), let quartz = CGPDFDocument(provider),
              quartz.numberOfPages == expected.count, reopened.pageCount == expected.count else {
            throw OperationError(code: .verificationFailed)
        }
        for (index, facts) in expected.enumerated() {
            try safePoint()
            guard quartz.page(at: index + 1) != nil, let page = reopened.page(at: index),
                  try PageFacts(page) == facts, page.annotations.isEmpty else {
                throw OperationError(code: .verificationFailed)
            }
        }
        let receipt = WorkerStageReceipt(contentHash: ReceiverCapabilities.hash(output), byteCount: Int64(output.count))
        let result = PDFCreationStageResult(artifact: receipt, requestSHA256: try PDFCreationStageInputs.requestHash(request),
            pageCounts: counts, fidelity: reports)
        try result.validate(for: request, stage: receipt)
        return (output, result)
    }

    private static func admitPDF(_ bytes: Data, safePoint: () throws -> Void) throws {
        guard bytes.starts(with: "%PDF-".utf8), let provider = CGDataProvider(data: bytes as CFData),
              let document = CGPDFDocument(provider), let catalog = document.catalog else {
            throw OperationError(code: .invalidPDF)
        }
        guard !document.isEncrypted else { throw OperationError(code: .permissionDenied) }
        for key in ["OpenAction", "AA", "AcroForm", "Names", "OCProperties", "StructTreeRoot", "Perms"] {
            guard !contains(catalog, key) else { throw OperationError(code: .unsupportedContent) }
        }
        guard (1...1_000).contains(document.numberOfPages) else { throw OperationError(code: .resourceLimit) }
        for index in 1...document.numberOfPages {
            try safePoint()
            guard let dictionary = document.page(at: index)?.dictionary,
                  !contains(dictionary, "AA"), !contains(dictionary, "Annots") else {
                throw OperationError(code: .unsupportedContent)
            }
        }
    }

    private static func contains(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
        var value: CGPDFObjectRef?
        return key.withCString { CGPDFDictionaryGetObject(dictionary, $0, &value) }
    }

    private static func blank(width: Double, height: Double) throws -> Data {
        let bytes = NSMutableData()
        var media = CGRect(x: 0, y: 0, width: width, height: height)
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &media, nil) else {
            throw OperationError(code: .verificationFailed)
        }
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.closePDF()
        return bytes as Data
    }

    private static func convert(_ bytes: Data, format: ConversionFormat, input: ConversionInput,
                                detail: PDFCreationStageInputs.Detail, htmlImages: [String: Data], safePoint: @escaping () throws -> Void)
        throws -> (Data, [PDFCreationFidelity]) {
        let result: (Data, [DocumentLayout.Report])
        do {
            switch format {
            case .docx:
                let output = try WordAdapter.docxToPDF(bytes, checkCancellation: safePoint)
                result = (output.data, output.reports)
            case .xlsx:
                let package = try ConversionOOXMLPackage(bytes, safePoint: safePoint)
                guard package.family == .excel, let main = package.parts[package.mainPart] else {
                    throw OperationError(code: .unsupportedFormat)
                }
                let sheets = try ExcelXML.read(main, check: safePoint).require("sheets").children
                func selection(_ ordinal: Int, range: String?) throws -> ExcelAdapter.Selection {
                    guard sheets.indices.contains(ordinal), let name = sheets[ordinal].attributes["name"] else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    return ExcelAdapter.Selection(sheet: name, range: range)
                }
                let selections: [ExcelAdapter.Selection]
                if let choices = input.sheets {
                    selections = try choices.map { try selection($0.ordinal, range: $0.range) }
                } else {
                    selections = try sheets.indices.map { try selection($0, range: nil) }
                }
                let output = try ExcelAdapter.xlsxToPDF(bytes, selections: selections, checkCancellation: safePoint)
                result = (output.data, output.reports)
            case .pptx:
                let package = try ConversionOOXMLPackage(bytes, safePoint: safePoint)
                guard package.family == .powerPoint else { throw OperationError(code: .unsupportedFormat) }
                let count = package.relationships[package.mainPart]?.values.filter { $0.kind == "slide" }.count ?? 0
                guard (1...PDFCreationStageInputs.maximumPages).contains(count) else { throw OperationError(code: .resourceLimit) }
                let output = try PresentationAdapter.pptxToPDF(bytes, slideOrdinals: detail.slides ?? Array(0..<count),
                    checkCancellation: safePoint)
                result = (output.data, output.reports)
            case .txt, .rtf:
                if let layout = input.layout, layout != PDFCreationStageInputs.textLayout {
                    throw OperationError(code: .unsupportedContent)
                }
                let output = try TextAdapter.toPDF(bytes, format: format == .txt ? .txt : .rtf, checkCancellation: safePoint)
                result = (output.data, output.reports)
            case .png, .jpeg, .tiff, .gif:
                let output = try RasterAdapter.toPDF(bytes, format: format, frameOrdinals: input.frames ?? [0],
                    checkCancellation: safePoint)
                guard output.artifacts.count == 1, let artifact = output.artifacts.first else {
                    throw OperationError(code: .verificationFailed)
                }
                result = (artifact.data, output.reports)
            case .html:
                let output = try StaticHTMLAdapter.toPDF(bytes, localImages: htmlImages, checkCancellation: safePoint)
                result = (output.pdf, output.reports)
            default: throw OperationError(code: .unsupportedFormat)
            }
        } catch let error as OperationError {
            throw error
        } catch WordAdapter.Failure.resourceLimit, ExcelAdapter.Failure.resourceLimit, PresentationAdapter.Failure.resourceLimit,
                TextAdapter.Failure.resourceLimit, RasterAdapter.Failure.resourceLimit, StaticHTMLAdapter.Failure.resourceLimit {
            throw OperationError(code: .resourceLimit)
        } catch ExcelAdapter.Failure.missingFormulaCache {
            throw OperationError(code: .fidelityRequiresReview)
        } catch {
            throw OperationError(code: .unsupportedContent)
        }
        return (result.0, result.1.map { report in
            let state: PDFCreationFidelity.State = switch report.state {
            case .observed: .observed
            case .requiresReview: .requiresReview
            case .substituted: .substituted
            case .unsupported: .unsupported
            case .unassessed: .unassessed
            }
            return .init(property: report.property.rawValue, state: state, reason: report.reason)
        })
    }
}
