import Foundation
import CryptoKit

/// Worker-only, synchronous verification of profile-v1 generated raster bytes.
/// No framework object, filesystem authority or publication permission escapes.
nonisolated enum RuntimeOutputVerifier {
    static func verify(
        _ pdf: Data,
        manifest: RuntimeRasterManifest,
        expectedBinding: RuntimeRasterBinding,
        limits: RuntimeRasterLimits = .hardMaximum,
        safePoint: () throws -> Void
    ) throws -> RuntimeRasterVerification {
        try verifyBytes(pdf, manifest: manifest, expectedBinding: expectedBinding,
            limits: limits, safePoint: safePoint) { bytes, pages in
            try RuntimeRasterNative.verify(pdf: pdf, bytes: bytes, pages: pages,
                expectations: manifest.pages, limits: limits, safePoint: safePoint)
        }
    }

    #if DEBUG
    /// Per-call qualification only. The ordinary entry point cannot receive hooks.
    /// All bounds, scanning and native work share the same implementation below.
    static func verify(
        _ pdf: Data,
        manifest: RuntimeRasterManifest,
        expectedBinding: RuntimeRasterBinding,
        limits: RuntimeRasterLimits = .hardMaximum,
        safePoint: () throws -> Void,
        observe: (RuntimeRasterNativeStage, Int) -> Void,
        perturb: (RuntimeRasterNativeStage, Int) -> Bool
    ) throws -> RuntimeRasterVerification {
        try verifyBytes(pdf, manifest: manifest, expectedBinding: expectedBinding,
            limits: limits, safePoint: safePoint) { bytes, pages in
            try RuntimeRasterNative.verify(pdf: pdf, bytes: bytes, pages: pages,
                expectations: manifest.pages, limits: limits, safePoint: safePoint,
                observe: observe, perturb: perturb)
        }
    }
    #endif

    private static func verifyBytes(
        _ pdf: Data,
        manifest: RuntimeRasterManifest,
        expectedBinding: RuntimeRasterBinding,
        limits: RuntimeRasterLimits,
        safePoint: () throws -> Void,
        verifyPages: (UnsafeRawBufferPointer, [RuntimeRasterPDFPage]) throws -> [RuntimeRasterPageVerification]
    ) throws -> RuntimeRasterVerification {
        try safePoint()
        try RuntimeRasterWork.validateLimits(limits)
        // Syntax and hard bounds precede binding and caller-lowered bounds.
        try RuntimeRasterWork.validateManifest(manifest, expectedBinding: expectedBinding,
                                               limits: .hardMaximum, safePoint: safePoint)
        guard manifest.binding == expectedBinding else {
            throw RuntimeRasterVerificationError.bindingMismatch
        }
        try RuntimeRasterWork.validateManifest(manifest, expectedBinding: expectedBinding,
                                               limits: limits, safePoint: safePoint)
        guard pdf.count <= limits.maximumPDFBytes else {
            throw RuntimeRasterVerificationError.resourceLimit
        }
        return try pdf.withUnsafeBytes { bytes in
            var scanner = RuntimeRasterPDFScanner(bytes: bytes, limits: limits)
            let wire = try scanner.read(safePoint: safePoint)
            let pages = try RuntimeRasterProfile.validate(wire, bytes: bytes,
                expectations: manifest.pages, limits: limits, safePoint: safePoint)
            let receipts = try verifyPages(bytes, pages)
            let hash = try RuntimeRasterWork.hash(bytes, safePoint: safePoint)
            try safePoint()
            return RuntimeRasterVerification(binding: expectedBinding, pdfSHA256: hash,
                byteCount: bytes.count, accountedByteCount: wire.accountedByteCount,
                objectCount: wire.objects.count, pages: receipts)
        }
    }
}

/// Shared checked arithmetic and bounded work, independent of any decoder.
nonisolated enum RuntimeRasterWork {
    typealias Failure = RuntimeRasterVerificationError

    static func add(_ a: Int, _ b: Int) throws -> Int {
        let (result, overflow) = a.addingReportingOverflow(b)
        guard a >= 0, b >= 0, !overflow else { throw Failure.resourceLimit }
        return result
    }

    static func multiply(_ a: Int, _ b: Int) throws -> Int {
        let (result, overflow) = a.multipliedReportingOverflow(by: b)
        guard a >= 0, b >= 0, !overflow else { throw Failure.resourceLimit }
        return result
    }

    static func validateLimits(_ limits: RuntimeRasterLimits) throws {
        let hard = RuntimeRasterLimits.hardMaximum
        let keys: [KeyPath<RuntimeRasterLimits, Int>] = [
            \.maximumPDFBytes, \.maximumPages, \.maximumObjects, \.maximumDimension,
            \.maximumPixelsPerPage, \.maximumTotalPixels, \.maximumStreamBytes,
            \.maximumPNGBytesPerPage, \.maximumTotalPNGBytes, \.maximumDecodedBytesPerPage,
            \.maximumContentBytes, \.maximumTokenBytes, \.maximumNestingDepth,
            \.maximumMasksPerPage, \.maximumPointExtent
        ]
        for key in keys {
            guard limits[keyPath: key] > 0, limits[keyPath: key] <= hard[keyPath: key] else {
                throw Failure.invalidLimits
            }
        }
    }

    static func pixels(width: Int, height: Int, limits: RuntimeRasterLimits) throws -> Int {
        guard width > 0, height > 0 else { throw Failure.invalidPDF }
        guard width <= limits.maximumDimension, height <= limits.maximumDimension else {
            throw Failure.resourceLimit
        }
        let count = try multiply(width, height)
        guard count <= limits.maximumPixelsPerPage else { throw Failure.resourceLimit }
        return count
    }

    /// Bounds persistent oracle storage plus the largest transient phase.
    /// Bitmap normalization compacts RGBA in place (capacity remains 4*pixels).
    /// BMP bridging is charged twice; CGImage rows reserve up to 256-byte
    /// alignment, which decode also enforces before creating our bitmap.
    /// Apple's parser caches/internal scratch are not a measured allocation bound.
    static func workingBytes(width: Int, height: Int, pngBytes: Int,
                             limits: RuntimeRasterLimits) throws {
        let count = try pixels(width: width, height: height, limits: limits)
        let row = try multiply(width, 3)
        let padded = try multiply(try add(row, 3) / 4, 4)
        let bmp = try add(54, multiply(padded, height))
        let nativeImage = try multiply(nativeRowBytes(width: width), height)
        let actualPhase = try add(add(multiply(count, 8), nativeImage), multiply(bmp, 2))
        let oraclePhase = try add(add(multiply(count, 4), nativeImage), pngBytes)
        guard max(actualPhase, oraclePhase) <= limits.maximumDecodedBytesPerPage else {
            throw Failure.resourceLimit
        }
    }

    static func nativeRowBytes(width: Int) throws -> Int {
        try multiply(try add(multiply(width, 4), 255) / 256, 256)
    }

    static func validateManifest(_ manifest: RuntimeRasterManifest,
                                 expectedBinding: RuntimeRasterBinding,
                                 limits: RuntimeRasterLimits,
                                 safePoint: () throws -> Void) throws {
        guard manifest.binding.baseSHA256.count == 32, expectedBinding.baseSHA256.count == 32,
              !manifest.pages.isEmpty else { throw Failure.invalidManifest }
        guard manifest.pages.count <= limits.maximumPages else { throw Failure.resourceLimit }
        var identifiers = Set<UUID>()
        var totalPixels = 0
        var totalPNG = 0
        for page in manifest.pages {
            try safePoint()
            let geometry = page.geometry
            guard identifiers.insert(page.pageID).inserted,
                  page.sanitizedPixelSHA256.count == 32,
                  geometry.widthPoints.isFinite, geometry.heightPoints.isFinite,
                  geometry.widthPoints > 0, geometry.heightPoints > 0,
                  geometry.widthPoints <= Double(RuntimeRasterLimits.hardMaximum.maximumPointExtent),
                  geometry.heightPoints <= Double(RuntimeRasterLimits.hardMaximum.maximumPointExtent),
                  page.pixelWidth > 0, page.pixelHeight > 0 else { throw Failure.invalidManifest }
            let count = try pixels(width: page.pixelWidth, height: page.pixelHeight, limits: limits)
            let raw = try multiply(count, 3)
            totalPixels = try add(totalPixels, count)
            totalPNG = try add(totalPNG, page.sanitizedPNG.count)
            guard totalPixels <= limits.maximumTotalPixels,
                  raw <= limits.maximumStreamBytes,
                  totalPNG <= limits.maximumTotalPNGBytes,
                  page.sanitizedPNG.count <= limits.maximumPNGBytesPerPage,
                  page.masks.count <= limits.maximumMasksPerPage,
                  geometry.widthPoints <= Double(limits.maximumPointExtent),
                  geometry.heightPoints <= Double(limits.maximumPointExtent) else {
                throw Failure.resourceLimit
            }
            try workingBytes(width: page.pixelWidth, height: page.pixelHeight,
                             pngBytes: page.sanitizedPNG.count, limits: limits)
            for (index, mask) in page.masks.enumerated() {
                guard mask.x >= 0, mask.y >= 0, mask.width > 0, mask.height > 0,
                      mask.x < page.pixelWidth, mask.y < page.pixelHeight,
                      mask.width <= page.pixelWidth - mask.x,
                      mask.height <= page.pixelHeight - mask.y else { throw Failure.invalidManifest }
                // Earlier bounds prove these endpoint sums cannot overflow.
                for previous in page.masks.prefix(index) where previous.fill != mask.fill {
                    if mask.x < previous.x + previous.width && previous.x < mask.x + mask.width &&
                        mask.y < previous.y + previous.height && previous.y < mask.y + mask.height {
                        throw Failure.invalidManifest
                    }
                }
                try safePoint()
            }
        }
    }

    static func hash(_ bytes: UnsafeRawBufferPointer,
                     safePoint: () throws -> Void) throws -> Data {
        var digest = SHA256()
        var offset = 0
        while offset < bytes.count {
            try safePoint()
            let end = offset + min(16_384, bytes.count - offset)
            digest.update(bufferPointer: UnsafeRawBufferPointer(rebasing: bytes[offset..<end]))
            offset = end
        }
        try safePoint()
        let result = Data(digest.finalize())
        try safePoint()
        return result
    }

    static func hash(_ pixels: [UInt8], safePoint: () throws -> Void) throws -> Data {
        try pixels.withUnsafeBytes { try hash($0, safePoint: safePoint) }
    }

    static func equal(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer,
                      safePoint: () throws -> Void) throws -> Bool {
        guard a.count == b.count else { return false }
        var offset = 0
        while offset < a.count {
            try safePoint()
            let end = offset + min(16_384, a.count - offset)
            for index in offset..<end where a[index] != b[index] { return false }
            offset = end
        }
        return true
    }

    static func equal(_ a: [UInt8], _ b: [UInt8], safePoint: () throws -> Void) throws -> Bool {
        try a.withUnsafeBytes { left in
            try b.withUnsafeBytes { right in try equal(left, right, safePoint: safePoint) }
        }
    }

    static func masks(_ pixels: [UInt8], expectation: RuntimeRasterPageExpectation,
                      safePoint: () throws -> Void) throws {
        for mask in expectation.masks {
            for y in mask.y..<(mask.y + mask.height) {
                try safePoint()
                for x in mask.x..<(mask.x + mask.width) {
                    if (x - mask.x) % 4_096 == 0 { try safePoint() }
                    // All operands/endpoints were bounded before buffer allocation.
                    let offset = (y * expectation.pixelWidth + x) * 3
                    guard pixels[offset] == mask.fill.red, pixels[offset + 1] == mask.fill.green,
                          pixels[offset + 2] == mask.fill.blue else { throw Failure.maskMismatch }
                }
            }
        }
    }

    /// Caller errors are never caught, replaced, or interpreted as parser failures.
    static func native<T>(_ safePoint: () throws -> Void, _ body: () -> T) throws -> T {
        try safePoint()
        let result = body()
        try safePoint()
        return result
    }
}
