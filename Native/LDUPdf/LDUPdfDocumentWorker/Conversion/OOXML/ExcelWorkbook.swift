import CoreGraphics
import Foundation
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

nonisolated struct ExcelAddress: Hashable {
    let row: Int
    let column: Int

    init(row: Int, column: Int) {
        self.row = row
        self.column = column
    }

    init(_ value: Substring) throws {
        guard (2...10).contains(value.utf8.count) else { throw ExcelAdapter.Failure.invalidSelection }
        let letters = value.utf8.prefix { (65...90).contains($0) }
        let digits = value.dropFirst(letters.count)
        guard (1...3).contains(letters.count), let row = ExcelXML.unsigned(String(digits)),
              (1...1_048_576).contains(row) else { throw ExcelAdapter.Failure.invalidSelection }
        let column = letters.reduce(0) { $0 * 26 + Int($1) - 64 }
        guard column <= 16_384 else { throw ExcelAdapter.Failure.invalidSelection }
        self.init(row: row, column: column)
    }
}

nonisolated struct ExcelRegion {
    let rows: ClosedRange<Int>
    let columns: ClosedRange<Int>

    init(rows: ClosedRange<Int>, columns: ClosedRange<Int>) {
        self.rows = rows
        self.columns = columns
    }

    init(_ value: String) throws {
        guard value.utf8.count <= 21 else { throw ExcelAdapter.Failure.invalidSelection }
        let pieces = value.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count), let first = pieces.first, let last = pieces.last else {
            throw ExcelAdapter.Failure.invalidSelection
        }
        let start = try ExcelAddress(first)
        let end = try ExcelAddress(last)
        guard start.row <= end.row, start.column <= end.column else { throw ExcelAdapter.Failure.invalidSelection }
        self.init(rows: start.row...end.row, columns: start.column...end.column)
    }

    var anchor: ExcelAddress { .init(row: rows.lowerBound, column: columns.lowerBound) }

    func contains(_ address: ExcelAddress) -> Bool {
        rows.contains(address.row) && columns.contains(address.column)
    }

    func contains(_ other: Self) -> Bool {
        rows.contains(other.rows.lowerBound) && rows.contains(other.rows.upperBound) &&
        columns.contains(other.columns.lowerBound) && columns.contains(other.columns.upperBound)
    }

    func intersects(_ other: Self) -> Bool {
        rows.overlaps(other.rows) && columns.overlaps(other.columns)
    }
}

nonisolated struct ExcelCell {
    let value: ExcelScalar?
    let style: Int
    let cached: Bool
}

nonisolated struct ExcelSelectionGrid {
    let region: ExcelRegion
    let cells: [ExcelAddress: ExcelCell]
    /// Includes anchors and covered cells, all inside the selected rectangle.
    let coverage: [ExcelAddress: ExcelRegion]
    let hasCache: Bool
}

nonisolated struct ExcelWorkbook {
    private typealias Failure = ExcelAdapter.Failure
    private let package: ConversionOOXMLPackage
    private let sheets: [String: String]
    private let sharedStrings: [String]
    let styles: [ExcelStyle]

    init(_ package: ConversionOOXMLPackage, check: () throws -> Void) throws {
        guard package.family == .excel, let workbookBytes = package.parts[package.mainPart],
              let rootLinks = package.relationships[""], rootLinks.count == 1,
              let links = package.relationships[package.mainPart],
              Set(package.relationships.keys) == ["", package.mainPart],
              links.values.allSatisfy({ ["styles", "sharedStrings", "worksheet"].contains($0.kind) }),
              Set(links.values.map(\.target)).count == links.count else { throw Failure.unsupportedWorkbook }
        let styleLinks = links.values.filter { $0.kind == "styles" }
        let sharedLinks = links.values.filter { $0.kind == "sharedStrings" }
        guard styleLinks.count <= 1, sharedLinks.count <= 1 else { throw Failure.unsupportedWorkbook }

        let root = try ExcelXML.read(workbookBytes, check: check)
        try root.validate(["sheets"])
        let listings = try root.require("sheets")
        try listings.validate(["sheet"])
        guard (1...64).contains(listings.children.count) else { throw Failure.resourceLimit }
        var sheets: [String: String] = [:]
        var folded = Set<String>(), used = Set<String>(), sheetIDs = Set<Int>()
        for sheet in listings.children {
            try check()
            try sheet.validate([], ["name", "sheetId", "r:id", "state"])
            guard let name = sheet.attributes["name"], (1...31).contains(name.utf16.count),
                  ExcelScalar.isText(name), name.rangeOfCharacter(from: CharacterSet(charactersIn: "[]:*?/\\")) == nil,
                  name.first != "'", name.last != "'", sheet.attributes["state", default: "visible"] == "visible",
                  let id = sheet.attributes["r:id"], let link = links[id], link.kind == "worksheet",
                  folded.insert(name.lowercased()).inserted, used.insert(id).inserted else { throw Failure.unsupportedWorkbook }
            let sheetID = try sheet.index("sheetId")
            guard sheetID > 0, sheetIDs.insert(sheetID).inserted else { throw Failure.unsupportedWorkbook }
            sheets[name] = link.target
        }
        guard used.count == links.values.filter({ $0.kind == "worksheet" }).count else { throw Failure.unsupportedWorkbook }

        self.package = package
        self.sheets = sheets
        if let part = styleLinks.first, let bytes = package.parts[part.target] {
            styles = try ExcelStyle.read(ExcelXML.read(bytes, check: check), check: check)
        } else {
            styles = [.init()]
        }
        if let part = sharedLinks.first, let bytes = package.parts[part.target] {
            let node = try ExcelXML.read(bytes, check: check)
            try node.validate(["si"], ["count", "uniqueCount"])
            guard node.children.count <= 8_192,
                  try node.index("uniqueCount", default: node.children.count) == node.children.count,
                  try node.index("count", default: node.children.count) >= node.children.count else {
                throw Failure.unsupportedWorkbook
            }
            sharedStrings = try node.children.map { try check(); return try Self.plainText($0) }
        } else {
            sharedStrings = []
        }
    }

    func select(_ selections: [ExcelAdapter.Selection], check: () throws -> Void) throws -> [ExcelSelectionGrid] {
        var parsed: [String: Sheet] = [:]
        var budget = 8_192
        return try selections.map { selection in
            try check()
            guard selection.sheet.utf16.count <= 31, let path = sheets[selection.sheet],
                  let bytes = package.parts[path] else { throw Failure.invalidSelection }
            let sheet: Sheet
            if let existing = parsed[path] { sheet = existing }
            else {
                sheet = try readSheet(ExcelXML.read(bytes, check: check), check: check)
                parsed[path] = sheet
            }
            let requested = try selection.range.map { try ExcelRegion($0) }
            guard let region = requested ?? sheet.used else { throw Failure.invalidSelection }
            let area = region.rows.count * region.columns.count
            guard region.rows.count <= 256, region.columns.count <= 16, area <= budget else { throw Failure.resourceLimit }
            budget -= area
            var cells: [ExcelAddress: ExcelCell] = [:]
            var coverage: [ExcelAddress: ExcelRegion] = [:]
            for row in region.rows {
                try check()
                for column in region.columns {
                    let address = ExcelAddress(row: row, column: column)
                    coverage[address] = sheet.coverage[address]
                    if let merge = coverage[address], !region.contains(merge) { throw Failure.invalidMerge }
                    if let node = sheet.cells[address], coverage[address]?.anchor == nil || coverage[address]?.anchor == address {
                        cells[address] = try readCell(node)
                    }
                }
            }
            return ExcelSelectionGrid(region: region, cells: cells, coverage: coverage,
                                      hasCache: cells.values.contains(where: \.cached))
        }
    }

    private struct Sheet {
        let cells: [ExcelAddress: ExcelNode]
        let coverage: [ExcelAddress: ExcelRegion]
        let used: ExcelRegion?
    }

    private func readSheet(_ root: ExcelNode, check: () throws -> Void) throws -> Sheet {
        try root.validate(["sheetData", "mergeCells", "dimension"])
        let data = try root.require("sheetData")
        try data.validate(["row"])
        var cells: [ExcelAddress: ExcelNode] = [:]
        var previousRow = 0
        for row in data.children {
            try check()
            try row.validate(["c"], ["r"])
            let index = try row.index("r")
            guard index > previousRow, index <= 1_048_576 else { throw Failure.unsupportedWorkbook }
            previousRow = index
            var previousColumn = 0
            for cell in row.children {
                try check()
                guard let reference = cell.attributes["r"], cells.count < 8_192 else { throw Failure.unsupportedCell }
                let address = try ExcelAddress(reference[...])
                guard address.row == index, address.column > previousColumn else { throw Failure.unsupportedCell }
                previousColumn = address.column
                cells[address] = cell
            }
        }

        var coverage: [ExcelAddress: ExcelRegion] = [:]
        if let merges = try root.one("mergeCells") {
            try merges.validate(["mergeCell"], ["count"])
            try merges.validateCount()
            for node in merges.children {
                try check()
                try node.validate([], ["ref"])
                guard let ref = node.attributes["ref"] else { throw Failure.invalidMerge }
                let merge = try ExcelRegion(ref)
                let area = merge.rows.count * merge.columns.count
                guard area > 1 else { throw Failure.invalidMerge }
                guard area <= 8_192 - coverage.count else { throw Failure.resourceLimit }
                for row in merge.rows {
                    try check()
                    for column in merge.columns {
                        let address = ExcelAddress(row: row, column: column)
                        guard coverage.updateValue(merge, forKey: address) == nil else { throw Failure.invalidMerge }
                        if address != merge.anchor, let covered = cells[address] {
                            try covered.validate([], ["r", "t", "s"])
                            guard try covered.index("s", default: 0) == 0,
                                  covered.attributes["t", default: "n"] == "n" else { throw Failure.invalidMerge }
                        }
                    }
                }
            }
        }
        let used = Self.bounds(Array(cells.keys) + Array(coverage.keys))
        if let dimension = try root.one("dimension") {
            try dimension.validate([], ["ref"])
            guard let ref = dimension.attributes["ref"] else { throw Failure.unsupportedWorkbook }
            let declared = try ExcelRegion(ref)
            if let used, !declared.contains(used) { throw Failure.unsupportedWorkbook }
        }
        return Sheet(cells: cells, coverage: coverage, used: used)
    }

    private static func bounds(_ addresses: [ExcelAddress]) -> ExcelRegion? {
        guard let first = addresses.first else { return nil }
        var top = first.row, bottom = first.row, left = first.column, right = first.column
        for address in addresses {
            top = min(top, address.row)
            bottom = max(bottom, address.row)
            left = min(left, address.column)
            right = max(right, address.column)
        }
        return ExcelRegion(rows: top...bottom, columns: left...right)
    }

    private func readCell(_ cell: ExcelNode) throws -> ExcelCell {
        try cell.validate(["f", "v", "is"], ["r", "t", "s"])
        let style = try cell.index("s", default: 0)
        guard styles.indices.contains(style) else { throw Failure.unsupportedStyle }
        let formula = try cell.one("f")
        let cached = try cell.one("v")
        let inline = try cell.one("is")
        let type = cell.attributes["t", default: "n"]
        if let formula {
            // An ordinary formula is inert text. Shared/array/data-table records have extra semantics.
            try formula.validate(text: true)
            guard !formula.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  formula.text.utf8.count <= 8_192, type != "inlineStr" else { throw Failure.unsupportedCell }
            guard let cached, type == "str" || !cached.text.isEmpty else { throw Failure.missingFormulaCache }
        }
        let value: ExcelScalar?
        if type == "inlineStr", cached == nil, let inline {
            value = .text(try Self.plainText(inline))
        } else if inline != nil {
            throw Failure.unsupportedCell
        } else if let cached {
            try cached.validate(text: true)
            switch type {
            case "n" where ExcelScalar.isNumber(cached.text):
                value = .number(cached.text)
            case "b" where cached.text == "0" || cached.text == "1":
                value = .boolean(cached.text == "1")
            case "str" where formula != nil && ExcelScalar.isText(cached.text):
                value = .text(cached.text)
            case "s":
                guard let index = ExcelXML.unsigned(cached.text), sharedStrings.indices.contains(index) else {
                    throw Failure.unsupportedCell
                }
                value = .text(sharedStrings[index])
            default: throw Failure.unsupportedCell
            }
        } else {
            guard type == "n" else { throw Failure.unsupportedCell }
            value = nil
        }
        return ExcelCell(value: value, style: style, cached: formula != nil)
    }

    private static func plainText(_ node: ExcelNode) throws -> String {
        try node.validate(["t"])
        let text = try node.require("t")
        try text.validate([], ["xml:space"], text: true)
        guard text.attributes["xml:space", default: "default"] == "preserve" ||
              text.attributes["xml:space", default: "default"] == "default",
              ExcelScalar.isText(text.text) else { throw Failure.unsupportedCell }
        return text.text
    }
}

nonisolated struct ExcelStyle {
    private typealias Failure = ExcelAdapter.Failure
    enum Alignment: String { case general, left, center, right }

    var font = "Helvetica"
    var size: CGFloat = 11
    var ink = CGColor(gray: 0, alpha: 1)
    var fill: CGColor?
    var alignment: Alignment = .general

    static func read(_ root: ExcelNode, check: () throws -> Void) throws -> [Self] {
        try root.validate(["fonts", "fills", "borders", "cellStyleXfs", "cellXfs", "cellStyles"])
        let fonts = try entries(root.require("fonts"), "font", minimum: 1).map { try check(); return try readFont($0) }
        let fillNodes = try entries(root.require("fills"), "fill", minimum: 1)
        let fills = try fillNodes.map { try check(); return try readFill($0) }
        guard fills[0] == nil, !isReservedFill(fillNodes[0]) else { throw Failure.unsupportedStyle }
        let borders = try entries(root.require("borders"), "border", minimum: 1)
        guard borders.count == 1 else { throw Failure.unsupportedStyle }
        try borders[0].validate(["left", "right", "top", "bottom", "diagonal"])
        var borderNames = Set<String>()
        for edge in borders[0].children {
            try edge.validate()
            guard borderNames.insert(edge.name).inserted else { throw Failure.unsupportedStyle }
        }

        let bases = try entries(root.require("cellStyleXfs"), "xf", minimum: 1)
        guard bases.count == 1 else { throw Failure.unsupportedStyle }
        try bases[0].validate([], ["fontId", "fillId", "borderId", "numFmtId"])
        for key in ["fontId", "fillId", "borderId", "numFmtId"] {
            guard try bases[0].index(key, default: 0) == 0 else { throw Failure.unsupportedStyle }
        }
        if let names = try root.one("cellStyles") {
            let named = try entries(names, "cellStyle", minimum: 1)
            guard named.count == 1 else { throw Failure.unsupportedStyle }
            try named[0].validate([], ["name", "xfId", "builtinId"])
            guard named[0].attributes == ["name": "Normal", "xfId": "0", "builtinId": "0"] else {
                throw Failure.unsupportedStyle
            }
        }
        let cellStyles = try entries(root.require("cellXfs"), "xf", minimum: 1)
        return try cellStyles.map { node in
            try check()
            try node.validate(["alignment"], ["fontId", "fillId", "borderId", "numFmtId", "xfId",
                                                "applyFont", "applyFill", "applyAlignment", "applyNumberFormat", "applyBorder"])
            let font = try node.index("fontId", default: 0)
            let fill = try node.index("fillId", default: 0)
            guard fonts.indices.contains(font), fills.indices.contains(fill),
                  try node.index("borderId", default: 0) == 0,
                  try node.index("numFmtId", default: 0) == 0,
                  try node.index("xfId", default: 0) == 0 else { throw Failure.unsupportedStyle }
            let useFont = try applies(node, "applyFont")
            let useFill = try applies(node, "applyFill")
            guard !useFill || !isReservedFill(fillNodes[fill]) else { throw Failure.unsupportedStyle }
            var style = useFont ? fonts[font] : fonts[0]
            style.fill = useFill ? fills[fill] : nil
            let alignment = try node.one("alignment")
            let useAlignment = try applies(node, "applyAlignment")
            _ = try applies(node, "applyNumberFormat")
            _ = try applies(node, "applyBorder")
            if let alignment {
                try alignment.validate([], ["horizontal"])
                guard let value = Alignment(rawValue: alignment.attributes["horizontal", default: "general"]) else {
                    throw Failure.unsupportedStyle
                }
                if useAlignment { style.alignment = value }
            }
            return style
        }
    }

    private static func entries(_ node: ExcelNode, _ name: String, minimum: Int) throws -> [ExcelNode] {
        try node.validate([name], ["count"])
        try node.validateCount()
        guard (minimum...64).contains(node.children.count) else { throw Failure.resourceLimit }
        return node.children
    }

    private static func applies(_ node: ExcelNode, _ key: String) throws -> Bool {
        switch node.attributes[key, default: "1"] {
        case "1", "true": return true
        case "0", "false": return false
        default: throw Failure.unsupportedStyle
        }
    }

    private static func readFont(_ node: ExcelNode) throws -> Self {
        try node.validate(["name", "sz", "b", "i", "color"])
        let name = try node.require("name")
        try name.validate([], ["val"])
        guard name.attributes["val"] == "Helvetica" else { throw Failure.unsupportedStyle }
        var style = Self()
        let bold = try fontFlag(node.one("b"))
        let italic = try fontFlag(node.one("i"))
        switch (bold, italic) {
        case (true, true): style.font = "Helvetica-BoldOblique"
        case (true, false): style.font = "Helvetica-Bold"
        case (false, true): style.font = "Helvetica-Oblique"
        case (false, false): break
        }
        if let size = try node.one("sz") {
            try size.validate([], ["val"])
            guard let raw = size.attributes["val"], ExcelScalar.isNumber(raw),
                  let points = Double(raw), (6...18).contains(points) else { throw Failure.unsupportedStyle }
            style.size = CGFloat(points)
        }
        if let ink = try node.one("color") { style.ink = try rgb(ink) }
        return style
    }

    private static func fontFlag(_ node: ExcelNode?) throws -> Bool {
        guard let node else { return false }
        try node.validate([], ["val"])
        return try applies(node, "val")
    }

    private static func isReservedFill(_ node: ExcelNode) -> Bool {
        node.children.first?.attributes["patternType"] == "gray125"
    }

    private static func readFill(_ node: ExcelNode) throws -> CGColor? {
        try node.validate(["patternFill"])
        let pattern = try node.require("patternFill")
        try pattern.validate(["fgColor"], ["patternType"])
        switch pattern.attributes["patternType", default: "none"] {
        case "none", "gray125":
            guard pattern.children.isEmpty else { throw Failure.unsupportedStyle }
            return nil
        case "solid": return try rgb(pattern.require("fgColor"))
        default: throw Failure.unsupportedStyle
        }
    }

    private static func rgb(_ node: ExcelNode) throws -> CGColor {
        try node.validate([], ["rgb"])
        guard let hex = node.attributes["rgb"], hex.utf8.count == 8, hex.uppercased().hasPrefix("FF"),
              hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let color = UInt32(hex, radix: 16) else { throw Failure.unsupportedStyle }
        return CGColor(red: CGFloat((color >> 16) & 255) / 255, green: CGFloat((color >> 8) & 255) / 255,
                       blue: CGFloat(color & 255) / 255, alpha: 1)
    }
}
