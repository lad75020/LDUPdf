import CoreFoundation
import CoreGraphics
import Dispatch
import Foundation
import PDFKit

/// Production adapter for the qualified T021 renderer and runtime verifier.
nonisolated enum RasterRedactionService {
    static func prepare(source: Data, request: FoundationStageRequest, command: RedactionPrepareCommand,
                        safePoint: () throws -> Void) throws -> (SanitizedRasterManifest, FoundationStageInspection) {
        let (manifest, _, inspection) = try review(source: source, request: request,
            marks: command.marks, render: command.render, reviewID: request.transport.operation.operationID,
            safePoint: safePoint)
        return (manifest, inspection)
    }

    static func apply(source: Data, request: FoundationStageRequest, command: RedactionApplyCommand,
                      manifest: SanitizedRasterManifest, safePoint: () throws -> Void)
        throws -> (Data, TrustedSanitizedRasterVerifierEvidence, FoundationStageInspection) {
        let (regenerated, reviewed, inspection) = try review(source: source, request: request,
            marks: manifest.marks, render: manifest.render, reviewID: manifest.operationID, safePoint: safePoint)
        guard regenerated.baseRevision == manifest.baseRevision else { throw OperationError(code: .revisionConflict) }
        guard regenerated == manifest else { throw OperationError(code: .fidelityRequiresReview) }
        let trusted = SanitizedRasterTrustedDocument(revision: inspection.source.revision, pages: regenerated.pages.map {
            .init(pageID: $0.pageID, sourceGeometry: $0.sourceGeometry)
        })
        try command.validate(against: manifest, trustedDocument: trusted)
        let consent = RedactionPrototypeConsent(reviewed: reviewed, acknowledgedLosses: Set(RedactionPrototypeLoss.allCases))
        let candidate = try mapped {
            try RedactionPrototype.apply(source, request: reviewed.request, review: reviewed,
                consent: consent, safePoint: safePoint)
        }
        let value = candidate.verification
        guard candidate.review == reviewed, value.binding == reviewed.request.binding,
              value.pages.map(\.pageID) == reviewed.request.pageIDs else { throw OperationError(code: .verificationFailed) }
        // The verifier binds the Apply transport ID. The domain receipt binds
        // the separate Prepare manifest ID after verifying that correlation.
        let evidence = TrustedSanitizedRasterVerifierEvidence(operationID: regenerated.operationID,
            baseRevision: .init(revisionID: RevisionID(rawValue: value.binding.baseRevisionID),
                               contentHash: hex(value.binding.baseSHA256)),
            candidatePDFSHA256: hex(value.pdfSHA256), byteCount: Int64(value.byteCount),
            accountedByteCount: Int64(value.accountedByteCount), objectCount: value.objectCount,
            decodedPageImageSHA256s: value.pages.map { hex($0.decodedPixelSHA256) },
            coreGraphicsRenderSHA256s: value.pages.map { hex($0.coreGraphicsRenderSHA256) },
            pdfKitRenderSHA256s: value.pages.map { hex($0.pdfKitRenderSHA256) })
        return (candidate.pdf, evidence, inspection)
    }

    private static func review(source: Data, request: FoundationStageRequest, marks: [RedactionMark],
                               render: SanitizedRasterRenderSettings, reviewID: UUID, safePoint: () throws -> Void)
        throws -> (SanitizedRasterManifest, RedactionPrototypeReview, FoundationStageInspection) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        let leaf = try leafRequest(request, marks: marks, render: render)
        guard source.count <= leaf.limits.maximumSourceBytes else { throw OperationError(code: .resourceLimit) }
        guard let plain = PDFDocument(data: source) else { throw OperationError(code: .invalidPDF) }
        let original = try openCG(source)
        guard !plain.isEncrypted, !plain.isLocked, !original.isEncrypted, original.isUnlocked else {
            throw OperationError(code: .unsupportedContent)
        }
        let inspection = try inspectPlain(source, document: plain, request: request)
        try PermissionAuthorizer.authorizeRedaction(request: request.transport.operation, source: request.transport.sources[0],
            inspection: inspection.policy)
        try inspection.validate(for: request)
        try safePoint()
        let reviewed = try mapped { try RedactionPrototype.prepare(source, request: leaf, safePoint: safePoint) }
        guard reviewed.request == leaf, reviewed.raster.binding == leaf.binding,
              reviewed.geometry.map(\.pageID) == leaf.pageIDs, reviewed.raster.pages.map(\.pageID) == leaf.pageIDs,
              reviewed.losses == Set(RedactionPrototypeLoss.allCases) else { throw OperationError(code: .verificationFailed) }
        let pages = zip(reviewed.geometry, reviewed.raster.pages).map { geometry, page in
            SanitizedRasterPageManifest(pageID: PageID(rawValue: page.pageID),
                sourceGeometry: PageGeometry(mediaBox: rect(geometry.mediaBox), cropBox: rect(geometry.cropBox),
                    rotationDegrees: geometry.clockwiseRotation),
                outputWidthPoints: page.geometry.widthPoints, outputHeightPoints: page.geometry.heightPoints,
                pixelWidth: page.pixelWidth, pixelHeight: page.pixelHeight,
                masks: page.masks.map {
                    .init(x: $0.x, y: $0.y, width: $0.width, height: $0.height, edgeMarginPixels: render.edgeMarginPixels,
                          fill: .init(red: $0.fill.red, green: $0.fill.green, blue: $0.fill.blue))
                }, outputImageSHA256: hex(page.sanitizedPixelSHA256))
        }
        let manifest = SanitizedRasterManifest(schemaVersion: 1, operationID: reviewID,
            baseRevision: inspection.source.revision, marks: marks, render: render, pages: pages,
            allowedOutputObjectClasses: SanitizedPDFObjectClass.imageOnlyAllowlist, disclosedLosses: RedactionLoss.allCases,
            originalsAndBackupsRemainUnsanitized: true)
        // Domain validation also requires exact equality with expectedMasks on every page.
        do { try manifest.validate() }
        catch { throw OperationError(code: .verificationFailed) }
        try safePoint()
        return (manifest, reviewed, inspection)
    }

    private static func leafRequest(_ request: FoundationStageRequest, marks: [RedactionMark],
                                    render: SanitizedRasterRenderSettings) throws -> RedactionPrototypeRequest {
        guard [72.0, 144.0].contains(render.dpi) else { throw OperationError(code: .unsupportedContent) }
        let source = request.transport.sources[0]
        let hash = Array(source.revision.contentHash.utf8)
        guard hash.count == 64 else { throw OperationError(code: .verificationFailed) }
        let digest = try stride(from: 0, to: hash.count, by: 2).map { index in
            guard let byte = UInt8(String(decoding: hash[index...index + 1], as: UTF8.self), radix: 16) else {
                throw OperationError(code: .verificationFailed)
            }
            return byte
        }
        let regions = try marks.map { mark in
            // T076 quad projection uses exact endpoint arithmetic. Refuse until
            // the qualified leaf accepts that representation without rounding.
            guard case .region(let box) = mark.target else { throw OperationError(code: .unsupportedContent) }
            return RedactionPrototypeRegion(pageID: mark.pageID.rawValue,
                rect: .init(x: box.x, y: box.y, width: box.width, height: box.height))
        }
        var limits = RedactionPrototypeLimits.hardMaximum
        limits.verification.maximumPages = limits.maximumPages
        limits.verification.maximumObjects = 2 + 3 * limits.maximumPages
        limits.verification.maximumDimension = 2_880
        limits.verification.maximumPointExtent = limits.maximumPointExtent
        limits.verification.maximumPixelsPerPage = limits.maximumPixelsPerPage
        limits.verification.maximumTotalPixels = limits.maximumTotalPixels
        limits.verification.maximumPNGBytesPerPage = 384 * 1024
        limits.verification.maximumTotalPNGBytes = 384 * 1024
        limits.verification.maximumPDFBytes = WorkerTransportCodec.maximumWireBytes
        return RedactionPrototypeRequest(binding: .init(operationID: source.operationID,
            baseRevisionID: source.revision.revisionID.rawValue, baseSHA256: Data(digest)),
            pageIDs: request.manifest.pageIDs.map(\.rawValue), regions: regions,
            render: .init(dpi: render.dpi, background: rgb(render.background), fill: rgb(render.fill),
                          edgeMarginPixels: render.edgeMarginPixels), limits: limits)
    }

    private static func hex(_ value: Data) -> String { value.map { String(format: "%02x", $0) }.joined() }
    private static func rect(_ r: RedactionPrototypeRect) -> PDFRect {
        .init(x: r.x, y: r.y, width: r.width, height: r.height)
    }
    private static func rgb(_ value: SanitizedRasterRGB8) -> RuntimeRasterRGB8 {
        .init(red: value.red, green: value.green, blue: value.blue)
    }

    private static func inspectPlain(_ bytes: Data, document: PDFDocument,
                                     request: FoundationStageRequest) throws -> FoundationStageInspection {
        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
        guard let count = facts["pageCount"] as? NSNumber, count.intValue == document.pageCount,
              let security = facts["securityRevision"] as? NSNumber,
              let flags = facts["authoredPermissions"] as? NSNumber,
              let signatures = facts["signatureCount"] as? NSNumber,
              let certification = facts["certificationPermissions"] as? [NSNumber] else {
            throw OperationError(code: .verificationFailed)
        }
        let role: AuthenticatedRole
        switch document.permissionsStatus {
        case .none: role = .none
        case .user: role = .user
        case .owner: role = .owner
        @unknown default: throw OperationError(code: .verificationFailed)
        }
        let permissions = PermissionSnapshot(encrypted: document.isEncrypted, locked: document.isLocked, authenticatedRole: role,
            canCopy: document.allowsCopying, canEdit: document.allowsDocumentChanges, canAnnotate: document.allowsCommenting,
            canFill: document.allowsFormFieldEntry, canSign: document.allowsFormFieldEntry, canPrint: document.allowsPrinting)
        let inspection = FoundationStageInspection(source: request.transport.sources[0], permissions: permissions,
            securityRevision: security.intValue, authoredPermissions: flags.uint32Value, signatureCount: signatures.intValue,
            certificationPermissions: certification.map(\.uint32Value), pageCount: count.intValue)
        return inspection
    }

    private static func openCG(_ bytes: Data) throws -> CGPDFDocument {
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider) else {
            throw OperationError(code: .invalidPDF)
        }
        return document
    }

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
