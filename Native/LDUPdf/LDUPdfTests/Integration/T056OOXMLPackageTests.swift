import Foundation
import CoreGraphics
import ImageIO
import XCTest
import ZIPFoundation
@testable import LDUPdf

// The parent build can include the worker sources in this test target for direct
// API tests. The application target does not need the package implementation.
@MainActor final class T056OOXMLPackageTests: XCTestCase {
    func testDeterministicWordWriteAndRead() throws {
        var parts = wordParts()
        parts["word/document.xml"] = Data([0xEF, 0xBB, 0xBF]) + utf8(
            "<?xml version='1.0' encoding='UTF-8' standalone='yes'?><document xmlns='\(wordNS)'><body><p><r><t>A &amp; B</t></r></p></body></document>"
        )
        let bytes = try ConversionOOXMLPackage.write(parts)
        let reverseInsertion = Dictionary(uniqueKeysWithValues: parts.sorted { $0.key > $1.key })
        XCTAssertEqual(bytes, try ConversionOOXMLPackage.write(reverseInsertion))
        let package = try ConversionOOXMLPackage(bytes)
        XCTAssertEqual(package.parts, parts)
        XCTAssertEqual(package.family, .word)
        XCTAssertEqual(package.mainPart, "word/document.xml")
        XCTAssertEqual(package.relationships[""]?["main"]?.target, "word/document.xml")

        let archive = try Archive(data: bytes, accessMode: .read)
        XCTAssertEqual(archive.map(\.path), parts.keys.sorted())
    }

    func testDeflatedWorkbookWithTypedWorksheet() throws {
        let cells = (1...4000).map { "<c><v>\($0)</v></c>" }.joined()
        var parts = [
            "[Content_Types].xml": types([
                ("xl/workbook.xml", "spreadsheetml.sheet.main"), ("xl/worksheets/sheet1.xml", "spreadsheetml.worksheet")
            ]),
            "_rels/.rels": rels([link("main", "officeDocument", "xl/workbook.xml")]),
            "xl/workbook.xml": utf8("<workbook xmlns='\(sheetNS)' xmlns:ref='\(officeNS)'><sheets><sheet name='Sheet1' sheetId='1' ref:id='sheet'/></sheets></workbook>"),
            "xl/_rels/workbook.xml.rels": rels([link("sheet", "worksheet", "worksheets/sheet1.xml")]),
            "xl/worksheets/sheet1.xml": utf8("<worksheet xmlns='\(sheetNS)'><sheetData><row>\(cells)</row></sheetData></worksheet>")
        ]
        let package = try ConversionOOXMLPackage(zip(parts, method: .deflate))
        XCTAssertEqual(package.parts, parts)
        XCTAssertEqual(package.family, .excel)
        XCTAssertEqual(package.relationships["xl/workbook.xml"]?["sheet"]?.kind, "worksheet")
        parts["xl/workbook.xml"] = utf8("<workbook xmlns='\(sheetNS)' xmlns:ref='\(officeNS)'><sheets><sheet name='Sheet1' sheetId='1' ref:id='missing'/></sheets></workbook>")
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))
    }

    func testEmbeddedPNGDimensionsAreCappedBeforePixelDecoding() throws {
        func png(width: Int) throws -> Data {
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: 1, bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            let data = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return data as Data
        }
        var parts = wordParts()
        let manifest = try XCTUnwrap(String(data: try XCTUnwrap(parts["[Content_Types].xml"]), encoding: .utf8))
        parts["[Content_Types].xml"] = utf8(manifest.replacingOccurrences(of: "</Types>", with: "<Default Extension='png' ContentType='image/png'/></Types>"))
        parts["word/_rels/document.xml.rels"] = rels([link("image", "image", "/word/media/sample.png")])
        parts["word/media/sample.png"] = try png(width: 16)
        XCTAssertNoThrow(try ConversionOOXMLPackage(zip(parts)))
        parts["word/media/sample.png"] = try png(width: 4097)
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts))) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }
    }

    func testPresentationLayoutMasterAndThemeClosure() throws {
        let parts = [
            "[Content_Types].xml": types([
                ("ppt/presentation.xml", "presentationml.presentation.main"), ("ppt/slides/slide1.xml", "presentationml.slide"),
                ("ppt/slideLayouts/layout1.xml", "presentationml.slideLayout"), ("ppt/slideMasters/master1.xml", "presentationml.slideMaster"),
                ("ppt/theme/theme1.xml", "theme")
            ]),
            "_rels/.rels": rels([link("main", "officeDocument", "ppt/presentation.xml")]),
            "ppt/presentation.xml": presentation("presentation"),
            "ppt/_rels/presentation.xml.rels": rels([link("slide", "slide", "slides/slide1.xml"), link("master", "slideMaster", "slideMasters/master1.xml")]),
            "ppt/slides/slide1.xml": presentation("sld"),
            "ppt/slides/_rels/slide1.xml.rels": rels([link("layout", "slideLayout", "../slideLayouts/layout1.xml")]),
            "ppt/slideLayouts/layout1.xml": presentation("sldLayout"),
            "ppt/slideLayouts/_rels/layout1.xml.rels": rels([link("master", "slideMaster", "../slideMasters/master1.xml")]),
            "ppt/slideMasters/master1.xml": presentation("sldMaster"),
            "ppt/slideMasters/_rels/master1.xml.rels": rels([link("theme", "theme", "../theme/theme1.xml"), link("layout", "slideLayout", "../slideLayouts/layout1.xml")]),
            "ppt/theme/theme1.xml": utf8("<theme xmlns='http://schemas.openxmlformats.org/drawingml/2006/main'/>")
        ]
        let package = try ConversionOOXMLPackage(ConversionOOXMLPackage.write(parts))
        XCTAssertEqual(package.family, .powerPoint)
        XCTAssertEqual(package.parts, parts)
        XCTAssertEqual(package.relationships["ppt/slides/slide1.xml"]?["layout"]?.target, "ppt/slideLayouts/layout1.xml")
    }

    func testBenignTruncationAndMissingManifestAreRefused() throws {
        let bytes = try zip(wordParts())
        XCTAssertThrowsError(try ConversionOOXMLPackage(Data(bytes.dropLast())))
        var parts = wordParts()
        parts.removeValue(forKey: "[Content_Types].xml")
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))
        XCTAssertThrowsError(try ConversionOOXMLPackage.write(parts))
    }

    func testStoredBodyWithChangedTextFailsCRC() throws {
        var parts = wordParts()
        parts["word/document.xml"] = utf8("<document xmlns='\(wordNS)'><body>CRC marker A</body></document>")
        var bytes = try zip(parts)
        let marker = try XCTUnwrap(bytes.range(of: utf8("CRC marker A")))
        bytes.replaceSubrange(marker, with: utf8("CRC marker B"))
        XCTAssertThrowsError(try ConversionOOXMLPackage(bytes)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .unsupportedContent)
        }
    }

    func testRelationshipOwnerTargetAndTypeMustAgree() throws {
        var parts = wordParts()
        parts["_rels/.rels"] = rels([link("main", "officeDocument", "word/missing.xml")])
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))

        parts = wordParts()
        parts["word/_rels/missing.xml.rels"] = rels([])
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))

        parts = wordParts()
        parts["word/_rels/document.xml.rels"] = rels([link("style", "styles", "document.xml")])
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))

        parts["_rels/.rels"] = rels([link("same", "officeDocument", "word/document.xml"), link("same", "officeDocument", "word/document.xml")])
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))
    }

    func testManifestTypingAndClosure() throws {
        var parts = wordParts()
        parts["word/document.xml"] = utf8("<styles xmlns='\(wordNS)'/>")
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))

        parts = wordParts()
        parts["[Content_Types].xml"] = types([
            ("word/document.xml", "wordprocessingml.document.main"), ("word/styles.xml", "wordprocessingml.styles")
        ])
        parts["word/styles.xml"] = utf8("<styles xmlns='\(wordNS)'/>")
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))
        parts["word/_rels/document.xml.rels"] = rels([link("styles", "styles", "styles.xml")])
        XCTAssertNoThrow(try ConversionOOXMLPackage(zip(parts)))
    }

    func testNameTargetAndSizeValidators() throws {
        XCTAssertThrowsError(try ConversionOOXMLPackage.validatePartNames(["word/A.xml", "WORD/a.xml"]))
        XCTAssertThrowsError(try ConversionOOXMLPackage.validatePartNames(["word/A.xml", "word/a.xml/item.xml"]))
        for value in ["", ".", "media//label.xml", "media/label.xml#item", "nested/../label.xml", "../../../label.xml"] {
            XCTAssertThrowsError(try ConversionOOXMLPackage.resolveTarget(value, owner: "ppt/slides/slide1.xml"))
        }
        XCTAssertEqual(
            try ConversionOOXMLPackage.resolveTarget("../slideLayouts/layout1.xml", owner: "ppt/slides/slide1.xml"),
            "ppt/slideLayouts/layout1.xml"
        )
        XCTAssertEqual(try ConversionOOXMLPackage.resolveTarget("../../label.xml", owner: "ppt/slides/slide1.xml"), "label.xml")
        XCTAssertEqual(try ConversionOOXMLPackage.resolveTarget("/ppt/slideLayouts/layout1.xml", owner: "ppt/slides/slide1.xml"), "ppt/slideLayouts/layout1.xml")
        XCTAssertThrowsError(try ConversionOOXMLPackage.validateEntrySizes(compressed: 1, expanded: 101))
        XCTAssertThrowsError(try ConversionOOXMLPackage.validateEntrySizes(compressed: 1, expanded: 2 * 1024 * 1024 + 1))
        XCTAssertNoThrow(try ConversionOOXMLPackage.validateEntrySizes(compressed: 20, expanded: 100))
    }

    func testUnsupportedMetadataIsRefusedAtValidators() throws {
        let wordType = "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"
        XCTAssertEqual(try ConversionOOXMLPackage.validateRelationshipType("\(officeNS)/image", mode: "Internal", ownerType: wordType, targetType: "image/png"), "image")
        for mode in ["External", "Other"] {
            XCTAssertThrowsError(try ConversionOOXMLPackage.validateRelationshipType("\(officeNS)/image", mode: mode, ownerType: wordType, targetType: "image/png"))
        }
        XCTAssertThrowsError(try ConversionOOXMLPackage.validateRelationshipType("\(officeNS)/externalLink", mode: "Internal", ownerType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml", targetType: "application/xml"))
        XCTAssertThrowsError(try ConversionOOXMLPackage.validateRelationshipType("\(officeNS)/vbaProject", mode: nil, ownerType: nil, targetType: "application/xml"))
    }

    func testMissingRelationshipAttributeAndUnsupportedXMLEncoding() throws {
        var parts = wordParts()
        parts["_rels/.rels"] = rels(["<Relationship Id='main' Type='\(officeNS)/officeDocument'/>"])
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))
        parts = wordParts()
        parts["word/document.xml"] = Data("<document xmlns='\(wordNS)'/>".utf16.flatMap {
            [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8)]
        })
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))
        parts["word/document.xml"] = utf8("<?xml version='1.0' encoding='ISO-8859-1'?><document xmlns='\(wordNS)'/>")
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts)))
    }

    func testXMLDepthBudgetAndCancellation() throws {
        var parts = wordParts()
        parts["word/document.xml"] = utf8("<document xmlns='\(wordNS)'>" +
            String(repeating: "<p>", count: 48) + String(repeating: "</p>", count: 48) + "</document>")
        XCTAssertThrowsError(try ConversionOOXMLPackage(zip(parts))) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }

        enum Stop: Error { case testing }
        let bytes = try zip(wordParts())
        var checks = 0
        XCTAssertThrowsError(try ConversionOOXMLPackage(bytes) {
            checks += 1
            if checks == 5 { throw Stop.testing }
        }) { XCTAssertTrue($0 is Stop) }
        XCTAssertThrowsError(try ConversionOOXMLPackage.write(wordParts()) { throw Stop.testing }) {
            XCTAssertTrue($0 is Stop)
        }
    }

    private let officeNS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private let wordNS = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private let sheetNS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"

    private func wordParts() -> [String: Data] {
        [
            "[Content_Types].xml": types([("word/document.xml", "wordprocessingml.document.main")]),
            "_rels/.rels": rels([link("main", "officeDocument", "word/document.xml")]),
            "word/document.xml": utf8("<document xmlns='\(wordNS)'/>")
        ]
    }

    private func types(_ overrides: [(String, String)]) -> Data {
        let items = overrides.map { path, type in
            "<Override PartName='/\(path)' ContentType='application/vnd.openxmlformats-officedocument.\(type)+xml'/>"
        }.joined()
        return utf8("<Types xmlns='http://schemas.openxmlformats.org/package/2006/content-types'><Default Extension='rels' ContentType='application/vnd.openxmlformats-package.relationships+xml'/>\(items)</Types>")
    }

    private func rels(_ links: [String]) -> Data {
        utf8("<Relationships xmlns='http://schemas.openxmlformats.org/package/2006/relationships'>\(links.joined())</Relationships>")
    }

    private func link(_ id: String, _ kind: String, _ target: String) -> String {
        "<Relationship Id='\(id)' Type='\(officeNS)/\(kind)' Target='\(target)'/>"
    }

    private func presentation(_ root: String) -> Data {
        utf8("<\(root) xmlns='http://schemas.openxmlformats.org/presentationml/2006/main'/>")
    }

    private func zip(_ parts: [String: Data], method: CompressionMethod = .none) throws -> Data {
        let archive = try Archive(data: Data(), accessMode: .create)
        for (name, bytes) in parts {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: method) {
                offset, count in
                let start = Int(offset)
                return bytes.subdata(in: start..<(start + count))
            }
        }
        return try XCTUnwrap(archive.data)
    }

    private func utf8(_ text: String) -> Data { Data(text.utf8) }
}
