import Foundation
import Testing
@testable import LDUPdf

/// Value-policy tests only. Synthetic facts are not native authentication evidence.
@Suite("T015a mutation preflight value policy")
nonisolated struct MutationPreflightTests {
    @Test(arguments: PermissionAction.allCases, AuthenticatedRole.allCases)
    func canonicalRoleAndIndividualFlagMatrix(action: PermissionAction, role: AuthenticatedRole) {
        for denied in [false, true] {
            let permissions = Fixture.permissions(encrypted: true, role: role, denied: denied ? action : nil)
            let expected: OperationErrorCode? = role == .none ? .authenticationFailed
                : action == .removeProtection ? (role == .owner ? nil : .permissionDenied)
                : denied ? .permissionDenied : nil
            Fixture.enter(action, inspection: Fixture.facts(permissions: permissions), expecting: expected)
        }
    }

    @Test(arguments: PermissionAction.allCases, AuthenticatedRole.allCases)
    func lockedAlwaysRequiresPasswordBeforeWarning(action: PermissionAction, role: AuthenticatedRole) {
        let permissions = Fixture.permissions(encrypted: true, locked: true, role: role)
        Fixture.enter(action, inspection: Fixture.facts(permissions: permissions, signatures: .present),
                      expecting: .passwordRequired)
    }

    @Test(arguments: PermissionAction.allCases, AuthenticatedRole.allCases)
    func unencryptedRemovalIsNeverImpliedSuccess(action: PermissionAction, role: AuthenticatedRole) {
        for denied in [false, true] {
            let expected: OperationErrorCode? = action == .removeProtection
                ? (role == .owner ? .unsupportedContent : .permissionDenied) : denied ? .permissionDenied : nil
            Fixture.enter(action, inspection: Fixture.facts(permissions: Fixture.permissions(role: role, denied: denied ? action : nil)), expecting: expected)
        }
    }

    @Test(arguments: PermissionAction.allCases)
    func existingCertificatePresenceRequiresExactMutationConsent(action: PermissionAction) throws {
        let facts = Fixture.facts(permissions: Fixture.permissions(encrypted: true, role: .owner), signatures: .present)
        let warning = try PermissionAuthorizer.warning(for: action, request: Fixture.request,
                                                       source: Fixture.source, inspection: facts)
        if action == .copy || action == .print {
            #expect(warning == nil)
            Fixture.enter(action, inspection: facts, expecting: nil)
        } else {
            let disclosed = try #require(warning)
            #expect(disclosed == SignatureInvalidationWarning(request: Fixture.request, input: Fixture.source.revision, action: action))
            Fixture.enter(action, inspection: facts, expecting: .fidelityRequiresReview)
            Fixture.enter(action, inspection: facts, consent: SignatureInvalidationConsent(acknowledging: disclosed), expecting: nil)
        }
    }

    @Test(arguments: [PermissionAction.copy, .extract, .print])
    func extractingPDFPagesCannotBypassWarningOrCopyPermissionByActionLabel(action: PermissionAction) throws {
        let request = Fixture.makeRequest(command: .extractPages(range: OrderedPageRange(pageIDs: [Fixture.page])))
        let facts = Fixture.facts(signatures: .present)
        let warning = try #require(try PermissionAuthorizer.warning(for: action, request: request, source: Fixture.source, inspection: facts))
        Fixture.enter(action, request: request, inspection: facts, expecting: .fidelityRequiresReview)
        Fixture.enter(action, request: request, inspection: facts,
                      consent: SignatureInvalidationConsent(acknowledging: warning), expecting: nil)
        Fixture.enter(action, request: request,
                      inspection: Fixture.facts(permissions: Fixture.permissions(denied: .copy), signatures: .present),
                      consent: SignatureInvalidationConsent(acknowledging: warning), expecting: .permissionDenied)
    }

    @Test func consentRejectsEachChangedBindingIndependently() throws {
        let facts = Fixture.facts(signatures: .present)
        let warning = try #require(try PermissionAuthorizer.warning(for: .edit, request: Fixture.request, source: Fixture.source, inspection: facts))
        let changedRequests = [
            Fixture.makeRequest(operationID: UUID()),
            Fixture.makeRequest(sessionID: SessionID(rawValue: UUID())),
            Fixture.makeRequest(revisionID: RevisionID(rawValue: UUID())),
            Fixture.makeRequest(command: .extractPages(range: OrderedPageRange(pageIDs: [Fixture.page]))),
            Fixture.makeRequest(idempotencyKey: UUID()),
            Fixture.makeRequest(outputIntent: Fixture.output()),
            Fixture.makeRequest(additionalSources: [OperationSourceBinding(sessionID: SessionID(rawValue: UUID()), revisionID: Fixture.revision)])
        ]
        for changed in changedRequests {
            let stale = SignatureInvalidationWarning(request: changed, input: warning.input, action: warning.action)
            Fixture.enter(.edit, inspection: facts, consent: SignatureInvalidationConsent(acknowledging: stale), expecting: .fidelityRequiresReview)
        }
        let changedInputs = [
            RevisionBinding(revisionID: RevisionID(rawValue: UUID()), contentHash: Fixture.hash),
            RevisionBinding(revisionID: Fixture.revision, contentHash: String(repeating: "b", count: 64))
        ]
        for changed in changedInputs {
            let stale = SignatureInvalidationWarning(request: warning.request, input: changed, action: warning.action)
            Fixture.enter(.edit, inspection: facts, consent: SignatureInvalidationConsent(acknowledging: stale), expecting: .fidelityRequiresReview)
        }
        let otherAction = SignatureInvalidationWarning(request: warning.request, input: warning.input, action: .annotate)
        Fixture.enter(.edit, inspection: facts, consent: SignatureInvalidationConsent(acknowledging: otherAction), expecting: .fidelityRequiresReview)
    }

    @Test func priorConsentDoesNotAuthorizeALaterOperation() throws {
        let warning = try #require(try PermissionAuthorizer.warning(for: .edit, request: Fixture.request,
            source: Fixture.source, inspection: Fixture.facts(signatures: .present)))
        let later = Fixture.makeRequest(operationID: UUID())
        let source = Fixture.makeSource(operationID: later.operationID)
        Fixture.enter(.edit, request: later, source: source, inspection: Fixture.facts(source: source, signatures: .present),
                      consent: SignatureInvalidationConsent(acknowledging: warning), expecting: .fidelityRequiresReview)
    }

    @Test func PDFOutputIntentCannotBypassWarningOrExactInputHash() throws {
        let request = Fixture.makeRequest(outputIntent: Fixture.output())
        let facts = Fixture.facts(signatures: .present)
        let warning = try #require(try PermissionAuthorizer.warning(for: .copy, request: request, source: Fixture.source, inspection: facts))
        Fixture.enter(.copy, request: request, inspection: facts, expecting: .fidelityRequiresReview)
        Fixture.enter(.copy, request: request, inspection: facts, consent: SignatureInvalidationConsent(acknowledging: warning), expecting: nil)
        let stale = Fixture.makeRequest(outputIntent: Fixture.output(hash: String(repeating: "b", count: 64)))
        Fixture.enter(.copy, request: stale, inspection: facts, expecting: .revisionConflict)
    }

    @Test func legacyReplacementConsentCannotServeAsSignatureConsent() {
        let legacy = ReplaceConsentReceipt(receiptID: UUID(), transactionID: UUID(), input: Fixture.source.revision,
            outputGrantID: UUID(), destination: OutputDestinationIdentity(selectedResourceIdentity: Data([1]), existingFileIdentity: nil),
            confirmedAt: Date(timeIntervalSince1970: 0))
        Fixture.enter(.edit, request: Fixture.makeRequest(consentReceipt: legacy),
                      inspection: Fixture.facts(signatures: .present), expecting: .permissionDenied)
    }

    @Test func consentCannotOverrideFlagsAuthenticationOrUnknownInspection() throws {
        let warning = try #require(try PermissionAuthorizer.warning(for: .edit, request: Fixture.request,
            source: Fixture.source, inspection: Fixture.facts(signatures: .present)))
        let consent = SignatureInvalidationConsent(acknowledging: warning)
        Fixture.enter(.edit, inspection: Fixture.facts(permissions: Fixture.permissions(denied: .edit), signatures: .unknown),
                      consent: consent, expecting: .permissionDenied)
        Fixture.enter(.edit, inspection: Fixture.facts(permissions: Fixture.permissions(encrypted: true), signatures: .present),
                      consent: consent, expecting: .authenticationFailed)
        Fixture.enter(.edit, inspection: Fixture.facts(permissions: Fixture.permissions(locked: true), signatures: .present),
                      consent: consent, expecting: .passwordRequired)
        Fixture.enter(.edit, inspection: Fixture.facts(signatures: .unknown), consent: consent, expecting: .verificationFailed)
        Fixture.enter(.edit, inspection: nil, consent: consent, expecting: .verificationFailed)
    }

    @Test func absentCertificateNeedsNoConsentAndVisibleMarkIsNotCertificateEvidence() throws {
        // Synthetic native-absence evidence can coexist with a visible annotation.
        // No appearance/mark Boolean is accepted as certificate-presence evidence.
        #expect(try PermissionAuthorizer.warning(for: .sign, request: Fixture.request,
            source: Fixture.source, inspection: Fixture.facts(signatures: .absent)) == nil)
        Fixture.enter(.sign, inspection: Fixture.facts(signatures: .absent), expecting: nil)
        Fixture.enter(.sign, inspection: Fixture.facts(signatures: .unknown), expecting: .verificationFailed)
        // Presence has no visual-mark prerequisite and makes no validity assertion.
        Fixture.enter(.sign, inspection: Fixture.facts(signatures: .present), expecting: .fidelityRequiresReview)
        #expect(SignatureInvalidationWarning.message == "This operation may invalidate existing certificate-based signatures. Signature validity has not been verified.")
    }

    @Test(arguments: PermissionAction.allCases)
    func missingOrUnknownFactsFailClosedForEveryAction(action: PermissionAction) {
        let permissions = Fixture.permissions(encrypted: true, role: .owner)
        Fixture.enter(action, inspection: nil, expecting: .verificationFailed)
        Fixture.enter(action, inspection: Fixture.facts(permissions: permissions, signatures: .unknown), expecting: .verificationFailed)
    }

    @Test func certificateConsentIsNotAGeneralReadOrUnsignedGrant() throws {
        let warning = try #require(try PermissionAuthorizer.warning(for: .edit, request: Fixture.request,
            source: Fixture.source, inspection: Fixture.facts(signatures: .present)))
        let consent = SignatureInvalidationConsent(acknowledging: warning)
        Fixture.enter(.edit, inspection: Fixture.facts(), consent: consent, expecting: .permissionDenied)
        Fixture.enter(.copy, inspection: Fixture.facts(signatures: .present), consent: consent, expecting: .permissionDenied)
        Fixture.enter(.print, inspection: Fixture.facts(signatures: .present), consent: consent, expecting: .permissionDenied)
    }

    @Test func mismatchedSourceAndInspectionBindingsRefuseBeforeEntry() {
        for source in [Fixture.makeSource(operationID: UUID()),
                       Fixture.makeSource(sessionID: SessionID(rawValue: UUID())),
                       Fixture.makeSource(revisionID: RevisionID(rawValue: UUID()))] {
            Fixture.enter(.edit, source: source, inspection: Fixture.facts(source: source), expecting: .revisionConflict)
        }
        let different = Fixture.makeSource(hash: String(repeating: "b", count: 64))
        Fixture.enter(.edit, inspection: Fixture.facts(source: different), expecting: .verificationFailed)
        let changed = Fixture.makeSource(identityHash: String(repeating: "b", count: 64))
        Fixture.enter(.edit, source: changed, inspection: Fixture.facts(source: changed), expecting: .sourceChanged)
    }

    @Test func malformedSourceAndRequestAreRefusedBeforeEntry() {
        for source in [Fixture.makeSource(hash: "not-a-hash"), Fixture.makeSource(identityHash: "invalid"),
                       Fixture.makeSource(resourceID: Data()), Fixture.makeSource(byteCount: 0)] {
            Fixture.enter(.edit, source: source, inspection: Fixture.facts(source: source), expecting: .unsupportedContent)
        }
        let empty = Fixture.makeRequest(command: .extractPages(range: OrderedPageRange(pageIDs: [])))
        Fixture.enter(.extract, request: empty, inspection: Fixture.facts(), expecting: .unsupportedContent)
        let extra = Fixture.makeRequest(additionalSources: [OperationSourceBinding(sessionID: SessionID(rawValue: UUID()), revisionID: Fixture.revision)])
        Fixture.enter(.edit, request: extra, inspection: Fixture.facts(), expecting: .unsupportedContent)
    }

    @Test func denialExposesOnlyTheStableCanonicalErrorCode() throws {
        let error = try #require(Fixture.enter(.edit, inspection: nil, expecting: .verificationFailed))
        #expect(String(data: try JSONEncoder().encode(error), encoding: .utf8) == "{\"code\":\"verificationFailed\"}")
    }
}

private nonisolated enum Fixture {
    static let operation = UUID(), key = UUID()
    static let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
    static let page = PageID(rawValue: UUID())
    static let hash = String(repeating: "a", count: 64)
    static let request = makeRequest(), source = makeSource()

    static func makeRequest(operationID: UUID = Fixture.operation, sessionID: SessionID = Fixture.session,
        revisionID: RevisionID = Fixture.revision, command: DocumentCommand? = nil, idempotencyKey: UUID = Fixture.key,
        additionalSources: [OperationSourceBinding] = [], consentReceipt: ReplaceConsentReceipt? = nil,
        outputIntent: OutputTransaction? = nil) -> OperationRequest {
        OperationRequest(operationID: operationID, sessionID: sessionID, expectedRevisionID: revisionID,
            command: command ?? .inspectSelection(token: SelectionToken(sessionID: sessionID, revisionID: revisionID,
                pageID: page, engineObjectLocator: "synthetic", boundingQuads: [], contentFingerprint: hash)),
            idempotencyKey: idempotencyKey, additionalSources: additionalSources, consentReceipt: consentReceipt, outputIntent: outputIntent)
    }

    static func makeSource(operationID: UUID = Fixture.operation, sessionID: SessionID = Fixture.session,
        revisionID: RevisionID = Fixture.revision, hash: String = Fixture.hash, identityHash: String? = nil,
        resourceID: Data = Data(repeating: 1, count: 16), byteCount: Int64 = 1) -> WorkerSourceDescriptor {
        WorkerSourceDescriptor(operationID: operationID, sessionID: sessionID,
            revision: RevisionBinding(revisionID: revisionID, contentHash: hash),
            identity: SourceIdentity(resourceIdentifier: resourceID, contentHash: identityHash ?? hash), byteCount: byteCount)
    }

    static func output(hash: String = Fixture.hash) -> OutputTransaction {
        OutputTransaction(schemaVersion: 1, transactionID: UUID(),
            input: RevisionBinding(revisionID: revision, contentHash: hash), outputGrantID: UUID(), intent: .newCopy,
            destination: OutputDestinationIdentity(selectedResourceIdentity: Data([1]), existingFileIdentity: nil),
            collisionPolicy: .rejectExisting, consentReceipt: nil, stage: nil, expectedFormat: .pdf,
            verificationReport: nil, backupReference: nil, publicationState: .planned, publishedOutput: nil)
    }

    static func permissions(encrypted: Bool = false, locked: Bool = false, role: AuthenticatedRole = .none,
                            denied: PermissionAction? = nil) -> PermissionSnapshot {
        PermissionSnapshot(encrypted: encrypted, locked: locked, authenticatedRole: role,
            canCopy: denied != .copy && denied != .extract && denied != .convert,
            canEdit: denied != .edit, canAnnotate: denied != .annotate, canFill: denied != .fill,
            canSign: denied != .sign, canPrint: denied != .print)
    }

    static func facts(source: WorkerSourceDescriptor = Fixture.source, permissions: PermissionSnapshot = Fixture.permissions(),
                      signatures: CertificateSignaturePresence = .absent) -> PermissionInspection {
        PermissionInspection(source: source, permissions: permissions, certificateSignatures: signatures)
    }

    /// This counter is an injected service-entry boundary, never a native PDF service.
    @discardableResult static func enter(_ action: PermissionAction, request: OperationRequest = Fixture.request,
        source: WorkerSourceDescriptor = Fixture.source, inspection: PermissionInspection?,
        consent: SignatureInvalidationConsent? = nil, expecting expected: OperationErrorCode?) -> OperationError? {
        var serviceEntries = 0
        var refusal: OperationError?
        do {
            try PermissionAuthorizer.authorize(action, request: request, source: source, inspection: inspection, consent: consent)
            serviceEntries += 1
        } catch { refusal = error }
        #expect(refusal?.code == expected)
        #expect(serviceEntries == (expected == nil ? 1 : 0))
        return refusal
    }
}
