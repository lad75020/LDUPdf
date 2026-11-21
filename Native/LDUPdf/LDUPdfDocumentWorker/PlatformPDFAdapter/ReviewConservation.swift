import CoreGraphics
import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif

/// Review-specific proof; the old T035 comparator is unchanged. This independently
/// derives intersected original strokes and proves their exact ordered removal,
/// every retained selected-annotation field, the complete non-Ink graph, raw AND
/// decoded streams, trailer/Info/IDs and global alias topology. Only regenerated
/// AP is a permitted subtree delta, additionally checked against literal ink.
nonisolated enum ReviewConservation {
    static func verifyInkErase(source: Data, candidate: Data, pageIndex: Int, annotationIndices: [Int],
                               path: [PDFPoint], radius: Double, safePoint: @escaping () throws -> Void = {}) throws {
        ReviewStageVerifier.trace(.eraseEntered)
        try ReviewAdmission.path(path)
        guard radius.isFinite, radius > 0, radius <= 1296, !annotationIndices.isEmpty, annotationIndices.count <= 128,
              annotationIndices == Array(Set(annotationIndices)).sorted() else { throw OperationError(code:.unsupportedContent) }
        let before = try T035PDFSyntax(source, safePoint: safePoint)
        do {
            let after = try T035PDFSyntax(candidate, safePoint: safePoint)
            guard let p = CGDataProvider(data: source as CFData), let old = CGPDFDocument(p),
                  let q = CGDataProvider(data: candidate as CFData), let new = CGPDFDocument(q) else { throw ReviewConservation.loss() }
            ReviewStageVerifier.trace(.eraseParsePassed);ReviewStageVerifier.trace(.erasePlanEntered)
            let comparison = try Comparison(before:before,after:after,original:old,candidate:new,pageIndex:pageIndex,
                annotationIndices:annotationIndices,path:path,radius:radius,safePoint:safePoint)
            ReviewStageVerifier.trace(.erasePlanPassed)
            ReviewStageVerifier.trace(.eraseGraphEntered);try comparison.run();ReviewStageVerifier.trace(.eraseGraphPassed)
            // Literal geometry/style, never a producer-rendered image oracle.
            for (index,plan) in comparison.plans.sorted(by:{$0.key < $1.key}) where plan.changed {
                ReviewStageVerifier.trace(.eraseOldAPEntered)
                try ReviewStageVerifier.inkAppearance(source,page:pageIndex,index:index,bounds:plan.bounds,
                    strokes:plan.strokes,color:plan.color,width:plan.width,opacity:plan.opacity,paint:plan.paint,safePoint:safePoint)
                ReviewStageVerifier.trace(.eraseOldAPPassed)
                if !plan.kept.isEmpty {
                    let offset = comparison.plans.filter { $0.key < index && $0.value.kept.isEmpty }.count
                    ReviewStageVerifier.trace(.eraseRetainedAPEntered)
                    let selected=try after.annotations(page:comparison.newPages[pageIndex])
                    guard selected.indices.contains(index-offset) else {throw loss()}
                    ReviewStageVerifier.trace(.retainedInkPaintEntered)
                    try plan.paint.requireAppearance(try after.dictionary(selected[index-offset]),syntax:after,bounds:plan.bounds,
                        strokes:plan.kept.map{plan.strokes[$0]},safePoint:safePoint)
                    ReviewStageVerifier.trace(.retainedInkPaintPassed)
                    try ReviewStageVerifier.inkAppearance(candidate,page:pageIndex,index:index-offset,bounds:plan.bounds,
                        strokes:plan.kept.map{plan.strokes[$0]},color:plan.color,width:plan.width,opacity:plan.opacity,paint:plan.paint,safePoint:safePoint)
                    ReviewStageVerifier.trace(.eraseRetainedAPPassed)
                }
            }
        } catch let error as OperationError where error.code == .cancelled || error.code == .resourceLimit { throw error }
        catch { throw OperationError(code: .fidelityRequiresReview) }
    }

    private nonisolated struct Plan {
        let bounds: CGRect, strokes: [[PDFPoint]], kept: [Int], color: PDFColorValue, width: Double, opacity: Double
        let paint:ReviewInkPaintStyle
        var changed: Bool { kept.count != strokes.count }
    }

    private nonisolated struct Pair: Hashable { let before: T035PDFReference; let after: T035PDFReference }
    private nonisolated enum CGNode {
        case object(CGPDFObjectRef), dictionary(CGPDFDictionaryRef)
        func dictionary() throws -> CGPDFDictionaryRef {
            switch self {
            case .dictionary(let d): return d
            case .object(let o):
                var d: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(o, .dictionary, &d), let d else { throw ReviewConservation.loss() }; return d
            }
        }
        func child(_ key: Data) throws -> CGNode {
            guard let key = String(data: key, encoding: .utf8), !key.contains("\0") else { throw ReviewConservation.loss() }
            var value: CGPDFObjectRef?
            guard CGPDFDictionaryGetObject(try dictionary(), key, &value), let value else { throw ReviewConservation.loss() }
            return .object(value)
        }
        func item(_ index: Int) throws -> CGNode {
            guard case .object(let o) = self else { throw ReviewConservation.loss() }
            var a: CGPDFArrayRef?, item: CGPDFObjectRef?
            guard CGPDFObjectGetValue(o, .array, &a), let a,
                  index < CGPDFArrayGetCount(a), CGPDFArrayGetObject(a, index, &item), let item else { throw ReviewConservation.loss() }
            return .object(item)
        }
        func stream() throws -> (CGPDFDictionaryRef, Data, CGPDFDataFormat) {
            guard case .object(let o) = self else { throw ReviewConservation.loss() }
            var s: CGPDFStreamRef?
            guard CGPDFObjectGetValue(o, .stream, &s), let s else { throw ReviewConservation.loss() }
            var format = CGPDFDataFormat.raw
            guard let data = CGPDFStreamCopyData(s, &format), CFDataGetLength(data) <= WorkerTransportCodec.maximumStageBytes else {
                throw OperationError(code: .resourceLimit)
            }
            guard let dictionary = CGPDFStreamGetDictionary(s) else { throw ReviewConservation.loss() }
            return (dictionary, data as Data, format)
        }
    }

    private nonisolated final class Comparison {
        let before: T035PDFSyntax, after: T035PDFSyntax
        let oldCG: CGPDFDocument, newCG: CGPDFDocument
        let oldPages: [T035PDFReference], newPages: [T035PDFReference]
        let pageIndex: Int
        var plans = [Int:Plan]()
        let safePoint: () throws -> Void
        var visited = Set<Pair>(), forward: [T035PDFReference: T035PDFReference] = [:], reverse: [T035PDFReference: T035PDFReference] = [:]
        var visitedNodes = 0, decodedBytes = 0

        init(before: T035PDFSyntax, after: T035PDFSyntax, original: CGPDFDocument, candidate: CGPDFDocument,
             pageIndex: Int, annotationIndices: [Int], path: [PDFPoint], radius: Double, safePoint: @escaping () throws -> Void) throws {
            self.before = before; self.after = after; self.pageIndex = pageIndex
            self.safePoint = safePoint
            guard !original.isEncrypted, !candidate.isEncrypted else { throw ReviewConservation.loss() }
            oldCG = original; newCG = candidate
            oldPages = try before.pageReferences(); newPages = try after.pageReferences()
            guard oldPages.count == newPages.count, original.numberOfPages == oldPages.count,
                  candidate.numberOfPages == newPages.count, oldPages.indices.contains(pageIndex) else { throw ReviewConservation.loss() }
            let annotations = try before.annotations(page:oldPages[pageIndex]); var work = 0
            for index in annotationIndices {
                guard annotations.indices.contains(index) else { throw ReviewConservation.loss() }
                let d = try before.dictionary(annotations[index])
                func key(_ s:String)->Data {before.key(s)}
                guard d[key("Subtype")] == .name(key("Ink")), d[key("IRT")] == nil, d[key("Popup")] == nil,
                      d[key("Parent")] == nil, d[key("A")] == nil, d[key("AA")] == nil,
                      d[key("Dest")] == nil,d[key("FS")] == nil,let rawFlags=d[key("F")],
                      let flags=before.integer(try before.resolve(rawFlags)),flags>=0,flags<=1023,flags & (1|2|32|64|128|512)==0,
                      let list = d[key("InkList")], let rectangle = d[key("Rect")], let c = d[key("C")] else { throw ReviewConservation.loss() }
                guard case .reference=annotations[index] else {throw ReviewConservation.loss()}
                var occurrences=0
                for page in oldPages {for item in try before.annotations(page:page){try safePoint();if item==annotations[index]{occurrences+=1}}}
                guard occurrences==1 else {throw ReviewConservation.loss()}
                func numbers(_ value: T035PDFValue) throws -> [Double] {
                    try before.array(value).map { item in
                        guard case .number(let n) = try before.resolve(item), let v=Double(n),v.isFinite else {throw ReviewConservation.loss()}; return v
                    }
                }
                let r = try numbers(rectangle), rgb = try numbers(c)
                guard r.count == 4, rgb.count == 3 else { throw ReviewConservation.loss() }
                var width = 1.0, opacity = 1.0
                if let bs=d[key("BS")], let w=try before.dictionary(bs)[key("W")] {
                    guard case .number(let n)=try before.resolve(w),let value=Double(n) else {throw ReviewConservation.loss()}; width=value
                } else if let border=d[key("Border")] { let n=try numbers(border); guard n.count==3 else {throw ReviewConservation.loss()};width=n[2] }
                if let ca=d[key("CA")] {guard case .number(let n)=try before.resolve(ca),let v=Double(n) else {throw ReviewConservation.loss()};opacity=v}
                let color = PDFColorValue(red:rgb[0],green:rgb[1],blue:rgb[2],alpha:1)
                _ = try ReviewStyle(color:color,opacity:opacity,width:width)
                let values = try before.array(list)
                let strokes = try values.map { item -> [PDFPoint] in
                    let n=try numbers(item);guard n.count>=4,n.count % 2==0,n.count<=8192 else {throw ReviewConservation.loss()}
                    return stride(from:0,to:n.count,by:2).map{PDFPoint(x:n[$0],y:n[$0+1])}
                }
                try ReviewAdmission.strokes(strokes)
                var kept = [Int]()
                for (s,stroke) in strokes.enumerated() {
                    let cost=(stroke.count-1)*(path.count-1);guard cost<=1_000_000-work else {throw OperationError(code:.resourceLimit)};work+=cost
                    var hit=false
                    for a in 0..<(stroke.count-1) { for b in 0..<(path.count-1) {
                        try safePoint()
                        if ReviewConservation.distance(stroke[a],stroke[a+1],path[b],path[b+1]) <= radius+width/2 {hit=true}
                    } }
                    if !hit {kept.append(s)}
                }
                let bounds=CGRect(x:r[0],y:r[1],width:r[2]-r[0],height:r[3]-r[1]);guard bounds.width>0,bounds.height>0 else {throw ReviewConservation.loss()}
                _ = try ReviewGeometry(bounds:.init(x:r[0],y:r[1],width:r[2]-r[0],height:r[3]-r[1]),strokes:strokes)
                let paint=try ReviewInkPaintStyle.original(d,syntax:before,bounds:bounds,strokes:strokes,
                    style:try ReviewStyle(color:color,opacity:opacity,width:width),safePoint:safePoint)
                plans[index]=Plan(bounds:bounds,strokes:strokes,kept:kept,color:color,width:width,opacity:opacity,paint:paint)
            }
            guard plans.values.contains(where:{$0.changed}) else {throw ReviewConservation.loss()}
        }

        func run() throws {
            guard let old = oldCG.catalog, let new = newCG.catalog else { throw ReviewConservation.loss() }
            try compare(before.root, after.root, .dictionary(old), .dictionary(new), depth: 0)
            // Size is xref bookkeeping; Root is already proved as a complete
            // graph. All remaining trailer metadata/IDs retain exact values.
            let keys = Set(before.trailer.keys).subtracting([ReviewConservation.key("Size"), ReviewConservation.key("Root")])
            guard keys == Set(after.trailer.keys).subtracting([ReviewConservation.key("Size"), ReviewConservation.key("Root")]) else { throw ReviewConservation.loss() }
            for name in keys {
                let left: CGNode?, right: CGNode?
                if name == ReviewConservation.key("Info") {
                    guard let a = oldCG.info, let b = newCG.info else { throw ReviewConservation.loss() }
                    left = .dictionary(a); right = .dictionary(b)
                } else { left = nil; right = nil }
                try compare(before.trailer[name]!, after.trailer[name]!, left, right, depth: 0)
            }
            try safePoint()
        }

        func compare(_ a: T035PDFValue, _ b: T035PDFValue, _ x: CGNode?, _ y: CGNode?,
                     depth: Int, inkPlan: Plan? = nil, selectedPage: Bool = false) throws {
            try safePoint(); visitedNodes += 1
            guard depth <= 96, visitedNodes <= T035PDFSyntax.maximumNodes else { throw OperationError(code: .resourceLimit) }
            switch (a, b) {
            case (.number(let p), .number(let q)):
                guard try T035PDFSyntax.sameNumber(p, q) else { throw ReviewConservation.loss() }
            case (.reference(let p), .reference(let q)):
                guard forward[p] == nil || forward[p] == q, reverse[q] == nil || reverse[q] == p else { throw ReviewConservation.loss() }
                forward[p] = q; reverse[q] = p
                guard visited.insert(Pair(before: p, after: q)).inserted else { return }
                let selected = p == oldPages[pageIndex]
                guard !selected || q == newPages[pageIndex] else { throw ReviewConservation.loss() }
                try compare(before.object(p), after.object(q), x, y, depth: depth + 1,
                    inkPlan: inkPlan, selectedPage: selected)
            case (.dictionary(let p), .dictionary(let q)):
                var removed = Set<Data>()
                if let inkPlan {
                    guard p[ReviewConservation.key("Subtype")] == .name(ReviewConservation.key("Ink")), q[ReviewConservation.key("Subtype")] == .name(ReviewConservation.key("Ink")),
                          let left=p[ReviewConservation.key("InkList")],let right=q[ReviewConservation.key("InkList")] else {throw ReviewConservation.loss()}
                    let a=try before.array(left),b=try after.array(right)
                    guard b.count==inkPlan.kept.count else {throw ReviewConservation.loss()}
                    let cx=try x.map{try $0.child(ReviewConservation.key("InkList"))},cy=try y.map{try $0.child(ReviewConservation.key("InkList"))}
                    for (n,k) in inkPlan.kept.enumerated() {try compare(a[k],b[n],cx.map{try $0.item(k)},cy.map{try $0.item(n)},depth:depth+1)}
                    removed.formUnion([ReviewConservation.key("InkList"),ReviewConservation.key("AP")])
                }
                if selectedPage {
                    removed.insert(ReviewConservation.key("Annots"))
                    try annotations(p[ReviewConservation.key("Annots")], q[ReviewConservation.key("Annots")], x, y, depth: depth + 1)
                }
                try dictionaries(p, q, x, y, removing: removed, depth: depth + 1)
            case (.array(let p), .array(let q)):
                guard p.count == q.count else { throw ReviewConservation.loss() }
                for i in p.indices { try compare(p[i], q[i], x.map { try $0.item(i) }, y.map { try $0.item(i) }, depth: depth + 1) }
            case (.stream(let p, let rawA), .stream(let q, let rawB)):
                // This is the FINAL retained graph, not raw SDK transport.
                // Encoded bytes and every transport dictionary value must be
                // exact in addition to the bounded independent/CG decodes.
                guard rawA == rawB else { throw ReviewConservation.loss() }
                guard let x, let y else { throw ReviewConservation.loss() }
                let left = try before.decodedStream(rawA, dictionary: p), right = try after.decodedStream(rawB, dictionary: q)
                decodedBytes += left.count + right.count
                guard decodedBytes <= WorkerTransportCodec.maximumStageBytes * 2 else { throw OperationError(code: .resourceLimit) }
                guard left == right else { throw ReviewConservation.loss() }
                // The bounded independent decoder establishes the allocation
                // ceiling BEFORE the second consumer asks CG to decode.
                let old = try x.stream(), new = try y.stream()
                guard old.2 == .raw, new.2 == .raw, old.1 == left, new.1 == right else { throw ReviewConservation.loss() }
                try dictionaries(p, q, .dictionary(old.0), .dictionary(new.0),
                    removing: [], depth: depth + 1)
            default: guard a == b else { throw ReviewConservation.loss() }
            }
        }

        func dictionaries(_ a: [Data: T035PDFValue], _ b: [Data: T035PDFValue], _ x: CGNode?, _ y: CGNode?,
                          removing: Set<Data>, depth: Int) throws {
            let keys = Set(a.keys).subtracting(removing)
            guard keys == Set(b.keys).subtracting(removing) else { throw ReviewConservation.loss() }
            for name in keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                try compare(a[name]!, b[name]!, x.map { try $0.child(name) }, y.map { try $0.child(name) }, depth: depth + 1)
            }
        }

        func annotations(_ a: T035PDFValue?, _ b: T035PDFValue?, _ pageA: CGNode?, _ pageB: CGNode?, depth: Int) throws {
            let p = try a.map(before.array) ?? [], q = try b.map(after.array) ?? []
            let cgA: CGNode? = a == nil ? nil : try pageA.map { try $0.child(ReviewConservation.key("Annots")) }
            let cgB: CGNode? = b == nil ? nil : try pageB.map { try $0.child(ReviewConservation.key("Annots")) }
            guard q.count == p.count-plans.values.filter({$0.kept.isEmpty}).count else {throw ReviewConservation.loss()}
            var next=0
            for i in p.indices {
                if let plan=plans[i],plan.kept.isEmpty {continue}
                try compare(p[i], q[next], cgA.map { try $0.item(i) }, cgB.map { try $0.item(next) }, depth: depth + 1,
                    inkPlan: plans[i].flatMap{$0.changed ? $0:nil})
                next+=1
            }
        }

    }
    private static func key(_ text: String) -> Data { Data(text.utf8) }
    private static func loss() -> OperationError { OperationError(code: .fidelityRequiresReview) }
    /// Independent orientation/end-distance calculation, separate from the
    /// producer's closest-parameter algorithm and the native observation.
    private static func distance(_ a:PDFPoint,_ b:PDFPoint,_ c:PDFPoint,_ d:PDFPoint)->Double {
        func cross(_ p:PDFPoint,_ q:PDFPoint,_ r:PDFPoint)->Double {(q.x-p.x)*(r.y-p.y)-(q.y-p.y)*(r.x-p.x)}
        func point(_ p:PDFPoint,_ q:PDFPoint,_ r:PDFPoint)->Double {
            let x=r.x-q.x,y=r.y-q.y,t=max(0,min(1,((p.x-q.x)*x+(p.y-q.y)*y)/(x*x+y*y)))
            return hypot(p.x-q.x-t*x,p.y-q.y-t*y)
        }
        let x=cross(a,b,c),y=cross(a,b,d),u=cross(c,d,a),v=cross(c,d,b)
        if ((x<=0 && y>=0)||(x>=0 && y<=0)) && ((u<=0 && v>=0)||(u>=0 && v<=0)) &&
            max(min(a.x,b.x),min(c.x,d.x))<=min(max(a.x,b.x),max(c.x,d.x)) &&
            max(min(a.y,b.y),min(c.y,d.y))<=min(max(a.y,b.y),max(c.y,d.y)) {return 0}
        return min(min(point(a,c,d),point(b,c,d)),min(point(c,a,b),point(d,a,b)))
    }
}
