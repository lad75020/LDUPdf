import Foundation

/// Presence only: neither a visual signature mark nor a certificate-validity verdict.
nonisolated enum CertificateSignaturePresence: Sendable, Equatable {
    case unknown, absent, present
}

/// Trusted inspection input for this exact source. Construction authenticates nothing.
/// T015b must obtain these facts from native inspection of the selected bytes.
nonisolated struct PermissionInspection: Sendable {
    let source: WorkerSourceDescriptor
    let permissions: PermissionSnapshot
    let certificateSignatures: CertificateSignaturePresence
}

/// The nominal type fixes the warning kind; the canonical request binds all options.
nonisolated struct SignatureInvalidationWarning: Sendable, Equatable {
    let request: OperationRequest
    let input: RevisionBinding
    let action: PermissionAction
    static let message = "This operation may invalidate existing certificate-based signatures. Signature validity has not been verified."
}

/// Ephemeral acknowledgement supplied only after explicit user acceptance of the warning.
/// No persistence, authentication token, replacement authority or generic consent Boolean.
nonisolated struct SignatureInvalidationConsent: Sendable, Equatable {
    let acknowledging: SignatureInvalidationWarning
}

/// Pure value policy, not a native authenticator, command implementation or dispatch path.
/// Caller must supply fresh trusted inspection and enforce this before service entry.
nonisolated enum PermissionAuthorizer {
    static func warning(
        for action: PermissionAction, request: OperationRequest,
        source: WorkerSourceDescriptor, inspection: PermissionInspection?
    ) throws(OperationError) -> SignatureInvalidationWarning? {
        try request.command.requireImplementedSecurityExecution()
        guard let inspection else { throw OperationError(code: .verificationFailed) }
        // Canonical role/lock/flags always precede warning/consent decisions.
        try inspection.permissions.authorize(action)
        var changesPDF: Bool
        switch action {
        case .copy, .print: changesPDF = false
        case .extract, .convert, .edit, .annotate, .fill, .sign, .removeProtection: changesPDF = true
        }
        // The approved Pages.transform contract makes PDF extraction a mutation,
        // even if a caller labels the supplementary permission action copy/print.
        if case .extractPages = request.command {
            try inspection.permissions.authorize(.extract)
            changesPDF = true
        }
        if case .foundationRoundTrip = request.command {
            try inspection.permissions.authorize(.edit)
            changesPDF = true
        }
        if action == .removeProtection, !inspection.permissions.encrypted {
            throw OperationError(code: .unsupportedContent)
        }
        try request.validate()
        try request.command.requireImplementedFormsExecution(allowsSelectiveFlatten: true)
        if case .forms(.setValue) = request.command {
            guard action == .fill else { throw OperationError(code: .permissionDenied) }
            try inspection.permissions.authorize(.annotate)
        }
        if case .flatten(let command) = request.command {
            guard action == .edit else { throw OperationError(code: .permissionDenied) }
            try inspection.permissions.authorize(.annotate)
            if command.selection.contains(where: { $0.kind == .widget }) {
                try inspection.permissions.authorize(.fill)
            }
        }
        // Models do not qualify page execution or comparison through this legacy policy.
        switch request.command {
        case .pages, .compare, .create, .convert, .ocr: throw OperationError(code: .unsupportedContent)
        default: break
        }
        // This bounded seam inspects one source; never authorize uninspected inputs.
        guard (request.additionalSources ?? []).isEmpty else { throw OperationError(code: .unsupportedContent) }
        try source.revision.validate()
        try source.identity.validate()
        guard source.operationID == request.operationID, source.sessionID == request.sessionID,
              source.revision.revisionID == request.expectedRevisionID else {
            throw OperationError(code: .revisionConflict)
        }
        guard source.identity.contentHash == source.revision.contentHash else { throw OperationError(code: .sourceChanged) }
        guard source.identity.resourceIdentifier.count == 16, source.byteCount > 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        if let output = request.outputIntent {
            guard output.intent == .newCopy else { throw OperationError(code: .unsupportedContent) }
            guard output.input == source.revision else { throw OperationError(code: .revisionConflict) }
        }
        guard inspection.source == source else { throw OperationError(code: .verificationFailed) }
        switch inspection.certificateSignatures {
        case .unknown: throw OperationError(code: .verificationFailed)
        case .absent: return nil
        case .present:
            guard changesPDF || request.outputIntent != nil else { return nil }
            return SignatureInvalidationWarning(request: request, input: source.revision, action: action)
        }
    }

    static func authorize(
        _ action: PermissionAction, request: OperationRequest,
        source: WorkerSourceDescriptor, inspection: PermissionInspection?,
        consent: SignatureInvalidationConsent? = nil
    ) throws(OperationError) {
        let warning = try warning(for: action, request: request, source: source, inspection: inspection)
        if let warning {
            guard consent?.acknowledging == warning else { throw OperationError(code: .fidelityRequiresReview) }
        } else if consent != nil {
            throw OperationError(code: .permissionDenied)
        }
    }
}
