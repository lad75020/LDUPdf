import CoreGraphics
import CoreText
import Foundation
import PDFKit
@testable import LDUPdf

struct T067EvidenceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func t067Require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    guard try condition() else { throw T067EvidenceError(message: message) }
}

func t067Value<Value>(_ value: Value?, _ message: String) throws -> Value {
    guard let value else { throw T067EvidenceError(message: message) }
    return value
}

@MainActor
struct T067PDFReadback {
    let kit: PDFDocument
    let cg: CGPDFDocument

    init(_ bytes: Data) throws {
        kit = try t067Value(PDFDocument(data: bytes), "PDFKit could not open PDF")
        let provider = try t067Value(CGDataProvider(data: bytes as CFData), "Missing PDF provider")
        cg = try t067Value(CGPDFDocument(provider), "CoreGraphics could not open PDF")
        try t067Require(kit.pageCount == cg.numberOfPages, "PDF readers disagree on page count")
    }

    func page(_ index: Int) throws -> CGPDFPage {
        try t067Value(cg.page(at: index + 1), "Missing PDF page \(index + 1)")
    }

    func text(_ index: Int) throws -> String {
        try t067Value(kit.page(at: index), "Missing PDFKit page \(index + 1)").string ?? ""
    }

    func lines(_ index: Int) throws -> [String] {
        try text(index).split(whereSeparator: \.isNewline).map(String.init)
    }

    func checkSizes(_ sizes: [CGSize]) throws {
        try t067Require(kit.pageCount == sizes.count, "Expected \(sizes.count) PDF pages, got \(kit.pageCount)")
        for (index, size) in sizes.enumerated() {
            let kitPage = try t067Value(kit.page(at: index), "Missing PDFKit page \(index + 1)")
            try t067Require(try page(index).getBoxRect(.mediaBox).size == size && kitPage.bounds(for: .mediaBox).size == size,
                            "Unexpected media box on page \(index + 1); expected \(size)")
        }
    }

    func imageResource(_ index: Int, rasterOnly: Bool = false) throws {
        let dictionary = try t067Value(try page(index).dictionary, "Missing page dictionary")
        var resources: CGPDFDictionaryRef?
        var objects: CGPDFDictionaryRef?
        try t067Require(CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources), "Missing PDF resources")
        let resourceDictionary = try t067Value(resources, "Missing resource dictionary")
        try t067Require(CGPDFDictionaryGetDictionary(resourceDictionary, "XObject", &objects), "Missing PDF XObjects")
        let xobjects = try t067Value(objects, "Missing XObject dictionary")
        var imageCount = 0
        CGPDFDictionaryApplyFunction(xobjects, { _, object, info in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream) else { return }
            var subtype: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype,
               String(cString: subtype) == "Image" {
                info?.assumingMemoryBound(to: Int.self).pointee += 1
            }
        }, &imageCount)
        try t067Require(imageCount > 0, "No Image XObject on page \(index + 1)")
        if rasterOnly {
            var fonts: CGPDFDictionaryRef?
            try t067Require(!CGPDFDictionaryGetDictionary(resourceDictionary, "Font", &fonts), "Scan contains font resources")
            try t067Require(try text(index).isEmpty, "Scan contains extractable text")
        }
    }

    func image(_ index: Int, scale: CGFloat = 1) throws -> CGImage {
        let page = try page(index)
        let size = page.getBoxRect(.mediaBox).size
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        let bitmap = try t067Bitmap(width: width, height: height)
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        bitmap.concatenate(page.getDrawingTransform(.mediaBox, rect: target, rotate: 0, preserveAspectRatio: false))
        bitmap.drawPDFPage(page)
        return try t067Value(bitmap.makeImage(), "Could not render PDF page \(index + 1)")
    }
}

func t067Bitmap(width: Int, height: Int) throws -> CGContext {
    let colorSpace = try t067Value(CGColorSpace(name: CGColorSpace.sRGB), "Missing sRGB color space")
    let bitmap = try t067Value(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
        "Could not allocate \(width)×\(height) bitmap")
    bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
    bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return bitmap
}

struct T067Pixels {
    let width: Int
    let height: Int
    let bytes: Data

    init(_ image: CGImage) throws {
        width = image.width
        height = image.height
        let bitmap = try t067Bitmap(width: width, height: height)
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let buffer = try t067Value(bitmap.data, "Missing RGBA bytes")
        bytes = Data(bytes: buffer, count: width * height * 4)
    }

    var hasInk: Bool {
        stride(from: 0, to: bytes.count, by: 4).contains { offset in
            bytes[offset] < 240 || bytes[offset + 1] < 240 || bytes[offset + 2] < 240
        }
    }

    func rgb(_ column: Int, _ row: Int) -> [Int] {
        let offset = (row * width + column) * 4
        return (offset..<(offset + 3)).map { Int(bytes[$0]) }
    }
}

@MainActor
func t067Scratch() throws -> URL {
    let path = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path
    let physical = path.hasPrefix("/var/") ? "/private" + path : path
    let root = URL(fileURLWithPath: physical, isDirectory: true)
        .appendingPathComponent("T067-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    return root
}

func t067Selection(_ url: URL, output: Bool = false) -> FileAccessSelection {
    .init(id: UUID(), selectedURL: url, role: output ? .outputWrite : .sourceRead)
}

@MainActor
func t067Open(_ bytes: Data, root: URL, credential: EphemeralPDFCredential? = nil) async throws -> T101HostedFixture {
    let source = root.appendingPathComponent("selected.pdf")
    try bytes.write(to: source, options: .withoutOverwriting)
    let work = root.appendingPathComponent("store", isDirectory: true)
    let reader = try ReaderDocumentService(store: SessionStore(rootURL: work), workspaceURL: work,
                                           client: DocumentWorkerClient(), ioObserver: FileAccessNoopIOObserver())
    let session = try await reader.open(t067Selection(source), credential: credential)
    return .init(root: root, source: source, bytes: bytes, reader: reader, session: session,
                 revision: try t067Value(session.currentRevisionID, "Missing admitted revision"))
}

func t067PDFDocument(size: CGSize, options: CFDictionary? = nil,
                     draw: (CGContext, CGRect) throws -> Void) throws -> Data {
    let bytes = NSMutableData()
    let consumer = try t067Value(CGDataConsumer(data: bytes as CFMutableData), "Missing PDF consumer")
    var media = CGRect(origin: .zero, size: size)
    let pdf = try t067Value(CGContext(consumer: consumer, mediaBox: &media, options), "Missing PDF context")
    do { try draw(pdf, media) }
    catch { pdf.closePDF(); throw error }
    pdf.closePDF()
    return bytes as Data
}

func t067Draw(_ text: String, at point: CGPoint, in context: CGContext) {
    let attributes = [kCTFontAttributeName: CTFontCreateWithName("Helvetica" as CFString, 16, nil),
                      kCTForegroundColorAttributeName: CGColor(gray: 0, alpha: 1)] as CFDictionary
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
    context.textPosition = point
    CTLineDraw(line, context)
}

func t067Encrypted(locked: Bool) throws -> Data {
    var options: [String: Any] = [kCGPDFContextOwnerPassword as String: "T067-owner-only",
                                 kCGPDFContextAllowsCopying as String: false]
    if locked { options[kCGPDFContextUserPassword as String] = "T067-reader-only" }
    return try t067PDFDocument(size: CGSize(width: 360, height: 400), options: options as CFDictionary) { pdf, _ in
        pdf.beginPDFPage(nil)
        t067Draw("Restricted source", at: CGPoint(x: 45, y: 300), in: pdf)
        pdf.endPDFPage()
    }
}
