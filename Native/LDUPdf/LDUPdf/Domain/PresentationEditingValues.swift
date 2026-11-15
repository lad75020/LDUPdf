import Foundation

/// Bounded supplemental values on the existing FoundationStageRequest. The
/// command remains EditingCommand. `previous` is required for edit/remove and
/// names the exact prior range, tag or explicit occurrence selections. A tag
/// never grants authority. mediaBox is an explicit size change accompanying
/// setPageCrop; nil preserves the current MediaBox (no hidden resize).
nonisolated struct PresentationEditingOptions: Codable, Sendable, Equatable {
    let previous: PresentationElement?
    let mediaBox: PDFRect?

    init(previous: PresentationElement? = nil, mediaBox: PDFRect? = nil) throws(OperationError) {
        if let mediaBox { try Self.rectangle(mediaBox) }
        self.previous = previous; self.mediaBox = mediaBox
    }

    func validate(command: EditingCommand, manifest: PageManifest) throws(OperationError) {
        try command.validate()
        _ = try manifest.validated()
        guard !manifest.pageIDs.isEmpty, manifest.pageIDs.count <= 1_000 else { throw OperationError(code: .resourceLimit) }
        switch command {
        case .setPresentation(let spec):
            guard mediaBox == nil else { throw OperationError(code: .unsupportedContent) }
            try Self.range(spec.pageIDs, manifest)
            // T032's constructor enforces this same overflow boundary; do
            // not perform unchecked range arithmetic before service binding.
            if spec.kind == .bates,let start=spec.batesStart,
               start.addingReportingOverflow(spec.pageIDs.count-1).overflow { throw OperationError(code:.resourceLimit) }
            if let previous {
                guard previous.spec.elementID == spec.elementID, previous.spec.kind == spec.kind,
                      previous.spec.pageIDs == spec.pageIDs else { throw OperationError(code: .revisionConflict) }
            }
        case .removePresentation(let id):
            guard mediaBox == nil, let previous, previous.spec.elementID == id else { throw OperationError(code: .revisionConflict) }
            try Self.range(previous.spec.pageIDs, manifest)
        case .setMetadata(let fields):
            guard previous == nil, mediaBox == nil else { throw OperationError(code: .unsupportedContent) }
            try fields.validate()
        case .setPageCrop(let pages, let crop):
            guard previous == nil else { throw OperationError(code: .unsupportedContent) }
            try Self.range(pages, manifest); try Self.rectangle(crop)
            if let mediaBox {
                guard Self.contains(mediaBox, crop) else { throw OperationError(code: .unsupportedContent) }
            }
        default: throw OperationError(code: .unsupportedContent)
        }
    }
    static func range(_ pages: [PageID], _ manifest: PageManifest) throws(OperationError) {
        _ = try OrderedPageRange(pageIDs: pages).validated(in: manifest)
        guard pages.count <= 64 else { throw OperationError(code: .resourceLimit) }
        guard Set(pages).count == pages.count else { throw OperationError(code: .revisionConflict) }
    }
    static func rectangle(_ rect: PDFRect) throws(OperationError) {
        _ = try PageGeometry(mediaBox: rect, cropBox: rect, rotationDegrees: 0).validated()
        // Pin to exact float-representable points for the public PDFium setters.
        // Roundoff is a review/refusal, never a changed requested rectangle.
        for value in [rect.x, rect.y, rect.width, rect.height, rect.x + rect.width, rect.y + rect.height] {
            guard abs(value) <= 1_000_000, Double(Float(value)) == value else { throw OperationError(code: .unsupportedContent) }
        }
        guard rect.x + rect.width > rect.x, rect.y + rect.height > rect.y else { throw OperationError(code: .unsupportedContent) }
    }
    static func contains(_ outer: PDFRect, _ inner: PDFRect) -> Bool {
        inner.x >= outer.x && inner.y >= outer.y && inner.x + inner.width <= outer.x + outer.width && inner.y + inner.height <= outer.y + outer.height
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["previous", "mediaBox"])
        try WorkerTransportCodec.refuseNulls(c)
        let box = try c.optional(PresentationRectAdmission.self, "mediaBox")
        try self.init(previous: c.optional(PresentationElement.self, "previous"), mediaBox: box?.value)
    }
}
private nonisolated struct PresentationRectAdmission: Decodable {
    let value: PDFRect
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["x", "y", "width", "height"])
        try WorkerTransportCodec.refuseNulls(c)
        value = PDFRect(x: try c.value(Double.self, "x"), y: try c.value(Double.self, "y"),
                        width: try c.value(Double.self, "width"), height: try c.value(Double.self, "height"))
        try PresentationEditingOptions.rectangle(value)
    }
}

extension FoundationStageRequest {
    /// Called by the existing validate() dispatch after transport/schema checks.
    /// This does not admit a second request protocol or file authority.
    nonisolated func validatePresentation() throws {
        guard phase == .presentationEdit, let presentation,
              readerBookmarks == nil, readerRender == nil, consent == nil,
              transport.sources.count == 1,
              (transport.operation.additionalSources ?? []).isEmpty,
              transport.operation.consentReceipt == nil,
              case .content(let command) = transport.operation.command else { throw OperationError(code: .unsupportedContent) }
        #if DEBUG
        guard redaction == nil else { throw OperationError(code: .unsupportedContent) }
        #endif
        try presentation.validate(command: command, manifest: manifest)
        if let output = transport.operation.outputIntent {
            guard output.intent == .newCopy, output.input == transport.sources[0].revision else { throw OperationError(code: .permissionDenied) }
        }
    }
}

/// Actual top-level primitive hit observed by the existing presentation reader.
/// This carries no inferred semantic kind (watermark/header/etc.) or edit intent.
nonisolated struct ImportedPresentationSelector: Codable, Sendable, Equatable {
    nonisolated enum Primitive: String, Codable, Sendable { case text, path }
    let selector: ContentSelector
    let primitive: Primitive

    init(selector: ContentSelector, primitive: Primitive) throws(OperationError) {
        let token = selector.token, prefix = "pdfium:page-object:"
        guard token.engineObjectLocator.hasPrefix(prefix),
              let index = Int(token.engineObjectLocator.dropFirst(prefix.count)), (0..<10_000).contains(index),
              token.engineObjectLocator == prefix + String(index), token.boundingQuads.count == 1 else {
            throw OperationError(code: .unsupportedContent)
        }
        try FoundationValueAdmission.hash(token.contentFingerprint)
        let q = token.boundingQuads[0]
        guard q.lowerLeft.x == q.upperLeft.x, q.lowerRight.x == q.upperRight.x,
              q.lowerLeft.y == q.lowerRight.y, q.upperLeft.y == q.upperRight.y,
              q.lowerRight.x > q.lowerLeft.x, q.upperLeft.y > q.lowerLeft.y,
              [q.lowerLeft.x, q.lowerLeft.y, q.upperRight.x, q.upperRight.y].allSatisfy({
                  $0.isFinite && abs($0) <= 1_000_000 && Double(Float($0)) == $0
              }) else {
            throw OperationError(code: .unsupportedContent)
        }
        self.selector = selector; self.primitive = primitive
    }
    func validate(for request: FoundationStageRequest) throws {
        guard request.phase == .presentationInspect,
              case .content(.hitTest(let page, let point)) = request.transport.operation.command,
              selector.token.pageID == page else { throw OperationError(code: .verificationFailed) }
        try selector.validate(in: request.editingContext)
        let q = selector.token.boundingQuads[0]
        guard point.x >= q.lowerLeft.x, point.x <= q.lowerRight.x,
              point.y >= q.lowerLeft.y, point.y <= q.upperLeft.y else { throw OperationError(code: .verificationFailed) }
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["selector", "primitive"])
        try WorkerTransportCodec.refuseNulls(c)
        try self.init(selector: c.value(ContentSelector.self, "selector"), primitive: c.value(Primitive.self, "primitive"))
    }
}
