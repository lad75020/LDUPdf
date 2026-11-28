import Foundation
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

/// Synchronous bytes-in/bytes-out primitive for the native worker lane.
nonisolated enum ExcelAdapter {
    enum Failure: Error, Equatable {
        case invalidSelection, unsupportedWorkbook, unsupportedCell, unsupportedStyle
        case missingFormulaCache, invalidMerge, ambiguousTable, resourceLimit, layoutOverflow
    }

    struct Selection: Sendable {
        let sheet: String
        /// Inclusive A1 rectangle, a single A1 address, or nil for the used rectangle.
        let range: String?

        init(sheet: String, range: String? = nil) {
            self.sheet = sheet
            self.range = range
        }
    }

    enum ScalarPolicy: Sendable, Equatable {
        case textOnly
        /// Lowercase true/false and canonical unsigned integers of up to 15 digits.
        case inferCanonical
    }

    struct Output: Sendable {
        let data: Data
        let reports: [DocumentLayout.Report]
        let requiresReview = true
    }

    static func xlsxToPDF(_ bytes: Data, selections: [Selection],
                          checkCancellation: () throws -> Void = {}) throws -> Output {
        try checkCancellation()
        guard (1...64).contains(selections.count) else { throw Failure.invalidSelection }
        let package = try ConversionOOXMLPackage(bytes, safePoint: checkCancellation)
        let workbook = try ExcelWorkbook(package, check: checkCancellation)
        let regions = try workbook.select(selections, check: checkCancellation)
        let pdf = try ExcelRender.pdf(regions, styles: workbook.styles, check: checkCancellation)
        var reports: [DocumentLayout.Report] = [
            .init(property: .selectedOrder, state: .observed, reason: "Explicit sheet and range occurrences are rendered in request order."),
            .init(property: .tables, state: .observed, reason: "Cells and fully selected merges are drawn in a fixed worksheet grid."),
            .init(property: .styles, state: .requiresReview, reason: "Basic font, solid fill and horizontal alignment are supported. General numbers show their stored decimal spelling."),
            .init(property: .geometry, state: .requiresReview, reason: "Fixed grid dimensions and adapter pagination replace workbook print layout."),
            .init(property: .metadata, state: .unsupported, reason: "Worksheet editing semantics and workbook metadata do not transfer to PDF.")
        ]
        if regions.contains(where: \.hasCache) {
            reports.append(.init(property: .text, state: .requiresReview,
                                 reason: "Formula cells show stored cached results. Cache freshness was not verified."))
        }
        try checkCancellation()
        return Output(data: pdf, reports: reports)
    }

    static func pdfToXLSX(_ bytes: Data, pageOrdinals: [Int], scalarPolicy: ScalarPolicy = .textOnly,
                          checkCancellation: () throws -> Void = {}) throws -> Output {
        try checkCancellation()
        guard (1...64).contains(pageOrdinals.count) else { throw Failure.invalidSelection }
        let extraction = try DocumentLayout.extract(bytes, pageOrdinals: pageOrdinals,
                                                    requireOrderedBlocks: false, checkCancellation: checkCancellation)
        let pages = try WordPDFSource.inspect(bytes, extraction: extraction, check: checkCancellation)
        let sheets = try pages.map { items in
            try checkCancellation()
            guard items.count == 1, case .table(_, let rows) = items[0] else { throw Failure.ambiguousTable }
            return try rows.map { row in
                try row.map { block in
                    try checkCancellation()
                    return ExcelScalar.reconstruct(block.text, policy: scalarPolicy)
                }
            }
        }
        let output = try ExcelWorkbookWriter.write(sheets, check: checkCancellation)
        let typing = scalarPolicy == .textOnly
            ? "Every source label remains editable text."
            : "Lowercase true/false and canonical unsigned integers up to 15 digits are inferred from labels and require review. Other labels remain text."
        try checkCancellation()
        return Output(data: output, reports: extraction.reports + [
            .init(property: .tables, state: .requiresReview, reason: "Each selected page occurrence becomes one sheet containing its proven ruled grid in geometric row and column order."),
            .init(property: .text, state: .requiresReview, reason: typing),
            .init(property: .styles, state: .unsupported, reason: "PDF typography and grid paint are not transferred to workbook formatting."),
            .init(property: .geometry, state: .unsupported, reason: "Worksheet cells replace absolute PDF placement.")
        ])
    }
}

nonisolated enum ExcelScalar {
    case text(String), number(String), boolean(Bool)

    static func reconstruct(_ text: String, policy: ExcelAdapter.ScalarPolicy) -> Self {
        if policy == .inferCanonical {
            if text == "true" || text == "false" { return .boolean(text == "true") }
            if (1...15).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
               text == "0" || text.first != "0" { return .number(text) }
        }
        return .text(text)
    }

    static func isNumber(_ value: String) -> Bool {
        value.utf8.count <= 64 &&
        value.range(of: #"\A[+-]?(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?\z"#,
                    options: .regularExpression) != nil &&
        Double(value)?.isFinite == true
    }

    /// SpreadsheetML's escaped character syntax has its own interpretation after XML decoding.
    /// The bounded profile refuses it instead of displaying a potentially different string.
    static func isText(_ value: String) -> Bool {
        value.utf8.count <= 512 &&
        value.range(of: #"_[xX][0-9a-fA-F]{4}_"#, options: .regularExpression) == nil &&
        value.unicodeScalars.allSatisfy {
            (0x20...0x7E).contains($0.value) || ((0xA0...0xFF).contains($0.value) && $0.value != 0xAD)
        }
    }
}

nonisolated enum ExcelWorkbookWriter {
    private static let mime = "application/vnd.openxmlformats-officedocument.spreadsheetml."
    private static let packageRels = "http://schemas.openxmlformats.org/package/2006/relationships"

    static func write(_ sheets: [[[ExcelScalar]]], check: () throws -> Void) throws -> Data {
        guard (1...64).contains(sheets.count) else { throw ExcelAdapter.Failure.resourceLimit }
        var parts: [String: Data] = [:]
        var types = "<Override PartName=\"/xl/workbook.xml\" ContentType=\"\(mime)sheet.main+xml\"/>"
        var relationships = ""
        var names = ""
        for (index, rows) in sheets.enumerated() {
            try check()
            let ordinal = index + 1
            let path = "worksheets/sheet\(ordinal).xml"
            let id = "s\(ordinal)"
            names += "<sheet name=\"Table \(ordinal)\" sheetId=\"\(ordinal)\" r:id=\"\(id)\"/>"
            types += "<Override PartName=\"/xl/\(path)\" ContentType=\"\(mime)worksheet+xml\"/>"
            relationships += "<Relationship Id=\"\(id)\" Type=\"\(ExcelXML.office)/worksheet\" Target=\"\(path)\"/>"
            parts["xl/" + path] = try worksheet(rows, check: check)
        }
        parts["xl/workbook.xml"] = Data("<workbook xmlns=\"\(ExcelXML.namespace)\" xmlns:r=\"\(ExcelXML.office)\"><sheets>\(names)</sheets></workbook>".utf8)
        parts["xl/_rels/workbook.xml.rels"] = Data("<Relationships xmlns=\"\(packageRels)\">\(relationships)</Relationships>".utf8)
        parts["_rels/.rels"] = Data("<Relationships xmlns=\"\(packageRels)\"><Relationship Id=\"main\" Type=\"\(ExcelXML.office)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>".utf8)
        parts["[Content_Types].xml"] = Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>\(types)</Types>".utf8)
        return try ConversionOOXMLPackage.write(parts, safePoint: check)
    }

    private static func worksheet(_ rows: [[ExcelScalar]], check: () throws -> Void) throws -> Data {
        guard (1...16).contains(rows.count), let width = rows.first?.count, (1...16).contains(width),
              rows.allSatisfy({ $0.count == width }) else { throw ExcelAdapter.Failure.ambiguousTable }
        var xml = "<worksheet xmlns=\"\(ExcelXML.namespace)\"><sheetData>"
        for (row, cells) in rows.enumerated() {
            try check()
            xml += "<row r=\"\(row + 1)\">"
            for (column, cell) in cells.enumerated() {
                let ref = String(UnicodeScalar(UInt8(65 + column))) + String(row + 1)
                let payload: String
                switch cell {
                case .text(let text):
                    guard ExcelScalar.isText(text) else { throw ExcelAdapter.Failure.unsupportedCell }
                    payload = "inlineStr\"><is><t xml:space=\"preserve\">\(WordXML.escape(text))</t></is>"
                case .number(let number):
                    guard ExcelScalar.isNumber(number) else { throw ExcelAdapter.Failure.unsupportedCell }
                    payload = "n\"><v>\(number)</v>"
                case .boolean(let value):
                    payload = "b\"><v>\(value ? 1 : 0)</v>"
                }
                xml += "<c r=\"\(ref)\" t=\"\(payload)</c>"
            }
            xml += "</row>"
        }
        return Data((xml + "</sheetData></worksheet>").utf8)
    }
}
