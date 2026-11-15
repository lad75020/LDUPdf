import Foundation

nonisolated struct RedactedDiagnostic: Codable, Sendable, Equatable {
    let operationID: UUID
    let code: OperationErrorCode

    /// Platform errors are intentionally not retained or inspected. This closed
    /// Codable value has exactly two fields, independent of userInfo/descriptions.
    static func make(operationID: UUID, code: OperationErrorCode, underlyingError: NSError?) throws -> RedactedDiagnostic {
        RedactedDiagnostic(operationID: operationID, code: code)
    }
}

nonisolated protocol OutputPublicationDiagnosticSink: Sendable {
    func emit(_ diagnostic: RedactedDiagnostic) async
}
