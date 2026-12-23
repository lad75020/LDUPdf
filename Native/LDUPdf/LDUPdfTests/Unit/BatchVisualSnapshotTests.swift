import Foundation
import SwiftUI
import XCTest
@testable import LDUPdf

@MainActor final class BatchVisualSnapshotTests: XCTestCase {
    func testMergeDraftAndOutcomeInLightAndDark() async throws {
        try await ReaderVisualSnapshotHarness.requirePinnedEnvironment(settings: "T088/visual-settings.json")
        let window = ReaderWindowState(application: ReaderApplicationState())
        let fixture = try mergeFixture()
        let draft = BatchViewModel(inputs: fixture.inputs, mergeDestination: fixture.output)
        let terminal = BatchViewModel(inputs: fixture.inputs, ledger: fixture.ledger)
        let size = CGSize(width: 780, height: 540)
        for scheme in [ColorScheme.light, .dark] {
            let appearance = scheme == .light ? "light" : "dark"
            for (state, model) in [("draft", draft), ("outcome", terminal)] {
                let capture = try await ReaderVisualSnapshotHarness.captureRoot(
                    BatchView(model: model, window: window), scheme: scheme, size: size, requiresTile: false)
                try await ReaderVisualSnapshotHarness.compare(capture, name: "batch-merge-\(state)-\(appearance)")
            }
        }
    }

    private func mergeFixture() throws -> (inputs: [BatchViewModel.Input], output: FileAccessSelection, ledger: BatchLedger) {
        let inputs = [
            BatchViewModel.Input(id: id(1), name: "chapter-one.pdf",
                source: .init(sessionID: .init(rawValue: id(2)), revisionID: .init(rawValue: id(3))),
                pages: [.init(rawValue: id(4))]),
            BatchViewModel.Input(id: id(5), name: "chapter-two.pdf",
                source: .init(sessionID: .init(rawValue: id(6)), revisionID: .init(rawValue: id(7))),
                pages: [.init(rawValue: id(8))])
        ]
        let output = FileAccessSelection(id: id(9), selectedOutputURL: URL(fileURLWithPath: "/Documents/merged.pdf"))
        let rows = try inputs.enumerated().map { index, input in
            try JobInput(inputID: input.id, sequence: index + 1, source: input.source, outputName: "merged.pdf")
        }
        let source = try XCTUnwrap(inputs.first).source
        let intent = try BatchRequest(inputs: rows, operation: .merge)
        let request = OperationRequest(operationID: id(10), sessionID: source.sessionID,
            expectedRevisionID: source.revisionID, command: .batch(intent),
            idempotencyKey: id(11), additionalSources: Array(intent.sourceBindings.dropFirst()))
        let job = try BatchJob(request: request, createdAt: Date(timeIntervalSince1970: 1_767_225_600))
        let receipt = try BatchOutputReceipt(receiptID: id(12), jobID: job.jobID, inputIDs: rows.map(\.inputID),
            name: "merged.pdf", identity: .init(resourceIdentifier: Data([1]), contentHash: String(repeating: "a", count: 64)),
            byteCount: 4096)
        let results = rows.map { FileResult(jobID: job.jobID, inputID: $0.inputID, outcome: .completed(.published([receipt]))) }
        return (inputs, output, try BatchLedger(job: job, results: results))
    }

    private func id(_ value: UInt8) -> UUID {
        UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, value))
    }
}
