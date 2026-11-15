import Foundation

// T021 worker-local qualification values, NOT the T075-T080 domain/XPC schema.
nonisolated struct RedactionPrototypeRect: Sendable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}

nonisolated struct RedactionPrototypeRegion: Sendable, Equatable {
    var pageID: UUID
    /// Displayed crop, AFTER clockwise PDF Rotate normalization, top-left points.
    var rect: RedactionPrototypeRect
}

nonisolated enum RedactionPrototypeRenderPolicy: String, Sendable, Equatable {
    /// DeviceRGB8, opaque background, no AA, interpolation none, crop/Rotate baked in.
    case coreGraphicsCropRGB8V1
}

nonisolated struct RedactionPrototypeRenderSettings: Sendable, Equatable {
    var policy: RedactionPrototypeRenderPolicy = .coreGraphicsCropRGB8V1
    /// Prototype admits exactly 72 or 144; no silent DPI/quality fallback.
    var dpi: Double = 72
    var background = RuntimeRasterRGB8(red: 255, green: 255, blue: 255)
    var fill = RuntimeRasterRGB8(red: 0, green: 0, blue: 0)
    /// Integer pixel margin, 1...16, applied outward AFTER floor/ceil projection.
    var edgeMarginPixels = 1
}

/// Positive, lowerable-only caps. RuntimeRasterLimits also apply independently.
nonisolated struct RedactionPrototypeLimits: Sendable, Equatable {
    var maximumSourceBytes = 16 * 1024 * 1024
    var maximumPages = 8
    var maximumRegions = 256
    var maximumPointExtent = 1_440
    var maximumPixelsPerPage = 1_000_000
    var maximumTotalPixels = 2_000_000
    var verification = RuntimeRasterLimits.hardMaximum
    static let hardMaximum = RedactionPrototypeLimits()
}

nonisolated struct RedactionPrototypeRequest: Sendable, Equatable {
    /// Independent operation/revision/hash supplied by the admitted foundation job.
    var binding: RuntimeRasterBinding
    /// COMPLETE source order, including pages without marks. UUIDs must be unique.
    var pageIDs: [UUID]
    var regions: [RedactionPrototypeRegion]
    var render = RedactionPrototypeRenderSettings()
    var limits = RedactionPrototypeLimits.hardMaximum
}

nonisolated struct RedactionPrototypePageGeometry: Sendable, Equatable {
    var pageID: UUID
    var mediaBox: RedactionPrototypeRect
    var cropBox: RedactionPrototypeRect
    var clockwiseRotation: Int
    /// Output has equal origin media/crop boxes and rotation zero; rotation baked in.
    var output: RuntimeRasterGeometry
}

nonisolated enum RedactionPrototypeLoss: String, CaseIterable, Sendable, Hashable {
    case searchableText, vectorEditability, forms, links, metadata
    case annotations, attachments, hiddenLayers, thumbnails, previousRevisions
    case privateOriginalsAndBackupsRemainUnsanitized
}

/// No PDF candidate or publication authority is available from prepare.
/// Contains sanitized PNGs only; never unmasked raster bytes/native handles.
nonisolated struct RedactionPrototypeReview: Sendable, Equatable {
    var request: RedactionPrototypeRequest
    var geometry: [RedactionPrototypePageGeometry]
    var raster: RuntimeRasterManifest
    var losses: Set<RedactionPrototypeLoss>
}

/// Caller supplies this only after explicit whole-document loss review/acceptance.
/// Type construction alone proves no user interaction. No Boolean approval field.
nonisolated struct RedactionPrototypeConsent: Sendable, Equatable {
    var reviewed: RedactionPrototypeReview
    var acknowledgedLosses: Set<RedactionPrototypeLoss>
}

nonisolated enum RedactionPrototypeError: String, Error, Sendable, Equatable {
    case notImplemented, invalidRequest, invalidLimits, resourceLimit, sourceChanged
    case bindingMismatch, invalidPDF, unsupportedGeometry, unsupportedSource
    case consentRequired, consentMismatch, reviewMismatch
}

#if DEBUG
/// Per-call, synchronous, nonescaping qualification observations; no new owner.
nonisolated enum RedactionPrototypeEvent: Sendable, Equatable {
    case sourceValidated
    case renderBegan(Int), pixelsSanitized(Int), pageEncoded(Int), renderEnded(Int)
    case verifierEntered
    case verifierNative(RuntimeRasterNativeStage, Int)
    case verified, candidateReady
}

/// Mutate actual produced bytes immediately before the real verifier, or use
/// T020's native returned-pixel perturbation. Never inject a success/receipt.
nonisolated enum RedactionPrototypeFault: Sendable, Equatable {
    case none, appendTrailingByte
    case corruptImage(pageIndex: Int)
    case verifierPixel(stage: RuntimeRasterNativeStage, pageIndex: Int)
}
#endif
