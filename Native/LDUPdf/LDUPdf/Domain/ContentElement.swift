import Foundation

/// Immutable revision-local selector. A valid payload still needs a live context
/// before use; this value never owns a native handle or file authority.
nonisolated struct ContentSelector: Codable, Sendable, Equatable {
    let token: SelectionToken

    init(token: SelectionToken) throws(OperationError) {
        try token.validatePayload()
        try ContentValueAdmission.text(token.engineObjectLocator, limit: 65_536)
        try ContentValueAdmission.text(token.contentFingerprint, limit: 65_536)
        guard !token.boundingQuads.isEmpty else { throw OperationError(code: .unsupportedContent) }
        for quad in token.boundingQuads { try ContentValueAdmission.quad(quad) }
        self.token = token
    }

    func validate(in context: SelectionContext) throws(OperationError) { try token.validate(in: context) }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["token"])
        try self.init(token: c.value(SelectionToken.self, "token"))
    }
}

/// PDF affine coefficients: x' = a*x + c*y + tx, y' = b*x + d*y + ty.
/// Bounds supplied to ContentElement are in local PDF points; the transform maps
/// them to page user space before page rotation. Both geometries are validated.
nonisolated struct ContentTransformValue: Codable, Sendable, Equatable {
    let a: Double; let b: Double; let c: Double; let d: Double
    let tx: Double; let ty: Double
    static let identity = ContentTransformValue()

    private init() { a = 1; b = 0; c = 0; d = 1; tx = 0; ty = 0 }

    init(a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) throws(OperationError) {
        guard [a, b, c, d, tx, ty].allSatisfy(\.isFinite) else { throw OperationError(code: .unsupportedContent) }
        let determinant = a * d - b * c
        guard determinant.isFinite, determinant != 0 else { throw OperationError(code: .unsupportedContent) }
        let inverse = [d / determinant, -b / determinant, -c / determinant, a / determinant]
        guard inverse.allSatisfy(\.isFinite),
              (-(inverse[0] * tx + inverse[2] * ty)).isFinite,
              (-(inverse[1] * tx + inverse[3] * ty)).isFinite else {
            throw OperationError(code: .unsupportedContent)
        }
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    func validate(bounds: PDFQuad) throws(OperationError) {
        try ContentValueAdmission.quad(bounds)
        func point(_ p: PDFPoint) -> PDFPoint {
            PDFPoint(x: a * p.x + c * p.y + tx, y: b * p.x + d * p.y + ty)
        }
        try ContentValueAdmission.quad(PDFQuad(lowerLeft: point(bounds.lowerLeft), lowerRight: point(bounds.lowerRight),
            upperRight: point(bounds.upperRight), upperLeft: point(bounds.upperLeft)))
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["a", "b", "c", "d", "tx", "ty"])
        try self.init(a: c.value(Double.self, "a"), b: c.value(Double.self, "b"),
            c: c.value(Double.self, "c"), d: c.value(Double.self, "d"),
            tx: c.value(Double.self, "tx"), ty: c.value(Double.self, "ty"))
    }
}

nonisolated enum FontEmbeddingValue: String, Codable, Sendable { case embedded, subset, notEmbedded, missing }
nonisolated enum FontGlyphSupportValue: String, Codable, Sendable { case supported, missingGlyphs, unknown }
nonisolated enum FontSubstitutionValue: String, Codable, Sendable { case none, previewRequired, unsupported }

/// An opaque font resource reference, never a name to resolve as a filesystem
/// path. These are inspection requirements, not proof of shaping, glyph coverage,
/// embedding rights or backend qualification. T033 must independently establish
/// those for the actual replacement text, including RTL/CJK and subset fonts.
nonisolated struct FontSupportValue: Codable, Sendable, Equatable {
    let referenceID: UUID
    let embedding: FontEmbeddingValue
    let glyphSupport: FontGlyphSupportValue
    let substitution: FontSubstitutionValue

    init(referenceID: UUID, embedding: FontEmbeddingValue, glyphSupport: FontGlyphSupportValue,
         substitution: FontSubstitutionValue) throws(OperationError) {
        let requiresReview = embedding == .subset || embedding == .missing || glyphSupport != .supported
        guard !requiresReview || substitution != .none else { throw OperationError(code: .unsupportedContent) }
        self.referenceID = referenceID; self.embedding = embedding
        self.glyphSupport = glyphSupport; self.substitution = substitution
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["referenceID", "embedding", "glyphSupport", "substitution"])
        try self.init(referenceID: c.value(UUID.self, "referenceID"), embedding: c.value(FontEmbeddingValue.self, "embedding"),
            glyphSupport: c.value(FontGlyphSupportValue.self, "glyphSupport"), substitution: c.value(FontSubstitutionValue.self, "substitution"))
    }
}

nonisolated struct TextContentDescriptor: Codable, Sendable, Equatable {
    let text: String
    let style: TextStyleValue
    let font: FontSupportValue

    init(text: String, style: TextStyleValue, font: FontSupportValue) throws(OperationError) {
        try ContentValueAdmission.text(text, limit: 4096)
        try style.validate()
        self.text = text; self.style = style; self.font = font
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["text", "style", "font"])
        try self.init(text: c.value(String.self, "text"), style: c.value(TextStyleValue.self, "style"),
            font: c.value(FontSupportValue.self, "font"))
    }
}

nonisolated enum ImagePixelFormatValue: String, Codable, Sendable { case gray8, rgb8, rgba8, cmyk8 }

/// Distinct placement and shared resource identities. Crop is a positive unit
/// rectangle in intrinsic image coordinates (lower-left origin), BEFORE the
/// ContentElement transform. This descriptor does not allocate/decode pixels.
nonisolated struct ImageOccurrenceDescriptor: Codable, Sendable, Equatable {
    let occurrenceID: UUID
    let resourceID: UUID
    let pixelWidth: Int
    let pixelHeight: Int
    let pixelFormat: ImagePixelFormatValue
    let crop: PDFRect

    init(occurrenceID: UUID, resourceID: UUID, pixelWidth: Int, pixelHeight: Int,
         pixelFormat: ImagePixelFormatValue, crop: PDFRect) throws(OperationError) {
        guard occurrenceID != resourceID, pixelWidth > 0, pixelHeight > 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        guard pixelWidth <= 32_768, pixelHeight <= 32_768 else { throw OperationError(code: .resourceLimit) }
        let pixels = pixelWidth.multipliedReportingOverflow(by: pixelHeight)
        guard !pixels.overflow, pixels.partialValue <= 100_000_000 else { throw OperationError(code: .resourceLimit) }
        try ContentValueAdmission.rect(crop)
        guard crop.x >= 0, crop.y >= 0, crop.x + crop.width <= 1, crop.y + crop.height <= 1 else {
            throw OperationError(code: .unsupportedContent)
        }
        self.occurrenceID = occurrenceID; self.resourceID = resourceID
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.pixelFormat = pixelFormat; self.crop = crop
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["occurrenceID", "resourceID", "pixelWidth", "pixelHeight", "pixelFormat", "crop"])
        try self.init(occurrenceID: c.value(UUID.self, "occurrenceID"), resourceID: c.value(UUID.self, "resourceID"),
            pixelWidth: c.value(Int.self, "pixelWidth"), pixelHeight: c.value(Int.self, "pixelHeight"),
            pixelFormat: c.value(ImagePixelFormatValue.self, "pixelFormat"), crop: c.value(ContentRectPayload.self, "crop").value)
    }
}

/// Declared metadata only. The UUID refers to an explicitly selected resource
/// resolved elsewhere; neither filename nor declared size grants file access or
/// proves actual bytes. No attachment is opened or executed by this value.
nonisolated struct AttachmentDescriptor: Codable, Sendable, Equatable {
    static let maximumDeclaredBytes: Int64 = 16 * 1024 * 1024
    let resourceID: UUID
    let fileName: String
    let declaredBytes: Int64

    init(resourceID: UUID, fileName: String, declaredBytes: Int64) throws(OperationError) {
        try ContentValueAdmission.text(fileName, limit: 255)
        guard !fileName.hasPrefix("."), !fileName.hasSuffix("."), !fileName.hasSuffix(" "),
              !fileName.contains(where: { "/\\:%".contains($0) }),
              !fileName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              declaredBytes > 0 else { throw OperationError(code: .unsupportedContent) }
        guard declaredBytes <= Self.maximumDeclaredBytes else { throw OperationError(code: .resourceLimit) }
        self.resourceID = resourceID; self.fileName = fileName; self.declaredBytes = declaredBytes
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["resourceID", "fileName", "declaredBytes"])
        try self.init(resourceID: c.value(UUID.self, "resourceID"), fileName: c.value(String.self, "fileName"),
            declaredBytes: c.value(Int64.self, "declaredBytes"))
    }
}

nonisolated struct LinkContentDescriptor: Codable, Sendable, Equatable {
    let target: LinkTargetValue

    init(target: LinkTargetValue) throws(OperationError) {
        try target.validate()
        if case .web(let url) = target {
            // Reuse the existing absolute http(s) contract, with no credential,
            // backslash or encoded-control ambiguity at this new admission API.
            guard let parts = URLComponents(string: url), parts.user == nil, parts.password == nil,
                  let decoded = url.removingPercentEncoding, !decoded.contains("\\"),
                  !decoded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        self.target = target
    }

    func validate(in context: SelectionContext) throws(OperationError) {
        if case .internal(let anchor) = target {
            _ = try OrderedPageRange(pageIDs: [anchor.pageID]).validated(in: ContentValueAdmission.manifest(context))
        }
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["target"])
        try self.init(target: c.value(LinkTargetValue.self, "target"))
    }
}

/// All associated descriptors validate at construction. The single tag prevents
/// text/image/link/attachment fields from being combined into an ambiguous value.
nonisolated enum ContentPayload: Codable, Sendable, Equatable {
    case text(descriptor: TextContentDescriptor)
    case image(descriptor: ImageOccurrenceDescriptor)
    case link(descriptor: LinkContentDescriptor)
    case attachment(descriptor: AttachmentDescriptor)

    var kind: EditingElementKind {
        switch self {
        case .text: .text
        case .image: .image
        case .link: .link
        case .attachment: .attachment
        }
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["text", "image", "link", "attachment"])
        guard c.allKeys.count == 1, let key = c.allKeys.first else { throw OperationError(code: .unsupportedContent) }
        let p = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["descriptor"])
        switch key.stringValue {
        case "text": self = .text(descriptor: try p.value(TextContentDescriptor.self, "descriptor"))
        case "image": self = .image(descriptor: try p.value(ImageOccurrenceDescriptor.self, "descriptor"))
        case "link": self = .link(descriptor: try p.value(LinkContentDescriptor.self, "descriptor"))
        default: self = .attachment(descriptor: try p.value(AttachmentDescriptor.self, "descriptor"))
        }
    }
}

/// Editing requirements, not an authority receipt. Extraction must separately
/// authorize .extract against a fresh PermissionSnapshot in its owning service.
nonisolated struct ContentEditability: Codable, Sendable, Equatable {
    let editable: Bool
    let reason: String?
    let requiredPermissions: [PermissionAction]

    init(editable: Bool, reason: String? = nil, requiredPermissions: [PermissionAction]) throws(OperationError) {
        guard requiredPermissions.count <= PermissionAction.allCases.count else { throw OperationError(code: .resourceLimit) }
        guard requiredPermissions.contains(.edit), Set(requiredPermissions.map(\.rawValue)).count == requiredPermissions.count,
              editable ? reason == nil : reason != nil else { throw OperationError(code: .unsupportedContent) }
        if let reason { try ContentValueAdmission.text(reason, limit: 4096) }
        self.editable = editable; self.reason = reason; self.requiredPermissions = requiredPermissions
    }

    func authorizeEditing(using permissions: PermissionSnapshot) throws(OperationError) {
        for action in requiredPermissions { try permissions.authorize(action) }
        guard editable else { throw OperationError(code: .unsupportedContent) }
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["editable", "reason", "requiredPermissions"])
        try self.init(editable: c.value(Bool.self, "editable"), reason: c.optional(String.self, "reason"),
            requiredPermissions: c.value([PermissionAction].self, "requiredPermissions"))
    }
}

nonisolated struct ContentElement: Codable, Sendable, Equatable {
    let selector: ContentSelector
    let kind: EditingElementKind
    let bounds: PDFQuad
    let transform: ContentTransformValue
    let payload: ContentPayload
    let editability: ContentEditability
    var token: SelectionToken { selector.token }

    init(selector: ContentSelector, kind: EditingElementKind, bounds: PDFQuad, transform: ContentTransformValue,
         payload: ContentPayload, editability: ContentEditability) throws(OperationError) {
        guard kind == payload.kind else { throw OperationError(code: .unsupportedContent) }
        try transform.validate(bounds: bounds)
        self.selector = selector; self.kind = kind; self.bounds = bounds; self.transform = transform
        self.payload = payload; self.editability = editability
    }

    func validate(in context: SelectionContext) throws(OperationError) {
        try selector.validate(in: context)
        if case .link(let descriptor) = payload { try descriptor.validate(in: context) }
    }

    /// Admission only. A successful return cannot certify a provider, perform an
    /// edit or advance a revision. Preview-required fonts remain blocked here.
    func authorizeEditing(in context: SelectionContext, permissions: PermissionSnapshot) throws(OperationError) {
        try validate(in: context)
        try editability.authorizeEditing(using: permissions)
        if case .text(let descriptor) = payload {
            switch descriptor.font.substitution {
            case .none: break
            case .previewRequired: throw OperationError(code: .fidelityRequiresReview)
            case .unsupported: throw OperationError(code: .unsupportedContent)
            }
        }
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["selector", "kind", "bounds", "transform", "payload", "editability"])
        try self.init(selector: c.value(ContentSelector.self, "selector"), kind: c.value(EditingElementKind.self, "kind"),
            bounds: c.value(PDFQuad.self, "bounds"), transform: c.value(ContentTransformValue.self, "transform"),
            payload: c.value(ContentPayload.self, "payload"), editability: c.value(ContentEditability.self, "editability"))
    }
}

/// Stable app metadata, not a heuristic or cryptographic authenticity claim.
/// A worker must obtain a tag from the selected object's actual metadata before
/// using it for removal; parsing text/graphics must never invent this identity.
nonisolated struct PresentationTagValue: Codable, Sendable, Equatable {
    let elementID: UUID
    let kind: PresentationKindValue
    var rawValue: String { "org.ldupdf.presentation/v1/\(kind.rawValue)/\(elementID.uuidString.lowercased())" }

    init(elementID: UUID, kind: PresentationKindValue) { self.elementID = elementID; self.kind = kind }

    init(rawValue: String) throws(OperationError) {
        try ContentValueAdmission.text(rawValue, limit: 128)
        let parts = rawValue.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "org.ldupdf.presentation", parts[1] == "v1",
              let kind = PresentationKindValue(rawValue: String(parts[2])),
              let id = UUID(uuidString: String(parts[3])) else { throw OperationError(code: .unsupportedContent) }
        self.init(elementID: id, kind: kind)
        guard self.rawValue == rawValue else { throw OperationError(code: .unsupportedContent) }
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["rawValue"])
        try self.init(rawValue: c.value(String.self, "rawValue"))
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: FoundationValueKey.self)
        try c.encode(rawValue, forKey: FoundationValueKey("rawValue"))
    }
}

/// Assembly carrier only: standalone enum construction is not admission or
/// authority. PresentationElement checks it against the exact spec and binding.
nonisolated enum PresentationOrigin: Codable, Sendable, Equatable {
    case appCreated(tag: PresentationTagValue)
    /// One explicit selector per page, in exactly spec.pageIDs order. A selector
    /// may describe a grouped occurrence via its boundingQuads. No inferred tags.
    case imported(selectors: [ContentSelector])

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["appCreated", "imported"])
        guard c.allKeys.count == 1, let key = c.allKeys.first else { throw OperationError(code: .unsupportedContent) }
        let p = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        if key.stringValue == "appCreated" {
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["tag"])
            self = .appCreated(tag: try p.value(PresentationTagValue.self, "tag"))
        } else {
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["selectors"])
            let selectors = try p.value([ContentSelector].self, "selectors")
            guard !selectors.isEmpty else { throw OperationError(code: .unsupportedContent) }
            guard selectors.count <= 1000 else { throw OperationError(code: .resourceLimit) }
            self = .imported(selectors: selectors)
        }
    }
}

nonisolated struct PresentationElement: Codable, Sendable, Equatable {
    let spec: PresentationSpecValue
    let binding: OperationSourceBinding
    let origin: PresentationOrigin

    init(spec: PresentationSpecValue, binding: OperationSourceBinding, origin: PresentationOrigin) throws(OperationError) {
        try spec.validate()
        try OrderedPageRange(pageIDs: spec.pageIDs).validatePayload()
        if spec.kind == .bates, let start = spec.batesStart {
            guard !start.addingReportingOverflow(spec.pageIDs.count - 1).overflow else {
                throw OperationError(code: .resourceLimit)
            }
        }
        switch origin {
        case .appCreated(let tag):
            guard tag.elementID == spec.elementID, tag.kind == spec.kind else { throw OperationError(code: .unsupportedContent) }
        case .imported(let selectors):
            guard selectors.map({ $0.token.pageID }) == spec.pageIDs,
                  selectors.allSatisfy({ $0.token.sessionID == binding.sessionID && $0.token.revisionID == binding.revisionID }) else {
                throw OperationError(code: .revisionConflict)
            }
        }
        self.spec = spec; self.binding = binding; self.origin = origin
    }

    func validate(in context: SelectionContext) throws(OperationError) {
        guard binding.sessionID == context.sessionID, binding.revisionID == context.revisionID else {
            throw OperationError(code: .revisionConflict)
        }
        _ = try OrderedPageRange(pageIDs: spec.pageIDs).validated(in: ContentValueAdmission.manifest(context))
        if case .imported(let selectors) = origin {
            for selector in selectors { try selector.validate(in: context) }
        }
    }

    /// Validates the entire range first, even when querying one page.
    func applies(to pageID: PageID, in context: SelectionContext) throws(OperationError) -> Bool {
        try validate(in: context)
        return spec.pageIDs.contains(pageID)
    }

    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["spec", "binding", "origin"])
        try self.init(spec: c.value(PresentationSpecValue.self, "spec"), binding: c.value(OperationSourceBinding.self, "binding"),
            origin: c.value(PresentationOrigin.self, "origin"))
    }
}

/// Small local admission checks for the new values. Existing shared wire types
/// and validators remain unchanged, including PDFRect's legacy Codable behavior.
private nonisolated enum ContentValueAdmission {
    static func container(_ decoder: any Decoder, keys: Set<String>) throws -> KeyedDecodingContainer<FoundationValueKey> {
        let c = try FoundationValueAdmission.container(decoder, keys: keys)
        try WorkerTransportCodec.refuseNulls(c)
        return c
    }

    static func text(_ value: String, limit: Int) throws(OperationError) {
        guard value.utf8.prefix(limit + 1).count <= limit else { throw OperationError(code: .resourceLimit) }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw OperationError(code: .unsupportedContent) }
    }

    static func rect(_ rect: PDFRect) throws(OperationError) {
        _ = try PageGeometry(mediaBox: rect, cropBox: rect, rotationDegrees: 0).validated()
        guard rect.x + rect.width > rect.x, rect.y + rect.height > rect.y else { throw OperationError(code: .unsupportedContent) }
    }

    static func quad(_ quad: PDFQuad) throws(OperationError) {
        let points = [quad.lowerLeft, quad.lowerRight, quad.upperRight, quad.upperLeft]
        guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { throw OperationError(code: .unsupportedContent) }
        // Strict convexity rejects collapsed, self-crossing and concave bounds.
        // Overflow/underflow that destroys representable area also refuses.
        var sign: Bool?
        for i in 0..<4 {
            let p = points[i], q = points[(i + 1) % 4], r = points[(i + 2) % 4]
            let cross = (q.x - p.x) * (r.y - q.y) - (q.y - p.y) * (r.x - q.x)
            guard cross.isFinite, cross != 0, sign == nil || sign == (cross > 0) else {
                throw OperationError(code: .unsupportedContent)
            }
            sign = cross > 0
        }
        let xs = points.map(\.x), ys = points.map(\.y)
        let width = xs.max()! - xs.min()!, height = ys.max()! - ys.min()!
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { throw OperationError(code: .unsupportedContent) }
    }

    static func manifest(_ context: SelectionContext) throws(OperationError) -> PageManifest {
        guard context.pages.count <= 100_000 else { throw OperationError(code: .resourceLimit) }
        guard Set(context.pages.map(\.pageID)).count == context.pages.count else { throw OperationError(code: .revisionConflict) }
        for page in context.pages { try text(page.contentFingerprint, limit: 65_536) }
        return try PageManifest(pageIDs: context.pages.map(\.pageID)).validated()
    }
}

private nonisolated struct ContentRectPayload: Decodable {
    let value: PDFRect
    init(from decoder: any Decoder) throws {
        let c = try ContentValueAdmission.container(decoder, keys: ["x", "y", "width", "height"])
        value = PDFRect(x: try c.value(Double.self, "x"), y: try c.value(Double.self, "y"),
            width: try c.value(Double.self, "width"), height: try c.value(Double.self, "height"))
        try ContentValueAdmission.rect(value)
    }
}
