import Foundation

// Raw memberwise initializers remain carriers. Decoding and explicit validation admit
// metadata only; file access, physical confinement and verification run downstream.

nonisolated struct PrivateRelativePath: Codable, Sendable, Equatable {
    let rawValue: String

    func validate() throws(OperationError) {
        let components = rawValue.split(separator: "/", omittingEmptySubsequences: false)
        guard !rawValue.isEmpty, !rawValue.contains("\\"), !rawValue.contains("\u{0000}"),
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              components.first?.contains(":") == false else {
            throw OperationError(code: .unsupportedContent)
        }
    }
}

/// Opaque resource identity and SHA-256, with no resolved URL or file-system path.
nonisolated struct SourceIdentity: Codable, Sendable, Equatable {
    let resourceIdentifier: Data
    let contentHash: String

    func validate() throws(OperationError) {
        guard !resourceIdentifier.isEmpty else { throw OperationError(code: .unsupportedContent) }
        try FoundationValueAdmission.hash(contentHash)
    }
}

nonisolated enum VerificationState: String, Codable, Sendable {
    case pending, verified, failed
}

/// Immutable metadata for private PDF bytes; no document bytes travel in this value.
nonisolated struct DocumentRevision: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let revisionID: RevisionID
    let parentRevisionID: RevisionID?
    let contentHash: String
    let privateRelativePath: PrivateRelativePath
    let byteCount: Int64
    let pageManifest: PageManifest
    let createdAt: Date
    let triggeringOperationID: UUID
    let verificationState: VerificationState

    func validate() throws(OperationError) {
        try FoundationValueAdmission.version(schemaVersion, current: Self.currentSchemaVersion)
        try FoundationValueAdmission.hash(contentHash)
        try privateRelativePath.validate()
        guard byteCount > 0, parentRevisionID != revisionID, !pageManifest.pageIDs.isEmpty else {
            throw OperationError(code: .unsupportedContent)
        }
        _ = try pageManifest.validated()
        try FoundationValueAdmission.date(createdAt)
    }
}

nonisolated enum DocumentSourceState: String, Codable, Sendable {
    case source, newBlank
}

nonisolated enum DocumentLockState: String, Codable, Sendable {
    case unlocked, locked
}

nonisolated enum DocumentRecoveryState: String, Codable, Sendable {
    case none, available, required
}

/// The revision catalog makes persisted references and page order checkable on decode.
/// A new blank session can precede its first PDF revision; an imported session cannot.
nonisolated struct DocumentSession: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let sessionID: SessionID
    let sourceState: DocumentSourceState
    let sourceGrantID: UUID?
    let sourceIdentity: SourceIdentity?
    let importedRevisionID: RevisionID?
    let currentRevisionID: RevisionID?
    let savedOutputRevisionID: RevisionID?
    let revisions: [DocumentRevision]
    let pageIDs: [PageID]
    let titleForUI: String
    let dirty: Bool
    let lockState: DocumentLockState
    let permissionSnapshot: PermissionSnapshot
    let recoveryState: DocumentRecoveryState

    func validate() throws(OperationError) {
        try FoundationValueAdmission.version(schemaVersion, current: Self.currentSchemaVersion)
        var catalog: [RevisionID: DocumentRevision] = [:]
        for revision in revisions {
            try revision.validate()
            guard catalog.updateValue(revision, forKey: revision.revisionID) == nil else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        // Each ID is resolved once. Both the active chain and completed set are
        // bounded by the catalog; ancestry never consumes the Swift call stack.
        var completed = Set<RevisionID>()
        for revision in revisions {
            var chain = Set<RevisionID>()
            var cursor: RevisionID? = revision.revisionID
            while let id = cursor, !completed.contains(id) {
                guard chain.insert(id).inserted, chain.count <= catalog.count,
                      let ancestor = catalog[id] else {
                    throw OperationError(code: .unsupportedContent)
                }
                cursor = ancestor.parentRevisionID
            }
            completed.formUnion(chain)
        }
        // One session owns one revision tree. An imported root cannot be replaced
        // by an unrelated, individually valid catalog entry, even with equal pages.
        let roots = revisions.filter { $0.parentRevisionID == nil }.map(\.revisionID)
        guard roots.count <= 1 else { throw OperationError(code: .unsupportedContent) }
        if sourceState == .source {
            guard roots.first == importedRevisionID, importedRevisionID != nil else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        for id in [importedRevisionID, currentRevisionID, savedOutputRevisionID].compactMap({ $0 }) {
            guard catalog[id] != nil else { throw OperationError(code: .unsupportedContent) }
        }
        guard Set(pageIDs).count == pageIDs.count,
              (lockState == .locked) == permissionSnapshot.locked else {
            throw OperationError(code: .unsupportedContent)
        }
        if let currentRevisionID {
            guard pageIDs == catalog[currentRevisionID]?.pageManifest.pageIDs else {
                throw OperationError(code: .unsupportedContent)
            }
        } else {
            guard revisions.isEmpty, pageIDs.isEmpty, savedOutputRevisionID == nil else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        let expectedDirty: Bool
        switch sourceState {
        case .source:
            guard sourceGrantID != nil, let sourceIdentity, let importedRevisionID,
                  currentRevisionID != nil else { throw OperationError(code: .unsupportedContent) }
            try sourceIdentity.validate()
            guard sourceIdentity.contentHash == catalog[importedRevisionID]?.contentHash else {
                throw OperationError(code: .unsupportedContent)
            }
            expectedDirty = currentRevisionID != (savedOutputRevisionID ?? importedRevisionID)
        case .newBlank:
            guard sourceGrantID == nil, sourceIdentity == nil, importedRevisionID == nil else {
                throw OperationError(code: .unsupportedContent)
            }
            expectedDirty = savedOutputRevisionID == nil || currentRevisionID != savedOutputRevisionID
        }
        guard dirty == expectedDirty else { throw OperationError(code: .unsupportedContent) }
        guard revisions.allSatisfy({ $0.verificationState == .verified }) else {
            throw OperationError(code: .verificationFailed)
        }
    }
}

nonisolated enum FileGrantRole: String, Codable, Sendable {
    case sourceRead, outputWrite, folderWrite
}

nonisolated enum FileGrantExpiryPolicy: Codable, Sendable, Equatable {
    case operation
    case session
    case until(Date)

    func validate() throws(OperationError) {
        if case .until(let expiry) = self { try FoundationValueAdmission.date(expiry) }
    }
}

/// Bookmark bytes may persist. Resolved URLs and security-scope handles may not.
nonisolated struct FileGrant: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let grantID: UUID
    let role: FileGrantRole
    let bookmarkData: Data?
    let selectedResourceIdentity: Data
    let lastResolvedAt: Date?
    let stale: Bool
    let acquisitionCount: Int
    let expiryPolicy: FileGrantExpiryPolicy

    func validate() throws(OperationError) {
        try FoundationValueAdmission.version(schemaVersion, current: Self.currentSchemaVersion)
        guard !selectedResourceIdentity.isEmpty, acquisitionCount >= 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        if let lastResolvedAt { try FoundationValueAdmission.date(lastResolvedAt) }
        try expiryPolicy.validate()
    }

    func validate(at date: Date) throws(OperationError) {
        try validate()
        try FoundationValueAdmission.date(date)
        guard !stale else { throw OperationError(code: .accessRevoked) }
        if case .until(let expiry) = expiryPolicy, expiry <= date {
            throw OperationError(code: .accessRevoked)
        }
    }
}

nonisolated enum PreservationAspect: String, Codable, Sendable {
    case pageOrder, text, images, annotations, forms, links, metadata, permissions
}

nonisolated struct PreservationReport: Codable, Sendable, Equatable {
    let preserved: [PreservationAspect]
    let lost: [PreservationAspect]

    func validate() throws(OperationError) {
        let kept = Set(preserved)
        let removed = Set(lost)
        guard kept.count == preserved.count, removed.count == lost.count,
              kept.isDisjoint(with: removed) else { throw OperationError(code: .unsupportedContent) }
    }
}

/// Closed vocabulary; no user content, free diagnostic text, password, or raw path.
nonisolated enum DomainWarning: String, Codable, Sendable {
    case fidelityRequiresReview, unsupportedContentPreserved, signatureInvalidated
}

nonisolated struct EditDelta: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let baseRevisionID: RevisionID
    let newRevisionID: RevisionID
    let affectedPageIDs: [PageID]
    let affectedResourceIDs: [UUID]
    let undoRevisionID: RevisionID
    let preservationReport: PreservationReport
    let warnings: [DomainWarning]

    func validate() throws(OperationError) {
        try FoundationValueAdmission.version(schemaVersion, current: Self.currentSchemaVersion)
        guard newRevisionID != baseRevisionID, undoRevisionID == baseRevisionID,
              Set(affectedPageIDs).count == affectedPageIDs.count,
              Set(affectedResourceIDs).count == affectedResourceIDs.count else {
            throw OperationError(code: .unsupportedContent)
        }
        try preservationReport.validate()
        guard preservationReport.lost.isEmpty || warnings.contains(.fidelityRequiresReview) else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    func validate(in session: DocumentSession, producing revision: DocumentRevision) throws(OperationError) {
        try validate()
        try session.validate()
        try revision.validate()
        guard session.currentRevisionID == baseRevisionID, revision.revisionID == newRevisionID,
              revision.parentRevisionID == baseRevisionID,
              !session.revisions.contains(where: { $0.revisionID == newRevisionID }),
              let base = session.revisions.first(where: { $0.revisionID == undoRevisionID }) else {
            throw OperationError(code: .revisionConflict)
        }
        let pages = Set(base.pageManifest.pageIDs).union(revision.pageManifest.pageIDs)
        guard affectedPageIDs.allSatisfy({ pages.contains($0) }) else {
            throw OperationError(code: .revisionConflict)
        }
    }
}

// Shared, schema-specific value admission. These helpers consume Decoder's keyed
// containers directly; there is no arbitrary JSON tree, rewriting or re-encoding.
nonisolated enum FoundationValueAdmission {
    static func version(_ version: Int, current: Int) throws(OperationError) {
        guard version == current else { throw OperationError(code: .unsupportedFormat) }
    }

    static func hash(_ value: String) throws(OperationError) {
        guard value.utf8.count == 64, value.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { throw OperationError(code: .unsupportedContent) }
    }

    static func date(_ value: Date) throws(OperationError) {
        guard value.timeIntervalSinceReferenceDate.isFinite else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    static func container(_ decoder: any Decoder, keys: Set<String>) throws
        -> KeyedDecodingContainer<FoundationValueKey> {
        let container = try decoder.container(keyedBy: FoundationValueKey.self)
        try refuseUnknownKeys(container, allowed: keys)
        return container
    }

    static func refuseUnknownKeys(
        _ container: KeyedDecodingContainer<FoundationValueKey>, allowed: Set<String>
    ) throws {
        guard container.allKeys.allSatisfy({ allowed.contains($0.stringValue) }) else {
            // Do not copy the rejected key or value into a diagnostic payload.
            throw DecodingError.dataCorrupted(.init(codingPath: container.codingPath,
                debugDescription: "Unknown field in foundation value."))
        }
    }
}

nonisolated struct FoundationValueKey: CodingKey, Sendable {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

extension KeyedDecodingContainer where Key == FoundationValueKey {
    nonisolated func value<Value: Decodable>(_ type: Value.Type, _ key: String) throws -> Value {
        try decode(type, forKey: FoundationValueKey(key))
    }

    nonisolated func optional<Value: Decodable>(_ type: Value.Type, _ key: String) throws -> Value? {
        try decodeIfPresent(type, forKey: FoundationValueKey(key))
    }
}

// Local wire readers preserve existing core encodings while refusing extra keys.
// They do not change the admission behavior or declarations of the core types.
nonisolated struct FoundationUUIDPayload: Decodable, Sendable {
    let rawValue: UUID

    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["rawValue"])
        rawValue = try container.value(UUID.self, "rawValue")
    }
}

private nonisolated struct FoundationManifestPayload: Decodable, Sendable {
    let value: PageManifest

    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["pageIDs"])
        let ids = try container.value([FoundationUUIDPayload].self, "pageIDs")
        value = PageManifest(pageIDs: ids.map { PageID(rawValue: $0.rawValue) })
    }
}

private nonisolated struct FoundationPermissionPayload: Decodable, Sendable {
    let value: PermissionSnapshot

    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["encrypted", "locked",
            "authenticatedRole", "canCopy", "canEdit", "canAnnotate", "canFill", "canSign", "canPrint"])
        value = PermissionSnapshot(encrypted: try container.value(Bool.self, "encrypted"),
            locked: try container.value(Bool.self, "locked"),
            authenticatedRole: try container.value(AuthenticatedRole.self, "authenticatedRole"),
            canCopy: try container.value(Bool.self, "canCopy"), canEdit: try container.value(Bool.self, "canEdit"),
            canAnnotate: try container.value(Bool.self, "canAnnotate"), canFill: try container.value(Bool.self, "canFill"),
            canSign: try container.value(Bool.self, "canSign"), canPrint: try container.value(Bool.self, "canPrint"))
    }
}

// Decoding initializers live in extensions to preserve raw memberwise initializers.
extension PrivateRelativePath {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["rawValue"])
        self.init(rawValue: try container.value(String.self, "rawValue"))
        try validate()
    }
}

extension SourceIdentity {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["resourceIdentifier", "contentHash"])
        self.init(resourceIdentifier: try container.value(Data.self, "resourceIdentifier"),
            contentHash: try container.value(String.self, "contentHash"))
        try validate()
    }
}

extension DocumentRevision {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "revisionID",
            "parentRevisionID", "contentHash", "privateRelativePath", "byteCount", "pageManifest", "createdAt",
            "triggeringOperationID", "verificationState"])
        let version = try container.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: Self.currentSchemaVersion)
        self.init(schemaVersion: version,
            revisionID: RevisionID(rawValue: try container.value(FoundationUUIDPayload.self, "revisionID").rawValue),
            parentRevisionID: try container.optional(FoundationUUIDPayload.self, "parentRevisionID")
                .map { RevisionID(rawValue: $0.rawValue) },
            contentHash: try container.value(String.self, "contentHash"),
            privateRelativePath: try container.value(PrivateRelativePath.self, "privateRelativePath"),
            byteCount: try container.value(Int64.self, "byteCount"),
            pageManifest: try container.value(FoundationManifestPayload.self, "pageManifest").value,
            createdAt: try container.value(Date.self, "createdAt"),
            triggeringOperationID: try container.value(UUID.self, "triggeringOperationID"),
            verificationState: try container.value(VerificationState.self, "verificationState"))
        try validate()
    }
}

extension DocumentSession {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "sessionID",
            "sourceState", "sourceGrantID", "sourceIdentity", "importedRevisionID", "currentRevisionID",
            "savedOutputRevisionID", "revisions", "pageIDs", "titleForUI", "dirty", "lockState",
            "permissionSnapshot", "recoveryState"])
        let version = try container.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: Self.currentSchemaVersion)
        self.init(schemaVersion: version,
            sessionID: SessionID(rawValue: try container.value(FoundationUUIDPayload.self, "sessionID").rawValue),
            sourceState: try container.value(DocumentSourceState.self, "sourceState"),
            sourceGrantID: try container.optional(UUID.self, "sourceGrantID"),
            sourceIdentity: try container.optional(SourceIdentity.self, "sourceIdentity"),
            importedRevisionID: try container.optional(FoundationUUIDPayload.self, "importedRevisionID")
                .map { RevisionID(rawValue: $0.rawValue) },
            currentRevisionID: try container.optional(FoundationUUIDPayload.self, "currentRevisionID")
                .map { RevisionID(rawValue: $0.rawValue) },
            savedOutputRevisionID: try container.optional(FoundationUUIDPayload.self, "savedOutputRevisionID")
                .map { RevisionID(rawValue: $0.rawValue) },
            revisions: try container.value([DocumentRevision].self, "revisions"),
            pageIDs: try container.value([FoundationUUIDPayload].self, "pageIDs").map { PageID(rawValue: $0.rawValue) },
            titleForUI: try container.value(String.self, "titleForUI"), dirty: try container.value(Bool.self, "dirty"),
            lockState: try container.value(DocumentLockState.self, "lockState"),
            permissionSnapshot: try container.value(FoundationPermissionPayload.self, "permissionSnapshot").value,
            recoveryState: try container.value(DocumentRecoveryState.self, "recoveryState"))
        try validate()
    }
}

extension FileGrantExpiryPolicy {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["operation", "session", "until"])
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Expected one grant expiry policy."))
        }
        let payload = try container.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        switch key.stringValue {
        case "operation":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: [])
            self = .operation
        case "session":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: [])
            self = .session
        case "until":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["_0"])
            self = .until(try payload.value(Date.self, "_0"))
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Unknown grant expiry policy."))
        }
        try validate()
    }
}

extension FileGrant {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "grantID", "role",
            "bookmarkData", "selectedResourceIdentity", "lastResolvedAt", "stale", "acquisitionCount", "expiryPolicy"])
        let version = try container.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: Self.currentSchemaVersion)
        self.init(schemaVersion: version, grantID: try container.value(UUID.self, "grantID"),
            role: try container.value(FileGrantRole.self, "role"), bookmarkData: try container.optional(Data.self, "bookmarkData"),
            selectedResourceIdentity: try container.value(Data.self, "selectedResourceIdentity"),
            lastResolvedAt: try container.optional(Date.self, "lastResolvedAt"), stale: try container.value(Bool.self, "stale"),
            acquisitionCount: try container.value(Int.self, "acquisitionCount"),
            expiryPolicy: try container.value(FileGrantExpiryPolicy.self, "expiryPolicy"))
        try validate()
    }
}

extension PreservationReport {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["preserved", "lost"])
        self.init(preserved: try container.value([PreservationAspect].self, "preserved"),
            lost: try container.value([PreservationAspect].self, "lost"))
        try validate()
    }
}

extension EditDelta {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "baseRevisionID",
            "newRevisionID", "affectedPageIDs", "affectedResourceIDs", "undoRevisionID", "preservationReport", "warnings"])
        let version = try container.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: Self.currentSchemaVersion)
        self.init(schemaVersion: version,
            baseRevisionID: RevisionID(rawValue: try container.value(FoundationUUIDPayload.self, "baseRevisionID").rawValue),
            newRevisionID: RevisionID(rawValue: try container.value(FoundationUUIDPayload.self, "newRevisionID").rawValue),
            affectedPageIDs: try container.value([FoundationUUIDPayload].self, "affectedPageIDs").map { PageID(rawValue: $0.rawValue) },
            affectedResourceIDs: try container.value([UUID].self, "affectedResourceIDs"),
            undoRevisionID: RevisionID(rawValue: try container.value(FoundationUUIDPayload.self, "undoRevisionID").rawValue),
            preservationReport: try container.value(PreservationReport.self, "preservationReport"),
            warnings: try container.value([DomainWarning].self, "warnings"))
        try validate()
    }
}
