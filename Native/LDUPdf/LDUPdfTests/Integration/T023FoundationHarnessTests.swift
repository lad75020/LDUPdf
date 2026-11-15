#if DEBUG
import CoreGraphics
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// First T023 tracer only. Source-prepared; parent must compile and record RED.
/// Explicit synthetic URL selections are foundation API evidence, not panel/TCC
/// or ordinary editor UI evidence. T016/T017 accepted exceptions stay unchanged.
@MainActor final class T023FoundationHarnessTests: XCTestCase {
    func testSelectedSupportedTextEditPublishesIndependentlyCheckedNewCopyAndRefusesDuplicateDestination() async throws {
        let original = await Task.detached { ContentFixture.pdf() }.value
        let files = try await ContentFiles.create(original)
        var harness: T023FoundationHarness?
        var rootIdentity: Data?
        let outcome: Result<Void, any Error>
        do {
            let witnessedRoot = try await T023FixtureIO.witnessRoot(files)
            rootIdentity = witnessedRoot
            try await T023FixtureIO.prepare(files, expectedRoot: witnessedRoot)
            let sourceURL = files.root.appendingPathComponent("selected.pdf")
            let source = FileAccessSelection(id: UUID(), selectedURL: sourceURL, role: .sourceRead)
            let destinationURL = files.root.appendingPathComponent("published.pdf")
            let destination = FileAccessSelection(id: UUID(), selectedURL: destinationURL, role: .outputWrite)
            let grants = FileGrantStore()
            let operation = files.transport.operation
            let selected = try await grants.readSnapshot(for: source, operationID: operation.operationID)
            XCTAssertTrue(source.bookmark.isEmpty)
            XCTAssertTrue(destination.bookmark.isEmpty)
            XCTAssertEqual(selected.bytes, original)
            XCTAssertEqual(selected.fingerprint.sha256, files.transport.sources[0].revision.contentHash)
            let before = try await T023FixtureIO.read(sourceURL)
            XCTAssertEqual(before.fingerprint, selected.fingerprint)
            let selectedDescriptorIdentity = try await T023FixtureIO.sourceIdentity(files)
            XCTAssertEqual(selectedDescriptorIdentity, files.transport.sources[0].identity.resourceIdentifier)
            let trace = T023PublicationTrace()
            let runner = try T023FoundationHarness(files: files, source: source, destination: destination,
                expectedSource: selected.fingerprint, grants: grants, trace: trace)
            harness = runner

            // RED must be the missing composed edit/validate/publish provider,
            // never a missing symbol, forced-failure switch or a passing refusal.
            let receipt = try await runner.saveSupportedTextEdit(operation)
            let published = try await T023FixtureIO.read(destinationURL)
            XCTAssertEqual(receipt.transactionID, operation.operationID)
            XCTAssertEqual(receipt.outputSHA256, published.fingerprint.sha256)
            XCTAssertEqual(receipt.byteCount, published.fingerprint.byteCount)
            XCTAssertNil(receipt.backupURL)
            XCTAssertEqual(published.mode, 0o600)
            XCTAssertNotEqual(published.fingerprint.identity, before.fingerprint.identity)
            XCTAssertNotEqual(published.bytes, original)
            try await Task.detached {
                let expected = ContentFixture.pdf(text: "NEW_T016")
                try ContentOracle.text(published.bytes, contains: ["NEW_T016", "KEEP_P1", "KEEP_P2"], absent: ["OLD_T016"])
                try ContentOracle.samePlacement(published.bytes, expected: expected, token: "NEW_T016", page: 0)
                XCTAssertEqual(try ContentOracle.pixels(published.bytes, page: 0), try ContentOracle.pixels(expected, page: 0),
                    "Final destination bytes must paint the real replacement at its original baseline")
                try ContentOracle.untouched(original, published.bytes)
                for page in 0..<2 {
                    XCTAssertEqual(try ContentOracle.originalNamedFontDictionaries(published.bytes, page: page),
                        try ContentOracle.originalNamedFontDictionaries(original, page: page))
                    XCTAssertEqual(try ContentOracle.images(published.bytes, page: page),
                        try ContentOracle.images(original, page: page))
                }
            }.value
            let checkpoints = await trace.checkpoints(for: operation.operationID)
            XCTAssertEqual(checkpoints, [.beforeSourceRead, .beforeStageWrite, .afterStageWrite,
                .beforeAtomicPublish, .afterAtomicPublishBeforeReceipt, .beforeDestinationReadback],
                "Observe the actual host publisher; a worker receipt alone is insufficient")
            let sourceAfterSave = try await T023FixtureIO.read(sourceURL)
            XCTAssertEqual(sourceAfterSave, before, "Selected source identity, bytes and mode stay unchanged")

            // Fresh operation/idempotency identities rule out a scheduler replay
            // refusal masquerading as the required real destination collision.
            let duplicate = OperationRequest(operationID: UUID(), sessionID: operation.sessionID,
                expectedRevisionID: operation.expectedRevisionID, command: operation.command, idempotencyKey: UUID())
            do {
                _ = try await runner.saveSupportedTextEdit(duplicate)
                XCTFail("An existing published PDF must never be replaced")
            } catch let error as OperationError { XCTAssertEqual(error.code, .nameCollision) }
            let afterDuplicate = try await T023FixtureIO.read(destinationURL)
            XCTAssertEqual(afterDuplicate, published, "Collision preserves the existing file identity and every byte")
            let sourceAfterDuplicate = try await T023FixtureIO.read(sourceURL)
            XCTAssertEqual(sourceAfterDuplicate, before)
            let duplicateCheckpoints = await trace.checkpoints(for: duplicate.operationID)
            XCTAssertEqual(duplicateCheckpoints, [.beforeSourceRead],
                "The actual publisher must refuse the existing destination before creating another stage")
            outcome = .success(())
        } catch { outcome = .failure(error) }

        // Always await scheduler execution before touching its borrowed handles.
        // No automatic recovery/replay in teardown; retain files if drain is unknown.
        let drained = await harness?.close() ?? true
        XCTAssertTrue(drained, "Task cancellation/return is not a native or whole-pipeline drain certificate")
        guard drained else { throw OperationError(code: .recoveryRequired) }
        try await T023FixtureIO.cleanup(files, expectedRoot: rootIdentity)
        try outcome.get()
    }
    func testSerialEditsReserveThroughValidationPublisherAndOwnedCleanup() async throws {
        for point in ["validation", "beforeAtomicPublish", "afterAtomicPublishBeforeReceipt",
                      "beforeDestinationReadback", "beforeCleanup", "afterCleanup"] {
            try await withExpanded { scope in
                let a = scope.request(), b = scope.request(), c = scope.request()
                await scope.points.hold(point)
                try await scope.submit(a, "a.pdf")
                try await scope.wait(point, a)
                let submissions = try scope.runner.submissions()
                XCTAssertEqual(submissions, 2, "Actual inspection and edit RPCs")
                try await scope.submit(b, "b.pdf")
                try await scope.submit(c, "c.pdf")
                try await scope.onlyQueued(b); try await scope.onlyQueued(c)
                try await scope.noOutput("b.pdf"); try await scope.noOutput("c.pdf")
                XCTAssertEqual(try scope.runner.submissions(), submissions)
                let active = await scope.runner.snapshot(a.operationID)
                XCTAssertNil(active?.result)
                if let stage = await scope.points.stage(a.operationID) {
                    let absent = try await T023ExpandedScope.absent(stage)
                    XCTAssertEqual(absent, point == "afterCleanup")
                }
                await scope.points.release()
                for (request, name) in [(a, "a.pdf"), (b, "b.pdf"), (c, "c.pdf")] {
                    let receipt = try await scope.runner.value(request.operationID).get()
                    try await scope.checkOutput(name, receipt: receipt)
                    try await scope.oneTerminal(request)
                }
                let validated = await scope.points.order("validation")
                let cleaned = await scope.points.order("afterCleanup")
                XCTAssertEqual(validated, [a.operationID, b.operationID, c.operationID])
                XCTAssertEqual(cleaned, validated)
                let ab = await scope.points.precedes("afterCleanup", a.operationID, "nativeSubmit", b.operationID)
                let bc = await scope.points.precedes("afterCleanup", b.operationID, "nativeSubmit", c.operationID)
                XCTAssertTrue(ab); XCTAssertTrue(bc)
                XCTAssertEqual(try scope.runner.submissions(), 6)
                var outputs: [T023FixtureIO.Readback] = []
                for name in ["a.pdf", "b.pdf", "c.pdf"] { outputs.append(try await T023FixtureIO.read(scope.url(name))) }
                XCTAssertEqual(Set(outputs.map { $0.fingerprint.identity.fileID }).count, 3)
                try await scope.sourceUnchanged()
            }
        }
    }

    func testQueuedCancellationNeverSubmitsOrCreatesDestination() async throws {
        try await withExpanded { scope in
            let a = scope.request(), b = scope.request()
            await scope.points.hold("validation")
            try await scope.submit(a, "a.pdf"); try await scope.wait("validation", a)
            try await scope.submit(b, "b.pdf"); try await scope.onlyQueued(b)
            await scope.runner.cancel(b.operationID)
            try await scope.failure(b, .cancelled)
            XCTAssertEqual(try scope.runner.submissions(), 2)
            try await scope.noOutput("b.pdf")
            await scope.points.release()
            let receipt = try await scope.runner.value(a.operationID).get()
            try await scope.checkOutput("a.pdf", receipt: receipt)
            try await scope.oneTerminal(a); try await scope.sourceUnchanged()
        }
    }

    func testActiveCancellationBeforeAtomicCleansBeforeQueuedSuccessor() async throws {
        try await withExpanded { scope in
            let a = scope.request(), b = scope.request()
            await scope.points.hold("beforeAtomicPublish")
            try await scope.submit(a, "a.pdf"); try await scope.wait("beforeAtomicPublish", a)
            try await scope.submit(b, "b.pdf"); try await scope.onlyQueued(b)
            await scope.runner.cancel(a.operationID)
            await scope.points.release()
            try await scope.failure(a, .cancelled)
            let observedStage = await scope.points.stage(a.operationID)
            let stage = try XCTUnwrap(observedStage)
            let absent = try await T023ExpandedScope.absent(stage); XCTAssertTrue(absent)
            try await scope.noOutput("a.pdf")
            let receipt = try await scope.runner.value(b.operationID).get()
            try await scope.checkOutput("b.pdf", receipt: receipt)
            let cleaned = await scope.points.order("afterCleanup")
            XCTAssertEqual(cleaned, [a.operationID, b.operationID])
            let ordered = await scope.points.precedes("afterCleanup", a.operationID, "nativeSubmit", b.operationID)
            XCTAssertTrue(ordered)
            try await scope.oneTerminal(b); try await scope.sourceUnchanged()
        }
    }

    func testLateCancellationRetainsCommittedReceiptAndOutput() async throws {
        for point in ["afterAtomicPublishBeforeReceipt", "beforeDestinationReadback"] {
            try await withExpanded { scope in
                let a = scope.request(), b = scope.request()
                await scope.points.hold(point)
                try await scope.submit(a, "a.pdf"); try await scope.wait(point, a)
                let committed = try await T023FixtureIO.read(scope.url("a.pdf"))
                try await scope.submit(b, "b.pdf"); try await scope.onlyQueued(b)
                await scope.runner.cancel(a.operationID); await scope.points.release()
                let receipt = try await scope.runner.value(a.operationID).get()
                try await scope.checkOutput("a.pdf", receipt: receipt)
                let after = try await T023FixtureIO.read(scope.url("a.pdf")); XCTAssertEqual(after, committed)
                let next = try await scope.runner.value(b.operationID).get()
                try await scope.checkOutput("b.pdf", receipt: next)
                XCTAssertEqual(try scope.runner.submissions(), 4)
                try await scope.oneTerminal(a); try await scope.oneTerminal(b)
                try await scope.sourceUnchanged()
            }
        }
    }

    func testMalformedSelectedSourceRefusesNativeInspectionWithoutPublication() async throws {
        try await withExpanded(bytes: Data("%PDF-1.7\nmalformed\n%%EOF\n".utf8)) { scope in
            let a = scope.request()
            try await scope.submit(a, "bad.pdf")
            try await scope.failure(a, .invalidPDF)
            XCTAssertEqual(try scope.runner.submissions(), 1, "Real inspect refusal, no edit RPC")
            let checkpoints = await scope.trace.checkpoints(for: a.operationID); XCTAssertTrue(checkpoints.isEmpty)
            try await scope.noOutput("bad.pdf"); try await scope.sourceUnchanged()
        }
    }

    func testStaleExactRevisionRefusesBeforeNativeSubmission() async throws {
        try await withExpanded { scope in
            let a = scope.request(revision: RevisionID(rawValue: UUID()))
            try await scope.submit(a, "stale.pdf")
            try await scope.failure(a, .revisionConflict)
            XCTAssertEqual(try scope.runner.submissions(), 0)
            try await scope.noOutput("stale.pdf"); try await scope.sourceUnchanged()
        }
    }

    func testSourceMutationAtValidationRefusesExactSourceBinding() async throws {
        try await withExpanded { scope in
            let a = scope.request()
            await scope.points.hold("validation")
            try await scope.submit(a, "changed.pdf"); try await scope.wait("validation", a)
            try await T023ExpandedScope.mutate(scope.url("selected.pdf"))
            let changed = try await T023FixtureIO.read(scope.url("selected.pdf"))
            await scope.points.release()
            try await scope.failure(a, .sourceChanged)
            try await scope.noOutput("changed.pdf")
            let after = try await T023FixtureIO.read(scope.url("selected.pdf")); XCTAssertEqual(after, changed)
            let checkpoints = await scope.trace.checkpoints(for: a.operationID); XCTAssertTrue(checkpoints.isEmpty)
        }
    }

    func testRealProducedStageTamperIsRefusedBeforeArtifactAndPublication() async throws {
        try await withExpanded { scope in
            let positive = scope.request()
            try await scope.submit(positive, "positive.pdf")
            let receipt = try await scope.runner.value(positive.operationID).get()
            try await scope.checkOutput("positive.pdf", receipt: receipt)
            // Paired throwing-oracle control: unchanged source cannot qualify.
            let originalBytes = scope.original.bytes
            try await Task.detached {
                XCTAssertThrowsError(try T023EditOracle.check(original: originalBytes, candidate: originalBytes)) { error in
                    XCTAssertEqual((error as? OperationError)?.code, .verificationFailed)
                }
            }.value
            let a = scope.request()
            await scope.points.hold("validation")
            try await scope.submit(a, "tampered.pdf"); try await scope.wait("validation", a)
            let observedStage = await scope.points.stage(a.operationID)
            let stage = try XCTUnwrap(observedStage)
            let produced = try await T023FixtureIO.read(stage)
            try await Task.detached { try T023EditOracle.check(original: originalBytes, candidate: produced.bytes) }.value
            try await T023ExpandedScope.mutate(stage)
            await scope.points.release()
            try await scope.failure(a, .verificationFailed)
            try await scope.noOutput("tampered.pdf")
            let checkpoints = await scope.trace.checkpoints(for: a.operationID); XCTAssertTrue(checkpoints.isEmpty)
            let absent = try await T023ExpandedScope.absent(stage); XCTAssertTrue(absent)
            try await scope.sourceUnchanged()
        }
    }

    func testDestinationAliasesAndExistingFileNeverOverwrite() async throws {
        for kind in ["source", "alias", "symlink", "hardlink", "existing"] {

            try await withExpanded { scope in
                let a = scope.request()
                let destination: URL
                if kind == "source" { destination = scope.url("selected.pdf") }
                else if kind == "alias" { destination = try XCTUnwrap(URL(string: scope.root.absoluteString + "/./selected.pdf")) }
                else { destination = scope.url("blocked.pdf") }
                if ["symlink", "hardlink", "existing"].contains(kind) {
                    try await T023ExpandedScope.makeCollision(kind, source: scope.url("selected.pdf"), destination: destination)
                }
                let before = try await T023ExpandedScope.collisionWitness(destination)
                let sourceBefore = try await T023ExpandedScope.collisionWitness(scope.url("selected.pdf"))
                // A hardlink to selected source changes nlink and is refused by
                // exact source admission, before any native work, not publisher.
                try await scope.runner.submit(a, destination: destination)
                let expected: OperationErrorCode = kind == "hardlink" ? .sourceChanged :
                    kind == "alias" ? .permissionDenied : .nameCollision
                if kind == "alias" { XCTAssertTrue(destination.pathComponents.contains(".")) }
                try await scope.failure(a, expected)

                let after = try await T023ExpandedScope.collisionWitness(destination); XCTAssertEqual(after, before)
                let sourceAfter = try await T023ExpandedScope.collisionWitness(scope.url("selected.pdf"))
                XCTAssertEqual(sourceAfter, sourceBefore)
                if kind == "hardlink" {
                    XCTAssertEqual(try scope.runner.submissions(), 0)
                } else {
                    XCTAssertEqual(try scope.runner.submissions(), 2)
                    let checkpoints = await scope.trace.checkpoints(for: a.operationID)
                    XCTAssertEqual(checkpoints, kind == "alias" ? [] : [.beforeSourceRead])
                    try await scope.sourceUnchanged()
                }
            }
        }
    }

    func testLastAtomicCompetingFileIsPreserved() async throws {
        try await withExpanded { scope in
            let a = scope.request()
            await scope.points.hold("beforeAtomicPublish")
            try await scope.submit(a, "competing.pdf"); try await scope.wait("beforeAtomicPublish", a)
            try await T023ExpandedScope.makeCollision("existing", source: scope.url("selected.pdf"), destination: scope.url("competing.pdf"))
            let before = try await T023FixtureIO.read(scope.url("competing.pdf"))
            await scope.points.release()
            try await scope.failure(a, .nameCollision)
            let after = try await T023FixtureIO.read(scope.url("competing.pdf")); XCTAssertEqual(after, before)
            let checkpoints = await scope.trace.checkpoints(for: a.operationID)
            XCTAssertEqual(checkpoints, [.beforeSourceRead, .beforeStageWrite, .afterStageWrite, .beforeAtomicPublish])
            try await scope.sourceUnchanged()
        }
    }

    func testNativeLifecycleWatchdogStopsQueueAndExplicitRecoveryPublishesFreshEdit() async throws {
        for mode in [FoundationQualificationMode.stallClose, .stallRollback] {
            try await withExpanded { scope in
                let a = scope.request(), queued = scope.request(), fresh = scope.request()
                try await scope.runner.submit(a, destination: scope.url("failed.pdf"), lifecycleOnly: mode)
                let held = try await scope.nativePhase(a, mode == .stallClose ? .closeHeld : .rollbackHeld)
                XCTAssertTrue(held.wrote); XCTAssertTrue(held.nativeBalanced); XCTAssertFalse(held.cleanupComplete)
                try await scope.submit(queued, "retired.pdf"); try await scope.onlyQueued(queued)
                XCTAssertEqual(try scope.runner.submissions(), 2, "Inspect plus failure-only lifecycle roundtrip")
                do { try await scope.runner.recoverExplicitly(); XCTFail("Held native ownership recovered early") }
                catch let error as OperationError { XCTAssertEqual(error.code, .resourceLimit) }
                try await scope.failure(a, .workerCrashed)
                let state = await scope.runner.state(); XCTAssertEqual(state, .recoveryRequired)
                try await scope.onlyQueued(queued)
                let retained = try XCTUnwrap(scope.runner.retainedStage())
                let exists = try await T023ExpandedScope.absent(retained); XCTAssertFalse(exists)
                try await scope.noOutput("failed.pdf"); try await scope.noOutput("retired.pdf")
                // Observe actual PID death; RPC return never certifies native drain.
                try await scope.waitForDeath(held.processID)
                try await scope.runner.recoverExplicitly()
                try await scope.failure(queued, .recoveryRequired)
                let removed = try await T023ExpandedScope.absent(retained); XCTAssertTrue(removed)
                XCTAssertNil(scope.runner.retainedStage())
                XCTAssertEqual(try scope.runner.submissions(), 2)
                do { try await scope.runner.submit(a); XCTFail("Old failed input replayed") }
                catch let error as OperationError { XCTAssertEqual(error.code, .revisionConflict) }
                try await scope.submit(fresh, "fresh.pdf")
                let receipt = try await scope.runner.value(fresh.operationID).get()
                try await scope.checkOutput("fresh.pdf", receipt: receipt)
                XCTAssertEqual(try scope.runner.submissions(), 4)
                try await scope.oneTerminal(fresh); try await scope.sourceUnchanged()
                try await scope.noOutput("retired.pdf")
            }
        }
    }

    func testNativeCooperativeCancelAfterWriteRollsBackWithoutPublication() async throws {
        try await withExpanded { scope in
            let a = scope.request(), b = scope.request()
            await scope.points.hold("beforeCleanup")
            try await scope.runner.submit(a, destination: scope.url("cancelled.pdf"), lifecycleOnly: .afterWrite)
            let held = try await scope.nativePhase(a, .writeHeld)
            XCTAssertTrue(held.wrote); XCTAssertTrue(held.nativeBalanced)
            try await scope.submit(b, "successor.pdf"); try await scope.onlyQueued(b)
            _ = try await scope.runner.nativeControl(a.operationID, "cancel")
            try await scope.wait("beforeCleanup", a)
            let end = try XCTUnwrap(scope.runner.nativeEnd())
            XCTAssertEqual(end.rollbackAttempts, 1); XCTAssertEqual(end.closePasses, 1)
            XCTAssertEqual(end.closedHandles, 2); XCTAssertTrue(end.cleanupComplete)
            let observedStage = await scope.points.stage(a.operationID)
            let stage = try XCTUnwrap(observedStage)
            let rolledBack = try await T023ExpandedScope.emptyStage(stage); XCTAssertTrue(rolledBack)
            try await scope.onlyQueued(b)
            await scope.points.release()
            try await scope.failure(a, .cancelled)
            try await scope.noOutput("cancelled.pdf")
            let receipt = try await scope.runner.value(b.operationID).get()
            try await scope.checkOutput("successor.pdf", receipt: receipt)
            try await scope.sourceUnchanged()
        }
    }

    private func withExpanded(bytes: Data? = nil,
        _ body: @MainActor (T023ExpandedScope) async throws -> Void) async throws {
        let input: Data
        if let bytes { input = bytes } else { input = await Task.detached { ContentFixture.pdf() }.value }
        let files = try await ContentFiles.create(input)
        let root = try await T023FixtureIO.witnessRoot(files)
        var scope: T023ExpandedScope?
        let outcome: Result<Void, any Error>
        do {
            try await T023FixtureIO.prepare(files, expectedRoot: root)
            let created = try await T023ExpandedScope(files: files)
            scope = created
            try await body(created)
            outcome = .success(())
        } catch { outcome = .failure(error) }
        // Release continuation gates first, then join the actual scheduler. On
        // uncertain drain, retain root/handles for explicit owner investigation.
        await scope?.points.release()
        if let scope { await scope.releaseNativeHolds() }
        let drained = await scope?.runner.close() ?? true
        XCTAssertTrue(drained)
        guard drained else { throw OperationError(code: .recoveryRequired) }
        try await T023FixtureIO.cleanup(files, expectedRoot: root)
        try outcome.get()
    }

}

/// DEBUG test-side composition surface. Exactly one production client,
/// scheduler and parent publisher; no additional lifetime or file-access owner.
@MainActor private final class T023FoundationHarness {
    private let client: DocumentWorkerClient
    private let scheduler: OperationScheduler<OutputPublicationReceipt>
    private let context: T023OperationContext

    func submit(_ request: OperationRequest, destination: URL? = nil,
                lifecycleOnly mode: FoundationQualificationMode? = nil) async throws {
        guard context.destinations.count < 3 else { throw OperationError(code: .resourceLimit) }
        if let destination {
            context.destinations[request.operationID] = FileAccessSelection(id: UUID(), selectedURL: destination, role: .outputWrite)
        }
        if let mode { context.modes[request.operationID] = mode }
        try await scheduler.submit(request)
    }
    func value(_ id: UUID) async throws -> Result<OutputPublicationReceipt, OperationError> { try await scheduler.value(for: id) }
    func snapshot(_ id: UUID) async -> SchedulerSnapshot<OutputPublicationReceipt>? { await scheduler.snapshot(for: id) }
    func state() async -> SchedulerState { await scheduler.state() }
    func cancel(_ id: UUID) async { await scheduler.cancel(id) }
    func submissions() throws -> Int { try client.qualificationSnapshot().submittedJobs }
    func nativeEnd() -> FoundationQualificationObservation? { client.lastFoundationObservationForQualification }
    func retainedStage() -> URL? { context.pending?.url }
    func releaseNativeHolds() async {
        for id in context.modes.keys { _ = try? await nativeControl(id, "release") }
    }
    func nativeControl(_ id: UUID, _ action: String) async throws -> FoundationQualificationObservation? {
        try await client.controlFoundationForQualification(id, action: action)
    }
    func recoverExplicitly() async throws {
        let context = context, client = client
        try await scheduler.recoverAfterUserAction {
            try await client.recover()
            try await context.cleanupRecovered(client: client)
        }
    }

    init(files: ContentFiles, source: FileAccessSelection, destination: FileAccessSelection,
         expectedSource: FileAccessFingerprint, grants: FileGrantStore, trace: T023PublicationTrace,
         checkpoints: T023Checkpoints = T023Checkpoints()) throws {
        let client = DocumentWorkerClient()
        let publisher = ExportCoordinator(publisher: OutputPublisher(grants: grants,
            privateWorkspaceURL: files.root.appendingPathComponent("publication-workspace", isDirectory: true),
            ioObserver: trace, diagnostics: T023Diagnostics()))
        self.client = client
        let context = T023OperationContext(checkpoints: checkpoints)
        self.context = context
        scheduler = try OperationScheduler { request, reporter in
            await Self.editValidateAndPublish(request, reporter: reporter, files: files,
                source: source, destination: destination, expectedSource: expectedSource,
                client: client, publisher: publisher, context: context)
        }
    }

    func saveSupportedTextEdit(_ request: OperationRequest) async throws -> OutputPublicationReceipt {
        let result = try await scheduler.perform(request)
        return try result.get()
    }

    func close() async -> Bool {
        let pipelineDrained = await scheduler.close()
        let nativeDrained = client.foundationDrained
        client.close()
        return pipelineDrained && nativeDrained
    }

    private static func editValidateAndPublish(_ request: OperationRequest, reporter: SchedulerReporter,
        files: ContentFiles, source: FileAccessSelection, destination: FileAccessSelection,
        expectedSource: FileAccessFingerprint, client: DocumentWorkerClient, publisher: ExportCoordinator,
        context: T023OperationContext)
        async -> SchedulerCompletion<OutputPublicationReceipt> {
        var owned: T023EditIO.Owned?
        let result: Result<OutputPublicationReceipt, OperationError>
        do {
            _ = await reporter.report(.phaseStarted(.preflight))
            try Task.checkCancellation()
            // This foundation tracer accepts only the exact selected revision and
            // first-page command, including on the fresh collision attempt.
            let base = files.transport.operation
            guard request.sessionID == base.sessionID,
                  request.expectedRevisionID == base.expectedRevisionID,
                  request.command == base.command, request.outputIntent == nil,
                  (request.additionalSources ?? []).isEmpty else {
                throw OperationError(code: .revisionConflict)
            }
            let opened = try await T023EditIO.open(files, request: request, expected: expectedSource)
            owned = opened
            let inspectionRequest = FoundationStageRequest(transport: opened.transport,
                manifest: files.manifest, phase: .inspect)
            try inspectionRequest.validate()
            _ = await reporter.report(.phaseStarted(.worker))
            await context.checkpoints.reached("nativeSubmit", id: request.operationID)
            let inspected = try await client.execute(inspectionRequest, credential: nil,
                sources: [opened.source], stages: [])
            try inspected.validate(for: inspectionRequest)
            if let error = inspected.error { throw error }
            guard let inspection = inspected.inspection, client.foundationDrained else {
                throw OperationError(code: .verificationFailed)
            }
            try PermissionAuthorizer.authorize(.edit, request: request,
                source: opened.transport.sources[0], inspection: inspection.policy)
            try PermissionAuthorizer.authorize(.copy, request: request,
                source: opened.transport.sources[0], inspection: inspection.policy)
            let editRequest = FoundationStageRequest(transport: opened.transport,
                manifest: files.manifest, phase: .roundTrip)
            try editRequest.validate()
            try Task.checkCancellation()
            // Other modes exercise lifecycle failure only; none can qualify an edit.
            let lifecycleMode = context.modes[request.operationID]
            client.armFoundationForQualification(lifecycleMode ?? .editText)
            let reply = try await client.execute(editRequest, credential: nil,
                sources: [opened.source], stages: [opened.stage])
            try reply.validate(for: editRequest)
            if let error = reply.error { throw error }
            guard reply.inspection == inspection, let receipt = reply.stage, client.foundationDrained else {
                throw OperationError(code: .verificationFailed)
            }
            guard lifecycleMode == nil else { throw OperationError(code: .verificationFailed) }
            _ = await reporter.report(.phaseStarted(.validation))
            await context.checkpoints.reached("validation", id: request.operationID, stage: opened.url)
            // This awaited THROWING proof is the only artifact construction path.
            let artifact = try await T023EditIO.validate(opened, files: files,
                request: editRequest, receipt: receipt, expected: expectedSource)
            try Task.checkCancellation()
            _ = await reporter.report(.phaseStarted(.publication))
            result = .success(try await publisher.publish(OutputPublicationRequest(
                transactionID: request.operationID, source: source, expectedSource: expectedSource,
                destination: context.destinations[request.operationID] ?? destination, artifact: artifact, intent: .newCopy)))
        } catch let error as OperationError { result = .failure(error) }
        catch is CancellationError { result = .failure(OperationError(code: .cancelled)) }
        catch { result = .failure(OperationError(code: .verificationFailed)) }

        // Unknown native ownership retains descriptors/files and stops dispatch.
        guard client.foundationDrained else {
            // Exactly the active operation, never a registry or drain assertion.
            precondition(context.pending == nil)
            context.pending = owned
            return SchedulerCompletion(result: result, drain: .recoveryRequired)
        }
        do {
            if let owned {
                await context.checkpoints.reached("beforeCleanup", id: request.operationID, stage: owned.url)
                try await T023EditIO.cleanup(owned)
                await context.checkpoints.reached("afterCleanup", id: request.operationID, stage: owned.url)
            }
        } catch {
            return SchedulerCompletion(result: .failure(OperationError(code: .verificationFailed)), drain: .recoveryRequired)
        }
        let requiresRecovery: Bool
        if case .failure(let error) = result { requiresRecovery = error.code == .recoveryRequired }
        else { requiresRecovery = false }
        return SchedulerCompletion(result: result, drain: requiresRecovery || !client.foundationDrained ? .recoveryRequired : .drained)
    }
}

/// Synthetic scope shared by the executable slices, capped at three requests.
@MainActor private final class T023ExpandedScope {
    let root: URL
    let original: T023FixtureIO.Readback
    let points: T023Checkpoints
    let trace: T023PublicationTrace
    let runner: T023FoundationHarness
    private let base: OperationRequest
    private var count = 0

    init(files: ContentFiles) async throws {
        root = files.root; base = files.transport.operation
        original = try await T023FixtureIO.read(root.appendingPathComponent("selected.pdf"))
        let points = T023Checkpoints(), trace = T023PublicationTrace(pauses: points)
        self.points = points; self.trace = trace
        runner = try T023FoundationHarness(files: files,
            source: FileAccessSelection(id: UUID(), selectedURL: root.appendingPathComponent("selected.pdf"), role: .sourceRead),
            destination: FileAccessSelection(id: UUID(), selectedURL: root.appendingPathComponent("default.pdf"), role: .outputWrite),
            expectedSource: original.fingerprint, grants: FileGrantStore(), trace: trace, checkpoints: points)
    }
    func url(_ name: String) -> URL { root.appendingPathComponent(name) }
    func request(revision: RevisionID? = nil) -> OperationRequest {
        precondition(count < 3); count += 1
        return OperationRequest(operationID: UUID(), sessionID: base.sessionID,
            expectedRevisionID: revision ?? base.expectedRevisionID, command: base.command, idempotencyKey: UUID())
    }
    func submit(_ request: OperationRequest, _ name: String) async throws {
        try await runner.submit(request, destination: url(name))
    }
    func wait(_ point: String, _ request: OperationRequest) async throws {
        for _ in 0..<240 {
            if await points.saw(point, request.operationID) { return }
            if let snapshot = await runner.snapshot(request.operationID), snapshot.result != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw OperationError(code: .verificationFailed)
    }
    func onlyQueued(_ request: OperationRequest) async throws {
        let observed = await runner.snapshot(request.operationID)
        let snapshot = try XCTUnwrap(observed)
        XCTAssertNil(snapshot.result); XCTAssertEqual(snapshot.events.count, 1)
        guard let first = snapshot.events.first, case .queued = first.kind else {
            XCTFail("Queued work must have no worker phase or terminal"); return
        }
    }
    func oneTerminal(_ request: OperationRequest) async throws {
        let observed = await runner.snapshot(request.operationID)
        let snapshot = try XCTUnwrap(observed)
        XCTAssertEqual(snapshot.droppedEvents, 0)
        XCTAssertNotNil(snapshot.result)
        if case .success(let receipt)? = snapshot.result { XCTAssertEqual(receipt.transactionID, request.operationID) }
        XCTAssertEqual(snapshot.events.filter { if case .terminal = $0.kind { return true }; return false }.count, 1)
        XCTAssertEqual(snapshot.events.map(\.sequence), Array(1...UInt64(snapshot.events.count)))
    }
    func failure(_ request: OperationRequest, _ expected: OperationErrorCode) async throws {
        let result = try await runner.value(request.operationID)
        switch result {
        case .success: XCTFail("Expected precise refusal \(expected)")
        case .failure(let error): XCTAssertEqual(error.code, expected)
        }
        try await oneTerminal(request)
    }
    func checkOutput(_ name: String, receipt: OutputPublicationReceipt) async throws {
        let output = try await T023FixtureIO.read(url(name))
        XCTAssertEqual(output.fingerprint.sha256, receipt.outputSHA256)
        XCTAssertEqual(output.fingerprint.byteCount, receipt.byteCount)
        XCTAssertEqual(output.mode, 0o600); XCTAssertNil(receipt.backupURL)
        XCTAssertNotEqual(output.fingerprint.identity, original.fingerprint.identity)
        let originalBytes = original.bytes
        try await Task.detached { try T023EditOracle.check(original: originalBytes, candidate: output.bytes) }.value
    }
    func noOutput(_ name: String) async throws {
        let missing = try await Self.absent(url(name)); XCTAssertTrue(missing)
    }
    func sourceUnchanged() async throws {
        let after = try await T023FixtureIO.read(url("selected.pdf")); XCTAssertEqual(after, original)
    }
    func nativePhase(_ request: OperationRequest, _ phase: FoundationQualificationPhase) async throws -> FoundationQualificationObservation {
        for _ in 0..<240 {
            do {
                if let value = try await runner.nativeControl(request.operationID, "observe"), value.phase == phase { return value }
            } catch let error as OperationError {
                if error.code != .resourceLimit { throw error }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw OperationError(code: .verificationFailed)
    }
    func waitForDeath(_ pid: Int32) async throws {
        guard pid > 0 else { throw OperationError(code: .verificationFailed) }
        for _ in 0..<80 {
            let dead = await Task.detached { errno = 0; return kill(pid, 0) == -1 && errno == ESRCH }.value
            if dead { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw OperationError(code: .verificationFailed)
    }
    func releaseNativeHolds() async { await runner.releaseNativeHolds() }

    nonisolated static func absent(_ url: URL) async throws -> Bool {
        try await Task.detached {
            var info = stat()
            if lstat(url.path, &info) == 0 { return false }
            guard errno == ENOENT else { throw OperationError(code: .verificationFailed) }
            return true
        }.value
    }
    nonisolated static func emptyStage(_ url: URL) async throws -> Bool {
        try await Task.detached {
            let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
            var info = stat()
            let valid = fstat(fd, &info) == 0 && info.st_uid == geteuid() && info.st_nlink == 1
                && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG)
            let closed = Darwin.close(fd)
            guard valid, closed == 0 else { throw OperationError(code: .verificationFailed) }
            return info.st_size == 0
        }.value
    }
    nonisolated static func mutate(_ url: URL) async throws {
        try await Task.detached {
            let fd = Darwin.open(url.path, O_RDWR | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
            let result = Result<Void, any Error> {
                var info = stat(), byte: UInt8 = 0
                guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_nlink == 1,
                      info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_size > 0,
                      pread(fd, &byte, 1, 0) == 1 else { throw OperationError(code: .verificationFailed) }
                byte ^= 1
                guard pwrite(fd, &byte, 1, 0) == 1, fsync(fd) == 0 else { throw OperationError(code: .verificationFailed) }
            }
            guard Darwin.close(fd) == 0 else { throw OperationError(code: .verificationFailed) }
            try result.get()
        }.value
    }
    nonisolated static func makeCollision(_ kind: String, source: URL, destination: URL) async throws {
        try await Task.detached {
            if kind == "symlink" {
                guard symlink(source.path, destination.path) == 0 else { throw OperationError(code: .verificationFailed) }
            } else if kind == "hardlink" {
                guard link(source.path, destination.path) == 0 else { throw OperationError(code: .verificationFailed) }
            } else {
                let fd = Darwin.open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW_ANY, 0o600)
                guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
                let bytes = Data("owned competing file".utf8)
                let wrote = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
                let synced = fsync(fd), closed = Darwin.close(fd)
                guard wrote == bytes.count, synced == 0, closed == 0 else { throw OperationError(code: .verificationFailed) }
            }
        }.value
    }
    nonisolated static func collisionWitness(_ url: URL) async throws -> Data {
        try await Task.detached {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_uid == geteuid() else { throw OperationError(code: .verificationFailed) }
            var proof = FoundationStageHostIO.identity(info)
            proof.append(Data("|\(info.st_mode)|\(info.st_nlink)|".utf8))
            if info.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK) {
                proof.append(Data(try FileManager.default.destinationOfSymbolicLink(atPath: url.path).utf8))
            } else {
                guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_size > 0,
                      info.st_size <= 1_048_576 else { throw OperationError(code: .verificationFailed) }
                let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
                guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                // Only the explicit 1 MiB synthetic collision witness may have
                // two links; production source admission still requires one.
                let result = Result<Data, any Error> {
                    var opened = stat()
                    guard fstat(fd, &opened) == 0, FoundationStageHostIO.identity(opened) == FoundationStageHostIO.identity(info),
                          opened.st_size == info.st_size, (1...2).contains(opened.st_nlink) else {
                        throw OperationError(code: .verificationFailed)
                    }
                    var bytes = Data(count: Int(info.st_size)), offset = 0
                    while offset < bytes.count {
                        let remaining = bytes.count - offset
                        let count = bytes.withUnsafeMutableBytes {
                            pread(fd, $0.baseAddress!.advanced(by: offset), remaining, off_t(offset))
                        }
                        if count < 0 && errno == EINTR { continue }
                        guard count > 0 else { throw OperationError(code: .verificationFailed) }
                        offset += count
                    }
                    return bytes
                }
                try handle.close()
                proof.append(try result.get())
            }
            return proof
        }.value
    }
}

/// Fixed test scope: at most three inputs, one uncertain native ownership.
@MainActor private final class T023OperationContext {
    let checkpoints: T023Checkpoints
    var destinations: [UUID: FileAccessSelection] = [:]
    var modes: [UUID: FoundationQualificationMode] = [:]
    var pending: T023EditIO.Owned?
    private var cleanupAttempted = false
    init(checkpoints: T023Checkpoints) { self.checkpoints = checkpoints }
    func cleanupRecovered(client: DocumentWorkerClient) async throws {
        guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
        if let owned = pending {
            guard !cleanupAttempted else { throw OperationError(code: .recoveryRequired) }
            cleanupAttempted = true // Never retry a failed close against a reused FD.
            await checkpoints.reached("beforeCleanup", id: owned.transport.operation.operationID, stage: owned.url)
            try await T023EditIO.cleanup(owned)
            pending = nil
            await checkpoints.reached("afterCleanup", id: owned.transport.operation.operationID, stage: owned.url)
        }
        guard client.foundationDrained else { throw OperationError(code: .recoveryRequired) }
    }
}

/// Continuations pause actual work; observations cannot supply artifacts or drain.
private actor T023Checkpoints {
    private var held: String?
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private var events: [(String, UUID, URL?)] = []
    func hold(_ point: String) { precondition(held == nil); held = point }
    func reached(_ point: String, id: UUID, stage: URL? = nil) async {
        precondition(events.count < 96)
        events.append((point, id, stage))
        if held == point && !released {
            await withCheckedContinuation { continuation = $0 }
        }
    }
    func saw(_ point: String, _ id: UUID) -> Bool { events.contains { $0.0 == point && $0.1 == id } }
    func stage(_ id: UUID) -> URL? { events.first { $0.1 == id && $0.2 != nil }?.2 }
    func order(_ point: String) -> [UUID] { events.filter { $0.0 == point }.map { $0.1 } }
    func precedes(_ first: String, _ a: UUID, _ second: String, _ b: UUID) -> Bool {
        guard let x = events.firstIndex(where: { $0.0 == first && $0.1 == a }),
              let y = events.firstIndex(where: { $0.0 == second && $0.1 == b }) else { return false }
        return x < y
    }
    func release() { released = true; continuation?.resume(); continuation = nil }
}

/// Per-execution synthetic descriptor ownership, not an alternate file service.
private nonisolated enum T023EditIO {
    struct Owned: Sendable {
        let source: FileHandle
        let stage: FileHandle
        let url: URL
        let identity: Data
        let transport: WorkerTransportRequest
    }

    static func open(_ files: ContentFiles, request: OperationRequest,
                     expected: FileAccessFingerprint) async throws -> Owned {
        try await Task.detached {
            let sourceFD = Darwin.open(files.root.appendingPathComponent("selected.pdf").path,
                O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard sourceFD >= 0 else { throw OperationError(code: .sourceChanged) }
            let source = FileHandle(fileDescriptor: sourceFD, closeOnDealloc: false)
            // OutputPublisher admits artifacts only beneath its private workspace.
            let url = files.root.appendingPathComponent("publication-workspace", isDirectory: true)
                .appendingPathComponent("edit-" + request.operationID.uuidString + "-" + UUID().uuidString + ".pdf")
            let stageFD = Darwin.open(url.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW_ANY, 0o600)
            guard stageFD >= 0 else {
                do { try source.close() } catch { throw OperationError(code: .recoveryRequired) }
                throw OperationError(code: .destinationUnavailable)
            }
            let stage = FileHandle(fileDescriptor: stageFD, closeOnDealloc: false)
            var info = stat()
            guard fstat(stageFD, &info) == 0 else {
                // No trustworthy identity for unlink; retain the path on failure.
                let sourceClose = Result { try source.close() }
                let stageClose = Result { try stage.close() }
                // Even successful closes cannot qualify an unwitnessed path.
                if case .failure = sourceClose { throw OperationError(code: .recoveryRequired) }
                if case .failure = stageClose { throw OperationError(code: .recoveryRequired) }
                throw OperationError(code: .recoveryRequired)
            }
            let identity = FoundationStageHostIO.identity(info)
            let original = files.transport.sources[0]
            let rebound = WorkerSourceDescriptor(operationID: request.operationID, sessionID: request.sessionID,
                revision: original.revision, identity: original.identity, byteCount: original.byteCount)
            let owned = Owned(source: source, stage: stage, url: url, identity: identity,
                transport: WorkerTransportRequest(schemaVersion: 1, operation: request, sources: [rebound],
                    stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: identity,
                        byteLimit: WorkerTransportCodec.maximumStageBytes)))
            do {
                guard info.st_size == 0, info.st_nlink == 1, info.st_uid == geteuid(),
                      info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_mode & 0o777 == 0o600,
                      identity != files.transport.stage.resourceIdentifier else {
                    throw OperationError(code: .verificationFailed)
                }
                try sourceProof(owned, files: files, expected: expected)
                return owned
            } catch {
                do { try remove(owned) } catch { throw OperationError(code: .recoveryRequired) }
                throw error
            }
        }.value
    }

    private static func sourceProof(_ owned: Owned, files: ContentFiles, expected: FileAccessFingerprint) throws {
        var info = stat()
        let descriptor = owned.transport.sources[0]
        guard fstat(owned.source.fileDescriptor, &info) == 0,
              info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_mode & 0o777 == 0o600,
              fcntl(owned.source.fileDescriptor, F_GETFL) & O_ACCMODE == O_RDONLY,
              FoundationStageHostIO.identity(info) == descriptor.identity.resourceIdentifier,
              expected.identity == FileAccessResourceIdentity(volumeID: UInt64(UInt32(bitPattern: info.st_dev)), fileID: UInt64(info.st_ino)),
              descriptor.revision.revisionID == owned.transport.operation.expectedRevisionID else {
            throw OperationError(code: .sourceChanged)
        }
        let bytes = try FoundationStageHostIO.read(owned.source, limit: descriptor.byteCount)
        guard bytes == files.bytes, FoundationStageHostIO.hash(bytes) == descriptor.revision.contentHash,
              descriptor.identity.contentHash == expected.sha256, descriptor.revision.contentHash == expected.sha256,
              descriptor.byteCount == expected.byteCount else { throw OperationError(code: .sourceChanged) }
    }

    static func validate(_ owned: Owned, files: ContentFiles, request: FoundationStageRequest,
                         receipt: WorkerStageReceipt, expected: FileAccessFingerprint) async throws -> OutputVerifiedFileArtifact {
        try await Task.detached {
            try sourceProof(owned, files: files, expected: expected)
            guard request.transport == owned.transport, request.manifest == files.manifest,
                  request.regenerationIndices == [0], files.manifest.pageIDs.count == 2 else {
                throw OperationError(code: .revisionConflict)
            }
            var info = stat(), path = stat()
            guard fstat(owned.stage.fileDescriptor, &info) == 0, lstat(owned.url.path, &path) == 0,
                  FoundationStageHostIO.identity(info) == owned.identity,
                  FoundationStageHostIO.identity(path) == owned.identity,
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_uid == geteuid(),
                  info.st_nlink == 1, info.st_mode & 0o777 == 0o600,
                  receipt.byteCount > 0, receipt.byteCount <= owned.transport.stage.byteLimit else {
                throw OperationError(code: .verificationFailed)
            }
            let bytes = try FoundationStageHostIO.read(owned.stage, limit: receipt.byteCount)
            guard FoundationStageHostIO.hash(bytes) == receipt.contentHash, bytes != files.bytes else {
                throw OperationError(code: .verificationFailed)
            }
            try T023EditOracle.check(original: files.bytes, candidate: bytes)
            // Prove the artifact path still names exactly the bytes just checked.
            let readback = try await T023FixtureIO.read(owned.url)
            guard readback.bytes == bytes, readback.mode == 0o600,
                  readback.fingerprint.sha256 == receipt.contentHash,
                  readback.fingerprint.identity == FileAccessResourceIdentity(
                    volumeID: UInt64(UInt32(bitPattern: info.st_dev)), fileID: UInt64(info.st_ino)) else {
                throw OperationError(code: .verificationFailed)
            }
            try sourceProof(owned, files: files, expected: expected)
            return OutputVerifiedFileArtifact(url: owned.url, sha256: receipt.contentHash,
                byteCount: receipt.byteCount, verificationID: request.transport.operation.operationID)
        }.value
    }

    static func cleanup(_ owned: Owned) async throws {
        try await Task.detached { try remove(owned) }.value
    }

    private static func remove(_ owned: Owned) throws {
        // One checked close attempt each. Unlink only this operation's identity.
        var failed = false
        do { try owned.source.close() } catch { failed = true }
        do { try owned.stage.close() } catch { failed = true }
        var info = stat()
        guard !failed, lstat(owned.url.path, &info) == 0,
              FoundationStageHostIO.identity(info) == owned.identity, info.st_nlink == 1,
              info.st_uid == geteuid(), info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              unlink(owned.url.path) == 0 else { throw OperationError(code: .verificationFailed) }
        guard lstat(owned.url.path, &info) == -1, errno == ENOENT else {
            throw OperationError(code: .verificationFailed)
        }
    }
}

/// Independent edit-aware proof. Every failed predicate throws before artifact
/// creation. Expected fixture bytes are read/render oracles only, never output.
private nonisolated enum T023EditOracle {
    static func check(original: Data, candidate: Data) throws {
        try autoreleasepool {
            let expected = ContentFixture.pdf(text: "NEW_T016")
            guard let a = PDFDocument(data: original), let b = PDFDocument(data: candidate),
                  let oracle = PDFDocument(data: expected), a.pageCount == 2, b.pageCount == 2,
                  !b.isLocked, a.isEncrypted == b.isEncrypted,
                  a.permissionsStatus == b.permissionsStatus, a.accessPermissions == b.accessPermissions,
                  NSDictionary(dictionary: a.documentAttributes ?? [:]).isEqual(to: b.documentAttributes ?? [:]),
                  let text = b.string, !text.contains("OLD_T016"),
                  ["NEW_T016", "KEEP_P1", "KEEP_P2"].allSatisfy({ text.contains($0) }),
                  let selection = uniqueSelection(b),
                  let reference = uniqueSelection(oracle),
                  let edited = b.page(at: 0), let target = oracle.page(at: 0),
                  selection.pages.count == 1, selection.pages.first == edited else {
                throw OperationError(code: .verificationFailed)
            }
            let x = selection.bounds(for: edited), y = reference.bounds(for: target)
            guard [x.minX - y.minX, x.minY - y.minY, x.width - y.width, x.height - y.height]
                .allSatisfy({ $0.isFinite && abs($0) <= 0.1 }),
                  try ContentOracle.pixels(candidate, page: 0) == ContentOracle.pixels(expected, page: 0),
                  try ContentOracle.pixels(candidate, page: 0) != ContentOracle.pixels(original, page: 0),
                  try ContentOracle.pixels(candidate, page: 1) == ContentOracle.pixels(original, page: 1) else {
                throw OperationError(code: .verificationFailed)
            }
            for index in 0..<2 {
                guard let before = a.page(at: index), let after = b.page(at: index),
                      before.rotation == after.rotation, before.annotations.isEmpty, after.annotations.isEmpty,
                      index == 0 || before.string == after.string else {
                    throw OperationError(code: .fidelityRequiresReview)
                }
                for box in [PDFDisplayBox.mediaBox, .cropBox, .bleedBox, .trimBox, .artBox] {
                    guard before.bounds(for: box) == after.bounds(for: box) else {
                        throw OperationError(code: .fidelityRequiresReview)
                    }
                }
                try resources(before, after)
            }
        }
    }

    private static func uniqueSelection(_ document: PDFDocument) -> PDFSelection? {
        let matches = document.findString("NEW_T016", withOptions: [])
        return matches.count == 1 ? matches.first : nil
    }

    private static func resources(_ before: PDFPage, _ after: PDFPage) throws {
        func entries(_ page: PDFPage) throws -> [String: CGPDFObjectRef] {
            guard let dictionary = page.pageRef?.dictionary else { throw OperationError(code: .verificationFailed) }
            var resources: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources else {
                throw OperationError(code: .verificationFailed)
            }
            return members(resources)
        }
        let a = try entries(before), b = try entries(after)
        guard Set(a.keys) == ["Font", "XObject"], Set(b.keys) == Set(a.keys) else {
            throw OperationError(code: .fidelityRequiresReview)
        }
        for category in a.keys {
            var left: CGPDFDictionaryRef?, right: CGPDFDictionaryRef?
            guard let old = a[category], let new = b[category],
                  CGPDFObjectGetValue(old, .dictionary, &left), let left,
                  CGPDFObjectGetValue(new, .dictionary, &right), let right else {
                throw OperationError(code: .verificationFailed)
            }
            let original = members(left), saved = members(right)
            for (name, value) in original {
                guard let replacement = saved[name], try read(value, depth: 0) == read(replacement, depth: 0) else {
                    throw OperationError(code: .fidelityRequiresReview)
                }
            }
            if category == "XObject" {
                guard saved.count == original.count else { throw OperationError(code: .fidelityRequiresReview) }
            }
        }
    }

    private indirect enum Value: Equatable {
        case name(String), integer(Int), real(Double), boolean(Bool), null
        case string(Data), array([Value]), dictionary([String: Value]), stream([String: Value], Data, Int)
    }

    private static func members(_ dictionary: CGPDFDictionaryRef) -> [String: CGPDFObjectRef] {
        var values: [String: CGPDFObjectRef] = [:]
        withUnsafeMutablePointer(to: &values) { pointer in
            CGPDFDictionaryApplyFunction(dictionary, { name, object, context in
                guard let context else { return }
                context.assumingMemoryBound(to: [String: CGPDFObjectRef].self).pointee[String(cString: name)] = object
            }, pointer)
        }
        return values
    }

    private static func dictionary(_ dictionary: CGPDFDictionaryRef, depth: Int,
                                   compressedStream: Bool = false) throws -> [String: Value] {
        var result: [String: Value] = [:]
        for (key, object) in members(dictionary) {
            // Compression syntax may change during a full save; decoded data and
            // every semantic stream entry (including masks) must remain exact.
            if compressedStream && ["Length", "Filter", "DecodeParms"].contains(key) { continue }
            result[key] = try read(object, depth: depth + 1)
        }
        return result
    }

    private static func read(_ object: CGPDFObjectRef, depth: Int) throws -> Value {
        guard depth < 12 else { throw OperationError(code: .verificationFailed) }
        switch CGPDFObjectGetType(object) {
        case .null: return .null
        case .boolean:
            var value: CGPDFBoolean = 0
            if CGPDFObjectGetValue(object, .boolean, &value) { return .boolean(value != 0) }
        case .integer:
            var value: CGPDFInteger = 0
            if CGPDFObjectGetValue(object, .integer, &value) { return .integer(value) }
        case .real:
            var value: CGPDFReal = 0
            if CGPDFObjectGetValue(object, .real, &value), value.isFinite { return .real(Double(value)) }
        case .name:
            var value: UnsafePointer<CChar>?
            if CGPDFObjectGetValue(object, .name, &value), let value { return .name(String(cString: value)) }
        case .string:
            var value: CGPDFStringRef?
            if CGPDFObjectGetValue(object, .string, &value), let value, let bytes = CGPDFStringGetBytePtr(value) {
                return .string(Data(bytes: bytes, count: CGPDFStringGetLength(value)))
            }
        case .array:
            var value: CGPDFArrayRef?
            if CGPDFObjectGetValue(object, .array, &value), let value {
                var items: [Value] = []
                for index in 0..<CGPDFArrayGetCount(value) {
                    var item: CGPDFObjectRef?
                    guard CGPDFArrayGetObject(value, index, &item), let item else { throw OperationError(code: .verificationFailed) }
                    items.append(try read(item, depth: depth + 1))
                }
                return .array(items)
            }
        case .dictionary:
            var value: CGPDFDictionaryRef?
            if CGPDFObjectGetValue(object, .dictionary, &value), let value {
                return .dictionary(try dictionary(value, depth: depth))
            }
        case .stream:
            var value: CGPDFStreamRef?
            if CGPDFObjectGetValue(object, .stream, &value), let value, let entries = CGPDFStreamGetDictionary(value) {
                var format = CGPDFDataFormat.raw
                guard let bytes = CGPDFStreamCopyData(value, &format) else { throw OperationError(code: .verificationFailed) }
                return .stream(try dictionary(entries, depth: depth, compressedStream: true), bytes as Data, Int(format.rawValue))
            }
        @unknown default: break
        }
        throw OperationError(code: .verificationFailed)
    }
}

private actor T023PublicationTrace: FileAccessIOObserver {
    private var events: [UUID: [FileAccessIOCheckpoint]] = [:]
    private let pauses: T023Checkpoints?
    init(pauses: T023Checkpoints? = nil) { self.pauses = pauses }
    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        events[operationID, default: []].append(checkpoint)
        await pauses?.reached(checkpoint.rawValue, id: operationID)
    }
    func checkpoints(for operationID: UUID) -> [FileAccessIOCheckpoint] { events[operationID] ?? [] }
}

private nonisolated struct T023Diagnostics: OutputPublicationDiagnosticSink {
    func emit(_ value: RedactedDiagnostic) async {}
}

/// Only explicit synthetic files from ContentFiles; no directory discovery or
/// user files. All native IO/parse/render work is awaited off the main actor.
private nonisolated enum T023FixtureIO {
    struct Readback: Sendable, Equatable {
        let bytes: Data
        let fingerprint: FileAccessFingerprint
        let mode: mode_t
    }

    static func witnessRoot(_ files: ContentFiles) async throws -> Data {
        try await Task.detached { try rootIdentity(files.root) }.value
    }

    static func prepare(_ files: ContentFiles, expectedRoot: Data) async throws {
        try await Task.detached {
            guard try rootIdentity(files.root) == expectedRoot else { throw OperationError(code: .verificationFailed) }
            guard mkdir(files.root.appendingPathComponent("publication-workspace").path, 0o700) == 0 else {
                throw OperationError(code: .destinationUnavailable)
            }
        }.value
    }

    static func sourceIdentity(_ files: ContentFiles) async throws -> Data {
        try await Task.detached {
            var info = stat()
            guard fstat(files.source.fileDescriptor, &info) == 0,
                  fcntl(files.source.fileDescriptor, F_GETFL) & O_ACCMODE == O_RDONLY else {
                throw OperationError(code: .verificationFailed)
            }
            return FoundationStageHostIO.identity(info)
        }.value
    }

    static func read(_ url: URL) async throws -> Readback {
        try await Task.detached {
            let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            let result: Result<Readback, any Error>
            do {
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
                      info.st_uid == geteuid(), info.st_nlink == 1 else { throw OperationError(code: .verificationFailed) }
                let bytes = try FoundationStageHostIO.read(handle, limit: Int64(info.st_size))
                result = .success(Readback(bytes: bytes, fingerprint: FileAccessFingerprint(
                    identity: FileAccessResourceIdentity(volumeID: UInt64(UInt32(bitPattern: info.st_dev)), fileID: UInt64(info.st_ino)),
                    sha256: FoundationStageHostIO.hash(bytes), byteCount: Int64(bytes.count)), mode: info.st_mode & 0o777))
            } catch { result = .failure(error) }
            try handle.close() // One checked attempt, including every failed read.
            return try result.get()
        }.value
    }

    private static func rootIdentity(_ root: URL) throws -> Data {
        let fd = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
        var info = stat()
        let valid = fstat(fd, &info) == 0 && info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            && info.st_uid == geteuid() && info.st_mode & 0o077 == 0
        let closed = Darwin.close(fd)
        guard valid, closed == 0 else { throw OperationError(code: .verificationFailed) }
        return FoundationStageHostIO.identity(info)
    }

    static func cleanup(_ files: ContentFiles, expectedRoot: Data?) async throws {
        // Detached cleanup is awaited and deliberately not cancelled with the
        // test task; do not use ContentFiles.close's best-effort removal defers.
        try await Task.detached {
            var failed = false
            do { try files.source.close() } catch { failed = true }
            do { try files.stage.close() } catch { failed = true }
            guard !failed, let expectedRoot, try rootIdentity(files.root) == expectedRoot else {
                throw OperationError(code: .verificationFailed)
            }
            try FileManager.default.removeItem(at: files.root)
            var remaining = stat()
            guard lstat(files.root.path, &remaining) == -1, errno == ENOENT else {
                throw OperationError(code: .verificationFailed)
            }
        }.value
    }
}
#endif
