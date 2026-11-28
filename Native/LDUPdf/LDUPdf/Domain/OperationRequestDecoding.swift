import Foundation

// Strict wire admission for the foundation request graph. Encoding remains the
// existing value-only Codable shape; no unknown execution semantics are ignored.
extension DocumentCommand {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["extractPages", "inspectSelection", "foundationRoundTrip", "reader", "content", "review", "pages", "compare", "create", "convert", "ocr", "forms", "flatten", "protect", "redact", "sanitize"])
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Expected exactly one supported document command."))
        }
        switch key.stringValue {
        case "create": self = .create(try container.value(CreateCommand.self, "create")); return
        case "convert": self = .convert(try container.value(ConvertCommand.self, "convert")); return
        case "ocr": self = .ocr(try container.value(OCRConfig.self, "ocr")); return
        case "flatten": self = .flatten(try container.value(FlattenSelectionCommand.self, "flatten")); return
        case "protect": self = .protect(try container.value(ProtectCommand.self, "protect")); return
        case "sanitize": self = .sanitize(try container.value(SanitizeCommand.self, "sanitize")); return
        default: break
        }
        let payload = try container.nestedContainer(keyedBy: FoundationValueKey.self, forKey: key)
        switch key.stringValue {
        case "redact":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["command"])
            try WorkerTransportCodec.refuseNulls(payload)
            self = .redact(command: try payload.value(RedactCommand.self, "command"))
        case "forms":
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["command"])
            try WorkerTransportCodec.refuseNulls(payload)
            self = .forms(command: try payload.value(FormCommand.self, "command"))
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

extension DocumentCommand {
    nonisolated func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: FoundationValueKey.self)
        switch self {
        case .create(let value): try c.encode(value, forKey: FoundationValueKey("create"))
        case .convert(let value): try c.encode(value, forKey: FoundationValueKey("convert"))
        case .ocr(let value): try c.encode(value, forKey: FoundationValueKey("ocr"))
        case .flatten(let value): try c.encode(value, forKey: FoundationValueKey("flatten"))
        case .protect(let value): try c.encode(value, forKey: FoundationValueKey("protect"))
        case .sanitize(let value): try c.encode(value, forKey: FoundationValueKey("sanitize"))
        case .redact(let command):
            var p = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("redact"))
            try p.encode(command, forKey: FoundationValueKey("command"))
        case .forms(let command):
            var p = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("forms"))
            try p.encode(command, forKey: FoundationValueKey("command"))
        case .extractPages(let range):
            var p = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("extractPages"))
            try p.encode(range, forKey: FoundationValueKey("range"))
        case .inspectSelection(let token):
            var p = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("inspectSelection"))
            try p.encode(token, forKey: FoundationValueKey("token"))
        case .foundationRoundTrip(let regenerating):
            var p = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("foundationRoundTrip"))
            try p.encode(regenerating, forKey: FoundationValueKey("regenerating"))
        case .reader(let command):
            var p = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("reader"))
            try p.encode(command, forKey: FoundationValueKey("command"))
        case .content(let command):
            var p = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("content"))
            try p.encode(command, forKey: FoundationValueKey("command"))
        case .review(let command):
            var p = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("review"))
            try p.encode(command, forKey: FoundationValueKey("command"))
        case .pages(let command):
            var p = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("pages"))
            try p.encode(command, forKey: FoundationValueKey("command"))
        case .compare(let left, let right, let alignment):
            var p = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("compare"))
            try p.encode(left, forKey: FoundationValueKey("left"))
            try p.encode(right, forKey: FoundationValueKey("right"))
            try p.encode(alignment, forKey: FoundationValueKey("alignment"))
        }
    }
}
