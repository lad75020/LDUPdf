import Foundation
import Testing
@testable import LDUPdf

@Suite("T054 admitted values remain unavailable to legacy execution")
nonisolated struct T054ContainmentTests {
    @Test func everyNewCommandIsBlockedBeforeWorkerSourceOrStageHandling() throws {
        let commands = [try T053Wire.admit(T053Wire.export("txt")),
            try T053Wire.admit(["create": ["inputs": [["kind": "blank", "width": 612, "height": 792]], "combination": "combined", "targetFormat": "pdf"]]),
            try T054ConversionValuesTests.ocrRequest()]
        for operation in commands {
            try operation.validate()
            #expect(throws: OperationError(code: .providerUnavailable)) { try operation.command.requireImplementedExecution() }
            // Empty unrelated transport inputs cannot route an admitted command
            // into existing reader/round-trip work or reach descriptor validation.
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [],
                stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: Data(), byteLimit: 0))
            #expect(throws: OperationError(code: .providerUnavailable)) { try WorkerTransportCodec.validate(transport) }
        }
        let old = try T053Wire.control()
        try old.command.requireImplementedExecution()
    }

    @Test func mutationCarrierRemainsClosedToUnrelatedConversionAndOCRFields() throws {
        // Frozen T053's proposed mutation attachment is deliberately not adopted.
        try T053Wire.refuseResult(field: "conversionResult", proposal: T053Wire.conversionReceipt())
        try T053Wire.refuseResult(field: "ocrResult", proposal: ["status": "complete"])
    }

    @MainActor @Test func actualHostRefusesBeforeLegacyRoutingAndLeavesSessionAndFilesUnchanged() async throws {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T054-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("selected.pdf"), copy = root.appendingPathComponent("new.pdf")
        let workspace = root.appendingPathComponent("private")
        let bytes = T048SyntheticPDF.pdf(T048SyntheticPDF.a)
        try bytes.write(to: url, options: .withoutOverwriting)
        let selected = FileAccessSelection(id: UUID(), selectedURL: url, role: .sourceRead)
        let output = FileAccessSelection(id: UUID(), selectedURL: copy, role: .outputWrite)
        let reader = try ReaderDocumentService(store: SessionStore(rootURL: workspace), workspaceURL: workspace, client: DocumentWorkerClient())
        do {
            let opened = try await reader.open(selected)
            let before = try Self.inventory(workspace)
            let operations = [try T053Wire.admit(T053Wire.export("txt")),
                try T053Wire.admit(["create": ["inputs": [["kind": "blank", "width": 612, "height": 792]], "combination": "combined", "targetFormat": "pdf"]]),
                try T054ConversionValuesTests.ocrRequest()]
            let inputs: [ReaderDocumentService.Input] = [.open(selected, nil), .query, .bookmarks, .bookmark,
                .save(output), .history(false), .history(true), .close, .presentation(false), .pages(output), .comparison]
            for operation in operations {
                for input in inputs {
                    do {
                        _ = try await reader.perform(operation, input: input)
                        Issue.record("Admitted but unimplemented command reached legacy execution")
                    } catch {
                        #expect(error as? OperationError == OperationError(code: .providerUnavailable))
                    }
                }
            }
            let after = try await reader.snapshot(session: opened.sessionID)
            #expect(after == opened)
            #expect(try Self.inventory(workspace) == before)
            #expect(try Data(contentsOf: url) == bytes)
            #expect(!FileManager.default.fileExists(atPath: copy.path))
        } catch {
            try? await reader.finish()
            throw error
        }
        try await reader.finish()
    }

    private static func inventory(_ root: URL) throws -> [String: Data] {
        let entries = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var files: [String: Data] = [:]
        for case let url as URL in entries where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            files[url.path] = try Data(contentsOf: url)
        }
        return files
    }
}
