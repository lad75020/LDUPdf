import CoreGraphics
import CoreText
import PDFKit
import Darwin
import Foundation
import XCTest
@testable import LDUPdf

@MainActor
final class EditingTests: XCTestCase {
    private var boundPort: (any EditingContractPort)?
    private var port: any EditingContractPort { boundPort! }
    private var fixtureStore: SessionStore!

    func testHitTestReturnsRevisionBoundElementTokensForTextImageAndLink() async throws {
        let f = try await fixture(), store = fixtureStore!
        for (name, kind, point) in [("edit-text.pdf", EditingElementKind.text, PDFPoint(x: 100, y: 705)),
                                   ("images.pdf", .image, PDFPoint(x: 125, y: 125)),
                                   ("links.pdf", .link, PDFPoint(x: 110, y: 610))] {
            let session = try await port.open(selection(name, f))
            unchangedOnTeardown(session, store)
            let result = try await port.hitTest(request(session, .hitTest(pageID: session.pageIDs[0], point: point)), kind: kind == .image ? .image : (kind == .link ? .link : .text))
            assertHit(result, session, kind: kind)
            let stale = OperationRequest(operationID: UUID(), sessionID: session.sessionID,
                expectedRevisionID: RevisionID(rawValue: UUID()), command: .content(command: .hitTest(pageID: session.pageIDs[0], point: point)),
                idempotencyKey: UUID())
            await error(.revisionConflict) { _ = try await self.port.hitTest(stale) }
        }
    }

    func testTextAddChangeFormatRemoveCommitEditDeltaWithUndoAndStaleRefusal() async throws {
        let f = try await fixture(), store = fixtureStore!
        let original = try await port.open(selection("edit-text.pdf", f))
        committedOnTeardown(original, store)
        let page = original.pageIDs[0]
        let added = try await port.edit(request(original, .addText(pageID: page, text: "added editing text",
            origin: PDFPoint(x: 72, y: 650), style: style)))
        assertMutation(added, original, page)
        var current = try await store.snapshot(sessionID: original.sessionID)
        let selected = try await textToken(current, point: PDFPoint(x: 100, y: 655))
        let stale = OperationRequest(operationID: UUID(), sessionID: original.sessionID,
            expectedRevisionID: try XCTUnwrap(original.currentRevisionID), command: .content(command: .changeText(token: selected, text: "stale edit")),
            idempotencyKey: UUID())
        await error(.revisionConflict) { _ = try await self.port.edit(stale) }
        let changed = try await port.edit(request(current, .changeText(token: selected, text: "replacement text")))
        assertMutation(changed, current, page)
        current = try await store.snapshot(sessionID: original.sessionID)
        let formatted = try await port.edit(request(current, .formatText(token: textToken(current,
            point: PDFPoint(x: 100, y: 655)), style: style)))
        assertMutation(formatted, current, page)
        current = try await store.snapshot(sessionID: original.sessionID)
        let removed = try await port.edit(request(current, .removeElement(token: textToken(current, point: PDFPoint(x: 100, y: 655)))))
        assertMutation(removed, current, page)
        let bytes = try await f.read("edit-text.pdf")
        XCTAssertEqual(bytes, f.originals["edit-text.pdf"])
    }

    func testImageCommandsTargetOnlyTheChosenSharedOccurrence() async throws {
        let f = try await fixture(), store = fixtureStore!
        let original = try await port.open(selection("images.pdf", f))
        committedOnTeardown(original, store)
        let page = original.pageIDs[0]
        let addedResource = try await port.selectImage(selection("replacement.png", f), session: original)
        let added = try await port.edit(request(original, .addImage(pageID: page, bounds: quad(250, 100), resourceID: addedResource)))
        assertMutation(added, original, page)
        var current = try await store.snapshot(sessionID: original.sessionID)
        let chosen = try await imageElement(current, point: PDFPoint(x: 125, y: 125))
        let other = try await imageElement(current, point: PDFPoint(x: 425, y: 125))
        XCTAssertNotEqual(chosen.token.engineObjectLocator, other.token.engineObjectLocator)
        XCTAssertNotNil(chosen.sharedResourceID); XCTAssertEqual(chosen.sharedResourceID, other.sharedResourceID)
        let replacementResource = try await port.selectImage(selection("replacement.png", f), session: current)
        let replaced = try await port.edit(request(current, .replaceImage(token: chosen.token, resourceID: replacementResource)))
        assertMutation(replaced, current, page)
        current = try await store.snapshot(sessionID: original.sessionID)
        // Re-hit-test the untouched occurrence in the current revision; revision-local
        // locators are never reused blindly after a commit.
        let untouched = try await imageElement(current, point: PDFPoint(x: 425, y: 125))
        // Page fingerprints intentionally bind the entire revision. Independent
        // pixels, rather than equality of stale revision tokens, prove isolation.
        XCTAssertNotEqual(untouched.token.contentFingerprint, other.token.contentFingerprint)
        try await f.checkUntouchedImage(try await port.bytes(current))
        XCTAssertEqual(untouched.bounds, other.bounds)
        XCTAssertEqual(untouched.token.revisionID, current.currentRevisionID)
        for degrees in [90, 180, 270] {
            let token = try await imageElement(current, point: PDFPoint(x: 125, y: 125)).token
            let rotated = try await port.edit(request(current, .rotateImage(token: token, degrees: degrees)))
            assertMutation(rotated, current, page)
            current = try await store.snapshot(sessionID: original.sessionID)
        }
        var token = try await imageElement(current, point: PDFPoint(x: 125, y: 125)).token
        let cropped = try await port.edit(request(current, .cropImage(token: token, crop: PDFRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))))
        assertMutation(cropped, current, page)
        current = try await store.snapshot(sessionID: original.sessionID)
        token = try await imageElement(current, point: PDFPoint(x: 125, y: 125)).token
        let moved = try await port.edit(request(current, .moveImage(token: token, bounds: quad(200, 300))))
        assertMutation(moved, current, page)
        current = try await store.snapshot(sessionID: original.sessionID)
        token = try await imageElement(current, point: PDFPoint(x: 225, y: 325)).token
        let beforeExtraction = current
        let artifact = try await port.extract(request(current, .extractImage(token: token)), destination: f.url("extracted.png"))
        XCTAssertGreaterThan(artifact.byteCount, 0)
        let afterExtraction = try await store.snapshot(sessionID: current.sessionID)
        XCTAssertEqual(afterExtraction, beforeExtraction, "Image extraction is not a PDF mutation and creates no EditDelta")
        let removed = try await port.edit(request(current, .removeElement(token: token)))
        assertMutation(removed, current, page)
        let final = try await store.snapshot(sessionID: original.sessionID)
        let retained = try await imageElement(final, point: PDFPoint(x: 425, y: 125))
        XCTAssertNotEqual(retained.token.contentFingerprint, other.token.contentFingerprint)
        XCTAssertEqual(retained.bounds, other.bounds)
        try await f.checkUntouchedImage(try await port.bytes(final))
    }

    func testEditedDocumentSavesDistinctNewCopyAndRefusesCollisions() async throws {
        let f = try await fixture(), store = fixtureStore!
        let original = try await port.open(selection("edit-text.pdf", f))
        let page = original.pageIDs[0]
        let token = try await textToken(original, point: PDFPoint(x: 100, y: 705))
        let edit = try await port.edit(request(original, .changeText(token: token, text: "replaced editing phrase")))
        assertMutation(edit, original, page)
        let current = try await store.snapshot(sessionID: original.sessionID)
        let saved = try await port.saveCopy(session: current.sessionID, revision: XCTUnwrap(current.currentRevisionID), destination: f.url("edited-copy.pdf"))
        XCTAssertEqual(saved.currentRevisionID, current.currentRevisionID)
        try await f.checkCopy("edited-copy.pdf")
        for name in ["edit-text.pdf", "collision.pdf"] {
            await error(.nameCollision) { _ = try await self.port.saveCopy(session: current.sessionID,
                revision: XCTUnwrap(current.currentRevisionID), destination: f.url(name)) }
            let bytes = try await f.read(name)
            XCTAssertEqual(bytes, f.originals[name])
        }
    }

    func testStaleAndCancelledEditCommandsDoNotCommit() async throws {
        let f = try await fixture(), store = fixtureStore!
        let session = try await port.open(selection("edit-text.pdf", f))
        unchangedOnTeardown(session, store)
        let command = EditingCommand.addText(pageID: session.pageIDs[0], text: "uncommitted", origin: PDFPoint(x: 72, y: 650), style: nil)
        let stale = OperationRequest(operationID: UUID(), sessionID: session.sessionID,
            expectedRevisionID: RevisionID(rawValue: UUID()), command: .content(command: command), idempotencyKey: UUID())
        await error(.revisionConflict) { _ = try await self.port.edit(stale) }
        let port = self.port, edit = try request(session, command)
        let cancelled = Task { () -> OperationErrorCode? in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await port.edit(edit); return nil }
            catch { return (error as? OperationError)?.code }
        }
        let code = await cancelled.value
        XCTAssertEqual(code, .cancelled)
    }

    func testEditingValueAdmissionFontsRTLCJKAndGeometry() throws {
        let page = PageID(rawValue: UUID()), token = sampleToken()
        for text in ["שלום עולם", "日本語のテキスト"] {
            try EditingCommand.addText(pageID: page, text: text, origin: PDFPoint(x: 72, y: 700), style: style).validate()
            try EditingCommand.changeText(token: token, text: text).validate()
        }
        try TextStyleValue(fontName: "Arial Hebrew", fontSize: 14, color: nil, alignment: .right).validate()
        for text in ["", " \n", String(repeating: "日", count: 1366)] {
            refuses(.addText(pageID: page, text: text, origin: PDFPoint(x: 72, y: 700), style: nil))
            refuses(.changeText(token: token, text: text))
        }
        refuses(.addText(pageID: page, text: "valid", origin: PDFPoint(x: .infinity, y: 0), style: nil))
        refuses(.hitTest(pageID: page, point: PDFPoint(x: 0, y: .nan)))
        refuses(.addImage(pageID: page, bounds: quad(0, 0, size: 0), resourceID: UUID()))
        refuses(.cropImage(token: token, crop: PDFRect(x: 0, y: 0, width: 0, height: 10)))
        for degrees in [0, 45, -90, 360] { refuses(.rotateImage(token: token, degrees: degrees)) }
        for size in [0.0, -1, .infinity, 1297] {
            XCTAssertThrowsError(try TextStyleValue(fontName: "Helvetica", fontSize: size, color: nil, alignment: nil).validate())
        }
        for name in ["", " \n", String(repeating: "a", count: 257)] {
            XCTAssertThrowsError(try TextStyleValue(fontName: name, fontSize: 14, color: nil, alignment: nil).validate())
        }
        for color in [PDFColorValue(red: -0.1, green: 0, blue: 0, alpha: 1),
                      PDFColorValue(red: 0, green: 1.1, blue: 0, alpha: 1),
                      PDFColorValue(red: 0, green: 0, blue: .infinity, alpha: 1),
                      PDFColorValue(red: 0, green: 0, blue: 0, alpha: 0)] {
            XCTAssertThrowsError(try color.validate())
        }
    }

    func testLinkSchemeAndAttachmentAdmissionBounds() throws {
        for url in ["http://example.com", "https://example.com/path"] { try LinkTargetValue.web(url: url).validate() }
        for url in ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,x", "ftp://x", "mailto:x", "../secret",
                    "https://example.com/\ncontrol", "https://example.com/has space", "https://example.com/" + String(repeating: "x", count: 2048)] {
            XCTAssertThrowsError(try LinkTargetValue.web(url: url).validate())
        }
        let target = LinkTargetValue.internal(anchor: ReaderAnchor(pageID: PageID(rawValue: UUID()), point: PDFPoint(x: 72, y: 700)))
        XCTAssertEqual(try JSONDecoder().decode(LinkTargetValue.self, from: JSONEncoder().encode(target)), target)
        let page = PageID(rawValue: UUID())
        try EditingCommand.addAttachment(pageID: page, fileName: "report.pdf", resourceID: UUID()).validate()
        for name in ["../escape.pdf", "a/b.pdf", ".hidden", ".", "..", "a\0b", "", String(repeating: "a", count: 256)] {
            refuses(.addAttachment(pageID: page, fileName: name, resourceID: UUID()))
        }
    }

    func testPresentationBatesMetadataAndPageCropAdmission() throws {
        let pages = [PageID(rawValue: UUID()), PageID(rawValue: UUID())]
        for kind in PresentationKindValue.allCases { try EditingCommand.setPresentation(spec: presentation(kind, pages)).validate() }
        for kind in PresentationKindValue.allCases where kind != .bates {
            refuses(.setPresentation(spec: presentation(kind, pages, bates: true)))
        }
        refuses(.setPresentation(spec: presentation(.bates, pages, bates: false)))
        for opacity in [0.0, 1.5, .infinity] { refuses(.setPresentation(spec: presentation(.watermark, pages, opacity: opacity))) }
        for invalid in [[], [pages[0], pages[0]], (0...1000).map { _ in PageID(rawValue: UUID()) }] {
            refuses(.setPresentation(spec: presentation(.watermark, invalid)))
            refuses(.setPageCrop(pageIDs: invalid, cropBox: PDFRect(x: 0, y: 0, width: 100, height: 100)))
        }
        let absent = MetadataFieldsValue(title: nil, author: nil, subject: nil, keywords: nil)
        let empty = MetadataFieldsValue(title: "", author: "", subject: "", keywords: [])
        for fields in [absent, empty] {
            try EditingCommand.setMetadata(fields: fields).validate()
            XCTAssertEqual(try JSONDecoder().decode(MetadataFieldsValue.self, from: JSONEncoder().encode(fields)), fields)
        }
        XCTAssertNotEqual(absent, empty)
        XCTAssertNotEqual(try JSONEncoder().encode(absent), try JSONEncoder().encode(empty))
        refuses(.setMetadata(fields: MetadataFieldsValue(title: nil, author: nil, subject: nil, keywords: [""])))
        refuses(.setMetadata(fields: MetadataFieldsValue(title: String(repeating: "x", count: 4097), author: nil, subject: nil, keywords: nil)))
        refuses(.setMetadata(fields: MetadataFieldsValue(title: nil, author: nil, subject: nil, keywords: Array(repeating: "x", count: 65))))
        try EditingCommand.setPageCrop(pageIDs: pages, cropBox: PDFRect(x: 20, y: 20, width: 500, height: 700)).validate()
        refuses(.setPageCrop(pageIDs: pages, cropBox: PDFRect(x: .infinity, y: 0, width: 500, height: 700)))
        refuses(.setPageCrop(pageIDs: pages, cropBox: PDFRect(x: 0, y: 0, width: 500, height: 0)))
    }

    func testClosedEditingWireAdmissionAndMalformedPayloads() throws {
        let token = sampleToken(), page = token.pageID, resource = UUID()
        let commands: [EditingCommand] = [.hitTest(pageID: page, point: PDFPoint(x: 72, y: 700)),
            .addText(pageID: page, text: "text", origin: PDFPoint(x: 72, y: 700), style: style), .changeText(token: token, text: "changed"),
            .formatText(token: token, style: style), .removeElement(token: token), .addImage(pageID: page, bounds: quad(100, 100), resourceID: resource),
            .replaceImage(token: token, resourceID: resource), .cropImage(token: token, crop: PDFRect(x: 0, y: 0, width: 20, height: 20)),
            .rotateImage(token: token, degrees: 90), .moveImage(token: token, bounds: quad(200, 300)), .extractImage(token: token),
            .addLink(pageID: page, bounds: quad(100, 100), target: .web(url: "https://example.com/path")),
            .changeLink(token: token, target: .internal(anchor: ReaderAnchor(fitPageID: page))),
            .addAttachment(pageID: page, fileName: "report.pdf", resourceID: resource), .setPresentation(spec: presentation(.bates, [page])),
            .removePresentation(elementID: UUID()), .setMetadata(fields: MetadataFieldsValue(title: "Title", author: "Author", subject: "Subject", keywords: ["keyword"])),
            .setPageCrop(pageIDs: [page], cropBox: PDFRect(x: 0, y: 0, width: 500, height: 700))]
        for command in commands {
            let request = OperationRequest(operationID: UUID(), sessionID: token.sessionID,
                expectedRevisionID: token.revisionID, command: .content(command: command), idempotencyKey: UUID())
            let bytes = try JSONEncoder().encode(request)
            XCTAssertEqual(try JSONDecoder().decode(OperationRequest.self, from: bytes), request)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            // Visit every keyed level, including root, DocumentCommand, editing enum,
            // payload, nested values and page-ID wrappers (also those inside arrays).
            for malformed in Self.injectEveryObject(object) {
                XCTAssertThrowsError(try JSONDecoder().decode(OperationRequest.self, from: JSONSerialization.data(withJSONObject: malformed)))
            }
        }
        for json in [#"{"futureEdit":{}}"#, #"{"addText":null}"#, #"{"addText":{}}"#,
                     #"{"addText":{"text":null}}"#, #"{"hitTest":{},"removeElement":{}}"#,
                     #"{"setMetadata":{"fields":null}}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(EditingCommand.self, from: Data(json.utf8)))
        }
        XCTAssertThrowsError(try JSONDecoder().decode(DocumentCommand.self, from: Data(#"{"futureDocument":{}}"#.utf8)))
        // Result decoders must be as closed as request decoders.
        let element = EditingElementValue(token: token, kind: .text, bounds: quad(72, 700), editable: true, editabilityReason: nil, sharedResourceID: nil)
        let result = EditingHitTestResult(sessionID: token.sessionID, revisionID: token.revisionID, pageID: page, elements: [element])
        let resultBytes = try JSONEncoder().encode(result)
        XCTAssertEqual(try JSONDecoder().decode(EditingHitTestResult.self, from: resultBytes), result)
        let resultObject = try XCTUnwrap(JSONSerialization.jsonObject(with: resultBytes) as? [String: Any])
        for malformed in Self.injectEveryObject(resultObject) {
            XCTAssertThrowsError(try JSONDecoder().decode(EditingHitTestResult.self, from: JSONSerialization.data(withJSONObject: malformed)))
        }
    }

    func testExplicitUnavailableEditingDependencyDoesNotCommit() async throws {
        let f = try await fixture(), store = fixtureStore!
        let session = try await port.open(selection("edit-text.pdf", f))
        unchangedOnTeardown(session, store)
        let unavailable: any EditingContractPort = T031UnavailableEditingPortBinding()
        let hit = try request(session, .hitTest(pageID: session.pageIDs[0], point: PDFPoint(x: 100, y: 705)))
        let edit = try request(session, .addText(pageID: session.pageIDs[0], text: "uncommitted", origin: PDFPoint(x: 72, y: 650), style: nil))
        await error(.providerUnavailable) { _ = try await unavailable.hitTest(hit) }
        await error(.providerUnavailable) { _ = try await unavailable.edit(edit) }
    }

    func testDeniedPermissionUsesExistingAuthorizerBeforeEditMutation() async throws {
        let f = try await fixture(), store = fixtureStore!
        let session = try await port.open(selection("edit-text.pdf", f))
        unchangedOnTeardown(session, store)
        let request = try request(session, .addText(pageID: session.pageIDs[0], text: "denied", origin: PDFPoint(x: 72, y: 650), style: nil))
        let snapshot = try await store.openCommittedSnapshot(sessionID: session.sessionID,
            expectedBase: XCTUnwrap(session.currentRevisionID), operationID: request.operationID)
        defer { try? snapshot.handle.close() }
        let denied = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: .none,
            canCopy: true, canEdit: false, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
        XCTAssertThrowsError(try PermissionAuthorizer.authorize(.edit, request: request, source: snapshot.source,
            inspection: PermissionInspection(source: snapshot.source, permissions: denied, certificateSignatures: .absent))) {
            XCTAssertEqual(($0 as? OperationError)?.code, .permissionDenied)
        }
    }

    private var style: TextStyleValue {
        TextStyleValue(fontName: "Helvetica", fontSize: 14, color: PDFColorValue(red: 0, green: 0, blue: 0, alpha: 1), alignment: .left)
    }
    private func quad(_ x: Double, _ y: Double, size: Double = 50) -> PDFQuad {
        PDFQuad(lowerLeft: PDFPoint(x: x, y: y), lowerRight: PDFPoint(x: x + size, y: y),
            upperRight: PDFPoint(x: x + size, y: y + size), upperLeft: PDFPoint(x: x, y: y + size))
    }
    private func sampleToken() -> SelectionToken {
        SelectionToken(sessionID: SessionID(rawValue: UUID()), revisionID: RevisionID(rawValue: UUID()), pageID: PageID(rawValue: UUID()),
            engineObjectLocator: "synthetic-occurrence", boundingQuads: [quad(72, 700)], contentFingerprint: String(repeating: "a", count: 64))
    }
    private func presentation(_ kind: PresentationKindValue, _ pages: [PageID], opacity: Double = 1, bates: Bool? = nil) -> PresentationSpecValue {
        let numbered = bates ?? (kind == .bates)
        return PresentationSpecValue(elementID: UUID(), kind: kind, pageIDs: pages, value: "T031", style: style, color: nil,
            opacity: opacity, position: nil, batesPrefix: numbered ? "DOC-" : nil, batesSuffix: numbered ? "" : nil,
            batesStart: numbered ? 1 : nil, batesPadding: numbered ? 4 : nil)
    }
    private func refuses(_ command: EditingCommand, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try command.validate(), file: file, line: line) {
            XCTAssertNotNil($0 as? OperationError, file: file, line: line)
        }
    }
    private func assertMutation(_ result: EditingMutationResult, _ base: DocumentSession, _ page: PageID) {
        XCTAssertEqual(result.sessionID, base.sessionID)
        XCTAssertEqual(result.delta.baseRevisionID, base.currentRevisionID)
        XCTAssertEqual(result.delta.undoRevisionID, result.delta.baseRevisionID)
        XCTAssertNotEqual(result.delta.newRevisionID, result.delta.baseRevisionID)
        XCTAssertTrue(result.delta.affectedPageIDs.contains(page))
        XCTAssertNoThrow(try result.delta.validate())
    }
    private func assertHit(_ result: EditingHitTestResult, _ session: DocumentSession, kind: EditingElementKind) {
        XCTAssertEqual(result.sessionID, session.sessionID); XCTAssertEqual(result.revisionID, session.currentRevisionID)
        XCTAssertEqual(result.pageID, session.pageIDs[0]); XCTAssertTrue(result.elements.contains { $0.kind == kind })
        for element in result.elements {
            XCTAssertEqual(element.token.sessionID, session.sessionID); XCTAssertEqual(element.token.revisionID, session.currentRevisionID)
            XCTAssertEqual(element.token.pageID, result.pageID); XCTAssertFalse(element.token.boundingQuads.isEmpty)
            for quad in element.token.boundingQuads {
                for point in [quad.lowerLeft, quad.lowerRight, quad.upperRight, quad.upperLeft] { XCTAssertTrue(point.x.isFinite && point.y.isFinite) }
            }
            if !element.editable { XCTAssertFalse(element.editabilityReason?.isEmpty ?? true) }
        }
    }
    private func textToken(_ session: DocumentSession, point: PDFPoint) async throws -> SelectionToken {
        let result = try await port.hitTest(request(session, .hitTest(pageID: session.pageIDs[0], point: point)))
        assertHit(result, session, kind: .text)
        return try XCTUnwrap(result.elements.first { $0.kind == .text }).token
    }
    private func imageElement(_ session: DocumentSession, point: PDFPoint) async throws -> EditingElementValue {
        let result = try await port.hitTest(request(session, .hitTest(pageID: session.pageIDs[0], point: point)), kind: .image)
        assertHit(result, session, kind: .image)
        return try XCTUnwrap(result.elements.first { $0.kind == .image })
    }
    /// Successful real host edits now commit immutable revisions. The old
    /// unavailable-port invariant belongs only to refusal/query tests.
    private func committedOnTeardown(_ session: DocumentSession, _ store: SessionStore) {
        addTeardownBlock {
            let after = try await store.snapshot(sessionID: session.sessionID)
            XCTAssertEqual(after.importedRevisionID, session.importedRevisionID)
            XCTAssertEqual(after.sourceIdentity, session.sourceIdentity)
            XCTAssertEqual(after.sourceGrantID, session.sourceGrantID)
            XCTAssertNotEqual(after.currentRevisionID, session.currentRevisionID)
            XCTAssertGreaterThan(after.revisions.count, session.revisions.count)
            XCTAssertTrue(after.dirty)
        }
    }
    private func unchangedOnTeardown(_ session: DocumentSession, _ store: SessionStore) {
        addTeardownBlock {
            let after = try await store.snapshot(sessionID: session.sessionID)
            XCTAssertEqual(after, session, "Unavailable/refused editing must preserve revision, dirty state and source binding")
        }
    }
    private func fixture() async throws -> EditingOwnedFixtures {
        let f = try await EditingOwnedFixtures.make()
        // Register owned cleanup even if service construction fails.
        addTeardownBlock { try await f.finish() }
        let store = SessionStore(rootURL: f.url("store"))
        let service = try ReaderDocumentService(store: store, workspaceURL: f.url("store"), client: DocumentWorkerClient())
        fixtureStore = store; boundPort = T031EditingPortBinding(service: service)
        addTeardownBlock { try await service.finish() }
        return f
    }
    private func selection(_ name: String, _ f: EditingOwnedFixtures) -> FileAccessSelection {
        FileAccessSelection(id: UUID(), selectedURL: f.url(name), role: .sourceRead)
    }
    private func request(_ session: DocumentSession, _ command: EditingCommand) throws -> OperationRequest {
        OperationRequest(operationID: UUID(), sessionID: session.sessionID,
            expectedRevisionID: try XCTUnwrap(session.currentRevisionID), command: .content(command: command), idempotencyKey: UUID())
    }
    private func error(_ expected: OperationErrorCode, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("Expected refusal: \(expected.rawValue)") }
        catch { XCTAssertEqual((error as? OperationError)?.code, expected) }
    }
    private static func injectEveryObject(_ object: Any) -> [Any] {
        var mutations: [Any] = []
        if let dictionary = object as? [String: Any] {
            var extra = dictionary; extra["unknownExecutionPolicy"] = true; mutations.append(extra)
            for (key, value) in dictionary {
                for child in injectEveryObject(value) { var changed = dictionary; changed[key] = child; mutations.append(changed) }
            }
        } else if let array = object as? [Any] {
            for (index, value) in array.enumerated() {
                for child in injectEveryObject(value) { var changed = array; changed[index] = child; mutations.append(changed) }
            }
        }
        return mutations
    }
}

/// Future editing service port, not XPC selectors. File selections/URLs stay host-local.
nonisolated protocol EditingContractPort: Sendable {
    func open(_ selection: FileAccessSelection) async throws -> DocumentSession
    func hitTest(_ request: OperationRequest, kind: EditorHitKind) async throws -> EditingHitTestResult
    func selectImage(_ selection: FileAccessSelection, session: DocumentSession) async throws -> UUID
    func extract(_ request: OperationRequest, destination: URL) async throws -> ImageExtractionArtifact
    func bytes(_ session: DocumentSession) async throws -> Data
    func edit(_ request: OperationRequest) async throws -> EditingMutationResult
    func saveCopy(session: SessionID, revision: RevisionID, destination: URL) async throws -> DocumentSession
    func close(session: SessionID) async throws
}
extension EditingContractPort {
    func hitTest(_ request: OperationRequest) async throws -> EditingHitTestResult { try await hitTest(request, kind: .text) }
}

/// The staging adapter now calls T037's actual app-host service. Synthetic
/// TrueType bytes are test-only explicitly selected fixture resources, never a
/// shipping font fallback. Preview acceptance here is a deliberate test action.
private actor T031EditingPortBinding: EditingContractPort {
    let service: ReaderDocumentService
    private var images: [UUID: EditorResource] = [:]
    init(service: ReaderDocumentService) { self.service = service }
    func open(_ selection: FileAccessSelection) async throws -> DocumentSession { try await service.open(selection) }
    func hitTest(_ request: OperationRequest, kind: EditorHitKind) async throws -> EditingHitTestResult {
        guard case .content(.hitTest(let page, let point)) = request.command,
              case .elements(let elements) = try await service.editor(session: request.sessionID, revision: request.expectedRevisionID,
                input: .hit(page: page, point: point, kind: kind), operationID: request.operationID) else { throw OperationError(code: .verificationFailed) }
        return EditingHitTestResult(sessionID: request.sessionID, revisionID: request.expectedRevisionID, pageID: page,
            elements: elements.map { element in
                let shared: UUID? = if case .image(let descriptor) = element.payload { descriptor.resourceID } else { nil }
                return EditingElementValue(token: element.token, kind: element.kind, bounds: element.bounds,
                    editable: element.editability.editable, editabilityReason: element.editability.reason, sharedResourceID: shared)
            })
    }
    func selectImage(_ selection: FileAccessSelection, session: DocumentSession) async throws -> UUID {
        guard let revision = session.currentRevisionID else { throw OperationError(code: .revisionConflict) }
        let resource = try await EditorResource.read(selection, binding: .init(sessionID: session.sessionID, revisionID: revision), purpose: .image)
        guard case .image(let image) = resource.payload else { throw OperationError(code: .verificationFailed) }
        images[image.resourceID] = resource; return image.resourceID
    }
    func edit(_ request: OperationRequest) async throws -> EditingMutationResult {
        try request.validate()
        let session = try await service.snapshot(session: request.sessionID)
        guard session.currentRevisionID == request.expectedRevisionID else { throw OperationError(code: .revisionConflict) }
        guard case .content(let value) = request.command else { throw OperationError(code: .unsupportedContent) }
        let options: EditorOptions
        var preview = false
        switch value {
        case .addText, .changeText, .formatText:
            let box: PDFRect
            if case .addText(_, _, let origin, _) = value { box = .init(x: origin.x, y: origin.y - 40, width: 400, height: 100) }
            else {
                let token: SelectionToken
                switch value { case .changeText(let t, _), .formatText(let t, _): token = t; default: throw OperationError(code: .unsupportedContent) }
                let points = token.boundingQuads.flatMap { [$0.lowerLeft, $0.lowerRight, $0.upperRight, $0.upperLeft] }
                box = .init(x: points.map(\.x).min() ?? 72, y: (points.map(\.y).min() ?? 650) - 40, width: 400, height: 100)
            }
            let font = try await Task.detached { try T033Fixtures.font() }.value
            let resource = EditorResource(binding: .init(sessionID: request.sessionID, revisionID: request.expectedRevisionID),
                purpose: .font, payload: .font(font), displayName: "T033Synthetic (unit fixture only)")
            options = .text(options: try T033TextOptions(font: font, frame: box), resource: resource); preview = true
        case .addImage(_, _, let id), .replaceImage(_, let id):
            guard let resource = images.removeValue(forKey: id) else { throw OperationError(code: .permissionDenied) }
            options = .image(resource: resource)
        case .cropImage, .rotateImage, .moveImage: options = .image(resource: nil)
        case .removeElement(let token): options = try EditorOptions.forRemoval(token)
        case .addLink, .changeLink: options = .content(resource: nil)
        case .setMetadata, .setPageCrop: options = .presentation(try .init())
        default: throw OperationError(code: .unsupportedContent)
        }
        var command = EditorCommand(request: request, options: options)
        if preview {
            guard case .preview(let actual) = try await service.editor(session: request.sessionID, revision: request.expectedRevisionID,
                input: .preview(command), operationID: UUID()) else { throw OperationError(code: .verificationFailed) }
            command = try command.acceptingPreview(actual.digest)
        }
        guard case .committed(_, let delta) = try await service.editor(session: request.sessionID, revision: request.expectedRevisionID,
            input: .apply(command, consent: nil), operationID: UUID()) else { throw OperationError(code: .verificationFailed) }
        return EditingMutationResult(sessionID: request.sessionID, delta: delta)
    }
    func extract(_ request: OperationRequest, destination: URL) async throws -> ImageExtractionArtifact {
        let command = EditorCommand(request: request, options: .image(resource: nil))
        guard case .extracted(let artifact, _) = try await service.editor(session: request.sessionID, revision: request.expectedRevisionID,
            input: .extract(command, destination: .init(id: UUID(), selectedURL: destination, role: .outputWrite), consent: nil),
            operationID: UUID()) else { throw OperationError(code: .verificationFailed) }
        return artifact
    }
    func bytes(_ session: DocumentSession) async throws -> Data {
        try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID)).readOnlyData
    }
    func saveCopy(session: SessionID, revision: RevisionID, destination: URL) async throws -> DocumentSession {
        try await service.saveCopy(session: session, revision: revision,
            selection: FileAccessSelection(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
    }
    func close(session: SessionID) async throws { try await service.close(session: session, operationID: UUID()) }
}
private nonisolated struct T031UnavailableEditingPortBinding: EditingContractPort {
    func open(_ selection: FileAccessSelection) async throws -> DocumentSession { throw OperationError(code: .providerUnavailable) }
    func hitTest(_ request: OperationRequest, kind: EditorHitKind) async throws -> EditingHitTestResult {
        try request.validate()
        throw OperationError(code: .providerUnavailable)
    }
    func edit(_ request: OperationRequest) async throws -> EditingMutationResult {
        try request.validate()
        throw OperationError(code: .providerUnavailable)
    }
    func selectImage(_ selection: FileAccessSelection, session: DocumentSession) async throws -> UUID { throw OperationError(code: .providerUnavailable) }
    func extract(_ request: OperationRequest, destination: URL) async throws -> ImageExtractionArtifact { throw OperationError(code: .providerUnavailable) }
    func bytes(_ session: DocumentSession) async throws -> Data { throw OperationError(code: .providerUnavailable) }
    func saveCopy(session: SessionID, revision: RevisionID, destination: URL) async throws -> DocumentSession { throw OperationError(code: .providerUnavailable) }
    func close(session: SessionID) async throws { throw OperationError(code: .providerUnavailable) }
}

// Identical module-local fixture body in unit/UI targets; never app or worker.
nonisolated struct EditingOwnedFixtures: Sendable {
    let root: URL
    let originals: [String: Data]
    enum Failure: Error { case fixture, changedOriginal, invalidOutput, missingFont, internationalFixture, imageFixture, linkFixture, linkCountFixture, linkURLFixture, linkDestinationFixture, metadataFixture }
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }

    @concurrent static func make(includeUIFont: Bool = false) async throws -> Self {
        guard let resolved = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw Failure.fixture }
        defer { free(resolved) }
        let root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appendingPathComponent("T031-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            var files = [String: Data]()
            files["edit-text.pdf"] = try pdf(["editable phrase to change", "unrelated page text stays"])
            files["intl.pdf"] = try pdf([""]) { context, _ in
                try draw("שלום עולם", font: "Arial Hebrew", at: CGPoint(x: 72, y: 700), context)
                try draw("日本語のテキスト", font: "Hiragino Sans", at: CGPoint(x: 72, y: 650), context)
            }
            let image = try bitmap(red: 0.85, green: 0.1, blue: 0.2)
            files["images.pdf"] = try pdf([""]) { context, _ in
                context.draw(image, in: CGRect(x: 100, y: 100, width: 50, height: 50))
                context.draw(image, in: CGRect(x: 400, y: 100, width: 50, height: 50))
            }
            files["links.pdf"] = try linksPDF()
            files["presentation.pdf"] = try pdf(["presentation page one", "presentation page two", "presentation page three"])
            guard let metadata = PDFDocument(data: try pdf(["metadata page"])) else { throw Failure.fixture }
            metadata.documentAttributes = [PDFDocumentAttribute.titleAttribute: "Original title", PDFDocumentAttribute.authorAttribute: "Synthetic author",
                PDFDocumentAttribute.subjectAttribute: "Synthetic subject", PDFDocumentAttribute.keywordsAttribute: ["synthetic", "editing"]]
            files["meta.pdf"] = try requiredData(metadata)
            files["collision.pdf"] = try pdf(["existing destination stays"])
            let replacement = NSBitmapImageRep(cgImage: try bitmap(red: 0.1, green: 0.2, blue: 0.85))
            guard let png = replacement.representation(using: .png, properties: [:]) else { throw Failure.fixture }
            files["replacement.png"] = png
            if includeUIFont {
                let selectedFont = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf")
                let fontBytes = try Data(contentsOf: selectedFont)
                guard fontBytes.count <= 262_144, fontBytes.prefix(4) == Data([0, 1, 0, 0]) else { throw Failure.missingFont }
                files["editor-font.ttf"] = fontBytes
            }
            for (name, data) in files { try data.write(to: root.appendingPathComponent(name), options: .withoutOverwriting) }
            let result = Self(root: root, originals: files)
            try result.checkInputs()
            return result
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }
    @concurrent func read(_ name: String) async throws -> Data { try Data(contentsOf: url(name)) }
    @concurrent func checkCopy(_ name: String) async throws { try checkOutput(name) }
    @concurrent func checkUntouchedImage(_ output: Data) async throws {
        let before = try Self.render(originals["images.pdf"]!), after = try Self.render(output)
        for y in 100..<150 { for x in 400..<450 {
            guard Self.pixel(before, x, y) == Self.pixel(after, x, y) else { throw Failure.imageFixture }
        } }
    }
    @concurrent func checkOriginals() async throws {
        for (name, expected) in originals {
            guard try Data(contentsOf: url(name)) == expected else { throw Failure.changedOriginal }
        }
    }
    /// LIFO teardown checks all original bytes and any produced copies before cleanup,
    /// including early assertion/throw paths. Only this unique root is removed.
    @concurrent func finish() async throws {
        var failure: (any Error)?
        if chmod(root.path, 0o700) != 0 { failure = Failure.fixture }
        for (name, expected) in originals {
            do {
                guard chmod(url(name).path, 0o600) == 0 else { throw Failure.fixture }
                guard try Data(contentsOf: url(name)) == expected else { throw Failure.changedOriginal }
            } catch { failure = error }
        }
        for name in ["edited-copy.pdf", "text-edited-copy.pdf", "image-edited-copy.pdf", "links-edited-copy.pdf", "presentation-edited-copy.pdf"] {
            if FileManager.default.fileExists(atPath: url(name).path) {
                do { try checkOutput(name) } catch { failure = error }
            }
        }
        do { try FileManager.default.removeItem(at: root) } catch { failure = error }
        if let failure { throw failure }
    }
    private func checkInputs() throws {
        try Self.checkText(originals["edit-text.pdf"]!, ["editable phrase to change", "unrelated page text stays"])
        do { try Self.checkText(originals["intl.pdf"]!, ["שלום עולם"]) }
        catch { throw Failure.internationalFixture }
        guard let international = PDFDocument(data: originals["intl.pdf"]!),
              international.page(at: 0)?.string?.contains("日本語のテキスト") == true else { throw Failure.internationalFixture }
        try Self.checkText(originals["presentation.pdf"]!, ["presentation page one", "presentation page two", "presentation page three"])
        let pixels = try Self.render(originals["images.pdf"]!)
        for x in [125, 425] {
            let color = Self.pixel(pixels, x, 125)
            guard color[0] > 150, color[1] < 100, color[2] < 100 else { throw Failure.imageFixture }
        }
        guard let links = PDFDocument(data: originals["links.pdf"]!), links.pageCount == 2,
              let annotations = links.page(at: 0)?.annotations else { throw Failure.linkFixture }
        guard annotations.count == 2 else { throw Failure.linkCountFixture }
        guard annotations.contains(where: { $0.url?.absoluteString == "https://example.com/path" }) else { throw Failure.linkURLFixture }
        guard annotations.contains(where: { annotation in
            guard let page = (annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination)?.page else { return false }
            return links.index(for: page) == 1
        }) else { throw Failure.linkDestinationFixture }
        guard let metadata = PDFDocument(data: originals["meta.pdf"]!), let attributes = metadata.documentAttributes,
              attributes[PDFDocumentAttribute.titleAttribute] as? String == "Original title",
              attributes[PDFDocumentAttribute.authorAttribute] as? String == "Synthetic author",
              attributes[PDFDocumentAttribute.subjectAttribute] as? String == "Synthetic subject",
              attributes[PDFDocumentAttribute.keywordsAttribute] as? [String] == ["synthetic", "editing"] else { throw Failure.metadataFixture }
    }
    private func checkOutput(_ name: String) throws {
        let bytes = try Data(contentsOf: url(name))
        switch name {
        case "edited-copy.pdf", "text-edited-copy.pdf":
            try Self.checkText(bytes, ["replaced editing phrase", "unrelated page text stays"])
            guard PDFDocument(data: bytes)?.page(at: 0)?.string?.contains("editable phrase to change") == false else { throw Failure.invalidOutput }
        case "image-edited-copy.pdf":
            guard PDFDocument(data: bytes)?.pageCount == 1 else { throw Failure.invalidOutput }
            let before = try Self.render(originals["images.pdf"]!), after = try Self.render(bytes)
            // Independent pixel comparison over BOTH complete occurrence rectangles.
            for y in 100..<150 { for x in 400..<450 {
                guard Self.pixel(before, x, y) == Self.pixel(after, x, y) else { throw Failure.invalidOutput }
            } }
            let changed = Self.pixel(after, 125, 125)
            guard changed[2] > 150, changed[0] < 100 else { throw Failure.invalidOutput }
        case "links-edited-copy.pdf":
            guard let document = PDFDocument(data: bytes), document.pageCount == 2,
                  let annotations = document.page(at: 0)?.annotations,
                  annotations.contains(where: { $0.url?.absoluteString == "https://example.com/edited" }),
                  !annotations.contains(where: { $0.url?.scheme == "javascript" }),
                  annotations.contains(where: { $0.type == "FileAttachment" }),
                  annotations.contains(where: { a in (a.destination ?? (a.action as? PDFActionGoTo)?.destination)?.page.map { document.index(for: $0) == 1 } ?? false }) else {
                throw Failure.invalidOutput
            }
        case "presentation-edited-copy.pdf":
            guard let document = PDFDocument(data: bytes), document.pageCount == 3,
                  document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Edited title",
                  document.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == "Edited author",
                  document.page(at: 0)?.string?.contains("T031 WATERMARK") == false,
                  document.page(at: 0)?.string?.contains("DOC-") == false else { throw Failure.invalidOutput }
            for (page, number) in [(1, "DOC-0001"), (2, "DOC-0002")] {
                guard let text = document.page(at: page)?.string, text.contains("T031 WATERMARK"), text.contains(number) else {
                    throw Failure.invalidOutput
                }
            }
        default: throw Failure.invalidOutput
        }
    }
    private static func requiredData(_ document: PDFDocument) throws -> Data {
        guard let data = document.dataRepresentation() else { throw Failure.fixture }
        return data
    }
    /// PDFKit-authored link annotations serialize a degenerate zero-area /AP
    /// and a /DA key; the shipped read-only display profile correctly refuses
    /// that unprovable appearance form. Hand-author classic-xref bytes instead so
    /// every annotation key is owned and stays inside the static-border link
    /// admission profile: no /AP, only /A URI and /A GoTo actions. Independent
    /// PDFKit readback still verifies both links before any port/UI call.
    private static func linksPDF() throws -> Data {
        var objects = [Int: String](), order: [Int] = []
        func object(_ id: Int, _ body: String) { objects[id] = body; order.append(id) }
        func stream(_ text: String) -> String {
            let content = "BT\n/F1 14 Tf\n72 700 Td\n(\(text)) Tj\nET\n"
            return "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"
        }
        object(1, "<< /Type /Catalog /Pages 2 0 R >>")
        object(2, "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>")
        object(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R /Annots [7 0 R 8 0 R] >>")
        object(4, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 5 0 R >> >> /Contents 9 0 R >>")
        object(5, "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")
        object(6, stream("links page"))
        object(7, "<< /Type /Annot /Subtype /Link /Rect [100 600 250 630] /F 4 /Border [0 0 1] /A 10 0 R >>")
        object(8, "<< /Type /Annot /Subtype /Link /Rect [100 500 250 530] /F 4 /Border [0 0 1] /A 11 0 R >>")
        object(9, stream("internal destination"))
        object(10, "<< /S /URI /URI (https://example.com/path) >>")
        object(11, "<< /S /GoTo /D [4 0 R /XYZ 72 700 null] >>")
        var bytes = Data("%PDF-1.4\n".utf8)
        var offsets = [Int: Int]()
        for id in order {
            offsets[id] = bytes.count
            bytes.append(Data("\(id) 0 obj\n\(objects[id]!)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(order.count + 1)\n0000000000 65535 f \n".utf8))
        for id in order {
            bytes.append(Data(String(format: "%010d 00000 n \n", offsets[id]!).utf8))
        }
        bytes.append(Data("trailer\n<< /Size \(order.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    private static func checkText(_ data: Data, _ expected: [String]) throws {
        guard let document = PDFDocument(data: data), !document.isLocked, document.pageCount == expected.count else { throw Failure.fixture }
        for (index, text) in expected.enumerated() {
            guard let page = document.page(at: index), page.string?.contains(text) == true,
                  page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 612, height: 792) else { throw Failure.fixture }
        }
    }
    private static func draw(_ text: String, font name: String, at point: CGPoint, _ context: CGContext) throws {
        let font = CTFontCreateWithName(name as CFString, 14, nil)
        // Core Text substitutes missing fonts instead of returning nil. Verify the
        // resolved family and glyph coverage explicitly, rather than accepting fallback.
        let family = CTFontCopyFamilyName(font) as String
        guard family.caseInsensitiveCompare(name) == .orderedSame else { throw Failure.missingFont }
        var characters = Array(text.utf16), glyphs = [CGGlyph](repeating: 0, count: text.utf16.count)
        guard CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count) else { throw Failure.missingFont }
        context.textPosition = point
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text,
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]) as CFAttributedString)
        CTLineDraw(line, context)
    }
    private static func pdf(_ pages: [String], extra: ((CGContext, Int) throws -> Void)? = nil) throws -> Data {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data) else { throw Failure.fixture }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw Failure.fixture }
        for (index, text) in pages.enumerated() {
            context.beginPDFPage(nil)
            try draw(text, font: "Helvetica", at: CGPoint(x: 72, y: 700), context)
            try extra?(context, index)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }
    private static func bitmap(red: CGFloat, green: CGFloat, blue: CGFloat) throws -> CGImage {
        guard let context = CGContext(data: nil, width: 50, height: 50, bitsPerComponent: 8, bytesPerRow: 200,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.fixture }
        context.setFillColor(CGColor(red: red, green: green, blue: blue, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 50, height: 50))
        guard let image = context.makeImage() else { throw Failure.fixture }
        return image
    }
    private static func render(_ data: Data) throws -> [UInt8] {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider), let page = document.page(at: 1),
              let context = CGContext(data: nil, width: 612, height: 792, bitsPerComponent: 8, bytesPerRow: 612 * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.fixture }
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 612, height: 792))
        context.drawPDFPage(page)
        guard let pixels = context.data else { throw Failure.fixture }
        return Array(UnsafeBufferPointer(start: pixels.assumingMemoryBound(to: UInt8.self), count: 612 * 792 * 4))
    }
    private static func pixel(_ bytes: [UInt8], _ x: Int, _ y: Int) -> [UInt8] {
        // Bitmap rows are stored top-down; fixture rectangles use PDF lower-left coordinates.
        let offset = ((791 - y) * 612 + x) * 4
        return Array(bytes[offset..<(offset + 4)])
    }
}
