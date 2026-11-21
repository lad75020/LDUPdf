import CoreGraphics
import CryptoKit
import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Read-only, independent of the native producer and returned mapping. The
/// existing strict syntax reader proves physical stream extents/decoded bounds.
/// Only page-tree edges and the three requested geometry attributes may differ.
nonisolated enum PageTransformVerifier {
    nonisolated final class Source {
        let syntax: T035PDFSyntax
        let document: CGPDFDocument
        let pages: [T035PDFReference]
        let geometry: [PageGeometry]

        init(_ bytes: Data, safePoint: @escaping () throws -> Void) throws {
            syntax = try T035PDFSyntax(bytes, safePoint: safePoint)
            guard let provider = CGDataProvider(data: bytes as CFData), let doc = CGPDFDocument(provider), !doc.isEncrypted else {
                throw OperationError(code: .unsupportedContent)
            }
            document = doc; pages = try syntax.pageReferences()
            guard doc.numberOfPages == pages.count else { throw OperationError(code: .verificationFailed) }
            let catalog = try syntax.dictionary(syntax.root)
            // Remapping these graphs is not yet qualified. Refuse before authoring.
            let remap = Set(["Outlines", "AcroForm", "Names", "Dests", "PageLabels", "StructTreeRoot", "Threads", "OCProperties"].map(Self.key))
            guard remap.isDisjoint(with: catalog.keys) else { throw OperationError(code: .fidelityRequiresReview) }
            let passiveCatalog = Set(["Type", "Pages", "Metadata", "Lang", "Version", "ViewerPreferences", "PageLayout", "PageMode"].map(Self.key))
            guard Set(catalog.keys).isSubset(of: passiveCatalog) else { throw OperationError(code: .fidelityRequiresReview) }
            var boxes: [PageGeometry] = []
            let allowed = Set(["Type", "Parent", "MediaBox", "CropBox", "Rotate", "Resources", "Contents"].map(Self.key))
            for (i, ref) in pages.enumerated() {
                try safePoint()
                let dictionary = try syntax.dictionary(.reference(ref))
                guard Set(dictionary.keys).isSubset(of: allowed), let page = doc.page(at: i + 1) else {
                    throw OperationError(code: .fidelityRequiresReview)
                }
                var ancestor = dictionary, seen = Set<T035PDFReference>()
                while let parent = ancestor[Self.key("Parent")] {
                    guard case .reference(let p) = parent, seen.count < 32, seen.insert(p).inserted else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    ancestor = try syntax.dictionary(parent)
                    let treeKeys = Set(["Type", "Parent", "Kids", "Count", "MediaBox", "CropBox", "Rotate", "Resources"].map(Self.key))
                    guard Set(ancestor.keys).isSubset(of: treeKeys) else { throw OperationError(code: .fidelityRequiresReview) }
                }
                func rect(_ box: CGPDFBox) -> PDFRect {
                    let r = page.getBoxRect(box)
                    return PDFRect(x: Double(r.minX), y: Double(r.minY), width: Double(r.width), height: Double(r.height))
                }
                let geometry = try PageGeometry(mediaBox: rect(.mediaBox), cropBox: rect(.cropBox), rotationDegrees: Int(page.rotationAngle)).validated()
                // Fail on disagreement between raw effective values and CG. A
                // clipped/normalized malformed box is never a valid source box.
                guard try Self.rawRect(Self.effective("MediaBox", page: ref, syntax: syntax), syntax: syntax) == geometry.mediaBox,
                      try Self.rawRect(Self.effective("CropBox", page: ref, syntax: syntax) ?? Self.effective("MediaBox", page: ref, syntax: syntax), syntax: syntax) == geometry.cropBox else {
                    throw OperationError(code: .unsupportedContent)
                }
                if let rotation = try Self.effective("Rotate", page: ref, syntax: syntax) {
                    guard let degrees = syntax.integer(try syntax.resolve(rotation)), degrees % 90 == 0,
                          (degrees % 360 + 360) % 360 == geometry.rotationDegrees else { throw OperationError(code: .unsupportedContent) }
                } else if geometry.rotationDegrees != 0 { throw OperationError(code: .unsupportedContent) }
                boxes.append(geometry)
            }
            geometry = boxes
        }
        private static func key(_ s: String) -> Data { Data(s.utf8) }
        private static func effective(_ name: String, page: T035PDFReference, syntax: T035PDFSyntax) throws -> T035PDFValue? {
            try PageTransformVerifier.effective(name, page: page, syntax: syntax)
        }
        private static func rawRect(_ value: T035PDFValue?, syntax: T035PDFSyntax) throws -> PDFRect {
            guard let value else { throw OperationError(code: .unsupportedContent) }
            let values = try syntax.array(value)
            guard values.count == 4 else { throw OperationError(code: .unsupportedContent) }
            let numbers = try values.map { value -> Double in
                guard case .number(let token) = try syntax.resolve(value), let n = Double(token), n.isFinite else { throw OperationError(code: .unsupportedContent) }
                return n
            }
            let rect = PDFRect(x: numbers[0], y: numbers[1], width: numbers[2] - numbers[0], height: numbers[3] - numbers[1])
            try PageValueAdmission.rect(rect); return rect
        }
    }

    static func prepare(_ bytes: [Data], request: FoundationStageRequest, safePoint: @escaping () throws -> Void) throws -> [Source] {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try request.validate()
        guard bytes.count == request.pageTransform?.sources.count else { throw OperationError(code: .verificationFailed) }
        return try bytes.enumerated().map { index, data in
            let descriptor = request.transport.sources[index]
            guard Int64(data.count) == descriptor.byteCount, hash(data) == descriptor.identity.contentHash,
                  descriptor.identity.contentHash == descriptor.revision.contentHash else { throw OperationError(code: .sourceChanged) }
            let result = try Source(data, safePoint: safePoint)
            guard result.pages.count == request.pageTransform?.sources[index].pageIDs.count else {
                throw OperationError(code: .revisionConflict)
            }
            return result
        }
    }

    static func expectedGeometry(_ occurrence: PageTransformOccurrence, sources: [Source], request: FoundationStageRequest) throws -> PageGeometry {
        var value = sources[occurrence.source].geometry[occurrence.ordinal]
        guard occurrence.source == 0, case .pages(let command) = request.transport.operation.command,
              let primary = request.pageTransform?.sources.first else { return value }
        func selected(_ s: PageSelection) -> Bool { s.range.pageIDs.contains(primary.pageIDs[occurrence.ordinal]) }
        switch command {
        case .rotate(let s, let degrees) where selected(s):
            value = PageGeometry(mediaBox: value.mediaBox, cropBox: value.cropBox, rotationDegrees: (value.rotationDegrees + degrees) % 360)
        case .crop(let s, let box) where selected(s):
            guard contains(value.mediaBox, box) else { throw OperationError(code: .unsupportedContent) }
            value = PageGeometry(mediaBox: value.mediaBox, cropBox: box, rotationDegrees: value.rotationDegrees)
        case .resize(let s, let box) where selected(s):
            guard contains(box, value.cropBox) else { throw OperationError(code: .unsupportedContent) }
            value = PageGeometry(mediaBox: box, cropBox: value.cropBox, rotationDegrees: value.rotationDegrees)
        default: break
        }
        return try value.validated()
    }

    /// Direct test-local calibration API. Never writes or returns success bytes.
    static func verify(candidate: Data, sourceBytes: [Data], request: FoundationStageRequest, outputIndex: Int,
                       safePoint: @escaping () throws -> Void = {}) throws {
        let sources = try prepare(sourceBytes, request: request, safePoint: safePoint)
        try verify(candidate: candidate, sources: sources, request: request, outputIndex: outputIndex, safePoint: safePoint)
    }

    static func verify(candidate: Data, sources: [Source], request: FoundationStageRequest, outputIndex: Int,
                       safePoint: @escaping () throws -> Void) throws {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let layout = try PageTransformAdmission.layout(request)
        guard layout.indices.contains(outputIndex) else { throw OperationError(code: .verificationFailed) }
        do {
            let output = try Source(candidate, safePoint: safePoint)
            let expected = layout[outputIndex]
            guard output.pages.count == expected.count else { throw loss() }
            let comparison = Comparison(sources: sources, output: output, safePoint: safePoint)
            try comparison.dictionary(try sources[0].syntax.dictionary(sources[0].syntax.root),
                try output.syntax.dictionary(output.syntax.root), source: 0, omitting: [key("Pages")], depth: 0)
            try comparison.dictionary(sources[0].syntax.trailer, output.syntax.trailer, source: 0,
                omitting: [key("Size"), key("Root")], depth: 0)
            for (index, occurrence) in expected.enumerated() {
                try safePoint()
                guard output.geometry[index] == (try expectedGeometry(occurrence, sources: sources, request: request)) else { throw loss() }
                let input = sources[occurrence.source], old = input.pages[occurrence.ordinal], new = output.pages[index]
                // Everything except tree parent, inherited geometry/resources is
                // compared below. Content stream shape/order remains literal.
                try comparison.dictionary(try input.syntax.dictionary(.reference(old)), try output.syntax.dictionary(.reference(new)),
                    source: occurrence.source, omitting: Set(["Parent", "MediaBox", "CropBox", "Rotate", "Resources"].map(key)), depth: 0)
                try comparison.optional(effective("Resources", page: old, syntax: input.syntax),
                    effective("Resources", page: new, syntax: output.syntax), source: occurrence.source, depth: 0)
                var changed: String?
                if occurrence.source == 0, let primary = request.pageTransform?.sources.first,
                   case .pages(let command) = request.transport.operation.command {
                    let page = primary.pageIDs[occurrence.ordinal]
                    switch command {
                    case .rotate(let s, _) where s.range.pageIDs.contains(page): changed = "Rotate"
                    case .crop(let s, _) where s.range.pageIDs.contains(page): changed = "CropBox"
                    case .resize(let s, _) where s.range.pageIDs.contains(page): changed = "MediaBox"
                    default: break
                    }
                }
                for name in ["MediaBox", "CropBox", "Rotate"] where name != changed {
                    try comparison.optional(effective(name, page: old, syntax: input.syntax),
                        effective(name, page: new, syntax: output.syntax), source: occurrence.source, depth: 0)
                }
            }
            try safePoint()
        } catch let error as OperationError where error.code == .cancelled || error.code == .resourceLimit { throw error }
        catch { throw loss() }
    }

    private struct Origin: Hashable { let source: Int; let reference: T035PDFReference }
    private nonisolated final class Comparison {
        let sources: [Source], output: Source
        let safePoint: () throws -> Void
        var forward: [Origin: T035PDFReference] = [:], reverse: [T035PDFReference: Origin] = [:]
        var nodes = 0, decoded = 0
        init(sources: [Source], output: Source, safePoint: @escaping () throws -> Void) {
            self.sources = sources; self.output = output; self.safePoint = safePoint
        }
        func optional(_ a: T035PDFValue?, _ b: T035PDFValue?, source: Int, depth: Int) throws {
            switch (a, b) {
            case (.some(let x), .some(let y)): try value(x, y, source: source, depth: depth)
            case (.none, .none): break
            default: throw loss()
            }
        }
        func dictionary(_ a: [Data: T035PDFValue], _ b: [Data: T035PDFValue], source: Int, omitting: Set<Data>, depth: Int) throws {
            let keys = Set(a.keys).subtracting(omitting)
            guard keys == Set(b.keys).subtracting(omitting) else { throw loss() }
            for k in keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                try value(a[k]!, b[k]!, source: source, depth: depth + 1)
            }
        }
        func value(_ a: T035PDFValue, _ b: T035PDFValue, source: Int, depth: Int) throws {
            try safePoint(); nodes += 1
            guard depth <= 96, nodes <= T035PDFSyntax.maximumNodes else { throw OperationError(code: .resourceLimit) }
            let before = sources[source].syntax, after = output.syntax
            switch (a, b) {
            case (.reference(let p), .reference(let q)):
                // No page reference may hide in retained graphs in this finite
                // no-remap profile, including a resource or private Info key.
                guard !sources[source].pages.contains(p), !output.pages.contains(q) else { throw loss() }
                let origin = Origin(source: source, reference: p)
                if let known = forward[origin] { guard known == q else { throw loss() }; return }
                guard reverse[q] == nil else { throw loss() }
                forward[origin] = q; reverse[q] = origin
                try value(before.object(p), after.object(q), source: source, depth: depth + 1)
            case (.dictionary(let p), .dictionary(let q)):
                try dictionary(p, q, source: source, omitting: [], depth: depth)
            case (.array(let p), .array(let q)):
                guard p.count == q.count else { throw loss() }
                for i in p.indices { try value(p[i], q[i], source: source, depth: depth + 1) }
            case (.stream(let p, let x), .stream(let q, let y)):
                guard x == y else { throw loss() }
                let old = try before.decodedStream(x, dictionary: p), new = try after.decodedStream(y, dictionary: q)
                decoded += old.count + new.count
                guard decoded <= WorkerTransportCodec.maximumStageBytes * 2 else { throw OperationError(code: .resourceLimit) }
                guard old == new else { throw loss() }
                try dictionary(p, q, source: source, omitting: [], depth: depth)
            // Scalar number tokens remain exact; numeric approximation is not a
            // preservation proof. Writer serialization differences block.
            default: guard a == b else { throw loss() }
            }
        }
    }
    private static func effective(_ name: String, page: T035PDFReference, syntax: T035PDFSyntax) throws -> T035PDFValue? {
        var d = try syntax.dictionary(.reference(page)), seen = Set<T035PDFReference>()
        while true {
            if let v = d[key(name)] { return v }
            guard let parent = d[key("Parent")] else { return nil }
            guard case .reference(let p) = parent, seen.count < 32, seen.insert(p).inserted else { throw loss() }
            d = try syntax.dictionary(parent)
        }
    }
    private static func contains(_ outer: PDFRect, _ inner: PDFRect) -> Bool {
        inner.x >= outer.x && inner.y >= outer.y && inner.x + inner.width <= outer.x + outer.width && inner.y + inner.height <= outer.y + outer.height
    }
    private static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
    private static func key(_ s: String) -> Data { Data(s.utf8) }
    private static func loss() -> OperationError { OperationError(code: .fidelityRequiresReview) }
}
