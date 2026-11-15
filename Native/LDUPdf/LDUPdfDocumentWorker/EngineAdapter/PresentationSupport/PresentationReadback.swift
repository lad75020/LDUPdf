import CoreGraphics
import Foundation
import PDFKit

/// Independent observation. The existing preservation bridge uses Core Graphics
/// (not the PDFium producer); exact typed graph nodes/decoded streams remain
/// authoritative. No resource repair, output normalization or serializer here.
nonisolated enum PresentationReadback {
    struct Page {
        let streams: [Data]
        let contentShape: Int
        let geometry: [CGRect]
        let explicitBoxes: Set<String>
        let rotation: Int32
        let draws: [PresentationDraw]?
    }
    struct Snapshot {
        let graph: [NSArray]
        let pages: [Page]
        let platform: PDFKitStage.Inventory
        let trailerID: [Data]?
        let keywords: String?
    }
    static func capture(_ bytes: Data, selected: Set<Int>, safePoint: () throws -> Void) throws -> Snapshot {
        try safePoint()
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              !document.isEncrypted, (1...1000).contains(document.numberOfPages) else { throw OperationError(code: .unsupportedContent) }
        let graphData:Data
        do { graphData = try LDUPdfNativeStage.preservation(bytes,password:nil) }
        catch {
            switch (error as NSError).code {
            case 2:throw OperationError(code:.resourceLimit)
            case 5:throw OperationError(code:.unsupportedContent)
            default:throw OperationError(code:.verificationFailed)
            }
        }
        guard let graph = try JSONSerialization.jsonObject(with: graphData) as? [NSArray] else { throw OperationError(code:.verificationFailed) }
        var pages = [Page](), total = 0
        let boxKeys:Set<String> = ["MediaBox","CropBox","BleedBox","TrimBox","ArtBox","Rotate"]
        for i in 0..<document.numberOfPages {
            try safePoint()
            guard let page = document.page(at:i+1), let dictionary = page.dictionary else { throw OperationError(code:.invalidPDF) }
            let pageKeys = try keys(dictionary)
            guard pageKeys.isSubset(of: boxKeys.union(["Type","Parent","Resources","Contents","Annots"])) else { throw OperationError(code:.unsupportedContent) }
            var ancestor:CGPDFDictionaryRef? = dictionary, ancestors = Set<UInt>(), explicit = Set<String>()
            while let current = ancestor {
                guard ancestors.count < 32, ancestors.insert(UInt(bitPattern:current.rawValue)).inserted else { throw OperationError(code:.unsupportedContent) }
                let currentKeys = try keys(current)
                var type:UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(current,"Type",&type),let type,
                      String(cString:type) == (current == dictionary ? "Page" : "Pages") else { throw OperationError(code:.unsupportedContent) }
                if current != dictionary {
                    guard currentKeys.isSubset(of:boxKeys.union(["Type","Parent","Resources","Kids","Count"])) else { throw OperationError(code:.unsupportedContent) }
                }
                explicit.formUnion(currentKeys.intersection(boxKeys))
                var next:CGPDFDictionaryRef?
                if currentKeys.contains("Parent") {
                    guard CGPDFDictionaryGetDictionary(current,"Parent",&next), next != nil else { throw OperationError(code:.unsupportedContent) }
                }
                ancestor = next
            }
            var streams=[Data](), content:CGPDFObjectRef?, shape=0
            func append(_ stream:CGPDFStreamRef) throws {
                try safePoint()
                guard streams.count < 1024, let d=CGPDFStreamGetDictionary(stream),
                      try keys(d).isSubset(of:["Length","Filter","DecodeParms"]) else { throw OperationError(code:.unsupportedContent) }
                var format=CGPDFDataFormat.raw
                guard let decoded=CGPDFStreamCopyData(stream,&format), format == .raw else { throw OperationError(code:.unsupportedContent) }
                let bytes=decoded as Data
                guard bytes.count <= 4*1024*1024, bytes.count <= 16*1024*1024-total else { throw OperationError(code:.resourceLimit) }
                total += bytes.count; streams.append(bytes)
            }
            if CGPDFDictionaryGetObject(dictionary,"Contents",&content), let content {
                if CGPDFObjectGetType(content) == .stream {
                    var stream:CGPDFStreamRef?
                    guard CGPDFObjectGetValue(content,.stream,&stream), let stream else { throw OperationError(code:.unsupportedContent) }
                    shape=1; try append(stream)
                } else {
                    var array:CGPDFArrayRef?
                    guard CGPDFObjectGetValue(content,.array,&array), let array, CGPDFArrayGetCount(array) <= 1024 else { throw OperationError(code:.unsupportedContent) }
                    shape=2
                    for j in 0..<CGPDFArrayGetCount(array) {
                        var stream:CGPDFStreamRef?
                        guard CGPDFArrayGetStream(array,j,&stream), let stream else { throw OperationError(code:.unsupportedContent) }; try append(stream)
                    }
                }
            }
            let boxes:[CGPDFBox] = [.mediaBox,.cropBox,.bleedBox,.trimBox,.artBox]
            let geometry=boxes.map { page.getBoxRect($0) }
            guard geometry.allSatisfy({ r in [r.minX,r.minY,r.width,r.height].allSatisfy(\.isFinite) && r.width > 0 && r.height > 0 }) else { throw OperationError(code:.unsupportedContent) }
            pages.append(.init(streams:streams,contentShape:shape,geometry:geometry,explicitBoxes:explicit,rotation:page.rotationAngle,
                draws:selected.contains(i) ? try PresentationContentScanner.read(page:page,streams:streams,safePoint:safePoint) : nil))
        }
        try safePoint()
        return Snapshot(graph:graph,pages:pages,platform:try PDFKitStage.inventory(bytes,credential:nil),trailerID:try trailerID(document),keywords:try keywords(document))
    }
    /// The PDF stores one Keywords string, not array element boundaries.
    /// Independently prove its exact decoded value and absent/present-empty
    /// semantics instead of trusting PDFKit's delimiter-tokenized projection.
    private static func keywords(_ document: CGPDFDocument) throws -> String? {
        guard let info = document.info, try keys(info).contains("Keywords") else { return nil }
        var value: CGPDFStringRef?
        guard CGPDFDictionaryGetString(info, "Keywords", &value), let value,
              CGPDFStringGetLength(value) <= 131_074,
              let decoded = CGPDFStringCopyTextString(value) else { throw OperationError(code: .fidelityRequiresReview) }
        let text = decoded as String
        guard text.utf8.count <= 65_536 else { throw OperationError(code: .resourceLimit) }
        return text
    }
    // Public Core Graphics reads the actual trailer independently of qpdf's
    // writer/self-proof and of the legacy preservation graph's covered keys.
    private static func trailerID(_ document: CGPDFDocument) throws -> [Data]? {
        guard let values = document.fileIdentifier else { return nil }
        guard CGPDFArrayGetCount(values) == 2 else { throw OperationError(code: .unsupportedContent) }
        return try (0..<2).map { index in
            var value: CGPDFStringRef?
            guard CGPDFArrayGetString(values,index,&value), let value,
                  CGPDFStringGetLength(value) > 0, CGPDFStringGetLength(value) <= 1024,
                  let bytes = CGPDFStringGetBytePtr(value) else { throw OperationError(code: .unsupportedContent) }
            return Data(bytes: bytes,count: CGPDFStringGetLength(value))
        }
    }
    static func keys(_ dictionary:CGPDFDictionaryRef) throws -> Set<String> {
        var names=[String]()
        withUnsafeMutablePointer(to:&names) { pointer in
            CGPDFDictionaryApplyFunction(dictionary,{ key,_,context in
                guard let context else { return }
                let pointer=context.assumingMemoryBound(to:[String].self)
                if pointer.pointee.count <= 10_000 { pointer.pointee.append(String(cString:key)) }
            },pointer)
        }
        guard names.count <= 10_000, Set(names).count == names.count else { throw OperationError(code:.resourceLimit) }; return Set(names)
    }
    static func verify(_ before:Snapshot, _ after:Snapshot, selected:Set<Int>, content:Bool,
                       metadata:MetadataFieldsValue?, crop:PDFRect?, media:PDFRect?,
                       expectedDraws:[Int:[PresentationDraw]], authoredIndices:[Int:Int], safePoint:() throws -> Void) throws {
        func equal(_ value:Bool) throws { if !value { throw OperationError(code:.fidelityRequiresReview) } }
        try equal(before.pages.count == after.pages.count && before.platform.encrypted == after.platform.encrypted &&
            before.platform.lockedWithoutCredential == after.platform.lockedWithoutCredential &&
            before.platform.role == after.platform.role && before.platform.access == after.platform.access)
        try equal(before.trailerID == after.trailerID)
        let attributeKeys:[PDFDocumentAttribute] = [.titleAttribute,.authorAttribute,.subjectAttribute,.keywordsAttribute]
        let oldAttributes=before.platform.attributes.mutableCopy() as! NSMutableDictionary
        let newAttributes=after.platform.attributes.mutableCopy() as! NSMutableDictionary
        if metadata != nil { for key in attributeKeys { oldAttributes.removeObject(forKey:key); newAttributes.removeObject(forKey:key) } }
        try equal(oldAttributes == newAttributes)
        if let metadata {
            try equal(after.keywords == metadata.keywords.map { $0.joined(separator: ", ") })
            let fields:[(PDFDocumentAttribute,Any?)] = [(.titleAttribute,metadata.title),(.authorAttribute,metadata.author),(.subjectAttribute,metadata.subject)]
            for (key,expected) in fields {
                let saved=after.platform.attributes[key]
                // PDFKit omits present-empty Info strings/Keywords from this
                // projection. The raw graph proof below still requires the
                // exact key to be PRESENT and empty, so absence cannot pass.
                if saved == nil, let expected,
                   (expected as? String)?.isEmpty == true || (expected as? [String])?.isEmpty == true { continue }
                if let expected { try equal((saved as? NSObject)?.isEqual(expected) == true) }
                else { try equal(saved == nil) }
            }
        }
        let authored:[Int:PresentationDraw] = Dictionary(uniqueKeysWithValues: authoredIndices.compactMap { page,index in
            expectedDraws[page].flatMap { $0.indices.contains(index) ? (page,$0[index]) : nil }
        })
        try graph(before.graph,after.graph,selected:content ? selected : [],metadata:metadata,authored:authored)
        for i in before.pages.indices {
            try safePoint(); let a=before.pages[i], b=after.pages[i]
            try equal(a.rotation == b.rotation)
            if let crop, selected.contains(i) {
                try equal(b.geometry[1] == rect(crop) && b.geometry[0] == (media.map(rect) ?? a.geometry[0]))
                // Explicit ancillary boxes must stay exact. Implicit defaults
                // follow CropBox under the PDF specification, not a new edit.
                for (index,key) in [(2,"BleedBox"),(3,"TrimBox"),(4,"ArtBox")] {
                    try equal(a.explicitBoxes.contains(key) == b.explicitBoxes.contains(key))
                    if a.explicitBoxes.contains(key) { try equal(a.geometry[index] == b.geometry[index]) }
                    else { try equal(b.geometry[index] == b.geometry[1]) }
                }
            } else { try equal(a.geometry == b.geometry && a.explicitBoxes == b.explicitBoxes) }
            if content && selected.contains(i) {
                guard let actual=b.draws, let expected=expectedDraws[i] else { throw OperationError(code:.verificationFailed) }
                try equal(actual.count == expected.count)
                for j in expected.indices {
                    try equal(authoredIndices[i] == j ? matchesAuthored(actual[j],expected[j]) : actual[j] == expected[j])
                }
            } else {
                try equal(a.contentShape == b.contentShape && a.streams == b.streams)
                if crop == nil || !selected.contains(i) { try equal(before.platform.pages[i] == after.platform.pages[i]) }
                else { try equal(before.platform.pages[i].text == after.platform.pages[i].text) }
            }
        }
    }
    /// Only newly authored color/opacity numbers use the public API's 8-bit
    /// quantization. PDFium may serialize 128/255 as 0.501961. The half-unit
    /// at six decimal places bound applies ONLY to this intended new payload;
    /// every retained draw/resource still compares exactly.
    static func matchesAuthored(_ actual:PresentationDraw,_ expected:PresentationDraw)->Bool {
        actual.tag == expected.tag && actual.rectangle == expected.rectangle && actual.text == expected.text &&
        actual.origin == expected.origin && actual.fontSize == expected.fontSize &&
        actual.color.count == 3 && expected.color.count == 3 &&
        zip(actual.color,expected.color).allSatisfy { abs($0-$1) <= 0.0000005 } && abs(actual.alpha-expected.alpha) <= 0.0000005
    }
    static func rect(_ value:PDFRect)->CGRect { CGRect(x:value.x,y:value.y,width:value.width,height:value.height) }

    /// Every existing graph entry stays EXACT. The only delta is explicit Info
    /// fields or validated, additive resources on selected content pages. This
    /// is a comparison, never an application/repair pass.
    private static func graph(_ a:[NSArray],_ b:[NSArray],selected:Set<Int>,metadata:MetadataFieldsValue?,authored:[Int:PresentationDraw]) throws {
        guard a.count == b.count else { throw OperationError(code:.fidelityRequiresReview) }
        for (left,right) in zip(a,b) {
            guard left.count >= 2, left.count == right.count, let kind=left[0] as? String, kind == right[0] as? String else { throw OperationError(code:.fidelityRequiresReview) }
            if kind == "Info", let metadata {
                let old = dictionary(left[1]) ?? (isAbsent(left[1]) ? [:] : nil)
                let new = dictionary(right[1]) ?? (isAbsent(right[1]) ? [:] : nil)
                guard let old, let new else { throw OperationError(code:.fidelityRequiresReview) }
                let selected:Set<String> = ["Title","Author","Subject","Keywords"]
                guard old.filter({ !selected.contains($0.key) }) == new.filter({ !selected.contains($0.key) }) else { throw OperationError(code:.fidelityRequiresReview) }
                for (key,value) in [("Title",metadata.title),("Author",metadata.author),("Subject",metadata.subject)] {
                    try stringPresence(new[key],expected:value)
                }
                // Native PDFKit keywords array and raw PDF string presence are
                // both inspected. [] means a present empty PDF string; nil absent.
                if metadata.keywords == nil { guard new["Keywords"] == nil else { throw OperationError(code:.fidelityRequiresReview) } }
                else {
                    guard let value=new["Keywords"], value.firstObject as? String == "string" else { throw OperationError(code:.fidelityRequiresReview) }
                    if metadata.keywords?.isEmpty == true { try stringPresence(value,expected:"") }
                }
            } else if kind == "Resources", left.count == 3, let ordinal=left[1] as? NSNumber, selected.contains(ordinal.intValue-1) {
                guard ordinal == right[1] as? NSNumber else { throw OperationError(code:.fidelityRequiresReview) }
                try resources(left[2],right[2],target:authored[ordinal.intValue-1])
            } else if !left.isEqual(right) { throw OperationError(code:.fidelityRequiresReview) }
        }
    }
    private static func stringPresence(_ node:NSArray?,expected:String?) throws {
        if let expected {
            guard let node, node.count == 2, node[0] as? String == "string", let encoded=node[1] as? String,
                  let data=Data(base64Encoded:encoded) else { throw OperationError(code:.fidelityRequiresReview) }
            // Compare decoded PDF text through PDFKit above; here assert absent
            // versus present-empty without pretending UTF-16/PDFDocEncoding bytes
            // equal UTF-8. Empty is zero text bytes (or an empty UTF-16 BOM), never a missing key.
            if expected.isEmpty && !data.isEmpty && data != Data([0xfe,0xff]) && data != Data([0xff,0xfe]) {
                throw OperationError(code:.fidelityRequiresReview)
            }
        } else if node != nil { throw OperationError(code:.fidelityRequiresReview) }
    }
    private static func isAbsent(_ value:Any)->Bool { (value as? NSArray)?.isEqual(to:["absent"]) == true }
    static func dictionary(_ value:Any)->[String:NSArray]? {
        guard let node=value as? NSArray,node.count == 2,node[0] as? String == "dictionary",let pairs=node[1] as? [NSArray] else { return nil }
        var result=[String:NSArray]()
        for pair in pairs {
            guard pair.count == 2,let name=pair[0] as? String,let value=pair[1] as? NSArray,result.updateValue(value,forKey:name) == nil else { return nil }
        }; return result
    }
    private static func resources(_ left:Any,_ right:Any,target:PresentationDraw?) throws {
        guard let old=dictionary(left) ?? (isAbsent(left) ? [:] : nil), let new=dictionary(right) ?? (isAbsent(right) ? [:] : nil) else { throw OperationError(code:.fidelityRequiresReview) }
        for key in Set(old.keys).union(new.keys) {
            if let a=old[key], let b=new[key], a.isEqual(b) { continue }
            if ["Font","ExtGState","Properties"].contains(key) {
                guard let added=new[key].flatMap(dictionary), let retained=old[key].flatMap(dictionary) ?? (old[key] == nil ? [:] : nil),
                      retained.allSatisfy({ name,value in added[name].map { value.isEqual($0) } == true }) else { throw OperationError(code:.fidelityRequiresReview) }
                for name in Set(added.keys).subtracting(retained.keys) { try addedResource(added[name]!,category:key,target:target) }
            } else { throw OperationError(code:.fidelityRequiresReview) }
        }
    }
    private static func addedResource(_ node:NSArray,category:String,target:PresentationDraw?) throws {
        guard let target,let entries=dictionary(node) else { throw OperationError(code:.fidelityRequiresReview) }
        let keys=Set(entries.keys)
        if category == "Font" {
            guard target.text != nil,keys.isSubset(of:["Type","Subtype","BaseFont","Encoding"]),
                  entries["Type"]?.isEqual(to:["name","Font"]) == true,
                  entries["Subtype"]?.isEqual(to:["name","Type1"]) == true,
                  entries["BaseFont"]?.isEqual(to:["name","Helvetica"]) == true else { throw OperationError(code:.fidelityRequiresReview) }
            if let encoding=entries["Encoding"], !encoding.isEqual(to:["name","WinAnsiEncoding"]) { throw OperationError(code:.fidelityRequiresReview) }
        } else if category == "ExtGState" {
            // PDFium emits this opaque identity wrapper before the marked
            // draw, then applies the separate intended paint opacity. Admit
            // only its exact closed shape; the scanner/matchesAuthored still
            // prove the actual tagged draw's alpha. Retained resources/draws
            // remain exact, and no arbitrary new ca value is admitted here.
            let identityKeys:Set<String> = ["BM","CA","ca"]
            func identityNumber(_ value:NSArray?) -> Bool {
                guard let value,value.count == 2,value[0] as? String == "number",let n=value[1] as? NSNumber,
                      CFGetTypeID(n) != CFBooleanGetTypeID() else { return false }
                return n.doubleValue == 1
            }
            if (keys == identityKeys || keys == identityKeys.union(["Type"])),
               entries["BM"]?.isEqual(to:["name","Normal"]) == true,
               identityNumber(entries["CA"]),identityNumber(entries["ca"]),
               entries["Type"] == nil || entries["Type"]?.isEqual(to:["name","ExtGState"]) == true { return }
            guard keys.isSubset(of:["Type","BM","ca","CA"]) else { throw OperationError(code:.fidelityRequiresReview) }
            for (key,value) in entries {
                if key == "BM" || key == "Type" {
                    let expected=key == "BM" ? "Normal" : "ExtGState"
                    guard value.isEqual(to:["name",expected]) else { throw OperationError(code:.fidelityRequiresReview) }
                } else {
                    guard value.count == 2,value[0] as? String == "number",let n=value[1] as? NSNumber,n.doubleValue > 0,n.doubleValue <= 1,
                          (key == "CA" && n.doubleValue == 1) || abs(n.doubleValue-target.alpha) <= 0.0000005 else { throw OperationError(code:.fidelityRequiresReview) }
                }
            }
        } else {
            guard keys == ["Tag"],let value=entries["Tag"],value.count == 2,value[0] as? String == "string",
                  let encoded=value[1] as? String,let bytes=Data(base64Encoded:encoded),
                  let text=String(data:bytes,encoding:.ascii),text == target.tag else { throw OperationError(code:.fidelityRequiresReview) }
            // Public setter uses our ASCII namespace. The scanner independently
            // resolves the ACTUAL BDC reference and verifies this exact tag.
        }
    }
}
