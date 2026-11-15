import Foundation

nonisolated enum CorpusRecipes {
    nonisolated struct Family {
        let name: String
        let variants: [String]
        let features: [String]
        let pageCounts: [Int]
    }

    static var families: [Family] {
        [
            Family(name: "billing", variants: ["itemized-invoice", "credit-memo", "proforma-estimate", "wholesale-order", "subscription-statement"],
                   features: ["line-items", "currency-columns", "totals", "payment-terms"], pageCounts: [1, 1, 2, 3, 4]),
            Family(name: "scheduling", variants: ["conference-programme", "travel-itinerary", "maintenance-roster", "classroom-timetable", "production-board"],
                   features: ["time-grid", "multi-column-schedule", "colored-tracks"], pageCounts: [2, 3, 4, 1, 5]),
            Family(name: "tabular-register", variants: ["inventory-count", "stock-movements", "expiry-register", "bin-capacity", "purchase-register"],
                   features: ["dense-tables", "aligned-numbers", "alternating-rows", "repeated-headers"], pageCounts: [2, 4, 3, 6, 8]),
            Family(name: "laboratory-report", variants: ["calibration-trace", "frequency-spectrum", "sample-histogram", "control-chart", "scatter-study"],
                   features: ["vector-plots", "axes", "numeric-data", "lab-caption"], pageCounts: [2, 3, 2, 4, 5]),
            Family(name: "technical-drawing", variants: ["orthographic-part", "exploded-assembly", "wiring-diagram", "floor-plan", "plumbing-layout"],
                   features: ["vector-paths", "dimensions", "line-weights", "drawing-title-block"], pageCounts: [1, 2, 3, 2, 4]),
            Family(name: "publication", variants: ["trifold-brochure", "magazine-spread", "event-flyer", "technical-factsheet", "product-catalogue"],
                   features: ["column-layout", "serif-body", "display-headings", "vector-panels"], pageCounts: [2, 4, 1, 3, 8]),
            Family(name: "presentation", variants: ["project-briefing", "market-bar-charts", "milestone-timeline", "decision-matrix", "visual-storyboard"],
                   features: ["widescreen", "slide-sequence", "large-type", "chart-and-shape-content"], pageCounts: [4, 5, 6, 7, 8]),
            Family(name: "long-form", variants: ["workshop-policy", "service-agreement", "usage-terms", "process-regulation", "hundred-page-manual"],
                   features: ["numbered-clauses", "footnotes", "running-headers", "long-document-navigation"], pageCounts: [3, 5, 7, 12, 100]),
            Family(name: "label-sheet", variants: ["postal-labels", "parcel-labels", "rack-labels", "specimen-labels", "conference-badges"],
                   features: ["small-text", "cut-lines", "repeated-panels", "vector-identification-stripes"], pageCounts: [1, 2, 3, 4, 2]),
            Family(name: "assessment", variants: ["survey-scorecard", "competency-rubric", "balance-matrix", "attendance-checklist", "progress-report"],
                   features: ["rating-matrix", "static-checkboxes", "numeric-score-cells", "row-labels"], pageCounts: [2, 3, 2, 4, 5]),
            Family(name: "calendar", variants: ["monthly-calendar", "weekly-planner", "quarterly-calendar", "daily-agenda", "yearly-planner"],
                   features: ["date-cells", "week-rows", "planner-notes", "landscape-print"], pageCounts: [1, 2, 3, 4, 12]),
            Family(name: "map", variants: ["city-route-map", "transit-network", "evacuation-plan", "circuit-route", "logistics-topology"],
                   features: ["nodes-and-edges", "vector-map", "route-legend", "spatial-labels"], pageCounts: [1, 2, 3, 2, 4])
        ]
    }

    static func all(fonts: CorpusNative.Fonts) throws -> [CorpusRecipe] {
        var result: [CorpusRecipe] = []
        for (familyIndex, family) in families.enumerated() {
            for variant in 0..<5 {
                let number = familyIndex * 5 + variant + 1
                let name = family.variants[variant]
                let id = String(format: "rep-%03d-", number) + name
                let count = family.pageCounts[variant]
                let geometry = geometry(family: familyIndex, variant: variant)
                result.append(CorpusRecipe(id: id, path: "representative/\(id).pdf", pageCount: count,
                    properties: CorpusProperties(documentClass: "\(family.name)/\(name)", recipe: id,
                        features: family.features + ["structural-variant-\(variant + 1)"], fonts: CorpusRawDocument.fonts,
                        geometry: [geometry], structures: [
                            "layout": "\(family.name), variant \(variant + 1); real drawing operators, table cells, plots or paragraph blocks; not a renamed common page.",
                            "contentParameters": "Pages=\(count); variant changes grid dimensions, series, column count, line items or clause density; per-page content and numeric values vary."
                        ]),
                    text: [CorpusText("SYNTHETIC \(name)"), CorpusText("PAGE \(count) OF \(count)", page: count)]) {
                        try structured(family: familyIndex, variant: variant)
                    })
            }
        }
        result += (0..<20).map { CorpusRawSpecials.recipe($0) }
        result += try CorpusNative.recipes(fonts: fonts)
        result.append(CorpusRecipe(id: "stress-1000-pages", path: "stress/stress-1000-pages.pdf",
            category: "stress", pageCount: 1_000,
            properties: CorpusProperties(documentClass: "stress/manual", recipe: "raw-stress-v1",
                features: ["1000-pages", "repeated-resources", "unique-page-tokens", "bounded-simple-page-content"],
                fonts: CorpusRawDocument.fonts),
            text: [CorpusText("STRESS PAGE 0001", page: 1), CorpusText("STRESS PAGE 0500", page: 500),
                   CorpusText("STRESS PAGE 1000", page: 1_000)]) {
                var doc = CorpusRawDocument(title: "Synthetic thousand-page stress manual")
                for page in 1...1_000 {
                    var content = CorpusRawPDF.text(String(format: "STRESS PAGE %04d", page), x: 42, y: 740, size: 20, font: "F4")
                    for row in 0..<24 {
                        content += CorpusRawPDF.text("Synthetic stress record \(page)-\(row): bounded parsing and cancellation.", x: 42, y: Double(690 - row * 24), size: 10, font: row % 2 == 0 ? "F1" : "F3")
                    }
                    doc.page(content)
                }
                return try doc.finish().data
            })
        result += CorpusRawSpecials.adversarial()
        result += try CorpusNative.importRecipes(fonts: fonts)
        return result
    }

    static func geometry(family: Int, variant: Int) -> CorpusGeometry {
        switch family {
        case 1, 10: return CorpusGeometry(842, 595)
        case 4: return CorpusGeometry(1_191, 842)
        case 5: return variant == 1 ? CorpusGeometry(1_024, 720) : CorpusGeometry(792, 612)
        case 6: return CorpusGeometry(960, 540)
        case 8: return CorpusGeometry(595, 842)
        case 11: return CorpusGeometry(720, 720)
        default: return variant % 2 == 0 ? CorpusGeometry() : CorpusGeometry(595, 842)
        }
    }

    static func structured(family: Int, variant: Int) throws -> Data {
        let descriptor = families[family]
        let name = descriptor.variants[variant]
        let count = descriptor.pageCounts[variant]
        let box = geometry(family: family, variant: variant)
        let width = box.mediaBox[2], height = box.mediaBox[3]
        var doc = CorpusRawDocument(title: name)
        for page in 1...count {
            var content = "0 g 0 G\n" + CorpusRawPDF.text("SYNTHETIC \(name)", x: 36, y: height - 36, size: 17, font: "F4")
            content += CorpusRawPDF.text("PAGE \(page) OF \(count)", x: 36, y: 22, size: 9, font: "F3")
            content += "0.2 0.35 0.55 RG 1 w 36 \(CorpusRawPDF.number(height - 48)) m \(CorpusRawPDF.number(width - 36)) \(CorpusRawPDF.number(height - 48)) l S\n0 g 0 G\n"
            switch family {
            case 0: content += billing(variant, page: page, width: width, height: height)
            case 1: content += schedule(variant, page: page, width: width, height: height)
            case 2: content += register(variant, page: page, width: width, height: height)
            case 3: content += laboratory(variant, page: page, width: width, height: height)
            case 4: content += drawing(variant, page: page, width: width, height: height)
            case 5: content += publication(variant, page: page, width: width, height: height)
            case 6: content += slides(variant, page: page, width: width, height: height)
            case 7: content += clauses(variant, page: page, height: height)
            case 8: content += labels(variant, page: page, width: width, height: height)
            case 9: content += assessment(variant, page: page, width: width, height: height)
            case 10: content += calendar(variant, page: page, width: width, height: height)
            default: content += route(variant, page: page, width: width, height: height)
            }
            doc.page(content, geometry: box)
        }
        return try doc.finish().data
    }

    static func grid(x: Double, y: Double, width: Double, height: Double, columns: Int, rows: Int) -> String {
        var out = "0.65 G 0.5 w\n"
        for column in 0...columns {
            let px = CorpusRawPDF.number(x + width * Double(column) / Double(columns))
            out += "\(px) \(CorpusRawPDF.number(y)) m \(px) \(CorpusRawPDF.number(y + height)) l S\n"
        }
        for row in 0...rows {
            let py = CorpusRawPDF.number(y + height * Double(row) / Double(rows))
            out += "\(CorpusRawPDF.number(x)) \(py) m \(CorpusRawPDF.number(x + width)) \(py) l S\n"
        }
        return out + "0 g 0 G\n"
    }

    static func billing(_ v: Int, page: Int, width: Double, height: Double) -> String {
        let counts = [7, 3, 12, 18, 10]
        let rowCount = counts[v]
        let labels = ["Invoice", "Credit against invoice", "Estimate - not payable", "Wholesale order", "Recurring service statement"]
        var out = CorpusRawPDF.text("\(labels[v]) SYN-\(v + 1)-\(page)", x: 42, y: height - 90, font: "F2")
        out += CorpusRawPDF.text("Bill to: Synthetic Workshop / 10 Example Lane", x: 42, y: height - 118)
        out += grid(x: 42, y: 190, width: width - 84, height: height - 350, columns: 4, rows: rowCount + 1)
        let top = height - 174
        for (i, label) in ["Item", "Quantity", "Unit USD", "Line USD"].enumerated() {
            out += CorpusRawPDF.text(label, x: 48 + Double(i) * (width - 84) / 4, y: top, size: 10, font: "F4")
        }
        var total = 0
        for row in 0..<rowCount {
            let quantity = (row + page) % 9 + 1
            let price = 10 + row * (v + 2)
            let amount = quantity * price * (v == 1 ? -1 : 1)
            total += amount
            let values = ["\(v == 4 ? "Service" : "Part") \(page)-\(row + 1)", "\(quantity)", "\(price).00", "\(amount).00"]
            let y = top - Double(row + 1) * (height - 350) / Double(rowCount + 1)
            for (column, value) in values.enumerated() {
                out += CorpusRawPDF.text(value, x: 48 + Double(column) * (width - 84) / 4, y: y, size: 9, font: column > 0 ? "F3" : "F1")
            }
        }
        out += CorpusRawPDF.text("Total USD \(total).00", x: width - 245, y: 145, size: 16, font: "F4")
        out += CorpusRawPDF.text(v == 2 ? "Quotation valid for 30 synthetic days." : "Terms: local test data only. No real payment is due.", x: 42, y: 100, size: 10)
        return out
    }

    static func schedule(_ v: Int, page: Int, width: Double, height: Double) -> String {
        let columns = [3, 2, 5, 6, 4][v], rows = [8, 6, 10, 7, 9][v]
        let cellWidth = (width - 100) / Double(columns)
        let cellHeight = (height - 160) / Double(rows)
        var out = grid(x: 64, y: 64, width: width - 100, height: height - 160, columns: columns, rows: rows)
        for row in 0..<rows {
            out += CorpusRawPDF.text("\(8 + row):00", x: 12, y: 75 + Double(row) * cellHeight, size: 8, font: "F3")
            for column in 0..<columns where (row + column + page) % 4 != 0 {
                let x = 67 + Double(column) * cellWidth, y = 67 + Double(row) * cellHeight
                let shade = CorpusRawPDF.number(0.76 + Double((row + column) % 3) * 0.07)
                out += "\(shade) 0.9 0.95 rg \(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) \(CorpusRawPDF.number(cellWidth - 6)) \(CorpusRawPDF.number(cellHeight - 6)) re f 0 g\n"
                let noun = ["Session", "Transfer", "Inspection", "Lesson", "Workcell"][v]
                out += CorpusRawPDF.text("\(noun) \(page)-\(row + 1).\(column + 1)", x: x + 3, y: y + cellHeight / 2, size: 8)
            }
        }
        return out
    }

    static func register(_ v: Int, page: Int, width: Double, height: Double) -> String {
        let headers = [["SKU", "Bin", "Count", "Delta"], ["SKU", "In", "Out", "Balance", "Batch"],
                       ["Lot", "Made", "Use by", "Units"], ["Bin", "Volume", "Used", "Free", "Percent", "Zone"],
                       ["PO", "Vendor", "Units", "Price", "Status"]][v]
        let rows = 20 + v * 3
        let cw = (width - 72) / Double(headers.count), rh = (height - 150) / Double(rows + 1)
        var out = ""
        for row in 0..<rows where row % 2 == 0 {
            out += "0.94 g 36 \(CorpusRawPDF.number(60 + Double(row) * rh)) \(CorpusRawPDF.number(width - 72)) \(CorpusRawPDF.number(rh)) re f\n"
        }
        out += grid(x: 36, y: 60, width: width - 72, height: height - 150, columns: headers.count, rows: rows + 1)
        for (column, label) in headers.enumerated() {
            out += CorpusRawPDF.text(label, x: 40 + Double(column) * cw, y: height - 108, size: 9, font: "F4")
        }
        for row in 0..<rows {
            for column in headers.indices {
                let value: String
                if column == 0 { value = "R\(page)-\(100 + row)" }
                else if v == 2 && column < 3 { value = "2028-\(String(format: "%02d", (row + column) % 12 + 1))-15" }
                else if v == 4 && column == headers.count - 1 { value = row % 2 == 0 ? "OPEN" : "RECEIVED" }
                else { value = "\((row + 1) * (column + 2) + page * (v + 1))" }
                out += CorpusRawPDF.text(value, x: 40 + Double(column) * cw, y: height - 108 - Double(row + 1) * rh, size: v == 2 ? 7 : 8, font: "F3")
            }
        }
        return out
    }

    static func laboratory(_ v: Int, page: Int, width: Double, height: Double) -> String {
        var out = CorpusRawPDF.text("Synthetic bench \(page), series \(v + 1); no clinical data", x: 42, y: height - 90, size: 11, font: "F2")
        out += grid(x: 70, y: 220, width: width - 120, height: height - 380, columns: 10, rows: 8)
        let plotWidth = width - 120, plotHeight = height - 400
        for series in 0..<(v == 4 ? 3 : 2) {
            out += series == 0 ? "0.1 0.3 0.8 RG 0.1 0.3 0.8 rg 1.8 w\n" : "0.8 0.2 0.1 RG 0.8 0.2 0.1 rg 1.2 w\n"
            for sample in 0..<30 {
                let x = 72 + Double(sample) * plotWidth / 31
                let normalized = Double((sample * (v + 3) + sample * sample + series * 13 + page * 7) % 83) / 100
                let y = 230 + normalized * plotHeight
                if v == 2 {
                    out += "\(CorpusRawPDF.number(x)) 220 \(CorpusRawPDF.number(plotWidth / 65)) \(CorpusRawPDF.number(y - 220)) re f\n"
                } else if v == 4 {
                    out += "\(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) 4 4 re f\n"
                } else {
                    out += "\(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) \(sample == 0 ? "m" : "l")\n"
                }
            }
            if v != 2 && v != 4 { out += "S\n" }
        }
        out += "0 g\n" + CorpusRawPDF.text("Run, amplitude and distribution are generated integer data.", x: 42, y: 150, size: 10)
        out += CorpusRawPDF.text("Caption \(page): \(["calibration", "spectrum", "histogram", "control bounds", "scatter groups"][v])", x: 42, y: 120, size: 12, font: "F2")
        return out
    }

    static func drawing(_ v: Int, page: Int, width: Double, height: Double) -> String {
        var out = "0.15 0.25 0.45 RG 2 w\n"
        let sections = v + 3
        for i in 0..<sections {
            let x = 70 + Double(i % 3) * 345, y = 180 + Double(i / 3) * 240
            switch v {
            case 0:
                out += "\(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) 250 170 re S\n\(CorpusRawPDF.number(x + 40)) \(CorpusRawPDF.number(y + 40)) 170 90 re S\n"
            case 1:
                for layer in 0..<4 {
                    out += "\(CorpusRawPDF.number(x + Double(layer) * 16)) \(CorpusRawPDF.number(y + Double(layer) * 22)) 190 70 re S\n"
                }
            case 2:
                out += "\(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) 60 60 re S\n\(CorpusRawPDF.number(x + 190)) \(CorpusRawPDF.number(y + 110)) 60 60 re S\n\(CorpusRawPDF.number(x + 60)) \(CorpusRawPDF.number(y + 30)) m \(CorpusRawPDF.number(x + 125)) \(CorpusRawPDF.number(y + 30)) l \(CorpusRawPDF.number(x + 125)) \(CorpusRawPDF.number(y + 140)) l \(CorpusRawPDF.number(x + 190)) \(CorpusRawPDF.number(y + 140)) l S\n"
            case 3:
                out += grid(x: x, y: y, width: 270, height: 190, columns: 2 + i % 2, rows: 2)
                out += "3 w \(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) 270 190 re S 1 w\n"
            default:
                out += "5 w \(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) m \(CorpusRawPDF.number(x + 100)) \(CorpusRawPDF.number(y)) l \(CorpusRawPDF.number(x + 100)) \(CorpusRawPDF.number(y + 140)) l \(CorpusRawPDF.number(x + 250)) \(CorpusRawPDF.number(y + 140)) l S 1 w\n"
            }
            out += CorpusRawPDF.text("View \(page).\(i + 1)  SCALE 1:\(v + 2)", x: x, y: y - 24, size: 11, font: "F3")
            out += "0.4 G 0.6 w \(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y - 10)) m \(CorpusRawPDF.number(x + 250)) \(CorpusRawPDF.number(y - 10)) l S\n"
        }
        out += grid(x: width - 420, y: 44, width: 370, height: 75, columns: 3, rows: 2)
        out += CorpusRawPDF.text("SYN / DRAWING \(v + 1)-\(page) / REV B", x: width - 410, y: 82, size: 10, font: "F3")
        return out
    }

    static func publication(_ v: Int, page: Int, width: Double, height: Double) -> String {
        let columns = [3, 4, 1, 2, 3][v]
        let cw = (width - 72) / Double(columns)
        var out = ""
        for column in 0..<columns {
            let x = 36 + Double(column) * cw
            out += "0.8 0.9 0.96 rg \(CorpusRawPDF.number(x + 4)) \(CorpusRawPDF.number(height - 200)) \(CorpusRawPDF.number(cw - 12)) 100 re f 0 g\n"
            out += CorpusRawPDF.text("\(["Panel", "Article", "Welcome", "Fact", "Product"][v]) \(page).\(column + 1)", x: x + 8, y: height - 120, size: v == 2 ? 32 : 15, font: "F4")
            let lines = v == 2 ? 10 : 17 + v
            for line in 0..<lines {
                let lineText = columns > 2 ? "Synthetic type and layout." : "Synthetic editorial copy with a deliberately varied measure."
                out += CorpusRawPDF.text(lineText, x: x + 8, y: height - 230 - Double(line) * 14, size: columns > 2 ? 8 : 11, font: "F2")
            }
            if v == 4 {
                out += CorpusRawPDF.text("Item \(page * 100 + column): USD \(20 + column * 5)", x: x + 8, y: 60, size: 9, font: "F3")
            }
            if v == 0 { out += "0.6 G [4 4] 0 d \(CorpusRawPDF.number(x)) 40 m \(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(height - 70)) l S [] 0 d\n" }
        }
        return out
    }

    static func slides(_ v: Int, page: Int, width: Double, height: Double) -> String {
        var out = CorpusRawPDF.text("\(["Briefing", "Market series", "Milestone", "Decision", "Storyboard"][v]) / slide \(page)", x: 54, y: height - 105, size: 30, font: "F4")
        switch v {
        case 0:
            for item in 0..<5 { out += CorpusRawPDF.text("- Workstream \(item + 1): synthetic result \(page * 17 + item)", x: 70, y: 350 - Double(item) * 45, size: 20) }
        case 1:
            for item in 0..<8 {
                let h = Double((item * 47 + page * 19) % 220 + 30)
                out += "0.2 0.45 0.7 rg \(100 + item * 95) 130 60 \(CorpusRawPDF.number(h)) re f 0 g\n"
                out += CorpusRawPDF.text("Q\(item + 1)", x: Double(105 + item * 95), y: 105, size: 16)
            }
        case 2:
            out += "0.2 0.4 0.6 RG 5 w 80 270 m 880 270 l S\n"
            for item in 0..<6 {
                out += "0.3 0.6 0.8 rg \(90 + item * 140) 250 35 40 re f 0 g\n"
                out += CorpusRawPDF.text("M\(page).\(item + 1)", x: Double(85 + item * 140), y: item % 2 == 0 ? 320 : 210, size: 17)
            }
        case 3:
            out += grid(x: 80, y: 110, width: 800, height: 260, columns: 4, rows: 4)
            for row in 0..<4 { for col in 0..<4 { out += CorpusRawPDF.text("\((row + col + page) % 5 + 1)", x: Double(160 + col * 200), y: Double(140 + row * 65), size: 24, font: "F3") } }
        default:
            for item in 0..<3 {
                out += "0.85 0.9 0.94 rg \(70 + item * 295) 150 255 210 re f 0.2 0.3 0.5 RG 3 w \(100 + item * 295) 180 m \(190 + item * 295) 330 l \(290 + item * 295) 180 l h S 0 g\n"
                out += CorpusRawPDF.text("Scene \(page)-\(item + 1)", x: Double(90 + item * 295), y: 110, size: 18)
            }
        }
        return out
    }

    static func clauses(_ v: Int, page: Int, height: Double) -> String {
        var out = CorpusRawPDF.text("Section \(page): \(["Policy", "Agreement", "Terms", "Regulation", "Manual"][v])", x: 42, y: height - 88, size: 15, font: "F2")
        for clause in 0..<(6 + v) {
            let y = height - 126 - Double(clause) * 49
            out += CorpusRawPDF.text("\(page).\(clause + 1) Synthetic clause \(clause + page * (v + 1)).", x: 42, y: y, size: 11, font: "F4")
            out += CorpusRawPDF.text("This sample defines a local review obligation for an imaginary workshop.", x: 54, y: y - 16, size: 11, font: "F2")
            out += CorpusRawPDF.text("No real person, contract, account or confidential material is represented.", x: 54, y: y - 31, size: 10, font: "F2")
        }
        out += CorpusRawPDF.text("Footnote \(page): retain page order, text and running identifiers in ordinary edits.", x: 42, y: 58, size: 8, font: "F2")
        return out
    }

    static func labels(_ v: Int, page: Int, width: Double, height: Double) -> String {
        let cols = [2, 2, 3, 4, 2][v], rows = [5, 3, 6, 8, 4][v]
        let cw = (width - 64) / Double(cols), rh = (height - 140) / Double(rows)
        var out = grid(x: 32, y: 55, width: width - 64, height: height - 140, columns: cols, rows: rows)
        for row in 0..<rows { for col in 0..<cols {
            let x = 38 + Double(col) * cw, y = 65 + Double(row) * rh
            out += CorpusRawPDF.text("SYN \(page)-\(row)-\(col)", x: x, y: y + rh - 26, size: v == 3 ? 8 : 11, font: "F4")
            out += CorpusRawPDF.text(["Example Lane", "Parcel: inert", "Rack position", "Test specimen", "Sample Guest"][v], x: x, y: y + rh - 43, size: v == 3 ? 6 : 9)
            for stripe in 0..<18 {
                let sw = (stripe + row + col + page) % 3 == 0 ? 3 : 1
                out += "0 g \(CorpusRawPDF.number(x + Double(stripe) * 4)) \(CorpusRawPDF.number(y + 4)) \(sw) \(v == 3 ? 12 : 22) re f\n"
            }
        } }
        return out
    }

    static func assessment(_ v: Int, page: Int, width: Double, height: Double) -> String {
        let columns = 4 + v, rows = 10 + v * 2
        let cw = (width - 80) / Double(columns), rh = (height - 180) / Double(rows)
        var out = grid(x: 40, y: 90, width: width - 80, height: height - 180, columns: columns, rows: rows)
        for row in 0..<rows {
            out += CorpusRawPDF.text("Item \(page).\(row + 1)", x: 44, y: 95 + Double(row) * rh, size: 8, font: "F2")
            for col in 1..<columns {
                let x = 48 + Double(col) * cw, y = 98 + Double(row) * rh
                if v == 0 || v == 3 {
                    out += "0 G 1 w \(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) 10 10 re S\n"
                    if (row + col + page) % 3 == 0 { out += "\(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) m \(CorpusRawPDF.number(x + 10)) \(CorpusRawPDF.number(y + 10)) l S\n" }
                } else {
                    out += CorpusRawPDF.text("\((row * col + page) % (v == 2 ? 100 : 5) + 1)", x: x, y: y, size: 10, font: "F3")
                }
            }
        }
        return out
    }

    static func calendar(_ v: Int, page: Int, width: Double, height: Double) -> String {
        let rows = v == 1 || v == 3 ? 10 : 6
        let cols = v == 3 ? 2 : 7
        let cw = (width - 80) / Double(cols), rh = (height - 160) / Double(rows)
        var out = CorpusRawPDF.text("Synthetic 2028 / month or week \(page)", x: 42, y: height - 85, size: 14, font: "F2")
        out += grid(x: 40, y: 55, width: width - 80, height: height - 160, columns: cols, rows: rows)
        for row in 0..<rows { for col in 0..<cols {
            let day = row * cols + col + 1
            let maxDay = [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][(page - 1) % 12]
            if day <= maxDay || v == 1 || v == 3 {
                let x = 45 + Double(col) * cw, y = height - 125 - Double(row) * rh
                out += CorpusRawPDF.text(v == 1 || v == 3 ? "\(8 + row):00 slot \(col + 1)" : "\(day)", x: x, y: y, size: 10, font: "F3")
                if (day + page) % 4 == 0 { out += CorpusRawPDF.text("Sample review", x: x, y: y - 18, size: 8) }
            }
        } }
        return out
    }

    static func route(_ v: Int, page: Int, width: Double, height: Double) -> String {
        let count = 8 + v * 3
        var points: [(Double, Double)] = []
        for i in 0..<count { points.append((80 + Double((i * 139 + page * 37) % Int(width - 180)), 180 + Double((i * 113 + v * 17) % Int(height - 320)))) }
        var out = "0.85 G 0.5 w\n" + grid(x: 50, y: 150, width: width - 100, height: height - 270, columns: 8, rows: 8)
        out += "0.15 0.35 0.6 RG 3 w\n"
        for i in 0..<count {
            let (x, y) = points[i], next = points[(i + 1 + v) % count]
            out += "\(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) m \(CorpusRawPDF.number(next.0)) \(CorpusRawPDF.number(next.1)) l S\n"
            if v == 1 && i % 2 == 0 {
                let branch = points[(i + 3) % count]
                out += "0.7 0.2 0.2 RG \(CorpusRawPDF.number(x)) \(CorpusRawPDF.number(y)) m \(CorpusRawPDF.number(branch.0)) \(CorpusRawPDF.number(branch.1)) l S 0.15 0.35 0.6 RG\n"
            }
        }
        for (i, point) in points.enumerated() {
            out += "1 0.8 0.1 rg \(CorpusRawPDF.number(point.0 - 4)) \(CorpusRawPDF.number(point.1 - 4)) 8 8 re f 0 g\n"
            out += CorpusRawPDF.text("N\(page).\(i + 1)", x: point.0 + 7, y: point.1 + 5, size: 8)
        }
        out += CorpusRawPDF.text("Legend: synthetic stops and routes; no geographic navigation data.", x: 42, y: 86, size: 10, font: "F2")
        return out
    }
}
