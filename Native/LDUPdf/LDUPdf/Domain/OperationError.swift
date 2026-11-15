import Foundation

/// Stable wire vocabulary from data-model.md. Keep raw values unchanged.
nonisolated enum OperationErrorCode: String, Codable, Sendable, CaseIterable {
    case invalidPDF
    case passwordRequired
    case authenticationFailed
    case permissionDenied
    case accessRevoked
    case sourceChanged
    case revisionConflict
    case unsupportedContent
    case unsupportedFormat
    case providerUnavailable
    case providerUnqualified
    case languageUnsupported
    case fidelityRequiresReview
    case verificationFailed
    case diskFull
    case destinationUnavailable
    case nameCollision
    case resourceLimit
    case workerCrashed
    case cancelled
    case recoveryRequired
}

/// Minimal cross-lane error. No free-form diagnostic or credential payload.
nonisolated struct OperationError: Error, Codable, Sendable, Equatable {
    let code: OperationErrorCode

    init(code: OperationErrorCode) {
        self.code = code
    }
}
