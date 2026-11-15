import CoreGraphics
import Foundation

/// Independent Core Graphics interpretation of a deliberately closed page-
/// content profile. PDFium never supplies this model. Unsupported operators,
/// nontrivial fonts, clipping, forms, patterns, inline images and active marked
/// content refuse. Unselected pages need no such restriction: exact payload,
/// graph and raster conservation protect them.
nonisolated struct PresentationDraw: Equatable {
    let tag: String?
    let rectangle: CGRect?
    let text: String?
    let origin: CGPoint?
    let fontSize: Double?
    let color: [Double] // exact source numbers; no retained-color tolerance
    let alpha: Double
}
nonisolated final class PresentationContentScanner {
    private struct State {
        var matrix = CGAffineTransform.identity
        var color: [Double] = [0, 0, 0]
        var alpha = 1.0
        var size = 0.0
        var font = false
    }
    private var state = State(), saved = [State]()
    private var points = [CGPoint](), closed = false, inText = false, shown = false
    private var textMatrix = CGAffineTransform.identity
    private var tag: String?, markStart: Int?
    private var failure: (any Error)?
    private var draws = [PresentationDraw]()
    private let safePoint: () throws -> Void
    private init(_ safePoint: @escaping () throws -> Void) { self.safePoint = safePoint }

    static func read(page: CGPDFPage, streams: [Data], safePoint: () throws -> Void) throws -> [PresentationDraw] {
        try PresentationOperatorAdmission.check(streams)
        return try withoutActuallyEscaping(safePoint) { check in
            let owner = PresentationContentScanner(check)
            guard let table = CGPDFOperatorTableCreate() else { throw OperationError(code: .resourceLimit) }
            defer { CGPDFOperatorTableRelease(table) }
            CGPDFOperatorTableSetCallback(table, "q") { s,p in PresentationContentScanner.invoke(s,p,"q") }
            CGPDFOperatorTableSetCallback(table, "Q") { s,p in PresentationContentScanner.invoke(s,p,"Q") }
            CGPDFOperatorTableSetCallback(table, "cm") { s,p in PresentationContentScanner.invoke(s,p,"cm") }
            CGPDFOperatorTableSetCallback(table, "rg") { s,p in PresentationContentScanner.invoke(s,p,"rg") }
            CGPDFOperatorTableSetCallback(table, "g") { s,p in PresentationContentScanner.invoke(s,p,"g") }
            CGPDFOperatorTableSetCallback(table, "gs") { s,p in PresentationContentScanner.invoke(s,p,"gs") }
            CGPDFOperatorTableSetCallback(table, "re") { s,p in PresentationContentScanner.invoke(s,p,"re") }
            CGPDFOperatorTableSetCallback(table, "m") { s,p in PresentationContentScanner.invoke(s,p,"m") }
            CGPDFOperatorTableSetCallback(table, "l") { s,p in PresentationContentScanner.invoke(s,p,"l") }
            CGPDFOperatorTableSetCallback(table, "h") { s,p in PresentationContentScanner.invoke(s,p,"h") }
            CGPDFOperatorTableSetCallback(table, "f") { s,p in PresentationContentScanner.invoke(s,p,"f") }
            CGPDFOperatorTableSetCallback(table, "f*") { s,p in PresentationContentScanner.invoke(s,p,"f") }
            CGPDFOperatorTableSetCallback(table, "F") { s,p in PresentationContentScanner.invoke(s,p,"f") }
            CGPDFOperatorTableSetCallback(table, "BT") { s,p in PresentationContentScanner.invoke(s,p,"BT") }
            CGPDFOperatorTableSetCallback(table, "ET") { s,p in PresentationContentScanner.invoke(s,p,"ET") }
            CGPDFOperatorTableSetCallback(table, "Tf") { s,p in PresentationContentScanner.invoke(s,p,"Tf") }
            CGPDFOperatorTableSetCallback(table, "Tm") { s,p in PresentationContentScanner.invoke(s,p,"Tm") }
            CGPDFOperatorTableSetCallback(table, "Td") { s,p in PresentationContentScanner.invoke(s,p,"Td") }
            CGPDFOperatorTableSetCallback(table, "Tj") { s,p in PresentationContentScanner.invoke(s,p,"Tj") }
            CGPDFOperatorTableSetCallback(table, "TJ") { s,p in PresentationContentScanner.invoke(s,p,"TJ") }
            CGPDFOperatorTableSetCallback(table, "BDC") { s,p in PresentationContentScanner.invoke(s,p,"BDC") }
            CGPDFOperatorTableSetCallback(table, "EMC") { s,p in PresentationContentScanner.invoke(s,p,"EMC") }
            CGPDFOperatorTableSetCallback(table, "Tc") { s,p in PresentationContentScanner.invoke(s,p,"Tc") }
            CGPDFOperatorTableSetCallback(table, "Tw") { s,p in PresentationContentScanner.invoke(s,p,"Tw") }
            CGPDFOperatorTableSetCallback(table, "Tz") { s,p in PresentationContentScanner.invoke(s,p,"Tz") }
            CGPDFOperatorTableSetCallback(table, "Ts") { s,p in PresentationContentScanner.invoke(s,p,"Ts") }
            CGPDFOperatorTableSetCallback(table, "Tr") { s,p in PresentationContentScanner.invoke(s,p,"Tr") }
            CGPDFOperatorTableSetCallback(table, "TL") { s,p in PresentationContentScanner.invoke(s,p,"TL") }
            CGPDFOperatorTableSetCallback(table, "G") { s,p in PresentationContentScanner.invoke(s,p,"G") }
            CGPDFOperatorTableSetCallback(table, "RG") { s,p in PresentationContentScanner.invoke(s,p,"RG") }
            CGPDFOperatorTableSetCallback(table, "w") { s,p in PresentationContentScanner.invoke(s,p,"w") }
            CGPDFOperatorTableSetCallback(table, "J") { s,p in PresentationContentScanner.invoke(s,p,"J") }
            CGPDFOperatorTableSetCallback(table, "j") { s,p in PresentationContentScanner.invoke(s,p,"j") }
            CGPDFOperatorTableSetCallback(table, "M") { s,p in PresentationContentScanner.invoke(s,p,"M") }
            let stream = CGPDFContentStreamCreateWithPage(page)
            defer { CGPDFContentStreamRelease(stream) }
            let scanner = CGPDFScannerCreate(stream, table, Unmanaged.passUnretained(owner).toOpaque())
            defer { CGPDFScannerRelease(scanner) }
            let success = CGPDFScannerScan(scanner)
            if let failure = owner.failure { throw failure }
            guard success, owner.saved.isEmpty, owner.points.isEmpty, !owner.inText, owner.tag == nil else {
                throw OperationError(code: .unsupportedContent)
            }
            return owner.draws
        }
    }
    private static func invoke(_ scanner: CGPDFScannerRef, _ info: UnsafeMutableRawPointer?, _ op: String) {
        guard let info else { CGPDFScannerStop(scanner); return }
        let owner = Unmanaged<PresentationContentScanner>.fromOpaque(info).takeUnretainedValue()
        do {
            try owner.safePoint(); try owner.apply(op, scanner)
            var extra: CGPDFObjectRef?
            guard !CGPDFScannerPopObject(scanner, &extra) else { throw OperationError(code: .unsupportedContent) }
        } catch { owner.failure = error; CGPDFScannerStop(scanner) }
    }
    private func numbers(_ count: Int, _ scanner: CGPDFScannerRef) throws -> [Double] {
        Array(try (0..<count).map { _ in
            var number: CGPDFReal = 0
            guard CGPDFScannerPopNumber(scanner, &number), number.isFinite, abs(number) <= 1_000_000 else {
                throw OperationError(code: .unsupportedContent)
            }; return Double(number)
        }.reversed())
    }
    private func name(_ s: CGPDFScannerRef) throws -> String {
        var pointer: UnsafePointer<CChar>?
        guard CGPDFScannerPopName(s, &pointer), let pointer else { throw OperationError(code: .unsupportedContent) }
        return String(cString: pointer)
    }
    private func dictionary(_ s: CGPDFScannerRef, category: String, key: String) throws -> CGPDFDictionaryRef {
        guard let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(s), category, key) else {
            throw OperationError(code: .unsupportedContent)
        }
        var value: CGPDFDictionaryRef?
        guard CGPDFObjectGetValue(object, .dictionary, &value), let value else { throw OperationError(code: .unsupportedContent) }
        return value
    }
    private func append(_ draw: PresentationDraw) throws {
        guard draws.count < 10_000 else { throw OperationError(code: .resourceLimit) }
        draws.append(draw)
    }
    private func ascii(_ string: CGPDFStringRef) throws -> String {
        let count = CGPDFStringGetLength(string)
        guard count > 0, count <= 4096, let bytes = CGPDFStringGetBytePtr(string) else { throw OperationError(code: .unsupportedContent) }
        let data = Data(bytes: bytes, count: count)
        guard data.allSatisfy({ (32...126).contains($0) }), let value = String(data: data, encoding: .ascii) else {
            throw OperationError(code: .unsupportedContent)
        }; return value
    }
    private func apply(_ op: String, _ s: CGPDFScannerRef) throws {
        func require(_ condition: Bool) throws { if !condition { throw OperationError(code: .unsupportedContent) } }
        switch op {
        case "q": try require(!inText && saved.count < 32); saved.append(state)
        case "Q":
            try require(!inText && points.isEmpty)
            guard let previous = saved.popLast() else { throw OperationError(code: .unsupportedContent) }; state = previous
        case "cm":
            let n = try numbers(6, s); try require(!inText && points.isEmpty && n[1] == 0 && n[2] == 0 && n[0] > 0 && n[3] > 0)
            state.matrix = CGAffineTransform(a: n[0], b: 0, c: 0, d: n[3], tx: n[4], ty: n[5]).concatenating(state.matrix)
            try require([state.matrix.a, state.matrix.d, state.matrix.tx, state.matrix.ty].allSatisfy { $0.isFinite && abs($0) <= 1_000_000 })
        case "rg", "g":
            let color = try numbers(op == "rg" ? 3 : 1, s); try require(color.allSatisfy { (0...1).contains($0) })
            state.color = color.count == 1 ? Array(repeating: color[0], count: 3) : color
        case "gs":
            let d = try dictionary(s, category: "ExtGState", key: name(s))
            let keys = try PresentationReadback.keys(d)
            try require(keys.isSubset(of: ["Type", "BM", "ca", "CA"]))
            for key in ["ca", "CA"] {
                var value: CGPDFReal = 1
                if keys.contains(key) { try require(CGPDFDictionaryGetNumber(d, key, &value) && value > 0 && value <= 1) }
                if key == "ca" && keys.contains(key) { state.alpha = Double(value) }
            }
            if keys.contains("BM") { var p: UnsafePointer<CChar>?; try require(CGPDFDictionaryGetName(d, "BM", &p) && p.map { String(cString: $0) == "Normal" } == true) }
            if keys.contains("Type") { var p: UnsafePointer<CChar>?; try require(CGPDFDictionaryGetName(d, "Type", &p) && p.map { String(cString: $0) == "ExtGState" } == true) }
        case "re":
            let n = try numbers(4, s); try require(!inText && points.isEmpty && n[2] > 0 && n[3] > 0)
            points = [CGPoint(x:n[0],y:n[1]), CGPoint(x:n[0]+n[2],y:n[1]), CGPoint(x:n[0]+n[2],y:n[1]+n[3]), CGPoint(x:n[0],y:n[1]+n[3])]; closed = true
        case "m", "l":
            let n = try numbers(2, s); try require(!inText && points.count < 5 && (op == "m" ? points.isEmpty : !points.isEmpty))
            points.append(CGPoint(x: n[0], y: n[1])); closed = false
        case "h": try require(!inText && (points.count == 4 || (points.count == 5 && points.first == points.last))); closed = true
        case "f":
            if points.count == 5 && points.first == points.last { points.removeLast() }
            try require(!inText && closed && points.count == 4)
            let p = points.map { $0.applying(state.matrix) }
            // Exact axis-aligned rectangle; no ignored curves, clipping or path segments.
            try require(p[0].y == p[1].y && p[1].x == p[2].x && p[2].y == p[3].y && p[3].x == p[0].x && p[1].x > p[0].x && p[3].y > p[0].y)
            try append(.init(tag: tag, rectangle: CGRect(x:p[0].x,y:p[0].y,width:p[1].x-p[0].x,height:p[3].y-p[0].y), text:nil, origin:nil, fontSize:nil, color:state.color, alpha:state.alpha))
            points = []; closed = false
        case "BT": try require(!inText && points.isEmpty); inText = true; shown = false; textMatrix = .identity
        case "ET": try require(inText && shown); inText = false
        case "Tf":
            let size = try numbers(1, s)[0], font = try dictionary(s, category:"Font", key:name(s))
            try require(inText && size > 0 && size <= 1296)
            try require(try PresentationReadback.keys(font).isSubset(of: ["Type", "Subtype", "BaseFont", "Encoding"]))
            for (key, expected) in [("Type","Font"),("Subtype","Type1"),("BaseFont","Helvetica")] {
                var p: UnsafePointer<CChar>?
                try require(CGPDFDictionaryGetName(font,key,&p) && p.map { String(cString:$0) == expected } == true)
            }
            if try PresentationReadback.keys(font).contains("Encoding") {
                var p: UnsafePointer<CChar>?; try require(CGPDFDictionaryGetName(font,"Encoding",&p) && p.map { String(cString:$0) == "WinAnsiEncoding" } == true)
            }
            state.size = size; state.font = true
        case "Tm":
            let n = try numbers(6,s); try require(inText && !shown && n[0] == 1 && n[1] == 0 && n[2] == 0 && n[3] == 1)
            textMatrix = CGAffineTransform(translationX:n[4],y:n[5])
        case "Td":
            let n = try numbers(2,s); try require(inText && !shown); textMatrix = textMatrix.translatedBy(x:n[0],y:n[1])
        case "Tj", "TJ":
            try require(inText && !shown && state.font && state.matrix.a == 1 && state.matrix.d == 1)
            var text = ""
            if op == "Tj" {
                var value: CGPDFStringRef?; try require(CGPDFScannerPopString(s,&value)); guard let value else { throw OperationError(code:.unsupportedContent) }; text = try ascii(value)
            } else {
                var array: CGPDFArrayRef?; try require(CGPDFScannerPopArray(s,&array)); guard let array else { throw OperationError(code:.unsupportedContent) }
                // Nonzero kerning needs a richer position model; refuse it.
                try require(CGPDFArrayGetCount(array) <= 64)
                for i in 0..<CGPDFArrayGetCount(array) {
                    var string: CGPDFStringRef?
                    if CGPDFArrayGetString(array,i,&string), let string { text += try ascii(string) }
                    else { var n:CGPDFReal = 0; try require(CGPDFArrayGetNumber(array,i,&n) && n == 0) }
                }
                try require(!text.isEmpty && text.utf8.count <= 4096)
            }
            let origin = CGPoint.zero.applying(textMatrix).applying(state.matrix)
            try append(.init(tag:tag,rectangle:nil,text:text,origin:origin,fontSize:state.size,color:state.color,alpha:state.alpha)); shown = true
        case "BDC":
            try require(!inText && tag == nil && points.isEmpty)
            var object:CGPDFObjectRef?; try require(CGPDFScannerPopObject(s,&object)); guard let object else { throw OperationError(code:.unsupportedContent) }
            let name = try name(s); try require(name == "LDUPdfPresentation")
            var d:CGPDFDictionaryRef?
            if CGPDFObjectGetType(object) == .dictionary { _ = CGPDFObjectGetValue(object,.dictionary,&d) }
            else if CGPDFObjectGetType(object) == .name {
                var key:UnsafePointer<CChar>?; try require(CGPDFObjectGetValue(object,.name,&key)); guard let key else { throw OperationError(code:.unsupportedContent) }
                d = try dictionary(s,category:"Properties",key:String(cString:key))
            }
            guard let d else { throw OperationError(code:.unsupportedContent) }
            try require(try PresentationReadback.keys(d) == ["Tag"])
            var value:CGPDFStringRef?; try require(CGPDFDictionaryGetString(d,"Tag",&value)); guard let value, let text = CGPDFStringCopyTextString(value) else { throw OperationError(code:.unsupportedContent) }
            tag = try PresentationTagValue(rawValue:text as String).rawValue; markStart = draws.count
        case "EMC":
            try require(!inText && tag != nil && markStart.map { draws.count == $0+1 } == true)
            tag = nil; markStart = nil
        case "Tc", "Tw", "Ts", "Tr", "TL", "Tz":
            let n = try numbers(1,s)[0]; try require(inText && n == (op == "Tz" ? 100 : 0))
        case "G", "RG":
            let n = try numbers(op == "G" ? 1 : 3,s); try require(n.allSatisfy { (0...1).contains($0) }) // no stroke operation admitted
        case "w", "J", "j", "M": _ = try numbers(1,s) // inert without strokes, audited by closed operator profile
        default: throw OperationError(code:.unsupportedContent)
        }
    }
}

/// Scanner tables silently skip unknown operators. This independent bounded
/// lexer verifies EVERY operator and exact operand count, including trailing
/// operands. It handles escaped strings/names/containers, never rewrites bytes.
private nonisolated enum PresentationOperatorAdmission {
    private static let counts = ["q":0,"Q":0,"cm":6,"rg":3,"g":1,"gs":1,"re":4,"m":2,"l":2,"h":0,"f":0,"f*":0,"F":0,
        "BT":0,"ET":0,"Tf":2,"Tm":6,"Td":2,"Tj":1,"TJ":1,"BDC":2,"EMC":0,"Tc":1,"Tw":1,"Tz":1,"Ts":1,"Tr":1,"TL":1,"G":1,"RG":3,"w":1,"J":1,"j":1,"M":1]
    static func check(_ streams:[Data]) throws {
        guard streams.reduce(0, { $0+$1.count }) <= 4*1024*1024 else { throw OperationError(code:.resourceLimit) }
        var bytes=[UInt8](); for stream in streams { bytes.append(contentsOf:stream); bytes.append(10) }
        var lexer=Lexer(bytes:bytes), operands=0, operators=0
        while true {
            lexer.white(); if lexer.i == bytes.count { break }
            if lexer.isObjectStart {
                try lexer.object(0); operands += 1; guard operands <= 6 else { throw OperationError(code:.unsupportedContent) }
            } else {
                let start=lexer.i
                while lexer.i < bytes.count && !Lexer.delimiter(bytes[lexer.i]) { lexer.i += 1 }
                guard lexer.i > start, let op=String(bytes:bytes[start..<lexer.i],encoding:.ascii), counts[op] == operands else { throw OperationError(code:.unsupportedContent) }
                operands=0; operators += 1; guard operators <= 100_000 else { throw OperationError(code:.resourceLimit) }
            }
        }
        guard operands == 0 else { throw OperationError(code:.unsupportedContent) }
    }
    private struct Lexer {
        let bytes:[UInt8]; var i=0
        static func delimiter(_ b:UInt8)->Bool { [0,9,10,12,13,32,37,40,41,47,60,62,91,93].contains(b) }
        mutating func white() {
            while i < bytes.count {
                if [0,9,10,12,13,32].contains(bytes[i]) { i += 1 }
                else if bytes[i] == 37 { while i < bytes.count && bytes[i] != 10 && bytes[i] != 13 { i += 1 } }
                else { return }
            }
        }
        var isObjectStart:Bool {
            guard i < bytes.count else { return false }
            return [40,47,60,91,43,45,46].contains(bytes[i]) || (48...57).contains(bytes[i])
        }
        mutating func object(_ depth:Int) throws {
            guard depth < 32, i < bytes.count else { throw OperationError(code:.resourceLimit) }
            let b=bytes[i]; i += 1
            if b == 40 {
                var nesting=1
                while i < bytes.count && nesting > 0 {
                    let v=bytes[i]; i += 1
                    if v == 92 { guard i < bytes.count else { throw OperationError(code:.unsupportedContent) }; i += 1 }
                    else if v == 40 { nesting += 1; guard nesting <= 32 else { throw OperationError(code:.resourceLimit) } }
                    else if v == 41 { nesting -= 1 }
                }
                guard nesting == 0 else { throw OperationError(code:.unsupportedContent) }
            } else if b == 47 {
                let start=i; while i < bytes.count && !Self.delimiter(bytes[i]) { i += 1 }
                guard i > start else { throw OperationError(code:.unsupportedContent) }
            } else if b == 91 || (b == 60 && i < bytes.count && bytes[i] == 60) {
                let dictionary=b == 60; if dictionary { i += 1 }
                var count=0
                while true {
                    white(); guard i < bytes.count else { throw OperationError(code:.unsupportedContent) }
                    if dictionary && bytes[i] == 62 { i += 1; guard i < bytes.count && bytes[i] == 62 else { throw OperationError(code:.unsupportedContent) }; i += 1; break }
                    if !dictionary && bytes[i] == 93 { i += 1; break }
                    try object(depth+1); count += 1; guard count <= 4096 else { throw OperationError(code:.resourceLimit) }
                }
                guard !dictionary || count % 2 == 0 else { throw OperationError(code:.unsupportedContent) }
            } else if b == 60 {
                while i < bytes.count && bytes[i] != 62 {
                    guard [0,9,10,12,13,32].contains(bytes[i]) || (48...57).contains(bytes[i]) || (65...70).contains(bytes[i]) || (97...102).contains(bytes[i]) else { throw OperationError(code:.unsupportedContent) }; i += 1
                }
                guard i < bytes.count else { throw OperationError(code:.unsupportedContent) }; i += 1
            } else {
                let start=i-1; while i < bytes.count && !Self.delimiter(bytes[i]) { i += 1 }
                let value=String(bytes:bytes[start..<i],encoding:.ascii) ?? ""
                guard (Double(value)?.isFinite == true && !value.lowercased().contains("e")) || ["true","false","null"].contains(value) else { throw OperationError(code:.unsupportedContent) }
            }
        }
    }
}
