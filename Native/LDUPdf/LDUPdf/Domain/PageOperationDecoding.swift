import Foundation

/// Bounded data entry point for standalone page results. No wire path dispatches
/// an operation; ordinary WorkerTransportCodec retains its existing byte cap.
nonisolated enum PageOperationCodec {
    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        guard data.count <= WorkerTransportCodec.maximumWireBytes else { throw OperationError(code: .resourceLimit) }
        return try JSONDecoder().decode(type, from: data)
    }
}

// All new object boundaries use FoundationValueAdmission, including optional
// fields: absence is meaningful and an explicit null is always refused.
private nonisolated enum PageWire {
    static func container(_ decoder: any Decoder, _ keys: Set<String>) throws -> KeyedDecodingContainer<FoundationValueKey> {
        let c = try FoundationValueAdmission.container(decoder, keys: keys)
        try WorkerTransportCodec.refuseNulls(c)
        return c
    }
    static func array<T: Decodable>(_ type: T.Type, _ c: KeyedDecodingContainer<FoundationValueKey>, _ key: String,
                                    limit: Int = PageOperationLimits.maximumPages) throws -> [T] {
        var unkeyed = try c.nestedUnkeyedContainer(forKey: FoundationValueKey(key))
        if let count = unkeyed.count, count > limit { throw OperationError(code: .resourceLimit) }
        var values: [T] = []
        while !unkeyed.isAtEnd {
            guard values.count < limit else { throw OperationError(code: .resourceLimit) }
            values.append(try unkeyed.decode(type))
        }
        return values
    }
    static func pages(_ c: KeyedDecodingContainer<FoundationValueKey>, _ key: String) throws -> [PageID] {
        try array(FoundationUUIDPayload.self, c, key).map { PageID(rawValue: $0.rawValue) }
    }
    static func session(_ c: KeyedDecodingContainer<FoundationValueKey>, _ key: String) throws -> SessionID {
        SessionID(rawValue: try c.value(FoundationUUIDPayload.self, key).rawValue)
    }
    static func revision(_ c: KeyedDecodingContainer<FoundationValueKey>, _ key: String) throws -> RevisionID {
        RevisionID(rawValue: try c.value(FoundationUUIDPayload.self, key).rawValue)
    }
    static func optionalRevision(_ c: KeyedDecodingContainer<FoundationValueKey>, _ key: String) throws -> RevisionID? {
        try c.optional(FoundationUUIDPayload.self, key).map { RevisionID(rawValue: $0.rawValue) }
    }
    static func page(_ c: KeyedDecodingContainer<FoundationValueKey>, _ key: String) throws -> PageID {
        PageID(rawValue: try c.value(FoundationUUIDPayload.self, key).rawValue)
    }
    static func optionalPage(_ c: KeyedDecodingContainer<FoundationValueKey>, _ key: String) throws -> PageID? {
        try c.optional(FoundationUUIDPayload.self, key).map { PageID(rawValue: $0.rawValue) }
    }
}

private nonisolated struct PageRangePayload: Decodable {
    let value: OrderedPageRange
    init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["pageIDs"])
        value = .init(pageIDs: try PageWire.pages(c, "pageIDs"))
    }
}
private nonisolated struct PageRectPayload: Decodable {
    let value: PDFRect
    init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["x", "y", "width", "height"])
        value = .init(x: try c.value(Double.self, "x"), y: try c.value(Double.self, "y"),
                      width: try c.value(Double.self, "width"), height: try c.value(Double.self, "height"))
        try PageValueAdmission.rect(value)
    }
}
private nonisolated struct CompareGeometryPayload: Decodable {
    let value: PageGeometry
    init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["mediaBox", "cropBox", "rotationDegrees"])
        value = .init(mediaBox: try c.value(PageRectPayload.self, "mediaBox").value,
                      cropBox: try c.value(PageRectPayload.self, "cropBox").value,
                      rotationDegrees: try c.value(Int.self, "rotationDegrees"))
    }
}

extension PageSelection {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["source", "range"])
        self.init(source: try c.value(OperationSourceBinding.self, "source"), range: try c.value(PageRangePayload.self, "range").value)
        try validate()
    }
}
extension PageCommand {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["reorder", "insert", "replace", "extract", "split", "rotate", "crop",
                                                  "delete", "resize", "merge", "move"])
        guard c.allKeys.count == 1, let key = c.allKeys.first else { throw OperationError(code: .unsupportedContent) }
        let p = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        try WorkerTransportCodec.refuseNulls(p)
        func selection(_ key: String = "selection") throws -> PageSelection { try p.value(PageSelection.self, key) }
        func sources() throws -> [PageSelection] {
            try PageWire.array(PageSelection.self, p, "sources", limit: PageOperationLimits.maximumSources)
        }
        switch key.stringValue {
        case "reorder":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["selection"])
            self = .reorder(selection: try selection())
        case "insert":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["sources", "at"])
            self = .insert(sources: try sources(), at: try p.value(Int.self, "at"))
        case "replace":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["selection", "sources"])
            self = .replace(selection: try selection(), sources: try sources())
        case "extract":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["selection"])
            self = .extract(selection: try selection())
        case "split":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["groups"])
            self = .split(groups: try PageWire.array(PageSelection.self, p, "groups", limit: PageOperationLimits.maximumGroups))
        case "rotate":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["selection", "degrees"])
            self = .rotate(selection: try selection(), degrees: try p.value(Int.self, "degrees"))
        case "crop":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["selection", "cropBox"])
            self = .crop(selection: try selection(), cropBox: try p.value(PageRectPayload.self, "cropBox").value)
        case "delete":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["selection"])
            self = .delete(selection: try selection())
        case "resize":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["selection", "mediaBox"])
            self = .resize(selection: try selection(), mediaBox: try p.value(PageRectPayload.self, "mediaBox").value)
        case "merge":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["sources"])
            self = .merge(sources: try sources())
        case "move":
            try FoundationValueAdmission.refuseUnknownKeys(p, allowed: ["source", "destination", "at"])
            self = .move(source: try selection("source"), destination: try p.value(OperationSourceBinding.self, "destination"),
                         at: try p.value(Int.self, "at"))
        default: throw OperationError(code: .unsupportedContent)
        }
        try validate()
    }
}
extension PageMappingSource {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["binding", "identity", "pageIDs", "selectedPageIDs"])
        self.init(binding: try c.value(OperationSourceBinding.self, "binding"), identity: try c.value(SourceIdentity.self, "identity"),
                  pageIDs: try PageWire.pages(c, "pageIDs"),
                  selectedPageIDs: c.contains(FoundationValueKey("selectedPageIDs")) ? try PageWire.pages(c, "selectedPageIDs") : nil)
        try validate()
    }
}
extension PageMappingDestination {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["sessionID", "baseRevisionID", "newRevisionID"])
        self.init(sessionID: try PageWire.session(c, "sessionID"), baseRevisionID: try PageWire.revision(c, "baseRevisionID"),
                  newRevisionID: try PageWire.revision(c, "newRevisionID"))
        try validate()
    }
}
extension PageMappingRow {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["kind", "source", "sourceHash", "sourcePageID", "sourceOrdinal",
                                                  "selectionIndex", "destinationPageID"])
        self.init(kind: try c.value(PageMappingKind.self, "kind"), source: try c.value(OperationSourceBinding.self, "source"),
                  sourceHash: try c.value(String.self, "sourceHash"), sourcePageID: try PageWire.page(c, "sourcePageID"),
                  sourceOrdinal: try c.optional(Int.self, "sourceOrdinal"), selectionIndex: try c.optional(Int.self, "selectionIndex"),
                  destinationPageID: try PageWire.page(c, "destinationPageID"))
        try validate()
    }
}
extension PageMapping {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["sources", "destination", "orderedDestinationPageIDs", "rows"])
        self.init(sources: try PageWire.array(PageMappingSource.self, c, "sources", limit: PageOperationLimits.maximumSources),
                  destination: try c.value(PageMappingDestination.self, "destination"),
                  orderedDestinationPageIDs: try PageWire.pages(c, "orderedDestinationPageIDs"),
                  rows: try PageWire.array(PageMappingRow.self, c, "rows"))
        try validate()
    }
}
extension MultiDocumentRevisionChange {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["sessionID", "sourceIdentity", "baseRevisionID", "newRevisionID", "undoRevisionID",
                                                  "delta", "beforePageIDs", "afterPageIDs"])
        self.init(sessionID: try PageWire.session(c, "sessionID"), sourceIdentity: try c.value(SourceIdentity.self, "sourceIdentity"),
                  baseRevisionID: try PageWire.revision(c, "baseRevisionID"), newRevisionID: try PageWire.optionalRevision(c, "newRevisionID"),
                  undoRevisionID: try PageWire.optionalRevision(c, "undoRevisionID"), delta: try c.optional(EditDelta.self, "delta"),
                  beforePageIDs: try PageWire.pages(c, "beforePageIDs"), afterPageIDs: try PageWire.pages(c, "afterPageIDs"))
        try validate()
    }
}
extension MovedPageOccurrence {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["source", "sourcePageID", "selectionIndex", "destinationSessionID", "destinationPageID"])
        self.init(source: try c.value(OperationSourceBinding.self, "source"), sourcePageID: try PageWire.page(c, "sourcePageID"),
                  selectionIndex: try c.value(Int.self, "selectionIndex"), destinationSessionID: try PageWire.session(c, "destinationSessionID"),
                  destinationPageID: try PageWire.page(c, "destinationPageID"))
        try validate()
    }
}
extension MultiDocumentRevisionTransaction {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["transactionID", "outcome", "committedSessionIDs", "movedOccurrences", "documents", "failureCode"])
        self.init(transactionID: try c.value(UUID.self, "transactionID"), outcome: try c.value(MultiDocumentTransactionOutcome.self, "outcome"),
                  committedSessionIDs: try PageWire.array(FoundationUUIDPayload.self, c, "committedSessionIDs",
                    limit: PageOperationLimits.maximumSources).map { SessionID(rawValue: $0.rawValue) },
                  movedOccurrences: try PageWire.array(MovedPageOccurrence.self, c, "movedOccurrences"),
                  documents: try PageWire.array(MultiDocumentRevisionChange.self, c, "documents", limit: PageOperationLimits.maximumSources),
                  failureCode: try c.optional(OperationErrorCode.self, "failureCode"))
        try validate()
    }
}
extension ComparePage {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["pageID", "geometry"])
        self.init(pageID: try PageWire.page(c, "pageID"), geometry: try c.value(CompareGeometryPayload.self, "geometry").value)
        try validate()
    }
}
extension CompareSource {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["binding", "identity", "pages"])
        self.init(binding: try c.value(OperationSourceBinding.self, "binding"), identity: try c.value(SourceIdentity.self, "identity"),
                  pages: try PageWire.array(ComparePage.self, c, "pages"))
        try validate()
    }
}
extension ComparePageAlignment {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["kind", "leftPageID", "rightPageID", "leftBounds", "rightBounds"])
        self.init(kind: try c.value(CompareDifferenceKind.self, "kind"), leftPageID: try PageWire.optionalPage(c, "leftPageID"),
                  rightPageID: try PageWire.optionalPage(c, "rightPageID"),
                  leftBounds: try PageWire.array(PageRectPayload.self, c, "leftBounds", limit: PageOperationLimits.maximumBounds).map(\.value),
                  rightBounds: try PageWire.array(PageRectPayload.self, c, "rightBounds", limit: PageOperationLimits.maximumBounds).map(\.value))
        try validate()
    }
}
extension CompareResult {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try PageWire.container(decoder, ["left", "right", "alignment", "limitations", "pages"])
        self.init(left: try c.value(CompareSource.self, "left"), right: try c.value(CompareSource.self, "right"),
                  alignment: try c.value(CompareAlignment.self, "alignment"),
                  limitations: try PageWire.array(CompareLimitation.self, c, "limitations", limit: CompareLimitation.allCases.count),
                  pages: try PageWire.array(ComparePageAlignment.self, c, "pages", limit: PageOperationLimits.maximumPages * 2))
        try validate()
    }
}
