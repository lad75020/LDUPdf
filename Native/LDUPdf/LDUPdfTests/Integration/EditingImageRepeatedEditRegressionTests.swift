import CoreGraphics
import Foundation
import XCTest
@testable import LDUPdf

/// Ordinary host regression, source prepared only. Every edit must really
/// commit; attachments and constructor/prepare success are never PASS receipts.
@MainActor final class EditingImageRepeatedEditRegressionTests: XCTestCase {
    private typealias F = T038ImageRoundTripFixture

    func testFourCurrentImageMovesPreserveDistinctNeutralStatesThroughNewCopies() async throws {
        let files = try await Task.detached { try F.make(.move) }.value
        addTeardownBlock { try await Task.detached { try files.finish() }.value }
        let store = files.root.appendingPathComponent("repeated-host-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: store), workspaceURL: store,
                                               client: DocumentWorkerClient())
        // LIFO teardown drains the only worker before removing owned files,
        // including when opening, committing, observing or saving throws.
        addTeardownBlock { try await service.finish() }
        var session = try await service.open(.init(id: UUID(), selectedURL: files.sourceURL, role: .sourceRead))
        var prior = try await bytes(service, session), priorY = 30.0
        XCTAssertEqual(prior, files.source)
        attach(prior, "R0.pdf", "com.adobe.pdf")
        for (offset, y) in [90.0, 60.0, 150.0, 30.0].enumerated() {
            let step = offset + 1, role = "R\(step)"
            let hit = try await currentHit(service, session, y: priorY)
            let current = try XCTUnwrap(session.currentRevisionID)
            let command = EditorCommand(request: .init(operationID: UUID(), sessionID: session.sessionID,
                expectedRevisionID: current, command: .content(command: .moveImage(token: hit.token, bounds: F.quad(20, y))),
                idempotencyKey: UUID()), options: .image(resource: nil))
            guard case .prepared(let warning) = try await call(service, session, .prepare(command)), warning == nil else {
                throw OperationError(code: .verificationFailed)
            }
            let afterPrepare = try await service.snapshot(session: session.sessionID)
            XCTAssertEqual(afterPrepare, session)
            guard case .committed(let edited, let delta) = try await call(service, session, .apply(command, consent: nil)) else {
                throw OperationError(code: .verificationFailed)
            }
            let actual = try await bytes(service, edited)
            attach(actual, role + "-canonical.pdf", "com.adobe.pdf")
            let id = try XCTUnwrap(edited.currentRevisionID)
            let revision = try XCTUnwrap(edited.revisions.first { $0.revisionID == id })
            XCTAssertNotEqual(id, current); XCTAssertTrue(edited.dirty)
            XCTAssertEqual(edited.sessionID, session.sessionID); XCTAssertEqual(edited.sourceIdentity, session.sourceIdentity)
            XCTAssertEqual(edited.pageIDs, session.pageIDs); XCTAssertEqual(edited.permissionSnapshot, session.permissionSnapshot)
            XCTAssertEqual(edited.revisions.count, session.revisions.count + 1)
            XCTAssertEqual(revision.parentRevisionID, current); XCTAssertEqual(revision.verificationState, .verified)
            XCTAssertEqual(revision.triggeringOperationID, command.request.operationID)
            XCTAssertEqual(revision.contentHash, F.hash(actual)); XCTAssertEqual(revision.byteCount, Int64(actual.count))
            XCTAssertEqual(delta.baseRevisionID, current); XCTAssertEqual(delta.undoRevisionID, current)
            XCTAssertEqual(delta.newRevisionID, id); XCTAssertEqual(delta.affectedPageIDs, [session.pageIDs[0]])
            XCTAssertTrue(delta.affectedResourceIDs.isEmpty); XCTAssertTrue(delta.warnings.isEmpty)
            XCTAssertTrue(delta.preservationReport.lost.isEmpty)
            XCTAssertEqual(Set(delta.preservationReport.preserved), Set([PreservationAspect.pageOrder, .text,
                .annotations, .forms, .links, .metadata, .permissions]))
            let input = prior
            let facts = try await Task.detached { try T038RepeatedImageObservation.check(input, actual, y: y, step: step) }.value
            attach(try JSONEncoder().encode(facts), role + "-resource-facts.json", "public.json")
            _ = try await currentHit(service, edited, y: y)
            let destination = files.root.appendingPathComponent(role + "-new-copy.pdf")
            let saved = try await service.saveCopy(session: edited.sessionID, revision: id,
                selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
            let published = try await read(destination)
            attach(published, role + "-published.pdf", "com.adobe.pdf")
            XCTAssertEqual(published, actual); XCTAssertEqual(saved.currentRevisionID, id)
            XCTAssertEqual(saved.savedOutputRevisionID, id); XCTAssertFalse(saved.dirty)
            XCTAssertNil(service.publicationRequiringInspection)
            for url in [destination, files.sourceURL] {
                do {
                    _ = try await service.saveCopy(session: saved.sessionID, revision: id,
                        selection: .init(id: UUID(), selectedURL: url, role: .outputWrite), operationID: UUID())
                    XCTFail("Existing destination/source must refuse nameCollision")
                } catch { XCTAssertEqual((error as? OperationError)?.code, .nameCollision) }
            }
            let afterCollision = try await service.snapshot(session: saved.sessionID)
            let reread = try await read(destination), source = try await read(files.sourceURL)
            XCTAssertEqual(afterCollision, saved); XCTAssertEqual(reread, actual); XCTAssertEqual(source, files.source)
            let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
            XCTAssertNotEqual(reopened.sessionID, saved.sessionID); XCTAssertNotEqual(reopened.currentRevisionID, id)
            XCTAssertEqual(reopened.permissionSnapshot, saved.permissionSnapshot)
            let reopenedBytes = try await bytes(service, reopened)
            XCTAssertEqual(reopenedBytes, actual)
            _ = try await currentHit(service, reopened, y: y)
            // Admission/binding/dimensions only, with no service tile pixel claim.
            let presentation = try await service.presentationSnapshot(session: reopened.sessionID,
                revision: XCTUnwrap(reopened.currentRevisionID))
            let viewport = ReaderRenderRequest(pageID: reopened.pageIDs[0], pixelWidth: 200, pixelHeight: 200)
            let tile = try await service.renderPage(session: reopened.sessionID,
                revision: XCTUnwrap(reopened.currentRevisionID), viewport: viewport)
            try tile.validate(snapshot: presentation, viewport: viewport)
            XCTAssertEqual(tile.rgba.count, 200 * 200 * 4)
            XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
            // Continue the actual editing history; the independent reopened
            // session above has separately proven ordinary admission/current hit.
            session = try await service.snapshot(session: saved.sessionID)
            prior = actual; priorY = y
        }
    }

    private func currentHit(_ service: ReaderDocumentService, _ session: DocumentSession, y: Double) async throws -> ContentElement {
        guard case .elements(let values) = try await call(service, session,
            .hit(page: session.pageIDs[0], point: .init(x: 30, y: y + 10), kind: .image)),
            values.count == 1, let value = values.first, case .image(let image) = value.payload else {
            throw OperationError(code: .verificationFailed)
        }
        XCTAssertEqual(value.token.sessionID, session.sessionID); XCTAssertEqual(value.token.revisionID, session.currentRevisionID)
        XCTAssertEqual(value.token.pageID, session.pageIDs[0]); XCTAssertEqual(value.token.boundingQuads, [F.quad(20, y)])
        XCTAssertEqual(value.transform, try ContentTransformValue(a: 40, b: 0, c: 0, d: 20, tx: 20, ty: y))
        XCTAssertEqual(image.pixelWidth, 2); XCTAssertEqual(image.pixelHeight, 2)
        return value
    }
    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput) async throws -> EditorServiceResult {
        try await service.editor(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID), input: input, operationID: UUID())
    }
    private func bytes(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Data {
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        try snapshot.validate(); XCTAssertEqual(snapshot.contentHash, F.hash(snapshot.readOnlyData))
        return snapshot.readOnlyData
    }
    private func read(_ url: URL) async throws -> Data { try await Task.detached { try Data(contentsOf: url) }.value }
    private func attach(_ data: Data, _ role: String, _ type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = "T038-image-repeated-" + role; attachment.lifetime = .keepAlways; add(attachment)
    }
}

/// CG handles stay in these synchronous calls. Alias relations compare names
/// within each document, never absolute object IDs across serializations.
private nonisolated enum T038RepeatedImageObservation {
    struct Facts: Codable, Sendable {
        let step: Int
        let beforeNeutralAliases, afterNeutralAliases: [String: [String]]
        let originalXObjectAliases: [String: [String]]
        let newNames: [String]
    }
    static func check(_ before: Data, _ after: Data, y: Double, step: Int) throws -> Facts {
        let a = try T034Observation.observe(before, selectedPage: 0, safePoint: {})
        let b = try T034Observation.observe(after, selectedPage: 0, safePoint: {})
        guard a.pages.count == 2, b.pages.count == 2, a.images.count == 2, b.images.count == 2 else {
            throw OperationError(code: .verificationFailed)
        }
        XCTAssertEqual(b.catalog, a.catalog); XCTAssertEqual(b.info, a.info); XCTAssertEqual(b.pages[1], a.pages[1])
        XCTAssertEqual(b.pages[0].attributes, a.pages[0].attributes)
        XCTAssertEqual(b.pages[0].geometry, a.pages[0].geometry); XCTAssertEqual(b.pages[0].inheritance, a.pages[0].inheritance)
        for (key, value) in a.pages[0].resources where key != "ExtGState" { XCTAssertEqual(b.pages[0].resources[key], value) }
        let old = try states(a.pages[0].resources["ExtGState"]), new = try states(b.pages[0].resources["ExtGState"])
        for (name, value) in old { XCTAssertEqual(new[name], value) }
        let added = Set(new.keys).subtracting(old.keys)
        XCTAssertFalse(added.isEmpty, "This regression must exercise an actual new generated neutral state at every step")
        for name in added {
            XCTAssertTrue(T034Observation.isDefaultGraphics(try XCTUnwrap(new[name])))
            XCTAssertTrue(b.images.contains { $0.defaultGraphicsNames.contains(name) })
        }
        let oldAliases = try stateAliases(before, names: Set(old.keys))
        let retainedAliases = try stateAliases(after, names: Set(old.keys))
        let allAliases = try stateAliases(after, names: Set(new.keys))
        XCTAssertEqual(retainedAliases, oldAliases)
        if step >= 3 { XCTAssertGreaterThanOrEqual(Set(oldAliases.values).count, 2, "R3/R4 must start with distinct value-equal ORIGINAL states") }
        for name in added { XCTAssertTrue(Set(try XCTUnwrap(allAliases[name])).isDisjoint(with: old.keys)) }
        XCTAssertGreaterThan(Set(allAliases.values).count, Set(oldAliases.values).count)
        let oldX = try xObjectAliases(before), newX = try xObjectAliases(after)
        XCTAssertEqual(newX, oldX)
        XCTAssertEqual(oldX["0/Shared"], ["0/Shared", "1/Shared"])
        XCTAssertEqual(oldX["0/Unused"], ["0/Unused", "1/Unused"])
        XCTAssertEqual(b.images[0].matrix, try T034Matrix([40,0,0,20,20,y]))
        XCTAssertEqual(b.images[1].matrix, try T034Matrix([40,0,0,20,80,30]))
        for i in 0..<2 {
            XCTAssertEqual(b.images[i].crop, T034Observation.unit)
            XCTAssertEqual(b.images[i].graph, a.images[i].graph); XCTAssertEqual(b.images[i].payload, a.images[i].payload)
        }
        let retained: (T034Observation.Layer) -> Bool = { if case .retained = $0 { true } else { false } }
        XCTAssertEqual(b.layers.filter(retained), a.layers.filter(retained))
        return Facts(step: step, beforeNeutralAliases: oldAliases, afterNeutralAliases: allAliases,
                     originalXObjectAliases: newX, newNames: added.sorted())
    }
    private static func states(_ value: T034PDFValue?) throws -> [String: T034PDFValue] {
        guard let value else { return [:] }
        guard case .dictionary(let entries) = value else { throw OperationError(code: .verificationFailed) }
        for value in entries.values { XCTAssertTrue(T034Observation.isDefaultGraphics(value)) }
        return entries
    }
    private static func document(_ bytes: Data) throws -> CGPDFDocument {
        try XCTUnwrap(CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) })
    }
    private static func resources(_ document: CGPDFDocument, _ page: Int) throws -> CGPDFDictionaryRef {
        let dictionary = try XCTUnwrap(document.page(at: page + 1)?.dictionary)
        var resources: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources else {
            throw OperationError(code: .verificationFailed)
        }
        return resources
    }
    private static func stateAliases(_ bytes: Data, names: Set<String>) throws -> [String: [String]] {
        let doc = try document(bytes)
        defer { withExtendedLifetime(doc) {} }
        if names.isEmpty { return [:] }
        var dictionary: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(try resources(doc, 0), "ExtGState", &dictionary), let dictionary else {
            throw OperationError(code: .verificationFailed)
        }
        var handles: [String: CGPDFDictionaryRef] = [:]
        for name in names {
            var value: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dictionary, name, &value), let value else { throw OperationError(code: .verificationFailed) }
            handles[name] = value
        }
        return handles.mapValues { value in handles.keys.filter { handles[$0] == value }.sorted() }
    }
    private static func xObjectAliases(_ bytes: Data) throws -> [String: [String]] {
        let doc = try document(bytes)
        defer { withExtendedLifetime(doc) {} }
        var handles: [String: CGPDFStreamRef] = [:]
        for page in 0..<2 {
            var dictionary: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(try resources(doc, page), "XObject", &dictionary), let dictionary else {
                throw OperationError(code: .verificationFailed)
            }
            for name in ["Shared", "Unused"] {
                var value: CGPDFStreamRef?
                guard CGPDFDictionaryGetStream(dictionary, name, &value), let value else { throw OperationError(code: .verificationFailed) }
                handles["\(page)/\(name)"] = value
            }
        }
        return handles.mapValues { value in handles.keys.filter { handles[$0] == value }.sorted() }
    }
}
