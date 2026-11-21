import Foundation

// Strict wire admission for the foundation request graph. Encoding remains the
// existing value-only Codable shape; no unknown execution semantics are ignored.
extension DocumentCommand {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["extractPages", "inspectSelection", "foundationRoundTrip", "reader", "content", "review", "pages", "compare"])
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Expected exactly one supported document command."))
        }
        let payload = try container.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        switch key.stringValue {
        case "pages":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["command"])
            try WorkerTransportCodec.refuseNulls(payload)
            self = .pages(command: try payload.value(PageCommand.self, "command"))
        case "compare":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["left", "right", "alignment"])
            try WorkerTransportCodec.refuseNulls(payload)
            self = .compare(left: try payload.value(OperationSourceBinding.self, "left"),
                right: try payload.value(OperationSourceBinding.self, "right"),
                alignment: try payload.value(CompareAlignment.self, "alignment"))
        case "review":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["command"])
            try WorkerTransportCodec.refuseNulls(payload)
            self = .review(command: try payload.value(ReviewCommand.self, "command"))
        case "content":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["command"])
            self = .content(command: try payload.value(EditingCommand.self, "command"))
        case "reader":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["command"])
            self = .reader(command: try payload.value(ReaderCommand.self, "command"))
        case "extractPages":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["range"])
            self = .extractPages(range: try payload.value(OrderedPageRange.self, "range"))
        case "foundationRoundTrip":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["regenerating"])
            self = .foundationRoundTrip(regenerating: try payload.value(OrderedPageRange.self, "regenerating"))
        case "inspectSelection":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["token"])
            self = .inspectSelection(token: try payload.value(SelectionToken.self, "token"))
        default:
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Unsupported document command."))
        }
    }
}

extension OperationSourceBinding {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["sessionID", "revisionID"])
        self.init(sessionID: SessionID(rawValue: try container.value(FoundationUUIDPayload.self, "sessionID").rawValue),
            revisionID: RevisionID(rawValue: try container.value(FoundationUUIDPayload.self, "revisionID").rawValue))
    }
}

extension OrderedPageRange {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["pageIDs"])
        self.init(pageIDs: try container.value([FoundationUUIDPayload].self, "pageIDs")
            .map { PageID(rawValue: $0.rawValue) })
    }
}

extension PDFPoint {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["x", "y"])
        self.init(x: try container.value(Double.self, "x"), y: try container.value(Double.self, "y"))
    }
}

extension PDFQuad {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["lowerLeft", "lowerRight", "upperRight", "upperLeft"])
        self.init(lowerLeft: try container.value(PDFPoint.self, "lowerLeft"),
            lowerRight: try container.value(PDFPoint.self, "lowerRight"),
            upperRight: try container.value(PDFPoint.self, "upperRight"),
            upperLeft: try container.value(PDFPoint.self, "upperLeft"))
    }
}

extension SelectionToken {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["sessionID", "revisionID", "pageID",
            "engineObjectLocator", "boundingQuads", "contentFingerprint"])
        self.init(sessionID: SessionID(rawValue: try container.value(FoundationUUIDPayload.self, "sessionID").rawValue),
            revisionID: RevisionID(rawValue: try container.value(FoundationUUIDPayload.self, "revisionID").rawValue),
            pageID: PageID(rawValue: try container.value(FoundationUUIDPayload.self, "pageID").rawValue),
            engineObjectLocator: try container.value(String.self, "engineObjectLocator"),
            boundingQuads: try container.value([PDFQuad].self, "boundingQuads"),
            contentFingerprint: try container.value(String.self, "contentFingerprint"))
    }
}
