#if DEBUG
import Foundation
import XCTest
@testable import LDUPdf

/// Deterministically schedules a real signed control reply ahead of DEBUG arm.
/// This does not fabricate worker failure or expire/extend any deadline.
@MainActor final class FoundationArmControlTests: XCTestCase {
    func testObservationBeforeArmAcknowledgementCannotInvalidateHealthySignedEdit() async throws {
        let original = await Task.detached { ContentFixture.pdf() }.value
        let files = try await ContentFiles.create(original)
        let client = DocumentWorkerClient()
        let gate = ArmSchedulingGate()
        client.armFoundationForQualification(.editText)
        client.pauseNextFoundationArmForQualification { await gate.pause() }
        let id = files.transport.operation.operationID
        let pending = Task { @MainActor () -> Result<FoundationStageReply, OperationError> in
            do { return .success(try await client.execute(files.request, credential: nil,
                sources: [files.source], stages: [files.stage])) }
            catch let error as OperationError { return .failure(error) }
            catch { return .failure(OperationError(code: .verificationFailed)) }
        }
        var observing: Task<Result<FoundationQualificationObservation?, OperationError>, Never>?
        var outcome: Result<Void, any Error> = .success(())
        do {
            for _ in 0..<200 {
                if gate.reached { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(gate.reached, "The real transfer must reach the pre-arm scheduling witness")
            guard gate.reached else { throw OperationError(code: .verificationFailed) }
            try client.holdNextControlReplyForQualification(id)
            var observationFinished = false
            let observation = Task { @MainActor () -> Result<FoundationQualificationObservation?, OperationError> in
                defer { observationFinished = true }
                do { return .success(try await client.controlFoundationForQualification(id, action: "observe")) }
                catch let error as OperationError { return .failure(error) }
                catch { return .failure(OperationError(code: .verificationFailed)) }
            }
            observing = observation
            for _ in 0..<200 {
                if observationFinished || client.heldControlReplyForQualification(id) != nil { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let held = client.heldControlReplyForQualification(id) != nil
            if held {
                // Baseline: an actual observe RPC owns controlInFlight. Releasing
                // arm now forces local contention, not an OS/process crash.
                print("T023_ARM_CONTROL_REAL_OBSERVE_HELD")
                gate.release()
            } else {
                XCTAssertTrue(observationFinished)
                let result = await observation.value
                if case .failure(let error) = result { XCTAssertEqual(error.code, .resourceLimit) }
                else { XCTFail("A pre-arm observer must not take the arming control slot") }
                // Clear the unused hold token before allowing the real arm ACK.
                client.releaseControlReplyForQualification(id)
                gate.release()
            }
            let result = await pending.value
            client.releaseControlReplyForQualification(id)
            _ = await observation.value
            switch result {
            case .failure(let error):
                XCTFail("Local arm/observe contention invalidated a healthy signed edit: " + error.code.rawValue)
            case .success(let reply):
                XCTAssertNil(reply.error)
                XCTAssertNotNil(reply.stage)
                let output = try await files.stageBytes()
                try await Task.detached {
                    try ContentOracle.text(output, contains: ["NEW_T016", "KEEP_P1", "KEEP_P2"], absent: ["OLD_T016"])
                    try ContentOracle.untouched(original, output)
                }.value
                XCTAssertTrue(client.foundationDrained)
                let observed = try client.qualificationSnapshot()
                XCTAssertEqual(observed.terminalResumptions, 1)
                XCTAssertEqual(observed.ownedHandleCount, 0)
                XCTAssertEqual(observed.duplicatedHandleCount, observed.closedHandleCount)
            }
        } catch { outcome = .failure(error) }
        // Unconditionally release both actual scheduling witnesses and join them.
        gate.release()
        client.releaseControlReplyForQualification(id)
        _ = await pending.value
        if let observing { _ = await observing.value }
        // An intentionally exposed RED failure requires an explicit test action;
        // this is not production auto-recovery or automatic mutation replay.
        if !client.foundationDrained { try await client.recover() }
        XCTAssertTrue(client.foundationDrained)
        let source = try await files.sourceBytes()
        XCTAssertEqual(source, original)
        client.close()
        try await files.close()
        try outcome.get()
    }
}

@MainActor private final class ArmSchedulingGate {
    private(set) var reached = false
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?
    func pause() async {
        reached = true
        if released { return }
        await withCheckedContinuation { waiter = $0 }
    }
    func release() {
        released = true
        let value = waiter; waiter = nil; value?.resume()
    }
}
#endif
