import CryptoKit
import Foundation

// T054 values only: references describe selected inputs/evidence, never grant access.
nonisolated enum ConversionFormat: String, Codable, Sendable, CaseIterable {
    case pdf, docx, xlsx, pptx, csv, rtf, txt, png, jpeg, tiff, gif, xml, html
}
nonisolated enum ConversionDirection: String, Codable, Sendable { case create, export }
nonisolated enum ConversionRegistry {
    static let exports: [ConversionFormat] = [.docx, .xlsx, .pptx, .csv, .rtf, .txt, .png, .jpeg, .tiff, .gif, .xml, .html]
    static let inputs: [ConversionFormat] = [.pdf, .docx, .xlsx, .pptx, .png, .jpeg, .tiff, .gif, .rtf, .txt, .html]
    static func profile(_ format: ConversionFormat) -> String {
        switch format {
        case .pdf: "pdf"
        case .docx, .pptx: "editable-reconstruction-v1"
        case .xlsx: "typed-cells-v1"
        case .csv: "rfc4180-utf8"
        case .rtf: "attributed-text"
        case .txt: "utf8-reading-order"
        case .png: "sRGB-rgba8"
        case .jpeg: "sRGB-opaque8"
        case .tiff: "multipage-rgb8"
        case .gif: "static-per-page-indexed8"
        case .xml: "schemaVersion=1"
        case .html: "static-local-assets-v1"
        }
    }
}
nonisolated enum ConversionCombination: String, Codable, Sendable { case combined, separate }
nonisolated enum ConversionInputKind: String, Codable, Sendable { case selectedFile, blank, clipboard }
nonisolated enum ConversionPasteKind: String, Codable, Sendable { case text, image, pdf }
nonisolated enum ConversionStatus: String, Codable, Sendable { case complete, needsReview, failed, cancelled }
nonisolated enum OCRMode: String, Codable, Sendable { case searchable, editable }
nonisolated enum OCRTextRendering: String, Codable, Sendable { case visibleGlyphs, invisibleAlignedLayer }
nonisolated enum OCRReviewFlag: String, Codable, Sendable {
    case lowConfidence, unreadablePage, partialRecognition, languageUnsupported, assetsUnavailable, cancelled, workerFailed
}
nonisolated enum ConversionWarningReason: String, Codable, Sendable {
    case ambiguousTable, missingFormulaCache, unrenderableObject, providerUnqualified, providerUnavailable, fidelityLoss
}
nonisolated enum OCRRecognitionLevel: String, Codable, Sendable { case accurate }

private nonisolated enum ConversionAdmission {
    static func require(_ condition: Bool, _ code: OperationErrorCode = .unsupportedContent) throws(OperationError) {
        guard condition else { throw OperationError(code: code) }
    }
    static func text(_ value: String) throws(OperationError) {
        try require(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 4096)
    }
    static func dimension(_ value: Double) throws(OperationError) { try require(value.isFinite && value > 0 && value <= 14400) }
    static func pages(_ values: [PageID]) throws(OperationError) {
        try require(!values.isEmpty && values.count <= 10000, .resourceLimit)
    }
}

nonisolated struct ConversionSelection: Codable, Sendable, Equatable {
    let source: OperationSourceBinding
    let range: OrderedPageRange
    func validate() throws(OperationError) {
        try range.validatePayload()
    }
}

nonisolated extension ConversionSelection {
    func validate(primary: OperationSourceBinding, manifest: PageManifest? = nil) throws(OperationError) {
        try validate()
        try ConversionAdmission.require(source == primary, .revisionConflict)
        if let manifest { _ = try range.validated(in: manifest) }
    }
}

nonisolated struct ConversionResource: Codable, Sendable, Equatable {
    let resourceID: UUID
    let format: ConversionFormat
    let contentHash: String
    let byteCount: Int64
    func validate() throws(OperationError) {
        try FoundationValueAdmission.hash(contentHash)
        try ConversionAdmission.require(byteCount > 0)
        try ConversionAdmission.require(byteCount <= WorkerTransportCodec.maximumInputBytes, .resourceLimit)
        try ConversionAdmission.require(ConversionRegistry.inputs.contains(format), .unsupportedFormat)
    }
}

nonisolated struct ConversionTextLayout: Codable, Sendable, Equatable {
    let encoding: String
    let font: String
    let size: Double
    let width: Double
    let height: Double
    func validate() throws(OperationError) {
        try ConversionAdmission.require(encoding == "UTF-8")
        try ConversionAdmission.text(font)
        try ConversionAdmission.dimension(size); try ConversionAdmission.dimension(width); try ConversionAdmission.dimension(height)
    }
}

nonisolated struct ConversionSheetSelection: Codable, Sendable, Equatable {
    let ordinal: Int
    let range: String
    func validate() throws(OperationError) {
        try ConversionAdmission.require((0..<16384).contains(ordinal))
        let parts = range.split(separator: ":", omittingEmptySubsequences: false)
        try ConversionAdmission.require(parts.count == 2)
        func cell(_ value: Substring) -> (Int, Int)? {
            let letters = value.prefix { $0 >= "A" && $0 <= "Z" }
            let digits = value.dropFirst(letters.count)
            guard !letters.isEmpty, letters.count <= 3, !digits.isEmpty, digits.first != "0",
                  digits.allSatisfy({ $0 >= "0" && $0 <= "9" }), let row = Int(digits), (1...1048576).contains(row) else { return nil }
            let col = letters.utf8.reduce(0) { $0 * 26 + Int($1 - 64) }
            guard col <= 16384 else { return nil }; return (col, row)
        }
        guard let a = cell(parts[0]), let b = cell(parts[1]), a.0 <= b.0, a.1 <= b.1 else {
            throw OperationError(code: .unsupportedContent)
        }
    }
}

nonisolated struct ConversionInput: Codable, Sendable, Equatable {
    let kind: ConversionInputKind
    let resource: ConversionResource?
    let selection: ConversionSelection?
    let frames: [Int]?
    let layout: ConversionTextLayout?
    let sheets: [ConversionSheetSelection]?
    let width: Double?
    let height: Double?
    let pasteKind: ConversionPasteKind?
    let userInitiated: Bool?
    func validate() throws(OperationError) {
        switch kind {
        case .blank:
            try ConversionAdmission.require(resource == nil && selection == nil && frames == nil && layout == nil && sheets == nil && pasteKind == nil && userInitiated == nil)
            guard let width, let height else { throw OperationError(code: .unsupportedContent) }
            try ConversionAdmission.dimension(width); try ConversionAdmission.dimension(height)
        case .clipboard, .selectedFile:
            guard let resource else { throw OperationError(code: .unsupportedContent) }; try resource.validate()
            try ConversionAdmission.require(width == nil && height == nil)
            if kind == .clipboard {
                guard let pasteKind, userInitiated == true else { throw OperationError(code: .permissionDenied) }
                try ConversionAdmission.require((pasteKind == .text && resource.format == .txt) || (pasteKind == .image && resource.format == .png) || (pasteKind == .pdf && resource.format == .pdf))
                try ConversionAdmission.require(selection == nil && frames == nil && layout == nil && sheets == nil)
                return
            }
            try ConversionAdmission.require(pasteKind == nil && userInitiated == nil)
            if let selection { try selection.validate() }
            try ConversionAdmission.require((resource.format == .pdf) == (selection != nil))
            let raster = [ConversionFormat.png, .jpeg, .tiff, .gif].contains(resource.format)
            try ConversionAdmission.require(raster == (frames != nil))
            if let frames { try ConversionAdmission.require(!frames.isEmpty && frames.count <= 10000 && frames.allSatisfy { (0..<10000).contains($0) }) }
            let text = resource.format == .rtf || resource.format == .txt
            try ConversionAdmission.require(text == (layout != nil)); try layout?.validate()
            if let sheets {
                try ConversionAdmission.require(resource.format == .xlsx && !sheets.isEmpty && sheets.count <= 16384)
                for sheet in sheets { try sheet.validate() }
            }
        }
    }
}

nonisolated struct CreateCommand: Codable, Sendable, Equatable {
    let inputs: [ConversionInput]
    let combination: ConversionCombination
    let targetFormat: ConversionFormat
    func validate() throws(OperationError) {
        try ConversionAdmission.require(targetFormat == .pdf, .unsupportedFormat)
        try ConversionAdmission.require(!inputs.isEmpty && inputs.count <= 128, .resourceLimit)
        var resources: [UUID: ConversionResource] = [:]
        for input in inputs {
            try input.validate()
            if let resource = input.resource {
                if let previous = resources[resource.resourceID] { try ConversionAdmission.require(previous == resource, .sourceChanged) }
                resources[resource.resourceID] = resource
            }
        }
    }
}

nonisolated struct DOCXConversionSettings: Codable, Sendable, Equatable {
    let editableText: Bool
    let tables: Bool
    let images: Bool
    let pageBreaks: Bool
    func validate() throws(OperationError) {
        try ConversionAdmission.require(editableText)
    }
}

nonisolated struct XLSXConversionSettings: Codable, Sendable, Equatable {
    let typedCells: Bool
    let inferFormulas: Bool
    func validate() throws(OperationError) {
        try ConversionAdmission.require(typedCells && !inferFormulas)
    }
}

nonisolated struct PPTXConversionSettings: Codable, Sendable, Equatable {
    let editableText: Bool
    let rasterOnly: Bool
    func validate() throws(OperationError) {
        try ConversionAdmission.require(editableText && !rasterOnly)
    }
}

nonisolated struct CSVConversionSettings: Codable, Sendable, Equatable {
    let encoding: String
    let perTable: Bool
    let formulaPrefixes: String
    func validate() throws(OperationError) {
        try ConversionAdmission.require(encoding == "UTF-8" && perTable && formulaPrefixes == "neutralize")
    }
}

nonisolated struct RTFConversionSettings: Codable, Sendable, Equatable {
    let styles: Bool
    let readingOrder: String
    func validate() throws(OperationError) {
        try ConversionAdmission.require(styles && readingOrder == "explicit")
    }
}

nonisolated struct TXTConversionSettings: Codable, Sendable, Equatable {
    let encoding: String
    let pageSeparator: String
    let ocr: Bool
    func validate() throws(OperationError) {
        try ConversionAdmission.require(encoding == "UTF-8" && pageSeparator == "\u{000C}" && !ocr)
    }
}

nonisolated struct PNGConversionSettings: Codable, Sendable, Equatable {
    let dpi: Double
    let colorProfile: String
    let alpha: Bool
    let background: String
    func validate() throws(OperationError) {
        try ConversionAdmission.require(dpi.isFinite && (36...2400).contains(dpi) && colorProfile == "sRGB" && ((alpha && background == "transparent") || background == "white"))
    }
}

nonisolated struct JPEGConversionSettings: Codable, Sendable, Equatable {
    let dpi: Double
    let colorProfile: String
    let quality: Double
    let background: String
    func validate() throws(OperationError) {
        try ConversionAdmission.require(dpi.isFinite && (36...2400).contains(dpi) && colorProfile == "sRGB" && quality.isFinite && (0...1).contains(quality) && background == "white")
    }
}

nonisolated struct TIFFConversionSettings: Codable, Sendable, Equatable {
    let dpi: Double
    let colorProfile: String
    let frames: String
    let bitDepth: Int
    func validate() throws(OperationError) {
        try ConversionAdmission.require(dpi.isFinite && (36...2400).contains(dpi) && colorProfile == "sRGB" && ["multipage", "separate"].contains(frames) && bitDepth == 8)
    }
}

nonisolated struct GIFConversionSettings: Codable, Sendable, Equatable {
    let dpi: Double
    let frames: String
    let animation: Bool
    let paletteLoss: String
    func validate() throws(OperationError) {
        try ConversionAdmission.require(dpi.isFinite && (36...2400).contains(dpi) && frames == "separate" && !animation && paletteLoss == "review")
    }
}

nonisolated struct XMLConversionSettings: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let finiteCoordinates: Bool
    func validate() throws(OperationError) {
        try ConversionAdmission.require(schemaVersion == 1 && finiteCoordinates)
    }
}

nonisolated struct HTMLConversionSettings: Codable, Sendable, Equatable {
    let assets: String
    let scripts: Bool
    let remoteResources: Bool
    func validate() throws(OperationError) {
        try ConversionAdmission.require(assets == "local" && !scripts && !remoteResources)
    }
}

nonisolated enum ConversionOptions: Sendable, Equatable {
    case docx(DOCXConversionSettings)
    case xlsx(XLSXConversionSettings)
    case pptx(PPTXConversionSettings)
    case csv(CSVConversionSettings)
    case rtf(RTFConversionSettings)
    case txt(TXTConversionSettings)
    case png(PNGConversionSettings)
    case jpeg(JPEGConversionSettings)
    case tiff(TIFFConversionSettings)
    case gif(GIFConversionSettings)
    case xml(XMLConversionSettings)
    case html(HTMLConversionSettings)
    func validate() throws(OperationError) {
        switch self {
        case .docx(let value): try value.validate()
        case .xlsx(let value): try value.validate()
        case .pptx(let value): try value.validate()
        case .csv(let value): try value.validate()
        case .rtf(let value): try value.validate()
        case .txt(let value): try value.validate()
        case .png(let value): try value.validate()
        case .jpeg(let value): try value.validate()
        case .tiff(let value): try value.validate()
        case .gif(let value): try value.validate()
        case .xml(let value): try value.validate()
        case .html(let value): try value.validate()
        }
    }
    var format: ConversionFormat {
        switch self {
        case .docx: .docx
        case .xlsx: .xlsx
        case .pptx: .pptx
        case .csv: .csv
        case .rtf: .rtf
        case .txt: .txt
        case .png: .png
        case .jpeg: .jpeg
        case .tiff: .tiff
        case .gif: .gif
        case .xml: .xml
        case .html: .html
        }
    }
}

nonisolated struct ConversionLossReport: Codable, Sendable, Equatable {
    let reportID: UUID
    let source: OperationSourceBinding
    let pageIDs: [PageID]
    let changed: [String]
    let removed: [String]
    func validate() throws(OperationError) {
        try ConversionAdmission.pages(pageIDs)
        try ConversionAdmission.require(changed.count + removed.count <= 256, .resourceLimit)
        for value in changed + removed { try ConversionAdmission.text(value) }
    }
}

nonisolated struct ConversionFidelityConsent: Codable, Sendable, Equatable {
    let reportID: UUID
    let source: OperationSourceBinding
    let pageIDs: [PageID]
    let targetFormat: ConversionFormat
    let profile: String
    let accepted: Bool
    func validate() throws(OperationError) {
        try ConversionAdmission.pages(pageIDs)
        try ConversionAdmission.require(accepted, .fidelityRequiresReview)
        try ConversionAdmission.require(profile == ConversionRegistry.profile(targetFormat), .unsupportedFormat)
    }
}

nonisolated struct ConvertCommand: Codable, Sendable, Equatable {
    let selection: ConversionSelection
    let targetFormat: ConversionFormat
    let profile: String
    let options: ConversionOptions
    let lossReport: ConversionLossReport?
    let fidelityConsent: ConversionFidelityConsent?
    func validate() throws(OperationError) {
        try selection.validate(); try options.validate()
        try ConversionAdmission.require(ConversionRegistry.exports.contains(targetFormat) && options.format == targetFormat && profile == ConversionRegistry.profile(targetFormat), .unsupportedFormat)
        try lossReport?.validate(); try fidelityConsent?.validate()
        if let report = lossReport {
            try ConversionAdmission.require(report.source == selection.source && report.pageIDs == selection.range.pageIDs, .revisionConflict)
            if !report.changed.isEmpty || !report.removed.isEmpty {
                guard let consent = fidelityConsent else { throw OperationError(code: .fidelityRequiresReview) }
                try ConversionAdmission.require(consent.reportID == report.reportID && consent.source == report.source && consent.pageIDs == report.pageIDs && consent.targetFormat == targetFormat && consent.profile == profile, .fidelityRequiresReview)
            } else { try ConversionAdmission.require(fidelityConsent == nil) }
        } else { try ConversionAdmission.require(fidelityConsent == nil, .fidelityRequiresReview) }
    }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: FoundationValueKey.self)
        try c.encode(selection, forKey: FoundationValueKey("selection")); try c.encode(targetFormat, forKey: FoundationValueKey("targetFormat"))
        try c.encode(profile, forKey: FoundationValueKey("profile"))
        try c.encodeIfPresent(lossReport, forKey: FoundationValueKey("lossReport")); try c.encodeIfPresent(fidelityConsent, forKey: FoundationValueKey("fidelityConsent"))
        let e = c.superEncoder(forKey: FoundationValueKey("options"))
        switch options {
        case .docx(let value): try value.encode(to: e)
        case .xlsx(let value): try value.encode(to: e)
        case .pptx(let value): try value.encode(to: e)
        case .csv(let value): try value.encode(to: e)
        case .rtf(let value): try value.encode(to: e)
        case .txt(let value): try value.encode(to: e)
        case .png(let value): try value.encode(to: e)
        case .jpeg(let value): try value.encode(to: e)
        case .tiff(let value): try value.encode(to: e)
        case .gif(let value): try value.encode(to: e)
        case .xml(let value): try value.encode(to: e)
        case .html(let value): try value.encode(to: e)
        }
    }
}

nonisolated struct OCRConfig: Codable, Sendable, Equatable {
    let selection: ConversionSelection
    let sourceScan: ConversionResource
    let mode: OCRMode
    let languages: [String]
    let recognitionRevision: Int
    let recognitionLevel: OCRRecognitionLevel
    let rasterDPI: Double
    func validate() throws(OperationError) {
        try selection.validate(); try sourceScan.validate()
        try ConversionAdmission.require(sourceScan.format == .pdf, .unsupportedFormat)
        try ConversionAdmission.require(!languages.isEmpty && languages.count <= 32 && Set(languages).count == languages.count, .languageUnsupported)
        for language in languages {
            try ConversionAdmission.require(language.range(of: "^[a-z]{2,3}(-[A-Z][a-z]{3})?(-[A-Z]{2})?$", options: .regularExpression) != nil && !language.hasPrefix("zz"), .languageUnsupported)
        }
        try ConversionAdmission.require(recognitionRevision > 0 && recognitionRevision <= 1000)
        try ConversionAdmission.require(rasterDPI.isFinite && (36...2400).contains(rasterDPI))
    }
}

nonisolated struct ConversionProviderEvidence: Codable, Sendable, Equatable {
    let evidenceID: UUID
    let evidenceHash: String
    let providerID: String
    let providerVersion: ProviderVersion
    let subsetID: String
    let direction: ConversionDirection
    let format: ConversionFormat
    let profile: String
    let platform: CapabilityPlatform
    func validate() throws(OperationError) {
        try FoundationValueAdmission.hash(evidenceHash); try providerVersion.validate(); try platform.validate()
        try ConversionAdmission.text(providerID); try ConversionAdmission.text(subsetID)
        try ConversionAdmission.require(profile == ConversionRegistry.profile(format), .unsupportedFormat)
        try ConversionAdmission.require(direction == .export ? ConversionRegistry.exports.contains(format) : ConversionRegistry.inputs.contains(format), .unsupportedFormat)
    }
}

nonisolated struct OCRLanguageCertification: Codable, Sendable, Equatable {
    let language: String
    let recognitionRevision: Int
    let mode: OCRMode
    let platform: CapabilityPlatform
    let providerVersion: ProviderVersion
    let evidenceID: UUID
    let evidenceHash: String
    func validate() throws(OperationError) {
        try ConversionAdmission.text(language); try platform.validate(); try providerVersion.validate()
        try FoundationValueAdmission.hash(evidenceHash)
        try ConversionAdmission.require(recognitionRevision > 0)
    }
}

nonisolated struct OCRLanguageAvailability: Codable, Sendable, Equatable {
    let language: String
    let reason: OperationErrorCode
    func validate() throws(OperationError) {
        try ConversionAdmission.text(language)
        try ConversionAdmission.require([OperationErrorCode.providerUnavailable, .languageUnsupported].contains(reason))
    }
}

nonisolated struct OCRCapabilities: Codable, Sendable, Equatable {
    let platform: CapabilityPlatform
    let providerVersion: ProviderVersion
    let recognitionRevision: Int
    let runtimeSupported: [String]
    let unavailable: [OCRLanguageAvailability]
    let certifications: [OCRLanguageCertification]
    func validate() throws(OperationError) {
        try platform.validate(); try providerVersion.validate()
        try ConversionAdmission.require(recognitionRevision > 0)
        try ConversionAdmission.require(runtimeSupported.count <= 256 && Set(runtimeSupported).count == runtimeSupported.count)
        for language in runtimeSupported { try ConversionAdmission.text(language) }
        try ConversionAdmission.require(unavailable.count <= 256 && certifications.count <= 512, .resourceLimit)
        try ConversionAdmission.require(Set(unavailable.map(\.language)).count == unavailable.count)
        var tuples = Set<String>()
        for value in unavailable { try value.validate() }
        for value in certifications {
            try value.validate()
            try ConversionAdmission.require(value.platform == platform && value.providerVersion == providerVersion && value.recognitionRevision == recognitionRevision, .providerUnqualified)
            try ConversionAdmission.require(tuples.insert(value.language + ":" + value.mode.rawValue).inserted)
        }
    }
}

nonisolated extension OCRConfig {
    func validate(capabilities: OCRCapabilities) throws(OperationError) {
        try validate(); try capabilities.validate()
        try ConversionAdmission.require(recognitionRevision == capabilities.recognitionRevision, .providerUnavailable)
        for language in languages {
            try ConversionAdmission.require(capabilities.runtimeSupported.contains(language), .languageUnsupported)
            if let unavailable = capabilities.unavailable.first(where: { $0.language == language }) { throw OperationError(code: unavailable.reason) }
            try ConversionAdmission.require(capabilities.certifications.contains { $0.language == language && $0.mode == mode }, .providerUnqualified)
        }
    }
}

nonisolated struct ConversionArtifact: Codable, Sendable, Equatable {
    let artifactID: UUID
    let contentHash: String
    let byteCount: Int64
    let mediaType: String
    func validate() throws(OperationError) {
        try FoundationValueAdmission.hash(contentHash); try ConversionAdmission.text(mediaType)
        try ConversionAdmission.require(byteCount > 0 && byteCount <= WorkerTransportCodec.maximumStageBytes, .resourceLimit)
    }
}

nonisolated struct ConversionPageWarning: Codable, Sendable, Equatable {
    let pageID: PageID
    let reason: ConversionWarningReason
    func validate() throws(OperationError) {

    }
}

nonisolated struct ConversionResult: Codable, Sendable, Equatable {
    let operationID: UUID
    let source: OperationSourceBinding
    let format: ConversionFormat
    let version: Int
    let profile: String
    let providerEvidence: ConversionProviderEvidence?
    let settings: ConvertCommand
    let tableProvenance: [ConversionTableProvenance]
    var qualifiedProviderID: String? { providerEvidence?.providerID }
    var supportedSubsetID: String? { providerEvidence?.subsetID }
    let selectedPageIDs: [PageID]
    let status: ConversionStatus
    let validationStatus: ConversionStatus
    let warnings: [ConversionPageWarning]
    let lossReport: ConversionLossReport?
    let artifacts: [ConversionArtifact]
    let failure: OperationErrorCode?
    func validate() throws(OperationError) {
        try ConversionAdmission.require(version == 1 && ConversionRegistry.exports.contains(format) && profile == ConversionRegistry.profile(format), .unsupportedFormat)
        try settings.validate()
        try ConversionAdmission.require(settings.selection.source == source && settings.selection.range.pageIDs == selectedPageIDs && settings.targetFormat == format && settings.profile == profile, .revisionConflict)
        try ConversionAdmission.pages(selectedPageIDs)
        try ConversionAdmission.require(warnings.count <= 10000 && artifacts.count <= 10000, .resourceLimit)
        try ConversionAdmission.require(tableProvenance.count <= 10000, .resourceLimit)
        for table in tableProvenance {
            try table.validate()
            try ConversionAdmission.require(format == .csv && table.sourcePageIDs.allSatisfy { selectedPageIDs.contains($0) } && artifacts.contains { $0.artifactID == table.artifactID }, .verificationFailed)
        }
        if status == .complete && format == .csv { try ConversionAdmission.require(!tableProvenance.isEmpty, .verificationFailed) }
        for warning in warnings { try ConversionAdmission.require(selectedPageIDs.contains(warning.pageID), .revisionConflict) }
        for artifact in artifacts { try artifact.validate() }
        try ConversionAdmission.require(Set(artifacts.map(\.artifactID)).count == artifacts.count)
        if let lossReport {
            try lossReport.validate()
            try ConversionAdmission.require(lossReport.source == source && lossReport.pageIDs == selectedPageIDs, .revisionConflict)
        }
        if let evidence = providerEvidence {
            try evidence.validate()
            try ConversionAdmission.require(evidence.direction == .export && evidence.format == format && evidence.profile == profile, .providerUnqualified)
        }
        switch status {
        case .complete:
            try ConversionAdmission.require(validationStatus == .complete && warnings.isEmpty && failure == nil && !artifacts.isEmpty && lossReport != nil, .verificationFailed)
            try ConversionAdmission.require(providerEvidence != nil, .providerUnqualified)
            if let accepted = settings.lossReport {
                try ConversionAdmission.require(lossReport == accepted, .fidelityRequiresReview)
            } else if let lossReport {
                try ConversionAdmission.require(lossReport.changed.isEmpty && lossReport.removed.isEmpty, .fidelityRequiresReview)
            }
        case .needsReview:
            try ConversionAdmission.require(validationStatus == .needsReview && artifacts.isEmpty && failure == nil && (!warnings.isEmpty || lossReport != nil), .verificationFailed)
        case .failed:
            try ConversionAdmission.require(validationStatus == .failed && artifacts.isEmpty && failure != nil && failure != .cancelled, .verificationFailed)
        case .cancelled:
            try ConversionAdmission.require(validationStatus == .cancelled && artifacts.isEmpty && failure == .cancelled, .verificationFailed)
        }
    }
}

nonisolated extension ConversionResult {
    func validate(for request: OperationRequest, manifest: PageManifest) throws(OperationError) {
        try validate(); try request.validate()
        guard case .convert(let command) = request.command else { throw OperationError(code: .unsupportedContent) }
        try command.selection.validate(primary: OperationSourceBinding(sessionID: request.sessionID, revisionID: request.expectedRevisionID), manifest: manifest)
        try ConversionAdmission.require(operationID == request.operationID && source == command.selection.source && selectedPageIDs == command.selection.range.pageIDs && format == command.targetFormat && profile == command.profile && settings == command, .revisionConflict)

    }
}

nonisolated struct OCRRect: Codable, Sendable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    func validate() throws(OperationError) {
        try ConversionAdmission.require([x, y, width, height, x + width, y + height].allSatisfy { $0.isFinite } && width > 0 && height > 0)
    }
}

nonisolated struct OCRPageResult: Codable, Sendable, Equatable {

    let operationID: UUID
    let source: OperationSourceBinding
    let pageID: PageID
    let mode: OCRMode
    let language: String
    let sourceScanHash: String
    let status: ConversionStatus
    let lines: [String]
    let quads: [OCRRect]
    let confidence: Double
    let reviewFlags: [OCRReviewFlag]
    let textRendering: OCRTextRendering
    let failure: OperationErrorCode?
    func validate() throws(OperationError) {
        try FoundationValueAdmission.hash(sourceScanHash); try ConversionAdmission.text(language)
        try ConversionAdmission.require(confidence.isFinite && (0...1).contains(confidence))
        try ConversionAdmission.require(lines.count == quads.count && lines.count <= 10000 && reviewFlags.count <= 128, .resourceLimit)
        for line in lines { try ConversionAdmission.text(line) }; for quad in quads { try quad.validate() }
        try ConversionAdmission.require(mode == .editable ? textRendering == .visibleGlyphs : textRendering == .invisibleAlignedLayer)
        switch status {
        // Review classifications come from the qualified recognition policy, not raw scores.
        case .complete: try ConversionAdmission.require(!lines.isEmpty && reviewFlags.isEmpty && failure == nil, .verificationFailed)
        case .needsReview: try ConversionAdmission.require(!reviewFlags.isEmpty && failure == nil, .verificationFailed)
        case .failed: try ConversionAdmission.require(failure != nil && failure != .cancelled, .verificationFailed)
        case .cancelled: try ConversionAdmission.require(failure == .cancelled, .verificationFailed)
        }
    }
}

nonisolated extension OCRPageResult {
    func validate(for request: OperationRequest, manifest: PageManifest) throws(OperationError) {
        try validate(); try request.validate()
        guard case .ocr(let config) = request.command else { throw OperationError(code: .unsupportedContent) }
        try config.selection.validate(primary: OperationSourceBinding(sessionID: request.sessionID, revisionID: request.expectedRevisionID), manifest: manifest)
        try ConversionAdmission.require(operationID == request.operationID && source == config.selection.source && config.selection.range.pageIDs.contains(pageID) && mode == config.mode && config.languages.contains(language) && sourceScanHash == config.sourceScan.contentHash, .revisionConflict)
    }
}

nonisolated extension ConversionSelection {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["source", "range"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(source: try c.value(OperationSourceBinding.self, "source"),
            range: try c.value(OrderedPageRange.self, "range"))
        try validate()
    }
}

nonisolated extension ConversionResource {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["resourceID", "format", "contentHash", "byteCount"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(resourceID: try c.value(UUID.self, "resourceID"),
            format: try c.value(ConversionFormat.self, "format"),
            contentHash: try c.value(String.self, "contentHash"),
            byteCount: try c.value(Int64.self, "byteCount"))
        try validate()
    }
}

nonisolated extension ConversionTextLayout {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["encoding", "font", "size", "width", "height"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(encoding: try c.value(String.self, "encoding"),
            font: try c.value(String.self, "font"),
            size: try c.value(Double.self, "size"),
            width: try c.value(Double.self, "width"),
            height: try c.value(Double.self, "height"))
        try validate()
    }
}

nonisolated extension ConversionSheetSelection {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["ordinal", "range"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(ordinal: try c.value(Int.self, "ordinal"),
            range: try c.value(String.self, "range"))
        try validate()
    }
}

nonisolated extension ConversionInput {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["kind", "resource", "selection", "frames", "layout", "sheets", "width", "height", "pasteKind", "userInitiated"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(kind: try c.value(ConversionInputKind.self, "kind"),
            resource: try c.optional(ConversionResource.self, "resource"),
            selection: try c.optional(ConversionSelection.self, "selection"),
            frames: try c.optional([Int].self, "frames"),
            layout: try c.optional(ConversionTextLayout.self, "layout"),
            sheets: try c.optional([ConversionSheetSelection].self, "sheets"),
            width: try c.optional(Double.self, "width"),
            height: try c.optional(Double.self, "height"),
            pasteKind: try c.optional(ConversionPasteKind.self, "pasteKind"),
            userInitiated: try c.optional(Bool.self, "userInitiated"))
        try validate()
    }
}

nonisolated extension CreateCommand {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["inputs", "combination", "targetFormat"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(inputs: try c.value([ConversionInput].self, "inputs"),
            combination: try c.value(ConversionCombination.self, "combination"),
            targetFormat: try c.value(ConversionFormat.self, "targetFormat"))
        try validate()
    }
}

nonisolated extension DOCXConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["editableText", "tables", "images", "pageBreaks"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(editableText: try c.value(Bool.self, "editableText"),
            tables: try c.value(Bool.self, "tables"),
            images: try c.value(Bool.self, "images"),
            pageBreaks: try c.value(Bool.self, "pageBreaks"))
        try validate()
    }
}

nonisolated extension XLSXConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["typedCells", "inferFormulas"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(typedCells: try c.value(Bool.self, "typedCells"),
            inferFormulas: try c.value(Bool.self, "inferFormulas"))
        try validate()
    }
}

nonisolated extension PPTXConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["editableText", "rasterOnly"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(editableText: try c.value(Bool.self, "editableText"),
            rasterOnly: try c.value(Bool.self, "rasterOnly"))
        try validate()
    }
}

nonisolated extension CSVConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["encoding", "perTable", "formulaPrefixes"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(encoding: try c.value(String.self, "encoding"),
            perTable: try c.value(Bool.self, "perTable"),
            formulaPrefixes: try c.value(String.self, "formulaPrefixes"))
        try validate()
    }
}

nonisolated extension RTFConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["styles", "readingOrder"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(styles: try c.value(Bool.self, "styles"),
            readingOrder: try c.value(String.self, "readingOrder"))
        try validate()
    }
}

nonisolated extension TXTConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["encoding", "pageSeparator", "ocr"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(encoding: try c.value(String.self, "encoding"),
            pageSeparator: try c.value(String.self, "pageSeparator"),
            ocr: try c.value(Bool.self, "ocr"))
        try validate()
    }
}

nonisolated extension PNGConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["dpi", "colorProfile", "alpha", "background"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(dpi: try c.value(Double.self, "dpi"),
            colorProfile: try c.value(String.self, "colorProfile"),
            alpha: try c.value(Bool.self, "alpha"),
            background: try c.value(String.self, "background"))
        try validate()
    }
}

nonisolated extension JPEGConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["dpi", "colorProfile", "quality", "background"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(dpi: try c.value(Double.self, "dpi"),
            colorProfile: try c.value(String.self, "colorProfile"),
            quality: try c.value(Double.self, "quality"),
            background: try c.value(String.self, "background"))
        try validate()
    }
}

nonisolated extension TIFFConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["dpi", "colorProfile", "frames", "bitDepth"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(dpi: try c.value(Double.self, "dpi"),
            colorProfile: try c.value(String.self, "colorProfile"),
            frames: try c.value(String.self, "frames"),
            bitDepth: try c.value(Int.self, "bitDepth"))
        try validate()
    }
}

nonisolated extension GIFConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["dpi", "frames", "animation", "paletteLoss"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(dpi: try c.value(Double.self, "dpi"),
            frames: try c.value(String.self, "frames"),
            animation: try c.value(Bool.self, "animation"),
            paletteLoss: try c.value(String.self, "paletteLoss"))
        try validate()
    }
}

nonisolated extension XMLConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "finiteCoordinates"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(schemaVersion: try c.value(Int.self, "schemaVersion"),
            finiteCoordinates: try c.value(Bool.self, "finiteCoordinates"))
        try validate()
    }
}

nonisolated extension HTMLConversionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["assets", "scripts", "remoteResources"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(assets: try c.value(String.self, "assets"),
            scripts: try c.value(Bool.self, "scripts"),
            remoteResources: try c.value(Bool.self, "remoteResources"))
        try validate()
    }
}

nonisolated extension ConversionLossReport {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["reportID", "source", "pageIDs", "changed", "removed"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(reportID: try c.value(UUID.self, "reportID"),
            source: try c.value(OperationSourceBinding.self, "source"),
            pageIDs: try c.value([FoundationUUIDPayload].self, "pageIDs").map { PageID(rawValue: $0.rawValue) },
            changed: try c.value([String].self, "changed"),
            removed: try c.value([String].self, "removed"))
        try validate()
    }
}

nonisolated extension ConversionFidelityConsent {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["reportID", "source", "pageIDs", "targetFormat", "profile", "accepted"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(reportID: try c.value(UUID.self, "reportID"),
            source: try c.value(OperationSourceBinding.self, "source"),
            pageIDs: try c.value([FoundationUUIDPayload].self, "pageIDs").map { PageID(rawValue: $0.rawValue) },
            targetFormat: try c.value(ConversionFormat.self, "targetFormat"),
            profile: try c.value(String.self, "profile"),
            accepted: try c.value(Bool.self, "accepted"))
        try validate()
    }
}

nonisolated extension OCRConfig {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["selection", "sourceScan", "mode", "languages", "recognitionRevision", "recognitionLevel", "rasterDPI"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(selection: try c.value(ConversionSelection.self, "selection"),
            sourceScan: try c.value(ConversionResource.self, "sourceScan"),
            mode: try c.value(OCRMode.self, "mode"),
            languages: try c.value([String].self, "languages"),
            recognitionRevision: try c.value(Int.self, "recognitionRevision"),
            recognitionLevel: try c.value(OCRRecognitionLevel.self, "recognitionLevel"),
            rasterDPI: try c.value(Double.self, "rasterDPI"))
        try validate()
    }
}

nonisolated extension ConversionProviderEvidence {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["evidenceID", "evidenceHash", "providerID", "providerVersion", "subsetID", "direction", "format", "profile", "platform"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(evidenceID: try c.value(UUID.self, "evidenceID"),
            evidenceHash: try c.value(String.self, "evidenceHash"),
            providerID: try c.value(String.self, "providerID"),
            providerVersion: try c.value(ProviderVersion.self, "providerVersion"),
            subsetID: try c.value(String.self, "subsetID"),
            direction: try c.value(ConversionDirection.self, "direction"),
            format: try c.value(ConversionFormat.self, "format"),
            profile: try c.value(String.self, "profile"),
            platform: try c.value(CapabilityPlatform.self, "platform"))
        try validate()
    }
}

nonisolated extension OCRLanguageCertification {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["language", "recognitionRevision", "mode", "platform", "providerVersion", "evidenceID", "evidenceHash"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(language: try c.value(String.self, "language"),
            recognitionRevision: try c.value(Int.self, "recognitionRevision"),
            mode: try c.value(OCRMode.self, "mode"),
            platform: try c.value(CapabilityPlatform.self, "platform"),
            providerVersion: try c.value(ProviderVersion.self, "providerVersion"),
            evidenceID: try c.value(UUID.self, "evidenceID"),
            evidenceHash: try c.value(String.self, "evidenceHash"))
        try validate()
    }
}

nonisolated extension OCRLanguageAvailability {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["language", "reason"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(language: try c.value(String.self, "language"),
            reason: try c.value(OperationErrorCode.self, "reason"))
        try validate()
    }
}

nonisolated extension OCRCapabilities {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["platform", "providerVersion", "recognitionRevision", "runtimeSupported", "unavailable", "certifications"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(platform: try c.value(CapabilityPlatform.self, "platform"),
            providerVersion: try c.value(ProviderVersion.self, "providerVersion"),
            recognitionRevision: try c.value(Int.self, "recognitionRevision"),
            runtimeSupported: try c.value([String].self, "runtimeSupported"),
            unavailable: try c.value([OCRLanguageAvailability].self, "unavailable"),
            certifications: try c.value([OCRLanguageCertification].self, "certifications"))
        try validate()
    }
}

nonisolated extension ConversionArtifact {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["artifactID", "contentHash", "byteCount", "mediaType"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(artifactID: try c.value(UUID.self, "artifactID"),
            contentHash: try c.value(String.self, "contentHash"),
            byteCount: try c.value(Int64.self, "byteCount"),
            mediaType: try c.value(String.self, "mediaType"))
        try validate()
    }
}

nonisolated extension ConversionPageWarning {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["pageID", "reason"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(pageID: PageID(rawValue: try c.value(FoundationUUIDPayload.self, "pageID").rawValue),
            reason: try c.value(ConversionWarningReason.self, "reason"))
        try validate()
    }
}

nonisolated extension ConversionResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["operationID", "source", "format", "version", "profile", "providerEvidence", "settings", "tableProvenance", "selectedPageIDs", "status", "validationStatus", "warnings", "lossReport", "artifacts", "failure"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(operationID: try c.value(UUID.self, "operationID"),
            source: try c.value(OperationSourceBinding.self, "source"),
            format: try c.value(ConversionFormat.self, "format"),
            version: try c.value(Int.self, "version"),
            profile: try c.value(String.self, "profile"),
            providerEvidence: try c.optional(ConversionProviderEvidence.self, "providerEvidence"),
            settings: try c.value(ConvertCommand.self, "settings"),
            tableProvenance: try c.value([ConversionTableProvenance].self, "tableProvenance"),
            selectedPageIDs: try c.value([FoundationUUIDPayload].self, "selectedPageIDs").map { PageID(rawValue: $0.rawValue) },
            status: try c.value(ConversionStatus.self, "status"),
            validationStatus: try c.value(ConversionStatus.self, "validationStatus"),
            warnings: try c.value([ConversionPageWarning].self, "warnings"),
            lossReport: try c.optional(ConversionLossReport.self, "lossReport"),
            artifacts: try c.value([ConversionArtifact].self, "artifacts"),
            failure: try c.optional(OperationErrorCode.self, "failure"))
        try validate()
    }
}

nonisolated extension OCRRect {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["x", "y", "width", "height"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(x: try c.value(Double.self, "x"),
            y: try c.value(Double.self, "y"),
            width: try c.value(Double.self, "width"),
            height: try c.value(Double.self, "height"))
        try validate()
    }
}

nonisolated extension OCRPageResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["operationID", "source", "pageID", "mode", "language", "sourceScanHash", "status", "lines", "quads", "confidence", "reviewFlags", "textRendering", "failure"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(operationID: try c.value(UUID.self, "operationID"),
            source: try c.value(OperationSourceBinding.self, "source"),
            pageID: PageID(rawValue: try c.value(FoundationUUIDPayload.self, "pageID").rawValue),
            mode: try c.value(OCRMode.self, "mode"),
            language: try c.value(String.self, "language"),
            sourceScanHash: try c.value(String.self, "sourceScanHash"),
            status: try c.value(ConversionStatus.self, "status"),
            lines: try c.value([String].self, "lines"),
            quads: try c.value([OCRRect].self, "quads"),
            confidence: try c.value(Double.self, "confidence"),
            reviewFlags: try c.value([OCRReviewFlag].self, "reviewFlags"),
            textRendering: try c.value(OCRTextRendering.self, "textRendering"),
            failure: try c.optional(OperationErrorCode.self, "failure"))
        try validate()
    }
}

nonisolated extension DocumentCommand {
    /// Admission is not execution qualification. Legacy entrypoints call this
    /// before handling any unrelated input, descriptor or native operation.
    func requireImplementedExecution() throws(OperationError) {
        switch self {
        case .create, .convert, .ocr: throw OperationError(code: .providerUnavailable)
        default: return
        }
    }
}

nonisolated extension ConvertCommand {
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["selection", "targetFormat", "profile", "options", "lossReport", "fidelityConsent"])
        try WorkerTransportCodec.refuseNulls(c)
        let format = try c.value(ConversionFormat.self, "targetFormat")
        let d = try c.superDecoder(forKey: FoundationValueKey("options"))
        let options: ConversionOptions
        switch format {
        case .docx: options = .docx(try DOCXConversionSettings(from: d))
        case .xlsx: options = .xlsx(try XLSXConversionSettings(from: d))
        case .pptx: options = .pptx(try PPTXConversionSettings(from: d))
        case .csv: options = .csv(try CSVConversionSettings(from: d))
        case .rtf: options = .rtf(try RTFConversionSettings(from: d))
        case .txt: options = .txt(try TXTConversionSettings(from: d))
        case .png: options = .png(try PNGConversionSettings(from: d))
        case .jpeg: options = .jpeg(try JPEGConversionSettings(from: d))
        case .tiff: options = .tiff(try TIFFConversionSettings(from: d))
        case .gif: options = .gif(try GIFConversionSettings(from: d))
        case .xml: options = .xml(try XMLConversionSettings(from: d))
        case .html: options = .html(try HTMLConversionSettings(from: d))
        case .pdf: throw OperationError(code: .unsupportedFormat)
        }
        self.init(selection: try c.value(ConversionSelection.self, "selection"), targetFormat: format,
            profile: try c.value(String.self, "profile"), options: options,
            lossReport: try c.optional(ConversionLossReport.self, "lossReport"), fidelityConsent: try c.optional(ConversionFidelityConsent.self, "fidelityConsent"))
        try validate()
    }
}

nonisolated struct ConversionCapability: Codable, Sendable, Equatable {
    let direction: ConversionDirection
    let format: ConversionFormat
    let profile: String
    let platform: CapabilityPlatform
    let runtimeAvailable: Bool
    let qualificationState: QualificationState
    let providerEvidence: ConversionProviderEvidence?
    func validate() throws(OperationError) {
        try platform.validate()
        try ConversionAdmission.require(direction == .export ? ConversionRegistry.exports.contains(format) : ConversionRegistry.inputs.contains(format), .unsupportedFormat)
        try ConversionAdmission.require(profile == ConversionRegistry.profile(format), .unsupportedFormat)
        if let evidence = providerEvidence {
            try evidence.validate()
            try ConversionAdmission.require(evidence.direction == direction && evidence.format == format && evidence.profile == profile && evidence.platform == platform, .providerUnqualified)
        }
        try ConversionAdmission.require(qualificationState != .qualified || providerEvidence != nil, .providerUnqualified)
    }
}
nonisolated extension ConversionCapability {
    func requireReady() throws(OperationError) {
        try validate()
        try ConversionAdmission.require(runtimeAvailable, .providerUnavailable)
        try ConversionAdmission.require(qualificationState == .qualified && providerEvidence != nil, .providerUnqualified)
    }
}

nonisolated struct CreateResult: Codable, Sendable, Equatable {
    let operationID: UUID
    let source: OperationSourceBinding
    let combination: ConversionCombination
    let settings: CreateCommand
    let providerEvidence: [ConversionProviderEvidence]
    let inputResourceIDs: [UUID]
    let status: ConversionStatus
    let artifacts: [ConversionArtifact]
    let failure: OperationErrorCode?
    func validate() throws(OperationError) {
        try settings.validate()
        try ConversionAdmission.require(settings.combination == combination && inputResourceIDs == settings.inputs.compactMap { $0.resource?.resourceID }, .revisionConflict)
        try ConversionAdmission.require(inputResourceIDs.count <= 128 && artifacts.count <= 128 && providerEvidence.count <= 128, .resourceLimit)
        for evidence in providerEvidence { try evidence.validate(); try ConversionAdmission.require(evidence.direction == .create, .providerUnqualified) }
        if status == .complete {
            try ConversionAdmission.require(artifacts.count == (combination == .combined ? 1 : settings.inputs.count), .verificationFailed)
            for input in settings.inputs {
                let format = input.resource?.format ?? .pdf
                try ConversionAdmission.require(providerEvidence.contains { $0.format == format }, .providerUnqualified)
            }
        }
        for artifact in artifacts { try artifact.validate(); try ConversionAdmission.require(artifact.mediaType == "application/pdf") }
        try ConversionAdmission.require(Set(artifacts.map(\.artifactID)).count == artifacts.count)
        switch status {
        case .complete: try ConversionAdmission.require(failure == nil && !artifacts.isEmpty, .verificationFailed)
        case .needsReview: try ConversionAdmission.require(artifacts.isEmpty && failure == .fidelityRequiresReview, .verificationFailed)
        case .failed: try ConversionAdmission.require(artifacts.isEmpty && failure != nil && failure != .cancelled, .verificationFailed)
        case .cancelled: try ConversionAdmission.require(artifacts.isEmpty && failure == .cancelled, .verificationFailed)
        }
    }
}
nonisolated extension CreateResult {
    func validate(for request: OperationRequest) throws(OperationError) {
        try validate(); try request.validate()
        guard case .create(let command) = request.command else { throw OperationError(code: .unsupportedContent) }
        try ConversionAdmission.require(operationID == request.operationID && source == OperationSourceBinding(sessionID: request.sessionID, revisionID: request.expectedRevisionID) && combination == command.combination && settings == command && inputResourceIDs == command.inputs.compactMap { $0.resource?.resourceID }, .revisionConflict)
        if status == .complete {
            try ConversionAdmission.require(artifacts.count == (combination == .combined ? 1 : command.inputs.count), .verificationFailed)
        }
    }
}

nonisolated struct OCRResult: Codable, Sendable, Equatable {
    let operationID: UUID
    let source: OperationSourceBinding
    let selectedPageIDs: [PageID]
    let status: ConversionStatus
    let pages: [OCRPageResult]
    let failure: OperationErrorCode?
    func validate() throws(OperationError) {
        try ConversionAdmission.pages(selectedPageIDs)
        try ConversionAdmission.require(pages.count <= selectedPageIDs.count, .resourceLimit)
        for (page, expected) in zip(pages, selectedPageIDs) {
            try page.validate()
            try ConversionAdmission.require(page.operationID == operationID && page.source == source && page.pageID == expected, .revisionConflict)
        }
        switch status {
        case .complete: try ConversionAdmission.require(failure == nil && pages.count == selectedPageIDs.count && pages.allSatisfy { $0.status == .complete }, .verificationFailed)
        case .needsReview: try ConversionAdmission.require(failure == nil && (pages.count < selectedPageIDs.count || pages.contains { $0.status != .complete }), .verificationFailed)
        case .failed: try ConversionAdmission.require(failure != nil && failure != .cancelled, .verificationFailed)
        case .cancelled: try ConversionAdmission.require(failure == .cancelled, .verificationFailed)
        }
    }
}
nonisolated extension OCRResult {
    func validate(for request: OperationRequest, manifest: PageManifest, capabilities: OCRCapabilities) throws(OperationError) {
        try validate(); try request.validate()
        guard case .ocr(let config) = request.command else { throw OperationError(code: .unsupportedContent) }
        try config.selection.validate(primary: OperationSourceBinding(sessionID: request.sessionID, revisionID: request.expectedRevisionID), manifest: manifest)
        try ConversionAdmission.require(operationID == request.operationID && source == config.selection.source && selectedPageIDs == config.selection.range.pageIDs, .revisionConflict)
        for page in pages { try page.validate(for: request, manifest: manifest) }
        if status == .complete || pages.contains(where: { !$0.lines.isEmpty }) {
            try config.validate(capabilities: capabilities)
        }
    }
}
nonisolated extension ConversionCapability {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["direction", "format", "profile", "platform", "runtimeAvailable", "qualificationState", "providerEvidence"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(direction: try c.value(ConversionDirection.self, "direction"),
            format: try c.value(ConversionFormat.self, "format"),
            profile: try c.value(String.self, "profile"),
            platform: try c.value(CapabilityPlatform.self, "platform"),
            runtimeAvailable: try c.value(Bool.self, "runtimeAvailable"),
            qualificationState: try c.value(QualificationState.self, "qualificationState"),
            providerEvidence: try c.optional(ConversionProviderEvidence.self, "providerEvidence"))
        try validate()
    }
}
nonisolated extension CreateResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["operationID", "source", "combination", "settings", "providerEvidence", "inputResourceIDs", "status", "artifacts", "failure"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(operationID: try c.value(UUID.self, "operationID"),
            source: try c.value(OperationSourceBinding.self, "source"),
            combination: try c.value(ConversionCombination.self, "combination"),
            settings: try c.value(CreateCommand.self, "settings"),
            providerEvidence: try c.value([ConversionProviderEvidence].self, "providerEvidence"),
            inputResourceIDs: try c.value([UUID].self, "inputResourceIDs"),
            status: try c.value(ConversionStatus.self, "status"),
            artifacts: try c.value([ConversionArtifact].self, "artifacts"),
            failure: try c.optional(OperationErrorCode.self, "failure"))
        try validate()
    }
}
nonisolated extension OCRResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["operationID", "source", "selectedPageIDs", "status", "pages", "failure"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(operationID: try c.value(UUID.self, "operationID"),
            source: try c.value(OperationSourceBinding.self, "source"),
            selectedPageIDs: try c.value([FoundationUUIDPayload].self, "selectedPageIDs").map { PageID(rawValue: $0.rawValue) },
            status: try c.value(ConversionStatus.self, "status"),
            pages: try c.value([OCRPageResult].self, "pages"),
            failure: try c.optional(OperationErrorCode.self, "failure"))
        try validate()
    }
}

/// Extraction observations only. Table order follows the array; no formula inference.
nonisolated struct ConversionTableProvenance: Codable, Sendable, Equatable {
    let tableID: UUID
    let artifactID: UUID
    let sourcePageIDs: [PageID]
    let rowCount: Int
    let columnCount: Int
    func validate() throws(OperationError) {
        try ConversionAdmission.pages(sourcePageIDs)
        try ConversionAdmission.require((1...1048576).contains(rowCount) && (1...16384).contains(columnCount), .resourceLimit)
    }
}
nonisolated extension ConversionTableProvenance {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["tableID", "artifactID", "sourcePageIDs", "rowCount", "columnCount"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(tableID: try c.value(UUID.self, "tableID"), artifactID: try c.value(UUID.self, "artifactID"),
            sourcePageIDs: try c.value([FoundationUUIDPayload].self, "sourcePageIDs").map { PageID(rawValue: $0.rawValue) },
            rowCount: try c.value(Int.self, "rowCount"), columnCount: try c.value(Int.self, "columnCount"))
        try validate()
    }
}

// T063 descriptor metadata and explicit paste snapshots. Only the creation
// phase accepts these values. Selected input bytes travel by read-only FD.
nonisolated struct PDFCreationStageInputs: Codable, Sendable, Equatable {
    static let maximumPages = 64
    static let maximumPasteBytes = 256 * 1024
    static let textLayout = ConversionTextLayout(encoding: "UTF-8", font: "Helvetica", size: 12, width: 612, height: 792)

    let details: [Detail]

    nonisolated struct Detail: Codable, Sendable, Equatable {
        let manifest: PageManifest?
        let paste: Data?
        let slides: [Int]?
        let htmlImages: [HTMLImage]?

        init(manifest: PageManifest?, paste: Data?, slides: [Int]?, htmlImages: [HTMLImage]? = nil) {
            self.manifest = manifest
            self.paste = paste
            self.slides = slides
            self.htmlImages = htmlImages
        }
    }

    nonisolated struct HTMLImage: Codable, Sendable, Equatable {
        let identifier: String
        let selectionID: UUID
    }

    func validate(_ transport: WorkerTransportRequest) throws {
        guard case .create(let command) = transport.operation.command, command.combination == .combined,
              command.inputs.count == details.count,
              command.inputs.count <= WorkerTransportCodec.maximumSources else {
            throw OperationError(code: .unsupportedContent)
        }
        var primaryIDs: [UUID] = []
        var pasteCount = 0
        var imageSelectionIDs = Set<UUID>()
        for (input, detail) in zip(command.inputs, details) {
            if input.kind != .selectedFile {
                guard detail.manifest == nil, detail.slides == nil, detail.htmlImages == nil else { throw OperationError(code: .unsupportedContent) }
                if input.kind == .blank {
                    guard detail.paste == nil else { throw OperationError(code: .unsupportedContent) }
                    continue
                }
                guard let bytes = detail.paste, let resource = input.resource,
                      bytes.count <= Self.maximumPasteBytes - pasteCount else { throw OperationError(code: .resourceLimit) }
                pasteCount += bytes.count
                guard resource.byteCount == bytes.count, resource.contentHash == Self.digest(bytes) else {
                    throw OperationError(code: .sourceChanged)
                }
                continue
            }
            guard detail.paste == nil, let resource = input.resource,
                  let source = transport.sources.first(where: { $0.sessionID.rawValue == resource.resourceID }) else {
                throw OperationError(code: .verificationFailed)
            }
            if !primaryIDs.contains(resource.resourceID) { primaryIDs.append(resource.resourceID) }
            guard source.byteCount == resource.byteCount, source.revision.contentHash == resource.contentHash,
                  source.sessionID.rawValue == resource.resourceID else { throw OperationError(code: .sourceChanged) }
            if let selection = input.selection {
                guard let manifest = detail.manifest, manifest.pageIDs.count <= 1_000,
                      selection.range.pageIDs.count <= Self.maximumPages else { throw OperationError(code: .resourceLimit) }
                try selection.validate(primary: .init(sessionID: source.sessionID, revisionID: source.revision.revisionID), manifest: manifest)
            } else if detail.manifest != nil {
                throw OperationError(code: .unsupportedContent)
            }
            if let images = detail.htmlImages {
                guard resource.format == .html, (1...128).contains(images.count),
                      Set(images.map(\.identifier)).count == images.count,
                      images.allSatisfy({ (1...192).contains($0.identifier.utf8.count) }) else {
                    throw OperationError(code: .unsupportedContent)
                }
                imageSelectionIDs.formUnion(images.map(\.selectionID))
            }
            if let slides = detail.slides {
                guard resource.format == .pptx, (1...Self.maximumPages).contains(slides.count),
                      slides.allSatisfy({ (0..<Self.maximumPages).contains($0) }) else {
                    throw OperationError(code: .unsupportedContent)
                }
            }
            guard (input.frames?.count ?? 0) <= Self.maximumPages, (input.sheets?.count ?? 0) <= Self.maximumPages else {
                throw OperationError(code: .resourceLimit)
            }
        }
        let sourceIDs = transport.sources.map { $0.sessionID.rawValue }
        let assetIDs = Set(sourceIDs.dropFirst(primaryIDs.count))
        guard Set(sourceIDs).count == sourceIDs.count,
              sourceIDs.prefix(primaryIDs.count).elementsEqual(primaryIDs),
              assetIDs == imageSelectionIDs.subtracting(primaryIDs) else {
            throw OperationError(code: .verificationFailed)
        }
        let sourceBytes = transport.sources.reduce(Int64(0)) { $0 + $1.byteCount }
        guard sourceBytes + Int64(pasteCount) <= WorkerTransportCodec.maximumInputBytes else {
            throw OperationError(code: .resourceLimit)
        }
    }

    static func requestHash(_ request: FoundationStageRequest) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return digest(try encoder.encode(request))
    }

    static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated struct PDFCreationFidelity: Codable, Sendable, Equatable {
    enum State: String, Codable, Sendable { case observed, requiresReview, substituted, unsupported, unassessed }
    let property: String
    let state: State
    let reason: String
}

nonisolated struct PDFCreationStageResult: Codable, Sendable, Equatable {
    let artifact: WorkerStageReceipt
    let requestSHA256: String
    /// One page count and report list per original input occurrence, in order.
    let pageCounts: [Int]
    let fidelity: [[PDFCreationFidelity]]

    func validate(for request: FoundationStageRequest, stage: WorkerStageReceipt) throws {
        guard case .create(let command) = request.transport.operation.command,
              requestSHA256 == (try PDFCreationStageInputs.requestHash(request)),
              artifact == stage, stage.byteCount > 0, stage.byteCount <= request.transport.stage.byteLimit,
              pageCounts.count == command.inputs.count, fidelity.count == command.inputs.count,
              pageCounts.allSatisfy({ (1...PDFCreationStageInputs.maximumPages).contains($0) }),
              pageCounts.reduce(0, +) <= PDFCreationStageInputs.maximumPages else {
            throw OperationError(code: .verificationFailed)
        }
        for index in command.inputs.indices {
            let input = command.inputs[index]
            let details = request.pdfCreation?.details[index]
            let onePage: Int? = input.kind == .blank || input.pasteKind == .image ? 1 : nil
            let expectedPages = input.selection?.range.pageIDs.count ?? input.frames?.count ?? details?.slides?.count ?? onePage
            if let expected = expectedPages {
                guard pageCounts[index] == expected else { throw OperationError(code: .verificationFailed) }
            }
            guard (1...32).contains(fidelity[index].count),
                  fidelity[index].allSatisfy({ (1...32).contains($0.property.utf8.count)
                      && (1...512).contains($0.reason.utf8.count) }) else {
                throw OperationError(code: .verificationFailed)
            }
        }
    }
}

nonisolated extension PDFCreationStageInputs {
    init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["details"])
        try WorkerTransportCodec.refuseNulls(container)
        self.init(details: try container.value([Detail].self, "details"))
    }
}

nonisolated extension PDFCreationStageInputs.Detail {
    init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["manifest", "paste", "slides", "htmlImages"])
        try WorkerTransportCodec.refuseNulls(container)
        let manifest: PageManifest?
        if container.contains(FoundationValueKey("manifest")) {
            let value = try container.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("manifest"))
            try FoundationValueAdmission.refuseUnknownKeys(value, allowed: ["pageIDs"])
            manifest = PageManifest(pageIDs: try value.value([FoundationUUIDPayload].self, "pageIDs")
                .map { PageID(rawValue: $0.rawValue) })
        } else {
            manifest = nil
        }
        self.init(manifest: manifest, paste: try container.optional(Data.self, "paste"),
            slides: try container.optional([Int].self, "slides"),
            htmlImages: try container.optional([PDFCreationStageInputs.HTMLImage].self, "htmlImages"))
    }
}

nonisolated extension PDFCreationStageInputs.HTMLImage {
    init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["identifier", "selectionID"])
        try WorkerTransportCodec.refuseNulls(container)
        self.init(identifier: try container.value(String.self, "identifier"),
            selectionID: try container.value(UUID.self, "selectionID"))
    }
}

nonisolated extension PDFCreationStageResult {
    init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["artifact", "requestSHA256", "pageCounts", "fidelity"])
        try WorkerTransportCodec.refuseNulls(container)
        self.init(artifact: try container.value(WorkerStageReceipt.self, "artifact"),
            requestSHA256: try container.value(String.self, "requestSHA256"),
            pageCounts: try container.value([Int].self, "pageCounts"),
            fidelity: try container.value([[PDFCreationFidelity]].self, "fidelity"))
    }
}

nonisolated extension PDFCreationFidelity {
    init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["property", "state", "reason"])
        try WorkerTransportCodec.refuseNulls(container)
        self.init(property: try container.value(String.self, "property"), state: try container.value(State.self, "state"),
            reason: try container.value(String.self, "reason"))
    }
}
