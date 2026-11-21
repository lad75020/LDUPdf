import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Lane-owned platform transition. Framework objects never escape to XPC/UI.
nonisolated enum PDFKitStage {
    struct Inventory: Equatable {
        let attributes: NSDictionary
        let encrypted: Bool
        let lockedWithoutCredential: Bool
        let role: Int
        let access: UInt
        let pages: [Page]
    }
    struct Page: Equatable {
        let media: CGRect, crop: CGRect
        let rotation: Int
        let text: String?
        let pixels: Data
    }
    static func authenticated(_ bytes: Data, credential: EphemeralPDFCredential?) throws -> PDFDocument {
        guard let document = PDFDocument(data: bytes) else { throw OperationError(code: .invalidPDF) }
        if let credential {
            guard credential.withPassword({ document.unlock(withPassword: $0) }) else {
                throw OperationError(code: .authenticationFailed)
            }
        }
        guard !document.isLocked else { throw OperationError(code: .passwordRequired) }
        return document
    }
    static func roundTrip(_ bytes: Data, credential: EphemeralPDFCredential?) throws -> Data {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        return try autoreleasepool {
            let document = try authenticated(bytes, credential: credential)
            // Preserve all supplied document information. No burn-in, raster
            // conversion, password replacement or guessed restoration settings.
            let attributes = document.documentAttributes
            document.documentAttributes = attributes
            guard let output = document.dataRepresentation(), !output.isEmpty else { throw OperationError(code: .verificationFailed) }
            guard output.count <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .resourceLimit) }
            return output
        }
    }
    #if DEBUG
    /// E2 fixed-fixture seam. No normal document command or permission override.
    static func flattenSelectedForQualification(_ bytes: Data) throws -> Data {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        do {
            let selection = PDFKitSelectedAppearanceProbe.Selection(pageIndex: 0,
                annotationNames: ["flatten-square", "flatten-field"], acknowledgedLossOfEditability: true)
            return try PDFKitSelectedAppearanceProbe.flatten(bytes, selection: selection) { composition in
                // The exact original root/IDs are carried through preparation;
                // never flatten a caller-swapped graph or regenerate its APs.
                guard composition.selectionRootData == bytes,
                      composition.selectedAnnotationIDs == selection.annotationNames else {
                    throw OperationError(code: .verificationFailed)
                }
                return composition.candidatePDF
            }
        } catch let error as PDFKitSelectedAppearanceProbe.Failure {
            switch error {
            case .lossAcknowledgementRequired: throw OperationError(code: .fidelityRequiresReview)
            case .unsupportedContent: throw OperationError(code: .unsupportedContent)
            case .permissionDenied: throw OperationError(code: .permissionDenied)
            case .resourceLimit: throw OperationError(code: .resourceLimit)
            case .verificationFailed: throw OperationError(code: .verificationFailed)
            }
        }
    }
    #endif
    static func inventory(_ bytes: Data, credential: EphemeralPDFCredential?) throws -> Inventory {
        try autoreleasepool {
            guard let unopened = PDFDocument(data: bytes) else { throw OperationError(code: .invalidPDF) }
            let locked = unopened.isLocked
            let document = try authenticated(bytes, credential: credential)
            guard document.pageCount > 0, document.pageCount <= 1_000 else { throw OperationError(code: .resourceLimit) }
            var pages: [Page] = []
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index), let cg = page.pageRef else { throw OperationError(code: .verificationFailed) }
                let media = page.bounds(for: .mediaBox), crop = page.bounds(for: .cropBox)
                guard media.width.isFinite, media.height.isFinite, media.width > 0, media.height > 0,
                      crop.width.isFinite, crop.height.isFinite, crop.width > 0, crop.height > 0 else {
                    throw OperationError(code: .unsupportedContent)
                }
                // One bounded raster page at a time. Independent CG rendering is
                // an additional fidelity guard, not a certificate-validity claim.
                var pixels = Data(count: 128 * 128 * 4)
                try pixels.withUnsafeMutableBytes { buffer in
                    guard let context = CGContext(data: buffer.baseAddress, width: 128, height: 128,
                        bitsPerComponent: 8, bytesPerRow: 512, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw OperationError(code: .resourceLimit) }
                    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
                    context.concatenate(cg.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 128, height: 128), rotate: 0, preserveAspectRatio: true))
                    context.drawPDFPage(cg)
                }
                pages.append(Page(media: media, crop: crop, rotation: page.rotation, text: page.string, pixels: Data(SHA256.hash(data: pixels))))
            }
            return Inventory(attributes: NSDictionary(dictionary: document.documentAttributes ?? [:]), encrypted: document.isEncrypted,
                lockedWithoutCredential: locked, role: document.permissionsStatus.rawValue, access: document.accessPermissions.rawValue, pages: pages)
        }
    }
}

// Existing component/test callers with no metadata retain strict byte import.
// Only the validated production producers pass the new immutable intent.
extension LDUPdfNativeStage {
    nonisolated static func observeSDKReview(_ data:Data,candidate:Data,page:Int,annotationID:String,subtype:String,
                                             bounds:[NSNumber],safePoint:()->Bool)throws->LDUPdfSDKReviewObservation {
        try observeSDKReview(data,candidate:candidate,page:page,annotationID:annotationID,subtype:subtype,
            bounds:bounds,metadata:nil,safePoint:safePoint)
    }
    nonisolated static func applySDKReview(_ data:Data,expectedFacts:[String:Any],candidate:Data,observation:LDUPdfSDKReviewObservation,
                                           page:Int,annotationID:String,subtype:String,bounds:[NSNumber],safePoint:()->Bool)throws->Data {
        try applySDKReview(data,expectedFacts:expectedFacts,candidate:candidate,observation:observation,page:page,
            annotationID:annotationID,subtype:subtype,bounds:bounds,metadata:nil,safePoint:safePoint)
    }
}
