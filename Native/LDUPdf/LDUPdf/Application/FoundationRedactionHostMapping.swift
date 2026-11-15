import CoreGraphics
import Foundation

#if DEBUG
/// Called off-thread on ACTUAL descriptor readback before Candidate construction.
/// Source rendering and native verifier remain exclusively in the signed worker.
nonisolated enum FoundationRedactionHostMapping {
    static func verify(original: Data, stage: Data, request: FoundationStageRequest,
                       reply: FoundationStageReply, review: FoundationRedactionReview,
                       consent: FoundationRedactionConsent) throws {
        try Task.checkCancellation()
        try request.validate(); try reply.validate(for: request)
        guard request.phase == .redactionApply, let payload = request.redaction,
              payload.review == review, payload.consent == consent, review.request == payload.request,
              reply.redactionReview == review, reply.error == nil,
              let receipt = reply.stage, let verification = reply.redactionVerification,
              !original.isEmpty, original.count <= 16 * 1024 * 1024,
              !stage.isEmpty, stage.count <= WorkerTransportCodec.maximumWireBytes,
              original.count == request.transport.sources[0].byteCount,
              FoundationStageHostIO.hash(original) == request.transport.sources[0].revision.contentHash,
              FoundationStageHostIO.hash(stage) == receipt.contentHash, Int64(stage.count) == receipt.byteCount else {
            throw OperationError(code: .verificationFailed)
        }
        // Derive authority afresh from the admitted operation/source/whole manifest.
        let independent = try FoundationRedactionWire.expected(for: request,
            regions: payload.request.regions, render: payload.request.render)
        guard review.request == independent, verification.binding == independent.binding else {
            throw OperationError(code: .verificationFailed)
        }
        try consent.validate(review: review)
        try verification.validate(review: review, receipt: receipt)
        try sourceGeometry(original, review: review)
        try FoundationRedactionReadback.verify(stage, review: review)
        try Task.checkCancellation()
    }

    /// No arbitrary-source raster decode. Only bounded raw native geometry is read,
    /// after source authentication and the signed worker's original-source gates.
    private static func sourceGeometry(_ original: Data, review: FoundationRedactionReview) throws {
        try autoreleasepool {
            try Task.checkCancellation()
            guard let provider = CGDataProvider(data: original as CFData),
                  let document = CGPDFDocument(provider), !document.isEncrypted,
                  document.numberOfPages == review.request.pageIDs.count else { throw refused() }
            for index in review.pages.indices {
                try Task.checkCancellation()
                guard let page = document.page(at: index + 1), let raw = page.dictionary,
                      let mediaValue = try inherited("MediaBox", from: raw) else { throw refused() }
                let media = try box(mediaValue)
                let crop = try inherited("CropBox", from: raw).map { try box($0) } ?? media
                guard crop.x >= media.x, crop.y >= media.y,
                      crop.width <= media.width, crop.height <= media.height,
                      crop.x - media.x <= media.width - crop.width,
                      crop.y - media.y <= media.height - crop.height else { throw refused() }
                var rotation = 0
                if let value = try inherited("Rotate", from: raw) {
                    var n: CGPDFInteger = 0
                    guard CGPDFObjectGetType(value) == .integer,
                          CGPDFObjectGetValue(value, .integer, &n), [0,90,180,270].contains(n) else { throw refused() }
                    rotation = Int(n)
                }
                if let value = try inherited("UserUnit", from: raw) {
                    guard try number(value) == 1 else { throw refused() }
                }
                let swapped = rotation == 90 || rotation == 270
                let width = swapped ? crop.height : crop.width, height = swapped ? crop.width : crop.height
                let expected = FoundationRedactionGeometry(pageID: review.request.pageIDs[index],
                    mediaBox: media, cropBox: crop, clockwiseRotation: rotation, widthPoints: width, heightPoints: height)
                let p = review.pages[index]
                guard review.geometry[index] == expected,
                      p.widthPoints == width, p.heightPoints == height,
                      page.rotationAngle == Int32(rotation),
                      page.getBoxRect(.mediaBox) == CGRect(x: media.x, y: media.y, width: media.width, height: media.height),
                      page.getBoxRect(.cropBox) == CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height) else { throw refused() }
                let scale = review.request.render.dpi / 72
                let pixelWidth = Int(width * scale), pixelHeight = Int(height * scale)
                guard p.pixelWidth == pixelWidth, p.pixelHeight == pixelHeight else { throw refused() }
                let margin = review.request.render.edgeMarginPixels
                let masks: [FoundationRedactionMask] = try review.request.regions.filter { $0.pageID == p.pageID }.map {
                    let r = $0.rect
                    guard r.x <= width, r.y <= height, r.width <= width - r.x, r.height <= height - r.y else { throw refused() }
                    let left = max(0, Int(floor(r.x * scale)) - margin)
                    let top = max(0, Int(floor(r.y * scale)) - margin)
                    let right = min(pixelWidth, Int(ceil((r.x + r.width) * scale)) + margin)
                    let bottom = min(pixelHeight, Int(ceil((r.y + r.height) * scale)) + margin)
                    return .init(x: left, y: top, width: right - left, height: bottom - top, fill: review.request.render.fill)
                }
                guard p.masks == masks else { throw refused() }
            }
        }
    }

    private static func inherited(_ key: String, from page: CGPDFDictionaryRef) throws -> CGPDFObjectRef? {
        var current = page
        for _ in 0..<16 {
            try Task.checkCancellation()
            var value: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(current, key, &value) {
                guard let value else { throw refused() }
                return value
            }
            var parent: CGPDFObjectRef?
            guard CGPDFDictionaryGetObject(current, "Parent", &parent) else { return nil }
            var dictionary: CGPDFDictionaryRef?
            guard let parent, CGPDFObjectGetValue(parent, .dictionary, &dictionary), let dictionary else { throw refused() }
            current = dictionary
        }
        throw refused()
    }
    private static func box(_ object: CGPDFObjectRef) throws -> FoundationRedactionRect {
        var array: CGPDFArrayRef?
        guard CGPDFObjectGetValue(object, .array, &array), let array,
              CGPDFArrayGetCount(array) == 4 else { throw refused() }
        var coordinates: [Double] = []
        for index in 0..<4 {
            var object: CGPDFObjectRef?
            guard CGPDFArrayGetObject(array, index, &object), let object else { throw refused() }
            let value = try number(object)
            guard value.rounded(.towardZero) == value, abs(value) <= 1_000_000 else { throw refused() }
            coordinates.append(value)
        }
        let rect = FoundationRedactionRect(x: coordinates[0], y: coordinates[1],
            width: coordinates[2] - coordinates[0], height: coordinates[3] - coordinates[1])
        try rect.validate()
        return rect
    }
    private static func number(_ object: CGPDFObjectRef) throws -> Double {
        switch CGPDFObjectGetType(object) {
        case .integer:
            var value: CGPDFInteger = 0
            guard CGPDFObjectGetValue(object, .integer, &value) else { throw refused() }
            return Double(value)
        case .real:
            var value: CGPDFReal = 0
            guard CGPDFObjectGetValue(object, .real, &value), value.isFinite else { throw refused() }
            return Double(value)
        default: throw refused()
        }
    }
    private static func refused() -> OperationError { OperationError(code: .verificationFailed) }
}
#endif