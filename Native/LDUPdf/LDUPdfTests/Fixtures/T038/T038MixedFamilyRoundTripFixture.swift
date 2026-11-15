import CoreGraphics
import CoreText
import CryptoKit
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// SOURCE ONLY successor profile. Synchronous detached observations return values, never
/// native objects. No producer, repair, registration or alternate edit route.
nonisolated enum T038MixedFamilyRoundTripFixture {
    static let stages = ["T038-MIXED-TEXTMETA-R1-TEXT-ADD",
        "T038-MIXED-TEXTMETA-R2-METADATA-TITLE", "T038-MIXED-TEXTMETA-R3-TEXT-FORMAT"]
    static let bases = ["Q2-TXT-ADD", "Q2-META-TITLE", "Q2-TXT-FORMAT"]
    static let common = ["Q2-UNDO", "Q2-REDO", "Q2-STALE", "Q2-SAVEAS", "Q2-SOURCE"]
    static let logical = "MIXED ASCII"
    static let fontURL = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Andale Mono.ttf")
    static let frame = PDFRect(x: 72, y: 590, width: 440, height: 100)
    static let sourceSHA256 = "7a94c0a38f8d142614443210411f415a1f8473594ce969810a08a04af5ec6725"
    static func style(_ stage: Int) -> TextStyleValue {
        .init(fontName: "AndaleMono", fontSize: stage == 3 ? 18 : 14,
            color: .init(red: stage == 3 ? 0 : 1, green: 0, blue: stage == 3 ? 1 : 0, alpha: 1), alignment: .left)
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func require(_ condition: Bool, file: StaticString = #filePath, line: UInt = #line) throws {
        guard condition else { XCTFail("Mixed-family literal assertion failed", file: file, line: line); throw OperationError(code: .verificationFailed) }
    }
    static func intent(_ stage: Int) -> [String: Any] {
        ["stage": stage, "stageID": stage == 0 ? "R0" : stages[stage - 1],
         "existingBaseID": stage == 0 ? "SOURCE" : bases[stage - 1], "commonIDs": common,
         "originalImagePage1": [100,100,50,50],
         "originalImagePage2": [100,100,50,50], "imageRGB": [255,0,0], "imageEncodedPayloadLength": 7,
         "logicalText": stage < 1 ? "ABSENT" : logical, "baseline": [72,650], "frame": [72,590,440,100],
         "font": "AndaleMono", "fontByteCount": 109700, "fontSize": stage == 3 ? 18 : 14,
         "textRGB": stage == 3 ? [0,0,1] : [1,0,0],
         "Title": stage < 2 ? "T033 metadata canary" : "MIXED title", "otherEditableFields": "ABSENT",
         "imageServiceInspectionOrMutation": "OUTSIDE_THIS_PROFILE; original image conservation is mandatory",
         "retained": ["OLD_T033@72,700", "KEEP_T033@72,740", "PAGE2_T033", "FORM_T033", "ANNOT_T033", "F1", "Unused"],
         "sourceRisk": "T033 display source with Widget/AP and shared image, no replacement source on refusal",
         "nativeOutcome": "NOT_INFERRED", "allQ2Accepted": false]
    }
    struct Files: Sendable {
        let root: URL, source: Data, owner: FileHandle
        var sourceURL: URL { root.appendingPathComponent("original.pdf") }
        var collision: URL { root.appendingPathComponent("existing.pdf") }
        var alias: URL { root.appendingPathComponent("source-alias.pdf") }
        var traversal: URL { URL(fileURLWithPath: root.path + "/walk/../original.pdf") }
        func finish() throws { try owner.close(); try FileManager.default.removeItem(at: root) }
    }
    static func make() throws -> Files {
        let bytes = Data((literalSource + "\n").utf8)
        try require(bytes.count == 2299 && hash(bytes) == sourceSHA256)
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T038-MIXED-TEXTMETA-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let input = root.appendingPathComponent("original.pdf")
        try bytes.write(to: input, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: input.path)
        let fd = Darwin.open(input.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw OperationError(code: .accessRevoked) }
        let files = Files(root: root, source: bytes, owner: FileHandle(fileDescriptor: fd, closeOnDealloc: false))
        try Data("owned collision canary\n".utf8).write(to: files.collision, options: .withoutOverwriting)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("walk"), withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(at: files.alias, withDestinationURL: input)
        try require(mode(input) == 0o400 && mode(root) == 0o700)
        return files
    }
    static func read(_ url: URL) throws -> Data { try T038MetadataGeometryRoundTripFixture.read(url) }
    static func inventory(_ root: URL) throws -> [String: String] { try T038MetadataGeometryRoundTripFixture.inventory(root) }
    static func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }
    struct DiskFact: Codable, Sendable, Equatable {
        let device: Int64, inode: UInt64, bytes: Int64, mode: UInt32, flags: UInt32
        let uid: UInt32, gid: UInt32, modifiedSeconds: Int64, modifiedNanos: Int64, changedSeconds: Int64, changedNanos: Int64
    }
    static func diskFact(_ url: URL) throws -> DiskFact {
        var s = stat()
        try require(Darwin.lstat(url.path,&s) == 0 && s.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG))
        return DiskFact(device:Int64(s.st_dev),inode:UInt64(s.st_ino),bytes:Int64(s.st_size),mode:UInt32(s.st_mode),flags:s.st_flags,
            uid:s.st_uid,gid:s.st_gid,modifiedSeconds:Int64(s.st_mtimespec.tv_sec),modifiedNanos:Int64(s.st_mtimespec.tv_nsec),
            changedSeconds:Int64(s.st_ctimespec.tv_sec),changedNanos:Int64(s.st_ctimespec.tv_nsec))
    }
    static func sourceDescriptorReadOnly(_ files: Files) throws -> Bool {
        let flags = Darwin.fcntl(files.owner.fileDescriptor,F_GETFL)
        try require(flags >= 0 && flags & O_ACCMODE == O_RDONLY && mode(files.sourceURL) == 0o400 && mode(files.root) == 0o700)
        return true
    }
    static func checkTransition(_ previous: Data, _ current: Data, stage: Int) throws {
        try Graph(previous,current,stage:stage,transition:true).compare()
    }
    struct Observation: Codable, Sendable {
        let stage: Int, sha256: String, byteCount: Int
        let pageText: [String], info: T038MetadataGeometryRoundTripFixture.Info
        let imageMatrices: [[Double]], imageEncodedSHA256: String, pageRasterSHA256: [String]
        let originalGraphAndGlobalAliasesExact: Bool, fontSFNTAndGlyphMetricsChecked: Bool
        let limits: String
    }
    static func check(_ bytes: Data, source: Data, font: Data?, stage: Int) throws -> Observation {
        try autoreleasepool {
            try require((0...3).contains(stage) && source.count == 2299 && hash(source) == sourceSHA256)

            let graph = try Graph(source, bytes, stage: stage); try graph.compare()

            let pdf = try XCTUnwrap(CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) })
            let old = try XCTUnwrap(CGDataProvider(data: source as CFData).flatMap { CGPDFDocument($0) })
            let kit = try XCTUnwrap(PDFDocument(data: bytes))
            try require(pdf.numberOfPages == 2 && kit.pageCount == 2)
            var pageText: [String] = [], matrices: [[Double]] = [], rasterHashes: [String] = []
            var shared: CGPDFStreamRef?
            for ordinal in 1...2 {

                let page = try XCTUnwrap(pdf.page(at: ordinal)), original = try XCTUnwrap(old.page(at: ordinal))
                try require(page.getBoxRect(.mediaBox) == CGRect(x:0,y:0,width:612,height:792)
                    && page.getBoxRect(.cropBox) == original.getBoxRect(.cropBox) && page.rotationAngle == 0)
                let observed = try T033ContentObserver.observe(page, safePoint: {}, allowImageIdentityGraphics: true)
                let before = try T033ContentObserver.observe(original, safePoint: {})
                let images = observed.paint.filter { $0.kind == "Do" }
                try require(images.count == 1)
                let expected: [Double] = [50,0,0,50,100,100]
                try require(images[0].values == expected); matrices.append(images[0].values)
                let resources = try dictionary(XCTUnwrap(page.dictionary), "Resources")
                let image = try streamRef(dictionary(resources, "XObject"), images[0].resource)
                let originalIm1 = try streamRef(dictionary(resources, "XObject"), "Im1")
                try require(image == originalIm1)
                if let shared { try require(shared == originalIm1) } else { shared = originalIm1 }
                try require(try decoded(image) == Data([255,0,0]))
                let texts = try XCTUnwrap(kit.page(at: ordinal - 1)?.string); pageText.append(texts)
                if ordinal == 2 {
                    try require(observed == before && T033ContentObserver.content(page) == T033ContentObserver.content(original))
                    try require(texts.contains("PAGE2_T033") && !texts.contains(logical))
                } else {
                    try require(observed.text.count == (stage >= 1 ? 3 : 2))
                    try require(Array(observed.text.prefix(2)) == before.text)
                    try require(observed.paint.filter { $0.kind != "Do" } == before.paint.filter { $0.kind != "Do" })
                    try require(texts.contains("OLD_T033") && texts.contains("KEEP_T033") && texts.contains(logical) == (stage >= 1))
                    // All original paint, including Im1 and its order, survives.
                    try require(observed.paint == before.paint && Array(observed.order.prefix(before.order.count)) == before.order)
                    if stage >= 1 { try checkFont(page, show: XCTUnwrap(observed.text.last), font: XCTUnwrap(font), stage: stage) }
                }
                for scale in [1,2] {

                    let actual = try T038ImageRoundTripFixture.raster(bytes, page: ordinal, scale: scale)
                    let baseline = try T038ImageRoundTripFixture.raster(source, page: ordinal, scale: scale)
                    rasterHashes.append(hash(actual.rgba))
                    if ordinal == 2 { try require(actual == baseline) }
                    else {
                        // Exact full-page source pixels outside only the new-text
                        // frame, including the complete original image rectangle.
                        for y in 0..<792*scale {
                            for x in 0..<612*scale {
                                let px = x / scale, py = y / scale
                                let textFrame = stage >= 1 && px >= 72 && px < 512 && py >= 590 && py < 690
                                if !textFrame {
                                    try require(T038ImageRoundTripFixture.pixel(actual,x:x,y:y) == T038ImageRoundTripFixture.pixel(baseline,x:x,y:y))
                                }
                            }
                        }
                        if stage >= 1 {
                            var ink = 0
                            for y in 640*scale..<675*scale { for x in 72*scale..<200*scale {
                                let p = T038ImageRoundTripFixture.pixel(actual,x:x,y:y)
                                if p[stage == 3 ? 0 : 2] < 220 { ink += 1 }
                            } }
                            try require(ink > 0)
                        }
                    }
                }
            }

            let info = try mixedInfo(bytes, document: pdf)
            try require(info.known == ["Title": stage < 2 ? "T033 metadata canary" : "MIXED title"])
            return Observation(stage: stage, sha256: hash(bytes), byteCount: bytes.count, pageText: pageText, info: info,
                imageMatrices: matrices, imageEncodedSHA256: hash(Data("FF0000>".utf8)), pageRasterSHA256: rasterHashes,
                originalGraphAndGlobalAliasesExact: true, fontSFNTAndGlyphMetricsChecked: stage >= 1,
                limits: "Native CG/PDFKit/CT observations; classic raw graph/encoded streams through existing bounded read parser. External consumers UNRUN. ASCII/axis-aligned only; no all-pairs or universal-PDF claim.")
        }
    }
    private static func mixedInfo(_ bytes: Data, document: CGPDFDocument) throws -> T038MetadataGeometryRoundTripFixture.Info {
        // The metadata-family fixture's reader deliberately supports only
        // raw/Flate streams. This unchanged source also contains ASCIIHex Im1;
        // use the already-bounded mixed observer, never rewrite that source.
        let syntax = try T038MixedRawSyntax(bytes)
        let value = try XCTUnwrap(syntax.trailer[d("Info")])
        let fields = try syntax.dictionary(value)
        try require(Set(fields.keys) == [d("Title")])
        guard case .string(let raw) = try syntax.resolve(XCTUnwrap(fields[d("Title")])) else {
            throw OperationError(code: .verificationFailed)
        }
        var actual: CGPDFStringRef?
        try require(CGPDFDictionaryGetString(XCTUnwrap(document.info), "Title", &actual))
        let title = try XCTUnwrap(CGPDFStringCopyTextString(XCTUnwrap(actual))) as String
        return .init(present: true, known: ["Title":title],
                     completeRawObjectRoles: ["Title":"string:" + raw.map { String(format:"%02x",$0) }.joined()])
    }
    private static func dictionary(_ parent: CGPDFDictionaryRef, _ key: String) throws -> CGPDFDictionaryRef {
        var v: CGPDFDictionaryRef?; guard CGPDFDictionaryGetDictionary(parent,key,&v), let v else { throw OperationError(code:.verificationFailed) }; return v
    }
    private static func streamRef(_ parent: CGPDFDictionaryRef, _ key: String) throws -> CGPDFStreamRef {
        var v: CGPDFStreamRef?; guard CGPDFDictionaryGetStream(parent,key,&v), let v else { throw OperationError(code:.verificationFailed) }; return v
    }
    private static func decoded(_ stream: CGPDFStreamRef) throws -> Data {
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream,&format), format == .raw else { throw OperationError(code:.verificationFailed) }; return data as Data
    }

    /// One global bijection across all original roots, including Widget.P and
    /// F1 aliases in page2/AcroForm.DR/Widget.AP. Container splitting is permitted
    /// only for selected page Resources/Font; original entries remain mapped.
    private final class Graph {
        let before: T038MixedRawSyntax, after: T038MixedRawSyntax, stage: Int, transition: Bool
        var forward: [T035PDFReference:T035PDFReference] = [:], reverse: [T035PDFReference:T035PDFReference] = [:]
        var visited = Set<T035PDFReference>()
        init(_ source: Data, _ bytes: Data, stage: Int, transition: Bool = false) throws {
            before = try T038MixedRawSyntax(source); after = try T038MixedRawSyntax(bytes); self.stage = stage; self.transition = transition
        }
        func bind(_ a: T035PDFReference, _ b: T035PDFReference) throws {
            if let v = forward[a] { try require(v == b) }; if let v = reverse[b] { try require(v == a) }
            forward[a] = b; reverse[b] = a
        }
        func bindValue(_ a: T035PDFValue, _ b: T035PDFValue) throws {
            guard case .reference(let x) = a, case .reference(let y) = b else { throw OperationError(code:.verificationFailed) }; try bind(x,y)
        }
        func compare() throws {
            let bp = try before.pageReferences(), ap = try after.pageReferences()
            try require(bp.count == 2 && ap.count == 2)
            for i in 0..<2 { try bind(bp[i],ap[i]); visited.insert(bp[i]) }
            try bindValue(before.root,after.root)
            if case .reference(let r) = before.root { visited.insert(r) }
            let bc = try before.dictionary(before.root), ac = try after.dictionary(after.root)
            let bt = try XCTUnwrap(bc[d("Pages")]), at = try XCTUnwrap(ac[d("Pages")])
            try bindValue(bt,at); if case .reference(let r) = bt { visited.insert(r) }
            try fields(before.trailer,after.trailer,excluding:["Size","Root","Info"])
            try require(before.trailer[d("ID")] == nil && after.trailer[d("ID")] == nil)
            try fields(bc,ac,excluding:["Pages"])
            try fields(before.dictionary(bt),after.dictionary(at),excluding:["Kids"])
            let bi = try XCTUnwrap(before.trailer[d("Info")]), ai = try XCTUnwrap(after.trailer[d("Info")])
            try bindValue(bi,ai)
            try fields(before.dictionary(bi),after.dictionary(ai),excluding:(stage >= 2 && (!transition || stage == 2)) ? ["Title"] : [])
            try require(Set(try after.dictionary(ai).keys) == Set([d("Title")]))
            for i in 0..<2 {
                let b = try before.dictionary(.reference(bp[i])), a = try after.dictionary(.reference(ap[i]))
                let changesText = stage >= 1 && (!transition || stage != 2)
                try fields(b,a,excluding:i == 0 && changesText ? ["Contents","Resources"] : [])
                if i == 0 && changesText {
                    let br = try before.dictionary(XCTUnwrap(b[d("Resources")])), ar = try after.dictionary(XCTUnwrap(a[d("Resources")]))
                    // XObject stays in the exact global graph comparison: full
                    // key/reference/encoded-stream equality, no added aliases.
                    try fields(br,ar,excluding:["Font","ExtGState"])
                    let bg = try br[d("ExtGState")].map { try before.dictionary($0) } ?? [:]
                    let ag = try ar[d("ExtGState")].map { try after.dictionary($0) } ?? [:]
                    try require(Set(bg.keys).isSubset(of:Set(ag.keys)))
                    for (key,value) in bg { try equal(value,XCTUnwrap(ag[key])) }
                    for key in Set(ag.keys).subtracting(bg.keys) {
                        let state = try after.dictionary(XCTUnwrap(ag[key]))
                        try require(Set(state.keys).isSubset(of:Set(["Type","ca","CA","BM"].map(d))))
                        try require(state[d("Type")] == nil || state[d("Type")] == .name(d("ExtGState")))
                        try require(state[d("BM")] == nil || state[d("BM")] == .name(d("Normal")))
                        for name in ["ca","CA"] { if let value = state[d(name)] {
                            guard case .number(let n) = value, Double(n) == 1 else { throw OperationError(code:.verificationFailed) }
                        } }
                    }
                    let bf = try before.dictionary(XCTUnwrap(br[d("Font")])), af = try after.dictionary(XCTUnwrap(ar[d("Font")]))
                    try require(Set(bf.keys).isSubset(of:Set(af.keys)) && af.count >= bf.count
                        && (stage != 1 || af.count > bf.count)
                        && af.count <= bf.count + (transition || stage < 3 ? 1 : 2))
                    for (key,value) in bf { try equal(value,XCTUnwrap(af[key])) }
                }
            }
            // The encoded retained image is located by ORIGINAL resource role,
            // not substring membership. Equal recursively checks raw stream bytes.
            let b0 = try before.dictionary(.reference(bp[0])), a0 = try after.dictionary(.reference(ap[0]))
            let bx = try before.dictionary(XCTUnwrap(before.dictionary(XCTUnwrap(b0[d("Resources")]))[d("XObject")]))
            let ax = try after.dictionary(XCTUnwrap(after.dictionary(XCTUnwrap(a0[d("Resources")]))[d("XObject")]))
            let image = try before.resolve(XCTUnwrap(bx[d("Im1")]))
            guard case .stream(let fields,let encoded) = image else { throw OperationError(code:.verificationFailed) }
            try require(encoded == d("FF0000>") && fields[d("Length")] == .number("7") && fields[d("Filter")] == .name(d("ASCIIHexDecode")))
            try equal(XCTUnwrap(bx[d("Im1")]),XCTUnwrap(ax[d("Im1")]))
        }
        func fields(_ a:[Data:T035PDFValue],_ b:[Data:T035PDFValue],excluding:Set<String>) throws {
            let x = a.filter { !excluding.contains(String(decoding:$0.key,as:UTF8.self)) }, y = b.filter { !excluding.contains(String(decoding:$0.key,as:UTF8.self)) }
            try require(Set(x.keys) == Set(y.keys)); for (k,v) in x { try equal(v,XCTUnwrap(y[k])) }
        }
        func equal(_ a:T035PDFValue,_ b:T035PDFValue,depth:Int = 0) throws {
            try require(depth < 32)
            if case .reference(let x) = a {
                guard case .reference(let y) = b else { throw OperationError(code:.verificationFailed) }
                try bind(x,y); if !visited.insert(x).inserted { return }
            } else if case .reference = b { throw OperationError(code:.verificationFailed) }
            switch (try before.resolve(a),try after.resolve(b)) {
            case (.dictionary(let x),.dictionary(let y)):
                try require(Set(x.keys) == Set(y.keys)); for (k,v) in x { try equal(v,XCTUnwrap(y[k]),depth:depth+1) }
            case (.array(let x),.array(let y)):
                try require(x.count == y.count); for i in x.indices { try equal(x[i],y[i],depth:depth+1) }
            case (.stream(let x,let rawX),.stream(let y,let rawY)):
                try require(rawX == rawY); try equal(.dictionary(x),.dictionary(y),depth:depth+1)
            case (let x,let y): try require(x == y)
            }
        }
    }
    private static func d(_ text:String) -> Data { Data(text.utf8) }
    private static func checkFont(_ page: CGPDFPage, show: T033ContentObserver.TextShow, font: Data, stage: Int) throws {
        let expected = (fontSize: stage == 3 ? 18.0 : 14.0, fontName: "AndaleMono", newText: logical, origin: [72.0,650.0], color: stage == 3 ? [0.0,0,1] : [1.0,0,0])
        XCTAssertEqual(font.count, 109700); XCTAssertTrue(font.starts(with: [0, 1, 0, 0]))
        let provider = try XCTUnwrap(CGDataProvider(data: font as CFData)), graphics = try XCTUnwrap(CGFont(provider))
        let ctFont = CTFontCreateWithGraphicsFont(graphics, expected.fontSize, nil, nil)
        XCTAssertEqual(CTFontCopyPostScriptName(ctFont) as String, expected.fontName)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: expected.newText, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont, NSAttributedString.Key(kCTKernAttributeName as String): 0]))
        let offset = CTLineGetPenOffsetForFlush(line, 0, 440)
        XCTAssertEqual(show.matrix.count, 6)
        XCTAssertEqual(Array(show.matrix.prefix(4)), [1, 0, 0, 1])
        XCTAssertEqual(show.matrix[4], 72 + offset, accuracy: 0.001)
        XCTAssertEqual(show.matrix[5], expected.origin[1]); XCTAssertEqual(show.size, expected.fontSize)
        XCTAssertEqual(show.color, expected.color); XCTAssertNil(show.actualText)
        var glyphs: [CGGlyph] = [], points: [CGPoint] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var ids = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, .init(location: 0, length: count), &ids); CTRunGetPositions(run, .init(location: 0, length: count), &positions)
            glyphs += ids; points += positions
        }
        XCTAssertEqual(glyphs.count, expected.newText.utf16.count)
        func dictionary(_ parent: CGPDFDictionaryRef, _ name: String) throws -> CGPDFDictionaryRef {
            var value: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(parent, name, &value), let value else { throw OperationError(code: .verificationFailed) }
            return value
        }
        func stream(_ parent: CGPDFDictionaryRef, _ name: String) throws -> Data {
            var value: CGPDFStreamRef?, format = CGPDFDataFormat.raw
            guard CGPDFDictionaryGetStream(parent, name, &value), let value,
                  let data = CGPDFStreamCopyData(value, &format), format == .raw else { throw OperationError(code: .verificationFailed) }
            return data as Data
        }
        let resources = try dictionary(XCTUnwrap(page.dictionary), "Resources"), fonts = try dictionary(resources, "Font")
        let type0 = try dictionary(fonts, show.font)
        var descendants: CGPDFArrayRef?, cidFont: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetArray(type0, "DescendantFonts", &descendants), let descendants,
              CGPDFArrayGetCount(descendants) == 1, CGPDFArrayGetDictionary(descendants, 0, &cidFont), let cidFont else {
            throw OperationError(code: .verificationFailed)
        }
        XCTAssertEqual(try stream(dictionary(cidFont, "FontDescriptor"), "FontFile2"), font)
        let map = try stream(cidFont, "CIDToGIDMap"), unicode = String(decoding: try stream(type0, "ToUnicode"), as: UTF8.self)
        func u16(_ at: Int) throws -> Int {
            guard at >= 0, at + 2 <= font.count else { throw OperationError(code: .verificationFailed) }
            return Int(font[at]) * 256 + Int(font[at + 1])
        }
        func u32(_ at: Int) throws -> Int { try u16(at) * 65536 + u16(at + 2) }
        var tables: [String: (Int, Int)] = [:]
        let count = try u16(4)
        guard count > 0, count <= 128 else { throw OperationError(code: .verificationFailed) }
        for i in 0..<count {
            let at = 12 + i * 16, start = try u32(at + 8), length = try u32(at + 12)
            guard at + 16 <= font.count, start <= font.count, length <= font.count - start else { throw OperationError(code: .verificationFailed) }
            tables[String(decoding: font[at..<at + 4], as: UTF8.self)] = (start, length)
        }
        let head = try XCTUnwrap(tables["head"]), hhea = try XCTUnwrap(tables["hhea"]), hmtx = try XCTUnwrap(tables["hmtx"])
        let maxp = try XCTUnwrap(tables["maxp"]), units = try u16(head.0 + 18), metrics = try u16(hhea.0 + 34), totalGlyphs = try u16(maxp.0 + 4)
        guard units > 0, metrics > 0, metrics <= totalGlyphs, metrics * 4 <= hmtx.1 else { throw OperationError(code: .verificationFailed) }
        var widths: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(cidFont, "W", &widths), let widths else { throw OperationError(code: .verificationFailed) }
        var declared: [Int: Double] = [:], i = 0
        while i < CGPDFArrayGetCount(widths) {
            var first = CGPDFInteger(0), last = CGPDFInteger(0), list: CGPDFArrayRef?, value = CGPDFReal(0)
            guard CGPDFArrayGetInteger(widths, i, &first), first >= 0, first <= 4096 else { throw OperationError(code: .verificationFailed) }; i += 1
            if CGPDFArrayGetArray(widths, i, &list), let list {
                guard CGPDFArrayGetCount(list) <= 4096 else { throw OperationError(code: .verificationFailed) }
                for j in 0..<CGPDFArrayGetCount(list) {
                    guard CGPDFArrayGetNumber(list, j, &value) else { throw OperationError(code: .verificationFailed) }; declared[first + j] = Double(value)
                }; i += 1
            } else {
                guard CGPDFArrayGetInteger(widths, i, &last), last >= first, last <= 4096,
                      CGPDFArrayGetNumber(widths, i + 1, &value) else { throw OperationError(code: .verificationFailed) }
                for cid in first...last { declared[cid] = Double(value) }; i += 2
            }
        }
        var actualGlyphs: [CGGlyph] = [], actualPositions: [Double] = [], cursor = 0.0
        let characters = Array(expected.newText.utf16)
        for token in show.payload {
            switch token {
            case .number(let adjust): cursor -= adjust * expected.fontSize / 1000
            case .bytes(let bytes):
                guard bytes.count % 2 == 0 else { throw OperationError(code: .verificationFailed) }
                for j in stride(from: 0, to: bytes.count, by: 2) {
                    let cid = Int(bytes[j]) * 256 + Int(bytes[j + 1])
                    guard cid > 0, cid * 2 + 1 < map.count else { throw OperationError(code: .verificationFailed) }
                    let gid = Int(map[cid * 2]) * 256 + Int(map[cid * 2 + 1]), index = actualGlyphs.count
                    guard gid < totalGlyphs, index < characters.count else { throw OperationError(code: .verificationFailed) }
                    let width = try XCTUnwrap(declared[cid])
                    XCTAssertEqual(width, try Double(u16(hmtx.0 + min(gid, metrics - 1) * 4)) * 1000 / Double(units), accuracy: 0.000001)
                    XCTAssertTrue(unicode.contains(String(format: "<%04X> <%04X>", cid, characters[index])))
                    actualGlyphs.append(CGGlyph(gid)); actualPositions.append(cursor); cursor += width * expected.fontSize / 1000
                }
            default: throw OperationError(code: .verificationFailed)
            }
        }
        XCTAssertEqual(actualGlyphs, glyphs); XCTAssertEqual(actualPositions.count, points.count)
        for (position, point) in zip(actualPositions, points) { XCTAssertEqual(position, Double(point.x), accuracy: 0.001) }
    }
    // Exact previously observed T033/t037-display source, not an SDK rewrite.
    // Final LF is explicit because Swift multiline literals omit the closing LF.
    private static let literalSource = """
%PDF-1.7
1 0 obj
<< /Type /Catalog /Pages 2 0 R /AcroForm 13 0 R >>
endobj
2 0 obj
<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>
endobj
3 0 obj
<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources 7 0 R /Contents 8 0 R /Annots [10 0 R 14 0 R] >>
endobj
4 0 obj
<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources 7 0 R /Contents 9 0 R >>
endobj
5 0 obj
<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>
endobj
6 0 obj
<< /Type /Font /Subtype /Type1 /BaseFont /Courier >>
endobj
7 0 obj
<< /Font << /F1 5 0 R /Unused 6 0 R >> /XObject << /Im1 11 0 R >> >>
endobj
8 0 obj
<< /Length 158  >>
stream
BT /F1 18 Tf 1 0 0 1 72 700 Tm (OLD_T033) Tj ET
BT /F1 18 Tf 1 0 0 1 72 740 Tm (KEEP_T033) Tj ET
q 50 0 0 50 100 100 cm /Im1 Do Q
0 0 1 rg 200 100 50 50 re f
endstream
endobj
9 0 obj
<< /Length 83  >>
stream
BT /F1 18 Tf 1 0 0 1 72 700 Tm (PAGE2_T033) Tj ET
q 50 0 0 50 100 100 cm /Im1 Do Q
endstream
endobj
10 0 obj
<< /Type /Annot /Subtype /Text /Rect [400 100 420 120] /Contents (ANNOT_T033) /F 4 /AP << /N 16 0 R >> >>
endobj
11 0 obj
<< /Type /XObject /Subtype /Image /Width 1 /Height 1 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode /Length 7 >>
stream
FF0000>
endstream
endobj
12 0 obj
<< /Title (T033 metadata canary) >>
endobj
13 0 obj
<< /Fields [14 0 R] /NeedAppearances false /DR << /Font << /F1 5 0 R >> >> /DA (/F1 14 Tf 0 g) >>
endobj
14 0 obj
<< /Type /Annot /Subtype /Widget /FT /Tx /T (T033Field) /V (FORM_T033) /Rect [400 200 550 230] /P 3 0 R /F 4 /AP << /N 15 0 R >> /DA (/F1 14 Tf 0 g) >>
endobj
15 0 obj
<< /Type /XObject /Subtype /Form /BBox [0 0 150 30] /Resources << /Font << /F1 5 0 R >> >> /Length 39 >>
stream
BT /F1 14 Tf 4 10 Td (FORM_T033) Tj ET
endstream
endobj
16 0 obj
<< /Type /XObject /Subtype /Form /BBox [0 0 20 20] /Resources << >> /Length 24 >>
stream
1 1 0 rg 0 0 20 20 re f
endstream
endobj
xref
0 17
0000000000 65535 f 
0000000009 00000 n 
0000000075 00000 n 
0000000138 00000 n 
0000000266 00000 n 
0000000370 00000 n 
0000000440 00000 n 
0000000508 00000 n 
0000000592 00000 n 
0000000801 00000 n 
0000000934 00000 n 
0000001056 00000 n 
0000001230 00000 n 
0000001282 00000 n 
0000001396 00000 n 
0000001564 00000 n 
0000001741 00000 n 
trailer
<< /Size 17 /Root 1 0 R /Info 12 0 R >>
startxref
1880
%%EOF
"""
}

/// Private test-only adaptation of the same-project T035PDFSyntax reader.
/// Classic xref, original limits/passive profile and exact encoded streams
/// are retained; ASCIIHex is added only for the original mixed fixture.
/// Shared T035PDFValue/T035PDFReference and bounded T035Flate are reused.
private nonisolated final class T038MixedRawSyntax {
    static let maximumObjects = 20_000
    static let maximumNodes = 100_000
    let bytes: [UInt8]
    private(set) var trailer: [Data: T035PDFValue] = [:]
    private var offsets: [T035PDFReference: Int] = [:]
    private var ends: [T035PDFReference: Int] = [:]
    private var parsed: [T035PDFReference: T035PDFValue] = [:]
    private var loading = Set<T035PDFReference>()
    private var nodes = 0
    private let safePoint: () throws -> Void
    private nonisolated enum StreamCodec: Hashable { case raw, flate, asciiHex }
    private nonisolated struct StreamKey: Hashable { let codec: StreamCodec; let bytes: Data }
    private var decoded: [StreamKey: Data] = [:]

    init(_ data: Data, safePoint: @escaping () throws -> Void = {}) throws {
        guard !data.isEmpty, data.count <= WorkerTransportCodec.maximumStageBytes,
              data.starts(with: Data("%PDF-1.".utf8)) else { throw OperationError(code: .invalidPDF) }
        bytes = Array(data); self.safePoint = safePoint
        guard bytes.count > 8, (48...55).contains(bytes[7]), bytes[8] == 10 || bytes[8] == 13 else { throw unsupported() }
        let tailStart = max(0, data.count - 4096), tail = Data(data.suffix(4096))
        guard let marker = tail.range(of: Data("startxref".utf8), options: .backwards) else { throw unsupported() }
        var end = Cursor(owner: self, position: tailStart + marker.lowerBound, limit: bytes.count)
        try end.expect("startxref")
        let xref = try end.unsigned()
        try end.whitespaceOnlyBeforeEOF()
        guard xref > 8, xref < end.position, xref < bytes.count else { throw unsupported() }
        var c = Cursor(owner: self, position: xref, limit: bytes.count)
        guard c.starts("xref") else { throw unsupported() }
        try c.expect("xref")
        var seenIDs = Set<Int>(), liveOffsets = Set<Int>()
        while true {
            try c.space()
            if c.starts("trailer") { break }
            let start = try c.unsigned(), count = try c.unsigned()
            guard count > 0, start <= Self.maximumObjects, count <= Self.maximumObjects - start,
                  seenIDs.count + count <= Self.maximumObjects else { throw OperationError(code: .resourceLimit) }
            for id in start..<(start + count) {
                try safePoint()
                let offset = try c.unsigned(), generation = try c.unsigned(), flag = try c.word()
                guard seenIDs.insert(id).inserted, generation <= 65535, flag == "n" || flag == "f",
                      id == 0 ? (flag == "f" && generation == 65535 && offset == 0) : flag == "n" else { throw unsupported() }
                if flag == "n" {
                    guard id > 0, offset > 8, offset < xref, liveOffsets.insert(offset).inserted else { throw unsupported() }
                    offsets[T035PDFReference(object: id, generation: generation)] = offset
                }
            }
        }
        try c.expect("trailer")
        guard case .dictionary(let dictionary) = try c.value(depth: 0),
              dictionary[key("Prev")] == nil, dictionary[key("XRefStm")] == nil,
              dictionary[key("Encrypt")] == nil,
              let sizeValue = dictionary[key("Size")], let size = integer(sizeValue),
              size == (seenIDs.max() ?? -1) + 1, seenIDs.count == size, seenIDs.contains(0),
              let root = dictionary[key("Root")], case .reference = root else { throw unsupported() }
        trailer = dictionary
        try c.expect("startxref")
        guard try c.unsigned() == xref else { throw unsupported() }
        try c.whitespaceOnlyBeforeEOF()
        let sorted = offsets.sorted { $0.value < $1.value }
        guard let first = sorted.first else { throw unsupported() }
        var prefix = Cursor(owner: self, position: 0, limit: first.value)
        try prefix.space(); guard prefix.position == first.value else { throw unsupported() }
        for i in sorted.indices { ends[sorted[i].key] = i + 1 < sorted.count ? sorted[i + 1].value : xref }
        // Check every admitted object's header, extent, direct/indirect stream
        // length and duplicate decoded dictionary keys, including unreachable
        // objects. No permissive CG repair can admit a malformed source.
        for ref in offsets.keys.sorted(by: { $0.object < $1.object }) { _ = try object(ref) }
        if let info = trailer[key("Info")] { _ = try self.dictionary(info) }
        try passiveProfile()
        // Prove expanded payload bounds before handing these bytes to another
        // native consumer. Count each actual stream object, even equal payloads.
        var expanded = 0
        for value in parsed.values {
            if case .stream(let dictionary, let raw) = value {
                let key = try streamKey(dictionary, raw: raw)
                let remaining = Int(WorkerTransportCodec.maximumStageBytes) - expanded
                let payload: Data
                if let known = decoded[key] { payload = known }
                else {
                    switch key.codec {
                    case .raw: payload = raw
                    case .flate: payload = try T035Flate.decode(raw, limit: remaining, safePoint: safePoint)
                    case .asciiHex: payload = try decodeASCIIHex(raw, limit: remaining)
                    }
                }
                guard payload.count <= remaining else { throw OperationError(code: .resourceLimit) }
                expanded += payload.count; decoded[key] = payload
            }
        }
    }

    func key(_ text: String) -> Data { Data(text.utf8) }
    func unsupported() -> OperationError { OperationError(code: .unsupportedContent) }
    func integer(_ value: T035PDFValue) -> Int? {
        guard case .number(let token) = value, !token.contains(".") else { return nil }; return Int(token)
    }
    static func sameNumber(_ left: String, _ right: String) throws -> Bool {
        try Cursor.number(left) == Cursor.number(right)
    }
    func decodedStream(_ raw: Data, dictionary: [Data: T035PDFValue]) throws -> Data {
        guard let payload = decoded[try streamKey(dictionary, raw: raw)] else { throw unsupported() }; return payload
    }
    private func streamKey(_ dictionary: [Data: T035PDFValue], raw: Data) throws -> StreamKey {
        if let parms = dictionary[key("DecodeParms")], parms != .null { throw unsupported() }
        guard let filter = dictionary[key("Filter")] else { return StreamKey(codec: .raw, bytes: raw) }
        if filter == .name(key("FlateDecode")) || filter == .array([.name(key("FlateDecode"))]) {
            return StreamKey(codec: .flate, bytes: raw)
        }
        if filter == .name(key("ASCIIHexDecode")) || filter == .array([.name(key("ASCIIHexDecode"))]) {
            return StreamKey(codec: .asciiHex, bytes: raw)
        }
        throw unsupported()
    }
    /// Validate/count without allocating decoded storage, then decode the exact
    /// encoded Data. Only PDF whitespace may follow the mandatory terminator.
    /// This observes transport; it never serializes or changes a source stream.
    private func decodeASCIIHex(_ raw: Data, limit: Int) throws -> Data {
        guard raw.count <= WorkerTransportCodec.maximumStageBytes, limit >= 0,
              limit <= WorkerTransportCodec.maximumStageBytes else { throw OperationError(code: .resourceLimit) }
        try safePoint()
        var outputCount = 0, needsLowNibble = false, terminated = false
        for (index, byte) in raw.enumerated() {
            if index % 4096 == 0 { try safePoint() }
            if terminated {
                guard Cursor.whitespace(byte) else { throw unsupported() }
                continue
            }
            if Cursor.whitespace(byte) { continue }
            if byte == 62 { terminated = true; continue }
            guard Cursor.hex(byte) != nil else { throw unsupported() }
            if !needsLowNibble {
                // Charge the byte on its first nibble, including odd padding.
                guard outputCount < limit else { throw OperationError(code: .resourceLimit) }
                outputCount += 1
            }
            needsLowNibble.toggle()
        }
        guard terminated else { throw unsupported() }
        try safePoint()
        var output = Data(capacity: outputCount), high: UInt8?
        for (index, byte) in raw.enumerated() {
            if index % 4096 == 0 { try safePoint() }
            if byte == 62 {
                if let high {
                    guard output.count < outputCount else { throw OperationError(code: .resourceLimit) }
                    output.append(high * 16)
                }
                break
            }
            if Cursor.whitespace(byte) { continue }
            guard let nibble = Cursor.hex(byte) else { throw unsupported() }
            if let h = high {
                guard output.count < outputCount else { throw OperationError(code: .resourceLimit) }
                output.append(h * 16 + nibble); high = nil
            } else { high = nibble }
        }
        try safePoint()
        guard output.count == outputCount else { throw unsupported() }
        return output
    }
    func resolve(_ value: T035PDFValue) throws -> T035PDFValue {
        var result = value, visited = Set<T035PDFReference>()
        while case .reference(let ref) = result {
            guard visited.count < 32, visited.insert(ref).inserted else { throw unsupported() }
            result = try object(ref)
        }
        return result
    }
    func dictionary(_ value: T035PDFValue) throws -> [Data: T035PDFValue] {
        guard case .dictionary(let d) = try resolve(value) else { throw unsupported() }; return d
    }
    func array(_ value: T035PDFValue) throws -> [T035PDFValue] {
        guard case .array(let a) = try resolve(value) else { throw unsupported() }; return a
    }
    func object(_ ref: T035PDFReference) throws -> T035PDFValue {
        try safePoint()
        if let value = parsed[ref] { return value }
        guard loading.insert(ref).inserted, let start = offsets[ref], let end = ends[ref] else { throw unsupported() }
        defer { loading.remove(ref) }
        var c = Cursor(owner: self, position: start, limit: end)
        guard let digit = c.peek, (48...57).contains(digit) else { throw unsupported() }
        guard try c.unsigned() == ref.object, try c.unsigned() == ref.generation else { throw unsupported() }
        try c.expect("obj")
        var value = try c.value(depth: 0)
        try c.space()
        if c.starts("stream") {
            guard case .dictionary(let d) = value, let rawLength = d[key("Length")],
                  let length = integer(try resolve(rawLength)), length >= 0,
                  length <= WorkerTransportCodec.maximumStageBytes else { throw unsupported() }
            try c.expect("stream", skipSpace: false)
            if c.peek == 13 { c.position += 1; if c.peek == 10 { c.position += 1 } }
            else if c.peek == 10 { c.position += 1 } else { throw unsupported() }
            guard length <= c.limit - c.position else { throw unsupported() }
            let data = Data(bytes[c.position..<(c.position + length)]); c.position += length
            // Only a PDF line delimiter may separate the payload and endstream.
            if c.peek == 13 { c.position += 1; if c.peek == 10 { c.position += 1 } }
            else if c.peek == 10 { c.position += 1 }
            try c.expect("endstream", skipSpace: false)
            value = .stream(d, data)
        }
        try c.expect("endobj"); try c.space()
        guard c.position == end else { throw unsupported() }
        parsed[ref] = value; return value
    }

    var root: T035PDFValue { trailer[key("Root")]! }
    func pageReferences() throws -> [T035PDFReference] {
        let catalog = try dictionary(root)
        guard catalog[key("Type")] == .name(key("Catalog")), let pages = catalog[key("Pages")] else { throw unsupported() }
        var result: [T035PDFReference] = [], seen = Set<T035PDFReference>()
        func walk(_ value: T035PDFValue, parent: T035PDFReference?, depth: Int) throws -> Int {
            try safePoint()
            guard depth <= 32, seen.count < Self.maximumObjects,
                  case .reference(let ref) = value, seen.insert(ref).inserted else { throw unsupported() }
            let d = try dictionary(value)
            guard d[key("Parent")] == parent.map(T035PDFValue.reference) else { throw unsupported() }
            if d[key("Type")] == .name(key("Page")) {
                guard result.count < 1000, d[key("Kids")] == nil else { throw unsupported() }
                result.append(ref); return 1
            }
            guard d[key("Type")] == .name(key("Pages")), let kidsValue = d[key("Kids")],
                  let countValue = d[key("Count")], let declared = integer(try resolve(countValue)) else { throw unsupported() }
            let kids = try array(kidsValue)
            guard !kids.isEmpty, kids.count <= 1000 else { throw unsupported() }
            var count = 0
            for child in kids { count += try walk(child, parent: ref, depth: depth + 1) }
            guard count == declared else { throw unsupported() }; return count
        }
        _ = try walk(pages, parent: nil, depth: 0)
        return result
    }
    func annotations(page: T035PDFReference) throws -> [T035PDFValue] {
        let d = try dictionary(.reference(page))
        guard let value = d[key("Annots")] else { return [] }
        let items = try array(value)
        guard items.count <= 1000 else { throw OperationError(code: .resourceLimit) }
        var identities = Set<T035PDFReference>()
        for value in items {
            // A stable selected occurrence is one actual indirect object. No
            // arbitrary /NM metadata or duplicate aliases identify a selection.
            guard case .reference(let ref) = value, identities.insert(ref).inserted else { throw unsupported() }
            _ = try dictionary(value)
        }
        return items
    }

    private func passiveProfile() throws {
        let forbiddenKeys = Set(["AA", "OpenAction", "JS", "JavaScript", "XFA", "RichMediaContent"].map(key))
        let forbiddenActions = Set(["JavaScript", "Launch", "GoToR", "GoToE", "SubmitForm", "ImportData", "Rendition",
            "Movie", "Sound", "Named", "SetOCGState", "RichMediaExecute", "Hide", "ResetForm", "Trans"].map(key))
        func check(_ value: T035PDFValue, depth: Int) throws {
            guard depth <= 64 else { throw unsupported() }
            switch value {
            case .dictionary(let d), .stream(let d, _):
                guard forbiddenKeys.isDisjoint(with: d.keys),
                      d[key("Type")] != .name(key("ObjStm")), d[key("Type")] != .name(key("XRef")) else { throw unsupported() }
                if let subtype = d[key("S")], case .name(let name) = subtype, forbiddenActions.contains(name) { throw unsupported() }
                for item in d.values { try check(item, depth: depth + 1) }
            case .array(let a): for item in a { try check(item, depth: depth + 1) }
            case .reference(let ref): guard offsets[ref] != nil else { throw unsupported() }
            case .name(let name): if forbiddenActions.contains(name) { throw unsupported() }
            default: break
            }
        }
        for value in parsed.values { try safePoint(); try check(value, depth: 0) }
    }

    private nonisolated struct Cursor {
        let owner: T038MixedRawSyntax
        var position: Int
        let limit: Int
        var peek: UInt8? { position < limit ? owner.bytes[position] : nil }
        func starts(_ text: String) -> Bool {
            let token = Array(text.utf8)
            guard token.count <= limit - position else { return false }
            return owner.bytes[position..<(position + token.count)].elementsEqual(token)
        }
        static func whitespace(_ b: UInt8) -> Bool { [0, 9, 10, 12, 13, 32].contains(b) }
        static func delimiter(_ b: UInt8) -> Bool { whitespace(b) || [40, 41, 60, 62, 91, 93, 123, 125, 47, 37].contains(b) }
        mutating func space() throws {
            while let b = peek {
                if Self.whitespace(b) { position += 1 }
                else if b == 37 { while let q = peek, q != 10, q != 13 { position += 1 } }
                else { break }
            }
        }
        mutating func expect(_ text: String, skipSpace: Bool = true) throws {
            if skipSpace { try space() }
            guard starts(text) else { throw owner.unsupported() }
            position += text.utf8.count
            if let b = peek, !Self.delimiter(b) { throw owner.unsupported() }
        }
        mutating func word() throws -> String {
            try space(); let start = position
            while let b = peek, !Self.delimiter(b) { position += 1 }
            guard position > start, position - start <= 128,
                  let text = String(bytes: owner.bytes[start..<position], encoding: .ascii) else { throw owner.unsupported() }
            return text
        }
        mutating func unsigned() throws -> Int {
            let token = try word()
            guard token.allSatisfy({ $0 >= "0" && $0 <= "9" }), let result = Int(token) else { throw owner.unsupported() }
            return result
        }
        mutating func whitespaceOnlyBeforeEOF() throws {
            while let b = peek, Self.whitespace(b) { position += 1 }
            guard starts("%%EOF") else { throw owner.unsupported() }; position += 5
            while let b = peek, Self.whitespace(b) { position += 1 }
            guard position == limit else { throw owner.unsupported() }
        }
        mutating func value(depth: Int) throws -> T035PDFValue {
            try owner.safePoint(); try space(); owner.nodes += 1
            guard owner.nodes <= T038MixedRawSyntax.maximumNodes, depth <= 64 else { throw OperationError(code: .resourceLimit) }
            guard let b = peek else { throw owner.unsupported() }
            if starts("<<") {
                position += 2; var entries: [Data: T035PDFValue] = [:]
                while true {
                    try space()
                    if starts(">>") { position += 2; return .dictionary(entries) }
                    guard entries.count < 10_000, peek == 47 else { throw owner.unsupported() }
                    let name = try readName()
                    guard entries[name] == nil else { throw owner.unsupported() }
                    entries[name] = try value(depth: depth + 1)
                }
            }
            if b == 91 {
                position += 1; var items: [T035PDFValue] = []
                while true {
                    try space(); if peek == 93 { position += 1; return .array(items) }
                    guard items.count < 10_000 else { throw OperationError(code: .resourceLimit) }
                    items.append(try value(depth: depth + 1))
                }
            }
            if b == 47 { return .name(try readName()) }
            if b == 40 { return .string(try literal()) }
            if b == 60 { return .string(try hexString()) }
            let token = try word()
            if token == "null" { return .null }
            if token == "true" { return .boolean(true) }; if token == "false" { return .boolean(false) }
            _ = try Self.number(token)
            let save = position
            if let id = Int(token), id > 0, !token.hasPrefix("+"), !token.hasPrefix("-") {
                do {
                    let generation = try unsigned(); try space()
                    if starts("R"), generation <= 65535 {
                        try expect("R", skipSpace: false)
                        return .reference(T035PDFReference(object: id, generation: generation))
                    }
                } catch { }
            }
            position = save; return .number(token)
        }
        static func number(_ text: String) throws -> String {
            var token = text
            if token.hasPrefix("+") { token.removeFirst() }
            let negative = token.hasPrefix("-"); if negative { token.removeFirst() }
            guard !token.isEmpty, token.contains(where: { $0 >= "0" && $0 <= "9" }),
                  token.allSatisfy({ ($0 >= "0" && $0 <= "9") || $0 == "." }),
                  token.filter({ $0 == "." }).count <= 1,
                  let finite = Double(text), finite.isFinite else { throw OperationError(code: .unsupportedContent) }
            let parts = token.split(separator: ".", omittingEmptySubsequences: false)
            var whole = String(parts[0]); while whole.first == "0" { whole.removeFirst() }; if whole.isEmpty { whole = "0" }
            var fraction = parts.count == 2 ? String(parts[1]) : ""
            while fraction.last == "0" { fraction.removeLast() }
            return (negative && (whole != "0" || !fraction.isEmpty) ? "-" : "") + whole + (fraction.isEmpty ? "" : "." + fraction)
        }
        static func hex(_ b: UInt8) -> UInt8? {
            switch b { case 48...57: b - 48; case 65...70: b - 55; case 97...102: b - 87; default: nil }
        }
        mutating func readName() throws -> Data {
            guard peek == 47 else { throw owner.unsupported() }; position += 1; var result = Data()
            while let b = peek, !Self.delimiter(b) {
                position += 1
                if b == 35 {
                    guard position + 1 < limit, let a = Self.hex(owner.bytes[position]), let q = Self.hex(owner.bytes[position + 1]) else { throw owner.unsupported() }
                    result.append(a * 16 + q); position += 2
                } else { result.append(b) }
                guard result.count <= 4096 else { throw OperationError(code: .resourceLimit) }
            }
            guard !result.contains(0) else { throw owner.unsupported() }; return result
        }
        mutating func hexString() throws -> Data {
            position += 1; var result = Data(), high: UInt8?
            while let b = peek {
                position += 1
                if b == 62 { if let high { result.append(high * 16) }; return result }
                if Self.whitespace(b) { continue }
                guard let q = Self.hex(b) else { throw owner.unsupported() }
                if let h = high { result.append(h * 16 + q); high = nil } else { high = q }
                guard result.count <= 16 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
            }
            throw owner.unsupported()
        }
        mutating func literal() throws -> Data {
            position += 1; var result = Data(), depth = 1
            while let b = peek {
                position += 1
                if b == 92 {
                    guard let q = peek else { throw owner.unsupported() }; position += 1
                    switch q {
                    case 110: result.append(10); case 114: result.append(13); case 116: result.append(9)
                    case 98: result.append(8); case 102: result.append(12)
                    case 13: if peek == 10 { position += 1 }
                    case 10: break
                    case 48...55:
                        var octal = Int(q - 48)
                        for _ in 0..<2 { if let d = peek, (48...55).contains(d) { octal = octal * 8 + Int(d - 48); position += 1 } else { break } }
                        result.append(UInt8(truncatingIfNeeded: octal))
                    default: result.append(q)
                    }
                } else if b == 40 { depth += 1; guard depth <= 64 else { throw owner.unsupported() }; result.append(b) }
                else if b == 41 { depth -= 1; if depth == 0 { return result }; result.append(b) }
                else if b == 13 { result.append(10); if peek == 10 { position += 1 } }
                else { result.append(b) }
                guard result.count <= 16 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
            }
            throw owner.unsupported()
        }
    }
}
