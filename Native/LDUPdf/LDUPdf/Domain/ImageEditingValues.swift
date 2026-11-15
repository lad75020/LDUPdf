import Foundation

nonisolated enum ImageArtifactFormat: String, Codable, Sendable { case png, jpeg }

/// Bytes supplied by the parent's operation-local selected-resource read. No path,
/// URL, bookmark or implied file authority. Worker independently decodes/checks
/// signature, dimensions, frames and pixel budget before handing pixels to PDFium.
/// One 256 KiB resource leaves ample room in the existing 1 MiB wire envelope.
nonisolated struct SelectedImageResource: Codable, Sendable, Equatable {
    static let maximumBytes = 256 * 1_024
    static let maximumPixels = 4_194_304
    let resourceID: UUID
    let bytes: Data
    let format: ImageArtifactFormat
    let pixelWidth: Int
    let pixelHeight: Int

    init(resourceID: UUID, bytes: Data, format: ImageArtifactFormat, pixelWidth: Int, pixelHeight: Int) throws(OperationError) {
        guard !bytes.isEmpty else { throw OperationError(code: .unsupportedContent) }
        guard bytes.count <= Self.maximumBytes else { throw OperationError(code: .resourceLimit) }
        guard pixelWidth > 0, pixelHeight > 0 else { throw OperationError(code: .unsupportedContent) }
        let pixels = pixelWidth.multipliedReportingOverflow(by: pixelHeight)
        guard pixelWidth <= 4096, pixelHeight <= 4096, !pixels.overflow, pixels.partialValue <= Self.maximumPixels else {
            throw OperationError(code: .resourceLimit)
        }
        self.resourceID = resourceID; self.bytes = bytes; self.format = format
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["resourceID", "bytes", "format", "pixelWidth", "pixelHeight"])
        try WorkerTransportCodec.refuseNulls(c)
        try self.init(resourceID: c.value(UUID.self,"resourceID"), bytes: c.value(Data.self,"bytes"),
            format: c.value(ImageArtifactFormat.self,"format"), pixelWidth: c.value(Int.self,"pixelWidth"), pixelHeight: c.value(Int.self,"pixelHeight"))
    }
}

/// Metadata for the EXISTING private stage descriptor, whose actual bytes must
/// independently match this receipt. It is neither a PDF revision nor authority
/// to publish. Parent must bind destinationSelectionID to its explicit native
/// Save selection and call its existing no-overwrite publisher. Worker never
/// receives the destination URL. PNG is lossless raw RGB/gray extraction;
/// JPEG retains the original encoded JPEG byte-for-byte, at intrinsic dimensions.
nonisolated struct ImageExtractionArtifact: Codable, Sendable, Equatable {
    let destinationSelectionID: UUID
    let format: ImageArtifactFormat
    let pixelWidth: Int
    let pixelHeight: Int
    let byteCount: Int
    let sha256: String

    init(destinationSelectionID: UUID, format: ImageArtifactFormat, pixelWidth: Int, pixelHeight: Int,
         byteCount: Int, sha256: String) throws(OperationError) {
        let pixels = pixelWidth.multipliedReportingOverflow(by: pixelHeight)
        guard pixelWidth > 0, pixelHeight > 0, byteCount > 0, sha256.utf8.count == 64,
              sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw OperationError(code: .verificationFailed)
        }
        guard pixelWidth <= 4096, pixelHeight <= 4096, !pixels.overflow,
              pixels.partialValue <= SelectedImageResource.maximumPixels,
              byteCount <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .resourceLimit) }
        self.destinationSelectionID = destinationSelectionID; self.format = format
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.byteCount = byteCount; self.sha256 = sha256
    }
    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["destinationSelectionID", "format", "pixelWidth", "pixelHeight", "byteCount", "sha256"])
        try WorkerTransportCodec.refuseNulls(c)
        try self.init(destinationSelectionID: c.value(UUID.self,"destinationSelectionID"), format: c.value(ImageArtifactFormat.self,"format"),
            pixelWidth: c.value(Int.self,"pixelWidth"), pixelHeight: c.value(Int.self,"pixelHeight"),
            byteCount: c.value(Int.self,"byteCount"), sha256: c.value(String.self,"sha256"))
    }
}
