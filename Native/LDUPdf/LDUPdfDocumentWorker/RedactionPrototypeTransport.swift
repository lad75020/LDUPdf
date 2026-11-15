import CryptoKit
import Foundation

#if DEBUG
/// Value conversion only; the existing job retains all lane/FD/watchdog ownership.
nonisolated enum RedactionPrototypeTransport {
    nonisolated struct Applied: Sendable {
        let candidate: RedactionPrototype.Candidate
        let review: FoundationRedactionReview
        let verification: FoundationRedactionVerification
    }
    static func independentRequest(_ stage: FoundationStageRequest) throws -> FoundationRedactionRequest {
        guard let payload = stage.redaction else { throw OperationError(code: .unsupportedContent) }
        let independent = try FoundationRedactionWire.expected(for: stage, regions: payload.request.regions, render: payload.request.render)
        guard independent == payload.request else { throw OperationError(code: .revisionConflict) }
        return independent
    }
    static func leafRequest(_ value: FoundationRedactionRequest) -> RedactionPrototypeRequest {
        var render = RedactionPrototypeRenderSettings()
        switch value.render.policy {
        case .coreGraphicsCropRGB8V1: render.policy = .coreGraphicsCropRGB8V1
        }
        render.dpi = value.render.dpi; render.edgeMarginPixels = value.render.edgeMarginPixels
        render.background = rgb(value.render.background); render.fill = rgb(value.render.fill)
        // Lower the leaf's actual pre-render/pre-encode budgets. In particular,
        // Source.withDocument sums deterministic PNG sizes BEFORE rendering pages.
        var limits = RedactionPrototypeLimits.hardMaximum
        limits.verification.maximumPages = limits.maximumPages
        limits.verification.maximumObjects = 2 + 3 * limits.maximumPages
        limits.verification.maximumDimension = 2_880
        limits.verification.maximumPointExtent = limits.maximumPointExtent
        limits.verification.maximumPixelsPerPage = limits.maximumPixelsPerPage
        limits.verification.maximumTotalPixels = limits.maximumTotalPixels
        limits.verification.maximumPNGBytesPerPage = FoundationRedactionWire.maximumPNGBytes
        limits.verification.maximumTotalPNGBytes = FoundationRedactionWire.maximumPNGBytes
        limits.verification.maximumPDFBytes = WorkerTransportCodec.maximumWireBytes
        return RedactionPrototypeRequest(binding: .init(operationID: value.binding.operationID,
            baseRevisionID: value.binding.baseRevisionID, baseSHA256: value.binding.baseSHA256),
            pageIDs: value.pageIDs, regions: value.regions.map {
                .init(pageID: $0.pageID, rect: rect($0.rect))
            }, render: render, limits: limits)
    }
    static func prepare(_ original: Data, request: FoundationRedactionRequest,
                        safePoint: () throws -> Void) throws -> FoundationRedactionReview {
        try mapped {
            try safePoint(); try request.validate()
            let leaf = leafRequest(request)
            let review = try RedactionPrototype.prepare(original, request: leaf, safePoint: safePoint)
            let result = try wire(review, request: request, leaf: leaf)
            try safePoint()
            return result
        }
    }
    static func apply(_ original: Data, request: FoundationRedactionRequest,
                      review: FoundationRedactionReview?, consent: FoundationRedactionConsent?,
                      safePoint: () throws -> Void, mode: FoundationQualificationMode?,
                      checkpoint: (Bool) -> Void) throws -> Applied {
        try mapped {
            try safePoint(); try request.validate()
            guard let review, let consent else { throw OperationError(code: .fidelityRequiresReview) }
            try review.validate()
            guard review.request == request else { throw OperationError(code: .verificationFailed) }
            // Digest covers every PNG, geometry, mask and sorted complete loss.
            // Construct worker-local consent only AFTER exact wire validation.
            try consent.validate(review: review)
            let leaf = leafRequest(request)
            let reviewed = leafReview(review, request: leaf)
            let accepted = RedactionPrototypeConsent(reviewed: reviewed,
                acknowledgedLosses: Set(RedactionPrototypeLoss.allCases))
            let fault: RedactionPrototypeFault
            switch mode {
            case .some(.redactionAppendTrailingByte): fault = .appendTrailingByte
            case .some(.redactionCorruptImage): fault = .corruptImage(pageIndex: 0)
            case .some(.redactionVerifierPixel): fault = .verifierPixel(stage: .coreGraphicsDraw, pageIndex: 0)
            default: fault = .none
            }
            let candidate = try RedactionPrototype.apply(original, request: leaf, review: reviewed,
                consent: accepted, safePoint: safePoint, observe: { event in
                    // These events come from actual leaf execution, never from a
                    // synthetic task. The leaf safePoint runs after each callback.
                    switch event {
                    case .verifierEntered: checkpoint(false)
                    case .verified: checkpoint(true)
                    default: break
                    }
                }, fault: fault)
            try safePoint()
            let regenerated = try wire(candidate.review, request: request, leaf: leaf)
            guard regenerated == review else { throw OperationError(code: .verificationFailed) }
            let verified = verification(candidate.verification)
            guard verified.binding == request.binding,
                  verified.pdfSHA256 == Data(SHA256.hash(data: candidate.pdf)),
                  verified.byteCount == candidate.pdf.count,
                  verified.accountedByteCount == candidate.pdf.count,
                  verified.objectCount == 2 + 3 * request.pageIDs.count,
                  verified.pages.count == regenerated.pages.count else { throw OperationError(code: .verificationFailed) }
            for (a, b) in zip(verified.pages, regenerated.pages) {
                guard a.pageID == b.pageID, a.widthPoints == b.widthPoints, a.heightPoints == b.heightPoints,
                      a.pixelWidth == b.pixelWidth, a.pixelHeight == b.pixelHeight,
                      a.decodedPixelSHA256 == b.sanitizedPixelSHA256,
                      a.coreGraphicsRenderSHA256 == b.sanitizedPixelSHA256,
                      a.pdfKitRenderSHA256 == b.sanitizedPixelSHA256 else { throw OperationError(code: .verificationFailed) }
            }
            try safePoint()
            return Applied(candidate: candidate, review: regenerated, verification: verified)
        }
    }

    private static func wire(_ value: RedactionPrototypeReview, request: FoundationRedactionRequest,
                             leaf: RedactionPrototypeRequest) throws -> FoundationRedactionReview {
        guard value.request == leaf, value.raster.binding == leaf.binding,
              value.losses == Set(RedactionPrototypeLoss.allCases) else { throw OperationError(code: .verificationFailed) }
        let result = FoundationRedactionReview(request: request, geometry: value.geometry.map {
            .init(pageID: $0.pageID, mediaBox: rect($0.mediaBox), cropBox: rect($0.cropBox),
                clockwiseRotation: $0.clockwiseRotation, widthPoints: $0.output.widthPoints, heightPoints: $0.output.heightPoints)
        }, pages: value.raster.pages.map {
            .init(pageID: $0.pageID, widthPoints: $0.geometry.widthPoints, heightPoints: $0.geometry.heightPoints,
                pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight, sanitizedPNG: $0.sanitizedPNG,
                sanitizedPixelSHA256: $0.sanitizedPixelSHA256, masks: $0.masks.map {
                    .init(x: $0.x, y: $0.y, width: $0.width, height: $0.height, fill: rgb($0.fill))
                })
        }, losses: FoundationRedactionWire.losses)
        try result.validate()
        return result
    }
    private static func leafReview(_ value: FoundationRedactionReview,
                                   request: RedactionPrototypeRequest) -> RedactionPrototypeReview {
        .init(request: request, geometry: value.geometry.map {
            .init(pageID: $0.pageID, mediaBox: rect($0.mediaBox), cropBox: rect($0.cropBox),
                clockwiseRotation: $0.clockwiseRotation,
                output: .init(widthPoints: $0.widthPoints, heightPoints: $0.heightPoints))
        }, raster: .init(binding: request.binding, pages: value.pages.map {
            .init(pageID: $0.pageID, geometry: .init(widthPoints: $0.widthPoints, heightPoints: $0.heightPoints),
                pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight, sanitizedPNG: $0.sanitizedPNG,
                sanitizedPixelSHA256: $0.sanitizedPixelSHA256, masks: $0.masks.map {
                    .init(x: $0.x, y: $0.y, width: $0.width, height: $0.height, fill: rgb($0.fill))
                })
        }), losses: Set(RedactionPrototypeLoss.allCases))
    }
    private static func verification(_ value: RuntimeRasterVerification) -> FoundationRedactionVerification {
        .init(binding: .init(operationID: value.binding.operationID, baseRevisionID: value.binding.baseRevisionID,
            baseSHA256: value.binding.baseSHA256), pdfSHA256: value.pdfSHA256, byteCount: value.byteCount,
            accountedByteCount: value.accountedByteCount, objectCount: value.objectCount, pages: value.pages.map {
                .init(pageID: $0.pageID, widthPoints: $0.geometry.widthPoints, heightPoints: $0.geometry.heightPoints,
                    pixelWidth: $0.pixelWidth, pixelHeight: $0.pixelHeight, decodedPixelSHA256: $0.decodedPixelSHA256,
                    coreGraphicsRenderSHA256: $0.coreGraphicsRenderSHA256, pdfKitRenderSHA256: $0.pdfKitRenderSHA256)
            })
    }
    private static func rect(_ r: FoundationRedactionRect) -> RedactionPrototypeRect { .init(x: r.x, y: r.y, width: r.width, height: r.height) }
    private static func rect(_ r: RedactionPrototypeRect) -> FoundationRedactionRect { .init(x: r.x, y: r.y, width: r.width, height: r.height) }
    private static func rgb(_ c: FoundationRedactionRGB) -> RuntimeRasterRGB8 { .init(red: c.red, green: c.green, blue: c.blue) }
    private static func rgb(_ c: RuntimeRasterRGB8) -> FoundationRedactionRGB { .init(red: c.red, green: c.green, blue: c.blue) }

    private static func mapped<T>(_ body: () throws -> T) throws -> T {
        do { return try body() }
        catch let error as RedactionPrototypeError {
            let code: OperationErrorCode
            switch error {
            case .resourceLimit, .invalidLimits: code = .resourceLimit
            case .sourceChanged: code = .sourceChanged
            case .consentRequired, .consentMismatch: code = .fidelityRequiresReview
            case .invalidPDF: code = .invalidPDF
            case .unsupportedGeometry, .unsupportedSource: code = .unsupportedContent
            default: code = .verificationFailed
            }
            throw OperationError(code: code)
        } catch let error as RuntimeRasterVerificationError {
            throw OperationError(code: error == .resourceLimit ? .resourceLimit : .verificationFailed)
        }
    }
}
#endif