import Foundation

/// Bytes already supplied by an explicitly selected resource. No font-name or
/// path lookup, font registration, download or persistent resource authority.
nonisolated struct T033FontResource: Codable, Sendable, Equatable {
    static let maximumBytes = 262_144
    let referenceID: UUID
    let bytes: Data
    init(referenceID: UUID, bytes: Data) throws(OperationError) {
        guard !bytes.isEmpty else { throw OperationError(code: .unsupportedContent) }
        guard bytes.count <= Self.maximumBytes else { throw OperationError(code: .resourceLimit) }
        self.referenceID = referenceID; self.bytes = bytes
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["referenceID", "bytes"])
        try WorkerTransportCodec.refuseNulls(c)
        // Check base64 length before allocating decoded storage.
        let encoded = try c.value(String.self, "bytes")
        guard encoded.utf8.count <= ((Self.maximumBytes + 2) / 3) * 4 else { throw OperationError(code: .resourceLimit) }
        guard let data = Data(base64Encoded: encoded) else { throw OperationError(code: .unsupportedContent) }
        try self.init(referenceID: c.value(UUID.self, "referenceID"), bytes: data)
    }
}

/// Layout box uses unrotated PDF page coordinates. The command origin is the
/// first baseline; frame bounds constrain ALL ink, including ascenders/descenders.
nonisolated struct T033TextOptions: Codable, Sendable, Equatable {
    let font: T033FontResource?
    let frame: PDFRect?
    let acceptedPreview: String?
    let previewOnly: Bool
    init() { font = nil; frame = nil; acceptedPreview = nil; previewOnly = false }
    init(font: T033FontResource?, frame: PDFRect?, acceptedPreview: String? = nil,
         previewOnly: Bool = false) throws(OperationError) {
        if let frame {
            guard [frame.x, frame.y, frame.width, frame.height, frame.x + frame.width, frame.y + frame.height].allSatisfy(\.isFinite),
                  frame.width > 0, frame.height > 0, frame.width <= 14_400, frame.height <= 14_400 else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        if let acceptedPreview {
            guard acceptedPreview.utf8.count == 64,
                  acceptedPreview.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }), !previewOnly else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        self.font = font; self.frame = frame; self.acceptedPreview = acceptedPreview; self.previewOnly = previewOnly
    }
    func reviewing() throws(OperationError) -> Self { try .init(font: font, frame: frame, previewOnly: true) }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["font", "frame", "acceptedPreview", "previewOnly"])
        try WorkerTransportCodec.refuseNulls(c)
        // PDFRect's legacy decoder is not strict: explicitly close this carrier.
        var frame: PDFRect?
        if c.contains(FoundationValueKey("frame")) {
            let r = try c.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("frame"))
            try FoundationValueAdmission.refuseUnknownKeys(r, allowed: ["x", "y", "width", "height"])
            frame = PDFRect(x: try r.value(Double.self, "x"), y: try r.value(Double.self, "y"),
                width: try r.value(Double.self, "width"), height: try r.value(Double.self, "height"))
        }
        try self.init(font: c.optional(T033FontResource.self, "font"), frame: frame,
            acceptedPreview: c.optional(String.self, "acceptedPreview"), previewOnly: c.value(Bool.self, "previewOnly"))
    }
}

/// Core Text's actual substitution/reflow preview, opaque RGBA8 pixels in
/// big-endian premultiplied-last bitmap storage. No native font/line escapes.
nonisolated struct T033TextRaster: Codable, Sendable, Equatable {
    let width: Int; let height: Int; let rgba: Data
    init(width: Int, height: Int, rgba: Data) throws(OperationError) {
        guard (1...128).contains(width), (1...128).contains(height), rgba.count == width*height*4 else {
            throw OperationError(code: .unsupportedContent)
        }; self.width = width; self.height = height; self.rgba = rgba
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["width", "height", "rgba"])
        try WorkerTransportCodec.refuseNulls(c)
        let encoded = try c.value(String.self, "rgba")
        guard encoded.utf8.count <= 87384, let rgba = Data(base64Encoded: encoded) else { throw OperationError(code: .resourceLimit) }
        try self.init(width: c.value(Int.self, "width"), height: c.value(Int.self, "height"), rgba: rgba)
    }
}

/// A recomputed digest binds source bytes/session/revision/page, actual locator,
/// command, font program, layout and measured positions. It is an acknowledgement
/// of a disclosed substitution, never a permission or signing receipt.
nonisolated struct T033TextPreview: Codable, Sendable, Equatable {
    let digest: String
    let requestedFont: String
    let actualFont: String
    let substitutionRequired: Bool
    let glyphCount: Int
    let lineCount: Int
    let raster: T033TextRaster
    init(digest: String, requestedFont: String, actualFont: String, substitutionRequired: Bool,
         glyphCount: Int, lineCount: Int, raster: T033TextRaster) throws(OperationError) {
        guard digest.count == 64, digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              !requestedFont.isEmpty, requestedFont.utf8.count <= 256,
              !actualFont.isEmpty, actualFont.utf8.count <= 256,
              (1...4096).contains(glyphCount), (1...256).contains(lineCount) else {
            throw OperationError(code: .unsupportedContent)
        }
        self.digest = digest; self.requestedFont = requestedFont; self.actualFont = actualFont
        self.substitutionRequired = substitutionRequired; self.glyphCount = glyphCount; self.lineCount = lineCount; self.raster = raster
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["digest", "requestedFont", "actualFont", "substitutionRequired", "glyphCount", "lineCount", "raster"])
        try WorkerTransportCodec.refuseNulls(c)
        try self.init(digest: c.value(String.self, "digest"), requestedFont: c.value(String.self, "requestedFont"),
            actualFont: c.value(String.self, "actualFont"), substitutionRequired: c.value(Bool.self, "substitutionRequired"),
            glyphCount: c.value(Int.self, "glyphCount"), lineCount: c.value(Int.self, "lineCount"), raster: c.value(T033TextRaster.self, "raster"))
    }
}
nonisolated struct T033TextResult: Codable, Sendable, Equatable {
    let elements: [ContentElement]
    let preview: T033TextPreview?
    init(elements: [ContentElement] = [], preview: T033TextPreview? = nil) throws(OperationError) {
        guard elements.count <= 1, elements.allSatisfy({ $0.kind == .text }), elements.isEmpty || preview == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        self.elements = elements; self.preview = preview
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["elements", "preview"])
        try WorkerTransportCodec.refuseNulls(c)
        try self.init(elements: c.value([ContentElement].self, "elements"), preview: c.optional(T033TextPreview.self, "preview"))
    }
}
