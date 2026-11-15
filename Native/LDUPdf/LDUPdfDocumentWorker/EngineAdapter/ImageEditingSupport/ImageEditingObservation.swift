import CoreGraphics
import CryptoKit
import Foundation

nonisolated struct T034Matrix: Sendable, Equatable {
    let v: [Double]
    static let identity = try! T034Matrix([1,0,0,1,0,0])
    init(_ v: [Double]) throws {
        guard v.count == 6, v.allSatisfy({ $0.isFinite && abs($0) <= 10_000_000 }),
              abs(v[0]*v[3]-v[1]*v[2]) >= 0.00000001 else { throw OperationError(code: .unsupportedContent) }
        self.v = v
    }
    func point(_ x: Double, _ y: Double) -> PDFPoint { PDFPoint(x: v[0]*x+v[2]*y+v[4], y: v[1]*x+v[3]*y+v[5]) }
    func quad(_ r: PDFRect) -> PDFQuad {
        PDFQuad(lowerLeft: point(r.x,r.y), lowerRight: point(r.x+r.width,r.y),
            upperRight: point(r.x+r.width,r.y+r.height), upperLeft: point(r.x,r.y+r.height))
    }
    func concatenating(_ b: T034Matrix) throws -> T034Matrix {
        let a = v, b = b.v
        return try T034Matrix([a[0]*b[0]+a[2]*b[1],a[1]*b[0]+a[3]*b[1],a[0]*b[2]+a[2]*b[3],a[1]*b[2]+a[3]*b[3],
            a[0]*b[4]+a[2]*b[5]+a[4],a[1]*b[4]+a[3]*b[5]+a[5]])
    }
    func inverse() throws -> T034Matrix {
        let a=v, d=a[0]*a[3]-a[1]*a[2]
        return try T034Matrix([a[3]/d,-a[1]/d,-a[2]/d,a[0]/d,(a[2]*a[5]-a[3]*a[4])/d,(a[1]*a[4]-a[0]*a[5])/d])
    }
    func near(_ other: T034Matrix) -> Bool { zip(v,other.v).allSatisfy { abs($0-$1) <= 0.00001 * max(1,abs($0),abs($1)) } }
    static func bounds(_ q: PDFQuad) throws -> T034Matrix {
        let ll=q.lowerLeft, lr=q.lowerRight, ul=q.upperLeft, ur=q.upperRight
        let result=try T034Matrix([lr.x-ll.x,lr.y-ll.y,ul.x-ll.x,ul.y-ll.y,ll.x,ll.y])
        let expected=result.point(1,1)
        guard abs(expected.x-ur.x)<0.00001,abs(expected.y-ur.y)<0.00001 else { throw OperationError(code:.unsupportedContent) }
        return result
    }
}

/// Typed Core Graphics graph observations. Retained resources keep dictionary
/// keys, filter/decode metadata, lengths, decoded payloads and native data format.
/// There is no loss waiver, resource reconstruction or producer-supplied oracle.
nonisolated indirect enum T034PDFValue: Sendable, Equatable {
    case null, bool(Bool), integer(Int), real(Double), name(String), string(Data)
    case array([T034PDFValue]), dictionary([String:T034PDFValue]), stream([String:T034PDFValue],Int,Data)
}
nonisolated struct T034ObservedImage: Sendable, Equatable {
    let index: Int
    let objectIndex: Int
    let resourceName: String
    let defaultGraphicsNames: Set<String>
    let matrix: T034Matrix
    let crop: PDFRect
    let width: Int, height: Int
    let gray: Bool, jpeg: Bool
    let payload: Data
    let resourceDigest: String
    let graph: T034PDFValue
    func pixels() throws -> T034Raster.Pixels {
        if jpeg { return try T034Raster.decode(payload,format:.jpeg,width:width,height:height) }
        return try T034Raster.raw(payload,width:width,height:height,gray:gray)
    }
    func contains(_ point: PDFPoint) throws -> Bool {
        let p=try matrix.inverse().point(point.x,point.y)
        return p.x>=crop.x && p.y>=crop.y && p.x<=crop.x+crop.width && p.y<=crop.y+crop.height
    }
}

/// Strict bounded image/text/path content profile; arbitrary retained non-content
/// graphs are compared, never interpreted as commands. No CG/PDFKit graph escapes.
nonisolated enum T034Observation {
    static let unit = PDFRect(x:0,y:0,width:1,height:1)
    struct Page: Equatable {
        let attributes: T034PDFValue
        let resources: [String:T034PDFValue]
        let contents: T034PDFValue
        let geometry: [Double]
        let inheritance: [T034PDFValue]
    }
    struct Document {
        let catalog: T034PDFValue, info: T034PDFValue
        let pages: [Page]
        let images: [T034ObservedImage]
        let layers: [Layer]
    }
    enum Layer: Equatable { case image, retained(T033ContentObserver.Mark) }
    static func hash(_ data: Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
    static func observe(_ bytes: Data, selectedPage: Int, safePoint: () throws -> Void) throws -> Document {
        guard !bytes.isEmpty, bytes.count<=WorkerTransportCodec.maximumStageBytes,
              let provider=CGDataProvider(data:bytes as CFData),let document=CGPDFDocument(provider),!document.isEncrypted,
              (1...1000).contains(document.numberOfPages),selectedPage>=0,selectedPage<document.numberOfPages,
              let catalog=document.catalog else { throw OperationError(code:.unsupportedContent) }
        var budget=Budget()
        // Graphs with page-reference cycles outside Pages (outlines/actions/etc.)
        // currently refuse, rather than erase or normalize them.
        let catalogValue=try dictionary(catalog,skip:["Pages"],budget:&budget)
        let info=try document.info.map { T034PDFValue.dictionary(try dictionary($0,skip:[],budget:&budget)) } ?? .null
        var pages:[Page]=[]
        var identities:[CGPDFStreamRef]=[]
        for i in 1...document.numberOfPages {
            try safePoint()
            guard let page=document.page(at:i), let pageDictionary=page.dictionary else { throw OperationError(code:.invalidPDF) }
            let inheritance = try validateParents(pageDictionary)
            let resources=try inheritedDictionary(pageDictionary,key:"Resources")
            if let resources { try collectIdentities(resources,&identities,depth:0) }
            let values=try resources.map { try dictionary($0,skip:[],budget:&budget) } ?? [:]
            let attributes=try dictionary(pageDictionary,skip:["Parent","Contents","Resources"],budget:&budget)
            var contents:CGPDFObjectRef?
            let contentValue: T034PDFValue
            if CGPDFDictionaryGetObject(pageDictionary,"Contents",&contents),let contents { contentValue=try value(contents,budget:&budget,depth:0) }
            else { contentValue = .null }
            var geometry:[Double]=[]
            for box in [CGPDFBox.mediaBox,.cropBox,.bleedBox,.trimBox,.artBox] {
                let r=page.getBoxRect(box); geometry += [r.minX,r.minY,r.width,r.height].map(Double.init)
            }
            geometry.append(Double(page.rotationAngle))
            guard geometry.allSatisfy(\.isFinite) else { throw OperationError(code:.unsupportedContent) }
            pages.append(Page(attributes:.dictionary(attributes),resources:values,contents:contentValue,geometry:geometry,inheritance:inheritance))
        }
        guard let selected=document.page(at:selectedPage+1), let selectedDictionary=selected.dictionary,
              let resources=try inheritedDictionary(selectedDictionary,key:"Resources") else { throw OperationError(code:.unsupportedContent) }
        let images=try scan(contents(selectedDictionary),resources:resources,depth:0,budget:&budget,identities:identities,safePoint:safePoint)
        let observed = try T033ContentObserver.observe(selected, safePoint:safePoint, allowImageIdentityGraphics:true)
        let layers: [Layer] = observed.order.map { mark in
            if case .paint(let paint) = mark, paint.kind == "Do" { return .image }
            return .retained(mark)
        }
        guard layers.filter({ $0 == .image }).count == images.count else { throw bad() }
        guard images.count<=512 else { throw OperationError(code:.resourceLimit) }
        return Document(catalog:.dictionary(catalogValue),info:info,pages:pages,images:images,layers:layers)
    }
    struct Budget { var nodes=0, bytes=0 }
    static func dictionary(_ dictionary:CGPDFDictionaryRef,skip:Set<String>,budget:inout Budget,depth:Int=0) throws -> [String:T034PDFValue] {
        guard depth<=20 else { throw OperationError(code:.unsupportedContent) }
        var entries:[(String,CGPDFObjectRef)]=[]
        withUnsafeMutablePointer(to:&entries) { pointer in
            CGPDFDictionaryApplyFunction(dictionary,{ key,object,context in
                let p=context!.assumingMemoryBound(to:[(String,CGPDFObjectRef)].self)
                if p.pointee.count<=4096 { p.pointee.append((String(cString:key),object)) }
            },pointer)
        }
        guard entries.count<=4096 else { throw OperationError(code:.resourceLimit) }
        var result:[String:T034PDFValue]=[:]
        for (key,object) in entries where !skip.contains(key) {
            guard key.utf8.count<=256,result[key]==nil else { throw OperationError(code:.unsupportedContent) }
            result[key]=try value(object,budget:&budget,depth:depth+1)
        }
        return result
    }
    static func value(_ object:CGPDFObjectRef,budget:inout Budget,depth:Int) throws -> T034PDFValue {
        budget.nodes += 1
        guard budget.nodes<=100_000,depth<=20 else { throw OperationError(code:.resourceLimit) }
        switch CGPDFObjectGetType(object) {
        case .null: return .null
        case .boolean: var v:CGPDFBoolean=0; guard CGPDFObjectGetValue(object,.boolean,&v) else { throw bad() }; return .bool(v != 0)
        case .integer: var v:CGPDFInteger=0; guard CGPDFObjectGetValue(object,.integer,&v) else { throw bad() }; return .integer(v)
        case .real: var v:CGPDFReal=0; guard CGPDFObjectGetValue(object,.real,&v),v.isFinite else { throw bad() }; return .real(Double(v))
        case .name:
            var v:UnsafePointer<CChar>?; guard CGPDFObjectGetValue(object,.name,&v),let v else { throw bad() }
            let name=String(cString:v); guard name.utf8.count<=256 else { throw bad() }; return .name(name)
        case .string:
            var v:CGPDFStringRef?; guard CGPDFObjectGetValue(object,.string,&v),let v else { throw bad() }
            let count=CGPDFStringGetLength(v); try spend(count,&budget)
            guard let p=CGPDFStringGetBytePtr(v) else { if count==0 { return .string(Data()) }; throw bad() }
            return .string(Data(bytes:p,count:count))
        case .array:
            var array:CGPDFArrayRef?; guard CGPDFObjectGetValue(object,.array,&array),let array else { throw bad() }
            let count=CGPDFArrayGetCount(array); guard count<=4096 else { throw bad() }
            var result:[T034PDFValue]=[]
            for i in 0..<count { var child:CGPDFObjectRef?; guard CGPDFArrayGetObject(array,i,&child),let child else { throw bad() }; result.append(try value(child,budget:&budget,depth:depth+1)) }
            return .array(result)
        case .dictionary:
            var d:CGPDFDictionaryRef?; guard CGPDFObjectGetValue(object,.dictionary,&d),let d else { throw bad() }
            return .dictionary(try dictionary(d,skip:[],budget:&budget,depth:depth+1))
        case .stream:
            var s:CGPDFStreamRef?; guard CGPDFObjectGetValue(object,.stream,&s),let s else { throw bad() }
            guard let d=CGPDFStreamGetDictionary(s) else { throw bad() }
            var format=CGPDFDataFormat.raw
            guard let data=CGPDFStreamCopyData(s,&format) as Data? else { throw bad() }
            try spend(data.count,&budget)
            return .stream(try dictionary(d,skip:[],budget:&budget,depth:depth+1),Int(format.rawValue),data)
        @unknown default: throw bad()
        }
    }
    static func spend(_ count:Int,_ budget:inout Budget) throws {
        guard count>=0,count<=32*1024*1024-budget.bytes else { throw OperationError(code:.resourceLimit) }; budget.bytes += count
    }
    static func bad() -> OperationError { OperationError(code:.unsupportedContent) }
    static func inheritedDictionary(_ page:CGPDFDictionaryRef,key:String) throws -> CGPDFDictionaryRef? {
        var node=page
        for _ in 0..<32 {
            var value:CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(node,key,&value) { return value }
            var parent:CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(node,"Parent",&parent),let parent else { return nil }; node=parent
        }
        throw bad()
    }
    static func validateParents(_ page:CGPDFDictionaryRef) throws -> [T034PDFValue] {
        var node=page, result:[T034PDFValue]=[]
        for _ in 0..<32 {
            var parent:CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(node,"Parent",&parent),let parent else { return result }
            var budget=Budget()
            let attributes=try dictionary(parent,skip:["Parent","Kids","Resources"],budget:&budget)
            guard Set(attributes.keys).isSubset(of:["Type","Count","MediaBox","CropBox","Rotate"]),attributes["Type"] == .name("Pages") else { throw bad() }
            result.append(.dictionary(attributes)); node=parent
        }
        throw bad()
    }
    static func contents(_ d:CGPDFDictionaryRef) throws -> Data {
        var stream:CGPDFStreamRef?
        if CGPDFDictionaryGetStream(d,"Contents",&stream),let stream { return try contentBytes(stream) }
        var array:CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(d,"Contents",&array),let array else { return Data() }
        let count=CGPDFArrayGetCount(array); guard count<=64 else { throw bad() }
        var result=Data()
        for i in 0..<count {
            var s:CGPDFStreamRef?; guard CGPDFArrayGetStream(array,i,&s),let s else { throw bad() }
            let bytes=try contentBytes(s); guard result.count+bytes.count<2*1024*1024 else { throw bad() }
            result.append(bytes); result.append(10)
        }
        return result
    }
    static func contentBytes(_ stream:CGPDFStreamRef) throws -> Data {
        var format=CGPDFDataFormat.raw
        guard let bytes=CGPDFStreamCopyData(stream,&format) as Data?,format == .raw,bytes.count<=2*1024*1024 else { throw bad() }
        return bytes
    }
    // Per-document ordinal of an ACTUAL stream reference, in deterministic page/
    // resource-name order. Equal pixels in distinct streams do not imply sharing.
    static func collectIdentities(_ resources:CGPDFDictionaryRef,_ identities:inout [CGPDFStreamRef],depth:Int) throws {
        guard depth<=2 else { throw bad() }
        var objects:CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(resources,"XObject",&objects),let objects else { return }
        var entries:[(String,CGPDFStreamRef)]=[]
        withUnsafeMutablePointer(to:&entries) { pointer in
            CGPDFDictionaryApplyFunction(objects,{ key,object,context in
                var stream:CGPDFStreamRef?
                if CGPDFObjectGetValue(object,.stream,&stream),let stream {
                    let p=context!.assumingMemoryBound(to:[(String,CGPDFStreamRef)].self)
                    if p.pointee.count<=512 { p.pointee.append((String(cString:key),stream)) }
                }
            },pointer)
        }
        guard entries.count<=512 else { throw bad() }
        for (_,stream) in entries.sorted(by:{$0.0<$1.0}) {
            if identities.contains(stream) { continue }
            guard identities.count<1024 else { throw bad() }; identities.append(stream)
            var nested:CGPDFDictionaryRef?
            guard let streamDictionary=CGPDFStreamGetDictionary(stream) else { throw bad() }
            if CGPDFDictionaryGetDictionary(streamDictionary,"Resources",&nested),let nested {
                try collectIdentities(nested,&identities,depth:depth+1)
            }
        }
    }
    typealias Lexeme = T033ContentObserver.Token
    static func lex(_ bytes:Data) throws -> [Lexeme] { try T033ContentObserver.tokens(bytes) }
    struct GraphicsState { var matrix=T034Matrix.identity; var clip:PDFRect?; var defaultGraphicsNames=Set<String>() }
    static func scan(_ bytes:Data,resources:CGPDFDictionaryRef,depth:Int,budget:inout Budget,
        identities:[CGPDFStreamRef],safePoint:() throws -> Void) throws -> [T034ObservedImage] {
        guard depth<=1 else { throw bad() }
        var stack:[GraphicsState]=[], state=GraphicsState(), operands:[Lexeme]=[], images:[T034ObservedImage]=[]
        var rectangle:PDFRect?, clipPending=false, objectIndex=0
        for token in try lex(bytes) {
            try safePoint()
            guard case .op(let op)=token else { operands.append(token); guard operands.count<=6 else { throw bad() }; continue }
            func numbers(_ count:Int) throws -> [Double] {
                guard operands.count==count else { throw bad() }
                return try operands.map { guard case .number(let n)=$0 else { throw bad() }; return n }
            }
            switch op {
            case "q": guard operands.isEmpty,stack.count<32,rectangle==nil else { throw bad() }; stack.append(state)
            case "Q": guard operands.isEmpty,let previous=stack.popLast(),rectangle==nil else { throw bad() }; state=previous
            case "cm": state.matrix=try state.matrix.concatenating(T034Matrix(numbers(6)))
            case "rg", "RG": guard try numbers(3).allSatisfy({ (0...1).contains($0) }) else { throw bad() }
            case "g", "G": guard try numbers(1).allSatisfy({ (0...1).contains($0) }) else { throw bad() }
            case "w", "M": _ = try numbers(1)
            case "J", "j": _ = try numbers(1)
            case "gs":
                guard operands.count==1,case .name(let name)=operands[0] else { throw bad() }
                var states:CGPDFDictionaryRef?,entry:CGPDFDictionaryRef?
                guard CGPDFDictionaryGetDictionary(resources,"ExtGState",&states),let states,
                      CGPDFDictionaryGetDictionary(states,name,&entry),let entry else { throw bad() }
                let graph=T034PDFValue.dictionary(try dictionary(entry,skip:[],budget:&budget))
                guard isDefaultGraphics(graph) else { throw bad() }
                state.defaultGraphicsNames.insert(name)
            case "re":
                let n=try numbers(4); guard rectangle==nil,n[2]>0,n[3]>0 else { throw bad() }
                rectangle=PDFRect(x:n[0],y:n[1],width:n[2],height:n[3])
            case "W", "W*": guard operands.isEmpty,rectangle != nil,!clipPending else { throw bad() }; clipPending=true
            case "n":
                guard operands.isEmpty else { throw bad() }
                if clipPending {
                    guard let rect=rectangle,state.clip==nil,state.matrix == .identity else { throw bad() }
                    try validateCrop(rect); state.clip=rect
                }
                rectangle=nil; clipPending=false
            case "Do":
                guard operands.count==1,case .name(let name)=operands[0],rectangle==nil else { throw bad() }
                var xobjects:CGPDFDictionaryRef?,stream:CGPDFStreamRef?
                guard CGPDFDictionaryGetDictionary(resources,"XObject",&xobjects),let xobjects,
                      CGPDFDictionaryGetStream(xobjects,name,&stream),let stream else { throw bad() }
                guard let d=CGPDFStreamGetDictionary(stream) else { throw bad() }
                var type:UnsafePointer<CChar>?
                guard CGPDFDictionaryGetName(d,"Subtype",&type),let type else { throw bad() }
                if String(cString:type)=="Image" {
                    // A directly clipped image needs arbitrary clip movement.
                    // Admit clips only inside the normalized, one-image form.
                    guard depth==1 || state.clip==nil else { throw bad() }
                    images.append(try image(stream,index:images.count,objectIndex:objectIndex,name:name,graphics:state.defaultGraphicsNames,matrix:state.matrix,crop:state.clip ?? unit,identity:identities.firstIndex(of:stream),budget:&budget))
                } else if String(cString:type)=="Form" {
                    guard depth==0,state.clip==nil else { throw bad() }
                    let keys=try dictionary(d,skip:["Resources"],budget:&budget)
                    guard Set(keys.keys).isSubset(of:["Type","Subtype","BBox","Matrix","Length","Filter","DecodeParms","FormType"]),
                          let bbox=keys["BBox"],case .array(let box)=bbox, try numericArray(box)==[0,0,1,1] else { throw bad() }
                    if let matrix=keys["Matrix"] {
                        guard case .array(let a)=matrix,a.count==6 else { throw bad() }
                        let n=try a.map { value -> Double in switch value { case .integer(let i): return Double(i);case .real(let d):return d;default:throw bad() } }
                        guard try T034Matrix(n).near(.identity) else { throw bad() }
                    }
                    var r:CGPDFDictionaryRef?
                    guard CGPDFDictionaryGetDictionary(d,"Resources",&r),let r else { throw bad() }
                    let child=try scan(contentBytes(stream),resources:r,depth:1,budget:&budget,identities:identities,safePoint:safePoint)
                    guard child.count==1,child[0].matrix.near(.identity) else { throw bad() }
                    let image=child[0]
                    images.append(T034ObservedImage(index:images.count,objectIndex:objectIndex,resourceName:name,defaultGraphicsNames:state.defaultGraphicsNames,matrix:state.matrix,crop:image.crop,width:image.width,height:image.height,
                        gray:image.gray,jpeg:image.jpeg,payload:image.payload,resourceDigest:image.resourceDigest,graph:image.graph))
                } else { throw bad() }
                objectIndex += 1
            case "BT", "ET", "Tf", "Tm", "Td", "TD", "Tc", "Tw", "Ts", "TL", "Tr", "Tz", "m", "l", "c", "v", "y", "h":
                // The independent whole-page observer above validates these
                // exact retained text/path states and their paint order.
                guard depth == 0, !clipPending else { throw bad() }
            case "Tj", "TJ", "f", "F", "f*", "S", "s", "B", "B*", "b", "b*":
                guard depth == 0, !clipPending else { throw bad() }
                objectIndex += 1; rectangle=nil
            default: throw bad()
            }
            operands.removeAll(keepingCapacity:true)
        }
        guard operands.isEmpty,stack.isEmpty,rectangle==nil,!clipPending else { throw bad() }
        return images
    }
    static func numericArray(_ values:[T034PDFValue]) throws -> [Double] {
        try values.map { value in switch value {case .integer(let n):return Double(n);case .real(let n):return n;default:throw bad()} }
    }
    /// An explicitly defined admission for added identity graphics state; no
    /// retained dictionary entry is normalized or changed by this recognition.
    static func isDefaultGraphics(_ value:T034PDFValue) -> Bool {
        guard case .dictionary(let d)=value,Set(d.keys).isSubset(of:["Type","ca","CA","BM"]),
              d["Type"]==nil || d["Type"] == .name("ExtGState"),d["BM"]==nil || d["BM"] == .name("Normal") else { return false }
        for key in ["ca","CA"] { if let v=d[key],v != .integer(1),v != .real(1) { return false } }
        return true
    }
    static func validateCrop(_ rect:PDFRect) throws {
        guard [rect.x,rect.y,rect.width,rect.height].allSatisfy(\.isFinite),rect.x>=0,rect.y>=0,rect.width>0,rect.height>0,
              rect.x+rect.width<=1,rect.y+rect.height<=1,
              Float(rect.x+rect.width)>Float(rect.x),Float(rect.y+rect.height)>Float(rect.y) else { throw bad() }
    }
    static func image(_ stream:CGPDFStreamRef,index:Int,objectIndex:Int,name:String,graphics:Set<String>,matrix:T034Matrix,crop:PDFRect,identity:Int?,budget:inout Budget) throws -> T034ObservedImage {
        guard let d=CGPDFStreamGetDictionary(stream) else { throw bad() }
        let graph=try dictionary(d,skip:[],budget:&budget)
        guard Set(graph.keys).isSubset(of:["Type","Subtype","Width","Height","BitsPerComponent","ColorSpace","Length","Filter","DecodeParms","Interpolate"]),
              graph["Subtype"] == .name("Image"),graph["BitsPerComponent"] == .integer(8),
              graph["ColorSpace"] == .name("DeviceRGB") || graph["ColorSpace"] == .name("DeviceGray") else { throw bad() }
        var w:CGPDFInteger=0,h:CGPDFInteger=0
        guard CGPDFDictionaryGetInteger(d,"Width",&w),CGPDFDictionaryGetInteger(d,"Height",&h),w>0,h>0,w<=4096,h<=4096,
              w*h<=SelectedImageResource.maximumPixels else { throw OperationError(code:.resourceLimit) }
        let filter=graph["Filter"]
        let jpeg=filter == .name("DCTDecode") || filter == .array([.name("DCTDecode")])
        guard filter==nil || jpeg || filter == .name("FlateDecode") || filter == .array([.name("FlateDecode")]) else { throw bad() }
        guard (graph["Interpolate"]==nil || graph["Interpolate"] == .bool(false)), graph["DecodeParms"]==nil || graph["DecodeParms"] == .null else { throw bad() }
        var format=CGPDFDataFormat.raw
        guard let payload=CGPDFStreamCopyData(stream,&format) as Data?,jpeg ? format == .jpegEncoded : format == .raw,
              payload.count<=16*1024*1024 else { throw bad() }
        let gray=graph["ColorSpace"] == .name("DeviceGray")
        guard !jpeg || !gray else { throw bad() }
        if !jpeg { guard payload.count==w*h*(gray ? 1:3) else { throw bad() } }
        try spend(payload.count,&budget)
        guard let identity else { throw bad() }
        var identityBytes=Data("\(identity):\(w):\(h):\(gray):\(jpeg):".utf8);identityBytes.append(payload)
        return T034ObservedImage(index:index,objectIndex:objectIndex,resourceName:name,defaultGraphicsNames:graphics,matrix:matrix,crop:crop,width:w,height:h,gray:gray,jpeg:jpeg,payload:payload,
            resourceDigest:hash(identityBytes),graph:.dictionary(graph))
    }
}
