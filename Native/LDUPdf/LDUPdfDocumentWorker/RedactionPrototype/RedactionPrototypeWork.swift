import Foundation

/// Pure bounded value work. No native handles, I/O, retained callbacks or owners.
nonisolated enum RedactionPrototypeWork {
    typealias Failure = RedactionPrototypeError

    static func add(_ a: Int, _ b: Int) throws -> Int {
        let (n, overflow) = a.addingReportingOverflow(b)
        guard a >= 0, b >= 0, !overflow else { throw Failure.resourceLimit }
        return n
    }

    static func multiply(_ a: Int, _ b: Int) throws -> Int {
        let (n, overflow) = a.multipliedReportingOverflow(by: b)
        guard a >= 0, b >= 0, !overflow else { throw Failure.resourceLimit }
        return n
    }

    static func validate(_ source: Data, request: RedactionPrototypeRequest,
                         safePoint: () throws -> Void) throws {
        try safePoint()
        let l = request.limits, h = RedactionPrototypeLimits.hardMaximum
        let keys: [KeyPath<RedactionPrototypeLimits, Int>] = [
            \.maximumSourceBytes, \.maximumPages, \.maximumRegions, \.maximumPointExtent,
            \.maximumPixelsPerPage, \.maximumTotalPixels
        ]
        for k in keys {
            guard l[keyPath: k] > 0, l[keyPath: k] <= h[keyPath: k] else { throw Failure.invalidLimits }
        }
        let v = l.verification, vh = RuntimeRasterLimits.hardMaximum
        let vk: [KeyPath<RuntimeRasterLimits, Int>] = [
            \.maximumPDFBytes, \.maximumPages, \.maximumObjects, \.maximumDimension,
            \.maximumPixelsPerPage, \.maximumTotalPixels, \.maximumStreamBytes,
            \.maximumPNGBytesPerPage, \.maximumTotalPNGBytes, \.maximumDecodedBytesPerPage,
            \.maximumContentBytes, \.maximumTokenBytes, \.maximumNestingDepth,
            \.maximumMasksPerPage, \.maximumPointExtent
        ]
        for k in vk {
            guard v[keyPath: k] > 0, v[keyPath: k] <= vh[keyPath: k] else { throw Failure.invalidLimits }
        }
        guard request.binding.baseSHA256.count == 32, !request.pageIDs.isEmpty,
              !request.regions.isEmpty else { throw Failure.invalidRequest }
        guard request.pageIDs.count <= min(l.maximumPages, v.maximumPages),
              request.regions.count <= l.maximumRegions else { throw Failure.resourceLimit }
        guard Set(request.pageIDs).count == request.pageIDs.count,
              request.render.dpi == 72 || request.render.dpi == 144,
              (1...16).contains(request.render.edgeMarginPixels) else { throw Failure.invalidRequest }
        let ids = Set(request.pageIDs)
        for region in request.regions {
            try safePoint()
            let r = region.rect
            guard ids.contains(region.pageID), r.x.isFinite, r.y.isFinite,
                  r.width.isFinite, r.height.isFinite, r.x >= 0, r.y >= 0,
                  r.width > 0, r.height > 0 else { throw Failure.invalidRequest }
        }
        guard source.count <= l.maximumSourceBytes else { throw Failure.resourceLimit }
        let hash = try source.withUnsafeBytes { try RuntimeRasterWork.hash($0, safePoint: safePoint) }
        guard hash == request.binding.baseSHA256 else { throw Failure.sourceChanged }
    }

    /// This T020 routine has no callback/native work; map its deterministic
    /// producer-admission resource refusal into the T021 error vocabulary.
    static func rasterBudget(width: Int, height: Int, pngBytes: Int,
                             limits: RuntimeRasterLimits) throws {
        do {
            try RuntimeRasterWork.workingBytes(width: width, height: height, pngBytes: pngBytes, limits: limits)
        } catch RuntimeRasterVerificationError.resourceLimit {
            throw Failure.resourceLimit
        }
    }

    /// Check small shape/storage bounds before comparing potentially forged reviews.
    static func bounded(_ review: RedactionPrototypeReview, failure: Failure = .reviewMismatch,
                        safePoint: () throws -> Void) throws {
        let hard = RedactionPrototypeLimits.hardMaximum
        guard review.geometry.count <= hard.maximumPages,
              review.raster.pages.count <= hard.maximumPages,
              review.request.pageIDs.count <= hard.maximumPages,
              review.request.regions.count <= hard.maximumRegions else { throw failure }
        var total = 0
        for p in review.raster.pages {
            try safePoint()
            guard p.masks.count <= hard.maximumRegions,
                  p.sanitizedPNG.count <= hard.verification.maximumPNGBytesPerPage,
                  p.sanitizedPixelSHA256.count == 32 else { throw failure }
            total = try add(total, p.sanitizedPNG.count)
            guard total <= hard.verification.maximumTotalPNGBytes else { throw failure }
        }
        guard review.request.binding.baseSHA256.count == 32,
              review.raster.binding.baseSHA256.count == 32 else { throw failure }
    }

    static func equal(_ a: RedactionPrototypeReview, _ b: RedactionPrototypeReview,
                      boundsFailure: Failure = .reviewMismatch, safePoint: () throws -> Void) throws -> Bool {
        try bounded(a, failure: boundsFailure, safePoint: safePoint)
        try bounded(b, failure: boundsFailure, safePoint: safePoint)
        guard a.request == b.request, a.geometry == b.geometry, a.losses == b.losses,
              a.raster.binding == b.raster.binding,
              a.raster.pages.count == b.raster.pages.count else { return false }
        for (p, q) in zip(a.raster.pages, b.raster.pages) {
            try safePoint()
            guard p.pageID == q.pageID, p.geometry == q.geometry,
                  p.pixelWidth == q.pixelWidth, p.pixelHeight == q.pixelHeight,
                  p.masks == q.masks, p.sanitizedPixelSHA256 == q.sanitizedPixelSHA256 else { return false }
            let same = try p.sanitizedPNG.withUnsafeBytes { left in
                try q.sanitizedPNG.withUnsafeBytes { right in
                    try RuntimeRasterWork.equal(left, right, safePoint: safePoint)
                }
            }
            guard same else { return false }
        }
        try safePoint()
        return true
    }

    static func consent(request: RedactionPrototypeRequest, review: RedactionPrototypeReview,
                        consent: RedactionPrototypeConsent?, safePoint: () throws -> Void) throws {
        try bounded(review, safePoint: safePoint)
        guard request.binding == review.request.binding else { throw Failure.bindingMismatch }
        guard review.request == request, review.raster.binding == request.binding else { throw Failure.reviewMismatch }
        guard let consent else { throw Failure.consentRequired }
        guard consent.acknowledgedLosses == Set(RedactionPrototypeLoss.allCases),
              try equal(consent.reviewed, review, boundsFailure: .consentMismatch, safePoint: safePoint) else { throw Failure.consentMismatch }
        try safePoint()
    }
}