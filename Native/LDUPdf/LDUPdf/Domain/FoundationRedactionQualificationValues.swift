import CryptoKit
import Foundation

#if DEBUG
// T021 qualification-only wire values. No native leaf imports or final US7 schema.
nonisolated enum FoundationRedactionLoss: String, Codable, CaseIterable, Sendable, Hashable {
    case searchableText, vectorEditability, forms, links, metadata
    case annotations, attachments, hiddenLayers, thumbnails, previousRevisions
    case privateOriginalsAndBackupsRemainUnsanitized
}
nonisolated enum FoundationRedactionPolicy: String, Codable, Sendable {
    case coreGraphicsCropRGB8V1
}
nonisolated struct FoundationRedactionBinding: Codable, Sendable, Equatable {
    var operationID: UUID
    var baseRevisionID: UUID
    var baseSHA256: Data
}
nonisolated struct FoundationRedactionRect: Codable, Sendable, Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
}
nonisolated struct FoundationRedactionRGB: Codable, Sendable, Equatable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8
}
nonisolated struct FoundationRedactionRegion: Codable, Sendable, Equatable {
    var pageID: UUID
    var rect: FoundationRedactionRect
}
nonisolated struct FoundationRedactionRender: Codable, Sendable, Equatable {
    var policy: FoundationRedactionPolicy
    var dpi: Double
    var background: FoundationRedactionRGB
    var fill: FoundationRedactionRGB
    var edgeMarginPixels: Int
}
nonisolated struct FoundationRedactionRequest: Codable, Sendable, Equatable {
    var schemaVersion: Int
    var binding: FoundationRedactionBinding
    var pageIDs: [UUID]
    var regions: [FoundationRedactionRegion]
    var render: FoundationRedactionRender
}
nonisolated struct FoundationRedactionGeometry: Codable, Sendable, Equatable {
    var pageID: UUID
    var mediaBox: FoundationRedactionRect
    var cropBox: FoundationRedactionRect
    var clockwiseRotation: Int
    var widthPoints: Double
    var heightPoints: Double
}
nonisolated struct FoundationRedactionMask: Codable, Sendable, Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
    var fill: FoundationRedactionRGB
}
nonisolated struct FoundationRedactionPage: Codable, Sendable, Equatable {
    var pageID: UUID
    var widthPoints: Double
    var heightPoints: Double
    var pixelWidth: Int
    var pixelHeight: Int
    var sanitizedPNG: Data
    var sanitizedPixelSHA256: Data
    var masks: [FoundationRedactionMask]
}
nonisolated struct FoundationRedactionReview: Codable, Sendable, Equatable {
    var request: FoundationRedactionRequest
    var geometry: [FoundationRedactionGeometry]
    var pages: [FoundationRedactionPage]
    var losses: [FoundationRedactionLoss]
}
nonisolated struct FoundationRedactionConsent: Codable, Sendable, Equatable {
    var reviewedSHA256: Data
    var acknowledgedLosses: [FoundationRedactionLoss]
}
nonisolated struct FoundationRedactionPayload: Codable, Sendable, Equatable {
    var request: FoundationRedactionRequest
    var review: FoundationRedactionReview?
    var consent: FoundationRedactionConsent?
}
nonisolated struct FoundationRedactionPageVerification: Codable, Sendable, Equatable {
    var pageID: UUID
    var widthPoints: Double
    var heightPoints: Double
    var pixelWidth: Int
    var pixelHeight: Int
    var decodedPixelSHA256: Data
    var coreGraphicsRenderSHA256: Data
    var pdfKitRenderSHA256: Data
}
nonisolated struct FoundationRedactionVerification: Codable, Sendable, Equatable {
    var binding: FoundationRedactionBinding
    var pdfSHA256: Data
    var byteCount: Int
    var accountedByteCount: Int
    var objectCount: Int
    var pages: [FoundationRedactionPageVerification]
}

nonisolated enum FoundationRedactionWire {
    // Base64 overhead and the complete request/reply still consume the unchanged 1 MiB cap.
    static let maximumPNGBytes = 384 * 1024
    static let render72 = FoundationRedactionRender(policy: .coreGraphicsCropRGB8V1, dpi: 72,
        background: .init(red: 255, green: 255, blue: 255), fill: .init(red: 0, green: 0, blue: 0), edgeMarginPixels: 2)
    static let losses = FoundationRedactionLoss.allCases.sorted { $0.rawValue < $1.rawValue }
    static func digest(_ review: FoundationRedactionReview) throws -> Data {
        try review.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(review)
        guard bytes.count <= WorkerTransportCodec.maximumWireBytes else { throw OperationError(code: .resourceLimit) }
        return Data(SHA256.hash(data: bytes))
    }
    static func hashBytes(_ hex: String) throws -> Data {
        try FoundationValueAdmission.hash(hex)
        let chars = Array(hex.utf8)
        func nibble(_ c: UInt8) -> UInt8 { c <= 57 ? c - 48 : (c & 0xdf) - 55 }
        return Data(stride(from: 0, to: 64, by: 2).map { nibble(chars[$0]) * 16 + nibble(chars[$0 + 1]) })
    }
    static func expected(for stage: FoundationStageRequest, regions: [FoundationRedactionRegion],
                         render: FoundationRedactionRender) throws -> FoundationRedactionRequest {
        // Authority comes from the admitted operation, selected descriptor and COMPLETE manifest.
        guard let source = stage.transport.sources.first,
              source.revision.revisionID == stage.transport.operation.expectedRevisionID,
              source.identity.contentHash == source.revision.contentHash else { throw OperationError(code: .sourceChanged) }
        let result = FoundationRedactionRequest(schemaVersion: 1,
            binding: .init(operationID: stage.transport.operation.operationID,
                baseRevisionID: source.revision.revisionID.rawValue, baseSHA256: try hashBytes(source.revision.contentHash)),
            pageIDs: stage.manifest.pageIDs.map(\.rawValue), regions: regions, render: render)
        try result.validate(); return result
    }
    static func bounded<T: Encodable>(_ value: T) throws -> Data {
        if let request = value as? FoundationStageRequest { try request.validate() }
        if let reply = value as? FoundationStageReply { try reply.redactionReview?.validate() }
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= WorkerTransportCodec.maximumWireBytes else { throw OperationError(code: .resourceLimit) }
        return bytes
    }
}
extension FoundationRedactionRect {
    nonisolated func validate() throws {
        guard [x, y, width, height, x + width, y + height].allSatisfy(\.isFinite),
              width > 0, height > 0, abs(x) <= 14_400, abs(y) <= 14_400,
              width <= 1_440, height <= 1_440 else { throw OperationError(code: .unsupportedContent) }
    }
}
extension FoundationRedactionRequest {
    nonisolated func validate() throws {
        guard schemaVersion == 1 else { throw OperationError(code: .unsupportedFormat) }
        guard binding.baseSHA256.count == 32, !pageIDs.isEmpty, pageIDs.count <= 8,
              Set(pageIDs).count == pageIDs.count, !regions.isEmpty, regions.count <= 256 else {
            throw OperationError(code: .resourceLimit)
        }
        guard [72.0, 144.0].contains(render.dpi), (1...16).contains(render.edgeMarginPixels),
              render.background == FoundationRedactionRGB(red: 255, green: 255, blue: 255),
              render.fill == FoundationRedactionRGB(red: 0, green: 0, blue: 0) else { throw OperationError(code: .unsupportedContent) }
        for region in regions {
            try region.rect.validate()
            guard pageIDs.contains(region.pageID), region.rect.x >= 0, region.rect.y >= 0 else {
                throw OperationError(code: .unsupportedContent)
            }
        }
    }
}
extension FoundationRedactionReview {
    nonisolated func validate() throws {
        try request.validate()
        guard geometry.map(\.pageID) == request.pageIDs, pages.map(\.pageID) == request.pageIDs,
              losses == FoundationRedactionWire.losses else { throw OperationError(code: .verificationFailed) }
        var pngBytes = 0, pixels = 0, maskCount = 0
        for (g, p) in zip(geometry, pages) {
            try g.mediaBox.validate(); try g.cropBox.validate()
            guard [0, 90, 180, 270].contains(g.clockwiseRotation),
                  [p.widthPoints, p.heightPoints, g.widthPoints, g.heightPoints].allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 1_440 }),
                  p.widthPoints == g.widthPoints, p.heightPoints == g.heightPoints,
                  (1...2_880).contains(p.pixelWidth), (1...2_880).contains(p.pixelHeight),
                  Double(p.pixelWidth) == ceil(p.widthPoints * request.render.dpi / 72),
                  Double(p.pixelHeight) == ceil(p.heightPoints * request.render.dpi / 72),
                  p.pixelWidth * p.pixelHeight <= 1_000_000,
                  !p.sanitizedPNG.isEmpty, p.sanitizedPixelSHA256.count == 32,
                  p.masks.count <= 256 else { throw OperationError(code: .verificationFailed) }
            guard p.sanitizedPNG.count <= FoundationRedactionWire.maximumPNGBytes - pngBytes else { throw OperationError(code: .resourceLimit) }
            pngBytes += p.sanitizedPNG.count; pixels += p.pixelWidth * p.pixelHeight; maskCount += p.masks.count
            for m in p.masks {
                guard m.x >= 0, m.y >= 0, m.width > 0, m.height > 0,
                      m.x <= p.pixelWidth, m.y <= p.pixelHeight,
                      m.width <= p.pixelWidth - m.x, m.height <= p.pixelHeight - m.y,
                      m.fill == request.render.fill else { throw OperationError(code: .verificationFailed) }
            }
        }
        guard pixels <= 2_000_000, maskCount <= 256 else { throw OperationError(code: .resourceLimit) }
    }
}
extension FoundationRedactionConsent {
    nonisolated func validate(review: FoundationRedactionReview) throws {
        guard reviewedSHA256.count == 32, reviewedSHA256 == (try FoundationRedactionWire.digest(review)),
              acknowledgedLosses == review.losses else { throw OperationError(code: .fidelityRequiresReview) }
    }
}
extension FoundationRedactionPayload {
    nonisolated func validate(for stage: FoundationStageRequest) throws {
        try request.validate()
        guard request == (try FoundationRedactionWire.expected(for: stage, regions: request.regions, render: request.render)),
              stage.consent == nil else { throw OperationError(code: .revisionConflict) }
        if stage.phase == .redactionPrepare {
            guard review == nil, consent == nil else { throw OperationError(code: .unsupportedContent) }
        } else {
            guard stage.phase == .redactionApply else { throw OperationError(code: .unsupportedContent) }
            if let review {
                try review.validate()
                guard review.request == request else { throw OperationError(code: .verificationFailed) }
            }
            // Missing/mismatched loss consent is a worker policy refusal, never authority.
        }
    }
}
extension FoundationRedactionVerification {
    nonisolated func validate(review: FoundationRedactionReview, receipt: WorkerStageReceipt) throws {
        try review.validate()
        guard binding == review.request.binding, pdfSHA256 == (try FoundationRedactionWire.hashBytes(receipt.contentHash)),
              byteCount == receipt.byteCount, accountedByteCount == byteCount,
              objectCount == 2 + 3 * review.pages.count, pages.count == review.pages.count else {
            throw OperationError(code: .verificationFailed)
        }
        for (a, b) in zip(pages, review.pages) {
            guard a.pageID == b.pageID, a.widthPoints == b.widthPoints, a.heightPoints == b.heightPoints,
                  a.pixelWidth == b.pixelWidth, a.pixelHeight == b.pixelHeight,
                  a.decodedPixelSHA256 == b.sanitizedPixelSHA256,
                  a.coreGraphicsRenderSHA256 == b.sanitizedPixelSHA256,
                  a.pdfKitRenderSHA256 == b.sanitizedPixelSHA256 else { throw OperationError(code: .verificationFailed) }
        }
    }
}
extension FoundationRedactionBinding {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["operationID", "baseRevisionID", "baseSHA256"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(operationID: try c.value(UUID.self, "operationID"),
            baseRevisionID: try c.value(UUID.self, "baseRevisionID"),
            baseSHA256: try c.value(Data.self, "baseSHA256"))
    }
}
extension FoundationRedactionRect {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["x", "y", "width", "height"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(x: try c.value(Double.self, "x"),
            y: try c.value(Double.self, "y"),
            width: try c.value(Double.self, "width"),
            height: try c.value(Double.self, "height"))
    }
}
extension FoundationRedactionRGB {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["red", "green", "blue"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(red: try c.value(UInt8.self, "red"),
            green: try c.value(UInt8.self, "green"),
            blue: try c.value(UInt8.self, "blue"))
    }
}
extension FoundationRedactionRegion {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["pageID", "rect"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(pageID: try c.value(UUID.self, "pageID"),
            rect: try c.value(FoundationRedactionRect.self, "rect"))
    }
}
extension FoundationRedactionRender {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["policy", "dpi", "background", "fill", "edgeMarginPixels"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(policy: try c.value(FoundationRedactionPolicy.self, "policy"),
            dpi: try c.value(Double.self, "dpi"),
            background: try c.value(FoundationRedactionRGB.self, "background"),
            fill: try c.value(FoundationRedactionRGB.self, "fill"),
            edgeMarginPixels: try c.value(Int.self, "edgeMarginPixels"))
    }
}
extension FoundationRedactionRequest {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["schemaVersion", "binding", "pageIDs", "regions", "render"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(schemaVersion: try c.value(Int.self, "schemaVersion"),
            binding: try c.value(FoundationRedactionBinding.self, "binding"),
            pageIDs: try c.value([UUID].self, "pageIDs"),
            regions: try c.value([FoundationRedactionRegion].self, "regions"),
            render: try c.value(FoundationRedactionRender.self, "render"))
    }
}
extension FoundationRedactionGeometry {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["pageID", "mediaBox", "cropBox", "clockwiseRotation", "widthPoints", "heightPoints"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(pageID: try c.value(UUID.self, "pageID"),
            mediaBox: try c.value(FoundationRedactionRect.self, "mediaBox"),
            cropBox: try c.value(FoundationRedactionRect.self, "cropBox"),
            clockwiseRotation: try c.value(Int.self, "clockwiseRotation"),
            widthPoints: try c.value(Double.self, "widthPoints"),
            heightPoints: try c.value(Double.self, "heightPoints"))
    }
}
extension FoundationRedactionMask {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["x", "y", "width", "height", "fill"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(x: try c.value(Int.self, "x"),
            y: try c.value(Int.self, "y"),
            width: try c.value(Int.self, "width"),
            height: try c.value(Int.self, "height"),
            fill: try c.value(FoundationRedactionRGB.self, "fill"))
    }
}
extension FoundationRedactionPage {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["pageID", "widthPoints", "heightPoints", "pixelWidth", "pixelHeight", "sanitizedPNG", "sanitizedPixelSHA256", "masks"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(pageID: try c.value(UUID.self, "pageID"),
            widthPoints: try c.value(Double.self, "widthPoints"),
            heightPoints: try c.value(Double.self, "heightPoints"),
            pixelWidth: try c.value(Int.self, "pixelWidth"),
            pixelHeight: try c.value(Int.self, "pixelHeight"),
            sanitizedPNG: try c.value(Data.self, "sanitizedPNG"),
            sanitizedPixelSHA256: try c.value(Data.self, "sanitizedPixelSHA256"),
            masks: try c.value([FoundationRedactionMask].self, "masks"))
    }
}
extension FoundationRedactionReview {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["request", "geometry", "pages", "losses"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(request: try c.value(FoundationRedactionRequest.self, "request"),
            geometry: try c.value([FoundationRedactionGeometry].self, "geometry"),
            pages: try c.value([FoundationRedactionPage].self, "pages"),
            losses: try c.value([FoundationRedactionLoss].self, "losses"))
    }
}
extension FoundationRedactionConsent {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["reviewedSHA256", "acknowledgedLosses"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(reviewedSHA256: try c.value(Data.self, "reviewedSHA256"),
            acknowledgedLosses: try c.value([FoundationRedactionLoss].self, "acknowledgedLosses"))
    }
}
extension FoundationRedactionPayload {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["request", "review", "consent"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(request: try c.value(FoundationRedactionRequest.self, "request"),
            review: try c.optional(FoundationRedactionReview.self, "review"),
            consent: try c.optional(FoundationRedactionConsent.self, "consent"))
    }
}
extension FoundationRedactionPageVerification {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["pageID", "widthPoints", "heightPoints", "pixelWidth", "pixelHeight", "decodedPixelSHA256", "coreGraphicsRenderSHA256", "pdfKitRenderSHA256"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(pageID: try c.value(UUID.self, "pageID"),
            widthPoints: try c.value(Double.self, "widthPoints"),
            heightPoints: try c.value(Double.self, "heightPoints"),
            pixelWidth: try c.value(Int.self, "pixelWidth"),
            pixelHeight: try c.value(Int.self, "pixelHeight"),
            decodedPixelSHA256: try c.value(Data.self, "decodedPixelSHA256"),
            coreGraphicsRenderSHA256: try c.value(Data.self, "coreGraphicsRenderSHA256"),
            pdfKitRenderSHA256: try c.value(Data.self, "pdfKitRenderSHA256"))
    }
}
extension FoundationRedactionVerification {
    nonisolated init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["binding", "pdfSHA256", "byteCount", "accountedByteCount", "objectCount", "pages"])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(binding: try c.value(FoundationRedactionBinding.self, "binding"),
            pdfSHA256: try c.value(Data.self, "pdfSHA256"),
            byteCount: try c.value(Int.self, "byteCount"),
            accountedByteCount: try c.value(Int.self, "accountedByteCount"),
            objectCount: try c.value(Int.self, "objectCount"),
            pages: try c.value([FoundationRedactionPageVerification].self, "pages"))
    }
}
#endif