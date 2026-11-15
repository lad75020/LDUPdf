import CoreGraphics
import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Independent of PDFKit production. Compares the actual reachable PDF graph,
/// exact scalar values/string bytes, sharing/cycles, every page dictionary and
/// encoded AND decoded stream payload. Only the selected annotation delta is excluded, and
/// that delta must additionally pass the service's semantic readback.
nonisolated enum T035Conservation {
    nonisolated enum Change: Sendable, Equatable { case add, change, remove }

    static func verify(source: Data, candidate: Data, pageIndex: Int, annotationIndex: Int,
                       operation: Change, safePoint: @escaping () throws -> Void = {}) throws {
        let before = try T035PDFSyntax(source, safePoint: safePoint)
        do {
            let after = try T035PDFSyntax(candidate, safePoint: safePoint)
            guard let p = CGDataProvider(data: source as CFData), let old = CGPDFDocument(p),
                  let q = CGDataProvider(data: candidate as CFData), let new = CGPDFDocument(q) else { throw T035Conservation.loss() }
            try verify(before: before, after: after, original: old, candidate: new, pageIndex: pageIndex,
                annotationIndex: annotationIndex, operation: operation, safePoint: safePoint)
        } catch let error as OperationError where error.code == .cancelled || error.code == .resourceLimit { throw error }
        catch { throw OperationError(code: .fidelityRequiresReview) }
    }

    /// Reuses independent source/candidate readers within the same synchronous
    /// call to avoid duplicate full-PDF allocations. No producer graph is used.
    static func verify(before: T035PDFSyntax, after: T035PDFSyntax, original: CGPDFDocument, candidate: CGPDFDocument,
                       pageIndex: Int, annotationIndex: Int, operation: Change, safePoint: @escaping () throws -> Void) throws {
        try Comparison(before: before, after: after, original: original, candidate: candidate,
            pageIndex: pageIndex, annotationIndex: annotationIndex, operation: operation, safePoint: safePoint).run()
    }

    private nonisolated struct Pair: Hashable { let before: T035PDFReference; let after: T035PDFReference }
    private nonisolated enum CGNode {
        case object(CGPDFObjectRef), dictionary(CGPDFDictionaryRef)
        func dictionary() throws -> CGPDFDictionaryRef {
            switch self {
            case .dictionary(let d): return d
            case .object(let o):
                var d: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(o, .dictionary, &d), let d else { throw T035Conservation.loss() }; return d
            }
        }
        func child(_ key: Data) throws -> CGNode {
            guard let key = String(data: key, encoding: .utf8), !key.contains("\0") else { throw T035Conservation.loss() }
            var value: CGPDFObjectRef?
            guard CGPDFDictionaryGetObject(try dictionary(), key, &value), let value else { throw T035Conservation.loss() }
            return .object(value)
        }
        func item(_ index: Int) throws -> CGNode {
            guard case .object(let o) = self else { throw T035Conservation.loss() }
            var a: CGPDFArrayRef?, item: CGPDFObjectRef?
            guard CGPDFObjectGetValue(o, .array, &a), let a,
                  index < CGPDFArrayGetCount(a), CGPDFArrayGetObject(a, index, &item), let item else { throw T035Conservation.loss() }
            return .object(item)
        }
        func stream() throws -> (CGPDFDictionaryRef, Data, CGPDFDataFormat) {
            guard case .object(let o) = self else { throw T035Conservation.loss() }
            var s: CGPDFStreamRef?
            guard CGPDFObjectGetValue(o, .stream, &s), let s else { throw T035Conservation.loss() }
            var format = CGPDFDataFormat.raw
            guard let data = CGPDFStreamCopyData(s, &format), CFDataGetLength(data) <= WorkerTransportCodec.maximumStageBytes else {
                throw OperationError(code: .resourceLimit)
            }
            guard let dictionary = CGPDFStreamGetDictionary(s) else { throw T035Conservation.loss() }
            return (dictionary, data as Data, format)
        }
    }

    private nonisolated final class Comparison {
        let before: T035PDFSyntax, after: T035PDFSyntax
        let oldCG: CGPDFDocument, newCG: CGPDFDocument
        let oldPages: [T035PDFReference], newPages: [T035PDFReference]
        let pageIndex: Int, annotationIndex: Int, operation: Change
        let safePoint: () throws -> Void
        var visited = Set<Pair>(), forward: [T035PDFReference: T035PDFReference] = [:], reverse: [T035PDFReference: T035PDFReference] = [:]
        var visitedNodes = 0, decodedBytes = 0

        init(before: T035PDFSyntax, after: T035PDFSyntax, original: CGPDFDocument, candidate: CGPDFDocument,
             pageIndex: Int, annotationIndex: Int, operation: Change, safePoint: @escaping () throws -> Void) throws {
            self.before = before; self.after = after; self.pageIndex = pageIndex
            self.annotationIndex = annotationIndex; self.operation = operation; self.safePoint = safePoint
            guard !original.isEncrypted, !candidate.isEncrypted else { throw T035Conservation.loss() }
            oldCG = original; newCG = candidate
            oldPages = try before.pageReferences(); newPages = try after.pageReferences()
            guard oldPages.count == newPages.count, original.numberOfPages == oldPages.count,
                  candidate.numberOfPages == newPages.count, oldPages.indices.contains(pageIndex) else { throw T035Conservation.loss() }
        }

        func run() throws {
            guard let old = oldCG.catalog, let new = newCG.catalog else { throw T035Conservation.loss() }
            try compare(before.root, after.root, .dictionary(old), .dictionary(new), depth: 0)
            // Size is xref bookkeeping; Root is already proved as a complete
            // graph. All remaining trailer metadata/IDs retain exact values.
            let keys = Set(before.trailer.keys).subtracting([T035Conservation.key("Size"), T035Conservation.key("Root")])
            guard keys == Set(after.trailer.keys).subtracting([T035Conservation.key("Size"), T035Conservation.key("Root")]) else { throw T035Conservation.loss() }
            for name in keys {
                let left: CGNode?, right: CGNode?
                if name == T035Conservation.key("Info") {
                    guard let a = oldCG.info, let b = newCG.info else { throw T035Conservation.loss() }
                    left = .dictionary(a); right = .dictionary(b)
                } else { left = nil; right = nil }
                try compare(before.trailer[name]!, after.trailer[name]!, left, right, depth: 0)
            }
            try safePoint()
        }

        func compare(_ a: T035PDFValue, _ b: T035PDFValue, _ x: CGNode?, _ y: CGNode?,
                     depth: Int, actionDelta: Bool = false, selectedPage: Bool = false) throws {
            try safePoint(); visitedNodes += 1
            guard depth <= 96, visitedNodes <= T035PDFSyntax.maximumNodes else { throw OperationError(code: .resourceLimit) }
            switch (a, b) {
            case (.number(let p), .number(let q)):
                guard try T035PDFSyntax.sameNumber(p, q) else { throw T035Conservation.loss() }
            case (.reference(let p), .reference(let q)):
                guard forward[p] == nil || forward[p] == q, reverse[q] == nil || reverse[q] == p else { throw T035Conservation.loss() }
                forward[p] = q; reverse[q] = p
                guard visited.insert(Pair(before: p, after: q)).inserted else { return }
                let selected = p == oldPages[pageIndex]
                guard !selected || q == newPages[pageIndex] else { throw T035Conservation.loss() }
                try compare(before.object(p), after.object(q), x, y, depth: depth + 1,
                    actionDelta: actionDelta, selectedPage: selected)
            case (.dictionary(let p), .dictionary(let q)):
                var removed = Set<Data>()
                if actionDelta {
                    guard p[T035Conservation.key("Subtype")] == .name(T035Conservation.key("Link")), q[T035Conservation.key("Subtype")] == .name(T035Conservation.key("Link")) else { throw T035Conservation.loss() }
                    removed.formUnion([T035Conservation.key("A"), T035Conservation.key("Dest")])
                }
                if selectedPage {
                    removed.insert(T035Conservation.key("Annots"))
                    try annotations(p[T035Conservation.key("Annots")], q[T035Conservation.key("Annots")], x, y, depth: depth + 1)
                }
                try dictionaries(p, q, x, y, removing: removed, depth: depth + 1)
            case (.array(let p), .array(let q)):
                guard p.count == q.count else { throw T035Conservation.loss() }
                for i in p.indices { try compare(p[i], q[i], x.map { try $0.item(i) }, y.map { try $0.item(i) }, depth: depth + 1) }
            case (.stream(let p, let rawA), .stream(let q, let rawB)):
                // This is the FINAL retained graph, not raw SDK transport.
                // Encoded bytes and every transport dictionary value must be
                // exact in addition to the bounded independent/CG decodes.
                guard rawA == rawB else { throw T035Conservation.loss() }
                guard let x, let y else { throw T035Conservation.loss() }
                let left = try before.decodedStream(rawA, dictionary: p), right = try after.decodedStream(rawB, dictionary: q)
                decodedBytes += left.count + right.count
                guard decodedBytes <= WorkerTransportCodec.maximumStageBytes * 2 else { throw OperationError(code: .resourceLimit) }
                guard left == right else { throw T035Conservation.loss() }
                // The bounded independent decoder establishes the allocation
                // ceiling BEFORE the second consumer asks CG to decode.
                let old = try x.stream(), new = try y.stream()
                guard old.2 == .raw, new.2 == .raw, old.1 == left, new.1 == right else { throw T035Conservation.loss() }
                try dictionaries(p, q, .dictionary(old.0), .dictionary(new.0),
                    removing: [], depth: depth + 1)
            default: guard a == b else { throw T035Conservation.loss() }
            }
        }

        func dictionaries(_ a: [Data: T035PDFValue], _ b: [Data: T035PDFValue], _ x: CGNode?, _ y: CGNode?,
                          removing: Set<Data>, depth: Int) throws {
            let keys = Set(a.keys).subtracting(removing)
            guard keys == Set(b.keys).subtracting(removing) else { throw T035Conservation.loss() }
            for name in keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                try compare(a[name]!, b[name]!, x.map { try $0.child(name) }, y.map { try $0.child(name) }, depth: depth + 1)
            }
        }

        func annotations(_ a: T035PDFValue?, _ b: T035PDFValue?, _ pageA: CGNode?, _ pageB: CGNode?, depth: Int) throws {
            let p = try a.map(before.array) ?? [], q = try b.map(after.array) ?? []
            let cgA: CGNode? = a == nil ? nil : try pageA.map { try $0.child(T035Conservation.key("Annots")) }
            let cgB: CGNode? = b == nil ? nil : try pageB.map { try $0.child(T035Conservation.key("Annots")) }
            let target: Int
            switch operation {
            case .add:
                guard annotationIndex == p.count, q.count == p.count + 1 else { throw T035Conservation.loss() }; target = p.count
            case .change:
                guard p.count == q.count, p.indices.contains(annotationIndex) else { throw T035Conservation.loss() }; target = annotationIndex
            case .remove:
                guard p.count == q.count + 1, p.indices.contains(annotationIndex) else { throw T035Conservation.loss() }; target = annotationIndex
            }
            if operation != .add {
                let selected = try before.dictionary(p[target])
                guard selected[T035Conservation.key("Subtype")] == .name(T035Conservation.key("Link")) || selected[T035Conservation.key("Subtype")] == .name(T035Conservation.key("FileAttachment")) else { throw T035Conservation.loss() }
            }
            for i in p.indices {
                if operation == .remove, i == target { continue }
                let next = operation == .remove && i > target ? i - 1 : i
                try compare(p[i], q[next], cgA.map { try $0.item(i) }, cgB.map { try $0.item(next) }, depth: depth + 1,
                    actionDelta: operation == .change && i == target)
            }
        }

    }
    private static func key(_ text: String) -> Data { Data(text.utf8) }
    private static func loss() -> OperationError { OperationError(code: .fidelityRequiresReview) }
}
