import CryptoKit
import Darwin
import Foundation
import PDFKit

nonisolated struct CommittedWorkerSnapshot: Sendable {
    let handle: FileHandle
    let revision: DocumentRevision
    let source: WorkerSourceDescriptor
}

/// A candidate for the existing commit/new-copy publication owners. Construction
/// stays private so a hash/UUID supplied by a caller cannot manufacture success.
nonisolated struct FoundationStageCandidate: Sendable {
    let operation: OperationRequest
    let base: DocumentRevision
    let artifact: OutputVerifiedFileArtifact
    let manifest: PageManifest
    fileprivate init(operation: OperationRequest, base: DocumentRevision, artifact: OutputVerifiedFileArtifact, manifest: PageManifest) {
        self.operation = operation; self.base = base; self.artifact = artifact; self.manifest = manifest
    }
}

/// Normal host entry; no qualification selectors and no automatic signature consent.
@MainActor final class FoundationStageCoordinator {
    private let client: DocumentWorkerClient
    init(client: DocumentWorkerClient) { self.client = client }

    func prepare(store: SessionStore, sessionID: SessionID, expectedBase: RevisionID,
                 regenerating pages: OrderedPageRange, privateStageURL: URL, credential: EphemeralPDFCredential?,
                 signatureConsent: @MainActor (FoundationStageInspection, SignatureInvalidationWarning) async throws -> SignatureInvalidationConsent?)
        async throws -> FoundationStageCandidate {
        try await run(store: store, sessionID: sessionID, expectedBase: expectedBase,
            regenerating: pages, privateStageURL: privateStageURL, credential: credential,
            plan: FoundationStageHostPlan(), signatureConsent: signatureConsent)
    }

    #if DEBUG
    /// T021 harness entry only; no user UI, command registration or final US7 domain values.
    func prepareRedactionForQualification(store: SessionStore, sessionID: SessionID, expectedBase: RevisionID,
        regions: [FoundationRedactionRegion], render: FoundationRedactionRender = FoundationRedactionWire.render72,
        privateStageURL: URL, credential: EphemeralPDFCredential? = nil,
        lossConsent: @escaping @MainActor (FoundationRedactionReview) async throws -> FoundationRedactionConsent?)
        async throws -> FoundationStageCandidate {
        let current = try await store.snapshot(sessionID: sessionID)
        guard current.currentRevisionID == expectedBase,
              let base = current.revisions.first(where: { $0.revisionID == expectedBase }) else {
            throw OperationError(code: .revisionConflict)
        }
        return try await run(store: store, sessionID: sessionID, expectedBase: expectedBase,
            regenerating: OrderedPageRange(pageIDs: base.pageManifest.pageIDs), privateStageURL: privateStageURL,
            credential: credential,
            plan: FoundationStageHostPlan(redaction: .init(regions: regions, render: render, consent: lossConsent))) { _, _ in nil }
    }
    #endif

    private func run(store: SessionStore, sessionID: SessionID, expectedBase: RevisionID,
                 regenerating pages: OrderedPageRange, privateStageURL: URL, credential: EphemeralPDFCredential?,
                 plan: FoundationStageHostPlan,
                 signatureConsent: @MainActor (FoundationStageInspection, SignatureInvalidationWarning) async throws -> SignatureInvalidationConsent?)
        async throws -> FoundationStageCandidate {
        let operation = OperationRequest(operationID: UUID(), sessionID: sessionID, expectedRevisionID: expectedBase,
            command: .foundationRoundTrip(regenerating: pages), idempotencyKey: UUID())
        let snapshot = try await store.openCommittedSnapshot(sessionID: sessionID, expectedBase: expectedBase, operationID: operation.operationID)
        var sourceOwner: FileHandle? = snapshot.handle
        var output: FileHandle?
        var created = false
        var stageIdentity: Data?
        var closeFailed = false
        do {
            _ = try pages.validated(in: snapshot.revision.pageManifest)
            let opened = try await Task.detached { () -> (FileHandle, Data) in
                guard privateStageURL.isFileURL else { throw OperationError(code: .unsupportedContent) }
                var parent = stat()
                guard lstat(privateStageURL.deletingLastPathComponent().path, &parent) == 0,
                      parent.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR), parent.st_uid == geteuid(),
                      parent.st_mode & 0o077 == 0 else { throw OperationError(code: .permissionDenied) }
                let fd = Darwin.open(privateStageURL.path, O_CREAT | O_EXCL | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
                guard fd >= 0 else { throw OperationError(code: errno == EEXIST ? .nameCollision : .destinationUnavailable) }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                var info = stat()
                guard fstat(fd, &info) == 0 else {
                    try handle.close(); throw OperationError(code: .verificationFailed)
                }
                return (handle, FoundationStageHostIO.identity(info))
            }.value
            output = opened.0; stageIdentity = opened.1; created = true
            let transport = WorkerTransportRequest(schemaVersion: 1, operation: operation, sources: [snapshot.source],
                stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: opened.1, byteLimit: WorkerTransportCodec.maximumStageBytes))
            #if DEBUG
            var inspectionRequest = FoundationStageRequest(transport: transport, manifest: snapshot.revision.pageManifest, phase: .inspect)
            #else
            let inspectionRequest = FoundationStageRequest(transport: transport, manifest: snapshot.revision.pageManifest, phase: .inspect)
            #endif
            #if DEBUG
            if let input = plan.redaction {
                let independent = try FoundationRedactionWire.expected(for: inspectionRequest, regions: input.regions, render: input.render)
                inspectionRequest = FoundationStageRequest(transport: transport, manifest: snapshot.revision.pageManifest, phase: .redactionPrepare)
                inspectionRequest.redaction = .init(request: independent, review: nil, consent: nil)
            }
            #endif
            let inspected = try await client.execute(inspectionRequest, credential: credential, sources: [snapshot.handle], stages: [])
            if let error = inspected.error { throw error }
            guard let inspection = inspected.inspection else { throw OperationError(code: .verificationFailed) }
            let warning = try PermissionAuthorizer.warning(for: .edit, request: operation, source: snapshot.source, inspection: inspection.policy)
            var consent: SignatureInvalidationConsent?
            if let warning { consent = try await signatureConsent(inspection, warning) }
            try PermissionAuthorizer.authorize(.edit, request: operation, source: snapshot.source, inspection: inspection.policy, consent: consent)
            #if DEBUG
            var request = FoundationStageRequest(transport: transport, manifest: snapshot.revision.pageManifest,
                phase: .roundTrip, consent: consent.map(FoundationSignatureConsent.init))
            #else
            let request = FoundationStageRequest(transport: transport, manifest: snapshot.revision.pageManifest,
                phase: .roundTrip, consent: consent.map(FoundationSignatureConsent.init))
            #endif
            #if DEBUG
            var reviewed: FoundationRedactionReview?
            var lossConsent: FoundationRedactionConsent?
            if let input = plan.redaction {
                guard let review = inspected.redactionReview, let expected = inspectionRequest.redaction?.request,
                      review.request == expected else { throw OperationError(code: .verificationFailed) }
                try PermissionAuthorizer.authorize(.copy, request: operation, source: snapshot.source, inspection: inspection.policy)
                let accepted = try await input.consent(review)
                guard let accepted else { throw OperationError(code: .fidelityRequiresReview) }
                try accepted.validate(review: review)
                let current = try await store.snapshot(sessionID: sessionID)
                guard current.currentRevisionID == expectedBase else { throw OperationError(code: .revisionConflict) }
                request = FoundationStageRequest(transport: transport, manifest: snapshot.revision.pageManifest, phase: .redactionApply)
                request.redaction = .init(request: expected, review: review, consent: accepted)
                reviewed = review; lossConsent = accepted
            }
            let admittedReview = reviewed, admittedConsent = lossConsent
            let admittedRequest = request
            #endif
            let result = try await client.execute(request, credential: credential, sources: [snapshot.handle], stages: [opened.0])
            if let error = result.error { throw error }
            guard let receipt = result.stage, result.inspection == inspection, client.foundationDrained else {
                throw OperationError(code: .verificationFailed)
            }
            // Actual descriptor readback, independent platform parse, source rehash.
            try await Task.detached {
                let source = try FoundationStageHostIO.read(snapshot.handle, limit: snapshot.source.byteCount)
                let stage = try FoundationStageHostIO.read(opened.0, limit: receipt.byteCount)
                guard FoundationStageHostIO.hash(source) == snapshot.source.revision.contentHash,
                      FoundationStageHostIO.hash(stage) == receipt.contentHash else { throw OperationError(code: .verificationFailed) }
                #if DEBUG
                if let review = admittedReview, let consent = admittedConsent {
                    try FoundationRedactionHostMapping.verify(original: source, stage: stage,
                        request: admittedRequest, reply: result, review: review, consent: consent)
                } else {
                    try FoundationStageHostIO.compare(source, stage, credential: credential, pages: snapshot.revision.pageManifest.pageIDs.count)
                }
                #else
                try FoundationStageHostIO.compare(source, stage, credential: credential, pages: snapshot.revision.pageManifest.pageIDs.count)
                #endif
            }.value
            let current = try await store.snapshot(sessionID: sessionID)
            guard current.currentRevisionID == expectedBase else { throw OperationError(code: .revisionConflict) }
            // Both checked closes precede candidate construction.
            sourceOwner = nil; output = nil
            let closeOK = await Task.detached { () -> Bool in
                var ok = true
                do { try snapshot.handle.close() } catch { ok = false }
                do { try opened.0.close() } catch { ok = false }
                return ok
            }.value
            guard closeOK else { closeFailed = true; throw OperationError(code: .verificationFailed) }
            return FoundationStageCandidate(operation: operation, base: snapshot.revision,
                artifact: OutputVerifiedFileArtifact(url: privateStageURL, sha256: receipt.contentHash,
                    byteCount: receipt.byteCount, verificationID: operation.operationID), manifest: snapshot.revision.pageManifest)
        } catch {
            let owned = output, ownedSource = sourceOwner
            output = nil; sourceOwner = nil
            let mayRemove = created && !closeFailed
            let expectedIdentity = stageIdentity
            // One close attempt each, never retrying a descriptor number after failure.
            let cleanupOK = await Task.detached { () -> Bool in
                var clean = true
                if let ownedSource { do { try ownedSource.close() } catch { clean = false } }
                if let owned { do { try owned.close() } catch { clean = false } }
                if mayRemove && clean {
                    var current = stat()
                    if let expectedIdentity, lstat(privateStageURL.path, &current) == 0,
                       FoundationStageHostIO.identity(current) == expectedIdentity, current.st_nlink == 1 {
                        do { try FileManager.default.removeItem(at: privateStageURL) } catch { clean = false }
                    } else { clean = false }
                }
                return clean
            }.value
            if !cleanupOK { throw OperationError(code: .verificationFailed) }
            throw error
        }
    }
}

nonisolated enum FoundationStageHostIO {
    static func identity(_ info: stat) -> Data {
        Data([UInt64(UInt32(bitPattern: info.st_dev)), UInt64(info.st_ino)].flatMap { value in
            (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        })
    }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func read(_ handle: FileHandle, limit: Int64) throws -> Data {
        var info = stat()
        guard limit > 0, limit <= WorkerTransportCodec.maximumStageBytes,
              fstat(handle.fileDescriptor, &info) == 0, info.st_size == limit, info.st_nlink == 1 else {
            throw OperationError(code: .verificationFailed)
        }
        var bytes = Data(count: Int(limit)), offset = 0
        while offset < bytes.count {
            try Task.checkCancellation()
            let length = min(65_536, bytes.count - offset)
            let count = bytes.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress!.advanced(by: offset), length, off_t(offset)) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw OperationError(code: .verificationFailed) }
            offset += count
        }
        return bytes
    }
    static func compare(_ input: Data, _ output: Data, credential: EphemeralPDFCredential?, pages: Int) throws {
        try autoreleasepool {
            func open(_ bytes: Data) throws -> PDFDocument {
                guard let doc = PDFDocument(data: bytes) else { throw OperationError(code: .invalidPDF) }
                if let credential { guard credential.withPassword({ doc.unlock(withPassword: $0) }) else { throw OperationError(code: .authenticationFailed) } }
                guard !doc.isLocked, doc.pageCount == pages else { throw OperationError(code: .verificationFailed) }
                return doc
            }
            let a = try open(input), b = try open(output)
            guard a.isEncrypted == b.isEncrypted, a.permissionsStatus == b.permissionsStatus, a.accessPermissions == b.accessPermissions,
                  NSDictionary(dictionary: a.documentAttributes ?? [:]).isEqual(to: b.documentAttributes ?? [:]) else {
                throw OperationError(code: .fidelityRequiresReview)
            }
            for index in 0..<pages {
                guard let x = a.page(at: index), let y = b.page(at: index), x.rotation == y.rotation,
                      x.bounds(for: .mediaBox) == y.bounds(for: .mediaBox), x.bounds(for: .cropBox) == y.bounds(for: .cropBox),
                      x.string == y.string, x.annotations.count == y.annotations.count else { throw OperationError(code: .fidelityRequiresReview) }
                for (left, right) in zip(x.annotations, y.annotations) {
                    guard left.type == right.type, left.bounds == right.bounds, left.contents == right.contents,
                          left.url == right.url, left.fieldName == right.fieldName,
                          left.widgetFieldType == right.widgetFieldType, left.widgetStringValue == right.widgetStringValue,
                          left.buttonWidgetStateString == right.buttonWidgetStateString else {
                        throw OperationError(code: .fidelityRequiresReview)
                    }
                    switch (left.destination, right.destination) {
                    case (nil, nil): break
                    case (let from?, let to?):
                        guard let fromPage = from.page, let toPage = to.page,
                              a.index(for: fromPage) == b.index(for: toPage), from.point == to.point, from.zoom == to.zoom else {
                            throw OperationError(code: .fidelityRequiresReview)
                        }
                    default: throw OperationError(code: .fidelityRequiresReview)
                    }
                }
            }
        }
    }
}

/// Request values on the existing coordinator stack, not a new lifetime owner.
@MainActor private struct FoundationStageHostPlan {
    #if DEBUG
    var redaction: FoundationRedactionHostInput? = nil
    #endif
}
#if DEBUG
@MainActor private struct FoundationRedactionHostInput {
    let regions: [FoundationRedactionRegion]
    let render: FoundationRedactionRender
    let consent: @MainActor (FoundationRedactionReview) async throws -> FoundationRedactionConsent?
}
#endif
