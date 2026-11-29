import Dispatch
import Foundation

#if DEBUG

/// Candidate SDK calls share the existing worker lane, including direct E2
/// prepare() calls from a detached test task. No second native queue or graph.
nonisolated enum StructuralPDFAdapter {
    struct Prepared: Sendable {
        let basePDF: Data, overlayPDF: Data, candidatePDF: Data
        let removedFieldNames: Set<String>
    }
    // Dispatch's set/getSpecific APIs are thread safe. The marker is immutable
    // after once-only static initialization; no framework/document is Sendable.
    private final class Marker: @unchecked Sendable {
        let key = DispatchSpecificKey<UInt8>()
        init() { NativeExecutionLane.queue.setSpecific(key: key, value: 1) }
    }
    private static let marker = Marker()

    static func prepare(_ data: Data, pageIndex: Int, annotationIDs: [String]) throws -> Prepared {
        let key = marker.key
        let body = { () throws -> Prepared in
            let result = try LDUPdfNativeStage.prepareSelectedStructural(data,
                pageIndex: pageIndex, annotationIDs: annotationIDs)
            guard let base = result["basePDF"] as? Data, let overlay = result["overlayPDF"] as? Data,
                  let candidate = result["candidatePDF"] as? Data,
                  let fields = result["removedFieldNames"] as? [String],
                  [base, overlay, candidate].allSatisfy({ !$0.isEmpty && $0.count <= 32 * 1024 * 1024 }) else {
                throw PDFKitSelectedAppearanceProbe.Failure.verificationFailed
            }
            return Prepared(basePDF: base, overlayPDF: overlay, candidatePDF: candidate,
                removedFieldNames: Set(fields))
        }
        if DispatchQueue.getSpecific(key: key) == 1 { return try body() }
        return try NativeExecutionLane.queue.sync(execute: body)
    }
}
#endif
