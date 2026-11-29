import Foundation

// Strict wire admission for the foundation request graph. Encoding remains the
// existing value-only Codable shape; no unknown execution semantics are ignored.
extension DocumentCommand {
    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: ["extractPages", "inspectSelection", "foundationRoundTrip", "reader", "content", "review", "pages", "compare", "create", "convert", "ocr", "forms", "flatten", "protect", "redact", "sanitize", "batch", "compress", "print"])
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
        case "batch": self = .batch(try container.value(BatchRequest.self, "batch")); return
        case "compress": self = .compress(try container.value(CompressionRequest.self, "compress")); return
        case "print": self = .print(try container.value(PrintRequest.self, "print")); return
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
        case .batch(let value): try c.encode(value, forKey: FoundationValueKey("batch"))
        case .compress(let value): try c.encode(value, forKey: FoundationValueKey("compress"))
        case .print(let value): try c.encode(value, forKey: FoundationValueKey("print"))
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

// The T083 request shape carries no result, credential, destination authority,
// or print handoff fields. All members of each nested record are required.
extension LossyCompressionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["imageQuality", "maximumImageDPI"])
        try self.init(imageQuality: c.value(Double.self, "imageQuality"),
                      maximumImageDPI: c.value(Int.self, "maximumImageDPI"))
    }
}

extension CompressionSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["lossless", "lossy"])
        guard c.allKeys.count == 1, let key = c.allKeys.first else {
            throw OperationError(code: .unsupportedContent)
        }
        if key.stringValue == "lossless" {
            _ = try FoundationValueAdmission.container(c.superDecoder(forKey: key), keys: [])
            self = .lossless
        } else {
            self = .lossy(try c.value(LossyCompressionSettings.self, "lossy"))
        }
    }

    nonisolated func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: FoundationValueKey.self)
        switch self {
        case .lossless:
            _ = c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("lossless"))
        case .lossy(let options):
            try c.encode(options, forKey: FoundationValueKey("lossy"))
        }
    }
}

extension CompressionRequest {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["revisionID", "settings"])
        self.init(revisionID: RevisionID(rawValue: try c.value(FoundationUUIDPayload.self, "revisionID").rawValue),
                  settings: try c.value(CompressionSettings.self, "settings"))
    }
}

extension PrintSettings {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["copies", "paper", "orientation", "pagesPerSheet"])
        try self.init(copies: c.value(Int.self, "copies"), paper: c.value(Paper.self, "paper"),
                      orientation: c.value(Orientation.self, "orientation"),
                      pagesPerSheet: c.value(PagesPerSheet.self, "pagesPerSheet"))
    }
}

extension PrintSelection {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["source", "pageIDs"])
        try self.init(source: c.value(OperationSourceBinding.self, "source"),
                      pageIDs: c.value([FoundationUUIDPayload].self, "pageIDs").map { PageID(rawValue: $0.rawValue) })
    }
}

extension PrintRequest {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["selections", "settings"])
        try self.init(selections: c.value([PrintSelection].self, "selections"),
                      settings: c.value(PrintSettings.self, "settings"))
    }
}

private extension KeyedDecodingContainer where Key == FoundationValueKey {
    nonisolated func batchPages() throws -> [PageID]? {
        guard contains(FoundationValueKey("pageIDs")) else { return nil }
        return try value([FoundationUUIDPayload].self, "pageIDs").map { PageID(rawValue: $0.rawValue) }
    }

    nonisolated func batchRanges() throws -> [[PageID]]? {
        guard contains(FoundationValueKey("ranges")) else { return nil }
        return try value([[FoundationUUIDPayload]].self, "ranges").map { range in
            range.map { PageID(rawValue: $0.rawValue) }
        }
    }
}

private nonisolated struct BatchInputWire: Codable {
    let value: JobInput

    init(_ value: JobInput) {
        self.value = value
    }

    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder,
            keys: ["inputID", "sequence", "source", "outputName", "pageIDs", "ranges"])
        let pages = try c.batchPages()
        let ranges = try c.batchRanges()
        guard pages == nil || ranges == nil else { throw OperationError(code: .unsupportedContent) }
        let selection = pages.map(BatchPageSelection.pages) ?? ranges.map(BatchPageSelection.ranges)
        value = try JobInput(inputID: c.value(UUID.self, "inputID"), sequence: c.value(Int.self, "sequence"),
                             source: c.value(OperationSourceBinding.self, "source"),
                             outputName: c.value(String.self, "outputName"), selection: selection)
    }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: FoundationValueKey.self)
        try c.encode(value.inputID, forKey: FoundationValueKey("inputID"))
        try c.encode(value.sequence, forKey: FoundationValueKey("sequence"))
        try c.encode(value.source, forKey: FoundationValueKey("source"))
        try c.encode(value.outputName, forKey: FoundationValueKey("outputName"))
        switch value.selection {
        case .pages(let ids): try c.encode(ids, forKey: FoundationValueKey("pageIDs"))
        case .ranges(let ranges): try c.encode(ranges, forKey: FoundationValueKey("ranges"))
        case nil: break
        }
    }
}

extension BatchRequest {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["inputs", "operation"])
        try self.init(inputs: c.value([BatchInputWire].self, "inputs").map(\.value),
                      operation: c.value(BatchOperation.self, "operation"))
    }

    nonisolated func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: FoundationValueKey.self)
        try c.encode(inputs.map(BatchInputWire.init), forKey: FoundationValueKey("inputs"))
        try c.encode(operation, forKey: FoundationValueKey("operation"))
    }
}

extension BatchOperation {
    private nonisolated enum Tag: String, CaseIterable {
        case convert, merge, split, insert, move, create, ocr, compress, print, encrypt, decrypt
        case addWatermark, removeWatermark, addBackground, removeBackground
        case addHeader, removeHeader, addFooter, removeFooter, addBates, removeBates, removeSupportedElement
    }

    nonisolated init(from decoder: any Decoder) throws {
        let container = try FoundationValueAdmission.container(decoder, keys: Set(Tag.allCases.map(\.rawValue)))
        guard container.allKeys.count == 1, let key = container.allKeys.first,
              let tag = Tag(rawValue: key.stringValue) else { throw OperationError(code: .unsupportedContent) }
        let payload = try container.superDecoder(forKey: key)
        func fields(_ keys: Set<String>) throws -> KeyedDecodingContainer<FoundationValueKey> {
            try FoundationValueAdmission.container(payload, keys: keys)
        }
        switch tag {
        case .merge, .decrypt:
            _ = try fields([])
            self = tag == .merge ? .merge : .decrypt
        case .compress: self = .compress(try CompressionSettings(from: payload))
        case .print: self = .print(try PrintSettings(from: payload))
        case .convert:
            let c = try fields(["format", "pageIDs"])
            self = .convert(format: try c.value(ConversionFormat.self, "format"), pageIDs: try c.batchPages())
        case .split:
            self = .split(ranges: try fields(["ranges"]).batchRanges())
        case .insert, .move:
            let c = try fields(["pageIDs", "destination", "at"])
            let ids = try c.batchPages()
            let destination = try c.value(OperationSourceBinding.self, "destination")
            let at = try c.value(Int.self, "at")
            self = tag == .insert ? .insert(pageIDs: ids, destination: destination, at: at)
                : .move(pageIDs: ids, destination: destination, at: at)
        case .create:
            self = .create(outputMode: try fields(["outputMode"]).value(CreateMode.self, "outputMode"))
        case .ocr:
            let c = try fields(["mode", "languages", "pageIDs"])
            self = .ocr(mode: try c.value(OCRMode.self, "mode"), languages: try c.value([String].self, "languages"),
                        pageIDs: try c.batchPages())
        case .encrypt:
            let c = try fields(["requireOpeningPassword", "canPrint"])
            self = .encrypt(requireOpeningPassword: try c.value(Bool.self, "requireOpeningPassword"),
                            canPrint: try c.value(Bool.self, "canPrint"))
        case .addWatermark, .addHeader, .addFooter:
            let text = try fields(["text"]).value(String.self, "text")
            switch tag {
            case .addWatermark: self = .addWatermark(text: text)
            case .addHeader: self = .addHeader(text: text)
            default: self = .addFooter(text: text)
            }
        case .addBackground:
            self = .addBackground(sRGB: try fields(["sRGB"]).value([Double].self, "sRGB"))
        case .addBates:
            let c = try fields(["prefix", "start", "digits"])
            self = .addBates(prefix: try c.value(String.self, "prefix"), start: try c.value(Int.self, "start"),
                             digits: try c.value(Int.self, "digits"))
        case .removeWatermark, .removeBackground, .removeHeader, .removeFooter, .removeBates:
            let id = try fields(["elementID"]).value(UUID.self, "elementID")
            switch tag {
            case .removeWatermark: self = .removeWatermark(elementID: id)
            case .removeBackground: self = .removeBackground(elementID: id)
            case .removeHeader: self = .removeHeader(elementID: id)
            case .removeFooter: self = .removeFooter(elementID: id)
            default: self = .removeBates(elementID: id)
            }
        case .removeSupportedElement:
            let c = try fields(["kind", "elementID"])
            self = .removeSupportedElement(kind: try c.value(RemovableElement.self, "kind"),
                                           elementID: try c.value(UUID.self, "elementID"))
        }
        try validate()
    }

    nonisolated func encode(to encoder: any Encoder) throws {
        try validate()
        var container = encoder.container(keyedBy: FoundationValueKey.self)
        func record(_ tag: Tag) -> KeyedEncodingContainer<FoundationValueKey> {
            container.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey(tag.rawValue))
        }
        switch self {
        case .compress(let settings):
            try container.encode(settings, forKey: FoundationValueKey(Tag.compress.rawValue))
        case .print(let settings):
            try container.encode(settings, forKey: FoundationValueKey(Tag.print.rawValue))
        case .merge: _ = record(.merge)
        case .decrypt: _ = record(.decrypt)
        case .convert(let format, let ids):
            var c = record(.convert)
            try c.encode(format, forKey: FoundationValueKey("format"))
            try c.encodeIfPresent(ids, forKey: FoundationValueKey("pageIDs"))
        case .split(let ranges):
            var c = record(.split)
            try c.encodeIfPresent(ranges, forKey: FoundationValueKey("ranges"))
        case .insert(let ids, let destination, let at), .move(let ids, let destination, let at):
            let tag: Tag
            if case .insert = self { tag = .insert } else { tag = .move }
            var c = record(tag)
            try c.encodeIfPresent(ids, forKey: FoundationValueKey("pageIDs"))
            try c.encode(destination, forKey: FoundationValueKey("destination"))
            try c.encode(at, forKey: FoundationValueKey("at"))
        case .create(let mode):
            var c = record(.create)
            try c.encode(mode, forKey: FoundationValueKey("outputMode"))
        case .ocr(let mode, let languages, let ids):
            var c = record(.ocr)
            try c.encode(mode, forKey: FoundationValueKey("mode"))
            try c.encode(languages, forKey: FoundationValueKey("languages"))
            try c.encodeIfPresent(ids, forKey: FoundationValueKey("pageIDs"))
        case .encrypt(let openingPassword, let canPrint):
            var c = record(.encrypt)
            try c.encode(openingPassword, forKey: FoundationValueKey("requireOpeningPassword"))
            try c.encode(canPrint, forKey: FoundationValueKey("canPrint"))
        case .addWatermark(let text):
            var c = record(.addWatermark)
            try c.encode(text, forKey: FoundationValueKey("text"))
        case .addBackground(let channels):
            var c = record(.addBackground)
            try c.encode(channels, forKey: FoundationValueKey("sRGB"))
        case .addHeader(let text):
            var c = record(.addHeader)
            try c.encode(text, forKey: FoundationValueKey("text"))
        case .addFooter(let text):
            var c = record(.addFooter)
            try c.encode(text, forKey: FoundationValueKey("text"))
        case .addBates(let prefix, let start, let digits):
            var c = record(.addBates)
            try c.encode(prefix, forKey: FoundationValueKey("prefix"))
            try c.encode(start, forKey: FoundationValueKey("start"))
            try c.encode(digits, forKey: FoundationValueKey("digits"))
        case .removeWatermark(let id):
            var c = record(.removeWatermark)
            try c.encode(id, forKey: FoundationValueKey("elementID"))
        case .removeBackground(let id):
            var c = record(.removeBackground)
            try c.encode(id, forKey: FoundationValueKey("elementID"))
        case .removeHeader(let id):
            var c = record(.removeHeader)
            try c.encode(id, forKey: FoundationValueKey("elementID"))
        case .removeFooter(let id):
            var c = record(.removeFooter)
            try c.encode(id, forKey: FoundationValueKey("elementID"))
        case .removeBates(let id):
            var c = record(.removeBates)
            try c.encode(id, forKey: FoundationValueKey("elementID"))
        case .removeSupportedElement(let kind, let id):
            var c = record(.removeSupportedElement)
            try c.encode(kind, forKey: FoundationValueKey("kind"))
            try c.encode(id, forKey: FoundationValueKey("elementID"))
        }
    }
}
