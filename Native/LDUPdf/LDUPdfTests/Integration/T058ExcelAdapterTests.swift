import Foundation
import PDFKit
import XCTest
@testable import LDUPdf

/// Source-prepared fixtures for native execution and independent attachment readback.
final class T058ExcelAdapterTests: XCTestCase {
    func testWorkbookToPDFSelectedOrderStylesMergeAndCachedValues() throws {
        let input = try workbook()
        let output = try ExcelAdapter.xlsxToPDF(input, selections: [
            .init(sheet: "Second"), .init(sheet: "First", range: "A1:C2"), .init(sheet: "Second")
        ])
        attach(input, "T058-source.xlsx", "org.openxmlformats.spreadsheetml.sheet")
        attach(output.data, "T058-rendered.pdf", "com.adobe.pdf")
        let pdf = try XCTUnwrap(PDFDocument(data: output.data))
        XCTAssertEqual(pdf.pageCount, 3)
        XCTAssertTrue(pdf.page(at: 0)?.string?.contains("Zulu") == true)
        let first = try XCTUnwrap(pdf.page(at: 1)?.string)
        for value in ["Merged", "42", "TRUE", "Shared", "2.5"] { XCTAssertTrue(first.contains(value), value) }
        XCTAssertFalse(first.contains("Outside"))
        XCTAssertFalse(first.contains("SUM"))
        XCTAssertEqual(pdf.page(at: 0)?.string, pdf.page(at: 2)?.string)
        XCTAssertTrue(output.requiresReview)
        XCTAssertTrue(output.reports.contains { $0.reason.contains("Cache freshness") })
    }

    func testRuledPDFToEditableWorkbookSelectedOccurrencesAndScalarPolicy() throws {
        let input = ruledPDF()
        let output = try ExcelAdapter.pdfToXLSX(input, pageOrdinals: [1, 0, 1], scalarPolicy: .inferCanonical)
        attach(input, "T058-ruled.pdf", "com.adobe.pdf")
        attach(output.data, "T058-typed.xlsx", "org.openxmlformats.spreadsheetml.sheet")
        let text = try ExcelAdapter.pdfToXLSX(input, pageOrdinals: [1])
        attach(text.data, "T058-text.xlsx", "org.openxmlformats.spreadsheetml.sheet")
        let parts = try ConversionOOXMLPackage(output.data).parts
        let second = String(decoding: try XCTUnwrap(parts["xl/worksheets/sheet2.xml"]), as: UTF8.self)
        XCTAssertTrue(second.contains("<c r=\"A1\" t=\"n\"><v>42</v></c>"))
        XCTAssertTrue(second.contains("<c r=\"B1\" t=\"b\"><v>1</v></c>"))
        XCTAssertTrue(second.contains(">007</t>"))
        XCTAssertEqual(parts["xl/worksheets/sheet1.xml"], parts["xl/worksheets/sheet3.xml"])
        XCTAssertTrue(output.requiresReview)
        XCTAssertTrue(String(decoding: try XCTUnwrap(ConversionOOXMLPackage(text.data).parts["xl/worksheets/sheet1.xml"]),
                             as: UTF8.self).contains("<c r=\"A1\" t=\"inlineStr\">"))
    }

    func testFormulaLikeStringsSerializeOnlyAsInlineText() throws {
        let values = ["=SUM(A1)", "+12", "-12", "@name"]
        let bytes = try ExcelWorkbookWriter.write([values.map { [.text($0)] }], check: {})
        attach(bytes, "T058-inline-literals.xlsx", "org.openxmlformats.spreadsheetml.sheet")
        let xml = String(decoding: try XCTUnwrap(ConversionOOXMLPackage(bytes).parts["xl/worksheets/sheet1.xml"]), as: UTF8.self)
        XCTAssertFalse(xml.contains("<f"))
        for value in values { XCTAssertTrue(xml.contains(">\(value)</t>")) }
    }

    func testRefusesMissingCachePartialMergeUnsupportedCellsAndUnruledPDF() throws {
        let missing = try workbook(cache: "", extra: "")
        XCTAssertThrowsError(try ExcelAdapter.xlsxToPDF(missing, selections: [.init(sheet: "First")])) {
            XCTAssertEqual($0 as? ExcelAdapter.Failure, .missingFormulaCache)
        }
        let source = try workbook()
        XCTAssertThrowsError(try ExcelAdapter.xlsxToPDF(source, selections: [.init(sheet: "First", range: "B1:C2")]))
        XCTAssertThrowsError(try ExcelAdapter.xlsxToPDF(source, selections: [.init(sheet: "Unknown")]))
        let errorCell = try workbook(extra: "<c r=\"D2\" t=\"e\"><v>#N/A</v></c>")
        XCTAssertThrowsError(try ExcelAdapter.xlsxToPDF(errorCell, selections: [.init(sheet: "First")]))
        XCTAssertThrowsError(try ExcelAdapter.pdfToXLSX(ruledPDF(rules: false), pageOrdinals: [0]))
        XCTAssertThrowsError(try ExcelAdapter.pdfToXLSX(ruledPDF(), pageOrdinals: [2]))
        enum Stop: Error, Equatable { case cancelled }
        var checkpoints = 0
        XCTAssertThrowsError(try ExcelAdapter.xlsxToPDF(source, selections: [.init(sheet: "First")]) {
            checkpoints += 1
            if checkpoints == 12 { throw Stop.cancelled }
        }) { XCTAssertEqual($0 as? Stop, .cancelled) }
    }

    func testCachesAndExplicitMergedBlanksRespectSelection() throws {
        let missingOutside = try workbook(extra: "<c r='D2'><f>1+2</f></c>")
        XCTAssertNoThrow(try ExcelAdapter.xlsxToPDF(missingOutside, selections: [.init(sheet: "First", range: "A1:C2")]))
        XCTAssertThrowsError(try ExcelAdapter.xlsxToPDF(missingOutside, selections: [.init(sheet: "First")])) {
            XCTAssertEqual($0 as? ExcelAdapter.Failure, .missingFormulaCache)
        }
        XCTAssertNoThrow(try ExcelAdapter.xlsxToPDF(workbook(cache: "<v/>", formulaType: "str", covered: "<c r='B1' s='0'/>"), selections: [.init(sheet: "First")]))
        XCTAssertThrowsError(try ExcelAdapter.xlsxToPDF(workbook(cache: "<v/>"), selections: [.init(sheet: "First")])) {
            XCTAssertEqual($0 as? ExcelAdapter.Failure, .missingFormulaCache)
        }
        XCTAssertThrowsError(try ExcelAdapter.xlsxToPDF(workbook(covered: "<c r='B1' s='1'/>"), selections: [.init(sheet: "First")])) {
            XCTAssertEqual($0 as? ExcelAdapter.Failure, .invalidMerge)
        }
    }

    private func workbook(cache: String = "<v>42</v>", formulaType: String? = nil, covered: String = "", extra: String = """
        <c r="D2" t="inlineStr"><is><t>Outside</t></is></c>
        """) throws -> Data {
        let ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let pkg = "http://schemas.openxmlformats.org/package/2006/relationships"
        let mime = "application/vnd.openxmlformats-officedocument.spreadsheetml."
        let sheets = ["worksheets/sheet1.xml", "worksheets/sheet2.xml"]
        let parts = [
            "[Content_Types].xml": """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Override PartName="/xl/workbook.xml" ContentType="\(mime)sheet.main+xml"/>
            <Override PartName="/xl/\(sheets[0])" ContentType="\(mime)worksheet+xml"/>
            <Override PartName="/xl/\(sheets[1])" ContentType="\(mime)worksheet+xml"/>
            <Override PartName="/xl/styles.xml" ContentType="\(mime)styles+xml"/>
            <Override PartName="/xl/sharedStrings.xml" ContentType="\(mime)sharedStrings+xml"/>
            </Types>
            """,
            "_rels/.rels": """
            <Relationships xmlns="\(pkg)"><Relationship Id="main" Type="\(rel)/officeDocument" Target="xl/workbook.xml"/></Relationships>
            """,
            "xl/_rels/workbook.xml.rels": """
            <Relationships xmlns="\(pkg)">
            <Relationship Id="s1" Type="\(rel)/worksheet" Target="\(sheets[0])"/>
            <Relationship Id="s2" Type="\(rel)/worksheet" Target="\(sheets[1])"/>
            <Relationship Id="styles" Type="\(rel)/styles" Target="styles.xml"/>
            <Relationship Id="strings" Type="\(rel)/sharedStrings" Target="sharedStrings.xml"/>
            </Relationships>
            """,
            "xl/workbook.xml": """
            <workbook xmlns="\(ns)" xmlns:r="\(rel)"><sheets>
            <sheet name="First" sheetId="1" r:id="s1"/><sheet name="Second" sheetId="2" r:id="s2"/>
            </sheets></workbook>
            """,
            "xl/\(sheets[0])": """
            <worksheet xmlns="\(ns)"><sheetData>
            <row r="1"><c r="A1" s="1" t="inlineStr"><is><t>Merged</t></is></c>
            \(covered)<c r="C1"\(formulaType.map { " t='\($0)'" } ?? "")><f>SUM(40,2)</f>\(cache)</c></row>
            <row r="2"><c r="A2" t="b"><v>1</v></c><c r="B2" t="s"><v>0</v></c><c r="C2"><v>2.5</v></c>\(extra)</row>
            </sheetData><mergeCells count="1"><mergeCell ref="A1:B1"/></mergeCells></worksheet>
            """,
            "xl/\(sheets[1])": """
            <worksheet xmlns="\(ns)"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Zulu</t></is></c></row></sheetData></worksheet>
            """,
            "xl/sharedStrings.xml": "<sst xmlns=\"\(ns)\" count=\"1\" uniqueCount=\"1\"><si><t>Shared</t></si></sst>",
            "xl/styles.xml": """
            <styleSheet xmlns="\(ns)">
            <fonts count="2"><font><sz val="11"/><name val="Helvetica"/></font>
            <font><b/><i/><sz val="14"/><color rgb="FF005599"/><name val="Helvetica"/></font></fonts>
            <fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="FFDDEEFF"/></patternFill></fill></fills>
            <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
            <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
            <cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
            <xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1" applyAlignment="1"><alignment horizontal="center"/></xf></cellXfs>
            <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
            </styleSheet>
            """
        ]
        return try ConversionOOXMLPackage.write(parts.mapValues { Data($0.utf8) })
    }

    private func ruledPDF(rules: Bool = true) -> Data {
        func stream(_ cells: [String]) -> String {
            var content = ""
            if rules {
                for y in [250, 290, 330] { content += "40 \(y) m\n240 \(y) l\nS\n" }
                for x in [40, 140, 240] { content += "\(x) 250 m\n\(x) 330 l\nS\n" }
            }
            for (i, label) in cells.enumerated() {
                content += "BT\n/F1 12 Tf\n1 0 0 1 \(55 + i % 2 * 100) \(307 - i / 2 * 40) Tm\n(\(label)) Tj\nET\n"
            }
            return "<< /Length \(content.utf8.count) >>\nstream\n\(content)endstream"
        }
        let page = "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 360 400] /Resources << /Font << /F1 7 0 R >> >>"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>",
            page + " /Contents 5 0 R >>", page + " /Contents 6 0 R >>",
            stream(["42", "true", "007", "Alpha"]), stream(["19", "false", "009", "Beta"]),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"
        ]
        var pdf = Data("%PDF-1.4\n".utf8)
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.count)
            pdf.append(Data("\(index + 1) 0 obj\n\(object)\nendobj\n".utf8))
        }
        let xref = pdf.count
        pdf.append(Data("xref\n0 \(objects.count + 1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { pdf.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        pdf.append(Data("trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return pdf
    }

    private func attach(_ data: Data, _ name: String, _ type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
