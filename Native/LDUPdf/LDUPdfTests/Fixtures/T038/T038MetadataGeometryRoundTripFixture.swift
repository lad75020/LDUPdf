import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// SOURCE PREPARED, UNCOMPILED, UNRUN. Literal ORIGINAL author and read-only
/// observers. No PDF producer SDK, worker shim, fake binding or expected PDF.
nonisolated enum T038MetadataGeometryRoundTripFixture {
    enum Field: String, CaseIterable, Codable, Sendable {
        case title = "Title", author = "Author", subject = "Subject", keywords = "Keywords"
        var baseID: String { "Q2-META-" + rawValue.uppercased() }
        var populatedTarget: String {
            switch self {
            case .title: "Résumé 日本語 — changed title"
            case .author: "Résumé 日本語 — changed author"
            case .subject: "Résumé 日本語 — changed subject"
            case .keywords: "alpha, beta; ; gamma, back\\slash (paren)"
            }
        }
    }
    enum SourceProfile: String, Codable, Sendable { case populated, noInfo, presentEmpty }
    enum Profile: String, CaseIterable, Codable, Sendable {
        // Closed semantic changes: no absent->absent or empty->empty positives.
        case populatedChanged = "POPULATED-TO-CHANGED-NONEMPTY"
        case populatedEmpty = "POPULATED-TO-PRESENT-EMPTY"
        case populatedAbsent = "POPULATED-TO-ABSENT"
        case noInfoPopulated = "NOINFO-ABSENT-TO-POPULATED"
        case noInfoEmpty = "NOINFO-ABSENT-TO-PRESENT-EMPTY"
        case emptyPopulated = "PRESENT-EMPTY-TO-POPULATED"
        case emptyAbsent = "PRESENT-EMPTY-TO-ABSENT"
        var source: SourceProfile {
            switch self {
            case .populatedChanged, .populatedEmpty, .populatedAbsent: .populated
            case .noInfoPopulated, .noInfoEmpty: .noInfo
            case .emptyPopulated, .emptyAbsent: .presentEmpty
            }
        }
        func target(_ field: Field) -> String? {
            switch self {
            case .populatedChanged, .noInfoPopulated, .emptyPopulated: field.populatedTarget
            case .populatedEmpty, .noInfoEmpty: ""
            case .populatedAbsent, .emptyAbsent: nil
            }
        }
    }
    enum Geometry: String, Codable, Sendable {
        case cropOnly = "Q2-CROPONLY", sizeSeparate = "Q2-SIZESEPARATE"
        var baseID: String { self == .cropOnly ? "Q2-GEOM-CROP" : "Q2-GEOM-SIZE" }
    }
    struct Case: Codable, Sendable {
        let id: String, baseID: String, source: SourceProfile
        let field: Field?, profile: Profile?, geometry: Geometry?
        init(_ field: Field, _ profile: Profile) {
            id = field.baseID + "-" + profile.rawValue; baseID = field.baseID
            source = profile.source; self.field = field; self.profile = profile; geometry = nil
        }
        init(_ geometry: Geometry) {
            id = geometry.rawValue; baseID = geometry.baseID; source = .populated
            field = nil; profile = nil; self.geometry = geometry
        }
        var expectedKnown: [String: String] {
            var values = sourceKnown(source)
            if let field, let profile { values[field.rawValue] = profile.target(field) }
            return values
        }
        var expectedInfoPresent: Bool { source != .noInfo || !expectedKnown.isEmpty }
        var expectedAllInfoKeys: Set<String> {
            Set(expectedKnown.keys).union(source == .noInfo ? [] : privateInfoKeys)
        }
        var crop: PDFRect? {
            guard let geometry else { return nil }
            // Owner's raw PDF CropBox [10 10 250 330] is corners, while
            // PDFRect stores origin + width/height: 240 x 320, not 250 x 330.
            return geometry == .cropOnly ? PDFRect(x: 10, y: 10, width: 240, height: 320)
                : PDFRect(x: 0, y: 0, width: 400, height: 500)
        }
        var mediaOption: PDFRect? { geometry == .sizeSeparate ? PDFRect(x: 0, y: 0, width: 400, height: 500) : nil }
        func boxes(ordinal: Int) -> PageGeometry {
            let selected = geometry != nil && ordinals.contains(ordinal)
            return PageGeometry(mediaBox: selected ? (mediaOption ?? originalBox) : originalBox,
                cropBox: selected ? crop! : originalBox, rotationDegrees: 0)
        }
    }
    static let ordinals = [2, 0] // physical [3,1], page two unselected
    static let originalBox = PDFRect(x: 0, y: 0, width: 300, height: 400)
    static let blueRects = [[0, 0, 40, 30], [30, 20, 40, 30], [240, 320, 40, 30]]
    static let privateInfoKeys: Set<String> = ["Creator", "Producer", "CreationDate", "MetadataPrivate", "PrivateInfo"]
    static var allCases: [Case] {
        Field.allCases.flatMap { field in Profile.allCases.map { Case(field, $0) } }
            + [Case(.cropOnly), Case(.sizeSeparate)]
    }
    static func sourceKnown(_ profile: SourceProfile) -> [String: String] {
        switch profile {
        case .noInfo: [:]
        case .presentEmpty: ["Title": "", "Author": "", "Subject": "", "Keywords": ""]
        case .populated: ["Title": "OLD title", "Author": "OLD author", "Subject": "OLD subject", "Keywords": "one; two, three"]
        }
    }
    /// FULL FOUR-FIELD replacement. Retained Keywords is ONE raw scalar item,
    /// never a PDFKit convenience split/rejoin. Empty scalar uses []; nil removes.
    static func request(_ plan: Case, actual: Info) throws -> MetadataFieldsValue {
        try require(actual.present == (plan.source != .noInfo) && actual.known == sourceKnown(plan.source))
        var end = actual.known
        let field = try XCTUnwrap(plan.field), profile = try XCTUnwrap(plan.profile)
        end[field.rawValue] = profile.target(field)
        try require(end == plan.expectedKnown && end != actual.known)
        let keywords: [String]?
        if let raw = end["Keywords"] {
            if field == .keywords, raw == field.populatedTarget {
                // Each supported ARRAY ITEM is nonempty. The literal scalar
                // contains comma/semicolon empty-token spellings INSIDE an item.
                // An actual empty array item is forbidden by current validate().
                keywords = ["alpha, beta; ; gamma", "back\\slash (paren)"]
            } else { keywords = raw.isEmpty ? [] : [raw] }
        } else { keywords = nil }
        let value = MetadataFieldsValue(title: end["Title"], author: end["Author"], subject: end["Subject"], keywords: keywords)
        try value.validate()
        try require(value.keywords?.joined(separator: ", ") == end["Keywords"])
        return value
    }
    static func intent(_ plan: Case) -> [String: Any] {
        ["schemaVersion": 1, "role": "LITERAL_INTENT_BEFORE_CANDIDATE", "caseID": plan.id, "baseQ2ID": plan.baseID,
         "fieldName": plan.field?.rawValue ?? "NOT_APPLICABLE", "profileID": plan.profile?.rawValue ?? plan.geometry!.rawValue,
         "sourceProfile": plan.source.rawValue, "sourceInfoPresent": plan.source != .noInfo,
         "sourceKnownDecodedScalars": sourceKnown(plan.source), "expectedInfoPresent": plan.expectedInfoPresent,
         "expectedCompleteInfoKeys": plan.expectedAllInfoKeys.sorted(), "expectedKnownDecodedScalars": plan.expectedKnown,
         "privateInfoIntent": plan.source == .noInfo ? [:] : privateInfoLiteral,
         "expectedCompleteInfoEndState": plan.expectedKnown.merging(plan.source == .noInfo ? [:] : privateInfoLiteral) { first, _ in first },
         "expectedAbsentKeys": Field.allCases.filter { plan.expectedKnown[$0.rawValue] == nil }.map(\.rawValue) + ["ModDate"],
         "requestMeaning": "ALL FOUR editable fields replaced; nil removes only the selected known field because the other three are explicitly retained",
         "keywordArrayWhenSelectedPopulated": ["alpha, beta; ; gamma", "back\\slash (paren)"],
         "keywordScalarWhenSelectedPopulated": Field.keywords.populatedTarget,
         "keywordArrayCodec": "SelectedContentAuthoring.mm metadata: componentsJoinedByString comma-space; no split-token equivalence",
         "keywordEmptyTokenLimit": "Empty ARRAY ITEM unsupported (validate requires nonempty); empty-token delimiters remain inside one nonempty scalar item. [] writes present-empty; nil removes.",
         "selectedPhysicalPageOrder": plan.geometry == nil ? [] : [3, 1],
         "deltaAffectedPageOrdinals": plan.geometry == nil ? [] : [2, 0],
         "metadataScope": "document Info, no page paint edit; affectedPageIDs=[] is EditorCommand.affectedPages contract, NOT page-one fallback",
         "expectedMediaBoxes": (0..<3).map { boxArray(plan.boxes(ordinal: $0).mediaBox) },
         "expectedCropBoxes": (0..<3).map { boxArray(plan.boxes(ordinal: $0).cropBox) },
         "expectedRawPDFMediaBoxes": (0..<3).map { rawBoxArray(plan.boxes(ordinal: $0).mediaBox) },
         "expectedRawPDFCropBoxes": (0..<3).map { rawBoxArray(plan.boxes(ordinal: $0).cropBox) },
         "boxArrayMeaning": "x,y,width,height; raw PDF arrays are x0,y0,x1,y1",
         "originalBlueRectanglesXYWH": blueRects, "geometryScaling": "NONE; original content coordinates and encoded streams must stay exact",
         "retainedProperties": "all pages/resources/Contents/filter/DecodeParms/encoded streams/global aliases/Rotate/Trim/Art/Bleed/Annots/XMP absence/Lang/private catalog/trailer ID/unknown Info",
         "nativeOutcome": "NOT_INFERRED", "allQ2Accepted": false]
    }
    static let privateInfoLiteral = ["Creator": "literal-author", "Producer": "retained-producer",
        "CreationDate": "D:20260101000000Z", "MetadataPrivate": "info-kept", "PrivateInfo": "private-canary"]
    static func boxArray(_ r: PDFRect) -> [Double] { [r.x, r.y, r.width, r.height] }
    static func rawBoxArray(_ r: PDFRect) -> [Double] { [r.x, r.y, r.x + r.width, r.y + r.height] }

    struct Files: Sendable {
        let root: URL, source: Data
        var sourceURL: URL { root.appendingPathComponent("original.pdf") }
        var aliasURL: URL { root.appendingPathComponent("source-alias.pdf") }
        var collisionURL: URL { root.appendingPathComponent("existing-owned-destination.pdf") }
        var destination: URL { root.appendingPathComponent("published-new-copy.pdf") }
        func finish() throws { try FileManager.default.removeItem(at: root) }
    }
    static func make(_ profile: SourceProfile) throws -> Files {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T038-metadata-geometry-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let files = Files(root: root, source: sourcePDF(profile))
        do {
            let fd = Darwin.open(files.sourceURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
            let owner = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            let writeResult = Result { try owner.write(contentsOf: files.source); try require(fchmod(fd, 0o400) == 0) }
            do { try owner.close() } catch { throw OperationError(code: .recoveryRequired) }
            try writeResult.get()
            let collisionFD = Darwin.open(files.collisionURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard collisionFD >= 0 else { throw OperationError(code: .verificationFailed) }
            let collision = FileHandle(fileDescriptor: collisionFD, closeOnDealloc: false)
            let collisionResult = Result { try collision.write(contentsOf: d("T038 protected existing owned destination\n")) }
            do { try collision.close() } catch { throw OperationError(code: .recoveryRequired) }
            try collisionResult.get()
            try FileManager.default.createSymbolicLink(at: files.aliasURL, withDestinationURL: files.sourceURL)
            return files
        } catch { try? files.finish(); throw error }
    }
    /// Classic literal source only. Form aliases/Font aliases refer to ONE
    /// original object each across ALL pages. No PDFKit input generation.
    static func sourcePDF(_ profile: SourceProfile) -> Data {
        let resource = "/Resources << /Font << /Keep 11 0 R /KeepAlias 11 0 R >> /XObject << /Unused 10 0 R /Alias 10 0 R >> >>"
        func page(_ content: Int) -> Data {
            d("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [0 0 300 400] /BleedBox [1 1 299 399] /TrimBox [2 2 298 398] /ArtBox [3 3 297 397] /Rotate 0 \(resource) /Contents \(content) 0 R >>")
        }
        func paint(_ i: Int) -> Data { d("q 0 0 1 rg " + blueRects[i].map(String.init).joined(separator: " ") + " re f Q\n") }
        let info: String
        if profile == .noInfo { info = "(unreachable-noninfo-canary)" } // TRAILER /Info truly absent; no invented empty Info dictionary
        else {
            let known = sourceKnown(profile)
            info = "<< " + Field.allCases.map { "/" + $0.rawValue + " (" + known[$0.rawValue]! + ")" }.joined(separator: " ")
                + " /Creator (literal-author) /Producer (retained-producer) /CreationDate (D:20260101000000Z) /MetadataPrivate (info-kept) /PrivateInfo (private-canary) >>"
        }
        let objects = [
            d("<< /Type /Catalog /Pages 2 0 R /Lang (en) /T038Private << /Canary (catalog) >> >>"),
            d("<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>"), page(6), page(7), page(9),
            stream(paint(0)), stream(paint(1), fields: "/DecodeParms null"), d(info), stream(paint(2)),
            stream(encodedCanary(), fields: "/Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << >> /Filter /FlateDecode /DecodeParms null /T038Private (encoded-unused)"),
            d("<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>")]
        var bytes = d("%PDF-1.7\n"), offsets: [Int] = []
        for (i, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(d("\(i + 1) 0 obj\n")); bytes.append(object); bytes.append(d("\nendobj\n"))
        }
        let xref = bytes.count
        bytes.append(d("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"))
        for offset in offsets { bytes.append(d(String(format: "%010d 00000 n \n", offset))) }
        bytes.append(d("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R" + (profile == .noInfo ? "" : " /Info 8 0 R")
            + " /ID [<0011223344556677> <8899AABBCCDDEEFF>] >>\nstartxref\n\(xref)\n%%EOF\n"))
        return bytes
    }
    private static func encodedCanary() -> Data {
        let payload = d("q 0 1 0 rg 0 0 1 1 re f Q\n"), n = payload.count, complement = 65535 - n
        var bytes = Data([0x78, 0x01, 0x01, UInt8(n & 255), UInt8(n >> 8), UInt8(complement & 255), UInt8(complement >> 8)])
        bytes.append(payload)
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in payload { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        let checksum = (b << 16) | a
        bytes.append(contentsOf: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: checksum >> $0) })
        return bytes
    }
    private static func stream(_ bytes: Data, fields: String = "") -> Data {
        var result = d("<< /Length \(bytes.count) \(fields) >>\nstream\n")
        result.append(bytes); result.append(d("\nendstream")); return result
    }
    static func d(_ text: String) -> Data { Data(text.utf8) }
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func read(_ url: URL) throws -> Data {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
        let owner = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let result = Result {
            var s = stat()
            try require(fstat(fd, &s) == 0 && s.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) && s.st_size >= 0 && s.st_size <= WorkerTransportCodec.maximumStageBytes)
            let bytes = try owner.readToEnd() ?? Data(); try require(bytes.count == s.st_size)
            return bytes
        }
        do { try owner.close() } catch { throw OperationError(code: .recoveryRequired) }
        return try result.get()
    }
    static func inventory(_ root: URL) throws -> [String: String] {
        let fm = FileManager.default, iterator = try XCTUnwrap(fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]))
        var result: [String: String] = [:]
        for case let url as URL in iterator {
            let key = String(url.path.dropFirst(root.path.count + 1))
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if properties.isSymbolicLink == true {
                try require(fm.destinationOfSymbolicLink(atPath: url.path) == root.appendingPathComponent("original.pdf").path)
                result[key] = "symlink:original.pdf"
            } else if properties.isRegularFile == true { result[key] = hash(try read(url)) }
        }
        return result
    }
    static func sourceMode(_ files: Files) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: files.sourceURL.path)
        let mode = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
        try require(mode == 0o400); return mode
    }
    static func rootMode(_ files: Files) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: files.root.path)
        let mode = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
        try require(mode == 0o700 && attributes[.type] as? FileAttributeType == .typeDirectory)
        return mode
    }
    static func outputMode(_ files: Files) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: files.destination.path)
        let mode = try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
        try require(mode == 0o600); return mode
    }
    static func require(_ condition: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        guard condition else { XCTFail("T038 literal metadata/geometry assertion failed", file: file, line: line); throw OperationError(code: .verificationFailed) }
    }

    struct Info: Codable, Sendable, Equatable {
        let present: Bool, known: [String: String], completeRawObjectRoles: [String: String]
        var keys: Set<String> { Set(completeRawObjectRoles.keys) }
    }
    struct Observation: Codable, Sendable {
        let sha256: String, byteCount: Int, info: Info, cgKnown: [String: String], pdfKitDisplayKnown: [String: String]
        let geometry: [PageGeometry], pageText: [String], rasterRGBHashes72And144: [String], retainedGraphExact: Bool
        let aliasTopology: String, streamScope: String, consumerLimits: String
    }
    /// All native objects die inside this synchronous detached-call boundary;
    /// ONLY immutable Sendable values leave it. Raw syntax proves presence and
    /// exact whole Info preservation; CG decodes string bytes, PDFKit is a
    /// separate DISPLAY projection and may omit present-empty values.
    static func info(_ bytes: Data) throws -> Info {
        let syntax = try T035PDFSyntax(bytes)
        let cg = try XCTUnwrap(CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) })
        return try info(syntax, cg)
    }
    private static func info(_ syntax: T035PDFSyntax, _ cg: CGPDFDocument) throws -> Info {
        guard let raw = syntax.trailer[d("Info")] else {
            try require(cg.info == nil); return Info(present: false, known: [:], completeRawObjectRoles: [:])
        }
        let dictionary = try syntax.dictionary(raw), cgInfo = try XCTUnwrap(cg.info)
        var roles: [String: String] = [:], known: [String: String] = [:]
        for (key, value) in dictionary {
            let name = String(decoding: key, as: UTF8.self)
            roles[name] = try rawRole(value, syntax: syntax)
            if Field.allCases.contains(where: { $0.rawValue == name }) {
                guard case .string = try syntax.resolve(value) else { throw OperationError(code: .verificationFailed) }
                var string: CGPDFStringRef?
                try require(CGPDFDictionaryGetString(cgInfo, name, &string))
                known[name] = try XCTUnwrap(CGPDFStringCopyTextString(XCTUnwrap(string))) as String
            }
        }
        return Info(present: true, known: known, completeRawObjectRoles: roles)
    }
    private static func rawRole(_ value: T035PDFValue, syntax: T035PDFSyntax, depth: Int = 0) throws -> String {
        try require(depth < 32)
        switch try syntax.resolve(value) {
        case .string(let bytes): return "string:" + bytes.map { String(format: "%02x", $0) }.joined()
        case .name(let bytes): return "name:" + String(decoding: bytes, as: UTF8.self)
        case .number(let token): return "number:" + token
        case .null: return "null"
        case .boolean(let flag): return "boolean:" + String(flag)
        case .array(let items): return "array:[" + (try items.map { try rawRole($0, syntax: syntax, depth: depth + 1) }).joined(separator: ",") + "]"
        case .dictionary(let fields):
            return "dictionary:{" + (try fields.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }).map {
                String(decoding: $0, as: UTF8.self) + "=" + (try rawRole(fields[$0]!, syntax: syntax, depth: depth + 1))
            }).joined(separator: ",") + "}"
        case .stream(let fields, let bytes): return "stream:" + hash(bytes) + ":" + (try rawRole(.dictionary(fields), syntax: syntax, depth: depth + 1))
        case .reference: throw OperationError(code: .verificationFailed)
        }
    }
    static func checkSource(_ bytes: Data, plan: Case) throws -> Observation {
        let actual = try info(bytes)
        try require(actual.present == (plan.source != .noInfo) && actual.known == sourceKnown(plan.source))
        try require(actual.keys == Set(sourceKnown(plan.source).keys).union(plan.source == .noInfo ? [] : privateInfoKeys))
        // Prove EMPTY source string bytes, especially Keywords scalar, rather
        // than trusting a convenience API's missing/empty display equivalence.
        if plan.source == .presentEmpty {
            for field in Field.allCases { try require(actual.completeRawObjectRoles[field.rawValue] == "string:") }
        }
        if plan.source != .noInfo {
            for (key, value) in privateInfoLiteral {
                let expectedRaw = "string:" + d(value).map { String(format: "%02x", $0) }.joined()
                try require(actual.completeRawObjectRoles[key] == expectedRaw)
            }
        }
        return try observe(bytes, original: bytes, plan: plan, changed: false, geometryIntent: plan)
    }
    static func check(_ bytes: Data, original: Data, plan: Case) throws -> Observation {
        try Graph(original, bytes, plan: plan).compare()
        return try observe(bytes, original: original, plan: plan, changed: true, geometryIntent: plan)
    }
    struct LossControl: Sendable {
        let bytes: Data, originalSHA256: String, alteredSHA256: String
        let changedByteCount: Int, actualRefusalCode: String
    }
    /// An exact-length mutation of a COPY of the actual canonical bytes. This
    /// is ONLY an unpublished oracle-sensitivity dataset, never a worker reply,
    /// candidate/stage/adoption or positive saved output. Xref stays valid.
    static func catalogLossControl(_ bytes: Data, original: Data, plan: Case) throws -> LossControl {
        let marker = d("(catalog)"), replacement = d("(catal0g)")
        let range = try XCTUnwrap(bytes.range(of: marker))
        try require(bytes.range(of: marker, options: [], in: range.upperBound..<bytes.endIndex) == nil)
        var altered = bytes
        altered.replaceSubrange(range, with: replacement)
        try require(altered.count == bytes.count && altered != bytes)
        let parsed = try T035PDFSyntax(altered)
        try require(parsed.pageReferences().count == 3 && info(altered) == info(bytes))
        var refusal: OperationErrorCode?
        do { try Graph(original, altered, plan: plan).compare() }
        catch { refusal = (error as? OperationError)?.code }
        try require(refusal == .verificationFailed)
        let changed = zip(bytes, altered).filter { $0.0 != $0.1 }.count
        try require(changed == 1)
        return LossControl(bytes: altered, originalSHA256: hash(bytes), alteredSHA256: hash(altered),
            changedByteCount: changed, actualRefusalCode: try XCTUnwrap(refusal).rawValue)
    }
    private static func observe(_ bytes: Data, original: Data, plan: Case, changed: Bool, geometryIntent: Case) throws -> Observation {
        let syntax = try T035PDFSyntax(bytes)
        let cg = try XCTUnwrap(CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) })
        let kit = try XCTUnwrap(PDFDocument(data: bytes)), metadata = try info(syntax, cg)
        let expected = changed ? plan.expectedKnown : sourceKnown(plan.source)
        try require(cg.numberOfPages == 3 && kit.pageCount == 3 && metadata.known == expected)
        try require(metadata.present == (changed ? plan.expectedInfoPresent : plan.source != .noInfo))
        if changed { try require(metadata.keys == plan.expectedAllInfoKeys) }
        var cgKnown: [String: String] = [:]
        if let dictionary = cg.info {
            for field in Field.allCases {
                var value: CGPDFStringRef?
                if CGPDFDictionaryGetString(dictionary, field.rawValue, &value), let value {
                    cgKnown[field.rawValue] = try XCTUnwrap(CGPDFStringCopyTextString(value)) as String
                }
            }
        }
        try require(cgKnown == expected)
        var display: [String: String] = [:]
        for (field, attribute) in [(Field.title, PDFDocumentAttribute.titleAttribute), (.author, .authorAttribute), (.subject, .subjectAttribute)] {
            if let value = kit.documentAttributes?[attribute] as? String { display[field.rawValue] = value }
            if let value = expected[field.rawValue], !value.isEmpty { try require(display[field.rawValue] == value) }
            if expected[field.rawValue] == nil { try require(display[field.rawValue] == nil) }
        }
        // Keywords convenience array may split commas/semicolons: record only,
        // NEVER use that array or a rejoined form as authoritative raw scalar.
        if let values = kit.documentAttributes?[PDFDocumentAttribute.keywordsAttribute] as? [String] { display["Keywords-convenience-array-JSON"] = String(decoding: try JSONEncoder().encode(values), as: UTF8.self) }
        var geometry: [PageGeometry] = [], text: [String] = [], hashes: [String] = []
        let refs = try syntax.pageReferences()
        for ordinal in 0..<3 {
            let page = try XCTUnwrap(cg.page(at: ordinal + 1)), kitPage = try XCTUnwrap(kit.page(at: ordinal))
            let expectedGeometry = changed ? geometryIntent.boxes(ordinal: ordinal) : PageGeometry(mediaBox: originalBox, cropBox: originalBox, rotationDegrees: 0)
            let actual = PageGeometry(mediaBox: rect(page.getBoxRect(.mediaBox)), cropBox: rect(page.getBoxRect(.cropBox)), rotationDegrees: Int(page.rotationAngle))
            try require(actual == expectedGeometry && kitPage.bounds(for: .mediaBox) == cgRect(expectedGeometry.mediaBox)
                && kitPage.bounds(for: .cropBox) == cgRect(expectedGeometry.cropBox) && kitPage.rotation == 0)
            geometry.append(actual); text.append(kitPage.string ?? ""); try require(text.last == "")
            // Decoded ACTUAL paint inventory, independent of metadata DTO/tile.
            let pd = try syntax.dictionary(.reference(refs[ordinal]))
            let contents = try syntax.resolve(XCTUnwrap(pd[d("Contents")]))
            guard case .stream(let fields, let raw) = contents else { throw OperationError(code: .verificationFailed) }
            let expectedPaint = d("q 0 0 1 rg " + blueRects[ordinal].map(String.init).joined(separator: " ") + " re f Q\n")
            try require(syntax.decodedStream(raw, dictionary: fields) == expectedPaint)
            for scale in [1, 2] {
                let raster = try raster(page, box: actual.cropBox, scale: scale)
                let literalRGB = literalPixels(ordinal: ordinal, box: actual.cropBox, scale: scale)
                try require(raster == literalRGB)
                hashes.append(hash(raster))
                if !changed || plan.geometry == nil || ordinal == 1 {
                    let oldCG = try XCTUnwrap(CGDataProvider(data: original as CFData).flatMap { CGPDFDocument($0) })
                    let oldPage = try XCTUnwrap(oldCG.page(at: ordinal + 1))
                    try require(raster == T038MetadataGeometryRoundTripFixture.raster(oldPage, box: originalBox, scale: scale))
                }
            }
        }
        return Observation(sha256: hash(bytes), byteCount: bytes.count, info: metadata, cgKnown: cgKnown, pdfKitDisplayKnown: display,
            geometry: geometry, pageText: text, rasterRGBHashes72And144: hashes, retainedGraphExact: changed,
            aliasTopology: "Comparison rule on changed output: one GLOBAL bijection across ORIGINAL root/page/resource references; two Form names and two Font names across all three pages",
            streamScope: "Strict exact retained stream dictionaries including Filter and DecodeParms presence AND encoded bytes; no null/absence waiver",
            consumerLimits: "CG/PDFKit + bounded T035 classic syntax only; no external pypdf/Poppler/reportlab execution or calibration. Tile RGBA is admission only. No CJK text-edit profile claim.")
    }
    static func normalizedDisplay(_ raw: Info) -> MetadataFieldsValue {
        // Current editor(.metadata) reads CG strings directly; empty fields are
        // retained today. This assertion is independent of PDFKit display DTOs.
        let keywords = raw.known["Keywords"].map { $0.isEmpty ? [] : [$0] }
        return .init(title: raw.known["Title"], author: raw.known["Author"], subject: raw.known["Subject"], keywords: keywords)
    }
    private static func rect(_ r: CGRect) -> PDFRect { .init(x: r.minX, y: r.minY, width: r.width, height: r.height) }
    private static func cgRect(_ r: PDFRect) -> CGRect { CGRect(x: r.x, y: r.y, width: r.width, height: r.height) }
    private static func raster(_ page: CGPDFPage, box: PDFRect, scale: Int) throws -> Data {
        let width = Int(box.width) * scale, height = Int(box.height) * scale
        var rgba = Data(count: width * height * 4)
        try rgba.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setShouldAntialias(false); context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale)); context.translateBy(x: -box.x, y: -box.y)
            context.clip(to: cgRect(box)); context.drawPDFPage(page)
        }
        var rgb = Data(capacity: width * height * 3)
        for i in stride(from: 0, to: rgba.count, by: 4) { rgb.append(contentsOf: rgba[i..<(i + 3)]) }
        return rgb
    }
    private static func literalPixels(ordinal: Int, box: PDFRect, scale: Int) -> Data {
        let width = Int(box.width) * scale, height = Int(box.height) * scale, r = blueRects[ordinal]
        var bytes = Data(capacity: width * height * 3)
        for row in 0..<height {
            let y = box.y + Double(height - 1 - row) / Double(scale)
            for col in 0..<width {
                let x = box.x + Double(col) / Double(scale)
                let blue = x >= Double(r[0]) && x < Double(r[0] + r[2]) && y >= Double(r[1]) && y < Double(r[1] + r[3])
                bytes.append(contentsOf: blue ? [0, 0, 255] : [255, 255, 255])
            }
        }
        return bytes
    }

    /// Compare the whole ORIGINAL graph with a single bijective alias map.
    /// Only selected Info key OR selected Media/Crop fields are excluded from
    /// equality, then those exact intended values are independently observed.
    private final class Graph {
        let before: T035PDFSyntax, after: T035PDFSyntax, plan: Case
        var forward: [T035PDFReference: T035PDFReference] = [:], reverse: [T035PDFReference: T035PDFReference] = [:]
        var visited = Set<T035PDFReference>()
        init(_ original: Data, _ current: Data, plan: Case) throws { before = try T035PDFSyntax(original); after = try T035PDFSyntax(current); self.plan = plan }
        // Expected paired-loss rejection must THROW without recording a
        // spurious XCTest failure. Positive failures still escape the caller.
        private func ensure(_ condition: Bool) throws {
            guard condition else { throw OperationError(code: .verificationFailed) }
        }
        func compare() throws {
            let bp = try before.pageReferences(), ap = try after.pageReferences()
            try ensure(bp.count == 3 && ap.count == 3)
            try bindValue(before.root, after.root)
            for i in 0..<3 { try bind(bp[i], ap[i]) }
            try fields(before.trailer, after.trailer, excluding: ["Size", "Root", "Info"])
            let bc = try before.dictionary(before.root), ac = try after.dictionary(after.root)
            try fields(bc, ac, excluding: ["Pages"])
            let bt = try XCTUnwrap(bc[d("Pages")]), at = try XCTUnwrap(ac[d("Pages")])
            try bindValue(bt, at); try fields(before.dictionary(bt), after.dictionary(at), excluding: ["Kids"])
            let oldInfo = try before.trailer[d("Info")].map { try before.dictionary($0) } ?? [:]
            let newInfo = try after.trailer[d("Info")].map { try after.dictionary($0) } ?? [:]
            if let old = before.trailer[d("Info")], let new = after.trailer[d("Info")] { try bindValue(old, new) }
            if let field = plan.field {
                try fields(oldInfo, newInfo, excluding: [field.rawValue])
            } else {
                try ensure((before.trailer[d("Info")] == nil) == (after.trailer[d("Info")] == nil))
                try fields(oldInfo, newInfo, excluding: [])
            }
            try ensure(Set(newInfo.keys.map { String(decoding: $0, as: UTF8.self) }) == plan.expectedAllInfoKeys)
            for i in 0..<3 {
                let old = try before.dictionary(.reference(bp[i])), new = try after.dictionary(.reference(ap[i]))
                let exceptions: Set<String>
                if plan.geometry != nil && ordinals.contains(i) {
                    exceptions = plan.mediaOption == nil ? ["Parent", "CropBox"] : ["Parent", "MediaBox", "CropBox"]
                } else { exceptions = ["Parent"] }
                try fields(old, new, excluding: exceptions)
                try bindValue(XCTUnwrap(old[d("Parent")]), XCTUnwrap(new[d("Parent")]))
                if plan.geometry != nil && ordinals.contains(i) {
                    for (key, rect) in [("MediaBox", plan.boxes(ordinal: i).mediaBox), ("CropBox", plan.boxes(ordinal: i).cropBox)] {
                        let values = try after.array(XCTUnwrap(new[d(key)]))
                        let numbers = try values.map { value -> Double in
                            guard case .number(let token) = try after.resolve(value), let n = Double(token) else { throw OperationError(code: .verificationFailed) }; return n
                        }
                        try ensure(numbers == [rect.x, rect.y, rect.x + rect.width, rect.y + rect.height])
                    }
                }
            }
        }
        func bindValue(_ a: T035PDFValue, _ b: T035PDFValue) throws {
            guard case .reference(let x) = a, case .reference(let y) = b else { throw OperationError(code: .verificationFailed) }; try bind(x, y)
        }
        func bind(_ a: T035PDFReference, _ b: T035PDFReference) throws {
            if let found = forward[a] { try ensure(found == b) }; if let found = reverse[b] { try ensure(found == a) }
            forward[a] = b; reverse[b] = a
        }
        func fields(_ a: [Data: T035PDFValue], _ b: [Data: T035PDFValue], excluding: Set<String>) throws {
            let left = a.filter { !excluding.contains(String(decoding: $0.key, as: UTF8.self)) }
            let right = b.filter { !excluding.contains(String(decoding: $0.key, as: UTF8.self)) }
            try ensure(Set(left.keys) == Set(right.keys))
            for (key, value) in left { try equal(value, XCTUnwrap(right[key])) }
        }
        func equal(_ a: T035PDFValue, _ b: T035PDFValue, depth: Int = 0) throws {
            try ensure(depth < 32)
            if case .reference(let x) = a {
                guard case .reference(let y) = b else { throw OperationError(code: .verificationFailed) }
                try bind(x, y); if !visited.insert(x).inserted { return }
            } else if case .reference = b { throw OperationError(code: .verificationFailed) }
            switch (try before.resolve(a), try after.resolve(b)) {
            case (.dictionary(let x), .dictionary(let y)):
                try ensure(Set(x.keys) == Set(y.keys)); for (key, value) in x { try equal(value, XCTUnwrap(y[key]), depth: depth + 1) }
            case (.array(let x), .array(let y)):
                try ensure(x.count == y.count); for i in x.indices { try equal(x[i], y[i], depth: depth + 1) }
            case (.stream(let x, let rawX), .stream(let y, let rawY)):
                try ensure(rawX == rawY)
                // Same measured, independently calibrated stream-only rule as
                // the presentation oracle: null means no decoder parameters.
                // No other key, real parameter, Filter or payload is waived.
                var sourceFields = x
                if x[d("DecodeParms")] == .null && y[d("DecodeParms")] == nil {
                    sourceFields.removeValue(forKey: d("DecodeParms"))
                }
                try equal(.dictionary(sourceFields), .dictionary(y), depth: depth + 1)
            case (let x, let y): try ensure(x == y)
            }
        }
    }
}
