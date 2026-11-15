import Foundation

/// T020 worker-local values. These are neither an XPC schema nor T021 consent.
nonisolated struct RuntimeRasterBinding: Sendable, Equatable {
    var operationID: UUID
    var baseRevisionID: UUID
    /// Exactly 32 SHA-256 bytes; supplied by the already validated operation.
    var baseSHA256: Data
}

nonisolated struct RuntimeRasterGeometry: Sendable, Equatable {
    /// PDF points; profile v1 has origin (0,0), equal media/crop boxes, rotation 0.
    var widthPoints: Double
    var heightPoints: Double
}

nonisolated struct RuntimeRasterRGB8: Sendable, Equatable {
    var red: UInt8
    var green: UInt8
    var blue: UInt8
}

nonisolated struct RuntimeRasterMask: Sendable, Equatable {
    /// Half-open pixel bounds in top-left row order, INCLUDING the safety margin.
    /// T021 must derive these from the reviewed regions; T020 checks every pixel.
    var x: Int
    var y: Int
    var width: Int
    var height: Int
    var fill: RuntimeRasterRGB8
}

nonisolated struct RuntimeRasterPageExpectation: Sendable, Equatable {
    var pageID: UUID
    var geometry: RuntimeRasterGeometry
    var pixelWidth: Int
    var pixelHeight: Int
    /// Independent, sanitized opaque RGB8 PNG oracle, never copied into the PDF.
    /// ImageIO decoding is mandatory; hashing the PNG file is not pixel validation.
    var sanitizedPNG: Data
    /// SHA-256 of tightly packed top-left RGB8 rows, with no padding or alpha.
    var sanitizedPixelSHA256: Data
    var masks: [RuntimeRasterMask]
}

nonisolated struct RuntimeRasterManifest: Sendable, Equatable {
    var binding: RuntimeRasterBinding
    /// Complete document order, including pages with no redaction marks.
    var pages: [RuntimeRasterPageExpectation]
}

/// Callers may LOWER limits only. verify must reject invalid/raised limits.
/// Limits cover BOTH untrusted PDF bytes and the independent PNG expectations.
nonisolated struct RuntimeRasterLimits: Sendable, Equatable {
    var maximumPDFBytes = 32 * 1024 * 1024
    var maximumPages = 64
    var maximumObjects = 194 // 2 + 3 * maximumPages; no optional/unused objects.
    var maximumDimension = 8_192
    var maximumPixelsPerPage = 8_000_000
    var maximumTotalPixels = 10_000_000
    var maximumStreamBytes = 24_000_000
    var maximumPNGBytesPerPage = 32 * 1024 * 1024
    var maximumTotalPNGBytes = 32 * 1024 * 1024
    var maximumDecodedBytesPerPage = 96 * 1024 * 1024
    var maximumContentBytes = 256
    var maximumTokenBytes = 32
    var maximumNestingDepth = 8
    var maximumMasksPerPage = 256
    var maximumPointExtent = 14_400

    static let hardMaximum = RuntimeRasterLimits()
}

/// Stable, content-free errors. The enclosing worker will map these to its
/// existing operation vocabulary; this package does not modify that boundary.
nonisolated enum RuntimeRasterVerificationError: String, Error, Sendable, Equatable {
    case notImplemented
    case invalidLimits
    case invalidManifest
    case bindingMismatch
    case resourceLimit
    case invalidPDF
    case xrefMismatch
    case unaccountedBytes
    case unexpectedObject
    case unsupportedStructure
    case unsupportedFilter
    case contentMismatch
    case geometryMismatch
    case pageCountMismatch
    case imageDecodeFailed
    case pixelHashMismatch
    case maskMismatch
    case renderMismatch
}

nonisolated struct RuntimeRasterPageVerification: Sendable, Equatable {
    var pageID: UUID
    var geometry: RuntimeRasterGeometry
    var pixelWidth: Int
    var pixelHeight: Int
    var decodedPixelSHA256: Data
    var coreGraphicsRenderSHA256: Data
    var pdfKitRenderSHA256: Data
}

/// Evidence about these exact in-memory bytes, NOT permission to publish them.
/// No parser/framework object, destination, filesystem authority or consent.
nonisolated struct RuntimeRasterVerification: Sendable, Equatable {
    var binding: RuntimeRasterBinding
    var pdfSHA256: Data
    var byteCount: Int
    var accountedByteCount: Int
    var objectCount: Int
    var pages: [RuntimeRasterPageVerification]
}
