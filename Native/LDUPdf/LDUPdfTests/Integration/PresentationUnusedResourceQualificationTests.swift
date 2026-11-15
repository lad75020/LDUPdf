import Foundation
import XCTest
@testable import LDUPdf

#if DEBUG
/// STAGED SOURCE ONLY / UNCOMPILED / UNRUN. Lower-layer signed-worker
/// qualification, adding zero to the historical 18 published Q2 cases.
@MainActor final class PresentationUnusedResourceQualificationTests: XCTestCase {
    private typealias F = T038PresentationUnusedResourceQualification
    private var undrained: [(F.Files, DocumentWorkerClient)] = []

    func testSevenSelectedUnusedXObjectRawControlsRequireExactWorkerFactsAndDrainedRefusal() async throws {
        // Scope the OWN normal/fault pair from before fixture creation, not a
        // few-ms RPC-entry timestamp. A fresh client receives exactly one arm.
        let observationStarted = Date()
        let source = F.pdf()
        try await Task.detached { try F.assertTwoAliasClasses(source) }.value
        let files = try await Task.detached { try F.Files.make(source) }.value
        let client = DocumentWorkerClient()
        do {
            let initialInventory = try await Task.detached { try files.inventory() }.value
            attach(source, "SOURCE.pdf", "com.adobe.pdf")
            attach(try JSONEncoder().encode(initialInventory), "initial-owned-inventory.json", "public.json")
            let spec = T038PresentationRoundTripFixture.spec(.background, stage: 1,
                pages: [files.pages[2], files.pages[0]], id: UUID())
            let command = EditingCommand.setPresentation(spec: spec)
            let normalRequest = try files.request(command)
            XCTAssertEqual(normalRequest.transport.operation.sessionID, files.session)
            XCTAssertEqual(normalRequest.transport.operation.expectedRevisionID, files.revision)
            XCTAssertEqual(normalRequest.transport.sources[0].revision.revisionID, files.revision)
            XCTAssertEqual(normalRequest.transport.sources[0].identity.resourceIdentifier, files.sourceIdentity)
            XCTAssertEqual(normalRequest.transport.sources[0].identity.contentHash, F.hash(source))
            XCTAssertNil(normalRequest.transport.operation.consentReceipt)
            XCTAssertNil(normalRequest.transport.operation.outputIntent)
            attach(try JSONEncoder().encode(normalRequest), "normal-request.json", "public.json")
            // First a REAL unarmed native SDK edit and ordinary verifier stage.
            // previous=nil is genuine ADD against this unchanged current source.
            let normal = try await client.execute(normalRequest, credential: nil, sources: [files.source], stages: [files.stage])
            try normal.validate(for: normalRequest)
            try F.require(client.foundationDrained)
            XCTAssertNil(normal.error)
            let stage = try XCTUnwrap(normal.stage)
            let bytes = try await Task.detached { try files.stageBytes() }.value
            try F.require(!bytes.isEmpty && bytes != source && F.hash(bytes) != F.hash(source))
            XCTAssertEqual(stage.contentHash, F.hash(bytes)); XCTAssertEqual(stage.byteCount, Int64(bytes.count))
            let normalCleanup = try XCTUnwrap(normal.cleanup)
            try normalCleanup.validate(for: normalRequest)
            XCTAssertEqual(normalCleanup.received, 2); XCTAssertEqual(normalCleanup.closed, 2)
            let normalTerminal = try XCTUnwrap(client.lastFoundationObservationForQualification)
            try normalTerminal.validate(operationID: normalRequest.transport.operation.operationID, processID: normalTerminal.processID)
            XCTAssertEqual(normalTerminal.operationID, normal.operationID)
            XCTAssertEqual(normalTerminal.phase, .finished)
            XCTAssertTrue(normalTerminal.nativeEntered); XCTAssertTrue(normalTerminal.nativeBalanced)
            XCTAssertTrue(normalTerminal.wrote); XCTAssertTrue(normalTerminal.cleanupComplete)
            XCTAssertEqual(normalTerminal.closePasses, 1); XCTAssertEqual(normalTerminal.closedHandles, 2)
            XCTAssertEqual(normalTerminal.activeNativeJobs, 0)
            let normalClient = try client.qualificationSnapshot()
            XCTAssertEqual(normalClient.submittedJobs, 1); XCTAssertEqual(normalClient.terminalResumptions, 1)
            XCTAssertEqual(normalClient.pendingJobCount, 0); XCTAssertEqual(normalClient.ownedHandleCount, 0)
            XCTAssertEqual(normalClient.duplicatedHandleCount, 2); XCTAssertEqual(normalClient.closedHandleCount, 2)
            XCTAssertEqual(normalClient.closeFailureCount, 0); XCTAssertEqual(normalClient.ignoredLateReplies, 0)
            let tag = PresentationTagValue(elementID: spec.elementID, kind: .background).rawValue
            let observation = try await Task.detached {
                try F.assertTwoAliasClasses(bytes)
                return try T038PresentationRoundTripFixture.check(bytes, original: source, family: .background, stage: 1, tag: tag)
            }.value
            attach(bytes, "normal-actual-verified-stage.pdf", "com.adobe.pdf")
            attach(try JSONEncoder().encode(observation), "normal-independent-observation.json", "public.json")
            attach(try JSONEncoder().encode(normal), "normal-reply.json", "public.json")
            attach(try JSONEncoder().encode(normalTerminal), "normal-terminal.json", "public.json")
            let normalInventory = try await Task.detached { try files.inventory() }.value
            attach(try JSONEncoder().encode(normalInventory), "normal-owned-inventory.json", "public.json")
            // ONLY the owned private stage is cleared AFTER normal actual drain.
            try F.require(client.foundationDrained)
            try await Task.detached { try files.stage.truncate(atOffset: 0) }.value
            let resetInventory = try await Task.detached { try files.inventory() }.value
            XCTAssertEqual(resetInventory, initialInventory)
            let faultRequest = try files.request(command)
            XCTAssertNotEqual(faultRequest.transport.operation.operationID, normalRequest.transport.operation.operationID)
            XCTAssertEqual(faultRequest.transport.operation.sessionID, normalRequest.transport.operation.sessionID)
            XCTAssertEqual(faultRequest.transport.operation.expectedRevisionID, normalRequest.transport.operation.expectedRevisionID)
            XCTAssertEqual(faultRequest.transport.operation.command, normalRequest.transport.operation.command)
            XCTAssertEqual(faultRequest.transport.sources[0].sessionID, normalRequest.transport.sources[0].sessionID)
            XCTAssertEqual(faultRequest.transport.sources[0].revision, normalRequest.transport.sources[0].revision)
            XCTAssertEqual(faultRequest.transport.sources[0].identity, normalRequest.transport.sources[0].identity)
            XCTAssertEqual(faultRequest.transport.sources[0].byteCount, normalRequest.transport.sources[0].byteCount)
            XCTAssertEqual(faultRequest.transport.stage.resourceIdentifier, normalRequest.transport.stage.resourceIdentifier)
            XCTAssertEqual(faultRequest.presentation, normalRequest.presentation)
            attach(try JSONEncoder().encode(faultRequest), "fault-request.json", "public.json")
            // Existing closed mode maps to rawLoss=4. No new wire/API mode.
            client.armFoundationForQualification(try XCTUnwrap(FoundationQualificationMode(rawValue: "presentationRawImageLoss")))
            let fault = try await client.execute(faultRequest, credential: nil, sources: [files.source], stages: [files.stage])
            let ended = Date()
            try fault.validate(for: faultRequest)
            XCTAssertEqual(fault.error?.code, .fidelityRequiresReview)
            XCTAssertNil(fault.stage); XCTAssertNil(fault.inspection)
            XCTAssertNil(fault.imageElement); XCTAssertNil(fault.imageExtraction)
            let cleanup = try XCTUnwrap(fault.cleanup)
            try cleanup.validate(for: faultRequest)
            XCTAssertEqual(cleanup.received, 2); XCTAssertEqual(cleanup.closed, 2)
            try F.require(client.foundationDrained)
            let terminal = try XCTUnwrap(client.lastFoundationObservationForQualification)
            // The unchanged client already validates each DEBUG observation
            // against its own connection's authenticated control-reply peer PID.
            // Sequential RPC connections need not have an identical process ID.
            try terminal.validate(operationID: faultRequest.transport.operation.operationID, processID: terminal.processID)
            XCTAssertEqual(terminal.operationID, fault.operationID)
            XCTAssertEqual(terminal.phase, .finished)
            XCTAssertTrue(terminal.nativeEntered); XCTAssertTrue(terminal.nativeBalanced)
            XCTAssertFalse(terminal.wrote); XCTAssertTrue(terminal.cleanupComplete)
            XCTAssertEqual(terminal.closePasses, 1); XCTAssertEqual(terminal.closedHandles, 2)
            XCTAssertEqual(terminal.activeNativeJobs, 0)
            let faultClient = try client.qualificationSnapshot()
            XCTAssertEqual(faultClient.submittedJobs, 2); XCTAssertEqual(faultClient.terminalResumptions, 2)
            XCTAssertEqual(faultClient.pendingJobCount, 0); XCTAssertEqual(faultClient.ownedHandleCount, 0)
            XCTAssertEqual(faultClient.duplicatedHandleCount, 4); XCTAssertEqual(faultClient.closedHandleCount, 4)
            XCTAssertEqual(faultClient.closeFailureCount, 0); XCTAssertEqual(faultClient.ignoredLateReplies, 0)
            attach(try JSONEncoder().encode(fault), "fault-reply.json", "public.json")
            attach(try JSONEncoder().encode(terminal), "fault-terminal.json", "public.json")
            let finalInventory = try await Task.detached { try files.inventory() }.value
            let finalStage = try await Task.detached { try files.stageBytes() }.value
            XCTAssertEqual(finalStage, Data()); XCTAssertEqual(finalInventory, initialInventory)
            attach(try JSONEncoder().encode(finalInventory), "final-owned-inventory.json", "public.json")
            let scope = F.Scope(normalOperationID: normalRequest.transport.operation.operationID,
                faultOperationID: faultRequest.transport.operation.operationID,
                normalProcessID: normalTerminal.processID, processID: terminal.processID,
                started: observationStarted.timeIntervalSince1970, ended: ended.timeIntervalSince1970,
                sourceSHA256: F.hash(source), normalSHA256: stage.contentHash, sessionID: files.session, revisionID: files.revision)
            attach(try JSONEncoder().encode(scope), "validated-operation-pid-log-scope.json", "public.json")
            var rows: [F.LogRow] = []
            // Bounded persistence observation only after drain. Exact pair time
            // bounds and validated terminal PID; no arbitrary time pad or UUID log.
            for attempt in 0..<12 {
                rows = try await Task.detached { try F.logs(scope) }.value
                if rows.count >= 7 { break }
                if attempt < 11 { try await Task.sleep(for: .milliseconds(250)) }
            }
            attach(try JSONEncoder().encode(rows), "seven-observed-worker-facts.json", "public.json")
            XCTAssertEqual(rows.count, 7, "Legacy rawLoss=4 code 9 alone cannot qualify these seven controls")
            XCTAssertEqual(rows.map(\.message).sorted(), F.messages.sorted())
            XCTAssertEqual(rows.filter { $0.message.contains("accepted=1 code=0") }.count, 1)
            XCTAssertEqual(rows.filter { $0.message.contains("refused=1 code=9") }.count, 6)
            try F.require(rows.map(\.message).sorted() == F.messages.sorted())
            try F.require(client.foundationDrained)
            client.close(); try await Task.detached { try files.finish() }.value
        } catch {
            // Cleanup errors/failed assertions never become expected-failure PASS.
            // Retain descriptors and files if actual worker drain is uncertain.
            if client.foundationDrained {
                client.close(); try? await Task.detached { try files.finish() }.value
            } else {
                undrained.append((files, client))
                XCTFail("Undrained presentation RAW qualification: retained all owners/files; no forced cleanup")
            }
            throw error
        }
    }
    private func attach(_ bytes: Data, _ name: String, _ type: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        attachment.name = "T038-presentation-unused-raw-" + name
        attachment.lifetime = .keepAlways; add(attachment)
    }
}
#endif
