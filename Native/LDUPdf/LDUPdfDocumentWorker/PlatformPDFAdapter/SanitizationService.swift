import Dispatch
import Foundation
import PDFKit

/// The signed worker produces only a private, verified original-graph rewrite.
nonisolated enum SanitizationService {
    static func rewrite(_ bytes: Data, request: FoundationStageRequest, safePoint: () throws -> Void)
        throws -> (Data, FoundationStageInspection) {
        try request.validateMetadataSanitization()
        let source = request.transport.sources[0]
        guard bytes.count == source.byteCount, ReceiverCapabilities.hash(bytes) == source.revision.contentHash else {
            throw OperationError(code: .sourceChanged)
        }
        try safePoint()
        let inspection = try inspect(bytes, source: source)
        try inspection.validate(for: request)
        try PermissionAuthorizer.authorizeMetadataSanitization(
            request: request.transport.operation, source: source, inspection: inspection.policy)

        let candidate = try rewriteBoundedMetadata(bytes, safePoint: safePoint)
        let outputInspection = try inspect(candidate, source: source)
        // The comparison is of observed rights, signatures and page count.
        // Its descriptor is the source correlation, not a second file capability.
        guard inspection == outputInspection else { throw OperationError(code: .verificationFailed) }
        try safePoint()
        return (candidate, inspection)
    }

    private static func rewriteBoundedMetadata(_ source: Data, safePoint: () throws -> Void) throws -> Data {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        var interrupted: (any Error)?
        var status = 0
        let candidate = LDUPdfRewriteBoundedMetadata(source, {
            do { try safePoint(); return true }
            catch { interrupted = error; return false }
        }, &status)
        if let interrupted { throw interrupted }
        try safePoint()
        guard let candidate, status == 0 else {
            throw OperationError(code: status == 2 ? .resourceLimit : .verificationFailed)
        }
        return candidate
    }

    private static func inspect(_ bytes: Data, source: WorkerSourceDescriptor) throws -> FoundationStageInspection {
        guard let document = PDFDocument(data: bytes), !document.isEncrypted, !document.isLocked else {
            throw OperationError(code: .unsupportedContent)
        }
        let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
        guard let count = facts["pageCount"] as? NSNumber, count.intValue == document.pageCount,
              let security = facts["securityRevision"] as? NSNumber, security.intValue == -1,
              let flags = facts["authoredPermissions"] as? NSNumber,
              let signatures = facts["signatureCount"] as? NSNumber,
              let certification = facts["certificationPermissions"] as? [NSNumber] else {
            throw OperationError(code: .verificationFailed)
        }
        let role: AuthenticatedRole
        switch document.permissionsStatus {
        case .none: role = .none
        case .user: role = .user
        case .owner: role = .owner
        @unknown default: throw OperationError(code: .verificationFailed)
        }
        let permissions = PermissionSnapshot(encrypted: false, locked: false, authenticatedRole: role,
            canCopy: document.allowsCopying, canEdit: document.allowsDocumentChanges,
            canAnnotate: document.allowsCommenting, canFill: document.allowsFormFieldEntry,
            canSign: document.allowsFormFieldEntry, canPrint: document.allowsPrinting)
        return FoundationStageInspection(source: source, permissions: permissions,
            securityRevision: security.intValue, authoredPermissions: flags.uint32Value, signatureCount: signatures.intValue,
            certificationPermissions: certification.map(\.uint32Value), pageCount: count.intValue)
    }
}
