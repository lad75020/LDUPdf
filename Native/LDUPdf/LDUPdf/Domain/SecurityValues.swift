import Foundation
import CryptoKit

nonisolated enum SecurityWireJSON {
    nonisolated static func rejectDuplicateObjectKeys(_ data: Data) throws(OperationError) {
        guard data.count <= WorkerTransportCodec.maximumWireBytes else { throw OperationError(code: .resourceLimit) }
        var parser = Parser(bytes: Array(data))
        try parser.value(depth: 0)
        guard parser.token() == nil else { throw OperationError(code: .unsupportedContent) }
    }

    private nonisolated struct Parser {
        let bytes: [UInt8]
        var index = 0
        nonisolated var current: UInt8? { index < bytes.count ? bytes[index] : nil }

        nonisolated mutating func token() -> UInt8? {
            while let current, current == 32 || current == 9 || current == 10 || current == 13 { index += 1 }
            return current
        }

        nonisolated mutating func take(_ byte: UInt8) -> Bool {
            guard current == byte else { return false }
            index += 1
            return true
        }

        nonisolated mutating func value(depth: Int) throws(OperationError) {
            switch token() {
            case 123: try container(depth: depth, object: true)
            case 91: try container(depth: depth, object: false)
            case 34: _ = try string()
            case 116: try literal("true")
            case 102: try literal("false")
            case 110: try literal("null")
            default: try number()
            }
        }

        nonisolated mutating func container(depth: Int, object: Bool) throws(OperationError) {
            guard depth < 64 else { throw OperationError(code: .unsupportedContent) }
            index += 1
            let close: UInt8 = object ? 125 : 93
            var keys: Set<String> = []
            _ = token()
            if take(close) { return }
            while true {
                if object {
                    _ = token()
                    let key = try string()
                    guard keys.insert(key).inserted, token() == 58 else { throw OperationError(code: .unsupportedContent) }
                    index += 1
                }
                try value(depth: depth + 1)
                _ = token()
                if take(close) { return }
                guard take(44) else { throw OperationError(code: .unsupportedContent) }
            }
        }

        nonisolated mutating func string() throws(OperationError) -> String {
            let start = index
            guard take(34) else { throw OperationError(code: .unsupportedContent) }
            var escaped = false
            while let byte = current {
                index += 1
                if byte == 34 {
                    if escaped {
                        do { return try JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) }
                        catch { throw OperationError(code: .unsupportedContent) }
                    }
                    guard let string = String(bytes: bytes[(start + 1)..<(index - 1)], encoding: .utf8) else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    return string
                }
                guard byte >= 32 else { throw OperationError(code: .unsupportedContent) }
                if byte == 92 {
                    guard current != nil else { throw OperationError(code: .unsupportedContent) }
                    escaped = true
                    index += 1
                }
            }
            throw OperationError(code: .unsupportedContent)
        }

        nonisolated mutating func literal(_ text: String) throws(OperationError) {
            for byte in text.utf8 where !take(byte) { throw OperationError(code: .unsupportedContent) }
        }

        nonisolated mutating func digits() -> Bool {
            let start = index
            while let current, (48...57).contains(current) { index += 1 }
            return index > start
        }

        nonisolated mutating func number() throws(OperationError) {
            _ = take(45)
            if !take(48), !digits() { throw OperationError(code: .unsupportedContent) }
            if take(46), !digits() { throw OperationError(code: .unsupportedContent) }
            if take(101) || take(69) {
                if !take(43) { _ = take(45) }
                guard digits() else { throw OperationError(code: .unsupportedContent) }
            }
        }
    }
}

private nonisolated enum SecurityAdmission {
    nonisolated static func container(_ decoder: any Decoder, _ keys: Set<String>) throws
        -> KeyedDecodingContainer<FoundationValueKey> {
        let container = try FoundationValueAdmission.container(decoder, keys: keys)
        try WorkerTransportCodec.refuseNulls(container)
        return container
    }

    nonisolated static func tag(_ container: KeyedDecodingContainer<FoundationValueKey>) throws(OperationError)
        -> FoundationValueKey {
        guard container.allKeys.count == 1, let key = container.allKeys.first else {
            throw OperationError(code: .unsupportedContent)
        }
        return key
    }

    nonisolated static func array<Element: Decodable>(_ type: Element.Type,
        in container: KeyedDecodingContainer<FoundationValueKey>, _ key: String, limit: Int,
        overflow: OperationErrorCode = .resourceLimit
    ) throws -> [Element] {
        var values = try container.nestedUnkeyedContainer(forKey: FoundationValueKey(key))
        guard (values.count ?? 0) <= limit else { throw OperationError(code: overflow) }
        var result: [Element] = []
        while !values.isAtEnd {
            guard result.count < limit else { throw OperationError(code: overflow) }
            result.append(try values.decode(type))
        }
        return result
    }

    // Aggregate owners check their budget before performing geometry checks.
    nonisolated static func decodeMarks(in fields: KeyedDecodingContainer<FoundationValueKey>) throws -> [RedactionMark] {
        var values = try fields.nestedUnkeyedContainer(forKey: FoundationValueKey("marks"))
        guard (values.count ?? 0) <= 256 else { throw OperationError(code: .resourceLimit) }
        var marks: [RedactionMark] = []
        while !values.isAtEnd {
            guard marks.count < 256 else { throw OperationError(code: .resourceLimit) }
            marks.append(try RedactionMark(from: values.superDecoder(), validateTarget: false))
        }
        return marks
    }

    fileprivate nonisolated struct ExactFixed: Comparable, Hashable, Sendable {
        private static let limbCount = 20
        static let zero = Self(negative: false, limbs: Array(repeating: 0, count: limbCount))
        let negative: Bool
        let limbs: [UInt64]

        private nonisolated init(negative: Bool, limbs: [UInt64]) {
            let isZero = limbs.allSatisfy { $0 == 0 }
            self.negative = isZero ? false : negative
            self.limbs = limbs
        }

        nonisolated init(_ value: Double) {
            if value == 0 {
                self = .zero
                return
            }
            let raw = value.bitPattern
            let neg = (raw >> 63) != 0
            let expBits = Int((raw >> 52) & 0x7FF)
            let fracBits = raw & ((UInt64(1) << 52) - 1)
            let mantissa: UInt64 = expBits == 0 ? fracBits : ((UInt64(1) << 52) | fracBits)
            let shift = expBits == 0 ? 0 : (expBits - 1)
            var words = Array(repeating: UInt64(0), count: Self.limbCount)
            let wordIndex = shift / 64
            let bitOffset = shift % 64
            if wordIndex < Self.limbCount {
                words[wordIndex] = mantissa << bitOffset
                if bitOffset > 0, wordIndex + 1 < Self.limbCount {
                    words[wordIndex + 1] = mantissa >> (64 - bitOffset)
                }
            }
            self.init(negative: neg, limbs: words)
        }

        private nonisolated static func compareMagnitude(_ lhs: [UInt64], _ rhs: [UInt64]) -> Int {
            for i in stride(from: limbCount - 1, through: 0, by: -1) where lhs[i] != rhs[i] {
                return lhs[i] < rhs[i] ? -1 : 1
            }
            return 0
        }

        private nonisolated static func addMagnitude(_ lhs: [UInt64], _ rhs: [UInt64]) -> [UInt64] {
            var out = Array(repeating: UInt64(0), count: limbCount)
            var carry: UInt64 = 0
            for i in 0..<limbCount {
                let (s1, o1) = lhs[i].addingReportingOverflow(rhs[i])
                let (s2, o2) = s1.addingReportingOverflow(carry)
                out[i] = s2
                carry = (o1 ? 1 : 0) + (o2 ? 1 : 0)
            }
            return out
        }

        private nonisolated static func subMagnitude(_ larger: [UInt64], _ smaller: [UInt64]) -> [UInt64] {
            var out = Array(repeating: UInt64(0), count: limbCount)
            var borrow: UInt64 = 0
            for i in 0..<limbCount {
                let (d1, b1) = larger[i].subtractingReportingOverflow(smaller[i])
                let (d2, b2) = d1.subtractingReportingOverflow(borrow)
                out[i] = d2
                borrow = (b1 ? 1 : 0) + (b2 ? 1 : 0)
            }
            return out
        }

        nonisolated static func + (lhs: Self, rhs: Self) -> Self {
            if lhs.negative == rhs.negative {
                return Self(negative: lhs.negative, limbs: addMagnitude(lhs.limbs, rhs.limbs))
            }
            let cmp = compareMagnitude(lhs.limbs, rhs.limbs)
            if cmp == 0 { return .zero }
            return cmp > 0
                ? Self(negative: lhs.negative, limbs: subMagnitude(lhs.limbs, rhs.limbs))
                : Self(negative: rhs.negative, limbs: subMagnitude(rhs.limbs, lhs.limbs))
        }

        nonisolated static func - (lhs: Self, rhs: Self) -> Self {
            lhs + Self(negative: !rhs.negative, limbs: rhs.limbs)
        }

        nonisolated static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.negative != rhs.negative { return lhs.negative }
            let cmp = compareMagnitude(lhs.limbs, rhs.limbs)
            return lhs.negative ? (cmp > 0) : (cmp < 0)
        }

        nonisolated func scaledByDPI(_ dpi: Int) -> (floor: Int, ceil: Int) {
            var prod = Array(repeating: UInt64(0), count: Self.limbCount)
            var carry: UInt64 = 0
            let factor = UInt64(dpi)
            for i in 0..<Self.limbCount {
                let (hi, lo) = limbs[i].multipliedFullWidth(by: factor)
                let (sum, over) = lo.addingReportingOverflow(carry)
                prod[i] = sum
                carry = hi + (over ? 1 : 0)
            }
            var quot = Array(repeating: UInt64(0), count: Self.limbCount)
            var rem: UInt64 = 0
            for i in stride(from: Self.limbCount - 1, through: 0, by: -1) {
                let (q, r) = UInt64(72).dividingFullWidth((high: rem, low: prod[i]))
                quot[i] = q
                rem = r
            }
            let floorInt = Int((quot[16] >> 50) | (quot[17] << 14))
            let hasFraction = rem != 0 || (quot[16] & ((UInt64(1) << 50) - 1)) != 0 || quot[0..<16].contains(where: { $0 != 0 })
            return (floorInt, hasFraction ? (floorInt + 1) : floorInt)
        }
    }

    fileprivate nonisolated struct ExactBox: Hashable, Sendable {
        let minX: ExactFixed
        let maxX: ExactFixed
        let minY: ExactFixed
        let maxY: ExactFixed

        nonisolated init(minX: ExactFixed, maxX: ExactFixed, minY: ExactFixed, maxY: ExactFixed) {
            self.minX = minX
            self.maxX = maxX
            self.minY = minY
            self.maxY = maxY
        }

        nonisolated init(_ rect: PDFRect) {
            let x0 = ExactFixed(rect.x), y0 = ExactFixed(rect.y)
            self.minX = x0
            self.maxX = x0 + ExactFixed(rect.width)
            self.minY = y0
            self.maxY = y0 + ExactFixed(rect.height)
        }

        nonisolated init(_ quad: PDFQuad) {
            let xs = [quad.upperLeft.x, quad.upperRight.x, quad.lowerRight.x, quad.lowerLeft.x]
            let ys = [quad.upperLeft.y, quad.upperRight.y, quad.lowerRight.y, quad.lowerLeft.y]
            self.minX = ExactFixed(xs.min() ?? 0)
            self.maxX = ExactFixed(xs.max() ?? 0)
            self.minY = ExactFixed(ys.min() ?? 0)
            self.maxY = ExactFixed(ys.max() ?? 0)
        }

        nonisolated func intersects(_ other: Self) -> Bool {
            minX < other.maxX && other.minX < maxX && minY < other.maxY && other.minY < maxY
        }
    }

    private nonisolated enum CanonicalTargetKey: Hashable, Sendable {
        case region(PageID, ExactBox)
        case quads(PageID, Set<ExactBox>)
    }

    nonisolated static func marks(_ marks: [RedactionMark], allowEmpty: Bool = false) throws(OperationError) {
        guard marks.count <= 256 else { throw OperationError(code: .resourceLimit) }
        guard (allowEmpty || !marks.isEmpty), Set(marks.map(\.markID)).count == marks.count else {
            throw OperationError(code: .unsupportedContent)
        }
        // Charge every source primitive before any cross-mark geometry work.
        // Padded masks can coalesce, so their final count cannot bound this scan.
        let maximumPrimitivesPerPage = 256
        var remainingByPage: [PageID: Int] = [:]
        for mark in marks {
            let count: Int
            switch mark.target {
            case .region: count = 1
            case .quads(let quads): count = quads.count
            }
            let remaining = remainingByPage[mark.pageID, default: maximumPrimitivesPerPage]
            guard count <= remaining else { throw OperationError(code: .resourceLimit) }
            remainingByPage[mark.pageID] = remaining - count
        }
        var seenTargets: Set<CanonicalTargetKey> = []
        var seenPageRegions: [PageID: [ExactBox]] = [:]
        var seenPageQuadBoxes: [PageID: [ExactBox]] = [:]
        for mark in marks {
            try mark.target.validate()
            let key: CanonicalTargetKey
            switch mark.target {
            case .region(let rect):
                let box = ExactBox(rect)
                var regions = seenPageRegions[mark.pageID, default: []]
                guard !regions.contains(where: { $0.intersects(box) }) else {
                    throw OperationError(code: .unsupportedContent)
                }
                regions.append(box)
                seenPageRegions[mark.pageID] = regions
                key = .region(mark.pageID, box)
            case .quads(let quads):
                let boxes = quads.map(ExactBox.init)
                var pageBoxes = seenPageQuadBoxes[mark.pageID, default: []]
                for box in boxes {
                    guard !pageBoxes.contains(where: { $0.intersects(box) }) else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    pageBoxes.append(box)
                }
                seenPageQuadBoxes[mark.pageID] = pageBoxes
                key = .quads(mark.pageID, Set(boxes))
            }
            guard seenTargets.insert(key).inserted else { throw OperationError(code: .unsupportedContent) }
        }
    }

    nonisolated static func rect(_ rect: PDFRect) throws(OperationError) {
        guard rect.x.isFinite, rect.y.isFinite, rect.width.isFinite, rect.height.isFinite,
              (rect.x + rect.width).isFinite, (rect.y + rect.height).isFinite,
              abs(rect.x) <= 14_400, abs(rect.y) <= 14_400,
              rect.width > 0, rect.width <= 14_400, rect.height > 0, rect.height <= 14_400 else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    nonisolated static func canonicalHash(_ hash: String) throws(OperationError) {
        try FoundationValueAdmission.hash(hash)
        guard hash == hash.lowercased() else { throw OperationError(code: .unsupportedContent) }
    }

    nonisolated static func quad(_ quad: PDFQuad) throws(OperationError) {
        let p0 = quad.upperLeft, p1 = quad.upperRight, p2 = quad.lowerRight, p3 = quad.lowerLeft
        let points = [p0, p1, p2, p3]
        guard points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 14_400 && abs($0.y) <= 14_400 }) else {
            throw OperationError(code: .unsupportedContent)
        }
        let horizontalFirst = p0.y == p1.y && p1.x == p2.x && p2.y == p3.y && p3.x == p0.x && p0.x != p1.x && p1.y != p2.y
        let verticalFirst = p0.x == p1.x && p1.y == p2.y && p2.x == p3.x && p3.y == p0.y && p0.y != p1.y && p1.x != p2.x
        guard horizontalFirst || verticalFirst else { throw OperationError(code: .unsupportedContent) }
    }

    nonisolated static func geometry(_ source: PageGeometry) throws(OperationError) -> PageGeometry {
        guard [0, 90, 180, 270].contains(source.rotationDegrees) else { throw OperationError(code: .unsupportedContent) }
        let geometry = try source.validated()
        let crop = geometry.cropBox, media = geometry.mediaBox
        try rect(media)
        try rect(crop)
        let cropBox = ExactBox(crop), mediaBox = ExactBox(media)
        guard cropBox.minX >= mediaBox.minX, cropBox.minY >= mediaBox.minY,
              cropBox.maxX <= mediaBox.maxX, cropBox.maxY <= mediaBox.maxY else {
            throw OperationError(code: .unsupportedContent)
        }
        return geometry
    }

    nonisolated static func classes(_ classes: [SanitizationDataClass], allowEmpty: Bool = false) throws(OperationError) {
        guard (allowEmpty || !classes.isEmpty), classes.count <= SanitizationDataClass.allCases.count,
              Set(classes).count == classes.count else { throw OperationError(code: .unsupportedContent) }
    }
}

nonisolated struct ProtectionUsageRestrictions: Codable, Sendable, Equatable {
    let canCopy: Bool
    let canEdit: Bool
    let canAnnotate: Bool
    let canFill: Bool
    let canSign: Bool
    let canPrint: Bool
}

nonisolated extension ProtectionUsageRestrictions {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["canCopy", "canEdit", "canAnnotate", "canFill", "canSign", "canPrint"])
        self.init(canCopy: try fields.value(Bool.self, "canCopy"), canEdit: try fields.value(Bool.self, "canEdit"),
                  canAnnotate: try fields.value(Bool.self, "canAnnotate"), canFill: try fields.value(Bool.self, "canFill"),
                  canSign: try fields.value(Bool.self, "canSign"), canPrint: try fields.value(Bool.self, "canPrint"))
    }
}

nonisolated enum ProtectionAction: Codable, Sendable, Equatable {
    case apply(ProtectionUsageRestrictions)
    case remove

    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["apply", "remove"])
        let tag = try SecurityAdmission.tag(fields)
        if tag.stringValue == "apply" {
            self = .apply(try fields.decode(ProtectionUsageRestrictions.self, forKey: tag))
        } else {
            let payload = try fields.nestedContainer(keyedBy: FoundationValueKey.self, forKey: tag)
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: [])
            self = .remove
        }
    }

    nonisolated func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: FoundationValueKey.self)
        switch self {
        case .apply(let value): try fields.encode(value, forKey: FoundationValueKey("apply"))
        case .remove: _ = fields.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("remove"))
        }
    }
}

nonisolated struct ProtectCommand: Codable, Sendable, Equatable {
    let revisionID: RevisionID
    let command: ProtectionAction

    nonisolated func validate() throws(OperationError) {
        switch command {
        case .apply, .remove: break
        }
    }
}

nonisolated extension ProtectCommand {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["revisionID", "command"])
        self.init(revisionID: RevisionID(rawValue: try fields.value(FoundationUUIDPayload.self, "revisionID").rawValue),
                  command: try fields.value(ProtectionAction.self, "command"))
    }
}

private nonisolated struct SecurityRectPayload: Decodable {
    let value: PDFRect

    nonisolated init(from decoder: any Decoder) throws {
        try self.init(from: decoder, validateGeometry: true)
    }

    nonisolated init(from decoder: any Decoder, validateGeometry: Bool) throws {
        let fields = try SecurityAdmission.container(decoder, ["x", "y", "width", "height"])
        value = PDFRect(x: try fields.value(Double.self, "x"), y: try fields.value(Double.self, "y"),
                        width: try fields.value(Double.self, "width"), height: try fields.value(Double.self, "height"))
        if validateGeometry { try SecurityAdmission.rect(value) }
    }
}

private nonisolated struct SecurityGeometryPayload: Decodable {
    let value: PageGeometry

    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["mediaBox", "cropBox", "rotationDegrees"])
        value = PageGeometry(mediaBox: try fields.value(SecurityRectPayload.self, "mediaBox").value,
                             cropBox: try fields.value(SecurityRectPayload.self, "cropBox").value,
                             rotationDegrees: try fields.value(Int.self, "rotationDegrees"))
    }
}

nonisolated enum RedactionMarkTarget: Codable, Sendable, Equatable {
    case region(PDFRect)
    case quads([PDFQuad])

    nonisolated func validate() throws(OperationError) {
        switch self {
        case .region(let rect): try SecurityAdmission.rect(rect)
        case .quads(let quads):
            guard quads.count <= 256 else { throw OperationError(code: .resourceLimit) }
            guard !quads.isEmpty else { throw OperationError(code: .unsupportedContent) }
            var boxes: [SecurityAdmission.ExactBox] = []
            for quad in quads {
                try SecurityAdmission.quad(quad)
                let box = SecurityAdmission.ExactBox(quad)
                guard !boxes.contains(where: { $0.intersects(box) }) else {
                    throw OperationError(code: .unsupportedContent)
                }
                boxes.append(box)
            }
        }
    }

    nonisolated init(from decoder: any Decoder) throws {
        try self.init(from: decoder, validateGeometry: true)
    }

    fileprivate nonisolated init(from decoder: any Decoder, validateGeometry: Bool) throws {
        let fields = try SecurityAdmission.container(decoder, ["region", "quads"])
        if try SecurityAdmission.tag(fields).stringValue == "region" {
            self = .region(try SecurityRectPayload(from: fields.superDecoder(forKey: FoundationValueKey("region")),
                                                   validateGeometry: false).value)
        } else {
            self = .quads(try SecurityAdmission.array(PDFQuad.self, in: fields, "quads", limit: 256))
        }
        if validateGeometry { try validate() }
    }

    nonisolated func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: FoundationValueKey.self)
        switch self {
        case .region(let rect): try fields.encode(rect, forKey: FoundationValueKey("region"))
        case .quads(let quads): try fields.encode(quads, forKey: FoundationValueKey("quads"))
        }
    }
}

nonisolated struct RedactionMark: Codable, Sendable, Equatable {
    let markID: UUID
    let pageID: PageID
    let target: RedactionMarkTarget
}

nonisolated extension RedactionMark {
    nonisolated init(from decoder: any Decoder) throws {
        try self.init(from: decoder, validateTarget: true)
    }

    fileprivate nonisolated init(from decoder: any Decoder, validateTarget: Bool) throws {
        let fields = try SecurityAdmission.container(decoder, ["markID", "pageID", "target"])
        self.init(markID: try fields.value(UUID.self, "markID"),
                  pageID: PageID(rawValue: try fields.value(FoundationUUIDPayload.self, "pageID").rawValue),
                  target: try RedactionMarkTarget(from: fields.superDecoder(forKey: FoundationValueKey("target")),
                                                  validateGeometry: validateTarget))
    }
}

nonisolated struct RedactionMarkDraft: Codable, Sendable, Equatable {
    let sessionID: SessionID
    let baseRevision: RevisionBinding
    let marks: [RedactionMark]

    nonisolated func validate() throws(OperationError) {
        try baseRevision.validate()
        try SecurityAdmission.marks(marks, allowEmpty: true)
    }

    nonisolated func adding(_ mark: RedactionMark, for revision: RevisionBinding) throws(OperationError) -> Self {
        guard revision == baseRevision else { throw OperationError(code: .revisionConflict) }
        try validate()
        let updated = Self(sessionID: sessionID, baseRevision: baseRevision, marks: marks + [mark])
        try updated.validate()
        return updated
    }

    nonisolated func removing(markID: UUID, for revision: RevisionBinding) throws(OperationError) -> Self {
        guard revision == baseRevision else { throw OperationError(code: .revisionConflict) }
        try validate()
        guard marks.contains(where: { $0.markID == markID }) else { throw OperationError(code: .unsupportedContent) }
        return Self(sessionID: sessionID, baseRevision: baseRevision, marks: marks.filter { $0.markID != markID })
    }
}

nonisolated extension RedactionMarkDraft {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["sessionID", "baseRevision", "marks"])
        self.init(sessionID: SessionID(rawValue: try fields.value(FoundationUUIDPayload.self, "sessionID").rawValue),
                  baseRevision: try fields.value(RevisionBinding.self, "baseRevision"),
                  marks: try SecurityAdmission.decodeMarks(in: fields))
        try validate()
    }
}

nonisolated struct SanitizedRasterRGB8: Codable, Sendable, Hashable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    static let white = Self(red: 255, green: 255, blue: 255)
    static let black = Self(red: 0, green: 0, blue: 0)
}

nonisolated extension SanitizedRasterRGB8 {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["red", "green", "blue"])
        self.init(red: try fields.value(UInt8.self, "red"), green: try fields.value(UInt8.self, "green"),
                  blue: try fields.value(UInt8.self, "blue"))
    }
}

nonisolated enum SanitizedRasterRenderPolicy: String, Codable, Sendable {
    case coreGraphicsCropRGB8V1
}

nonisolated struct SanitizedRasterRenderSettings: Codable, Sendable, Equatable {
    let policy: SanitizedRasterRenderPolicy
    let dpi: Double
    let background: SanitizedRasterRGB8
    let fill: SanitizedRasterRGB8
    let edgeMarginPixels: Int

    nonisolated init(policy: SanitizedRasterRenderPolicy = .coreGraphicsCropRGB8V1, dpi: Double,
                     background: SanitizedRasterRGB8 = .white, fill: SanitizedRasterRGB8 = .black, edgeMarginPixels: Int) {
        self.policy = policy
        self.dpi = dpi
        self.background = background
        self.fill = fill
        self.edgeMarginPixels = edgeMarginPixels
    }

    nonisolated func validate() throws(OperationError) {
        guard [72.0, 144.0, 300.0].contains(dpi), (1...16).contains(edgeMarginPixels) else {
            throw OperationError(code: .unsupportedContent)
        }
    }

    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["policy", "dpi", "background", "fill", "edgeMarginPixels"])
        self.init(policy: try fields.value(SanitizedRasterRenderPolicy.self, "policy"), dpi: try fields.value(Double.self, "dpi"),
                  background: try fields.value(SanitizedRasterRGB8.self, "background"), fill: try fields.value(SanitizedRasterRGB8.self, "fill"),
                  edgeMarginPixels: try fields.value(Int.self, "edgeMarginPixels"))
        try validate()
    }
}

nonisolated struct RedactionPrepareCommand: Codable, Sendable, Equatable {
    let revisionID: RevisionID
    let marks: [RedactionMark]
    let render: SanitizedRasterRenderSettings

    nonisolated func validate() throws(OperationError) {
        try SecurityAdmission.marks(marks)
        try render.validate()
    }
}

nonisolated extension RedactionPrepareCommand {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["revisionID", "marks", "render"])
        self.init(revisionID: RevisionID(rawValue: try fields.value(FoundationUUIDPayload.self, "revisionID").rawValue),
                  marks: try SecurityAdmission.decodeMarks(in: fields),
                  render: try fields.value(SanitizedRasterRenderSettings.self, "render"))
        try validate()
    }
}

nonisolated struct SanitizedRasterPixelMask: Codable, Sendable, Hashable {
    let x: Int
    let y: Int
    let width: Int
    let height: Int
    let edgeMarginPixels: Int
    let fill: SanitizedRasterRGB8

    nonisolated func validate() throws(OperationError) {
        guard (1...16).contains(edgeMarginPixels), width > 0, height > 0, x >= 0, y >= 0 else {
            throw OperationError(code: .unsupportedContent)
        }
    }
}

nonisolated extension SanitizedRasterPixelMask {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["x", "y", "width", "height", "edgeMarginPixels", "fill"])
        self.init(x: try fields.value(Int.self, "x"), y: try fields.value(Int.self, "y"),
                  width: try fields.value(Int.self, "width"), height: try fields.value(Int.self, "height"),
                  edgeMarginPixels: try fields.value(Int.self, "edgeMarginPixels"), fill: try fields.value(SanitizedRasterRGB8.self, "fill"))
        try validate()
    }
}

nonisolated enum SanitizedPDFObjectClass: String, Codable, CaseIterable, Sendable, Hashable {
    case catalog, pages, page, imageXObject, pageContents

    static let imageOnlyAllowlist: [Self] = [.catalog, .pages, .page, .imageXObject, .pageContents]
}

nonisolated enum RedactionLoss: String, Codable, CaseIterable, Sendable, Hashable {
    case searchableText, vectorEditability, forms, links, metadata
}

nonisolated struct SanitizedRasterPageManifest: Codable, Sendable, Equatable {
    let pageID: PageID
    let sourceGeometry: PageGeometry
    let outputWidthPoints: Double
    let outputHeightPoints: Double
    let pixelWidth: Int
    let pixelHeight: Int
    let masks: [SanitizedRasterPixelMask]
    let outputImageSHA256: String

    nonisolated func validate() throws(OperationError) {
        let geometry = try SecurityAdmission.geometry(sourceGeometry)
        let swapsAxes = geometry.rotationDegrees == 90 || geometry.rotationDegrees == 270
        let crop = geometry.cropBox
        guard outputWidthPoints == (swapsAxes ? crop.height : crop.width),
              outputHeightPoints == (swapsAxes ? crop.width : crop.height), pixelWidth > 0, pixelHeight > 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        guard pixelWidth <= 8_192, pixelHeight <= 8_192, pixelWidth <= 8_000_000 / pixelHeight,
              masks.count <= 256 else { throw OperationError(code: .resourceLimit) }
        guard Set(masks).count == masks.count else { throw OperationError(code: .unsupportedContent) }
        for mask in masks {
            try mask.validate()
            guard (0..<pixelWidth).contains(mask.x), (0..<pixelHeight).contains(mask.y),
                  mask.width <= pixelWidth - mask.x, mask.height <= pixelHeight - mask.y else {
                throw OperationError(code: .unsupportedContent)
            }
        }
        for (index, mask) in masks.enumerated() {
            guard !masks.dropFirst(index + 1).contains(where: { other in
                mask.fill != other.fill && mask.x < other.x + other.width && other.x < mask.x + mask.width &&
                mask.y < other.y + other.height && other.y < mask.y + mask.height
            }) else { throw OperationError(code: .unsupportedContent) }
        }
        try SecurityAdmission.canonicalHash(outputImageSHA256)
    }

    nonisolated func expectedMasks(for pageMarks: [RedactionMark], render: SanitizedRasterRenderSettings)
        throws(OperationError) -> [SanitizedRasterPixelMask] {
        try render.validate()
        try SecurityAdmission.marks(pageMarks, allowEmpty: true)
        let geometry = try SecurityAdmission.geometry(sourceGeometry)
        let crop = geometry.cropBox
        let swapsAxes = geometry.rotationDegrees == 90 || geometry.rotationDegrees == 270
        let dpiInt = Int(render.dpi), margin = render.edgeMarginPixels
        let maxOutX = SecurityAdmission.ExactFixed(outputWidthPoints)
        let maxOutY = SecurityAdmission.ExactFixed(outputHeightPoints)
        guard pageMarks.allSatisfy({ $0.pageID == pageID }),
              outputWidthPoints == (swapsAxes ? crop.height : crop.width),
              outputHeightPoints == (swapsAxes ? crop.width : crop.height),
              pixelWidth > 0, pixelHeight > 0 else { throw OperationError(code: .unsupportedContent) }
        var displayedBoxes: [SecurityAdmission.ExactBox] = []
        var seen: Set<SanitizedRasterPixelMask> = []
        var result: [SanitizedRasterPixelMask] = []
        nonisolated func append(_ box: SecurityAdmission.ExactBox) throws(OperationError) {
            guard box.minX >= .zero, box.minY >= .zero, box.minX < box.maxX, box.minY < box.maxY,
                  box.maxX <= maxOutX, box.maxY <= maxOutY,
                  !displayedBoxes.contains(where: { $0.intersects(box) }) else {
                throw OperationError(code: .unsupportedContent)
            }
            displayedBoxes.append(box)
            let x = max(0, box.minX.scaledByDPI(dpiInt).floor - margin)
            let y = max(0, box.minY.scaledByDPI(dpiInt).floor - margin)
            let right = min(pixelWidth, box.maxX.scaledByDPI(dpiInt).ceil + margin)
            let bottom = min(pixelHeight, box.maxY.scaledByDPI(dpiInt).ceil + margin)
            let mask = SanitizedRasterPixelMask(x: x, y: y, width: right - x, height: bottom - y,
                                                edgeMarginPixels: margin, fill: render.fill)
            try mask.validate()
            if seen.insert(mask).inserted {
                guard result.count < 256 else { throw OperationError(code: .resourceLimit) }
                result.append(mask)
            }
        }
        for mark in pageMarks {
            switch mark.target {
            case .region(let rect):
                try SecurityAdmission.rect(rect)
                try append(.init(rect))
            case .quads(let quads):
                for quad in quads { try append(displayedQuadBox(quad, geometry: geometry)) }
            }
        }
        return result
    }

    private nonisolated func displayedQuadBox(_ quad: PDFQuad, geometry: PageGeometry)
        throws(OperationError) -> SecurityAdmission.ExactBox {
        let qBox = SecurityAdmission.ExactBox(quad)
        let cBox = SecurityAdmission.ExactBox(geometry.cropBox)
        guard qBox.minX >= cBox.minX, qBox.maxX <= cBox.maxX,
              qBox.minY >= cBox.minY, qBox.maxY <= cBox.maxY else {
            throw OperationError(code: .unsupportedContent)
        }
        switch geometry.rotationDegrees {
        case 90:
            return .init(minX: qBox.minY - cBox.minY, maxX: qBox.maxY - cBox.minY,
                         minY: qBox.minX - cBox.minX, maxY: qBox.maxX - cBox.minX)
        case 180:
            return .init(minX: cBox.maxX - qBox.maxX, maxX: cBox.maxX - qBox.minX,
                         minY: qBox.minY - cBox.minY, maxY: qBox.maxY - cBox.minY)
        case 270:
            return .init(minX: cBox.maxY - qBox.maxY, maxX: cBox.maxY - qBox.minY,
                         minY: cBox.maxX - qBox.maxX, maxY: cBox.maxX - qBox.minX)
        default:
            return .init(minX: qBox.minX - cBox.minX, maxX: qBox.maxX - cBox.minX,
                         minY: cBox.maxY - qBox.maxY, maxY: cBox.maxY - qBox.minY)
        }
    }
}

nonisolated extension SanitizedRasterPageManifest {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["pageID", "sourceGeometry", "outputWidthPoints",
            "outputHeightPoints", "pixelWidth", "pixelHeight", "masks", "outputImageSHA256"])
        self.init(pageID: PageID(rawValue: try fields.value(FoundationUUIDPayload.self, "pageID").rawValue),
                  sourceGeometry: try fields.value(SecurityGeometryPayload.self, "sourceGeometry").value,
                  outputWidthPoints: try fields.value(Double.self, "outputWidthPoints"),
                  outputHeightPoints: try fields.value(Double.self, "outputHeightPoints"),
                  pixelWidth: try fields.value(Int.self, "pixelWidth"), pixelHeight: try fields.value(Int.self, "pixelHeight"),
                  masks: try SecurityAdmission.array(SanitizedRasterPixelMask.self, in: fields, "masks", limit: 256),
                  outputImageSHA256: try fields.value(String.self, "outputImageSHA256"))
        try validate()
    }
}

nonisolated struct SanitizedRasterTrustedPage: Sendable, Equatable {
    let pageID: PageID
    let sourceGeometry: PageGeometry
}

nonisolated struct SanitizedRasterTrustedDocument: Sendable, Equatable {
    let revision: RevisionBinding
    let pages: [SanitizedRasterTrustedPage]

    nonisolated func validate() throws(OperationError) {
        try revision.validate()
        try SecurityAdmission.canonicalHash(revision.contentHash)
        guard pages.count <= 64 else { throw OperationError(code: .resourceLimit) }
        guard !pages.isEmpty, Set(pages.map(\.pageID)).count == pages.count else {
            throw OperationError(code: .unsupportedContent)
        }
        for page in pages { _ = try SecurityAdmission.geometry(page.sourceGeometry) }
    }
}

nonisolated enum SanitizedRasterPurpose: String, Codable, CaseIterable, Sendable, Hashable {
    case redaction, sanitizationFallback
}

nonisolated struct SanitizedRasterManifest: Codable, Sendable, Equatable {
    let schemaVersion: Int
    let operationID: UUID
    let baseRevision: RevisionBinding
    let purpose: SanitizedRasterPurpose
    let marks: [RedactionMark]
    let render: SanitizedRasterRenderSettings
    let pages: [SanitizedRasterPageManifest]
    let allowedOutputObjectClasses: [SanitizedPDFObjectClass]
    let disclosedLosses: [RedactionLoss]
    let originalsAndBackupsRemainUnsanitized: Bool

    nonisolated init(schemaVersion: Int, operationID: UUID, baseRevision: RevisionBinding,
                     purpose: SanitizedRasterPurpose = .redaction, marks: [RedactionMark],
                     render: SanitizedRasterRenderSettings, pages: [SanitizedRasterPageManifest],
                     allowedOutputObjectClasses: [SanitizedPDFObjectClass], disclosedLosses: [RedactionLoss],
                     originalsAndBackupsRemainUnsanitized: Bool) {
        self.schemaVersion = schemaVersion
        self.operationID = operationID
        self.baseRevision = baseRevision
        self.purpose = purpose
        self.marks = marks
        self.render = render
        self.pages = pages
        self.allowedOutputObjectClasses = allowedOutputObjectClasses
        self.disclosedLosses = disclosedLosses
        self.originalsAndBackupsRemainUnsanitized = originalsAndBackupsRemainUnsanitized
    }

    nonisolated func validate() throws(OperationError) {
        try FoundationValueAdmission.version(schemaVersion, current: 1)
        try baseRevision.validate()
        try SecurityAdmission.canonicalHash(baseRevision.contentHash)
        try SecurityAdmission.marks(marks, allowEmpty: purpose == .sanitizationFallback)
        try render.validate()
        guard pages.count <= 64 else { throw OperationError(code: .resourceLimit) }
        guard purpose == .redaction || (marks.isEmpty && pages.allSatisfy { $0.masks.isEmpty }) else {
            throw OperationError(code: .unsupportedContent)
        }
        let pageIDs = Set(pages.map(\.pageID))
        let markedPageIDs = Set(marks.map(\.pageID))
        guard !pages.isEmpty, pageIDs.count == pages.count, markedPageIDs.isSubset(of: pageIDs),
              allowedOutputObjectClasses == SanitizedPDFObjectClass.imageOnlyAllowlist,
              disclosedLosses.count == RedactionLoss.allCases.count,
              Set(disclosedLosses) == Set(RedactionLoss.allCases), originalsAndBackupsRemainUnsanitized else {
            throw OperationError(code: .unsupportedContent)
        }
        var remainingPixels = 10_000_000
        let dpiInt = Int(render.dpi)
        for page in pages {
            try page.validate()
            guard page.pixelWidth == SecurityAdmission.ExactFixed(page.outputWidthPoints).scaledByDPI(dpiInt).ceil,
                  page.pixelHeight == SecurityAdmission.ExactFixed(page.outputHeightPoints).scaledByDPI(dpiInt).ceil else {
                throw OperationError(code: .unsupportedContent)
            }
            if purpose == .redaction {
                guard page.masks == (try page.expectedMasks(for: marks.filter { $0.pageID == page.pageID }, render: render)) else {
                    throw OperationError(code: .unsupportedContent)
                }
            }
            let pixels = page.pixelWidth * page.pixelHeight
            guard pixels <= remainingPixels else { throw OperationError(code: .resourceLimit) }
            remainingPixels -= pixels
        }
    }

    nonisolated func validate(against trusted: SanitizedRasterTrustedDocument) throws(OperationError) {
        try trusted.validate()
        guard baseRevision == trusted.revision, pages.map(\.pageID) == trusted.pages.map(\.pageID) else {
            throw OperationError(code: .revisionConflict)
        }
        for (page, trustedPage) in zip(pages, trusted.pages) {
            guard let geometry = try? page.sourceGeometry.validated(),
                  geometry == (try trustedPage.sourceGeometry.validated()) else {
                throw OperationError(code: .revisionConflict)
            }
        }
        try validate()
    }

    nonisolated func manifestSHA256() throws(OperationError) -> String {
        try validate()
        return try validatedManifestSHA256()
    }

    fileprivate nonisolated func validatedManifestSHA256() throws(OperationError) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let bytes: Data
        do { bytes = try encoder.encode(self) }
        catch { throw OperationError(code: .unsupportedContent) }
        guard bytes.count <= WorkerTransportCodec.maximumWireBytes else { throw OperationError(code: .resourceLimit) }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

nonisolated extension SanitizedRasterManifest {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["schemaVersion", "operationID", "baseRevision", "purpose", "marks",
            "render", "pages", "allowedOutputObjectClasses", "disclosedLosses", "originalsAndBackupsRemainUnsanitized"])
        self.init(schemaVersion: try fields.value(Int.self, "schemaVersion"), operationID: try fields.value(UUID.self, "operationID"),
                  baseRevision: try fields.value(RevisionBinding.self, "baseRevision"),
                  purpose: try fields.value(SanitizedRasterPurpose.self, "purpose"),
                  marks: try SecurityAdmission.decodeMarks(in: fields),
                  render: try fields.value(SanitizedRasterRenderSettings.self, "render"),
                  pages: try SecurityAdmission.array(SanitizedRasterPageManifest.self, in: fields, "pages", limit: 64),
                  allowedOutputObjectClasses: try SecurityAdmission.array(SanitizedPDFObjectClass.self, in: fields,
                      "allowedOutputObjectClasses", limit: SanitizedPDFObjectClass.allCases.count, overflow: .unsupportedContent),
                  disclosedLosses: try SecurityAdmission.array(RedactionLoss.self, in: fields,
                      "disclosedLosses", limit: RedactionLoss.allCases.count, overflow: .unsupportedContent),
                  originalsAndBackupsRemainUnsanitized: try fields.value(Bool.self, "originalsAndBackupsRemainUnsanitized"))
        try validate()
    }
}

nonisolated struct RedactionLossConsent: Codable, Sendable, Equatable {
    let manifestSHA256: String
    let acknowledgedLosses: [RedactionLoss]
    let originalsAndBackupsRemainUnsanitized: Bool

    nonisolated func validate() throws(OperationError) {
        try SecurityAdmission.canonicalHash(manifestSHA256)
        guard acknowledgedLosses.count == RedactionLoss.allCases.count,
              Set(acknowledgedLosses) == Set(RedactionLoss.allCases), originalsAndBackupsRemainUnsanitized else {
            throw OperationError(code: .fidelityRequiresReview)
        }
    }

    fileprivate nonisolated func validate(manifestSHA256 expected: String) throws(OperationError) {
        try validate()
        guard manifestSHA256 == expected else { throw OperationError(code: .fidelityRequiresReview) }
    }
}

nonisolated extension RedactionLossConsent {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["manifestSHA256", "acknowledgedLosses", "originalsAndBackupsRemainUnsanitized"])
        self.init(manifestSHA256: try fields.value(String.self, "manifestSHA256"),
                  acknowledgedLosses: try SecurityAdmission.array(RedactionLoss.self, in: fields,
                      "acknowledgedLosses", limit: RedactionLoss.allCases.count, overflow: .fidelityRequiresReview),
                  originalsAndBackupsRemainUnsanitized: try fields.value(Bool.self, "originalsAndBackupsRemainUnsanitized"))
        try validate()
    }
}

nonisolated struct RedactionApplyCommand: Codable, Sendable, Equatable {
    let revisionID: RevisionID
    let manifestSHA256: String
    let consent: RedactionLossConsent

    nonisolated func validate() throws(OperationError) {
        try SecurityAdmission.canonicalHash(manifestSHA256)
        try consent.validate(manifestSHA256: manifestSHA256)
    }

    nonisolated func validate(against manifest: SanitizedRasterManifest,
                              trustedDocument: SanitizedRasterTrustedDocument) throws(OperationError) {
        guard manifest.purpose == .redaction else { throw OperationError(code: .unsupportedContent) }
        try manifest.validate(against: trustedDocument)
        guard revisionID == trustedDocument.revision.revisionID else {
            throw OperationError(code: .revisionConflict)
        }
        try validate()
        let digest = try manifest.validatedManifestSHA256()
        guard manifestSHA256 == digest, consent.manifestSHA256 == digest else {
            throw OperationError(code: .fidelityRequiresReview)
        }
    }
}

nonisolated extension RedactionApplyCommand {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["revisionID", "manifestSHA256", "consent"])
        self.init(revisionID: RevisionID(rawValue: try fields.value(FoundationUUIDPayload.self, "revisionID").rawValue),
                  manifestSHA256: try fields.value(String.self, "manifestSHA256"), consent: try fields.value(RedactionLossConsent.self, "consent"))
        try validate()
    }
}

nonisolated enum RedactCommand: Codable, Sendable, Equatable {
    case prepare(RedactionPrepareCommand)
    case apply(RedactionApplyCommand)

    nonisolated var revisionID: RevisionID {
        switch self {
        case .prepare(let command): command.revisionID
        case .apply(let command): command.revisionID
        }
    }

    nonisolated func validate() throws(OperationError) {
        switch self {
        case .prepare(let command): try command.validate()
        case .apply(let command): try command.validate()
        }
    }

    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["prepare", "apply"])
        let tag = try SecurityAdmission.tag(fields)
        if tag.stringValue == "prepare" {
            self = .prepare(try fields.decode(RedactionPrepareCommand.self, forKey: tag))
        } else {
            self = .apply(try fields.decode(RedactionApplyCommand.self, forKey: tag))
        }
    }

    nonisolated func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: FoundationValueKey.self)
        switch self {
        case .prepare(let command): try fields.encode(command, forKey: FoundationValueKey("prepare"))
        case .apply(let command): try fields.encode(command, forKey: FoundationValueKey("apply"))
        }
    }
}

nonisolated struct TrustedSanitizedRasterVerifierEvidence: Codable, Sendable, Equatable {
    let operationID: UUID
    let baseRevision: RevisionBinding
    let candidatePDFSHA256: String
    let byteCount: Int64
    let accountedByteCount: Int64
    let objectCount: Int
    let decodedPageImageSHA256s: [String]
    let coreGraphicsRenderSHA256s: [String]
    let pdfKitRenderSHA256s: [String]
}

nonisolated extension TrustedSanitizedRasterVerifierEvidence {
    init(from decoder: any Decoder) throws {
        let c = try SecurityAdmission.container(decoder, ["operationID", "baseRevision", "candidatePDFSHA256",
            "byteCount", "accountedByteCount", "objectCount", "decodedPageImageSHA256s",
            "coreGraphicsRenderSHA256s", "pdfKitRenderSHA256s"])
        self.init(operationID: try c.value(UUID.self, "operationID"),
            baseRevision: try c.value(RevisionBinding.self, "baseRevision"),
            candidatePDFSHA256: try c.value(String.self, "candidatePDFSHA256"),
            byteCount: try c.value(Int64.self, "byteCount"),
            accountedByteCount: try c.value(Int64.self, "accountedByteCount"),
            objectCount: try c.value(Int.self, "objectCount"),
            decodedPageImageSHA256s: try SecurityAdmission.array(String.self, in: c, "decodedPageImageSHA256s", limit: 8),
            coreGraphicsRenderSHA256s: try SecurityAdmission.array(String.self, in: c, "coreGraphicsRenderSHA256s", limit: 8),
            pdfKitRenderSHA256s: try SecurityAdmission.array(String.self, in: c, "pdfKitRenderSHA256s", limit: 8))
        for hash in [candidatePDFSHA256] + decodedPageImageSHA256s + coreGraphicsRenderSHA256s + pdfKitRenderSHA256s {
            try SecurityAdmission.canonicalHash(hash)
        }
    }
}

nonisolated struct VerifiedSanitizedRasterOutput: Sendable, Equatable {
    let manifest: SanitizedRasterManifest
    let consent: RedactionLossConsent
    let stageReceipt: WorkerStageReceipt
    let verifierEvidence: TrustedSanitizedRasterVerifierEvidence

    private nonisolated init(manifest: SanitizedRasterManifest, consent: RedactionLossConsent,
                             stageReceipt: WorkerStageReceipt, verifierEvidence: TrustedSanitizedRasterVerifierEvidence) {
        self.manifest = manifest
        self.consent = consent
        self.stageReceipt = stageReceipt
        self.verifierEvidence = verifierEvidence
    }

    nonisolated static func bind(manifest: SanitizedRasterManifest, consent: RedactionLossConsent,
                                 trustedDocument: SanitizedRasterTrustedDocument, stageReceipt: WorkerStageReceipt,
                                 verifierEvidence: TrustedSanitizedRasterVerifierEvidence) throws(OperationError) -> Self {
        guard manifest.purpose == .redaction else { throw OperationError(code: .unsupportedContent) }
        try manifest.validate(against: trustedDocument)
        try consent.validate(manifestSHA256: manifest.validatedManifestSHA256())
        let evidence = verifierEvidence
        let pageCount = manifest.pages.count
        let expectedImages = manifest.pages.map(\.outputImageSHA256)
        guard stageReceipt.byteCount > 0, stageReceipt.byteCount <= WorkerTransportCodec.maximumStageBytes,
              evidence.operationID == manifest.operationID, evidence.baseRevision == trustedDocument.revision,
              evidence.candidatePDFSHA256 == stageReceipt.contentHash, evidence.byteCount == stageReceipt.byteCount,
              evidence.accountedByteCount == stageReceipt.byteCount, evidence.objectCount == 2 + 3 * pageCount,
              evidence.decodedPageImageSHA256s == expectedImages,
              evidence.coreGraphicsRenderSHA256s == expectedImages,
              evidence.pdfKitRenderSHA256s == expectedImages else {
            throw OperationError(code: .verificationFailed)
        }
        do {
            for hash in [stageReceipt.contentHash, evidence.candidatePDFSHA256] + evidence.decodedPageImageSHA256s
                + evidence.coreGraphicsRenderSHA256s + evidence.pdfKitRenderSHA256s {
                try SecurityAdmission.canonicalHash(hash)
            }
        } catch { throw OperationError(code: .verificationFailed) }
        return Self(manifest: manifest, consent: consent, stageReceipt: stageReceipt, verifierEvidence: evidence)
    }
}

nonisolated enum SanitizationDataClass: String, Codable, CaseIterable, Sendable, Hashable {
    case metadata, attachments, annotations, hiddenText, layers, thumbnails, scriptsAndActions, previousRevisions
}

nonisolated struct SanitizationConsent: Codable, Sendable, Equatable {
    let revisionID: RevisionID
    let classes: [SanitizationDataClass]
    let acknowledgesIrreversibility: Bool

    nonisolated func validate() throws(OperationError) {
        try SecurityAdmission.classes(classes)
        guard acknowledgesIrreversibility else { throw OperationError(code: .fidelityRequiresReview) }
    }
}

nonisolated extension SanitizationConsent {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["revisionID", "classes", "acknowledgesIrreversibility"])
        self.init(revisionID: RevisionID(rawValue: try fields.value(FoundationUUIDPayload.self, "revisionID").rawValue),
                  classes: try SecurityAdmission.array(SanitizationDataClass.self, in: fields, "classes",
                      limit: SanitizationDataClass.allCases.count, overflow: .unsupportedContent),
                  acknowledgesIrreversibility: try fields.value(Bool.self, "acknowledgesIrreversibility"))
        try validate()
    }
}

nonisolated struct SanitizationRasterFallback: Codable, Sendable, Equatable {
    let manifestSHA256: String
    let consent: RedactionLossConsent

    nonisolated func validate() throws(OperationError) {
        try SecurityAdmission.canonicalHash(manifestSHA256)
        try consent.validate(manifestSHA256: manifestSHA256)
    }

    nonisolated func validate(against manifest: SanitizedRasterManifest,
                              trustedDocument: SanitizedRasterTrustedDocument) throws(OperationError) {
        guard manifest.purpose == .sanitizationFallback else { throw OperationError(code: .unsupportedContent) }
        try manifest.validate(against: trustedDocument)
        try validate()
        let digest = try manifest.validatedManifestSHA256()
        guard manifestSHA256 == digest, consent.manifestSHA256 == digest else {
            throw OperationError(code: .fidelityRequiresReview)
        }
    }
}

nonisolated extension SanitizationRasterFallback {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["manifestSHA256", "consent"])
        self.init(manifestSHA256: try fields.value(String.self, "manifestSHA256"), consent: try fields.value(RedactionLossConsent.self, "consent"))
        try validate()
    }
}

nonisolated struct SanitizeCommand: Codable, Sendable, Equatable {
    let revisionID: RevisionID
    let classes: [SanitizationDataClass]
    let consent: SanitizationConsent
    let rasterFallback: SanitizationRasterFallback?

    nonisolated init(revisionID: RevisionID, classes: [SanitizationDataClass], consent: SanitizationConsent,
                     rasterFallback: SanitizationRasterFallback? = nil) {
        self.revisionID = revisionID
        self.classes = classes
        self.consent = consent
        self.rasterFallback = rasterFallback
    }

    nonisolated func validate() throws(OperationError) {
        try SecurityAdmission.classes(classes)
        guard consent.revisionID == revisionID else { throw OperationError(code: .revisionConflict) }
        guard classes == consent.classes else { throw OperationError(code: .fidelityRequiresReview) }
        try consent.validate()
        try rasterFallback?.validate()
    }

    nonisolated func validate(against trustedDocument: SanitizedRasterTrustedDocument,
                              fallbackManifest: SanitizedRasterManifest? = nil) throws(OperationError) {
        try validate()
        try trustedDocument.validate()
        guard revisionID == trustedDocument.revision.revisionID, consent.revisionID == trustedDocument.revision.revisionID else {
            throw OperationError(code: .revisionConflict)
        }
        if let rasterFallback {
            guard let fallbackManifest else { throw OperationError(code: .fidelityRequiresReview) }
            try rasterFallback.validate(against: fallbackManifest, trustedDocument: trustedDocument)
        } else if fallbackManifest != nil {
            throw OperationError(code: .unsupportedContent)
        }
    }

    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["revisionID", "classes", "consent", "rasterFallback"])
        self.init(revisionID: RevisionID(rawValue: try fields.value(FoundationUUIDPayload.self, "revisionID").rawValue),
                  classes: try SecurityAdmission.array(SanitizationDataClass.self, in: fields, "classes",
                      limit: SanitizationDataClass.allCases.count, overflow: .unsupportedContent),
                  consent: try fields.value(SanitizationConsent.self, "consent"),
                  rasterFallback: try fields.decodeIfPresent(SanitizationRasterFallback.self, forKey: FoundationValueKey("rasterFallback")))
        try validate()
    }

    nonisolated func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: FoundationValueKey.self)
        try fields.encode(revisionID, forKey: FoundationValueKey("revisionID"))
        try fields.encode(classes, forKey: FoundationValueKey("classes"))
        try fields.encode(consent, forKey: FoundationValueKey("consent"))
        try fields.encodeIfPresent(rasterFallback, forKey: FoundationValueKey("rasterFallback"))
    }
}

nonisolated enum SanitizationExecutionMode: Codable, Sendable, Equatable {
    case verifiedClassRemoval
    case consentedRasterReconstruction(manifestSHA256: String)

    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["verifiedClassRemoval", "consentedRasterReconstruction"])
        let tag = try SecurityAdmission.tag(fields)
        let payload = try fields.nestedContainer(keyedBy: FoundationValueKey.self, forKey: tag)
        if tag.stringValue == "verifiedClassRemoval" {
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: [])
            self = .verifiedClassRemoval
        } else {
            try FoundationValueAdmission.refuseUnknownKeys(payload, allowed: ["manifestSHA256"])
            try WorkerTransportCodec.refuseNulls(payload)
            let hash = try payload.value(String.self, "manifestSHA256")
            try SecurityAdmission.canonicalHash(hash)
            self = .consentedRasterReconstruction(manifestSHA256: hash)
        }
    }

    nonisolated func encode(to encoder: any Encoder) throws {
        var fields = encoder.container(keyedBy: FoundationValueKey.self)
        switch self {
        case .verifiedClassRemoval:
            _ = fields.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("verifiedClassRemoval"))
        case .consentedRasterReconstruction(let hash):
            var payload = fields.nestedContainer(keyedBy: FoundationValueKey.self, forKey: FoundationValueKey("consentedRasterReconstruction"))
            try payload.encode(hash, forKey: FoundationValueKey("manifestSHA256"))
        }
    }
}

nonisolated struct SanitizationScopeReport: Codable, Sendable, Equatable {
    let operationID: UUID
    let baseRevision: RevisionBinding
    let requestedClasses: [SanitizationDataClass]
    let verifiedRemovedClasses: [SanitizationDataClass]
    let unprovableClasses: [SanitizationDataClass]
    let mode: SanitizationExecutionMode
    let originalsAndBackupsRemainUnsanitized: Bool

    nonisolated func validate() throws(OperationError) {
        try baseRevision.validate()
        try SecurityAdmission.canonicalHash(baseRevision.contentHash)
        try SecurityAdmission.classes(requestedClasses)
        try SecurityAdmission.classes(verifiedRemovedClasses, allowEmpty: true)
        try SecurityAdmission.classes(unprovableClasses, allowEmpty: true)
        let removed = Set(verifiedRemovedClasses)
        guard originalsAndBackupsRemainUnsanitized, removed.isDisjoint(with: unprovableClasses),
              removed.union(unprovableClasses) == Set(requestedClasses) else {
            throw OperationError(code: .unsupportedContent)
        }
        switch mode {
        case .verifiedClassRemoval:
            guard unprovableClasses.isEmpty else { throw OperationError(code: .verificationFailed) }
        case .consentedRasterReconstruction(let hash):
            try SecurityAdmission.canonicalHash(hash)
            guard !unprovableClasses.isEmpty else { throw OperationError(code: .unsupportedContent) }
        }
    }

    nonisolated func validate(for command: SanitizeCommand, trustedDocument: SanitizedRasterTrustedDocument,
                              fallbackManifest: SanitizedRasterManifest? = nil) throws(OperationError) {
        try validate()
        try command.validate(against: trustedDocument, fallbackManifest: fallbackManifest)
        guard baseRevision == trustedDocument.revision else {
            throw OperationError(code: .revisionConflict)
        }
        guard requestedClasses == command.classes else { throw OperationError(code: .fidelityRequiresReview) }
        switch mode {
        case .verifiedClassRemoval:
            guard command.rasterFallback == nil, fallbackManifest == nil, unprovableClasses.isEmpty else {
                throw OperationError(code: .verificationFailed)
            }
        case .consentedRasterReconstruction(let hash):
            guard let fallbackManifest, command.rasterFallback != nil else { throw OperationError(code: .fidelityRequiresReview) }
            guard fallbackManifest.operationID == operationID else { throw OperationError(code: .verificationFailed) }
            guard hash == (try fallbackManifest.manifestSHA256()) else { throw OperationError(code: .fidelityRequiresReview) }
        }
    }
}

nonisolated extension SanitizationScopeReport {
    nonisolated init(from decoder: any Decoder) throws {
        let fields = try SecurityAdmission.container(decoder, ["operationID", "baseRevision", "requestedClasses",
            "verifiedRemovedClasses", "unprovableClasses", "mode", "originalsAndBackupsRemainUnsanitized"])
        let limit = SanitizationDataClass.allCases.count
        self.init(operationID: try fields.value(UUID.self, "operationID"),
                  baseRevision: try fields.value(RevisionBinding.self, "baseRevision"),
                  requestedClasses: try SecurityAdmission.array(SanitizationDataClass.self, in: fields, "requestedClasses",
                      limit: limit, overflow: .unsupportedContent),
                  verifiedRemovedClasses: try SecurityAdmission.array(SanitizationDataClass.self, in: fields, "verifiedRemovedClasses",
                      limit: limit, overflow: .unsupportedContent),
                  unprovableClasses: try SecurityAdmission.array(SanitizationDataClass.self, in: fields, "unprovableClasses",
                      limit: limit, overflow: .unsupportedContent),
                  mode: try fields.value(SanitizationExecutionMode.self, "mode"),
                  originalsAndBackupsRemainUnsanitized: try fields.value(Bool.self, "originalsAndBackupsRemainUnsanitized"))
        try validate()
    }
}

nonisolated struct FoundationMetadataResult: Codable, Sendable, Equatable {
    static let byteLimit: Int64 = 4_096
    let scope: SanitizationScopeReport
    let descriptor: WorkerStageDescriptor
    let receipt: WorkerStageReceipt

    init(request: FoundationStageRequest, receipt: WorkerStageReceipt) {
        scope = .init(operationID: request.transport.operation.operationID, baseRevision: request.replyCorrelation,
            requestedClasses: [.metadata], verifiedRemovedClasses: [.metadata], unprovableClasses: [],
            mode: .verifiedClassRemoval, originalsAndBackupsRemainUnsanitized: true)
        descriptor = request.transport.stage
        self.receipt = receipt
    }

    init(from decoder: any Decoder) throws {
        let c = try FoundationValueAdmission.container(decoder, keys: ["scope", "descriptor", "receipt"])
        try WorkerTransportCodec.refuseNulls(c)
        scope = try c.value(SanitizationScopeReport.self, "scope")
        descriptor = try c.value(WorkerStageDescriptor.self, "descriptor")
        receipt = try c.value(WorkerStageReceipt.self, "receipt")
    }

    func validate(for request: FoundationStageRequest, stage: WorkerStageReceipt) throws {
        try SecurityAdmission.canonicalHash(receipt.contentHash)
        guard stage.byteCount > 0, stage.byteCount <= Self.byteLimit,
              self == Self(request: request, receipt: stage) else {
            throw OperationError(code: .verificationFailed)
        }
    }
}
