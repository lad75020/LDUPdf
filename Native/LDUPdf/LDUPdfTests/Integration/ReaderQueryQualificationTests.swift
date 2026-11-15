import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Requires the parent-owned readerQuery phase/codec and the real signed worker.
/// Never imports the worker module or substitutes a successful query port.
@MainActor final class ReaderQueryQualificationTests: XCTestCase {
    func testSignedLiteralSearchGeometrySteppingAndIsolation() async throws {
        try await withFixture { fixture, client in
            let a = try await T026QueryFiles.open(fixture, "a.pdf", pages: 3)
            let b = try await T026QueryFiles.open(fixture, "b.pdf", pages: 2)
            self.closeOnTeardown(a); self.closeOnTeardown(b)
            let result = try await self.query(a.request(.search(phrase: "ordinary literal phrase")), a, client)
            XCTAssertEqual(result.sessionID, a.session)
            XCTAssertEqual(result.revisionID, a.revision)
            XCTAssertEqual(result.matches.map(\.pageID), [a.manifest.pageIDs[0], a.manifest.pageIDs[2]])
            for hit in result.matches {
                XCTAssertEqual(hit.sessionID, a.session); XCTAssertEqual(hit.revisionID, a.revision)
                XCTAssertFalse(hit.engineObjectLocator.isEmpty); XCTAssertFalse(hit.contentFingerprint.isEmpty)
                XCTAssertFalse(hit.boundingQuads.isEmpty)
                try hit.validatePayload()
                for q in hit.boundingQuads {
                    for p in [q.lowerLeft, q.lowerRight, q.upperRight, q.upperLeft] {
                        XCTAssertTrue(p.x.isFinite && p.y.isFinite)
                        XCTAssertTrue((0...612).contains(p.x) && (0...792).contains(p.y))
                    }
                    XCTAssertGreaterThan(q.upperRight.x, q.lowerLeft.x)
                    XCTAssertGreaterThan(q.upperRight.y, q.lowerLeft.y)
                }
            }
            let next = try await self.query(a.request(.step(resultSetID: result.resultSetID, fromIndex: 0, delta: 1)), a, client)
            XCTAssertEqual(next.anchor?.pageID, a.manifest.pageIDs[2])
            let previous = try await self.query(a.request(.step(resultSetID: result.resultSetID, fromIndex: 1, delta: -1)), a, client)
            XCTAssertEqual(previous.anchor?.pageID, a.manifest.pageIDs[0])
            try await self.refuses(.unsupportedContent, a.request(.step(resultSetID: result.resultSetID, fromIndex: 1, delta: 1)), a, client)
            try await self.refuses(.unsupportedContent, a.request(.step(resultSetID: result.resultSetID, fromIndex: 0, delta: -1)), a, client)
            try await self.refuses(.revisionConflict, b.request(.step(resultSetID: result.resultSetID, fromIndex: 0, delta: 1)), b, client)
            let literal = try await self.query(a.request(.search(phrase: ".*")), a, client)
            XCTAssertTrue(literal.matches.isEmpty); XCTAssertNil(literal.anchor)
            let isolated = try await self.query(b.request(.search(phrase: "ordinary literal phrase")), b, client)
            XCTAssertTrue(isolated.matches.isEmpty)
            try await a.checkUnchanged(); try await b.checkUnchanged()
        }
    }

    func testSignedJumpManifestRevisionSourceAndCacheBounds() async throws {
        try await withFixture { fixture, client in
            let a = try await T026QueryFiles.open(fixture, "a.pdf", pages: 3)
            self.closeOnTeardown(a)
            let anchor = ReaderAnchor(pageID: a.manifest.pageIDs[2], point: PDFPoint(x: 72, y: 700))
            let jump = try await self.query(a.request(.jump(anchor: anchor)), a, client)
            XCTAssertEqual(jump.anchor, anchor)
            try await self.refuses(.unsupportedContent, a.request(.jump(anchor:
                ReaderAnchor(pageID: anchor.pageID, point: PDFPoint(x: 613, y: 700)))), a, client)
            try await self.refuses(.revisionConflict, a.request(.jump(anchor:
                ReaderAnchor(pageID: PageID(rawValue: UUID()), point: anchor.point))), a, client)
            let first = try await self.query(a.request(.search(phrase: "ordinary literal phrase")), a, client)
            let step = ReaderCommand.step(resultSetID: first.resultSetID, fromIndex: 0, delta: 1)
            try await self.refuses(.revisionConflict, a.request(step, revision: RevisionID(rawValue: UUID())), a, client)
            let foreign = PageManifest(pageIDs: (0..<3).map { _ in PageID(rawValue: UUID()) })
            try await self.refuses(.revisionConflict, a.request(step, manifest: foreign), a, client)
            try await self.refuses(.verificationFailed, a.request(.search(phrase: "phrase"),
                manifest: PageManifest(pageIDs: Array(a.manifest.pageIDs.prefix(2)))), a, client)
            try await self.refuses(.sourceChanged, a.request(.search(phrase: "phrase"), hash: String(repeating: "0", count: 64)), a, client)
            try await self.refuses(.revisionConflict, a.request(.step(resultSetID: UUID(), fromIndex: 0, delta: 1)), a, client)
            try await self.refuses(.unsupportedContent, a.request(.step(resultSetID: first.resultSetID, fromIndex: Int.max, delta: 1)), a, client)
            try await self.refuses(.resourceLimit, a.request(.search(phrase: String(repeating: "x", count: 4097))), a, client)
            // At most 16 sets: seventeen later successful searches must evict first.
            for _ in 0..<17 { _ = try await self.query(a.request(.search(phrase: "phrase")), a, client) }
            try await self.refuses(.revisionConflict, a.request(step), a, client)
            try await a.checkUnchanged()
        }
    }

    func testSignedLockedMalformedCancelledAndUnsupportedQueriesDoNotWrite() async throws {
        try await withFixture { fixture, client in
            do {
                let denied = try await T026QueryFiles.open(fixture, "denied.pdf", pages: 3)
                self.closeOnTeardown(denied)
                XCTFail("Denied fixture unexpectedly yielded a source descriptor")
            } catch let error as OperationError { XCTAssertEqual(error.code, .accessRevoked) }
            for (name, count, code) in [("locked.pdf", 3, OperationErrorCode.passwordRequired),
                                        ("invalid.pdf", 3, .invalidPDF)] {
                let file = try await T026QueryFiles.open(fixture, name, pages: count)
                self.closeOnTeardown(file)
                try await self.refuses(code, file.request(.search(phrase: "phrase")), file, client)
                try await file.checkUnchanged()
            }
            // Empty descriptor admission is an existing kernel precondition, not
            // a fabricated PDF producer result. Require refusal, no query/stage.
            let empty = try await T026QueryFiles.open(fixture, "empty.pdf", pages: 3)
            self.closeOnTeardown(empty)
            do {
                let reply = try await client.execute(empty.request(.search(phrase: "phrase")), credential: nil,
                    sources: [empty.source], stages: [])
                XCTAssertNotNil(reply.error); XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.stage)
            } catch let error as OperationError {
                XCTAssertTrue([OperationErrorCode.invalidPDF, .unsupportedContent].contains(error.code))
            }
            try await empty.checkUnchanged()
            let a = try await T026QueryFiles.open(fixture, "a.pdf", pages: 3)
            self.closeOnTeardown(a)
            for command in [ReaderCommand.view(state: ReaderViewState(display: .singlePage, zoom: 1, fit: .page, appearance: .system)),
                            .removeBookmark(id: UUID())] {
                try await self.refuses(.unsupportedContent, a.request(command), a, client)
            }
            let request = a.request(.search(phrase: "phrase"))
            let cancelled = Task { @MainActor () -> OperationErrorCode? in
                withUnsafeCurrentTask { $0?.cancel() }
                do { _ = try await client.execute(request, credential: nil, sources: [a.source], stages: []); return nil }
                catch { return (error as? OperationError)?.code }
            }
            let code = await cancelled.value
            XCTAssertEqual(code, .cancelled)
            try await a.checkUnchanged()
            // Mid-native cancellation needs the parent's deterministic kernel hold;
            // this selector claims only already-cancelled admission.
        }
    }

    func testSignedRotatedPageAndCommittedOutlineBinding() async throws {
        try await withFixture { fixture, client in
            let file = try await T026QueryFiles.outlinedAndRotated(fixture)
            self.closeOnTeardown(file)
            let anchor = ReaderAnchor(pageID: file.manifest.pageIDs[2], point: PDFPoint(x: 72, y: 700))
            let bookmark = ReaderBookmark(id: UUID(), title: "T026 chapter", anchor: anchor)
            let navigated = try await self.query(file.request(.navigateBookmark(id: bookmark.id), bookmarks: [bookmark]), file, client)
            XCTAssertEqual(navigated.anchor, anchor)
            let forged = ReaderBookmark(id: bookmark.id, title: bookmark.title,
                anchor: ReaderAnchor(pageID: file.manifest.pageIDs[0], point: anchor.point))
            try await self.refuses(.revisionConflict, file.request(.navigateBookmark(id: bookmark.id), bookmarks: [forged]), file, client)
            try await self.refuses(.revisionConflict, file.request(.navigateBookmark(id: UUID()), bookmarks: [bookmark]), file, client)
            let hits = try await self.query(file.request(.search(phrase: "ordinary literal phrase")), file, client)
            XCTAssertEqual(hits.matches.map(\.pageID), [file.manifest.pageIDs[0], file.manifest.pageIDs[2]])
            for hit in hits.matches {
                for q in hit.boundingQuads {
                    for p in [q.lowerLeft, q.lowerRight, q.upperRight, q.upperLeft] {
                        XCTAssertTrue(p.x.isFinite && p.y.isFinite)
                        XCTAssertTrue((0...612).contains(p.x) && (0...792).contains(p.y))
                    }
                }
            }
            try await file.checkUnchanged()
        }
    }

    func testWorkerCancellationAfterAdmittedNativeEntryDrainsBeforeFreshQuery() async throws {
        try await withFixture { fixture, client in
            let file = try await T026QueryFiles.open(fixture, "a.pdf", pages: 3)
            self.closeOnTeardown(file)
            let request = file.request(.search(phrase: "ordinary literal phrase"))
            client.armFoundationForQualification(.nativeEntered)
            let pending = Task { @MainActor in
                try await client.execute(request, credential: nil, sources: [file.source], stages: [])
            }
            var diagnosticStage = "observe"
            do {
                let deadline = ContinuousClock.now.advanced(by: .seconds(6))
                var reached = false
                while ContinuousClock.now < deadline {
                    do {
                        if let observation = try await client.controlFoundationForQualification(request.transport.operation.operationID, action: "observe"),
                           observation.phase == .nativeHeld {
                            XCTAssertTrue(observation.nativeEntered)
                            XCTAssertFalse(observation.nativeBalanced)
                            XCTAssertFalse(observation.wrote)
                            reached = true; break
                        }
                    } catch let error as OperationError where error.code == .resourceLimit { }
                    await Task.yield()
                }
                guard reached else { throw OperationError(code: .verificationFailed) }
                XCTAssertFalse(client.foundationDrained)
                diagnosticStage = "cancel"
                // Exercise the existing operation-correlated worker cancel seam.
                // Public Task cancellation instead aborts the channel and requires
                // explicit recovery; it is not claimed as clean cooperative drain.
                _ = try await client.controlFoundationForQualification(request.transport.operation.operationID, action: "cancel")
                diagnosticStage = "release"
                try await self.releaseControl(client, request.transport.operation.operationID)
                diagnosticStage = "terminal"
                let cancelled = try await pending.value
                XCTAssertEqual(cancelled.error?.code, .cancelled)
                XCTAssertNil(cancelled.readerQuery); XCTAssertNil(cancelled.stage)
                XCTAssertNotNil(cancelled.cleanup)
                XCTAssertTrue(client.foundationDrained)
                diagnosticStage = "fresh"
                let fresh = try await self.query(file.request(.search(phrase: "middle page")), file, client)
                XCTAssertEqual(fresh.matches.map(\.pageID), [file.manifest.pageIDs[1]])
                try await file.checkUnchanged()
            } catch {
                print("T026_CANCEL_FAILURE_AT_" + diagnosticStage + "_" + ((error as? OperationError)?.code.rawValue ?? "unknown"))
                pending.cancel()
                try? await self.releaseControl(client, request.transport.operation.operationID)
                _ = try? await pending.value
                throw error
            }
        }
    }

    func testSignedEncryptedUserAndOwnerSearchStepAndJumpKeepOriginalBytes() async throws {
        try await withFixture { fixture, client in
            let (file, user, owner) = try await T026QueryFiles.protected(fixture, allowCopy: true)
            self.closeOnTeardown(file)
            for (credential, role) in [(user, AuthenticatedRole.user), (owner, .owner)] {
                let search = try await self.authenticatedQuery(file.request(.search(phrase: "ordinary literal phrase")),
                    file, client, credential: credential, role: role, canCopy: true)
                XCTAssertEqual(search.matches.map(\.pageID), [file.manifest.pageIDs[0], file.manifest.pageIDs[2]])
                XCTAssertEqual(search.sessionID, file.session); XCTAssertEqual(search.revisionID, file.revision)
                for hit in search.matches {
                    try hit.validatePayload()
                    let fingerprint = T026QueryFiles.hash(Data((T026QueryFiles.hash(file.bytes) + ":"
                        + file.session.rawValue.uuidString + ":" + file.revision.rawValue.uuidString + ":"
                        + hit.pageID.rawValue.uuidString).utf8))
                    XCTAssertEqual(hit.contentFingerprint, fingerprint)
                }
                let next = try await self.authenticatedQuery(file.request(.step(resultSetID: search.resultSetID, fromIndex: 0, delta: 1)),
                    file, client, credential: credential, role: role, canCopy: true)
                XCTAssertEqual(next.resultSetID, search.resultSetID)
                XCTAssertEqual(next.matches, search.matches)
                XCTAssertEqual(next.anchor?.pageID, file.manifest.pageIDs[2])
                let previous = try await self.authenticatedQuery(file.request(.step(resultSetID: search.resultSetID, fromIndex: 1, delta: -1)),
                    file, client, credential: credential, role: role, canCopy: true)
                XCTAssertEqual(previous.anchor?.pageID, file.manifest.pageIDs[0])
                let anchor = ReaderAnchor(pageID: file.manifest.pageIDs[2], point: PDFPoint(x: 72, y: 700))
                let jump = try await self.authenticatedQuery(file.request(.jump(anchor: anchor)), file, client,
                    credential: credential, role: role, canCopy: true)
                XCTAssertEqual(jump.anchor, anchor); XCTAssertTrue(jump.matches.isEmpty)
            }
        }
    }

    func testSignedEncryptedMissingAndWrongCredentialsHavePreciseCleanReplies() async throws {
        try await withFixture { fixture, client in
            let (file, _, _) = try await T026QueryFiles.protected(fixture, allowCopy: true)
            self.closeOnTeardown(file)
            let wrong = try EphemeralPDFCredential(password: UUID().uuidString)
            let anchor = ReaderAnchor(pageID: file.manifest.pageIDs[2], point: PDFPoint(x: 72, y: 700))
            for (credential, code) in [(Optional<EphemeralPDFCredential>.none, OperationErrorCode.passwordRequired),
                                       (wrong, .authenticationFailed)] {
                for command in [ReaderCommand.search(phrase: "ordinary literal phrase"),
                                .step(resultSetID: UUID(), fromIndex: 0, delta: 1), .jump(anchor: anchor)] {
                    let reply = try await self.queryReply(file.request(command), file, client, credential: credential)
                    XCTAssertEqual(reply.error?.code, code)
                    XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.inspection)
                }
            }
        }
    }

    func testSignedEncryptedAuthoredCopyDenialBlocksUserAndOwnerSearchAndStepButAllowsJump() async throws {
        try await withFixture { fixture, client in
            let (file, user, owner) = try await T026QueryFiles.protected(fixture, allowCopy: false)
            self.closeOnTeardown(file)
            for (credential, role) in [(user, AuthenticatedRole.user), (owner, .owner)] {
                let anchor = ReaderAnchor(pageID: file.manifest.pageIDs[2], point: PDFPoint(x: 72, y: 700))
                let jump = try await self.authenticatedQuery(file.request(.jump(anchor: anchor)), file, client,
                    credential: credential, role: role, canCopy: false)
                XCTAssertEqual(jump.anchor, anchor); XCTAssertTrue(jump.matches.isEmpty)
                // No result exists for a copy-denied input. Policy must refuse
                // before cache lookup, including an owner whose SDK allows copy.
                for command in [ReaderCommand.search(phrase: "ordinary literal phrase"),
                                .step(resultSetID: UUID(), fromIndex: 0, delta: 1)] {
                    let reply = try await self.queryReply(file.request(command), file, client, credential: credential)
                    XCTAssertEqual(reply.error?.code, .permissionDenied)
                    XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.inspection)
                }
            }
        }
    }

    private func queryReply(_ request: FoundationStageRequest, _ file: T026QueryFiles,
                            _ client: DocumentWorkerClient, credential: EphemeralPDFCredential?) async throws -> FoundationStageReply {
        let source = try XCTUnwrap(request.transport.sources.first)
        XCTAssertEqual(source.revision.contentHash, T026QueryFiles.hash(file.bytes))
        XCTAssertEqual(source.identity.contentHash, source.revision.contentHash)
        XCTAssertEqual(source.byteCount, Int64(file.bytes.count))
        let reply = try await client.execute(request, credential: credential, sources: [file.source], stages: [])
        try reply.validate(for: request)
        let cleanup = try XCTUnwrap(reply.cleanup)
        try cleanup.validate(for: request)
        XCTAssertEqual(cleanup.received, 1); XCTAssertEqual(cleanup.closed, 1)
        XCTAssertNil(reply.stage); XCTAssertTrue(client.foundationDrained)
        XCTAssertEqual(reply.revision, source.revision)
        try await file.checkUnchanged()
        return reply
    }

    private func authenticatedQuery(_ request: FoundationStageRequest, _ file: T026QueryFiles,
                                    _ client: DocumentWorkerClient, credential: EphemeralPDFCredential,
                                    role: AuthenticatedRole, canCopy: Bool) async throws -> ReaderQueryResult {
        let reply = try await queryReply(request, file, client, credential: credential)
        XCTAssertNil(reply.error)
        let inspection = try XCTUnwrap(reply.inspection)
        XCTAssertEqual(inspection.source, request.transport.sources[0])
        XCTAssertEqual(inspection.pageCount, 3)
        XCTAssertTrue(inspection.permissions.encrypted); XCTAssertFalse(inspection.permissions.locked)
        XCTAssertEqual(inspection.permissions.authenticatedRole, role)
        XCTAssertEqual(inspection.permissions.canCopy, canCopy)
        // PDF's authored /P copying flag, independently inspected by the worker.
        XCTAssertEqual(inspection.authoredPermissions & (1 << 4) != 0, canCopy)
        return try XCTUnwrap(reply.readerQuery)
    }

    private func releaseControl(_ client: DocumentWorkerClient, _ id: UUID) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            do {
                _ = try await client.controlFoundationForQualification(id, action: "release")
                return
            } catch let error as OperationError where error.code == .resourceLimit { }
            await Task.yield()
        } while ContinuousClock.now < deadline
        throw OperationError(code: .verificationFailed)
    }

    private func query(_ request: FoundationStageRequest, _ file: T026QueryFiles,
                       _ client: DocumentWorkerClient) async throws -> ReaderQueryResult {
        let reply = try await client.execute(request, credential: nil, sources: [file.source], stages: [])
        XCTAssertNil(reply.error); XCTAssertNil(reply.stage); XCTAssertTrue(client.foundationDrained)
        return try XCTUnwrap(reply.readerQuery)
    }
    private func refuses(_ code: OperationErrorCode, _ request: FoundationStageRequest,
                         _ file: T026QueryFiles, _ client: DocumentWorkerClient) async throws {
        do {
            let reply = try await client.execute(request, credential: nil, sources: [file.source], stages: [])
            XCTAssertEqual(reply.error?.code, code); XCTAssertNil(reply.readerQuery); XCTAssertNil(reply.stage)
            XCTAssertTrue(client.foundationDrained)
        } catch let error as OperationError { XCTAssertEqual(error.code, code) }
        try await file.checkUnchanged()
    }
    private func closeOnTeardown(_ file: T026QueryFiles) {
        addTeardownBlock { try await file.finish() }
    }
    private func withFixture(_ body: @MainActor (ReaderOwnedFixtures, DocumentWorkerClient) async throws -> Void) async throws {
        let fixture = try await ReaderOwnedFixtures.make()
        // File teardown blocks run LIFO, before original fixture verification.
        addTeardownBlock { try await fixture.finish() }
        let client = DocumentWorkerClient()
        defer { client.close() }
        try await body(fixture, client)
    }
}

/// Test-local FD setup, never a host service or an alternate PDF engine.
/// Blocking fixture work is confined to a synchronous background task.
private nonisolated struct T026QueryFiles: Sendable {
    let source: FileHandle, stage: FileHandle, stageURL: URL
    let bytes: Data, identity: Data, stageIdentity: Data
    let session: SessionID, revision: RevisionID, manifest: PageManifest

    func request(_ command: ReaderCommand, revision override: RevisionID? = nil,
                 manifest overrideManifest: PageManifest? = nil, hash overrideHash: String? = nil,
                 bookmarks: [ReaderBookmark] = []) -> FoundationStageRequest {
        let revision = override ?? self.revision
        let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
            command: .reader(command: command), idempotencyKey: UUID())
        let hash = overrideHash ?? Self.hash(bytes)
        let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
            revision: RevisionBinding(revisionID: revision, contentHash: hash),
            identity: SourceIdentity(resourceIdentifier: identity, contentHash: hash), byteCount: Int64(bytes.count))
        return FoundationStageRequest(transport: WorkerTransportRequest(schemaVersion: 1, operation: operation,
            sources: [source], stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: stageIdentity,
                byteLimit: WorkerTransportCodec.maximumStageBytes)), manifest: overrideManifest ?? manifest,
            phase: .readerQuery, readerBookmarks: bookmarks)
    }
    static func open(_ fixture: ReaderOwnedFixtures, _ name: String, pages: Int) async throws -> Self {
        try await onLane {
            let url = fixture.url(name), stageURL = fixture.url("T026-stage-" + UUID().uuidString)
            let input = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard input >= 0 else { throw OperationError(code: .accessRevoked) }
            let output = Darwin.open(stageURL.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard output >= 0 else { _ = Darwin.close(input); throw OperationError(code: .verificationFailed) }
            do {
                return Self(source: FileHandle(fileDescriptor: input, closeOnDealloc: false),
                    stage: FileHandle(fileDescriptor: output, closeOnDealloc: false), stageURL: stageURL,
                    bytes: try Data(contentsOf: url), identity: try identity(input), stageIdentity: try identity(output),
                    session: SessionID(rawValue: UUID()), revision: RevisionID(rawValue: UUID()),
                    manifest: PageManifest(pageIDs: (0..<pages).map { _ in PageID(rawValue: UUID()) }))
            } catch {
                _ = Darwin.close(input); _ = Darwin.close(output); try? FileManager.default.removeItem(at: stageURL)
                throw error
            }
        }
    }
    static func outlinedAndRotated(_ fixture: ReaderOwnedFixtures) async throws -> Self {
        // A query fixture must not depend on the outline serializer under test.
        // Explicit PDF objects provide an independently authored rotated source.
        try await onLane {
            let texts = ["ordinary literal phrase", "middle page", "ordinary literal phrase"]
            let streams = texts.map { "BT /F1 14 Tf 72 700 Td (\($0)) Tj ET\n" }
            let objects = [
                "<< /Type /Catalog /Pages 2 0 R /Outlines 10 0 R >>",
                "<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>",
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Rotate 90 /Resources << /Font << /F1 6 0 R >> >> /Contents 7 0 R >>",
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 6 0 R >> >> /Contents 8 0 R >>",
                "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 6 0 R >> >> /Contents 9 0 R >>",
                "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
                "<< /Length \(streams[0].utf8.count) >>\nstream\n\(streams[0])endstream",
                "<< /Length \(streams[1].utf8.count) >>\nstream\n\(streams[1])endstream",
                "<< /Length \(streams[2].utf8.count) >>\nstream\n\(streams[2])endstream",
                "<< /Type /Outlines /First 11 0 R /Last 11 0 R /Count 1 >>",
                "<< /Title (T026 chapter) /Parent 10 0 R /Dest [5 0 R /XYZ 72 700 null] >>"
            ]
            var bytes = Data("%PDF-1.7\n".utf8), offsets = [0]
            for (index, object) in objects.enumerated() {
                offsets.append(bytes.count); bytes.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
            }
            let xref = bytes.count
            bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
            for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
            bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
            guard let check = PDFDocument(data: bytes), check.pageCount == 3,
                  check.page(at: 0)?.rotation == 90,
                  check.outlineRoot?.child(at: 0)?.label == "T026 chapter",
                  check.page(at: 0)?.string?.contains(texts[0]) == true,
                  check.page(at: 2)?.string?.contains(texts[2]) == true else {
                throw OperationError(code: .verificationFailed)
            }
            try bytes.write(to: fixture.url("T026-outline.pdf"), options: .withoutOverwriting)
        }
        return try await open(fixture, "T026-outline.pdf", pages: 3)
    }
    static func protected(_ fixture: ReaderOwnedFixtures, allowCopy: Bool) async throws
        -> (Self, EphemeralPDFCredential, EphemeralPDFCredential) {
        let name = "T026-protected-" + UUID().uuidString + ".pdf"
        let credentials = try await onLane {
            let original = try Data(contentsOf: fixture.url("a.pdf"))
            let document = try XCTUnwrap(PDFDocument(data: original))
            XCTAssertFalse(document.isLocked); XCTAssertEqual(document.pageCount, 3)
            let user = UUID().uuidString, owner = UUID().uuidString
            // Match StageTestFiles.protected's public SDK API: UInt mask boxed
            // as NSNumber, not an OptionSet or guessed write-option type.
            let access: UInt = allowCopy ? PDFAccessPermissions.allowsContentCopying.rawValue
                : PDFAccessPermissions.allowsDocumentChanges.rawValue
            let bytes = try XCTUnwrap(document.dataRepresentation(options: [
                PDFDocumentWriteOption.ownerPasswordOption.rawValue: owner,
                PDFDocumentWriteOption.userPasswordOption.rawValue: user,
                PDFDocumentWriteOption.accessPermissionsOption.rawValue: NSNumber(value: access)]))
            guard !bytes.isEmpty, Int64(bytes.count) <= WorkerTransportCodec.maximumInputBytes else {
                throw OperationError(code: .resourceLimit)
            }
            for (password, role) in [(user, PDFDocumentPermissions.user), (owner, .owner)] {
                let fresh = try XCTUnwrap(PDFDocument(data: bytes))
                XCTAssertTrue(fresh.isEncrypted); XCTAssertTrue(fresh.isLocked)
                XCTAssertFalse(fresh.unlock(withPassword: UUID().uuidString)); XCTAssertTrue(fresh.isLocked)
                // Assert only the result; never put a secret in assertion output.
                XCTAssertTrue(fresh.unlock(withPassword: password)); XCTAssertFalse(fresh.isLocked)
                XCTAssertEqual(fresh.permissionsStatus, role); XCTAssertEqual(fresh.pageCount, 3)
                if role == .user {
                    XCTAssertEqual(fresh.allowsCopying, allowCopy)
                    XCTAssertEqual(fresh.accessPermissions.rawValue & PDFAccessPermissions.allowsContentCopying.rawValue != 0, allowCopy)
                } else {
                    XCTAssertTrue(fresh.allowsCopying) // Owner SDK privilege must not bypass authored policy.
                }
                XCTAssertTrue(fresh.page(at: 0)?.string?.contains("ordinary literal phrase") == true)
                XCTAssertFalse(fresh.page(at: 1)?.string?.contains("ordinary literal phrase") == true)
                XCTAssertTrue(fresh.page(at: 2)?.string?.contains("ordinary literal phrase") == true)
            }
            // Only this synthetic file under the fixture's physical owned root
            // is authored. Worker input remains these original encrypted bytes.
            try bytes.write(to: fixture.url(name), options: .withoutOverwriting)
            return (try EphemeralPDFCredential(password: user), try EphemeralPDFCredential(password: owner))
        }
        return (try await open(fixture, name, pages: 3), credentials.0, credentials.1)
    }
    func checkUnchanged() async throws {
        try await Self.onLane {
            var stamp = stat(), input = stat()
            guard fstat(stage.fileDescriptor, &stamp) == 0, stamp.st_size == 0,
                  fstat(source.fileDescriptor, &input) == 0, input.st_size == Int64(bytes.count),
                  try Self.identity(stage.fileDescriptor) == stageIdentity,
                  try Self.identity(source.fileDescriptor) == identity else { throw OperationError(code: .verificationFailed) }
            var readback = Data(count: bytes.count)
            let count = readback.withUnsafeMutableBytes { pread(source.fileDescriptor, $0.baseAddress, $0.count, 0) }
            guard count == bytes.count, readback == bytes else { throw OperationError(code: .sourceChanged) }
        }
    }
    func finish() async throws {
        // Close even if readback fails, then let fixture teardown verify originals.
        var failure: (any Error)?
        do { try await checkUnchanged() } catch { failure = error }
        try await Self.onLane {
            defer { try? FileManager.default.removeItem(at: stageURL) }
            defer { try? stage.close() }
            try source.close()
        }
        if let failure { throw failure }
    }
    private static func identity(_ fd: Int32) throws -> Data {
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), s.st_nlink == 1 else {
            throw OperationError(code: .verificationFailed)
        }
        return Data([UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func onLane<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        // Fixture-only SDK work stays off MainActor; no worker queue is imported.
        try await Task.detached { try autoreleasepool(invoking: body) }.value
    }
}
