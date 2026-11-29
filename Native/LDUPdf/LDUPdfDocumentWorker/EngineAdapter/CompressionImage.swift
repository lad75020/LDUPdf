import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// The lossy route admits one unique, full-page, opaque image XObject.
nonisolated struct CompressionImage {
    typealias Size = CompressionPreview.PixelSize

    struct Target {
        let size: Size
        /// Number of intervals between 0 and 255, at 1...8 bits of precision.
        let levels: Int
    }

    let reference: T035PDFReference
    let alias: String
    let fields: [Data: T035PDFValue]
    let size: Size
    let channels: Int
    let points: Size
    let samples: Data

    init(_ document: CompressionDocument, safePoint: () throws -> Void) throws {
        let graph = document.syntax
        func key(_ s: String) -> Data { graph.key(s) }
        func name(_ s: String) -> T035PDFValue { .name(key(s)) }
        func directFields(_ value: T035PDFValue?) throws -> [Data: T035PDFValue] {
            guard let value else { throw graph.unsupported() }
            if case .dictionary(let fields) = value { return fields }
            if case .reference(let ref) = value, case .dictionary(let fields) = try graph.object(ref) {
                return fields
            }
            throw graph.unsupported()
        }

        let catalog = try graph.dictionary(graph.root)
        guard document.pages.count == 1,
              Set(catalog.keys).isSubset(of: CompressionDocument.keys(["Type", "Pages", "Version", "Lang", "Metadata"])),
              case .reference(let tree)? = catalog[key("Pages")] else { throw graph.unsupported() }
        let rootPages = try directFields(.reference(tree))
        let pageRef = document.pages[0]
        let page = try directFields(.reference(pageRef))
        guard Set(rootPages.keys) == CompressionDocument.keys(["Type", "Kids", "Count"]),
              rootPages[key("Kids")] == .array([.reference(pageRef)]),
              Set(page.keys).isSubset(of: CompressionDocument.keys(["Type", "Parent", "MediaBox", "Contents", "Resources"])),
              case .array(let box)? = page[key("MediaBox")], box.count == 4,
              box[0] == .number("0"), box[1] == .number("0"),
              let pointWidth = graph.integer(box[2]), (1...14_400).contains(pointWidth),
              let pointHeight = graph.integer(box[3]), (1...14_400).contains(pointHeight),
              case .reference(let content)? = page[key("Contents")] else { throw graph.unsupported() }

        let resources = try directFields(page[key("Resources")])
        let xobjects = try directFields(resources[key("XObject")])
        guard Set(resources.keys).isSubset(of: CompressionDocument.keys(["XObject", "ProcSet"])),
              xobjects.count == 1, let (resourceName, value) = xobjects.first,
              (1...32).contains(resourceName.count),
              resourceName.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }),
              case .reference(let reference) = value,
              case .stream(let contentFields, let contentRaw) = try graph.object(content),
              Set(contentFields.keys).isSubset(of: CompressionDocument.streamEncodingKeys) else { throw graph.unsupported() }
        let alias = String(decoding: resourceName, as: UTF8.self)
        let program = try graph.decodedStream(contentRaw, dictionary: contentFields)
        guard program.count <= 1024, program.allSatisfy({ $0 < 128 }),
              program.split(whereSeparator: { [9, 10, 12, 13, 32].contains($0) })
                  .map({ String(decoding: $0, as: UTF8.self) }) ==
                  ["q", String(pointWidth), "0", "0", String(pointHeight), "0", "0", "cm", "/" + alias, "Do", "Q"] else {
            throw graph.unsupported()
        }

        guard case .stream(let fields, let encoded) = try graph.object(reference),
              Set(fields.keys).isSubset(of: CompressionDocument.streamEncodingKeys.union(
                  CompressionDocument.keys(["Type", "Subtype", "Width", "Height",
                                            "ColorSpace", "BitsPerComponent", "Interpolate"]))),
              fields[key("Type")] == name("XObject"), fields[key("Subtype")] == name("Image"),
              case .number(_)? = fields[key("Length")], fields[key("BitsPerComponent")] == .number("8"),
              fields[key("Interpolate")] == nil || fields[key("Interpolate")] == .boolean(false),
              let color = fields[key("ColorSpace")], color == name("DeviceGray") || color == name("DeviceRGB"),
              let w = fields[key("Width")], let width = graph.integer(w), (1...CompressionPreview.maximumImageSide).contains(width),
              let h = fields[key("Height")], let height = graph.integer(h), (1...CompressionPreview.maximumImageSide).contains(height) else {
            throw graph.unsupported()
        }
        let samples = try graph.decodedStream(encoded, dictionary: fields)
        let channels = color == name("DeviceGray") ? 1 : 3
        guard width * height * channels <= CompressionDocument.maximumEncodedSamples else {
            throw OperationError(code: .resourceLimit)
        }
        guard samples.count == width * height * channels else { throw graph.unsupported() }

        // No alternate use of the mutable image or of a shared resource
        // dictionary. Count the actual lexical edges without following cycles.
        var unique = Set([reference])
        for value in [page[key("Resources")], resources[key("XObject")]] {
            if case .reference(let ref)? = value { unique.insert(ref) }
        }
        try safePoint()
        guard unique.allSatisfy({ document.referenceUses[$0] == 1 }) else { throw graph.unsupported() }

        self.reference = reference
        self.alias = alias
        self.fields = fields
        self.size = Size(width: width, height: height)
        self.channels = channels
        self.points = Size(width: pointWidth, height: pointHeight)
        self.samples = samples
    }

    func target(_ settings: LossyCompressionSettings) throws -> Target {
        // Validate at the native boundary as well as at wire admission.
        _ = try LossyCompressionSettings(imageQuality: settings.imageQuality, maximumImageDPI: settings.maximumImageDPI)
        let widthCap = min(size.width, points.width * settings.maximumImageDPI / 72)
        let heightCap = min(size.height, points.height * settings.maximumImageDPI / 72)
        guard widthCap > 0, heightCap > 0 else { throw OperationError(code: .unsupportedContent) }
        let target: Size
        if widthCap * size.height <= heightCap * size.width {
            target = Size(width: widthCap, height: max(1, widthCap * size.height / size.width))
        } else {
            target = Size(width: max(1, heightCap * size.width / size.height), height: heightCap)
        }
        let bits = 1 + Int((settings.imageQuality * 7).rounded(.down))
        return Target(size: target, levels: (1 << bits) - 1)
    }

    func resample(_ target: Target, safePoint: () throws -> Void) throws -> Data {
        try safePoint()
        if target.size == size && target.levels == 255 { return samples }
        let pixels = Array(samples)
        let width = target.size.width, height = target.size.height, levels = target.levels
        var output = Data(capacity: width * height * channels)
        for y in 0..<height {
            try safePoint()
            let top = y * size.height / height, bottom = (y + 1) * size.height / height
            for x in 0..<width {
                let left = x * size.width / width, right = (x + 1) * size.width / width
                let count = (bottom - top) * (right - left)
                for channel in 0..<channels {
                    var sum = 0
                    for row in top..<bottom {
                        if row.isMultiple(of: 32) { try safePoint() }
                        for column in left..<right {
                            sum += Int(pixels[(row * size.width + column) * channels + channel])
                        }
                    }
                    let bin = (2 * sum * levels + count * 255) / (2 * count * 255)
                    output.append(UInt8((bin * 255 + levels / 2) / levels))
                }
            }
        }
        return output
    }
}
