import CryptoKit
import Foundation
import XCTest
@testable import LDUPdf

/// Value/schema controls only: no file descriptors, PDF parsing, native execution
/// or real cleanup/stage receipt is represented by these constructed envelopes.
@MainActor final class PageComparisonPhaseAdmissionTests: XCTestCase {
    func testCompareRejectsPageTransformCatalogAfterValidControl() throws {
        let (comparison, transform) = try requests()
        try assertRequestControl(comparison)
        try assertRequestControl(transform)
        var mixed = comparison
        mixed.pageTransform = transform.pageTransform
        assertRejectedRequest(mixed)
    }

    func testPageTransformRejectsComparisonManifestsAfterValidControl() throws {
        let (comparison, transform) = try requests()
        try assertRequestControl(comparison)
        try assertRequestControl(transform)
        var mixed = transform
        mixed.comparisonManifests = comparison.comparisonManifests
        assertRejectedRequest(mixed)
        mixed.comparisonManifests = []
        assertRejectedRequest(mixed)
    }

    func testComparisonSuccessAndErrorRepliesRejectPageTransformPayload() throws {
        let (comparison, transform) = try requests()
        let (comparisonReply, transformReply) = try replies(comparison: comparison, transform: transform)
        let payload = try XCTUnwrap(transformReply.pageTransform)
        for control in [comparisonReply, errorReply(for: comparison)] {
            try assertReplyControl(control, for: comparison)
            var mixed = control
            mixed.pageTransform = payload
            assertRejectedReply(mixed, for: comparison)
            // The worker also invokes this helper before it has a cleanup receipt.
            XCTAssertThrowsError(try mixed.validateComparisonPayload(for: comparison)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .verificationFailed)
            }
        }
    }

    func testPageTransformSuccessAndErrorRepliesRejectComparisonPayload() throws {
        let (comparison, transform) = try requests()
        let (comparisonReply, transformReply) = try replies(comparison: comparison, transform: transform)
        let payload = try XCTUnwrap(comparisonReply.comparison)
        for control in [transformReply, errorReply(for: transform)] {
            try assertReplyControl(control, for: transform)
            var mixed = control
            mixed.comparison = payload
            assertRejectedReply(mixed, for: transform)
        }
    }

    func testOrdinaryEditingErrorReplyRejectsBothFeaturePayloads() throws {
        let (comparison, transform) = try requests()
        let (comparisonReply, transformReply) = try replies(comparison: comparison, transform: transform)
        let source = try XCTUnwrap(comparison.transport.sources.first)
        let pageID = try XCTUnwrap(comparison.manifest.pageIDs.first)
        let operation = OperationRequest(operationID: source.operationID, sessionID: source.sessionID,
            expectedRevisionID: source.revision.revisionID,
            command: .content(command: .hitTest(pageID: pageID, point: PDFPoint(x: 1, y: 1))), idempotencyKey: UUID())
        var request = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1,
            operation: operation, sources: [source], stage: comparison.transport.stage),
            manifest: comparison.manifest, phase: .textInspect)
        request.textEditing = T033TextOptions()
        try assertRequestControl(request)
        let control = errorReply(for: request)
        try assertReplyControl(control, for: request)
        try control.validateEditingPayload(for: request)
        var withComparison = control
        withComparison.comparison = try XCTUnwrap(comparisonReply.comparison)
        var withTransform = control
        withTransform.pageTransform = try XCTUnwrap(transformReply.pageTransform)
        for mixed in [withComparison, withTransform] {
            assertRejectedReply(mixed, for: request)
            XCTAssertThrowsError(try mixed.validateEditingPayload(for: request)) {
                XCTAssertEqual(($0 as? OperationError)?.code, .verificationFailed)
            }
        }
    }

    private func requests() throws -> (FoundationStageRequest, FoundationStageRequest) {
        let operationID = UUID(), pageID = PageID(rawValue: UUID())
        let binding = OperationSourceBinding(sessionID: SessionID(rawValue: UUID()), revisionID: RevisionID(rawValue: UUID()))
        let hash = String(repeating: "a", count: 64)
        let source = WorkerSourceDescriptor(operationID: operationID, sessionID: binding.sessionID,
            revision: RevisionBinding(revisionID: binding.revisionID, contentHash: hash),
            identity: SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash), byteCount: 32)
        let stage = WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: Data(repeating: 2, count: 16),
            byteLimit: WorkerTransportCodec.maximumStageBytes)
        let manifest = PageManifest(pageIDs: [pageID])
        let compareOperation = OperationRequest(operationID: operationID, sessionID: binding.sessionID,
            expectedRevisionID: binding.revisionID,
            command: .compare(left: binding, right: binding, alignment: .pageTextRenderHeuristic), idempotencyKey: UUID())
        var comparison = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1,
            operation: compareOperation, sources: [source], stage: stage), manifest: manifest, phase: .compare)
        comparison.comparisonManifests = [manifest]
        let pageOperation = OperationRequest(operationID: operationID, sessionID: binding.sessionID,
            expectedRevisionID: binding.revisionID,
            command: .pages(command: .reorder(selection: PageSelection(source: binding, range: OrderedPageRange(pageIDs: [pageID])))),
            idempotencyKey: UUID())
        var transform = FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1,
            operation: pageOperation, sources: [source], stage: stage), manifest: manifest, phase: .pageTransform)
        transform.pageTransform = PageTransformCatalog(sources: [PageMappingSource(binding: binding,
            identity: source.identity, pageIDs: manifest.pageIDs, selectedPageIDs: nil)])
        try comparison.validate()
        try transform.validate()
        XCTAssertFalse(comparison.phase.requiresStage)
        XCTAssertFalse(comparison.phase.isEditingStage)
        XCTAssertTrue(transform.phase.requiresStage)
        return (comparison, transform)
    }

    private func replies(comparison: FoundationStageRequest, transform: FoundationStageRequest) throws
        -> (FoundationStageReply, FoundationStageReply) {
        let source = try XCTUnwrap(comparison.transport.sources.first)
        let pageID = try XCTUnwrap(comparison.manifest.pageIDs.first)
        let catalog = try XCTUnwrap(transform.pageTransform)
        let mappingSource = try XCTUnwrap(catalog.sources.first)
        let box = PDFRect(x: 0, y: 0, width: 100, height: 100)
        let observed = CompareSource(binding: mappingSource.binding, identity: source.identity,
            pages: [ComparePage(pageID: pageID, geometry: PageGeometry(mediaBox: box, cropBox: box, rotationDegrees: 0))])
        let comparisonPayload = CompareResult(left: observed, right: observed, alignment: .pageTextRenderHeuristic,
            limitations: CompareLimitation.allCases,
            pages: [ComparePageAlignment(kind: .unchanged, leftPageID: pageID, rightPageID: pageID, leftBounds: [], rightBounds: [])])
        var comparisonReply = envelope(for: comparison, inspection: nil, stage: nil, error: nil)
        comparisonReply.comparison = comparisonPayload
        let bytes = Data("schema fixture, not a PDF".utf8)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let row = PageMappingRow(kind: .retained, source: mappingSource.binding, sourceHash: source.identity.contentHash,
            sourcePageID: pageID, sourceOrdinal: 0, selectionIndex: nil, destinationPageID: pageID)
        let mapping = PageMapping(sources: catalog.sources,
            destination: PageMappingDestination(sessionID: source.sessionID, baseRevisionID: source.revision.revisionID,
                newRevisionID: RevisionID(rawValue: UUID())), orderedDestinationPageIDs: [pageID], rows: [row])
        let inspection = FoundationStageInspection(source: source,
            permissions: PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none,
                canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true),
            securityRevision: -1, authoredPermissions: UInt32.max, signatureCount: 0, certificationPermissions: [], pageCount: 1)
        var transformReply = envelope(for: transform, inspection: inspection,
            stage: WorkerStageReceipt(contentHash: hash, byteCount: Int64(bytes.count)), error: nil)
        transformReply.pageTransform = PageTransformResult(outputs: [PageTransformOutput(bytes: bytes, mapping: mapping)])
        try assertReplyControl(comparisonReply, for: comparison)
        try assertReplyControl(transformReply, for: transform)
        return (comparisonReply, transformReply)
    }

    private func envelope(for request: FoundationStageRequest, inspection: FoundationStageInspection?,
                          stage: WorkerStageReceipt?, error: OperationError?) -> FoundationStageReply {
        let count = request.transport.sources.count + (request.phase.requiresStage ? 1 : 0)
        return FoundationStageReply(operationID: request.transport.operation.operationID,
            sessionID: request.transport.operation.sessionID, revision: request.transport.sources[0].revision,
            stageID: request.transport.stage.stageID, inspection: inspection, stage: stage, error: error,
            cleanup: FoundationStageCleanup(operationID: request.transport.operation.operationID,
                stageID: request.transport.stage.stageID, received: count, closed: count))
    }

    private func errorReply(for request: FoundationStageRequest) -> FoundationStageReply {
        envelope(for: request, inspection: nil, stage: nil, error: OperationError(code: .cancelled))
    }

    private func assertRequestControl(_ request: FoundationStageRequest) throws {
        try request.validate()
        let decoded = try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONEncoder().encode(request))
        try decoded.validate()
        XCTAssertEqual(decoded, request)
    }

    private func assertRejectedRequest(_ request: FoundationStageRequest) {
        XCTAssertThrowsError(try request.validate()) { XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent) }
        XCTAssertThrowsError(try {
            let decoded = try WorkerTransportCodec.decode(FoundationStageRequest.self, JSONEncoder().encode(request))
            try decoded.validate()
        }()) { XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent) }
    }

    private func assertReplyControl(_ reply: FoundationStageReply, for request: FoundationStageRequest) throws {
        try reply.validate(for: request)
        XCTAssertEqual(try FoundationStageReply.decode(JSONEncoder().encode(reply), for: request), reply)
    }

    private func assertRejectedReply(_ reply: FoundationStageReply, for request: FoundationStageRequest) {
        XCTAssertThrowsError(try reply.validate(for: request)) { XCTAssertEqual(($0 as? OperationError)?.code, .verificationFailed) }
        XCTAssertThrowsError(try FoundationStageReply.decode(JSONEncoder().encode(reply), for: request)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .verificationFailed)
        }
    }
}
