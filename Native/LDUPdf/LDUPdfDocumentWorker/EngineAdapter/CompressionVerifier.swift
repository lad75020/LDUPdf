import CoreGraphics
import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif

nonisolated enum CompressionVerifier {
    struct Proof {
        let reencodedStreams: Int
        let image: CompressionPreview.ImageLoss?
    }

    static func check(source: CompressionDocument, sourceBytes: Data, candidate: Data,
                      settings: CompressionSettings, safePoint: @escaping () throws -> Void) throws -> Proof {
        do {
            let saved = try CompressionDocument(candidate, safePoint: safePoint)
            guard source.syntax.trailer == saved.syntax.trailer,
                  source.syntax.headerMinorVersionByte == saved.syntax.headerMinorVersionByte,
                  source.pages == saved.pages, source.objects.count == saved.objects.count else {
                throw mismatch()
            }
            let before = try document(sourceBytes, pages: source.pages.count)
            try safePoint()
            let after = try document(candidate, pages: saved.pages.count)
            let boxes: [CGPDFBox] = [.mediaBox, .cropBox, .trimBox, .bleedBox, .artBox]
            for index in source.pages.indices {
                try safePoint()
                guard let lhs = before.page(at: index + 1), let rhs = after.page(at: index + 1),
                      lhs.rotationAngle == rhs.rotationAngle,
                      boxes.allSatisfy({ lhs.getBoxRect($0) == rhs.getBoxRect($0) }) else { throw mismatch() }
                let media = lhs.getBoxRect(.mediaBox)
                guard !media.isEmpty, [media.minX, media.minY, media.width, media.height].allSatisfy(\.isFinite) else {
                    throw mismatch()
                }
            }

            let loss: CompressionPreview.ImageLoss?
            let changedImage: T035PDFReference?
            let losslessPages: [T035PDFReference: Int]
            switch settings {
            case .lossless:
                loss = nil
                changedImage = nil
                losslessPages = try source.losslessPrograms()
            case .lossy(let settings):
                let original = try CompressionImage(source, safePoint: safePoint)
                let output = try CompressionImage(saved, safePoint: safePoint)
                guard original.reference == output.reference, original.alias == output.alias,
                      original.points == output.points, original.channels == output.channels else { throw mismatch() }
                // Independently reopen the actual native resource and compare
                // its decoded samples with the bounded structural decoder.
                try requireNativeImage(original, in: before, safePoint: safePoint)
                try requireNativeImage(output, in: after, safePoint: safePoint)
                let target = try original.target(settings)
                loss = try measure(original, output, target: target, safePoint: safePoint)
                changedImage = original.reference
                losslessPages = [:]
            }
            var reencoded = 0
            for index in source.objects.indices {
                try safePoint()
                let lhs = source.objects[index], rhs = saved.objects[index]
                if lhs == rhs { continue }
                guard case .stream(let oldFields, let oldBytes) = lhs,
                      case .stream(let newFields, let newBytes) = rhs else { throw mismatch() }
                let encoding = CompressionDocument.streamEncodingKeys
                if changedImage?.object == index + 1 {
                    let mutable = encoding.union(CompressionDocument.keys(["Width", "Height"]))
                    guard oldFields.filter({ !mutable.contains($0.key) }) ==
                          newFields.filter({ !mutable.contains($0.key) }) else { throw mismatch() }
                } else {
                    guard let ordinal = losslessPages[.init(object: index + 1, generation: 0)],
                          newFields[Data("Length".utf8)] == .number(String(newBytes.count)),
                          newFields[Data("Filter".utf8)] == .name(Data("FlateDecode".utf8)),
                          newFields[Data("DecodeParms".utf8)] == nil,
                          oldFields.filter({ !encoding.contains($0.key) }) ==
                              newFields.filter({ !encoding.contains($0.key) }),
                          try source.syntax.decodedStream(oldBytes, dictionary: oldFields) ==
                              saved.syntax.decodedStream(newBytes, dictionary: newFields) else { throw mismatch() }
                    try requireNativeProgram(oldBytes, page: ordinal, in: before, safePoint: safePoint)
                    try requireNativeProgram(oldBytes, page: ordinal, in: after, safePoint: safePoint)
                    reencoded += 1
                }
            }
            try safePoint()
            return Proof(reencodedStreams: reencoded, image: loss)
        } catch let error as OperationError where error.code == .cancelled || error.code == .resourceLimit {
            throw error
        } catch {
            // Preserve a cancellation racing with readback refusal.
            try safePoint()
            throw mismatch()
        }
    }

    private static func document(_ bytes: Data, pages: Int) throws -> CGPDFDocument {
        guard let provider = CGDataProvider(data: bytes as CFData),
              let doc = CGPDFDocument(provider), !doc.isEncrypted, doc.isUnlocked,
              doc.numberOfPages == pages else { throw mismatch() }
        return doc
    }

    private static func requireNativeProgram(_ expected: Data, page ordinal: Int, in doc: CGPDFDocument,
                                             safePoint: () throws -> Void) throws {
        try safePoint()
        guard let page = doc.page(at: ordinal), let dictionary = page.dictionary else { throw mismatch() }
        var stream: CGPDFStreamRef?, format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(dictionary, "Contents", &stream), let stream,
              let program = CGPDFStreamCopyData(stream, &format), format == .raw,
              program as Data == expected else { throw mismatch() }
    }

    private static func requireNativeImage(_ image: CompressionImage, in doc: CGPDFDocument,
                                           safePoint: () throws -> Void) throws {
        try safePoint()
        guard let page = doc.page(at: 1), let dictionary = page.dictionary,
              page.getBoxRect(.mediaBox) == CGRect(x: 0, y: 0, width: image.points.width, height: image.points.height) else {
            throw mismatch()
        }
        var resources: CGPDFDictionaryRef?, xobjects: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
        guard CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
              CGPDFDictionaryGetDictionary(resources, "XObject", &xobjects), let xobjects,
              CGPDFDictionaryGetStream(xobjects, image.alias, &stream), let stream,
              let fields = CGPDFStreamGetDictionary(stream) else { throw mismatch() }
        var width: CGPDFInteger = 0, height: CGPDFInteger = 0, format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetInteger(fields, "Width", &width), width == image.size.width,
              CGPDFDictionaryGetInteger(fields, "Height", &height), height == image.size.height,
              let samples = CGPDFStreamCopyData(stream, &format), format == .raw,
              samples as Data == image.samples else { throw mismatch() }
        try safePoint()
    }

    private static func measure(_ before: CompressionImage, _ after: CompressionImage, target: CompressionImage.Target,
                                safePoint: () throws -> Void) throws -> CompressionPreview.ImageLoss {
        guard after.size == target.size else { throw mismatch() }
        let input = Array(before.samples), output = Array(after.samples)
        let width = after.size.width, height = after.size.height, channels = before.channels
        var sums = Array(repeating: 0, count: output.count)
        var counts = Array(repeating: 0, count: width * height)
        var sumError = 0, maxError = 0, changed = 0
        for row in 0..<before.size.height {
            try safePoint()
            let y = ((row + 1) * height - 1) / before.size.height
            for column in 0..<before.size.width {
                let x = ((column + 1) * width - 1) / before.size.width
                let destination = y * width + x
                counts[destination] += 1
                for channel in 0..<channels {
                    let sourceSample = Int(input[(row * before.size.width + column) * channels + channel])
                    let index = destination * channels + channel
                    sums[index] += sourceSample
                    let error = abs(sourceSample - Int(output[index]))
                    sumError += error
                    maxError = max(maxError, error)
                    if error > 0 { changed += 1 }
                }
            }
        }
        // Derive source bins by projecting each source sample into the
        // candidate grid. The writer walks the inverse ranges. Check the
        // exact target precision and mean independently of the encoded bytes.
        for index in output.indices {
            if index.isMultiple(of: 4096) { try safePoint() }
            let count = counts[index / channels]
            guard count > 0 else { throw mismatch() }
            let denominator = count * 255
            let (lower, remainder) = (sums[index] * target.levels).quotientAndRemainder(dividingBy: denominator)
            let bin = 2 * remainder >= denominator ? lower + 1 : lower
            let expected = (Double(bin * 255) / Double(target.levels)).rounded()
            guard Double(output[index]) == expected else { throw mismatch() }
        }
        return .init(sourceSize: before.size, candidateSize: after.size, channels: channels,
            source: try thumbnail(input, size: before.size, channels: channels, safePoint: safePoint),
            candidate: try thumbnail(output, size: after.size, channels: channels, safePoint: safePoint),
            meanAbsoluteSampleError: Double(sumError) / Double(input.count),
            maximumAbsoluteSampleError: maxError, changedSampleCount: changed)
    }

    private static func thumbnail(_ samples: [UInt8], size: CompressionPreview.PixelSize, channels: Int,
                                  safePoint: () throws -> Void) throws -> CompressionPreview.Thumbnail {
        let thumbnailSize = size.thumbnailSize
        let width = thumbnailSize.width, height = thumbnailSize.height
        var pixels = Data(capacity: width * height * channels)
        for y in 0..<height {
            try safePoint()
            for x in 0..<width {
                let row = (2 * y + 1) * size.height / (2 * height)
                let column = (2 * x + 1) * size.width / (2 * width)
                let index = (row * size.width + column) * channels
                pixels.append(contentsOf: samples[index..<(index + channels)])
            }
        }
        return .init(size: thumbnailSize, samples: pixels)
    }

    private static func mismatch() -> OperationError { OperationError(code: .verificationFailed) }
}
