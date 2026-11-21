import CryptoKit
import Foundation

/// A separate transport version; the legacy v1 request/reply grammar stays closed.
nonisolated enum FoundationStagePhase: String, Codable, Sendable {
    case inspect, roundTrip, readerInspect, readerQuery, readerBookmark, readerRender, compare
    case textInspect, textPreview, textEdit, imageInspect, imageEdit, imageExtract
    case contentInspect, contentEdit, presentationInspect, presentationEdit, pageTransform
    #if DEBUG
    case redactionPrepare, redactionApply
    #endif
    var requiresStage: Bool {
        #if DEBUG
        if self == .redactionPrepare { return false }
        #endif
        return self != .compare && self != .inspect && self != .readerInspect && self != .readerQuery
            && self != .textInspect && self != .textPreview && self != .imageInspect && self != .contentInspect && self != .presentationInspect
    }
}

/// Fixed by operation kind, never by a wire value or elapsed-time progress.
/// 90s provisionally covers the observed ~26s cold accurate Vision load plus
/// bounded page/composition/verification work. Native qualification is required.
nonisolated enum FoundationOperationKind: String, Codable, Sendable {
    case standard, accurateOCR
    var workerSeconds: UInt64 { self == .accurateOCR ? 90 : 12 }
    static let cancellationSeconds: UInt64 = 12
    func hostWait(standard: Duration) -> Duration {
        self == .accurateOCR ? .seconds(98) : standard // 90s worker + existing 8s transport margin.
    }
}

/// The job owns the timer; this value only decides whether a callback still
/// owns termination. Monotonic ticks are injectable for deterministic tests.
nonisolated struct FoundationOperationDeadline: Sendable {
    nonisolated struct Ticket: Sendable, Equatable { let token: UUID; let generation: UInt64 }
    let token: UUID
    private(set) var generation: UInt64 = 0
    private(set) var deadline: UInt64
    private(set) var cancelled = false
    private(set) var terminal = false
    var ticket: Ticket { Ticket(token: token, generation: generation) }
    init(token: UUID, kind: FoundationOperationKind, now: UInt64) {
        self.token = token
        deadline = Self.after(now, seconds: kind.workerSeconds)
    }
    mutating func cancel(now: UInt64) {
        guard !terminal, !cancelled else { return }
        cancelled = true; generation += 1
        deadline = min(deadline, Self.after(now, seconds: FoundationOperationKind.cancellationSeconds))
    }
    mutating func finish() { terminal = true; generation += 1 }
    func ownsExpiration(_ ticket: Ticket, now: UInt64) -> Bool {
        !terminal && ticket == self.ticket && now >= deadline
    }
    private static func after(_ now: UInt64, seconds: UInt64) -> UInt64 {
        let (value, overflow) = now.addingReportingOverflow(seconds * 1_000_000_000)
        return overflow ? UInt64.max : value
    }
}

/// Explicit user acknowledgement, never inferred from authentication or a signature count.
nonisolated struct FoundationSignatureConsent: Codable, Sendable, Equatable {
    let request: OperationRequest
    let input: RevisionBinding
    let action: PermissionAction

    init(_ consent: SignatureInvalidationConsent) {
        request = consent.acknowledging.request
        input = consent.acknowledging.input
        action = consent.acknowledging.action
    }
    var ephemeral: SignatureInvalidationConsent {
        SignatureInvalidationConsent(acknowledging: SignatureInvalidationWarning(request: request, input: input, action: action))
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["request", "input", "action"])
        try WorkerTransportCodec.refuseNulls(c)
        request = try c.value(OperationRequest.self, "request")
        input = try c.value(RevisionBinding.self, "input")
        action = try c.value(PermissionAction.self, "action")
    }
}

nonisolated struct FoundationStageRequest: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let transport: WorkerTransportRequest
    let manifest: PageManifest
    let phase: FoundationStagePhase
    let consent: FoundationSignatureConsent?
    let readerBookmarks: [ReaderBookmark]?
    var comparisonManifests: [PageManifest]? = nil
    var readerRender: ReaderRenderRequest? = nil
    var textEditing: T033TextOptions? = nil
    var imageResources: [SelectedImageResource]? = nil
    var imageExtractionDestinationID: UUID? = nil
    var linkAttachmentResources: [SelectedAttachmentResource]? = nil
    var presentation: PresentationEditingOptions? = nil
    var pageTransform: PageTransformCatalog? = nil
    #if DEBUG
    var redaction: FoundationRedactionPayload? = nil
    #endif

    init(transport: WorkerTransportRequest, manifest: PageManifest, phase: FoundationStagePhase,
         consent: FoundationSignatureConsent? = nil, readerBookmarks: [ReaderBookmark]? = nil) {
        schemaVersion = 2; self.transport = transport; self.manifest = manifest
        self.phase = phase; self.consent = consent; self.readerBookmarks = readerBookmarks
    }
    func validate() throws {
        guard schemaVersion == 2 else { throw OperationError(code: .unsupportedFormat) }
        try WorkerTransportCodec.validate(transport)
        _ = try manifest.validated()
        try validateEditingSidebands()
        if phase == .compare { try validateComparison(); return }
        guard comparisonManifests == nil else { throw OperationError(code: .unsupportedContent) }
        if phase == .pageTransform { _ = try PageTransformAdmission.layout(self); return }
        if phase.isEditingStage { try validateEditing(); return }
        if phase == .readerInspect || phase == .readerQuery || phase == .readerBookmark || phase == .readerRender {
            try validateReader(); return
        }
        guard readerBookmarks == nil, readerRender == nil else { throw OperationError(code: .unsupportedContent) }
        guard !manifest.pageIDs.isEmpty, manifest.pageIDs.count <= 1_000,
              transport.sources.count == 1, (transport.operation.additionalSources ?? []).isEmpty,
              transport.operation.consentReceipt == nil else { throw OperationError(code: .unsupportedContent) }
        guard case .foundationRoundTrip(let pages) = transport.operation.command else {
            throw OperationError(code: .unsupportedContent)
        }
        _ = try pages.validated(in: manifest)
        guard pages.pageIDs.count <= 64, Set(pages.pageIDs).count == pages.pageIDs.count else {
            throw OperationError(code: .resourceLimit)
        }
        if let output = transport.operation.outputIntent {
            guard output.intent == .newCopy, output.input == transport.sources[0].revision else {
                throw OperationError(code: .permissionDenied)
            }
        }
        #if DEBUG
        if let redaction {
            guard phase == .redactionPrepare || phase == .redactionApply,
                  pages.pageIDs == manifest.pageIDs else { throw OperationError(code: .unsupportedContent) }
            try redaction.validate(for: self)
        } else if phase == .redactionPrepare || phase == .redactionApply {
            throw OperationError(code: .unsupportedContent)
        }
        #endif
        if let consent {
            guard phase == .roundTrip, consent.request == transport.operation,
                  consent.input == transport.sources[0].revision, consent.action == .edit else {
                throw OperationError(code: .permissionDenied)
            }
        }
    }
    var regenerationIndices: [Int] {
        guard case .foundationRoundTrip(let range) = transport.operation.command else { return [] }
        return range.pageIDs.compactMap { manifest.pageIDs.firstIndex(of: $0) }
    }
    init(from decoder: any Decoder) throws {
        #if DEBUG
        let keys: Set<String> = ["schemaVersion", "transport", "manifest", "phase", "consent", "redaction", "readerBookmarks", "readerRender", "textEditing", "imageResources", "imageExtractionDestinationID", "linkAttachmentResources", "presentation", "pageTransform", "comparisonManifests"]
        #else
        let keys: Set<String> = ["schemaVersion", "transport", "manifest", "phase", "consent", "readerBookmarks", "readerRender", "textEditing", "imageResources", "imageExtractionDestinationID", "linkAttachmentResources", "presentation", "pageTransform", "comparisonManifests"]
        #endif
        let c = try FoundationValueAdmission.container(decoder, keys: keys)
        try WorkerTransportCodec.refuseNulls(c)
        schemaVersion = try c.value(Int.self, "schemaVersion")
        transport = try c.value(WorkerTransportRequest.self, "transport")
        // Decode PageManifest strictly here without changing persisted v1 behavior.
        let m = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("manifest"))
        try FoundationValueAdmission.refuseUnknownKeys(m, allowed: ["pageIDs"])
        manifest = PageManifest(pageIDs: try m.value([FoundationUUIDPayload].self, "pageIDs").map { PageID(rawValue: $0.rawValue) })
        comparisonManifests = try c.optional(ComparisonManifestList.self, "comparisonManifests")?.values
        phase = try c.value(FoundationStagePhase.self, "phase")
        consent = try c.optional(FoundationSignatureConsent.self, "consent")
        readerBookmarks = try c.optional([ReaderBookmark].self, "readerBookmarks")
        readerRender = try c.optional(ReaderRenderRequest.self, "readerRender")
        textEditing = try c.optional(T033TextOptions.self, "textEditing")
        imageResources = try c.optional([SelectedImageResource].self, "imageResources")
        imageExtractionDestinationID = try c.optional(UUID.self, "imageExtractionDestinationID")
        linkAttachmentResources = try c.optional([SelectedAttachmentResource].self, "linkAttachmentResources")
        presentation = try c.optional(PresentationEditingOptions.self, "presentation")
        pageTransform = try c.optional(PageTransformCatalog.self, "pageTransform")
        #if DEBUG
        redaction = try c.optional(FoundationRedactionPayload.self, "redaction")
        #endif
        try validate()
    }
}

/// Observed facts from one exact input, not an input granting native authority.
nonisolated struct FoundationStageInspection: Codable, Sendable, Equatable {
    let source: WorkerSourceDescriptor
    let permissions: PermissionSnapshot
    let securityRevision: Int
    let authoredPermissions: UInt32
    let signatureCount: Int
    let certificationPermissions: [UInt32]
    let pageCount: Int

    var policy: PermissionInspection {
        PermissionInspection(source: source, permissions: permissions,
            certificateSignatures: signatureCount < 0 ? .unknown : (signatureCount == 0 ? .absent : .present))
    }
    func validate(for request: FoundationStageRequest) throws {
        let metadataImport = request.phase == .readerInspect && request.manifest.pageIDs.isEmpty
        guard source == request.transport.sources.first, (1...1_000).contains(pageCount),
              metadataImport || pageCount == request.manifest.pageIDs.count,
              signatureCount >= 0, signatureCount <= 64, certificationPermissions.count == signatureCount,
              certificationPermissions.allSatisfy({ (0...3).contains($0) }),
              securityRevision == -1 || (2...6).contains(securityRevision),
              permissions.encrypted == (securityRevision != -1), !permissions.locked,
              !permissions.encrypted || permissions.authenticatedRole != .none else {
            throw OperationError(code: .verificationFailed)
        }
    }
    init(source: WorkerSourceDescriptor, permissions: PermissionSnapshot, securityRevision: Int,
         authoredPermissions: UInt32, signatureCount: Int, certificationPermissions: [UInt32], pageCount: Int) {
        self.source = source; self.permissions = permissions; self.securityRevision = securityRevision
        self.authoredPermissions = authoredPermissions; self.signatureCount = signatureCount
        self.certificationPermissions = certificationPermissions; self.pageCount = pageCount
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["source", "permissions", "securityRevision", "authoredPermissions", "signatureCount", "certificationPermissions", "pageCount"])
        try WorkerTransportCodec.refuseNulls(c)
        source = try c.value(WorkerSourceDescriptor.self, "source")
        let p = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("permissions"))
        try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["encrypted", "locked", "authenticatedRole", "canCopy", "canEdit", "canAnnotate", "canFill", "canSign", "canPrint"])
        permissions = PermissionSnapshot(encrypted: try p.value(Bool.self, "encrypted"), locked: try p.value(Bool.self, "locked"),
            authenticatedRole: try p.value(AuthenticatedRole.self, "authenticatedRole"), canCopy: try p.value(Bool.self, "canCopy"),
            canEdit: try p.value(Bool.self, "canEdit"), canAnnotate: try p.value(Bool.self, "canAnnotate"),
            canFill: try p.value(Bool.self, "canFill"), canSign: try p.value(Bool.self, "canSign"), canPrint: try p.value(Bool.self, "canPrint"))
        securityRevision = try c.value(Int.self, "securityRevision"); authoredPermissions = try c.value(UInt32.self, "authoredPermissions")
        signatureCount = try c.value(Int.self, "signatureCount"); certificationPermissions = try c.value([UInt32].self, "certificationPermissions")
        pageCount = try c.value(Int.self, "pageCount")
    }
}

nonisolated struct FoundationStageCleanup: Codable, Sendable, Equatable {
    let operationID: UUID
    let stageID: UUID
    let received: Int
    let closed: Int
    init(operationID: UUID, stageID: UUID, received: Int, closed: Int) {
        self.operationID = operationID; self.stageID = stageID; self.received = received; self.closed = closed
    }
    func validate(for request: FoundationStageRequest) throws {
        let expected = request.transport.sources.count + (request.phase.requiresStage ? 1 : 0)
        guard operationID == request.transport.operation.operationID, stageID == request.transport.stage.stageID,
              received == expected, closed == received else { throw OperationError(code: .verificationFailed) }
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["operationID", "stageID", "received", "closed"])
        try WorkerTransportCodec.refuseNulls(c)
        operationID = try c.value(UUID.self, "operationID"); stageID = try c.value(UUID.self, "stageID")
        received = try c.value(Int.self, "received"); closed = try c.value(Int.self, "closed")
    }
}

nonisolated struct FoundationStageReply: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let operationID: UUID
    let sessionID: SessionID
    let revision: RevisionBinding
    let stageID: UUID
    let inspection: FoundationStageInspection?
    let stage: WorkerStageReceipt?
    let error: OperationError?
    /// Absent on unclean teardown; a returned RPC is never a drain receipt.
    let cleanup: FoundationStageCleanup?
    var comparison: CompareResult? = nil
    var readerQuery: ReaderQueryResult? = nil
    var readerBookmarks: [ReaderBookmark]? = nil
    var readerDescription: ReaderDocumentDescription? = nil
    var readerRender: ReaderRenderResult? = nil
    var textEditing: T033TextResult? = nil
    var imageElement: ContentElement? = nil
    var imageExtraction: ImageExtractionArtifact? = nil
    var contentElements: [ContentElement]? = nil
    var importedPresentations: [ImportedPresentationSelector]? = nil
    var pageTransform: PageTransformResult? = nil
    #if DEBUG
    var redactionReview: FoundationRedactionReview? = nil
    var redactionVerification: FoundationRedactionVerification? = nil
    #endif

    func validate(for request: FoundationStageRequest) throws {
        try request.validate()
        guard schemaVersion == 2, operationID == request.transport.operation.operationID,
              sessionID == request.transport.operation.sessionID, revision == request.transport.sources[0].revision,
              stageID == request.transport.stage.stageID, let cleanup else { throw OperationError(code: .verificationFailed) }
        try cleanup.validate(for: request)
        guard request.phase == .pageTransform || pageTransform == nil else { throw OperationError(code: .verificationFailed) }
        if request.phase == .compare { try validateComparisonPayload(for: request); return }
        guard comparison == nil else { throw OperationError(code: .verificationFailed) }
        guard request.phase == .presentationInspect || importedPresentations == nil else { throw OperationError(code: .verificationFailed) }
        #if DEBUG
        if error != nil || request.redaction == nil {
            guard redactionReview == nil, redactionVerification == nil else { throw OperationError(code: .verificationFailed) }
        }
        #endif
        if request.phase.isEditingStage { try validateEditingPayload(for: request); return }
        guard textEditing == nil, imageElement == nil, imageExtraction == nil, contentElements == nil else {
            throw OperationError(code: .verificationFailed)
        }
        if request.phase == .readerInspect || request.phase == .readerQuery || request.phase == .readerBookmark || request.phase == .readerRender {
            try validateReader(for: request); return
        }
        guard readerQuery == nil, readerBookmarks == nil, readerDescription == nil, readerRender == nil else {
            throw OperationError(code: .verificationFailed)
        }
        if request.phase == .pageTransform {
            if error != nil {
                guard stage == nil, inspection == nil, pageTransform == nil else { throw OperationError(code: .verificationFailed) }
            } else {
                guard let inspection, let stage, let pageTransform, let first = pageTransform.outputs.first else {
                    throw OperationError(code: .verificationFailed)
                }
                try inspection.validate(for: request)
                try PageTransformAdmission.validate(pageTransform, for: request)
                let hash = SHA256.hash(data: first.bytes).map { String(format: "%02x", $0) }.joined()
                guard stage.byteCount == first.bytes.count, stage.contentHash == hash,
                      stage.byteCount <= request.transport.stage.byteLimit else { throw OperationError(code: .verificationFailed) }
                guard try JSONEncoder().encode(self).count <= WorkerTransportCodec.maximumWireBytes else {
                    throw OperationError(code: .resourceLimit)
                }
            }
            return
        }
        if error != nil {
            guard stage == nil, inspection == nil else { throw OperationError(code: .verificationFailed) }
        } else {
            guard let inspection else { throw OperationError(code: .verificationFailed) }
            try inspection.validate(for: request)
            #if DEBUG
            if let payload = request.redaction {
                guard let review = redactionReview, review.request == payload.request else { throw OperationError(code: .verificationFailed) }
                try review.validate()
                if request.phase == .redactionPrepare {
                    guard stage == nil, redactionVerification == nil else { throw OperationError(code: .verificationFailed) }
                } else {
                    guard let stage, stage.byteCount > 0, stage.byteCount <= request.transport.stage.byteLimit,
                          let verified = redactionVerification, let exact = payload.review, exact == review,
                          let consent = payload.consent else { throw OperationError(code: .verificationFailed) }
                    try consent.validate(review: exact)
                    try verified.validate(review: exact, receipt: stage)
                }
                return
            }
            #endif
            if request.phase == .inspect {
                guard stage == nil else { throw OperationError(code: .verificationFailed) }
            } else {
                guard let stage, stage.byteCount > 0, stage.byteCount <= request.transport.stage.byteLimit else {
                    throw OperationError(code: .verificationFailed)
                }
                try FoundationValueAdmission.hash(stage.contentHash)
            }
        }
    }
    static func decode(_ bytes: Data, for request: FoundationStageRequest) throws -> Self {
        let value = try WorkerTransportCodec.decode(Self.self, bytes)
        try value.validate(for: request); return value
    }
    init(schemaVersion: Int = 2, operationID: UUID, sessionID: SessionID, revision: RevisionBinding, stageID: UUID,
         inspection: FoundationStageInspection?, stage: WorkerStageReceipt?, error: OperationError?, cleanup: FoundationStageCleanup?) {
        self.schemaVersion = schemaVersion; self.operationID = operationID; self.sessionID = sessionID
        self.revision = revision; self.stageID = stageID; self.inspection = inspection; self.stage = stage
        self.error = error; self.cleanup = cleanup
    }
    init(from decoder: any Decoder) throws {
        #if DEBUG
        let keys: Set<String> = ["schemaVersion", "operationID", "sessionID", "revision", "stageID", "inspection", "stage", "error", "cleanup", "redactionReview", "redactionVerification", "readerQuery", "readerBookmarks", "readerDescription", "readerRender", "textEditing", "imageElement", "imageExtraction", "contentElements", "importedPresentations", "pageTransform", "comparison"]
        #else
        let keys: Set<String> = ["schemaVersion", "operationID", "sessionID", "revision", "stageID", "inspection", "stage", "error", "cleanup", "readerQuery", "readerBookmarks", "readerDescription", "readerRender", "textEditing", "imageElement", "imageExtraction", "contentElements", "importedPresentations", "pageTransform", "comparison"]
        #endif
        let c = try FoundationValueAdmission.container(decoder, keys: keys)
        try WorkerTransportCodec.refuseNulls(c)
        schemaVersion = try c.value(Int.self, "schemaVersion"); operationID = try c.value(UUID.self, "operationID")
        sessionID = SessionID(rawValue: try c.value(FoundationUUIDPayload.self, "sessionID").rawValue)
        revision = try c.value(RevisionBinding.self, "revision"); stageID = try c.value(UUID.self, "stageID")
        inspection = try c.optional(FoundationStageInspection.self, "inspection"); stage = try c.optional(WorkerStageReceipt.self, "stage")
        if c.contains(FoundationValueKey("error")) {
            let e = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("error"))
            try FoundationValueAdmission.refuseUnknownKeys(e, allowed: ["code"])
            error = OperationError(code: try e.value(OperationErrorCode.self, "code"))
        } else { error = nil }
        comparison = try c.optional(CompareResult.self, "comparison")
        cleanup = try c.optional(FoundationStageCleanup.self, "cleanup")
        readerQuery = try c.optional(ReaderQueryResult.self, "readerQuery")
        readerBookmarks = try c.optional([ReaderBookmark].self, "readerBookmarks")
        readerDescription = try c.optional(ReaderDocumentDescription.self, "readerDescription")
        readerRender = try c.optional(ReaderRenderResult.self, "readerRender")
        textEditing = try c.optional(T033TextResult.self, "textEditing")
        imageElement = try c.optional(ContentElement.self, "imageElement")
        imageExtraction = try c.optional(ImageExtractionArtifact.self, "imageExtraction")
        contentElements = try c.optional([ContentElement].self, "contentElements")
        importedPresentations = try c.optional([ImportedPresentationSelector].self, "importedPresentations")
        pageTransform = try c.optional(PageTransformResult.self, "pageTransform")
        #if DEBUG
        redactionReview = try c.optional(FoundationRedactionReview.self, "redactionReview")
        redactionVerification = try c.optional(FoundationRedactionVerification.self, "redactionVerification")
        #endif
    }
}

/// Neither Codable nor printable secret material. Retained only for one user operation.
nonisolated struct EphemeralPDFCredential: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let bytes: Data
    init(password: String) throws {
        let bytes = Data(password.utf8)
        guard bytes.count <= 1_024, !bytes.contains(0) else { throw OperationError(code: .unsupportedContent) }
        self.bytes = bytes
    }
    init(wireBytes: Data) throws {
        guard wireBytes.count <= 1_024, !wireBytes.contains(0), String(data: wireBytes, encoding: .utf8) != nil else {
            throw OperationError(code: .unsupportedContent)
        }
        bytes = wireBytes
    }
    func withBytes<T>(_ body: (Data) throws -> T) rethrows -> T { try body(bytes) }
    func withPassword<T>(_ body: (String) throws -> T) rethrows -> T {
        try body(String(decoding: bytes, as: UTF8.self))
    }
    var description: String { "EphemeralPDFCredential(redacted)" }
    var debugDescription: String { description }
}

#if DEBUG
/// Sideband on the existing DEBUG control selector only. Never decoded as a
/// document command, permission fact, stage receipt or cleanup acknowledgement.
nonisolated enum FoundationQualificationMode: String, Codable, Sendable {
    case redactionBeforeVerifier, redactionAfterVerification, redactionUnresponsive
    case redactionAppendTrailingByte, redactionCorruptImage, redactionVerifierPixel
    case nativeEntered, afterWrite, beforeRollback, beforeClose, stallRollback, stallClose
    case numericEquivalent, changedNumber, missingKey, arrayOrder, changedString, changedStream
    case changedStreamFormat, changedType, booleanNumber
    case loseMetadata, loseForm, loseLink, reversePages
    case readerColorTokenLoss, readerOutlineFlagsLoss, readerOutlinePrivateLoss
    case t033RawXObjectAddition, t034RawXObjectAddition
    case t035RawIDFirstLoss, t035RawIDRemoval, t035RawIDUnrelatedPair, t035RawIDEqualForgery
    case t033LoseFont, t033LoseImage, t033LoseAnnotation, t033LoseForm, t033LoseMetadata, t033KeepOldText
    case t033ActualTextLoss, t033CMapLoss, t033GlyphLoss
    case t033RawWidthLoss, t033RawPositionLoss, t033FinalWidthLoss, t033FinalPositionLoss
    case presentationPayloadLoss, presentationUnselectedLoss
    case presentationMissingTargetOpacity, presentationWrongTargetOpacity, presentationSelectedRetainedLoss
    case presentationRawMetadataLoss, presentationRawPaintLoss, presentationRawFontLoss, presentationRawImageLoss, presentationFinalTrailerLoss
    case platformSelectedFlatten // DEBUG fixed-fixture qualification only
    // T016 DEBUG-only bounded edit feasibility on the existing signed channel.
    case editText, editSubset, editImage, editStaleHandle, editLoseUntouchedImage
    case ocrInventory, ocrSearchableEN, ocrSearchableFR, ocrSearchableDE, ocrSearchableES
    case ocrEditableEN, ocrEditableFR, ocrEditableDE, ocrEditableES
    case ocrEditSavedEN, ocrEditSavedFR, ocrEditSavedDE, ocrEditSavedES, ocrUnsupported, ocrLowConfidence, ocrAfterRecognition
    case ocrBeforeRecognition, ocrUnresponsiveRecognition, ocrAfterWrite
    func operationKind(phase: FoundationStagePhase) -> FoundationOperationKind {
        guard phase == .roundTrip else { return .standard }
        switch self {
        case .ocrSearchableEN, .ocrSearchableFR, .ocrSearchableDE, .ocrSearchableES,
             .ocrEditableEN, .ocrEditableFR, .ocrEditableDE, .ocrEditableES,
             .ocrUnsupported, .ocrLowConfidence, .ocrAfterRecognition,
             .ocrBeforeRecognition, .ocrUnresponsiveRecognition, .ocrAfterWrite: return .accurateOCR
        default: return .standard // Inventory and saved-text edits do not recognize.
        }
    }
    var isComparator: Bool {
        switch self {
        case .numericEquivalent, .changedNumber, .missingKey, .arrayOrder, .changedString,
             .changedStream, .changedStreamFormat, .changedType, .booleanNumber: true
        default: false
        }
    }
    var expectedLossCategory: String {
        switch self {
        case .loseMetadata: "structure-metadata"
        case .loseForm, .reversePages: "structure-forms"
        case .loseLink: "structure-annotations"
        default: "structure-catalog"
        }
    }
}
nonisolated enum FoundationQualificationPhase: String, Codable, Sendable {
    case running, redactionBeforeVerifierHeld, redactionVerifiedHeld, nativeHeld, writeHeld, rollbackHeld, closeHeld, ocrRecognitionPending, ocrRecognitionHeld, finished
}

/// DEBUG sideband values contain no recognized text or image data. Processed
/// pages include copied/unselected and incomplete pages; only the report/receipt
/// decides success. Recognition has no known fractional work measurement.
nonisolated struct FoundationOCRProgress: Codable, Sendable, Equatable {
    nonisolated enum Phase: String, Codable, Sendable {
        case inventory, preparing, rasterizing, recognizing, composing, verifying, candidateReady, finished, incomplete, cancelled
    }
    let phase: Phase
    let processedPages: Int
    let totalPages: Int
    let pageIndex: Int?
    var recognitionIsIndeterminate: Bool { phase == .recognizing }
    func validate() throws {
        guard (0...8).contains(totalPages), (0...totalPages).contains(processedPages),
              pageIndex.map({ (0..<totalPages).contains($0) }) ?? true else {
            throw OperationError(code: .verificationFailed)
        }
    }
}
nonisolated struct FoundationFidelityDiagnostic: Codable, Sendable, Equatable {
    let transition: String
    let category: String
    static let categories: Set<String> = ["inspection", "inspection-error", "native-rewrite-error",
        "edit-subset-review", "edit-stale-rejected", "edit-untouched-loss",
        "platform-rewrite-error", "structure-inventory-error", "platform-inventory-error",
        "structure-invalid", "structure-representation-only", "structure-root-count", "structure-root-kind",
        "structure-forms", "structure-annotations", "structure-metadata", "structure-resources", "structure-catalog",
        "structure-unknown", "platform-metadata", "platform-protection", "platform-page-count", "platform-geometry",
        "platform-text", "platform-render", "platform-unknown",
        "annotation-array", "annotation-dictionary", "annotation-AP", "annotation-AP-N", "annotation-AP-R",
        "annotation-AP-D", "annotation-AP-other-key", "annotation-P", "annotation-A", "annotation-Dest",
        "annotation-T", "annotation-V", "annotation-Contents", "annotation-NM", "annotation-M", "annotation-Rect",
        "annotation-F", "annotation-Subtype", "annotation-other-key",
        "appearance-BBox", "appearance-Matrix", "appearance-Resources", "appearance-Type", "appearance-Subtype",
        "appearance-FormType", "appearance-Filter", "appearance-DecodeParms", "appearance-Length", "appearance-unknown-key",
        "resource-Font", "resource-Font-entry", "resource-XObject", "resource-XObject-entry",
        "resource-ExtGState", "resource-ExtGState-entry", "resource-ColorSpace", "resource-ColorSpace-entry",
        "resource-Pattern", "resource-Pattern-entry", "resource-Shading", "resource-Shading-entry",
        "resource-Properties", "resource-Properties-entry", "resource-ProcSet", "resource-unknown-key",
        "resource-Font-Type", "resource-Font-Subtype", "resource-Font-BaseFont", "resource-Font-Name",
        "resource-Font-Encoding", "resource-Font-FirstChar", "resource-Font-LastChar", "resource-Font-Widths",
        "resource-Font-FontDescriptor", "resource-Font-DescendantFonts", "resource-Font-ToUnicode",
        "resource-Font-CIDSystemInfo", "resource-Font-CIDToGIDMap", "resource-Font-DW", "resource-Font-W",
        "resource-Font-DW2", "resource-Font-W2", "resource-Font-FontMatrix", "resource-Font-FontBBox",
        "resource-Font-CharProcs", "resource-Font-Resources", "resource-Font-unknown-key",
        "resource-Font-Encoding-Type", "resource-Font-Encoding-BaseEncoding", "resource-Font-Encoding-Differences",
        "resource-Font-Encoding-unknown-key", "resource-Font-FontDescriptor-Type", "resource-Font-FontDescriptor-FontName",
        "resource-Font-FontDescriptor-FontFamily", "resource-Font-FontDescriptor-FontStretch", "resource-Font-FontDescriptor-FontWeight",
        "resource-Font-FontDescriptor-Flags", "resource-Font-FontDescriptor-FontBBox", "resource-Font-FontDescriptor-ItalicAngle",
        "resource-Font-FontDescriptor-Ascent", "resource-Font-FontDescriptor-Descent", "resource-Font-FontDescriptor-CapHeight",
        "resource-Font-FontDescriptor-StemV", "resource-Font-FontDescriptor-MissingWidth", "resource-Font-FontDescriptor-FontFile",
        "resource-Font-FontDescriptor-FontFile2", "resource-Font-FontDescriptor-FontFile3", "resource-Font-FontDescriptor-CharSet",
        "resource-Font-FontDescriptor-CIDSet", "resource-Font-FontDescriptor-unknown-key",
        "fontfile2-directory-unavailable", "fontfile2-unclassified",
        "fontfile2-same-length-same-tags", "fontfile2-same-length-different-tags",
        "fontfile2-different-length-same-tags", "fontfile2-different-length-different-tags",
        "fontfile2-data-glyphs", "fontfile2-data-cmap", "fontfile2-data-metrics", "fontfile2-data-program",
        "fontfile2-data-other", "fontfile2-data-multiple-groups", "fontfile2-container-difference",
        "fontfile2-container-header", "fontfile2-container-checksum-head", "fontfile2-container-checksum-table",
        "fontfile2-container-checksum-whole", "fontfile2-container-nonzero-padding", "fontfile2-container-nonzero-gap",
        "fontfile2-container-nonzero-tail", "fontfile2-container-alignment", "fontfile2-container-DSIG",
        "fontfile2-container-table-payload",
        "fontfile2-exact-preservation-proven", "fontfile2-exact-unreadable", "fontfile2-exact-header",
        "fontfile2-exact-tags-lengths", "fontfile2-exact-checksum-values", "fontfile2-exact-head-bytes",
        "fontfile2-exact-table-bytes", "fontfile2-exact-padding", "fontfile2-exact-gap", "fontfile2-exact-tail",
        "fontfile2-exact-alignment", "fontfile2-exact-DSIG",
        "fontfile2-head-checkSumAdjustment-only", "fontfile2-head-modified-only",
        "fontfile2-head-checkSumAdjustment-modified-only", "fontfile2-decoded-identical",
        "fontfile2-synthetic-pass", "fontfile2-synthetic-fail",
        "fontfile2-container-zero-serialization", "fontfile2-container-loss-pass", "fontfile2-container-loss-fail",
        "fontfile2-container-equivalence-pass", "fontfile2-container-equivalence-red",
        "difference-shape", "difference-count", "difference-added", "difference-removed", "difference-type",
        "difference-dictionary-keys", "difference-stream-dictionary", "difference-stream-format", "difference-stream-bytes",
        "difference-string-representation", "difference-string-bytes", "difference-page-reference", "difference-number",
        "difference-boolean", "difference-name", "difference-value", "difference-equivalent-numeric"]
    var isFixed: Bool { ["input", "pdfium", "pdfkit"].contains(transition) && Self.categories.contains(category) }
}
nonisolated struct FoundationQualificationObservation: Codable, Sendable, Equatable {
    let operationID: UUID
    let processID: Int32
    let phase: FoundationQualificationPhase
    let nativeEntered: Bool
    let nativeBalanced: Bool
    let wrote: Bool
    let rollbackAttempts: Int
    let closePasses: Int
    let closedHandles: Int
    let cleanupComplete: Bool
    let activeNativeJobs: Int
    let comparatorMatched: Bool?
    let diagnostics: [FoundationFidelityDiagnostic]
    /// DEBUG synthetic-fixture evidence only; never a receipt or admission fact.
    var ocrEvidence: Data? = nil
    /// Bounded DEBUG synthetic reader fixture bytes; never a usable stage/receipt.
    var readerEvidence: Data? = nil
    var ocrProgress: FoundationOCRProgress? = nil
    var watchdogKind: FoundationOperationKind? = nil
    var watchdogGeneration: UInt64? = nil
    var cancellationRequested: Bool? = nil
    func validate(operationID: UUID, processID: Int32) throws {
        try ocrProgress?.validate()
        guard self.operationID == operationID, self.processID == processID, processID > 0,
              (ocrEvidence?.count ?? 0) <= 32_768,
              (readerEvidence?.count ?? 0) <= 32_768,
              diagnostics.count <= 4, diagnostics.allSatisfy(\.isFixed),
              (0...1).contains(rollbackAttempts), (0...1).contains(closePasses), (0...2).contains(closedHandles),
              (0...1).contains(activeNativeJobs) else { throw OperationError(code: .verificationFailed) }
    }
}
#endif

// MARK: - Closed reader v2 admission

extension FoundationStageRequest {
    nonisolated private func validateReader() throws {
        guard transport.sources.count == 1, (transport.operation.additionalSources ?? []).isEmpty,
              transport.operation.consentReceipt == nil, transport.operation.outputIntent == nil,
              consent == nil, manifest.pageIDs.count <= 1_000,
              case .reader(let command) = transport.operation.command else {
            throw OperationError(code: .unsupportedContent)
        }
        #if DEBUG
        guard redaction == nil else { throw OperationError(code: .unsupportedContent) }
        #endif
        if phase == .readerRender {
            guard let render = readerRender else { throw OperationError(code: .unsupportedContent) }
            try render.validate()
            guard case .describe = command, let readerRender, readerBookmarks == nil,
                  !manifest.pageIDs.isEmpty,
                  manifest.pageIDs.contains(readerRender.pageID),
                  transport.stage.byteLimit == Int64(readerRender.byteCount) else {
                throw OperationError(code: .unsupportedContent)
            }
            try readerRender.validate()
            return
        }
        guard readerRender == nil else { throw OperationError(code: .unsupportedContent) }
        switch (phase, command) {
        case (.readerInspect, .describe): break
        case (.readerQuery, .search), (.readerQuery, .jump), (.readerQuery, .step), (.readerQuery, .navigateBookmark),
             (.readerBookmark, .addBookmark), (.readerBookmark, .renameBookmark), (.readerBookmark, .removeBookmark):
            guard !manifest.pageIDs.isEmpty else { throw OperationError(code: .revisionConflict) }
        default: throw OperationError(code: .unsupportedContent)
        }
        // An empty map is import-only; it must not pretend to carry stable outlines.
        if manifest.pageIDs.isEmpty, readerBookmarks != nil { throw OperationError(code: .unsupportedContent) }
        if let readerBookmarks { try ReaderWireAdmission.bookmarks(readerBookmarks, manifest: manifest) }
    }
}

extension FoundationStageReply {
    nonisolated private func validateReader(for request: FoundationStageRequest) throws {
        #if DEBUG
        guard redactionReview == nil, redactionVerification == nil else { throw OperationError(code: .verificationFailed) }
        #endif
        if request.phase != .readerRender, readerRender != nil { throw OperationError(code: .verificationFailed) }
        if error != nil {
            guard inspection == nil, stage == nil, readerRender == nil, readerQuery == nil, readerBookmarks == nil,
                  readerDescription == nil else { throw OperationError(code: .verificationFailed) }
            return
        }
        guard let inspection else { throw OperationError(code: .verificationFailed) }
        try inspection.validate(for: request)
        switch request.phase {
        case .readerRender:
            guard readerQuery == nil, readerDescription == nil, readerBookmarks == nil,
                  let readerRender, let stage,
                  stage.byteCount == request.transport.stage.byteLimit else {
                throw OperationError(code: .verificationFailed)
            }
            try FoundationValueAdmission.hash(stage.contentHash)
            try readerRender.validate(for: request)
            guard stage.byteCount == Int64(readerRender.request.byteCount) else { throw OperationError(code: .verificationFailed) }
            if readerRender.visibleText != nil { try inspection.permissions.authorize(.copy) }
        case .readerInspect:
            guard stage == nil, readerQuery == nil, let readerDescription, let readerBookmarks else {
                throw OperationError(code: .verificationFailed)
            }
            try readerDescription.validate(for: request, inspection: inspection)
            try ReaderWireAdmission.bookmarks(readerBookmarks, manifest: readerDescription.manifest)
        case .readerQuery:
            guard stage == nil, readerDescription == nil, readerBookmarks == nil, let readerQuery else {
                throw OperationError(code: .verificationFailed)
            }
            try readerQuery.validate(for: request)
        case .readerBookmark:
            guard readerQuery == nil, readerDescription == nil, let readerBookmarks, let stage,
                  stage.byteCount > 0, stage.byteCount <= request.transport.stage.byteLimit else {
                throw OperationError(code: .verificationFailed)
            }
            try FoundationValueAdmission.hash(stage.contentHash)
            try ReaderWireAdmission.bookmarks(readerBookmarks, manifest: request.manifest)
            guard let before = request.readerBookmarks else { throw OperationError(code: .verificationFailed) }
            try ReaderWireAdmission.delta(request.transport.operation, before: before, after: readerBookmarks)
        default: throw OperationError(code: .verificationFailed)
        }
    }
}

/// Geometry and actual manifest accompany the separately source-bound native
/// permission/signature inspection. No filename-derived page count is admitted.
nonisolated struct ReaderDocumentDescription: Codable, Sendable, Equatable {
    let manifest: PageManifest
    let geometry: [PageGeometry]

    init(manifest: PageManifest, geometry: [PageGeometry]) { self.manifest = manifest; self.geometry = geometry }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["manifest", "geometry"])
        try WorkerTransportCodec.refuseNulls(c)
        let m = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("manifest"))
        try FoundationValueAdmission.refuseUnknownKeys(m, allowed: ["pageIDs"])
        manifest = PageManifest(pageIDs: try m.value([FoundationUUIDPayload].self, "pageIDs").map { PageID(rawValue: $0.rawValue) })
        geometry = try c.value([ReaderWireGeometry].self, "geometry").map(\.value)
        try validate()
    }
    func validate() throws {
        _ = try manifest.validated()
        guard (1...1_000).contains(manifest.pageIDs.count), geometry.count == manifest.pageIDs.count else {
            throw OperationError(code: .verificationFailed)
        }
        for page in geometry { _ = try page.validated() }
    }
    func validate(for request: FoundationStageRequest, inspection: FoundationStageInspection) throws {
        try validate()
        guard manifest.pageIDs.count == inspection.pageCount,
              request.manifest.pageIDs.isEmpty || request.manifest == manifest else {
            throw OperationError(code: .verificationFailed)
        }
    }
}

private nonisolated struct ReaderWireGeometry: Decodable {
    let value: PageGeometry
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["mediaBox", "cropBox", "rotationDegrees"])
        try WorkerTransportCodec.refuseNulls(c)
        func box(_ key: String) throws -> PDFRect {
            let b = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey(key))
            try FoundationValueAdmission.refuseUnknownKeys(b, allowed: ["x", "y", "width", "height"])
            return PDFRect(x: try b.value(Double.self, "x"), y: try b.value(Double.self, "y"),
                width: try b.value(Double.self, "width"), height: try b.value(Double.self, "height"))
        }
        value = try PageGeometry(mediaBox: box("mediaBox"), cropBox: box("cropBox"),
            rotationDegrees: c.value(Int.self, "rotationDegrees")).validated()
    }
}

nonisolated enum ReaderWireAdmission {
    static func bookmarks(_ values: [ReaderBookmark], manifest: PageManifest) throws {
        guard values.count <= 1_024 else {
            throw OperationError(code: .resourceLimit)
        }
        guard Set(values.map(\.id)).count == values.count else { throw OperationError(code: .revisionConflict) }
        let members = Set(manifest.pageIDs)
        for bookmark in values {
            try ReaderCommand.addBookmark(id: bookmark.id, title: bookmark.title, anchor: bookmark.anchor).validate()
            guard members.contains(bookmark.anchor.pageID) else { throw OperationError(code: .revisionConflict) }
        }
    }
    static func delta(_ request: OperationRequest, before: [ReaderBookmark], after: [ReaderBookmark]) throws {
        guard case .reader(let command) = request.command else { throw OperationError(code: .verificationFailed) }
        var expected = before
        switch command {
        case .addBookmark(let id, let title, let anchor):
            guard !before.contains(where: { $0.id == id }) else { throw OperationError(code: .revisionConflict) }
            expected.append(ReaderBookmark(id: id, title: title, anchor: anchor))
        case .renameBookmark(let id, let title):
            guard let index = expected.firstIndex(where: { $0.id == id }) else { throw OperationError(code: .revisionConflict) }
            expected[index] = ReaderBookmark(id: id, title: title, anchor: expected[index].anchor)
        case .removeBookmark(let id):
            guard let index = expected.firstIndex(where: { $0.id == id }) else { throw OperationError(code: .revisionConflict) }
            expected.remove(at: index)
        default: throw OperationError(code: .unsupportedContent)
        }
        guard expected == after else { throw OperationError(code: .verificationFailed) }
    }
}

// MARK: - Read-only raster stage (never a candidate PDF or revision)
nonisolated struct ReaderRenderRequest: Codable, Sendable, Equatable {
    static let maximumPixels = 2_000_000
    static let maximumDimension = 4096
    let pageID: PageID
    let pixelWidth: Int
    let pixelHeight: Int
    let includeText: Bool
    var bytesPerRow: Int { pixelWidth * 4 }
    var byteCount: Int { bytesPerRow * pixelHeight }

    init(pageID: PageID, pixelWidth: Int, pixelHeight: Int, includeText: Bool = false) {
        self.pageID = pageID; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.includeText = includeText
    }
    func validate() throws {
        guard (1...Self.maximumDimension).contains(pixelWidth), (1...Self.maximumDimension).contains(pixelHeight),
              pixelWidth <= Self.maximumPixels / pixelHeight else { throw OperationError(code: .resourceLimit) }
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["pageID", "pixelWidth", "pixelHeight", "includeText"])
        try WorkerTransportCodec.refuseNulls(c)
        let p = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("pageID"))
        try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["rawValue"])
        pageID = PageID(rawValue: try p.value(UUID.self, "rawValue"))
        pixelWidth = try c.value(Int.self, "pixelWidth"); pixelHeight = try c.value(Int.self, "pixelHeight")
        includeText = try c.value(Bool.self, "includeText")
        try validate()
    }
}

nonisolated struct ReaderRenderResult: Codable, Sendable, Equatable {
    enum PixelFormat: String, Codable, Sendable { case premultipliedRGBA8 }
    let request: ReaderRenderRequest
    let sessionID: SessionID
    let revision: RevisionBinding
    let ordinal: Int
    let geometry: PageGeometry
    let bytesPerRow: Int
    let pixelFormat: PixelFormat
    let visibleText: String?
    /// Timed around the synchronous, lane-owned parser/draw, not host admission.
    let workerSeconds: Double
    let workerOnMainThread: Bool

    init(request: ReaderRenderRequest, sessionID: SessionID, revision: RevisionBinding, ordinal: Int,
         geometry: PageGeometry, visibleText: String?, workerSeconds: Double, workerOnMainThread: Bool) {
        self.request = request; self.sessionID = sessionID; self.revision = revision; self.ordinal = ordinal
        self.geometry = geometry; bytesPerRow = request.bytesPerRow; pixelFormat = .premultipliedRGBA8
        self.visibleText = visibleText; self.workerSeconds = workerSeconds; self.workerOnMainThread = workerOnMainThread
    }
    func validate(for wire: FoundationStageRequest) throws {
        try request.validate()
        guard wire.phase == .readerRender, wire.readerRender == request,
              sessionID == wire.transport.operation.sessionID, revision == wire.transport.sources[0].revision,
              wire.manifest.pageIDs.indices.contains(ordinal), wire.manifest.pageIDs[ordinal] == request.pageID,
              bytesPerRow == request.bytesPerRow, workerSeconds.isFinite, workerSeconds >= 0,
              !workerOnMainThread, try geometry.validated() == geometry,
              visibleText == nil || (request.includeText && visibleText!.utf8.count <= 65_536) else {
            throw OperationError(code: .verificationFailed)
        }
        try FoundationValueAdmission.hash(revision.contentHash)
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["request", "sessionID", "revision", "ordinal", "geometry", "bytesPerRow", "pixelFormat", "visibleText", "workerSeconds", "workerOnMainThread"])
        try WorkerTransportCodec.refuseNulls(c)
        request = try c.value(ReaderRenderRequest.self, "request")
        let s = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("sessionID"))
        try FoundationValueAdmission.refuseUnknownKeys(s, allowed: ["rawValue"])
        sessionID = SessionID(rawValue: try s.value(UUID.self, "rawValue"))
        revision = try c.value(RevisionBinding.self, "revision"); ordinal = try c.value(Int.self, "ordinal")
        geometry = try c.value(ReaderWireGeometry.self, "geometry").value
        bytesPerRow = try c.value(Int.self, "bytesPerRow"); pixelFormat = try c.value(PixelFormat.self, "pixelFormat")
        visibleText = try c.optional(String.self, "visibleText")
        workerSeconds = try c.value(Double.self, "workerSeconds"); workerOnMainThread = try c.value(Bool.self, "workerOnMainThread")
    }
}

// MARK: - Closed read-only comparison v2 admission

private nonisolated struct ComparisonManifestPayload: Decodable {
    let value: PageManifest
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["pageIDs"])
        try WorkerTransportCodec.refuseNulls(c)
        var pages = try c.nestedUnkeyedContainer(forKey: FoundationValueKey("pageIDs"))
        if let count = pages.count, count > 1_000 { throw OperationError(code: .resourceLimit) }
        var ids: [PageID] = []
        while !pages.isAtEnd {
            guard ids.count < 1_000 else { throw OperationError(code: .resourceLimit) }
            ids.append(PageID(rawValue: try pages.decode(FoundationUUIDPayload.self).rawValue))
        }
        value = try PageManifest(pageIDs: ids).validated()
    }
}

private nonisolated struct ComparisonManifestList: Decodable {
    let values: [PageManifest]
    init(from decoder: any Decoder) throws {
        var list = try decoder.unkeyedContainer()
        if let count = list.count, count > 2 { throw OperationError(code: .unsupportedContent) }
        var result: [PageManifest] = []
        while !list.isAtEnd {
            guard result.count < 2 else { throw OperationError(code: .unsupportedContent) }
            result.append(try list.decode(ComparisonManifestPayload.self).value)
        }
        values = result
    }
}

extension FoundationStageRequest {
    nonisolated private func validateComparison() throws {
        guard case .compare(let left, let right, .pageTextRenderHeuristic) = transport.operation.command,
              let maps = comparisonManifests, maps.count == transport.sources.count,
              maps.first == manifest, consent == nil, readerBookmarks == nil, readerRender == nil,
              textEditing == nil, imageResources == nil, imageExtractionDestinationID == nil,
              linkAttachmentResources == nil, presentation == nil, pageTransform == nil,
              transport.operation.consentReceipt == nil, transport.operation.outputIntent == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        #if DEBUG
        guard redaction == nil else { throw OperationError(code: .unsupportedContent) }
        #endif
        let primary = OperationSourceBinding(sessionID: transport.operation.sessionID,
            revisionID: transport.operation.expectedRevisionID)
        guard left == primary else { throw OperationError(code: .revisionConflict) }
        let additional = transport.operation.additionalSources ?? []
        if left == right {
            guard transport.sources.count == 1, additional.isEmpty else { throw OperationError(code: .unsupportedContent) }
        } else {
            guard left.sessionID != right.sessionID, transport.sources.count == 2, additional == [right] else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        for map in maps {
            guard map.pageIDs.count <= 1_000 else { throw OperationError(code: .resourceLimit) }
            guard !map.pageIDs.isEmpty else { throw OperationError(code: .unsupportedContent) }
            _ = try map.validated()
        }
    }
}

extension FoundationStageReply {
    nonisolated func validateComparisonPayload(for request: FoundationStageRequest) throws {
        guard request.phase == .compare, pageTransform == nil, stage == nil, inspection == nil, readerQuery == nil, readerBookmarks == nil,
              readerDescription == nil, readerRender == nil, textEditing == nil, imageElement == nil,
              imageExtraction == nil, contentElements == nil, importedPresentations == nil else {
            throw OperationError(code: .verificationFailed)
        }
        #if DEBUG
        guard redactionReview == nil, redactionVerification == nil else { throw OperationError(code: .verificationFailed) }
        #endif
        if error != nil {
            guard comparison == nil else { throw OperationError(code: .verificationFailed) }
            return
        }
        guard let comparison, let manifests = request.comparisonManifests else { throw OperationError(code: .verificationFailed) }
        try comparison.validate(for: request.transport.operation)
        let observations = request.transport.sources.count == 1 ? [comparison.left] : [comparison.left, comparison.right]
        for index in request.transport.sources.indices {
            let source = request.transport.sources[index], actual = observations[index]
            guard actual.binding == OperationSourceBinding(sessionID: source.sessionID, revisionID: source.revision.revisionID),
                  actual.identity == source.identity, actual.identity.contentHash == source.revision.contentHash,
                  actual.pages.map(\.pageID) == manifests[index].pageIDs else {
                throw OperationError(code: .verificationFailed)
            }
        }
        // Exact self provenance/geometry is enforced by CompareResult. The wire
        // cannot authenticate caller-assigned PageIDs or current host geometry;
        // T051 must also validate(left:right:) with trusted current observations.
    }
}
