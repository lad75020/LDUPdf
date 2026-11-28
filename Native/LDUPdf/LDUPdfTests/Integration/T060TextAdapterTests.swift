import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

final class T060TextAdapterTests: XCTestCase {
    func testTXTAndRTFImportProduceNativePDFText() throws {
        let plain = Data("café Ω\nZulu".utf8)
        let rtf = Data(#"{\rtf1\ansi\deff0{\fonttbl{\f0\fswiss Helvetica;}{\f1\froman Times New Roman;}}\f0\fs24 caf\u233? \u937?\par {\f1\fs36\b\i Styled}}"#.utf8)
        for (name, format, input) in [("txt", TextAdapter.InputFormat.txt, plain), ("rtf", .rtf, rtf)] {
            let result = try TextAdapter.toPDF(input, format: format)
            attach(input, "T060-import-source.\(name)", name == "rtf" ? "public.rtf" : "public.plain-text")
            attach(result.data, "T060-import-\(name).pdf", "com.adobe.pdf")
            let page = try XCTUnwrap(PDFDocument(data: result.data)?.page(at: 0))
            let string = try XCTUnwrap(page.attributedString)
            XCTAssertTrue(string.string.contains("café Ω"))
            let tail = name == "rtf" ? "Styled" : "Zulu"
            let range = (string.string as NSString).range(of: tail)
            XCTAssertNotEqual(range.location, NSNotFound)
            if name == "rtf", range.location != NSNotFound {
                let font = try XCTUnwrap(string.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
                XCTAssertEqual(font.pointSize, 18, accuracy: 0.01)
                XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains([.bold, .italic]))
                XCTAssertTrue(font.familyName?.contains("Times") == true)
            }
        }
    }

    func testTXTImportPaginatesAndRetainsLastLine() throws {
        let lines = (0..<100).map { "Line \($0) café" }.joined(separator: "\n")
        let input = Data([0xEF, 0xBB, 0xBF]) + Data(lines.utf8)
        let output = try TextAdapter.toPDF(input, format: .txt)
        let pdf = try XCTUnwrap(PDFDocument(data: output.data))
        XCTAssertGreaterThan(pdf.pageCount, 1)
        XCTAssertTrue(pdf.page(at: 0)?.string?.contains("Line 0 café") == true)
        XCTAssertTrue(pdf.page(at: pdf.pageCount - 1)?.string?.contains("Line 99 café") == true)
    }

    func testTXTAndRTFExportPreserveSelectedOccurrencesAndStyles() throws {
        let source = try styledPDF()
        let document = try XCTUnwrap(PDFDocument(data: source))
        let selection = [1, 0, 1]
        let expected = try selection.map { try XCTUnwrap(document.page(at: $0)?.string) }
        let txt = try TextAdapter.pdfToTXT(source, pageOrdinals: selection)
        let rtf = try TextAdapter.pdfToRTF(source, pageOrdinals: selection)
        attach(source, "T060-styled-source.pdf", "com.adobe.pdf")
        attach(txt.data, "T060-selected.txt", "public.plain-text")
        attach(rtf.data, "T060-selected.rtf", "public.rtf")
        XCTAssertEqual(Array(txt.data), Array(expected.joined(separator: "\u{000C}").utf8))
        XCTAssertEqual(txt.sourceOrdinals, selection)
        XCTAssertEqual(rtf.sourceOrdinals, selection)
        let reopened = try NSAttributedString(data: rtf.data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                              documentAttributes: nil)
        XCTAssertEqual(Array(reopened.string.utf16), Array(expected.joined(separator: "\n\n").utf16))
        XCTAssertTrue(reopened.string.contains("café Ω"))
        let font = try XCTUnwrap(reopened.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertEqual(font.pointSize, 18, accuracy: 0.01)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains([.bold, .italic]))
        XCTAssertTrue(rtf.requiresReview)
    }

    func testXMLSchemaUnicodeGeometryAndTamperRejection() throws {
        let source = try styledPDF()
        let schema = try schemaBytes()
        let output = try TextAdapter.pdfToXML(source, pageOrdinals: [1, 0, 1], schema: schema)
        attach(source, "T060-xml-source.pdf", "com.adobe.pdf")
        attach(output.data, "T060-selected.xml", "public.xml")
        attach(schema, "T060-ExportSchema.xsd", "public.xml")
        try TextAdapter.validateXML(output.data, schema: schema)
        let xml = try XMLDocument(data: output.data, options: [.nodeLoadExternalEntitiesNever])
        XCTAssertEqual(try xml.nodes(forXPath: "/document/pages/page/@sourceOrdinal").compactMap(\.stringValue), ["1", "0", "1"])
        XCTAssertEqual(try xml.nodes(forXPath: "//span/text").compactMap(\.stringValue), ["Styled", "café Ω", "Styled"])
        XCTAssertEqual(try xml.nodes(forXPath: "//span/quad").count, 3)
        XCTAssertEqual(try xml.nodes(forXPath: "//span/style[@bold='true'][@italic='true'][@size='18']").count, 2)
        let data = String(decoding: output.data, as: UTF8.self)
        for tampered in [
            data.replacingOccurrences(of: "schemaVersion=\"1\"", with: "schemaVersion=\"2\""),
            data.replacingOccurrences(of: #"<quad x1="[^"]*""#, with: #"<quad x1="NaN""#, options: .regularExpression),
            data.replacingOccurrences(of: #"<quad x1="[^"]*""#, with: #"<quad x1="INF""#, options: .regularExpression),
            data.replacingOccurrences(of: "<style ", with: "<unexpected "),
            data.replacingOccurrences(of: "occurrence=\"1\"", with: "occurrence=\"0\"")
        ] {
            XCTAssertNotEqual(data, tampered)
            XCTAssertThrowsError(try TextAdapter.validateXML(Data(tampered.utf8), schema: schema))
        }
        var changedSchema = schema
        changedSchema.append(10)
        XCTAssertThrowsError(try TextAdapter.validateXML(output.data, schema: changedSchema))
    }

    func testProvedCSVAndReviewBoundQuotedCSV() throws {
        let provedSource = tablePDF(labels: ["Item", "Value", "Code", "007"], rules: true)
        guard case .tables(let proved) = try TextAdapter.pdfToCSV(provedSource, pageOrdinals: [0, 0]) else {
            return XCTFail("Expected the existing ruled-table proof")
        }
        XCTAssertEqual(proved.map(\.occurrence), [0, 1])
        XCTAssertEqual(proved.map(\.sourceOrdinal), [0, 0])
        XCTAssertEqual(proved.map(\.basis), [.ruledGrid, .ruledGrid])
        XCTAssertEqual(proved.first?.data, Data("Item,Value\r\nCode,007\r\n".utf8))
        attach(provedSource, "T060-ruled-source.pdf", "com.adobe.pdf")
        if let first = proved.first { attach(first.data, "T060-ruled.csv", "public.comma-separated-values-text") }

        let source = tablePDF(labels: ["Item", "Value", "a,\"b\"", "=Example"], rules: false)
        guard case .reviewRequired(let review) = try TextAdapter.pdfToCSV(source, pageOrdinals: [0]) else {
            return XCTFail("Aligned text requires explicit review")
        }
        guard case .tables(let artifacts) = try TextAdapter.pdfToCSV(source, pageOrdinals: [0], confirmed: review) else {
            return XCTFail("Expected exact reviewed cells")
        }
        let artifact = try XCTUnwrap(artifacts.first)
        attach(source, "T060-quoted-source.pdf", "com.adobe.pdf")
        attach(artifact.data, "T060-quoted.csv", "public.comma-separated-values-text")
        XCTAssertEqual(String(decoding: artifact.data, as: UTF8.self), "Item,Value\r\n\"a,\"\"b\"\"\",'=Example\r\n")
        XCTAssertEqual(artifact.basis, .confirmedCandidate)
        XCTAssertEqual(artifact.neutralizedCells, 1)
        XCTAssertTrue(artifact.reports.contains { $0.reason.contains("apostrophe") })
        XCTAssertEqual(artifact.rows[1].map(\.text), ["a,\"b\"", "=Example"])
        XCTAssertTrue(artifact.rows.flatMap { $0 }.allSatisfy { artifact.textBounds.contains($0.bounds) })
        XCTAssertThrowsError(try TextAdapter.pdfToCSV(provedSource, pageOrdinals: [0], confirmed: review))
        XCTAssertThrowsError(try TextAdapter.pdfToCSV(source, pageOrdinals: [0, 0], confirmed: review))
    }

    func testT104RuledTextExportsUseGeometricReadingOrder() throws {
        let source = t067RichPDF()
        let ordinals = [2, 0, 2]
        let accented = "Café\tAmount\n=1+1\t73"
        let expected = [accented, "Item\tValue\nCode\t42", accented]
        let txt = try TextAdapter.pdfToTXT(source, pageOrdinals: ordinals)
        let rtf = try TextAdapter.pdfToRTF(source, pageOrdinals: ordinals)
        let xml = try TextAdapter.pdfToXML(source, pageOrdinals: ordinals, schema: schemaBytes())
        XCTAssertEqual(String(decoding: txt.data, as: UTF8.self), expected.joined(separator: "\u{000C}"))
        let reopened = try NSAttributedString(data: rtf.data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                              documentAttributes: nil)
        XCTAssertEqual(reopened.string, expected.joined(separator: "\n\n"))
        let tree = try XMLDocument(data: xml.data, options: [.nodeLoadExternalEntitiesNever])
        XCTAssertEqual(try tree.nodes(forXPath: "//span/text").compactMap(\.stringValue),
                       expected.flatMap { $0.split(whereSeparator: \.isWhitespace).map(String.init) })
        for artifact in [txt, rtf, xml] {
            XCTAssertEqual(artifact.sourceOrdinals, ordinals)
            XCTAssertTrue(artifact.requiresReview)
            XCTAssertTrue(artifact.reports.contains {
                $0.property == .readingOrder && $0.state == .requiresReview && $0.reason.contains("geometric row order")
            })
        }
    }

    func testT104RuledTextExportsHonorEncodedBudgetWithoutChangingStrictSuccess() throws {
        let source = t067RichPDF()
        var limits = T035PDFSyntax.SelectedContentLimits()
        limits.encodedPerPage = 1
        let exports: [() throws -> TextAdapter.Output] = [
            { try TextAdapter.pdfToTXT(source, pageOrdinals: [2], contentLimits: limits) },
            { try TextAdapter.pdfToRTF(source, pageOrdinals: [2], contentLimits: limits) },
            { try TextAdapter.pdfToXML(source, pageOrdinals: [2], schema: self.schemaBytes(), contentLimits: limits) }
        ]
        for export in exports {
            XCTAssertThrowsError(try export()) {
                XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
            }
        }
        let strictSource = tablePDF(labels: ["Standalone"], rules: false)
        let native = try DocumentLayout.extract(strictSource, pageOrdinals: [0])
        let strict = try TextAdapter.pdfToTXT(strictSource, pageOrdinals: [0], contentLimits: limits)
        XCTAssertEqual(strict.data, Data(native.pages.map(\.nativeText).joined(separator: "\u{000C}").utf8))
    }

    func testT104HTMLTranscriptUsesGeometricReadingOrder() throws {
        let ordinals = [2, 1, 0, 2]
        let output = try StaticHTMLAdapter.fromPDF(t067RichPDF(), pageOrdinals: ordinals)
        let html = String(decoding: output.html, as: UTF8.self)
        XCTAssertTrue(html.contains("<code>Café\tAmount\n=1+1\t73</code>"))
        XCTAssertEqual(output.sourceOrdinals, ordinals)
        let images = ordinals.indices.map { "page-\($0 + 1).png" }
        XCTAssertEqual(output.localImages.keys.sorted(), images)
        try t067Ordered(images.map { "src=\"\($0)\"" }, in: html, label: "HTML images")
        let transcripts = html.components(separatedBy: "<code>").dropFirst().map {
            $0.components(separatedBy: "</code>")[0]
        }
        guard transcripts.count == ordinals.count else { return XCTFail("Expected one transcript per occurrence") }
        XCTAssertEqual(transcripts[0], "Café\tAmount\n=1+1\t73")
        try t067Ordered(["Second heading", "Second ending"], in: transcripts[1], label: "Native transcript")
        XCTAssertEqual(transcripts[2], "Item\tValue\nCode\t42")
        XCTAssertEqual(transcripts[3], transcripts[0])
        XCTAssertTrue(output.requiresReview)
        XCTAssertEqual(output.reports.filter {
            $0.property == .readingOrder && $0.state == .requiresReview && $0.reason.contains("geometric row order")
        }.count, 1)
        XCTAssertTrue(output.reports.contains {
            $0.property == .readingOrder && $0.state == .requiresReview && $0.reason.contains("Native order retained")
        })
    }

    func testT104IncompleteRuledGridStillRefusesConflictingOrder() throws {
        var source = t067RichPDF()
        let rule = try XCTUnwrap(source.range(of: Data("40 290 m\n240 290 l\nS".utf8)))
        source.replaceSubrange(rule, with: Data("40 290 m\n239 290 l\nS".utf8))
        XCTAssertEqual(try DocumentLayout.extract(source, pageOrdinals: [0], requireOrderedBlocks: false)
            .pages.first?.blocks.count, 4)
        XCTAssertThrowsError(try DocumentLayout.extract(source, pageOrdinals: [0])) {
            XCTAssertEqual($0 as? DocumentLayout.Failure, .ambiguousGeometry)
        }
        XCTAssertThrowsError(try TextAdapter.pdfToTXT(source, pageOrdinals: [0]))
        XCTAssertThrowsError(try TextAdapter.pdfToRTF(source, pageOrdinals: [0]))
        let schema = try schemaBytes()
        XCTAssertThrowsError(try TextAdapter.pdfToXML(source, pageOrdinals: [0], schema: schema))
        XCTAssertThrowsError(try StaticHTMLAdapter.fromPDF(source, pageOrdinals: [0])) {
            XCTAssertEqual($0 as? DocumentLayout.Failure, .ambiguousGeometry)
        }
    }

    func testT104AccentedCSVNeutralizesFormulaAndRefusesNonTables() throws {
        let source = t067RichPDF()
        guard case .tables(let artifacts) = try TextAdapter.pdfToCSV(source, pageOrdinals: [2, 0, 2]) else {
            return XCTFail("Expected proved ruled tables in selection order")
        }
        XCTAssertEqual(artifacts.map(\.sourceOrdinal), [2, 0, 2])
        XCTAssertEqual(artifacts.map(\.occurrence), [0, 1, 2])
        XCTAssertEqual(artifacts.map(\.basis), [.ruledGrid, .ruledGrid, .ruledGrid])
        let artifact = try XCTUnwrap(artifacts.first)
        XCTAssertEqual(artifact.data, Data("Café,Amount\r\n'=1+1,73\r\n".utf8))
        XCTAssertEqual(artifact.rows.map { $0.map(\.text) }, [["Café", "Amount"], ["=1+1", "73"]])
        XCTAssertEqual(artifact.neutralizedCells, 1)
        XCTAssertTrue(artifact.reports.contains {
            $0.property == .text && $0.state == .requiresReview && $0.reason.contains("apostrophe")
        })
        for ordinals in [[1], [2, 1]] {
            XCTAssertThrowsError(try TextAdapter.pdfToCSV(source, pageOrdinals: ordinals)) {
                XCTAssertEqual($0 as? TextAdapter.Failure, .ambiguousTable)
            }
        }
    }

    func testT104CSVChargesRawOccurrencesAndBoundsFlateRuledProof() throws {
        let labels = ["Item", "Value", "Code", "42"]
        var rawSize = 0
        let raw = tablePDF(labels: labels, rules: true) { rawSize = $0 }
        var limits = T035PDFSyntax.SelectedContentLimits()
        limits.totalEncoded = rawSize + 1
        let expected = Data("Item,Value\r\nCode,42\r\n".utf8)
        guard case .tables(let rawTables) = try TextAdapter.pdfToCSV(raw, pageOrdinals: [0], contentLimits: limits) else {
            return XCTFail("Expected the bounded native raw proof")
        }
        XCTAssertEqual(rawTables.map(\.data), [expected])
        XCTAssertThrowsError(try TextAdapter.pdfToCSV(raw, pageOrdinals: [0, 0], contentLimits: limits)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }

        let flate = tablePDF(labels: labels, rules: true, flate: true)
        guard case .tables(let flateTables) = try TextAdapter.pdfToCSV(flate, pageOrdinals: [0]) else {
            return XCTFail("Expected the bounded Flate ruled proof")
        }
        XCTAssertEqual(flateTables.map(\.data), [expected])
        limits = .init()
        limits.decodedPerPage = rawSize
        XCTAssertThrowsError(try TextAdapter.pdfToCSV(flate, pageOrdinals: [0], contentLimits: limits)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }
    }

    func testT104SelectedContentArrayChargesCombinedExtentAndChecksCancellationDuringDecode() throws {
        let labels = ["Item", "Value", "Code", "42"]
        var encodedBytes = 0
        let raw = tablePDF(labels: labels, rules: true, split: true)
        let flate = tablePDF(labels: labels, rules: true, flate: true, split: true) { encodedBytes = $0 }
        var limits = T035PDFSyntax.SelectedContentLimits()
        func content(_ source: Data, check: () throws -> Void = {}) throws -> Data {
            try T035PDFSyntax.SelectedContentReader.withReader(source, expectedPageCount: 1, limits: limits,
                                                               check: check) { reader in
                let reader = try XCTUnwrap(reader)
                let bytes = try reader.content(pageOrdinal: 0)
                return try XCTUnwrap(bytes)
            }
        }
        let expected = try content(raw)
        limits.encodedPerPage = encodedBytes
        limits.totalDecoded = expected.count
        XCTAssertEqual(try content(flate), expected)
        limits.encodedPerPage -= 1
        XCTAssertThrowsError(try content(flate)) {
            XCTAssertEqual(($0 as? OperationError)?.code, .resourceLimit)
        }
        limits.encodedPerPage += 1
        var decoding = false
        var checkpoints = 0
        let checksumCheckpoint = 9
        XCTAssertThrowsError(try T035PDFSyntax.SelectedContentReader.withReader(
            flate, expectedPageCount: 1, limits: limits, check: {
                if decoding {
                    checkpoints += 1
                    if checkpoints == checksumCheckpoint { throw CancellationError() }
                }
            }
        ) { reader in
            let reader = try XCTUnwrap(reader)
            decoding = true
            return try reader.content(pageOrdinal: 0)
        }) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(checkpoints, checksumCheckpoint)
    }

    func testMalformedEmptyUnsupportedAndCancellation() throws {
        XCTAssertThrowsError(try TextAdapter.toPDF(Data([0xff]), format: .txt))
        XCTAssertThrowsError(try TextAdapter.toPDF(Data(" \n".utf8), format: .txt))
        XCTAssertThrowsError(try TextAdapter.toPDF(Data(repeating: 65, count: 262_145), format: .txt))
        for input in [#"{\rtf1\ansi Text"#, #"{\rtf1\ansi \unknown Text}"#,
                      #"{\rtf1\ansi{\*\field Local label}}"#,
                      #"{\rtf1\ansi \u-10240?}"#] {
            XCTAssertThrowsError(try TextAdapter.toPDF(Data(input.utf8), format: .rtf))
        }
        let source = try styledPDF()
        XCTAssertThrowsError(try TextAdapter.pdfToTXT(source, pageOrdinals: []))
        XCTAssertThrowsError(try TextAdapter.pdfToRTF(Data("plain".utf8), pageOrdinals: [0]))
        XCTAssertThrowsError(try TextAdapter.pdfToCSV(source, pageOrdinals: [0]))
        let ragged = tablePDF(labels: ["Item", "Value", "Code"], rules: false)
        XCTAssertThrowsError(try TextAdapter.pdfToCSV(ragged, pageOrdinals: [0])) {
            XCTAssertEqual($0 as? TextAdapter.Failure, .ambiguousTable)
        }
        XCTAssertThrowsError(try TextAdapter.pdfToTXT(styledPDF(blank: true), pageOrdinals: [0]))
        XCTAssertThrowsError(try TextAdapter.pdfToXML(source, pageOrdinals: [2], schema: schemaBytes()))
        enum Stop: Error { case cancelled }
        let schema = try schemaBytes()
        let operations: [(() throws -> Void) throws -> Void] = [
            { check in _ = try TextAdapter.toPDF(Data("one\ntwo".utf8), format: .txt, checkCancellation: check) },
            { check in _ = try TextAdapter.pdfToTXT(source, pageOrdinals: [0], checkCancellation: check) },
            { check in _ = try TextAdapter.pdfToRTF(source, pageOrdinals: [0], checkCancellation: check) },
            { check in _ = try TextAdapter.pdfToXML(source, pageOrdinals: [0], schema: schema, checkCancellation: check) },
            { check in _ = try TextAdapter.pdfToCSV(source, pageOrdinals: [0], checkCancellation: check) }
        ]
        for operation in operations {
            var checks = 0
            XCTAssertThrowsError(try operation {
                checks += 1
                if checks == 2 { throw Stop.cancelled }
            }) { XCTAssertEqual($0 as? Stop, .cancelled) }
            XCTAssertEqual(checks, 2)
        }
    }

    private func schemaBytes() throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ExportSchema", withExtension: "xsd"))
        return try Data(contentsOf: url)
    }

    private func styledPDF(blank: Bool = false) throws -> Data {
        let data = NSMutableData()
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        var box = CGRect(x: 0, y: 0, width: 320, height: 280)
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        for (label, font, size) in [("café Ω", "Helvetica", 12.0), ("Styled", "TimesNewRomanPS-BoldItalicMT", 18.0)] {
            context.beginPDFPage(nil)
            if !blank {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, size, nil)
                ]))
                context.textPosition = CGPoint(x: 40, y: 220)
                CTLineDraw(line, context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private func tablePDF(labels: [String], rules: Bool, flate: Bool = false, split: Bool = false,
                          onSize: (Int) -> Void = { _ in }) -> Data {
        var content = ""
        if rules {
            for y in [250, 290, 330] { content += "40 \(y) m\n240 \(y) l\nS\n" }
            for x in [40, 140, 240] { content += "\(x) 250 m\n\(x) 330 l\nS\n" }
        }
        let ruleOperators = content
        if split { content = "" }
        for (index, label) in labels.enumerated() {
            content += "BT\n/F1 12 Tf\n1 0 0 1 \(55 + index % 2 * 100) \(307 - index / 2 * 40) Tm\n(\(label)) Tj\nET\n"
        }
        let payloads = (split ? [ruleOperators, content] : [content]).map { operators in
            let bytes = Data(operators.utf8)
            return flate ? storedFlate(bytes) : bytes
        }
        onSize(payloads.reduce(0) { $0 + $1.count })
        func stream(_ payload: Data) -> Data {
            let filter = flate ? " /Filter /FlateDecode" : ""
            var object = Data("<< /Length \(payload.count)\(filter) >>\nstream\n".utf8)
            object.append(payload)
            object.append(contentsOf: (flate ? "\nendstream" : "endstream").utf8)
            return object
        }
        let reference = split ? "[4 0 R 6 0 R]" : "4 0 R"
        var objects = [
            Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Count 1 /Kids [3 0 R] >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 360 400] /Resources << /Font << /F1 5 0 R >> >> /Contents \(reference) >>".utf8),
            stream(payloads[0]),
            Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8)
        ]
        if split { objects.append(stream(payloads[1])) }
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(contentsOf: "\(index + 1) 0 obj\n".utf8)
            pdf.append(object)
            pdf.append(contentsOf: "\nendobj\n".utf8)
        }
        let xref = pdf.count
        pdf.append(contentsOf: "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8)
        for offset in offsets { pdf.append(contentsOf: String(format: "%010d 00000 n \n", offset).utf8) }
        pdf.append(contentsOf: "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        return pdf
    }

    private func storedFlate(_ bytes: Data) -> Data {
        let length = UInt16(bytes.count)
        let complement = ~length
        var output = Data([0x78, 0x01, 0x01, UInt8(truncatingIfNeeded: length), UInt8(length >> 8),
                           UInt8(truncatingIfNeeded: complement), UInt8(complement >> 8)])
        output.append(bytes)
        var low: UInt32 = 1, high: UInt32 = 0
        for byte in bytes {
            low = (low + UInt32(byte)) % 65_521
            high = (high + low) % 65_521
        }
        let checksum = (high << 16) | low
        for shift in [24, 16, 8, 0] { output.append(UInt8(truncatingIfNeeded: checksum >> shift)) }
        return output
    }

    private func attach(_ bytes: Data, _ name: String, _ type: String) {
        let attachment = XCTAttachment(data: bytes, uniformTypeIdentifier: type)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
