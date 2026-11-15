import CoreGraphics
import CoreText
import Darwin
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Test-only, value-returning observations. Create/use/release CG/PDF/CT objects
/// entirely in the caller's detached task. No app discovery or font registration.
nonisolated enum T038TextFontProfileRoundTripFixture {
    enum Profile: String, Codable, Sendable, CaseIterable {
        case cjkAdd, subsetChange, ligatureAdd
        var publicationID: String {
            switch self {
            case .cjkAdd: "T038-font-CJK-ADD"
            case .subsetChange: "T038-font-SUBSET-CHANGE"
            case .ligatureAdd: "T038-font-LIGATURE-ADD"
            }
        }
        var text: String {
            switch self {
            case .cjkAdd: "Résumé 日本語のテキスト"
            case .subsetChange: "日本語 編集"
            case .ligatureAdd: "office affinity ffi fl fi"
            }
        }
        var fontKey: String { self == .ligatureAdd ? "ligature" : "cjk" }
        var fontName: String { self == .ligatureAdd ? "LDUPdfQALigature-Regular" : "LDUPdfQACJK-Regular" }
        var baseline: Double { self == .subsetChange ? 700 : 650 }
        var frame: PDFRect { .init(x: 72, y: self == .subsetChange ? 640 : 590, width: 440, height: 100) }
        var style: TextStyleValue { .init(fontName: fontName, fontSize: 18,
            color: .init(red: 0, green: 0, blue: 0, alpha: 1), alignment: .left) }
    }
    enum SourceProfile: String, Codable, Sendable { case ordinary, subset, rotated, clipped }
    struct Files: Sendable {
        let root: URL, bytes: Data
        var source: URL { root.appendingPathComponent("original.pdf") }
        func finish() throws {
            XCTAssertEqual(try Data(contentsOf: source), bytes)
            try FileManager.default.removeItem(at: root)
        }
    }
    struct SourcePin: Decodable, Sendable {
        let commit: String, fontURL: String, fontBytes: Int, fontGitBlobSHA1: String
        let licenseURL: String, licenseBytes: Int, licenseGitBlobSHA1: String
    }
    struct Outline: Decodable, Sendable { let sha256: String, contours: Int, points: Int }
    struct Liga: Decodable, Sendable { let inputGlyphs: [String], outputGlyph: String, outputGID: Int }
    struct FontEntry: Decodable, Sendable {
        let source: SourcePin, sourceSHA256: String, sourceGitBlobSHA1: String
        let licenseFile: String, licenseSHA256: String, sourceCopyright: String
        let file: String, postScriptName: String, sha256: String, byteCount: Int, fsType: Int
        let tableTags: [String], numGlyphs: Int, requiredCodepoints: [Int], cmap: [String: Int]
        let outlines: [String: Outline], GSUBFeatureTags: [String], ligaRecords: [Liga]
        let sfntChecksum: String, QAOnly: Bool, productionPackaged: Bool
    }
    struct Manifest: Decodable, Sendable {
        let schemaVersion: Int, allQ2Accepted: Bool, nativeExecution: String
        let scriptSHA256: String, fontToolsVersion: String, maximumSelectedFontBytes: Int
        let fonts: [String: FontEntry]
    }
    struct SelectedFont: Sendable {
        let resource: T033FontResource, manifest: Data, license: Data, entry: FontEntry
    }
    struct Shape: Codable, Sendable {
        let fontName: String, glyphs: [UInt16], indices: [Int], x: [Double], y: [Double], advances: [Double]
        let clusters: [String], logicalUTF16Count: Int, outlineSHA256: [String], outlineValueCounts: [Int]
        var contracted: Bool { glyphs.count < logicalUTF16Count }
    }
    struct Observation: Codable, Sendable {
        let sha256: String, pageCount: Int, text: [String], rawSourceBaseFont: String
        let firstRGBA: Data, secondRGBA: Data
    }
    struct Proof: Codable, Sendable {
        let sha256: String, pageCount: Int, logicalText: String, embeddedSHA256: String
        let shape: Shape, pdfGlyphs: [UInt16], pdfPositions: [Double], pdfWidths: [Double]
        let selectedRGBA: Data, referenceRGBA: Data, wrongGlyphRGBA: Data
        let inkPixels: Int, referenceInkPixels: Int, rasterMismatchFraction: Double
    }

    static var repository: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { url.deleteLastPathComponent() }
        return url
    }
    static func selectedFont(_ profile: Profile) throws -> SelectedFont {
        let directory = repository.appendingPathComponent("Documentation/Evidence/T038/text-font-resources", isDirectory: true)
        let raw = try boundedRead(directory.appendingPathComponent("manifest.json"), limit: 2 * 1024 * 1024)
        let manifest = try JSONDecoder().decode(Manifest.self, from: raw)
        guard manifest.schemaVersion == 1, !manifest.allQ2Accepted, manifest.nativeExecution == "UNRUN",
              manifest.fontToolsVersion == "4.63.0", manifest.maximumSelectedFontBytes == T033FontResource.maximumBytes,
              let entry = manifest.fonts[profile.fontKey], entry.QAOnly, !entry.productionPackaged,
              entry.file == profile.fontName + ".ttf", entry.postScriptName == profile.fontName,
              entry.licenseFile == profile.fontKey + "-OFL.txt", entry.fsType & 0x0302 == 0,
              entry.sourceGitBlobSHA1 == entry.source.fontGitBlobSHA1,
              entry.sfntChecksum == "b1b0afba" else { throw OperationError(code: .verificationFailed) }
        let commit = profile.fontKey == "cjk" ? "66a36c8c94b1a5d992ee4e7f392fccfe4945767c" : "8b0a1d0f5983c89bc2b93f1b5fb55f9e252744b5"
        let suffix = profile.fontKey == "cjk" ? "ofl/notosansjp/NotoSansJP%5Bwght%5D.ttf" : "ofl/notoserif/NotoSerif%5Bwdth%2Cwght%5D.ttf"
        let git = profile.fontKey == "cjk" ? "cdd8f083c1f5928ff3361f8cda4d3fc9462cbe89" : "7664d59c95d6c589f7b15017a218f7a42b93f86d"
        let licenseGit = profile.fontKey == "cjk" ? "1c9f43281b8f216c5461fe9ac729afbade7724e4" : "6843f31878c9945e1e71e1baa275546b4eefead8"
        guard entry.source.commit == commit, entry.source.fontURL == "https://raw.githubusercontent.com/google/fonts/" + commit + "/" + suffix,
              entry.source.fontGitBlobSHA1 == git, entry.source.fontBytes == (profile.fontKey == "cjk" ? 9589900 : 1887192),
              entry.source.licenseGitBlobSHA1 == licenseGit,
              entry.source.licenseBytes == (profile.fontKey == "cjk" ? 4388 : 4396),
              entry.source.licenseURL == "https://raw.githubusercontent.com/google/fonts/" + commit + "/ofl/" + (profile.fontKey == "cjk" ? "notosansjp" : "notoserif") + "/OFL.txt" else {
            throw OperationError(code: .verificationFailed)
        }
        let script = try boundedRead(repository.appendingPathComponent("Tests/Tools/prepare-t038-qa-font-resources.py"), limit: 128 * 1024)
        guard manifest.scriptSHA256 == T033Fixtures.hash(script) else { throw OperationError(code: .verificationFailed) }
        let data = try boundedRead(directory.appendingPathComponent(entry.file), limit: T033FontResource.maximumBytes)
        let license = try boundedRead(directory.appendingPathComponent(entry.licenseFile), limit: 8192)
        guard data.count == entry.byteCount, T033Fixtures.hash(data) == entry.sha256,
              T033Fixtures.hash(license) == entry.licenseSHA256,
              license.count == entry.source.licenseBytes,
              String(decoding: license, as: UTF8.self).contains("SIL OPEN FONT LICENSE"),
              !entry.sourceCopyright.isEmpty, entry.cmap[String(0x1F600)] == nil else { throw OperationError(code: .verificationFailed) }
        let sfnt = try SFNT(data)
        guard Set(["glyf", "loca", "cmap", "head", "hhea", "hmtx", "maxp", "OS/2", "name", "post"]).isSubset(of: Set(sfnt.tables.keys)),
              Set(["fvar", "gvar", "HVAR", "CFF ", "CFF2"]).isDisjoint(with: sfnt.tables.keys),
              Set(sfnt.tables.keys) == Set(entry.tableTags) else { throw OperationError(code: .verificationFailed) }
        guard try sfnt.u16("OS/2",8) == entry.fsType, try sfnt.u16("maxp",4) == entry.numGlyphs else {
            throw OperationError(code:.verificationFailed)
        }
        var checksum: UInt32 = 0
        for start in stride(from:0,to:data.count,by:4) {
            var word: UInt32 = 0
            for offset in 0..<4 { word = (word << 8) | (start+offset < data.count ? UInt32(data[start+offset]) : 0) }
            checksum = checksum &+ word
        }
        guard checksum == 0xB1B0AFBA else { throw OperationError(code:.verificationFailed) }
        for scalar in profile.text.unicodeScalars {
            guard let gid = entry.cmap[String(scalar.value)], gid > 0 else { throw OperationError(code: .verificationFailed) }
        }
        if profile.fontKey == "cjk" {
            let outlineHashes = try "日本語のテキスト編集".unicodeScalars.map { scalar -> String in
                guard let outline = entry.outlines[String(scalar.value)], outline.contours > 0, outline.points > 0 else {
                    throw OperationError(code: .verificationFailed)
                }
                return outline.sha256
            }
            guard Set(outlineHashes).count == outlineHashes.count else { throw OperationError(code: .verificationFailed) }
        } else {
            guard entry.GSUBFeatureTags.contains("liga"), !entry.ligaRecords.isEmpty else { throw OperationError(code: .verificationFailed) }
        }
        // Independently check actual supplied cmap, not just the untrusted manifest.
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData)), graphics = try XCTUnwrap(CGFont(provider))
        let font = CTFontCreateWithGraphicsFont(graphics, 18, nil, nil)
        guard CTFontCopyPostScriptName(font) as String == profile.fontName else { throw OperationError(code: .verificationFailed) }
        var chars = Array(profile.text.utf16), gids = [CGGlyph](repeating: 0, count: profile.text.utf16.count)
        guard CTFontGetGlyphsForCharacters(font, &chars, &gids, chars.count), !gids.contains(0) else { throw OperationError(code: .verificationFailed) }
        var emoji = Array("😀".utf16), absent = [CGGlyph](repeating: 0, count: 2)
        XCTAssertFalse(CTFontGetGlyphsForCharacters(font, &emoji, &absent, 2))
        XCTAssertTrue(absent.contains(0))
        return SelectedFont(resource: try .init(referenceID: UUID(), bytes: data), manifest: raw, license: license, entry: entry)
    }

    /// Seed is the actual public T033 display fixture. Rebuild only this finite
    /// classic-xref test input before admission, never any candidate or cache.
    static func make(_ profile: SourceProfile) throws -> Files {
        let seed = try T033Fixtures.make(variant: "t037-display", subset: false)
        defer { try? seed.finish() }
        var objects: [String] = []
        let source = String(decoding: seed.bytes, as: UTF8.self)
        guard Data(source.utf8) == seed.bytes else { throw OperationError(code: .verificationFailed) }
        for number in 1...16 {
            let start = try XCTUnwrap(source.range(of: "\n\(number) 0 obj\n"))
            let end = try XCTUnwrap(source.range(of: "\nendobj\n", range: start.upperBound..<source.endIndex))
            objects.append(String(source[start.upperBound..<end.lowerBound]))
        }
        guard objects[4] == "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
              objects[15].contains("/Subtype /Form"), objects[7].contains("(OLD_T033)") else { throw OperationError(code: .verificationFailed) }
        if profile == .subset { objects[4] = objects[4].replacingOccurrences(of: "/Helvetica", with: "/ABCDEF+Helvetica") }
        if profile == .rotated || profile == .clipped {
            let streamStart = try XCTUnwrap(objects[7].range(of: "stream\n"))
            let streamEnd = try XCTUnwrap(objects[7].range(of: "endstream", options: .backwards))
            var content = String(objects[7][streamStart.upperBound..<streamEnd.lowerBound])
            if profile == .rotated { content = content.replacingOccurrences(of: "1 0 0 1 72 700 Tm", with: "0 1 -1 0 90 700 Tm") }
            else {
                let selected = "BT /F1 18 Tf 1 0 0 1 72 700 Tm (OLD_T033) Tj ET\n"
                guard content.hasPrefix(selected) else { throw OperationError(code: .verificationFailed) }
                content = "q 72 690 200 40 re W n\n" + selected + "Q\n" + content.dropFirst(selected.count)
            }
            objects[7] = "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"
        }
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(index+1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 17\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size 17 /Root 1 0 R /Info 12 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        if profile == .ordinary { XCTAssertEqual(bytes, seed.bytes) }
        let scratch = repository.appendingPathComponent(".scratch/t038-text-font-profiles", isDirectory: true)
        for directory in [repository,repository.appendingPathComponent(".scratch",isDirectory:true),scratch] {
            var info = stat()
            if lstat(directory.path,&info) == 0 {
                guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { throw OperationError(code:.accessRevoked) }
            } else if errno != ENOENT { throw OperationError(code:.accessRevoked) }
        }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let root = scratch.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard Darwin.mkdir(root.path, 0o700) == 0 else { throw OperationError(code: .verificationFailed) }
        let input = root.appendingPathComponent("original.pdf")
        let fd = Darwin.open(input.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o400)
        guard fd >= 0 else { throw OperationError(code: .verificationFailed) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: bytes); try handle.close()
        return Files(root: root, bytes: bytes)
    }

    static func boundedRead(_ url: URL, limit: Int) throws -> Data {
        // Fixed resource path only, no discovery. Refuse any symlink component.
        var cursor = url
        while cursor.path != "/" {
            let attrs = try FileManager.default.attributesOfItem(atPath: cursor.path)
            guard attrs[.type] as? FileAttributeType != .typeSymbolicLink else { throw OperationError(code: .accessRevoked) }
            cursor.deleteLastPathComponent()
        }
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw OperationError(code: .accessRevoked) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG), info.st_size > 0, info.st_size <= limit else {
            throw OperationError(code: .resourceLimit)
        }
        let result = try file.read(upToCount: limit + 1) ?? Data()
        guard result.count == info.st_size else { throw OperationError(code: .sourceChanged) }
        return result
    }

    static func observe(_ bytes: Data) throws -> Observation {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), cg = try XCTUnwrap(CGPDFDocument(provider))
        let pdf = try XCTUnwrap(PDFDocument(data: bytes))
        let page = try XCTUnwrap(cg.page(at: 1)), fonts = try dictionary(dictionary(XCTUnwrap(page.dictionary), "Resources"), "Font")
        let base = try name(dictionary(fonts, "F1"), "BaseFont")
        return Observation(sha256: T033Fixtures.hash(bytes), pageCount: pdf.pageCount,
            text: try (0..<pdf.pageCount).map { try XCTUnwrap(pdf.page(at: $0)?.string) }, rawSourceBaseFont: base,
            firstRGBA: try T033Fixtures.raster(bytes, page: 1), secondRGBA: try T033Fixtures.raster(bytes, page: 2))
    }

    static func shape(_ data: Data, text: String, expectedFont: String) throws -> Shape {
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData)), graphics = try XCTUnwrap(CGFont(provider))
        let font = CTFontCreateWithGraphicsFont(graphics, 18, nil, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTKernAttributeName as String): 0]))
        var glyphs: [UInt16] = [], indices: [Int] = [], x: [Double] = [], y: [Double] = [], advances: [Double] = [], outlines: [String] = [], outlineValueCounts: [Int] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let runFont = try XCTUnwrap(attributes[kCTFontAttributeName]) as! CTFont
            XCTAssertEqual(CTFontCopyPostScriptName(runFont) as String, expectedFont, "No cascade font may qualify this resource")
            let count = CTRunGetGlyphCount(run)
            var ids = [CGGlyph](repeating: 0, count: count), points = [CGPoint](repeating: .zero, count: count)
            var offsets = [CFIndex](repeating: 0, count: count), widths = [CGSize](repeating: .zero, count: count)
            CTRunGetGlyphs(run, .init(location: 0, length: count), &ids)
            CTRunGetPositions(run, .init(location: 0, length: count), &points)
            CTRunGetStringIndices(run, .init(location: 0, length: count), &offsets)
            CTRunGetAdvances(run, .init(location: 0, length: count), &widths)
            for (i, gid) in ids.enumerated() {
                XCTAssertNotEqual(gid, 0)
                glyphs.append(gid); indices.append(offsets[i]); x.append(Double(points[i].x)); y.append(Double(points[i].y))
                advances.append(Double(widths[i].width))
                var pathValues: [Double] = []
                if let path = CTFontCreatePathForGlyph(font, gid, nil) {
                    path.applyWithBlock { pointer in
                        let element = pointer.pointee
                        pathValues.append(Double(element.type.rawValue))
                        let count: Int
                        switch element.type { case .moveToPoint, .addLineToPoint: count = 1
                        case .addQuadCurveToPoint: count = 2
                        case .addCurveToPoint: count = 3
                        case .closeSubpath: count = 0
                        @unknown default: count = 0 }
                        for n in 0..<count { pathValues += [Double(element.points[n].x), Double(element.points[n].y)] }
                    }
                }
                outlines.append(T033Fixtures.hash(try JSONEncoder().encode(pathValues)))
                outlineValueCounts.append(pathValues.count)
            }
        }
        let boundaries = Set(indices + [text.utf16.count]).sorted()
        let utf16 = Array(text.utf16)
        let clusters = try indices.map { start -> String in
            guard start >= 0, let end = boundaries.first(where: { $0 > start }), end <= utf16.count else {
                throw OperationError(code: .verificationFailed)
            }
            return String(decoding: utf16[start..<end], as: UTF16.self)
        }
        return Shape(fontName: CTFontCopyPostScriptName(font) as String, glyphs: glyphs, indices: indices,
            x: x, y: y, advances: advances, clusters: clusters, logicalUTF16Count: text.utf16.count,
            outlineSHA256: outlines, outlineValueCounts: outlineValueCounts)
    }

    static func check(_ bytes: Data, original: Data, font: Data, profile: Profile) throws -> Proof {
        try T033Fixtures.check(bytes, original: original, changed: profile == .subsetChange ? "change" : "add", replacement: profile.text)
        let originalObservation = try observe(original), observation = try observe(bytes)
        XCTAssertEqual(observation.pageCount, originalObservation.pageCount)
        XCTAssertEqual(observation.text[0].contains("OLD_T033"), profile != .subsetChange)
        XCTAssertTrue(observation.text[0].contains(profile.text))
        XCTAssertEqual(observation.secondRGBA, originalObservation.secondRGBA)
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), cg = try XCTUnwrap(CGPDFDocument(provider))
        let page = try XCTUnwrap(cg.page(at: 1))
        let oldProvider = try XCTUnwrap(CGDataProvider(data: original as CFData)), oldCG = try XCTUnwrap(CGPDFDocument(oldProvider))
        let oldPage = try XCTUnwrap(oldCG.page(at: 1))
        let shows = try T033ContentObserver.observe(page, safePoint: {}), oldShows = try T033ContentObserver.observe(oldPage, safePoint: {})
        XCTAssertEqual(oldShows.text.count, 2); XCTAssertEqual(shows.text.count, profile == .subsetChange ? 2 : 3)
        XCTAssertEqual(shows.paint, oldShows.paint)
        if profile == .subsetChange { XCTAssertEqual(shows.text.first, oldShows.text.last) }
        else { XCTAssertEqual(Array(shows.text.dropLast()), oldShows.text) }
        let show = try XCTUnwrap(shows.text.last)
        XCTAssertEqual(show.matrix, [1, 0, 0, 1, 72, profile.baseline]); XCTAssertEqual(show.size, 18)
        XCTAssertEqual(show.color, [0, 0, 0]); XCTAssertNil(show.actualText)
        let fonts = try dictionary(dictionary(XCTUnwrap(page.dictionary), "Resources"), "Font")
        let type0 = try dictionary(fonts, show.font)
        var descendants: CGPDFArrayRef?, cid: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetArray(type0, "DescendantFonts", &descendants), let descendants,
              CGPDFArrayGetCount(descendants) == 1, CGPDFArrayGetDictionary(descendants, 0, &cid), let cid else {
            throw OperationError(code: .verificationFailed)
        }
        let embedded = try stream(dictionary(cid, "FontDescriptor"), "FontFile2")
        XCTAssertEqual(embedded, font, "Exact selected resource must be embedded; source cmap text alone is insufficient")
        let map = try stream(cid, "CIDToGIDMap"), cmap = String(decoding: try stream(type0, "ToUnicode"), as: UTF8.self)
        let expected = try shape(font, text: profile.text, expectedFont: profile.fontName), sfnt = try SFNT(font)
        var widths: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(cid, "W", &widths), let widths else { throw OperationError(code: .verificationFailed) }
        let declared = try declaredWidths(widths)
        var glyphs: [UInt16] = [], positions: [Double] = [], usedWidths: [Double] = [], cids: [Int] = [], cursor = 0.0
        for item in show.payload {
            switch item {
            case .number(let adjustment): cursor -= adjustment * 18 / 1000
            case .bytes(let payload):
                guard payload.count % 2 == 0 else { throw OperationError(code: .verificationFailed) }
                for index in stride(from: 0, to: payload.count, by: 2) {
                    let code = Int(payload[index]) * 256 + Int(payload[index+1])
                    guard code > 0, code*2+1 < map.count else { throw OperationError(code: .verificationFailed) }
                    let gid = Int(map[code*2]) * 256 + Int(map[code*2+1])
                    let width = try XCTUnwrap(declared[code]), expectedWidth = try sfnt.width(gid)
                    XCTAssertEqual(width, expectedWidth, accuracy: 0.000001)
                    glyphs.append(UInt16(gid)); positions.append(cursor); usedWidths.append(width); cids.append(code)
                    cursor += width * 18 / 1000
                }
            default: throw OperationError(code: .verificationFailed)
            }
        }
        XCTAssertEqual(glyphs, expected.glyphs); XCTAssertEqual(positions.count, expected.x.count)
        for (a, b) in zip(positions, expected.x) { XCTAssertEqual(a, b, accuracy: 0.001) }
        XCTAssertTrue(expected.y.allSatisfy { abs($0) < 0.001 })
        guard cids.count == expected.clusters.count else { throw OperationError(code: .verificationFailed) }
        for (code, cluster) in zip(cids, expected.clusters) {
            let logical = cluster.utf16.map { String(format: "%04X", $0) }.joined()
            XCTAssertTrue(cmap.contains(String(format: "<%04X> <%@>", code, logical)), "Each actual glyph maps to its logical cluster")
        }
        if profile == .ligatureAdd {
            XCTAssertTrue(expected.contracted, "Default Core Text must actually form ligatures; keep first genuine RED")
            XCTAssertTrue(expected.clusters.contains("ffi")); XCTAssertTrue(expected.clusters.contains("fi"))
        } else {
            var paths: [String:String] = [:]
            for (index, cluster) in expected.clusters.enumerated() where cluster.unicodeScalars.contains(where:{ $0.value > 0x3000 }) {
                XCTAssertGreaterThan(expected.outlineValueCounts[index],0)
                paths[cluster] = expected.outlineSHA256[index]
            }
            XCTAssertFalse(paths.isEmpty); XCTAssertEqual(Set(paths.values).count,paths.count,"Real CJK paths are distinct, not repeated boxes")
        }
        try conservation(original, bytes)
        try retainedAliases(page, other: XCTUnwrap(cg.page(at: 2)), catalog: XCTUnwrap(cg.catalog))
        // Four literal retained encoded payloads from the actual admitted seed:
        // page 2, RGB image, Widget AP and note AP. Decoded graph equality above
        // binds them semantically; raw payload membership also rejects re-encoding.
        try retainedEncodedStreams(original, candidate: bytes)
        let clip = CGRect(x: 72, y: profile.baseline - 20, width: 440, height: 50)
        let selected = region(observation.firstRGBA, clip), blank = region(originalObservation.firstRGBA, clip)
        let reference = try referenceRaster(font, text: profile.text, baseline: profile.baseline, boxes: false)
        let wrong = try referenceRaster(font, text: profile.text, baseline: profile.baseline, boxes: true)
        let referenceRegion = region(reference, clip), wrongRegion = region(wrong, clip)
        let ink = inkCount(selected), referenceInk = inkCount(referenceRegion)
        XCTAssertGreaterThan(ink, 40); XCTAssertGreaterThan(referenceInk, 40)
        XCTAssertNotEqual(selected, blank); XCTAssertNotEqual(selected, wrongRegion)
        let mismatch = mismatchFraction(selected, referenceRegion)
        let wrongMismatch = mismatchFraction(wrongRegion, referenceRegion)
        // Fixed 72-dpi RGB pixel metric: binary ink <200, <=5% of the union
        // may disagree across independent PDF/CT rasterizers. Wrong boxes must
        // be rejected under that exact same threshold before candidate credit.
        XCTAssertGreaterThan(wrongMismatch, 0.05, "Wrong-glyph control must calibrate this finite oracle")
        XCTAssertLessThanOrEqual(mismatch, 0.05)
        var mask = observation.firstRGBA, oldMask = originalObservation.firstRGBA
        clear(&mask, profile.frame); clear(&oldMask, profile.frame)
        XCTAssertEqual(mask, oldMask, "Every pixel outside declared edit intent")
        return Proof(sha256: T033Fixtures.hash(bytes), pageCount: observation.pageCount, logicalText: profile.text,
            embeddedSHA256: T033Fixtures.hash(embedded), shape: expected, pdfGlyphs: glyphs, pdfPositions: positions,
            pdfWidths: usedWidths, selectedRGBA: selected, referenceRGBA: referenceRegion, wrongGlyphRGBA: wrongRegion,
            inkPixels: ink, referenceInkPixels: referenceInk, rasterMismatchFraction: mismatch)
    }

    private static func conservation(_ old: Data, _ new: Data) throws {
        func entries(_ value: Any) throws -> [String: NSArray] {
            let tagged = try XCTUnwrap(value as? NSArray)
            guard tagged.count == 2, tagged[0] as? String == "dictionary", let rows = tagged[1] as? [NSArray] else { throw OperationError(code: .verificationFailed) }
            var result: [String: NSArray] = [:]
            for row in rows {
                guard row.count == 2, let key = row[0] as? String, let value = row[1] as? NSArray,
                      result.updateValue(value, forKey: key) == nil else { throw OperationError(code: .verificationFailed) }
            }
            return result
        }
        let before = try T033IndependentInventory.read(old), after = try T033IndependentInventory.read(new)
        XCTAssertEqual(before.count, after.count)
        for (a,b) in zip(before, after) {
            if a[0] as? String == "Resources", (a[1] as? NSNumber)?.intValue == 1 {
                let left = try entries(a[2]), right = try entries(b[2])
                XCTAssertEqual(Set(left.keys), Set(right.keys))
                for (key, value) in left {
                    let actual = try XCTUnwrap(right[key])
                    if key == "Font" {
                        let oldFonts = try entries(value), newFonts = try entries(actual)
                        XCTAssertEqual(newFonts.count, oldFonts.count + 1)
                        for (name, payload) in oldFonts { XCTAssertTrue(try XCTUnwrap(newFonts[name]).isEqual(payload)) }
                    } else { XCTAssertTrue(value.isEqual(actual)) }
                }
            } else { XCTAssertTrue(a.isEqual(b), "Original Info/catalog/Widget/AP/annotations/resources must survive") }
        }
        for bytes in [old,new] {
            let start = try XCTUnwrap(bytes.range(of: Data("\ntrailer".utf8), options: .backwards))
            let end = try XCTUnwrap(bytes.range(of: Data("startxref".utf8), options: .backwards))
            guard start.upperBound < end.lowerBound else { throw OperationError(code: .verificationFailed) }
            XCTAssertFalse(String(decoding: bytes[start.upperBound..<end.lowerBound], as: UTF8.self).contains("/ID"))
        }
        let op = try XCTUnwrap(CGDataProvider(data: old as CFData)), np = try XCTUnwrap(CGDataProvider(data: new as CFData))
        let od = try XCTUnwrap(CGPDFDocument(op)), nd = try XCTUnwrap(CGPDFDocument(np))
        XCTAssertEqual(try T033ContentObserver.content(XCTUnwrap(od.page(at: 2))), try T033ContentObserver.content(XCTUnwrap(nd.page(at: 2))))
    }

    private static func retainedAliases(_ page: CGPDFPage, other: CGPDFPage, catalog: CGPDFDictionaryRef) throws {
        let resources = try dictionary(XCTUnwrap(page.dictionary), "Resources")
        let otherResources = try dictionary(XCTUnwrap(other.dictionary), "Resources")
        let fonts = try dictionary(resources,"Font"), otherFonts = try dictionary(otherResources,"Font")
        let originalFont = try dictionary(fonts,"F1")
        XCTAssertEqual(originalFont,try dictionary(otherFonts,"F1"),"Original font alias across pages")
        XCTAssertEqual(try dictionary(fonts,"Unused"),try dictionary(otherFonts,"Unused"),"Unused original font alias")
        let form = try dictionary(catalog,"AcroForm")
        XCTAssertEqual(originalFont,try dictionary(dictionary(dictionary(form,"DR"),"Font"),"F1"))
        var annotations: CGPDFArrayRef?, widget: CGPDFDictionaryRef?, appearance: CGPDFStreamRef?
        guard CGPDFDictionaryGetArray(try XCTUnwrap(page.dictionary),"Annots",&annotations), let annotations,
              CGPDFArrayGetCount(annotations) == 2, CGPDFArrayGetDictionary(annotations,1,&widget), let widget,
              CGPDFDictionaryGetStream(try dictionary(widget,"AP"),"N",&appearance), let appearance,
              let appearanceDictionary = CGPDFStreamGetDictionary(appearance) else { throw OperationError(code:.verificationFailed) }
        XCTAssertEqual(originalFont,try dictionary(dictionary(dictionary(appearanceDictionary,"Resources"),"Font"),"F1"))
        var image: CGPDFStreamRef?, otherImage: CGPDFStreamRef?
        guard CGPDFDictionaryGetStream(try dictionary(resources,"XObject"),"Im1",&image), let image,
              CGPDFDictionaryGetStream(try dictionary(otherResources,"XObject"),"Im1",&otherImage), let otherImage else {
            throw OperationError(code:.verificationFailed)
        }
        XCTAssertEqual(image,otherImage,"Original shared image occurrence resource")
    }
    private static func retainedEncodedStreams(_ source: Data, candidate: Data) throws {
        // This parser is deliberately only the literal ASCII 16-object source;
        // it never parses/rebuilds a generated candidate or discovers documents.
        let text = String(decoding:source,as:UTF8.self)
        guard Data(text.utf8) == source else { throw OperationError(code:.verificationFailed) }
        for number in [9,11,15,16] {
            let begin = try XCTUnwrap(text.range(of:"\n\(number) 0 obj\n"))
            let end = try XCTUnwrap(text.range(of:"\nendobj\n",range:begin.upperBound..<text.endIndex))
            let object = String(text[begin.upperBound..<end.lowerBound])
            let start = try XCTUnwrap(object.range(of:"stream\n")), finish = try XCTUnwrap(object.range(of:"endstream",options:.backwards))
            guard start.upperBound < finish.lowerBound else { throw OperationError(code:.verificationFailed) }
            // The literal source's direct Length counts payload bytes, not the
            // optional PDF line delimiter before endstream. Object 11 declares
            // seven ASCIIHex bytes; its following LF is serialization syntax.
            let lengthPattern = try NSRegularExpression(pattern: "/Length[ \\t\\r\\n]+([0-9]+)")
            let objectText = object as NSString
            let lengthMatch = try XCTUnwrap(lengthPattern.firstMatch(in: object, range: NSRange(location: 0, length: objectText.length)))
            let length = try XCTUnwrap(Int(objectText.substring(with: lengthMatch.range(at: 1))))
            let region = Data(object[start.upperBound..<finish.lowerBound].utf8)
            guard length > 0, length <= region.count else { throw OperationError(code: .verificationFailed) }
            let payload = region.prefix(length)
            XCTAssertNotNil(candidate.range(of:payload),"Actual retained source encoded payload \(number)")
        }
    }

    private static func dictionary(_ parent: CGPDFDictionaryRef, _ key: String) throws -> CGPDFDictionaryRef {
        var result: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(parent, key, &result), let result else { throw OperationError(code: .verificationFailed) }
        return result
    }
    private static func name(_ parent: CGPDFDictionaryRef, _ key: String) throws -> String {
        var result: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(parent, key, &result), let result else { throw OperationError(code: .verificationFailed) }
        return String(cString: result)
    }
    private static func stream(_ parent: CGPDFDictionaryRef, _ key: String) throws -> Data {
        var result: CGPDFStreamRef?, format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(parent, key, &result), let result, let data = CGPDFStreamCopyData(result, &format), format == .raw else {
            throw OperationError(code: .verificationFailed)
        }
        return data as Data
    }
    private static func declaredWidths(_ array: CGPDFArrayRef) throws -> [Int: Double] {
        var result: [Int: Double] = [:], index = 0
        while index < CGPDFArrayGetCount(array) {
            var first: CGPDFInteger = 0, last: CGPDFInteger = 0, list: CGPDFArrayRef?, value: CGPDFReal = 0
            guard CGPDFArrayGetInteger(array, index, &first), (0...4096).contains(first) else { throw OperationError(code: .verificationFailed) }
            index += 1
            if CGPDFArrayGetArray(array, index, &list), let list {
                guard CGPDFArrayGetCount(list) <= 4096 else { throw OperationError(code: .verificationFailed) }
                for n in 0..<CGPDFArrayGetCount(list) {
                    guard CGPDFArrayGetNumber(list, n, &value), result.updateValue(Double(value), forKey: first+n) == nil else { throw OperationError(code: .verificationFailed) }
                }
                index += 1
            } else {
                guard CGPDFArrayGetInteger(array, index, &last), last >= first, last <= 4096, CGPDFArrayGetNumber(array, index+1, &value) else {
                    throw OperationError(code: .verificationFailed)
                }
                for n in first...last { guard result.updateValue(Double(value), forKey: n) == nil else { throw OperationError(code: .verificationFailed) } }
                index += 2
            }
        }
        return result
    }
    private struct SFNT {
        let bytes: Data, tables: [String: (Int, Int)]
        init(_ bytes: Data) throws {
            self.bytes = bytes
            guard bytes.count >= 12, bytes.starts(with: [0,1,0,0]) else { throw OperationError(code: .verificationFailed) }
            func u16(_ at: Int) -> Int { Int(bytes[at])*256 + Int(bytes[at+1]) }
            func u32(_ at: Int) -> Int { u16(at)*65536 + u16(at+2) }
            let count = u16(4)
            guard count > 0, count <= 128, 12 + count*16 <= bytes.count else { throw OperationError(code: .verificationFailed) }
            var result: [String: (Int, Int)] = [:]
            for i in 0..<count {
                let at = 12+i*16, start = u32(at+8), length = u32(at+12)
                guard start <= bytes.count, length <= bytes.count-start,
                      result.updateValue((start,length), forKey: String(decoding: bytes[at..<at+4], as: UTF8.self)) == nil else { throw OperationError(code: .verificationFailed) }
            }
            tables = result
        }
        func u16(_ table: String, _ offset: Int) throws -> Int {
            guard let t = tables[table], offset >= 0, offset+2 <= t.1 else { throw OperationError(code: .verificationFailed) }
            return Int(bytes[t.0+offset])*256 + Int(bytes[t.0+offset+1])
        }
        func width(_ gid: Int) throws -> Double {
            let units = try u16("head",18), metrics = try u16("hhea",34), count = try u16("maxp",4)
            guard units > 0, metrics > 0, metrics <= count, gid > 0, gid < count else { throw OperationError(code: .verificationFailed) }
            return try Double(u16("hmtx", min(gid,metrics-1)*4))*1000/Double(units)
        }
    }

    private static func referenceRaster(_ bytes: Data, text: String, baseline: Double, boxes: Bool) throws -> Data {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData)), cg = try XCTUnwrap(CGFont(provider))
        let font = CTFontCreateWithGraphicsFont(cg, 18, nil, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTKernAttributeName as String): 0,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]))
        let context = try XCTUnwrap(CGContext(data: nil, width: 612, height: 792, bitsPerComponent: 8, bytesPerRow: 2448,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0,y: 0,width: 612,height: 792))
        context.setFillColor(CGColor(gray: 0, alpha: 1)); context.textPosition = CGPoint(x: 72,y: baseline)
        if boxes {
            for n in 0..<text.utf16.count { context.fill(CGRect(x: 72+Double(n)*10,y: baseline,width: 8,height: 14)) }
        } else { CTLineDraw(line, context) }
        return Data(bytes: try XCTUnwrap(context.data), count: 612*792*4)
    }
    private static func region(_ rgba: Data, _ rect: CGRect) -> Data {
        var result = Data()
        for y in Int(rect.minY)..<Int(rect.maxY) {
            let start = ((791-y)*612+Int(rect.minX))*4
            result.append(rgba[start..<start+Int(rect.width)*4])
        }
        return result
    }
    private static func clear(_ data: inout Data, _ rect: PDFRect) {
        for y in Int(rect.y)..<Int(rect.y+rect.height) {
            let start = ((791-y)*612+Int(rect.x))*4
            data.replaceSubrange(start..<start+Int(rect.width)*4, with: repeatElement(UInt8(255), count: Int(rect.width)*4))
        }
    }
    private static func inkCount(_ data: Data) -> Int {
        stride(from: 0, to: data.count, by: 4).filter { data[$0] < 200 || data[$0+1] < 200 || data[$0+2] < 200 }.count
    }
    private static func mismatchFraction(_ a: Data, _ b: Data) -> Double {
        var union = 0, mismatches = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            let left = a[i] < 200 || a[i+1] < 200 || a[i+2] < 200
            let right = b[i] < 200 || b[i+1] < 200 || b[i+2] < 200
            if left || right { union += 1 }; if left != right { mismatches += 1 }
        }
        return Double(mismatches) / Double(max(1,union))
    }
}
