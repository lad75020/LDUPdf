import Foundation

extension ReviewAdmission {
    nonisolated static func container(_ decoder: any Decoder, keys: Set<String>) throws -> KeyedDecodingContainer<FoundationValueKey> {
        let c = try FoundationValueAdmission.container(decoder, keys: keys)
        try WorkerTransportCodec.refuseNulls(c)
        return c
    }
    nonisolated static func page(_ c: KeyedDecodingContainer<FoundationValueKey>, _ key: String = "pageID") throws -> PageID {
        PageID(rawValue: try c.value(FoundationUUIDPayload.self, key).rawValue)
    }
    nonisolated static func session(_ c: KeyedDecodingContainer<FoundationValueKey>) throws -> SessionID {
        SessionID(rawValue: try c.value(FoundationUUIDPayload.self, "sessionID").rawValue)
    }
    nonisolated static func revision(_ c: KeyedDecodingContainer<FoundationValueKey>) throws -> RevisionID {
        RevisionID(rawValue: try c.value(FoundationUUIDPayload.self, "revisionID").rawValue)
    }
}
/// Preserve core PDFRect encoding; admit a closed positive rectangle locally.
private nonisolated struct ReviewRectPayload: Decodable {
    let value: PDFRect
    init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["x", "y", "width", "height"])
        value = PDFRect(x: try c.value(Double.self, "x"), y: try c.value(Double.self, "y"),
            width: try c.value(Double.self, "width"), height: try c.value(Double.self, "height"))
        try ReviewAdmission.rect(value)
    }
}
extension ReviewCalibration {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["unit", "pointsPerUnit"])
        try self.init(unit: c.value(ReviewUnit.self, "unit"), pointsPerUnit: c.value(Double.self, "pointsPerUnit"))
    }
}
extension ReviewMeasurement {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["kind", "calibration", "points"])
        try self.init(kind: c.value(ReviewMeasurementKind.self, "kind"), calibration: c.value(ReviewCalibration.self, "calibration"),
            points: c.value([PDFPoint].self, "points"))
    }
}
extension ReviewStyle {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["color", "opacity", "width"])
        try self.init(color: c.value(PDFColorValue.self, "color"), opacity: c.value(Double.self, "opacity"), width: c.value(Double.self, "width"))
    }
}
extension ReviewGeometry {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["bounds", "quads", "strokes", "points"])
        try self.init(bounds: c.value(ReviewRectPayload.self, "bounds").value, quads: c.value([PDFQuad].self, "quads"),
            strokes: c.value([[PDFPoint]].self, "strokes"), points: c.value([PDFPoint].self, "points"))
    }
}
extension ReviewAppearanceReference {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["resourceID", "contentHash"])
        self.init(resourceID: try c.value(UUID.self, "resourceID"), contentHash: try c.value(String.self, "contentHash"))
        try validate()
    }
}
extension ReviewAnnotation {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["annotationID", "sessionID", "revisionID", "pageID", "subtype", "geometry", "style",
            "contents", "author", "createdAt", "modifiedAt", "appearance", "attachmentID", "replyParentID", "visibility", "measurement"])
        try self.init(annotationID: c.value(UUID.self, "annotationID"), sessionID: ReviewAdmission.session(c), revisionID: ReviewAdmission.revision(c),
            pageID: ReviewAdmission.page(c), subtype: c.value(ReviewAnnotationSubtype.self, "subtype"), geometry: c.value(ReviewGeometry.self, "geometry"),
            style: c.value(ReviewStyle.self, "style"), contents: c.optional(String.self, "contents"), author: c.optional(String.self, "author"),
            createdAt: c.optional(Date.self, "createdAt"), modifiedAt: c.optional(Date.self, "modifiedAt"),
            appearance: c.optional(ReviewAppearanceReference.self, "appearance"), attachmentID: c.optional(UUID.self, "attachmentID"),
            replyParentID: c.optional(UUID.self, "replyParentID"), visibility: c.value(ReviewVisibility.self, "visibility"),
            measurement: c.optional(ReviewMeasurement.self, "measurement"))
    }
}
extension ReviewImportedAnnotation {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["annotationID", "sessionID", "revisionID", "pageID", "subtypeName", "bounds", "appearance"])
        self.init(annotationID: try c.value(UUID.self, "annotationID"), sessionID: try ReviewAdmission.session(c), revisionID: try ReviewAdmission.revision(c),
            pageID: try ReviewAdmission.page(c), subtypeName: try c.value(String.self, "subtypeName"),
            bounds: try c.value(ReviewRectPayload.self, "bounds").value, appearance: try c.optional(ReviewAppearanceReference.self, "appearance"))
        try validate()
    }
}
extension ReviewComment {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["commentID", "annotationID", "sessionID", "revisionID", "pageID", "parentCommentID",
            "text", "author", "createdAt", "modifiedAt"])
        try self.init(commentID: c.value(UUID.self, "commentID"), annotationID: c.value(UUID.self, "annotationID"), sessionID: ReviewAdmission.session(c),
            revisionID: ReviewAdmission.revision(c), pageID: ReviewAdmission.page(c), parentCommentID: c.optional(UUID.self, "parentCommentID"),
            text: c.value(String.self, "text"), author: c.optional(String.self, "author"), createdAt: c.optional(Date.self, "createdAt"),
            modifiedAt: c.optional(Date.self, "modifiedAt"))
    }
}
extension ReviewFilter {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["query", "author", "includeHidden"])
        self.init(query: try c.optional(String.self, "query"), author: try c.optional(String.self, "author"), includeHidden: try c.value(Bool.self, "includeHidden"))
        try validate()
    }
}
extension ReviewInventory {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["sessionID", "revisionID", "pageIDs", "annotations", "imported", "comments"])
        try self.init(sessionID: ReviewAdmission.session(c), revisionID: ReviewAdmission.revision(c),
            pageIDs: c.value([FoundationUUIDPayload].self, "pageIDs").map { PageID(rawValue: $0.rawValue) },
            annotations: c.value([ReviewAnnotation].self, "annotations"), imported: c.value([ReviewImportedAnnotation].self, "imported"),
            comments: c.value([ReviewComment].self, "comments"))
    }
}
extension ReviewVisualMark {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["typed", "drawn"])
        guard c.allKeys.count == 1, let key = c.allKeys.first else { throw OperationError(code: .unsupportedContent) }
        let p = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        try WorkerTransportCodec.refuseNulls(p)
        switch key.stringValue {
        case "typed":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["text", "fontName"])
            self = .typed(text: try p.value(String.self, "text"), fontName: try p.value(String.self, "fontName"))
        default:
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["strokes"])
            self = .drawn(strokes: try p.value([[PDFPoint]].self, "strokes"))
        }
        try validate()
    }
}
extension ReviewCommand {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try ReviewAdmission.container(decoder, keys: ["addMarkup", "addComment", "addInk", "eraseInk", "addShape", "measure", "setVisibility",
            "listComments", "exportComments", "deleteAnnotations", "placeAsset", "placeVisualSignature", "placeFormsVisualSignature", "addAttachment"])
        guard c.allKeys.count == 1, let key = c.allKeys.first else { throw OperationError(code: .unsupportedContent) }
        let p = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        try WorkerTransportCodec.refuseNulls(p)
        func keys(_ allowed: Set<String>) throws { try FoundationValueAdmission.refuseUnknownKeys(p, allowed: allowed) }
        func page() throws -> PageID { try ReviewAdmission.page(p) }
        func id() throws -> UUID { try p.value(UUID.self, "annotationID") }
        func bounds() throws -> PDFRect { try p.value(ReviewRectPayload.self, "bounds").value }
        switch key.stringValue {
        case "addMarkup":
            try keys(["pageID", "annotationID", "subtype", "quads", "color", "author"])
            self = .addMarkup(pageID: try page(), annotationID: try id(), subtype: try p.value(ReviewMarkupKind.self, "subtype"),
                quads: try p.value([PDFQuad].self, "quads"), color: try p.value(PDFColorValue.self, "color"), author: try p.value(String.self, "author"))
        case "addComment":
            try keys(["pageID", "annotationID", "subtype", "bounds", "contents", "author", "calloutPoints"])
            self = .addComment(pageID: try page(), annotationID: try id(), subtype: try p.value(ReviewCommentKind.self, "subtype"), bounds: try bounds(),
                contents: try p.value(String.self, "contents"), author: try p.value(String.self, "author"), calloutPoints: try p.optional([PDFPoint].self, "calloutPoints"))
        case "addInk":
            try keys(["pageID", "annotationID", "strokes", "width", "color", "author"])
            self = .addInk(pageID: try page(), annotationID: try id(), strokes: try p.value([[PDFPoint]].self, "strokes"),
                width: try p.value(Double.self, "width"), color: try p.value(PDFColorValue.self, "color"), author: try p.value(String.self, "author"))
        case "eraseInk":
            try keys(["pageID", "annotationIDs", "path", "radius"])
            self = .eraseInk(pageID: try page(), annotationIDs: try p.value([UUID].self, "annotationIDs"), path: try p.value([PDFPoint].self, "path"), radius: try p.value(Double.self, "radius"))
        case "addShape":
            try keys(["pageID", "annotationID", "kind", "points", "color", "width"])
            self = .addShape(pageID: try page(), annotationID: try id(), kind: try p.value(ReviewShapeKind.self, "kind"), points: try p.value([PDFPoint].self, "points"),
                color: try p.value(PDFColorValue.self, "color"), width: try p.value(Double.self, "width"))
        case "measure":
            try keys(["pageID", "annotationID", "kind", "calibration", "points"])
            self = .measure(pageID: try page(), annotationID: try id(), kind: try p.value(ReviewMeasurementKind.self, "kind"),
                calibration: try p.value(ReviewCalibration.self, "calibration"), points: try p.value([PDFPoint].self, "points"))
        case "setVisibility":
            try keys(["annotationIDs", "visible"])
            self = .setVisibility(annotationIDs: try p.value([UUID].self, "annotationIDs"), visible: try p.value(Bool.self, "visible"))
        case "listComments":
            try keys(["filter", "sort"])
            self = .listComments(filter: try p.value(ReviewFilter.self, "filter"), sort: try p.value(ReviewCommentSort.self, "sort"))
        case "exportComments":
            try keys(["format", "includeHidden", "sort"])
            self = .exportComments(format: try p.value(ReviewExportFormat.self, "format"), includeHidden: try p.value(Bool.self, "includeHidden"), sort: try p.value(ReviewCommentSort.self, "sort"))
        case "deleteAnnotations":
            try keys(["annotationIDs"]); self = .deleteAnnotations(annotationIDs: try p.value([UUID].self, "annotationIDs"))
        case "placeAsset":
            try keys(["pageID", "annotationID", "bounds", "kind", "bundledAssetID"])
            self = .placeAsset(pageID: try page(), annotationID: try id(), bounds: try bounds(), kind: try p.value(ReviewAssetKind.self, "kind"), bundledAssetID: try p.value(String.self, "bundledAssetID"))
        case "placeVisualSignature":
            try keys(["pageID", "annotationID", "bounds", "mark"])
            self = .placeVisualSignature(pageID: try page(), annotationID: try id(), bounds: try bounds(), mark: try p.value(ReviewVisualMark.self, "mark"))
        case "placeFormsVisualSignature":
            try keys(["pageID", "annotationID", "bounds", "mark"])
            self = .placeFormsVisualSignature(pageID: try page(), annotationID: try id(), bounds: try bounds(), mark: try p.value(ReviewVisualMark.self, "mark"))
        default:
            try keys(["pageID", "annotationID", "bounds", "resourceID", "fileName"])
            self = .addAttachment(pageID: try page(), annotationID: try id(), bounds: try bounds(), resourceID: try p.value(UUID.self, "resourceID"), fileName: try p.value(String.self, "fileName"))
        }
        try validate()
    }
}
