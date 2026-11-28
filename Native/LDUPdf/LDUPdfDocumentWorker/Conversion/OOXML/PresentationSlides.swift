import CoreGraphics
import Foundation

nonisolated enum PresentationSlides {
    static let p = "http://schemas.openxmlformats.org/presentationml/2006/main"
    static let a = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let namespaces = "xmlns:p=\"\(p)\" xmlns:a=\"\(a)\" xmlns:r=\"\(r)\""
    static let colorMap = [
        "accent1": "accent1", "accent2": "accent2", "accent3": "accent3", "accent4": "accent4",
        "accent5": "accent5", "accent6": "accent6", "bg1": "lt1", "bg2": "lt2",
        "folHlink": "folHlink", "hlink": "hlink", "tx1": "dk1", "tx2": "dk2"
    ]

    private typealias Failure = PresentationAdapter.Failure

    static func read(_ package: ConversionOOXMLPackage, ordinals: [Int],
                     check: () throws -> Void) throws -> [PresentationAdapter.Slide] {
        guard package.family == .powerPoint else { throw Failure.unsupportedPresentation }
        func xml(_ part: String) throws -> PowerPointXMLElement {
            guard let data = package.parts[part] else { throw Failure.unsupportedPresentation }
            return try PresentationXML.read(data, check: check)
        }
        func onlyLink(_ kind: String, from part: String) throws -> String {
            let matches = package.relationships[part]?.values.filter { $0.kind == kind } ?? []
            guard matches.count == 1, let target = matches.first?.target else { throw Failure.unsupportedPresentation }
            return target
        }
        let main = try xml(package.mainPart)
        try main.expect("p:presentation", ["p:sldMasterIdLst", "p:sldIdLst", "p:sldSz", "p:notesSz"])
        let masters = main.children[0]
        try masters.expect("p:sldMasterIdLst", ["p:sldMasterId"])
        let masterID = masters.children[0]
        try masterID.expect("p:sldMasterId", attributes: ["id", "r:id"])
        let masterPart = try target(masterID, "r:id", kind: "slideMaster", from: package.mainPart, package: package)
        let master = try xml(masterPart)
        try master.expect("p:sldMaster", ["p:cSld", "p:clrMap", "p:sldLayoutIdLst", "p:txStyles"])
        try emptyTree(master.children[0], named: false)
        try master.children[1].expect("p:clrMap", attributes: Set(colorMap.keys))
        guard master.children[1].attributes == colorMap else { throw Failure.unsupportedPresentation }
        let layouts = master.children[2]
        try layouts.expect("p:sldLayoutIdLst", ["p:sldLayoutId"])
        let layoutID = layouts.children[0]
        try layoutID.expect("p:sldLayoutId", attributes: ["id", "r:id"])
        let layoutPart = try target(layoutID, "r:id", kind: "slideLayout", from: masterPart, package: package)
        let layout = try xml(layoutPart)
        try layout.expect("p:sldLayout", ["p:cSld", "p:clrMapOvr"], attributes: ["type", "preserve"])
        guard layout.attributes["type"] == "blank", (layout.attributes["preserve"] ?? "1") == "1",
              try onlyLink("slideMaster", from: layoutPart) == masterPart else { throw Failure.unsupportedPresentation }
        try emptyTree(layout.children[0], named: true)
        try colorOverride(layout.children[1])
        let styles = master.children[3]
        try styles.expect("p:txStyles", ["p:titleStyle", "p:bodyStyle", "p:otherStyle"])
        for child in styles.children { try child.expect(child.name) }

        let theme = try xml(onlyLink("theme", from: masterPart))
        try theme.expect("a:theme", ["a:themeElements"], attributes: ["name"])
        try theme.children[0].expect("a:themeElements", ["a:clrScheme", "a:fontScheme", "a:fmtScheme"])
        // Theme styles are unused: all admitted paints and typography are explicit.
        let list = main.children[1]
        try list.expect("p:sldIdLst", Array(repeating: "p:sldId", count: list.children.count))
        guard (1...64).contains(list.children.count) else { throw Failure.resourceLimit }
        var slideIDs: Set<Int> = []
        let slideParts = try list.children.map { item in
            try item.expect("p:sldId", attributes: ["id", "r:id"])
            let id = try item.integer("id")
            guard (256...2_147_483_647).contains(id), slideIDs.insert(id).inserted else {
                throw Failure.unsupportedPresentation
            }
            return try target(item, "r:id", kind: "slide", from: package.mainPart, package: package)
        }
        guard Set(slideParts).count == slideParts.count else { throw Failure.unsupportedPresentation }
        guard ordinals.allSatisfy({ $0 < slideParts.count }) else { throw Failure.invalidSelection }
        let dimensions = main.children[2]
        try dimensions.expect("p:sldSz", attributes: ["cx", "cy", "type"])
        let size = CGSize(width: try dimensions.emu("cx"), height: try dimensions.emu("cy"))
        guard PresentationAdapter.validSize(size) else { throw Failure.unsupportedGeometry }
        try main.children[3].expect("p:notesSz", attributes: ["cx", "cy"])

        var result: [PresentationAdapter.Slide] = []
        var parsed: [Int: PresentationAdapter.Slide] = [:]
        for ordinal in ordinals {
            try check()
            if let slide = parsed[ordinal] {
                result.append(slide)
                continue
            }
            let part = slideParts[ordinal]
            guard try onlyLink("slideLayout", from: part) == layoutPart else { throw Failure.unsupportedPresentation }
            let root = try xml(part)
            try root.expect("p:sld", ["p:cSld", "p:clrMapOvr"])
            try colorOverride(root.children[1])
            let common = root.children[0]
            try common.expect("p:cSld", ["p:bg", "p:spTree"], attributes: ["name"])
            let background = common.children[0]
            try background.expect("p:bg", ["p:bgPr"])
            let properties = background.children[0]
            try properties.expect("p:bgPr", ["a:solidFill", "a:effectLst"])
            guard try color(properties.children[0]).hex == "FFFFFF" else { throw Failure.unsupportedPresentation }
            try properties.children[1].expect("a:effectLst")
            let tree = common.children[1]
            let nodes = Array(tree.children.dropFirst(2))
            guard nodes.count <= 128, nodes.allSatisfy({ ["p:sp", "p:pic"].contains($0.name) }) else {
                throw Failure.unsupportedPresentation
            }
            try treeHeader(tree, followedBy: nodes.map(\.name))
            var ids: Set<Int> = [1]
            let objects = try nodes.map { node in
                try check()
                let (id, object) = try object(node, size: size, part: part, package: package)
                guard ids.insert(id).inserted else { throw Failure.unsupportedPresentation }
                return object
            }
            let slide = PresentationAdapter.Slide(size: size, objects: objects)
            parsed[ordinal] = slide
            result.append(slide)
        }
        return result
    }

    private static func emptyTree(_ common: PowerPointXMLElement, named: Bool) throws {
        try common.expect("p:cSld", ["p:spTree"], attributes: named ? ["name"] : [])
        try treeHeader(common.children[0], followedBy: [])
    }

    private static func treeHeader(_ tree: PowerPointXMLElement, followedBy names: [String]) throws {
        try tree.expect("p:spTree", ["p:nvGrpSpPr", "p:grpSpPr"] + names)
        let group = tree.children[0]
        try group.expect("p:nvGrpSpPr", ["p:cNvPr", "p:cNvGrpSpPr", "p:nvPr"])
        try group.children[0].expect("p:cNvPr", attributes: ["id", "name"])
        guard group.children[0].attributes["id"] == "1" else { throw Failure.unsupportedPresentation }
        try group.children[1].expect("p:cNvGrpSpPr")
        try group.children[2].expect("p:nvPr")
        try tree.children[1].expect("p:grpSpPr")
    }

    private static func colorOverride(_ node: PowerPointXMLElement) throws {
        try node.expect("p:clrMapOvr", ["a:masterClrMapping"])
        try node.children[0].expect("a:masterClrMapping")
    }

    private static func target(_ node: PowerPointXMLElement, _ attribute: String, kind: String,
                               from owner: String, package: ConversionOOXMLPackage) throws -> String {
        guard let id = node.attributes[attribute], let link = package.relationships[owner]?[id],
              link.kind == kind else { throw Failure.unsupportedPresentation }
        return link.target
    }

    private static func object(_ node: PowerPointXMLElement, size: CGSize, part: String,
                               package: ConversionOOXMLPackage) throws -> (Int, PresentationAdapter.Object) {
        let picture = node.name == "p:pic"
        let text = !picture && node.children.count == 3
        let nonVisual = picture ? "p:nvPicPr" : "p:nvSpPr"
        try node.expect(node.name, picture ? [nonVisual, "p:blipFill", "p:spPr"] :
            [nonVisual, "p:spPr"] + (text ? ["p:txBody"] : []))
        let metadata = node.children[0]
        let marker = picture ? "p:cNvPicPr" : "p:cNvSpPr"
        try metadata.expect(nonVisual, ["p:cNvPr", marker, "p:nvPr"])
        try metadata.children[0].expect("p:cNvPr", attributes: ["id", "name", "descr"])
        let id = try metadata.children[0].integer("id")
        guard id > 1 else { throw Failure.unsupportedPresentation }
        try metadata.children[1].expect(marker, attributes: text ? ["txBox"] : [])
        if text && metadata.children[1].attributes["txBox"] != "1" { throw Failure.unsupportedPresentation }
        try metadata.children[2].expect("p:nvPr")

        let style = node.children[picture ? 2 : 1]
        let fill = text ? "a:noFill" : "a:solidFill"
        try style.expect("p:spPr", ["a:xfrm", "a:prstGeom"] + (picture ? ["a:ln"] : [fill, "a:ln"]))
        let geometry = style.children[1]
        try geometry.expect("a:prstGeom", ["a:avLst"], attributes: ["prst"])
        try geometry.children[0].expect("a:avLst")
        guard let preset = geometry.attributes["prst"], preset == "rect" || (!picture && !text && preset == "ellipse") else {
            throw Failure.unsupportedGeometry
        }
        let bounds = try frame(style.children[0], size: size)
        let line = style.children[picture ? 2 : 3]
        if picture || text || line.children.map(\.name) == ["a:noFill"] {
            try line.expect("a:ln", ["a:noFill"])
            try line.children[0].expect("a:noFill")
        }
        if picture {
            let fill = node.children[1]
            try fill.expect("p:blipFill", ["a:blip", "a:stretch"])
            let image = fill.children[0]
            try image.expect("a:blip", attributes: ["r:embed"])
            try fill.children[1].expect("a:stretch", ["a:fillRect"])
            try fill.children[1].children[0].expect("a:fillRect")
            let imagePart = try target(image, "r:embed", kind: "image", from: part, package: package)
            guard let data = package.parts[imagePart] else { throw Failure.unsupportedPresentation }
            return (id, .picture(bounds, data))
        }
        if text {
            try style.children[2].expect("a:noFill")
            return (id, try textObject(node.children[2], bounds: bounds))
        }
        let stroke = try outline(line, bounds: bounds, size: size)
        return (id, .shape(bounds, preset, try color(style.children[2]), stroke: stroke))
    }

    private static func outline(_ line: PowerPointXMLElement, bounds: CGRect,
                                size: CGSize) throws -> PresentationAdapter.Stroke? {
        if line.children.map(\.name) == ["a:noFill"] { return nil }
        try line.expect("a:ln", ["a:solidFill", "a:prstDash", "a:miter"], attributes: ["w", "algn", "cmpd"])
        let width = try line.emu("w")
        let dash = line.children[1], join = line.children[2]
        try dash.expect("a:prstDash", attributes: ["val"])
        try join.expect("a:miter", attributes: ["lim"])
        guard width > 0, width <= 12, dash.attributes["val"] == "solid", join.attributes["lim"] == "800000",
              (line.attributes["algn"] ?? "ctr") == "ctr", (line.attributes["cmpd"] ?? "sng") == "sng" else {
            throw Failure.unsupportedPresentation
        }
        try PresentationAdapter.requireFrame(bounds.insetBy(dx: -width / 2, dy: -width / 2), on: size)
        return .init(width: width, color: try color(line.children[0]))
    }

    private static func frame(_ transform: PowerPointXMLElement, size: CGSize) throws -> CGRect {
        try transform.expect("a:xfrm", ["a:off", "a:ext"])
        let off = transform.children[0], ext = transform.children[1]
        try off.expect("a:off", attributes: ["x", "y"])
        try ext.expect("a:ext", attributes: ["cx", "cy"])
        let bounds = CGRect(x: try off.emu("x"), y: try off.emu("y"),
                            width: try ext.emu("cx"), height: try ext.emu("cy"))
        try PresentationAdapter.requireFrame(bounds, on: size)
        return bounds
    }

    private static func color(_ fill: PowerPointXMLElement) throws -> PresentationAdapter.Color {
        try fill.expect("a:solidFill", ["a:srgbClr"])
        let color = fill.children[0]
        try color.expect("a:srgbClr", attributes: ["val"])
        guard let value = color.attributes["val"], value.utf8.count == 6,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let rgb = UInt32(value, radix: 16) else { throw Failure.unsupportedPresentation }
        return .init(red: UInt8(rgb >> 16), green: UInt8((rgb >> 8) & 255), blue: UInt8(rgb & 255))
    }

    private static func textObject(_ node: PowerPointXMLElement, bounds: CGRect) throws -> PresentationAdapter.Object {
        try node.expect("p:txBody", ["a:bodyPr", "a:lstStyle", "a:p"])
        let body = node.children[0]
        let bodyAttributes = ["wrap": "none", "lIns": "0", "rIns": "0", "tIns": "0", "bIns": "0"]
        try body.expect("a:bodyPr", ["a:noAutofit"], attributes: Set(bodyAttributes.keys))
        guard body.attributes == bodyAttributes else { throw Failure.unsupportedPresentation }
        try body.children[0].expect("a:noAutofit")
        try node.children[1].expect("a:lstStyle")
        let paragraph = node.children[2]
        try paragraph.expect("a:p", ["a:pPr", "a:r"])
        try paragraph.children[0].expect("a:pPr", attributes: ["algn"])
        guard paragraph.children[0].attributes["algn"] == "l" else { throw Failure.unsupportedPresentation }
        let run = paragraph.children[1]
        try run.expect("a:r", ["a:rPr", "a:t"])
        let style = run.children[0]
        try style.expect("a:rPr", ["a:solidFill", "a:latin"], attributes: ["sz", "b", "i", "spc", "kern"])
        guard style.attributes["b"] == "0", style.attributes["i"] == "0",
              style.attributes["spc"] == "0", style.attributes["kern"] == "0" else {
            throw Failure.unsupportedPresentation
        }
        try style.children[1].expect("a:latin", attributes: ["typeface"])
        guard style.children[1].attributes["typeface"] == "Helvetica" else { throw Failure.unsupportedPresentation }
        let label = run.children[1]
        try label.expect("a:t", text: true)
        return .text(bounds, label.text, CGFloat(try style.integer("sz")) / 100, try color(style.children[0]))
    }
}

private nonisolated struct PowerPointXMLElement {
    let name: String
    let attributes: [String: String]
    var children: [Self] = []
    var text = ""

    func expect(_ name: String, _ children: [String] = [], attributes: Set<String> = [], text: Bool = false) throws {
        guard self.name == name, self.children.map(\.name) == children,
              Set(self.attributes.keys).isSubset(of: attributes),
              text || self.text.utf8.allSatisfy({ [9, 10, 13, 32].contains($0) }) else {
            throw PresentationAdapter.Failure.unsupportedPresentation
        }
    }

    func integer(_ key: String) throws -> Int {
        guard let token = attributes[key], (1...10).contains(token.utf8.count),
              token.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(token) else {
            throw PresentationAdapter.Failure.unsupportedPresentation
        }
        return value
    }

    func emu(_ key: String) throws -> CGFloat { CGFloat(try integer(key)) / 12_700 }
}

/// T056 has already checked the complete OPC inventory and XML envelope.
private nonisolated final class PresentationXML: NSObject, XMLParserDelegate {
    private var prefixes: [String: [String]] = [:]
    private var elements: [PowerPointXMLElement] = []
    private var root: PowerPointXMLElement?
    private var nodes = 0
    private var check: (() throws -> Void)?
    private var error: (any Error)?

    static func read(_ data: Data, check: () throws -> Void) throws -> PowerPointXMLElement {
        try check()
        guard data.count <= 256 * 1024 else { throw PresentationAdapter.Failure.resourceLimit }
        let reader = PresentationXML()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        let success = withoutActuallyEscaping(check) { scoped in
            reader.check = scoped
            defer { reader.check = nil }
            return parser.parse()
        }
        if let error = reader.error { throw error }
        guard success, reader.elements.isEmpty, let root = reader.root else {
            throw PresentationAdapter.Failure.unsupportedPresentation
        }
        return root
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        prefixes[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = prefixes[prefix]?.popLast()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        do {
            try check?()
            nodes += 1
            guard nodes <= 12_000, elements.count < 20 else { throw PresentationAdapter.Failure.resourceLimit }
            let prefix: String
            switch namespaceURI {
            case PresentationSlides.p: prefix = "p"
            case PresentationSlides.a: prefix = "a"
            default: throw PresentationAdapter.Failure.unsupportedPresentation
            }
            var normalized: [String: String] = [:]
            for (key, value) in attributes {
                if key == "xmlns" || key.hasPrefix("xmlns:") { continue }
                let qualified = key.split(separator: ":", omittingEmptySubsequences: false)
                let mapped: String
                if qualified.count == 1 { mapped = key }
                else if qualified.count == 2, prefixes[String(qualified[0])]?.last == PresentationSlides.r {
                    mapped = "r:" + String(qualified[1])
                } else { throw PresentationAdapter.Failure.unsupportedPresentation }
                guard normalized.updateValue(value, forKey: mapped) == nil else {
                    throw PresentationAdapter.Failure.unsupportedPresentation
                }
            }
            elements.append(.init(name: prefix + ":" + name, attributes: normalized))
        } catch {
            self.error = error
            parser.abortParsing()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !elements.isEmpty else { return }
        elements[elements.count - 1].text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) { parser.abortParsing() }
    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard let element = elements.popLast() else { return }
        if elements.isEmpty { root = element }
        else { elements[elements.count - 1].children.append(element) }
    }
}
