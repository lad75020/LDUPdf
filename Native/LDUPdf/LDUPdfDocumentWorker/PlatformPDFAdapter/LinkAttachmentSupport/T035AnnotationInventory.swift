import CoreGraphics
import CryptoKit
import Foundation
#if T035_TEST_HOST
@testable import LDUPdf
#endif
import PDFKit

/// Core Graphics + exact-byte admission of source occurrences. This type and
/// every framework owner remain local to the synchronous native-lane call.
nonisolated final class T035AnnotationInventory {
    nonisolated struct Entry {
        let pageIndex: Int, annotationIndex: Int
        let reference: T035PDFReference
        let element: ContentElement
        let visible: Bool
        let attachmentResource: SelectedAttachmentResource?
    }
    let syntax: T035PDFSyntax
    let document: CGPDFDocument
    let manifest: PageManifest
    let context: SelectionContext
    let pageReferences: [T035PDFReference]
    let entries: [Entry]

    init(bytes: Data, manifest: PageManifest, operation: OperationRequest,
         safePoint: @escaping () throws -> Void) throws {
        _ = try manifest.validated()
        guard !manifest.pageIDs.isEmpty, manifest.pageIDs.count <= 1000 else { throw OperationError(code: .resourceLimit) }
        let syntax = try T035PDFSyntax(bytes, safePoint: safePoint)
        guard let provider = CGDataProvider(data: bytes as CFData), let document = CGPDFDocument(provider),
              !document.isEncrypted else { throw OperationError(code: .unsupportedContent) }
        let pageReferences = try syntax.pageReferences()
        guard document.numberOfPages == manifest.pageIDs.count, pageReferences.count == manifest.pageIDs.count else {
            throw OperationError(code: .revisionConflict)
        }
        let digest = Self.hash(bytes)
        // Same source/session/revision/page binding as existing reader queries.
        let context = LinkAttachmentWireAdmission.context(sourceHash: digest, operation: operation, manifest: manifest)
        var found: [Entry] = [], totalBytes = 0, totalAnnotations = 0
        for ordinal in pageReferences.indices {
            try safePoint()
            guard let page = document.page(at: ordinal + 1), let pageDictionary = page.dictionary else { throw Self.unsupported() }
            let values = try syntax.annotations(page: pageReferences[ordinal])
            totalAnnotations += values.count
            guard totalAnnotations <= 4096 else { throw OperationError(code: .resourceLimit) }
            var cgAnnotations: CGPDFArrayRef?
            if !values.isEmpty {
                guard CGPDFDictionaryGetArray(pageDictionary, "Annots", &cgAnnotations), let cgAnnotations,
                      CGPDFArrayGetCount(cgAnnotations) == values.count else { throw Self.unsupported() }
            }
            for index in values.indices {
                try safePoint()
                let raw = try syntax.dictionary(values[index])
                guard case .reference(let reference) = values[index],
                      let subtype = raw[Self.key("Subtype")] else { throw Self.unsupported() }
                guard subtype == .name(Self.key("Link")) || subtype == .name(Self.key("FileAttachment")) else { continue }
                var cg: CGPDFDictionaryRef?
                guard let cgAnnotations, CGPDFArrayGetDictionary(cgAnnotations, index, &cg), let cg else { throw Self.unsupported() }
                let bounds = try Self.bounds(raw, syntax: syntax)
                try Self.validate(bounds: bounds, box: page.getBoxRect(.mediaBox))
                if let rawPage = raw[Self.key("P")] {
                    guard rawPage == .reference(pageReferences[ordinal]) else { throw Self.unsupported() }
                }
                let payload: ContentPayload
                var attachmentResource: SelectedAttachmentResource?
                if subtype == .name(Self.key("Link")) {
                    guard raw[Self.key("QuadPoints")] == nil else { throw Self.unsupported() }
                    payload = .link(descriptor: try Self.link(raw, cg: cg, syntax: syntax, document: document,
                        pageReferences: pageReferences, manifest: manifest))
                } else {
                    let attachment = try Self.attachment(raw, cg: cg, syntax: syntax,
                        identitySeed: digest + ":" + String(ordinal) + ":" + String(index))
                    attachmentResource = attachment
                    totalBytes += attachment.bytes.count
                    guard totalBytes <= AttachmentDescriptor.maximumDeclaredBytes else { throw OperationError(code: .resourceLimit) }
                    payload = .attachment(descriptor: attachment.descriptor)
                }
                let selector = try ContentSelector(token: SelectionToken(sessionID: context.sessionID, revisionID: context.revisionID,
                    pageID: manifest.pageIDs[ordinal], engineObjectLocator: "t035:annotation:\(ordinal):\(index)",
                    boundingQuads: [bounds], contentFingerprint: context.pages[ordinal].contentFingerprint))
                let flags: Int
                if let flagValue = raw[Self.key("F")] {
                    guard let value = syntax.integer(try syntax.resolve(flagValue)), (0...1023).contains(value) else { throw Self.unsupported() }
                    flags = value
                } else { flags = 0 }
                let editable = flags & (64 | 128 | 512) == 0
                found.append(Entry(pageIndex: ordinal, annotationIndex: index, reference: reference,
                    element: try ContentElement(selector: selector, kind: payload.kind, bounds: bounds,
                        transform: .identity, payload: payload,
                        editability: ContentEditability(editable: editable, reason: editable ? nil : "This annotation is locked.",
                            requiredPermissions: [.edit, .annotate])), visible: flags & (1 | 2 | 32 | 256) == 0,
                    attachmentResource: attachmentResource))
            }
        }
        self.syntax = syntax; self.document = document; self.manifest = manifest
        self.context = context; self.pageReferences = pageReferences; self.entries = found
    }

    func bind(_ token: SelectionToken) throws -> Entry {
        try ContentSelector(token: token).validate(in: context)
        guard let entry = entries.first(where: { $0.element.token == token }) else { throw OperationError(code: .revisionConflict) }
        // A selected object may occur only once in all actual page arrays.
        // The immutable source locators are reconstructed on every call.
        var occurrences = 0
        for page in pageReferences {
            for value in try syntax.annotations(page: page) where value == .reference(entry.reference) { occurrences += 1 }
        }
        guard occurrences == 1 else { throw Self.unsupported() }
        let raw = try syntax.dictionary(.reference(entry.reference))
        guard ["IRT", "Popup", "Parent"].allSatisfy({ raw[Self.key($0)] == nil }) else { throw Self.unsupported() }
        return entry
    }

    func validateNative(_ native: PDFDocument, safePoint: () throws -> Void) throws {
        guard native.pageCount == manifest.pageIDs.count, !native.isLocked, !native.isEncrypted else { throw Self.unsupported() }
        for ordinal in pageReferences.indices {
            try safePoint()
            guard let page = native.page(at: ordinal) else { throw Self.unsupported() }
            let raw = try syntax.annotations(page: pageReferences[ordinal])
            guard page.annotations.count == raw.count else { throw Self.unsupported() }
            for entry in entries where entry.pageIndex == ordinal {
                let annotation = page.annotations[entry.annotationIndex]
                guard annotation.bounds == Self.rect(entry.element.bounds), annotation.page === page else { throw Self.unsupported() }
                switch entry.element.payload {
                case .link(let descriptor):
                    guard annotation.type == "Link" else { throw Self.unsupported() }
                    switch descriptor.target {
                    case .web(let uri): guard annotation.url?.absoluteString == uri, annotation.destination == nil else { throw Self.unsupported() }
                    case .internal(let anchor):
                        guard let destination = annotation.destination ?? (annotation.action as? PDFActionGoTo)?.destination,
                              let target = destination.page, let index = manifest.pageIDs.firstIndex(of: anchor.pageID),
                              native.page(at: index) === target, annotation.url == nil else { throw Self.unsupported() }
                        if let point = anchor.point {
                            guard destination.point == CGPoint(x: point.x, y: point.y),
                                  destination.zoom == kPDFDestinationUnspecifiedValue else { throw Self.unsupported() }
                        }
                    }
                case .attachment:
                    guard annotation.type == "FileAttachment" else { throw Self.unsupported() }
                default: throw Self.unsupported()
                }
            }
        }
    }

    static func validatedTarget(_ target: LinkTargetValue, context: SelectionContext) throws -> LinkContentDescriptor {
        let descriptor = try LinkContentDescriptor(target: target)
        try descriptor.validate(in: context)
        if case .web(let uri) = target {
            var value = uri
            // Do not admit nested percent encodings that conceal control or
            // backslash characters. This is value validation, no URL is opened.
            for iteration in 0..<4 {
                guard let decoded = value.removingPercentEncoding,
                      !decoded.contains("\\"), !decoded.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    throw unsupported()
                }
                if decoded == value || !decoded.contains("%") { return descriptor }
                guard iteration < 3 else { throw unsupported() }; value = decoded
            }
        }
        return descriptor
    }

    private static func link(_ raw: [Data: T035PDFValue], cg: CGPDFDictionaryRef, syntax: T035PDFSyntax,
                             document: CGPDFDocument, pageReferences: [T035PDFReference], manifest: PageManifest) throws -> LinkContentDescriptor {
        let destination: T035PDFValue
        var cgDestination: CGPDFArrayRef?
        if let actionValue = raw[key("A")] {
            guard raw[key("Dest")] == nil else { throw unsupported() }
            let action = try syntax.dictionary(actionValue)
            var cgAction: CGPDFDictionaryRef?
            guard CGPDFDictionaryGetDictionary(cg, "A", &cgAction), let cgAction,
                  action[key("Next")] == nil, action[key("Type")] == nil || action[key("Type")] == .name(key("Action")) else { throw unsupported() }
            if action[key("S")] == .name(key("URI")) {
                guard Set(action.keys).isSubset(of: Set(["Type", "S", "URI"].map(key))),
                      let rawURI = action[key("URI")], case .string = try syntax.resolve(rawURI) else { throw unsupported() }
                let uri = try text(cgAction, "URI", maximum: 2048)
                let context = SelectionContext(sessionID: SessionID(rawValue: UUID()), revisionID: RevisionID(rawValue: UUID()), pages: [])
                return try validatedTarget(.web(url: uri), context: context)
            }
            guard action[key("S")] == .name(key("GoTo")), Set(action.keys).isSubset(of: Set(["Type", "S", "D"].map(key))),
                  let value = action[key("D")], CGPDFDictionaryGetArray(cgAction, "D", &cgDestination) else { throw unsupported() }
            destination = value
        } else {
            guard let value = raw[key("Dest")], CGPDFDictionaryGetArray(cg, "Dest", &cgDestination) else { throw unsupported() }
            destination = value
        }
        let items = try syntax.array(destination)
        guard items.count >= 2, case .reference(let page) = items[0], let ordinal = pageReferences.firstIndex(of: page),
              let cgDestination, CGPDFArrayGetCount(cgDestination) == items.count else { throw unsupported() }
        var cgPage: CGPDFDictionaryRef?
        guard CGPDFArrayGetDictionary(cgDestination, 0, &cgPage), cgPage == document.page(at: ordinal + 1)?.dictionary else { throw unsupported() }
        if items[1] == .name(key("Fit")) {
            guard items.count == 2 else { throw unsupported() }
            return try LinkContentDescriptor(target: .internal(anchor: ReaderAnchor(fitPageID: manifest.pageIDs[ordinal])))
        }
        guard items.count == 5, items[1] == .name(key("XYZ")), items[4] == .null,
              case .number(let x) = items[2], case .number(let y) = items[3],
              let a = Double(x), let b = Double(y), let target = document.page(at: ordinal + 1) else { throw unsupported() }
        let point = PDFPoint(x: a, y: b), box = target.getBoxRect(.mediaBox)
        guard a.isFinite, b.isFinite, a >= box.minX, a <= box.maxX, b >= box.minY, b <= box.maxY else { throw unsupported() }
        var cgX: CGPDFReal = 0, cgY: CGPDFReal = 0
        guard CGPDFArrayGetNumber(cgDestination, 2, &cgX), CGPDFArrayGetNumber(cgDestination, 3, &cgY),
              Double(cgX) == a, Double(cgY) == b else { throw unsupported() }
        return try LinkContentDescriptor(target: .internal(anchor: ReaderAnchor(pageID: manifest.pageIDs[ordinal], point: point)))
    }

    private static func attachment(_ raw: [Data: T035PDFValue], cg: CGPDFDictionaryRef,
                                   syntax: T035PDFSyntax, identitySeed: String) throws -> SelectedAttachmentResource {
        guard let fsValue = raw[key("FS")] else { throw unsupported() }
        let fs = try syntax.dictionary(fsValue)
        guard fs[key("Type")] == .name(key("Filespec")), fs[key("FS")] == nil,
              fs[key("RF")] == nil, fs[key("CI")] == nil, fs[key("AFRelationship")] == nil,
              let embedded = fs[key("EF")] else { throw unsupported() }
        let ef = try syntax.dictionary(embedded)
        guard Set(ef.keys).isSubset(of: Set([key("F"), key("UF")])), let file = ef[key("F")],
              ef[key("UF")] == nil || ef[key("UF")] == file,
              case .stream(let stream, let rawBytes) = try syntax.resolve(file),
              stream[key("Type")] == .name(key("EmbeddedFile")), stream[key("Filter")] == nil,
              stream[key("DecodeParms")] == nil, let parameters = stream[key("Params")],
              let sizeValue = try syntax.dictionary(parameters)[key("Size")],
              let size = syntax.integer(try syntax.resolve(sizeValue)), size > 0,
              size <= AttachmentDescriptor.maximumDeclaredBytes, rawBytes.count == size else { throw unsupported() }
        var cgFS: CGPDFDictionaryRef?, cgEF: CGPDFDictionaryRef?, cgStream: CGPDFStreamRef?
        guard CGPDFDictionaryGetDictionary(cg, "FS", &cgFS), let cgFS,
              CGPDFDictionaryGetDictionary(cgFS, "EF", &cgEF), let cgEF,
              CGPDFDictionaryGetStream(cgEF, "F", &cgStream), let cgStream else { throw unsupported() }
        let fallback = try text(cgFS, "F", maximum: 255)
        let fileName = fs[key("UF")] != nil ? try text(cgFS, "UF", maximum: 255) : fallback
        let id = resourceID(identitySeed)
        _ = try AttachmentDescriptor(resourceID: id, fileName: fallback, declaredBytes: Int64(size))
        let descriptor = try AttachmentDescriptor(resourceID: id, fileName: fileName, declaredBytes: Int64(size))
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(cgStream, &format), format == .raw,
              CFDataGetLength(data) == size, data as Data == rawBytes else { throw unsupported() }
        return try SelectedAttachmentResource(descriptor: descriptor, bytes: rawBytes)
    }

    static func bounds(_ d: [Data: T035PDFValue], syntax: T035PDFSyntax) throws -> PDFQuad {
        guard let rectValue = d[key("Rect")] else { throw unsupported() }
        let values = try syntax.array(rectValue)
        guard values.count == 4 else { throw unsupported() }
        let n = try values.map { value -> Double in
            guard case .number(let text) = try syntax.resolve(value), let number = Double(text), number.isFinite else { throw unsupported() }; return number
        }
        guard n[2] > n[0], n[3] > n[1] else { throw unsupported() }
        return PDFQuad(lowerLeft: PDFPoint(x: n[0], y: n[1]), lowerRight: PDFPoint(x: n[2], y: n[1]),
            upperRight: PDFPoint(x: n[2], y: n[3]), upperLeft: PDFPoint(x: n[0], y: n[3]))
    }
    static func validate(bounds: PDFQuad, box: CGRect) throws {
        let r = rect(bounds)
        guard bounds.lowerLeft.y == bounds.lowerRight.y, bounds.upperLeft.y == bounds.upperRight.y,
              bounds.lowerLeft.x == bounds.upperLeft.x, bounds.lowerRight.x == bounds.upperRight.x,
              [r.minX, r.minY, r.maxX, r.maxY, box.minX, box.minY, box.maxX, box.maxY].allSatisfy(\.isFinite),
              r.width > 0, r.height > 0, box.width > 0, box.height > 0, box.contains(r) else { throw unsupported() }
    }
    static func rect(_ q: PDFQuad) -> CGRect {
        CGRect(x: q.lowerLeft.x, y: q.lowerLeft.y, width: q.upperRight.x - q.lowerLeft.x, height: q.upperRight.y - q.lowerLeft.y)
    }
    private static func text(_ d: CGPDFDictionaryRef, _ key: String, maximum: Int) throws -> String {
        var s: CGPDFStringRef?
        guard CGPDFDictionaryGetString(d, key, &s), let s, CGPDFStringGetLength(s) <= maximum * 4,
              let decoded = CGPDFStringCopyTextString(s) else { throw unsupported() }
        let text = decoded as String
        guard text.utf8.count <= maximum else { throw OperationError(code: .resourceLimit) }; return text
    }
    private static func resourceID(_ seed: String) -> UUID {
        let b = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func key(_ text: String) -> Data { Data(text.utf8) }
    private static func unsupported() -> OperationError { OperationError(code: .unsupportedContent) }
}
