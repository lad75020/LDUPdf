import CoreGraphics
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// T039 source-only. Proposed review JSON is a TEST-FIRST contract for T040,
/// not an implemented/approved wire API. Never substitute a test service for it.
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
        try assertIntendedCases(ReviewIntent.comments)
    }

    func testStaticAssetVisualSignatureAndSelectedAttachmentIntentsReachRealClosedDecoder() throws {
        try assertIntendedCases(ReviewIntent.assets)
    }

    func testNestedMalformedReviewPayloadsOnlyAfterValidAdmission() throws {
        // Mandatory positive gate. Today this THROWS at DocumentCommand.review;
        // everything below is authored but UNEXECUTED negative coverage.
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
    static func pdf(importFlags: Int? = nil, replacing: (String, String)? = nil) -> Data {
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
