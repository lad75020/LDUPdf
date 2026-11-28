import Foundation
import XCTest
@testable import LDUPdf

/// T040 tests authored before the new values. Parent owns compilation/execution;
/// the separately captured T039 decoder RED is the existing runtime baseline.
@MainActor final class ReviewValueTests: XCTestCase {
    private let session = SessionID(rawValue: UUID())
    private let revision = RevisionID(rawValue: UUID())
    private let first = PageID(rawValue: UUID()), second = PageID(rawValue: UUID())
    private let rootID = UUID(), replyID = UUID(), inkID = UUID(), resourceID = UUID()
    private let color = PDFColorValue(red: 1, green: 0, blue: 0, alpha: 1)
    private var points: [PDFPoint] { [.init(x: 40, y: 40), .init(x: 184, y: 40), .init(x: 184, y: 112), .init(x: 40, y: 112)] }
    private var rect: PDFRect { .init(x: 40, y: 40, width: 144, height: 72) }
    private var quad: PDFQuad { .init(lowerLeft: points[0], lowerRight: points[1], upperRight: points[2], upperLeft: points[3]) }

    func testLiteralMeasurementsUnitsAndInvalidGeometry() throws {
        let c = try ReviewCalibration(unit: .inches, pointsPerUnit: 72)
        for (kind, input, expected, label) in [
            (ReviewMeasurementKind.length, Array(points.prefix(2)), 2.0, "in"),
            (.area, points, 2.0, "in²"), (.perimeter, points, 6.0, "in")
        ] {
            let m = try ReviewMeasurement(kind: kind, calibration: c, points: input)
            XCTAssertEqual(try m.value, expected, accuracy: 1e-12)
            XCTAssertEqual(m.unitLabel, label)
            try closedRoundTrip(m)
        }
        for scale in [0, -72, Double.nan, .infinity, .leastNonzeroMagnitude, .greatestFiniteMagnitude] {
            XCTAssertThrowsError(try ReviewCalibration(unit: .inches, pointsPerUnit: scale))
        }
        let invalid: [[PDFPoint]] = [[], [points[0]], [points[0], points[0], points[1]],
            [points[0], points[2], points[1], points[3]], [.init(x: 0, y: 0), .init(x: 1, y: 0), .init(x: 2, y: 0)]]
        for polygon in invalid { XCTAssertThrowsError(try ReviewMeasurement(kind: .area, calibration: c, points: polygon)) }
        XCTAssertThrowsError(try ReviewMeasurement(kind: .length, calibration: c, points: [.init(x: .nan, y: 0), points[1]]))
        XCTAssertThrowsError(try ReviewMeasurement(kind: .length, calibration: c, points: [.init(x: 0, y: 0), .init(x: 1e-300, y: 0)]))
        XCTAssertThrowsError(try ReviewMeasurement(kind: .area, calibration: c, points: Array(repeating: points, count: 65).flatMap { $0 }))
        for unit in ReviewUnit.allCases { XCTAssertFalse(unit.rawValue.isEmpty) }
    }

    func testAllThirteenCommandFamiliesRoundTripAndRejectEveryNestedUnknownOrNull() throws {
        let calibration = try ReviewCalibration(unit: .inches, pointsPerUnit: 72)
        let commands: [ReviewCommand] = [
            .addMarkup(pageID: second, annotationID: UUID(), subtype: .highlight, quads: [quad], color: color, author: "日本語 e\u{301}"),
            .addComment(pageID: second, annotationID: UUID(), subtype: .callout, bounds: rect, contents: "Review", author: "Author", calloutPoints: Array(points.prefix(2))),
            .addInk(pageID: second, annotationID: UUID(), strokes: [Array(points.prefix(3))], width: 2, color: color, author: "Author"),
            .eraseInk(pageID: second, annotationIDs: [inkID], path: Array(points.prefix(2)), radius: 3),
            .addShape(pageID: second, annotationID: UUID(), kind: .polygon, points: Array(points.prefix(3)), color: color, width: 2),
            .measure(pageID: second, annotationID: UUID(), kind: .area, calibration: calibration, points: points),
            .setVisibility(annotationIDs: [rootID], visible: false),
            .listComments(filter: .init(query: "retained", author: "Author", includeHidden: true), sort: .pageThenPositionThenID),
            .exportComments(format: .pdfNotes, includeHidden: true, sort: .pageThenPositionThenID),
            .deleteAnnotations(annotationIDs: [replyID]),
            .placeAsset(pageID: second, annotationID: UUID(), bounds: rect, kind: .sticker, bundledAssetID: "review.sticker.star"),
            .placeVisualSignature(pageID: second, annotationID: UUID(), bounds: rect, mark: .typed(text: "Signer", fontName: "Helvetica")),
            .addAttachment(pageID: second, annotationID: UUID(), bounds: rect, resourceID: resourceID, fileName: "selected.txt")]
        for command in commands {
            try command.validate(); try closedRoundTrip(command)
            let r = request(command)
            XCTAssertEqual(try JSONDecoder().decode(OperationRequest.self, from: JSONEncoder().encode(r)), r)
        }
        try closedRoundTrip(ReviewVisualMark.drawn(strokes: [Array(points.prefix(3))]))
        for json in [#"{"createReply":{}}"#, #"{"deleteContent":{}}"#, #"{"eraseInk":{},"addInk":{}}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(ReviewCommand.self, from: Data(json.utf8)))
        }
    }

    func testDirectCommandLimitsAndResourceNamesNeverGrantAuthority() throws {
        for name in ["../a", "/tmp/a", "a/b", "a\\b", ".hidden", "a\0b", String(repeating: "a", count: 256)] {
            XCTAssertThrowsError(try ReviewCommand.addAttachment(pageID: second, annotationID: UUID(), bounds: rect,
                resourceID: resourceID, fileName: name).validate())
        }
        for asset in ["https://example.com/a", "../star", "review.stamp.approved", "review.sticker."] {
            XCTAssertThrowsError(try ReviewCommand.placeAsset(pageID: second, annotationID: UUID(), bounds: rect,
                kind: .sticker, bundledAssetID: asset).validate())
        }
        for text in ["", " \n", "bad\0text", String(repeating: "界", count: 1366)] {
            XCTAssertThrowsError(try ReviewCommand.addComment(pageID: second, annotationID: UUID(), subtype: .freeText,
                bounds: rect, contents: text, author: "Author", calloutPoints: nil).validate())
        }
        XCTAssertThrowsError(try ReviewCommand.eraseInk(pageID: second, annotationIDs: [inkID, inkID], path: points, radius: 3).validate())
        XCTAssertThrowsError(try ReviewCommand.addMarkup(pageID: second, annotationID: UUID(), subtype: .highlight,
            quads: [], color: color, author: "Author").validate())
        XCTAssertThrowsError(try ReviewCommand.addInk(pageID: second, annotationID: UUID(), strokes: [Array(repeating: points[0], count: 4097)],
            width: 2, color: color, author: "Author").validate())
        var wire = try object(ReviewCalibration(unit: .inches, pointsPerUnit: 72))
        wire["unit"] = "parsecs"
        XCTAssertThrowsError(try decode(ReviewCalibration.self, wire))
        for spelling in ["NaN", "+Infinity", "-Infinity"] {
            wire = try object(ReviewCalibration(unit: .inches, pointsPerUnit: 72)); wire["pointsPerUnit"] = spelling
            let decoder = JSONDecoder(); decoder.nonConformingFloatDecodingStrategy = .convertFromString(
                positiveInfinity: "+Infinity", negativeInfinity: "-Infinity", nan: "NaN")
            XCTAssertThrowsError(try decoder.decode(ReviewCalibration.self, from: JSONSerialization.data(withJSONObject: wire)))
        }
    }

    func testFormsVisualSignatureIntentIsDistinctAndRejectsCallerRotation() throws {
        let mark = ReviewVisualMark.typed(text: "Signer", fontName: "Helvetica")
        let legacy = ReviewCommand.placeVisualSignature(pageID: second, annotationID: rootID, bounds: rect, mark: mark)
        let forms = ReviewCommand.placeFormsVisualSignature(pageID: second, annotationID: rootID, bounds: rect, mark: mark)
        try closedRoundTrip(forms)
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let operation = request(forms)
        XCTAssertEqual(try decoder.decode(OperationRequest.self, from: encoder.encode(operation)), operation)
        for (command, tag) in [(legacy, "placeVisualSignature"), (forms, "placeFormsVisualSignature")] {
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(command)) as? [String: Any])
            XCTAssertEqual(Set(json.keys), Set([tag]))
            var payload = try XCTUnwrap(json[tag] as? [String: Any])
            payload["rotationDegrees"] = 90
            let injected = try JSONSerialization.data(withJSONObject: [tag: payload])
            XCTAssertThrowsError(try decoder.decode(ReviewCommand.self, from: injected))
        }
    }

    func testExistingReaderAndContentEnvelopeShapesRemainCompatible() throws {
        for command in [DocumentCommand.reader(command: .describe),
                        .content(command: .addAttachment(pageID: second, fileName: "selected.txt", resourceID: resourceID)),
                        .extractPages(range: OrderedPageRange(pageIDs: [first, second]))] {
            let r = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                command: command, idempotencyKey: UUID())
            try r.validate()
            XCTAssertEqual(try JSONDecoder().decode(OperationRequest.self, from: JSONEncoder().encode(r)), r)
        }
    }

    func testGeometryStyleOptionalMetadataAndTypedVisualMarksAreClosed() throws {
        let style = try ReviewStyle(color: color, opacity: 0.5, width: 2)
        let geometry = try ReviewGeometry(bounds: rect, quads: [quad])
        try closedRoundTrip(style); try closedRoundTrip(geometry)
        let markup = try ReviewAnnotation(annotationID: UUID(), sessionID: session, revisionID: revision, pageID: second,
            subtype: .highlight, geometry: geometry, style: style, contents: "日本語", author: "Author",
            createdAt: Date(timeIntervalSinceReferenceDate: 0), modifiedAt: Date(timeIntervalSinceReferenceDate: 1),
            appearance: .init(resourceID: resourceID, contentHash: String(repeating: "a", count: 64)), attachmentID: nil,
            replyParentID: nil, visibility: .visible, measurement: nil)
        try closedRoundTrip(markup)
        var wire = try object(markup)
        for key in ["attachmentID", "replyParentID", "measurement"] {
            wire = try object(markup); wire[key] = NSNull()
            XCTAssertThrowsError(try decode(ReviewAnnotation.self, wire))
        }
        XCTAssertThrowsError(try ReviewStyle(color: color, opacity: 0, width: 2))
        XCTAssertThrowsError(try ReviewStyle(color: color, width: .nan))
        XCTAssertThrowsError(try ReviewGeometry(bounds: .init(x: 40, y: 40, width: 1e-300, height: 1)))
        XCTAssertThrowsError(try ReviewGeometry(bounds: rect, quads: [.init(lowerLeft: points[0], lowerRight: points[1], upperRight: points[0], upperLeft: points[3])]))
        XCTAssertThrowsError(try ReviewVisualMark.typed(text: "Signer", fontName: "/tmp/font.ttf").validate())
        let outsideTip = try ReviewGeometry(bounds: rect, points: [.init(x: 25, y: 30), points[0]])
        let callout = try ReviewAnnotation(annotationID: UUID(), sessionID: session, revisionID: revision, pageID: second,
            subtype: .callout, geometry: outsideTip, style: style, contents: "callout", author: nil, createdAt: nil,
            modifiedAt: nil, appearance: nil, attachmentID: nil, replyParentID: nil, visibility: .visible, measurement: nil)
        try closedRoundTrip(callout)
    }

    func testExistingReplyInventoryFilterSortPreservesHiddenUnicodeAndOrderTies() throws {
        let unicode = "retained 日本語 👩🏽‍💻 e\u{301}"
        let root = try annotation(rootID, .note, hidden: true), reply = try annotation(replyID, .note, parent: rootID)
        let a = try comment(rootID, text: unicode), b = try comment(replyID, parent: rootID, text: "retained reply")
        let inventory = try ReviewInventory(sessionID: session, revisionID: revision, pageIDs: [first, second],
            annotations: [reply, root], imported: [], comments: [b, a])
        try closedRoundTrip(inventory)
        let before = inventory
        let all = try inventory.filtered(.init(query: "retained", author: "Author", includeHidden: true), sort: .pageThenPositionThenID)
        XCTAssertEqual(all.map(\.commentID), [rootID, replyID].sorted { $0.uuidString < $1.uuidString })
        XCTAssertEqual(try inventory.filtered(.init(query: "retained", author: "Author", includeHidden: false), sort: .pageThenPositionThenID).map(\.commentID), [replyID])
        XCTAssertTrue(try inventory.filtered(.init(query: "missing", author: nil, includeHidden: true), sort: .pageThenPositionThenID).isEmpty)
        XCTAssertTrue(try inventory.filtered(.init(query: nil, author: "Different", includeHidden: true), sort: .pageThenPositionThenID).isEmpty)
        XCTAssertEqual(inventory, before); XCTAssertEqual(a.text.utf8.map { $0 }, unicode.utf8.map { $0 })
    }

    func testInventoryRejectsOrphansStaleBindingsDuplicatesCyclesAndDates() throws {
        let root = try annotation(rootID, .note), reply = try annotation(replyID, .note, parent: rootID)
        let a = try comment(rootID), b = try comment(replyID, parent: rootID)
        func admit(_ annotations: [ReviewAnnotation], _ comments: [ReviewComment], pages: [PageID]? = nil) throws {
            _ = try ReviewInventory(sessionID: session, revisionID: revision, pageIDs: pages ?? [first, second],
                annotations: annotations, imported: [], comments: comments)
        }
        XCTAssertNoThrow(try admit([root, reply], [a, b]))
        XCTAssertThrowsError(try admit([root, reply], [a, b, b]))
        XCTAssertThrowsError(try admit([root, root], [a]))
        XCTAssertThrowsError(try admit([reply], [b]))
        XCTAssertThrowsError(try admit([root, reply], [b]))
        let foreignComment = try ReviewComment(commentID: UUID(), annotationID: rootID, sessionID: SessionID(rawValue: UUID()),
            revisionID: revision, pageID: second, parentCommentID: nil, text: "foreign", author: nil, createdAt: nil, modifiedAt: nil)
        XCTAssertThrowsError(try admit([root], [foreignComment]))
        let wrongPage = try ReviewComment(commentID: UUID(), annotationID: rootID, sessionID: session,
            revisionID: revision, pageID: first, parentCommentID: nil, text: "wrong page", author: nil, createdAt: nil, modifiedAt: nil)
        XCTAssertThrowsError(try admit([root], [wrongPage]))
        XCTAssertThrowsError(try admit([root], [a], pages: [first]))
        let cycleRoot = try annotation(rootID, .note, parent: replyID)
        XCTAssertThrowsError(try admit([cycleRoot, reply], []))
        XCTAssertThrowsError(try admit([root, reply], [try comment(rootID, parent: replyID), b]))
        XCTAssertThrowsError(try annotation(rootID, .note, parent: rootID))
        let stale = try annotation(UUID(), .note, revision: RevisionID(rawValue: UUID()))
        XCTAssertThrowsError(try admit([stale], []))
        let foreign = try annotation(UUID(), .note, session: SessionID(rawValue: UUID()))
        XCTAssertThrowsError(try admit([foreign], []))
        XCTAssertThrowsError(try ReviewComment(commentID: UUID(), annotationID: rootID, sessionID: session, revisionID: revision,
            pageID: second, parentCommentID: nil, text: "x", author: "Author", createdAt: Date(timeIntervalSinceReferenceDate: .nan), modifiedAt: nil))
        XCTAssertThrowsError(try ReviewComment(commentID: UUID(), annotationID: rootID, sessionID: session, revisionID: revision,
            pageID: second, parentCommentID: nil, text: "x", author: "Author", createdAt: Date(timeIntervalSinceReferenceDate: 2), modifiedAt: Date(timeIntervalSinceReferenceDate: 1)))
    }

    func testLongExistingReplyChainUsesBoundedIterativeValidation() throws {
        let ids = (0..<1000).map { _ in UUID() }
        let annotations = try ids.enumerated().map { try annotation($0.element, .note, parent: $0.offset == 0 ? nil : ids[$0.offset - 1]) }
        let inventory = try ReviewInventory(sessionID: session, revisionID: revision, pageIDs: [first, second], annotations: annotations, imported: [], comments: [])
        XCTAssertEqual(inventory.annotations.count, 1000)
    }

    func testContextChecksInkOnlyFreshPagesResourcesBoundsAndPermissions() throws {
        let note = try annotation(rootID, .note), ink = try annotation(inkID, .ink)
        let inv = try ReviewInventory(sessionID: session, revisionID: revision, pageIDs: [first, second], annotations: [note, ink], imported: [], comments: [])
        let pages = [first, second].map { ReviewPage(pageID: $0, geometry: .init(mediaBox: .init(x: 0, y: 0, width: 300, height: 400), cropBox: .init(x: 10, y: 20, width: 280, height: 360), rotationDegrees: 90)) }
        let allowed = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none,
            canCopy: true, canEdit: false, canAnnotate: true, canFill: false, canSign: false, canPrint: true)
        let ctx = ReviewValidationContext(inventory: inv, pages: pages, attachmentResourceIDs: [resourceID], permissions: allowed)
        let eraser = ReviewCommand.eraseInk(pageID: second, annotationIDs: [inkID], path: Array(points.prefix(2)), radius: 3)
        XCTAssertNoThrow(try eraser.validate(in: ctx, sessionID: session, revisionID: revision))
        XCTAssertThrowsError(try ReviewCommand.eraseInk(pageID: second, annotationIDs: [rootID], path: points, radius: 3).validate(in: ctx, sessionID: session, revisionID: revision))
        XCTAssertThrowsError(try ReviewCommand.eraseInk(pageID: first, annotationIDs: [inkID], path: points, radius: 3).validate(in: ctx, sessionID: session, revisionID: revision))
        XCTAssertThrowsError(try eraser.validate(in: ctx, sessionID: session, revisionID: RevisionID(rawValue: UUID())))
        let attachment = ReviewCommand.addAttachment(pageID: second, annotationID: UUID(), bounds: rect, resourceID: UUID(), fileName: "selected.txt")
        XCTAssertThrowsError(try attachment.validate(in: ctx, sessionID: session, revisionID: revision))
        let outside = ReviewCommand.addShape(pageID: second, annotationID: UUID(), kind: .line,
            points: [.init(x: 0, y: 0), points[1]], color: color, width: 2)
        XCTAssertThrowsError(try outside.validate(in: ctx, sessionID: session, revisionID: revision))
        XCTAssertNoThrow(try ReviewCommand.addAttachment(pageID: second, annotationID: UUID(), bounds: rect,
            resourceID: resourceID, fileName: "selected.txt").validate(in: ctx, sessionID: session, revisionID: revision))
        XCTAssertThrowsError(try ReviewCommand.eraseInk(pageID: second, annotationIDs: [UUID()], path: points, radius: 3)
            .validate(in: ctx, sessionID: session, revisionID: revision), "A foreign text/image/content UUID is not an ink target")
        XCTAssertThrowsError(try ReviewInventory(sessionID: session, revisionID: revision, pageIDs: [first, second],
            annotations: Array(repeating: note, count: 4097), imported: [], comments: [])) { error in
            XCTAssertEqual((error as? OperationError)?.code, .resourceLimit)
        }
        let denied = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none,
            canCopy: true, canEdit: true, canAnnotate: false, canFill: true, canSign: true, canPrint: true)
        XCTAssertThrowsError(try eraser.validate(in: .init(inventory: inv, pages: pages, attachmentResourceIDs: [], permissions: denied), sessionID: session, revisionID: revision))
    }

    func testImportedUnknownIsPreservationOnlyAndOpaqueAppearanceRoundTrips() throws {
        let imported = ReviewImportedAnnotation(annotationID: UUID(), sessionID: session, revisionID: revision, pageID: second,
            subtypeName: "UnknownImported", bounds: rect, appearance: .init(resourceID: UUID(), contentHash: String(repeating: "a", count: 64)))
        try imported.validate(); try closedRoundTrip(imported)
        let inv = try ReviewInventory(sessionID: session, revisionID: revision, pageIDs: [first, second], annotations: [], imported: [imported], comments: [])
        XCTAssertEqual(inv.imported, [imported])
        XCTAssertThrowsError(try ReviewCommand.eraseInk(pageID: second, annotationIDs: [imported.annotationID], path: points, radius: 2).inkTargets(in: inv))
    }

    func testAdmittedReviewStillRefusesExistingReaderPathWithoutCommitOrOutput() async throws {
        let f = try await T039ReviewFixture.make()
        addTeardownBlock { try await f.finish() }
        let store = SessionStore(rootURL: f.url("t040-store"))
        let service = try ReaderDocumentService(store: store, workspaceURL: f.url("t040-store"), client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        let s = try await service.open(.init(id: UUID(), selectedURL: f.url("review.pdf"), role: .sourceRead))
        let command = ReviewCommand.setVisibility(annotationIDs: [rootID], visible: false)
        let r = OperationRequest(operationID: UUID(), sessionID: s.sessionID, expectedRevisionID: try XCTUnwrap(s.currentRevisionID),
            command: .review(command: command), idempotencyKey: UUID())
        let decoded = try JSONDecoder().decode(OperationRequest.self, from: JSONEncoder().encode(r))
        try decoded.validate()
        var refusal: OperationErrorCode?
        do { _ = try await service.query(decoded) } catch { refusal = (error as? OperationError)?.code }
        XCTAssertEqual(refusal, .unsupportedContent)
        let after = try await store.snapshot(sessionID: s.sessionID)
        XCTAssertEqual(after, s)
        XCTAssertNil(service.publicationRequiringInspection)
        let snapshot = try await service.presentationSnapshot(session: s.sessionID, revision: XCTUnwrap(s.currentRevisionID))
        XCTAssertEqual(snapshot.readOnlyData, f.originals["review.pdf"])
        try await service.close(session: s.sessionID, operationID: UUID())
    }

    private func request(_ command: ReviewCommand) -> OperationRequest {
        .init(operationID: UUID(), sessionID: session, expectedRevisionID: revision, command: .review(command: command), idempotencyKey: UUID())
    }
    private func annotation(_ id: UUID, _ kind: ReviewAnnotationSubtype, parent: UUID? = nil, hidden: Bool = false,
                            revision: RevisionID? = nil, session: SessionID? = nil) throws -> ReviewAnnotation {
        try ReviewAnnotation(annotationID: id, sessionID: session ?? self.session, revisionID: revision ?? self.revision,
            pageID: second, subtype: kind, geometry: ReviewGeometry(bounds: rect, strokes: kind == .ink ? [Array(points.prefix(3))] : []),
            style: ReviewStyle(color: color), contents: "retained", author: "Author", createdAt: Date(timeIntervalSinceReferenceDate: 0),
            modifiedAt: Date(timeIntervalSinceReferenceDate: 1), appearance: .init(resourceID: UUID(), contentHash: String(repeating: "a", count: 64)),
            attachmentID: nil, replyParentID: parent, visibility: hidden ? .hidden : .visible, measurement: nil)
    }
    private func comment(_ id: UUID, parent: UUID? = nil, text: String = "retained") throws -> ReviewComment {
        try ReviewComment(commentID: id, annotationID: id, sessionID: session, revisionID: revision, pageID: second,
            parentCommentID: parent, text: text, author: "Author", createdAt: nil, modifiedAt: nil)
    }
    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }
    private func decode<T: Decodable>(_ type: T.Type, _ object: Any) throws -> T {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: object))
    }
    private func closedRoundTrip<T: Codable & Equatable>(_ value: T) throws {
        let bytes = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(T.self, from: bytes), value)
        let tree = try JSONSerialization.jsonObject(with: bytes)
        func mutations(_ node: Any) -> [Any] {
            if let d = node as? [String: Any] {
                var unknown = d; unknown["unexpectedPolicy"] = true
                var result: [Any] = [unknown]
                for (key, child) in d {
                    var null = d; null[key] = NSNull(); result.append(null)
                    for changed in mutations(child) { var copy = d; copy[key] = changed; result.append(copy) }
                }
                return result
            }
            if let a = node as? [Any] {
                return a.indices.flatMap { i in mutations(a[i]).map { changed in var copy = a; copy[i] = changed; return copy as Any } }
            }
            return []
        }
        for changed in mutations(tree) { XCTAssertThrowsError(try decode(T.self, changed), "Every nested value remains closed and nonnull") }
    }
}
