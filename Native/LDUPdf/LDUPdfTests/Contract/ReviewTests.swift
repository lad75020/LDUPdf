import CoreGraphics
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// T039 review admission/fixture contracts, with T043 actual-host behavioral
/// contracts below. Decoder admission alone does not qualify worker execution.
@MainActor final class ReviewTests: XCTestCase {
    func testFixtureSavedAppearanceGeometryThreadAndLossControls() async throws {
        let f = try await T039ReviewFixture.make()
        addTeardownBlock { try await f.finish() }
        try await f.auditInputs()
        // Paired controls calibrate the independent oracle, not production.
        for (id, old, new) in [
            ("AP", "1 1 0 rg", "1 0 0 rg"),
            ("quad", "40 200 140 200 40 180 140 180", "41 200 140 200 40 180 140 180"),
            ("ink", "40 100 80 120 140 100", "41 100 80 120 140 100"),
            ("author", "Synthetic reviewer", "Different reviewer"),
            ("reply", "/IRT 10 0 R", "/IRT 11 0 R"),
            ("rotation", "/Rotate 90", "/Rotate 180"),
            ("crop", "10 20 290 380", "11 20 290 380")
        ] {
            let rejected = try await f.rejectsMutation(old, new)
            XCTAssertTrue(rejected, "Oracle must detect \(id) loss")
        }
    }

    func testProductionOpenAndRenderPositiveFixturesBeforeReview() async throws {
        let (f, service) = try await fixtureService()
        for name in ["review.pdf", "invisible-import.pdf"] {
            let session = try await openAndRender(name, f, service)
            let snapshot = try await service.presentationSnapshot(session: session.sessionID,
                revision: XCTUnwrap(session.currentRevisionID))
            XCTAssertEqual(snapshot.readOnlyData, f.originals[name])
            let after = try await service.snapshot(session: session.sessionID)
            XCTAssertEqual(after, session, "Rendering/import inventory must not commit")
            try await service.close(session: session.sessionID, operationID: UUID())
        }
    }

    func testUnsupportedImportedMissingAppearanceRefusesWithoutChangingBytes() async throws {
        let (f, service) = try await fixtureService()
        // Unknown visible subtype without AP is a NEGATIVE. Current open may
        // inspect it successfully; actual rendering must refuse honestly.
        var session: DocumentSession?
        var refusal: OperationErrorCode?
        do {
            let s = try await service.open(.init(id: UUID(), selectedURL: f.url("unsupported.pdf"), role: .sourceRead))
            session = s
            let revision = try XCTUnwrap(s.currentRevisionID)
            _ = try await service.renderPage(session: s.sessionID, revision: revision,
                viewport: .init(pageID: s.pageIDs[1], pixelWidth: 360, pixelHeight: 280))
        } catch { refusal = (error as? OperationError)?.code }
        XCTAssertEqual(refusal, .unsupportedContent, "No silent dropping or invented AP")
        if let session {
            let after = try await service.snapshot(session: session.sessionID)
            XCTAssertEqual(after, session)
            try await service.close(session: session.sessionID, operationID: UUID())
        }
    }

    func testReadOnlySaveCopyReopenPreservesReviewGraphAndCollision() async throws {
        let (f, service) = try await fixtureService()
        let s = try await openAndRender("invisible-import.pdf", f, service)
        let revision = try XCTUnwrap(s.currentRevisionID)
        // Existing real host API; this qualifies retained input, NOT review edits.
        for name in ["invisible-import.pdf", "collision.pdf"] {
            var refusal: OperationErrorCode?
            do {
                _ = try await service.saveCopy(session: s.sessionID, revision: revision,
                    selection: .init(id: UUID(), selectedURL: f.url(name), role: .outputWrite), operationID: UUID())
            } catch { refusal = (error as? OperationError)?.code }
            XCTAssertEqual(refusal, .nameCollision)
        }
        _ = try await service.saveCopy(session: s.sessionID, revision: revision,
            selection: .init(id: UUID(), selectedURL: f.url("retained-copy.pdf"), role: .outputWrite), operationID: UUID())
        try await f.checkPreservedCopy("retained-copy.pdf", source: "invisible-import.pdf")
        try await service.close(session: s.sessionID, operationID: UUID())
        let reopened = try await openAndRender("retained-copy.pdf", f, service)
        XCTAssertFalse(reopened.dirty)
        try await service.close(session: reopened.sessionID, operationID: UUID())
    }

    func testMarkupAndDrawingIntentsReachRealClosedDecoder() throws {
        try assertIntendedCases(ReviewIntent.markupAndDrawing)
    }

    func testMeasurementIntentsReachRealClosedDecoder() throws {
        try assertIntendedCases(ReviewIntent.measurements)
    }

    func testCommentVisibilityFilterAndExportIntentsReachRealClosedDecoder() throws {
        // Listing/export remain at the admitted wire boundary until the host
        // exposes a public read-only integration API. Do not fake that service.
        try assertIntendedCases(ReviewIntent.comments)
    }

    func testStaticAssetVisualSignatureAndSelectedAttachmentIntentsReachRealClosedDecoder() throws {
        try assertIntendedCases(ReviewIntent.assets)
    }

    func testNestedMalformedReviewPayloadsOnlyAfterValidAdmission() throws {
        // Mandatory production positive before testing hostile payloads.
        let valid = try envelope(ReviewIntent.markupAndDrawing[0].command)
        _ = try admit(valid)
        let root = ["command", "review", "command", "addMarkup"]
        for path in [Array(root.prefix(2)), Array(root.prefix(3)), root, root + ["pageID"],
                     root + ["quads", "0", "lowerLeft"], root + ["color"]] {
            try XCTContext.runActivity(named: "N-CLOSED/" + path.joined(separator: "/")) { _ in
                let unknown = try changing(valid, at: path + ["unknownExecutionPolicy"], to: true)
                XCTAssertThrowsError(try admit(unknown))
            }
        }
        for (id, path, value) in [
            ("missing-subtype", root + ["subtype"], NSNull() as Any),
            ("empty-quads", root + ["quads"], [] as Any),
            ("collapsed-quad", root + ["quads", "0", "upperRight"], ["x": 40, "y": 180] as Any),
            ("null-author", root + ["author"], NSNull() as Any),
            ("unknown-subtype", root + ["subtype"], "futureMarkup" as Any)
        ] {
            try XCTContext.runActivity(named: "N-MARKUP/" + id) { _ in
                XCTAssertThrowsError(try admit(changing(valid, at: path, to: value)))
            }
        }
    }

    func testInvalidMeasurementUnitsScalesAndNonfiniteGeometryOnlyAfterValidAdmission() throws {
        let valid = try envelope(ReviewIntent.measurements[0].command)
        _ = try admit(valid) // mandatory production positive before any negatives
        let root = ["command", "review", "command", "measure"]
        for (id, path, value) in [
            ("zero-scale", root + ["calibration", "pointsPerUnit"], 0 as Any),
            ("negative-scale", root + ["calibration", "pointsPerUnit"], -72 as Any),
            ("empty-unit", root + ["calibration", "unit"], "" as Any),
            ("unknown-unit", root + ["calibration", "unit"], "parsecs" as Any),
            ("null-scale", root + ["calibration", "pointsPerUnit"], NSNull() as Any),
            ("degenerate-length", root + ["points"], [["x": 40, "y": 40], ["x": 40, "y": 40]] as Any)
        ] {
            try XCTContext.runActivity(named: "N-MEASURE/" + id) { _ in
                XCTAssertThrowsError(try admit(changing(valid, at: path, to: value)))
            }
        }
        // JSON cannot contain IEEE NaN literals. Use JSONDecoder's real string
        // conversion strategy; successful numeric conversion must still validate.
        for spelling in ["NaN", "+Infinity", "-Infinity"] {
            let decoder = JSONDecoder()
            decoder.nonConformingFloatDecodingStrategy = .convertFromString(
                positiveInfinity: "+Infinity", negativeInfinity: "-Infinity", nan: "NaN")
            let changed = try changing(valid, at: root + ["points", "0", "x"], to: spelling)
            XCTAssertThrowsError(try admit(changed, decoder: decoder), "N-NONFINITE/" + spelling)
            let scale = try changing(valid, at: root + ["calibration", "pointsPerUnit"], to: spelling)
            XCTAssertThrowsError(try admit(scale, decoder: decoder), "N-NONFINITE-SCALE/" + spelling)
        }
    }

    // All service resources and fixture bytes are cleaned on assertion/throw paths.
    private func fixtureService() async throws -> (T039ReviewFixture, ReaderDocumentService) {
        let f = try await T039ReviewFixture.make()
        addTeardownBlock { try await f.finish() }
        let service = try ReaderDocumentService(store: SessionStore(rootURL: f.url("store")),
            workspaceURL: f.url("store"), client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() } // LIFO: drain before cleanup
        return (f, service)
    }

    private func openAndRender(_ name: String, _ f: T039ReviewFixture,
                               _ service: ReaderDocumentService) async throws -> DocumentSession {
        let s = try await service.open(.init(id: UUID(), selectedURL: f.url(name), role: .sourceRead))
        XCTAssertEqual(s.pageIDs.count, 2)
        let revision = try XCTUnwrap(s.currentRevisionID)
        for ordinal in [0, 1] {
            let page = try await service.renderPage(session: s.sessionID, revision: revision,
                viewport: .init(pageID: s.pageIDs[ordinal], pixelWidth: 360, pixelHeight: 280))
            XCTAssertEqual(page.rgba.count, 360 * 280 * 4)
            XCTAssertNotEqual(page.rgba, Data(repeating: 255, count: page.rgba.count), "Actual readable pixels")
        }
        return s
    }

    private func assertIntendedCases(_ cases: [ReviewIntent]) throws {
        for c in cases {
            try XCTContext.runActivity(named: c.id) { activity in
                let object = try envelope(c.command)
                let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
                attachment.name = c.id + "-proposed-wire"; attachment.lifetime = .keepAlways
                activity.add(attachment)
                // Each positive reaches REAL production decode + validate. A
                // failed assertion does not imply any service/worker execution.
                XCTAssertNoThrow(try admit(object), "\(c.id): intended valid T040 admission")
            }
        }
    }

    private func envelope(_ command: [String: Any]) throws -> [String: Any] {
        let request = OperationRequest(operationID: UUID(), sessionID: SessionID(rawValue: UUID()),
            expectedRevisionID: RevisionID(rawValue: UUID()), command: .reader(command: .describe), idempotencyKey: UUID())
        let bytes = try JSONEncoder().encode(request)
        XCTAssertEqual(try JSONDecoder().decode(OperationRequest.self, from: bytes), request)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        object["command"] = ["review": ["command": command]] // ONLY replaced subtree
        return object
    }

    @discardableResult private func admit(_ object: [String: Any], decoder: JSONDecoder = JSONDecoder()) throws -> OperationRequest {
        let request = try decoder.decode(OperationRequest.self, from: JSONSerialization.data(withJSONObject: object))
        try request.validate()
        return request
    }

    private func changing(_ object: [String: Any], at path: [String], to value: Any) throws -> [String: Any] {
        func change(_ node: Any, _ keys: ArraySlice<String>) throws -> Any {
            guard let key = keys.first else { return value }
            if var array = node as? [Any], let index = Int(key) {
                guard array.indices.contains(index) else { throw T039ReviewFixture.Failure.fixture }
                array[index] = try change(array[index], keys.dropFirst()); return array
            }
            var dictionary = try XCTUnwrap(node as? [String: Any])
            if keys.count == 1 { dictionary[key] = value }
            else { dictionary[key] = try change(XCTUnwrap(dictionary[key]), keys.dropFirst()) }
            return dictionary
        }
        return try XCTUnwrap(change(object, path[...]) as? [String: Any])
    }
}

// T043 behavioral contracts, SOURCE ONLY / UNRUN. Use the ordinary host and
// signed worker; T039 decoder admission and open/render are separate positives.
// Scope sanity check: selected source, immutable private revisions and Save As
// NEW COPY only. No file/recovery infrastructure or new reply authoring.
@MainActor extension ReviewTests {
    func testT043NamedThreadFixturesOpenRenderAndRetainCanonicalBytes() async throws {
        for hidden in [false, true] {
            let h = try await t043Host(hiddenRoot: hidden)
            let bytes = try await t043Bytes(h, session: h.session)
            XCTAssertEqual(bytes, h.source)
            try await h.service.close(session: h.session.sessionID, operationID: UUID())
        }
    }

    func testT043ActualHostHideSelectedThreadRootPreservesReplyAndOriginal() async throws {
        try await t043Visibility(visible: false)
    }

    func testT043ActualHostShowSelectedThreadRootPreservesReplyAndOriginal() async throws {
        // Independently seeded hidden input: a failed Hide cannot mask Show.
        try await t043Visibility(visible: true)
    }

    func testT043ActualHostMixedShowRetainsAbsentReplyFlagsAndCommits() async throws {
        // Scope rechecked against the approved T043 original-graph contract:
        // test only, no file-handling/authority/editor expansion. SOURCE ONLY / UNRUN.
        let h = try await t043Host(hiddenRoot: true, omitReplyFlags: true), operationID = UUID()
        let before = try await T043ReviewOracle.read(h.source)
        let root = T043ReviewOracle.rootID.uuidString, reply = T043ReviewOracle.replyID.uuidString
        XCTAssertEqual(before.annotations[root]?["F"], "6")
        XCTAssertNil(before.annotations[reply]?["F"], "Already visible by the admitted absent-F default")
        let priorPixels = try await t043Pixels(h, session: h.session)
        // Expected first RED on the current candidate: host final readback
        // throws verificationFailed for the reply's absent F, before commit.
        let result = try await t043Mutation(h, command: .setVisibility(
            annotationIDs: [T043ReviewOracle.rootID, T043ReviewOracle.replyID], visible: true), operationID: operationID)
        let bytes = try await t043CommittedBytes(h, result: result, operationID: operationID)
        let after = try await T043ReviewOracle.read(bytes)
        var expected = before.annotations
        expected[root]?["F"] = "4"
        XCTAssertEqual(after.annotations, expected, "Only the hidden root's visibility bits change")
        XCTAssertEqual(after.annotations[reply], before.annotations[reply], "Keep reply flags absent, IRT, author, anchor and AP")
        // Pin actual key absence in the stored graph as well as CG readback.
        let syntax = try T035PDFSyntax(bytes), pages = try syntax.pageReferences()
        let items = try syntax.annotations(page: pages[1])
        let replies = try items.map { try syntax.dictionary($0) }.filter {
            $0[Data("NM".utf8)] == .string(Data(reply.utf8))
        }
        XCTAssertEqual(replies.count, 1)
        XCTAssertNil(try XCTUnwrap(replies.first)[Data("F".utf8)], "Show must not add an explicit reply flag")
        XCTAssertEqual(after.pages, before.pages)
        let pixels = try await t043Pixels(h, session: result.session)
        XCTAssertEqual(pixels[0], priorPixels[0])
        XCTAssertNotEqual(pixels[1], priorPixels[1], "The hidden root becomes visible on its actual page")
        // Also checks immutable original/base bytes, undo/redo, new-copy and reopen.
        try await t043HistoryAndNewCopy(h, result: result, bytes: bytes)
    }

    func testT043ActualHostDeleteParentWithSurvivingReplyRefusesWithoutCommit() async throws {
        let h = try await t043Host(), base = try XCTUnwrap(h.session.currentRevisionID)
        var refusal: OperationErrorCode?
        do {
            _ = try await h.service.review(session: h.session.sessionID, revision: base,
                command: .deleteAnnotations(annotationIDs: [T043ReviewOracle.rootID]), operationID: UUID())
        } catch { refusal = (error as? OperationError)?.code }
        XCTAssertEqual(refusal, .unsupportedContent, "Never delete a parent leaving its surviving reply dangling")
        let after = try await h.service.snapshot(session: h.session.sessionID)
        XCTAssertEqual(after, h.session, "Refusal must not commit, dirty the document or change history")
        let bytes = try await t043Bytes(h, session: after)
        XCTAssertEqual(bytes, h.source)
        XCTAssertEqual(try Data(contentsOf: h.fixture.url("t043-selected.pdf")), h.source)
        // At ab4cfaa selection refuses ALL deletes before worker dispatch. This
        // control alone cannot qualify thread-aware refusal; run the leaf positive.
    }

    func testT043ActualHostDeleteSelectedLeafPreservesParentAndOriginal() async throws {
        let h = try await t043Host(), operationID = UUID()
        let priorPixels = try await t043Pixels(h, session: h.session)
        let result = try await t043Mutation(h, command: .deleteAnnotations(annotationIDs: [T043ReviewOracle.replyID]),
            operationID: operationID)
        let bytes = try await t043CommittedBytes(h, result: result, operationID: operationID)
        let before = try await T043ReviewOracle.read(h.source), after = try await T043ReviewOracle.read(bytes)
        var expected = before.annotations
        let removed = try XCTUnwrap(expected.removeValue(forKey: T043ReviewOracle.replyID.uuidString))
        XCTAssertEqual(removed["IRT"], T043ReviewOracle.rootID.uuidString)
        XCTAssertEqual(after.annotations, expected, "Only the selected leaf disappears; parent and other annotations stay exact")
        XCTAssertEqual(after.pages, before.pages, "Page text, content streams and geometry stay unchanged")
        XCTAssertEqual(after.annotations[T043ReviewOracle.rootID.uuidString], before.annotations[T043ReviewOracle.rootID.uuidString])
        let pixels = try await t043Pixels(h, session: result.session)
        XCTAssertEqual(pixels[0], priorPixels[0], "Unselected page pixels stay exact")
        XCTAssertNotEqual(pixels[1], priorPixels[1], "The selected leaf must disappear from the actual second-page display")
        try await t043HistoryAndNewCopy(h, result: result, bytes: bytes)
    }

    private func t043Visibility(visible: Bool) async throws {
        let h = try await t043Host(hiddenRoot: visible), operationID = UUID()
        let priorPixels = try await t043Pixels(h, session: h.session)
        let result = try await t043Mutation(h,
            command: .setVisibility(annotationIDs: [T043ReviewOracle.rootID], visible: visible), operationID: operationID)
        let bytes = try await t043CommittedBytes(h, result: result, operationID: operationID)
        let before = try await T043ReviewOracle.read(h.source), after = try await T043ReviewOracle.read(bytes)
        let id = T043ReviewOracle.rootID.uuidString
        var oldRoot = try XCTUnwrap(before.annotations[id]), newRoot = try XCTUnwrap(after.annotations[id])
        let oldFlags = try XCTUnwrap(Int(try XCTUnwrap(oldRoot.removeValue(forKey: "F"))))
        let newFlags = try XCTUnwrap(Int(try XCTUnwrap(newRoot.removeValue(forKey: "F"))))
        // For the standard Text subtype, Invisible alone does not hide it.
        let visibilityBits = 2 | 32 // Hidden and NoView in the actual PDF /F.
        XCTAssertEqual(oldFlags, visible ? 6 : 4, "Fixture begins hidden or visible as intended")
        XCTAssertEqual(newFlags & visibilityBits == 0, visible, "Persisted PDF flags must agree with requested visibility")
        XCTAssertEqual(newFlags & ~visibilityBits, oldFlags & ~visibilityBits, "Keep Print and unrelated flags")
        XCTAssertEqual(newRoot, oldRoot, "Hide/show must retain Contents, author, dates, geometry and saved AP")
        var unselectedBefore = before.annotations, unselectedAfter = after.annotations
        unselectedBefore.removeValue(forKey: id); unselectedAfter.removeValue(forKey: id)
        XCTAssertEqual(unselectedAfter, unselectedBefore, "Keep the unselected reply's IRT, author, content and geometry")
        XCTAssertEqual(after.pages, before.pages)
        let pixels = try await t043Pixels(h, session: result.session)
        XCTAssertNotEqual(pixels[1], priorPixels[1], "Actual non-first-page display must change")
        XCTAssertEqual(pixels[0], priorPixels[0], "Unselected page pixels must remain identical")
        try await t043HistoryAndNewCopy(h, result: result, bytes: bytes)
    }

    private struct T043Host {
        let fixture: T039ReviewFixture
        let service: ReaderDocumentService
        let session: DocumentSession
        let source: Data
    }

    private func t043Host(hiddenRoot: Bool = false, omitReplyFlags: Bool = false) async throws -> T043Host {
        let (f, service) = try await fixtureService()
        let source = T043ReviewOracle.pdf(hiddenRoot: hiddenRoot, omitReplyFlags: omitReplyFlags), selected = f.url("t043-selected.pdf")
        try source.write(to: selected, options: .withoutOverwriting)
        addTeardownBlock { XCTAssertEqual(try Data(contentsOf: selected), source, "Selected original must remain byte-identical, even on throw") }
        // Calibrate against admitted T039: literal NM names, optional root
        // Hidden bit and optional absent reply F. Rebuild xrefs; no SDK writer.
        let baseline = try await T043ReviewOracle.read(T039ReviewFixture.pdf())
        var expected = baseline.annotations
        for (name, id) in T043ReviewOracle.names {
            var item = try XCTUnwrap(expected.removeValue(forKey: name))
            item["NM"] = id.uuidString
            if name == "thread-reply" { item["IRT"] = T043ReviewOracle.rootID.uuidString }
            if name == "thread-root", hiddenRoot { item["F"] = "6" }
            if name == "thread-reply", omitReplyFlags { item.removeValue(forKey: "F") }
            expected[id.uuidString] = item
        }
        let input = try await T043ReviewOracle.read(source)
        XCTAssertEqual(input.annotations, expected)
        XCTAssertEqual(input.pages, baseline.pages)
        let session = try await openAndRender("t043-selected.pdf", f, service)
        XCTAssertFalse(session.dirty)
        XCTAssertEqual(session.revisions.count, 1)
        let h = T043Host(fixture: f, service: service, session: session, source: source)
        let canonical = try await t043Bytes(h, session: session)
        XCTAssertEqual(canonical, source, "Open/render must admit these exact selected bytes")
        return h
    }

    private func t043Mutation(_ h: T043Host, command: ReviewCommand, operationID: UUID) async throws -> ReviewCommitResult {
        do {
            return try await h.service.review(session: h.session.sessionID,
                revision: XCTUnwrap(h.session.currentRevisionID), command: command, operationID: operationID)
        } catch {
            let receipt = XCTAttachment(string: "T043 actual host review refused: " + String(describing: (error as? OperationError)?.code))
            receipt.name = "T043-first-runtime-refusal"; receipt.lifetime = .keepAlways; add(receipt)
            let after = try await h.service.snapshot(session: h.session.sessionID)
            XCTAssertEqual(after, h.session)
            let canonical = try await t043Bytes(h, session: after)
            XCTAssertEqual(canonical, h.source)
            throw error // Behavioral RED, never a schema failure or expected-failure wrapper.
        }
    }

    private func t043Bytes(_ h: T043Host, session: DocumentSession) async throws -> Data {
        let revision = try XCTUnwrap(session.currentRevisionID)
        let view = try await h.service.presentationSnapshot(session: session.sessionID, revision: revision)
        let committed = try await h.service.store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: revision, operationID: UUID())
        defer { try? committed.handle.close() }
        let privateBytes = try FoundationStageHostIO.read(committed.handle, limit: committed.source.byteCount)
        XCTAssertEqual(privateBytes, view.readOnlyData, "Inspect actual canonical private bytes, not only a returned delta")
        XCTAssertEqual(committed.source.revision.revisionID, revision)
        return privateBytes
    }

    private func t043Pixels(_ h: T043Host, session: DocumentSession) async throws -> [Data] {
        let revision = try XCTUnwrap(session.currentRevisionID)
        var pixels = [Data]()
        for page in session.pageIDs {
            let render = try await h.service.renderPage(session: session.sessionID, revision: revision,
                viewport: .init(pageID: page, pixelWidth: 360, pixelHeight: 280))
            XCTAssertEqual(render.rgba.count, 360 * 280 * 4)
            pixels.append(render.rgba)
        }
        return pixels
    }

    private func t043CommittedBytes(_ h: T043Host, result: ReviewCommitResult, operationID: UUID) async throws -> Data {
        let base = try XCTUnwrap(h.session.currentRevisionID), revision = try XCTUnwrap(result.session.currentRevisionID)
        XCTAssertNotEqual(revision, base)
        XCTAssertEqual(result.delta.baseRevisionID, base)
        XCTAssertEqual(result.delta.newRevisionID, revision)
        XCTAssertEqual(result.delta.undoRevisionID, base)
        XCTAssertEqual(result.delta.affectedPageIDs, [h.session.pageIDs[1]], "Resolve named selection to the actual second page")
        XCTAssertTrue(result.delta.preservationReport.lost.isEmpty)
        XCTAssertEqual(result.session.sessionID, h.session.sessionID)
        XCTAssertEqual(result.session.pageIDs, h.session.pageIDs)
        XCTAssertTrue(result.session.dirty)
        XCTAssertEqual(result.session.revisions.count, h.session.revisions.count + 1)
        for old in h.session.revisions { XCTAssertEqual(result.session.revisions.first { $0.revisionID == old.revisionID }, old) }
        let committed = try XCTUnwrap(result.session.revisions.first { $0.revisionID == revision })
        XCTAssertEqual(committed.parentRevisionID, base)
        XCTAssertEqual(committed.triggeringOperationID, operationID)
        let actual = try await h.service.snapshot(session: h.session.sessionID)
        XCTAssertEqual(actual, result.session)
        let bytes = try await t043Bytes(h, session: actual)
        XCTAssertNotEqual(bytes, h.source)
        XCTAssertEqual(try Data(contentsOf: h.fixture.url("t043-selected.pdf")), h.source)
        return bytes
    }

    private func t043HistoryAndNewCopy(_ h: T043Host, result: ReviewCommitResult, bytes: Data) async throws {
        let base = try XCTUnwrap(h.session.currentRevisionID), revision = try XCTUnwrap(result.session.currentRevisionID)
        let undone = try await h.service.undo(session: h.session.sessionID, revision: revision, redo: false, operationID: UUID())
        XCTAssertEqual(undone.currentRevisionID, base)
        let oldBytes = try await t043Bytes(h, session: undone)
        XCTAssertEqual(oldBytes, h.source, "The earlier private revision must remain byte-identical")
        let redone = try await h.service.undo(session: h.session.sessionID, revision: base, redo: true, operationID: UUID())
        XCTAssertEqual(redone.currentRevisionID, revision)
        let newBytes = try await t043Bytes(h, session: redone)
        XCTAssertEqual(newBytes, bytes, "Redo reuses the immutable committed revision")
        let destination = h.fixture.url("t043-new-copy.pdf")
        _ = try await h.service.saveCopy(session: h.session.sessionID, revision: revision,
            selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        var collision: OperationErrorCode?
        do {
            _ = try await h.service.saveCopy(session: h.session.sessionID, revision: revision,
                selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
        } catch { collision = (error as? OperationError)?.code }
        XCTAssertEqual(collision, .nameCollision)
        XCTAssertEqual(try Data(contentsOf: destination), bytes)
        try await h.service.close(session: h.session.sessionID, operationID: UUID())
        let reopened = try await openAndRender("t043-new-copy.pdf", h.fixture, h.service)
        let reopenedBytes = try await t043Bytes(h, session: reopened)
        XCTAssertEqual(reopenedBytes, bytes, "Saved visibility/leaf removal must survive real worker reopen/render")
        XCTAssertFalse(reopened.dirty)
        XCTAssertEqual(try Data(contentsOf: h.fixture.url("t043-selected.pdf")), h.source)
        try await h.service.close(session: reopened.sessionID, operationID: UUID())
    }
}

// T043 contract-first behavioral RED: SOURCE ONLY / UNRUN. Scope rechecked:
// read-only list/filter and generated notes, existing selected new-copy output;
// no new access/recovery/structural work. The three mutation-entry failures are
// frozen at Documentation/Evidence/T043/list-export-boundary-red, not acceptance.
@MainActor extension ReviewTests {
    func testT043ActualHostReadOnlyCommentListHasLiteralOrderAnchorsAndFilters() async throws {
        let h = try await t043ReadOnlyHost()
        let revision = try XCTUnwrap(h.session.currentRevisionID)
        let cases: [(String?, String?, Bool, [Int])] = [
            (nil, nil, true, [0, 1, 2]), (nil, nil, false, [0, 2]),
            ("RETAINED REPLY", "zoë", true, [2]), ("CAFÉ", nil, false, [2]),
            (nil, "ALICE", true, [0]), ("root", "Hidden reviewer", true, [1]),
            ("root", "Hidden reviewer", false, []), ("reply", "Alice", true, []),
            ("absent", nil, true, [])
        ]
        for (query, author, includeHidden, indices) in cases {
            let result = try await t043ReadOnly(h) {
                try await h.service.listComments(session: h.session.sessionID, revision: revision,
                    filter: .init(query: query, author: author, includeHidden: includeHidden),
                    sort: .pageThenPositionThenID, operationID: UUID())
            }
            XCTAssertEqual(result.sessionID, h.session.sessionID)
            XCTAssertEqual(result.revisionID, revision)
            let expected = indices.map { T043CommentExportOracle.expected[$0] }
            XCTAssertEqual(result.entries.count, expected.count)
            for (entry, literal) in zip(result.entries, expected) {
                XCTAssertEqual(entry.comment.commentID.uuidString, literal.id)
                XCTAssertEqual(entry.comment.annotationID.uuidString, literal.id)
                XCTAssertEqual(entry.comment.sessionID, h.session.sessionID)
                XCTAssertEqual(entry.comment.revisionID, revision)
                XCTAssertEqual(entry.comment.pageID, h.session.pageIDs[1])
                XCTAssertEqual(entry.pageNumber, 2)
                XCTAssertEqual(entry.comment.author, literal.author)
                XCTAssertEqual(Array(entry.comment.text.utf16), Array(literal.text.utf16))
                XCTAssertEqual(entry.comment.parentCommentID?.uuidString, literal.parent)
                XCTAssertEqual(entry.bounds, literal.bounds)
                XCTAssertEqual(entry.visibility, literal.hidden ? .hidden : .visible)
                XCTAssertEqual(entry.comment.createdAt, ISO8601DateFormatter().date(from: "2026-11-15T08:00:00Z"))
                XCTAssertEqual(entry.comment.modifiedAt, ISO8601DateFormatter().date(from: "2026-11-15T09:00:00Z"))
            }
        }
    }

    func testT043ActualHostCommentListExportHasExactUTF8BytesAndNoOverwrite() async throws {
        let h = try await t043ReadOnlyHost()
        var allBytes: Data?
        for (name, includeHidden) in [("t043-comments-all.jsonl", true),
                                      ("t043-comments-repeat.jsonl", true),
                                      ("t043-comments-visible.jsonl", false)] {
            let operationID = UUID(), destination = h.fixture.url(name)
            let receipt = try await t043ReadOnly(h, newOutputs: [name]) {
                try await h.service.exportComments(session: h.session.sessionID,
                    revision: XCTUnwrap(h.session.currentRevisionID), format: .list,
                    includeHidden: includeHidden, sort: .pageThenPositionThenID,
                    selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: operationID)
            }
            let bytes = try Data(contentsOf: destination)
            XCTAssertEqual(bytes, Data((includeHidden ? T043CommentExportOracle.allList : T043CommentExportOracle.visibleList).utf8),
                "Literal UTF-8 JSONL oracle; never encode the returned list to manufacture expected bytes")
            try T043CommentExportOracle.requireTypedList(bytes, includeHidden: includeHidden)
            t043Receipt(receipt, operationID: operationID, bytes: bytes)
            if includeHidden {
                if let allBytes { XCTAssertEqual(bytes, allBytes, "Operation/destination UUIDs cannot change serialization") }
                else { allBytes = bytes }
            }
            try await t043ExportCollisions(h, format: .list, includeHidden: includeHidden, published: destination)
        }
    }

    func testT043ActualHostPDFNotesExportHasReadableOrderedNotesAndNoOverwrite() async throws {
        let h = try await t043ReadOnlyHost()
        let operationID = UUID(), destination = h.fixture.url("t043-notes.pdf")
        let receipt = try await t043ReadOnly(h, newOutputs: ["t043-notes.pdf"]) {
            try await h.service.exportComments(session: h.session.sessionID,
                revision: XCTUnwrap(h.session.currentRevisionID), format: .pdfNotes,
                includeHidden: false, sort: .pageThenPositionThenID,
                selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: operationID)
        }
        let bytes = try Data(contentsOf: destination)
        XCTAssertNotEqual(bytes, h.source, "A notes presentation is a newly generated document")
        t043Receipt(receipt, operationID: operationID, bytes: bytes)
        try await T043CommentExportOracle.requireNotes(bytes)
        try await t043ExportCollisions(h, format: .pdfNotes, includeHidden: false, published: destination)
    }

    private func t043ReadOnlyHost() async throws -> T043Host {
        let (f, service) = try await fixtureService()
        // Reuse the owned classic-xref writer/thread/APs. Change dictionaries
        // only, so xrefs are rebuilt and original content/AP stream lengths hold.
        // Reverse Annots order to distinguish source traversal from requested sort.
        let replacements = T043ReviewOracle.names.map { ("/NM (\($0.0))", "/NM (\($0.1.uuidString))") } + [
            ("/Annots [8 0 R 9 0 R 10 0 R 11 0 R]", "/Annots [11 0 R 10 0 R 9 0 R 8 0 R]"),
            ("/F 4 /AP << /N 14 0 R", "/F 6 /AP << /N 14 0 R"),
            ("/Contents (retained highlight) /T (Synthetic reviewer)", "/Contents (retained highlight) /T (Alice)"),
            ("/Contents (retained root) /T (Synthetic reviewer)", "/Contents (retained root) /T (Hidden reviewer)"),
            ("/Contents (retained reply) /T (Synthetic reviewer)",
             "/Contents <FEFF00720065007400610069006E006500640020007200650070006C007900202013002000630061006600E9> /T <FEFF005A006F00EB>")
        ]
        let source = T039ReviewFixture.pdf(replacements: replacements), selected = f.url("t043-selected.pdf")
        try source.write(to: selected, options: .withoutOverwriting)
        addTeardownBlock { XCTAssertEqual(try Data(contentsOf: selected), source) }
        let evidence = try await T043ReviewOracle.read(source)
        for literal in T043CommentExportOracle.expected {
            let item = try XCTUnwrap(evidence.annotations[literal.id])
            XCTAssertEqual(item["Contents"], literal.text); XCTAssertEqual(item["T"], literal.author)
            XCTAssertEqual(item["F"], literal.hidden ? "6" : "4")
            XCTAssertEqual(item["IRT"], literal.parent)
        }
        XCTAssertNil(evidence.annotations["00000000-0000-0000-0000-000000004309"]?["Contents"])
        let session = try await openAndRender("t043-selected.pdf", f, service)
        let h = T043Host(fixture: f, service: service, session: session, source: source)
        XCTAssertFalse(session.dirty); XCTAssertEqual(session.revisions.count, 1)
        let canonical = try await t043Bytes(h, session: session)
        XCTAssertEqual(canonical, source)
        return h
    }

    private func t043ReadOnly<T: Sendable>(_ h: T043Host, newOutputs: Set<String> = [],
                                          operation: @MainActor () async throws -> T) async throws -> T {
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: h.fixture.root.path))
        XCTAssertTrue(before.isDisjoint(with: newOutputs), "Positive exports require a newly chosen destination")
        var existingFiles = [String: Data]()
        for name in before {
            let url = h.fixture.url(name)
            if try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
                existingFiles[name] = try Data(contentsOf: url)
            }
        }
        let outcome: Result<T, any Error>
        do { outcome = .success(try await operation()) } catch { outcome = .failure(error) }
        let after = try await h.service.snapshot(session: h.session.sessionID)
        XCTAssertEqual(after, h.session, "No current/saved revision, dirty, history or permission changes, even on refusal")
        let canonical = try await t043Bytes(h, session: after)
        XCTAssertEqual(canonical, h.source)
        XCTAssertEqual(try Data(contentsOf: h.fixture.url("t043-selected.pdf")), h.source)
        for (name, original) in existingFiles { XCTAssertEqual(try Data(contentsOf: h.fixture.url(name)), original) }
        let added: Set<String>
        switch outcome { case .success: added = newOutputs; case .failure: added = [] }
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: h.fixture.root.path)), before.union(added),
            "Only explicitly selected new public outputs may appear in this owned fixture directory")
        XCTAssertNil(h.service.publicationRequiringInspection)
        return try outcome.get() // unsupportedContent remains behavioral RED, never expected failure.
    }

    private func t043Receipt(_ receipt: OutputPublicationReceipt, operationID: UUID, bytes: Data) {
        XCTAssertEqual(receipt.transactionID, operationID)
        XCTAssertEqual(receipt.byteCount, Int64(bytes.count))
        XCTAssertEqual(receipt.outputSHA256, FoundationStageHostIO.hash(bytes))
        XCTAssertNil(receipt.backupURL)
    }

    private func t043ExportCollisions(_ h: T043Host, format: ReviewExportFormat,
                                      includeHidden: Bool, published: URL) async throws {
        for destination in [published, h.fixture.url("collision.pdf"), h.fixture.url("t043-selected.pdf")] {
            let original = try Data(contentsOf: destination)
            var refusal: OperationErrorCode?
            do {
                _ = try await t043ReadOnly(h) {
                    try await h.service.exportComments(session: h.session.sessionID,
                        revision: XCTUnwrap(h.session.currentRevisionID), format: format,
                        includeHidden: includeHidden, sort: .pageThenPositionThenID,
                        selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
                }
            } catch { refusal = (error as? OperationError)?.code }
            XCTAssertEqual(refusal, .nameCollision)
            XCTAssertEqual(try Data(contentsOf: destination), original)
        }
    }
}

/// Independent literal/test-only consumers; no production filter/serializer,
/// worker substitute or publisher substitute supplies these expected values.
nonisolated private enum T043CommentExportOracle {
    struct Expected: Sendable {
        let id: String, author: String, text: String
        let bounds: PDFRect
        let hidden: Bool
        let parent: String?
    }
    static let expected: [Expected] = [
        .init(id: "00000000-0000-0000-0000-000000004308", author: "Alice", text: "retained highlight",
              bounds: .init(x: 40, y: 180, width: 100, height: 20), hidden: false, parent: nil),
        .init(id: "00000000-0000-0000-0000-000000004310", author: "Hidden reviewer", text: "retained root",
              bounds: .init(x: 160, y: 240, width: 20, height: 20), hidden: true, parent: nil),
        .init(id: "00000000-0000-0000-0000-000000004311", author: "Zoë", text: "retained reply – café",
              bounds: .init(x: 190, y: 240, width: 20, height: 20), hidden: false,
              parent: "00000000-0000-0000-0000-000000004310")
    ]
    static let allList = #"""
    {"schema":"ldupdf.review.comments","version":1}
    {"anchor":{"height":20,"width":100,"x":40,"y":180},"annotationID":"00000000-0000-0000-0000-000000004308","author":"Alice","commentID":"00000000-0000-0000-0000-000000004308","hidden":false,"page":2,"parentCommentID":null,"text":"retained highlight"}
    {"anchor":{"height":20,"width":20,"x":160,"y":240},"annotationID":"00000000-0000-0000-0000-000000004310","author":"Hidden reviewer","commentID":"00000000-0000-0000-0000-000000004310","hidden":true,"page":2,"parentCommentID":null,"text":"retained root"}
    {"anchor":{"height":20,"width":20,"x":190,"y":240},"annotationID":"00000000-0000-0000-0000-000000004311","author":"Zoë","commentID":"00000000-0000-0000-0000-000000004311","hidden":false,"page":2,"parentCommentID":"00000000-0000-0000-0000-000000004310","text":"retained reply – café"}
    """# + "\n"
    static let visibleList = #"""
    {"schema":"ldupdf.review.comments","version":1}
    {"anchor":{"height":20,"width":100,"x":40,"y":180},"annotationID":"00000000-0000-0000-0000-000000004308","author":"Alice","commentID":"00000000-0000-0000-0000-000000004308","hidden":false,"page":2,"parentCommentID":null,"text":"retained highlight"}
    {"anchor":{"height":20,"width":20,"x":190,"y":240},"annotationID":"00000000-0000-0000-0000-000000004311","author":"Zoë","commentID":"00000000-0000-0000-0000-000000004311","hidden":false,"page":2,"parentCommentID":"00000000-0000-0000-0000-000000004310","text":"retained reply – café"}
    """# + "\n"

    private struct Header: Decodable { let schema: String; let version: Int }
    private struct Record: Decodable {
        struct Anchor: Decodable { let height, width, x, y: Double }
        let anchor: Anchor
        let annotationID, commentID: UUID
        let author: String?
        let hidden: Bool
        let page: Int
        let parentCommentID: UUID?
        let text: String
    }
    static func requireTypedList(_ bytes: Data, includeHidden: Bool) throws {
        let lines = try XCTUnwrap(String(data: bytes, encoding: .utf8)).split(separator: "\n")
        let decoder = JSONDecoder()
        let header = try decoder.decode(Header.self, from: Data(try XCTUnwrap(lines.first).utf8))
        XCTAssertEqual(header.schema, "ldupdf.review.comments"); XCTAssertEqual(header.version, 1)
        let records = try lines.dropFirst().map { try decoder.decode(Record.self, from: Data($0.utf8)) }
        let literals = includeHidden ? expected : [expected[0], expected[2]]
        XCTAssertEqual(records.count, literals.count)
        for (record, literal) in zip(records, literals) {
            XCTAssertEqual(record.commentID.uuidString, literal.id); XCTAssertEqual(record.annotationID.uuidString, literal.id)
            XCTAssertEqual(record.page, 2); XCTAssertEqual(record.author, literal.author)
            XCTAssertEqual(Array(record.text.utf16), Array(literal.text.utf16))
            XCTAssertEqual(record.hidden, literal.hidden); XCTAssertEqual(record.parentCommentID?.uuidString, literal.parent)
            XCTAssertEqual([record.anchor.x, record.anchor.y, record.anchor.width, record.anchor.height],
                           [literal.bounds.x, literal.bounds.y, literal.bounds.width, literal.bounds.height])
        }
    }

    @concurrent static func requireNotes(_ bytes: Data) async throws {
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let pdf = try XCTUnwrap(CGPDFDocument(provider))
        // This small two-comment fixture fits on one presentation page. The
        // original has two cropped/rotated pages; those are not notes output.
        XCTAssertEqual(document.pageCount, 1); XCTAssertEqual(pdf.numberOfPages, 1)
        let page = try XCTUnwrap(document.page(at: 0)), cgPage = try XCTUnwrap(pdf.page(at: 1))
        XCTAssertTrue(page.annotations.isEmpty); XCTAssertFalse(document.isEncrypted)
        let text = try XCTUnwrap(page.string)
        let lines = text.split(separator: "\n").map(String.init)
        let literal = ["LDUPdf review notes",
            "Comment: 00000000-0000-0000-0000-000000004308", "Page: 2", "Author: Alice",
            "Anchor: [40, 180, 100, 20]", "retained highlight",
            "Comment: 00000000-0000-0000-0000-000000004311", "Page: 2", "Author: Zoë",
            "Anchor: [190, 240, 20, 20]", "Parent: 00000000-0000-0000-0000-000000004310",
            "retained reply – café"]
        XCTAssertEqual(lines, literal, "Literal extraction/order/author/source anchors; no hidden root or source-page text")
        // Independently draw the real CGPDF page in each extracted line's
        // region. Text extraction alone could admit invisible/off-page notes;
        // an unrelated black source-page mark cannot satisfy these regions.
        let wholeText = text as NSString
        var search = NSRange(location: 0, length: wholeText.length)
        for line in literal {
            let range = wholeText.range(of: line, options: [], range: search)
            guard range.location != NSNotFound else { throw T039ReviewFixture.Failure.preservation }
            let selection = try XCTUnwrap(page.selection(for: range))
            let bounds = selection.bounds(for: page).integral
            XCTAssertFalse(bounds.isEmpty); XCTAssertTrue(page.bounds(for: .mediaBox).contains(bounds))
            guard bounds.width > 0, bounds.height > 0, bounds.width <= 2048, bounds.height <= 256 else {
                throw T039ReviewFixture.Failure.preservation
            }
            let width = Int(bounds.width), height = Int(bounds.height)
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.translateBy(x: -bounds.minX, y: -bounds.minY); context.drawPDFPage(cgPage)
            let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
            let ink = (0..<(width * height)).filter { index in
                pixels[index * 4] < 240 && pixels[index * 4 + 1] < 240 && pixels[index * 4 + 2] < 240
            }.count
            XCTAssertGreaterThan(ink, 0, "Actual rendered ink for " + line)
            let end = NSMaxRange(range); search = NSRange(location: end, length: wholeText.length - end)
        }
    }
}

nonisolated private enum T043ReviewOracle {
    static let rootID = UUID(uuidString: "00000000-0000-0000-0000-000000004310")!
    static let replyID = UUID(uuidString: "00000000-0000-0000-0000-000000004311")!
    static let names: [(String, UUID)] = [
        ("markup", UUID(uuidString: "00000000-0000-0000-0000-000000004308")!),
        ("ink", UUID(uuidString: "00000000-0000-0000-0000-000000004309")!),
        ("thread-root", rootID), ("thread-reply", replyID)
    ]
    static func pdf(hiddenRoot: Bool, omitReplyFlags: Bool = false) -> Data {
        var replacements = names.map { ("/NM (\($0.0))", "/NM (\($0.1.uuidString))") }
        if hiddenRoot { replacements.append(("/F 4 /AP << /N 14 0 R", "/F 6 /AP << /N 14 0 R")) }
        if omitReplyFlags { replacements.append(("/F 4 /AP << /N 15 0 R", "/AP << /N 15 0 R")) }
        return T039ReviewFixture.pdf(replacements: replacements)
    }
    struct Evidence: Sendable {
        let annotations: [String: [String: String]]
        let pages: [[String: String]]
    }
    @concurrent static func read(_ bytes: Data) async throws -> Evidence {
        var annotations = try T039ReviewFixture.inspect(bytes)
        annotations.removeValue(forKey: "page")
        guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider),
              pdf.numberOfPages == 2, let document = PDFDocument(data: bytes) else { throw T039ReviewFixture.Failure.fixture }
        guard let selectedPage = pdf.page(at: 2)?.dictionary,
              let list = T039ReviewFixture.array(selectedPage, "Annots") else { throw T039ReviewFixture.Failure.fixture }
        var named = [String: CGPDFDictionaryRef]()
        for index in 0..<CGPDFArrayGetCount(list) {
            var annotation: CGPDFDictionaryRef?, owner: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(list, index, &annotation), let annotation,
                  let id = T039ReviewFixture.string(annotation, "NM"), named[id] == nil,
                  CGPDFDictionaryGetDictionary(annotation, "P", &owner), owner == selectedPage else {
                throw T039ReviewFixture.Failure.preservation
            }
            named[id] = annotation
        }
        for annotation in named.values {
            var object: CGPDFObjectRef?, parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetObject(annotation, "IRT", &object) {
                guard CGPDFDictionaryGetDictionary(annotation, "IRT", &parent), let parent,
                      let id = T039ReviewFixture.string(parent, "NM"), named[id] == parent else {
                    throw T039ReviewFixture.Failure.preservation
                }
            }
        }
        var sharedFont: CGPDFDictionaryRef?
        let pages = try (1...2).map { ordinal -> [String: String] in
            guard let page = pdf.page(at: ordinal), let dictionary = page.dictionary else { throw T039ReviewFixture.Failure.fixture }
            if ordinal == 1, document.page(at: 0)?.annotations.isEmpty != true { throw T039ReviewFixture.Failure.preservation }
            // Independently pin the complete, deliberately tiny T039 resource
            // graph, including its cross-page shared font. Selected-page pixel
            // inequality alone would miss an unrelated font/resource mutation.
            var resources: CGPDFDictionaryRef?, fonts: CGPDFDictionaryRef?, font: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
                  CGPDFDictionaryGetCount(resources) == 1,
                  CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts, CGPDFDictionaryGetCount(fonts) == 1,
                  CGPDFDictionaryGetDictionary(fonts, "F1", &font), let font, CGPDFDictionaryGetCount(font) == 3,
                  T039ReviewFixture.name(font, "Type") == "Font", T039ReviewFixture.name(font, "Subtype") == "Type1",
                  T039ReviewFixture.name(font, "BaseFont") == "Helvetica",
                  sharedFont == nil || sharedFont == font else { throw T039ReviewFixture.Failure.preservation }
            sharedFont = font
            // T039 has one content stream per page; fail closed if it changes
            // shape. Compare independently decoded bytes, text and both boxes.
            var stream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
            guard CGPDFDictionaryGetStream(dictionary, "Contents", &stream), let stream,
                  let content = CGPDFStreamCopyData(stream, &format) else { throw T039ReviewFixture.Failure.fixture }
            return ["content": (content as Data).base64EncodedString(),
                "text": document.page(at: ordinal - 1)?.string ?? "",
                "media": String(describing: page.getBoxRect(.mediaBox)),
                "crop": String(describing: page.getBoxRect(.cropBox)), "rotation": String(page.rotationAngle)]
        }
        return Evidence(annotations: annotations, pages: pages)
    }
}

/// JSON-only proposed closed taxonomy. Expected measurements below are literal
/// oracles in UI assertions, never a fake Measurement.validate implementation.
@MainActor private struct ReviewIntent {
    let id: String
    let command: [String: Any]
    static let page: [String: Any] = ["rawValue": "00000000-0000-0000-0000-000000000002"]
    static let annotation = "00000000-0000-0000-0000-000000000039"
    static let quad: [String: Any] = ["lowerLeft": ["x": 40, "y": 180], "lowerRight": ["x": 140, "y": 180],
        "upperRight": ["x": 140, "y": 200], "upperLeft": ["x": 40, "y": 200]]
    static let rect: [String: Any] = ["x": 40, "y": 40, "width": 100, "height": 40]
    static let color: [String: Any] = ["red": 1, "green": 0.8, "blue": 0, "alpha": 1]
    static let stroke = [["x": 40, "y": 100], ["x": 80, "y": 120], ["x": 140, "y": 100]]
    static func intent(_ id: String, _ tag: String, _ payload: [String: Any]) -> Self {
        Self(id: id, command: [tag: payload])
    }
    static var markupAndDrawing: [Self] {
        var cases = [Self]()
        for type in ["highlight", "underline", "squiggle", "strikeout"] {
            cases.append(intent("M-" + type, "addMarkup", ["pageID": page, "annotationID": annotation,
                "subtype": type, "quads": [quad], "color": color, "author": "Synthetic reviewer"]))
        }
        for type in ["note", "freeText", "textBox", "callout"] {
            var p: [String: Any] = ["pageID": page, "annotationID": annotation, "subtype": type,
                "bounds": rect, "contents": "Review this detail", "author": "Synthetic reviewer"]
            if type == "callout" { p["calloutPoints"] = [["x": 40, "y": 40], ["x": 25, "y": 30]] }
            cases.append(intent("D-" + type, "addComment", p))
        }
        cases.append(intent("D-ink", "addInk", ["pageID": page, "annotationID": annotation,
            "strokes": [stroke], "width": 2, "color": color, "author": "Synthetic reviewer"]))
        cases.append(intent("D-ink-only-erase", "eraseInk", ["pageID": page,
            "annotationIDs": [annotation], "path": stroke, "radius": 3]))
        for type in ["line", "arrow", "rectangle", "ellipse", "polygon", "polyline"] {
            cases.append(intent("D-" + type, "addShape", ["pageID": page, "annotationID": annotation,
                "kind": type, "points": [["x": 40, "y": 40], ["x": 140, "y": 40], ["x": 140, "y": 80]],
                "color": color, "width": 2]))
        }
        return cases
    }
    static var measurements: [Self] {
        [intent("ME-length-2in", "measure", ["pageID": page, "annotationID": annotation, "kind": "length",
            "calibration": ["unit": "in", "pointsPerUnit": 72], "points": [["x": 40, "y": 40], ["x": 184, "y": 40]]]),
         intent("ME-area-2in2", "measure", ["pageID": page, "annotationID": annotation, "kind": "area",
            "calibration": ["unit": "in", "pointsPerUnit": 72],
            "points": [["x": 40, "y": 40], ["x": 184, "y": 40], ["x": 184, "y": 112], ["x": 40, "y": 112]]]),
         intent("ME-perimeter-6in", "measure", ["pageID": page, "annotationID": annotation, "kind": "perimeter",
            "calibration": ["unit": "in", "pointsPerUnit": 72],
            "points": [["x": 40, "y": 40], ["x": 184, "y": 40], ["x": 184, "y": 112], ["x": 40, "y": 112]]])]
    }
    static var comments: [Self] {
        [intent("C-hide-nondestructive", "setVisibility", ["annotationIDs": [annotation], "visible": false]),
         intent("C-show-nondestructive", "setVisibility", ["annotationIDs": [annotation], "visible": true]),
         intent("C-find-filter", "listComments", ["filter": ["query": "retained", "author": "Synthetic reviewer", "includeHidden": true],
            "sort": "pageThenPositionThenID"]),
         intent("C-list-export", "exportComments", ["format": "list", "includeHidden": true, "sort": "pageThenPositionThenID"]),
         intent("C-PDF-notes-export", "exportComments", ["format": "pdfNotes", "includeHidden": true, "sort": "pageThenPositionThenID"]),
         intent("C-delete-selected", "deleteAnnotations", ["annotationIDs": [annotation]])]
        // Intentionally NO createReply command. Existing IRT graph is a fixture.
    }
    static var assets: [Self] {
        [intent("A-sticker-static", "placeAsset", ["pageID": page, "annotationID": annotation, "bounds": rect,
            "kind": "sticker", "bundledAssetID": "review.sticker.star"]),
         intent("A-stamp-static", "placeAsset", ["pageID": page, "annotationID": annotation, "bounds": rect,
            "kind": "stamp", "bundledAssetID": "review.stamp.approved"]),
         intent("A-signature-typed-visual", "placeVisualSignature", ["pageID": page, "annotationID": annotation,
            "bounds": rect, "mark": ["typed": ["text": "Synthetic signer", "fontName": "Helvetica"]]]),
         intent("A-signature-drawn-visual", "placeVisualSignature", ["pageID": page, "annotationID": annotation,
            "bounds": rect, "mark": ["drawn": ["strokes": [stroke]]]]),
         intent("A-selected-attachment", "addAttachment", ["pageID": page, "annotationID": annotation, "bounds": rect,
            "resourceID": "00000000-0000-0000-0000-000000000040", "fileName": "selected-note.txt"])]
        // Asset IDs are proposed fixture intents; not proof of bundled/licensed assets.
    }
}

// Identical fixture/oracle body in unit and UI test targets; never production.
nonisolated struct T039ReviewFixture: Sendable {
    let root: URL
    let originals: [String: Data]
    enum Failure: Error { case fixture, changedOriginal, preservation }
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }

    @concurrent static func make() async throws -> Self {
        guard let physical = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw Failure.fixture }
        defer { free(physical) }
        let root = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent("T039-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let files = ["review.pdf": pdf(), "invisible-import.pdf": pdf(importFlags: 1),
                "unsupported.pdf": pdf(importFlags: 4), "collision.pdf": pdf(),
                "selected-note.txt": Data("T039 explicitly selected inert attachment\n".utf8)]
            for (name, data) in files { try data.write(to: root.appendingPathComponent(name), options: .withoutOverwriting) }
            return Self(root: root, originals: files)
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    @concurrent func read(_ name: String) async throws -> Data { try Data(contentsOf: url(name)) }
    @concurrent func auditInputs() async throws {
        try Self.requireInput(originals["review.pdf"]!, imported: false)
        try Self.requireInput(originals["invisible-import.pdf"]!, imported: true)
        // The visible unknown/no-AP negative must remain a real imported object.
        let evidence = try Self.inspect(originals["unsupported.pdf"]!)
        guard evidence["imported"]?["Subtype"] == "T039Unknown",
              evidence["imported"]?["F"] == "4", evidence["imported"]?["AP"] == nil else { throw Failure.fixture }
    }
    @concurrent func rejectsMutation(_ old: String, _ new: String) async throws -> Bool {
        // Rebuild xref/lengths; never calibrate loss with accidentally malformed PDFs.
        let bytes = Self.pdf(replacing: (old, new))
        do { try Self.requireInput(bytes, imported: false); return false }
        catch { return true }
    }
    @concurrent func checkPreservedCopy(_ name: String, source: String) async throws {
        let bytes = try Data(contentsOf: url(name)), before = originals[source]!
        guard try Self.inspect(bytes) == Self.inspect(before) else { throw Failure.preservation }
        try Self.requireInput(bytes, imported: source == "invisible-import.pdf")
    }
    @concurrent func finish() async throws {
        var failure: (any Error)?
        for (name, expected) in originals {
            do { guard try Data(contentsOf: url(name)) == expected else { throw Failure.changedOriginal } }
            catch { failure = error }
        }
        do { try FileManager.default.removeItem(at: root) } catch { failure = error }
        if let failure { throw failure }
    }

    /// Literal classic-xref PDFs; no PDFKit writer defaults or external assets.
    static func pdf(importFlags: Int? = nil, replacing: (String, String)? = nil,
                    replacements: [(String, String)] = []) -> Data {
        let yellow = "q\n1 1 0 rg\n0 0 100 20 re f\nQ\n"
        let ink = "q\n0 0 1 RG\n2 w\n0 0 m 40 20 l 100 0 l S\n0 20 m 100 40 l S\nQ\n"
        let note = "q\n0 1 1 rg\n0 0 20 20 re f\nQ\n"
        func form(_ payload: String, _ box: String) -> String {
            stream(payload, extra: "/Type /XObject /Subtype /Form /FormType 1 /BBox [\(box)] /Matrix [1 0 0 1 0 0] /Resources << >>")
        }
        let metadata = "/T (Synthetic reviewer) /M (D:20261115090000Z) /CreationDate (D:20261115080000Z) /F 4"
        var values = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [10 20 290 380] /Rotate 90 /Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R /Annots [8 0 R 9 0 R 10 0 R 11 0 R\(importFlags == nil ? "" : " 16 0 R")] >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            stream("BT /F1 14 Tf 30 330 Td (T039 untouched page) Tj ET\n"),
            stream("BT /F1 14 Tf 40 190 Td (T039 anchor text) Tj ET\n0 0 0 rg 220 60 20 20 re f\n"),
            "<< /Type /Annot /Subtype /Highlight /P 4 0 R /NM (markup) /Rect [40 180 140 200] /QuadPoints [40 200 140 200 40 180 140 180] /C [1 1 0] /Contents (retained highlight) \(metadata) /AP << /N 12 0 R >> >>",
            "<< /Type /Annot /Subtype /Ink /P 4 0 R /NM (ink) /Rect [40 100 140 140] /InkList [[40 100 80 120 140 100] [40 120 140 140]] /C [0 0 1] /BS << /W 2 /S /S >> \(metadata) /AP << /N 13 0 R >> >>",
            "<< /Type /Annot /Subtype /Text /P 4 0 R /NM (thread-root) /Rect [160 240 180 260] /Contents (retained root) \(metadata) /AP << /N 14 0 R >> >>",
            "<< /Type /Annot /Subtype /Text /P 4 0 R /NM (thread-reply) /Rect [190 240 210 260] /IRT 10 0 R /RT /R /Contents (retained reply) \(metadata) /AP << /N 15 0 R >> >>",
            form(yellow, "0 0 100 20"), form(ink, "0 0 100 40"), form(note, "0 0 20 20"), form(note, "0 0 20 20")
        ]
        if let importFlags {
            values.append("<< /Type /Annot /Subtype /T039Unknown /P 4 0 R /NM (imported) /Rect [220 280 240 300] /F \(importFlags) /Contents (unsupported canary) /T (Imported author) >>")
        }
        if let (old, new) = replacing { values = values.map { $0.replacingOccurrences(of: old, with: new) } }
        // Test-owned T043 variants retain valid stream lengths and rebuilt xrefs.
        for (old, new) in replacements { values = values.map { $0.replacingOccurrences(of: old, with: new) } }
        var data = Data("%PDF-1.4\n".utf8), offsets = [0]
        for (index, value) in values.enumerated() {
            offsets.append(data.count); data.append(Data("\(index + 1) 0 obj\n\(value)\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 \(values.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(values.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
    private static func stream(_ payload: String, extra: String = "") -> String {
        "<< /Length \(payload.utf8.count) \(extra) >>\nstream\n\(payload)endstream"
    }

    /// Independent PDFKit geometry/text and CG object/stream inspection. Native
    /// objects remain inside the caller's concurrent helper; only values escape.
    static func requireInput(_ bytes: Data, imported: Bool) throws {
        guard let doc = PDFDocument(data: bytes), doc.pageCount == 2,
              doc.page(at: 0)?.string?.contains("T039 untouched page") == true,
              let p = doc.page(at: 1), p.rotation == 90,
              p.bounds(for: .cropBox) == CGRect(x: 10, y: 20, width: 280, height: 360),
              p.annotations.count == (imported ? 5 : 4) else { throw Failure.fixture }
        let e = try inspect(bytes)
        guard e["page"]?["crop"] == "10,20,290,380", e["page"]?["rotate"] == "90",
              e["markup"]?["QuadPoints"] == "40,200,140,200,40,180,140,180",
              e["markup"]?["AP"] == "q\n1 1 0 rg\n0 0 100 20 re f\nQ\n",
              e["markup"]?["BBox"] == "0,0,100,20",
              e["ink"]?["InkList"] == "40,100,80,120,140,100;40,120,140,140",
              e["thread-reply"]?["IRT"] == "thread-root", e["thread-root"]?["IRT"] == nil,
              e["thread-reply"]?["RT"] == "R" else { throw Failure.fixture }
        for id in ["markup", "ink", "thread-root", "thread-reply"] {
            guard e[id]?["T"] == "Synthetic reviewer", e[id]?["M"] == "D:20261115090000Z",
                  e[id]?["CreationDate"] == "D:20261115080000Z", e[id]?["Matrix"] == "1,0,0,1,0,0",
                  e[id]?["Resources"] == "0", e[id]?["AP"]?.isEmpty == false else { throw Failure.fixture }
        }
        if imported {
            guard e["imported"]?["F"] == "1", e["imported"]?["Contents"] == "unsupported canary" else { throw Failure.fixture }
        }
    }

    static func inspect(_ bytes: Data) throws -> [String: [String: String]] {
        guard let provider = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(provider),
              pdf.numberOfPages == 2, let page = pdf.page(at: 2), let dictionary = page.dictionary,
              let annotations = array(dictionary, "Annots") else { throw Failure.fixture }
        var result = ["page": ["crop": try numbers(array(dictionary, "CropBox")), "rotate": String(page.rotationAngle),
            "media": "\(page.getBoxRect(.mediaBox))"]]
        for index in 0..<CGPDFArrayGetCount(annotations) {
            var ref: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(annotations, index, &ref), let a = ref, let id = string(a, "NM"),
                  result[id] == nil else { throw Failure.fixture }
            var e = [String: String]()
            for key in ["NM", "Contents", "T", "M", "CreationDate"] { e[key] = string(a, key) }
            for key in ["Subtype", "RT"] { e[key] = name(a, key) }
            for key in ["Rect", "QuadPoints", "C", "L", "CL", "Vertices", "RD"] {
                if let value = array(a, key) { e[key] = try numbers(value) }
            }
            if let ends = array(a, "LE") {
                var names = [String]()
                for i in 0..<CGPDFArrayGetCount(ends) {
                    var value: UnsafePointer<CChar>?
                    guard CGPDFArrayGetName(ends, i, &value), let value else { throw Failure.fixture }
                    names.append(String(cString: value))
                }
                e["LE"] = names.joined(separator: ",")
            }
            var border: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(a, "BS", &border), let border {
                var width: CGPDFReal = 0
                if CGPDFDictionaryGetNumber(border, "W", &width) { e["width"] = String(format: "%.12g", Double(width)) }
                e["borderStyle"] = name(border, "S")
            }
            var flags: CGPDFInteger = 0
            if CGPDFDictionaryGetInteger(a, "F", &flags) { e["F"] = String(flags) }
            var parent: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(a, "IRT", &parent), let parent { e["IRT"] = string(parent, "NM") }
            if let list = array(a, "InkList") {
                var strokes = [String]()
                for i in 0..<CGPDFArrayGetCount(list) {
                    var stroke: CGPDFArrayRef?
                    guard CGPDFArrayGetArray(list, i, &stroke) else { throw Failure.fixture }
                    strokes.append(try numbers(stroke))
                }
                e["InkList"] = strokes.joined(separator: ";")
            }
            var ap: CGPDFDictionaryRef?, normal: CGPDFStreamRef?
            if CGPDFDictionaryGetDictionary(a, "AP", &ap), let ap {
                var format = CGPDFDataFormat.raw
                guard CGPDFDictionaryGetStream(ap, "N", &normal), let normal,
                      let payload = CGPDFStreamCopyData(normal, &format),
                      let d = CGPDFStreamGetDictionary(normal) else { throw Failure.fixture }
                e["AP"] = String(decoding: payload as Data, as: UTF8.self)
                e["BBox"] = try numbers(array(d, "BBox"))
                if let matrix = array(d, "Matrix") { e["Matrix"] = try numbers(matrix) }
                var resources: CGPDFDictionaryRef?
                guard CGPDFDictionaryGetDictionary(d, "Resources", &resources), let resources else { throw Failure.fixture }
                e["Resources"] = String(CGPDFDictionaryGetCount(resources))
            }
            result[id] = e
        }
        return result
    }
    static func array(_ d: CGPDFDictionaryRef, _ key: String) -> CGPDFArrayRef? {
        var value: CGPDFArrayRef?; key.withCString { _ = CGPDFDictionaryGetArray(d, $0, &value) }; return value
    }
    static func string(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: CGPDFStringRef?
        guard key.withCString({ CGPDFDictionaryGetString(d, $0, &value) }), let value else { return nil }
        return CGPDFStringCopyTextString(value) as String?
    }
    static func name(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard key.withCString({ CGPDFDictionaryGetName(d, $0, &value) }), let value else { return nil }
        return String(cString: value)
    }
    static func numbers(_ array: CGPDFArrayRef?) throws -> String {
        guard let array, CGPDFArrayGetCount(array) <= 64 else { throw Failure.fixture }
        return try (0..<CGPDFArrayGetCount(array)).map { i in
            var value: CGPDFReal = 0
            guard CGPDFArrayGetNumber(array, i, &value), value.isFinite else { throw Failure.fixture }
            return String(format: "%.12g", Double(value))
        }.joined(separator: ",")
    }
}

// Paired controls for list-export-native-green/review-summary.md, SOURCE ONLY /
// UNRUN. Scope sanity check: read-only standard-annotation visibility and saved
// notes readability; no mutation/editor/UI/file-handling or authority changes.
// The frozen 22-file GREEN source/manifest and every earlier assertion stay intact.
@MainActor extension ReviewTests {
    func testT043StandardTextInvisibleFlagListPairsWithHiddenAndNoView() async throws {
        var visiblePixels: [Data]?
        // Establish an accepted visible case and BOTH genuinely hidden controls
        // before /F 5. Invisible (1) alone does not hide this standard Text item.
        for (flags, hidden) in [(4, false), (6, true), (36, true), (5, false)] {
            let h = try await t043StandardVisibilityHost(rootFlags: flags)
            let pixels = try await t043Pixels(h, session: h.session)
            if let visiblePixels {
                XCTAssertEqual(pixels[0], visiblePixels[0], "Untouched first-page paint; /F \(flags)")
                if hidden { XCTAssertNotEqual(pixels[1], visiblePixels[1], "Hidden/NoView removes root paint") }
                else { XCTAssertEqual(pixels[1], visiblePixels[1], "Standard Text /F 5 paints exactly like /F 4") }
            } else { visiblePixels = pixels }
            for includeHidden in [true, false] {
                let result = try await t043ReadOnly(h) {
                    try await h.service.listComments(session: h.session.sessionID,
                        revision: XCTUnwrap(h.session.currentRevisionID),
                        filter: .init(query: nil, author: nil, includeHidden: includeHidden),
                        sort: .pageThenPositionThenID, operationID: UUID())
                }
                XCTAssertEqual(result.sessionID, h.session.sessionID)
                XCTAssertEqual(result.revisionID, h.session.currentRevisionID)
                let indices = hidden && !includeHidden ? [0, 2] : [0, 1, 2]
                XCTAssertEqual(result.entries.map { $0.comment.commentID.uuidString },
                    indices.map { T043CommentExportOracle.expected[$0].id }, "Literal sorted membership; /F \(flags)")
                for (entry, index) in zip(result.entries, indices) {
                    let literal = T043CommentExportOracle.expected[index]
                    XCTAssertEqual(entry.comment.annotationID.uuidString, literal.id)
                    XCTAssertEqual(entry.comment.sessionID, h.session.sessionID)
                    XCTAssertEqual(entry.comment.revisionID, h.session.currentRevisionID)
                    XCTAssertEqual(entry.comment.pageID, h.session.pageIDs[1])
                    XCTAssertEqual(entry.pageNumber, 2)
                    XCTAssertEqual(entry.comment.author, literal.author)
                    XCTAssertEqual(Array(entry.comment.text.utf16), Array(literal.text.utf16))
                    XCTAssertEqual(entry.comment.parentCommentID?.uuidString, literal.parent)
                    XCTAssertEqual(entry.bounds, literal.bounds)
                    // Expected first list RED on GREEN: /F 5, includeHidden=true,
                    // root is returned as .hidden by BOTH production readers.
                    XCTAssertEqual(entry.visibility, index == 1 && hidden ? .hidden : .visible,
                        "Standard Text Invisible versus Hidden/NoView; /F \(flags), includeHidden=\(includeHidden)")
                }
            }
            try await h.service.close(session: h.session.sessionID, operationID: UUID())
        }
    }

    func testT043StandardTextInvisibleFlagJSONLPairsWithHiddenAndNoView() async throws {
        for (flags, hidden) in [(4, false), (6, true), (36, true), (5, false)] {
            let h = try await t043StandardVisibilityHost(rootFlags: flags)
            for includeHidden in [true, false] {
                let name = includeHidden ? "flag-all.jsonl" : "flag-visible.jsonl"
                let destination = h.fixture.url(name), operationID = UUID()
                let receipt = try await t043ReadOnly(h, newOutputs: [name]) {
                    try await h.service.exportComments(session: h.session.sessionID,
                        revision: XCTUnwrap(h.session.currentRevisionID), format: .list,
                        includeHidden: includeHidden, sort: .pageThenPositionThenID,
                        selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite),
                        operationID: operationID)
                }
                let bytes = try Data(contentsOf: destination)
                let literal = hidden
                    ? (includeHidden ? T043CommentExportOracle.allList : T043CommentExportOracle.visibleList)
                    : T043StandardVisibilityOracle.allVisibleList
                // Expected first JSONL RED on GREEN: /F 5, includeHidden=true,
                // root has literal "hidden":true instead of false. The next
                // export independently detects its omission from visible-only.
                XCTAssertEqual(bytes, Data(literal.utf8), "Literal JSONL; /F \(flags), includeHidden=\(includeHidden)")
                t043Receipt(receipt, operationID: operationID, bytes: bytes)
            }
            try await h.service.close(session: h.session.sessionID, operationID: UUID())
        }
    }

    private func t043StandardVisibilityHost(rootFlags: Int) async throws -> T043Host {
        // Reuse the same admitted read-only fixture profile, with a separately
        // seeded root flag value. Rebuild classic xrefs; never edit an SDK stage.
        guard [4, 5, 6, 36].contains(rootFlags) else { throw T039ReviewFixture.Failure.fixture }
        let (f, service) = try await fixtureService()
        let replacements = T043ReviewOracle.names.map { ("/NM (\($0.0))", "/NM (\($0.1.uuidString))") } + [
            ("/Annots [8 0 R 9 0 R 10 0 R 11 0 R]", "/Annots [11 0 R 10 0 R 9 0 R 8 0 R]"),
            ("/F 4 /AP << /N 14 0 R", "/F \(rootFlags) /AP << /N 14 0 R"),
            ("/Contents (retained highlight) /T (Synthetic reviewer)", "/Contents (retained highlight) /T (Alice)"),
            ("/Contents (retained root) /T (Synthetic reviewer)", "/Contents (retained root) /T (Hidden reviewer)"),
            ("/Contents (retained reply) /T (Synthetic reviewer)",
             "/Contents <FEFF00720065007400610069006E006500640020007200650070006C007900202013002000630061006600E9> /T <FEFF005A006F00EB>")
        ]
        let source = T039ReviewFixture.pdf(replacements: replacements), selected = f.url("t043-selected.pdf")
        try source.write(to: selected, options: .withoutOverwriting)
        addTeardownBlock { XCTAssertEqual(try Data(contentsOf: selected), source) }
        let evidence = try await T043ReviewOracle.read(source)
        for (index, literal) in T043CommentExportOracle.expected.enumerated() {
            let item = try XCTUnwrap(evidence.annotations[literal.id])
            XCTAssertEqual(item["Contents"], literal.text); XCTAssertEqual(item["T"], literal.author)
            XCTAssertEqual(item["F"], index == 1 ? String(rootFlags) : "4")
            XCTAssertEqual(item["Subtype"], index == 0 ? "Highlight" : "Text")
            XCTAssertEqual(item["IRT"], literal.parent)
        }
        let session = try await openAndRender("t043-selected.pdf", f, service)
        let h = T043Host(fixture: f, service: service, session: session, source: source)
        XCTAssertFalse(session.dirty); XCTAssertEqual(session.revisions.count, 1)
        let canonical = try await t043Bytes(h, session: session)
        XCTAssertEqual(canonical, source)
        return h
    }
}

nonisolated private enum T043StandardVisibilityOracle {
    // Entire expected bytes are literal, not serialized from worker results or
    // inferred from the production visibility mask. A visible reply retains its
    // real parent whether that parent is visible, Hidden or NoView.
    static let allVisibleList = #"""
    {"schema":"ldupdf.review.comments","version":1}
    {"anchor":{"height":20,"width":100,"x":40,"y":180},"annotationID":"00000000-0000-0000-0000-000000004308","author":"Alice","commentID":"00000000-0000-0000-0000-000000004308","hidden":false,"page":2,"parentCommentID":null,"text":"retained highlight"}
    {"anchor":{"height":20,"width":20,"x":160,"y":240},"annotationID":"00000000-0000-0000-0000-000000004310","author":"Hidden reviewer","commentID":"00000000-0000-0000-0000-000000004310","hidden":false,"page":2,"parentCommentID":null,"text":"retained root"}
    {"anchor":{"height":20,"width":20,"x":190,"y":240},"annotationID":"00000000-0000-0000-0000-000000004311","author":"Zoë","commentID":"00000000-0000-0000-0000-000000004311","hidden":false,"page":2,"parentCommentID":"00000000-0000-0000-0000-000000004310","text":"retained reply – café"}
    """# + "\n"
}

// Notes-control access audit (SOURCE ONLY, not test execution or a RED claim):
// ReviewReadback.artifact(_:format:list:) is the REAL prepublication verifier,
// but its enclosing enum is file-private in Application/ReviewDocumentService.swift.
// @testable cannot reach it. ReaderDocumentService accepts the concrete final
// DocumentWorkerClient, with no injectable artifact-producing worker executor.
// alterNextFoundationReplyForQualification changes reply metadata, not staged
// bytes. A mismatched stage hash is rejected by ReaderRevisionIO.rasterBytes
// BEFORE artifact verification; that is not coverage of the weak raster branch.
// Do not rewrite the stage, forge a matching receipt, weaken source/permission
// checks or copy the private verifier into a test oracle to claim rejection.
//
// Smallest narrow access-only proposal, NOT implemented: add a DEBUG internal
// async forwarding function in ReviewDocumentService.swift taking only
// (Data, ReviewExportFormat, ReviewCommentListResult), calling the unchanged
// ReviewReadback.artifact. No URL/descriptor, publication or bypass parameter.
// This exposes the actual verifier to @testable without exposing source/published
// helpers or changing any normal production caller/decision.
//
// All three requested synthetic notes rejection controls remain BLOCKED on that
// access seam: (1) partial glyph paint loss, (2) controlled clipping with some
// residual ink, (3) visually incorrect glyphs with identical exact extraction.
// Each needs its own valid fully painted accepted counterpart and independent
// exact UTF-16/selection/render preconditions. Extraction loss belongs to the
// final exact-text gate; zero-ink rejection only calibrates the existing raster
// gate. Neither establishes rejection of residual-ink or wrong-glyph cases.
// No sound same-extraction wrong-glyph fixture is claimed without native
// calibration. No blocked selector, skip, expected failure or placeholder test
// is added. The existing actual signed-worker notes positive remains unchanged:
// testT043ActualHostPDFNotesExportHasReadableOrderedNotesAndNoOverwrite.

// T043 visible-completeness follow-up: SOURCE ONLY / UNRUN. The historical
// access audit above describes the earlier baseline; the DEBUG forwarding seam
// now permits these in-memory pairs to call the unchanged real verifier.
// Scope sanity: no file handling, publisher access, worker/transport injection,
// production decisions, existing assertions or task-status changes.
// Parent owns native calibration, attributed RED and subsequent GREEN.
// Exact XCTest selectors (LDUPdfTests/ReviewTests/):
// testT043PDFNotesVerifierRejectsPartialWhiteGlyphsPairedWithVisibleNote
// testT043PDFNotesVerifierRejectsPartiallyClippedGlyphsPairedWithVisibleNote
// Domain: one owned, unencrypted Letter page; ASCII Helvetica 12; six lines;
// default fill text; white suffix or a horizontal clip cutting lower glyph paint.
// This does not cover arbitrary fonts, Unicode, wrong-glyph substitution,
// pagination, source/readback binding, publication or other PDF consumers.
// Native extraction/clipping behavior is intentionally a prerequisite, not a
// claimed result: any fixture-precondition failure stops before rejection is
// asserted and must not be reported as a verifier RED.
@MainActor extension ReviewTests {
    func testT043PDFNotesVerifierRejectsPartialWhiteGlyphsPairedWithVisibleNote() async throws {
        try await t043RequireIncompleteNotesRejection(.whiteSuffix)
    }

    func testT043PDFNotesVerifierRejectsPartiallyClippedGlyphsPairedWithVisibleNote() async throws {
        try await t043RequireIncompleteNotesRejection(.clippedLowerPaint)
    }

    private func t043RequireIncompleteNotesRejection(_ defect: T043NotesPaintFixture.Paint) async throws {
        let list = try T043NotesPaintFixture.list()
        let visible = T043NotesPaintFixture.pdf(.visible)
        let incomplete = T043NotesPaintFixture.pdf(defect)
        // Calibrate independently before either production decision. Never use
        // production noteLines, producer results or a copied verifier as oracle.
        // Include the verifier's 1 pixel/point grid and a separate 2x grid so a
        // zero-ink failure at its sampling resolution cannot masquerade as RED.
        for scale in [1, 2] {
            let reference = try T043NotesPaintFixture.observe(visible, scale: scale)
            let observed = try T043NotesPaintFixture.observe(incomplete, scale: scale)
            try T043NotesPaintFixture.requireLoss(reference: reference, observed: observed)
        }
        try await ReaderDocumentService.verifyPDFNotesForQualification(visible, list: list)
        // Expected RED, only after all preconditions AND the real positive pass:
        // some glyph paint is missing while extraction, bounds and ink remain.
        var refusal: OperationErrorCode?
        do {
            try await ReaderDocumentService.verifyPDFNotesForQualification(incomplete, list: list)
        } catch {
            let error = try XCTUnwrap(error as? OperationError, "Require the real verifier's typed refusal")
            refusal = error.code
        }
        XCTAssertEqual(refusal, .verificationFailed,
            "Exact extraction and residual ink do not prove complete visible notes: \(defect)")
    }
}

nonisolated private enum T043NotesPaintFixture {
    enum Paint: Equatable { case visible, whiteSuffix, clippedLowerPaint }
    enum Failure: Error { case preconditionFailed }
    struct Line {
        let bounds: CGRect
        let pixels: Data
        let ink: Int
    }
    struct Observation {
        let text: [UInt16]
        let lines: [Line]
    }
    // Independent literals, including metadata, not production serialization.
    static let lines = [
        "LDUPdf review notes",
        "Comment: 00000000-0000-0000-0000-000000004343",
        "Page: 1",
        "Author: Fixture reviewer",
        "Anchor: [40, 180, 100, 20]",
        "VISIBLE NOTE COMPLETE"
    ]

    static func list() throws -> ReviewCommentListResult {
        let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
        let id = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000004343"))
        let comment = try ReviewComment(commentID: id, annotationID: id, sessionID: session,
            revisionID: revision, pageID: PageID(rawValue: UUID()), parentCommentID: nil,
            text: "VISIBLE NOTE COMPLETE", author: "Fixture reviewer", createdAt: nil, modifiedAt: nil)
        return .init(sessionID: session, revisionID: revision, entries: [
            .init(comment: comment, pageNumber: 1, bounds: .init(x: 40, y: 180, width: 100, height: 20),
                  visibility: .visible)
        ])
    }

    static func pdf(_ paint: Paint) -> Data {
        // Benign page-generation controls only. All variants have exactly the
        // same text operands, font, text positions, objects and page geometry.
        // Each generated PDF has correct stream length and rebuilt classic xref.
        var content = ""
        for (index, line) in lines.enumerated() {
            let baseline = 732 - index * 24
            content += "q\n"
            if index == lines.count - 1, paint == .clippedLowerPaint {
                content += "36 \(baseline + 4) 540 24 re W n\n"
            }
            content += "0 0 0 rg BT /F1 12 Tf 1 0 0 1 36 \(baseline) Tm\n"
            if index == lines.count - 1 {
                content += "(VISIBLE ) Tj\n"
                if paint == .whiteSuffix { content += "1 1 1 rg\n" }
                content += "(NOTE COMPLETE) Tj\n"
            } else { content += "(\(line)) Tj\n" }
            content += "ET Q\n"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"
        ]
        var bytes = Data("%PDF-1.4\n".utf8), offsets = [Int]()
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xref = bytes.count
        bytes.append(contentsOf: "xref\n0 6\n0000000000 65535 f \n".utf8)
        for offset in offsets { bytes.append(contentsOf: String(format: "%010d 00000 n \n", offset).utf8) }
        bytes.append(contentsOf: "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return bytes
    }

    static func observe(_ bytes: Data, scale: Int) throws -> Observation {
        try require(scale == 1 || scale == 2, "bounded raster scale")
        let document = try XCTUnwrap(PDFDocument(data: bytes))
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let pdf = try XCTUnwrap(CGPDFDocument(provider))
        try require(!document.isEncrypted && !pdf.isEncrypted, "unencrypted owned fixture")
        try require(document.pageCount == 1 && pdf.numberOfPages == 1, "single page")
        let page = try XCTUnwrap(document.page(at: 0)), raw = try XCTUnwrap(pdf.page(at: 1))
        let media = CGRect(x: 0, y: 0, width: 612, height: 792)
        try require(page.annotations.isEmpty && raw.rotationAngle == 0, "plain page")
        try require(raw.getBoxRect(.mediaBox) == media && page.bounds(for: .cropBox) == media, "Letter bounds")
        let text = try XCTUnwrap(page.string), whole = text as NSString
        let extracted = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        // Require complete exact per-line UTF-16, including spaces; permit no
        // omitted/extra lines or normalized text, even in the clipped variant.
        try require(extracted.map { Array($0.utf16) } == lines.map { Array($0.utf16) }, "literal extraction")
        var search = NSRange(location: 0, length: whole.length), observations = [Line]()
        for literal in lines {
            let range = whole.range(of: literal, options: .literal, range: search)
            try require(range.location != NSNotFound, "exact line selection")
            let selection = try XCTUnwrap(page.selection(for: range))
            let bounds = selection.bounds(for: page)
            try require(!bounds.isEmpty && media.contains(bounds.integral)
                && bounds.integral.width <= 520 && bounds.integral.height <= 64, "contained text bounds")
            // Independent reference comparison at 1 and 2 pixels/point, explicit
            // sRGB/8bpc/RGBA on white. No platform snapshot dependency or files.
            let region = bounds.integral, width = Int(region.width) * scale, height = Int(region.height) * scale
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            context.translateBy(x: -region.minX, y: -region.minY)
            context.drawPDFPage(raw)
            let data = Data(bytes: try XCTUnwrap(context.data), count: width * height * 4)
            let ink = (0..<(width * height)).filter { dark(data, pixel: $0) }.count
            try require(ink > 0, "remaining actual ink in every line")
            observations.append(.init(bounds: bounds, pixels: data, ink: ink))
            let end = NSMaxRange(range)
            search = NSRange(location: end, length: whole.length - end)
        }
        return .init(text: Array(text.utf16), lines: observations)
    }

    static func requireLoss(reference: Observation, observed: Observation) throws {
        try require(reference.text == observed.text, "identical complete extraction")
        try require(reference.lines.count == lines.count && observed.lines.count == lines.count, "all six lines")
        for index in lines.indices {
            let full = reference.lines[index], partial = observed.lines[index]
            try require(full.bounds == partial.bounds, "identical exact selection bounds")
            try require(full.pixels.count == partial.pixels.count, "same raster dimensions")
            if index == lines.count - 1 {
                try require(partial.pixels != full.pixels && partial.ink > 0 && partial.ink < full.ink,
                    "changed target raster with partial ink loss")
                let pixels = 0..<(full.pixels.count / 4)
                let lost = pixels.filter { dark(full.pixels, pixel: $0) && !dark(partial.pixels, pixel: $0) }.count
                let added = pixels.filter { !dark(full.pixels, pixel: $0) && dark(partial.pixels, pixel: $0) }.count
                try require(lost > 0 && added == 0, "paint loss without substitute ink")
            } else {
                try require(full.pixels == partial.pixels, "all other line rasters unchanged")
            }
        }
    }

    private static func dark(_ bytes: Data, pixel: Int) -> Bool {
        bytes[pixel * 4] < 240 && bytes[pixel * 4 + 1] < 240 && bytes[pixel * 4 + 2] < 240
    }
    private static func require(_ condition: Bool, _ reason: String) throws {
        guard condition else {
            XCTFail("Notes paint fixture precondition failed: " + reason)
            throw Failure.preconditionFailed
        }
    }
}
