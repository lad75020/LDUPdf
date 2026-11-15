import Foundation
import XCTest
@testable import LDUPdf

/// Source-only T038 regression candidates. Only CURRENT normal host APIs are
/// referenced, so tests can be integrated/compiled before production candidates.
@MainActor final class EditingTypedURIRouteTests: XCTestCase {
    private typealias F = T038TypedURIFixture

    func testOwnedUINoInfoAddChangeRemoveHistoryAndNewCopies() async throws {
        try await withHost(try F.ownedUIInput(), label: "owned-ui-no-info", shared: false) { service, original, files, record in
            let r0 = try await self.bytes(service, original)
            let retained = try await self.hit(service, original, page: 0, x: 110, y: 610, uri: "https://example.com/path")
            record.value["phase"] = "unsafe-user-target-refusal-before-valid-Add"
            for uri in ["javascript:alert(1)", "https://example.com/%250a", "https://example.com/%255c", "https://u:p@example.com/"] {
                let bad = try self.command(original, .addLink(pageID: original.pageIDs[0], bounds: F.quad(350, 600), target: .web(url: uri)))
                await self.refuses(.unsupportedContent) { _ = try await self.call(service, original, .apply(bad, consent: nil)) }
            }
            let unchanged = try await service.snapshot(session: original.sessionID)
            let unchangedBytes = try await self.bytes(service, unchanged)
            record.capture(unchangedBytes, "after-unsafe-current.pdf")
            XCTAssertEqual(unchanged, original); XCTAssertEqual(unchangedBytes, r0)
            let add = try self.command(original, .addLink(pageID: original.pageIDs[0], bounds: F.quad(350, 600), target: .web(url: "https://example.com/added")))
            let r1 = try await self.stage(service, original, add, files, record, role: "add", page: 0, index: 2, change: .add,
                uri: "https://example.com/added", shared: false)
            let current = try await self.hit(service, r1, page: 0, x: 360, y: 610, uri: "https://example.com/added")
            // A genuine R0 token cannot become current by wrapping a new request.
            let stale = try self.command(r1, .removeElement(token: retained.token))
            let beforeStale = try await self.bytes(service, r1)
            await self.refuses(.revisionConflict) { _ = try await self.call(service, r1, .apply(stale, consent: nil)) }
            let afterStale = try await service.snapshot(session: r1.sessionID)
            let afterStaleBytes = try await self.bytes(service, afterStale)
            record.capture(afterStaleBytes, "after-stale-current.pdf")
            XCTAssertEqual(afterStale, r1); XCTAssertEqual(afterStaleBytes, beforeStale)
            let change = try self.command(r1, .changeLink(token: current.token, target: .web(url: "https://example.com/edited")))
            let r2 = try await self.stage(service, r1, change, files, record, role: "change", page: 0, index: 2, change: .change,
                uri: "https://example.com/edited", shared: false)
            let selected = try await self.hit(service, r2, page: 0, x: 360, y: 610, uri: "https://example.com/edited")
            let remove = try self.command(r2, .removeElement(token: selected.token))
            let r3 = try await self.stage(service, r2, remove, files, record, role: "remove", page: 0, index: 2, change: .remove,
                uri: nil, shared: false)
            guard case .elements(let absent) = try await self.call(service, r3, .hit(page: r3.pageIDs[0], point: .init(x: 360, y: 610), kind: .link)) else {
                throw OperationError(code: .verificationFailed)
            }
            XCTAssertTrue(absent.isEmpty)
            _ = try await self.hit(service, r3, page: 0, x: 110, y: 610, uri: "https://example.com/path")
            XCTAssertEqual(r3.revisions.count, original.revisions.count + 3)
        }
    }

    func testInfoPrivateDatesBothIDProfilesAndSharedIndirectActionChangeRemove() async throws {
        for ids in [false, true] {
            let source = F.sharedActionInput(existingIDs: ids)
            let sourceObservation = try await Task.detached { try F.observe(source, shared: true) }.value
            XCTAssertEqual(sourceObservation.idsPresent, ids)
            try await withHost(source, label: "shared-info-ids-\(ids)", shared: true) { service, original, files, record in
                let selected = try await self.hit(service, original, page: 0, x: 110, y: 610, uri: "https://example.com/path")
                let change = try self.command(original, .changeLink(token: selected.token, target: .web(url: "http://example.org/changed?q=1#two")))
                let r1 = try await self.stage(service, original, change, files, record, role: "selected-shared-action-change", page: 0, index: 0,
                    change: .change, uri: "http://example.org/changed?q=1#two", shared: true)
                _ = try await self.hit(service, r1, page: 1, x: 110, y: 610, uri: "https://example.com/path")
                let current = try await self.hit(service, r1, page: 0, x: 110, y: 610, uri: "http://example.org/changed?q=1#two")
                let remove = try self.command(r1, .removeElement(token: current.token))
                let r2 = try await self.stage(service, r1, remove, files, record, role: "selected-web-remove", page: 0, index: 0,
                    change: .remove, uri: nil, shared: true)
                _ = try await self.hit(service, r2, page: 1, x: 110, y: 610, uri: "https://example.com/path")
            }
        }
    }

    func testPageTwoURIAddAndAdmittedInternalToWebConversion() async throws {
        try await withHost(F.sharedActionInput(existingIDs: true), label: "page-two-and-conversion", shared: true) { service, original, files, record in
            let add = try self.command(original, .addLink(pageID: original.pageIDs[1], bounds: F.quad(350, 600), target: .web(url: "https://example.org/page-two")))
            let r1 = try await self.stage(service, original, add, files, record, role: "page-two-add", page: 1, index: 1, change: .add,
                uri: "https://example.org/page-two", shared: true)
            _ = try await self.hit(service, r1, page: 1, x: 360, y: 610, uri: "https://example.org/page-two")
            guard case .elements(let values) = try await self.call(service, r1, .hit(page: r1.pageIDs[0], point: .init(x: 110, y: 510), kind: .link)) else {
                throw OperationError(code: .verificationFailed)
            }
            let internalLink = try XCTUnwrap(values.first)
            guard case .link(let descriptor) = internalLink.payload, case .internal(let anchor) = descriptor.target else {
                throw OperationError(code: .verificationFailed)
            }
            XCTAssertEqual(anchor.pageID, r1.pageIDs[1]); XCTAssertEqual(anchor.kind, .xyz)
            let conversion = try self.command(r1, .changeLink(token: internalLink.token, target: .web(url: "https://example.org/converted")))
            _ = try await self.stage(service, r1, conversion, files, record, role: "internal-to-web", page: 0, index: 1, change: .change,
                uri: "https://example.org/converted", shared: true)
        }
    }

    private nonisolated struct Files: Sendable { let root: URL, source: Data; var sourceURL: URL { root.appendingPathComponent("original.pdf") } }
    @MainActor private final class Record {
        let owner: EditingTypedURIRouteTests, label: String
        var value: [String: Any] = ["sourceOnlyAuthorship": true, "qualification": "Consult actual XCTest results; attachments are observations, not acceptance"]
        var artifacts: [[String: Any]] = []
        init(_ owner: EditingTypedURIRouteTests, _ label: String) { self.owner = owner; self.label = label }
        func capture(_ bytes: Data, _ role: String, type: String = "com.adobe.pdf") {
            let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
            attachment.name = "T038-typed-uri-" + label + "-" + role; attachment.lifetime = .keepAlways; owner.add(attachment)
            artifacts.append(["role": role, "sha256": F.hash(bytes), "byteCount": bytes.count])
        }
        func finish() {
            value["artifacts"] = artifacts
            do { capture(try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]), "partial-receipt.json", type: "public.json") }
            catch { XCTFail("Cannot attach actual partial typed URI receipt") }
        }
    }
    private func withHost(_ source: Data, label: String, shared: Bool,
                          _ body: (ReaderDocumentService, DocumentSession, Files, Record) async throws -> Void) async throws {
        let record = Record(self, label); defer { record.finish() }
        record.value["phase"] = "fixture-written; normal-open-unreached"
        record.capture(source, "SOURCE.pdf")
        let files = try await Task.detached {
            let root = try physicalTestTemporaryDirectory().appendingPathComponent("T038-typed-uri-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            do { try source.write(to: root.appendingPathComponent("original.pdf"), options: .withoutOverwriting) }
            catch { try? FileManager.default.removeItem(at: root); throw error }
            return Files(root: root, source: source)
        }.value
        addTeardownBlock { try await Task.detached { try FileManager.default.removeItem(at: files.root) }.value }
        let store = files.root.appendingPathComponent("host-store")
        let service = try ReaderDocumentService(store: SessionStore(rootURL: store), workspaceURL: store, client: DocumentWorkerClient())
        addTeardownBlock { try await service.finish() }
        do {
            let original = try await service.open(.init(id: UUID(), selectedURL: files.sourceURL, role: .sourceRead))
            record.value["sourceSession"] = try json(original)
            let canonical = try await capturedBytes(service, original, record, "SOURCE-CANONICAL.pdf")
            record.value["phase"] = "normal-open-returned; first-readable-unreached"
            try await readable(service, original)
            record.value["phase"] = "first-readable; first-edit-unreached"
            XCTAssertEqual(canonical, source)
            let observedSource = try await Task.detached { try F.observe(source, shared: shared) }.value
            record.value["sourcePhysicalObservation"] = try json(observedSource)
            XCTAssertEqual(observedSource.infoPresent, shared)
            if !shared { XCTAssertFalse(observedSource.idsPresent) }
            try await body(service, original, files, record)
            let retainedSource = try await read(files.sourceURL)
            record.capture(retainedSource, "SOURCE-AFTER.pdf")
            XCTAssertEqual(retainedSource, source); XCTAssertTrue(service.client.foundationDrained); XCTAssertFalse(service.cleanupUncertain)
            record.value["phase"] = "body-reached-end; consult-XCTest-result"
        } catch {
            record.value["thrownCode"] = (error as? OperationError)?.code.rawValue ?? "other-error"
            record.capture(try await read(files.sourceURL), "SOURCE-AT-FAILURE.pdf")
            throw error
        }
    }
    private func stage(_ service: ReaderDocumentService, _ base: DocumentSession, _ command: EditorCommand,
                       _ files: Files, _ record: Record, role: String, page: Int, index: Int, change: T035Conservation.Change,
                       uri: String?, shared: Bool) async throws -> DocumentSession {
        let before = try await bytes(service, base), revision = try XCTUnwrap(base.currentRevisionID)
        record.value["phase"] = role + ":prepare"
        record.value[role + ":request"] = try json(command.request)
        do {
            guard case .prepared(let warning) = try await call(service, base, .prepare(command)), warning == nil else {
                throw OperationError(code: .verificationFailed)
            }
            record.value["phase"] = role + ":apply"
            guard case .committed(let edited, let delta) = try await call(service, base, .apply(command, consent: nil)) else {
                throw OperationError(code: .verificationFailed)
            }
            // Capture actual commit/delta BEFORE any snapshot validation or
            // preservation assertion; snapshot bytes are attached before validate.
            record.value[role + ":commit"] = try json(edited); record.value[role + ":delta"] = try json(delta)
            let canonical = try await capturedBytes(service, edited, record, role + "-CANONICAL.pdf")
            let id = try XCTUnwrap(edited.currentRevisionID)
            record.value["phase"] = role + ":actual-commit; publication-unreached"
            let destination = files.root.appendingPathComponent(role + "-new-copy.pdf")
            let saved = try await service.saveCopy(session: edited.sessionID, revision: id,
                selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
            let published = try await read(destination)
            record.capture(published, role + "-ACTUAL-PUBLISHED.pdf")
            record.value[role + ":saved"] = try json(saved)
            record.value["phase"] = role + ":published; fresh-reopen-unreached"
            let reopened = try await service.open(.init(id: UUID(), selectedURL: destination, role: .sourceRead))
            record.value[role + ":reopened"] = try json(reopened)
            let reopenedBytes = try await capturedBytes(service, reopened, record, role + "-FRESH-REOPEN.pdf")
            try await readable(service, reopened)
            if let uri {
                let selected = try await hit(service, reopened, page: page, x: change == .add ? 360 : (index == 2 ? 360 : 110),
                    y: role == "internal-to-web" ? 510 : 610, uri: uri)
                record.value[role + ":reopenedCurrentToken"] = try json(selected.token)
            }
            XCTAssertEqual(published, canonical); XCTAssertEqual(reopenedBytes, canonical)
            XCTAssertEqual(saved.currentRevisionID, id); XCTAssertEqual(saved.savedOutputRevisionID, id); XCTAssertFalse(saved.dirty)
            XCTAssertNotEqual(reopened.sessionID, base.sessionID)
            XCTAssertEqual(edited.sourceIdentity, base.sourceIdentity); XCTAssertEqual(edited.pageIDs, base.pageIDs)
            XCTAssertEqual(edited.permissionSnapshot, base.permissionSnapshot)
            let newRevision = try XCTUnwrap(edited.revisions.first { $0.revisionID == id })
            XCTAssertEqual(newRevision.parentRevisionID, revision); XCTAssertEqual(newRevision.contentHash, F.hash(canonical))
            XCTAssertEqual(newRevision.verificationState, .verified); XCTAssertEqual(newRevision.byteCount, Int64(canonical.count))
            XCTAssertEqual(delta.baseRevisionID, revision); XCTAssertEqual(delta.newRevisionID, id); XCTAssertEqual(delta.undoRevisionID, revision)
            XCTAssertEqual(delta.affectedPageIDs, [base.pageIDs[page]], "Literal selected page, including non-first-page Add")
            record.value[role + ":physicalObservation"] = try json(try await Task.detached {
                try F.checkDelta(before, canonical, page: page, index: index, change: change, uri: uri, shared: shared)
            }.value)
            _ = try await Task.detached { try F.checkDelta(before, published, page: page, index: index, change: change, uri: uri, shared: shared) }.value
            _ = try await Task.detached { try F.checkDelta(before, reopenedBytes, page: page, index: index, change: change, uri: uri, shared: shared) }.value
            let undone = try await service.undo(session: saved.sessionID, revision: id, redo: false, operationID: UUID())
            let undoBytes = try await bytes(service, undone); record.capture(undoBytes, role + "-UNDO.pdf")
            XCTAssertEqual(undone.currentRevisionID, revision); XCTAssertEqual(undoBytes, before)
            let redone = try await service.undo(session: saved.sessionID, revision: revision, redo: true, operationID: UUID())
            let redoBytes = try await bytes(service, redone); record.capture(redoBytes, role + "-REDO.pdf")
            XCTAssertEqual(redone.currentRevisionID, id); XCTAssertEqual(redoBytes, canonical)
            XCTAssertEqual(redone.revisions, saved.revisions)
            await refuses(.nameCollision) {
                _ = try await service.saveCopy(session: saved.sessionID, revision: id,
                    selection: .init(id: UUID(), selectedURL: destination, role: .outputWrite), operationID: UUID())
            }
            let stillPublished = try await read(destination), stillOriginal = try await read(files.sourceURL)
            XCTAssertEqual(stillPublished, published); XCTAssertEqual(stillOriginal, files.source)
            record.value["phase"] = role + ":history-publication-oracles-reached-end"
            return try await service.snapshot(session: saved.sessionID)
        } catch {
            // Preserve the actual partial host state even when prepare/apply or
            // later readback throws; do not fabricate an expected candidate.
            if let current = try? await service.snapshot(session: base.sessionID) {
                record.value[role + ":partialCurrentSession"] = try? json(current)
                _ = try? await capturedBytes(service, current, record, role + "-PARTIAL-CURRENT.pdf")
            }
            throw error
        }
    }
    private func command(_ session: DocumentSession, _ value: EditingCommand) throws -> EditorCommand {
        .init(request: .init(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: try XCTUnwrap(session.currentRevisionID),
            command: .content(command: value), idempotencyKey: UUID()), options: .content(resource: nil))
    }
    private func call(_ service: ReaderDocumentService, _ session: DocumentSession, _ input: EditorServiceInput) async throws -> EditorServiceResult {
        try await service.editor(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID), input: input, operationID: UUID())
    }
    private func bytes(_ service: ReaderDocumentService, _ session: DocumentSession) async throws -> Data {
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        try snapshot.validate(); return snapshot.readOnlyData
    }
    private func capturedBytes(_ service: ReaderDocumentService, _ session: DocumentSession, _ record: Record, _ role: String) async throws -> Data {
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: XCTUnwrap(session.currentRevisionID))
        record.capture(snapshot.readOnlyData, role)
        try snapshot.validate(); return snapshot.readOnlyData
    }
    private func readable(_ service: ReaderDocumentService, _ session: DocumentSession) async throws {
        let revision = try XCTUnwrap(session.currentRevisionID)
        let snapshot = try await service.presentationSnapshot(session: session.sessionID, revision: revision)
        for page in session.pageIDs {
            let viewport = ReaderRenderRequest(pageID: page, pixelWidth: 306, pixelHeight: 396)
            let tile = try await service.renderPage(session: session.sessionID, revision: revision, viewport: viewport)
            try tile.validate(snapshot: snapshot, viewport: viewport)
            XCTAssertEqual(tile.rgba.count, 306*396*4); XCTAssertNotEqual(tile.rgba, Data(repeating: 255, count: 306*396*4))
        }
    }
    private func hit(_ service: ReaderDocumentService, _ session: DocumentSession, page: Int, x: Double, y: Double, uri: String) async throws -> ContentElement {
        guard case .elements(let values) = try await call(service, session, .hit(page: session.pageIDs[page], point: .init(x: x, y: y), kind: .link)),
              values.count == 1, let value = values.first, case .link(let descriptor) = value.payload else { throw OperationError(code: .verificationFailed) }
        XCTAssertEqual(descriptor.target, .web(url: uri)); XCTAssertEqual(value.token.sessionID, session.sessionID)
        XCTAssertEqual(value.token.revisionID, session.currentRevisionID); XCTAssertEqual(value.token.pageID, session.pageIDs[page])
        return value
    }
    private func refuses(_ code: OperationErrorCode, _ body: () async throws -> Void) async {
        do { try await body(); XCTFail("Expected \(code.rawValue)") }
        catch { XCTAssertEqual((error as? OperationError)?.code, code) }
    }
    private func read(_ url: URL) async throws -> Data { try await Task.detached { try Data(contentsOf: url) }.value }
    private func json<T: Encodable>(_ value: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: [.fragmentsAllowed]) }
}
