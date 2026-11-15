import CoreGraphics
import Foundation

/// Synchronous worker-local leaf. Caller owns the existing native lane, source
/// authorization, watchdog and descriptors. No I/O or retained native state.
nonisolated enum RedactionPrototype {
    nonisolated struct Candidate: Sendable {
        let pdf: Data
        let review: RedactionPrototypeReview
        let verification: RuntimeRasterVerification
        fileprivate init(pdf: Data, review: RedactionPrototypeReview,
                         verification: RuntimeRasterVerification) {
            self.pdf = pdf; self.review = review; self.verification = verification
        }
    }

    // Internal observations exist in every configuration; only DEBUG exposes a
    // caller hook. No path can inject a renderer, verifier, receipt or Candidate.
    private enum Event {
        case sourceValidated, renderBegan(Int), pixelsSanitized(Int), pageEncoded(Int), renderEnded(Int)
    }

    static func prepare(_ source: Data, request: RedactionPrototypeRequest,
                        safePoint: () throws -> Void) throws -> RedactionPrototypeReview {
        try RedactionPrototypeSource.withDocument(source, request: request, safePoint: safePoint) { document, plans in
            try rebuild(document, plans: plans, request: request, safePoint: safePoint,
                        observe: { _ in }, acceptPixels: { _, _ in })
        }
    }

    static func apply(_ source: Data, request: RedactionPrototypeRequest,
                      review: RedactionPrototypeReview, consent: RedactionPrototypeConsent?,
                      safePoint: () throws -> Void) throws -> Candidate {
        #if DEBUG
        return try apply(source, request: request, review: review, consent: consent,
                         safePoint: safePoint, observe: { _ in }, fault: .none)
        #else
        let produced = try produce(source, request: request, review: review, consent: consent,
                                   safePoint: safePoint, observe: { _ in })
        let verification = try RuntimeOutputVerifier.verify(produced.pdf, manifest: produced.review.raster,
            expectedBinding: request.binding, limits: request.limits.verification, safePoint: safePoint)
        try safePoint()
        return Candidate(pdf: produced.pdf, review: produced.review, verification: verification)
        #endif
    }

    #if DEBUG
    static func apply(_ source: Data, request: RedactionPrototypeRequest,
                      review: RedactionPrototypeReview, consent: RedactionPrototypeConsent?,
                      safePoint: () throws -> Void,
                      observe: (RedactionPrototypeEvent) -> Void,
                      fault: RedactionPrototypeFault = .none) throws -> Candidate {
        try safePoint()
        switch fault {
        case .none, .appendTrailingByte: break
        case .corruptImage(let index):
            guard request.pageIDs.indices.contains(index) else { throw RedactionPrototypeError.invalidRequest }
        case .verifierPixel(let stage, let index):
            guard request.pageIDs.indices.contains(index),
                  [.pngDecode, .bmpDecode, .coreGraphicsDraw, .pdfKitDraw].contains(stage) else {
                throw RedactionPrototypeError.invalidRequest
            }
        }
        func emit(_ event: RedactionPrototypeEvent) throws { observe(event); try safePoint() }
        let produced = try produce(source, request: request, review: review, consent: consent,
            safePoint: safePoint) { event in
                switch event {
                case .sourceValidated: try emit(.sourceValidated)
                case .renderBegan(let i): try emit(.renderBegan(i))
                case .pixelsSanitized(let i): try emit(.pixelsSanitized(i))
                case .pageEncoded(let i): try emit(.pageEncoded(i))
                case .renderEnded(let i): try emit(.renderEnded(i))
                }
            }
        var pdf = produced.pdf
        try safePoint()
        switch fault {
        case .none, .verifierPixel: break
        case .appendTrailingByte: pdf.append(0x20)
        case .corruptImage(let index):
            guard produced.imageSpans.indices.contains(index),
                  let first = produced.imageSpans[index].first else { throw RedactionPrototypeError.invalidRequest }
            pdf[first] ^= 1
        }
        try safePoint()
        try emit(.verifierEntered)
        let verification = try RuntimeOutputVerifier.verify(pdf, manifest: produced.review.raster,
            expectedBinding: request.binding, limits: request.limits.verification, safePoint: safePoint,
            observe: { stage, index in observe(.verifierNative(stage, index)) },
            perturb: { stage, index in
                if case .verifierPixel(let target, let page) = fault { return target == stage && page == index }
                return false
            })
        try emit(.verified)
        try emit(.candidateReady)
        try safePoint()
        return Candidate(pdf: pdf, review: produced.review, verification: verification)
    }
    #endif

    private struct Produced {
        let pdf: Data
        let review: RedactionPrototypeReview
        let imageSpans: [Range<Int>]
    }

    private static func produce(_ source: Data, request: RedactionPrototypeRequest,
                                review: RedactionPrototypeReview, consent: RedactionPrototypeConsent?,
                                safePoint: () throws -> Void,
                                observe: (Event) throws -> Void) throws -> Produced {
        try RedactionPrototypeSource.withDocument(source, request: request, safePoint: safePoint) { document, plans in
            try observe(.sourceValidated)
            try safePoint()
            try RedactionPrototypeWork.consent(request: request, review: review, consent: consent, safePoint: safePoint)
            var writer = try RedactionPrototypePDF(pageCount: plans.count, limits: request.limits.verification, safePoint: safePoint)
            let regenerated = try rebuild(document, plans: plans, request: request, safePoint: safePoint,
                observe: observe, acceptPixels: { rgb, plan in try writer.append(rgb, plan: plan, safePoint: safePoint) })
            guard try RedactionPrototypeWork.equal(regenerated, review, safePoint: safePoint) else { throw RedactionPrototypeError.reviewMismatch }
            let pdf = try writer.finish(safePoint: safePoint)
            try safePoint()
            return Produced(pdf: pdf, review: regenerated, imageSpans: writer.imageSpans)
        }
    }

    private static func rebuild(_ document: CGPDFDocument, plans: [RedactionPrototypePagePlan],
                                request: RedactionPrototypeRequest, safePoint: () throws -> Void,
                                observe: (Event) throws -> Void,
                                acceptPixels: ([UInt8], RedactionPrototypePagePlan) throws -> Void) throws -> RedactionPrototypeReview {
        var pages: [RuntimeRasterPageExpectation] = []
        var totalPNG = 0
        for (index, plan) in plans.enumerated() {
            // No native page, context or decoded buffer survives this scope.
            let expectation = try autoreleasepool {
                try safePoint()
                guard let page = document.page(at: index + 1) else { throw RedactionPrototypeError.invalidPDF }
                try observe(.renderBegan(index))
                try safePoint()
                let rgb = try RedactionPrototypeRaster.render(page, plan: plan, settings: request.render,
                    safePoint: safePoint, sanitized: { try observe(.pixelsSanitized(index)); try safePoint() })
                let hash = try RuntimeRasterWork.hash(rgb, safePoint: safePoint)
                let png = try RedactionPrototypePNG.encode(rgb, width: plan.width, height: plan.height,
                    limits: request.limits.verification, safePoint: safePoint)
                totalPNG = try RedactionPrototypeWork.add(totalPNG, png.count)
                guard totalPNG <= request.limits.verification.maximumTotalPNGBytes else { throw RedactionPrototypeError.resourceLimit }
                try RedactionPrototypeWork.rasterBudget(width: plan.width, height: plan.height, pngBytes: png.count,
                                                       limits: request.limits.verification)
                try acceptPixels(rgb, plan)
                try observe(.pageEncoded(index))
                try safePoint()
                return RuntimeRasterPageExpectation(pageID: plan.geometry.pageID, geometry: plan.geometry.output,
                    pixelWidth: plan.width, pixelHeight: plan.height, sanitizedPNG: png,
                    sanitizedPixelSHA256: hash, masks: plan.masks)
            }
            pages.append(expectation)
            try observe(.renderEnded(index))
            try safePoint()
        }
        return .init(request: request, geometry: plans.map(\.geometry),
                     raster: .init(binding: request.binding, pages: pages), losses: Set(RedactionPrototypeLoss.allCases))
    }
}
