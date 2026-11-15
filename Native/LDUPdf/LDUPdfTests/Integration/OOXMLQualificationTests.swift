#if DEBUG
import CoreGraphics
import CoreText
import AppKit
import CryptoKit
import Darwin
import Foundation
import ImageIO
import PDFKit
import XCTest
import ZIPFoundation
@testable import LDUPdf

/// T018 source-only gates. Run in the signed host against its sandboxed worker.
/// ZIPFoundation is used to transport fixtures; the XML assertions below do not
/// call the producing adapter. T004's Office consumers remain a separate gate.
@MainActor final class OOXMLQualificationTests: XCTestCase {
    func testPDFToDOCXContainsEditableParagraphsTablesAndPageBreaks() async throws {
        let bytes = try OOXMLFixtures.pdf(table: true, twoPages: true)
        try await converted(bytes, "PDFToDOCX", expected: ["expectedText": ["T018_PARAGRAPH", "Item", "Apple", "T018_SECOND"], "counts": ["tables": 1]]) { output in
            let parts = try OOXMLConsumer.parts(output)
            let xml = try OOXMLConsumer.xml(parts, "word/document.xml")
            XCTAssertTrue(xml.rootElement()?.stringValue?.contains("T018_PARAGRAPH") == true)
            XCTAssertGreaterThanOrEqual(try xml.nodes(forXPath: "//*[local-name()='p']").count, 3)
            XCTAssertEqual(try xml.nodes(forXPath: "//*[local-name()='tbl']").count, 1)
            XCTAssertEqual(try xml.nodes(forXPath: "//*[local-name()='tr']").count, 2)
            XCTAssertEqual(try xml.nodes(forXPath: "//*[local-name()='br' and @*[local-name()='type']='page']").count, 1)
            XCTAssertFalse(parts.keys.contains { $0.contains("media/") }, "Text must not become page images")
            try OOXMLConsumer.relationships(parts)
        }
    }

    func testPDFToXLSXContainsOrderedTypedEditableCellsWithoutInventedFormulas() async throws {
        try await converted(OOXMLFixtures.pdf(table: true), "PDFToXLSX", expected: ["expectedText": ["T018_PARAGRAPH", "Item", "Apple", "7"], "counts": ["sheets": 1]]) { output in
            let parts = try OOXMLConsumer.parts(output)
            let sheet = try OOXMLConsumer.xml(parts, "xl/worksheets/sheet1.xml")
            XCTAssertEqual(try OOXMLConsumer.cell(sheet, "A2"), "Item")
            XCTAssertEqual(try OOXMLConsumer.cell(sheet, "B3"), "7")
            XCTAssertEqual(try sheet.nodes(forXPath: "//*[local-name()='c' and @r='B3' and not(@t)]").count, 1)
            XCTAssertEqual(try sheet.nodes(forXPath: "//*[local-name()='f']").count, 0)
            try OOXMLConsumer.relationships(parts)
        }
    }

    func testPDFToPPTXContainsEditableShapesAndOrderedSlides() async throws {
        try await converted(OOXMLFixtures.pdf(twoPages: true), "PDFToPPTX", expected: ["expectedText": ["T018_PARAGRAPH", "T018_SECOND"], "counts": ["slides": 2]]) { output in
            let parts = try OOXMLConsumer.parts(output)
            let deck = try OOXMLConsumer.xml(parts, "ppt/presentation.xml")
            XCTAssertEqual(try deck.nodes(forXPath: "//*[local-name()='sldId']").count, 2)
            let first = try OOXMLConsumer.xml(parts, "ppt/slides/slide1.xml")
            XCTAssertTrue(first.rootElement()?.stringValue?.contains("T018_PARAGRAPH") == true)
            XCTAssertGreaterThan(try first.nodes(forXPath: "//*[local-name()='sp']/*[local-name()='txBody']").count, 0)
            XCTAssertEqual(try first.nodes(forXPath: "//*[local-name()='pic']").count, 0)
            XCTAssertGreaterThan(try first.nodes(forXPath: "//*[local-name()='xfrm']/*[local-name()='off' and number(@x)>=0 and number(@y)>=0]").count, 0)
            XCTAssertTrue(try OOXMLConsumer.xml(parts, "ppt/slides/slide2.xml").rootElement()?.stringValue?.contains("T018_SECOND") == true)
            XCTAssertNotNil(parts["ppt/slideMasters/slideMaster1.xml"])
            XCTAssertNotNil(parts["ppt/slideLayouts/slideLayout1.xml"])
            XCTAssertNotNil(parts["ppt/theme/theme1.xml"])
            let layoutLinks = try OOXMLConsumer.xml(parts, "ppt/slides/_rels/slide1.xml.rels")
            XCTAssertEqual(try layoutLinks.nodes(forXPath: "//*[local-name()='Relationship' and contains(@Type, '/slideLayout')]").count, 1)
            try OOXMLConsumer.relationships(parts)
        }
    }

    func testDOCXToPDFParagraphStylesTablesImagesAndExplicitLayout() async throws {
        try await converted(OOXMLFixtures.docx(), "DOCXToPDF") { output in
            try OOXMLConsumer.pdf(output, tokens: ["T018_WORD", "Cell", "T018_AFTER_BREAK"], pages: 2, width: 612, height: 792)
            XCTAssertGreaterThan(try OOXMLConsumer.imageCount(output), 0)
            XCTAssertTrue(try OOXMLConsumer.hasBoldFont(output))
        }
    }

    func testXLSXToPDFCellsStylesMergesAndCachedFormulaValue() async throws {
        try await converted(OOXMLFixtures.xlsx(), "XLSXToPDF") { output in
            try OOXMLConsumer.pdf(output, tokens: ["T018_SHEET", "42", "Merged"], pages: 1, width: 612, height: 792)
            XCTAssertTrue(try OOXMLConsumer.hasBoldFont(output))
            XCTAssertGreaterThan(try OOXMLConsumer.ink(output, x: 103, yFromTop: 50), 0)
            XCTAssertEqual(try OOXMLConsumer.ink(output, x: 103, yFromTop: 78), 0, "Merged A2:B2 must not retain an interior cell boundary")
            XCTAssertFalse(PDFDocument(data: output)?.string?.contains("SUM(") == true, "Use the cache; never evaluate/display formula source as a value")
        }
    }

    func testPPTXToPDFSlideOrderSizeTextShapesAndImages() async throws {
        try await converted(OOXMLFixtures.pptx(), "PPTXToPDF") { output in
            try OOXMLConsumer.pdf(output, tokens: ["T018_SLIDE_ONE", "T018_SLIDE_TWO"], pages: 2, width: 720, height: 540)
            let doc = try XCTUnwrap(PDFDocument(data: output))
            XCTAssertTrue(doc.page(at: 0)?.string?.contains("T018_SLIDE_ONE") == true)
            XCTAssertTrue(doc.page(at: 1)?.string?.contains("T018_SLIDE_TWO") == true)
            XCTAssertGreaterThan(try OOXMLConsumer.imageCount(output), 0)
            XCTAssertGreaterThan(try OOXMLConsumer.ink(output, x: 200, yFromTop: 210), 0, "Standalone shape border must remain visible")
        }
    }

    func testSelectedPDFPagesKeepExplicitOrderInAllThreeOfficeOutputs() async throws {
        for family in ["DOCX", "XLSX", "PPTX"] {
            try await converted(OOXMLFixtures.pdf(twoPages: true), "PDFPages2Then1To" + family) { output in
                let parts = try OOXMLConsumer.parts(output)
                let path = family == "DOCX" ? "word/document.xml" : (family == "XLSX" ? "xl/worksheets/sheet1.xml" : "ppt/slides/slide1.xml")
                let text = try XCTUnwrap(OOXMLConsumer.xml(parts, path).rootElement()?.stringValue)
                XCTAssertTrue(text.contains("T018_SECOND"))
                if family == "DOCX" {
                    let second = try XCTUnwrap(text.range(of: "T018_SECOND")), first = try XCTUnwrap(text.range(of: "T018_PARAGRAPH"))
                    XCTAssertLessThan(second.lowerBound, first.lowerBound)
                } else { XCTAssertFalse(text.contains("T018_PARAGRAPH")) }
                let review = try OOXMLConsumer.xml(parts, "docProps/custom.xml")
                XCTAssertEqual(try review.nodes(forXPath: "//*[local-name()='property' and @name='LDUPdf.SourcePageOrder']").first?.stringValue, "2,1")
            }
        }
    }

    func testXLSXSelectedSheetAndCellRangeExcludesUnselectedContent() async throws {
        try await converted(OOXMLFixtures.selectedSheet(), "XLSXSheet2B2C3ToPDF") { output in
            try OOXMLConsumer.pdf(output, tokens: ["T018_SELECTED", "9"], pages: 1, width: 612, height: 792)
            let text = PDFDocument(data: output)?.string ?? ""
            XCTAssertFalse(text.contains("T018_SHEET")); XCTAssertFalse(text.contains("EXCLUDED"))
        }
    }

    func testMissingFormulaCacheRejectsWithTypedErrorAndNoOutput() async throws {
        try await rejected(OOXMLFixtures.xlsx(cache: nil), "XLSXToPDF", .fidelityRequiresReview)
    }

    func testFormulaExternalReferenceRejectsEvenWithCache() async throws {
        try await rejected(OOXMLFixtures.xlsx(formula: "'[remote.xlsx]Sheet1'!A1"), "XLSXToPDF", .unsupportedContent)
    }

    func testZIPBombRatioExpandedEntryAggregateAndCountLimits() async throws {
        let base = OOXMLFixtures.wordParts()
        // Real compressed data, not forged length-only metadata.
        try await rejected(OOXMLFixtures.zip(base + [("word/pad.bin", Data(repeating: 65, count: 128 * 1024))], compression: .deflate), "DOCXToPDF", .resourceLimit)
        try await rejected(OOXMLFixtures.zip(base + [("word/large.bin", Data(repeating: 65, count: 2 * 1024 * 1024 + 1))]), "DOCXToPDF", .resourceLimit)
        let aggregate = (0..<5).map { ("word/part\($0).bin", Data(repeating: 65, count: 2 * 1024 * 1024)) }
        try await rejected(OOXMLFixtures.zip(base + aggregate), "DOCXToPDF", .resourceLimit)
        let entries = (0..<129).map { ("word/part\($0).xml", Data("<x/>".utf8)) }
        try await rejected(OOXMLFixtures.zip(base + entries), "DOCXToPDF", .resourceLimit)
    }

    func testTraversalAbsoluteEncodedBackslashDuplicateAndSymlinkEntriesReject() async throws {
        for name in ["../escape", "/absolute", "C:/absolute", "word/../../escape", "word\\escape", "word/%2e%2e/escape", "word//empty"] {
            try await rejected(OOXMLFixtures.zip(OOXMLFixtures.wordParts() + [(name, Data([65]))]), "DOCXToPDF", .unsupportedContent)
        }
        try await rejected(OOXMLFixtures.zip(OOXMLFixtures.wordParts() + [("word/document.xml", Data("<x/>".utf8))]), "DOCXToPDF", .unsupportedContent)
        try await rejected(OOXMLFixtures.zip(OOXMLFixtures.wordParts(), symlink: "word/link"), "DOCXToPDF", .unsupportedContent)
    }

    func testDTDXXEBillionLaughsAndUTF16EntitiesRejectWithoutOutput() async throws {
        let attacks = [
            "<!DOCTYPE w:document SYSTEM 'file:///etc/passwd'>",
            "<!DOCTYPE w:document [<!ENTITY xxe SYSTEM 'https://invalid.example/xxe'>]>",
            "<!DOCTYPE w:document [<!ENTITY a '1234567890'><!ENTITY b '&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;'>]>"
        ]
        for attack in attacks {
            var parts = OOXMLFixtures.wordParts()
            parts[2].1 = Data((attack + OOXMLFixtures.wordXML).utf8)
            try await rejected(OOXMLFixtures.zip(parts), "DOCXToPDF", .unsupportedContent)
        }
        var utf16 = OOXMLFixtures.wordParts()
        utf16[2].1 = (attacks[1] + OOXMLFixtures.wordXML).data(using: .utf16)!
        try await rejected(OOXMLFixtures.zip(utf16), "DOCXToPDF", .unsupportedContent)
    }

    func testExternalRelationshipsRemoteTargetsOLEAndMacrosRejectAcrossFamilies() async throws {
        for (direction, parts, relPath) in [
            ("DOCXToPDF", OOXMLFixtures.wordParts(), "word/_rels/document.xml.rels"),
            ("XLSXToPDF", OOXMLFixtures.sheetParts(), "xl/_rels/workbook.xml.rels"),
            ("PPTXToPDF", OOXMLFixtures.slideParts(), "ppt/_rels/presentation.xml.rels")
        ] {
            for (target, mode) in [("https://invalid.example/x", ""), ("//invalid.example/x", ""), ("file:///tmp/x", ""), ("local.xml", " TargetMode=\"External\"")] {
                let rel = "<Relationships xmlns=\"\(OOXMLFixtures.rel)\"><Relationship Id=\"bad\" Type=\"\(OOXMLFixtures.officeRel)/image\" Target=\"\(target)\"\(mode)/></Relationships>"
                let changed = parts.filter { $0.0 != relPath } + [(relPath, Data(rel.utf8))]
                try await rejected(OOXMLFixtures.zip(changed), direction, .unsupportedContent)
            }
            for name in ["vbaProject.bin", "embeddings/oleObject1.bin", "activeX/activeX1.xml"] {
                try await rejected(OOXMLFixtures.zip(parts + [(name, Data([0, 1]))]), direction, .unsupportedContent)
            }
        }
    }

    func testUnsupportedChartAndUnknownMarkupRejectBeforeOutput() async throws {
        var parts = OOXMLFixtures.slideParts()
        let index = try XCTUnwrap(parts.firstIndex { $0.0 == "ppt/slides/slide1.xml" })
        let old = String(decoding: parts[index].1, as: UTF8.self)
        parts[index].1 = Data(old.replacingOccurrences(of: "</p:spTree>", with: "<p:graphicFrame/></p:spTree>").utf8)
        try await rejected(OOXMLFixtures.zip(parts), "PPTXToPDF", .unsupportedContent)
    }

    func testMalformedArchiveAndMissingRelationshipTargetRejectWithoutOutput() async throws {
        try await rejected(Data("PK truncated".utf8), "DOCXToPDF", .unsupportedContent)
        try await rejected(OOXMLFixtures.zip(OOXMLFixtures.wordParts().filter { $0.0 != "word/media/image1.png" }), "DOCXToPDF", .unsupportedContent)
    }

    func testUnimplementedWordInlineFlowAndInheritedSlideContentRefuseLoss() async throws {
        for xml in [
            OOXMLFixtures.wordXML.replacingOccurrences(of: "<w:br w:type=\"page\"/>", with: "<w:t>BEFORE</w:t><w:br w:type=\"page\"/>"),
            OOXMLFixtures.wordXML.replacingOccurrences(of: "<w:t>Cell</w:t>", with: "<w:t>Cell</w:t></w:r></w:p><w:p><w:r><w:t>SECOND_PARAGRAPH</w:t>")
        ] {
            var parts = OOXMLFixtures.wordParts(); parts[2].1 = Data(xml.utf8)
            try await rejected(OOXMLFixtures.zip(parts), "DOCXToPDF", .fidelityRequiresReview)
        }
        var deck = OOXMLFixtures.slideParts()
        let rel = "<Relationships xmlns=\"\(OOXMLFixtures.rel)\"><Relationship Id=\"layout\" Type=\"\(OOXMLFixtures.officeRel)/slideLayout\" Target=\"../slideLayouts/layout1.xml\"/></Relationships>"
        deck.append(("ppt/slides/_rels/slide2.xml.rels", Data(rel.utf8)))
        deck.append(("ppt/slideLayouts/layout1.xml", Data("<p:sldLayout xmlns:p=\"\(OOXMLFixtures.p)\"/>".utf8)))
        try await rejected(OOXMLFixtures.zip(deck), "PPTXToPDF", .unsupportedContent)
    }

    func testUnsupportedSpreadsheetFontAndColorRefuseInsteadOfChangingAppearance() async throws {
        for replacement in ["<name val=\"UnqualifiedFont\"/>", "<name val=\"Helvetica\"/><color rgb=\"FFFF0000\"/>"] {
            var parts = OOXMLFixtures.sheetParts()
            let index = try XCTUnwrap(parts.firstIndex { $0.0 == "xl/styles.xml" })
            parts[index].1 = Data(String(decoding: parts[index].1, as: UTF8.self).replacingOccurrences(of: "<name val=\"Helvetica\"/>", with: replacement).utf8)
            try await rejected(OOXMLFixtures.zip(parts), "XLSXToPDF", .fidelityRequiresReview)
        }
    }

    func testWordTableCellOrderedBreaksRequireReviewBeforeCollectingText() async throws {
        for flow in [
            "<w:t>A</w:t><w:br w:type=\"page\"/><w:t>B</w:t>",
            "<w:t>A</w:t><w:br/><w:t>B</w:t>",
            "<w:t>A</w:t><w:br w:type=\"textWrapping\"/><w:t>B</w:t>",
            "<w:t>A</w:t><w:br w:type=\"column\"/><w:t>B</w:t>",
            "<w:t>A</w:t></w:r><w:r><w:br w:type=\"page\"/></w:r><w:r><w:t>B</w:t>",
            "<w:br w:type=\"page\"/><w:t>Cell</w:t>"
        ] {
            var parts = OOXMLFixtures.wordParts()
            parts[2].1 = Data(OOXMLFixtures.wordXML.replacingOccurrences(of: "<w:t>Cell</w:t>", with: flow).utf8)
            try await rejected(OOXMLFixtures.zip(parts), "DOCXToPDF", .fidelityRequiresReview)
        }
        // Repeated text nodes without a break retain their ordered content.
        var supported = OOXMLFixtures.wordParts()
        supported[2].1 = Data(OOXMLFixtures.wordXML.replacingOccurrences(of: "<w:t>Cell</w:t>", with: "<w:t>Ce</w:t><w:t>ll</w:t>").utf8)
        try await converted(OOXMLFixtures.zip(supported), "DOCXToPDF") { output in
            try OOXMLConsumer.pdf(output, tokens: ["T018_WORD", "Cell", "T018_AFTER_BREAK"], pages: 2, width: 612, height: 792)
        }
        for malformed in ["<w:t>A</w:t><w:br></w:t>", "<foreign:br xmlns:foreign=\"urn:foreign\"/>"] {
            var parts = OOXMLFixtures.wordParts()
            parts[2].1 = Data(OOXMLFixtures.wordXML.replacingOccurrences(of: "<w:t>Cell</w:t>", with: malformed).utf8)
            try await rejected(OOXMLFixtures.zip(parts), "DOCXToPDF", .unsupportedContent)
        }
    }

    func testSpreadsheetLiteralEscapeUnderscoresAndXMLCharactersSurviveExport() async throws {
        let values = ["_x0041_", "A", "_x004G_", "_x005F_", "_x0041__x0042_", "A&B <C> \"quoted\" 'apostrophe'"]
        let stream = values.enumerated().map { index, value in
            "BT /F1 14 Tf 1 0 0 1 36 \(740 - index * 30) Tm (\(value)) Tj ET"
        }.joined(separator: "\n")
        try await converted(OOXMLFixtures.rawPDF(stream), "PDFToXLSX", expected: ["expectedText": values]) { output in
            let parts = try OOXMLConsumer.parts(output)
            let sheet = try OOXMLConsumer.xml(parts, "xl/worksheets/sheet1.xml")
            let serialized = try values.indices.map { try XCTUnwrap(OOXMLConsumer.cell(sheet, "A\($0 + 1)")) }
            XCTAssertEqual(serialized, ["_x005F_x0041_", "A", "_x004G_", "_x005F_x005F_", "_x005F_x0041__x005F_x0042_", values[5]])
            // Decode ST_Xstring once, from actual output nodes, independently
            // of the writer. Replacement text must never be decoded again.
            XCTAssertEqual(try serialized.map(OOXMLConsumer.spreadsheetString), values)
            let raw = String(decoding: try XCTUnwrap(parts["xl/worksheets/sheet1.xml"]), as: UTF8.self)
            XCTAssertTrue(raw.contains("A&amp;B &lt;C&gt; &quot;quoted&quot; &apos;apostrophe&apos;"))
            XCTAssertEqual(try sheet.nodes(forXPath: "//*[local-name()='f']").count, 0)
            try OOXMLConsumer.relationships(parts)
        }
    }

    func testUnknownAttributesNamespaceSpoofingAndDeepXMLRejectWithoutOutput() async throws {
        for xml in [
            OOXMLFixtures.wordXML.replacingOccurrences(of: "<w:rPr>", with: "<w:rPr w:vanish=\"1\">"),
            OOXMLFixtures.wordXML.replacingOccurrences(of: "xmlns:w=\"\(OOXMLFixtures.w)\"", with: "xmlns:w=\"urn:unrecognized\""),
            OOXMLFixtures.wordXML.replacingOccurrences(of: "</w:body>", with: "</w:body><w:body><w:p><w:r><w:t>SECOND_BODY_CANARY</w:t></w:r></w:p></w:body>"),
            OOXMLFixtures.wordXML.replacingOccurrences(of: "<w:body>", with: "<w:body>DIRECT_TEXT_CANARY"),
            OOXMLFixtures.wordXML.replacingOccurrences(of: "<w:pgSz w:w=\"12240\" w:h=\"15840\"/>", with: "<w:pgSz w:w=\"12240\" w:h=\"15840\"/><w:pgSz w:w=\"10000\" w:h=\"10000\"/>")
        ] {
            var parts = OOXMLFixtures.wordParts(); parts[2].1 = Data(xml.utf8)
            try await rejected(OOXMLFixtures.zip(parts), "DOCXToPDF", .unsupportedContent)
        }
        var nested = OOXMLFixtures.wordParts()
        nested[2].1 = Data(("<w:document xmlns:w=\"\(OOXMLFixtures.w)\">" + String(repeating: "<w:p>", count: 50) + String(repeating: "</w:p>", count: 50) + "</w:document>").utf8)
        try await rejected(OOXMLFixtures.zip(nested), "DOCXToPDF", .resourceLimit)
    }

    func testAlternateRelationshipPrefixDoesNotConflateNumericSlideID() async throws {
        let parts = OOXMLFixtures.slideParts().map { element -> (String, Data) in
            let (name, data) = element
            guard name.hasSuffix(".xml") else { return (name, data) }
            let xml = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "xmlns:r=", with: "xmlns:links=")
                .replacingOccurrences(of: "r:id=", with: "links:id=").replacingOccurrences(of: "r:embed=", with: "links:embed=")
            return (name, Data(xml.utf8))
        }
        try await converted(OOXMLFixtures.zip(parts), "PPTXToPDF") { output in
            try OOXMLConsumer.pdf(output, tokens: ["T018_SLIDE_ONE", "T018_SLIDE_TWO"], pages: 2, width: 720, height: 540)
        }
    }

    func testEmbeddedImageDimensionsAreBoundedBeforeDecoding() async throws {
        var parts = OOXMLFixtures.wordParts()
        let index = try XCTUnwrap(parts.firstIndex { $0.0 == "word/media/image1.png" })
        parts[index].1 = OOXMLFixtures.makePNG(width: 4097, height: 1)
        try await rejected(OOXMLFixtures.zip(parts), "DOCXToPDF", .resourceLimit)
    }

    func testAmbiguousPDFTableColumnsRequireReviewAndNoOutput() async throws {
        for family in ["DOCX", "XLSX", "PPTX"] {
            try await rejected(OOXMLFixtures.pdf(table: true, ambiguous: true), "PDFTo" + family, .fidelityRequiresReview)
        }
    }

    func testContentTypeAndMainPartMustMatchDirection() async throws {
        var parts = OOXMLFixtures.wordParts()
        parts[0].1 = Data(String(decoding: parts[0].1, as: UTF8.self).replacingOccurrences(of: "wordprocessingml.document.main", with: "spreadsheetml.sheet.main").utf8)
        try await rejected(OOXMLFixtures.zip(parts), "DOCXToPDF", .unsupportedFormat)
    }

    func testCancellationBeforeWorkerTransferLeavesNoStage() async throws {
        try await withFiles(OOXMLFixtures.docx(), "DOCXToPDF") { files, client, request in
            let work = Task { @MainActor in
                withUnsafeCurrentTask { $0?.cancel() }
                return try await client.qualify(request, sources: [files.source], stages: [files.stage])
            }
            do { _ = try await work.value; XCTFail("Cancelled probe succeeded") }
            catch let error as OperationError { XCTAssertEqual(error.code, .cancelled) }
            XCTAssertTrue(try files.read(files.stage).isEmpty)
            XCTAssertTrue(client.foundationDrained)
        }
    }

    // Required positive gates. Retain every assertion across native runs; a
    // refusal or missing independent-consumer receipt cannot qualify a format.
    func testRequiredPDFImageExportGateForDOCXAndPPTX() async throws {
        for family in ["DOCX", "PPTX"] {
            try await converted(OOXMLFixtures.pdf(image: true), "PDFTo" + family) { output in
                let parts = try OOXMLConsumer.parts(output)
                XCTAssertTrue(parts.keys.contains { $0.contains("media/") })
                let media = parts.filter { $0.key.contains("media/") }
                XCTAssertEqual(media.count, 1, "One actual source image, never a page bitmap")
                let pixels = try OOXMLConsumer.imagePixels(XCTUnwrap(media.values.first))
                let reference = try OOXMLConsumer.imagePixels(OOXMLFixtures.png)
                XCTAssertEqual(pixels.width, 4); XCTAssertEqual(pixels.height, 4)
                XCTAssertEqual(pixels.rgba, reference.rgba, "Decoded source image pixels and alpha must survive")
                let path = family == "DOCX" ? "word/document.xml" : "ppt/slides/slide1.xml"
                let xml = try OOXMLConsumer.xml(parts, path)
                XCTAssertTrue(xml.rootElement()?.stringValue?.contains("T018_PARAGRAPH") == true)
                XCTAssertEqual(try xml.nodes(forXPath: "//*[local-name()='blip' and @*[local-name()='embed']]").count, 1)
                if family == "PPTX" {
                    XCTAssertGreaterThan(try xml.nodes(forXPath: "//*[local-name()='sp']/*[local-name()='txBody']").count, 0)
                    XCTAssertEqual(try xml.nodes(forXPath: "//*[local-name()='pic']/*[local-name()='spPr']/*[local-name()='xfrm']/*[local-name()='ext' and @cx='914400' and @cy='914400']").count, 1)
                }
                try OOXMLConsumer.review(parts)
                try OOXMLConsumer.relationships(parts)
            }
        }
    }

    func testRequiredPDFBasicStyleExportGate() async throws {
        try await converted(OOXMLFixtures.pdf(bold: true), "PDFToDOCX") { output in
            let xml = try OOXMLConsumer.xml(OOXMLConsumer.parts(output), "word/document.xml")
            XCTAssertGreaterThan(try xml.nodes(forXPath: "//*[local-name()='rPr']/*[local-name()='b']").count, 0)
            XCTAssertGreaterThan(try xml.nodes(forXPath: "//*[local-name()='rPr']/*[local-name()='sz' and @*[local-name()='val']='28']").count, 0)
        }
        try await converted(OOXMLFixtures.pdf(), "PDFToDOCX") { output in
            let xml = try OOXMLConsumer.xml(OOXMLConsumer.parts(output), "word/document.xml")
            XCTAssertEqual(try xml.nodes(forXPath: "//*[local-name()='rPr']/*[local-name()='b']").count, 0)
        }
    }

    func testPDFImageSoftMaskPreservesActualAlphaAndEditableText() async throws {
        let png = OOXMLFixtures.makePNG(width: 4, height: 4, alpha: 0.5)
        for family in ["DOCX", "PPTX"] {
            try await converted(OOXMLFixtures.pdf(image: true, imageAlpha: true), "PDFTo" + family) { output in
                let parts = try OOXMLConsumer.parts(output), images = parts.filter { $0.key.contains("media/") }
                XCTAssertEqual(images.count, 1)
                let actual = try OOXMLConsumer.imagePixels(XCTUnwrap(images.values.first))
                XCTAssertEqual(actual.rgba, try OOXMLConsumer.imagePixels(png).rgba)
                XCTAssertTrue(actual.rgba.enumerated().contains { $0.offset % 4 == 3 && $0.element > 0 && $0.element < 255 })
                let path = family == "DOCX" ? "word/document.xml" : "ppt/slides/slide1.xml"
                XCTAssertTrue(try OOXMLConsumer.xml(parts, path).rootElement()?.stringValue?.contains("T018_PARAGRAPH") == true)
                try OOXMLConsumer.review(parts)
            }
        }
    }

    func testRequiredPDFUnicodeRTLAndCJKExportGate() async throws {
        for family in ["DOCX", "XLSX", "PPTX"] {
            try await converted(OOXMLFixtures.pdf(unicode: true), "PDFTo" + family,
                expected: ["expectedText": ["T018_UNICODE", "Café", "ffi", "العربية", "中文"]]) { output in
                let parts = try OOXMLConsumer.parts(output)
                let path = family == "DOCX" ? "word/document.xml" : (family == "XLSX" ? "xl/worksheets/sheet1.xml" : "ppt/slides/slide1.xml")
                let text = try OOXMLConsumer.xml(parts, path).rootElement()?.stringValue ?? ""
                XCTAssertTrue(text.contains("中文")); XCTAssertTrue(text.contains("العربية")); XCTAssertTrue(text.contains("Café"))
                XCTAssertTrue(text.contains("ffi"))
                try OOXMLConsumer.review(parts)
            }
        }
    }

    func testRequiredPDFVectorAndTransparencyExportGate() async throws {
        let source = try OOXMLFixtures.pdf(vector: true)
        let sourceColor = try OOXMLConsumer.pdfPixels(source, rect: CGRect(x: 60, y: 520, width: 8, height: 8))
        try await converted(source, "PDFToPPTX") { output in
            let parts = try OOXMLConsumer.parts(output), slide = try OOXMLConsumer.xml(parts, "ppt/slides/slide1.xml")
            let editableShapes = try slide.nodes(forXPath: "//*[local-name()='sp' and not(*[local-name()='txBody'])]")
            XCTAssertTrue(!editableShapes.isEmpty || parts.keys.contains { $0.contains("media/") }, "Vector content needs actual shape reconstruction or disclosed raster assets")
            let colors = try slide.nodes(forXPath: "//*[local-name()='sp' and not(*[local-name()='txBody'])]/*[local-name()='spPr']/*[local-name()='solidFill']/*[local-name()='srgbClr']")
            XCTAssertEqual(colors.count, 1)
            let color = try XCTUnwrap(colors.first as? XMLElement)
            XCTAssertEqual(try color.nodes(forXPath: "*[local-name()='alpha' and @val='50000']").count, 1)
            let value = try XCTUnwrap(color.attribute(forName: "val")?.stringValue)
            let rendered = try OOXMLConsumer.sRGBOverWhite(value, alpha: 0.5)
            // The PDF's ICC-based red need not have raw sRGB components FF0000.
            // Compare native source appearance, allowing only 8-bit rounding.
            for (actual, reference) in zip(rendered, sourceColor.prefix(4)) {
                XCTAssertLessThanOrEqual(abs(Int(actual) - Int(reference)), 1)
            }
            XCTAssertEqual(try slide.nodes(forXPath: "//*[local-name()='sp' and not(*[local-name()='txBody'])]/*[local-name()='spPr']/*[local-name()='xfrm']/*[local-name()='off' and @x='457200' and @y='2794000']").count, 1)
            XCTAssertEqual(try slide.nodes(forXPath: "//*[local-name()='sp' and not(*[local-name()='txBody'])]/*[local-name()='spPr']/*[local-name()='xfrm']/*[local-name()='ext' and @cx='914400' and @cy='914400']").count, 1)
            XCTAssertTrue(slide.rootElement()?.stringValue?.contains("T018_PARAGRAPH") == true)
            try OOXMLConsumer.review(parts)
        }
    }

    func testRenderingIntentAdmissionIsExplicitAndUnknownIntentRefuses() async throws {
        let text = "BT /F1 14 Tf 1 0 0 1 36 740 Tm (T018_INTENT) Tj ET"
        for intent in ["RelativeColorimetric", "Perceptual"] {
            try await converted(OOXMLFixtures.rawPDF("/\(intent) ri " + text), "PDFToPPTX",
                expected: ["expectedText": ["T018_INTENT"]]) { output in
                try OOXMLConsumer.review(OOXMLConsumer.parts(output))
            }
        }
        for intent in ["UnknownIntent", "Saturation", "AbsoluteColorimetric"] {
            try await rejected(OOXMLFixtures.rawPDF("/\(intent) ri " + text), "PDFToPPTX", .fidelityRequiresReview)
        }
    }

    func testPDFCharacterAndWordSpacingUseNativeGeometryWithoutLosingTableTokens() async throws {
        // Material spacing and Core Text's small, nonzero spacing must both
        // reach reconstruction. Neither fixture permits an epsilon-to-zero fix.
        var nativeWidths: [CGFloat] = [], outputWidths: [CGFloat] = []
        for spacing in ["-0.0002", "1.5"] {
            let stream = """
            BT /F1 14 Tf \(spacing) Tc 2 Tw 1 0 0 1 36 740 Tm (T018_SPACED WORDS) Tj ET
            BT /F1 14 Tf 0 Tc 0 Tw 1 0 0 1 36 680 Tm (Item) Tj ET
            BT /F1 14 Tf 1 0 0 1 280 680 Tm (Quantity) Tj ET
            BT /F1 14 Tf 1 0 0 1 36 650 Tm (Apple) Tj ET
            BT /F1 14 Tf 1 0 0 1 280 650 Tm (7) Tj ET
            """
            let source = OOXMLFixtures.rawPDF(stream)
            let native = try XCTUnwrap(PDFDocument(data: source)?.page(at: 0))
            let firstLine = try XCTUnwrap(native.selection(for: NSRange(location: 0, length: native.numberOfCharacters))?.selectionsByLine().first { $0.string?.contains("T018_SPACED WORDS") == true })
            // The source's measured line width, including spacing, determines
            // the positioned PPTX text box; it is not recomputed from a font.
            let width = firstLine.bounds(for: native).width
            XCTAssertGreaterThan(width, 100)
            nativeWidths.append(width)
            for family in ["DOCX", "XLSX", "PPTX"] {
                try await converted(source, "PDFTo" + family,
                    expected: ["expectedText": ["T018_SPACED WORDS", "Item", "Quantity", "Apple", "7"]]) { output in
                    let parts = try OOXMLConsumer.parts(output)
                    if family == "DOCX" {
                        let xml = try OOXMLConsumer.xml(parts, "word/document.xml")
                        XCTAssertEqual(try xml.nodes(forXPath: "//*[local-name()='tbl']").count, 1)
                        XCTAssertEqual(try xml.nodes(forXPath: "//*[local-name()='tr']").count, 2)
                        XCTAssertTrue(xml.rootElement()?.stringValue?.contains("T018_SPACED WORDS") == true)
                    } else if family == "XLSX" {
                        let xml = try OOXMLConsumer.xml(parts, "xl/worksheets/sheet1.xml")
                        XCTAssertEqual(try OOXMLConsumer.cell(xml, "A1"), "T018_SPACED WORDS")
                        XCTAssertEqual(try OOXMLConsumer.cell(xml, "A2"), "Item")
                        XCTAssertEqual(try OOXMLConsumer.cell(xml, "B3"), "7")
                        XCTAssertEqual(try xml.nodes(forXPath: "//*[local-name()='f']").count, 0)
                    } else {
                        let xml = try OOXMLConsumer.xml(parts, "ppt/slides/slide1.xml")
                        let extent = try XCTUnwrap(xml.nodes(forXPath: "//*[local-name()='sp' and .//*[local-name()='t' and text()='T018_SPACED WORDS']]/*[local-name()='spPr']/*[local-name()='xfrm']/*[local-name()='ext']/@cx").first?.stringValue)
                        outputWidths.append(CGFloat(try XCTUnwrap(Double(extent))) / 12700)
                    }
                    try OOXMLConsumer.review(parts)
                }
            }
        }
        XCTAssertEqual(outputWidths.count, 2)
        XCTAssertGreaterThan(nativeWidths[1] - nativeWidths[0], 15)
        XCTAssertEqual(outputWidths[1] - outputWidths[0], nativeWidths[1] - nativeWidths[0], accuracy: 0.1,
            "Changing real spacing must change positioned output geometry by the native measured amount")
    }

    func testPDFActualTextLigatureAndCJKReplacementRetainLogicalTextInEveryFamily() async throws {
        // Explicit Widths describe the painted glyphs. ActualText supplies the
        // semantic text, including a two-code-unit replacement for one glyph.
        let font = "/F2 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica /FirstChar 65 /LastChar 65 /Widths [667] /FontDescriptor << /Type /FontDescriptor /FontName /Helvetica /Ascent 718 /Descent -207 >> >>"
        let source = OOXMLFixtures.rawPDF("""
        BT /F1 14 Tf 1 0 0 1 36 740 Tm (T018_ACTUAL) Tj ET
        /Span << /ActualText (fi) >> BDC BT /F2 14 Tf 1 0 0 1 36 700 Tm (A) Tj ET EMC
        /Span << /ActualText <FEFF6587> >> BDC BT /F2 14 Tf 1 0 0 1 36 660 Tm (A) Tj ET EMC
        /Span << /ActualText <FEFF00650301> >> BDC BT /F2 14 Tf 1 0 0 1 36 620 Tm (A) Tj ET EMC
        """, fonts: font)
        for family in ["DOCX", "XLSX", "PPTX"] {
            try await converted(source, "PDFTo" + family, expected: ["expectedText": ["T018_ACTUAL", "fi", "文"]]) { output in
                let parts = try OOXMLConsumer.parts(output)
                let path = family == "DOCX" ? "word/document.xml" : (family == "XLSX" ? "xl/worksheets/sheet1.xml" : "ppt/slides/slide1.xml")
                let xml = try OOXMLConsumer.xml(parts, path)
                XCTAssertTrue(xml.rootElement()?.stringValue?.contains("fi") == true)
                XCTAssertTrue(xml.rootElement()?.stringValue?.contains("文") == true)
                let strings = try xml.nodes(forXPath: "//*[local-name()='t']").compactMap(\.stringValue)
                XCTAssertTrue(strings.contains { $0.unicodeScalars.map(\.value) == [0x65, 0x301] }, "Combining replacement codepoints must survive without normalization")
                if family == "XLSX" {
                    XCTAssertEqual(try OOXMLConsumer.cell(xml, "A2"), "fi")
                    XCTAssertEqual(try OOXMLConsumer.cell(xml, "A3"), "文")
                    XCTAssertEqual(try OOXMLConsumer.cell(xml, "A4")?.unicodeScalars.map(\.value), [0x65, 0x301])
                }
                try OOXMLConsumer.review(parts)
            }
        }
    }

    func testPDFActualTextWideMetricsCannotConsumeOrdinaryShowInEitherPaintOrder() async throws {
        for width in [2000, 6000] {
            let marked = "/Span << /ActualText (fi) >> BDC BT /F2 14 Tf 1 0 0 1 36 700 Tm (A) Tj ET EMC"
            // B is entirely inside A's valid, deliberately wide declared
            // advance box. It belongs to a separate ordinary source show.
            let ordinary = "BT /F1 14 Tf 1 0 0 1 46 700 Tm (B) Tj ET"
            for shows in [[marked, ordinary], [ordinary, marked]] {
                let source = OOXMLFixtures.rawPDF(shows.joined(separator: "\n"), fonts: OOXMLFixtures.ownershipFont(width: width))
                for family in ["DOCX", "XLSX", "PPTX"] {
                    try await rejected(source, "PDFTo" + family, .fidelityRequiresReview)
                }
            }
        }
    }

    func testPDFActualTextSeparatedOrdinaryShowsRetainBothTokensInAllFamilies() async throws {
        // Both header and B use the existing standard Helvetica resource with
        // neither Widths nor FontDescriptor. A blanket ordinary-text refusal
        // cannot satisfy this positive control.
        let source = OOXMLFixtures.rawPDF("""
        BT /F1 14 Tf 1 0 0 1 36 740 Tm (Header) Tj ET
        /Span << /ActualText (fi) >> BDC BT /F2 14 Tf 1 0 0 1 36 700 Tm (A) Tj ET EMC
        BT /F1 14 Tf 1 0 0 1 46 660 Tm (B) Tj ET
        """, fonts: OOXMLFixtures.ownershipFont(width: 6000))
        for family in ["DOCX", "XLSX", "PPTX"] {
            try await converted(source, "PDFTo" + family, expected: ["expectedText": ["Header", "fi", "B"]]) { output in
                try assertOwnedActualTextOutput(output, family: family)
            }
        }
    }

    func testPDFActualTextOwnershipTracksSuccessiveTjAndTJAdvances() async throws {
        // WW starts outside the marked box. B enters it only after BOTH the
        // preceding Tj advance and the leading TJ adjustment have been applied.
        // No new Tm occurs between those shows.
        let marked = "/Span << /ActualText (fi) >> BDC BT /F2 14 Tf 1 0 0 1 50 700 Tm (A) Tj ET EMC"
        let ordinary = "BT /F1 14 Tf 1 0 0 1 10 700 Tm (WW) Tj [-1200 (B)] TJ ET"
        for shows in [[marked, ordinary], [ordinary, marked]] {
            let source = OOXMLFixtures.rawPDF(shows.joined(separator: "\n"), fonts: OOXMLFixtures.ownershipFont(width: 2000))
            for family in ["DOCX", "XLSX", "PPTX"] {
                try await rejected(source, "PDFTo" + family, .fidelityRequiresReview)
            }
        }
        let separated = OOXMLFixtures.rawPDF("""
        BT /F1 14 Tf 1 0 0 1 36 740 Tm (Header) Tj ET
        \(marked)
        BT /F1 14 Tf 1 0 0 1 10 660 Tm (WW) Tj [-1200 (B)] TJ ET
        """, fonts: OOXMLFixtures.ownershipFont(width: 2000))
        for family in ["DOCX", "XLSX", "PPTX"] {
            try await converted(separated, "PDFTo" + family, expected: ["expectedText": ["Header", "fi", "WW", "B"]]) { output in
                try assertOwnedActualTextOutput(output, family: family)
            }
        }
    }

    func testPDFActualTextOwnershipRestoresQStateBeforeFollowingOrdinaryShow() async throws {
        let source = OOXMLFixtures.rawPDF("""
        /Span << /ActualText (fi) >> BDC BT /F2 14 Tf 1 0 0 1 36 700 Tm (A) Tj ET EMC
        q 1 0 0 1 300 0 cm BT /F1 14 Tf 1 0 0 1 20 660 Tm (C) Tj ET Q
        BT /F1 14 Tf 1 0 0 1 46 700 Tm (B) Tj ET
        """, fonts: OOXMLFixtures.ownershipFont(width: 6000))
        for family in ["DOCX", "XLSX", "PPTX"] {
            try await rejected(source, "PDFTo" + family, .fidelityRequiresReview)
        }
        let separated = OOXMLFixtures.rawPDF("""
        BT /F1 14 Tf 1 0 0 1 36 740 Tm (Header) Tj ET
        /Span << /ActualText (fi) >> BDC BT /F2 14 Tf 1 0 0 1 36 700 Tm (A) Tj ET EMC
        q 1 0 0 1 300 0 cm BT /F1 14 Tf 1 0 0 1 20 620 Tm (C) Tj ET Q
        BT /F1 14 Tf 1 0 0 1 46 660 Tm (B) Tj ET
        """, fonts: OOXMLFixtures.ownershipFont(width: 6000))
        for family in ["DOCX", "XLSX", "PPTX"] {
            try await converted(separated, "PDFTo" + family, expected: ["expectedText": ["Header", "fi", "B", "C"]]) { output in
                try assertOwnedActualTextOutput(output, family: family)
            }
        }
    }

    func testPDFActualTextOwnershipAlsoRejectsAnotherMarkedShowInsideWideMetrics() async throws {
        let wide = "/Span << /ActualText (fi) >> BDC BT /F2 14 Tf 1 0 0 1 36 700 Tm (A) Tj ET EMC"
        let other = "/Span << /ActualText (fl) >> BDC BT /F3 14 Tf 1 0 0 1 46 700 Tm (B) Tj ET EMC"
        let fonts = OOXMLFixtures.ownershipFont(width: 6000) + " " + OOXMLFixtures.ownershipFont(width: 667, name: "F3", code: 66)
        for shows in [[wide, other], [other, wide]] {
            let source = OOXMLFixtures.rawPDF(shows.joined(separator: "\n"), fonts: fonts)
            for family in ["DOCX", "XLSX", "PPTX"] {
                try await rejected(source, "PDFTo" + family, .fidelityRequiresReview)
            }
        }
    }

    func testPDFActualTextUnboundedOtherFontCannotBeAssumedToHaveNoOverlap() async throws {
        // PDFKit can interpret this encoding dictionary, but a bounded source
        // ownership model cannot invent advances for a font with omitted
        // metrics and a custom Encoding. It must fail closed with ActualText.
        let font = "/F3 << /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding << /Type /Encoding /BaseEncoding /WinAnsiEncoding /Differences [66 /B] >> >>"
        let source = OOXMLFixtures.rawPDF("""
        /Span << /ActualText (fi) >> BDC BT /F2 14 Tf 1 0 0 1 36 700 Tm (A) Tj ET EMC
        BT /F3 14 Tf 1 0 0 1 46 700 Tm (B) Tj (B) Tj ET
        """, fonts: OOXMLFixtures.ownershipFont(width: 6000) + " " + font)
        for family in ["DOCX", "XLSX", "PPTX"] {
            try await rejected(source, "PDFTo" + family, .fidelityRequiresReview)
        }
    }

    private func assertOwnedActualTextOutput(_ output: Data, family: String) throws {
        let parts = try OOXMLConsumer.parts(output)
        let path = family == "DOCX" ? "word/document.xml" : (family == "XLSX" ? "xl/worksheets/sheet1.xml" : "ppt/slides/slide1.xml")
        let xml = try OOXMLConsumer.xml(parts, path)
        let text = try xml.nodes(forXPath: "//*[local-name()='t']").compactMap(\.stringValue).joined()
        XCTAssertTrue(text.contains("Header"))
        XCTAssertEqual(text.components(separatedBy: "fi").count - 1, 1)
        XCTAssertEqual(text.unicodeScalars.filter { $0.value == 66 }.count, 1, "The ordinary B show must survive exactly once")
        XCTAssertFalse(text.contains("A"), "Only the marked glyph's semantic replacement is allowed")
        let replacement = try XCTUnwrap(text.range(of: "fi")), ordinary = try XCTUnwrap(text.range(of: "B"))
        XCTAssertLessThan(replacement.lowerBound, ordinary.lowerBound)
        try OOXMLConsumer.review(parts)
        try OOXMLConsumer.relationships(parts)
    }

    func testPDFActualTextDoesNotAuthorizeHiddenClippedOrUnknownMarkedContent() async throws {
        let text = "BT /F1 14 Tf 1 0 0 1 36 740 Tm (T018_MARKED) Tj ET"
        for stream in [
            "/OC << /ActualText (visible) >> BDC " + text + " EMC",
            "/Span << /ActualText (visible) /MCID 0 >> BDC " + text + " EMC",
            "/Span << /ActualText (visible) >> BDC " + text.replacingOccurrences(of: "Tf", with: "Tf 3 Tr") + " EMC",
            "/Span << /ActualText (visible) >> BDC 0 0 612 792 re W n " + text + " EMC"
        ] {
            try await rejected(OOXMLFixtures.rawPDF(stream), "PDFToDOCX", .fidelityRequiresReview)
        }
        for stream in [
            "EMC " + text,
            "/Span << /ActualText (visible) >> BDC BT ET",
            "/Span << /ActualText 7 >> BDC " + text + " EMC",
            "/Span << /ActualText (visible) >> BDC /Span << /ActualText (nested) >> BDC " + text + " EMC EMC"
        ] {
            try await rejected(OOXMLFixtures.rawPDF(stream), "PDFToDOCX", .unsupportedContent)
        }
    }

    func testPDFUnicodeRTLAndCJKReachXLSXIndependently() async throws {
        try await unicodeExport("XLSX")
    }

    func testPDFUnicodeRTLAndCJKReachPPTXIndependently() async throws {
        try await unicodeExport("PPTX")
    }

    private func unicodeExport(_ family: String) async throws {
        // A DOCX refusal in the existing all-family gate must not prevent these
        // later required families from being exercised by their own selectors.
        let source = try OOXMLFixtures.pdf(unicode: true)
        let native = try XCTUnwrap(PDFDocument(data: source)?.page(at: 0)?.attributedString)
        var fonts: [NSFont] = []
        native.enumerateAttribute(.font, in: NSRange(location: 0, length: native.length)) { value, _, _ in
            if let font = value as? NSFont { fonts.append(font) }
        }
        XCTAssertGreaterThanOrEqual(Set(fonts.map(\.fontName)).count, 3, "Inspect the actual native Latin, Arabic and CJK font runs")
        for font in fonts { XCTAssertEqual(font.pointSize, 14, accuracy: 0.01) }
        try await converted(source, "PDFTo" + family,
            expected: ["expectedText": ["T018_UNICODE", "Café", "ffi", "العربية", "中文"]]) { output in
            let parts = try OOXMLConsumer.parts(output)
            let path = family == "XLSX" ? "xl/worksheets/sheet1.xml" : "ppt/slides/slide1.xml"
            let xml = try OOXMLConsumer.xml(parts, path)
            for token in ["Café", "ffi", "العربية", "中文"] {
                XCTAssertTrue(xml.rootElement()?.stringValue?.contains(token) == true)
            }
            let fontPath = family == "XLSX" ? "//*[local-name()='rFont']/@val" : "//*[local-name()='rPr']/*[local-name()='latin']/@typeface"
            let emittedFonts = Set(try xml.nodes(forXPath: fontPath).compactMap(\.stringValue))
            for font in fonts {
                // Only the standard six-uppercase-letter PDF subset tag is
                // removed. The native typeface itself must survive unchanged.
                let name = font.fontName.replacingOccurrences(of: "^[A-Z]{6}\\+", with: "", options: .regularExpression)
                XCTAssertTrue(emittedFonts.contains(name), "Missing actual native font \(font.fontName)")
            }
            let sizePath = family == "XLSX" ? "//*[local-name()='rPr']/*[local-name()='sz']/@val" : "//*[local-name()='rPr']/@sz"
            let sizes = try xml.nodes(forXPath: sizePath).map { node in
                let value = try XCTUnwrap(node.stringValue)
                return try XCTUnwrap(Double(value))
            }
            XCTAssertFalse(sizes.isEmpty)
            XCTAssertTrue(sizes.allSatisfy { $0 == (family == "XLSX" ? 14 : 1400) }, "Preserve actual native 14-point Unicode run sizes")
            try OOXMLConsumer.review(parts)
        }
    }

    func testVisibleRenderingModeZeroDoesNotAuthorizeHiddenTextClippingOrMalformedOperands() async throws {
        let visible = "BT /F1 14 Tf 1 0 0 1 36 740 Tm 0 Tr (T018_VISIBLE) Tj ET"
        for family in ["DOCX", "XLSX", "PPTX"] {
            try await converted(OOXMLFixtures.rawPDF(visible), "PDFTo" + family, expected: ["expectedText": ["T018_VISIBLE"]]) { output in
                let parts = try OOXMLConsumer.parts(output)
                let path = family == "DOCX" ? "word/document.xml" : (family == "XLSX" ? "xl/worksheets/sheet1.xml" : "ppt/slides/slide1.xml")
                XCTAssertTrue(try OOXMLConsumer.xml(parts, path).rootElement()?.stringValue?.contains("T018_VISIBLE") == true)
            }
            for stream in [visible.replacingOccurrences(of: "0 Tr", with: "3 Tr"), "0 0 612 792 re W n " + visible,
                           "0 0 612 792 re W* n " + visible, "1 0 0 1 0 0 unsupportedOperator " + visible] {
                try await rejected(OOXMLFixtures.rawPDF(stream), "PDFTo" + family, .fidelityRequiresReview)
            }
            for stream in [visible.replacingOccurrences(of: "0 Tr", with: "0 0 Tr"),
                           visible.replacingOccurrences(of: "0 Tr", with: "(zero) Tr"), "Q " + visible, "q " + visible,
                           visible.replacingOccurrences(of: "BT", with: "BT BT"), visible + " 1"] {
                try await rejected(OOXMLFixtures.rawPDF(stream), "PDFTo" + family, .unsupportedContent)
            }
        }
    }

    func testPDFPropertiesThatCannotBePreservedStillRefuseWithoutOutput() async throws {
        let visible = "BT /F1 14 Tf 1 0 0 1 36 740 Tm (T018_VISIBLE) Tj ET"
        for family in ["DOCX", "XLSX", "PPTX"] {
            for catalog in ["/AcroForm << /Fields [] >>", "/Metadata 7 0 R", "/OCProperties << >>"] {
                try await rejected(OOXMLFixtures.rawPDF(visible, catalog: catalog), "PDFTo" + family, .fidelityRequiresReview)
            }
            let resources = "/ExtGState << /transparent << /Type /ExtGState /ca 0.5 /CA 0.5 >> >>"
            try await rejected(OOXMLFixtures.rawPDF("/transparent gs " + visible, resources: resources), "PDFTo" + family, .fidelityRequiresReview)
            try await rejected(OOXMLFixtures.rawPDF(visible, catalog: "/OpenAction << /S /JavaScript /JS (app.alert\\(1\\)) >>"), "PDFTo" + family, .unsupportedContent)
        }
    }

    func testPDFColorSpaceSelectionResetsFillAndPreservesColoredControl() async throws {
        let text = "BT /F1 14 Tf 1 0 0 1 36 740 Tm 0 Tr (T018_COLORSPACE) Tj ET\n"
        for selection in ["/DeviceGray cs", "/DeviceRGB cs"] {
            let source = OOXMLFixtures.rawPDF(text + "1 0 0 rg \(selection) 36 500 72 72 re f\n1 0 0 rg 144 500 72 72 re f")
            let black = try OOXMLConsumer.pdfPixels(source, rect: CGRect(x: 60, y: 520, width: 8, height: 8))
            let red = try OOXMLConsumer.pdfPixels(source, rect: CGRect(x: 168, y: 520, width: 8, height: 8))
            XCTAssertEqual(Array(black.prefix(4)), [0, 0, 0, 255])
            XCTAssertEqual(Array(red.prefix(4)), [255, 0, 0, 255])
            try await converted(source, "PDFToPPTX", expected: ["expectedText": ["T018_COLORSPACE"]]) { output in
                let parts = try OOXMLConsumer.parts(output), slide = try OOXMLConsumer.xml(parts, "ppt/slides/slide1.xml")
                let shapes = try slide.nodes(forXPath: "//*[local-name()='sp' and not(*[local-name()='txBody'])]")
                XCTAssertEqual(shapes.count, 2)
                let colors = try shapes.map { shape in
                    try XCTUnwrap(shape.nodes(forXPath: "./*[local-name()='spPr']/*[local-name()='solidFill']/*[local-name()='srgbClr']/@val").first?.stringValue)
                }
                XCTAssertEqual(colors, ["000000", "FF0000"], "cs resets the current color; explicit rg still paints red")
                // Match independent CGPDF-rendered pixels to serialized colors.
                XCTAssertEqual(colors[0], black.prefix(3).map { String(format: "%02X", $0) }.joined())
                XCTAssertEqual(colors[1], red.prefix(3).map { String(format: "%02X", $0) }.joined())
                try OOXMLConsumer.review(parts)
            }
        }
    }

    func testPDFJPEGDeclaredICCProfileMatchesIndependentRenderedColors() async throws {
        let jpeg = try OOXMLFixtures.multicolorJPEG()
        let profile = try XCTUnwrap(CGColorSpace(name: CGColorSpace.adobeRGB1998))
        let icc = try XCTUnwrap(profile.copyICCData()) as Data
        attachEvidence(icc, name: "T018-JPEG-PDF-declared-adobeRGB.icc")
        attachEvidence(jpeg, name: "T018-JPEG-sRGB-source.jpg")
        let rect = CGRect(x: 36, y: 500, width: 32, height: 16)
        let declared = OOXMLFixtures.jpegPDF(jpeg, profile: icc)
        let device = OOXMLFixtures.jpegPDF(jpeg)
        let reference = try OOXMLConsumer.pdfPixels(declared, rect: rect)
        let control = try OOXMLConsumer.pdfPixels(device, rect: rect)
        XCTAssertGreaterThan(zip(reference, control).map { abs(Int($0) - Int($1)) }.max() ?? 0, 8,
            "The real ICC fixture must change appearance relative to DeviceRGB")
        for (source, expected) in [(declared, reference), (device, control)] {
            try await converted(source, "PDFToPPTX", expected: ["expectedText": ["T018_JPEG"]]) { output in
                let parts = try OOXMLConsumer.parts(output), images = parts.filter { $0.key.hasPrefix("ppt/media/") }
                XCTAssertEqual(images.count, 1)
                let actual = try OOXMLConsumer.imagePixels(XCTUnwrap(images.values.first))
                XCTAssertEqual(actual.width, 32); XCTAssertEqual(actual.height, 16)
                XCTAssertEqual(actual.rgba.count, expected.count)
                // Lossless PNG after JPEG decoding: allow only color-transform
                // rounding between independent native rendering paths.
                XCTAssertLessThanOrEqual(zip(actual.rgba, expected).map { abs(Int($0) - Int($1)) }.max() ?? 255, 3)
                XCTAssertTrue(try OOXMLConsumer.xml(parts, "ppt/slides/slide1.xml").rootElement()?.stringValue?.contains("T018_JPEG") == true)
                try OOXMLConsumer.review(parts)
            }
        }
    }

    func testPDFJPEGIncompatibleComponentsAndDecodeInterpretationsRefuse() async throws {
        let jpeg = try OOXMLFixtures.multicolorJPEG()
        for source in [
            OOXMLFixtures.jpegPDF(jpeg, colorSpace: "/DeviceCMYK"),
            OOXMLFixtures.jpegPDF(jpeg, colorSpace: "/DeviceGray"),
            OOXMLFixtures.jpegPDF(jpeg, imageOptions: "/Decode [1 0 1 0 1 0]"),
            OOXMLFixtures.jpegPDF(jpeg, imageOptions: "/Decode [0 1]"),
            OOXMLFixtures.jpegPDF(jpeg, imageOptions: "/DecodeParms << /ColorTransform 0 >>")
        ] {
            try await rejected(source, "PDFToPPTX", .fidelityRequiresReview)
        }
    }

    func testPDFLateRenderingIntentAndQRestoreUseIntentSensitiveICCColor() async throws {
        let profile = OOXMLFixtures.intentSensitiveICC()
        XCTAssertNotNil(CGColorSpace(iccData: profile as CFData))
        let text = "BT /F1 14 Tf 1 0 0 1 36 740 Tm (T018_LATE_INTENT) Tj ET\n"
        let source = OOXMLFixtures.rawPDF(text + """
        /CS1 cs 0.65 0.25 0.15 sc /Perceptual ri 36 500 32 16 re f
        q /RelativeColorimetric ri 100 500 32 16 re f Q
        164 500 32 16 re f
        """, resources: "/ColorSpace << /CS1 [/ICCBased 8 0 R] >>", extraObjects: [OOXMLFixtures.pdfStream(profile, "/N 3 /Alternate /DeviceRGB")])
        let references = try [40, 104, 168].map { x in
            try OOXMLConsumer.pdfPixels(source, rect: CGRect(x: CGFloat(x), y: 504, width: 4, height: 4))
        }
        XCTAssertEqual(references[0], references[2], "Q must restore the previous intent and raw fill components")
        XCTAssertGreaterThan(zip(references[0], references[1]).map { abs(Int($0) - Int($1)) }.max() ?? 0, 8,
            "This fixture must demonstrate an actual intent effect, not a default-black admission check")
        try await converted(source, "PDFToPPTX", expected: ["expectedText": ["T018_LATE_INTENT"]]) { output in
            let parts = try OOXMLConsumer.parts(output), slide = try OOXMLConsumer.xml(parts, "ppt/slides/slide1.xml")
            let colors = try slide.nodes(forXPath: "//*[local-name()='sp' and not(*[local-name()='txBody'])]/*[local-name()='spPr']/*[local-name()='solidFill']/*[local-name()='srgbClr']/@val")
            XCTAssertEqual(colors.count, 3)
            for (color, reference) in zip(colors, references) {
                let rendered = try OOXMLConsumer.sRGBOverWhite(XCTUnwrap(color.stringValue), alpha: 1)
                XCTAssertLessThanOrEqual(zip(rendered, reference.prefix(4)).map { abs(Int($0) - Int($1)) }.max() ?? 255, 1)
            }
            try OOXMLConsumer.review(parts)
        }
    }

    func testPDFImageIntentOverrideMaterializesActualICCColorsBeforePNGExport() async throws {
        let profile = OOXMLFixtures.intentSensitiveICC(), jpeg = try OOXMLFixtures.multicolorJPEG()
        let content = "/RelativeColorimetric ri BT /F1 14 Tf 1 0 0 1 36 740 Tm (T018_JPEG) Tj ET\nq 32 0 0 16 36 500 cm /Im1 Do Q"
        let inherited = OOXMLFixtures.jpegPDF(jpeg, profile: profile, contentOverride: content)
        let overridden = OOXMLFixtures.jpegPDF(jpeg, profile: profile, imageOptions: "/Intent /Perceptual", contentOverride: content)
        let rect = CGRect(x: 36, y: 500, width: 32, height: 16)
        let relative = try OOXMLConsumer.pdfPixels(inherited, rect: rect)
        let perceptual = try OOXMLConsumer.pdfPixels(overridden, rect: rect)
        XCTAssertGreaterThan(zip(relative, perceptual).map { abs(Int($0) - Int($1)) }.max() ?? 0, 8,
            "The source image's Intent override must measurably change native rendered color")
        for (source, reference) in [(inherited, relative), (overridden, perceptual)] {
            try await converted(source, "PDFToPPTX", expected: ["expectedText": ["T018_JPEG"]]) { output in
                let parts = try OOXMLConsumer.parts(output), images = parts.filter { $0.key.hasPrefix("ppt/media/") }
                XCTAssertEqual(images.count, 1)
                let actual = try OOXMLConsumer.imagePixels(XCTUnwrap(images.values.first))
                XCTAssertEqual(actual.rgba.count, reference.count)
                XCTAssertLessThanOrEqual(zip(actual.rgba, reference).map { abs(Int($0) - Int($1)) }.max() ?? 255, 3)
                try OOXMLConsumer.review(parts)
            }
        }
    }

    func testPDFMalformedRenderingIntentAndImageIntentCannotBecomeDefaultIntent() async throws {
        let text = "BT /F1 14 Tf 1 0 0 1 36 740 Tm (T018_BAD_INTENT) Tj ET"
        for operand in ["(Perceptual)", "7", "[/Perceptual]", "/Perceptual /RelativeColorimetric"] {
            try await rejected(OOXMLFixtures.rawPDF(operand + " ri " + text), "PDFToPPTX", .unsupportedContent)
        }
        let jpeg = try OOXMLFixtures.multicolorJPEG()
        for operand in ["(Perceptual)", "7", "[/Perceptual]", "null"] {
            try await rejected(OOXMLFixtures.jpegPDF(jpeg, imageOptions: "/Intent " + operand), "PDFToPPTX", .unsupportedContent)
        }
        for operand in ["/Saturation", "/AbsoluteColorimetric", "/UnknownIntent"] {
            try await rejected(OOXMLFixtures.jpegPDF(jpeg, imageOptions: "/Intent " + operand), "PDFToPPTX", .fidelityRequiresReview)
        }
    }

    private func converted(_ bytes: Data, _ direction: String, expected: [String: Any]? = nil, _ inspect: (Data) throws -> Void) async throws {
        try await withFiles(bytes, direction) { files, client, request in
            let reply = try await client.qualify(request, sources: [files.source], stages: [files.stage])
            XCTAssertNil(reply.error, "A refused required positive does not qualify \(direction)")
            let receipt = try XCTUnwrap(reply.observation?.stage)
            let output = try files.read(files.stage)
            XCTAssertEqual(receipt.byteCount, Int64(output.count))
            XCTAssertEqual(receipt.contentHash, OOXMLTestFiles.hash(output))
            XCTAssertFalse(reply.observation?.isMainThread ?? true)
            XCTAssertEqual(reply.observation?.closedHandleCount, 2)
            XCTAssertTrue(client.foundationDrained)
            let evidenceID = direction + "-" + files.root.lastPathComponent
            let suffix = direction.hasSuffix("DOCX") ? "docx" : direction.hasSuffix("XLSX") ? "xlsx" : direction.hasSuffix("PPTX") ? "pptx" : "pdf"
            attachEvidence(output, name: evidenceID + ".candidate." + suffix)
                let tokens: [String]
                if direction.contains("Sheet2") { tokens = ["T018_SELECTED", "9"] }
                else if direction == "DOCXToPDF" { tokens = ["T018_WORD", "Cell", "T018_AFTER_BREAK"] }
                else if direction == "XLSXToPDF" { tokens = ["T018_SHEET", "42", "Merged"] }
                else if direction == "PPTXToPDF" { tokens = ["T018_SLIDE_ONE", "T018_SLIDE_TWO"] }
                else { tokens = ["T018_PARAGRAPH"] }
                var oracle: [String: Any] = ["expectedOutcome": "accept", "expectedText": tokens]
                if direction.hasSuffix("ToPDF") {
                    let pages = direction == "DOCXToPDF" || direction == "PPTXToPDF" ? 2 : 1
                    let width = direction == "PPTXToPDF" ? 720 : 612, height = direction == "PPTXToPDF" ? 540 : 792
                    oracle["pageCount"] = pages
                    oracle["expectedProperties"] = ["geometryRepeats": true, "geometry": [["mediaBox": [0, 0, width, height], "cropBox": [0, 0, width, height], "rotation": 0]]]
                }
                if let expected { oracle.merge(expected) { _, value in value } }
                let oracleBytes = try JSONSerialization.data(withJSONObject: oracle, options: [.sortedKeys, .prettyPrinted])
                attachEvidence(oracleBytes, name: evidenceID + ".expected.json")
                if OOXMLTestFiles.retainForParent { try oracleBytes.write(to: files.root.appendingPathComponent("expected.json"), options: .withoutOverwriting) }
                var sourceOracle: [String: Any] = ["expectedOutcome": "accept", "expectedText": tokens]
                if direction == "DOCXToPDF" { sourceOracle["counts"] = ["tables": 1, "images": 1] }
                else if direction == "XLSXToPDF" { sourceOracle["expectedText"] = ["T018_SHEET", "SUM(40,2)", "Merged"]; sourceOracle["counts"] = ["sheets": 1] }
                else if direction.contains("Sheet2") { sourceOracle["expectedText"] = ["T018_SELECTED", "EXCLUDED"]; sourceOracle["counts"] = ["sheets": 2] }
                else if direction == "PPTXToPDF" { sourceOracle["counts"] = ["slides": 2] }
                else {
                    sourceOracle["pageCount"] = try XCTUnwrap(PDFDocument(data: bytes)).pageCount
                    if let text = expected?["expectedText"] { sourceOracle["expectedText"] = text }
                }
                let sourceOracleBytes = try JSONSerialization.data(withJSONObject: sourceOracle, options: [.sortedKeys, .prettyPrinted])
                attachEvidence(sourceOracleBytes, name: evidenceID + ".input-expected.json")
                if OOXMLTestFiles.retainForParent { try sourceOracleBytes.write(to: files.root.appendingPathComponent("input-expected.json"), options: .withoutOverwriting) }
                let capture: [String: Any] = ["direction": direction, "sourceSHA256": OOXMLTestFiles.hash(bytes), "candidateSHA256": receipt.contentHash,
                    "candidateByteCount": receipt.byteCount, "nativeOracles": "pending", "independentConsumers": "not run"]
                let captureBytes = try JSONSerialization.data(withJSONObject: capture, options: [.sortedKeys, .prettyPrinted])
                attachEvidence(captureBytes, name: evidenceID + ".capture.json")
                if OOXMLTestFiles.retainForParent { try captureBytes.write(to: files.root.appendingPathComponent("capture.json"), options: .withoutOverwriting) }
                if OOXMLTestFiles.retainForParent { print("T018_CAPTURE \(direction) SHA256=\(receipt.contentHash) ORACLES=pending ROOT=\(files.root.path)") }
            try inspect(output)
        }
    }

    private func attachEvidence(_ bytes: Data, name: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: "public.data")
        attachment.name = name; attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func rejected(_ bytes: Data, _ direction: String, _ code: OperationErrorCode) async throws {
        try await withFiles(bytes, direction) { files, client, request in
            let reply = try await client.qualify(request, sources: [files.source], stages: [files.stage])
            XCTAssertEqual(reply.error?.code, code, direction)
            XCTAssertNil(reply.observation?.stage)
            XCTAssertTrue(try files.read(files.stage).isEmpty)
            XCTAssertEqual(reply.observation?.closedHandleCount, 2)
            XCTAssertTrue(client.foundationDrained)
        }
    }

    private func withFiles(_ bytes: Data, _ direction: String,
                           _ body: @MainActor (OOXMLTestFiles, DocumentWorkerClient, DescriptorQualificationRequest) async throws -> Void) async throws {
        let files = try OOXMLTestFiles.create(bytes, direction: direction)
        let sourceSuffix = direction.hasPrefix("DOCX") ? "docx" : direction.hasPrefix("XLSX") ? "xlsx" : direction.hasPrefix("PPTX") ? "pptx" : "pdf"
        attachEvidence(bytes, name: direction + "-" + files.root.lastPathComponent + ".source." + sourceSuffix)
        if OOXMLTestFiles.retainForParent { print("T018_INPUT \(direction) SHA256=\(OOXMLTestFiles.hash(bytes)) ROOT=\(files.root.path)") }
        let client = DocumentWorkerClient()
        defer { client.close(); files.close() }
        // Baseline-compatible RED: without the proposed six enum cases the
        // current real descriptor path runs/refuses; all output assertions stay
        // in force. No missing symbol or fake successful converter is required.
        let checkpoint = DescriptorQualificationCheckpoint(rawValue: "ooxml" + direction) ?? .none
        let request = DescriptorQualificationRequest(transport: files.transport, checkpoint: checkpoint)
        do { try await body(files, client, request) }
        catch { XCTAssertEqual(try files.read(files.source), bytes); throw error }
        XCTAssertEqual(try files.read(files.source), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.root.appendingPathComponent("published").path))
    }
}

private nonisolated struct OOXMLTestFiles: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle, transport: WorkerTransportRequest
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static var retainForParent: Bool { ProcessInfo.processInfo.environment["LDUPDF_T018_RETAIN_FIXTURES"] == "1" }
    static func create(_ bytes: Data, direction: String) throws -> Self {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T018-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let suffix = direction.hasSuffix("DOCX") ? "docx" : (direction.hasSuffix("XLSX") ? "xlsx" : (direction.hasSuffix("PPTX") ? "pptx" : "pdf"))
        let input = root.appendingPathComponent("selected"), output = root.appendingPathComponent("candidate." + suffix)
        do {
            try bytes.write(to: input, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: input.path)
            let a = Darwin.open(input.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard a >= 0 else { throw OperationError(code: .verificationFailed) }
            let source = FileHandle(fileDescriptor: a, closeOnDealloc: true)
            let b = Darwin.open(output.path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard b >= 0 else { try source.close(); throw OperationError(code: .verificationFailed) }
            let stage = FileHandle(fileDescriptor: b, closeOnDealloc: true)
            do {
                let session = SessionID(rawValue: UUID()), revision = RevisionID(rawValue: UUID())
                let operation = OperationRequest(operationID: UUID(), sessionID: session, expectedRevisionID: revision,
                    command: .extractPages(range: OrderedPageRange(pageIDs: [PageID(rawValue: UUID())])), idempotencyKey: UUID())
                let hash = hash(bytes)
                let descriptor = WorkerSourceDescriptor(operationID: operation.operationID, sessionID: session,
                    revision: RevisionBinding(revisionID: revision, contentHash: hash),
                    identity: SourceIdentity(resourceIdentifier: try identity(a), contentHash: hash), byteCount: Int64(bytes.count))
                return Self(root: root, source: source, stage: stage, transport: WorkerTransportRequest(schemaVersion: 1,
                    operation: operation, sources: [descriptor], stage: WorkerStageDescriptor(stageID: UUID(), resourceIdentifier: try identity(b), byteLimit: WorkerTransportCodec.maximumStageBytes)))
            } catch { try? source.close(); try? stage.close(); throw error }
        } catch { try? FileManager.default.removeItem(at: root); throw error }
    }
    static func identity(_ fd: Int32) throws -> Data {
        var s = stat(); guard fstat(fd, &s) == 0 else { throw OperationError(code: .verificationFailed) }
        return Data([UInt64(UInt32(bitPattern: s.st_dev)), UInt64(s.st_ino)].flatMap { v in (0..<8).reversed().map { UInt8(truncatingIfNeeded: v >> ($0 * 8)) } })
    }
    func read(_ handle: FileHandle) throws -> Data {
        var s = stat(); guard fstat(handle.fileDescriptor, &s) == 0, s.st_size <= 32 * 1024 * 1024 else { throw OperationError(code: .verificationFailed) }
        var data = Data(count: Int(s.st_size))
        let n = data.withUnsafeMutableBytes { pread(handle.fileDescriptor, $0.baseAddress, $0.count, 0) }
        guard n == data.count else { throw OperationError(code: .verificationFailed) }; return data
    }
    func close() { try? source.close(); try? stage.close(); if !Self.retainForParent { try? FileManager.default.removeItem(at: root) } }
}

private nonisolated enum OOXMLConsumer {
    static func parts(_ bytes: Data) throws -> [String: Data] {
        let archive = try Archive(data: bytes, accessMode: .read)
        var result: [String: Data] = [:]
        for entry in archive {
            guard entry.type == .file, result[entry.path] == nil, entry.uncompressedSize < 4 * 1024 * 1024 else { throw OperationError(code: .verificationFailed) }
            var data = Data()
            let crc = try archive.extract(entry) { chunk in
                guard data.count + chunk.count <= 4 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
                data.append(chunk)
            }
            guard crc == entry.checksum else { throw OperationError(code: .verificationFailed) }
            result[entry.path] = data
        }
        _ = try xml(result, "[Content_Types].xml")
        return result
    }
    static func xml(_ parts: [String: Data], _ name: String) throws -> XMLDocument {
        let bytes = try XCTUnwrap(parts[name])
        XCTAssertFalse(String(decoding: bytes, as: UTF8.self).uppercased().contains("<!DOCTYPE"))
        return try XMLDocument(data: bytes, options: [])
    }
    static func relationships(_ parts: [String: Data]) throws {
        for name in parts.keys where name.hasSuffix(".rels") {
            let doc = try xml(parts, name)
            for node in try doc.nodes(forXPath: "//*[local-name()='Relationship']") {
                let element = try XCTUnwrap(node as? XMLElement)
                XCTAssertNil(element.attribute(forName: "TargetMode"))
                let target = try XCTUnwrap(element.attribute(forName: "Target")?.stringValue)
                XCTAssertFalse(target.contains(":")); XCTAssertFalse(target.hasPrefix("/"))
                let owner: String
                if name == "_rels/.rels" { owner = "" }
                else { let range = try XCTUnwrap(name.range(of: "/_rels/")); owner = String(name[..<range.lowerBound]) + "/" }
                let resolved = URL(fileURLWithPath: "/" + owner + target).standardized.path.dropFirst()
                XCTAssertNotNil(parts[String(resolved)], "Dangling relationship \(name)")
            }
        }
    }
    static func cell(_ xml: XMLDocument, _ address: String) throws -> String? {
        try xml.nodes(forXPath: "//*[local-name()='c' and @r='\(address)']/*[local-name()='v' or local-name()='is']").first?.stringValue
    }
    static func spreadsheetString(_ value: String) throws -> String {
        let regex = try NSRegularExpression(pattern: "_x([0-9A-Fa-f]{4})_")
        let text = value as NSString
        var result = "", cursor = 0
        for match in regex.matches(in: value, range: NSRange(location: 0, length: text.length)) {
            result += text.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let code = try XCTUnwrap(UInt32(text.substring(with: match.range(at: 1)), radix: 16))
            result.unicodeScalars.append(try XCTUnwrap(UnicodeScalar(code)))
            cursor = NSMaxRange(match.range)
        }
        return result + text.substring(from: cursor)
    }
    static func review(_ parts: [String: Data]) throws {
        let xml = try self.xml(parts, "docProps/custom.xml")
        XCTAssertEqual(try xml.nodes(forXPath: "//*[local-name()='property' and @name='LDUPdf.RequiresFidelityReview']/*[local-name()='bool']").first?.stringValue, "true")
        let losses = try xml.nodes(forXPath: "//*[local-name()='property' and @name='LDUPdf.Losses']").first?.stringValue ?? ""
        XCTAssertTrue(losses.contains("font")); XCTAssertGreaterThan(losses.count, 80)
        try relationships(parts)
    }
    static func imagePixels(_ bytes: Data) throws -> (width: Int, height: Int, rgba: Data) {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        guard image.width <= 4096, image.height <= 4096 else { throw OperationError(code: .resourceLimit) }
        var pixels = Data(repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(image.width), height: CGFloat(image.height)))
        }
        return (image.width, image.height, pixels)
    }
    static func pdf(_ bytes: Data, tokens: [String], pages: Int, width: CGFloat, height: CGFloat) throws {
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let cg = try XCTUnwrap(CGPDFDocument(provider)); XCTAssertEqual(cg.numberOfPages, pages)
        let doc = try XCTUnwrap(PDFDocument(data: bytes))
        for token in tokens { XCTAssertTrue(doc.string?.contains(token) == true, "Missing actual PDF text: \(token)") }
        for index in 1...pages {
            let page = try XCTUnwrap(cg.page(at: index)), box = page.getBoxRect(.mediaBox)
            XCTAssertEqual(box.width, width, accuracy: 0.1); XCTAssertEqual(box.height, height, accuracy: 0.1)
            // Independent renderer must see non-white visible content, not just hidden text.
            var pixels = [UInt8](repeating: 255, count: 128 * 128 * 4)
            let dark = try pixels.withUnsafeMutableBytes { raw -> Int in
                let ctx = try XCTUnwrap(CGContext(data: raw.baseAddress, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 512, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                ctx.scaleBy(x: 128 / width, y: 128 / height); ctx.drawPDFPage(page)
                return stride(from: 0, to: raw.count, by: 4).filter { raw[$0] < 230 }.count
            }
            XCTAssertGreaterThan(dark, 3)
        }
    }
    static func imageCount(_ bytes: Data) throws -> Int {
        let cg = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: bytes as CFData))))
        var count = 0
        for i in 1...cg.numberOfPages {
            var resources: CGPDFDictionaryRef?, images: CGPDFDictionaryRef?
            if let dictionary = cg.page(at: i)?.dictionary,
               CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), let resources,
               CGPDFDictionaryGetDictionary(resources, "XObject", &images), let images {
                var pageImages = 0
                withUnsafeMutablePointer(to: &pageImages) { pointer in
                    CGPDFDictionaryApplyFunction(images, { _, object, info in
                        var stream: CGPDFStreamRef?
                        if CGPDFObjectGetValue(object, .stream, &stream), let stream, let dictionary = CGPDFStreamGetDictionary(stream) {
                            var subtype: UnsafePointer<CChar>?
                            if CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype, String(cString: subtype) == "Image" {
                                info?.assumingMemoryBound(to: Int.self).pointee += 1
                            }
                        }
                    }, pointer)
                }
                count += pageImages
            }
        }
        return count
    }
    static func pdfPixels(_ bytes: Data, rect: CGRect) throws -> Data {
        let document = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: bytes as CFData))))
        let page = try XCTUnwrap(document.page(at: 1)), width = Int(rect.width), height = Int(rect.height)
        var pixels = Data(repeating: 255, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
            context.interpolationQuality = .none
            context.translateBy(x: -rect.minX, y: -rect.minY); context.drawPDFPage(page)
        }
        return pixels
    }
    static func sRGBOverWhite(_ hex: String, alpha: CGFloat) throws -> Data {
        guard hex.count == 6, let value = UInt32(hex, radix: 16), (0...1).contains(alpha) else {
            throw OperationError(code: .verificationFailed)
        }
        var bytes = Data(count: 4)
        try bytes.withUnsafeMutableBytes { raw in
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            let components = [CGFloat((value >> 16) & 255) / 255, CGFloat((value >> 8) & 255) / 255,
                CGFloat(value & 255) / 255, alpha]
            context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: components)))
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return bytes
    }

    static func hasBoldFont(_ bytes: Data) throws -> Bool {
        let doc = try XCTUnwrap(PDFDocument(data: bytes)), page = try XCTUnwrap(doc.page(at: 0)), text = try XCTUnwrap(page.attributedString)
        var bold = false
        text.enumerateAttribute(NSAttributedString.Key("NSFont"), in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let font = value as? NSFont, font.fontName.lowercased().contains("bold") { bold = true }
        }
        return bold
    }
    static func ink(_ bytes: Data, x: Double, yFromTop: Double) throws -> Int {
        let document = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: bytes as CFData)))), page = try XCTUnwrap(document.page(at: 1))
        var pixels = [UInt8](repeating: 255, count: 3 * 3 * 4)
        return try pixels.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: 3, height: 3, bitsPerComponent: 8, bytesPerRow: 12,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.translateBy(x: 1 - x, y: 1 - (page.getBoxRect(.mediaBox).height - yFromTop)); context.drawPDFPage(page)
            return stride(from: 0, to: raw.count, by: 4).filter { raw[$0] < 230 }.count
        }
    }
}

private nonisolated enum OOXMLFixtures {
    static let rel = "http://schemas.openxmlformats.org/package/2006/relationships"
    static let officeRel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let s = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    static let p = "http://schemas.openxmlformats.org/presentationml/2006/main"
    static let a = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static var png: Data { makePNG(width: 4, height: 4) }
    static func makePNG(width: Int, height: Int, alpha: CGFloat = 1) -> Data {
        // Generated synthetic red square; no external/private image fixture.
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: alpha)); context.fill(CGRect(x: 0, y: 0, width: Double(width), height: Double(height)))
        let data = NSMutableData(), destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination)); return data as Data
    }
    static func root(_ family: String, _ path: String, _ contentType: String, extraTypes: [String: String] = [:]) -> [(String, Data)] {
        let overrides = extraTypes.keys.sorted().map { name in
            "<Override PartName=\"/\(name)\" ContentType=\"application/vnd.openxmlformats-officedocument.\(extraTypes[name]!)+xml\"/>"
        }.joined()
        return [("[Content_Types].xml", Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"png\" ContentType=\"image/png\"/><Override PartName=\"/\(path)\" ContentType=\"application/vnd.openxmlformats-officedocument.\(contentType)+xml\"/>\(overrides)</Types>".utf8)),
         ("_rels/.rels", Data("<Relationships xmlns=\"\(rel)\"><Relationship Id=\"rId1\" Type=\"\(officeRel)/officeDocument\" Target=\"\(path)\"/></Relationships>".utf8))]
    }
    static let wordXML = """
    <w:document xmlns:w="\(w)" xmlns:r="\(officeRel)" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="\(a)" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"><w:body><w:p><w:r><w:rPr><w:b/><w:sz w:val="28"/></w:rPr><w:t>T018_WORD</w:t></w:r></w:p><w:tbl><w:tblGrid><w:gridCol w:w="2400"/><w:gridCol w:w="2400"/></w:tblGrid><w:tr><w:tc><w:p><w:r><w:t>Cell</w:t></w:r></w:p></w:tc><w:tc><w:p><w:r><w:t>Value</w:t></w:r></w:p></w:tc></w:tr></w:tbl><w:p><w:r><w:drawing><wp:inline><wp:extent cx="914400" cy="914400"/><a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed="img"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p><w:p><w:r><w:br w:type="page"/><w:t>T018_AFTER_BREAK</w:t></w:r></w:p><w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="720" w:bottom="720" w:left="720" w:right="720"/></w:sectPr></w:body></w:document>
    """
    static func wordParts() -> [(String, Data)] {
        root("word", "word/document.xml", "wordprocessingml.document.main") + [("word/document.xml", Data(wordXML.utf8)),
            ("word/_rels/document.xml.rels", Data("<Relationships xmlns=\"\(rel)\"><Relationship Id=\"img\" Type=\"\(officeRel)/image\" Target=\"media/image1.png\"/></Relationships>".utf8)), ("word/media/image1.png", png)]
    }
    static func docx() throws -> Data { try zip(wordParts()) }
    static func sheetParts(cache: String? = "42", formula: String = "SUM(40,2)") -> [(String, Data)] {
        let cacheXML = cache.map { "<v>\($0)</v>" } ?? ""
        return root("xl", "xl/workbook.xml", "spreadsheetml.sheet.main", extraTypes: ["xl/worksheets/sheet1.xml": "spreadsheetml.worksheet", "xl/styles.xml": "spreadsheetml.styles"]) + [
            ("xl/workbook.xml", Data("<workbook xmlns=\"\(s)\" xmlns:r=\"\(officeRel)\"><sheets><sheet name=\"Sheet One\" sheetId=\"1\" r:id=\"s1\"/></sheets></workbook>".utf8)),
            ("xl/_rels/workbook.xml.rels", Data("<Relationships xmlns=\"\(rel)\"><Relationship Id=\"s1\" Type=\"\(officeRel)/worksheet\" Target=\"worksheets/sheet1.xml\"/><Relationship Id=\"style\" Type=\"\(officeRel)/styles\" Target=\"styles.xml\"/></Relationships>".utf8)),
            ("xl/worksheets/sheet1.xml", Data("<worksheet xmlns=\"\(s)\"><dimension ref=\"A1:B2\"/><sheetData><row r=\"1\"><c r=\"A1\" t=\"inlineStr\" s=\"1\"><is><t>T018_SHEET</t></is></c><c r=\"B1\"><f>\(formula)</f>\(cacheXML)</c></row><row r=\"2\"><c r=\"A2\" t=\"inlineStr\"><is><t>Merged</t></is></c></row></sheetData><mergeCells count=\"1\"><mergeCell ref=\"A2:B2\"/></mergeCells></worksheet>".utf8)),
            ("xl/styles.xml", Data("<styleSheet xmlns=\"\(s)\"><fonts count=\"2\"><font><sz val=\"9\"/><name val=\"Helvetica\"/></font><font><b/><sz val=\"9\"/><name val=\"Helvetica\"/></font></fonts><cellXfs count=\"2\"><xf fontId=\"0\" numFmtId=\"0\" fillId=\"0\" borderId=\"0\"/><xf fontId=\"1\" numFmtId=\"0\" fillId=\"0\" borderId=\"0\"/></cellXfs></styleSheet>".utf8))]
    }
    static func xlsx(cache: String? = "42", formula: String = "SUM(40,2)") throws -> Data { try zip(sheetParts(cache: cache, formula: formula)) }
    static func selectedSheet() throws -> Data {
        var parts = sheetParts()
        for index in parts.indices {
            if parts[index].0 == "[Content_Types].xml" {
                parts[index].1 = Data(String(decoding: parts[index].1, as: UTF8.self).replacingOccurrences(of: "</Types>", with: "<Override PartName=\"/xl/worksheets/sheet2.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/></Types>").utf8)
            } else if parts[index].0 == "xl/workbook.xml" {
                parts[index].1 = Data(String(decoding: parts[index].1, as: UTF8.self).replacingOccurrences(of: "</sheets>", with: "<sheet name=\"Selected\" sheetId=\"2\" r:id=\"s2\"/></sheets>").utf8)
            } else if parts[index].0 == "xl/_rels/workbook.xml.rels" {
                parts[index].1 = Data(String(decoding: parts[index].1, as: UTF8.self).replacingOccurrences(of: "</Relationships>", with: "<Relationship Id=\"s2\" Type=\"\(officeRel)/worksheet\" Target=\"worksheets/sheet2.xml\"/></Relationships>").utf8)
            }
        }
        parts.append(("xl/worksheets/sheet2.xml", Data("<worksheet xmlns=\"\(s)\"><dimension ref=\"A1:D4\"/><sheetData><row r=\"1\"><c r=\"A1\" t=\"inlineStr\"><is><t>EXCLUDED</t></is></c></row><row r=\"2\"><c r=\"B2\" t=\"inlineStr\"><is><t>T018_SELECTED</t></is></c></row><row r=\"3\"><c r=\"B3\"><v>9</v></c></row><row r=\"4\"><c r=\"D4\" t=\"inlineStr\"><is><t>EXCLUDED</t></is></c></row></sheetData><mergeCells count=\"1\"><mergeCell ref=\"B2:C2\"/></mergeCells></worksheet>".utf8)))
        return try zip(parts)
    }
    static func slideParts() -> [(String, Data)] {
        var parts = root("ppt", "ppt/presentation.xml", "presentationml.presentation.main", extraTypes: ["ppt/slides/slide1.xml": "presentationml.slide", "ppt/slides/slide2.xml": "presentationml.slide"])
        parts += [("ppt/presentation.xml", Data("<p:presentation xmlns:p=\"\(p)\" xmlns:r=\"\(officeRel)\"><p:sldIdLst><p:sldId id=\"256\" r:id=\"s1\"/><p:sldId id=\"257\" r:id=\"s2\"/></p:sldIdLst><p:sldSz cx=\"9144000\" cy=\"6858000\"/></p:presentation>".utf8)),
            ("ppt/_rels/presentation.xml.rels", Data("<Relationships xmlns=\"\(rel)\"><Relationship Id=\"s1\" Type=\"\(officeRel)/slide\" Target=\"slides/slide1.xml\"/><Relationship Id=\"s2\" Type=\"\(officeRel)/slide\" Target=\"slides/slide2.xml\"/></Relationships>".utf8))]
        for (index, text) in ["T018_SLIDE_ONE", "T018_SLIDE_TWO"].enumerated() {
            let picture = index == 0 ? "<p:pic><p:nvPicPr><p:cNvPr id=\"3\" name=\"Image\"/><p:cNvPicPr/><p:nvPr/></p:nvPicPr><p:blipFill><a:blip r:embed=\"img\"/></p:blipFill><p:spPr><a:xfrm><a:off x=\"457200\" y=\"1828800\"/><a:ext cx=\"914400\" cy=\"914400\"/></a:xfrm><a:prstGeom prst=\"rect\"/></p:spPr></p:pic>" : ""
            parts.append(("ppt/slides/slide\(index + 1).xml", Data("<p:sld xmlns:p=\"\(p)\" xmlns:a=\"\(a)\" xmlns:r=\"\(officeRel)\"><p:cSld><p:spTree><p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/><p:sp><p:nvSpPr><p:cNvPr id=\"2\" name=\"Editable text\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"457200\" y=\"457200\"/><a:ext cx=\"7315200\" cy=\"914400\"/></a:xfrm><a:prstGeom prst=\"rect\"/></p:spPr><p:txBody><a:bodyPr lIns=\"0\" rIns=\"0\" tIns=\"0\" bIns=\"0\"/><a:lstStyle/><a:p><a:r><a:rPr sz=\"2400\"/><a:t>\(text)</a:t></a:r></a:p></p:txBody></p:sp>\(picture)</p:spTree></p:cSld></p:sld>".utf8)))
            if index == 0 {
                let shape = "<p:sp><p:nvSpPr><p:cNvPr id=\"4\" name=\"Rectangle\"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr><p:spPr><a:xfrm><a:off x=\"2540000\" y=\"2540000\"/><a:ext cx=\"1270000\" cy=\"635000\"/></a:xfrm><a:prstGeom prst=\"rect\"/></p:spPr></p:sp>"
                let last = parts.count - 1
                parts[last].1 = Data(String(decoding: parts[last].1, as: UTF8.self).replacingOccurrences(of: "</p:spTree>", with: shape + "</p:spTree>").utf8)
            }
            if index == 0 { parts.append(("ppt/slides/_rels/slide1.xml.rels", Data("<Relationships xmlns=\"\(rel)\"><Relationship Id=\"img\" Type=\"\(officeRel)/image\" Target=\"../media/image1.png\"/></Relationships>".utf8))) }
        }
        parts.append(("ppt/media/image1.png", png)); return parts
    }
    static func pptx() throws -> Data { try zip(slideParts()) }
    /// Exact content-operator fixtures, using public PDF syntax rather than a
    /// producer-private API or a string substitution inside compressed streams.
    static func rawPDF(_ stream: String, catalog: String = "", resources: String = "", fonts: String = "", extraObjects: [Data] = []) -> Data {
        let metadata = "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"/>"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R \(catalog) >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R \(fonts) >> \(resources) >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
            "<< /Length \(stream.utf8.count) >>\nstream\n\(stream)\nendstream",
            "null",
            "<< /Type /Metadata /Subtype /XML /Length \(metadata.utf8.count) >>\nstream\n\(metadata)\nendstream"
        ]
        let all = objects.map { Data($0.utf8) } + extraObjects
        var bytes = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (index, object) in all.enumerated() {
            offsets.append(bytes.count); bytes.append(Data("\(index + 1) 0 obj\n".utf8)); bytes.append(object); bytes.append(Data("\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(all.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(all.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    static func ownershipFont(width: Int, name: String = "F2", code: Int = 65) -> String {
        "/\(name) << /Type /Font /Subtype /Type1 /BaseFont /Helvetica /FirstChar \(code) /LastChar \(code) /Widths [\(width)] /FontDescriptor << /Type /FontDescriptor /FontName /Helvetica /Ascent 718 /Descent -207 >> >>"
    }
    static func pdfStream(_ data: Data, _ dictionary: String) -> Data {
        Data("<< /Length \(data.count) \(dictionary) >>\nstream\n".utf8) + data + Data("\nendstream".utf8)
    }
    /// Synthetic ICC v2 RGB input profile, with explicitly different A2B0
    /// (Perceptual) and A2B1 (RelativeColorimetric) LUT16 transforms to D50 XYZ.
    /// Tests first require an actual independent native rendering difference;
    /// merely accepting this profile cannot qualify intent handling.
    static func intentSensitiveICC() -> Data {
        func u16(_ value: UInt16) -> Data { Data([UInt8(value >> 8), UInt8(value & 255)]) }
        func u32(_ value: UInt32) -> Data { Data([UInt8(value >> 24), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)]) }
        func fixed(_ value: Double) -> Data { u32(UInt32(bitPattern: Int32((value * 65536).rounded()))) }
        func lut(_ scale: Double) -> Data {
            var data = Data("mft2".utf8) + Data(repeating: 0, count: 4) + Data([3, 3, 2, 0])
            for row in 0..<3 { for column in 0..<3 { data.append(fixed(row == column ? 1 : 0)) } }
            data.append(u16(2)); data.append(u16(2))
            for _ in 0..<3 { data.append(u16(0)); data.append(u16(65535)) }
            for r in 0...1 { for g in 0...1 { for b in 0...1 {
                let xyz = [0.4360747 * Double(r) + 0.3850649 * Double(g) + 0.1430804 * Double(b),
                           0.2225045 * Double(r) + 0.7168786 * Double(g) + 0.0606169 * Double(b),
                           0.0139322 * Double(r) + 0.0971045 * Double(g) + 0.7141733 * Double(b)]
                for value in xyz { data.append(u16(UInt16((value * scale * 32768).rounded()))) }
            } } }
            for _ in 0..<3 { data.append(u16(0)); data.append(u16(65535)) }
            return data
        }
        let name = Data("T018 synthetic intent LUT\0".utf8)
        let description = Data("desc".utf8) + Data(repeating: 0, count: 4) + u32(UInt32(name.count)) + name + Data(repeating: 0, count: 78)
        let white = Data("XYZ ".utf8) + Data(repeating: 0, count: 4) + fixed(0.9642) + fixed(1) + fixed(0.8249)
        let copyright = Data("text".utf8) + Data(repeating: 0, count: 4) + Data("Synthetic qualification fixture\0".utf8)
        let tags = [("A2B0", lut(0.55)), ("A2B1", lut(1)), ("wtpt", white), ("desc", description), ("cprt", copyright)]
        var header = Data(repeating: 0, count: 128)
        func put(_ offset: Int, _ data: Data) { header.replaceSubrange(offset..<(offset + data.count), with: data) }
        put(8, u32(0x02100000)); put(12, Data("scnrRGB XYZ ".utf8))
        put(24, u16(2026) + u16(11) + u16(12) + u16(0) + u16(0) + u16(0))
        put(36, Data("acspAPPL".utf8)); put(68, fixed(0.9642) + fixed(1) + fixed(0.8249)); put(80, Data("T018".utf8))
        var table = u32(UInt32(tags.count)), payload = Data()
        for (signature, data) in tags {
            table.append(Data(signature.utf8)); table.append(u32(UInt32(128 + 4 + tags.count * 12 + payload.count))); table.append(u32(UInt32(data.count)))
            payload.append(data)
            while payload.count % 4 != 0 { payload.append(0) }
        }
        put(0, u32(UInt32(header.count + table.count + payload.count)))
        return header + table + payload
    }
    static func multicolorJPEG() throws -> Data {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 16, bitsPerComponent: 8, bytesPerRow: 128,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let colors: [[CGFloat]] = [[0.65, 0.25, 0.15, 1], [0.2, 0.6, 0.3, 1], [0.15, 0.3, 0.7, 1], [0.6, 0.45, 0.2, 1]]
        for (index, components) in colors.enumerated() {
            context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: components)))
            context.fill(CGRect(x: CGFloat((index % 2) * 16), y: CGFloat((index / 2) * 8), width: 16, height: 8))
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }
    static func jpegPDF(_ jpeg: Data, profile: Data? = nil, colorSpace: String = "/DeviceRGB", imageOptions: String = "", contentOverride: String? = nil) -> Data {
        let content = contentOverride ?? "BT /F1 14 Tf 1 0 0 1 36 740 Tm 0 Tr (T018_JPEG) Tj ET\nq 32 0 0 16 36 500 cm /Im1 Do Q"
        func stream(_ data: Data, _ dictionary: String) -> Data {
            Data("<< /Length \(data.count) \(dictionary) >>\nstream\n".utf8) + data + Data("\nendstream".utf8)
        }
        let objects = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Kids [3 0 R] /Count 1 >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Resources << /Font << /F1 4 0 R >> /XObject << /Im1 6 0 R >> >> /Contents 5 0 R >>".utf8),
            Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>".utf8),
            stream(Data(content.utf8), ""),
            stream(jpeg, "/Type /XObject /Subtype /Image /Width 32 /Height 16 /BitsPerComponent 8 /ColorSpace \(profile == nil ? colorSpace : "[/ICCBased 7 0 R]") /Filter /DCTDecode \(imageOptions)"),
            profile.map { stream($0, "/N 3 /Alternate /DeviceRGB") } ?? Data("null".utf8)
        ]
        var bytes = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(bytes.count)
            bytes.append(Data("\(index + 1) 0 obj\n".utf8)); bytes.append(object); bytes.append(Data("\nendobj\n".utf8))
        }
        let xref = bytes.count
        bytes.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { bytes.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        bytes.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return bytes
    }
    static func zip(_ parts: [(String, Data)], compression: CompressionMethod = .none, symlink: String? = nil) throws -> Data {
        let archive = try Archive(data: Data(), accessMode: .create)
        for (name, bytes) in parts {
            try archive.addEntry(with: name, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: compression) { position, size in
                let start = Int(position); return bytes.subdata(in: start..<min(bytes.count, start + size))
            }
        }
        if let symlink {
            let data = Data("../../outside".utf8)
            try archive.addEntry(with: symlink, type: .symlink, uncompressedSize: Int64(data.count)) { position, size in
                let start = Int(position); return data.subdata(in: start..<min(data.count, start + size))
            }
        }
        return try XCTUnwrap(archive.data)
    }
    static func pdf(table: Bool = false, twoPages: Bool = false, image: Bool = false, bold: Bool = false, unicode: Bool = false, ambiguous: Bool = false, vector: Bool = false, imageAlpha: Bool = false) throws -> Data {
        let data = NSMutableData(); let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        func text(_ value: String, _ x: CGFloat, _ y: CGFloat) {
            let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, 14, nil)
            let attrs: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font]
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attrs)), context)
        }
        context.beginPDFPage(nil); text(unicode ? "T018_UNICODE Café ffi العربية 中文" : "T018_PARAGRAPH", 36, 740)
        if table { text("Item", 36, 680); text("Quantity", 280, 680); text("Apple", 36, 650); text("7", ambiguous ? 320 : 280, 650) }
        if image {
            let data = imageAlpha ? makePNG(width: 4, height: 4, alpha: 0.5) : png
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let cgImage = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            context.draw(cgImage, in: CGRect(x: 36, y: 550, width: 72, height: 72))
        }
        if vector { context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 0.5)); context.fill(CGRect(x: 36, y: 500, width: 72, height: 72)) }
        context.endPDFPage()
        if twoPages { context.beginPDFPage(nil); text("T018_SECOND", 36, 740); context.endPDFPage() }
        context.closePDF(); return data as Data
    }
}
#endif
