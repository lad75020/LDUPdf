import CoreGraphics
import CryptoKit
import Darwin
import Foundation
import ImageIO
import XCTest
@testable import LDUPdf

nonisolated enum T034Fixture {
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    static func quad(_ x: Double, _ y: Double) -> PDFQuad {
        PDFQuad(lowerLeft: PDFPoint(x:x,y:y), lowerRight: PDFPoint(x:x+40,y:y),
            upperRight: PDFPoint(x:x+40,y:y+20), upperLeft: PDFPoint(x:x,y:y+20))
    }
    static func resource(format:ImageArtifactFormat = .png) throws -> SelectedImageResource {
        let bytes = Data([0,0,255,255,0,0,255,255,0,255,255,255])
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let image = try XCTUnwrap(CGImage(width: 2, height: 2, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: 6,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let encoded = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(encoded, (format == .png ? "public.png":"public.jpeg") as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
        return try SelectedImageResource(resourceID: UUID(), bytes: encoded as Data, format: format, pixelWidth: 2, pixelHeight: 2)
    }
    static func profiledJPEG(_ name: CFString) throws -> SelectedImageResource {
        // Uniform orange lies inside P3 and converts to distinguishable sRGB
        // channels. Large enough to avoid tiny-image JPEG chroma edge effects.
        let bytes = Data((0..<256).flatMap { _ in [UInt8(240), 80, 20] })
        let provider = try XCTUnwrap(CGDataProvider(data: bytes as CFData))
        let image = try XCTUnwrap(CGImage(width: 16, height: 16, bitsPerComponent: 8, bitsPerPixel: 24, bytesPerRow: 48,
            space: XCTUnwrap(CGColorSpace(name: name)), bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let encoded = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(encoded, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 1.0] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(encoded, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.colorSpace?.name, name, "The fixture must really carry its requested ICC profile")
        return try SelectedImageResource(resourceID: UUID(), bytes: encoded as Data, format: .jpeg, pixelWidth: 16, pixelHeight: 16)
    }
    static func pdf(rotated: Bool = false, moved:Bool = false, lossPage2:Bool = false, lossOtherOccurrence:Bool = false, jpeg:Data? = nil, mixed:Bool = false, contentsProfile:String = "ordinary") -> Data {
        let content = (mixed ? "BT /F1 12 Tf 1 0 0 1 20 170 Tm (KEEP_MIXED) Tj ET\nq 0 0 1 rg 10 120 30 20 re f Q\n" : "") + "q 40 0 0 20 20 \(moved ? 90:30) cm /Shared Do Q q 40 0 0 20 80 30 cm /\(lossOtherOccurrence ? "Loss":"Shared") Do Q"
        let image = jpeg ?? Data([255,0,0,255,0,0,255,0,0,255,0,0])
        let addedResource = lossOtherOccurrence ? " /Loss 9 0 R":""
        let geometry = rotated ? "/CropBox [10 10 190 190] /Rotate 90" : "/CropBox [0 0 200 200] /Rotate 0"
        var object: [Data] = [Data("<< /Type /Catalog /Pages 2 0 R >>".utf8),
            Data("<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] \(geometry) /Resources <<\(mixed ? " /Font << /F1 \(lossPage2 || lossOtherOccurrence ? 10 : 9) 0 R >>" : "") /XObject << /Shared 7 0 R \(addedResource) >> >> /Contents 5 0 R >>".utf8),
            Data("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /Shared \(lossPage2 ? 9:7) 0 R >> >> /Contents 6 0 R >>".utf8),
            stream(Data(content.utf8)), stream(Data("q 40 0 0 20 80 30 cm /Shared Do Q".utf8)),
            stream(image, dictionary: "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 \(jpeg == nil ? "":"/Filter /DCTDecode")"),
            Data("<< /Title (T034 synthetic resource canary) >>".utf8)]
        if lossPage2 || lossOtherOccurrence {
            object.append(stream(Data([0,0,255,0,0,255,0,0,255,0,0,255]),dictionary:"/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8"))
        }
        if mixed { object.append(Data("<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".utf8)) }
        if contentsProfile != "ordinary" {
            let key = "/ReviewPrivate (selected-stream-canary)"
            if contentsProfile == "private-single" { object[4] = stream(Data(content.utf8), dictionary: key) }
            else {
                let last = object.count + 1
                object[4] = stream(Data(content.utf8), dictionary: contentsProfile == "private-first" ? key : "")
                object.append(stream(Data("q Q\n".utf8), dictionary: contentsProfile == "private-last" ? key : ""))
                object[2] = Data(String(decoding: object[2], as: UTF8.self).replacingOccurrences(of: "/Contents 5 0 R", with: "/Contents [5 0 R \(last) 0 R]").utf8)
            }
        }
        var data = Data("%PDF-1.7\n".utf8), offsets = [0]
        for (i, value) in object.enumerated() { offsets.append(data.count); data.append(Data("\(i+1) 0 obj\n".utf8)); data.append(value); data.append(Data("\nendobj\n".utf8)) }
        let xref = data.count
        data.append(Data("xref\n0 \(object.count+1)\n0000000000 65535 f \n".utf8))
        for offset in offsets.dropFirst() { data.append(Data(String(format: "%010d 00000 n \n", offset).utf8)) }
        data.append(Data("trailer\n<< /Size \(object.count+1) /Root 1 0 R /Info 8 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)); return data
    }
    static func stream(_ bytes: Data, dictionary: String = "") -> Data {
        var result = Data("<< \(dictionary) /Length \(bytes.count) >>\nstream\n".utf8); result.append(bytes); result.append(Data("\nendstream".utf8)); return result
    }
    static func document(_ bytes: Data) throws -> CGPDFDocument {
        try XCTUnwrap(CGDataProvider(data: bytes as CFData).flatMap { CGPDFDocument($0) })
    }
    static func imagePayloads(_ bytes: Data, page: Int) throws -> [String: Data] {
        let doc = try document(bytes), p = try XCTUnwrap(doc.page(at: page))
        var resources: CGPDFDictionaryRef?, images: CGPDFDictionaryRef?
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(p.dictionary), "Resources", &resources))
        XCTAssertTrue(CGPDFDictionaryGetDictionary(try XCTUnwrap(resources), "XObject", &images))
        var values: [String: Data] = [:]
        withUnsafeMutablePointer(to: &values) { pointer in
            CGPDFDictionaryApplyFunction(images!, { key, object, context in
                var stream: CGPDFStreamRef?
                if CGPDFObjectGetValue(object, .stream, &stream), let stream {
                    var format = CGPDFDataFormat.raw
                    if let data = CGPDFStreamCopyData(stream, &format) { context!.assumingMemoryBound(to: [String:Data].self).pointee[String(cString:key)] = data as Data }
                }
            }, pointer)
        }
        return values
    }
    static func assertCanaries(source: Data, candidate: Data) throws {
        let before = try document(source), after = try document(candidate)
        XCTAssertEqual(before.numberOfPages, after.numberOfPages)
        for i in 1...2 {
            let a = try XCTUnwrap(before.page(at:i)), b = try XCTUnwrap(after.page(at:i))
            XCTAssertEqual(a.getBoxRect(.mediaBox), b.getBoxRect(.mediaBox)); XCTAssertEqual(a.getBoxRect(.cropBox), b.getBoxRect(.cropBox)); XCTAssertEqual(a.rotationAngle,b.rotationAngle)
        }
        XCTAssertEqual(try imagePayloads(source,page:2), try imagePayloads(candidate,page:2))
        XCTAssertEqual(try imagePayloads(source,page:1)["Shared"], try imagePayloads(candidate,page:1)["Shared"])
        XCTAssertGreaterThan(try pixel(candidate,x:100,y:40).red,240)
    }
    /// Independent Core Graphics raster in UNROTATED PDF user space.
    static func pixel(_ bytes: Data, x: Int, y: Int, colorSpace: CGColorSpace = CGColorSpaceCreateDeviceRGB()) throws -> (red:Int,green:Int,blue:Int) {
        let doc = try document(bytes), page = try XCTUnwrap(doc.page(at:1))
        var pixels = [UInt8](repeating:0,count:200*200*4)
        try pixels.withUnsafeMutableBytes { storage in
            let ctx = try XCTUnwrap(CGContext(data:storage.baseAddress,width:200,height:200,bitsPerComponent:8,bytesPerRow:800,
                space:colorSpace,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(red:0,green:1,blue:0,alpha:1); ctx.fill(CGRect(x:0,y:0,width:200,height:200)); ctx.drawPDFPage(page)
        }
        // Core Graphics bitmap rows are top-down; x/y are PDF user-space
        // coordinates. Native calibration against the original red canary
        // places PDF y=40 at bitmap row 159, not row 40.
        let p = ((200-1-y)*200+x)*4; return (Int(pixels[p]),Int(pixels[p+1]),Int(pixels[p+2]))
    }
}

nonisolated struct T034Files: Sendable {
    let root: URL, source: FileHandle, stage: FileHandle, bytes: Data
    let descriptor: WorkerSourceDescriptor, stageDescriptor: WorkerStageDescriptor, pages: [PageID]
    func request(_ command: EditingCommand, resources: [SelectedImageResource] = [], destination: UUID? = nil) throws -> FoundationStageRequest {
        let operationID = UUID()
        let currentSource = WorkerSourceDescriptor(operationID:operationID,sessionID:descriptor.sessionID,revision:descriptor.revision,identity:descriptor.identity,byteCount:descriptor.byteCount)
        let op = OperationRequest(operationID: operationID, sessionID: descriptor.sessionID,
            expectedRevisionID: descriptor.revision.revisionID, command:.content(command:command),idempotencyKey:UUID())
        let phase: FoundationStagePhase
        switch command { case .hitTest: phase = .imageInspect; case .extractImage: phase = .imageExtract; default: phase = .imageEdit }
        var request = FoundationStageRequest(transport:WorkerTransportRequest(schemaVersion:1,operation:op,sources:[currentSource],stage:stageDescriptor),
            manifest:PageManifest(pageIDs:pages),phase:phase)
        request.imageResources = resources.isEmpty ? nil : resources
        request.imageExtractionDestinationID = destination
        return request
    }
    @MainActor func execute(_ client: DocumentWorkerClient, _ command: EditingCommand, resources:[SelectedImageResource] = [], destination:UUID? = nil) async throws -> FoundationStageReply {
        let r = try request(command,resources:resources,destination:destination)
        return try await client.execute(r,credential:nil,sources:[source],stages:r.phase == .imageInspect ? [] : [stage])
    }
    @MainActor func hit(_ client: DocumentWorkerClient,x:Double,y:Double) async throws -> ContentElement {
        let r = try await execute(client,.hitTest(pageID:pages[0],point:PDFPoint(x:x,y:y)))
        XCTAssertNil(r.error); return try XCTUnwrap(r.imageElement)
    }
    @MainActor func success(_ reply: FoundationStageReply) async throws -> Data {
        XCTAssertNil(reply.error,"refusal does not qualify a positive operation"); XCTAssertNotNil(reply.stage)
        let data = try await read(stage); XCTAssertFalse(data.isEmpty); let original = try await read(source); XCTAssertEqual(original,bytes); return data
    }
    @MainActor func refused(_ reply: FoundationStageReply) async throws {
        XCTAssertNil(reply.stage); let s = try await read(stage), original = try await read(source); XCTAssertEqual(s,Data()); XCTAssertEqual(original,bytes)
    }
    func read(_ handle:FileHandle) async throws -> Data {
        try await Task.detached {
            var s=stat(); guard fstat(handle.fileDescriptor,&s)==0 else { throw OperationError(code:.verificationFailed) }
            var data=Data(count:Int(s.st_size)); let count=data.withUnsafeMutableBytes { pread(handle.fileDescriptor,$0.baseAddress,$0.count,0) }
            guard count==data.count else { throw OperationError(code:.verificationFailed) }; return data
        }.value
    }
    func close() async throws { try source.close(); try stage.close(); try FileManager.default.removeItem(at:root) }
    static func make(rotated:Bool, bytes supplied:Data? = nil) async throws -> Self {
        try await Task.detached {
            let bytes=supplied ?? T034Fixture.pdf(rotated:rotated)
            let root=try physicalTestTemporaryDirectory().appendingPathComponent("T034-"+UUID().uuidString)
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            let input=root.appendingPathComponent("source.pdf"), output=root.appendingPathComponent("private-stage")
            try bytes.write(to:input,options:.withoutOverwriting)
            let s=Darwin.open(input.path,O_RDONLY|O_NOFOLLOW|O_CLOEXEC), t=Darwin.open(output.path,O_CREAT|O_EXCL|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0o600)
            guard s>=0,t>=0 else { throw OperationError(code:.verificationFailed) }
            func identity(_ fd:Int32) throws -> Data {
                var value=stat(); guard fstat(fd,&value)==0 else { throw OperationError(code:.verificationFailed) }
                return Data([UInt64(UInt32(bitPattern:value.st_dev)),UInt64(value.st_ino)].flatMap { v in (0..<8).reversed().map { UInt8(truncatingIfNeeded:v >> ($0*8)) } })
            }
            let hash=T034Fixture.hash(bytes)
            return Self(root:root,source:FileHandle(fileDescriptor:s,closeOnDealloc:false),stage:FileHandle(fileDescriptor:t,closeOnDealloc:false),bytes:bytes,
                descriptor:WorkerSourceDescriptor(operationID:UUID(),sessionID:SessionID(rawValue:UUID()),revision:RevisionBinding(revisionID:RevisionID(rawValue:UUID()),contentHash:hash),
                    identity:SourceIdentity(resourceIdentifier:try identity(s),contentHash:hash),byteCount:Int64(bytes.count)),
                stageDescriptor:WorkerStageDescriptor(stageID:UUID(),resourceIdentifier:try identity(t),byteLimit:WorkerTransportCodec.maximumStageBytes),
                pages:[PageID(rawValue:UUID()),PageID(rawValue:UUID())])
        }.value
    }
}
