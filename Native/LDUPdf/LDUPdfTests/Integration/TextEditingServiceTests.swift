import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Authored before the producer. These call the real signed worker; they never
/// replace it with a successful port. Parent must integrate the closed wire
/// additions in HANDOFF before build-for-testing and behavioral RED.
@MainActor final class TextEditingServiceTests: XCTestCase {
    func testInstalledTrueTypePreviewAcceptFullSaveHasExactSFNTWidthsAndMeasuredPositions() async throws {
        _ = try await installedTrueTypePositive()
    }

    func testInstalledTrueTypeRawAndFinalWidthAndPositionLossRefuseWithoutStage() async throws {
        let positive = try await installedTrueTypePositive()
        for name in ["t033RawWidthLoss", "t033RawPositionLoss", "t033FinalWidthLoss", "t033FinalPositionLoss"] {
            let f = try fixture(variant: "t037-display")
            XCTAssertEqual(f.bytes, positive.source)
            let token = try await hit(f)
            let command = EditingCommand.changeText(token: token, text: "replaced editing phrase")
            let options = try T033TextOptions(font: positive.font, frame: frame, previewOnly: true)
            let previewReply = try await run(f, command, options)
            let preview = try XCTUnwrap(try decoded(previewReply).preview)
            let client = DocumentWorkerClient(); defer { client.close() }
            client.armFoundationForQualification(try XCTUnwrap(FoundationQualificationMode(rawValue: name)))
            let request = try f.request(command, options: .init(font: positive.font, frame: frame, acceptedPreview: preview.digest))
            let refused = try await client.execute(request, credential: nil, sources: [f.source], stages: [f.stage])
            try refused.validate(for: request)
            XCTAssertTrue(client.foundationDrained)
            XCTAssertEqual(refused.error?.code, .fidelityRequiresReview, name)
            XCTAssertNil(refused.stage, name)
            try f.assertOriginalAndStage(empty: true)
        }
    }

    func testInstalledTrueType4095And4096GlyphWidthsPreviewAcceptSavedBytesAndReadback() async throws {
        for count in [4095, 4096] {
            let f = try fixture(variant: "t037-metric-boundary")
            let font = try T033FontResource(referenceID: UUID(),
                bytes: Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf")))
            let text = String(repeating: "A", count: count)
            let box = PDFRect(x: 72, y: 690, width: 2700, height: 20)
            let command = EditingCommand.addText(pageID: f.page, text: text, origin: .init(x: 72, y: 700),
                style: .init(fontName: "AndaleMono", fontSize: 1, color: .init(red: 0, green: 0, blue: 0, alpha: 1), alignment: .left))
            let previewReply = try await run(f, command, .init(font: font, frame: box, previewOnly: true))
            let preview = try XCTUnwrap(try decoded(previewReply).preview)
            XCTAssertEqual(preview.glyphCount, count); XCTAssertGreaterThan(preview.glyphCount, 0); XCTAssertEqual(preview.lineCount, 1)
            try f.assertOriginalAndStage(empty: true)
            let saved = try await run(f, command, .init(font: font, frame: box, acceptedPreview: preview.digest))
            XCTAssertNil(saved.error); XCTAssertNotNil(saved.stage)
            guard saved.error == nil, saved.stage != nil else { return }
            let bytes = try f.stageBytes()
            try T033Fixtures.checkInstalledTrueType(bytes, original: f.bytes, font: font.bytes, text: text,
                adding: true, fontSize: 1, boundaryGlyphCount: count)
            try f.assertOriginalAndStage(empty: false)
            let reopened = try T033Fixtures.make(variant: "t037-metric-boundary", subset: false, savedBytes: bytes)
            addTeardownBlock { try reopened.finish() }
            let result = try decoded(try await run(reopened, .hitTest(pageID: reopened.page, point: .init(x: 80, y: 700.3))))
            guard case .text(let read) = try XCTUnwrap(result.elements.first).payload else { return XCTFail("Actual saved-byte text readback required") }
            XCTAssertEqual(read.text, text)
            try reopened.assertOriginalAndStage(empty: true)
        }
    }

    private func installedTrueTypePositive() async throws -> (source: Data, font: T033FontResource) {
        let f = try fixture(variant: "t037-display"), token = try await hit(f)
        let font = try T033FontResource(referenceID: UUID(),
            bytes: Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf")))
        XCTAssertEqual(font.bytes.count, 109700, "Exact installed resource prerequisite; no synthetic substitute")
        let command = EditingCommand.changeText(token: token, text: "replaced editing phrase")
        let options = try T033TextOptions(font: font, frame: frame, previewOnly: true)
        let previewReply = try await run(f, command, options)
        let repeatedReply = try await run(f, command, options)
        let preview = try XCTUnwrap(try decoded(previewReply).preview)
        let repeated = try XCTUnwrap(try decoded(repeatedReply).preview)
        XCTAssertEqual(preview, repeated)
        try f.assertOriginalAndStage(empty: true)
        let accepted = try await run(f, command, .init(font: font, frame: frame, acceptedPreview: preview.digest))
        XCTAssertNil(accepted.error); _ = try XCTUnwrap(accepted.stage)
        let output = try f.stageBytes()
        try T033Fixtures.checkInstalledTrueType(output, original: f.bytes, font: font.bytes, text: "replaced editing phrase")
        try f.assertOriginalAndStage(empty: false)
        let reopened = try T033Fixtures.make(variant: "t037-display", subset: false, savedBytes: output)
        addTeardownBlock { try reopened.finish() }
        let read = try decoded(try await run(reopened, .hitTest(pageID: reopened.page, point: .init(x: 80, y: 704))))
        guard case .text(let text) = try XCTUnwrap(read.elements.first).payload else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(text.text, "replaced editing phrase")
        try reopened.assertOriginalAndStage(empty: true)
        return (f.bytes, font)
    }

    func testT033HitTestBindsActualObjectAndReturnsT032Values() async throws {
        let f = try fixture()
        let reply = try await run(f, .hitTest(pageID: f.page, point: .init(x: 80, y: 704)))
        let result = try decoded(reply)
        let element = try XCTUnwrap(result.elements.first)
        XCTAssertEqual(element.kind, .text)
        XCTAssertTrue(element.editability.editable, "Ordinary unrotated text must permit selected editing after explicit font review; actual transform: \(element.transform); state: \(element.editability.reason ?? "none")")
        XCTAssertEqual(element.token.sessionID, f.session)
        XCTAssertEqual(element.token.revisionID, f.revision)
        XCTAssertEqual(element.token.pageID, f.page)
        XCTAssertTrue(element.token.engineObjectLocator.hasPrefix("t033:"))
        if case .text(let text) = element.payload {
            XCTAssertEqual(text.text, "OLD_T033")
            XCTAssertEqual(text.font.embedding, .notEmbedded)
            XCTAssertEqual(text.font.substitution, .previewRequired)
        } else { XCTFail("Real text descriptor required") }
        XCTAssertNil(reply.stage)
        try f.assertOriginalAndStage(empty: true)
    }

    func testT033AddChangeStyleRemoveAreRealFullSaveEdits() async throws {
        for mode in ["add", "change", "style", "remove"] {
            let f = try fixture(), token = try await hit(f)
            let command: EditingCommand
            switch mode {
            case "add": command = .addText(pageID: f.page, text: "NEW_T033", origin: .init(x: 72, y: 650), style: style)
            case "change": command = .changeText(token: token, text: "NEW_T033")
            case "style": command = .formatText(token: token, style: .init(fontName: "T033Synthetic", fontSize: 22, color: style.color, alignment: .left))
            default: command = .removeElement(token: token)
            }
            var options = try T033TextOptions(font: mode == "remove" ? nil : font(), frame: mode == "remove" ? nil : frame)
            if mode != "remove" {
                options = try options.reviewing()
                let previewReply = try await run(f, command, options)
                let preview = try XCTUnwrap(try decoded(previewReply).preview)
                XCTAssertTrue(preview.substitutionRequired)
                XCTAssertTrue(preview.raster.rgba.contains(where: { $0 < 200 }))
                try f.assertOriginalAndStage(empty: true)
                options = try T033TextOptions(font: font(), frame: frame, acceptedPreview: preview.digest)
            }
            let reply = try await run(f, command, options)
            XCTAssertNil(reply.error); XCTAssertNotNil(reply.stage)
            let output = try f.stageBytes()
            // Independent saved bytes: no producer booleans or inventory copies.
            try T033Fixtures.check(output, original: f.bytes, changed: mode)
            try f.assertOriginalAndStage(empty: false)
        }
    }

    func testT033CoreTextReflowsAndSupportsMeasuredHebrewAndCJK() async throws {
        for text in ["ONE TWO THREE FOUR FIVE SIX", "שלום עולם", "日本語のテキスト"] {
            let f = try fixture()
            let command = EditingCommand.addText(pageID: f.page, text: text, origin: .init(x: 72, y: 600), style: style)
            let box = PDFRect(x: 72, y: 480, width: 100, height: 140)
            let previewReply = try await run(f, command, T033TextOptions(font: font(), frame: box, previewOnly: true))
            let preview = try XCTUnwrap(try decoded(previewReply).preview)
            XCTAssertGreaterThan(preview.glyphCount, 0)
            if text.hasPrefix("ONE") { XCTAssertGreaterThan(preview.lineCount, 1) }
            let result = try await run(f, command, T033TextOptions(font: font(), frame: box, acceptedPreview: preview.digest))
            XCTAssertNil(result.error); XCTAssertNotNil(result.stage)
            let document = try XCTUnwrap(PDFDocument(data: f.stageBytes()))
            if text == "שלום עולם" {
                let attachment = XCTAttachment(data: try f.stageBytes(), uniformTypeIdentifier: "com.adobe.pdf")
                attachment.name = "T033-exact-saved-RTL-" + T033Fixtures.hash(try f.stageBytes())
                attachment.lifetime = .keepAlways; add(attachment)
            }
            let page = try XCTUnwrap(document.page(at: 0))
            let extracted = try XCTUnwrap(page.selection(for: CGRect(x: box.x,y: box.y,width: box.width,height: box.height))?.string)
            if text.hasPrefix("ONE") {
                // Explicitly expected line wrapping changes displayed line breaks.
                // The production CG CMap/CID/position check still requires every
                // original Unicode cluster, including the requested spaces.
                XCTAssertEqual(extracted.split(whereSeparator: \.isWhitespace).map(String.init), text.split(separator: " ").map(String.init))
            } else { XCTAssertTrue(extracted.contains(text), "Logical Unicode must survive saved readback; expected \(text.debugDescription), actual \(extracted.debugDescription)") }
            try f.assertOriginalAndStage(empty: false)
        }
    }

    func testSavedRTLReopensAndReadsLogicallyThroughSignedWorker() async throws {
        let f = try fixture()
        let text = "שלום עולם", box = PDFRect(x: 72, y: 480, width: 100, height: 140)
        let command = EditingCommand.addText(pageID: f.page, text: text, origin: .init(x: 72, y: 600), style: style)
        let previewReply = try await run(f, command, T033TextOptions(font: font(), frame: box, previewOnly: true))
        let preview = try XCTUnwrap(try decoded(previewReply).preview)
        let applied = try await run(f, command, T033TextOptions(font: font(), frame: box, acceptedPreview: preview.digest))
        XCTAssertNil(applied.error); _ = try XCTUnwrap(applied.stage)
        let saved = try f.stageBytes()
        let reopened = try T033Fixtures.make(variant: "ordinary", subset: false, savedBytes: saved)
        addTeardownBlock { try reopened.finish() }
        let read = try await run(reopened, .hitTest(pageID: reopened.page, point: .init(x: 100, y: 605)))
        let result = try decoded(read)
        guard case .text(let descriptor) = try XCTUnwrap(result.elements.first).payload else { return XCTFail("Real saved text required") }
        XCTAssertEqual(descriptor.text, text, "Actual signed-worker reopened-byte extraction must retain logical order")
        XCTAssertNil(read.stage)
        try reopened.assertOriginalAndStage(empty: true)
    }

    func testT033SubsetMissingGlyphAndFontSubstitutionRequireBoundPreview() async throws {
        let f = try fixture(subset: true), token = try await hit(f)
        let command = EditingCommand.changeText(token: token, text: "NEW_T033")
        try await refuses(.fidelityRequiresReview, f, command, T033TextOptions(font: font(), frame: frame))
        let previewReply = try await run(f, command, T033TextOptions(font: font(), frame: frame, previewOnly: true))
        let preview = try XCTUnwrap(try decoded(previewReply).preview)
        XCTAssertTrue(preview.substitutionRequired)
        try await refuses(.fidelityRequiresReview, f, .changeText(token: token, text: "OTHER"),
            T033TextOptions(font: font(), frame: frame, acceptedPreview: preview.digest))
        // U+1F600 is deliberately absent from the owned synthetic TrueType cmap.
        try await refuses(.unsupportedContent, f, .changeText(token: token, text: "😀"),
            T033TextOptions(font: font(), frame: frame, previewOnly: true))
        try f.assertOriginalAndStage(empty: true)
    }

    func testT033RTLActualTextCMapAndGlyphLossAreRejectedAfterRealPositive() async throws {
        let text = "שלום עולם", box = PDFRect(x: 72, y: 480, width: 100, height: 140)
        let positive = try fixture()
        let command = EditingCommand.addText(pageID: positive.page, text: text, origin: .init(x: 72, y: 600), style: style)
        let previewReply = try await run(positive, command, T033TextOptions(font: font(), frame: box, previewOnly: true))
        let preview = try XCTUnwrap(try decoded(previewReply).preview)
        let saved = try await run(positive, command, T033TextOptions(font: font(), frame: box, acceptedPreview: preview.digest))
        XCTAssertNil(saved.error); XCTAssertNotNil(saved.stage)
        let bytes = try positive.stageBytes()
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "com.adobe.pdf")
        attachment.name = "T033-RTL-positive-" + T033Fixtures.hash(bytes); attachment.lifetime = .keepAlways; add(attachment)
        let document = try XCTUnwrap(PDFDocument(data: bytes)), page = try XCTUnwrap(document.page(at: 0))
        XCTAssertTrue(try XCTUnwrap(page.selection(for: CGRect(x: box.x, y: box.y, width: box.width, height: box.height))?.string).contains(text))
        // Independent raster must contain actual new ink; an ActualText-only
        // empty object cannot pass. Exact glyph/CMap/positions remain mandatory
        // in the production verifier, and each is damaged separately below.
        XCTAssertNotEqual(try T033Fixtures.raster(bytes, page: 1), try T033Fixtures.raster(positive.bytes, page: 1))
        XCTAssertEqual(try T033Fixtures.raster(bytes, page: 2), try T033Fixtures.raster(positive.bytes, page: 2))
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), cg = try XCTUnwrap(CGPDFDocument(provider))
        let cgPage = try XCTUnwrap(cg.page(at: 1))
        // Correct visual-order glyphs must remain ordinary, independently
        // readable text, not a replacement string masking the real glyphs.
        // The ActualText fault below now inserts conflicting replacement
        // metadata; CMap and real glyph payload are still corrupted separately.
        XCTAssertEqual(try T033LogicalMarkReadback.read(cgPage), [])
        XCTAssertEqual(try T033ContentObserver.observe(cgPage, safePoint: {}).text.count, 3)
        for mode in ["t033ActualTextLoss", "t033CMapLoss", "t033GlyphLoss"] {
            let negative = try fixture()
            let next = EditingCommand.addText(pageID: negative.page, text: text, origin: .init(x: 72, y: 600), style: style)
            let previewReply = try await run(negative, next, T033TextOptions(font: font(), frame: box, previewOnly: true))
            let p = try XCTUnwrap(try decoded(previewReply).preview)
            let client = DocumentWorkerClient(); defer { client.close() }
            client.armFoundationForQualification(try XCTUnwrap(FoundationQualificationMode(rawValue: mode)))
            let request = try negative.request(next, options: T033TextOptions(font: font(), frame: box, acceptedPreview: p.digest))
            let reply = try await client.execute(request, credential: nil, sources: [negative.source], stages: [negative.stage])
            XCTAssertTrue(client.foundationDrained); XCTAssertEqual(reply.error?.code, .fidelityRequiresReview); XCTAssertNil(reply.stage)
            try negative.assertOriginalAndStage(empty: true)
        }
    }

    func testT033RotatedClippedAndMalformedRefuseWithoutOutput() async throws {
        for variant in ["rotated", "clipped", "invalid"] {
            let f = try fixture(variant: variant)
            if variant == "invalid" {
                try await refuses(.invalidPDF, f, .hitTest(pageID: f.page, point: .init(x: 80, y: 704)))
            } else {
                let token = try await hit(f)
                try await refuses(.unsupportedContent, f, .removeElement(token: token))
            }
            try f.assertOriginalAndStage(empty: true)
        }
    }

    func testT033StaleForgedDeniedAndCancelledNeverChangeSourceOrWriteStage() async throws {
        let f = try fixture(), token = try await hit(f)
        let forged = SelectionToken(sessionID: token.sessionID, revisionID: token.revisionID,
            pageID: token.pageID, engineObjectLocator: "t033:" + String(repeating: "0", count: 64),
            boundingQuads: token.boundingQuads, contentFingerprint: token.contentFingerprint)
        try await refuses(.revisionConflict, f, .removeElement(token: forged))
        let stale = SelectionToken(sessionID: token.sessionID, revisionID: .init(rawValue: UUID()),
            pageID: token.pageID, engineObjectLocator: token.engineObjectLocator,
            boundingQuads: token.boundingQuads, contentFingerprint: token.contentFingerprint)
        try await refuses(.revisionConflict, f, .removeElement(token: stale))
        let request = try f.request(.removeElement(token: token), options: .init())
        let client = DocumentWorkerClient()
        defer { client.close() }
        let cancelled = Task { @MainActor () -> OperationErrorCode? in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await client.execute(request, credential: f.credential, sources: [f.source], stages: [f.stage]); return nil }
            catch { return (error as? OperationError)?.code }
        }
        let cancellationCode = await cancelled.value
        XCTAssertEqual(cancellationCode, .cancelled)
        try f.assertOriginalAndStage(empty: true)
        // Parent runs actual permission/signature denial and mid-native cancel
        // via the existing kernel harness recipe; no forged allow receipt here.
    }

    func testT033UserAndOwnerAuthoredEditDenialPrecedesUnsupportedProtectedBackend() async throws {
        for variant in ["denied-user", "denied-owner"] {
            let f = try fixture(variant: variant)
            try await refuses(.permissionDenied, f, .addText(pageID: f.page, text: "FORBIDDEN", origin: .init(x: 72,y: 600), style: style),
                T033TextOptions(font: font(), frame: frame))
        }
    }

    func testT033ChangedBytesAndMalformedSelectedFontHaveNoStage() async throws {
        let f = try fixture(), client = DocumentWorkerClient()
        defer { client.close() }
        let command = EditingCommand.addText(pageID: f.page, text: "NEW_T033", origin: .init(x: 72,y: 650), style: style)
        do {
            let request = try f.request(command, options: T033TextOptions(font: font(), frame: frame), hash: String(repeating: "0", count: 64))
            let changed = try await client.execute(request, credential: nil, sources: [f.source], stages: [f.stage])
            XCTAssertEqual(changed.error?.code, .sourceChanged); XCTAssertNil(changed.stage)
        } catch let failure as OperationError {
            XCTAssertEqual(failure.code, .sourceChanged)
        } catch {
            try f.assertOriginalAndStage(empty: true)
            throw error
        }
        try f.assertOriginalAndStage(empty: true)
        let malformed = try T033FontResource(referenceID: UUID(), bytes: Data(repeating: 0,count: 32))
        try await refuses(.unsupportedContent, f, command, T033TextOptions(font: malformed, frame: frame, previewOnly: true))
        try f.assertOriginalAndStage(empty: true)
    }

    func testT033CancellationAtRealNativeEntryDrainsBeforeFollowingEdit() async throws {
        let f = try fixture(), token = try await hit(f), client = DocumentWorkerClient()
        defer { client.close() }
        let request = try f.request(.removeElement(token: token), options: .init())
        client.armFoundationForQualification(.nativeEntered)
        let pending = Task { @MainActor in
            try await client.execute(request, credential: nil, sources: [f.source], stages: [f.stage])
        }
        do {
            let limit = ContinuousClock.now.advanced(by: .seconds(6))
            var reached = false
            while ContinuousClock.now < limit {
                if let state = try? await client.controlFoundationForQualification(request.transport.operation.operationID, action: "observe"),
                   state.phase == .nativeHeld { reached = true; break }
                await Task.yield()
            }
            XCTAssertTrue(reached)
            guard reached else { throw OperationError(code: .verificationFailed) }
            XCTAssertFalse(client.foundationDrained)
            _ = try await client.controlFoundationForQualification(request.transport.operation.operationID, action: "cancel")
            _ = try await client.controlFoundationForQualification(request.transport.operation.operationID, action: "release")
            let reply = try await pending.value
            XCTAssertEqual(reply.error?.code, .cancelled); XCTAssertNil(reply.stage); XCTAssertNotNil(reply.cleanup)
            XCTAssertTrue(client.foundationDrained)
            try f.assertOriginalAndStage(empty: true)
            // A fresh explicit request after actual drain is a new operation.
            let fresh = try await run(f, .removeElement(token: token))
            XCTAssertNil(fresh.error); XCTAssertNotNil(fresh.stage)
        } catch {
            pending.cancel()
            _ = try? await client.controlFoundationForQualification(request.transport.operation.operationID, action: "release")
            _ = try? await pending.value
            throw error
        }
    }

    func testT033PairedUnselectedFontImageAnnotationAndMetadataLossAreRejected() async throws {
        for name in ["t033LoseFont", "t033LoseImage", "t033LoseAnnotation", "t033LoseForm", "t033LoseMetadata", "t033KeepOldText"] {
            let f = try fixture(), token = try await hit(f)
            let client = DocumentWorkerClient()
            defer { client.close() }
            let mode = try XCTUnwrap(FoundationQualificationMode(rawValue: name), "Parent must bind actual final-byte perturbation")
            client.armFoundationForQualification(mode)
            let request = try f.request(.removeElement(token: token), options: .init())
            let reply = try await client.execute(request, credential: f.credential, sources: [f.source], stages: [f.stage])
            XCTAssertEqual(reply.error?.code, .fidelityRequiresReview)
            XCTAssertNil(reply.stage)
            try f.assertOriginalAndStage(empty: true)
        }
    }

    func testT033RawGeneratedMetadataLossCannotBeRestoredByConservation() async throws {
        try await rawConservationLoss("t033LoseMetadata")
    }

    func testT033RawGeneratedUnselectedImageLossCannotBeRestoredByConservation() async throws {
        try await rawConservationLoss("t033LoseImage")
    }

    func testT033SelectedContentsPrivateKeysRefuseSingleAndEveryArrayMember() async throws {
        for variant in ["ordinary", "contents-array"] {
            let f = try fixture(variant: variant), token = try await hit(f)
            let reply = try await run(f, .removeElement(token: token))
            XCTAssertNil(reply.error); _ = try XCTUnwrap(reply.stage)
            try T033Fixtures.check(f.stageBytes(), original: f.bytes, changed: "remove")
            try f.assertOriginalAndStage(empty: false)
        }
        for variant in ["contents-private-single", "contents-private-first", "contents-private-last"] {
            let f = try fixture(variant: variant), token = try await hit(f)
            // Successful real hit proves ordinary geometry/operator admission.
            try await refuses(.unsupportedContent, f, .removeElement(token: token))
        }
    }

    func testT033RawUntouchedXObjectAdditionCannotBeErasedByConservation() async throws {
        try await rawConservationLoss("t033RawXObjectAddition")
    }

    private func rawConservationLoss(_ name: String) async throws {
        let positive = try fixture(), selected = try await hit(positive)
        let saved = try await run(positive, .removeElement(token: selected))
        XCTAssertNil(saved.error); XCTAssertNotNil(saved.stage)
        try T033Fixtures.check(positive.stageBytes(), original: positive.bytes, changed: "remove")
        let negative = try fixture(), target = try await hit(negative)
        XCTAssertEqual(positive.bytes, negative.bytes)
        let client = DocumentWorkerClient(); defer { client.close() }
        client.armFoundationForQualification(try XCTUnwrap(FoundationQualificationMode(rawValue: name)))
        let request = try negative.request(.removeElement(token: target), options: .init())
        let reply = try await client.execute(request, credential: negative.credential, sources: [negative.source], stages: [negative.stage])
        XCTAssertTrue(client.foundationDrained); XCTAssertEqual(reply.error?.code, .fidelityRequiresReview); XCTAssertNil(reply.stage)
        try negative.assertOriginalAndStage(empty: true)
    }

    private var style: TextStyleValue { .init(fontName: "T033Synthetic", fontSize: 18,
        color: .init(red: 0.1, green: 0.2, blue: 0.8, alpha: 1), alignment: .left) }
    private var frame: PDFRect { .init(x: 72, y: 640, width: 300, height: 90) }
    private func font() throws -> T033FontResource { try T033Fixtures.font() }
    private func fixture(variant: String = "ordinary", subset: Bool = false) throws -> T033Fixtures {
        let f = try T033Fixtures.make(variant: variant, subset: subset)
        addTeardownBlock { try f.finish() }
        return f
    }
    private func hit(_ f: T033Fixtures) async throws -> SelectionToken {
        let result = try decoded(try await run(f, .hitTest(pageID: f.page, point: .init(x: 80, y: 704))))
        return try XCTUnwrap(result.elements.first?.token)
    }
    private func run(_ f: T033Fixtures, _ command: EditingCommand, _ options: T033TextOptions = .init()) async throws -> FoundationStageReply {
        let client = DocumentWorkerClient()
        defer { client.close() }
        let query: Bool
        if case .hitTest = command { query = true } else { query = options.previewOnly }
        let request = try f.request(command, options: options)
        let reply = try await client.execute(request, credential: f.credential, sources: [f.source], stages: query ? [] : [f.stage])
        try reply.validate(for: request)
        XCTAssertTrue(client.foundationDrained)
        return reply
    }
    private func decoded(_ reply: FoundationStageReply) throws -> T033TextResult {
        XCTAssertNil(reply.error)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(reply)) as? [String: Any])
        let result = try XCTUnwrap(json["textEditing"])
        return try JSONDecoder().decode(T033TextResult.self, from: JSONSerialization.data(withJSONObject: result))
    }
    private func refuses(_ code: OperationErrorCode, _ f: T033Fixtures, _ command: EditingCommand,
                         _ options: T033TextOptions = .init()) async throws {
        // Admission can reject locally before RPC. Check the actual error on
        // either path; no reply or native reachability is manufactured.
        defer { XCTAssertNoThrow(try f.assertOriginalAndStage(empty: true)) }
        do {
            let reply = try await run(f, command, options)
            XCTAssertEqual(reply.error?.code, code); XCTAssertNil(reply.stage)
        } catch let failure as OperationError {
            XCTAssertEqual(failure.code, code)
        }
    }
}

/// Test-only Core Graphics observer of the actual saved mark and its real text
/// show. Uses no new producer API, so the tests-first patch builds on pre-pass
/// source and exposes the existing RTL failure before production corrections.
private nonisolated final class T033LogicalMarkReadback {
    var active: Data?, paints = 0, values = [Data](), invalid = false
    static func read(_ page: CGPDFPage) throws -> [Data] {
        let owner = T033LogicalMarkReadback(), table = try XCTUnwrap(CGPDFOperatorTableCreate())
        defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table, "BDC") { s, p in T033LogicalMarkReadback.invoke(s, p, "BDC") }
        CGPDFOperatorTableSetCallback(table, "EMC") { s, p in T033LogicalMarkReadback.invoke(s, p, "EMC") }
        CGPDFOperatorTableSetCallback(table, "Tj") { s, p in T033LogicalMarkReadback.invoke(s, p, "show") }
        CGPDFOperatorTableSetCallback(table, "TJ") { s, p in T033LogicalMarkReadback.invoke(s, p, "show") }
        let stream = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(owner).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        guard CGPDFScannerScan(scanner), !owner.invalid, owner.active == nil else { throw OperationError(code: .verificationFailed) }
        return owner.values
    }
    private static func invoke(_ scanner: CGPDFScannerRef, _ pointer: UnsafeMutableRawPointer?, _ op: String) {
        guard let pointer else { return }
        let owner = Unmanaged<T033LogicalMarkReadback>.fromOpaque(pointer).takeUnretainedValue()
        do { try owner.apply(scanner, op) } catch { owner.invalid = true; CGPDFScannerStop(scanner) }
    }
    private func apply(_ scanner: CGPDFScannerRef, _ op: String) throws {
        switch op {
        case "BDC":
            var dictionary: CGPDFDictionaryRef?, name: UnsafePointer<CChar>?, value: CGPDFStringRef?
            guard active == nil, CGPDFScannerPopDictionary(scanner, &dictionary), let dictionary,
                  CGPDFScannerPopName(scanner, &name), let name, String(cString: name) == "LDUPdfT033Logical",
                  CGPDFDictionaryGetCount(dictionary) == 1,
                  CGPDFDictionaryGetString(dictionary, "ActualText", &value), let value,
                  (4...8194).contains(CGPDFStringGetLength(value)), let bytes = CGPDFStringGetBytePtr(value) else {
                throw OperationError(code: .verificationFailed)
            }
            active = Data(bytes: bytes, count: CGPDFStringGetLength(value)); paints = 0
        case "show": if active != nil { paints += 1 }
        case "EMC":
            guard let active, paints == 1 else { throw OperationError(code: .verificationFailed) }
            values.append(active); self.active = nil
        default: throw OperationError(code: .verificationFailed)
        }
    }
}
