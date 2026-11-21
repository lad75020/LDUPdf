import Foundation
@testable import LDUPdf

/// Owned literal input and paired-loss writer; never a production producer.
nonisolated enum ReviewFixture {
    static let ink = UUID(uuidString:"41000000-0000-0000-0000-000000000001")!
    static let otherInk = UUID(uuidString:"41000000-0000-0000-0000-000000000002")!
    static let text = UUID(uuidString:"41000000-0000-0000-0000-000000000003")!
    static func pdf() -> Data {
        func stream(_ bytes: Data, _ extra: String = "") -> Data {
            var d = Data("<< /Length \(bytes.count) \(extra) >>\nstream\n".utf8); d.append(bytes); d.append(Data("\nendstream".utf8)); return d
        }
        func form(_ text: String, _ box: String, _ resources: String = "<< >>") -> Data {
            stream(Data(text.utf8),"/Type /XObject /Subtype /Form /BBox [\(box)] /Resources \(resources)")
        }
        let strings = [
            "<< /Type /Catalog /Pages 2 0 R /T041Alias [6 0 R 6 0 R] /T041Private (catalog-original) >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Resources << /Font << /F1 5 0 R /Unused 5 0 R >> /XObject << /Im 6 0 R /UnusedImage 6 0 R >> >> /Contents 7 0 R /Annots [8 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /CropBox [10 20 290 380] /Rotate 90 /Resources << /Font << /F1 5 0 R /Unused 5 0 R >> /XObject << /Im 6 0 R /UnusedImage 6 0 R >> >> /Contents 9 0 R /Annots [10 0 R 11 0 R 12 0 R 13 0 R 14 0 R 15 0 R 16 0 R] >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        ]
        var objects = strings.map { Data($0.utf8) }
        objects.append(stream(Data([32,128,224]),"/Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8"))
        objects.append(stream(Data("BT /F1 12 Tf 20 350 Td (untouched first-page text) Tj ET\n".utf8)))
        objects.append(Data("<< /Type /Annot /Subtype /Text /NM (first-page-note) /Rect [20 250 40 270] /Contents (untouched note) /F 4 /AP << /N 17 0 R >> >>".utf8))
        objects.append(stream(Data("BT /F1 12 Tf 30 330 Td (retained page text) Tj ET\nq 40 0 0 40 220 40 cm /Im Do Q\n0 0 0 RG 200 200 m 260 200 l S\n".utf8)))
        objects.append(Data("<< /Type /Annot /Subtype /Ink /NM (\(ink.uuidString)) /P 4 0 R /Rect [30 80 180 200] /InkList [[40 100 160 100] [40 140 160 140] [40 180 160 180]] /C [1 0 0] /BS << /W 2 /S /S >> /F 4 /T (Original ink author) /Contents (ink-canary) /M (D:20261116090000Z) /T041Private (retained ink private) /AP << /N 18 0 R >> >>".utf8))
        objects.append(Data("<< /Type /Annot /Subtype /Ink /NM (\(otherInk.uuidString)) /P 4 0 R /Rect [30 210 180 240] /InkList [[40 220 160 220]] /C [0 0 1] /BS << /W 2 /S /S >> /F 4 /AP << /N 19 0 R >> >>".utf8))
        objects.append(Data("<< /Type /Annot /Subtype /FreeText /NM (\(text.uuidString)) /Rect [200 100 260 130] /Contents (retained free text) /DA (/F1 10 Tf 0 g) /F 4 /AP << /N 20 0 R >> >>".utf8))
        objects.append(Data("<< /Type /Annot /Subtype /Square /NM (shape-canary) /Rect [200 140 260 190] /C [0 0 0] /BS << /W 1 /S /S >> /F 4 /AP << /N 21 0 R >> >>".utf8))
        objects.append(Data("<< /Type /Annot /Subtype /Text /NM (thread-root) /Rect [200 240 220 260] /Contents (retained root) /F 4 /AP << /N 17 0 R >> >>".utf8))
        objects.append(Data("<< /Type /Annot /Subtype /Text /NM (thread-reply) /Rect [230 240 250 260] /Contents (retained reply) /IRT 14 0 R /RT /R /T041Private (reply-canary) /F 4 /AP << /N 17 0 R >> >>".utf8))
        objects.append(Data("<< /Type /Annot /Subtype /T041Unknown /NM (unknown-import) /Rect [240 300 260 320] /F 1 /T041Private [3 0 R 6 0 R] >>".utf8))
        objects.append(form("0 1 1 rg 0 0 20 20 re f\n","0 0 20 20"))
        objects.append(form("1 0 0 RG 2 w 10 20 m 130 20 l S 10 60 m 130 60 l S 10 100 m 130 100 l S\n","0 0 150 120"))
        objects.append(form("0 0 1 RG 2 w 10 10 m 130 10 l S\n","0 0 150 30"))
        objects.append(form("BT /F1 10 Tf 2 12 Td (retained free text) Tj ET\n","0 0 60 30","<< /Font << /F1 5 0 R >> >>"))
        objects.append(form("0 0 0 RG 1 w 1 1 58 48 re S\n","0 0 60 50"))
        objects.append(Data("<< /Producer (T041OriginalProducer) /Keywords (alpha,beta) /T041Private << /Type /T041Metadata /Canary (info-original) >> >>".utf8))
        return write(objects: objects, trailer: [
            Data("Size".utf8): .number(String(objects.count + 1)),
            Data("Root".utf8): .reference(.init(object: 1, generation: 0)),
            Data("Info".utf8): .reference(.init(object: 22, generation: 0)),
            Data("ID".utf8): .array([.string(Data([0,1,2,3])), .string(Data([4,5,6,7]))])
        ])
    }
    static func mutate(_ bytes: Data, _ transform: (T035PDFSyntax, inout [T035PDFReference:T035PDFValue], inout [Data:T035PDFValue]) throws -> Void) throws -> Data {
        let syntax = try T035PDFSyntax(bytes)
        guard case .number(let text)? = syntax.trailer[Data("Size".utf8)], let count = Int(text) else { throw OperationError(code:.verificationFailed) }
        var objects = [T035PDFReference:T035PDFValue](), trailer = syntax.trailer
        for i in 1..<count { let r = T035PDFReference(object:i,generation:0); objects[r] = try syntax.object(r) }
        try transform(syntax,&objects,&trailer)
        let total = (objects.keys.map(\.object).max() ?? 0) + 1
        trailer[Data("Size".utf8)] = .number(String(total))
        return write(objects:(1..<total).map { encode(objects[.init(object:$0,generation:0)]!) },trailer:trailer)
    }
    private static func write(objects: [Data], trailer: [Data:T035PDFValue]) -> Data {
        var result = Data("%PDF-1.7\n%T041 owned fixture\n".utf8), offsets = [0]
        for (i,object) in objects.enumerated() { offsets.append(result.count); result.append(Data("\(i+1) 0 obj\n".utf8)); result.append(object); result.append(Data("\nendobj\n".utf8)) }
        let xref = result.count; result.append(Data("xref\n0 \(objects.count+1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { result.append(Data(String(format:"%010d 00000 n \n",offset).utf8)) }
        result.append(Data("trailer\n".utf8)); result.append(encode(.dictionary(trailer))); result.append(Data("\nstartxref\n\(xref)\n%%EOF\n".utf8)); return result
    }
    static func encode(_ value: T035PDFValue) -> Data {
        func name(_ data: Data) -> String { "/" + data.map { String(format:"#%02X",$0) }.joined() }
        switch value {
        case .null: return Data("null".utf8)
        case .boolean(let b): return Data((b ? "true":"false").utf8)
        case .number(let n): return Data(n.utf8)
        case .name(let n): return Data(name(n).utf8)
        case .string(let d): return Data(("<"+d.map { String(format:"%02X",$0) }.joined()+">").utf8)
        case .reference(let r): return Data("\(r.object) \(r.generation) R".utf8)
        case .array(let a): var d = Data("[ ".utf8); for v in a { d.append(encode(v)); d.append(32) }; d.append(93); return d
        case .dictionary(let a): var d = Data("<< ".utf8); for k in a.keys.sorted(by:{$0.lexicographicallyPrecedes($1)}) { d.append(Data((name(k)+" ").utf8)); d.append(encode(a[k]!)); d.append(32) }; d.append(Data(">>".utf8)); return d
        case .stream(let dictionary,let raw): var d = encode(.dictionary(dictionary)); d.append(Data("\nstream\n".utf8)); d.append(raw); d.append(Data("\nendstream".utf8)); return d
        }
    }
}
