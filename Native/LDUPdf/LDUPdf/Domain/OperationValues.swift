import Foundation

nonisolated enum AuthenticatedRole: String, Codable, Sendable, CaseIterable {
    case none
    case user
    case owner
}

nonisolated enum PermissionAction: String, Codable, Sendable, CaseIterable {
    case copy
    case extract
    case convert
    case edit
    case annotate
    case fill
    case sign
    case print
    case removeProtection
}

nonisolated extension ProtectionUsageRestrictions {
    func requireRepresentableApplyRights() throws(OperationError) {
        // PDFKit grants form entry with commenting and changes. The existing
        // permission reader also derives signing from form entry.
        guard !canSign, !canFill, !canAnnotate, !canEdit else {
            throw OperationError(code: .unsupportedContent)
        }
    }
}

/// Effective policy snapshot. Even owner authentication must respect its flags.
/// No passwords or platform objects belong in this value.
nonisolated struct PermissionSnapshot: Codable, Sendable, Equatable {
    let encrypted: Bool
    let locked: Bool
    let authenticatedRole: AuthenticatedRole
    let canCopy: Bool
    let canEdit: Bool
    let canAnnotate: Bool
    let canFill: Bool
    let canSign: Bool
    let canPrint: Bool

    func authorize(_ action: PermissionAction) throws(OperationError) {
        guard !locked else { throw OperationError(code: .passwordRequired) }
        guard !encrypted || authenticatedRole != .none else { throw OperationError(code: .authenticationFailed) }
        let allowed: Bool
        switch action {
        case .copy, .extract, .convert: allowed = canCopy
        case .edit: allowed = canEdit
        case .annotate: allowed = canAnnotate
        case .fill: allowed = canFill
        case .sign: allowed = canSign
        case .print: allowed = canPrint
        case .removeProtection: allowed = authenticatedRole == .owner
        }
        guard allowed else { throw OperationError(code: .permissionDenied) }
    }
}

/// Foundation command payloads. Story-owned typed commands extend this closed
/// enum at their test-first tasks; unsupported wire cases always fail closed.
nonisolated enum DocumentCommand: Codable, Sendable, Equatable {
    case extractPages(range: OrderedPageRange)
    case inspectSelection(token: SelectionToken)
    case foundationRoundTrip(regenerating: OrderedPageRange)
    case reader(command: ReaderCommand)
    case content(command: EditingCommand)
    case review(command: ReviewCommand)
    // T047 admits immutable intents only; runtime owners must refuse until qualified.
    case pages(command: PageCommand)
    case create(CreateCommand)
    case convert(ConvertCommand)
    case ocr(OCRConfig)
    case compare(left: OperationSourceBinding, right: OperationSourceBinding, alignment: CompareAlignment)
    case forms(command: FormCommand)
    case flatten(FlattenSelectionCommand)
    case protect(ProtectCommand)
    case redact(command: RedactCommand)
    case sanitize(SanitizeCommand)
    case batch(BatchRequest)
    case compress(CompressionRequest)
    case print(PrintRequest)

    /// Shared early refusal at legacy dispatch boundaries, including T083 intents.
    nonisolated func requireImplementedSecurityExecution() throws(OperationError) {
        switch self {
        case .protect, .redact, .sanitize, .batch, .compress, .print:
            throw OperationError(code: .unsupportedContent)
        default: break
        }
    }

    func requireImplementedFormsExecution(allowsSelectiveFlatten: Bool = false) throws(OperationError) {
        switch self {
        case .forms(.placeVisualSignature), .forms(.prepareCertificateSigning):
            throw OperationError(code: .unsupportedContent)
        case .flatten where !allowsSelectiveFlatten: throw OperationError(code: .unsupportedContent)
        default: break
        }
    }
}

nonisolated struct OperationSourceBinding: Codable, Sendable, Hashable {
    let sessionID: SessionID
    let revisionID: RevisionID
}

/// Versioned foundation envelope; feature-specific commands extend its typed payload.
nonisolated struct OperationRequest: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1

    nonisolated static func decodeStrict(from data: Data) throws -> OperationRequest {
        try WorkerTransportCodec.decode(OperationRequest.self, data)
    }

    let schemaVersion: Int
    let operationID: UUID
    let sessionID: SessionID
    let expectedRevisionID: RevisionID
    let command: DocumentCommand
    let idempotencyKey: UUID
    let additionalSources: [OperationSourceBinding]?
    let consentReceipt: ReplaceConsentReceipt?
    let outputIntent: OutputTransaction?

    init(
        operationID: UUID,
        sessionID: SessionID,
        expectedRevisionID: RevisionID,
        command: DocumentCommand,
        idempotencyKey: UUID,
        additionalSources: [OperationSourceBinding] = [],
        consentReceipt: ReplaceConsentReceipt? = nil,
        outputIntent: OutputTransaction? = nil
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.operationID = operationID
        self.sessionID = sessionID
        self.expectedRevisionID = expectedRevisionID
        self.command = command
        self.idempotencyKey = idempotencyKey
        self.additionalSources = additionalSources.isEmpty ? nil : additionalSources
        self.consentReceipt = consentReceipt
        self.outputIntent = outputIntent
    }

    private nonisolated enum CodingKeys: String, CodingKey, CaseIterable {
        case schemaVersion, operationID, sessionID, expectedRevisionID, command, idempotencyKey
        case additionalSources, consentReceipt, outputIntent
    }

    /// Every service must call this for raw requests as well as decoded messages,
    /// then check live revisions, membership and permission before dispatch.
    func validate(allowPDFCreationBindings: Bool = false) throws(OperationError) {
        guard schemaVersion == Self.currentSchemaVersion else { throw OperationError(code: .unsupportedFormat) }
        switch command {
        case .pages, .compare: try validatePageSources()
        case .forms, .flatten, .protect, .redact, .sanitize: try validateSingleSourceEnvelope()
        default: break
        }
        var bindings: Set<OperationSourceBinding> = [OperationSourceBinding(sessionID: sessionID, revisionID: expectedRevisionID)]
        for binding in additionalSources ?? [] {
            guard bindings.insert(binding).inserted else { throw OperationError(code: .revisionConflict) }
        }
        if let outputIntent {
            try outputIntent.validate()
            guard outputIntent.input.revisionID == expectedRevisionID else { throw OperationError(code: .revisionConflict) }
            guard outputIntent.consentReceipt == consentReceipt else { throw OperationError(code: .permissionDenied) }
        } else if consentReceipt != nil {
            throw OperationError(code: .permissionDenied)
        }
        switch command {
        case .create(let create):
            guard outputIntent == nil, consentReceipt == nil, bindings.count <= 128 else { throw OperationError(code: .unsupportedContent) }
            try create.validate()
            var used = Set<OperationSourceBinding>()
            for input in create.inputs {
                if let selection = input.selection {
                    guard bindings.contains(selection.source) else { throw OperationError(code: .revisionConflict) }
                    used.insert(selection.source)
                }
            }
            // The foundation creation sideband validates the exact asset IDs.
            let hasHTML = create.inputs.contains { $0.kind == .selectedFile && $0.resource?.format == .html }
            for binding in additionalSources ?? [] where !used.contains(binding) {
                guard allowPDFCreationBindings else { throw OperationError(code: .revisionConflict) }
                guard hasHTML || create.inputs.contains(where: {
                    $0.kind == .selectedFile && $0.selection == nil && $0.resource?.resourceID == binding.sessionID.rawValue
                }) else { throw OperationError(code: .revisionConflict) }
            }
        case .convert(let convert):
            try validateSingleSourceEnvelope(); try convert.validate()
            try convert.selection.validate(primary: OperationSourceBinding(sessionID: sessionID, revisionID: expectedRevisionID))
        case .ocr(let config):
            try validateSingleSourceEnvelope(); try config.validate()
            try config.selection.validate(primary: OperationSourceBinding(sessionID: sessionID, revisionID: expectedRevisionID))
        case .batch(let batch):
            try validateBatchSources(batch.sourceBindings)
        case .compress(let compression):
            try validateBatchSources([OperationSourceBinding(sessionID: sessionID, revisionID: compression.revisionID)])
        case .print(let print):
            try validateBatchSources(print.selections.map(\.source))
        case .forms: break
        case .protect(let protect):
            try protect.validate()
            guard protect.revisionID == expectedRevisionID else { throw OperationError(code: .revisionConflict) }
        case .redact(let redact):
            try redact.validate()
            guard redact.revisionID == expectedRevisionID else { throw OperationError(code: .revisionConflict) }
        case .sanitize(let sanitize):
            try sanitize.validate()
            guard sanitize.revisionID == expectedRevisionID else { throw OperationError(code: .revisionConflict) }
        case .flatten(let flatten):
            guard flatten.consent.revisionID == expectedRevisionID else { throw OperationError(code: .revisionConflict) }
        case .pages(let pages):
            let primary = OperationSourceBinding(sessionID: sessionID, revisionID: expectedRevisionID)
            try pages.validate(primary: primary, bindings: bindings)
        case .compare(let left, let right, _):
            guard left == OperationSourceBinding(sessionID: sessionID, revisionID: expectedRevisionID),
                  bindings.contains(right) else { throw OperationError(code: .revisionConflict) }
        case .reader(let reader): try reader.validate()
        case .content(let content): try content.validate()
        case .review(let review): try review.validate()
        case .extractPages(let range), .foundationRoundTrip(let range): try range.validatePayload()
        case .inspectSelection(let token):
            guard token.sessionID == sessionID, token.revisionID == expectedRevisionID else {
                throw OperationError(code: .revisionConflict)
            }
            try token.validatePayload()
        }
    }

    /// Typed intent for the dedicated Apply receiver and its authorization policy.
    func requireProtectionApply() throws(OperationError) -> ProtectionUsageRestrictions {
        guard case .protect(let protection) = command, case .apply(let restrictions) = protection.command,
              additionalSources == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        try validate()
        return restrictions
    }

    func requireMetadataSanitization() throws(OperationError) {
        guard case .sanitize(let command) = command, additionalSources == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        try validate()
        guard command.rasterFallback == nil else { throw OperationError(code: .fidelityRequiresReview) }
        guard command.classes == [.metadata] else { throw OperationError(code: .unsupportedContent) }
    }

    func requireRedactPrepare() throws(OperationError) -> RedactionPrepareCommand {
        guard case .redact(.prepare(let prepare)) = command else { throw OperationError(code: .unsupportedContent) }
        try validateRedactionEnvelope()
        return prepare
    }

    func requireRedactApply() throws(OperationError) -> RedactionApplyCommand {
        guard case .redact(.apply(let apply)) = command else { throw OperationError(code: .unsupportedContent) }
        try validateRedactionEnvelope()
        return apply
    }

    private func validateRedactionEnvelope() throws(OperationError) {
        guard additionalSources == nil else { throw OperationError(code: .unsupportedContent) }
        try validateSingleSourceEnvelope()
        try validate()
    }

    private func validateSingleSourceEnvelope() throws(OperationError) {
        guard (additionalSources ?? []).isEmpty, outputIntent == nil, consentReceipt == nil else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    private func validateBatchSources(_ sources: [OperationSourceBinding]) throws(OperationError) {
        guard outputIntent == nil, consentReceipt == nil, additionalSources?.isEmpty != true else {
            throw OperationError(code: .unsupportedContent)
        }
        let primary = OperationSourceBinding(sessionID: sessionID, revisionID: expectedRevisionID)
        guard sources.first == primary, Array(sources.dropFirst()) == (additionalSources ?? []) else {
            throw OperationError(code: .revisionConflict)
        }
    }

    /// T047-only source admission keeps older command validation unchanged.
    private func validatePageSources() throws(OperationError) {
        guard (additionalSources?.count ?? 0) < PageOperationLimits.maximumSources else {
            throw OperationError(code: .resourceLimit)
        }
        var sessions: Set<SessionID> = [sessionID]
        for binding in additionalSources ?? [] {
            guard sessions.insert(binding.sessionID).inserted else { throw OperationError(code: .revisionConflict) }
        }
        guard outputIntent == nil, consentReceipt == nil else { throw OperationError(code: .unsupportedContent) }
    }

    /// Unsupported versions fail closed. Structural errors retain DecodingError.
    init(from decoder: any Decoder) throws {
        try self.init(from: decoder, allowPDFCreationBindings: false)
    }

    init(from decoder: any Decoder, allowPDFCreationBindings: Bool) throws {
        let admitted = try FoundationValueAdmission.container(decoder, keys: Set(CodingKeys.allCases.map(\.rawValue)))
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        guard version == Self.currentSchemaVersion else { throw OperationError(code: .unsupportedFormat) }
        self.schemaVersion = version
        self.operationID = try container.decode(UUID.self, forKey: .operationID)
        self.sessionID = SessionID(rawValue: try container.decode(FoundationUUIDPayload.self, forKey: .sessionID).rawValue)
        self.expectedRevisionID = RevisionID(rawValue: try container.decode(FoundationUUIDPayload.self, forKey: .expectedRevisionID).rawValue)
        let decodedCommand: DocumentCommand
        do {
            decodedCommand = try container.decode(DocumentCommand.self, forKey: .command)
        } catch {
            if let command = try? container.nestedContainer(keyedBy: FlattenWireKey.self, forKey: .command),
               let flatten = try? command.nestedContainer(keyedBy: FlattenWireKey.self, forKey: .flatten),
               let selection = try? flatten.decode([FlattenTarget].self, forKey: .selection),
               (try? flatten.decode(FlattenConsent.self, forKey: .consent))?.selection != selection {
                throw OperationError(code: .fidelityRequiresReview)
            }
            throw error
        }
        self.command = decodedCommand
        switch decodedCommand {
        case .pages, .compare, .create, .convert, .ocr, .forms, .flatten, .protect, .redact, .sanitize, .batch, .compress, .print:
            try WorkerTransportCodec.refuseNulls(admitted)
        default: break
        }
        self.idempotencyKey = try container.decode(UUID.self, forKey: .idempotencyKey)
        self.additionalSources = try container.decodeIfPresent([OperationSourceBinding].self, forKey: .additionalSources)
        self.consentReceipt = try container.decodeIfPresent(ReplaceConsentReceipt.self, forKey: .consentReceipt)
        self.outputIntent = try container.decodeIfPresent(OutputTransaction.self, forKey: .outputIntent)
        try validate(allowPDFCreationBindings: allowPDFCreationBindings)
    }

    private enum FlattenWireKey: String, CodingKey { case flatten, selection, consent }
}

// MARK: - T012 transport boundary
// App and helper already share this file. These carriers confer no permission,
// provider qualification or publication authority. OS handles are separate XPC
// arguments; no paths, bookmarks, credentials or descriptor numbers are Codable.
nonisolated struct WorkerSourceDescriptor: Codable, Sendable, Equatable {
    let operationID: UUID
    let sessionID: SessionID
    let revision: RevisionBinding
    let identity: SourceIdentity
    let byteCount: Int64
}

nonisolated struct WorkerStageDescriptor: Codable, Sendable, Equatable {
    let stageID: UUID
    let resourceIdentifier: Data
    let byteLimit: Int64

    static func readOnlyCorrelation(_ stageID: UUID) -> Self {
        Self(stageID: stageID, resourceIdentifier: Data(), byteLimit: 0)
    }
}

nonisolated struct WorkerTransportRequest: Codable, Sendable, Equatable {
    static let currentSchemaVersion = 1
    let schemaVersion: Int
    let operation: OperationRequest
    /// Ordered primary source then exactly the canonical additionalSources.
    let sources: [WorkerSourceDescriptor]
    let stage: WorkerStageDescriptor
}

nonisolated struct WorkerStageReceipt: Codable, Sendable, Equatable {
    let contentHash: String
    let byteCount: Int64
}

nonisolated struct WorkerTransportReply: Codable, Sendable, Equatable {
    let schemaVersion: Int
    // Nil correlation is permitted only on an unadmitted/error-only wire reply.
    let operationID: UUID?
    let sessionID: SessionID?
    let revision: RevisionBinding?
    let stageID: UUID?
    let stage: WorkerStageReceipt?
    let error: OperationError?
}

nonisolated enum WorkerTransportCodec {
    static let maximumWireBytes = 1024 * 1024
    static let maximumSources = 8
    static let maximumInputBytes: Int64 = 16 * 1024 * 1024
    static let maximumStageBytes: Int64 = 32 * 1024 * 1024

    static func decodeRequest(_ data: Data) throws -> WorkerTransportRequest {
        try decode(WorkerTransportRequest.self, data)
    }
    static func decodeReply(_ data: Data, for request: WorkerTransportRequest) throws -> WorkerTransportReply {
        try validate(request)
        let value = try decode(WorkerTransportReply.self, data)
        guard value.operationID == request.operation.operationID,
              value.sessionID == request.operation.sessionID,
              value.revision == request.sources[0].revision, value.stageID == request.stage.stageID else {
            throw OperationError(code: .verificationFailed)
        }
        if let stage = value.stage {
            guard stage.byteCount <= request.stage.byteLimit else { throw OperationError(code: .resourceLimit) }
        }
        return value
    }
    nonisolated static func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        guard data.count <= maximumWireBytes else { throw OperationError(code: .resourceLimit) }
        do {
            let decoded = try JSONDecoder().decode(type, from: data)
            try SecurityWireJSON.rejectDuplicateObjectKeys(data)
            return decoded
        }
        catch let error as OperationError { throw error }
        catch { throw OperationError(code: .unsupportedContent) }
    }
    static func refuseNulls(_ c: KeyedDecodingContainer<FoundationValueKey>) throws {
        for key in c.allKeys where try c.decodeNil(forKey: key) {
            throw OperationError(code: .unsupportedContent)
        }
    }
    static func validate(_ request: WorkerTransportRequest, allowsPDFCreation: Bool = false,
                         allowsSelectiveFlatten: Bool = false, forSigningPreparationModel: Bool = false) throws {
        try FoundationValueAdmission.version(request.schemaVersion, current: 1)
        try request.operation.validate(allowPDFCreationBindings: allowsPDFCreation)
        try request.operation.command.requireImplementedSecurityExecution()
        if forSigningPreparationModel {
            guard case .forms(.prepareCertificateSigning) = request.operation.command,
                  request.stage == .readOnlyCorrelation(request.stage.stageID) else {
                throw OperationError(code: .unsupportedContent)
            }
        } else {
            try request.operation.command.requireImplementedFormsExecution(allowsSelectiveFlatten: allowsSelectiveFlatten)
        }
        if case .create = request.operation.command, allowsPDFCreation {
            // Only the validated foundation creation phase opts into dispatch.
        } else {
            try request.operation.command.requireImplementedExecution()
        }
        try validateDescriptorBindings(request, allowsPDFCreation: allowsPDFCreation,
                                       requiresWritableStage: !forSigningPreparationModel)
    }

    static func validateCompression(_ request: WorkerTransportRequest) throws {
        try FoundationValueAdmission.version(request.schemaVersion, current: 1)
        try request.operation.validate()
        guard case .compress(let compression) = request.operation.command,
              request.operation.additionalSources == nil, request.operation.consentReceipt == nil,
              request.operation.outputIntent == nil, request.sources.count == 1 else {
            throw OperationError(code: .unsupportedContent)
        }
        try validateDescriptorBindings(request, allowsPDFCreation: false, requiresWritableStage: true)
        let source = request.sources[0]
        guard compression.revisionID == source.revision.revisionID else {
            throw OperationError(code: .revisionConflict)
        }
        guard source.byteCount <= Int64(CompressionPreview.maximumPDFBytes) else {
            throw OperationError(code: .resourceLimit)
        }
        guard source.identity.resourceIdentifier != request.stage.resourceIdentifier else {
            throw OperationError(code: .nameCollision)
        }
    }

    fileprivate static func validateDescriptorBindings(_ request: WorkerTransportRequest, allowsPDFCreation: Bool,
                                                        requiresWritableStage: Bool) throws {
        let bindings = [OperationSourceBinding(sessionID: request.operation.sessionID,
            revisionID: request.operation.expectedRevisionID)] + (request.operation.additionalSources ?? [])
        guard bindings.count <= maximumSources, request.sources.count <= maximumSources else {
            throw OperationError(code: .resourceLimit)
        }
        if request.sources.isEmpty, allowsPDFCreation, case .create(let command) = request.operation.command {
            let id = request.operation.operationID
            guard command.inputs.allSatisfy({ $0.kind != .selectedFile }),
                  request.operation.sessionID.rawValue == id, request.operation.expectedRevisionID.rawValue == id,
                  (request.operation.additionalSources ?? []).isEmpty else {
                throw OperationError(code: .verificationFailed)
            }
        } else {
            guard bindings.count == request.sources.count else { throw OperationError(code: .verificationFailed) }
        }
        var total: Int64 = 0
        for (binding, source) in zip(bindings, request.sources) {
            guard source.operationID == request.operation.operationID, source.sessionID == binding.sessionID,
                  source.revision.revisionID == binding.revisionID else { throw OperationError(code: .revisionConflict) }
            try source.revision.validate()
            try source.identity.validate()
            guard source.identity.resourceIdentifier.count == 16, source.byteCount > 0 else {
                throw OperationError(code: .unsupportedContent)
            }
            guard source.revision.contentHash == source.identity.contentHash else { throw OperationError(code: .sourceChanged) }
            guard source.byteCount <= maximumInputBytes, total <= maximumInputBytes - source.byteCount else {
                throw OperationError(code: .resourceLimit)
            }
            total += source.byteCount
        }
        if requiresWritableStage {
            guard request.stage.resourceIdentifier.count == 16, request.stage.byteLimit > 0 else {
                throw OperationError(code: .unsupportedContent)
            }
            guard request.stage.byteLimit <= maximumStageBytes else { throw OperationError(code: .resourceLimit) }
        }
    }
}

extension WorkerSourceDescriptor {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["operationID", "sessionID", "revision", "identity", "byteCount"])
        self.init(operationID: try c.value(UUID.self, "operationID"),
            sessionID: SessionID(rawValue: try c.value(FoundationUUIDPayload.self, "sessionID").rawValue),
            revision: try c.value(RevisionBinding.self, "revision"), identity: try c.value(SourceIdentity.self, "identity"),
            byteCount: try c.value(Int64.self, "byteCount"))
    }
}
extension WorkerStageDescriptor {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["stageID", "resourceIdentifier", "byteLimit"])
        self.init(stageID: try c.value(UUID.self, "stageID"), resourceIdentifier: try c.value(Data.self, "resourceIdentifier"),
            byteLimit: try c.value(Int64.self, "byteLimit"))
    }
}
extension WorkerTransportRequest {
    nonisolated init(from decoder: any Decoder) throws {
        try self.init(from: decoder, allowsPDFCreation: false)
    }

    nonisolated init(from decoder: any Decoder, allowsPDFCreation: Bool, allowsSelectiveFlatten: Bool = false,
                     forSigningPreparationModel: Bool = false) throws {
        try self.init(decodingEnvelope: decoder, allowsPDFCreation: allowsPDFCreation)
        try WorkerTransportCodec.validate(self, allowsPDFCreation: allowsPDFCreation,
            allowsSelectiveFlatten: allowsSelectiveFlatten, forSigningPreparationModel: forSigningPreparationModel)
    }

    fileprivate nonisolated init(decodingEnvelope decoder: any Decoder, allowsPDFCreation: Bool) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "operation", "sources", "stage"])
        let version = try c.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: 1)
        // Preserve legacy standalone OperationRequest decoding/encoding. This
        // transport refuses explicit nulls on its optional canonical fields.
        let op = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("operation"))
        for name in ["additionalSources", "consentReceipt", "outputIntent"] {
            let key = FoundationValueKey(name)
            if op.contains(key), try op.decodeNil(forKey: key) { throw OperationError(code: .unsupportedContent) }
        }
        self.init(schemaVersion: version, operation: try OperationRequest(from: c.superDecoder(forKey: FoundationValueKey("operation")),
            allowPDFCreationBindings: allowsPDFCreation),
            sources: try c.value([WorkerSourceDescriptor].self, "sources"), stage: try c.value(WorkerStageDescriptor.self, "stage"))
    }
}

// Model-only admission. The generic transport decoder and validator keep their execution gates.
nonisolated extension FoundationStageRequest {
    static func decodeCompressionTransport(from decoder: any Decoder) throws -> WorkerTransportRequest {
        try WorkerTransportRequest(decodingEnvelope: decoder, allowsPDFCreation: false)
    }

    static func decodeMetadataSanitizationTransport(from decoder: any Decoder) throws -> WorkerTransportRequest {
        try WorkerTransportRequest(decodingEnvelope: decoder, allowsPDFCreation: false)
    }

    func validateMetadataSanitizationTransport() throws {
        try FoundationValueAdmission.version(transport.schemaVersion, current: 1)
        try transport.operation.requireMetadataSanitization()
        guard transport.sources.count == 1 else { throw OperationError(code: .unsupportedContent) }
        try WorkerTransportCodec.validateDescriptorBindings(transport, allowsPDFCreation: false, requiresWritableStage: true)
        let source = transport.sources[0]
        guard transport.stage.resourceIdentifier != source.identity.resourceIdentifier else {
            throw OperationError(code: .nameCollision)
        }
        guard source.byteCount <= FoundationMetadataResult.byteLimit,
              transport.stage.byteLimit == FoundationMetadataResult.byteLimit else {
            throw OperationError(code: .resourceLimit)
        }
        guard source.revision.contentHash == source.revision.contentHash.lowercased() else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    static func decodeRasterRedactionTransport(from decoder: any Decoder) throws -> WorkerTransportRequest {
        try WorkerTransportRequest(decodingEnvelope: decoder, allowsPDFCreation: false)
    }

    func validateRasterRedactionTransport() throws {
        try FoundationValueAdmission.version(transport.schemaVersion, current: 1)
        guard transport.sources.count == 1 else { throw OperationError(code: .unsupportedContent) }
        try WorkerTransportCodec.validateDescriptorBindings(transport, allowsPDFCreation: false,
            requiresWritableStage: requiresStage)
        if requiresStage {
            guard transport.stage.resourceIdentifier != transport.sources[0].identity.resourceIdentifier else {
                throw OperationError(code: .nameCollision)
            }
        } else {
            guard transport.stage == .readOnlyCorrelation(transport.stage.stageID) else {
                throw OperationError(code: .unsupportedContent)
            }
        }
    }

    static func decodeProtectionTransport(from decoder: any Decoder) throws -> WorkerTransportRequest {
        let transport = try WorkerTransportRequest(decodingEnvelope: decoder, allowsPDFCreation: false)
        try validateProtectionTransport(transport)
        return transport
    }

    func validateProtectionTransport() throws {
        try Self.validateProtectionTransport(transport)
    }

    private static func validateProtectionTransport(_ transport: WorkerTransportRequest) throws {
        try FoundationValueAdmission.version(transport.schemaVersion, current: 1)
        let operation = transport.operation
        guard case .protect = operation.command, operation.additionalSources == nil,
              let source = transport.sources.first, transport.sources.count == 1 else {
            throw OperationError(code: .unsupportedContent)
        }
        try operation.validate()
        try WorkerTransportCodec.validateDescriptorBindings(transport, allowsPDFCreation: false, requiresWritableStage: true)
        guard transport.stage.resourceIdentifier != source.identity.resourceIdentifier else {
            throw OperationError(code: .nameCollision)
        }
    }
}
extension WorkerStageReceipt {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["contentHash", "byteCount"])
        self.init(contentHash: try c.value(String.self, "contentHash"), byteCount: try c.value(Int64.self, "byteCount"))
        try FoundationValueAdmission.hash(contentHash)
        guard byteCount > 0 else { throw OperationError(code: .unsupportedContent) }
        guard byteCount <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .resourceLimit) }
    }
}
// Private error reader avoids changing the legacy OperationError wire model.
private nonisolated struct WorkerWireError: Decodable {
    let value: OperationError
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["code"])
        value = OperationError(code: try c.value(OperationErrorCode.self, "code"))
    }
}
extension WorkerTransportReply {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "operationID", "sessionID", "revision", "stageID", "stage", "error"])
        let version = try c.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: 1)
        try WorkerTransportCodec.refuseNulls(c)
        let stage = try c.optional(WorkerStageReceipt.self, "stage")
        let error = try c.optional(WorkerWireError.self, "error")?.value
        guard (stage != nil) != (error != nil) else { throw OperationError(code: .unsupportedContent) }
        self.init(schemaVersion: version, operationID: try c.optional(UUID.self, "operationID"),
            sessionID: try c.optional(FoundationUUIDPayload.self, "sessionID").map { SessionID(rawValue: $0.rawValue) },
            revision: try c.optional(RevisionBinding.self, "revision"), stageID: try c.optional(UUID.self, "stageID"),
            stage: stage, error: error)
    }
}

/// Closed, versioned status only; carries no document capability or retry authority.
nonisolated struct WorkerRecoveryStatus: Codable, Sendable {
    let schemaVersion: Int
    let idle: Bool
    nonisolated init(schemaVersion: Int = 1, idle: Bool) { self.schemaVersion = schemaVersion; self.idle = idle }
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "idle"])
        let version = try c.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: 1)
        self.init(schemaVersion: version, idle: try c.value(Bool.self, "idle"))
    }
}

@objc nonisolated protocol DocumentWorkerXPC {
    func recoveryStatus(withReply reply: @escaping @Sendable (Data) -> Void)
    func executeDocument(_ request: Data, sourceHandles: [FileHandle], stageHandles: [FileHandle],
                         withReply reply: @escaping @Sendable (Data) -> Void)
    func executeFoundationStage(_ request: Data, credential: Data?, sourceHandles: [FileHandle], stageHandles: [FileHandle],
                                withReply reply: @escaping @Sendable (Data) -> Void)
    func cancelT101Stage(_ operationID: String, withReply reply: @escaping @Sendable (Bool) -> Void)
    func readT101OCRProgress(_ operationID: String, withReply reply: @escaping @Sendable (Data) -> Void)
    #if DEBUG
    func qualifyDescriptors(_ request: Data, sourceHandles: [FileHandle], stageHandles: [FileHandle],
                            withReply reply: @escaping @Sendable (Data) -> Void)
    func controlDescriptorQualification(_ operationID: String, action: String,
                                        withReply reply: @escaping @Sendable (Data) -> Void)
    #endif
}

nonisolated enum DocumentWorkerXPCInterfaces {
    static func make() -> NSXPCInterface {
        let interface = NSXPCInterface(with: (any DocumentWorkerXPC).self)
        configure(interface)
        return interface
    }
    /// Also configure the worker's derived E1 interface without changing E1 selectors.
    static func configure(_ interface: NSXPCInterface) {
        guard let handles = NSSet(objects: NSArray.self, FileHandle.self) as? Set<AnyHashable> else {
            preconditionFailure("XPC capability class-set bridge is unavailable")
        }
        interface.setClasses(handles, for: #selector(DocumentWorkerXPC.executeDocument(_:sourceHandles:stageHandles:withReply:)),
                             argumentIndex: 1, ofReply: false)
        interface.setClasses(handles, for: #selector(DocumentWorkerXPC.executeDocument(_:sourceHandles:stageHandles:withReply:)),
                             argumentIndex: 2, ofReply: false)
        interface.setClasses(handles, for: #selector(DocumentWorkerXPC.executeFoundationStage(_:credential:sourceHandles:stageHandles:withReply:)), argumentIndex: 2, ofReply: false)
        interface.setClasses(handles, for: #selector(DocumentWorkerXPC.executeFoundationStage(_:credential:sourceHandles:stageHandles:withReply:)), argumentIndex: 3, ofReply: false)
        #if DEBUG
        interface.setClasses(handles, for: #selector(DocumentWorkerXPC.qualifyDescriptors(_:sourceHandles:stageHandles:withReply:)),
                             argumentIndex: 1, ofReply: false)
        interface.setClasses(handles, for: #selector(DocumentWorkerXPC.qualifyDescriptors(_:sourceHandles:stageHandles:withReply:)),
                             argumentIndex: 2, ofReply: false)
        #endif
    }
}

#if DEBUG
// Descriptor canary controls, never document commands or production adapters.
nonisolated enum DescriptorQualificationCheckpoint: String, Codable, Sendable {
    case none, afterSourceRead, afterNativeRender, uncooperativeAfterNativeRender, beforeReply
    // Real native work and a private canary write precede an injected failure.
    // These DEBUG barriers model cleanup occupancy, not an OS filesystem stall.
    case beforeStageRollback, beforeReceivedClose
    // T018 qualification only; no production conversion command or authority.
    case ooxmlPDFToDOCX, ooxmlPDFToXLSX, ooxmlPDFToPPTX
    case ooxmlDOCXToPDF, ooxmlXLSXToPDF, ooxmlPPTXToPDF
    case ooxmlXLSXSheet2B2C3ToPDF
    case ooxmlPDFPages2Then1ToDOCX, ooxmlPDFPages2Then1ToXLSX, ooxmlPDFPages2Then1ToPPTX
}
nonisolated enum DescriptorQualificationAction: String, Sendable { case observe, cancel, release }
nonisolated enum DescriptorQualificationPhase: String, Codable, Sendable {
    case queued, sourceRead, nativeRendered, replyHeld, finished
    case stageRollbackHeld, receivedCloseHeld
}
nonisolated struct DescriptorQualificationRequest: Codable, Sendable, Equatable {
    let transport: WorkerTransportRequest
    let checkpoint: DescriptorQualificationCheckpoint
}
nonisolated struct DescriptorSourceObservation: Codable, Sendable, Equatable {
    let before: SourceIdentity
    let after: SourceIdentity
    let byteCount: Int64
}
nonisolated struct DescriptorQualificationObservation: Codable, Sendable, Equatable {
    let processID: Int32
    let isMainThread: Bool
    let phase: DescriptorQualificationPhase
    let sources: [DescriptorSourceObservation]
    let stage: WorkerStageReceipt?
    let nativeEntryCount: Int
    let nativeCheckpointReached: Bool
    let nativeLifecycleBalanced: Bool?
    let activeNativeJobs: Int
    let maximumActiveNativeJobs: Int
    let maximumRasterPages: Int
    let pendingJobs: Int
    let receivedHandleCount: Int
    let closedHandleCount: Int
    // Observations only: none of these fields governs watchdog eligibility.
    let terminalOutcomeClaimed: Bool
    /// Retained only after the real bounded canary write returns successfully.
    let writtenStage: WorkerStageReceipt?
    let rollbackAttemptCount: Int
    /// Calls into the real received-owner close pass, not a per-FD oracle.
    let closePassCount: Int
}
nonisolated struct DescriptorQualificationReply: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let operationID: UUID?
    let error: OperationError?
    let observation: DescriptorQualificationObservation?
}
#endif

#if DEBUG
extension DescriptorQualificationRequest {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["transport", "checkpoint"])
        self.init(transport: try c.value(WorkerTransportRequest.self, "transport"),
            checkpoint: try c.value(DescriptorQualificationCheckpoint.self, "checkpoint"))
    }
}
extension DescriptorSourceObservation {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["before", "after", "byteCount"])
        self.init(before: try c.value(SourceIdentity.self, "before"), after: try c.value(SourceIdentity.self, "after"),
            byteCount: try c.value(Int64.self, "byteCount"))
        guard byteCount > 0, byteCount <= WorkerTransportCodec.maximumInputBytes else {
            throw OperationError(code: .unsupportedContent)
        }
    }
}
extension DescriptorQualificationObservation {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["processID", "isMainThread", "phase", "sources", "stage",
            "nativeEntryCount", "nativeCheckpointReached", "nativeLifecycleBalanced", "activeNativeJobs", "maximumActiveNativeJobs",
            "maximumRasterPages", "pendingJobs", "receivedHandleCount", "closedHandleCount",
            "terminalOutcomeClaimed", "writtenStage", "rollbackAttemptCount", "closePassCount"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(processID: try c.value(Int32.self, "processID"), isMainThread: try c.value(Bool.self, "isMainThread"),
            phase: try c.value(DescriptorQualificationPhase.self, "phase"), sources: try c.value([DescriptorSourceObservation].self, "sources"),
            stage: try c.optional(WorkerStageReceipt.self, "stage"), nativeEntryCount: try c.value(Int.self, "nativeEntryCount"),
            nativeCheckpointReached: try c.value(Bool.self, "nativeCheckpointReached"),
            nativeLifecycleBalanced: try c.optional(Bool.self, "nativeLifecycleBalanced"), activeNativeJobs: try c.value(Int.self, "activeNativeJobs"),
            maximumActiveNativeJobs: try c.value(Int.self, "maximumActiveNativeJobs"), maximumRasterPages: try c.value(Int.self, "maximumRasterPages"),
            pendingJobs: try c.value(Int.self, "pendingJobs"), receivedHandleCount: try c.value(Int.self, "receivedHandleCount"),
            closedHandleCount: try c.value(Int.self, "closedHandleCount"),
            terminalOutcomeClaimed: try c.value(Bool.self, "terminalOutcomeClaimed"),
            writtenStage: try c.optional(WorkerStageReceipt.self, "writtenStage"),
            rollbackAttemptCount: try c.value(Int.self, "rollbackAttemptCount"),
            closePassCount: try c.value(Int.self, "closePassCount"))
        guard processID > 0, sources.count <= WorkerTransportCodec.maximumSources,
              (0...1).contains(nativeEntryCount), (0...1).contains(activeNativeJobs), (0...1).contains(maximumActiveNativeJobs),
              (0...1).contains(maximumRasterPages), (0...2).contains(pendingJobs),
              receivedHandleCount >= 0, closedHandleCount >= 0, closedHandleCount <= receivedHandleCount,
              (0...1).contains(rollbackAttemptCount), (0...1).contains(closePassCount) else {
            throw OperationError(code: .verificationFailed)
        }
    }
}
extension DescriptorQualificationReply {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "operationID", "error", "observation"])
        let version = try c.value(Int.self, "schemaVersion")
        try FoundationValueAdmission.version(version, current: 1)
        try WorkerTransportCodec.refuseNulls(c)
        self.init(schemaVersion: version, operationID: try c.optional(UUID.self, "operationID"),
            error: try c.optional(WorkerWireError.self, "error")?.value,
            observation: try c.optional(DescriptorQualificationObservation.self, "observation"))
    }
}
#endif

// MARK: - Reader contract values

// Shared value-only app/worker source membership; no framework objects or paths.
nonisolated enum ReaderDisplayMode: String, Codable, Sendable, CaseIterable {
    case singlePage, continuous, twoUp
}
nonisolated enum ReaderFit: String, Codable, Sendable, CaseIterable { case none, page, width }
nonisolated enum ReaderAppearance: String, Codable, Sendable, CaseIterable { case system, light, dark }
nonisolated struct ReaderViewState: Codable, Sendable, Equatable {
    let display: ReaderDisplayMode
    let zoom: Double
    let fit: ReaderFit
    let appearance: ReaderAppearance

    init(display: ReaderDisplayMode, zoom: Double, fit: ReaderFit, appearance: ReaderAppearance) {
        self.display = display; self.zoom = zoom; self.fit = fit; self.appearance = appearance
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["display", "zoom", "fit", "appearance"])
        self.init(display: try c.value(ReaderDisplayMode.self, "display"), zoom: try c.value(Double.self, "zoom"),
            fit: try c.value(ReaderFit.self, "fit"), appearance: try c.value(ReaderAppearance.self, "appearance"))
    }
}

/// Persistent local destinations. Fit has no point; XYZ retains the existing
/// coordinate wire shape. Neither value contains an SDK owner or page ordinal.
nonisolated struct ReaderAnchor: Codable, Sendable, Equatable {
    nonisolated enum Kind: String, Codable, Sendable { case xyz, fit }
    let pageID: PageID
    let kind: Kind
    let point: PDFPoint?
    init(pageID: PageID, point: PDFPoint?) {
        self.pageID = pageID; self.point = point; self.kind = point == nil ? .fit : .xyz
    }
    init(fitPageID: PageID) { self.init(pageID: fitPageID, point: nil) }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["pageID", "point", "kind"])
        try WorkerTransportCodec.refuseNulls(c)
        let page = PageID(rawValue: try c.value(FoundationUUIDPayload.self, "pageID").rawValue)
        let kind = try c.optional(Kind.self, "kind") ?? .xyz
        switch kind {
        case .fit:
            guard !c.contains(FoundationValueKey("point")) else {
                throw OperationError(code: .unsupportedContent)
            }
            self.init(fitPageID: page)
        case .xyz: self.init(pageID: page, point: try c.value(PDFPoint.self, "point"))
        }
    }
    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(pageID, forKey: .pageID)
        if let point { try c.encode(point, forKey: .point) }
        else { try c.encode(Kind.fit, forKey: .kind) }
    }
    private nonisolated enum CodingKeys: String, CodingKey { case pageID, point, kind }
}
nonisolated struct ReaderBookmark: Codable, Sendable, Equatable {
    let id: UUID
    let title: String
    let anchor: ReaderAnchor

    init(id: UUID, title: String, anchor: ReaderAnchor) {
        self.id = id; self.title = title; self.anchor = anchor
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["id", "title", "anchor"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(id: try c.value(UUID.self, "id"), title: try c.value(String.self, "title"),
            anchor: try c.value(ReaderAnchor.self, "anchor"))
        try ReaderCommand.addBookmark(id: id, title: title, anchor: anchor).validate()
    }
}

/// Closed typed payload inside the canonical OperationRequest. Stepping never
/// wraps: out-of-range steps refuse unsupportedContent. UI page numbers are 1-based;
/// jump admission uses stable PageID after UI conversion and bounds checking.
nonisolated enum ReaderCommand: Codable, Sendable, Equatable {
    case describe
    case search(phrase: String)
    case jump(anchor: ReaderAnchor)
    case step(resultSetID: UUID, fromIndex: Int, delta: Int)
    case view(state: ReaderViewState)
    case addBookmark(id: UUID, title: String, anchor: ReaderAnchor)
    case renameBookmark(id: UUID, title: String)
    case removeBookmark(id: UUID)
    case navigateBookmark(id: UUID)

    func validate() throws(OperationError) {
        switch self {
        case .search(let phrase):
            guard !phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw OperationError(code: .unsupportedContent)
            }
            guard phrase.utf8.count <= 4096 else { throw OperationError(code: .resourceLimit) }
        case .step(_, let index, let delta):
            guard index >= 0, delta == -1 || delta == 1 else { throw OperationError(code: .unsupportedContent) }
        case .view(let state):
            guard state.zoom.isFinite, state.zoom > 0 else { throw OperationError(code: .unsupportedContent) }
        case .jump(let anchor): try Self.validate(anchor)
        case .addBookmark(_, let title, let anchor): try Self.title(title); try Self.validate(anchor)
        case .renameBookmark(_, let title): try Self.title(title)
        case .describe, .removeBookmark, .navigateBookmark: break
        }
    }
    private static func title(_ value: String) throws(OperationError) {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OperationError(code: .unsupportedContent)
        }
        guard value.utf8.count <= 4096 else { throw OperationError(code: .resourceLimit) }
    }
    private static func validate(_ anchor: ReaderAnchor) throws(OperationError) {
        if let point = anchor.point {
            guard anchor.kind == .xyz, point.x.isFinite, point.y.isFinite else { throw OperationError(code: .unsupportedContent) }
        } else if anchor.kind != .fit { throw OperationError(code: .unsupportedContent) }
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["describe", "search", "jump", "step", "view",
            "addBookmark", "renameBookmark", "removeBookmark", "navigateBookmark"])
        guard c.allKeys.count == 1, let key = c.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "One reader command required"))
        }
        let p = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        switch key.stringValue {
        case "describe":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: [])
            self = .describe
        case "search":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["phrase"])
            self = .search(phrase: try p.value(String.self, "phrase"))
        case "jump":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["anchor"])
            self = .jump(anchor: try p.value(ReaderAnchor.self, "anchor"))
        case "step":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["resultSetID", "fromIndex", "delta"])
            self = .step(resultSetID: try p.value(UUID.self, "resultSetID"), fromIndex: try p.value(Int.self, "fromIndex"),
                delta: try p.value(Int.self, "delta"))
        case "view":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["state"])
            self = .view(state: try p.value(ReaderViewState.self, "state"))
        case "addBookmark":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["id", "title", "anchor"])
            self = .addBookmark(id: try p.value(UUID.self, "id"), title: try p.value(String.self, "title"),
                anchor: try p.value(ReaderAnchor.self, "anchor"))
        case "renameBookmark":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["id", "title"])
            self = .renameBookmark(id: try p.value(UUID.self, "id"), title: try p.value(String.self, "title"))
        case "removeBookmark":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["id"])
            self = .removeBookmark(id: try p.value(UUID.self, "id"))
        default: // container above has already refused unknown cases
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["id"])
            self = .navigateBookmark(id: try p.value(UUID.self, "id"))
        }
        try validate()
    }
}

nonisolated struct ReaderQueryResult: Codable, Sendable, Equatable {
    let resultSetID: UUID
    let sessionID: SessionID
    let revisionID: RevisionID
    let matches: [SelectionToken]
    let anchor: ReaderAnchor?
    let view: ReaderViewState
}


extension ReaderQueryResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["resultSetID", "sessionID", "revisionID", "matches", "anchor", "view"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(resultSetID: try c.value(UUID.self, "resultSetID"),
            sessionID: SessionID(rawValue: try c.value(FoundationUUIDPayload.self, "sessionID").rawValue),
            revisionID: RevisionID(rawValue: try c.value(FoundationUUIDPayload.self, "revisionID").rawValue),
            matches: try c.value([SelectionToken].self, "matches"),
            anchor: try c.optional(ReaderAnchor.self, "anchor"), view: try c.value(ReaderViewState.self, "view"))
        guard matches.count <= 10_000 else { throw OperationError(code: .resourceLimit) }
        try ReaderCommand.view(state: view).validate()
        if let anchor { try ReaderCommand.jump(anchor: anchor).validate() }
        for match in matches { try match.validatePayload() }
    }

    nonisolated func validate(for request: FoundationStageRequest) throws {
        let operation = request.transport.operation
        guard sessionID == operation.sessionID, revisionID == operation.expectedRevisionID,
              matches.count <= 10_000 else { throw OperationError(code: .verificationFailed) }
        let members = Set(request.manifest.pageIDs)
        for token in matches {
            try token.validatePayload()
            guard token.sessionID == sessionID, token.revisionID == revisionID,
                  members.contains(token.pageID), !token.boundingQuads.isEmpty else {
                throw OperationError(code: .verificationFailed)
            }
        }
        if let anchor {
            try ReaderCommand.jump(anchor: anchor).validate()
            guard members.contains(anchor.pageID) else { throw OperationError(code: .verificationFailed) }
        }
        try ReaderCommand.view(state: view).validate()
        guard case .reader(let command) = operation.command else { throw OperationError(code: .verificationFailed) }
        switch command {
        case .search: break
        case .jump(let expected):
            guard anchor == expected, matches.isEmpty else { throw OperationError(code: .verificationFailed) }
        case .step(let expected, _, _):
            guard resultSetID == expected, anchor != nil else { throw OperationError(code: .verificationFailed) }
        case .navigateBookmark: guard anchor != nil, matches.isEmpty else { throw OperationError(code: .verificationFailed) }
        default: throw OperationError(code: .verificationFailed)
        }
    }
}

// MARK: - Editing contract values (T031)
// Shared value-only app/worker source membership; no framework objects or paths.

nonisolated struct PDFColorValue: Codable, Sendable, Equatable {
    let red: Double; let green: Double; let blue: Double; let alpha: Double
    func validate() throws(OperationError) {
        guard [red, green, blue, alpha].allSatisfy({ $0.isFinite && (0...1).contains($0) }), alpha > 0 else {
            throw OperationError(code: .unsupportedContent)
        }
    }
}
nonisolated enum TextAlignmentValue: String, Codable, Sendable, CaseIterable {
    case left, right, center, justify
}
nonisolated struct TextStyleValue: Codable, Sendable, Equatable {
    let fontName: String
    let fontSize: Double
    let color: PDFColorValue?
    let alignment: TextAlignmentValue?
    func validate() throws(OperationError) {
        try EditingValueAdmission.text(fontName, limit: 256, required: true)
        guard fontSize.isFinite, fontSize > 0, fontSize <= 1296 else { throw OperationError(code: .unsupportedContent) }
        try color?.validate()
    }
}
/// Links open only absolute http/https; internal destinations use stable PageIDs.
nonisolated enum LinkTargetValue: Codable, Sendable, Equatable {
    case web(url: String)
    case `internal`(anchor: ReaderAnchor)
    func validate() throws(OperationError) {
        switch self {
        case .web(let value):
            try EditingValueAdmission.text(value, limit: 2048, required: true)
            guard !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0)
                || CharacterSet.controlCharacters.contains($0) }),
                let parts = URLComponents(string: value), let scheme = parts.scheme?.lowercased(),
                scheme == "http" || scheme == "https", let host = parts.host, !host.isEmpty,
                parts.url != nil else { throw OperationError(code: .unsupportedContent) }
        case .internal(let anchor): try ReaderCommand.jump(anchor: anchor).validate()
        }
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["web", "internal"])
        guard c.allKeys.count == 1, let key = c.allKeys.first else { throw OperationError(code: .unsupportedContent) }
        let p = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        try WorkerTransportCodec.refuseNulls(p)
        switch key.stringValue {
        case "web":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["url"])
            self = .web(url: try p.value(String.self, "url"))
        default:
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["anchor"])
            self = .internal(anchor: try p.value(ReaderAnchor.self, "anchor"))
        }
        try validate()
    }
}
nonisolated enum PresentationKindValue: String, Codable, Sendable, CaseIterable {
    case background, watermark, header, footer, pageNumber, bates
}
nonisolated struct PresentationSpecValue: Codable, Sendable, Equatable {
    let elementID: UUID
    let kind: PresentationKindValue
    let pageIDs: [PageID]
    let value: String
    let style: TextStyleValue?
    let color: PDFColorValue?
    let opacity: Double
    let position: PDFPoint?
    let batesPrefix: String?; let batesSuffix: String?; let batesStart: Int?; let batesPadding: Int?
    func validate() throws(OperationError) {
        try EditingValueAdmission.pages(pageIDs)
        try EditingValueAdmission.text(value, limit: 4096)
        try style?.validate(); try color?.validate()
        guard opacity.isFinite, opacity > 0, opacity <= 1 else { throw OperationError(code: .unsupportedContent) }
        if let position { try EditingValueAdmission.point(position) }
        if kind == .bates {
            guard let batesPrefix, let batesSuffix, let batesStart, let batesPadding,
                  batesStart >= 0, (0...12).contains(batesPadding) else { throw OperationError(code: .unsupportedContent) }
            try EditingValueAdmission.text(batesPrefix, limit: 64); try EditingValueAdmission.text(batesSuffix, limit: 64)
        } else {
            guard batesPrefix == nil, batesSuffix == nil, batesStart == nil, batesPadding == nil else {
                throw OperationError(code: .unsupportedContent)
            }
        }
    }
}
nonisolated struct MetadataFieldsValue: Codable, Sendable, Equatable {
    let title: String?; let author: String?; let subject: String?; let keywords: [String]?
    func validate() throws(OperationError) {
        for value in [title, author, subject].compactMap({ $0 }) { try EditingValueAdmission.text(value, limit: 4096) }
        if let keywords {
            guard keywords.count <= 64 else { throw OperationError(code: .resourceLimit) }
            for keyword in keywords { try EditingValueAdmission.text(keyword, limit: 4096, required: true) }
        }
    }
}
nonisolated enum EditingCommand: Codable, Sendable, Equatable {
    case hitTest(pageID: PageID, point: PDFPoint)
    case addText(pageID: PageID, text: String, origin: PDFPoint, style: TextStyleValue?)
    case changeText(token: SelectionToken, text: String)
    case formatText(token: SelectionToken, style: TextStyleValue)
    case removeElement(token: SelectionToken)
    case addImage(pageID: PageID, bounds: PDFQuad, resourceID: UUID)
    case replaceImage(token: SelectionToken, resourceID: UUID)
    case cropImage(token: SelectionToken, crop: PDFRect)
    case rotateImage(token: SelectionToken, degrees: Int)
    case moveImage(token: SelectionToken, bounds: PDFQuad)
    case extractImage(token: SelectionToken)
    case addLink(pageID: PageID, bounds: PDFQuad, target: LinkTargetValue)
    case changeLink(token: SelectionToken, target: LinkTargetValue)
    case addAttachment(pageID: PageID, fileName: String, resourceID: UUID)
    case setPresentation(spec: PresentationSpecValue)
    case removePresentation(elementID: UUID)
    case setMetadata(fields: MetadataFieldsValue)
    case setPageCrop(pageIDs: [PageID], cropBox: PDFRect)

    func validate() throws(OperationError) {
        switch self {
        case .hitTest(_, let point): try EditingValueAdmission.point(point)
        case .addText(_, let text, let origin, let style):
            try EditingValueAdmission.text(text, limit: 4096, required: true)
            try EditingValueAdmission.point(origin); try style?.validate()
        case .changeText(let token, let text):
            try EditingValueAdmission.token(token); try EditingValueAdmission.text(text, limit: 4096, required: true)
        case .formatText(let token, let style): try EditingValueAdmission.token(token); try style.validate()
        case .removeElement(let token), .extractImage(let token), .replaceImage(let token, _):
            try EditingValueAdmission.token(token)
        case .addImage(_, let bounds, _): try EditingValueAdmission.quad(bounds)
        case .cropImage(let token, let crop): try EditingValueAdmission.token(token); try EditingValueAdmission.rect(crop)
        case .rotateImage(let token, let degrees):
            try EditingValueAdmission.token(token)
            guard [90, 180, 270].contains(degrees) else { throw OperationError(code: .unsupportedContent) }
        case .moveImage(let token, let bounds): try EditingValueAdmission.token(token); try EditingValueAdmission.quad(bounds)
        case .addLink(_, let bounds, let target): try EditingValueAdmission.quad(bounds); try target.validate()
        case .changeLink(let token, let target): try EditingValueAdmission.token(token); try target.validate()
        case .addAttachment(_, let name, _):
            try EditingValueAdmission.text(name, limit: 255, required: true)
            guard !name.contains("/"), !name.contains("\\"), !name.contains("\0"), !name.hasPrefix(".") else {
                throw OperationError(code: .unsupportedContent)
            }
        case .setPresentation(let spec): try spec.validate()
        case .removePresentation: break
        case .setMetadata(let fields): try fields.validate()
        case .setPageCrop(let pageIDs, let cropBox): try EditingValueAdmission.pages(pageIDs); try EditingValueAdmission.rect(cropBox)
        }
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["hitTest", "addText", "changeText", "formatText",
            "removeElement", "addImage", "replaceImage", "cropImage", "rotateImage", "moveImage", "extractImage",
            "addLink", "changeLink", "addAttachment", "setPresentation", "removePresentation", "setMetadata", "setPageCrop"])
        guard c.allKeys.count == 1, let key = c.allKeys.first else { throw OperationError(code: .unsupportedContent) }
        let p = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        try WorkerTransportCodec.refuseNulls(p)
        func page() throws -> PageID { PageID(rawValue: try p.value(FoundationUUIDPayload.self, "pageID").rawValue) }
        func token() throws -> SelectionToken { try p.value(SelectionToken.self, "token") }
        switch key.stringValue {
        case "hitTest":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["pageID", "point"])
            self = .hitTest(pageID: try page(), point: try p.value(PDFPoint.self, "point"))
        case "addText":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["pageID", "text", "origin", "style"])
            self = .addText(pageID: try page(), text: try p.value(String.self, "text"), origin: try p.value(PDFPoint.self, "origin"),
                style: try p.optional(TextStyleValue.self, "style"))
        case "changeText":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["token", "text"])
            self = .changeText(token: try token(), text: try p.value(String.self, "text"))
        case "formatText":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["token", "style"])
            self = .formatText(token: try token(), style: try p.value(TextStyleValue.self, "style"))
        case "removeElement":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["token"])
            self = .removeElement(token: try token())
        case "addImage":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["pageID", "bounds", "resourceID"])
            self = .addImage(pageID: try page(), bounds: try p.value(PDFQuad.self, "bounds"), resourceID: try p.value(UUID.self, "resourceID"))
        case "replaceImage":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["token", "resourceID"])
            self = .replaceImage(token: try token(), resourceID: try p.value(UUID.self, "resourceID"))
        case "cropImage":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["token", "crop"])
            self = .cropImage(token: try token(), crop: try p.value(EditingRectPayload.self, "crop").value)
        case "rotateImage":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["token", "degrees"])
            self = .rotateImage(token: try token(), degrees: try p.value(Int.self, "degrees"))
        case "moveImage":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["token", "bounds"])
            self = .moveImage(token: try token(), bounds: try p.value(PDFQuad.self, "bounds"))
        case "extractImage":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["token"])
            self = .extractImage(token: try token())
        case "addLink":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["pageID", "bounds", "target"])
            self = .addLink(pageID: try page(), bounds: try p.value(PDFQuad.self, "bounds"), target: try p.value(LinkTargetValue.self, "target"))
        case "changeLink":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["token", "target"])
            self = .changeLink(token: try token(), target: try p.value(LinkTargetValue.self, "target"))
        case "addAttachment":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["pageID", "fileName", "resourceID"])
            self = .addAttachment(pageID: try page(), fileName: try p.value(String.self, "fileName"), resourceID: try p.value(UUID.self, "resourceID"))
        case "setPresentation":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["spec"])
            self = .setPresentation(spec: try p.value(PresentationSpecValue.self, "spec"))
        case "removePresentation":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["elementID"])
            self = .removePresentation(elementID: try p.value(UUID.self, "elementID"))
        case "setMetadata":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["fields"])
            self = .setMetadata(fields: try p.value(MetadataFieldsValue.self, "fields"))
        default:
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["pageIDs", "cropBox"])
            self = .setPageCrop(pageIDs: try p.value([FoundationUUIDPayload].self, "pageIDs").map { PageID(rawValue: $0.rawValue) },
                cropBox: try p.value(EditingRectPayload.self, "cropBox").value)
        }
        try validate()
    }
}

nonisolated enum EditingElementKind: String, Codable, Sendable, CaseIterable { case text, image, link, attachment }
/// Revision-bound descriptor only. T032 owns the full content/presentation model.
nonisolated struct EditingElementValue: Codable, Sendable, Equatable {
    let token: SelectionToken
    let kind: EditingElementKind
    let bounds: PDFQuad
    let editable: Bool
    let editabilityReason: String?
    let sharedResourceID: UUID?
    func validate() throws(OperationError) {
        try EditingValueAdmission.token(token); try EditingValueAdmission.quad(bounds)
        if let editabilityReason { try EditingValueAdmission.text(editabilityReason, limit: 4096, required: true) }
        guard editable || editabilityReason != nil else { throw OperationError(code: .unsupportedContent) }
    }
}
nonisolated struct EditingHitTestResult: Codable, Sendable, Equatable {
    let sessionID: SessionID
    let revisionID: RevisionID
    let pageID: PageID
    let elements: [EditingElementValue]
}
nonisolated struct EditingMutationResult: Codable, Sendable, Equatable {
    let sessionID: SessionID
    let delta: EditDelta
    let pageMapping: PageMapping?
    let jointTransaction: MultiDocumentRevisionTransaction?

    // Preserve every existing two-argument call and its exact encoded shape.
    init(sessionID: SessionID, delta: EditDelta, pageMapping: PageMapping? = nil,
         jointTransaction: MultiDocumentRevisionTransaction? = nil) {
        self.sessionID = sessionID; self.delta = delta
        self.pageMapping = pageMapping; self.jointTransaction = jointTransaction
    }
    func validate() throws(OperationError) {
        try delta.validate()
        guard pageMapping == nil || jointTransaction == nil else { throw OperationError(code: .unsupportedContent) }
        try pageMapping?.validate(sessionID: sessionID, delta: delta)
        try jointTransaction?.validate(sessionID: sessionID, delta: delta)
    }
}

extension PDFColorValue {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["red", "green", "blue", "alpha"])
        self.init(red: try c.value(Double.self, "red"), green: try c.value(Double.self, "green"),
            blue: try c.value(Double.self, "blue"), alpha: try c.value(Double.self, "alpha"))
        try validate()
    }
}
extension TextStyleValue {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["fontName", "fontSize", "color", "alignment"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(fontName: try c.value(String.self, "fontName"), fontSize: try c.value(Double.self, "fontSize"),
            color: try c.optional(PDFColorValue.self, "color"), alignment: try c.optional(TextAlignmentValue.self, "alignment"))
        try validate()
    }
}
extension PresentationSpecValue {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["elementID", "kind", "pageIDs", "value", "style", "color",
            "opacity", "position", "batesPrefix", "batesSuffix", "batesStart", "batesPadding"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(elementID: try c.value(UUID.self, "elementID"), kind: try c.value(PresentationKindValue.self, "kind"),
            pageIDs: try c.value([FoundationUUIDPayload].self, "pageIDs").map { PageID(rawValue: $0.rawValue) },
            value: try c.value(String.self, "value"), style: try c.optional(TextStyleValue.self, "style"),
            color: try c.optional(PDFColorValue.self, "color"), opacity: try c.value(Double.self, "opacity"),
            position: try c.optional(PDFPoint.self, "position"), batesPrefix: try c.optional(String.self, "batesPrefix"),
            batesSuffix: try c.optional(String.self, "batesSuffix"), batesStart: try c.optional(Int.self, "batesStart"),
            batesPadding: try c.optional(Int.self, "batesPadding"))
        try validate()
    }
}
extension MetadataFieldsValue {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["title", "author", "subject", "keywords"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(title: try c.optional(String.self, "title"), author: try c.optional(String.self, "author"),
            subject: try c.optional(String.self, "subject"), keywords: try c.optional([String].self, "keywords"))
        try validate()
    }
}
extension EditingElementValue {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["token", "kind", "bounds", "editable", "editabilityReason", "sharedResourceID"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(token: try c.value(SelectionToken.self, "token"), kind: try c.value(EditingElementKind.self, "kind"),
            bounds: try c.value(PDFQuad.self, "bounds"), editable: try c.value(Bool.self, "editable"),
            editabilityReason: try c.optional(String.self, "editabilityReason"), sharedResourceID: try c.optional(UUID.self, "sharedResourceID"))
        try validate()
    }
}
extension EditingHitTestResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["sessionID", "revisionID", "pageID", "elements"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(sessionID: SessionID(rawValue: try c.value(FoundationUUIDPayload.self, "sessionID").rawValue),
            revisionID: RevisionID(rawValue: try c.value(FoundationUUIDPayload.self, "revisionID").rawValue),
            pageID: PageID(rawValue: try c.value(FoundationUUIDPayload.self, "pageID").rawValue),
            elements: try c.value([EditingElementValue].self, "elements"))
        guard elements.count <= 10_000 else { throw OperationError(code: .resourceLimit) }
        for element in elements {
            try element.validate()
            guard element.token.sessionID == sessionID, element.token.revisionID == revisionID, element.token.pageID == pageID else {
                throw OperationError(code: .revisionConflict)
            }
        }
    }
}
extension EditingMutationResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["sessionID", "delta", "pageMapping", "jointTransaction"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(sessionID: SessionID(rawValue: try c.value(FoundationUUIDPayload.self, "sessionID").rawValue),
            delta: try c.value(EditDelta.self, "delta"), pageMapping: try c.optional(PageMapping.self, "pageMapping"),
            jointTransaction: try c.optional(MultiDocumentRevisionTransaction.self, "jointTransaction"))
        try validate()
    }
}

/// Bounded value admission only; no file access or editing implementation.
private nonisolated enum EditingValueAdmission {
    static func text(_ value: String, limit: Int, required: Bool = false) throws(OperationError) {
        guard value.utf8.count <= limit else { throw OperationError(code: .resourceLimit) }
        guard !required || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OperationError(code: .unsupportedContent)
        }
    }
    static func point(_ point: PDFPoint) throws(OperationError) {
        guard point.x.isFinite, point.y.isFinite else { throw OperationError(code: .unsupportedContent) }
    }
    static func rect(_ rect: PDFRect) throws(OperationError) {
        guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite,
              rect.width > 0, rect.height > 0, (rect.x + rect.width).isFinite, (rect.y + rect.height).isFinite else {
            throw OperationError(code: .unsupportedContent)
        }
    }
    static func quad(_ quad: PDFQuad) throws(OperationError) {
        let points = [quad.lowerLeft, quad.lowerRight, quad.upperRight, quad.upperLeft]
        for p in points { try point(p) }
        let xs = points.map(\.x), ys = points.map(\.y)
        let width = xs.max()! - xs.min()!, height = ys.max()! - ys.min()!
        // Reject collapsed/collinear quads as well as zero bounding dimensions.
        let area = zip(points, Array(points.dropFirst()) + [points[0]]).reduce(0.0) {
            $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y
        }
        guard width.isFinite, height.isFinite, width > 0, height > 0, area.isFinite, abs(area) > 0 else {
            throw OperationError(code: .unsupportedContent)
        }
    }
    static func pages(_ pages: [PageID]) throws(OperationError) {
        guard pages.count <= 1000 else { throw OperationError(code: .resourceLimit) }
        guard !pages.isEmpty, Set(pages).count == pages.count else { throw OperationError(code: .unsupportedContent) }
    }
    static func token(_ token: SelectionToken) throws(OperationError) {
        try token.validatePayload()
        guard !token.boundingQuads.isEmpty else { throw OperationError(code: .unsupportedContent) }
        for q in token.boundingQuads { try quad(q) }
    }
}
/// Preserve the existing PDFRect wire shape while closing editing's nested payload.
private nonisolated struct EditingRectPayload: Decodable {
    let value: PDFRect
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["x", "y", "width", "height"])
        value = PDFRect(x: try c.value(Double.self, "x"), y: try c.value(Double.self, "y"),
            width: try c.value(Double.self, "width"), height: try c.value(Double.self, "height"))
    }
}
