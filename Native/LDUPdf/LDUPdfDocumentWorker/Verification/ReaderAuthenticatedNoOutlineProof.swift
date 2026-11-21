import CoreGraphics
import Foundation
import PDFKit
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Operation-specific read-only proof shared verbatim with the qualification target.
/// It admits no encrypted mutation, outline navigation or plaintext serialization.
nonisolated enum ReaderAuthenticatedNoOutlineProof {
    static func validateAuthenticatedNoOutlinesIfEncrypted(_ source: Data, manifest: PageManifest,
        knownBookmarks: [ReaderBookmark], credential: EphemeralPDFCredential,
        safePoint: () throws -> Void) throws -> Bool {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        _ = try manifest.validated()
        guard !source.isEmpty else { throw OperationError(code: .invalidPDF) }
        guard source.count <= WorkerTransportCodec.maximumInputBytes,
              source.count <= WorkerTransportCodec.maximumStageBytes,
              !manifest.pageIDs.isEmpty, manifest.pageIDs.count <= 1_000 else {
            throw OperationError(code: .resourceLimit)
        }
        try safePoint()
        guard let unopened = PDFDocument(data: source) else { throw OperationError(code: .invalidPDF) }
        guard unopened.isEncrypted else { return false }
        let document = try PDFKitStage.authenticated(source, credential: credential)
        try safePoint()
        guard document.isEncrypted, !document.isLocked,
              let native = document.documentRef, native.isEncrypted, native.isUnlocked,
              let catalog = native.catalog else { throw OperationError(code: .unsupportedContent) }
        guard document.pageCount == manifest.pageIDs.count,
              native.numberOfPages == manifest.pageIDs.count else { throw OperationError(code: .revisionConflict) }
        guard knownBookmarks.count <= 1_024 else { throw OperationError(code: .resourceLimit) }
        guard knownBookmarks.isEmpty else { throw OperationError(code: .revisionConflict) }
        var outlines: CGPDFObjectRef?
        guard !CGPDFDictionaryGetObject(catalog, "Outlines", &outlines),
              !has(catalog, "Outlines"), document.outlineRoot == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        try safePoint()
        return true
    }

    private struct KeyPresence { let key: String; var found = false }
    private static func has(_ dictionary: CGPDFDictionaryRef, _ key: String) -> Bool {
        var search = KeyPresence(key: key)
        withUnsafeMutablePointer(to: &search) { pointer in
            CGPDFDictionaryApplyFunction(dictionary, { candidate, _, context in
                guard let context else { return }
                let search = context.assumingMemoryBound(to: KeyPresence.self)
                if String(cString: candidate) == search.pointee.key { search.pointee.found = true }
            }, pointer)
        }
        return search.found
    }
}
