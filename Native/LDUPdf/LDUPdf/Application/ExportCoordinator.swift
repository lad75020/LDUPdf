import Foundation

/// App-only new-copy entry point. T014 scheduling and T015 qualified producers
/// remain separate; this forwarder neither manufactures verification nor retries.
nonisolated struct ExportCoordinator: Sendable {
    private let publisher: OutputPublisher

    init(publisher: OutputPublisher) { self.publisher = publisher }

    func publish(_ request: OutputPublicationRequest) async throws -> OutputPublicationReceipt {
        try await publisher.publish(request)
    }

    func prepareHTMLFolder(_ selection: FileAccessSelection, operationID: UUID) async throws -> OutputHTMLFolder {
        try await publisher.prepareHTMLFolder(selection, operationID: operationID)
    }
}
