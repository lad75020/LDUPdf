import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import XCTest
@testable import LDUPdf

/// Closed synthetic IMAGE profile. All native objects are created and destroyed
/// inside synchronous off-main calls; only bytes and Codable values cross actors.
nonisolated enum T038ImageRoundTripFixture {
    enum Variant: String, CaseIterable, Sendable {
        case add, replace, crop, cropRotated = "crop-rotated", rotate90 = "rotate-90"
        case rotate180 = "rotate-180", rotate270 = "rotate-270", move, remove
        case extractPNG = "extract-png", extractJPEG = "extract-jpeg"
        var action: String { rawValue.components(separatedBy: "-")[0] }
        var caseID: String { "Q2-IMG-" + action.uppercased() }
        var variantID: String { caseID + "/" + rawValue }
        var prefix: String { "T038-image-" + rawValue }
        var rotated: Bool { self == .cropRotated }
        var extraction: Bool { self == .extractPNG || self == .extractJPEG }
        var selectedResource: Bool { self == .add || self == .replace }
        var matrix: [Double] {
            switch self {
            case .add: [40,0,0,20,140,30]
            case .move: [40,0,0,20,20,90]
            case .rotate90: [0,40,-20,0,50,20]
            case .rotate180: [-40,0,0,-20,60,50]
            case .rotate270: [0,-40,20,0,30,60]
            default: [40,0,0,20,20,30]
            }
        }
        var crop: [Double] { action == "crop" ? [0.5,0,0.5,1] : [0,0,1,1] }
        var currentPoint: PDFPoint {
            switch self {
            case .add: .init(x:150,y:40)
            case .move: .init(x:30,y:100)
            case .crop, .cropRotated: .init(x:55,y:40)
            case .remove: .init(x:100,y:40) // retained occurrence, not vacated old point
            default: .init(x:40,y:40)
            }
        }
    }
    // RGB rows in intrinsic top-down order. The original is deliberately
    // different from the selected PNG (blue/red; yellow/white).
    static let sourceRGB = Data([255,0,0, 0,255,0, 0,0,255, 255,255,0])
    static let selectedRGB = Data([0,0,255, 255,0,0, 255,255,0, 255,255,255])
    static let unusedRGB = Data([17,31,47, 17,31,47, 17,31,47, 17,31,47])
    static func hash(_ bytes: Data) -> String { SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined() }
    static func quad(_ x: Double, _ y: Double) -> PDFQuad {
        .init(lowerLeft:.init(x:x,y:y),lowerRight:.init(x:x+40,y:y),
              upperRight:.init(x:x+40,y:y+20),upperLeft:.init(x:x,y:y+20))
    }
    struct Files: Sendable {
        let root: URL, source: Data, jpeg: Data?, selectedPNG: Data?
        var sourceURL: URL { root.appendingPathComponent("original.pdf") }
        func finish() throws { try FileManager.default.removeItem(at:root) }
    }
    static func make(_ variant: Variant, selectedStreamPrivate: Bool = false) throws -> Files {
        let root = try physicalTestTemporaryDirectory().appendingPathComponent("T038-image-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            let jpeg = variant == .extractJPEG ? try T034Fixture.resource(format:.jpeg).bytes : nil
            let selected = variant.selectedResource ? try T034Fixture.resource().bytes : nil
            let source = pdf(variant:variant, candidate:false, jpeg:jpeg, selectedStreamPrivate:selectedStreamPrivate)
            try source.write(to:root.appendingPathComponent("original.pdf"),options:.withoutOverwriting)
            if let selected { try selected.write(to:root.appendingPathComponent("selected.png"),options:.withoutOverwriting) }
            guard let path = Darwin.realpath(root.path,nil) else { throw OperationError(code:.verificationFailed) }
            defer { Darwin.free(path) }
            return Files(root:URL(fileURLWithPath:String(cString:path),isDirectory:true),source:source,jpeg:jpeg,selectedPNG:selected)
        } catch { try? FileManager.default.removeItem(at:root); throw error }
    }
    /// Independent literal reference, never built from candidate content/resources.
    /// Source is classic-xref, no annotations/actions, two pages, shared image 7,
    /// unused named image 9, retained blue path and Info/stream-property canaries.
    static func pdf(variant: Variant, candidate: Bool, jpeg: Data? = nil, selectedStreamPrivate: Bool = false) -> Data {
        let original = "q 40 0 0 20 20 30 cm /Shared Do Q\n"
        let other = "q 40 0 0 20 80 30 cm /Shared Do Q\n"
        let retained = "q 0 0 1 rg 10 120 30 20 re f Q\n"
        var selected = original
        if candidate {
            let m = variant.matrix.map { String($0) }.joined(separator:" ")
            switch variant {
            case .add: selected = original
            case .remove: selected = ""
            case .replace: selected = "q \(m) cm /New Do Q\n"
            case .crop, .cropRotated: selected = "q \(m) cm 0.5 0 0.5 1 re W n /Shared Do Q\n"
            default: selected = "q \(m) cm /Shared Do Q\n"
            }
        }
        let added = candidate && variant == .add ? "q 40 0 0 20 140 30 cm /New Do Q\n" : ""
        let geometry = variant.rotated ? "/CropBox [10 10 190 190] /Rotate 90" : "/CropBox [0 0 200 200] /Rotate 0"
        let newResource = candidate && variant.selectedResource ? " /New 10 0 R" : ""
        var objects: [Data] = [Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] \(geometry) /Resources << /XObject << /Shared 7 0 R /Unused 9 0 R\(newResource) >> >> /Contents 5 0 R >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /Shared 7 0 R /Unused 9 0 R >> >> /Contents 6 0 R >>".utf8),
            stream(Data((retained+selected+other+added).utf8),selectedStreamPrivate ? "/ImageReviewPrivate (selected-stream-canary)" : ""),
            stream(Data(other.utf8),"/ImageReviewPrivate (page2-stream-canary)"),
            image(jpeg ?? sourceRGB, jpeg:jpeg != nil),
            Data("<< /Title (T038 image literal canary) /Author (T038 retained author) >>".utf8),image(unusedRGB)]
        if candidate && variant.selectedResource { objects.append(image(selectedRGB)) }
        var data = Data("%PDF-1.7\n".utf8), offsets: [Int] = []
        for (i,object) in objects.enumerated() {
            offsets.append(data.count); data.append(Data("\(i+1) 0 obj\n".utf8)); data.append(object); data.append(Data("\nendobj\n".utf8))
        }
        let xref = data.count
        data.append(Data("xref\n0 \(objects.count+1)\n0000000000 65535 f \n".utf8))
        for offset in offsets { data.append(Data(String(format:"%010d 00000 n \n",offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(objects.count+1) /Root 1 0 R /Info 8 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8))
        return data
    }
    private static func stream(_ bytes: Data, _ fields: String = "") -> Data {
        var data = Data("<< \(fields) /Length \(bytes.count) >>\nstream\n".utf8)
        data.append(bytes); data.append(Data("\nendstream".utf8)); return data
    }
    private static func image(_ bytes: Data, jpeg: Bool = false) -> Data {
        stream(bytes,"/Type /XObject /Subtype /Image /Width 2 /Height 2 /BitsPerComponent 8 /ColorSpace /DeviceRGB /Interpolate false \(jpeg ? "/Filter /DCTDecode" : "")")
    }
    struct Raster: Codable, Sendable, Equatable { let width: Int, height: Int; let rgba: Data }
    /// Opaque WHITE reference. No T034 green sentinel is authored into this PDF.
    /// `display` also honors nonzero crop and page rotation using CG's transform.
    static func raster(_ bytes: Data, page: Int, scale: Int, display: Bool = false) throws -> Raster {
        let doc = try XCTUnwrap(CGDataProvider(data:bytes as CFData).flatMap { CGPDFDocument($0) })
        let p = try XCTUnwrap(doc.page(at:page))
        let box = display ? p.getBoxRect(.cropBox) : p.getBoxRect(.mediaBox)
        let rotated = display && p.rotationAngle % 180 != 0
        let w = Int(rotated ? box.height : box.width)*scale, h = Int(rotated ? box.width : box.height)*scale
        var data = Data(repeating:255,count:w*h*4)
        try data.withUnsafeMutableBytes { storage in
            let context = try XCTUnwrap(CGContext(data:storage.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(red:1,green:1,blue:1,alpha:1); context.fill(CGRect(x:0,y:0,width:w,height:h))
            if display {
                // CG's fit transform does not enlarge point-sized pages. Scale
                // pixels explicitly, then apply the crop/rotation in points.
                context.scaleBy(x:CGFloat(scale),y:CGFloat(scale))
                context.concatenate(p.getDrawingTransform(.cropBox,
                    rect:CGRect(x:0,y:0,width:w/scale,height:h/scale),rotate:0,preserveAspectRatio:true))
            }
            else { context.scaleBy(x:CGFloat(scale),y:CGFloat(scale)) }
            context.drawPDFPage(p)
        }
        return Raster(width:w,height:h,rgba:data)
    }
    static func pixel(_ raster: Raster, x: Int, y: Int) -> [UInt8] {
        let i = ((raster.height-1-y)*raster.width+x)*4
        return Array(raster.rgba[i..<i+4])
    }
    struct Decoded: Codable, Sendable { let type: String; let width: Int, height: Int; let topDownRGBA: Data }
    static func decode(_ bytes: Data) throws -> Decoded {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData,nil))
        XCTAssertEqual(CGImageSourceGetCount(source),1)
        let type = try XCTUnwrap(CGImageSourceGetType(source)) as String
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        XCTAssertEqual(image.width,2); XCTAssertEqual(image.height,2)
        var pixels = Data(repeating:0,count:16)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data:buffer.baseAddress,width:2,height:2,bitsPerComponent:8,bytesPerRow:8,
                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image,in:CGRect(x:0,y:0,width:2,height:2))
        }
        return Decoded(type:type,width:image.width,height:image.height,topDownRGBA:pixels)
    }
    static func rgba(_ rgb: Data) -> Data {
        var result = Data()
        for index in stride(from:0,to:rgb.count,by:3) {
            result.append(rgb[index]); result.append(rgb[index+1]); result.append(rgb[index+2]); result.append(255)
        }
        return result
    }
    struct Observation: Codable, Sendable {
        let sha256: String, byteCount: Int
        let matrices: [[Double]], crops: [[Double]], dimensions: [[Int]], payloadSHA256: [String]
        let pagePaintSHA256: [String], oracle: String
    }
    /// Graph checks reuse the existing bounded CG observer, not its verifier or
    /// candidate-derived expectations. External pypdf/encoded alias proof is UNRUN.
    static func check(_ candidate: Data, source: Data, variant: Variant, jpeg: Data?) throws -> Observation {
        let before = try T034Observation.observe(source,selectedPage:0,safePoint:{})
        let after = try T034Observation.observe(candidate,selectedPage:0,safePoint:{})
        XCTAssertEqual(before.images.count,2); XCTAssertEqual(after.pages.count,2)
        XCTAssertEqual(after.catalog,before.catalog); XCTAssertEqual(after.info,before.info)
        XCTAssertEqual(after.pages[1],before.pages[1])
        XCTAssertEqual(after.pages[0].attributes,before.pages[0].attributes)
        XCTAssertEqual(after.pages[0].geometry,before.pages[0].geometry)
        XCTAssertEqual(after.pages[0].inheritance,before.pages[0].inheritance)
        // Preserve the authored non-rendering selected-stream property too.
        // Compression/Length spellings are not claimed as encoded-byte proof.
        XCTAssertEqual(privateProperties(after.pages[0].contents),privateProperties(before.pages[0].contents))
        // Exact original named resource graphs include unused image and payload.
        for (name,value) in before.pages[0].resources { 
            // XObject is augmented by add/replace; original named entries below.
            if name != "XObject" { XCTAssertEqual(after.pages[0].resources[name],value) }
        }
        guard let oldResources = before.pages[0].resources["XObject"], let newResources = after.pages[0].resources["XObject"],
              case .dictionary(let oldX) = oldResources, case .dictionary(let newX) = newResources else {
            throw OperationError(code:.verificationFailed)
        }
        for (name,value) in oldX { XCTAssertEqual(newX[name],value,"Retained named image \(name)") }
        let retained: (T034Observation.Layer) -> Bool = { if case .retained = $0 { true } else { false } }
        XCTAssertEqual(after.layers.filter(retained),before.layers.filter(retained))
        let isOriginal = candidate == source
        let expectedCount = isOriginal ? 2 : variant == .add ? 3 : variant == .remove ? 1 : 2
        XCTAssertEqual(after.images.count,expectedCount)
        let expectedMatrices: [[Double]] = isOriginal ? [[40,0,0,20,20,30],[40,0,0,20,80,30]] :
            variant == .add ? [[40,0,0,20,20,30],[40,0,0,20,80,30],variant.matrix] :
            variant == .remove ? [[40,0,0,20,80,30]] : [variant.matrix,[40,0,0,20,80,30]]
        for (i,image) in after.images.enumerated() {
            guard i < expectedMatrices.count else { throw OperationError(code:.verificationFailed) }
            for (a,b) in zip(image.matrix.v,expectedMatrices[i]) { XCTAssertEqual(a,b,accuracy:0.000001) }
            XCTAssertEqual(image.width,2); XCTAssertEqual(image.height,2)
            let changedCrop = !isOriginal && variant.action == "crop" && i == 0
            XCTAssertEqual(image.crop,changedCrop ? PDFRect(x:0.5,y:0,width:0.5,height:1) : T034Observation.unit)
            let newImage = !isOriginal && ((variant == .replace && i == 0) || (variant == .add && i == 2))
            if newImage {
                // Own literal RGB rows; no candidate pixel hash is an expectation.
                XCTAssertEqual(try image.pixels().bgra,Data([255,0,0,255, 0,0,255,255, 0,255,255,255, 255,255,255,255]))
            } else if changedCrop {
                // Crop owns a newly encoded selected image; the production
                // contract preserves its decoded pixels, intrinsic crop and
                // literal paint, not the selected stream's filter/Length.
                // Original named/shared/unused resources stay exact above.
                XCTAssertEqual(try image.pixels().bgra,try before.images[0].pixels().bgra)
            } else { XCTAssertEqual(image.payload,before.images[0].payload); XCTAssertEqual(image.graph,before.images[0].graph) }
        }
        // Full-page exact pixels, including vacated areas, ALL unselected paint,
        // all orientations, retained source image payload and white background.
        let reference = isOriginal ? source : pdf(variant:variant,candidate:true,jpeg:jpeg)
        var hashes: [String] = []
        for page in 1...2 {
            for scale in [1,2] {
                for display in [false,true] {
                    let actual = try raster(candidate,page:page,scale:scale,display:display)
                    let expected = try raster(reference,page:page,scale:scale,display:display)
                    XCTAssertEqual(actual,expected,"Full WHITE CG paint page \(page) scale \(scale) display \(display)")
                    hashes.append(hash(actual.rgba))
                }
            }
        }
        if jpeg == nil {
            let base = try raster(source,page:1,scale:1)
            XCTAssertEqual(pixel(base,x:30,y:45),[255,0,0,255])
            XCTAssertEqual(pixel(base,x:50,y:45),[0,255,0,255])
            XCTAssertEqual(pixel(base,x:30,y:35),[0,0,255,255])
            XCTAssertEqual(pixel(base,x:50,y:35),[255,255,0,255])
            XCTAssertEqual(pixel(base,x:150,y:40),[255,255,255,255])
        }
        return Observation(sha256:hash(candidate),byteCount:candidate.count,matrices:after.images.map { $0.matrix.v },
            crops:after.images.map { [$0.crop.x,$0.crop.y,$0.crop.width,$0.crop.height] },
            dimensions:after.images.map { [$0.width,$0.height] },payloadSHA256:after.images.map { hash($0.payload) },
            pagePaintSHA256:hashes,oracle:"Literal independent CG WHITE all-page 72/144 + existing CG graph observer; external consumer UNRUN")
    }
    private static func privateProperties(_ value: T034PDFValue) -> [T034PDFValue] {
        switch value {
        case .array(let values): values.flatMap(privateProperties)
        case .stream(let fields,_,_): fields["ImageReviewPrivate"].map { [$0] } ?? []
        default: []
        }
    }
    static func inventory(_ root: URL) throws -> [String:String] {
        guard let enumerator = FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else { throw OperationError(code:.verificationFailed) }
        var values: [String:String] = [:]
        for case let url as URL in enumerator {
            let attributes = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard attributes.isSymbolicLink != true else { throw OperationError(code:.verificationFailed) }
            if attributes.isRegularFile == true { values[String(url.path.dropFirst(root.path.count+1))] = hash(try Data(contentsOf:url)) }
        }
        return values
    }
}
