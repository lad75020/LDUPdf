import Foundation
import Testing
@testable import LDUPdf

@Suite("T075 security schema admission (not worker or publication evidence)")
nonisolated struct SecurityTests {
    @Test func protectAdmitsRevisionBoundIntentWithoutSerializingCredentials() throws {
        let wire = try T075SecurityWire()
        // Proposed T075 test contract: the command carries intent, not authority.
        // Password material and authenticated roles come from execution context.
        func protect(_ action: [String: Any], revision: RevisionID = T075SecurityWire.revision,
                     extra: [String: Any] = [:]) throws -> [String: Any] {
            var payload = extra
            payload["revisionID"] = try T075SecurityWire.object(revision)
            payload["command"] = action
            return ["protect": payload]
        }
        let add = ["apply": ["canCopy": false, "canEdit": false, "canAnnotate": false,
                             "canFill": true, "canSign": false, "canPrint": false]]
        guard try wire.admits(protect(add), name: "Protect.run apply") else { return }
        try wire.refuses(protect(add, revision: T075SecurityWire.otherRevision),
                         reason: "protection settings belong to a stale revision")
        try wire.refuses(protect(add, extra: ["ownerPassword": "SYNTHETIC-WIRE-ONLY-CANARY"]),
                         reason: "raw credentials must not enter the serialized request")
    }

    @Test func removeProtectionAdmitsIntentButNotCallerAssertedAuthority() throws {
        let wire = try T075SecurityWire()
        let removal: [String: Any] = ["revisionID": try T075SecurityWire.object(T075SecurityWire.revision),
                                      "command": ["remove": [String: Any]()]]
        guard try wire.admits(["protect": removal], name: "Protect.run remove") else { return }
        var forged = removal
        forged["authenticatedRole"] = "owner"
        try wire.refuses(["protect": forged], reason: "request cannot self-assert owner authority")
    }

    @Test func redactionApplyRequiresReviewedRevisionManifestAndLossConsent() throws {
        let wire = try T075SecurityWire()
        let manifestHash = String(repeating: "a", count: 64)
        let losses = ["searchableText", "vectorEditability", "forms", "links", "metadata"]
        func apply(revision: RevisionID = T075SecurityWire.revision,
                   consentHash: String? = nil, acknowledgedLosses: [String]? = nil,
                   includeConsent: Bool = true) throws -> [String: Any] {
            var payload: [String: Any] = ["revisionID": try T075SecurityWire.object(revision),
                                          "manifestSHA256": manifestHash]
            if includeConsent {
                payload["consent"] = ["manifestSHA256": consentHash ?? manifestHash,
                                      "acknowledgedLosses": acknowledgedLosses ?? losses,
                                      "originalsAndBackupsRemainUnsanitized": true] as [String: Any]
            }
            return ["redact": ["command": ["apply": payload]]]
        }

        guard try wire.admits(apply(), name: "Redact.apply") else { return }
        try wire.refuses(apply(revision: T075SecurityWire.otherRevision), reason: "reviewed revision differs from request")
        try wire.refuses(apply(consentHash: String(repeating: "b", count: 64)), reason: "consent refers to another manifest")
        try wire.refuses(apply(acknowledgedLosses: losses.filter { $0 != "metadata" }),
                         reason: "metadata loss not acknowledged")
        try wire.refuses(apply(includeConsent: false), reason: "no raster-loss consent")
    }

    @Test func sanitizeRequiresConsentForExactRevisionAndDataClasses() throws {
        let wire = try T075SecurityWire()
        let classes = ["metadata"]
        let expandedClasses = ["metadata", "attachments"]
        func sanitize(classes requestedClasses: [String]? = nil,
                      consentedClasses: [String]? = nil,
                      consentRevision: RevisionID = T075SecurityWire.revision,
                      acknowledgesIrreversibility: Bool = true) throws -> [String: Any] {
            ["sanitize": ["revisionID": try T075SecurityWire.object(T075SecurityWire.revision),
                          "classes": requestedClasses ?? classes,
                          "consent": ["revisionID": try T075SecurityWire.object(consentRevision),
                                      "classes": consentedClasses ?? classes,
                                      "acknowledgesIrreversibility": acknowledgesIrreversibility] as [String: Any]]]
        }

        guard try wire.admits(sanitize(), name: "Sanitize.run") else { return }
        try wire.refuses(sanitize(consentRevision: T075SecurityWire.otherRevision),
                         reason: "consent belongs to another revision")
        try wire.refuses(sanitize(acknowledgesIrreversibility: false), reason: "irreversibility not acknowledged")
        let expanded = try sanitize(classes: expandedClasses, consentedClasses: expandedClasses)
        guard try wire.admits(expanded, name: "Sanitize.run with both classes consented") else { return }
        try wire.refuses(sanitize(classes: expandedClasses), reason: "scope exceeds consent")
    }
}

private nonisolated struct T075SecurityWire {
    static let revision = RevisionID(rawValue: uuid(1))
    static let otherRevision = RevisionID(rawValue: uuid(2))
    private let envelope: [String: Any]

    init() throws {
        let page = PageID(rawValue: Self.uuid(5))
        let control = OperationRequest(operationID: Self.uuid(3), sessionID: SessionID(rawValue: Self.uuid(4)),
            expectedRevisionID: Self.revision, command: .extractPages(range: .init(pageIDs: [page])), idempotencyKey: Self.uuid(6))
        try control.validate()
        let encoded = try JSONEncoder().encode(control)
        try #require(JSONDecoder().decode(OperationRequest.self, from: encoded) == control)
        envelope = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    }

    static func object<Value: Encodable>(_ value: Value) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    func admits(_ command: [String: Any], name: String) throws -> Bool {
        let input = try bytes(replacingCommandWith: command)
        let decoded: OperationRequest
        do {
            decoded = try JSONDecoder().decode(OperationRequest.self, from: input)
            try decoded.validate()
        } catch {
            Issue.record("T075 schema-admission RED for \(name); no worker stage reached: \(error)")
            return false
        }
        try #require(Self.canonical(Self.object(decoded)) == input, "Preserve the command and envelope through decoding")
        return true
    }

    func refuses(_ command: [String: Any], reason: String) throws {
        let input = try bytes(replacingCommandWith: command)
        do {
            let decoded = try JSONDecoder().decode(OperationRequest.self, from: input)
            try decoded.validate()
            Issue.record("Unexpected T075 schema admission: \(reason)")
        } catch is DecodingError {} catch is OperationError {}
    }

    private func bytes(replacingCommandWith command: [String: Any]) throws -> Data {
        var request = envelope
        request["command"] = command
        return try Self.canonical(request)
    }

    private static func canonical(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: .sortedKeys)
    }

    private static func uuid(_ value: Int) -> UUID {
        UUID(uuidString: String(format: "75000000-0000-0000-0000-%012d", value))!
    }
}

@Suite("T075 protection authorization policy (synthetic facts; no Protect.run execution)")
nonisolated struct ProtectionAuthorizationPolicyTests {
    @Test func removalRejectsOwnerInspectionFromAnotherOperation() throws {
        let operationID = UUID(), sessionID = SessionID(rawValue: UUID())
        let revisionID = RevisionID(rawValue: UUID())
        let hash = String(repeating: "a", count: 64)
        let token = SelectionToken(sessionID: sessionID, revisionID: revisionID,
            pageID: PageID(rawValue: UUID()), engineObjectLocator: "synthetic",
            boundingQuads: [], contentFingerprint: hash)
        let request = OperationRequest(operationID: operationID, sessionID: sessionID,
            expectedRevisionID: revisionID, command: .inspectSelection(token: token), idempotencyKey: UUID())
        let revision = RevisionBinding(revisionID: revisionID, contentHash: hash)
        let identity = SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash)
        func descriptor(_ operationID: UUID) -> WorkerSourceDescriptor {
            WorkerSourceDescriptor(operationID: operationID, sessionID: sessionID,
                                   revision: revision, identity: identity, byteCount: 1)
        }
        let source = descriptor(operationID)
        let permissions = PermissionSnapshot(encrypted: true, locked: false, authenticatedRole: .owner,
            canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
        func authorize(using inspectedSource: WorkerSourceDescriptor) throws {
            let inspection = PermissionInspection(source: inspectedSource, permissions: permissions,
                                                  certificateSignatures: .absent)
            try PermissionAuthorizer.authorize(.removeProtection, request: request, source: source, inspection: inspection)
        }
        try authorize(using: source)
        #expect(throws: OperationError(code: .verificationFailed)) {
            try authorize(using: descriptor(UUID()))
        }
    }

    @Test func removalRequiresApplicableAuthorizationForProtectedSource() throws {
        let operationID = UUID()
        let sessionID = SessionID(rawValue: UUID())
        let revisionID = RevisionID(rawValue: UUID())
        let hash = String(repeating: "a", count: 64)
        let selection = SelectionToken(sessionID: sessionID, revisionID: revisionID,
            pageID: PageID(rawValue: UUID()), engineObjectLocator: "synthetic",
            boundingQuads: [], contentFingerprint: hash)
        let request = OperationRequest(operationID: operationID, sessionID: sessionID,
            expectedRevisionID: revisionID, command: .inspectSelection(token: selection), idempotencyKey: UUID())
        let source = WorkerSourceDescriptor(operationID: operationID, sessionID: sessionID,
            revision: RevisionBinding(revisionID: revisionID, contentHash: hash),
            identity: SourceIdentity(resourceIdentifier: Data(repeating: 1, count: 16), contentHash: hash),
            byteCount: 1)

        func authorize(role: AuthenticatedRole, locked: Bool = false) throws {
            let permissions = PermissionSnapshot(encrypted: true, locked: locked, authenticatedRole: role,
                canCopy: true, canEdit: true, canAnnotate: true, canFill: true, canSign: true, canPrint: true)
            let inspection = PermissionInspection(source: source, permissions: permissions, certificateSignatures: .absent)
            try PermissionAuthorizer.authorize(.removeProtection, request: request, source: source, inspection: inspection)
        }

        try authorize(role: .owner)
        #expect(throws: OperationError(code: .permissionDenied)) { try authorize(role: .user) }
        #expect(throws: OperationError(code: .authenticationFailed)) { try authorize(role: .none) }
        #expect(throws: OperationError(code: .passwordRequired)) { try authorize(role: .none, locked: true) }
    }
}
