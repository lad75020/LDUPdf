import CoreGraphics
import Foundation
import PDFKit

/// Production synchronous adapter. FoundationStageJob owns FDs/deadlines;
/// PDFEngine owns native preflight and the existing Process mutex. This service
/// neither dispatches work nor initializes PDFium. No native owner escapes.
nonisolated enum LinkAttachmentService {
    nonisolated struct Product: Sendable { let bytes: Data; let affectedPageID: PageID }

    static func inspect(_ bytes: Data, operation: OperationRequest, source: WorkerSourceDescriptor,
                        manifest: PageManifest, inspection: FoundationStageInspection,
                        safePoint: @escaping () throws -> Void) throws -> [ContentElement] {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        return try autoreleasepool {
            try safePoint()
            try bind(bytes, operation: operation, source: source, manifest: manifest, inspection: inspection)
            guard case .content(.hitTest(let pageID, let point)) = operation.command else { throw unsupported() }
            guard point.x.isFinite, point.y.isFinite else { throw unsupported() }
            guard let ordinal = manifest.pageIDs.firstIndex(of: pageID) else { throw OperationError(code: .revisionConflict) }
            try safePoint()
            let inventory = try T035AnnotationInventory(bytes: bytes, manifest: manifest, operation: operation, safePoint: safePoint)
            let native = try PDFKitStage.authenticated(bytes, credential: nil)
            try inventory.validateNative(native, safePoint: safePoint)
            let result = inventory.entries.filter { entry in
                entry.visible && entry.pageIndex == ordinal && T035AnnotationInventory.rect(entry.element.bounds).contains(CGPoint(x: point.x, y: point.y))
            }.map(\.element)
            try safePoint(); return result
        }
    }

    static func mutate(_ bytes: Data, operation: OperationRequest, source: WorkerSourceDescriptor,
                       manifest: PageManifest, inspection: FoundationStageInspection,
                       resources: [SelectedAttachmentResource] = [], consent: SignatureInvalidationConsent? = nil,
                       captureCandidate: ((Data) -> Void)? = nil,
                       rawIDLoss: Int = 0, safePoint: @escaping () throws -> Void) throws -> Product {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        return try autoreleasepool {
            try safePoint()
            try bind(bytes, operation: operation, source: source, manifest: manifest, inspection: inspection)
            try PermissionAuthorizer.authorize(.edit, request: operation, source: source, inspection: inspection.policy, consent: consent)
            try inspection.permissions.authorize(.annotate)
            guard inspection.signatureCount == 0, inspection.certificationPermissions.allSatisfy({ $0 == 0 }) else {
                throw OperationError(code: .permissionDenied)
            }
            try safePoint()
            guard case .content(let command) = operation.command else { throw unsupported() }
            let inventory = try T035AnnotationInventory(bytes: bytes, manifest: manifest, operation: operation, safePoint: safePoint)
            let native = try PDFKitStage.authenticated(bytes, credential: nil)
            guard native.allowsDocumentChanges, native.allowsCommenting else { throw OperationError(code: .permissionDenied) }
            try inventory.validateNative(native, safePoint: safePoint)
            let facts = try LDUPdfNativeStage.inspect(bytes, password: nil)
            // Existing DEBUG raw-ID faults still exercise genuine SDK bytes.
            // Normal closed web commands ALWAYS use the approved typed route;
            // a typed author/proof failure is never retried through PDFKit.
            #if DEBUG
            let sdkWebQualification = rawIDLoss != 0
            #else
            let sdkWebQualification = false
            #endif
            var typedCandidate: Data?
            var annotationIndex = -1
            var sdkChange = "add"
            let pageIndex: Int
            switch command {
            case .addLink(let id, let bounds, let target):
                guard resources.isEmpty else { throw unsupported() }
                pageIndex = try page(id, manifest: manifest)
                guard let selected = native.page(at: pageIndex) else { throw OperationError(code: .revisionConflict) }
                try T035AnnotationInventory.validate(bounds: bounds, box: selected.bounds(for: .mediaBox))
                _ = try T035AnnotationInventory.validatedTarget(target, context: inventory.context)
                let annotation = PDFAnnotation(bounds: T035AnnotationInventory.rect(bounds), forType: .link, withProperties: nil)
                let border = PDFBorder(); border.lineWidth = 0; annotation.border = border
                if case .internal(let anchor) = target, anchor.kind == .fit {
                    typedCandidate = try checkpoint(safePoint) { check in
                        try LDUPdfNativeStage.authorFit(bytes, expectedFacts: facts, page: pageIndex, annotationIndex: -1,
                            targetPage: Self.page(anchor.pageID, manifest: manifest), bounds: coordinates(bounds), safePoint: check)
                    }
                } else if case .internal(let anchor) = target {
                    typedCandidate = try authorXYZ(bytes, facts: facts, pageIndex: pageIndex, annotationIndex: -1,
                        bounds: bounds, anchor: anchor, document: native, manifest: manifest, safePoint: safePoint)
                } else if case .web(let uri) = target, !sdkWebQualification {
                    typedCandidate = try authorURI(bytes, facts: facts, pageIndex: pageIndex, annotationIndex: -1,
                        bounds: bounds, uri: uri, safePoint: safePoint)
                } else {
                    try apply(target, to: annotation, in: native, manifest: manifest)
                    try safePoint(); selected.addAnnotation(annotation)
                }
                // The public initializer adds an unrequested wall-clock /M.
                // Do not author that extra metadata for a newly selected link.
                // Existing annotations and their dates are never touched here.
                annotation.modificationDate = nil
            case .changeLink(let token, let target):
                guard resources.isEmpty else { throw unsupported() }
                let selected = try inventory.bind(token)
                guard selected.element.kind == .link else { throw unsupported() }
                try selected.element.authorizeEditing(in: inventory.context, permissions: inspection.permissions)
                let replacement = try T035AnnotationInventory.validatedTarget(target, context: inventory.context)
                guard selected.element.payload != .link(descriptor: replacement) else { throw unsupported() }
                pageIndex = selected.pageIndex
                annotationIndex = selected.annotationIndex
                sdkChange = "change"
                guard let page = native.page(at: pageIndex), page.annotations.indices.contains(annotationIndex) else { throw OperationError(code: .revisionConflict) }
                let annotation = page.annotations[annotationIndex]
                if case .internal(let anchor) = target, anchor.kind == .fit {
                    typedCandidate = try checkpoint(safePoint) { check in
                        try LDUPdfNativeStage.authorFit(bytes, expectedFacts: facts, page: pageIndex, annotationIndex: annotationIndex,
                            targetPage: Self.page(anchor.pageID, manifest: manifest), bounds: coordinates(selected.element.bounds), safePoint: check)
                    }
                } else if case .internal(let anchor) = target {
                    typedCandidate = try authorXYZ(bytes, facts: facts, pageIndex: pageIndex, annotationIndex: annotationIndex,
                        bounds: selected.element.bounds, anchor: anchor, document: native, manifest: manifest, safePoint: safePoint)
                } else if case .web(let uri) = target, !sdkWebQualification {
                    typedCandidate = try authorURI(bytes, facts: facts, pageIndex: pageIndex, annotationIndex: annotationIndex,
                        bounds: selected.element.bounds, uri: uri, safePoint: safePoint)
                } else {
                    annotation.removeValue(forAnnotationKey: .action)
                    annotation.removeValue(forAnnotationKey: .destination)
                    try apply(target, to: annotation, in: native, manifest: manifest)
                }
            case .removeElement(let token):
                guard resources.isEmpty else { throw unsupported() }
                let selected = try inventory.bind(token)
                try selected.element.authorizeEditing(in: inventory.context, permissions: inspection.permissions)
                pageIndex = selected.pageIndex
                annotationIndex = selected.annotationIndex
                sdkChange = "remove"
                guard let page = native.page(at: pageIndex), page.annotations.indices.contains(annotationIndex) else { throw OperationError(code: .revisionConflict) }
                if selected.element.kind == .attachment, case .attachment = selected.element.payload {
                    // Explicit selected FileAttachment removal on the ORIGINAL
                    // graph. Never serialize or repair an SDK document here.
                    guard selected.attachmentResource != nil else { throw unsupported() }
                    typedCandidate = try checkpoint(safePoint) { check in
                        try LDUPdfNativeStage.removeAttachment(bytes, expectedFacts: facts, page: pageIndex,
                            annotationIndex: annotationIndex, annotationObject: selected.reference.object,
                            annotationGeneration: selected.reference.generation,
                            bounds: coordinates(selected.element.bounds), safePoint: check)
                    }
                } else if selected.element.kind == .link, case .link(let descriptor) = selected.element.payload,
                   case .web = descriptor.target, !sdkWebQualification {
                    typedCandidate = try checkpoint(safePoint) { check in
                        try LDUPdfNativeStage.removeWebLink(bytes, expectedFacts: facts, page: pageIndex,
                            annotationIndex: annotationIndex, bounds: coordinates(selected.element.bounds), safePoint: check)
                    }
                } else {
                    // Internal-Link removal retains its existing route.
                    page.removeAnnotation(page.annotations[annotationIndex])
                }
            case .addAttachment(let id, let fileName, let resourceID):
                pageIndex = try page(id, manifest: manifest)
                guard resources.count == 1, let selected = resources.first, selected.descriptor.resourceID == resourceID else {
                    throw OperationError(code: .revisionConflict)
                }
                _ = try SelectedAttachmentResource(descriptor: selected.descriptor, bytes: selected.bytes)
                guard selected.descriptor.fileName == fileName, let page = native.page(at: pageIndex) else { throw OperationError(code: .revisionConflict) }
                // Closed visible placement in the selected page's crop/media intersection.
                let box = page.bounds(for: .mediaBox).intersection(page.bounds(for: .cropBox))
                guard !box.isNull, box.width >= 60, box.height >= 120 else { throw unsupported() }
                let rect = CGRect(x: box.minX+20, y: box.maxY-100, width: 20, height: 20)
                let bounds = PDFQuad(lowerLeft: .init(x: rect.minX, y: rect.minY), lowerRight: .init(x: rect.maxX, y: rect.minY),
                    upperRight: .init(x: rect.maxX, y: rect.maxY), upperLeft: .init(x: rect.minX, y: rect.maxY))
                try T035AnnotationInventory.validate(bounds: bounds, box: box)
                typedCandidate = try checkpoint(safePoint) { check in
                    try LDUPdfNativeStage.authorAttachment(bytes, expectedFacts: facts, page: pageIndex, fileName: fileName,
                        payload: selected.bytes, bounds: coordinates(bounds), safePoint: check)
                }
            default: throw unsupported()
            }
            try safePoint()
            let candidate: Data
            if let typedCandidate { candidate = typedCandidate }
            else {
                guard let generated = native.dataRepresentation(), !generated.isEmpty, generated != bytes else { throw OperationError(code: .verificationFailed) }
                guard generated.count <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .resourceLimit) }
                // Capture genuine SDK-returned IDs immediately, independently
                // from actual memory bytes, BEFORE any qualification corruption.
                // The private value never crosses XPC or survives this call.
                let observedIDs = try checkpoint(safePoint) { check in
                    try LDUPdfNativeStage.observeSDKLinkIDs(bytes, candidate: generated, safePoint: check)
                }
                if annotationIndex < 0 { annotationIndex = try inventory.syntax.annotations(page: inventory.pageReferences[pageIndex]).count }
                // SDK payload remains authoritative only for internal-Link
                // removals and the explicit DEBUG raw-ID qualification. Prove all
                // retained generated graphs before applying only its actual
                // annotation delta to the original graph/trailer.
                candidate = try checkpoint(safePoint) { check in
                    #if DEBUG
                    if rawIDLoss != 0 {
                        return try LDUPdfNativeStage.applySDKLinkRawIDLossForQualification(bytes, expectedFacts: facts, candidate: generated, observedIDs: observedIDs,
                            page: pageIndex, annotationIndex: annotationIndex, change: sdkChange, loss: rawIDLoss, safePoint: check)
                    }
                    #endif
                    return try LDUPdfNativeStage.applySDKLink(bytes, expectedFacts: facts, candidate: generated, observedIDs: observedIDs, page: pageIndex,
                        annotationIndex: annotationIndex, change: sdkChange, safePoint: check)
                }
            }
            guard !candidate.isEmpty, candidate != bytes, candidate.count <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .verificationFailed) }
            captureCandidate?(candidate)
            try safePoint()
            let actual: T035AnnotationInventory
            do { actual = try T035AnnotationInventory(bytes: candidate, manifest: manifest, operation: operation, safePoint: safePoint) }
            catch let error as OperationError where error.code == .cancelled || error.code == .resourceLimit { throw error }
            catch { throw OperationError(code: .fidelityRequiresReview) }
            try T035StageVerifier.verify(original: inventory, actual: actual, command: command,
                manifest: manifest, resources: resources, safePoint: safePoint)
            let reopened = try PDFKitStage.authenticated(candidate, credential: nil)
            try actual.validateNative(reopened, safePoint: safePoint)
            guard native.accessPermissions == reopened.accessPermissions, native.isEncrypted == reopened.isEncrypted else {
                throw OperationError(code: .fidelityRequiresReview)
            }
            try safePoint()
            return Product(bytes: candidate, affectedPageID: manifest.pageIDs[pageIndex])
        }
    }

    private static func authorURI(_ bytes: Data, facts: [String: Any], pageIndex: Int, annotationIndex: Int,
                                  bounds: PDFQuad, uri: String, safePoint: () throws -> Void) throws -> Data {
        // validatedTarget has already run at the command call site. Preserve the
        // existing SDK route's exact URL representation check; never normalize.
        guard let url = URL(string: uri), url.absoluteString == uri else { throw unsupported() }
        return try checkpoint(safePoint) { check in
            try LDUPdfNativeStage.authorURI(bytes, expectedFacts: facts, page: pageIndex, annotationIndex: annotationIndex,
                uri: uri, bounds: coordinates(bounds), safePoint: check)
        }
    }

    private static func authorXYZ(_ bytes: Data, facts: [String: Any], pageIndex: Int, annotationIndex: Int,
                                  bounds: PDFQuad, anchor: ReaderAnchor, document: PDFDocument, manifest: PageManifest,
                                  safePoint: () throws -> Void) throws -> Data {
        let target = try page(anchor.pageID, manifest: manifest)
        guard anchor.kind == .xyz, let point = anchor.point, let actualPage = document.page(at: target) else { throw unsupported() }
        let box = actualPage.bounds(for: .mediaBox)
        guard point.x.isFinite, point.y.isFinite, point.x >= box.minX, point.x <= box.maxX,
              point.y >= box.minY, point.y <= box.maxY else { throw unsupported() }
        return try checkpoint(safePoint) { check in
            try LDUPdfNativeStage.authorXYZ(bytes, expectedFacts: facts, page: pageIndex, annotationIndex: annotationIndex,
                targetPage: target, bounds: coordinates(bounds), point: [NSNumber(value: point.x), NSNumber(value: point.y)], safePoint: check)
        }
    }

    private static func coordinates(_ bounds: PDFQuad) -> [NSNumber] {
        let r = T035AnnotationInventory.rect(bounds)
        return [r.minX,r.minY,r.maxX,r.maxY].map { NSNumber(value: Double($0)) }
    }
    private static func checkpoint<T>(_ safePoint: () throws -> Void, _ body: (() -> Bool) throws -> T) throws -> T {
        var failure: (any Error)?
        do {
            let result = try withoutActuallyEscaping(safePoint) { check in
                try body { do { try check(); return true } catch { failure = error; return false } }
            }
            if let failure { throw failure }; return result
        } catch {
            if let failure { throw failure }
            if let typed = error as? OperationError { throw typed }
            let code: OperationErrorCode
            switch (error as NSError).code {
            case 1: code = .invalidPDF
            case 2: code = .resourceLimit
            case 3: code = .cancelled
            case 5: code = .unsupportedContent
            case 8: code = .permissionDenied
            case 9: code = .fidelityRequiresReview
            case 10: code = .revisionConflict
            default: code = .verificationFailed
            }
            throw OperationError(code: code)
        }
    }
    private static func bind(_ bytes: Data, operation: OperationRequest, source: WorkerSourceDescriptor,
                             manifest: PageManifest, inspection: FoundationStageInspection) throws {
        try operation.validate(); _ = try manifest.validated(); try source.revision.validate(); try source.identity.validate()
        guard !bytes.isEmpty, bytes.count <= WorkerTransportCodec.maximumInputBytes else { throw OperationError(code: .resourceLimit) }
        guard (operation.additionalSources ?? []).isEmpty, operation.consentReceipt == nil else { throw unsupported() }
        guard source.operationID == operation.operationID, source.sessionID == operation.sessionID,
              source.revision.revisionID == operation.expectedRevisionID, inspection.source == source,
              inspection.pageCount == manifest.pageIDs.count else { throw OperationError(code: .revisionConflict) }
        guard Int64(bytes.count) == source.byteCount, source.revision.contentHash == source.identity.contentHash,
              T035AnnotationInventory.hash(bytes) == source.revision.contentHash else { throw OperationError(code: .sourceChanged) }
        try inspection.permissions.authorize(.edit)
        guard !inspection.permissions.encrypted else { throw unsupported() }
        if let output = operation.outputIntent {
            guard output.intent == .newCopy, output.input == source.revision else { throw OperationError(code: .permissionDenied) }
        }
    }
    private static func apply(_ target: LinkTargetValue, to annotation: PDFAnnotation, in document: PDFDocument,
                              manifest: PageManifest) throws {
        switch target {
        case .web(let uri):
            guard let url = URL(string: uri), url.absoluteString == uri else { throw unsupported() }
            annotation.url = url
        case .internal:
            // Internal targets must enter one of the closed typed producers.
            // Never revive PDFKit's unresolved saved page placeholder.
            throw unsupported()
        }
    }
    private static func page(_ id: PageID, manifest: PageManifest) throws -> Int {
        guard let index = manifest.pageIDs.firstIndex(of: id) else { throw OperationError(code: .revisionConflict) }; return index
    }
    private static func unsupported() -> OperationError { OperationError(code: .unsupportedContent) }
}
