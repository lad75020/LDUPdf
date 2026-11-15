#if DEBUG
import CoreGraphics
import CoreText
import CryptoKit
import Darwin
import Foundation
import PDFKit
import Vision
import XCTest
@testable import LDUPdf

/// Source-only E2 gate. No native execution is claimed by this file's presence.
/// All fixtures are generated here; no product code receives the ground truth.
@MainActor final class OCRQualificationTests: XCTestCase {
    nonisolated override func setUp() async throws {
        try await super.setUp()
        try await Self.prepareOwnerControlledBoundary()
    }
    private static func prepareOwnerControlledBoundary() async throws {
        // The parent opts in for separate test scenarios. Never recover/replay
        // inside a failed quality-matrix iteration or change a failed assertion.
        guard ProcessInfo.processInfo.environment["LDUPDF_T019_RECOVER_AT_TEST_BOUNDARY"] == "1" else { return }
        let client = DocumentWorkerClient()
        defer { client.close() }
        try await recoverExplicitly(client)
    }

    func testDeadlinePolicyIsFiniteKindBoundAndLateTicketsCannotTerminateWork() throws {
        XCTAssertEqual(FoundationOperationKind.standard.workerSeconds, 12)
        XCTAssertEqual(FoundationOperationKind.accurateOCR.workerSeconds, 90)
        XCTAssertEqual(FoundationOperationKind.cancellationSeconds, 12)
        XCTAssertEqual(FoundationOperationKind.standard.hostWait(standard: .seconds(20)), .seconds(20))
        XCTAssertEqual(FoundationOperationKind.standard.hostWait(standard: .milliseconds(1)), .milliseconds(1))
        XCTAssertEqual(FoundationOperationKind.accurateOCR.hostWait(standard: .milliseconds(1)), .seconds(98))
        for mode in [FoundationQualificationMode.nativeEntered, .stallRollback, .stallClose,
                     .platformSelectedFlatten, .editText, .ocrInventory, .ocrEditSavedEN, .ocrEditSavedFR] {
            XCTAssertEqual(mode.operationKind(phase: .roundTrip), .standard)
        }
        for mode in [FoundationQualificationMode.ocrSearchableEN, .ocrSearchableFR, .ocrSearchableDE, .ocrSearchableES,
                     .ocrEditableEN, .ocrEditableFR, .ocrEditableDE, .ocrEditableES, .ocrLowConfidence,
                     .ocrUnsupported, .ocrAfterRecognition, .ocrBeforeRecognition, .ocrUnresponsiveRecognition, .ocrAfterWrite] {
            XCTAssertEqual(mode.operationKind(phase: .roundTrip), .accurateOCR)
            XCTAssertEqual(mode.operationKind(phase: .inspect), .standard)
        }
        let second: UInt64 = 1_000_000_000
        let token = UUID()
        var cold = FoundationOperationDeadline(token: token, kind: .accurateOCR, now: 0)
        let initial = cold.ticket
        XCTAssertFalse(cold.ownsExpiration(initial, now: 26 * second), "Cold load consumes the same finite budget")
        XCTAssertFalse(cold.ownsExpiration(initial, now: 90 * second - 1))
        XCTAssertTrue(cold.ownsExpiration(initial, now: 90 * second))
        cold.cancel(now: 30 * second)
        XCTAssertEqual(cold.deadline, 42 * second)
        XCTAssertFalse(cold.ownsExpiration(initial, now: 100 * second), "Queued pre-cancel callback is retired")
        XCTAssertFalse(cold.ownsExpiration(cold.ticket, now: 42 * second - 1))
        XCTAssertTrue(cold.ownsExpiration(cold.ticket, now: 42 * second))
        let cancellation = cold.ticket
        cold.cancel(now: 40 * second)
        XCTAssertEqual(cold.ticket, cancellation); XCTAssertEqual(cold.deadline, 42 * second)
        cold.finish()
        XCTAssertFalse(cold.ownsExpiration(cancellation, now: UInt64.max))
        XCTAssertFalse(cold.ownsExpiration(cold.ticket, now: UInt64.max))
        let next = FoundationOperationDeadline(token: UUID(), kind: .accurateOCR, now: 50 * second)
        XCTAssertFalse(next.ownsExpiration(initial, now: UInt64.max), "Old token cannot expire a subsequent job")
        var nearEnd = FoundationOperationDeadline(token: UUID(), kind: .accurateOCR, now: 0)
        nearEnd.cancel(now: 89 * second); XCTAssertEqual(nearEnd.deadline, 90 * second)
        let standard = FoundationOperationDeadline(token: UUID(), kind: .standard, now: 0)
        XCTAssertFalse(standard.ownsExpiration(standard.ticket, now: 12 * second - 1))
        XCTAssertTrue(standard.ownsExpiration(standard.ticket, now: 12 * second))
    }

    func testUnresponsiveOCRHitsActualWatchdogWithoutLongSleepOrReplay() async throws {
        try await exerciseWatchdog(cancelFirst: false)
    }

    func testUnresponsiveCancelledOCRRetiresOldTimerAndUsesShortTerminationBound() async throws {
        try await exerciseWatchdog(cancelFirst: true)
    }

    func testHostLateDeadlineCannotInvalidateCompletedOrSubsequentOCR() async throws {
        let fixture = try await T019Fixtures.make()
        let a = try await T019Files.create(fixture.bytes), b = try await T019Files.create(fixture.bytes)
        let client = DocumentWorkerClient()
        defer { client.close() }
        do {
            client.armFoundationForQualification(.ocrBeforeRecognition)
            let first = Task { try await client.execute(a.request, credential: nil, sources: [a.source], stages: [a.stage]) }
            let idA = a.request.transport.operation.operationID
            let heldA = try await waitForPhase(client, idA, .ocrRecognitionPending)
            let tokenA = try XCTUnwrap(client.deadlineTokenForQualification(idA))
            XCTAssertEqual(heldA.watchdogKind, .accurateOCR)
            XCTAssertTrue(try XCTUnwrap(heldA.ocrProgress).recognitionIsIndeterminate)
            XCTAssertEqual(heldA.ocrProgress?.processedPages, 0)
            XCTAssertEqual(heldA.ocrProgress?.totalPages, 2)
            _ = try await client.controlFoundationForQualification(idA, action: "cancel")
            let cancelled = try await first.value
            XCTAssertEqual(cancelled.error?.code, .cancelled); XCTAssertNil(cancelled.stage)
            XCTAssertNotNil(cancelled.cleanup); XCTAssertTrue(client.foundationDrained)
            XCTAssertFalse(client.expireHostDeadlineForQualification(idA, token: tokenA))

            client.armFoundationForQualification(.ocrBeforeRecognition)
            let second = Task { try await client.execute(b.request, credential: nil, sources: [b.source], stages: [b.stage]) }
            let idB = b.request.transport.operation.operationID
            _ = try await waitForPhase(client, idB, .ocrRecognitionPending)
            let tokenB = try XCTUnwrap(client.deadlineTokenForQualification(idB))
            XCTAssertNotEqual(tokenA, tokenB)
            XCTAssertFalse(client.expireHostDeadlineForQualification(idA, token: tokenA))
            XCTAssertFalse(client.expireHostDeadlineForQualification(idB, token: tokenA))
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 2)
            XCTAssertTrue(client.expireHostDeadlineForQualification(idB, token: tokenB), "Current callback must still enforce timeout")
            do { _ = try await second.value; XCTFail("A timed-out host transfer returned success") }
            catch let error as OperationError { XCTAssertEqual(error.code, .workerCrashed) }
            try await Self.recoverExplicitly(client)
            XCTAssertTrue(client.foundationDrained)
            XCTAssertFalse(client.expireHostDeadlineForQualification(idB, token: tokenB))
            let sourceA = try await a.read(a.source), sourceB = try await b.read(b.source)
            let stageA = try await a.read(a.stage), stageB = try await b.read(b.stage)
            XCTAssertEqual(sourceA, fixture.bytes); XCTAssertEqual(sourceB, fixture.bytes)
            XCTAssertTrue(stageA.isEmpty); XCTAssertTrue(stageB.isEmpty)
            XCTAssertEqual(try client.qualificationSnapshot().terminalResumptions, 2)
        } catch { try? await a.close(); try? await b.close(); throw error }
        try await a.close(); try await b.close()
    }

    private func exerciseWatchdog(cancelFirst: Bool) async throws {
        let fixture = try await T019Fixtures.make()
        let files = try await T019Files.create(fixture.bytes)
        let client = DocumentWorkerClient()
        defer { client.close() }
        do {
            client.armFoundationForQualification(.ocrUnresponsiveRecognition)
            let task = Task { try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage]) }
            let id = files.request.transport.operation.operationID
            let held = try await waitForPhase(client, id, .ocrRecognitionPending)
            XCTAssertEqual(held.watchdogKind, .accurateOCR); XCTAssertEqual(held.watchdogGeneration, 0)
            XCTAssertFalse(held.wrote); XCTAssertFalse(held.cleanupComplete)
            if cancelFirst {
                let cancelled = try await client.controlFoundationForQualification(id, action: "cancel")
                XCTAssertEqual(cancelled?.cancellationRequested, true)
                XCTAssertEqual(cancelled?.watchdogGeneration, 1)
                let stale = try await client.controlFoundationForQualification(id, action: "expire-stale-watchdog")
                XCTAssertEqual(stale?.processID, held.processID)
                XCTAssertEqual(stale?.phase, .ocrRecognitionPending, "Retired callback cannot terminate held work")
            }
            do { try await client.recover(); XCTFail("Undrained work admitted early recovery") }
            catch let error as OperationError { XCTAssertEqual(error.code, .resourceLimit) }
            // Inject callback time into the actual owned watchdog. This kills the
            // real signed helper; a local workerCrashed code alone is insufficient.
            _ = try? await client.controlFoundationForQualification(id, action: "expire-watchdog")
            do { _ = try await task.value; XCTFail("Unresponsive OCR returned a successful reply") }
            catch let error as OperationError { XCTAssertEqual(error.code, .workerCrashed) }
            var dead = false
            for _ in 0..<80 {
                errno = 0
                if kill(held.processID, 0) == -1 && errno == ESRCH { dead = true; break }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertTrue(dead, "Watchdog must actually terminate the unhealthy signed helper")
            XCTAssertFalse(client.foundationDrained)
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 1)
            try await Self.recoverExplicitly(client)
            do {
                _ = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
                XCTFail("Failed operation was replayed after recovery")
            } catch let error as OperationError { XCTAssertEqual(error.code, .recoveryRequired) }
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 1)
            let stage = try await files.read(files.stage), source = try await files.read(files.source)
            XCTAssertTrue(stage.isEmpty); XCTAssertEqual(source, fixture.bytes)
        } catch { try? await files.close(); throw error }
        try await files.close()
    }

    private static func recoverExplicitly(_ client: DocumentWorkerClient) async throws {
        let until = ContinuousClock.now.advanced(by: .seconds(16))
        repeat {
            do { try await client.recover(); return }
            catch let error as OperationError where [.recoveryRequired, .resourceLimit].contains(error.code) {
                guard ContinuousClock.now < until else { throw error }
                try await Task.sleep(for: .milliseconds(50))
            }
        } while true
    }
    private func waitForPhase(_ client: DocumentWorkerClient, _ id: UUID, _ phase: FoundationQualificationPhase)
        async throws -> FoundationQualificationObservation {
        let until = ContinuousClock.now.advanced(by: .seconds(95))
        repeat {
            do {
                if let observed = try await client.controlFoundationForQualification(id, action: "observe"), observed.phase == phase {
                    return observed
                }
            } catch let error as OperationError where error.code == .resourceLimit {}
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < until
        throw OperationError(code: .verificationFailed)
    }

    func testRuntimeVisionRevisionsAndLanguagesAreRecordedWithoutCertification() async throws {
        let fixture = try await T019Fixtures.make()
        let result = try await run(fixture.bytes, mode: "ocrInventory", inspect: true)
        XCTAssertNil(result.reply.error)
        XCTAssertTrue(result.output.isEmpty)
        let report = result.report
        XCTAssertFalse(report.runtime.isEmpty)
        XCTAssertTrue(report.runtime.contains { $0.revision == report.revision && !$0.unavailable && !$0.accurate.isEmpty })
        XCTAssertTrue(report.certifiedLanguages.isEmpty, "Availability alone must never certify a language")
        attach(try JSONEncoder().encode(report), name: "T019-runtime-revisions-languages.json")
    }

    func testSearchablePerLanguageRecallOnRotationCropSkewAndMixedPages() async throws {
        // SC-005: >=19 of these 20 exact known phrases PER language AND case.
        // These four are candidate qualification languages, not advertised support.
        for language in ["EN", "FR", "DE", "ES"] {
            for geometry in T019Fixtures.Geometry.allCases {
                let fixture = try await T019Fixtures.make(language: language, geometry: geometry)
                let result = try await run(fixture.bytes, mode: "ocrSearchable" + language)
                XCTAssertNil(result.reply.error, "Required positive case refused: \(language)/\(geometry)")
                guard result.reply.error == nil else { continue }
                XCTAssertEqual(result.report.status, "COMPLETE")
                try await Task.detached {
                    try T019Oracle.searchable(fixture, output: result.output)
                }.value
                let extraction = try await Task.detached { try T019Oracle.text(result.output, page: 0) }.value
                let hits = fixture.phrases.filter { extraction.contains($0) }.count
                XCTAssertGreaterThanOrEqual(Double(hits) / Double(fixture.phrases.count), 0.95,
                    "SC-005 is an exact known-phrase gate, not character or aggregate recall")
                attach(Data("language=\(language) case=\(geometry) hits=\(hits) total=20 recall=\(Double(hits) / 20)".utf8),
                    name: "T019-recall-\(language)-\(geometry).txt")
                attach(result.output, name: "T019-searchable-\(language)-\(geometry).pdf")
            }
        }
    }

    func testVisibleEditableRecognizedGlyphsCanBeEditedAfterSavedReopen() async throws {
        for language in ["EN", "FR", "DE", "ES"] {
            for geometry in T019Fixtures.Geometry.allCases {
                let fixture = try await T019Fixtures.make(language: language, geometry: geometry)
                let reconstructed = try await run(fixture.bytes, mode: "ocrEditable" + language)
                XCTAssertNil(reconstructed.reply.error, "Visible reconstruction required for \(geometry)")
                guard reconstructed.reply.error == nil else { continue }
                let before = reconstructed.output
                try await Task.detached {
                    try T019Oracle.visibleTextObjects(before)
                    try T019Oracle.geometryAndTextAlignment(fixture, output: before)
                }.value
                let extraction = try await Task.detached { try T019Oracle.text(before, page: 0) }.value
                let hits = fixture.phrases.filter { extraction.contains($0) }.count
                XCTAssertGreaterThanOrEqual(Double(hits) / 20, 0.95, "Visible mode SC-005 per language/case")
                attach(Data("language=\(language) case=\(geometry) mode=editable hits=\(hits) total=20".utf8),
                    name: "T019-editable-recall-\(language)-\(geometry).txt")
                // This second request consumes the first request's saved byte product.
                let edited = try await run(before, mode: "ocrEditSaved" + language)
                XCTAssertNil(edited.reply.error, "Editing reconstructed REAL text objects must succeed")
                guard edited.reply.error == nil else { continue }
                XCTAssertEqual(edited.report.status, "COMPLETE")
                XCTAssertEqual(edited.report.editedOldText, fixture.phrases[0])
                XCTAssertEqual(edited.report.editedNewText, String(fixture.phrases[0].dropLast(2)) + "99")
                try await Task.detached {
                    try T019Oracle.edited(fixture, reconstructed: before, output: edited.output)
                }.value
                attach(before, name: "T019-visible-before-\(language)-\(geometry).pdf")
                attach(edited.output, name: "T019-visible-edited-\(language)-\(geometry).pdf")
            }
        }
    }

    func testSavedVisibleEditPreservesUnselectedLinePaint() async throws {
        // Focused selector for the captured GenerateContent paint loss.
        // The existing full language/geometry matrix remains unchanged.
        let fixture = try await T019Fixtures.make()
        let reconstructed = try await run(fixture.bytes, mode: "ocrEditableEN")
        XCTAssertNil(reconstructed.reply.error)
        XCTAssertEqual(reconstructed.report.status, "COMPLETE")
        guard reconstructed.reply.error == nil else { return }
        let before = reconstructed.output
        try await Task.detached {
            try T019Oracle.visibleTextObjects(before)
            try T019Oracle.geometryAndTextAlignment(fixture, output: before)
            let extraction = try T019Oracle.text(before, page: 0)
            XCTAssertGreaterThanOrEqual(fixture.phrases.filter { extraction.contains($0) }.count, 19)
        }.value
        let edited = try await run(before, mode: "ocrEditSavedEN")
        XCTAssertNil(edited.reply.error)
        XCTAssertEqual(edited.report.status, "COMPLETE")
        guard edited.reply.error == nil else { return }
        XCTAssertEqual(edited.report.editedOldText, fixture.phrases[0])
        XCTAssertEqual(edited.report.editedNewText, String(fixture.phrases[0].dropLast(2)) + "99")
        try await Task.detached {
            // Reuse every original edit criterion: zero changed pixels outside
            // the line, independent visible rerecognition, extraction and the
            // unselected digital page. No color-only substitute for fidelity.
            try T019Oracle.edited(fixture, reconstructed: before, output: edited.output)
        }.value
        attach(before, name: "T019-focused-paint-before.pdf")
        attach(edited.output, name: "T019-focused-paint-edited.pdf")
    }

    func testCroppedOCRRetainsOutsideInkWhenSavedCropIsExpanded() async throws {
        for geometry in [T019Fixtures.Geometry.crop, .rotate90, .rotate180, .rotate270] {
            let fixture = try await T019Fixtures.make(geometry: geometry, outsideCropInk: true)
            for mode in ["ocrSearchableEN", "ocrEditableEN"] {
                let result = try await run(fixture.bytes, mode: mode, selected: [0])
                XCTAssertNil(result.reply.error, "Cropped inputs remain a required positive case: \(mode)/\(geometry)")
                guard result.reply.error == nil else { continue }
                let expanded = try await Task.detached {
                    XCTAssertTrue(try T019Oracle.text(fixture.bytes, page: 0).isEmpty, "Outside-crop text is scan ink, not a native layer that skips reconstruction")
                    try T019Oracle.geometryAndTextAlignment(fixture, output: result.output)
                    try T019Oracle.unchangedPage(fixture.bytes, result.output, index: 1)
                    if mode == "ocrEditableEN" { try T019Oracle.visibleTextObjects(result.output) }
                    let extraction = try T019Oracle.text(result.output, page: 0)
                    XCTAssertGreaterThanOrEqual(fixture.phrases.filter { extraction.contains($0) }.count, 19,
                        "Retain >=19/20 exact phrases in each cropped case/mode")
                    return try T019Oracle.outsideCropPreserved(fixture.bytes, output: result.output)
                }.value
                attach(expanded.source, name: "T019-expanded-source-\(mode)-\(geometry).pdf")
                attach(expanded.output, name: "T019-expanded-output-\(mode)-\(geometry).pdf")
                attach(expanded.evidence, name: "T019-outside-crop-\(mode)-\(geometry).txt")
            }
        }
    }

    func testVisiblePlacementTracksRenderedInkOnUprightCropAndSkew() async throws {
        for geometry in [T019Fixtures.Geometry.upright, .crop, .skewPositive, .skewNegative] {
            let fixture = try await T019Fixtures.make(geometry: geometry)
            let result = try await run(fixture.bytes, mode: "ocrEditableEN")
            XCTAssertNil(result.reply.error)
            guard result.reply.error == nil else { continue }
            let evidence = try await Task.detached {
                try T019Oracle.visibleTextObjects(result.output)
                try T019Oracle.geometryAndTextAlignment(fixture, output: result.output)
                let extraction = try T019Oracle.text(result.output, page: 0)
                XCTAssertGreaterThanOrEqual(fixture.phrases.filter { extraction.contains($0) }.count, 19)
                return try T019Oracle.renderedInkAlignment(fixture, output: result.output)
            }.value
            attach(evidence, name: "T019-rendered-ink-and-selection-\(geometry).txt")
        }
    }

    func testFractionalCropBoxOutsideStripsDoNotEnterOCRAdmission() async throws {
        let fixture = try await T019Fixtures.make(geometry: .crop, outsideCropInk: true, fractionalCropBox: true)
        try await Task.detached {
            let page = try XCTUnwrap(PDFDocument(data: fixture.bytes)?.page(at: 0))
            let crop = page.bounds(for: .cropBox)
            XCTAssertEqual(crop, T019Fixtures.fractionalCrop)
            XCTAssertNotEqual(crop.width * 2, floor(crop.width * 2))
            XCTAssertNotEqual(crop.height * 2, floor(crop.height * 2))
            // The colored image strips begin exactly outside the crop, inside
            // the ceil-rounded last raster column/row. Distant outside ink alone
            // would not exercise the fractional padding admission defect.
            for strip in T019Fixtures.fractionalOutsideStrips {
                XCTAssertTrue(strip.minX >= crop.maxX || strip.minY >= crop.maxY)
            }
            XCTAssertTrue(try T019Oracle.text(fixture.bytes, page: 0).isEmpty)
        }.value
        for mode in ["ocrSearchableEN", "ocrEditableEN"] {
            let result = try await run(fixture.bytes, mode: mode, selected: [0])
            XCTAssertNil(result.reply.error, "Outside-only colored padding must not require paper/ink review: \(mode)")
            guard result.reply.error == nil else { continue }
            XCTAssertEqual(result.report.status, "COMPLETE")
            XCTAssertTrue(result.report.pages.contains { $0.index == 0 && $0.status == "COMPLETE" && $0.reasons.isEmpty })
            let expanded = try await Task.detached {
                try T019Oracle.geometryAndTextAlignment(fixture, output: result.output)
                try T019Oracle.unchangedPage(fixture.bytes, result.output, index: 1)
                if mode == "ocrEditableEN" { try T019Oracle.visibleTextObjects(result.output) }
                let extraction = try T019Oracle.text(result.output, page: 0)
                XCTAssertGreaterThanOrEqual(fixture.phrases.filter { extraction.contains($0) }.count, 19)
                return try T019Oracle.outsideCropPreserved(fixture.bytes, output: result.output)
            }.value
            attach(expanded.source, name: "T019-fractional-crop-source-\(mode).pdf")
            attach(expanded.output, name: "T019-fractional-crop-output-\(mode).pdf")
            attach(expanded.evidence, name: "T019-fractional-crop-preservation-\(mode).txt")
        }
    }

    func testImageOnlyAdmissionRefusesFontFormAndExtGStateTextCarriers() async throws {
        // A matching image-only control must reach recognition. Otherwise an
        // earlier metadata/catalog refusal could make every carrier look safe.
        for inherited in [false, true] {
            let control = try await run(T019Fixtures.imageOnlyCarrier("None", inheritedResources: inherited), mode: "ocrSearchableEN", selected: [0])
            XCTAssertEqual(control.reply.error?.code, .fidelityRequiresReview)
            XCTAssertTrue(control.report.pages.contains { $0.index == 0 && $0.reasons.contains("noRecognizedText") })
            XCTAssertNil(control.reply.stage); XCTAssertTrue(control.output.isEmpty)
        }
        for carrier in ["Font", "Form", "ExtGStateFont", "ExtGStateSMask"] {
            for inherited in [false, true] {
                let bytes = T019Fixtures.imageOnlyCarrier(carrier, inheritedResources: inherited)
                try await Task.detached {
                    XCTAssertTrue(try T019Oracle.text(bytes, page: 0).isEmpty,
                        "Empty extraction must actually reach image-only admission: \(carrier)")
                }.value
                for mode in ["ocrSearchableEN", "ocrEditableEN"] {
                    let result = try await run(bytes, mode: mode, selected: [0])
                    XCTAssertEqual(result.reply.error?.code, .fidelityRequiresReview,
                        "Retained native-text carrier: \(carrier), inherited=\(inherited), \(mode)")
                    XCTAssertEqual(result.report.status, "INCOMPLETE")
                    XCTAssertNotEqual(result.report.reason, "sourceOrStageRefusedBeforeRecognition",
                        "Exercise OCR resource admission, not an unrelated foundation preservation refusal")
                    XCTAssertTrue(result.report.pages.isEmpty, "Refuse before recognition/composition, not after missing text")
                    XCTAssertNil(result.reply.stage); XCTAssertTrue(result.output.isEmpty)
                }
            }
        }
    }

    func testFractionalCropBoxColoredInsideSamplesStillRequirePaperReview() async throws {
        let fixture = try await T019Fixtures.make(geometry: .crop, fractionalCropBox: true, fractionalInsideStrips: true)
        let result = try await run(fixture.bytes, mode: "ocrEditableEN", selected: [0])
        XCTAssertEqual(result.reply.error?.code, .fidelityRequiresReview)
        XCTAssertEqual(result.report.status, "INCOMPLETE")
        XCTAssertTrue(result.report.pages.contains { $0.index == 0 && $0.reasons.contains("nonWhitePaperRequiresReview") },
            "A valid in-crop sample must not be discarded along with ceil-rounded padding")
        XCTAssertNil(result.reply.stage); XCTAssertTrue(result.output.isEmpty)
    }

    func testUnsupportedLanguageIsExplicitlyIncompleteAndProducesNoStage() async throws {
        let fixture = try await T019Fixtures.make()
        let result = try await run(fixture.bytes, mode: "ocrUnsupported")
        XCTAssertEqual(result.reply.error?.code, .languageUnsupported)
        XCTAssertEqual(result.report.status, "INCOMPLETE")
        XCTAssertEqual(result.report.language, "zz-ZZ")
        XCTAssertNil(result.reply.stage); XCTAssertTrue(result.output.isEmpty)
    }

    func testLowConfidenceIsExplicitlyIncompleteAndProducesNoStage() async throws {
        // A named seam lowers REAL Vision candidate confidence to 0.01.
        // It proves policy deterministically; naturally low-confidence scans have
        // a separate gate below and must not be inferred from this injection.
        let fixture = try await T019Fixtures.make()
        let result = try await run(fixture.bytes, mode: "ocrLowConfidence")
        XCTAssertEqual(result.reply.error?.code, .fidelityRequiresReview)
        XCTAssertEqual(result.report.status, "INCOMPLETE")
        XCTAssertTrue(result.report.pages.contains { $0.reasons.contains("lowConfidence") && $0.minimumConfidence <= 0.01 })
        XCTAssertNil(result.reply.stage); XCTAssertTrue(result.output.isEmpty)
    }

    func testPartialAndUnreadablePagesNeverBecomeWholeJobSuccess() async throws {
        // Actual obscured/noisy bitmap, then a legible page in the SAME job.
        let fixture = try await T019Fixtures.make(partial: true)
        let result = try await run(fixture.bytes, mode: "ocrSearchableEN")
        XCTAssertEqual(result.reply.error?.code, .fidelityRequiresReview)
        XCTAssertEqual(result.report.status, "INCOMPLETE")
        XCTAssertTrue(result.report.pages.contains { $0.index == 0 && $0.status == "INCOMPLETE" })
        XCTAssertTrue(result.report.pages.contains { $0.index == 1 && $0.status == "COMPLETE" })
        XCTAssertNil(result.reply.stage); XCTAssertTrue(result.output.isEmpty)
        attach(try JSONEncoder().encode(result.report), name: "T019-partial-page-report.json")
    }

    func testPartialExistingTextLayerIsIncompleteRatherThanSkippedAsDigital() async throws {
        let fixture = try await T019Fixtures.make(partialExistingLayer: true)
        let result = try await run(fixture.bytes, mode: "ocrSearchableEN")
        XCTAssertEqual(result.reply.error?.code, .fidelityRequiresReview)
        XCTAssertEqual(result.report.status, "INCOMPLETE")
        XCTAssertTrue(result.report.pages.contains { $0.reasons.contains("existingTextWithUnqualifiedImageCoverage") })
        XCTAssertNil(result.reply.stage); XCTAssertTrue(result.output.isEmpty)
    }

    func testUnsupportedCatalogAndAdditionalPageBoxRefuseBeforeComposition() async throws {
        for feature in ["PageLabels", "Names", "OCProperties", "ArtBox"] {
            let bytes = T019Fixtures.unsupported(feature)
            let result = try await run(bytes, mode: "ocrSearchableEN")
            XCTAssertEqual(result.reply.error?.code, .fidelityRequiresReview, "Unqualified source property: \(feature)")
            XCTAssertEqual(result.report.status, "INCOMPLETE")
            XCTAssertNil(result.reply.stage); XCTAssertTrue(result.output.isEmpty)
        }
    }

    func testEditableColoredPaperRequiresReviewInsteadOfLosingBackground() async throws {
        let fixture = try await T019Fixtures.make(coloredPaper: true)
        let result = try await run(fixture.bytes, mode: "ocrEditableEN")
        XCTAssertEqual(result.reply.error?.code, .fidelityRequiresReview)
        XCTAssertEqual(result.report.status, "INCOMPLETE")
        XCTAssertTrue(result.report.pages.contains { $0.reasons.contains("nonWhitePaperRequiresReview") })
        XCTAssertNil(result.reply.stage); XCTAssertTrue(result.output.isEmpty)
    }

    func testAdmittedCreatorAndDatesSurviveOCRWhileUserTitleRequiresReview() async throws {
        let fixture = try await T019Fixtures.make()
        for includeTitle in [false, true] {
            let bytes = try await Task.detached {
                let doc = try XCTUnwrap(PDFDocument(data: fixture.bytes))
                var attributes: [AnyHashable: Any] = [PDFDocumentAttribute.creatorAttribute: "T019 synthetic creator",
                    PDFDocumentAttribute.creationDateAttribute: Date(timeIntervalSince1970: 1_700_000_000),
                    PDFDocumentAttribute.modificationDateAttribute: Date(timeIntervalSince1970: 1_700_000_100)]
                if includeTitle { attributes[PDFDocumentAttribute.titleAttribute] = "T019 requires explicit loss review" }
                doc.documentAttributes = attributes
                return try XCTUnwrap(doc.dataRepresentation())
            }.value
            let result = try await run(bytes, mode: "ocrSearchableEN")
            if includeTitle {
                XCTAssertEqual(result.reply.error?.code, .fidelityRequiresReview)
                XCTAssertEqual(result.report.status, "INCOMPLETE")
                XCTAssertNil(result.reply.stage); XCTAssertTrue(result.output.isEmpty)
            } else {
                XCTAssertNil(result.reply.error, "The admitted metadata subset must actually survive")
                guard result.reply.error == nil else { continue }
                try await Task.detached {
                    let source = try XCTUnwrap(PDFDocument(data: bytes)), saved = try XCTUnwrap(PDFDocument(data: result.output))
                    XCTAssertEqual(NSDictionary(dictionary: source.documentAttributes ?? [:]),
                        NSDictionary(dictionary: saved.documentAttributes ?? [:]))
                }.value
            }
        }
    }

    func testSelectedRangeLeavesUnselectedScanAndExistingTextUnchanged() async throws {
        let fixture = try await T019Fixtures.make(extraScan: true)
        let result = try await run(fixture.bytes, mode: "ocrSearchableEN", selected: [0])
        XCTAssertNil(result.reply.error)
        guard result.reply.error == nil else { return }
        try await Task.detached {
            try T019Oracle.unchangedPage(fixture.bytes, result.output, index: 1)
            try T019Oracle.unchangedPage(fixture.bytes, result.output, index: 2)
            XCTAssertTrue(try T019Oracle.text(result.output, page: 1).isEmpty)
            XCTAssertEqual(try T019Oracle.text(result.output, page: 2), "Already digital 314159")
        }.value
        XCTAssertTrue(result.report.pages.contains { $0.index == 1 && $0.status == "UNSELECTED" })
    }

    func testCancellationOfOCRRequestNeverReturnsACompleteOutput() async throws {
        let fixture = try await T019Fixtures.make()
        let files = try await T019Files.create(fixture.bytes)
        let client = DocumentWorkerClient()
        defer { client.close() }
        do {
            let mode = try XCTUnwrap(FoundationQualificationMode(rawValue: "ocrAfterRecognition"), "T019 seam absent (expected initial RED)")
            client.armFoundationForQualification(mode)
            let task = Task { try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage]) }
            let observed = try await waitForPhase(client, files.request.transport.operation.operationID, .ocrRecognitionHeld)
            XCTAssertEqual(observed.phase, .ocrRecognitionHeld, "Cancellation must follow actual Vision execution")
            XCTAssertEqual(observed.watchdogKind, .accurateOCR)
            _ = try await client.controlFoundationForQualification(files.request.transport.operation.operationID, action: "cancel")
            do {
                let reply = try await task.value
                XCTAssertEqual(reply.error?.code, .cancelled); XCTAssertNil(reply.stage)
            } catch let error as OperationError {
                XCTFail("Responsive post-recognition cancellation must cleanly drain: \(error.code)")
            }
            // No success is inferred from a returned RPC; actual drain/recovery
            // remains governed by the existing client and cleanup acknowledgement.
            XCTAssertTrue(client.foundationDrained)
            XCTAssertEqual(client.lastFoundationObservationForQualification?.ocrProgress?.phase, .cancelled)
            let output = try await files.read(files.stage), original = try await files.read(files.source)
            XCTAssertTrue(output.isEmpty); XCTAssertEqual(original, fixture.bytes)
        } catch { try? await files.close(); throw error }
        try await files.close()
    }

    func testCancellationDuringObservedRecognitionWindowReturnsOnceWithoutReplay() async throws {
        // The published phase brackets safePoint/perform and persists until the
        // next phase. Observation proves a recognition window, not cancellation
        // inside Vision's synchronous perform. Parent runs a cold worker so the
        // window can be observed; a missed window cannot prove this case.
        let fixture = try await T019Fixtures.make()
        let files = try await T019Files.create(fixture.bytes)
        let client = DocumentWorkerClient()
        defer { client.close() }
        do {
            client.armFoundationForQualification(.ocrSearchableEN)
            let task = Task { try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage]) }
            let id = files.request.transport.operation.operationID
            let until = ContinuousClock.now.advanced(by: .seconds(95))
            var observedRecognitionWindow = false
            repeat {
                do {
                    if let observation = try await client.controlFoundationForQualification(id, action: "observe"),
                       observation.phase == .running, observation.ocrProgress?.phase == .recognizing {
                        observedRecognitionWindow = true; break
                    }
                } catch let error as OperationError where error.code == .resourceLimit {}
                if client.lastFoundationObservationForQualification != nil { break }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < until
            guard observedRecognitionWindow else {
                task.cancel()
                _ = try? await task.value
                throw OperationError(code: .verificationFailed)
            }
            let cancelStarted = ContinuousClock.now
            task.cancel()
            do { _ = try await task.value; XCTFail("Cancellation in the recognition window returned success") }
            catch let error as OperationError { XCTAssertEqual(error.code, .cancelled) }
            // Cancellation retires this operation immediately in the host; real
            // drain or the <=12s cancellation watchdog is still required before
            // the explicitly requested recovery below may admit anything new.
            try await Self.recoverExplicitly(client)
            let cancellationElapsed = cancelStarted.duration(to: ContinuousClock.now)
            XCTAssertLessThanOrEqual(cancellationElapsed, .seconds(16), "12s cancellation termination plus bounded recovery/transport margin")
            attach(Data("operation=\(id) observed=recognition-window actualVisionInFlight=unproven cancellationToObservedDrain=\(cancellationElapsed)".utf8), name: "T019-real-recognition-cancellation-timing.txt")
            XCTAssertTrue(client.foundationDrained)
            XCTAssertEqual(try client.qualificationSnapshot().terminalResumptions, 1)
            XCTAssertEqual(try client.qualificationSnapshot().submittedJobs, 1)
            do {
                _ = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
                XCTFail("Cancelled operation was replayed")
            } catch let error as OperationError { XCTAssertEqual(error.code, .recoveryRequired) }
            let stage = try await files.read(files.stage), original = try await files.read(files.source)
            XCTAssertTrue(stage.isEmpty); XCTAssertEqual(original, fixture.bytes)
        } catch { client.close(); try? await files.close(); throw error }
        try await files.close()
    }

    func testCancellationAfterActualOCRStageWriteRollsBackAndReportsIncomplete() async throws {
        let fixture = try await T019Fixtures.make()
        let files = try await T019Files.create(fixture.bytes)
        let client = DocumentWorkerClient()
        defer { client.close() }
        do {
            client.armFoundationForQualification(.ocrAfterWrite)
            let task = Task { try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage]) }
            let id = files.request.transport.operation.operationID
            let held = try await waitForPhase(client, id, .writeHeld)
            XCTAssertTrue(held.wrote); XCTAssertFalse(held.cleanupComplete)
            XCTAssertEqual(held.ocrProgress?.phase, .candidateReady, "Recognition completion is not completed staging")
            let partial = try await files.read(files.stage)
            XCTAssertFalse(partial.isEmpty, "Cancellation must follow an actual native candidate write")
            attach(partial, name: "T019-cancelled-owned-stage-before-rollback.pdf")
            _ = try await client.controlFoundationForQualification(id, action: "cancel")
            let reply = try await task.value
            XCTAssertEqual(reply.error?.code, .cancelled); XCTAssertNil(reply.stage)
            XCTAssertNotNil(reply.cleanup); XCTAssertTrue(client.foundationDrained)
            let final = try XCTUnwrap(client.lastFoundationObservationForQualification)
            XCTAssertEqual(final.rollbackAttempts, 1); XCTAssertEqual(final.closedHandles, 2)
            XCTAssertEqual(final.ocrProgress?.phase, .cancelled)
            let report = try JSONDecoder().decode(T019Report.self, from: XCTUnwrap(final.ocrEvidence))
            XCTAssertEqual(report.status, "INCOMPLETE")
            let stage = try await files.read(files.stage), original = try await files.read(files.source)
            XCTAssertTrue(stage.isEmpty); XCTAssertEqual(original, fixture.bytes)
        } catch { client.close(); try? await files.close(); throw error }
        try await files.close()
    }

    func testOfflineFirstRunHasNoNetworkUseOrModelDownloadWithAttributedReceipt() async throws {
        // Owner explicitly retired offline availability / cache / model-download
        // guarantees. This is not a passed capture or a document-privacy waiver;
        // FR-042/SC-007 no document uploads remains active and Q11/T091-owned.
        throw XCTSkip("Owner retired offline-first/no-model-download capability requirement; document-local/no-upload policy remains required")
    }

    private nonisolated struct Result: Sendable {
        let reply: FoundationStageReply
        let output: Data
        let report: T019Report
        let pid: Int32
    }
    private func run(_ bytes: Data, mode: String, inspect: Bool = false, selected: [Int]? = nil) async throws -> Result {
        let files = try await T019Files.create(bytes, inspect: inspect, selected: selected)
        let client = DocumentWorkerClient()
        let evidenceID = files.request.transport.operation.operationID.uuidString
        let started = ContinuousClock.now
        do {
            // String decoding compiles against the unchanged canonical enum.
            // Missing mode is a real runtime assertion, never a fake success.
            let control = try XCTUnwrap(FoundationQualificationMode(rawValue: mode), "T019 seam absent (expected initial RED)")
            client.armFoundationForQualification(control)
            let reply = try await client.execute(files.request, credential: nil,
                sources: [files.source], stages: inspect ? [] : [files.stage])
            let observation = try XCTUnwrap(client.lastFoundationObservationForQualification)
            XCTAssertTrue(observation.cleanupComplete); XCTAssertTrue(client.foundationDrained)
            XCTAssertEqual(observation.closePasses, 1)
            XCTAssertEqual(observation.closedHandles, inspect ? 1 : 2)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(observation)) as? [String: Any])
            let encoded = try XCTUnwrap(json["ocrEvidence"] as? String, "Missing OCR evidence cannot certify success")
            let reportBytes = try XCTUnwrap(Data(base64Encoded: encoded))
            let report = try JSONDecoder().decode(T019Report.self, from: reportBytes)
            if !inspect {
                XCTAssertEqual(report.status, reply.error == nil ? "COMPLETE" : "INCOMPLETE")
                if reply.error == nil {
                    XCTAssertEqual(observation.ocrProgress?.phase, .finished)
                    XCTAssertEqual(observation.ocrProgress?.processedPages, observation.ocrProgress?.totalPages)
                }
            }
            let output = try await files.read(files.stage), original = try await files.read(files.source)
            attach(reportBytes, name: "T019-\(mode)-\(evidenceID).json")
            attach(Data("operation=\(evidenceID) mode=\(mode) workerPID=\(observation.processID) elapsed=\(started.duration(to: ContinuousClock.now)) workerBudgetSeconds=\(control.operationKind(phase: files.request.phase).workerSeconds)".utf8),
                name: "T019-timing-\(evidenceID).txt")
            attach(bytes, name: "T019-source-\(evidenceID).pdf")
            if !output.isEmpty { attach(output, name: "T019-stage-\(evidenceID).pdf") }
            XCTAssertEqual(original, bytes)
            if let stage = reply.stage {
                XCTAssertEqual(stage.contentHash, T019Fixtures.hash(output)); XCTAssertEqual(stage.byteCount, Int64(output.count))
            }
            client.close(); try await files.close()
            return Result(reply: reply, output: output, report: report, pid: observation.processID)
        } catch {
            attach(bytes, name: "T019-failed-source-\(evidenceID).pdf")
            if let partial = try? await files.read(files.stage) {
                attach(partial, name: "T019-failed-private-stage-\(evidenceID).pdf")
            }
            client.close(); try? await files.close(); throw error
        }
    }
    private func attach(_ data: Data, name: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: name.hasSuffix(".pdf") ? "com.adobe.pdf" : "public.data")
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}

private nonisolated struct T019Report: Codable, Sendable {
    struct Runtime: Codable, Sendable { let revision: Int; let accurate: [String]; let fast: [String]; let unavailable: Bool }
    struct Page: Codable, Sendable { let index: Int; let status: String; let reasons: [String]; let lines: Int; let minimumConfidence: Float }
    let status: String, language: String
    let revision: Int
    let runtime: [Runtime]
    let pages: [Page]
    let certifiedLanguages: [String]
    let editedOldText: String?, editedNewText: String?, reason: String?
}
private nonisolated struct T019PrivacyReceipt: Codable, Sendable {
    let schemaVersion: Int
    let runID: UUID
    let hostPID: Int32, workerPID: Int32
    let sourceSHA256: String, outputSHA256: String
    let startedAt: Double, endedAt: Double
    let networkDeniedForAllAttributedProcesses: Bool, firstRunWithoutCachedOCRAssets: Bool, includesVisionAndAssetServices: Bool
    let networkAttempts: Int, modelDownloads: Int
    let captureArtifactSHA256: String, captureArtifactPath: String
}

private nonisolated enum T019Fixtures {
    enum Geometry: String, CaseIterable, Sendable { case upright, rotate90, rotate180, rotate270, crop, skewPositive, skewNegative }
    struct Fixture: Sendable { let bytes: Data; let phrases: [String]; let geometry: Geometry }
    static let fractionalCrop = CGRect(x: 40.125, y: 80.125, width: 520.125, height: 660.125)
    static var fractionalOutsideStrips: [CGRect] {
        [CGRect(x: fractionalCrop.maxX, y: fractionalCrop.minY, width: 0.375, height: fractionalCrop.height + 0.375),
         CGRect(x: fractionalCrop.minX, y: fractionalCrop.maxY, width: fractionalCrop.width, height: 0.375)]
    }
    static var fractionalInsideStrips: [CGRect] {
        [CGRect(x: fractionalCrop.maxX - 0.5, y: fractionalCrop.minY, width: 0.375, height: fractionalCrop.height),
         CGRect(x: fractionalCrop.minX, y: fractionalCrop.maxY - 0.5, width: fractionalCrop.width, height: 0.375)]
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func make(language: String = "EN", geometry: Geometry = .upright, partial: Bool = false, extraScan: Bool = false, partialExistingLayer: Bool = false, coloredPaper: Bool = false, outsideCropInk: Bool = false, fractionalCropBox: Bool = false, fractionalInsideStrips: Bool = false) async throws -> Fixture {
        try await Task.detached {
            try autoreleasepool {
                let stems = ["EN": "Amber marker", "FR": "Café numéro", "DE": "Grüner Garten", "ES": "Número rápido"]
                let phrases = (0..<20).map { String(format: "%@ %02d", stems[language]!, $0) }
                let data = NSMutableData()
                var media = CGRect(x: 0, y: 0, width: 612, height: 792)
                let consumer = try XCTUnwrap(CGDataConsumer(data: data as CFMutableData))
                let pdf = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &media, nil))
                let scans = extraScan || partial ? 2 : 1
                for pageIndex in 0..<scans {
                    pdf.beginPDFPage(nil)
                    let bitmap = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584,
                        bitsPerComponent: 8, bytesPerRow: 4896, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                    bitmap.setFillColor(coloredPaper ? CGColor(red: 0.95, green: 0.8, blue: 0.9, alpha: 1) : CGColor(gray: 1, alpha: 1))
                    bitmap.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
                    bitmap.scaleBy(x: 2, y: 2)
                    bitmap.saveGState()
                    if geometry == .skewPositive || geometry == .skewNegative {
                        bitmap.translateBy(x: 306, y: 396); bitmap.rotate(by: (geometry == .skewPositive ? 2 : -2) * .pi / 180)
                        bitmap.translateBy(x: -306, y: -396)
                    }
                    for (index, phrase) in phrases.enumerated() { draw(phrase, at: CGPoint(x: 100, y: CGFloat(700 - index * 24)), in: bitmap) }
                    bitmap.restoreGState()
                    if outsideCropInk && pageIndex == 0 {
                        // Real image-only text and a solid marker below the
                        // eventual CropBox, but within the retained MediaBox.
                        draw("Outside crop retained 271828", at: CGPoint(x: 100, y: 36), in: bitmap)
                        bitmap.setFillColor(CGColor(gray: 0, alpha: 1))
                        bitmap.fill(CGRect(x: 74, y: 32, width: 14, height: 20))
                    }
                    if partial && pageIndex == 0 {
                        // Replace lower phrases with deterministic unreadable ink.
                        bitmap.setFillColor(CGColor(gray: 1, alpha: 1)); bitmap.fill(CGRect(x: 70, y: 210, width: 430, height: 260))
                        bitmap.setFillColor(CGColor(gray: 0, alpha: 1))
                        for y in stride(from: 230, to: 460, by: 7) {
                            for x in stride(from: 95, to: 490, by: 11) {
                                bitmap.fill(CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(3 + (x + y) % 5), height: 3))
                            }
                        }
                    }
                    pdf.draw(try XCTUnwrap(bitmap.makeImage()), in: media)
                    if fractionalCropBox && pageIndex == 0 {
                        // Separate one-pixel images preserve sub-point strip
                        // edges in PDF space; baking these into the 2x scan would
                        // round them away or contaminate the inside of the crop.
                        let strip = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1,
                            bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                        strip.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
                        strip.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
                        let image = try XCTUnwrap(strip.makeImage())
                        let strips = fractionalInsideStrips ? Self.fractionalInsideStrips : fractionalOutsideStrips
                        for rect in strips {
                            pdf.draw(image, in: rect)
                        }
                    }
                    if partialExistingLayer && pageIndex == 0 {
                        draw("Only this fragment is already searchable", at: CGPoint(x: 100, y: 760), in: pdf)
                    }
                    pdf.endPDFPage()
                }
                if !partial {
                    pdf.beginPDFPage(nil); draw("Already digital 314159", at: CGPoint(x: 100, y: 700), in: pdf); pdf.endPDFPage()
                }
                pdf.closePDF()
                let document = try XCTUnwrap(PDFDocument(data: data as Data))
                let page = try XCTUnwrap(document.page(at: 0))
                switch geometry {
                case .rotate90: page.rotation = 90
                case .rotate180: page.rotation = 180
                case .rotate270: page.rotation = 270
                case .crop: page.setBounds(CGRect(x: 40, y: 80, width: 520, height: 660), for: .cropBox)
                default: break
                }
                if outsideCropInk { page.setBounds(CGRect(x: 40, y: 80, width: 520, height: 660), for: .cropBox) }
                if fractionalCropBox { page.setBounds(fractionalCrop, for: .cropBox) }
                // Remove incidental metadata to make any lost user metadata a
                // separate explicit unsupported fixture, rather than a normalization.
                document.documentAttributes = [:]
                return Fixture(bytes: try XCTUnwrap(document.dataRepresentation()), phrases: phrases, geometry: geometry)
            }
        }.value
    }
    static func imageOnlyCarrier(_ carrier: String, inheritedResources: Bool) -> Data {
        // Carriers are deliberately uninvoked. Their extraction is empty, yet
        // copying the source must not silently retain or discard native text
        // resources under an alleged image-only reconstruction.
        var form = "", extra = ""
        switch carrier {
        case "None": break
        case "Font": extra = " /Font << /F1 6 0 R >>"
        case "Form": form = " /Fm1 7 0 R"
        case "ExtGStateFont": extra = " /ExtGState << /G1 << /Font [6 0 R 12] >> >>"
        case "ExtGStateSMask": extra = " /ExtGState << /G1 << /SMask << /S /Luminosity /G 7 0 R >> >> >>"
        default: preconditionFailure("Unknown synthetic carrier")
        }
        let resources = " /Resources << /XObject << /Im1 5 0 R\(form) >>\(extra) >>"
        let content = "q 200 0 0 200 0 0 cm /Im1 Do Q\n"
        let hidden = "BT /F1 12 Tf (Hidden native carrier) Tj ET\n"
        let objects = ["<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1\(inheritedResources ? resources : "") >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200]\(inheritedResources ? "" : resources) /Contents 4 0 R >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream",
            "<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /BitsPerComponent 8 /ColorSpace /DeviceGray /Length 1 >>\nstream\nx\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Type /XObject /Subtype /Form /FormType 1 /BBox [0 0 200 200] /Resources << /Font << /F1 6 0 R >> >> /Length \(hidden.utf8.count) >>\nstream\n\(hidden)endstream",
            // Match the accepted PDFKit fixtures' explicit empty information
            // dictionary. The captured control lacked /Info and was refused by
            // the foundation stage before OCR admission. Absent and empty are
            // correctly unequal in the unchanged strict inventory; author the
            // explicit dictionary in the fixture rather than normalizing it.
            "<< >>"]
        var bytes = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R /Info 8 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    static func unsupported(_ feature: String) -> Data {
        let extraCatalog: String
        switch feature {
        case "PageLabels": extraCatalog = " /PageLabels << /Nums [0 << /S /D >>] >>"
        case "Names": extraCatalog = " /Names << /EmbeddedFiles << /Names [] >> >>"
        case "OCProperties": extraCatalog = " /OCProperties << /OCGs [] /D << /Order [] >> >>"
        default: extraCatalog = ""
        }
        let extraPage = feature == "ArtBox" ? " /ArtBox [10 10 180 180]" : ""
        let objects = ["<< /Type /Catalog /Pages 2 0 R\(extraCatalog) >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << >> /Contents 4 0 R\(extraPage) >>",
            "<< /Length 0 >>\nstream\n\nendstream"]
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 5\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size 5 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    static func phraseBounds(_ phrase: String, index: Int) -> CGRect {
        let attributes = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 16, nil)] as CFDictionary
        let attributed = CFAttributedStringCreate(nil, phrase as CFString, attributes)!
        let line = CTLineCreateWithAttributedString(attributed)
        return CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds]).offsetBy(dx: 100, dy: CGFloat(700 - index * 24))
    }
    static func draw(_ text: String, at point: CGPoint, in context: CGContext) {
        let attributes = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 16, nil),
            kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
        let string = CFAttributedStringCreate(nil, text as CFString, attributes)!
        context.textMatrix = .identity; context.textPosition = point
        CTLineDraw(CTLineCreateWithAttributedString(string), context)
    }
}

private nonisolated enum T019Oracle {
    static func text(_ data: Data, page index: Int) throws -> String {
        let doc = try XCTUnwrap(PDFDocument(data: data))
        return try XCTUnwrap(doc.page(at: index)).string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
    static func pixels(_ data: Data, page index: Int) throws -> Data {
        let document = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: data as CFData))))
        let page = try XCTUnwrap(document.page(at: index + 1))
        var output = Data(count: 1224 * 1584 * 4)
        try output.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: 1224, height: 1584,
                bitsPerComponent: 8, bytesPerRow: 4896, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
            context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 1224, height: 1584), rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
        }
        return output
    }
    static func unchangedPage(_ source: Data, _ output: Data, index: Int) throws {
        let a = try XCTUnwrap(PDFDocument(data: source)), b = try XCTUnwrap(PDFDocument(data: output))
        let x = try XCTUnwrap(a.page(at: index)), y = try XCTUnwrap(b.page(at: index))
        XCTAssertEqual(x.rotation, y.rotation)
        XCTAssertEqual(x.bounds(for: .mediaBox), y.bounds(for: .mediaBox)); XCTAssertEqual(x.bounds(for: .cropBox), y.bounds(for: .cropBox))
        XCTAssertEqual(try text(source, page: index), try text(output, page: index))
        XCTAssertEqual(try pixels(source, page: index), try pixels(output, page: index))
    }
    static func expandedCrop(_ data: Data) throws -> Data {
        let document = try XCTUnwrap(PDFDocument(data: data))
        let page = try XCTUnwrap(document.page(at: 0))
        page.setBounds(page.bounds(for: .mediaBox), for: .cropBox)
        let bytes = try XCTUnwrap(document.dataRepresentation())
        let reopened = try XCTUnwrap(PDFDocument(data: bytes)?.page(at: 0))
        XCTAssertEqual(reopened.bounds(for: .cropBox), reopened.bounds(for: .mediaBox), "Actually persist the expanded output crop before rendering")
        return bytes
    }
    static func outsideCropPreserved(_ source: Data, output: Data) throws -> (source: Data, output: Data, evidence: Data) {
        let original = try XCTUnwrap(PDFDocument(data: source)?.page(at: 0))
        let crop = original.bounds(for: .cropBox)
        XCTAssertNotEqual(crop, original.bounds(for: .mediaBox))
        let a = try expandedCrop(source), b = try expandedCrop(output)
        let before = try pixels(a, page: 0), after = try pixels(b, page: 0)
        let document = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: a as CFData))))
        let page = try XCTUnwrap(document.page(at: 1))
        let mask = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8,
            bytesPerRow: 1224, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        mask.setFillColor(CGColor(gray: 1, alpha: 1)); mask.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
        mask.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 1224, height: 1584), rotate: 0, preserveAspectRatio: true))
        mask.setFillColor(CGColor(gray: 0, alpha: 1)); mask.fill(crop)
        let outside = try XCTUnwrap(mask.data).assumingMemoryBound(to: UInt8.self)
        var outsideInk = 0, changedPixels = 0
        for row in 0..<1584 {
            for x in 0..<1224 where outside[row * mask.bytesPerRow + x] == 255 {
                let offset = (row * 1224 + x) * 4
                if min(before[offset], min(before[offset + 1], before[offset + 2])) < 160 { outsideInk += 1 }
                if before[offset..<(offset + 4)] != after[offset..<(offset + 4)] { changedPixels += 1 }
            }
        }
        XCTAssertGreaterThan(outsideInk, 200, "Require meaningful outside-crop ink in the actual expanded source render")
        XCTAssertEqual(changedPixels, 0, "Expanding the saved crop must reveal the original outside region exactly")
        return (a, b, Data("expandedMedia=\(original.bounds(for: .mediaBox)) originalCrop=\(crop) rotation=\(original.rotation) outsideInkPixels=\(outsideInk) changedOutsidePixels=\(changedPixels)".utf8))
    }
    static func renderedInkAlignment(_ fixture: T019Fixtures.Fixture, output: Data) throws -> Data {
        let before = try pixels(fixture.bytes, page: 0), after = try pixels(output, page: 0)
        let document = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: fixture.bytes as CFData))))
        let page = try XCTUnwrap(document.page(at: 1))
        let saved = try XCTUnwrap(PDFDocument(data: output)), savedPage = try XCTUnwrap(saved.page(at: 0))
        let support = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8,
            bytesPerRow: 1224, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        support.setFillColor(CGColor(gray: 0, alpha: 1)); support.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
        support.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 1224, height: 1584), rotate: 0, preserveAspectRatio: true))
        if fixture.geometry == .skewPositive || fixture.geometry == .skewNegative {
            support.translateBy(x: 306, y: 396)
            support.rotate(by: (fixture.geometry == .skewPositive ? 2 : -2) * .pi / 180)
            support.translateBy(x: -306, y: -396)
        }
        support.setFillColor(CGColor(gray: 1, alpha: 1))
        var evidence = "Masked rendered dark-ink bounds in the same 1224x1584 bitmap grid; full render checked separately for dark ink outside all line supports. PDFKit selection in PDF points. Existing geometry assertions remain unchanged.\n"
        for (index, phrase) in fixture.phrases.enumerated() {
            let mask = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8,
                bytesPerRow: 1224, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            mask.setFillColor(CGColor(gray: 0, alpha: 1)); mask.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
            mask.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 1224, height: 1584), rotate: 0, preserveAspectRatio: true))
            if fixture.geometry == .skewPositive || fixture.geometry == .skewNegative {
                mask.translateBy(x: 306, y: 396)
                mask.rotate(by: (fixture.geometry == .skewPositive ? 2 : -2) * .pi / 180)
                mask.translateBy(x: -306, y: -396)
            }
            mask.setFillColor(CGColor(gray: 1, alpha: 1))
            mask.fill(T019Fixtures.phraseBounds(phrase, index: index).insetBy(dx: -8, dy: -3))
            support.fill(T019Fixtures.phraseBounds(phrase, index: index).insetBy(dx: -8, dy: -3))
            let sourceInk = try inkBounds(before, mask: mask), outputInk = try inkBounds(after, mask: mask)
            XCTAssertLessThanOrEqual(abs(sourceInk.midX - outputInk.midX), 8, "Rendered ink horizontal placement, line \(index)")
            XCTAssertLessThanOrEqual(abs(sourceInk.midY - outputInk.midY), 8, "Rendered ink vertical placement, line \(index)")
            XCTAssertLessThanOrEqual(abs(sourceInk.width - outputInk.width), 8, "Rendered ink width, line \(index)")
            XCTAssertLessThanOrEqual(abs(sourceInk.height - outputInk.height), 8, "Rendered ink height, line \(index)")
            let selection = saved.findString(phrase, withOptions: []).first?.bounds(for: savedPage)
            evidence += "line=\(index) sourceInkPixels=\(sourceInk) outputInkPixels=\(outputInk) selectionPDF=\(String(describing: selection)) expectedFixtureInkPDF=\(T019Fixtures.phraseBounds(phrase, index: index))\n"
        }
        let covered = try XCTUnwrap(support.data).assumingMemoryBound(to: UInt8.self)
        var sourceOutside = 0, outputOutside = 0
        for row in 0..<1584 {
            for x in 0..<1224 where covered[row * support.bytesPerRow + x] == 0 {
                let offset = (row * 1224 + x) * 4
                if min(before[offset], min(before[offset + 1], before[offset + 2])) < 160 { sourceOutside += 1 }
                if min(after[offset], min(after[offset + 1], after[offset + 2])) < 160 { outputOutside += 1 }
            }
        }
        XCTAssertEqual(sourceOutside, 0, "The fixture's actual ink must fit its declared support")
        XCTAssertEqual(outputOutside, 0, "Do not hide oversized/displaced reconstruction ink outside the measurement masks")
        evidence += "sourceDarkPixelsOutsideSupport=\(sourceOutside) outputDarkPixelsOutsideSupport=\(outputOutside)\n"
        return Data(evidence.utf8)
    }
    private static func inkBounds(_ pixels: Data, mask: CGContext) throws -> CGRect {
        let covered = try XCTUnwrap(mask.data).assumingMemoryBound(to: UInt8.self)
        var minX = 1224, minY = 1584, maxX = -1, maxY = -1
        for row in 0..<1584 {
            for x in 0..<1224 where covered[row * mask.bytesPerRow + x] == 255 {
                let offset = (row * 1224 + x) * 4
                if min(pixels[offset], min(pixels[offset + 1], pixels[offset + 2])) < 160 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, row); maxY = max(maxY, row)
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { throw OperationError(code: .verificationFailed) }
        return CGRect(x: CGFloat(minX), y: CGFloat(minY), width: CGFloat(maxX - minX + 1), height: CGFloat(maxY - minY + 1))
    }
    static func searchable(_ fixture: T019Fixtures.Fixture, output: Data) throws {
        let source = try XCTUnwrap(PDFDocument(data: fixture.bytes)), saved = try XCTUnwrap(PDFDocument(data: output))
        XCTAssertEqual(source.pageCount, saved.pageCount)
        XCTAssertTrue(try text(fixture.bytes, page: 0).isEmpty, "Source scan must have no text objects")
        XCTAssertEqual(try pixels(fixture.bytes, page: 0), try pixels(output, page: 0), "Invisible layer must not alter scan rendering")
        XCTAssertGreaterThan(try textModes(output).invisible, 0, "Searchability must come from real invisible PDF text")
        try geometryAndTextAlignment(fixture, output: output)
        try unchangedPage(fixture.bytes, output, index: source.pageCount - 1)
    }
    static func geometryAndTextAlignment(_ fixture: T019Fixtures.Fixture, output: Data) throws {
        let source = try XCTUnwrap(PDFDocument(data: fixture.bytes)), saved = try XCTUnwrap(PDFDocument(data: output))
        XCTAssertEqual(source.pageCount, saved.pageCount)
        let page = try XCTUnwrap(saved.page(at: 0)), original = try XCTUnwrap(source.page(at: 0))
        XCTAssertEqual(page.rotation, original.rotation); XCTAssertEqual(page.bounds(for: .cropBox), original.bounds(for: .cropBox))
        XCTAssertEqual(page.bounds(for: .mediaBox), original.bounds(for: .mediaBox))
        let extraction = try text(output, page: 0)
        var previousEnd = extraction.startIndex
        for (index, phrase) in fixture.phrases.enumerated() {
            if let range = extraction.range(of: phrase) {
                XCTAssertLessThanOrEqual(previousEnd, range.lowerBound, "Recognized rows must retain exact reading order")
                previousEnd = range.upperBound
            }
            let selections = saved.findString(phrase, withOptions: [])
            if selections.isEmpty { continue } // The separate >=95% recall gate counts misses.
            XCTAssertEqual(selections.count, 1, "Duplicate stale OCR layer")
            let bounds = selections[0].bounds(for: page)
            var expected = T019Fixtures.phraseBounds(phrase, index: index)
            if fixture.geometry == .skewPositive || fixture.geometry == .skewNegative {
                let angle: CGFloat = (fixture.geometry == .skewPositive ? 2 : -2) * .pi / 180
                expected = expected.applying(CGAffineTransform(translationX: -306, y: -396)
                    .concatenating(CGAffineTransform(rotationAngle: angle)).concatenating(CGAffineTransform(translationX: 306, y: 396)))
            }
            XCTAssertTrue(bounds.intersects(expected), "Text/image alignment failed for line \(index)")
            XCTAssertLessThanOrEqual(abs(bounds.midX - expected.midX), 8, "Horizontal position must track the in-test glyph layout")
            XCTAssertLessThanOrEqual(abs(bounds.width - expected.width), max(8, expected.width * 0.10), "Horizontal scale must track the actual phrase width")
            XCTAssertLessThanOrEqual(abs(bounds.midY - expected.midY), 8, "PDF-space baseline must track crop/rotation/skew")
            XCTAssertLessThanOrEqual(abs(bounds.height - expected.height), max(8, expected.height * 0.40))
        }
    }
    static func visibleTextObjects(_ data: Data) throws {
        let state = try textModes(data)
        XCTAssertGreaterThan(state.shows, 0, "Real PDF text-showing operators required")
        XCTAssertEqual(state.invisible, 0, "Visible mode must not contain an invisible-only substitute")
        XCTAssertTrue(try XCTUnwrap(PDFDocument(data: data)).page(at: 0)?.annotations.isEmpty == true)
    }
    static func textModes(_ data: Data) throws -> T019Operators {
        let document = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: data as CFData))))
        let page = try XCTUnwrap(document.page(at: 1))
        let state = T019Operators()
        let table = CGPDFOperatorTableCreate()!
        CGPDFOperatorTableSetCallback(table, "Tr") { scanner, info in
            guard let info else { return }; let value = Unmanaged<T019Operators>.fromOpaque(info).takeUnretainedValue()
            var mode: CGPDFInteger = 0
            if CGPDFScannerPopInteger(scanner, &mode) { value.mode = Int(mode) }
        }
        let show: CGPDFOperatorCallback = { _, info in
            guard let info else { return }; let value = Unmanaged<T019Operators>.fromOpaque(info).takeUnretainedValue()
            value.shows += 1; if value.mode == 3 || value.mode == 7 { value.invisible += 1 }
        }
        CGPDFOperatorTableSetCallback(table, "Tj", show); CGPDFOperatorTableSetCallback(table, "TJ", show)
        defer { CGPDFOperatorTableRelease(table) }
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(state).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        XCTAssertTrue(CGPDFScannerScan(scanner))
        return state
    }
    static func edited(_ fixture: T019Fixtures.Fixture, reconstructed: Data, output: Data) throws {
        try visibleTextObjects(output)
        let originalDocument = try XCTUnwrap(PDFDocument(data: fixture.bytes)), savedDocument = try XCTUnwrap(PDFDocument(data: output))
        XCTAssertEqual(originalDocument.pageCount, savedDocument.pageCount)
        let originalPage = try XCTUnwrap(originalDocument.page(at: 0)), savedPage = try XCTUnwrap(savedDocument.page(at: 0))
        XCTAssertEqual(originalPage.rotation, savedPage.rotation)
        XCTAssertEqual(originalPage.bounds(for: .mediaBox), savedPage.bounds(for: .mediaBox))
        XCTAssertEqual(originalPage.bounds(for: .cropBox), savedPage.bounds(for: .cropBox))
        let text = try text(output, page: 0)
        let old = fixture.phrases[0], new = String(old.dropLast(2)) + "99"
        XCTAssertTrue(text.contains(new)); XCTAssertFalse(text.contains(old))
        for phrase in fixture.phrases.dropFirst() { XCTAssertTrue(text.contains(phrase), "Untouched reconstructed text lost") }
        XCTAssertNotEqual(try pixels(reconstructed, page: 0), try pixels(output, page: 0), "Visible glyphs must actually change")
        // Independently render saved bytes, then read those visible pixels.
        let doc = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: output as CFData))))
        let page = try XCTUnwrap(doc.page(at: 1))
        let beforePixels = try pixels(reconstructed, page: 0), afterPixels = try pixels(output, page: 0)
        let mask = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8,
            bytesPerRow: 1224, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        mask.setFillColor(CGColor(gray: 0, alpha: 1)); mask.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
        mask.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(x: 0, y: 0, width: 1224, height: 1584), rotate: 0, preserveAspectRatio: true))
        mask.setFillColor(CGColor(gray: 1, alpha: 1))
        var editBounds = T019Fixtures.phraseBounds(old, index: 0).insetBy(dx: -12, dy: -12)
        if fixture.geometry == .skewPositive || fixture.geometry == .skewNegative {
            let angle: CGFloat = (fixture.geometry == .skewPositive ? 2 : -2) * .pi / 180
            editBounds = editBounds.applying(CGAffineTransform(translationX: -306, y: -396)
                .concatenating(CGAffineTransform(rotationAngle: angle)).concatenating(CGAffineTransform(translationX: 306, y: 396)))
        }
        mask.fill(editBounds)
        let covered = try XCTUnwrap(mask.data).assumingMemoryBound(to: UInt8.self)
        var unrelatedChanges = 0
        for y in 0..<1584 {
            for x in 0..<1224 where covered[y * mask.bytesPerRow + x] == 0 {
                let offset = (y * 1224 + x) * 4
                if beforePixels[offset..<(offset + 4)] != afterPixels[offset..<(offset + 4)] { unrelatedChanges += 1 }
            }
        }
        XCTAssertEqual(unrelatedChanges, 0, "Editing one reconstructed line must preserve all other rendered regions")
        // The native drawing-transform probe returns scale 1 for a larger
        // destination, not scale 2. Render the independent visibility oracle
        // at an actual two samples/point rather than centering tiny text in
        // a large bitmap. Keep intrinsic page rotation and exact crop geometry.
        let crop = page.getBoxRect(.cropBox)
        let quarterTurn = abs(Int(page.rotationAngle) % 180) == 90
        let logical = CGRect(x: 0, y: 0, width: quarterTurn ? crop.height : crop.width,
            height: quarterTurn ? crop.width : crop.height)
        let pixelWidth = Int(ceil(logical.width * 2)), pixelHeight = Int(ceil(logical.height * 2))
        let bitmap = try XCTUnwrap(CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1)); bitmap.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        bitmap.scaleBy(x: 2, y: 2)
        bitmap.concatenate(page.getDrawingTransform(.cropBox, rect: logical, rotate: 0, preserveAspectRatio: true))
        bitmap.drawPDFPage(page)
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequest.currentRevision
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = false
        request.recognitionLanguages = old.hasPrefix("Café") ? ["fr-FR"] : old.hasPrefix("Grüner") ? ["de-DE"] : old.hasPrefix("Número") ? ["es-ES"] : ["en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: try XCTUnwrap(bitmap.makeImage()), options: [:]).perform([request])
        let visible = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        XCTAssertTrue(visible.contains(new), "New extracted text must also be visible: \(fixture.geometry.rawValue)/\(old)")
        XCTAssertFalse(visible.contains(old), "Old scan ink must have been removed")
        try unchangedPage(fixture.bytes, output, index: 1)
    }
}
private nonisolated final class T019Operators { var mode = 0; var shows = 0; var invisible = 0 }

private nonisolated struct T019Files: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle
    let request: FoundationStageRequest
    static func create(_ bytes: Data, inspect: Bool = false, selected: [Int]? = nil) async throws -> Self {
        try await Task.detached {
            let count = try XCTUnwrap(PDFDocument(data: bytes)).pageCount
            let root = try physicalTestTemporaryDirectory().appendingPathComponent("T019-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var input: Int32 = -1, output: Int32 = -1
            do {
                let path = root.appendingPathComponent("selected.pdf")
                try bytes.write(to: path, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
                input = Darwin.open(path.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                output = Darwin.open(root.appendingPathComponent("private.pdf").path, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard input >= 0, output >= 0 else { throw OperationError(code: .verificationFailed) }
                func identity(_ fd: Int32) throws -> Data {
                    var s = stat(); guard fstat(fd, &s) == 0 else { throw OperationError(code: .verificationFailed) }
                    return Data([UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)].flatMap { value in
                        (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
                    })
                }
                let pages = (0..<count).map { _ in PageID(rawValue: UUID()) }
                let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
                let indices = selected ?? Array(0..<count)
                let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                    command: .foundationRoundTrip(regenerating: OrderedPageRange(pageIDs: indices.map { pages[$0] })), idempotencyKey: UUID())
                let hash = T019Fixtures.hash(bytes)
                let descriptor = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                    revision: RevisionBinding(revisionID: revision, contentHash: hash),
                    identity: SourceIdentity(resourceIdentifier: try identity(input), contentHash: hash), byteCount: Int64(bytes.count))
                let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [descriptor],
                    stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: try identity(output), byteLimit: WorkerTransportCodec.maximumStageBytes))
                return Self(root: root, source: FileHandle(fileDescriptor: input, closeOnDealloc: false),
                    stage: FileHandle(fileDescriptor: output, closeOnDealloc: false),
                    request: FoundationStageRequest(transport: transport, manifest: PageManifest(pageIDs: pages), phase: inspect ? .inspect : .roundTrip))
            } catch {
                if input >= 0 { Darwin.close(input) }; if output >= 0 { Darwin.close(output) }
                try? FileManager.default.removeItem(at: root); throw error
            }
        }.value
    }
    func read(_ handle: FileHandle) async throws -> Data {
        try await Task.detached {
            var stamp = stat(); guard fstat(handle.fileDescriptor, &stamp) == 0,
                stamp.st_size >= 0, stamp.st_size <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .verificationFailed) }
            var data = Data(count: Int(stamp.st_size))
            let count = data.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress, $0.count, 0) }
            guard count == data.count else { throw OperationError(code: .verificationFailed) }
            return data
        }.value
    }
    func close() async throws {
        try await Task.detached {
            try source.close(); try stage.close(); try FileManager.default.removeItem(at: root)
        }.value
    }
}
#endif
