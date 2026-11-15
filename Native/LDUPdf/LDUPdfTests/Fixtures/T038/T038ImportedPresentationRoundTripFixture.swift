import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// SOURCE ONLY. The input is the existing DEFAULT T036 fixture, never rewritten here.
nonisolated enum T038ImportedPresentationRoundTripFixture {
    static let common = ["Q2-UNDO", "Q2-REDO", "Q2-STALE", "Q2-SAVEAS", "Q2-SOURCE"]
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func require(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        guard value else { XCTFail("Imported presentation literal assertion failed", file: file, line: line); throw OperationError(code: .verificationFailed) }
    }
    struct Files: Sendable {
        let root: URL, source: Data
        var sourceURL: URL { root.appendingPathComponent("original.pdf") }
        var collision: URL { root.appendingPathComponent("existing.pdf") }
        var alias: URL { root.appendingPathComponent("source-alias.pdf") }
        var traversal: URL { URL(fileURLWithPath: root.path + "/walk/../original.pdf") }
        func finish() throws { try require(Data(contentsOf: sourceURL) == source); try FileManager.default.removeItem(at: root) }
    }
    static func make() throws -> Files {
        let fm = FileManager.default
        guard let path = realpath(fm.temporaryDirectory.path, nil) else { throw OperationError(code: .verificationFailed) }
        defer { free(path) }
        let root = URL(fileURLWithPath: String(cString: path), isDirectory: true).appendingPathComponent("T038-IMPORTED-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let files = Files(root: root, source: T036Fixtures.pdf())
            try files.source.write(to: files.sourceURL, options: .withoutOverwriting)
            try fm.setAttributes([.posixPermissions: 0o400], ofItemAtPath: files.sourceURL.path)
            try Data("T038 existing destination canary".utf8).write(to: files.collision, options: .withoutOverwriting)
            try fm.createSymbolicLink(at: files.alias, withDestinationURL: files.sourceURL)
            try fm.createDirectory(at: root.appendingPathComponent("walk"), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try fm.createDirectory(at: root.appendingPathComponent("host-store"), withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            return files
        } catch { try fm.removeItem(at: root); throw error }
    }
    static func inventory(_ root: URL) throws -> [String: String] {
        let fm = FileManager.default, iterator = try XCTUnwrap(fm.enumerator(at: root, includingPropertiesForKeys: nil))
        var result: [String: String] = [:]
        for case let url as URL in iterator {
            let relative = String(url.path.dropFirst(root.path.count + 1)); var s = stat()
            try require(lstat(url.path, &s) == 0)
            let type = s.st_mode & mode_t(S_IFMT), mode = String(s.st_mode & 0o777, radix: 8)
            if type == mode_t(S_IFLNK) {
                try require(fm.destinationOfSymbolicLink(atPath: url.path) == root.appendingPathComponent("original.pdf").path)
                result[relative] = "symlink:original.pdf"
            } else if type == mode_t(S_IFREG) {
                result[relative] = "file:\(mode):\(s.st_dev):\(s.st_ino):\(s.st_size):\(s.st_uid):\(s.st_gid):\(s.st_flags):\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec):\(s.st_ctimespec.tv_sec):\(s.st_ctimespec.tv_nsec):" + hash(try Data(contentsOf: url))
            } else { try require(type == mode_t(S_IFDIR)); result[relative] = "directory:" + mode }
        }
        return result
    }
    static func mode(_ url: URL) throws -> Int {
        try XCTUnwrap((FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue)
    }
    static func spec(_ session: DocumentSession, id: UUID, blue: Bool) -> PresentationSpecValue {
        .init(elementID: id, kind: .background, pageIDs: [session.pageIDs[0]], value: "", style: nil,
            color: .init(red: blue ? 0 : 1, green: 0, blue: blue ? 1 : 0, alpha: 1), opacity: 1,
            position: blue ? nil : .init(x: 20, y: 20), batesPrefix: nil, batesSuffix: nil, batesStart: nil, batesPadding: nil)
    }
    /// stage 0 = original; 1 = full blue page 0; 2 = blank white page 0.
    /// Pixel expectations and selected primitive counts are literal, not candidate derived.
    static func observe(_ bytes: Data, original: Data, stage: Int, tag: String) throws -> Data {
        try Graph(original, bytes).compare(stage: stage, tag: tag)
        let syntax = try T035PDFSyntax(bytes), refs = try syntax.pageReferences()
        let cg = try XCTUnwrap(CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) }), kit = try XCTUnwrap(PDFDocument(data: bytes))
        try require(cg.numberOfPages == 3 && kit.pageCount == 3)
        var pages: [[String: Any]] = []
        for i in 0..<3 {
            let page = try XCTUnwrap(cg.page(at: i + 1)), paint = try T038ImportedPaint.read(page)
            try require(page.getBoxRect(.mediaBox) == CGRect(x: 0, y: 0, width: 300, height: 400)
                && page.getBoxRect(.cropBox) == page.getBoxRect(.mediaBox) && page.rotationAngle == 0)
            try require((kit.page(at: i)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            let selected = i == 0 && stage != 0
            let expected: [T038ImportedPaint.Draw] = selected ? (stage == 1 ? [.init(tag: tag, rectangle: [0,0,300,400], rgb: [0,0,1], alpha: 1)] : [])
                : [.init(tag: nil, rectangle: [Double(20 + 10 * i),20,40,30], rgb: i == 1 ? [0,0,1] : [1,0,0], alpha: 1)]
            try require(paint.draws == expected && paint.occurrences == (selected && stage == 1 ? [tag] : []))
            var rasters: [[String: Any]] = []
            for scale in [1, 2] {
                let pixels = try raster(page, scale: scale), width = 300 * scale, height = 400 * scale
                let sourcePixels = try raster(XCTUnwrap(CGDataProvider(data: original as CFData).flatMap { CGPDFDocument($0) }?.page(at: i + 1)), scale: scale)
                for row in 0..<height { for x in 0..<width {
                    let y = height - 1 - row, offset = (row * width + x) * 4
                    let inRect = x >= (20 + 10 * i) * scale && x < (60 + 10 * i) * scale && y >= 20 * scale && y < 50 * scale
                    let rgb: [UInt8] = selected ? (stage == 1 ? [0,0,255] : [255,255,255]) : (inRect ? (i == 1 ? [0,0,255] : [255,0,0]) : [255,255,255])
                    try require(Array(pixels[offset..<offset+4]) == rgb + [255])
                } }
                if !selected { try require(pixels == sourcePixels) }
                rasters.append(["dpi": 72 * scale, "width": width, "height": height, "rgbaSHA256": hash(pixels), "originalRGBA_SHA256": hash(sourcePixels), "allPixelsChecked": true])
            }
            let dictionary = try syntax.dictionary(.reference(refs[i]))
            pages.append(["physicalOrdinal": i, "mediaBox": [0,0,300,400], "cropBox": [0,0,300,400], "rotation": 0,
                "draws": try JSONSerialization.jsonObject(with: JSONEncoder().encode(paint.draws)), "tagOccurrences": paint.occurrences,
                "fullRasters": rasters, "text": kit.page(at: i)?.string ?? "", "pageGraph": String(describing: dictionary),
                "contentStreams": try streams(syntax, XCTUnwrap(dictionary[d("Contents")]))])
        }
        let facts: [String: Any] = ["sha256": hash(bytes), "byteCount": bytes.count, "stage": stage, "orderedPages": pages,
            "catalogGraph": String(describing: try syntax.dictionary(syntax.root)), "trailerGraph": String(describing: syntax.trailer),
            "Info": "ABSENT", "ID": "ABSENT", "Lang": "en", "strictOriginalGraphCompared": true,
            "externalPixelsQualified": false, "reference": "default T036 ORIGINAL + literal geometry/RGB/full blue or white; CG/PDFKit observers only"]
        return try JSONSerialization.data(withJSONObject: facts, options: [.sortedKeys, .prettyPrinted])
    }
    static func d(_ text: String) -> Data { Data(text.utf8) }
    private static func streams(_ syntax: T035PDFSyntax, _ value: T035PDFValue) throws -> [[String: Any]] {
        switch try syntax.resolve(value) {
        case .array(let values): return try values.flatMap { try streams(syntax, $0) }
        case .stream(let fields, let raw): return [["dictionary": String(describing: fields), "rawEncodedHex": raw.map { String(format: "%02x", $0) }.joined(), "rawSHA256": hash(raw), "decodedSHA256": hash(try syntax.decodedStream(raw, dictionary: fields))]]
        default: throw OperationError(code: .verificationFailed)
        }
    }
    private static func raster(_ page: CGPDFPage, scale: Int) throws -> Data {
        let width = 300 * scale, height = 400 * scale; var pixels = Data(count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let c = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: width, height: height))
            c.scaleBy(x: CGFloat(scale), y: CGFloat(scale)); c.drawPDFPage(page)
        }; return pixels
    }
    /// One source-associated reference map, strict number tokens and RAW encoded streams.
    private final class Graph {
        let old: T035PDFSyntax, new: T035PDFSyntax
        var forward: [T035PDFReference: T035PDFReference] = [:], reverse: [T035PDFReference: T035PDFReference] = [:], seen = Set<T035PDFReference>()
        init(_ a: Data, _ b: Data) throws { old = try T035PDFSyntax(a); new = try T035PDFSyntax(b) }
        func compare(stage: Int, tag: String) throws {
            let a = try old.pageReferences(), b = try new.pageReferences(); try require(a.count == 3 && b.count == 3)
            for i in 0..<3 { try bind(a[i], b[i]) }
            try fields(old.trailer, new.trailer, except: ["Size", "Root"])
            try require(old.trailer[d("Info")] == nil && old.trailer[d("ID")] == nil && new.trailer[d("Info")] == nil && new.trailer[d("ID")] == nil)
            let ac = try old.dictionary(old.root), bc = try new.dictionary(new.root)
            try fields(ac, bc, except: ["Pages"])
            let at = try old.dictionary(XCTUnwrap(ac[d("Pages")])), bt = try new.dictionary(XCTUnwrap(bc[d("Pages")]))
            try fields(at, bt, except: ["Kids"])
            for i in 0..<3 {
                let ap = try old.dictionary(.reference(a[i])), bp = try new.dictionary(.reference(b[i]))
                try fields(ap, bp, except: ["Parent", "Contents", "Resources"])
                if i != 0 || stage == 0 {
                    try equal(XCTUnwrap(ap[d("Resources")]), XCTUnwrap(bp[d("Resources")]))
                    try equal(XCTUnwrap(ap[d("Contents")]), XCTUnwrap(bp[d("Contents")]))
                } else {
                    let ar = try old.dictionary(XCTUnwrap(ap[d("Resources")])), br = try new.dictionary(XCTUnwrap(bp[d("Resources")]))
                    try require(ar.isEmpty && Set(br.keys).isSubset(of: Set([d("Properties"), d("ExtGState")])))
                    let properties = try br[d("Properties")].map { try new.dictionary($0) } ?? [:]
                    try require(properties.count <= (stage == 1 ? 1 : 0)) // Inline BDC dictionaries and named Properties are both ordinary PDF shapes.
                    for value in properties.values { try require(new.dictionary(value) == [d("Tag"): .string(d(tag))]) }
                    let states = try br[d("ExtGState")].map { try new.dictionary($0) } ?? [:]
                    for value in states.values {
                        let gs = try new.dictionary(value)
                        try require(Set(gs.keys).isSubset(of: Set(["Type","CA","ca","BM","SMask"].map(d))))
                        for key in ["CA","ca"] { if let v = gs[d(key)] { guard case .number(let n) = try new.resolve(v) else { throw OperationError(code: .verificationFailed) }; try require(T035PDFSyntax.sameNumber(n,"1")) } }
                        if let v = gs[d("Type")] { try require(v == .name(d("ExtGState"))) }
                        if let v = gs[d("BM")] { try require(v == .name(d("Normal"))) }
                        if let v = gs[d("SMask")] { try require(v == .name(d("None"))) }
                    }
                    func selectedStreams(_ v: T035PDFValue) throws {
                        switch try new.resolve(v) {
                        case .array(let values): for value in values { try selectedStreams(value) }
                        case .stream(let fields, _): try require(Set(fields.keys).isSubset(of: Set(["Length","Filter","DecodeParms"].map(d))))
                        default: throw OperationError(code: .verificationFailed)
                        }
                    }
                    try selectedStreams(XCTUnwrap(bp[d("Contents")])) // Accounted by exact independent paint AND every pixel.
                }
            }
        }
        func bind(_ a: T035PDFReference, _ b: T035PDFReference) throws {
            try require(forward[a] == nil || forward[a] == b); try require(reverse[b] == nil || reverse[b] == a)
            forward[a] = b; reverse[b] = a
        }
        func fields(_ a: [Data: T035PDFValue], _ b: [Data: T035PDFValue], except: Set<String>) throws {
            let x = a.filter { !except.contains(String(decoding: $0.key, as: UTF8.self)) }, y = b.filter { !except.contains(String(decoding: $0.key, as: UTF8.self)) }
            try require(Set(x.keys) == Set(y.keys)); for (key, value) in x { try equal(value, XCTUnwrap(y[key])) }
        }
        func equal(_ a: T035PDFValue, _ b: T035PDFValue, depth: Int = 0) throws {
            try require(depth < 32)
            if case .reference(let x) = a { guard case .reference(let y) = b else { throw OperationError(code: .verificationFailed) }; try bind(x,y); if !seen.insert(x).inserted { return } }
            else if case .reference = b { throw OperationError(code: .verificationFailed) }
            switch (try old.resolve(a), try new.resolve(b)) {
            case (.dictionary(let x), .dictionary(let y)): try require(Set(x.keys) == Set(y.keys)); for (k,v) in x { try equal(v, XCTUnwrap(y[k]), depth: depth+1) }
            case (.array(let x), .array(let y)): try require(x.count == y.count); for i in x.indices { try equal(x[i],y[i],depth: depth+1) }
            case (.stream(let x, let rawX), .stream(let y, let rawY)): try require(rawX == rawY); try equal(.dictionary(x),.dictionary(y),depth: depth+1)
            case (let x, let y): try require(x == y)
            }
        }
    }
}

/// Independent finite path-only CG observer; no native presentation inventory.
private nonisolated final class T038ImportedPaint {
    typealias F = T038ImportedPresentationRoundTripFixture
    struct Draw: Codable, Equatable { let tag: String?; let rectangle: [Double]; let rgb: [Double]; let alpha: Double }
    struct State { var matrix = CGAffineTransform.identity, rgb = [0.0,0.0,0.0], alpha = 1.0 }
    var state = State(), stack: [State] = [], points: [CGPoint] = [], tags: [String] = [], occurrences: [String] = [], draws: [Draw] = [], failed = false
    static func read(_ page: CGPDFPage) throws -> T038ImportedPaint {
        let o = T038ImportedPaint(), table = try XCTUnwrap(CGPDFOperatorTableCreate()); defer { CGPDFOperatorTableRelease(table) }
        CGPDFOperatorTableSetCallback(table,"q") { s,p in T038ImportedPaint.invoke(s,p,"q") }; CGPDFOperatorTableSetCallback(table,"Q") { s,p in T038ImportedPaint.invoke(s,p,"Q") }
        CGPDFOperatorTableSetCallback(table,"cm") { s,p in T038ImportedPaint.invoke(s,p,"cm") }; CGPDFOperatorTableSetCallback(table,"rg") { s,p in T038ImportedPaint.invoke(s,p,"rg") }
        CGPDFOperatorTableSetCallback(table,"g") { s,p in T038ImportedPaint.invoke(s,p,"g") }; CGPDFOperatorTableSetCallback(table,"gs") { s,p in T038ImportedPaint.invoke(s,p,"gs") }
        CGPDFOperatorTableSetCallback(table,"re") { s,p in T038ImportedPaint.invoke(s,p,"re") }; CGPDFOperatorTableSetCallback(table,"m") { s,p in T038ImportedPaint.invoke(s,p,"m") }
        CGPDFOperatorTableSetCallback(table,"l") { s,p in T038ImportedPaint.invoke(s,p,"l") }; CGPDFOperatorTableSetCallback(table,"h") { s,p in T038ImportedPaint.invoke(s,p,"h") }
        CGPDFOperatorTableSetCallback(table,"f") { s,p in T038ImportedPaint.invoke(s,p,"f") }; CGPDFOperatorTableSetCallback(table,"f*") { s,p in T038ImportedPaint.invoke(s,p,"f") }
        CGPDFOperatorTableSetCallback(table,"F") { s,p in T038ImportedPaint.invoke(s,p,"f") }; CGPDFOperatorTableSetCallback(table,"BDC") { s,p in T038ImportedPaint.invoke(s,p,"BDC") }
        CGPDFOperatorTableSetCallback(table,"EMC") { s,p in T038ImportedPaint.invoke(s,p,"EMC") }
        for op in ["BT","ET","Do","W","W*","n","S","s","B","B*","b","b*","sh","BI","ID","EI","BMC","MP","DP","k","K","cs","CS","sc","SC","scn","SCN","c","v","y","Tc","Tw","Tz","TL","Tf","Tr","Ts","Td","TD","Tm","T*","Tj","TJ","'","\""] {
            CGPDFOperatorTableSetCallback(table,op) { s,p in T038ImportedPaint.invoke(s,p,"REFUSE") }
        }
        let stream = CGPDFContentStreamCreateWithPage(page); defer { CGPDFContentStreamRelease(stream) }
        let scanner = CGPDFScannerCreate(stream,table,Unmanaged.passUnretained(o).toOpaque()); defer { CGPDFScannerRelease(scanner) }
        try F.require(CGPDFScannerScan(scanner) && !o.failed && o.stack.isEmpty && o.tags.isEmpty && o.points.isEmpty); return o
    }
    static func invoke(_ s: CGPDFScannerRef, _ p: UnsafeMutableRawPointer?, _ op: String) {
        guard let p else { CGPDFScannerStop(s); return }; let o = Unmanaged<T038ImportedPaint>.fromOpaque(p).takeUnretainedValue()
        do { try o.apply(s,op) } catch { o.failed = true; CGPDFScannerStop(s) }
    }
    func numbers(_ s: CGPDFScannerRef, _ count: Int) throws -> [Double] {
        var n: [Double] = []; for _ in 0..<count { var x: CGPDFReal = 0; try F.require(CGPDFScannerPopNumber(s,&x) && x.isFinite); n.insert(Double(x),at:0) }; return n
    }
    func name(_ s: CGPDFScannerRef) throws -> String { var p: UnsafePointer<CChar>?; try F.require(CGPDFScannerPopName(s,&p)); return String(cString: try XCTUnwrap(p)) }
    func resource(_ s: CGPDFScannerRef, _ category: String, _ key: String) throws -> CGPDFDictionaryRef {
        let o = try XCTUnwrap(CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(s),category,key)); var d: CGPDFDictionaryRef?
        try F.require(CGPDFObjectGetValue(o,.dictionary,&d)); return try XCTUnwrap(d)
    }
    func apply(_ s: CGPDFScannerRef, _ op: String) throws {
        switch op {
        case "q": stack.append(state)
        case "Q": state = try XCTUnwrap(stack.popLast())
        case "cm": let n = try numbers(s,6); state.matrix = CGAffineTransform(a:n[0],b:n[1],c:n[2],d:n[3],tx:n[4],ty:n[5]).concatenating(state.matrix)
        case "rg": state.rgb = try numbers(s,3)
        case "g": state.rgb = Array(repeating: try numbers(s,1)[0],count:3)
        case "gs": let d = try resource(s,"ExtGState",name(s)); var alpha: CGPDFReal = 1; if CGPDFDictionaryGetNumber(d,"ca",&alpha) { state.alpha = Double(alpha) }; try F.require(state.alpha == 1)
        case "re": let n = try numbers(s,4); try F.require(points.isEmpty); points = [.init(x:n[0],y:n[1]),.init(x:n[0]+n[2],y:n[1]),.init(x:n[0]+n[2],y:n[1]+n[3]),.init(x:n[0],y:n[1]+n[3])]
        case "m": let n = try numbers(s,2); try F.require(points.isEmpty); points = [.init(x:n[0],y:n[1])]
        case "l": let n = try numbers(s,2); points.append(.init(x:n[0],y:n[1]))
        case "h": break
        case "f":
            if points.count == 5 && points.first == points.last { points.removeLast() }; try F.require(points.count == 4)
            let p = points.map { $0.applying(state.matrix) }; try F.require(p[0].y == p[1].y && p[1].x == p[2].x && p[2].y == p[3].y && p[3].x == p[0].x)
            draws.append(.init(tag:tags.last,rectangle:[Double(p[0].x),Double(p[0].y),Double(p[1].x-p[0].x),Double(p[3].y-p[0].y)],rgb:state.rgb,alpha:state.alpha)); points = []
        case "BDC":
            var object: CGPDFObjectRef?, dictionary: CGPDFDictionaryRef?; try F.require(CGPDFScannerPopObject(s,&object)); let o = try XCTUnwrap(object)
            try F.require(try name(s) == "LDUPdfPresentation" && tags.isEmpty)
            if CGPDFObjectGetType(o) == .dictionary { try F.require(CGPDFObjectGetValue(o,.dictionary,&dictionary)) }
            else { var key: UnsafePointer<CChar>?; try F.require(CGPDFObjectGetValue(o,.name,&key)); dictionary = try resource(s,"Properties",String(cString:XCTUnwrap(key))) }
            var tag: CGPDFStringRef?; try F.require(CGPDFDictionaryGetString(try XCTUnwrap(dictionary),"Tag",&tag))
            let text = try XCTUnwrap(CGPDFStringCopyTextString(try XCTUnwrap(tag))) as String; tags.append(text); occurrences.append(text)
        case "EMC": try F.require(tags.count == 1); tags.removeLast()
        default: throw OperationError(code:.verificationFailed)
        }
        try F.require(stack.count <= 32 && points.count <= 5 && draws.count <= 8 && occurrences.count <= 8)
    }
}
