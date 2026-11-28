import Foundation
import XCTest
@testable import LDUPdf

@MainActor final class T071VisualSignatureCoordinatorTests: XCTestCase {
    private let sessionID = SessionID(rawValue: UUID())
    private let revisionID = RevisionID(rawValue: UUID())
    private let pageID = PageID(rawValue: UUID())
    private let bounds = PDFRect(x: 30, y: 70, width: 120, height: 24)
    private let typed = ReviewVisualMark.typed(text: "ALPHA RIVER", fontName: "Helvetica")
    private let strokes = [[PDFPoint(x: 1, y: 2), PDFPoint(x: 4, y: 6), PDFPoint(x: 8, y: 3)]]

    func testT071TypedAndDrawnCreationValidateWithoutStoring() throws {
        let store = T071SignatureStore()
        let coordinator = makeCoordinator(store: store)
        XCTAssertThrowsError(try prepare(coordinator)) {
            XCTAssertEqual($0 as? VisualSignatureCoordinator.PlacementError, .missingCurrentMark)
        }
        try coordinator.createTyped(name: "ALPHA RIVER", fontName: "Helvetica")
        XCTAssertEqual(coordinator.current?.mark, typed)
        XCTAssertEqual(VisualSignatureCoordinator.supportedTypedFonts, ["Helvetica"])
        XCTAssertThrowsError(try coordinator.createTyped(name: "", fontName: "Helvetica"))
        XCTAssertThrowsError(try coordinator.createTyped(name: "ALPHA RIVER", fontName: "bad/font"))
        XCTAssertThrowsError(try coordinator.createTyped(name: "ALPHA RIVER", fontName: "Times-Roman")) {
            XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
        }
        XCTAssertEqual(coordinator.current?.mark, typed)
        try coordinator.createDrawn(strokes: strokes)
        XCTAssertEqual(coordinator.current?.mark, .drawn(strokes: strokes))
        XCTAssertThrowsError(try coordinator.createDrawn(strokes: []))
        XCTAssertEqual(coordinator.current?.mark, .drawn(strokes: strokes))
        try coordinator.setCurrentRetention(false)
        XCTAssertEqual(try prepare(coordinator).signature.reusePolicy, .ephemeral)
        XCTAssertEqual(store.insertCount, 0)
        XCTAssertEqual(store.deleteCount, 0)
        XCTAssertTrue(try coordinator.retainedMarkIDs().isEmpty)
    }

    func testT071OptInSelectionOptOutAndDelete() throws {
        let store = T071SignatureStore()
        let coordinator = makeCoordinator(store: store)
        try coordinator.createTyped(name: "ALPHA RIVER", fontName: "Helvetica")
        try coordinator.setCurrentRetention(true)
        try coordinator.setCurrentRetention(true)
        let typedID = try XCTUnwrap(coordinator.currentRetainedID)
        XCTAssertEqual(store.insertCount, 1)
        XCTAssertEqual(try coordinator.retainedMarkIDs(), [typedID])

        try coordinator.createDrawn(strokes: strokes)
        XCTAssertNil(coordinator.currentRetainedID)
        XCTAssertEqual(try coordinator.select(.retained(typedID)).mark, typed)
        let reused = try prepare(coordinator).signature
        XCTAssertEqual(reused.mark, typed)
        XCTAssertEqual(reused.reusePolicy, .encryptedOptIn(assetID: typedID))
        XCTAssertEqual(try coordinator.select(.current).mark, .drawn(strokes: strokes))

        try coordinator.setCurrentRetention(true)
        let drawnID = try XCTUnwrap(coordinator.currentRetainedID)
        XCTAssertEqual(try store.load(drawnID), .drawn(strokes: strokes))
        try coordinator.select(.retained(drawnID))
        try coordinator.setCurrentRetention(false)
        XCTAssertNil(coordinator.currentRetainedID)
        XCTAssertEqual(coordinator.selection, .current)
        XCTAssertEqual(try prepare(coordinator).signature.reusePolicy, .ephemeral)
        XCTAssertThrowsError(try coordinator.select(.retained(drawnID)))

        let newCoordinator = makeCoordinator(store: store)
        XCTAssertNil(newCoordinator.current)
        XCTAssertEqual(try newCoordinator.select(.retained(typedID)).mark, typed)
        try newCoordinator.deleteRetainedMark(typedID)
        XCTAssertEqual(newCoordinator.selection, .current)
        XCTAssertTrue(try newCoordinator.retainedMarkIDs().isEmpty)
        XCTAssertThrowsError(try coordinator.select(.retained(typedID)))
        XCTAssertEqual(store.deleteCount, 2)
    }

    func testT071TypedAlternativeAndDrawingDispatchExactUS3Request() async throws {
        let recorder = T071SignatureExecutionRecorder()
        let coordinator = VisualSignatureCoordinator(store: T071SignatureStore(), execute: recorder.execute)
        try coordinator.createTyped(name: "ALPHA RIVER", fontName: "Helvetica")
        let typedID = UUID()
        let typedPlacement = try prepare(coordinator, operationID: typedID)
        try coordinator.createDrawn(strokes: strokes)
        let drawnID = UUID()
        let drawnPlacement = try prepare(coordinator, operationID: drawnID)

        for (placement, operationID, mark) in [
            (typedPlacement, typedID, typed),
            (drawnPlacement, drawnID, ReviewVisualMark.drawn(strokes: strokes))
        ] {
            let request = placement.request
            XCTAssertEqual(request, OperationRequest(operationID: operationID, sessionID: sessionID,
                expectedRevisionID: revisionID, command: .review(command: .placeVisualSignature(pageID: pageID,
                    annotationID: placement.signature.signatureID, bounds: bounds, mark: mark)), idempotencyKey: request.idempotencyKey))
            let inspected = inspection(for: placement, fill: false)
            XCTAssertNil(try coordinator.placementWarning(for: placement, inspection: inspected))
            await expectPlaceError(.cancelled, coordinator, placement, inspected)
        }
        XCTAssertNotEqual(typedPlacement.signature.signatureID, drawnPlacement.signature.signatureID)
        XCTAssertNotEqual(typedPlacement.request.idempotencyKey, drawnPlacement.request.idempotencyKey)
        XCTAssertEqual(recorder.calls.map { $0.request }, [typedPlacement.request, drawnPlacement.request])
        XCTAssertTrue(recorder.calls.allSatisfy { $0.consent == nil })
    }

    func testT071DeletedRetainedMarkCannotDispatchPreparedPlacement() async throws {
        let store = T071SignatureStore()
        let recorder = T071SignatureExecutionRecorder()
        let coordinator = VisualSignatureCoordinator(store: store, execute: recorder.execute)
        try coordinator.createTyped(name: "ALPHA RIVER", fontName: "Helvetica")
        try coordinator.setCurrentRetention(true)
        let retainedID = try XCTUnwrap(coordinator.currentRetainedID)
        try coordinator.select(.retained(retainedID))
        let placement = try prepare(coordinator)
        try makeCoordinator(store: store).deleteRetainedMark(retainedID)

        do {
            _ = try await coordinator.place(placement, inspection: inspection(for: placement))
            XCTFail("Expected the deleted mark to be unavailable")
        } catch {
            XCTAssertEqual(error as? VisualSignatureCoordinator.PlacementError, .retainedMarkUnavailable)
        }
        XCTAssertTrue(recorder.calls.isEmpty)
    }

    func testT071SignedPlacementRequiresExactConsentBeforeDispatch() async throws {
        let recorder = T071SignatureExecutionRecorder()
        let coordinator = VisualSignatureCoordinator(store: T071SignatureStore(), execute: recorder.execute)
        try coordinator.createTyped(name: "ALPHA RIVER", fontName: "Helvetica")
        let placement = try prepare(coordinator)
        let signed = inspection(for: placement, presence: .present)
        let warning = try XCTUnwrap(try coordinator.placementWarning(for: placement, inspection: signed))
        XCTAssertEqual(warning.request, placement.request)
        XCTAssertEqual(warning.input, signed.source.revision)
        XCTAssertEqual(warning.action, .annotate)
        XCTAssertTrue(SignatureInvalidationWarning.message.contains("may invalidate"))
        await expectPlaceError(.fidelityRequiresReview, coordinator, placement, signed)

        let otherAction = try XCTUnwrap(try PermissionAuthorizer.warning(for: .fill, request: placement.request,
            source: signed.source, inspection: signed))
        let consent = SignatureInvalidationConsent(acknowledging: warning)
        await expectPlaceError(.fidelityRequiresReview, coordinator, placement, signed, consent: .init(acknowledging: otherAction))
        let changedSource = inspection(for: placement, presence: .present, hash: String(repeating: "b", count: 64))
        await expectPlaceError(.fidelityRequiresReview, coordinator, placement, changedSource, consent: consent)
        let changedPlacement = try prepare(coordinator, operationID: placement.request.operationID,
            bounds: PDFRect(x: 40, y: 70, width: 120, height: 24))
        await expectPlaceError(.fidelityRequiresReview, coordinator, changedPlacement, signed, consent: consent)
        XCTAssertTrue(recorder.calls.isEmpty)

        await expectPlaceError(.cancelled, coordinator, placement, signed, consent: consent)
        XCTAssertEqual(recorder.calls.map { $0.request }, [placement.request])
        XCTAssertEqual(recorder.calls.first?.consent, consent)
    }

    func testT071PermissionAndInspectionRefusalsDoNotDispatch() async throws {
        let recorder = T071SignatureExecutionRecorder()
        let coordinator = VisualSignatureCoordinator(store: T071SignatureStore(), execute: recorder.execute)
        try coordinator.createDrawn(strokes: strokes)
        let placement = try prepare(coordinator)
        let denied = inspection(for: placement, presence: .present, annotate: false, fill: true)
        XCTAssertThrowsError(try coordinator.placementWarning(for: placement, inspection: denied)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .permissionDenied)
        }
        await expectPlaceError(.permissionDenied, coordinator, placement, denied)
        await expectPlaceError(.verificationFailed, coordinator, placement, inspection(for: placement, presence: .unknown))
        let stale = inspection(for: placement, revision: RevisionID(rawValue: UUID()))
        await expectPlaceError(.revisionConflict, coordinator, placement, stale)
        XCTAssertTrue(recorder.calls.isEmpty)
    }

    func testT071FieldPlacementIsExplicitlyUnavailable() throws {
        let coordinator = makeCoordinator(store: T071SignatureStore())
        try coordinator.createTyped(name: "ALPHA RIVER", fontName: "Helvetica")
        XCTAssertThrowsError(try coordinator.preparePlacement(sessionID: sessionID, revisionID: revisionID, destination: .field)) {
            XCTAssertEqual($0 as? VisualSignatureCoordinator.PlacementError, .fieldPlacementUnavailable)
        }
        XCTAssertTrue(VisualSignatureCoordinator.fieldPlacementUnavailableMessage.contains("unavailable"))
    }

    func testT071VisualLabelsAndReadOnlyCertificateEvidenceAreSeparate() throws {
        let coordinator = makeCoordinator(store: T071SignatureStore())
        try coordinator.createTyped(name: "ALPHA RIVER", fontName: "Helvetica")
        let placement = try prepare(coordinator)
        for label in [VisualSignatureCoordinator.visualMarkLabel, VisualSignatureCoordinator.placedMessage] {
            XCTAssertTrue(label.lowercased().contains("visual"))
            XCTAssertFalse(label.lowercased().contains("certified"))
        }
        XCTAssertTrue(VisualSignatureCoordinator.disclosure.contains("not a certified digital signature"))
        XCTAssertNil(coordinator.certificateEvidence(for: inspection(for: placement)))
        XCTAssertEqual(coordinator.certificateEvidence(for: inspection(for: placement, presence: .unknown)),
            CertificateSignatureEvidence(revisionID: revisionID, status: .unknown))
        XCTAssertEqual(coordinator.certificateEvidence(for: inspection(for: placement, presence: .present)),
            CertificateSignatureEvidence(revisionID: revisionID, status: .present))
    }

    private func makeCoordinator(store: T071SignatureStore) -> VisualSignatureCoordinator {
        VisualSignatureCoordinator(store: store) { _, _ in throw OperationError(code: .cancelled) }
    }

    private func prepare(_ coordinator: VisualSignatureCoordinator, operationID: UUID = UUID(),
                         bounds: PDFRect? = nil) throws -> VisualSignatureCoordinator.Placement {
        try coordinator.preparePlacement(sessionID: sessionID, revisionID: revisionID,
            destination: .page(pageID: pageID, bounds: bounds ?? self.bounds), operationID: operationID)
    }

    private func inspection(for placement: VisualSignatureCoordinator.Placement,
                            presence: CertificateSignaturePresence = .absent, annotate: Bool = true, fill: Bool = true,
                            revision: RevisionID? = nil, hash: String = String(repeating: "a", count: 64)) -> PermissionInspection {
        let binding = RevisionBinding(revisionID: revision ?? revisionID, contentHash: hash)
        let source = WorkerSourceDescriptor(operationID: placement.request.operationID, sessionID: sessionID, revision: binding,
            identity: .init(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash), byteCount: 50)
        return PermissionInspection(source: source, permissions: .init(encrypted: false, locked: false, authenticatedRole: .none,
            canCopy: true, canEdit: false, canAnnotate: annotate, canFill: fill, canSign: false, canPrint: true), certificateSignatures: presence)
    }

    private func expectPlaceError(_ code: OperationErrorCode, _ coordinator: VisualSignatureCoordinator,
                                  _ placement: VisualSignatureCoordinator.Placement, _ inspection: PermissionInspection,
                                  consent: SignatureInvalidationConsent? = nil, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await coordinator.place(placement, inspection: inspection, consent: consent)
            XCTFail("Expected placement to stop", file: file, line: line)
        } catch {
            XCTAssertEqual((error as? OperationError)?.code, code, file: file, line: line)
        }
    }
}

@MainActor private final class T071SignatureStore: VisualSignatureStore {
    private var marks: [UUID: ReviewVisualMark] = [:]
    private(set) var insertCount = 0
    private(set) var deleteCount = 0

    func list() throws -> [UUID] { Array(marks.keys) }

    func load(_ assetID: UUID) throws -> ReviewVisualMark {
        guard let mark = marks[assetID] else { throw OperationError(code: .unsupportedContent) }
        return mark
    }

    func insert(_ mark: ReviewVisualMark, assetID: UUID) throws {
        insertCount += 1
        marks[assetID] = mark
    }

    func delete(_ assetID: UUID) throws {
        deleteCount += 1
        marks.removeValue(forKey: assetID)
    }
}

@MainActor private final class T071SignatureExecutionRecorder {
    private(set) var calls: [(request: OperationRequest, consent: SignatureInvalidationConsent?)] = []

    func execute(_ request: OperationRequest, _ consent: SignatureInvalidationConsent?) async throws -> ReviewCommitResult {
        calls.append((request, consent))
        throw OperationError(code: .cancelled)
    }
}
