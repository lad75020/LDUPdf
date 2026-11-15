import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Authored before the T036 producer. Parent must integrate and execute on the
/// signed worker; neither successful compilation nor a refusal passes positives.
@MainActor final class PresentationServiceTests: XCTestCase {
    private var retainedFixtureRoots = Set<URL>()
    func testBackgroundAddEditRemoveSavedReopen() async throws { try await lifecycle(.background) }
    func testWatermarkAddEditRemoveSavedReopen() async throws { try await lifecycle(.watermark) }
    func testHeaderAddEditRemoveSavedReopen() async throws { try await lifecycle(.header) }
    func testFooterAddEditRemoveSavedReopen() async throws { try await lifecycle(.footer) }
    func testPageNumberAddEditRemoveSavedReopen() async throws { try await lifecycle(.pageNumber) }
    func testBatesAddEditRemoveSavedReopen() async throws { try await lifecycle(.bates) }

    func testAllPresentationLifecyclesPreserveOriginalAbsentAndExistingTrailerIDs() async throws {
        for id in [nil, "[<0011223344556677> <8899AABBCCDDEEFF>]"] as [String?] {
            for kind in PresentationKindValue.allCases {
                let f = try fixture(), initial = T036Fixtures.pdf(trailerID: id)
                let first = spec(kind, [f.pages[2], f.pages[0]], value: "FIRST {page}")
                let second = spec(kind, first.pageIDs, id: first.elementID, value: "SECOND {page}", alternate: true)
                let added = try await run(initial, f, .setPresentation(spec: first))
                let edited = try await run(added, f, .setPresentation(spec: second), previous: element(first, f))
                let removed = try await run(edited, f, .removePresentation(elementID: first.elementID), previous: element(second, f))
                let originalID = try T035PDFSyntax(initial).trailer[Data("ID".utf8)]
                for bytes in [added, edited, removed] { XCTAssertEqual(try T035PDFSyntax(bytes).trailer[Data("ID".utf8)], originalID) }
                try T036Fixtures.assertSaved(edited, original: initial, kind: kind, text: "SECOND", pages: [2, 0], start: 17)
                XCTAssertEqual(try T036Fixtures.audit(removed).pixels, try T036Fixtures.audit(initial).pixels)
            }
        }
    }

    func testRawPresentationMetadataLossCannotBeHealedByConservation() async throws { try await rawLoss("presentationRawMetadataLoss") }
    func testRawPresentationUnselectedPaintLossCannotBeHealedByConservation() async throws { try await rawLoss("presentationRawPaintLoss") }
    func testRawPresentationUnselectedFontLossCannotBeHealedByConservation() async throws { try await rawLoss("presentationRawFontLoss") }
    func testRawPresentationUnselectedImageLossCannotBeHealedByConservation() async throws { try await rawLoss("presentationRawImageLoss") }

    private func rawLoss(_ mode: String) async throws {
        let f = try fixture(), initial = T036Fixtures.pdf(info: "<< /Title (RAW_CANARY) >>", richCanaries: true)
        let first = spec(.watermark, [f.pages[0], f.pages[2]], value: "FIRST")
        let added = try await run(initial, f, .setPresentation(spec: first))
        let second = spec(.watermark, first.pageIDs, id: first.elementID, value: "SECOND", alternate: true)
        let previous = try element(first, f)
        let edited = try await run(added, f, .setPresentation(spec: second), previous: previous)
        try T036Fixtures.assertSaved(edited, original: initial, kind: .watermark, text: "SECOND", pages: [0, 2], start: 17)
        let attachment = XCTAttachment(data: edited, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = "T036-conserved-edit-positive-" + T036Fixtures.hash(edited); attachment.lifetime = .keepAlways; add(attachment)
        try await refuses(added, f, .setPresentation(spec: second), previous: previous, expected: .fidelityRequiresReview,
            mode: XCTUnwrap(FoundationQualificationMode(rawValue: mode)))
    }

    func testFinalPresentationNativeFullSaveIDDriftIsRejected() async throws {
        for id in [nil, "[<0011223344556677> <8899AABBCCDDEEFF>]"] as [String?] {
            let f = try fixture(), initial = T036Fixtures.pdf(trailerID: id)
            let s = spec(.watermark, [f.pages[0]], value: "ID_BOUND")
            _ = try await run(initial, f, .setPresentation(spec: s))
            try await refuses(initial, f, .setPresentation(spec: s), expected: .fidelityRequiresReview,
                mode: XCTUnwrap(FoundationQualificationMode(rawValue: "presentationFinalTrailerLoss")))
        }
    }

    func testConservedSecondEditStillRejectsSelectedPayloadOpacityAndRetainedPaintLoss() async throws {
        let f = try fixture(), initial = T036Fixtures.pdf()
        let first = spec(.watermark, [f.pages[0], f.pages[2]], value: "FIRST")
        let added = try await run(initial, f, .setPresentation(spec: first))
        let second = spec(.watermark, first.pageIDs, id: first.elementID, value: "SECOND", alternate: true)
        let previous = try element(first, f)
        let saved = try await run(added, f, .setPresentation(spec: second), previous: previous)
        try T036Fixtures.assertSaved(saved, original: initial, kind: .watermark, text: "SECOND", pages: [0, 2], start: 17)
        for mode in [FoundationQualificationMode.presentationPayloadLoss, .presentationMissingTargetOpacity,
                     .presentationWrongTargetOpacity, .presentationSelectedRetainedLoss] {
            try await refuses(added, f, .setPresentation(spec: second), previous: previous, expected: .fidelityRequiresReview, mode: mode)
        }
    }

    private func lifecycle(_ kind: PresentationKindValue) async throws {
        let f = try fixture(), initial = T036Fixtures.pdf()
        let ordered = [f.pages[2], f.pages[0]] // numbering follows THIS order
        let first = spec(kind, ordered, value: "FIRST {page}")
        let added = try await run(initial, f, .setPresentation(spec: first))
        try T036Fixtures.assertSaved(added, original: initial, kind: kind, text: "FIRST", pages: [2, 0], start: 7)
        let second = spec(kind, ordered, id: first.elementID, value: "SECOND {page}", alternate: true)
        let previous = try element(first, f)
        let edited = try await run(added, f, .setPresentation(spec: second), previous: previous)
        try T036Fixtures.assertSaved(edited, original: initial, kind: kind, text: "SECOND", pages: [2, 0], start: 17)
        if kind != .background {
            let document = try XCTUnwrap(PDFDocument(data: edited))
            XCTAssertFalse(document.string?.contains("FIRST") == true)
        }
        let removed = try await run(edited, f, .removePresentation(elementID: first.elementID), previous: element(second, f))
        let original = try T036Fixtures.audit(initial), final = try T036Fixtures.audit(removed)
        XCTAssertEqual(final.text, original.text); XCTAssertEqual(final.pixels, original.pixels)
        XCTAssertEqual(final.boxes, original.boxes); XCTAssertTrue(final.tags.allSatisfy(\.isEmpty))
    }

    func testKeywordDelimiterTextUsesExactIndependentStringProofAndRejectsChangedValue() async throws {
        for keywords in [["alpha, beta; gamma"], ["a;b", " c, d"], ["é,漢;字"], []] {
            let f = try fixture(), initial = T036Fixtures.pdf()
            let fields = MetadataFieldsValue(title: nil, author: nil, subject: nil, keywords: keywords)
            let saved = try await run(initial, f, .setMetadata(fields: fields))
            XCTAssertEqual(try T036Fixtures.info(saved)["Keywords"], keywords.joined(separator: ", "))
            try await refuses(initial, f, .setMetadata(fields: fields), expected: .fidelityRequiresReview,
                mode: .presentationPayloadLoss)
        }
    }

    func testMetadataAbsentEmptyAndAllFourFieldsRoundTrip() async throws {
        let f = try fixture(), initial = T036Fixtures.pdf()
        let empty = MetadataFieldsValue(title: "", author: nil, subject: "", keywords: [])
        let first = try await run(initial, f, .setMetadata(fields: empty))
        let info = try T036Fixtures.info(first)
        XCTAssertEqual(info["Title"], ""); XCTAssertNil(info["Author"])
        XCTAssertEqual(info["Subject"], ""); XCTAssertEqual(info["Keywords"], "")
        let fields = MetadataFieldsValue(title: "Title", author: "Author", subject: "Subject", keywords: ["alpha", "beta"])
        let second = try await run(first, f, .setMetadata(fields: fields))
        let saved = try XCTUnwrap(PDFDocument(data: second))
        XCTAssertEqual(saved.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Title")
        XCTAssertEqual(saved.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String, "Author")
        XCTAssertEqual(saved.documentAttributes?[PDFDocumentAttribute.subjectAttribute] as? String, "Subject")
        XCTAssertEqual(saved.documentAttributes?[PDFDocumentAttribute.keywordsAttribute] as? [String], ["alpha", "beta"])
        let absent = try await run(second, f, .setMetadata(fields: .init(title: nil, author: nil, subject: nil, keywords: nil)))
        XCTAssertTrue(try T036Fixtures.info(absent).isEmpty)
        XCTAssertEqual(try T036Fixtures.audit(initial).pixels, try T036Fixtures.audit(absent).pixels)
    }

    func testTypedMetadataPreservesCustomInfoDatesEncodedContentAndTrailerIDs() async throws {
        for id in [nil, "[<0011223344556677> <8899AABBCCDDEEFF>]"] as [String?] {
            let f = try fixture()
            let initial = T036Fixtures.pdf(info: "<< /Title (OLD) /Producer (retained) /CreationDate (D:20260101000000Z) /Private (canary) >>", trailerID: id)
            let output = try await run(initial, f, .setMetadata(fields: .init(title: "Résumé 日本語", author: "", subject: nil, keywords: ["alpha", "beta"])))
            let before = try T035PDFSyntax(initial), after = try T035PDFSyntax(output)
            XCTAssertEqual(before.trailer[Data("ID".utf8)], after.trailer[Data("ID".utf8)])
            let oldInfo = try before.dictionary(try XCTUnwrap(before.trailer[Data("Info".utf8)]))
            let newInfo = try after.dictionary(try XCTUnwrap(after.trailer[Data("Info".utf8)]))
            for key in ["Producer", "CreationDate", "Private"] { XCTAssertEqual(oldInfo[Data(key.utf8)], newInfo[Data(key.utf8)]) }
            XCTAssertNil(newInfo[Data("ModDate".utf8)])
            XCTAssertEqual(try T036Fixtures.audit(initial).pixels, try T036Fixtures.audit(output).pixels)
            XCTAssertEqual(PDFDocument(data: output)?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, "Résumé 日本語")
        }
    }

    func testEmptyMetadataPresenceIsProvenByRawSavedBytes() async throws {
        let cases: [(String, MetadataFieldsValue)] = [
            ("Title", .init(title: "", author: nil, subject: nil, keywords: nil)),
            ("Author", .init(title: nil, author: "", subject: nil, keywords: nil)),
            ("Subject", .init(title: nil, author: nil, subject: "", keywords: nil)),
            ("Keywords", .init(title: nil, author: nil, subject: nil, keywords: []))
        ]
        for (key, fields) in cases {
            let f = try fixture(), initial = T036Fixtures.pdf()
            let command = EditingCommand.setMetadata(fields: fields)
            let saved = try await run(initial, f, command)
            XCTAssertEqual(try T036Fixtures.info(saved)[key], "", "Present-empty raw key is mandatory")
            try await refuses(initial, f, command, expected: .fidelityRequiresReview, mode: .presentationPayloadLoss)
        }
    }

    func testTypedMetadataActualFieldLossIsRejectedAfterSuccessfulAuthoring() async throws {
        let f = try fixture(), initial = T036Fixtures.pdf()
        let command = EditingCommand.setMetadata(fields: .init(title: "REAL_TITLE", author: "REAL_AUTHOR", subject: "REAL_SUBJECT", keywords: ["alpha", "beta"]))
        let saved = try await run(initial, f, command)
        XCTAssertEqual(try T036Fixtures.info(saved)["Title"], "REAL_TITLE")
        try await refuses(initial, f, command, expected: .fidelityRequiresReview, mode: .presentationPayloadLoss)
    }

    func testPageSizeAndCropConserveUnselectedPageAndAllContent() async throws {
        let f = try fixture(), initial = T036Fixtures.pdf()
        let crop = PDFRect(x: 10, y: 10, width: 250, height: 330)
        let media = PDFRect(x: 0, y: 0, width: 400, height: 500)
        let resized = try await run(initial, f, .setPageCrop(pageIDs: [f.pages[2], f.pages[0]], cropBox: crop), media: media)
        let before = try T036Fixtures.audit(initial), after = try T036Fixtures.audit(resized)
        XCTAssertEqual(after.boxes[1], before.boxes[1]); XCTAssertEqual(after.pixels[1], before.pixels[1])
        XCTAssertEqual(after.text, before.text)
        for i in [2, 0] {
            XCTAssertEqual(after.boxes[i][0], CGRect(x: 0, y: 0, width: 400, height: 500))
            XCTAssertEqual(after.boxes[i][1], CGRect(x: 10, y: 10, width: 250, height: 330))
        }
        let cropped = try await run(initial, f, .setPageCrop(pageIDs: [f.pages[1]], cropBox: crop))
        XCTAssertEqual(try T036Fixtures.audit(cropped).boxes[0], before.boxes[0])
    }

    func testImportedSelectionIsExplicitCurrentAndNotGuessed() async throws {
        let f = try fixture(), initial = T036Fixtures.pdf()
        let s = spec(.watermark, [f.pages[0]], value: "REPLACED")
        // The synthetic first page has exactly one top-level red rectangle.
        let selector = try T036Fixtures.selector(f, bytes: initial, ordinal: 0, object: 0,
            rect: CGRect(x: 20, y: 20, width: 40, height: 30))
        let selected = try PresentationElement(spec: s, binding: f.binding, origin: .imported(selectors: [selector]))
        let removed = try await run(initial, f, .removePresentation(elementID: s.elementID), previous: selected)
        let audit = try T036Fixtures.audit(removed), before = try T036Fixtures.audit(initial)
        XCTAssertNotEqual(audit.pixels[0], before.pixels[0]); XCTAssertEqual(audit.pixels[1], before.pixels[1])
        let edited = try await run(initial, f, .setPresentation(spec: s), previous: selected)
        XCTAssertTrue(PDFDocument(data: edited)?.page(at: 0)?.string?.contains("REPLACED") == true)
        try await refuses(initial, f, .removePresentation(elementID: s.elementID), expected: .revisionConflict)
        let guessed = try element(s, f) // syntax is not evidence a tag exists
        try await refuses(initial, f, .removePresentation(elementID: s.elementID), previous: guessed, expected: .revisionConflict)
    }

    func testStaleSelectionWrongTagChangedRangeAndDuplicateSavedTagRefuse() async throws {
        let f = try fixture(), initial = T036Fixtures.pdf(), s = spec(.header, [f.pages[0]], value: "BOUND")
        let added = try await run(initial, f, .setPresentation(spec: s))
        let stale = try PresentationElement(spec: s,
            binding: .init(sessionID: f.session, revisionID: RevisionID(rawValue: UUID())),
            origin: .appCreated(tag: .init(elementID: s.elementID, kind: s.kind)))
        try await refuses(added, f, .removePresentation(elementID: s.elementID), previous: stale, expected: .revisionConflict)
        let wrong = spec(.footer, s.pageIDs, id: s.elementID, value: "BOUND")
        try await refuses(added, f, .removePresentation(elementID: s.elementID), previous: element(wrong, f), expected: .revisionConflict)
        let widened = spec(.header, [f.pages[0], f.pages[1]], id: s.elementID, value: "BOUND")
        try await refuses(added, f, .removePresentation(elementID: s.elementID), previous: element(widened, f), expected: .revisionConflict)
        let duplicate = T036Fixtures.pdf(duplicateTag: PresentationTagValue(elementID: s.elementID, kind: s.kind).rawValue)
        try await refuses(duplicate, f, .removePresentation(elementID: s.elementID), previous: element(s, f), expected: .revisionConflict)
    }

    func testSelectedContentsPrivateKeysRefusePresentationSingleAndArrayMembers() async throws {
        let f = try fixture(), command = EditingCommand.setPresentation(spec: spec(.watermark, [f.pages[0]], value: "REAL"))
        for profile: String? in [nil, "array"] {
            let source = T036Fixtures.pdf(selectedStreamProfile: profile)
            let saved = try await run(source, f, command)
            XCTAssertTrue(PDFDocument(data: saved)?.page(at: 0)?.string?.contains("REAL") == true)
        }
        for profile in ["private-single", "private-first", "private-last"] {
            try await refuses(T036Fixtures.pdf(selectedStreamProfile: profile), f, command, expected: .unsupportedContent)
        }
    }

    func testMalformedGeometryBatesOverflowAndMissingPageRefuse() async throws {
        let f = try fixture(), initial = T036Fixtures.pdf()
        for crop in [PDFRect(x: 0, y: 0, width: -1, height: 30), PDFRect(x: 299, y: 0, width: 100, height: 30),
                     PDFRect(x: .infinity, y: 0, width: 30, height: 30)] {
            try await refuses(initial, f, .setPageCrop(pageIDs: [f.pages[0]], cropBox: crop), expected: .unsupportedContent)
        }
        for opacity in [0.0, 1.1, Double.nan] {
            let bad = PresentationSpecValue(elementID: UUID(), kind: .header, pageIDs: [f.pages[0]], value: "BAD", style: nil,
                color: nil, opacity: opacity, position: nil, batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
            // NaN cannot be JSON-encoded; typed host admission must refuse it
            // before transport rather than weakening the wire numeric grammar.
            if opacity.isNaN { XCTAssertThrowsError(try bad.validate()) }
            else { try await refuses(initial, f, .setPresentation(spec: bad), expected: .unsupportedContent) }
        }
        let outside = PresentationSpecValue(elementID: UUID(), kind: .header, pageIDs: [f.pages[0]], value: "BAD", style: nil,
            color: nil, opacity: 1, position: .init(x: 301, y: 200), batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
        try await refuses(initial, f, .setPresentation(spec: outside), expected: .unsupportedContent)
        let overflow = PresentationSpecValue(elementID: UUID(), kind: .bates, pageIDs: [f.pages[0], f.pages[1]], value: "",
            style: nil, color: nil, opacity: 1, position: nil, batesPrefix: "", batesSuffix: "", batesStart: Int.max, batesPadding: 12)
        try await refuses(initial, f, .setPresentation(spec: overflow), expected: .resourceLimit)
        let missing = spec(.header, [PageID(rawValue: UUID())], value: "BAD")
        try await refuses(initial, f, .setPresentation(spec: missing), expected: .revisionConflict)
    }

    func testSourceFingerprintPermissionAndCancelledRequestsNeverStage() async throws {
        let f = try fixture(), initial = T036Fixtures.pdf(), s = spec(.watermark, [f.pages[0]], value: "NEVER")
        try await refuses(initial, f, .setPresentation(spec: s), expected: .sourceChanged, wrongHash: true)
        let denied = try T036Fixtures.restrictedPDF(initial, openingPassword: "")
        try await refuses(denied, f, .setPresentation(spec: s), expected: .permissionDenied)
        let locked = try T036Fixtures.restrictedPDF(initial)
        try await refuses(locked, f, .setPresentation(spec: s), expected: .passwordRequired)
        let files = try T036Files.make(initial, f, .setPresentation(spec: s), previous: nil, media: nil)
        let client = DocumentWorkerClient()
        defer { closeIfDrained(client, files, fixture: f) }
        let code = await Task { @MainActor () -> OperationErrorCode? in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
                XCTAssertNil(reply.stage)
                return reply.error?.code
            }
            catch { return (error as? OperationError)?.code }
        }.value
        guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
        XCTAssertEqual(code, .cancelled); XCTAssertTrue(try files.readStage().isEmpty)
        XCTAssertEqual(try Data(contentsOf: files.sourceURL), initial)
    }

    func testCancellationAtWorkerServiceCheckpointNeverProducesStage() async throws {
        let f = try fixture(), initial = T036Fixtures.pdf(), s = spec(.header, [f.pages[0]], value: "CANCEL")
        let files = try T036Files.make(initial, f, .setPresentation(spec: s), previous: nil, media: nil)
        let client = DocumentWorkerClient()
        defer { closeIfDrained(client, files, fixture: f) }
        client.armFoundationForQualification(.nativeEntered)
        let pending = Task { try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage]) }
        var held = false
        var checkpointError: (any Error)?
        do {
            for _ in 0..<200 {
                do {
                    if try await client.controlFoundationForQualification(files.request.transport.operation.operationID, action: "observe")?.phase == .nativeHeld {
                        held = true; break
                    }
                } catch let error as OperationError where error.code == .resourceLimit {
                    // Only the transient pre-arm/control-slot contention is polled.
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(held)
            guard held else { throw OperationError(code: .verificationFailed) }
            _ = try await client.controlFoundationForQualification(files.request.transport.operation.operationID, action: "cancel")
        } catch {
            checkpointError = error
            // Cancellation abandons/releases an armed DEBUG hold. Always await
            // the actual execute task before considering fixture teardown.
            pending.cancel()
        }
        let completion = await pending.result
        guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
        XCTAssertTrue(try files.readStage().isEmpty)
        XCTAssertEqual(try Data(contentsOf: files.sourceURL), initial)
        if let checkpointError { throw checkpointError }
        let reply = try completion.get()
        XCTAssertEqual(reply.error?.code, .cancelled); XCTAssertNil(reply.stage)
        XCTAssertTrue(try files.readStage().isEmpty); XCTAssertTrue(client.foundationDrained)
        try XCTUnwrap(reply.cleanup).validate(for: files.request)
    }

    func testIdentityWrapperAndActualTargetOpacityProduceSavedReopenedPDF() async throws {
        try await opacityControl()
    }

    func testIdentityWrapperWithoutTargetOpacityIsRejectedBeforeStage() async throws {
        try await opacityControl(fault: .presentationMissingTargetOpacity)
    }

    func testIdentityWrapperWithWrongTargetOpacityIsRejectedBeforeStage() async throws {
        try await opacityControl(fault: .presentationWrongTargetOpacity)
    }

    func testIdentityWrapperWithSelectedRetainedCanaryLossIsRejectedBeforeStage() async throws {
        try await opacityControl(fault: .presentationSelectedRetainedLoss)
    }

    private func opacityControl(fault: FoundationQualificationMode? = nil) async throws {
        let f = try fixture(), initial = T036Fixtures.pdf()
        let s = spec(.watermark, [f.pages[0]], value: "ACTUAL_OPACITY")
        // Every rejection is paired with the same real signed-worker positive.
        // A refusal before this positive cannot certify a corruption control.
        let saved = try await run(initial, f, .setPresentation(spec: s))
        let reopened = try XCTUnwrap(PDFDocument(data: saved))
        XCTAssertEqual(reopened.pageCount, 3)
        try T036Fixtures.assertSaved(saved, original: initial, kind: .watermark, text: "ACTUAL_OPACITY", pages: [0], start: 7)
        try T036OpacityReadback.assertSaved(saved, tag: PresentationTagValue(elementID: s.elementID, kind: s.kind).rawValue)
        if let fault {
            try await refuses(initial, f, .setPresentation(spec: s), expected: .fidelityRequiresReview, mode: fault)
        }
    }

    func testPairedTargetPayloadAndUnselectedLossAreBlockedBeforeStage() async throws {
        let f = try fixture(), initial = T036Fixtures.pdf()
        for kind in PresentationKindValue.allCases {
            let s = spec(kind, [f.pages[0]], value: "REAL_PAYLOAD {page}")
            _ = try await run(initial, f, .setPresentation(spec: s)) // each paired control must succeed
            for mode in [FoundationQualificationMode.presentationPayloadLoss, .presentationUnselectedLoss] {
                try await refuses(initial, f, .setPresentation(spec: s), expected: .fidelityRequiresReview, mode: mode)
            }
        }
    }

    private func fixture() throws -> T036FixtureBinding {
        let f = try T036FixtureBinding.make()
        addTeardownBlock { @MainActor [self] in
            if !retainedFixtureRoots.contains(f.root) { try FileManager.default.removeItem(at: f.root) }
        }
        return f
    }
    private func closeIfDrained(_ client: DocumentWorkerClient, _ files: T036Files, fixture: T036FixtureBinding) {
        guard client.foundationDrained else {
            retainedFixtureRoots.insert(fixture.root)
            XCTFail("Undrained T036 operation: retained fixture and descriptors; no forced close")
            return
        }
        client.close(); files.close()
    }
    private func spec(_ kind: PresentationKindValue, _ pages: [PageID], id: UUID = UUID(), value: String,
                      alternate: Bool = false) -> PresentationSpecValue {
        PresentationSpecValue(elementID: id, kind: kind, pageIDs: pages, value: (kind == .background || kind == .bates) ? "" : value,
            style: kind == .background ? nil : .init(fontName: "Helvetica", fontSize: 12, color: nil, alignment: .left),
            color: .init(red: alternate ? 0.1 : 0.8, green: 0.2, blue: alternate ? 0.8 : 0.1, alpha: 1),
            opacity: 0.5, position: kind == .background ? nil : .init(x: 72, y: 150),
            batesPrefix: kind == .bates ? "DOC-" : nil, batesSuffix: kind == .bates ? "-X" : nil,
            batesStart: kind == .bates ? (alternate ? 17 : 7) : nil, batesPadding: kind == .bates ? 4 : nil)
    }
    private func element(_ spec: PresentationSpecValue, _ f: T036FixtureBinding) throws -> PresentationElement {
        try PresentationElement(spec: spec, binding: f.binding,
            origin: .appCreated(tag: .init(elementID: spec.elementID, kind: spec.kind)))
    }
    private func run(_ bytes: Data, _ f: T036FixtureBinding, _ command: EditingCommand,
                     previous: PresentationElement? = nil, media: PDFRect? = nil) async throws -> Data {
        let files = try T036Files.make(bytes, f, command, previous: previous, media: media)
        let client = DocumentWorkerClient()
        defer { closeIfDrained(client, files, fixture: f) }
        let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
        guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
        XCTAssertNil(reply.error, "T036 positive requires an actual saved PDF at command \(command)")
        let receipt = try XCTUnwrap(reply.stage), data = try files.readStage()
        XCTAssertEqual(receipt.byteCount, Int64(data.count)); XCTAssertEqual(receipt.contentHash, T036Fixtures.hash(data))
        XCTAssertEqual(try Data(contentsOf: files.sourceURL), bytes)
        XCTAssertTrue(client.foundationDrained); try XCTUnwrap(reply.cleanup).validate(for: files.request)
        // Distinct, non-existing, fixture-owned copy. This readback is not a
        // replacement for the parent's ordinary publisher/Save As regression.
        let copy = files.root.appendingPathComponent("saved-copy.pdf")
        try data.write(to: copy, options: .withoutOverwriting)
        return try Data(contentsOf: copy)
    }
    private func refuses(_ bytes: Data, _ f: T036FixtureBinding, _ command: EditingCommand,
                         previous: PresentationElement? = nil, expected: OperationErrorCode,
                         wrongHash: Bool = false, mode: FoundationQualificationMode? = nil) async throws {
        let files = try T036Files.make(bytes, f, command, previous: previous, media: nil, wrongHash: wrongHash)
        let client = DocumentWorkerClient()
        defer { closeIfDrained(client, files, fixture: f) }
        if let mode { client.armFoundationForQualification(mode) }
        do {
            let reply = try await client.execute(files.request, credential: nil, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, expected); XCTAssertNil(reply.stage)
        } catch { XCTAssertEqual((error as? OperationError)?.code, expected) }
        guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
        XCTAssertTrue(try files.readStage().isEmpty); XCTAssertEqual(try Data(contentsOf: files.sourceURL), bytes)
        XCTAssertTrue(client.foundationDrained)
    }
}

/// Read only the actual saved page through Core Graphics. This independent
/// fixture observer follows q/Q and resolved gs state through the tagged paint;
/// merely finding an unused target-opacity dictionary cannot pass the positive.
private nonisolated final class T036OpacityReadback {
    let expectedTag: String
    var alpha = 1.0, saved = [Double](), marks = [String]()
    var identityBeforeTag = false, paints = [Double](), invalid = false
    init(tag: String) { expectedTag = tag }

    static func assertSaved(_ bytes: Data, tag: String) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let document = try XCTUnwrap(CGPDFDocument(provider)), page = try XCTUnwrap(document.page(at: 1))
        let observed = T036OpacityReadback(tag: tag)
        let table = try XCTUnwrap(CGPDFOperatorTableCreate())
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "q") { s, p in T036OpacityReadback.invoke(s, p, "q") }
        CGPDFOperatorTableSetCallback(table, "Q") { s, p in T036OpacityReadback.invoke(s, p, "Q") }
        CGPDFOperatorTableSetCallback(table, "gs") { s, p in T036OpacityReadback.invoke(s, p, "gs") }
        CGPDFOperatorTableSetCallback(table, "BDC") { s, p in T036OpacityReadback.invoke(s, p, "BDC") }
        CGPDFOperatorTableSetCallback(table, "EMC") { s, p in T036OpacityReadback.invoke(s, p, "EMC") }
        CGPDFOperatorTableSetCallback(table, "TJ") { s, p in T036OpacityReadback.invoke(s, p, "paint") }
        CGPDFOperatorTableSetCallback(table, "Tj") { s, p in T036OpacityReadback.invoke(s, p, "paint") }
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(observed).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        guard CGPDFScannerScan(scanner), !observed.invalid, observed.saved.isEmpty, observed.marks.isEmpty else {
            throw OperationError(code: .verificationFailed)
        }
        XCTAssertTrue(observed.identityBeforeTag, "Actual closed Normal/CA=ca=1 wrapper must precede the tag")
        XCTAssertEqual(observed.paints.count, 1)
        XCTAssertEqual(try XCTUnwrap(observed.paints.first), 128.0 / 255.0, accuracy: 0.0000005)
    }
    private static func invoke(_ scanner: CGPDFScannerRef, _ pointer: UnsafeMutableRawPointer?, _ op: String) {
        guard let pointer else { return }
        let value = Unmanaged<T036OpacityReadback>.fromOpaque(pointer).takeUnretainedValue()
        do { try value.apply(scanner, op) } catch { value.invalid = true }
    }
    private func apply(_ scanner: CGPDFScannerRef, _ op: String) throws {
        func require(_ value: Bool) throws { if !value { throw OperationError(code: .verificationFailed) } }
        switch op {
        case "q": try require(saved.count < 32); saved.append(alpha)
        case "Q":
            guard let value = saved.popLast() else { throw OperationError(code: .verificationFailed) }; alpha = value
        case "gs":
            var name: UnsafePointer<CChar>?, dictionary: CGPDFDictionaryRef?
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "ExtGState", name),
                  CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary else { throw OperationError(code: .verificationFailed) }
            var ca: CGPDFReal = 1, stroke: CGPDFReal = 1, blend: UnsafePointer<CChar>?, type: UnsafePointer<CChar>?
            let hasAlpha = CGPDFDictionaryGetNumber(dictionary, "ca", &ca)
            if hasAlpha { alpha = Double(ca) }
            var keys = Set<String>()
            withUnsafeMutablePointer(to: &keys) { p in
                CGPDFDictionaryApplyFunction(dictionary, { key, _, context in
                    guard let context else { return }
                    context.assumingMemoryBound(to: Set<String>.self).pointee.insert(String(cString: key))
                }, p)
            }
            let required: Set<String> = ["BM", "CA", "ca"]
            if keys == required || keys == required.union(["Type"]) {
                let validType = !keys.contains("Type") || (CGPDFDictionaryGetName(dictionary, "Type", &type) && type.map { String(cString: $0) == "ExtGState" } == true)
                if hasAlpha, ca == 1, CGPDFDictionaryGetNumber(dictionary, "CA", &stroke), stroke == 1,
                   CGPDFDictionaryGetName(dictionary, "BM", &blend), blend.map({ String(cString: $0) == "Normal" }) == true,
                   validType, marks.isEmpty { identityBeforeTag = true }
            }
        case "BDC":
            var object: CGPDFObjectRef?, name: UnsafePointer<CChar>?, dictionary: CGPDFDictionaryRef?
            guard CGPDFScannerPopObject(scanner, &object), let object, CGPDFScannerPopName(scanner, &name), let name,
                  String(cString: name) == "LDUPdfPresentation" else { throw OperationError(code: .verificationFailed) }
            if CGPDFObjectGetType(object) == .dictionary { _ = CGPDFObjectGetValue(object, .dictionary, &dictionary) }
            else if CGPDFObjectGetType(object) == .name {
                var key: UnsafePointer<CChar>?
                if CGPDFObjectGetValue(object, .name, &key), let key,
                   let resource = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "Properties", key) {
                    _ = CGPDFObjectGetValue(resource, .dictionary, &dictionary)
                }
            }
            var tag: CGPDFStringRef?
            guard let dictionary, CGPDFDictionaryGetString(dictionary, "Tag", &tag), let tag,
                  let text = CGPDFStringCopyTextString(tag) else { throw OperationError(code: .verificationFailed) }
            try require(marks.count < 32); marks.append(text as String)
        case "EMC": try require(!marks.isEmpty); marks.removeLast()
        case "paint": if marks.last == expectedTag { paints.append(alpha) }
        default: throw OperationError(code: .verificationFailed)
        }
    }
}
