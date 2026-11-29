#if DEBUG
import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Signed, embedded-service tests using synthetic documents. Parent executes qualification.
@MainActor final class DocumentWorkerClientTests: XCTestCase {
    // Each independent scenario starts/ends with an explicit user-recovery
    // action through the real signed service. Never reset private client state.
    nonisolated override func setUp() async throws {
        try await super.setUp()
        try await Self.prepareExplicitUserSession()
    }
    nonisolated override func tearDown() async throws {
        try await Self.prepareExplicitUserSession()
        try await super.tearDown()
    }
    private static func prepareExplicitUserSession() async throws {
        let recovery = DocumentWorkerClient()
        defer { recovery.close() }
        let until = ContinuousClock.now.advanced(by: .seconds(4))
        repeat {
            do { try await recovery.recover(); return }
            catch let error as OperationError where error.code == .recoveryRequired {
                // A busy reply is not cleanup proof. Query again only while
                // preparing this separate test scenario; never replay a job.
                guard ContinuousClock.now < until else { throw error }
                await Task.yield()
            }
        } while ContinuousClock.now < until
        throw OperationError(code: .recoveryRequired)
    }
    func testSignedDescriptorTransferReadsActualBytesAndParentReadsClosedStage() async throws {
        for mode in [O_WRONLY, O_RDWR] {
            let f = try T012Fixture(); defer { f.remove() }
            let wire = T012Wire(); defer { wire.close() }
            let output: FileHandle
            if mode == O_WRONLY { output = f.stage } else { output = try f.open(f.stageURL, O_RDWR) }
            let reply = try await wire.qualify(f, stages: [output])
            let observation = try requireSuccess(reply, f)
            XCTAssertGreaterThan(observation.processID, 0)
            XCTAssertNotEqual(observation.processID, getpid())
            XCTAssertEqual(observation.processID, wire.processID)
            XCTAssertFalse(observation.isMainThread)
            XCTAssertEqual(observation.sources, [DescriptorSourceObservation(before: f.identity, after: f.identity,
                                                                             byteCount: Int64(f.bytes.count))])
            XCTAssertEqual(observation.receivedHandleCount, 2)
            XCTAssertEqual(observation.closedHandleCount, 2)
            XCTAssertEqual(observation.nativeEntryCount, 1)
            XCTAssertEqual(observation.nativeLifecycleBalanced, true)
            XCTAssertEqual(observation.maximumActiveNativeJobs, 1)
            XCTAssertEqual(observation.maximumRasterPages, 1)
            let actual = try f.stageBytes() // Fresh parent read, after receiver close.
            XCTAssertEqual(actual, f.canary)
            XCTAssertEqual(observation.stage, WorkerStageReceipt(contentHash: T012Fixture.hash(actual), byteCount: Int64(actual.count)))
            try f.assertUnpublished()
        }
    }

    func testReceiverRefusesWrongModesNonregularAppendAndNonemptyStage() async throws {
        let wire = T012Wire(); defer { wire.close() }
        for variant in 0..<8 {
            let f = try T012Fixture(); defer { f.remove() }
            var sources = [f.source], stages = [f.stage]
            let expected: OperationErrorCode
            switch variant {
            case 0: sources = [try f.open(f.sourceURL, O_RDWR)]; expected = .permissionDenied
            case 1: sources = [try f.pipeReadEnd()]; expected = .unsupportedContent
            case 2: sources = [try f.open(f.root, O_RDONLY | O_DIRECTORY)]; expected = .unsupportedContent
            case 3: stages = [try f.open(f.stageURL, O_RDONLY)]; expected = .permissionDenied
            case 4: stages = [try f.open(f.stageURL, O_WRONLY | O_APPEND)]; expected = .permissionDenied
            case 5: stages = [try f.pipeWriteEnd()]; expected = .unsupportedContent
            case 6: stages = [try f.open(f.root, O_RDONLY | O_DIRECTORY)]; expected = .unsupportedContent
            default:
                try Data("occupied".utf8).write(to: f.stageURL)
                expected = .verificationFailed
            }
            let before = try f.stageBytes()
            let reply = try await wire.qualify(f, sources: sources, stages: stages)
            try requireRefusal(reply, expected, handles: 2)
            XCTAssertEqual(try f.stageBytes(), before)
            try f.assertUnpublished()
        }
    }

    func testReceiverRefusesSourceStageAliasAndHardLinkedResources() async throws {
        let wire = T012Wire(); defer { wire.close() }
        for variant in 0..<3 {
            let f = try T012Fixture(); defer { f.remove() }
            let stages: [FileHandle]
            if variant == 0 {
                stages = [try f.open(f.sourceURL, O_WRONLY)] // Same inode as source.
            } else {
                let target = variant == 1 ? f.sourceURL : f.stageURL
                try FileManager.default.linkItem(at: target, to: f.root.appendingPathComponent("owned-link"))
                stages = [f.stage]
            }
            let reply = try await wire.qualify(f, stages: stages)
            try requireRefusal(reply, .nameCollision, handles: 2)
            XCTAssertEqual(try f.stageBytes(), Data())
            try f.assertUnpublished()
        }
    }

    func testReceiverChecksExactHandleCountsAndActualIdentitySizeAndHash() async throws {
        let wire = T012Wire(); defer { wire.close() }
        for variant in 0..<7 {
            let f = try T012Fixture(); defer { f.remove() }
            var bytes = try f.encoded(), sources = [f.source], stages = [f.stage]
            let expected: OperationErrorCode
            switch variant {
            case 0: sources = []; expected = .verificationFailed
            case 1: sources.append(try f.open(f.sourceURL, O_RDONLY)); expected = .verificationFailed
            case 2: stages = []; expected = .verificationFailed
            case 3: stages.append(try f.open(f.stageURL, O_WRONLY)); expected = .verificationFailed
            case 4:
                bytes = try T012JSON.replacing(bytes, at: ["transport", "sources", "0", "byteCount"], with: f.bytes.count + 1)
                expected = .sourceChanged
            case 5:
                let falseHash = String(repeating: "b", count: 64)
                bytes = try T012JSON.replacing(bytes, at: ["transport", "sources", "0", "identity", "contentHash"], with: falseHash)
                bytes = try T012JSON.replacing(bytes, at: ["transport", "sources", "0", "revision", "contentHash"], with: falseHash)
                expected = .sourceChanged
            default:
                bytes = try T012JSON.replacing(bytes, at: ["transport", "stage", "resourceIdentifier"], with: Data(repeating: 0, count: 16).base64EncodedString())
                expected = .sourceChanged
            }
            let reply = try await wire.qualifyBytes(bytes, sources: sources, stages: stages)
            try requireRefusal(reply, expected, handles: sources.count + stages.count)
            XCTAssertEqual(try f.stageBytes(), Data())
            try f.assertUnpublished()
        }
    }

    func testMalformedWireIsRefusedBeforeNativeEntryAndClosesReceivedHandles() async throws {
        let f = try T012Fixture(); defer { f.remove() }
        let wire = T012Wire(); defer { wire.close() }
        let bytes = try T012JSON.replacing(f.encoded(), at: ["transport", "operation", "command"],
                                          with: ["unsupportedCommand": [:]])
        let reply = try await wire.qualifyBytes(bytes, sources: [f.source], stages: [f.stage])
        try requireRefusal(reply, .unsupportedContent, handles: 2)
        XCTAssertEqual(try f.stageBytes(), Data())
        // A received XPC duplicate was closed; caller's original capabilities live.
        XCTAssertNotEqual(fcntl(f.source.fileDescriptor, F_GETFD), -1)
        XCTAssertNotEqual(fcntl(f.stage.fileDescriptor, F_GETFD), -1)
        try f.assertUnpublished()
    }

    func testPreparedDescriptorMutationAfterActualReadIsRefused() async throws {
        let f = try T012Fixture(); defer { f.remove() }
        let wire = T012Wire(); defer { wire.close() }
        async let result = wire.qualify(f, checkpoint: .afterSourceRead)
        let before = try await wire.wait(f.id, phase: .sourceRead)
        XCTAssertEqual(before.sources.first?.before, f.identity)
        XCTAssertEqual(before.sources.first?.byteCount, Int64(f.bytes.count))
        // FD is read-only, but another capability can still modify its inode.
        var changed = f.bytes; changed[changed.startIndex] ^= 1
        let writer = try f.open(f.sourceURL, O_WRONLY)
        try writer.write(contentsOf: changed)
        try f.close(writer)
        _ = try await wire.control(f.id, .release)
        let reply = try await result
        XCTAssertEqual(reply.error?.code, .sourceChanged)
        XCTAssertNil(reply.observation?.stage)
        XCTAssertEqual(try f.stageBytes(), Data())
        XCTAssertEqual(try Data(contentsOf: f.sourceURL), changed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: f.finalURL.path))
    }

    func testProductionSelectorStaysUnavailableWithoutFeatureProducer() async throws {
        let f = try T012Fixture(); defer { f.remove() }
        let wire = T012Wire(); defer { wire.close() }
        let raw = try await wire.execute(JSONEncoder().encode(f.request), sources: [f.source], stages: [f.stage])
        let reply = try JSONDecoder().decode(WorkerTransportReply.self, from: raw)
        XCTAssertEqual(reply.error?.code, .providerUnavailable)
        XCTAssertNil(reply.stage)
        XCTAssertEqual(try f.stageBytes(), Data())
        try f.assertUnpublished()
    }

    func testT077SignedReaderOpenSnapshotsExactAuthoredInfoFixture() async throws {
        let root = try physicalTestTemporaryDirectory()
            .appendingPathComponent("T077-reader-open-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let workspace = root.appendingPathComponent("private", isDirectory: true)
        let client = DocumentWorkerClient()
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace),
            workspaceURL: workspace, client: client)
        let sourceURL = root.appendingPathComponent("e2-authored-info.pdf")
        let input = t077AuthoredInfoControlPDF()
        do {
            try input.write(to: sourceURL, options: .withoutOverwriting)
            let before = try client.qualificationSnapshot()
            let session = try await reader.open(.init(id: UUID(), selectedURL: sourceURL, role: .sourceRead))
            let afterOpen = try client.qualificationSnapshot()
            XCTAssertEqual(afterOpen.submittedJobs, before.submittedJobs + 1)
            XCTAssertEqual(afterOpen.terminalResumptions, before.terminalResumptions + 1)
            XCTAssertTrue(client.foundationDrained)
            XCTAssertEqual(session.lockState, .unlocked)
            XCTAssertFalse(session.permissionSnapshot.encrypted)
            try session.permissionSnapshot.authorize(.edit)

            let revision = try XCTUnwrap(session.currentRevisionID)
            XCTAssertEqual(session.importedRevisionID, revision)
            let committed = try XCTUnwrap(session.revisions.first { $0.revisionID == revision })
            XCTAssertEqual(committed.verificationState, .verified)
            XCTAssertEqual(committed.byteCount, Int64(input.count))
            XCTAssertEqual(committed.contentHash, T012Fixture.hash(input))
            XCTAssertEqual(committed.pageManifest.pageIDs.count, 2)
            let presentation = try await reader.presentationSnapshot(session: session.sessionID, revision: revision)
            XCTAssertEqual(presentation.sessionID, session.sessionID)
            XCTAssertEqual(presentation.revisionID, revision)
            XCTAssertEqual(presentation.pageManifest, committed.pageManifest)
            XCTAssertEqual(presentation.contentHash, committed.contentHash)
            XCTAssertEqual(presentation.readOnlyData, input)
            let after = try await reader.snapshot(session: session.sessionID)
            XCTAssertEqual(after, session)
            XCTAssertEqual(try Data(contentsOf: sourceURL), input)
        } catch {
            if (try? await reader.finish()) != nil { try? FileManager.default.removeItem(at: root) }
            throw error
        }
        try await reader.finish()
        try FileManager.default.removeItem(at: root)
    }

    // Hosted Apply qualification through the real Reader reservation and new-copy publisher.
    func testT077HostedApplyPublishesOnlyTheExactVerifiedNewCopy() async throws {
        try await withT077HostedSource(t077AuthoredInfoControlPDF()) { reader, session, sourceURL, input in
            let revision = try XCTUnwrap(session.currentRevisionID)
            let binding = RevisionBinding(revisionID: revision, contentHash: T012Fixture.hash(input))
            let user = "t077-test-user"
            let owner = "t077-test-owner"
            let destination = sourceURL.deletingLastPathComponent().appendingPathComponent("protected.pdf")
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            let before = try reader.client.qualificationSnapshot()
            do {
                _ = try await reader.applyProtectionAndSaveCopy(
                    t077HostedApplyRequest(session: session, revision: RevisionID(rawValue: UUID())),
                    user: EphemeralPDFCredential(password: user), owner: EphemeralPDFCredential(password: owner),
                    destination: .init(id: UUID(), selectedOutputURL: destination))
                XCTFail("A stale revision must refuse publication")
            } catch let failure as OperationError {
                XCTAssertEqual(failure.code, .revisionConflict)
            }
            XCTAssertEqual(try reader.client.qualificationSnapshot().submittedJobs, before.submittedJobs)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            let request = t077HostedApplyRequest(session: session, revision: revision)
            var nativeReply: FoundationStageReply?
            reader.client.alterNextFoundationReplyForQualification { data in
                nativeReply = try WorkerTransportCodec.decode(FoundationStageReply.self, data)
                return data
            }
            let published = try await reader.applyProtectionAndSaveCopy(request,
                user: EphemeralPDFCredential(password: user), owner: EphemeralPDFCredential(password: owner),
                destination: .init(id: UUID(), selectedOutputURL: destination))
            let reply = try XCTUnwrap(nativeReply)
            let stage = try XCTUnwrap(reply.stage)
            XCTAssertNil(reply.error)
            XCTAssertEqual(reply.operationID, request.operationID)
            XCTAssertEqual(reply.sessionID, session.sessionID)
            XCTAssertEqual(reply.revision, binding)
            XCTAssertEqual(reply.cleanup, .init(operationID: request.operationID, stageID: reply.stageID,
                received: 2, closed: 2))
            XCTAssertTrue(reader.client.foundationDrained)
            XCTAssertEqual(try reader.client.qualificationSnapshot().submittedJobs, before.submittedJobs + 1)

            let bytes = try Data(contentsOf: destination)
            XCTAssertEqual(published.transactionID, request.operationID)
            XCTAssertEqual(published.outputSHA256, stage.contentHash)
            XCTAssertEqual(published.byteCount, stage.byteCount)
            XCTAssertEqual(T012Fixture.hash(bytes), stage.contentHash)
            XCTAssertEqual(Int64(bytes.count), stage.byteCount)
            XCTAssertNil(published.backupURL)
            XCTAssertNil(published.cleanupWarning)
            XCTAssertNotEqual(bytes, input)
            try assertT077Protection(bytes, user: user, owner: owner, pageCount: 2)
            let reopened = try XCTUnwrap(PDFDocument(data: bytes))
            XCTAssertTrue(reopened.unlock(withPassword: owner))
            let attributes = try XCTUnwrap(reopened.documentAttributes)
            XCTAssertEqual(attributes[PDFDocumentAttribute.titleAttribute] as? String, "E2 platform synthetic")
            XCTAssertEqual(attributes[PDFDocumentAttribute.authorAttribute] as? String, "Fixture generator")
            try await assertT077HostedBase(reader, session: session, sourceURL: sourceURL, input: input)

            let alias = destination.deletingLastPathComponent().appendingPathComponent("source-alias.pdf")
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: sourceURL)
            for occupied in [destination, sourceURL, alias] {
                do {
                    _ = try await reader.applyProtectionAndSaveCopy(
                        t077HostedApplyRequest(session: session, revision: revision),
                        user: EphemeralPDFCredential(password: user), owner: EphemeralPDFCredential(password: owner),
                        destination: .init(id: UUID(), selectedOutputURL: occupied))
                    XCTFail("An existing selected name must be refused")
                } catch let failure as OperationError {
                    XCTAssertEqual(failure.code, .nameCollision)
                }
                XCTAssertEqual(try Data(contentsOf: destination), bytes)
                try await assertT077HostedBase(reader, session: session, sourceURL: sourceURL, input: input)
            }
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: alias.path), sourceURL.path)
        }
    }

    func testT077HostedApplySurfacesNoInfoFidelityRefusal() async throws {
        try await withT077HostedSource(E1SyntheticPDF.make()) { reader, session, sourceURL, input in
            let revision = try XCTUnwrap(session.currentRevisionID)
            let destination = sourceURL.deletingLastPathComponent().appendingPathComponent("refused.pdf")
            let request = t077HostedApplyRequest(session: session, revision: revision)
            var nativeReply: FoundationStageReply?
            reader.client.alterNextFoundationReplyForQualification { data in
                nativeReply = try WorkerTransportCodec.decode(FoundationStageReply.self, data)
                return data
            }
            do {
                _ = try await reader.applyProtectionAndSaveCopy(request,
                    user: EphemeralPDFCredential(password: "t077-test-user"),
                    owner: EphemeralPDFCredential(password: "t077-test-owner"),
                    destination: .init(id: UUID(), selectedOutputURL: destination))
                XCTFail("The no-Info fixture must refuse publication")
            } catch let failure as OperationError {
                XCTAssertEqual(failure.code, .fidelityRequiresReview)
            }
            let reply = try XCTUnwrap(nativeReply)
            XCTAssertEqual(reply.operationID, request.operationID)
            XCTAssertEqual(reply.error?.code, .fidelityRequiresReview)
            XCTAssertNil(reply.stage)
            XCTAssertEqual(reply.cleanup, .init(operationID: request.operationID, stageID: reply.stageID,
                received: 2, closed: 2))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            XCTAssertTrue(reader.client.foundationDrained)
            try await assertT077HostedBase(reader, session: session, sourceURL: sourceURL, input: input)
        }
    }

    func testT077HostedApplyCancellationRespectsPublicationBoundary() async throws {
        let observer = T077PublicationCancellation()
        try await withT077HostedSource(t077AuthoredInfoControlPDF(), observer: observer) { reader, session, sourceURL, input in
            let revision = try XCTUnwrap(session.currentRevisionID)
            let user = try EphemeralPDFCredential(password: "t077-test-user")
            let owner = try EphemeralPDFCredential(password: "t077-test-owner")
            let parent = sourceURL.deletingLastPathComponent()
            let request = t077HostedApplyRequest(session: session, revision: revision)
            let before = parent.appendingPathComponent("cancelled.pdf")
            await observer.arm(.beforeAtomicPublish, operationID: request.operationID, reader: reader)
            do {
                _ = try await reader.applyProtectionAndSaveCopy(request, user: user, owner: owner,
                    destination: .init(id: UUID(), selectedOutputURL: before))
                XCTFail("Cancellation before publication must refuse the copy")
            } catch let failure as OperationError {
                XCTAssertEqual(failure.code, .cancelled)
            }
            let beforeReached = await observer.didCancel
            XCTAssertTrue(beforeReached)
            XCTAssertFalse(FileManager.default.fileExists(atPath: before.path))
            try await assertT077HostedBase(reader, session: session, sourceURL: sourceURL, input: input)

            let fresh = t077HostedApplyRequest(session: session, revision: revision)
            let after = parent.appendingPathComponent("durable.pdf")
            await observer.arm(.afterAtomicPublishBeforeReceipt, operationID: fresh.operationID, reader: reader)
            let receipt = try await reader.applyProtectionAndSaveCopy(fresh, user: user, owner: owner,
                destination: .init(id: UUID(), selectedOutputURL: after))
            let afterReached = await observer.didCancel
            XCTAssertTrue(afterReached)
            let bytes = try Data(contentsOf: after)
            XCTAssertEqual(receipt.transactionID, fresh.operationID)
            XCTAssertEqual(receipt.outputSHA256, T012Fixture.hash(bytes))
            XCTAssertEqual(receipt.byteCount, Int64(bytes.count))
            try assertT077Protection(bytes, user: "t077-test-user", owner: "t077-test-owner", pageCount: 2)
            XCTAssertFalse(FileManager.default.fileExists(atPath: before.path))
            try await assertT077HostedBase(reader, session: session, sourceURL: sourceURL, input: input)
        }
    }

    func testT077HostedApplyRefusesReplacedDestinationDirectory() async throws {
        let observer = T077DestinationDirectoryReplacement()
        try await withT077HostedSource(t077AuthoredInfoControlPDF(), observer: observer) { reader, session, sourceURL, input in
            let files = FileManager.default
            let root = sourceURL.deletingLastPathComponent()
            let selected = root.appendingPathComponent("selected", isDirectory: true)
            let moved = root.appendingPathComponent("moved", isDirectory: true)
            let replacement = root.appendingPathComponent("replacement", isDirectory: true)
            let marker = "marker.txt"
            let selectedMarker = Data("selected fixture".utf8)
            let replacementMarker = Data("replacement fixture".utf8)
            for (directory, bytes) in [(selected, selectedMarker), (replacement, replacementMarker)] {
                try files.createDirectory(at: directory, withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700])
                try bytes.write(to: directory.appendingPathComponent(marker), options: .withoutOverwriting)
            }
            let workspaceBefore = try files.contentsOfDirectory(atPath: reader.workspaceURL.path).sorted()
            let revision = try XCTUnwrap(session.currentRevisionID)
            let request = t077HostedApplyRequest(session: session, revision: revision)
            let user = try EphemeralPDFCredential(password: "t077-test-user")
            let owner = try EphemeralPDFCredential(password: "t077-test-owner")
            let destination = selected.appendingPathComponent("protected.pdf")
            await observer.arm(operationID: request.operationID, selected: selected, moved: moved, replacement: replacement)

            do {
                _ = try await reader.applyProtectionAndSaveCopy(request, user: user, owner: owner,
                    destination: .init(id: UUID(), selectedOutputURL: destination))
                XCTFail("Apply must refuse publication when the selected destination directory changes identity")
            } catch is OperationError {
                // The checkpoint and filesystem assertions prove where the refusal occurred.
            }

            let didReplace = await observer.didReplace
            XCTAssertTrue(didReplace, "Both fixture moves must complete at the pre-publication checkpoint")
            let didPublish = await observer.didPublish
            XCTAssertFalse(didPublish, "Apply must stop before the atomic publication completes")
            for (directory, bytes) in [(moved, selectedMarker), (selected, replacementMarker)] {
                XCTAssertEqual(try files.contentsOfDirectory(atPath: directory.path), [marker])
                XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(marker)), bytes)
            }
            XCTAssertEqual(try files.contentsOfDirectory(atPath: reader.workspaceURL.path).sorted(), workspaceBefore)
            XCTAssertTrue(reader.client.foundationDrained)
            XCTAssertNil(reader.publicationRequiringInspection)
            XCTAssertEqual(try Data(contentsOf: sourceURL), input)
            let current = try await reader.snapshot(session: session.sessionID)
            XCTAssertEqual(current, session)
        }
    }

    func testT077HostedApplyRetainsPrivateStageUntilVerifiedRecovery() async throws {
        try await withT077HostedSource(t077AuthoredInfoControlPDF()) { reader, session, sourceURL, input in
            let revision = try XCTUnwrap(session.currentRevisionID)
            let binding = RevisionBinding(revisionID: revision, contentHash: T012Fixture.hash(input))
            let request = t077HostedApplyRequest(session: session, revision: revision)
            let user = try EphemeralPDFCredential(password: "t077-test-user")
            let owner = try EphemeralPDFCredential(password: "t077-test-owner")
            let parent = sourceURL.deletingLastPathComponent()
            let destination = parent.appendingPathComponent("unacknowledged.pdf")
            let refusedDestination = parent.appendingPathComponent("before-recovery.pdf")
            let submitted = try reader.client.qualificationSnapshot().submittedJobs
            let recoveryQueries = reader.client.recoveryQueryCountForQualification()
            let workspace = reader.workspaceURL
            var injectedStage: (url: URL, receipt: WorkerStageReceipt)?

            // The signed worker has returned from cleanup. Remove only the host's
            // evidence of that cleanup before production reply validation.
            reader.client.alterNextFoundationReplyForQualification { data in
                let reply = try WorkerTransportCodec.decode(FoundationStageReply.self, data)
                XCTAssertNil(reply.error)
                XCTAssertEqual(reply.operationID, request.operationID)
                XCTAssertEqual(reply.sessionID, session.sessionID)
                XCTAssertEqual(reply.revision, binding)
                XCTAssertEqual(reply.cleanup, .init(operationID: request.operationID, stageID: reply.stageID,
                    received: 2, closed: 2))
                let receipt = try XCTUnwrap(reply.stage, "Signed Apply must write and verify a stage")
                let names = try FileManager.default.contentsOfDirectory(atPath: workspace.path)
                    .filter { $0.hasPrefix("reader-stage-") }
                XCTAssertEqual(names.count, 1)
                let name = try XCTUnwrap(names.first)
                var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                _ = try XCTUnwrap(json.removeValue(forKey: "cleanup"))
                let altered = try JSONSerialization.data(withJSONObject: json)
                injectedStage = (workspace.appendingPathComponent(name), receipt)
                return altered
            }

            do {
                _ = try await reader.applyProtectionAndSaveCopy(request, user: user, owner: owner,
                    destination: .init(id: UUID(), selectedOutputURL: destination))
                XCTFail("Apply without a cleanup acknowledgement must refuse publication")
            } catch let failure as OperationError {
                XCTAssertTrue(failure.code == .verificationFailed || failure.code == .recoveryRequired)
            }
            let stage = try XCTUnwrap(injectedStage, "The cleanup field must be removed from the signed Apply reply")
            XCTAssertFalse(reader.client.foundationDrained)
            XCTAssertEqual(try reader.client.qualificationSnapshot().submittedJobs, submitted + 1)

            let fresh = t077HostedApplyRequest(session: session, revision: revision)
            do {
                _ = try await reader.applyProtectionAndSaveCopy(fresh, user: user, owner: owner,
                    destination: .init(id: UUID(), selectedOutputURL: refusedDestination))
                XCTFail("Fresh Apply must be refused before explicit recovery")
            } catch let failure as OperationError {
                XCTAssertEqual(failure.code, .recoveryRequired)
            }
            XCTAssertFalse(reader.client.foundationDrained)
            XCTAssertEqual(try reader.client.qualificationSnapshot().submittedJobs, submitted + 1)
            XCTAssertEqual(reader.client.recoveryQueryCountForQualification(), recoveryQueries)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: refusedDestination.path))
            XCTAssertNil(reader.publicationRequiringInspection)
            XCTAssertEqual(try Data(contentsOf: sourceURL), input)
            let current = try await reader.snapshot(session: session.sessionID)
            XCTAssertEqual(current, session)
            if FileManager.default.fileExists(atPath: stage.url.path) {
                let bytes = try Data(contentsOf: stage.url)
                XCTAssertEqual(Int64(bytes.count), stage.receipt.byteCount)
                XCTAssertEqual(T012Fixture.hash(bytes), stage.receipt.contentHash)
            } else {
                XCTFail("Apply must retain the operation's private stage while receiver drain is unconfirmed")
            }

            try await reader.recover(operationID: UUID())
            XCTAssertEqual(reader.client.recoveryQueryCountForQualification(), recoveryQueries + 1)
            XCTAssertTrue(reader.client.foundationDrained)
            XCTAssertFalse(FileManager.default.fileExists(atPath: stage.url.path),
                "Verified recovery must retire the operation's private stage")
            let presentation = try await reader.presentationSnapshot(session: session.sessionID, revision: revision)
            XCTAssertEqual(presentation.contentHash, binding.contentHash)
            XCTAssertEqual(presentation.readOnlyData, input)
            XCTAssertEqual(try reader.client.qualificationSnapshot().submittedJobs, submitted + 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: refusedDestination.path))
        }
    }

    private func t077HostedApplyRequest(session: DocumentSession, revision: RevisionID) -> OperationRequest {
        let restrictions = ProtectionUsageRestrictions(canCopy: true, canEdit: false, canAnnotate: false,
            canFill: false, canSign: false, canPrint: false)
        return OperationRequest(operationID: UUID(), sessionID: session.sessionID, expectedRevisionID: revision,
            command: .protect(.init(revisionID: revision, command: .apply(restrictions))), idempotencyKey: UUID())
    }

    private func assertT077HostedBase(_ reader: ReaderDocumentService, session: DocumentSession,
                                      sourceURL: URL, input: Data) async throws {
        let current = try await reader.snapshot(session: session.sessionID)
        XCTAssertEqual(current, session)
        let revision = try XCTUnwrap(current.currentRevisionID)
        let presentation = try await reader.presentationSnapshot(session: session.sessionID, revision: revision)
        XCTAssertEqual(presentation.contentHash, T012Fixture.hash(input))
        XCTAssertEqual(presentation.readOnlyData, input)
        XCTAssertEqual(try Data(contentsOf: sourceURL), input)
        XCTAssertNil(reader.publicationRequiringInspection)
        XCTAssertTrue(reader.client.foundationDrained)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: reader.workspaceURL.path)
            .contains { $0.hasPrefix("reader-stage-") })
    }

    private func withT077HostedSource(_ input: Data, observer: any FileAccessIOObserver = FileAccessNoopIOObserver(),
        operation: @MainActor (ReaderDocumentService, DocumentSession, URL, Data) async throws -> Void) async throws {
        let root = try physicalTestTemporaryDirectory()
            .appendingPathComponent("T077-hosted-apply-" + UUID().uuidString, isDirectory: true)
        let workspace = root.appendingPathComponent("private", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let reader: ReaderDocumentService
        do {
            reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace), workspaceURL: workspace,
                client: DocumentWorkerClient(), ioObserver: observer)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
        let source = root.appendingPathComponent("source.pdf")
        do {
            try input.write(to: source, options: .withoutOverwriting)
            let session: DocumentSession
            do {
                session = try await reader.open(.init(id: UUID(), selectedURL: source, role: .sourceRead))
            } catch let failure as OperationError {
                XCTFail("Hosted fixture refused at Reader Open with \(failure.code)")
                throw failure
            }
            try await assertT077HostedBase(reader, session: session, sourceURL: source, input: input)
            try await operation(reader, session, source, input)
        } catch {
            if (try? await reader.finish()) != nil { try? FileManager.default.removeItem(at: root) }
            throw error
        }
        try await reader.finish()
        try FileManager.default.removeItem(at: root)
    }

    func testT077SignedProtectionApplyRefusesNoInfoFixture() async throws {
        try await assertSignedProtectionApply(input: E1SyntheticPDF.make(), pageCount: 1,
            expectedRefusal: .fidelityRequiresReview)
    }

    func testT077SignedProtectionApplyRetainsAuthoredInfo() async throws {
        try await assertSignedProtectionApply(input: t077AuthoredInfoControlPDF(), pageCount: 2)
    }

    func testT077SignedProtectionApplyRefusesUnverifiedFieldRelationships() async throws {
        try await assertSignedProtectionApply(input: t077SeparateTerminalControlPDF(), pageCount: 2,
            expectedRefusal: .unsupportedContent)
    }

    private func assertSignedProtectionApply(input: Data, pageCount: Int,
                                             expectedRefusal: OperationErrorCode? = nil) async throws {
        let fixture = try T012Fixture(input: input)
        defer { fixture.remove() }
        let wire = T012Wire()
        defer { wire.close() }
        let manifest = PageManifest(pageIDs: (0..<pageCount).map { _ in PageID(rawValue: UUID()) })
        let binding = fixture.request.sources[0]
        func request(_ command: DocumentCommand, phase: FoundationStagePhase) -> FoundationStageRequest {
            let operation = OperationRequest(operationID: UUID(), sessionID: binding.sessionID,
                expectedRevisionID: binding.revision.revisionID, command: command, idempotencyKey: UUID())
            let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: operation.sessionID,
                revision: binding.revision, identity: binding.identity, byteCount: binding.byteCount)
            return FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation,
                sources: [source], stage: fixture.request.stage), manifest: manifest, phase: phase)
        }

        let encoder = JSONEncoder()
        let control = request(.foundationRoundTrip(regenerating: OrderedPageRange(pageIDs: manifest.pageIDs)), phase: .inspect)
        let controlBytes = try await wire.executeFoundationStage(encoder.encode(control), credential: nil,
            sources: [fixture.source], stages: [])
        let controlReply = try FoundationStageReply.decode(controlBytes, for: control)
        let inspection = try XCTUnwrap(controlReply.inspection, "Signed inspect control must observe the source")
        let pid = wire.processID
        guard controlReply.error == nil, controlReply.stage == nil, inspection.pageCount == pageCount,
              !inspection.permissions.encrypted, inspection.signatureCount == 0, pid > 0, pid != getpid() else {
            XCTFail("Signed inspect control must succeed on the plain synthetic source before attempting apply")
            return
        }
        XCTAssertTrue(try fixture.stageBytes().isEmpty)

        let restrictions = ProtectionUsageRestrictions(canCopy: true, canEdit: false, canAnnotate: false,
            canFill: false, canSign: false, canPrint: false)
        let apply = request(.protect(.init(revisionID: binding.revision.revisionID, command: .apply(restrictions))),
            phase: .protection)
        let payload = try encoder.encode(apply)
        guard try WorkerTransportCodec.decode(FoundationStageRequest.self, payload) == apply else {
            XCTFail("Apply must round-trip through the closed model decoder before dispatch")
            return
        }

        let user = "t077-test-user"
        let owner = "t077-test-owner"
        let raw = try await wire.executeFoundationStage(payload, credential: t077ApplyCredential(user: user, owner: owner),
            sources: [fixture.source], stages: [fixture.stage])
        XCTAssertEqual(wire.processID, pid)
        try fixture.assertUnpublished()
        guard !raw.isEmpty else {
            XCTAssertTrue(try fixture.stageBytes().isEmpty)
            XCTFail("T077 apply returned an empty unadmitted reply after the signed inspect control. Expected a bound stage and cleanup receipt.")
            return
        }
        let reply = try FoundationStageReply.decode(raw, for: apply)
        if let expectedRefusal {
            XCTAssertEqual(reply.error?.code, expectedRefusal)
            XCTAssertNil(reply.inspection)
            XCTAssertNil(reply.stage)
            XCTAssertEqual(reply.cleanup?.received, 2)
            XCTAssertEqual(reply.cleanup?.closed, 2)
            XCTAssertTrue(try fixture.stageBytes().isEmpty)
            return
        }
        if let error = reply.error {
            XCTAssertTrue(try fixture.stageBytes().isEmpty)
            XCTFail("T077 apply was refused with \(error.code). Expected a bound stage and cleanup receipt.")
            return
        }
        let receipt = try XCTUnwrap(reply.stage, "T077 apply must return a stage receipt")
        // Reply validation checks the correlation and receiver cleanup for both handles.
        let bytes = try fixture.stageBytes()
        XCTAssertFalse(bytes.isEmpty)
        XCTAssertEqual(receipt.byteCount, Int64(bytes.count))
        XCTAssertEqual(receipt.contentHash, T012Fixture.hash(bytes))
        try assertT077Protection(bytes, user: user, owner: owner, pageCount: pageCount)
        if pageCount == 2 {
            let expected = try XCTUnwrap(PDFDocument(data: input)?.documentAttributes)
            let output = try XCTUnwrap(PDFDocument(data: bytes))
            XCTAssertTrue(output.unlock(withPassword: owner))
            let actual = try XCTUnwrap(output.documentAttributes)
            for key in [PDFDocumentAttribute.titleAttribute, .authorAttribute] {
                XCTAssertEqual(try XCTUnwrap(actual[key] as? String), try XCTUnwrap(expected[key] as? String))
            }
            for (label, data) in [("source", input), ("stage", bytes)] {
                let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "com.adobe.pdf")
                attachment.name = "T077-signed-authored-info-\(label)-\(T012Fixture.hash(data))"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
        }
    }

    func testT077SignedProtectionApplyRefusesInvalidCredentialsWithoutStage() async throws {
        let valid = try t077ApplyCredential(user: "u", owner: "o")
        let variants: [(String, Data?, OperationErrorCode)] = [
            ("missing", nil, .passwordRequired),
            ("legacy password", Data("legacy".utf8), .unsupportedContent),
            ("version", Data([0, 0x41, 2, 1, 1, 0x75, 0x6F]), .unsupportedContent),
            ("empty slot", Data([0, 0x41, 1, 0, 2, 0x75, 0x6F]), .unsupportedContent),
            ("oversized slot", Data([0, 0x41, 1, 33, 1]) + Data(repeating: 0x75, count: 33) + Data([0x6F]), .unsupportedContent),
            ("truncated", Data(valid.dropLast()), .unsupportedContent),
            ("trailing byte", valid + Data([0x64]), .unsupportedContent),
            ("malformed UTF-8", Data([0, 0x41, 1, 1, 1, 0xFF, 0x6F]), .unsupportedContent),
            ("embedded NUL", Data([0, 0x41, 1, 1, 1, 0, 0x6F]), .unsupportedContent),
            ("identical slots", Data([0, 0x41, 1, 1, 1, 0x75, 0x75]), .unsupportedContent)
        ]
        for (name, credential, code) in variants {
            try await assertT077ApplyRefusal(credential: credential, expected: code, name: name)
        }
    }

    func testT077SignedProtectionApplyRefusesUnsupportedRightsAndSourceDigest() async throws {
        let credential = try t077ApplyCredential(user: "t077-test-user", owner: "t077-test-owner")
        try await assertT077ApplyRefusal(credential: credential, canSign: true, expected: .unsupportedContent,
            name: "independent signing grant")
        try await assertT077ApplyRefusal(credential: credential, wrongDigest: true, expected: .sourceChanged,
            name: "descriptor bytes differ from the bound digest")
    }

    func testT077SignedProtectionApplyRefusesAlreadyEncryptedInput() async throws {
        let plain = try XCTUnwrap(PDFDocument(data: E1SyntheticPDF.make()))
        let encrypted = try XCTUnwrap(plain.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption.rawValue: "t077-existing-user",
            PDFDocumentWriteOption.ownerPasswordOption.rawValue: "t077-existing-owner"
        ]))
        let fresh = try XCTUnwrap(PDFDocument(data: encrypted))
        XCTAssertTrue(fresh.isEncrypted)
        let credential = try t077ApplyCredential(user: "t077-test-user", owner: "t077-test-owner")
        try await assertT077ApplyRefusal(credential: credential, input: encrypted, expected: .unsupportedContent,
            name: "already encrypted")
    }

    private func assertT077ApplyRefusal(credential: Data?, canSign: Bool = false, wrongDigest: Bool = false,
                                        input: Data = E1SyntheticPDF.make(),
                                        expected: OperationErrorCode, name: String) async throws {
        let fixture = try T012Fixture(input: input)
        defer { fixture.remove() }
        let wire = T012Wire()
        defer { wire.close() }
        let binding = fixture.request.sources[0]
        let restrictions = ProtectionUsageRestrictions(canCopy: true, canEdit: false, canAnnotate: false,
            canFill: false, canSign: canSign, canPrint: false)
        let operation = OperationRequest(operationID: UUID(), sessionID: binding.sessionID,
            expectedRevisionID: binding.revision.revisionID,
            command: .protect(.init(revisionID: binding.revision.revisionID, command: .apply(restrictions))),
            idempotencyKey: UUID())
        let hash = wrongDigest ? String(repeating: "0", count: 64) : binding.revision.contentHash
        let source = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: operation.sessionID,
            revision: .init(revisionID: binding.revision.revisionID, contentHash: hash),
            identity: .init(resourceIdentifier: binding.identity.resourceIdentifier, contentHash: hash), byteCount: binding.byteCount)
        let request = FoundationStageRequest(transport: .init(schemaVersion: 1, operation: operation, sources: [source],
            stage: fixture.request.stage), manifest: .init(pageIDs: [.init(rawValue: UUID())]), phase: .protection)
        let payload = try JSONEncoder().encode(request)
        XCTAssertEqual(try WorkerTransportCodec.decode(FoundationStageRequest.self, payload), request, name)
        let response = try await wire.executeFoundationStage(payload, credential: credential,
            sources: [fixture.source], stages: [fixture.stage])
        XCTAssertGreaterThan(wire.processID, 0, name)
        XCTAssertNotEqual(wire.processID, getpid(), name)
        XCTAssertTrue(try fixture.stageBytes().isEmpty, name)
        try fixture.assertUnpublished()
        let reply = try FoundationStageReply.decode(response, for: request)
        XCTAssertEqual(reply.error?.code, expected, name)
        XCTAssertNil(reply.inspection, name)
        XCTAssertNil(reply.stage, name)
        XCTAssertEqual(reply.cleanup?.received, 2, name)
        XCTAssertEqual(reply.cleanup?.closed, 2, name)
    }

    private func t077ApplyCredential(user: String, owner: String) throws -> Data {
        let userBytes = Data(user.utf8)
        let ownerBytes = Data(owner.utf8)
        guard (1...32).contains(userBytes.count), (1...32).contains(ownerBytes.count),
              !userBytes.contains(0), !ownerBytes.contains(0), userBytes != ownerBytes else {
            throw OperationError(code: .unsupportedContent)
        }
        // Apply discriminator, version 1, two one-byte lengths, then user and owner UTF-8 in order.
        return Data([0x00, 0x41, 0x01, UInt8(userBytes.count), UInt8(ownerBytes.count)]) + userBytes + ownerBytes
    }

    private func assertT077Protection(_ bytes: Data, user: String, owner: String, pageCount: Int) throws {
        let locked = try XCTUnwrap(PDFDocument(data: bytes))
        XCTAssertTrue(locked.isEncrypted)
        XCTAssertTrue(locked.isLocked)
        XCTAssertFalse(locked.unlock(withPassword: "t077-test-wrong"))
        XCTAssertTrue(locked.isLocked)

        for (password, role) in [(user, PDFDocumentPermissions.user), (owner, .owner)] {
            let document = try XCTUnwrap(PDFDocument(data: bytes))
            XCTAssertTrue(document.unlock(withPassword: password))
            XCTAssertFalse(document.isLocked)
            XCTAssertEqual(document.permissionsStatus, role)
            XCTAssertEqual(document.pageCount, pageCount)
        }

        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let independent = try XCTUnwrap(CGPDFDocument(provider))
        XCTAssertTrue(independent.isEncrypted)
        XCTAssertFalse(independent.isUnlocked)
        XCTAssertTrue(user.withCString { independent.unlockWithPassword($0) })
        XCTAssertTrue(independent.isUnlocked)
        XCTAssertEqual(independent.numberOfPages, pageCount)
        // Core Graphics access flags for both print qualities, document changes, content
        // copying, commenting and form entry. This profile grants only content copying
        // among those flags. PDF has no independent signing flag in this SDK API.
        XCTAssertEqual(independent.accessPermissions.rawValue & 0xD7, 0x10)
    }

    func testE1AndDescriptorJobsShareOneNativeLaneAndRefuseSecondJob() async throws {
        let f = try T012Fixture(); defer { f.remove() }
        let e1 = E1QualificationClient(), wire = T012Wire()
        defer { e1.close(); wire.close() }
        let e1ID = UUID().uuidString
        try await e1.prepare(e1ID)
        let armed = try await e1.armCheckpoint(e1ID); XCTAssertTrue(armed)
        let native = Task { try await e1.run(E1SyntheticPDF.make(), id: e1ID) }
        do {
            try await e1.waitForCheckpoint(e1ID)
            let pid = try await e1.pid()
            let reply = try await wire.qualify(f)
            try requireRefusal(reply, .resourceLimit, handles: 2)
            XCTAssertEqual(reply.observation?.processID, pid)
            XCTAssertEqual(reply.observation?.activeNativeJobs, 1)
            XCTAssertEqual(reply.observation?.pendingJobs, 1)
            wire.close() // A refused/unused connection must not kill the E1 owner.
            let stillHeld = try await e1.checkpointReached(e1ID); XCTAssertTrue(stillHeld)
            let cancelled = try await e1.cancel(e1ID); XCTAssertTrue(cancelled)
            do { _ = try await native.value; XCTFail("Cancelled E1 returned output") }
            catch { XCTAssertEqual(error as? E1Error, .cancelled) }
            XCTAssertEqual(try f.stageBytes(), Data())
            try f.assertUnpublished()
        } catch {
            _ = try? await e1.cancel(e1ID)
            _ = await native.result
            throw error
        }
    }

    func testCooperativeCancellationAfterRealNativeRenderCleansUpAndNextJobRuns() async throws {
        let f = try T012Fixture(), next = try T012Fixture(); defer { f.remove(); next.remove() }
        let wire = T012Wire(); defer { wire.close() }
        async let work = wire.qualify(f, checkpoint: .afterNativeRender)
        let entered = try await wire.wait(f.id, phase: .nativeRendered)
        XCTAssertTrue(entered.nativeCheckpointReached)
        XCTAssertEqual(entered.nativeEntryCount, 1)
        _ = try await wire.control(f.id, .cancel)
        let reply = try await work
        XCTAssertEqual(reply.error?.code, .cancelled)
        XCTAssertEqual(reply.observation?.nativeLifecycleBalanced, true)
        XCTAssertEqual(reply.observation?.closedHandleCount, 2)
        XCTAssertNil(reply.observation?.stage)
        XCTAssertEqual(try f.stageBytes(), Data())
        let fresh = try await wire.qualify(next)
        _ = try requireSuccess(fresh, next)
        XCTAssertEqual(try next.stageBytes(), next.canary)
        try f.assertUnpublished(); try next.assertUnpublished()
    }

    func testIndependentWatchdogKillsUncooperativeWorkerAndRestartsFreshPID() async throws {
        let f = try T012Fixture(), next = try T012Fixture(); defer { f.remove(); next.remove() }
        let wire = T012Wire(); defer { wire.close() }
        async let work = wire.qualify(f, checkpoint: .uncooperativeAfterNativeRender)
        let entered = try await wire.wait(f.id, phase: .nativeRendered)
        XCTAssertTrue(entered.nativeCheckpointReached)
        XCTAssertNotEqual(entered.processID, getpid())
        XCTAssertEqual(entered.processID, wire.processID)
        // No test-side kill. The independent worker watchdog must bound this RPC.
        do { _ = try await work; XCTFail("Uncooperative native job survived its watchdog") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .workerCrashed) }
        try await requireExited(entered.processID)
        XCTAssertEqual(try f.stageBytes(), Data())
        let replacement = T012Wire(); defer { replacement.close() }
        let reply = try await replacement.qualify(next)
        let recovered = try requireSuccess(reply, next)
        XCTAssertNotEqual(recovered.processID, entered.processID)
        XCTAssertEqual(recovered.processID, replacement.processID)
        XCTAssertEqual(try next.stageBytes(), next.canary)
        try f.assertUnpublished(); try next.assertUnpublished()
    }

    func testClientKeepsOwnedDuplicatesAfterCallerClosesOriginalsUntilReply() async throws {
        let f = try T012Fixture(); defer { f.remove() }
        let client = DocumentWorkerClient(); defer { client.close() }
        async let work = client.qualify(f.probe(.afterSourceRead), sources: [f.source], stages: [f.stage])
        _ = try await wait(client, f.id, .sourceRead)
        let pending = try client.qualificationSnapshot()
        XCTAssertEqual(pending.ownedHandleCount, 2)
        XCTAssertEqual(pending.duplicatedHandleCount, 2)
        XCTAssertEqual(pending.closedHandleCount, 0)
        try f.close(f.source); try f.close(f.stage)
        _ = try await client.control(f.id, action: .release)
        let reply = try await work
        _ = try requireSuccess(reply, f)
        XCTAssertEqual(try f.stageBytes(), f.canary)
        try assertClientClean(client, jobs: 1, duplicates: 2)
        try f.assertUnpublished()
    }

    func testClientInvalidationResumesOnceClosesDuplicatesAndNeverRetries() async throws {
        let f = try T012Fixture(); defer { f.remove() }
        let client = DocumentWorkerClient(); defer { client.close() }
        async let work = client.qualify(f.probe(.afterNativeRender), sources: [f.source], stages: [f.stage])
        let entered = try await wait(client, f.id, .nativeRendered)
        XCTAssertTrue(entered.nativeCheckpointReached)
        client.close() // Owner invalidation; never kill the app or a guessed PID.
        do { _ = try await work; XCTFail("Invalidated operation returned a stage") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .workerCrashed) }
        try assertClientClean(client, jobs: 1, duplicates: 2)
        XCTAssertNotEqual(fcntl(f.source.fileDescriptor, F_GETFD), -1)
        XCTAssertEqual(try f.stageBytes(), Data())
        try f.assertUnpublished()
    }

    func testClientTimeoutBoundsWaitClosesDuplicatesAndNeverAutoRetries() async throws {
        let f = try T012Fixture(); defer { f.remove() }
        let client = DocumentWorkerClient(timeout: .seconds(2)); defer { client.close() }
        let clock = ContinuousClock(), start = ContinuousClock.now
        async let work = client.qualify(f.probe(.afterNativeRender), sources: [f.source], stages: [f.stage])
        let entered = try await wait(client, f.id, .nativeRendered)
        XCTAssertTrue(entered.nativeCheckpointReached)
        do { _ = try await work; XCTFail("Deadline returned successful work") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .workerCrashed) }
        XCTAssertLessThan(clock.now - start, .seconds(8))
        try assertClientClean(client, jobs: 1, duplicates: 2)
        XCTAssertEqual(try f.stageBytes(), Data())
        try f.assertUnpublished()
    }

    func testClientCancellationAndRealLateReplyResumeAndCloseExactlyOnce() async throws {
        let f = try T012Fixture(); defer { f.remove() }
        let client = DocumentWorkerClient(); defer { client.close() }
        let work = Task { try await client.qualify(f.probe(.beforeReply), sources: [f.source], stages: [f.stage]) }
        defer { work.cancel() }
        let held = try await wait(client, f.id, .replyHeld)
        XCTAssertEqual(held.closedHandleCount, 2)
        XCTAssertEqual(held.stage?.contentHash, T012Fixture.hash(f.canary))
        work.cancel()
        do { _ = try await work.value; XCTFail("Cancelled task returned a stage") }
        catch { XCTAssertEqual((error as? OperationError)?.code, .cancelled) }
        let awaitingReply = try client.qualificationSnapshot()
        XCTAssertEqual(awaitingReply.ownedHandleCount, 2)
        XCTAssertEqual(awaitingReply.closedHandleCount, 0)
        // Release an actual delayed receiver reply after the caller already ended.
        // Do not inject a constant fake proxy response into the client gate.
        _ = try await client.control(f.id, action: .release)
        var observedLateReply = false
        for _ in 0..<60 {
            if try client.qualificationSnapshot().ignoredLateReplies == 1 { observedLateReply = true; break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(observedLateReply)
        try assertClientClean(client, jobs: 1, duplicates: 2)
        XCTAssertNotEqual(fcntl(f.source.fileDescriptor, F_GETFD), -1)
        try f.assertUnpublished() // Any canary remains a private stage only.
    }

    private func requireSuccess(_ reply: DescriptorQualificationReply, _ f: T012Fixture) throws -> DescriptorQualificationObservation {
        XCTAssertEqual(reply.schemaVersion, 1)
        XCTAssertEqual(reply.operationID, f.id)
        XCTAssertNil(reply.error)
        let observation = try XCTUnwrap(reply.observation)
        XCTAssertGreaterThan(observation.processID, 0)
        XCTAssertNotEqual(observation.processID, getpid())
        XCTAssertEqual(observation.phase, .finished)
        XCTAssertEqual(observation.receivedHandleCount, observation.closedHandleCount)
        return observation
    }
    private func requireExited(_ pid: Int32) async throws {
        guard pid > 0, pid != getpid() else { throw OperationError(code: .verificationFailed) }
        for _ in 0..<60 {
            // Signal zero observes existence only; it never terminates a process.
            if Darwin.kill(pid, 0) == -1 && errno == ESRCH { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Authenticated helper PID is still alive after the watchdog deadline")
        throw OperationError(code: .workerCrashed)
    }
    private func requireRefusal(_ reply: DescriptorQualificationReply, _ code: OperationErrorCode, handles: Int) throws {
        XCTAssertEqual(reply.error?.code, code)
        let observation = try XCTUnwrap(reply.observation)
        XCTAssertEqual(observation.nativeEntryCount, 0)
        XCTAssertNil(observation.stage)
        XCTAssertEqual(observation.receivedHandleCount, handles)
        XCTAssertEqual(observation.closedHandleCount, handles)
    }
    private func assertClientClean(_ client: DocumentWorkerClient, jobs: Int, duplicates: Int) throws {
        let state = try client.qualificationSnapshot()
        XCTAssertEqual(state.submittedJobs, jobs)
        XCTAssertEqual(state.terminalResumptions, jobs)
        XCTAssertEqual(state.ownedHandleCount, 0)
        XCTAssertEqual(state.duplicatedHandleCount, duplicates)
        XCTAssertEqual(state.closedHandleCount, duplicates)
        XCTAssertEqual(state.closeFailureCount, 0)
    }
    private func wait(_ client: DocumentWorkerClient, _ id: UUID, _ phase: DescriptorQualificationPhase)
        async throws -> DescriptorQualificationObservation {
        for _ in 0..<60 {
            let reply = try await client.control(id, action: .observe)
            if let error = reply.error { throw error }
            if let o = reply.observation, o.phase == phase { return o }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw OperationError(code: .workerCrashed)
    }
}

private actor T077PublicationCancellation: FileAccessIOObserver {
    private var target: (FileAccessIOCheckpoint, UUID)?
    private weak var reader: ReaderDocumentService?
    private(set) var didCancel = false

    func arm(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID, reader: ReaderDocumentService) {
        target = (checkpoint, operationID)
        self.reader = reader
        didCancel = false
    }

    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        guard let (expected, id) = target, expected == checkpoint, id == operationID, let reader else { return }
        target = nil
        didCancel = true
        await reader.cancel(id)
    }
}

private actor T077DestinationDirectoryReplacement: FileAccessIOObserver {
    private var fixture: (operationID: UUID, selected: URL, moved: URL, replacement: URL)?
    private(set) var didReplace = false
    private(set) var didPublish = false

    func arm(operationID: UUID, selected: URL, moved: URL, replacement: URL) {
        fixture = (operationID, selected, moved, replacement)
    }

    func reached(_ checkpoint: FileAccessIOCheckpoint, operationID: UUID) async throws {
        guard let fixture, fixture.operationID == operationID else { return }
        switch checkpoint {
        case .beforeAtomicPublish where !didReplace:
            try FileManager.default.moveItem(at: fixture.selected, to: fixture.moved)
            try FileManager.default.moveItem(at: fixture.replacement, to: fixture.selected)
            didReplace = true
        case .afterAtomicPublishBeforeReceipt:
            didPublish = true
        default:
            break
        }
    }
}

/// Real service transport only. E1's existing mutex reply gate bounds callback
/// waits. No production-client or receiver result is mocked by this helper.
@MainActor private final class T012Wire {
    private let connection: NSXPCConnection
    var processID: Int32 { connection.processIdentifier }
    init() {
        connection = NSXPCConnection(serviceName: "com.lad75020.LDUPdfDocumentWorker")
        connection.remoteObjectInterface = DocumentWorkerXPCInterfaces.make()
        connection.setCodeSigningRequirement("anchor apple generic and certificate leaf[subject.OU] = \"RJYVGK9S3F\" and identifier \"com.lad75020.LDUPdfDocumentWorker\"")
        connection.activate()
    }
    func close() { connection.invalidate() }
    private func rpc(timeout: TimeInterval = 18, _ call: (any DocumentWorkerXPC, E1ReplyGate<Data>) -> Void) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let gate = E1ReplyGate<Data>(continuation)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                gate.finish(.failure(OperationError(code: .workerCrashed)))
            }
            let onError: @Sendable (any Error) -> Void = { _ in gate.finish(.failure(OperationError(code: .workerCrashed))) }
            guard let proxy = connection.remoteObjectProxyWithErrorHandler(onError) as? any DocumentWorkerXPC else {
                gate.finish(.failure(OperationError(code: .workerCrashed))); return
            }
            call(proxy, gate)
        }
    }
    func execute(_ data: Data, sources: [FileHandle], stages: [FileHandle]) async throws -> Data {
        try await rpc { proxy, gate in
            proxy.executeDocument(data, sourceHandles: sources, stageHandles: stages) { gate.finish(.success($0)) }
        }
    }
    func executeFoundationStage(_ data: Data, credential: Data?, sources: [FileHandle], stages: [FileHandle]) async throws -> Data {
        try await rpc { proxy, gate in
            proxy.executeFoundationStage(data, credential: credential, sourceHandles: sources, stageHandles: stages) {
                gate.finish(.success($0))
            }
        }
    }
    func qualify(_ f: T012Fixture, checkpoint: DescriptorQualificationCheckpoint = .none,
                 sources: [FileHandle]? = nil, stages: [FileHandle]? = nil) async throws -> DescriptorQualificationReply {
        try await qualifyBytes(f.encoded(checkpoint), sources: sources ?? [f.source], stages: stages ?? [f.stage])
    }
    func qualifyBytes(_ bytes: Data, sources: [FileHandle], stages: [FileHandle], timeout: TimeInterval = 18) async throws -> DescriptorQualificationReply {
        let data = try await rpc(timeout: timeout) { proxy, gate in
            proxy.qualifyDescriptors(bytes, sourceHandles: sources, stageHandles: stages) { gate.finish(.success($0)) }
        }
        return try JSONDecoder().decode(DescriptorQualificationReply.self, from: data)
    }
    func control(_ id: UUID, _ action: DescriptorQualificationAction, timeout: TimeInterval = 18) async throws -> DescriptorQualificationReply {
        let data = try await rpc(timeout: timeout) { proxy, gate in
            proxy.controlDescriptorQualification(id.uuidString, action: action.rawValue) { gate.finish(.success($0)) }
        }
        return try JSONDecoder().decode(DescriptorQualificationReply.self, from: data)
    }
    func wait(_ id: UUID, phase: DescriptorQualificationPhase) async throws -> DescriptorQualificationObservation {
        for _ in 0..<60 {
            let reply = try await control(id, .observe)
            if let error = reply.error { throw error }
            if let observation = reply.observation, observation.phase == phase {
                guard observation.processID == processID, observation.processID > 0,
                      observation.processID != getpid() else { throw OperationError(code: .verificationFailed) }
                return observation
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw OperationError(code: .workerCrashed)
    }
}

/// Owns only its self-created private directory and descriptors. No grant store
/// or workflow retirement is involved; those owners remain T010/T014.
@MainActor private final class T012Fixture {
    let root: URL
    let sourceURL: URL
    let stageURL: URL
    let finalURL: URL
    let bytes: Data
    let source: FileHandle
    let stage: FileHandle
    let identity: SourceIdentity
    let request: WorkerTransportRequest
    var id: UUID { request.operation.operationID }
    var canary: Data { Data("LDUPdf T012 descriptor transport only\n".utf8) + Data(SHA256.hash(data: bytes)) }
    private var owned: [FileHandle]

    init(input: Data = E1SyntheticPDF.make()) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LDUPdf-T012-" + UUID().uuidString, isDirectory: true)
        self.root = root
        sourceURL = root.appendingPathComponent("source.pdf")
        stageURL = root.appendingPathComponent("stage.bin")
        finalURL = root.appendingPathComponent("never-published.pdf")
        bytes = input
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try bytes.write(to: sourceURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sourceURL.path)
            let read = try Self.handle(sourceURL, O_RDONLY)
            do {
                let write = try Self.handle(stageURL, O_WRONLY | O_CREAT | O_EXCL)
                do {
                    identity = SourceIdentity(resourceIdentifier: try Self.identity(read), contentHash: Self.hash(bytes))
                    request = T012Values.request(identity: identity, byteCount: Int64(bytes.count), stageIdentity: try Self.identity(write))
                    source = read; stage = write; owned = [read, write]
                } catch { try? write.close(); throw error }
            } catch { try? read.close(); throw error }
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    func probe(_ checkpoint: DescriptorQualificationCheckpoint = .none) -> DescriptorQualificationRequest {
        DescriptorQualificationRequest(transport: request, checkpoint: checkpoint)
    }
    func encoded(_ checkpoint: DescriptorQualificationCheckpoint = .none) throws -> Data { try JSONEncoder().encode(probe(checkpoint)) }
    func stageBytes() throws -> Data { try Data(contentsOf: stageURL) }
    func assertUnpublished(file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath: finalURL.path), file: file, line: line)
        XCTAssertEqual(try Data(contentsOf: sourceURL), bytes, file: file, line: line)
    }
    func open(_ url: URL, _ flags: Int32) throws -> FileHandle {
        let handle = try Self.handle(url, flags); owned.append(handle); return handle
    }
    func close(_ handle: FileHandle) throws {
        guard let index = owned.firstIndex(where: { $0 === handle }) else { throw CocoaError(.fileNoSuchFile) }
        owned.remove(at: index)
        try handle.close()
    }
    func pipeReadEnd() throws -> FileHandle { try makePipe().0 }
    func pipeWriteEnd() throws -> FileHandle { try makePipe().1 }
    private func makePipe() throws -> (FileHandle, FileHandle) {
        var fds: [Int32] = [0, 0]
        guard Darwin.pipe(&fds) == 0 else { throw Self.posix() }
        let read = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true)
        let write = FileHandle(fileDescriptor: fds[1], closeOnDealloc: true)
        owned.append(contentsOf: [read, write]); return (read, write)
    }
    func remove() {
        let handles = owned; owned.removeAll()
        for handle in handles { try? handle.close() }
        try? FileManager.default.removeItem(at: root)
    }
    private static func handle(_ url: URL, _ flags: Int32) throws -> FileHandle {
        let fd = url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return Darwin.open(path, flags | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        }
        guard fd >= 0 else { throw posix() }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }
    private static func identity(_ handle: FileHandle) throws -> Data {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw posix() }
        // Exact fixed-width identity layout used by canonical T010, no path.
        return Data([UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino)].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    private static func posix() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
}
#endif

#if DEBUG
// Retained cleanup regressions. Seven shared transport contract methods and
// the new SingleWorkerLifecycleTests file remain byte-identical.
extension DocumentWorkerClientTests {
    func testHardLinkDuringActualRollbackHoldNeverTruncatesUnsafeAlias() async throws {
        let f = try T012Fixture(), next = try T012Fixture()
        defer { f.remove(); next.remove() }
        let wire = T012Wire(); defer { wire.close() }
        let work = Task { try await wire.qualify(f, checkpoint: .beforeStageRollback) }
        defer { work.cancel() }
        var pid: Int32?
        do {
            let held = try await cleanupPhase(wire, f.id, .stageRollbackHeld, error: .verificationFailed)
            pid = held.processID
            assertCleanupWork(held, f)
            XCTAssertEqual(held.rollbackAttemptCount, 0)
            XCTAssertEqual(held.closedHandleCount, 0)
            XCTAssertEqual(try f.stageBytes(), f.canary)
            let alias = f.root.appendingPathComponent("owned-stage-alias.bin")
            try FileManager.default.linkItem(at: f.stageURL, to: alias)
            _ = try? await wire.control(f.id, .release, timeout: 1)
            switch await work.result {
            case .success(let reply):
                XCTAssertEqual(reply.error?.code, .verificationFailed)
                XCTAssertNil(reply.observation?.stage)
                XCTAssertEqual(reply.observation?.closedHandleCount, 2)
                XCTAssertEqual(reply.observation?.closePassCount, 1)
                XCTAssertEqual(reply.observation?.rollbackAttemptCount, 0)
            case .failure(let error): XCTAssertEqual((error as? OperationError)?.code, .workerCrashed)
            }
            XCTAssertEqual(try Data(contentsOf: alias), f.canary)
            XCTAssertEqual(try f.stageBytes(), f.canary)
            try f.assertUnpublished()
            // Actual unsafe rollback poisons and retires its helper after the
            // received close pass. No test-side kill or receipt/monitor proof.
            try await requireExited(held.processID)
            let replacement = T012Wire(); defer { replacement.close() }
            let fresh = try requireSuccess(try await replacement.qualify(next), next)
            XCTAssertNotEqual(fresh.processID, held.processID)
            XCTAssertEqual(fresh.nativeLifecycleBalanced, true)
            XCTAssertEqual(fresh.closedHandleCount, 2)
            XCTAssertEqual(try next.stageBytes(), next.canary)
            try next.assertUnpublished()
        } catch {
            await releaseAndDrainCleanup(work, wire: wire, fixture: f, pid: pid, refusal: true)
            throw error
        }
    }

    func testCleanupWatchdogKillsWorkerHeldBeforeStageRollbackAndRestartsFreshPID() async throws {
        try await requireCleanupWatchdog(.beforeStageRollback, phase: .stageRollbackHeld)
    }

    func testCleanupWatchdogKillsWorkerHeldBeforeReceivedCloseAndRestartsFreshPID() async throws {
        try await requireCleanupWatchdog(.beforeReceivedClose, phase: .receivedCloseHeld)
    }

    func testCompletedCleanupDisarmsWatchdogThroughoutLongBeforeReplyHold() async throws {
        let f = try T012Fixture(); defer { f.remove() }
        let next = try T012Fixture(); defer { next.remove() }
        let wire = T012Wire(); defer { wire.close() }
        // This job alone gets 24s, leaving room for native work plus the actual
        // 13s observation. All pre-existing RPC defaults remain 18s.
        let work = Task {
            try Task.checkCancellation()
            return try await wire.qualifyBytes(f.encoded(.beforeReply), sources: [f.source], stages: [f.stage], timeout: 24)
        }
        defer { work.cancel() }
        var authenticatedPID: Int32?
        do {
            let held = try await cleanupPhase(wire, f.id, .replyHeld, error: nil)
            authenticatedPID = held.processID
            assertCleanupWork(held, f)
            XCTAssertEqual(held.rollbackAttemptCount, 0)
            XCTAssertEqual(held.closePassCount, 1)
            XCTAssertEqual(held.receivedHandleCount, 2)
            XCTAssertEqual(held.closedHandleCount, 2)
            XCTAssertEqual(held.activeNativeJobs, 0)
            XCTAssertEqual(held.pendingJobs, 0) // Native/receiver cleanup already released the sole reservation.
            XCTAssertEqual(held.stage, held.writtenStage)
            XCTAssertEqual(try f.stageBytes(), f.canary)

            // Phase arrival establishes the ordering. This elapsed interval is
            // intentional observation, not a sleep used to guess phase arrival.
            let clock = ContinuousClock(), start = ContinuousClock.now
            let until = start.advanced(by: .seconds(13))
            repeat {
                let reply = try await wire.control(f.id, .observe, timeout: 1)
                XCTAssertNil(reply.error)
                let current = try XCTUnwrap(reply.observation)
                XCTAssertEqual(current.processID, authenticatedPID)
                XCTAssertEqual(current.processID, wire.processID)
                XCTAssertEqual(current.phase, .replyHeld)
                XCTAssertEqual(current.closedHandleCount, 2)
                XCTAssertEqual(current.closePassCount, 1)
                try await Task.sleep(for: .milliseconds(100))
            } while clock.now < until
            XCTAssertGreaterThanOrEqual(clock.now - start, .seconds(13))
            // A final authenticated response occurs after the full interval.
            let survived = try await cleanupPhase(wire, f.id, .replyHeld, error: nil)
            XCTAssertEqual(survived.processID, authenticatedPID)
            XCTAssertEqual(survived.closedHandleCount, 2)
            _ = try await wire.control(f.id, .release, timeout: 1)
            let reply = try await work.value
            let completed = try requireSuccess(reply, f)
            XCTAssertEqual(completed.processID, authenticatedPID)
            XCTAssertEqual(completed.closePassCount, 1)
            XCTAssertEqual(completed.closedHandleCount, 2)

            // A real follow-up on this connection also proves reservation release.
            let fresh = try requireSuccess(try await wire.qualify(next), next)
            XCTAssertEqual(fresh.processID, authenticatedPID)
            XCTAssertEqual(fresh.nativeEntryCount, 1)
            XCTAssertEqual(try next.stageBytes(), next.canary)
            try f.assertUnpublished(); try next.assertUnpublished()
        } catch {
            await releaseAndDrainCleanup(work, wire: wire, fixture: f, pid: authenticatedPID, refusal: false)
            throw error
        }
    }

    private func requireCleanupWatchdog(_ checkpoint: DescriptorQualificationCheckpoint,
                                        phase: DescriptorQualificationPhase) async throws {
        let f = try T012Fixture(); defer { f.remove() }
        let next = try T012Fixture(); defer { next.remove() }
        let wire = T012Wire(); defer { wire.close() }
        // Explicit ownership matters: an async-let scope could wait on this
        // held job before any defer/error-path release is allowed to execute.
        let work = Task {
            try Task.checkCancellation()
            return try await wire.qualify(f, checkpoint: checkpoint)
        }
        defer { work.cancel() }
        var authenticatedPID: Int32?
        do {
            let held = try await cleanupPhase(wire, f.id, phase, error: .verificationFailed)
            authenticatedPID = held.processID
            assertCleanupWork(held, f)
            XCTAssertNil(held.stage) // A written private canary is not a result.
            XCTAssertEqual(held.closePassCount, 0)
            XCTAssertEqual(held.receivedHandleCount, 0) // Close-pass results not available yet.
            XCTAssertEqual(held.closedHandleCount, 0)
            XCTAssertEqual(held.activeNativeJobs, 1)
            XCTAssertGreaterThanOrEqual(held.pendingJobs, 1)
            XCTAssertEqual(held.rollbackAttemptCount, checkpoint == .beforeStageRollback ? 0 : 1)
            // Rollback hold precedes fstat/ftruncate. The close hold follows the
            // real rollback, whose earlier write receipt remains observable.
            XCTAssertEqual(try f.stageBytes(), checkpoint == .beforeStageRollback ? f.canary : Data())
            try f.assertUnpublished()

            switch await work.result {
            case .success(let reply):
                XCTAssertNotNil(reply.error)
                XCTAssertNil(reply.observation?.stage)
                XCTFail("Cleanup hold replied before the independent watchdog terminated its helper")
                throw OperationError(code: .verificationFailed)
            case .failure(let error):
                XCTAssertEqual((error as? OperationError)?.code, .workerCrashed)
            }
            // The raw RPC's 18s timeout alone is NOT watchdog evidence. On the
            // buggy proposal this existence check fails, then catch releases.
            try await requireExited(held.processID)
            try f.assertUnpublished()
            // Death during rollback may leave the canary in its private stage.
            // Never require a synthetic empty stage after process termination.
            let replacement = T012Wire(); defer { replacement.close() }
            let recovered = try requireSuccess(try await replacement.qualify(next), next)
            XCTAssertNotEqual(recovered.processID, held.processID)
            XCTAssertEqual(recovered.processID, replacement.processID)
            XCTAssertEqual(recovered.nativeEntryCount, 1)
            XCTAssertEqual(recovered.nativeLifecycleBalanced, true)
            XCTAssertEqual(recovered.closedHandleCount, 2)
            XCTAssertEqual(try next.stageBytes(), next.canary)
            try f.assertUnpublished(); try next.assertUnpublished()
        } catch {
            await releaseAndDrainCleanup(work, wire: wire, fixture: f, pid: authenticatedPID, refusal: true)
            throw error
        }
    }

    private func assertCleanupWork(_ o: DescriptorQualificationObservation, _ f: T012Fixture) {
        XCTAssertTrue(o.processID > 0 && o.processID != getpid())
        XCTAssertFalse(o.isMainThread)
        XCTAssertTrue(o.terminalOutcomeClaimed)
        XCTAssertEqual(o.sources, [DescriptorSourceObservation(before: f.identity, after: f.identity,
                                                              byteCount: Int64(f.bytes.count))])
        XCTAssertEqual(o.nativeEntryCount, 1)
        XCTAssertEqual(o.nativeLifecycleBalanced, true)
        XCTAssertEqual(o.maximumActiveNativeJobs, 1)
        XCTAssertEqual(o.maximumRasterPages, 1)
        XCTAssertEqual(o.writtenStage, WorkerStageReceipt(contentHash: T012Fixture.hash(f.canary),
                                                         byteCount: Int64(f.canary.count)))
    }

    private func cleanupPhase(_ wire: T012Wire, _ id: UUID, _ phase: DescriptorQualificationPhase,
                              error expected: OperationErrorCode?) async throws -> DescriptorQualificationObservation {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        repeat {
            let reply = try await wire.control(id, .observe, timeout: 1)
            if let o = reply.observation, o.phase == phase,
               (phase != .replyHeld || o.activeNativeJobs == 0) {
                guard o.processID == wire.processID, o.processID > 0, o.processID != getpid(),
                      reply.operationID == id, reply.error?.code == expected else {
                    throw OperationError(code: .verificationFailed)
                }
                return o
            }
            if reply.observation?.phase == .finished {
                XCTFail("Cleanup probe finished before reaching its requested barrier")
                throw OperationError(code: .verificationFailed)
            }
            try await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        throw OperationError(code: .workerCrashed)
    }

    private func releaseAndDrainCleanup(_ work: Task<DescriptorQualificationReply, any Error>,
                                       wire: T012Wire, fixture: T012Fixture, pid: Int32?, refusal: Bool) async {
        work.cancel()
        // Independent short RPC gates leave time for release even if cancel
        // fails. Both controls wake the DEBUG hold after finished was claimed.
        _ = try? await wire.control(fixture.id, .cancel, timeout: 1)
        _ = try? await wire.control(fixture.id, .release, timeout: 1)
        let result = await work.result // Gate remains bounded by its original 18s/24s deadline.
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        var drained = false
        repeat {
            // The explicit pre-send cancellation check is the only source of
            // CancellationError here; no request was sent in that case.
            if case .failure(let error) = result, error is CancellationError {
                drained = true; break
            }
            if let pid, pid > 0, pid != getpid(), Darwin.kill(pid, 0) == -1, errno == ESRCH {
                drained = true; break // Kernel owns dead-helper descriptor teardown.
            }
            // Repeat release while polling to cover a control that raced ahead
            // of admission. Do not stop at the expired caller's local RPC gate.
            if let reply = try? await wire.control(fixture.id, .release, timeout: 1),
               let o = reply.observation, o.phase == .finished,
               o.activeNativeJobs == 0, o.pendingJobs == 0 {
                XCTAssertEqual(o.processID, wire.processID)
                if let pid { XCTAssertEqual(o.processID, pid) }
                XCTAssertEqual(o.receivedHandleCount, 2)
                XCTAssertEqual(o.closedHandleCount, 2)
                XCTAssertEqual(o.closePassCount, 1)
                XCTAssertEqual(o.activeNativeJobs, 0)
                XCTAssertEqual(o.pendingJobs, 0)
                if refusal {
                    XCTAssertNotNil(reply.error)
                    XCTAssertNil(o.stage)
                    // A probe cancelled before the actual write need not roll back.
                    if o.writtenStage != nil { XCTAssertEqual(o.rollbackAttemptCount, 1) }
                    do { XCTAssertEqual(try fixture.stageBytes(), Data()) }
                    catch { XCTFail("Could not inspect the drained private stage: \(error)") }
                }
                drained = true; break
            }
            try? await Task.sleep(for: .milliseconds(50))
        } while ContinuousClock.now < deadline
        XCTAssertTrue(drained, "Cleanup teardown did not observe receiver close completion or authenticated helper exit")
        // Abandonment is a second release escape; never terminate any process
        // from the test. On the expected buggy RED, the finished observation proves
        // actual rollback and exactly one received-owner close pass completed.
        wire.close()
        do { try fixture.assertUnpublished() }
        catch { XCTFail("Could not inspect the private source/publication guard: \(error)") }
    }
}
#endif
