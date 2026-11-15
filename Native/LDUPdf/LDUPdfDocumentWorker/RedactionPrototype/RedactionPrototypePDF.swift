import Foundation

/// Fresh profile-v1 bytes only. Never accepts a source object/resource/stream.
/// Exact offsets/lengths are computed from emitted bytes, with no post-write repair.
nonisolated struct RedactionPrototypePDF {
    private var pdf = Data()
    private var offsets: [Int] = []
    private(set) var imageSpans: [Range<Int>] = []
    private let pageCount: Int
    private let limits: RuntimeRasterLimits
    private typealias Failure = RuntimeRasterVerificationError

    init(pageCount: Int, limits: RuntimeRasterLimits, safePoint: () throws -> Void) throws {
        self.pageCount = pageCount
        self.limits = limits
        guard pageCount > 0, pageCount <= limits.maximumPages,
              2 + pageCount * 3 <= limits.maximumObjects else { throw Failure.resourceLimit }
        try text("%PDF-1.4\n", safePoint)
        try object(1, "<< /Type /Catalog /Pages 2 0 R >>", safePoint)
        let kids = (0..<pageCount).map { "\(3 + $0 * 3) 0 R" }.joined(separator: " ")
        try object(2, "<< /Type /Pages /Kids [\(kids)] /Count \(pageCount) >>", safePoint)
    }

    mutating func append(_ rgb: [UInt8], plan: RedactionPrototypePagePlan,
                         safePoint: () throws -> Void) throws {
        try safePoint()
        let index = imageSpans.count
        guard index < pageCount else { throw Failure.pageCountMismatch }
        let page = 3 + index * 3, image = page + 1, content = page + 2
        // Source admission proves these exact positive integral point conversions.
        let w = Int(plan.geometry.output.widthPoints), h = Int(plan.geometry.output.heightPoints)
        try object(page, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(w) \(h)] /Resources << /XObject << /Im0 \(image) 0 R >> >> /Contents \(content) 0 R >>", safePoint)
        try begin(image, safePoint)
        guard rgb.count <= limits.maximumStreamBytes else { throw Failure.resourceLimit }
        try text("<< /Type /XObject /Subtype /Image /Width \(plan.width) /Height \(plan.height) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Length \(rgb.count) >>\nstream\n", safePoint)
        let start = pdf.count
        try bytes(rgb, safePoint)
        imageSpans.append(start..<pdf.count)
        try text("\nendstream\nendobj\n", safePoint)
        let operators = "q\n\(w) 0 0 \(h) 0 0 cm\n/Im0 Do\nQ\n"
        guard operators.utf8.count <= limits.maximumContentBytes else { throw Failure.resourceLimit }
        try begin(content, safePoint)
        try text("<< /Length \(operators.utf8.count) >>\nstream\n\(operators)\nendstream\nendobj\n", safePoint)
        try safePoint()
    }

    mutating func finish(safePoint: () throws -> Void) throws -> Data {
        guard imageSpans.count == pageCount, offsets.count == 2 + pageCount * 3 else { throw Failure.pageCountMismatch }
        let start = pdf.count, size = offsets.count + 1
        try text("xref\n0 \(size)\n0000000000 65535 f \n", safePoint)
        for offset in offsets {
            try safePoint()
            let decimal = String(offset)
            guard decimal.count <= 10 else { throw Failure.resourceLimit }
            try text(String(repeating: "0", count: 10 - decimal.count) + decimal + " 00000 n \n", safePoint)
        }
        try text("trailer\n<< /Size \(size) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n", safePoint)
        try safePoint()
        let result = pdf
        pdf = Data() // no writer-owned alias; Produced may still share encoded Data.
        return result
    }

    private mutating func begin(_ id: Int, _ safePoint: () throws -> Void) throws {
        guard id == offsets.count + 1, id <= limits.maximumObjects else { throw Failure.invalidPDF }
        offsets.append(pdf.count)
        try text("\(id) 0 obj\n", safePoint)
    }
    private mutating func object(_ id: Int, _ body: String, _ safePoint: () throws -> Void) throws {
        try begin(id, safePoint)
        try text(body + "\nendobj\n", safePoint)
    }
    private mutating func text(_ text: String, _ safePoint: () throws -> Void) throws {
        try safePoint()
        guard text.utf8.count <= limits.maximumPDFBytes - pdf.count else { throw Failure.resourceLimit }
        pdf.append(contentsOf: text.utf8)
        try safePoint()
    }
    private mutating func bytes(_ bytes: [UInt8], _ safePoint: () throws -> Void) throws {
        guard bytes.count <= limits.maximumPDFBytes - pdf.count else { throw Failure.resourceLimit }
        var offset = 0
        while offset < bytes.count {
            try safePoint()
            let end = offset + min(16_384, bytes.count - offset)
            pdf.append(contentsOf: bytes[offset..<end])
            offset = end
        }
        try safePoint()
    }
}