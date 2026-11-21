import CoreGraphics
import CryptoKit
import Foundation
import PDFKit
import Synchronization

/// Synchronous adapter for admitted immutable source bytes. The existing worker
/// job owns admission, credentials, cancellation/deadline, recheck and cleanup.
/// Retain ONE instance in the worker so stepping can find prior value-only sets.
nonisolated final class ReaderQueryService: Sendable {
    private nonisolated enum Limits {
        static let sets = 16, pages = 1_000, hits = 128, quads = 16
        static let pageCharacters = 1_000_000, totalCharacters = 4_000_000
        static let bookmarks = 1_000, outlineDepth = 32
    }
    private nonisolated struct Binding: Sendable, Equatable {
        let session: SessionID
        let revision: RevisionID
        let sourceHash: String
        let manifest: PageManifest
    }
    private nonisolated struct Entry: Sendable {
        let binding: Binding
        let result: ReaderQueryResult
    }
    // SDK objects NEVER enter this cache. Lock covers only bounded array access,
    // never native work or callbacks. No @unchecked Sendable or new queue.
    private let cache = Mutex<[Entry]>([])

    init() {}

    func execute(_ request: OperationRequest, bytes: Data, manifest: PageManifest,
                 bookmarks: [ReaderBookmark], credential: EphemeralPDFCredential? = nil,
                 safePoint: () throws -> Void) throws -> ReaderQueryResult {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        try request.validate()
        guard case .reader(let command) = request.command,
              (request.additionalSources ?? []).isEmpty, request.outputIntent == nil,
              request.consentReceipt == nil else { throw OperationError(code: .unsupportedContent) }
        switch command {
        case .search, .step, .jump, .navigateBookmark: break
        default: throw OperationError(code: .unsupportedContent) // includes host view and all edits
        }
        guard !bytes.isEmpty else { throw OperationError(code: .invalidPDF) }
        guard Int64(bytes.count) <= WorkerTransportCodec.maximumInputBytes,
              manifest.pageIDs.count <= Limits.pages else { throw OperationError(code: .resourceLimit) }
        _ = try manifest.validated()
        guard !manifest.pageIDs.isEmpty else { throw OperationError(code: .invalidPDF) }
        let binding = Binding(session: request.sessionID, revision: request.expectedRevisionID,
            sourceHash: Self.hash(bytes), manifest: manifest)
        try safePoint()
        // All native objects, including intermediate page/selection/outline
        // objects, are destroyed on this same synchronous native lane.
        return try autoreleasepool {
            let document = try PDFKitStage.authenticated(bytes, credential: credential)
            guard document.pageCount > 0 else { throw OperationError(code: .invalidPDF) }
            guard document.pageCount == manifest.pageIDs.count else { throw OperationError(code: .verificationFailed) }
            let result: ReaderQueryResult
            switch command {
            case .search(let phrase):
                // Copy-denied text must not escape in search-derived values.
                guard document.allowsCopying else { throw OperationError(code: .permissionDenied) }
                result = try search(phrase, document: document, binding: binding, safePoint: safePoint)
            case .step(let id, let index, let delta):
                guard document.allowsCopying else { throw OperationError(code: .permissionDenied) }
                guard let entry = cache.withLock({ entries in entries.first { $0.result.resultSetID == id } }),
                      entry.binding == binding else { throw OperationError(code: .revisionConflict) }
                // Validate before addition, avoiding overflow even for Int.max.
                guard entry.result.matches.indices.contains(index),
                      (delta == -1 && index > 0) || (delta == 1 && index < entry.result.matches.count - 1) else {
                    throw OperationError(code: .unsupportedContent)
                }
                let hit = entry.result.matches[index + delta]
                guard let point = hit.boundingQuads.first?.upperLeft else { throw OperationError(code: .verificationFailed) }
                let anchor = ReaderAnchor(pageID: hit.pageID, point: point)
                try validate(anchor, in: document, manifest: manifest)
                result = makeResult(binding, id: id, matches: entry.result.matches, anchor: anchor)
            case .jump(let anchor):
                try validate(anchor, in: document, manifest: manifest)
                result = makeResult(binding, anchor: anchor)
            case .navigateBookmark(let id):
                let anchor = try bookmarkAnchor(id, bookmarks: bookmarks, bytes: bytes, document: document,
                    manifest: manifest, safePoint: safePoint)
                result = makeResult(binding, anchor: anchor)
            default: throw OperationError(code: .unsupportedContent)
            }
            try safePoint()
            if case .search = command {
                cache.withLock { entries in
                    if entries.count >= Limits.sets { entries.removeFirst(entries.count - Limits.sets + 1) }
                    entries.append(Entry(binding: binding, result: result))
                }
            }
            // Cancellation at the return seam must not expose a partial result.
            do { try safePoint() }
            catch {
                if case .search = command {
                    cache.withLock { $0.removeAll { $0.result.resultSetID == result.resultSetID } }
                }
                throw error
            }
            return result
        }
    }

    private func search(_ phrase: String, document: PDFDocument, binding: Binding,
                        safePoint: () throws -> Void) throws -> ReaderQueryResult {
        var hits: [SelectionToken] = [], totalCharacters = 0
        for index in binding.manifest.pageIDs.indices {
            try safePoint()
            try autoreleasepool {
                guard let page = document.page(at: index) else { throw OperationError(code: .invalidPDF) }
                let box = try pageBounds(page)
                let count = page.numberOfCharacters
                guard count <= Limits.pageCharacters, totalCharacters <= Limits.totalCharacters - count else {
                    throw OperationError(code: .resourceLimit)
                }
                totalCharacters += count
                let text = (page.string ?? "") as NSString
                // PDFKit's character indices need not equal UTF-16 indices for
                // every font/ligature. Never guess a glyph offset on mismatch.
                guard text.length == count else { throw OperationError(code: .unsupportedContent) }
                var offset = 0
                while offset < text.length {
                    try safePoint()
                    let range = text.range(of: phrase, options: [.literal], range: NSRange(location: offset, length: text.length - offset))
                    if range.location == NSNotFound { break }
                    guard range.length > 0, range.location >= offset,
                          range.location <= count, range.length <= count - range.location,
                          let selection = page.selection(for: range), selection.pages.count == 1,
                          selection.pages.first === page, selection.string == phrase,
                          selection.numberOfTextRanges(on: page) == 1,
                          NSEqualRanges(selection.range(at: 0, on: page), range) else {
                        throw OperationError(code: .unsupportedContent)
                    }
                    guard hits.count < Limits.hits else { throw OperationError(code: .resourceLimit) }
                    let lines = selection.selectionsByLine()
                    guard !lines.isEmpty, lines.count <= Limits.quads else { throw OperationError(code: .resourceLimit) }
                    var quads: [PDFQuad] = []
                    for line in lines {
                        try safePoint()
                        guard line.pages.count == 1, line.pages.first === page,
                              line.numberOfTextRanges(on: page) == 1 else { throw OperationError(code: .unsupportedContent) }
                        let lineRange = line.range(at: 0, on: page)
                        guard lineRange.location != NSNotFound, lineRange.length > 0,
                              lineRange.location >= range.location,
                              lineRange.location <= NSMaxRange(range),
                              lineRange.length <= NSMaxRange(range) - lineRange.location else {
                            throw OperationError(code: .unsupportedContent)
                        }
                        quads.append(try quad(line.bounds(for: page), within: box))
                    }
                    let pageID = binding.manifest.pageIDs[index]
                    let fingerprint = Self.hash(Data((binding.sourceHash + ":" + binding.session.rawValue.uuidString + ":"
                        + binding.revision.rawValue.uuidString + ":" + pageID.rawValue.uuidString).utf8))
                    hits.append(SelectionToken(sessionID: binding.session, revisionID: binding.revision, pageID: pageID,
                        engineObjectLocator: "reader-query-v1:" + UUID().uuidString.lowercased(),
                        boundingQuads: quads, contentFingerprint: fingerprint))
                    offset = NSMaxRange(range)
                    try safePoint()
                }
            }
            try safePoint()
        }
        let anchor = hits.first.flatMap { hit in
            hit.boundingQuads.first.map { ReaderAnchor(pageID: hit.pageID, point: $0.upperLeft) }
        }
        return makeResult(binding, matches: hits, anchor: anchor)
    }

    private func makeResult(_ binding: Binding, id: UUID = UUID(), matches: [SelectionToken] = [],
                            anchor: ReaderAnchor? = nil) -> ReaderQueryResult {
        ReaderQueryResult(resultSetID: id, sessionID: binding.session, revisionID: binding.revision,
            matches: matches, anchor: anchor,
            view: ReaderViewState(display: .singlePage, zoom: 1, fit: .page, appearance: .system))
    }

    private func validate(_ anchor: ReaderAnchor, in document: PDFDocument, manifest: PageManifest) throws {
        guard let index = manifest.pageIDs.firstIndex(of: anchor.pageID) else { throw OperationError(code: .revisionConflict) }
        guard let page = document.page(at: index) else { throw OperationError(code: .invalidPDF) }
        let box = try pageBounds(page)
        if let point = anchor.point {
            guard point.x.isFinite, point.y.isFinite,
                  point.x >= box.minX, point.x <= box.maxX,
                  point.y >= box.minY, point.y <= box.maxY else { throw OperationError(code: .unsupportedContent) }
        }
    }

    private func pageBounds(_ page: PDFPage) throws -> CGRect {
        guard let ref = page.pageRef, page.rotation % 90 == 0 else { throw OperationError(code: .unsupportedContent) }
        // CoreGraphics raw boxes and PDFSelection bounds use unrotated page
        // coordinates. PDFPage display bounds may account for rotation.
        let media = ref.getBoxRect(.mediaBox), crop = ref.getBoxRect(.cropBox)
        guard valid(media), valid(crop) else { throw OperationError(code: .unsupportedContent) }
        let visible = media.intersection(crop)
        guard valid(visible) else { throw OperationError(code: .unsupportedContent) }
        return visible
    }
    private func valid(_ r: CGRect) -> Bool {
        !r.isNull && !r.isInfinite && r.origin.x.isFinite && r.origin.y.isFinite
            && r.width.isFinite && r.height.isFinite && r.width > 0 && r.height > 0
            && r.maxX.isFinite && r.maxY.isFinite
    }
    private func quad(_ rect: CGRect, within box: CGRect) throws -> PDFQuad {
        guard valid(rect), rect.minX >= box.minX, rect.maxX <= box.maxX,
              rect.minY >= box.minY, rect.maxY <= box.maxY else { throw OperationError(code: .unsupportedContent) }
        return PDFQuad(lowerLeft: PDFPoint(x: rect.minX, y: rect.minY),
            lowerRight: PDFPoint(x: rect.maxX, y: rect.minY), upperRight: PDFPoint(x: rect.maxX, y: rect.maxY),
            upperLeft: PDFPoint(x: rect.minX, y: rect.maxY))
    }

    private func bookmarkAnchor(_ id: UUID, bookmarks: [ReaderBookmark], bytes: Data, document: PDFDocument,
                                manifest: PageManifest, safePoint: () throws -> Void) throws -> ReaderAnchor {
        guard bookmarks.count <= Limits.bookmarks else { throw OperationError(code: .resourceLimit) }
        guard Set(bookmarks.map(\.id)).count == bookmarks.count,
              let selected = bookmarks.first(where: { $0.id == id }) else { throw OperationError(code: .revisionConflict) }
        if bookmarks.contains(where: { $0.anchor.kind == .fit }) {
            // Re-read raw destinations and bind the complete native tree. A
            // supplied Fit value alone can never authorize fit-page navigation.
            _ = try BookmarkService.inspect(bytes, manifest: manifest, knownBookmarks: bookmarks, safePoint: safePoint)
            try validate(selected.anchor, in: document, manifest: manifest)
            return selected.anchor
        }
        // IDs are assigned outside PDFKit. Validate the complete supplied map in
        // preorder against the actual current outline before trusting any ID.
        var actual: [(String, ReaderAnchor)] = [], visited = Set<ObjectIdentifier>()
        func visit(_ node: PDFOutline, depth: Int, isRoot: Bool) throws {
            try safePoint()
            guard depth <= Limits.outlineDepth, visited.insert(ObjectIdentifier(node)).inserted,
                  visited.count <= Limits.bookmarks + 1, node.numberOfChildren <= Limits.bookmarks else {
                throw OperationError(code: .resourceLimit)
            }
            if !isRoot {
                // Reading a local destination is safe; never perform an action.
                // Remote/launch/JavaScript/named actions have no navigation path.
                guard node.action == nil || node.action is PDFActionGoTo,
                      let destination = node.destination else {
                    throw OperationError(code: .unsupportedContent)
                }
                // Explicit optional also admits SDKs whose ObjC nonnull weak
                // property imports nonoptional; a detached destination refuses.
                let destinationPage: PDFPage? = destination.page
                guard let page = destinationPage else { throw OperationError(code: .unsupportedContent) }
                let index = document.index(for: page)
                guard manifest.pageIDs.indices.contains(index), let title = node.label,
                      !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      title.utf8.count <= 4096 else { throw OperationError(code: .unsupportedContent) }
                let point = destination.point
                let anchor = ReaderAnchor(pageID: manifest.pageIDs[index], point: PDFPoint(x: point.x, y: point.y))
                try validate(anchor, in: document, manifest: manifest)
                actual.append((title, anchor))
            }
            for index in 0..<node.numberOfChildren {
                guard let child = node.child(at: index) else { throw OperationError(code: .unsupportedContent) }
                try visit(child, depth: depth + 1, isRoot: false)
            }
        }
        if let root = document.outlineRoot { try visit(root, depth: 0, isRoot: true) }
        guard actual.count == bookmarks.count else { throw OperationError(code: .revisionConflict) }
        for (native, supplied) in zip(actual, bookmarks) {
            try safePoint()
            guard native.0 == supplied.title, native.1 == supplied.anchor else { throw OperationError(code: .revisionConflict) }
        }
        return selected.anchor
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension ReaderQueryService {
    /// All CG/PDFKit owners are created and destroyed in this synchronous closure
    /// on the sole native lane. Only immutable raw bytes and values escape.
    nonisolated func render(_ wire: FoundationStageRequest, bytes: Data,
                            credential: EphemeralPDFCredential?, safePoint: () throws -> Void,
                            captureDisplay: ((Data) -> Void)? = nil) throws -> (Data, ReaderRenderResult) {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        let start = ContinuousClock.now
        let onMainThread = Thread.isMainThread
        try safePoint()
        try wire.validate()
        guard wire.phase == .readerRender, let request = wire.readerRender,
              let ordinal = wire.manifest.pageIDs.firstIndex(of: request.pageID) else {
            throw OperationError(code: .revisionConflict)
        }
        return try autoreleasepool {
            let document = try PDFKitStage.authenticated(bytes, credential: credential)
            guard document.pageCount == wire.manifest.pageIDs.count,
                  let nativePage = document.page(at: ordinal), let page = nativePage.pageRef else {
                throw OperationError(code: .verificationFailed)
            }
            func rect(_ r: CGRect) -> PDFRect {
                PDFRect(x: r.minX, y: r.minY, width: r.width, height: r.height)
            }
            let media = page.getBoxRect(.mediaBox), crop = page.getBoxRect(.cropBox).intersection(media)
            let geometry = try PageGeometry(mediaBox: rect(media), cropBox: rect(crop), rotationDegrees: Int(page.rotationAngle)).validated()
            // Text policy precedes AP preparation, including protected-profile
            // refusal. The owning service also enforces authored copy policy.
            if request.includeText && !document.allowsCopying {
                throw OperationError(code: .permissionDenied)
            }
            let raster = try Self.renderSavedDisplay(bytes, page: page, ordinal: ordinal,
                pageCount: wire.manifest.pageIDs.count, encrypted: document.isEncrypted,
                request: request, safePoint: safePoint, captureDisplay: captureDisplay)
            var text: String?
            if request.includeText {
                guard document.allowsCopying,
                      nativePage.numberOfCharacters <= 1_000_000 else { throw OperationError(code: .permissionDenied) }
                text = String((nativePage.string ?? "").prefix(16_384))
                guard text!.utf8.count <= 65_536 else { throw OperationError(code: .resourceLimit) }
            }
            try safePoint()
            let elapsed = start.duration(to: .now).components
            let result = ReaderRenderResult(request: request, sessionID: wire.transport.operation.sessionID,
                revision: wire.transport.sources[0].revision, ordinal: ordinal, geometry: geometry,
                visibleText: text, workerSeconds: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18,
                workerOnMainThread: onMainThread)
            try result.validate(for: wire)
            return (raster, result)
        }
    }

    /// Shared saved-display primitive. No authoring, SDK resave, file access or
    /// reader policy is performed here; callers own fresh inspection/permissions.
    /// Exactly one bounded raster is allocated and all CG owners stay on-lane.
    static func renderSavedDisplay(_ bytes: Data, page: CGPDFPage, ordinal: Int,
                                   pageCount: Int, encrypted: Bool, request: ReaderRenderRequest,
                                   safePoint: () throws -> Void,
                                   captureDisplay: ((Data) -> Void)? = nil) throws -> Data {
        dispatchPrecondition(condition: .onQueue(NativeExecutionLane.queue))
        try safePoint()
        try request.validate()
        let media = page.getBoxRect(.mediaBox), crop = page.getBoxRect(.cropBox).intersection(media)
        guard !crop.isNull, !crop.isInfinite, crop.minX.isFinite, crop.minY.isFinite,
              crop.width.isFinite, crop.height.isFinite, crop.width > 0, crop.height > 0,
              crop.maxX.isFinite, crop.maxY.isFinite, page.rotationAngle % 90 == 0 else {
            throw OperationError(code: .unsupportedContent)
        }
        let overlayBytes: Data?
        if try Self.hasVisibleDisplayAnnotation(page) {
            // Protected APs never enter the plaintext serializer. Inert
            // navigation-only/content-only pages retain their exact CG path.
            guard !encrypted else { throw OperationError(code: .unsupportedContent) }
            try safePoint()
            overlayBytes = try Self.prepareDisplayOverlay(bytes, ordinal: ordinal,
                pageCount: pageCount)
            try safePoint()
        } else {
            overlayBytes = nil
        }
        // Existing bounded DEBUG observer receives actual private display
        // bytes only; no stage/canonical/output authority is conferred.
        #if DEBUG
        if let overlayBytes { captureDisplay?(overlayBytes) }
        #endif
        var overlayDocument: CGPDFDocument?
        if let overlayBytes {
            guard let provider = CGDataProvider(data: overlayBytes as CFData),
                  let overlay = CGPDFDocument(provider), !overlay.isEncrypted,
                  overlay.numberOfPages == 1, let overlayPage = overlay.page(at: 1),
                  overlayPage.getBoxRect(.mediaBox) == media,
                  overlayPage.getBoxRect(.cropBox) == page.getBoxRect(.cropBox),
                  overlayPage.rotationAngle == page.rotationAngle else {
                throw OperationError(code: .unsupportedContent)
            }
            overlayDocument = overlay
        }
        let quarterTurn = page.rotationAngle % 180 != 0
        let pointTarget = CGRect(x: 0, y: 0,
            width: quarterTurn ? crop.height : crop.width,
            height: quarterTurn ? crop.width : crop.height)
        let scaleX = CGFloat(request.pixelWidth) / pointTarget.width
        let scaleY = CGFloat(request.pixelHeight) / pointTarget.height
        let transform = page.getDrawingTransform(.cropBox, rect: pointTarget, rotate: 0, preserveAspectRatio: false)
        let fitted = CGAffineTransform(scaleX: scaleX, y: scaleY).concatenating(transform)
        guard scaleX.isFinite, scaleY.isFinite,
              [fitted.a, fitted.b, fitted.c, fitted.d, fitted.tx, fitted.ty].allSatisfy(\.isFinite) else {
            throw OperationError(code: .resourceLimit)
        }
        var raster = Data(count: request.byteCount)
        try safePoint()
        try raster.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: request.pixelWidth, height: request.pixelHeight,
                bitsPerComponent: 8, bytesPerRow: request.bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw OperationError(code: .resourceLimit)
            }
            let target = CGRect(x: 0, y: 0, width: request.pixelWidth, height: request.pixelHeight)
            context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(target)
            context.saveGState()
            context.clip(to: target)
            // Explicit pixel scaling is required: this runtime's native
            // fitting centers point-sized content when the target grows.
            // Keep crop/rotation fitting in the same visible point space
            // for base content and its exact private AP overlay.
            context.scaleBy(x: scaleX, y: scaleY)
            context.concatenate(transform)
            try safePoint()
            context.drawPDFPage(page)
            context.restoreGState()
            if let overlayPage = overlayDocument?.page(at: 1) {
                try safePoint()
                context.saveGState()
                context.clip(to: target)
                context.scaleBy(x: scaleX, y: scaleY)
                context.concatenate(overlayPage.getDrawingTransform(.cropBox, rect: pointTarget,
                    rotate: 0, preserveAspectRatio: false))
                // No white fill: this page contains only the selected APs.
                context.drawPDFPage(overlayPage)
                context.restoreGState()
            }
        }
        try safePoint()
        return raster
    }

    /// Observe visibility with the actual owning CG page. This preflight keeps
    /// content-only/protected CG input intact; the adapter rebinds APs from source.
    private static func hasVisibleDisplayAnnotation(_ page: CGPDFPage) throws -> Bool {
        guard let dictionary = page.dictionary else { throw OperationError(code: .unsupportedContent) }
        var object: CGPDFObjectRef?
        guard CGPDFDictionaryGetObject(dictionary, "Annots", &object) else { return false }
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, "Annots", &array), let array else {
            throw OperationError(code: .unsupportedContent)
        }
        let count = CGPDFArrayGetCount(array)
        guard count <= 1_000 else { throw OperationError(code: .resourceLimit) }
        var needsOverlay = false
        for index in 0..<count {
            var annotation: CGPDFDictionaryRef?
            guard CGPDFArrayGetDictionary(array, index, &annotation), let annotation else {
                throw OperationError(code: .unsupportedContent)
            }
            // Refuse optional-content annotations before flag filtering, even
            // when hidden/no-AP input would otherwise take the content-only path.
            if CGPDFDictionaryGetObject(annotation, "OC", &object) {
                throw OperationError(code: .unsupportedContent)
            }
            var flags: CGPDFInteger = 0
            if CGPDFDictionaryGetObject(annotation, "F", &object) &&
                !CGPDFDictionaryGetInteger(annotation, "F", &flags) {
                throw OperationError(code: .unsupportedContent)
            }
            guard (0...1023).contains(flags) else { throw OperationError(code: .unsupportedContent) }
            var subtype: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(annotation, "Subtype", &subtype), let subtype else {
                throw OperationError(code: .unsupportedContent)
            }
            let kind = String(cString: subtype)
            if kind == "Popup" { needsOverlay = true; continue }
            if kind == "Link", flags & (8 | 16 | 256) != 0 {
                throw OperationError(code: .unsupportedContent)
            }
            if kind == "Link" {
                // Missing Border/BS still paints the default one-point border.
                // Hidden links also need bounded profile admission, and F=1
                // does not hide this standard annotation subtype.
                needsOverlay = true
                continue
            }
            // Invisible is subtype-dependent, not a synonym for Hidden.
            // The source-bound native profile classifies unknown types; known
            // standard saved appearances must still be painted or refused.
            if flags & (2 | 32) != 0 { continue }
            needsOverlay = true
        }
        return needsOverlay
    }

    private static func prepareDisplayOverlay(_ bytes: Data, ordinal: Int, pageCount: Int) throws -> Data? {
        guard bytes.count <= 16 * 1024 * 1024 else { throw OperationError(code: .resourceLimit) }
        do {
            // Production typed entry holds the existing Process mutex. The
            // source-bound page/Annots walk is private to this read operation.
            let prepared = try LDUPdfNativeStage.readerDisplayOverlay(bytes, pageIndex: ordinal)
            guard let count = prepared["pageCount"] as? NSNumber,
                  count.intValue == pageCount else { throw OperationError(code: .verificationFailed) }
            if prepared["overlayPDF"] is NSNull { return nil }
            guard let overlay = prepared["overlayPDF"] as? Data, !overlay.isEmpty,
                  overlay.count <= 32 * 1024 * 1024 else {
                throw OperationError(code: .unsupportedContent)
            }
            return overlay
        } catch let error as OperationError { throw error }
        catch {
            let native = error as NSError
            throw OperationError(code: native.domain == "LDUPdf.Stage" && native.code == 2
                ? .resourceLimit : .unsupportedContent)
        }
    }

}
