import Foundation
import ImageIO
#if T056_HOSTED_TESTS
@testable import LDUPdf
#endif

/// Open Packaging Conventions metadata for the supported Transitional subset.
nonisolated struct ConversionOOXMLOPC {
    private typealias Package = ConversionOOXMLPackage

    private static let typesNS = "http://schemas.openxmlformats.org/package/2006/content-types"
    private static let packageRels = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let office = "http://schemas.openxmlformats.org/officeDocument/2006/"
    private static let officeRels = office + "relationships/"
    private static let coreRel = packageRels + "/metadata/core-properties"
    private static let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let excel = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    private static let powerPoint = "http://schemas.openxmlformats.org/presentationml/2006/main"
    private static let drawing = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let coreNS = "http://schemas.openxmlformats.org/package/2006/metadata/core-properties"

    private enum Part: String, CaseIterable {
        case relationship = "application/vnd.openxmlformats-package.relationships+xml"
        case genericXML = "application/xml"
        case core = "application/vnd.openxmlformats-package.core-properties+xml"
        case extended = "extended-properties"
        case custom = "custom-properties"
        case png = "image/png"
        case jpeg = "image/jpeg"
        case document = "wordprocessingml.document.main"
        case wordStyles = "wordprocessingml.styles"
        case numbering = "wordprocessingml.numbering"
        case settings = "wordprocessingml.settings"
        case fontTable = "wordprocessingml.fontTable"
        case webSettings = "wordprocessingml.webSettings"
        case header = "wordprocessingml.header"
        case footer = "wordprocessingml.footer"
        case workbook = "spreadsheetml.sheet.main"
        case worksheet = "spreadsheetml.worksheet"
        case sharedStrings = "spreadsheetml.sharedStrings"
        case excelStyles = "spreadsheetml.styles"
        case presentation = "presentationml.presentation.main"
        case slide = "presentationml.slide"
        case slideLayout = "presentationml.slideLayout"
        case slideMaster = "presentationml.slideMaster"
        case presentationProperties = "presentationml.presProps"
        case viewProperties = "presentationml.viewProps"
        case tableStyles = "presentationml.tableStyles"
        case theme

        var mime: String {
            rawValue.contains("/") ? rawValue : "application/vnd.openxmlformats-officedocument.\(rawValue)+xml"
        }

        var root: ConversionOOXMLXML.Name? {
            let (local, namespace): (String, String)
            switch self {
            case .relationship: (local, namespace) = ("Relationships", packageRels)
            case .core: (local, namespace) = ("coreProperties", coreNS)
            case .extended, .custom: (local, namespace) = ("Properties", office + rawValue)
            case .document: (local, namespace) = ("document", word)
            case .wordStyles: (local, namespace) = ("styles", word)
            case .numbering: (local, namespace) = ("numbering", word)
            case .settings: (local, namespace) = ("settings", word)
            case .fontTable: (local, namespace) = ("fonts", word)
            case .webSettings: (local, namespace) = ("webSettings", word)
            case .header: (local, namespace) = ("hdr", word)
            case .footer: (local, namespace) = ("ftr", word)
            case .workbook: (local, namespace) = ("workbook", excel)
            case .worksheet: (local, namespace) = ("worksheet", excel)
            case .sharedStrings: (local, namespace) = ("sst", excel)
            case .excelStyles: (local, namespace) = ("styleSheet", excel)
            case .presentation: (local, namespace) = ("presentation", powerPoint)
            case .slide: (local, namespace) = ("sld", powerPoint)
            case .slideLayout: (local, namespace) = ("sldLayout", powerPoint)
            case .slideMaster: (local, namespace) = ("sldMaster", powerPoint)
            case .presentationProperties: (local, namespace) = ("presentationPr", powerPoint)
            case .viewProperties: (local, namespace) = ("viewPr", powerPoint)
            case .tableStyles: (local, namespace) = ("tblStyleLst", drawing)
            case .theme: (local, namespace) = ("theme", drawing)
            case .genericXML, .png, .jpeg: return nil
            }
            return .init(local: local, namespace: namespace)
        }

        var family: ConversionOOXMLPackage.Family? {
            switch self {
            case .document: .word
            case .workbook: .excel
            case .presentation: .powerPoint
            default: nil
            }
        }
    }

    private static let byMIME = Dictionary(uniqueKeysWithValues: Part.allCases.map { ($0.mime, $0) })
    private static let images: Set<Part> = [.png, .jpeg]
    fileprivate static let relationshipNamespace = String(officeRels.dropLast())

    fileprivate static func referenceKind(_ name: ConversionOOXMLXML.Name) -> (attribute: String, kind: String)? {
        switch (name.namespace, name.local) {
        case (excel, "sheet"): ("id", "worksheet")
        case (powerPoint, "sldId"): ("id", "slide")
        case (powerPoint, "sldMasterId"): ("id", "slideMaster")
        case (powerPoint, "sldLayoutId"): ("id", "slideLayout")
        case (word, "headerReference"): ("id", "header")
        case (word, "footerReference"): ("id", "footer")
        case (drawing, "blip"): ("embed", "image")
        default: nil
        }
    }

    let family: ConversionOOXMLPackage.Family
    let mainPart: String
    let contentTypes: [String: String]
    let relationships: [String: [String: ConversionOOXMLPackage.Relationship]]

    init(parts: [String: Data], safePoint: () throws -> Void) throws {
        guard let manifest = parts[Package.manifest], parts[Package.rootRelationships] != nil else {
            throw OperationError(code: .unsupportedContent)
        }
        let types = try Self.readTypes(manifest, names: Set(parts.keys), safePoint: safePoint)
        var links: [String: [String: Package.Relationship]] = [:]
        var relationshipCount = 0

        for name in types.keys.sorted() {
            try safePoint()
            guard let type = types[name], let data = parts[name] else {
                throw OperationError(code: .unsupportedContent)
            }
            if let owner = try Self.relationshipOwner(name) {
                guard type == .relationship,
                      owner.isEmpty || (types[owner]?.root != nil && types[owner] != .relationship) else {
                    throw OperationError(code: .unsupportedContent)
                }
                let ownerLinks = try Self.readRelationships(data, owner: owner, types: types, safePoint: safePoint)
                relationshipCount += ownerLinks.count
                guard relationshipCount <= 1024 else { throw OperationError(code: .resourceLimit) }
                links[owner] = ownerLinks
            }
        }

        var imagePixels = 0
        for name in types.keys.sorted() {
            try safePoint()
            guard let type = types[name], let data = parts[name], type != .relationship else { continue }
            imagePixels += try Self.checkPart(data, name: name, type: type, links: links[name] ?? [:], safePoint: safePoint)
            guard imagePixels <= 32_000_000 else { throw OperationError(code: .resourceLimit) }
        }

        guard let main = links[""]?.values.first(where: { $0.kind == "officeDocument" })?.target,
              let detectedFamily = types[main]?.family else {
            throw OperationError(code: .unsupportedContent)
        }
        var reachable: Set<String> = [""]
        var pending = [""]
        while let owner = pending.popLast() {
            try safePoint()
            if let outgoing = links[owner] {
                for relationship in outgoing.values where reachable.insert(relationship.target).inserted {
                    pending.append(relationship.target)
                }
            }
        }
        guard types.allSatisfy({ $0.value == .relationship || reachable.contains($0.key) }),
              links.keys.allSatisfy({ reachable.contains($0) }) else {
            throw OperationError(code: .unsupportedContent)
        }
        self.family = detectedFamily
        self.mainPart = main
        self.relationships = links
        var mimes = types.mapValues(\.mime)
        mimes[Package.manifest] = Part.genericXML.mime
        self.contentTypes = mimes
    }

    private static func readTypes(_ data: Data, names: Set<String>,
                                  safePoint: () throws -> Void) throws -> [String: Part] {
        let root = ConversionOOXMLXML.Name(local: "Types", namespace: typesNS)
        let children = try ConversionOOXMLXML.read(data, root: root, metadata: true, safePoint: safePoint)
        var defaults: [String: Part] = [:]
        var overrides: [String: Part] = [:]
        for child in children {
            try safePoint()
            guard child.name.namespace == typesNS, child.attributes.count == 2,
                  let mime = child.attributes["ContentType"], let type = byMIME[mime] else {
                throw OperationError(code: .unsupportedContent)
            }
            switch child.name.local {
            case "Default":
                guard let value = child.attributes["Extension"], (1...32).contains(value.utf8.count),
                      value.utf8.allSatisfy({ Package.isNameByte($0) && $0 != 46 }),
                      defaults.updateValue(type, forKey: value.lowercased()) == nil else {
                    throw OperationError(code: .unsupportedContent)
                }
            case "Override":
                guard let partName = child.attributes["PartName"], partName.hasPrefix("/") else {
                    throw OperationError(code: .unsupportedContent)
                }
                let path = String(partName.dropFirst())
                try Package.validatePartName(path)
                guard path != Package.manifest, names.contains(path), overrides.updateValue(type, forKey: path) == nil else {
                    throw OperationError(code: .unsupportedContent)
                }
            default:
                throw OperationError(code: .unsupportedContent)
            }
        }

        var resolved: [String: Part] = [:]
        for name in names where name != Package.manifest {
            let byExtension = name.split(separator: "/").last.flatMap { leaf in
                leaf.lastIndex(of: ".").flatMap { defaults[leaf[leaf.index(after: $0)...].lowercased()] }
            }
            guard let type = overrides[name] ?? byExtension, type != .genericXML else {
                throw OperationError(code: .unsupportedContent)
            }
            resolved[name] = type
        }
        return resolved
    }

    private static func relationshipOwner(_ name: String) throws -> String? {
        if name == Package.rootRelationships { return "" }
        let components = name.split(separator: "/")
        let reserved = components.dropLast().indices.filter { components[$0].lowercased() == "_rels" }
        let hasRelsExtension = name.lowercased().hasSuffix(".rels")
        if reserved.isEmpty && !hasRelsExtension { return nil }
        guard reserved == [components.count - 2], components[components.count - 2] == "_rels",
              let leaf = components.last, leaf.hasSuffix(".rels") else {
            throw OperationError(code: .unsupportedContent)
        }
        let owner = (Array(components.dropLast(2)) + [leaf.dropLast(5)]).joined(separator: "/")
        try Package.validatePartName(owner)
        return owner
    }

    private static func readRelationships(_ data: Data, owner: String, types: [String: Part],
                                          safePoint: () throws -> Void) throws -> [String: Package.Relationship] {
        let root = ConversionOOXMLXML.Name(local: "Relationships", namespace: packageRels)
        let children = try ConversionOOXMLXML.read(data, root: root, metadata: true, safePoint: safePoint)
        var links: [String: Package.Relationship] = [:]
        var rootKinds = Set<String>()
        for child in children {
            try safePoint()
            let mode = child.attributes["TargetMode"]
            guard child.name == .init(local: "Relationship", namespace: packageRels),
                  child.attributes.count == (mode == nil ? 3 : 4),
                  let id = child.attributes["Id"], validID(id), links[id] == nil,
                  let type = child.attributes["Type"], let target = child.attributes["Target"] else {
                throw OperationError(code: .unsupportedContent)
            }
            let path = try Package.resolveTarget(target, owner: owner)
            guard let targetType = types[path] else { throw OperationError(code: .unsupportedContent) }
            let kind = try relationshipKind(type, mode: mode, ownerType: types[owner]?.mime, targetType: targetType.mime)
            guard !owner.isEmpty || rootKinds.insert(kind).inserted else {
                throw OperationError(code: .unsupportedContent)
            }
            links[id] = .init(kind: kind, target: path)
        }
        return links
    }

    private static func validID(_ id: String) -> Bool {
        guard (1...128).contains(id.utf8.count), let first = id.utf8.first,
              first == 95 || (65...90).contains(first) || (97...122).contains(first) else { return false }
        return id.utf8.allSatisfy(Package.isNameByte)
    }

    static func relationshipKind(_ type: String, mode: String?, ownerType: String?, targetType: String) throws -> String {
        guard mode == nil || mode == "Internal", type.utf8.count <= 200,
              let target = byMIME[targetType] else {
            throw OperationError(code: .unsupportedContent)
        }
        if ownerType == nil, type == coreRel, target == .core { return "core-properties" }
        guard type.hasPrefix(officeRels) else { throw OperationError(code: .unsupportedContent) }

        let kind = String(type.dropFirst(officeRels.count))
        let owner = ownerType.flatMap { byMIME[$0] }
        let permitted: Bool
        if ownerType == nil {
            switch kind {
            case "officeDocument": permitted = target.family != nil
            case "extended-properties": permitted = target == .extended
            case "custom-properties": permitted = target == .custom
            default: permitted = false
            }
        } else {
            guard let owner else { throw OperationError(code: .unsupportedContent) }
            permitted = permits(kind, from: owner, to: target)
        }
        guard permitted else { throw OperationError(code: .unsupportedContent) }
        return kind
    }

    private static func permits(_ kind: String, from owner: Part, to target: Part) -> Bool {
        switch kind {
        case "styles": (owner == .document && target == .wordStyles) || (owner == .workbook && target == .excelStyles)
        case "numbering": owner == .document && target == .numbering
        case "settings": owner == .document && target == .settings
        case "fontTable": owner == .document && target == .fontTable
        case "webSettings": owner == .document && target == .webSettings
        case "header": owner == .document && target == .header
        case "footer": owner == .document && target == .footer
        case "worksheet": owner == .workbook && target == .worksheet
        case "sharedStrings": owner == .workbook && target == .sharedStrings
        case "slide": owner == .presentation && target == .slide
        case "slideLayout": (owner == .slide || owner == .slideMaster) && target == .slideLayout
        case "slideMaster": (owner == .presentation || owner == .slideLayout) && target == .slideMaster
        case "theme": [.document, .workbook, .presentation, .slideMaster].contains(owner) && target == .theme
        case "presProps": owner == .presentation && target == .presentationProperties
        case "viewProps": owner == .presentation && target == .viewProperties
        case "tableStyles": owner == .presentation && target == .tableStyles
        case "image":
            [.document, .header, .footer, .slide, .slideLayout, .slideMaster].contains(owner) && images.contains(target)
        default: false
        }
    }

    private static func checkPart(_ data: Data, name: String, type: Part, links: [String: Package.Relationship],
                                  safePoint: () throws -> Void) throws -> Int {
        switch type {
        case .png:
            guard name.lowercased().hasSuffix(".png"), data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
                throw OperationError(code: .unsupportedContent)
            }
        case .jpeg:
            guard (name.lowercased().hasSuffix(".jpg") || name.lowercased().hasSuffix(".jpeg")),
                  data.starts(with: [255, 216, 255]) else {
                throw OperationError(code: .unsupportedContent)
            }
        case .relationship, .genericXML:
            throw OperationError(code: .unsupportedContent)
        default:
            guard name.lowercased().hasSuffix(".xml"), let root = type.root else {
                throw OperationError(code: .unsupportedContent)
            }
            let forbidden: ConversionOOXMLXML.Name? = type == .workbook
                ? .init(local: "externalReferences", namespace: excel) : nil
            _ = try ConversionOOXMLXML.read(data, root: root, metadata: false, forbidden: forbidden, links: links, safePoint: safePoint)
            return 0
        }
        // Ask ImageIO for container metadata only; do not instantiate image pixels.
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let uti = CGImageSourceGetType(source) as String?, uti == (type == .png ? "public.png" : "public.jpeg"),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int, width > 0, height > 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        guard width <= 4096, height <= 4096, width * height <= 16_000_000 else {
            throw OperationError(code: .resourceLimit)
        }
        return width * height
    }
}

/// Parses document parts for XML safety and root identity. Only manifest and
/// relationship XML retain child attributes, which are bounded value records.
private nonisolated final class ConversionOOXMLXML: NSObject, XMLParserDelegate {
    struct Name: Equatable {
        let local: String
        let namespace: String
    }

    struct Element {
        let name: Name
        let attributes: [String: String]
    }

    private static let byteLimit = 512 * 1024
    private static let declaration = #"\A<\?xml[ \t\r\n]+version[ \t\r\n]*=[ \t\r\n]*(?:"1\.0"|'1\.0')"#
        + #"(?:[ \t\r\n]+encoding[ \t\r\n]*=[ \t\r\n]*(?:"(?i:utf-8)"|'(?i:utf-8)'))?"#
        + #"(?:[ \t\r\n]+standalone[ \t\r\n]*=[ \t\r\n]*(?:"(?:yes|no)"|'(?:yes|no)'))?[ \t\r\n]*\?>"#
    private let root: Name
    private let metadata: Bool
    private let forbidden: Name?
    private let links: [String: ConversionOOXMLPackage.Relationship]
    private var prefixBindings: [String: [String]] = [:]
    private var safePoint: (() throws -> Void)?
    private var depth = 0
    private var nodes = 0
    private var namespaces = 0
    private var textBytes = 0
    private var children: [Element] = []
    private var failure: (any Error)?

    private init(root: Name, metadata: Bool, forbidden: Name?, links: [String: ConversionOOXMLPackage.Relationship]) {
        self.root = root
        self.metadata = metadata
        self.forbidden = forbidden
        self.links = links
    }

    static func read(_ data: Data, root: Name, metadata: Bool, forbidden: Name? = nil,
                     links: [String: ConversionOOXMLPackage.Relationship] = [:],
                     safePoint: () throws -> Void) throws -> [Element] {
        try safePoint()
        guard data.count <= byteLimit else { throw OperationError(code: .resourceLimit) }
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let utf8 = data.starts(with: bom) ? Data(data.dropFirst(bom.count)) : data
        guard !utf8.starts(with: bom), let text = String(data: utf8, encoding: .utf8), !utf8.contains(0),
              !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY") else {
            throw OperationError(code: .unsupportedContent)
        }
        if text.hasPrefix("<?xml") {
            guard text.range(of: declaration, options: .regularExpression) != nil else {
                throw OperationError(code: .unsupportedContent)
            }
        }

        let observer = ConversionOOXMLXML(root: root, metadata: metadata, forbidden: forbidden, links: links)
        let parser = XMLParser(data: utf8)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = observer
        let parsed = withoutActuallyEscaping(safePoint) { scoped in
            observer.safePoint = scoped
            defer { observer.safePoint = nil }
            return parser.parse()
        }
        if let failure = observer.failure { throw failure }
        guard parsed, observer.nodes > 0, observer.depth == 0, parser.parserError == nil else {
            throw OperationError(code: .unsupportedContent)
        }
        try safePoint()
        return observer.children
    }

    private func checkpoint(_ parser: XMLParser) -> Bool {
        guard failure == nil else { return false }
        do {
            try safePoint?()
            return true
        } catch {
            failure = error
            parser.abortParsing()
            return false
        }
    }

    private func refuse(_ parser: XMLParser, _ code: OperationErrorCode = .unsupportedContent) {
        guard failure == nil else { return }
        failure = OperationError(code: code)
        parser.abortParsing()
    }

    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        guard checkpoint(parser) else { return }
        depth += 1
        nodes += 1
        guard depth <= 48, nodes <= 20_000, attributes.count <= 64 else {
            refuse(parser, .resourceLimit)
            return
        }
        let name = Name(local: element, namespace: namespaceURI ?? "")
        guard name != forbidden, depth != 1 || (nodes == 1 && name == root) else {
            refuse(parser)
            return
        }
        if metadata {
            let fields = attributes.filter { $0.key != "xmlns" && !$0.key.hasPrefix("xmlns:") }
            if depth == 1 && fields.isEmpty { return }
            guard children.count < 512 else { refuse(parser, .resourceLimit); return }
            guard depth == 2, fields.count <= 4,
                  fields.values.allSatisfy({ $0.utf8.count <= 241 }) else {
                refuse(parser)
                return
            }
            children.append(.init(name: name, attributes: fields))
        } else {
            let refs = attributes.compactMap { key, value -> (String, String)? in
                let parts = key.split(separator: ":", maxSplits: 1)
                guard parts.count == 2,
                      prefixBindings[String(parts[0])]?.last == ConversionOOXMLOPC.relationshipNamespace else { return nil }
                return (String(parts[1]), value)
            }
            if let expected = ConversionOOXMLOPC.referenceKind(name) {
                guard refs.count == 1, let (attribute, id) = refs.first,
                      attribute == expected.attribute, links[id]?.kind == expected.kind else { refuse(parser); return }
            } else if !refs.isEmpty { refuse(parser) }
        }
    }

    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        guard checkpoint(parser) else { return }
        depth -= 1
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        guard checkpoint(parser) else { return }
        namespaces += 1
        if namespaces > 4096 { refuse(parser, .resourceLimit) }
        prefixBindings[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        guard checkpoint(parser), var bindings = prefixBindings[prefix], !bindings.isEmpty else { return }
        bindings.removeLast()
        prefixBindings[prefix] = bindings.isEmpty ? nil : bindings
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard checkpoint(parser) else { return }
        textBytes += string.utf8.count
        if textBytes > Self.byteLimit { refuse(parser, .resourceLimit) }
        if metadata && !string.utf8.allSatisfy({ [9, 10, 13, 32].contains($0) }) { refuse(parser) }
    }

    func parser(_ parser: XMLParser, foundCDATA bytes: Data) {
        guard checkpoint(parser) else { return }
        textBytes += bytes.count
        if textBytes > Self.byteLimit { refuse(parser, .resourceLimit) }
        if metadata { refuse(parser) }
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        refuse(parser)
    }

    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? {
        refuse(parser)
        return nil
    }
}
