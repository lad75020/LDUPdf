import CryptoKit
import Foundation
import XCTest
@testable import LDUPdf

// Retained T008 safety cases + two owner-scope RED additions; GREEN execution UNRUN.
// Historical T008 evidence remains under Documentation/Evidence/Resume17.
// Injected EACCES/ENOSPC
// exercise service error handling; signed sandbox revocation, real full-volume and
// process-kill/power-loss qualification remain downstream (T023/Q0/Q9/Q11).
// No MainActor annotation: test filesystem work belongs to SafetyOwnedFiles.
nonisolated final class OutputSafetyTests: XCTestCase {
    func testOperationOnlySaveURLResolvesWithoutBookmarkOrExistingFile() async throws {
        try await withSafetyFixture { fixture in
            let selection = FileAccessSelection(id: fixture.destinationGrant.id, selectedOutputURL: fixture.destinationURL)
            XCTAssertTrue(selection.bookmark.isEmpty)
            XCTAssertEqual(selection.role, .outputWrite)
            let resolved = try await FoundationFileAccessScopeProvider().resolve(selection)
            XCTAssertEqual(resolved.selectionID, selection.id)
            XCTAssertEqual(resolved.url, fixture.destinationURL)
            XCTAssertFalse(resolved.isStale)
            try await fixture.assertSourceUnchanged()
            let inventory = try await fixture.files.temporaryInventory()
            XCTAssertNil(inventory["destination/output.pdf"])
        }
    }

    func testNewCopyPublishesToOperationOnlySelectedURL() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            let original = fixture.request()
            let request = OutputPublicationRequest(transactionID: original.transactionID,
                source: original.source, expectedSource: original.expectedSource,
                destination: FileAccessSelection(id: original.destination.id, selectedOutputURL: fixture.destinationURL),
                artifact: original.artifact, intent: .newCopy)
            let result = await safetyResult { try await lane.publisher.publish(request) }
            if let receipt = SafetyAssert.success(result) {
                SafetyAssert.receipt(receipt, request: request, bytes: fixture.outputBytes)
            }
            let bytes = try await fixture.files.bytes(at: fixture.destinationURL)
            XCTAssertEqual(bytes, fixture.outputBytes)
            try await fixture.assertSourceUnchanged()
            await SafetyAssert.balanced(lane.scopes, required: [fixture.sourceGrant.id, fixture.destinationGrant.id])
        }
    }

    // Owner-approved T013 reset: these two additions also use the OLD public API.
    // Parent must execute them against the archived prototype to establish RED.
    func testConfirmedReplacementIsUnavailableAndNeverTouchesOriginal() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane(destination: fixture.sourceURL)
            let request = fixture.request(replacing: true)
            let result = await safetyResult { try await lane.publisher.publish(request) }
            SafetyAssert.error(result, .unsupportedContent)
            try await fixture.assertSourceUnchanged()
            let artifact = try await fixture.files.bytes(at: fixture.artifactURL)
            XCTAssertEqual(artifact, fixture.outputBytes)
            let trace = await lane.scopes.trace()
            XCTAssertTrue(trace.resolved.isEmpty)
            XCTAssertTrue(trace.startAttempts.isEmpty)
            let events = await lane.io.events()
            XCTAssertTrue(events.isEmpty)
            await SafetyAssert.balanced(lane.scopes)
        }
    }

    func testSuccessfulSaveCopyLeavesNoPersistentJournalOrOutputAuthority() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            let request = fixture.request()
            let result = await safetyResult { try await lane.publisher.publish(request) }
            if let receipt = SafetyAssert.success(result) {
                SafetyAssert.receipt(receipt, request: request, bytes: fixture.outputBytes)
                XCTAssertNil(receipt.backupURL)
            }
            try await fixture.assertSourceUnchanged()
            let inventory = try await fixture.files.temporaryInventory()
            XCTAssertEqual(Set(inventory.keys), ["private/verified-input.pdf", "destination/output.pdf"])
            XCTAssertEqual(inventory["private/verified-input.pdf"], fixture.outputBytes)
            XCTAssertEqual(inventory["destination/output.pdf"], fixture.outputBytes)
            await SafetyAssert.balanced(lane.scopes, required: [fixture.sourceGrant.id, fixture.destinationGrant.id])
        }
    }

    func testSelectedSourceReadReturnsActualBytesAndBalancesScope() async throws {
        try await withSafetyFixture { fixture in
            let scopes = fixture.makeScopes()
            let io = SafetyIOProbe(files: fixture.files, scopes: scopes, sourceID: fixture.sourceGrant.id)
            let store = FileGrantStore(scopeProvider: scopes, ioObserver: io)
            let result = await safetyResult {
                try await store.readSnapshot(for: fixture.sourceGrant, operationID: UUID())
            }
            if let snapshot = SafetyAssert.success(result) {
                XCTAssertEqual(snapshot.bytes, fixture.originalBytes)
                XCTAssertEqual(snapshot.fingerprint, fixture.sourceFingerprint)
                XCTAssertEqual(snapshot.fingerprint.sha256, safetySHA256(snapshot.bytes))
            }
            try await fixture.assertSourceUnchanged()
            await SafetyAssert.balanced(scopes, required: [fixture.sourceGrant.id])
            let events = await io.events()
            XCTAssertTrue(events.contains(.beforeSourceRead))
        }
    }

    func testDeniedSourceGrantNeverStartsOrReads() async throws {
        try await withSafetyFixture { fixture in
            let scopes = fixture.makeScopes()
            await scopes.deny(fixture.sourceGrant.id)
            let io = SafetyIOProbe(files: fixture.files, scopes: scopes, sourceID: fixture.sourceGrant.id)
            let store = FileGrantStore(scopeProvider: scopes, ioObserver: io)
            let result = await safetyResult {
                try await store.readSnapshot(for: fixture.sourceGrant, operationID: UUID())
            }
            SafetyAssert.error(result, .permissionDenied)
            let trace = await scopes.trace()
            XCTAssertEqual(trace.startAttempts, [fixture.sourceGrant.id])
            XCTAssertTrue(trace.started.isEmpty)
            XCTAssertTrue(trace.stopped.isEmpty)
            let events = await io.events()
            XCTAssertFalse(events.contains(.beforeSourceRead))
            try await fixture.assertSourceUnchanged()
        }
    }

    func testStaleSourceBookmarkRequiresRenewalBeforeScopeStart() async throws {
        try await withSafetyFixture { fixture in
            let scopes = fixture.makeScopes()
            await scopes.markStale(fixture.sourceGrant.id)
            let io = SafetyIOProbe(files: fixture.files, scopes: scopes, sourceID: fixture.sourceGrant.id)
            let store = FileGrantStore(scopeProvider: scopes, ioObserver: io)
            let result = await safetyResult {
                try await store.readSnapshot(for: fixture.sourceGrant, operationID: UUID())
            }
            SafetyAssert.error(result, .accessRevoked)
            let trace = await scopes.trace()
            XCTAssertEqual(trace.resolved, [fixture.sourceGrant.id])
            XCTAssertTrue(trace.startAttempts.isEmpty)
            await SafetyAssert.balanced(scopes)
            try await fixture.assertSourceUnchanged()
        }
    }

    func testInjectedRevocationAfterAcquisitionReleasesSourceScope() async throws {
        try await withSafetyFixture { fixture in
            let scopes = fixture.makeScopes()
            let io = SafetyIOProbe(files: fixture.files, scopes: scopes, sourceID: fixture.sourceGrant.id)
            await io.setFault(.posix(.EACCES), at: .beforeSourceRead)
            let store = FileGrantStore(scopeProvider: scopes, ioObserver: io)
            let result = await safetyResult {
                try await store.readSnapshot(for: fixture.sourceGrant, operationID: UUID())
            }
            SafetyAssert.error(result, .accessRevoked)
            await SafetyAssert.balanced(scopes, required: [fixture.sourceGrant.id])
            try await fixture.assertSourceUnchanged()
        }
    }

    func testCancellationDuringSourceLeaseReleasesIt() async throws {
        try await withSafetyFixture { fixture in
            let scopes = fixture.makeScopes()
            let io = SafetyIOProbe(files: fixture.files, scopes: scopes, sourceID: fixture.sourceGrant.id)
            await io.setFault(.cancelCurrentTask, at: .beforeSourceRead)
            let store = FileGrantStore(scopeProvider: scopes, ioObserver: io)
            let result = await safetyResult {
                try await store.readSnapshot(for: fixture.sourceGrant, operationID: UUID())
            }
            SafetyAssert.error(result, .cancelled)
            await SafetyAssert.balanced(scopes, required: [fixture.sourceGrant.id])
            try await fixture.assertSourceUnchanged()
        }
    }

    func testNewCopyPublishesRealBytesAndBalancesBothScopes() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            let request = fixture.request()
            let result = await safetyResult { try await lane.publisher.publish(request) }
            if let receipt = SafetyAssert.success(result) {
                SafetyAssert.receipt(receipt, request: request, bytes: fixture.outputBytes)
                XCTAssertNil(receipt.backupURL)
            }
            try await fixture.assertSourceUnchanged()
            let destination = try await fixture.files.bytes(at: fixture.destinationURL)
            XCTAssertEqual(safetySHA256(destination), fixture.outputSHA256)
            XCTAssertEqual(destination, fixture.outputBytes)
            let artifact = try await fixture.files.bytes(at: fixture.artifactURL)
            XCTAssertEqual(artifact, fixture.outputBytes)
            await SafetyAssert.balanced(lane.scopes, required: [fixture.sourceGrant.id, fixture.destinationGrant.id])
        }
    }

    func testDeniedSourceOrOutputGrantPreventsPublicationWithoutWideningAccess() async throws {
        for deniedRole in [FileAccessSelectionRole.sourceRead, .outputWrite] {
            try await withSafetyFixture { fixture in
                let lane = fixture.makeLane()
                let deniedID = deniedRole == .sourceRead ? fixture.sourceGrant.id : fixture.destinationGrant.id
                await lane.scopes.deny(deniedID)
                let result = await safetyResult { try await lane.publisher.publish(fixture.request()) }
                SafetyAssert.error(result, .permissionDenied)
                try await fixture.assertSourceUnchanged()
                await fixture.assertDestinationMissing()
                await SafetyAssert.balanced(lane.scopes)
                let trace = await lane.scopes.trace()
                XCTAssertTrue(trace.startAttempts.contains(deniedID))
                XCTAssertFalse(trace.started.contains(deniedID))
                XCTAssertFalse(trace.stopped.contains(deniedID))
                XCTAssertTrue(Set(trace.resolved).isSubset(of: [fixture.sourceGrant.id, fixture.destinationGrant.id]))
                try await fixture.assertOnlyCandidateRemains()
            }
        }
    }

    func testStaleDestinationGrantNeverPublishes() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            await lane.scopes.markStale(fixture.destinationGrant.id)
            let result = await safetyResult { try await lane.publisher.publish(fixture.request()) }
            SafetyAssert.error(result, .accessRevoked)
            try await fixture.assertSourceUnchanged()
            await fixture.assertDestinationMissing()
            let trace = await lane.scopes.trace()
            XCTAssertFalse(trace.startAttempts.contains(fixture.destinationGrant.id))
            await SafetyAssert.balanced(lane.scopes)
        }
    }

    func testInjectedOutputRevocationReleasesAllAcquiredScopes() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            await lane.io.setFault(.posix(.EACCES), at: .beforeStageWrite)
            let result = await safetyResult { try await lane.publisher.publish(fixture.request()) }
            SafetyAssert.error(result, .accessRevoked)
            try await fixture.assertSourceUnchanged()
            await fixture.assertDestinationMissing()
            await SafetyAssert.balanced(lane.scopes, required: [fixture.destinationGrant.id])
            try await fixture.assertOnlyCandidateRemains()
        }
    }

    func testNewCopyRefusesSourcePath() async throws { try await assertNewCopyAliasRefused(.sourcePath) }
    func testNewCopyRefusesSymlinkToSource() async throws { try await assertNewCopyAliasRefused(.symbolicLink) }
    func testNewCopyRefusesHardlinkToSource() async throws { try await assertNewCopyAliasRefused(.hardLink) }

    func testOrdinaryExistingDestinationCollisionPreservesBothFiles() async throws {
        try await withSafetyFixture { fixture in
            try await fixture.files.write(fixture.collisionBytes, to: fixture.destinationURL)
            let before = try await fixture.files.fingerprint(at: fixture.destinationURL)
            XCTAssertNotEqual(before.identity, fixture.sourceFingerprint.identity)
            let lane = fixture.makeLane()
            let result = await safetyResult { try await lane.publisher.publish(fixture.request()) }
            SafetyAssert.error(result, .nameCollision)
            let after = try await fixture.files.fingerprint(at: fixture.destinationURL)
            XCTAssertEqual(after, before)
            try await fixture.assertSourceUnchanged()
            await SafetyAssert.balanced(lane.scopes)
            let events = await lane.io.events()
            XCTAssertFalse(events.contains(.afterAtomicPublishBeforeReceipt))
        }
    }

    func testCollisionCreatedAfterStagingIsNotOverwritten() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            await lane.io.setAction(.write(fixture.collisionBytes, fixture.destinationURL), at: .afterStageWrite)
            let result = await safetyResult { try await lane.publisher.publish(fixture.request()) }
            SafetyAssert.error(result, .nameCollision)
            let destination = try await fixture.files.bytes(at: fixture.destinationURL)
            XCTAssertEqual(safetySHA256(destination), safetySHA256(fixture.collisionBytes))
            try await fixture.assertSourceUnchanged()
            await SafetyAssert.balanced(lane.scopes)
        }
    }

    func testCollisionAtFinalAtomicBoundaryPreservesCompetingIdentityAndBytes() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            let request = fixture.request()
            await lane.io.setAction(.write(fixture.collisionBytes, fixture.destinationURL), at: .beforeAtomicPublish)
            let result = await safetyResult { try await lane.publisher.publish(request) }
            SafetyAssert.error(result, .nameCollision)
            let injected = await lane.io.injectedFingerprint(at: .beforeAtomicPublish)
            let competing = try XCTUnwrap(injected)
            let actual = try await fixture.files.fingerprint(at: fixture.destinationURL)
            XCTAssertEqual(actual, competing)
            XCTAssertEqual(actual.sha256, safetySHA256(fixture.collisionBytes))
            try await fixture.assertSourceUnchanged()
            let events = await lane.io.events()
            XCTAssertFalse(events.contains(.afterAtomicPublishBeforeReceipt))
            await SafetyAssert.balanced(lane.scopes)
        }
    }

    func testSourceReadAndAtomicPublicationObserveActiveSelectedLeases() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            let read = await safetyResult {
                let grants = FileGrantStore(scopeProvider: lane.scopes, ioObserver: lane.io)
                return try await grants.readSnapshot(for: fixture.sourceGrant, operationID: UUID())
            }
            _ = SafetyAssert.success(read)
            let publication = await safetyResult { try await lane.publisher.publish(fixture.request()) }
            _ = SafetyAssert.success(publication)
            let observations = await lane.io.leaseObservations()
            XCTAssertTrue(observations.contains { $0.checkpoint == .beforeSourceRead && $0.grantID == fixture.sourceGrant.id })
            XCTAssertTrue(observations.contains { $0.checkpoint == .beforeStageWrite && $0.grantID == fixture.destinationGrant.id })
            XCTAssertTrue(observations.contains { $0.checkpoint == .beforeAtomicPublish && $0.grantID == fixture.destinationGrant.id })
            XCTAssertTrue(observations.allSatisfy { $0.activeCount > 0 })
            try await fixture.assertSourceUnchanged()
            await SafetyAssert.balanced(lane.scopes, required: [fixture.sourceGrant.id, fixture.destinationGrant.id])
        }
    }

    func testChangedVerifiedCandidateNeverPublishes() async throws {
        try await withSafetyFixture { fixture in
            try await fixture.files.write(fixture.collisionBytes, to: fixture.artifactURL)
            let lane = fixture.makeLane()
            let result = await safetyResult { try await lane.publisher.publish(fixture.request()) }
            SafetyAssert.error(result, .verificationFailed)
            try await fixture.assertSourceUnchanged()
            await fixture.assertDestinationMissing()
            let events = await lane.io.events()
            XCTAssertFalse(events.contains(.beforeAtomicPublish))
            await SafetyAssert.balanced(lane.scopes)
        }
    }

    func testInjectedNoSpaceForStageReportsDiskFullAndCleansTemporaryPayloads() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            await lane.io.setFault(.posix(.ENOSPC), at: .beforeStageWrite)
            let result = await safetyResult { try await lane.publisher.publish(fixture.request()) }
            SafetyAssert.error(result, .diskFull)
            try await fixture.assertSourceUnchanged()
            await fixture.assertDestinationMissing()
            try await fixture.assertOnlyCandidateRemains()
            await SafetyAssert.balanced(lane.scopes, required: [fixture.destinationGrant.id])
        }
    }

    func testInjectedUnavailableDestinationNeverPublishes() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            await lane.io.setFault(.posix(.ENODEV), at: .beforeStageWrite)
            let result = await safetyResult { try await lane.publisher.publish(fixture.request()) }
            SafetyAssert.error(result, .destinationUnavailable)
            try await fixture.assertSourceUnchanged()
            await fixture.assertDestinationMissing()
            try await fixture.assertOnlyCandidateRemains()
            await SafetyAssert.balanced(lane.scopes)
        }
    }

    func testCancellationAfterRealStagingRemovesStageAndPreservesSource() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            await lane.io.setFault(.cancelCurrentTask, at: .afterStageWrite)
            let result = await safetyResult { try await lane.publisher.publish(fixture.request()) }
            SafetyAssert.error(result, .cancelled)
            let events = await lane.io.events()
            XCTAssertTrue(events.contains(.afterStageWrite))
            XCTAssertFalse(events.contains(.beforeAtomicPublish))
            try await fixture.assertSourceUnchanged()
            await fixture.assertDestinationMissing()
            try await fixture.assertOnlyCandidateRemains()
            await SafetyAssert.balanced(lane.scopes, required: [fixture.destinationGrant.id])
        }
    }

    func testCancellationAfterAtomicPublicationReportsCommittedOutputByReadback() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            let request = fixture.request()
            await lane.io.setFault(.cancelCurrentTask, at: .afterAtomicPublishBeforeReceipt)
            let result = await safetyResult { try await lane.publisher.publish(request) }
            if let receipt = SafetyAssert.success(result) {
                SafetyAssert.receipt(receipt, request: request, bytes: fixture.outputBytes)
            }
            try await fixture.assertSourceUnchanged()
            let destination = try await fixture.files.bytes(at: fixture.destinationURL)
            XCTAssertEqual(safetySHA256(destination), fixture.outputSHA256)
            let events = await lane.io.events()
            XCTAssertTrue(events.contains(.beforeDestinationReadback))
            await SafetyAssert.balanced(lane.scopes, required: [fixture.destinationGrant.id])
        }
    }

    func testDiagnosticsDiscardPlatformPathsContentsFilenamesAndSecrets() async throws {
        try await withSafetyFixture { fixture in
            let operationID = UUID()
            let unsafe = NSError(domain: "SYNTHETIC_SECRET_DOMAIN", code: 13, userInfo: [
                NSFilePathErrorKey: fixture.sourceURL.path,
                NSURLErrorKey: fixture.sourceURL,
                NSLocalizedDescriptionKey: "PRIVATE_DOCUMENT_TEXT PASSWORD_CANARY TOKEN_CANARY",
                NSUnderlyingErrorKey: NSError(domain: "NESTED_SECRET", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: fixture.sourceURL.lastPathComponent
                ])
            ])
            let result = await safetyResult {
                try RedactedDiagnostic.make(operationID: operationID, code: .accessRevoked, underlyingError: unsafe)
            }
            if let event = SafetyAssert.success(result) {
                let bytes = try JSONEncoder().encode(event)
                try SafetyAssert.safeDiagnostic(bytes, operationID: operationID, code: .accessRevoked)
                let text = String(decoding: bytes, as: UTF8.self)
                for canary in [fixture.sourceURL.path, fixture.sourceURL.lastPathComponent,
                               "PRIVATE_DOCUMENT_TEXT", "PASSWORD_CANARY", "TOKEN_CANARY",
                               "SYNTHETIC_SECRET_DOMAIN", "NESTED_SECRET"] {
                    XCTAssertFalse(text.contains(canary))
                }
            }
            try await fixture.assertSourceUnchanged()
        }
    }

    func testActualPublicationFailureEmitsStructuredRedactedDiagnostic() async throws {
        try await withSafetyFixture { fixture in
            let lane = fixture.makeLane()
            let request = fixture.request()
            await lane.io.setFault(.posix(.EACCES), at: .beforeStageWrite)
            let result = await safetyResult { try await lane.publisher.publish(request) }
            SafetyAssert.error(result, .accessRevoked)
            let records = await lane.diagnostics.records()
            XCTAssertFalse(records.isEmpty)
            XCTAssertTrue(records.contains { $0.operationID == request.transactionID && $0.code == .accessRevoked })
            for record in records {
                let bytes = try JSONEncoder().encode(record)
                try SafetyAssert.safeDiagnostic(bytes, operationID: request.transactionID, code: record.code)
                let text = String(decoding: bytes, as: UTF8.self)
                XCTAssertFalse(text.contains(fixture.sourceURL.path))
                XCTAssertFalse(text.contains(fixture.sourceURL.lastPathComponent))
                XCTAssertFalse(text.contains("PRIVATE_DOCUMENT_TEXT"))
            }
            try await fixture.assertSourceUnchanged()
            await fixture.assertDestinationMissing()
            await SafetyAssert.balanced(lane.scopes)
        }
    }
}

private nonisolated enum SafetyAliasKind: Sendable, Equatable {
    case sourcePath, symbolicLink, hardLink
}

private nonisolated func assertNewCopyAliasRefused(_ kind: SafetyAliasKind) async throws {
    try await withSafetyFixture { fixture in
        let aliasURL = try await fixture.files.makeAlias(kind)
        let before = try await fixture.files.fingerprint(at: aliasURL)
        XCTAssertEqual(before.identity, fixture.sourceFingerprint.identity)
        let lane = fixture.makeLane(destination: aliasURL)
        let result = await safetyResult { try await lane.publisher.publish(fixture.request()) }
        SafetyAssert.error(result, .nameCollision)
        try await fixture.assertSourceUnchanged()
        let after = try await fixture.files.fingerprint(at: aliasURL)
        XCTAssertEqual(after, before)
        if kind == .symbolicLink {
            let target = try await fixture.files.symlinkTarget(at: aliasURL)
            XCTAssertEqual(target, fixture.sourceURL.path)
        }
        let events = await lane.io.events()
        XCTAssertFalse(events.contains(.beforeAtomicPublish))
        await SafetyAssert.balanced(lane.scopes)
    }
}

/// Cancellation injected into the service's own task cannot cancel the XCTest task
/// or its cleanup. The service still receives a real cooperative task cancellation.
private nonisolated func safetyResult<Value: Sendable>(
    _ body: @escaping @Sendable () async throws -> Value
) async -> Result<Value, any Error> {
    await Task.detached { () -> Result<Value, any Error> in
        do { return .success(try await body()) }
        catch { return .failure(error) }
    }.value
}

private nonisolated func withSafetyFixture(
    _ body: @Sendable (SafetyFixture) async throws -> Void
) async throws {
    let files = try SafetyOwnedFiles()
    do {
        let fixture = try await files.prepare()
        try await body(fixture)
        try await files.removeOwnedRoot()
    } catch {
        try? await files.removeOwnedRoot()
        throw error
    }
}

private nonisolated func safetySHA256(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

private nonisolated enum SafetyAssert {
    static func success<Value: Sendable>(
        _ result: Result<Value, any Error>, file: StaticString = #filePath, line: UInt = #line
    ) -> Value? {
        switch result {
        case .success(let value): return value
        case .failure(let error):
            XCTFail("Expected success; received \(error)", file: file, line: line)
            return nil
        }
    }

    static func error<Value: Sendable>(
        _ result: Result<Value, any Error>, _ code: OperationErrorCode,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        switch result {
        case .success:
            XCTFail("Expected structured \(code.rawValue) failure", file: file, line: line)
        case .failure(let error):
            XCTAssertEqual((error as? OperationError)?.code, code, file: file, line: line)
        }
    }

    static func receipt(_ receipt: OutputPublicationReceipt, request: OutputPublicationRequest, bytes: Data) {
        XCTAssertEqual(receipt.transactionID, request.transactionID)
        XCTAssertEqual(receipt.outputSHA256, safetySHA256(bytes))
        XCTAssertEqual(receipt.byteCount, Int64(bytes.count))
    }

    static func balanced(_ scopes: SafetyScopeProbe, required: Set<UUID> = []) async {
        let trace = await scopes.trace()
        let starts = Dictionary(grouping: trace.started, by: { $0 }).mapValues { $0.count }
        let stops = Dictionary(grouping: trace.stopped, by: { $0 }).mapValues { $0.count }
        XCTAssertEqual(starts, stops)
        XCTAssertTrue(trace.active.values.allSatisfy { $0 == 0 })
        XCTAssertEqual(trace.unbalancedStops, 0)
        XCTAssertTrue(required.isSubset(of: Set(trace.started)))
        XCTAssertTrue(Set(trace.resolved).isSubset(of: trace.permittedIDs))
    }

    static func safeDiagnostic(_ bytes: Data, operationID: UUID, code: OperationErrorCode) throws {
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["operationID", "code"])
        XCTAssertEqual(object["operationID"] as? String, operationID.uuidString)
        XCTAssertEqual(object["code"] as? String, code.rawValue)
    }


}

private nonisolated struct SafetyScopeTrace: Sendable {
    let permittedIDs: Set<UUID>
    var resolved: [UUID] = []
    var startAttempts: [UUID] = []
    var started: [UUID] = []
    var stopped: [UUID] = []
    var active: [UUID: Int] = [:]
    var unbalancedStops = 0
}

/// This substitutes only the OS bookmark/scope boundary, never the file service.
/// Test bookmark tokens contain UUIDs, not real sandbox authorization evidence.
private actor SafetyScopeProbe: FileAccessScopeProvider {
    private let bindings: [UUID: URL]
    private var denied: Set<UUID> = []
    private var stale: Set<UUID> = []
    private var history: SafetyScopeTrace

    init(bindings: [UUID: URL]) {
        self.bindings = bindings
        self.history = SafetyScopeTrace(permittedIDs: Set(bindings.keys))
    }

    func deny(_ id: UUID) { denied.insert(id) }
    func markStale(_ id: UUID) { stale.insert(id) }
    func trace() -> SafetyScopeTrace { history }

    func resolve(_ selection: FileAccessSelection) async throws -> FileAccessResolvedSelection {
        history.resolved.append(selection.id)
        guard let url = bindings[selection.id],
              selection.bookmark == Data(selection.id.uuidString.utf8)
                || (selection.role == .outputWrite && selection.bookmark.isEmpty && selection.selectedOutputURL == url) else {
            throw POSIXError(.EACCES)
        }
        return FileAccessResolvedSelection(selectionID: selection.id, url: url, isStale: stale.contains(selection.id))
    }

    func startAccessing(_ selection: FileAccessResolvedSelection) async throws -> Bool {
        history.startAttempts.append(selection.selectionID)
        guard !denied.contains(selection.selectionID) else { return false }
        history.started.append(selection.selectionID)
        history.active[selection.selectionID, default: 0] += 1
        return true
    }

    func stopAccessing(_ selection: FileAccessResolvedSelection) async {
        if history.active[selection.selectionID, default: 0] <= 0 { history.unbalancedStops += 1 }
        history.active[selection.selectionID, default: 0] -= 1
        history.stopped.append(selection.selectionID)
    }
}

private nonisolated enum SafetyFault: Sendable {
    case posix(POSIXErrorCode)
    case cancelCurrentTask
    case interruption
}

private nonisolated enum SafetyFileAction: Sendable {
    case write(Data, URL)
    case replaceSourceIdentity(Data)
}

private nonisolated enum SafetyInjectedInterruption: Error, Sendable { case interrupted }

private nonisolated struct SafetyLeaseObservation: Sendable {
    let checkpoint: FileAccessIOCheckpoint
    let grantID: UUID
    let activeCount: Int
}

private actor SafetyIOProbe: FileAccessIOObserver {
    private let files: SafetyOwnedFiles
    private let scopes: SafetyScopeProbe
    private let sourceID: UUID
    private let destinationID: UUID?
    private var faults: [FileAccessIOCheckpoint: SafetyFault] = [:]
    private var actions: [FileAccessIOCheckpoint: SafetyFileAction] = [:]
    private var history: [FileAccessIOCheckpoint] = []
    private var observedLeases: [SafetyLeaseObservation] = []
    private var injectedIdentities: [FileAccessIOCheckpoint: FileAccessFingerprint] = [:]

    init(files: SafetyOwnedFiles, scopes: SafetyScopeProbe, sourceID: UUID, destinationID: UUID? = nil) {
        self.files = files
        self.scopes = scopes
        self.sourceID = sourceID
        self.destinationID = destinationID
    }
    func setFault(_ fault: SafetyFault, at checkpoint: FileAccessIOCheckpoint) { faults[checkpoint] = fault }
    func setAction(_ action: SafetyFileAction, at checkpoint: FileAccessIOCheckpoint) { actions[checkpoint] = action }
    func events() -> [FileAccessIOCheckpoint] { history }
    func injectedFingerprint(at checkpoint: FileAccessIOCheckpoint) -> FileAccessFingerprint? { injectedIdentities[checkpoint] }
    func leaseObservations() -> [SafetyLeaseObservation] { observedLeases }

    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        history.append(checkpoint)
        let requiredID = checkpoint == .beforeSourceRead ? sourceID : destinationID
        if let requiredID {
            let trace = await scopes.trace()
            let count = trace.active[requiredID, default: 0]
            observedLeases.append(SafetyLeaseObservation(checkpoint: checkpoint, grantID: requiredID, activeCount: count))
            XCTAssertGreaterThan(count, 0, "Real I/O checkpoint must remain inside its selected security scope")
        }
        try await files.assertRealCheckpointArtifacts(checkpoint, operationID: operationID)
        if let action = actions.removeValue(forKey: checkpoint) {
            switch action {
            case .write(let bytes, let url):
                try await files.write(bytes, to: url)
                injectedIdentities[checkpoint] = try await files.fingerprint(at: url)
            case .replaceSourceIdentity(let bytes): try await files.replaceSourceIdentity(with: bytes)
            }
        }
        // Faults remain armed: retry must not accidentally bypass a persistent OS error.
        switch faults[checkpoint] {
        case .none: break
        case .some(.posix(let code)): throw POSIXError(code)
        case .some(.cancelCurrentTask):
            withUnsafeCurrentTask { $0?.cancel() }
            try Task.checkCancellation()
        case .some(.interruption): throw SafetyInjectedInterruption.interrupted
        }
    }
}

private actor SafetyDiagnosticRecorder: OutputPublicationDiagnosticSink {
    private var history: [RedactedDiagnostic] = []
    func emit(_ diagnostic: RedactedDiagnostic) async { history.append(diagnostic) }
    func records() -> [RedactedDiagnostic] { history }
}

private nonisolated struct SafetyLane: Sendable {
    let publisher: OutputPublisher
    let scopes: SafetyScopeProbe
    let io: SafetyIOProbe
    let diagnostics: SafetyDiagnosticRecorder
}

private nonisolated struct SafetyFixture: Sendable {
    let files: SafetyOwnedFiles
    let rootURL: URL
    let sourceURL: URL
    let destinationURL: URL
    let privateURL: URL
    let artifactURL: URL
    let sourceGrant: FileAccessSelection
    let destinationGrant: FileAccessSelection
    let sourceFingerprint: FileAccessFingerprint
    let originalBytes: Data
    let outputBytes: Data
    let collisionBytes: Data
    let externalBytes: Data

    var outputSHA256: String { safetySHA256(outputBytes) }

    func makeScopes(destination: URL? = nil) -> SafetyScopeProbe {
        SafetyScopeProbe(bindings: [sourceGrant.id: sourceURL, destinationGrant.id: destination ?? destinationURL])
    }

    func makeLane(destination: URL? = nil) -> SafetyLane {
        let scopes = makeScopes(destination: destination)
        let io = SafetyIOProbe(files: files, scopes: scopes, sourceID: sourceGrant.id, destinationID: destinationGrant.id)
        let diagnostics = SafetyDiagnosticRecorder()
        let grants = FileGrantStore(scopeProvider: scopes, ioObserver: io)
        let publisher = OutputPublisher(grants: grants, scopeProvider: scopes, privateWorkspaceURL: privateURL,
                                        ioObserver: io, diagnostics: diagnostics)
        return SafetyLane(publisher: publisher, scopes: scopes, io: io, diagnostics: diagnostics)
    }

    func request(replacing: Bool = false, consentTransactionID: UUID? = nil) -> OutputPublicationRequest {
        let id = UUID()
        let intent: OutputPublicationIntent = replacing ? .confirmedReplace(OutputReplacementConsent(
            transactionID: consentTransactionID ?? id, destinationSelectionID: destinationGrant.id,
            expectedSource: sourceFingerprint
        )) : .newCopy
        return OutputPublicationRequest(transactionID: id, source: sourceGrant, expectedSource: sourceFingerprint,
            destination: destinationGrant, artifact: OutputVerifiedFileArtifact(url: artifactURL,
                sha256: outputSHA256, byteCount: Int64(outputBytes.count), verificationID: UUID()), intent: intent)
    }

    func assertSourceUnchanged() async throws {
        let current = try await files.fingerprint(at: sourceURL)
        XCTAssertEqual(current, sourceFingerprint)
    }

    func assertDestinationMissing() async {
        let exists = await files.exists(at: destinationURL)
        XCTAssertFalse(exists)
    }

    /// After an aborted save, only the caller-owned artifact may remain.
    /// The former journal allowance is retired; temp cleanup is stricter now.
    func assertOnlyCandidateRemains() async throws {
        let inventory = try await files.temporaryInventory()
        XCTAssertEqual(Set(inventory.keys), ["private/verified-input.pdf"])
        XCTAssertEqual(inventory["private/verified-input.pdf"], outputBytes)
    }

}

/// All filesystem mutation is restricted to this actor's newly created unique root.
/// It supplies inputs and independent observations; it never publishes for the SUT.
private actor SafetyOwnedFiles {
    private let root: URL
    init() throws {
        root = try physicalTestTemporaryDirectory().appendingPathComponent("LDUPdf-T008-\(UUID())", isDirectory: true)
    }
    private var source: URL { root.appendingPathComponent("source/PRIVATE_FILENAME_CANARY.pdf") }
    private var destination: URL { root.appendingPathComponent("destination/output.pdf") }
    private var workspace: URL { root.appendingPathComponent("private", isDirectory: true) }

    func prepare() throws -> SafetyFixture {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        for name in ["source", "destination", "private"] {
            try manager.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: false,
                                        attributes: [.posixPermissions: 0o700])
        }
        let original = SafetySyntheticPDF.make("PRIVATE_DOCUMENT_TEXT ORIGINAL_SYNTHETIC")
        let output = SafetySyntheticPDF.make("OUTPUT_SYNTHETIC")
        let artifact = workspace.appendingPathComponent("verified-input.pdf")
        try original.write(to: source)
        try output.write(to: artifact)
        let sourceID = UUID(), destinationID = UUID()
        return SafetyFixture(files: self, rootURL: root, sourceURL: source, destinationURL: destination,
            privateURL: workspace, artifactURL: artifact,
            sourceGrant: FileAccessSelection(id: sourceID, bookmark: Data(sourceID.uuidString.utf8), role: .sourceRead),
            destinationGrant: FileAccessSelection(id: destinationID, bookmark: Data(destinationID.uuidString.utf8), role: .outputWrite),
            sourceFingerprint: try fingerprint(at: source), originalBytes: original, outputBytes: output,
            collisionBytes: SafetySyntheticPDF.make("COLLISION_SYNTHETIC"),
            externalBytes: SafetySyntheticPDF.make("EXTERNAL_EDIT_SYNTHETIC"))
    }

    func bytes(at url: URL) throws -> Data { try requireOwned(url); return try Data(contentsOf: url) }
    func exists(at url: URL) -> Bool { isOwned(url) && FileManager.default.fileExists(atPath: url.path) }
    func write(_ bytes: Data, to url: URL) throws { try requireOwned(url); try bytes.write(to: url) }

    func fingerprint(at url: URL) throws -> FileAccessFingerprint {
        try requireOwned(url)
        // Resolve aliases for identity; source bytes/hash are independently read from disk.
        let resolved = url.resolvingSymlinksInPath()
        try requireOwned(resolved)
        let attributes = try FileManager.default.attributesOfItem(atPath: resolved.path)
        let volume = try XCTUnwrap(attributes[.systemNumber] as? NSNumber)
        let file = try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber)
        let data = try Data(contentsOf: resolved)
        return FileAccessFingerprint(identity: FileAccessResourceIdentity(volumeID: volume.uint64Value,
            fileID: file.uint64Value), sha256: safetySHA256(data), byteCount: Int64(data.count))
    }

    func makeAlias(_ kind: SafetyAliasKind) throws -> URL {
        switch kind {
        case .sourcePath: return source
        case .symbolicLink:
            try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: source)
        case .hardLink:
            try FileManager.default.linkItem(at: source, to: destination)
        }
        return destination
    }

    func symlinkTarget(at url: URL) throws -> String {
        try requireOwned(url)
        return try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
    }

    func replaceSourceIdentity(with bytes: Data) throws {
        let replacement = root.appendingPathComponent("replacement-\(UUID()).pdf")
        let displaced = root.appendingPathComponent("displaced-\(UUID()).pdf")
        try bytes.write(to: replacement)
        // Keep the old inode alive, making identity inequality deterministic.
        try FileManager.default.moveItem(at: source, to: displaced)
        try FileManager.default.moveItem(at: replacement, to: source)
    }

    func requirePrivateArtifact(_ url: URL) throws {
        try requireOwned(url)
        let urlValues = try url.resourceValues(forKeys: [.isSymbolicLinkKey])
        XCTAssertFalse(urlValues.isSymbolicLink == true)
        let resolvedWorkspace = workspace.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        XCTAssertTrue(resolved.path.hasPrefix(resolvedWorkspace))
        let attributes = try FileManager.default.attributesOfItem(atPath: resolved.path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeRegular)
        let permissions = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
        XCTAssertEqual(permissions & 0o077, 0, "Recovery material must be owner-only")
    }

    func assertRealCheckpointArtifacts(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) throws {
        switch checkpoint {
        case .afterStageWrite, .beforeAtomicPublish:
            // The hook alone is insufficient evidence: there must already be actual
            // staged bytes distinct from the input artifact and final destination.
            let inventory = try allRegularFiles()
            let excluded = Set([source.standardizedFileURL.path, destination.standardizedFileURL.path,
                                workspace.appendingPathComponent("verified-input.pdf").standardizedFileURL.path])
            let output = SafetySyntheticPDF.make("OUTPUT_SYNTHETIC")
            XCTAssertTrue(inventory.contains { !excluded.contains($0.key) && $0.value == output })
            for (path, bytes) in inventory where !excluded.contains(path) && bytes == output {
                try requirePrivateArtifact(URL(fileURLWithPath: path))
            }
        case .afterAtomicPublishBeforeReceipt:
            let output = SafetySyntheticPDF.make("OUTPUT_SYNTHETIC")
            let sourceBytes = try bytes(at: source)
            let destinationBytes = exists(at: destination) ? try bytes(at: destination) : nil
            XCTAssertTrue(sourceBytes == output || destinationBytes == output,
                          "The after-publish checkpoint must follow a real destination mutation")
        default: break
        }
    }

    private func allRegularFiles() throws -> [String: Data] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]))
        var result: [String: Data] = [:]
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if values.isRegularFile == true && values.isSymbolicLink != true {
                result[url.standardizedFileURL.path] = try bytes(at: url)
            }
        }
        return result
    }

    func temporaryInventory() throws -> [String: Data] {
        var result: [String: Data] = [:]
        for (label, directory) in [("private", workspace), ("destination", destination.deletingLastPathComponent())] {
            let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]))
            for case let url as URL in enumerator {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                XCTAssertFalse(values.isSymbolicLink == true)
                if values.isRegularFile == true {
                    let relative = String(url.path.dropFirst(directory.path.count + 1))
                    result[label + "/" + relative] = try bytes(at: url)
                }
            }
        }
        return result
    }

    func removeOwnedRoot() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func isOwned(_ url: URL) -> Bool {
        // Canonicalize the existing parent, including the system /var alias;
        // leave the leaf unresolved so requireOwned can independently check its
        // symlink target as well. No path outside this owned fixture is admitted.
        guard let parent = realpath(url.deletingLastPathComponent().path, nil) else { return false }
        defer { free(parent) }
        let physical = String(cString: parent) + "/" + url.lastPathComponent
        return physical.hasPrefix(root.path + "/")
    }

    private func requireOwned(_ url: URL) throws {
        // This is a fixture guard; production authorization remains in the SUT.
        guard isOwned(url), isOwned(url.resolvingSymlinksInPath()) else { throw POSIXError(.EACCES) }
    }
}

private nonisolated enum SafetySyntheticPDF {
    static func make(_ marker: String) -> Data {
        // Known ASCII-only synthetic markers; xref offsets are actual UTF-8 byte offsets.
        let stream = "BT /F1 12 Tf 20 80 Td (\(marker)) Tj ET\n"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 120] /Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
            "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)endstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        ]
        var pdf = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
}
