import CoreGraphics
import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Synchronous T048 page work on the existing native lane. No actor, SDK owner,
/// file opening, store mutation, output destination or publication operation.
nonisolated enum PageTransformService {
    nonisolated struct Product: Sendable {
        let result: PageTransformResult
        let inspection: FoundationStageInspection
    }

    static func execute(_ request: FoundationStageRequest, capturedInputs: [Data], credential: EphemeralPDFCredential?,
                        safePoint: @escaping () throws -> Void) throws -> Product {
        try run(request, capturedInputs: capturedInputs, credential: credential, capture: nil, safePoint: safePoint)
    }

    #if DEBUG
    /// Explicit direct-service capture, test-process only. The callback observes
    /// actual raw PDFium bytes BEFORE strict verification; it cannot replace
    /// them or authorize a result. No shipped FD/path/probe/control-wire hook.
    static func captureForQualification(_ request: FoundationStageRequest, capturedInputs: [Data],
        credential: EphemeralPDFCredential? = nil, capture: @escaping ([Data]) throws -> Void,
        safePoint: @escaping () throws -> Void = {}) throws -> Product {
        guard NSClassFromString("XCTestCase") != nil else { throw OperationError(code: .unsupportedContent) }
        return try run(request, capturedInputs: capturedInputs, credential: credential, capture: capture, safePoint: safePoint)
    }
    #endif

    private static func run(_ request: FoundationStageRequest, capturedInputs: [Data], credential: EphemeralPDFCredential?,
                            capture: (([Data]) throws -> Void)?, safePoint: @escaping () throws -> Void) throws -> Product {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint(); try request.validate()
        let groups = try PageTransformAdmission.layout(request)
        guard let catalog = request.pageTransform, capturedInputs.count == catalog.sources.count,
              case .pages(let command) = request.transport.operation.command else { throw OperationError(code: .unsupportedContent) }
        var edit = Set<Int>(), copy = Set<Int>()
        switch command {
        case .extract, .split, .merge: break
        default: edit.insert(0)
        }
        for group in groups { for occurrence in group where occurrence.kind != .retained { copy.insert(occurrence.source) } }
        var inspections: [FoundationStageInspection] = [], inputs: [LDUPdfPageInput] = []
        for i in capturedInputs.indices {
            try safePoint()
            let data = capturedInputs[i], descriptor = request.transport.sources[i], source = catalog.sources[i]
            guard Int64(data.count) == descriptor.byteCount, ReceiverCapabilities.hash(data) == descriptor.identity.contentHash,
                  descriptor.identity.contentHash == descriptor.revision.contentHash else { throw OperationError(code: .sourceChanged) }
            // The existing inspector is intentionally single-source. Give EACH
            // source its own bound inspection request; never substitute A's facts
            // for B or relax legacy PermissionAuthorizer's typed-pages refusal.
            let operation = OperationRequest(operationID: descriptor.operationID, sessionID: descriptor.sessionID,
                expectedRevisionID: descriptor.revision.revisionID,
                command: .foundationRoundTrip(regenerating: .init(pageIDs: Array(source.pageIDs.prefix(1)))),
                idempotencyKey: request.transport.operation.idempotencyKey)
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [descriptor], stage: request.transport.stage)
            let observation = FoundationStageRequest(transport: transport, manifest: .init(pageIDs: source.pageIDs), phase: .inspect)
            let inspected = try PDFEngine.inspect(data, request: observation, credential: credential)
            if edit.contains(i) { try inspected.permissions.authorize(.edit) }
            if copy.contains(i) { try inspected.permissions.authorize(.extract) }
            inspections.append(inspected)
            let required: UInt32 = (edit.contains(i) ? 1 << 3 : 0) | (copy.contains(i) ? 1 << 4 : 0)
            inputs.append(LDUPdfPageInput(bytes: data, pageCount: inspected.pageCount,
                authoredPermissions: inspected.authoredPermissions, requiredPermissions: required))
        }
        // Authored policy for every source precedes profile/signature refusal.
        // No signed graph-remapping profile is qualified, even with consent.
        guard inspections.allSatisfy({ $0.signatureCount == 0 && $0.certificationPermissions.allSatisfy({ $0 == 0 }) }) else {
            throw OperationError(code: .fidelityRequiresReview)
        }
        guard request.consent == nil else { throw OperationError(code: .permissionDenied) }
        guard inspections.allSatisfy({ !$0.permissions.encrypted }) else { throw OperationError(code: .unsupportedContent) }
        let sources = try PageTransformVerifier.prepare(capturedInputs, request: request, safePoint: safePoint)
        let retainPrimaryOrder: Bool
        switch command {
        case .insert, .replace, .delete, .rotate, .crop, .resize: retainPrimaryOrder = true
        default: retainPrimaryOrder = false
        }
        func rect(_ r: PDFRect) -> CGRect { CGRect(x: r.x, y: r.y, width: r.width, height: r.height) }
        let plans = try groups.map { group in
            LDUPdfPagePlan(pages: try group.map { occurrence in
                try safePoint()
                let g = try PageTransformVerifier.expectedGeometry(occurrence, sources: sources, request: request)
                let change: LDUPdfPageGeometryChange
                if occurrence.source == 0 {
                    let page = catalog.sources[0].pageIDs[occurrence.ordinal]
                    switch command {
                    case .rotate(let s, _) where s.range.pageIDs.contains(page): change = .rotation
                    case .crop(let s, _) where s.range.pageIDs.contains(page): change = .crop
                    case .resize(let s, _) where s.range.pageIDs.contains(page): change = .media
                    default: change = .unchanged
                    }
                } else { change = .unchanged }
                return LDUPdfPageOccurrence(source: occurrence.source, ordinal: occurrence.ordinal,
                    media: rect(g.mediaBox), crop: rect(g.cropBox), rotation: g.rotationDegrees, change: change,
                    retained: occurrence.kind == .retained)
            }, retainPrimaryOrder: retainPrimaryOrder)
        }
        try safePoint()
        var checkpointError: (any Error)?
        let authored: [Data]
        do {
            let checkpoint: () -> Bool = {
                do { try safePoint(); return true } catch { checkpointError = error; return false }
            }
            // Raw qualification retains its original meaning and strict FAILs.
            // Production explicitly chooses conservation; no fallback after a
            // failed raw/final proof and no second native owner or RunStage.
            if capture != nil {
                authored = try LDUPdfNativeStage.transformPages(inputs, plans: plans, safePoint: checkpoint)
            } else {
                authored = try LDUPdfNativeStage.transformPagesConserving(inputs, plans: plans, safePoint: checkpoint)
            }
        } catch {
            if let checkpointError { throw checkpointError }
            let codes: [Int: OperationErrorCode] = [1: .invalidPDF, 2: .resourceLimit, 3: .cancelled, 4: .verificationFailed,
                5: .unsupportedContent, 6: .passwordRequired, 7: .authenticationFailed, 8: .permissionDenied, 9: .fidelityRequiresReview]
            throw OperationError(code: codes[(error as NSError).code] ?? .verificationFailed)
        }
        try safePoint()
        guard authored.count == groups.count else { throw OperationError(code: .verificationFailed) }
        try capture?(authored)
        // Verification consumes actual bytes and ORIGINAL occurrences; mapping
        // allocation follows proof and cannot certify the producer with itself.
        for (index, bytes) in authored.enumerated() {
            try safePoint()
            guard !bytes.isEmpty, bytes.count <= request.transport.stage.byteLimit else { throw OperationError(code: .resourceLimit) }
            try PageTransformVerifier.verify(candidate: bytes, sources: sources, request: request, outputIndex: index, safePoint: safePoint)
        }
        var used = Set(catalog.sources.flatMap(\.pageIDs)), revisions = Set(catalog.sources.map { $0.binding.revisionID })
        var outputs: [PageTransformOutput] = []
        for (index, group) in groups.enumerated() {
            try safePoint()
            var selected: [Int: [PageID]] = [:], rows: [PageMappingRow] = []
            for occurrence in group {
                let source = catalog.sources[occurrence.source], page = source.pageIDs[occurrence.ordinal]
                let destination: PageID
                let selectionIndex: Int?
                if occurrence.kind == .retained { destination = page; selectionIndex = nil }
                else {
                    var fresh: PageID?
                    for _ in 0..<16 {
                        let id = PageID(rawValue: UUID()); if used.insert(id).inserted { fresh = id; break }
                    }
                    guard let fresh else { throw OperationError(code: .resourceLimit) }
                    destination = fresh; selectionIndex = selected[occurrence.source, default: []].count
                    selected[occurrence.source, default: []].append(page)
                }
                rows.append(PageMappingRow(kind: occurrence.kind, source: source.binding, sourceHash: source.identity.contentHash,
                    sourcePageID: page, sourceOrdinal: occurrence.kind == .retained ? occurrence.ordinal : nil,
                    selectionIndex: selectionIndex, destinationPageID: destination))
            }
            var revision: RevisionID?
            for _ in 0..<16 {
                let id = RevisionID(rawValue: UUID()); if revisions.insert(id).inserted { revision = id; break }
            }
            guard let revision else { throw OperationError(code: .resourceLimit) }
            let boundSources = catalog.sources.enumerated().map { i, s in
                PageMappingSource(binding: s.binding, identity: s.identity, pageIDs: s.pageIDs, selectedPageIDs: selected[i])
            }
            let mapping = PageMapping(sources: boundSources, destination: .init(sessionID: request.transport.operation.sessionID,
                baseRevisionID: request.transport.operation.expectedRevisionID, newRevisionID: revision),
                orderedDestinationPageIDs: rows.map(\.destinationPageID), rows: rows)
            outputs.append(PageTransformOutput(bytes: authored[index], mapping: mapping))
        }
        let result = PageTransformResult(outputs: outputs)
        try PageTransformAdmission.validate(result, for: request)
        try safePoint()
        return Product(result: result, inspection: inspections[0])
    }
}
