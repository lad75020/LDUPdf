import Foundation

/// Measurements of the actual candidate, correlated to the exact settings and
/// bytes. The receipt for a private descriptor stage belongs to its caller.
nonisolated struct CompressionPreview: Codable, Equatable, Sendable {
    static let maximumPDFBytes = 8 * 1024 * 1024
    static let maximumPages = 256
    static let maximumImageSide = 2048
    static let maximumImageSamples = 1024 * 1024

    enum SizeChange: String, Equatable, Sendable { case smaller, unchanged, larger }

    nonisolated struct PixelSize: Codable, Equatable, Sendable {
        let width: Int
        let height: Int

        var thumbnailSize: Self {
            let side = 160
            let divisor = max(side, max(width, height))
            return Self(width: max(1, width * side / divisor), height: max(1, height * side / divisor))
        }
    }

    nonisolated struct Thumbnail: Codable, Equatable, Sendable {
        let size: PixelSize
        /// Tightly packed 8-bit DeviceGray or DeviceRGB, top row first.
        let samples: Data
    }

    nonisolated struct ImageLoss: Codable, Equatable, Sendable {
        let sourceSize: PixelSize
        let candidateSize: PixelSize
        let channels: Int
        let source: Thumbnail
        let candidate: Thumbnail
        /// Difference in 8-bit sample units after expanding each candidate
        /// sample over its original source bin. This is not a perceptual score.
        let meanAbsoluteSampleError: Double
        let maximumAbsoluteSampleError: Int
        let changedSampleCount: Int
    }

    let request: CompressionRequest
    let sourceSHA256: String
    let candidateSHA256: String
    let sourceBytes: Int
    let candidateBytes: Int
    /// Verified ordered page tree and native page geometry.
    let pageCount: Int
    /// Verified full indirect-object inventory and trailer. In lossy mode the
    /// single image's sample grid is the only permitted content change.
    let objectCount: Int
    let losslesslyReencodedStreams: Int
    let image: ImageLoss?

    var sizeChange: SizeChange {
        if candidateBytes == sourceBytes { return .unchanged }
        return candidateBytes < sourceBytes ? .smaller : .larger
    }

    func validate(for wire: FoundationStageRequest, inspection: FoundationStageInspection,
                  receipt: WorkerStageReceipt) throws {
        let source = inspection.source
        try FoundationValueAdmission.hash(candidateSHA256)
        guard case .compress(let command) = wire.transport.operation.command, command == request,
              request.revisionID == source.revision.revisionID,
              sourceSHA256 == source.revision.contentHash, sourceBytes == source.byteCount,
              (1...Self.maximumPDFBytes).contains(sourceBytes),
              candidateSHA256 == receipt.contentHash, candidateSHA256 == candidateSHA256.lowercased(),
              candidateBytes == receipt.byteCount, receipt.byteCount <= wire.transport.stage.byteLimit,
              (1...Self.maximumPDFBytes).contains(candidateBytes),
              pageCount == inspection.pageCount, (1...Self.maximumPages).contains(pageCount),
              (1...20_000).contains(objectCount), (0...min(pageCount, objectCount)).contains(losslesslyReencodedStreams) else {
            throw OperationError(code: .verificationFailed)
        }
        switch request.settings {
        case .lossless:
            guard image == nil else { throw OperationError(code: .verificationFailed) }
        case .lossy:
            guard let image, pageCount == 1, losslesslyReencodedStreams == 0 else {
                throw OperationError(code: .verificationFailed)
            }
            try image.validate()
        }
    }
}

nonisolated extension CompressionPreview {
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: [
            "request", "sourceSHA256", "candidateSHA256", "sourceBytes", "candidateBytes",
            "pageCount", "objectCount", "losslesslyReencodedStreams", "image"
        ])
        try WorkerTransportCodec.refuseNulls(c)
        self.init(request: try c.value(CompressionRequest.self, "request"),
            sourceSHA256: try c.value(String.self, "sourceSHA256"),
            candidateSHA256: try c.value(String.self, "candidateSHA256"),
            sourceBytes: try c.value(Int.self, "sourceBytes"), candidateBytes: try c.value(Int.self, "candidateBytes"),
            pageCount: try c.value(Int.self, "pageCount"), objectCount: try c.value(Int.self, "objectCount"),
            losslesslyReencodedStreams: try c.value(Int.self, "losslesslyReencodedStreams"),
            image: try c.optional(ImageLoss.self, "image"))
    }
}

nonisolated extension CompressionPreview.PixelSize {
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["width", "height"])
        self.init(width: try c.value(Int.self, "width"), height: try c.value(Int.self, "height"))
    }
}

nonisolated extension CompressionPreview.Thumbnail {
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["size", "samples"])
        self.init(size: try c.value(CompressionPreview.PixelSize.self, "size"), samples: try c.value(Data.self, "samples"))
    }
}

nonisolated extension CompressionPreview.ImageLoss {
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: [
            "sourceSize", "candidateSize", "channels", "source", "candidate",
            "meanAbsoluteSampleError", "maximumAbsoluteSampleError", "changedSampleCount"
        ])
        self.init(sourceSize: try c.value(CompressionPreview.PixelSize.self, "sourceSize"),
            candidateSize: try c.value(CompressionPreview.PixelSize.self, "candidateSize"),
            channels: try c.value(Int.self, "channels"),
            source: try c.value(CompressionPreview.Thumbnail.self, "source"),
            candidate: try c.value(CompressionPreview.Thumbnail.self, "candidate"),
            meanAbsoluteSampleError: try c.value(Double.self, "meanAbsoluteSampleError"),
            maximumAbsoluteSampleError: try c.value(Int.self, "maximumAbsoluteSampleError"),
            changedSampleCount: try c.value(Int.self, "changedSampleCount"))
    }

    fileprivate func validate() throws {
        let sides = 1...CompressionPreview.maximumImageSide
        guard channels == 1 || channels == 3,
              sides.contains(sourceSize.width), sides.contains(sourceSize.height),
              (1...sourceSize.width).contains(candidateSize.width),
              (1...sourceSize.height).contains(candidateSize.height),
              source.size == sourceSize.thumbnailSize, candidate.size == candidateSize.thumbnailSize,
              source.samples.count == source.size.width * source.size.height * channels,
              candidate.samples.count == candidate.size.width * candidate.size.height * channels else {
            throw OperationError(code: .verificationFailed)
        }
        let sampleCount = sourceSize.width * sourceSize.height * channels
        guard sampleCount <= CompressionPreview.maximumImageSamples,
              (0...sampleCount).contains(changedSampleCount),
              (0...255).contains(maximumAbsoluteSampleError),
              (maximumAbsoluteSampleError == 0) == (changedSampleCount == 0),
              meanAbsoluteSampleError.isFinite,
              meanAbsoluteSampleError >= Double(max(0, changedSampleCount - 1) + maximumAbsoluteSampleError) / Double(sampleCount),
              meanAbsoluteSampleError <= Double(changedSampleCount * maximumAbsoluteSampleError) / Double(sampleCount) else {
            throw OperationError(code: .verificationFailed)
        }
    }
}
