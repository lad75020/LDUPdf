import CryptoKit
import Foundation
import zlib
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Caller owns descriptor admission, authorization, and any private stage.
nonisolated enum CompressionService {
    struct Product: Sendable {
        let bytes: Data
        let preview: CompressionPreview
    }

    static func execute(_ source: Data, request: CompressionRequest, revision: RevisionBinding,
                        byteLimit: Int64, safePoint: @escaping () throws -> Void) throws -> Product {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        guard request.revisionID == revision.revisionID else { throw OperationError(code: .revisionConflict) }
        guard byteLimit > 0, byteLimit <= WorkerTransportCodec.maximumStageBytes,
              source.count <= CompressionDocument.maximumBytes else {
            throw OperationError(code: .resourceLimit)
        }
        let sourceHash = digest(source)
        guard sourceHash == revision.contentHash else { throw OperationError(code: .sourceChanged) }
        let original = try CompressionDocument(source, safePoint: safePoint)

        var objects = original.objects
        switch request.settings {
        case .lossless:
            let programs = try original.losslessPrograms()
            for reference in programs.keys.sorted(by: { $0.object < $1.object }) {
                try safePoint()
                let index = reference.object - 1
                guard case .stream(let fields, let raw) = objects[index] else {
                    throw OperationError(code: .verificationFailed)
                }
                let encoded = try deflate(raw, safePoint: safePoint)
                // Account for the filter key as well as the encoded payload.
                if encoded.count + 24 < raw.count {
                    objects[index] = stream(encoded, fields: fields, flate: true)
                }
            }
        case .lossy(let settings):
            let image = try CompressionImage(original, safePoint: safePoint)
            let target = try image.target(settings)
            let samples = try image.resample(target, safePoint: safePoint)
            if target.size != image.size || samples != image.samples {
                let encoded = try deflate(samples, safePoint: safePoint)
                var fields = image.fields
                fields[Data("Width".utf8)] = .number(String(target.size.width))
                fields[Data("Height".utf8)] = .number(String(target.size.height))
                let useFlate = encoded.count + 24 < samples.count
                objects[image.reference.object - 1] = stream(
                    useFlate ? encoded : samples, fields: fields, flate: useFlate)
            }
        }
        let bytes = try CompressionWriter.write(original, objects: objects,
            limit: min(Int(byteLimit), CompressionDocument.maximumBytes), safePoint: safePoint)
        let proof = try CompressionVerifier.check(source: original, sourceBytes: source, candidate: bytes,
            settings: request.settings, safePoint: safePoint)
        let preview = CompressionPreview(
            request: request, sourceSHA256: sourceHash, candidateSHA256: digest(bytes),
            sourceBytes: source.count, candidateBytes: bytes.count, pageCount: original.pages.count,
            objectCount: original.objects.count, losslesslyReencodedStreams: proof.reencodedStreams,
            image: proof.image)
        try safePoint()
        return Product(bytes: bytes, preview: preview)
    }

    private static func digest(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func stream(_ bytes: Data, fields: [Data: T035PDFValue], flate: Bool) -> T035PDFValue {
        var updated = fields
        updated[Data("Length".utf8)] = .number(String(bytes.count))
        updated[Data("Filter".utf8)] = flate ? .name(Data("FlateDecode".utf8)) : nil
        updated[Data("DecodeParms".utf8)] = nil
        return .stream(updated, bytes)
    }

    private static func deflate(_ input: Data, safePoint: () throws -> Void) throws -> Data {
        try safePoint()
        // Each native call is limited to one MiB. The existing lane watchdog
        // covers a native stall; no native operation is moved to another queue.
        guard (1...CompressionDocument.maximumEncodedSamples).contains(input.count) else {
            throw OperationError(code: .resourceLimit)
        }
        let capacity = Int(compressBound(uLong(input.count)))
        var output = Data(count: capacity)
        var length = uLong(capacity)
        let status = output.withUnsafeMutableBytes { target in
            input.withUnsafeBytes { source in
                guard let destination = target.bindMemory(to: UInt8.self).baseAddress,
                      let start = source.bindMemory(to: UInt8.self).baseAddress else { return Z_STREAM_ERROR }
                return compress2(destination, &length, start, uLong(input.count), Z_DEFAULT_COMPRESSION)
            }
        }
        try safePoint()
        guard status == Z_OK, length > 0, length <= capacity else {
            throw OperationError(code: .verificationFailed)
        }
        output.count = Int(length)
        return output
    }
}
