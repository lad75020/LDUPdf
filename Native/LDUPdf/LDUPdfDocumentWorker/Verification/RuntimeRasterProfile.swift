import Foundation

nonisolated struct RuntimeRasterPDFPage {
    let geometry: RuntimeRasterGeometry
    let width: Int
    let height: Int
    let rawRGB: Range<Int>
    let fullCoverage: Bool
}

/// Profile authority: validates the complete inventory and requires the original
/// dictionaries to equal the profile's serialization, including order/spacing.
/// Expected syntax is derived from the format, never from a fixture/producer.
nonisolated enum RuntimeRasterProfile {
    typealias Value = RuntimeRasterPDFValue
    typealias Failure = RuntimeRasterVerificationError

    static func validate(_ wire: RuntimeRasterPDFWire, bytes: UnsafeRawBufferPointer,
                         expectations: [RuntimeRasterPageExpectation], limits: RuntimeRasterLimits,
                         safePoint: () throws -> Void) throws -> [RuntimeRasterPDFPage] {
        guard wire.objects.count >= 2 else { throw Failure.invalidPDF }
        let tree = wire.objects[1].value
        let count = try integer(tree.entry("Count"))
        guard case .array(let kids)? = tree.entry("Kids"), count > 0, count == kids.count else {
            throw Failure.invalidPDF
        }
        guard count <= limits.maximumPages else { throw Failure.resourceLimit }
        guard count == expectations.count else { throw Failure.pageCountMismatch }
        let objectCount = try RuntimeRasterWork.add(2, RuntimeRasterWork.multiply(count, 3))
        guard wire.objects.count <= objectCount else { throw Failure.unexpectedObject }
        guard wire.objects.count == objectCount else { throw Failure.invalidPDF }
        try dictionary(wire.objects[0].value, keys: ["Type", "Pages"])
        try named(wire.objects[0].value.entry("Type"), "Catalog")
        try reference(wire.objects[0].value.entry("Pages"), identifier: 2)
        try noStream(wire.objects[0])
        try canonical(wire.objects[0], "<< /Type /Catalog /Pages 2 0 R >>",
                      bytes: bytes, safePoint: safePoint)
        try dictionary(tree, keys: ["Type", "Kids", "Count"])
        try named(tree.entry("Type"), "Pages")
        try noStream(wire.objects[1])
        var references: [String] = []
        for index in 0..<count {
            let identifier = 3 + 3 * index // count <= 64, checked above.
            try reference(kids[index], identifier: identifier)
            references.append("\(identifier) 0 R")
        }
        try canonical(wire.objects[1],
            "<< /Type /Pages /Kids [\(references.joined(separator: " "))] /Count \(count) >>",
            bytes: bytes, safePoint: safePoint)
        try dictionary(wire.trailer, keys: ["Size", "Root"])
        try reference(wire.trailer.entry("Root"), identifier: 1)
        guard !wire.forbiddenTrailerLexeme else { throw Failure.unsupportedStructure }
        try exact(bytes: bytes, range: wire.trailerRange,
                  text: "<< /Size \(wire.xrefSize) /Root 1 0 R >>", safePoint: safePoint)
        var pages: [RuntimeRasterPDFPage] = []
        var totalPixels = 0
        for index in 0..<count {
            try safePoint()
            let page = wire.objects[2 + 3 * index]
            let image = wire.objects[3 + 3 * index]
            let content = wire.objects[4 + 3 * index]
            let geometry = try pageGeometry(page, imageID: 4 + 3 * index,
                contentID: 5 + 3 * index, expectation: expectations[index],
                bytes: bytes, limits: limits, safePoint: safePoint)
            let raw = try imageSpan(image, expectation: expectations[index],
                bytes: bytes, limits: limits, safePoint: safePoint)
            let pixels = try RuntimeRasterWork.multiply(expectations[index].pixelWidth,
                                                         expectations[index].pixelHeight)
            totalPixels = try RuntimeRasterWork.add(totalPixels, pixels)
            guard totalPixels <= limits.maximumTotalPixels else { throw Failure.resourceLimit }
            let coverage = try contentCoverage(content, geometry: geometry, bytes: bytes,
                                                limits: limits, safePoint: safePoint)
            pages.append(RuntimeRasterPDFPage(geometry: geometry,
                width: expectations[index].pixelWidth, height: expectations[index].pixelHeight,
                rawRGB: raw, fullCoverage: coverage))
        }
        return pages
    }

    private static func pageGeometry(_ object: RuntimeRasterPDFObject, imageID: Int, contentID: Int,
                                     expectation: RuntimeRasterPageExpectation,
                                     bytes: UnsafeRawBufferPointer, limits: RuntimeRasterLimits,
                                     safePoint: () throws -> Void) throws -> RuntimeRasterGeometry {
        let value = object.value
        try dictionary(value, keys: ["Type", "Parent", "MediaBox", "Resources", "Contents"])
        try named(value.entry("Type"), "Page")
        try reference(value.entry("Parent"), identifier: 2)
        try reference(value.entry("Contents"), identifier: contentID)
        try noStream(object)
        guard case .array(let box)? = value.entry("MediaBox"), box.count == 4 else {
            throw Failure.geometryMismatch
        }
        let coordinates = try box.map { try scalar($0, failure: .invalidPDF) }
        guard coordinates[0] == 0, coordinates[1] == 0,
              coordinates[2] > 0, coordinates[3] > 0 else { throw Failure.geometryMismatch }
        guard coordinates[2] <= Double(limits.maximumPointExtent),
              coordinates[3] <= Double(limits.maximumPointExtent) else { throw Failure.resourceLimit }
        let geometry = RuntimeRasterGeometry(widthPoints: coordinates[2], heightPoints: coordinates[3])
        guard geometry == expectation.geometry else { throw Failure.geometryMismatch }
        guard let resources = value.entry("Resources"), let images = resources.entry("XObject") else {
            throw Failure.unsupportedStructure
        }
        try dictionary(resources, keys: ["XObject"])
        try dictionary(images, keys: ["Im0"])
        try reference(images.entry("Im0"), identifier: imageID)
        let width = try atom(box[2])
        let height = try atom(box[3])
        try canonical(object,
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Resources << /XObject << /Im0 \(imageID) 0 R >> >> /Contents \(contentID) 0 R >>",
            bytes: bytes, safePoint: safePoint)
        return geometry
    }

    private static func imageSpan(_ object: RuntimeRasterPDFObject,
                                  expectation: RuntimeRasterPageExpectation,
                                  bytes: UnsafeRawBufferPointer, limits: RuntimeRasterLimits,
                                  safePoint: () throws -> Void) throws -> Range<Int> {
        let value = object.value
        try noFilter(value)
        try dictionary(value, keys: ["Type", "Subtype", "Width", "Height", "ColorSpace",
                                     "BitsPerComponent", "Length"])
        try named(value.entry("Type"), "XObject")
        try named(value.entry("Subtype"), "Image")
        try named(value.entry("ColorSpace"), "DeviceRGB")
        guard try integer(value.entry("BitsPerComponent")) == 8 else { throw Failure.unsupportedStructure }
        let width = try integer(value.entry("Width"))
        let height = try integer(value.entry("Height"))
        let count = try RuntimeRasterWork.pixels(width: width, height: height, limits: limits)
        let length = try RuntimeRasterWork.multiply(count, 3)
        guard length <= limits.maximumStreamBytes else { throw Failure.resourceLimit }
        guard let span = object.pixelsOrContent, span.count == length else { throw Failure.invalidPDF }
        guard width == expectation.pixelWidth, height == expectation.pixelHeight else {
            throw Failure.geometryMismatch
        }
        try canonical(object,
            "<< /Type /XObject /Subtype /Image /Width \(width) /Height \(height) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length \(length) >>",
            bytes: bytes, safePoint: safePoint)
        return span
    }

    private static func contentCoverage(_ object: RuntimeRasterPDFObject,
                                        geometry: RuntimeRasterGeometry,
                                        bytes: UnsafeRawBufferPointer, limits: RuntimeRasterLimits,
                                        safePoint: () throws -> Void) throws -> Bool {
        try noFilter(object.value)
        try dictionary(object.value, keys: ["Length"])
        guard let span = object.pixelsOrContent else { throw Failure.contentMismatch }
        guard span.count <= limits.maximumContentBytes else { throw Failure.resourceLimit }
        try canonical(object, "<< /Length \(span.count) >>", bytes: bytes, safePoint: safePoint)
        let lines = String(decoding: bytes[span], as: UTF8.self).components(separatedBy: "\n")
        guard lines.count == 5, lines[0] == "q", lines[2] == "/Im0 Do", lines[3] == "Q",
              lines[4].isEmpty else { throw Failure.contentMismatch }
        let words = lines[1].components(separatedBy: " ")
        guard words.count == 7, words[6] == "cm" else { throw Failure.contentMismatch }
        var matrix: [Double] = []
        for word in words.prefix(6) {
            guard word.utf8.count <= limits.maximumTokenBytes else { throw Failure.resourceLimit }
            let number = try scalar(.atom(word), failure: .contentMismatch)
            guard abs(number) <= Double(limits.maximumPointExtent) else { throw Failure.resourceLimit }
            matrix.append(number)
        }
        return matrix == [geometry.widthPoints, 0, 0, geometry.heightPoints, 0, 0]
    }

    private static func dictionary(_ value: Value, keys: [String]) throws {
        guard case .dictionary(let entries) = value, entries.count == keys.count,
              Set(entries.map { $0.0 }) == Set(keys) else { throw Failure.unsupportedStructure }
    }

    private static func noStream(_ object: RuntimeRasterPDFObject) throws {
        guard object.pixelsOrContent == nil else { throw Failure.unsupportedStructure }
    }

    private static func noFilter(_ value: Value) throws {
        guard value.entry("Filter") == nil, value.entry("DecodeParms") == nil else {
            throw Failure.unsupportedFilter
        }
    }

    private static func named(_ value: Value?, _ expected: String) throws {
        guard case .name(let name)? = value, name == expected else { throw Failure.unsupportedStructure }
    }

    private static func reference(_ value: Value?, identifier: Int) throws {
        guard case .reference(let object, let generation)? = value,
              object == String(identifier), generation == "0" else { throw Failure.unsupportedStructure }
    }

    private static func atom(_ value: Value) throws -> String {
        guard case .atom(let text) = value else { throw Failure.invalidPDF }
        return text
    }

    private static func integer(_ value: Value?) throws -> Int {
        guard case .atom(let text)? = value, RuntimeRasterPDFScanner.isUnsigned(text),
              let number = Int(text) else { throw Failure.invalidPDF }
        return number
    }

    /// Canonical finite signed decimal, with at most three fractional digits.
    /// Even a syntactically decimal integer must fit Int before conversion.
    private static func scalar(_ value: Value, failure: Failure) throws -> Double {
        guard case .atom(let text) = value else { throw failure }
        var unsigned = text[...]
        if unsigned.first == "-" { unsigned.removeFirst() }
        let pieces = unsigned.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 1 || pieces.count == 2,
              let whole = pieces.first, RuntimeRasterPDFScanner.isUnsigned(String(whole)),
              Int(whole) != nil else { throw failure }
        if pieces.count == 2 {
            let fraction = pieces[1]
            guard (1...3).contains(fraction.utf8.count), fraction.last != "0",
                  fraction.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { throw failure }
        }
        guard let number = Double(text), number.isFinite,
              !(text.first == "-" && number == 0) else { throw failure }
        return number
    }

    private static func canonical(_ object: RuntimeRasterPDFObject, _ text: String,
                                   bytes: UnsafeRawBufferPointer, safePoint: () throws -> Void) throws {
        guard !object.forbiddenLexeme else { throw Failure.unsupportedStructure }
        try exact(bytes: bytes, range: object.dictionaryRange, text: text, safePoint: safePoint)
    }

    private static func exact(bytes: UnsafeRawBufferPointer, range: Range<Int>, text: String,
                              safePoint: () throws -> Void) throws {
        let expected = Array(text.utf8)
        let matches = try expected.withUnsafeBytes { canonical in
            try RuntimeRasterWork.equal(UnsafeRawBufferPointer(rebasing: bytes[range]),
                                        canonical, safePoint: safePoint)
        }
        guard matches else { throw Failure.invalidPDF }
    }
}
