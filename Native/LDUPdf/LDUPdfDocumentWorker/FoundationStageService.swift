import Darwin
import Foundation
import Synchronization

/// Operation ownership reuses the existing process lane and watchdog. Each
/// connection can abandon its own job; it cannot cancel another connection.
nonisolated final class FoundationStageService: Sendable {
    private nonisolated struct State {
        var abandoned = false; var job: FoundationStageJob?
        var started = false
        var earlyCancellation: UUID?
        #if DEBUG
        var armed: (UUID, FoundationQualificationMode)?
        var lastProbe: FoundationStageProbe?
        #endif
    }
    private let state = Mutex(State())
    // The shipping client retires each RPC connection. Keep the bounded value-only
    // result cache with this existing service, on the sole serialized native lane,
    // so a subsequent connection can step a result. No SDK object is retained.
    private static let readerQueries = ReaderQueryService()
    func execute(_ bytes: Data, credential: Data?, sources: [FileHandle], stages: [FileHandle],
                 reply: @escaping @Sendable (Data) -> Void) {
        let request: FoundationStageRequest
        do {
            request = try WorkerTransportCodec.decode(FoundationStageRequest.self, bytes)
            if request.phase == .compression {
                try request.validateForWorkerExecution(hasCredential: credential != nil)
                guard sources.count == 1, stages.count == 1 else { throw OperationError(code: .verificationFailed) }
            } else if request.phase == .formSigningPreparation {
                try request.validateForWorkerExecution(hasCredential: credential != nil)
                guard sources.count == 1, stages.isEmpty else { throw OperationError(code: .verificationFailed) }
            } else if request.phase == .protection {
                _ = try request.protectionApplyRestrictions()
            } else if request.phase == .metadataSanitization {
                guard credential == nil, sources.count == 1, stages.count == 1 else {
                    throw OperationError(code: .unsupportedContent)
                }
                try request.validateMetadataSanitization()
            } else if request.phase == .rasterRedaction {
                guard credential == nil else { throw OperationError(code: .unsupportedContent) }
                try request.validateRasterRedaction()
            } else {
                try request.requireImplementedPhase()
            }
        } catch {
            _ = ReceiverCapabilities.close(sources + stages)
            reply(Data()); return // Unadmitted: no fabricated correlation/clean acknowledgement.
        }
        #if DEBUG
        let probe = state.withLock { s in
            let mode = s.armed?.0 == request.transport.operation.operationID ? s.armed?.1 : nil
            s.armed = nil
            let probe = FoundationStageProbe(operationID: request.transport.operation.operationID, mode: mode)
            s.lastProbe = probe
            return probe
        }
        #endif
        #if DEBUG
        let kind = probe.mode?.operationKind(phase: request.phase) ?? request.productionOperationKind
        #else
        let kind = request.productionOperationKind
        #endif
        let job = FoundationStageJob(request: request, kind: kind, credential: credential, sources: sources, stages: stages, readerQueries: Self.readerQueries,
            complete: { [self] token, bytes in
                state.withLock { if $0.job?.token == token { $0.job = nil } }
                reply(bytes)
            })
        #if DEBUG
        job.probe = probe
        #endif
        let admission = state.withLock { s -> (admitted: Bool, cancelled: Bool) in
            guard !s.abandoned, s.job == nil, NativeExecutionLane.reserve(job.token) else { return (false, false) }
            let cancelled = s.earlyCancellation.map(job.ownsT101Stage) ?? false
            s.started = true; s.earlyCancellation = nil; s.job = job
            return (true, cancelled)
        }
        if admission.admitted {
            if admission.cancelled { job.cancel() }
            job.start()
        } else { job.refuse() }
    }
    func cancelT101Stage(_ operationID: String) -> Bool {
        guard let id = UUID(uuidString: operationID) else { return false }
        let target = state.withLock { s -> (FoundationStageJob?, Bool) in
            guard !s.abandoned else { return (nil, false) }
            if let job = s.job { return job.ownsT101Stage(id) ? (job, true) : (nil, false) }
            guard !s.started, s.earlyCancellation == nil || s.earlyCancellation == id else { return (nil, false) }
            s.earlyCancellation = id
            return (nil, true)
        }
        target.0?.cancel()
        return target.1
    }
    func readT101OCRProgress(_ operationID: String) -> Data {
        guard let id = UUID(uuidString: operationID), let job = state.withLock({ $0.job }),
              let progress = job.ocrProgress(for: id) else { return Data() }
        return (try? JSONEncoder().encode(progress)) ?? Data()
    }

    func abandon() {
        let job = state.withLock { s in s.abandoned = true; return s.job }
        job?.cancel()
        #if DEBUG
        state.withLock { $0.lastProbe }?.release()
        #endif
    }
    #if DEBUG
    /// Same per-connection control selector as descriptor qualification. This
    /// one-slot seam cannot grant authority or modify the production v2 schema.
    func control(_ operationID: String, action: String, reply: @escaping @Sendable (Data) -> Void) -> Bool {
        guard action.hasPrefix("foundation-") else { return false }
        guard let id = UUID(uuidString: operationID) else { reply(Data()); return true }
        if action.hasPrefix("foundation-arm-"), let mode = FoundationQualificationMode(rawValue: String(action.dropFirst("foundation-arm-".count))) {
            let armed = state.withLock { s in
                guard !s.abandoned, s.job == nil, s.armed == nil else { return false }
                s.armed = (id, mode); return true
            }
            reply(armed ? Data("true".utf8) : Data()); return true
        }
        let owned = state.withLock { s in (s.job, s.lastProbe?.operationID == id ? s.lastProbe : nil) }
        guard let probe = owned.1 else { reply(Data("null".utf8)); return true }
        if action == "foundation-cancel" { owned.0?.cancel() }
        else if action == "foundation-release" { probe.release() }
        else if action == "foundation-expire-watchdog" { owned.0?.expireForQualification(stale: false) }
        else if action == "foundation-expire-stale-watchdog" { owned.0?.expireForQualification(stale: true) }
        else if action != "foundation-observe" { reply(Data()); return true }
        var observation = probe.observation()
        if let job = owned.0 { job.observeWatchdog(&observation) }
        reply((try? JSONEncoder().encode(observation)) ?? Data())
        return true
    }
    #endif
}

private nonisolated struct FoundationStageProduct {
    let bytes: Data?
    let inspection: FoundationStageInspection?
    var compressionPreview: CompressionPreview? = nil
    var pdfCreation: PDFCreationStageResult? = nil
    var conversion: T101StageResult? = nil
    var redactionManifest: SanitizedRasterManifest? = nil
    var redactionEvidence: TrustedSanitizedRasterVerifierEvidence? = nil
    var reviewComments: ReviewCommentListResult? = nil
    var formInventory: FormInventory? = nil
    var signingEligibility: FoundationSigningEligibility? = nil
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
    var review: FoundationRedactionReview? = nil
    var verification: FoundationRedactionVerification? = nil
    #endif
}

private nonisolated final class FoundationStageJob: Sendable {
    let token = UUID()
    private let request: FoundationStageRequest
    private let kind: FoundationOperationKind
    private let readerQueries: ReaderQueryService
    private let credential: Data?
    private let sources: [FileHandle], stages: [FileHandle]
    private let complete: @Sendable (UUID, Data) -> Void
    private nonisolated struct State {
        var cancelled = false; var cleaned = false
        var deadline: FoundationOperationDeadline?
        var watchdog: (any DispatchSourceTimer)?
        var ocrProgress: T101OCRProgress?
    }
    private let state = Mutex(State())
    init(request: FoundationStageRequest, kind: FoundationOperationKind, credential: Data?, sources: [FileHandle], stages: [FileHandle], readerQueries: ReaderQueryService,
         complete: @escaping @Sendable (UUID, Data) -> Void) {
        self.request = request; self.kind = kind; self.credential = credential
        self.sources = sources; self.stages = stages; self.complete = complete; self.readerQueries = readerQueries
    }
    #if DEBUG
    private let probeOwner = Mutex<FoundationStageProbe?>(nil)
    var probe: FoundationStageProbe? {
        get { probeOwner.withLock { $0 } }
        set { probeOwner.withLock { $0 = newValue } }
    }
    #endif
    func start() {
        // Arm before dispatch: selected-source reads, parser work, runtime
        // inventory and the entire cold Vision load all consume this budget.
        state.withLock { s in
            let now = DispatchTime.now().uptimeNanoseconds
            s.deadline = FoundationOperationDeadline(token: token, kind: kind, now: now)
            if s.cancelled { s.deadline?.cancel(now: now) }
            installWatchdog(&s)
        }
        NativeExecutionLane.enqueue(token) { [self] in run() }
    }
    func cancel() {
        state.withLock { s in
            guard !s.cleaned, !s.cancelled else { return }
            s.cancelled = true
            s.deadline?.cancel(now: DispatchTime.now().uptimeNanoseconds)
            if s.deadline != nil { installWatchdog(&s) }
        }
        #if DEBUG
        probe?.cancel()
        #endif
    }
    func ownsT101Stage(_ id: UUID) -> Bool {
        request.usesT101Cancellation && request.transport.operation.operationID == id
    }
    func ocrProgress(for operationID: UUID) -> T101OCRProgress? {
        guard request.phase == .ocrApply, request.transport.operation.operationID == operationID else { return nil }
        return state.withLock { $0.ocrProgress }
    }

    /// Replacing the operation-owned timer also retires its ticket. Cancelling
    /// a DispatchSource alone cannot retract a callback already on its queue.
    private func installWatchdog(_ s: inout State) {
        guard let deadline = s.deadline, !s.cleaned else { return }
        let ticket = deadline.ticket
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        timer.setEventHandler { [self] in expire(ticket, now: DispatchTime.now().uptimeNanoseconds) }
        timer.schedule(deadline: DispatchTime(uptimeNanoseconds: deadline.deadline))
        timer.resume()
        let old = s.watchdog; s.watchdog = timer; old?.cancel()
    }
    private func expire(_ ticket: FoundationOperationDeadline.Ticket, now: UInt64) {
        state.withLock { s in
            guard !s.cleaned, s.deadline?.ownsExpiration(ticket, now: now) == true else { return }
            // Hold ownership until termination. Completion cannot release the
            // native lane and start another job between this check and SIGKILL.
            kill(getpid(), SIGKILL); _exit(74)
        }
    }
    #if DEBUG
    /// Inject the monotonic callback time, not a fake outcome. The same expiry
    /// gate and actual process termination run without a 90-second test sleep.
    func expireForQualification(stale: Bool) {
        guard probe?.mode == .ocrUnresponsiveRecognition || probe?.mode == .redactionUnresponsive else { return }
        let value = state.withLock { s -> (FoundationOperationDeadline.Ticket, UInt64)? in
            guard let deadline = s.deadline else { return nil }
            let ticket = stale ? FoundationOperationDeadline.Ticket(token: token, generation: 0) : deadline.ticket
            // A stale injection is meaningful only after cancellation retired generation 0.
            guard !stale || deadline.generation > 0 else { return nil }
            return (ticket, deadline.deadline)
        }
        if let value { expire(value.0, now: value.1) }
    }
    func observeWatchdog(_ observation: inout FoundationQualificationObservation) {
        state.withLock { s in
            observation.watchdogKind = kind
            observation.watchdogGeneration = s.deadline?.generation
            observation.cancellationRequested = s.cancelled
        }
    }
    #endif
    func refuse() { finish(inspection: nil, stage: nil, error: OperationError(code: .resourceLimit), cleanRollback: true) }
    private func safePoint() throws {
        if state.withLock({ $0.cancelled }) { throw OperationError(code: .cancelled) }
    }
    private func run() {
        var written = false
        var stageBaseline: ReceiverCapabilities.Stamp?
        do {
            guard NativeExecutionLane.begin(token) else { throw OperationError(code: .verificationFailed) }
            try safePoint()
            let applyRestrictions: ProtectionUsageRestrictions?
            if request.phase == .protection {
                applyRestrictions = try request.protectionApplyRestrictions()
            } else if request.phase == .metadataSanitization {
                guard credential == nil else { throw OperationError(code: .unsupportedContent) }
                try request.validateMetadataSanitization()
                applyRestrictions = nil
            } else if request.phase == .rasterRedaction {
                try request.validateRasterRedaction()
                applyRestrictions = nil
            } else {
                try request.validateForWorkerExecution(hasCredential: credential != nil)
                applyRestrictions = nil
            }
            // Comparison owns its complete read-only path BEFORE any legacy
            // single-source admission/read/edit dispatch. Never write a stage.
            if request.phase == .compare {
                let (comparison, stamps) = try runComparison()
                try safePoint()
                finish(inspection: nil, stage: nil, error: nil, cleanRollback: true,
                    comparison: comparison, comparisonStamps: stamps)
                return
            }
            guard sources.count == request.transport.sources.count,
                  (request.phase == .pageTransform || request.phase == .pdfCreation || sources.count == 1),
                  stages.count == (request.requiresStage ? 1 : 0) else {
                throw OperationError(code: .verificationFailed)
            }
            let sourceBaselines: [ReceiverCapabilities.Stamp]
            if request.requiresStage {
                let admission = try ReceiverCapabilities.admit(request.transport, sources: sources, stages: stages)
                sourceBaselines = admission.0; stageBaseline = admission.1
            } else {
                let before = try ReceiverCapabilities.stamp(sources[0])
                guard before.links == 1, before.identity == request.transport.sources[0].identity.resourceIdentifier,
                      before.size == request.transport.sources[0].byteCount else { throw OperationError(code: .sourceChanged) }
                sourceBaselines = [before]
            }
            var capturedInputs: [Data] = []
            for index in sources.indices {
                capturedInputs.append(try ReceiverCapabilities.read(sources[index], expected: request.transport.sources[index],
                    baseline: sourceBaselines[index], safePoint: safePoint).0)
            }
            func revalidateSources() throws {
                for index in sources.indices {
                    _ = try ReceiverCapabilities.read(sources[index], expected: request.transport.sources[index],
                        baseline: sourceBaselines[index], safePoint: safePoint)
                }
            }
            // This scope drains Objective-C autoreleased native/PDFKit owners before any clean reply.
            let product: FoundationStageProduct = try autoreleasepool {
                if request.phase == .compression {
                    guard case .compress(let compression) = request.transport.operation.command else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    #if DEBUG
                    probe?.enteredNative()
                    defer { probe?.balancedNative() }
                    #endif
                    try safePoint()
                    let bytes = capturedInputs[0]
                    let source = request.transport.sources[0]
                    let inspection = try PDFEngine.inspect(bytes, request: request, credential: nil)
                    try PermissionAuthorizer.authorizeCompression(request: request.transport.operation,
                        source: source, inspection: inspection.policy)
                    let made = try CompressionService.execute(bytes, request: compression, revision: source.revision,
                        byteLimit: request.transport.stage.byteLimit, safePoint: safePoint)
                    var product = FoundationStageProduct(bytes: made.bytes, inspection: inspection)
                    product.compressionPreview = made.preview
                    return product
                }
                if let applyRestrictions {
                    let (output, inspection) = try ProtectionService.apply(capturedInputs[0], request: request,
                        restrictions: applyRestrictions, credential: credential, safePoint: safePoint)
                    return FoundationStageProduct(bytes: output, inspection: inspection)
                }
                if request.phase == .metadataSanitization {
                    let (output, inspection) = try SanitizationService.rewrite(capturedInputs[0],
                        request: request, safePoint: safePoint)
                    return FoundationStageProduct(bytes: output, inspection: inspection)
                }
                if request.phase == .rasterRedaction {
                    let operation = request.transport.operation
                    if let manifest = request.redactionManifest {
                        let (output, evidence, inspection) = try RasterRedactionService.apply(source: capturedInputs[0],
                            request: request, command: operation.requireRedactApply(), manifest: manifest, safePoint: safePoint)
                        var product = FoundationStageProduct(bytes: output, inspection: inspection)
                        product.redactionEvidence = evidence
                        return product
                    }
                    let (manifest, inspection) = try RasterRedactionService.prepare(source: capturedInputs[0],
                        request: request, command: operation.requireRedactPrepare(), safePoint: safePoint)
                    var product = FoundationStageProduct(bytes: nil, inspection: inspection)
                    product.redactionManifest = manifest
                    return product
                }
                let secret = try credential.map { try EphemeralPDFCredential(wireBytes: $0) }
                if request.phase == .pdfCreation {
                    guard secret == nil else { throw OperationError(code: .unsupportedContent) }
                    let (output, verification) = try PDFCreationWorker.render(request, inputs: capturedInputs, safePoint: safePoint)
                    var product = FoundationStageProduct(bytes: output, inspection: nil)
                    product.pdfCreation = verification
                    return product
                }
                guard let bytes = capturedInputs.first else { throw OperationError(code: .verificationFailed) }
                if request.phase.isConversionStage {
                    guard secret == nil else { throw OperationError(code: .unsupportedContent) }
                    if request.phase == .ocrApply {
                        let inspection = try PDFEngine.inspect(bytes, request: request, credential: nil)
                        let source = request.transport.sources[0]
                        let operation = request.transport.operation
                        try PermissionAuthorizer.authorize(.copy, request: operation, source: source, inspection: inspection.policy)
                        try PermissionAuthorizer.authorize(.edit, request: operation, source: source, inspection: inspection.policy,
                            consent: request.conversion?.ocrSignatureApproval?.consent.ephemeral)
                    }
                    let (output, result) = try request.phase == .conversionExport
                        ? ConversionExportWorker.run(request, bytes: bytes, safePoint: safePoint)
                        : OCRWorker.run(request, bytes: bytes, safePoint: safePoint, report: { progress in
                            self.state.withLock { $0.ocrProgress = progress }
                        })
                    var product = FoundationStageProduct(bytes: output, inspection: nil)
                    product.conversion = result
                    return product
                }
                if request.phase == .pageTransform {
                    let transformed = try PageTransformService.execute(request, capturedInputs: capturedInputs,
                        credential: secret, safePoint: safePoint)
                    guard let first = transformed.result.outputs.first else { throw OperationError(code: .verificationFailed) }
                    var product = FoundationStageProduct(bytes: first.bytes, inspection: transformed.inspection)
                    product.pageTransform = transformed.result
                    return product
                }
                if request.phase.isFormStage {
                    switch request.transport.operation.command {
                    case .forms(.prepareCertificateSigning(let preparation)):
                        try FormService.requireCertificateSigningEligibility(for: request.transport.operation,
                            source: request.transport.sources[0], in: bytes, manifest: request.manifest, safePoint: safePoint)
                        var product = FoundationStageProduct(bytes: nil, inspection: nil)
                        product.signingEligibility = FoundationSigningEligibility(field: preparation.field, eligible: true)
                        return product
                    case .forms(.inventory):
                        #if DEBUG
                        probe?.enteredNative()
                        defer { probe?.balancedNative() }
                        #endif
                        try safePoint()
                        let inventory = try FormService.inventory(bytes, revision: request.replyCorrelation,
                            manifest: request.manifest, safePoint: safePoint)
                        try safePoint()
                        let inspection = try PDFEngine.inspect(bytes, request: request, credential: secret)
                        var product = FoundationStageProduct(bytes: nil, inspection: inspection)
                        product.formInventory = inventory
                        return product
                    case .forms(.setValue(let change)):
                        let inspection = try PDFEngine.inspect(bytes, request: request, credential: secret)
                        guard !inspection.certificationPermissions.contains(1) else { throw OperationError(code: .permissionDenied) }
                        try PermissionAuthorizer.authorize(.fill, request: request.transport.operation,
                            source: request.transport.sources[0], inspection: inspection.policy, consent: request.consent?.ephemeral)
                        let candidate = try FormService.setValue(change, in: bytes, revision: request.replyCorrelation,
                            manifest: request.manifest, byteLimit: request.transport.stage.byteLimit, safePoint: safePoint)
                        return FoundationStageProduct(bytes: candidate, inspection: inspection)
                    case .flatten(let selection):
                        let inspection = try PDFEngine.inspect(bytes, request: request, credential: secret)
                        guard inspection.certificationPermissions.allSatisfy({ $0 == 0 }) else { throw OperationError(code: .permissionDenied) }
                        try PermissionAuthorizer.authorize(.edit, request: request.transport.operation,
                            source: request.transport.sources[0], inspection: inspection.policy, consent: request.consent?.ephemeral)
                        let candidate = try SelectiveFlattenService.flatten(selection, in: bytes,
                            revision: request.replyCorrelation, manifest: request.manifest,
                            byteLimit: request.transport.stage.byteLimit, safePoint: safePoint)
                        return FoundationStageProduct(bytes: candidate, inspection: inspection)
                    default: throw OperationError(code: .unsupportedContent)
                    }
                }
                if request.phase == .reviewList || request.phase == .reviewExport {
                    try ReviewReadAdmission.validate(request)
                    guard secret == nil else { throw OperationError(code: .unsupportedContent) }
                    let inspection = try PDFEngine.inspect(bytes, request: request, credential: nil)
                    let (list, output) = try CommentService.read(bytes, request: request, inspection: inspection, safePoint: safePoint)
                    var result = FoundationStageProduct(bytes: output, inspection: inspection)
                    result.reviewComments = list
                    return result
                }
                if case .review(let command) = request.transport.operation.command {
                    try ReviewStageAdmission.validate(request, command: command)
                    guard secret == nil else { throw OperationError(code: .unsupportedContent) }
                    let inspected = try PDFEngine.inspect(bytes, request: request, credential: nil)
                    #if DEBUG
                    let capture: ((Data) -> Void)? = { [self] in probe?.recordReader($0) }
                    #else
                    let capture: ((Data) -> Void)? = nil
                    #endif
                    let output: Data
                    switch command {
                    case .setVisibility, .deleteAnnotations:
                        output = try CommentService.mutate(bytes, operation: request.transport.operation,
                            source: request.transport.sources[0], manifest: request.manifest, inspection: inspected,
                            captureCandidate: capture, safePoint: safePoint)
                    case .measure, .placeAsset, .placeVisualSignature, .placeFormsVisualSignature, .addAttachment:
                        let resources = request.linkAttachmentResources ?? []
                        let context = try ReviewInventoryReader.prepare(bytes, operation: request.transport.operation,
                            source: request.transport.sources[0], manifest: request.manifest, inspection: inspected,
                            resources: resources, safePoint: safePoint).context
                        let asset: ReviewBundledAsset?
                        if case .placeAsset(_, _, _, let kind, let id) = command {
                            asset = try ReviewAssetCatalog.bundled(id: id, kind: kind)
                        } else { asset = nil }
                        output = try ReviewAssetService.mutate(bytes, operation: request.transport.operation,
                            source: request.transport.sources[0], manifest: request.manifest, inspection: inspected,
                            context: context, asset: asset, resources: resources, captureCandidate: capture, safePoint: safePoint).bytes
                    default:
                        output = try AnnotationService.mutate(bytes, operation: request.transport.operation,
                            source: request.transport.sources[0], manifest: request.manifest, inspection: inspected,
                            captureCandidate: capture, safePoint: safePoint).bytes
                    }
                    return FoundationStageProduct(bytes: output, inspection: inspected)
                }
                if request.phase.isTextStage {
                    guard let options = request.textEditing else { throw OperationError(code: .unsupportedContent) }
                    #if DEBUG
                    defer { probe?.balancedNative() }
                    let textLoss: Int
                    switch probe?.mode {
                    case .t033LoseMetadata: textLoss = 1
                    case .t033LoseImage: textLoss = 2
                    case .t033ActualTextLoss: textLoss = 3
                    case .t033CMapLoss: textLoss = 4
                    case .t033GlyphLoss: textLoss = 5
                    case .t033RawXObjectAddition: textLoss = 6
                    case .t033RawWidthLoss: textLoss = 7
                    case .t033RawPositionLoss: textLoss = 8
                    case .t033FinalWidthLoss: textLoss = 9
                    case .t033FinalPositionLoss: textLoss = 10
                    default: textLoss = 0
                    }
                    let edited = try TextEditingService.executeForQualification(request, bytes: bytes,
                        options: options, credential: secret, safePoint: safePoint,
                        nativeEntered: { [self] in probe?.enteredNative() },
                        candidateTransform: { [self] candidate in
                            // Exact producer bytes, before any existing loss injection.
                            probe?.recordReader(candidate)
                            switch probe?.mode {
                            case .t033LoseFont, .t033LoseAnnotation, .t033LoseForm, .t033KeepOldText:
                                guard let mode = probe?.mode else { throw OperationError(code: .verificationFailed) }
                                return try T033QualificationLoss.perturb(candidate, source: bytes, mode: mode.rawValue)
                            default: return candidate
                            }
                        }, rawConservationLoss: textLoss)
                    #else
                    let edited = try TextEditingService.execute(request, bytes: bytes,
                        options: options, credential: secret, safePoint: safePoint)
                    #endif
                    var result = FoundationStageProduct(bytes: edited.bytes, inspection: edited.inspection)
                    result.textEditing = edited.result
                    return result
                }
                if request.phase.isImageStage {
                    let inspected = try PDFEngine.inspect(bytes, request: request, credential: secret)
                    #if DEBUG
                    // Balance failures too; the candidate's drained callback is
                    // success-only, so this existing job owns the single defer.
                    defer { probe?.balancedNative() }
                    let entered: (() -> Void)? = { [self] in probe?.enteredNative() }
                    let capture: ((Data) -> Void)? = { [self] in probe?.recordReader($0) }
                    #else
                    let entered: (() -> Void)? = nil
                    let capture: ((Data) -> Void)? = nil
                    #endif
                    #if DEBUG
                    let imageRawConservationLoss = probe?.mode == .t034RawXObjectAddition ? 6 : 0
                    #else
                    let imageRawConservationLoss = 0
                    #endif
                    let edited = try ImageEditingService.execute(request.transport.operation,
                        source: request.transport.sources[0], bytes: bytes, manifest: request.manifest,
                        inspection: inspected, resources: request.imageResources ?? [],
                        extractionDestinationID: request.imageExtractionDestinationID,
                        consent: request.consent?.ephemeral, safePoint: safePoint, nativeEntered: entered,
                        captureCandidate: capture, rawConservationLoss: imageRawConservationLoss)
                    var result = FoundationStageProduct(bytes: edited.bytes, inspection: inspected)
                    result.imageElement = edited.element; result.imageExtraction = edited.extraction
                    return result
                }
                if request.phase.isLinkAttachmentStage {
                    // Fresh preflight of ORIGINAL bytes; never a round-trip first.
                    let inspected = try PDFEngine.inspect(bytes, request: request, credential: secret)
                    if request.phase == .contentInspect {
                        let elements = try LinkAttachmentService.inspect(bytes,
                            operation: request.transport.operation, source: request.transport.sources[0],
                            manifest: request.manifest, inspection: inspected, safePoint: safePoint)
                        var result = FoundationStageProduct(bytes: nil, inspection: inspected)
                        result.contentElements = elements
                        return result
                    }
                    #if DEBUG
                    let capture: ((Data) -> Void)? = { [self] in probe?.recordReader($0) }
                    #else
                    let capture: ((Data) -> Void)? = nil
                    #endif
                    #if DEBUG
                    let sdkIDLoss: Int
                    switch probe?.mode {
                    case .t035RawIDFirstLoss: sdkIDLoss = 1
                    case .t035RawIDRemoval: sdkIDLoss = 2
                    case .t035RawIDUnrelatedPair: sdkIDLoss = 3
                    case .t035RawIDEqualForgery: sdkIDLoss = 4
                    default: sdkIDLoss = 0
                    }
                    #else
                    let sdkIDLoss = 0
                    #endif
                    let edited = try LinkAttachmentService.mutate(bytes,
                        operation: request.transport.operation, source: request.transport.sources[0],
                        manifest: request.manifest, inspection: inspected,
                        resources: request.linkAttachmentResources ?? [],
                        consent: request.consent?.ephemeral, captureCandidate: capture, rawIDLoss: sdkIDLoss, safePoint: safePoint)
                    return FoundationStageProduct(bytes: edited.bytes, inspection: inspected)
                }
                if request.phase == .presentationInspect {
                    #if DEBUG
                    probe?.enteredNative()
                    defer { probe?.balancedNative() }
                    #endif
                    let observed = try PresentationService.inspectImported(bytes, request: request, credential: secret, safePoint: safePoint)
                    var result = FoundationStageProduct(bytes: nil, inspection: observed.0)
                    result.importedPresentations = observed.1
                    return result
                }
                if request.phase == .presentationEdit {
                    #if DEBUG
                    // This is the existing service checkpoint; it is not a
                    // claim that a live PDFium document is held at this pause.
                    probe?.enteredNative()
                    defer { probe?.balancedNative() }
                    let edited: PresentationService.Product
                    let fault: PresentationService.QualificationFault?
                    switch probe?.mode {
                    case .presentationPayloadLoss: fault = .payloadLoss
                    case .presentationUnselectedLoss: fault = .unselectedLoss
                    case .presentationMissingTargetOpacity: fault = .missingTargetOpacity
                    case .presentationWrongTargetOpacity: fault = .wrongTargetOpacity
                    case .presentationSelectedRetainedLoss: fault = .selectedRetainedLoss
                    case .presentationRawMetadataLoss: fault = .rawMetadataLoss
                    case .presentationRawPaintLoss: fault = .rawPaintLoss
                    case .presentationRawFontLoss: fault = .rawFontLoss
                    case .presentationRawImageLoss: fault = .rawImageLoss
                    case .presentationFinalTrailerLoss: fault = .finalTrailerLoss
                    default: fault = nil
                    }
                    if let fault {
                        edited = try PresentationService.qualify(bytes, request: request, credential: secret,
                            fault: fault, safePoint: safePoint)
                    } else {
                        edited = try PresentationService.captureForQualification(bytes, request: request, credential: secret,
                            safePoint: safePoint,
                            captureCandidate: { [self] in probe?.recordReader($0) })
                    }
                    #else
                    let edited = try PresentationService.run(bytes, request: request, credential: secret, safePoint: safePoint)
                    #endif
                    return FoundationStageProduct(bytes: edited.bytes, inspection: edited.inspection)
                }
                if request.phase == .readerInspect || request.phase == .readerQuery || request.phase == .readerBookmark || request.phase == .readerRender {
                    #if DEBUG
                    probe?.enteredNative()
                    defer { probe?.balancedNative() }
                    #endif
                    let described = try PDFEngine.describeReader(bytes, request: request, credential: secret, safePoint: safePoint)
                    if request.phase == .readerRender {
                        guard let render = request.readerRender else { throw OperationError(code: .unsupportedContent) }
                        // Viewing is allowed without copy privileges. Text is a separate explicit request.
                        if render.includeText {
                            try PermissionAuthorizer.authorize(.copy, request: request.transport.operation,
                                source: request.transport.sources[0], inspection: described.0.policy)
                        }
                        guard !described.0.permissions.locked else { throw OperationError(code: .passwordRequired) }
                        NativeExecutionLane.rendered(token)
                        #if DEBUG
                        let rendered = try readerQueries.render(request, bytes: bytes, credential: secret, safePoint: safePoint,
                            captureDisplay: { [self] in probe?.recordReader($0) })
                        #else
                        let rendered = try readerQueries.render(request, bytes: bytes, credential: secret, safePoint: safePoint)
                        #endif
                        var value = FoundationStageProduct(bytes: rendered.0, inspection: described.0)
                        value.readerRender = rendered.1
                        return value
                    }
                    let needsOutlines: Bool
                    if request.phase == .readerQuery {
                        if case .reader(.navigateBookmark) = request.transport.operation.command { needsOutlines = true }
                        else { needsOutlines = false }
                    } else { needsOutlines = request.phase == .readerInspect }
                    if request.phase == .readerQuery, needsOutlines, request.readerBookmarks == nil {
                        throw OperationError(code: .revisionConflict)
                    }
                    // request.validate has already applied the closed, bounded
                    // side-map grammar. Ordinary queries do not consume it.
                    let outlines = needsOutlines ? try BookmarkService.inspect(bytes, manifest: described.1.manifest,
                        knownBookmarks: request.readerBookmarks ?? [],
                        credential: request.phase == .readerInspect ? secret : nil,
                        readOnlyOpen: request.phase == .readerInspect, safePoint: safePoint) : []
                    try ReaderWireAdmission.bookmarks(outlines, manifest: described.1.manifest)
                    if request.phase == .readerInspect {
                        var value = FoundationStageProduct(bytes: nil, inspection: described.0)
                        value.readerDescription = described.1; value.readerBookmarks = outlines
                        return value
                    }
                    if request.phase == .readerQuery {
                        switch request.transport.operation.command {
                        case .reader(.search), .reader(.step):
                            // Authored restrictions apply even when PDFKit grants
                            // an authenticated owner broader native privileges.
                            try PermissionAuthorizer.authorize(.copy, request: request.transport.operation,
                                source: request.transport.sources[0], inspection: described.0.policy)
                        default: break
                        }
                        let result = try readerQueries.execute(request.transport.operation, bytes: bytes,
                            manifest: described.1.manifest, bookmarks: outlines, credential: secret, safePoint: safePoint)
                        try result.validate(for: request)
                        // Frozen query producer binds hits to the exact source
                        // hash and uses the first hit's upper-left as its anchor.
                        // Keep non-nil successful search anchors admissible.
                        for hit in result.matches {
                            let fingerprint = ReceiverCapabilities.hash(Data((request.transport.sources[0].revision.contentHash + ":"
                                + request.transport.operation.sessionID.rawValue.uuidString + ":"
                                + request.transport.operation.expectedRevisionID.rawValue.uuidString + ":" + hit.pageID.rawValue.uuidString).utf8))
                            guard hit.contentFingerprint == fingerprint else { throw OperationError(code: .verificationFailed) }
                        }
                        if case .reader(.search) = request.transport.operation.command {
                            let firstAnchor = result.matches.first.flatMap { hit in
                                hit.boundingQuads.first.map { ReaderAnchor(pageID: hit.pageID, point: $0.upperLeft) }
                            }
                            guard result.anchor == firstAnchor else { throw OperationError(code: .verificationFailed) }
                        }
                        var value = FoundationStageProduct(bytes: nil, inspection: described.0)
                        value.readerQuery = result; return value
                    }
                    // Actual signature/edit preflight precedes the producer. The
                    // immutable descriptor bytes and canonical request bind both
                    // independently parsed trees before any stage can be written.
                    try PermissionAuthorizer.authorize(.edit, request: request.transport.operation,
                        source: request.transport.sources[0], inspection: described.0.policy)
                    guard described.0.signatureCount == 0,
                          described.0.certificationPermissions.allSatisfy({ $0 == 0 }) else {
                        throw OperationError(code: .permissionDenied)
                    }
                    guard let known = request.readerBookmarks else { throw OperationError(code: .revisionConflict) }
                    #if DEBUG
                    let normalize = probe?.mode != .numericEquivalent
                    let capture: ((Data) -> Void)? = { [self] in probe?.recordReader($0) }
                    #else
                    let normalize = true
                    let capture: ((Data) -> Void)? = nil
                    #endif
                    var produced = try BookmarkService.mutate(request, bytes: bytes,
                        normalizeOutlineLinks: normalize, captureSerialized: capture, safePoint: safePoint)
                    #if DEBUG
                    produced = try ReaderBookmarkVerifier.perturbForQualification(produced, mode: probe?.mode)
                    #endif
                    let candidate = produced.bytes
                    let verified = try ReaderBookmarkVerifier.verify(source: bytes, candidate: candidate,
                        request: request, returnedBookmarks: produced.bookmarks, baseline: described.0, safePoint: safePoint)
                    try safePoint()
                    var value = FoundationStageProduct(bytes: candidate, inspection: described.0)
                    value.readerBookmarks = verified
                    return value
                }
                if request.phase == .inspect {
                    let inspected = try PDFEngine.inspect(bytes, request: request, credential: secret)
                    #if DEBUG
                    if probe?.mode == .ocrInventory {
                        let report = try OCRPrototype.evidence(OCRPrototype.inventory())
                        probe?.recordOCR(report)
                    }
                    if let mode = probe?.mode, mode.isComparator {
                        let matches = try PDFEngine.exerciseComparatorForQualification(mode, diagnostic: { [self] in probe?.diagnose($0, $1) })
                        probe?.comparator(matches)
                        if !matches { throw OperationError(code: .fidelityRequiresReview) }
                    }
                    #endif
                    return FoundationStageProduct(bytes: nil, inspection: inspected)
                }
                #if DEBUG
                if request.redaction != nil {
                    // Native inspection is of ORIGINAL descriptor bytes. No roundTrip/resave.
                    let inspected = try PDFEngine.inspect(bytes, request: request, credential: secret)
                    try PermissionAuthorizer.authorize(.edit, request: request.transport.operation,
                        source: request.transport.sources[0], inspection: inspected.policy)
                    try PermissionAuthorizer.authorize(.copy, request: request.transport.operation,
                        source: request.transport.sources[0], inspection: inspected.policy)
                    guard !inspected.permissions.encrypted, inspected.signatureCount == 0,
                          inspected.certificationPermissions.allSatisfy({ $0 == 0 }) else {
                        throw OperationError(code: .permissionDenied)
                    }
                    probe?.enteredNative()
                    defer { probe?.balancedNative() }
                    let independent = try RedactionPrototypeTransport.independentRequest(request)
                    if request.phase == .redactionPrepare {
                        let review = try RedactionPrototypeTransport.prepare(bytes, request: independent, safePoint: safePoint)
                        var value = FoundationStageProduct(bytes: nil, inspection: inspected)
                        value.review = review; return value
                    }
                    guard let payload = request.redaction else { throw OperationError(code: .unsupportedContent) }
                    let applied = try RedactionPrototypeTransport.apply(bytes, request: independent,
                        review: payload.review, consent: payload.consent, safePoint: safePoint,
                        mode: probe?.mode, checkpoint: { [self] verified in probe?.redactionCheckpoint(verified: verified) })
                    try safePoint()
                    var value = FoundationStageProduct(bytes: applied.candidate.pdf, inspection: inspected)
                    value.review = applied.review; value.verification = applied.verification
                    return value
                }
                if let mode = probe?.mode, ["editText", "editSubset", "editImage", "editStaleHandle", "editLoseUntouchedImage"].contains(mode.rawValue) {
                    let edited = try ContentEditProbeStage.run(bytes, request: request, credential: secret,
                        mode: mode, safePoint: safePoint,
                        diagnostic: { [self] in probe?.diagnose($0, $1) })
                    return FoundationStageProduct(bytes: edited.0, inspection: edited.1)
                }
                if let mode = probe?.mode, mode.rawValue.hasPrefix("ocr") {
                    try OCRPrototype.admitSourceSubset(bytes)
                }
                let result: (Data, FoundationStageInspection)
                if probe?.mode == .platformSelectedFlatten {
                    // Authenticate/authorize the exact selected source before the
                    // intentional structural transition. Do not first resave its
                    // AP/font graph through PDFium/PDFKit. Ordinary modes retain
                    // their complete original round-trip path below.
                    let inspected = try PDFEngine.inspect(bytes, request: request, credential: secret)
                    try PermissionAuthorizer.authorize(.edit, request: request.transport.operation,
                        source: request.transport.sources[0], inspection: inspected.policy,
                        consent: request.consent?.ephemeral)
                    guard inspected.certificationPermissions.allSatisfy({ $0 == 0 }) else {
                        throw OperationError(code: .permissionDenied)
                    }
                    try safePoint()
                    let flattened = try PDFKitStage.flattenSelectedForQualification(bytes)
                    try safePoint()
                    let original = request.transport.sources[0]
                    let hash = ReceiverCapabilities.hash(flattened)
                    let binding = RevisionBinding(revisionID: original.revision.revisionID, contentHash: hash)
                    let source = WorkerSourceDescriptor(operationID: original.operationID, sessionID: original.sessionID,
                        revision: binding, identity: SourceIdentity(resourceIdentifier: original.identity.resourceIdentifier,
                            contentHash: hash), byteCount: Int64(flattened.count))
                    let transport = WorkerTransportRequest(schemaVersion: request.transport.schemaVersion,
                        operation: request.transport.operation, sources: [source], stage: request.transport.stage)
                    let next = FoundationStageRequest(transport: transport, manifest: request.manifest, phase: .roundTrip)
                    // Both subsequent adapters still run their unchanged strict
                    // preservation/comparator gates. Structural readback alone
                    // is never an independent qualification receipt.
                    let checked = try PDFEngine.roundTrip(flattened, request: next, credential: nil, safePoint: safePoint,
                        nativeEntered: { [self] in probe?.enteredNative() }, nativeDrained: { [self] in probe?.balancedNative() },
                        diagnostic: { [self] in probe?.diagnose($0, $1) })
                    result = (checked.0, inspected)
                } else {
                    result = try PDFEngine.roundTrip(bytes, request: request, credential: secret, safePoint: safePoint,
                    nativeEntered: { [self] in probe?.enteredNative() }, nativeDrained: { [self] in probe?.balancedNative() },
                    diagnostic: { [self] in probe?.diagnose($0, $1) },
                    transform: { [self] in try PDFEngine.injectLossForQualification($0, mode: probe?.mode, credential: secret) })
                }
                #else
                let result = try PDFEngine.roundTrip(bytes, request: request, credential: secret, safePoint: safePoint)
                #endif
                #if DEBUG
                if let mode = probe?.mode, mode.rawValue.hasPrefix("ocr") {
                    guard result.1.permissions.canCopy else { throw OperationError(code: .permissionDenied) }
                    let output = try OCRPrototype.run(result.0, mode: mode.rawValue,
                        indices: request.regenerationIndices, safePoint: safePoint,
                        progress: { [self] in probe?.progressOCR($0) },
                        didRecognize: { [self] in probe?.afterOCRRecognition() }, record: { [self] in probe?.recordOCR($0) })
                    return FoundationStageProduct(bytes: output, inspection: result.1)
                }
                #endif
                return FoundationStageProduct(bytes: result.0, inspection: result.1)
            }
            if request.phase == .pageTransform { try validatePageBudget(product) }
            if request.phase.isEditingStage {
                guard (product.bytes != nil) == request.requiresStage else { throw OperationError(code: .verificationFailed) }
                if let artifact = product.imageExtraction {
                    guard request.phase == .imageExtract, let output = product.bytes,
                          output.count == artifact.byteCount, ReceiverCapabilities.hash(output) == artifact.sha256 else {
                        throw OperationError(code: .verificationFailed)
                    }
                    // The service independently ImageIO-decodes intrinsic pixels.
                    // Keep format/actual private bytes correlated at this boundary too.
                    let signature = artifact.format == .png ? Data([137, 80, 78, 71, 13, 10, 26, 10]) : Data([255, 216, 255])
                    guard output.starts(with: signature) else { throw OperationError(code: .verificationFailed) }
                }
            }
            try safePoint()
            try revalidateSources()
            var receipt: WorkerStageReceipt?
            if let output = product.bytes, let stageBaseline {
                receipt = try ReceiverCapabilities.write(output, to: stages[0], baseline: stageBaseline,
                    limit: request.transport.stage.byteLimit, safePoint: safePoint, didWrite: {
                        written = true
                        #if DEBUG
                        probe?.afterWrite()
                        #endif
                    })
                guard fsync(stages[0].fileDescriptor) == 0 else { throw OperationError(code: .verificationFailed) }
                try revalidateSources()
            }
            #if DEBUG
            if probe?.forcesCleanupFailure == true { throw OperationError(code: .verificationFailed) }
            #endif
            if request.phase == .compression {
                guard let preview = product.compressionPreview, let inspection = product.inspection, let receipt else {
                    throw OperationError(code: .verificationFailed)
                }
                try preview.validate(for: request, inspection: inspection, receipt: receipt)
            }
            let metadataResult: FoundationMetadataResult?
            if request.phase == .metadataSanitization {
                guard let receipt, let output = product.bytes, receipt.byteCount == output.count,
                      receipt.contentHash == ReceiverCapabilities.hash(output) else {
                    throw OperationError(code: .verificationFailed)
                }
                let result = FoundationMetadataResult(request: request, receipt: receipt)
                let operation = request.transport.operation
                var reply = FoundationStageReply(operationID: operation.operationID, sessionID: operation.sessionID,
                    revision: request.replyCorrelation, stageID: request.transport.stage.stageID,
                    inspection: product.inspection, stage: receipt, error: nil, cleanup: nil)
                reply.metadataSanitization = result
                try reply.validateMetadataSanitizationPayload(for: request)
                metadataResult = result
            } else {
                metadataResult = nil
            }
            if request.phase == .rasterRedaction {
                let operation = request.transport.operation
                var reply = FoundationStageReply(operationID: operation.operationID, sessionID: operation.sessionID,
                    revision: request.replyCorrelation, stageID: request.transport.stage.stageID,
                    inspection: product.inspection, stage: receipt, error: nil, cleanup: nil)
                reply.redactionManifest = product.redactionManifest
                reply.redactionEvidence = product.redactionEvidence
                try reply.validateRasterRedactionPayload(for: request)
            }
            if request.phase.isEditingStage { try validateEditingProduct(product, receipt: receipt) }
            if request.phase.isConversionStage {
                guard let result = product.conversion else { throw OperationError(code: .verificationFailed) }
                try result.validate(for: request, stage: receipt)
            }
            if request.phase == .pdfCreation {
                guard let receipt, let verification = product.pdfCreation else { throw OperationError(code: .verificationFailed) }
                try verification.validate(for: request, stage: receipt)
            }
            if request.phase == .pageTransform {
                guard let receipt, let first = product.pageTransform?.outputs.first,
                      receipt.byteCount == first.bytes.count, receipt.contentHash == ReceiverCapabilities.hash(first.bytes) else {
                    throw OperationError(code: .verificationFailed)
                }
            }
            if request.phase == .reviewList || request.phase == .reviewExport {
                var reply = FoundationStageReply(operationID: request.transport.operation.operationID,
                    sessionID: request.transport.operation.sessionID, revision: request.transport.sources[0].revision,
                    stageID: request.transport.stage.stageID, inspection: product.inspection, stage: receipt, error: nil, cleanup: nil)
                reply.reviewComments = product.reviewComments
                try ReviewReadAdmission.validate(reply, for: request)
            }
            try safePoint()
            finish(inspection: product.inspection, stage: receipt, error: nil, cleanRollback: true, product: product, metadataResult: metadataResult)
        } catch {
            #if DEBUG
            if let mode = probe?.mode, mode.rawValue.hasPrefix("ocr") {
                probe?.refuseOCR(mode: mode.rawValue, cancelled: (error as? OperationError)?.code == .cancelled)
            }
            #endif
            var rollback = true
            if written, let baseline = stageBaseline, let stage = stages.first {
                do {
                    #if DEBUG
                    probe?.beforeRollback()
                    #endif
                    let actual = try ReceiverCapabilities.stamp(stage)
                    guard actual.identity == baseline.identity, actual.links == 1 else { throw OperationError(code: .verificationFailed) }
                    #if DEBUG
                    probe?.attemptedRollback()
                    #endif
                    guard ftruncate(stage.fileDescriptor, 0) == 0, fsync(stage.fileDescriptor) == 0 else {
                        throw OperationError(code: .verificationFailed)
                    }
                    let after = try ReceiverCapabilities.stamp(stage)
                    guard after.identity == baseline.identity, after.size == 0 else { throw OperationError(code: .verificationFailed) }
                } catch { rollback = false; NativeExecutionLane.poison() }
            }
            finish(inspection: nil, stage: nil, error: (error as? OperationError) ?? OperationError(code: .verificationFailed), cleanRollback: rollback)
        }
    }
    private func validatePageBudget(_ product: FoundationStageProduct) throws {
        guard let pages = product.pageTransform, product.bytes == pages.outputs.first?.bytes else {
            throw OperationError(code: .verificationFailed)
        }
        try PageTransformAdmission.validate(pages, for: request)
        var envelope = FoundationStageReply(operationID: request.transport.operation.operationID,
            sessionID: request.transport.operation.sessionID, revision: request.transport.sources[0].revision,
            stageID: request.transport.stage.stageID, inspection: product.inspection, stage: nil, error: nil, cleanup: nil)
        envelope.pageTransform = pages
        // Conservative envelope reservation for the fixed receipt/real close
        // acknowledgement. No invented receipt or drain is encoded/delivered.
        guard try JSONEncoder().encode(envelope).count <= WorkerTransportCodec.maximumWireBytes - 4_096 else {
            throw OperationError(code: .resourceLimit)
        }
    }

    private func runComparison() throws -> (CompareResult, [ReceiverCapabilities.Stamp]) {
        guard sources.count == request.transport.sources.count, stages.isEmpty,
              (1...2).contains(sources.count) else { throw OperationError(code: .verificationFailed) }
        try safePoint()
        // Stage-less admission uses the same receiver stamps/read-only reads,
        // without opening or borrowing an inert transport.stage capability.
        let stamps = try sources.map { source in try safePoint(); return try ReceiverCapabilities.stamp(source) }
        guard Set(stamps.map(\.identity)).count == stamps.count, stamps.allSatisfy({ $0.links == 1 }) else {
            throw OperationError(code: .nameCollision)
        }
        for index in sources.indices {
            guard stamps[index].identity == request.transport.sources[index].identity.resourceIdentifier,
                  stamps[index].size == request.transport.sources[index].byteCount else {
                throw OperationError(code: .sourceChanged)
            }
        }
        var bytes: [Data] = []
        for index in sources.indices {
            try safePoint()
            bytes.append(try ReceiverCapabilities.read(sources[index], expected: request.transport.sources[index],
                baseline: stamps[index], safePoint: safePoint).0)
            try safePoint()
        }
        let secret = try credential.map { try EphemeralPDFCredential(wireBytes: $0) }
        let comparison = try comparisonNative(bytes, credential: secret)
        try safePoint()
        // Re-read/hash EVERY real descriptor, including the secondary source,
        // after all parser/render/alignment owners have drained on this lane.
        for index in sources.indices {
            try safePoint()
            _ = try ReceiverCapabilities.read(sources[index], expected: request.transport.sources[index],
                baseline: stamps[index], safePoint: safePoint)
            try safePoint()
        }
        // Cap the success envelope, reserving 512 bytes for the real bounded
        // 1/2-source cleanup object. Never fabricate a pre-close clean receipt.
        var checked = FoundationStageReply(operationID: request.transport.operation.operationID,
            sessionID: request.transport.operation.sessionID, revision: request.transport.sources[0].revision,
            stageID: request.transport.stage.stageID, inspection: nil, stage: nil, error: nil,
            cleanup: nil)
        checked.comparison = comparison
        try checked.validateComparisonPayload(for: request)
        guard try JSONEncoder().encode(checked).count <= WorkerTransportCodec.maximumWireBytes - 512 else {
            throw OperationError(code: .resourceLimit)
        }
        try safePoint()
        return (comparison, stamps)
    }

    private func comparisonNative(_ bytes: [Data], credential: EphemeralPDFCredential?) throws -> CompareResult {
        #if DEBUG
        var entered = false
        // Defer runs AFTER the autoreleasepool drains, on error/cancel as well
        // as success. enteredNative is signalled with the first real PDF owner
        // alive; the existing hold/cancel semaphore and watchdog stay effective.
        defer { if entered { probe?.balancedNative() } }
        let nativeEntered: (() -> Void)? = { [self] in entered = true; probe?.enteredNative() }
        #else
        let nativeEntered: (() -> Void)? = nil
        #endif
        return try autoreleasepool {
            try ComparisonService.execute(request, bytes: bytes, credential: credential,
                safePoint: safePoint, nativeEntered: nativeEntered)
        }
    }

    private func validateEditingProduct(_ product: FoundationStageProduct, receipt: WorkerStageReceipt?) throws {
        // Use the ACTUAL write receipt, never a producer-supplied dictionary or
        // a fabricated close acknowledgement. Failure still reaches rollback.
        var result = FoundationStageReply(operationID: request.transport.operation.operationID,
            sessionID: request.transport.operation.sessionID, revision: request.transport.sources[0].revision,
            stageID: request.transport.stage.stageID, inspection: product.inspection, stage: receipt, error: nil, cleanup: nil)
        result.textEditing = product.textEditing; result.imageElement = product.imageElement
        result.imageExtraction = product.imageExtraction; result.contentElements = product.contentElements
        result.importedPresentations = product.importedPresentations
        result.readerQuery = product.readerQuery; result.readerBookmarks = product.readerBookmarks
        result.readerDescription = product.readerDescription; result.readerRender = product.readerRender
        #if DEBUG
        result.redactionReview = product.review; result.redactionVerification = product.verification
        #endif
        try result.validateEditingPayload(for: request)
    }
    private func finish(inspection: FoundationStageInspection?, stage: WorkerStageReceipt?, error: OperationError?, cleanRollback: Bool, product: FoundationStageProduct? = nil, comparison: CompareResult? = nil, comparisonStamps: [ReceiverCapabilities.Stamp] = [],
                        metadataResult: FoundationMetadataResult? = nil) {
        #if DEBUG
        probe?.beforeClose()
        #endif
        var checkedError = error
        if request.phase == .compare, checkedError == nil {
            do {
                guard comparisonStamps.count == sources.count else { throw OperationError(code: .verificationFailed) }
                // Close the deliberate hold window with the admitted identities
                // and full metadata stamps; no new file authority or monitor.
                for (source, stamp) in zip(sources, comparisonStamps) {
                    try ReceiverCapabilities.unchanged(source, baseline: stamp)
                }
            } catch { checkedError = (error as? OperationError) ?? OperationError(code: .verificationFailed) }
        }
        let closed = ReceiverCapabilities.close(sources + stages)
        let expected = request.transport.sources.count
        let comparisonCounts = request.phase != .compare || (stages.isEmpty && sources.count == expected && closed.received == expected)
        let clean = cleanRollback && closed.received == closed.closed && comparisonCounts
        #if DEBUG
        if let mode = probe?.mode, mode.rawValue.hasPrefix("ocr"), !clean {
            probe?.refuseOCR(mode: mode.rawValue, cancelled: false)
        }
        #endif
        let terminal = state.withLock { s -> (deliver: Bool, cancelled: Bool) in
            guard !s.cleaned else { return (false, s.cancelled) }
            s.cleaned = true; s.deadline?.finish()
            s.watchdog?.cancel(); s.watchdog = nil
            return (true, s.cancelled)
        }
        guard terminal.deliver else { return }
        // Cancellation during the final close seam cannot return a read-only
        // result or a publishable artifact for the phases fenced here.
        let readOnlyReview = request.phase == .formInventory || request.phase == .reviewList || request.phase == .reviewExport || request.phase == .pdfCreation
            || request.usesT101Cancellation
        let finalError = (request.phase == .compare || readOnlyReview) && terminal.cancelled ? OperationError(code: .cancelled) : checkedError
        let includeProduct = clean && (!readOnlyReview || finalError == nil)
        NativeExecutionLane.end(token)
        NativeExecutionLane.release(token)
        let ack = clean ? FoundationStageCleanup(operationID: request.transport.operation.operationID,
            stageID: request.transport.stage.stageID, received: closed.received, closed: closed.closed) : nil
        #if DEBUG
        var result = FoundationStageReply(operationID: request.transport.operation.operationID,
            sessionID: request.transport.operation.sessionID, revision: request.replyCorrelation,
            stageID: request.transport.stage.stageID, inspection: includeProduct ? inspection : nil, stage: includeProduct ? stage : nil,
            error: clean ? finalError : OperationError(code: .verificationFailed), cleanup: ack)
        #else
        var result = FoundationStageReply(operationID: request.transport.operation.operationID,
            sessionID: request.transport.operation.sessionID, revision: request.replyCorrelation,
            stageID: request.transport.stage.stageID, inspection: includeProduct ? inspection : nil, stage: includeProduct ? stage : nil,
            error: clean ? finalError : OperationError(code: .verificationFailed), cleanup: ack)
        #endif
        if clean, finalError == nil {
            result.metadataSanitization = metadataResult
            result.compressionPreview = product?.compressionPreview
            result.redactionManifest = product?.redactionManifest
            result.redactionEvidence = product?.redactionEvidence
            result.reviewComments = product?.reviewComments
            result.formInventory = product?.formInventory
            result.signingEligibility = product?.signingEligibility
            result.pageTransform = product?.pageTransform
            result.pdfCreation = product?.pdfCreation
            result.conversion = product?.conversion
            if request.phase == .compare { result.comparison = comparison }
            result.readerQuery = product?.readerQuery
            result.readerBookmarks = product?.readerBookmarks
            result.readerDescription = product?.readerDescription
            result.readerRender = product?.readerRender
            if request.phase.isTextStage { result.textEditing = product?.textEditing }
            if request.phase == .imageInspect { result.imageElement = product?.imageElement }
            if request.phase == .imageExtract { result.imageExtraction = product?.imageExtraction }
            if request.phase == .contentInspect { result.contentElements = product?.contentElements }
            if request.phase == .presentationInspect { result.importedPresentations = product?.importedPresentations }
        }
        #if DEBUG
        if clean, finalError == nil {
            result.redactionReview = product?.review
            result.redactionVerification = product?.verification
        }
        if clean, finalError == nil, stage != nil { probe?.completedOCRStage() }
        probe?.closed(closed.closed, clean: clean)
        #endif
        if request.phase == .compare || readOnlyReview, clean {
            do { try result.validate(for: request) }
            catch {
                // No partial/unbound comparison can escape even an internal
                // validation failure. Actual source-close counts remain intact.
                result = FoundationStageReply(operationID: request.transport.operation.operationID,
                    sessionID: request.transport.operation.sessionID, revision: request.replyCorrelation,
                    stageID: request.transport.stage.stageID, inspection: nil, stage: nil,
                    error: OperationError(code: .verificationFailed), cleanup: ack)
            }
        }
        #if DEBUG
        complete(token, (try? FoundationRedactionWire.bounded(result)) ?? Data())
        #else
        let encoded = try? JSONEncoder().encode(result)
        complete(token, encoded.flatMap { $0.count <= WorkerTransportCodec.maximumWireBytes ? $0 : nil } ?? Data())
        #endif
        if !clean { NativeExecutionLane.poison(); _exit(74) }
    }
}

#if DEBUG
/// Bounded observability for the real job, using its existing lane/watchdog.
/// Pauses model native/cleanup occupancy; they are not simulated OS failures.
private nonisolated final class FoundationStageProbe: Sendable {
    let operationID: UUID
    let mode: FoundationQualificationMode?
    private nonisolated struct State {
        var phase = FoundationQualificationPhase.running
        var released = false, cancelled = false
        var nativeEntered = false, nativeBalanced = false, wrote = false, cleanupComplete = false
        var rollbackAttempts = 0, closePasses = 0, closedHandles = 0
        var comparatorMatched: Bool?
        var diagnostics: [FoundationFidelityDiagnostic] = []
        var ocrEvidence: Data?
        var readerEvidence: Data?
        var ocrProgress: FoundationOCRProgress?
    }
    private let state = Mutex(State())
    private let barrier = DispatchSemaphore(value: 0)
    init(operationID: UUID, mode: FoundationQualificationMode?) { self.operationID = operationID; self.mode = mode }
    var forcesCleanupFailure: Bool {
        guard let mode else { return false }
        return [.beforeRollback, .beforeClose, .stallRollback, .stallClose].contains(mode)
    }
    private var stalls: Bool { mode == .stallRollback || mode == .stallClose || mode == .ocrUnresponsiveRecognition || mode == .redactionUnresponsive }
    private func pause(_ phase: FoundationQualificationPhase) {
        let held = state.withLock { s in
            guard !s.released, !s.cancelled || stalls else { return false }
            s.phase = phase; return true
        }
        if held { barrier.wait() } // The independent operation/cancellation watchdog remains armed.
    }
    func release() {
        guard !stalls else { return } // Deliberate DEBUG fault; only existing watchdog may terminate it.
        let signal = state.withLock { s in guard !s.released else { return false }; s.released = true; return true }
        if signal { barrier.signal() }
    }
    func cancel() {
        state.withLock { $0.cancelled = true }
        if mode == .redactionBeforeVerifier || mode == .redactionAfterVerification || mode == .nativeEntered || mode == .afterWrite || mode == .ocrAfterRecognition || mode == .ocrBeforeRecognition || mode == .ocrAfterWrite { release() }
    }
    func enteredNative() {
        state.withLock { $0.nativeEntered = true }
        if mode == .nativeEntered { pause(.nativeHeld) }
    }
    func redactionCheckpoint(verified: Bool) {
        if verified, mode == .redactionAfterVerification { pause(.redactionVerifiedHeld) }
        if !verified, mode == .redactionBeforeVerifier || mode == .redactionUnresponsive { pause(.redactionBeforeVerifierHeld) }
    }
    func balancedNative() { state.withLock { $0.nativeBalanced = true } }
    func afterWrite() {
        let first = state.withLock { s in let first = !s.wrote; s.wrote = true; return first }
        if first, mode == .afterWrite || mode == .ocrAfterWrite { pause(.writeHeld) }
    }
    func beforeRollback() { if mode == .beforeRollback || mode == .stallRollback { pause(.rollbackHeld) } }
    func attemptedRollback() { state.withLock { $0.rollbackAttempts += 1 } }
    func beforeClose() {
        if mode == .beforeClose || mode == .stallClose { pause(.closeHeld) }
        state.withLock { $0.closePasses += 1 }
    }
    func closed(_ count: Int, clean: Bool) {
        state.withLock { s in s.closedHandles = count; s.cleanupComplete = clean; s.phase = .finished }
    }
    func comparator(_ matches: Bool) { state.withLock { $0.comparatorMatched = matches } }
    func diagnose(_ transition: String, _ category: String) {
        let value = FoundationFidelityDiagnostic(transition: transition, category: category)
        guard value.isFixed else { return }
        state.withLock { s in if s.diagnostics.count < 4 { s.diagnostics.append(value) } }
    }
    func refuseOCR(mode: String, cancelled: Bool) {
        let previous = state.withLock { ($0.ocrEvidence, $0.ocrProgress) }
        var report = previous.0.flatMap { try? JSONDecoder().decode(OCRPrototype.Report.self, from: $0) } ?? OCRPrototype.Report()
        report.status = "INCOMPLETE"
        report.language = OCRPrototype.language(for: mode)
        if report.reason == nil {
            report.reason = previous.0 == nil ? "sourceOrStageRefusedBeforeRecognition" : "stageOrFinalValidationRefused"
        }
        if let bytes = try? OCRPrototype.evidence(report) { recordOCR(bytes) }
        progressOCR(FoundationOCRProgress(phase: cancelled ? .cancelled : .incomplete,
            processedPages: previous.1?.processedPages ?? 0, totalPages: previous.1?.totalPages ?? 0, pageIndex: nil))
    }
    func completedOCRStage() {
        let progress = state.withLock { $0.ocrProgress }
        guard let progress else { return }
        progressOCR(FoundationOCRProgress(phase: .finished, processedPages: progress.processedPages,
            totalPages: progress.totalPages, pageIndex: nil))
    }
    func progressOCR(_ progress: FoundationOCRProgress) {
        state.withLock { $0.ocrProgress = progress }
        if progress.phase == .recognizing, mode == .ocrBeforeRecognition || mode == .ocrUnresponsiveRecognition {
            pause(.ocrRecognitionPending)
        }
    }
    func afterOCRRecognition() {
        if mode == .ocrAfterRecognition { pause(.ocrRecognitionHeld) }
    }
    func recordOCR(_ bytes: Data) {
        state.withLock { s in if bytes.count <= 32_768 { s.ocrEvidence = bytes } }
    }
    func recordReader(_ bytes: Data) {
        guard mode == .beforeClose || mode == .afterWrite, bytes.count <= 32_768 else { return }
        state.withLock { $0.readerEvidence = bytes }
    }
    func observation() -> FoundationQualificationObservation {
        let active = NativeExecutionLane.snapshot().active
        return state.withLock { s in
            var value = FoundationQualificationObservation(operationID: operationID, processID: getpid(),
            phase: s.phase, nativeEntered: s.nativeEntered, nativeBalanced: s.nativeBalanced, wrote: s.wrote,
            rollbackAttempts: s.rollbackAttempts, closePasses: s.closePasses, closedHandles: s.closedHandles,
            cleanupComplete: s.cleanupComplete, activeNativeJobs: active, comparatorMatched: s.comparatorMatched, diagnostics: s.diagnostics)
            value.ocrEvidence = s.ocrEvidence
            value.readerEvidence = s.readerEvidence
            value.ocrProgress = s.ocrProgress
            return value
        }
    }
}
#endif
