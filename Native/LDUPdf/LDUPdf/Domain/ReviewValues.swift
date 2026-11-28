import Foundation

// Value admission only. These types confer no native/file/asset/certificate authority.
nonisolated enum ReviewMarkupKind: String, Codable, Sendable { case highlight, underline, squiggle, strikeout }
nonisolated enum ReviewCommentKind: String, Codable, Sendable { case note, freeText, textBox, callout }
nonisolated enum ReviewShapeKind: String, Codable, Sendable { case line, arrow, rectangle, ellipse, polygon, polyline }
nonisolated enum ReviewAssetKind: String, Codable, Sendable { case sticker, stamp }
nonisolated enum ReviewVisibility: String, Codable, Sendable { case visible, hidden }
nonisolated enum ReviewCommentSort: String, Codable, Sendable { case pageThenPositionThenID }
nonisolated enum ReviewExportFormat: String, Codable, Sendable { case list, pdfNotes }
nonisolated enum ReviewMeasurementKind: String, Codable, Sendable { case length, area, perimeter }
nonisolated enum ReviewUnit: String, Codable, Sendable, CaseIterable {
    case points = "pt", millimeters = "mm", centimeters = "cm", inches = "in", feet = "ft", meters = "m"
}
nonisolated enum ReviewAnnotationSubtype: String, Codable, Sendable {
    case highlight, underline, squiggle, strikeout, note, freeText, textBox, callout, ink
    case line, arrow, rectangle, ellipse, polygon, polyline, measurement, sticker, stamp, visualSignature, attachment
}

nonisolated struct ReviewCalibration: Codable, Sendable, Equatable {
    let unit: ReviewUnit
    let pointsPerUnit: Double
    init(unit: ReviewUnit, pointsPerUnit: Double) throws(OperationError) {
        self.unit = unit; self.pointsPerUnit = pointsPerUnit; try validate()
    }
    func validate() throws(OperationError) {
        // Normal reciprocal and square exclude scales that already under/overflow
        // before geometry is measured. Result arithmetic is checked separately.
        guard pointsPerUnit > 0, pointsPerUnit.isNormal, (1 / pointsPerUnit).isNormal,
              (pointsPerUnit * pointsPerUnit).isNormal else { throw OperationError(code: .unsupportedContent) }
    }
}

/// Literal PDF user-space geometry, not engineering certification or a PDF writer.
nonisolated struct ReviewMeasurement: Codable, Sendable, Equatable {
    let kind: ReviewMeasurementKind
    let calibration: ReviewCalibration
    let points: [PDFPoint]
    init(kind: ReviewMeasurementKind, calibration: ReviewCalibration, points: [PDFPoint]) throws(OperationError) {
        self.kind = kind; self.calibration = calibration; self.points = points; try validate()
    }
    var unitLabel: String { calibration.unit.rawValue + (kind == .area ? "²" : "") }
    var value: Double { get throws { try computedValue() } }
    func validate() throws(OperationError) { _ = try computedValue() }
    private func computedValue() throws(OperationError) -> Double {
        try calibration.validate()
        try ReviewAdmission.points(points, maximum: 256)
        if kind == .length {
            guard points.count == 2 else { throw OperationError(code: .unsupportedContent) }
        } else { try ReviewAdmission.polygon(points) }
        let scale = calibration.pointsPerUnit
        var result: Double = 0
        if kind == .area {
            let origin = points[0]
            for i in points.indices {
                let a = points[i], b = points[(i + 1) % points.count]
                let cross = ((a.x - origin.x) / scale) * ((b.y - origin.y) / scale)
                    - ((b.x - origin.x) / scale) * ((a.y - origin.y) / scale)
                guard cross.isFinite else { throw OperationError(code: .unsupportedContent) }
                result += cross
            }
            result = abs(result) / 2
        } else {
            let count = kind == .length ? 1 : points.count
            for i in 0..<count {
                let a = points[i], b = points[(i + 1) % points.count]
                let dx = (b.x - a.x) / scale, dy = (b.y - a.y) / scale
                let squared = dx * dx + dy * dy
                guard squared.isNormal, squared > 0 else { throw OperationError(code: .unsupportedContent) }
                result += squared.squareRoot()
            }
        }
        guard result.isNormal, result > 0 else { throw OperationError(code: .unsupportedContent) }
        return result
    }
}

nonisolated struct ReviewStyle: Codable, Sendable, Equatable {
    let color: PDFColorValue
    let opacity: Double
    let width: Double
    init(color: PDFColorValue, opacity: Double = 1, width: Double = 1) throws(OperationError) {
        self.color = color; self.opacity = opacity; self.width = width; try validate()
    }
    func validate() throws(OperationError) {
        try color.validate()
        guard opacity.isFinite, opacity > 0, opacity <= 1, width.isFinite, width > 0, width <= 1296 else {
            throw OperationError(code: .unsupportedContent)
        }
    }
}
nonisolated struct ReviewGeometry: Codable, Sendable, Equatable {
    let bounds: PDFRect
    let quads: [PDFQuad]
    let strokes: [[PDFPoint]]
    let points: [PDFPoint]
    init(bounds: PDFRect, quads: [PDFQuad] = [], strokes: [[PDFPoint]] = [], points: [PDFPoint] = []) throws(OperationError) {
        self.bounds = bounds; self.quads = quads; self.strokes = strokes; self.points = points; try validate()
    }
    func validate() throws(OperationError) {
        try ReviewAdmission.rect(bounds)
        guard quads.count <= 128 else { throw OperationError(code: .resourceLimit) }
        for quad in quads { try ReviewAdmission.quad(quad) }
        if !strokes.isEmpty { try ReviewAdmission.strokes(strokes) }
        try ReviewAdmission.points(points, maximum: 256)
        // A callout tip may lie outside its text rectangle. Its control points
        // are checked against the actual page by contextual command admission.
        for p in strokes.flatMap({ $0 }) + quads.flatMap(ReviewAdmission.corners) {
            guard ReviewAdmission.contains(bounds, p) else { throw OperationError(code: .unsupportedContent) }
        }
    }
    var pointCount: Int { points.count + strokes.reduce(0) { $0 + $1.count } + quads.count * 4 }
}
/// Source-bound opaque correlation/hash, never appearance bytes, URLs or SDK objects.
nonisolated struct ReviewAppearanceReference: Codable, Sendable, Equatable {
    let resourceID: UUID
    let contentHash: String
    func validate() throws(OperationError) { try FoundationValueAdmission.hash(contentHash) }
}

nonisolated struct ReviewAnnotation: Codable, Sendable, Equatable {
    let annotationID: UUID
    let sessionID: SessionID
    let revisionID: RevisionID
    let pageID: PageID
    let subtype: ReviewAnnotationSubtype
    let geometry: ReviewGeometry
    let style: ReviewStyle
    let contents: String?
    let author: String?
    let createdAt: Date?
    let modifiedAt: Date?
    let appearance: ReviewAppearanceReference?
    let attachmentID: UUID?
    let replyParentID: UUID?
    let visibility: ReviewVisibility
    let measurement: ReviewMeasurement?

    init(annotationID: UUID, sessionID: SessionID, revisionID: RevisionID, pageID: PageID,
         subtype: ReviewAnnotationSubtype, geometry: ReviewGeometry, style: ReviewStyle, contents: String?, author: String?,
         createdAt: Date?, modifiedAt: Date?, appearance: ReviewAppearanceReference?, attachmentID: UUID?,
         replyParentID: UUID?, visibility: ReviewVisibility, measurement: ReviewMeasurement?) throws(OperationError) {
        self.annotationID = annotationID; self.sessionID = sessionID; self.revisionID = revisionID; self.pageID = pageID
        self.subtype = subtype; self.geometry = geometry; self.style = style; self.contents = contents; self.author = author
        self.createdAt = createdAt; self.modifiedAt = modifiedAt; self.appearance = appearance; self.attachmentID = attachmentID
        self.replyParentID = replyParentID; self.visibility = visibility; self.measurement = measurement; try validate()
    }
    func validate() throws(OperationError) {
        try geometry.validate(); try style.validate(); try appearance?.validate()
        if let contents { try ReviewAdmission.text(contents, limit: 4096, required: false) }
        if let author { try ReviewAdmission.text(author, limit: 256) }
        try ReviewAdmission.dates(createdAt, modifiedAt)
        guard replyParentID != annotationID, (subtype == .attachment) == (attachmentID != nil),
              (subtype == .measurement) == (measurement != nil) else { throw OperationError(code: .unsupportedContent) }
        try measurement?.validate()
        switch subtype {
        case .highlight, .underline, .squiggle, .strikeout:
            guard !geometry.quads.isEmpty, geometry.strokes.isEmpty, geometry.points.isEmpty else { throw OperationError(code: .unsupportedContent) }
        case .ink:
            guard !geometry.strokes.isEmpty, geometry.quads.isEmpty, geometry.points.isEmpty else { throw OperationError(code: .unsupportedContent) }
        case .callout:
            guard geometry.quads.isEmpty, geometry.strokes.isEmpty else { throw OperationError(code: .unsupportedContent) }
            try ReviewAdmission.callout(geometry.points)
        case .line, .arrow, .rectangle, .ellipse, .polygon, .polyline:
            guard geometry.quads.isEmpty, geometry.strokes.isEmpty,
                  geometry.points.allSatisfy({ ReviewAdmission.contains(geometry.bounds, $0) }) else { throw OperationError(code: .unsupportedContent) }
            guard let kind = ReviewShapeKind(rawValue: subtype.rawValue) else { throw OperationError(code: .unsupportedContent) }
            try ReviewAdmission.shape(kind, geometry.points)
        case .visualSignature:
            guard geometry.quads.isEmpty, geometry.points.isEmpty else { throw OperationError(code: .unsupportedContent) }
        default:
            guard geometry.quads.isEmpty, geometry.strokes.isEmpty, geometry.points.isEmpty else { throw OperationError(code: .unsupportedContent) }
        }
        if let measurement {
            guard measurement.points.allSatisfy({ ReviewAdmission.contains(geometry.bounds, $0) }) else { throw OperationError(code: .unsupportedContent) }
        }
    }
}

/// Explicit inventory-only unsupported import. Future writers must retain the
/// original object; this descriptor cannot reconstruct its unknown dictionary.
nonisolated struct ReviewImportedAnnotation: Codable, Sendable, Equatable {
    let annotationID: UUID
    let sessionID: SessionID
    let revisionID: RevisionID
    let pageID: PageID
    let subtypeName: String
    let bounds: PDFRect
    let appearance: ReviewAppearanceReference?
    func validate() throws(OperationError) {
        try ReviewAdmission.text(subtypeName, limit: 128); try ReviewAdmission.rect(bounds); try appearance?.validate()
        guard ReviewAnnotationSubtype(rawValue: subtypeName) == nil else { throw OperationError(code: .unsupportedContent) }
    }
}

nonisolated struct ReviewComment: Codable, Sendable, Equatable {
    let commentID: UUID
    let annotationID: UUID
    let sessionID: SessionID
    let revisionID: RevisionID
    let pageID: PageID
    let parentCommentID: UUID?
    let text: String
    let author: String?
    let createdAt: Date?
    let modifiedAt: Date?
    init(commentID: UUID, annotationID: UUID, sessionID: SessionID, revisionID: RevisionID, pageID: PageID,
         parentCommentID: UUID?, text: String, author: String?, createdAt: Date?, modifiedAt: Date?) throws(OperationError) {
        self.commentID = commentID; self.annotationID = annotationID; self.sessionID = sessionID; self.revisionID = revisionID
        self.pageID = pageID; self.parentCommentID = parentCommentID; self.text = text; self.author = author
        self.createdAt = createdAt; self.modifiedAt = modifiedAt; try validate()
    }
    func validate() throws(OperationError) {
        try ReviewAdmission.text(text, limit: 4096)
        if let author { try ReviewAdmission.text(author, limit: 256) }
        try ReviewAdmission.dates(createdAt, modifiedAt)
        guard parentCommentID != commentID else { throw OperationError(code: .unsupportedContent) }
    }
}
nonisolated struct ReviewFilter: Codable, Sendable, Equatable {
    let query: String?
    let author: String?
    let includeHidden: Bool
    func validate() throws(OperationError) {
        if let query { try ReviewAdmission.text(query, limit: 4096, required: false) }
        if let author { try ReviewAdmission.text(author, limit: 256) }
    }
}

nonisolated struct ReviewInventory: Codable, Sendable, Equatable {
    let sessionID: SessionID
    let revisionID: RevisionID
    let pageIDs: [PageID]
    let annotations: [ReviewAnnotation]
    let imported: [ReviewImportedAnnotation]
    let comments: [ReviewComment]
    init(sessionID: SessionID, revisionID: RevisionID, pageIDs: [PageID], annotations: [ReviewAnnotation],
         imported: [ReviewImportedAnnotation], comments: [ReviewComment]) throws(OperationError) {
        self.sessionID = sessionID; self.revisionID = revisionID; self.pageIDs = pageIDs
        self.annotations = annotations; self.imported = imported; self.comments = comments; try validate()
    }
    func validate() throws(OperationError) {
        guard !pageIDs.isEmpty, pageIDs.count <= 1000, annotations.count <= 4096,
              imported.count <= 4096 - annotations.count, comments.count <= 4096 else { throw OperationError(code: .resourceLimit) }
        let pages = Set(pageIDs)
        guard pages.count == pageIDs.count else { throw OperationError(code: .revisionConflict) }
        var catalog = [UUID: ReviewAnnotation](), ids = Set<UUID>(), parents = [UUID: UUID]()
        var pointCount = 0, textBytes = 0
        for a in annotations {
            try a.validate()
            guard a.sessionID == sessionID, a.revisionID == revisionID, pages.contains(a.pageID),
                  ids.insert(a.annotationID).inserted else { throw OperationError(code: .revisionConflict) }
            catalog[a.annotationID] = a; parents[a.annotationID] = a.replyParentID
            pointCount += a.geometry.pointCount + (a.measurement?.points.count ?? 0)
            textBytes += (a.contents?.utf8.count ?? 0) + (a.author?.utf8.count ?? 0)
            guard pointCount <= 65_536, textBytes <= 1_048_576 else { throw OperationError(code: .resourceLimit) }
        }
        for a in imported {
            try a.validate()
            guard a.sessionID == sessionID, a.revisionID == revisionID, pages.contains(a.pageID),
                  ids.insert(a.annotationID).inserted else { throw OperationError(code: .revisionConflict) }
        }
        for a in annotations {
            if let p = a.replyParentID {
                guard catalog[p]?.pageID == a.pageID else { throw OperationError(code: .revisionConflict) }
            }
        }
        try ReviewAdmission.acyclic(Set(catalog.keys), parents: parents)
        var threads = [UUID: ReviewComment](), anchors = Set<UUID>(), threadParents = [UUID: UUID]()
        for c in comments {
            try c.validate()
            guard c.sessionID == sessionID, c.revisionID == revisionID, pages.contains(c.pageID),
                  catalog[c.annotationID]?.pageID == c.pageID, threads[c.commentID] == nil,
                  anchors.insert(c.annotationID).inserted else { throw OperationError(code: .revisionConflict) }
            threads[c.commentID] = c; threadParents[c.commentID] = c.parentCommentID
            textBytes += c.text.utf8.count + (c.author?.utf8.count ?? 0)
            guard textBytes <= 1_048_576 else { throw OperationError(code: .resourceLimit) }
        }
        for c in comments {
            if let p = c.parentCommentID {
                guard let parent = threads[p], parent.pageID == c.pageID,
                      catalog[c.annotationID]?.replyParentID == parent.annotationID else { throw OperationError(code: .revisionConflict) }
            } else if catalog[c.annotationID]?.replyParentID != nil { throw OperationError(code: .revisionConflict) }
        }
        try ReviewAdmission.acyclic(Set(threads.keys), parents: threadParents)
        guard pointCount <= 65_536, textBytes <= 1_048_576 else { throw OperationError(code: .resourceLimit) }
    }
    /// Stable page order, unrotated PDF Y then X then comment UUID; no mutation.
    func filtered(_ filter: ReviewFilter, sort: ReviewCommentSort) throws(OperationError) -> [ReviewComment] {
        try validate(); try filter.validate()
        let pages = Dictionary(uniqueKeysWithValues: pageIDs.enumerated().map { ($0.element, $0.offset) })
        let catalog = Dictionary(uniqueKeysWithValues: annotations.map { ($0.annotationID, $0) })
        let locale = Locale(identifier: "en_US_POSIX")
        return comments.filter { c in
            guard let annotation = catalog[c.annotationID], filter.includeHidden || annotation.visibility == .visible else { return false }
            if let author = filter.author, c.author?.compare(author, options: .caseInsensitive, locale: locale) != .orderedSame { return false }
            if let query = filter.query, !query.isEmpty, c.text.range(of: query, options: .caseInsensitive, locale: locale) == nil { return false }
            return true
        }.sorted { a, b in
            let pa = pages[a.pageID]!, pb = pages[b.pageID]!
            if pa != pb { return pa < pb }
            let ra = catalog[a.annotationID]!.geometry.bounds, rb = catalog[b.annotationID]!.geometry.bounds
            if ra.y != rb.y { return ra.y < rb.y }; if ra.x != rb.x { return ra.x < rb.x }
            return a.commentID.uuidString < b.commentID.uuidString
        }
    }
}

nonisolated enum ReviewVisualMark: Codable, Sendable, Equatable {
    case typed(text: String, fontName: String)
    case drawn(strokes: [[PDFPoint]])
    func validate() throws(OperationError) {
        switch self {
        case .typed(let text, let font):
            try ReviewAdmission.text(text, limit: 4096); try ReviewAdmission.text(font, limit: 256)
            guard !font.contains("/"), !font.contains("\\"), !font.contains(":"),
                  !font.unicodeScalars.contains(where: { $0.value < 32 }) else { throw OperationError(code: .unsupportedContent) }
        case .drawn(let strokes): try ReviewAdmission.strokes(strokes)
        }
    }
}

/// Same closed grammar proposed by T039. No createReply or content deletion.
nonisolated enum ReviewCommand: Codable, Sendable, Equatable {
    case addMarkup(pageID: PageID, annotationID: UUID, subtype: ReviewMarkupKind, quads: [PDFQuad], color: PDFColorValue, author: String)
    case addComment(pageID: PageID, annotationID: UUID, subtype: ReviewCommentKind, bounds: PDFRect, contents: String, author: String, calloutPoints: [PDFPoint]?)
    case addInk(pageID: PageID, annotationID: UUID, strokes: [[PDFPoint]], width: Double, color: PDFColorValue, author: String)
    case eraseInk(pageID: PageID, annotationIDs: [UUID], path: [PDFPoint], radius: Double)
    case addShape(pageID: PageID, annotationID: UUID, kind: ReviewShapeKind, points: [PDFPoint], color: PDFColorValue, width: Double)
    case measure(pageID: PageID, annotationID: UUID, kind: ReviewMeasurementKind, calibration: ReviewCalibration, points: [PDFPoint])
    case setVisibility(annotationIDs: [UUID], visible: Bool)
    case listComments(filter: ReviewFilter, sort: ReviewCommentSort)
    case exportComments(format: ReviewExportFormat, includeHidden: Bool, sort: ReviewCommentSort)
    case deleteAnnotations(annotationIDs: [UUID])
    case placeAsset(pageID: PageID, annotationID: UUID, bounds: PDFRect, kind: ReviewAssetKind, bundledAssetID: String)
    case placeVisualSignature(pageID: PageID, annotationID: UUID, bounds: PDFRect, mark: ReviewVisualMark)
    case placeFormsVisualSignature(pageID: PageID, annotationID: UUID, bounds: PDFRect, mark: ReviewVisualMark)
    case addAttachment(pageID: PageID, annotationID: UUID, bounds: PDFRect, resourceID: UUID, fileName: String)

    func validate() throws(OperationError) {
        switch self {
        case .addMarkup(_, _, _, let quads, let color, let author):
            guard !quads.isEmpty, quads.count <= 128 else { throw OperationError(code: .unsupportedContent) }
            for q in quads { try ReviewAdmission.quad(q) }; try color.validate(); try ReviewAdmission.text(author, limit: 256)
        case .addComment(_, _, let subtype, let bounds, let text, let author, let callout):
            try ReviewAdmission.rect(bounds); try ReviewAdmission.text(text, limit: 4096); try ReviewAdmission.text(author, limit: 256)
            if subtype == .callout {
                guard let callout else { throw OperationError(code: .unsupportedContent) }; try ReviewAdmission.callout(callout)
            } else if callout != nil { throw OperationError(code: .unsupportedContent) }
        case .addInk(_, _, let strokes, let width, let color, let author):
            try ReviewAdmission.strokes(strokes); _ = try ReviewStyle(color: color, width: width); try ReviewAdmission.text(author, limit: 256)
        case .eraseInk(_, let ids, let path, let radius):
            try ReviewAdmission.ids(ids); try ReviewAdmission.path(path)
            guard radius.isFinite, radius > 0, radius <= 1296 else { throw OperationError(code: .unsupportedContent) }
        case .addShape(_, _, let kind, let points, let color, let width):
            try ReviewAdmission.shape(kind, points); _ = try ReviewStyle(color: color, width: width)
        case .measure(_, _, let kind, let calibration, let points): _ = try ReviewMeasurement(kind: kind, calibration: calibration, points: points)
        case .setVisibility(let ids, _), .deleteAnnotations(let ids): try ReviewAdmission.ids(ids)
        case .listComments(let filter, _): try filter.validate()
        case .exportComments: break
        case .placeAsset(_, _, let bounds, let kind, let asset):
            try ReviewAdmission.rect(bounds); try ReviewAdmission.asset(asset, kind: kind)
        case .placeVisualSignature(_, _, let bounds, let mark), .placeFormsVisualSignature(_, _, let bounds, let mark):
            try ReviewAdmission.rect(bounds); try mark.validate()
        case .addAttachment(_, _, let bounds, _, let name): try ReviewAdmission.rect(bounds); try ReviewAdmission.filename(name)
        }
    }
    /// Select actual supported ink records only. Foreign content IDs and unknown
    /// imported annotations never become eraser targets or content deletions.
    func inkTargets(in inventory: ReviewInventory) throws(OperationError) -> [ReviewAnnotation] {
        try validate(); try inventory.validate()
        guard case .eraseInk(let page, let ids, _, _) = self else { throw OperationError(code: .unsupportedContent) }
        let catalog = Dictionary(uniqueKeysWithValues: inventory.annotations.map { ($0.annotationID, $0) })
        var targets = [ReviewAnnotation]()
        for id in ids {
            guard let a = catalog[id], a.pageID == page, a.subtype == .ink else { throw OperationError(code: .unsupportedContent) }
            targets.append(a)
        }
        return targets
    }
}

nonisolated struct ReviewPage: Sendable, Equatable { let pageID: PageID; let geometry: PageGeometry }
/// Explicit trusted-context INPUT, not Codable authority supplied by the wire.
/// Future runtime must derive it from current committed bytes/selected resources
/// and still perform signature, source, worker and publication preflight.
nonisolated struct ReviewValidationContext: Sendable, Equatable {
    let inventory: ReviewInventory
    let pages: [ReviewPage]
    let attachmentResourceIDs: [UUID]
    let permissions: PermissionSnapshot
}
extension ReviewCommand {
    nonisolated func validate(in context: ReviewValidationContext, sessionID: SessionID, revisionID: RevisionID) throws(OperationError) {
        try validate(); try context.inventory.validate()
        guard context.inventory.sessionID == sessionID, context.inventory.revisionID == revisionID,
              context.pages.map(\.pageID) == context.inventory.pageIDs else { throw OperationError(code: .revisionConflict) }
        guard context.attachmentResourceIDs.count <= 64, Set(context.attachmentResourceIDs).count == context.attachmentResourceIDs.count else {
            throw OperationError(code: .resourceLimit)
        }
        var pages = [PageID: PDFRect]()
        for page in context.pages {
            let g = try page.geometry.validated()
            let x = max(g.mediaBox.x, g.cropBox.x), y = max(g.mediaBox.y, g.cropBox.y)
            let r = PDFRect(x: x, y: y, width: min(g.mediaBox.x + g.mediaBox.width, g.cropBox.x + g.cropBox.width) - x,
                height: min(g.mediaBox.y + g.mediaBox.height, g.cropBox.y + g.cropBox.height) - y)
            try ReviewAdmission.rect(r); pages[page.pageID] = r
        }
        switch self {
        case .listComments, .exportComments: try context.permissions.authorize(.copy)
        default: try context.permissions.authorize(.annotate)
        }
        let existing = Set(context.inventory.annotations.map(\.annotationID) + context.inventory.imported.map(\.annotationID))
        func admit(_ page: PageID, id: UUID? = nil, points: [PDFPoint] = [], bounds: PDFRect? = nil) throws(OperationError) {
            guard let box = pages[page], id == nil || !existing.contains(id!) else { throw OperationError(code: .revisionConflict) }
            for p in points { guard ReviewAdmission.contains(box, p) else { throw OperationError(code: .unsupportedContent) } }
            if let bounds {
                guard ReviewAdmission.contains(box, .init(x: bounds.x, y: bounds.y)),
                      ReviewAdmission.contains(box, .init(x: bounds.x + bounds.width, y: bounds.y + bounds.height)) else { throw OperationError(code: .unsupportedContent) }
            }
        }
        switch self {
        case .addMarkup(let page, let id, _, let quads, _, _): try admit(page, id: id, points: quads.flatMap(ReviewAdmission.corners))
        case .addComment(let page, let id, _, let bounds, _, _, let callout): try admit(page, id: id, points: callout ?? [], bounds: bounds)
        case .addInk(let page, let id, let strokes, _, _, _): try admit(page, id: id, points: strokes.flatMap { $0 })
        case .eraseInk(let page, _, let path, _):
            let targets = try inkTargets(in: context.inventory)
            try admit(page, points: path)
            for target in targets { try admit(page, bounds: target.geometry.bounds) }
        case .addShape(let page, let id, _, let points, _, _), .measure(let page, let id, _, _, let points): try admit(page, id: id, points: points)
        case .placeAsset(let page, let id, let bounds, _, _), .placeVisualSignature(let page, let id, let bounds, _),
             .placeFormsVisualSignature(let page, let id, let bounds, _): try admit(page, id: id, bounds: bounds)
        case .addAttachment(let page, let id, let bounds, let resource, _):
            try admit(page, id: id, bounds: bounds)
            guard context.attachmentResourceIDs.contains(resource) else { throw OperationError(code: .permissionDenied) }
        case .setVisibility(let ids, _), .deleteAnnotations(let ids):
            let supported = Set(context.inventory.annotations.map(\.annotationID))
            guard ids.allSatisfy({ supported.contains($0) }) else { throw OperationError(code: .revisionConflict) }
        case .listComments, .exportComments: break
        }
    }
}

/// Shared bounded geometry/text checks; no SDK or arbitrary JSON interpretation.
nonisolated enum ReviewAdmission {
    static func text(_ value: String, limit: Int, required: Bool = true) throws(OperationError) {
        guard value.utf8.prefix(limit + 1).count <= limit else { throw OperationError(code: .resourceLimit) }
        guard (!required || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
              !value.unicodeScalars.contains(where: { ($0.value < 32 && ![9, 10, 13].contains($0.value)) || $0.value == 127 }) else {
            throw OperationError(code: .unsupportedContent)
        }
    }
    static func dates(_ created: Date?, _ modified: Date?) throws(OperationError) {
        if let created { try FoundationValueAdmission.date(created) }; if let modified { try FoundationValueAdmission.date(modified) }
        if let created, let modified, modified < created { throw OperationError(code: .unsupportedContent) }
    }
    static func point(_ p: PDFPoint) throws(OperationError) {
        guard p.x.isFinite, p.y.isFinite, abs(p.x) <= 1e9, abs(p.y) <= 1e9 else { throw OperationError(code: .unsupportedContent) }
    }
    static func points(_ values: [PDFPoint], maximum: Int) throws(OperationError) {
        guard values.count <= maximum else { throw OperationError(code: .resourceLimit) }
        for p in values { try point(p) }
    }
    static func rect(_ r: PDFRect) throws(OperationError) {
        _ = try PageGeometry(mediaBox: r, cropBox: r, rotationDegrees: 0).validated()
        try point(.init(x: r.x, y: r.y)); try point(.init(x: r.x + r.width, y: r.y + r.height))
        guard r.x + r.width > r.x, r.y + r.height > r.y, (r.width * r.height).isNormal else { throw OperationError(code: .unsupportedContent) }
    }
    static func contains(_ r: PDFRect, _ p: PDFPoint) -> Bool {
        p.x >= r.x && p.y >= r.y && p.x <= r.x + r.width && p.y <= r.y + r.height
    }
    static func corners(_ q: PDFQuad) -> [PDFPoint] { [q.lowerLeft, q.lowerRight, q.upperRight, q.upperLeft] }
    static func cross(_ a: PDFPoint, _ b: PDFPoint, _ c: PDFPoint) -> Double {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    }
    static func quad(_ q: PDFQuad) throws(OperationError) {
        let p = corners(q); try points(p, maximum: 4)
        let turns = p.indices.map { cross(p[$0], p[($0 + 1) % 4], p[($0 + 2) % 4]) }
        guard turns.allSatisfy({ $0.isNormal && $0 > 0 }) || turns.allSatisfy({ $0.isNormal && $0 < 0 }) else {
            throw OperationError(code: .unsupportedContent)
        }
    }
    static func path(_ p: [PDFPoint]) throws(OperationError) {
        try points(p, maximum: 4096)
        guard p.count >= 2 else { throw OperationError(code: .unsupportedContent) }
        for (a, b) in zip(p, p.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y
            guard (dx * dx + dy * dy).isNormal else { throw OperationError(code: .unsupportedContent) }
        }
    }
    static func strokes(_ values: [[PDFPoint]]) throws(OperationError) {
        guard !values.isEmpty, values.count <= 128 else { throw OperationError(code: .resourceLimit) }
        var total = 0
        for p in values { try path(p); total += p.count }
        guard total <= 4096 else { throw OperationError(code: .resourceLimit) }
    }
    static func callout(_ p: [PDFPoint]) throws(OperationError) {
        guard (2...3).contains(p.count) else { throw OperationError(code: .unsupportedContent) }; try path(p)
    }
    static func shape(_ kind: ReviewShapeKind, _ p: [PDFPoint]) throws(OperationError) {
        try points(p, maximum: 256); try path(p)
        // Retain the T039 two/three-control-point line/arrow wire profile;
        // applying those controls to a native annotation belongs to T041.
        if kind == .line || kind == .arrow {
            guard (2...3).contains(p.count) else { throw OperationError(code: .unsupportedContent) }
        }
        if kind == .polygon { try polygon(p) }
        if kind == .rectangle || kind == .ellipse {
            let xs = p.map(\.x), ys = p.map(\.y)
            guard xs.max()! > xs.min()!, ys.max()! > ys.min()! else { throw OperationError(code: .unsupportedContent) }
        }
    }
    /// Bounded simple-polygon check (<=256 points); iterative graph checks below
    /// are separately linear. Nonadjacent contact/overlap and repeated vertices refuse.
    static func polygon(_ p: [PDFPoint]) throws(OperationError) {
        try points(p, maximum: 256)
        guard p.count >= 3 else { throw OperationError(code: .unsupportedContent) }
        func on(_ a: PDFPoint, _ b: PDFPoint, _ c: PDFPoint) -> Bool {
            cross(a, b, c) == 0 && c.x >= min(a.x, b.x) && c.x <= max(a.x, b.x) && c.y >= min(a.y, b.y) && c.y <= max(a.y, b.y)
        }
        var area = 0.0
        for i in p.indices {
            let next = (i + 1) % p.count
            guard p[i] != p[next] else { throw OperationError(code: .unsupportedContent) }
            area += cross(p[0], p[i], p[next])
            for j in p.indices where j > i {
                guard p[i] != p[j] else { throw OperationError(code: .unsupportedContent) }
                let jn = (j + 1) % p.count
                if next == j || jn == i { continue }
                let a = p[i], b = p[next], c = p[j], d = p[jn]
                let abC = cross(a, b, c), abD = cross(a, b, d), cdA = cross(c, d, a), cdB = cross(c, d, b)
                if ((abC > 0 && abD < 0) || (abC < 0 && abD > 0)) && ((cdA > 0 && cdB < 0) || (cdA < 0 && cdB > 0))
                    || on(a, b, c) || on(a, b, d) || on(c, d, a) || on(c, d, b) { throw OperationError(code: .unsupportedContent) }
            }
        }
        guard area.isNormal, area != 0 else { throw OperationError(code: .unsupportedContent) }
    }
    static func ids(_ ids: [UUID]) throws(OperationError) {
        guard !ids.isEmpty, ids.count <= 4096 else { throw OperationError(code: .resourceLimit) }
        guard Set(ids).count == ids.count else { throw OperationError(code: .unsupportedContent) }
    }
    static func acyclic(_ ids: Set<UUID>, parents: [UUID: UUID]) throws(OperationError) {
        guard parents.allSatisfy({ ids.contains($0.key) && ids.contains($0.value) && $0.key != $0.value }) else { throw OperationError(code: .revisionConflict) }
        var completed = Set<UUID>()
        for id in ids {
            var path = Set<UUID>(), cursor: UUID? = id
            while let current = cursor, !completed.contains(current) {
                guard path.insert(current).inserted else { throw OperationError(code: .revisionConflict) }
                cursor = parents[current]
            }
            completed.formUnion(path)
        }
    }
    static func filename(_ name: String) throws(OperationError) {
        try text(name, limit: 255)
        guard !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"), !name.contains(":"),
              !name.unicodeScalars.contains(where: { $0.value < 32 }) else { throw OperationError(code: .unsupportedContent) }
    }
    static func asset(_ value: String, kind: ReviewAssetKind) throws(OperationError) {
        try text(value, limit: 128)
        let prefix = "review." + kind.rawValue + "."
        guard value.hasPrefix(prefix), value.count > prefix.count,
              value.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }),
              !value.contains("..") else { throw OperationError(code: .unsupportedContent) }
    }
}
