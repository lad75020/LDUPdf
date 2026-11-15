import Foundation

// Value admission only. Evidence and readback references are supplied by a trusted
// parent; these values never qualify a provider, inspect bytes or publish a file.

/// Foundation capability keys only; this does not expand DocumentCommand's story taxonomy.
nonisolated enum CapabilityOperation: String, Codable, Sendable {
    case open, edit, extractPages, inspectSelection, publish
}

nonisolated enum DocumentFormat: String, Codable, Sendable {
    case pdf
}

nonisolated enum CapabilityOperatingSystem: String, Codable, Sendable {
    case macOS
}

nonisolated enum CapabilityArchitecture: String, Codable, Sendable {
    case arm64
}

nonisolated enum CapabilityChannel: String, Codable, Sendable {
    case development, release
}

nonisolated struct CapabilityPlatform: Codable, Sendable, Equatable {
    let operatingSystem: CapabilityOperatingSystem
    let majorVersion: Int
    let minorVersion: Int
    let architecture: CapabilityArchitecture
    let channel: CapabilityChannel

    func validate() throws(OperationError) {
        guard majorVersion > 0, minorVersion >= 0 else { throw OperationError(code: .unsupportedContent) }
    }
}

nonisolated enum CapabilityProvider: String, Codable, Sendable {
    case pdfium, pdfKit, vision
}

nonisolated struct ProviderVersion: Codable, Sendable, Equatable {
    let major: Int
    let minor: Int
    let patch: Int

    func validate() throws(OperationError) {
        guard major >= 0, minor >= 0, patch >= 0 else { throw OperationError(code: .unsupportedContent) }
    }
}

nonisolated enum QualificationState: String, Codable, Sendable {
    case unqualified, qualified, failed
}

nonisolated enum CapabilityStatus: String, Codable, Sendable {
    case ready, unsupported, unavailable
}

nonisolated enum CapabilityReason: String, Codable, Sendable {
    case providerUnqualified, providerUnavailable, unsupportedFormat, unsupportedContent, fidelityRequiresReview

    var errorCode: OperationErrorCode {
        switch self {
        case .providerUnqualified: .providerUnqualified
        case .providerUnavailable: .providerUnavailable
        case .unsupportedFormat: .unsupportedFormat
        case .unsupportedContent: .unsupportedContent
        case .fidelityRequiresReview: .fidelityRequiresReview
        }
    }
}

nonisolated enum FidelityLimitation: String, Codable, Sendable {
    case fontSubstitution, unsupportedAnnotations, rasterizedContent
}

/// Evidence is bound to the exact capability tuple; its existence is not certification.
nonisolated struct QualificationEvidenceReference: Codable, Sendable, Equatable {
    let evidenceID: UUID
    let privateRelativePath: PrivateRelativePath
    let operation: CapabilityOperation
    let format: DocumentFormat
    let platform: CapabilityPlatform
    let provider: CapabilityProvider
    let providerVersion: ProviderVersion

    func validate() throws(OperationError) {
        try privateRelativePath.validate()
        try platform.validate()
        try providerVersion.validate()
    }
}

nonisolated struct Capability: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let operation: CapabilityOperation
    let format: DocumentFormat
    let platform: CapabilityPlatform
    let provider: CapabilityProvider
    let providerVersion: ProviderVersion
    let qualificationState: QualificationState
    let status: CapabilityStatus
    let reason: CapabilityReason?
    let fidelityLimitations: [FidelityLimitation]
    let certificationEvidence: QualificationEvidenceReference?

    func validate() throws(OperationError) {
        try FoundationValueAdmission.version(schemaVersion, current: Self.currentSchemaVersion)
        try platform.validate()
        try providerVersion.validate()
        if let evidence = certificationEvidence {
            try evidence.validate()
            guard evidence.operation == operation, evidence.format == format, evidence.platform == platform,
                  evidence.provider == provider, evidence.providerVersion == providerVersion else {
                throw OperationError(code: .providerUnqualified)
            }
        }
        if status == .ready {
            guard qualificationState == .qualified, certificationEvidence != nil else {
                throw OperationError(code: .providerUnqualified)
            }
            if let reason { throw OperationError(code: reason.errorCode) }
            guard fidelityLimitations.isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
        }
    }

    func requireReady() throws(OperationError) {
        try validate()
        guard qualificationState == .qualified else { throw OperationError(code: .providerUnqualified) }
        if let reason { throw OperationError(code: reason.errorCode) }
        guard fidelityLimitations.isEmpty else { throw OperationError(code: .fidelityRequiresReview) }
        switch status {
        case .ready: return
        case .unsupported: throw OperationError(code: .unsupportedContent)
        case .unavailable: throw OperationError(code: .providerUnavailable)
        }
    }
}

nonisolated struct RevisionBinding: Codable, Sendable, Equatable {
    let revisionID: RevisionID
    let contentHash: String

    func validate() throws(OperationError) { try FoundationValueAdmission.hash(contentHash) }
}

/// Opaque selected destination identity; alias detection compares existing file identity.
nonisolated struct OutputDestinationIdentity: Codable, Sendable, Equatable {
    let selectedResourceIdentity: Data
    let existingFileIdentity: SourceIdentity?

    func validate() throws(OperationError) {
        guard !selectedResourceIdentity.isEmpty else { throw OperationError(code: .unsupportedContent) }
        try existingFileIdentity?.validate()
    }
}

nonisolated enum OutputIntent: String, Codable, Sendable {
    case newCopy, confirmedReplace
}

nonisolated enum OutputCollisionPolicy: String, Codable, Sendable {
    case rejectExisting, replaceConfirmed
}

nonisolated struct ReplaceConsentReceipt: Codable, Sendable, Equatable {
    let receiptID: UUID
    let transactionID: UUID
    let input: RevisionBinding
    let outputGrantID: UUID
    let destination: OutputDestinationIdentity
    let confirmedAt: Date

    func validate() throws(OperationError) {
        try input.validate()
        try destination.validate()
        try FoundationValueAdmission.date(confirmedAt)
    }
}

nonisolated struct PrivateArtifactReference: Codable, Sendable, Equatable {
    let artifactID: UUID
    let privateRelativePath: PrivateRelativePath
    let contentHash: String
    let byteCount: Int64

    func validate() throws(OperationError) {
        try privateRelativePath.validate()
        try FoundationValueAdmission.hash(contentHash)
        guard byteCount > 0 else { throw OperationError(code: .unsupportedContent) }
    }
}

nonisolated struct OutputVerificationReport: Codable, Sendable, Equatable {
    let artifactID: UUID
    let contentHash: String
    let format: DocumentFormat
    let state: VerificationState
    let independentEvidence: PrivateRelativePath

    func validate() throws(OperationError) {
        try FoundationValueAdmission.hash(contentHash)
        try independentEvidence.validate()
    }
}

nonisolated struct PublishedOutputReference: Codable, Sendable, Equatable {
    let outputID: UUID
    let selectedResourceIdentity: Data
    let contentHash: String

    func validate() throws(OperationError) {
        guard !selectedResourceIdentity.isEmpty else { throw OperationError(code: .unsupportedContent) }
        try FoundationValueAdmission.hash(contentHash)
    }
}

nonisolated enum PublicationState: String, Codable, Sendable {
    case planned, staging, validating, readyToPublish, publishing, committed
    case failed, cancelled, recoveryRequired
}

nonisolated struct OutputTransaction: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let transactionID: UUID
    let input: RevisionBinding
    let outputGrantID: UUID
    let intent: OutputIntent
    let destination: OutputDestinationIdentity
    let collisionPolicy: OutputCollisionPolicy
    let consentReceipt: ReplaceConsentReceipt?
    let stage: PrivateArtifactReference?
    let expectedFormat: DocumentFormat
    let verificationReport: OutputVerificationReport?
    let backupReference: PrivateArtifactReference?
    let publicationState: PublicationState
    let publishedOutput: PublishedOutputReference?

    func validate() throws(OperationError) {
        try FoundationValueAdmission.version(schemaVersion, current: Self.currentSchemaVersion)
        try input.validate()
        try destination.validate()
        try consentReceipt?.validate()
        try stage?.validate()
        try verificationReport?.validate()
        try backupReference?.validate()
        try publishedOutput?.validate()
        if publishedOutput != nil,
           ![PublicationState.publishing, .committed, .recoveryRequired].contains(publicationState) {
            throw OperationError(code: .recoveryRequired)
        }
        switch intent {
        case .newCopy:
            guard collisionPolicy == .rejectExisting, consentReceipt == nil else {
                throw OperationError(code: .unsupportedContent)
            }
            guard destination.existingFileIdentity == nil else { throw OperationError(code: .nameCollision) }
        case .confirmedReplace:
            guard collisionPolicy == .replaceConfirmed, destination.existingFileIdentity != nil,
                  let consentReceipt, consentReceipt.transactionID == transactionID,
                  consentReceipt.input == input, consentReceipt.outputGrantID == outputGrantID,
                  consentReceipt.destination == destination else {
                throw OperationError(code: .permissionDenied)
            }
        }
        if let report = verificationReport {
            guard let stage, report.artifactID == stage.artifactID,
                  report.contentHash == stage.contentHash, report.format == expectedFormat else {
                throw OperationError(code: .verificationFailed)
            }
        }
        if let stage, let backupReference {
            guard stage.artifactID != backupReference.artifactID,
                  stage.privateRelativePath != backupReference.privateRelativePath else {
                throw OperationError(code: .verificationFailed)
            }
        }
        switch publicationState {
        case .readyToPublish: try requireVerifiedStage()
        case .publishing:
            try requireVerifiedStage()
            try requireReplacementBackup()
        case .committed:
            try requireVerifiedStage()
            try requireReplacementBackup()
            try requireBoundReadback()
        case .planned, .staging, .validating, .failed, .cancelled, .recoveryRequired: break
        }
    }

    func validate(
        inputRevision: DocumentRevision, outputGrant: FileGrant, sourceIdentity: SourceIdentity?,
        observedDestination: OutputDestinationIdentity
    ) throws(OperationError) {
        try validate()
        try inputRevision.validate()
        guard input.revisionID == inputRevision.revisionID, input.contentHash == inputRevision.contentHash else {
            throw OperationError(code: .revisionConflict)
        }
        guard inputRevision.verificationState == .verified else { throw OperationError(code: .verificationFailed) }
        try outputGrant.validate()
        guard outputGrant.grantID == outputGrantID,
              outputGrant.role == .outputWrite || outputGrant.role == .folderWrite,
              outputGrant.selectedResourceIdentity == destination.selectedResourceIdentity else {
            throw OperationError(code: .permissionDenied)
        }
        // Time-specific expiry admission uses FileGrant.validate(at:) downstream.
        guard !outputGrant.stale else { throw OperationError(code: .accessRevoked) }
        try sourceIdentity?.validate()
        try observedDestination.validate()
        switch intent {
        case .newCopy:
            // All existing resources collide, including source aliases. Equal content
            // hashes alone never identify a file or authorize replacement.
            guard observedDestination.existingFileIdentity == nil else {
                throw OperationError(code: .nameCollision)
            }
            guard observedDestination.selectedResourceIdentity == destination.selectedResourceIdentity else {
                throw OperationError(code: .permissionDenied)
            }
        case .confirmedReplace:
            guard observedDestination == destination else { throw OperationError(code: .sourceChanged) }
        }
    }

    func transition(to state: PublicationState) throws(OperationError) -> OutputTransaction {
        // Determine the edge first, so malformed terminal/uncertain carriers can
        // never become a retry by virtue of missing publication evidence.
        switch publicationState {
        case .committed, .recoveryRequired: throw OperationError(code: .recoveryRequired)
        case .failed, .cancelled: throw OperationError(code: .unsupportedContent)
        case .publishing:
            guard state == .committed || state == .recoveryRequired else {
                throw OperationError(code: .recoveryRequired)
            }
            if state == .committed { try requireBoundReadback() }
        case .planned, .staging, .validating, .readyToPublish:
            let next: PublicationState
            switch publicationState {
            case .planned: next = .staging
            case .staging: next = .validating
            case .validating: next = .readyToPublish
            case .readyToPublish: next = .publishing
            default: throw OperationError(code: .unsupportedContent)
            }
            guard state == next || state == .failed || state == .cancelled else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        try validate()
        let result = OutputTransaction(schemaVersion: schemaVersion, transactionID: transactionID,
            input: input, outputGrantID: outputGrantID, intent: intent, destination: destination,
            collisionPolicy: collisionPolicy, consentReceipt: consentReceipt, stage: stage,
            expectedFormat: expectedFormat, verificationReport: verificationReport, backupReference: backupReference,
            publicationState: state, publishedOutput: publishedOutput)
        try result.validate()
        return result
    }

    private func requireVerifiedStage() throws(OperationError) {
        guard let stage, let report = verificationReport, report.state == .verified,
              report.artifactID == stage.artifactID, report.contentHash == stage.contentHash,
              report.format == expectedFormat else { throw OperationError(code: .verificationFailed) }
    }

    private func requireReplacementBackup() throws(OperationError) {
        guard intent == .confirmedReplace else { return }
        guard let old = destination.existingFileIdentity, let backupReference,
              backupReference.contentHash == old.contentHash else {
            throw OperationError(code: .verificationFailed)
        }
    }

    private func requireBoundReadback() throws(OperationError) {
        guard let stage, let publishedOutput, publishedOutput.contentHash == stage.contentHash,
              publishedOutput.selectedResourceIdentity == destination.selectedResourceIdentity else {
            throw OperationError(code: .recoveryRequired)
        }
    }
}

nonisolated enum RecoveryArtifactRole: String, Codable, Sendable {
    case stage, backup, verificationEvidence
}

nonisolated struct RecoveryArtifactReference: Codable, Sendable, Equatable {
    let role: RecoveryArtifactRole
    let artifact: PrivateArtifactReference

    func validate() throws(OperationError) { try artifact.validate() }
}

/// Metadata only. Physical confinement, private storage and readback belong downstream.
nonisolated struct RecoveryRecord: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let transactionID: UUID
    let revisionID: RevisionID
    let phase: PublicationState
    let artifacts: [RecoveryArtifactReference]
    let committedOutput: PublishedOutputReference?

    func validate() throws(OperationError) {
        try FoundationValueAdmission.version(schemaVersion, current: Self.currentSchemaVersion)
        var ids = Set<UUID>()
        var paths = Set<String>()
        for reference in artifacts {
            try reference.validate()
            guard ids.insert(reference.artifact.artifactID).inserted,
                  paths.insert(reference.artifact.privateRelativePath.rawValue).inserted else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        try committedOutput?.validate()
        if committedOutput != nil,
           ![PublicationState.publishing, .committed, .recoveryRequired].contains(phase) {
            throw OperationError(code: .recoveryRequired)
        }
    }

    func requireUnambiguousOutcome() throws(OperationError) {
        try validate()
        switch phase {
        case .publishing, .recoveryRequired: throw OperationError(code: .recoveryRequired)
        case .committed:
            // The retained reference is an observation supplied by the trusted
            // parent. This checks its metadata binding; it does no file readback.
            let stages = artifacts.filter { $0.role == .stage }
            guard stages.count == 1, let stage = stages.first, let committedOutput,
                  stage.artifact.contentHash == committedOutput.contentHash else {
                throw OperationError(code: .recoveryRequired)
            }
        case .planned, .staging, .validating, .readyToPublish, .failed, .cancelled: break
        }
    }
}

// Extension initializers retain all raw memberwise initializers and synthesized
// encoding. Every nested foundation payload refuses unknown fields on admission.
extension CapabilityPlatform {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["operatingSystem", "majorVersion",
            "minorVersion", "architecture", "channel"])
        self.init(operatingSystem: try container.value(CapabilityOperatingSystem.self, "operatingSystem"),
            majorVersion: try container.value(Int.self, "majorVersion"), minorVersion: try container.value(Int.self, "minorVersion"),
            architecture: try container.value(CapabilityArchitecture.self, "architecture"),
            channel: try container.value(CapabilityChannel.self, "channel"))
        try validate()
    }
}

extension ProviderVersion {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["major", "minor", "patch"])
        self.init(major: try container.value(Int.self, "major"), minor: try container.value(Int.self, "minor"),
            patch: try container.value(Int.self, "patch"))
        try validate()
    }
}

extension QualificationEvidenceReference {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["evidenceID", "privateRelativePath",
            "operation", "format", "platform", "provider", "providerVersion"])
        self.init(evidenceID: try container.value(UUID.self, "evidenceID"),
            privateRelativePath: try container.value(PrivateRelativePath.self, "privateRelativePath"),
            operation: try container.value(CapabilityOperation.self, "operation"), format: try container.value(DocumentFormat.self, "format"),
            platform: try container.value(CapabilityPlatform.self, "platform"),
            provider: try container.value(CapabilityProvider.self, "provider"),
            providerVersion: try container.value(ProviderVersion.self, "providerVersion"))
        try validate()
    }
}

extension Capability {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "operation", "format",
            "platform", "provider", "providerVersion", "qualificationState", "status", "reason", "fidelityLimitations",
            "certificationEvidence"])
        let version = try container.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: Self.currentSchemaVersion)
        self.init(schemaVersion: version, operation: try container.value(CapabilityOperation.self, "operation"),
            format: try container.value(DocumentFormat.self, "format"), platform: try container.value(CapabilityPlatform.self, "platform"),
            provider: try container.value(CapabilityProvider.self, "provider"),
            providerVersion: try container.value(ProviderVersion.self, "providerVersion"),
            qualificationState: try container.value(QualificationState.self, "qualificationState"),
            status: try container.value(CapabilityStatus.self, "status"), reason: try container.optional(CapabilityReason.self, "reason"),
            fidelityLimitations: try container.value([FidelityLimitation].self, "fidelityLimitations"),
            certificationEvidence: try container.optional(QualificationEvidenceReference.self, "certificationEvidence"))
        try validate()
    }
}

extension RevisionBinding {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["revisionID", "contentHash"])
        self.init(revisionID: RevisionID(rawValue: try container.value(FoundationUUIDPayload.self, "revisionID").rawValue),
            contentHash: try container.value(String.self, "contentHash"))
        try validate()
    }
}

extension OutputDestinationIdentity {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["selectedResourceIdentity", "existingFileIdentity"])
        self.init(selectedResourceIdentity: try container.value(Data.self, "selectedResourceIdentity"),
            existingFileIdentity: try container.optional(SourceIdentity.self, "existingFileIdentity"))
        try validate()
    }
}

extension ReplaceConsentReceipt {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["receiptID", "transactionID", "input",
            "outputGrantID", "destination", "confirmedAt"])
        self.init(receiptID: try container.value(UUID.self, "receiptID"), transactionID: try container.value(UUID.self, "transactionID"),
            input: try container.value(RevisionBinding.self, "input"), outputGrantID: try container.value(UUID.self, "outputGrantID"),
            destination: try container.value(OutputDestinationIdentity.self, "destination"),
            confirmedAt: try container.value(Date.self, "confirmedAt"))
        try validate()
    }
}

extension PrivateArtifactReference {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["artifactID", "privateRelativePath", "contentHash", "byteCount"])
        self.init(artifactID: try container.value(UUID.self, "artifactID"),
            privateRelativePath: try container.value(PrivateRelativePath.self, "privateRelativePath"),
            contentHash: try container.value(String.self, "contentHash"), byteCount: try container.value(Int64.self, "byteCount"))
        try validate()
    }
}

extension OutputVerificationReport {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["artifactID", "contentHash", "format", "state", "independentEvidence"])
        self.init(artifactID: try container.value(UUID.self, "artifactID"), contentHash: try container.value(String.self, "contentHash"),
            format: try container.value(DocumentFormat.self, "format"), state: try container.value(VerificationState.self, "state"),
            independentEvidence: try container.value(PrivateRelativePath.self, "independentEvidence"))
        try validate()
    }
}

extension PublishedOutputReference {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["outputID", "selectedResourceIdentity", "contentHash"])
        self.init(outputID: try container.value(UUID.self, "outputID"),
            selectedResourceIdentity: try container.value(Data.self, "selectedResourceIdentity"),
            contentHash: try container.value(String.self, "contentHash"))
        try validate()
    }
}

extension OutputTransaction {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "transactionID", "input",
            "outputGrantID", "intent", "destination", "collisionPolicy", "consentReceipt", "stage", "expectedFormat",
            "verificationReport", "backupReference", "publicationState", "publishedOutput"])
        let version = try container.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: Self.currentSchemaVersion)
        self.init(schemaVersion: version, transactionID: try container.value(UUID.self, "transactionID"),
            input: try container.value(RevisionBinding.self, "input"), outputGrantID: try container.value(UUID.self, "outputGrantID"),
            intent: try container.value(OutputIntent.self, "intent"), destination: try container.value(OutputDestinationIdentity.self, "destination"),
            collisionPolicy: try container.value(OutputCollisionPolicy.self, "collisionPolicy"),
            consentReceipt: try container.optional(ReplaceConsentReceipt.self, "consentReceipt"),
            stage: try container.optional(PrivateArtifactReference.self, "stage"), expectedFormat: try container.value(DocumentFormat.self, "expectedFormat"),
            verificationReport: try container.optional(OutputVerificationReport.self, "verificationReport"),
            backupReference: try container.optional(PrivateArtifactReference.self, "backupReference"),
            publicationState: try container.value(PublicationState.self, "publicationState"),
            publishedOutput: try container.optional(PublishedOutputReference.self, "publishedOutput"))
        try validate()
    }
}

extension RecoveryArtifactReference {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["role", "artifact"])
        self.init(role: try container.value(RecoveryArtifactRole.self, "role"),
            artifact: try container.value(PrivateArtifactReference.self, "artifact"))
        try validate()
    }
}

extension RecoveryRecord {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "transactionID", "revisionID",
            "phase", "artifacts", "committedOutput"])
        let version = try container.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: Self.currentSchemaVersion)
        self.init(schemaVersion: version, transactionID: try container.value(UUID.self, "transactionID"),
            revisionID: RevisionID(rawValue: try container.value(FoundationUUIDPayload.self, "revisionID").rawValue),
            phase: try container.value(PublicationState.self, "phase"),
            artifacts: try container.value([RecoveryArtifactReference].self, "artifacts"),
            committedOutput: try container.optional(PublishedOutputReference.self, "committedOutput"))
        try validate()
    }
}
